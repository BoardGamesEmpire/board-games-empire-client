import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart';

class _MockGameCollectionRepository extends Mock
    implements GameCollectionRepository {}

class _MockSyncOperationSender extends Mock implements SyncOperationSender {}

class _MockLogger extends Mock implements BgeLogger {}

/// The op the repository queued for the add, which the bloc sends.
const _queuedOp = AddToCollectionOperation(
  localId: 'gc_1',
  platformGameId: 'pg_1',
  medium: 'Physical',
);

void main() {
  late _MockGameCollectionRepository repository;
  late _MockSyncOperationSender sender;

  setUpAll(() {
    registerFallbackValue(GameMedium.physical);
    registerFallbackValue(_queuedOp);
    registerFallbackValue(StackTrace.empty);
  });

  setUp(() {
    repository = _MockGameCollectionRepository();
    sender = _MockSyncOperationSender();
    when(() => sender.deliver(any(), any()))
        .thenAnswer((_) async => const SyncDelivered());
    when(() => repository.watchEntriesForPlatformGames(any()))
        .thenAnswer((_) => Stream.value(const []));
  });

  AddToCollectionBloc build() =>
      AddToCollectionBloc(repository: repository, sender: sender);

  GameCollection entry({
    String platformGameId = 'pg_1',
    GameMedium medium = GameMedium.physical,
    int quantity = 2,
  }) => GameCollection(
    id: 'gc_1',
    userId: 'user-a',
    platformGameId: platformGameId,
    medium: medium,
    quantity: quantity,
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
  );

  /// Each watch of [platformGameId]'s entries, in the order they are made,
  /// listens to the next of [watches].
  void answerWatches(
    List<Stream<List<GameCollection>>> watches, {
    String platformGameId = 'pg_1',
  }) {
    final left = [...watches];
    when(() => repository.watchEntriesForPlatformGames({platformGameId}))
        .thenAnswer((_) => left.removeAt(0));
  }

  /// The entries of `pg_1` as they are stored, for a test to change.
  StreamController<List<GameCollection>> storedEntries() {
    final stored = StreamController<List<GameCollection>>.broadcast();
    addTearDown(stored.close);
    when(() => repository.watchEntriesForPlatformGames({'pg_1'}))
        .thenAnswer((_) => stored.stream);
    return stored;
  }

  /// The user's choice of [medium] on `pg_1`, or on [platformGameId].
  AddToCollectionChoiceChanged choice(
    GameMedium? medium, {
    String platformGameId = 'pg_1',
  }) => AddToCollectionChoiceChanged(
    platformGameId: platformGameId,
    medium: medium,
  );

  /// Answers the add with [answer]'s entry, queued as `sq_1` with
  /// [_queuedOp].
  void answerAdd(Future<GameCollection> Function() answer) =>
      when(
        () => repository.addToCollection(
          platformGameId: any(named: 'platformGameId'),
          medium: any(named: 'medium'),
          quantity: any(named: 'quantity'),
          rating: any(named: 'rating'),
          comment: any(named: 'comment'),
        ),
      ).thenAnswer(
        (_) async => (
          entry: await answer(),
          queued: [(syncQueueId: 'sq_1', operation: _queuedOp)],
        ),
      );

  void answerSend(Future<SyncDelivery> Function() answer) =>
      when(() => sender.deliver(any(), any())).thenAnswer((_) => answer());

  test('starts editing, with no medium and nothing found', () {
    final bloc = build();
    addTearDown(bloc.close);

    expect(bloc.state, const AddToCollectionState());
    expect(bloc.state.status, AddToCollectionStatus.editing);
  });

  blocTest<AddToCollectionBloc, AddToCollectionState>(
    'choosing a medium finds the entry already in the collection',
    setUp: () => answerWatches([
      Stream.value([
        entry(medium: GameMedium.digital, quantity: 9),
        entry(),
      ]),
    ]),
    build: build,
    act: (bloc) => bloc.add(choice(GameMedium.physical)),
    expect: () => [
      const AddToCollectionState(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
      ),
      AddToCollectionState(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
        existing: entry(),
      ),
    ],
  );

  blocTest<AddToCollectionBloc, AddToCollectionState>(
    'choosing another medium drops the entry found for the first',
    setUp: () => answerWatches([
      Stream.value([entry()]),
      Stream.value([entry()]),
    ]),
    build: build,
    act: (bloc) async {
      bloc.add(choice(GameMedium.physical));
      await pumpEventQueue();
      bloc.add(choice(GameMedium.digital));
    },
    skip: 2,
    expect: () => [
      const AddToCollectionState(
        platformGameId: 'pg_1',
        medium: GameMedium.digital,
      ),
    ],
  );

  test('a later choice wins over an earlier one that answers late', () async {
    final physical = StreamController<List<GameCollection>>(sync: true);
    addTearDown(physical.close);
    answerWatches([physical.stream, const Stream.empty()]);
    final bloc = build();
    addTearDown(bloc.close);

    bloc.add(choice(GameMedium.physical));
    await pumpEventQueue();
    // Both reach the bloc in this turn: the answer is queued when the next
    // choice is made, and is handled after it (#773).
    bloc.add(choice(GameMedium.digital));
    physical.add([entry()]);
    await pumpEventQueue();

    expect(bloc.state.medium, GameMedium.digital);
    expect(bloc.state.existing, isNull);
    expect(physical.hasListener, isFalse);
  });

  blocTest<AddToCollectionBloc, AddToCollectionState>(
    'a choice watches the entries of that platform',
    setUp: () => answerWatches([
      Stream.value([
        entry(platformGameId: 'pg_2', medium: GameMedium.digital),
      ]),
    ], platformGameId: 'pg_2'),
    build: build,
    act: (bloc) => bloc.add(choice(GameMedium.digital, platformGameId: 'pg_2')),
    expect: () => [
      const AddToCollectionState(
        platformGameId: 'pg_2',
        medium: GameMedium.digital,
      ),
      AddToCollectionState(
        platformGameId: 'pg_2',
        medium: GameMedium.digital,
        existing: entry(platformGameId: 'pg_2', medium: GameMedium.digital),
      ),
    ],
    verify: (_) => verify(
      () => repository.watchEntriesForPlatformGames({'pg_2'}),
    ).called(1),
  );

  test('A → B → A: what the first A watch says last is dropped', () async {
    final a1 = StreamController<List<GameCollection>>(sync: true);
    final b = StreamController<List<GameCollection>>(sync: true);
    final a2 = StreamController<List<GameCollection>>(sync: true);
    for (final watch in [a1, b, a2]) {
      addTearDown(watch.close);
    }
    answerWatches([a1.stream, b.stream, a2.stream]);

    final bloc = build();
    addTearDown(bloc.close);
    final states = <AddToCollectionState>[];
    final sub = bloc.stream.listen(states.add);
    addTearDown(sub.cancel);

    bloc.add(choice(GameMedium.physical));
    await pumpEventQueue();
    bloc
      ..add(choice(GameMedium.digital))
      ..add(choice(GameMedium.physical));
    a1.add([entry(quantity: 1)]);
    await pumpEventQueue();
    a2.add([entry()]);
    await pumpEventQueue();

    expect(bloc.state.existing?.quantity, 2);
    expect(
      states.map((s) => s.existing?.quantity).nonNulls,
      everyElement(2),
    );
    expect(a1.hasListener, isFalse);
    expect(b.hasListener, isFalse);
  });

  test('a choice with no medium retires the watch before it', () async {
    final first = StreamController<List<GameCollection>>(sync: true);
    addTearDown(first.close);
    answerWatches([first.stream]);

    final bloc = build();
    addTearDown(bloc.close);

    bloc.add(choice(GameMedium.physical));
    await pumpEventQueue();
    bloc.add(choice(null));
    first.add([entry()]);
    await pumpEventQueue();

    expect(bloc.state.medium, isNull);
    expect(bloc.state.existing, isNull);
    expect(first.hasListener, isFalse);
  });

  test('closing the bloc lets its watch go', () async {
    final stored = storedEntries();
    final bloc = build()..add(choice(GameMedium.physical));
    await pumpEventQueue();
    expect(stored.hasListener, isTrue);

    await bloc.close();

    expect(stored.hasListener, isFalse);
  });

  test('a choice that reaches the bloc as it closes opens no watch', () async {
    final stored = storedEntries();
    final bloc = build()..add(choice(GameMedium.physical));

    // The choice is queued, and handled once the close has begun.
    await bloc.close();
    await pumpEventQueue();

    expect(bloc.state.medium, GameMedium.physical);
    expect(stored.hasListener, isFalse);
    verifyNever(() => repository.watchEntriesForPlatformGames(any()));
  });

  // A hydrate brings another device's change while the sheet is open (#1134).
  test('the entry shown follows the stored one', () async {
    final stored = storedEntries();
    final bloc = build();
    addTearDown(bloc.close);
    bloc.add(choice(GameMedium.physical));
    await pumpEventQueue();
    expect(bloc.state.owned, 0);

    stored.add([entry(quantity: 40)]);
    await pumpEventQueue();
    expect(bloc.state.owned, 40);

    stored.add([entry(quantity: GameCollectionRepository.maxCopies)]);
    await pumpEventQueue();
    expect(bloc.state.owned, GameCollectionRepository.maxCopies);

    // Removed: adding it again starts over.
    stored.add(const []);
    await pumpEventQueue();
    expect(bloc.state.existing, isNull);
    expect(bloc.state.owned, 0);
  });

  test("the add's own write never shows in the entry", () async {
    final stored = storedEntries();
    final send = Completer<SyncDelivery>();
    answerAdd(() async {
      stored.add([entry(quantity: 3)]);
      return entry(quantity: 3);
    });
    answerSend(() => send.future);
    final bloc = build();
    addTearDown(bloc.close);
    bloc.add(choice(GameMedium.physical));
    await pumpEventQueue();
    stored.add([entry()]);
    await pumpEventQueue();

    bloc.add(
      const AddToCollectionSubmitted(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
        quantity: 1,
      ),
    );
    await pumpEventQueue();
    expect(bloc.state.status, AddToCollectionStatus.submitting);
    expect(bloc.state.owned, 2);

    send.complete(const SyncDelivered());
    await pumpEventQueue();
    stored.add([entry(quantity: 4)]);
    await pumpEventQueue();
    expect(bloc.state.status, AddToCollectionStatus.added);
    expect(bloc.state.owned, 2);
  });

  test('what changed while an add failed shows once it has', () async {
    final stored = storedEntries();
    final add = Completer<GameCollection>();
    answerAdd(() => add.future);
    final bloc = build();
    addTearDown(bloc.close);
    bloc
      ..add(choice(GameMedium.physical))
      ..add(
        const AddToCollectionSubmitted(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
          quantity: 1,
        ),
      );
    await pumpEventQueue();
    stored.add([entry(quantity: 5)]);
    await pumpEventQueue();
    expect(bloc.state.owned, 0);

    add.completeError(StateError('disposed'));
    await pumpEventQueue();

    expect(bloc.state.status, AddToCollectionStatus.failed);
    expect(bloc.state.owned, 5);
  });

  blocTest<AddToCollectionBloc, AddToCollectionState>(
    'a choice with no medium clears the existing entry',
    setUp: () => answerWatches([
      Stream.value([entry()]),
    ]),
    build: build,
    act: (bloc) async {
      bloc.add(choice(GameMedium.physical));
      await pumpEventQueue();
      bloc.add(choice(null, platformGameId: 'pg_2'));
    },
    skip: 2,
    expect: () => [const AddToCollectionState(platformGameId: 'pg_2')],
    // With no medium there is nothing to watch.
    verify: (_) => verify(
      () => repository.watchEntriesForPlatformGames(any()),
    ).called(1),
  );

  blocTest<AddToCollectionBloc, AddToCollectionState>(
    'a failed watch shows no entry, and throws nothing out of the bloc',
    setUp: () => answerWatches([Stream.error(StateError('unreadable'))]),
    build: build,
    act: (bloc) => bloc.add(choice(GameMedium.physical)),
    expect: () => [
      const AddToCollectionState(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
      ),
    ],
    errors: () => isEmpty,
  );

  blocTest<AddToCollectionBloc, AddToCollectionState>(
    'submitting adds and reports the entry',
    setUp: () => answerAdd(() async => entry(quantity: 3)),
    build: build,
    act: (bloc) => bloc.add(
      const AddToCollectionSubmitted(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
        quantity: 3,
        rating: 7,
        comment: 'Great',
      ),
    ),
    expect: () => [
      const AddToCollectionState(status: AddToCollectionStatus.submitting),
      const AddToCollectionState(
        status: AddToCollectionStatus.added,
        sync: CollectionSync.synced,
      ),
    ],
    verify: (_) {
      verify(
        () => repository.addToCollection(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
          quantity: 3,
          rating: 7,
          comment: 'Great',
        ),
      ).called(1);
      // The op as queued, at once (#45).
      verify(() => sender.deliver('sq_1', _queuedOp)).called(1);
    },
  );

  for (final (outcome, answer, sync)
      in <(String, SyncDelivery, CollectionSync)>[
        (
          'a send that fails leaves it queued',
          const SyncFailed(SyncFailure.unreachable, 'offline'),
          CollectionSync.queued,
        ),
        (
          'a send left for the drain leaves it queued',
          const SyncNotClaimed(),
          CollectionSync.queued,
        ),
        (
          'a send the server refuses is refused',
          const SyncParked('400'),
          CollectionSync.refused,
        ),
      ]) {
    blocTest<AddToCollectionBloc, AddToCollectionState>(
      '$outcome, and the game is still added',
      setUp: () {
        answerAdd(() async => entry(quantity: 3));
        answerSend(() async => answer);
      },
      build: build,
      act: (bloc) => bloc.add(
        const AddToCollectionSubmitted(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
          quantity: 3,
        ),
      ),
      expect: () => [
        const AddToCollectionState(status: AddToCollectionStatus.submitting),
        AddToCollectionState(status: AddToCollectionStatus.added, sync: sync),
      ],
    );
  }

  blocTest<AddToCollectionBloc, AddToCollectionState>(
    'a claim that throws leaves it queued, and nothing is thrown',
    // A disposed session scope's queue throws this.
    setUp: () {
      answerAdd(() async => entry(quantity: 3));
      answerSend(() async => throw StateError('disposed'));
    },
    build: build,
    act: (bloc) => bloc.add(
      const AddToCollectionSubmitted(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
        quantity: 3,
      ),
    ),
    expect: () => [
      const AddToCollectionState(status: AddToCollectionStatus.submitting),
      const AddToCollectionState(
        status: AddToCollectionStatus.added,
        sync: CollectionSync.queued,
      ),
    ],
    errors: () => isEmpty,
  );

  blocTest<AddToCollectionBloc, AddToCollectionState>(
    'submitting with no rating or comment sends none',
    setUp: () => answerAdd(() async => entry(quantity: 1)),
    build: build,
    act: (bloc) => bloc.add(
      const AddToCollectionSubmitted(
        platformGameId: 'pg_1',
        medium: GameMedium.digital,
        quantity: 1,
      ),
    ),
    verify: (_) => verify(
      () => repository.addToCollection(
        platformGameId: 'pg_1',
        medium: GameMedium.digital,
      ),
    ).called(1),
  );

  blocTest<AddToCollectionBloc, AddToCollectionState>(
    "submit adds on the event's platform game",
    setUp: () => answerAdd(() async => entry(platformGameId: 'pg_2')),
    build: build,
    act: (bloc) async {
      // The choice the bloc last saw is not what decides it.
      bloc.add(choice(GameMedium.physical));
      await pumpEventQueue();
      bloc.add(
        const AddToCollectionSubmitted(
          platformGameId: 'pg_2',
          medium: GameMedium.digital,
          quantity: 1,
        ),
      );
    },
    verify: (_) {
      verify(
        () => repository.addToCollection(
          platformGameId: 'pg_2',
          medium: GameMedium.digital,
        ),
      ).called(1);
      verifyNever(
        () => repository.addToCollection(
          platformGameId: 'pg_1',
          medium: any(named: 'medium'),
          quantity: any(named: 'quantity'),
          rating: any(named: 'rating'),
          comment: any(named: 'comment'),
        ),
      );
    },
  );

  group('a second submit while one is running', () {
    late Completer<GameCollection> add;

    setUp(() {
      add = Completer<GameCollection>();
      answerAdd(() => add.future);
    });

    blocTest<AddToCollectionBloc, AddToCollectionState>(
      'adds once',
      build: build,
      act: (bloc) async {
        const submit = AddToCollectionSubmitted(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
          quantity: 1,
        );
        bloc.add(submit);
        await pumpEventQueue();
        bloc.add(submit);
        await pumpEventQueue();
        add.complete(entry(quantity: 1));
      },
      expect: () => [
        const AddToCollectionState(status: AddToCollectionStatus.submitting),
        const AddToCollectionState(
          status: AddToCollectionStatus.added,
          sync: CollectionSync.synced,
        ),
      ],
      verify: (_) => verify(
        () => repository.addToCollection(
          platformGameId: any(named: 'platformGameId'),
          medium: any(named: 'medium'),
          quantity: any(named: 'quantity'),
          rating: any(named: 'rating'),
          comment: any(named: 'comment'),
        ),
      ).called(1),
    );
  });

  blocTest<AddToCollectionBloc, AddToCollectionState>(
    'a failed add is a failure, and editing clears it',
    // A disposed session scope's repository throws this.
    setUp: () => answerAdd(() async => throw StateError('disposed')),
    build: build,
    act: (bloc) async {
      bloc.add(
        const AddToCollectionSubmitted(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
          quantity: 1,
        ),
      );
      await pumpEventQueue();
      bloc.add(const AddToCollectionFailureCleared());
    },
    expect: () => [
      const AddToCollectionState(status: AddToCollectionStatus.submitting),
      const AddToCollectionState(status: AddToCollectionStatus.failed),
      const AddToCollectionState(),
    ],
    errors: () => isEmpty,
    verify: (_) => verifyNever(() => sender.deliver(any(), any())),
  );

  // The watch may not have answered yet, or may have failed: the refusal
  // itself says what is owned.
  blocTest<AddToCollectionBloc, AddToCollectionState>(
    'an add refused at the limit ends quantityTooMany, with the copies the '
    'refusal counted',
    setUp: () => answerAdd(
      () async => throw const CollectionCopyLimitExceeded(
        requested: 2,
        held: GameCollectionRepository.maxCopies - 1,
      ),
    ),
    build: build,
    act: (bloc) => bloc.add(
      const AddToCollectionSubmitted(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
        quantity: 2,
      ),
    ),
    expect: () => [
      const AddToCollectionState(status: AddToCollectionStatus.submitting),
      const AddToCollectionState(
        status: AddToCollectionStatus.quantityTooMany,
        held: GameCollectionRepository.maxCopies - 1,
      ),
    ],
    errors: () => isEmpty,
    verify: (bloc) {
      expect(bloc.state.owned, GameCollectionRepository.maxCopies - 1);
      verifyNever(() => sender.deliver(any(), any()));
    },
  );

  test('after a refusal the stored entry takes over what is owned', () async {
    final stored = storedEntries();
    answerAdd(
      () async => throw const CollectionCopyLimitExceeded(
        requested: 2,
        held: GameCollectionRepository.maxCopies,
      ),
    );
    final bloc = build();
    addTearDown(bloc.close);
    bloc.add(choice(GameMedium.physical));
    await pumpEventQueue();
    // Older than the entry the refusal counts.
    stored.add([entry(quantity: 5)]);
    await pumpEventQueue();

    bloc.add(
      const AddToCollectionSubmitted(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
        quantity: 2,
      ),
    );
    await pumpEventQueue();
    expect(bloc.state.status, AddToCollectionStatus.quantityTooMany);
    expect(bloc.state.owned, GameCollectionRepository.maxCopies);

    // Removed since, say by a sync.
    stored.add(const []);
    await pumpEventQueue();
    expect(bloc.state.owned, 0);
    expect(bloc.state.existing, isNull);
    expect(bloc.state.status, AddToCollectionStatus.quantityTooMany);
  });

  test('a later add that fails keeps what a refusal counted', () async {
    var adds = 0;
    answerAdd(
      () async => ++adds == 1
          ? throw const CollectionCopyLimitExceeded(requested: 2, held: 99)
          : throw StateError('disposed'),
    );
    final bloc = build();
    addTearDown(bloc.close);

    for (final quantity in [2, 1]) {
      bloc.add(
        AddToCollectionSubmitted(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
          quantity: quantity,
        ),
      );
      await pumpEventQueue();
    }

    expect(bloc.state.status, AddToCollectionStatus.failed);
    expect(bloc.state.owned, 99);
  });

  test('another choice drops what a refusal counted', () async {
    answerAdd(
      () async => throw const CollectionCopyLimitExceeded(
        requested: 2,
        held: GameCollectionRepository.maxCopies,
      ),
    );
    final bloc = build();
    addTearDown(bloc.close);
    bloc.add(
      const AddToCollectionSubmitted(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
        quantity: 2,
      ),
    );
    await pumpEventQueue();
    expect(bloc.state.owned, GameCollectionRepository.maxCopies);

    bloc.add(choice(GameMedium.digital));
    await pumpEventQueue();

    expect(bloc.state.owned, 0);
  });

  blocTest<AddToCollectionBloc, AddToCollectionState>(
    'a form change clears quantityTooMany',
    setUp: () => answerAdd(
      () async => throw const CollectionCopyLimitExceeded(requested: 2),
    ),
    build: build,
    act: (bloc) async {
      bloc.add(
        const AddToCollectionSubmitted(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
          quantity: 2,
        ),
      );
      await pumpEventQueue();
      bloc.add(const AddToCollectionFailureCleared());
    },
    skip: 2,
    expect: () => [const AddToCollectionState()],
  );

  blocTest<AddToCollectionBloc, AddToCollectionState>(
    'editing with no failure shown changes nothing',
    build: build,
    act: (bloc) => bloc.add(const AddToCollectionFailureCleared()),
    expect: () => <AddToCollectionState>[],
  );

  blocTest<AddToCollectionBloc, AddToCollectionState>(
    'a submit keeps the medium and the entry found',
    setUp: () {
      answerWatches([
        Stream.value([entry()]),
      ]);
      answerAdd(() async => entry(quantity: 3));
    },
    build: build,
    act: (bloc) async {
      bloc.add(choice(GameMedium.physical));
      await pumpEventQueue();
      bloc.add(
        const AddToCollectionSubmitted(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
          quantity: 1,
        ),
      );
    },
    skip: 2,
    expect: () => [
      AddToCollectionState(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
        existing: entry(),
        status: AddToCollectionStatus.submitting,
      ),
      AddToCollectionState(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
        existing: entry(),
        status: AddToCollectionStatus.added,
        sync: CollectionSync.synced,
      ),
    ],
  );

  group('an add that queues several changes (#1134)', () {
    const add = AddToCollectionOperation(
      localId: 'gc_1',
      platformGameId: 'pg_1',
      medium: 'Physical',
      copyId: 'copy_1',
    );
    const rating = UpdateCollectionOperation(collectionId: 'gc_1', rating: 7);
    AddCopyOperation copy(int n) => AddCopyOperation(
      collectionId: 'gc_1',
      clientRequestId: 'copy_$n',
      draft: CopyDraft.empty,
    );

    /// Queues [ops] as `sq_1` on, and answers the send of each in turn.
    void answer(List<SyncOperation> ops, List<SyncDelivery> deliveries) {
      when(
        () => repository.addToCollection(
          platformGameId: any(named: 'platformGameId'),
          medium: any(named: 'medium'),
          quantity: any(named: 'quantity'),
          rating: any(named: 'rating'),
          comment: any(named: 'comment'),
        ),
      ).thenAnswer(
        (_) async => (
          entry: entry(),
          queued: [
            for (final (index, op) in ops.indexed)
              (syncQueueId: 'sq_${index + 1}', operation: op),
          ],
        ),
      );
      final left = [...deliveries];
      when(() => sender.deliver(any(), any()))
          .thenAnswer((_) async => left.removeAt(0));
    }

    Future<AddToCollectionState> submit() async {
      final bloc = build();
      addTearDown(bloc.close);
      bloc.add(
        const AddToCollectionSubmitted(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
          quantity: 3,
        ),
      );
      await pumpEventQueue();
      expect(bloc.state.status, AddToCollectionStatus.added);
      return bloc.state;
    }

    const delivered = SyncDelivered();
    const waiting = SyncNotClaimed();
    const refused = SyncParked('400');
    const failed = SyncFailed(SyncFailure.unreachable, 'offline');

    test('three copies send three ops in order', () async {
      final ops = [add, copy(2), copy(3)];
      answer(ops, [delivered, delivered, delivered]);

      final state = await submit();

      expect(state.sync, CollectionSync.synced);
      expect(state.changes, 3);
      verifyInOrder([
        () => sender.deliver('sq_1', ops[0]),
        () => sender.deliver('sq_2', ops[1]),
        () => sender.deliver('sq_3', ops[2]),
      ]);
    });

    for (final (name, deliveries, sync)
        in <(String, List<SyncDelivery>, CollectionSync)>[
          (
            'the first refused',
            [refused, delivered, delivered],
            CollectionSync.refused,
          ),
          (
            'the middle refused',
            [delivered, refused, delivered],
            CollectionSync.refused,
          ),
          (
            'the last refused',
            [delivered, delivered, refused],
            CollectionSync.refused,
          ),
          // A refused entry add holds the copies behind it.
          (
            'the first refused, the rest held',
            [refused, waiting, waiting],
            CollectionSync.refused,
          ),
          (
            'the first waiting, a later one refused',
            [waiting, refused, delivered],
            CollectionSync.refused,
          ),
          (
            'the first waiting',
            [waiting, delivered, delivered],
            CollectionSync.queued,
          ),
          (
            'the last waiting',
            [delivered, delivered, waiting],
            CollectionSync.queued,
          ),
          (
            'the last failing',
            [delivered, delivered, failed],
            CollectionSync.queued,
          ),
          (
            'the first refused, the next failing',
            [refused, failed, waiting],
            CollectionSync.refused,
          ),
        ]) {
      test('$name says ${sync.name}', () async {
        answer([add, copy(2), copy(3)], deliveries);

        expect((await submit()).sync, sync);
      });
    }

    // A failed op stays ahead of the rest of its entry's, so the sender would
    // hold each of them: the drain sends them in order.
    test('a failed send leaves the ones behind it to the drain', () async {
      answer([add, copy(2), copy(3)], [delivered, failed, delivered]);

      final state = await submit();

      expect(state.sync, CollectionSync.queued);
      expect(state.changes, 3);
      verify(() => sender.deliver('sq_1', any())).called(1);
      verify(() => sender.deliver('sq_2', any())).called(1);
      verifyNever(() => sender.deliver('sq_3', any()));
    });

    // A queue disposed with its session throws on every claim: said once, not
    // for each of up to a hundred copies.
    test('a claim that throws is the last one made, and logged once', () async {
      final logger = _MockLogger();
      answer([add, copy(2), copy(3)], []);
      when(() => sender.deliver(any(), any()))
          .thenThrow(StateError('disposed'));
      final bloc = AddToCollectionBloc(
        repository: repository,
        sender: sender,
        logger: logger,
      );
      addTearDown(bloc.close);

      bloc.add(
        const AddToCollectionSubmitted(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
          quantity: 3,
        ),
      );
      await pumpEventQueue();

      expect(bloc.state.status, AddToCollectionStatus.added);
      expect(bloc.state.sync, CollectionSync.queued);
      expect(bloc.state.changes, 3);
      verify(
        () => logger.error(
          any(),
          error: any(named: 'error'),
          stackTrace: any(named: 'stackTrace'),
        ),
      ).called(1);
      verify(() => sender.deliver(any(), any())).called(1);
    });

    test('a claim that throws after a refusal still says refused', () async {
      answer([add, copy(2), copy(3)], []);
      var sends = 0;
      when(() => sender.deliver(any(), any())).thenAnswer(
        (_) async => ++sends == 1 ? refused : throw StateError('disposed'),
      );

      expect((await submit()).sync, CollectionSync.refused);
      expect(sends, 2);
    });

    for (final (name, deliveries, sync)
        in <(String, List<SyncDelivery>, CollectionSync)>[
          ('both landing', [delivered, delivered], CollectionSync.synced),
          ('a refused rating', [refused, delivered], CollectionSync.refused),
          ('a refused copy', [delivered, refused], CollectionSync.refused),
          ('a waiting copy', [delivered, waiting], CollectionSync.queued),
        ]) {
      test('one copy of an owned game with a rating, $name, says '
          '${sync.name}', () async {
        answer([rating, copy(1)], deliveries);

        final state = await submit();

        expect(state.sync, sync);
        expect(state.changes, 2);
      });
    }
  });
}
