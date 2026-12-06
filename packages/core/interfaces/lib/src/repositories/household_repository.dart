import 'package:models/domain.dart';

/// What [HouseholdRepository.cacheHouseholdWithRoster] did with one
/// household from a server read (#268).
enum HouseholdRosterWrite {
  /// The household and its roster now match the server's.
  replaced,

  /// The household was written, but the roster was empty or did not
  /// include the current user, so it was only merged in: no cached member
  /// was removed.
  merged,

  /// The cached household is dirty or local-only, so neither it nor who
  /// is on its roster was written. Only the names of the members already
  /// cached were refreshed.
  held,
}

/// Read cache + cache-writer + create repository for [Household] data.
///
/// ## Scope: create + read-cache + cache-writer
///
/// [create] is the first user-initiated mutation (P4, #39): a signed-in
/// user creating a household they own. An edit of a household's name,
/// description or settings does not come through here: the caller sends
/// it to the server, and caches the server's answer with [cacheHousehold]
/// (#476). Invites go to the server the same way (#455), as do role changes
/// and removals (#480), whose answers land through [updateCachedMembers]
/// and [removeCachedMember]. Leaving (#479) and transferring ownership
/// (#478) go direct too, and their answers land through the same two.
/// Delete (#477) is still to come, and will go direct too.
///
/// The cache writers ([cacheHousehold], [cacheMember], [cacheMembers],
/// [updateCachedMembers], [removeCachedMember], [cacheHouseholdWithRoster])
/// and
/// [purgeHouseholdsAbsentFrom] are server-driven: they apply payloads the
/// server already auth-filtered, and are not user-facing mutations.
///
/// ## Removals made elsewhere (#268)
///
/// A household the current user left, was removed from, or saw deleted on
/// another device (or the web UI) leaves their list on the next hydrate,
/// by [purgeHouseholdsAbsentFrom]. A member removed from a household the
/// user is still in drops out of its roster on the next write of it, by
/// [cacheHouseholdWithRoster]. Between passes the read-side membership
/// gate below still trusts a cache the server may have moved past, so the
/// stale window now closes on the next hydrate rather than never. The
/// exception is a whole household for a user whose list does not fit one
/// page: nothing short of a single-page read licenses the purge.
///
/// This device's own membership changes go straight to the server (#122).
/// Their answers are written through [updateCachedMembers] and
/// [removeCachedMember]. A hydrate that read the roster before such a
/// change can write the old roster back after it. The caller therefore marks
/// the list stale and runs another pass (`refreshAfterMembershipChange`), and
/// that pass corrects it.
/// Nothing is queued, so there is no pending window to hold against the two
/// writers above.
///
/// ## A member's collection sharing (#493)
///
/// A member's collection sharing is the one member field this device changes
/// through the sync queue (`CollectionSharingRepository`). Every member write
/// here ([cacheMember], [cacheMembers], [updateCachedMembers],
/// [cacheHouseholdWithRoster]) writes it, and the member's `updatedAt`, over
/// the row of the same membership only where the server stamped that row no
/// later than the copy written. A copy stamped earlier is the older read: a
/// roster read before a sharing change landed, written after its answer,
/// would otherwise turn the switch back. The rest of the row is written as
/// before. The server stamps a member whenever its sharing changes, so the
/// two compare on one clock.
///
/// The stamps compare only within one membership. A row of the same user and
/// household under another member id, such as one made here for a
/// household's creator, takes the copy's sharing and stamp whatever they
/// are, as it takes the rest of the copy. So a copy of an earlier
/// membership is not refused by its stamp either.
///
/// ## Access boundary (members-only by default)
///
/// All read methods enforce a household-level visibility gate at the
/// repository layer: a caller who knows a household id they aren't
/// authorised to see gets a negative response rather than the cached
/// data. Specifically:
///
/// - [getHousehold] returns `null` for households the current user
///   isn't a member of, AND for households that have been tombstoned
///   (`deletedAt IS NOT NULL`), regardless of cache state.
/// - [getMembers] returns `const []` for the same two cases.
/// - [watchMembers] emits `const []` for the same two cases. The
///   gate is reactive — joining or being removed from the household,
///   or the household being tombstoned, automatically transitions
///   the stream's emissions.
/// - [getCurrentUserMember] returns `null` when the current user is
///   not a member; otherwise their own member row, even if the
///   household happens to be tombstoned (it's a private
///   self-introspection method, not a content-reveal method).
///
/// The cache writers ([cacheHousehold], [cacheMember], [cacheMembers],
/// [updateCachedMembers], [removeCachedMember]) are intentionally
/// user-agnostic — the server has
/// already done auth filtering on the response payload, and the local
/// cache may legitimately contain rows for households the current user
/// isn't a member of (populated by friend-graph queries, etc.). The boundary
/// enforcement happens at read time so the cache stays a faithful
/// local mirror of what the server sent.
///
/// ## Future: per-household visibility
///
/// A `Household.visibility` field is on the roadmap (public /
/// restricted / friends-of-household tiers). When that lands, the
/// member-list reads will check visibility before the membership
/// preflight, so non-members can browse a friend's household roster
/// when the household opts in. Until then, the conservative
/// members-only rule applies — matching the auth contract the
/// backend's `HouseholdsService` enforces today.
abstract class HouseholdRepository {
  /// Returns all households the current user is a member of, ordered by
  /// [Household.name] ascending (case-insensitively), oldest
  /// [Household.createdAt] first on a tie (#269).
  ///
  /// The order is part of the contract, not an implementation detail: the
  /// list screen renders it directly, and [watchHouseholds] must agree
  /// with it.
  ///
  /// Tombstoned households are excluded.
  Future<List<Household>> getHouseholds();

