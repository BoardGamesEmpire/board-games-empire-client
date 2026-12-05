import 'dart:async';

import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

/// The [SyncOperationSender] the inline household create and the queue drain
/// both deliver through (#121).
///
/// It dispatches on the op's type to the remote that sends it, and
/// acknowledges a success through the repository that owns the row, naming
/// the queue entry so the row and the entry settle in one transaction:
///
/// - a household create goes out keyed by its `localId` (#131) and is
///   acknowledged with [HouseholdRepository.reconcileCreatedHousehold];
/// - an event create goes out keyed by its `localId` too, and is
///   acknowledged with [EventRepository.reconcileCreatedEvent] (#499). A
///   replay of a create whose event was deleted since is acknowledged the
///   same way, and leaves no event;
/// - a collection add, update or remove is acknowledged with
///   [GameCollectionRepository.reconcileFromServer], which replays the ops
///   still queued behind it (#429). An add goes out keyed by its `copyId`, and
///   the copy its answer lists under that key is the one it made (#1134). A
///   removal the server reports as already done is acknowledged with
///   [GameCollectionRepository.confirmRemoved], and one it refuses for a date
///   the user never gave is sent again without it, in the same attempt;
/// - a copy add or removal is acknowledged the same way, with the entry read
///   again after it (#1134): its own answer is the copy alone. The two
///   requests are one attempt, under one claim and judged once. A copy add
///   goes out keyed, so one whose re-read failed is replayed under its key.
///   A re-read that says the entry is gone is settled as a confirmed removal.
/// - a collection sharing change, an exclusion of a game from a household's
///   game pool, or a restore of one, is settled with the matching
///   [CollectionSharingRepository] method (#493). One the server can no
///   longer apply, since the user is no member, the entry is gone or the game
///   is not excluded, is settled as done with
///   [CollectionSharingRepository.settleGone]. Either way the household's game
///   pool is then read again ([GamePoolRefresher]), without waiting for it,
///   once no other sharing op for the household is still to go: several
///   exclusions sent one after another read it once, after the last, rather
///   than once each against the server's per-route limit.
///
/// When [deliver] has held an op back behind an earlier op of its lane, the
/// next delivery through this sender that ends asks for a drain pass
/// (`onHeldOpMayGo`), which sends the held op in order. So a change made
/// while an earlier one is in flight, from another screen or the drain,
/// doesn't wait for the next connectivity edge or resume. A delivery that
/// ends while [deliver] is still deciding to hold one, after it read the
/// earlier op as still to go, finds nothing held: the hold then asks for the
/// pass itself, and stays for the next delivery's end too, since the one
/// that ended may not be the one it waits on.
///
/// A failed request is judged by the exception's variant and status, as
/// [SyncFailure] sets out, and recorded on the entry: parked, counted, or
/// handed back. Every exception family carries the status, so none of this
/// waits on a shared classifier (#260).
///
/// Every queue write that records an outcome is bookkeeping. If one throws,
/// it is logged and the outcome is returned anyway: the entry stays claimed
/// until its lease runs out, and then any sender can take it.
class SyncOperationSenderImpl implements SyncOperationSender {
  SyncOperationSenderImpl({
    required this._queue,
    required this._households,
    required this._householdRemote,
    required this._collection,
    required this._collectionRemote,
    required this._events,
    required this._eventRemote,
    required this._sharing,
    required this._sharingRemote,
    this._gamePool,
    this._onHeldOpMayGo,
    BgeLogger? logger,
  }) : _log = logger ?? BgeLogger('bge.sync.sender');

  final SyncQueueRepository _queue;
  final HouseholdRepository _households;
  final HouseholdRemoteDataSource _householdRemote;
  final GameCollectionRepository _collection;
  final GameCollectionRemoteDataSource _collectionRemote;
  final EventRepository _events;
  final EventRemoteDataSource _eventRemote;
  final CollectionSharingRepository _sharing;
  final CollectionSharingRemoteDataSource _sharingRemote;
  final GamePoolRefresher? _gamePool;
  final BgeLogger _log;

  /// Households whose game pool read a landed sharing op put off, because
  /// another sharing op for the household was still to go.
  final Set<String> _poolReadsOwed = {};

  /// Asks for a drain pass, to send an op [deliver] held back; null asks for
  /// none. Called without waiting, and never twice for one hold.
  final void Function()? _onHeldOpMayGo;

  /// Whether [deliver] has held an op back since [_onHeldOpMayGo] was last
  /// called.
  bool _holding = false;

  /// How many deliveries through this sender have ended, for [_hold] to see
  /// one that ended while it decided.
  int _deliveriesEnded = 0;

