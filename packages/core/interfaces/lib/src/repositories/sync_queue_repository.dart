import 'package:models/domain.dart';

/// Manages the local sync queue for offline operations.
///
/// The sync engine reads from this repository, sends operations to the server,
/// and marks entries completed or failed. All writes go through here — no
/// component should write directly to the server without enqueuing first.
///
/// ## Per-user scoping (#147)
///
/// Implementations are constructed **per user session** and every method —
/// enqueue, reads, status transitions, maintenance, and
/// [remapCollectionId] — operates only on entries the session's user
/// enqueued. Entries belonging to other users of the same server are
/// invisible and untouchable through this interface: on a shared device a
/// departed user's queued offline writes lie dormant (intact, per the retention
/// rule from #98/#142) until that user signs back in, and a drain worker (#121)
/// operating through this interface can never push one user's writes under
/// another user's session. The scoping lives in the data model (a stamped,
/// filtered user id), not in consumer discipline; the method signatures are
/// deliberately unchanged.
abstract class SyncQueueRepository {
  /// Enqueues a new operation. Returns the created entry.
  Future<SyncQueueEntry> enqueue(SyncOperation operation);

  /// Returns every entry [claim] may take now, in `createdAt` order with
  /// rowid as a stable tiebreaker.
  ///
  /// That is every entry under [SyncQueueEntry.maxRetries] that is
  /// [SyncStatus.pending] or [SyncStatus.failed], or [SyncStatus.inProgress]
  /// with a claim older than [SyncQueueEntry.claimLease] (#430). [claim]
  /// takes only entries this lists, and the listing and [claim] share one
  /// row predicate, so a sender can't miss an entry it could take. [claim]
  /// also refuses a collection op while another op of its entry holds a
  /// live claim (#677), so a listed entry can still be refused. Listing an
  /// entry doesn't take it: a sender claims each one before sending it.
  Future<List<SyncQueueEntry>> getPendingEntries();

  /// Returns all of the current user's entries regardless of status.
  /// Useful for diagnostics. Other users' entries are never included
  /// (#147).
  Future<List<SyncQueueEntry>> getAllEntries();

  /// Returns every entry not yet completed, in queue order: pending, claimed
  /// and failed alike, whatever its retry count (#121).
  ///
  /// That is what [getPendingCount] counts, plus the exhausted entries a
  /// drain needs to see to hold an op back behind an add no pass will send.
  /// Unlike [getAllEntries] it leaves out completed history, which a drain
  /// keeps for about a day before it calls [purgeCompleted], so a drain that
  /// reads this on every pass reads only the work still open. A row whose
  /// status this build doesn't know is passed over, as [getPendingEntries]
  /// passes over it.
  Future<List<SyncQueueEntry>> getOutstandingEntries();

  /// Takes [id] for sending: marks it [SyncStatus.inProgress], stamps the
  /// attempt time, and returns whether this caller won it (#430).
  ///
  /// One conditional write, so of several senders racing for one entry —
  /// a drain and the inline household send, or two web tabs over one
  /// database — exactly one gets `true`. It succeeds only for an entry
  /// [getPendingEntries] would list: under [SyncQueueEntry.maxRetries],
  /// and pending, failed, or claimed longer than
  /// [SyncQueueEntry.claimLease] ago. An expired claim is how a sender
  /// that died mid-send gives the entry back.
  ///
  /// Returns `false` for an entry someone else holds, one that is
  /// completed or exhausted, and an id that doesn't exist or belongs to
  /// another user. Every sender must claim before sending.
  ///
  /// A collection op (an add, an update or a removal, of an entry or of one
  /// of its copies, or an exclusion or a restore of its game, #493) is also
  /// refused while another op of this user for the same collection entry
  /// holds a live claim: `inProgress` and claimed no longer than
  /// [SyncQueueEntry.claimLease] ago, at any retry count. Two ops of one
  /// entry sent together can reach the server out of order, so the later one
  /// waits and stays pending (#677). A collection sharing change waits the
  /// same way on another for the same household. A claim past its lease
  /// holds nothing back, and household and event creates have no entry and
  /// are never held. The check and the take run in one transaction, so it is
  /// atomic wherever a transaction is: native, and web's three durable
  /// storage modes (#430). It is not across tabs on `unsafeIndexedDb`, where
  /// each tab works on its own copy of the database, read when it opened,
  /// and writes it back over the others'. No tab sees another's claim, so no
  /// lock can make it atomic, the drain's Web Lock included. Where the
  /// browser has Web Locks, a second tab can't open the database on that
  /// mode at all, and shows as in use (#686); without them, two tabs open
  /// can deliver an op twice, send one entry's ops to the server out of
  /// order, and leave a row marked clean that disagrees with the server
  /// (#447, #686).
  ///
  /// The lease is judged by the device's own clock, not the
  /// server-corrected one: the senders sharing the queue share the device,
  /// and a skew correction must not shorten or stretch a claim.
  ///
  /// [payload], when given, must still be the entry's payload, or the claim
  /// fails and changes nothing. A sender working from an earlier read passes
  /// the payload it read, so an op rewritten since, as an add's
  /// acknowledgement rewrites the ops queued behind it (#429), is never sent
  /// as it was read (#121).
  Future<bool> claim(String id, {String? payload});

