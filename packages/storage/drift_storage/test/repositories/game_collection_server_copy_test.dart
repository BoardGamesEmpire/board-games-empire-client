import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/collection_replay.dart';
import 'package:drift_storage/src/repositories/collection_server_copy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/repositories.dart' show CopyMove;
import 'package:models/domain.dart';

import '../support/collection_fixture.dart';
import '../support/collection_snapshots.dart';
import '../support/platform_game_fixture.dart';

const String _kServerId = CollectionFixture.serverId;

/// The earliest the server can stamp a copy edit made after it sent the
/// fixture's entry: a millisecond later, as it stamps every write of an entry
/// later, in whole milliseconds.
final DateTime _kEditStamp = DateTime.utc(2026, 2).add(
  const Duration(milliseconds: 1),
);

/// The copy a row records of [snapshot], as the codec reads it back: the
/// entry neither dirty nor local-only, and its owned copies, keys included.
CollectionServerCopy _copyOf(
  CollectionEntrySnapshot snapshot, {
  Set<String> superseded = const {},
}) => CollectionServerCopy(
  snapshot: CollectionEntrySnapshot(
    entry: snapshot.entry.copyWith(isDirty: false, isLocalOnly: false),
    copies: [
      for (final copy in snapshot.copies)
        if (copy.isOwned) copy.copyWith(isLocalOnly: false),
    ],
  ),
  superseded: superseded,
);

/// A copy the server made for the add keyed [key], listed under its own id.
CollectionCopy _keyed(String id, String key) =>
    serverCopy(id).copyWith(clientRequestId: key);

