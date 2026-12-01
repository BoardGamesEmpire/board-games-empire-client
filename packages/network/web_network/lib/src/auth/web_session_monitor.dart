import 'dart:async';

import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart'
    show AuthStateAuthenticated, AuthStateUnknown;
import 'package:observability/observability.dart';

import 'package:web_network/src/auth/session_channel.dart';
import 'package:web_network/src/auth/web_auth_repository_impl.dart';

/// Keeps one tab's session in step with the cookie every tab shares (#432).
///
/// The session is an httpOnly cookie every tab of the origin sends, while
/// each tab's idea of who is signed in lives in its own memory. A sign-in in
/// one tab moved the cookie under the others, which went on presenting the
/// previous user while every request they made acted as the new one.
///
/// Three things now reach a tab:
///
/// - **A broadcast** from another tab, over [SessionChannel]. A sign-out
///   ends the session here with the latch up
///   ([WebAuthRepositoryImpl.signedOutInAnotherTab]); a sign-in counts as a
///   grant and re-reads the cookie
///   ([WebAuthRepositoryImpl.signedInInAnotherTab]). A cleared cookie only
///   re-reads it ([WebAuthRepositoryImpl.cookieClearedInAnotherTab], #552).
///   This tab's own changes go out the same way.
/// - **The page regaining attention** — focus, or turning visible. Delivery
///   is not guaranteed to a frozen or discarded page, so this re-reads the
///   cookie as the backstop. Not past a sign-out heard here, though: its
///   latch refuses every read until a grant, so a tab that then misses the
///   sign-in broadcast stays on the sign-in form over the new session. That
///   fails closed, and the alternative is a re-read adopting a cookie the
///   other tab's revocation may have failed to end. Nor past a session ended
///   in this tab only ([WebAuthRepositoryImpl.endSessionHere], #541), whose
///   cookie is live and which this tab could not start, unless a sign-in
///   heard since, which the cookie may now be, is still to be read.
/// - **[confirm]**, asked by work about to send as the session, and again by
///   work about to use what came back ([SessionIdentityGuard] lists both).
///
/// A re-read moves the repository to whatever the cookie says. `AuthBloc`
/// mirrors the repository, so a new user reaches the shell, which switches
/// sessions; nothing here touches the UI.
///
/// Below the widget tree on purpose, so no route's placement can leave a
/// tab out. The resume revalidation is a widget in the auth shell, and
/// missed the routes outside it until every signed-in route moved inside
/// (#145, #414).
///
/// ## What [confirm] leaves open
///
/// - **A cookie that moved unheard.** [confirm] answers from what this tab
///   last heard, so a cookie that moved since still passes: for as long as
///   the broadcast takes to arrive or, where it is missed, until the page
///   regains attention.
/// - **A change heard once a caller was answered.** A caller does not send in
///   the turn it is answered in, so a change heard before the request leaves
///   does not stop it. Asking again before its answer is used drops only the
///   answer (#587).
/// - **A search confirmed before its socket was ready,** the longest such
///   wait: up to `RealtimeConnection.connectTimeout` (#666).
/// - **A cookie that moved away and back** while a request was out. Each
///   question is whose the session is now, so both are confirmed, though the
///   server answered as another user.
/// - **A socket that connected on a moved cookie.** It keeps the user it
///   connected as until it reconnects, though the cookie is confirmed (#666).
///
/// Only the server can close the first two, and the fourth where the move was
/// unheard: backend#793 lets a request name the user it means to act as.
class WebSessionMonitor implements SessionIdentityGuard, Disposable {
  WebSessionMonitor({
    required this._repository,
    required this._channel,
    required Stream<void> attention,
    Duration Function()? elapsed,
  }) : _elapsed = elapsed ?? _stopwatch() {
    _subscriptions
      ..add(_channel.changes.listen(_onBroadcast))
      ..add(_repository.localChanges.listen(_onLocalChange))
      ..add(attention.listen((_) => _onAttention()))
      ..add(_repository.sessionReadsSettled.listen((_) => _onReadsSettled()));
  }

  /// How long a failed read of the session answers [confirm] for.
  ///
  /// Short enough that a retry a user makes is rarely met by it, and long
  /// enough that one tab's polls and retries stay far below the server's rate
  /// limit on session reads: a hundred in ten seconds by default, shared by
  /// every tab behind one address.
  static const Duration failedReadHold = Duration(seconds: 2);

