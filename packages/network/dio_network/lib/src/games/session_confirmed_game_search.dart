import 'dart:async';

import 'package:dio_network/src/games/game_search_wire.dart';
import 'package:dio_network/src/network/ask_session_guard.dart';
import 'package:interfaces/orchestration.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart' show BgeLogger;

final BgeLogger _log = BgeLogger('bge.network.session_gate');

/// A [GameSearchStreamSource] whose channels search only while the session is
/// still that of the user its user scope belongs to (#666).
///
/// A sign-in in another tab can move the session cookie to another user
/// (#432). The session gate under the remote data sources asks about that
/// before each request and again before its answer is used (#587), on a Dio
/// that a search over the socket never passes. This asks for it, through the
/// [SessionIdentityGuard], and for the one user it was built for, whoever
/// has signed in since.
///
/// Both halves matter. A search sent as another user shows that user's
/// answers here. And an answer that arrives once the session has moved may be
/// another user's: a refusal passed on would forget this user's catalog.
///
/// `RealtimeInstaller` puts this around the session's source where the server
/// scope has a guard. Native has none, and registers the source bare.
///
/// ## One search
///
/// It asks when the stream is listened to, and listens to the search behind
/// it, without which that one sends nothing, only once the guard confirms.
/// From then on it asks again before each answer and each failure is passed
/// on, holding back what comes after until the guard has spoken, so their
/// order is kept. The end of the search holds nothing of anyone's, so it
/// passes unasked, after whatever came before it.
///
/// Anything but [SessionConfirmation.confirmed] ends the search, and cancels
/// the search behind it, and with it the server's, if that is running. What
/// the guard was asked about is dropped. A guard that throws has not answered.
///
/// It ends with [GamesRemoteTransientException], whose cause is a
/// [SessionNotConfirmedException] carrying the guard's answer. A caller reads
/// that as a search that failed, as it reads a REST search the session gate
/// refused, and puts something else in the place of what it showed.
///
/// Except where the guard has not answered and an answer with this server's
/// half finished ([GameSearchProgress.localDone]) was already passed on. That
/// answer was confirmed as this user's and nothing since says otherwise, so
/// the search ends as one the connection dropped does: with the same answer
/// again, its last, marked [GameSearchProgress.cutShort]. A session found to
/// be someone else's, or no one's, still fails the search.
///
/// A listener that pauses holds back both the questions and what they are
/// about. An answer already asked about when it pauses is passed on when it
/// resumes, unasked again: it was confirmed after it arrived, so it is this
/// user's however long it waits.
///
/// Cancelling the subscription cancels the search behind it in the same turn,
/// a question out or not, and whatever the guard then answers changes
/// nothing. Closing the channel ends its searches the same way. A search
/// listened to once it has closed fails as the channel's own does, with
/// [RealtimeUnavailableException], unasked: it is not sent, so no session has
/// a say in it, and that failure is what sends a caller to REST.
///
/// ## What stays open
///
/// `WebSessionMonitor`, in `web_network`, lists it. Two of those are a
/// search's own: a socket that connected on a moved cookie, and a search
/// confirmed before its socket was ready, whose answers are still asked about,
/// and dropped.
final class SessionConfirmedGameSearchSource implements GameSearchStreamSource {
  /// A source that asks `guard` whether the session is `userId`'s, around
  /// `inner`.
  const SessionConfirmedGameSearchSource({
    required this._inner,
    required this._guard,
    required this._userId,
  });

  final GameSearchStreamSource _inner;
  final SessionIdentityGuard _guard;
  final String _userId;

  @override
  GameSearchChannel open() => _ConfirmedChannel(
    _inner.open(),
    () => askSessionGuard(_guard, _userId, log: _log),
  );
}

/// [GameSearchChannel] over another's, each of whose searches asks first: see
/// [SessionConfirmedGameSearchSource].
final class _ConfirmedChannel implements GameSearchChannel {
  _ConfirmedChannel(this._inner, this._ask);

  final GameSearchChannel _inner;
  final Future<SessionConfirmation> Function() _ask;

  /// The searches listened to that haven't ended.
  final Set<_ConfirmedSearch> _running = {};

  bool _closed = false;

  @override
  Stream<GameSearchProgress> search(
    String query, {
    int limit = GamesRemoteDataSource.searchPageSize,
    int offset = 0,
    GameSearchFilter filter = const GameSearchFilter(),
    GameSearchSources sources = const GameSearchSources(),
  }) {
    late final _ConfirmedSearch search;
    search = _ConfirmedSearch(
      // Made now, so arguments the server would refuse throw from here, and
      // listened to later: until then it sends nothing.
      _inner.search(
        query,
        limit: limit,
        offset: offset,
        filter: filter,
        sources: sources,
      ),
      ask: _ask,
      closed: () => _closed,
      onListened: () => _running.add(search),
      onEnded: () => _running.remove(search),
    );
    return search.answers;
  }

  @override
  Future<void> close() {
    // Ended here, rather than by the inner channel's close: a search waiting
    // on the guard would still pass on the answer it holds. And ended first,
    // while the inner channel has the lease the cancels go out on.
    _closed = true;
    for (final search in [..._running]) {
      unawaited(search.end());
    }
    return _inner.close();
  }
}

