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
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

import '../support/fake_copies.dart';
import '../support/list_items.dart';

class _MockGameCollectionRepository extends Mock
    implements GameCollectionRepository {}

class _MockRemote extends Mock implements GameCollectionRemoteDataSource {}

class _MockSender extends Mock implements SyncOperationSender {}

class _MockBgeLogger extends Mock implements BgeLogger {}

const _c1 = CollectionCopy(id: 'c1');
const _c2 = CollectionCopy(id: 'c2');
const _local = CollectionCopy(id: 'local', isLocalOnly: true);
const _server = CollectionCopy(id: 'server');

/// Pins the copy page's bloc (#1134): what it shows of the copy and its entry,
/// the ids it follows, and when a copy is gone rather than on its way.
void main() {
  late _MockGameCollectionRepository repository;
  late _MockRemote remote;
  late _MockBgeLogger logger;
  late StreamController<GameCollectionListItem?> entries;
  late FakeCopies copies;

  final item = listItem('gc_1', title: 'Wingspan');

  setUpAll(() {
    registerFallbackValue(CopyDraft.empty);
    registerFallbackValue(<CopyField>{});
    registerFallbackValue(_c1);
  });

  setUp(() {
    repository = _MockGameCollectionRepository();
    remote = _MockRemote();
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

  CopyBloc build({
    String copyId = 'c1',
    Stream<Hydration>? hydration,
    Future<bool> Function()? confirmSession,
    Future<void> Function()? refresh,
  }) => CopyBloc(
    repository: repository,
    remote: remote,
    sender: _MockSender(),
    entryId: 'gc_1',
    copyId: copyId,
    hydration: hydration,
    confirmSession: confirmSession,
    refresh: refresh,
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

  group('an edit', () {
    final base = CollectionCopy(
      id: 'c1',
      release: const CopyRelease(id: 'r1', editionName: 'Deluxe'),
      condition: GameCondition.good,
      acquiredOn: PartialDate.month(2019, 3),
      acquiredFrom: 'A flea market',
      pricePaid: const Money(amount: 4999, currency: 'USD'),
      currentValue: const Money(amount: 12000, currency: 'EUR'),
      note: ' Kept *at home* ',
    );

    /// What the form holds when nothing was touched.
    final untouched = CopyDraft(
      condition: base.condition,
      acquiredOn: base.acquiredOn,
      acquiredFrom: base.acquiredFrom,
      pricePaid: base.pricePaid,
      currentValue: base.currentValue,
      note: base.note,
    );
    final answer = base.copyWith(note: 'New');

    void answering(Future<CollectionCopy> Function() answer) => when(
      () => remote.updateCopy(
        any(),
        any(),
        set: any(named: 'set'),
        clear: any(named: 'clear'),
      ),
    ).thenAnswer((_) => answer());

    setUp(() {
      answering(() async => answer);
      when(() => repository.writeOwnedCopy(any(), any()))
          .thenAnswer((_) async {});
      when(
        () => logger.warn(
          any(),
          error: any(named: 'error'),
          stackTrace: any(named: 'stackTrace'),
          context: any(named: 'context'),
        ),
      ).thenReturn(null);
    });

    Future<CopyBloc> opened({
      Future<bool> Function()? confirmSession,
      Future<void> Function()? refresh,
    }) async {
      final bloc = build(confirmSession: confirmSession, refresh: refresh);
      addTearDown(bloc.close);
      await entry(item);
      await list([base]);
      return bloc;
    }

    Future<void> submit(CopyBloc bloc, CopyDraft draft) {
      bloc.add(CopyEditSubmitted(base: base, draft: draft));
      return pumpEventQueue();
    }

    /// Exactly one patch went out, of these.
    void expectSent(CopyDraft set, [Set<CopyField> clear = const {}]) {
      final captured = verify(
        () => remote.updateCopy(
          'gc_1',
          'c1',
          set: captureAny(named: 'set'),
          clear: captureAny(named: 'clear'),
        ),
      ).captured;
      expect(captured, [set, clear]);
    }

    void nothingSent() => verifyNever(
      () => remote.updateCopy(
        any(),
        any(),
        set: any(named: 'set'),
        clear: any(named: 'clear'),
      ),
    );

    test('that changes nothing sends nothing, and is saved', () async {
      final bloc = await opened();

      await submit(bloc, untouched);

      nothingSent();
      expect(bloc.state.action, CopyAction.saved);
      expect(bloc.state.changed, isFalse);
      verifyNever(() => repository.writeOwnedCopy(any(), any()));
    });

    for (final (name, draft, set) in [
      (
        'the condition',
        untouched.copyWith(condition: GameCondition.poor),
        const CopyDraft(condition: GameCondition.poor),
      ),
      (
        'the date, to another precision',
        untouched.copyWith(acquiredOn: PartialDate.year(2019)),
        CopyDraft(acquiredOn: PartialDate.year(2019)),
      ),
      (
        'where from',
        untouched.copyWith(acquiredFrom: 'A friend'),
        const CopyDraft(acquiredFrom: 'A friend'),
      ),
      (
        'the price',
        untouched.copyWith(
          pricePaid: const Money(amount: 5000, currency: 'USD'),
        ),
        const CopyDraft(pricePaid: Money(amount: 5000, currency: 'USD')),
      ),
      (
        "the price's currency",
        untouched.copyWith(
          pricePaid: const Money(amount: 4999, currency: 'EUR'),
        ),
        const CopyDraft(pricePaid: Money(amount: 4999, currency: 'EUR')),
      ),
      (
        'the value, to nothing at all of it',
        untouched.copyWith(
          currentValue: const Money(amount: 0, currency: 'EUR'),
        ),
        const CopyDraft(currentValue: Money(amount: 0, currency: 'EUR')),
      ),
      (
        'the note',
        untouched.copyWith(note: 'New'),
        const CopyDraft(note: 'New'),
      ),
    ]) {
      test('of $name sends that and nothing else', () async {
        final bloc = await opened();

        await submit(bloc, draft);

        expectSent(set);
        expect(bloc.state.action, CopyAction.saved);
        expect(bloc.state.changed, isTrue);
      });
    }

    for (final (field, draft) in [
      (CopyField.condition, untouched.copyWith(condition: null)),
      (CopyField.acquiredOn, untouched.copyWith(acquiredOn: null)),
      (CopyField.acquiredFrom, untouched.copyWith(acquiredFrom: null)),
      (CopyField.pricePaid, untouched.copyWith(pricePaid: null)),
      (CopyField.currentValue, untouched.copyWith(currentValue: null)),
      (CopyField.note, untouched.copyWith(note: null)),
    ]) {
      test(
        'that clears ${field.name} names it, and sends nothing else',
        () async {
          final bloc = await opened();

          await submit(bloc, draft);

          expectSent(CopyDraft.empty, {field});
        },
      );
    }

    test('sets some fields and clears others in one patch', () async {
      final bloc = await opened();

      await submit(
        bloc,
        untouched.copyWith(
          condition: null,
          note: null,
          acquiredFrom: 'A friend',
        ),
      );

      expectSent(
        const CopyDraft(acquiredFrom: 'A friend'),
        {CopyField.condition, CopyField.note},
      );
    });

    // What is only blank reads as none on every screen.
    test('of a copy whose text is blank has nothing to clear', () async {
      final bloc = await opened();
      bloc.add(
        CopyEditSubmitted(
          base: base.copyWith(acquiredFrom: '  ', note: ' \n'),
          draft: untouched.copyWith(acquiredFrom: null, note: null),
        ),
      );
      await pumpEventQueue();

      nothingSent();
      expect(bloc.state.changed, isFalse);
    });

    // Another client may keep the spaces, and the field's text is trimmed.
    test(
      'leaves where from as it is when only spaces around it differ',
      () async {
        final bloc = await opened();
        bloc.add(
          CopyEditSubmitted(
            base: base.copyWith(acquiredFrom: ' A flea market '),
            draft: untouched,
          ),
        );
        await pumpEventQueue();

        nothingSent();
      },
    );

    // A row that changed under the open form must not make what nobody touched
    // look changed, nor be written over.
    test('is judged by the copy the form started from', () async {
      final bloc = await opened();
      await list([base.copyWith(note: 'Changed elsewhere')]);

      await submit(bloc, untouched.copyWith(condition: GameCondition.poor));

      expectSent(const CopyDraft(condition: GameCondition.poor));
    });

    test('goes to the ids the copy and its entry have by then', () async {
      when(() => repository.reconciledCopyId('local')).thenReturn('server');
      when(() => repository.reconciledCollectionEntryId('gc_1'))
          .thenReturn('gc_server');
      final moved = StreamController<GameCollectionListItem?>.broadcast();
      addTearDown(moved.close);
      when(() => repository.watchCollectionListItem('gc_server'))
          .thenAnswer((_) => moved.stream);
      when(() => repository.watchCopies('gc_server'))
          .thenAnswer((_) => copies.watch());
      final bloc = build(copyId: 'local');
      addTearDown(bloc.close);
      copies.add(const [_server]);
      moved.add(item);
      await pumpEventQueue();

      bloc.add(
        const CopyEditSubmitted(
          base: _server,
          draft: CopyDraft(note: 'New'),
        ),
      );
      await pumpEventQueue();

      verify(
        () => remote.updateCopy(
          'gc_server',
          'server',
          set: const CopyDraft(note: 'New'),
        ),
      ).called(1);
      verify(() => repository.writeOwnedCopy('gc_server', answer)).called(1);
    });

    test('that lands stores the answer, reads the entry again, and is '
        'saved', () async {
      var refreshed = 0;
      final bloc = await opened(refresh: () async => refreshed++);
      final states = <CopyAction>[];
      final sub = bloc.stream.listen((state) => states.add(state.action));
      addTearDown(sub.cancel);

      await submit(bloc, untouched.copyWith(note: 'New'));

      verify(() => repository.writeOwnedCopy('gc_1', answer)).called(1);
      expect(refreshed, 1);
      expect(states, [CopyAction.saving, CopyAction.saved]);
      expect(bloc.state.view, CopyView.ready);
    });

    test('that lands is saved before the entry has been read again', () async {
      final reading = Completer<void>();
      final bloc = await opened(refresh: () => reading.future);

      await submit(bloc, untouched.copyWith(note: 'New'));

      expect(bloc.state.action, CopyAction.saved);
      reading.complete();
    });

    test('that lands is saved though this device could not store it, and the '
        'entry is read again all the same', () async {
      when(() => repository.writeOwnedCopy(any(), any()))
          .thenThrow(StateError('disposed'));
      var refreshed = 0;
      final bloc = await opened(refresh: () async => refreshed++);

      await submit(bloc, untouched.copyWith(note: 'New'));

      expect(bloc.state.action, CopyAction.saved);
      expect(refreshed, 1);
    });

    test('that lands is saved though reading the entry fails', () async {
      final bloc = await opened(refresh: () async => throw StateError('boom'));

      await submit(bloc, untouched.copyWith(note: 'New'));

      expect(bloc.state.action, CopyAction.saved);
    });

    for (final (code, failure) in [
      (CollectionErrorCode.dateInFuture, CopyEditFailure.dateInFuture),
      (CollectionErrorCode.dateOrder, CopyEditFailure.dateOrder),
      (CollectionErrorCode.currencyUnknown, CopyEditFailure.currencyUnknown),
      (CollectionErrorCode.conditionDigital, CopyEditFailure.conditionDigital),
      (CollectionErrorCode.releaseNotFound, CopyEditFailure.rejected),
      (null, CopyEditFailure.rejected),
    ]) {
      test(
        'refused with ${code?.wire ?? 'no code'} is ${failure.name}',
        () async {
          answering(
            () async => throw GameCollectionRemotePermanentException(
              'refused',
              statusCode: 400,
              code: code,
            ),
          );
          var refreshed = 0;
          final bloc = await opened(refresh: () async => refreshed++);

          await submit(bloc, untouched.copyWith(note: 'New'));

          expect(bloc.state.action, CopyAction.saveFailed);
          expect(bloc.state.failure, failure);
          expect(bloc.state.view, CopyView.ready);
          verifyNever(() => repository.writeOwnedCopy(any(), any()));
          expect(refreshed, 0);
        },
      );
    }

    // A proxy's page with a 200 is no answer of the server's, and the edit
    // can be sent again.
    for (final (name, error) in [
      (
        'a dropped connection',
        const GameCollectionRemoteTransientException('offline'),
      ),
      (
        'a success that could not be read',
        const GameCollectionRemotePermanentException('?', statusCode: 200),
      ),
      ('a bug', ArgumentError('clear')),
      ('anything else', StateError('boom')),
    ]) {
      test('lost to $name is failed, and can be sent again', () async {
        answering(() => Future.error(error));
        final bloc = await opened();

        await submit(bloc, untouched.copyWith(note: 'New'));
        expect(bloc.state.action, CopyAction.saveFailed);
        expect(bloc.state.failure, CopyEditFailure.failed);
        expect(bloc.state.view, CopyView.ready);

        answering(() async => answer);
        await submit(bloc, untouched.copyWith(note: 'New'));
        expect(bloc.state.action, CopyAction.saved);
        expect(bloc.state.failure, isNull);
      });
    }

    group('of a copy the server no longer has', () {
      for (final (name, error) in [
        (
          'the copy',
          const GameCollectionCopyNotFoundException('gone'),
        ),
        ('its entry', const GameCollectionNotFoundException('gone')),
      ]) {
        test('($name) shows it gone, though it is still cached, and reads the '
            'entry again', () async {
          answering(() => Future.error(error));
          var refreshed = 0;
          final bloc = await opened(refresh: () async => refreshed++);

          await submit(bloc, untouched.copyWith(note: 'New'));

          expect(bloc.state.view, CopyView.gone);
          expect(bloc.state.copy, base);
          expect(bloc.state.item, item);
          expect(bloc.state.action, CopyAction.saveFailed);
          expect(bloc.state.failure, CopyEditFailure.gone);
          expect(refreshed, 1);
        });
      }

      test('stays gone while the cache still has it, as it changes and once '
          'it goes', () async {
        answering(
          () async => throw const GameCollectionCopyNotFoundException('gone'),
        );
        final bloc = await opened();
        await submit(bloc, untouched.copyWith(note: 'New'));
        final views = <CopyView>[];
        final sub = bloc.stream.listen((state) => views.add(state.view));
        addTearDown(sub.cancel);

        await list([base, _c2]);
        await entry(listItem('gc_1', title: 'Wingspan', quantity: 2));
        await list([base.copyWith(note: 'Later'), _c2]);
        await list(const [_c2]);

        expect(bloc.state.view, CopyView.gone);
        expect(views, isNot(contains(CopyView.ready)));
      });

      test('comes back once the cache lost it and has it again', () async {
        answering(
          () async => throw const GameCollectionCopyNotFoundException('gone'),
        );
        final bloc = await opened();
        await submit(bloc, untouched.copyWith(note: 'New'));
        await list(const [_c2]);

        await list([base, _c2]);

        expect(bloc.state.view, CopyView.ready);
      });
    });

    group('lost, names what it sent', () {
      test('both set and cleared, and has the collection read again', () async {
        answering(
          () => Future.error(
            const GameCollectionRemoteTransientException('off'),
          ),
        );
        var refreshed = 0;
        final bloc = await opened(refresh: () async => refreshed++);

        await submit(
          bloc,
          untouched.copyWith(note: null, acquiredFrom: 'A friend'),
        );

        expect(bloc.state.failure, CopyEditFailure.failed);
        expect(bloc.state.sent, {CopyField.acquiredFrom, CopyField.note});
        expect(refreshed, 1);
      });

      test('to anything else too', () async {
        answering(() => Future.error(StateError('boom')));
        var refreshed = 0;
        final bloc = await opened(refresh: () async => refreshed++);

        await submit(bloc, untouched.copyWith(note: 'New'));

        expect(bloc.state.sent, {CopyField.note});
        expect(refreshed, 1);
      });

      test('until that is said, whatever the page is shown', () async {
        answering(
          () => Future.error(
            const GameCollectionRemoteTransientException('off'),
          ),
        );
        final bloc = await opened();
        await submit(bloc, untouched.copyWith(note: 'New'));
        await list([base.copyWith(condition: GameCondition.poor)]);
        expect(bloc.state.sent, {CopyField.note});

        bloc.add(const CopyActionCleared());
        await pumpEventQueue();
        expect(bloc.state.sent, isEmpty);
      });

      test('as a refused one does, which reads nothing again', () async {
        answering(
          () => Future.error(
            const GameCollectionRemotePermanentException(
              'refused',
              statusCode: 400,
            ),
          ),
        );
        var refreshed = 0;
        final bloc = await opened(refresh: () async => refreshed++);

        await submit(bloc, untouched.copyWith(note: 'New'));

        expect(bloc.state.sent, {CopyField.note});
        expect(refreshed, 0);
      });

      test('none of it went out where the session was not confirmed', () async {
        for (final confirm in <Future<bool> Function()>[
          () async => false,
          () async => throw StateError('boom'),
        ]) {
          var refreshed = 0;
          final bloc = await opened(
            confirmSession: confirm,
            refresh: () async => refreshed++,
          );

          await submit(bloc, untouched.copyWith(note: 'New'));

          expect(bloc.state.failure, CopyEditFailure.failed);
          expect(bloc.state.sent, isEmpty);
          expect(refreshed, 0);
        }
      });
    });

    group('sent after one that was lost', () {
      Future<void> again(
        CopyBloc bloc,
        CopyDraft draft,
        Set<CopyField> resend,
      ) {
        bloc.add(
          CopyEditSubmitted(base: base, draft: draft, resend: resend),
        );
        return pumpEventQueue();
      }

      for (final (field, set) in [
        (CopyField.condition, CopyDraft(condition: base.condition)),
        (CopyField.acquiredOn, CopyDraft(acquiredOn: base.acquiredOn)),
        (CopyField.acquiredFrom, CopyDraft(acquiredFrom: base.acquiredFrom)),
        (CopyField.pricePaid, CopyDraft(pricePaid: base.pricePaid)),
        (CopyField.currentValue, CopyDraft(currentValue: base.currentValue)),
        (CopyField.note, CopyDraft(note: base.note)),
      ]) {
        test('sends ${field.name} as it is now, changed or not', () async {
          final bloc = await opened();

          await again(bloc, untouched, {field});

          expectSent(set);
          expect(bloc.state.changed, isTrue);
        });

        test('clears ${field.name} where it is none now', () async {
          final bloc = await opened();
          bloc.add(
            CopyEditSubmitted(
              base: _c1,
              draft: CopyDraft.empty,
              resend: {field},
            ),
          );
          await pumpEventQueue();

          expectSent(CopyDraft.empty, {field});
        });
      }

      test('sends what else changed, and nothing more', () async {
        final bloc = await opened();

        await again(bloc, untouched.copyWith(note: 'New'), {
          CopyField.acquiredFrom,
        });

        expectSent(CopyDraft(acquiredFrom: base.acquiredFrom, note: 'New'));
      });
    });

    test('is dropped while one is under way', () async {
      final sending = Completer<CollectionCopy>();
      answering(() => sending.future);
      final bloc = await opened();
      await submit(bloc, untouched.copyWith(note: 'New'));

      await submit(bloc, untouched.copyWith(note: 'Newer'));
      sending.complete(answer);
      await pumpEventQueue();

      expectSent(const CopyDraft(note: 'New'));
    });

    test('keeps showing the copy as it changes, still saving', () async {
      final sending = Completer<CollectionCopy>();
      answering(() => sending.future);
      final bloc = await opened();
      await submit(bloc, untouched.copyWith(note: 'New'));

      await list([base.copyWith(condition: GameCondition.poor)]);

      expect(bloc.state.copy!.condition, GameCondition.poor);
      expect(bloc.state.action, CopyAction.saving);
      sending.complete(answer);
    });

    group('where the session may have moved on', () {
      test('goes out once it is confirmed', () async {
        final bloc = await opened(confirmSession: () async => true);
        await submit(bloc, untouched.copyWith(note: 'New'));

        expect(bloc.state.action, CopyAction.saved);
      });

      for (final (name, confirm) in [
        ("is another user's", () async => false),
        ('could not be asked', () async => throw StateError('boom')),
      ]) {
        test('sends nothing when it $name', () async {
          final bloc = await opened(confirmSession: confirm);
          await submit(bloc, untouched.copyWith(note: 'New'));

          nothingSent();
          expect(bloc.state.action, CopyAction.saveFailed);
          expect(bloc.state.failure, CopyEditFailure.failed);
        });
      }
    });

    test('its outcome is cleared once it is said, and not while one is under '
        'way', () async {
      final sending = Completer<CollectionCopy>();
      answering(() => sending.future);
      final bloc = await opened();
      await submit(bloc, untouched.copyWith(note: 'New'));
      bloc.add(const CopyActionCleared());
      await pumpEventQueue();
      expect(bloc.state.action, CopyAction.saving);

      sending.completeError(
        const GameCollectionRemoteTransientException('offline'),
      );
      await pumpEventQueue();
      expect(bloc.state.action, CopyAction.saveFailed);
      bloc.add(const CopyActionCleared());
      await pumpEventQueue();

      expect(bloc.state.action, CopyAction.idle);
      expect(bloc.state.failure, isNull);
    });

    test(
      'nothing it logs or prints says what the owner keeps private',
      () async {
        const secrets = ['flea', '4999', '12000', 'at home', '2019', 'New'];
        final printed = <String>[];
        when(
          () => logger.warn(
            any(),
            error: any(named: 'error'),
            stackTrace: any(named: 'stackTrace'),
            context: any(named: 'context'),
          ),
        ).thenAnswer(
          (call) => printed.add(
            '${call.positionalArguments} ${call.namedArguments[#error]} '
            '${call.namedArguments[#context]}',
          ),
        );
        // As a failed statement prints the values it was bound to.
        when(() => repository.writeOwnedCopy(any(), any())).thenThrow(
          StateError('UPDATE … parameters: A flea market, 4999, at home, 2019'),
        );
        final bloc = await opened();
        final event = CopyEditSubmitted(
          base: base,
          draft: untouched.copyWith(note: 'New'),
        );
        bloc.add(event);
        await pumpEventQueue();
        printed
          ..add('$event')
          ..add('${bloc.state}');

        expect(printed, hasLength(3));
        for (final secret in secrets) {
          expect(printed.join('\n'), isNot(contains(secret)));
        }
      },
    );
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
        remote: remote,
        sender: _MockSender(),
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
