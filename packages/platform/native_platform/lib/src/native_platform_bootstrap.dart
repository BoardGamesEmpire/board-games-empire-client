import 'dart:async';
import 'dart:io';

import 'package:access/access.dart';
import 'package:app_shell/app_shell.dart';
import 'package:data_gateway/data_gateway.dart';
import 'package:di/di.dart';
import 'package:dio_network/dio_network.dart' show RealtimeInstaller;
import 'package:drift/drift.dart';
import 'package:drift_storage/drift_storage.dart';
import 'package:drift_storage/drift_storage_native.dart';
import 'package:events/events.dart';
import 'package:friends/friends.dart' show FriendshipStoreInstaller;
import 'package:game_catalog/game_catalog.dart'
    show DataGatewaySearchGrantInstaller, catalogResourceTypes;
import 'package:game_collection/game_collection.dart';
import 'package:household/household.dart';
import 'package:hydrated_bloc/hydrated_bloc.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/services.dart';
import 'package:key_storage/key_storage.dart';
import 'package:models/domain.dart';
import 'package:native_network/native_network.dart';
import 'package:native_platform/src/auth/flutter_web_auth_provider_sign_in_browser.dart';
import 'package:native_platform/src/deep_links/app_links_deep_link_source.dart';
import 'package:native_platform/src/deep_links/server_repository_known_server_lookup.dart';
import 'package:native_platform/src/images/game_image_loader_installer.dart';
import 'package:native_platform/src/images/game_image_log.dart';
import 'package:native_platform/src/logging/rotating_file_log_sink.dart';
import 'package:native_platform/src/native_root_module.dart';
import 'package:native_platform/src/servers/server_repository_registered_servers.dart';
import 'package:observability/observability.dart';
import 'package:path_provider/path_provider.dart';
import 'package:server_settings/server_settings.dart'
    show serverSettingsResourceTypes;
import 'package:storage_interface/storage_interface.dart';
import 'package:sync_queue/sync_queue.dart';

/// Builds the orchestrator; injectable so tests can substitute a fake.
typedef NativeOrchestratorFactory = ServerOrchestrator Function({
  required ServerRepository serverRepository,
  required DevicePreferencesRepository preferencesRepository,
  required ServerContextFactory contextFactory,
});

/// The in-app browser tab provider sign-in (#583) opens, shared by every server
/// scope of this process: it holds no per-server state, and the plugin keeps
/// one pending call per callback scheme anyway.
final ProviderSignInBrowser _providerBrowser =
    FlutterWebAuthProviderSignInBrowser();

/// The per-server scope installers, in activation order: encrypted drift
/// storage (DB open with one-shot key-recovery), then the game image cache
/// (#449), then dio network. Also the seam tests use to assert the boot
/// list's membership without opening an encrypted database.
///
/// [GameImageCacheScopeInstaller] opens the server's cache of game images
/// through [imageCacheExecutorFactory], over the platform's cache directory,
/// under the server's key. It runs after [StorageScopeInstaller] because
/// that installer's #428 key recovery may replace the server's key, and the
/// cache must open under the key recovery leaves. A cache that has to be
/// replaced, and one that can't open at all and leaves the server without
/// one, are each logged by [logGameImageError]; neither fails the server's
/// activation. [EncryptionUnavailableError] does: a build without cipher
/// support fails activation here as it already has in
/// [StorageScopeInstaller], which runs first.
///
/// The user-session scope is **not** in this list: since #135 it is a
/// per-*user* installer — see [buildNativeUserScopeInstallers]. Registering
/// its repositories here would resurrect the bug class #135 closed (per-user
/// singletons living for the whole server scope, live queries surviving a
/// same-server user change), which is exactly what the composition test
/// guards against.
///
/// [providerBrowser] defaults to the process-wide flutter_web_auth_2 adapter;
/// tests pass their own.
List<ServerScopeInstaller> buildNativeServerScopeInstallers({
  required EncryptedExecutorFactory executorFactory,
  required EncryptedExecutorFactory imageCacheExecutorFactory,
  required EncryptionKeyService keyService,
  required SessionTombstoneStore sessionTombstones,
  void Function(DatabaseRecoveryEvent event)? onRecovery,
  ProviderSignInBrowser? providerBrowser,
}) => [
  StorageScopeInstaller(
    executorFactory: executorFactory,
    keyService: keyService,
    onRecovery: onRecovery,
  ),
  GameImageCacheScopeInstaller(
    cacheExecutorFactory: imageCacheExecutorFactory,
    onReplaced: (error, stackTrace) => logGameImageError(
      'The game image cache could not open; it was replaced with an empty one',
      error,
      stackTrace,
    ),
    onUnavailable: (error, stackTrace) => logGameImageError(
      'The game image cache could not open; this server runs without it',
      error,
      stackTrace,
    ),
  ),
  NetworkScopeInstaller(
    sessionTombstones: sessionTombstones,
    providerBrowser: providerBrowser ?? _providerBrowser,
  ),
];