/// What a row with queued changes keeps of the server's copy of its entry
/// (#548): the column `server_copy`, read here directly, after every local
/// change and every acknowledgement.
void main() {
  late CollectionFixture f;

  setUp(() async => f = await CollectionFixture.open());

  Future<GameCollectionsTableData> rowOf(String id) => (f.db.select(
    f.db.gameCollectionsTable,
  )..where((t) => t.id.equals(id))).getSingle();

  /// What the row [id] holds in `server_copy`, as stored.
  Future<String?> column([String id = _kServerId]) async =>
      (await rowOf(id)).serverCopy;

  /// What the row [id] holds in `server_copy`, decoded.
  Future<CollectionServerCopy?> recorded([String id = _kServerId]) async =>
      CollectionServerCopy.decode(await column(id));

  /// Writes [value] into `server_copy` of the row [id] as it stands, with
  /// [updatedAt] if given, as a write this repository makes no more could
  /// have left it.
  Future<void> leave(
    String? value, {
    String id = _kServerId,
    DateTime? updatedAt,
  }) =>
      (f.db.update(
        f.db.gameCollectionsTable,
      )..where((t) => t.id.equals(id))).write(
        GameCollectionsTableCompanion(
          serverCopy: Value(value),
          updatedAt: updatedAt == null
              ? const Value.absent()
              : Value(updatedAt),
        ),
      );

  group('a clean row records none', () {
    test('as a read stores it', () async {
      await f.seedConfirmed(['s1']);

      expect(await column(), isNull);
    });

    test('whatever it held before a read stored it', () async {
      await f.seedConfirmed(['s1']);
      await leave(CollectionServerCopy(snapshot: f.owning(['s0'])).encode());

      await f.hydrate(f.owning(['s1', 's2'], updatedAt: DateTime.utc(2026, 4)));

      expect((await f.row()).isDirty, isFalse);
      expect(await column(), isNull);
    });

    test('acknowledging the last op clears the copy', () async {
      await f.seedConfirmed(['s1']);
      final edit = await f.update(rating: 8);
      expect(await recorded(), isNotNull);

      await f.ack(edit, f.owning(['s1'], rating: 8));

      expect((await f.row()).isDirty, isFalse);
      expect(await column(), isNull);
    });

    test('acknowledging the last of several clears it', () async {
      await f.seedConfirmed(['s1']);
      final first = await f.update(rating: 8);
      final second = await f.update(comment: 'Later');
      await f.ack(first, f.owning(['s1'], rating: 8));
      expect(await recorded(), isNotNull);

      await f.ack(second, f.owning(['s1'], rating: 8, comment: 'Later'));

      expect(await column(), isNull);
    });

    test('a discard that leaves nothing queued clears the copy', () async {
      await f.seedConfirmed(['s1'], rating: 7);
      final edit = await f.park(await f.update(rating: 8));
      expect(await recorded(), isNotNull);

      expect(await f.repo.discardQueuedOp(edit.id), isTrue);

      expect((await f.row()).isDirty, isFalse);
      expect(await column(), isNull);
    });

    test('a discard that leaves an op queued keeps it', () async {
      await f.seedConfirmed(['s1'], rating: 7);
      final edit = await f.park(await f.update(rating: 8));
      await f.update(comment: 'Later');
      final kept = await column();

      expect(await f.repo.discardQueuedOp(edit.id), isTrue);

      expect((await f.row()).isDirty, isTrue);
      expect(await column(), kept);
    });
  });

  group('the first local change to a clean row records it', () {
    test('an edit records the entry as the server has it, with its copies, '
        'and no superseded ops', () async {
      await f.seedConfirmed(['s1', 's2'], rating: 7, comment: 'Kept');

      await f.update(rating: 8);

      expect(
        await recorded(),
        _copyOf(f.owning(['s1', 's2'], rating: 7, comment: 'Kept')),
      );
    });

    test('a second edit keeps the first recorded copy', () async {
      await f.seedConfirmed(['s1'], rating: 7);
      await f.update(rating: 8);
      final first = await column();

      await f.update(comment: 'Edited');
      await f.update(rating: 9, clear: {ClearableEntryField.comment});

      expect(await column(), first);
      expect(await recorded(), _copyOf(f.owning(['s1'], rating: 7)));
    });

    test(
      'a copy add on a clean entry records the entry with its copies',
      () async {
        await f.seedConfirmed(['s1', 's2']);

        await f.addCopy(draft: const CopyDraft(note: 'New'));

        expect(await recorded(), _copyOf(f.owning(['s1', 's2'])));
        expect((await f.row()).quantity, 3);
      },
    );

    test('a copy removal records the copy it removes, unmarked', () async {
      await f.seedConfirmed(['s1', 's2']);

      await f.removeCopy('s1');

      expect(await recorded(), _copyOf(f.owning(['s1', 's2'])));
      expect(await f.beingRemoved(), {'s1'});
    });

    test('a removal of the last copy records the entry live', () async {
      await f.seedConfirmed(['s1']);

      await f.removeCopy('s1');

      expect((await f.row()).deletedAt, isNotNull);
      expect(await recorded(), _copyOf(f.owning(['s1'])));
    });

    test('an entry removal records the entry live', () async {
      await f.seedConfirmed(['s1', 's2'], comment: 'Kept');

      await f.removeEntry();

      expect((await f.row()).deletedAt, isNotNull);
      expect(
        await recorded(),
        _copyOf(f.owning(['s1', 's2'], comment: 'Kept')),
      );
    });

    test('adding a game the user holds records it', () async {
      await f.seedConfirmed(['s1'], rating: 6);

      await f.add(quantity: 2, rating: 9);

      expect(await recorded(), _copyOf(f.owning(['s1'], rating: 6)));
      expect((await f.row()).rating, 9);
    });

    test(
      'a re-add over a queued removal keeps what the removal recorded',
      () async {
        await f.seedConfirmed(['s1'], comment: 'Kept');
        await f.removeEntry();
        final removed = await column();

        await f.add();

        final row = await f.row();
        expect(row.deletedAt, isNull);
        expect(row.isLocalOnly, isTrue);
        expect(await column(), removed);
        expect(await recorded(), _copyOf(f.owning(['s1'], comment: 'Kept')));
      },
    );

    test("an edit made under an add's local id after the entry moved "
        'records on the row it moved to', () async {
      final added = await f.add();
      final [add] = await f.queue.getOutstandingEntries();
      final answer = f.server().withCopies([_keyed('s9', f.copyIdOf(add))]);
      await f.ackAdd(add, answer, made: 's9');
      expect(await column(), isNull, reason: 'nothing left queued');

      await f.update(id: added.id, comment: 'Edited');

      final row = await f.row();
      expect(row.id, _kServerId);
      expect(
        await recorded(),
        _copyOf(answer.copyWith(copies: [serverCopy('s9')])),
        reason: 'the copy as stored, which keeps no key',
      );
    });

    test('one on a row a read wrote clean while an op the purge left is '
        'queued lists that op as superseded', () async {
      // A removal confirmed with nothing acquiring purges the row, and a stuck
      // op queued before it stays. A read of the entry, acquired again
      // elsewhere, writes it clean, showing none of that op.
      await f.seedConfirmed(['s1']);
      final edit = await f.update(comment: 'One');
      final stuck = await f.exhaust(await f.update(rating: 2));
      await f.ack(edit, f.removed());
      expect(await f.rows(), isEmpty);
      await seedPlatformGame(f.db);
      final read = f.owning(['s2'], updatedAt: DateTime.utc(2026, 4));
      await f.hydrate(read);
      expect((await f.row()).isDirty, isFalse);
      expect(await f.outstandingIds(), [stuck.id]);

      await f.update(comment: 'Edited');

      expect(await recorded(), _copyOf(read, superseded: {stuck.id}));
    });

    group("and none where the row is not the server's copy:", () {
      test('a fresh add, and what is queued behind it', () async {
        final added = await f.add(quantity: 2);
        expect(await column(added.id), isNull);

        await f.update(id: added.id, rating: 4);
        await f.addCopy(to: added.id);

        expect(await column(added.id), isNull);
      });

      test(
        'a game the server has yet to confirm, removed copy by copy',
        () async {
          // removeUnconfirmedEntry writes only to a local-only row, which a
          // queued add keeps dirty: it never finds a clean one to record.
          final added = await f.add(quantity: 2);

          expect(await f.repo.removeUnconfirmedEntry(added.id), hasLength(2));

          expect((await rowOf(added.id)).deletedAt, isNotNull);
          expect(await column(added.id), isNull);
        },
      );

      test('a clean row stamped older than any server copy, whatever it '
          'held', () async {
        // A discard that left nothing queued and found no copy recorded
        // stamps the row so, for the next read to write over it.
        await f.seedConfirmed(['s1'], rating: 7);
        await leave(
          CollectionServerCopy(snapshot: f.owning(['s1'])).encode(),
          updatedAt: DateTime.utc(1970),
        );

        await f.update(rating: 8);

        expect((await f.row()).isDirty, isTrue);
        expect(await column(), isNull);
      });

      test('a row dirty before the column came keeps none', () async {
        await f.seedConfirmed(['s1'], rating: 7);
        await f.update(rating: 8);
        await leave(null);

        await f.update(comment: 'Edited');
        await f.addCopy();
        await f.removeCopy('s1');

        expect(await column(), isNull);
      });
    });
  });

  group('an acknowledgement that leaves ops queued', () {
    test("records the server's answer as given", () async {
      await f.seedConfirmed(['s1'], rating: 7);
      final edit = await f.update(rating: 8);
      await f.update(comment: 'Later');
      final answer = f.owning(['s1', 's2'], rating: 8);

      await f.ack(edit, answer);

      expect((await f.row()).comment, 'Later');
      expect(await recorded(), _copyOf(answer));
    });

    test('the recorded copies keep their keys', () async {
      await f.seedConfirmed(['s1']);
      final add = await f.addCopy();
      await f.update(comment: 'Later');
      final answer = f.server().withCopies([
        serverCopy('s1'),
        _keyed('s2', f.copyIdOf(add)),
        _keyed('s3', 'elsewhere'),
      ]);

      await f.ackAdd(add, answer, made: 's2');

      final recording = await recorded();
      expect(recording, _copyOf(answer));
      expect(
        {
          for (final copy in recording!.snapshot.copies)
            copy.id: copy.clientRequestId,
        },
        {'s1': null, 's2': f.copyIdOf(add), 's3': 'elsewhere'},
      );
    });

    test('an answer that lists the copy the server made for an add still '
        "queued keeps the server's and drops the one under the key, and the "
        "add's own answer then lands on it", () async {
      await f.seedConfirmed(['s1']);
      final edit = await f.update(rating: 8);
      final add = await f.addCopy();
      final key = f.copyIdOf(add);
      expect(await f.owned(), {'s1', key});
      // The add reached the server and its answer was lost. The edit's
      // answer, made after it, lists the copy the server made for the add.
      final answer = f.server(rating: 8).withCopies([
        serverCopy('s1'),
        _keyed('s9', key),
      ]);

      await f.ack(edit, answer);

      expect(await f.owned(), {'s1', 's9'});
      expect((await f.row()).quantity, 2);
      expect(await recorded(), _copyOf(answer));

      // Sent again, the add is answered with the copy it made the first time.
      await f.ackAdd(add, answer, made: 's9');

      expect(await f.owned(), {'s1', 's9'});
      expect(await f.allCopyRows(), hasLength(2));
      final row = await f.row();
      expect(row.quantity, 2);
      expect(row.isDirty, isFalse);
      expect(row.serverCopy, isNull);
      expect(await f.outstandingIds(), isEmpty);
    });

    test('leaves out the copies the server no longer owns', () async {
      await f.seedConfirmed(['s1', 's2']);
      final edit = await f.update(rating: 8);
      await f.update(comment: 'Later');
      final answer = f.server(rating: 8).withCopies([
        serverCopy('s1'),
        serverCopy('s2').copyWith(removedAt: DateTime.utc(2026, 3)),
      ]);

      await f.ack(edit, answer);

      expect((await recorded())!.snapshot.copies, [serverCopy('s1')]);
    });

    test(
      'lists the ops queued before the acknowledged one as superseded',
      () async {
        await f.seedConfirmed(['s1']);
        final stuck = await f.exhaust(await f.update(rating: 8));
        final edit = await f.update(comment: 'Sent');
        await f.update(favorite: true);
        final answer = f.owning(['s1'], comment: 'Sent');

        await f.ack(edit, answer);

        expect(await recorded(), _copyOf(answer, superseded: {stuck.id}));
      },
    );

    test(
      "two acknowledgements in turn leave the second's answer and list",
      () async {
        await f.seedConfirmed(['s1']);
        final first = await f.exhaust(await f.update(rating: 2));
        final second = await f.update(comment: 'Two');
        final third = await f.update(rating: 3);
        final fourth = await f.update(comment: 'Four');
        await f.ack(second, f.owning(['s1'], comment: 'Two'));
        expect(
          await recorded(),
          _copyOf(f.owning(['s1'], comment: 'Two'), superseded: {first.id}),
        );

        await f.exhaust(third);
        final answer = f.owning(['s1'], comment: 'Four', rating: 3);
        await f.ack(fourth, answer);

        expect(
          await recorded(),
          _copyOf(answer, superseded: {first.id, third.id}),
        );
      },
    );

    test('one whose op it cannot place records none superseded, in place of '
        'the earlier list', () async {
      await f.seedConfirmed(['s1']);
      final stuck = await f.exhaust(await f.update(rating: 2));
      final sent = await f.update(comment: 'Sent');
      await f.update(favorite: true);
      await f.ack(sent, f.owning(['s1'], comment: 'Sent'));
      expect((await recorded())!.superseded, {stuck.id});

      final answer = f.owning(['s1'], comment: 'Read');
      await f.repo.reconcileFromServer(answer);

      expect(await recorded(), _copyOf(answer));
    });

    test(
      'a late answer to an op acknowledged before records its own list',
      () async {
        await f.seedConfirmed(['s1']);
        final stuck = await f.exhaust(await f.update(rating: 2));
        final sent = await f.update(comment: 'Sent');
        await f.update(favorite: true);
        await f.ack(sent, f.owning(['s1'], comment: 'Sent'));
        // Retried and sent after the one queued behind it.
        expect(await f.queue.retry(stuck.id), isTrue);

        final answer = f.owning(['s1'], comment: 'Sent', rating: 2);
        await f.ack(stuck, answer);

        expect(await recorded(), _copyOf(answer));
      },
    );

    test('a remap under a new id keeps the recording', () async {
      final added = await f.add();
      final [add] = await f.queue.getOutstandingEntries();
      final edit = await f.update(id: added.id, rating: 5);
      final answer = f.server().withCopies([_keyed('s9', f.copyIdOf(add))]);

      await f.ackAdd(add, answer, made: 's9');

      final row = await f.row();
      expect(row.id, _kServerId);
      expect(row.rating, 5);
      expect(await recorded(), _copyOf(answer));
      expect(await f.outstandingIds(), [edit.id]);
      expect(
        ((await f.ops()).single as UpdateCollectionOperation).collectionId,
        _kServerId,
      );
    });

    // An answer can wait in the drain while a hydrate merges a later read
    // (#548): one with another device's change, say.
    test('keeps a later read recorded since, and a discard goes back to '
        'it', () async {
      await f.seedConfirmed(['s1'], rating: 7);
      final first = await f.update(rating: 8);
      final second = await f.park(await f.update(comment: 'Two'));
      final newer = f.owning(
        ['s1', 's2'],
        rating: 8,
        updatedAt: DateTime.utc(2026, 4),
      );
      await f.hydrate(newer);

      await f.ack(
        first,
        f.owning(['s1'], rating: 8, updatedAt: DateTime.utc(2026, 3)),
      );

      expect(await recorded(), _copyOf(newer));
      expect((await f.row()).comment, 'Two', reason: 'the answer, replayed');

      expect(await f.repo.discardQueuedOp(second.id), isTrue);

      final row = await f.row();
      expect((row.isDirty, row.rating, row.comment), (false, 8, null));
      expect(await f.owned(), {'s1', 's2'});
    });

    test('keeping a later read, supersedes what the answer moved past '
        'too', () async {
      await f.seedConfirmed(['s1'], rating: 7);
      final stuck = await f.exhaust(await f.update(comment: 'Stuck'));
      final sent = await f.update(rating: 8);
      await f.update(favorite: true);
      final newer = f.owning(
        ['s1', 's2'],
        rating: 8,
        updatedAt: DateTime.utc(2026, 4),
      );
      await f.hydrate(newer);

      await f.ack(
        sent,
        f.owning(['s1'], rating: 8, updatedAt: DateTime.utc(2026, 3)),
      );

      expect(await recorded(), _copyOf(newer, superseded: {stuck.id}));
    });

    test('an answer stamped as late as the read recorded takes its '
        'place', () async {
      await f.seedConfirmed(['s1'], rating: 7);
      final first = await f.update(rating: 8);
      await f.update(comment: 'Two');
      final at = DateTime.utc(2026, 4);
      await f.hydrate(f.owning(['s1', 's2'], rating: 8, updatedAt: at));
      // Told apart from the read by its comment alone.
      final answer = f.owning(
        ['s1', 's2'],
        rating: 8,
        comment: 'Answered',
        updatedAt: at,
      );

      await f.ack(first, answer);

      expect(await recorded(), _copyOf(answer));
      expect((await recorded())!.snapshot.entry.comment, 'Answered');
    });
  });

  group('a confirmed removal that keeps the row for an add', () {
    /// The server's tombstone, as the row records it: no copies, none counted.
    final tombstone = CollectionServerCopy(
      snapshot: CollectionEntrySnapshot(
        entry: GameCollection(
          id: _kServerId,
          userId: CollectionFixture.userId,
          platformGameId: kFixturePlatformGameId,
          medium: GameMedium.physical,
          quantity: 0,
          deletedAt: DateTime.utc(2026, 3),
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026, 2),
        ),
        copies: const [],
      ),
    );

    test('a last-copy removal confirmed while an add is queued records the '
        'tombstone', () async {
      await f.seedConfirmed(['s1']);
      final removal = await f.removeCopy('s1');
      await f.add();

      await f.ack(removal, f.removed());

      final row = await f.row();
      expect(row.deletedAt, isNull);
      expect(row.isLocalOnly, isTrue);
      expect(await recorded(), tombstone);
    });

    test('lists the ops queued before the removal as superseded', () async {
      await f.seedConfirmed(['s1', 's2']);
      final stuck = await f.exhaust(await f.update(rating: 2));
      final removal = await f.removeEntry();
      await f.add();

      await f.ack(removal, f.removed());

      expect(
        await recorded(),
        CollectionServerCopy(
          snapshot: tombstone.snapshot,
          superseded: {stuck.id},
        ),
      );
    });

    test('and while the add keeps it removed', () async {
      await f.seedConfirmed(['s1']);
      final edit = await f.update(comment: 'Edited');
      final add = await f.addCopy();
      await f.removeCopy('s1');
      await f.removeCopy(f.copyIdOf(add));

      await f.ack(edit, f.removed());

      final row = await f.row();
      expect(row.deletedAt, isNotNull);
      expect(row.isLocalOnly, isTrue);
      expect(await recorded(), tombstone);
    });

    test('a read that finds the entry owned again, by the copy the server '
        'made for the stuck add that keeps the row, stores that one '
        'copy', () async {
      await f.seedConfirmed(['s1']);
      final edit = await f.update(comment: 'Edited');
      final add = await f.addCopy();
      final key = f.copyIdOf(add);
      await f.removeCopy('s1');
      await f.removeCopy(key);
      await f.ack(edit, f.removed());
      expect((await f.row()).deletedAt, isNotNull);
      // The add reached the server, its answer was lost, and its retries ran
      // out. The server owns the game again, by the copy it made for the add.
      await f.exhaust(add);
      final read = f.server(updatedAt: DateTime.utc(2026, 4)).withCopies([
        _keyed('s9', key),
      ]);

      await f.hydrate(read);

      final row = await f.row();
      expect(row.deletedAt, isNull);
      expect(row.quantity, 1);
      expect(await f.owned(), {'s9'});
      expect(await f.allCopyRows(), hasLength(1));
      expect((await recorded())!.snapshot, read);
    });

    test("another tab's read of the entry owned, older than the removal the "
        'row recorded, leaves the row removed', () async {
      // Another device removed the entry, and the edit's answer says so.
      await f.seedConfirmed(['s1']);
      final edit = await f.update(comment: 'Edited');
      final add = await f.addCopy();
      await f.removeCopy(f.copyIdOf(add));
      final removed = f
          .server(
            deletedAt: DateTime.utc(2026, 3),
            updatedAt: DateTime.utc(2026, 3),
          )
          .snapshot;
      await f.ack(edit, removed);
      await f.exhaust(add);
      final held = await f.row();
      expect(held.deletedAt, isNotNull);

      // Asked before the removal, in a tab that didn't confirm it, so its
      // count of removals doesn't skip the read.
      final tabB = f.otherTab();
      await tabB.mergeFromServer([
        f.owning(['s1']),
      ], removalsSince: await tabB.removalMark());

      expect(await f.row(), held);
      expect(await recorded(), _copyOf(removed));
    });

    test('keeps a later copy of the entry the row recorded, acquired again '
        'while the answer was on its way, for a discard of the add to go '
        'back to', () async {
      await f.seedConfirmed(['s1']);
      final stuck = await f.exhaust(await f.update(rating: 2));
      final removal = await f.removeEntry();
      await f.add();
      final add = (await f.queue.getOutstandingEntries()).last;
      // Another device added the game again after the server took the
      // removal, and a read finds it before the removal's answer is stored.
      final reacquired = f.owning(['s9'], updatedAt: DateTime.utc(2026, 4));
      await f.hydrate(reacquired);
      final removed = f
          .server(
            deletedAt: DateTime.utc(2026, 3),
            updatedAt: DateTime.utc(2026, 3),
          )
          .snapshot;

      await f.ack(removal, removed);

      expect(
        await recorded(),
        CollectionServerCopy(snapshot: reacquired, superseded: {stuck.id}),
      );

      await f.exhaust(add);
      final mark = await f.repo.removalMark();
      expect(await f.repo.discardQueuedOp(add.id), isTrue);
      expect(await f.repo.discardQueuedOp(stuck.id), isTrue);

      final row = await f.row();
      expect((row.isDirty, row.deletedAt), (false, null));
      expect(await f.owned(), {'s9'});
      expect(await f.repo.removalMark(), mark);
    });

    test('one the server reports done already records its own tombstone over '
        'a copy recorded live, which it has no stamp to weigh', () async {
      await f.seedConfirmed(['s1']);
      final removal = await f.removeEntry();
      await f.add();
      await f.hydrate(f.owning(['s9'], updatedAt: DateTime.utc(2026, 4)));

      await f.repo.confirmRemoved(_kServerId, completedSyncQueueId: removal.id);

      final copy = (await recorded())!;
      expect(copy.snapshot.entry.isDeleted, isTrue);
      expect(copy.snapshot.entry.updatedAt, DateTime.utc(1970));
    });

    test('one the server reports done already records it too', () async {
      await f.seedConfirmed(['s1'], rating: 7);
      final removal = await f.removeEntry();
      await f.add();

      await f.repo.confirmRemoved(_kServerId, completedSyncQueueId: removal.id);

      final copy = (await recorded())!;
      expect(copy.snapshot.entry.id, _kServerId);
      expect(copy.snapshot.entry.isDeleted, isTrue);
      expect(copy.snapshot.entry.quantity, 0);
      expect(copy.snapshot.copies, isEmpty);
      expect(copy.superseded, isEmpty);
    });

    test('one the server reports done already is recorded as older than any '
        'copy the server sends, so a read of the entry made since is '
        'recorded over it', () async {
      // The server sent no copy of the entry it removed, so the tombstone is
      // of the row's own values, and the row's stamp is this device's: later
      // than the entry another device added since.
      await f.seedConfirmed(['s1'], rating: 7);
      final stuck = await f.exhaust(await f.update(rating: 2));
      final removal = await f.removeEntry();
      await f.add();
      await f.repo.confirmRemoved(_kServerId, completedSyncQueueId: removal.id);
      final own = (await recorded())!;
      expect(own.snapshot.entry.isDeleted, isTrue);
      expect(own.snapshot.entry.updatedAt, DateTime.utc(1970));
      expect(own.superseded, {stuck.id});
      final read = f.owning(['s7'], rating: 5);
      expect(read.entry.updatedAt.isBefore((await f.row()).updatedAt), isTrue);

      await f.hydrate(read);

      expect(
        await recorded(),
        CollectionServerCopy(snapshot: read, superseded: {stuck.id}),
      );
    });

    test('a re-add under an id of its own moves to the server id and takes '
        'the recording', () async {
      await f.seedConfirmed(['s1']);
      final edit = await f.update(comment: 'One');
      final later = await f.update(comment: 'Two');
      await f.ack(edit, f.removed());
      expect(await f.rows(), isEmpty);
      await seedPlatformGame(f.db);
      final readded = await f.add();

      await f.ack(later, f.removed());

      final row = await f.row();
      expect(row.id, _kServerId);
      expect(row.isLocalOnly, isTrue);
      expect(await recorded(), tombstone);
      expect(f.repo.reconciledCollectionEntryId(readded.id), _kServerId);
    });

    test('a re-add the purge spares as it is records none of the removed '
        'entry', () async {
      // A re-add under an id of its own, with its add queued under that id,
      // beside the row the removal was queued on. No local write leaves the
      // two together; a merge that records the server's copy on a local-only
      // row (#548) can leave the re-add holding the entry live.
      await f.seedConfirmed(['s1']);
      final live = CollectionServerCopy(snapshot: f.owning(['s1'])).encode();
      final removal = await f.removeEntry();
      const readdId = 'gc-readd';
      await f.db
          .into(f.db.gameCollectionsTable)
          .insert(
            GameCollectionsTableCompanion.insert(
              id: readdId,
              userId: CollectionFixture.userId,
              platformGameId: kFixturePlatformGameId,
              medium: GameMedium.physical.toWire(),
              isDirty: const Value(true),
              isLocalOnly: const Value(true),
              serverCopy: Value(live),
              createdAt: CollectionFixture.now,
              updatedAt: CollectionFixture.now,
            ),
          );
      await f.queue.enqueue(
        AddToCollectionOperation(
          localId: readdId,
          platformGameId: kFixturePlatformGameId,
          medium: GameMedium.physical.toWire(),
          copyId: 'k-readd',
        ),
      );

      await f.repo.confirmRemoved(_kServerId, completedSyncQueueId: removal.id);

      final row = await f.row();
      expect(row.id, readdId);
      expect(row.isLocalOnly, isTrue);
      expect(row.serverCopy, isNull);
    });

    test('a later removed answer replaces the recorded tombstone, and changes '
        'nothing else of the row', () async {
      await f.seedConfirmed(['s1']);
      final first = await f.update(comment: 'One');
      final second = await f.update(comment: 'Two');
      final add = await f.addCopy();
      CollectionEntrySnapshot removedSaying(String comment) =>
          f.server(comment: comment, deletedAt: DateTime.utc(2026, 3)).snapshot;
      await f.ack(first, removedSaying('One'));
      final held = await f.row();
      expect(await recorded(), _copyOf(removedSaying('One')));

      await f.ack(second, removedSaying('Two'));

      final row = await f.row();
      expect(await recorded(), _copyOf(removedSaying('Two')));
      expect(
        row.copyWith(
          updatedAt: held.updatedAt,
          serverCopy: Value(held.serverCopy),
        ),
        held,
      );
      expect(await f.outstandingIds(), [add.id]);
    });

    test('nothing is kept when no add holds it', () async {
      await f.seedConfirmed(['s1']);
      final edit = await f.update(comment: 'Edited');
      await f.update(rating: 4);

      await f.ack(edit, f.removed());

      expect(await f.rows(), isEmpty);
    });
  });

  group('writeOwnedCopy', () {
    // Every value an edit can change, so one missing from the recording
    // fails here.
    final edited = serverCopy('s1', note: 'Edited').copyWith(
      condition: GameCondition.likeNew,
      acquiredOn: PartialDate.month(2024, 3),
      acquiredFrom: 'A friend',
      pricePaid: const Money(amount: 4999, currency: 'USD'),
      currentValue: const Money(amount: 6100, currency: 'EUR'),
      release: const CopyRelease(
        id: 'rel-2',
        editionName: 'Deluxe',
        releaseYear: 2021,
      ),
    );

    test('an online copy edit on a dirty entry is in the recording, stamped '
        'as early as the server can have stamped the edit', () async {
      await f.seedConfirmed(['s1', 's2'], rating: 7);
      final edit = await f.update(rating: 8);

      await f.repo.writeOwnedCopy(_kServerId, edited);

      expect(
        await recorded(),
        _copyOf(
          f.server(rating: 7, updatedAt: _kEditStamp).withCopies([
            edited.copyWith(clientRequestId: null),
            serverCopy('s2'),
          ]),
        ),
      );
      expect(await f.outstandingIds(), [edit.id]);
    });

    test('a read made before the edit leaves it recorded, for a discard to '
        'keep', () async {
      await f.seedConfirmed(['s1', 's2'], rating: 7);
      final edit = await f.park(await f.update(rating: 8));
      await f.repo.writeOwnedCopy(_kServerId, edited);
      final before = await column();

      // Stamped as the copy the edit was written into: read before it.
      await f.hydrate(f.owning(['s1', 's2'], rating: 7));

      expect(await column(), before);
      expect(await f.repo.discardQueuedOp(edit.id), isTrue);
      expect((await f.row()).rating, 7);
      expect(
        (await f.copyRows()).singleWhere((copy) => copy.id == 's1').note,
        'Edited',
      );
    });

    test('a read stamped as early as the edit can be is recorded', () async {
      await f.seedConfirmed(['s1', 's2'], rating: 7);
      await f.update(rating: 8);
      await f.repo.writeOwnedCopy(_kServerId, edited);
      final after = f.owning(['s1', 's2'], rating: 7, updatedAt: _kEditStamp);

      await f.hydrate(after);

      expect(await recorded(), _copyOf(after));
    });

    test('on a clean entry, a read made before the edit leaves the copy as '
        'edited, and a later one is stored', () async {
      await f.seedConfirmed(['s1']);
      await f.repo.writeOwnedCopy(_kServerId, edited);

      await f.hydrate(f.owning(['s1']));

      final row = await f.row();
      expect((row.isDirty, row.updatedAt.toUtc()), (false, _kEditStamp));
      expect((await f.copyRows()).single.note, 'Edited');

      await f.hydrate(f.owning(['s1'], updatedAt: _kEditStamp));

      expect((await f.copyRows()).single.note, isNull);
    });

    test("keeps the recorded copy's key, and what it superseded", () async {
      await f.seedConfirmed(['s1']);
      final stuck = await f.exhaust(await f.update(rating: 2));
      final add = await f.addCopy();
      await f.update(comment: 'Later');
      final answer = f.server().withCopies([
        serverCopy('s1'),
        _keyed('s2', f.copyIdOf(add)),
      ]);
      await f.ackAdd(add, answer, made: 's2');

      await f.repo.writeOwnedCopy(_kServerId, serverCopy('s2', note: 'Edited'));

      expect(
        await recorded(),
        _copyOf(
          f.server(updatedAt: _kEditStamp).withCopies([
            serverCopy('s1'),
            _keyed('s2', f.copyIdOf(add)).copyWith(note: 'Edited'),
          ]),
          superseded: {stuck.id},
        ),
      );
    });

    test("a copy the recording doesn't list is left out", () async {
      await f.seedConfirmed(['s1']);
      final add = await f.addCopy();
      final before = await column();

      await f.repo.writeOwnedCopy(
        _kServerId,
        serverCopy(f.copyIdOf(add), note: 'Edited'),
      );

      expect(await column(), before);
      expect(
        (await f.copyRows())
            .singleWhere((copy) => copy.id == f.copyIdOf(add))
            .note,
        'Edited',
      );
    });

    test('a clean entry records nothing', () async {
      await f.seedConfirmed(['s1']);

      await f.repo.writeOwnedCopy(_kServerId, edited);

      expect(await column(), isNull);
      expect((await f.copyRows()).single.note, 'Edited');
    });

    test("a recording that won't decode is left as it is", () async {
      await f.seedConfirmed(['s1']);
      await f.update(rating: 8);
      await leave('{"entry": "corrupt"}');

      await f.repo.writeOwnedCopy(_kServerId, edited);

      expect(await column(), '{"entry": "corrupt"}');
      expect((await f.copyRows()).single.note, 'Edited');
    });
  });

  group('a merge that leaves the row to the queue records the copy it '
      'brings', () {
    test("a dirty row records another device's newer copy, and shows its "
        'own values', () async {
      await f.seedConfirmed(['s1'], rating: 7);
      final edit = await f.update(comment: 'Mine');
      final newer = f.owning(
        ['s1', 's2'],
        rating: 9,
        updatedAt: DateTime.utc(2026, 4),
      );

      await f.hydrate(newer);

      expect(await recorded(), _copyOf(newer));
      final row = await f.row();
      expect(
        (row.isDirty, row.rating, row.comment, row.quantity),
        (true, 7, 'Mine', 1),
      );
      expect(await f.owned(), {'s1'});
      expect(await f.outstandingIds(), [edit.id]);
    });

    test('an older page is not recorded', () async {
      await f.hydrate(
        f.owning(['s1'], rating: 7, updatedAt: DateTime.utc(2026, 4)),
      );
      await f.update(comment: 'Mine');
      final before = await column();

      await f.hydrate(
        f.owning(['s1', 's2'], rating: 9, updatedAt: DateTime.utc(2026, 3)),
      );

      expect(await column(), before);
    });

    test('an equal stamp is', () async {
      await f.seedConfirmed(['s1'], rating: 7);
      await f.update(comment: 'Mine');
      // Stamped as the copy the edit recorded is.
      final same = f.owning(['s1', 's2'], rating: 9);

      await f.hydrate(same);

      expect(await recorded(), _copyOf(same));
    });

    test('a tombstone is recorded', () async {
      await f.seedConfirmed(['s1'], rating: 7);
      await f.update(comment: 'Mine');
      final removed = f
          .server(
            deletedAt: DateTime.utc(2026, 3),
            updatedAt: DateTime.utc(2026, 3),
          )
          .snapshot;

      await f.hydrate(removed);

      expect(await recorded(), _copyOf(removed));
      final row = await f.row();
      expect((row.deletedAt, row.comment, row.isDirty), (null, 'Mine', true));
      expect(await f.owned(), {'s1'});
    });

    test("a local-only row records the server's copy under its other "
        'id', () async {
      final added = await f.add();
      final other = f.owning(['o1'], id: 'gc-other', rating: 5);

      await f.hydrate(other);

      expect(await recorded(added.id), _copyOf(other));
      final row = await f.row();
      expect(
        (row.id, row.isLocalOnly, row.quantity, row.rating),
        (added.id, true, 1, null),
      );
      expect(f.repo.reconciledCollectionEntryId(added.id), isNull);
      expect(
        (await f.ops()).map((op) => op.collectionEntryId).toSet(),
        {added.id},
      );
    });

    test('a row dirty before the column came records it, with nothing '
        'superseded', () async {
      await f.seedConfirmed(['s1'], rating: 7);
      await f.update(rating: 8);
      await leave(null);
      final read = f.owning(['s1'], rating: 7);

      await f.hydrate(read);

      expect(await recorded(), _copyOf(read));
    });

    test('a row dirty before the column came records it with the ops the op '
        'delivered last moved past superseded', () async {
      await f.seedConfirmed(['s1'], rating: 7);
      final stuck = await f.exhaust(await f.update(comment: 'Stuck'));
      final sent = await f.update(rating: 8);
      await f.update(favorite: true);
      await f.ack(sent, f.owning(['s1'], rating: 8));
      await leave(null);
      final read = f.owning(
        ['s1'],
        rating: 8,
        updatedAt: DateTime.utc(2026, 4),
      );

      await f.hydrate(read);

      expect(await recorded(), _copyOf(read, superseded: {stuck.id}));
    });

    test('a live copy of a removal confirmed since the read is not recorded '
        'on the re-add', () async {
      await f.seedConfirmed(['s1']);
      final removal = await f.removeEntry();
      // The read is asked for, and finds the entry live.
      final askedAt = await f.repo.removalMark();
      final stale = f.owning(['s1']);
      // Then the removal is confirmed, and the game added again.
      await f.ack(removal, f.removed());
      expect(await f.rows(), isEmpty);
      await seedPlatformGame(f.db);
      final readded = await f.add();

      await f.repo.mergeFromServer([stale], removalsSince: askedAt);

      expect(await column(readded.id), isNull);
    });

    test('a clean row kept for its newer stamp records nothing', () async {
      await f.hydrate(f.owning(['s1'], updatedAt: DateTime.utc(2026, 4)));

      await f.hydrate(
        f.owning(['s1', 's2'], rating: 9, updatedAt: DateTime.utc(2026, 3)),
      );

      final row = await f.row();
      expect((row.isDirty, row.rating, row.serverCopy), (false, null, null));
    });

    test('the list of superseded ops survives a refresh', () async {
      await f.seedConfirmed(['s1']);
      final stuck = await f.exhaust(await f.update(rating: 8));
      final sent = await f.update(comment: 'Sent');
      await f.update(favorite: true);
      await f.ack(sent, f.owning(['s1'], comment: 'Sent'));
      expect((await recorded())!.superseded, {stuck.id});
      final newer = f.owning(
        ['s1', 's2'],
        comment: 'Sent',
        updatedAt: DateTime.utc(2026, 4),
      );

      await f.hydrate(newer);

      expect(await recorded(), _copyOf(newer, superseded: {stuck.id}));
    });

    test("a copy correction's read-back (#1134) records the corrected copy "
        'on an entry with queued ops', () async {
      await f.seedConfirmed(['s1', 's2'], rating: 7);
      final edit = await f.update(rating: 8);
      // Read before the correction is sent, as CopyCorrections reads it.
      final mark = await f.repo.removalMark();
      // The server takes s2 back, and the entry read again owns s1 alone.
      final readBack = f.owning(
        ['s1'],
        rating: 7,
        updatedAt: DateTime.utc(2026, 4),
      );

      await f.repo.mergeFromServer([readBack], removalsSince: mark);

      expect(await recorded(), _copyOf(readBack));
      expect((await f.row()).rating, 8);
      expect(await f.outstandingIds(), [edit.id]);
    });

    test('a removed row left to an add still to be sent records the read '
        'that finds the entry owned', () async {
      // Removed on another device while a copy was added and removed here.
      await f.seedConfirmed(['s1']);
      final edit = await f.update(rating: 5);
      final add = await f.addCopy();
      await f.removeCopy(f.copyIdOf(add));
      await f.ack(edit, f.removed());
      final kept = await f.row();
      expect((kept.deletedAt != null, kept.isLocalOnly), (true, true));
      // Added again on another device since.
      final owned = f.owning(['s7'], updatedAt: DateTime.utc(2026, 9));

      await f.hydrate(owned);

      expect(await recorded(), _copyOf(owned));
      expect(
        (await f.row()).copyWith(serverCopy: Value(kept.serverCopy)),
        kept,
      );
    });

    test("a recorded copy that won't decode is left as it is", () async {
      await f.seedConfirmed(['s1']);
      await f.update(rating: 8);
      await leave('{"entry": "corrupt"}');

      await f.hydrate(
        f.owning(['s1', 's2'], updatedAt: DateTime.utc(2026, 4)),
      );

      expect(await column(), '{"entry": "corrupt"}');
    });
  });

  group('a random walk', () {
    // The seeds to walk: `--dart-define=FIRST_WALK=` and `WALKS=`.
    const first = int.fromEnvironment('FIRST_WALK');
    const walks = int.fromEnvironment('WALKS', defaultValue: 40);
    for (var seed = first; seed < first + walks; seed++) {
      final migrated = seed.isOdd;
      // Each way to end, with and without a row from before the column.
      final discarded = seed % 4 >= 2;
      test(
        'each row records the copy the server last sent it while it is '
        'dirty, and none once clean (seed $seed'
        '${migrated ? ', a row dirty before the column came' : ''}'
        '${discarded ? ', every op discarded at the end' : ''})',
        () async {
          final walk = await _Walk.open(
            CollectionFixture.over(f.db, ticking: true),
            Random(seed),
            migrated: migrated,
          );
          await walk.run(steps: 60, discardEverything: discarded);
        },
      );
    }
  });
}

