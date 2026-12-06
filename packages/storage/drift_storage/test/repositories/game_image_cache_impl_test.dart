import 'dart:typed_data';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:drift_storage/src/databases/game_image_database.dart';
import 'package:drift_storage/src/repositories/game_image_cache_impl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/repositories.dart';

const _url = 'https://img.example/cover.png';
const _otherUrl = 'https://img.example/other.png';
final _t0 = DateTime.utc(2026, 12, 5, 12);

Uint8List _bytes(int length, [int fill = 1]) =>
    Uint8List(length)..fillRange(0, length, fill);

void main() {
  late GameImageDatabase db;
  late DateTime now;

  GameImageCacheImpl cacheFor(String userId, {int? maxTotalBytes}) =>
      maxTotalBytes == null
      ? GameImageCacheImpl(db, userId: userId, now: () => now)
      : GameImageCacheImpl(
          db,
          userId: userId,
          now: () => now,
          maxTotalBytes: maxTotalBytes,
        );

  Future<GameImageData> row(String url) =>
      (db.select(db.gameImages)..where((t) => t.url.equals(url))).getSingle();

  Future<List<String>> storedUrls() async =>
      (await db.select(db.gameImages).get()).map((r) => r.url).toList();

  setUp(() {
    db = GameImageDatabase(NativeDatabase.memory());
    now = _t0;
  });

  tearDown(() => db.close());

  test('a user reads only images written for them', () async {
    final a = cacheFor('user-a');
    final b = cacheFor('user-b');

    await a.write(_url, _bytes(10));
    // B has an image of its own, so B's refusal below rests on the URL's
    // access row and not on B having none at all.
    await b.write(_otherUrl, _bytes(10, 3));
    expect(await b.read(_url), isNull);

    await b.write(_url, _bytes(10, 2));
    // One row for the URL, shared by both users.
    expect(await storedUrls(), unorderedEquals([_url, _otherUrl]));
    expect((await b.read(_url))!.bytes, _bytes(10, 2));
    // A wrote the URL too, so A reads what is stored for it now.
    expect((await a.read(_url))!.bytes, _bytes(10, 2));
  });

  test('write upserts and keeps one row', () async {
    final cache = cacheFor('user-a');
    await cache.write(_url, _bytes(10), etag: '"v1"', maxAge: Duration.zero);

    now = _t0.add(const Duration(days: 2));
    await cache.write(_url, _bytes(20, 3), etag: '"v2"', lastModified: 'Tue');

    expect(await storedUrls(), [_url]);
    expect(await db.select(db.gameImageAccess).get(), hasLength(1));
    final stored = await row(_url);
    expect(stored.bytes, _bytes(20, 3));
    expect(stored.byteLength, 20);
    expect(stored.etag, '"v2"');
    expect(stored.lastModified, 'Tue');
    expect(stored.maxAgeSeconds, isNull);
    expect(stored.fetchedAt, now);
    expect(stored.checkedAt, now);
    expect(stored.lastUsedAt, now);
  });

  test('write refuses more than maxStoredBytes', () async {
    final cache = cacheFor('user-a');

    await expectLater(
      cache.write(_url, _bytes(GameImageCache.maxStoredBytes + 1)),
      throwsArgumentError,
    );
    expect(await storedUrls(), isEmpty);

    await cache.write(_url, _bytes(GameImageCache.maxStoredBytes));
    expect(await storedUrls(), [_url]);
  });

  test('read moves last_used_at only once a day', () async {
    final cache = cacheFor('user-a');
    await cache.write(_url, _bytes(10));

    now = _t0;
    expect(await cache.read(_url), isNotNull);
    now = _t0.add(const Duration(hours: 1));
    expect(await cache.read(_url), isNotNull);
    expect((await row(_url)).lastUsedAt, _t0);

    now = _t0.add(const Duration(hours: 25));
    expect(await cache.read(_url), isNotNull);
    expect((await row(_url)).lastUsedAt, now);
  });

  test('read returns what was written, checkedAt in UTC', () async {
    final cache = cacheFor('user-a');
    await cache.write(
      _url,
      _bytes(10),
      etag: '"v1"',
      lastModified: 'Mon',
      maxAge: const Duration(seconds: 600),
    );

    final stored = (await cache.read(_url))!;
    expect(stored.bytes, _bytes(10));
    expect(stored.checkedAt, _t0);
    expect(stored.checkedAt.isUtc, isTrue);
    expect(stored.etag, '"v1"');
    expect(stored.lastModified, 'Mon');
    expect(stored.maxAge, const Duration(seconds: 600));
  });

  test('recordCheck moves checked_at and validators, not bytes', () async {
    final cache = cacheFor('user-a');
    await cache.write(_url, _bytes(10), etag: '"v1"', lastModified: 'Mon');

    now = _t0.add(const Duration(days: 31));
    await cache.recordCheck(
      _url,
      etag: '"v2"',
      lastModified: 'Tue',
      maxAge: const Duration(days: 60),
    );

    final stored = await row(_url);
    expect(stored.bytes, _bytes(10));
    expect(stored.checkedAt, now);
    expect(stored.fetchedAt, _t0);
    expect(stored.lastUsedAt, _t0);
    expect(stored.etag, '"v2"');
    expect(stored.lastModified, 'Tue');
    expect(stored.maxAgeSeconds, const Duration(days: 60).inSeconds);
  });

  test('recordCheck keeps validators the 304 omits', () async {
    final cache = cacheFor('user-a');
    await cache.write(
      _url,
      _bytes(10),
      etag: '"v1"',
      lastModified: 'Mon',
      maxAge: const Duration(days: 60),
    );

    now = _t0.add(const Duration(days: 61));
    await cache.recordCheck(_url);

    var stored = await row(_url);
    expect(stored.checkedAt, now);
    expect(stored.etag, '"v1"');
    expect(stored.lastModified, 'Mon');
    expect(stored.maxAgeSeconds, const Duration(days: 60).inSeconds);

    // A header the 304 does carry replaces only its own value.
    await cache.recordCheck(_url, etag: '"v2"');

    stored = await row(_url);
    expect(stored.etag, '"v2"');
    expect(stored.lastModified, 'Mon');
    expect(stored.maxAgeSeconds, const Duration(days: 60).inSeconds);
  });

  test("recordCheck leaves an image the user wasn't given alone", () async {
    await cacheFor('user-a').write(_url, _bytes(10), etag: '"v1"');
    // B has an image of its own: access to one URL is not access to all.
    await cacheFor('user-b').write(_otherUrl, _bytes(10));

    now = _t0.add(const Duration(days: 31));
    await cacheFor('user-b').recordCheck(_url, etag: '"v2"');

    final stored = await row(_url);
    expect(stored.checkedAt, _t0);
    expect(stored.etag, '"v1"');
  });

  test('isDueAt uses 30 days, or max-age when longer', () {
    StoredGameImage checkedAtT0({Duration? maxAge}) =>
        StoredGameImage(bytes: _bytes(1), checkedAt: _t0, maxAge: maxAge);

    expect(
      checkedAtT0().isDueAt(_t0.add(const Duration(days: 30, seconds: 1))),
      isTrue,
    );
    expect(checkedAtT0().isDueAt(_t0.add(const Duration(days: 29))), isFalse);
    expect(
      checkedAtT0(
        maxAge: const Duration(days: 60),
      ).isDueAt(_t0.add(const Duration(days: 31))),
      isFalse,
    );
    expect(
      checkedAtT0(
        maxAge: const Duration(days: 1),
      ).isDueAt(_t0.add(const Duration(days: 29))),
      isFalse,
    );
  });

  test('evictToFit drops least recently used first', () async {
    final cache = cacheFor('user-a');
    for (final (i, name) in ['a', 'b', 'c'].indexed) {
      now = _t0.add(Duration(minutes: i));
      await cache.write('https://img.example/$name.png', _bytes(100));
    }
    // Read a day later, a moves past b and c: the oldest is now b, which is
    // neither the first written nor the lowest rowid.
    now = _t0.add(const Duration(days: 1));
    await cache.read('https://img.example/a.png');

    await db.evictToFit(250);

    expect(
      await storedUrls(),
      unorderedEquals([
        'https://img.example/a.png',
        'https://img.example/c.png',
      ]),
    );
  });

  test('evictToFit breaks a tie on last_used_at by rowid', () async {
    final cache = cacheFor('user-a');
    // Same last_used_at. The first written has the higher URL and the larger
    // size, so neither of those orders evicts it first; only rowid does.
    await cache.write('https://img.example/z.png', _bytes(200));
    await cache.write('https://img.example/a.png', _bytes(100));

    await db.evictToFit(250);

    expect(await storedUrls(), ['https://img.example/a.png']);
  });

  test('a write over the total cap evicts down to it', () async {
    final cache = cacheFor('user-a', maxTotalBytes: 250);
    for (final (i, name) in ['a', 'b', 'c'].indexed) {
      now = _t0.add(Duration(minutes: i));
      await cache.write('https://img.example/$name.png', _bytes(100));
    }

    expect(
      await storedUrls(),
      unorderedEquals([
        'https://img.example/b.png',
        'https://img.example/c.png',
      ]),
    );
    expect(
      (await db.select(db.gameImageAccess).get()).map((r) => r.url),
      unorderedEquals([
        'https://img.example/b.png',
        'https://img.example/c.png',
      ]),
    );
  });

  test('a write within the total cap evicts nothing', () async {
    final cache = cacheFor('user-a', maxTotalBytes: 300);
    for (final name in ['a', 'b', 'c']) {
      await cache.write('https://img.example/$name.png', _bytes(100));
    }

    expect(await storedUrls(), hasLength(3));
  });

  test(
    'evictUnusedBefore drops images unused since the cutoff, with their access',
    () async {
      final a = cacheFor('user-a');
      final b = cacheFor('user-b');
      await a.write('https://img.example/old.png', _bytes(10));
      await b.write('https://img.example/old.png', _bytes(10));
      now = _t0.add(const Duration(days: 100));
      await a.write('https://img.example/new.png', _bytes(10));

      await db.evictUnusedBefore(
        now.subtract(GameImageCacheImpl.unusedFor),
      );

      expect(await storedUrls(), ['https://img.example/new.png']);
      expect(
        (await db.select(db.gameImageAccess).get()).map((r) => r.url),
        ['https://img.example/new.png'],
      );
      expect(await a.read('https://img.example/old.png'), isNull);
    },
  );

  group('eviction reads the index, not the blobs', () {
    late _QueryPlans plans;

    setUp(() async {
      await db.close();
      plans = _QueryPlans();
      db = GameImageDatabase(NativeDatabase.memory().interceptWith(plans));
    });

    test('the write total and the LRU scan read only the index', () async {
      final cache = cacheFor('user-a', maxTotalBytes: 150);
      await cache.write('https://img.example/a.png', _bytes(100));
      await cache.write('https://img.example/b.png', _bytes(100));

      expect(
        plans.of('SUM('),
        everyElement(
          contains('USING COVERING INDEX game_images_last_used_at_idx'),
        ),
      );
      expect(plans.of('SUM('), isNotEmpty);
      final lru = plans.of('ORDER BY');
      expect(
        lru,
        contains(
          'SCAN game_images USING COVERING INDEX game_images_last_used_at_idx',
        ),
      );
      // Sorts only within a tie on last_used_at, by rowid ("FOR LAST TERM OF
      // ORDER BY"), never the whole table ("FOR ORDER BY").
      expect(lru, isNot(contains('USE TEMP B-TREE FOR ORDER BY')));
    });

    test('the cutoff delete searches the index', () async {
      await cacheFor('user-a').write(_url, _bytes(10));

      await db.evictUnusedBefore(now);

      expect(
        plans.of('DELETE FROM "game_images"'),
        contains(startsWith('SEARCH game_images USING')),
      );
      expect(
        plans
            .of('DELETE FROM "game_images"')
            .where(
              (line) => line.startsWith('SEARCH game_images'),
            ),
        everyElement(contains('INDEX game_images_last_used_at_idx')),
      );
    });
  });

  // #254: a departed user's cache throws on use, as every user-scope
  // repository does once its scope pops.
  test('read, write and recordCheck throw after dispose', () async {
    final cache = cacheFor('user-a');
    await cache.write(_url, _bytes(10));

    await cache.onDispose();
    // Late enough that a read would move last_used_at.
    now = _t0.add(const Duration(days: 2));

    await expectLater(cache.read(_url), throwsStateError);
    await expectLater(cache.write(_url, _bytes(20, 2)), throwsStateError);
    await expectLater(cache.recordCheck(_url, etag: '"v2"'), throwsStateError);
    // None of them touched the row.
    final stored = await row(_url);
    expect(stored.bytes, _bytes(10));
    expect(stored.etag, isNull);
    expect(stored.checkedAt, _t0);
    expect(stored.lastUsedAt, _t0);
  });
}

/// Records `EXPLAIN QUERY PLAN` of every select and delete that reaches the
/// database, by statement.
class _QueryPlans extends QueryInterceptor {
  final _plans = <(String, List<String>)>[];

  /// Each plan line of every statement containing [fragment].
  List<String> of(String fragment) => [
    for (final (statement, lines) in _plans)
      if (statement.contains(fragment)) ...lines,
  ];

  Future<void> _explain(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await executor.runSelect(
      'EXPLAIN QUERY PLAN $statement',
      args,
    );
    _plans.add((statement, [for (final row in rows) row['detail']! as String]));
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    await _explain(executor, statement, args);
    return executor.runSelect(statement, args);
  }

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    await _explain(executor, statement, args);
    return executor.runDelete(statement, args);
  }
}
