import 'package:drift/drift.dart';
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/watch_disposal.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/services.dart';
import 'package:models/domain.dart';

/// [HouseholdGamePoolRepository] over the per-server database, for one user
/// (#492).
///
/// Every read and write is keyed to [_userId], the viewer the scope was built
/// for, so a scope built for one user can't see or change another's copy.
/// Fixed at construction, as the other caches the user-session scope holds
/// are: a refresh that lands just before the scope pops belongs to the user it
/// was read for. The scope closes it ([WatchDisposal]): every vended stream
/// closes, and the methods that return a `Future` throw [StateError].
class HouseholdGamePoolRepositoryImpl
    with WatchDisposal
    implements HouseholdGamePoolRepository {
  HouseholdGamePoolRepositoryImpl(
    this._db, {
    required this._userId,
    required this._clock,
  });

  final ServerDatabase _db;
  final String _userId;

  /// Stamps each read, server-corrected like every other time the cache
  /// keeps (#12).
  final ClockService _clock;

  @override
  String get disposedRepositoryName => 'HouseholdGamePoolRepository';

  @override
  Future<void> replaceGamePool(
    String householdId,
    List<GamePoolGame> games,
  ) async {
    checkNotDisposed();
    await _db.transaction(() async {
      // A read that comes back after the viewer's membership went: the
      // household repository deleted their copy with their member row, and
      // writing it back would keep other members' names and games for a
      // household they no longer belong to. Asked inside the transaction, so
      // the removal lands wholly before or after it.
      final members = _db.householdMembersTable;
      final membership =
          await (_db.selectOnly(members)
                ..addColumns([members.id])
                ..where(
                  members.householdId.equals(householdId) &
                      members.userId.equals(_userId),
                )
                ..limit(1))
              .getSingleOrNull();
      if (membership == null) return;

      await deleteCachedGamePools(
        _db,
        (column) => column.equals(householdId),
        userId: _userId,
      );
      // Plain inserts, never an upsert: a game or an entry sent twice fails
      // the write, and the transaction keeps the copy that was stored.
      await _db.batch((b) {
        for (final (position, game) in games.indexed) {
          b.insert(
            _db.householdGamePoolGamesTable,
            HouseholdGamePoolGamesTableCompanion.insert(
              userId: _userId,
              householdId: householdId,
              gameId: game.gameId,
              title: game.title,
              thumbnail: Value(game.thumbnail),
              position: position,
            ),
          );
          for (final (ownerPosition, owner) in game.owners.indexed) {
            b.insert(
              _db.householdGamePoolOwnersTable,
              HouseholdGamePoolOwnersTableCompanion.insert(
                userId: _userId,
                householdId: householdId,
                gameId: game.gameId,
                collectionEntryId: owner.collectionEntryId,
                memberId: owner.memberId,
                ownerUserId: owner.userId,
                username: Value(owner.username),
                displayName: Value(owner.displayName),
                avatarUrl: Value(owner.avatarUrl),
                platformId: owner.platformId,
                platformName: owner.platformName,
                position: ownerPosition,
              ),
            );
          }
        }
      });
      await _db
          .into(_db.householdGamePoolReadsTable)
          .insert(
            HouseholdGamePoolReadsTableCompanion.insert(
              userId: _userId,
              householdId: householdId,
              readAt: _clock.nowUtc(),
            ),
          );
    });
  }

  @override
  Future<void> clearGamePool(String householdId) async {
    checkNotDisposed();
    await _db.transaction(
      () => deleteCachedGamePools(
        _db,
        (column) => column.equals(householdId),
        userId: _userId,
      ),
    );
  }

  @override
  Stream<List<GamePoolGame>?> watchGamePool(String householdId) =>
      untilDisposed(() => _gamePoolQuery(householdId).watch().map(_assemble));

  /// The read row of [householdId]'s game pool, joined to each of its games
  /// and each game's owners, in their stored order: one statement, so one
  /// snapshot. No row at all means no read; one with no game, a game pool
  /// read with none.
  JoinedSelectStatement<HasResultSet, dynamic> _gamePoolQuery(
    String householdId,
  ) {
    final reads = _db.householdGamePoolReadsTable;
    final games = _db.householdGamePoolGamesTable;
    final owners = _db.householdGamePoolOwnersTable;
    return _db.select(reads).join([
        leftOuterJoin(
          games,
          games.userId.equalsExp(reads.userId) &
              games.householdId.equalsExp(reads.householdId),
        ),
        leftOuterJoin(
          owners,
          owners.userId.equalsExp(games.userId) &
              owners.householdId.equalsExp(games.householdId) &
              owners.gameId.equalsExp(games.gameId),
        ),
      ])
      ..where(
        reads.userId.equals(_userId) & reads.householdId.equals(householdId),
      )
      ..orderBy([
        OrderingTerm.asc(games.position),
        OrderingTerm.asc(owners.position),
      ]);
  }

  List<GamePoolGame>? _assemble(List<TypedResult> rows) {
    if (rows.isEmpty) return null;
    final assembled = <GamePoolGame>[];
    HouseholdGamePoolGamesTableData? game;
    final owners = <GamePoolOwner>[];
    void flush() {
      if (game case final game?) {
        assembled.add(
          GamePoolGame(
            gameId: game.gameId,
            title: game.title,
            thumbnail: game.thumbnail,
            owners: List.unmodifiable(owners),
          ),
        );
      }
      owners.clear();
    }

    for (final row in rows) {
      final rowGame = row.readTableOrNull(_db.householdGamePoolGamesTable);
      if (rowGame == null) continue;
      if (rowGame.gameId != game?.gameId) {
        flush();
        game = rowGame;
      }
      if (row.readTableOrNull(_db.householdGamePoolOwnersTable)
          case final owner?) {
        owners.add(
          GamePoolOwner(
            memberId: owner.memberId,
            userId: owner.ownerUserId,
            collectionEntryId: owner.collectionEntryId,
            platformId: owner.platformId,
            platformName: owner.platformName,
            username: owner.username,
            displayName: owner.displayName,
            avatarUrl: owner.avatarUrl,
          ),
        );
      }
    }
    flush();
    return List.unmodifiable(assembled);
  }
}

/// Deletes the stored game pools of the households [households] selects, by a
/// predicate on a `household_id` column (#492): [userId]'s alone, those of the
/// users [users] selects by a predicate on a `user_id` column, or every user's
/// when both are null.
///
/// Owners first, then games, then the read rows, so no step leans on a
/// cascade. Run it inside the caller's transaction where it goes with other
/// writes: the household repository's removals, ahead of any delete of a
/// household.
Future<void> deleteCachedGamePools(
  ServerDatabase db,
  Expression<bool> Function(GeneratedColumn<String> householdId) households, {
  String? userId,
  Expression<bool> Function(GeneratedColumn<String> userId)? users,
}) async {
  Expression<bool> whose(
    GeneratedColumn<String> householdId,
    GeneratedColumn<String> user,
  ) => Expression.and([
    households(householdId),
    if (userId != null) user.equals(userId),
    if (users != null) users(user),
  ]);

  await (db.delete(
    db.householdGamePoolOwnersTable,
  )..where((t) => whose(t.householdId, t.userId))).go();
  await (db.delete(
    db.householdGamePoolGamesTable,
  )..where((t) => whose(t.householdId, t.userId))).go();
  await (db.delete(
    db.householdGamePoolReadsTable,
  )..where((t) => whose(t.householdId, t.userId))).go();
}