  final WebAuthRepositoryImpl _repository;
  final SessionChannel _channel;

  /// Time since this began, which no change of the clock moves.
  final Duration Function() _elapsed;
  final List<StreamSubscription<Object?>> _subscriptions = [];
  final BgeLogger _log = BgeLogger('bge.web.auth.session_monitor');

  /// Moves on every event that can change whose cookie this is: the page
  /// regaining attention, and a broadcast. A read only counts towards
  /// [_verified] if no event landed while it was out.
  int _epoch = 0;

  /// Whether a read of the session finished since the last event, so the
  /// repository's state is the cookie's answer rather than an older one.
  ///
  /// A read that finishes while the repository has one of its own pending
  /// ([WebAuthRepositoryImpl.sessionReadPending]) does not count. That one may
  /// have left before the event, and its older answer land afterwards (#552).
  bool _verified = false;

  /// The read every caller of the current epoch shares.
  Future<void>? _inFlight;
  int _inFlightEpoch = -1;

  /// When the last read of this epoch failed. Null once one succeeds, and from
  /// the next event or change of this tab's own.
  Duration? _failedAt;

  /// Whether an event is owed a read, to be paid once the session reads out
  /// have settled ([_onReadsSettled]).
  bool _rereadOwed = false;

  /// Whether the cookie is [userId]'s, by the repository's state once a read
  /// since the last event has settled it.
  ///
  /// Calls made together share one read, and the answer holds until the
  /// page regains attention or a broadcast arrives. So the first request
  /// after either waits for a read of the session, and once one succeeds
  /// those after it wait for no round trip. While reads fail, no request is
  /// sent. One given while the repository has a session read of its own
  /// pending is not held at all, and the next call reads again ([_verified]).
  /// A failed read answers the calls of the next [failedReadHold] too, unless
  /// an event or a change of this tab's own comes first, and a call after that
  /// reads again. A page load's first data request waits too, for a second
  /// read after the startup check's, which verifies nothing here. This tab's
  /// own sign-in and sign-out need no read: they set the repository's state
  /// from the cookie they changed.
  ///
  /// The read goes over the server's own Dio and must never pass the session
  /// gate, which asks this and would wait on itself (#587).
  ///
  /// It waits one task before looking. The rehydrate trigger hears focus
  /// through Flutter's lifecycle and this class through its own listener,
  /// both inside one dispatch, and which runs first is up to the engine. A
  /// hydrate the trigger starts can therefore ask before this has heard the
  /// event that voids the answer it holds. A task later, every listener of
  /// that dispatch has run.
  @override
  Future<SessionConfirmation> confirm(String userId) async {
    await Future<void>.delayed(Duration.zero);
    while (true) {
      final epoch = _epoch;
      if (!_verified) {
        if (_holdingOff) return SessionConfirmation.unanswered;
        try {
          await _sharedRead();
        } on Object catch (error) {
          _log.warn(
            'Could not confirm whose session this is; the caller holds off',
            context: {'cause': error.runtimeType.toString()},
          );
          return SessionConfirmation.unanswered;
        }
      }
      if (epoch == _epoch) {
        return switch (_repository.currentAuthState) {
          AuthStateAuthenticated(:final session)
              when session.user.id == userId =>
            SessionConfirmation.confirmed,
          _ => SessionConfirmation.notThisUser,
        };
      }
    }
  }