/// A read the walk asked for: what the server answered, and the removal mark
/// read before it was asked.
class _Read {
  _Read(this.answer, this.mark);

  final CollectionEntrySnapshot answer;
  final int mark;

  /// Whether this device has confirmed a removal of the entry since.
  bool removedSince = false;
}

/// A copy the walk's server holds.
class _WalkCopy {
  _WalkCopy(this.id, this.key, this.createdAt);

  final String id;

  /// The key of the add that made it, if an add of this device did.
  final String? key;
  final DateTime createdAt;
  bool owned = true;
}

/// The server's side of the fixture entry in the walk: what this device's
/// requests and another device's writes leave there. The checks go by what
/// this sent, never by what the repository stored.
class _WalkServer {
  _WalkServer() {
    _make(null);
    _make(null);
    _wrote();
  }

  int? rating;
  bool? favorite;
  String? comment;
  final List<_WalkCopy> copies = [];
  DateTime? removedAt;
  late DateTime updatedAt;
  DateTime _now = DateTime.utc(2026, 6);
  int _ids = 0;

  bool get _owns => copies.any((copy) => copy.owned);

  _WalkCopy _make(String? key) {
    final copy = _WalkCopy('s${_ids++}', key, _now);
    copies.add(copy);
    return copy;
  }

