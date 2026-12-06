import 'package:models/domain.dart';

/// An op a collection write queued: its queue entry's id, and the op as it was
/// queued. The caller sends it at once with `SendQueuedOpNow.sendNow` (#45);
/// nothing wakes the drain on an enqueue.
typedef QueuedCollectionOp = ({String syncQueueId, SyncOperation operation});

/// What the server made of a copy an acknowledged add made here (#1134): the
/// copy's local id, and the id the server gave it.
///
/// A null `serverId` says the server's answer lists no copy that add made. An
/// entry add for a game the user already owns there makes none, and the one it
/// made may have been removed or taken back since: either way the local copy
/// stands for nothing.
typedef CopyMove = ({String localId, String? serverId});

/// Read-write repository for the current user's [GameCollection] entries.
///
/// All writes are applied locally first (optimistic) and a [SyncQueueEntry]
/// is created for each mutation. A caller that queues a change sends it at
/// once (#45): see `SendQueuedOpNow` in `package:interfaces/sync.dart`.
///
/// [GameCollection.isDirty] on a [GameCollection] signals a pending local
/// change.
/// `isLocalOnly` signals an entry not yet confirmed by the server.
///
/// ## Copies (#1134)
///
/// An entry holds copies, and [GameCollection.quantity] counts the ones the
/// user owns. This device caches the owned copies of its user's entries
/// ([watchCopies]), and may hold fewer than [GameCollection.quantity]: an entry
/// cached before copies were has none until a read brings them. So a write here
/// moves the quantity by one for each copy it adds or removes, and never
/// recounts it. An entry is removed with its last copy.
///
/// ## Current-user boundary
///
/// Implementations are scoped to a single user (the one passed at
/// construction). Every read and mutation method filters by that
/// user; another user's cached rows are invisible and unreachable
/// regardless of which id the caller supplies. [reconcileFromServer]
/// and [mergeFromServer] apply the same boundary to inbound server
/// responses: they throw [StateError] if a server entry's `userId` differs
/// from the repository's scoped user, so a misrouted or stale response
/// cannot inject another user's row.
///
/// ## Two server writers
///
/// [reconcileFromServer] **acknowledges** a queued mutation: the
/// server's answer to something this device sent, so it wins. And
/// [mergeFromServer] **merges** server state nobody on this device asked
/// for, such as a hydrate: it gives way to any row the sync queue still
/// owns. Choose by where the entry came from, not by what it looks
/// like.
///
/// Both take the entry with its copies, as one [CollectionEntrySnapshot], and
/// store them together: the server's copies take the place of every copy
/// cached for the entry. The snapshot holds every copy the user owns of it, so
/// an entry written from one has all its copies cached.
abstract class GameCollectionRepository {
  /// The most copies one entry can own at a time. The server counts owned
  /// copies only, so a removed one makes room (#1134).
  static const int maxCopies = 100;

  /// Returns all collection entries for the current user.
  Future<List<GameCollection>> getCollection();

  /// Returns the collection entry for [platformGameId] and [medium], or null.
  Future<GameCollection?> getCollectionEntry({
    required String platformGameId,
    required GameMedium medium,
  });

  /// The ids of the current user's entries the server has yet to confirm:
  /// every row with [GameCollection.isLocalOnly] set, removed ones included.
  ///
  /// The sync queue drain reads it to tell which adds still hold back the
  /// ops queued behind them (#121). Until the server confirms an entry, its
  /// add's acknowledgement can still change the id those ops name.
  Future<Set<String>> getLocalOnlyIds();

  /// Adds a game to the collection, with [quantity] copies of which nothing
  /// more is said. [addCopy] adds one copy with what is known about it.
  ///
  /// [quantity] must be `> 0`. Implementations should throw
  /// [ArgumentError] before opening the local transaction if it isn't,
  /// so the cache and the sync queue stay untouched on bad input.
  /// Use [removeFromCollection] to delete an entry rather than
  /// passing `quantity: 0`.
  ///
  /// The entry can't own more than [maxCopies] after the add.
  /// Implementations throw [CollectionCopyLimitExceeded] before the
  /// transaction for a [quantity] past it, and inside it, before writing
  /// anything, when the copies a live entry owns and [quantity] together would
  /// pass it (with `held` set to the copies it owns). The second check reads
  /// the live entry in the transaction, so a caller's own check against an
  /// earlier read can't let a total through.
  ///
  /// Writes the entry and its copies locally and queues what sends them, in
  /// one transaction. Returns the entry as written and every op it queued, in
  /// the order a drain sends them.
  ///
  /// ### What is queued
  ///
  /// - **A game the user doesn't own**, or one they removed: an
  ///   [AddToCollectionOperation], which makes one copy, under its `copyId`,
  ///   with any [rating] and [comment]; then one [AddCopyOperation] for each
  ///   further copy, under its own `clientRequestId`.
  /// - **A game they own**: an [UpdateCollectionOperation] first, if a [rating]
  ///   or [comment] came; then one [AddCopyOperation] for each copy. An entry
  ///   add for an owned game makes no copy on the server.
  ///
  /// Each copy is in the local collection at once, under the id its op holds.
  ///
  /// ### Re-adding a previously removed entry (resurrection)
  ///
  /// If a tombstoned row exists for the same
  /// `(userId, platformGameId, medium)` triplet — i.e. the user
  /// previously called [removeFromCollection] for this game and
  /// medium, or [removeCopy] for its last copy — implementations MUST
  /// resurrect that row rather than inserting a new one. The resurrection's
  /// per-field handling reflects a product decision: in BGE, removing a
  /// collection entry means "I don't own this anymore", not "I never played
  /// this." A user's relationship with a game — play history,
  /// opinions — survives an ownership-state toggle.
  ///
  /// Required behaviour:
  ///
  /// - **Lifecycle markers reset**: `deletedAt` cleared, `isDirty`
  ///   and `isLocalOnly` set to true, `updatedAt` touched. The row
  ///   re-enters the normal sync flow under its existing id.
  /// - **Copies replaced**: the new copies take the place of any the removed
  ///   entry still held, and `quantity` is [quantity]. A resurrection is a
  ///   fresh ownership declaration, NOT an addition to the prior copies —
  ///   contrast the duplicate-triplet-on-live-row case, which adds.
  /// - **`rating` and `comment`**: same null-handling semantic as
  ///   [updateCollectionEntry] — `null`/omitted means
  ///   leave-unchanged, supplied value overwrites. The prior
  ///   rating and comment survive a remove + re-add if the caller
  ///   doesn't override them.
  /// - **`playCount`, `lastPlayed`, `playAgain`, `favorite`**:
  ///   PRESERVED across the resurrection. These are factual play
  ///   records and opinions about the game itself, not about the
  ///   current ownership entry. The resurrection write MUST NOT
  ///   touch these columns.
  ///
  /// If a "fresh-start" semantic is needed for a specific UI flow
  /// (e.g. an explicit "clear my history for this game" action),
  /// it should be added as a separate operation rather than
  /// changing the default add-after-remove behaviour.
  Future<({GameCollection entry, List<QueuedCollectionOp> queued})>
  addToCollection({
    required String platformGameId,
    required GameMedium medium,
    int quantity = 1,
    int? rating,
    String? comment,
  });

