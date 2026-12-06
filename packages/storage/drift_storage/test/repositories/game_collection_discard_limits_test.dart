import 'package:drift_storage/src/repositories/collection_server_copy.dart';
import 'package:drift_storage/src/repositories/game_collection_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';

import '../support/collection_fixture.dart';
import '../support/collection_snapshots.dart';

/// The four limits a discard had while it waited for a read to rebuild the
/// row (#548): a restart lost the record, an outage left the discarded
/// values showing, another tab's acknowledgement couldn't clear the record,
/// and a purged queue lost the op the row was built behind.
///
/// A discard now goes back to the copy of the server's entry its row
/// recorded, so each case below ends with no read of the server. The real
/// repository and queue on one database, with a clock that moves.
void main() {
  late CollectionFixture f;

  setUp(() async {
    f = await CollectionFixture.open(ticking: true);
  });

  /// What the fixture entry's row records of the server's copy.
  Future<CollectionServerCopy?> recorded() async =>
      CollectionServerCopy.decode((await f.row()).serverCopy);

  /// The server's fixture entry, stamped [at], owning [copies], with
  /// [rating] and [comment].
  CollectionEntrySnapshot answer({
    required DateTime at,
    List<String> copies = const ['s1'],
    int? rating,
    String? comment,
  }) => f.owning(copies, rating: rating, comment: comment, updatedAt: at);

  test('a discard after a restart puts the edit back, and keeps the second '
      'one', () async {
    await f.seedConfirmed(['s1'], rating: 5);
    final first = await f.park(await f.update(rating: 9));
    await f.update(comment: 'Two');

    // The app starts again: a new queue and repository over the same data,
    // remembering nothing the old ones held.
    final restarted = CollectionFixture.over(f.db, ticking: true);
    expect(await restarted.repo.discardQueuedOp(first.id), isTrue);

    final row = await restarted.row();
    expect(row.rating, 5, reason: "the server's, as before the edit");
    expect(row.comment, 'Two', reason: 'the edit still queued');
    expect(row.isDirty, isTrue);
    expect(await restarted.ops(), [
      isA<UpdateCollectionOperation>().having(
        (op) => op.comment,
        'comment',
        'Two',
      ),
    ]);
  });

  test("a copy added after an offline discard counts on the server's "
      'copies, not the discarded one', () async {
    await f.seedConfirmed(['s1']);
    final discarded = await f.park(await f.addCopy());
    expect((await f.row()).quantity, 2);

    // No server to ask: the discard goes back to what the row recorded.
    final mark = await f.repo.removalMark();
    expect(await f.repo.discardQueuedOp(discarded.id), isTrue);
    final restored = await f.row();
    expect(restored.quantity, 1);
    // An undo with no copy recorded also ends on one copy, but stamped older
    // than any copy, and asks for a read of everything.
    expect(
      (restored.isDirty, restored.updatedAt),
      (false, DateTime.utc(2026, 2)),
      reason: "the recorded copy's stamp",
    );
    expect(await f.repo.removalMark(), mark);
    final added = await f.addCopy();

    final row = await f.row();
    expect(row.quantity, 2);
    expect(await f.owned(), {'s1', f.copyIdOf(added)});
    expect(await f.ops(), [isA<AddCopyOperation>()]);
    expect(await f.outstandingIds(), [added.id]);
  });

  group('another tab acknowledges an op for the entry', () {
    late GameCollectionRepositoryImpl tabA;
    late GameCollectionRepositoryImpl tabB;
    late SyncQueueEntry stuck;
    late SyncQueueEntry sent;
    late CollectionEntrySnapshot sentAnswer;

    setUp(() async {
      await f.seedConfirmed(['s1'], rating: 5);
      tabA = f.repo;
      tabB = f.otherTab();
      // Stuck, on the way, and still to be sent, in that order.
      stuck = await f.park(await f.update(rating: 9));
      sent = await f.update(comment: 'Two');
      await f.update(favorite: true);
      expect(await f.queue.claim(sent.id, payload: sent.payload), isTrue);
      // The server took the comment, and never the rating.
      sentAnswer = answer(at: DateTime.utc(2026, 4), rating: 5, comment: 'Two');
    });

    Future<void> acknowledge() => tabB.reconcileFromServer(
      sentAnswer,
      completedSyncQueueId: sent.id,
    );

    Future<void> discard() async {
      expect(await tabA.discardQueuedOp(stuck.id), isTrue);
    }

    /// The server's answer to [sent], with the op still queued over it.
    Future<void> expectTheAnswerWithWhatIsLeft() async {
      final row = await f.row();
      expect(row.rating, 5);
      expect(row.comment, 'Two');
      expect(row.favorite, isTrue, reason: 'the op still queued');
      expect(row.isDirty, isTrue);
      expect(await f.owned(), {'s1'});
      expect((await recorded())!.snapshot, sentAnswer);
      expect(await f.ops(), [
        isA<UpdateCollectionOperation>().having(
          (op) => op.favorite,
          'favorite',
          isTrue,
        ),
      ]);
    }

    test('after this tab discards', () async {
      await discard();
      await acknowledge();

      await expectTheAnswerWithWhatIsLeft();
    });

    test('before this tab discards', () async {
      await acknowledge();
      await discard();

      await expectTheAnswerWithWhatIsLeft();
    });

    test('a page that tab read before the acknowledgement changes neither '
        'the row nor its record', () async {
      // Tab B asks for a page before the acknowledgement lands. The server
      // still had the entry as the row was first recorded.
      final asked = await tabB.removalMark();
      final page = answer(at: DateTime.utc(2026, 2), rating: 5);
      await acknowledge();
      await discard();
      final before = await f.row();
      final copiesBefore = await f.copyRows();

      await tabB.mergeFromServer([page], removalsSince: asked);

      expect(await f.row(), before);
      expect(await f.copyRows(), copiesBefore);
      await expectTheAnswerWithWhatIsLeft();
    });
  });

  group('purged history', () {
    // A stuck edit, a later edit of the same field that reached the server,
    // and a third stuck edit: the answer to the second put the first behind
    // it. The queue then forgets what was delivered, or not.
    for (final purged in [false, true]) {
      test('${purged ? 'a purge' : 'no purge'} before the discard, and '
          'the stuck edit the answer replaced stays out', () async {
        await f.seedConfirmed(['s1'], rating: 5);
        final replaced = await f.park(await f.update(rating: 9));
        final delivered = await f.update(rating: 7);
        final later = await f.park(await f.update(comment: 'Three'));
        expect(
          await f.queue.claim(delivered.id, payload: delivered.payload),
          isTrue,
        );
        final delivery = answer(at: DateTime.utc(2026, 4), rating: 7);
        await f.ack(delivered, delivery);
        if (purged) {
          expect(await f.queue.purgeCompleted(), 1);
          expect(await f.queue.getEntry(delivered.id), isNull);
        }

        expect(await f.repo.discardQueuedOp(later.id), isTrue);

        var row = await f.row();
        expect(row.rating, 7, reason: 'the answer, not the edit it replaced');
        expect(row.comment, isNull);
        expect(row.isDirty, isTrue, reason: 'the replaced edit is queued');
        expect(
          await recorded(),
          CollectionServerCopy(
            snapshot: delivery,
            superseded: {replaced.id},
          ),
        );

        expect(await f.repo.discardQueuedOp(replaced.id), isTrue);

        row = await f.row();
        expect(row.rating, 7);
        expect(row.comment, isNull);
        expect(row.isDirty, isFalse);
        expect(row.updatedAt.toUtc(), DateTime.utc(2026, 4));
        expect(row.serverCopy, isNull);
        expect(await f.ops(), isEmpty);
      });
    }
  });

  group('three stuck edits of different and shared fields', () {
    // The first and third share the rating, the second and third the
    // comment: the third clears it.
    const edits = [
      (rating: 9, comment: null, clears: false),
      (rating: null, comment: 'Two', clears: false),
      (rating: 2, comment: null, clears: true),
    ];
    const orders = [
      [0, 1, 2],
      [0, 2, 1],
      [1, 0, 2],
      [1, 2, 0],
      [2, 0, 1],
      [2, 1, 0],
    ];

    for (final order in orders) {
      test("discarded in the order $order end on the server's copy, "
          'clean', () async {
        await f.seedConfirmed(['s1'], rating: 5, comment: 'One');
        final queued = [
          for (final edit in edits)
            await f.park(
              await f.update(
                rating: edit.rating,
                comment: edit.comment,
                clear: {if (edit.clears) ClearableEntryField.comment},
              ),
            ),
        ];
        final left = {0, 1, 2};

        for (final at in order) {
          expect(await f.repo.discardQueuedOp(queued[at].id), isTrue);
          left.remove(at);

          // The server's values with the edits left over them, in the order
          // they were queued.
          int? rating = 5;
          String? comment = 'One';
          for (final index in [0, 1, 2].where(left.contains)) {
            final edit = edits[index];
            rating = edit.rating ?? rating;
            if (edit.clears) comment = null;
            comment = edit.comment ?? comment;
          }
          final row = await f.row();
          expect(
            (row.rating, row.comment, row.isDirty),
            (rating, comment, left.isNotEmpty),
            reason: 'with ${left.toList()} left',
          );
        }

        final row = await f.row();
        expect(row.updatedAt.toUtc(), DateTime.utc(2026, 2));
        expect(row.serverCopy, isNull);
        expect(await f.owned(), {'s1'});
        expect(await f.ops(), isEmpty);
      });
    }
  });

  test('a copy add whose answer was lost, then a read, then another op '
      'discarded counts that copy once, through its retry', () async {
    await f.seedConfirmed(['s1']);
    final add = await f.addCopy();
    final key = f.copyIdOf(add);
    final edit = await f.park(await f.update(rating: 9));
    // The add reached the server, which made sA for it, and the answer was
    // lost. A read lists sA under the add's key.
    expect(await f.queue.claim(add.id, payload: add.payload), isTrue);
    await f.queue.markFailed(add.id, error: 'timeout');
    final made = serverCopy('sA').copyWith(clientRequestId: key);
    final read = f.server(updatedAt: DateTime.utc(2026, 4)).withCopies([
      serverCopy('s1'),
      made,
    ]);
    await f.hydrate(read);

    // After a restart, so nothing but the stored row says what was read.
    f.repo = f.otherTab();
    expect(await f.repo.discardQueuedOp(edit.id), isTrue);

    var row = await f.row();
    expect(row.quantity, 2);
    expect(row.rating, isNull);
    expect(await f.owned(), {'s1', 'sA'});

    // The retry's answer names the copy the key made, as it stands.
    expect(await f.queue.claim(add.id, payload: add.payload), isTrue);
    await f.ackAdd(add, read, made: 'sA');

    row = await f.row();
    expect(row.quantity, 2);
    expect(row.isDirty, isFalse);
    expect(await f.owned(), {'s1', 'sA'});
    expect(await f.allCopyRows(), hasLength(2));
  });

  test("a copy's removal queued behind its add, whose answer was lost, marks "
      "nothing over a read that lists the add's copy until the add is "
      'acknowledged: the accepted limit', () async {
    await f.seedConfirmed(['s1']);
    final add = await f.addCopy();
    final key = f.copyIdOf(add);
    final removal = await f.removeCopy(key);
    final edit = await f.park(await f.update(rating: 9));
    // The add reached the server, which made sA for it, and the answer was
    // lost. A read lists sA under the add's key.
    expect(await f.queue.claim(add.id, payload: add.payload), isTrue);
    await f.queue.markFailed(add.id, error: 'timeout');
    final made = serverCopy('sA').copyWith(clientRequestId: key);
    final read = f.server(updatedAt: DateTime.utc(2026, 4)).withCopies([
      serverCopy('s1'),
      made,
    ]);
    await f.hydrate(read);

    expect(await f.repo.discardQueuedOp(edit.id), isTrue);

    // The removal still names the copy by the key, so over sA it marks
    // nothing: the copy the user removed shows owned, one too many.
    expect((await f.row()).quantity, 2);
    expect(await f.owned(), {'s1', 'sA'});
    expect(await f.beingRemoved(), isEmpty);
    expect(await f.outstandingIds(), [add.id, removal.id]);

    // The retry's acknowledgement moves the removal to sA, which it marks.
    expect(await f.queue.claim(add.id, payload: add.payload), isTrue);
    await f.ackAdd(add, read, made: 'sA');

    expect((await f.row()).quantity, 1);
    expect(await f.owned(), {'s1'});
    expect(await f.beingRemoved(), {'sA'});
    expect(await f.ops(), [
      isA<RemoveCopyOperation>().having((op) => op.copyId, 'copyId', 'sA'),
    ]);
  });

  test('a removed row kept for a re-add records the read that finds the '
      'entry owned again, and discarding the re-add and the removal gives '
      'that entry back', () async {
    await f.seedConfirmed(['s1']);
    final edit = await f.update(rating: 5);
    final removal = await f.removeEntry();
    final readded = await f.add();
    final [..., reAdd] = await f.queue.getOutstandingEntries();
    expect(reAdd.operation, isA<AddToCollectionOperation>());
    await f.removeCopy(f.copyIdOf(reAdd), from: readded.id);
    // Removed on another device: the answer to the edit says so, and the
    // re-add keeps the row, removed.
    await f.ack(edit, f.removed());
    final kept = await f.row();
    expect((kept.deletedAt != null, kept.isLocalOnly), (true, true));
    // Added again on another device since, while the re-add is still to be
    // sent.
    final owned = f.owning(['s7'], updatedAt: DateTime.utc(2026, 9));
    await f.hydrate(owned);
    expect((await recorded())!.snapshot, owned);

    await f.park(reAdd);
    expect(await f.repo.discardQueuedOp(reAdd.id), isTrue);
    expect((await f.row()).deletedAt, isNotNull, reason: 'the removal stays');
    await f.park(await f.queued(removal.id));
    expect(await f.repo.discardQueuedOp(removal.id), isTrue);

    final row = await f.row();
    expect(row.id, CollectionFixture.serverId);
    expect(row.deletedAt, isNull);
    expect(row.isDirty, isFalse);
    expect(row.isLocalOnly, isFalse);
    expect(row.updatedAt.toUtc(), DateTime.utc(2026, 9));
    expect(row.serverCopy, isNull);
    expect(await f.owned(), {'s7'});
    expect(await f.allCopyRows(), hasLength(1));
    expect(await f.ops(), isEmpty);
  });
}
