import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:mamba/mamba.dart';

import 'remote_contract.dart';

/// One bounded provider API exchange.
///
/// The body is already capped at [remoteMaxProviderResponseBytes]; headers
/// are lower-cased so callers never depend on platform casing.
final class RemoteProviderHttpResponse {
  const RemoteProviderHttpResponse({
    required this.statusCode,
    required this.headers,
    required this.body,
  });

  /// The HTTP status code of the final response.
  final int statusCode;

  /// The response headers under lower-case names.
  final Map<String, String> headers;

  /// The bounded response body.
  final List<int> body;
}

/// The narrow provider metadata seam.
///
/// The resolver depends on this interface so tests can drive deterministic
/// provider responses without a network. Implementations perform one HTTPS
/// GET, never follow redirects (a redirect is returned to the caller, which
/// refuses it), and bound the body before returning.
abstract interface class RemoteProviderHttpClient {
  /// Performs one HTTPS GET. [timeout] is the remaining review budget; an
  /// exhausted budget is a refusal, not a hang.
  Future<RemoteProviderHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration timeout,
  });
}

/// The dart:io provider metadata client.
///
/// Every exchange creates a short-lived client that is closed on completion,
/// timeout or failure. Redirects are not followed: provider metadata that
/// requires a redirect is refused rather than silently re-targeted.
final class RemoteProviderHttp implements RemoteProviderHttpClient {
  const RemoteProviderHttp();

  @override
  Future<RemoteProviderHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration timeout,
  }) async {
    if (uri.scheme != 'https' || uri.host.isEmpty) {
      throw MambaException(
        'Provider metadata requests require an HTTPS origin.',
        exitCode: 3,
      );
    }
    if (timeout <= Duration.zero) {
      throw MambaException(
        'The remote review deadline elapsed.',
        exitCode: 3,
      );
    }
    final client = HttpClient();
    final timer = Timer(timeout, () => client.close(force: true));
    try {
      final request = await client.getUrl(uri);
      headers.forEach(request.headers.set);
      final response = await request.close();
      final body = await _readBounded(response);
      return RemoteProviderHttpResponse(
        statusCode: response.statusCode,
        headers: _responseHeaders(response),
        body: body,
      );
    } on TimeoutException {
      throw MambaException(
        'The provider metadata deadline elapsed.',
        exitCode: 3,
      );
    } on IOException {
      throw MambaException(
        'The provider metadata request failed.',
        exitCode: 3,
      );
    } finally {
      timer.cancel();
      client.close(force: true);
    }
  }

  static Map<String, String> _responseHeaders(HttpClientResponse response) {
    final headers = <String, String>{};
    response.headers.forEach((name, values) {
      headers[name.toLowerCase()] = values.join(', ');
    });
    return headers;
  }

  static Future<List<int>> _readBounded(HttpClientResponse response) async {
    final builder = BytesBuilder(copy: false);
    var size = 0;
    await for (final chunk in response) {
      size += chunk.length;
      if (size > remoteMaxProviderResponseBytes) {
        throw MambaException(
          'The provider metadata response exceeded its byte limit.',
          exitCode: 3,
        );
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }
}