  /// Adds a copy to an entry the user owns (#1134), with what [draft] says
  /// about it.
  ///
  /// The copy is in the local collection at once, under the id the queued
  /// [AddCopyOperation] holds as its `clientRequestId`, and the entry's
  /// quantity rises by one.
  ///
  /// A [collectionId] whose entry has moved ([reconciledCollectionEntryId],
  /// #693) adds it to the entry where it went, as [updateCollectionEntry]
  /// does.
  ///
  /// Throws [CollectionCopyLimitExceeded] when the entry owns [maxCopies]
  /// already, and [CollectionEntryNotFound] for an id with no live entry for
  /// the current user and no move to one. Neither writes anything.
  Future<QueuedCollectionOp> addCopy({
    required String collectionId,
    CopyDraft draft = CopyDraft.empty,
  });

  /// Removes one copy from an entry (#1134): it was sold, given away or lost.
  ///
  /// [removedOn] is the day it left, as exactly as the user knows it. It is
  /// queued with the removal, so a removal made offline and sent days later
  /// still records it. Null records [today], for one leaving now, and the
  /// operation says that date was assumed
  /// ([RemoveCopyOperation.removedOnAssumed]), so it can be sent without it
  /// where the server refuses that day, as on a device whose clock runs fast.
  ///
  /// The copy is marked as being removed, not deleted, until the server
  /// confirms it. It leaves [watchCopies] at once, and the entry's quantity
  /// falls by one. Removing the last copy the entry owns removes the entry as
  /// [removeFromCollection] does, in the same transaction. The queued
  /// [RemoveCopyOperation] does not say which it was: the server works that
  /// out, and a replay or a discard reads it off the entry as it then stands.
  ///
  /// Returns null, with nothing written or queued, when the copy is already
  /// removed: it is marked, or its entry is removed, whether or not the copy
  /// is cached under it.
  ///
  /// A [collectionId] whose entry has moved ([reconciledCollectionEntryId],
  /// #693) removes the copy from the entry where it went.
  ///
  /// Throws [StateError], as [removeFromCollection] and
  /// [updateCollectionEntry] do for an entry, when the current user has no
  /// entry under [collectionId] and it has not moved, and when that entry is
  /// live and has no copy under [copyId] here. That is a copy never cached,
  /// one of another entry, or one whose removal the server has confirmed: like
  /// an entry's, its row is gone by then.
  Future<QueuedCollectionOp?> removeCopy({
    required String collectionId,
    required String copyId,
    PartialDate? removedOn,
    GameRemovalReason? reason,
  });

  /// Stores what the server has of [copy], which it has just answered an edit
  /// with (#1134), so the edit shows without waiting for a read of the entry.
  ///
  /// Writes over the values of the copy cached under that id, every one of
  /// them: its edition, condition, acquisition, value and note. Nothing is
  /// written for a copy that isn't cached under [collectionId], or for an
  /// entry that isn't this user's. The caller has the entry read again.
  ///
  /// The entry's own values aren't touched. An entry with changes still
  /// queued keeps the server's last copy of itself, for a discard to go back
  /// to (#548): when that copy lists this one, the same values are written
  /// into it, since the server has the edit. A copy it doesn't list is left
  /// out, for the read that follows.
  ///
  /// The server stamps the entry for the edit but answers only the copy. So
  /// the stamp of the server's that the entry holds, its own when it is
  /// clean or the one on that last copy, moves on to the earliest the server
  /// can have given the edit: a millisecond later. A read fetched before the
  /// edit is then older, and [mergeFromServer] doesn't let it take the edit
  /// back. A clean entry moves only when the copy is cached, and not when a
  /// discard left it with values the server never had: any read is stored
  /// over that.
  ///
  /// Where the copy stands on this device is left as it is: a removal of it
  /// that is queued here, whether it has been sent, its entry, and when it was
  /// recorded. A copy the server answers as removed is left for a read of its
  /// entry to take.
  ///
  /// A [collectionId] whose entry has moved ([reconciledCollectionEntryId],
  /// #693) writes to the copy where it went.
  Future<void> writeOwnedCopy(String collectionId, CollectionCopy copy);

  /// The local calendar day of `ClockService.nowUtc()`: the day a removal
  /// being made now is dated (#1134).
  ///
  /// The user's own day, not UTC's, which is already the next one in the
  /// evening west of UTC. Never throws, including after disposal: it reads only
  /// the clock.
  PartialDate today();

  /// The last calendar day that has begun anywhere on Earth: the day at UTC+14
  /// of `ClockService.nowUtc()` (#1134).
  ///
  /// The server refuses a copy's date past it and none before, so a form that
  /// checks a date checks it against this. It is the same day wherever the
  /// device is, and [today] is never past it. Never throws, including after
  /// disposal: it reads only the clock.
  PartialDate latestToday();

  /// Updates an existing collection entry.
  ///
  /// Only non-null fields are set, and the fields [clear] names are set to
  /// none (#679): for a nullable field, `null` means leave-unchanged, so
  /// clearing one is said separately. Enqueues [UpdateCollectionOperation].
  ///
  /// Implementations should throw [ArgumentError] before opening the
  /// transaction when nothing is set or cleared, since that update has nothing
  /// to send, and when a field is both set and cleared, since it can't be
  /// both.
  ///
  /// Returns the updated [GameCollection] and what it queued: the queue
  /// entry's id and the [UpdateCollectionOperation] itself. A caller that
  /// wants the edit sent at once passes them to `SendQueuedOpNow.sendNow`
  /// (#46), as it does for an add; otherwise the drain sends it.
  ///
  /// An [id] whose entry has moved ([reconciledCollectionEntryId], #693)
  /// updates the entry where it went, as the move is stored when this runs,
  /// so an edit sent on an add's local id just before its reconcile commits
  /// lands on the server's row. The result's entry and operation carry the
  /// id it went to. An id with no entry and no move throws [StateError].
  ///
  /// The quantity is not edited here: it counts copies, and each is added or
  /// removed on its own ([addCopy], [removeCopy], #1134).
  ///
  /// Play history (`playCount`, `lastPlayed`) is not editable here. The
  /// server owns it and rejects both fields on this update (#258), so
  /// it reaches the cache only from server data.
  Future<
    ({
      GameCollection entry,
      String syncQueueId,
      UpdateCollectionOperation operation,
    })
  >
  updateCollectionEntry({
    required String id,
    int? rating,
    bool? playAgain,
    bool? favorite,
    String? comment,
    Set<ClearableEntryField> clear = const {},
  });