  static Duration Function() _stopwatch() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }

  /// Whether a read that has just failed answers for the next one, which is
  /// then not sent. Not while another is already out: that one is joined.
  bool get _holdingOff {
    final failedAt = _failedAt;
    return failedAt != null &&
        _elapsed() - failedAt < failedReadHold &&
        (_inFlight == null || _inFlightEpoch != _epoch);
  }

  void _invalidate() {
    _epoch += 1;
    _verified = false;
    _failedAt = null;
  }

  /// Reads the session, or joins a read already asked for since the last
  /// event.
  ///
  /// A read from before an event is not joined, and not raced either: the new
  /// one waits for it. Two reads out at once could resolve out of order, and
  /// the older answer would then overwrite the newer in the repository.
  Future<void> _sharedRead() {
    final epoch = _epoch;
    final pending = _inFlight;
    if (pending != null && _inFlightEpoch == epoch) return pending;

    late final Future<void> read;
    read = _readAfterPrevious(pending, epoch).whenComplete(() {
      if (identical(_inFlight, read)) _inFlight = null;
    });
    _inFlight = read;
    _inFlightEpoch = epoch;
    return read;
  }

  Future<void> _readAfterPrevious(Future<void>? previous, int epoch) async {
    if (previous != null) {
      // Its own callers hear how it ended.
      await previous.then<void>((_) {}, onError: (Object _) {});
    }
    try {
      await _repository.rereadSession();
    } on Object {
      if (epoch == _epoch) _failedAt = _elapsed();
      rethrow;
    }
    if (epoch != _epoch) return;
    _failedAt = null;
    if (!_repository.sessionReadPending) _verified = true;
  }

  // A sign-in here starts a session whose first reads go out at once, and an
  // older failure says nothing about it.
  void _onLocalChange(SessionChange change) {
    _failedAt = null;
    _channel.post(change);
  }

  void _onBroadcast(SessionChange change) {
    _invalidate();
    switch (change) {
      case SessionChange.signedOut:
        _repository.signedOutInAnotherTab();
      case SessionChange.signedIn:
        _repository.signedInInAnotherTab();
        unawaited(_rereadAfterEvent());
      case SessionChange.cookieCleared:
        _repository.cookieClearedInAnotherTab();
        // Every ordinary sign-out reaches a tab already latched by it, where
        // the read would only be refused. Nothing is owed either: the tab is
        // signed out, and whatever signs it in again reads for itself. A
        // sign-in here during its own sign-out is read when that resolves.
        if (!_repository.refusesSessionReads) unawaited(_rereadAfterEvent());
    }
  }

  // Every event is a separate return to the page: the bindings already fold
  // the visibilitychange and focus of one return into one. A read still out
  // from an earlier return may have left before the cookie changed, so it
  // cannot answer for this one.
  //
  // Except the startup check's, still to decide: that read is fresh enough
  // for a return to the page, so it is owed no other.
  void _onAttention() {
    _invalidate();
    if (_repository.sessionReadPending &&
        _repository.currentAuthState is AuthStateUnknown) {
      return;
    }
    unawaited(_rereadAfterEvent());
  }

  /// Pays the read an event was owed, now that the session reads out have
  /// settled, failed or not.
  ///
  /// Whoever asked for those reads has heard how they ended by now
  /// ([WebAuthRepositoryImpl.sessionReadsSettled]), and the read this starts
  /// is a round trip later. A startup check that failed still has to ask for
  /// a cached session, which on web answers at once
  /// ([WebAuthRepositoryImpl.restoreCachedSession], until #144). So the check
  /// has ended by the time this read lands, and the bloc mirrors the
  /// repository again. A slower restore would need the settle to wait for it.
  ///
  /// A read that then fails is not owed again: the next event reads.
  void _onReadsSettled() {
    if (!_rereadOwed) return;
    _rereadOwed = false;
    unawaited(_rereadAfterEvent());
  }

  /// Re-reads the session, which moves the repository to whatever the cookie
  /// now says, or owes that read while the repository has one of its own
  /// pending ([WebAuthRepositoryImpl.sessionReadPending]).
  ///
  /// That read may be the startup check's. `AuthBloc` ignores the repository
  /// until that check ends, so a read landing first would move the
  /// repository and leave the bloc behind, and nothing would bring them back
  /// together. The check's own answer cannot stand in for this one: it may
  /// have left before the event's cookie existed.
  ///
  /// A check the user asks for again can still start while this read is out.
  /// This read is then owed once more, for the bloc to hear should that
  /// check fail.
  Future<void> _rereadAfterEvent() async {
    if (_repository.sessionReadPending) {
      _rereadOwed = true;
      return;
    }
    try {
      await _sharedRead();
      if (_repository.sessionReadPending) _rereadOwed = true;
    } on Object catch (error) {
      _log.warn(
        'Could not re-read the session; this tab keeps its current state',
        context: {'cause': error.runtimeType.toString()},
      );
    }
  }

  @override
  Future<void> onDispose() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    await _channel.close();
  }
}
