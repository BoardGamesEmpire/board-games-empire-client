import 'dart:io';

import 'package:drift/drift.dart'
    show
        ApplyInterceptor,
        DatabaseSchemaEntity,
        GeneratedDatabase,
        MigrationStrategy,
        Migrator,
        OnUpgrade,
        OpeningDetails,
        QueryExecutor,
        QueryInterceptor,
        Table,
        TableInfo,
        driftRuntimeOptions;
import 'package:drift/native.dart' show NativeDatabase;
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:drift_storage/src/databases/meta_database.dart';
import 'package:drift_storage/src/databases/migration_policy.dart';
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;
import 'package:storage_interface/storage_interface.dart';

void main() {
  group('guardAgainstDowngrade', () {
    test('throws SchemaDowngradeError when the on-disk version is newer', () {
      expect(
        () => guardAgainstDowngrade(2, 1),
        throwsA(
          isA<SchemaDowngradeError>()
              .having((e) => e.onDisk, 'onDisk', 2)
              .having((e) => e.supported, 'supported', 1),
        ),
      );
    });

    test('does not throw for a forward upgrade (from < to)', () {
      expect(() => guardAgainstDowngrade(1, 2), returnsNormally);
    });

    test('does not throw when versions match (from == to)', () {
      expect(() => guardAgainstDowngrade(1, 1), returnsNormally);
    });
  });

  // These invoke each database's *real* onUpgrade callback directly, proving
  // the shared guard is actually wired into both migration strategies. Drift
  // itself routes downgrades through onUpgrade with from > to; we don't retest
  // that framework behaviour, only that our callback refuses it.
  group('ServerDatabase migration', () {
    test('onUpgrade refuses a downgrade', () async {
      final db = inMemoryServerDatabase();
      addTearDown(db.close);
      await expectLater(
        db.migration.onUpgrade(db.createMigrator(), 2, 1),
        throwsA(isA<SchemaDowngradeError>()),
      );
    });
  });

  group('MetaDatabase migration', () {
    test('onUpgrade refuses a downgrade', () async {
      final db = MetaDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      await expectLater(
        db.migration.onUpgrade(db.createMigrator(), 2, 1),
        throwsA(isA<SchemaDowngradeError>()),
      );
    });
  });

  // #288: WAL is not supported by sqlite3-wasm, so the shared PRAGMA
  // block takes it as a parameter instead of asserting it for every
  // platform. File-backed rather than in-memory on purpose — a memory
  // database reports `journal_mode: memory` whatever it is asked for, so
  // it cannot tell the two branches apart.
  group('applyStandardPragmas journal mode (#288)', () {
    late Directory dir;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('bge_wal_test');
      addTearDown(() => dir.deleteSync(recursive: true));
    });

    Future<String> journalModeOf(ServerDatabase db) async {
      final row = await db.customSelect('PRAGMA journal_mode;').getSingle();
      return (row.data.values.first as String).toLowerCase();
    }

    Future<bool> foreignKeysOn(ServerDatabase db) async {
      final row = await db.customSelect('PRAGMA foreign_keys;').getSingle();
      // SQLite reports this as 0/1; drift surfaces it as an int.
      return (row.data.values.first as int) == 1;
    }

    ServerDatabase openAt(String name, {required bool wal}) {
      final db = ServerDatabase(
        NativeDatabase(File('${dir.path}/$name')),
        enableWriteAheadLog: wal,
      );
      addTearDown(db.close);
      return db;
    }

    test('defaults to WAL, as the native executor needs', () async {
      final db = openAt('wal.db', wal: true);

      expect(await journalModeOf(db), 'wal');
      expect(await foreignKeysOn(db), isTrue);
    });

    test('enableWriteAheadLog: false leaves the journal mode alone — and still '
        'enforces foreign keys, which every platform honours', () async {
      final db = openAt('no_wal.db', wal: false);

      expect(await journalModeOf(db), isNot('wal'));
      expect(await foreignKeysOn(db), isTrue);
    });
  });

  // Invokes the database's real `beforeOpen` directly on an open, intercepted
  // database. drift runs `beforeOpen`'s statements on the inner executor, past
  // any interceptor, so opening through an interceptor never sees them.
  group(
    'beforeOpen writes user_version only when the version changes (#608)',
    () {
      Future<(ServerDatabase, _CustomStatementLog)> openLogged() async {
        final log = _CustomStatementLog();
        final db = ServerDatabase(NativeDatabase.memory().interceptWith(log));
        addTearDown(db.close);
        await db.customSelect('SELECT 1').get();
        log.statements.clear();
        return (db, log);
      }

      test('a version change writes it through a custom statement', () async {
        final (db, log) = await openLogged();

        await db.migration.beforeOpen!(const OpeningDetails(18, 19));

        expect(log.statements, contains('PRAGMA user_version = 19'));
      });

      test('an unchanged version writes none', () async {
        final (db, log) = await openLogged();

        await db.migration.beforeOpen!(const OpeningDetails(19, 19));

        expect(
          log.statements.where((s) => s.contains('user_version')),
          isEmpty,
        );
      });
    },
  );

  // #1225: drift runs no transaction around an upgrade. Without one, a step
  // whose statement committed before the app stopped leaves the old version
  // over a changed schema; the next open runs the step again, and a rename or
  // an added column fails, so the database never opens. A step that throws
  // stands in for the app stopping. Both stop the transaction before it
  // commits, and SQLite rolls back either.
  group('an upgrade commits its steps and its version together (#1225)', () {
    late Directory dir;
    late String path;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('bge_upgrade_test');
      addTearDown(() => dir.deleteSync(recursive: true));
      path = '${dir.path}/steps.db';
      final warned = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      addTearDown(
        () => driftRuntimeOptions.dontWarnAboutMultipleDatabases = warned,
      );
    });

    _StepsDatabase openAt(int version, {OnUpgrade? steps}) =>
        _StepsDatabase(NativeDatabase(File(path)), version, steps);

    // Read past drift, so reading opens nothing and runs no migration.
    int storedVersion() {
      final raw = sqlite3.open(path);
      try {
        return raw.select('PRAGMA user_version').single.values.single! as int;
      } finally {
        raw.close();
      }
    }

    List<String> columnsOfT() {
      final raw = sqlite3.open(path);
      try {
        return [
          for (final row in raw.select('PRAGMA table_info(t)'))
            row['name']! as String,
        ];
      } finally {
        raw.close();
      }
    }

    Future<void> renameAToB(Migrator m) =>
        m.database.customStatement('ALTER TABLE t RENAME COLUMN a TO b');

    setUp(() async {
      final v1 = openAt(1);
      await v1.customStatement('CREATE TABLE t (a INTEGER)');
      await v1.customStatement('INSERT INTO t (a) VALUES (7)');
      await v1.close();
    });

    test('a step stopped after its first statement changes nothing', () async {
      final stopped = openAt(
        2,
        steps: (m, from, to) async {
          await renameAToB(m);
          throw StateError('stopped');
        },
      );
      await expectLater(
        stopped.customSelect('SELECT 1').get(),
        throwsA(isA<StateError>()),
      );
      await stopped.close();

      expect(storedVersion(), 1);
      expect(columnsOfT(), ['a']);
    });

    test(
      'the next open, with the step whole, upgrades and keeps rows',
      () async {
        final stopped = openAt(
          2,
          steps: (m, from, to) async {
            await renameAToB(m);
            throw StateError('stopped');
          },
        );
        await expectLater(
          stopped.customSelect('SELECT 1').get(),
          throwsA(isA<StateError>()),
        );
        await stopped.close();

        final next = openAt(2, steps: (m, from, to) => renameAToB(m));
        final rows = await next.customSelect('SELECT b FROM t').get();
        await next.close();

        expect(rows.map((r) => r.read<int>('b')), [7]);
        expect(storedVersion(), 2);
        expect(columnsOfT(), ['b']);
      },
    );

    test('foreign keys are off while the steps run', () async {
      int? seen;
      final db = openAt(
        2,
        steps: (m, from, to) async {
          final row = await m.database
              .customSelect('PRAGMA foreign_keys')
              .getSingle();
          seen = row.data.values.single as int;
        },
      );
      await db.customSelect('SELECT 1').get();
      await db.close();

      expect(seen, 0);
    });
  });
}

/// A database with no tables of its own whose upgrade runs [steps] through the
/// shared [bgeMigrationStrategy], so a test can give it any step.
class _StepsDatabase extends GeneratedDatabase {
  _StepsDatabase(super.executor, this.schemaVersion, this.steps);

  @override
  final int schemaVersion;

  final OnUpgrade? steps;

  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];

  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => const [];

  @override
  MigrationStrategy get migration =>
      bgeMigrationStrategy(steps: steps, enableWriteAheadLog: false);
}

/// Records every `runCustom` statement a database runs.
class _CustomStatementLog extends QueryInterceptor {
  final statements = <String>[];

  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    statements.add(statement);
    return executor.runCustom(statement, args);
  }
}