  /// Removes an entry from the collection.
  ///
  /// One the server has yet to confirm is removed copy by copy instead,
  /// wherever it can be: a caller asks [removeUnconfirmedEntry] first (#1134).
  ///
  /// Marks the entry as deleted locally by setting its `deletedAt`
  /// timestamp (a *tombstone*) and enqueues a
  /// [RemoveFromCollectionOperation]. The tombstone is hidden from
  /// every read path — [getCollection], [getCollectionEntry],
  /// [watchCollection], [watchEntry] — but the row physically
  /// remains in the local cache until the server confirms the
  /// removal.
  ///
  /// Its copies are left as they are (#1134). A removed entry shows none
  /// ([watchCopies]), and a copy is marked as being removed only by a removal
  /// of its own ([removeCopy]). The tombstone keeps its copies and its
  /// quantity, for a discard of the removal to bring back.
  ///
  /// [reason] and [removedOn] say why and when every copy left. A null
  /// [removedOn] records [today], as [removeCopy]'s callers pass for one
  /// leaving now: the server would otherwise date the removal on the day it
  /// received it. The operation says that date was assumed
  /// ([RemoveFromCollectionOperation.removedOnAssumed]), so it can be sent
  /// without it where the server refuses that day, as for a copy added on
  /// another device since and dated later.
  ///
  /// ### Idempotence
  ///
  /// Calling on an already-tombstoned id is a silent no-op: no DB
  /// write, no second [RemoveFromCollectionOperation] enqueued, and the
  /// result is `null` since nothing was queued. (The original removal was
  /// already sent.)
  ///
  /// ### Result
  ///
  /// Otherwise the result is the queue entry's id and the
  /// [RemoveFromCollectionOperation] it holds, for a caller that sends it
  /// at once with `SendQueuedOpNow.sendNow` (#46).
  ///
  /// ### Physical purge
  ///
  /// The tombstone is physically deleted when the server confirms the
  /// removal: by [reconcileFromServer] when it replies with an entry
  /// whose `deletedAt` is non-null, or by [confirmRemoved]
  /// when it reports the removal already done. See [reconcileFromServer]
  /// for the full flow, including the resurrection-race carve-out.
  /// There is intentionally no `purge` method for callers: tombstone
  /// lifecycle is owned by the sync engine, so the only paths that
  /// remove rows are [removeFromCollection] (tombstone), and
  /// [reconcileFromServer] or [mergeFromServer] with a tombstoned
  /// server entry, or [confirmRemoved] (physical purge).
  ///
  /// ### Re-adding before purge
  ///
  /// A subsequent [addToCollection] for the same triplet resurrects
  /// the tombstone with the original row id intact and preserves
  /// play history — see [addToCollection]'s "Re-adding a previously
  /// removed entry" section for the per-field rules.
  ///
  /// ### An entry that moved
  ///
  /// An [id] whose entry has moved ([reconciledCollectionEntryId], #693)
  /// removes the entry where it went, as the move is stored when this runs,
  /// so a removal sent on an add's local id just before its reconcile
  /// commits removes the server's row. The operation carries the id it went
  /// to.
  ///
  /// ### Throws
  ///
  /// [StateError] if the id is not found for the current user (i.e.
  /// belongs to another user or was never cached), and has not moved.
  Future<({String syncQueueId, RemoveFromCollectionOperation operation})?>
  removeFromCollection(
    String id, {
    GameRemovalReason? reason,
    PartialDate? removedOn,
  });

  /// Removes an entry the server has yet to confirm
  /// ([GameCollection.isLocalOnly]) copy by copy (#1134): each copy it owns as
  /// [removeCopy] removes one, for the same [reason] and on the same day
  /// ([removedOn], or [today] for null, assumed as there), and the entry with
  /// them. Every write
  /// and every op lands in one transaction, or none does.
  ///
  /// The entry's own removal would go out behind its add, whatever that add is
  /// answered, and take every copy the server holds by then. Another device may
  /// have added the game meanwhile, and the add then makes no copy: the only
  /// one there is that device's. A copy's removal waits for the answer to the
  /// add that makes the copy, and takes that copy or nothing
  /// ([reconcileFromServer]). So the game can be back in the collection once
  /// they have synced, with the other device's copy, to be removed again. A
  /// copy deleted by mistake could not be brought back.
  ///
  /// Returns the ops it queued, one for each copy. Null, with nothing written
  /// or queued, where it is [removeFromCollection]'s to answer:
  ///
  /// - **The server has confirmed the entry.** It is read here, in the
  ///   transaction that writes, so an acknowledgement that landed in the moment
  ///   before counts. So does a move: an [id] whose entry has moved
  ///   ([reconciledCollectionEntryId], #693) is the entry where it went.
  /// - **The entry counts copies this device doesn't hold**, which nothing here
  ///   can name: one added before copies were, or brought back by a discard
  ///   ([discardQueuedOp]).
  /// - **It holds no owned copy**, which a live entry never should.
  /// - **It is removed already**, or is not there for the current user.
  Future<List<QueuedCollectionOp>?> removeUnconfirmedEntry(
    String id, {
    GameRemovalReason? reason,
    PartialDate? removedOn,
  });

