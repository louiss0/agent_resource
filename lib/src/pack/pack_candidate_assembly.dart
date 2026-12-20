import 'package:file/file.dart';
import 'package:mamba/mamba.dart';

import '../conversion/derived_prompt.dart';
import '../installation/installation_route.dart';
import '../installation/skill_root_markdown_migration.dart';
import '../services/acquisition_service.dart';
import '../services/agent_lifecycle_service.dart';
import '../services/lifecycle_state_service.dart';
import '../services/pack_discovery_service.dart';
import '../services/prompt_inspection_service.dart';
import '../skill_files.dart';
import '../skill_validation.dart';
import 'pack_acquisition.dart';
import 'pack_configuration.dart';
import 'pack_models.dart';
import 'pack_operation_support.dart';
import 'pack_requests.dart';
import 'pack_selection.dart';
import 'pack_validation.dart';
import 'skill_admission.dart';

/// The candidate assembly of one acquired pack workspace.
///
/// The assembly turns a workspace and its catalog into admitted
/// [PackCandidate]s: catalog-less inspection, root-Markdown staging,
/// folder approvals, admission checks, native naming, digests, and origin
/// evidence. It also assesses the derived Prompt eligibility of staged
/// Skills. The install pipeline and the migrate lane share this one seam.
final class PackCandidateAssembly {
  const PackCandidateAssembly({
    required this.fileSystem,
    required this.lifecycleState,
    required this.catalogReader,
    required this.validationInspector,
    required this.discovery,
    required this.admission,
    required this.agents,
    required this.support,
  });

  final FileSystem fileSystem;
  final LifecycleStateService lifecycleState;
  final PackCatalogReader catalogReader;
  final PackValidationInspector validationInspector;
  final PackDiscoveryService discovery;
  final SkillAdmission admission;
  final AgentLifecycleService agents;
  final PackOperationSupport support;

  static const _nativeSkillFolders = <String>{
    'references',
    'scripts',
    'assets',
    'agents',
  };

