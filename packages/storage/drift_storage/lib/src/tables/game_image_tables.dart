import 'package:drift/drift.dart';

/// Each game image this device keeps for one server, once per URL however
/// many users read it (#449).
///
/// Who may read an image is [GameImageAccess]'s rows, not this table's.
///
/// - **Indexed on `julianday(last_used_at)`**, the order eviction reads in.
///   Every DateTime comparison here goes through `JULIANDAY` (see
///   `build.yaml`), and SQLite uses an index on the column itself for
///   neither that sort nor that comparison.
/// - **The index also holds `byte_length` and `url`**, so the total a write
///   checks against the cap, and eviction's walk from the least recently
///   used, read only the index. Without them, each would read every row, and
///   a row holding a large blob spans many pages.
/// - **[bytes] is the last column**, so a read of any other column stops
///   before the blob's pages.
/// - **Not `WITHOUT ROWID`**: eviction breaks a tie on `last_used_at` by
///   rowid.
@DataClassName('GameImageData')
@TableIndex.sql(
  'CREATE INDEX game_images_last_used_at_idx '
  'ON game_images (julianday(last_used_at), byte_length, url)',
)
class GameImages extends Table {
  TextColumn get url => text()();

  /// The length of [bytes], kept so eviction can total them from the index
  /// without reading a blob.
  IntColumn get byteLength => integer()();

  TextColumn get etag => text().nullable()();
  TextColumn get lastModified => text().nullable()();

  /// The host's `Cache-Control: max-age`, in seconds, when it sent one.
  IntColumn get maxAgeSeconds => integer().nullable()();

  /// When these bytes were fetched.
  DateTimeColumn get fetchedAt => dateTime()();

  /// When the host last sent these bytes or said they were unchanged.
  DateTimeColumn get checkedAt => dateTime()();

  /// When a user last read the image, moved at most once a day
  /// (`GameImageCacheImpl.lastUsedResolution`), so a read rarely writes.
  DateTimeColumn get lastUsedAt => dateTime()();

  /// The image as fetched, not decoded or resized. Last, so reading any
  /// other column stops short of it.
  BlobColumn get bytes => blob()();

  @override
  Set<Column> get primaryKey => {url};

  @override
  String get tableName => 'game_images';
}

/// Which users each game image was written for (#449): one row per user and
/// URL.
///
/// A read returns an image only to a user with a row here, so one user can't
/// read an image another user's session fetched. Deleting an image deletes
/// its rows (`ON DELETE CASCADE`).
///
/// **Indexed on [url].** The primary key leads with [userId], so it can't
/// find an image's rows, which SQLite looks up for every image eviction
/// deletes. Without the index, each lookup scans the whole table.
@TableIndex(name: 'game_image_access_url_idx', columns: {#url})
class GameImageAccess extends Table {
  TextColumn get userId => text()();
  TextColumn get url =>
      text().references(GameImages, #url, onDelete: KeyAction.cascade)();

  @override
  Set<Column> get primaryKey => {userId, url};

  @override
  String get tableName => 'game_image_access';
}