  /// Reconciles a confirmed server response after a sync: [snapshot] is the
  /// entry as the server has it once it has applied the acknowledged op, with
  /// every copy the user owns of it (#1134).
  ///
  /// ### Current-user boundary
  ///
  /// Implementations MUST verify the entry's `userId` matches the
  /// repository's scoped user and throw [StateError] otherwise. A
  /// wrong/stale server response or a misrouted caller cannot
  /// silently inject another user's row into this user's cache.
  /// The check fires BEFORE any local write or sync-queue update,
  /// so a boundary violation leaves the cache and the queue
  /// completely untouched.
  ///
  /// ### Id reassignment + pending-op remap
  ///
  /// If a local row exists for the same
  /// `(userId, platformGameId, medium)` triplet under a different
  /// id than the server's (the server reassigned during sync),
  /// implementations MUST rewrite every pending sync-queue entry
  /// that references the old id to use the new id, BEFORE dropping
  /// the stale local row. Otherwise queued ops would later be sent to the
  /// server with an id the server doesn't know. The Drift implementation
  /// does this via `SyncQueueRepository.remapCollectionId`.
  ///
  /// The user's excluded games of the entry move to the new id in the same
  /// transaction, with the exclusions and restores queued for it (#493), so
  /// the user's excluded games still list them, kept out of the
  /// household's game pool, and their ops go out under the id the server
  /// knows. Where the user has one under the new id
  /// already, as a refresh stores the server's exclusion of an entry added
  /// on another device, that one is kept, with every op queued for the game
  /// over it, and the one under the old id goes.
  ///
  /// ### The copy an add made
  ///
  /// [copyMove] is given with the acknowledgement of an add that made a copy
  /// here: an entry add, or a copy add. It names that local copy and the id
  /// the server gave it.
  ///
  /// - **With a server id**, every removal still queued against the local copy
  ///   is rewritten to name the server's, so none reaches the server under an
  ///   id it doesn't know, and [reconciledCopyId] answers the move.
  /// - **With none**, the server made no such copy, or the user no longer owns
  ///   it there, so there is nothing for those removals to remove: they are
  ///   completed without being sent, and never take a copy another device
  ///   added.
  ///
  /// [confirmRemoved] takes one too, and settles it the same way.
  ///
  /// Either way the local copy is gone afterwards. The server's copy, if it
  /// made one, is in [snapshot].
  ///
  /// ### Tombstone confirmation (surgical physical purge)
  ///
  /// When the entry's `deletedAt` is non-null, the server is
  /// confirming a removal. Implementations MUST physically delete
  /// every tombstone and every server-confirmed live row for the
  /// matching triplet — the row whose id matches the server's,
  /// plus any older tombstones that may have accumulated. Their copies go
  /// with them.
  ///
  /// Implementations MUST NOT delete a local-only live row
  /// (`deletedAt == null && isLocalOnly == true`) even when the
  /// triplet matches. Such a row represents a user intent (a
  /// re-add after an earlier removal) that is still pending in the
  /// sync queue, and clobbering it would silently drop the user's
  /// most recent action. The race the carve-out defends against:
  ///
  /// 1. User adds entry, server confirms (live, isLocalOnly=false).
  /// 2. User removes → tombstone (deletedAt set, isLocalOnly=false),
  ///    RemoveOp queued.
  /// 3. RemoveOp completes — server has tombstoned the row.
  /// 4. User re-adds. The Drift implementation's `addToCollection`
  ///    resurrects the tombstone via its canonical-row lookup:
  ///    same id, `deletedAt` cleared, `isLocalOnly=true`, AddOp
  ///    queued.
  /// 5. The server's confirmation of the step-2 removal — which
  ///    has been in flight — finally arrives at
  ///    [reconcileFromServer]. Without the carve-out, the purge
  ///    would delete the resurrection along with everything else
  ///    for the triplet, silently dropping the user's pending
  ///    re-add intent.
  ///
  /// With the carve-out, the resurrection survives the purge and
  /// its pending AddOp continues through the queue under its
  /// (remapped, if necessary) id.
  ///
  /// No upsert of the server's entry happens in the tombstone branch —
  /// the rows the predicate matches are gone, the exclusion clause
  /// keeps the resurrection alive, and the row identity is owned
  /// by the queue from here on.
  ///
  /// ### An add still queued keeps the entry
  ///
  /// The server acquires a removed entry again when a copy is added to it,
  /// and an entry add acquires one too. So an add still queued for the entry
  /// (a copy add, or an entry add that creates) stands whoever removed it:
  /// another device, or this one before the game was added again (#1134). One
  /// that made its copy before the removal, its answer lost, acquires nothing
  /// again under its key. An entry add that found the entry owned made none
  /// and keeps no key, so it does. Nothing here tells either from one that
  /// never arrived. The entry is then not purged. The ops queued after the
  /// acknowledged one are replayed over the removed entry as below, and:
  ///
  /// - **when they leave it owned**, it is left live and `isLocalOnly`, under
  ///   the server's id, holding only the copies those ops make;
  /// - **when they leave it removed** (each added copy is removed again, or
  ///   the add is stuck before the acknowledged op), it is left removed,
  ///   dirty and `isLocalOnly`, with the copies being removed marked. The
  ///   entry is hidden, as any removed one, and its row waits for the add.
  ///
  /// Purging it instead would end the user's record on the game, and with it
  /// the cached game the add's answer is stored under, and would leave the
  /// add no title to be listed by.
  ///
  /// Such an entry may have no entry add queued. It ends with its adds: the
  /// acknowledgement of one stores it as the server has it, or purges it if
  /// the entry is removed again by then and no other add is queued; a
  /// discard of the last deletes it ([discardQueuedOp]). With no add queued
  /// at all, the entry is purged as above, whatever else is queued for it.
  ///
  /// A re-add the purge spares is stored the same way: as the removed entry
  /// with the ops queued after the acknowledged one over it. One standing
  /// under an id of its own (the game added again after an earlier purge)
  /// moves to the server's id with that, since its ops name that id by then
  /// ([reconciledCollectionEntryId] answers the move).
  ///
  /// When the op acknowledged is itself an add, and no other add is queued,
  /// a live row that add held is deleted too: the add landed, and the entry
  /// was removed again before it was answered or read back.
  ///
  /// ### An answer for an entry purged since
  ///
  /// An answer can arrive after its entry was removed and purged, and the
  /// game pruned from the cache with the user's last record on it. An answer
  /// that would store an entry with no cached game to store it under stores
  /// nothing, and still completes the op. That is:
  ///
  /// - **a second answer** to an op answered twice, arriving after the
  ///   purge;
  /// - **the first answer** to an op that outlived the purge because it
  ///   acquires nothing: an edit stuck before the removal and retried after
  ///   another device added the game again, or an add an earlier version
  ///   queued to raise a quantity.
  ///
  /// Where the server holds the entry, the next read brings it with its
  /// game: it changed there after the last read.
  ///
  /// ### Live-entry upsert, then replay
  ///
  /// When the entry's `deletedAt` is null, implementations upsert
  /// it with `isDirty: false, isLocalOnly: false`, and put the snapshot's
  /// copies in place of every copy cached for it. If a local row had a
  /// different id, that stale row is dropped (after the remap step above).
  ///
  /// The server's answer covers the acknowledged mutation, not the ones
  /// still queued for the entry (#429). So implementations then re-apply
  /// every op for the entry that is queued after the acknowledged one, in
  /// queue order, and leave the row `isDirty` while any op for it is not
  /// yet completed — pending, claimed or exhausted, before or after the
  /// acknowledged one. Without that, an edit queued behind the
  /// acknowledgement reads as reverted and synced, a queued removal
  /// brings the entry back, and an edit that later exhausts its retries
  /// is lost with nothing saying so.
  ///
  /// Only the ops that change the entry count, here and below. An exclusion
  /// of the entry from a household's game pool, or putting it back, waits
  /// in the entry's queue but changes nothing the entry holds (#493): it is
  /// neither replayed nor keeps the row dirty.
  ///
  /// Only later ops are replayed because the answer already reflects the
  /// acknowledged op: replaying an older op still outstanding would put
  /// back a value the newer change replaced. The cost is that the older
  /// op's edit stops showing even in fields the newer change didn't carry,
  /// though the row stays dirty. That is what the row shows for a stuck op
  /// (#190): the server's value, never the stuck edit re-applied. So the
  /// copy of a stuck copy add is not in the entry, and a copy whose removal
  /// is stuck is. A retry that lands restores the change through its own
  /// acknowledgement, and a discard drops it. When [completedSyncQueueId] is
  /// omitted, the acknowledged op's place is unknown and every outstanding
  /// op is replayed.
  ///
  /// Replay repeats what the local write did:
  ///
  /// - **An update** sets the fields it carries, then clears the ones it
  ///   names.
  /// - **An entry add** over a removed entry revives it with one copy, under
  ///   the id the op holds for it, in place of any the removed entry held.
  ///   Over a live entry it sets only the rating and comment it carries: the
  ///   server makes no copy for an entry add of a game the user owns.
  /// - **A copy add** puts its copy in the entry, under the op's key, unless
  ///   the entry holds it already: a copy under that key, or one that carries
  ///   it as its `clientRequestId` (#548). That is the copy the server made
  ///   on an attempt whose answer was lost, and it is not counted again. Over
  ///   a removed entry it revives the entry with that copy alone, as the
  ///   server does.
  /// - **A copy removal** marks its copy as being removed, and removes the
  ///   entry when that leaves it no owned copy. One naming a copy the entry
  ///   doesn't hold, or doesn't own any more, changes nothing.
  /// - **An entry removal** tombstones the entry, and leaves its copies and
  ///   its quantity as they are.
  ///
  /// The quantity is then the copies the entry owns. An add that revives an
  /// entry the replay tombstoned is one the server hasn't seen, so the row is
  /// left `isLocalOnly`, which keeps the tombstone purge above from deleting
  /// it when the removal is acknowledged.
  ///
  /// A server-driven pull must not come here; it goes through
  /// [mergeFromServer] (#259), which leaves alone all that a dirty or
  /// local-only row shows.
  ///
  /// ### Sync-queue closure
  ///
  /// If [completedSyncQueueId] is provided, the matching queue
  /// entry is marked completed in the same transaction. Either
  /// every write lands or none does — a failure in any step
  /// rolls back the whole reconciliation.
  ///
  /// [completedSyncQueueId] may be omitted when the caller cannot
  /// name the queue entry. A server-driven sync that did not
  /// originate from a local mutation, such as a full re-pull, uses
  /// [mergeFromServer] instead.
  Future<void> reconcileFromServer(
    CollectionEntrySnapshot snapshot, {
    String? completedSyncQueueId,
    CopyMove? copyMove,
  });

