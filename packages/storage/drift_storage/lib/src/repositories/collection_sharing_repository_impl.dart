import 'package:drift/drift.dart';
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/excluded_games_dao.dart';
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
///
/// ## Earlier ops a landed one makes moot
///
/// A settle of an op the server applied also completes each earlier
/// outstanding op of the same thing that the landed one makes moot, stuck
/// or not ([_supersede]): sent after it, an earlier op would undo what the
/// user chose last. An answer that comes for an op already completed, one
/// superseded so while it was still being sent, changes nothing
/// ([_completedAlready]).
class CollectionSharingRepositoryImpl
    with WatchDisposal
    implements CollectionSharingRepository {
  CollectionSharingRepositoryImpl(
    this._db, {
    required this._userId,
    required this._syncQueue,
    required this._clock,
  }) : _rows = ExcludedGamesDao(_db, userId: _userId, syncQueue: _syncQueue);

  final ServerDatabase _db;
  final String _userId;
  final SyncQueueRepository _syncQueue;

  /// The excluded game rows, and what their ops leave of them.
  final ExcludedGamesDao _rows;

  /// Stamps each read of the excluded games, server-corrected like every
  /// other time the cache keeps (#12).
  final ClockService _clock;

  /// What [excludedGamesMark] reads. It moves on each settle of an exclusion
  /// or a restore through this instance.
  int _mark = 0;

  /// Where [_mark] stood after each game's latest settle, keyed by
  /// `(householdId, collectionEntryId)`, for [cacheExcludedGames] to leave
  /// alone what a list requested before it says of the game.
  final Map<(String, String), int> _settledAt = {};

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
        // The picker may still list an entry under the local id its add
        // landed from.
        final entryId = await _rows.currentEntryId(item.entry.id);
        if (!seen.add(entryId)) continue;
        final row = await _rows.find(member.id, entryId);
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
      final entryId = await _rows.currentEntryId(collectionEntryId);
      await _excludedRow(member, entryId);
      await _rows.write(
        member.id,
        entryId,
        HouseholdExcludedGamesTableCompanion(
          reason: Value(stored),
          state: Value(ExcludedGameState.waitingToExclude.name),
        ),
      );
      return _enqueue(
        ExcludeGameOperation(
          householdId: householdId,
          collectionEntryId: entryId,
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
      final entryId = await _rows.currentEntryId(collectionEntryId);
      final row = await _excludedRow(member, entryId);
      // The restore is queued either way: an exclusion queued before it may
      // already be on its way.
      if (row.excludedAt == null) {
        await _rows.delete(member.id, entryId);
      } else {
        await _rows.write(
          member.id,
          entryId,
          HouseholdExcludedGamesTableCompanion(
            state: Value(ExcludedGameState.waitingToRestore.name),
          ),
        );
      }
      return _enqueue(
        RestoreExcludedGameOperation(
          householdId: householdId,
          collectionEntryId: entryId,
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
    List<ExcludedGame> fresh, {
    required int settledSince,
  }) async {
    checkNotDisposed();
    await _db.transaction(() async {
      final member = await _membership(householdId);
      if (member == null) return;
      // Read inside the transaction: a settle counts itself in its own, so
      // one this runs after is here.
      final settledAfter = {
        for (final MapEntry(key: (household, entryId), value: at)
            in _settledAt.entries)
          if (household == householdId && at > settledSince) entryId,
      };
      final listed = {for (final game in fresh) game.collectionEntryId};
      final held = {
        for (final row in await (_db.select(
          _db.householdExcludedGamesTable,
        )..where((t) => t.memberId.equals(member.id))).get())
          row.collectionEntryId,
      };
      await (_db.delete(_db.householdExcludedGamesTable)..where(
            (t) =>
                t.memberId.equals(member.id) &
                t.state.equals(ExcludedGameState.excluded.name) &
                t.collectionEntryId.isNotIn(listed) &
                t.collectionEntryId.isNotIn(settledAfter),
          ))
          .go();
      await _db.batch((b) {
        for (final game in fresh) {
          if (settledAfter.contains(game.collectionEntryId)) continue;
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
      // A game with no row here may still have ops queued: one excluded here
      // whose answer was lost, then put back, which took the row as one the
      // server didn't hold. It is what the server holds with those ops
      // applied, as a settle leaves it, so the list doesn't bring back a game
      // the user put back.
      for (final game in fresh) {
        final entryId = game.collectionEntryId;
        if (held.contains(entryId) || settledAfter.contains(entryId)) continue;
        final ops = await _rows.queuedFor(householdId, entryId);
        if (ops.isEmpty) continue;
        await _rows.reflect(
          member.id,
          entryId,
          ops: ops,
          serverHoldsNone: false,
        );
      }
      await (_db.update(
        _db.householdMembersTable,
      )..where((t) => t.id.equals(member.id))).write(
        HouseholdMembersTableCompanion(
          excludedGamesReadAt: Value(_clock.nowUtc()),
        ),
      );
    });
  }

  @override
  Future<int> excludedGamesMark() async {
    checkNotDisposed();
    return _mark;
  }

  /// Counts a settle of an exclusion or a restore of [collectionEntryId] in
  /// [householdId], for [cacheExcludedGames]. Called inside the settling
  /// transaction: a list stored before it commits finds the row still
  /// waiting, and leaves it, and one stored after finds the count.
  ///
  /// The count lives in memory, so a transaction that rolls back after this
  /// keeps it. That is harmless: the game's op is still outstanding and its
  /// row still waiting, which a list leaves alone anyway, and the only other
  /// effect is that a list requested before the count leaves the game as it
  /// is once more. A count can make a list store less, never store wrong.
  void _countSettle(String householdId, String collectionEntryId) {
    _settledAt[(householdId, collectionEntryId)] = ++_mark;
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
      if (await _completedAlready(completedSyncQueueId)) return;
      final placed = await _placed(op, acknowledged: completedSyncQueueId);
      // A sharing change sends a whole value, so no earlier one stands.
      await _supersede(placed);
      if (placed.later.isEmpty) {
        await (_db.update(_db.householdMembersTable)..where(
              (t) =>
                  t.householdId.equals(member.householdId) &
                  t.userId.equals(_userId),
            ))
            .write(
              const HouseholdMembersTableCompanion(
                pendingCollectionSharing: Value(null),
              ),
            );
      }
      // The rest of the row is the roster's, which its next refresh writes.
      // A roster read stored since this change landed is newer, and stands,
      // as it does against any older copy (`HouseholdRepository`).
      final stamp = Variable<DateTime>(member.updatedAt);
      await (_db.update(_db.householdMembersTable)..where(
            (t) =>
                t.householdId.equals(member.householdId) &
                t.userId.equals(_userId) &
                (t.id.equals(member.id).not() |
                    t.updatedAt.julianday.isSmallerOrEqual(stamp.julianday)),
          ))
          .write(
            HouseholdMembersTableCompanion(
              collectionSharing: Value(member.collectionSharing),
              updatedAt: Value(member.updatedAt),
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
      if (await _completedAlready(completedSyncQueueId)) return;
      final placed = await _placed(op, acknowledged: completedSyncQueueId);
      // What stands over the server's answer: an earlier reason change this
      // exclusion leaves standing, then the later ops.
      final standing = [...await _supersede(placed), ...placed.later];
      final member = await _membership(game.householdId);
      if (member != null) {
        final entryId = game.collectionEntryId;
        final row = await _rows.find(member.id, entryId);
        if (standing.isEmpty || row == null) {
          // The server's row. With a later op outstanding there is none only
          // where a restore deleted one the server didn't hold yet; stored,
          // the restore keeps it off the list below, so a refresh before the
          // restore lands doesn't bring the game back.
          final server = _serverRow(member.id, game.householdId, game);
          await _db
              .into(_db.householdExcludedGamesTable)
              .insert(server, onConflict: DoUpdate((_) => server));
        } else {
          await _rows.write(
            member.id,
            entryId,
            HouseholdExcludedGamesTableCompanion(
              excludedAt: Value(game.excludedAt),
            ),
          );
        }
        if (standing.isNotEmpty) {
          await _rows.reflect(
            member.id,
            entryId,
            ops: standing,
            serverHoldsNone: false,
          );
        }
      }
      _countSettle(game.householdId, game.collectionEntryId);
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
      if (await _completedAlready(completedSyncQueueId)) return;
      final placed = await _placed(op, acknowledged: completedSyncQueueId);
      // A restore leaves the server holding none, so no earlier op stands.
      await _supersede(placed);
      final member = await _membership(householdId);
      if (member != null) {
        if (placed.later.isEmpty) {
          await _rows.delete(member.id, collectionEntryId);
        } else {
          await _rows.reflect(
            member.id,
            collectionEntryId,
            ops: placed.later,
            serverHoldsNone: true,
          );
        }
      }
      _countSettle(householdId, collectionEntryId);
      await _syncQueue.markCompleted(completedSyncQueueId);
    });
  }

  @override
  Future<void> settleGone(
    CollectionSharingOperation op, {
    required String completedSyncQueueId,
  }) async {
    checkNotDisposed();
    final householdId = op.householdId;
    if (op case RestoreExcludedGameOperation(:final collectionEntryId)) {
      // Every answer that makes a restore gone says the server holds no
      // exclusion of the game, which is what the restore asks.
      return settleRestored(
        householdId,
        collectionEntryId,
        completedSyncQueueId: completedSyncQueueId,
      );
    }
    await _db.transaction(() async {
      if (await _completedAlready(completedSyncQueueId)) return;
      final placed = await _placed(op, acknowledged: completedSyncQueueId);
      final member = await _membership(householdId);
      if (member != null) {
        await _undo(op, member, placed, serverHoldsNone: true);
      }
      if (op case ExcludeGameOperation(:final collectionEntryId)) {
        _countSettle(householdId, collectionEntryId);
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
      if (op is! CollectionSharingOperation) {
        // Names its kind only.
        throw ArgumentError(
          'is a ${op.runtimeType}; its own repository discards it',
          'syncQueueId',
        );
      }
      final householdId = op.householdId;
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
  /// ops still outstanding applied over it in queue order: for a game, the
  /// earlier ones and any later ones, so the reason a later exclusion keeps
  /// is the one an earlier change gave.
  Future<void> _undo(
    CollectionSharingOperation op,
    HouseholdMembersTableData member,
    _Placed placed, {
    required bool serverHoldsNone,
  }) async {
    switch (op) {
      case SetCollectionSharingOperation():
        if (placed.later.isNotEmpty) return;
        final earlier = placed.earlier.lastOrNull?.op;
        await _writePending(
          member.id,
          earlier is SetCollectionSharingOperation
              ? earlier.collectionSharing
              : null,
        );
      case ExcludeGameOperation(:final collectionEntryId) ||
          RestoreExcludedGameOperation(:final collectionEntryId):
        final earlier = [for (final queued in placed.earlier) queued.op];
        await _rows.reflect(
          member.id,
          collectionEntryId,
          // A discard leaves the server as it was, so every op left stands
          // over what it last said, in queue order: an exclusion that sends
          // no reason keeps the reason of a change queued before the op
          // discarded. An exclusion gone from the server leaves the later
          // ops over none, as before.
          ops: serverHoldsNone && placed.later.isNotEmpty
              ? placed.later
              : [...earlier, ...placed.later],
          serverHoldsNone: serverHoldsNone,
        );
    }
  }

  // ── Helpers ────────────────────────────────────────────────────────────

  Future<QueuedSharingOp> _enqueue(CollectionSharingOperation op) async {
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
    final row = await _rows.find(member.id, collectionEntryId);
    if (row == null || _stateOf(row) == ExcludedGameState.waitingToRestore) {
      throw StateError(
        'No excluded game of entry "$collectionEntryId" in household '
        '"${member.householdId}" here (#493)',
      );
    }
    return row;
  }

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

  /// The outstanding ops of [op]'s record, placed in queue order against
  /// [acknowledged], the entry being settled or discarded, which is listed
  /// whatever its status, and that entry's op as queued: null when it can't
  /// be placed. See the class doc.
  ///
  /// An exclusion's ops are looked up through its entry, as the collection's
  /// are. A sharing change names no entry, so its household's are picked out
  /// of the whole queue, completed history included, which a drain keeps for
  /// about a day.
  Future<_Placed> _placed(
    CollectionSharingOperation op, {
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
    final ofRecord = <_QueuedOp>[];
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
      self: at < 0 ? null : ofRecord[at].op,
      earlier: ofRecord.take(at < 0 ? 0 : at).toList(),
      later: [for (final q in ofRecord.skip(at + 1)) q.op],
    );
  }

  /// Completes each earlier outstanding op of [placed]'s record that its op,
  /// applied on the server, makes moot, and returns the earlier ops it
  /// leaves standing, in queue order (#493).
  ///
  /// A sharing change sends a whole value, and so, for a game, do a restore
  /// and an exclusion that sends a reason: each makes every earlier op of
  /// its record moot. An exclusion that sends none leaves the server's
  /// reason as it was, so a reason change queued since the last earlier
  /// restore stands over it. The rest it makes moot, a reason change queued
  /// before that restore included: putting the game back cleared it.
  ///
  /// An op completed here may be stuck, or still being sent by a sender
  /// whose claim outlived its lease. Its queue status no longer moves, and
  /// an answer that comes for it changes nothing ([_completedAlready]).
  Future<List<SyncOperation>> _supersede(_Placed placed) async {
    final standing = switch (placed.self) {
      ExcludeGameOperation(sendsReason: false) => {
        for (final earlier in placed.earlier.skip(
          placed.earlier.lastIndexWhere(
                (earlier) => earlier.op is RestoreExcludedGameOperation,
              ) +
              1,
        ))
          if (earlier.op case ExcludeGameOperation(sendsReason: true))
            earlier.id,
      },
      _ => const <String>{},
    };
    for (final earlier in placed.earlier) {
      if (!standing.contains(earlier.id)) {
        await _syncQueue.markCompleted(earlier.id);
      }
    }
    return [
      for (final earlier in placed.earlier)
        if (standing.contains(earlier.id)) earlier.op,
    ];
  }

  /// Whether the queue entry [syncQueueId] is completed already: made moot
  /// by a later op that landed while it was still being sent ([_supersede]),
  /// or settled by another sender after this one's claim ran out. Its answer
  /// then changes nothing here. The next read of the roster or the excluded
  /// games stores what the server holds.
  Future<bool> _completedAlready(String syncQueueId) async =>
      (await _syncQueue.getEntry(syncQueueId))?.status == SyncStatus.completed;
}

/// One outstanding op of a record, and the id of its queue entry.
typedef _QueuedOp = ({String id, SyncOperation op});

/// The op settled or discarded, as queued, or null when its entry can't be
/// placed; the outstanding ops of its record queued before it, with their
/// entries' ids; and those queued after it. Each in queue order.
typedef _Placed = ({
  SyncOperation? self,
  List<_QueuedOp> earlier,
  List<SyncOperation> later,
});
