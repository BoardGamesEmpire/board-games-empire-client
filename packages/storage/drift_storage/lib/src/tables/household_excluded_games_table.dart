import 'package:drift/drift.dart';

import 'package:drift_storage/src/tables/household_members_table.dart';

/// One of a member's own excluded games in one household, as this device holds
/// it (#493): an entry of their collection they keep out of the household's
/// game pool, with the reason they gave and the game summary to show.
///
/// - **[memberId] references `household_members`, `ON DELETE CASCADE` and
///   `ON UPDATE CASCADE`.** The rows are the member's own, so they go with
///   their member row: when they leave or are removed, when the household goes
///   from the cache, and with the rest of the server's cache. A member row must
///   therefore never be written with a `REPLACE`, which deletes it first. A
///   roster write that gives the row the server's new id for the membership,
///   as after a rejoin, moves the rows with it rather than failing. Where a
///   removal and a rejoin are seen only as that id change, the old
///   membership's `excluded` rows, and the member row's
///   `excluded_games_read_at`, carry over to the new one until the next
///   refresh of its excluded games deletes the rows the server no longer
///   lists.
/// - **[collectionEntryId] references nothing.** The entry may be one added
///   here and not yet confirmed, and its add's acknowledgement moves it to the
///   server's id, which this column then follows.
/// - **Keyed on `(member_id, collection_entry_id)`**: one row per entry for
///   each membership. The key leads with [memberId], so it serves the foreign
///   key's lookups.
///
/// The reason is the member's own note, and never goes into a log.
class HouseholdExcludedGamesTable extends Table {
  TextColumn get memberId => text().references(
    HouseholdMembersTable,
    #id,
    onDelete: KeyAction.cascade,
    onUpdate: KeyAction.cascade,
  )();

  /// The household of the member row, which the row is read back under.
  TextColumn get householdId => text()();
  TextColumn get collectionEntryId => text()();
  TextColumn get gameId => text()();
  TextColumn get title => text()();
  TextColumn get thumbnail => text().nullable()();
  TextColumn get platformGameId => text()();
  TextColumn get reason => text().nullable()();

  /// When the server excluded it, as it last said; null while the server
  /// holds no exclusion of it, as for one excluded here and not yet sent.
  DateTimeColumn get excludedAt => dateTime().nullable()();

  /// `ExcludedGameState`, by name.
  TextColumn get state => text()();

  @override
  Set<Column> get primaryKey => {memberId, collectionEntryId};

  @override
  String get tableName => 'household_excluded_games';
}
