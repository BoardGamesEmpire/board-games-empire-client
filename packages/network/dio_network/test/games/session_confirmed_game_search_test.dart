import 'dart:async';

import 'package:bge_test_support/session.dart';
import 'package:dio_network/src/games/game_search_channel_impl.dart';
import 'package:dio_network/src/games/session_confirmed_game_search.dart';
import 'package:dio_network/src/realtime/realtime_connection_impl.dart';
import 'package:dio_network/src/realtime/realtime_endpoint.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/orchestration.dart';
import 'package:logging/logging.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart' show LogRecordFormatter;

import '../support/fake_socket_manager.dart';

const _userId = 'user-a';

const SessionConfirmation _confirmed = SessionConfirmation.confirmed;
const SessionConfirmation _notThisUser = SessionConfirmation.notThisUser;
const SessionConfirmation _unanswered = SessionConfirmation.unanswered;

/// Each way a guard can refuse.
const List<SessionConfirmation> _refusals = [_notThisUser, _unanswered];

/// The answers of one search, told apart by how far each has got.
const _first = GameSearchProgress(
  results: GameSearchResults(),
  localDone: false,
  done: false,
);
const _second = GameSearchProgress(
  results: GameSearchResults(),
  localDone: true,
  done: false,
);
const _last = GameSearchProgress(
  results: GameSearchResults(),
  localDone: true,
  done: true,
);

/// An answer with this server's half finished and something in it, and the
/// same answer as the last of a search cut short after it.
const _shown = GameSearchProgress(
  results: GameSearchResults(failedDataGateways: {'boardgamegeek'}),
  localDone: true,
  done: false,
);
const _shownCutShort = GameSearchProgress(
  results: GameSearchResults(failedDataGateways: {'boardgamegeek'}),
  localDone: true,
  done: true,
  cutShort: true,
);

/// A 403 from the server, as the socket reads one.
const _forbidden = GamesForbiddenException(
  'Game search was refused with status 403',
  statusCode: 403,
  apiMessage: 'Forbidden resource',
);

/// One search of a [_ScriptedChannel], whose answers the test gives. It
/// counts what its listener does.
class _ScriptedSearch {
  _ScriptedSearch(this.arguments);

  /// What [GameSearchChannel.search] was called with.
  final ({
    String query,
    int limit,
    int offset,
    GameSearchFilter filter,
    GameSearchSources sources,
  })
  arguments;

  /// How many times the stream was listened to, and cancelled.
  int listens = 0;
  int cancels = 0;

  /// What a cancel waits for.
  Future<void> Function()? onCancel;

  late final StreamController<GameSearchProgress> answers =
      StreamController<GameSearchProgress>(
        onListen: () => listens += 1,
        onCancel: () {
          cancels += 1;
          return onCancel?.call();
        },
      );
}

/// A channel whose searches the test answers itself.
class _ScriptedChannel implements GameSearchChannel {
  final List<_ScriptedSearch> searches = [];
  int closes = 0;

  /// Told of each search as it is made.
  void Function(_ScriptedSearch search)? onSearch;

  /// What [close] does besides counting.
  Future<void> Function()? onClose;

  @override
  Stream<GameSearchProgress> search(
    String query, {
    int limit = GamesRemoteDataSource.searchPageSize,
    int offset = 0,
    GameSearchFilter filter = const GameSearchFilter(),
    GameSearchSources sources = const GameSearchSources(),
  }) {
    final search = _ScriptedSearch((
      query: query,
      limit: limit,
      offset: offset,
      filter: filter,
      sources: sources,
    ));
    searches.add(search);
    onSearch?.call(search);
    return search.answers.stream;
  }

  @override
  Future<void> close() async {
    closes += 1;
    await onClose?.call();
  }
}

/// A channel whose searches end as soon as they are heard, with a cancel that
/// fails. A [StreamController]'s own done reports such a failure itself, so
/// the subscription here is no controller's.
class _DoneThenFailingChannel extends Fake implements GameSearchChannel {
  _DoneThenFailingChannel(this._failure);

  final Object _failure;

  @override
  Stream<GameSearchProgress> search(
    String query, {
    int limit = GamesRemoteDataSource.searchPageSize,
    int offset = 0,
    GameSearchFilter filter = const GameSearchFilter(),
    GameSearchSources sources = const GameSearchSources(),
  }) => _DoneThenFailingStream(_failure);
}

class _DoneThenFailingStream extends Stream<GameSearchProgress> {
  _DoneThenFailingStream(this._failure);

  final Object _failure;

  @override
  StreamSubscription<GameSearchProgress> listen(
    void Function(GameSearchProgress event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    scheduleMicrotask(onDone!);
    return _FailingCancel(_failure);
  }
}

class _FailingCancel extends Fake
    implements StreamSubscription<GameSearchProgress> {
  _FailingCancel(this._failure);

  final Object _failure;

  @override
  Future<void> cancel() => Future.error(_failure, StackTrace.current);
}

/// Opens the channels it is given in order, then throws as a source whose
/// session's connection has closed does.
class _ScriptedSource implements GameSearchStreamSource {
  _ScriptedSource(this._channels);

