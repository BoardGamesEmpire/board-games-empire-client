import 'package:dio/dio.dart';
import 'package:interfaces/services.dart';
import 'package:network_interface/network_interface.dart';

/// Feeds server `Date` headers to the per-server [ClockSkewRecorder]
/// (#12).
///
/// Lives in the shared interceptor stack built by `DioFactory`, so every
/// repository sharing the server's [Dio] contributes skew samples for
/// free — the `Date` header is HTTP-spec mandatory on most responses, so
/// no dedicated calibration request is ever needed.
///
/// [onRequest] stamps the raw local send time into [RequestOptions.extra]
/// under [sentAtKey]; [onResponse] pairs it with the raw local receive
/// time and the parsed `Date` header and reports one sample. The
/// estimator (not this interceptor) owns midpoint math, smoothing, and
/// sample hygiene — this class only extracts and forwards.
///
/// ## Measurement window
///
/// Installed **last** in the interceptor stack, so the send stamp is
/// taken after `TokenInterceptor`'s async token-storage read — the only
/// non-trivial pre-dispatch latency — and immediately before Dio hands
/// the request to the adapter. That ordering constraint is native-only:
/// the web stack has no `TokenInterceptor`, and everything ahead of this
/// there — `NetworkLogInterceptor` (#282) and Dio's own
/// `ImplyContentTypeInterceptor` — is synchronous, so nothing async
/// precedes the stamp on that platform either. A web user session's copy
/// of the stack does wait, on the session guard (#587), in an interceptor
/// placed first for this reason: the stamp is taken after that wait. Its
/// second wait, before the answer is handed over, is placed last, behind
/// the receive stamp.
///
/// Residual widening of the measured window
/// (serialization, TCP dispatch) is sub-millisecond and shifts the
/// midpoint slightly *earlier* than the server's `Date` generation
/// instant, a systematic error orders of magnitude below both the
/// header's one-second resolution and the estimator's correction
/// deadband — this service targets minute-scale skew, not NTP-grade
/// precision.
///
/// Responses without a `Date` header, with an unparsable value, or whose
/// request somehow lost its send stamp are skipped silently: absence of
/// a sample is a supported state ([ClockService.skewEstimate] stays
/// `null` and the local clock is used uncorrected).
///
/// `onError` is deliberately not overridden: the per-server Dio sets
/// `validateStatus: (_) => true`, so every HTTP response — including
/// 4xx/5xx — arrives through [onResponse]; only transport failures
/// (which carry no headers) reach the error path.
///
/// Web-safe, and installed on web: `Date` parsing uses the pure-Dart
/// [tryParseHttpDate] (IMF-fixdate only) rather than `dart:io`'s
/// `HttpDate`, so this class compiles for web as well as native.
/// `registerServerNetworkWeb` installs it in the web stack's shared Dio
/// (#118), behind `NetworkLogInterceptor` (#282) and ahead of the
/// web-only unreadable-`Date` diagnostic (#281) — but with no
/// `TokenInterceptor` to sit behind, since the browser owns the session
/// cookie.
///
/// Web reads the header because that stack addresses the browser's own
/// origin, where no CORS filtering applies. A cross-origin deployment
/// would need `Access-Control-Expose-Headers: Date` from the server,
/// and without it the estimate simply stays `null` — the same supported
/// degraded state as a response with no `Date` at all.
class ClockSkewInterceptor extends Interceptor {
  /// Creates the interceptor.
  ///
  /// [nowUtc] injects the raw local clock for tests; production uses
  /// `DateTime.now().toUtc()`. Stamps are deliberately the **raw**
  /// clock, never [ClockService.nowUtc] — the estimator compares raw
  /// local time to server time, and correcting the inputs with the
  /// output would feed the estimate back into itself.
  ClockSkewInterceptor({required this._recorder, DateTime Function()? nowUtc})
    : _nowUtc = nowUtc ?? _systemNowUtc;

  static DateTime _systemNowUtc() => DateTime.now().toUtc();

  /// [RequestOptions.extra] key carrying the raw local UTC send stamp.
  static const String sentAtKey = 'bge_clock_skew_sent_at';

  /// Dio normalizes response header names to lowercase.
  static const String _dateHeader = 'date';

  final ClockSkewRecorder _recorder;
  final DateTime Function() _nowUtc;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    // Re-stamped on every pass, so a retried request measures its own
    // round trip rather than the original attempt's.
    options.extra[sentAtKey] = _nowUtc();
    handler.next(options);
  }

  @override
  void onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) {
    _record(response);
    handler.next(response);
  }

  void _record(Response<dynamic> response) {
    final header = response.headers.value(_dateHeader);
    if (header == null) return;

    final sentAt = response.requestOptions.extra[sentAtKey];
    if (sentAt is! DateTime) return;

    // Malformed or obsolete-format Date headers yield null: skip the
    // sample without any exception handling.
    final serverDate = tryParseHttpDate(header);
    if (serverDate == null) return;

    _recorder.recordSample(
      serverDate: serverDate,
      requestSentAt: sentAt,
      responseReceivedAt: _nowUtc(),
    );
  }
}
