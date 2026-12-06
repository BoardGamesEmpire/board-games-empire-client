import 'dart:io';
import 'dart:typed_data';

import 'package:bge_test_support/domain.dart';
import 'package:bge_test_support/images.dart';
import 'package:bge_test_support/waits.dart';
import 'package:di/di.dart';
import 'package:drift_storage/drift_storage.dart';
import 'package:drift_storage/drift_storage_native.dart';
import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/services.dart';
import 'package:models/domain.dart';
import 'package:native_platform/src/images/game_image_fetch.dart';
import 'package:native_platform/src/images/game_image_loader.dart';
import 'package:ui/ui.dart';

import '../support/game_image_fakes.dart';

const _url = 'https://images.example/covers/a.png';
const _userA = 'user-a';
const _userB = 'user-b';
const _placeholderKey = Key('thumbnail.placeholder');

/// The thumbnail's image, once it has drawn.
///
/// Top-level, and made fresh on each call: a finder holds the elements it
/// found, and one kept in `main`'s closures would go with them to the
/// database's isolate, which can't take them.
Finder _drawn() => find.descendant(
  of: find.byType(BgeThumbnail),
  matching: find.byType(RawImage),
);

/// In-memory key service: the one key a server's cache is made under, kept
/// across a restart as the keychain keeps it.
class _KeyService implements EncryptionKeyService {
  final Map<String, String> _keys = {};

  @override
  Future<String> getOrCreateServerKey(String serverId) async =>
      _keys.putIfAbsent('server:$serverId', () => 'ab' * 32);

  @override
  Future<String> getOrCreateMetaKey() async =>
      _keys.putIfAbsent('meta', () => 'cd' * 32);

  @override
  Future<String?> findServerKey(String serverId) async =>
      _keys['server:$serverId'];

  @override
  Future<String?> findMetaKey() async => _keys['meta'];

  @override
  Future<void> deleteServerKey(String serverId) async =>
      _keys.remove('server:$serverId');

  @override
  Future<void> deleteMetaKey() async => _keys.remove('meta');
}

final ServerConfig _config = ServerConfig(
  id: 'server-local-1',
  displayName: 'Test Server',
  serverUrl: testServerUrl,
  connectionState: ConnectionState.disconnected,
  bgeServerId: '550e8400-e29b-41d4-a716-446655440000',
  cachedIdentity: testServerIdentity().copyWith(
    serverId: '550e8400-e29b-41d4-a716-446655440000',
  ),
  lastIdentityFetchedAt: DateTime.utc(2026, 12, 5),
);

/// One running of the app against the cache: the scope installed, one user's
/// cache and loader made over it.
class _Session {
  _Session(this.container, this.fetch, this.cache, this.loader);

  final DependencyContainer container;
  final ScriptedGameImageFetch fetch;
  final GameImageCache cache;
  final GameImageLoader loader;
}