  _WalkCopy? _madeFor(String key) {
    for (final copy in copies) {
      if (copy.key == key) return copy;
    }
    return null;
  }

  /// Brings the removal into line with the copies, as every write does, and
  /// stamps the entry later than any write before it.
  void _wrote() {
    _now = _now.add(const Duration(seconds: 1));
    if (_owns) {
      removedAt = null;
    } else {
      removedAt ??= _now;
    }
    updatedAt = _now;
  }

  /// The entry as the server sends it to its owner.
  CollectionEntrySnapshot snapshot() {
    final owned = [
      for (final copy in copies)
        if (copy.owned)
          CollectionCopy(
            id: copy.id,
            createdAt: copy.createdAt,
            clientRequestId: copy.key,
          ),
    ];
    return CollectionEntrySnapshot(
      entry: GameCollection(
        id: _kServerId,
        userId: CollectionFixture.userId,
        platformGameId: kFixturePlatformGameId,
        medium: GameMedium.physical,
        quantity: owned.length,
        rating: rating,
        favorite: favorite,
        comment: comment,
        deletedAt: removedAt,
        createdAt: DateTime.utc(2026),
        updatedAt: updatedAt,
      ),
      copies: owned,
    );
  }

  /// An entry add: a removed entry gets one copy, under the add's key, and
  /// an owned one none. A repeat under a key it holds only stamps it.
  CollectionEntrySnapshot addEntry(AddToCollectionOperation op) {
    final key = op.copyId;
    if (key == null || _madeFor(key) == null) {
      if (!_owns) _make(key);
      rating = op.rating ?? rating;
      comment = op.comment ?? comment;
    }
    _wrote();
    return snapshot();
  }

