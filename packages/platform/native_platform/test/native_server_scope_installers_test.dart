import 'dart:io';

import 'package:bge_test_support/domain.dart';
import 'package:di/di.dart';
import 'package:drift/drift.dart' show LazyDatabase;
import 'package:drift_storage/drift_storage.dart';
import 'package:drift_storage/drift_storage_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/services.dart';
import 'package:logging/logging.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:native_network/native_network.dart' show NetworkScopeInstaller;
import 'package:native_platform/native_platform.dart';
import 'package:observability/observability.dart';

class _MockKeyService extends Mock implements EncryptionKeyService {}

class _MockExecutorFactory extends Mock implements EncryptedExecutorFactory {}

class _MockSessionTombstoneStore extends Mock
    implements SessionTombstoneStore {}

void main() {
  // Pure composition: installers store their collaborators and defer all
  // I/O to install(), so unstubbed mocks are enough to build the lists —
  // no encrypted database, keychain, or filesystem is touched here.
  //
  // The factory's pass-through of both lists into ServerContextImpl isn't
  // asserted at this level (the context doesn't expose its installer
  // lists). It is asserted by effect in native_root_composition_test.dart
  // (#435): the real root boots, signs in, and each installer's registration
  // is there. The tier *behavior* — install-on-activate for the server list,
  // install-on-sign-in for the user list — is covered by the context and
  // acceptance suites in core/di and drift_storage (#135).

  test('the user-session scope is wired in the USER tier (#129/#135)', () {
    final userInstallers = buildNativeUserScopeInstallers();

    // Must be present, or create-household and the collection feature
    // dead-end: the user-session scope is what registers
    // HouseholdRepository and GameCollectionRepository on sign-in (#150).
    expect(userInstallers.whereType<UserSessionScopeInstaller>(), isNotEmpty);
  });

  test('no per-server installer is ALSO a user-scope installer — '
      'registering per-user services there resurrects the #135 bug class', () {
    final installers = buildNativeServerScopeInstallers(
      executorFactory: _MockExecutorFactory(),
      imageCacheExecutorFactory: _MockExecutorFactory(),
      keyService: _MockKeyService(),
      sessionTombstones: _MockSessionTombstoneStore(),
    );

    // A per-server registration of a per-user repository would live for the
    // whole server scope: singletons surviving a same-server user change,
    // live watch* queries emitting the prior user's rows after sign-out.
    // This is the regression the #129 heads-up on the issue warned about.
    //
    // Asserted against the *interface*, not UserSessionScopeInstaller: that
    // concrete type cannot appear in a List<ServerScopeInstaller> at all
    // (the two installer interfaces are unrelated, so adding it would not
    // compile), which made the previous assertion unfalsifiable. A class
    // implementing both interfaces — the way this bug class would actually
    // return — does type-check into this list, and fails here.
    expect(installers.whereType<UserScopeInstaller>(), isEmpty);
  });

  test('the per-server tier keeps storage, then the image cache, before '
      'network', () {
    final installers = buildNativeServerScopeInstallers(
      executorFactory: _MockExecutorFactory(),
      imageCacheExecutorFactory: _MockExecutorFactory(),
      keyService: _MockKeyService(),
      sessionTombstones: _MockSessionTombstoneStore(),
    );

    // NetworkScopeInstaller's registrations are resolved by later tiers;
    // StorageScopeInstaller opens the database everything else sits on, and
    // runs its #428 key recovery before the image cache's open reads the
    // server's key (#449).
    expect(installers.first, isA<StorageScopeInstaller>());
    expect(installers[1], isA<GameImageCacheScopeInstaller>());
    expect(installers.last, isA<NetworkScopeInstaller>());
    expect(installers, hasLength(3));
  });

  test('the per-server tier hands the provider browser to the network '
      'installer (#583)', () {
    final browser = FlutterWebAuthProviderSignInBrowser(isSupported: true);
    final installers = buildNativeServerScopeInstallers(
      executorFactory: _MockExecutorFactory(),
      imageCacheExecutorFactory: _MockExecutorFactory(),
      keyService: _MockKeyService(),
      sessionTombstones: _MockSessionTombstoneStore(),
      providerBrowser: browser,
    );

    expect(
      installers.whereType<NetworkScopeInstaller>().single.providerBrowser,
      same(browser),
    );
  });

  test("a game image cache that can't open is logged at warn by its type "
      'alone, and the server activates without it (#449)', () async {
    // A path the error carries, standing in for the cover address or file
    // path a real error's text can hold.
    const secret = '/private/game_images/server-local-1/game_images.db';
    final factory = _MockExecutorFactory();
    when(
      () => factory.serverExecutor(
        any(),
        relativeDatabasePath: any(named: 'relativeDatabasePath'),
      ),
    ).thenAnswer(
      (_) => LazyDatabase(
        () async => throw const EncryptionKeyUnavailableError(cause: secret),
      ),
    );
    final installer = buildNativeServerScopeInstallers(
      executorFactory: _MockExecutorFactory(),
      imageCacheExecutorFactory: factory,
      keyService: _MockKeyService(),
      sessionTombstones: _MockSessionTombstoneStore(),
    ).whereType<GameImageCacheScopeInstaller>().single;
    final records = <LogRecord>[];
    final subscription = Logger.root.onRecord.listen(records.add);
    addTearDown(subscription.cancel);
    final container = DependencyContainerImpl();
    addTearDown(container.dispose);

    await installer.install(container, _config);

    expect(container.isRegistered<GameImageDatabase>(), isFalse);
    final warning = records.singleWhere((r) => r.loggerName == 'bge.images');
    expect(warning.level, Level.WARNING);
    expect(warning.error, isNull);
    expect((warning.object! as ContextLogMessage).context, {
      'cause': 'EncryptionKeyUnavailableError',
    });
    expect(warning.message, isNot(contains(secret)));
  });

  test('a game image cache that is replaced is logged at warn by its type '
      'alone (#449)', () async {
    const secret = '/private/game_images/server-local-1/game_images.db';
    final dir = await Directory.systemTemp.createTemp('bge_replaced_');
    addTearDown(() => dir.delete(recursive: true));
    final factory = _MockExecutorFactory();
    when(
      () => factory.resolveDatabaseFile(any()),
    ).thenAnswer((_) async => File('${dir.path}/game_images.db'));
    when(
      () => factory.serverExecutor(
        any(),
        relativeDatabasePath: any(named: 'relativeDatabasePath'),
      ),
    ).thenAnswer(
      (_) => LazyDatabase(() async => throw StateError(secret)),
    );
    final installer = buildNativeServerScopeInstallers(
      executorFactory: _MockExecutorFactory(),
      imageCacheExecutorFactory: factory,
      keyService: _MockKeyService(),
      sessionTombstones: _MockSessionTombstoneStore(),
    ).whereType<GameImageCacheScopeInstaller>().single;
    final records = <LogRecord>[];
    final subscription = Logger.root.onRecord.listen(records.add);
    addTearDown(subscription.cancel);
    final container = DependencyContainerImpl();
    addTearDown(container.dispose);

    await installer.install(container, _config);

    // Replaced, then the replacement failed too: each is heard.
    final warnings = records.where((r) => r.loggerName == 'bge.images');
    expect(warnings.map((r) => r.message), [
      contains('replaced with an empty one'),
      contains('runs without it'),
    ]);
    for (final warning in warnings) {
      expect(warning.level, Level.WARNING);
      expect(warning.error, isNull);
      expect((warning.object! as ContextLogMessage).context, {
        'cause': 'StateError',
      });
      expect(warning.message, isNot(contains(secret)));
    }
  });
}

final _config = ServerConfig(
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
