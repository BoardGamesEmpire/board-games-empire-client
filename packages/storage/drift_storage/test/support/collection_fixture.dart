import 'package:drift/drift.dart' show OrderingTerm, QueryExecutor;
import 'package:drift/native.dart' show NativeDatabase;
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/game_collection_repository_impl.dart';
import 'package:drift_storage/src/repositories/sync_queue_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';

import 'collection_snapshots.dart';
import 'fixed_clock.dart';
import 'platform_game_fixture.dart';

/// The real collection repository over the real queue on one in-memory
/// database, with the fixture platform game seeded, for the tests of copies
/// (#1134).
///
/// One fixed instant, so queue entries order by insertion, unless it is
/// opened ticking: then the clock moves with every read, as a real one does
/// between any two writes.
class CollectionFixture {
  CollectionFixture._(this.db, this.clock, this.queue, this.repo);

  /// One over [db], which the caller seeded and closes, with a repository and
  /// a queue of its own unless [repo] and [queue] are given.
  factory CollectionFixture.over(
    ServerDatabase db, {
    SyncQueueRepositoryImpl? queue,
    GameCollectionRepositoryImpl? repo,
    bool ticking = false,
  }) {
    final clock = ticking ? _TickingClockService(now) : FixedClockService(now);
    // The device clock a claim is stamped with moves on with each read, so
    // the op delivered last is the one claimed last. Far less than a claim's
    // lease in any test, so no claim expires.
    var claims = 0;
    final ownQueue =
        queue ??
        SyncQueueRepositoryImpl(
          db,
          clock,
          userId: userId,
          localNowUtc: () => now.add(Duration(milliseconds: claims++)),
        );
    return CollectionFixture._(
      db,
      clock,
      ownQueue,
      repo ??
          GameCollectionRepositoryImpl(
            db: db,
            syncQueue: ownQueue,
            currentUserId: userId,
            clock: clock,
          ),
    );
  }

  /// Opens one over [executor], or over a fresh in-memory database, closed on
  /// tear down. With [ticking], its clock moves with every read.
  static Future<CollectionFixture> open({
    QueryExecutor? executor,
    bool ticking = false,
  }) async {
    final db = ServerDatabase(executor ?? NativeDatabase.memory());
    addTearDown(db.close);
    await seedPlatformGame(db, readableBy: userId);
    return CollectionFixture.over(db, ticking: ticking);
  }

  static const userId = 'user-abc';

  /// The id the server gives the fixture entry.
  static const serverId = 'gc-server';
  static final now = DateTime.utc(2026, 11, 28, 12);

  final ServerDatabase db;
  final FixedClockService clock;
  final SyncQueueRepositoryImpl queue;

  /// Replaced with [otherTab]'s to start the app again over the same data.
  GameCollectionRepositoryImpl repo;

  /// Another repository over the same database and queue: another tab, or
  /// the app started again.
  GameCollectionRepositoryImpl otherTab() => GameCollectionRepositoryImpl(
    db: db,
    syncQueue: queue,
    currentUserId: userId,
    clock: clock,
  );

  // ── What the server sends ──────────────────────────────────────────────

  /// The server's entry for the fixture platform game, stamped long before
  /// any local write here.
  GameCollection server({
    String id = serverId,
    int? rating,
    String? comment,
    DateTime? deletedAt,
    DateTime? updatedAt,
  }) => GameCollection(
    id: id,
    userId: userId,
    platformGameId: kFixturePlatformGameId,
    medium: GameMedium.physical,
    rating: rating,
    comment: comment,
    deletedAt: deletedAt,
    createdAt: DateTime.utc(2026),
    updatedAt: updatedAt ?? DateTime.utc(2026, 2),
  );

  /// The server's live entry owning the copies [copyIds] name.
  CollectionEntrySnapshot owning(
    List<String> copyIds, {
    String id = serverId,
    int? rating,
    String? comment,
    DateTime? updatedAt,
  }) => server(
    id: id,
    rating: rating,
    comment: comment,
    updatedAt: updatedAt,
  ).withCopies([for (final copyId in copyIds) serverCopy(copyId)]);

  /// The server's entry once removed: it owns no copy.
  CollectionEntrySnapshot removed({String id = serverId}) =>
      server(id: id, deletedAt: DateTime.utc(2026, 3)).snapshot;

  // ── Local writes ───────────────────────────────────────────────────────

  /// Adds the fixture game with [quantity] copies, and returns the entry.
  Future<GameCollection> add({int quantity = 1, int? rating}) async =>
      (await repo.addToCollection(
        platformGameId: kFixturePlatformGameId,
        medium: GameMedium.physical,
        quantity: quantity,
        rating: rating,
      )).entry;

  /// Adds a copy to the entry [to], and returns its queue entry.
  Future<SyncQueueEntry> addCopy({
    String to = serverId,
    CopyDraft draft = CopyDraft.empty,
  }) async {
    final queued = await repo.addCopy(collectionId: to, draft: draft);
    return (await queue.getEntry(queued.syncQueueId))!;
  }

  /// Removes [copyId] from the entry [from], and returns its queue entry.
  Future<SyncQueueEntry> removeCopy(
    String copyId, {
    String from = serverId,
    PartialDate? removedOn,
    GameRemovalReason? reason,
  }) async {
    final queued = await repo.removeCopy(
      collectionId: from,
      copyId: copyId,
      removedOn: removedOn ?? repo.today(),
      reason: reason,
    );
    return (await queue.getEntry(queued!.syncQueueId))!;
  }