/// One search of a [_ConfirmedChannel]: the stream its caller listens to, and
/// its hold on the search behind it.
final class _ConfirmedSearch {
  _ConfirmedSearch(
    this._inner, {
    required this._ask,
    required this._closed,
    required this._onListened,
    required this._onEnded,
  });

  /// The search behind this one. It sends nothing until it is listened to.
  final Stream<GameSearchProgress> _inner;

  /// Asks the guard whose session it is.
  final Future<SessionConfirmation> Function() _ask;

  /// Whether the channel has closed.
  final bool Function() _closed;

  /// Told once the search is listened to, and once it has ended.
  final void Function() _onListened;
  final void Function() _onEnded;

  late final StreamController<GameSearchProgress> _answers =
      StreamController<GameSearchProgress>(
        onListen: _listened,
        onPause: () => _heard?.pause(),
        onResume: () => _heard?.resume(),
        onCancel: _cancelled,
      );

  /// The subscription to [_inner]. Null until the guard first confirms.
  StreamSubscription<GameSearchProgress>? _heard;

  /// The last answer passed on with this server's own half finished, which a
  /// caller shows. Null until one has been.
  GameSearchProgress? _shown;

  /// Set once the search has ended, however it did. Nothing is listened to or
  /// passed on after, whatever the guard answers.
  bool _ended = false;

  Stream<GameSearchProgress> get answers => _answers.stream;

  /// Ends the search on anyone's word but its listener's.
  ///
  /// Nothing waits on the cancel this makes, so one that fails is logged. The
  /// search has ended all the same.
  Future<void> end() async {
    try {
      await _stop();
    } on Object catch (error, stackTrace) {
      _log.info(
        'Cancelling the ended game search failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// The listener has gone. Where that is what ends the search, its cancel is
  /// the one to wait on, and to fail.
  FutureOr<void> _cancelled() => _ended ? null : _stop();

  /// Ends the search: nothing more of it is heard, and nothing is passed on
  /// past what already has been.
  ///
  /// The search behind it, if it was listened to, is cancelled before this
  /// returns, and the future is that cancel's.
  Future<void> _stop() {
    _ended = true;
    _onEnded();
    unawaited(_answers.close());
    return _heard?.cancel() ?? Future<void>.value();
  }

  void _listened() {
    if (_closed()) {
      _answers.addError(
        const RealtimeUnavailableException(
          'This game search channel is closed',
        ),
      );
      unawaited(end());
      return;
    }
    _onListened();
    unawaited(_ifConfirmed(_hear));
  }

  /// Listens to the search behind this one, which starts it.
  void _hear() {
    _heard = _inner.listen(
      (progress) => _hold(() => _pass(progress)),
      onError: (Object error, StackTrace stackTrace) =>
          _hold(() => _answers.addError(error, stackTrace)),
      onDone: end,
    );
    // The listener paused while the question was out, with nothing yet to
    // pause.
    if (_answers.isPaused) _heard!.pause();
  }

  void _pass(GameSearchProgress progress) {
    if (progress.localDone) _shown = progress;
    _answers.add(progress);
  }

  /// Holds back what comes after, until [passOn] has run or been refused.
  ///
  /// The pause is counted beside the listener's own, so neither's resume lets
  /// go of what the other holds.
  void _hold(void Function() passOn) => _heard!.pause(_ifConfirmed(passOn));

  /// Runs [goOn] if the guard confirms, and otherwise ends the search. Neither,
  /// if the search has ended by the time it answers.
  Future<void> _ifConfirmed(void Function() goOn) async {
    final answer = await _ask();
    if (_ended) return;
    if (answer == SessionConfirmation.confirmed) {
      goOn();
    } else {
      _refuse(answer);
    }
  }

  /// Ends the search on the guard's [answer]: cut short where that says
  /// nothing against the answer already shown, and failed otherwise.
  ///
  /// The record says only what is known. A search never listened to was not
  /// sent. One that was may have sent nothing yet, so the record claims no
  /// answer, only that it ended. It names no user, neither the one asked
  /// about nor the one the session turned out to be, and nothing of what was
  /// searched for.
  void _refuse(SessionConfirmation answer) {
    final listened = _heard != null;
    _log.info(
      listened
          ? 'Session not confirmed; the search was ended'
          : 'Session not confirmed; the search was not sent',
      context: {
        // With the slash, as the connection's own records have it.
        'namespace': '/$gameSearchNamespace',
        'answer': answer.name,
      },
    );
    final shown = _shown;
    if (answer == SessionConfirmation.unanswered && shown != null) {
      _answers.add(
        GameSearchProgress(
          results: shown.results,
          localDone: true,
          done: true,
          cutShort: true,
        ),
      );
    } else {
      _answers.addError(
        GamesRemoteTransientException(
          listened
              ? 'Game search ended: the session was not confirmed'
              : 'Game search was not sent: the session was not confirmed',
          cause: SessionNotConfirmedException(answer),
        ),
      );
    }
    unawaited(end());
  }
}
