import 'dart:async';

import 'package:di/di.dart' show LocalClockService;
import 'package:drift_storage/drift_storage.dart';
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:interfaces/repositories.dart'
    show QueuedCollectionOp, SyncQueueRepository;
import 'package:models/domain.dart';
import 'package:observability/observability.dart';
import 'package:sync_queue/sync_queue.dart';

import 'fake_remotes.dart';

const kUserId = 'user-abc';

/// The platform game every collection fixture names. Seeded by [Harness.open],
/// because a collection row has an enforced foreign key onto it.
const kPlatformGameId = 'pg-1';

/// The household every collection sharing fixture names (#493).
const kHouseholdId = 'hh-1';

/// The day every copy removal of the harness is dated.
final PartialDate kRemovedOn = PartialDate.tryParse('2026-10-11')!;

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
}) => GameCollection(
  id: id,
  userId: kUserId,
  platformGameId: kPlatformGameId,
  medium: GameMedium.physical,
  quantity: quantity,
  rating: rating,
  deletedAt: deletedAt,
  createdAt: DateTime.utc(2026, 10),
  updatedAt: updatedAt ?? DateTime.utc(2026, 10, 2),
);

/// What a server answers for a collection write on the fixture platform game:
/// [serverEntry] with the copies its owner has (#1134).
///
/// The entry's quantity is their count. [copies] names them by id, oldest
/// first, and is one by default. An entry removed on the server owns none.
///
/// [keys] says which of them an add sent under a key made, by the copy's id.
/// The rest were made without one, as by another device.
CollectionEntrySnapshot serverSnapshot({
  String id = 'gc-server',
  List<String> copies = const ['copy-first'],
  Map<String, String?> keys = const {},
  int? rating,
  DateTime? deletedAt,
  DateTime? updatedAt,
}) {
  final owned = deletedAt == null ? copies : const <String>[];
  return CollectionEntrySnapshot(
    entry: serverEntry(
      id: id,
      quantity: owned.length,
      rating: rating,
      deletedAt: deletedAt,
      updatedAt: updatedAt,
    ),
    copies: [
      for (final copy in owned)
        CollectionCopy(
          id: copy,
          createdAt: DateTime.utc(2026, 10, 2),
          clientRequestId: keys[copy],
        ),
    ],
  );
}

/// The user's membership of [householdId] as a server has it (#493).
HouseholdMember serverMember({
  String householdId = kHouseholdId,
  bool collectionSharing = true,
  DateTime? updatedAt,
}) => HouseholdMember(
  id: 'm-$householdId',
  userId: kUserId,
  householdId: householdId,
  collectionSharing: collectionSharing,
  role: HouseholdRole.householdMember,
  createdAt: DateTime.utc(2026, 10),
  updatedAt: updatedAt ?? DateTime.utc(2026, 10, 2),
);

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
  late CollectionSharingRepositoryImpl sharing = _openSharing();

  SyncQueueRepositoryImpl _openQueue() => SyncQueueRepositoryImpl(
    db,
    const LocalClockService(),
    userId: kUserId,
    localNowUtc: deviceNow,
  );

  /// Another queue over this session's database, for a sender built over it
  /// to have one of its reads held ([HoldingQueue.holdNextOutstandingRead]).
  HoldingQueue openHoldingQueue() => HoldingQueue(db, localNowUtc: deviceNow);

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

  CollectionSharingRepositoryImpl _openSharing() =>
      CollectionSharingRepositoryImpl(
        db,
        userId: kUserId,
        syncQueue: queue,
        clock: const LocalClockService(),
      );

  /// Ends this session's repositories, as a scope pop does, and opens a new
  /// session's over the same database: a sign-out and back in, or a switch
  /// away and back. The sender is rebuilt over the new ones.
  Future<void> newSession() async {
    await sharing.onDispose();
    await events.onDispose();
    await collection.onDispose();
    await households.onDispose();
    await queue.onDispose();
    queue = _openQueue();
    households = _openHouseholds();
    collection = _openCollection();
    events = _openEvents();
    sharing = _openSharing();
    sender = openSender();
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

  final FakeSharingRemote sharingRemote = FakeSharingRemote();

  /// The game pool the sender asks to refresh after a collection sharing
  /// change lands (#493).
  final FakeGamePool gamePool = FakeGamePool();

  late SyncOperationSenderImpl sender = openSender();

  /// A sender over this session's repositories and the fake remotes, as
  /// [sender] is, logging to [logger] when one is given, with no game pool
  /// to refresh without [withGamePool], asking [onHeldOpMayGo] for a
  /// drain pass when one is given, and reading the queue through
  /// [queueOverride] when one is given.
  SyncOperationSenderImpl openSender({
    BgeLogger? logger,
    bool withGamePool = true,
    void Function()? onHeldOpMayGo,
    SyncQueueRepository? queueOverride,
  }) => SyncOperationSenderImpl(
    queue: queueOverride ?? queue,
    households: households,
    householdRemote: householdRemote,
    collection: collection,
    collectionRemote: collectionRemote,
    events: events,
    eventRemote: eventRemote,
    sharing: sharing,
    sharingRemote: sharingRemote,
    gamePool: withGamePool ? gamePool : null,
    onHeldOpMayGo: onHeldOpMayGo,
    logger: logger,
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
  queuedCreate({String name = 'HQ', Reach? reach}) async {
    final draft = await households.create(name: name, reach: reach);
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

  /// The user's membership of [householdId], as a roster read stores it
  /// (#493).
  Future<void> joined({
    String householdId = kHouseholdId,
    bool collectionSharing = true,
  }) async {
    await households.cacheHouseholdWithRoster(
      serverHousehold(id: householdId, name: 'Household $householdId'),
      [
        serverMember(
          householdId: householdId,
          collectionSharing: collectionSharing,
        ),
      ],
    );
  }

  /// The fixture game as the picker of excluded games offers [entry].
  static GameCollectionListItem itemOf(GameCollection entry) =>
      GameCollectionListItem(
        entry: entry,
        gameId: 'g-1',
        title: 'Brass',
        platformName: 'Tabletop',
      );

  /// Excludes the one live entry from [householdId]'s game pool, and returns
  /// its queued exclusion.
  Future<({ExcludeGameOperation op, String id})> queuedExclusion({
    String householdId = kHouseholdId,
  }) async {
    final [queued] = await sharing.excludeGames(householdId, [
      itemOf(await onlyEntry()),
    ]);
    return (
      op: queued.operation as ExcludeGameOperation,
      id: queued.syncQueueId,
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

/// A queue whose next read of the outstanding entries, once armed, reads
/// and then waits for the completer it was armed with: what a sender does
/// meanwhile, another delivery ending, lands between its read and what it
/// does with it.
class HoldingQueue extends SyncQueueRepositoryImpl {
  /// The user's queue over [db], on the device clock [localNowUtc].
  HoldingQueue(ServerDatabase db, {required super.localNowUtc})
    : super(db, const LocalClockService(), userId: kUserId);

  /// Held after the next read of the outstanding entries, then disarmed.
  Completer<void>? holdNextOutstandingRead;

  /// Completes once the held read has read.
  final Completer<void> heldRead = Completer<void>();

  @override
  Future<List<SyncQueueEntry>> getOutstandingEntries() async {
    final read = await super.getOutstandingEntries();
    final hold = holdNextOutstandingRead;
    if (hold != null) {
      holdNextOutstandingRead = null;
      heldRead.complete();
      await hold.future;
    }
    return read;
  }
}