  /// Returns the [Household] with [id], or `null` if any of:
  ///
  /// - the household is not cached locally
  /// - the current user is not a member of it
  /// - the household has been tombstoned (`deletedAt IS NOT NULL`)
  ///
  /// The three cases are deliberately indistinguishable to the caller,
  /// preserving the membership boundary even for users who guess at
  /// household ids they shouldn't have.
  Future<Household?> getHousehold(String id);

  /// Returns all [HouseholdMember] entries for [householdId].
  ///
  /// Returns `const []` if any of:
  ///
  /// - the household has no member rows cached locally
  /// - the current user is not a member of [householdId] (no leaking
  ///   the roster to non-members, even if the rows happen to be in
  ///   the cache from a prior query)
  /// - [householdId] refers to a tombstoned household
  ///
  /// The three cases are deliberately indistinguishable to the caller.
  Future<List<HouseholdMember>> getMembers(String householdId);

  /// Returns the [HouseholdMember] record for the current user
  /// in [householdId], or `null` if not a member.
  ///
  /// Unlike [getHousehold] and [getMembers], this method does **not**
  /// gate on the household being live — a user querying their own
  /// member row in a recently-tombstoned household still gets it back.
  /// This is a self-introspection method, not a content-reveal method.
  Future<HouseholdMember?> getCurrentUserMember(String householdId);

  // ── Mutations (P4, #39) ──────────────────────────────────────────

  /// Creates a household owned by the current user.
  ///
  /// Optimistically writes the household locally with `isLocalOnly = true`
  /// and synthesizes the current user's `HouseholdOwner` member row — so
  /// the household appears in [getHouseholds] / [watchHouseholds]
  /// immediately (the read gate requires a member row) — then enqueues a
  /// `CreateHouseholdOperation`. The two writes plus the enqueue are one
  /// transaction: if the enqueue fails, the optimistic writes roll back.
  ///
  /// [language] is an IETF BCP 47 tag; [visibility] a `Private` | `Friends`
  /// enum name — both optional and forwarded verbatim on the enqueued op.
  ///
  /// This method does **not** contact the server. A coordinator sends the
  /// queued op and calls [reconcileCreatedHousehold] with the response.
  ///
  /// Returns the optimistic [Household] (client-assigned cuid2 id,
  /// `isDirty` / `isLocalOnly` both `true`) together with the
  /// `syncQueueId` of the enqueued `CreateHouseholdOperation`, which the
  /// coordinator threads into [reconcileCreatedHousehold] so the op is
  /// closed once the server confirms (otherwise the sync worker would
  /// re-create the household), and the `operation` itself as it was
  /// queued. A caller that sends it inline sends that `operation`, so the
  /// send carries every field a later drain's would (#121). Throws
  /// [ArgumentError] if [name] is blank.
  Future<
    ({
      Household household,
      String syncQueueId,
      CreateHouseholdOperation operation,
    })
  >
  create({
    required String name,
    String? description,
    String? image,
    String? language,
    String? visibility,
  });

