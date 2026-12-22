import 'package:agent_resource/src/harness/harness_catalog.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/transfer/transfer_discovery.dart';
import 'package:agent_resource/src/transfer/transfer_fingerprint.dart';
import 'package:agent_resource/src/transfer/transfer_occurrence.dart';
import 'package:agent_resource/src/transfer/transfer_profile.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  late fslib.FileSystem fs;
  late fslib.Directory sandbox;
  late fslib.Directory project;
  late fslib.Directory home;
  late LifecycleOptions options;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    sandbox = fs.directory('/sandbox')..createSync();
    project = fs.directory('${sandbox.path}/project')..createSync();
    home = fs.directory('${sandbox.path}/home')..createSync();
    fs.directory('${sandbox.path}/state').createSync();
    fs.directory('${project.path}/.git').createSync();
    options = LifecycleOptions(
      processWorkingDirectory: project.path,
      scope: LifecycleScope.project,
      cwd: project.path,
      projectRoot: project.path,
      home: home.path,
      stateDir: '${sandbox.path}/state',
    );
  });

  TransferDiscoveryService service() => TransferDiscoveryService(
    state: LifecycleStateService(io: LifecycleIO(fs: fs)),
    fs: fs,
    fingerprint: TransferFingerprint(fs: fs),
  );

  void skill(String root, String name, {String extra = ''}) {
    final dir = fs.directory('$root/$name')..createSync(recursive: true);
    fs
        .file('${dir.path}/SKILL.md')
        .writeAsStringSync(
          '---\nname: $name\ndescription: Test skill.$extra\n---\nBody.\n',
        );
  }

  test('discovers project and user Skill occurrences per harness', () async {
    skill('${project.path}/.claude/skills', 'claude-skill');
    skill('${project.path}/.agents/skills', 'shared-skill');
    skill('${home.path}/.claude/skills', 'user-claude');
    skill('${home.path}/.codex/skills', 'user-codex');
    skill('${home.path}/.agents/skills', 'user-shared');

    final inventory = await service().discover(
      TransferDiscoveryInput(
        options: options,
        harnessVersions: const {'claude': '2.0.0'},
      ),
    );

    TransferOccurrenceView? find(String harness, String name) {
      for (final view in inventory.occurrences) {
        if (view.harness.wireName == harness && view.name == name) {
          return view;
        }
      }
      return null;
    }

    expect(find('claude', 'claude-skill'), isNotNull);
    expect(find('claude', 'claude-skill')!.scope, LifecycleScope.project);
    // The shared project root yields views for both consuming harnesses.
    expect(find('codex', 'shared-skill'), isNotNull);
    expect(find('antigravity', 'shared-skill'), isNotNull);
    expect(find('claude', 'shared-skill'), isNull);
    expect(find('claude', 'user-claude')!.scope, LifecycleScope.user);
    expect(find('codex', 'user-codex'), isNotNull);
    expect(find('codex', 'user-shared'), isNotNull);
  });

  test('discovers Pi prompt templates and skill-backed Prompt views', () async {
    final prompts = fs.directory('${project.path}/.pi/prompts')
      ..createSync(recursive: true);
    fs
        .file('${prompts.path}/review.md')
        .writeAsStringSync(
          '---\ndescription: Review helper.\n---\nBody \$ARGUMENTS.\n',
        );
    final dir = fs.directory('${project.path}/.claude/skills/manual')
      ..createSync(recursive: true);
    fs
        .file('${dir.path}/SKILL.md')
        .writeAsStringSync(
          '---\nname: manual\ndescription: Manual only.\n'
          'disable-model-invocation: true\n---\nBody.\n',
        );

    final inventory = await service().discover(
      TransferDiscoveryInput(
        options: options,
        harnessVersions: const {'claude': '2.0.0', 'pi': '1.0.0'},
      ),
    );

    final piPrompt = inventory.occurrences.where(
      (view) =>
          view.harness.wireName == 'pi' &&
          view.kind == TransferResourceKind.prompt &&
          view.nativeForm == 'prompt-template',
    );
    expect(piPrompt, hasLength(1));
    expect(piPrompt.single.name, 'review');

    final claudePrompt = inventory.occurrences.where(
      (view) =>
          view.harness.wireName == 'claude' &&
          view.kind == TransferResourceKind.prompt,
    );
    expect(claudePrompt, hasLength(1));
    expect(claudePrompt.single.nativeForm, 'skill-backed-prompt');
    // The same path also carries a Skill view.
    expect(
      inventory.occurrences.where(
        (view) =>
            view.harness.wireName == 'claude' &&
            view.kind == TransferResourceKind.skill &&
            view.name == 'manual',
      ),
      hasLength(1),
    );
  });

  test('does not discover Pi templates without a known version', () async {
    final prompts = fs.directory('${project.path}/.pi/prompts')
      ..createSync(recursive: true);
    fs
        .file('${prompts.path}/review.md')
        .writeAsStringSync('---\ndescription: Review helper.\n---\nBody.\n');

    final inventory = await service().discover(
      TransferDiscoveryInput(options: options),
    );

    expect(
      inventory.occurrences.where(
        (view) =>
            view.harness == HarnessId.pi &&
            view.kind == TransferResourceKind.prompt,
      ),
      isEmpty,
    );
  });

  test('does not label a Pi Skill directory as a Prompt template', () async {
    final dir = fs.directory('${project.path}/.pi/skills/manual')
      ..createSync(recursive: true);
    fs
        .file('${dir.path}/SKILL.md')
        .writeAsStringSync(
          '---\nname: manual\ndescription: Manual only.\n'
          'disable-model-invocation: true\n---\nBody.\n',
        );

    final inventory = await service().discover(
      TransferDiscoveryInput(
        options: options,
        harnessVersions: const {'pi': '1.0.0'},
      ),
    );

    expect(
      inventory.occurrences.where(
        (view) =>
            view.harness == HarnessId.pi &&
            view.kind == TransferResourceKind.prompt,
      ),
      isEmpty,
    );
    expect(
      inventory.occurrences.where(
        (view) =>
            view.harness == HarnessId.pi &&
            view.kind == TransferResourceKind.skill,
      ),
      hasLength(1),
    );
  });

  test('unknown harness versions yield no Prompt views', () async {
    final dir = fs.directory('${project.path}/.claude/skills/manual')
      ..createSync(recursive: true);
    fs
        .file('${dir.path}/SKILL.md')
        .writeAsStringSync(
          '---\nname: manual\ndescription: Manual only.\n'
          'disable-model-invocation: true\n---\nBody.\n',
        );
    final inventory = await service().discover(
      TransferDiscoveryInput(options: options),
    );
    expect(
      inventory.occurrences.where(
        (view) => view.kind == TransferResourceKind.prompt,
      ),
      isEmpty,
    );
    // Skill views are unaffected by version gating.
    expect(
      inventory.occurrences.where(
        (view) => view.kind == TransferResourceKind.skill,
      ),
      isNotEmpty,
    );
  });

  test('namespaces are literal scope/harness/kind with availability', () async {
    final inventory = await service().discover(
      TransferDiscoveryInput(
        options: options,
        harnessVersions: const {'claude': '2.0.0'},
      ),
    );
    final byId = {
      for (final entry in inventory.namespaces) entry.namespace.wire: entry,
    };
    expect(byId.keys, hasLength(2 * 4 * 2));
    expect(byId['user/claude/skill']!.available, isTrue);
    expect(byId['user/claude/prompt']!.available, isTrue);
    // Codex has no known version, so its Prompt namespace is refused.
    expect(byId['user/codex/prompt']!.available, isFalse);
    expect(byId['user/codex/prompt']!.reason, contains('unknown'));
    expect(byId['project/pi/prompt']!.available, isFalse);
  });
}
