import 'package:drift/drift.dart' show Value;
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/game_collection_repository_impl.dart';
import 'package:drift_storage/src/repositories/sync_queue_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';

import '../support/collection_fixture.dart';
import '../support/collection_snapshots.dart';
import '../support/fixed_clock.dart';
import '../support/platform_game_fixture.dart';

const _kUserId = 'user-abc';
const _kServerId = 'gc-server';

/// The server's copy of the fixture entry, stamped long before any local
/// write in this file.
GameCollection _server({
  int quantity = 1,
  int? rating,
  String? comment,
  DateTime? deletedAt,
  DateTime? updatedAt,
}) => GameCollection(
  id: _kServerId,
  userId: _kUserId,
  platformGameId: kFixturePlatformGameId,
  medium: GameMedium.physical,
  quantity: quantity,
  rating: rating,
  comment: comment,
  deletedAt: deletedAt,
  createdAt: DateTime.utc(2026),
  updatedAt: updatedAt ?? DateTime.utc(2026, 2),
);

/// Discarding a stuck op undoes what it did to the collection (#190).
///
/// The real repository over the real queue on one database, so the undo and
/// the queue delete are seen landing together, and the row is seen going back
/// to the copy of the server's entry it recorded, at once and with no read
/// (#548).
void main() {
  late ServerDatabase db;
  late FixedClockService clock;
  late SyncQueueRepositoryImpl queue;
  late GameCollectionRepositoryImpl repo;
  late CollectionFixture f;

  setUp(() async {
    db = inMemoryServerDatabase();
    // One fixed instant, so entries order by insertion.
    clock = FixedClockService(DateTime.utc(2026, 10, 17, 12));
    queue = SyncQueueRepositoryImpl(db, clock, userId: _kUserId);
    repo = GameCollectionRepositoryImpl(
      db: db,
      syncQueue: queue,
      currentUserId: _kUserId,
      clock: clock,
    );
    f = CollectionFixture.over(db, queue: queue, repo: repo);
    await seedPlatformGame(db, readableBy: _kUserId);
  });

  tearDown(() async => db.close());

  Future<List<GameCollectionsTableData>> rows() =>
      db.select(db.gameCollectionsTable).get();

  Future<GameCollection> add({int quantity = 1, int? rating}) async =>
      (await repo.addToCollection(
        platformGameId: kFixturePlatformGameId,
        medium: GameMedium.physical,
        quantity: quantity,
        rating: rating,
      )).entry;

  /// A clean row the server has confirmed, with nothing queued for it.
  Future<void> seedConfirmed({int quantity = 1, int? rating}) async {
    await add(rating: rating);
    final addOp = (await queue.getAllEntries()).single;
    await repo.reconcileFromServer(
      _server(quantity: quantity, rating: rating).snapshot,
      completedSyncQueueId: addOp.id,
    );
    await queue.purgeCompleted();
  }

  /// The newest op in the queue, parked as the server refusing it would.
  Future<SyncQueueEntry> parkNewest() async {
    final newest = (await queue.getOutstandingEntries()).last;
    await queue.park(newest.id, error: 'rejected: 400');
    return newest;
  }

  /// Takes the server's copy off every row, as on a row that was dirty before
  /// rows recorded one (#548). A discard then has only the row to go by.
  Future<void> unrecorded() => db
      .update(db.gameCollectionsTable)
      .write(const GameCollectionsTableCompanion(serverCopy: Value(null)));

  /// An add as a version before copies queued one over a live entry, to raise
  /// its quantity, parked. No write queues one now, but one queued then is
  /// still discarded by these rules (#1134).
  ///
  /// The row is dirty, as that write left it. A clean one records no copy of
  /// the server's with it: rows kept none then (#548).
  Future<SyncQueueEntry> parkedRaise() async {
    await (db.update(db.gameCollectionsTable)
          ..where((t) => t.id.equals(_kServerId)))
        .write(const GameCollectionsTableCompanion(isDirty: Value(true)));
    final raise = await queue.enqueue(
      const AddToCollectionOperation(
        localId: _kServerId,
        platformGameId: kFixturePlatformGameId,
        medium: 'Physical',
        raised: true,
      ),
    );
    await queue.park(raise.id, error: 'rejected: 400');
    return raise;
  }

  Future<void> hydrate(GameCollection serverCopy) async => repo.mergeFromServer(
    [serverCopy.snapshot],
    removalsSince: await repo.removalMark(),
  );

  /// The ids of the copies stored for the fixture entry, marked or not.
  Future<List<String>> copyIds() async => [
    for (final copy in await f.copyRows()) copy.id,
  ];

  group('an add for an entry the server has never seen', () {
    test('deletes the row, and every op held behind the add', () async {
      final added = await add();
      final addOp = await parkNewest();
      await repo.updateCollectionEntry(id: added.id, rating: 7);
      await repo.removeFromCollection(added.id);

      expect(await repo.discardQueuedOp(addOp.id), isTrue);

      expect(await rows(), isEmpty);
      expect(await queue.getAllEntries(), isEmpty);
    });

    test('discarding the only local-only entry ends the record', () async {
      await add();
      final addOp = await parkNewest();

      expect(await repo.discardQueuedOp(addOp.id), isTrue);

      expect(await platformGameRecords(db, _kUserId), isEmpty);
      expect(await gameRecords(db, _kUserId), isEmpty);
      expect(await db.select(db.platformGamesTable).get(), isEmpty);
      expect(await db.select(db.gamesTable).get(), isEmpty);
    });

    test('of a re-add over a removal still queued, goes back to the '
        "tombstone, with the server's copy under it", () async {
      await seedConfirmed();
      await repo.removeFromCollection(_kServerId);
      final [removeOp] = await queue.getOutstandingEntries();
      for (var i = 0; i < SyncQueueEntry.maxRetries; i++) {
        await queue.markFailed(removeOp.id, error: 'timeout $i');
      }
      await add();
      final readdOp = await parkNewest();

      await repo.discardQueuedOp(readdOp.id);

      final row = (await rows()).single;
      expect(row.id, _kServerId);
      expect(row.deletedAt, isNotNull, reason: 'removed, as before the re-add');
      expect(row.isLocalOnly, isFalse, reason: 'the server knows this id');
      expect(row.isDirty, isTrue, reason: 'the removal is still queued');
      expect(row.quantity, 1, reason: 'what the removal will take');
      expect(await f.owned(), {'$_kServerId-copy-1'});
      expect((await queue.getAllEntries()).map((e) => e.id), [removeOp.id]);
    });

    test('of a re-add over a removal of an entry the server has never seen '
        'either, keeps the entry local-only', () async {
      await add();
      final addOp = await parkNewest();
      final added = (await rows()).single;
      await repo.removeFromCollection(added.id);
      await add();
      final readdOp = await parkNewest();

      await repo.discardQueuedOp(readdOp.id);

      final row = (await rows()).single;
      expect(row.deletedAt, isNotNull, reason: 'removed, as before the re-add');
      expect(row.isLocalOnly, isTrue, reason: 'the first add is still queued');

      // So discarding that first add still deletes the entry outright.
      await repo.discardQueuedOp(addOp.id);

      expect(await rows(), isEmpty);
      expect(await queue.getAllEntries(), isEmpty);
    });

    test('of a re-add over a removal, after a stuck add that raised the '
        "quantity of a confirmed entry, keeps the server's id known", () async {
      await seedConfirmed();
      final raiseOp = await parkedRaise();
      await repo.removeFromCollection(_kServerId);
      final removeOp = (await queue.getOutstandingEntries()).last;
      await add();
      final readdOp = await parkNewest();

      await repo.discardQueuedOp(readdOp.id);

      expect((await rows()).single.isLocalOnly, isFalse);
      expect((await queue.getAllEntries()).map((e) => e.id), [
        raiseOp.id,
        removeOp.id,
      ]);

      // So discarding the raise takes the removal with it, and leaves the
      // entry as the server has it.
      await repo.discardQueuedOp(raiseOp.id);

      final row = (await rows()).single;
      expect(row.deletedAt, isNull);
      expect(row.isDirty, isFalse);
      expect(row.isLocalOnly, isFalse);
      expect(await queue.getAllEntries(), isEmpty);
    });

    test('of a re-add over a removal, once the add that created the entry '
        'is acknowledged, keeps the entry known', () async {
      await add();
      final addOp = (await queue.getOutstandingEntries()).single;
      final added = (await rows()).single;
      await repo.removeFromCollection(added.id);
      await add();
      final readdOp = await parkNewest();
      await repo.reconcileFromServer(
        _server().snapshot,
        completedSyncQueueId: addOp.id,
      );

      await repo.discardQueuedOp(readdOp.id);

      final row = (await rows()).single;
      expect(row.id, _kServerId);
      expect(row.deletedAt, isNotNull);
      expect(row.isLocalOnly, isFalse, reason: 'the server knows it now');
    });

    test('of a re-add, once the server has confirmed the removal it revived '
        'over, deletes the row', () async {
      await seedConfirmed();
      await repo.updateCollectionEntry(id: _kServerId, rating: 8);
      final updateOp = await parkNewest();
      await repo.removeFromCollection(_kServerId);
      final removeOp = (await queue.getOutstandingEntries()).last;
      await add();
      final readdOp = await parkNewest();
      await repo.confirmRemoved(_kServerId, completedSyncQueueId: removeOp.id);

      await repo.discardQueuedOp(readdOp.id);

      expect(await rows(), isEmpty, reason: 'the server no longer has it');
      expect((await queue.getOutstandingEntries()).map((e) => e.id), [
        updateOp.id,
      ]);
    });

    test('of a re-add over a confirmed removal, with nothing else queued, '
        'deletes the row and ends its record', () async {
      await seedConfirmed();
      await repo.removeFromCollection(_kServerId);
      final removeOp = (await queue.getOutstandingEntries()).single;
      await add();
      final readdOp = await parkNewest();
      await repo.confirmRemoved(_kServerId, completedSyncQueueId: removeOp.id);
      expect((await rows()).single.deletedAt, isNull);
      final mark = await repo.removalMark();

      expect(await repo.discardQueuedOp(readdOp.id), isTrue);

      expect(await rows(), isEmpty);
      expect(await f.allCopyRows(), isEmpty);
      expect(await platformGameRecords(db, _kUserId), isEmpty);
      expect(await queue.getOutstandingEntries(), isEmpty);
      // The row recorded the removal, so no read has to bring it.
      expect(await repo.removalMark(), mark);
    });

    test('keeps the entry once a later add has reached the server', () async {
      await add();
      final addOp = await parkNewest();
      await add();
      final laterAdd = (await queue.getOutstandingEntries()).last;
      await repo.reconcileFromServer(
        _server(quantity: 2).snapshot,
        completedSyncQueueId: laterAdd.id,
      );

      await repo.discardQueuedOp(addOp.id);

      final row = (await rows()).single;
      expect(row.deletedAt, isNull);
      expect(row.isLocalOnly, isFalse);
      expect(row.isDirty, isFalse);
      expect(await queue.getOutstandingEntries(), isEmpty);
    });

    test('of a raise queued before raises were recorded, keeps the entry the '
        'add before it created', () async {
      final added = await add();
      final [addOp] = await queue.getOutstandingEntries();
      // As an older version queued it: nothing says it raised the quantity.
      final raiseOp = await queue.enqueue(
        AddToCollectionOperation(
          localId: added.id,
          platformGameId: kFixturePlatformGameId,
          medium: 'Physical',
        ),
      );
      await queue.park(raiseOp.id, error: 'rejected: 400');

      expect(await repo.discardQueuedOp(raiseOp.id), isTrue);

      final row = (await rows()).single;
      expect(row.deletedAt, isNull);
      expect(row.isLocalOnly, isTrue, reason: 'the first add is still queued');
      expect(row.isDirty, isTrue);
      expect((await queue.getAllEntries()).map((e) => e.id), [addOp.id]);
    });

    test('that the server holds under another id leaves the '
        "server's entry in its place", () async {
      final added = await add(rating: 3);
      final addOp = await parkNewest();
      // Added on another device too: a read brings the server's entry, which
      // the row waiting on its add keeps out.
      await hydrate(_server(quantity: 2, rating: 8));
      expect((await rows()).single.id, added.id);

      expect(await repo.discardQueuedOp(addOp.id), isTrue);

      final row = (await rows()).single;
      expect(row.id, _kServerId);
      expect(row.quantity, 2);
      expect(row.rating, 8);
      expect(row.isDirty, isFalse);
      expect(row.isLocalOnly, isFalse);
      expect(row.updatedAt.toUtc(), DateTime.utc(2026, 2));
      expect(row.serverCopy, isNull);
      expect(await copyIds(), ['$_kServerId-copy-1', '$_kServerId-copy-2']);
      expect(await f.allCopyRows(), hasLength(2));
      expect(repo.reconciledCollectionEntryId(added.id), _kServerId);
      expect(await platformGameRecords(db, _kUserId), isNotEmpty);
      expect(await queue.getAllEntries(), isEmpty);
    });

    test('that the server holds under another id, with an edit of it '
        'discarded first, keeps the add and its entry', () async {
      final added = await add();
      final addOp = (await queue.getOutstandingEntries()).single;
      await repo.updateCollectionEntry(id: added.id, rating: 7);
      final editOp = await parkNewest();
      await hydrate(_server(rating: 8));
      final recorded = (await rows()).single.serverCopy;
      expect(recorded, isNotNull);

      expect(await repo.discardQueuedOp(editOp.id), isTrue);

      final row = (await rows()).single;
      expect(row.id, added.id, reason: 'its add is still to be sent');
      expect(row.rating, isNull, reason: 'the discarded edit is undone');
      expect(row.quantity, 1);
      expect(row.deletedAt, isNull);
      expect(row.isLocalOnly, isTrue);
      expect(row.isDirty, isTrue);
      expect(row.serverCopy, recorded);
      expect((await queue.getAllEntries()).map((e) => e.id), [addOp.id]);
    });

    test('refuses while a later add for the entry is being sent, changing '
        'nothing', () async {
      await add();
      final addOp = await parkNewest();
      await add();
      final laterAdd = (await queue.getOutstandingEntries()).last;
      expect(await queue.claim(laterAdd.id), isTrue);
      final before = await rows();

      await expectLater(repo.discardQueuedOp(addOp.id), throwsStateError);

      expect(await rows(), before);
      expect((await queue.getAllEntries()).map((e) => e.id), [
        addOp.id,
        laterAdd.id,
      ]);
    });
  });

  group('an add for an entry the server knows', () {
    test('that raised its quantity takes a later removal and re-add with '
        'it, and the next hydrate brings back the server copy', () async {
      await seedConfirmed();
      final raiseOp = await parkedRaise();
      await repo.removeFromCollection(_kServerId);
      await add();

      expect(await repo.discardQueuedOp(raiseOp.id), isTrue);

      final row = (await rows()).single;
      expect(row.deletedAt, isNull);
      expect(row.isLocalOnly, isFalse);
      expect(row.isDirty, isFalse);
      expect(await queue.getAllEntries(), isEmpty);

      await hydrate(_server());

      expect((await rows()).single.quantity, 1);
    });

    test('that revived it from a removal since discarded leaves it known, '
        'and takes the later ops with it', () async {
      await seedConfirmed();
      await repo.removeFromCollection(_kServerId);
      final removeOp = await parkNewest();
      await add();
      final readdOp = await parkNewest();
      await repo.removeFromCollection(_kServerId);

      // Discarding the re-add first goes back to the first removal.
      await repo.discardQueuedOp(readdOp.id);

      var row = (await rows()).single;
      expect(row.deletedAt, isNotNull);
      expect(row.isLocalOnly, isFalse, reason: 'the server knows this id');
      expect((await queue.getAllEntries()).map((e) => e.id), [removeOp.id]);

      // And then the removal brings the entry back as the server has it.
      await repo.discardQueuedOp(removeOp.id);

      row = (await rows()).single;
      expect(row.deletedAt, isNull);
      expect(row.isDirty, isFalse);
      expect(await queue.getAllEntries(), isEmpty);
    });

    test("of a copy goes back to the server's copies and count", () async {
      await seedConfirmed(quantity: 2);
      await add();
      final addOp = await parkNewest();
      expect((await rows()).single.quantity, 3);
      expect(await copyIds(), hasLength(3));

      await repo.discardQueuedOp(addOp.id);

      final row = (await rows()).single;
      expect(row.quantity, 2);
      expect(row.isDirty, isFalse);
      expect(row.updatedAt.toUtc(), DateTime.utc(2026, 2));
      expect(await copyIds(), ['$_kServerId-copy-1', '$_kServerId-copy-2']);
      expect(await queue.getAllEntries(), isEmpty);
    });

    test('of a copy whose answer was lost, with the copy the server made for '
        'it recorded under its key, leaves that one copy', () async {
      await f.seedConfirmed(['s1']);
      final addOp = await f.addCopy();
      final edit = await f.park(await f.update(rating: 9));
      // The add reached the server, and its answer was lost: a read lists
      // the copy made for it, which carries the add's key.
      final made = serverCopy('sA')
          .copyWith(clientRequestId: f.copyIdOf(addOp));
      await f.hydrate(f.server().withCopies([serverCopy('s1'), made]));
      expect(await f.owned(), {'s1', f.copyIdOf(addOp)});

      // Another change discarded: the add still queued counts its copy once.
      expect(await repo.discardQueuedOp(edit.id), isTrue);

      var row = await f.row();
      expect(row.quantity, 2);
      expect(row.rating, isNull);
      expect(row.isDirty, isTrue);
      expect(await f.owned(), {'s1', 'sA'});

      // And the add itself, discarded, leaves the copy the server holds.
      await f.park(addOp);
      expect(await repo.discardQueuedOp(addOp.id), isTrue);

      row = await f.row();
      expect(row.quantity, 2);
      expect(row.isDirty, isFalse);
      expect(await f.owned(), {'s1', 'sA'});
      expect(await f.allCopyRows(), hasLength(2));
    });
  });

  group('an update', () {
    test("with nothing else queued, puts the server's values back, clean, "
        "with the server's stamp", () async {
      await seedConfirmed(rating: 5);
      await repo.updateCollectionEntry(
        id: _kServerId,
        rating: 9,
        comment: 'Mine',
      );
      final updateOp = await parkNewest();

      await repo.discardQueuedOp(updateOp.id);

      final row = (await rows()).single;
      expect(row.rating, 5);
      expect(row.comment, isNull);
      expect(row.isDirty, isFalse);
      expect(row.isLocalOnly, isFalse);
      expect(row.updatedAt.toUtc(), DateTime.utc(2026, 2));
      expect(row.serverCopy, isNull);
      expect(await queue.getAllEntries(), isEmpty);
    });

    test('with a later op queued, puts back its own field and keeps that '
        "op's", () async {
      await seedConfirmed(rating: 5);
      await repo.updateCollectionEntry(id: _kServerId, rating: 9);
      final updateOp = await parkNewest();
      await repo.updateCollectionEntry(id: _kServerId, comment: 'Three');

      await repo.discardQueuedOp(updateOp.id);

      final row = (await rows()).single;
      expect(row.rating, 5, reason: "the server's, as before the edit");
      expect(row.comment, 'Three', reason: 'the op still queued');
      expect(row.isDirty, isTrue);
      final remaining = await queue.getAllEntries();
      expect(remaining, hasLength(1));
      expect(
        (remaining.single.operation as UpdateCollectionOperation).comment,
        'Three',
      );
    });

    test('with an earlier op queued, puts back its own field and keeps that '
        "op's", () async {
      await seedConfirmed(rating: 5);
      await repo.updateCollectionEntry(id: _kServerId, rating: 7);
      final ratingOp = await parkNewest();
      await repo.updateCollectionEntry(id: _kServerId, comment: 'Three');
      final commentOp = await parkNewest();

      await repo.discardQueuedOp(commentOp.id);

      final row = (await rows()).single;
      expect(row.comment, isNull, reason: "the server's, as before the edit");
      expect(row.rating, 7, reason: 'the op still queued');
      expect(row.isDirty, isTrue);
      expect((await queue.getAllEntries()).map((e) => e.id), [ratingOp.id]);
    });

    test('that a later queued update replaced changes nothing the row '
        'shows', () async {
      await seedConfirmed(rating: 5);
      await repo.updateCollectionEntry(id: _kServerId, rating: 9);
      final replaced = await parkNewest();
      await repo.updateCollectionEntry(id: _kServerId, rating: 7);
      final before = await rows();
      clock.current = clock.current.add(const Duration(hours: 1));

      expect(await repo.discardQueuedOp(replaced.id), isTrue);

      expect(await rows(), before);
      expect(before.single.rating, 7);
    });

    test('leaves a field that was empty, empty again', () async {
      await seedConfirmed();
      await repo.updateCollectionEntry(
        id: _kServerId,
        rating: 6,
        comment: 'Mine',
      );
      final updateOp = await parkNewest();
      await repo.updateCollectionEntry(id: _kServerId, favorite: true);

      await repo.discardQueuedOp(updateOp.id);

      final row = (await rows()).single;
      expect(row.rating, isNull);
      expect(row.comment, isNull);
      expect(row.favorite, isTrue, reason: 'the op still queued');
    });

    test('with another op still queued, leaves the row alone once that op '
        'is acknowledged before the hydrate', () async {
      await seedConfirmed(rating: 5);
      await repo.updateCollectionEntry(id: _kServerId, rating: 7);
      final ratingOp = await parkNewest();
      await repo.updateCollectionEntry(id: _kServerId, comment: 'Three');
      final commentOp = await parkNewest();
      await repo.updateCollectionEntry(id: _kServerId, favorite: true);

      await repo.discardQueuedOp(commentOp.id);
      await repo.reconcileFromServer(
        _server(rating: 7).snapshot,
        completedSyncQueueId: ratingOp.id,
      );
      // Read before that acknowledgement.
      await hydrate(_server(rating: 5));

      final row = (await rows()).single;
      expect(row.rating, 7);
      expect(row.favorite, isTrue);
    });

    test('with another op still queued, keeps its values through a removal '
        'the server reports and a live copy after it', () async {
      await seedConfirmed(rating: 5);
      await repo.updateCollectionEntry(id: _kServerId, rating: 7);
      final ratingOp = await parkNewest();
      await repo.updateCollectionEntry(id: _kServerId, comment: 'Three');
      final commentOp = await parkNewest();

      await repo.discardQueuedOp(commentOp.id);
      // Removed on another device, and then added back under the same id.
      await hydrate(_server(rating: 5, deletedAt: DateTime.utc(2026, 3)));
      await hydrate(_server(rating: 5));

      var row = (await rows()).single;
      expect(row.comment, isNull, reason: 'the discarded update is undone');
      expect(row.rating, 7, reason: 'the op still queued');
      expect(row.deletedAt, isNull);
      expect(row.isDirty, isTrue);

      // The last copy read is the one a discard goes back to.
      await repo.discardQueuedOp(ratingOp.id);

      row = (await rows()).single;
      expect(row.rating, 5);
      expect(row.deletedAt, isNull);
      expect(row.isDirty, isFalse);
    });

    test('with another op still queued, keeps a copy acknowledged while the '
        'discard ran against a page read before it', () async {
      await seedConfirmed(rating: 5);
      await repo.updateCollectionEntry(id: _kServerId, rating: 7);
      final ratingOp = await parkNewest();
      await repo.updateCollectionEntry(id: _kServerId, comment: 'Two');
      final commentOp = (await queue.getPendingEntries()).single;
      await repo.updateCollectionEntry(id: _kServerId, favorite: true);
      await parkNewest();

      // The comment is acknowledged while the discard is still running.
      await Future.wait([
        repo.discardQueuedOp(ratingOp.id),
        repo.reconcileFromServer(
          _server(
            comment: 'Two',
            rating: 5,
          ).copyWith(updatedAt: DateTime.utc(2026, 3)).snapshot,
          completedSyncQueueId: commentOp.id,
        ),
      ]);
      // Asked after the discard, and read before the comment arrived.
      await hydrate(_server(rating: 5));

      final row = (await rows()).single;
      expect(row.comment, 'Two', reason: 'the acknowledged copy, not the page');
      expect(row.rating, 5, reason: 'the discarded update is undone');
      expect(row.favorite, isTrue, reason: 'the op still queued');
      expect(row.isDirty, isTrue);
    });

    test('with nothing else queued, keeps a newer copy another tab cached '
        'from a page read before it', () async {
      await seedConfirmed(rating: 5);
      await repo.updateCollectionEntry(id: _kServerId, rating: 7);
      final ratingOp = await parkNewest();
      final otherTab = GameCollectionRepositoryImpl(
        db: db,
        syncQueue: queue,
        currentUserId: _kUserId,
        clock: FixedClockService(DateTime.utc(2026, 10, 17, 12)),
      );

      await repo.discardQueuedOp(ratingOp.id);
      final askedAfter = await repo.removalMark();
      await otherTab.mergeFromServer([
        _server(
          quantity: 2,
          rating: 5,
        ).copyWith(updatedAt: DateTime.utc(2026, 3)).snapshot,
      ], removalsSince: await otherTab.removalMark());
      await repo.mergeFromServer([
        _server(rating: 5).snapshot,
      ], removalsSince: askedAfter);

      final row = (await rows()).single;
      expect(row.quantity, 2, reason: "the other tab's newer copy");
      expect(row.rating, 5);
      expect(row.isDirty, isFalse);
    });

    test('with another op still queued, leaves out a stuck edit that one '
        'acknowledged since replaced, though the queue has pruned what was '
        'delivered', () async {
      await seedConfirmed(rating: 5);
      await repo.updateCollectionEntry(id: _kServerId, rating: 9);
      final stuckRating = await parkNewest();
      await repo.updateCollectionEntry(id: _kServerId, rating: 7);
      final laterRating = (await queue.getPendingEntries()).single;
      await repo.reconcileFromServer(
        _server(rating: 7).snapshot,
        completedSyncQueueId: laterRating.id,
      );
      expect(await queue.purgeCompleted(), 1);
      await repo.updateCollectionEntry(id: _kServerId, comment: 'Three');
      final commentOp = await parkNewest();

      await repo.discardQueuedOp(commentOp.id);

      final row = (await rows()).single;
      expect(row.rating, 7, reason: 'as the acknowledgement left it');
      expect(row.comment, isNull, reason: "the server's");
      expect(row.isDirty, isTrue);
      expect((await queue.getOutstandingEntries()).map((e) => e.id), [
        stuckRating.id,
      ]);
    });

    test('of an entry removed on another device removes the entry and ends '
        'its record', () async {
      await seedConfirmed(rating: 5);
      await repo.updateCollectionEntry(id: _kServerId, rating: 9);
      final updateOp = await parkNewest();
      // The row waiting on its edit keeps the server's removal out.
      await hydrate(_server(deletedAt: DateTime.utc(2026, 3)));
      expect(await repo.getCollection(), hasLength(1));
      final mark = await repo.removalMark();

      expect(await repo.discardQueuedOp(updateOp.id), isTrue);

      expect(await rows(), isEmpty, reason: 'no entry the server has removed');
      expect(await f.allCopyRows(), isEmpty);
      expect(await platformGameRecords(db, _kUserId), isEmpty);
      expect(await gameRecords(db, _kUserId), isEmpty);
      expect(await db.select(db.platformGamesTable).get(), isEmpty);
      expect(await queue.getAllEntries(), isEmpty);
      expect(await repo.removalMark(), mark, reason: 'the read said so');
    });

    test('of an entry removed on another device, with another edit still '
        'queued, takes the entry out of the collection', () async {
      await seedConfirmed(rating: 5);
      await repo.updateCollectionEntry(id: _kServerId, rating: 9);
      final ratingOp = await parkNewest();
      await repo.updateCollectionEntry(id: _kServerId, comment: 'Three');
      final commentOp = await parkNewest();
      await hydrate(_server(deletedAt: DateTime.utc(2026, 3)));

      expect(await repo.discardQueuedOp(ratingOp.id), isTrue);

      expect(await repo.getCollection(), isEmpty);
      expect((await queue.getAllEntries()).map((e) => e.id), [commentOp.id]);

      // And the last change discarded leaves no row behind.
      expect(await repo.discardQueuedOp(commentOp.id), isTrue);

      expect(await rows(), isEmpty);
      expect(await platformGameRecords(db, _kUserId), isEmpty);
    });

    test('of an unsynced add, one of two, keeps the other', () async {
      final added = await add(rating: 3);
      final addOp = (await queue.getOutstandingEntries()).single;
      await repo.updateCollectionEntry(id: added.id, rating: 7);
      final ratingOp = await parkNewest();
      await repo.updateCollectionEntry(id: added.id, comment: 'Kept');
      final commentOp = (await queue.getOutstandingEntries()).last;

      expect(await repo.discardQueuedOp(ratingOp.id), isTrue);

      final row = (await rows()).single;
      expect(row.id, added.id);
      expect(row.rating, 3, reason: 'as the add set it');
      expect(row.comment, 'Kept');
      expect(row.quantity, 1);
      expect(row.isLocalOnly, isTrue);
      expect(row.isDirty, isTrue);
      expect(await f.owned(added.id), {f.copyIdOf(addOp)});
      expect((await queue.getAllEntries()).map((e) => e.id), [
        addOp.id,
        commentOp.id,
      ]);
    });
  });

  group('a read around the discard', () {
    /// An edit acknowledged with a copy stamped [DateTime.utc(2026, 3)],
    /// another stuck after it, and the stuck one discarded.
    Future<void> discardAfterAnAcknowledgement() async {
      await seedConfirmed();
      await repo.updateCollectionEntry(id: _kServerId, comment: 'Two');
      final commentOp = (await queue.getPendingEntries()).single;
      await repo.updateCollectionEntry(id: _kServerId, rating: 7);
      final ratingOp = await parkNewest();
      await repo.reconcileFromServer(
        _server(comment: 'Two', updatedAt: DateTime.utc(2026, 3)).snapshot,
        completedSyncQueueId: commentOp.id,
      );
      expect((await rows()).single.rating, 7);

      await repo.discardQueuedOp(ratingOp.id);
    }

    test("a page read before the discard doesn't overwrite the restored "
        'row', () async {
      // A hydrate asks for its page before the comment is acknowledged.
      final askedBefore = await repo.removalMark();
      await discardAfterAnAcknowledgement();

      await repo.mergeFromServer([
        _server().snapshot,
      ], removalsSince: askedBefore);

      final row = (await rows()).single;
      expect(row.comment, 'Two', reason: 'the acknowledged copy, not the page');
      expect(row.rating, isNull, reason: 'the discarded update is undone');
      expect(row.isDirty, isFalse);
      expect(row.updatedAt.toUtc(), DateTime.utc(2026, 3));
    });

    test('a newer one does', () async {
      await discardAfterAnAcknowledgement();

      // Changed on another device since.
      await hydrate(
        _server(comment: 'Four', rating: 2, updatedAt: DateTime.utc(2026, 4)),
      );

      final row = (await rows()).single;
      expect(row.comment, 'Four');
      expect(row.rating, 2);
      expect(row.isDirty, isFalse);
    });

    test('a page read before it leaves the copy a row still waiting on an '
        'op goes back to', () async {
      await seedConfirmed();
      await repo.updateCollectionEntry(id: _kServerId, comment: 'Two');
      final commentOp = (await queue.getPendingEntries()).single;
      // A hydrate asks for its page before that update is acknowledged.
      final askedBefore = await repo.removalMark();
      await repo.reconcileFromServer(
        _server(comment: 'Two', updatedAt: DateTime.utc(2026, 3)).snapshot,
        completedSyncQueueId: commentOp.id,
      );
      await repo.updateCollectionEntry(id: _kServerId, rating: 7);
      final ratingOp = await parkNewest();
      await repo.updateCollectionEntry(id: _kServerId, favorite: true);
      final favoriteOp = await parkNewest();

      await repo.discardQueuedOp(favoriteOp.id);
      await repo.mergeFromServer([
        _server().snapshot,
      ], removalsSince: askedBefore);

      var row = (await rows()).single;
      expect(row.comment, 'Two', reason: 'the acknowledged copy, not the page');
      expect(row.rating, 7, reason: 'the op still queued');
      expect(row.favorite, isNull, reason: 'the discarded update is undone');
      expect(row.isDirty, isTrue);

      await repo.discardQueuedOp(ratingOp.id);

      row = (await rows()).single;
      expect(row.comment, 'Two');
      expect(row.rating, isNull);
      expect(row.isDirty, isFalse);
    });
  });

  group('a removal', () {
    test('brings back the entry as it was, play history and copies '
        'included', () async {
      final played = DateTime.utc(2026, 1, 15);
      final entry = f
          .server(rating: 8, comment: 'A favourite')
          .copyWith(
            playCount: 4,
            lastPlayed: played,
            favorite: true,
            playAgain: true,
          );
      final copies = [serverCopy('s1', note: 'Signed'), serverCopy('s2')];
      await f.hydrate(entry.withCopies(copies));
      final before = await rows();
      final copiesBefore = await f.allCopyRows();
      await repo.removeFromCollection(_kServerId);
      final removeOp = await parkNewest();
      expect(await repo.getCollection(), isEmpty);

      await repo.discardQueuedOp(removeOp.id);

      expect(await rows(), before);
      expect(await f.allCopyRows(), copiesBefore);
      final row = (await rows()).single;
      expect(row.playCount, 4);
      expect(row.lastPlayed?.toUtc(), played);
      expect(row.quantity, 2);
      expect(row.isDirty, isFalse);
      expect(await queue.getAllEntries(), isEmpty);
      expect(await repo.getCollection(), hasLength(1));
    });

    test('takes a later re-add and removal with it, and brings the entry '
        'back as the server has it', () async {
      await seedConfirmed();
      await repo.removeFromCollection(_kServerId);
      final removeOp = await parkNewest();
      await add();
      final readdOp = await parkNewest();
      await repo.removeFromCollection(_kServerId);

      await repo.discardQueuedOp(removeOp.id);

      final row = (await rows()).single;
      expect(row.deletedAt, isNull);
      expect(row.isDirty, isFalse);
      expect(row.isLocalOnly, isFalse);
      expect(await queue.getAllEntries(), isEmpty);
      expect(await repo.getCollection(), hasLength(1));

      // The re-add went with it.
      expect(await repo.discardQueuedOp(readdOp.id), isFalse);
    });

    test('takes a later re-add and update with it', () async {
      await seedConfirmed();
      await repo.removeFromCollection(_kServerId);
      final removeOp = await parkNewest();
      await add();
      await parkNewest();
      await repo.updateCollectionEntry(id: _kServerId, rating: 8);

      await repo.discardQueuedOp(removeOp.id);

      final row = (await rows()).single;
      expect(row.deletedAt, isNull);
      expect(row.isDirty, isFalse);
      expect(await queue.getAllEntries(), isEmpty);
    });

    test("after an update still queued, puts back the server's values "
        "under that update's", () async {
      await seedConfirmed(rating: 5);
      await repo.updateCollectionEntry(id: _kServerId, rating: 7);
      final ratingOp = await parkNewest();
      await repo.removeFromCollection(_kServerId);
      final removeOp = await parkNewest();
      await add();

      await repo.discardQueuedOp(removeOp.id);

      final row = (await rows()).single;
      expect(row.deletedAt, isNull);
      expect(row.quantity, 1, reason: 'the re-add went with the removal');
      expect(row.rating, 7);
      expect(row.isDirty, isTrue);
      expect(row.isLocalOnly, isFalse);
      expect(await copyIds(), ['$_kServerId-copy-1']);
      expect((await queue.getAllEntries()).map((e) => e.id), [ratingOp.id]);
    });

    test('refuses while a later op for the entry is being sent, changing '
        'nothing', () async {
      await seedConfirmed();
      await repo.removeFromCollection(_kServerId);
      final removeOp = await parkNewest();
      await add();
      final readdOp = (await queue.getOutstandingEntries()).last;
      expect(await queue.claim(readdOp.id), isTrue);
      final before = await rows();

      await expectLater(repo.discardQueuedOp(removeOp.id), throwsStateError);

      expect(await rows(), before);
      expect(await queue.getAllEntries(), hasLength(2));
    });
  });

  group('a removal of a copy', () {
    test("puts the server's copy back, unmarked", () async {
      await f.seedConfirmed(['s1', 's2']);
      final copiesBefore = await f.allCopyRows();
      final removal = await f.park(await f.removeCopy('s1'));
      expect(await f.beingRemoved(), {'s1'});

      expect(await repo.discardQueuedOp(removal.id), isTrue);

      expect(await f.allCopyRows(), copiesBefore);
      final row = await f.row();
      expect(row.quantity, 2);
      expect(row.isDirty, isFalse);
      expect(row.updatedAt.toUtc(), DateTime.utc(2026, 2));
    });

    test('still queued keeps its mark as it was set, when an edit queued '
        'after it is discarded', () async {
      await f.seedConfirmed(['s1', 's2']);
      await f.removeCopy('s1');
      final edit = await f.park(await f.update(rating: 9));
      final copiesBefore = await f.allCopyRows();
      clock.current = clock.current.add(const Duration(hours: 1));

      expect(await repo.discardQueuedOp(edit.id), isTrue);

      expect(await f.allCopyRows(), copiesBefore);
      expect(await f.beingRemoved(), {'s1'});
      final row = await f.row();
      expect(row.rating, isNull);
      expect(row.quantity, 1);
      expect(row.isDirty, isTrue);
    });
  });

  group('a copy the server confirmed an edit of (#1134)', () {
    final edited = serverCopy('s1', note: 'Signed by the designer');

    test('keeps the edit when a change queued for its entry is '
        'discarded', () async {
      await f.seedConfirmed(['s1', 's2']);
      final edit = await f.park(await f.update(rating: 9));
      await repo.writeOwnedCopy(_kServerId, edited);

      expect(await repo.discardQueuedOp(edit.id), isTrue);

      final row = await f.row();
      expect(row.rating, isNull);
      expect(row.isDirty, isFalse);
      final copies = await f.copyRows();
      expect(copies.map((copy) => copy.id), ['s1', 's2']);
      expect(copies.first.note, 'Signed by the designer');
    });

    test('keeps it too when another change stays queued', () async {
      await f.seedConfirmed(['s1', 's2']);
      final edit = await f.park(await f.update(rating: 9));
      await f.removeCopy('s2');
      await repo.writeOwnedCopy(_kServerId, edited);

      expect(await repo.discardQueuedOp(edit.id), isTrue);

      final row = await f.row();
      expect(row.rating, isNull);
      expect(row.isDirty, isTrue);
      expect(await f.beingRemoved(), {'s2'});
      expect((await f.copyRows()).first.note, 'Signed by the designer');
    });
  });

  group('an op a clean row does not show', () {
    /// An edit left stuck by a removal the server confirmed, which purged the
    /// row, under the entry a read stored clean since: added again on another
    /// device.
    Future<SyncQueueEntry> stuckUnderACleanRow() async {
      await f.seedConfirmed(['s1']);
      final stuck = await f.park(await f.update(rating: 4));
      final removal = await f.removeEntry();
      // Nothing queued acquires the entry, so the confirmed removal purges
      // it, and leaves the stuck edit behind.
      await f.ack(removal, f.removed());
      expect(await f.rows(), isEmpty);
      await seedPlatformGame(db, readableBy: _kUserId);
      await f.hydrate(
        f.owning(['s7'], rating: 2, updatedAt: DateTime.utc(2026, 9)),
      );
      expect((await f.row()).isDirty, isFalse);
      return stuck;
    }

    test('leaves the row exactly as it is, and moves no mark', () async {
      final stuck = await stuckUnderACleanRow();
      final before = await f.rows();
      final copiesBefore = await f.allCopyRows();
      final mark = await repo.removalMark();
      clock.current = clock.current.add(const Duration(hours: 1));

      expect(await repo.discardQueuedOp(stuck.id), isTrue);

      expect(await f.rows(), before);
      expect(await f.allCopyRows(), copiesBefore);
      expect(await repo.removalMark(), mark);
      expect(await f.outstandingIds(), isEmpty);
    });

    test('goes alone once the first change to the row has put it behind the '
        'copy, and leaves the row exactly as it is', () async {
      final stuck = await stuckUnderACleanRow();
      final later = await f.update(comment: 'New');
      final before = await f.rows();
      final copiesBefore = await f.allCopyRows();
      clock.current = clock.current.add(const Duration(hours: 1));

      expect(await repo.discardQueuedOp(stuck.id), isTrue);

      expect(await f.rows(), before);
      expect(await f.allCopyRows(), copiesBefore);
      expect(before.single.rating, 2, reason: 'the stuck edit never showed');
      expect(await f.outstandingIds(), [later.id]);
    });
  });

  group('a removal this device confirmed, under an add still queued', () {
    test('goes back to the entry a later read found owned again, when the '
        'add is discarded', () async {
      await f.seedConfirmed(['s1']);
      final add = await f.addCopy();
      final removal = await f.removeEntry();
      await repo.confirmRemoved(_kServerId, completedSyncQueueId: removal.id);
      expect((await f.row()).deletedAt, isNotNull);
      expect((await f.row()).isLocalOnly, isTrue);
      // Added again on another device, at a time this device's clock puts
      // before the removal. The add still going out keeps the read out.
      await f.hydrate(f.owning(['s7'], updatedAt: DateTime.utc(2026, 9)));
      expect((await f.row()).deletedAt, isNotNull);
      await f.park(add);

      expect(await repo.discardQueuedOp(add.id), isTrue);

      final row = await f.row();
      expect(row.deletedAt, isNull);
      expect(row.isDirty, isFalse);
      expect(row.isLocalOnly, isFalse);
      expect(await f.owned(), {'s7'});
    });
  });

  group("a row that recorded no copy of the server's (#548)", () {
    test('is left clean and older than any copy, for the next full read to '
        'write over', () async {
      await seedConfirmed(rating: 5);
      await repo.updateCollectionEntry(id: _kServerId, rating: 9);
      final updateOp = await parkNewest();
      await unrecorded();
      final mark = await repo.removalMark();

      expect(await repo.discardQueuedOp(updateOp.id), isTrue);

      var row = (await rows()).single;
      expect(row.rating, 9, reason: 'nothing stored says what it was');
      expect(row.isDirty, isFalse);
      expect(row.isLocalOnly, isFalse);
      expect(row.updatedAt.toUtc(), DateTime.utc(1970));
      expect(row.serverCopy, isNull);
      expect(
        await repo.removalMark(),
        greaterThan(mark),
        reason: 'so the next read is a full one',
      );
      expect(await queue.getAllEntries(), isEmpty);

      await hydrate(_server(rating: 5));

      row = (await rows()).single;
      expect(row.rating, 5);
      expect(row.updatedAt.toUtc(), DateTime.utc(2026, 2));
    });

    test('keeps its values while another op is queued for it, and moves no '
        'mark', () async {
      await seedConfirmed(rating: 5);
      await repo.updateCollectionEntry(id: _kServerId, rating: 9);
      final ratingOp = await parkNewest();
      await repo.updateCollectionEntry(id: _kServerId, comment: 'Three');
      final commentOp = (await queue.getOutstandingEntries()).last;
      await unrecorded();
      final mark = await repo.removalMark();
      final before = await rows();

      expect(await repo.discardQueuedOp(ratingOp.id), isTrue);

      expect(await rows(), before);
      expect(before.single.rating, 9);
      expect(await repo.removalMark(), mark);
      expect((await queue.getAllEntries()).map((e) => e.id), [commentOp.id]);

      // A read is recorded on it, as on any row waiting on an op, and the
      // last change discarded goes back to that.
      await hydrate(_server(rating: 5));
      await queue.park(commentOp.id, error: 'rejected: 400');
      expect(await repo.discardQueuedOp(commentOp.id), isTrue);

      final row = (await rows()).single;
      expect(row.rating, 5);
      expect(row.comment, isNull);
      expect(row.isDirty, isFalse);
      expect(await repo.removalMark(), mark);
    });

    test("with a copy that won't decode falls back the same way, and "
        'neither the discard nor a merge throws', () async {
      await seedConfirmed(rating: 5);
      await repo.updateCollectionEntry(id: _kServerId, rating: 9);
      final ratingOp = await parkNewest();
      await repo.updateCollectionEntry(id: _kServerId, comment: 'Three');
      final commentOp = await parkNewest();
      // As a newer build might leave it.
      const unreadable = '{"entry": {"medium": "Hologram"}, "copies": 7}';
      await db
          .update(db.gameCollectionsTable)
          .write(
            const GameCollectionsTableCompanion(serverCopy: Value(unreadable)),
          );

      await hydrate(_server(rating: 5));

      expect((await rows()).single.serverCopy, unreadable);

      expect(await repo.discardQueuedOp(ratingOp.id), isTrue);

      var row = (await rows()).single;
      expect(row.rating, 9, reason: 'nothing readable says what it was');
      expect(row.comment, 'Three');
      expect(row.isDirty, isTrue);
      expect(row.serverCopy, unreadable);

      final mark = await repo.removalMark();
      expect(await repo.discardQueuedOp(commentOp.id), isTrue);

      row = (await rows()).single;
      expect(row.isDirty, isFalse);
      expect(row.updatedAt.toUtc(), DateTime.utc(1970));
      expect(row.serverCopy, isNull);
      expect(await repo.removalMark(), greaterThan(mark));

      await hydrate(_server(rating: 5));

      expect((await rows()).single.rating, 5);
    });

    // A re-add keeps the play history and the opinions of the tombstone it
    // brings back. With no copy recorded under the row's id, a discard
    // replays the ops still queued over the row's own values that none of
    // them sets.
    test('keeps what a re-add kept from its tombstone when a copy added '
        'since is discarded', () async {
      await f.seedConfirmed(['s1'], rating: 5);
      await db
          .update(db.gameCollectionsTable)
          .write(
            GameCollectionsTableCompanion(
              comment: const Value('Kept'),
              playCount: const Value(12),
              favorite: const Value(true),
              playAgain: const Value(false),
              lastPlayed: Value(DateTime.utc(2026, 3)),
            ),
          );
      await f.park(await f.removeEntry());
      await unrecorded();
      await f.add();
      final copyAdd = await f.park(await f.addCopy());

      expect(await repo.discardQueuedOp(copyAdd.id), isTrue);

      final row = await f.row();
      expect((row.deletedAt, row.isLocalOnly, row.quantity), (null, true, 1));
      expect(
        (
          row.rating,
          row.comment,
          row.playCount,
          row.favorite,
          row.playAgain,
          row.lastPlayed?.toUtc(),
        ),
        (5, 'Kept', 12, true, false, DateTime.utc(2026, 3)),
      );
    });

    test('a read recorded on it leaves out the ops the op delivered last '
        'moved past', () async {
      await f.seedConfirmed(['s1', 's2']);
      final stuck = await f.park(await f.removeCopy('s1'));
      final edit = await f.update(rating: 5);
      // The stuck removal never reached the server, and the answer moved
      // past it.
      await f.ack(edit, f.owning(['s1', 's2'], rating: 5));
      await unrecorded();
      final later = await f.park(await f.update(comment: 'Later'));
      final read = f.owning(
        ['s1', 's2'],
        rating: 5,
        updatedAt: DateTime.utc(2026, 4),
      );
      await f.hydrate(read);

      expect(await repo.discardQueuedOp(later.id), isTrue);

      expect(await f.owned(), {'s1', 's2'}, reason: 'the removal never showed');
      expect(await f.beingRemoved(), isEmpty);
      final row = await f.row();
      expect((row.rating, row.comment, row.isDirty), (5, null, true));
      expect(await f.outstandingIds(), [stuck.id]);
    });
  });

  group('titleOf()', () {
    test("names the entry's game, a removed entry included", () async {
      await seedConfirmed();
      expect(await repo.titleOf(_kServerId), 'Test Game');

      await repo.removeFromCollection(_kServerId);

      expect(await repo.titleOf(_kServerId), 'Test Game');
    });

    test("is null for an unknown id or another user's entry", () async {
      await seedConfirmed();
      final other = GameCollectionRepositoryImpl(
        db: db,
        syncQueue: queue,
        currentUserId: 'user-other',
        clock: FixedClockService(DateTime.utc(2026, 10, 17, 12)),
      );

      expect(await repo.titleOf('nonexistent'), isNull);
      expect(await other.titleOf(_kServerId), isNull);
    });
  });

  // Another instance over this database, such as another browser tab, writes
  // the row back from the copy it recorded. Nothing is left for a read here
  // to restore, so no mark moves, here or there.
  group("another instance's discard", () {
    late GameCollectionRepositoryImpl otherTab;

    setUp(() {
      otherTab = GameCollectionRepositoryImpl(
        db: db,
        syncQueue: queue,
        currentUserId: _kUserId,
        clock: FixedClockService(DateTime.utc(2026, 10, 17, 12)),
      );
    });

    test('is seen at once, and moves no mark here', () async {
      await seedConfirmed(rating: 5);
      final before = await repo.removalMark();
      final beforeThere = await otherTab.removalMark();
      await otherTab.updateCollectionEntry(id: _kServerId, rating: 9);
      final updateOp = await parkNewest();
      expect((await repo.getCollection()).single.rating, 9);

      expect(await otherTab.discardQueuedOp(updateOp.id), isTrue);

      final entry = (await repo.getCollection()).single;
      expect(entry.rating, 5);
      expect(entry.isDirty, isFalse);
      expect(await repo.removalMark(), before);
      expect(await otherTab.removalMark(), beforeThere);
    });

    test('of a change made here goes back to the copy this one '
        'recorded', () async {
      await seedConfirmed(rating: 5);
      await repo.updateCollectionEntry(id: _kServerId, rating: 9);
      final updateOp = await parkNewest();

      expect(await otherTab.discardQueuedOp(updateOp.id), isTrue);

      expect((await rows()).single.rating, 5);
      expect((await rows()).single.isDirty, isFalse);
    });

    /// Has [otherTab] edit the entry, the server refuse it, and the user
    /// discard it there, on a row that recorded no copy of the server's.
    Future<void> discardThere() async {
      await otherTab.updateCollectionEntry(id: _kServerId, rating: 9);
      final updateOp = await parkNewest();
      await unrecorded();
      expect(await otherTab.discardQueuedOp(updateOp.id), isTrue);
      expect((await rows()).single.updatedAt.toUtc(), DateTime.utc(1970));
    }

    // That tab may close before its own next read, which would be of
    // everything.
    test('that had no copy to go by moves the mark here once, at its next '
        'read', () async {
      await seedConfirmed(rating: 5);
      final before = await repo.removalMark();

      await discardThere();
      final first = await repo.removalMark();
      final second = await repo.removalMark();

      expect(first, greaterThan(before));
      expect(second, first);
    });

    test('that had no copy to go by moves it again after a merge here wrote '
        'the row', () async {
      await seedConfirmed(rating: 5);
      await discardThere();
      await hydrate(_server(rating: 5));
      expect((await rows()).single.rating, 5);
      final rewritten = await repo.removalMark();

      await discardThere();

      expect(await repo.removalMark(), greaterThan(rewritten));
    });
  });

  group('changes nothing', () {
    test('for an op that is no longer stuck, such as one another tab '
        'retried', () async {
      await add();
      final addOp = await parkNewest();
      await queue.retry(addOp.id);
      final before = await rows();

      expect(await repo.discardQueuedOp(addOp.id), isFalse);

      expect(await rows(), before);
      expect((await queue.getAllEntries()).single.id, addOp.id);
    });

    test('for an id that is gone or completed', () async {
      await seedConfirmed();
      await add();
      final addOp = (await queue.getOutstandingEntries()).single;
      await queue.markCompleted(addOp.id);
      final before = await rows();

      await repo.discardQueuedOp(addOp.id);
      await repo.discardQueuedOp('nonexistent');

      expect(await rows(), before);
      expect((await queue.getAllEntries()).single.id, addOp.id);
    });

    test("for a household op, which is not this repository's", () async {
      final household = await queue.enqueue(
        const CreateHouseholdOperation(localId: 'hh-1', name: 'Smiths'),
      );

      await expectLater(
        repo.discardQueuedOp(household.id),
        throwsArgumentError,
      );

      expect((await queue.getAllEntries()).single.id, household.id);
    });
  });

  group('copies (#1134)', () {
    Future<Set<String>> watched() async => {
      for (final copy in await repo.watchCopies(_kServerId).first) copy.id,
    };

    group('a copy add', () {
      test('goes with its local copy and the removal queued against it, and '
          'nothing else', () async {
        await f.seedConfirmed(['s1']);
        final add = await f.park(await f.addCopy());
        final edit = await f.update(rating: 7);
        await f.removeCopy(f.copyIdOf(add));
        final otherAdd = await f.addCopy();

        expect(await repo.discardQueuedOp(add.id), isTrue);

        expect(await f.outstandingIds(), [edit.id, otherAdd.id]);
        expect((await f.copyRows()).map((copy) => copy.id).toSet(), {
          's1',
          f.copyIdOf(otherAdd),
        });
        final row = await f.row();
        expect(row.quantity, 2);
        expect(row.rating, 7);
        expect(row.deletedAt, isNull);
        expect(row.isDirty, isTrue);
      });

      test('takes its copy off the quantity, and the next hydrate brings '
          "back the server's copies", () async {
        await f.seedConfirmed(['s1']);
        final add = await f.park(await f.addCopy());
        expect((await f.row()).quantity, 2);

        await repo.discardQueuedOp(add.id);

        final row = await f.row();
        expect(row.quantity, 1);
        expect(row.isDirty, isFalse);
        expect(await f.owned(), {'s1'});
        expect(await queue.getAllEntries(), isEmpty);

        // Changed on another device meanwhile.
        await f.hydrate(f.owning(['s1', 's2']));

        expect((await f.row()).quantity, 2);
        expect(await f.owned(), {'s1', 's2'});
      });

      test('leaves the quantity when an acknowledgement had already left '
          'its copy out', () async {
        await f.seedConfirmed(['s1']);
        final add = await f.exhaust(await f.addCopy());
        final edit = await f.update(rating: 7);
        await f.ack(edit, f.owning(['s1'], rating: 7));
        expect((await f.row()).quantity, 1);

        expect(await repo.discardQueuedOp(add.id), isTrue);

        expect((await f.row()).quantity, 1);
        expect(await f.owned(), {'s1'});
      });

      test('leaves the quantity when the removal queued against its copy '
          'had taken it off', () async {
        await f.seedConfirmed(['s1']);
        final add = await f.park(await f.addCopy());
        await f.removeCopy(f.copyIdOf(add));
        expect((await f.row()).quantity, 1);

        await repo.discardQueuedOp(add.id);

        final row = await f.row();
        expect(row.quantity, 1);
        expect(row.isDirty, isFalse);
        expect((await f.allCopyRows()).map((copy) => copy.id), ['s1']);
        expect(await queue.getAllEntries(), isEmpty);
      });

      test('that leaves the entry no owned copy leaves it removed, as the '
          'removals still queued for its other copies will', () async {
        await f.seedConfirmed(['s1']);
        final add = await f.park(await f.addCopy());
        final removal = await f.removeCopy('s1');
        expect((await f.row()).deletedAt, isNull, reason: 'one copy left');

        await repo.discardQueuedOp(add.id);

        var row = await f.row();
        expect(row.deletedAt, isNotNull);
        expect(row.quantity, 0);
        expect(row.isDirty, isTrue);
        expect(row.isLocalOnly, isFalse);
        expect(await f.beingRemoved(), {'s1'});
        expect(await f.outstandingIds(), [removal.id]);
        expect(await repo.getCollection(), isEmpty);

        // And discarding that removal in its turn brings it back whole.
        await f.park(removal);
        await repo.discardQueuedOp(removal.id);

        row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 1);
        expect(row.isDirty, isFalse);
        expect(await f.owned(), {'s1'});
      });

      test('that alone held an entry removed on another device takes the '
          'entry with it, and leaves an edit queued after it to be '
          'sent', () async {
        await f.seedConfirmed(['s1']);
        final edit = await f.update(comment: 'Edited');
        final add = await f.addCopy();
        await f.ack(edit, f.removed());
        final later = await f.update(rating: 4);
        await f.park(add);
        // Until then the refused add has a game to be listed under.
        expect((await f.row()).isLocalOnly, isTrue);
        expect(await repo.titleOf(_kServerId), 'Test Game');

        expect(await repo.discardQueuedOp(add.id), isTrue);

        expect(await f.rows(), isEmpty, reason: 'nothing would acquire it');
        expect(await f.allCopyRows(), isEmpty);
        expect(await platformGameRecords(db, _kUserId), isEmpty);
        expect(await f.outstandingIds(), [later.id]);

        // The edit finds the entry removed on the server, and settles.
        await f.ack(later, f.removed());

        expect(await f.rows(), isEmpty);
        expect(await f.outstandingIds(), isEmpty);
      });

      test('on an entry the queue created leaves it removed while the add '
          'that creates it is queued', () async {
        final local = await f.add(quantity: 2);
        final [entryAdd, copyAdd] = await queue.getOutstandingEntries();
        final removal = await f.removeCopy(
          f.copyIdOf(entryAdd),
          from: local.id,
        );
        await f.park(copyAdd);

        await repo.discardQueuedOp(copyAdd.id);

        final row = await f.row();
        expect(row.deletedAt, isNotNull);
        expect(row.quantity, 0);
        expect(row.isLocalOnly, isTrue);
        expect(await f.outstandingIds(), [entryAdd.id, removal.id]);
      });

      test('never deletes an entry that an entry add still queued '
          'creates', () async {
        final local = await f.add(quantity: 2);
        final [entryAdd, copyAdd] = await queue.getOutstandingEntries();
        // A state no write here leaves: the entry add's own copy is not
        // stored, so the copy add's is the only one the entry holds.
        await (db.delete(
          db.collectionCopiesTable,
        )..where((t) => t.id.equals(f.copyIdOf(entryAdd)))).go();
        await db
            .update(db.gameCollectionsTable)
            .write(const GameCollectionsTableCompanion(quantity: Value(1)));
        await f.park(copyAdd);

        expect(await repo.discardQueuedOp(copyAdd.id), isTrue);

        expect((await f.row()).id, local.id);
        expect(await f.outstandingIds(), [entryAdd.id]);
      });

      test('is refused while a removal of its copy is being sent, changing '
          'nothing', () async {
        await f.seedConfirmed(['s1']);
        final add = await f.park(await f.addCopy());
        final removal = await f.removeCopy(f.copyIdOf(add));
        expect(await queue.claim(removal.id), isTrue);
        final rows = await f.rows();
        final copies = await f.allCopyRows();

        await expectLater(repo.discardQueuedOp(add.id), throwsStateError);

        expect(await f.rows(), rows);
        expect(await f.allCopyRows(), copies);
        expect(await f.outstandingIds(), [add.id, removal.id]);
      });

      test('goes alone while another op for the entry is being sent', () async {
        await f.seedConfirmed(['s1']);
        final add = await f.park(await f.addCopy());
        final edit = await f.update(rating: 7);
        expect(await queue.claim(edit.id), isTrue);

        expect(await repo.discardQueuedOp(add.id), isTrue);

        expect(await f.outstandingIds(), [edit.id]);
        expect(await f.owned(), {'s1'});
      });
    });

    group('a copy removal that left the entry its other copies', () {
      test('is dropped alone: the copy is owned and counted again', () async {
        await f.seedConfirmed(['s1', 's2']);
        final removal = await f.park(await f.removeCopy('s1'));
        final edit = await f.update(rating: 7);
        expect((await f.row()).quantity, 1);
        expect(await watched(), {'s2'});

        expect(await repo.discardQueuedOp(removal.id), isTrue);

        final row = await f.row();
        expect(row.quantity, 2);
        expect(row.isDirty, isTrue, reason: 'the edit is still queued');
        expect(await watched(), {'s1', 's2'});
        expect(await f.outstandingIds(), [edit.id]);
      });

      test('with nothing else queued leaves the row clean for the next '
          'hydrate', () async {
        await f.seedConfirmed(['s1', 's2']);
        final removal = await f.park(await f.removeCopy('s1'));

        await repo.discardQueuedOp(removal.id);

        expect((await f.row()).isDirty, isFalse);
        expect((await f.row()).quantity, 2);

        // Removed on another device meanwhile.
        await f.hydrate(f.owning(['s2']));

        expect((await f.row()).quantity, 1);
        expect(await f.owned(), {'s2'});
      });

      test('goes while a later op for the entry is being sent', () async {
        await f.seedConfirmed(['s1', 's2']);
        final removal = await f.park(await f.removeCopy('s1'));
        final edit = await f.update(rating: 7);
        expect(await queue.claim(edit.id), isTrue);

        expect(await repo.discardQueuedOp(removal.id), isTrue);

        expect(await f.owned(), {'s1', 's2'});
      });

      test('under an entry removal queued since, gives the copy back to the '
          'entry, which stays removed until that removal goes '
          'too', () async {
        await f.seedConfirmed(['s1', 's2']);
        final removal = await f.park(await f.removeCopy('s1'));
        final entryRemoval = await f.park(await f.removeEntry());
        expect((await f.row()).quantity, 1);
        expect(await f.beingRemoved(), {'s1'}, reason: 'its own mark only');

        await repo.discardQueuedOp(removal.id);

        var row = await f.row();
        expect(row.deletedAt, isNotNull);
        expect(row.quantity, 2);
        expect(await f.beingRemoved(), isEmpty);
        expect(await watched(), isEmpty, reason: 'a removed entry shows none');

        await repo.discardQueuedOp(entryRemoval.id);

        row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 2);
        expect(row.isDirty, isFalse);
        expect(await f.owned(), {'s1', 's2'});
      });

      test('brings back an entry the removals of its other copies emptied '
          'since', () async {
        await f.seedConfirmed(['s1', 's2']);
        final first = await f.park(await f.removeCopy('s1'));
        final second = await f.removeCopy('s2');
        expect((await f.row()).deletedAt, isNotNull);

        await repo.discardQueuedOp(first.id);

        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 1);
        expect(await f.owned(), {'s1'});
        expect(await f.beingRemoved(), {'s2'});
        expect(await f.outstandingIds(), [second.id]);
      });

      test('of a copy the entry owns again, since an acknowledgement left '
          'the stuck removal out, counts nothing twice', () async {
        await f.seedConfirmed(['s1', 's2']);
        final removal = await f.exhaust(await f.removeCopy('s1'));
        final edit = await f.update(rating: 7);
        await f.ack(edit, f.owning(['s1', 's2'], rating: 7));
        expect((await f.row()).quantity, 2);

        await repo.discardQueuedOp(removal.id);

        final row = await f.row();
        expect(row.quantity, 2);
        expect(row.isDirty, isFalse);
        expect(await f.owned(), {'s1', 's2'});
      });

      test(
        'of a copy the server no longer holds counts nothing back',
        () async {
          await f.seedConfirmed(['s1', 's2']);
          final edit = await f.update(rating: 7);
          final removal = await f.removeCopy('s1');
          // Removed on another device too.
          await f.ack(edit, f.owning(['s2'], rating: 7));
          await f.park(removal);

          await repo.discardQueuedOp(removal.id);

          expect((await f.row()).quantity, 1);
          expect(await f.owned(), {'s2'});
        },
      );
    });

    group('a copy removal that took the last copy', () {
      test('brings the entry back with its copy', () async {
        await f.seedConfirmed(['s1']);
        final removal = await f.park(await f.removeCopy('s1'));
        expect((await f.row()).quantity, 0);

        expect(await repo.discardQueuedOp(removal.id), isTrue);

        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 1, reason: 'never a live entry of none');
        expect(row.isDirty, isFalse);
        expect(row.isLocalOnly, isFalse);
        expect(await watched(), {'s1'});
        expect(await repo.getCollection(), hasLength(1));
      });

      test('leaves a re-add made since and what was done to it, on the entry '
          'the server still holds', () async {
        await f.seedConfirmed(['s1']);
        final removal = await f.park(await f.removeCopy('s1'));
        await f.add(quantity: 2);
        await f.update(rating: 3);
        final readd = await queue.getOutstandingEntries();
        expect(readd, hasLength(4));
        final [_, entryAdd, copyAdd, _] = readd;
        expect(await f.owned(), {f.copyIdOf(entryAdd), f.copyIdOf(copyAdd)});

        expect(await repo.discardQueuedOp(removal.id), isTrue);

        expect(await f.outstandingIds(), readd.skip(1).map((op) => op.id));
        // The removal never reached the server, which still holds s1, and
        // an entry add makes no copy on an entry it finds owned.
        var row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.isLocalOnly, isFalse);
        expect(row.quantity, 2);
        expect(row.rating, 3);
        expect(await f.owned(), {'s1', f.copyIdOf(copyAdd)});

        // Which is what that add's answer says in its turn.
        await f.ackAdd(entryAdd, f.owning(['s1']), made: null);

        row = await f.row();
        expect(row.quantity, 2);
        expect(row.rating, 3);
        expect(await f.owned(), {'s1', f.copyIdOf(copyAdd)});
      });

      test('goes while a later op for the entry is being sent, which it '
          'leaves', () async {
        await f.seedConfirmed(['s1']);
        final removal = await f.park(await f.removeCopy('s1'));
        await f.add();
        final readd = (await queue.getOutstandingEntries()).last;
        expect(await queue.claim(readd.id), isTrue);

        expect(await repo.discardQueuedOp(removal.id), isTrue);

        expect(await f.outstandingIds(), [readd.id]);
        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 1);
        expect(row.isDirty, isTrue);
        // The server still holds s1, and the re-add makes no copy there.
        expect(row.isLocalOnly, isFalse);
        expect(await f.owned(), {'s1'});
      });
    });

    group('an entry removal', () {
      test('brings the copies back with the entry', () async {
        await f.seedConfirmed(['s1', 's2']);
        final removal = await f.park(await f.removeEntry());
        expect(await watched(), isEmpty);

        await repo.discardQueuedOp(removal.id);

        expect((await f.row()).quantity, 2);
        expect(await watched(), {'s1', 's2'});
      });

      test('brings the copies back with the entry, whatever the ops deleted '
          'with it had left of its count', () async {
        await f.seedConfirmed(['s1', 's2']);
        final removal = await f.park(await f.removeEntry());
        await f.add();
        final readd = (await queue.getOutstandingEntries()).last;
        // The re-add's only copy is removed again: an entry of none.
        await f.removeCopy(f.copyIdOf(readd));
        expect((await f.row()).quantity, 0);

        await repo.discardQueuedOp(removal.id);

        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 2);
        expect(row.isDirty, isFalse);
        expect(await f.owned(), {'s1', 's2'});
        expect(await f.allCopyRows(), hasLength(2));
        expect(await queue.getAllEntries(), isEmpty);
      });

      test('leaves a copy marked whose own removal is still queued', () async {
        await f.seedConfirmed(['s1', 's2']);
        final copyRemoval = await f.removeCopy('s1');
        final removal = await f.park(await f.removeEntry());

        await repo.discardQueuedOp(removal.id);

        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 1);
        expect(row.isDirty, isTrue);
        expect(await f.owned(), {'s2'});
        expect(await f.beingRemoved(), {'s1'});
        expect(await f.outstandingIds(), [copyRemoval.id]);
      });
    });

    group('an entry add', () {
      test('goes with every copy it and the adds behind it made', () async {
        await f.add(quantity: 3);
        final entryAdd = (await queue.getOutstandingEntries()).first;
        await f.park(entryAdd);

        expect(await repo.discardQueuedOp(entryAdd.id), isTrue);

        expect(await f.rows(), isEmpty);
        expect(await f.allCopyRows(), isEmpty);
        expect(await queue.getAllEntries(), isEmpty);
      });

      test('of a re-add over a removal still queued goes back to that '
          'removal, without the copies it made', () async {
        await f.seedConfirmed(['s1']);
        final removal = await f.removeEntry();
        await f.add(quantity: 2);
        final readd = (await queue.getOutstandingEntries())[1];
        await f.park(readd);

        await repo.discardQueuedOp(readd.id);

        final row = await f.row();
        expect(row.deletedAt, isNotNull);
        expect(row.quantity, 1, reason: 'the copy the removal will take');
        expect(row.isLocalOnly, isFalse);
        expect(row.isDirty, isTrue);
        // Kept under the tombstone, for a discard of the removal.
        expect(await f.owned(), {'s1'});
        expect(await f.allCopyRows(), hasLength(1));
        expect(await watched(), isEmpty);
        expect(await f.outstandingIds(), [removal.id]);
      });

      test('of a re-add over the removal of the last copy goes back to that '
          'removal', () async {
        await f.seedConfirmed(['s1']);
        final removal = await f.removeCopy('s1');
        await f.add();
        final readd = await f.park((await queue.getOutstandingEntries()).last);

        await repo.discardQueuedOp(readd.id);

        var row = await f.row();
        expect(row.deletedAt, isNotNull);
        expect(row.quantity, 0);
        expect(row.isLocalOnly, isFalse);
        expect(await f.outstandingIds(), [removal.id]);

        // And that removal, discarded, brings the entry back.
        await f.park(removal);
        await repo.discardQueuedOp(removal.id);

        row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 1);
      });
    });

    group('a discard goes by the row and the queue as they stand', () {
      /// The entry add among the ops still queued.
      Future<SyncQueueEntry> entryAdd() async =>
          (await queue.getOutstandingEntries()).firstWhere(
            (queued) => queued.operation is AddToCollectionOperation,
          );

      test('a removal that no longer took the last copy goes alone: a later '
          'removal and a later add stay queued', () async {
        await f.seedConfirmed(['s1']);
        final edit = await f.update(rating: 5);
        final stuck = await f.removeCopy('s1');
        expect((await f.row()).deletedAt, isNotNull, reason: 'its last here');
        // Another device had added two copies: the entry outlives s1.
        await f.ack(edit, f.owning(['s1', 's2', 's3'], rating: 5));
        final wanted = await f.removeCopy('s2');
        final add = await f.addCopy();
        await f.park(stuck);

        expect(await repo.discardQueuedOp(stuck.id), isTrue);

        expect(await f.outstandingIds(), [wanted.id, add.id]);
        expect(await f.owned(), {'s1', 's3', f.copyIdOf(add)});
        expect(await f.beingRemoved(), {'s2'});
        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 3);
        expect(row.isDirty, isTrue);
      });

      test('a removal that no longer took the last copy leaves an entry '
          'removal queued since, and the entry removed', () async {
        await f.seedConfirmed(['s1']);
        final edit = await f.update(rating: 5);
        final stuck = await f.removeCopy('s1');
        await f.ack(edit, f.owning(['s1', 's2'], rating: 5));
        final entryRemoval = await f.removeEntry();
        await f.park(stuck);

        expect(await repo.discardQueuedOp(stuck.id), isTrue);

        expect(await f.outstandingIds(), [entryRemoval.id]);
        final row = await f.row();
        expect(row.deletedAt, isNotNull);
        expect(row.quantity, 2, reason: 'what that removal will bring back');
        expect(await f.owned(), {'s1', 's2'});
        expect(await watched(), isEmpty);
      });

      test('a removal that no longer took the last copy leaves an edit '
          'queued since', () async {
        await f.seedConfirmed(['s1']);
        final edit = await f.update(rating: 5);
        final stuck = await f.removeCopy('s1');
        await f.ack(edit, f.owning(['s1', 's2'], rating: 5));
        final later = await f.update(rating: 9);
        await f.park(stuck);

        expect(await repo.discardQueuedOp(stuck.id), isTrue);

        expect(await f.outstandingIds(), [later.id]);
        final row = await f.row();
        expect(row.rating, 9);
        expect(row.quantity, 2);
        expect(await f.owned(), {'s1', 's2'});
      });

      test('a removal that no longer took the last copy leaves a copy add '
          'queued right after it', () async {
        await f.seedConfirmed(['s1']);
        final edit = await f.update(rating: 5);
        final stuck = await f.removeCopy('s1');
        await f.ack(edit, f.owning(['s1', 's2'], rating: 5));
        final add = await f.addCopy();
        await f.park(stuck);

        expect(await repo.discardQueuedOp(stuck.id), isTrue);

        expect(await f.outstandingIds(), [add.id]);
        expect(await f.owned(), {'s1', 's2', f.copyIdOf(add)});
        expect((await f.row()).quantity, 3);
      });

      group('a removal that emptied the entry in a replay, under a copy '
          'add that acquired it again', () {
        late SyncQueueEntry stuck;
        late SyncQueueEntry add;

        setUp(() async {
          await f.seedConfirmed(['s1', 's2']);
          final edit = await f.update(rating: 5);
          stuck = await f.removeCopy('s1');
          add = await f.addCopy();
          // s2 was removed on another device: the replay removes the entry
          // with s1, and the add brings it back with its own copy alone.
          await f.ack(edit, f.owning(['s1'], rating: 5));
          expect((await f.row()).isLocalOnly, isTrue);
          expect(await f.owned(), {f.copyIdOf(add)});
          await f.park(stuck);
        });

        test('goes alone, and the entry has the copy the removal no longer '
            "takes, with the add's", () async {
          expect(await repo.discardQueuedOp(stuck.id), isTrue);

          expect(await f.outstandingIds(), [add.id]);
          var row = await f.row();
          expect(row.deletedAt, isNull);
          expect(row.quantity, 2);
          expect(row.isLocalOnly, isFalse, reason: 'the server holds s1');
          expect(await f.owned(), {'s1', f.copyIdOf(add)});

          await f.ackAdd(add, f.owning(['s1', 'sA'], rating: 5), made: 'sA');

          row = await f.row();
          expect(row.quantity, 2);
          expect(row.isDirty, isFalse);
          expect(row.isLocalOnly, isFalse);
          expect(await f.owned(), {'s1', 'sA'});
        });

        test('and the add discarded after it leaves the entry as the server '
            'has it, and moves no mark', () async {
          await repo.discardQueuedOp(stuck.id);
          await f.park(add);
          final mark = await repo.removalMark();

          expect(await repo.discardQueuedOp(add.id), isTrue);

          final row = await f.row();
          expect(row.deletedAt, isNull);
          expect(row.quantity, 1);
          expect(row.rating, 5);
          expect(row.isDirty, isFalse);
          expect(row.isLocalOnly, isFalse);
          expect(await f.owned(), {'s1'});
          expect(await repo.removalMark(), mark);
        });
      });

      test('a copy removal leaves the entry removed while an entry removal '
          'is queued after it, though a replay left it counting '
          'none', () async {
        await f.seedConfirmed(['s1', 's2']);
        final edit = await f.update(rating: 5);
        final stuck = await f.removeCopy('s1');
        final entryRemoval = await f.removeEntry();
        // s2 was removed on another device, so the replay finds s1 the last.
        await f.ack(edit, f.owning(['s1'], rating: 5));
        expect((await f.row()).quantity, 0);
        await f.park(stuck);

        expect(await repo.discardQueuedOp(stuck.id), isTrue);

        final row = await f.row();
        expect(row.deletedAt, isNotNull, reason: 'its removal is queued');
        expect(row.quantity, 1);
        expect(await f.beingRemoved(), isEmpty);
        expect(await f.owned(), {'s1'});
        expect(await watched(), isEmpty);
        expect(await f.outstandingIds(), [entryRemoval.id]);
        expect(await repo.getCollection(), isEmpty);
      });

      test('a re-add over a copy removal that emptied the entry only in a '
          'replay goes back to that removal, and discarding that brings '
          'the entry back', () async {
        await f.seedConfirmed(['s1', 's2']);
        final edit = await f.update(rating: 5);
        final removal = await f.removeCopy('s1');
        expect((await f.row()).deletedAt, isNull, reason: 's2 is left here');
        // s2 was removed on another device: the replay removes the entry.
        await f.ack(edit, f.owning(['s1'], rating: 5));
        expect((await f.row()).deletedAt, isNotNull);
        await f.add();
        final readd = await f.park(await entryAdd());

        expect(await repo.discardQueuedOp(readd.id), isTrue);

        var row = await f.row();
        expect(row.deletedAt, isNotNull, reason: 'the removal is queued');
        expect(row.quantity, 0);
        expect(row.isLocalOnly, isFalse);
        expect(row.isDirty, isTrue);
        expect(await f.beingRemoved(), {'s1'});
        expect(await f.outstandingIds(), [removal.id]);

        await f.park(removal);
        final mark = await repo.removalMark();
        expect(await repo.discardQueuedOp(removal.id), isTrue);

        row = await f.row();
        expect(row.deletedAt, isNull, reason: 'nothing removes it any more');
        expect(row.quantity, 1);
        expect(row.isDirty, isFalse);
        expect(await f.owned(), {'s1'});
        expect(
          await repo.removalMark(),
          mark,
          reason: 'its copy is back already, so no read is asked for',
        );
      });

      test('an entry add the server made nothing of goes alone: the copies '
          'added since stay, and are counted', () async {
        await f.seedConfirmed(['s1']);
        final removal = await f.removeCopy('s1');
        await f.add(quantity: 3);
        final readd = await entryAdd();
        // Another device had added s9: the entry is owned again already.
        await f.ack(removal, f.owning(['s9']));
        expect((await f.row()).isLocalOnly, isFalse);
        await f.park(readd);

        expect(await repo.discardQueuedOp(readd.id), isTrue);

        final added = [
          for (final op in await f.ops()) (op as AddCopyOperation).copyId,
        ];
        expect(added, hasLength(2));
        var row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 3);
        expect(await f.owned(), {'s9', ...added});

        // So the last copy the server holds does not look like the last.
        await f.removeCopy('s9');

        row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 2);
        expect(await f.owned(), added.toSet());
      });

      test('a copy add that held an entry removed elsewhere leaves an entry '
          'removal queued after it', () async {
        await f.seedConfirmed(['s1']);
        final edit = await f.update(rating: 5);
        final add = await f.addCopy();
        await f.ack(edit, f.removed());
        final entryRemoval = await f.removeEntry();
        await f.park(add);

        expect(await repo.discardQueuedOp(add.id), isTrue);

        expect(await f.outstandingIds(), [entryRemoval.id]);
        expect(await f.rows(), isEmpty, reason: 'nothing queued acquires it');

        // The server answers that removal as done already.
        await repo.confirmRemoved(
          _kServerId,
          completedSyncQueueId: entryRemoval.id,
        );

        expect(await f.outstandingIds(), isEmpty);
      });

      test('an entry held by a copy add stays its own through a discarded '
          'entry removal, and goes with the add', () async {
        await f.seedConfirmed(['s1']);
        final edit = await f.update(rating: 5);
        final add = await f.addCopy();
        await f.ack(edit, f.removed());
        final entryRemoval = await f.park(await f.removeEntry());

        expect(await repo.discardQueuedOp(entryRemoval.id), isTrue);

        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.isLocalOnly, isTrue, reason: 'the server holds no such');
        expect(row.quantity, 1);
        expect(await f.owned(), {f.copyIdOf(add)});

        await f.park(add);
        expect(await repo.discardQueuedOp(add.id), isTrue);

        expect(await f.rows(), isEmpty, reason: 'no tombstone left behind');
        expect(await platformGameRecords(db, _kUserId), isEmpty);
      });

      test('a re-add discarded under an earlier copy add still queued '
          'leaves that add its entry, removed, to be listed under', () async {
        await f.seedConfirmed(['s1']);
        final stuckAdd = await f.park(await f.addCopy());
        final entryRemoval = await f.removeEntry();
        await f.add();
        final readd = await entryAdd();
        await f.ack(entryRemoval, f.removed());
        await f.park(readd);

        expect(await repo.discardQueuedOp(readd.id), isTrue);

        final row = await f.row();
        expect(row.deletedAt, isNotNull);
        expect(row.isLocalOnly, isTrue);
        expect(row.isDirty, isTrue);
        expect(await f.allCopyRows(), isEmpty);
        expect(await f.outstandingIds(), [stuckAdd.id]);
        expect(await repo.titleOf(_kServerId), 'Test Game');
        expect(await db.select(db.platformGamesTable).get(), hasLength(1));

        // Retried, it acquires the entry again, and its answer is stored.
        await queue.retry(stuckAdd.id);
        await f.ackAdd(stuckAdd, f.owning(['s2']), made: 's2');

        final settled = await f.row();
        expect(settled.deletedAt, isNull);
        expect(settled.isDirty, isFalse);
        expect(settled.isLocalOnly, isFalse);
        expect(await f.owned(), {'s2'});
      });

      test('a copy removal stuck under an entry the server has removed, '
          'kept for a queued add, does not bring the entry back', () async {
        await f.seedConfirmed(['s1', 's2']);
        final stuckAdd = await f.park(await f.addCopy());
        final stuckRemoval = await f.park(await f.removeCopy('s1'));
        final edit = await f.update(rating: 5);
        // Removed on another device: the entry waits, removed, for the add.
        await f.ack(edit, f.removed());
        expect((await f.row()).deletedAt, isNotNull);
        expect(await f.allCopyRows(), isEmpty);

        expect(await repo.discardQueuedOp(stuckRemoval.id), isTrue);

        final row = await f.row();
        expect(row.deletedAt, isNotNull, reason: 'the server holds none');
        expect(row.isLocalOnly, isTrue);
        expect(await f.outstandingIds(), [stuckAdd.id]);
      });

      test('an add an earlier version queued to raise a quantity still '
          'takes the ops after it, and a copy they were removing is owned '
          'and counted again', () async {
        await f.seedConfirmed(['s1', 's2']);
        final raise = await parkedRaise();
        await f.removeCopy('s1');
        expect((await f.row()).quantity, 1);

        expect(await repo.discardQueuedOp(raise.id), isTrue);

        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 2);
        expect(await f.owned(), {'s1', 's2'});
        expect(await queue.getOutstandingEntries(), isEmpty);
      });

      test('copy removals under a discarded re-add get their copies back, '
          'marked, and each one discarded gives its copy back', () async {
        await f.seedConfirmed(['s1', 's2']);
        final first = await f.removeCopy('s1');
        final second = await f.removeCopy('s2');
        await f.add();
        final readd = await f.park(await entryAdd());
        // Back to the removals' tombstone, with the copies the re-add had
        // replaced.
        await repo.discardQueuedOp(readd.id);
        expect((await f.row()).deletedAt, isNotNull);
        expect(await f.beingRemoved(), {'s1', 's2'});
        await f.park(first);
        await f.park(second);

        expect(await repo.discardQueuedOp(first.id), isTrue);

        var row = await f.row();
        expect(row.deletedAt, isNull, reason: 's1 is owned again');
        expect(row.quantity, 1);
        expect(await f.owned(), {'s1'});
        expect(await f.beingRemoved(), {'s2'});
        expect(await f.outstandingIds(), [second.id]);

        expect(await repo.discardQueuedOp(second.id), isTrue);

        row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 2);
        expect(row.isDirty, isFalse);
        expect(await f.owned(), {'s1', 's2'});
      });

      test('an add an earlier version queued to raise a quantity takes a '
          'copy added and removed again after it, counted off '
          'once', () async {
        await f.seedConfirmed(['s1', 's2']);
        final raise = await parkedRaise();
        final add = await f.addCopy();
        await f.removeCopy(f.copyIdOf(add));
        expect((await f.row()).quantity, 2);

        expect(await repo.discardQueuedOp(raise.id), isTrue);

        expect((await f.row()).quantity, 2);
        expect(await f.owned(), {'s1', 's2'});
        expect(await f.allCopyRows(), hasLength(2));
        expect(await queue.getOutstandingEntries(), isEmpty);
      });

      group('a copy removal an acknowledgement moved past, under an entry '
          'removal queued since', () {
        late SyncQueueEntry copyRemoval;
        late SyncQueueEntry entryRemoval;

        setUp(() async {
          await f.seedConfirmed(['s1', 's2']);
          final first = await f.update(rating: 4);
          copyRemoval = await f.park(await f.removeCopy('s1'));
          final second = await f.update(rating: 5);
          await f.ack(first, f.owning(['s1', 's2'], rating: 4));
          // The stuck removal is before this one: the copy is owned again.
          await f.ack(second, f.owning(['s1', 's2'], rating: 5));
          expect((await f.row()).quantity, 2);
          expect(await watched(), {'s1', 's2'});
          entryRemoval = await f.park(await f.removeEntry());
          expect((await f.row()).quantity, 2);
        });

        test('the entry removal discarded first, then the copy removal: '
            'both copies are owned, and counted once', () async {
          expect(await repo.discardQueuedOp(entryRemoval.id), isTrue);

          expect((await f.row()).deletedAt, isNull);
          expect((await f.row()).quantity, 2);
          expect(await watched(), {'s1', 's2'});

          expect(await repo.discardQueuedOp(copyRemoval.id), isTrue);

          final row = await f.row();
          expect(row.quantity, 2);
          expect(row.isDirty, isFalse);
          expect(await watched(), {'s1', 's2'});
        });

        test('the copy removal discarded first, then the entry removal: '
            'both copies are owned, and counted once', () async {
          expect(await repo.discardQueuedOp(copyRemoval.id), isTrue);

          expect((await f.row()).deletedAt, isNotNull);
          expect((await f.row()).quantity, 2);

          expect(await repo.discardQueuedOp(entryRemoval.id), isTrue);

          final row = await f.row();
          expect(row.deletedAt, isNull);
          expect(row.quantity, 2);
          expect(await watched(), {'s1', 's2'});
        });
      });

      test('a copy removal never takes the ops after it: one that took the '
          'last copy leaves a re-add made since, after another removal '
          'took the entry', () async {
        await f.seedConfirmed(['s1']);
        final stuck = await f.park(await f.removeCopy('s1'));
        expect((await f.row()).deletedAt, isNotNull, reason: 'its last here');
        await f.add();
        // The removal never landed: the re-add finds s1 still owned.
        await f.ackAdd(await entryAdd(), f.owning(['s1']), made: 's1');
        final entryRemoval = await f.removeEntry();
        await f.add(quantity: 2);
        await f.ack(entryRemoval, f.removed());
        final readd = await f.ops();
        final copies = await f.copyRows();
        expect(readd, hasLength(3));
        expect(copies, hasLength(2));

        expect(await repo.discardQueuedOp(stuck.id), isTrue);

        expect((await f.ops()).map((op) => op.serialized), [
          for (final op in readd.skip(1)) op.serialized,
        ]);
        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.isLocalOnly, isTrue);
        expect(row.quantity, 2);
        expect(await f.copyRows(), copies);
      });

      test('a re-add discarded after the server confirmed the entry removed '
          'leaves no entry, though a copy removal from before is still '
          'queued, and discarding that brings none back', () async {
        await f.seedConfirmed(['s1', 's2']);
        final stuck = await f.park(await f.removeCopy('s1'));
        final entryRemoval = await f.removeEntry();
        await f.add();
        await f.ack(entryRemoval, f.removed());
        final readd = await f.park(await entryAdd());

        expect(await repo.discardQueuedOp(readd.id), isTrue);

        expect(await f.rows(), isEmpty, reason: 'the server holds no such');
        expect(await f.outstandingIds(), [stuck.id]);

        expect(await repo.discardQueuedOp(stuck.id), isTrue);

        expect(await f.rows(), isEmpty, reason: 'the user removed the entry');
        expect(await queue.getOutstandingEntries(), isEmpty);
      });

      test('a copy removed again after a stuck removal of it was moved past '
          'stays marked when the stuck one is discarded', () async {
        await f.seedConfirmed(['s1', 's2']);
        final stuck = await f.park(await f.removeCopy('s1'));
        final edit = await f.update(rating: 5);
        await f.ack(edit, f.owning(['s1', 's2'], rating: 5));
        final again = await f.removeCopy('s1');

        expect(await repo.discardQueuedOp(stuck.id), isTrue);

        expect(await f.beingRemoved(), {'s1'});
        expect((await f.row()).quantity, 1);
        expect(await f.outstandingIds(), [again.id]);
      });

      test('a copy removed again after a stuck removal of it was moved past '
          'is owned again when the later removal is discarded, though the '
          'stuck one is still queued', () async {
        await f.seedConfirmed(['s1', 's2']);
        final stuck = await f.park(await f.removeCopy('s1'));
        final edit = await f.update(rating: 5);
        await f.ack(edit, f.owning(['s1', 's2'], rating: 5));
        final again = await f.park(await f.removeCopy('s1'));
        expect((await f.row()).quantity, 1);

        expect(await repo.discardQueuedOp(again.id), isTrue);

        // The mark was the later removal's: the stuck one left none.
        expect(await f.beingRemoved(), isEmpty);
        expect((await f.row()).quantity, 2);
        expect(await watched(), {'s1', 's2'});
        expect(await f.outstandingIds(), [stuck.id]);
      });

      test('an add an earlier version queued to raise a quantity gives back '
          'a copy whose removal goes with it, though a stuck removal of that '
          'copy from before is still queued', () async {
        await f.seedConfirmed(['s1', 's2']);
        final stuck = await f.park(await f.removeCopy('s1'));
        final edit = await f.update(rating: 5);
        await f.ack(edit, f.owning(['s1', 's2'], rating: 5));
        final raise = await parkedRaise();
        await f.removeCopy('s1');
        expect((await f.row()).quantity, 1);

        expect(await repo.discardQueuedOp(raise.id), isTrue);

        expect(await f.beingRemoved(), isEmpty);
        expect((await f.row()).quantity, 2);
        expect(await watched(), {'s1', 's2'});
        expect(await f.outstandingIds(), [stuck.id]);
      });

      test('a copy removal under a discarded re-add brings the entry back '
          'though a removal the row does not show is still queued', () async {
        await f.seedConfirmed(['s1', 's2']);
        final stuck = await f.park(await f.removeCopy('s1'));
        final edit = await f.update(rating: 5);
        // s1 was removed on another device too: the stuck removal is moot.
        await f.ack(edit, f.owning(['s2'], rating: 5));
        final last = await f.park(await f.removeCopy('s2'));
        await f.add();
        final readd = await f.park(await entryAdd());
        // The re-add goes back to the tombstone the last removal left.
        expect(await repo.discardQueuedOp(readd.id), isTrue);
        expect((await f.row()).deletedAt, isNotNull);
        expect((await f.row()).isLocalOnly, isFalse);
        expect(await f.beingRemoved(), {'s2'});
        expect(await f.owned(), isEmpty);

        expect(await repo.discardQueuedOp(last.id), isTrue);

        final row = await f.row();
        expect(row.deletedAt, isNull, reason: 'nothing it shows removes it');
        expect(row.quantity, 1);
        expect(await watched(), {'s2'});
        expect(await f.outstandingIds(), [stuck.id]);

        // And the moot removal goes without a trace.
        expect(await repo.discardQueuedOp(stuck.id), isTrue);

        expect((await f.row()).deletedAt, isNull);
        expect((await f.row()).quantity, 1);
        expect((await f.row()).isDirty, isFalse);
        expect(await watched(), {'s2'});
      });

      test('a copy removal that took the last copy brings the entry back as '
          'it was before it, though an entry removal an acknowledgement '
          'moved past is still queued', () async {
        await f.seedConfirmed(['s1']);
        final stuck = await f.park(await f.removeEntry());
        await f.add();
        // The removal never landed: the re-add finds the entry owned.
        await f.ackAdd(await entryAdd(), f.owning(['s1']), made: 's1');
        expect((await f.row()).deletedAt, isNull);
        expect(await f.outstandingIds(), [stuck.id]);
        final last = await f.park(await f.removeCopy('s1'));
        expect((await f.row()).deletedAt, isNotNull);

        expect(await repo.discardQueuedOp(last.id), isTrue);

        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 1);
        expect(await watched(), {'s1'});
        expect(await f.outstandingIds(), [stuck.id]);
      });

      test('a copy removal that took the last copy brings the entry back '
          'the same way once the queue has pruned what was delivered: the '
          'entry removal queued before it is not what removed it', () async {
        await f.seedConfirmed(['s1']);
        final stuck = await f.park(await f.removeEntry());
        await f.add();
        await f.ackAdd(await entryAdd(), f.owning(['s1']), made: 's1');
        final last = await f.park(await f.removeCopy('s1'));
        expect(await queue.purgeCompleted(), 1);
        expect((await f.row()).deletedAt, isNotNull);

        expect(await repo.discardQueuedOp(last.id), isTrue);

        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 1);
        expect(await watched(), {'s1'});
        expect(await f.outstandingIds(), [stuck.id]);
      });

      test('a discard that deletes an entry moves the removal mark, so the '
          'next read is a full one', () async {
        await f.add();
        final add = await f.park(await entryAdd());
        final mark = await repo.removalMark();

        expect(await repo.discardQueuedOp(add.id), isTrue);

        expect(await f.rows(), isEmpty);
        expect(await repo.removalMark(), greaterThan(mark));
      });
    });

    group('an op an acknowledgement moved past takes no op with it', () {
      Future<SyncQueueEntry> newestAdd() async =>
          (await queue.getOutstandingEntries()).lastWhere(
            (queued) => queued.operation is AddToCollectionOperation,
          );

      Future<void> acknowledge(
        SyncQueueEntry op,
        CollectionEntrySnapshot answer,
      ) async {
        expect(await queue.claim(op.id), isTrue);
        await f.ack(op, answer);
      }

      group('an entry removal that was refused, under a re-add the server '
          'has acknowledged', () {
        late SyncQueueEntry moot;

        setUp(() async {
          await f.seedConfirmed(['s1', 's2']);
          moot = await f.park(await f.removeEntry());
          await f.add();
          final readd = await newestAdd();
          expect(await queue.claim(readd.id), isTrue);
          // The removal never landed: the re-add finds both copies owned.
          await f.ackAdd(readd, f.owning(['s1', 's2']), made: null);
          expect((await f.row()).deletedAt, isNull);
          expect(await f.outstandingIds(), [moot.id]);
        });

        test('leaves a copy removal, an edit and a copy add made since, and '
            'the entry as they left it', () async {
          final removal = await f.removeCopy('s2');
          final edit = await f.update(rating: 9);
          final add = await f.addCopy();

          expect(await repo.discardQueuedOp(moot.id), isTrue);

          expect(await f.outstandingIds(), [removal.id, edit.id, add.id]);
          final row = await f.row();
          expect(row.deletedAt, isNull);
          expect(row.rating, 9);
          expect(row.quantity, 2);
          expect(row.isDirty, isTrue);
          expect(await watched(), {'s1', f.copyIdOf(add)});
          expect(await f.beingRemoved(), {'s2'});
        });

        test('leaves an entry removal made since, and the entry '
            'removed', () async {
          final wanted = await f.removeEntry();

          expect(await repo.discardQueuedOp(moot.id), isTrue);

          expect(await f.outstandingIds(), [wanted.id]);
          expect((await f.row()).deletedAt, isNotNull);
          expect(await repo.getCollection(), isEmpty);
        });

        test('leaves a re-add made after the server removed the entry, with '
            'its copies', () async {
          final stuckAdd = await f.park(await f.addCopy());
          final edit = await f.update(rating: 9);
          // Removed on another device.
          await acknowledge(edit, f.removed());
          await f.add(quantity: 2);
          final readd = await f.outstandingIds();
          final rows = await f.rows();
          final copies = await f.allCopyRows();
          expect(readd, hasLength(4));
          expect(readd.take(2), [moot.id, stuckAdd.id]);
          expect(copies, hasLength(2));

          expect(await repo.discardQueuedOp(moot.id), isTrue);

          expect(await f.outstandingIds(), readd.skip(1));
          expect(await f.rows(), rows);
          expect(await f.allCopyRows(), copies);
        });

        test('goes while an op made since is being sent, which it '
            'leaves', () async {
          final edit = await f.update(rating: 9);
          expect(await queue.claim(edit.id), isTrue);

          expect(await repo.discardQueuedOp(moot.id), isTrue);

          expect(await f.outstandingIds(), [edit.id]);
          expect((await f.row()).rating, 9);
        });

        test('goes alone though the queue no longer holds the op delivered '
            'last: the op queued right after it is not an entry add, which '
            'is all a removed entry takes', () async {
          final removal = await f.removeCopy('s2');
          final edit = await f.update(rating: 9);
          final add = await f.addCopy();
          expect(await queue.purgeCompleted(), 1);

          expect(await repo.discardQueuedOp(moot.id), isTrue);

          expect(await f.outstandingIds(), [removal.id, edit.id, add.id]);
          expect((await f.row()).quantity, 2);
          expect((await f.row()).rating, 9);
          expect(await f.beingRemoved(), {'s2'});
        });

        test('goes alone though the queue no longer holds the op delivered '
            'last, and the entry has been removed again since: that removal '
            'stays, and the entry removed', () async {
          expect(await queue.purgeCompleted(), 1);
          final wanted = await f.park(await f.removeEntry());

          expect(await repo.discardQueuedOp(moot.id), isTrue);

          expect(await f.outstandingIds(), [wanted.id]);
          expect((await f.row()).deletedAt, isNotNull);
          expect(await repo.getCollection(), isEmpty);
        });

        test('goes alone though the queue no longer holds the ops delivered, '
            'and the game was added again after the server removed the '
            'entry: the re-add stays, with its copies', () async {
          final stuckAdd = await f.park(await f.addCopy());
          final edit = await f.update(rating: 9);
          // Removed on another device.
          await acknowledge(edit, f.removed());
          expect(await queue.purgeCompleted(), 2);
          await f.add(quantity: 2);
          final readd = await f.outstandingIds();
          final rows = await f.rows();
          final copies = await f.allCopyRows();
          expect(readd, hasLength(4));
          expect(readd.take(2), [moot.id, stuckAdd.id]);
          expect(copies, hasLength(2));

          expect(await repo.discardQueuedOp(moot.id), isTrue);

          expect(await f.outstandingIds(), readd.skip(1));
          expect(await f.rows(), rows);
          expect(await f.allCopyRows(), copies);
        });
      });

      test('an entry removal with nothing queued after it, and its entry in '
          'the collection, goes alone though the queue has pruned what was '
          'delivered: the entry is left exactly as it is', () async {
        final f = await CollectionFixture.open();
        await f.seedConfirmed(['s1']);
        // An older stuck edit, so the entry stays waiting on an op.
        final edit = await f.park(await f.update(rating: 4));
        final moot = await f.park(await f.removeEntry());
        await f.add();
        final readd = (await f.queue.getOutstandingEntries()).last;
        expect(await f.queue.claim(readd.id), isTrue);
        await f.ackAdd(readd, f.owning(['s1']), made: 's1');
        expect(await f.queue.purgeCompleted(), 1);
        final rows = await f.rows();
        expect(rows.single.deletedAt, isNull);
        f.clock.current = CollectionFixture.now.add(const Duration(hours: 1));

        expect(await f.repo.discardQueuedOp(moot.id), isTrue);

        expect(await f.outstandingIds(), [edit.id]);
        expect(await f.rows(), rows);
      });

      test('an entry removal moved past, with a re-add queued right after '
          'it, still goes alone: the re-add was made over a removal the '
          'server confirmed since', () async {
        await f.seedConfirmed(['s1']);
        final stuckAdd = await f.park(await f.addCopy());
        final moot = await f.park(await f.removeEntry());
        await f.add();
        final first = await newestAdd();
        expect(await queue.claim(first.id), isTrue);
        // The removal never landed: the entry is back, as the server has it.
        await f.ackAdd(first, f.owning(['s1']), made: 's1');
        final second = await f.removeEntry();
        // This one lands. The entry is kept, removed, for the stuck add.
        await acknowledge(second, f.removed());
        expect((await f.row()).deletedAt, isNotNull);
        await f.add(quantity: 2);
        final readd = await f.outstandingIds();
        final rows = await f.rows();
        final copies = await f.allCopyRows();
        expect(readd, hasLength(4));
        expect(readd.take(2), [stuckAdd.id, moot.id]);
        expect(
          (await queue.getOutstandingEntries())[2].operation,
          isA<AddToCollectionOperation>(),
        );

        expect(await repo.discardQueuedOp(moot.id), isTrue);

        expect(await f.outstandingIds(), [stuckAdd.id, ...readd.skip(2)]);
        expect(await f.rows(), rows);
        expect(await f.allCopyRows(), copies);
      });

      test('an entry removal that the answer to an older op shows again, '
          'with an edit made since queued right after it, goes alone: the '
          'edit stays, and the entry is back at once', () async {
        // A device clock that moves, so the older op is known as the one
        // delivered last.
        final f = await CollectionFixture.open();
        await f.seedConfirmed(['s1']);
        final older = await f.park(await f.update(rating: 4));
        final removal = await f.park(await f.removeEntry());
        await f.add();
        final readd = (await f.queue.getOutstandingEntries()).last;
        expect(await f.queue.claim(readd.id), isTrue);
        // The removal never landed. The re-add's answer moves past it.
        await f.ackAdd(readd, f.owning(['s1']), made: 's1');
        expect((await f.row()).deletedAt, isNull);
        final wanted = await f.update(rating: 9);
        // The older edit is retried and answered. Every op queued after it
        // is replayed over its answer, the refused removal among them.
        await f.queue.retry(older.id);
        expect(await f.queue.claim(older.id), isTrue);
        await f.ack(older, f.owning(['s1'], rating: 4));
        expect((await f.row()).deletedAt, isNotNull);
        expect(await f.outstandingIds(), [removal.id, wanted.id]);

        expect(await f.repo.discardQueuedOp(removal.id), isTrue);

        expect(await f.outstandingIds(), [wanted.id]);
        // The copy that answer recorded says what the entry is without the
        // removal.
        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.rating, 9);
        expect(row.isDirty, isTrue);
        expect(await f.owned(), {'s1'});
        expect(await f.repo.getCollection(), hasLength(1));
      });

      test('with no entry left there is nothing to tell by: an entry removal '
          'still goes with the ops queued after it', () async {
        await f.seedConfirmed(['s1']);
        final first = await f.park(await f.removeEntry());
        await f.add();
        final readd = await newestAdd();
        expect(await queue.claim(readd.id), isTrue);
        await f.ackAdd(readd, f.owning(['s1']), made: 's1');
        final edit = await f.park(await f.update(rating: 9));
        final second = await f.removeEntry();
        // Nothing queued would acquire the entry again, so it is purged.
        await acknowledge(second, f.removed());
        expect(await f.rows(), isEmpty);
        expect(await f.outstandingIds(), [first.id, edit.id]);

        expect(await repo.discardQueuedOp(first.id), isTrue);

        expect(await queue.getOutstandingEntries(), isEmpty);
      });

      test('with no entry left, an add an earlier version queued to raise a '
          'quantity still goes with the ops queued after it', () async {
        await f.seedConfirmed(['s1']);
        final raise = await parkedRaise();
        final edit = await f.park(await f.update(rating: 9));
        final removal = await f.removeEntry();
        // A raise acquires nothing by itself, so the entry is purged.
        await acknowledge(removal, f.removed());
        expect(await f.rows(), isEmpty);
        expect(await f.outstandingIds(), [raise.id, edit.id]);

        expect(await repo.discardQueuedOp(raise.id), isTrue);

        expect(await queue.getOutstandingEntries(), isEmpty);
      });

      test('an entry add that was refused, under an entry removal the server '
          'has confirmed, leaves a re-add made since', () async {
        await f.seedConfirmed(['s1']);
        final lastCopy = await f.removeCopy('s1');
        await f.add();
        final moot = await newestAdd();
        // Another device had added a copy: the entry outlives s1, and the
        // re-add makes nothing there.
        await acknowledge(lastCopy, f.owning(['s9']));
        await f.park(moot);
        final entryRemoval = await f.removeEntry();
        await acknowledge(entryRemoval, f.removed());
        await f.add(quantity: 2);
        final readd = await f.outstandingIds();
        final rows = await f.rows();
        final copies = await f.allCopyRows();
        expect(readd, hasLength(3));
        expect(readd.first, moot.id);
        expect(rows.single.deletedAt, isNull);
        expect(copies, hasLength(2));

        expect(await repo.discardQueuedOp(moot.id), isTrue);

        expect(await f.outstandingIds(), readd.skip(1));
        expect(await f.rows(), rows);
        expect(await f.allCopyRows(), copies);
      });
    });

    group('the quantity after a discard that takes later ops with it', () {
      Future<SyncQueueEntry> entryAdd() async =>
          (await queue.getOutstandingEntries()).firstWhere(
            (queued) => queued.operation is AddToCollectionOperation,
          );

      test('an entry removal the server moved past takes nothing with it: '
          'the copies added since stay, and are counted', () async {
        await f.seedConfirmed(['s1']);
        final stuck = await f.park(await f.removeEntry());
        await f.add();
        // The removal never landed, so the re-add made no copy there.
        await f.ackAdd(await entryAdd(), f.owning(['s1']), made: 's1');
        final first = await f.addCopy();
        final second = await f.addCopy();
        expect((await f.row()).quantity, 3);

        expect(await repo.discardQueuedOp(stuck.id), isTrue);

        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 3);
        expect(await f.owned(), {
          's1',
          f.copyIdOf(first),
          f.copyIdOf(second),
        });
        expect(await f.outstandingIds(), [first.id, second.id]);
      });

      test('an entry removal under a re-add of three brings back an entry of '
          'one, not of three', () async {
        await f.seedConfirmed(['s1']);
        final stuck = await f.park(await f.removeEntry());
        await f.add(quantity: 3);

        expect(await repo.discardQueuedOp(stuck.id), isTrue);

        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 1);
        expect(row.isDirty, isFalse);
        expect(await f.owned(), {'s1'});
        expect(await f.allCopyRows(), hasLength(1));
      });

      test('a re-add of five goes back to a removal counting the copies the '
          'server holds, and that removal to the entry as it was', () async {
        await f.seedConfirmed(['s1', 's2']);
        final removal = await f.park(await f.removeEntry());
        await f.add(quantity: 5);
        final readd = await f.park(await entryAdd());

        expect(await repo.discardQueuedOp(readd.id), isTrue);

        var row = await f.row();
        expect(row.deletedAt, isNotNull);
        expect(row.quantity, 2, reason: 'what the removal will take');
        expect(await f.owned(), {'s1', 's2'});
        expect(await f.allCopyRows(), hasLength(2));

        expect(await repo.discardQueuedOp(removal.id), isTrue);

        row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 2);
        expect(row.isDirty, isFalse);
        expect(await f.owned(), {'s1', 's2'});
      });

      test('an entry cached before copies were keeps the copies it counts '
          'and does not list', () async {
        await f.seedConfirmed(['s1', 's2', 's3']);
        await db.delete(db.collectionCopiesTable).go();

        // A copy add, discarded.
        final add = await f.park(await f.addCopy());
        expect((await f.row()).quantity, 4);
        await repo.discardQueuedOp(add.id);
        expect((await f.row()).quantity, 3);

        // An entry removal, discarded.
        final removal = await f.park(await f.removeEntry());
        await repo.discardQueuedOp(removal.id);
        expect((await f.row()).quantity, 3);
        expect((await f.row()).deletedAt, isNull);

        // A copy added and removed again, and the add discarded.
        final second = await f.addCopy();
        await f.removeCopy(f.copyIdOf(second));
        await f.park(second);
        await repo.discardQueuedOp(second.id);
        expect((await f.row()).quantity, 3);
        expect(await queue.getOutstandingEntries(), isEmpty);
        expect(await f.allCopyRows(), isEmpty);
      });
    });

    // What a discard leaves of a row that recorded no copy of the server's:
    // one that was dirty before rows kept any (#548). It has only the row and
    // the queue to go by, so it moves the quantity by one for each copy it
    // deletes or brings back, and a live entry whose copies a re-add had
    // replaced counts one and lists none until the next read. Each of these
    // is the test of the same name above, as it read before rows recorded a
    // copy, with the copy taken off the row first.
    group('on a row that recorded no copy', () {
      Future<SyncQueueEntry> entryAdd() async =>
          (await queue.getOutstandingEntries()).firstWhere(
            (queued) => queued.operation is AddToCollectionOperation,
          );

      test('leaves a re-add made since, the copies that made and what was '
          'done to it', () async {
        await f.seedConfirmed(['s1']);
        final removal = await f.park(await f.removeCopy('s1'));
        await f.add(quantity: 2);
        await f.update(rating: 3);
        final readd = await f.outstandingIds();
        await unrecorded();
        final rows = await f.rows();
        final copies = await f.allCopyRows();
        expect(readd, hasLength(4));
        expect(copies, hasLength(2));

        expect(await repo.discardQueuedOp(removal.id), isTrue);

        expect(await f.outstandingIds(), readd.skip(1));
        expect(await f.rows(), rows);
        expect(await f.allCopyRows(), copies);
      });

      test('goes while a later op for the entry is being sent, which it '
          'leaves', () async {
        await f.seedConfirmed(['s1']);
        final removal = await f.park(await f.removeCopy('s1'));
        await f.add();
        final readd = (await queue.getOutstandingEntries()).last;
        expect(await queue.claim(readd.id), isTrue);
        await unrecorded();
        final rows = await f.rows();
        final copies = await f.allCopyRows();

        expect(await repo.discardQueuedOp(removal.id), isTrue);

        expect(await f.rows(), rows);
        expect(await f.allCopyRows(), copies);
        expect(await f.outstandingIds(), [readd.id]);
      });

      test('brings back an entry that counts a copy, whatever the ops '
          'deleted with it had left of its count', () async {
        await f.seedConfirmed(['s1', 's2']);
        final removal = await f.park(await f.removeEntry());
        await f.add();
        final readd = (await queue.getOutstandingEntries()).last;
        // The re-add's only copy is removed again: an entry of none.
        await f.removeCopy(f.copyIdOf(readd));
        expect((await f.row()).quantity, 0);

        await unrecorded();
        await repo.discardQueuedOp(removal.id);

        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 1, reason: 'never a live entry of none');
        expect(await f.allCopyRows(), isEmpty);
        expect(await queue.getAllEntries(), isEmpty);

        // The next read brings back the copies the re-add had replaced.
        await f.hydrate(f.owning(['s1', 's2']));

        expect((await f.row()).quantity, 2);
        expect(await f.owned(), {'s1', 's2'});
      });

      test('of a re-add over a removal still queued goes back to that '
          'removal, without the copies it made', () async {
        await f.seedConfirmed(['s1']);
        final removal = await f.removeEntry();
        await f.add(quantity: 2);
        final readd = (await queue.getOutstandingEntries())[1];
        await f.park(readd);

        await unrecorded();
        await repo.discardQueuedOp(readd.id);

        final row = await f.row();
        expect(row.deletedAt, isNotNull);
        expect(row.quantity, 0, reason: 'none of the copies it had made');
        expect(row.isLocalOnly, isFalse);
        expect(row.isDirty, isTrue);
        expect(await f.owned(), isEmpty);
        expect(await f.allCopyRows(), isEmpty);
        expect(await f.outstandingIds(), [removal.id]);
      });

      test('a re-add over a copy removal that emptied the entry only in a '
          'replay goes back to that removal, and discarding that brings '
          'the entry back', () async {
        await f.seedConfirmed(['s1', 's2']);
        final edit = await f.update(rating: 5);
        final removal = await f.removeCopy('s1');
        expect((await f.row()).deletedAt, isNull, reason: 's2 is left here');
        // s2 was removed on another device: the replay removes the entry.
        await f.ack(edit, f.owning(['s1'], rating: 5));
        expect((await f.row()).deletedAt, isNotNull);
        await f.add();
        final readd = await f.park(await entryAdd());

        await unrecorded();
        expect(await repo.discardQueuedOp(readd.id), isTrue);

        var row = await f.row();
        expect(row.deletedAt, isNotNull, reason: 'the removal is queued');
        expect(row.quantity, 0);
        expect(row.isLocalOnly, isFalse);
        expect(row.isDirty, isTrue);
        expect(await f.outstandingIds(), [removal.id]);

        await f.park(removal);
        final mark = await repo.removalMark();
        expect(await repo.discardQueuedOp(removal.id), isTrue);

        row = await f.row();
        expect(row.deletedAt, isNull, reason: 'nothing removes it any more');
        expect(row.quantity, 1);
        expect(row.isDirty, isFalse);
        expect(
          await repo.removalMark(),
          greaterThan(mark),
          reason: 'so the next read is a full one, and brings its copies',
        );

        await f.hydrate(f.owning(['s1'], rating: 5));

        expect(await f.owned(), {'s1'});
      });

      test('a copy removal whose copy is no longer stored leaves the entry '
          'removed while another removal is queued, and the last one '
          'discarded brings it back', () async {
        await f.seedConfirmed(['s1', 's2']);
        final first = await f.removeCopy('s1');
        final second = await f.removeCopy('s2');
        await f.add();
        final readd = await f.park(await entryAdd());
        // Back to the removals' tombstone, without the copies the re-add
        // had replaced.
        await unrecorded();
        await repo.discardQueuedOp(readd.id);
        expect((await f.row()).deletedAt, isNotNull);
        expect(await f.allCopyRows(), isEmpty);
        await f.park(first);
        await f.park(second);

        expect(await repo.discardQueuedOp(first.id), isTrue);

        expect((await f.row()).deletedAt, isNotNull, reason: 's2 is removed');
        expect(await f.outstandingIds(), [second.id]);

        expect(await repo.discardQueuedOp(second.id), isTrue);

        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 1);
      });

      test('a copy removal whose copy is no longer stored brings the entry '
          'back though a removal the row does not show is still '
          'queued', () async {
        await f.seedConfirmed(['s1', 's2']);
        final stuck = await f.park(await f.removeCopy('s1'));
        final edit = await f.update(rating: 5);
        // s1 was removed on another device too: the stuck removal is moot.
        await f.ack(edit, f.owning(['s2'], rating: 5));
        final last = await f.park(await f.removeCopy('s2'));
        await f.add();
        final readd = await f.park(await entryAdd());
        // The re-add goes back to the tombstone the last removal left.
        await unrecorded();
        expect(await repo.discardQueuedOp(readd.id), isTrue);
        expect((await f.row()).deletedAt, isNotNull);
        expect((await f.row()).isLocalOnly, isFalse);
        expect(await f.copyRows(), isEmpty);

        expect(await repo.discardQueuedOp(last.id), isTrue);

        final row = await f.row();
        expect(row.deletedAt, isNull, reason: 'nothing it shows removes it');
        expect(row.quantity, 1);
        expect(await f.outstandingIds(), [stuck.id]);

        // And the moot removal goes without a trace.
        expect(await repo.discardQueuedOp(stuck.id), isTrue);

        expect((await f.row()).deletedAt, isNull);
        expect((await f.row()).quantity, 1);
        await f.hydrate(f.owning(['s2'], rating: 5));
        expect(await watched(), {'s2'});
      });

      test('an entry removal under a re-add of three brings back an entry of '
          'one, not of three', () async {
        await f.seedConfirmed(['s1']);
        final stuck = await f.park(await f.removeEntry());
        await f.add(quantity: 3);

        await unrecorded();
        expect(await repo.discardQueuedOp(stuck.id), isTrue);

        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 1);
        expect(await f.allCopyRows(), isEmpty);

        await f.hydrate(f.owning(['s1']));

        expect(await f.owned(), {'s1'});
      });

      test('a re-add of five goes back to a removal counting none of its '
          'copies, and that removal to an entry counting one', () async {
        await f.seedConfirmed(['s1', 's2']);
        final removal = await f.park(await f.removeEntry());
        await f.add(quantity: 5);
        final readd = await f.park(await entryAdd());

        await unrecorded();
        expect(await repo.discardQueuedOp(readd.id), isTrue);

        var row = await f.row();
        expect(row.deletedAt, isNotNull);
        expect(row.quantity, 0);
        expect(await f.allCopyRows(), isEmpty);

        expect(await repo.discardQueuedOp(removal.id), isTrue);

        row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.quantity, 1, reason: 'a live entry never counts none');

        await f.hydrate(f.owning(['s1', 's2']));

        expect((await f.row()).quantity, 2);
      });

      group('a removal that emptied the entry in a replay, under a copy '
          'add that acquired it again', () {
        late SyncQueueEntry stuck;
        late SyncQueueEntry add;

        setUp(() async {
          await f.seedConfirmed(['s1', 's2']);
          final edit = await f.update(rating: 5);
          stuck = await f.removeCopy('s1');
          add = await f.addCopy();
          // s2 was removed on another device: the replay removes the entry
          // with s1, and the add brings it back with its own copy alone.
          await f.ack(edit, f.owning(['s1'], rating: 5));
          expect((await f.row()).isLocalOnly, isTrue);
          expect(await f.owned(), {f.copyIdOf(add)});
          await f.park(stuck);
          await unrecorded();
        });

        test('goes alone, and the add lands on the entry with the copy the '
            'removal no longer takes', () async {
          expect(await repo.discardQueuedOp(stuck.id), isTrue);

          expect(await f.outstandingIds(), [add.id]);
          expect((await f.row()).deletedAt, isNull);
          expect(await f.owned(), {f.copyIdOf(add)});

          await f.ackAdd(add, f.owning(['s1', 'sA'], rating: 5), made: 'sA');

          final row = await f.row();
          expect(row.quantity, 2);
          expect(row.isDirty, isFalse);
          expect(row.isLocalOnly, isFalse);
          expect(await f.owned(), {'s1', 'sA'});
        });

        test('and the add discarded after it deletes the row and moves the '
            'removal mark, so a full read brings the entry back', () async {
          await repo.discardQueuedOp(stuck.id);
          await f.park(add);
          final mark = await repo.removalMark();

          expect(await repo.discardQueuedOp(add.id), isTrue);

          expect(await f.rows(), isEmpty);
          expect(await repo.removalMark(), greaterThan(mark));

          await seedPlatformGame(db, readableBy: _kUserId);
          await f.hydrate(f.owning(['s1'], rating: 5));

          expect(await f.owned(), {'s1'});
        });
      });

      test('an entry removal that the answer to an older op shows again, '
          'with an edit made since queued right after it, goes alone: the '
          'edit stays, and its answer brings the entry back', () async {
        // A device clock that moves, so the older op is known as the one
        // delivered last.
        final f = await CollectionFixture.open();
        await f.seedConfirmed(['s1']);
        final older = await f.park(await f.update(rating: 4));
        final removal = await f.park(await f.removeEntry());
        await f.add();
        final readd = (await f.queue.getOutstandingEntries()).last;
        expect(await f.queue.claim(readd.id), isTrue);
        // The removal never landed. The re-add's answer moves past it.
        await f.ackAdd(readd, f.owning(['s1']), made: 's1');
        expect((await f.row()).deletedAt, isNull);
        final wanted = await f.update(rating: 9);
        // The older edit is retried and answered. Every op queued after it
        // is replayed over its answer, the refused removal among them.
        await f.queue.retry(older.id);
        expect(await f.queue.claim(older.id), isTrue);
        await f.ack(older, f.owning(['s1'], rating: 4));
        expect((await f.row()).deletedAt, isNotNull);
        expect(await f.outstandingIds(), [removal.id, wanted.id]);

        await f.db
            .update(f.db.gameCollectionsTable)
            .write(
              const GameCollectionsTableCompanion(serverCopy: Value(null)),
            );
        expect(await f.repo.discardQueuedOp(removal.id), isTrue);

        expect(await f.outstandingIds(), [wanted.id]);
        // Nothing stored says what the entry is without the removal, and a
        // read leaves a row waiting on an op alone.
        expect((await f.row()).deletedAt, isNotNull);
        await f.hydrate(f.owning(['s1'], rating: 4));
        expect((await f.row()).deletedAt, isNotNull);

        expect(await f.queue.claim(wanted.id), isTrue);
        await f.ack(wanted, f.owning(['s1'], rating: 9));

        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.rating, 9);
        expect(row.isDirty, isFalse);
        expect(await f.owned(), {'s1'});
        expect(await f.repo.getCollection(), hasLength(1));
      });
    });
  });
}