  @override
  Future<SyncDelivery> deliver(String entryId, SyncOperation operation) async {
    final endedBefore = _deliveriesEnded;
    switch (operation) {
      case CreateHouseholdOperation() || CreateEventOperation():
        // A create names a row of its own, so nothing is queued ahead of it.
        if (!await _queue.claim(entryId)) {
          return _notClaimed(entryId, operation);
        }
        return _dispatch(entryId, operation);
      case AddToCollectionOperation() ||
          UpdateCollectionOperation() ||
          RemoveFromCollectionOperation() ||
          AddCopyOperation() ||
          RemoveCopyOperation() ||
          // An exclusion or a restore names its entry, and waits in its
          // entry's order: behind its add, while the entry is local-only.
          ExcludeGameOperation() ||
          RestoreExcludedGameOperation():
        // Read back as stored: an earlier add's acknowledgement may have
        // moved the op to the server's id since [operation] was queued
        // (#429), and the order is kept under the id it names now.
        // [deliverEntry] claims it only while it still holds what was read.
        final stored = await _queue.getEntry(entryId);
        if (stored == null) return _notClaimed(entryId, operation);
        if (await _heldBack(stored)) {
          _log.debug(
            'An earlier op for the same collection entry goes first; held '
            'until a delivery ends',
            context: _context(entryId, operation),
          );
          return _hold(endedBefore);
        }
        return _claimOrHold(stored, endedBefore);
      case SetCollectionSharingOperation(:final householdId):
        if (await _sharingHeldBack(entryId, householdId)) {
          _log.debug(
            'An earlier collection sharing change for the same household '
            'goes first; held until a delivery ends',
            context: _context(entryId, operation),
          );
          return _hold(endedBefore);
        }
        final stored = await _queue.getEntry(entryId);
        if (stored == null) return _notClaimed(entryId, operation);
        return _claimOrHold(stored, endedBefore);
    }
  }

  /// Delivers [stored], and holds it, as an op held back is held, when its
  /// claim is refused: another sender may hold it, or another op of its
  /// entry a live claim (#677). A drain pass after the next delivery then
  /// finds it sent, or sends it.
  Future<SyncDelivery> _claimOrHold(
    SyncQueueEntry stored,
    int endedBefore,
  ) async {
    final delivery = await deliverEntry(stored);
    if (delivery is SyncNotClaimed) return _hold(endedBefore);
    return delivery;
  }

  /// Holds an op [deliver] won't send now, for the next delivery's end to
  /// ask for a drain pass. One that ended since [endedBefore], while
  /// [deliver] decided, found nothing held, so the pass is asked for now.
  SyncDelivery _hold(int endedBefore) {
    _holding = true;
    if (_deliveriesEnded != endedBefore) _askForPass();
    return const SyncNotClaimed();
  }

  /// Whether the drain would hold [entry] back behind an earlier op for its
  /// collection entry, so sending it now could land it out of order (#45).
  ///
  /// This is the drain's queue-order rule: an earlier op holds it back
  /// unless that op is exhausted, and [CollectionOpOrder] says which ops an
  /// exhausted one holds back all the same, and which wait alone.
  ///
  /// The drain has a second rule, that a live claim by any other op of the
  /// entry, earlier or later, holds the rest (#677). It isn't checked here
  /// because the claim checks it ([SyncQueueRepository.claim]), in the same
  /// transaction that takes the op. A check here could pass while another
  /// sender claims an op of the entry just after it.
  Future<bool> _heldBack(SyncQueueEntry entry) async {
    final SyncOperation op;
    try {
      op = entry.operation;
    } on Object {
      // [deliverEntry] counts a payload that won't decode.
      return false;
    }
    final target = op.collectionEntryId;
    if (target == null) return false;
    final earlier = (await _queue.getOutstandingOpsFor(
      target,
    )).takeWhile((queued) => queued.id != entry.id).toList();
    if (earlier.isEmpty) return false;
    final order = CollectionOpOrder(
      localOnly: (await _collection.getLocalOnlyIds()).contains(target),
    );
    for (final queued in earlier) {
      final hold = order.next(queued.operation);
      if (!queued.isExhausted && hold != CollectionOpHold.alone) return true;
    }
    return order.next(op) != CollectionOpHold.none;
  }

  /// Whether an earlier collection sharing change for [householdId] is
  /// still to go out, so sending [entryId] now could land it first (#493).
  ///
  /// The queue drain's rule for one target: an earlier change holds it back
  /// unless that one is exhausted. The last change sent is the one the
  /// server keeps.
  Future<bool> _sharingHeldBack(String entryId, String householdId) async {
    for (final queued in await _queue.getOutstandingEntries()) {
      if (queued.id == entryId) return false;
      if (queued.isExhausted) continue;
      final SyncOperation op;
      try {
        op = queued.operation;
      } on Object {
        continue;
      }
      if (op case SetCollectionSharingOperation(householdId: final other)
          when other == householdId) {
        return true;
      }
    }
    return false;
  }

