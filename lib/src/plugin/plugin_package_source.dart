import '../mcp/mcp_types.dart';

/// The author attribution emitted in every target's manifest object form.
final class PluginAuthor {
  const PluginAuthor({required this.name, this.email, this.url});

  /// The author's name; required because the Claude manifest requires it
  /// whenever `author` is present.
  final String name;

  /// Optional contact address.
  final String? email;

  /// Optional homepage or profile URL.
  final String? url;
}

/// The shared metadata core every target emits: `name` is required and the
/// remaining keys are emitted only when set, in this declaration order.
final class PluginMetadata {
  const PluginMetadata({
    required this.name,
    this.version,
    this.description,
    this.author,
    this.homepage,
    this.repository,
    this.license,
    this.keywords,
  });

  /// The manifest `name`, validated per target at answer time.
  final String name;

  /// Optional version string.
  final String? version;

  /// Optional short description.
  final String? description;

  /// Optional author attribution, always emitted in object form.
  final PluginAuthor? author;

  /// Optional documentation URL.
  final String? homepage;

  /// Optional source repository URL.
  final String? repository;

  /// Optional SPDX license identifier.
  final String? license;

  /// Optional discovery keywords, emitted in authored order.
  final List<String>? keywords;
}

/// One authored Skill: the `skills/<name>/` directory contents as a map of
/// `/`-separated package-relative paths to exact file bytes. `SKILL.md` at
/// the skill root is required for the tree to be a Skill.
final class PluginSkill {
  new({required this.name, required Map<String, List<int>> files})
    : files = Map<String, List<int>>.unmodifiable(files);

  /// The immediate `skills/` child directory name.
  final String name;

  /// Relative file path to content bytes, for example `SKILL.md` or
  /// `scripts/run.sh`.
  final Map<String, List<int>> files;
}

/// One authored MCP server entry in the canonical form every target emits
/// from. The field set is the portable contract's vocabulary: `stdio`
/// carries `command`, `args`, `env`, and `cwd`; `http` carries `url` and
/// `headers`. Fields that a target cannot express are refused at emission,
/// never silently dropped.
final class PluginMcpServer {
  new({
    required this.name,
    required this.transport,
    this.command,
    List<String> args = const <String>[],
    Map<String, String> env = const <String, String>{},
    this.cwd,
    this.url,
    Map<String, String> headers = const <String, String>{},
  }) : args = List<String>.unmodifiable(args),
       env = Map<String, String>.unmodifiable(env),
       headers = Map<String, String>.unmodifiable(headers);

  /// The `mcpServers` member name.
  final String name;

  /// The declared transport.
  final McpTransport transport;

  /// The stdio executable: a bare name or a `./` plugin-relative path.
  final String? command;

  /// stdio arguments.
  final List<String> args;

  /// stdio environment overrides.
  final Map<String, String> env;

  /// Optional stdio working directory (`./`, `${PLUGIN_ROOT}` or
  /// `${PLUGIN_DATA}` relative for portable; literal for antigravity).
  final String? cwd;

  /// The remote endpoint URL for `http` transport.
  final String? url;

  /// Remote request headers.
  final Map<String, String> headers;
}

/// One supporting file a fresh Skill carries: a single safe basename and
/// the exact bytes copied byte-for-byte into the package. Files authored
/// through creation forms are flat: nested layout and custom renames are
/// not authored in this rework.
final class PluginSkillFile {
  const PluginSkillFile({required this.basename, required this.bytes});

  /// The file's base name, a single safe package path segment.
  final String basename;

  /// The exact file content, copied byte-exact and inert.
  final List<int> bytes;
}

/// One fresh Skill authored through creation forms: a fixed name, a
/// required description, the exact edited instruction body bytes, optional
/// supporting files copied under `scripts/`, `references/`, and `assets/`,
/// and the model-invocable decision.
///
/// The emitter renders `SKILL.md` frontmatter from [name] and
/// [description]; when [modelInvocable] is false (the default) the
/// frontmatter carries the negative harness extension
/// `disable-model-invocation: true`, and when true that key is omitted.
/// [bodyBytes] are preserved exactly after the frontmatter: no trimming
/// and no newline normalization.
final class PluginAuthoredSkill {
  new({
    required this.name,
    required this.description,
    required List<int> bodyBytes,
    this.modelInvocable = false,
    List<PluginSkillFile> scriptFiles = const <PluginSkillFile>[],
    List<PluginSkillFile> referenceFiles = const <PluginSkillFile>[],
    List<PluginSkillFile> assetFiles = const <PluginSkillFile>[],
  }) : bodyBytes = List<int>.unmodifiable(bodyBytes),
       scriptFiles = List<PluginSkillFile>.unmodifiable(scriptFiles),
       referenceFiles = List<PluginSkillFile>.unmodifiable(referenceFiles),
       assetFiles = List<PluginSkillFile>.unmodifiable(assetFiles);

  /// The fixed Skill name, committed before authoring began.
  final String name;

  /// The required frontmatter description.
  final String description;

  /// The exact edited instruction body bytes.
  final List<int> bodyBytes;

  /// Whether the model may invoke the Skill. False emits
  /// `disable-model-invocation: true`; true omits the negative key.
  final bool modelInvocable;

  /// Script selections, copied to `skills/<name>/scripts/<basename>`.
  final List<PluginSkillFile> scriptFiles;

  /// Reference selections, copied to `skills/<name>/references/<basename>`.
  final List<PluginSkillFile> referenceFiles;

  /// Asset selections, copied to `skills/<name>/assets/<basename>`.
  final List<PluginSkillFile> assetFiles;
}

