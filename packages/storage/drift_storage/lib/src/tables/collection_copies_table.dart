import 'package:drift/drift.dart';

import 'package:drift_storage/src/tables/game_collection_table.dart';

/// A cached copy of a game in one of this device's collection entries (#1134):
/// the copies the owner holds, with what the owner alone reads about each.
///
/// **It holds owned copies only.** A copy the server has removed or taken back
/// is not cached; its history is read when it is opened. A copy the user has
/// removed on this device stays, with [removedAt] set, until the server
/// confirms that, so a removal that is refused can be undone. The copies of
/// an entry removed whole stay too, as they are: the removed entry hides
/// them.
///
/// - **[entryId] references `game_collections`, `ON DELETE CASCADE`.** A copy
///   means nothing without its entry, and an entry is deleted in several
///   places: a confirmed removal, a discarded add, a server id that replaces a
///   local one. An entry must therefore never be written with a `REPLACE`,
///   which deletes the row first.
/// - **Indexed on [entryId].** Copies are read and replaced by entry, and
///   SQLite looks up an entry's copies on each delete of one. The primary key
///   can't find them.
/// - **No `user_id`.** A copy belongs to its entry's user, and every read joins
///   the entry.
///
/// An entry's `quantity` counts the copies it holds, and so it can be more than
/// the rows here: an entry cached before this table existed has none until a
/// read brings its copies.
///
/// What a copy cost, what it is worth, where and when it was acquired and its
/// note are the owner's alone, and never go into a log.
@TableIndex(name: 'collection_copies_entry_id_idx', columns: {#entryId})
class CollectionCopiesTable extends Table {
  /// The server's id, or for a copy added here and not yet confirmed
  /// ([isLocalOnly]) the id its add is queued under.
  TextColumn get id => text()();
  TextColumn get entryId => text().references(
    GameCollectionsTable,
    #id,
    onDelete: KeyAction.cascade,
  )();

  /// The copy's edition, null together when it names none.
  TextColumn get releaseId => text().nullable()();
  TextColumn get editionName => text().nullable()();
  IntColumn get releaseYear => integer().nullable()();

  /// `GameCondition`, by its wire name.
  TextColumn get condition => text().nullable()();

  /// A `PartialDate` in its wire form, at its own precision: `2019`, `2019-03`
  /// or `2019-03-02`. A `DateTime` would invent the parts the owner left out.
  TextColumn get acquiredOn => text().nullable()();
  TextColumn get acquiredFrom => text().nullable()();

  /// The smallest unit of [pricePaidCurrency]. Both are null or neither is, as
  /// for the current value.
  IntColumn get pricePaidAmount => integer().nullable()();
  TextColumn get pricePaidCurrency => text().nullable()();
  IntColumn get currentValueAmount => integer().nullable()();
  TextColumn get currentValueCurrency => text().nullable()();
  TextColumn get note => text().nullable()();

  /// When the user removed the copy on this device, set only while a removal
  /// of this copy is queued. The copy is out of the collection, and out of
  /// its entry's `quantity`, from then on.
  ///
  /// The removal of its whole entry does not set it. The tombstone hides the
  /// entry's copies, and keeps them and the quantity that counts them, for a
  /// discard of the removal to bring back.
  DateTimeColumn get removedAt => dateTime().nullable()();

  /// True while the copy's add has yet to be confirmed by the server.
  BoolColumn get isLocalOnly => boolean().withDefault(const Constant(false))();

  /// Null for a copy whose date this build could not read.
  DateTimeColumn get createdAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  String get tableName => 'collection_copies';
}