  @override
  Future<SyncDelivery> deliverEntry(SyncQueueEntry entry) async {
    // Each claim names the payload [entry] was read with, so an op rewritten
    // since, as an add's acknowledgement rewrites the ops behind it, is left
    // for a sender that reads it again.
    final SyncOperation operation;
    try {
      operation = entry.operation;
    } on Object catch (thrown) {
      if (!await _queue.claim(entry.id, payload: entry.payload)) {
        return const SyncNotClaimed();
      }
      // A copy op's payload holds what its owner alone may read (#1134).
      final error = Redaction.withoutSource(thrown);
      _log.warn(
        'A queued payload could not be decoded; counted',
        error: error,
        context: {'entryId': entry.id},
      );
      return _record(entry.id, SyncFailed(SyncFailure.invalidOp, error));
    }
    if (!await _queue.claim(entry.id, payload: entry.payload)) {
      return _notClaimed(entry.id, operation);
    }
    return _dispatch(entry.id, operation);
  }

  SyncDelivery _notClaimed(String entryId, SyncOperation operation) {
    _log.debug(
      'Queued op is held by another sender, rewritten since it was read, no '
      'longer claimable, or behind a live claim on another op of its entry',
      context: _context(entryId, operation),
    );
    return const SyncNotClaimed();
  }

  /// Sends [operation], claimed under [entryId], and records the outcome.
  Future<SyncDelivery> _dispatch(
    String entryId,
    SyncOperation operation,
  ) async {
    final delivery = await switch (operation) {
      CreateHouseholdOperation() => _createHousehold(entryId, operation),
      CreateEventOperation() => _createEvent(entryId, operation),
      AddToCollectionOperation() => _addToCollection(entryId, operation),
      UpdateCollectionOperation() => _updateCollectionEntry(entryId, operation),
      RemoveFromCollectionOperation() => _removeFromCollection(
        entryId,
        operation,
      ),
      AddCopyOperation() => _addCopy(entryId, operation),
      RemoveCopyOperation() => _removeCopy(entryId, operation),
      SetCollectionSharingOperation() => _setCollectionSharing(
        entryId,
        operation,
      ),
      ExcludeGameOperation() => _excludeGame(entryId, operation),
      RestoreExcludedGameOperation() => _restoreExcludedGame(
        entryId,
        operation,
      ),
    };
    _report(entryId, operation, delivery);
    if (operation case CollectionSharingOperation(:final householdId)) {
      await _readGamePoolOnceLast(entryId, householdId, delivery);
    }
    _deliveriesEnded++;
    _heldOpMayGo();
    return delivery;
  }

  // ── Held-back ops ───────────────────────────────────────────────────

  /// Asks for a drain pass once a delivery ends after [deliver] held an op
  /// back: the delivery may be the earlier op it waited on. The pass sends
  /// it in order, and through the sender the session registered, which on
  /// web confirms the session first. A held op whose earlier op is still to
  /// go waits on in that pass, for the next delivery's.
  void _heldOpMayGo() {
    if (!_holding) return;
    _holding = false;
    _askForPass();
  }

  /// Asks [_onHeldOpMayGo] for a drain pass, if there is one to ask.
  void _askForPass() {
    final ask = _onHeldOpMayGo;
    if (ask == null) return;
    try {
      ask();
    } on Object catch (error) {
      _log.debug(
        'Could not ask for a drain pass for a held op; left for the drain',
        context: {'error': '${error.runtimeType}'},
      );
    }
  }

  // ── Dispatch ────────────────────────────────────────────────────────

  Future<SyncDelivery> _createHousehold(
    String entryId,
    CreateHouseholdOperation op,
  ) async {
    final Household created;
    try {
      created = await _householdRemote.createHousehold(
        name: op.name,
        // The same key on every attempt at this create, so a retry after a
        // lost response returns the household the first attempt made rather
        // than a second one (#131).
        clientRequestId: op.localId,
        description: op.description,
        image: op.image,
        language: op.language,
        visibility: op.visibility,
      );
    } on Object catch (error) {
      return _failedRequest(entryId, error);
    }
    return _acknowledge(entryId, () async {
      await _households.reconcileCreatedHousehold(
        created,
        localId: op.localId,
        completedSyncQueueId: entryId,
      );
      return SyncDelivered(householdId: created.id);
    });
  }

  Future<SyncDelivery> _createEvent(
    String entryId,
    CreateEventOperation op,
  ) async {
    final CreatedEvent created;
    try {
      created = await _eventRemote.createEvent(
        op.draft,
        // The same key on every attempt at this create, so a retry after a
        // lost response returns the event the first attempt made rather
        // than a second one (#499).
        clientRequestId: op.localId,
      );
    } on Object catch (error) {
      return _failedRequest(entryId, error);
    }
    // A replay of a create whose event was deleted since: the local event
    // goes, and nothing takes its place.
    final deleted = created.deletedAt != null;
    return _acknowledge(entryId, () async {
      await _events.reconcileCreatedEvent(
        created.snapshot,
        localId: op.localId,
        deleted: deleted,
        completedSyncQueueId: entryId,
      );
      return SyncDelivered(eventId: deleted ? null : created.snapshot.event.id);
    });
  }

