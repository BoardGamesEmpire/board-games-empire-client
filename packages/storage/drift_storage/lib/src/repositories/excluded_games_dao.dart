import 'package:drift/drift.dart';
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';

/// One user's excluded games, as rows of `household_excluded_games`, and what
/// the ops still queued for each leave of it (#493).
///
/// The one owner of those rows for the two repositories that change them.
/// `CollectionSharingRepositoryImpl` queues the exclusions and settles and
/// discards them. `GameCollectionRepositoryImpl` owns the entries the rows
/// name: an entry's add that lands under the server's id moves its rows there
/// ([moveEntry]), and one that is discarded takes the exclusions of what it
/// made ([reflectQueued], [dropEntry]). Both go by [reflect], so they agree on
/// what a game's ops leave of it.
///
/// Nothing here opens a transaction: each caller runs these inside its own,
/// with the queue writes they go with. [find], [write], [delete] and [reflect]
/// take a member row the caller has found for the user; the others look up
/// the user's own member rows themselves.
final class ExcludedGamesDao {
  ExcludedGamesDao(
    this._db, {
    required this._userId,
    required this._syncQueue,
  });

  final ServerDatabase _db;
  final String _userId;

  /// The user's queue, on the same database, for the exclusions still queued.
  final SyncQueueRepository _syncQueue;

  /// The row of [collectionEntryId] under the member row [memberId].
  Future<HouseholdExcludedGamesTableData?> find(
    String memberId,
    String collectionEntryId,
  ) =>
      (_db.select(_db.householdExcludedGamesTable)..where(
            (t) =>
                t.memberId.equals(memberId) &
                t.collectionEntryId.equals(collectionEntryId),
          ))
          .getSingleOrNull();

