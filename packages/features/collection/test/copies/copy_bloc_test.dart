import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:di/di.dart' show LocalClockService;
import 'package:drift_storage/drift_storage.dart';
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/src/copies/copy_bloc.dart';
import 'package:game_collection/src/copies/copy_event.dart';
import 'package:game_collection/src/copies/copy_state.dart';
import 'package:hydration/hydration.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart';

import '../support/fake_copies.dart';
import '../support/list_items.dart';

class _MockGameCollectionRepository extends Mock
    implements GameCollectionRepository {}

class _MockBgeLogger extends Mock implements BgeLogger {}

const _c1 = CollectionCopy(id: 'c1');
const _c2 = CollectionCopy(id: 'c2');
const _local = CollectionCopy(id: 'local', isLocalOnly: true);
const _server = CollectionCopy(id: 'server');

/// Pins the copy page's bloc (#1134): what it shows of the copy and its entry,
/// the ids it follows, and when a copy is gone rather than on its way.
void main() {
  late _MockGameCollectionRepository repository;
  late _MockBgeLogger logger;
  late StreamController<GameCollectionListItem?> entries;
  late FakeCopies copies;

  final item = listItem('gc_1', title: 'Wingspan');

  setUp(() {
    repository = _MockGameCollectionRepository();
    logger = _MockBgeLogger();
    entries = StreamController<GameCollectionListItem?>.broadcast();
    copies = FakeCopies();
    when(() => repository.watchCollectionListItem('gc_1'))
        .thenAnswer((_) => entries.stream);
    when(() => repository.watchCopies('gc_1'))
        .thenAnswer((_) => copies.watch());
  });

  tearDown(() {
    unawaited(entries.close());
    unawaited(copies.close());
  });

  CopyBloc build({String copyId = 'c1', Stream<Hydration>? hydration}) =>
      CopyBloc(
        repository: repository,
        entryId: 'gc_1',
        copyId: copyId,
        hydration: hydration,
        logger: logger,
      );

  Future<void> entry(GameCollectionListItem? item) {
    entries.add(item);
    return pumpEventQueue();
  }

  Future<void> list(List<CollectionCopy> held) {
    copies.add(held);
    return pumpEventQueue();
  }

  CopyState ready(CollectionCopy copy, [GameCollectionListItem? of]) =>
      CopyState(view: CopyView.ready, copy: copy, item: of ?? item);

  CopyState gone([CollectionCopy? copy, GameCollectionListItem? of]) =>
      CopyState(view: CopyView.gone, copy: copy, item: of);

  blocTest<CopyBloc, CopyState>(
    'is loading until both the entry and its copies have been read',
    build: build,
    act: (bloc) async {
      await entry(item);
      expect(bloc.state.view, CopyView.loading);
      await list(const [_c2, _c1]);
    },
    expect: () => [ready(_c1)],
  );

  blocTest<CopyBloc, CopyState>(
    'shows the copy as it changes, and its entry',
    build: build,
    act: (bloc) async {
      await list(const [_c1]);
      await entry(item);
      await list([_c1.copyWith(condition: GameCondition.good)]);
      await entry(listItem('gc_1', title: 'Wingspan', quantity: 2));
    },
    expect: () => [
      ready(_c1),
      ready(_c1.copyWith(condition: GameCondition.good)),
      ready(
        _c1.copyWith(condition: GameCondition.good),
        listItem('gc_1', title: 'Wingspan', quantity: 2),
      ),
    ],
  );

  blocTest<CopyBloc, CopyState>(
    'another copy changing changes nothing',
    build: build,
    act: (bloc) async {
      await entry(item);
      await list(const [_c1]);
      await list(const [_c1, _c2]);
    },
    expect: () => [ready(_c1)],
  );

  group('gone', () {
    blocTest<CopyBloc, CopyState>(
      'is a copy that was removed, and keeps what it was',
      build: build,
      act: (bloc) async {
        await entry(item);
        await list(const [_c1, _c2]);
        await list(const [_c2]);
      },
      skip: 1,
      expect: () => [gone(_c1, item)],
    );

    blocTest<CopyBloc, CopyState>(
      'is said once, whatever changes after it',
      build: build,
      act: (bloc) async {
        await entry(item);
        await list(const [_c1, _c2]);
        await list(const [_c2]);
        await list(const []);
        await entry(null);
      },
      skip: 1,
      expect: () => [gone(_c1, item)],
    );

    blocTest<CopyBloc, CopyState>(
      'is a copy of an entry that was removed',
      build: build,
      act: (bloc) async {
        await entry(item);
        await list(const [_c1]);
        await entry(null);
        await list(const []);
      },
      skip: 1,
      expect: () => [gone(_c1, item)],
    );

    blocTest<CopyBloc, CopyState>(
      'is a copy the entry does not hold when it is opened',
      build: build,
      act: (bloc) async {
        await entry(item);
        await list(const [_c2]);
      },
      expect: () => [gone(null, item)],
    );

    blocTest<CopyBloc, CopyState>(
      'ends when the copy is there again, as when its removal is discarded',
      build: build,
      act: (bloc) async {
        await entry(item);
        await list(const [_c1]);
        await list(const []);
        await list(const [_c1]);
      },
      skip: 2,
      expect: () => [ready(_c1)],
    );
  });

  group('a copy whose id changes', () {
    blocTest<CopyBloc, CopyState>(
      'is followed as its add syncs',
      build: () => build(copyId: 'local'),
      act: (bloc) async {
        await entry(item);
        await list(const [_c1, _local]);
        when(() => repository.reconciledCopyId('local')).thenReturn('server');
        await list(const [_c1, _server]);
        expect(bloc.copyId, 'server');
        // And watched under the id it has now.
        await list(const [_c1]);
      },
      expect: () => [ready(_local), ready(_server), gone(_server, item)],
    );

    blocTest<CopyBloc, CopyState>(
      'is found when it had moved before it was opened',
      setUp: () =>
          when(() => repository.reconciledCopyId('local')).thenReturn('server'),
      build: () => build(copyId: 'local'),
      act: (bloc) async {
        await entry(item);
        await list(const [_server]);
      },
      expect: () => [ready(_server)],
    );

    // A copy that arrives as another goes is a copy of its own: only the
    // repository says which one took a local copy's place.
    blocTest<CopyBloc, CopyState>(
      'is gone where nothing says where it went',
      build: () => build(copyId: 'local'),
      act: (bloc) async {
        await entry(item);
        await list(const [_local]);
        await list(const [_server]);
      },
      skip: 1,
      expect: () => [gone(_local, item)],
    );

    blocTest<CopyBloc, CopyState>(
      'is not followed round a loop',
      setUp: () {
        when(() => repository.reconciledCopyId('a')).thenReturn('b');
        when(() => repository.reconciledCopyId('b')).thenReturn('a');
      },
      build: () => build(copyId: 'a'),
      act: (bloc) async {
        await entry(item);
        await list(const [_c1]);
      },
      expect: () => [gone(null, item)],
    );
  });

  group('an entry whose id changes', () {
    late StreamController<GameCollectionListItem?> moved;

    setUp(() {
      moved = StreamController<GameCollectionListItem?>.broadcast();
      when(() => repository.watchCollectionListItem('gc_server'))
          .thenAnswer((_) => moved.stream);
    });

    tearDown(() => unawaited(moved.close()));

    blocTest<CopyBloc, CopyState>(
      'is followed, and the copy stays meanwhile',
      build: () => build(copyId: 'local'),
      act: (bloc) async {
        await entry(item);
        await list(const [_local]);
        when(() => repository.reconciledCollectionEntryId('gc_1'))
            .thenReturn('gc_server');
        when(() => repository.reconciledCopyId('local')).thenReturn('server');
        await entry(null);
        expect(bloc.entryId, 'gc_server');
        // The copies' watch follows the entry itself.
        await list(const [_server]);
        moved.add(listItem('gc_server', title: 'Wingspan'));
        await pumpEventQueue();
      },
      expect: () => [
        ready(_local),
        ready(_server),
        ready(_server, listItem('gc_server', title: 'Wingspan')),
      ],
      verify: (_) {
        verify(() => repository.watchCopies(any())).called(1);
        expect(entries.hasListener, isFalse);
      },
    );

    // The order drift answers in as an add's reconcile commits: the copies,
    // then the entry's null.
    blocTest<CopyBloc, CopyState>(
      'is followed when its copies answer before its null',
      build: () => build(copyId: 'local'),
      act: (bloc) async {
        await entry(item);
        await list(const [_local]);
        when(() => repository.reconciledCollectionEntryId('gc_1'))
            .thenReturn('gc_server');
        when(() => repository.reconciledCopyId('local')).thenReturn('server');
        await list(const [_server]);
        await entry(null);
        expect(bloc.entryId, 'gc_server');
        moved.add(listItem('gc_server', title: 'Wingspan'));
        await pumpEventQueue();
      },
      expect: () => [
        ready(_local),
        ready(_server),
        ready(_server, listItem('gc_server', title: 'Wingspan')),
      ],
    );

    blocTest<CopyBloc, CopyState>(
      'is followed when it moves before the first copies answer',
      build: () => build(copyId: 'local'),
      act: (bloc) async {
        await entry(item);
        when(() => repository.reconciledCollectionEntryId('gc_1'))
            .thenReturn('gc_server');
        when(() => repository.reconciledCopyId('local')).thenReturn('server');
        await entry(null);
        expect(bloc.state.view, CopyView.loading);
        moved.add(listItem('gc_server', title: 'Wingspan'));
        await pumpEventQueue();
        expect(bloc.state.view, CopyView.loading);
        await list(const [_server]);
      },
      expect: () => [
        ready(_server, listItem('gc_server', title: 'Wingspan')),
      ],
    );

    blocTest<CopyBloc, CopyState>(
      'is watched under the new id when it had moved before it was opened',
      setUp: () {
        when(() => repository.reconciledCollectionEntryId('gc_1'))
            .thenReturn('gc_server');
        when(() => repository.watchCopies('gc_server'))
            .thenAnswer((_) => copies.watch());
      },
      build: build,
      act: (bloc) async {
        moved.add(listItem('gc_server', title: 'Wingspan'));
        await list(const [_c1]);
      },
      expect: () => [ready(_c1, listItem('gc_server', title: 'Wingspan'))],
      verify: (bloc) => expect(bloc.entryId, 'gc_server'),
    );

    blocTest<CopyBloc, CopyState>(
      'and then goes is gone',
      build: build,
      act: (bloc) async {
        await entry(item);
        await list(const [_c1]);
        when(() => repository.reconciledCollectionEntryId('gc_1'))
            .thenReturn('gc_server');
        await entry(null);
        moved.add(null);
        await pumpEventQueue();
      },
      skip: 1,
      expect: () => [gone(_c1, item)],
    );
  });

  group('before the cache has it', () {
    late StreamController<Hydration> hydration;

    setUp(() => hydration = StreamController<Hydration>.broadcast());
    tearDown(() => unawaited(hydration.close()));

    Future<void> say(Hydration reading) {
      hydration.add(reading);
      return pumpEventQueue();
    }

    blocTest<CopyBloc, CopyState>(
      'a copy not held is loading while a pass could bring it, then gone',
      build: () => build(hydration: hydration.stream),
      act: (bloc) async {
        await entry(item);
        await list(const []);
        expect(bloc.state.view, CopyView.loading);
        await say(const Hydration(state: HydrationState.running));
        expect(bloc.state.view, CopyView.loading);
        await say(const Hydration(everRefreshed: true));
      },
      expect: () => [gone(null, item)],
    );

    blocTest<CopyBloc, CopyState>(
      'an entry not held is loading the same way',
      build: () => build(hydration: hydration.stream),
      act: (bloc) async {
        await say(const Hydration(state: HydrationState.running));
        await entry(null);
        await list(const []);
        expect(bloc.state.view, CopyView.loading);
        await say(const Hydration());
      },
      expect: () => [gone()],
    );

    blocTest<CopyBloc, CopyState>(
      'the pass brings it',
      build: () => build(hydration: hydration.stream),
      act: (bloc) async {
        await say(const Hydration(state: HydrationState.running));
        await entry(null);
        await list(const []);
        await entry(item);
        await list(const [_c1]);
      },
      expect: () => [ready(_c1)],
    );

    blocTest<CopyBloc, CopyState>(
      'a copy not held once a pass has landed is gone at once',
      build: () => build(hydration: hydration.stream),
      act: (bloc) async {
        await say(
          const Hydration(state: HydrationState.running, everRefreshed: true),
        );
        await entry(item);
        await list(const [_c2]);
      },
      expect: () => [gone(null, item)],
    );

    blocTest<CopyBloc, CopyState>(
      'a copy that was read and goes is gone, whatever pass is running',
      build: () => build(hydration: hydration.stream),
      act: (bloc) async {
        await say(const Hydration(state: HydrationState.running));
        await entry(item);
        await list(const [_c1]);
        await list(const []);
      },
      skip: 1,
      expect: () => [gone(_c1, item)],
    );

    for (final (name, fail) in [
      ('the entry watch', () => entries.addError(StateError('boom'))),
      ('the copies watch', () => copies.addError(StateError('boom'))),
    ]) {
      blocTest<CopyBloc, CopyState>(
        'a copy not held is loading again as $name recovers from a failure',
        build: () => build(hydration: hydration.stream),
        act: (bloc) async {
          await say(const Hydration(state: HydrationState.running));
          await entry(item);
          fail();
          await pumpEventQueue();
          await list(const []);
          await entry(item);
          await say(const Hydration());
        },
        expect: () => [
          const CopyState(view: CopyView.error),
          const CopyState(),
          gone(null, item),
        ],
      );
    }

    blocTest<CopyBloc, CopyState>(
      'a status that ends settles it',
      build: () => build(hydration: hydration.stream),
      act: (bloc) async {
        await entry(item);
        await list(const []);
        await hydration.close();
        await pumpEventQueue();
      },
      expect: () => [gone(null, item)],
    );

    blocTest<CopyBloc, CopyState>(
      'a status that fails is logged',
      build: () => build(hydration: hydration.stream),
      act: (bloc) async {
        hydration.addError(StateError('boom'));
        await pumpEventQueue();
      },
      expect: () => const <CopyState>[],
      verify: (_) => verify(
        () => logger.warn(
          any(),
          error: any(named: 'error'),
          stackTrace: any(named: 'stackTrace'),
        ),
      ).called(1),
    );
  });

  group('a failure', () {
    for (final (name, fail) in [
      ('of the entry watch', () => entries.addError(StateError('boom'))),
      ('of the copies watch', () => copies.addError(StateError('boom'))),
    ]) {
      blocTest<CopyBloc, CopyState>(
        '$name is error, logged, and a retry watches both again',
        build: build,
        act: (bloc) async {
          await entry(item);
          await list(const [_c1]);
          fail();
          await pumpEventQueue();
          bloc
            ..add(const CopyRetried())
            ..add(const CopyRetried());
          await pumpEventQueue();
          expect(copies.watches, 2);
          expect(copies.live, 1);
          await entry(item);
        },
        skip: 1,
        expect: () => [
          CopyState(view: CopyView.error, copy: _c1, item: item),
          CopyState(copy: _c1, item: item),
          ready(_c1),
        ],
        verify: (_) => verify(
          () => logger.warn(
            any(),
            error: any(named: 'error'),
            stackTrace: any(named: 'stackTrace'),
          ),
        ).called(1),
      );
    }

    blocTest<CopyBloc, CopyState>(
      'is not shown ready again by a retry until both watches have answered',
      build: build,
      act: (bloc) async {
        await entry(item);
        await list(const [_c1]);
        entries.addError(StateError('boom'));
        await pumpEventQueue();
        final again = FakeCopies();
        addTearDown(again.close);
        when(() => repository.watchCopies('gc_1'))
            .thenAnswer((_) => again.watch());
        bloc.add(const CopyRetried());
        await pumpEventQueue();
        await entry(item);
        expect(bloc.state.view, CopyView.loading);
        again.add([_c1.copyWith(condition: GameCondition.poor)]);
        await pumpEventQueue();
      },
      skip: 3,
      expect: () => [ready(_c1.copyWith(condition: GameCondition.poor))],
    );

    blocTest<CopyBloc, CopyState>(
      'of one watch stands while the other goes on',
      build: build,
      act: (bloc) async {
        await entry(item);
        await list(const [_c1]);
        copies.addError(StateError('boom'));
        await pumpEventQueue();
        await entry(listItem('gc_1', title: 'Wingspan', quantity: 2));
        await list(const [_c1]);
      },
      skip: 1,
      expect: () => [
        CopyState(view: CopyView.error, copy: _c1, item: item),
        ready(_c1, listItem('gc_1', title: 'Wingspan', quantity: 2)),
      ],
    );

    blocTest<CopyBloc, CopyState>(
      'a retry in any other view does nothing',
      build: build,
      act: (bloc) async {
        await entry(item);
        await list(const [_c1]);
        bloc.add(const CopyRetried());
        await pumpEventQueue();
        expect(copies.watches, 1);
      },
      expect: () => [ready(_c1)],
    );

    for (final (name, end) in [
      ('the entry watch', () => entries.close()),
      ('the copies watch', () => copies.close()),
    ]) {
      blocTest<CopyBloc, CopyState>(
        'is $name closing before it answers',
        build: build,
        act: (bloc) async {
          await end();
          await pumpEventQueue();
        },
        expect: () => const [CopyState(view: CopyView.error)],
      );

      blocTest<CopyBloc, CopyState>(
        'is not $name closing after the copy was read',
        build: build,
        act: (bloc) async {
          await entry(item);
          await list(const [_c1]);
          await end();
          await pumpEventQueue();
        },
        expect: () => [ready(_c1)],
      );
    }
  });

  group('over the real repository, a copy is never gone as its add syncs', () {
    const userId = 'user-abc';

    late ServerDatabase db;
    late GameCollectionRepositoryImpl collection;

    setUp(() async {
      db = inMemoryServerDatabase();
      collection = GameCollectionRepositoryImpl(
        db: db,
        syncQueue: SyncQueueRepositoryImpl(
          db,
          const LocalClockService(),
          userId: userId,
        ),
        currentUserId: userId,
        clock: const LocalClockService(),
      );
      await GameRepositoryImpl(db, userId: userId).cachePlatformGameSummaries(
        const [
          PlatformGameSummary(
            id: 'pg-1',
            platformId: 'plat-1',
            platformName: 'Board game',
            game: GameSummary(id: 'g-1', title: 'Wingspan'),
          ),
        ],
      );
    });

    tearDown(() => db.close());

    GameCollection stored(String id, {int quantity = 1}) => GameCollection(
      id: id,
      userId: userId,
      platformGameId: 'pg-1',
      medium: GameMedium.physical,
      quantity: quantity,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026, 1, quantity),
    );

    CollectionCopy dated(String id, int year) =>
        CollectionCopy(id: id, createdAt: DateTime.utc(year));

    /// Opens the copy [localId] of [entryId], has the server answer its add
    /// with [answer], and waits until the page shows the server's copy of
    /// [endsOn]. Whatever it showed on the way.
    Future<List<CopyState>> syncs({
      required String entryId,
      required String localId,
      required String queueId,
      required CollectionEntrySnapshot answer,
      required String endsOn,
    }) async {
      final bloc = CopyBloc(
        repository: collection,
        entryId: entryId,
        copyId: localId,
        logger: logger,
      );
      addTearDown(bloc.close);
      final shown = <CopyState>[];
      final watch = bloc.stream.listen(shown.add);
      addTearDown(watch.cancel);
      await bloc.stream.firstWhere((state) => state.view == CopyView.ready);

      final ended = bloc.stream.firstWhere(
        (state) => state.copy?.id == 'server' && state.item?.entry.id == endsOn,
      );
      await collection.reconcileFromServer(
        answer,
        completedSyncQueueId: queueId,
        copyMove: (localId: localId, serverId: 'server'),
      );
      await ended;
      await pumpEventQueue();
      expect(bloc.copyId, 'server');
      expect(bloc.entryId, endsOn);
      return shown;
    }

    test('to an entry the server has', () async {
      await collection.mergeFromServer([
        CollectionEntrySnapshot(
          entry: stored('gc-1'),
          copies: [dated('a', 2020)],
        ),
      ], removalsSince: await collection.removalMark());
      final queued = await collection.addCopy(collectionId: 'gc-1');

      final shown = await syncs(
        entryId: 'gc-1',
        localId: (queued.operation as AddCopyOperation).copyId,
        queueId: queued.syncQueueId,
        answer: CollectionEntrySnapshot(
          entry: stored('gc-1', quantity: 2),
          copies: [dated('a', 2020), dated('server', 2026)],
        ),
        endsOn: 'gc-1',
      );

      expect(shown.map((state) => state.view), everyElement(CopyView.ready));
    });

    test('with its entry', () async {
      final added = await collection.addToCollection(
        platformGameId: 'pg-1',
        medium: GameMedium.physical,
      );
      final queued = added.queued.single;

      final shown = await syncs(
        entryId: added.entry.id,
        localId: (queued.operation as AddToCollectionOperation).copyId!,
        queueId: queued.syncQueueId,
        answer: CollectionEntrySnapshot(
          entry: stored('gc-server'),
          copies: [dated('server', 2026)],
        ),
        endsOn: 'gc-server',
      );

      expect(shown.map((state) => state.view), everyElement(CopyView.ready));
    });
  });

  test('closing lets every watch go', () async {
    final hydration = StreamController<Hydration>.broadcast();
    addTearDown(hydration.close);
    final bloc = build(hydration: hydration.stream);
    await pumpEventQueue();
    expect(copies.live, 1);

    await bloc.close();

    expect(copies.live, 0);
    expect(entries.hasListener, isFalse);
    expect(hydration.hasListener, isFalse);
  });

  test('what it logs and its state print say nothing of what the owner keeps '
      'private', () async {
    final printed = <String>[];
    when(
      () => logger.warn(
        any(),
        error: any(named: 'error'),
        stackTrace: any(named: 'stackTrace'),
      ),
    ).thenAnswer(
      (invocation) => printed.add('${invocation.positionalArguments}'),
    );
    final bloc = build();
    addTearDown(bloc.close);
    const copy = CollectionCopy(
      id: 'c1',
      acquiredFrom: 'A flea market',
      pricePaid: Money(amount: 4999, currency: 'USD'),
      currentValue: Money(amount: 12000, currency: 'USD'),
      note: 'Missing the bird feeder',
    );
    await entry(item);
    await list([copy.copyWith(acquiredOn: PartialDate.year(1987))]);
    printed
      ..add('${bloc.state}')
      ..add('${CopyCopiesChanged([bloc.state.copy!])}');
    copies.addError(StateError('boom'));
    await pumpEventQueue();

    expect(printed, hasLength(3));
    for (final secret in [
      'flea',
      '4999',
      '12000',
      'bird feeder',
      '1987',
    ]) {
      expect(printed.join('\n'), isNot(contains(secret)));
    }
  });
}