  Future<SyncDelivery> _addToCollection(
    String entryId,
    AddToCollectionOperation op,
  ) async {
    final copyId = op.copyId;
    final CollectionEntrySnapshot added;
    try {
      added = await _collectionRemote.addToCollection(
        platformGameId: op.platformGameId,
        // Throws FormatException for a medium this build doesn't know: a
        // payload that won't map, judged as a client fault below.
        medium: GameMedium.fromWire(op.medium),
        rating: op.rating,
        comment: op.comment,
        // The same key on every attempt at this add, so once one made its
        // copy, a retry after a lost response makes no other, doesn't acquire
        // again an entry removed since, and is answered with that copy under
        // the key (#1134). An attempt that found the entry owned made none and
        // left no key, so its retry is an ordinary add.
        clientRequestId: copyId,
      );
    } on Object catch (error) {
      return _failedRequest(entryId, error);
    }
    return _reconcile(
      entryId,
      added,
      copyMove: copyId == null
          ? null
          : (localId: copyId, serverId: _madeCopyId(added, key: copyId)),
    );
  }

  /// The id of the copy an entry add sent under [key] made, as [answer] lists
  /// it: the owned copy that holds the key. Null when there is none.
  ///
  /// The add then made no copy, since the user already owned the game there,
  /// or the copy it made was removed or taken back since. Either way there is
  /// nothing of the add's to remove. A removal queued against its copy must
  /// not take another, such as one another device added: it is completed
  /// unsent, and what the answer lists stays, shown. A removal can be made
  /// again, and a copy deleted by mistake could not be.
  static String? _madeCopyId(
    CollectionEntrySnapshot answer, {
    required String key,
  }) {
    for (final copy in answer.copies) {
      if (copy.isOwned && copy.clientRequestId == key) return copy.id;
    }
    return null;
  }

  Future<SyncDelivery> _updateCollectionEntry(
    String entryId,
    UpdateCollectionOperation op,
  ) async {
    // Queued before copies, with only a quantity (#1134): there is nothing to
    // send, and the server refuses an empty patch. It is settled with the
    // entry as the server has it.
    if (op.isEmpty) return _acknowledgeReadBack(entryId, op.collectionId);
    final CollectionEntrySnapshot updated;
    try {
      updated = await _collectionRemote.updateEntry(
        id: op.collectionId,
        rating: op.rating,
        comment: op.comment,
        favorite: op.favorite,
        playAgain: op.playAgain,
        clear: op.clear,
      );
    } on Object catch (error) {
      return _failedRequest(entryId, error);
    }
    // An entry the server has tombstoned answers 200 with `deletedAt` set,
    // and the reconcile purges it as a confirmed removal.
    return _reconcile(entryId, updated);
  }

  Future<SyncDelivery> _removeFromCollection(
    String entryId,
    RemoveFromCollectionOperation op,
  ) async {
    final CollectionEntrySnapshot removed;
    try {
      removed = await _removeEntry(op);
    } on GameCollectionAlreadyRemovedException {
      // A re-sent removal the server had already applied: the work is done.
      return _confirmRemoved(entryId, op.collectionId);
    } on Object catch (error) {
      return _failedRequest(entryId, error);
    }
    return _reconcile(entryId, removed);
  }

  /// Sends an entry's removal, dated as [op] says.
  ///
  /// One date covers every copy, and the server refuses it for the whole entry
  /// where it ends before any copy was acquired, or has begun nowhere on Earth
  /// yet. A date the user never gave can be that only by accident: a copy added
  /// on another device after the removal was queued, or a device clock that ran
  /// fast. The removal then goes out with none, and the server dates each copy
  /// itself (#1134). A date the user gave stays refused, for them to see.
  Future<CollectionEntrySnapshot> _removeEntry(
    RemoveFromCollectionOperation op,
  ) async {
    try {
      return await _collectionRemote.removeEntry(
        op.collectionId,
        reason: op.reason,
        removedOn: op.removedOn,
      );
    } on GameCollectionRemotePermanentException catch (refusal) {
      final refusedForItsDate =
          refusal.code == CollectionErrorCode.dateOrder ||
          refusal.code == CollectionErrorCode.dateInFuture;
      if (!op.removedOnAssumed || !refusedForItsDate) rethrow;
    }
    return _collectionRemote.removeEntry(op.collectionId, reason: op.reason);
  }

