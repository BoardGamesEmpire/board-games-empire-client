// Exercises the real encrypted build (see encrypted_executor_factory_test
// for the tag rationale).
@Tags(['sqlcipher'])
library;

import 'dart:io';

import 'package:bge_test_support/domain.dart';
import 'package:di/di.dart';
import 'package:drift/drift.dart' hide isNull;
import 'package:drift_storage/drift_storage.dart';
import 'package:drift_storage/drift_storage_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/services.dart';
import 'package:models/domain.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' show sqlite3;
import 'package:storage_interface/storage_interface.dart';

/// In-memory key service. `replaceServerKey` stands in for a rotated key,
/// `unavailable` for a key store that can't be read.
class _FakeKeyService implements EncryptionKeyService {
  final Map<String, String> _keys = {};
  var _counter = 0;

  /// When set, every server-key call fails as a key store that can't be
  /// reached.
  bool unavailable = false;

  /// Overwrites the stored key with a different valid one.
  void replaceServerKey(String serverId) =>
      _keys['server:$serverId'] = _generate();

  String _generate() =>
      (++_counter).toRadixString(16).padLeft(64, '0').substring(0, 64);

  void _throwIfUnavailable() {
    if (unavailable) throw const EncryptionKeyUnavailableError();
  }

  @override
  Future<String> getOrCreateServerKey(String serverId) async {
    _throwIfUnavailable();
    return _keys.putIfAbsent('server:$serverId', _generate);
  }

  @override
  Future<String> getOrCreateMetaKey() async =>
      _keys.putIfAbsent('meta', _generate);

  @override
  Future<String?> findServerKey(String serverId) async {
    _throwIfUnavailable();
    return _keys['server:$serverId'];
  }

  @override
  Future<String?> findMetaKey() async => _keys['meta'];

  @override
  Future<void> deleteServerKey(String serverId) async {
    _throwIfUnavailable();
    _keys.remove('server:$serverId');
  }

  @override
  Future<void> deleteMetaKey() async => _keys.remove('meta');
}

/// A factory whose server executors fail on first use with [error], as a
/// keyed open does, and that counts how many it built.
class _FailingFactory extends EncryptedExecutorFactory {
  _FailingFactory({
    required super.keyService,
    required super.baseDirectoryProvider,
    required this.error,
  });

  final Error Function() error;
  int opens = 0;

  @override
  QueryExecutor serverExecutor(
    String serverId, {
    String? relativeDatabasePath,
  }) {
    opens++;
    return LazyDatabase(() => throw error());
  }
}

/// Fails every read of the images table and every delete, as eviction's
/// would on broken table pages, and logs each close to [events].
class _FailingEviction extends QueryInterceptor {
  _FailingEviction(this.events);

  final List<String> events;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => statement.contains('game_images')
      ? throw StateError('read failed')
      : super.runSelect(executor, statement, args);

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => throw StateError('delete failed');

  @override
  Future<void> close(QueryExecutor inner) async {
    events.add('closed');
    await inner.close();
  }
}

/// A real factory whose databases open and then fail to evict, counting how
/// many it built.
class _EvictionFailingFactory extends EncryptedExecutorFactory {
  _EvictionFailingFactory({
    required super.keyService,
    required super.baseDirectoryProvider,
    required this.events,
  });

  final List<String> events;
  int opens = 0;

  @override
  QueryExecutor serverExecutor(
    String serverId, {
    String? relativeDatabasePath,
  }) {
    opens++;
    return super
        .serverExecutor(serverId, relativeDatabasePath: relativeDatabasePath)
        .interceptWith(_FailingEviction(events));
  }
}

ServerConfig _makeConfig() => ServerConfig(
  id: 'server-local-1',
  displayName: 'Test Server',
  serverUrl: testServerUrl,
  connectionState: ConnectionState.disconnected,
  bgeServerId: '550e8400-e29b-41d4-a716-446655440000',
  cachedIdentity: testServerIdentity().copyWith(
    serverId: '550e8400-e29b-41d4-a716-446655440000',
  ),
  lastIdentityFetchedAt: DateTime.now().toUtc(),
);

final _t0 = DateTime.utc(2026, 12, 5, 12);

