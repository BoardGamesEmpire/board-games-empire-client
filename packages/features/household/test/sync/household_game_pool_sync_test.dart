import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// Answers every question with [answer], and records whom it was asked about.
class _FakeIdentityGuard implements SessionIdentityGuard {
  _FakeIdentityGuard(this.answer);

  final SessionConfirmation answer;
  final askedFor = <String>[];

  @override
  Future<SessionConfirmation> confirm(String userId) async {
    askedFor.add(userId);
    return answer;
  }
}

/// Records what is written to the game pool cache.
class _FakeGamePoolRepository implements HouseholdGamePoolRepository {
  final replaced = <({String householdId, List<GamePoolGame> games})>[];
  final cleared = <String>[];

  @override
  Future<void> replaceGamePool(
    String householdId,
    List<GamePoolGame> games,
  ) async {
    replaced.add((householdId: householdId, games: games));
  }

  @override
  Future<void> clearGamePool(String householdId) async {
    cleared.add(householdId);
  }

  @override
  Stream<List<GamePoolGame>?> watchGamePool(String householdId) =>
      throw UnimplementedError('watchGamePool is not faked');
}

/// Answers each read from [answers] (a failure when it holds an exception),
/// or holds it on a completer the test releases, and records each read with
/// the `cancelled` future it was given.
class _FakeRemote implements HouseholdRemoteDataSource {
  final reads = <String>[];
  final cancelledFutures = <Future<void>?>[];

  /// What a read of a household answers. One not named here answers [_games].
  final answers = <String, Object>{};

  final _held = <Completer<List<GamePoolGame>>>[];

  /// Holds the next read until the returned completer completes.
  Completer<List<GamePoolGame>> holdNext() {
    final held = Completer<List<GamePoolGame>>();
    _held.add(held);
    return held;
  }

