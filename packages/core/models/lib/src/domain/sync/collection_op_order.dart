import 'package:models/src/domain/sync/sync_operation.dart';
import 'package:models/src/domain/sync/sync_queue_entry.dart';

/// Whether an op waits behind one queued before it for its collection entry,
/// whatever became of that one. See [CollectionOpOrder].
enum CollectionOpHold {
  /// It doesn't.
  none,

  /// It waits, and what is queued after it for its entry goes on past it, all
  /// but an entry add, which waits in its turn.
  alone,

  /// It waits, and so does everything queued after it for its entry.
  withLaterOps,
}

/// Which of one collection entry's queued ops wait behind an earlier one that
/// may never be sent: an op that has exhausted its retries holds back nothing
/// else.
///
/// The queue drain and an immediate send read it, so an op the one holds back
/// the other does too (#45). So does the collection repository's merge, for
/// what they will come to send. Each op is passed to [next] in queue order,
/// every one not yet completed, or the whole queue to [anyGoesOut] or to
/// [heldByStuck].
///
/// - **An op naming its entry by id waits behind an entry add, while the entry
///   is local-only** (#121). Until the server confirms the entry, that add's
///   acknowledgement can still change the id the op names. An entry can be
///   local-only with no entry add queued, where a copy add queued for an entry
///   removed on the server holds it (#1134): its id is then the server's, and
///   nothing waits.
/// - **A copy removal waits behind the op that makes its copy** (#1134), a copy
///   add or the entry's own. The server has no such copy yet, and the add's
///   acknowledgement is what gives it the id the server knows it by, or says
///   that there is none.
///
/// Behind a copy add the removal waits [CollectionOpHold.alone]: what is
/// queued after it is about other copies, or about the entry, and the server
/// answers a repeated copy add with the copy of its key whatever was sent in
/// between.
///
/// Behind an entry add it waits [CollectionOpHold.withLaterOps], on a
/// confirmed entry too, whose other ops a stuck add doesn't hold. The server
/// makes a copy for an entry add only where the entry is not owned when the
/// add is sent, so a later add or removal of a copy going past could change
/// whether it makes one.
///
/// **No entry add goes past a removal that waits**, either way. A stuck add
/// may have landed with its answer lost. The game added again then makes no
/// copy of its own, since the server owns that one, and the waiting removal
/// would take it once its add is retried: the user would be left without a
/// game they added last. A copy removal that is itself stuck, behind a stuck
/// entry add as behind a copy add, still holds a later entry add, for the same
/// reason.
class CollectionOpOrder {
  /// The order of an entry's ops. `localOnly` is whether the server has yet to
  /// confirm the entry (`GameCollectionRepository.getLocalOnlyIds`).
  CollectionOpOrder({required this._localOnly});

  bool _localOnly;

  bool _entryAddQueued = false;

  /// How a removal of each copy the adds passed so far made waits, by the
  /// copy's local id.
  final Map<String, CollectionOpHold> _removalHolds = {};

  /// Whether a removal that waits was passed.
  bool _copyRemovalWaits = false;

  /// How [op] waits behind the ops passed before it. Counts it as one of them
  /// for the next.
  CollectionOpHold next(SyncOperation op) {
    final hold = _holdOf(op);
    final isEntryAdd = op is AddToCollectionOperation;
    if (isEntryAdd) _entryAddQueued = true;
    if (op.madeCopyId case final copyId?) {
      _removalHolds[copyId] = isEntryAdd
          ? CollectionOpHold.withLaterOps
          : CollectionOpHold.alone;
    }
    if (op is RemoveCopyOperation && hold != CollectionOpHold.none) {
      _copyRemovalWaits = true;
    }
    return hold;
  }

  /// Whether any op of [queued] that is [wanted] goes out by itself, with no
  /// one retrying or discarding a stuck one.
  ///
  /// [queued] is every op of one entry not yet completed, in queue order.
  /// Whether the server has yet to confirm the entry is [localOnly], and stays
  /// so while the ops that are not [wanted] go out.
  static bool anyGoesOut(
    Iterable<SyncQueueEntry> queued, {
    required bool localOnly,
    required bool Function(SyncOperation op) wanted,
  }) {
    // Only the ops that stay are passed. One that goes out holds nothing once
    // it has, and what it made is the server's.
    final staying = CollectionOpOrder(localOnly: localOnly);
    for (final entry in queued) {
      final op = entry.operation;
      if (entry.isStuck) {
        staying.next(op);
        continue;
      }
      switch (staying._holdOf(op)) {
        case CollectionOpHold.none:
          if (wanted(op)) return true;
        case CollectionOpHold.alone:
          staying.next(op);
        case CollectionOpHold.withLaterOps:
          return false;
      }
    }
    return false;
  }