  /// Settles a removal the server reports as already done (#121), or an entry
  /// it reports as gone (#1134).
  ///
  /// A re-sent removal of an entry the server has already tombstoned gets a
  /// 404, and that answer carries no entry for [reconcileFromServer]. So this
  /// does the tombstone confirmation that method describes, from the local
  /// row [collectionId] names instead of a server copy: it purges every
  /// tombstone and every server-confirmed live row for that row's triplet,
  /// and keeps a local-only live row for the reason given there. That row
  /// is a re-add the queue has yet to send.
  ///
  /// A copy removal, and the entry's re-read after a copy op, answer the same
  /// 404 only for an entry that is gone altogether: its owner can still read
  /// one that is merely removed.
  ///
  /// An add still queued for the entry keeps it, as it does under a removed
  /// entry [reconcileFromServer] is given: the entry is left `isLocalOnly`,
  /// live with the copies the ops queued after [completedSyncQueueId] make
  /// when they leave it any, and removed otherwise. Where the entry was only
  /// removed, that add acquires it again. Where it is gone, the add is
  /// refused in its turn and waits to be discarded. Keeping the entry until
  /// then leaves that add a game to be listed under, and discarding it
  /// deletes the entry ([discardQueuedOp]).
  ///
  /// [completedSyncQueueId] is marked completed in the same transaction, so
  /// the purge and the completion land together or not at all. Completing
  /// the op alone would leave a dirty tombstone that [mergeFromServer]
  /// never writes over, hiding the entry for good.
  ///
  /// [copyMove] is given when the op is a copy add that landed before the
  /// entry went. It is settled in that transaction too, as
  /// [reconcileFromServer] settles one, so a removal never names the server's
  /// copy while the add that made it is still queued.
  ///
  /// With no local row under [collectionId], only the op is completed, and
  /// [copyMove] settled.
  Future<void> confirmRemoved(
    String collectionId, {
    required String completedSyncQueueId,
    CopyMove? copyMove,
  });