/// The per-user session-scope installers (#135), run on every sign-in by
/// `UserSessionScope.activate()` and disposed on any transition out of the
/// authenticated state. The user-session scope lives here (#129 wiring of
/// the #135 tier): its repositories — the sync queue, households, game
/// collections (#150) and events (#496) — are rebuilt per (server, user) and
/// their live `watch*` queries close when the session ends.
///
/// Ordering against [buildNativeServerScopeInstallers] is structural, not
/// positional: the user-scope container view resolves the per-server
/// resources these installers need (the database, clock, and auth
/// repository) by falling through to the fully installed per-server scope,
/// which is guaranteed to exist before any user session can activate.
/// Order is structural at both ends of this list.
///
/// [SessionRehydratorInstaller] runs **first**: it registers the #302
/// re-hydrate seam that the hydrating installers after it register
/// themselves with, and an installer can only resolve what a predecessor
/// registered.
///
/// [RealtimeInstaller] runs right after it (#473). It registers the session's
/// socket connection and the games search stream source over it, only when
/// the server scope has a `RealtimeEndpoint`; otherwise search goes over
/// REST. It never throws or waits, and connects nothing until a screen takes
/// a lease. It needs only that endpoint, which the user scope falls through
/// to, so it can sit this early, ahead of every installer that might one day
/// lease the socket.
///
/// The hydrate installers run **after** it: [HouseholdHydrateInstaller]
/// resolves the [HouseholdRepository] the storage installer registers and
/// starts the #267 household hydrate, [GameCollectionHydrateInstaller]
/// does the same for the [GameCollectionRepository] and the collection
/// hydrate (#259), and [EventHydrateInstaller] for the [EventRepository] and
/// the event hydrate (#496). Each starts its drain unawaited — activation is
/// the bootstrap gate, and a throw here signs the user out, so an unreachable
/// server must not reach this list's caller.
///
/// [GameImageLoaderInstaller] runs right after [UserSessionScopeInstaller]
/// (#449). It registers the session's `BgeImageLoader`, which the app's
/// image source draws game images through, over the `GameImageCache` that
/// [UserSessionScopeInstaller] registers for this user, so it has to follow
/// it. It registers nothing when the session has no cache. It never throws
/// or waits. [connectivity] reaches it the root's [ConnectivityService],
/// which no server or user scope can resolve, so a stored image is not
/// re-checked while it says offline; with none, it counts as always online.
///
/// [CallerAccessInstaller] runs after the rehydrator and
/// [UserSessionScopeInstaller] too (#456). It asks the server once, unawaited,
/// what the caller may do with the DataGateway types and registers the
/// `CallerAccessRepository` that the DataGateway screens, home's Admin entry
/// and connect card, and the search's DataGateway names read; it registers
/// its re-ask with the rehydrator. It needs the `UserRemoteDataSource` the
/// network installer registers per server, which the user scope falls
/// through to, and nothing the storage tier registers.
///
/// [DataGatewaySearchGrantInstaller] runs after [CallerAccessInstaller]
/// (#795). It registers the session's memory of whether the server refused
/// the DataGateways to this user, which the search screen's bloc reads, so a
/// refusal is asked once a session and forgotten when the session ends. It
/// resolves nothing, so it never throws or waits, and its place is for
/// reading order: it sits with the other installers the search reads.
///
/// [FriendshipStoreInstaller] runs after [DataGatewaySearchGrantInstaller]
/// (#1213). It registers the session's store of friendships, which the
/// Friends screen and Find people read, when the user scope can resolve the
/// `FriendshipRemoteDataSource` the network installer registers per server,
/// and registers nothing where it cannot. It never reads, throws or waits, and
/// asks the server for nothing until a screen does.
///
/// The sync queue's installers run **last** (#121). [SyncSenderInstaller]
/// registers the one sender the create screen and the drain share, over the
/// repositories above it. [SyncQueueDrainInstaller] starts the drain over
/// that sender, unawaited like the hydrates, and registers it with the
/// rehydrator after them, so a rehydrator pass runs it after their turns.
/// Its first pass runs alongside theirs, which [SyncQueueDrainInstaller]
/// says is safe.
List<UserScopeInstaller> buildNativeUserScopeInstallers({
  ConnectivityService? Function()? connectivity,
}) => [
  const SessionRehydratorInstaller(),
  const RealtimeInstaller(),
  const UserSessionScopeInstaller(),
  GameImageLoaderInstaller(connectivity: connectivity),
  const HouseholdHydrateInstaller(),
  const GameCollectionHydrateInstaller(),
  const EventHydrateInstaller(),
  const CallerAccessInstaller(
    resourceTypes: {
      ...catalogResourceTypes,
      ...dataGatewayResourceTypes,
      ...householdAdminResourceTypes,
      ...serverSettingsResourceTypes,
    },
  ),
  const DataGatewaySearchGrantInstaller(),
  const FriendshipStoreInstaller(),
  const SyncSenderInstaller(),
  const SyncQueueDrainInstaller(),
];

