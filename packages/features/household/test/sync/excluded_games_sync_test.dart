import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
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

/// Records what is written to the excluded games, and the order the mark is
/// read in against the remote's reads.
class _FakeSharingRepository implements CollectionSharingRepository {
  _FakeSharingRepository(this.events);

  /// Shared with the remote: `mark` then `read` is the order that matters.
  final List<String> events;

  final cached =
      <({String householdId, List<ExcludedGame> fresh, int settledSince})>[];

  /// What [excludedGamesMark] answers next, and moves to after each read.
  int mark = 7;

  @override
  Future<int> excludedGamesMark() async {
    events.add('mark');
    return mark;
  }

  @override
  Future<void> cacheExcludedGames(
    String householdId,
    List<ExcludedGame> fresh, {
    required int settledSince,
  }) async {
    cached.add((
      householdId: householdId,
      fresh: fresh,
      settledSince: settledSince,
    ));
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');
}

/// Answers each read from [answers] (a failure when it holds an exception),
/// or holds it on a completer the test releases.
class _FakeRemote implements CollectionSharingRemoteDataSource {
  _FakeRemote(this.events);

  final List<String> events;
  final reads = <String>[];

  /// What a read of a household answers. One not named here answers [_games].
  final answers = <String, Object>{};

  final _held = <Completer<List<ExcludedGame>>>[];

  /// Holds the next read until the returned completer completes.
  Completer<List<ExcludedGame>> holdNext() {
    final held = Completer<List<ExcludedGame>>();
    _held.add(held);
    return held;
  }

  @override
  Future<List<ExcludedGame>> fetchExcludedGames(String householdId) {
    events.add('read');
    reads.add(householdId);
    if (_held.isNotEmpty) return _held.removeAt(0).future;
    final answer = answers[householdId] ?? _games;
    if (answer is Exception) return Future.error(answer);
    return Future.value(answer as List<ExcludedGame>);
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');
}

const _brass = ExcludedGame(
  householdId: 'h1',
  collectionEntryId: 'entry_brass',
  gameId: 'g1',
  title: 'Brass: Birmingham',
  platformGameId: 'pg1',
  reason: 'a private note',
);
const _catan = ExcludedGame(
  householdId: 'h1',
  collectionEntryId: 'entry_catan',
  gameId: 'g2',
  title: 'Catan',
  platformGameId: 'pg2',
);
const List<ExcludedGame> _games = [_brass, _catan];

const _userId = 'user-1';

void main() {
  late List<String> events;
  late _FakeSharingRepository repository;
  late _FakeRemote remote;
  late int householdRefreshes;
  late HouseholdRefresher households;
  late ExcludedGamesSync sync;

  ExcludedGamesSync build({
    Future<bool> Function()? confirmSession,
    SessionIdentityGuard? guard,
    CollectionSharingRepository? repo,
    bool withHouseholds = true,
  }) => ExcludedGamesSync(
    repository: repo ?? repository,
    remote: remote,
    userId: _userId,
    households: withHouseholds ? households : null,
    guard: guard,
    confirmSession: confirmSession,
  );

  setUp(() {
    events = [];
    repository = _FakeSharingRepository(events);
    remote = _FakeRemote(events);
    householdRefreshes = 0;
    households = HouseholdRefresher(
      () async {},
      afterChange: () async => householdRefreshes++,
    );
    sync = build();
  });

  tearDown(() async => sync.close());

  Future<Hydration> reading(String householdId) =>
      sync.watch(householdId).first;

  test('a household never named reads idle', () async {
    expect((await reading('h1')).state, HydrationState.idle);
  });

  test('a refresh stores the whole list and keeps waiting rows to the '
      'repository', () async {
    await sync.refresh('h1');

    expect(remote.reads, ['h1']);
    expect(repository.cached, hasLength(1));
    expect(repository.cached.single.householdId, 'h1');
    // The server's list goes in whole: which waiting rows survive it is the
    // repository's rule, and it needs the whole list to apply it.
    expect(repository.cached.single.fresh, _games);
    expect(householdRefreshes, 0);
    expect((await reading('h1')).state, HydrationState.refreshed);
  });

  test('a list with no games is stored as empty', () async {
    remote.answers['h1'] = const <ExcludedGame>[];

    await sync.refresh('h1');

    expect(repository.cached.single.fresh, isEmpty);
  });

  test('reads the mark before the request and stores with it', () async {
    repository.mark = 41;

    await sync.refresh('h1');

    expect(events, ['mark', 'read']);
    expect(repository.cached.single.settledSince, 41);
  });

  test(
    'a settle during the read does not move the mark it stores with',
    () async {
      final held = remote.holdNext();
      repository.mark = 3;

      final running = sync.refresh('h1');
      await pumpEventQueue();
      // A settle lands while the server answers.
      repository.mark = 4;
      held.complete(_games);
      await running;

      expect(repository.cached.single.settledSince, 3);
    },
  );

  test(
    'not a member asks for a household refresh and stores nothing',
    () async {
      remote.answers['h1'] = const CollectionSharingNotMemberException(
        'gone',
        statusCode: 404,
      );

      await sync.refresh('h1');

      expect(householdRefreshes, 1);
      expect(repository.cached, isEmpty);
      // The answer was read: there is no retry that would read another.
      expect((await reading('h1')).state, HydrationState.refreshed);
    },
  );

  test('not a member with no household refresher still completes', () async {
    sync = build(withHouseholds: false);
    remote.answers['h1'] = const CollectionSharingNotMemberException(
      'gone',
      statusCode: 404,
    );

    await expectLater(sync.refresh('h1'), completes);

    expect(repository.cached, isEmpty);
  });

  test('a household refresh that throws does not fail the pass', () async {
    sync = ExcludedGamesSync(
      repository: repository,
      remote: remote,
      userId: _userId,
      households: HouseholdRefresher(
        () async {},
        afterChange: () async => throw StateError('refresher is closed'),
      ),
    );
    remote.answers['h1'] = const CollectionSharingNotMemberException('gone');

    await expectLater(sync.refresh('h1'), completes);

    expect((await reading('h1')).state, HydrationState.refreshed);
  });

  for (final failure in <CollectionSharingRemoteException>[
    const CollectionSharingTransientException('offline', statusCode: 503),
    const CollectionSharingPermanentException('refused', statusCode: 403),
    const CollectionSharingEntryNotFoundException('no entry'),
    const CollectionSharingNotExcludedException('not excluded'),
  ]) {
    test('failure keeps the cache: ${failure.runtimeType}', () async {
      remote.answers['h1'] = failure;

      await expectLater(sync.refresh('h1'), completes);

      expect(repository.cached, isEmpty);
      expect(householdRefreshes, 0);
      expect((await reading('h1')).state, HydrationState.failed);
    });
  }

  test('a refresh whose write fails reports failed', () async {
    sync = build(repo: _FailingWriteRepository(events));

    await expectLater(sync.refresh('h1'), completes);

    expect((await reading('h1')).state, HydrationState.failed);
  });

  test('a refresh while one runs joins it', () async {
    final held = remote.holdNext();

    final first = sync.refresh('h1');
    final second = sync.refresh('h1');
    held.complete(_games);
    await Future.wait([first, second]);

    expect(remote.reads, ['h1']);
    expect(repository.cached, hasLength(1));
  });

  test('each household has its own pass and status', () async {
    final held = remote.holdNext();
    remote.answers['h2'] = const CollectionSharingTransientException(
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
      expect(repository.cached, hasLength(2));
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
      expect(repository.cached.map((write) => write.fresh), [
        const [_catan],
        _games,
      ]);
    });

    test('never throws when the read fails', () async {
      remote.answers['h1'] = const CollectionSharingTransientException(
        'offline',
        statusCode: 503,
      );

      await expectLater(sync.refreshAfterChange('h1'), completes);

      expect(repository.cached, isEmpty);
    });
  });

