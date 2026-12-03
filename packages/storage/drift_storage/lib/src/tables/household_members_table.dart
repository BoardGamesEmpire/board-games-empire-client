import 'package:drift/drift.dart';

import 'package:drift_storage/src/tables/household_table.dart';

@TableIndex(name: 'household_members_user_idx', columns: {#userId})
@TableIndex(
  name: 'household_members_household_user_unique_idx',
  columns: {#householdId, #userId},
  unique: true,
)
class HouseholdMembersTable extends Table {
  TextColumn get id => text()();
  TextColumn get userId => text()();
  TextColumn get householdId => text().references(HouseholdsTable, #id)();

  /// The member's collection sharing as the server last said.
  BoolColumn get collectionSharing =>
      boolean().withDefault(const Constant(true))();

  /// The collection sharing the member changed to on this device, which the
  /// server has yet to confirm (#493); null when no change waits.
  ///
  /// Only the signed-in member's own row holds one, written by their own
  /// change, and only their reads show it. No roster or member write from the
  /// server touches it: the change settling clears it.
  BoolColumn get pendingCollectionSharing => boolean().nullable()();

  /// When the member's own excluded games in the household were last read
  /// whole from the server (#493); null until the first read. Only the
  /// signed-in member's own row holds one, and no roster or member write from
  /// the server touches it.
  DateTimeColumn get excludedGamesReadAt => dateTime().nullable()();
  TextColumn get roleName => text().nullable()();

  /// The member's account name, display name and avatar, as the household
  /// list embeds them (#304). All three are null on a row no hydrate has
  /// written yet, and the last two are also null for an account that has not
  /// set them.
  TextColumn get username => text().nullable()();
  TextColumn get displayName => text().nullable()();
  TextColumn get avatarUrl => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  String get tableName => 'household_members';
}