  /// An edit, which a removed entry takes too.
  CollectionEntrySnapshot update(UpdateCollectionOperation op) {
    rating = op.clear.contains(ClearableEntryField.rating)
        ? null
        : op.rating ?? rating;
    comment = op.clear.contains(ClearableEntryField.comment)
        ? null
        : op.comment ?? comment;
    favorite = op.favorite ?? favorite;
    _wrote();
    return snapshot();
  }

  /// A copy add: a repeat under a key answers the copy that key made. One to
  /// a removed entry acquires it again.
  ({CollectionEntrySnapshot answer, String made}) addCopy(String key) {
    final copy = _madeFor(key) ?? _make(key);
    _wrote();
    return (answer: snapshot(), made: copy.id);
  }

  /// A copy removal. One of a copy gone already changes nothing.
  CollectionEntrySnapshot removeCopy(String copyId) {
    for (final copy in copies) {
      if (copy.id == copyId && copy.owned) {
        copy.owned = false;
        _wrote();
      }
    }
    return snapshot();
  }

  /// An entry removal, or null when the entry is removed already.
  CollectionEntrySnapshot? removeEntry() {
    if (removedAt != null) return null;
    for (final copy in copies) {
      copy.owned = false;
    }
    _wrote();
    return snapshot();
  }