  group('the session guard', () {
    test('a refused guard sends no request and reads as failed', () async {
      final guard = _FakeIdentityGuard(SessionConfirmation.notThisUser);
      sync = build(guard: guard);

      await sync.refresh('h1');

      expect(guard.askedFor, [_userId]);
      expect(remote.reads, isEmpty);
      expect(repository.cached, isEmpty);
      expect((await reading('h1')).state, HydrationState.failed);
    });

    test('a confirmed guard lets the pass read and write', () async {
      final guard = _FakeIdentityGuard(SessionConfirmation.confirmed);
      sync = build(guard: guard);

      await sync.refresh('h1');

      expect(guard.askedFor, [_userId]);
      expect(remote.reads, ['h1']);
      expect(repository.cached, hasLength(1));
    });
  });

  group('the session check', () {
    test('a session that cannot be confirmed writes nothing', () async {
      sync = build(confirmSession: () async => false);

      await sync.refresh('h1');

      expect(repository.cached, isEmpty);
      expect((await reading('h1')).state, HydrationState.failed);
    });

    test('not a member asks for nothing for another user', () async {
      sync = build(confirmSession: () async => false);
      remote.answers['h1'] = const CollectionSharingNotMemberException('gone');

      await sync.refresh('h1');

      expect(householdRefreshes, 0);
      expect((await reading('h1')).state, HydrationState.failed);
    });

    test('a confirmed session writes', () async {
      sync = build(confirmSession: () async => true);

      await sync.refresh('h1');

      expect(repository.cached, hasLength(1));
    });
  });

  group('close', () {
    test('a read that returns after close writes nothing', () async {
      final held = remote.holdNext();

      final running = sync.refresh('h1');
      await Future<void>.delayed(Duration.zero);

      await sync.close();

      // The read takes no cancel token, so it comes back anyway.
      held.complete(_games);
      await running;

      expect(repository.cached, isEmpty);
    });

    test('a read that fails after close writes nothing', () async {
      final held = remote.holdNext();

      final running = sync.refresh('h1');
      await Future<void>.delayed(Duration.zero);
      await sync.close();
      held.completeError(const CollectionSharingTransientException('cut'));
      await expectLater(running, completes);

      expect(repository.cached, isEmpty);
    });

    test('a not a member answer after close asks for nothing', () async {
      final held = remote.holdNext();

      final running = sync.refresh('h1');
      await Future<void>.delayed(Duration.zero);
      await sync.close();
      held.completeError(const CollectionSharingNotMemberException('gone'));
      await running;

      expect(householdRefreshes, 0);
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
      expect(repository.cached, isEmpty);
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

class _FailingWriteRepository extends _FakeSharingRepository {
  _FailingWriteRepository(super.events);

  @override
  Future<void> cacheExcludedGames(
    String householdId,
    List<ExcludedGame> fresh, {
    required int settledSince,
  }) async => throw StateError('the repository is disposed');
}