  Future<void> write(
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

  Future<void> delete(String memberId, String collectionEntryId) =>
      (_db.delete(_db.householdExcludedGamesTable)..where(
            (t) =>
                t.memberId.equals(memberId) &
                t.collectionEntryId.equals(collectionEntryId),
          ))
          .go();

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
  /// A game with no row is left with none, unless [ops] leave it waiting to
  /// be excluded: a restore undone while an exclusion queued before it waits,
  /// discarded or settled as gone, had deleted the row of a game the server
  /// didn't hold (#493). The row is then built from the user's cached entry,
  /// as the picker shows it. With the entry not cached there is nothing to
  /// build it from, and the answer to that exclusion stores the game when it
  /// settles, as the next list that holds it does.
  Future<void> reflect(
    String memberId,
    String collectionEntryId, {
    required List<SyncOperation> ops,
    required bool serverHoldsNone,
  }) async {
    final row = await find(memberId, collectionEntryId);
    if (row == null) {
      if (ops.lastOrNull is ExcludeGameOperation) {
        final member = await (_db.select(
          _db.householdMembersTable,
        )..where((t) => t.id.equals(memberId))).getSingleOrNull();
        if (member != null) {
          await _restoreFromEntry(member, collectionEntryId, ops: ops);
        }
      }
      return;
    }
    final excludedAt = serverHoldsNone ? null : row.excludedAt;
    final last = ops.lastOrNull;
    if (last is ExcludeGameOperation) {
      await write(
        memberId,
        collectionEntryId,
        HouseholdExcludedGamesTableCompanion(
          state: Value(ExcludedGameState.waitingToExclude.name),
          excludedAt: Value(excludedAt),
          reason: _reasonAfter(ops, serverReason: row.reason, excludedAt),
        ),
      );
    } else if (excludedAt == null) {
      await delete(memberId, collectionEntryId);
    } else {
      await write(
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

  /// The id the user's collection entry [collectionEntryId] goes by now: the
  /// id itself while the user has an entry under it, and otherwise the id
  /// its entry moved to when a server write replaced it (`collection_moves`,
  /// #693), followed through any later move. An id with neither is returned
  /// as it is.
  ///
  /// For an exclusion made on an entry's local id just after its add lands
  /// (#493): drift runs the transactions one at a time, so the landing has
  /// moved the entry, its excluded games and its queued ops already, and an
  /// op queued on the local id would go out with an id the server never
  /// knew. A move at the end of which no entry is cached is followed all the
  /// same, for that reason. Read inside the caller's transaction, so it is
  /// exact whichever tab recorded the move.
  Future<String> currentEntryId(String collectionEntryId) async {
    final entries = _db.gameCollectionsTable;
    var current = collectionEntryId;
    final seen = {current};
    while (true) {
      final cached =
          await (_db.selectOnly(entries)
                ..addColumns([entries.id])
                ..where(
                  entries.id.equals(current) & entries.userId.equals(_userId),
                ))
              .getSingleOrNull();
      if (cached != null) return current;
      final move = await (_db.select(
        _db.collectionMovesTable,
      )..where((t) => t.localId.equals(current))).getSingleOrNull();
      if (move == null || !seen.add(move.serverId)) return current;
      current = move.serverId;
    }
  }

  /// The exclusions and restores of [collectionEntryId] in [householdId]
  /// that are not yet completed, in queue order.
  Future<List<SyncOperation>> queuedFor(
    String householdId,
    String collectionEntryId,
  ) async {
    final record = RestoreExcludedGameOperation(
      householdId: householdId,
      collectionEntryId: collectionEntryId,
    ).recordId;
    return [
      // The lookup decoded each one it returns.
      for (final entry in await _syncQueue.getOutstandingOpsFor(
        collectionEntryId,
      ))
        if (entry.operation case final op when op.recordId == record) op,
    ];
  }

  /// Sets the user's excluded game of [collectionEntryId] in [householdId] to
  /// what the server last said of it with every op still queued for it
  /// applied ([reflect]): what a discard that leaves the server as it was
  /// leaves of it, once the ops it discards are gone from the queue.
  ///
  /// A game with no row whose ops leave it waiting to be excluded gets one
  /// back, from the user's cached entry, as [reflect] builds one: a restore
  /// discarded with the add of that entry had deleted it, and the exclusion
  /// queued before them stands. The server holds none of it, or the restore
  /// would have kept the row.
  Future<void> reflectQueued(
    String householdId,
    String collectionEntryId,
  ) async {
    final member = await _membership(householdId);
    if (member == null) return;
    final ops = await queuedFor(householdId, collectionEntryId);
    await reflect(
      member.id,
      collectionEntryId,
      ops: ops,
      serverHoldsNone: false,
    );
  }

  /// Moves the user's excluded games of the entry [from] to [to], the id the
  /// server gave it when its add landed. Runs in the transaction that moves
  /// the entry's queued ops, after them, so the ops under [to] are all of
  /// them. [householdsMoved] is the households whose exclusions or restores
  /// the move took from [from].
  ///
  /// In each of the user's households, a row under [from] takes the new id.
  /// Where one under [to] stands already, as a refresh stores the server's
  /// exclusion of an entry added on another device, that one is kept, for
  /// what the server said of it, and the row under [from] goes: the ops
  /// queued for the game, the moved ones among them, then leave of it what
  /// they leave ([reflect]). So they do where only ops moved: an exclusion
  /// and a restore queued under [from], whose row the restore deleted, put
  /// the server's exclusion back.
  Future<void> moveEntry({
    required String from,
    required String to,
    required Set<String> householdsMoved,
  }) async {
    final members = _db.householdMembersTable;
    final excluded = _db.householdExcludedGamesTable;
    final rows =
        await (_db.select(excluded).join([
              innerJoin(members, members.id.equalsExp(excluded.memberId)),
            ])..where(
              members.userId.equals(_userId) &
                  excluded.collectionEntryId.isIn([from, to]),
            ))
            .get();
    final byMember = <String, ({String householdId, bool moving, bool kept})>{};
    for (final row in rows) {
      final game = row.readTable(excluded);
      final was = byMember[game.memberId];
      byMember[game.memberId] = (
        householdId: game.householdId,
        moving: (was?.moving ?? false) || game.collectionEntryId == from,
        kept: (was?.kept ?? false) || game.collectionEntryId == to,
      );
    }
    for (final MapEntry(key: memberId, value: (:householdId, :moving, :kept))
        in byMember.entries) {
      if (!kept) {
        await write(
          memberId,
          from,
          HouseholdExcludedGamesTableCompanion(collectionEntryId: Value(to)),
        );
        continue;
      }
      if (!moving && !householdsMoved.contains(householdId)) continue;
      if (moving) await delete(memberId, from);
      await reflect(
        memberId,
        to,
        ops: await queuedFor(householdId, to),
        serverHoldsNone: false,
      );
    }
  }

  /// Deletes every excluded game of the entry [collectionEntryId] in each of
  /// the user's households: the entry is gone from this device.
  Future<void> dropEntry(String collectionEntryId) =>
      (_db.delete(_db.householdExcludedGamesTable)..where(
            (t) =>
                t.collectionEntryId.equals(collectionEntryId) &
                t.memberId.isInQuery(_ownMemberIds()),
          ))
          .go();

  /// Sets each of the user's excluded games of the entry [collectionEntryId]
  /// to what the server lists of it now that the entry is removed there and
  /// gone from this device: nothing, as the server keeps the exclusion but
  /// lists none of a removed entry. The ops still queued for each apply over
  /// that ([reflect]): one waiting to be excluded stays until its answer
  /// settles it, and a restore or no op at all deletes it.
  ///
  /// The ops are left queued. Sent, each is answered as gone and settled so
  /// ([CollectionSharingRepository.settleGone]). If the entry comes back, the
  /// server lists its exclusion again, and the next list stores it.
  Future<void> settleEntryRemoved(String collectionEntryId) async {
    final members = _db.householdMembersTable;
    final excluded = _db.householdExcludedGamesTable;
    final rows =
        await (_db.select(excluded).join([
              innerJoin(members, members.id.equalsExp(excluded.memberId)),
            ])..where(
              members.userId.equals(_userId) &
                  excluded.collectionEntryId.equals(collectionEntryId),
            ))
            .get();
    for (final row in rows) {
      final game = row.readTable(excluded);
      await reflect(
        game.memberId,
        collectionEntryId,
        ops: await queuedFor(game.householdId, collectionEntryId),
        serverHoldsNone: true,
      );
    }
  }

  /// The households of the exclusions and restores among [ops].
  static Set<String> householdsOf(Iterable<SyncOperation> ops) => {
    for (final op in ops)
      if (op
          case ExcludeGameOperation(
                :final householdId,
              ) ||
              RestoreExcludedGameOperation(:final householdId))
        householdId,
  };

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

  /// Stores [member]'s excluded game of [collectionEntryId] as [ops] leave
  /// it, waiting to be excluded, with the game's summary read from the user's
  /// cached entry as the picker shows it. Nothing when the entry isn't cached.
  Future<void> _restoreFromEntry(
    HouseholdMembersTableData member,
    String collectionEntryId, {
    required List<SyncOperation> ops,
  }) async {
    final entries = _db.gameCollectionsTable;
    final platformGames = _db.platformGamesTable;
    final games = _db.gamesTable;
    final row =
        await (_db.select(entries).join([
              innerJoin(
                platformGames,
                platformGames.id.equalsExp(entries.platformGameId),
              ),
              innerJoin(games, games.id.equalsExp(platformGames.gameId)),
            ])..where(
              entries.id.equals(collectionEntryId) &
                  entries.userId.equals(_userId),
            ))
            .getSingleOrNull();
    if (row == null) return;
    final platformGame = row.readTable(platformGames);
    final game = row.readTable(games);
    await _db
        .into(_db.householdExcludedGamesTable)
        .insert(
          HouseholdExcludedGamesTableCompanion.insert(
            memberId: member.id,
            householdId: member.householdId,
            collectionEntryId: collectionEntryId,
            gameId: game.id,
            title: game.title,
            // As the collection's list item picks it.
            thumbnail: Value(
              platformGame.thumbnail ??
                  platformGame.image ??
                  game.thumbnail ??
                  game.image,
            ),
            platformGameId: platformGame.id,
            reason: _reasonAfter(ops, null, serverReason: null),
            state: ExcludedGameState.waitingToExclude.name,
          ),
        );
  }

  /// The user's member row of [householdId], or null when there is none.
  Future<HouseholdMembersTableData?> _membership(String householdId) =>
      (_db.select(_db.householdMembersTable)..where(
            (t) => t.householdId.equals(householdId) & t.userId.equals(_userId),
          ))
          .getSingleOrNull();

  /// The ids of the user's member rows, in every household.
  JoinedSelectStatement<$HouseholdMembersTableTable, HouseholdMembersTableData>
  _ownMemberIds() {
    final members = _db.householdMembersTable;
    return _db.selectOnly(members)
      ..addColumns([members.id])
      ..where(members.userId.equals(_userId));
  }
}