  Future<SyncDelivery> _addCopy(String entryId, AddCopyOperation op) async {
    final CollectionCopy added;
    try {
      added = await _collectionRemote.addCopy(
        op.collectionId,
        // The same key on every attempt at this add, so a retry after a lost
        // response, or after a re-read that failed, answers the copy the
        // first attempt made rather than a second one (#1134).
        clientRequestId: op.clientRequestId,
        draft: op.draft,
      );
    } on Object catch (error) {
      // An entry gone included: the copy was never made, so the add is kept
      // for its owner to discard.
      return _failedRequest(entryId, error);
    }
    return _acknowledgeReadBack(
      entryId,
      op.collectionId,
      // A replay answers the copy of its key even once it is removed. Its id
      // is then still the one a queued removal of it has to name.
      copyMove: (localId: op.copyId, serverId: added.id),
    );
  }

  Future<SyncDelivery> _removeCopy(
    String entryId,
    RemoveCopyOperation op,
  ) async {
    try {
      await _removeOneCopy(op);
    } on GameCollectionCopyNotFoundException {
      // A re-sent removal the server had already applied, or a copy removed
      // or taken back on another device: there is nothing left to remove.
    } on GameCollectionNotFoundException catch (refusal) {
      return _removalEntryNotFound(entryId, op, refusal);
    } on Object catch (error) {
      return _failedRequest(entryId, error);
    }
    return _acknowledgeReadBack(entryId, op.collectionId);
  }

  /// Sends a copy's removal, dated as [op] says.
  ///
  /// The server refuses a date that ends before the copy was acquired, or has
  /// begun nowhere on Earth yet. A date the user never gave can be that only by
  /// accident, as for an entry's removal ([_removeEntry]): a device clock that
  /// ran fast, or a copy acquired later on another device. The removal then
  /// goes out with none, and the server dates it itself (#1134). A date the
  /// user gave stays refused, for them to see.
  Future<void> _removeOneCopy(RemoveCopyOperation op) async {
    try {
      await _collectionRemote.removeCopy(
        op.collectionId,
        op.copyId,
        removedOn: op.removedOn,
        reason: op.reason,
      );
      return;
    } on GameCollectionRemotePermanentException catch (refusal) {
      final refusedForItsDate =
          refusal.code == CollectionErrorCode.dateOrder ||
          refusal.code == CollectionErrorCode.dateInFuture;
      if (!op.removedOnAssumed || !refusedForItsDate) rethrow;
    }
    await _collectionRemote.removeCopy(
      op.collectionId,
      op.copyId,
      reason: op.reason,
    );
  }

  /// Settles a copy removal the server answers with [refusal], its entry not
  /// found.
  ///
  /// The server answers that for an entry the user may not change, as for one
  /// that is gone, so the entry is read back to tell them apart (#1134). Gone
  /// by the read too, it is settled as a confirmed removal. Still owning the
  /// copy, the removal was refused, and it parks: settling it would drop the
  /// entry's other copies here, and say nothing. Without the copy, there is
  /// nothing left to remove. A read that fails is judged as the attempt's
  /// failure.
  Future<SyncDelivery> _removalEntryNotFound(
    String entryId,
    RemoveCopyOperation op,
    GameCollectionNotFoundException refusal,
  ) async {
    final CollectionEntrySnapshot entry;
    try {
      entry = (await _collectionRemote.fetchEntry(op.collectionId)).snapshot;
    } on GameCollectionNotFoundException {
      return _confirmRemoved(entryId, op.collectionId);
    } on Object catch (error) {
      return _failedRequest(entryId, error);
    }
    final owned = entry.copies.any(
      (copy) => copy.id == op.copyId && copy.isOwned,
    );
    return owned
        ? _failedRequest(entryId, refusal)
        : _reconcile(entryId, entry);
  }

  Future<SyncDelivery> _setCollectionSharing(
    String entryId,
    SetCollectionSharingOperation op,
  ) async {
    final HouseholdMember member;
    try {
      member = await _sharingRemote.setCollectionSharing(
        op.householdId,
        collectionSharing: op.collectionSharing,
      );
    } on Object catch (error) {
      return _failedSharingRequest(entryId, op, error);
    }
    return _settleSharing(
      entryId,
      () => _sharing.settleCollectionSharing(
        member,
        completedSyncQueueId: entryId,
      ),
    );
  }

  Future<SyncDelivery> _excludeGame(
    String entryId,
    ExcludeGameOperation op,
  ) async {
    final ExcludedGame excluded;
    try {
      excluded = await _sharingRemote.excludeGame(
        op.householdId,
        op.collectionEntryId,
        sendsReason: op.sendsReason,
        reason: op.reason,
      );
    } on Object catch (error) {
      return _failedSharingRequest(entryId, op, error);
    }
    return _settleSharing(
      entryId,
      () => _sharing.settleExcluded(excluded, completedSyncQueueId: entryId),
    );
  }

