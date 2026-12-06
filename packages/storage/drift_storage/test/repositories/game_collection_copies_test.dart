import 'package:drift/drift.dart' show Value;
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/game_collection_repository_impl.dart';
import 'package:drift_storage/src/repositories/sync_queue_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/services.dart';
import 'package:models/domain.dart';

import '../support/fixed_clock.dart';
import '../support/platform_game_fixture.dart';

const _kUserId = 'user-abc';
const _kEntryId = 'gc-server';
final _kNow = DateTime.utc(2026, 11, 28, 12);

final TypeMatcher<CollectionCopyLimitExceeded> _isCopyLimit =
    isA<CollectionCopyLimitExceeded>();

/// Adding and removing copies on this device, and the watch of an entry's
/// copies (#1134).
///
/// The real repository over the real queue on one database, so a write and
/// the ops it queues are seen landing together, in the order a drain sends
/// them.
void main() {
  late ServerDatabase db;
  late FixedClockService clock;
  late _ScriptedQueue queue;
  late GameCollectionRepositoryImpl repo;

  GameCollectionRepositoryImpl repositoryFor(
    String userId, {
    ClockService? withClock,
  }) => GameCollectionRepositoryImpl(
    db: db,
    syncQueue: queue,
    currentUserId: userId,
    clock: withClock ?? clock,
  );

  setUp(() async {
    db = inMemoryServerDatabase();
    // One fixed instant, so queue entries order by insertion.
    clock = FixedClockService(_kNow);
    queue = _ScriptedQueue(db, clock, userId: _kUserId);
    repo = repositoryFor(_kUserId);
    await seedPlatformGame(db);
  });

  tearDown(() async => db.close());

  Future<({GameCollection entry, List<QueuedCollectionOp> queued})> add({
    int quantity = 1,
    int? rating,
    String? comment,
  }) => repo.addToCollection(
    platformGameId: kFixturePlatformGameId,
    medium: GameMedium.physical,
    quantity: quantity,
    rating: rating,
    comment: comment,
  );

  /// A clean entry as a hydrate leaves one, holding [copyIds] of its
  /// [quantity] copies. Fewer ids than copies is an entry whose copies no
  /// read has brought yet, as after the upgrade that added them.
  Future<void> seedEntry({
    String id = _kEntryId,
    String userId = _kUserId,
    String medium = 'Physical',
    int quantity = 1,
    List<String> copyIds = const [],
    int? rating,
    String? comment,
    DateTime? deletedAt,
  }) async {
    final at = DateTime.utc(2026);
    await db
        .into(db.gameCollectionsTable)
        .insert(
          GameCollectionsTableCompanion.insert(
            id: id,
            userId: userId,
            platformGameId: kFixturePlatformGameId,
            medium: medium,
            quantity: Value(quantity),
            rating: Value(rating),
            comment: Value(comment),
            deletedAt: Value(deletedAt),
            createdAt: at,
            updatedAt: at,
          ),
        );
    for (final copyId in copyIds) {
      await db
          .into(db.collectionCopiesTable)
          .insert(
            CollectionCopiesTableCompanion.insert(
              id: copyId,
              entryId: id,
              createdAt: Value(at),
            ),
          );
    }
  }

  Future<GameCollectionsTableData> row([String id = _kEntryId]) => (db.select(
    db.gameCollectionsTable,
  )..where((t) => t.id.equals(id))).getSingle();

  /// Every copy stored for [entryId], one being removed included.
  Future<List<CollectionCopiesTableData>> copyRows([
    String entryId = _kEntryId,
  ]) => (db.select(
    db.collectionCopiesTable,
  )..where((t) => t.entryId.equals(entryId))).get();

  Future<Set<String>> ownedIds([String entryId = _kEntryId]) async => {
    for (final copy in await copyRows(entryId))
      if (copy.removedAt == null) copy.id,
  };

  Future<List<SyncOperation>> ops() async => [
    for (final entry in await queue.getAllEntries()) entry.operation,
  ];

  /// What a refused write must leave as it was.
  Future<
    (
      List<GameCollectionsTableData>,
      List<CollectionCopiesTableData>,
      List<SyncQueueEntry>,
    )
  >
  everything() async => (
    await db.select(db.gameCollectionsTable).get(),
    await db.select(db.collectionCopiesTable).get(),
    await queue.getAllEntries(),
  );

  Future<void> expectUnchangedBy(
    Future<Object?> Function() write,
    Matcher error,
  ) async {
    final (entries, copies, queued) = await everything();

    await expectLater(write(), throwsA(error));

    final (entriesAfter, copiesAfter, queuedAfter) = await everything();
    expect(entriesAfter, entries);
    expect(copiesAfter, copies);
    expect(queuedAfter.map((e) => e.id), queued.map((e) => e.id));
  }

  Future<void> expectUnchanged(Future<void> Function() write) async {
    final (entries, copies, queued) = await everything();

    await write();

    final (entriesAfter, copiesAfter, queuedAfter) = await everything();
    expect(entriesAfter, entries);
    expect(copiesAfter, copies);
    expect(queuedAfter.map((e) => e.id), queued.map((e) => e.id));
  }

  group('adding a game', () {
    test('adding three copies of a new game queues an entry add and two copy '
        'adds with distinct keys', () async {
      final added = await add(quantity: 3, rating: 7, comment: 'Mine');

      final [entryAdd, second, third] = await ops();
      entryAdd as AddToCollectionOperation;
      second as AddCopyOperation;
      third as AddCopyOperation;
      expect(entryAdd.localId, added.entry.id);
      expect(entryAdd.rating, 7);
      expect(entryAdd.comment, 'Mine');
      expect(entryAdd.copyId, isNotNull);
      expect(entryAdd.raised, isNull);
      expect(second.collectionId, added.entry.id);
      expect(third.collectionId, added.entry.id);
      expect(second.draft, CopyDraft.empty);
      final keys = {
        entryAdd.copyId,
        second.clientRequestId,
        third.clientRequestId,
      };
      expect(keys, hasLength(3));

      // Each op's copy is already in the collection, under the op's key.
      final copies = await copyRows(added.entry.id);
      expect(copies.map((copy) => copy.id).toSet(), keys);
      expect(copies.every((copy) => copy.isLocalOnly), isTrue);
      expect(copies.map((copy) => copy.createdAt).toSet(), {_kNow});
      expect(added.entry.quantity, 3);
      expect(added.entry.isLocalOnly, isTrue);
    });

    test('names every op it queued, in the order it queued them', () async {
      final added = await add(quantity: 2);

      final entries = await queue.getAllEntries();
      expect(
        added.queued.map((op) => op.syncQueueId),
        entries.map((entry) => entry.id),
      );
      expect(
        added.queued.map((op) => op.operation.serialized),
        entries.map((entry) => entry.payload),
      );
    });

    test('on an owned game it queues three copy adds', () async {
      await seedEntry(copyIds: ['copy-1']);

      final added = await add(quantity: 3);

      final queued = await ops();
      expect(queued, everyElement(isA<AddCopyOperation>()));
      expect(
        queued.cast<AddCopyOperation>().map((op) => op.collectionId),
        [_kEntryId, _kEntryId, _kEntryId],
      );
      final keys = {
        for (final op in queued.cast<AddCopyOperation>()) op.clientRequestId,
      };
      expect(keys, hasLength(3));
      expect(added.queued, hasLength(3));
      expect(added.entry.id, _kEntryId);
      expect(added.entry.quantity, 4);
      expect(added.entry.isDirty, isTrue);
      expect(added.entry.isLocalOnly, isFalse);
      expect(await ownedIds(), {'copy-1', ...keys});
    });

    test(
      'a rating on an owned game is an update queued ahead of them',
      () async {
        await seedEntry(copyIds: ['copy-1'], rating: 3, comment: 'Kept');

        final added = await add(quantity: 2, rating: 9);

        final [update, first, second] = await ops();
        update as UpdateCollectionOperation;
        expect(update.collectionId, _kEntryId);
        expect(update.rating, 9);
        expect(update.comment, isNull);
        expect(update.clear, isEmpty);
        expect(first, isA<AddCopyOperation>());
        expect(second, isA<AddCopyOperation>());
        expect(added.queued.map((op) => op.operation.runtimeType), [
          UpdateCollectionOperation,
          AddCopyOperation,
          AddCopyOperation,
        ]);
        expect(added.entry.rating, 9);
        expect(added.entry.comment, 'Kept');
        expect(added.entry.quantity, 3);
      },
    );

    test('so is a comment', () async {
      await seedEntry(copyIds: ['copy-1'], rating: 3);

      final added = await add(comment: 'Second one');

      final [update, _] = await ops();
      update as UpdateCollectionOperation;
      expect(update.rating, isNull);
      expect(update.comment, 'Second one');
      expect(added.entry.rating, 3);
      expect(added.entry.comment, 'Second one');
    });

    test('a game added and not yet sent takes copy adds too', () async {
      final first = await add();

      await add();

      final [entryAdd, copyAdd] = await ops();
      expect(entryAdd, isA<AddToCollectionOperation>());
      expect((copyAdd as AddCopyOperation).collectionId, first.entry.id);
      expect((await row(first.entry.id)).quantity, 2);
    });

    test('a re-add replaces the copies of the removed entry', () async {
      await seedEntry(
        quantity: 2,
        copyIds: ['copy-1', 'copy-2'],
      );
      await repo.removeFromCollection(_kEntryId);

      final added = await add(quantity: 2);

      final [removal, entryAdd, copyAdd] = await ops();
      expect(removal, isA<RemoveFromCollectionOperation>());
      final keys = {
        (entryAdd as AddToCollectionOperation).copyId,
        (copyAdd as AddCopyOperation).clientRequestId,
      };
      expect(added.entry.id, _kEntryId);
      expect(added.entry.deletedAt, isNull);
      expect(added.entry.quantity, 2);
      final copies = await copyRows();
      expect(copies.map((copy) => copy.id).toSet(), keys);
      expect(copies.every((copy) => copy.removedAt == null), isTrue);
    });

    test('a re-add over a queued last-copy removal revives the entry with '
        'one copy', () async {
      await seedEntry(copyIds: ['copy-1']);
      await repo.removeCopy(
        collectionId: _kEntryId,
        copyId: 'copy-1',
        removedOn: PartialDate.day(2026, 11, 28),
      );
      expect(await repo.getCollection(), isEmpty);

      final added = await add();

      final [removal, entryAdd] = await ops();
      expect(removal, isA<RemoveCopyOperation>());
      final copyId = (entryAdd as AddToCollectionOperation).copyId;
      expect(added.entry.id, _kEntryId);
      expect(added.entry.quantity, 1);
      expect(added.entry.isLocalOnly, isTrue);
      expect((await repo.getCollection()).single.id, _kEntryId);
      final copies = await repo.watchCopies(_kEntryId).first;
      expect(copies.map((copy) => copy.id), [copyId]);
    });

    test('one that fails part-way writes nothing', () async {
      queue.failAfter = 2;

      await expectUnchangedBy(() => add(quantity: 3), isA<_EnqueueFault>());
    });

    test('a zero or negative number of copies throws before the '
        'transaction', () async {
      await expectUnchangedBy(() => add(quantity: 0), isArgumentError);
      await expectUnchangedBy(() => add(quantity: -1), isArgumentError);
    });
  });

  group('the most copies one entry holds', () {
    test('of a new game: the hundredth copy is accepted and the next is '
        'refused with nothing written', () async {
      await expectUnchangedBy(
        () => add(quantity: GameCollectionRepository.maxCopies + 1),
        _isCopyLimit
            .having((e) => e.requested, 'requested', 101)
            .having((e) => e.held, 'held', 0),
      );

      final added = await add(quantity: GameCollectionRepository.maxCopies);

      expect(added.entry.quantity, 100);
      expect(added.queued, hasLength(100));
      expect(await ownedIds(added.entry.id), hasLength(100));
    });

    test('of an owned game: the hundredth copy is accepted and the next is '
        'refused with nothing written', () async {
      await seedEntry(quantity: 98, copyIds: ['copy-1']);

      // The quantity counts, not the copies that happen to be cached.
      await expectUnchangedBy(
        () => add(quantity: 3, rating: 9),
        _isCopyLimit
            .having((e) => e.requested, 'requested', 3)
            .having((e) => e.held, 'held', 98),
      );

      final added = await add(quantity: 2);

      expect(added.entry.quantity, 100);
      await expectUnchangedBy(
        add,
        _isCopyLimit.having((e) => e.held, 'held', 100),
      );
    });

    test('by addCopy: the hundredth copy is accepted and the next is refused '
        'with nothing written', () async {
      await seedEntry(quantity: 99);

      await repo.addCopy(collectionId: _kEntryId);

      expect((await row()).quantity, 100);
      await expectUnchangedBy(
        () => repo.addCopy(collectionId: _kEntryId),
        _isCopyLimit
            .having((e) => e.requested, 'requested', 1)
            .having((e) => e.held, 'held', 100),
      );
    });

    test('a re-add is held to what it asks for, however many the removed '
        'entry held', () async {
      await seedEntry(quantity: 100, deletedAt: _kNow);

      final added = await add(quantity: 100);

      expect(added.entry.quantity, 100);
    });
  });

  group('adding a copy', () {
    final draft = CopyDraft(
      condition: GameCondition.likeNew,
      acquiredOn: PartialDate.month(2019, 3),
      acquiredFrom: 'A friend',
      pricePaid: const Money(amount: 4999, currency: 'USD'),
      currentValue: const Money(amount: 12000, currency: 'JPY'),
      note: 'First edition',
    );

    test('puts what was said about it on the copy and on the op', () async {
      await seedEntry(copyIds: ['copy-1']);

      final queued = await repo.addCopy(
        collectionId: _kEntryId,
        draft: draft,
      );

      final op = queued.operation as AddCopyOperation;
      expect(op.collectionId, _kEntryId);
      expect(op.draft, draft);
      final [entry] = await queue.getAllEntries();
      expect(queued.syncQueueId, entry.id);
      expect(entry.payload, op.serialized);

      final copies = await repo.watchCopies(_kEntryId).first;
      expect(
        copies.singleWhere((copy) => copy.id == op.clientRequestId),
        CollectionCopy(
          id: op.clientRequestId,
          condition: GameCondition.likeNew,
          acquiredOn: PartialDate.month(2019, 3),
          acquiredFrom: 'A friend',
          pricePaid: const Money(amount: 4999, currency: 'USD'),
          currentValue: const Money(amount: 12000, currency: 'JPY'),
          note: 'First edition',
          createdAt: _kNow,
          isLocalOnly: true,
        ),
      );
      final entryRow = await row();
      expect(entryRow.quantity, 2);
      expect(entryRow.isDirty, isTrue);
      expect(entryRow.isLocalOnly, isFalse);
      expect(entryRow.updatedAt, _kNow);
    });

    test('says nothing about it when nothing was said', () async {
      await seedEntry();

      final queued = await repo.addCopy(collectionId: _kEntryId);

      expect((queued.operation as AddCopyOperation).draft, CopyDraft.empty);
    });

    test('to an entry that moved goes to where it went', () async {
      await seedEntry();
      await _recordMove(db, from: 'gc-local', to: _kEntryId);

      final queued = await repo.addCopy(collectionId: 'gc-local');

      final op = queued.operation as AddCopyOperation;
      expect(op.collectionId, _kEntryId);
      expect(await ownedIds(), {op.clientRequestId});
      expect((await row()).quantity, 2);
    });

    test("to an unknown, removed or another user's entry throws and writes "
        'nothing', () async {
      await seedEntry(deletedAt: _kNow);
      await seedEntry(id: 'gc-theirs', userId: 'user-other', medium: 'Digital');

      for (final id in ['gc-unknown', _kEntryId, 'gc-theirs']) {
        await expectUnchangedBy(
          () => repo.addCopy(collectionId: id),
          isA<CollectionEntryNotFound>().having((e) => e.entryId, 'id', id),
        );
      }
    });

    test('writes nothing when its op cannot be queued', () async {
      await seedEntry();
      queue.failAfter = 0;

      await expectUnchangedBy(
        () => repo.addCopy(collectionId: _kEntryId),
        isA<_EnqueueFault>(),
      );
    });
  });

  group('removing a copy', () {
    final removedOn = PartialDate.month(2026, 10);

    Future<QueuedCollectionOp?> remove(
      String copyId, {
      String collectionId = _kEntryId,
      GameRemovalReason? reason,
    }) => repo.removeCopy(
      collectionId: collectionId,
      copyId: copyId,
      reason: reason,
      removedOn: removedOn,
    );

    test('removing one copy of two keeps the entry', () async {
      await seedEntry(quantity: 2, copyIds: ['copy-1', 'copy-2']);

      final queued = await remove('copy-1', reason: GameRemovalReason.sold);

      final op = queued!.operation as RemoveCopyOperation;
      expect(op.collectionId, _kEntryId);
      expect(op.copyId, 'copy-1');
      expect(op.reason, GameRemovalReason.sold);
      expect(op.removedOn, removedOn);
      final [entry] = await queue.getAllEntries();
      expect(queued.syncQueueId, entry.id);
      expect(entry.payload, op.serialized);

      final entryRow = await row();
      expect(entryRow.quantity, 1);
      expect(entryRow.deletedAt, isNull);
      expect(entryRow.isDirty, isTrue);
      expect(entryRow.updatedAt, _kNow);
      // Marked, not deleted: the removal can still be undone.
      expect(
        {for (final copy in await copyRows()) copy.id: copy.removedAt},
        {'copy-1': _kNow, 'copy-2': null},
      );
    });

    test('removing the last tombstones it', () async {
      await seedEntry(quantity: 2, copyIds: ['copy-1', 'copy-2']);

      await remove('copy-1');
      final last = await remove('copy-2');

      expect(last!.operation, isA<RemoveCopyOperation>());
      expect(await ops(), hasLength(2));
      final entryRow = await row();
      expect(entryRow.quantity, 0);
      expect(entryRow.deletedAt, _kNow);
      expect(entryRow.isDirty, isTrue);
      expect(await repo.getCollection(), isEmpty);
    });

    test('a second removal of the same copy queues nothing', () async {
      await seedEntry(quantity: 2, copyIds: ['copy-1', 'copy-2']);

      await remove('copy-1');
      expect(await remove('copy-1'), isNull);
      expect((await row()).quantity, 1);

      await remove('copy-2');
      expect(await remove('copy-2'), isNull);

      expect(await ops(), hasLength(2));
      expect((await row()).quantity, 0);
    });

    test('a copy of a removed entry is already removed', () async {
      await seedEntry(copyIds: ['copy-1']);
      await repo.removeFromCollection(_kEntryId);

      expect(await remove('copy-1'), isNull);

      expect(await ops(), hasLength(1));
    });

    test('so is one a removed entry holds with no mark of its own', () async {
      await seedEntry(copyIds: ['copy-1'], deletedAt: _kNow);

      expect(await remove('copy-1'), isNull);

      expect(await ops(), isEmpty);
    });

    test('and so is one of a removed entry that was never cached', () async {
      // An entry cached before copies were, and removed since.
      await seedEntry(quantity: 2, deletedAt: _kNow);

      expect(await remove('copy-never-cached'), isNull);

      expect(await ops(), isEmpty);
    });

    test("an unknown copy, another entry's, and one of another user's entry "
        'throw and write nothing', () async {
      await seedEntry(quantity: 2, copyIds: ['copy-1', 'copy-2']);
      await seedEntry(
        id: 'gc-digital',
        medium: 'Digital',
        copyIds: ['copy-digital'],
      );
      await seedEntry(
        id: 'gc-theirs',
        userId: 'user-other',
        copyIds: ['copy-theirs'],
      );

      await expectUnchangedBy(() => remove('copy-unknown'), isStateError);
      await expectUnchangedBy(() => remove('copy-digital'), isStateError);
      await expectUnchangedBy(
        () => remove('copy-theirs', collectionId: 'gc-theirs'),
        isStateError,
      );
      await expectUnchangedBy(
        () => remove('copy-1', collectionId: 'gc-unknown'),
        isStateError,
      );
    });

    test('a copy added here and not yet sent is removed under its own '
        'key', () async {
      await seedEntry(copyIds: ['copy-1']);
      final added = await repo.addCopy(collectionId: _kEntryId);
      final key = (added.operation as AddCopyOperation).clientRequestId;

      final queued = await remove(key);

      expect((queued!.operation as RemoveCopyOperation).copyId, key);
      expect((await row()).quantity, 1);
      expect(await ownedIds(), {'copy-1'});
    });

    test('of an entry that moved removes it where it went', () async {
      await seedEntry(quantity: 2, copyIds: ['copy-1', 'copy-2']);
      await _recordMove(db, from: 'gc-local', to: _kEntryId);

      final queued = await remove('copy-1', collectionId: 'gc-local');

      expect(
        (queued!.operation as RemoveCopyOperation).collectionId,
        _kEntryId,
      );
      expect(await ownedIds(), {'copy-2'});
    });

    test('writes nothing when its op cannot be queued', () async {
      await seedEntry(copyIds: ['copy-1']);
      queue.failAfter = 0;

      await expectUnchangedBy(() => remove('copy-1'), isA<_EnqueueFault>());
    });
  });

  // The quantity moves by one for each copy added or removed. It is never
  // recounted from the copies stored, which may be fewer.
  group('writeOwnedCopy()', () {
    /// What the server answers an edit with: every value new.
    final answer = CollectionCopy(
      id: 'copy-1',
      release: const CopyRelease(
        id: 'rel-2',
        editionName: 'Deluxe',
        releaseYear: 2018,
      ),
      condition: GameCondition.likeNew,
      acquiredOn: PartialDate.month(2019, 3),
      acquiredFrom: 'A friend',
      pricePaid: const Money(amount: 4999, currency: 'USD'),
      currentValue: const Money(amount: 12000, currency: 'JPY'),
      note: 'First edition',
      createdAt: DateTime.utc(2026),
      clientRequestId: 'key-1',
    );

    Future<CollectionCopiesTableData> copyRow(String id) => (db.select(
      db.collectionCopiesTable,
    )..where((t) => t.id.equals(id))).getSingle();

    test('writes what the server has of the copy, and nothing else', () async {
      await seedEntry(quantity: 2, copyIds: ['copy-1', 'copy-2']);
      final entry = await row();
      final other = await copyRow('copy-2');

      await repo.writeOwnedCopy(_kEntryId, answer);

      final copies = await repo.watchCopies(_kEntryId).first;
      expect(
        copies.singleWhere((copy) => copy.id == 'copy-1'),
        answer.copyWith(clientRequestId: null),
      );
      expect(await copyRow('copy-2'), other);
      // The server has the edit: nothing here is ahead of it. The stamp moves
      // on to the earliest the server can have given the edit, so a read
      // made before it is older (#548).
      expect(
        await row(),
        entry.copyWith(
          updatedAt: entry.updatedAt.add(const Duration(milliseconds: 1)),
        ),
      );
      expect(await ops(), isEmpty);
    });

    test('takes away what the server no longer has', () async {
      await seedEntry(copyIds: ['copy-1']);
      await repo.writeOwnedCopy(_kEntryId, answer);

      await repo.writeOwnedCopy(
        _kEntryId,
        const CollectionCopy(id: 'copy-1'),
      );

      final copies = await repo.watchCopies(_kEntryId).first;
      expect(
        copies.single,
        CollectionCopy(id: 'copy-1', createdAt: DateTime.utc(2026)),
        reason: 'all but when it was recorded, which an edit does not change',
      );
    });

    test('a copy that is not cached stays so', () async {
      await seedEntry(quantity: 2, copyIds: ['copy-2']);

      await expectUnchanged(() => repo.writeOwnedCopy(_kEntryId, answer));
    });

    test("nor is another entry's, another user's, or one of an unknown "
        'entry', () async {
      await seedEntry();
      await seedEntry(id: 'gc-other', medium: 'Digital', copyIds: ['copy-1']);
      await seedEntry(
        id: 'gc-theirs',
        userId: 'user-other',
        copyIds: ['copy-theirs'],
      );

      for (final (entryId, copyId) in [
        (_kEntryId, 'copy-1'),
        ('gc-theirs', 'copy-theirs'),
        ('gc-unknown', 'copy-1'),
      ]) {
        await expectUnchanged(
          () => repo.writeOwnedCopy(entryId, answer.copyWith(id: copyId)),
        );
      }
    });

    test('a copy being removed here is still being removed', () async {
      await seedEntry(quantity: 2, copyIds: ['copy-1', 'copy-2']);
      await repo.removeCopy(
        collectionId: _kEntryId,
        copyId: 'copy-1',
        removedOn: PartialDate.year(2026),
      );

      await repo.writeOwnedCopy(_kEntryId, answer);

      final stored = await copyRow('copy-1');
      expect(stored.removedAt, _kNow);
      expect(stored.note, 'First edition');
      expect(await ownedIds(), {'copy-2'});
    });

    test('a copy the server answers as removed is left for the next read to '
        'take', () async {
      await seedEntry(copyIds: ['copy-1']);

      await repo.writeOwnedCopy(
        _kEntryId,
        answer.copyWith(
          removedAt: _kNow,
          removedOn: PartialDate.year(2026),
          removeReason: GameRemovalReason.sold,
        ),
      );

      final stored = await copyRow('copy-1');
      expect(stored.removedAt, isNull, reason: 'a mark is a queued removal');
      expect(stored.note, 'First edition');
      expect((await row()).quantity, 1);
    });

    test('a copy added here and not yet sent stays so', () async {
      await seedEntry();
      final queued = await repo.addCopy(collectionId: _kEntryId);
      final id = (queued.operation as AddCopyOperation).copyId;

      await repo.writeOwnedCopy(_kEntryId, answer.copyWith(id: id));

      expect((await copyRow(id)).isLocalOnly, isTrue);
    });

    test('a copy of a removed entry is written for when the removal is '
        'discarded', () async {
      await seedEntry(copyIds: ['copy-1'], deletedAt: _kNow);

      await repo.writeOwnedCopy(_kEntryId, answer);

      expect((await copyRow('copy-1')).note, 'First edition');
      expect(await repo.watchCopies(_kEntryId).first, isEmpty);
    });

    test('follows an entry that moved', () async {
      await seedEntry(copyIds: ['copy-1']);
      await _recordMove(db, from: 'gc-local', to: _kEntryId);

      await repo.writeOwnedCopy('gc-local', answer);

      final stored = await copyRow('copy-1');
      expect(stored.note, 'First edition');
      expect(stored.entryId, _kEntryId);
    });

    test('wakes a watch of the copies once', () async {
      await seedEntry(copyIds: ['copy-1']);
      final notes = <String?>[];
      final sub = repo
          .watchCopies(_kEntryId)
          .listen((copies) => notes.add(copies.single.note));
      addTearDown(sub.cancel);
      await pumpEventQueue();

      await repo.writeOwnedCopy(_kEntryId, answer);
      await pumpEventQueue();
      await repo.writeOwnedCopy(_kEntryId, answer);
      await pumpEventQueue();

      expect(notes, [null, 'First edition']);
    });
  });

  group('the quantity', () {
    Future<String> addOne() async {
      final queued = await repo.addCopy(collectionId: _kEntryId);
      return (queued.operation as AddCopyOperation).clientRequestId;
    }

    Future<void> removeOne(String copyId) => repo.removeCopy(
      collectionId: _kEntryId,
      copyId: copyId,
      removedOn: PartialDate.year(2026),
    );

    test('is the copies owned, when every copy is cached', () async {
      await seedEntry(quantity: 2, copyIds: ['copy-1', 'copy-2']);

      final added = await addOne();
      expect((await row()).quantity, 3);
      expect(await ownedIds(), hasLength(3));

      await removeOne('copy-1');
      expect((await row()).quantity, 2);
      expect(await ownedIds(), {'copy-2', added});

      await add(quantity: 2);
      expect((await row()).quantity, 4);
      expect(await ownedIds(), hasLength(4));
    });

    test('keeps the copies no read has brought yet', () async {
      // As the upgrade leaves an entry: a quantity and no copies.
      await seedEntry(quantity: 2);

      final first = await addOne();
      expect((await row()).quantity, 3);

      final second = await addOne();
      expect((await row()).quantity, 4);

      await removeOne(first);
      await removeOne(second);

      // Every copy this device knows of is gone, and the entry stands: the
      // server holds two more.
      expect(await ownedIds(), isEmpty);
      final entryRow = await row();
      expect(entryRow.quantity, 2);
      expect(entryRow.deletedAt, isNull);
      expect((await ops()).whereType<RemoveCopyOperation>(), hasLength(2));
    });

    test('keeps them when the only cached copy goes', () async {
      await seedEntry(quantity: 2, copyIds: ['copy-1']);

      await removeOne('copy-1');

      expect((await row()).quantity, 1);
      expect((await row()).deletedAt, isNull);
    });
  });

  group('removing the entry', () {
    test('marks no copy, leaves an earlier mark as it was, and hides them '
        'all', () async {
      await seedEntry(quantity: 3, copyIds: ['copy-1', 'copy-2', 'copy-3']);
      await repo.removeCopy(
        collectionId: _kEntryId,
        copyId: 'copy-1',
        removedOn: PartialDate.day(2026, 11, 28),
      );
      final later = _kNow.add(const Duration(minutes: 5));
      clock.current = later;

      await repo.removeFromCollection(_kEntryId);

      // A copy is marked only by a removal of its own (#1134).
      expect(
        {for (final copy in await copyRows()) copy.id: copy.removedAt},
        {'copy-1': _kNow, 'copy-2': null, 'copy-3': null},
      );
      final removed = await row();
      expect(removed.deletedAt, later);
      expect(removed.quantity, 2);
      expect(await repo.watchCopies(_kEntryId).first, isEmpty);
    });

    test("leaves another entry's copies alone", () async {
      await seedEntry(copyIds: ['copy-1']);
      await seedEntry(
        id: 'gc-digital',
        medium: 'Digital',
        copyIds: ['copy-digital'],
      );

      await repo.removeFromCollection(_kEntryId);

      expect(await ownedIds('gc-digital'), {'copy-digital'});
    });

    test('records why and when, as given', () async {
      await seedEntry();

      final removed = await repo.removeFromCollection(
        _kEntryId,
        reason: GameRemovalReason.gifted,
        removedOn: PartialDate.year(2025),
      );

      expect(removed!.operation.reason, GameRemovalReason.gifted);
      expect(removed.operation.removedOn, PartialDate.year(2025));
      expect(removed.operation.removedOnAssumed, isFalse);
      final [op] = await ops();
      expect(op.serialized, removed.operation.serialized);
    });
  });

  group('removing an entry the server has yet to confirm', () {
    final removedOn = PartialDate.month(2026, 10);

    List<String> copyIdsOf(List<QueuedCollectionOp> queued) => [
      for (final (:operation, syncQueueId: _) in queued)
        switch (operation) {
          AddToCollectionOperation(:final copyId?) => copyId,
          AddCopyOperation(:final copyId) => copyId,
          RemoveCopyOperation(:final copyId) => copyId,
          _ => throw StateError('$operation is of no copy'),
        },
    ];

    for (final quantity in [1, 3]) {
      test('queues a removal for each of $quantity copies, and none of the '
          'entry', () async {
        final added = await add(quantity: quantity);
        final later = _kNow.add(const Duration(minutes: 5));
        clock.current = later;

        final removed = await repo.removeUnconfirmedEntry(
          added.entry.id,
          reason: GameRemovalReason.traded,
          removedOn: removedOn,
        );

        expect(copyIdsOf(removed!).toSet(), copyIdsOf(added.queued).toSet());
        expect(removed, hasLength(quantity));
        for (final (:operation, syncQueueId: _) in removed) {
          operation as RemoveCopyOperation;
          expect(operation.collectionId, added.entry.id);
          expect(operation.reason, GameRemovalReason.traded);
          expect(operation.removedOn, removedOn);
          expect(operation.removedOnAssumed, isFalse);
        }
        // Queued in that order, behind the adds.
        expect(
          [for (final queued in await queue.getAllEntries()) queued.id],
          [
            for (final queued in [...added.queued, ...removed])
              queued.syncQueueId,
          ],
        );

        final stored = await row(added.entry.id);
        expect(stored.deletedAt, later);
        expect(stored.updatedAt, later);
        expect(stored.quantity, 0);
        expect(stored.isDirty, isTrue);
        expect(stored.isLocalOnly, isTrue);
        expect(
          {
            for (final copy in await copyRows(added.entry.id)) copy.removedAt,
          },
          {later},
        );
        expect(await copyRows(added.entry.id), hasLength(quantity));
        expect(await repo.getCollection(), isEmpty);
      });
    }

    test('dates each on the day it is made, where none is given, and says '
        'nobody chose it', () async {
      final added = await add(quantity: 2);

      final removed = await repo.removeUnconfirmedEntry(added.entry.id);

      for (final (:operation, syncQueueId: _) in removed!) {
        operation as RemoveCopyOperation;
        expect(operation.removedOn, repo.today());
        expect(operation.removedOnAssumed, isTrue);
        expect(operation.reason, isNull);
      }
    });

    test('queues none for a copy whose removal is queued already', () async {
      final added = await add(quantity: 2);
      final [first, second] = copyIdsOf(added.queued);
      await repo.removeCopy(
        collectionId: added.entry.id,
        copyId: first,
        removedOn: removedOn,
      );

      final removed = await repo.removeUnconfirmedEntry(added.entry.id);

      expect(copyIdsOf(removed!), [second]);
      expect(await ownedIds(added.entry.id), isEmpty);
    });

    test('queues them behind its other changes, which stay', () async {
      final added = await add();
      await repo.updateCollectionEntry(id: added.entry.id, rating: 8);

      await repo.removeUnconfirmedEntry(added.entry.id);

      expect(
        [for (final op in await ops()) op.runtimeType],
        [
          AddToCollectionOperation,
          UpdateCollectionOperation,
          RemoveCopyOperation,
        ],
      );
      expect((await row(added.entry.id)).rating, 8);
    });

    test('so is one removed and added again', () async {
      await seedEntry(quantity: 2, copyIds: ['copy-1', 'copy-2']);
      await repo.removeFromCollection(_kEntryId);
      final readded = await add();
      expect(readded.entry.id, _kEntryId);

      final removed = await repo.removeUnconfirmedEntry(_kEntryId);

      expect(copyIdsOf(removed!), copyIdsOf(readded.queued));
      expect(
        [for (final op in await ops()) op.runtimeType],
        [
          RemoveFromCollectionOperation,
          AddToCollectionOperation,
          RemoveCopyOperation,
        ],
      );
    });

    test('is added again as any removed one is', () async {
      final added = await add(quantity: 2, rating: 7);
      await repo.removeUnconfirmedEntry(added.entry.id);

      final again = await add();

      expect(again.entry.id, added.entry.id);
      expect(again.entry.quantity, 1);
      expect(again.entry.rating, 7);
      expect(await ownedIds(again.entry.id), copyIdsOf(again.queued).toSet());
    });

    test('where it moved and is still unconfirmed, names where it '
        'went', () async {
      final added = await add();
      await _recordMove(db, from: 'gc-local', to: added.entry.id);

      final removed = await repo.removeUnconfirmedEntry('gc-local');

      expect(
        (removed!.single.operation as RemoveCopyOperation).collectionId,
        added.entry.id,
      );
    });

    test("leaves another entry's copies alone", () async {
      final added = await add();
      await seedEntry(
        id: 'gc-digital',
        medium: 'Digital',
        copyIds: ['copy-digital'],
      );

      await repo.removeUnconfirmedEntry(added.entry.id);

      expect(await ownedIds('gc-digital'), {'copy-digital'});
      expect((await row('gc-digital')).deletedAt, isNull);
    });

    for (final failAfter in [0, 1, 2]) {
      test('writes nothing when op ${failAfter + 1} of 3 cannot be '
          'queued', () async {
        final added = await add(quantity: 3);
        queue.failAfter = failAfter;

        await expectUnchangedBy(
          () => repo.removeUnconfirmedEntry(added.entry.id),
          isA<_EnqueueFault>(),
        );
      });
    }

    group('is not for, and writes nothing to,', () {
      Future<void> expectLeft(String id) => expectUnchanged(() async {
        expect(await repo.removeUnconfirmedEntry(id), isNull);
      });

      test('one the server has confirmed', () async {
        await seedEntry(quantity: 2, copyIds: ['copy-1', 'copy-2']);

        await expectLeft(_kEntryId);
      });

      test('one it has confirmed, with a copy it has yet to see', () async {
        await seedEntry(copyIds: ['copy-1']);
        await repo.addCopy(collectionId: _kEntryId);

        await expectLeft(_kEntryId);
      });

      test('one whose id moved as it was confirmed', () async {
        await seedEntry(copyIds: ['copy-1']);
        await _recordMove(db, from: 'gc-local', to: _kEntryId);

        await expectLeft('gc-local');
      });

      test('one that counts a copy this device does not hold', () async {
        final added = await add(quantity: 2);
        await (db.update(db.gameCollectionsTable)
              ..where((t) => t.id.equals(added.entry.id)))
            .write(const GameCollectionsTableCompanion(quantity: Value(3)));

        await expectLeft(added.entry.id);
      });

      test('one added before copies were, which holds none', () async {
        final added = await add();
        await db.delete(db.collectionCopiesTable).go();

        await expectLeft(added.entry.id);
      });

      // A live entry never should, but an empty answer would read as removed
      // already, with nothing sent.
      test('one that counts no copy and holds none', () async {
        final added = await add();
        await db.delete(db.collectionCopiesTable).go();
        await (db.update(db.gameCollectionsTable)
              ..where((t) => t.id.equals(added.entry.id)))
            .write(const GameCollectionsTableCompanion(quantity: Value(0)));

        await expectLeft(added.entry.id);
      });

      test('one that is removed', () async {
        final added = await add();
        await repo.removeUnconfirmedEntry(added.entry.id);

        await expectLeft(added.entry.id);
      });

      test("an unknown one, and another user's", () async {
        final added = await add();
        await db
            .update(db.gameCollectionsTable)
            .write(const GameCollectionsTableCompanion(userId: Value('other')));

        await expectLeft(added.entry.id);
        await expectLeft('gc-unknown');
      });
    });
  });

  group('the day a removal is made', () {
    // Late in the evening here, whatever the machine's zone: west of UTC the
    // UTC day is already the 6th.
    final lateOnThe5th = DateTime(2026, 3, 5, 23, 30).toUtc();

    test('a removal records the day it was made', () async {
      clock.current = lateOnThe5th;
      await seedEntry(quantity: 3, copyIds: ['copy-1', 'copy-2', 'copy-3']);

      await repo.removeCopy(
        collectionId: _kEntryId,
        copyId: 'copy-1',
        removedOn: repo.today(),
      );
      await repo.removeCopy(collectionId: _kEntryId, copyId: 'copy-2');
      await repo.removeFromCollection(_kEntryId);

      // Sent days later, each op still names that day.
      clock.current = lateOnThe5th.add(const Duration(days: 4));
      final [copyRemoval, undatedCopyRemoval, entryRemoval] = await ops();
      expect(
        (copyRemoval as RemoveCopyOperation).removedOn.toWire(),
        '2026-03-05',
      );
      expect(copyRemoval.removedOnAssumed, isFalse, reason: 'it was given');
      expect(
        (undatedCopyRemoval as RemoveCopyOperation).removedOn.toWire(),
        '2026-03-05',
      );
      expect(
        undatedCopyRemoval.removedOnAssumed,
        isTrue,
        reason: 'none was given',
      );
      expect(
        (entryRemoval as RemoveFromCollectionOperation).removedOn?.toWire(),
        '2026-03-05',
      );
      expect(entryRemoval.removedOnAssumed, isTrue, reason: 'none was given');
    });

    test('is the local day, when UTC is already on the next', () async {
      // Holds on a machine in UTC too, where the two days are one.
      final at = _ZonedInstant(
        utc: DateTime.utc(2026, 3, 6, 4, 30),
        local: DateTime(2026, 3, 5, 23, 30),
      );

      final today = repositoryFor(_kUserId, withClock: _ClockAt(at)).today();

      expect(today.toWire(), '2026-03-05');
    });

    test('is the local day, when UTC is still on the one before', () async {
      final at = _ZonedInstant(
        utc: DateTime.utc(2026, 12, 31, 20),
        local: DateTime(2027, 1, 1, 9),
      );

      final today = repositoryFor(_kUserId, withClock: _ClockAt(at)).today();

      expect(today.toWire(), '2027-01-01');
    });

    test('is answered after disposal, as it reads only the clock', () async {
      clock.current = lateOnThe5th;
      await repo.onDispose();

      expect(repo.today().toWire(), '2026-03-05');
    });
  });

  group('latestToday(), the last day begun anywhere', () {
    for (final (at, day, why) in [
      (
        DateTime.utc(2026, 11, 30, 9, 59, 59, 999),
        '2026-11-30',
        'UTC+14 has yet to reach the next day',
      ),
      (DateTime.utc(2026, 11, 30, 10), '2026-12-01', 'it has just reached it'),
      (DateTime.utc(2026, 11, 30, 23, 59), '2026-12-01', "a late UTC's next"),
      (DateTime.utc(2026, 12, 31, 12), '2027-01-01', 'into the next year'),
      (DateTime.utc(2028, 2, 28, 12), '2028-02-29', 'into a leap day'),
    ]) {
      test('$at: $day, as $why', () {
        clock.current = at;

        expect(repo.latestToday().toWire(), day);
      });
    }

    test("is the same day wherever the device is, and never before the user's "
        'own', () {
      // UTC+14, the furthest east, and UTC-12, the furthest west: one instant.
      final utc = DateTime.utc(2026, 11, 30, 10, 30);
      for (final hours in [14, 0, -12]) {
        final wall = utc.add(Duration(hours: hours));
        final at = _ZonedInstant(
          utc: utc,
          local: DateTime(
            wall.year,
            wall.month,
            wall.day,
            wall.hour,
            wall.minute,
          ),
        );
        final there = repositoryFor(_kUserId, withClock: _ClockAt(at));

        expect(there.latestToday().toWire(), '2026-12-01', reason: 'at $hours');
        expect(
          there.today().firstDay.isAfter(there.latestToday().firstDay),
          isFalse,
          reason: 'at $hours',
        );
      }
    });

    test('is answered after disposal, as it reads only the clock', () async {
      await repo.onDispose();

      expect(repo.latestToday().toWire(), '2026-11-29');
    });
  });

  group('clearing a rating or comment', () {
    test('clearing a rating writes null and queues the clear', () async {
      await seedEntry(rating: 8, comment: 'Kept');

      final updated = await repo.updateCollectionEntry(
        id: _kEntryId,
        clear: {ClearableEntryField.rating},
      );

      expect(updated.entry.rating, isNull);
      expect(updated.entry.comment, 'Kept');
      expect(updated.operation.clear, {ClearableEntryField.rating});
      final stored = await row();
      expect(stored.rating, isNull);
      expect(stored.isDirty, isTrue);
      final [op] = await ops();
      expect((op as UpdateCollectionOperation).clear, {
        ClearableEntryField.rating,
      });
    });

    test('clearing a comment leaves the rating, and goes with a change of '
        'it', () async {
      await seedEntry(rating: 8, comment: 'Gone');

      final updated = await repo.updateCollectionEntry(
        id: _kEntryId,
        rating: 4,
        clear: {ClearableEntryField.comment},
      );

      expect(updated.entry.rating, 4);
      expect(updated.entry.comment, isNull);
      final [op] = await ops();
      op as UpdateCollectionOperation;
      expect(op.rating, 4);
      expect(op.clear, {ClearableEntryField.comment});
    });

    test('an update with nothing set or cleared throws', () async {
      await seedEntry(rating: 8);

      await expectUnchangedBy(
        () => repo.updateCollectionEntry(id: _kEntryId),
        isArgumentError,
      );
    });

    test('an update that sets and clears one field throws', () async {
      // Which one was meant isn't said, and the transport refuses both.
      await seedEntry(rating: 8, comment: 'Kept');

      await expectUnchangedBy(
        () => repo.updateCollectionEntry(
          id: _kEntryId,
          rating: 4,
          clear: {ClearableEntryField.rating},
        ),
        isArgumentError,
      );
      await expectUnchangedBy(
        () => repo.updateCollectionEntry(
          id: _kEntryId,
          comment: '',
          clear: {ClearableEntryField.comment},
        ),
        isArgumentError,
      );
    });
  });

  group('lastCopyCurrency()', () {
    final at = DateTime.utc(2026, 5, 1, 12);

    Future<void> insertCopy(
      String id, {
      String entryId = _kEntryId,
      DateTime? createdAt,
      Money? price,
      Money? value,
      DateTime? removedAt,
    }) => db
        .into(db.collectionCopiesTable)
        .insert(
          CollectionCopiesTableCompanion.insert(
            id: id,
            entryId: entryId,
            pricePaidAmount: Value(price?.amount),
            pricePaidCurrency: Value(price?.currency),
            currentValueAmount: Value(value?.amount),
            currentValueCurrency: Value(value?.currency),
            removedAt: Value(removedAt),
            createdAt: Value(createdAt),
          ),
        );

    Money money(String currency) => Money(amount: 100, currency: currency);

    test('is null while no copy has money', () async {
      expect(await repo.lastCopyCurrency(), isNull);

      await seedEntry(copyIds: ['copy-1']);

      expect(await repo.lastCopyCurrency(), isNull);
    });

    test('is the newest copy with money, over every entry', () async {
      await seedEntry(quantity: 3);
      await seedEntry(id: 'gc-digital', medium: 'Digital');
      await insertCopy('copy-a', createdAt: at, price: money('EUR'));
      await insertCopy(
        'copy-b',
        entryId: 'gc-digital',
        createdAt: at.add(_second),
        price: money('JPY'),
      );
      await insertCopy('copy-bare', createdAt: at.add(_second * 2));
      await insertCopy(
        'copy-c',
        createdAt: at.subtract(_second),
        price: money('USD'),
      );

      expect(await repo.lastCopyCurrency(), 'JPY');
    });

    test('is the price paid, else the current value', () async {
      await seedEntry(quantity: 2);
      await insertCopy('copy-a', createdAt: at, value: money('GBP'));

      expect(await repo.lastCopyCurrency(), 'GBP');

      await insertCopy(
        'copy-b',
        createdAt: at.add(_second),
        price: money('CAD'),
        value: money('USD'),
      );

      expect(await repo.lastCopyCurrency(), 'CAD');
    });

    test('breaks a tie by the last id, and puts an undated copy before every '
        'other', () async {
      await seedEntry(quantity: 4);
      await insertCopy('copy-z', price: money('USD'));

      expect(await repo.lastCopyCurrency(), 'USD');

      await insertCopy('copy-b', createdAt: at, price: money('JPY'));
      await insertCopy('copy-a', createdAt: at, price: money('EUR'));

      expect(await repo.lastCopyCurrency(), 'JPY');

      // One millisecond, so a tie, though the text of the two dates differs
      // (#441).
      await insertCopy(
        'copy-c',
        createdAt: at.add(const Duration(microseconds: 1)),
        price: money('CHF'),
      );

      expect(await repo.lastCopyCurrency(), 'CHF');
    });

    test('leaves out a copy being removed, one of a removed entry, and '
        "another user's", () async {
      await seedEntry();
      await insertCopy('copy-old', createdAt: at, price: money('EUR'));
      await insertCopy(
        'copy-removed',
        createdAt: at.add(_second),
        price: money('USD'),
        removedAt: _kNow,
      );
      await seedEntry(id: 'gc-gone', medium: 'Digital', deletedAt: _kNow);
      await insertCopy(
        'copy-gone',
        entryId: 'gc-gone',
        createdAt: at.add(_second),
        price: money('JPY'),
      );
      await seedEntry(id: 'gc-theirs', userId: 'user-other');
      await insertCopy(
        'copy-theirs',
        entryId: 'gc-theirs',
        createdAt: at.add(_second),
        price: money('GBP'),
      );

      expect(await repo.lastCopyCurrency(), 'EUR');
    });

    test('leaves out half a price', () async {
      await seedEntry();
      await db
          .into(db.collectionCopiesTable)
          .insert(
            CollectionCopiesTableCompanion.insert(
              id: 'copy-half',
              entryId: _kEntryId,
              pricePaidCurrency: const Value('USD'),
              currentValueAmount: const Value(100),
              createdAt: Value(at),
            ),
          );

      expect(await repo.lastCopyCurrency(), isNull);

      await db
          .update(db.collectionCopiesTable)
          .write(
            const CollectionCopiesTableCompanion(
              currentValueCurrency: Value('NOK'),
            ),
          );

      expect(await repo.lastCopyCurrency(), 'NOK');
    });

    test('is the currency of a copy added here and not sent yet', () async {
      await seedEntry();
      await insertCopy('copy-old', createdAt: at, price: money('EUR'));

      await repo.addCopy(
        collectionId: _kEntryId,
        draft: const CopyDraft(
          pricePaid: Money(amount: 5000, currency: 'SEK'),
        ),
      );

      expect(await repo.lastCopyCurrency(), 'SEK');
    });
  });

  group('watchCopies()', () {
    Future<void> insertCopy(
      String id, {
      String entryId = _kEntryId,
      DateTime? createdAt,
    }) => db
        .into(db.collectionCopiesTable)
        .insert(
          CollectionCopiesTableCompanion.insert(
            id: id,
            entryId: entryId,
            createdAt: Value(createdAt),
          ),
        );

    /// What each emission for [id] held, by copy id.
    Future<List<List<String>>> watching(String id) async {
      final seen = <List<String>>[];
      final sub = repo
          .watchCopies(id)
          .listen((copies) => seen.add([for (final copy in copies) copy.id]));
      addTearDown(sub.cancel);
      await pumpEventQueue();
      return seen;
    }

    test('emits the copies oldest first, then by id, and an undated one '
        'last', () async {
      await seedEntry(quantity: 5);
      final at = DateTime.utc(2026, 5, 1, 12);
      await insertCopy('copy-undated');
      await insertCopy('copy-newest', createdAt: at.add(_second));
      await insertCopy('copy-b', createdAt: at);
      await insertCopy('copy-a', createdAt: at);
      await insertCopy('copy-oldest', createdAt: at.subtract(_second));

      final seen = await watching(_kEntryId);

      expect(seen, [
        ['copy-oldest', 'copy-a', 'copy-b', 'copy-newest', 'copy-undated'],
      ]);
    });

    test('orders two copies of one millisecond by id, not by how their dates '
        'are written (#441)', () async {
      // Written `…00.345Z` and `…00.345001Z`, and as text the later of the
      // two sorts first.
      await seedEntry(quantity: 2);
      final at = DateTime.utc(2026, 5, 1, 12, 0, 0, 345);
      await insertCopy('copy-a', createdAt: at);
      await insertCopy(
        'copy-b',
        createdAt: at.add(const Duration(microseconds: 1)),
      );

      final seen = await watching(_kEntryId);

      expect(seen.single, ['copy-a', 'copy-b']);
    });

    test('watchCopies leaves out a copy being removed', () async {
      await seedEntry(quantity: 2, copyIds: ['copy-1', 'copy-2']);
      final seen = await watching(_kEntryId);

      await repo.removeCopy(
        collectionId: _kEntryId,
        copyId: 'copy-1',
        removedOn: PartialDate.year(2026),
      );
      await pumpEventQueue();

      expect(seen, [
        ['copy-1', 'copy-2'],
        ['copy-2'],
      ]);
    });

    test('emits none for an entry that is removed, unknown or another '
        "user's", () async {
      await seedEntry(copyIds: ['copy-1'], deletedAt: _kNow);
      await seedEntry(
        id: 'gc-theirs',
        userId: 'user-other',
        copyIds: ['copy-theirs'],
      );

      expect(await repo.watchCopies(_kEntryId).first, isEmpty);
      expect(await repo.watchCopies('gc-theirs').first, isEmpty);
      expect(await repo.watchCopies('gc-unknown').first, isEmpty);
    });

    test('emits none once the entry is deleted, its copies with it', () async {
      await seedEntry(copyIds: ['copy-1']);
      final seen = await watching(_kEntryId);

      await (db.delete(
        db.gameCollectionsTable,
      )..where((t) => t.id.equals(_kEntryId))).go();
      await pumpEventQueue();

      expect(seen, [
        ['copy-1'],
        <String>[],
      ]);
    });

    test('follows a move', () async {
      await seedEntry(id: 'gc-local', copyIds: ['copy-local']);
      final seen = await watching('gc-local');

      // As an add's reconcile leaves it: the local entry replaced by the
      // server's, with its own copies, in one transaction.
      await db.transaction(() async {
        await (db.delete(
          db.gameCollectionsTable,
        )..where((t) => t.id.equals('gc-local'))).go();
        await seedEntry(copyIds: ['copy-server']);
        await _recordMove(db, from: 'gc-local', to: _kEntryId);
      });
      await pumpEventQueue();

      expect(
        seen,
        [
          ['copy-local'],
          ['copy-server'],
        ],
        reason: 'and never none between',
      );

      // And it keeps following the entry there.
      await repo.addCopy(collectionId: 'gc-local');
      await pumpEventQueue();

      expect(seen.last, hasLength(2));
    });

    test('follows a move made before it was opened, and on through '
        'another', () async {
      await seedEntry(copyIds: ['copy-server']);
      await _recordMove(db, from: 'gc-local', to: 'gc-between');
      await _recordMove(db, from: 'gc-between', to: _kEntryId);

      expect((await watching('gc-local')).single, ['copy-server']);
    });

    test('follows a move recorded while it is open, by another tab '
        'say', () async {
      await seedEntry(copyIds: ['copy-server']);
      final seen = await watching('gc-local');

      await _recordMove(db, from: 'gc-local', to: _kEntryId);
      await pumpEventQueue();

      expect(seen, [
        <String>[],
        ['copy-server'],
      ]);
    });

    test('ends at moves that lead back to each other', () async {
      await seedEntry(copyIds: ['copy-server']);
      await _recordMove(db, from: _kEntryId, to: 'gc-other');
      await _recordMove(db, from: 'gc-other', to: _kEntryId);

      expect((await watching('gc-other')).single, ['copy-server']);
    });

    test("does not emit for a write that leaves the entry's copies as they "
        'were', () async {
      await seedEntry(copyIds: ['copy-1']);
      await seedEntry(id: 'gc-digital', medium: 'Digital');
      final seen = await watching(_kEntryId);

      await repo.addCopy(collectionId: 'gc-digital');
      await repo.updateCollectionEntry(id: _kEntryId, rating: 5);
      await _recordMove(db, from: 'gc-local', to: 'gc-digital');
      await pumpEventQueue();

      expect(seen, [
        ['copy-1'],
      ]);
    });

    test('closes on disposal', () async {
      await seedEntry(copyIds: ['copy-1']);
      var done = false;
      Object? streamError;
      final sub = repo
          .watchCopies(_kEntryId)
          .listen(
            (_) {},
            onError: (Object e) => streamError = e,
            onDone: () => done = true,
          );
      addTearDown(sub.cancel);
      await pumpEventQueue();
      expect(done, isFalse);

      await repo.onDispose();
      await pumpEventQueue();

      expect(done, isTrue);
      expect(streamError, isNull);
      await expectLater(repo.watchCopies(_kEntryId), emitsDone);
    });
  });
}

