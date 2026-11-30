import 'package:di/di.dart' show LocalClockService;
import 'package:drift_storage/drift_storage.dart';
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:interfaces/repositories.dart' show QueuedCollectionOp;
import 'package:models/domain.dart';
import 'package:sync_queue/sync_queue.dart';

import 'fake_remotes.dart';

const kUserId = 'user-abc';

/// The platform game every collection fixture names. Seeded by [Harness.open],
/// because a collection row has an enforced foreign key onto it.
const kPlatformGameId = 'pg-1';

/// The day every copy removal of the harness is dated.
final PartialDate kRemovedOn = PartialDate.tryParse('2026-10-11')!;

/// When the server took the request it answers with [serverSnapshot], unless a
/// test says otherwise.
final DateTime kWrittenAt = DateTime.utc(2026, 10, 2);

/// What a server answers for a household create.
Household serverHousehold({
  String id = 'hh-server',
  String name = 'HQ',
  DateTime? deletedAt,
}) => Household(
  id: id,
  name: name,
  deletedAt: deletedAt,
  createdAt: DateTime.utc(2026, 10),
  updatedAt: DateTime.utc(2026, 10),
);

/// The fixture platform game's entry as a server has it.
GameCollection serverEntry({
  String id = 'gc-server',
  int quantity = 1,
  int? rating,
  DateTime? deletedAt,
  DateTime? updatedAt,
  DateTime? lastUpdated,
}) => GameCollection(
  id: id,
  userId: kUserId,
  platformGameId: kPlatformGameId,
  medium: GameMedium.physical,
  quantity: quantity,
  rating: rating,
  deletedAt: deletedAt,
  lastUpdated: lastUpdated ?? kWrittenAt,
  createdAt: DateTime.utc(2026, 10),
  updatedAt: updatedAt ?? DateTime.utc(2026, 10, 2),
);

/// What a server answers for a collection write on the fixture platform game:
/// [serverEntry] with the copies its owner has (#1134).
///
/// The entry's quantity is their count. [copies] names them by id, oldest
/// first, and is one by default. An entry removed on the server owns none.
///
/// The server took the request at [lastUpdated], and made the copies at
/// [copiesMadeAt], which is then too unless given. Copies made before it are
/// ones the entry owned already.
CollectionEntrySnapshot serverSnapshot({
  String id = 'gc-server',
  List<String> copies = const ['copy-first'],
  int? rating,
  DateTime? deletedAt,
  DateTime? updatedAt,
  DateTime? lastUpdated,
  DateTime? copiesMadeAt,
}) {
  final owned = deletedAt == null ? copies : const <String>[];
  return CollectionEntrySnapshot(
    entry: serverEntry(
      id: id,
      quantity: owned.length,
      rating: rating,
      deletedAt: deletedAt,
      updatedAt: updatedAt,
      lastUpdated: lastUpdated,
    ),
    copies: [
      for (final copy in owned)
        CollectionCopy(
          id: copy,
          createdAt: copiesMadeAt ?? lastUpdated ?? kWrittenAt,
        ),
    ],
  );
}

/// What a person asks for when creating an event offline (#499): a Fixed
/// event on one date, in no household.
EventDraft eventDraft({String title = 'Game night'}) => EventDraft(
  title: title,
  occurrences: [EventOccurrenceDraft(startDate: DateTime.utc(2026, 11, 6, 18))],
);

/// What a server answers for an event create (#499): [eventDraft] as the
/// event [id], with the creator on its roster as host. The create's roster
/// embeds each attendee's role and not their user, so it names no one.
EventSnapshot serverEvent({
  String id = 'ev-server',
  String title = 'Game night',
}) {
  final at = DateTime.utc(2026, 10);
  return EventSnapshot(
    event: Event(
      id: id,
      title: title,
      createdById: kUserId,
      type: EventType.casualGathering,
      reach: Reach.friends,
      status: EventStatus.scheduled,
      schedulingMode: EventSchedulingMode.fixed,
      createdAt: at,
      updatedAt: at,
    ),
    occurrences: [
      EventOccurrence(
        id: '$id-o1',
        eventId: id,
        startDate: DateTime.utc(2026, 11, 6, 18),
        status: OccurrenceStatus.confirmed,
        sortOrder: 0,
        createdAt: at,
        updatedAt: at,
      ),
    ],
    attendees: [
      EventAttendee(
        id: '$id-host',
        eventId: id,
        userId: kUserId,
        status: EventParticipationStatus.attending,
        role: EventRole.host,
        createdAt: at,
        updatedAt: at,
      ),
    ],
  );
}