  /// Hands a claimed [id] back as [SyncStatus.pending] without counting a
  /// retry (#430).
  ///
  /// For an attempt the application never processed: no response, a
  /// timed-out or throttled request, a proxy's answer, or a refused session
  /// (#121). A failed attempt is [markFailed], and that includes a
  /// client-side fault and a send the server accepted whose local
  /// acknowledgement then failed: either can recur on every attempt, and an
  /// uncounted retry would never end. Only an [SyncStatus.inProgress] entry
  /// moves, so a late release can't reopen a completed entry or clear a
  /// failure. A silent no-op otherwise.
  ///
  /// Like [markFailed], it doesn't check whose claim it is: a sender whose
  /// lease expired and was retaken can hand back the other sender's claim.
  /// That sender's send then overlaps a new one, which the lease already
  /// accepts (#430).
  Future<void> release(String id);

  /// Marks [id] as [SyncStatus.completed].
  ///
  /// Today this only flips the `status` column — there is no separate
  /// `completedAt` timestamp or other completion metadata, despite
  /// historic notes that suggested otherwise. Implementations should
  /// be idempotent: calling on an id that's already completed (or no
  /// longer present) is a silent no-op.
  Future<void> markCompleted(String id);

  /// Marks [id] as [SyncStatus.failed], increments retry count, stores [error].
  ///
  /// A completed entry is left alone (#430): a sender whose lease expired
  /// can still be waiting on its request after another sender delivered
  /// the op, and its failure must not queue the op again, where a re-sent
  /// add or update would overwrite what the user changed since. Otherwise
  /// it doesn't check whose claim it is, so such a sender can still count
  /// a failure against an op someone else now holds.
  Future<void> markFailed(String id, {required String error});

  /// Parks [id] (#121): marks it [SyncStatus.failed], raises its retry count
  /// to [SyncQueueEntry.maxRetries], and stores [error].
  ///
  /// For an op the server refused as it stands, which no retry can change.
  /// One write leaves it exhausted, so [getPendingEntries] skips it and
  /// [claim] refuses it. Nothing drops it, though: it stays in
  /// [getAllEntries] and [getOutstandingOpsFor], and the rows it would have
  /// confirmed stay dirty until someone retries or discards it by hand
  /// (#190). A retry count already past the cap is kept, not lowered.
  ///
  /// A completed entry is left alone, as [markFailed] leaves it, and so is an
  /// id that doesn't exist or belongs to another user.
  Future<void> park(String id, {required String error});

  /// Deletes the completed entries last attempted more than [olderThan]
  /// ago, and returns how many (#190).
  ///
  /// A completed entry's last attempt is the claim that delivered it:
  /// [markCompleted] leaves the stamp alone. It is judged on the device
  /// clock that stamped it, as the claim lease is, so a stamp ahead of a
  /// clock that was set back is kept until the clock passes it. An entry
  /// completed without ever being claimed has no stamp and counts as old.
  ///
  /// Only completed entries go. A stuck one stays until someone retries or
  /// discards it, however old it is.
  ///
  /// The default, [Duration.zero], purges every completed entry up to now.
  /// Recent ones are worth keeping: a late acknowledgement of an op
  /// delivered twice still finds its place by the completed entry.
  Future<int> purgeCompleted({Duration olderThan = Duration.zero});