void main() {
  late Directory supportDir;
  late Directory cacheDir;
  late _FakeKeyService keys;
  late EncryptedExecutorFactory cacheFactory;
  final config = _makeConfig();

  setUp(() async {
    supportDir = await Directory.systemTemp.createTemp('bge_image_support_');
    cacheDir = await Directory.systemTemp.createTemp('bge_image_cache_');
    keys = _FakeKeyService();
    cacheFactory = EncryptedExecutorFactory(
      keyService: keys,
      baseDirectoryProvider: () async => cacheDir,
    );
  });

  tearDown(() async {
    await supportDir.delete(recursive: true);
    await cacheDir.delete(recursive: true);
  });

  File cacheFile() =>
      File(p.join(cacheDir.path, 'game_images', config.id, 'game_images.db'));

  /// A fresh scope container, disposed at teardown if the test hasn't.
  DependencyContainer newContainer() {
    final container = DependencyContainerImpl();
    addTearDown(container.dispose);
    return container;
  }

  /// Installs into a fresh container and returns it.
  Future<DependencyContainer> install({
    EncryptedExecutorFactory? factory,
    DateTime Function()? now,
    void Function(Object error, StackTrace stackTrace)? onReplaced,
    void Function(Object error, StackTrace stackTrace)? onUnavailable,
  }) async {
    final container = newContainer();
    await GameImageCacheScopeInstaller(
      cacheExecutorFactory: factory ?? cacheFactory,
      now: now,
      onReplaced: onReplaced,
      onUnavailable: onUnavailable,
    ).install(container, config);
    return container;
  }

  Future<void> writeImage(
    GameImageDatabase db,
    String url, {
    required DateTime at,
  }) => GameImageCacheImpl(
    db,
    userId: 'user-a',
    now: () => at,
  ).write(url, Uint8List.fromList([1, 2, 3]));

  Future<List<String>> storedUrls(GameImageDatabase db) async => [
    for (final row in await db.select(db.gameImages).get()) row.url,
  ];

  test('opens an encrypted cache under the cache base, keyed by the '
      'server', () async {
    final container = await install();

    expect(container.isRegistered<GameImageDatabase>(), isTrue);
    expect(
      GameImageCacheScopeInstaller.relativePathFor(config),
      p.join('game_images', config.id, 'game_images.db'),
    );
    expect(cacheFile().existsSync(), isTrue);

    // Already open and usable.
    final db = container.get<GameImageDatabase>();
    expect(await storedUrls(db), isEmpty);

    await container.dispose();
    final header = cacheFile().readAsBytesSync().sublist(0, 16);
    expect(String.fromCharCodes(header), isNot(startsWith('SQLite format 3')));

    // The server's key opens it, and the encrypted file is incremental, so
    // eviction can give pages back to it.
    final raw = sqlite3.open(cacheFile().path);
    addTearDown(raw.close);
    raw.execute(
      "PRAGMA key = '${await keys.findServerKey(config.bgeServerId)}';",
    );
    expect(raw.select('PRAGMA auto_vacuum;').single.values.single, 2);
    expect(raw.select('SELECT COUNT(*) FROM game_images;').single.values, [0]);
  });

  // #449: the cache is keyed with the server's own key. That is safe only if
  // each file derives its page key from a salt of its own, which sqlite3mc's
  // default cipher keeps in the first 16 bytes.
  test("the server's database and the cache share a passphrase but not a "
      'header', () async {
    final supportFactory = EncryptedExecutorFactory(
      keyService: keys,
      baseDirectoryProvider: () async => supportDir,
    );
    final serverDb = ServerDatabase(
      supportFactory.serverExecutor(
        config.bgeServerId,
        relativeDatabasePath: config.databasePath,
      ),
    );
    await serverDb.customSelect('SELECT 1').get();
    await serverDb.close();

    final container = await install();
    await container.dispose();

    final serverFile = File(p.join(supportDir.path, config.databasePath));
    final serverHeader = serverFile.readAsBytesSync().sublist(0, 16);
    final cacheHeader = cacheFile().readAsBytesSync().sublist(0, 16);

    // One passphrase opens both.
    final key = await keys.findServerKey(config.bgeServerId);
    for (final file in [serverFile, cacheFile()]) {
      final raw = sqlite3.open(file.path);
      addTearDown(raw.close);
      raw.execute("PRAGMA key = '$key';");
      expect(
        raw.select('SELECT COUNT(*) FROM sqlite_master;').single.values.single,
        isPositive,
      );
    }

    expect(cacheHeader, isNot(equals(serverHeader)));
    expect(
      String.fromCharCodes(serverHeader),
      isNot(startsWith('SQLite format 3')),
    );
    expect(
      String.fromCharCodes(cacheHeader),
      isNot(startsWith('SQLite format 3')),
    );
  });

  test("a file that isn't a database is replaced", () async {
    // The server's database made the key first, as it does in production.
    await keys.getOrCreateServerKey(config.bgeServerId);
    final garbage = Uint8List.fromList([
      for (var i = 0; i < 8192; i++) i % 251,
    ]);
    cacheFile().parent.createSync(recursive: true);
    cacheFile().writeAsBytesSync(garbage);
    final errors = <Object>[];
    final replaced = <Object>[];

    final container = await install(
      onReplaced: (e, _) => replaced.add(e),
      onUnavailable: (e, _) => errors.add(e),
    );

    expect(container.isRegistered<GameImageDatabase>(), isTrue);
    expect(await storedUrls(container.get<GameImageDatabase>()), isEmpty);
    expect(errors, isEmpty);
    expect(replaced, hasLength(1), reason: 'the open that failed is heard');
    await container.dispose();
    final bytes = cacheFile().readAsBytesSync();
    expect(bytes.sublist(0, 16), isNot(equals(garbage.sublist(0, 16))));
  });

  test('a cache under an old key is replaced', () async {
    final first = await install();
    await writeImage(
      first.get<GameImageDatabase>(),
      'https://img.example/a.png',
      at: _t0,
    );
    await first.dispose();
    keys.replaceServerKey(config.bgeServerId);
    final errors = <Object>[];
    final replaced = <Object>[];

    final container = await install(
      now: () => _t0,
      onReplaced: (e, _) => replaced.add(e),
      onUnavailable: (e, _) => errors.add(e),
    );

    expect(container.isRegistered<GameImageDatabase>(), isTrue);
    expect(await storedUrls(container.get<GameImageDatabase>()), isEmpty);
    expect(errors, isEmpty);
    expect(replaced, hasLength(1));
  });

  // #428: a key that can't be read may still be there, and still open the
  // file next time.
  test("a key store that can't be read keeps the file and registers "
      'nothing', () async {
    final first = await install();
    await writeImage(
      first.get<GameImageDatabase>(),
      'https://img.example/a.png',
      at: _t0,
    );
    await first.dispose();
    final before = cacheFile().readAsBytesSync();
    keys.unavailable = true;
    final errors = <Object>[];
    final replaced = <Object>[];

    final container = await install(
      onReplaced: (e, _) => replaced.add(e),
      onUnavailable: (e, _) => errors.add(e),
    );

    expect(container.isRegistered<GameImageDatabase>(), isFalse);
    expect(errors.single, isA<EncryptionKeyUnavailableError>());
    expect(replaced, isEmpty);
    expect(cacheFile().readAsBytesSync(), before);
  });

  test('a second failure registers nothing and does not throw', () async {
    final failing = _FailingFactory(
      keyService: keys,
      baseDirectoryProvider: () async => cacheDir,
      error: () => StateError('cannot open'),
    );
    final errors = <Object>[];
    final replaced = <Object>[];

    final container = await install(
      factory: failing,
      onReplaced: (e, _) => replaced.add(e),
      onUnavailable: (e, _) => errors.add(e),
    );

    expect(container.isRegistered<GameImageDatabase>(), isFalse);
    expect(failing.opens, 2, reason: 'opened once more, not again');
    // The first failure replaced the file; the second left no cache.
    expect(replaced.single, isA<StateError>());
    expect(errors.single, isA<StateError>());
  });

  test('encryption unavailable propagates', () async {
    await (await install()).dispose();
    final failing = _FailingFactory(
      keyService: keys,
      baseDirectoryProvider: () async => cacheDir,
      error: EncryptionUnavailableError.new,
    );
    final errors = <Object>[];
    final container = newContainer();

    await expectLater(
      GameImageCacheScopeInstaller(
        cacheExecutorFactory: failing,
        onUnavailable: (e, _) => errors.add(e),
      ).install(container, config),
      throwsA(isA<EncryptionUnavailableError>()),
    );
    expect(container.isRegistered<GameImageDatabase>(), isFalse);
    expect(failing.opens, 1, reason: 'never replaced');
    expect(cacheFile().existsSync(), isTrue);
    expect(errors, isEmpty);
  });

  test('evicts images unused for 90 days on open', () async {
    final first = await install(now: () => _t0);
    final db = first.get<GameImageDatabase>();
    await writeImage(db, 'https://img.example/old.png', at: _t0);
    await writeImage(
      db,
      'https://img.example/recent.png',
      at: _t0.add(const Duration(days: 2)),
    );
    await first.dispose();

    final container = await install(
      now: () => _t0.add(const Duration(days: 91)),
    );

    expect(await storedUrls(container.get<GameImageDatabase>()), [
      'https://img.example/recent.png',
    ]);
  });

  // An activation waits for eviction, and the first screen for activation.
  test('stops evicting once maxEvictedOnOpen has gone on one open, the least '
      'recently used first, and evicts the rest at the next', () async {
    final first = await install(now: () => _t0);
    final db = first.get<GameImageDatabase>();
    const size = 1024 * 1024;
    const count = GameImageCacheScopeInstaller.maxEvictedOnOpen ~/ size + 2;
    final bytes = Uint8List(size);
    for (var i = 0; i < count; i++) {
      await GameImageCacheImpl(
        db,
        userId: 'user-a',
        now: () => _t0.add(Duration(minutes: i)),
      ).write('https://img.example/$i.png', bytes);
    }
    await first.dispose();
    DateTime later() => _t0.add(const Duration(days: 91));

    final second = await install(now: later);

    expect(await storedUrls(second.get<GameImageDatabase>()), [
      'https://img.example/${count - 2}.png',
      'https://img.example/${count - 1}.png',
    ]);
    await second.dispose();

    final third = await install(now: later);
    expect(await storedUrls(third.get<GameImageDatabase>()), isEmpty);
  });

  test('an eviction failure replaces the cache', () async {
    await (await install()).dispose();
    // Opens and keeps its schema version, but eviction has nothing to read.
    final key = await keys.findServerKey(config.bgeServerId);
    sqlite3.open(cacheFile().path)
      ..execute("PRAGMA key = '$key';")
      ..execute('DROP TABLE game_image_access;')
      ..execute('DROP TABLE game_images;')
      ..close();
    final errors = <Object>[];
    final replaced = <Object>[];

    final container = await install(
      onReplaced: (e, _) => replaced.add(e),
      onUnavailable: (e, _) => errors.add(e),
    );

    expect(container.isRegistered<GameImageDatabase>(), isTrue);
    expect(await storedUrls(container.get<GameImageDatabase>()), isEmpty);
    expect(errors, isEmpty);
    expect(replaced, hasLength(1));
  });

  test('an eviction failure on the fresh cache too registers nothing and '
      'does not throw', () async {
    final events = <String>[];
    final failing = _EvictionFailingFactory(
      keyService: keys,
      baseDirectoryProvider: () async => cacheDir,
      events: events,
    );
    final errors = <Object>[];

    final container = await install(
      factory: failing,
      onUnavailable: (e, _) {
        errors.add(e);
        events.add('reported');
      },
    );

    expect(container.isRegistered<GameImageDatabase>(), isFalse);
    expect(failing.opens, 2, reason: 'opened once more, not again');
    expect(errors.single, isA<StateError>());
    // Each database is closed, the second before the hook hears of it, so a
    // hook that throws leaves nothing open.
    expect(events, ['closed', 'closed', 'reported']);
  });

  test('disposing the scope closes the database', () async {
    final container = await install();
    final db = container.get<GameImageDatabase>();

    await container.dispose();

    await expectLater(db.customSelect('SELECT 1').get(), throwsA(anything));
  });
}