/// The real repositories over one in-memory database, fake remotes, and a
/// sender over all of them: what a user session holds, without a network.
///
/// [deviceNow] is the device clock the queue stamps claims and failures
/// with, and the drain measures cooldowns on. Tests move it with [advance]
/// rather than wait.
class Harness {
  Harness._(this.db, this._clock);

  final ServerDatabase db;
  final _DeviceClock _clock;

  /// Moves the device clock forward by [by].
  void advance(Duration by) => _clock.now = _clock.now.add(by);

  DateTime deviceNow() => _clock.now;

  late SyncQueueRepositoryImpl queue = _openQueue();
  late HouseholdRepositoryImpl households = _openHouseholds();
  late GameCollectionRepositoryImpl collection = _openCollection();
  late EventRepositoryImpl events = _openEvents();

  SyncQueueRepositoryImpl _openQueue() => SyncQueueRepositoryImpl(
    db,
    const LocalClockService(),
    userId: kUserId,
    localNowUtc: deviceNow,
  );

  HouseholdRepositoryImpl _openHouseholds() => HouseholdRepositoryImpl(
    db: db,
    currentUserId: () => kUserId,
    syncQueue: queue,
    clock: const LocalClockService(),
  );

  GameCollectionRepositoryImpl _openCollection() =>
      GameCollectionRepositoryImpl(
        db: db,
        syncQueue: queue,
        currentUserId: kUserId,
        clock: const LocalClockService(),
      );

  EventRepositoryImpl _openEvents() => EventRepositoryImpl(
    db,
    userId: kUserId,
    syncQueue: queue,
    clock: const LocalClockService(),
  );

  /// Ends this session's repositories, as a scope pop does, and opens a new
  /// session's over the same database: a sign-out and back in, or a switch
  /// away and back. The sender is rebuilt over the new ones.
  Future<void> newSession() async {
    await events.onDispose();
    await collection.onDispose();
    await households.onDispose();
    await queue.onDispose();
    queue = _openQueue();
    households = _openHouseholds();
    collection = _openCollection();
    events = _openEvents();
    sender = _openSender();
  }

  final FakeHouseholdRemote householdRemote = FakeHouseholdRemote(
    (_) => serverHousehold(),
  );
  final FakeCollectionRemote collectionRemote = FakeCollectionRemote(
    (_) => serverSnapshot(),
  );
  final FakeEventRemote eventRemote = FakeEventRemote(
    (_) => (snapshot: serverEvent(), deletedAt: null),
  );

  late SyncOperationSenderImpl sender = _openSender();

  SyncOperationSenderImpl _openSender() => SyncOperationSenderImpl(
    queue: queue,
    households: households,
    householdRemote: householdRemote,
    collection: collection,
    collectionRemote: collectionRemote,
    events: events,
    eventRemote: eventRemote,
  );

  static Future<Harness> open() async {
    final db = inMemoryServerDatabase();
    final harness = Harness._(db, _DeviceClock(DateTime.utc(2026, 10, 12, 9)));
    await harness.cacheSummary();
    return harness;
  }

  /// Caches the fixture platform game's summary, which records it as read
  /// by the user's collection, as a hydrate page does before its entries. A
  /// confirmed removal of the last entry may have pruned it (#469).
  Future<void> cacheSummary() =>
      GameRepositoryImpl(db, userId: kUserId).cachePlatformGameSummaries(const [
        PlatformGameSummary(
          id: kPlatformGameId,
          platformId: 'plat-1',
          platformName: 'Tabletop',
          game: GameSummary(id: 'g-1', title: 'Brass'),
        ),
      ]);

  Future<void> close() => db.close();

  /// The queue entry [id], whatever its status.
  Future<SyncQueueEntry> entry(String id) async =>
      (await queue.getAllEntries()).singleWhere((e) => e.id == id);

