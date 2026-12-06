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

/// The server's answer to an acknowledged op for the fixture platform game.
GameCollection _server({
  String id = _kServerId,
  int quantity = 1,
  int? rating,
  int? playCount,
  String? comment,
  DateTime? deletedAt,
}) => GameCollection(
  id: id,
  userId: _kUserId,
  platformGameId: kFixturePlatformGameId,
  medium: GameMedium.physical,
  quantity: quantity,
  rating: rating,
  playCount: playCount,
  comment: comment,
  deletedAt: deletedAt,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026, 2),
);

/// [row] without its record of the server's copy: a read refreshes that on a
/// row the queue owns, and writes nothing else of it (#548).
GameCollectionsTableData _unrecorded(GameCollectionsTableData row) =>
    row.copyWith(serverCopy: const Value(null));

/// An acknowledgement must not undo the ops still queued behind it (#429).
///
/// Runs the real collection repository over the real queue on one database,
/// as the probe on #429 did, so the remap, the lookup and the replay all
/// meet the same rows a drain would leave.
void main() {
  late ServerDatabase db;
  late SyncQueueRepositoryImpl queue;
  late GameCollectionRepositoryImpl repo;

  setUp(() async {
    db = inMemoryServerDatabase();
    // One fixed instant: entries then order by insertion (the rowid
    // tiebreak), which is the order the ops were made in.
    final clock = FixedClockService(DateTime.utc(2026, 10, 5, 12));
    queue = SyncQueueRepositoryImpl(db, clock, userId: _kUserId);
    repo = GameCollectionRepositoryImpl(
      db: db,
      syncQueue: queue,
      currentUserId: _kUserId,
      clock: clock,
    );
    await seedPlatformGame(db);
  });

  tearDown(() async => db.close());

  Future<GameCollectionsTableData> onlyRow() async =>
      (await db.select(db.gameCollectionsTable).get()).single;

  Future<GameCollection> add({int quantity = 1}) async =>
      (await repo.addToCollection(
        platformGameId: kFixturePlatformGameId,
        medium: GameMedium.physical,
        quantity: quantity,
      )).entry;

  Future<void> exhaust(String syncQueueId) async {
    for (var i = 0; i < SyncQueueEntry.maxRetries; i++) {
      await queue.markFailed(syncQueueId, error: 'rejected $i');
    }
  }

  group('reconcileFromServer replays the ops still queued (#429)', () {
    test('an edit queued behind the acknowledged add stays applied, '
        'and the row stays dirty', () async {
      final added = await add();
      await repo.updateCollectionEntry(id: added.id, comment: 'Edited');
      final [addOp, updateOp] = await queue.getAllEntries();

      await repo.reconcileFromServer(
        _server().snapshot,
        completedSyncQueueId: addOp.id,
      );

      final row = await onlyRow();
      expect(row.id, _kServerId);
      expect(row.comment, 'Edited');
      expect(row.isDirty, isTrue);
      expect(row.isLocalOnly, isFalse);
      expect(row.deletedAt, isNull);

      final pending = await queue.getPendingEntries();
      expect(pending.map((e) => e.id), [updateOp.id]);
      expect(
        (pending.single.operation as UpdateCollectionOperation).collectionId,
        _kServerId,
        reason: 'remapped to the server id, so its send finds the row',
      );
    });

    test('the same when the server keeps the local id', () async {
      // Today's backend always assigns its own id; this pins the client
      // branch that skips the remap.
      final added = await add();
      await repo.updateCollectionEntry(id: added.id, comment: 'Edited');
      final [addOp, _] = await queue.getAllEntries();

      await repo.reconcileFromServer(
        _server(id: added.id).snapshot,
        completedSyncQueueId: addOp.id,
      );

      final row = await onlyRow();
      expect(row.id, added.id);
      expect(row.comment, 'Edited');
      expect(row.isDirty, isTrue);
    });

    test('a removal queued behind the acknowledged add keeps the entry '
        'removed', () async {
      final added = await add();
      await repo.removeFromCollection(added.id);
      final [addOp, removeOp] = await queue.getAllEntries();

      await repo.reconcileFromServer(
        _server().snapshot,
        completedSyncQueueId: addOp.id,
      );

      expect(await repo.getCollection(), isEmpty);
      final row = await onlyRow();
      expect(row.id, _kServerId);
      expect(row.deletedAt, isNotNull);
      expect(row.isDirty, isTrue);
      expect((await queue.getPendingEntries()).map((e) => e.id), [removeOp.id]);
    });

    test('an edit that exhausts after the acknowledgement never reads '
        'as cleanly synced', () async {
      final added = await add();
      await repo.updateCollectionEntry(id: added.id, comment: 'Edited');
      final [addOp, updateOp] = await queue.getAllEntries();

      await repo.reconcileFromServer(
        _server().snapshot,
        completedSyncQueueId: addOp.id,
      );
      await exhaust(updateOp.id);

      final row = await onlyRow();
      expect(row.comment, 'Edited');
      expect(row.isDirty, isTrue);
      // The count no longer includes the edit. Surfacing an exhausted op is
      // #190's; this suite only pins that the row doesn't say "synced".
      expect(await queue.getPendingCount(), 0);
    });

    test('an edit that exhausted before the acknowledgement is still '
        'replayed', () async {
      final added = await add();
      await repo.updateCollectionEntry(id: added.id, comment: 'Edited');
      final [addOp, updateOp] = await queue.getAllEntries();
      await exhaust(updateOp.id);

      await repo.reconcileFromServer(
        _server().snapshot,
        completedSyncQueueId: addOp.id,
      );

      final row = await onlyRow();
      expect(row.comment, 'Edited');
      expect(row.isDirty, isTrue);
    });

    test('an edit a sender holds right now is replayed, and moved to the '
        'server id for its retry', () async {
      final added = await add();
      await repo.updateCollectionEntry(id: added.id, comment: 'Edited');
      final [addOp, updateOp] = await queue.getAllEntries();
      expect(await queue.claim(updateOp.id), isTrue);

      await repo.reconcileFromServer(
        _server().snapshot,
        completedSyncQueueId: addOp.id,
      );

      final row = await onlyRow();
      expect(row.comment, 'Edited');
      expect(row.isDirty, isTrue);
      final claimed = (await queue.getAllEntries()).singleWhere(
        (e) => e.id == updateOp.id,
      );
      expect(claimed.status, SyncStatus.inProgress);
      expect(
        (claimed.operation as UpdateCollectionOperation).collectionId,
        _kServerId,
      );
    });

    test('an exhausted edit keeps the row dirty through later '
        'acknowledgements, not only the first', () async {
      // The first acknowledgement moves the id. Every later one must still
      // find the exhausted op, under the server id.
      final added = await add();
      await repo.updateCollectionEntry(id: added.id, comment: 'Edited');
      final [addOp, commentOp] = await queue.getAllEntries();
      await exhaust(commentOp.id);
      await repo.reconcileFromServer(
        _server().snapshot,
        completedSyncQueueId: addOp.id,
      );

      await repo.updateCollectionEntry(id: _kServerId, rating: 5);
      final ratingOp = (await queue.getPendingEntries()).single;
      await repo.reconcileFromServer(
        _server(rating: 5).snapshot,
        completedSyncQueueId: ratingOp.id,
      );

      final row = await onlyRow();
      expect(row.rating, 5);
      expect(row.isDirty, isTrue, reason: 'the comment edit never landed');
    });

    test(
      "an update replays field by field over the server's answer",
      () async {
        final added = await add();
        await repo.updateCollectionEntry(id: added.id, favorite: true);
        final [addOp, _] = await queue.getAllEntries();

        await repo.reconcileFromServer(
          _server(playCount: 3, comment: 'From the server').snapshot,
          completedSyncQueueId: addOp.id,
        );

        final row = await onlyRow();
        expect(row.favorite, isTrue, reason: 'the queued edit');
        expect(row.playCount, 3, reason: 'server-owned, untouched by the edit');
        expect(row.comment, 'From the server');
        expect(row.quantity, 1);
      },
    );

    test("add -> remove -> add: the re-add survives the removal's own "
        'acknowledgement', () async {
      final added = await add();
      await repo.removeFromCollection(added.id);
      await add(quantity: 3);
      final [addOp, removeOp, ...] = await queue.getAllEntries();

      await repo.reconcileFromServer(
        _server().snapshot,
        completedSyncQueueId: addOp.id,
      );

      var row = await onlyRow();
      expect(row.deletedAt, isNull);
      expect(row.quantity, 3);
      expect(row.isDirty, isTrue);
      expect(
        row.isLocalOnly,
        isTrue,
        reason:
            "a re-add the server has not seen; without it the removal's "
            'acknowledgement purges the row',
      );

      await repo.reconcileFromServer(
        _server(deletedAt: DateTime.utc(2026, 3)).snapshot,
        completedSyncQueueId: removeOp.id,
      );

      final live = await repo.getCollection();
      expect(live, hasLength(1));
      expect(live.single.quantity, 3);
      row = await onlyRow();
      expect(row.isLocalOnly, isTrue);
    });

    test('acknowledging the last queued op leaves the row clean', () async {
      final added = await add();
      await repo.updateCollectionEntry(id: added.id, comment: 'Edited');
      final [addOp, updateOp] = await queue.getAllEntries();

      await repo.reconcileFromServer(
        _server().snapshot,
        completedSyncQueueId: addOp.id,
      );
      await repo.reconcileFromServer(
        _server(comment: 'Edited').snapshot,
        completedSyncQueueId: updateOp.id,
      );

      final row = await onlyRow();
      expect(row.comment, 'Edited');
      expect(row.isDirty, isFalse);
      expect(row.isLocalOnly, isFalse);
    });

    test('an op older than the acknowledged one keeps the row dirty but is '
        'not replayed over it', () async {
      // Replaying the exhausted rating 9 over the server's answer to the
      // newer rating 7 would show a value neither the server holds nor the
      // user last chose. The row still says it isn't synced.
      final mark = await repo.removalMark();
      await repo.mergeFromServer([
        _server(rating: 5).snapshot,
      ], removalsSince: mark);
      await repo.updateCollectionEntry(id: _kServerId, rating: 9);
      await repo.updateCollectionEntry(id: _kServerId, rating: 7);
      final [olderOp, newerOp] = await queue.getAllEntries();
      await exhaust(olderOp.id);

      await repo.reconcileFromServer(
        _server(rating: 7).snapshot,
        completedSyncQueueId: newerOp.id,
      );

      final row = await onlyRow();
      expect(row.rating, 7);
      expect(row.isDirty, isTrue);
    });

    test('a second acknowledgement of one op replays only what was queued '
        'after it', () async {
      // An expired lease lets one op be delivered twice. By the second
      // acknowledgement the first has completed it, so it is no longer
      // outstanding; it must still be placed among the others, or the
      // exhausted 'Two' is replayed over the server's 'Five'.
      final mark = await repo.removalMark();
      await repo.mergeFromServer([_server().snapshot], removalsSince: mark);
      await repo.updateCollectionEntry(id: _kServerId, comment: 'Two');
      await repo.updateCollectionEntry(id: _kServerId, comment: 'Five');
      await repo.updateCollectionEntry(id: _kServerId, rating: 4);
      final [olderOp, deliveredTwice, _] = await queue.getAllEntries();
      await exhaust(olderOp.id);

      await repo.reconcileFromServer(
        _server(comment: 'Five').snapshot,
        completedSyncQueueId: deliveredTwice.id,
      );
      await repo.reconcileFromServer(
        _server(comment: 'Five').snapshot,
        completedSyncQueueId: deliveredTwice.id,
      );

      final row = await onlyRow();
      expect(row.comment, 'Five');
      expect(row.rating, 4, reason: 'the newer edit is still replayed');
      expect(row.isDirty, isTrue);
    });

    test('an acknowledgement that cannot name its op leaves the row dirty '
        'while that op is queued', () async {
      await add();

      await repo.reconcileFromServer(_server().snapshot);

      final row = await onlyRow();
      expect(row.quantity, 1);
      expect(row.isDirty, isTrue);
    });
  });

  group('copies (#1134)', () {
    late CollectionFixture f;

    setUp(() => f = CollectionFixture.over(db, queue: queue, repo: repo));

    /// The entry add of a game added just now, with the copy adds behind it.
    Future<List<SyncQueueEntry>> addFresh({int quantity = 1}) async {
      await f.add(quantity: quantity);
      return queue.getOutstandingEntries();
    }

    test('a retried copy add is counted once', () async {
      await f.seedConfirmed(['s1']);
      final first = await f.addCopy();
      final second = await f.addCopy();

      // The first attempt's answer was lost. The retry is answered with the
      // copy that attempt made, which the entry holds by now.
      await f.ackAdd(first, f.owning(['s1', 'sA']), made: 'sA');

      expect((await f.row()).quantity, 3, reason: "the server's two and one");
      expect(await f.owned(), {'s1', 'sA', f.copyIdOf(second)});
      expect((await f.row()).isDirty, isTrue);
      expect(await f.outstandingIds(), [second.id]);

      // A second delivery of the same add is acknowledged the same way.
      await f.ackAdd(first, f.owning(['s1', 'sA']), made: 'sA');

      expect((await f.row()).quantity, 3);
      expect(await f.owned(), {'s1', 'sA', f.copyIdOf(second)});
    });

    test('a stuck copy add ahead of the acknowledged one is not '
        'replayed', () async {
      await f.seedConfirmed(['s1']);
      final stuck = await f.exhaust(await f.addCopy());
      final later = await f.addCopy();

      await f.ackAdd(later, f.owning(['s1', 's2']), made: 's2');

      final row = await f.row();
      expect(row.quantity, 2, reason: "the server's, without the stuck copy");
      expect(await f.owned(), {'s1', 's2'});
      expect(row.isDirty, isTrue, reason: 'the stuck add never landed');
      expect(await f.outstandingIds(), [stuck.id]);
    });

    test("a copy add's own copy gives way to the server's, with what the "
        'server says of it', () async {
      await f.seedConfirmed(['s1']);
      final add = await f.addCopy(draft: const CopyDraft(note: 'Mine'));
      final answer = f.server().withCopies([
        serverCopy('s1'),
        serverCopy('sA', note: 'Mine'),
      ]);

      await f.ackAdd(add, answer, made: 'sA');

      final row = await f.row();
      expect(row.quantity, 2);
      expect(row.isDirty, isFalse);
      final copies = await f.copyRows();
      expect(copies.map((copy) => copy.id), ['s1', 'sA']);
      expect(copies.every((copy) => !copy.isLocalOnly), isTrue);
      expect(copies.last.note, 'Mine');
      expect(repo.reconciledCopyId(f.copyIdOf(add)), 'sA');
    });

    test("a removal queued against a local copy names the server's after "
        'the add lands', () async {
      await f.seedConfirmed(['s1']);
      final add = await f.addCopy();
      final removal = await f.removeCopy(
        f.copyIdOf(add),
        removedOn: PartialDate.day(2026, 10, 3),
        reason: GameRemovalReason.sold,
      );

      await f.ackAdd(add, f.owning(['s1', 'sA']), made: 'sA');

      final op = (await f.queued(removal.id)).operation as RemoveCopyOperation;
      expect(op.copyId, 'sA');
      expect(op.collectionId, _kServerId);
      expect(op.removedOn, PartialDate.day(2026, 10, 3));
      expect(op.reason, GameRemovalReason.sold);
      // And the copy the user removed is no more owned here than before.
      expect(await f.owned(), {'s1'});
      expect(await f.beingRemoved(), {'sA'});
      expect((await f.row()).quantity, 1);
    });

    test('one naming a copy the server never made is completed unsent, and '
        "the entry shows the server's copies", () async {
      final [entryAdd] = await addFresh();
      final local = await f.row();
      final removal = await f.removeCopy(
        f.copyIdOf(entryAdd),
        from: local.id,
      );
      expect((await f.row()).deletedAt, isNotNull);

      // Another device had added the game, with two copies: the add made
      // none.
      await f.ackAdd(entryAdd, f.owning(['o1', 'o2']), made: null);

      expect((await f.queued(removal.id)).status, SyncStatus.completed);
      expect(await f.outstandingIds(), isEmpty);
      final row = await f.row();
      expect(row.id, _kServerId);
      expect(row.deletedAt, isNull);
      expect(row.quantity, 2);
      expect(row.isDirty, isFalse);
      expect(await f.owned(), {'o1', 'o2'});
      expect(await f.beingRemoved(), isEmpty);
      expect(repo.reconciledCopyId(f.copyIdOf(entryAdd)), isNull);
    });

    test('an entry moving to the server id keeps its queued copies', () async {
      final [entryAdd, second, third] = await addFresh(quantity: 3);
      final local = await f.row();
      final before = await f.copyRows(local.id);

      await f.ackAdd(entryAdd, f.owning(['s1']), made: 's1');

      final row = await f.row();
      expect(row.id, _kServerId);
      expect(row.quantity, 3);
      expect(row.isLocalOnly, isFalse);
      expect(row.isDirty, isTrue);
      expect(await f.copyRows(local.id), isEmpty);
      final queuedCopies = {f.copyIdOf(second), f.copyIdOf(third)};
      expect(await f.owned(), {'s1', ...queuedCopies});
      // Each is the row its add wrote, under the entry it moved to.
      expect(
        (await f.copyRows()).where((copy) => copy.isLocalOnly).toList(),
        [
          for (final copy in before)
            if (queuedCopies.contains(copy.id))
              copy.copyWith(entryId: _kServerId),
        ],
      );
      expect(
        (await f.ops()).map((op) => (op as AddCopyOperation).collectionId),
        [_kServerId, _kServerId],
      );
      // A screen still watching the local id reads them where they went.
      expect(
        (await repo.watchCopies(local.id).first).map((copy) => copy.id).toSet(),
        {'s1', ...queuedCopies},
      );
    });

    test('a removal made offline keeps its day through the entry moving and '
        'the copy moving', () async {
      final [entryAdd, copyAdd] = await addFresh(quantity: 2);
      final local = await f.row();
      final removal = await f.removeCopy(
        f.copyIdOf(copyAdd),
        from: local.id,
        removedOn: PartialDate.day(2026, 11, 20),
        reason: GameRemovalReason.gifted,
      );

      await f.ackAdd(entryAdd, f.owning(['s1']), made: 's1');
      await f.ackAdd(copyAdd, f.owning(['s1', 's2']), made: 's2');

      expect(
        (await f.queued(removal.id)).payload,
        RemoveCopyOperation(
          collectionId: _kServerId,
          copyId: 's2',
          removedOn: PartialDate.day(2026, 11, 20),
          reason: GameRemovalReason.gifted,
        ).serialized,
      );
      expect(await f.owned(), {'s1'});
    });

    test('a copy added and removed before either is sent leaves no copy, '
        'and removes the entry with it when it was the only one', () async {
      final [entryAdd] = await addFresh();
      final local = await f.row();
      final removal = await f.removeCopy(f.copyIdOf(entryAdd), from: local.id);

      await f.ackAdd(entryAdd, f.owning(['s1']), made: 's1');

      final row = await f.row();
      expect(row.deletedAt, isNotNull, reason: 'its only copy is removed');
      expect(row.quantity, 0);
      expect(row.isDirty, isTrue);
      expect(await f.owned(), isEmpty);
      expect(
        ((await f.queued(removal.id)).operation as RemoveCopyOperation).copyId,
        's1',
      );
      expect(await repo.getCollection(), isEmpty);
    });

    test('a removal of the last copy leaves the entry a copy another device '
        'added since', () async {
      await f.seedConfirmed(['s1']);
      final edit = await f.update(rating: 6);
      await f.removeCopy('s1');
      expect((await f.row()).deletedAt, isNotNull);

      await f.ack(edit, f.owning(['s1', 's2'], rating: 6));

      final row = await f.row();
      expect(row.deletedAt, isNull);
      expect(row.quantity, 1);
      expect(await f.owned(), {'s2'});
      expect(await f.beingRemoved(), {'s1'});
    });

    test('the copies changed on another device: the entry ends as the '
        'server has it, with the queued ops over it', () async {
      await f.seedConfirmed(['s1', 's2']);
      final edit = await f.update(comment: 'Edited');
      final removal = await f.removeCopy('s1');
      final add = await f.addCopy();

      // Meanwhile s1 was removed there, and s3 added.
      await f.ack(edit, f.owning(['s2', 's3'], comment: 'Edited'));

      final row = await f.row();
      expect(row.quantity, 3);
      expect(await f.owned(), {'s2', 's3', f.copyIdOf(add)});
      expect(await f.beingRemoved(), isEmpty, reason: 's1 is gone already');
      expect(row.isDirty, isTrue);
      expect(await f.outstandingIds(), [removal.id, add.id]);
    });

    test('a replay applies a clear', () async {
      await f.seedConfirmed(['s1'], rating: 7, comment: 'Mine');
      final edit = await f.update(comment: 'Edited');
      await f.update(clear: {ClearableEntryField.rating});

      await f.ack(edit, f.owning(['s1'], rating: 7, comment: 'Edited'));

      final row = await f.row();
      expect(row.rating, isNull);
      expect(row.comment, 'Edited');
    });

    test('a later set beats an earlier clear', () async {
      await f.seedConfirmed(['s1'], rating: 7, comment: 'Mine');
      final edit = await f.update(favorite: true);
      await f.update(clear: {ClearableEntryField.comment});
      await f.update(comment: 'Later');

      await f.ack(edit, f.owning(['s1'], rating: 7, comment: 'Mine'));

      expect((await f.row()).comment, 'Later');
    });

    test('an acknowledgement that cannot name its op replays every copy op '
        'still queued', () async {
      await f.seedConfirmed(['s1', 's2']);
      final add = await f.addCopy();
      await f.removeCopy('s2');

      await repo.reconcileFromServer(f.owning(['s1', 's2']));

      expect(await f.owned(), {'s1', f.copyIdOf(add)});
      expect(await f.beingRemoved(), {'s2'});
      expect((await f.row()).quantity, 2);
    });

    test('an acknowledgement with nothing left queued stores the copies '
        'clean', () async {
      await f.seedConfirmed(['s1']);
      final removal = await f.removeCopy('s1');

      // Another device had added s2, so the entry outlives the removal.
      await f.ack(removal, f.owning(['s2']));

      final row = await f.row();
      expect(row.isDirty, isFalse);
      expect(row.deletedAt, isNull);
      expect(row.quantity, 1);
      expect((await f.copyRows()).map((copy) => copy.id), ['s2']);
    });

    group('a second delivery, a discard and a late answer', () {
      test('a second acknowledgement of an add keeps the removal queued '
          "since against the server's copy", () async {
        await f.seedConfirmed(['s1']);
        final add = await f.addCopy();
        await f.ackAdd(add, f.owning(['s1', 'sA']), made: 'sA');
        final removal = await f.removeCopy('sA');

        // Delivered twice: the second answer still shows the copy owned.
        await f.ackAdd(add, f.owning(['s1', 'sA']), made: 'sA');

        expect(await f.beingRemoved(), {'sA'});
        expect(await f.owned(), {'s1'});
        expect((await f.row()).quantity, 1);
        expect(
          ((await f.queued(removal.id)).operation as RemoveCopyOperation)
              .copyId,
          'sA',
        );
      });

      test('the answer to an add discarded meanwhile stores what the server '
          'made of it', () async {
        await f.seedConfirmed(['s1']);
        final add = await f.park(await f.addCopy());
        expect(await repo.discardQueuedOp(add.id), isTrue);

        // The attempt before it was parked reached the server after all.
        await f.ackAdd(add, f.owning(['s1', 'sA']), made: 'sA');

        final row = await f.row();
        expect(row.quantity, 2);
        expect(row.isDirty, isFalse);
        expect(await f.owned(), {'s1', 'sA'});
        expect(await f.outstandingIds(), isEmpty);
      });

      test('an add acknowledged twice, the second time with no copy of its '
          'own, completes nothing it already sent', () async {
        await f.seedConfirmed(['s1']);
        final add = await f.addCopy();
        await f.ackAdd(add, f.owning(['s1', 'sA']), made: 'sA');
        final removal = await f.removeCopy('sA');

        await f.ackAdd(add, f.owning(['s1', 'sA']), made: null);

        expect((await f.queued(removal.id)).status, SyncStatus.pending);
        expect(await f.beingRemoved(), {'sA'});
      });
    });

    group('a removal made on another device', () {
      test('purges the entry under queued copy ops when nothing local-only '
          'stands', () async {
        await f.seedConfirmed(['s1', 's2']);
        final edit = await f.update(rating: 6);
        final removal = await f.removeCopy('s1');

        await f.ack(edit, f.removed());

        expect(await f.rows(), isEmpty);
        expect(await f.allCopyRows(), isEmpty);
        expect(await f.outstandingIds(), [removal.id]);
      });

      test('a re-add is spared, with its copies', () async {
        await f.seedConfirmed(['s1']);
        final removal = await f.removeEntry();
        await f.add(quantity: 2);

        await f.ack(removal, f.removed());

        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.isLocalOnly, isTrue);
        expect(row.quantity, 2);
        expect(await f.owned(), hasLength(2));
        expect((await f.copyRows()).every((copy) => copy.isLocalOnly), isTrue);
      });

      test('keeps the entry, as one the server has yet to see, under a copy '
          'add still queued', () async {
        await f.seedConfirmed(['s1', 's2'], rating: 7);
        final edit = await f.update(comment: 'Edited');
        final add = await f.addCopy(draft: const CopyDraft(note: 'New'));

        await f.ack(edit, f.removed());

        final row = await f.row();
        expect(row.id, _kServerId);
        expect(row.deletedAt, isNull);
        expect(row.isLocalOnly, isTrue);
        expect(row.isDirty, isTrue);
        expect(row.quantity, 1);
        final copy = (await f.copyRows()).single;
        expect(copy.id, f.copyIdOf(add));
        expect(copy.note, 'New');
        expect(copy.isLocalOnly, isTrue);
        expect(await repo.getLocalOnlyIds(), {_kServerId});
        expect(await f.outstandingIds(), [add.id]);

        // The add acquires the entry again, and its answer settles the row.
        await f.ackAdd(add, f.owning(['sA']), made: 'sA');

        final settled = await f.row();
        expect(settled.isLocalOnly, isFalse);
        expect(settled.isDirty, isFalse);
        expect(settled.quantity, 1);
        expect(await f.owned(), {'sA'});
      });

      test('keeps it, removed, while a copy add is queued whose copy is '
          'removed again: that add will acquire it on the server', () async {
        await f.seedConfirmed(['s1']);
        final edit = await f.update(comment: 'Edited');
        final add = await f.addCopy();
        await f.removeCopy('s1');
        final removal = await f.removeCopy(f.copyIdOf(add));

        await f.ack(edit, f.removed());

        final row = await f.row();
        expect(row.id, _kServerId);
        expect(row.deletedAt, isNotNull);
        expect(row.isDirty, isTrue);
        expect(row.isLocalOnly, isTrue);
        expect(row.quantity, 0);
        expect(await f.owned(), isEmpty);
        expect(await f.beingRemoved(), {f.copyIdOf(add)});
        expect(await repo.getCollection(), isEmpty);
        expect(await f.outstandingIds(), hasLength(3));
        // The game it names is still cached, and the queued ops have a title.
        expect(await db.select(db.platformGamesTable).get(), hasLength(1));
        expect(await repo.titleOf(_kServerId), 'Test Game');

        // The add lands, acquiring the entry again with its copy. Its answer
        // is stored, and the removal queued for that copy still stands.
        await f.ackAdd(add, f.owning(['sA']), made: 'sA');

        final acquired = await f.row();
        expect(acquired.deletedAt, isNotNull, reason: 'its copy is removed');
        expect(acquired.isLocalOnly, isFalse);
        expect(await f.beingRemoved(), {'sA'});
        expect(
          ((await f.queued(removal.id)).operation as RemoveCopyOperation)
              .copyId,
          'sA',
        );
      });

      test('on this device alone: a copy removed, the game added again and '
          'that copy removed too leaves the re-add an entry to land '
          'on', () async {
        await f.seedConfirmed(['s1']);
        final removal = await f.removeCopy('s1');
        await f.add();
        final readd = (await queue.getOutstandingEntries()).last;
        final second = await f.removeCopy(f.copyIdOf(readd));

        // The first removal lands: the server's entry is removed with it.
        await f.ack(removal, f.removed());

        final row = await f.row();
        expect(row.deletedAt, isNotNull);
        expect(row.isDirty, isTrue);
        expect(await db.select(db.platformGamesTable).get(), hasLength(1));

        await f.ackAdd(readd, f.owning(['s2']), made: 's2');

        expect((await f.row()).deletedAt, isNotNull);
        expect(await f.beingRemoved(), {'s2'});
        expect(await f.outstandingIds(), [second.id]);

        // And the second removal lands: nothing is left.
        await f.ack(second, f.removed());

        expect(await f.rows(), isEmpty);
        expect(await f.outstandingIds(), isEmpty);
      });

      test('on this device alone, with whole entries: removed, added again '
          'and removed again leaves the re-add an entry to land on', () async {
        await f.seedConfirmed(['s1']);
        final first = await f.removeEntry();
        await f.add();
        final readd = (await queue.getOutstandingEntries()).last;
        final second = await f.removeEntry();

        await f.ack(first, f.removed());

        final row = await f.row();
        expect(row.deletedAt, isNotNull);
        expect(row.isDirty, isTrue);
        expect(await db.select(db.platformGamesTable).get(), hasLength(1));

        await f.ackAdd(readd, f.owning(['s2']), made: 's2');

        // The second removal marks no copy: the removed entry hides the one
        // the re-add made, and counts it.
        final removedAgain = await f.row();
        expect(removedAgain.deletedAt, isNotNull);
        expect(removedAgain.quantity, 1);
        expect(await f.owned(), {'s2'});
        expect(await f.beingRemoved(), isEmpty);
        expect(await repo.watchCopies(_kServerId).first, isEmpty);
        expect(await f.outstandingIds(), [second.id]);

        await f.ack(second, f.removed());

        expect(await f.rows(), isEmpty);
      });

      test('keeps it, removed, under a stuck copy add queued before the '
          'acknowledged op, so a retry of that add has an entry and a '
          'title', () async {
        await f.seedConfirmed(['s1']);
        final stuck = await f.park(await f.addCopy());
        final edit = await f.update(rating: 5);

        await f.ack(edit, f.removed());

        final row = await f.row();
        expect(row.deletedAt, isNotNull);
        expect(row.isDirty, isTrue);
        expect(row.isLocalOnly, isTrue);
        expect(
          await f.allCopyRows(),
          isEmpty,
          reason: 'a stuck add shows none',
        );
        expect(await db.select(db.platformGamesTable).get(), hasLength(1));
        expect(await repo.titleOf(_kServerId), 'Test Game');

        await queue.retry(stuck.id);
        await f.ackAdd(stuck, f.owning(['s2']), made: 's2');

        final settled = await f.row();
        expect(settled.deletedAt, isNull);
        expect(settled.isDirty, isFalse);
        expect(settled.isLocalOnly, isFalse);
        expect(await f.owned(), {'s2'});
      });

      test('a read leaves an entry kept for a queued add alone: neither its '
          'tombstone nor a live copy read before the removal purges or '
          'replaces it', () async {
        await f.seedConfirmed(['s1']);
        final stuck = await f.park(await f.addCopy());
        final edit = await f.update(rating: 5);
        // Asked for before the removal is confirmed here.
        final askedBefore = await repo.removalMark();
        await f.ack(edit, f.removed());
        final kept = await f.row();

        await f.hydrate(f.removed());
        await repo.mergeFromServer([
          f.owning(['s1']),
        ], removalsSince: askedBefore);

        expect(await f.row(), kept);
        expect(await db.select(db.platformGamesTable).get(), hasLength(1));
        expect(await f.outstandingIds(), [stuck.id]);
      });

      test('a read that finds an entry kept for a stuck add owned again '
          'stores it, so the game is back in the collection', () async {
        await f.seedConfirmed(['s1']);
        final stuck = await f.park(await f.addCopy());
        final edit = await f.update(rating: 5);
        await f.ack(edit, f.removed());
        expect(await repo.getCollection(), isEmpty);

        // Added again on another device since.
        await f.hydrate(f.owning(['s7'], updatedAt: DateTime.utc(2026, 9)));

        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.isLocalOnly, isFalse);
        expect(row.isDirty, isTrue, reason: 'the add is still queued');
        // As after any acknowledgement, the copy of an add stuck before the
        // op delivered last is not shown.
        expect(row.quantity, 1);
        expect(await f.owned(), {'s7'});
        expect(await repo.getCollection(), hasLength(1));

        // And discarding the stuck add leaves the entry as the server has it.
        expect(await repo.discardQueuedOp(stuck.id), isTrue);

        expect((await f.row()).quantity, 1);
        expect((await f.row()).isDirty, isFalse);
        expect(await f.owned(), {'s7'});
      });

      // The row is dirty and local-only while its add is still going to be
      // sent, as any other is, and that add's answer is newer than any read
      // made before it. A read stored over it would show a game the user
      // removed, and would take the add's own copy for one that was there
      // before it.
      group('a removed entry kept for an add that is still to be sent is '
          'left to it, though a read finds it owned again', () {
        /// The entry removed here and added again with a copy that was then
        /// removed, with the first removal confirmed: kept, removed.
        Future<SyncQueueEntry> keptForEntryAdd() async {
          await f.seedConfirmed(['s1']);
          final gone = await f.removeEntry();
          await f.add();
          final readd = (await queue.getOutstandingEntries()).last;
          await f.removeCopy(f.copyIdOf(readd));
          await f.ack(gone, f.removed());
          return readd;
        }

        /// The entry removed on another device while a copy was added to it
        /// and removed again here: kept, removed.
        Future<SyncQueueEntry> keptForCopyAdd() async {
          await f.seedConfirmed(['s1']);
          final edit = await f.update(rating: 5);
          final add = await f.addCopy();
          await f.removeCopy(f.copyIdOf(add));
          await f.ack(edit, f.removed());
          return add;
        }

        /// Added again on another device since.
        CollectionEntrySnapshot ownedAgain() =>
            f.owning(['s7'], updatedAt: DateTime.utc(2026, 9));

        for (final (kind, kept) in [
          ('an entry add', keptForEntryAdd),
          ('a copy add', keptForCopyAdd),
        ]) {
          test('$kind, waiting its turn', () async {
            final add = await kept();
            final row = await f.row();
            final copies = await f.copyRows();
            expect(row.deletedAt, isNotNull);
            expect(row.isLocalOnly, isTrue);

            await f.hydrate(ownedAgain());

            expect(_unrecorded(await f.row()), _unrecorded(row));
            expect(await f.copyRows(), copies);

            // Its answer settles the row, and the removal of its copy.
            await f.ackAdd(add, f.owning(['s7', 's8']), made: 's8');

            final settled = await f.row();
            expect(settled.deletedAt, isNull);
            expect(settled.isLocalOnly, isFalse);
            expect(await f.owned(), {'s7'});
            expect(await f.beingRemoved(), {'s8'});
          });

          test('$kind, being sent', () async {
            final add = await kept();
            expect(await queue.claim(add.id), isTrue);
            final row = await f.row();

            await f.hydrate(ownedAgain());

            expect(_unrecorded(await f.row()), _unrecorded(row));
          });

          test('$kind, failed with retries left', () async {
            final add = await kept();
            await queue.markFailed(add.id, error: 'timeout');
            final row = await f.row();

            await f.hydrate(ownedAgain());

            expect(_unrecorded(await f.row()), _unrecorded(row));
          });

          test('$kind, until it is parked: the next read stores the '
              'entry', () async {
            final add = await kept();
            await f.hydrate(ownedAgain());
            expect((await f.row()).deletedAt, isNotNull);

            await f.park(add);
            await f.hydrate(ownedAgain());

            final row = await f.row();
            expect(row.deletedAt, isNull);
            expect(row.isLocalOnly, isFalse);
            expect(row.isDirty, isTrue);
            expect(await f.owned(), {'s7'});
            expect(await repo.getCollection(), hasLength(1));
          });

          test('$kind, until its retries run out', () async {
            final add = await kept();

            await f.exhaust(add);
            await f.hydrate(ownedAgain());

            expect((await f.row()).deletedAt, isNull);
            expect(await f.owned(), {'s7'});
          });

          test('$kind, and again once it is retried before a read', () async {
            final add = await kept();
            await f.park(add);
            expect(await queue.retry(add.id), isTrue);
            final row = await f.row();

            await f.hydrate(ownedAgain());

            expect(_unrecorded(await f.row()), _unrecorded(row));
          });
        }

        test('a copy add that goes out past a stuck one counts', () async {
          await f.seedConfirmed(['s1']);
          await f.park(await f.addCopy());
          final edit = await f.update(rating: 5);
          final second = await f.addCopy();
          await f.removeCopy(f.copyIdOf(second));
          await f.ack(edit, f.removed());
          final row = await f.row();
          expect(row.deletedAt, isNotNull);

          await f.hydrate(ownedAgain());

          expect(_unrecorded(await f.row()), _unrecorded(row));
        });

        test("and past the removal of that one's copy, which waits for "
            'it', () async {
          await f.seedConfirmed(['s1']);
          final stuck = await f.park(await f.addCopy());
          await f.removeCopy(f.copyIdOf(stuck));
          final edit = await f.update(rating: 5);
          final second = await f.addCopy();
          await f.removeCopy(f.copyIdOf(second));
          await f.ack(edit, f.removed());
          final row = await f.row();
          expect(row.deletedAt, isNotNull);

          await f.hydrate(ownedAgain());

          expect(_unrecorded(await f.row()), _unrecorded(row));
        });

        test('an entry add behind any other removal counts', () async {
          await f.seedConfirmed(['s1', 's2']);
          await f.park(await f.addCopy());
          final first = await f.removeCopy('s1');
          await f.removeCopy('s2');
          await f.ack(first, f.owning(['s2']));
          await f.add();
          final readd = (await queue.getOutstandingEntries()).last;
          await f.removeCopy(f.copyIdOf(readd));
          final row = await f.row();
          expect(row.deletedAt, isNotNull);
          expect(row.isLocalOnly, isTrue);

          await f.hydrate(
            f.owning(['s2', 's7'], updatedAt: DateTime.utc(2026, 9)),
          );

          expect(_unrecorded(await f.row()), _unrecorded(row));
        });

        test('a copy add that waits behind a stuck entry add does '
            'not', () async {
          await f.seedConfirmed(['s1']);
          final gone = await f.removeEntry();
          await f.add(quantity: 2);
          final [_, readd, copyAdd] = await queue.getOutstandingEntries();
          await f.removeCopy(f.copyIdOf(readd));
          await f.removeCopy(f.copyIdOf(copyAdd));
          await f.ack(gone, f.removed());
          await f.park(readd);
          expect((await f.row()).deletedAt, isNotNull);

          await f.hydrate(ownedAgain());

          final row = await f.row();
          expect(row.deletedAt, isNull);
          expect(await f.owned(), {'s7'});
          expect(await f.beingRemoved(), {f.copyIdOf(copyAdd)});
        });

        test('an entry add that waits behind the removal of a stuck '
            "add's copy does not", () async {
          await f.seedConfirmed(['s1']);
          final stuck = await f.park(await f.addCopy());
          await f.removeCopy(f.copyIdOf(stuck));
          final gone = await f.removeCopy('s1');
          await f.add();
          final readd = (await queue.getOutstandingEntries()).last;
          await f.removeCopy(f.copyIdOf(readd));
          await f.ack(gone, f.removed());
          expect((await f.row()).deletedAt, isNotNull);

          await f.hydrate(ownedAgain());

          expect((await f.row()).deletedAt, isNull);
          expect(await f.owned(), {'s7'});
        });

        test('an entry add right behind a stuck one goes out, and counts: '
            'it names the game, not the entry', () async {
          await f.seedConfirmed(['s1']);
          final gone = await f.removeCopy('s1');
          await f.add();
          final first = (await queue.getOutstandingEntries()).last;
          // Added again on another device before the removal landed, so the
          // entry is confirmed, and a removal of it goes out past the add.
          await f.ack(gone, f.owning(['s9']));
          await f.park(first);
          final goneAgain = await f.removeEntry();
          await f.ack(goneAgain, f.removed());
          await f.add();
          final second = (await queue.getOutstandingEntries()).last;
          await f.removeCopy(f.copyIdOf(second));
          final row = await f.row();
          expect(row.deletedAt, isNotNull);
          expect(row.isLocalOnly, isTrue);

          // The second landed, its answer lost: the copy read is its own.
          await f.hydrate(
            f.owning(['s10'], updatedAt: DateTime.utc(2026, 9)),
          );

          expect(_unrecorded(await f.row()), _unrecorded(row));
          expect(await repo.getCollection(), isEmpty);
        });

        test('a copy add behind an entry add that waits does not, and the '
            'mark moves for a read left to it before', () async {
          await f.seedConfirmed(['s1']);
          final stuck = await f.addCopy();
          await f.removeCopy(f.copyIdOf(stuck));
          final gone = await f.removeCopy('s1');
          await f.add(quantity: 2);
          final [readd, copyAdd] = (await queue.getOutstandingEntries())
              .skip(3)
              .toList();
          await f.removeCopy(f.copyIdOf(readd));
          await f.removeCopy(f.copyIdOf(copyAdd));
          await f.ack(gone, f.removed());
          final row = await f.row();
          expect(row.deletedAt, isNotNull);
          await f.hydrate(ownedAgain());
          expect(
            _unrecorded(await f.row()),
            _unrecorded(row),
            reason: 'the first add is to be sent',
          );
          final mark = await repo.removalMark();

          await f.park(stuck);

          expect(await repo.removalMark(), greaterThan(mark));
          await f.hydrate(ownedAgain());
          expect((await f.row()).deletedAt, isNull);
          expect(await f.owned(), {'s7'});
        });

        group('and the read is not lost', () {
          test('the mark moves once the add is stuck, so the next read is of '
              'everything, and moves no further', () async {
            final add = await keptForEntryAdd();
            await f.hydrate(ownedAgain());
            final mark = await repo.removalMark();
            expect(await repo.removalMark(), mark, reason: 'still to be sent');

            await f.park(add);

            final moved = await repo.removalMark();
            expect(moved, greaterThan(mark));
            expect(await repo.removalMark(), moved);
          });

          test('nor once the add is answered', () async {
            final add = await keptForEntryAdd();
            await f.hydrate(ownedAgain());
            final mark = await repo.removalMark();
            await f.ackAdd(add, f.owning(['s7', 's8']), made: 's8');

            expect(await repo.removalMark(), mark);
          });

          test('nor when another tab discards the add: the row goes back to '
              'the entry the read found, which it recorded', () async {
            final add = await keptForEntryAdd();
            await f.hydrate(ownedAgain());
            final mark = await repo.removalMark();
            await f.park(add);

            expect(await f.otherTab().discardQueuedOp(add.id), isTrue);

            final row = await f.row();
            expect(row.deletedAt, isNull);
            expect(row.isDirty, isFalse);
            expect(row.isLocalOnly, isFalse);
            expect(await f.owned(), {'s7'});
            expect(await repo.removalMark(), mark);
          });

          test('the mark moves when another tab discards the add of a row '
              'that recorded no copy, and the row with it', () async {
            final add = await keptForEntryAdd();
            await f.hydrate(ownedAgain());
            final mark = await repo.removalMark();
            await f.park(add);
            // As on a row that was dirty before rows recorded one (#548).
            await db
                .update(db.gameCollectionsTable)
                .write(
                  const GameCollectionsTableCompanion(serverCopy: Value(null)),
                );

            expect(await f.otherTab().discardQueuedOp(add.id), isTrue);

            expect(await f.rows(), isEmpty);
            expect(await repo.removalMark(), greaterThan(mark));
          });

          test('nor is it when the game is added again in between, and that '
              'copy removed too', () async {
            final add = await keptForEntryAdd();
            await f.hydrate(ownedAgain());
            await f.add();
            final again = (await queue.getOutstandingEntries()).last;
            expect((await f.row()).deletedAt, isNull);
            final mark = await repo.removalMark();
            await f.removeCopy(f.copyIdOf(again));
            expect(await repo.removalMark(), mark, reason: 'still to be sent');

            await f.park(add);

            expect(await repo.removalMark(), greaterThan(mark));
          });

          test('nor is it when that happens with the add stuck '
              'already', () async {
            final add = await keptForEntryAdd();
            await f.hydrate(ownedAgain());
            await f.add();
            final again = (await queue.getOutstandingEntries()).last;
            await f.park(add);
            // Live, the entry hides nothing yet.
            final mark = await repo.removalMark();

            await f.removeCopy(f.copyIdOf(again));

            expect(await repo.removalMark(), greaterThan(mark));
          });

          test('a removed entry no read found owned moves no mark when its '
              'add gets stuck', () async {
            final add = await keptForEntryAdd();
            await f.hydrate(f.removed());
            final mark = await repo.removalMark();

            await f.park(add);

            expect(await repo.removalMark(), mark);
          });

          test('one kept out twice moves the mark each time its add gets '
              'stuck', () async {
            final add = await keptForEntryAdd();
            await f.hydrate(ownedAgain());
            await f.park(add);
            final first = await repo.removalMark();
            await queue.retry(add.id);
            await f.hydrate(ownedAgain());
            expect((await f.row()).deletedAt, isNotNull);

            await f.park(add);

            expect(await repo.removalMark(), greaterThan(first));
          });
        });
      });

      test('a read leaves an entry kept live for a queued add as it is, '
          "though the server's is owned again: that add's answer brings "
          'it', () async {
        await f.seedConfirmed(['s1']);
        final edit = await f.update(rating: 5);
        final add = await f.addCopy();
        await f.ack(edit, f.removed());
        final kept = await f.row();
        final copies = await f.copyRows();
        expect(kept.deletedAt, isNull);
        expect(kept.isLocalOnly, isTrue);

        // Added again on another device since.
        await f.hydrate(f.owning(['s7'], updatedAt: DateTime.utc(2026, 9)));

        expect(_unrecorded(await f.row()), _unrecorded(kept));
        expect(await f.copyRows(), copies);

        await f.ackAdd(add, f.owning(['s7', 's8']), made: 's8');

        expect((await f.row()).isLocalOnly, isFalse);
        expect(await f.owned(), {'s7', 's8'});
      });

      test('a read leaves a removed entry kept for a queued add alone while '
          'another row holds its game', () async {
        await f.seedConfirmed(['s1']);
        await f.park(await f.addCopy());
        final edit = await f.update(rating: 5);
        await f.ack(edit, f.removed());
        final kept = await f.row();
        // An older removed row of the same game, as the schema allows.
        await db
            .into(db.gameCollectionsTable)
            .insert(
              GameCollectionsTableCompanion.insert(
                id: 'gc-older',
                userId: kept.userId,
                platformGameId: kept.platformGameId,
                medium: kept.medium,
                createdAt: kept.createdAt,
                updatedAt: kept.updatedAt,
                deletedAt: Value(kept.createdAt),
                isDirty: const Value(true),
              ),
            );

        await f.hydrate(f.owning(['s7'], updatedAt: DateTime.utc(2026, 9)));

        expect(await f.rows(), hasLength(2));
        expect(
          _unrecorded(
            (await f.rows()).singleWhere((row) => row.id == _kServerId),
          ),
          _unrecorded(kept),
        );
      });

      test('purges it once the last add that would acquire it is '
          'acknowledged with the entry still removed', () async {
        await f.seedConfirmed(['s1']);
        final stuck = await f.park(await f.addCopy());
        final edit = await f.update(rating: 5);
        await f.ack(edit, f.removed());
        expect((await f.row()).deletedAt, isNotNull);

        // It landed, and the entry was removed again before the read back.
        await f.ackAdd(stuck, f.removed(), made: 's2');

        expect(await f.rows(), isEmpty);
        expect(await f.outstandingIds(), isEmpty);
      });

      test('purges it when only edits and removals are queued: nothing '
          'would acquire it', () async {
        await f.seedConfirmed(['s1', 's2']);
        final edit = await f.update(comment: 'Edited');
        await f.update(rating: 3);
        await f.removeCopy('s1');

        await f.ack(edit, f.removed());

        expect(await f.rows(), isEmpty);
        expect(await f.outstandingIds(), hasLength(2));
      });

      test('stores nothing for the first answer to an edit that outlived '
          "its entry's purge, and the next read brings the entry", () async {
        await f.seedConfirmed(['s1']);
        final stuck = await f.park(await f.update(rating: 5));
        final removal = await f.removeEntry();
        await f.ack(removal, f.removed());
        expect(await f.rows(), isEmpty);
        expect(await db.select(db.platformGamesTable).get(), isEmpty);

        // Added again on another device, and the edit is retried and lands.
        await queue.retry(stuck.id);
        await f.ack(stuck, f.owning(['s9'], rating: 5));

        expect(await f.rows(), isEmpty);
        expect((await f.queued(stuck.id)).status, SyncStatus.completed);

        // A read caches the game again, and brings the entry.
        await seedPlatformGame(db);
        await f.hydrate(f.owning(['s9'], rating: 5));

        expect((await f.row()).rating, 5);
        expect(await f.owned(), {'s9'});
      });

      test('stores nothing for the answer to an add an earlier version '
          "queued to raise a quantity, once its entry's game is no longer "
          'cached', () async {
        await f.seedConfirmed(['s1']);
        final raise = await queue.enqueue(
          const AddToCollectionOperation(
            localId: _kServerId,
            platformGameId: kFixturePlatformGameId,
            medium: 'Physical',
            raised: true,
          ),
        );
        await queue.park(raise.id, error: 'rejected: 400');
        final removal = await f.removeEntry();
        // A raise acquires nothing by itself, so the entry is purged.
        await f.ack(removal, f.removed());
        expect(await f.rows(), isEmpty);

        await queue.retry(raise.id);
        await f.ack(raise, f.owning(['s9']));

        expect(await f.rows(), isEmpty);
        expect((await f.queued(raise.id)).status, SyncStatus.completed);
      });

      test('stores nothing for a late answer whose game is no longer '
          'cached, and completes the op', () async {
        await f.seedConfirmed(['s1']);
        final edit = await f.update(rating: 5);
        final removal = await f.removeEntry();
        await f.ack(removal, f.removed());
        expect(await f.rows(), isEmpty);
        expect(await db.select(db.platformGamesTable).get(), isEmpty);

        // The edit's answer was read before the removal, and arrives after.
        await f.ack(edit, f.owning(['s1'], rating: 5));

        expect(await f.rows(), isEmpty);
        expect((await f.queued(edit.id)).status, SyncStatus.completed);
      });

      test('leaves no copy of an add acknowledged with the entry removed '
          'again', () async {
        await f.seedConfirmed(['s1']);
        final edit = await f.update(comment: 'Edited');
        final first = await f.addCopy();
        final second = await f.addCopy();
        await f.ack(edit, f.removed());
        expect(await f.owned(), {f.copyIdOf(first), f.copyIdOf(second)});

        // The first add lands, and the entry is removed elsewhere once more
        // before it is read back.
        await f.ackAdd(first, f.removed(), made: 'sA');

        final row = await f.row();
        expect(row.isLocalOnly, isTrue);
        expect(row.quantity, 1);
        expect(await f.owned(), {f.copyIdOf(second)});

        await f.ackAdd(second, f.removed(), made: 'sB');

        expect(await f.rows(), isEmpty, reason: 'nothing queued holds it');
        expect(await f.outstandingIds(), isEmpty);
      });

      group('answers a retried first add, whose first answer was lost: the '
          'server acquires nothing again under its key, and', () {
        test('the row it held is deleted, whatever but an add is queued '
            'behind it', () async {
          final [add] = await addFresh();
          final local = (await f.row()).id;
          final edit = await f.update(id: local, rating: 4);

          await f.ackAdd(add, f.removed(), made: null);

          expect(await f.rows(), isEmpty, reason: 'nothing queued holds it');
          expect(await f.allCopyRows(), isEmpty);
          expect(await f.outstandingIds(), [edit.id]);
          expect(
            ((await f.ops()).single as UpdateCollectionOperation).collectionId,
            _kServerId,
          );
          expect(await db.select(db.platformGamesTable).get(), isEmpty);
        });

        test('a row removed here by then is, with the removals', () async {
          final [add] = await addFresh();
          await f.removeCopy(f.copyIdOf(add), from: (await f.row()).id);

          await f.ackAdd(add, f.removed(), made: null);

          expect(await f.rows(), isEmpty);
          expect(await f.allCopyRows(), isEmpty);
          expect(await f.outstandingIds(), isEmpty);
        });

        test('the copies added behind it keep the entry, under the server '
            'id', () async {
          final [add, copyAdd] = await addFresh(quantity: 2);
          final local = (await f.row()).id;

          await f.ackAdd(add, f.removed(), made: null);

          final row = await f.row();
          expect(row.id, _kServerId);
          expect(row.deletedAt, isNull);
          expect(row.isLocalOnly, isTrue);
          expect(row.quantity, 1);
          expect(await f.owned(), {f.copyIdOf(copyAdd)});
          expect(repo.reconciledCollectionEntryId(local), _kServerId);
          expect(await f.outstandingIds(), [copyAdd.id]);
        });
      });

      test('moves a re-add made under an id of its own to the server id its '
          'ops name by then', () async {
        await f.seedConfirmed(['s1']);
        final edit = await f.update(comment: 'One');
        final later = await f.update(comment: 'Two');
        // Nothing local-only stands, so the entry is purged, with an edit
        // still queued for it.
        await f.ack(edit, f.removed());
        expect(await f.rows(), isEmpty);
        // The game is added again here: a new row, under an id of its own.
        // The purge pruned the game no entry held, so it is cached again
        // first, as browsing to it does.
        await seedPlatformGame(db);
        final readded = await f.add();
        expect(readded.id, isNot(_kServerId));
        final entryAdd = (await queue.getOutstandingEntries()).last;

        await f.ack(later, f.removed());

        final row = await f.row();
        expect(row.id, _kServerId);
        expect(row.deletedAt, isNull);
        expect(row.isLocalOnly, isTrue);
        expect(row.quantity, 1);
        expect(await f.owned(), {f.copyIdOf(entryAdd)});
        expect(repo.reconciledCollectionEntryId(readded.id), _kServerId);
        expect(
          ((await f.ops()).single as AddToCollectionOperation).localId,
          _kServerId,
        );
      });

      test('settles a later removed answer without touching the entry a '
          'copy add holds', () async {
        await f.seedConfirmed(['s1']);
        final first = await f.update(comment: 'One');
        final second = await f.update(comment: 'Two');
        final add = await f.addCopy();
        CollectionEntrySnapshot removedSaying(String comment) => f
            .server(comment: comment, deletedAt: DateTime.utc(2026, 3))
            .snapshot;
        await f.ack(first, removedSaying('One'));
        final held = await f.row();
        final copies = await f.copyRows();
        expect(held.comment, 'Two', reason: 'the edit still queued');

        await f.ack(second, removedSaying('Two'));

        expect(
          (await f.row()).copyWith(
            updatedAt: held.updatedAt,
            serverCopy: Value(held.serverCopy),
          ),
          held,
        );
        expect(await f.copyRows(), copies);
        expect(await f.outstandingIds(), [add.id]);
      });
    });
  });
}
