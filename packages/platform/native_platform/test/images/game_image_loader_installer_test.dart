import 'dart:io' show HttpException;

import 'package:di/di.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/services.dart';
import 'package:logging/logging.dart';
import 'package:models/domain.dart';
import 'package:native_platform/src/images/cached_game_image.dart';
import 'package:native_platform/src/images/game_image_fetch.dart';
import 'package:native_platform/src/images/game_image_loader.dart';
import 'package:native_platform/src/images/game_image_loader_installer.dart';
import 'package:observability/observability.dart';
import 'package:ui/ui.dart';

import '../support/game_image_fakes.dart';

const _server = ScopedServer(serverId: 'server-1', displayName: 'Server');

const _userId = 'user-1';

/// A cover's address: it names the game, so no log may carry it (#449).
const _coverUrl = 'https://covers.example.com/games/secret-game-1234.jpg';

void main() {
  late DependencyContainerImpl container;

  setUp(() {
    container = DependencyContainerImpl();
    addTearDown(container.dispose);
  });

  /// The provider the registered loader makes for [_coverUrl].
  CachedGameImage providerFor() =>
      container.get<BgeImageLoader>().load(_coverUrl) as CachedGameImage;

  test('registers a loader over the session cache', () async {
    final cache = FakeGameImageCache(now: DateTime.now);
    container.registerSingleton<GameImageCache>(cache);

    await const GameImageLoaderInstaller().install(container, _server, _userId);

    expect(container.get<BgeImageLoader>(), isA<GameImageLoader>());
    final provider = providerFor();
    expect(provider.cache, same(cache));
    expect(provider.userId, _userId);
    expect(provider.onBackgroundError, isNotNull);
  });

  group("asks the device's connectivity before a re-check", () {
    late _FakeConnectivity connectivity;

    setUp(() {
      connectivity = _FakeConnectivity();
      container.registerSingleton<GameImageCache>(
        FakeGameImageCache(now: DateTime.now),
      );
    });

    test('online unless it says offline', () async {
      await GameImageLoaderInstaller(
        connectivity: () => connectivity,
      ).install(container, _server, _userId);
      final provider = providerFor();

      expect(provider.isOnline(), isTrue);
      connectivity.current = ConnectivityState.offline;
      expect(provider.isOnline(), isFalse);
      // Can't be determined: the check is worth trying, and one that fails
      // is recorded and not tried again until its next check comes due.
      connectivity.current = ConnectivityState.unknown;
      expect(provider.isOnline(), isTrue);
      connectivity.current = ConnectivityState.online;
      expect(provider.isOnline(), isTrue);
    });

    test('online when no service answers', () async {
      await GameImageLoaderInstaller(
        connectivity: () => null,
      ).install(container, _server, _userId);

      expect(providerFor().isOnline(), isTrue);
    });

    test('always online with no connectivity given', () async {
      await const GameImageLoaderInstaller().install(
        container,
        _server,
        _userId,
      );

      expect(providerFor().isOnline, same(CachedGameImage.alwaysOnline));
    });
  });

  test('registers none without a cache', () async {
    await const GameImageLoaderInstaller().install(container, _server, _userId);

    expect(container.isRegistered<BgeImageLoader>(), isFalse);
  });

  group('a background error is logged at warn', () {
    late List<LogRecord> records;

    setUp(() async {
      container.registerSingleton<GameImageCache>(
        FakeGameImageCache(now: DateTime.now),
      );
      await const GameImageLoaderInstaller().install(
        container,
        _server,
        _userId,
      );
      records = [];
      final subscription = Logger.root.onRecord.listen(records.add);
      addTearDown(subscription.cancel);
    });

    LogRecord logged() =>
        records.singleWhere((r) => r.loggerName == 'bge.images');

    /// Everything a sink could write out of [record].
    String everything(LogRecord record) => [
      record.message,
      record.object,
      if (record.object case final ContextLogMessage message) message.context,
      record.error,
    ].join('\n');

    test('by its type and status code, never the address', () {
      providerFor().onBackgroundError!(
        GameImageFetchException(Uri.parse(_coverUrl), 503),
        StackTrace.current,
      );

      final record = logged();
      expect(record.level, Level.WARNING);
      expect((record.object! as ContextLogMessage).context, {
        'cause': 'GameImageFetchException',
        'statusCode': 503,
      });
      expect(everything(record), isNot(contains('secret-game-1234')));
    });

    test("by its type alone when its text carries the address, as dart:io's "
        'HttpException does', () {
      final error = HttpException(
        'Connection closed',
        uri: Uri.parse(_coverUrl),
      );
      // The reason the text is never logged.
      expect(error.toString(), contains('secret-game-1234'));

      providerFor().onBackgroundError!(error, StackTrace.current);

      final record = logged();
      expect(record.level, Level.WARNING);
      expect((record.object! as ContextLogMessage).context, {
        'cause': 'HttpException',
      });
      expect(everything(record), isNot(contains('secret-game-1234')));
    });
  });
}

/// A [ConnectivityService] whose state the test sets.
class _FakeConnectivity implements ConnectivityService {
  @override
  ConnectivityState current = ConnectivityState.online;

  @override
  Stream<ConnectivityState> watch() => Stream.value(current);
}