  /// Discards the queued collection op [syncQueueId] names, and undoes what
  /// it did to the local row (#190), at once and with no read of the server
  /// (#548).
  ///
  /// Only for an op that is stuck: the server refused it, or its retries ran
  /// out. The queue entry is deleted through
  /// `SyncQueueRepository.discardStuck` in the same transaction as the undo,
  /// so either both land or neither does, and an op that isn't stuck by
  /// then, such as one another tab retried, changes nothing.
  ///
  /// ### What the row goes back to
  ///
  /// A row with changes queued records the server's last copy of its entry,
  /// copies included: the row as its first change found it, then each answer
  /// that left ops queued ([reconcileFromServer]), and each read made since
  /// ([mergeFromServer]). The row is that copy with the ops still queued
  /// replayed over it, as [reconcileFromServer] replays them. So the discard
  /// deletes the op, with any that go with it (below), and replays the ops
  /// left over the copy again:
  ///
  /// - **None is left.** The row is the server's copy exactly: its values and
  ///   its copies, clean, with the server's `updatedAt`. That includes a
  ///   change the server made while the op waited. A copy that is a removed
  ///   entry, removed on another device or by a removal the server confirmed,
  ///   deletes the row. One under another id than the row's, for an add of a
  ///   game the server holds already, puts the server's entry in the row's
  ///   place, as [mergeFromServer] would.
  /// - **Some are left.** The row stays dirty, with what the replay leaves of
  ///   its values, its copies and their marks. It keeps the copy it recorded,
  ///   for the next discard or answer.
  /// - **Some are left for an entry the server has yet to see**, or holds
  ///   under another id. The replay starts from nothing, and an add among the
  ///   ops left makes the entry. When no op the row shows revives it, the row
  ///   is undone as it stands instead, as under "A row that recorded no copy"
  ///   below. A local-only row whose copy is a removed entry under its own id
  ///   replays over that copy, and stays local-only while an add still
  ///   queued holds it, even one the row does not show.
  ///
  /// ### Which ops the row shows
  ///
  /// What goes with the op is read off the stored row and the queue (#1134).
  /// No op records what it found when it was queued: the server may have
  /// held other copies by the time an acknowledgement replayed a removal,
  /// and the edits, removals and adds the user made after that must not go
  /// with it.
  ///
  /// The queue is read as the row shows it. An acknowledgement moves past an
  /// op queued before the one it answers ([reconcileFromServer]): the row
  /// then shows nothing of that op, though it is still queued. The copy the
  /// row records lists those ops, and the ones the first change to a clean
  /// row found queued. **The row shows** every other op queued for the entry,
  /// and only those are replayed. A copy is marked as being removed only by a
  /// removal of its own that the row shows.
  ///
  /// **An op the row does not show goes alone, whatever its kind**: nothing
  /// queued since assumed it. The case that matters is a removal the server
  /// refused, with the game added again since and that add acknowledged. The
  /// entry is back in the collection, the refused removal is still listed,
  /// and discarding it must leave what the user did to the entry since: a
  /// copy removed, a rating, a copy added, even a new removal of the entry.
  /// An entry add that was refused, with the entry removed and added again
  /// since, goes alone the same way. The rules below that take later ops are
  /// for an op the row shows. With no row left there is nothing to go by,
  /// and they apply as they stand. A clean row shows none of the ops queued
  /// for it, and a discard leaves it as it is.
  ///
  /// ### What goes with the op
  ///
  /// **An update** goes alone. Each field it set goes back to the server's
  /// value, or to the one an update still queued set.
  ///
  /// **A copy add** goes with the copy it made here and with any removal
  /// queued against that copy, which has nothing left to remove. Nothing else
  /// goes. An entry left owning nothing is left removed, as the removals
  /// still queued for its other copies will leave it. A copy the server made
  /// for the add, in an answer that was lost, stays when a read has recorded
  /// it since: the server holds it.
  ///
  /// **A copy removal** always goes alone. A game added again after one that
  /// took the last copy stands by its own add, whose answer stores whatever
  /// the server then holds. The copy is owned and counted again, unless
  /// another removal of it that the row shows is still queued, whose mark
  /// stays. An entry emptied since by the removal of its other copies comes
  /// back with this one. With an entry removal still queued, the entry stays
  /// removed, and holds the copy for that removal's discard to bring back.
  ///
  /// **An entry removal** the row shows goes with every op queued for the
  /// entry after it, which all assumed it, and the entry goes back to how it
  /// was before it: the server's copy, with the ops queued before the removal
  /// replayed. The copies a re-add replaced come back with it.
  ///
  /// One the row shows has left the entry removed, and a removed entry takes
  /// no op but an entry add. So the op queued right after it is an entry add,
  /// or nothing is queued after it and the entry is removed. A removal
  /// followed by anything else, or by nothing with its entry in the
  /// collection, goes alone. It was moved past, with one exception. The
  /// answer to an op queued before a moved-past removal, arriving after the
  /// ops queued since, replays the removal over them: the entry is removed
  /// again, with those ops queued right after the removal. They were made on
  /// the entry while it was in the collection, so they stand without the
  /// removal, and it goes alone here too. The entry is back at once, with
  /// what those ops did to it.
  ///
  /// **An entry add** the row shows depends on whether the server has seen
  /// its entry:
  ///
  /// - **It has** (the row isn't [GameCollection.isLocalOnly]: an op queued
  ///   after the add was acknowledged first, and found the entry live). The
  ///   add would change nothing there but a rating or comment, so it goes
  ///   alone, and the ops after it stand.
  /// - **It has not.** The add goes with every op queued after it, which name
  ///   an entry only it would create:
  ///   - **over a removal still queued that the row shows**, of the entry or
  ///     of a copy: the row goes back to that removal's tombstone, with the
  ///     copies the server holds under it;
  ///   - **over an entry add still queued that creates the entry** (the
  ///     discarded one was queued by an earlier version, to raise a
  ///     quantity): the entry stays that add's;
  ///   - **otherwise** it created the entry, or revived it from a removal the
  ///     server has confirmed: the row is deleted, unless a copy add queued
  ///     before it still holds the entry, which is then left removed. Where a
  ///     read has since recorded the game under another id, the server's
  ///     entry is left in the row's place.
  /// - **An add an earlier version queued over a live entry**, saying so: the
  ///   entry stays, and the ops after it go, as that version had it.
  ///
  /// The copies the ops discarded with it made here go with them.
  ///
  /// **The user's excluded games of the entry** (#493) wait in its queue but
  /// are not its ops: what the row shows, and which ops go with a discard,
  /// are read without the exclusions and restores queued for it. An entry
  /// add that creates the entry and goes with the ops after it takes the
  /// exclusions and restores queued after it too, which excluded an entry
  /// only it made. Each excluded game is then left as the ops still queued
  /// for it leave it over what the server last said of it, so an exclusion
  /// queued before the add stands. An add that goes alone leaves them all.
  ///
  /// ### An entry the server has yet to see
  ///
  /// **It is held by the adds queued for it.** When a discard leaves one
  /// with no add queued (a copy add or an entry add that creates), the row is
  /// deleted: nothing queued would make the server own it. An edit or a
  /// removal still queued for it stays queued, and settles without it. Its
  /// excluded games go with it (#493), with the exclusions and restores still
  /// queued for it: there is nothing of it left here to exclude.
  /// [removalMark] moves, so the next read is a full one: the server may hold
  /// the entry all the same, added on another device.
  ///
  /// The row is local-only afterwards as the replay leaves it: when an add
  /// still queued creates the entry, or revives it from a removal.
  ///
  /// ### A row that recorded no copy
  ///
  /// A row whose changes were queued before rows recorded the server's copy
  /// has none, until a read gives it one ([mergeFromServer]). A copy that
  /// can't be read, as one a later version wrote might be, counts as none.
  /// Nothing stored then says what the entry was:
  ///
  /// - **The ops are placed by the queue's history**: the ones queued before
  ///   the op delivered last for the entry were moved past by its
  ///   acknowledgement, and don't count as shown
  ///   (`SyncQueueRepository.lastDeliveredOpFor`). Every other op still
  ///   queued does.
  /// - **With no op delivered, or its record purged, every op still queued
  ///   counts as shown**, a moved-past one included. The entry removal's rule
  ///   above reads no history, so it mostly holds all the same: a moved-past
  ///   removal goes alone when the entry was edited, added to or removed
  ///   again since. Two shapes are left in which a moved-past op takes the
  ///   ops after it: an entry removal with an entry add still queued right
  ///   after it (the game added again after the server confirmed a later
  ///   removal), and a moved-past entry add.
  /// - **The op is undone on the row as it stands.** A copy it added goes,
  ///   and a mark or a tombstone it set is lifted, with the count to match.
  ///   The values an update set stay. Copies a re-add replaced are not
  ///   brought back: the entry lists none of them, and counts one, since a
  ///   live entry never counts none. A removal that goes alone from under ops
  ///   made on the entry leaves it removed.
  /// - **When nothing is left queued**, the row is left clean and older than
  ///   any copy the server holds, and [removalMark] moves: the next read is
  ///   of everything, and writes the server's copy over it. Until then the
  ///   row shows what the discarded op set.
  /// - **When an op is left queued**, the row stays dirty and keeps what the
  ///   discard left until its ops settle: an answer stores the server's copy,
  ///   and a discard goes back to the copy a read has recorded since.
  ///
  /// A completed or unknown entry changes nothing, and so does a payload
  /// that won't decode, beyond deleting the entry. Returns whether the entry
  /// was deleted. Throws [ArgumentError] for an op that changes no entry (a
  /// household, event, collection sharing or excluded game op, which their
  /// own repositories discard), and [StateError] while an op the discard
  /// would delete with it, an exclusion or a restore included, is being
  /// sent, both before any write. That send's acknowledgement would bring
  /// back what the discard undoes, so it waits for the send to settle.
  Future<bool> discardQueuedOp(String syncQueueId);

  /// The title of the game the entry [collectionId] names, or null for an
  /// id this user has no entry under (#190).
  ///
  /// For describing a queued op in words. Unlike the other reads it finds a
  /// removed entry too, since a queued removal names one. It returns only
  /// the title, so a removed entry still never reads as part of the
  /// collection.
  Future<String?> titleOf(String collectionId);