  /// Reconciles a server-confirmed household against the optimistic row
  /// [create] wrote, correlated by [localId] (the client cuid2 the op
  /// carried — a household has no natural business key, so this id is the
  /// only handle tying the response to the optimistic row).
  ///
  /// The server assigns the canonical id (its create DTO has no id field).
  /// When [serverHousehold]'s id equals [localId], the optimistic row is
  /// acknowledged: it takes the server's values and both sync flags are
  /// cleared. This is the only write that clears them. When the ids differ,
  /// [serverHousehold] is written under the canonical id by the same rule
  /// as [cacheHousehold], the synthesized owner member row is migrated onto
  /// it, the stale optimistic household row is dropped, and the move is
  /// recorded for [reconciledHouseholdId]. When
  /// [completedSyncQueueId] is provided, that queue entry is marked
  /// completed in the **same transaction**; if any step throws, all of it
  /// rolls back.
  ///
  /// The synthesized owner member row keeps its client-generated id. The
  /// next server write of that membership replaces it, since member writes
  /// resolve on `(householdId, userId)` (#267), and nothing in the
  /// create-only flow reads it before then. The exception is
  /// a server membership row already cached under the canonical id (a
  /// hydrate ran first): that row is kept, and the synthesized row for the
  /// same user is dropped rather than re-pointed onto it.
  Future<void> reconcileCreatedHousehold(
    Household serverHousehold, {
    required String localId,
    String? completedSyncQueueId,
  });

  /// The canonical id [reconcileCreatedHousehold] moved [localId] onto, or
  /// null if it has not — including when the server kept the local id, and
  /// when a reconcile rolled back.
  ///
  /// For a screen that holds a household by id when the id changes under
  /// it (#306): one open during the reconcile, or one rebuilt on the local
  /// id afterwards. The optimistic row is gone by then, so the local id
  /// reads as a household that does not exist.
  ///
  /// The move is stored with the reconcile, so it is found whichever
  /// repository made it, another tab's over the same storage included, and
  /// after a reload (#442). This answers from the moves this repository
  /// last recorded or read: its own reconciles, and the moves it reads
  /// before delivering each [watchHouseholds] or [watchMembers] emission.
  /// A subscriber that checks this on every emission therefore sees a move
  /// on the emission that drops the local row or empties its roster. Asked
  /// before either stream has emitted, it may answer null for a move
  /// another repository made.
  ///
  /// Never throws, including after disposal.
  String? reconciledHouseholdId(String localId);

  /// Discards the queued household create [syncQueueId] names, and the
  /// optimistic household [create] wrote for it (#190).
  ///
  /// Only for a create that is stuck: the server refused it, or its retries
  /// ran out. The household is deleted with its member rows, and the queue
  /// entry with them through `SyncQueueRepository.discardStuck`, in one
  /// transaction, along with any game pool stored for it (#492); a create
  /// that isn't stuck by then, such as one another tab retried, changes
  /// nothing. Only a household still
  /// [Household.isLocalOnly] is deleted. If the server did make it, a lost
  /// answer being how the retries ran out, the next hydrate brings it back.
  ///
  /// A completed or unknown entry changes nothing. A payload that won't
  /// decode is deleted, with the local household it names where it is a
  /// household create ([CreateHouseholdOperation.localIdOf]), as one a newer
  /// build queued may be. Returns whether the entry was deleted. Throws
  /// [ArgumentError] for a collection or event op, before any write.
  Future<bool> discardQueuedOp(String syncQueueId);

  /// Upserts a [Household] from a server response. User-agnostic by
  /// design — the read-side boundary enforces visibility.
  ///
  /// The row is written with `isDirty` and `isLocalOnly` both `false`,
  /// whatever [household] carries: a server copy has no local sync state.
  /// An existing row with either flag set is left untouched, flags and
  /// values, tombstone included. It holds local changes the server has not
  /// accepted yet, and only the server's acknowledgement of them may
  /// overwrite it ([reconcileCreatedHousehold], for a create).
  ///
  /// A [household] with null [Household.settings] leaves the cached
  /// settings as they are: the server's create answer carries none, and
  /// neither does an older server. [cacheHouseholdWithRoster] and
  /// [reconcileCreatedHousehold] write settings by the same rule (#476).
  Future<void> cacheHousehold(Household household);

  /// Upserts a [HouseholdMember] from a server response. User-agnostic
  /// by design — the read-side boundary enforces visibility.
  ///
  /// Its collection sharing is written over the row of the same membership
  /// only where that row is stamped no later than [member], and over a row
  /// of another membership whatever its stamp (see the class doc), as by
  /// every member write here.
  Future<void> cacheMember(HouseholdMember member);

  /// Upserts a batch of members. Same user-agnostic semantics as
  /// [cacheMember].
  Future<void> cacheMembers(List<HouseholdMember> members);

  /// Writes each of [members] over the cached row for the same person in
  /// the same household, and adds no row, in one transaction. A member with
  /// no cached row is skipped. User-agnostic, like [cacheMember].
  ///
  /// Applies the server's answer to a role change (#480) or an ownership
  /// transfer (#478) sent from this device: the member whose role changed,
  /// or the new owner and the previous one. A row gone by the time the
  /// answer lands was taken out after the request went out, by that member
  /// leaving or a removal, and an upsert would put it back. Putting back
  /// the viewer's own row would bring back a household they have left.
  Future<void> updateCachedMembers(List<HouseholdMember> members);

