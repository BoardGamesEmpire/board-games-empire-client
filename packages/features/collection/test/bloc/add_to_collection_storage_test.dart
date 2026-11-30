import 'package:di/di.dart' show LocalClockService;
import 'package:drift_storage/drift_storage.dart';
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';

class _MockSyncOperationSender extends Mock implements SyncOperationSender {}

const _userId = 'user-abc';

/// The add over the real repository (#1134): which changes it queues and
/// sends, and how many copies it counts as owned.
void main() {
  late ServerDatabase db;
  late GameCollectionRepositoryImpl collection;
  late List<SyncOperation> sent;
  late AddToCollectionBloc bloc;

  setUpAll(() {
    registerFallbackValue(
      const RemoveFromCollectionOperation(collectionId: 'fallback'),
    );
  });

  setUp(() async {
    db = inMemoryServerDatabase();
    collection = GameCollectionRepositoryImpl(
      db: db,
      syncQueue: SyncQueueRepositoryImpl(
        db,
        const LocalClockService(),
        userId: _userId,
      ),
      currentUserId: _userId,
      clock: const LocalClockService(),
    );
    final sender = _MockSyncOperationSender();
    sent = [];
    // The server can't be reached: each op stays queued, as offline.
    when(() => sender.deliver(any(), any())).thenAnswer((invocation) async {
      sent.add(invocation.positionalArguments[1] as SyncOperation);
      return const SyncNotClaimed();
    });
    await GameRepositoryImpl(db, userId: _userId).cachePlatformGameSummaries(
      const [
        PlatformGameSummary(
          id: 'pg-1',
          platformId: 'plat-1',
          platformName: 'Board game',
          game: GameSummary(id: 'g-1', title: 'Wingspan'),
        ),
      ],
    );
    bloc = AddToCollectionBloc(repository: collection, sender: sender);
  });

  tearDown(() async {
    await bloc.close();
    await db.close();
  });

  /// What a hydrate brings: [quantity] physical copies, owned.
  Future<void> hydrate(int quantity) async => collection.mergeFromServer([
    CollectionEntrySnapshot(
      entry: GameCollection(
        id: 'gc-1',
        userId: _userId,
        platformGameId: 'pg-1',
        medium: GameMedium.physical,
        quantity: quantity,
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
      ),
      copies: [
        for (var n = 1; n <= quantity; n++) CollectionCopy(id: 'copy-$n'),
      ],
    ),
  ], removalsSince: await collection.removalMark());

  Future<void> owns(int copies) => bloc.state.owned == copies
      ? Future.value()
      : bloc.stream.firstWhere((state) => state.owned == copies);

  void choose() => bloc.add(
    const AddToCollectionChoiceChanged(
      platformGameId: 'pg-1',
      medium: GameMedium.physical,
    ),
  );

  Future<AddToCollectionState> submit(int quantity, {int? rating}) async {
    bloc.add(
      AddToCollectionSubmitted(
        platformGameId: 'pg-1',
        medium: GameMedium.physical,
        quantity: quantity,
        rating: rating,
      ),
    );
    return bloc.stream.firstWhere(
      (state) =>
          state.status == AddToCollectionStatus.added ||
          state.status == AddToCollectionStatus.quantityTooMany,
    );
  }

  test('three copies of a new game send an entry add and two copies', () async {
    final state = await submit(3);

    expect(state.sync, CollectionSync.queued);
    expect(state.changes, 3);
    expect(sent, [
      isA<AddToCollectionOperation>(),
      isA<AddCopyOperation>(),
      isA<AddCopyOperation>(),
    ]);
  });

  test('a copy of an owned game with a rating sends both', () async {
    await hydrate(2);

    final state = await submit(1, rating: 7);

    expect(state.changes, 2);
    expect(sent, [
      isA<UpdateCollectionOperation>(),
      isA<AddCopyOperation>(),
    ]);
  });

  test('what is owned follows a hydrate, and a removal', () async {
    choose();
    await hydrate(GameCollectionRepository.maxCopies);
    await owns(GameCollectionRepository.maxCopies);

    await hydrate(5);
    await owns(5);

    await collection.removeFromCollection('gc-1');
    await owns(0);
    expect(bloc.state.existing, isNull);
  });

  // With no choice nothing is watched, as when a submit beats the watch.
  test('an add past the limit says what the entry owns', () async {
    await hydrate(GameCollectionRepository.maxCopies);

    final state = await submit(1);

    expect(state.status, AddToCollectionStatus.quantityTooMany);
    expect(state.owned, GameCollectionRepository.maxCopies);
    expect(sent, isEmpty);
  });
}
