import 'package:dio/dio.dart';
import 'package:dio_network/src/network/redact_uri.dart';
import 'package:flutter/foundation.dart';
import 'package:observability/observability.dart';

/// Permanent network observability interceptor (#100), replacing the
/// temporary `DevLogInterceptor` (#101).
///
/// Installed first in every per-server Dio stack so it observes each
/// outgoing request and its resolution. Redaction is strict and
/// non-negotiable: it logs the method, the fully resolved URI (baseUrl +
/// path) with query, fragment, and userInfo stripped (see [redactUri]),
/// and either the response status or the transport error type — and NEVER
/// request/response bodies, headers, query parameters, passwords, or
/// tokens.
///
/// Levels follow the #100 buckets. Note the per-server Dio sets
/// `validateStatus: (_) => true`, so a 4xx/5xx comes back as a normal
/// [Response] (it never throws) — the levels are split accordingly:
/// - request/response at **debug**, gated by `traceRequests` (default:
///   non-release builds), so a product build's console and breadcrumb ring
///   are not flooded with a line per request;
/// - a **5xx** response at **warn**, always (ungated) — a genuine server
///   fault that must survive a release build, where the debug trace is
///   suppressed;
/// - a **transport-layer failure** — no response at all (connection
///   refused/reset, DNS, TLS) or a timeout — at **error**, always. That is
///   the seam that used to vanish silently (a "backend saw no connection"
///   symptom with nothing logged).
///
/// 4xx responses are deliberately left to the debug trace plus the feature
/// layer's semantic logging (e.g. `AuthBloc` categorises a 401 as an
/// invalid-credentials warning), so expected rejections are not
/// double-logged at the transport layer.
class NetworkLogInterceptor extends Interceptor {
  NetworkLogInterceptor({BgeLogger? logger, bool? traceRequests})
    : _logger = logger ?? BgeLogger('bge.network'),
      _traceRequests = traceRequests ?? !kReleaseMode;

  final BgeLogger _logger;
  final bool _traceRequests;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    if (_traceRequests) {
      _logger.debug(
        'HTTP request',
        context: {
          'method': options.method,
          // Resolved absolute URI, redacted. baseUrl/path are deliberately
          // NOT logged verbatim: baseUrl can carry userInfo and a
          // hand-appended path can carry a query string, either of which
          // would breach the redaction contract.
          'uri': redactUri(options.uri),
        },
      );
    }
    handler.next(options);
  }

  @override
  void onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) {
    final status = response.statusCode;
    if (status != null && status >= 500) {
      // A 5xx arrives here (not onError) because the factory sets
      // validateStatus:(_)=>true. Log it at warn, ALWAYS — this is the
      // failed-response signal that must survive a release build, where the
      // debug request/response trace is suppressed.
      _logger.warn(
        'HTTP server error response',
        context: {
          'method': response.requestOptions.method,
          'uri': redactUri(response.requestOptions.uri),
          'status': status,
        },
      );
    } else if (_traceRequests) {
      _logger.debug(
        'HTTP response',
        context: {
          'method': response.requestOptions.method,
          'uri': redactUri(response.requestOptions.uri),
          'status': status,
        },
      );
    }
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    // Transport-level failures ONLY: no response at all (connection
    // refused/reset, DNS, TLS) or a timeout. HTTP error *responses* (4xx/
    // 5xx) do NOT reach here — the factory sets validateStatus:(_)=>true,
    // so they arrive through onResponse (5xx logged there at warn).
    _logger.error(
      'HTTP transport failure (no response)',
      // Log the underlying transport error (e.g. a SocketException), NOT
      // the DioException itself: it carries RequestOptions — headers
      // (including the bearer token) and body — which a verbose sink could
      // serialise, breaching the redaction contract. The failure kind is
      // surfaced via dio_error_type. The error's own text may name the
      // request URI with its query (`HttpException` does), so it is logged
      // as its type and its text with every URI reduced by [redactUri].
      error: _redactedError(err.error),
      stackTrace: err.stackTrace,
      context: {
        'method': err.requestOptions.method,
        'uri': redactUri(err.requestOptions.uri),
        'dio_error_type': err.type.name,
        'status': err.response?.statusCode,
      },
    );
    handler.next(err);
  }
}

/// A URI inside an error's text: a scheme, `://`, and everything up to
/// whitespace or a mark no URI holds (`"`, `<`, `>`).
///
/// A comma, semicolon or bracket doesn't end it, since each is valid in a URI:
/// the rest of a query that held one would stay in the text.
final RegExp _uriInText = RegExp(r'[A-Za-z][A-Za-z0-9+.\-]*://[^\s"<>]+');

/// [error] as something a sink can print without the query, fragment or
/// userInfo of any URI its text names, or null when there is no error.
///
/// `dart:io`'s `HttpException` prints `uri = <the whole request URI>`, query
/// included, and a request's query can carry what the caller keeps private (a
/// copy removal's date and reason, #1134). Nothing here imports `dart:io`,
/// because this file is compiled for the web too: the text is read, whatever
/// type produced it, and `runtimeType` names the type.
Object? _redactedError(Object? error) {
  if (error == null) return null;
  // On a decode failure a FormatException's source is the response body.
  final text = '${Redaction.withoutSource(error)}';
  return _RedactedTransportError(
    // The type is the diagnosis a transport error offers beside its text.
    '${error.runtimeType}',
    text.replaceAllMapped(_uriInText, (match) {
      final found = match.group(0)!;
      // Text that wraps a URI in brackets, or goes on or ends a sentence after
      // it, leaves the wrapper's closing mark and the punctuation inside the
      // match: they are not the URI's, so they stay out of it, and in the
      // text. A bracket the URI opened itself, an IPv6 host's, stays.
      var end = found.length;
      while (end > 0 && _isClosingMark(found, end)) {
        end--;
      }
      final uri = Uri.tryParse(found.substring(0, end));
      // A second URI run on after the first one is the first one's path, and
      // its userInfo would be logged with it, so neither is named.
      final redacted = uri == null || uri.path.contains('://')
          ? '<uri>'
          : redactUri(uri);
      return '$redacted${found.substring(end)}';
    }),
  );
}

/// Whether the last character of `text.substring(0, end)` is a mark that
/// closes a wrapper or punctuates a sentence, rather than part of the URI.
bool _isClosingMark(String text, int end) {
  final mark = text[end - 1];
  if ('.!?:,;'.contains(mark)) return true;
  final opener = switch (mark) {
    ')' => '(',
    ']' => '[',
    '}' => '{',
    _ => null,
  };
  if (opener == null) return false;
  final head = text.substring(0, end);
  return mark.allMatches(head).length > opener.allMatches(head).length;
}

/// What [_redactedError] logs: a transport error's type and its redacted text.
final class _RedactedTransportError {
  const _RedactedTransportError(this.type, this.text);

  final String type;
  final String text;

  /// The text already starts with the type for a `toString` that names it, as
  /// `HttpException` does; it is not repeated then.
  @override
  String toString() => text.startsWith(type) ? text : '$type: $text';
}
