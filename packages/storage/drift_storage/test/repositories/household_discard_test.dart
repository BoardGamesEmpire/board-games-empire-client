import 'dart:convert';

import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/household_repository_impl.dart';
import 'package:drift_storage/src/repositories/sync_queue_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';

import '../support/fixed_clock.dart';

const _kUserId = 'user-abc';

/// Discarding a stuck household create undoes it locally (#190).
void main() {
  late ServerDatabase db;
  late SyncQueueRepositoryImpl queue;
  late HouseholdRepositoryImpl repo;

  setUp(() {
    db = inMemoryServerDatabase();
    final clock = FixedClockService(DateTime.utc(2026, 10, 17, 12));
    queue = SyncQueueRepositoryImpl(db, clock, userId: _kUserId);
    repo = HouseholdRepositoryImpl(
      db: db,
      currentUserId: () => _kUserId,
      syncQueue: queue,
      clock: clock,
    );
  });

  tearDown(() async => db.close());

  test('deletes the local-only household, its members and the op', () async {
    final created = await repo.create(name: 'Smiths');
    await queue.park(created.syncQueueId, error: 'rejected: 400');

    expect(await repo.discardQueuedOp(created.syncQueueId), isTrue);

    expect(await db.select(db.householdsTable).get(), isEmpty);
    expect(await db.select(db.householdMembersTable).get(), isEmpty);
    expect(await queue.getAllEntries(), isEmpty);
    expect(await repo.getHouseholds(), isEmpty);
  });

  test('leaves other households alone', () async {
    final kept = await repo.create(name: 'Joneses');
    final discarded = await repo.create(name: 'Smiths');
    await queue.park(discarded.syncQueueId, error: 'rejected: 400');

    await repo.discardQueuedOp(discarded.syncQueueId);

    expect((await repo.getHouseholds()).map((h) => h.id), [kept.household.id]);
    expect((await queue.getAllEntries()).map((e) => e.id), [kept.syncQueueId]);
  });

  test('changes nothing for a create that is no longer stuck, such as one '
      'another tab retried', () async {
    final created = await repo.create(name: 'Smiths');
    await queue.park(created.syncQueueId, error: 'rejected: 400');
    await queue.retry(created.syncQueueId);

    expect(await repo.discardQueuedOp(created.syncQueueId), isFalse);

    expect(await repo.getHouseholds(), hasLength(1));
    expect(await queue.getAllEntries(), hasLength(1));
  });

  test('changes nothing for a completed or unknown entry', () async {
    final created = await repo.create(name: 'Smiths');
    await queue.markCompleted(created.syncQueueId);

    await repo.discardQueuedOp(created.syncQueueId);
    await repo.discardQueuedOp('nonexistent');

    expect(await repo.getHouseholds(), hasLength(1));
    expect(await queue.getAllEntries(), hasLength(1));
  });

  group("an op that won't decode", () {
    /// Queued by a newer build, in another tab: the name is something this
    /// build can't read, but the op still names its local household.
    Future<void> unreadable(
      String syncQueueId,
      CreateHouseholdOperation operation,
    ) async {
      await queue.park(syncQueueId, error: 'rejected: 400');
      await db.customStatement(
        'UPDATE sync_queue SET payload = ? WHERE id = ?',
        [
          jsonEncode({...operation.toJson(), 'name': 7}),
          syncQueueId,
        ],
      );
      final entry = await queue.getEntry(syncQueueId);
      expect(() => entry!.operation, throwsA(isA<TypeError>()));
    }

    test('still deletes its local-only household, its members and the '
        'entry', () async {
      final kept = await repo.create(name: 'Joneses');
      final created = await repo.create(name: 'Smiths');
      await unreadable(created.syncQueueId, created.operation);

      expect(await repo.discardQueuedOp(created.syncQueueId), isTrue);

      expect((await repo.getHouseholds()).map((h) => h.id), [
        kept.household.id,
      ]);
      expect(await db.select(db.householdsTable).get(), hasLength(1));
      expect(
        (await db.select(db.householdMembersTable).get()).map(
          (m) => m.householdId,
        ),
        [kept.household.id],
      );
      expect((await queue.getAllEntries()).map((e) => e.id), [
        kept.syncQueueId,
      ]);
    });

    test('leaves a household the server has, and deletes the entry', () async {
      final created = await repo.create(name: 'Smiths');
      // The server has it, so it is no longer local-only. Its create stays
      // in the queue, as when the answer was lost.
      await repo.reconcileCreatedHousehold(
        created.household.copyWith(isDirty: false, isLocalOnly: false),
        localId: created.household.id,
      );
      await unreadable(created.syncQueueId, created.operation);

      expect(await repo.discardQueuedOp(created.syncQueueId), isTrue);

      expect(await queue.getEntry(created.syncQueueId), isNull);
      expect(await db.select(db.householdsTable).get(), hasLength(1));
    });

    test('that names no household only deletes the entry', () async {
      final created = await repo.create(name: 'Smiths');
      await queue.park(created.syncQueueId, error: 'rejected: 400');
      await db.customStatement(
        'UPDATE sync_queue SET payload = ? WHERE id = ?',
        ['{not json', created.syncQueueId],
      );

      expect(await repo.discardQueuedOp(created.syncQueueId), isTrue);

      expect(await queue.getAllEntries(), isEmpty);
      expect(await db.select(db.householdsTable).get(), hasLength(1));
    });

    test('that is no longer stuck changes nothing', () async {
      final created = await repo.create(name: 'Smiths');
      await unreadable(created.syncQueueId, created.operation);
      await queue.retry(created.syncQueueId);

      expect(await repo.discardQueuedOp(created.syncQueueId), isFalse);

      expect(await db.select(db.householdsTable).get(), hasLength(1));
      expect(await db.select(db.householdMembersTable).get(), hasLength(1));
      expect(await queue.getAllEntries(), hasLength(1));
    });
  });

  test('throws for a collection op, which is not its to discard', () async {
    final entry = await queue.enqueue(
      const RemoveFromCollectionOperation(collectionId: 'col-1'),
    );

    await expectLater(repo.discardQueuedOp(entry.id), throwsArgumentError);

    expect(await queue.getAllEntries(), hasLength(1));
  });
}