  /// Deletes the cached member row for [userId] in [householdId], if there
  /// is one (#480). A row that is not cached is not an error.
  ///
  /// Applies the server's answer to a removal sent from this device. It
  /// does not look at the household's `isDirty` / `isLocalOnly` flags: they
  /// guard the household's own fields against a server copy, and this is
  /// the server's word about one member. User-agnostic, like [cacheMember].
  ///
  /// The game pool stored for [userId] in [householdId] goes with the row, in
  /// one transaction (#492): it was read as a member.
  Future<void> removeCachedMember(String householdId, String userId);

  /// Writes one household from a server read together with the roster
  /// that read embedded, and makes the cached roster match it (#268): a
  /// cached member whose user is not in [roster] is deleted and the rest
  /// are upserted as by [cacheMembers], in one transaction. A member the
  /// roster drops takes the game pool stored for them in this household with
  /// them (#492).
  ///
  /// This is how a member removed on another device leaves this one. It
  /// relies on the server reading each household and its roster together,
  /// which the household list does.
  ///
  /// Two cases write less, and the result says which:
  ///
  /// - A cached household that is `isDirty` or `isLocalOnly` is left
  ///   alone, roster included ([HouseholdRosterWrite.held]). The queue
  ///   owns it until the server acknowledges it, as for [cacheHousehold].
  ///   The one exception is the names of the members it already has, which
  ///   are refreshed from [roster] (#304): no one is added or removed.
  /// - A roster that is empty or leaves out the current user is not
  ///   trusted to say who left. The household is written and the roster
  ///   merged in, deleting no one ([HouseholdRosterWrite.merged]). Applied
  ///   as given it would delete the current user's own row, and the
  ///   household would vanish from their list.
  Future<HouseholdRosterWrite> cacheHouseholdWithRoster(
    Household household,
    List<HouseholdMember> roster,
  );

  /// The memberships [purgeHouseholdsAbsentFrom] could remove right now, as
  /// household id to the id of the current user's member row in it: every
  /// cached household the current user has a member row in, less any that
  /// are `isDirty` or `isLocalOnly` (#268).
  ///
  /// Read it **before** requesting the snapshot, and pass it to the purge.
  /// A membership that appeared after this read is one the snapshot could
  /// not have seen, and the purge leaves it alone. That covers a household
  /// created or confirmed by the server while the request was in flight,
  /// and one the user was removed from and added back to: the server gives
  /// a rejoined membership a new id. This reads the database, so a write
  /// from any repository over it counts, another browser tab's included.
  Future<Map<String, String>> purgeableMemberships();

  /// Removes the current user from each household in [purgeable] that
  /// [snapshotIds] does not name, in one transaction, and returns the ids
  /// it removed them from (#268).
  ///
  /// [snapshotIds] must be **one consistent read of every household** the
  /// server would return for the current user. For the household list that
  /// is a first page with `hasMore: false`; a walk across pages is not
  /// one, and absence from it proves nothing.
  ///
  /// [purgeable] is a [purgeableMemberships] read taken before the
  /// snapshot was requested. Nothing outside it is removed, and neither is
  /// a household whose membership has changed since: one edited, which the
  /// queue now owns, or one re-cached with a member row the read did not
  /// name.
  ///
  /// Only the member row [purgeable] names is deleted, because the snapshot
  /// speaks for the current user's memberships and nobody else's. The cache
  /// is shared by everyone who signs in to this server on this device, and
  /// another of them may still belong to the household. A household left
  /// with no member row at all is deleted with it: no read can reach it.
  /// The current user's stored game pool of each household goes with their
  /// membership, and every user's with a household deleted (#492).
  ///
  /// Rows are deleted, not tombstoned: the server has already spoken, and a
  /// tombstone is a local intent waiting for a server to settle it.
  Future<Set<String>> purgeHouseholdsAbsentFrom(
    Set<String> snapshotIds, {
    required Map<String, String> purgeable,
  });

  /// Watches all households the current user is a member of, in
  /// [getHouseholds]'s order. Tombstoned households are excluded. Emits a
  /// fresh list on every membership change or household upsert.
  Stream<List<Household>> watchHouseholds();

  /// Watches the member list for [householdId].
  ///
  /// Emits `const []` whenever any of the negative cases from
  /// [getMembers] holds (non-member, tombstoned household, empty
  /// roster). The gate is reactive: a join or leave automatically
  /// transitions the stream between empty and full-list emissions.
  Stream<List<HouseholdMember>> watchMembers(String householdId);
}
