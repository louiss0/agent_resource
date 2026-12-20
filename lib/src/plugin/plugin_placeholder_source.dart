import 'dart:convert';

import '../mcp/mcp_types.dart';
import 'plugin_package_source.dart';
import 'plugin_target.dart';

/// Builds the deterministic inert placeholder [PluginPackageSource] for
/// `--no-interactive` creation.
///
/// Placeholders are author-only skeletons: they carry clearly marked
/// placeholder frontmatter and bodies rather than executable instructions,
/// and the MCP entries never name a real executable, connect to a real
/// endpoint, or include credentials. No supporting files, metadata beyond
/// the positional description, presentation, icons, or logos are
/// synthesized. Output built from this source is incomplete and may fail
/// `plugin validate` until edited; the command surface owns stating that
/// plainly to the user.
final class const PluginPlaceholderSourceBuilder() {
  /// Builds the placeholder source for [target] from the committed
  /// resource names. [description] is the optional positional manifest
  /// description.
  ///
  /// Resource names are validated and de-duplicated here with the same
  /// rules the emitter enforces; Agents are invalid for the generic
  /// target. Blank names are rejected.
  PluginPackageSource build({
    required String name,
    required PluginTarget target,
    String? description,
    List<String> skillNames = const <String>[],
    List<String> agentNames = const <String>[],
    List<String> mcpNames = const <String>[],
  }) {
    if (agentNames.isNotEmpty && !target.supportsAgents) {
      throw ArgumentError('The generic target cannot express native Agents.');
    }
    return PluginPackageSource(
      metadata: PluginMetadata(
        name: name,
        description: description == null || description.isEmpty
            ? null
            : description,
      ),
      authoredSkills: <PluginAuthoredSkill>[
        for (final skill in skillNames)
          PluginAuthoredSkill(
            name: skill,
            description:
                'Placeholder for the "$skill" skill; replace '
                'this description before use.',
            bodyBytes: utf8.encode(_skillPlaceholderBody(skill)),
          ),
      ],
      agents: <PluginAuthoredAgent>[
        for (final agent in agentNames)
          PluginAuthoredAgent(
            name: agent,
            description:
                'Placeholder for the "$agent" agent; replace '
                'this description before use.',
            bodyBytes: utf8.encode(_agentPlaceholderBody(agent)),
          ),
      ],
      mcpServers: <PluginMcpServer>[
        for (final server in mcpNames)
          PluginMcpServer(
            name: server,
            transport: McpTransport.stdio,
            command: 'placeholder-$server-do-not-run',
          ),
      ],
    );
  }

  static String _skillPlaceholderBody(String name) =>
      '\n'
      'PLACEHOLDER SKILL: "$name"\n'
      '\n'
      'This file is an inert scaffold placeholder, not executable\n'
      'instructions. Replace this body with real instructions before\n'
      'relying on the package; `plugin validate` may fail until edited.\n';

  static String _agentPlaceholderBody(String name) =>
      '\n'
      'PLACEHOLDER AGENT: "$name"\n'
      '\n'
      'This file is an inert scaffold placeholder, not executable\n'
      'instructions. Replace this body with real instructions before\n'
      'relying on the package; `plugin validate` may fail until edited.\n';
}
