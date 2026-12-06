import 'package:drift/drift.dart';
import 'package:drift_storage/src/databases/migration_policy.dart';
import 'package:drift_storage/src/tables/game_image_tables.dart';

part 'game_image_database.g.dart';

/// The game images this device keeps for one server (#449): a cache, in a
/// file of its own that holds nothing else.
///
/// Not part of the server's database: the operating system may delete a
/// cache directory, a file that won't open is replaced rather than repaired,
/// and nothing here is worth migrating. Each user reads it through a
/// `GameImageCacheImpl`.
///
/// ## Construction
///
/// The executor is injected, as for `ServerDatabase`. Production opens it
/// encrypted, under the server's key, one file per server.
///
/// ## Migrations
///
/// None, by design, and no schema history: it isn't in `build.yaml`'s
/// `databases:`. A new file runs `PRAGMA auto_vacuum = INCREMENTAL` before
/// its first table, so eviction can give pages back to the file. Any other
/// schema version, older or newer, drops every table and creates the current
/// schema: a downgrade is wiped too, not refused as `bgeMigrationStrategy()`
/// refuses one. `beforeOpen` applies the standard PRAGMAs. See
/// `MIGRATIONS.md`.
@DriftDatabase(tables: [GameImages, GameImageAccess])
class GameImageDatabase extends _$GameImageDatabase {
  GameImageDatabase(super.e);

  @override
  int get schemaVersion => 1;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      // Only takes effect before the file's first table.
      await customStatement('PRAGMA auto_vacuum = INCREMENTAL');
      await m.createAll();
    },
    // drift calls this on a downgrade as well.
    onUpgrade: (m, from, to) => transaction(() async {
      final entities = await customSelect(
        "SELECT type, name FROM sqlite_master WHERE type IN ('table', 'view') "
        "AND name NOT LIKE 'sqlite_%'",
      ).get();
      for (final entity in entities) {
        final type = entity.read<String>('type') == 'view' ? 'VIEW' : 'TABLE';
        final name = entity.read<String>('name').replaceAll('"', '""');
        await customStatement('DROP $type IF EXISTS "$name"');
      }
      await m.createAll();
    }),
    beforeOpen: (details) => applyStandardPragmas(),
  );

  /// Deletes the images last used before [cutoff], least recently used
  /// first, and their access rows.
  ///
  /// With [maxBytes], stops once the images deleted total at least that, or
  /// at [maxEvictedRows] images, whichever comes first; the rest go at a
  /// later call. A delete walks every page of each image's bytes, so an
  /// unbounded one can take seconds over a full cache.
  Future<void> evictUnusedBefore(DateTime cutoff, {int? maxBytes}) async {
    final unused = gameImages.lastUsedAt.julianday.isSmallerThan(
      Variable<DateTime>(cutoff).julianday,
    );
    if (maxBytes == null) {
      await (delete(gameImages)..where((_) => unused)).go();
    } else {
      final rows =
          await (selectOnly(gameImages)
                ..addColumns([gameImages.url, gameImages.byteLength])
                ..where(unused)
                ..orderBy([
                  OrderingTerm.asc(gameImages.lastUsedAt.julianday),
                  OrderingTerm.asc(gameImages.rowId),
                ])
                ..limit(maxEvictedRows))
              .get();
      var deleted = 0;
      final evicted = <String>[];
      for (final row in rows) {
        if (deleted >= maxBytes) break;
        evicted.add(row.read(gameImages.url)!);
        deleted += row.read(gameImages.byteLength)!;
      }
      if (evicted.isEmpty) return;
      await (delete(gameImages)..where((t) => t.url.isIn(evicted))).go();
    }
    await _returnFreePages();
  }

  /// The most images one bounded [evictUnusedBefore] deletes, so the
  /// statement stays well inside SQLite's limit on bound values.
  static const maxEvictedRows = 1000;

  /// Deletes the least recently used images, and their access rows, until
  /// the images left total at most [maxTotalBytes].
  ///
  /// Ties on `last_used_at` go by rowid, oldest first.
  Future<void> evictToFit(int maxTotalBytes) async {
    final rows =
        await (selectOnly(gameImages)
              ..addColumns([gameImages.url, gameImages.byteLength])
              ..orderBy([
                OrderingTerm.asc(gameImages.lastUsedAt.julianday),
                OrderingTerm.asc(gameImages.rowId),
              ]))
            .get();
    var total = rows.fold<int>(
      0,
      (sum, row) => sum + row.read(gameImages.byteLength)!,
    );
    final evicted = <String>[];
    for (final row in rows) {
      if (total <= maxTotalBytes) break;
      evicted.add(row.read(gameImages.url)!);
      total -= row.read(gameImages.byteLength)!;
    }
    if (evicted.isNotEmpty) {
      await (delete(gameImages)..where((t) => t.url.isIn(evicted))).go();
    }
    await _returnFreePages();
  }

  /// Gives the pages deletes freed back to the file, which only
  /// `auto_vacuum = INCREMENTAL` makes possible without a full `VACUUM`.
  /// Works inside a transaction.
  Future<void> _returnFreePages() =>
      customStatement('PRAGMA incremental_vacuum');
}