  final List<GameSearchChannel> _channels;

  @override
  GameSearchChannel open() =>
      _channels.isEmpty ? throw StateError('closed') : _channels.removeAt(0);
}

/// What a search's stream delivered, in order: its answers, its errors, and
/// `'done'`.
class _Heard {
  _Heard(Stream<GameSearchProgress> stream, {bool cancelOnError = false}) {
    _subscription = stream.listen(
      events.add,
      onError: (Object error, StackTrace stackTrace) {
        events.add(error);
        stackTraces.add(stackTrace);
      },
      onDone: () => events.add('done'),
      cancelOnError: cancelOnError,
    );
  }

  final List<Object> events = [];
  final List<StackTrace> stackTraces = [];
  late final StreamSubscription<GameSearchProgress> _subscription;

  void pause() => _subscription.pause();

  void resume() => _subscription.resume();

  Future<void> cancel() => _subscription.cancel();
}

/// The failure a search ends with when the guard gives [answer]: transient,
/// with no status, and the guard's answer as its cause.
Matcher _isRefusal(SessionConfirmation answer) =>
    isA<GamesRemoteTransientException>()
        .having((e) => e.statusCode, 'statusCode', isNull)
        .having(
          (e) => e.cause,
          'cause',
          isSessionNotConfirmed(answer),
        );

/// #666: the session's games search source, which asks whose session it is
/// before a search and before each thing the search hands over.
void main() {
  late _ScriptedChannel inner;

  setUp(() => inner = _ScriptedChannel());

  /// A channel that asks [guard], over [inner].
  GameSearchChannel channelWith(SessionIdentityGuard guard) =>
      SessionConfirmedGameSearchSource(
        inner: _ScriptedSource([inner]),
        guard: guard,
        userId: _userId,
      ).open();

  /// The one search asked of [inner].
  _ScriptedSearch search() => inner.searches.single;

  group('while the session is confirmed', () {
    test('every answer is passed on in order, then the end', () async {
      final guard = ScriptedSessionGuard([_confirmed]);
      final heard = _Heard(channelWith(guard).search('catan'));
      await pumpEventQueue();

      search().answers
        ..add(_first)
        ..add(_second)
        ..add(_last);
      unawaited(search().answers.close());
      await pumpEventQueue();

      expect(heard.events, [_first, _second, _last, 'done']);
      // Before the search, and before each answer, for the scope's own user
      // every time.
      expect(guard.asked, [_userId, _userId, _userId, _userId]);
    });

    test('an answer is held until the guard confirms it, and those behind it '
        'wait their turn', () async {
      final guard = HeldSessionGuard();
      final heard = _Heard(channelWith(guard).search('catan'));
      await guard.answer(_confirmed);

      search().answers
        ..add(_first)
        ..add(_second);
      await pumpEventQueue();

      expect(heard.events, isEmpty);
      expect(guard.out, 1, reason: 'one answer is asked about at a time');

      await guard.answer(_confirmed);
      expect(heard.events, [_first]);

      await guard.answer(_confirmed);
      expect(heard.events, [_first, _second]);
      expect(guard.asked, hasLength(3));
    });

    test('a failure is passed on as it came, then the end', () async {
      final guard = ScriptedSessionGuard([_confirmed]);
      final heard = _Heard(channelWith(guard).search('catan'));
      await pumpEventQueue();

      final stackTrace = StackTrace.fromString('where it failed');
      search().answers.addError(_forbidden, stackTrace);
      unawaited(search().answers.close());
      await pumpEventQueue();

      expect(heard.events, [same(_forbidden), 'done']);
      expect(heard.stackTraces, [stackTrace]);
      expect(guard.asked, [_userId, _userId]);
    });

    test('the end passes without a question of its own', () async {
      final guard = HeldSessionGuard();
      final heard = _Heard(channelWith(guard).search('catan'));
      await guard.answer(_confirmed);

      unawaited(search().answers.close());
      await pumpEventQueue();

      expect(heard.events, ['done']);
      expect(guard.asked, hasLength(1));
    });

    test('an end that comes while an answer is being asked about waits for '
        'it', () async {
      final guard = HeldSessionGuard();
      final heard = _Heard(channelWith(guard).search('catan'));
      await guard.answer(_confirmed);

      search().answers.add(_last);
      unawaited(search().answers.close());
      await pumpEventQueue();
      expect(heard.events, isEmpty);

      await guard.answer(_confirmed);

      expect(heard.events, [_last, 'done']);
    });

    test('an end that comes while a failure is being asked about waits for '
        'it', () async {
      final guard = HeldSessionGuard();
      final heard = _Heard(channelWith(guard).search('catan'));
      await guard.answer(_confirmed);

      search().answers.addError(_forbidden);
      unawaited(search().answers.close());
      await pumpEventQueue();
      expect(heard.events, isEmpty);

      await guard.answer(_confirmed);

      expect(heard.events, [same(_forbidden), 'done']);
    });

    test('a listener that cancels on a failure hears the failure and nothing '
        'after it', () async {
      final heard = _Heard(
        channelWith(ScriptedSessionGuard([_confirmed])).search('catan'),
        cancelOnError: true,
      );
      await pumpEventQueue();

      search().answers
        ..addError(_forbidden)
        ..add(_second);
      await pumpEventQueue();

      expect(heard.events, [same(_forbidden)]);
      expect(search().cancels, 1);
    });
  });

  group('before the search', () {
    test('nothing is asked or listened to until the stream is', () async {
      final guard = ScriptedSessionGuard([_confirmed]);
      final stream = channelWith(guard).search('catan');
      await pumpEventQueue();

      expect(guard.asked, isEmpty);
      expect(search().listens, 0);

      stream.listen(null);
      await pumpEventQueue();

      expect(guard.asked, [_userId]);
      expect(search().listens, 1);
    });

    test('the search is not listened to until the guard answers', () async {
      final guard = HeldSessionGuard();
      channelWith(guard).search('catan').listen(null);
      await pumpEventQueue();

      expect(guard.out, 1);
      expect(search().listens, 0);

      await guard.answer(_confirmed);

      expect(search().listens, 1);
    });

    for (final answer in _refusals) {
      test('the search is never listened to when the guard says '
          '${answer.name}', () async {
        final guard = ScriptedSessionGuard([answer]);
        final heard = _Heard(channelWith(guard).search('catan'));
        await pumpEventQueue();

        expect(heard.events, [_isRefusal(answer), 'done']);
        expect(search().listens, 0);
        expect(guard.asked, [_userId]);
      });
    }

    for (final atOnce in [true, false]) {
      test('a guard that throws ${atOnce ? 'at once' : 'through its future'} '
          'has not answered', () async {
        final heard = _Heard(
          channelWith(ThrowingSessionGuard(atOnce: atOnce)).search('catan'),
        );
        await pumpEventQueue();

        expect(heard.events, [_isRefusal(_unanswered), 'done']);
        expect(search().listens, 0);
      });
    }

    test('each search asks for itself', () async {
      final guard = ScriptedSessionGuard([_notThisUser, _confirmed]);
      final channel = channelWith(guard);
      final refused = _Heard(channel.search('catan'));
      await pumpEventQueue();
      final served = _Heard(channel.search('azul'));
      await pumpEventQueue();

      expect(refused.events, [_isRefusal(_notThisUser), 'done']);
      expect(inner.searches.last.listens, 1);

      inner.searches.last.answers.add(_last);
      await pumpEventQueue();

      expect(served.events, [_last]);
    });

    test('its arguments are passed on as they came', () {
      const filter = GameSearchFilter(contentTypes: {ContentType.baseGame});

      channelWith(ScriptedSessionGuard([_confirmed])).search(
        'catan',
        limit: 10,
        offset: 20,
        filter: filter,
        sources: GameSearchSources.serverOnly,
      );

      expect(search().arguments, (
        query: 'catan',
        limit: 10,
        offset: 20,
        filter: filter,
        sources: GameSearchSources.serverOnly,
      ));
    });
  });

  group('on a session that changed while the search was out', () {
    for (final answer in _refusals) {
      test('an answer is dropped, after those already passed on, when the '
          'guard says ${answer.name}', () async {
        final guard = ScriptedSessionGuard([_confirmed, _confirmed, answer]);
        final heard = _Heard(channelWith(guard).search('catan'));
        await pumpEventQueue();

        search().answers
          ..add(_first)
          ..add(_second);
        await pumpEventQueue();

        expect(heard.events, [_first, _isRefusal(answer), 'done']);
        expect(search().cancels, 1, reason: 'its search is cancelled too');

        search().answers.add(_last);
        await pumpEventQueue();

        expect(heard.events, hasLength(3));
        expect(guard.asked, hasLength(3));
      });

      test('a server refusal is dropped when the guard says '
          '${answer.name}', () async {
        final guard = ScriptedSessionGuard([_confirmed, answer]);
        final heard = _Heard(channelWith(guard).search('catan'));
        await pumpEventQueue();

        // Another user's 403: passed on, it would forget this user's
        // catalog.
        search().answers.addError(_forbidden);
        unawaited(search().answers.close());
        await pumpEventQueue();

        expect(heard.events, [_isRefusal(answer), 'done']);
      });
    }

    for (final (what, send) in <(String, void Function(_ScriptedSearch))>[
      ('an answer', (search) => search.answers.add(_last)),
      ('a refusal', (search) => search.answers.addError(_forbidden)),
    ]) {
      test(
        "once this server's half has been shown, $what no one could "
        'confirm ends the search cut short, keeping what was shown',
        () async {
          final guard = ScriptedSessionGuard([
            _confirmed,
            _confirmed,
            _unanswered,
          ]);
          final heard = _Heard(channelWith(guard).search('catan'));
          await pumpEventQueue();

          search().answers.add(_shown);
          send(search());
          await pumpEventQueue();

          expect(heard.events, [_shown, _shownCutShort, 'done']);
          expect(search().cancels, 1);
        },
      );

      test("once this server's half has been shown, $what on another "
          "user's session still fails the search", () async {
        final guard = ScriptedSessionGuard([
          _confirmed,
          _confirmed,
          _notThisUser,
        ]);
        final heard = _Heard(channelWith(guard).search('catan'));
        await pumpEventQueue();

        search().answers.add(_shown);
        send(search());
        await pumpEventQueue();

        expect(heard.events, [_shown, _isRefusal(_notThisUser), 'done']);
        expect(search().cancels, 1);
      });
    }

    test('a guard that throws keeps what was shown too', () async {
      final heard = _Heard(
        channelWith(ThrowingSessionGuard(confirmFirst: 2)).search('catan'),
      );
      await pumpEventQueue();

      search().answers
        ..add(_shown)
        ..add(_last);
      await pumpEventQueue();

      expect(heard.events, [_shown, _shownCutShort, 'done']);
    });

    test('what was shown is kept past an answer passed on after it', () async {
      const more = GameSearchProgress(
        results: GameSearchResults(failedDataGateways: {'bgg'}),
        localDone: true,
        done: false,
      );
      final guard = ScriptedSessionGuard([
        _confirmed,
        _confirmed,
        _confirmed,
        _unanswered,
      ]);
      final heard = _Heard(channelWith(guard).search('catan'));
      await pumpEventQueue();

      search().answers
        ..add(_shown)
        ..add(more)
        ..add(_last);
      await pumpEventQueue();

      expect(heard.events, [
        _shown,
        more,
        GameSearchProgress(
          results: more.results,
          localDone: true,
          done: true,
          cutShort: true,
        ),
        'done',
      ]);
    });

    test("a socket that can't serve the search is dropped too", () async {
      final guard = ScriptedSessionGuard([_confirmed, _notThisUser]);
      final heard = _Heard(channelWith(guard).search('catan'));
      await pumpEventQueue();

      search().answers.addError(const RealtimeUnavailableException('down'));
      unawaited(search().answers.close());
      await pumpEventQueue();

      expect(heard.events, [_isRefusal(_notThisUser), 'done']);
    });

    test(
      'a listener that cancels on a failure hears the one refusal',
      () async {
        final guard = ScriptedSessionGuard([_confirmed, _notThisUser]);
        final heard = _Heard(
          channelWith(guard).search('catan'),
          cancelOnError: true,
        );
        await pumpEventQueue();

        search().answers
          ..add(_first)
          ..add(_second);
        await pumpEventQueue();

        expect(heard.events, [_isRefusal(_notThisUser)]);
        expect(search().cancels, 1);
      },
    );
  });

  group('cancelled', () {
    for (final answer in SessionConfirmation.values) {
      test('while the first question is out, the search is never listened to '
          'when the guard then says ${answer.name}', () async {
        final guard = HeldSessionGuard();
        final heard = _Heard(channelWith(guard).search('catan'));
        await pumpEventQueue();

        await heard.cancel();
        await guard.answer(answer);

        expect(search().listens, 0);
        expect(heard.events, isEmpty);
      });

      test('while a later question is out, the search is cancelled at once '
          'and nothing follows when the guard then says '
          '${answer.name}', () async {
        final guard = HeldSessionGuard();
        final heard = _Heard(channelWith(guard).search('catan'));
        await guard.answer(_confirmed);
        search().answers
          ..add(_first)
          ..add(_second);
        await pumpEventQueue();

        unawaited(heard.cancel());

        // In the same turn: not when the guard answers, and not at the
        // search's next answer.
        expect(search().cancels, 1);

        await guard.answer(answer);

        expect(heard.events, isEmpty);
        expect(
          guard.asked,
          hasLength(2),
          reason: 'the second answer is not asked about',
        );
      });
    }

    test('between answers, the search is cancelled at once', () async {
      final heard = _Heard(
        channelWith(ScriptedSessionGuard([_confirmed])).search('catan'),
      );
      await pumpEventQueue();
      search().answers.add(_first);
      await pumpEventQueue();

      unawaited(heard.cancel());

      expect(search().cancels, 1);
      expect(heard.events, [_first]);
    });

    test(
      "the cancel ends when the search's own does, with its failure",
      () async {
        final heard = _Heard(
          channelWith(ScriptedSessionGuard([_confirmed])).search('catan'),
        );
        await pumpEventQueue();
        search().onCancel = () => Future.error(StateError('could not cancel'));

        await expectLater(heard.cancel(), throwsStateError);
      },
    );
  });

  group('paused', () {
    test('an answer is neither asked about nor passed on until its listener '
        'resumes', () async {
      final guard = ScriptedSessionGuard([_confirmed]);
      final heard = _Heard(channelWith(guard).search('catan'));
      await pumpEventQueue();

      heard.pause();
      search().answers
        ..add(_first)
        ..add(_last);
      unawaited(search().answers.close());
      await pumpEventQueue();

      expect(heard.events, isEmpty);
      expect(guard.asked, hasLength(1));

      heard.resume();
      await pumpEventQueue();

      expect(heard.events, [_first, _last, 'done']);
    });

    test('while a question is out, the search goes on once its listener '
        'resumes', () async {
      final guard = HeldSessionGuard();
      final heard = _Heard(channelWith(guard).search('catan'));
      await guard.answer(_confirmed);
      search().answers
        ..add(_first)
        ..add(_second);
      unawaited(search().answers.close());
      await pumpEventQueue();

      heard.pause();
      await guard.answer(_confirmed);

      expect(heard.events, isEmpty);
      expect(
        guard.asked,
        hasLength(2),
        reason: 'the next answer waits unasked',
      );

      heard.resume();
      await pumpEventQueue();
      expect(heard.events, [_first]);

      await guard.answer(_confirmed);
      expect(heard.events, [_first, _second, 'done']);
    });

    test('and resumed while a question is out, the search still waits for '
        'it', () async {
      final guard = HeldSessionGuard();
      final heard = _Heard(channelWith(guard).search('catan'));
      await guard.answer(_confirmed);
      search().answers
        ..add(_first)
        ..add(_second);
      await pumpEventQueue();

      heard
        ..pause()
        ..resume();
      await pumpEventQueue();

      expect(heard.events, isEmpty);
      expect(guard.asked, hasLength(2));

      await guard.answer(_confirmed);
      await guard.answer(_confirmed);

      expect(heard.events, [_first, _second]);
    });

    test('while the first question is out, its answers wait for its listener '
        'to resume', () async {
      final guard = HeldSessionGuard();
      final heard = _Heard(channelWith(guard).search('catan'))..pause();
      await guard.answer(_confirmed);
      search().answers.add(_first);
      await pumpEventQueue();

      expect(guard.asked, hasLength(1));

      heard.resume();
      await pumpEventQueue();
      await guard.answer(_confirmed);

      expect(heard.events, [_first]);
    });

    test('from the listener itself, the search goes on once it '
        'resumes', () async {
      final guard = ScriptedSessionGuard([_confirmed]);
      final events = <Object>[];
      final resume = Completer<void>();
      late final StreamSubscription<GameSearchProgress> subscription;
      subscription = channelWith(guard).search('catan').listen(
        (progress) {
          events.add(progress);
          if (progress == _first) subscription.pause(resume.future);
        },
        onDone: () => events.add('done'),
      );
      addTearDown(subscription.cancel);
      await pumpEventQueue();
      search().answers
        ..add(_first)
        ..add(_second);
      unawaited(search().answers.close());
      await pumpEventQueue();

      expect(events, [_first]);

      resume.complete();
      await pumpEventQueue();

      expect(events, [_first, _second, 'done']);
    });

    test(
      'a refusal cancels the search at once, and waits to be heard',
      () async {
        final guard = HeldSessionGuard();
        final heard = _Heard(channelWith(guard).search('catan'));
        await guard.answer(_confirmed);
        search().answers.add(_first);
        await pumpEventQueue();

        heard.pause();
        await guard.answer(_notThisUser);

        expect(search().cancels, 1);
        expect(heard.events, isEmpty);

        heard.resume();
        await pumpEventQueue();

        expect(heard.events, [_isRefusal(_notThisUser), 'done']);
      },
    );

    test('and cancelled, the search is cancelled', () async {
      final heard = _Heard(
        channelWith(ScriptedSessionGuard([_confirmed])).search('catan'),
      );
      await pumpEventQueue();

      heard.pause();
      search().answers.add(_first);
      unawaited(heard.cancel());

      expect(search().cancels, 1);
    });
  });

  group('the channel', () {
    test('is opened as the source opens one, its failure included', () {
      final source = SessionConfirmedGameSearchSource(
        inner: _ScriptedSource([inner]),
        guard: ScriptedSessionGuard([_confirmed]),
        userId: _userId,
      );

      source.open().search('catan');
      expect(inner.searches, hasLength(1));

      // The session's connection has closed.
      expect(source.open, throwsStateError);
    });

    test("closes the source's channel, and ends when that has", () async {
      final channel = channelWith(ScriptedSessionGuard([_confirmed]));
      final released = Completer<void>();
      inner.onClose = () => released.future;
      var closed = false;

      unawaited(channel.close().then((_) => closed = true));
      await pumpEventQueue();

      expect(inner.closes, 1);
      expect(closed, isFalse);

      released.complete();
      await pumpEventQueue();

      expect(closed, isTrue);
    });

    test("fails to close as the source's channel does", () async {
      inner.onClose = () => Future.error(StateError('could not release'));

      await expectLater(
        channelWith(ScriptedSessionGuard([_confirmed])).close(),
        throwsStateError,
      );
    });

    test('closed while the first question is out ends the search unheard, '
        'and never listens to it', () async {
      final guard = HeldSessionGuard();
      final channel = channelWith(guard);
      final heard = _Heard(channel.search('catan'));
      await pumpEventQueue();

      await channel.close();
      await pumpEventQueue();
      expect(heard.events, ['done'], reason: 'it does not wait on the guard');

      await guard.answer(_confirmed);

      expect(search().listens, 0);
      expect(heard.events, ['done']);
    });

    test('closed while a later question is out ends the search with no '
        'further answer', () async {
      final guard = HeldSessionGuard();
      final channel = channelWith(guard);
      final heard = _Heard(channel.search('catan'));
      await guard.answer(_confirmed);
      search().answers.add(_first);
      await pumpEventQueue();

      // Cancelled before the source's channel closes, which lets go of the
      // socket the cancel is sent on.
      var cancelsAtClose = 0;
      inner.onClose = () async => cancelsAtClose = search().cancels;
      await channel.close();
      await pumpEventQueue();
      expect(cancelsAtClose, 1);
      expect(heard.events, ['done']);

      await guard.answer(_confirmed);

      expect(heard.events, ['done']);
    });

    // As the channel's own search does once it has closed: no session has a
    // say in that, and it is what sends a caller to REST.
    test('a search listened to once it has closed fails as unavailable, '
        'unasked and unheard', () async {
      final guard = ScriptedSessionGuard([_notThisUser]);
      final channel = channelWith(guard);
      final madeBefore = channel.search('catan');

      await channel.close();
      final heard = [_Heard(madeBefore), _Heard(channel.search('azul'))];
      await pumpEventQueue();

      for (final search in heard) {
        expect(search.events, [isA<RealtimeUnavailableException>(), 'done']);
      }
      expect(guard.asked, isEmpty);
      expect(inner.searches.map((search) => search.listens), [0, 0]);
    });
  });

  // What a refusal, a cancel and a close come to on the wire.
  group("over the session's socket", () {
    late FakeSocketManagerFactory factory;
    late RealtimeConnectionImpl connection;

    setUp(() {
      factory = FakeSocketManagerFactory();
      connection = RealtimeConnectionImpl(
        endpoint: RealtimeEndpoint(server: Uri.parse('https://h.test')),
        managerFactory: factory.call,
      );
    });

    tearDown(() => connection.close());

    /// A channel that asks [guard], on a connected socket.
    GameSearchChannel openOn(SessionIdentityGuard guard) {
      final channel = SessionConfirmedGameSearchSource(
        inner: GameSearchStreamSourceImpl(connection),
        guard: guard,
        userId: _userId,
      ).open();
      addTearDown(channel.close);
      factory.managers.single.sockets.single.accept();
      return channel;
    }

    FakeNamespaceSocket socket() => factory.managers.single.sockets.single;

    /// The events sent to the server, in order.
    List<String> sent() => [for (final frame in socket().sent) frame.event];

    /// The server sent [event] for the one search started.
    void hear(String event, [Map<String, Object?> fields = const {}]) {
      final start = socket().sent.first.data! as Map<String, Object?>;
      socket().hear(event, {
        'correlationId': start['correlationId'],
        ...fields,
      });
    }

    test('a confirmed search is sent, and answers', () async {
      final heard = _Heard(
        openOn(ScriptedSessionGuard([_confirmed])).search('catan'),
      );
      await pumpEventQueue();
      expect(sent(), ['search:start']);

      hear('search:source_done', {'source': 'local'});
      hear('search:done');
      await pumpEventQueue();

      expect(heard.events, [_second, _last, 'done']);
      expect(sent(), ['search:start'], reason: 'a finished search needs none');
    });

    test('passes the sources through to the inner channel', () async {
      final heard = _Heard(
        openOn(ScriptedSessionGuard([_confirmed])).search(
          'catan',
          sources: const GameSearchSources(gatewayIds: {'bgg'}),
        ),
      );
      await pumpEventQueue();

      expect(socket().sent.single.event, 'search:start');
      expect(
        socket().sent.single.data,
        allOf(
          containsPair('includeLocal', false),
          containsPair('includeExternal', true),
          containsPair('gatewayIds', ['bgg']),
        ),
      );

      // This server left out, its half counts as finished from the first
      // answer (#634), which is passed on as one.
      hear('search:done');
      await pumpEventQueue();

      expect(heard.events, [_last, 'done']);
    });

    test('a refused search sends nothing', () async {
      final heard = _Heard(
        openOn(ScriptedSessionGuard([_notThisUser])).search('catan'),
      );
      await pumpEventQueue();

      expect(heard.events, [_isRefusal(_notThisUser), 'done']);
      expect(sent(), isEmpty);
    });

    test('a search confirmed before its socket connects is sent once it has, '
        'and its answers are still asked about', () async {
      // The session moves while the search waits for the socket, which
      // nothing stops: the guard was asked before the wait.
      final guard = ScriptedSessionGuard([_confirmed, _notThisUser]);
      final channel = SessionConfirmedGameSearchSource(
        inner: GameSearchStreamSourceImpl(connection),
        guard: guard,
        userId: _userId,
      ).open();
      addTearDown(channel.close);
      final heard = _Heard(channel.search('catan'));
      await pumpEventQueue();
      expect(sent(), isEmpty);

      socket().accept();
      await pumpEventQueue();
      expect(sent(), ['search:start']);
      expect(guard.asked, hasLength(1));

      hear('search:source_done', {'source': 'local'});
      await pumpEventQueue();

      expect(heard.events, [_isRefusal(_notThisUser), 'done']);
      expect(sent(), ['search:start', 'search:cancel']);
    });

    test('a dropped answer cancels the search on the server', () async {
      final heard = _Heard(
        openOn(
          ScriptedSessionGuard([_confirmed, _notThisUser]),
        ).search('catan'),
      );
      await pumpEventQueue();

      hear('search:source_done', {'source': 'local'});
      await pumpEventQueue();

      expect(heard.events, [_isRefusal(_notThisUser), 'done']);
      expect(sent(), ['search:start', 'search:cancel']);
    });

    test("another user's 403 is not passed on as a refusal", () async {
      final heard = _Heard(
        openOn(
          ScriptedSessionGuard([_confirmed, _notThisUser]),
        ).search('catan'),
      );
      await pumpEventQueue();

      hear('exception', {
        'statusCode': 403,
        'error': 'Forbidden',
        'message': 'Forbidden resource',
        'pattern': 'search:start',
      });
      await pumpEventQueue();

      expect(heard.events, [_isRefusal(_notThisUser), 'done']);
    });

    test('a search cancelled while a question is out is cancelled on the '
        'server at once', () async {
      final guard = HeldSessionGuard();
      final heard = _Heard(openOn(guard).search('catan'));
      await guard.answer(_confirmed);
      hear('search:source_done', {'source': 'local'});
      await pumpEventQueue();

      unawaited(heard.cancel());
      expect(sent(), ['search:start', 'search:cancel']);

      await guard.answer(_confirmed);
      expect(heard.events, isEmpty);
      expect(sent(), ['search:start', 'search:cancel']);
    });

    test('arguments the server would refuse throw from the search itself, '
        'before anything is asked', () async {
      final guard = ScriptedSessionGuard([_confirmed]);
      final channel = openOn(guard);

      expect(() => channel.search('catan', limit: 0), throwsArgumentError);
      expect(() => channel.search('catan', offset: -1), throwsArgumentError);
      await pumpEventQueue();
      expect(guard.asked, isEmpty);
      expect(sent(), isEmpty);
    });

    test('closing cancels the running search, then lets go of the '
        'socket', () async {
      final guard = HeldSessionGuard();
      final channel = openOn(guard);
      final heard = _Heard(channel.search('catan'));
      await guard.answer(_confirmed);
      hear('search:source_done', {'source': 'local'});
      await pumpEventQueue();

      await channel.close();
      await pumpEventQueue();

      expect(sent(), ['search:start', 'search:cancel']);
      expect(socket().disposed, isTrue);
      expect(heard.events, ['done']);
    });

    test('closing after a refused search lets go of the socket', () async {
      final channel = openOn(ScriptedSessionGuard([_notThisUser]));
      channel.search('catan').listen(null, onError: (_) {});
      await pumpEventQueue();

      await channel.close();

      expect(socket().disposed, isTrue);
    });

    test('a search started after the close is unavailable', () async {
      final channel = openOn(ScriptedSessionGuard([_confirmed]));
      await channel.close();

      final heard = _Heard(channel.search('catan'));
      await pumpEventQueue();

      expect(heard.events, [isA<RealtimeUnavailableException>(), 'done']);
    });
  });

  group('the log', () {
    late List<LogRecord> records;
    late StreamSubscription<LogRecord> listening;
    late Level previous;

    setUp(() {
      records = [];
      previous = Logger.root.level;
      Logger.root.level = Level.ALL;
      listening = Logger.root.onRecord.listen(records.add);
    });

    tearDown(() async {
      await listening.cancel();
      Logger.root.level = previous;
    });

    /// What every record says, context and error included.
    String printed() => [
      for (final record in records)
        '${record.message} ${record.object} ${record.error}',
    ].join('\n');

    test('has a refusal at info as a search that was not sent, naming '
        'neither the user nor the query', () async {
      _Heard(
        channelWith(
          ScriptedSessionGuard([_notThisUser]),
        ).search('someone-private'),
      );
      await pumpEventQueue();

      final record = records.single;
      expect(record.loggerName, 'bge.network.session_gate');
      expect(record.level, Level.INFO);
      expect(record.message, 'Session not confirmed; the search was not sent');
      expect(LogRecordFormatter.contextOf(record), {
        'namespace': '/games/search',
        'answer': 'notThisUser',
      });
      expect(printed(), isNot(contains(_userId)));
      expect(printed(), isNot(contains('someone-private')));
    });

    for (final (what, send) in <(String, void Function(_ScriptedSearch))>[
      ('an answer', (search) => search.answers.add(_first)),
      ('a failure', (search) => search.answers.addError(_forbidden)),
      // Nothing was ever sent, so the record must not speak of an answer.
      (
        "a socket that can't serve it",
        (search) => search.answers.addError(
          const RealtimeUnavailableException('down'),
        ),
      ),
    ]) {
      test(
        'has a refusal at info as a search that was ended, once, on $what',
        () async {
          _Heard(
            channelWith(
              ScriptedSessionGuard([_confirmed, _unanswered]),
            ).search('catan'),
          );
          await pumpEventQueue();
          send(search());
          search().answers.add(_second);
          await pumpEventQueue();

          final record = records.single;
          expect(record.loggerName, 'bge.network.session_gate');
          expect(record.level, Level.INFO);
          expect(record.message, 'Session not confirmed; the search was ended');
          expect(LogRecordFormatter.contextOf(record), {
            'namespace': '/games/search',
            'answer': 'unanswered',
          });
        },
      );
    }

    test('has a guard that throws as a warning, by its type alone', () async {
      _Heard(channelWith(ThrowingSessionGuard()).search('catan'));
      await pumpEventQueue();

      final [warning, refusal] = records;
      expect(warning.loggerName, 'bge.network.session_gate');
      expect(warning.level, Level.WARNING);
      expect(
        warning.message,
        'The session guard threw; the session reads as unanswered',
      );
      expect(LogRecordFormatter.contextOf(warning), {'cause': 'StateError'});
      expect(warning.error, isNull);
      expect(refusal.level, Level.INFO);
      expect(printed(), isNot(contains('the guard broke')));
    });

    test('has nothing while the session is confirmed, or once the search is '
        'cancelled', () async {
      final served = _Heard(
        channelWith(ScriptedSessionGuard([_confirmed])).search('catan'),
      );
      await pumpEventQueue();
      search().answers.add(_first);
      await pumpEventQueue();
      expect(served.events, [_first]);
      expect(records, isEmpty);

      inner = _ScriptedChannel();
      final guard = HeldSessionGuard();
      final left = _Heard(channelWith(guard).search('catan'));
      await pumpEventQueue();
      await left.cancel();
      await guard.answer(_notThisUser);

      expect(records, isEmpty);
    });

    // Nothing waits on the cancel these make, so its failure would otherwise
    // escape as an uncaught error, which shows the user a crash prompt.
    group("has a cancel of the search's that fails", () {
      final failure = StateError('could not cancel');

      setUp(
        () => inner.onSearch = (search) {
          search.onCancel = () => Future.error(failure);
        },
      );

      void expectLogged() {
        final record = records.singleWhere((r) => r.error != null);
        expect(record.loggerName, 'bge.network.session_gate');
        expect(record.level, Level.INFO);
        expect(record.message, 'Cancelling the ended game search failed');
        expect(record.error, failure);
        expect(record.stackTrace, isNotNull);
      }

      test('once the search has ended of itself, which is heard all the '
          'same', () async {
        final channel = SessionConfirmedGameSearchSource(
          inner: _ScriptedSource([_DoneThenFailingChannel(failure)]),
          guard: ScriptedSessionGuard([_confirmed]),
          userId: _userId,
        ).open();

        final heard = _Heard(channel.search('catan'));
        await pumpEventQueue();

        expect(heard.events, ['done']);
        expectLogged();
      });

      for (final cancelOnError in [false, true]) {
        test(
          'on a refusal, which is heard all the same'
          '${cancelOnError ? ' by a listener that cancels on it' : ''}',
          () async {
            final heard = _Heard(
              channelWith(
                ScriptedSessionGuard([_confirmed, _notThisUser]),
              ).search('catan'),
              cancelOnError: cancelOnError,
            );
            await pumpEventQueue();
            search().answers.add(_first);
            await pumpEventQueue();

            expect(heard.events, [
              _isRefusal(_notThisUser),
              if (!cancelOnError) 'done',
            ]);
            expect(search().cancels, 1);
            expectLogged();
          },
        );
      }

      test('on a refusal, and not again when the channel closes', () async {
        final channel = channelWith(
          ScriptedSessionGuard([_confirmed, _notThisUser]),
        );
        _Heard(channel.search('catan'));
        await pumpEventQueue();
        search().answers.add(_first);
        await pumpEventQueue();
        expectLogged();

        await channel.close();
        await pumpEventQueue();

        expectLogged();
      });

      test('and is handed to the listener that cancelled, not logged when the '
          'channel closes', () async {
        final channel = channelWith(ScriptedSessionGuard([_confirmed]));
        final heard = _Heard(channel.search('catan'));
        await pumpEventQueue();
        await expectLater(heard.cancel(), throwsA(failure));

        await channel.close();
        await pumpEventQueue();

        expect(records, isEmpty);
      });

      test('on a close, which closes all the same', () async {
        final channel = channelWith(ScriptedSessionGuard([_confirmed]));
        final heard = _Heard(channel.search('catan'));
        await pumpEventQueue();

        await channel.close();
        await pumpEventQueue();

        expect(inner.closes, 1);
        expect(heard.events, ['done']);
        expectLogged();
      });
    });
  });
}