/// One fresh native Agent authored through creation forms: a fixed name,
/// a required description, an optional ordered tool list, and the exact
/// edited instruction body bytes.
///
/// Native Agents are expressible only on targets whose plugin envelope
/// supports them (`claude` and `antigravity`); the generic target refuses
/// them before emission. Claude emits [tools] in the native
/// comma-separated scalar form and Antigravity emits its YAML sequence
/// form; a null or empty list is absent and omitted.
final class PluginAuthoredAgent {
  new({
    required this.name,
    required this.description,
    required List<int> bodyBytes,
    List<String>? tools,
  }) : bodyBytes = List<int>.unmodifiable(bodyBytes),
       tools = tools == null ? null : List<String>.unmodifiable(tools);

  /// The fixed Agent name, committed before authoring began.
  final String name;

  /// The required frontmatter description.
  final String description;

  /// The exact edited instruction body bytes.
  final List<int> bodyBytes;

  /// The optional ordered tool allowlist; absent when null or empty.
  final List<String>? tools;
}

/// One icon or logo asset referenced by target presentation: the package
/// path the manifest reference carries and the exact bytes copied there.
///
/// [packagePath] is the authored manifest spelling (for example
/// `./assets/icon.png` for Claude or `assets/logo.png` for Antigravity).
/// The emitted file lands at the same path normalized without a leading
/// `./`; the path must remain safely under `assets/`.
final class PluginPresentationAsset {
  const PluginPresentationAsset({
    required this.packagePath,
    required this.bytes,
  });

  /// The authored package path, as spelled in the manifest reference.
  final String packagePath;

  /// The exact source file bytes, copied byte-exact and inert.
  final List<int> bytes;
}

/// The opt-in target presentation core. Claude expresses [displayName],
/// [icon], [documentationUrl], [supportUrl], [privacyPolicyUrl], and
/// [termsOfServiceUrl]; Antigravity expresses [displayName], [logo], and
/// [suggestedPrompts]. Fields a target cannot express are refused at
/// emission, never silently dropped. The generic target carries no
/// presentation at all.
final class PluginTargetPresentation {
  const PluginTargetPresentation({
    this.displayName,
    this.icon,
    this.documentationUrl,
    this.supportUrl,
    this.privacyPolicyUrl,
    this.termsOfServiceUrl,
    this.logo,
    this.suggestedPrompts,
  });

  /// The optional human-facing display name.
  final String? displayName;

  /// The Claude icon reference and its asset bytes.
  final PluginPresentationAsset? icon;

  /// Claude-only strict documentation URL.
  final String? documentationUrl;

  /// Claude-only strict support URL.
  final String? supportUrl;

  /// Claude-only strict privacy-policy URL.
  final String? privacyPolicyUrl;

  /// Claude-only strict terms-of-service URL.
  final String? termsOfServiceUrl;

  /// The Antigravity logo reference and its asset bytes.
  final PluginPresentationAsset? logo;

  /// Antigravity-only suggested prompts, nonblank and unique, emitted in
  /// authored order.
  final List<String>? suggestedPrompts;
}

/// One additional package file an import relocates into the package tree,
/// for example a verified `./`-relative MCP command dependency published
/// under `mcp/<server>/`. [path] is package-relative with `/` separators.
final class PluginSupportingFile {
  const PluginSupportingFile({required this.path, required this.bytes});

  /// The package-relative path.
  final String path;

  /// The exact file content.
  final List<int> bytes;
}

/// The authored core of one plugin package: the metadata core, the Skill
/// trees, the MCP server entries, and any relocated supporting files.
/// `PluginPackageEmitter` turns this into one target's exact package file
/// tree.
final class PluginPackageSource {
  new({
    required this.metadata,
    List<PluginSkill> skills = const <PluginSkill>[],
    List<PluginMcpServer> mcpServers = const <PluginMcpServer>[],
    List<PluginSupportingFile> supportingFiles = const <PluginSupportingFile>[],
    List<PluginAuthoredSkill> authoredSkills = const <PluginAuthoredSkill>[],
    List<PluginAuthoredAgent> agents = const <PluginAuthoredAgent>[],
    this.presentation,
  }) : skills = List<PluginSkill>.unmodifiable(skills),
       mcpServers = List<PluginMcpServer>.unmodifiable(mcpServers),
       supportingFiles = List<PluginSupportingFile>.unmodifiable(
         supportingFiles,
       ),
       authoredSkills = List<PluginAuthoredSkill>.unmodifiable(authoredSkills),
       agents = List<PluginAuthoredAgent>.unmodifiable(agents);

  /// The manifest metadata.
  final PluginMetadata metadata;

  /// The authored Skills, each becoming `skills/<name>/`.
  final List<PluginSkill> skills;

  /// The authored MCP servers, emitted into the target's MCP file when
  /// non-empty.
  final List<PluginMcpServer> mcpServers;

  /// Relocated files an import verified and the operator approved, emitted
  /// at their package-relative paths outside `skills/`.
  final List<PluginSupportingFile> supportingFiles;

  /// Fresh Skills authored through creation forms, each becoming
  /// `skills/<name>/` with a generated `SKILL.md` frontmatter envelope
  /// around the exact body bytes plus any supporting files.
  final List<PluginAuthoredSkill> authoredSkills;

  /// Fresh native Agents authored through creation forms, emitted only on
  /// targets whose envelope supports them.
  final List<PluginAuthoredAgent> agents;

  /// The opt-in target presentation core, or null when the presentation
  /// gate was declined.
  final PluginTargetPresentation? presentation;
}