  /// A change another device makes.
  void elsewhere(Random random) {
    final owned = [
      for (final copy in copies)
        if (copy.owned) copy,
    ];
    switch (random.nextInt(3)) {
      case 0:
        rating = random.nextInt(10) + 1;
      case 1:
        _make('elsewhere-$_ids');
      case _:
        if (owned.isEmpty) return;
        owned[random.nextInt(owned.length)].owned = false;
    }
    _wrote();
  }
}

/// This device, driven at random over the walk's server, with the record the
/// checks go by: the ops it queued, which of them are done, and the server's
/// copy the row should record, by what the server sent.
class _Walk {
  _Walk._(this.f, this._random);

  /// One over [f], whose clock should move with every read. With
  /// [migrated], the row starts dirty with no copy recorded, as one changed
  /// before the column came.
  static Future<_Walk> open(
    CollectionFixture f,
    Random random, {
    required bool migrated,
  }) async {
    final walk = _Walk._(f, random);
    await walk._hydrate();
    if (migrated) {
      await walk._edit();
      await walk.f.db
          .update(walk.f.db.gameCollectionsTable)
          .write(const GameCollectionsTableCompanion(serverCopy: Value(null)));
      // It still shows the edit over the copy it was stored as, [_base].
      walk._expected = null;
    }
    await walk._check('the start');
    return walk;
  }

  final CollectionFixture f;
  final Random _random;
  final _WalkServer _server = _WalkServer();

  /// Every op this device queued, by queue entry, in queue order, and each
  /// as it was queued.
  final List<String> _queued = [];
  final Map<String, SyncOperation> _opOf = {};

  /// The ops of [_queued] that are done: acknowledged, or ended unsent by
  /// the answer to the add of the copy they remove.
  final Set<String> _done = {};

  /// The server's copy the row was last stored clean as, while it is clean.
  CollectionEntrySnapshot? _clean;

  /// The server's copy the row records while it is dirty.
  CollectionServerCopy? _expected;

  /// The server's copy the row was built on while it is dirty: the ops it
  /// doesn't supersede, replayed over it, give the row. It is what the row
  /// recorded until a merge recorded a later copy, which changes what the row
  /// records and not what it shows (#548).
  CollectionServerCopy? _base;

  /// The superseded ops of a removal the server reported done, while the row
  /// records it: a tombstone of the row's own values, which this record
  /// doesn't hold, so only its shape is checked.
  ///
  /// Stamped older than any copy the server sends, so the next read the row
  /// takes is recorded over it.
  Set<String>? _ownTombstone;

  /// Reads asked for and not yet merged, in the order they were asked.
  final List<_Read> _reads = [];

  final List<String> _steps = [];

  List<String> get _outstanding => [
    for (final id in _queued)
      if (!_done.contains(id)) id,
  ];

  bool _acquires(String id) => switch (_opOf[id]) {
    AddCopyOperation() => true,
    AddToCollectionOperation(:final raised) => raised != true,
    _ => false,
  };

  Future<void> run({
    required int steps,
    required bool discardEverything,
  }) async {
    for (var step = 0; step < steps; step++) {
      await _check(await _step());
    }
    if (discardEverything) return _discardEverything();
    // Everything sent, then a read of everything.
    while (true) {
      for (final queued in await f.queue.getOutstandingEntries()) {
        if (queued.isStuck) await f.queue.retry(queued.id);
      }
      final ready = await _ready();
      if (ready.isEmpty) break;
      await _deliver(ready.first);
      await _check('send everything');
    }
    expect(await f.queue.getOutstandingEntries(), isEmpty);
    await _hydrate();
    await _check('a read of everything');
    for (final row in await f.rows()) {
      expect(row.isDirty, isFalse);
      expect(row.serverCopy, isNull);
    }
  }

  /// The other way to end (#548): a read of everything, which each row with
  /// changes queued records, then every op given up, oldest first. The row
  /// is then the entry the server holds, clean, or gone with one it removed,
  /// with no read after the discards.
  Future<void> _discardEverything() async {
    final held = _server.snapshot();
    // A hydrate caches its page's summaries before it merges the entries.
    await _recache();
    await f.repo.mergeFromServer([
      held,
    ], removalsSince: await f.repo.removalMark());
    final reason = 'after ${_steps.join(', ')}';
    while (true) {
      final queued = await f.queue.getOutstandingEntries();
      if (queued.isEmpty) break;
      final oldest = queued.first;
      if (!oldest.isStuck) {
        await f.queue.park(oldest.id, error: 'rejected: 400');
      }
      expect(await f.repo.discardQueuedOp(oldest.id), isTrue, reason: reason);
    }
    final rows = await f.rows();
    if (held.entry.isDeleted) {
      expect(rows, isEmpty, reason: reason);
      expect(await f.allCopyRows(), isEmpty, reason: reason);
      return;
    }
    final row = rows.single;
    expect(
      (
        id: row.id,
        isDirty: row.isDirty,
        isLocalOnly: row.isLocalOnly,
        removed: row.deletedAt != null,
        serverCopy: row.serverCopy,
        updatedAt: row.updatedAt.toUtc(),
        quantity: row.quantity,
        rating: row.rating,
        comment: row.comment,
        favorite: row.favorite,
      ),
      (
        id: _kServerId,
        isDirty: false,
        isLocalOnly: false,
        removed: false,
        serverCopy: null,
        updatedAt: held.entry.updatedAt,
        quantity: held.entry.quantity,
        rating: held.entry.rating,
        comment: held.entry.comment,
        favorite: held.entry.favorite,
      ),
      reason: reason,
    );
    expect(
      _byId([
        for (final copy in await f.allCopyRows())
          (copy.id, copy.removedAt != null),
      ]),
      _byId([for (final copy in held.copies) (copy.id, false)]),
      reason: reason,
    );
  }

  Future<String> _step() async {
    final roll = _random.nextInt(108);
    final (String what, Future<void> Function() run) = switch (roll) {
      < 12 => ('edit', _edit),
      < 22 => ('add a copy', _addCopy),
      < 30 => ('remove a copy', _removeCopy),
      < 34 => ('remove the game', _removeGame),
      < 40 => ('add the game', _addGame),
      < 72 => ('send', _send),
      < 78 => ('retry a stuck op', _retry),
      < 86 => ('read', _hydrate),
      < 92 => ('another device', () async => _server.elsewhere(_random)),
      < 96 => ('restart', _restart),
      < 100 => ('prune', f.queue.purgeCompleted),
      < 104 => ('ask for a read', () async => _reads.add(await _ask())),
      _ => ('an earlier read arrives', _lateRead),
    };
    await run();
    _steps.add(what);
    return what;
  }

  // ── Local writes ───────────────────────────────────────────────────────

  Future<GameCollectionsTableData?> _live() async => [
    for (final row in await f.rows())
      if (row.deletedAt == null) row,
  ].firstOrNull;