const _second = Duration(seconds: 1);

Future<void> _recordMove(
  ServerDatabase db, {
  required String from,
  required String to,
}) => db
    .into(db.collectionMovesTable)
    .insert(CollectionMovesTableCompanion.insert(localId: from, serverId: to));

/// Thrown by [_ScriptedQueue] in place of an enqueue.
class _EnqueueFault implements Exception {}

/// The real queue, whose enqueues fail once [failAfter] have gone through.
class _ScriptedQueue extends SyncQueueRepositoryImpl {
  _ScriptedQueue(super._db, super._clock, {required super.userId});

  int? failAfter;

  @override
  Future<SyncQueueEntry> enqueue(SyncOperation operation) async {
    final left = failAfter;
    if (left == 0) throw _EnqueueFault();
    if (left != null) failAfter = left - 1;
    return super.enqueue(operation);
  }
}

/// A UTC instant on a machine whose local time then is [local], whatever zone
/// the test runs in.
class _ZonedInstant extends Fake implements DateTime {
  _ZonedInstant({required this.utc, required this.local});

  final DateTime utc;
  final DateTime local;

  @override
  bool get isUtc => true;

  @override
  int get year => utc.year;

  @override
  int get month => utc.month;

  @override
  int get day => utc.day;

  @override
  DateTime toLocal() => local;

  @override
  DateTime toUtc() => utc;

  @override
  DateTime add(Duration duration) => utc.add(duration);
}

class _ClockAt extends Fake implements ClockService {
  _ClockAt(this.at);

  final DateTime at;

  @override
  DateTime nowUtc() => at;
}
