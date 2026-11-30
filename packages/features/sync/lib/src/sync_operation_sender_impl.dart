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
///   still queued behind it (#429). A removal the server reports as already
///   done is acknowledged with [GameCollectionRepository.confirmRemoved], and
///   one it refuses for a date the user never gave is sent again without it,
///   in the same attempt;
/// - a copy add or removal is acknowledged the same way, with the entry read
///   again after it (#1134): its own answer is the copy alone. The two
///   requests are one attempt, under one claim and judged once. A copy add
///   goes out keyed, so one whose re-read failed is replayed under its key.
///   A re-read that says the entry is gone is settled as a confirmed removal.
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
    BgeLogger? logger,
  }) : _log = logger ?? BgeLogger('bge.sync.sender');

  final SyncQueueRepository _queue;
  final HouseholdRepository _households;
  final HouseholdRemoteDataSource _householdRemote;
  final GameCollectionRepository _collection;
  final GameCollectionRemoteDataSource _collectionRemote;
  final EventRepository _events;
  final EventRemoteDataSource _eventRemote;
  final BgeLogger _log;

  /// The ids of the copies this session's copy adds were answered with
  /// (#1134). Each was made by its own add, so none is an entry add's.
  final Set<String> _madeByCopyAdds = {};

  @override
  Future<SyncDelivery> deliver(String entryId, SyncOperation operation) async {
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
          RemoveCopyOperation():
        // Read back as stored: an earlier add's acknowledgement may have
        // moved the op to the server's id since [operation] was queued
        // (#429), and the order is kept under the id it names now.
        // [deliverEntry] claims it only while it still holds what was read.
        final stored = await _queue.getEntry(entryId);
        if (stored == null) return _notClaimed(entryId, operation);
        if (await _heldBack(stored)) {
          _log.debug(
            'An earlier op for the same collection entry goes first; left '
            'for the drain',
            context: _context(entryId, operation),
          );
          return const SyncNotClaimed();
        }
        return deliverEntry(stored);
    }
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
    };
    _report(entryId, operation, delivery);
    return delivery;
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
    // Read before the request, so that a copy stored while it is out, with a
    // late answer to an earlier op, can still be the one it made.
    final Set<String> shown;
    try {
      shown = copyId == null ? const {} : await _shownCopies(op.localId);
    } on Object catch (error) {
      return _record(entryId, SyncFailed(SyncFailure.localFault, error));
    }
    final CollectionEntrySnapshot added;
    try {
      added = await _collectionRemote.addToCollection(
        platformGameId: op.platformGameId,
        // Throws FormatException for a medium this build doesn't know: a
        // payload that won't map, judged as a client fault below.
        medium: GameMedium.fromWire(op.medium),
        rating: op.rating,
        comment: op.comment,
      );
    } on Object catch (error) {
      return _failedRequest(entryId, error);
    }
    return _acknowledge(entryId, () async {
      // The entry moved while the request was out: another op of the same
      // game, queued under the server's id, was acknowledged meanwhile.
      final movedTo = _collection.reconciledCollectionEntryId(op.localId);
      await _collection.reconcileFromServer(
        added,
        completedSyncQueueId: entryId,
        copyMove: copyId == null
            ? null
            : (
                localId: copyId,
                serverId: _madeCopyId(
                  added,
                  others: {
                    ..._madeByCopyAdds,
                    ...shown,
                    if (movedTo != null) ...await _shownCopies(movedTo),
                  },
                ),
              ),
      );
      return const SyncDelivered();
    });
  }

  /// The ids of the copies the entry [collectionId] shows as owned. A copy the
  /// server has yet to see is among them under an id the server never gives.
  Future<Set<String>> _shownCopies(String collectionId) async => {
    for (final copy in await _collection.watchCopies(collectionId).first)
      copy.id,
  };

  /// The id of the copy an entry add made, when [answer] says which it is.
  ///
  /// It does when the entry owns exactly one copy, made by this request, and
  /// that is none of [others]: the copies the entry showed as owned before the
  /// add was sent, and the ones copy adds made. An add of a game the user
  /// already owns there makes none, and the answer lists the copies it found;
  /// with several listed, none can be told to be the add's. The server lists
  /// only the copies still owned, so an add over a removed entry answers the
  /// one it made, without those removed before it.
  ///
  /// **The dates tell a copy made from one found.** Every entry add stamps the
  /// entry's `lastUpdated` with the moment the server took it, whether or not
  /// it makes a copy, and a copy it makes is dated after that. So a copy dated
  /// before it was there already, such as one added on another device that
  /// this one has yet to read. Both dates are the server's, so this device's
  /// clock has no part in it. With either missing nothing is known.
  ///
  /// **[others] are the copies this device knows of.** Adding a game again
  /// clears the copies stored for its entry, so one shown by the time the add
  /// is sent came with another op's answer, or with a read made while the add
  /// was stuck, and the user may have kept it.
  ///
  /// A removal queued against the add's own copy must take neither. Where the
  /// copy is the add's after all, because an earlier attempt landed and its
  /// answer was lost, that removal is completed unsent. The copy stays, shown,
  /// to be removed again, which a copy deleted by mistake could not be.
  static String? _madeCopyId(
    CollectionEntrySnapshot answer, {
    required Set<String> others,
  }) => switch ([
    for (final copy in answer.copies)
      if (copy.isOwned) copy,
  ]) {
    [CollectionCopy(:final id, :final createdAt?)]
        when !others.contains(id) && _madeBy(answer.entry, createdAt) =>
      id,
    _ => null,
  };

  /// Whether [createdAt] is no earlier than the request [entry] answers.
  static bool _madeBy(GameCollection entry, DateTime createdAt) {
    final taken = entry.lastUpdated;
    return taken != null && !createdAt.isBefore(taken);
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
    _madeByCopyAdds.add(added.id);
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
      await _collectionRemote.removeCopy(
        op.collectionId,
        op.copyId,
        removedOn: op.removedOn,
        reason: op.reason,
      );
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
  /// repeated, since a household or event create and a copy add are keyed
  /// (#131, #499, #1134) and every other collection write is an upsert, an
  /// absolute update or a removal.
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
    EventRemoteException(statusCode: final status?)
        when status >= 200 && status < 300 =>
      SyncFailed(SyncFailure.localFault, error),
    GameCollectionRemoteException() => _judgeCollection(error),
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
    },
  };
}
