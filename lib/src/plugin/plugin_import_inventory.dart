import 'dart:convert';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;

/// Resource kind discovered during container inventory.
enum PluginInventoryKind { skill, agent, mcpServer }

/// One discovered resource candidate in a container inventory.
///
/// Candidates are never selected by default; operators select explicitly
/// using source- and kind-qualified [qualifiedId] values.
final class PluginInventoryItem {
  const PluginInventoryItem({
    required this.kind,
    required this.relativePath,
    this.entryKey,
  });

  final PluginInventoryKind kind;
  final String relativePath;
  final String? entryKey;

  String get qualifiedId {
    return switch (kind) {
      PluginInventoryKind.skill => 'skill:$relativePath',
      PluginInventoryKind.agent => 'agent:$relativePath',
      PluginInventoryKind.mcpServer => 'mcp:$relativePath#${entryKey ?? ''}',
    };
  }
}

/// Result of a bounded recursive container inventory scan.
final class PluginInventoryResult {
  PluginInventoryResult({
    required List<PluginInventoryItem> items,
    required this.scannedDirectories,
    required this.truncated,
  }) : items = List<PluginInventoryItem>.unmodifiable(items);

  final List<PluginInventoryItem> items;
  final int scannedDirectories;
  final bool truncated;
}

/// Recursively scans [rootPath] for skill directories, agent files, and MCP
/// configuration documents within [maxDepth] and [maxEntries] budgets.
PluginInventoryResult scanPluginImportContainer(
  String rootPath, {
  int maxDepth = 8,
  int maxEntries = 500,
  fslib.FileSystem fileSystem = const local.LocalFileSystem(),
}) {
  final pathContext = fileSystem.path;
  final root = pathContext.canonicalize(rootPath);
  final items = <PluginInventoryItem>[];
  var scannedDirs = 0;
  var seenEntries = 0;
  var depthTruncated = false;
  var budgetExhausted = false;

  void visit(fslib.Directory dir, int depth) {
    if (budgetExhausted) return;
    // Depth overflow prunes only this branch; siblings keep scanning so a
    // resource the operator knows exists elsewhere is still discovered.
    if (depth > maxDepth) {
      depthTruncated = true;
      return;
    }
    scannedDirs++;
    final entries = dir.listSync(followLinks: false);
    for (final entity in entries) {
      seenEntries++;
      if (seenEntries > maxEntries) {
        budgetExhausted = true;
        return;
      }
      final name = pathContext.basename(entity.path);
      if (name == '.git') continue;
      final rel = pathContext
          .split(pathContext.relative(entity.path, from: root))
          .join('/');

      if (entity is fslib.Directory) {
        final skillMd = fileSystem.file(
          pathContext.join(entity.path, 'SKILL.md'),
        );
        if (skillMd.existsSync()) {
          items.add(
            PluginInventoryItem(
              kind: PluginInventoryKind.skill,
              relativePath: rel,
            ),
          );
        }
        visit(entity, depth + 1);
      } else if (entity is fslib.File) {
        if (name.endsWith('.md') && name != 'SKILL.md') {
          final text = entity.readAsStringSync();
          if (text.startsWith('---') &&
              text.contains('\nname:') &&
              text.contains('\ndescription:')) {
            items.add(
              PluginInventoryItem(
                kind: PluginInventoryKind.agent,
                relativePath: rel,
              ),
            );
          }
        } else if (name.endsWith('.toml')) {
          final text = entity.readAsStringSync();
          if (text.contains('developer_instructions') ||
              text.contains('name =')) {
            items.add(
              PluginInventoryItem(
                kind: PluginInventoryKind.agent,
                relativePath: rel,
              ),
            );
          }
        } else if (name.endsWith('.json')) {
          try {
            final decoded = jsonDecode(entity.readAsStringSync());
            if (decoded is Map && decoded['mcpServers'] is Map) {
              final servers = decoded['mcpServers'] as Map;
              for (final key in servers.keys.whereType<String>()) {
                items.add(
                  PluginInventoryItem(
                    kind: PluginInventoryKind.mcpServer,
                    relativePath: rel,
                    entryKey: key,
                  ),
                );
              }
            }
          } on FormatException {
            // Non-JSON or malformed files are ignored during discovery.
          }
        }
      }
    }
  }

  final rootDir = fileSystem.directory(root);
  if (rootDir.existsSync()) {
    visit(rootDir, 0);
  }
  return PluginInventoryResult(
    items: items,
    scannedDirectories: scannedDirs,
    truncated: depthTruncated || budgetExhausted,
  );
}