/// Composes the real per-server [ServerContextFactory] from
/// [buildNativeServerScopeInstallers] + [buildNativeUserScopeInstallers].
/// This is the composition deferred from #14/#38 to the platform bootstrap
/// (#31); the user tier is #135's. [connectivity] goes to
/// [buildNativeUserScopeInstallers].
ServerContextFactory buildNativeServerContextFactory({
  required EncryptedExecutorFactory executorFactory,
  required EncryptedExecutorFactory imageCacheExecutorFactory,
  required EncryptionKeyService keyService,
  required SessionTombstoneStore sessionTombstones,
  void Function(DatabaseRecoveryEvent event)? onRecovery,
  ProviderSignInBrowser? providerBrowser,
  ConnectivityService? Function()? connectivity,
}) {
  final installers = buildNativeServerScopeInstallers(
    executorFactory: executorFactory,
    imageCacheExecutorFactory: imageCacheExecutorFactory,
    keyService: keyService,
    sessionTombstones: sessionTombstones,
    onRecovery: onRecovery,
    providerBrowser: providerBrowser,
  );
  final userInstallers = buildNativeUserScopeInstallers(
    connectivity: connectivity,
  );
  return (ServerConfig config) => ServerContextImpl(
    config: config,
    installers: installers,
    userInstallers: userInstallers,
  );
}

/// Thrown by [NativePlatformBootstrap.initialize] when servers are saved on
/// the device but the orchestrator restored none of them as active.
///
/// Reporting a server anyway would land the user on an auth screen with no
/// server behind it and no way out. The shell shows this as a retryable
/// boot failure instead, and a retry also tries the servers a failed
/// restore left disconnected (#217).
class NoServerRestoredError implements Exception {
  /// Creates the error for a registry holding [registeredCount] servers.
  const NoServerRestoredError({required this.registeredCount});

