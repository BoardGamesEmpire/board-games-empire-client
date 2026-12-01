import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart' show redactUri;
import 'package:interfaces/orchestration.dart';
import 'package:observability/observability.dart' show BgeLogger;

final BgeLogger _log = BgeLogger('bge.web.network.session_gate');

/// Sends a request only while the session is still that of the user its web
/// user scope belongs to (#587).
///
/// On web every tab shares one session cookie, and a sign-in in another tab
/// moves it to another user under a tab still presenting the first (#432).
/// A request sent then acts as the other user. So this asks the
/// [SessionIdentityGuard] first, for the one user it was built for, and
/// refuses the request on anything but [SessionConfirmation.confirmed].
///
/// Bound to a user and not to whoever is signed in: a screen left over from
/// the previous user after a switch in place holds that user's Dio, and its
/// requests are refused though the new user's session is confirmed.
///
/// ## A refusal
///
/// A [DioException] with no response, of [DioExceptionType.unknown], whose
/// error is a [SessionNotConfirmedException] carrying the guard's answer.
/// Every remote data source reads that as a failure a later try may survive.
/// It is never a timeout type, which the DataGateway interview reads as "the
/// server may still be working".
///
/// The request is rejected without calling the interceptors behind this one,
/// so none of them hears of a request that was never sent, as a request or
/// as a failure: the log records no transport failure for it.
///
/// ## Its place
///
/// First in the list, ahead of Dio's own content-type interceptor and of
/// `ClockSkewInterceptor`, so the send stamp a clock sample starts from is
/// taken after the wait on the guard and not before it. [SessionAnswerGate]
/// is its other half.
///
/// The guard's own read of the session must not pass through here, or the
/// first request would wait on a read that waits on it. It doesn't: the auth
/// repository reads over the server scope's Dio, and this sits only on a user
/// scope's copy.
class SessionRequestGate extends Interceptor {
  /// A gate that asks `guard` whether the session is `userId`'s.
  SessionRequestGate({required this._guard, required this._userId});

  final SessionIdentityGuard _guard;
  final String _userId;

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    final answer = await _ask(_guard, _userId);
    if (answer == SessionConfirmation.confirmed) {
      handler.next(options);
      return;
    }
    handler.reject(
      _refusal(
        options,
        answer,
        'Session not confirmed; the request was not sent',
      ),
    );
  }
}

/// Hands an answer over only while the session is still that of the user its
/// web user scope belongs to (#587): [SessionRequestGate]'s other half.
///
/// The cookie can move while a request is out. Its answer is then another
/// user's, and a caller that kept it would write that user's rows into this
/// user's cache, or forget this user's rows over a refusal meant for the
/// other (#666). So this asks the guard again once the answer is in, and
/// drops it on anything but [SessionConfirmation.confirmed], whatever its
/// status, with the refusal [SessionRequestGate] describes.
///
/// ## A write's answer
///
/// A write has been done by the time its answer is in, and its answer may
/// hold what nothing can ask for again, as an API key's secret is. So where
/// the guard has not answered, this asks it again after each of `asksAgain`,
/// and only then drops it. A session that is not the user's is dropped at
/// once, and a read's answer is never waited for, since a read can be made
/// again. The caller waits meanwhile, as it does for the write.
///
/// A write whose answer is dropped reads as failed, though the server may
/// have saved it.
///
/// An answer that arrives as a failure is asked about too: a Dio whose
/// `validateStatus` throws for a status hands the response over inside a
/// [DioException]. A failure with no response is passed on unasked, since
/// nothing arrived to belong to anyone.
///
/// ## Its place
///
/// Last in the list, so every other interceptor has seen the answer before
/// the wait on the guard: `ClockSkewInterceptor` has taken its receive stamp,
/// and `SessionRejectionInterceptor` has reported a 401. A dropped answer is
/// rejected without calling them again, so the log records no transport
/// failure for a request the server answered.
///
/// ## What stays open
///
/// Two windows. The guard answers from what this tab last heard, so a
/// cookie that moved since, whose broadcast has not arrived, still passes
/// both halves. And a request does not leave in the turn
/// [SessionRequestGate] is answered in: the interceptors behind it run
/// first, each in a turn of its own. A change this tab hears of in that gap
/// does not stop the request, which is sent on the moved cookie, and only
/// its answer is dropped. Only the server can close either, by refusing a
/// request whose session is not the user the client meant (backend#793).
class SessionAnswerGate extends Interceptor {
  /// A gate that asks `guard` whether the session is `userId`'s, and, for a
  /// write's answer, again after each of `asksAgain` while it has not answered.
  SessionAnswerGate({
    required this._guard,
    required this._userId,
    this._asksAgain = defaultAsksAgain,
  });