  /// Removes the entry [id], and returns its queue entry.
  Future<SyncQueueEntry> removeEntry([String id = serverId]) async {
    final queued = await repo.removeFromCollection(id);
    return (await queue.getEntry(queued!.syncQueueId))!;
  }

  /// Edits the entry [id], and returns its queue entry.
  Future<SyncQueueEntry> update({
    String id = serverId,
    int? rating,
    String? comment,
    bool? favorite,
    Set<ClearableEntryField> clear = const {},
  }) async {
    final queued = await repo.updateCollectionEntry(
      id: id,
      rating: rating,
      comment: comment,
      favorite: favorite,
      clear: clear,
    );
    return (await queue.getEntry(queued.syncQueueId))!;
  }

  /// A clean entry the server has confirmed, owning [copyIds], with nothing
  /// queued for it: what a hydrate leaves.
  Future<void> seedConfirmed(
    List<String> copyIds, {
    int? rating,
    String? comment,
  }) => hydrate(owning(copyIds, rating: rating, comment: comment));

  /// Merges [snapshot] as a hydrate that asked for it just now does.
  Future<void> hydrate(CollectionEntrySnapshot snapshot) async =>
      repo.mergeFromServer([snapshot], removalsSince: await repo.removalMark());

  // ── Acknowledgements ───────────────────────────────────────────────────

  /// Acknowledges [op] with the server's [answer], as the sender does for an
  /// op that made no copy here.
  Future<void> ack(SyncQueueEntry op, CollectionEntrySnapshot answer) =>
      repo.reconcileFromServer(answer, completedSyncQueueId: op.id);

  /// Acknowledges the add [add] with the server's [answer], in which the copy
  /// it made here is [made], or is none when the server made no copy for it.
  Future<void> ackAdd(
    SyncQueueEntry add,
    CollectionEntrySnapshot answer, {
    required String? made,
  }) => repo.reconcileFromServer(
    answer,
    completedSyncQueueId: add.id,
    copyMove: (localId: copyIdOf(add), serverId: made),
  );

  // ── The queue ──────────────────────────────────────────────────────────

  /// The id of the copy the queued add [entry] makes here.
  String copyIdOf(SyncQueueEntry entry) => switch (entry.operation) {
    AddCopyOperation(:final clientRequestId) => clientRequestId,
    AddToCollectionOperation(:final copyId?) => copyId,
    _ => throw StateError('${entry.operation} makes no copy'),
  };

  /// Parks [entry], as the server refusing it does.
  Future<SyncQueueEntry> park(SyncQueueEntry entry) async {
    await queue.park(entry.id, error: 'rejected: 400');
    return entry;
  }

  /// Uses up the retries of [entry], as failed attempts do.
  Future<SyncQueueEntry> exhaust(SyncQueueEntry entry) async {
    for (var i = 0; i < SyncQueueEntry.maxRetries; i++) {
      await queue.markFailed(entry.id, error: 'timeout $i');
    }
    return entry;
  }

  /// The entry [id] names as the queue holds it now.
  Future<SyncQueueEntry> queued(String id) async => (await queue.getEntry(id))!;

  /// Every op not yet completed, in queue order.
  Future<List<SyncOperation>> ops() async => [
    for (final entry in await queue.getOutstandingEntries()) entry.operation,
  ];

  /// The ids of the queue entries not yet completed, in queue order.
  Future<List<String>> outstandingIds() async => [
    for (final entry in await queue.getOutstandingEntries()) entry.id,
  ];

  // ── What is stored ─────────────────────────────────────────────────────

  Future<List<GameCollectionsTableData>> rows() =>
      db.select(db.gameCollectionsTable).get();

  /// The only stored entry.
  Future<GameCollectionsTableData> row() async => (await rows()).single;

  /// Every copy stored for [entryId], one being removed included.
  Future<List<CollectionCopiesTableData>> copyRows([
    String entryId = serverId,
  ]) =>
      (db.select(db.collectionCopiesTable)
            ..where((t) => t.entryId.equals(entryId))
            ..orderBy([(t) => OrderingTerm.asc(t.id)]))
          .get();

  /// Every stored copy, whatever its entry.
  Future<List<CollectionCopiesTableData>> allCopyRows() =>
      db.select(db.collectionCopiesTable).get();

  /// The ids of the copies stored for [entryId] with no mark: the ones it
  /// owns here, or would if the entry is removed, which hides them.
  Future<Set<String>> owned([String entryId = serverId]) async => {
    for (final copy in await copyRows(entryId))
      if (copy.removedAt == null) copy.id,
  };

  /// The ids of the copies of [entryId] marked as being removed, each by a
  /// removal of its own. An entry removal marks none.
  Future<Set<String>> beingRemoved([String entryId = serverId]) async => {
    for (final copy in await copyRows(entryId))
      if (copy.removedAt != null) copy.id,
  };
}

/// A clock a millisecond later at every read, so no two writes made through
/// it share an instant.
class _TickingClockService extends FixedClockService {
  _TickingClockService(super.current);

  @override
  DateTime nowUtc() {
    final at = current;
    current = at.add(const Duration(milliseconds: 1));
    return at;
  }
}