  /// Rewrites the payload of every entry not yet completed whose target
  /// collection id matches [oldCollectionId], replacing it with
  /// [newCollectionId].
  ///
  /// Used by `GameCollectionRepository.reconcileFromServer` when the
  /// server returns a canonical id different from the one the local
  /// row was created with: pending updates and removals, and adds and
  /// removals of copies (#1134), queued against the local-only id would
  /// otherwise be sent to the server with an id the server doesn't know.
  ///
  /// Affects:
  ///
  /// - [AddToCollectionOperation.localId] (informational on the op,
  ///   kept consistent so the serialized form doesn't lie about
  ///   which local row it created).
  /// - [UpdateCollectionOperation.collectionId] (the actual target).
  /// - [RemoveFromCollectionOperation.collectionId] (the actual
  ///   target).
  /// - [AddCopyOperation.collectionId] and
  ///   [RemoveCopyOperation.collectionId] (the entry of the copy). Neither
  ///   op's copy id changes: an add's is its idempotency key.
  /// - [ExcludeGameOperation.collectionEntryId] and
  ///   [RestoreExcludedGameOperation.collectionEntryId] (the entry excluded
  ///   from a household's game pool, or put back, #493). An exclusion keeps
  ///   its reason, and whether it sends one, as it was queued.
  ///
  /// Every other field of an op is kept as it was queued.
  ///
  /// Status filter: every entry not yet completed is touched — pending,
  /// failed, claimed and exhausted alike, the set
  /// [getOutstandingOpsFor] returns (#429). Each of them can still be
  /// sent: a claimed entry whose send fails is retried, and an exhausted
  /// one may be retried by hand. A retry must carry the id the server
  /// knows, and the entry's later acknowledgements must find the op under
  /// it; an op left on the old id would drop out of both. Rewriting a
  /// claimed entry doesn't change a request already on the wire, only
  /// what a retry sends. A `completed` entry is done and left alone.
  ///
  /// Returns the number of entries actually rewritten. A return
  /// value of 0 is normal and means no pending op referenced
  /// [oldCollectionId].
  Future<int> remapCollectionId({
    required String oldCollectionId,
    required String newCollectionId,
  });

  /// Rewrites every [RemoveCopyOperation] not yet completed that removes the
  /// copy [localId] of the collection entry [collectionId], to name
  /// [serverId] instead (#1134). Returns how many it rewrote.
  ///
  /// Used by `GameCollectionRepository.reconcileFromServer` when an add's
  /// acknowledgement says which copy the server made for a copy added here:
  /// a removal queued against the local copy would otherwise be sent with an
  /// id the server doesn't know.
  ///
  /// Only the copy id changes: the day the copy left, the reason and every
  /// other field stay as they were queued. No other op is touched. An
  /// [AddCopyOperation] keeps its key, which is how the server recognises a
  /// retry, and an [AddToCollectionOperation] its `copyId`.
  ///
  /// Every removal not yet completed is rewritten, whatever its status or
  /// retry count, as [remapCollectionId] rewrites every op, and for the same
  /// reason. [collectionId] is the id the ops name now, so after an entry
  /// moves this is called with the id it moved to. `0` is normal: no removal
  /// was queued against the copy.
  Future<int> remapCopyId({
    required String collectionId,
    required String localId,
    required String serverId,
  });

  /// Completes, without sending them, every [RemoveCopyOperation] not yet
  /// completed that removes the copy [copyId] of the collection entry
  /// [collectionId] (#1134). Returns how many it completed.
  ///
  /// For removals queued against a copy added here that the server turned
  /// out not to make, or that the user no longer owns there: there is nothing
  /// for them to remove, and the id they name is one the server never had.
  ///
  /// Each is left [SyncStatus.completed] with no attempt time, since none
  /// delivered it. [lastDeliveredOpFor] therefore ranks it behind every op
  /// that was sent, and [purgeCompleted] counts it as old.
  Future<int> completeCopyRemovals({
    required String collectionId,
    required String copyId,
  });

  /// Returns every queue entry not yet completed whose operation targets
  /// the collection entry [collectionId], in queue order (#429).
  ///
  /// "Not completed" is deliberate: pending, failed, claimed **and
  /// exhausted** entries are all returned. An exhausted entry is a change
  /// that never landed, and a claimed one may not land either, so
  /// `GameCollectionRepository.reconcileFromServer` uses this to keep a
  /// collection entry dirty, and to replay its later changes, while any
  /// remain.
  ///
  /// The target is [AddToCollectionOperation.localId], the `collectionId`
  /// of an [UpdateCollectionOperation], [RemoveFromCollectionOperation],
  /// [AddCopyOperation] or [RemoveCopyOperation], or the `collectionEntryId`
  /// of an [ExcludeGameOperation] or [RestoreExcludedGameOperation] (#493).
  /// Those last two change nothing the entry holds, so a caller that wants
  /// only the entry's own ops leaves them out (`changesEntry`). After a
  /// reassignment [remapCollectionId] has moved every one of them to the new
  /// id, so one id finds them all. Entries whose payload cannot be parsed
  /// are skipped.
  ///
  /// [including] names one more entry to return in its place, whatever its
  /// status, as long as it targets [collectionId]. An acknowledgement
  /// passes the op it acknowledges, so it can tell which outstanding ops
  /// were queued after it, even when an earlier delivery of the same op
  /// already completed it.
  Future<List<SyncQueueEntry>> getOutstandingOpsFor(
    String collectionId, {
    String? including,
  });

