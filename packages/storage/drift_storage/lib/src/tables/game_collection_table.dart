import 'package:drift/drift.dart';

import 'package:drift_storage/src/tables/platform_game_table.dart';

/// Indexed on [platformGameId] as well as [userId]: SQLite checks
/// `platform_games`' foreign key from the parent side on every full
/// platform-game write and every delete, and scans this table without it
/// (#471).
@TableIndex(name: 'game_collections_user_idx', columns: {#userId})
@TableIndex(
  name: 'game_collections_platform_game_id_idx',
  columns: {#platformGameId},
)
@TableIndex.sql(
  'CREATE UNIQUE INDEX game_collections_user_pgame_medium_unique_idx '
  'ON game_collections (user_id, platform_game_id, medium) '
  'WHERE deleted_at IS NULL',
)
class GameCollectionsTable extends Table {
  TextColumn get id => text()();
  TextColumn get userId => text()();
  TextColumn get platformGameId => text().references(PlatformGamesTable, #id)();
  TextColumn get medium => text()();

  /// How many copies the user owns, as the server last counted them and the
  /// changes made here since have moved it. `collection_copies` may hold fewer
  /// (#1134).
  IntColumn get quantity => integer().withDefault(const Constant(1))();
  IntColumn get rating => integer().nullable()();
  IntColumn get playCount => integer().nullable()();
  BoolColumn get playAgain => boolean().nullable()();
  BoolColumn get favorite => boolean().nullable()();
  TextColumn get comment => text().nullable()();
  DateTimeColumn get lastPlayed => dateTime().nullable()();
  DateTimeColumn get lastUpdated => dateTime().nullable()();

  BoolColumn get isDirty => boolean().withDefault(const Constant(false))();
  BoolColumn get isLocalOnly => boolean().withDefault(const Constant(false))();

  /// Soft-delete tombstone. Non-null means the entry is awaiting purge
  /// after the sync engine confirms the remote delete. The partial
  /// unique index excludes tombstones from the uniqueness constraint,
  /// so a user can resurrect a previously deleted entry by inserting a
  /// fresh row with the same (user_id, platform_game_id, medium).
  DateTimeColumn get deletedAt => dateTime().nullable()();

  /// The server's last copy of this entry, as encoded JSON, kept while the
  /// entry has queued changes the server hasn't seen (#548). Null when there is
  /// none to keep: an entry with nothing queued, or one cached before the
  /// column existed.
  TextColumn get serverCopy => text().nullable()();

  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  String get tableName => 'game_collections';
}