  /// How many servers are saved on the device.
  final int registeredCount;

  @override
  String toString() =>
      'NoServerRestoredError: $registeredCount saved '
      '${registeredCount == 1 ? 'server' : 'servers'}, none restored as '
      'active. The boot can be retried.';
}

/// Shared native (mobile + desktop) [PlatformBootstrap]: opens the
/// encrypted MetaDB, builds the meta repositories, composes the real
/// context factory, and constructs + initializes the [ServerOrchestrator].
///
/// Every collaborator is injectable with a production default, keeping the
/// composition unit-testable without real keychains or filesystems.
///
/// ## Rebuilt server databases (#428)
///
/// When the storage installer rebuilds a server's database because no key
/// could open it, this bootstrap logs a warning naming the server and the
/// failure, never the file path. A rebuild before a boot succeeds also
/// notes the server. The next [initialize] that succeeds returns the noted
/// servers on [BootstrapResult.recoveredServers] once, so a rebuild in an
/// attempt that failed later is still reported. Nothing is persisted: the
/// shell shows the notice in the first frames after boot.
///
/// A rebuild after a boot succeeds is logged, and reaches the shell on
/// [BootstrapResult.laterRecoveries] (#134): reconnecting a known server
/// after boot opens its existing database, which can need the rebuild. It
/// is never returned by a later [initialize]. The stream is closed by
/// [dispose].
class NativePlatformBootstrap implements PlatformBootstrap {
  NativePlatformBootstrap({
    EncryptionKeyService? keyService,
    EncryptedExecutorFactory? executorFactory,
    EncryptedExecutorFactory? imageCacheExecutorFactory,
    MetaDatabase Function(QueryExecutor executor)? metaDatabaseFactory,
    ServerRepository Function(MetaDatabase database)? serverRepositoryFactory,
    DevicePreferencesRepository Function(MetaDatabase database)?
    devicePreferencesRepositoryFactory,
    NativeOrchestratorFactory? orchestratorFactory,
    Future<HydratedStorageDirectory> Function()? hydratedDirectoryProvider,
    Future<void> Function(DependencyContainer container)? rootModule,
    DeepLinkSource Function()? deepLinkSourceFactory,
    Future<void> Function()? deleteStoredSessions,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.platform.native_bootstrap'),
       assert(
         executorFactory == null || keyService != null,
         'When injecting executorFactory you must also inject the same '
         'keyService it was built with: the MetaDB executor and the '
         'per-server storage installers must share one EncryptionKeyService, '
         'otherwise they key off different services and silently diverge.',
       ),
       assert(
         imageCacheExecutorFactory == null || keyService != null,
         'When injecting imageCacheExecutorFactory you must also inject the '
         'same keyService it was built with: the game image cache opens '
         "under each server's key, which the storage installer may replace "
         '(#428), so both must key off one EncryptionKeyService.',
       ),
       _keyService = keyService ?? SecureStorageEncryptionKeyService.platform(),
       _metaDatabaseFactory = metaDatabaseFactory ?? MetaDatabase.new,
       _serverRepositoryFactory =
           serverRepositoryFactory ?? ServerRepositoryImpl.new,
       _devicePreferencesRepositoryFactory =
           devicePreferencesRepositoryFactory ??
           DevicePreferencesRepositoryImpl.new,
       _orchestratorFactory = orchestratorFactory ?? _defaultOrchestrator,
       _hydratedDirectoryProvider =
           hydratedDirectoryProvider ?? _defaultHydratedDirectory,
       _rootModule = rootModule ?? registerNativeRootModule,
       _deepLinkSourceFactory =
           deepLinkSourceFactory ?? AppLinksDeepLinkSource.new,
       _deleteStoredSessions =
           deleteStoredSessions ?? TokenStorageService.deleteAllStoredSessions {
    _executorFactory =
        executorFactory ?? EncryptedExecutorFactory(keyService: _keyService);
    _imageCacheExecutorFactory =
        imageCacheExecutorFactory ??
        EncryptedExecutorFactory(
          keyService: _keyService,
          baseDirectoryProvider: getApplicationCacheDirectory,
        );
  }

  final BgeLogger _logger;
  final EncryptionKeyService _keyService;
  final Future<void> Function() _deleteStoredSessions;
  late final EncryptedExecutorFactory _executorFactory;

  /// Opens each server's game image cache (#449) beneath the platform's
  /// cache directory, which the operating system may empty.
  late final EncryptedExecutorFactory _imageCacheExecutorFactory;
  final MetaDatabase Function(QueryExecutor executor) _metaDatabaseFactory;
  final ServerRepository Function(MetaDatabase database)
  _serverRepositoryFactory;
  final DevicePreferencesRepository Function(MetaDatabase database)
  _devicePreferencesRepositoryFactory;
  final NativeOrchestratorFactory _orchestratorFactory;
  final Future<HydratedStorageDirectory> Function() _hydratedDirectoryProvider;
  final Future<void> Function(DependencyContainer container) _rootModule;
  final DeepLinkSource Function() _deepLinkSourceFactory;

  /// The root container [createRootContainer] last built, which holds the
  /// device's [ConnectivityService] (#449). Null until it has built one.
  DependencyContainer? _rootContainer;

  MetaDatabase? _metaDatabase;
  ServerOrchestrator? _orchestrator;
  ServerRepository? _serverRepository;

  /// `bgeServerId`s whose database was rebuilt during boot and not yet
  /// reported; see the class docs.
  final Set<String> _unreportedRecoveries = {};

  /// Backs [BootstrapResult.laterRecoveries]; see the class docs.
  final _laterRecoveries = StreamController<List<ServerConfig>>.broadcast();

  /// Set by the first [dispose] call and returned to every later one.
  Future<void>? _disposal;

  /// Completes when the latest [initialize] or [reset] ends, however it
  /// ends. The shell never runs the two at once: `resetAndRetry` awaits the
  /// reset before it starts the next attempt.
  Future<void>? _operationEnded;

  @override
  bool get browserOwnsBack => false;

  @override
  bool get supportsReset => true;

  @override
  bool countsTowardReset(Object error) => true;

  /// Builds the native root container (#72): a fresh, isolated
  /// [DependencyContainerImpl] populated by the injected root module
  /// (production default: [registerNativeRootModule] — [BuildInfo] via a
  /// defensive, time-bounded plugin read, plus the durable
  /// [FeedbackSink]; #35, #69).
  ///
  /// Fresh per call, no shared global GetIt state — see the contract on
  /// [PlatformBootstrap.createRootContainer], including the no-throw
  /// requirement the default module honors per-registration. The latest one
  /// is remembered: each session's game image loader reads the device's
  /// [ConnectivityService] from it (#449).
  ///
  /// **Dispose-partial guard** (deferred from #74's review, landed with
  /// #69): a module that throws mid-population — a contract violation —
  /// would otherwise leak whatever it registered before the throw, since
  /// `runBgeApp` discards the container for its empty fallback. The
  /// partial container is disposed here first, then the violation
  /// propagates unchanged.
  @override
  Future<DependencyContainer> createRootContainer() async {
    final container = DependencyContainerImpl();
    try {
      await _rootModule(container);
    } on Object {
      try {
        await container.dispose();
      } on Object catch (error, stackTrace) {
        // Never mask the module's own failure — the original error is
        // the one runBgeApp must breadcrumb.
        _logger.warn(
          'Partial root container disposal failed after a module throw; '
          'original module error rethrown',
          error: error,
          stackTrace: stackTrace,
        );
      }
      rethrow;
    }
    return _rootContainer = container;
  }

  /// The root's [ConnectivityService], or null when no root container is
  /// built, or it is disposed or has none: the session's game image loader
  /// asks it before re-checking a stored image (#449).
  ConnectivityService? _rootConnectivity() {
    final root = _rootContainer;
    if (root == null || !root.isRegistered<ConnectivityService>()) return null;
    return root.get<ConnectivityService>();
  }

  /// Native out-of-band deep-link channel (#10): the `app_links`-backed
  /// source delivering `bge://` URLs, launch link included. The factory is
  /// injectable so shell wiring tests never touch a real platform channel.
  @override
  DeepLinkSource? createDeepLinkSource() => _deepLinkSourceFactory();

  /// Whether this platform also persists logs to a rotating file, on top
  /// of the `developer.log` console/Logcat sink (issue #100). Base is
  /// `false` — mobile keeps Logcat only. `DesktopPlatformBootstrap`
  /// overrides this to `true`.
  bool get enableFileLog => false;

  /// This platform's process-wide log sink (issue #100): the
  /// `developer.log`-backed [DeveloperLogSink] always (DevTools console +
  /// Logcat), plus a [RotatingFileLogSink] when [enableFileLog].
  ///
  /// Synchronous and safe to call *before*
  /// `WidgetsFlutterBinding.ensureInitialized()`: construction is pure and
  /// the file sink defers its directory lookup to first write. Level
  /// filtering is applied upstream by `ShellObservability`; the sinks
  /// themselves never drop records.
  @override
  LogSink createLogSink() {
    final console = DeveloperLogSink();
    if (!enableFileLog) return console;
    return CompositeLogSink([
      console,
      RotatingFileLogSink(directoryProvider: _resolveLogDirectory),
    ]);
  }

  /// Throws [StateError] once [dispose] has been called — including when
  /// the call lands mid-attempt, in which case the attempt releases what it
  /// built instead of committing it (#384).
  @override
  Future<BootstrapResult> initialize() => _track(_initialize());

  Future<BootstrapResult> _initialize() async {
    _throwIfDisposed();
    // Retry hygiene: release anything a previous failed attempt left open.
    await _release();

    MetaDatabase? meta;
    ServerOrchestrator? orchestrator;
    try {
      meta = _metaDatabaseFactory(_executorFactory.metaExecutor());
      // Drift opens lazily; force the open now so key/cipher errors
      // (e.g. DatabaseKeyError) surface here, on the retryable error
      // path, instead of at an arbitrary later query.
      await meta.customSelect('SELECT 1').get();
      // The orchestrator restores every connected server, opening each
      // one's database. Disposed already, that is work the exit deadline
      // pays for only to undo it (#226).
      _throwIfDisposed();

      final serverRepository = _serverRepositoryFactory(meta);
      final preferencesRepository = _devicePreferencesRepositoryFactory(meta);

      orchestrator = _orchestratorFactory(
        serverRepository: serverRepository,
        preferencesRepository: preferencesRepository,
        contextFactory: buildNativeServerContextFactory(
          executorFactory: _executorFactory,
          imageCacheExecutorFactory: _imageCacheExecutorFactory,
          keyService: _keyService,
          sessionTombstones: SessionTombstoneStoreImpl(meta),
          onRecovery: _onServerDatabaseRecovered,
          connectivity: _rootConnectivity,
        ),
      );
      await orchestrator.initialize();

      final servers = await serverRepository.getAllServers();

      // Disposed while this attempt was in flight. Nothing is left to reach
      // these handles, so throwing here sends them through the rollback
      // below rather than committing them after the teardown has run.
      _throwIfDisposed();

      // Saved servers with none active fail the attempt, through the
      // rollback below (#217).
      if (servers.isNotEmpty && orchestrator.activeServerId == null) {
        throw NoServerRestoredError(registeredCount: servers.length);
      }

      // Commit state only on success (established orchestrator invariant).
      _metaDatabase = meta;
      _orchestrator = orchestrator;
      _serverRepository = serverRepository;
      final recoveredServers = [
        for (final server in servers)
          if (_unreportedRecoveries.contains(server.bgeServerId)) server,
      ];
      _unreportedRecoveries.clear();
      return BootstrapResult(
        hasServer: servers.isNotEmpty,
        orchestrator: orchestrator,
        knownServerLookup: ServerRepositoryKnownServerLookup(
          serverRepository: serverRepository,
        ),
        registeredServers: ServerRepositoryRegisteredServers(
          serverRepository: serverRepository,
        ),
        // #37: the platform-neutral auth seam the shell provisions the
        // auth bloc from. A thin read-only adapter over the orchestrator;
        // owns no resources, so it needs no separate teardown.
        activeServerScope: OrchestratorActiveServerScope(
          orchestrator: orchestrator,
        ),
        recoveredServers: recoveredServers,
        laterRecoveries: _laterRecoveries.stream,
      );
    } on Object catch (_) {
      // Roll back without masking the original error: secondary disposal
      // failures are logged as breadcrumbs for feedback reports, never
      // thrown — the bootstrap failure being rethrown is the one the
      // user (and the error screen) must see.
      if (orchestrator != null) {
        try {
          await orchestrator.dispose();
        } on Object catch (error, stackTrace) {
          _logger.warn(
            'Orchestrator disposal failed during bootstrap rollback; '
            'original bootstrap error rethrown',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
      if (meta != null) {
        try {
          await meta.close();
        } on Object catch (error, stackTrace) {
          _logger.warn(
            'Meta database close failed during bootstrap rollback; '
            'original bootstrap error rethrown',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
      rethrow;
    }
  }

  /// The storage installer's recovery hook; see the class docs.
  void _onServerDatabaseRecovered(DatabaseRecoveryEvent event) {
    _logger.warn(
      'Rebuilt a server database that no key could open; changes on this '
      'device that the server never received are lost',
      context: {
        'bgeServerId': event.bgeServerId,
        'failure': event.failure.name,
      },
    );
    // Only a successful boot sets _orchestrator: this rebuild came after it.
    if (_orchestrator == null) {
      _unreportedRecoveries.add(event.bgeServerId);
      return;
    }
    unawaited(_reportLaterRecovery(event.bgeServerId));
  }

  /// The lookup is asynchronous, so the bootstrap may have been disposed by
  /// the time it answers; adding to the closed controller would throw.
  Future<void> _reportLaterRecovery(String bgeServerId) async {
    try {
      final repository = _serverRepository;
      final config = await repository?.getServerByBgeId(bgeServerId);
      if (config == null || _laterRecoveries.isClosed) return;
      _laterRecoveries.add([config]);
    } on Object catch (error) {
      _logger.warn(
        'Could not look up a server whose database was rebuilt after boot; '
        'the user is not told',
        context: {
          'bgeServerId': bgeServerId,
          // The type only: a database error's message can carry a path.
          'error': error.runtimeType.toString(),
        },
      );
    }
  }

  /// A [dispose] that lands mid-reset waits for it to finish, so an exit
  /// cannot fall between the key delete and the file delete (#384). Once
  /// [dispose] has been called, this throws [StateError] and deletes
  /// nothing: no later [dispose] would be there to wait for it.
  @override
  Future<void> reset() => _track(_reset());

  Future<void> _reset() async {
    _throwIfDisposed();
    _logger.warn('Resetting device-local meta state (user confirmed)');
    await _release();
    // Before the database goes, and its markers with it: a session left behind
    // would come back when the same server is added again (#356). Best-effort,
    // since a keychain fault must not stop the reset the user asked for.
    try {
      await _deleteStoredSessions();
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Could not delete the stored sessions during reset; adding the same '
        'server again can read them',
        error: error,
        stackTrace: stackTrace,
      );
    }
    // Key first, then file — the recovery ordering established in
    // StorageScopeInstaller: a crash in between must not leave an
    // encrypted database whose key still exists and looks healthy.
    await _keyService.deleteMetaKey();
    final databaseFile = await _executorFactory.resolveDatabaseFile(
      EncryptedExecutorFactory.metaDatabaseRelativePath,
    );
    final companions = [
      databaseFile,
      File('${databaseFile.path}-wal'),
      File('${databaseFile.path}-shm'),
      File('${databaseFile.path}-journal'),
    ];
    for (final file in companions) {
      // Best-effort: the exists/delete window is a TOCTOU race (the
      // file may vanish or lock between the two calls), and a companion
      // that is already gone is success, not failure. Attempt the delete
      // and swallow FileSystemException — a genuinely undeletable file is
      // breadcrumbed rather than aborting the reset the user asked for.
      try {
        // The async call keeps file IO off the isolate; the sync variant the
        // lint prefers would block it.
        // ignore: avoid_slow_async_io
        if (await file.exists()) {
          await file.delete();
        }
      } on FileSystemException catch (error, stackTrace) {
        _logger.warn(
          'Best-effort delete of a meta database file failed during reset',
          error: error,
          stackTrace: stackTrace,
          context: {'path': file.path},
        );
      }
    }
    _logger.info('Device-local meta state reset complete');
  }

  @override
  Future<HydratedStorageDirectory> hydratedStorageDirectory() =>
      _hydratedDirectoryProvider();

  /// Ends this bootstrap and releases what it holds (#384).
  ///
  /// Every caller gets the same future, so a second caller waits for the
  /// teardown the first one started instead of returning while it is still
  /// closing. #226's exit hook grants the exit when this returns.
  @override
  Future<void> dispose() => _disposal ??= _dispose();

  Future<void> _dispose() async {
    // An attempt in flight holds handles it has not committed yet. It sees
    // _disposal and rolls them back; wait for that, so that returning here
    // means everything is closed. A reset in flight is waited for whole.
    await _operationEnded;
    await _release();
    await _laterRecoveries.close();
  }

  /// Records [operation] as the one [dispose] waits for. Its error, if any,
  /// is the caller's; dispose() only waits for the end. Operations never
  /// overlap (a caller rule on [PlatformBootstrap.initialize]), so the
  /// latest is the only one in flight.
  Future<T> _track<T>(Future<T> operation) {
    _operationEnded = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  /// Releases the resources held by the current bootstrap, if any, without
  /// ending it: [initialize] calls this before each attempt and [reset]
  /// before deleting the files, and both must leave the bootstrap usable.
  Future<void> _release() async {
    final orchestrator = _orchestrator;
    _orchestrator = null;
    _serverRepository = null;
    final meta = _metaDatabase;
    _metaDatabase = null;
    if (orchestrator != null) {
      try {
        await orchestrator.dispose();
      } on Object catch (error, stackTrace) {
        _logger.warn(
          'Orchestrator disposal failed',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    if (meta != null) {
      try {
        await meta.close();
      } on Object catch (error, stackTrace) {
        _logger.warn(
          'Meta database close failed',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }

  /// The same exception `ServerOrchestratorImpl` throws once disposed.
  void _throwIfDisposed() {
    if (_disposal != null) {
      throw StateError('NativePlatformBootstrap has been disposed.');
    }
  }

  static ServerOrchestrator _defaultOrchestrator({
    required ServerRepository serverRepository,
    required DevicePreferencesRepository preferencesRepository,
    required ServerContextFactory contextFactory,
  }) => ServerOrchestratorImpl(
    serverRepository: serverRepository,
    preferencesRepository: preferencesRepository,
    contextFactory: contextFactory,
  );

  static Future<HydratedStorageDirectory> _defaultHydratedDirectory() async =>
      HydratedStorageDirectory((await getApplicationSupportDirectory()).path);

  /// Resolves (creating if needed) `<application-support>/logs` for the
  /// rotating file sink (#100). Runs on the first log write — after the
  /// binding is up — so it can safely use `path_provider`.
  static Future<Directory> _resolveLogDirectory() async {
    final support = await getApplicationSupportDirectory();
    final logDir = Directory('${support.path}${Platform.pathSeparator}logs');
    await logDir.create(recursive: true);
    return logDir;
  }
}
