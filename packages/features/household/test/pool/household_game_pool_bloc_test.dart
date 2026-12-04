import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:models/domain.dart';

import '../support/fake_game_pool.dart';

final GamePoolOwner _alex = gamePoolOwner('alex', 'Switch', name: 'Alex');
final GamePoolOwner _alexPc = gamePoolOwner('alex', 'PC', name: 'Alex');
final GamePoolOwner _sam = gamePoolOwner('sam', 'Tabletop', name: 'Sam');

final GamePoolGame _azul = GamePoolGame(
  gameId: 'g-azul',
  title: 'Azul',
  owners: [_sam],
);
final GamePoolGame _catan = GamePoolGame(
  gameId: 'g-catan',
  title: 'Catan',
  owners: [_alex, _alexPc, _sam],
);
final GamePoolGame _celeste = GamePoolGame(
  gameId: 'g-celeste',
  title: 'Celeste',
  owners: [_alex],
);

/// The server's order, by title.
final List<GamePoolGame> _games = [_azul, _catan, _celeste];

void main() {
  late StreamController<List<GamePoolGame>?> cache;
  late StreamController<Hydration> hydration;
  late int reads;

  setUp(() {
    reads = 0;
    cache = StreamController<List<GamePoolGame>?>();
    hydration = StreamController<Hydration>();
  });

  // Not awaited: a controller nobody listened to never finishes closing.
  tearDown(() {
    unawaited(cache.close());
    unawaited(hydration.close());
  });

  /// Each read of the cache is a new subscription to a new [cache], as a
  /// drift watch is, so a retry's read is one the test can answer again.
  Stream<List<GamePoolGame>?> readCache() {
    reads++;
    if (reads > 1) cache = StreamController<List<GamePoolGame>?>();
    return cache.stream;
  }

  HouseholdGamePoolBloc build({
    bool withHydration = true,
    Future<void> Function()? onRetry,
  }) => HouseholdGamePoolBloc(
    games: readCache,
    hydration: withHydration ? hydration.stream : null,
    onRetry: onRetry,
  );

  const settled = Hydration(
    state: HydrationState.refreshed,
    everRefreshed: true,
    everConfirmed: true,
  );
  const running = Hydration(state: HydrationState.running);
  const failed = Hydration(
    state: HydrationState.failed,
    lastPassFailed: true,
  );

  test('starts loading', () {
    final bloc = build();
    addTearDown(bloc.close);
    expect(bloc.state, const HouseholdGamePoolLoading());
  });

  blocTest<HouseholdGamePoolBloc, HouseholdGamePoolState>(
    "keeps the server's title order, and offers each owner and platform once",
    build: build,
    act: (_) {
      hydration.add(settled);
      cache.add(_games);
    },
    expect: () => [
      isA<HouseholdGamePoolReady>()
          .having((s) => s.games, 'games', _games)
          .having((s) => s.shown, 'shown', _games)
          .having((s) => s.filter, 'filter', const GamePoolFilter())
          .having(
            (s) => s.owners.map((o) => o.memberId),
            'owners, first seen first',
            ['m-sam', 'm-alex'],
          )
          .having(
            (s) => s.platforms.map((p) => p.name),
            'platforms, by name',
            ['PC', 'Switch', 'Tabletop'],
          )
          .having((s) => s.refreshFailed, 'refreshFailed', false),
    ],
  );

  blocTest<HouseholdGamePoolBloc, HouseholdGamePoolState>(
    'waits for the first read while a pass runs over a game pool never read',
    build: build,
    act: (_) async {
      hydration.add(running);
      cache.add(null);
      await pumpEventQueue();
      cache.add(_games);
      hydration.add(settled);
    },
    expect: () => [
      isA<HouseholdGamePoolReady>().having((s) => s.games, 'games', _games),
    ],
  );

  blocTest<HouseholdGamePoolBloc, HouseholdGamePoolState>(
    'a game pool never read, with no pass running, is not loaded',
    build: () => build(withHydration: false),
    act: (_) => cache.add(null),
    expect: () => [const HouseholdGamePoolNotLoaded()],
  );

  blocTest<HouseholdGamePoolBloc, HouseholdGamePoolState>(
    'a game pool never read, after a failed pass, says the read failed',
    build: build,
    act: (_) {
      hydration.add(failed);
      cache.add(null);
    },
    expect: () => [const HouseholdGamePoolNotLoaded(refreshFailed: true)],
  );

  blocTest<HouseholdGamePoolBloc, HouseholdGamePoolState>(
    'a game pool cleared as gone reads as not loaded',
    build: build,
    act: (_) async {
      hydration.add(settled);
      cache.add(_games);
      await pumpEventQueue();
      cache.add(null);
    },
    skip: 1,
    expect: () => [const HouseholdGamePoolNotLoaded()],
  );

  blocTest<HouseholdGamePoolBloc, HouseholdGamePoolState>(
    'a filter narrows on the device, and keeps every game for the choices',
    build: build,
    act: (bloc) async {
      hydration.add(settled);
      cache.add(_games);
      await pumpEventQueue();
      bloc.add(
        const HouseholdGamePoolFilterChanged(GamePoolFilter(query: 'ce')),
      );
    },
    skip: 1,
    expect: () => [
      isA<HouseholdGamePoolReady>()
          .having((s) => s.shown, 'shown', [_celeste])
          .having((s) => s.games, 'games', _games)
          .having((s) => s.owners, 'owners', hasLength(2)),
    ],
  );

  blocTest<HouseholdGamePoolBloc, HouseholdGamePoolState>(
    'a cache update keeps the filter',
    build: build,
    act: (bloc) async {
      hydration.add(settled);
      cache.add(_games);
      await pumpEventQueue();
      bloc.add(
        const HouseholdGamePoolFilterChanged(
          GamePoolFilter(owners: {'m-alex'}, excludeOwners: true),
        ),
      );
      await pumpEventQueue();
      cache.add([_azul, _celeste]);
    },
    skip: 2,
    expect: () => [
      isA<HouseholdGamePoolReady>()
          .having(
            (s) => s.filter,
            'filter',
            const GamePoolFilter(owners: {'m-alex'}, excludeOwners: true),
          )
          .having((s) => s.shown, 'shown', [_azul]),
    ],
  );

  blocTest<HouseholdGamePoolBloc, HouseholdGamePoolState>(
    'a failed pass over cached rows keeps them and says so',
    build: build,
    act: (_) {
      hydration.add(failed);
      cache.add(_games);
    },
    expect: () => [
      isA<HouseholdGamePoolReady>()
          .having((s) => s.games, 'games', _games)
          .having((s) => s.refreshFailed, 'refreshFailed', true)
          .having((s) => s.refreshing, 'refreshing', false),
    ],
  );

  group('the retry', () {
    test('says it runs until its pass ends', () async {
      final pass = Completer<void>();
      final bloc = build(onRetry: () => pass.future);
      addTearDown(bloc.close);
      hydration.add(failed);
      cache.add(_games);
      await pumpEventQueue();

      bloc.add(const HouseholdGamePoolRetryRequested());
      await pumpEventQueue();
      expect(
        bloc.state,
        isA<HouseholdGamePoolReady>().having(
          (s) => s.refreshing,
          'refreshing',
          true,
        ),
      );

      hydration.add(settled);
      pass.complete();
      await pumpEventQueue();
      expect(
        bloc.state,
        isA<HouseholdGamePoolReady>()
            .having((s) => s.refreshing, 'refreshing', false)
            .having((s) => s.refreshFailed, 'refreshFailed', false),
      );
    });

    test('a request while its pass runs waits for that pass, and runs no '
        'other', () async {
      final pass = Completer<void>();
      var runs = 0;
      final bloc = build(
        onRetry: () {
          runs++;
          return pass.future;
        },
      );
      addTearDown(bloc.close);
      hydration.add(settled);
      cache.add(_games);
      await pumpEventQueue();

      final first = Completer<void>();
      bloc.add(HouseholdGamePoolRetryRequested(done: first));
      await pumpEventQueue();
      final second = Completer<void>();
      bloc.add(HouseholdGamePoolRetryRequested(done: second));
      await pumpEventQueue();

      expect(runs, 1);
      expect(first.isCompleted, isFalse);
      expect(second.isCompleted, isFalse, reason: "a pull's spinner holds");

      pass.complete();
      await pumpEventQueue();

      expect(first.isCompleted, isTrue);
      expect(second.isCompleted, isTrue);
      expect(runs, 1);
      expect(
        bloc.state,
        isA<HouseholdGamePoolReady>().having(
          (s) => s.refreshing,
          'refreshing',
          false,
        ),
      );
    });

    test('reads the cache again after a failed read', () async {
      final bloc = build(onRetry: () async {});
      addTearDown(bloc.close);
      hydration.add(settled);
      cache.addError(StateError('read failed'));
      await pumpEventQueue();
      expect(bloc.state, const HouseholdGamePoolError());

      bloc.add(const HouseholdGamePoolRetryRequested());
      await pumpEventQueue();
      expect(reads, 2);
      cache.add(_games);
      await pumpEventQueue();
      expect(bloc.state, isA<HouseholdGamePoolReady>());
    });

    test('is not offered without a pass to run', () {
      final bloc = build();
      addTearDown(bloc.close);
      expect(bloc.canRetry, isFalse);
    });
  });

  group('the cache ending', () {
    blocTest<HouseholdGamePoolBloc, HouseholdGamePoolState>(
      'keeps the rows it read',
      build: build,
      act: (_) async {
        hydration.add(settled);
        cache.add(_games);
        await pumpEventQueue();
        await cache.close();
      },
      expect: () => [isA<HouseholdGamePoolReady>()],
    );

    blocTest<HouseholdGamePoolBloc, HouseholdGamePoolState>(
      'before it answered, is an error',
      build: build,
      act: (_) async {
        hydration.add(settled);
        await cache.close();
      },
      expect: () => [const HouseholdGamePoolError()],
    );
  });
}