  /// The ops of [queued] that go out only once someone retries or discards a
  /// stuck one by hand, without being stuck themselves (#459).
  ///
  /// [queued] is every op of one entry not yet completed, in queue order.
  /// Whether the server has yet to confirm the entry is [localOnly], until an
  /// entry add goes out and confirms it.
  static List<SyncQueueEntry> heldByStuck(
    Iterable<SyncQueueEntry> queued, {
    required bool localOnly,
  }) {
    final held = <SyncQueueEntry>[];
    // As in [anyGoesOut], only the ops that stay are passed.
    final staying = CollectionOpOrder(localOnly: localOnly);
    var allWait = false;
    for (final entry in queued) {
      final op = entry.operation;
      if (entry.isStuck) {
        staying.next(op);
        continue;
      }
      final hold = allWait
          ? CollectionOpHold.withLaterOps
          : staying._holdOf(op);
      if (hold == CollectionOpHold.none) {
        if (op is AddToCollectionOperation) staying._localOnly = false;
        continue;
      }
      held.add(entry);
      staying.next(op);
      allWait = hold == CollectionOpHold.withLaterOps;
    }
    return held;
  }

  CollectionOpHold _holdOf(SyncOperation op) {
    if (_localOnly && _entryAddQueued && _namesEntryById(op)) {
      return CollectionOpHold.withLaterOps;
    }
    if (_copyRemovalWaits && op is AddToCollectionOperation) {
      return CollectionOpHold.withLaterOps;
    }
    final hold = op is RemoveCopyOperation ? _removalHolds[op.copyId] : null;
    return hold ?? CollectionOpHold.none;
  }

  /// Whether [op]'s request names its entry by id. An entry add's names the
  /// game instead. A switch over every op, so that a new one has to answer it.
  static bool _namesEntryById(SyncOperation op) => switch (op) {
    UpdateCollectionOperation() ||
    RemoveFromCollectionOperation() ||
    AddCopyOperation() ||
    RemoveCopyOperation() ||
    ExcludeGameOperation() ||
    RestoreExcludedGameOperation() => true,
    AddToCollectionOperation() ||
    SetCollectionSharingOperation() ||
    CreateHouseholdOperation() ||
    CreateEventOperation() => false,
  };
}

/// The collection entry an op is for, and the copy it made.
extension CollectionEntryOfOp on SyncOperation {
  /// The id the op holds for its collection entry, or null for an op of no
  /// entry. A switch over every op, so that a new one has to answer it.
  String? get collectionEntryId => switch (this) {
    AddToCollectionOperation(:final localId) => localId,
    UpdateCollectionOperation(:final collectionId) ||
    RemoveFromCollectionOperation(:final collectionId) ||
    AddCopyOperation(:final collectionId) ||
    RemoveCopyOperation(:final collectionId) => collectionId,
    ExcludeGameOperation(:final collectionEntryId) ||
    RestoreExcludedGameOperation(:final collectionEntryId) => collectionEntryId,
    SetCollectionSharingOperation() ||
    CreateHouseholdOperation() ||
    CreateEventOperation() => null,
  };

  /// Whether the op changes the collection entry it names: an add, an edit or
  /// a removal, of the entry or of one of its copies. A switch over every op,
  /// so that a new one has to answer it.
  ///
  /// An exclusion of the entry from a household, or putting one back, names
  /// the entry and waits in its lane, but changes nothing the entry holds
  /// (#493): only what one household's game pool shows of it. So it has no
  /// part in what the collection repository replays over the entry, in
  /// whether the entry is dirty, or in which of the entry's ops a discard
  /// takes. False for an op of no entry.
  bool get changesEntry => switch (this) {
    AddToCollectionOperation() ||
    UpdateCollectionOperation() ||
    RemoveFromCollectionOperation() ||
    AddCopyOperation() ||
    RemoveCopyOperation() => true,
    ExcludeGameOperation() ||
    RestoreExcludedGameOperation() ||
    SetCollectionSharingOperation() ||
    CreateHouseholdOperation() ||
    CreateEventOperation() => false,
  };

  /// The id of the copy the op made here when it was queued, or null when it
  /// made none. A switch over every op, so that a new one has to answer it.
  String? get madeCopyId => switch (this) {
    AddToCollectionOperation(:final copyId) => copyId,
    AddCopyOperation(:final copyId) => copyId,
    UpdateCollectionOperation() ||
    RemoveFromCollectionOperation() ||
    RemoveCopyOperation() ||
    SetCollectionSharingOperation() ||
    ExcludeGameOperation() ||
    RestoreExcludedGameOperation() ||
    CreateHouseholdOperation() ||
    CreateEventOperation() => null,
  };
}
