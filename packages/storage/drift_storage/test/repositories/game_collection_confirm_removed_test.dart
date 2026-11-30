import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/game_collection_repository_impl.dart';
import 'package:drift_storage/src/repositories/sync_queue_repository_impl.dart';
import 'package:drift_storage/src/tables/game_access_table.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';

import '../support/collection_fixture.dart';
import '../support/collection_snapshots.dart';
import '../support/fixed_clock.dart';
import '../support/platform_game_fixture.dart';

const _kUserId = 'user-abc';
const _kServerId = 'gc-server';

GameCollection _server({int quantity = 1, DateTime? updatedAt}) =>
    GameCollection(
      id: _kServerId,
      userId: _kUserId,
      platformGameId: kFixturePlatformGameId,
      medium: GameMedium.physical,
      quantity: quantity,
      createdAt: DateTime.utc(2026),
      updatedAt: updatedAt ?? DateTime.utc(2026, 2),
    );

/// A removal the server reports as already done is settled locally (#121).
///
/// The server answers a re-sent removal with a 404 that carries no entry, so
/// there is nothing to hand `reconcileFromServer`. Completing only the queue
/// entry would leave the tombstone dirty, and `mergeFromServer` never writes
/// over a dirty row, so the entry would be frozen for good.
void main() {
  late ServerDatabase db;
  late SyncQueueRepositoryImpl queue;
  late GameCollectionRepositoryImpl repo;

  setUp(() async {
    db = inMemoryServerDatabase();
    final clock = FixedClockService(DateTime.utc(2026, 10, 12, 12));
    queue = SyncQueueRepositoryImpl(db, clock, userId: _kUserId);
    repo = GameCollectionRepositoryImpl(
      db: db,
      syncQueue: queue,
      currentUserId: _kUserId,
      clock: clock,
    );
    await seedPlatformGame(db, readableBy: _kUserId);
  });

  tearDown(() async => db.close());

  Future<List<GameCollectionsTableData>> rows() =>
      db.select(db.gameCollectionsTable).get();

  /// A server-confirmed entry the user then removed: a dirty tombstone under
  /// the server id, with its removal queued. Returns the removal's queue id.
  Future<String> removedEntry() async {
    await repo.addToCollection(
      platformGameId: kFixturePlatformGameId,
      medium: GameMedium.physical,
    );
    final addOp = (await queue.getAllEntries()).single;
    await repo.reconcileFromServer(
      _server().snapshot,
      completedSyncQueueId: addOp.id,
    );
    await repo.removeFromCollection(_kServerId);
    return (await queue.getPendingEntries()).single.id;
  }

  group('confirmRemoved (#121)', () {
    test('purges the tombstone and completes the removal', () async {
      final removeOp = await removedEntry();

      await repo.confirmRemoved(_kServerId, completedSyncQueueId: removeOp);

      expect(await rows(), isEmpty);
      final entry = (await queue.getAllEntries()).singleWhere(
        (e) => e.id == removeOp,
      );
      expect(entry.status, SyncStatus.completed);
      expect(await queue.getPendingEntries(), isEmpty);
    });

    test('leaves the entry free for the next hydrate to write', () async {
      // The bug completing the op alone would leave: a dirty tombstone that
      // mergeFromServer skips, hiding a later re-add made on another device.
      final removeOp = await removedEntry();
      await repo.confirmRemoved(_kServerId, completedSyncQueueId: removeOp);

      final mark = await repo.removalMark();
      // A hydrate writes the page's summaries before it merges, and the
      // confirmation pruned the rows.
      await seedPlatformGame(db, readableBy: _kUserId);
      await repo.mergeFromServer([
        _server(quantity: 3, updatedAt: DateTime.utc(2026, 11)).snapshot,
      ], removalsSince: mark);

      final row = (await rows()).single;
      expect(row.id, _kServerId);
      expect(row.quantity, 3);
      expect(row.deletedAt, isNull);
      expect(row.isDirty, isFalse);
    });

    test('keeps a re-add the queue has yet to send', () async {
      // Remove, then add the same game again before the removal's answer
      // arrives. The re-add revives the tombstone as a local-only row, which
      // the reconcile's purge already spares; this must spare it too.
      final removeOp = await removedEntry();
      await repo.addToCollection(
        platformGameId: kFixturePlatformGameId,
        medium: GameMedium.physical,
        quantity: 2,
      );

      await repo.confirmRemoved(_kServerId, completedSyncQueueId: removeOp);

      final row = (await rows()).single;
      expect(row.id, _kServerId);
      expect(row.deletedAt, isNull);
      expect(row.isLocalOnly, isTrue);
      expect(row.quantity, 2);
      final pending = await queue.getPendingEntries();
      expect(pending.map((queued) => queued.operation), [
        isA<AddToCollectionOperation>(),
        isA<AddCopyOperation>(),
      ]);
    });

    test('with no local row, completes the removal alone', () async {
      final removeOp = await queue.enqueue(
        const RemoveFromCollectionOperation(collectionId: 'gc-gone'),
      );

      await repo.confirmRemoved('gc-gone', completedSyncQueueId: removeOp.id);

      expect((await queue.getAllEntries()).single.status, SyncStatus.completed);
    });

    test('rolls the purge back when the removal cannot be completed', () async {
      final removeOp = await removedEntry();
      await queue.onDispose();

      await expectLater(
        repo.confirmRemoved(_kServerId, completedSyncQueueId: removeOp),
        throwsStateError,
      );

      final row = (await rows()).single;
      expect(row.deletedAt, isNotNull);
      expect(row.isDirty, isTrue);
    });
  });

  group('confirmRemoved of a copy add that landed (#1134)', () {
    /// A copy add queued with a removal of the copy it makes.
    Future<({String addId, String copyId})> addedAndRemovedCopy() async {
      await repo.addToCollection(
        platformGameId: kFixturePlatformGameId,
        medium: GameMedium.physical,
      );
      await repo.reconcileFromServer(
        _server().snapshot,
        completedSyncQueueId: (await queue.getAllEntries()).single.id,
      );
      final added = await repo.addCopy(collectionId: _kServerId);
      final copyId = (added.operation as AddCopyOperation).copyId;
      await repo.removeCopy(
        collectionId: _kServerId,
        copyId: copyId,
        removedOn: PartialDate.year(2026),
      );
      return (addId: added.syncQueueId, copyId: copyId);
    }

    Future<String> copyTheRemovalNames() async => (await queue.getAllEntries())
        .map((entry) => entry.operation)
        .whereType<RemoveCopyOperation>()
        .single
        .copyId;

    test('moves the queued removal and answers the move', () async {
      final (:addId, :copyId) = await addedAndRemovedCopy();

      await repo.confirmRemoved(
        _kServerId,
        completedSyncQueueId: addId,
        copyMove: (localId: copyId, serverId: 'copy-server'),
      );

      expect(await copyTheRemovalNames(), 'copy-server');
      expect(repo.reconciledCopyId(copyId), 'copy-server');
    });

    test('moves it with no local row too', () async {
      final (:addId, :copyId) = await addedAndRemovedCopy();
      await db.delete(db.gameCollectionsTable).go();

      await repo.confirmRemoved(
        _kServerId,
        completedSyncQueueId: addId,
        copyMove: (localId: copyId, serverId: 'copy-server'),
      );

      expect(await copyTheRemovalNames(), 'copy-server');
      expect(repo.reconciledCopyId(copyId), 'copy-server');
    });

    test('rolls the move back when the add cannot be completed', () async {
      final (:addId, :copyId) = await addedAndRemovedCopy();
      // Fails the completion alone, after the move is written.
      await db.customStatement(
        'CREATE TRIGGER refuse_completion BEFORE UPDATE OF status ON '
        "sync_queue WHEN NEW.status = 'completed' "
        "BEGIN SELECT RAISE(ABORT, 'refused'); END",
      );

      await expectLater(
        repo.confirmRemoved(
          _kServerId,
          completedSyncQueueId: addId,
          copyMove: (localId: copyId, serverId: 'copy-server'),
        ),
        throwsA(anything),
      );

      expect(await copyTheRemovalNames(), copyId);
      expect(repo.reconciledCopyId(copyId), isNull);
      expect(
        (await queue.getEntry(addId))!.status,
        isNot(SyncStatus.completed),
      );
    });
  });

  group('the collection record (#469)', () {
    test("the last entry's confirmed removal ends the record and deletes the "
        'rows', () async {
      final removeOp = await removedEntry();

      await repo.confirmRemoved(_kServerId, completedSyncQueueId: removeOp);

      expect(await platformGameRecords(db, _kUserId), isEmpty);
      expect(await gameRecords(db, _kUserId), isEmpty);
      expect(await db.select(db.platformGamesTable).get(), isEmpty);
      expect(await db.select(db.gamesTable).get(), isEmpty);
    });

    test('a tombstone the server returns for the last entry ends the record '
        'and deletes the rows', () async {
      // The drain's usual answer to a removal, rather than a 404.
      final removeOp = await removedEntry();

      await repo.reconcileFromServer(
        _server(updatedAt: DateTime.utc(2026, 3))
            .copyWith(deletedAt: DateTime.utc(2026, 3))
            .snapshot,
        completedSyncQueueId: removeOp,
      );

      expect(await platformGameRecords(db, _kUserId), isEmpty);
      expect(await gameRecords(db, _kUserId), isEmpty);
      expect(await db.select(db.platformGamesTable).get(), isEmpty);
      expect(await db.select(db.gamesTable).get(), isEmpty);
    });

    test("keeps the record while another medium's entry remains", () async {
      // A server-confirmed entry, as a hydrate writes it.
      await repo.mergeFromServer([
        _server()
            .copyWith(id: 'gc-digital', medium: GameMedium.digital)
            .snapshot,
      ], removalsSince: await repo.removalMark());
      final removeOp = await removedEntry();

      await repo.confirmRemoved(_kServerId, completedSyncQueueId: removeOp);

      final digital = (await rows()).single;
      expect(digital.id, 'gc-digital');
      expect(digital.isDirty, isFalse);
      expect(digital.isLocalOnly, isFalse);
      expect(await platformGameRecords(db, _kUserId), {
        cacheAccessSourceCollection,
      });
      expect(await gameRecords(db, _kUserId), {cacheAccessSourceCollection});
      expect(await db.select(db.platformGamesTable).get(), hasLength(1));
      expect(await db.select(db.gamesTable).get(), hasLength(1));
    });

    test('keeps the record while a local-only re-add remains', () async {
      // As in 'keeps a re-add the queue has yet to send': the purge spares
      // the re-add, so the user still holds an entry for the game.
      final removeOp = await removedEntry();
      await repo.addToCollection(
        platformGameId: kFixturePlatformGameId,
        medium: GameMedium.physical,
        quantity: 2,
      );

      await repo.confirmRemoved(_kServerId, completedSyncQueueId: removeOp);

      expect((await rows()).single.isLocalOnly, isTrue);
      expect(await platformGameRecords(db, _kUserId), {
        cacheAccessSourceCollection,
      });
      expect(await gameRecords(db, _kUserId), {cacheAccessSourceCollection});
      expect(await db.select(db.platformGamesTable).get(), hasLength(1));
      expect(await db.select(db.gamesTable).get(), hasLength(1));
    });

    test('leaves a catalog record, and the rows it reads', () async {
      await db
          .into(db.gameAccessTable)
          .insert(
            GameAccessTableCompanion.insert(
              userId: _kUserId,
              gameId: kFixtureGameId,
              source: cacheAccessSourceCatalog,
            ),
          );
      await db
          .into(db.platformGameAccessTable)
          .insert(
            PlatformGameAccessTableCompanion.insert(
              userId: _kUserId,
              platformGameId: kFixturePlatformGameId,
              source: cacheAccessSourceCatalog,
            ),
          );
      final removeOp = await removedEntry();

      await repo.confirmRemoved(_kServerId, completedSyncQueueId: removeOp);

      expect(await platformGameRecords(db, _kUserId), {
        cacheAccessSourceCatalog,
      });
      expect(await gameRecords(db, _kUserId), {cacheAccessSourceCatalog});
      expect(await db.select(db.platformGamesTable).get(), hasLength(1));
      expect(await db.select(db.gamesTable).get(), hasLength(1));
    });
  });

  group('copies (#1134)', () {
    late CollectionFixture f;

    setUp(() => f = CollectionFixture.over(db, queue: queue, repo: repo));

    test("purges the entry's copies with it", () async {
      await f.seedConfirmed(['s1', 's2']);
      final removal = await f.removeEntry();

      await repo.confirmRemoved(_kServerId, completedSyncQueueId: removal.id);

      expect(await rows(), isEmpty);
      expect(await f.allCopyRows(), isEmpty);
    });

    test('an entry gone under a copy removal is purged, with the copies it '
        'still owned', () async {
      await f.seedConfirmed(['s1', 's2']);
      final removal = await f.removeCopy('s1');

      await repo.confirmRemoved(_kServerId, completedSyncQueueId: removal.id);

      expect(await rows(), isEmpty);
      expect(await f.allCopyRows(), isEmpty);
      expect((await f.queued(removal.id)).status, SyncStatus.completed);
    });

    test('keeps the entry, as one the server has yet to see, under a copy '
        'add queued after it', () async {
      await f.seedConfirmed(['s1', 's2']);
      final removal = await f.removeCopy('s1');
      final add = await f.addCopy();

      await repo.confirmRemoved(_kServerId, completedSyncQueueId: removal.id);

      final row = (await rows()).single;
      expect(row.deletedAt, isNull);
      expect(row.isLocalOnly, isTrue);
      expect(row.isDirty, isTrue);
      expect(row.quantity, 1);
      expect((await f.copyRows()).map((copy) => copy.id), [f.copyIdOf(add)]);
      expect(await f.outstandingIds(), [add.id]);
      expect(await platformGameRecords(db, _kUserId), {
        cacheAccessSourceCollection,
      });

      // Where the entry is gone, that add is refused in its turn. It still
      // has a game to be listed under, and discarding it ends the entry.
      await f.park(add);
      expect(await repo.titleOf(_kServerId), 'Test Game');
      expect(await repo.discardQueuedOp(add.id), isTrue);

      expect(await rows(), isEmpty);
      expect(await f.allCopyRows(), isEmpty);
      expect(await platformGameRecords(db, _kUserId), isEmpty);
    });

    test('keeps it, removed, when a removal queued after that add takes its '
        'copy again, until the add is discarded', () async {
      await f.seedConfirmed(['s1', 's2']);
      final removal = await f.removeCopy('s1');
      final add = await f.addCopy();
      final other = await f.removeCopy('s2');
      await f.removeCopy(f.copyIdOf(add));

      await repo.confirmRemoved(_kServerId, completedSyncQueueId: removal.id);

      final row = (await rows()).single;
      expect(row.deletedAt, isNotNull);
      expect(row.isDirty, isTrue);
      expect(row.isLocalOnly, isTrue);
      expect(await f.beingRemoved(), {f.copyIdOf(add)});
      expect(await f.outstandingIds(), hasLength(3));
      expect(await repo.titleOf(_kServerId), 'Test Game');

      // The add is refused in its turn, and discarded: nothing would acquire
      // the entry any more, so it goes, and only that add's own removal with
      // it.
      await f.park(add);
      expect(await repo.discardQueuedOp(add.id), isTrue);

      expect(await rows(), isEmpty);
      expect(await f.outstandingIds(), [other.id]);
    });

    test('an entry gone when a copy add is read back leaves no entry of '
        'that add', () async {
      await f.seedConfirmed(['s1']);
      final edit = await f.update(comment: 'Edited');
      final add = await f.addCopy();
      // Removed on another device: the add holds the entry.
      await f.ack(edit, f.removed());
      expect((await rows()).single.isLocalOnly, isTrue);

      // The add went through, and the entry was gone when it was read back.
      await repo.confirmRemoved(_kServerId, completedSyncQueueId: add.id);

      expect(await rows(), isEmpty);
      expect(await f.allCopyRows(), isEmpty);
      expect(await f.outstandingIds(), isEmpty);
    });

    test('keeps the copies of a re-add the queue has yet to send', () async {
      await f.seedConfirmed(['s1']);
      final removal = await f.removeEntry();
      await f.add(quantity: 2);
      final copies = await f.copyRows();

      await repo.confirmRemoved(_kServerId, completedSyncQueueId: removal.id);

      expect((await rows()).single.quantity, 2);
      expect(await f.copyRows(), copies);
    });
  });
}