  /// A mark to pass to [mergeFromServer] (#121): it moves each time this
  /// repository confirms a removal, each time a [discardQueuedOp] deletes an
  /// entry the server may hold all the same (#1134) or settles a row that
  /// recorded no copy of the server's (#548), and each time an add gets stuck
  /// that a merge left an entry to ([mergeFromServer], #1134).
  ///
  /// A confirmation is the server's answer, to an op this device sent,
  /// that the entry is removed: [reconcileFromServer] with a tombstone,
  /// whatever the op, or [confirmRemoved]. A tombstone a hydrate merges is
  /// not one.
  ///
  /// Read it **before** requesting the entries a merge will write, and pass
  /// it with every [mergeFromServer] call they go into. A removal confirmed
  /// after this read may have been confirmed after the server answered, so
  /// those entries can still show it live.
  ///
  /// The mark lives in this instance, not the database, so a confirmation
  /// made through another instance over the same database, such as another
  /// browser tab's, doesn't move it. Nor does a discard through another
  /// instance. It writes the row back from the copy the row recorded, in the
  /// database both share, which leaves nothing for a read here to restore.
  /// One that had no copy to go by moves that instance's mark alone, and its
  /// next read is of everything.
  ///
  /// So a removal confirmed through another instance, such as another
  /// browser tab's send or drain, doesn't move this instance's mark. A
  /// hydrate this instance has in flight can then write the removed entry
  /// back, and it shows as live until the next hydrate reads the removal.
  /// #46 lets a user remove an entry and accepts this rather than
  /// persisting the mark.
  Future<int> removalMark();

  /// Merges server state that no local mutation asked for, such as a
  /// hydrate's page (#259).
  ///
  /// Each of [snapshots] is merged by the rules below, the entry and its
  /// copies together (#1134). The whole list lands in one transaction, so a
  /// watcher re-runs once for it rather than once per entry. An empty list
  /// writes nothing.
  ///
  /// ### The queue owns a dirty or local-only row
  ///
  /// When a local row for an entry's `(userId, platformGameId, medium)`
  /// triplet, or with its id, is `isDirty` or `isLocalOnly`, that entry
  /// **writes nothing the row shows**: neither values, flags nor copies.
  /// That row holds an edit, a removal or an add the sync queue has yet to
  /// send, and the server's copy predates it. The queued operation
  /// settles the row when the drain acknowledges it through
  /// [reconcileFromServer], or through [confirmRemoved] for a removal
  /// the server had already made. That covers three cases:
  ///
  /// - a dirty entry keeps its values and its copies, and stays dirty;
  /// - a local tombstone stays in place, rather than the entry coming
  ///   back from the server's still-live copy;
  /// - a local-only entry stays under its local id, even when the
  ///   server already holds the same game under another id. No queue
  ///   remap happens here; the drain's acknowledgement does that.
  ///
  /// A server tombstone over such a row purges nothing, by the same rule.
  ///
  /// The entry is kept as that row's record of the server's copy, though,
  /// for a discard to go back to with no read (#548). A tombstone is kept
  /// too, and each copy with its `clientRequestId`. It goes on the row with
  /// the entry's id, or else on the triplet's canonical row, in place of the
  /// copy recorded before, with that copy's list of the ops it superseded.
  /// Not when that row is clean: it is the server's copy itself. Not when the
  /// copy recorded is stamped later; an equal stamp records. Not for a live
  /// entry of a removal confirmed since [removalsSince], below. A copy that
  /// comes back as it is recorded writes nothing, and one recorded that won't
  /// decode is left as it is.
  ///
  /// One row is not left to the queue alone: the removed one kept for a stuck
  /// add, below.
  ///
  /// This is the rule #298 set for households' `cacheHousehold`.
  ///
  /// ### A newer clean copy is kept
  ///
  /// When a clean local row for the entry holds a copy the server
  /// stamped later than the entry's `updatedAt`, the entry also writes
  /// nothing: it is the older read. A hydrate page fetched before the
  /// drain acknowledged an edit is the case this covers. A clean row's
  /// stamp is the server's, so the two compare on one clock. After an
  /// online copy edit ([writeOwnedCopy]) it is the earliest the server can
  /// have stamped the edit, so a page fetched before that is older too. An
  /// equal
  /// stamp still writes, the copies included: that is how an entry cached
  /// before copies were gets its own.
  ///
  /// ### A removal confirmed after the read is kept
  ///
  /// A live entry also writes nothing when this repository has confirmed
  /// a removal of its triplet since [removalsSince], the [removalMark]
  /// read before the entries were requested. The server may have answered
  /// the read before it removed the entry, and the confirmation purged the
  /// rows the rules above compare against, so writing it would bring the
  /// entry back. A later read writes it, if the entry is live again by
  /// then. A server tombstone is applied as usual.
  ///
  /// The mark is required because any read can race a confirmation.
  ///
  /// ### A removed row kept for a stuck add takes the entry
  ///
  /// [reconcileFromServer] keeps a row the server confirmed removed while an
  /// add is still queued for it: removed, dirty and local-only, under the
  /// server's id (#1134). When that add is stuck, the row would hide the
  /// game for as long, though the entry may be owned again, added on
  /// another device.
  ///
  /// So a live entry whose triplet's only row is removed, local-only and
  /// under its id is written as [reconcileFromServer] writes one, with the
  /// ops still queued for it replayed, less the ones the copy the row
  /// recorded superseded (#548). The row stays dirty while any remain. A read
  /// made before the removal was confirmed is passed over, by
  /// [removalsSince], as above, and so is a server tombstone.
  ///
  /// While an add queued for the entry is still going to be sent, waiting its
  /// turn, out for delivery or failed with retries left, the row is the
  /// queue's alone, as any local-only row is, and the read writes nothing
  /// but its record of the server's copy, as above. The add's answer settles
  /// it. One that is stuck, or that waits behind one that is, is not going to
  /// be sent by itself. If the add gets stuck after such a read,
  /// [removalMark] moves, so that the next read is of everything and brings
  /// the entry, unchanged on the server or not.
  ///
  /// A row removed here, added again and removed again before any of that
  /// was sent matches too, once that add is stuck. The same replay over the
  /// server's entry leaves it as it is.
  ///
  /// ### Otherwise it is the reconcile without the queue step
  ///
  /// With no such row, a live entry is upserted clean with its copies in
  /// place of the cached ones, and a tombstone purges the triplet's rows,
  /// exactly as [reconcileFromServer] does. That includes the remap when a
  /// clean local row sits under a different id. No queue entry is closed, and
  /// no queued op is replayed.
  ///
  /// Throws [StateError] if any entry's `userId` is not this
  /// repository's user, before any write.
  Future<void> mergeFromServer(
    List<CollectionEntrySnapshot> snapshots, {
    required int removalsSince,
  });

  /// Watches the full collection, emitting on any change.
  Stream<List<GameCollection>> watchCollection();

  /// Watches the collection as list rows: each live entry with the
  /// title, subtitle, platform name and thumbnail of the platform game
  /// it names (#259).
  ///
  /// Every entry has those to show. Its platform game, and that
  /// platform game's game, are both enforced parents in the cache, so
  /// the join never drops a row.
  ///
  /// The thumbnail is resolved here, once: the platform game's own
  /// picture when it has one, otherwise the game's, each one's thumbnail
  /// before its full image (#709). The platform game first is the
  /// fallback [PlatformGame] states for all its overrides.
  ///
  /// Ordered by title, ignoring case, then by entry id, so entries with
  /// equal titles hold their places between emissions.
  ///
  /// Re-emits when the entries, their platform games or their games
  /// change, so a hydrate that refreshes a title reaches the list with
  /// nothing done by the screen. Tombstoned entries are left out, as in
  /// [watchCollection]; a tombstoned *game* is not, since the entry is
  /// still the user's. Closes, rather than errors, when the repository
  /// is disposed.
  Stream<List<GameCollectionListItem>> watchCollectionListItems();

