import 'package:drift/drift.dart';

import 'package:drift_storage/src/tables/household_table.dart';

// Each household's game pool as one user last read it whole (#492). Every row
// carries [userId], the signed-in viewer the server answered: the game pool
// it sends holds only the entries the caller can read, so one user's copy is
// never another's. Users signed in to the same server here each keep their
// own.
//
// - **Each references `households`, `ON DELETE CASCADE`.** A game pool means
//   nothing without its household. The household repository still deletes the
//   viewer's copy itself where it removes their membership, and every copy
//   before it deletes a household.
// - **Indexed on `household_id`.** The keys lead with [userId], so they can't
//   find a household's rows, which SQLite's foreign key check looks up on
//   every delete of a household.
// - **A refresh replaces all three for one user and household in one
//   transaction**, so a reader never sees half of a game pool.

/// That [userId] has stored [householdId]'s whole game pool, and when (#492).
///
/// No row means none has been read: the game pool reads as null, not empty.
@TableIndex(
  name: 'household_game_pool_reads_household_id_idx',
  columns: {#householdId},
)
class HouseholdGamePoolReadsTable extends Table {
  TextColumn get userId => text()();
  TextColumn get householdId =>
      text().references(HouseholdsTable, #id, onDelete: KeyAction.cascade)();

  /// When the stored game pool was read, by the server-corrected clock.
  DateTimeColumn get readAt => dateTime()();

  @override
  Set<Column> get primaryKey => {userId, householdId};

  @override
  String get tableName => 'household_game_pool_reads';
}

/// One game in a household's game pool, as [userId] last read it (#492).
@TableIndex(
  name: 'household_game_pool_games_household_id_idx',
  columns: {#householdId},
)
class HouseholdGamePoolGamesTable extends Table {
  TextColumn get userId => text()();
  TextColumn get householdId =>
      text().references(HouseholdsTable, #id, onDelete: KeyAction.cascade)();
  TextColumn get gameId => text()();
  TextColumn get title => text()();
  TextColumn get thumbnail => text().nullable()();

  /// The game's place in the server's order, from 0.
  IntColumn get position => integer()();

  @override
  Set<Column> get primaryKey => {userId, householdId, gameId};

  @override
  String get tableName => 'household_game_pool_games';
}

/// One collection entry that puts a game in a household's game pool, and the
/// member who owns it, as [userId] last read it (#492).
///
/// [ownerUserId] is the owner's user id; [userId] is the viewer's, as on the
/// other two tables. The key's foreign key to its game lives in
/// [customConstraints]: its game's key has three columns. Its prefix is that
/// key, so the primary key's index serves the check.
class HouseholdGamePoolOwnersTable extends Table {
  TextColumn get userId => text()();
  TextColumn get householdId => text()();
  TextColumn get gameId => text()();
  TextColumn get collectionEntryId => text()();
  TextColumn get memberId => text()();
  TextColumn get ownerUserId => text()();

  /// The owner's account name, display name and avatar, null where the
  /// server sent none.
  TextColumn get username => text().nullable()();
  TextColumn get displayName => text().nullable()();
  TextColumn get avatarUrl => text().nullable()();
  TextColumn get platformId => text()();
  TextColumn get platformName => text()();

  /// The owner's place among the game's owners in the server's order, from 0.
  IntColumn get position => integer()();

  @override
  Set<Column> get primaryKey => {
    userId,
    householdId,
    gameId,
    collectionEntryId,
  };

  @override
  List<String> get customConstraints => const [
    // drift_dev reads a literal here, and leaves a named constant out of the
    // schema without an error, so the adjacent strings stay.
    // ignore: no_adjacent_strings_in_list
    'FOREIGN KEY (user_id, household_id, game_id) '
        'REFERENCES household_game_pool_games (user_id, household_id, game_id) '
        'ON DELETE CASCADE',
  ];

  @override
  String get tableName => 'household_game_pool_owners';
}
