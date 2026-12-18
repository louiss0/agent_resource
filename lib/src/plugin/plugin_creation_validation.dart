/// Shared validation helpers for plugin creation forms and emission.
///
/// These functions are application-owned domain validation: the Noctua
/// form surfaces attach them to fields, and the emitter re-enforces the
/// same rules so invalid cross-target or unsafe shapes fail before any
/// package bytes are produced.
library;

/// Returns null when [value] is a strict absolute HTTP(S) URL without
/// userinfo or a fragment, otherwise a message stating the violation.
///
/// This is the shared absolute HTTP(S) base rule. Creation-authored
/// presentation URLs use the stricter [strictPluginHttpsUrlError] rule;
/// MCP endpoint validation layers its localhost policy on this base rule.
String? strictPluginUrlError(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null || !uri.isAbsolute) {
    return 'The URL must be an absolute HTTP(S) URL.';
  }
  if (uri.scheme != 'https' && uri.scheme != 'http') {
    return 'The URL must use the http or https scheme.';
  }
  if (uri.host.isEmpty) {
    return 'The URL must name a host.';
  }
  if (uri.userInfo.isNotEmpty) {
    return 'The URL must not carry userinfo.';
  }
  if (uri.hasFragment) {
    return 'The URL must not carry a fragment.';
  }
  return null;
}

/// Returns null when [value] is the stricter HTTPS-only presentation URL
/// required for creation-authored harness presentation metadata.
///
/// The broader [strictPluginUrlError] rule is retained for MCP endpoints,
/// where loopback HTTP is meaningful. Harness directory-listing presentation
/// URLs are public references and therefore do not use plain HTTP.
String? strictPluginHttpsUrlError(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null || !uri.isAbsolute) {
    return 'The URL must be an absolute HTTPS URL.';
  }
  if (uri.scheme != 'https') {
    return 'The URL must use the https scheme.';
  }
  if (uri.host.isEmpty) {
    return 'The URL must name a host.';
  }
  if (uri.userInfo.isNotEmpty) {
    return 'The URL must not carry userinfo.';
  }
  if (uri.hasFragment) {
    return 'The URL must not carry a fragment.';
  }
  return null;
}

/// Documented image extensions accepted for creation-authored icon/logo
/// package references. Validation is lexical only; image bytes are copied
/// inertly and are never decoded.
const pluginPresentationAssetImageExtensions = <String>{
  '.png',
  '.svg',
  '.jpg',
  '.jpeg',
  '.webp',
};

/// Whether [path] ends in one documented image extension, case-insensitively.
bool hasPluginPresentationAssetImageExtension(String path) {
  final lower = path.toLowerCase();
  return pluginPresentationAssetImageExtensions.any(lower.endsWith);
}

/// Returns null when [value] is a valid MCP streamable-HTTP endpoint:
/// an absolute HTTP(S) URL without userinfo or fragments, with HTTPS
/// required except for localhost and loopback IP literals.
String? mcpHttpEndpointError(String value) {
  final strict = strictPluginUrlError(value);
  if (strict != null) return strict;
  final uri = Uri.parse(value);
  if (uri.scheme == 'https') return null;
  final host = uri.host;
  if (host == 'localhost' ||
      host == '127.0.0.1' ||
      host == '::1' ||
      host == '[::1]' ||
      host.startsWith('127.')) {
    return null;
  }
  return 'The URL must use https except for localhost or loopback '
      'addresses.';
}

/// Whether [name] is a valid HTTP field (header) name: one or more
/// RFC 9110 token characters.
bool isValidHttpFieldName(String name) =>
    name.isNotEmpty && RegExp(r"^[!#$%&'*+\-.0-9A-Z^_`a-z|~]+$").hasMatch(name);

/// One parsed `KEY=VALUE` entry from a newline-delimited key/value list.
final class PluginKeyValueEntry {
  const PluginKeyValueEntry({required this.key, required this.value});

  /// The key before the first `=`; always nonblank.
  final String key;

  /// The value after the first `=`; may be empty or contain further `=`.
  final String value;
}

/// Parses one `KEY=VALUE` line. Returns null when the line contains no
/// `=` or the key before the first `=` is blank.
PluginKeyValueEntry? parsePluginKeyValueEntry(String line) {
  final index = line.indexOf('=');
  if (index < 0) return null;
  final key = line.substring(0, index);
  if (key.trim().isEmpty) return null;
  return PluginKeyValueEntry(key: key, value: line.substring(index + 1));
}
