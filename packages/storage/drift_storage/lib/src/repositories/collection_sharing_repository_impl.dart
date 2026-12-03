import 'package:drift/drift.dart';
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/watch_disposal.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:interfaces/repositories.dart';
import 'package:interfaces/services.dart';
import 'package:models/domain.dart';

/// [CollectionSharingRepository] over the per-server database, for one user
/// (#493).
///
/// Every read and write goes through [_userId]'s own member row of the
/// household: a waiting sharing change is stored on it, and excluded games
/// against it, so a scope built for one user can't see or change another's.
/// Fixed at construction, as the other caches the user-session scope holds
/// are: a write that lands just before the scope pops belongs to the user it
/// was made for. The scope closes it ([WatchDisposal]): every vended stream
/// closes, and the methods that return a `Future` throw [StateError].
///
/// ## One transaction with the queue
///
/// [_syncQueue] must be backed by [_db] for each write's "one transaction"
/// to hold: the enqueue joins the transaction only when it writes to the same
/// database. `UserSessionScopeInstaller` wires the scope's own queue.
///
/// ## Later ops
///
/// A settle and a discard keep what a later op of the same thing did, by its
/// [SyncOperation.recordId]: a sharing change for the same household, or an
/// exclusion or restore of the same entry in the same household. The ops are
/// placed as the collection's acknowledgements place them, in queue order
/// against the op settled or discarded, which is listed whatever its status.
/// Every op not yet completed counts: queued, being sent, failed or parked.
/// When the op can't be placed, every outstanding op counts as later.
///
/// Where no later op is outstanding, the state goes back to what the server
/// last said with the last earlier outstanding op applied, so a discard in the
/// middle of several stuck ops leaves what the rest made it.
///
/// An excluded game's `excludedAt` doubles as what the server last said of
/// it: null while the server holds no exclusion of it. A settle records that
/// even where a later op is outstanding, and then applies the later ops over
/// what the server said, as a discard applies the earlier ones.
class CollectionSharingRepositoryImpl
    with WatchDisposal
    implements CollectionSharingRepository {
  CollectionSharingRepositoryImpl(
    this._db, {
    required this._userId,
    required this._syncQueue,
    required this._clock,
  });

  final ServerDatabase _db;
  final String _userId;
  final SyncQueueRepository _syncQueue;

  /// Stamps each read of the excluded games, server-corrected like every
  /// other time the cache keeps (#12).
  final ClockService _clock;

  @override
  String get disposedRepositoryName => 'CollectionSharingRepository';

  // ── Writes ──────────────────────────────────────────────────────────────

  @override
  Future<QueuedSharingOp> setCollectionSharing(
    String householdId, {
    required bool on,
  }) async {
    checkNotDisposed();
    return _db.transaction(() async {
      final member = await _writableMembership(householdId);
      await _writePending(member.id, on);
      return _enqueue(
        SetCollectionSharingOperation(
          householdId: householdId,
          collectionSharing: on,
        ),
      );
    });
  }

  @override
  Future<List<QueuedSharingOp>> excludeGames(
    String householdId,
    List<GameCollectionListItem> picked,
  ) async {
    checkNotDisposed();
    return _db.transaction(() async {
      final member = await _writableMembership(householdId);
      final queued = <QueuedSharingOp>[];
      final seen = <String>{};
      for (final item in picked) {
        final entryId = item.entry.id;
        if (!seen.add(entryId)) continue;
        final row = await _row(member.id, entryId);
        if (row != null &&
            _stateOf(row) != ExcludedGameState.waitingToRestore) {
          continue;
        }
        // A game being put back keeps its `excludedAt`, as the server still
        // holds it; a new one has none until the server excludes it.
        final excluded = HouseholdExcludedGamesTableCompanion(
          memberId: Value(member.id),
          householdId: Value(householdId),
          collectionEntryId: Value(entryId),
          gameId: Value(item.gameId),
          title: Value(item.title),
          thumbnail: Value(item.thumbnail),
          platformGameId: Value(item.entry.platformGameId),
          reason: const Value(null),
          state: Value(ExcludedGameState.waitingToExclude.name),
        );
        await _db
            .into(_db.householdExcludedGamesTable)
            .insert(excluded, onConflict: DoUpdate((_) => excluded));
        queued.add(
          await _enqueue(
            ExcludeGameOperation(
              householdId: householdId,
              collectionEntryId: entryId,
            ),
          ),
        );
      }
      return queued;
    });
  }

  @override
  Future<QueuedSharingOp> setExclusionReason(
    String householdId,
    String collectionEntryId,
    String? reason,
  ) async {
    checkNotDisposed();
    final trimmed = reason?.trim();
    final stored = trimmed == null || trimmed.isEmpty ? null : trimmed;
    return _db.transaction(() async {
      final member = await _writableMembership(householdId);
      await _excludedRow(member, collectionEntryId);
      await _writeRow(
        member.id,
        collectionEntryId,
        HouseholdExcludedGamesTableCompanion(
          reason: Value(stored),
          state: Value(ExcludedGameState.waitingToExclude.name),
        ),
      );
      return _enqueue(
        ExcludeGameOperation(
          householdId: householdId,
          collectionEntryId: collectionEntryId,
          sendsReason: true,
          reason: stored,
        ),
      );
    });
  }

  @override
  Future<QueuedSharingOp> restoreExcludedGame(
    String householdId,
    String collectionEntryId,
  ) async {
    checkNotDisposed();
    return _db.transaction(() async {
      final member = await _writableMembership(householdId);
      final row = await _excludedRow(member, collectionEntryId);
      // The restore is queued either way: an exclusion queued before it may
      // already be on its way.
      if (row.excludedAt == null) {
        await _deleteRow(member.id, collectionEntryId);
      } else {
        await _writeRow(
          member.id,
          collectionEntryId,
          HouseholdExcludedGamesTableCompanion(
            state: Value(ExcludedGameState.waitingToRestore.name),
          ),
        );
      }
      return _enqueue(
        RestoreExcludedGameOperation(
          householdId: householdId,
          collectionEntryId: collectionEntryId,
        ),
      );
    });
  }

  // ── Reads and the server's list ────────────────────────────────────────

  @override
  Stream<List<ExcludedGame>?> watchExcludedGames(String householdId) =>
      untilDisposed(
        () => _excludedGamesQuery(householdId)
            .watch()
            .map(_assemble)
            // Drift emits on every write to a table the query reads, roster
            // and collection writes included, equal or not.
            .distinct(
              (a, b) => a == null || b == null ? a == b : listEquals(a, b),
            ),
      );

  /// The viewer's member row of [householdId], joined to each of their
  /// excluded games there that is not being put back, and each game's cached
  /// collection entry and platform game for the platform's name: one
  /// statement, so one snapshot. No row means no member row; a member row
  /// with no read recorded means no whole read.
  JoinedSelectStatement<HasResultSet, dynamic> _excludedGamesQuery(
    String householdId,
  ) {
    final members = _db.householdMembersTable;
    final excluded = _db.householdExcludedGamesTable;
    final entries = _db.gameCollectionsTable;
    final platformGames = _db.platformGamesTable;
    return _db.select(members).join([
        leftOuterJoin(
          excluded,
          excluded.memberId.equalsExp(members.id) &
              excluded.state.isNotValue(
                ExcludedGameState.waitingToRestore.name,
              ),
        ),
        leftOuterJoin(
          entries,
          entries.id.equalsExp(excluded.collectionEntryId) &
              entries.userId.equals(_userId),
          useColumns: false,
        ),
        leftOuterJoin(
          platformGames,
          platformGames.id.equalsExp(entries.platformGameId),
          useColumns: false,
        ),
      ])
      ..addColumns([platformGames.platformName])
      ..where(
        members.householdId.equals(householdId) &
            members.userId.equals(_userId),
      )
      ..orderBy([
        // Waiting games first, as false sorts before true.
        OrderingTerm.asc(
          excluded.state.equals(ExcludedGameState.excluded.name),
        ),
        // Through JULIANDAY, as the queue's order is: ISO-8601 text sorts
        // wrongly within one millisecond.
        OrderingTerm(
          expression: excluded.excludedAt.julianday,
          mode: OrderingMode.desc,
          nulls: NullsOrder.last,
        ),
        OrderingTerm.asc(excluded.title.lower()),
        OrderingTerm.asc(excluded.collectionEntryId),
      ]);
  }

  /// The rows [_excludedGamesQuery] read, as the list to show: null for no
  /// member row, and for one with no whole read and nothing to show yet.
  ///
  /// Before the first whole read the list shows what this device knows: a
  /// game excluded here, waiting or since settled, shows at once, offline
  /// included. Only once nothing is left to show does no read read as null.
  List<ExcludedGame>? _assemble(List<TypedResult> rows) {
    if (rows.isEmpty) return null;
    final member = rows.first.readTable(_db.householdMembersTable);
    final games = [
      for (final row in rows)
        if (row.readTableOrNull(_db.householdExcludedGamesTable)
            case final game?)
          ExcludedGame(
            householdId: game.householdId,
            collectionEntryId: game.collectionEntryId,
            gameId: game.gameId,
            title: game.title,
            platformGameId: game.platformGameId,
            thumbnail: game.thumbnail,
            platformName: row.read(_db.platformGamesTable.platformName),
            reason: game.reason,
            excludedAt: game.excludedAt,
            state: _stateOf(game),
          ),
    ];
    if (member.excludedGamesReadAt == null && games.isEmpty) return null;
    return List.unmodifiable(games);
  }

  @override
  Future<void> cacheExcludedGames(
    String householdId,
    List<ExcludedGame> fresh,
  ) async {
    checkNotDisposed();
    await _db.transaction(() async {
      final member = await _membership(householdId);
      if (member == null) return;
      final listed = {for (final game in fresh) game.collectionEntryId};
      await (_db.delete(_db.householdExcludedGamesTable)..where(
            (t) =>
                t.memberId.equals(member.id) &
                t.state.equals(ExcludedGameState.excluded.name) &
                t.collectionEntryId.isNotIn(listed),
          ))
          .go();
      await _db.batch((b) {
        for (final game in fresh) {
          final row = _serverRow(member.id, householdId, game);
          b.insert(
            _db.householdExcludedGamesTable,
            row,
            onConflict:
                DoUpdate<
                  $HouseholdExcludedGamesTableTable,
                  HouseholdExcludedGamesTableData
                >(
                  (_) => row,
                  // A waiting row is the queue's until its op settles.
                  where: (old) =>
                      old.state.equals(ExcludedGameState.excluded.name),
                ),
          );
        }
      });
      await (_db.update(
        _db.householdMembersTable,
      )..where((t) => t.id.equals(member.id))).write(
        HouseholdMembersTableCompanion(
          excludedGamesReadAt: Value(_clock.nowUtc()),
        ),
      );
    });
  }

  // ── Settling ───────────────────────────────────────────────────────────

  @override
  Future<void> settleCollectionSharing(
    HouseholdMember member, {
    required String completedSyncQueueId,
  }) async {
    checkNotDisposed();
    // Checked before the transaction, so a misrouted answer changes nothing.
    if (member.userId != _userId) {
      throw ArgumentError.value(
        member.userId,
        'member.userId',
        'is not the user this repository writes for',
      );
    }
    final op = SetCollectionSharingOperation(
      householdId: member.householdId,
      collectionSharing: member.collectionSharing,
    );
    await _db.transaction(() async {
      final placed = await _placed(op, acknowledged: completedSyncQueueId);
      // The rest of the row is the roster's, which its next refresh writes.
      await (_db.update(_db.householdMembersTable)..where(
            (t) =>
                t.householdId.equals(member.householdId) &
                t.userId.equals(_userId),
          ))
          .write(
            HouseholdMembersTableCompanion(
              collectionSharing: Value(member.collectionSharing),
              updatedAt: Value(member.updatedAt),
              pendingCollectionSharing: placed.later.isEmpty
                  ? const Value(null)
                  : const Value.absent(),
            ),
          );
      await _syncQueue.markCompleted(completedSyncQueueId);
    });
  }

  @override
  Future<void> settleExcluded(
    ExcludedGame game, {
    required String completedSyncQueueId,
  }) async {
    checkNotDisposed();
    final op = ExcludeGameOperation(
      householdId: game.householdId,
      collectionEntryId: game.collectionEntryId,
    );
    await _db.transaction(() async {
      final placed = await _placed(op, acknowledged: completedSyncQueueId);
      final member = await _membership(game.householdId);
      if (member != null) {
        final entryId = game.collectionEntryId;
        final row = await _row(member.id, entryId);
        if (placed.later.isEmpty || row == null) {
          // The server's row. With a later op outstanding there is none only
          // where a restore deleted one the server didn't hold yet; stored,
          // the restore keeps it hidden below, so a refresh before the
          // restore lands doesn't bring the game back.
          final server = _serverRow(member.id, game.householdId, game);
          await _db
              .into(_db.householdExcludedGamesTable)
              .insert(server, onConflict: DoUpdate((_) => server));
        } else {
          await _writeRow(
            member.id,
            entryId,
            HouseholdExcludedGamesTableCompanion(
              excludedAt: Value(game.excludedAt),
            ),
          );
        }
        if (placed.later.isNotEmpty) {
          await _reflect(
            member.id,
            entryId,
            ops: placed.later,
            serverHoldsNone: false,
          );
        }
      }
      await _syncQueue.markCompleted(completedSyncQueueId);
    });
  }

  @override
  Future<void> settleRestored(
    String householdId,
    String collectionEntryId, {
    required String completedSyncQueueId,
  }) async {
    checkNotDisposed();
    final op = RestoreExcludedGameOperation(
      householdId: householdId,
      collectionEntryId: collectionEntryId,
    );
    await _db.transaction(() async {
      final placed = await _placed(op, acknowledged: completedSyncQueueId);
      final member = await _membership(householdId);
      if (member != null) {
        if (placed.later.isEmpty) {
          await _deleteRow(member.id, collectionEntryId);
        } else {
          await _reflect(
            member.id,
            collectionEntryId,
            ops: placed.later,
            serverHoldsNone: true,
          );
        }
      }
      await _syncQueue.markCompleted(completedSyncQueueId);
    });
  }

  @override
  Future<void> settleGone(
    SyncOperation op, {
    required String completedSyncQueueId,
  }) async {
    checkNotDisposed();
    final householdId = _householdOf(op);
    await _db.transaction(() async {
      final placed = await _placed(op, acknowledged: completedSyncQueueId);
      final member = await _membership(householdId);
      if (member != null) {
        await _undo(op, member, placed, serverHoldsNone: true);
      }
      await _syncQueue.markCompleted(completedSyncQueueId);
    });
  }

  @override
  Future<bool> discardQueuedOp(String syncQueueId) async {
    checkNotDisposed();
    return _db.transaction(() async {
      final entry = await _syncQueue.getEntry(syncQueueId);
      if (entry == null) return false;

      final SyncOperation op;
      try {
        op = entry.operation;
      } on Object {
        // Nothing it did can be read back, so there is nothing to undo.
        return _syncQueue.discardStuck(entry.id);
      }
      final householdId = _householdOf(op, name: 'syncQueueId');
      // Placed while the entry is still there to place.
      final placed = await _placed(op, acknowledged: entry.id);
      // Checked in the statement that deletes it: an op another tab retried
      // since may be on its way to the server, so nothing is undone for it.
      if (!await _syncQueue.discardStuck(entry.id)) return false;
      final member = await _membership(householdId);
      if (member != null) {
        await _undo(op, member, placed, serverHoldsNone: false);
      }
      return true;
    });
  }

  /// Takes back what [op] did on [member]'s rows, unless a later op of the
  /// same thing is outstanding: then that op's state stands. For an
  /// exclusion, [serverHoldsNone] records that the server holds none of it,
  /// and the later ops are applied over that.
  ///
  /// Otherwise the state goes back to what the server last said, with the
  /// last earlier outstanding op applied over it.
  Future<void> _undo(
    SyncOperation op,
    HouseholdMembersTableData member,
    _Placed placed, {
    required bool serverHoldsNone,
  }) async {
    switch (op) {
      case SetCollectionSharingOperation():
        if (placed.later.isNotEmpty) return;
        final earlier = placed.earlier.lastOrNull;
        await _writePending(
          member.id,
          earlier is SetCollectionSharingOperation
              ? earlier.collectionSharing
              : null,
        );
      case ExcludeGameOperation(:final collectionEntryId) ||
          RestoreExcludedGameOperation(:final collectionEntryId):
        if (placed.later.isNotEmpty) {
          // A discard leaves the server as it was, so the later ops' state
          // already stands over it.
          if (serverHoldsNone) {
            await _reflect(
              member.id,
              collectionEntryId,
              ops: placed.later,
              serverHoldsNone: true,
            );
          }
          return;
        }
        await _reflect(
          member.id,
          collectionEntryId,
          ops: placed.earlier,
          serverHoldsNone: serverHoldsNone,
        );
      case _:
        // [_householdOf] has refused every other op.
        throw StateError('Unreachable: ${op.runtimeType}');
    }
  }

  /// Sets the excluded game of [collectionEntryId] to what the server last
  /// said of it, or none when [serverHoldsNone], with the last of [ops], the
  /// outstanding ops of it that stand over the server's state in queue order,
  /// applied:
  /// - an exclusion makes it waiting to be excluded, with the reason the last
  ///   exclusion since a restore sent;
  /// - a restore makes one the server holds waiting to be put back, and
  ///   deletes one it doesn't;
  /// - with none, one the server holds is excluded, and one it doesn't is
  ///   deleted.
  ///
  /// A game with no row is left with none: only the server's answer to an
  /// exclusion carries the game to store, and [settleExcluded] stores it
  /// first. The one order left with no row where one belongs is a restore
  /// settled or discarded while an exclusion queued before it is still
  /// outstanding, which the queue's order for one entry doesn't send.
  Future<void> _reflect(
    String memberId,
    String collectionEntryId, {
    required List<SyncOperation> ops,
    required bool serverHoldsNone,
  }) async {
    final row = await _row(memberId, collectionEntryId);
    if (row == null) return;
    final excludedAt = serverHoldsNone ? null : row.excludedAt;
    final last = ops.lastOrNull;
    if (last is ExcludeGameOperation) {
      await _writeRow(
        memberId,
        collectionEntryId,
        HouseholdExcludedGamesTableCompanion(
          state: Value(ExcludedGameState.waitingToExclude.name),
          excludedAt: Value(excludedAt),
          reason: _reasonAfter(ops, serverReason: row.reason, excludedAt),
        ),
      );
    } else if (excludedAt == null) {
      await _deleteRow(memberId, collectionEntryId);
    } else {
      await _writeRow(
        memberId,
        collectionEntryId,
        HouseholdExcludedGamesTableCompanion(
          state: Value(
            last is RestoreExcludedGameOperation
                ? ExcludedGameState.waitingToRestore.name
                : ExcludedGameState.excluded.name,
          ),
          excludedAt: Value(excludedAt),
        ),
      );
    }
  }

  /// The reason [ops] leave on a game: the one the last exclusion that sends
  /// one sent, unless a restore came after it. With none since the last
  /// restore, or none at all, a game the server holds keeps the reason its
  /// row has, the closest this side keeps to the server's, and any other has
  /// none.
  static Value<String?> _reasonAfter(
    List<SyncOperation> ops,
    DateTime? excludedAt, {
    required String? serverReason,
  }) {
    for (final op in ops.reversed) {
      switch (op) {
        case ExcludeGameOperation(sendsReason: true, :final reason):
          return Value(reason);
        case RestoreExcludedGameOperation():
          return const Value(null);
        case _:
          continue;
      }
    }
    return excludedAt == null ? const Value(null) : Value(serverReason);
  }

  // ── Helpers ────────────────────────────────────────────────────────────

  Future<QueuedSharingOp> _enqueue(SyncOperation op) async {
    final entry = await _syncQueue.enqueue(op);
    return (syncQueueId: entry.id, operation: op);
  }

  /// [_userId]'s member row of [householdId], or null when there is none.
  Future<HouseholdMembersTableData?> _membership(String householdId) =>
      (_db.select(_db.householdMembersTable)..where(
            (t) => t.householdId.equals(householdId) & t.userId.equals(_userId),
          ))
          .getSingleOrNull();

  /// [_userId]'s member row of [householdId], for a write the server will be
  /// sent. Throws [StateError] when there is none, or when the household is
  /// still local-only: the server doesn't know it, and the ops would be
  /// refused under its local id.
  Future<HouseholdMembersTableData> _writableMembership(
    String householdId,
  ) async {
    final member = await _membership(householdId);
    if (member == null) {
      throw StateError(
        'The signed-in user has no membership of household "$householdId" '
        'here (#493)',
      );
    }
    final household = await (_db.select(
      _db.householdsTable,
    )..where((t) => t.id.equals(householdId))).getSingleOrNull();
    if (household?.isLocalOnly ?? false) {
      throw StateError(
        'Household "$householdId" is not on the server yet, so its '
        'collection sharing cannot be changed (#493)',
      );
    }
    return member;
  }

  /// The row of [collectionEntryId] that [member] has excluded, or waits to.
  /// Throws [StateError] for none, and for one being put back. The message
  /// names the ids only.
  Future<HouseholdExcludedGamesTableData> _excludedRow(
    HouseholdMembersTableData member,
    String collectionEntryId,
  ) async {
    final row = await _row(member.id, collectionEntryId);
    if (row == null || _stateOf(row) == ExcludedGameState.waitingToRestore) {
      throw StateError(
        'No excluded game of entry "$collectionEntryId" in household '
        '"${member.householdId}" here (#493)',
      );
    }
    return row;
  }

  Future<HouseholdExcludedGamesTableData?> _row(
    String memberId,
    String collectionEntryId,
  ) =>
      (_db.select(_db.householdExcludedGamesTable)..where(
            (t) =>
                t.memberId.equals(memberId) &
                t.collectionEntryId.equals(collectionEntryId),
          ))
          .getSingleOrNull();

  Future<void> _writeRow(
    String memberId,
    String collectionEntryId,
    HouseholdExcludedGamesTableCompanion values,
  ) =>
      (_db.update(_db.householdExcludedGamesTable)..where(
            (t) =>
                t.memberId.equals(memberId) &
                t.collectionEntryId.equals(collectionEntryId),
          ))
          .write(values);

  Future<void> _deleteRow(String memberId, String collectionEntryId) =>
      (_db.delete(_db.householdExcludedGamesTable)..where(
            (t) =>
                t.memberId.equals(memberId) &
                t.collectionEntryId.equals(collectionEntryId),
          ))
          .go();

  Future<void> _writePending(String memberId, bool? value) =>
      (_db.update(
        _db.householdMembersTable,
      )..where((t) => t.id.equals(memberId))).write(
        HouseholdMembersTableCompanion(
          pendingCollectionSharing: Value(value),
        ),
      );

  /// [game] as the server sent it, stored excluded under [memberId].
  static HouseholdExcludedGamesTableCompanion _serverRow(
    String memberId,
    String householdId,
    ExcludedGame game,
  ) => HouseholdExcludedGamesTableCompanion.insert(
    memberId: memberId,
    householdId: householdId,
    collectionEntryId: game.collectionEntryId,
    gameId: game.gameId,
    title: game.title,
    thumbnail: Value(game.thumbnail),
    platformGameId: game.platformGameId,
    reason: Value(game.reason),
    excludedAt: Value(game.excludedAt),
    state: ExcludedGameState.excluded.name,
  );

  static ExcludedGameState _stateOf(HouseholdExcludedGamesTableData row) =>
      ExcludedGameState.values.byName(row.state);

  /// The household [op] is for. Throws [ArgumentError] for an op this
  /// repository doesn't settle or discard; the error names its kind only.
  static String _householdOf(SyncOperation op, {String name = 'op'}) =>
      switch (op) {
        SetCollectionSharingOperation(:final householdId) ||
        ExcludeGameOperation(:final householdId) ||
        RestoreExcludedGameOperation(:final householdId) => householdId,
        AddToCollectionOperation() ||
        UpdateCollectionOperation() ||
        RemoveFromCollectionOperation() ||
        AddCopyOperation() ||
        RemoveCopyOperation() ||
        CreateHouseholdOperation() ||
        CreateEventOperation() => throw ArgumentError(
          'is a ${op.runtimeType}; its own repository settles and discards it',
          name,
        ),
      };

  /// The outstanding ops of [op]'s record, placed in queue order against
  /// [acknowledged], the entry being settled or discarded, which is listed
  /// whatever its status. See the class doc.
  ///
  /// An exclusion's ops are looked up through its entry, as the collection's
  /// are. A sharing change names no entry, so its household's are picked out
  /// of the whole queue, completed history included, which a drain keeps for
  /// about a day.
  Future<_Placed> _placed(
    SyncOperation op, {
    required String acknowledged,
  }) async {
    final entryId = op.collectionEntryId;
    final queued = entryId != null
        ? await _syncQueue.getOutstandingOpsFor(
            entryId,
            including: acknowledged,
          )
        : [
            for (final entry in await _syncQueue.getAllEntries())
              if (entry.status != SyncStatus.completed ||
                  entry.id == acknowledged)
                entry,
          ];
    final record = op.recordId;
    final ofRecord = <({String id, SyncOperation op})>[];
    for (final entry in queued) {
      final SyncOperation queuedOp;
      try {
        queuedOp = entry.operation;
      } on Object {
        // One that won't decode is no op of this record.
        continue;
      }
      if (queuedOp.recordId == record) {
        ofRecord.add((id: entry.id, op: queuedOp));
      }
    }
    final at = ofRecord.indexWhere((queuedOp) => queuedOp.id == acknowledged);
    return (
      earlier: [for (final q in ofRecord.take(at < 0 ? 0 : at)) q.op],
      later: [for (final q in ofRecord.skip(at + 1)) q.op],
    );
  }
}

/// The outstanding ops of one record queued before the one settled or
/// discarded, and after it, each in queue order.
typedef _Placed = ({List<SyncOperation> earlier, List<SyncOperation> later});