  /// Creates a household offline: the optimistic row and its queued create.
  Future<({Household household, CreateHouseholdOperation op, String id})>
  queuedCreate({String name = 'HQ'}) async {
    final draft = await households.create(name: name);
    final entry = await this.entry(draft.syncQueueId);
    return (
      household: draft.household,
      op: entry.operation as CreateHouseholdOperation,
      id: entry.id,
    );
  }

  /// Adds the fixture game offline, with [quantity] copies: the local-only
  /// row and its queued entry add, with the copy adds queued behind it when
  /// more than one copy is asked for (#1134).
  Future<
    ({
      GameCollection local,
      AddToCollectionOperation op,
      String id,
      List<QueuedCollectionOp> copyAdds,
    })
  >
  queuedAdd({int quantity = 1}) async {
    final added = await collection.addToCollection(
      platformGameId: kPlatformGameId,
      medium: GameMedium.physical,
      quantity: quantity,
    );
    final [first, ...copyAdds] = added.queued;
    return (
      local: added.entry,
      op: first.operation as AddToCollectionOperation,
      id: first.syncQueueId,
      copyAdds: copyAdds,
    );
  }

  /// Adds a copy to [collectionId] offline (#1134): the local-only copy and
  /// its queued add.
  Future<({AddCopyOperation op, String id})> queuedCopyAdd({
    String collectionId = 'gc-server',
    CopyDraft draft = CopyDraft.empty,
  }) async {
    final queued = await collection.addCopy(
      collectionId: collectionId,
      draft: draft,
    );
    return (op: queued.operation as AddCopyOperation, id: queued.syncQueueId);
  }

  /// Removes [copyId] from [collectionId] offline (#1134).
  Future<({RemoveCopyOperation op, String id})> queuedCopyRemoval(
    String copyId, {
    String collectionId = 'gc-server',
    GameRemovalReason? reason,
  }) async {
    final queued = await collection.removeCopy(
      collectionId: collectionId,
      copyId: copyId,
      removedOn: kRemovedOn,
      reason: reason,
    );
    return (
      op: queued!.operation as RemoveCopyOperation,
      id: queued.syncQueueId,
    );
  }

  /// A rating of the entry [id] changed offline, and its queued update.
  Future<({UpdateCollectionOperation op, String id})> queuedRating(
    int rating, {
    String id = 'gc-server',
  }) async {
    final updated = await collection.updateCollectionEntry(
      id: id,
      rating: rating,
    );
    return (op: updated.operation, id: updated.syncQueueId);
  }

  /// A server-confirmed entry for the fixture game, owning [copies]: added,
  /// then acknowledged under [serverId]. The fake server holds it too.
  Future<void> confirmedEntry({
    String serverId = 'gc-server',
    List<String> copies = const ['copy-first'],
  }) async {
    final add = await queuedAdd();
    await collection.reconcileFromServer(
      collectionRemote.entries[serverId] = serverSnapshot(
        id: serverId,
        copies: copies,
      ),
      completedSyncQueueId: add.id,
      copyMove: (localId: add.op.copyId!, serverId: copies.first),
    );
  }

  /// The ids of the copies [collectionId] shows as owned.
  Future<List<String>> copiesOf([String collectionId = 'gc-server']) async => [
    for (final copy in await collection.watchCopies(collectionId).first)
      copy.id,
  ];

  /// The one live entry the collection holds.
  Future<GameCollection> onlyEntry() async =>
      (await collection.getCollection()).single;

  /// Whether a hydrate starting now can write the fixture game: a newer
  /// server copy merges in only when no dirty or local-only row, tombstone
  /// included, sits on its triplet. That is how a purge shows through the
  /// public API, since reads hide a tombstone either way. Writes the copy if
  /// it can.
  Future<bool> hydrateCanWriteFixtureGame() async {
    // A hydrate writes the page's summaries before it merges, and a
    // confirmed removal of the last entry may have pruned the rows (#469).
    await cacheSummary();
    final mark = await collection.removalMark();
    await collection.mergeFromServer([
      serverSnapshot(
        id: 'gc-hydrated',
        copies: [for (var i = 0; i < 9; i++) 'hydrated-$i'],
        updatedAt: DateTime(2027),
      ),
    ], removalsSince: mark);
    final live = await collection.getCollection();
    return live.length == 1 && live.single.quantity == 9;
  }
}

class _DeviceClock {
  _DeviceClock(this.now);

  DateTime now;
}