  /// Runs a local write that returns the ops it queued, and notes what the
  /// row records by then: its first change on a clean row records the copy
  /// it was stored as, a fresh row records none, and a dirty one keeps what
  /// it has.
  ///
  /// A clean row shows none of the ops still queued, as when a read stored
  /// it after a purge left a stuck one, so the first change supersedes them.
  Future<void> _local(Future<List<String>> Function() write) async {
    final hadRow = (await f.rows()).isNotEmpty;
    final before = _outstanding.toSet();
    final ids = await write();
    if (ids.isEmpty) return;
    for (final id in ids) {
      _queued.add(id);
      _opOf[id] = (await f.queue.getEntry(id))!.operation;
    }
    final clean = _clean;
    if (!hadRow) {
      _expected = _base = null;
      _ownTombstone = null;
    } else if (clean != null) {
      _expected = _base = CollectionServerCopy(
        snapshot: clean.copyWith(
          copies: [
            for (final copy in clean.copies)
              if (copy.isOwned) copy.copyWith(clientRequestId: null),
          ],
        ),
        superseded: before,
      );
      _ownTombstone = null;
    }
    _clean = null;
  }

  Future<void> _edit() async {
    final row = await _live();
    if (row == null) return;
    final pick = _random.nextInt(4);
    await _local(() async {
      final edited = await f.repo.updateCollectionEntry(
        id: row.id,
        rating: pick == 0 ? _random.nextInt(10) + 1 : null,
        comment: pick == 1 ? 'Comment ${_random.nextInt(100)}' : null,
        favorite: pick == 2 ? _random.nextBool() : null,
        clear: pick == 3 ? const {ClearableEntryField.rating} : const {},
      );
      return [edited.syncQueueId];
    });
  }

  Future<void> _addCopy() async {
    final row = await _live();
    if (row == null || row.quantity >= 4) return;
    await _local(
      () async => [(await f.repo.addCopy(collectionId: row.id)).syncQueueId],
    );
  }

  Future<void> _removeCopy() async {
    final row = await _live();
    if (row == null) return;
    final owned = [
      for (final copy in await f.copyRows(row.id))
        if (copy.removedAt == null) copy.id,
    ];
    if (owned.isEmpty) return;
    final copyId = owned[_random.nextInt(owned.length)];
    await _local(() async {
      final removed = await f.repo.removeCopy(
        collectionId: row.id,
        copyId: copyId,
      );
      return [?removed?.syncQueueId];
    });
  }

  Future<void> _removeGame() async {
    final row = await _live();
    if (row == null) return;
    await _local(
      () async => [?(await f.repo.removeFromCollection(row.id))?.syncQueueId],
    );
  }

  Future<void> _addGame() async {
    final row = await _live();
    if (row != null && row.quantity >= 3) return;
    await _recache();
    await _local(() async {
      final added = await f.repo.addToCollection(
        platformGameId: kFixturePlatformGameId,
        medium: GameMedium.physical,
        quantity: 1 + _random.nextInt(2),
        rating: _random.nextBool() ? null : _random.nextInt(10) + 1,
      );
      return [for (final queued in added.queued) queued.syncQueueId];
    });
  }

  /// Caches the game again if a purge pruned it, as browsing to it does.
  Future<void> _recache() async {
    if ((await f.db.select(f.db.platformGamesTable).get()).isNotEmpty) return;
    await f.db.delete(f.db.gameAccessTable).go();
    await f.db.delete(f.db.platformGameAccessTable).go();
    if ((await f.db.select(f.db.gamesTable).get()).isEmpty) {
      await seedPlatformGame(f.db, readableBy: CollectionFixture.userId);
    }
  }

  // ── The sender ─────────────────────────────────────────────────────────

  /// The ops a sender may take now: the first of each entry's that is not
  /// stuck, nor held by a stuck one.
  Future<List<SyncQueueEntry>> _ready() async {
    final localOnly = await f.repo.getLocalOnlyIds();
    final byEntry = <String, List<SyncQueueEntry>>{};
    for (final queued in await f.queue.getOutstandingEntries()) {
      byEntry
          .putIfAbsent(queued.operation.collectionEntryId!, () => [])
          .add(queued);
    }
    return [
      for (final MapEntry(key: id, value: ops) in byEntry.entries)
        ?ops
            .where(
              (queued) =>
                  !queued.isStuck &&
                  !CollectionOpOrder.heldByStuck(
                    ops,
                    localOnly: localOnly.contains(id),
                  ).contains(queued),
            )
            .firstOrNull,
    ];
  }

  Future<void> _send() async {
    final ready = await _ready();
    if (ready.isEmpty) return;
    final queued = ready[_random.nextInt(ready.length)];
    final roll = _random.nextInt(20);
    if (roll < 2) {
      // Refused for good.
      await f.queue.park(queued.id, error: 'rejected: 400');
    } else if (roll < 4) {
      // Its retries run out without reaching the server.
      await f.exhaust(queued);
    } else if (roll < 6) {
      // It never reaches the server.
      if (!await f.queue.claim(queued.id, payload: queued.payload)) return;
      await f.queue.markFailed(queued.id, error: 'timeout');
    } else if (roll < 9) {
      // The server does it, and its answer is lost.
      if (!await f.queue.claim(queued.id, payload: queued.payload)) return;
      await _request(queued);
      await f.queue.markFailed(queued.id, error: 'timeout');
    } else {
      await _deliver(queued);
    }
  }

  Future<void> _deliver(SyncQueueEntry queued) async {
    expect(await f.queue.claim(queued.id, payload: queued.payload), isTrue);
    await (await _request(queued))();
  }

  Future<void> _retry() async {
    final stuck = [
      for (final queued in await f.queue.getOutstandingEntries())
        if (queued.isStuck) queued,
    ];
    if (stuck.isEmpty) return;
    await f.queue.retry(stuck[_random.nextInt(stuck.length)].id);
  }

  /// Has the server do [queued], and returns what stores its answer here.
  Future<Future<void> Function()> _request(SyncQueueEntry queued) async {
    final id = queued.id;
    switch (queued.operation) {
      case final AddToCollectionOperation op:
        final answer = _server.addEntry(op);
        final key = op.copyId;
        return () => _acknowledge(
          id,
          answer,
          copyMove: key == null
              ? null
              : (
                  localId: key,
                  serverId: [
                    for (final copy in answer.copies)
                      if (copy.clientRequestId == key) copy.id,
                  ].firstOrNull,
                ),
        );
      case final UpdateCollectionOperation op:
        final answer = _server.update(op);
        return () => _acknowledge(id, answer);
      case RemoveFromCollectionOperation(:final collectionId):
        final answer = _server.removeEntry();
        if (answer == null) return () => _confirmRemoved(id, collectionId);
        return () => _acknowledge(id, answer);
      case AddCopyOperation(:final clientRequestId):
        final (:answer, :made) = _server.addCopy(clientRequestId);
        return () => _acknowledge(
          id,
          answer,
          copyMove: (localId: clientRequestId, serverId: made),
        );
      case RemoveCopyOperation(:final copyId):
        final answer = _server.removeCopy(copyId);
        return () => _acknowledge(id, answer);
      case SetCollectionSharingOperation() ||
          ExcludeGameOperation() ||
          RestoreExcludedGameOperation() ||
          CreateHouseholdOperation() ||
          CreateEventOperation():
        throw StateError('not a collection op');
    }
  }

  /// The ops still outstanding besides [id], and the ones of them queued
  /// before it: what its answer supersedes.
  ({List<String> remaining, Set<String> before}) _behind(String id) {
    final at = _queued.indexOf(id);
    final remaining = [
      for (final other in _outstanding)
        if (other != id) other,
    ];
    return (
      remaining: remaining,
      before: {
        for (final other in remaining)
          if (_queued.indexOf(other) < at) other,
      },
    );
  }

  /// Stores [answer] to the op [id], noting what the row records by then.
  Future<void> _acknowledge(
    String id,
    CollectionEntrySnapshot answer, {
    CopyMove? copyMove,
  }) async {
    // An add's answer that lists no copy of its own ends the removals of
    // that copy unsent.
    if (copyMove case (localId: final key, serverId: null)) {
      for (final other in _outstanding) {
        if (_opOf[other] case RemoveCopyOperation(:final copyId)
            when copyId == key) {
          _done.add(other);
        }
      }
    }
    final (:remaining, :before) = _behind(id);
    // A live answer for an entry whose last row a purge took, with its game,
    // is stored nowhere: there is no game to store it under (#469).
    final stored =
        (await f.rows()).isNotEmpty ||
        (await f.db.select(f.db.platformGamesTable).get()).isNotEmpty;
    _done.add(id);
    // A tombstone of a removal reported done is older than any answer.
    final recorded = _ownTombstone == null ? _expected : null;
    _ownTombstone = null;
    _clean = null;
    if (answer.entry.deletedAt == null) {
      if (!stored) {
        _expected = _base = null;
      } else if (remaining.isEmpty) {
        _clean = answer;
        _expected = _base = null;
      } else {
        _base = CollectionServerCopy(snapshot: answer, superseded: before);
        // A read recorded since, stamped later than the answer, stays
        // recorded, superseding what the answer does too.
        _expected =
            recorded != null &&
                recorded.snapshot.entry.updatedAt.isAfter(
                  answer.entry.updatedAt,
                )
            ? CollectionServerCopy(
                snapshot: recorded.snapshot,
                superseded: {...recorded.superseded, ...before},
              )
            : _base;
      }
    } else {
      // Kept for an add still queued, or else purged.
      _expected = _base = remaining.any(_acquires)
          ? CollectionServerCopy(
              snapshot: answer.copyWith(
                entry: answer.entry.copyWith(quantity: 0),
                copies: const [],
              ),
              superseded: before,
            )
          : null;
      _removalConfirmed();
    }
    await f.repo.reconcileFromServer(
      answer,
      completedSyncQueueId: id,
      copyMove: copyMove,
    );
  }