  @override
  Future<List<GamePoolGame>> fetchGamePool(
    String householdId, {
    Future<void>? cancelled,
  }) {
    reads.add(householdId);
    cancelledFutures.add(cancelled);
    if (_held.isNotEmpty) return _held.removeAt(0).future;
    final answer = answers[householdId] ?? _games;
    if (answer is Exception) return Future.error(answer);
    return Future.value(answer as List<GamePoolGame>);
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');
}

const _brass = GamePoolGame(
  gameId: 'g1',
  title: 'Brass: Birmingham',
  owners: [
    GamePoolOwner(
      memberId: 'm_ada',
      userId: 'user_ada',
      collectionEntryId: 'entry_ada',
      platformId: 'pl_tabletop',
      platformName: 'Tabletop',
    ),
  ],
);
const _catan = GamePoolGame(gameId: 'g2', title: 'Catan', owners: []);
const List<GamePoolGame> _games = [_brass, _catan];

const _userId = 'user-1';

void main() {
  late _FakeGamePoolRepository repository;
  late _FakeRemote remote;
  late HouseholdGamePoolSync sync;

  HouseholdGamePoolSync build({Future<bool> Function()? confirmSession}) =>
      HouseholdGamePoolSync(
        repository: repository,
        remote: remote,
        userId: _userId,
        confirmSession: confirmSession,
      );

  setUp(() {
    repository = _FakeGamePoolRepository();
    remote = _FakeRemote();
    sync = build();
  });

  tearDown(() async => sync.close());

  Future<Hydration> reading(String householdId) =>
      sync.watch(householdId).first;

  test('is the refresher the sync queue asks', () {
    expect(sync, isA<GamePoolRefresher>());
  });

  test('a household never named reads idle', () async {
    expect((await reading('h1')).state, HydrationState.idle);
  });

  test('a refresh stores the whole game pool', () async {
    await sync.refresh('h1');

    expect(remote.reads, ['h1']);
    expect(repository.replaced, hasLength(1));
    expect(repository.replaced.single.householdId, 'h1');
    expect(repository.replaced.single.games, _games);
    expect(repository.cleared, isEmpty);
    expect((await reading('h1')).state, HydrationState.refreshed);
  });

  test('a game pool with no games is stored as empty', () async {
    remote.answers['h1'] = const <GamePoolGame>[];

    await sync.refresh('h1');

    expect(repository.replaced.single.games, isEmpty);
  });

  test(
    'a failed refresh keeps the cached game pool and reports failed',
    () async {
      remote.answers['h1'] = const HouseholdRemoteTransientException(
        'offline',
        statusCode: 503,
      );

      await expectLater(sync.refresh('h1'), completes);

      expect(repository.replaced, isEmpty);
      expect(repository.cleared, isEmpty);
      expect((await reading('h1')).state, HydrationState.failed);
    },
  );

  test('a refresh whose write fails reports failed', () async {
    final failing = _FailingWriteRepository();
    sync = HouseholdGamePoolSync(
      repository: failing,
      remote: remote,
      userId: _userId,
    );

    await expectLater(sync.refresh('h1'), completes);

    expect((await reading('h1')).state, HydrationState.failed);
  });

  test(
    'a household gone clears its cached game pool and nothing else',
    () async {
      remote.answers['h1'] = const HouseholdNotFoundException(
        'gone',
        statusCode: 404,
      );

      await sync.refresh('h1');

      expect(repository.cleared, ['h1']);
      expect(repository.replaced, isEmpty);
      // The answer was read: there is no retry that would read another.
      expect((await reading('h1')).state, HydrationState.refreshed);
    },
  );

  test('a refresh while one runs joins it', () async {
    final held = remote.holdNext();

    final first = sync.refresh('h1');
    final second = sync.refresh('h1');
    held.complete(_games);
    await Future.wait([first, second]);

    expect(remote.reads, ['h1']);
    expect(repository.replaced, hasLength(1));
  });

  test('each household has its own pass and status', () async {
    final held = remote.holdNext();
    remote.answers['h2'] = const HouseholdRemoteTransientException(
      'offline',
      statusCode: 503,
    );

    final first = sync.refresh('h1');
    await sync.refresh('h2');

    expect((await reading('h1')).state, HydrationState.running);
    expect((await reading('h2')).state, HydrationState.failed);

    held.complete(_games);
    await first;

    expect((await reading('h1')).state, HydrationState.refreshed);
    expect((await reading('h2')).state, HydrationState.failed);
  });

  group('refreshAfterChange', () {
    test('runs even after a fresh refresh', () async {
      await sync.refresh('h1');
      await sync.refreshAfterChange('h1');

      expect(remote.reads, ['h1', 'h1']);
      expect(repository.replaced, hasLength(2));
    });

    test('waits out a read in flight and runs another', () async {
      final held = remote.holdNext();

      final running = sync.refresh('h1');
      final after = sync.refreshAfterChange('h1');
      // The read in flight may predate the change: it is not the answer.
      await Future<void>.delayed(Duration.zero);
      expect(remote.reads, ['h1']);

      held.complete(const [_catan]);
      await Future.wait([running, after]);

      expect(remote.reads, ['h1', 'h1']);
      expect(repository.replaced.map((write) => write.games), [
        const [_catan],
        _games,
      ]);
    });

    test('never throws when the read fails', () async {
      remote.answers['h1'] = const HouseholdRemoteTransientException(
        'offline',
        statusCode: 503,
      );

      await expectLater(sync.refreshAfterChange('h1'), completes);

      expect(repository.replaced, isEmpty);
    });
  });

  group('the session guard', () {
    test('a refused guard sends no request and reads as failed', () async {
      final guard = _FakeIdentityGuard(SessionConfirmation.notThisUser);
      sync = HouseholdGamePoolSync(
        repository: repository,
        remote: remote,
        userId: _userId,
        guard: guard,
      );

      await sync.refresh('h1');

      expect(guard.askedFor, [_userId]);
      expect(remote.reads, isEmpty);
      expect(repository.replaced, isEmpty);
      expect((await reading('h1')).state, HydrationState.failed);
    });

    test('a confirmed guard lets the pass read and write', () async {
      final guard = _FakeIdentityGuard(SessionConfirmation.confirmed);
      sync = HouseholdGamePoolSync(
        repository: repository,
        remote: remote,
        userId: _userId,
        guard: guard,
      );

      await sync.refresh('h1');

      expect(guard.askedFor, [_userId]);
      expect(remote.reads, ['h1']);
      expect(repository.replaced, hasLength(1));
    });
  });

  group('the session check', () {
    test('a session that cannot be confirmed writes nothing', () async {
      sync = build(confirmSession: () async => false);

      await sync.refresh('h1');

      expect(repository.replaced, isEmpty);
      expect(repository.cleared, isEmpty);
      expect((await reading('h1')).state, HydrationState.failed);
    });

    test('a household gone is not cleared for another user', () async {
      sync = build(confirmSession: () async => false);
      remote.answers['h1'] = const HouseholdNotFoundException(
        'gone',
        statusCode: 404,
      );

      await sync.refresh('h1');

      expect(repository.cleared, isEmpty);
      expect((await reading('h1')).state, HydrationState.failed);
    });

    test('a confirmed session writes', () async {
      sync = build(confirmSession: () async => true);

      await sync.refresh('h1');

      expect(repository.replaced, hasLength(1));
    });
  });

  group('close', () {
    test('cancels a pass in flight without writing', () async {
      final held = remote.holdNext();

      final running = sync.refresh('h1');
      // The pass reaches the read on its next turn.
      await Future<void>.delayed(Duration.zero);
      final cancelled = remote.cancelledFutures.single!;
      var cancelledCompleted = false;
      unawaited(cancelled.then((_) => cancelledCompleted = true));
      await Future<void>.delayed(Duration.zero);
      expect(cancelledCompleted, isFalse);

      await sync.close();
      await Future<void>.delayed(Duration.zero);
      expect(cancelledCompleted, isTrue);

      // A read that returns after close, as one that could not be stopped
      // in time does.
      held.complete(_games);
      await running;

      expect(repository.replaced, isEmpty);
      expect(repository.cleared, isEmpty);
    });

    test('a read that fails on cancel writes nothing', () async {
      final held = remote.holdNext();

      final running = sync.refresh('h1');
      await Future<void>.delayed(Duration.zero);
      await sync.close();
      held.completeError(
        const HouseholdRemoteTransientException('cancelled'),
      );
      await expectLater(running, completes);

      expect(repository.replaced, isEmpty);
      expect(repository.cleared, isEmpty);
    });

    test('a household gone answer after close clears nothing', () async {
      final held = remote.holdNext();

      final running = sync.refresh('h1');
      await Future<void>.delayed(Duration.zero);
      await sync.close();
      held.completeError(
        const HouseholdNotFoundException('gone', statusCode: 404),
      );
      await running;

      expect(repository.cleared, isEmpty);
    });

    test('a refreshAfterChange waiting it out starts no other', () async {
      final held = remote.holdNext();

      final running = sync.refresh('h1');
      final after = sync.refreshAfterChange('h1');
      await Future<void>.delayed(Duration.zero);
      await sync.close();
      held.complete(_games);
      await Future.wait([running, after]);

      expect(remote.reads, ['h1']);
      expect(repository.replaced, isEmpty);
    });

    test('refresh and refreshAfterChange run nothing afterwards', () async {
      await sync.close();

      await sync.refresh('h1');
      await sync.refreshAfterChange('h1');

      expect(remote.reads, isEmpty);
    });

    test('watch ends after close', () async {
      await sync.refresh('h1');
      await sync.close();

      final readings = await sync.watch('h1').toList();

      expect(readings.single.state, HydrationState.refreshed);
    });

    test('is idempotent', () async {
      await sync.close();
      await expectLater(sync.close(), completes);
    });
  });
}

class _FailingWriteRepository extends _FakeGamePoolRepository {
  @override
  Future<void> replaceGamePool(
    String householdId,
    List<GamePoolGame> games,
  ) async => throw StateError('the repository is disposed');
}