  Future<SyncDelivery> _restoreExcludedGame(
    String entryId,
    RestoreExcludedGameOperation op,
  ) async {
    try {
      await _sharingRemote.restoreExcludedGame(
        op.householdId,
        op.collectionEntryId,
      );
    } on Object catch (error) {
      return _failedSharingRequest(entryId, op, error);
    }
    return _settleSharing(
      entryId,
      () => _sharing.settleRestored(
        op.householdId,
        op.collectionEntryId,
        completedSyncQueueId: entryId,
      ),
    );
  }

  /// What a collection sharing request that failed with [error] comes to.
  ///
  /// An answer that the op can no longer apply settles it as done, and drops
  /// what it did here ([CollectionSharingRepository.settleGone]): the user is
  /// no member, the entry is gone, or the game is not excluded. Each is
  /// final, so parking the op would leave the user a change that can never
  /// go. What else a household refresh finds gone it purges.
  ///
  /// A request this build can't send is parked, not counted: an over-long
  /// reason, or an id the path won't take, is refused the same way on every
  /// attempt, as the server's 400 for it is.
  Future<SyncDelivery> _failedSharingRequest(
    String entryId,
    CollectionSharingOperation op,
    Object error,
  ) => switch (error) {
    CollectionSharingNotMemberException() ||
    CollectionSharingEntryNotFoundException() ||
    CollectionSharingNotExcludedException() => _settleSharing(
      entryId,
      () => _sharing.settleGone(op, completedSyncQueueId: entryId),
    ),
    ArgumentError() => _record(entryId, SyncParked(error)),
    _ => _failedRequest(entryId, error),
  };

  /// Runs [settle], the local half of a collection sharing op the server
  /// answered, as [_acknowledge] does. The game pool the change may have
  /// changed is read again after it ([_readGamePoolOnceLast]).
  Future<SyncDelivery> _settleSharing(
    String entryId,
    Future<void> Function() settle,
  ) => _acknowledge(entryId, () async {
    await settle();
    return const SyncDelivered();
  });

  /// Starts a read of [householdId]'s game pool, without waiting for it, once
  /// [delivery] of the sharing op [entryId] has landed and no other sharing op
  /// for the household is still to go (#492).
  ///
  /// A read put off for one still to go is owed, and paid after whichever
  /// sharing op for the household ends last, landed or not: a run of
  /// exclusions reads the game pool once, rather than once each, every page
  /// of it against the server's per-route limit. An op that won't go again
  /// without a hand, exhausted or parked, is not waited for.
  Future<void> _readGamePoolOnceLast(
    String entryId,
    String householdId,
    SyncDelivery delivery,
  ) async {
    final gamePool = _gamePool;
    if (gamePool == null) return;
    if (delivery is SyncDelivered) _poolReadsOwed.add(householdId);
    if (!_poolReadsOwed.contains(householdId)) return;
    if (await _sharingStillToGo(entryId, householdId)) return;
    // Taken once: two deliveries that end together can both find nothing
    // else to go, and only the first reads.
    if (!_poolReadsOwed.remove(householdId)) return;
    unawaited(_readGamePool(gamePool, householdId));
  }

  /// Whether a sharing op for [householdId] other than [entryId] is
  /// outstanding and not exhausted. False when the queue can't be read, so
  /// the read owed goes ahead.
  Future<bool> _sharingStillToGo(String entryId, String householdId) async {
    final List<SyncQueueEntry> outstanding;
    try {
      outstanding = await _queue.getOutstandingEntries();
    } on Object {
      return false;
    }
    for (final queued in outstanding) {
      if (queued.id == entryId || queued.isExhausted) continue;
      final SyncOperation op;
      try {
        op = queued.operation;
      } on Object {
        continue;
      }
      if (op case CollectionSharingOperation(householdId: final other)
          when other == householdId) {
        return true;
      }
    }
    return false;
  }