  /// Settles the removal [id], which the server reports done already.
  Future<void> _confirmRemoved(String id, String collectionId) async {
    final hasRow = (await f.rows()).any((row) => row.id == collectionId);
    final (:remaining, :before) = _behind(id);
    _done.add(id);
    if (hasRow) {
      _clean = null;
      _expected = _base = null;
      _ownTombstone = remaining.any(_acquires) ? before : null;
      _removalConfirmed();
    }
    await f.repo.confirmRemoved(collectionId, completedSyncQueueId: id);
  }

  /// Notes a removal of the entry confirmed here, after every read asked for
  /// so far.
  void _removalConfirmed() {
    for (final read in _reads) {
      read.removedSince = true;
    }
  }

  // ── Reads ──────────────────────────────────────────────────────────────

  /// Asks for a read of what the server holds now, the removal mark first,
  /// as a hydrate does.
  Future<_Read> _ask() async {
    final mark = await f.repo.removalMark();
    return _Read(_server.snapshot(), mark);
  }

  /// Merges what the server holds, as a read asked for just now does.
  Future<void> _hydrate() async => _merge(await _ask());

  /// Merges a read asked for earlier: older than what the server holds since,
  /// or made before a removal confirmed here since.
  Future<void> _lateRead() async {
    if (_reads.isEmpty) return;
    await _merge(_reads.removeAt(_random.nextInt(_reads.length)));
  }

  /// The app started again: the reads it had asked for are gone with it.
  Future<void> _restart() async {
    f.repo = f.otherTab();
    _reads.clear();
  }

  /// Merges [read], noting what the row records by then. Not while a removed
  /// row is kept for an add: a read that finds the entry owned may store it
  /// over the row, with the ops still queued replayed, which this record
  /// doesn't follow.
  Future<void> _merge(_Read read) async {
    final rows = await f.rows();
    if (rows.any((row) => row.deletedAt != null && row.isLocalOnly)) return;
    final answer = read.answer;
    final live = answer.entry.deletedAt == null;
    // A live copy of an entry removed here since writes nothing: it would
    // bring the entry back.
    final passedOver = live && read.removedSince;
    await _recache();
    final clean = _clean;
    if (rows.isEmpty) {
      if (!passedOver) _storedClean(live ? answer : null);
    } else if (clean != null) {
      // A clean row is stored as the server has it, or purged with a removed
      // entry, unless it holds a copy stamped later.
      final older = clean.entry.updatedAt.isAfter(answer.entry.updatedAt);
      if (!older && !passedOver) _storedClean(live ? answer : null);
    } else if (!passedOver) {
      // A dirty row is left to the queue, but records the copy unless the
      // one it records is stamped later (#548).
      final recorded = _expected;
      if (_ownTombstone case final superseded?) {
        // The tombstone of a removal reported done is older than any read,
        // and what it superseded stays superseded. The row still shows the
        // ops replayed over that tombstone, which only the row has.
        _base = CollectionServerCopy.decode(rows.single.serverCopy);
        _expected = CollectionServerCopy(
          snapshot: answer,
          superseded: superseded,
        );
        _ownTombstone = null;
      } else if (recorded == null ||
          !recorded.snapshot.entry.updatedAt.isAfter(answer.entry.updatedAt)) {
        _expected = CollectionServerCopy(
          snapshot: answer,
          superseded: recorded?.superseded ?? const {},
        );
      }
    }
    await f.repo.mergeFromServer([answer], removalsSince: read.mark);
  }

  /// Notes the row stored clean as [snapshot], or gone with a removed entry.
  void _storedClean(CollectionEntrySnapshot? snapshot) {
    _clean = snapshot;
    _expected = _base = null;
    _ownTombstone = null;
  }

  // ── Checks ─────────────────────────────────────────────────────────────

  Future<void> _check(String after) async {
    final reason =
        'after ${_steps.length} steps, the last: '
        '${_steps.skip(max(0, _steps.length - 12)).join(', ')}';
    expect(
      {for (final queued in await f.queue.getOutstandingEntries()) queued.id},
      _outstanding.toSet(),
      reason: 'the walk keeps the queue as it is ($after): $reason',
    );
    final rows = await f.rows();
    expect(rows.length, lessThanOrEqualTo(1), reason: reason);
    if (rows.isEmpty) {
      // A row stored clean as a live entry is only purged with its removal.
      expect(
        _clean,
        isNull,
        reason: 'no row, though one was stored clean ($after): $reason',
      );
      return;
    }
    final row = rows.single;
    expect(row.isDirty, _clean == null, reason: 'dirty ($after): $reason');
    if (!row.isDirty) {
      expect(row.serverCopy, isNull, reason: 'clean ($after): $reason');
      return;
    }
    final recorded = CollectionServerCopy.decode(row.serverCopy);
    if (_ownTombstone case final superseded?) {
      expect(recorded, isNotNull, reason: reason);
      final entry = recorded!.snapshot.entry;
      expect(
        (entry.id, entry.isDeleted, entry.quantity),
        (_kServerId, true, 0),
        reason: 'a removal reported done ($after): $reason',
      );
      expect(recorded.snapshot.copies, isEmpty, reason: reason);
      expect(recorded.superseded, superseded, reason: reason);
    } else {
      expect(
        _normal(recorded),
        _normal(_expected),
        reason: 'recorded ($after): $reason',
      );
    }
    // The tombstone of a removal reported done holds the row's own values,
    // which only the row has.
    final base = _ownTombstone == null ? _base : recorded;
    if (base != null) await _replays(row, base, '($after): $reason');
  }

  /// Checks that the ops [base] doesn't supersede, replayed over it, leave
  /// the row as it stands. Until a merge records a later copy, [base] is what
  /// the row records, and this is what a discard of one of them will undo.
  Future<void> _replays(
    GameCollectionsTableData row,
    CollectionServerCopy base,
    String reason,
  ) async {
    final replayed = replayCollectionOps(base.snapshot, [
      for (final queued in await f.queue.getOutstandingEntries())
        if (queued.operation.collectionEntryId == row.id &&
            !base.superseded.contains(queued.id))
          queued,
    ], now: CollectionFixture.now);
    String shown({
      required bool removed,
      required int quantity,
      required int? rating,
      required String? comment,
      required bool? favorite,
      required Iterable<(String, bool)> copies,
    }) =>
        'removed: $removed, quantity: $quantity, rating: $rating, '
        'comment: $comment, favorite: $favorite, copies: ${_byId(copies)}';
    final entry = replayed.entry;
    expect(
      shown(
        removed: entry.isDeleted,
        quantity: entry.quantity,
        rating: entry.rating,
        comment: entry.comment,
        favorite: entry.favorite,
        copies: [
          for (final copy in replayed.copies) (copy.id, copy.removedAt != null),
        ],
      ),
      shown(
        removed: row.deletedAt != null,
        quantity: row.quantity,
        rating: row.rating,
        comment: row.comment,
        favorite: row.favorite,
        copies: [
          for (final copy in await f.copyRows(row.id))
            (copy.id, copy.removedAt != null),
        ],
      ),
      reason: 'replays to the row $reason',
    );
  }
}

/// [copy] as the checks compare it: the entry neither dirty nor local-only,
/// and its owned copies by id.
CollectionServerCopy? _normal(CollectionServerCopy? copy) => copy == null
    ? null
    : CollectionServerCopy(
        snapshot: CollectionEntrySnapshot(
          entry: copy.snapshot.entry.copyWith(
            isDirty: false,
            isLocalOnly: false,
          ),
          copies: [
            for (final listed in copy.snapshot.copies)
              if (listed.isOwned) listed.copyWith(isLocalOnly: false),
          ]..sort((a, b) => a.id.compareTo(b.id)),
        ),
        superseded: copy.superseded,
      );

/// [copies] by id, each marked when it is being removed.
List<String> _byId(Iterable<(String, bool)> copies) => [
  for (final (id, marked) in copies)
    if (marked) '$id (removed)' else id,
]..sort();
