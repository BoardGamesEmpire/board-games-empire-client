import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:drift_storage/src/databases/game_image_database.dart';
import 'package:flutter_test/flutter_test.dart';

/// The same database, as a build with a different schema version sees it.
class _GameImageDatabaseAtVersion extends GameImageDatabase {
  _GameImageDatabaseAtVersion(super.e, this.schemaVersion);

  @override
  final int schemaVersion;
}

final _t0 = DateTime.utc(2026, 12, 5, 12);

GameImagesCompanion _image(String url, {int length = 100, DateTime? usedAt}) =>
    GameImagesCompanion.insert(
      url: url,
      bytes: Uint8List(length),
      byteLength: length,
      fetchedAt: _t0,
      checkedAt: _t0,
      lastUsedAt: usedAt ?? _t0,
    );

Future<void> _insertWithAccess(
  GameImageDatabase db,
  String url, {
  int length = 100,
  DateTime? usedAt,
}) async {
  await db
      .into(db.gameImages)
      .insert(_image(url, length: length, usedAt: usedAt));
  await db
      .into(db.gameImageAccess)
      .insert(GameImageAccessCompanion.insert(userId: 'user-a', url: url));
}

Future<int> _pragma(GameImageDatabase db, String name) async {
  final row = await db.customSelect('PRAGMA $name').getSingle();
  return row.data.values.single as int;
}

void main() {
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('game_image_database_test');
    file = File('${dir.path}/game_images.db');
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('creates with incremental auto_vacuum', () async {
    final db = GameImageDatabase(NativeDatabase(file));
    addTearDown(db.close);

    expect(await _pragma(db, 'auto_vacuum'), 2);
  });

  test('a schema version change wipes the tables', () async {
    final v1 = GameImageDatabase(NativeDatabase(file));
    await _insertWithAccess(v1, 'https://img.example/a.png');
    await v1.close();

    final v2 = _GameImageDatabaseAtVersion(NativeDatabase(file), 2);
    addTearDown(v2.close);

    expect(await v2.select(v2.gameImages).get(), isEmpty);
    expect(await v2.select(v2.gameImageAccess).get(), isEmpty);
    // Still the same file, so still incremental.
    expect(await _pragma(v2, 'auto_vacuum'), 2);
    // And still usable.
    await _insertWithAccess(v2, 'https://img.example/b.png');
    expect(await v2.select(v2.gameImages).get(), hasLength(1));
  });

  test('a downgrade also wipes rather than refusing', () async {
    final v2 = _GameImageDatabaseAtVersion(NativeDatabase(file), 2);
    await _insertWithAccess(v2, 'https://img.example/a.png');
    await v2.close();

    final v1 = GameImageDatabase(NativeDatabase(file));
    addTearDown(v1.close);

    expect(await v1.select(v1.gameImages).get(), isEmpty);
    expect(await v1.select(v1.gameImageAccess).get(), isEmpty);
  });

  test('deleting an image deletes its access rows', () async {
    final db = GameImageDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await _insertWithAccess(db, 'https://img.example/a.png');
    await _insertWithAccess(db, 'https://img.example/b.png');

    await (db.delete(
      db.gameImages,
    )..where((t) => t.url.equals('https://img.example/a.png'))).go();

    final access = await db.select(db.gameImageAccess).get();
    expect(access.map((r) => r.url), ['https://img.example/b.png']);
  });

  group('freed pages go back to the file', () {
    // File-backed and in WAL, as production is: what this proves is that
    // `PRAGMA incremental_vacuum` takes effect inside drift's transaction.
    const imageBytes = 64 * 1024;

    Future<GameImageDatabase> openWithThreeImages() async {
      final db = GameImageDatabase(NativeDatabase(file));
      for (final (i, url) in ['a', 'b', 'c'].indexed) {
        await _insertWithAccess(
          db,
          'https://img.example/$url.png',
          length: imageBytes,
          usedAt: _t0.add(Duration(hours: i)),
        );
      }
      return db;
    }

    test('by evictToFit, inside a transaction', () async {
      final db = await openWithThreeImages();
      addTearDown(db.close);
      expect(
        (await db.customSelect('PRAGMA journal_mode').getSingle()).data.values,
        ['wal'],
      );
      final pagesBefore = await _pragma(db, 'page_count');

      await db.transaction(() => db.evictToFit(2 * imageBytes));

      expect(
        (await db.select(db.gameImages).get()).map((r) => r.url),
        unorderedEquals([
          'https://img.example/b.png',
          'https://img.example/c.png',
        ]),
      );
      expect(await _pragma(db, 'freelist_count'), 0);
      expect(await _pragma(db, 'page_count'), lessThan(pagesBefore));
    });

    test('by evictUnusedBefore', () async {
      final db = await openWithThreeImages();
      addTearDown(db.close);
      final pagesBefore = await _pragma(db, 'page_count');

      await db.evictUnusedBefore(_t0.add(const Duration(minutes: 90)));

      expect(
        (await db.select(db.gameImages).get()).map((r) => r.url),
        ['https://img.example/c.png'],
      );
      expect(await _pragma(db, 'freelist_count'), 0);
      expect(await _pragma(db, 'page_count'), lessThan(pagesBefore));
    });

    test('by evictUnusedBefore with maxBytes, least recently used first, '
        'until the deleted reach it', () async {
      final db = await openWithThreeImages();
      addTearDown(db.close);
      final cutoff = _t0.add(const Duration(hours: 3));

      // Each image is over the budget alone: one goes, the oldest.
      await db.evictUnusedBefore(cutoff, maxBytes: 1);

      expect((await db.select(db.gameImages).get()).map((r) => r.url), [
        'https://img.example/b.png',
        'https://img.example/c.png',
      ]);
      expect(await _pragma(db, 'freelist_count'), 0);

      // The rest go at a later call.
      await db.evictUnusedBefore(cutoff, maxBytes: imageBytes + 1);

      expect(await db.select(db.gameImages).get(), isEmpty);
    });
  });
}
