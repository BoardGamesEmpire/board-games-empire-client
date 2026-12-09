import 'package:cuid2/cuid2.dart';
import 'package:drift/drift.dart';
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/household_game_pool_repository_impl.dart';
import 'package:drift_storage/src/repositories/queued_discard.dart';
import 'package:drift_storage/src/repositories/watch_disposal.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/services.dart';
import 'package:models/domain.dart';

/// Read cache + cache-writer implementation of [HouseholdRepository].
///
/// Scoped to a current user via `currentUserId` — a provider resolved
/// **lazily at call time** (#128), never at construction. The scope
/// installer registers this repository at boot-time server-scope
/// activation, which runs *before* sign-in; the user id is unknown then
/// and only becomes needed when a household action actually runs (all of
/// them sit behind the auth gate). The `Future`-returning reads resolve
/// the provider on every call. The `Stream`-returning `watch*` methods
/// resolve it once when the subscription begins — surfacing an
/// unauthenticated state as a *stream* error, not a synchronous throw —
/// and do not re-resolve if the authenticated user changes under a live
/// subscription. That is safe because the repository lives in the
/// per-user session scope (#135): every authentication transition pops
/// the scope, which disposes this repository ([WatchDisposal]), and disposal
/// **closes** every vended `watch*` stream — so a subscription can never
/// keep serving the previous user's rows. After disposal the
/// `Future`-returning methods throw [StateError], while `watch*` calls
/// return already-closed streams — the contract splits by return type so
/// a stream consumer never faces a synchronous throw. Every read path that
/// returns household data — list, single-by-id, watch, member list,
/// member watch — gates on the current user being a member of the
/// household in question AND on the household itself being live
/// (not tombstoned). A caller who passes an id for a household they
/// don't belong to, or for one that's been deleted, sees:
///
/// - `null` from [getHousehold]
/// - `const []` from [getMembers]
/// - a stream that emits `const []` from [watchMembers]
///
/// … regardless of whether the household and its members are present
/// in the local cache. This holds the household-level visibility
/// boundary at the read layer rather than trusting upstream callers
/// to only pass ids they obtained from [getHouseholds].
///
/// The cache writers (`cacheHousehold`, `cacheMember`, `cacheMembers`)
/// remain user-agnostic: the server has already done auth filtering
/// on the response payload, and the local cache may legitimately
/// contain rows for households the current user isn't a member of
/// (e.g. a household their friend belongs to, populated by a friend
/// graph query). The boundary enforcement happens at read time so
/// the cache stays a faithful local mirror of what the server sent.
///
/// ## Scope: create + cache-writers
///
/// [create] is the one user-initiated mutation (P4, #39): it writes an
/// optimistic household + a synthesized owner member row and enqueues a
/// `CreateHouseholdOperation`, all in a single transaction, then
/// [reconcileCreatedHousehold] applies the server's confirmed row. Every
/// other household mutation goes to the server directly, or will (#122), and
/// reaches this cache only as the server's answer. The "cache-writer"
/// methods ([cacheHousehold], [cacheMember], [cacheMembers],
/// [removeCachedMember], [cacheHouseholdWithRoster]) are server-driven
/// populators that accept payloads the server already auth-filtered.
///
/// The [Household.isDirty] / [Household.isLocalOnly] columns are set on
/// the optimistic [create] row and cleared by [reconcileCreatedHousehold]
/// once the server confirms; server-sourced cache-writer rows carry them
/// as `false`. [cacheHousehold] never overwrites a row carrying either
/// flag (#298): the sync queue owns that row until the server acknowledges
/// it. [cacheHouseholdWithRoster] and [purgeHouseholdsAbsentFrom] leave it
/// alone for the same reason, roster included, though the roster write
/// still refreshes the names of the members it has (#304).
///
/// ## Removals made elsewhere (#268)
///
/// The hydrate removes what the server no longer holds: a member through
/// [cacheHouseholdWithRoster], the current user's membership of a whole
/// household through [purgeHouseholdsAbsentFrom]. The purge's one race is
/// a membership that appeared while the snapshot it purges against was in
/// flight: a household created, confirmed, or left and rejoined. The purge
/// spares it by removing only the member rows a [purgeableMemberships] read
/// named before the request, matched by id, since the server gives a
/// rejoined membership a new one. That read is of the database, not of
/// anything this repository remembers, so it holds for any writer,
/// including a repository in another tab over the same storage.
///
/// A household's stored game pool is the reading user's own (#492), so it
/// goes where their membership does: [purgeHouseholdsAbsentFrom],
/// [removeCachedMember] and [cacheHouseholdWithRoster] delete that user's
/// copy with their member row. The purge and [discardQueuedOp] delete every
/// copy of a household before they delete it, and the tables' cascade covers
/// any other delete.
///
/// The viewer's excluded games (#493) are stored against their member row and
/// go with it by the table's cascade, wherever that row is deleted. The row
/// also holds a sharing change of theirs that waits for the server, which no
/// write here touches; reads show it on their own row only ([_mapMember]).
///
/// This device's own membership changes go straight to the server (#122).
/// Their answers are written through [cacheMember] and [removeCachedMember].
/// A hydrate that read the roster before such a change can write the old
/// roster back after it. The caller therefore marks the list stale and runs
/// another pass (`refreshAfterMembershipChange`), and that pass corrects it.
/// Nothing is queued, so there is no pending window to hold against the two
/// writers above (see [HouseholdRepository]).
///
/// A household's reach does not open these reads to non-members: they read
/// households through another user's profile (#540), and the gate here stays
/// members-only.
class HouseholdRepositoryImpl
    with WatchDisposal
    implements HouseholdRepository {
  /// [_syncQueue] MUST be backed by the same [_db] instance for [create]'s
  /// "one transaction" guarantee to hold: the enqueue runs inside
  /// `db.transaction(...)` and only joins that transaction when it writes to
  /// the same database. `UserSessionScopeInstaller` wires it this way — a
  /// `SyncQueueRepositoryImpl` over this scope's `ServerDatabase`. A
  /// [SyncQueueRepository] over a *different* database would silently commit
  /// the enqueue outside the transaction (optimistic rows and their queued op
  /// could then diverge on partial failure), and no test would catch it.
  HouseholdRepositoryImpl({
    required this._db,
    required this._currentUserId,
    required this._syncQueue,
    required this._clock,
  });

  final ServerDatabase _db;

  /// Resolves the current authenticated user id at call time (#128). The
  /// installer wires this to the live auth state; it throws if invoked
  /// while unauthenticated, which is a programmer error here (household
  /// actions are only reachable behind the auth gate).
  final String Function() _currentUserId;
  final SyncQueueRepository _syncQueue;

  /// Server-corrected time source (#12). Timestamps this repository
  /// produces ([create]'s fresh `createdAt` / `updatedAt`) come from
  /// [ClockService.nowUtc], never `DateTime.now()`, staying consistent
  /// with the sync-queue and collection timestamps against the same
  /// server.
  final ClockService _clock;

  /// Close-on-dispose machinery lives in the shared [WatchDisposal]
  /// mixin (#135, one fix surface with `SyncQueueRepositoryImpl`): the
  /// container calls [onDispose] when the user scope pops, because the
  /// mixin makes the repository `Disposable`; every public method opens
  /// with [checkNotDisposed], and both `watch*` methods route through
  /// [untilDisposed].
  @override
  String get disposedRepositoryName => 'HouseholdRepository';

  /// Local id → canonical id, for every household move this repository
  /// has recorded or read from `household_moves` ([reconciledHouseholdId],
  /// #442). Never shrinks: a move is never undone.
  final Map<String, String> _moves = {};

  @override
  Future<List<Household>> getHouseholds() async {
    checkNotDisposed();
    final rows = await _householdsQuery(_currentUserId()).get();
    return rows
        .map((r) => _mapHousehold(r.readTable(_db.householdsTable)))
        .toList();
  }

  @override
  Future<Household?> getHousehold(String householdId) async {
    checkNotDisposed();
    final query =
        _db.select(_db.householdsTable).join([
          innerJoin(
            _db.householdMembersTable,
            _db.householdMembersTable.householdId.equalsExp(
                  _db.householdsTable.id,
                ) &
                _db.householdMembersTable.userId.equals(_currentUserId()),
          ),
        ])..where(
          _db.householdsTable.id.equals(householdId) &
              _db.householdsTable.deletedAt.isNull(),
        );

    final row = await query.getSingleOrNull();
    return row == null
        ? null
        : _mapHousehold(row.readTable(_db.householdsTable));
  }

  @override
  Future<List<HouseholdMember>> getMembers(String householdId) async {
    checkNotDisposed();
    final userId = _currentUserId();
    final rows = await _membersQuery(householdId, userId).get();
    return rows
        .map((r) => _mapMember(r.readTable(_db.householdMembersTable), userId))
        .toList();
  }

  @override
  Future<HouseholdMember?> getCurrentUserMember(String householdId) async {
    checkNotDisposed();
    final userId = _currentUserId();
    final row =
        await (_db.select(_db.householdMembersTable)..where(
              (t) =>
                  t.householdId.equals(householdId) & t.userId.equals(userId),
            ))
            .getSingleOrNull();
    return row == null ? null : _mapMember(row, userId);
  }

  @override
  Future<void> cacheHousehold(Household household) async {
    checkNotDisposed();
    await _writeServerHousehold(household);
  }

  /// Upserts a server copy of a household, except over a row that is
  /// `isDirty` or `isLocalOnly`: that row is left alone, flags and values.
  /// The sync queue owns it until the server acknowledges the change, and
  /// only the acknowledgement clears it ([_acknowledgeHousehold]). A server
  /// tombstone over such a row is skipped too; the queued operation settles
  /// it when it drains.
  Future<void> _writeServerHousehold(Household household) {
    final row = _serverHouseholdCompanion(household);
    return _db
        .into(_db.householdsTable)
        .insert(
          row,
          onConflict: DoUpdate(
            (old) => _serverHouseholdUpdate(household, row, old),
            where: _serverMayWrite,
          ),
        );
  }

  /// Whether the sync queue owns [row]: it carries local changes the server
  /// has not acknowledged (#298). [_writeServerHousehold],
  /// [cacheHouseholdWithRoster] and [purgeHouseholdsAbsentFrom] leave it
  /// alone, roster included, save for the members' names; only the
  /// acknowledgement settles it.
  /// [cacheMember], [cacheMembers] and [removeCachedMember] do not check it:
  /// they apply the server's word about a member, and the flags guard the
  /// household's own fields (#122).
  static bool _isQueueOwned(HouseholdsTableData row) =>
      row.isDirty || row.isLocalOnly;

  /// [_isQueueOwned]'s negation, as a predicate over [t] in a query.
  static Expression<bool> _serverMayWrite($HouseholdsTableTable t) =>
      t.isDirty.equals(false) & t.isLocalOnly.equals(false);

  /// Writes the server's acknowledgement of a local change over the row it
  /// settles: the server's values, with both sync flags cleared. This is
  /// the only writer that clears them.
  Future<void> _acknowledgeHousehold(Household household) {
    final row = _serverHouseholdCompanion(household);
    return _db
        .into(_db.householdsTable)
        .insert(
          row,
          onConflict: DoUpdate(
            (old) => _serverHouseholdUpdate(household, row, old),
          ),
        );
  }

  /// A server copy never carries local sync state, whatever the model's
  /// flags say: a row a server write marked dirty or local-only would be
  /// one no later server write could refresh and no acknowledgement would
  /// clear.
  ///
  /// A household with no settings leaves the cached policy and game pool
  /// reach as they are. The create answer carries none, and neither does an
  /// older server, and neither means a setting was cleared (#476, #123).
  ///
  /// Reaches are held by wire name, and [Reach.unknown], which has none, as
  /// null (#123). The language id is written as it arrives. Its tag and name
  /// are written from [Household.language] when the answer carries it, and
  /// null when it carries neither: this is the row a new household gets. Over
  /// a stored row, [_serverHouseholdUpdate] keeps them where the answer names
  /// the language they belong to without the object.
  HouseholdsTableCompanion _serverHouseholdCompanion(Household household) {
    final settings = household.settings;
    final language = household.language;
    return HouseholdsTableCompanion.insert(
      id: household.id,
      name: household.name,
      description: Value(household.description),
      image: Value(household.image),
      memberInvitePolicy: settings == null
          ? const Value.absent()
          : Value(_encodePolicy(settings.memberInvitePolicy)),
      reach: Value(_encodeReach(household.reach)),
      gamePoolReach: settings == null
          ? const Value.absent()
          : Value(_encodeReach(settings.gamePoolReach)),
      languageTagId: Value(household.languageTagId),
      languageTag: Value(language?.tag),
      languageName: Value(language?.name),
      isDirty: const Value(false),
      isLocalOnly: const Value(false),
      deletedAt: Value(household.deletedAt),
      createdAt: household.createdAt,
      updatedAt: household.updatedAt,
    );
  }

  /// [row], the server's copy of [household], as it updates a stored row
  /// [old].
  ///
  /// An answer that names the household's language without the object, as an
  /// update's does, keeps the tag and name stored for that language, and
  /// drops them for any other: they would name a language the household no
  /// longer has (#123). The comparison reads [old] in the statement that
  /// writes it, so no write can come between them.
  Insertable<HouseholdsTableData> _serverHouseholdUpdate(
    Household household,
    HouseholdsTableCompanion row,
    $HouseholdsTableTable old,
  ) {
    final languageTagId = household.languageTagId;
    if (household.language != null || languageTagId == null) return row;
    final same = old.languageTagId.equals(languageTagId);
    return RawValuesInsertable({
      // A companion writes every present value, nulls included, either way.
      ...row.toColumns(false),
      old.languageTag.name: CaseWhenExpression(
        cases: [CaseWhen(same, then: old.languageTag)],
      ),
      old.languageName.name: CaseWhenExpression(
        cases: [CaseWhen(same, then: old.languageName)],
      ),
    });
  }

  @override
  Future<void> cacheMember(HouseholdMember member) async {
    checkNotDisposed();
    await _upsertMembers([member]);
  }

  @override
  Future<void> cacheMembers(List<HouseholdMember> members) async {
    checkNotDisposed();
    await _upsertMembers(members);
  }

  @override
  Future<void> updateCachedMembers(List<HouseholdMember> members) async {
    checkNotDisposed();
    // An update matches on the same `(householdId, userId)` pair the
    // upserts conflict on, so it replaces a synthesized owner row's id as
    // they do.
    await _db.batch((b) {
      for (final m in members) {
        _writeSharingIfNewer(b, m);
        b.update(
          _db.householdMembersTable,
          _memberToCompanion(m, withSharing: false),
          where: (t) =>
              t.householdId.equals(m.householdId) & t.userId.equals(m.userId),
        );
      }
    });
  }

  @override
  Future<void> removeCachedMember(String householdId, String userId) async {
    checkNotDisposed();
    await _db.transaction(() async {
      // The game pool [userId] read as a member goes with their membership
      // (#492).
      await deleteCachedGamePools(
        _db,
        (column) => column.equals(householdId),
        userId: userId,
      );
      await (_db.delete(_db.householdMembersTable)..where(
            (t) => t.householdId.equals(householdId) & t.userId.equals(userId),
          ))
          .go();
    });
  }

  Future<void> _upsertMembers(List<HouseholdMember> members) async {
    await _db.batch((b) {
      for (final m in members) {
        _writeSharingIfNewer(b, m);
        b.insert(
          _db.householdMembersTable,
          _memberToCompanion(m),
          onConflict: DoUpdate(
            (old) => _memberToCompanion(m, withSharing: false),
            target: _memberConflictTarget,
          ),
        );
      }
    });
  }

  /// Writes [m]'s collection sharing and stamp onto the row of the same
  /// membership, where the server stamped that row no later than [m] (#493).
  ///
  /// A sharing change's answer can land between a roster read and its write,
  /// and the roster then sends the value from before it: written, the switch
  /// would flip back. A row under another member id is not the server's copy
  /// of [m] (a row made here for a household's creator, or an earlier
  /// membership), so it takes [m]'s whatever it is stamped.
  ///
  /// Batched ahead of the write of the rest of the row, which may move the
  /// row to [m]'s id.
  void _writeSharingIfNewer(Batch b, HouseholdMember m) {
    final stamp = Variable<DateTime>(m.updatedAt);
    b.update(
      _db.householdMembersTable,
      HouseholdMembersTableCompanion(
        collectionSharing: Value(m.collectionSharing),
        updatedAt: Value(m.updatedAt),
      ),
      where: (t) =>
          t.householdId.equals(m.householdId) &
          t.userId.equals(m.userId) &
          (t.id.equals(m.id).not() |
              t.updatedAt.julianday.isSmallerOrEqual(stamp.julianday)),
    );
  }

  @override
  Future<HouseholdRosterWrite> cacheHouseholdWithRoster(
    Household household,
    List<HouseholdMember> roster,
  ) async {
    checkNotDisposed();
    return _db.transaction(() async {
      // Read here rather than left to [_writeServerHousehold]'s guarded
      // upsert: that guard spares the household row, and a queue-owned
      // household's roster has to be spared with it.
      final cached = await (_db.select(
        _db.householdsTable,
      )..where((t) => t.id.equals(household.id))).getSingleOrNull();
      if (cached != null && _isQueueOwned(cached)) {
        await _refreshMemberNames(household.id, roster);
        return HouseholdRosterWrite.held;
      }

      await _writeServerHousehold(household);
      final userId = _currentUserId();
      if (!roster.any((m) => m.userId == userId)) {
        await _upsertMembers(roster);
        return HouseholdRosterWrite.merged;
      }

      final listed = roster.map((m) => m.userId);
      // Each member the roster drops takes the game pool they read as a
      // member with them (#492). Only theirs: a copy of a user with no member
      // row here is not this roster's to judge.
      final dropped = _db.selectOnly(_db.householdMembersTable)
        ..addColumns([_db.householdMembersTable.userId])
        ..where(
          _db.householdMembersTable.householdId.equals(household.id) &
              _db.householdMembersTable.userId.isNotIn(listed),
        );
      await deleteCachedGamePools(
        _db,
        (column) => column.equals(household.id),
        users: (column) => column.isInQuery(dropped),
      );
      await (_db.delete(_db.householdMembersTable)..where(
            (t) =>
                t.householdId.equals(household.id) & t.userId.isNotIn(listed),
          ))
          .go();
      await _upsertMembers(roster);
      return HouseholdRosterWrite.replaced;
    });
  }

  /// Writes [roster]'s names onto the member rows [householdId] already
  /// has, adding and removing no one (#304). The queue owns who a held
  /// household's members are, not what they are called, so a pending edit
  /// does not leave the roster unnamed until it drains.
  Future<void> _refreshMemberNames(
    String householdId,
    List<HouseholdMember> roster,
  ) => _db.batch((b) {
    for (final m in roster) {
      b.update(
        _db.householdMembersTable,
        HouseholdMembersTableCompanion(
          username: Value(m.username),
          displayName: Value(m.displayName),
          avatarUrl: Value(m.avatarUrl),
        ),
        where: (t) =>
            t.householdId.equals(householdId) & t.userId.equals(m.userId),
      );
    }
  });

  @override
  Future<Map<String, String>> purgeableMemberships() async {
    checkNotDisposed();
    return _purgeableMemberships(_currentUserId());
  }

  @override
  Future<Set<String>> purgeHouseholdsAbsentFrom(
    Set<String> snapshotIds, {
    required Map<String, String> purgeable,
  }) async {
    checkNotDisposed();
    final userId = _currentUserId();
    return _db.transaction(() async {
      // Read again here: [purgeable] predates the snapshot. A household in
      // it may have been edited since, which hands it to the queue, or
      // re-cached with a member row the snapshot never saw.
      final current = await _purgeableMemberships(userId);
      final purged = {
        for (final MapEntry(key: householdId, value: memberId)
            in current.entries)
          if (purgeable[householdId] == memberId &&
              !snapshotIds.contains(householdId))
            householdId: memberId,
      };
      if (purged.isEmpty) return const <String>{};

      // The current user's game pools go with their memberships (#492), and
      // every user's with a household deleted below.
      await deleteCachedGamePools(
        _db,
        (column) => column.isIn(purged.keys),
        userId: userId,
      );
      await (_db.delete(
        _db.householdMembersTable,
      )..where((t) => t.id.isIn(purged.values))).go();
      final stillHeld = _db.selectOnly(_db.householdMembersTable)
        ..addColumns([_db.householdMembersTable.householdId])
        ..where(_db.householdMembersTable.householdId.isIn(purged.keys));
      await deleteCachedGamePools(
        _db,
        (column) => column.isIn(purged.keys) & column.isNotInQuery(stillHeld),
      );
      await (_db.delete(_db.householdsTable)..where(
            (t) => t.id.isIn(purged.keys) & t.id.isNotInQuery(stillHeld),
          ))
          .go();
      return purged.keys.toSet();
    });
  }

  /// The households [userId] has a member row in that no server write is
  /// barred from ([_serverMayWrite]), each to the id of that row.
  Future<Map<String, String>> _purgeableMemberships(String userId) async {
    final query =
        _db.selectOnly(_db.householdsTable).join([
            innerJoin(
              _db.householdMembersTable,
              _db.householdMembersTable.householdId.equalsExp(
                    _db.householdsTable.id,
                  ) &
                  _db.householdMembersTable.userId.equals(userId),
              useColumns: false,
            ),
          ])
          ..addColumns([_db.householdsTable.id, _db.householdMembersTable.id])
          ..where(_serverMayWrite(_db.householdsTable));
    return {
      for (final row in await query.get())
        row.read(_db.householdsTable.id)!: row.read(
          _db.householdMembersTable.id,
        )!,
    };
  }

  // ── Mutations (P4, #39) ────────────────────────────────────────────────────

  @override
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
    Reach? reach,
  }) async {
    checkNotDisposed();
    // Validate BEFORE opening the transaction so the cache and the sync
    // queue stay untouched on bad input.
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError.value(name, 'name', 'must not be blank');
    }
    if (reach == Reach.unknown) {
      throw ArgumentError.value(reach, 'reach', 'has no name to send');
    }

    return _db.transaction(() async {
      final now = _clock.nowUtc();
      // cuid2 id — matches the backend's id format. The backend's create
      // DTO strips client ids before Prisma, so a different canonical id
      // comes back and [reconcileCreatedHousehold] migrates this row onto
      // it. This localId is the sole correlation handle for that reconcile
      // (a household has no natural business key).
      final localId = cuid();

      // Optimistic household row.
      await _db
          .into(_db.householdsTable)
          .insert(
            HouseholdsTableCompanion.insert(
              id: localId,
              name: trimmedName,
              description: Value(description),
              image: Value(image),
              // The server's default when the create names none, so the row
              // reads what the server will confirm.
              reach: Value((reach ?? Reach.private).toWire()),
              isDirty: const Value(true),
              isLocalOnly: const Value(true),
              createdAt: now,
              updatedAt: now,
            ),
          );

      // Synthesized owner member so the read gate surfaces the household
      // immediately. The server makes the creator a `HouseholdOwner` but
      // doesn't return the member row; this row's id is client-generated,
      // and the next server write of that membership replaces it (#267).
      await _db
          .into(_db.householdMembersTable)
          .insert(
            HouseholdMembersTableCompanion.insert(
              id: cuid(),
              userId: _currentUserId(),
              householdId: localId,
              roleName: Value(_encodeRole(HouseholdRole.householdOwner)),
              createdAt: now,
              updatedAt: now,
            ),
          );

      // Durable create op. If this throws, the writes above roll back.
      final operation = CreateHouseholdOperation(
        localId: localId,
        name: trimmedName,
        description: description,
        image: image,
        reach: reach,
      );
      final entry = await _syncQueue.enqueue(operation);

      final row = await (_db.select(
        _db.householdsTable,
      )..where((t) => t.id.equals(localId))).getSingle();
      return (
        household: _mapHousehold(row),
        syncQueueId: entry.id,
        operation: operation,
      );
    });
  }

  @override
  Future<void> reconcileCreatedHousehold(
    Household serverHousehold, {
    required String localId,
    String? completedSyncQueueId,
  }) async {
    checkNotDisposed();
    await _db.transaction(() async {
      // 1. Write the server-confirmed household. Done first so the members
      //    FK target exists before the re-point below (FK enforcement is
      //    on). When the server kept the local id, the optimistic row is
      //    the one being confirmed: acknowledge it. Otherwise the canonical
      //    row is a server copy like any other, written by the hydrate's
      //    rule, so a dirty one keeps its changes.
      if (localId == serverHousehold.id) {
        await _acknowledgeHousehold(serverHousehold);
      } else {
        await _writeServerHousehold(serverHousehold);
      }

      // 2. Server-assigned id path: migrate the synthesized owner member
      //    row(s) onto the canonical id, then drop the stale optimistic
      //    household row. The canonical id is not necessarily new here: a
      //    hydrate that ran first (#267) has already cached the server's
      //    membership rows under it, and re-pointing a user who has one
      //    would break the (householdId, userId) unique index. The
      //    server's row wins — it carries the real member id, while the
      //    synthesized one is provisional — so drop the local duplicate
      //    and re-point whatever remains.
      if (localId != serverHousehold.id) {
        final serverMemberUserIds = _db.selectOnly(_db.householdMembersTable)
          ..addColumns([_db.householdMembersTable.userId])
          ..where(
            _db.householdMembersTable.householdId.equals(serverHousehold.id),
          );
        await (_db.delete(_db.householdMembersTable)..where(
              (t) =>
                  t.householdId.equals(localId) &
                  t.userId.isInQuery(serverMemberUserIds),
            ))
            .go();
        await (_db.update(
          _db.householdMembersTable,
        )..where((t) => t.householdId.equals(localId))).write(
          HouseholdMembersTableCompanion(
            householdId: Value(serverHousehold.id),
          ),
        );
        await (_db.delete(
          _db.householdsTable,
        )..where((t) => t.id.equals(localId))).go();

        // Where it went, committed with the deletion so no reader finds
        // one without the other, in this tab or another (#442). A rollback
        // takes it too. A second reconcile of the same local id replaces it.
        await _db
            .into(_db.householdMovesTable)
            .insertOnConflictUpdate(
              HouseholdMovesTableCompanion.insert(
                localId: localId,
                serverId: serverHousehold.id,
              ),
            );
      }

      // 3. Close the queued op in the same transaction, if the caller
      //    knows which one it was.
      if (completedSyncQueueId != null) {
        await _syncQueue.markCompleted(completedSyncQueueId);
      }
    });
    // So a caller here can ask at once, without waiting on a household
    // emission to read the move back.
    if (localId != serverHousehold.id) _moves[localId] = serverHousehold.id;
  }

  @override
  String? reconciledHouseholdId(String localId) => _moves[localId];

  @override
  Future<bool> discardQueuedOp(String syncQueueId) async {
    checkNotDisposed();
    return _db.transaction(() async {
      final read = await readQueuedDiscard(
        _syncQueue,
        syncQueueId,
        owns: (op) => op is CreateHouseholdOperation,
        refusal:
            'names a collection or event op; their own repositories discard '
            'those',
      );
      if (read == null) return false;
      final (:entry, operation: op) = read;
      // A create a newer build queued, with a field this one can't read,
      // still names its local household, which nothing else would remove:
      // no read, purge or reconcile touches a local-only household. Anything
      // else that won't decode left nothing here to undo.
      final localId = switch (op) {
        CreateHouseholdOperation(:final localId) => localId,
        _ => CreateHouseholdOperation.localIdOf(entry.payload),
      };
      // Checked in the statement that deletes it: a create another tab
      // retried since may be on its way to the server.
      if (!await _syncQueue.discardStuck(entry.id)) return false;

      if (localId == null) return true;
      final localOnly = _db.selectOnly(_db.householdsTable)
        ..addColumns([_db.householdsTable.id])
        ..where(
          _db.householdsTable.id.equals(localId) &
              _db.householdsTable.isLocalOnly.equals(true),
        );
      // Any game pool read for it goes first (#492).
      await deleteCachedGamePools(
        _db,
        (column) => column.isInQuery(localOnly),
      );
      await (_db.delete(
        _db.householdMembersTable,
      )..where((t) => t.householdId.isInQuery(localOnly))).go();
      await (_db.delete(
        _db.householdsTable,
      )..where((t) => t.id.equals(localId) & t.isLocalOnly.equals(true))).go();
      return true;
    });
  }

  @override
  Stream<List<Household>> watchHouseholds() =>
      untilDisposed(_watchHouseholdsSource);

  Stream<List<Household>> _watchHouseholdsSource() async* {
    // Resolve inside the async* body: an unauthenticated [_currentUserId]
    // throw surfaces as a stream error the caller can observe (StreamBuilder,
    // handleError, bloc onError), not a synchronous throw at subscribe time.
    final userId = _currentUserId();
    yield* _householdsQuery(userId).watch().asyncMap((rows) async {
      await _readMoves();
      return rows
          .map((r) => _mapHousehold(r.readTable(_db.householdsTable)))
          .toList();
    });
  }

  /// Refreshes [_moves] from `household_moves`, between a households or
  /// roster read and the delivery of its rows (#442). Both, because a
  /// screen makes the move on whichever of the two hears of a reconcile
  /// first (#306).
  ///
  /// A subscriber that asks [reconciledHouseholdId] on an emission then
  /// finds every move the rows reflect, whichever repository or tab made
  /// it: a move commits with the deletion of its local row and the
  /// re-pointing of its roster, is never removed, and this read comes
  /// after the rows', so it sees at least what they saw.
  ///
  /// It can also see more. A reconcile that commits between the two reads
  /// delivers the local row with the move that deleted it, so a subscriber
  /// that follows the move must still take that row as the household. The
  /// reconcile's write brings the server's row on the next emission.
  Future<void> _readMoves() async {
    final moves = await awaitedOnDispose(
      _db.select(_db.householdMovesTable).get(),
    );
    for (final move in moves) {
      _moves[move.localId] = move.serverId;
    }
  }

  @override
  Stream<List<HouseholdMember>> watchMembers(String householdId) =>
      untilDisposed(() => _watchMembersSource(householdId));

  Stream<List<HouseholdMember>> _watchMembersSource(String householdId) async* {
    // See [_watchHouseholdsSource]: resolve inside the body so an
    // unauthenticated throw is delivered as a stream error, not
    // synchronously at subscribe.
    final userId = _currentUserId();
    yield* _membersQuery(householdId, userId).watch().asyncMap((rows) async {
      await _readMoves();
      return rows
          .map(
            (r) => _mapMember(r.readTable(_db.householdMembersTable), userId),
          )
          .toList();
    });
  }

  // ── Helpers ────────────────────────────────────────────────────────────────

  /// Joined selectable behind [getHouseholds] / [watchHouseholds]: the
  /// live (non-tombstoned) households that [userId] is a member of. The
  /// caller resolves [userId] (per-call for the future, once-at-subscribe
  /// for the stream) so the id is never read inside a synchronous query
  /// builder on a stream path.
  ///
  /// ## Order (#269)
  ///
  /// `name` ascending, compared lower-cased, with `createdAt` breaking a
  /// tie. Both readers share this selectable, so the list screen's stream
  /// cannot disagree with a one-shot read of the same rows.
  ///
  /// This had no `ORDER BY` at all until the list screen needed one, which
  /// left the rows in whatever order SQLite happened to return — stable in
  /// practice and free to change on any upsert. The tiebreak is
  /// deliberately **not** `id`: a household id is a client- or
  /// server-issued cuid2, so ordering on it is arbitrary order wearing
  /// determinism. `createdAt` is a key a person can reason about.
  ///
  /// `createdAt` is compared as an instant through `JULIANDAY`: as
  /// ISO-8601 text, `…00.345Z` sorts after `…00.345001Z` (#441).
  /// `JULIANDAY` resolves to the millisecond, so rowid breaks a tie
  /// within one. No household write replaces a row (each inserts or
  /// upserts), so a row keeps the rowid it arrived with.
  ///
  /// Lower-casing rather than `COLLATE NOCASE` is the same ASCII-only fold
  /// either way; this one is visible in the query drift builds.
  JoinedSelectStatement<HasResultSet, dynamic> _householdsQuery(String userId) {
    return _db.select(_db.householdsTable).join([
        innerJoin(
          _db.householdMembersTable,
          _db.householdMembersTable.householdId.equalsExp(
                _db.householdsTable.id,
              ) &
              _db.householdMembersTable.userId.equals(userId),
        ),
      ])
      ..where(_db.householdsTable.deletedAt.isNull())
      ..orderBy([
        OrderingTerm.asc(_db.householdsTable.name.lower()),
        OrderingTerm.asc(_db.householdsTable.createdAt.julianday),
        OrderingTerm.asc(_db.householdsTable.rowId),
      ]);
  }

  /// Common selectable for [getMembers] and [watchMembers]: returns
  /// the members of [householdId] iff (a) the household exists and
  /// is not tombstoned, AND (b) the current user is one of its
  /// members.
  ///
  /// Implementation uses two inner joins on the same
  /// `household_members` row:
  ///
  /// - One to `householdsTable` filtered by `deletedAt IS NULL`,
  ///   which fails the row if the household itself has been
  ///   tombstoned.
  /// - One to an alias `me` of `householdMembersTable` filtered by
  ///   the current user id, which fails the row if the current user
  ///   isn't a member. The
  ///   `household_members_household_user_unique_idx` unique index on
  ///   `(householdId, userId)` guarantees at most one `me` row per
  ///   household, so the self-join can't fan out duplicates.
  ///
  /// Both joins must match for any rows to come back, so the empty
  /// result correctly covers all three negative cases: deleted
  /// household, non-member, or genuinely empty household.
  JoinedSelectStatement<HasResultSet, dynamic> _membersQuery(
    String householdId,
    String userId,
  ) {
    final me = _db.alias(_db.householdMembersTable, 'me');
    return _db.select(_db.householdMembersTable).join([
      innerJoin(
        _db.householdsTable,
        _db.householdsTable.id.equalsExp(
              _db.householdMembersTable.householdId,
            ) &
            _db.householdsTable.deletedAt.isNull(),
      ),
      innerJoin(
        me,
        me.householdId.equalsExp(_db.householdMembersTable.householdId) &
            me.userId.equals(userId),
      ),
    ])..where(_db.householdMembersTable.householdId.equals(householdId));
  }

  // ── Mappers ────────────────────────────────────────────────────────────────

  Household _mapHousehold(HouseholdsTableData row) => Household(
    id: row.id,
    name: row.name,
    description: row.description,
    image: row.image,
    reach: _decodeReach(row.reach),
    languageTagId: row.languageTagId,
    language: switch ((row.languageTagId, row.languageTag, row.languageName)) {
      (final String id, final String tag, final String name) => LanguageTagRef(
        id: id,
        tag: tag,
        name: name,
      ),
      _ => null,
    },
    settings: switch (row.memberInvitePolicy) {
      null => null,
      final policy => HouseholdSettings(
        memberInvitePolicy: _decodePolicy(policy),
        gamePoolReach: _decodeReach(row.gamePoolReach),
      ),
    },
    isDirty: row.isDirty,
    isLocalOnly: row.isLocalOnly,
    deletedAt: row.deletedAt,
    createdAt: row.createdAt,
    updatedAt: row.updatedAt,
  );

  /// Maps [row] as [viewerId] reads it. A sharing change waiting on the
  /// viewer's own row shows as its value, waiting (#493). Another member's row
  /// reads what the server last said, whatever its own user changed on this
  /// device: that change is theirs to see.
  HouseholdMember _mapMember(
    HouseholdMembersTableData row,
    String viewerId,
  ) {
    final pending = row.userId == viewerId
        ? row.pendingCollectionSharing
        : null;
    return HouseholdMember(
      id: row.id,
      userId: row.userId,
      householdId: row.householdId,
      collectionSharing: pending ?? row.collectionSharing,
      collectionSharingWaiting: pending != null,
      role: _decodeRole(row.roleName),
      username: row.username,
      displayName: row.displayName,
      avatarUrl: row.avatarUrl,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
    );
  }

  /// The conflict target for member upserts: the `(householdId, userId)`
  /// unique index, **not** the primary key (#267).
  ///
  /// A member's primary key is its id, but a person's membership of a
  /// household is unique on `(householdId, userId)` — and the two ids for
  /// one membership legitimately differ. `create` synthesizes an owner row
  /// under a client-generated cuid2 and `reconcileCreatedHousehold` keeps
  /// that id deliberately (this upsert is what replaces it), so the
  /// server's row for the same membership arrives under a different id.
  /// Upserting on the primary key makes that a `UNIQUE` constraint failure
  /// instead of the update it should be, which would kill a hydrate on the
  /// ordinary create-then-sign-in-again path.
  List<Column<Object>> get _memberConflictTarget => [
    _db.householdMembersTable.householdId,
    _db.householdMembersTable.userId,
  ];

  /// The server's [m] as a member row. It leaves out
  /// `pendingCollectionSharing` and `excludedGamesReadAt`, the viewer's own
  /// state on this device (#493): an insert writes neither, so both start
  /// null, and an update or an upsert leaves both as they are, so a roster
  /// refresh keeps a waiting sharing change. No other member write here names
  /// them. Each updates a member row in place, and none deletes and re-inserts
  /// one, which would take its excluded games with it.
  ///
  /// Without [withSharing], it leaves out the collection sharing and the
  /// stamp too, for a write over a stored row: [_writeSharingIfNewer] writes
  /// those.
  HouseholdMembersTableCompanion _memberToCompanion(
    HouseholdMember m, {
    bool withSharing = true,
  }) {
    final row = HouseholdMembersTableCompanion.insert(
      id: m.id,
      userId: m.userId,
      householdId: m.householdId,
      collectionSharing: Value(m.collectionSharing),
      roleName: Value(_encodeRole(m.role)),
      // Written as they arrive, nulls included: a display name the server
      // stopped sending is cleared, not kept (#304).
      username: Value(m.username),
      displayName: Value(m.displayName),
      avatarUrl: Value(m.avatarUrl),
      createdAt: m.createdAt,
      updatedAt: m.updatedAt,
    );
    if (withSharing) return row;
    return row.copyWith(
      collectionSharing: const Value.absent(),
      updatedAt: const Value.absent(),
    );
  }

  /// Maps a persisted role-name string to a typed [HouseholdRole].
  /// Unknown server-defined names map to [HouseholdRole.unknown].
  static HouseholdRole? _decodeRole(String? value) {
    if (value == null) return null;
    return switch (value) {
      'HouseholdOwner' => HouseholdRole.householdOwner,
      'HouseholdAdmin' => HouseholdRole.householdAdmin,
      'HouseholdMember' => HouseholdRole.householdMember,
      'HouseholdGuest' => HouseholdRole.householdGuest,
      _ => HouseholdRole.unknown,
    };
  }

  /// Maps a typed [HouseholdRole] back to the persisted role-name string.
  /// [HouseholdRole.unknown] persists as `'Unknown'`; the originating
  /// custom role name from the server is not preserved through this
  /// bridge.
  static String? _encodeRole(HouseholdRole? role) {
    if (role == null) return null;
    return switch (role) {
      HouseholdRole.householdOwner => 'HouseholdOwner',
      HouseholdRole.householdAdmin => 'HouseholdAdmin',
      HouseholdRole.householdMember => 'HouseholdMember',
      HouseholdRole.householdGuest => 'HouseholdGuest',
      HouseholdRole.unknown => 'Unknown',
    };
  }

  /// Maps a persisted policy name to a typed [MemberInvitePolicy]. Any name
  /// this client does not know, `'Unknown'` included, maps to
  /// [MemberInvitePolicy.unknown].
  static MemberInvitePolicy _decodePolicy(String value) =>
      MemberInvitePolicy.fromWire(value);

  /// Maps a persisted reach name to a typed [Reach] (#123). Null, which no
  /// server read has written yet, and any name this client does not know map
  /// to [Reach.unknown].
  static Reach _decodeReach(String? value) =>
      value == null ? Reach.unknown : Reach.fromWire(value);

  /// Maps a typed [Reach] back to the persisted name (#123): its wire name,
  /// or null for [Reach.unknown], which has none.
  static String? _encodeReach(Reach reach) =>
      reach == Reach.unknown ? null : reach.toWire();

  /// Maps a typed [MemberInvitePolicy] back to the persisted policy name.
  /// [MemberInvitePolicy.unknown] persists as `'Unknown'`; the server's
  /// original name is not preserved through this bridge.
  static String _encodePolicy(MemberInvitePolicy policy) => switch (policy) {
    MemberInvitePolicy.unknown => 'Unknown',
    _ => policy.toWire(),
  };
}