  /// Watches one entry as a list row (#46): the entry with the title,
  /// subtitle, platform name and thumbnail [watchCollectionListItems]
  /// gives it, so a detail screen shows what the list showed.
  ///
  /// Emits null when there is no live entry for [id] for this user: it
  /// was never cached, it has been removed, or it is another user's.
  /// A screen holding the entry open learns of a removal made elsewhere
  /// from that null.
  ///
  /// Re-emits when the entry, its platform game or its game change.
  /// Closes, rather than errors, when the repository is disposed.
  Stream<GameCollectionListItem?> watchCollectionListItem(String id);

  /// The server id a triplet's entry moved to from [localId], or null if
  /// it has not moved — including when the server kept the local id, and
  /// when a reconcile rolled back.
  ///
  /// An entry moves when a live server copy of its triplet replaces the
  /// local row under a different id: usually the reconcile of an add made
  /// on this device, but also a merge from the server, a discard that goes
  /// back to the server's copy (#548), or a reconcile over a removed local
  /// row, whose id differs.
  ///
  /// For a screen that holds an entry by id when the id changes under it
  /// (#693): one open when the move commits, or one rebuilt on the old id
  /// afterwards. The local row is gone by then, so
  /// [watchCollectionListItem] on the local id emits null, as for an entry
  /// that was removed.
  ///
  /// The move is stored with the write that makes it, so it is found whichever
  /// repository made it, another tab's over the same storage included, and
  /// after a reload. This answers from the moves this repository last
  /// recorded or read: its own server writes, and, before
  /// [watchCollectionListItem] delivers a null for an id, that id's move.
  /// A subscriber to that stream that checks this on each null therefore
  /// sees a move on the emission that drops the local id. Asked before
  /// then, it may answer null for a move another repository made.
  /// [watchCollectionListItems] reads no moves.
  ///
  /// Never throws, including after disposal.
  String? reconciledCollectionEntryId(String localId);

  /// The id the server gave the copy this device added as [localId], or null
  /// if no acknowledgement through this repository has said (#1134).
  ///
  /// A copy added here is listed under the id its queued add holds until that
  /// add is acknowledged (the `copyMove` of [reconcileFromServer] or
  /// [confirmRemoved]). The server's
  /// copy then takes its place in [watchCopies] under its own id, and a screen
  /// holding the copy by its local id finds it again with this.
  ///
  /// Unlike an entry's move, a copy's is not stored: this answers only for
  /// the acknowledgements this repository has made since it was built, so
  /// another tab's, or one before a reload, reads null. A screen that finds
  /// null for a copy that left [watchCopies] treats the copy as gone.
  ///
  /// Never throws, including after disposal.
  String? reconciledCopyId(String localId);

  /// Watches a single entry. Emits null when removed.
  Stream<GameCollection?> watchEntry(String id);

  /// Watches this user's live entries on [platformGameIds]: the entries
  /// a game's detail screen shows as owned, one per medium per platform
  /// (#708).
  ///
  /// Emits the matching entries, none of them marked for removal and none
  /// another user's, in entry id order, as [watchCollectionListItems] orders
  /// one game's entries. An empty [platformGameIds] emits one empty list.
  ///
  /// Re-emits only when an entry on one of those platform games changes,
  /// is added or is removed. Watching [watchCollection] and filtering
  /// would wake the screen on every change to any entry.
  /// Closes, rather than errors, when the repository is disposed.
  Stream<List<GameCollection>> watchEntriesForPlatformGames(
    Set<String> platformGameIds,
  );

  /// Watches the copies of the entry [collectionId] that the user owns
  /// (#1134), oldest first and then by id, with any the server did not date
  /// last.
  ///
  /// A copy being removed is left out from the moment it is marked, so this
  /// shows what the user has left. It can hold fewer copies than the entry's
  /// quantity: see the class doc. Emits an empty list for an entry that is
  /// removed, unknown or another user's.
  ///
  /// Follows the entry when it moves ([reconciledCollectionEntryId], #693): a
  /// watch on an add's local id goes on with the server's entry, with no
  /// emission in between, and one opened on it afterwards finds it there.
  ///
  /// Re-emits only when those copies change. Closes, rather than errors, when
  /// the repository is disposed.
  Stream<List<CollectionCopy>> watchCopies(String collectionId);

  /// The currency the user last gave a copy's money in (#1134), as a default
  /// for the next amount, or null when no copy has any.
  ///
  /// It is the currency of the newest owned copy that has money, over all of
  /// this user's entries, and of its price paid where it also has a current
  /// value. Newest is by when the copy was recorded and then by id; a copy the
  /// server did not date is older than any. One added here and not sent yet
  /// counts.
  ///
  /// A copy being removed does not count, nor one of a removed entry: both are
  /// deleted once the server confirms, and the answer is the same before that
  /// as after.
  ///
  /// Only copies cached on this device are asked. The code is as the server
  /// gave it, which need not be one this client knows the decimals of.
  Future<String?> lastCopyCurrency();

  /// Whether a collection pass has completed for this user on this device,
  /// in this session or an earlier one (#771).
  ///
  /// Read when the user session's hydration starts, so a cold start can
  /// trust a cache an earlier session confirmed. It outlives a sign-out, as
  /// the cache does, and goes only when the cache's storage is wiped.
  /// Another user, or storage that has never synced, reads false.
  Future<bool> isRefreshConfirmed();

  /// Records that a collection pass has completed for this user (#771), at
  /// this repository's clock. A later record moves the time; there is one
  /// record per user.
  ///
  /// Written only after a pass that completed. A failed pass writes nothing.
  Future<void> recordRefreshConfirmed();
}

/// An add would take an entry past [GameCollectionRepository.maxCopies]
/// (#1134).
///
/// [requested] is the copies the call asked to add. [held] is the copies the
/// live entry already owned when the check ran inside the transaction, and `0`
/// when the request alone passed the limit (#676).
final class CollectionCopyLimitExceeded implements Exception {
  const CollectionCopyLimitExceeded({required this.requested, this.held = 0});

  final int requested;
  final int held;

  @override
  String toString() =>
      'CollectionCopyLimitExceeded: $requested copies with $held already '
      'owned pass the most one entry can own '
      '(${GameCollectionRepository.maxCopies})';
}

/// A copy can't be added to an entry the current user doesn't have (#1134): it
/// was removed, or was never theirs, and it hasn't moved.
///
/// No fault of the caller's, since an entry can go under an open sheet, and so
/// an [Exception]: a repository that was disposed throws a [StateError].
final class CollectionEntryNotFound implements Exception {
  const CollectionEntryNotFound(this.entryId);

  final String entryId;

  @override
  String toString() =>
      'CollectionEntryNotFound: the current user has no live collection entry '
      '$entryId';
}