  /// Returns the completed entry targeting the collection entry
  /// [collectionId] that was delivered last, or null when the queue holds
  /// none (#190).
  ///
  /// A completed entry's last attempt is the claim that delivered it, so
  /// the latest is the last delivery, with the later in queue order
  /// winning a tie. `GameCollectionRepository` places against it the ops
  /// still queued for an entry whose row recorded no copy of the server's
  /// (#548), as the acknowledgement of that delivery placed them: the ones
  /// queued before it were moved past. [purgeCompleted] deletes completed
  /// entries, so one
  /// delivered before the last purge isn't found. The target is matched as
  /// [getOutstandingOpsFor] matches it, but only an op that changes the
  /// entry counts: an exclusion or a restore of it delivered later is passed
  /// over (#493), since what the server last said of the entry is the
  /// answer to the last op that changed it.
  Future<SyncQueueEntry?> lastDeliveredOpFor(String collectionId);

  /// Total count of outstanding sync work. Matches the same set
  /// [getPendingEntries] returns plus entries whose claim is live, i.e.
  /// entries under `SyncQueueEntry.maxRetries` in:
  ///
  /// - [SyncStatus.pending]
  /// - [SyncStatus.inProgress], live or expired (being sent, or waiting
  ///   for its lease to run out — not done either way)
  /// - [SyncStatus.failed] (retryable failures — the worker will pick
  ///   them up on its next cycle)
  ///
  /// Used for UI badge display. Implementations MUST keep this in
  /// lockstep with [getPendingEntries] / [watchPendingCount]: a
  /// change to the predicate in one requires a matching change in
  /// the others, otherwise the badge and the worker's pickup queue
  /// diverge.
  Future<int> getPendingCount();

  /// Stream emitting the pending count on any queue change. Same
  /// status-set semantics as [getPendingCount].
  Stream<int> watchPendingCount();

  // ── Recovering stuck ops (#190) ──────────────────────────────────────

  /// Emits every stuck entry, in queue order, on subscribe and on any queue
  /// change: every entry not yet completed that has reached
  /// [SyncQueueEntry.maxRetries], whether its retries ran out or it was
  /// [park]ed.
  ///
  /// The complement of [watchPendingCount] within the outstanding set:
  /// between them they cover what [getOutstandingEntries] returns, so an op
  /// is either still being worked on or waiting for someone to [retry] or
  /// [discard] it. Nothing else takes a stuck entry out of the queue.
  ///
  /// Closes, rather than errors, when the repository is disposed, as
  /// [watchPendingCount] does.
  Stream<List<SyncQueueEntry>> watchStuckEntries();

  /// Returns the entry [id] names, whatever its status, or null for an id
  /// that doesn't exist or belongs to another user.
  Future<SyncQueueEntry?> getEntry(String id);

  /// Puts a stuck entry back in the queue as if it were new: pending, with
  /// its retry count at 0 and no attempt time, so no cooldown applies.
  ///
  /// Its [SyncQueueEntry.lastError] is kept until the op is delivered. Only
  /// an entry [watchStuckEntries] would emit moves; returns whether [id] did.
  /// An entry someone already retried, a completed one, and an unknown id
  /// return false and change nothing.
  ///
  /// This only reopens the entry. Whoever calls it starts the send.
  Future<bool> retry(String id);

  /// Deletes the entry [id] names, unless it is completed. Returns whether
  /// it did.
  ///
  /// This undoes nothing the op did to local data. Discarding an op the user
  /// made goes through the repository that owns its rows, which calls this
  /// in the same transaction as the undo.
  ///
  /// A completed entry is left for [purgeCompleted]: a late acknowledgement
  /// of an op delivered twice still needs it to find its place.
  Future<bool> discard(String id);

  /// Deletes the entry [id] names only while it is stuck, as
  /// [watchStuckEntries] would emit it, and returns whether it did.
  ///
  /// The check and the delete are one statement, so an entry another tab
  /// [retry]d meanwhile, and that may be on its way to the server, is left
  /// alone. Like [discard] it undoes nothing; a repository discarding an op
  /// the user made calls this first, in the transaction that undoes the op,
  /// and undoes nothing when it returns false.
  Future<bool> discardStuck(String id);
}
