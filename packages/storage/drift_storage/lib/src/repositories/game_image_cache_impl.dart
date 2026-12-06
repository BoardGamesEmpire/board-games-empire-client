import 'package:drift/drift.dart';
import 'package:drift_storage/src/databases/game_image_database.dart';
import 'package:drift_storage/src/repositories/watch_disposal.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:interfaces/repositories.dart';

/// One user's [GameImageCache] over a server's [GameImageDatabase] (#449).
///
/// Every read is limited to images with an access row for its user, so one
/// user can't read an image only another user's session fetched. Two users
/// who write the same URL share one stored copy, the latest written.
///
/// - **Eviction.** A write that takes the stored images over
///   [maxTotalBytes] evicts the least recently used down to it, in the
///   write's transaction. Images unused for [unusedFor] are evicted each
///   time the server is activated, when `GameImageCacheScopeInstaller`
///   opens the database.
/// - **`last_used_at` moves at most once per [lastUsedResolution]**, so
///   drawing a cover rarely writes.
///
/// It vends no streams, but takes [WatchDisposal] so the user-session scope
/// closes it with the rest (#254): after `onDispose()` its methods throw
/// [StateError], so a departed user's instance can't read or write.
class GameImageCacheImpl with WatchDisposal implements GameImageCache {
  GameImageCacheImpl(
    this._db, {
    required this._userId,
    DateTime Function()? now,
    @visibleForTesting this.maxTotalBytes = defaultMaxTotalBytes,
  }) : _now = now ?? DateTime.now;

  final GameImageDatabase _db;
  final String _userId;
  final DateTime Function() _now;

  /// The most the stored images may total, in bytes.
  final int maxTotalBytes;

  static const int defaultMaxTotalBytes = 256 * 1024 * 1024;

  /// How long an image may go unread before it is evicted.
  static const unusedFor = Duration(days: 90);

  /// How far a read lets `last_used_at` fall behind before it moves it.
  static const lastUsedResolution = Duration(days: 1);

  @override
  String get disposedRepositoryName => 'GameImageCache';

  DateTime _utcNow() => _now().toUtc();

  Expression<bool> _readable($GameImagesTable t) => existsQuery(
    _db.select(_db.gameImageAccess)
      ..where((a) => a.url.equalsExp(t.url) & a.userId.equals(_userId)),
  );

  @override
  Future<StoredGameImage?> read(String url) async {
    checkNotDisposed();
    final row = await (_db.select(
      _db.gameImages,
    )..where((t) => t.url.equals(url) & _readable(t))).getSingleOrNull();
    if (row == null) return null;

    final now = _utcNow();
    if (now.difference(row.lastUsedAt) >= lastUsedResolution) {
      await (_db.update(_db.gameImages)..where((t) => t.url.equals(url))).write(
        GameImagesCompanion(lastUsedAt: Value(now)),
      );
    }
    return StoredGameImage(
      bytes: row.bytes,
      checkedAt: row.checkedAt,
      etag: row.etag,
      lastModified: row.lastModified,
      maxAge: row.maxAgeSeconds == null
          ? null
          : Duration(seconds: row.maxAgeSeconds!),
    );
  }

  @override
  Future<void> write(
    String url,
    Uint8List bytes, {
    String? etag,
    String? lastModified,
    Duration? maxAge,
  }) async {
    checkNotDisposed();
    if (bytes.length > GameImageCache.maxStoredBytes) {
      throw ArgumentError.value(
        bytes.length,
        'bytes.length',
        'is over GameImageCache.maxStoredBytes '
            '(${GameImageCache.maxStoredBytes})',
      );
    }
    final now = _utcNow();
    await _db.transaction(() async {
      await _db
          .into(_db.gameImages)
          .insertOnConflictUpdate(
            GameImagesCompanion.insert(
              url: url,
              bytes: bytes,
              byteLength: bytes.length,
              etag: Value(etag),
              lastModified: Value(lastModified),
              maxAgeSeconds: Value(maxAge?.inSeconds),
              fetchedAt: now,
              checkedAt: now,
              lastUsedAt: now,
            ),
          );
      await _db
          .into(_db.gameImageAccess)
          .insert(
            GameImageAccessCompanion.insert(userId: _userId, url: url),
            mode: InsertMode.insertOrIgnore,
          );

      final total = _db.gameImages.byteLength.sum();
      final stored = await (_db.selectOnly(
        _db.gameImages,
      )..addColumns([total])).map((row) => row.read(total) ?? 0).getSingle();
      if (stored > maxTotalBytes) {
        await _db.evictToFit(maxTotalBytes);
      }
    });
  }

  @override
  Future<void> recordCheck(
    String url, {
    String? etag,
    String? lastModified,
    Duration? maxAge,
  }) async {
    checkNotDisposed();
    await (_db.update(
      _db.gameImages,
    )..where((t) => t.url.equals(url) & _readable(t))).write(
      GameImagesCompanion(
        checkedAt: Value(_utcNow()),
        // A 304 updates the headers it carries; the rest stay (#449).
        etag: Value.absentIfNull(etag),
        lastModified: Value.absentIfNull(lastModified),
        maxAgeSeconds: Value.absentIfNull(maxAge?.inSeconds),
      ),
    );
  }
}