  Future<List<PackCandidate>> candidates(
    PackLifecycleRequest request,
    LifecycleContext context,
    AcquisitionWorkspace workspace,
    SourceCatalog? catalog,
    PackDefinition pack,
    PackReleaseEvidence? release, {
    Map<String, Set<String>> reusableFolders = const <String, Set<String>>{},
    List<StagedSkill>? stagedSkills,
    List<PackWarning>? warnings,
  }) async {
    final discovered = catalog == null
        ? await validationInspector.candidates(
            workspace,
            pack,
            request.resourceType,
            agentProfile: PackOperationSupport.targetAgentProfile(
              request.target,
            ),
          )
        : const <PackValidationCandidate>[];
    final paths = request.promptSelection
        ? [
            for (final candidate in await discovery.scopeCandidates(
              workspace,
              pack,
              catalog,
            ))
              if (candidate.promptCandidate)
                (
                  candidate.id,
                  null,
                  candidate.discoveryRoot,
                  candidate.discoveryGroup,
                ),
          ]
        : catalog != null
        ? request.resourceType == PackResourceType.skill
              ? catalog.skills
                    .map(
                      (entry) =>
                          (entry.path, null, null as String?, null as String?),
                    )
                    .toList()
              : catalog.agents
                    .map(
                      (entry) => (
                        entry.path,
                        entry.profile,
                        null as String?,
                        null as String?,
                      ),
                    )
                    .toList()
        : [
            for (final candidate in discovered)
              (
                candidate.relativePath,
                candidate.profile ??
                    (request.resourceType == PackResourceType.agent
                        ? PackOperationSupport.targetAgentProfile(
                            request.target,
                          )
                        : null),
                candidate.discoveryRoot,
                candidate.discoveryGroup,
              ),
          ];
    final folderApprovals = parseFolderApprovals(
      request.allowFolder,
      basename: fileSystem.path.basename,
    );
    final rules = request.resourceType == PackResourceType.skill
        ? pack.resources.skills
        : pack.resources.agents;
    final requestedFolders = <String, Set<String>>{
      for (final override in rules.overrides)
        override.name: override.extraFolders.toSet(),
    };
    final result = <PackCandidate>[];
    final names = <String, String>{};
    for (final (relative, profile, discoveryRoot, discoveryGroup) in paths) {
      final path = catalogReader.path(workspace, relative);
      final String name;
      var extraFolders = <String>{};
      var candidatePath = path;
      StagedSkill? staged;
      String? admissionError;
      if (request.resourceType == PackResourceType.skill) {
        final entityType = skillEntityType(
          path,
          followLinks: false,
          fs: fileSystem,
        );
        if (entityType == FileSystemEntityType.file) {
          // A standalone template is never installable. The Prompt gates
          // refuse the whole selection before any installation effect, so the
          // candidate only carries the identity of the refused source.
          name = fileSystem.path.basenameWithoutExtension(path);
        } else {
          if (stagedSkills != null) {
            staged = await SkillRootMarkdownMigration(fileSystem: fileSystem)
                .stage(
                  path,
                  // The staged output keeps the name of the reviewed source,
                  // so its Prompt view agrees with the view of the source.
                  directoryName: fileSystem.path.basename(path),
                );
            stagedSkills.add(staged);
            candidatePath = staged.path;
          }
          name = readDeclaredSkillName(candidatePath, fs: fileSystem);
          extraFolders = {...?folderApprovals[name], ...?reusableFolders[name]};
          extraFolders = await _promptExtraFolders(
            request,
            candidatePath,
            name,
            extraFolders,
            requestedFolders: requestedFolders[name] ?? const <String>{},
          );
          try {
            admission.inspect(
              candidatePath,
              approvedExtraFolders: extraFolders,
            );
          } on MambaException catch (error) {
            admissionError = error.message;
          }
        }
        if (staged != null && staged.movedMarkdown.isNotEmpty) {
          warnings?.add(
            PackWarning(
              id: 'root-markdown-migrated-$name',
              message:
                  '$name: moved root Markdown documents into references/ in staged content (${staged.movedMarkdown.length}): ${staged.movedMarkdown.join(', ')}; SKILL.md references ${staged.rewritten ? 'were' : 'were not'} rewritten. Make a PR or consult the pack maker about adopting standard support directories.',
            ),
          );
        }
        if (staged != null && staged.movedImages.isNotEmpty) {
          warnings?.add(
            PackWarning(
              id: 'root-images-migrated-$name',
              message:
                  '$name: moved root images into assets/ in staged content (${staged.movedImages.length}): ${staged.movedImages.join(', ')}; SKILL.md references ${staged.rewritten ? 'were' : 'were not'} rewritten. Make a PR or consult the pack maker about adopting standard support directories.',
            ),
          );
        }
      } else {
        if (profile == null) {
          throw MambaException(
            'Catalog-less Agent discovery cannot infer a native profile for $relative; pass --target to select claude, codex, pi, or antigravity, or add an explicit publisher catalog entry with profile = "claude", "codex", "pi-common", or "antigravity".',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        final resource = agents.installationResource(
          agentHarnessForProfile(profile),
        );
        name = (await resource.inspect(path, context)).name;
      }
      final previous = names[name];
      if (previous != null) {
        throw MambaException(
          'Duplicate native name $name in pack ${pack.key}: $previous and $relative.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      names[name] = relative;
      final digest = lifecycleState.contentDigest(
        candidatePath,
        request.resourceType == PackResourceType.skill
            ? ArtifactKind.skillCopy
            : ArtifactKind.agentFile,
      );
      final origin = <String, Object?>{
        'status': 'evidenced',
        'schemaVersion': 1,
        'packKey': pack.key,
        'resourceType': request.resourceType.name,
        'resourceName': name,
        'catalogPath': relative,
        if (extraFolders.isNotEmpty)
          'approvedExtraFolders': extraFolders.toList()..sort(),
        'source': workspace.provenance.toJson(),
        'track': support.trackJson(pack.update.track),
        if (release != null) ...release.toEvidenceJson(),
        'contentDigest': digest,
        if (profile != null) 'profile': profile.wireName,
      };
      result.add(
        PackCandidate(
          type: request.resourceType,
          name: name,
          path: candidatePath,
          originalPath: path,
          profile: profile,
          digest: digest,
          migrated: staged?.migrated ?? false,
          provenance: workspace.provenance,
          relativePath: relative,
          derivedArtifacts: [
            for (final output in [
              ...?staged?.movedMarkdown,
              ...?staged?.movedImages,
            ])
              ManagedDerivedArtifact(
                operation: DerivedArtifactOperation.moveRootFile,
                sourcePath: output.split('/').last,
                outputPath: output,
              ),
            if (staged?.rewritten == true)
              ManagedDerivedArtifact(
                operation: DerivedArtifactOperation.rewriteMarker,
                sourcePath: 'SKILL.md',
                outputPath: 'SKILL.md',
              ),
          ],
          extraFolders: extraFolders,
          origin: origin,
          admissionError: admissionError,
          discoveryRoot: discoveryRoot,
          discoveryGroup: discoveryGroup,
        ),
      );
    }
    result.sort(comparePackCandidates);
    return result;
  }

  Future<Set<String>> _promptExtraFolders(
    PackLifecycleRequest request,
    String path,
    String name,
    Set<String> approved, {
    Set<String> requestedFolders = const <String>{},
  }) async {
    if (!request.interactive || request.yes) return approved;
    final result = {...approved};
    final actual = <String>{
      for (final entity in listSkillDirectory(path, fs: fileSystem))
        if (skillEntityType(entity.path, followLinks: false, fs: fileSystem) ==
            FileSystemEntityType.directory)
          fileSystem.path.basename(entity.path),
    };
    final folders = {...actual, ...requestedFolders}.toList()..sort();
    for (final folder in folders) {
      if (folder == 'SKILL.md' ||
          _nativeSkillFolders.contains(folder) ||
          result.contains(folder) ||
          !actual.contains(folder)) {
        continue;
      }
      final requested = requestedFolders.contains(folder);
      if (await support.promptYesNo(
        requested
            ? 'Skill $name requests extra root folder $folder. Allow it?'
            : 'Skill $name has unexpected root folder $folder. Allow it?',
      )) {
        result.add(folder);
      }
    }
    return result;
  }

  /// The derived Prompt assessments of one staged Skill directory.
  ///
  /// The assessment inspects the Skill form of the directory and evaluates
  /// every requested harness against the same evidence.
  Future<Map<String, DerivedPromptAssessment>> derivedPromptAssessments(
    String skillDirectory,
    List<String> harnesses,
  ) async {
    final inspection = await PromptInspectionService(fs: fileSystem)
        .inspect(skillDirectory, form: PromptForm.skill);
    return assessDerivedPrompts(
      skillDirectory: skillDirectory,
      inspection: inspection,
      harnesses: harnesses,
      fileSystem: fileSystem,
    );
  }
}
