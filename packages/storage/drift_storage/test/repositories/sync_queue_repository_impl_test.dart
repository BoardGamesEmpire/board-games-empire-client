import 'package:drift/drift.dart' show Value;
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/sync_queue_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';

import '../support/fixed_clock.dart';
import '../support/system_clock.dart';

const _kOperation = AddToCollectionOperation(
  localId: 'local-1',
  platformGameId: 'pg-1',
  medium: 'Physical',
);

/// The user every repository instance in this file is scoped to (#147).
/// Raw companion inserts stamp the same id so the direct-insert fixtures
/// stay visible to the repository under test; cross-user scoping has its
/// own suite in `sync_queue_user_scoping_test.dart`.
const _kUserId = 'user-1';

void main() {
  late ServerDatabase db;
  late SyncQueueRepositoryImpl repo;

  setUp(() {
    db = inMemoryServerDatabase();
    // Real wall clock via the pass-through test double: these tests
    // predate #12 and exercise queue semantics, not timestamp origin
    // (the 'clock injection' group below covers that).
    repo = SyncQueueRepositoryImpl(
      db,
      const SystemClockService(),
      userId: _kUserId,
    );
  });

  tearDown(() async => db.close());

  group('SyncQueueRepositoryImpl', () {
    group('enqueue()', () {
      test('creates entry with pending status', () async {
        final entry = await repo.enqueue(_kOperation);

        expect(entry.status, SyncStatus.pending);
        expect(entry.retryCount, 0);
        expect(entry.isPending, isTrue);
      });

      test('deserializes payload back to correct operation type', () async {
        final entry = await repo.enqueue(_kOperation);
        final op = entry.operation;

        expect(op, isA<AddToCollectionOperation>());
        final add = op as AddToCollectionOperation;
        expect(add.platformGameId, 'pg-1');
        expect(add.medium, 'Physical');
      });
    });

    group('getPendingEntries()', () {
      test('returns pending entries in createdAt order', () async {
        final older = DateTime.now().toUtc().subtract(
          const Duration(seconds: 10),
        );
        final newer = DateTime.now().toUtc();

        await db
            .into(db.syncQueueTable)
            .insert(
              SyncQueueTableCompanion.insert(
                id: 'queue-older',
                userId: _kUserId,
                payload: _kOperation.serialized,
                status: const Value('pending'),
                createdAt: older,
              ),
            );
        await db
            .into(db.syncQueueTable)
            .insert(
              SyncQueueTableCompanion.insert(
                id: 'queue-newer',
                userId: _kUserId,
                payload: _kOperation.serialized,
                status: const Value('pending'),
                createdAt: newer,
              ),
            );

        final entries = await repo.getPendingEntries();
        expect(
          entries.map((e) => e.id),
          equals(['queue-older', 'queue-newer']),
        );
      });

      test(
        'tiebreaks deterministically by rowId when createdAt collides',
        () async {
          final t = DateTime.now().toUtc();
          for (final id in const ['op-a', 'op-b', 'op-c']) {
            await db
                .into(db.syncQueueTable)
                .insert(
                  SyncQueueTableCompanion.insert(
                    id: id,
                    userId: _kUserId,
                    payload: _kOperation.serialized,
                    status: const Value('pending'),
                    createdAt: t,
                  ),
                );
          }

          final entries = await repo.getPendingEntries();
          expect(entries.map((e) => e.id), equals(['op-a', 'op-b', 'op-c']));
        },
      );

      test('excludes completed entries', () async {
        final entry = await repo.enqueue(_kOperation);
        await repo.markCompleted(entry.id);

        expect(await repo.getPendingEntries(), isEmpty);
      });

      test(
        'includes failed entries that have not exceeded max retries',
        () async {
          final entry = await repo.enqueue(_kOperation);
          await repo.markFailed(entry.id, error: 'timeout');

          final pending = await repo.getPendingEntries();
          expect(pending, hasLength(1));
          expect(pending.first.status, SyncStatus.failed);
        },
      );

      test('excludes failed entries that exceeded max retries', () async {
        final entry = await repo.enqueue(_kOperation);

        for (var i = 0; i < SyncQueueEntry.maxRetries; i++) {
          await repo.markFailed(entry.id, error: 'error $i');
        }

        expect(await repo.getPendingEntries(), isEmpty);
      });

      test('excludes an entry whose claim is live', () async {
        final entry = await repo.enqueue(_kOperation);
        expect(await repo.claim(entry.id), isTrue);

        expect(await repo.getPendingEntries(), isEmpty);
      });

      test('includes an entry whose claim has expired (#430)', () async {
        // A sender that died mid-send leaves its claim behind. Once the
        // lease runs out the entry is claimable again, so the listing
        // returns it: the drain can't list what it can't claim, or miss
        // what it could.
        final clock = FixedClockService(DateTime.utc(2026, 10, 5, 12));
        final clockRepo = SyncQueueRepositoryImpl(
          db,
          clock,
          userId: _kUserId,
          localNowUtc: clock.nowUtc,
        );
        final live = await clockRepo.enqueue(_kOperation);
        final stale = await clockRepo.enqueue(_kOperation);
        expect(await clockRepo.claim(stale.id), isTrue);

        clock.current = clock.current.add(
          SyncQueueEntry.claimLease + const Duration(seconds: 1),
        );
        expect(await clockRepo.claim(live.id), isTrue);

        final pending = await clockRepo.getPendingEntries();
        expect(pending.map((e) => e.id), equals([stale.id]));
        expect(pending.single.status, SyncStatus.inProgress);
      });
    });

    group('queue order within one millisecond (#441)', () {
      // Stored as ISO-8601 text, the earlier instant is written
      // `…00.345Z` and the later `…00.345001Z`, which sorts first as
      // text. Each listing must still return the earlier op first.
      final earlier = DateTime.utc(2026, 10, 7, 12, 0, 0, 345);
      final later = DateTime.utc(2026, 10, 7, 12, 0, 0, 345, 1);
      late List<String> enqueued;
      late SyncQueueRepositoryImpl clockRepo;

      setUp(() async {
        final clock = FixedClockService(earlier);
        clockRepo = SyncQueueRepositoryImpl(db, clock, userId: _kUserId);
        final add = await clockRepo.enqueue(
          const AddToCollectionOperation(
            localId: 'gc-1',
            platformGameId: 'pg-1',
            medium: 'Physical',
          ),
        );
        clock.current = later;
        final update = await clockRepo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 9),
        );
        enqueued = [add.id, update.id];
      });

      test('getPendingEntries()', () async {
        final entries = await clockRepo.getPendingEntries();
        expect(entries.map((e) => e.id), enqueued);
      });

      test('getAllEntries()', () async {
        final entries = await clockRepo.getAllEntries();
        expect(entries.map((e) => e.id), enqueued);
      });

      test('getOutstandingOpsFor()', () async {
        final entries = await clockRepo.getOutstandingOpsFor('gc-1');
        expect(entries.map((e) => e.id), enqueued);
      });

      test('getOutstandingEntries()', () async {
        final entries = await clockRepo.getOutstandingEntries();
        expect(entries.map((e) => e.id), enqueued);
      });
    });

    group('queue order when enqueued out of time order (#441)', () {
      // Rowid only breaks ties. Here it would list the later op first,
      // enqueued first, so only `createdAt`, one millisecond earlier, can
      // list the other op first.
      final earlier = DateTime.utc(2026, 10, 7, 12, 0, 0, 345);
      final later = DateTime.utc(2026, 10, 7, 12, 0, 0, 346);
      late List<String> byCreatedAt;
      late SyncQueueRepositoryImpl clockRepo;

      setUp(() async {
        final clock = FixedClockService(later);
        clockRepo = SyncQueueRepositoryImpl(db, clock, userId: _kUserId);
        final stampedLater = await clockRepo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 7),
        );
        clock.current = earlier;
        final stampedEarlier = await clockRepo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 9),
        );
        byCreatedAt = [stampedEarlier.id, stampedLater.id];
      });

      test('getPendingEntries()', () async {
        final entries = await clockRepo.getPendingEntries();
        expect(entries.map((e) => e.id), byCreatedAt);
      });

      test('getAllEntries()', () async {
        final entries = await clockRepo.getAllEntries();
        expect(entries.map((e) => e.id), byCreatedAt);
      });

      test('getOutstandingOpsFor()', () async {
        final entries = await clockRepo.getOutstandingOpsFor('gc-1');
        expect(entries.map((e) => e.id), byCreatedAt);
      });

      test('getOutstandingEntries()', () async {
        final entries = await clockRepo.getOutstandingEntries();
        expect(entries.map((e) => e.id), byCreatedAt);
      });
    });

    group('claim() (#430)', () {
      final start = DateTime.utc(2026, 10, 5, 12);
      late FixedClockService clock;
      late SyncQueueRepositoryImpl clockRepo;

      setUp(() {
        clock = FixedClockService(start);
        clockRepo = SyncQueueRepositoryImpl(
          db,
          clock,
          userId: _kUserId,
          localNowUtc: clock.nowUtc,
        );
      });

      Future<SyncQueueEntry> entryFor(String id) async =>
          (await clockRepo.getAllEntries()).singleWhere((e) => e.id == id);

      test(
        'takes a pending entry: inProgress, stamped with the clock',
        () async {
          final entry = await clockRepo.enqueue(_kOperation);

          expect(await clockRepo.claim(entry.id), isTrue);

          final claimed = await entryFor(entry.id);
          expect(claimed.status, SyncStatus.inProgress);
          expect(claimed.lastAttemptAt, start);
          expect(claimed.retryCount, 0);
        },
      );

      test('given the payload it read, takes an entry that still holds '
          'it', () async {
        final entry = await clockRepo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-local', rating: 9),
        );

        expect(await clockRepo.claim(entry.id, payload: entry.payload), isTrue);
        expect((await entryFor(entry.id)).status, SyncStatus.inProgress);
      });

      test('given the payload it read, refuses an entry rewritten since, and '
          'leaves it alone (#121)', () async {
        final entry = await clockRepo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-local', rating: 9),
        );
        await clockRepo.remapCollectionId(
          oldCollectionId: 'gc-local',
          newCollectionId: 'gc-server',
        );

        expect(
          await clockRepo.claim(entry.id, payload: entry.payload),
          isFalse,
        );
        final untouched = await entryFor(entry.id);
        expect(untouched.status, SyncStatus.pending);
        expect(untouched.lastAttemptAt, isNull);
        expect(
          await clockRepo.claim(entry.id, payload: untouched.payload),
          isTrue,
          reason: 'a sender that reads it again can take it',
        );
      });

      test('takes a retryable failed entry without touching its retry '
          'count or error', () async {
        final entry = await clockRepo.enqueue(_kOperation);
        await clockRepo.markFailed(entry.id, error: 'timeout');

        expect(await clockRepo.claim(entry.id), isTrue);

        final claimed = await entryFor(entry.id);
        expect(claimed.status, SyncStatus.inProgress);
        expect(claimed.retryCount, 1);
        expect(claimed.lastError, 'timeout');
      });

      test('refuses an entry whose claim is live, and leaves the claim '
          'alone', () async {
        final entry = await clockRepo.enqueue(_kOperation);
        expect(await clockRepo.claim(entry.id), isTrue);

        // Exactly one lease later is not yet "more than" a lease ago.
        clock.current = start.add(SyncQueueEntry.claimLease);
        expect(await clockRepo.claim(entry.id), isFalse);

        final held = await entryFor(entry.id);
        expect(held.status, SyncStatus.inProgress);
        expect(held.lastAttemptAt, start);
      });

      test('takes an entry back once its lease has expired', () async {
        final entry = await clockRepo.enqueue(_kOperation);
        expect(await clockRepo.claim(entry.id), isTrue);

        final later = start.add(
          SyncQueueEntry.claimLease + const Duration(seconds: 1),
        );
        clock.current = later;
        expect(await clockRepo.claim(entry.id), isTrue);

        expect((await entryFor(entry.id)).lastAttemptAt, later);
      });

      test('judges the lease correctly at microsecond precision', () async {
        // Stored as ISO-8601 text, a stamp with sub-millisecond digits is
        // written with six fractional digits and one without them with
        // three. The comparison must treat both as instants: a parse
        // failure would make every claim look live forever.
        final precise = DateTime.utc(2026, 10, 5, 12, 0, 0, 123, 456);
        clock.current = precise;
        final entry = await clockRepo.enqueue(_kOperation);
        expect(await clockRepo.claim(entry.id), isTrue);

        clock.current = precise.add(SyncQueueEntry.claimLease);
        expect(await clockRepo.claim(entry.id), isFalse);

        clock.current = precise.add(
          SyncQueueEntry.claimLease + const Duration(milliseconds: 1),
        );
        expect(await clockRepo.claim(entry.id), isTrue);
      });

      test('treats an inProgress entry with no attempt stamp as '
          'expired', () async {
        // Not producible through `claim`, which always stamps. A row in
        // this state would otherwise be stuck: counted as outstanding,
        // never listed, never claimable.
        await db
            .into(db.syncQueueTable)
            .insert(
              SyncQueueTableCompanion.insert(
                id: 'unstamped',
                userId: _kUserId,
                payload: _kOperation.serialized,
                status: const Value('inProgress'),
                createdAt: start,
              ),
            );

        expect(await clockRepo.claim('unstamped'), isTrue);
      });

      test('refuses a completed entry', () async {
        final entry = await clockRepo.enqueue(_kOperation);
        await clockRepo.markCompleted(entry.id);

        expect(await clockRepo.claim(entry.id), isFalse);
        expect((await entryFor(entry.id)).status, SyncStatus.completed);
      });

      test('refuses an entry that exhausted its retries', () async {
        final entry = await clockRepo.enqueue(_kOperation);
        for (var i = 0; i < SyncQueueEntry.maxRetries; i++) {
          await clockRepo.markFailed(entry.id, error: 'error $i');
        }

        expect(await clockRepo.claim(entry.id), isFalse);
        expect((await entryFor(entry.id)).status, SyncStatus.failed);
      });

      test('returns false for an unknown id', () async {
        expect(await clockRepo.claim('nonexistent'), isFalse);
      });

      test('exactly one of two concurrent claims wins', () async {
        // Two senders over one database: a drain and the inline household
        // send, or two web tabs. On the VM this pins the predicate. That
        // it holds across tabs rests on drift's durable web storage modes
        // serializing access (#430).
        final other = SyncQueueRepositoryImpl(
          db,
          clock,
          userId: _kUserId,
          localNowUtc: clock.nowUtc,
        );
        final entry = await clockRepo.enqueue(_kOperation);

        final results = await Future.wait([
          clockRepo.claim(entry.id),
          other.claim(entry.id),
        ]);

        expect(results.where((won) => won), hasLength(1));
      });

      test('judges the lease by the device clock, not the server-corrected '
          'one', () async {
        // The corrected clock steps when a skew estimate lands, and each web
        // tab estimates its own. Neither may move a lease between senders on
        // one device, which all read the same device clock.
        final serverClock = FixedClockService(start);
        final skewed = SyncQueueRepositoryImpl(
          db,
          serverClock,
          userId: _kUserId,
          localNowUtc: clock.nowUtc,
        );
        final entry = await skewed.enqueue(_kOperation);
        expect(await skewed.claim(entry.id), isTrue);

        // A slow device's first correction steps the corrected clock ahead.
        serverClock.current = start.add(const Duration(minutes: 5));
        expect(await skewed.claim(entry.id), isFalse, reason: 'still live');

        // A fast device's correction holds it still while time passes.
        serverClock.current = start;
        clock.current = start.add(
          SyncQueueEntry.claimLease + const Duration(seconds: 1),
        );
        expect(await skewed.claim(entry.id), isTrue, reason: 'expired');
      });
    });

    group('claim holds back behind a live claim on the same entry (#677)', () {
      final start = DateTime.utc(2026, 10, 5, 12);
      late FixedClockService clock;
      late SyncQueueRepositoryImpl clockRepo;

      setUp(() {
        clock = FixedClockService(start);
        clockRepo = SyncQueueRepositoryImpl(
          db,
          clock,
          userId: _kUserId,
          localNowUtc: clock.nowUtc,
        );
      });

      Future<SyncQueueEntry> addFor(String localId) => clockRepo.enqueue(
        AddToCollectionOperation(
          localId: localId,
          platformGameId: 'pg-1',
          medium: 'Physical',
        ),
      );

      Future<SyncQueueEntry> updateFor(String collectionId) =>
          clockRepo.enqueue(
            UpdateCollectionOperation(collectionId: collectionId, rating: 8),
          );

      Future<SyncStatus> statusOf(String id) async =>
          (await clockRepo.getAllEntries())
              .singleWhere((e) => e.id == id)
              .status;

      test('an update is refused while a later add for its entry is '
          'claimed', () async {
        // Queue order is by creation, so enqueue the update first and
        // claim the add that was queued after it.
        final update = await updateFor('e1');
        clock.current = start.add(const Duration(seconds: 1));
        final add = await addFor('e1');
        expect(await clockRepo.claim(add.id), isTrue);

        expect(await clockRepo.claim(update.id), isFalse);
        expect(await statusOf(update.id), SyncStatus.pending);
      });

      test('an add is refused while an earlier update for its entry is '
          'claimed', () async {
        final add = await addFor('e1');
        clock.current = start.add(const Duration(seconds: 1));
        final update = await updateFor('e1');
        expect(await clockRepo.claim(update.id), isTrue);

        expect(await clockRepo.claim(add.id), isFalse);
        expect(await statusOf(add.id), SyncStatus.pending);
      });

      test('so are a copy add and a copy removal of it (#1134)', () async {
        final add = await addFor('e1');
        final copyAdd = await clockRepo.enqueue(
          const AddCopyOperation(
            collectionId: 'e1',
            clientRequestId: 'copy-1',
            draft: CopyDraft.empty,
          ),
        );
        final copyRemoval = await clockRepo.enqueue(
          RemoveCopyOperation(
            collectionId: 'e1',
            copyId: 'copy-1',
            removedOn: PartialDate.year(2026),
          ),
        );
        expect(await clockRepo.claim(add.id), isTrue);

        expect(await clockRepo.claim(copyAdd.id), isFalse);
        expect(await clockRepo.claim(copyRemoval.id), isFalse);

        await clockRepo.markCompleted(add.id);

        expect(await clockRepo.claim(copyAdd.id), isTrue);
        expect(await clockRepo.claim(copyRemoval.id), isFalse);
      });

      test('an expired claim holds nothing back', () async {
        final add = await addFor('e1');
        final update = await updateFor('e1');
        expect(await clockRepo.claim(add.id), isTrue);

        clock.current = start.add(
          SyncQueueEntry.claimLease + const Duration(seconds: 1),
        );

        expect(await clockRepo.claim(update.id), isTrue);
      });

      test('a claim at the lease boundary still holds back', () async {
        final add = await addFor('e1');
        final update = await updateFor('e1');
        expect(await clockRepo.claim(add.id), isTrue);

        clock.current = start.add(SyncQueueEntry.claimLease);

        expect(await clockRepo.claim(update.id), isFalse);
      });

      test('ops for another entry are not held', () async {
        final addA = await addFor('a');
        final updateB = await updateFor('b');
        expect(await clockRepo.claim(addA.id), isTrue);

        expect(await clockRepo.claim(updateB.id), isTrue);
      });

      test('so are an exclusion and a restore of its game (#493)', () async {
        final add = await addFor('e1');
        final exclusion = await clockRepo.enqueue(
          const ExcludeGameOperation(
            householdId: 'h-1',
            collectionEntryId: 'e1',
          ),
        );
        final restore = await clockRepo.enqueue(
          const RestoreExcludedGameOperation(
            householdId: 'h-1',
            collectionEntryId: 'e1',
          ),
        );
        expect(await clockRepo.claim(add.id), isTrue);

        expect(await clockRepo.claim(exclusion.id), isFalse);
        expect(await clockRepo.claim(restore.id), isFalse);
      });

      test("a collection sharing change waits on its household's other one, "
          'and on no other (#493)', () async {
        Future<SyncQueueEntry> sharing(
          String householdId, {
          required bool on,
        }) => clockRepo.enqueue(
          SetCollectionSharingOperation(
            householdId: householdId,
            collectionSharing: on,
          ),
        );
        final off = await sharing('h-1', on: false);
        final on = await sharing('h-1', on: true);
        final elsewhere = await sharing('h-2', on: false);
        final add = await addFor('h-1');
        expect(await clockRepo.claim(off.id), isTrue);

        expect(await clockRepo.claim(on.id), isFalse);
        expect(await statusOf(on.id), SyncStatus.pending);
        expect(await clockRepo.claim(elsewhere.id), isTrue);
        // A collection entry whose id is the household's names another lane.
        expect(await clockRepo.claim(add.id), isTrue);

        await clockRepo.markCompleted(off.id);
        expect(await clockRepo.claim(on.id), isTrue);
      });

      test('a household create is never held', () async {
        final add = await addFor('e1');
        final household = await clockRepo.enqueue(
          const CreateHouseholdOperation(localId: 'hh-1', name: 'Smiths'),
        );
        expect(await clockRepo.claim(add.id), isTrue);

        expect(await clockRepo.claim(household.id), isTrue);
      });

      test('a live claim by another user holds nothing back', () async {
        final theirs = SyncQueueRepositoryImpl(
          db,
          clock,
          userId: 'user-2',
          localNowUtc: clock.nowUtc,
        );
        final theirAdd = await theirs.enqueue(
          const AddToCollectionOperation(
            localId: 'e1',
            platformGameId: 'pg-1',
            medium: 'Physical',
          ),
        );
        expect(await theirs.claim(theirAdd.id), isTrue);
        final update = await updateFor('e1');

        expect(await clockRepo.claim(update.id), isTrue);
      });

      test('of two concurrent claims for one entry, one wins', () async {
        final add = await addFor('e1');
        final update = await updateFor('e1');

        final results = await Future.wait([
          clockRepo.claim(add.id),
          clockRepo.claim(update.id),
        ]);

        expect(results.where((won) => won), hasLength(1));
      });
    });

    group('release() (#430)', () {
      test('returns a claimed entry to pending without counting a '
          'retry', () async {
        final entry = await repo.enqueue(_kOperation);
        expect(await repo.claim(entry.id), isTrue);

        await repo.release(entry.id);

        final released = (await repo.getAllEntries()).single;
        expect(released.status, SyncStatus.pending);
        expect(released.retryCount, 0);
        expect(released.lastError, isNull);
        expect((await repo.getPendingEntries()).map((e) => e.id), [entry.id]);
      });

      test('does not reopen a completed entry', () async {
        final entry = await repo.enqueue(_kOperation);
        expect(await repo.claim(entry.id), isTrue);
        await repo.markCompleted(entry.id);

        await repo.release(entry.id);

        expect(
          (await repo.getAllEntries()).single.status,
          SyncStatus.completed,
        );
      });

      test('leaves a failed entry failed', () async {
        final entry = await repo.enqueue(_kOperation);
        await repo.markFailed(entry.id, error: 'timeout');

        await repo.release(entry.id);

        final failed = (await repo.getAllEntries()).single;
        expect(failed.status, SyncStatus.failed);
        expect(failed.retryCount, 1);
      });

      test('is a no-op for an unknown id', () async {
        await repo.release('nonexistent');
        expect(await repo.getAllEntries(), isEmpty);
      });
    });

    group('markCompleted()', () {
      test('sets status to completed', () async {
        final entry = await repo.enqueue(_kOperation);
        await repo.markCompleted(entry.id);

        final updated = (await repo.getAllEntries()).first;
        expect(updated.status, SyncStatus.completed);
      });
    });

    group('markFailed()', () {
      test('increments retry count and stores error', () async {
        final entry = await repo.enqueue(_kOperation);
        await repo.markFailed(entry.id, error: 'network error');

        final updated = (await repo.getAllEntries()).first;
        expect(updated.retryCount, 1);
        expect(updated.lastError, 'network error');
        expect(updated.status, SyncStatus.failed);
      });

      test(
        'atomic increment: concurrent markFailed calls do not lose retries',
        () async {
          final entry = await repo.enqueue(_kOperation);

          const concurrent = 5;
          await Future.wait(
            List.generate(
              concurrent,
              (i) => repo.markFailed(entry.id, error: 'fail $i'),
            ),
          );

          final updated = (await repo.getAllEntries()).first;
          expect(updated.retryCount, equals(concurrent));
          expect(updated.status, SyncStatus.failed);
        },
      );

      test('is a no-op when the id does not exist', () async {
        await repo.markFailed('nonexistent', error: 'oops');
        expect(await repo.getAllEntries(), isEmpty);
      });

      test('does not reopen a completed entry (#430)', () async {
        // A sender whose lease expired can still be waiting on its request
        // after another sender delivered the op and completed it. Its
        // failure must not queue the op again: a re-sent add or update
        // would overwrite whatever the user changed since.
        final entry = await repo.enqueue(_kOperation);
        expect(await repo.claim(entry.id), isTrue);
        await repo.markCompleted(entry.id);

        await repo.markFailed(entry.id, error: 'timeout');

        final completed = (await repo.getAllEntries()).single;
        expect(completed.status, SyncStatus.completed);
        expect(completed.retryCount, 0);
        expect(completed.lastError, isNull);
        expect(await repo.getPendingEntries(), isEmpty);
      });
    });

    // A permanently rejected op is parked rather than cancelled (#121): kept
    // with its error, sent by no pass, and left for someone to retry or
    // discard by hand (#190).
    group('park() (#121)', () {
      test('fails the entry at the retry cap and keeps its error', () async {
        final entry = await repo.enqueue(_kOperation);
        expect(await repo.claim(entry.id), isTrue);

        await repo.park(entry.id, error: 'rejected: 400');

        final parked = (await repo.getAllEntries()).single;
        expect(parked.status, SyncStatus.failed);
        expect(parked.retryCount, SyncQueueEntry.maxRetries);
        expect(parked.lastError, 'rejected: 400');
        expect(parked.isExhausted, isTrue);
      });

      test('takes it out of the listing, and claim refuses it', () async {
        final entry = await repo.enqueue(_kOperation);

        await repo.park(entry.id, error: 'rejected: 400');

        expect(await repo.getPendingEntries(), isEmpty);
        expect(await repo.claim(entry.id), isFalse);
      });

      test('keeps it where an acknowledgement looks for it', () async {
        // Parked, not dropped: a later op for the same collection entry must
        // still see it outstanding (#429), so the entry stays dirty.
        final entry = await repo.enqueue(_kOperation);

        await repo.park(entry.id, error: 'rejected: 400');

        expect((await repo.getOutstandingOpsFor('local-1')).map((e) => e.id), [
          entry.id,
        ]);
      });

      test('does not lower a retry count already past the cap', () async {
        final entry = await repo.enqueue(_kOperation);
        for (var i = 0; i <= SyncQueueEntry.maxRetries; i++) {
          await repo.markFailed(entry.id, error: 'timeout $i');
        }

        await repo.park(entry.id, error: 'rejected: 400');

        expect(
          (await repo.getAllEntries()).single.retryCount,
          SyncQueueEntry.maxRetries + 1,
        );
      });

      test('does not reopen a completed entry', () async {
        final entry = await repo.enqueue(_kOperation);
        expect(await repo.claim(entry.id), isTrue);
        await repo.markCompleted(entry.id);

        await repo.park(entry.id, error: 'rejected: 400');

        final completed = (await repo.getAllEntries()).single;
        expect(completed.status, SyncStatus.completed);
        expect(completed.retryCount, 0);
        expect(completed.lastError, isNull);
      });

      test('re-emits the pending count', () async {
        final entry = await repo.enqueue(_kOperation);
        final emissions = repo.watchPendingCount().take(2).toList();
        await Future<void>.delayed(Duration.zero);

        await repo.park(entry.id, error: 'rejected: 400');

        expect(
          await emissions.timeout(const Duration(seconds: 5)),
          equals([1, 0]),
        );
      });

      test('is a no-op for an unknown id', () async {
        await repo.park('nonexistent', error: 'rejected: 400');
        expect(await repo.getAllEntries(), isEmpty);
      });
    });

    group('purgeCompleted()', () {
      test('removes completed entries and returns count', () async {
        final a = await repo.enqueue(_kOperation);
        await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'col-1'),
        );
        await repo.markCompleted(a.id);

        final purged = await repo.purgeCompleted();
        expect(purged, 1);
        expect(await repo.getAllEntries(), hasLength(1));
      });
    });

    // ── remapCollectionId ────────────────────────────────────────────────────

    group('remapCollectionId()', () {
      test(
        'rewrites a pending UpdateCollectionOperation that targets oldId',
        () async {
          final entry = await repo.enqueue(
            const UpdateCollectionOperation(
              collectionId: 'local-1',
              rating: 9,
              favorite: true,
            ),
          );

          final remapped = await repo.remapCollectionId(
            oldCollectionId: 'local-1',
            newCollectionId: 'server-99',
          );
          expect(remapped, equals(1));

          final updated = (await repo.getAllEntries()).single;
          expect(updated.id, equals(entry.id));
          final op = SyncOperation.deserialize(
            updated.payload,
          ) as UpdateCollectionOperation;
          expect(op.collectionId, equals('server-99'));
          // Other fields preserved.
          expect(op.rating, equals(9));
          expect(op.favorite, isTrue);
        },
      );

      test(
        'rewrites a pending RemoveFromCollectionOperation that targets oldId',
        () async {
          await repo.enqueue(
            const RemoveFromCollectionOperation(collectionId: 'local-1'),
          );

          final remapped = await repo.remapCollectionId(
            oldCollectionId: 'local-1',
            newCollectionId: 'server-99',
          );
          expect(remapped, equals(1));

          final op = SyncOperation.deserialize(
            (await repo.getAllEntries()).single.payload,
          ) as RemoveFromCollectionOperation;
          expect(op.collectionId, equals('server-99'));
        },
      );

      test(
        'rewrites a pending AddToCollectionOperation whose localId == oldId',
        () async {
          // The localId on AddToCollectionOperation is informational
          // (the server uses it for reconciliation echo), but we still
          // keep it consistent with the canonical id so the queue's
          // serialised form doesn't lie about which local row it
          // created.
          await repo.enqueue(
            const AddToCollectionOperation(
              localId: 'local-1',
              platformGameId: 'pg-7',
              medium: 'Digital',
              raised: true,
            ),
          );

          final remapped = await repo.remapCollectionId(
            oldCollectionId: 'local-1',
            newCollectionId: 'server-99',
          );
          expect(remapped, equals(1));

          final op = SyncOperation.deserialize(
            (await repo.getAllEntries()).single.payload,
          ) as AddToCollectionOperation;
          expect(op.localId, equals('server-99'));
          expect(op.platformGameId, equals('pg-7'));
          expect(op.medium, equals('Digital'));
          expect(op.raised, isTrue);
        },
      );

      test(
        'rewrites every retryable entry that targets oldId in a single call',
        () async {
          // End-to-end scenario the production callsite exercises:
          // user added + updated + removed a single local-only row,
          // all three ops are queued, then the server reassigns the
          // id. All three must be rewritten in one go.
          await repo.enqueue(
            const AddToCollectionOperation(
              localId: 'local-X',
              platformGameId: 'pg-1',
              medium: 'Physical',
            ),
          );
          await repo.enqueue(
            const UpdateCollectionOperation(collectionId: 'local-X', rating: 8),
          );
          await repo.enqueue(
            const RemoveFromCollectionOperation(collectionId: 'local-X'),
          );

          final remapped = await repo.remapCollectionId(
            oldCollectionId: 'local-X',
            newCollectionId: 'server-Y',
          );
          expect(remapped, equals(3));

          final entries = await repo.getAllEntries();
          final ids = entries
              .map((e) => SyncOperation.deserialize(e.payload))
              .map(
                (op) => switch (op) {
                  AddToCollectionOperation() => op.localId,
                  UpdateCollectionOperation() => op.collectionId,
                  RemoveFromCollectionOperation() => op.collectionId,
                  AddCopyOperation() => op.collectionId,
                  RemoveCopyOperation() => op.collectionId,
                  SetCollectionSharingOperation() => op.recordId,
                  ExcludeGameOperation() => op.recordId,
                  RestoreExcludedGameOperation() => op.recordId,
                  CreateHouseholdOperation() => op.localId,
                  CreateEventOperation() => op.localId,
                },
              )
              .toList();
          expect(ids, everyElement(equals('server-Y')));
        },
      );

      test('changes the entry an op names and nothing else of it '
          '(#1134)', () async {
        final removedOn = PartialDate.day(2026, 3, 5);
        final draft = CopyDraft(
          condition: GameCondition.good,
          acquiredOn: PartialDate.month(2019, 3),
          acquiredFrom: 'A friend',
          pricePaid: const Money(amount: 4999, currency: 'USD'),
          currentValue: const Money(amount: 12000, currency: 'JPY'),
          note: 'First edition',
        );
        // Every field of every op, so one left out of the rewrite shows.
        List<SyncOperation> opsOn(String id) => [
          AddToCollectionOperation(
            localId: id,
            platformGameId: 'pg-7',
            medium: 'Digital',
            copyId: 'copy-1',
            rating: 8,
            comment: 'Mine',
            raised: true,
          ),
          UpdateCollectionOperation(
            collectionId: id,
            rating: 7,
            playAgain: false,
            favorite: true,
            clear: const {ClearableEntryField.comment},
          ),
          UpdateCollectionOperation(collectionId: id, comment: 'Edited'),
          RemoveFromCollectionOperation(
            collectionId: id,
            reason: GameRemovalReason.gifted,
            removedOn: removedOn,
            removedOnAssumed: true,
          ),
          AddCopyOperation(
            collectionId: id,
            clientRequestId: 'copy-2',
            draft: draft,
          ),
          RemoveCopyOperation(
            collectionId: id,
            copyId: 'copy-2',
            reason: GameRemovalReason.sold,
            removedOn: removedOn,
            removedOnAssumed: true,
          ),
        ];
        for (final op in opsOn('local-1')) {
          await repo.enqueue(op);
        }

        final remapped = await repo.remapCollectionId(
          oldCollectionId: 'local-1',
          newCollectionId: 'server-1',
        );

        expect(remapped, 6);
        expect(
          (await repo.getAllEntries()).map((entry) => entry.payload),
          opsOn('server-1').map((op) => op.serialized),
        );
      });

      test(
        "rewrites the entry's queued exclusions and restores, each exactly "
        'as it was queued, and leaves a sharing change alone (#493)',
        () async {
          // An exclusion waits behind its entry's add, so it must go out under
          // the id the add lands under. Whether it sends a reason, and which,
          // is the user's choice, kept as it was made.
          List<SyncOperation> exclusionsOf(String id) => [
            ExcludeGameOperation(householdId: 'h-1', collectionEntryId: id),
            ExcludeGameOperation(
              householdId: 'h-1',
              collectionEntryId: id,
              sendsReason: true,
              reason: 'Too long for game night',
            ),
            // Clears the reason: sent, as null.
            ExcludeGameOperation(
              householdId: 'h-2',
              collectionEntryId: id,
              sendsReason: true,
            ),
            RestoreExcludedGameOperation(
              householdId: 'h-2',
              collectionEntryId: id,
            ),
          ];
          const sharing = SetCollectionSharingOperation(
            householdId: 'h-1',
            collectionSharing: false,
          );
          const elsewhere = ExcludeGameOperation(
            householdId: 'h-1',
            collectionEntryId: 'other-id',
          );
          final [first, ...rest] = exclusionsOf('local-1');
          await repo.enqueue(first);
          await repo.enqueue(sharing);
          await repo.enqueue(elsewhere);
          for (final op in rest) {
            await repo.enqueue(op);
          }

          final remapped = await repo.remapCollectionId(
            oldCollectionId: 'local-1',
            newCollectionId: 'server-1',
          );

          expect(remapped, 4);
          final [moved, ...movedRest] = exclusionsOf('server-1');
          expect((await repo.getAllEntries()).map((entry) => entry.payload), [
            moved.serialized,
            sharing.serialized,
            elsewhere.serialized,
            for (final op in movedRest) op.serialized,
          ]);
          final payloads = [
            for (final entry in await repo.getOutstandingOpsFor('server-1'))
              entry.operation.toJson(),
          ];
          expect(payloads[0], isNot(contains('reason')));
          expect(payloads[0]['sends_reason'], isFalse);
          expect(payloads[2], containsPair('sends_reason', true));
          expect(payloads[2], isNot(contains('reason')));
          expect(await repo.getOutstandingOpsFor('local-1'), isEmpty);
        },
      );

      test('leaves ops that do not target oldId untouched', () async {
        // Mix of targets — only the local-1 ops should be rewritten.
        await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'local-1', rating: 5),
        );
        await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'other-id', rating: 7),
        );
        await repo.enqueue(
          const RemoveFromCollectionOperation(collectionId: 'unrelated'),
        );

        final remapped = await repo.remapCollectionId(
          oldCollectionId: 'local-1',
          newCollectionId: 'server-99',
        );
        expect(remapped, equals(1));

        final targets = (await repo.getAllEntries())
            .map((e) => SyncOperation.deserialize(e.payload))
            .map(
              (op) => switch (op) {
                AddToCollectionOperation() => op.localId,
                UpdateCollectionOperation() => op.collectionId,
                RemoveFromCollectionOperation() => op.collectionId,
                AddCopyOperation() => op.collectionId,
                RemoveCopyOperation() => op.collectionId,
                SetCollectionSharingOperation() => op.recordId,
                ExcludeGameOperation() => op.recordId,
                RestoreExcludedGameOperation() => op.recordId,
                CreateHouseholdOperation() => op.localId,
                CreateEventOperation() => op.localId,
              },
            )
            .toSet();
        expect(targets, equals({'server-99', 'other-id', 'unrelated'}));
      });

      test('does not touch completed entries', () async {
        // The op already shipped to the server with the old id and
        // got confirmed. Rewriting now would put the queue out of
        // sync with what the server already accepted.
        final entry = await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'local-1', rating: 9),
        );
        await repo.markCompleted(entry.id);

        final remapped = await repo.remapCollectionId(
          oldCollectionId: 'local-1',
          newCollectionId: 'server-99',
        );
        expect(remapped, equals(0));

        final op = SyncOperation.deserialize(
          (await repo.getAllEntries()).single.payload,
        ) as UpdateCollectionOperation;
        expect(op.collectionId, equals('local-1'));
      });

      test('rewrites an entry whose claim is live (#429)', () async {
        // The request already on the wire keeps the old id; rewriting
        // can't change that. But if that send fails, the retry must carry
        // the id the server knows, and the entry's later acknowledgements
        // must find the op under it. Left on the old id, the op would
        // drop out of both.
        final entry = await repo.enqueue(
          const RemoveFromCollectionOperation(collectionId: 'local-1'),
        );
        expect(await repo.claim(entry.id), isTrue);

        final remapped = await repo.remapCollectionId(
          oldCollectionId: 'local-1',
          newCollectionId: 'server-99',
        );
        expect(remapped, equals(1));

        final held = (await repo.getAllEntries()).single;
        expect(held.status, SyncStatus.inProgress, reason: 'claim untouched');
        final op = SyncOperation.deserialize(
          held.payload,
        ) as RemoveFromCollectionOperation;
        expect(op.collectionId, equals('server-99'));
      });

      test('rewrites an entry whose claim has expired (#430)', () async {
        // An expired claim is claimable again, so its next send must
        // carry the new id.
        final clock = FixedClockService(DateTime.utc(2026, 10, 5, 12));
        final clockRepo = SyncQueueRepositoryImpl(
          db,
          clock,
          userId: _kUserId,
          localNowUtc: clock.nowUtc,
        );
        final entry = await clockRepo.enqueue(
          const RemoveFromCollectionOperation(collectionId: 'local-1'),
        );
        expect(await clockRepo.claim(entry.id), isTrue);
        clock.current = clock.current.add(
          SyncQueueEntry.claimLease + const Duration(seconds: 1),
        );

        final remapped = await clockRepo.remapCollectionId(
          oldCollectionId: 'local-1',
          newCollectionId: 'server-99',
        );
        expect(remapped, equals(1));

        final op = SyncOperation.deserialize(
          (await clockRepo.getAllEntries()).single.payload,
        ) as RemoveFromCollectionOperation;
        expect(op.collectionId, equals('server-99'));
      });

      test('rewrites an entry that exhausted maxRetries (#429)', () async {
        // The worker won't send it again, but it is still the entry's
        // change that never landed: an acknowledgement keeps the entry
        // dirty while it remains, and finds it by the entry's current id.
        // A hand retry (#190) would need that id too.
        final entry = await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'local-1', rating: 1),
        );
        for (var i = 0; i < SyncQueueEntry.maxRetries; i++) {
          await repo.markFailed(entry.id, error: 'fail $i');
        }

        final remapped = await repo.remapCollectionId(
          oldCollectionId: 'local-1',
          newCollectionId: 'server-99',
        );
        expect(remapped, equals(1));

        final op = SyncOperation.deserialize(
          (await repo.getAllEntries()).single.payload,
        ) as UpdateCollectionOperation;
        expect(op.collectionId, equals('server-99'));
      });

      test(
        'rewrites retryable failed entries (still outstanding work)',
        () async {
          // The retryable-failed case: the worker hit a transient
          // error, the entry is still in the pickup set, and the
          // server may now respond with a different canonical id
          // on the next attempt. The op must be rewritten so the
          // retry uses the new id.
          final entry = await repo.enqueue(
            const UpdateCollectionOperation(collectionId: 'local-1', rating: 6),
          );
          await repo.markFailed(entry.id, error: 'transient timeout');

          final remapped = await repo.remapCollectionId(
            oldCollectionId: 'local-1',
            newCollectionId: 'server-99',
          );
          expect(remapped, equals(1));

          final op = SyncOperation.deserialize(
            (await repo.getAllEntries()).single.payload,
          ) as UpdateCollectionOperation;
          expect(op.collectionId, equals('server-99'));
        },
      );

      test('is a no-op when oldId == newId', () async {
        // Defensive short-circuit. The production callsite already
        // guards against this (reconcileFromServer only calls remap
        // when local.id != serverEntry.id), but the contract should
        // also be safe in isolation: a redundant remap shouldn't
        // re-serialise the payload and re-bump updatedAt-like state.
        await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'local-1', rating: 5),
        );

        final remapped = await repo.remapCollectionId(
          oldCollectionId: 'local-1',
          newCollectionId: 'local-1',
        );
        expect(remapped, equals(0));
      });

      test('returns 0 when no entries reference oldId', () async {
        await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'other-id'),
        );
        await repo.enqueue(
          const RemoveFromCollectionOperation(collectionId: 'unrelated'),
        );

        final remapped = await repo.remapCollectionId(
          oldCollectionId: 'local-1',
          newCollectionId: 'server-99',
        );
        expect(remapped, equals(0));
      });

      test('returns 0 when the queue is empty', () async {
        final remapped = await repo.remapCollectionId(
          oldCollectionId: 'local-1',
          newCollectionId: 'server-99',
        );
        expect(remapped, equals(0));
      });
    });

    // ── getOutstandingOpsFor ─────────────────────────────────────────────────

    group('copy removals of a copy added here (#1134)', () {
      final removedOn = PartialDate.month(2026, 11);

      RemoveCopyOperation removalOf(
        String copyId, {
        String entry = 'gc-1',
        GameRemovalReason reason = GameRemovalReason.sold,
      }) => RemoveCopyOperation(
        collectionId: entry,
        copyId: copyId,
        reason: reason,
        removedOn: removedOn,
      );

      Future<SyncQueueEntry> read(String id) async =>
          (await repo.getAllEntries()).singleWhere((e) => e.id == id);

      test('remapCopyId() names the server copy in every removal of the '
          'local one, and keeps the rest of each field for field', () async {
        final first = await repo.enqueue(removalOf('copy-local'));
        final second = await repo.enqueue(
          removalOf('copy-local', reason: GameRemovalReason.gifted),
        );

        final remapped = await repo.remapCopyId(
          collectionId: 'gc-1',
          localId: 'copy-local',
          serverId: 'copy-server',
        );

        expect(remapped, 2);
        expect(
          (await read(first.id)).payload,
          removalOf('copy-server').serialized,
        );
        expect(
          (await read(second.id)).payload,
          removalOf(
            'copy-server',
            reason: GameRemovalReason.gifted,
          ).serialized,
        );
      });

      test("remapCopyId() leaves another copy's removal, another entry's, "
          'and every other op as they were', () async {
        final ops = <SyncOperation>[
          removalOf('copy-other'),
          removalOf('copy-local', entry: 'gc-2'),
          const AddCopyOperation(
            collectionId: 'gc-1',
            clientRequestId: 'copy-local',
            draft: CopyDraft.empty,
          ),
          const AddToCollectionOperation(
            localId: 'gc-1',
            platformGameId: 'pg-1',
            medium: 'Physical',
            copyId: 'copy-local',
          ),
        ];
        for (final op in ops) {
          await repo.enqueue(op);
        }

        final remapped = await repo.remapCopyId(
          collectionId: 'gc-1',
          localId: 'copy-local',
          serverId: 'copy-server',
        );

        expect(remapped, 0);
        expect(
          (await repo.getAllEntries()).map((entry) => entry.payload),
          ops.map((op) => op.serialized),
        );
      });

      test('remapCopyId() rewrites a removal that is claimed or exhausted, '
          'and leaves a completed one', () async {
        final claimed = await repo.enqueue(removalOf('copy-local'));
        final exhausted = await repo.enqueue(removalOf('copy-local'));
        final completed = await repo.enqueue(removalOf('copy-local'));
        expect(await repo.claim(claimed.id), isTrue);
        await repo.park(exhausted.id, error: 'rejected: 400');
        await repo.markCompleted(completed.id);

        final remapped = await repo.remapCopyId(
          collectionId: 'gc-1',
          localId: 'copy-local',
          serverId: 'copy-server',
        );

        expect(remapped, 2);
        expect((await read(claimed.id)).status, SyncStatus.inProgress);
        expect(
          ((await read(claimed.id)).operation as RemoveCopyOperation).copyId,
          'copy-server',
        );
        expect(
          ((await read(exhausted.id)).operation as RemoveCopyOperation).copyId,
          'copy-server',
        );
        expect(
          ((await read(completed.id)).operation as RemoveCopyOperation).copyId,
          'copy-local',
        );
      });

      test("remapCopyId() leaves another user's removal alone", () async {
        final other = SyncQueueRepositoryImpl(
          db,
          const SystemClockService(),
          userId: 'user-2',
        );
        final theirs = await other.enqueue(removalOf('copy-local'));

        final remapped = await repo.remapCopyId(
          collectionId: 'gc-1',
          localId: 'copy-local',
          serverId: 'copy-server',
        );

        expect(remapped, 0);
        expect(
          ((await other.getEntry(theirs.id))!.operation as RemoveCopyOperation)
              .copyId,
          'copy-local',
        );
      });

      test('completeCopyRemovals() completes every removal of the copy '
          'unsent, and nothing else', () async {
        final removal = await repo.enqueue(removalOf('copy-local'));
        final parked = await repo.enqueue(removalOf('copy-local'));
        await repo.park(parked.id, error: 'rejected: 400');
        final otherCopy = await repo.enqueue(removalOf('copy-other'));
        final otherEntry = await repo.enqueue(
          removalOf('copy-local', entry: 'gc-2'),
        );
        final add = await repo.enqueue(
          const AddCopyOperation(
            collectionId: 'gc-1',
            clientRequestId: 'copy-local',
            draft: CopyDraft.empty,
          ),
        );

        final completed = await repo.completeCopyRemovals(
          collectionId: 'gc-1',
          copyId: 'copy-local',
        );

        expect(completed, 2);
        expect((await read(removal.id)).status, SyncStatus.completed);
        expect((await read(parked.id)).status, SyncStatus.completed);
        expect((await read(parked.id)).lastAttemptAt, isNull);
        expect((await read(otherCopy.id)).status, SyncStatus.pending);
        expect((await read(otherEntry.id)).status, SyncStatus.pending);
        expect((await read(add.id)).status, SyncStatus.pending);
        expect(
          (await repo.getOutstandingOpsFor('gc-1')).map((e) => e.id),
          [otherCopy.id, add.id],
        );
        expect(await repo.watchStuckEntries().first, isEmpty);
      });

      test('a removal completed unsent is never the op delivered last while '
          'one that was sent is kept', () async {
        final sent = await repo.enqueue(
          const AddCopyOperation(
            collectionId: 'gc-1',
            clientRequestId: 'copy-local',
            draft: CopyDraft.empty,
          ),
        );
        await repo.enqueue(removalOf('copy-local'));
        expect(await repo.claim(sent.id), isTrue);
        await repo.markCompleted(sent.id);

        await repo.completeCopyRemovals(
          collectionId: 'gc-1',
          copyId: 'copy-local',
        );

        expect((await repo.lastDeliveredOpFor('gc-1'))?.id, sent.id);
      });

      test('a copy op that is stuck is listed, retried and discarded as any '
          'other, and names its entry', () async {
        final add = await repo.enqueue(
          const AddCopyOperation(
            collectionId: 'gc-1',
            clientRequestId: 'copy-local',
            draft: CopyDraft.empty,
          ),
        );
        final removal = await repo.enqueue(removalOf('copy-1'));
        await repo.park(add.id, error: 'rejected: 409');
        await repo.park(removal.id, error: 'rejected: 400');

        final stuck = await repo.watchStuckEntries().first;

        expect(stuck.map((e) => e.id), [add.id, removal.id]);
        expect(stuck.map((e) => e.operation.recordId), ['gc-1', 'gc-1']);
        expect(stuck.map((e) => SyncOperation.recordIdOf(e.payload)), [
          'gc-1',
          'gc-1',
        ]);
        expect(await repo.retry(add.id), isTrue);
        expect(await repo.discardStuck(removal.id), isTrue);
        expect((await repo.getPendingEntries()).map((e) => e.id), [add.id]);
      });
    });

    group('getOutstandingEntries() (#121)', () {
      test('returns every entry not completed, in queue order, whatever its '
          'status or retry count', () async {
        final pending = await repo.enqueue(_kOperation);
        final claimed = await repo.enqueue(_kOperation);
        final failed = await repo.enqueue(_kOperation);
        final parked = await repo.enqueue(_kOperation);
        final completed = await repo.enqueue(_kOperation);
        await repo.claim(claimed.id);
        await repo.markFailed(failed.id, error: 'timeout');
        await repo.park(parked.id, error: 'refused');
        await repo.markCompleted(completed.id);

        final outstanding = await repo.getOutstandingEntries();

        expect(outstanding.map((e) => e.id), [
          pending.id,
          claimed.id,
          failed.id,
          parked.id,
        ]);
        expect(outstanding[3].isExhausted, isTrue);
      });

      test('passes over a status it does not know rather than failing the '
          'read', () async {
        final known = await repo.enqueue(_kOperation);
        await db
            .into(db.syncQueueTable)
            .insert(
              SyncQueueTableCompanion.insert(
                id: 'corrupt-1',
                userId: _kUserId,
                payload: '{}',
                status: const Value('mystery-state'),
                createdAt: DateTime.now().toUtc(),
              ),
            );

        final outstanding = await repo.getOutstandingEntries();

        expect(outstanding.map((e) => e.id), [known.id]);
      });
    });

    group('getOutstandingOpsFor() (#429)', () {
      List<String> idsOf(List<SyncQueueEntry> entries) =>
          entries.map((e) => e.id).toList();

      test('returns every op targeting the id, in queue order, across all '
          'op types of an entry', () async {
        final add = await repo.enqueue(
          const AddToCollectionOperation(
            localId: 'gc-1',
            platformGameId: 'pg-1',
            medium: 'Physical',
          ),
        );
        final update = await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 9),
        );
        final copyAdd = await repo.enqueue(
          const AddCopyOperation(
            collectionId: 'gc-1',
            clientRequestId: 'copy-1',
            draft: CopyDraft.empty,
          ),
        );
        // Names the copy of one entry and the id of another.
        await repo.enqueue(
          const AddCopyOperation(
            collectionId: 'gc-2',
            clientRequestId: 'gc-1',
            draft: CopyDraft.empty,
          ),
        );
        final copyRemoval = await repo.enqueue(
          RemoveCopyOperation(
            collectionId: 'gc-1',
            copyId: 'copy-1',
            removedOn: PartialDate.year(2026),
          ),
        );
        final remove = await repo.enqueue(
          const RemoveFromCollectionOperation(collectionId: 'gc-1'),
        );

        final entries = await repo.getOutstandingOpsFor('gc-1');

        expect(idsOf(entries), [
          add.id,
          update.id,
          copyAdd.id,
          copyRemoval.id,
          remove.id,
        ]);
      });

      test("returns the entry's exclusions and restores in its queue order, "
          'and no sharing change (#493)', () async {
        final add = await repo.enqueue(
          const AddToCollectionOperation(
            localId: 'gc-1',
            platformGameId: 'pg-1',
            medium: 'Physical',
          ),
        );
        final exclusion = await repo.enqueue(
          const ExcludeGameOperation(
            householdId: 'h-1',
            collectionEntryId: 'gc-1',
          ),
        );
        // Of a household with the entry's id, so a lookup that matched an
        // op's lane rather than its entry would return it.
        await repo.enqueue(
          const SetCollectionSharingOperation(
            householdId: 'gc-1',
            collectionSharing: false,
          ),
        );
        final remove = await repo.enqueue(
          const RemoveFromCollectionOperation(collectionId: 'gc-1'),
        );
        final restore = await repo.enqueue(
          const RestoreExcludedGameOperation(
            householdId: 'h-1',
            collectionEntryId: 'gc-1',
          ),
        );

        expect(idsOf(await repo.getOutstandingOpsFor('gc-1')), [
          add.id,
          exclusion.id,
          remove.id,
          restore.id,
        ]);
      });

      test('finds every op the remap moved, under the new id', () async {
        // The remap and the lookup cover the same set, so an
        // acknowledgement after a reassignment sees claimed and exhausted
        // ops as well as pending ones.
        final claimed = await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'local-1', rating: 1),
        );
        final exhausted = await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'local-1', rating: 2),
        );
        expect(await repo.claim(claimed.id), isTrue);
        for (var i = 0; i < SyncQueueEntry.maxRetries; i++) {
          await repo.markFailed(exhausted.id, error: 'error $i');
        }

        await repo.remapCollectionId(
          oldCollectionId: 'local-1',
          newCollectionId: 'server-1',
        );

        expect(idsOf(await repo.getOutstandingOpsFor('server-1')), [
          claimed.id,
          exhausted.id,
        ]);
        expect(await repo.getOutstandingOpsFor('local-1'), isEmpty);
      });

      test('includes claimed, failed and exhausted ops — everything not '
          'completed', () async {
        // An exhausted op still says the user's change didn't land, and a
        // claimed one may not land either: an acknowledgement must not
        // report the entry as synced while either remains (#429).
        final claimed = await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 1),
        );
        final failed = await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 2),
        );
        final exhausted = await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 3),
        );
        final completed = await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 4),
        );
        expect(await repo.claim(claimed.id), isTrue);
        await repo.markFailed(failed.id, error: 'timeout');
        for (var i = 0; i < SyncQueueEntry.maxRetries; i++) {
          await repo.markFailed(exhausted.id, error: 'error $i');
        }
        await repo.markCompleted(completed.id);

        final entries = await repo.getOutstandingOpsFor('gc-1');

        expect(idsOf(entries), [claimed.id, failed.id, exhausted.id]);
      });

      test('leaves out ops for other entries and household ops', () async {
        await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'other', rating: 1),
        );
        await repo.enqueue(
          const CreateHouseholdOperation(localId: 'gc-1', name: 'HQ'),
        );
        final mine = await repo.enqueue(
          const RemoveFromCollectionOperation(collectionId: 'gc-1'),
        );

        final entries = await repo.getOutstandingOpsFor('gc-1');

        expect(idsOf(entries), [mine.id]);
      });

      test('returns the entry named by `including` in its place, even once '
          'completed', () async {
        // An acknowledgement places the op it acknowledges among the others.
        // A second delivery's acknowledgement finds that op completed by the
        // first, and must still be able to place it.
        final before = await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 1),
        );
        final acknowledged = await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 2),
        );
        final after = await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 3),
        );
        final otherCompleted = await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 4),
        );
        await repo.markCompleted(acknowledged.id);
        await repo.markCompleted(otherCompleted.id);

        final entries = await repo.getOutstandingOpsFor(
          'gc-1',
          including: acknowledged.id,
        );

        expect(idsOf(entries), [before.id, acknowledged.id, after.id]);
      });

      test('`including` adds nothing for an entry that targets another '
          'collection entry', () async {
        final elsewhere = await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'other', rating: 1),
        );
        final mine = await repo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 2),
        );

        final entries = await repo.getOutstandingOpsFor(
          'gc-1',
          including: elsewhere.id,
        );

        expect(idsOf(entries), [mine.id]);
      });

      test('skips a payload it cannot parse', () async {
        await db
            .into(db.syncQueueTable)
            .insert(
              SyncQueueTableCompanion.insert(
                id: 'corrupt',
                userId: _kUserId,
                payload: '{"type":"unknown_op"}',
                createdAt: DateTime.now().toUtc(),
              ),
            );
        final mine = await repo.enqueue(
          const RemoveFromCollectionOperation(collectionId: 'gc-1'),
        );

        final entries = await repo.getOutstandingOpsFor('gc-1');

        expect(idsOf(entries), [mine.id]);
      });
    });

    group('lastDeliveredOpFor() (#190)', () {
      late FixedClockService clock;
      late SyncQueueRepositoryImpl clockRepo;

      setUp(() {
        clock = FixedClockService(DateTime.utc(2026, 10, 18, 12));
        clockRepo = SyncQueueRepositoryImpl(
          db,
          clock,
          userId: _kUserId,
          localNowUtc: clock.nowUtc,
        );
      });

      Future<SyncQueueEntry> deliverAt(
        SyncQueueEntry entry,
        DateTime at,
      ) async {
        clock.current = at;
        expect(await clockRepo.claim(entry.id), isTrue);
        await clockRepo.markCompleted(entry.id);
        return entry;
      }

      test("returns the entry's op delivered last, ahead of one queued "
          'after it but delivered first', () async {
        final first = await clockRepo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 9),
        );
        final second = await clockRepo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 7),
        );
        await deliverAt(second, DateTime.utc(2026, 10, 18, 13));
        // Retried by hand, and delivered after it.
        await deliverAt(first, DateTime.utc(2026, 10, 18, 14));

        expect((await clockRepo.lastDeliveredOpFor('gc-1'))?.id, first.id);
      });

      test('breaks a tie by queue order', () async {
        final first = await clockRepo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 9),
        );
        final second = await clockRepo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 7),
        );
        final at = DateTime.utc(2026, 10, 18, 13);
        await deliverAt(second, at);
        await deliverAt(first, at);

        expect((await clockRepo.lastDeliveredOpFor('gc-1'))?.id, second.id);
      });

      test("passes over ops still outstanding and other entries' ops, and is "
          'null with none delivered', () async {
        final delivered = await clockRepo.enqueue(
          const RemoveFromCollectionOperation(collectionId: 'gc-1'),
        );
        await deliverAt(delivered, DateTime.utc(2026, 10, 18, 13));
        final elsewhere = await clockRepo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-2', rating: 1),
        );
        await deliverAt(elsewhere, DateTime.utc(2026, 10, 18, 14));
        await clockRepo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 2),
        );

        expect((await clockRepo.lastDeliveredOpFor('gc-1'))?.id, delivered.id);
        expect(await clockRepo.lastDeliveredOpFor('gc-3'), isNull);
      });

      test(
        'passes over an exclusion or a restore of the entry delivered '
        'after its own op: they change nothing its row shows (#493)',
        () async {
          final edit = await clockRepo.enqueue(
            const UpdateCollectionOperation(collectionId: 'gc-1', rating: 9),
          );
          final exclusion = await clockRepo.enqueue(
            const ExcludeGameOperation(
              householdId: 'h-1',
              collectionEntryId: 'gc-1',
            ),
          );
          final restore = await clockRepo.enqueue(
            const RestoreExcludedGameOperation(
              householdId: 'h-1',
              collectionEntryId: 'gc-1',
            ),
          );
          await deliverAt(edit, DateTime.utc(2026, 10, 18, 13));
          await deliverAt(exclusion, DateTime.utc(2026, 10, 18, 14));
          await deliverAt(restore, DateTime.utc(2026, 10, 18, 15));

          expect((await clockRepo.lastDeliveredOpFor('gc-1'))?.id, edit.id);
        },
      );

      test('is null with only an exclusion of the entry delivered', () async {
        final exclusion = await clockRepo.enqueue(
          const ExcludeGameOperation(
            householdId: 'h-1',
            collectionEntryId: 'gc-1',
          ),
        );
        await deliverAt(exclusion, DateTime.utc(2026, 10, 18, 13));

        expect(await clockRepo.lastDeliveredOpFor('gc-1'), isNull);
      });

      test('is null once the delivered op is purged', () async {
        final delivered = await clockRepo.enqueue(
          const UpdateCollectionOperation(collectionId: 'gc-1', rating: 9),
        );
        await deliverAt(delivered, DateTime.utc(2026, 10, 18, 13));

        await clockRepo.purgeCompleted();

        expect(await clockRepo.lastDeliveredOpFor('gc-1'), isNull);
      });
    });

    group(
      'getPendingCount() / watchPendingCount() — _pendingPredicate symmetry',
      () {
        test('counts pending entries', () async {
          await repo.enqueue(_kOperation);
          await repo.enqueue(
            const UpdateCollectionOperation(collectionId: 'col-1'),
          );

          expect(await repo.getPendingCount(), 2);
        });

        test('counts inProgress entries (still outstanding work)', () async {
          final a = await repo.enqueue(_kOperation);
          final b = await repo.enqueue(
            const UpdateCollectionOperation(collectionId: 'col-1'),
          );

          expect(await repo.claim(b.id), isTrue);

          expect(await repo.getPendingCount(), 2);
          expect(
            (await repo.getAllEntries()).map((e) => e.id),
            unorderedEquals([a.id, b.id]),
          );
        });

        test(
          'INCLUDES failed entries that have not exceeded maxRetries',
          () async {
            final entry = await repo.enqueue(_kOperation);
            await repo.markFailed(entry.id, error: 'timeout');

            expect(await repo.getPendingCount(), 1);
          },
        );

        test('EXCLUDES failed entries that exhausted maxRetries', () async {
          final entry = await repo.enqueue(_kOperation);
          for (var i = 0; i < SyncQueueEntry.maxRetries; i++) {
            await repo.markFailed(entry.id, error: 'error $i');
          }

          expect(await repo.getPendingCount(), 0);
        });

        test('EXCLUDES a parked entry, as the listing does (#121)', () async {
          final entry = await repo.enqueue(_kOperation);
          await repo.park(entry.id, error: 'rejected: 400');

          expect(await repo.getPendingCount(), 0);
          await expectLater(repo.watchPendingCount().take(1), emits(0));
          expect(await repo.getPendingEntries(), isEmpty);
        });

        test(
          'EXCLUDES pending entries with retryCount >= maxRetries',
          () async {
            // Not reachable through the public API: markFailed sets
            // status='failed' in the same write that bumps the count,
            // and claim and release refuse an exhausted entry. A
            // direct-DB repair or a future code path could still land
            // it, and the predicate must exclude it: the worker won't
            // pick it up, so the badge shouldn't count it.
            await db
                .into(db.syncQueueTable)
                .insert(
                  SyncQueueTableCompanion.insert(
                    id: 'dead-pending',
                    userId: _kUserId,
                    payload: _kOperation.serialized,
                    status: const Value('pending'),
                    retryCount: const Value(SyncQueueEntry.maxRetries),
                    createdAt: DateTime.now().toUtc(),
                  ),
                );

            // Predicate-driven count: row excluded.
            expect(await repo.getPendingCount(), 0);
            // Watch stream agrees: same predicate.
            await expectLater(repo.watchPendingCount().take(1), emits(0));
            // Worker pickup set agrees: same retry cap. Locks in the
            // symmetry between the two predicates.
            expect(await repo.getPendingEntries(), isEmpty);
          },
        );

        test(
          'EXCLUDES inProgress entries with retryCount >= maxRetries',
          () async {
            // Companion to the pending case. Not reachable through the
            // public API in normal flow (claim refuses an exhausted
            // entry; markFailed sets status='failed' at the same time
            // it bumps retry), but a future code path or direct-DB
            // migration during the recovery scripts could land it. The
            // predicate must exclude it for the same reason as the
            // pending case: the worker won't pick it up anyway, so the
            // badge shouldn't pretend it's outstanding.
            await db
                .into(db.syncQueueTable)
                .insert(
                  SyncQueueTableCompanion.insert(
                    id: 'dead-inprogress',
                    userId: _kUserId,
                    payload: _kOperation.serialized,
                    status: const Value('inProgress'),
                    retryCount: const Value(SyncQueueEntry.maxRetries),
                    createdAt: DateTime.now().toUtc(),
                  ),
                );

            expect(await repo.getPendingCount(), 0);
            await expectLater(repo.watchPendingCount().take(1), emits(0));
          },
        );

        test('excludes completed entries', () async {
          final entry = await repo.enqueue(_kOperation);
          await repo.markCompleted(entry.id);

          expect(await repo.getPendingCount(), 0);
        });

        test('returns 0 when empty', () async {
          expect(await repo.getPendingCount(), 0);
        });

        test(
          'watchPendingCount also includes retryable failed entries',
          () async {
            final entry = await repo.enqueue(_kOperation);
            await repo.markFailed(entry.id, error: 'timeout');

            await expectLater(repo.watchPendingCount().take(1), emits(1));
          },
        );
      },
    );

    group('watchPendingCount()', () {
      test('emits the current pending count on subscribe', () async {
        await expectLater(repo.watchPendingCount().take(1), emits(0));
      });

      test(
        'emits the current count when entries exist at subscribe time',
        () async {
          await repo.enqueue(_kOperation);
          await expectLater(repo.watchPendingCount().take(1), emits(1));
        },
      );

      test('re-emits when an entry is enqueued after subscribe', () async {
        final futureEmissions = repo.watchPendingCount().take(2).toList();

        await Future<void>.delayed(Duration.zero);

        await repo.enqueue(_kOperation);

        expect(
          await futureEmissions.timeout(const Duration(seconds: 5)),
          equals([0, 1]),
        );
      });
    });

    group('SyncOperation round-trip', () {
      test('AddToCollectionOperation serializes and deserializes', () {
        const op = AddToCollectionOperation(
          localId: 'l-1',
          platformGameId: 'pg-2',
          medium: 'Digital',
          rating: 8,
        );
        final restored = SyncOperation.deserialize(op.serialized);

        expect(restored, isA<AddToCollectionOperation>());
        final add = restored as AddToCollectionOperation;
        expect(add.rating, 8);
        expect(add.medium, 'Digital');
      });

      test('UpdateCollectionOperation round-trips with nullable fields', () {
        const op = UpdateCollectionOperation(
          collectionId: 'col-1',
          favorite: true,
        );
        final restored = SyncOperation.deserialize(
          op.serialized,
        ) as UpdateCollectionOperation;

        expect(restored.favorite, isTrue);
        expect(restored.rating, isNull);
      });

      test('RemoveFromCollectionOperation round-trips', () {
        const op = RemoveFromCollectionOperation(collectionId: 'col-2');
        final restored = SyncOperation.deserialize(
          op.serialized,
        ) as RemoveFromCollectionOperation;

        expect(restored.collectionId, 'col-2');
      });

      test('throws FormatException for unknown type', () {
        expect(
          () => SyncOperation.deserialize('{"type":"unknown_op"}'),
          throwsA(isA<FormatException>()),
        );
      });
    });

    group('_parseStatus (via row mapping)', () {
      test(
        'throws StateError on a corrupt or unknown status value in the DB',
        () async {
          await db
              .into(db.syncQueueTable)
              .insert(
                SyncQueueTableCompanion.insert(
                  id: 'corrupt-1',
                  userId: _kUserId,
                  payload: '{}',
                  status: const Value('mystery-state'),
                  createdAt: DateTime.now().toUtc(),
                ),
              );

          await expectLater(repo.getAllEntries(), throwsA(isA<StateError>()));
        },
      );

      test(
        'no longer accepts the legacy snake_case "in_progress" form',
        () async {
          await db
              .into(db.syncQueueTable)
              .insert(
                SyncQueueTableCompanion.insert(
                  id: 'legacy-1',
                  userId: _kUserId,
                  payload: '{}',
                  status: const Value('in_progress'),
                  createdAt: DateTime.now().toUtc(),
                ),
              );

          await expectLater(repo.getAllEntries(), throwsA(isA<StateError>()));
        },
      );
    });

    group('clock injection (#12)', () {
      final fixed = DateTime.utc(2026, 7, 21, 12);

      test('enqueue createdAt comes from the injected clock', () async {
        final clockRepo = SyncQueueRepositoryImpl(
          db,
          FixedClockService(fixed),
          userId: _kUserId,
        );

        final entry = await clockRepo.enqueue(_kOperation);

        expect(entry.createdAt, fixed);
      });

      // Attempt stamps are the device's own time, not the server-corrected
      // time: the claim lease is judged by them (#430).
      test('claim stamps lastAttemptAt from the device clock', () async {
        final device = FixedClockService(fixed.add(const Duration(minutes: 1)));
        final clockRepo = SyncQueueRepositoryImpl(
          db,
          FixedClockService(fixed),
          userId: _kUserId,
          localNowUtc: device.nowUtc,
        );
        final entry = await clockRepo.enqueue(_kOperation);

        expect(await clockRepo.claim(entry.id), isTrue);

        final updated = (await clockRepo.getAllEntries()).single;
        expect(updated.lastAttemptAt, fixed.add(const Duration(minutes: 1)));
      });

      test('markFailed stamps lastAttemptAt from the device clock', () async {
        final device = FixedClockService(fixed.add(const Duration(minutes: 2)));
        final clockRepo = SyncQueueRepositoryImpl(
          db,
          FixedClockService(fixed),
          userId: _kUserId,
          localNowUtc: device.nowUtc,
        );
        final entry = await clockRepo.enqueue(_kOperation);

        await clockRepo.markFailed(entry.id, error: 'boom');

        final updated = (await clockRepo.getAllEntries()).single;
        expect(updated.lastAttemptAt, fixed.add(const Duration(minutes: 2)));
      });
    });
  });
}