/// Runs the real encrypted build (the sqlite3 build hook bundles it into
/// `flutter test`).
///
/// The cover stays on the device, encrypted, and is the signed-in user's
/// alone (#449), through the real installer, database, cache, loader and
/// thumbnail. Only the key service and the fetch are faked.
///
/// - **An offline restart still draws a cover it drew online**, from the
///   file, with no request.
/// - **A second user offline gets the placeholder** for a cover only the
///   first loaded.
/// - **A cache directory the system cleared starts empty**, and the cover
///   draws again from the network.
void main() {
  late Directory cacheDir;
  late _KeyService keys;
  late EncryptedExecutorFactory factory;
  late Uint8List png;

  /// Every error that reached `FlutterError.onError`.
  late List<Object> escaped;

  /// What each loader's `onBackgroundError` heard.
  late List<Object> reported;

  void clearMemory() => imageCache
    ..clear()
    ..clearLiveImages();

  setUp(() async {
    cacheDir = await Directory.systemTemp.createTemp('bge_image_restart_');
    keys = _KeyService();
    factory = EncryptedExecutorFactory(
      keyService: keys,
      baseDirectoryProvider: () async => cacheDir,
    );
    escaped = [];
    reported = [];
    clearMemory();
  });

  tearDown(() async {
    clearMemory();
    await cacheDir.delete(recursive: true);
  });

  /// Installs the cache scope over [cacheDir] and builds [userId]'s cache and
  /// loader, fetching through [fetch].
  Future<_Session> start(
    String userId,
    ScriptedGameImageFetch fetch,
  ) async {
    // Disposed at teardown too, so a run that fails before [stop] doesn't
    // leave the database open. Disposing twice is a no-op.
    final container = DependencyContainerImpl();
    addTearDown(container.dispose);
    await GameImageCacheScopeInstaller(
      cacheExecutorFactory: factory,
    ).install(container, _config);
    expect(
      container.isRegistered<GameImageDatabase>(),
      isTrue,
      reason: 'the cache scope registered no database',
    );
    final cache = GameImageCacheImpl(
      container.get<GameImageDatabase>(),
      userId: userId,
    );
    return _Session(
      container,
      fetch,
      cache,
      GameImageLoader(
        cache: cache,
        userId: userId,
        fetch: fetch.call,
        onBackgroundError: (error, _) => reported.add(error),
      ),
    );
  }

  /// Takes the screen away, closes the database as the server scope's
  /// teardown does, and empties Flutter's in-memory image cache so the next
  /// run draws from storage or the network alone.
  Future<void> stop(WidgetTester tester, _Session session) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(session.container.dispose);
    clearMemory();
  }

  /// Puts a thumbnail of [_url] on screen, through the session's loader.
  Future<void> pumpThumbnail(WidgetTester tester, _Session session) =>
      tester.pumpWidget(
        MaterialApp(
          home: BgeImageSource(
            resolve: session.loader.load,
            child: const Scaffold(
              body: Center(
                child: BgeThumbnail(url: _url, placeholderKey: _placeholderKey),
              ),
            ),
          ),
        ),
      );

  /// Lets real time pass, then pumps a frame: the load and the decode run
  /// outside fake time.
  Future<void> pumpRealTime(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump();
  }

  /// Shows a thumbnail of [_url] through the session's loader and waits, up
  /// to about five seconds, for it to draw. Returns whether it drew.
  Future<bool> show(WidgetTester tester, _Session session) async {
    await pumpThumbnail(tester, session);
    for (var i = 0; i < 200 && _drawn().evaluate().isEmpty; i++) {
      await pumpRealTime(tester);
    }
    return _drawn().evaluate().isNotEmpty;
  }

  /// Waits for the cover a first load fetched to be stored: the write runs
  /// behind the draw.
  Future<void> storedFor(WidgetTester tester, _Session session) async {
    await tester.runAsync(
      () => pollUntil(
        () async => await session.cache.read(_url) != null,
        describe: () => 'the cover was never stored',
        timeout: const Duration(seconds: 5),
      ),
    );
  }

  /// Runs [body] with `FlutterError.onError` collecting into [escaped].
  Future<void> collectingErrors(Future<void> Function() body) async {
    final previous = FlutterError.onError;
    FlutterError.onError = (details) => escaped.add(details.exception);
    try {
      await body();
    } finally {
      FlutterError.onError = previous;
    }
  }

  /// The first run: [_userA] loads the cover online, and it is stored.
  ///
  /// Stops the session even when an expectation fails, so a failing run
  /// leaves no database open.
  Future<void> loadOnline(WidgetTester tester) async {
    final fetch = ScriptedGameImageFetch()
      ..answer(GameImageResponse.fresh(png));
    final session = (await tester.runAsync(() => start(_userA, fetch)))!;
    try {
      expect(await show(tester, session), isTrue, reason: 'drawn online');
      expect(fetch.calls, hasLength(1));
      await storedFor(tester, session);
    } finally {
      await stop(tester, session);
    }
  }

  ScriptedGameImageFetch offlineFetch() =>
      ScriptedGameImageFetch()..fail(const SocketException('offline'));

  group('game image cache across a restart', () {
    testWidgets('a cover loaded online still draws after an offline restart', (
      tester,
    ) async {
      png = (await tester.runAsync(() => solidPng(4, 6)))!;
      await collectingErrors(() async {
        await loadOnline(tester);

        final fetch = offlineFetch();
        final session = (await tester.runAsync(
          () => start(_userA, fetch),
        ))!;
        final shown = await show(tester, session);
        final placeholder = find.byKey(_placeholderKey).evaluate().length;
        await stop(tester, session);

        expect(shown, isTrue, reason: 'the stored cover did not draw');
        expect(placeholder, 0);
        expect(fetch.calls, isEmpty, reason: 'a stored cover asks no host');
      });

      expect(reported, isEmpty);
      expect(escaped, isEmpty);
    });

    testWidgets(
      'a second user offline gets the placeholder for a cover only the first '
      'loaded',
      (tester) async {
        png = (await tester.runAsync(() => solidPng(4, 6)))!;
        await collectingErrors(() async {
          await loadOnline(tester);

          final fetch = offlineFetch();
          final session = (await tester.runAsync(
            () => start(_userB, fetch),
          ))!;
          await pumpThumbnail(tester, session);
          // The load reads B's cache before it asks the host, so a request
          // means B's read missed. Then the offline request fails.
          for (var i = 0; i < 200 && fetch.calls.isEmpty; i++) {
            await pumpRealTime(tester);
          }
          await pumpRealTime(tester);
          final asked = fetch.calls.length;
          final shown = _drawn().evaluate().length;
          final placeholder = find.byKey(_placeholderKey).evaluate().length;
          await stop(tester, session);

          expect(asked, 1, reason: 'B asked the host once');
          expect(shown, 0, reason: "user A's cover drew for user B");
          expect(placeholder, 1);
        });

        // A miss, then a failed fetch: an image error, which the placeholder
        // shows, not a background one.
        expect(reported, isEmpty);
        expect(escaped, isEmpty);
      },
    );

    testWidgets('a cleared cache directory starts empty and still draws '
        'online', (tester) async {
      png = (await tester.runAsync(() => solidPng(4, 6)))!;
      await collectingErrors(() async {
        await loadOnline(tester);

        final images = Directory('${cacheDir.path}/game_images');
        expect(images.existsSync(), isTrue, reason: 'nothing was stored');
        await tester.runAsync(() => images.delete(recursive: true));

        final fetch = ScriptedGameImageFetch()
          ..answer(GameImageResponse.fresh(png));
        final session = (await tester.runAsync(
          () => start(_userA, fetch),
        ))!;
        final stored = await tester.runAsync(() => session.cache.read(_url));
        final shown = await show(tester, session);
        // The recreated folder takes the write.
        await storedFor(tester, session);
        await stop(tester, session);

        expect(stored, isNull, reason: 'the cleared cache still held it');
        expect(shown, isTrue, reason: 'the cover did not draw online');
        expect(fetch.calls, hasLength(1));
      });

      expect(reported, isEmpty);
      expect(escaped, isEmpty);
    });
  });
}