  /// Reads [householdId]'s game pool again. A failure is logged, never
  /// thrown: one that escaped would reach the user as a crash, and the
  /// cached game pool stays as it was.
  Future<void> _readGamePool(
    GamePoolRefresher gamePool,
    String householdId,
  ) async {
    try {
      await gamePool.refreshAfterChange(householdId);
    } on Object catch (error, stackTrace) {
      _log.warn(
        'Could not read the game pool again after a change landed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  // ── Recording the outcome ──────────────────────────────────────────

  /// Reads the entry [collectionId] back and acknowledges the op with it:
  /// the half of a copy op that says what the entry then holds (#1134).
  ///
  /// Part of the same attempt, under the same claim. A read that fails is
  /// judged as the attempt's failure, and the next attempt sends the op again,
  /// which the server answers without doing it twice.
  Future<SyncDelivery> _acknowledgeReadBack(
    String entryId,
    String collectionId, {
    CopyMove? copyMove,
  }) async {
    final CollectionEntrySnapshot entry;
    try {
      entry = (await _collectionRemote.fetchEntry(collectionId)).snapshot;
    } on GameCollectionNotFoundException {
      // Its owner can still read an entry that is merely removed, so this one
      // is gone altogether.
      return _confirmRemoved(entryId, collectionId, copyMove: copyMove);
    } on Object catch (error) {
      return _failedRequest(entryId, error);
    }
    return _reconcile(entryId, entry, copyMove: copyMove);
  }

  /// Acknowledges a collection write the server accepted, completing the
  /// entry in the same transaction. An [answer] that is removed is as good as
  /// any: the reconcile settles it as a confirmed removal.
  Future<SyncDelivery> _reconcile(
    String entryId,
    CollectionEntrySnapshot answer, {
    CopyMove? copyMove,
  }) => _acknowledge(entryId, () async {
    await _collection.reconcileFromServer(
      answer,
      completedSyncQueueId: entryId,
      copyMove: copyMove,
    );
    return const SyncDelivered();
  });

  /// Acknowledges an op the server answers with the entry already removed, or
  /// gone.
  ///
  /// The answer carries no entry, so the tombstone is settled from the local
  /// row; completing only the queue entry would leave it dirty for good.
  ///
  /// [copyMove] is given where a copy add landed before the entry went. A
  /// removal queued against its copy then names it as the server does, and is
  /// not sent under an id the server never had.
  Future<SyncDelivery> _confirmRemoved(
    String entryId,
    String collectionId, {
    CopyMove? copyMove,
  }) => _acknowledge(entryId, () async {
    await _collection.confirmRemoved(
      collectionId,
      completedSyncQueueId: entryId,
      copyMove: copyMove,
    );
    return const SyncDelivered();
  });

  /// Runs [confirm], the local half of a send the server accepted.
  ///
  /// If it throws, the attempt is counted rather than handed back. A fault
  /// here may recur on every attempt, and an uncounted one would then be
  /// retried forever. The retry is safe: the server's half is replayed, not
  /// repeated, since a household or event create, an entry add and a copy add
  /// are keyed (#131, #499, #1134), and every other collection write is an
  /// absolute update or a removal. The exception is an entry add that found
  /// its entry owned: it made no copy and keeps no key, so its retry is an
  /// ordinary add.
  Future<SyncDelivery> _acknowledge(
    String entryId,
    Future<SyncDelivery> Function() confirm,
  ) async {
    try {
      return await confirm();
    } on Object catch (error) {
      return _record(entryId, SyncFailed(SyncFailure.localFault, error));
    }
  }

  Future<SyncDelivery> _failedRequest(String entryId, Object error) =>
      _record(entryId, _judge(error));

  /// What a failed request says about the op. See [SyncFailure].
  static SyncDelivery _judge(Object error) => switch (error) {
    // A success this device could not read, whichever variant carries it:
    // the server refused nothing, and most likely applied the write. Parked,
    // a household or event create would stay local-only beside the copy the
    // next hydrate brings. Counted, the retry replays it, as for a failed
    // acknowledgement (see [_acknowledge]).
    HouseholdRemoteException(statusCode: final status?) ||
    GameCollectionRemoteException(statusCode: final status?) ||
    EventRemoteException(statusCode: final status?) ||
    CollectionSharingRemoteException(statusCode: final status?)
        when status >= 200 && status < 300 =>
      SyncFailed(SyncFailure.localFault, error),
    GameCollectionRemoteException() => _judgeCollection(error),
    CollectionSharingRemoteException() => _judgeSharing(error),
    HouseholdRemotePermanentException() ||
    // A create the API refused, such as for an invitee it won't take, is
    // refused the same way on every attempt (#499). The two read refusals
    // never come from a create, and would be refusals too if one did.
    EventCreateRefusedException() ||
    EventRemotePermanentException() ||
    EventRemoteForbiddenException() ||
    EventRemoteNotFoundException() => SyncParked(error),
    HouseholdRemoteTransientException(:final statusCode) ||
    EventRemoteTransientException(
      :final statusCode,
    ) => SyncFailed(_transientFailure(statusCode), error),
    // Raised before any request: a request the server would refuse, a
    // payload that won't map, a malformed id. The remotes wrap everything
    // they send, so neither reaches here from the network.
    ArgumentError() ||
    FormatException() => SyncFailed(SyncFailure.invalidOp, error),
    // Nothing else should escape a remote. Counted, so it is bounded.
    _ => SyncFailed(SyncFailure.localFault, error),
  };

  /// [_judge] for what the collection remote throws. A switch of its own, so
  /// that a new variant has to be placed here.
  static SyncDelivery _judgeCollection(GameCollectionRemoteException error) =>
      switch (error) {
        GameCollectionRemotePermanentException() ||
        GameCollectionNotFoundException() ||
        // A copy removal settles on it before it gets here (#1134). No other
        // request names a copy, and from one it would be a refusal.
        GameCollectionCopyNotFoundException() => SyncParked(error),
        GameCollectionRemoteTransientException(:final statusCode) => SyncFailed(
          _transientFailure(statusCode),
          error,
        ),
        // An entry removal settles on it before it gets here, and no other
        // request is answered it. Counted, so it is bounded.
        GameCollectionAlreadyRemovedException() => SyncFailed(
          SyncFailure.localFault,
          error,
        ),
      };

  /// [_judge] for what the collection sharing remote throws (#493). A switch
  /// of its own, so that a new variant has to be placed here.
  static SyncDelivery _judgeSharing(CollectionSharingRemoteException error) =>
      switch (error) {
        // A 400 included: an invalid body, such as a reason the server finds
        // too long, is refused the same way on every attempt.
        CollectionSharingPermanentException() => SyncParked(error),
        CollectionSharingTransientException(:final statusCode) => SyncFailed(
          _transientFailure(statusCode),
          error,
        ),
        // Each settles the op before it gets here. Counted, so it is
        // bounded.
        CollectionSharingNotMemberException() ||
        CollectionSharingEntryNotFoundException() ||
        CollectionSharingNotExcludedException() => SyncFailed(
          SyncFailure.localFault,
          error,
        ),
      };

  /// Which [SyncFailure] a transient answer carrying [status] is. Never a
  /// 2xx: [_judge] takes those first.
  ///
  /// The remotes call a 403, 404 or 407 transient only when nothing says the
  /// application wrote it, so those join the statuses that never reached
  /// it. A 409 is transient only when it says it is retryable (#431). Any
  /// other status is one the application answered, so it counts: bounding
  /// an answer this list doesn't know is safer than retrying it forever.
  static SyncFailure _transientFailure(int? status) => switch (status) {
    null => SyncFailure.unreachable,
    401 => SyncFailure.sessionRejected,
    403 || 404 || 407 || 408 || 429 => SyncFailure.unreachable,
    < 200 || (>= 300 && < 400) => SyncFailure.unreachable,
    _ => SyncFailure.serverError,
  };

  /// Records [delivery] on the entry, and returns it.
  Future<SyncDelivery> _record(String entryId, SyncDelivery delivery) async {
    switch (delivery) {
      case SyncParked(:final error):
        await _bookkeeping(
          entryId,
          'park',
          () => _queue.park(entryId, error: _stored(error)),
        );
      case SyncFailed(:final failure, :final error) when failure.counted:
        await _bookkeeping(
          entryId,
          'count the failed attempt at',
          () => _queue.markFailed(entryId, error: _stored(error)),
        );
      case SyncFailed():
        await _bookkeeping(entryId, 'hand back', () => _queue.release(entryId));
      case SyncDelivered() || SyncNotClaimed():
        break;
    }
    return delivery;
  }

  /// [error] as it is kept on the entry. A failed statement's text names the
  /// values it was bound to, and a copy's are its owner's alone (#1134).
  static String _stored(Object error) => Redaction.stripBoundValues('$error');

  /// A queue write recording an outcome. If it throws, the entry stays
  /// claimed until its lease runs out, then any sender can take it.
  Future<void> _bookkeeping(
    String entryId,
    String what,
    Future<void> Function() write,
  ) async {
    try {
      await write();
    } on Object catch (error, stackTrace) {
      _log.error(
        'Could not $what the queued op; it is held until its lease runs out',
        error: error,
        stackTrace: stackTrace,
        context: {'entryId': entryId},
      );
    }
  }

  void _report(String entryId, SyncOperation op, SyncDelivery delivery) {
    final context = _context(entryId, op);
    switch (delivery) {
      case SyncDelivered():
        _log.debug('Delivered queued op', context: context);
      case SyncNotClaimed():
        break;
      case SyncParked(:final error):
        _log.warn(
          'The server refused a queued op; parked for a retry or discard by '
          'hand',
          error: error,
          context: context,
        );
      case SyncFailed(:final failure, :final error):
        _log.warn(
          'Queued op not delivered (${failure.name}); '
          '${failure.counted ? 'counted' : 'handed back'}',
          error: error,
          context: context,
        );
    }
  }

  static Map<String, dynamic> _context(String entryId, SyncOperation op) => {
    'entryId': entryId,
    'op': switch (op) {
      CreateHouseholdOperation() => CreateHouseholdOperation.type,
      CreateEventOperation() => CreateEventOperation.type,
      AddToCollectionOperation() => AddToCollectionOperation.type,
      UpdateCollectionOperation() => UpdateCollectionOperation.type,
      RemoveFromCollectionOperation() => RemoveFromCollectionOperation.type,
      AddCopyOperation() => AddCopyOperation.type,
      RemoveCopyOperation() => RemoveCopyOperation.type,
      SetCollectionSharingOperation() => SetCollectionSharingOperation.type,
      ExcludeGameOperation() => ExcludeGameOperation.type,
      RestoreExcludedGameOperation() => RestoreExcludedGameOperation.type,
    },
  };
}