  /// Each past `WebSessionMonitor.failedReadHold`, so that each is a read of
  /// its own, and together past the ten seconds the server's rate limit on
  /// session reads runs for by default.
  static const List<Duration> defaultAsksAgain = [
    Duration(seconds: 3),
    Duration(seconds: 8),
  ];

  final SessionIdentityGuard _guard;
  final String _userId;
  final List<Duration> _asksAgain;

  @override
  Future<void> onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) async {
    await _passOrRefuse(
      _guard,
      _userId,
      response.requestOptions,
      pass: () => handler.next(response),
      refuse: handler.reject,
      refused: _dropped,
      asksAgain: _asksAgainFor(response.requestOptions),
    );
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    if (err.response == null) {
      handler.next(err);
      return;
    }
    await _passOrRefuse(
      _guard,
      _userId,
      err.requestOptions,
      pass: () => handler.next(err),
      refuse: handler.reject,
      refused: _dropped,
      asksAgain: _asksAgainFor(err.requestOptions),
    );
  }

  /// How long to wait before each further question about the answer to
  /// [options]: none for a read.
  List<Duration> _asksAgainFor(RequestOptions options) =>
      switch (options.method.toUpperCase()) {
        'GET' || 'HEAD' => const [],
        _ => _asksAgain,
      };

  static const String _dropped =
      'Session not confirmed; the answer was dropped';
}

/// Asks [guard] whether the session is [userId]'s, again after each of
/// [asksAgain] while it has not answered. Then calls [pass] where it is and
/// otherwise hands [refuse] the failure [options]' request ends with, logged
/// as [refused].
Future<void> _passOrRefuse(
  SessionIdentityGuard guard,
  String userId,
  RequestOptions options, {
  required void Function() pass,
  required void Function(DioException) refuse,
  required String refused,
  List<Duration> asksAgain = const [],
}) async {
  var answer = await _ask(guard, userId);
  for (final wait in asksAgain) {
    if (answer != SessionConfirmation.unanswered) break;
    await Future<void>.delayed(wait);
    answer = await _ask(guard, userId);
  }
  if (answer == SessionConfirmation.confirmed) {
    pass();
  } else {
    refuse(_refusal(options, answer, refused));
  }
}

/// Sends nothing: what web's server-scope remote data sources go through where
/// a [SessionIdentityGuard] is registered (#587).
///
/// They belong to no user's session, so there is nobody to ask the guard
/// about. A signed-in user's requests go through the remotes of their own user
/// scope, which shadow these. What resolves one is a page built with no user
/// scope live, as between one user's scope closing and the next one's opening
/// during a switch in place. It would keep it, and send as whoever the cookie
/// then belonged to.
///
/// The failure is the one a [SessionRequestGate] refuses with, for a session
/// that is not the user's, and it too is rejected past every interceptor
/// behind it.
class NoSessionGate extends Interceptor {
  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) =>
      handler.reject(
        _refusal(
          options,
          SessionConfirmation.notThisUser,
          'No user session; the request was not sent',
        ),
      );
}

/// The failure a gate ends [options]' request with on [answer], logged as
/// [event].
///
/// The record carries the method, the address as every network record
/// carries it ([redactUri]: no query, fragment or userInfo), and the guard's
/// answer. It names no user: not the one the gate was built for, and not the
/// one the session turned out to be.
DioException _refusal(
  RequestOptions options,
  SessionConfirmation answer,
  String event,
) {
  _log.info(
    event,
    context: {
      'method': options.method,
      'uri': redactUri(options.uri),
      'answer': answer.name,
    },
  );
  return DioException(
    requestOptions: options,
    // Stated, though it is the default: a timeout type here would read as a
    // request that may still be running on the server.
    // ignore: avoid_redundant_argument_values
    type: DioExceptionType.unknown,
    error: SessionNotConfirmedException(answer),
  );
}

/// What [guard] says of [userId]. The guard promises never to throw; one
/// that does has not answered.
///
/// The throw is logged by its type alone: what a broken guard says of itself
/// is not known to leave the user out.
Future<SessionConfirmation> _ask(
  SessionIdentityGuard guard,
  String userId,
) async {
  try {
    return await guard.confirm(userId);
  } on Object catch (error) {
    _log.warn(
      'The session guard threw; the session reads as unanswered',
      context: {'cause': error.runtimeType.toString()},
    );
    return SessionConfirmation.unanswered;
  }
}
