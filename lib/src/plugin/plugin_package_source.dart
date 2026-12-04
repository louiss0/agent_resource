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
  }) : skills = List<PluginSkill>.unmodifiable(skills),
       mcpServers = List<PluginMcpServer>.unmodifiable(mcpServers),
       supportingFiles = List<PluginSupportingFile>.unmodifiable(
         supportingFiles,
       );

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
}
