import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/queued_discard.dart';
import 'package:drift_storage/src/repositories/sync_queue_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';

import '../support/fixed_clock.dart';

/// The opening every repository's `discardQueuedOp` shares.
void main() {
  late ServerDatabase db;
  late SyncQueueRepositoryImpl queue;

  setUp(() {
    db = inMemoryServerDatabase();
    queue = SyncQueueRepositoryImpl(
      db,
      FixedClockService(DateTime.utc(2026, 12, 5, 12)),
      userId: 'user-abc',
    );
  });

  tearDown(() async => db.close());

  bool ownsHouseholds(SyncOperation op) => op is CreateHouseholdOperation;

  Future<QueuedDiscard?> discardOf(String id) => readQueuedDiscard(
    queue,
    id,
    owns: ownsHouseholds,
    refusal: 'names something else',
  );

  Future<void> overwritePayload(String id, String payload) =>
      db.customStatement('UPDATE sync_queue SET payload = ? WHERE id = ?', [
        payload,
        id,
      ]);

  test('returns the entry and its op', () async {
    const op = CreateHouseholdOperation(localId: 'hh-local', name: 'Smiths');
    final queued = await queue.enqueue(op);

    final found = await discardOf(queued.id);

    expect(found!.entry.id, queued.id);
    expect(found.operation, isA<CreateHouseholdOperation>());
  });

  test('returns null for an entry that is not there', () async {
    expect(await discardOf('nonexistent'), isNull);
  });

  test('returns the entry with no op when it will not decode', () async {
    final queued = await queue.enqueue(
      const CreateHouseholdOperation(localId: 'hh-local', name: 'Smiths'),
    );
    await overwritePayload(queued.id, '{not json');

    final found = await discardOf(queued.id);

    expect(found!.entry.id, queued.id);
    expect(found.operation, isNull);
  });

  test(
    'refuses the op of another repository, with the message given',
    () async {
      final queued = await queue.enqueue(
        const RemoveFromCollectionOperation(collectionId: 'col-1'),
      );

      await expectLater(
        discardOf(queued.id),
        throwsA(
          isA<ArgumentError>()
              .having((e) => e.name, 'name', 'syncQueueId')
              .having((e) => e.invalidValue, 'invalidValue', queued.id)
              .having((e) => e.message, 'message', 'names something else'),
        ),
      );
    },
  );

  test('writes nothing, even for a stuck entry', () async {
    final queued = await queue.enqueue(
      const CreateHouseholdOperation(localId: 'hh-local', name: 'Smiths'),
    );
    await queue.park(queued.id, error: 'rejected: 400');

    await discardOf(queued.id);

    expect(await queue.getAllEntries(), hasLength(1));
  });
}
