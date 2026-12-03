import 'package:drift/drift.dart';
import 'package:storage_interface/storage_interface.dart';

/// Refuses a schema *downgrade*.
///
/// Drift invokes `onUpgrade` for both upgrades and downgrades. When the
/// on-disk version ([from]) is newer than the version this client supports
/// ([to]) there is no safe path forward — running migrations backwards is
/// impossible and would risk data loss. This throws [SchemaDowngradeError] so
/// the app layer can refuse to open the database and surface a localized
/// message. See `MIGRATIONS.md`.
///
/// A no-op for upgrades (`from < to`) and no-change opens (`from == to`).
void guardAgainstDowngrade(int from, int to) {
  if (from > to) {
    throw SchemaDowngradeError(onDisk: from, supported: to);
  }
}

/// Shared migration defaults for every BGE database.
extension BgeMigrationDefaults on GeneratedDatabase {
  /// Enables foreign-key enforcement — SQLite defaults to OFF and otherwise
  /// silently ignores `REFERENCES` constraints — and, where the platform
  /// supports it, switches to WAL journalling for better concurrent
  /// read/write throughput.
  ///
  /// Called from `beforeOpen`, which drift runs *after* any migration. That
  /// ordering is deliberate: migrations must run with foreign keys disabled
  /// (see `MIGRATIONS.md`), and re-enabling them here is the single, shared
  /// place that invariant is honoured.
  ///
  /// ## Why WAL is a parameter (#288)
  ///
  /// **sqlite3-wasm does not support WAL**, so a web database must not ask
  /// for it. Measured against drift 2.34 on `sharedIndexedDb`, the statement
  /// does not throw — `journal_mode` simply stays `delete` — so this
  /// parameter is not load-bearing for correctness today. It exists because
  /// the alternative is a shared invariant that is quietly false on one of
  /// the platforms it claims to cover, and whose silence depends on a
  /// SQLite implementation detail nobody here controls.
  ///
  /// [enableWriteAheadLog] is therefore supplied by the database's owner —
  /// the one thing that knows which executor it was handed — rather than
  /// probed for at runtime. `foreign_keys` stays unconditional: it is
  /// honoured on every platform.
  Future<void> applyStandardPragmas({bool enableWriteAheadLog = true}) async {
    await customStatement('PRAGMA foreign_keys = ON');
    if (enableWriteAheadLog) {
      await customStatement('PRAGMA journal_mode = WAL');
    }
  }

  /// Builds the standard BGE [MigrationStrategy]: create all tables on first
  /// open, refuse schema downgrades, then apply the standard PRAGMAs after any
  /// migration.
  ///
  /// Databases should build their [MigrationStrategy] with this rather than
  /// assembling one by hand, so the downgrade guard and PRAGMA setup can't be
  /// forgotten or wired inconsistently.
  ///
  /// [steps] runs *after* [guardAgainstDowngrade] on upgrade — pass the
  /// generated `stepByStep(...)` dispatcher once a schema version exists (see
  /// `MIGRATIONS.md`). Leave it null while `schemaVersion` is 1.
  ///
  /// [enableWriteAheadLog] is passed through to [applyStandardPragmas]; a
  /// web (drift/wasm) database must pass `false`. See that method for why
  /// this is the owner's decision rather than a runtime probe.
  ///
  /// drift sets `user_version` after `beforeOpen`, and on web IndexedDB
  /// storage nothing flushes that write, so a page that leaves without a
  /// later write reloads at version 0 over a full schema. `beforeOpen` writes
  /// the version itself through `customStatement`, which does flush, when it
  /// changes. It runs only after `onCreate` / `onUpgrade` succeed, so it
  /// never records a version a failed step didn't reach (#608).
  ///
  /// On upgrade, [steps] and the new `user_version` run in one transaction
  /// (#1225). drift wraps none around `onUpgrade`, so a step stopped after its
  /// first statement committed would otherwise leave the old version over a
  /// changed schema, and the next open would run the step again and fail. The
  /// steps need no `PRAGMA foreign_keys = OFF`, which does nothing inside a
  /// transaction anyway: foreign keys stay off until [applyStandardPragmas]
  /// runs in `beforeOpen`, after the steps.
  MigrationStrategy bgeMigrationStrategy({
    OnUpgrade? steps,
    bool enableWriteAheadLog = true,
  }) {
    return MigrationStrategy(
      onCreate: (m) async {
        await m.createAll();
      },
      onUpgrade: (m, from, to) async {
        guardAgainstDowngrade(from, to);
        if (steps == null) return;
        // One transaction, so the steps and the version land together or not
        // at all (#1225). SQLite keeps user_version in the file's header, so
        // the PRAGMA commits and rolls back with the steps.
        await transaction(() async {
          await steps(m, from, to);
          await customStatement('PRAGMA user_version = $to');
        });
      },
      beforeOpen: (details) async {
        if (details.versionBefore != details.versionNow) {
          await customStatement('PRAGMA user_version = ${details.versionNow}');
        }
        await applyStandardPragmas(enableWriteAheadLog: enableWriteAheadLog);
      },
    );
  }
}
