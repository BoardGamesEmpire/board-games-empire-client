import 'package:drift_storage/src/databases/database_files.dart';
import 'package:drift_storage/src/databases/encrypted_executor_factory.dart';
import 'package:drift_storage/src/databases/game_image_database.dart';
import 'package:drift_storage/src/repositories/game_image_cache_impl.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/services.dart';
import 'package:models/domain.dart';
import 'package:path/path.dart' as p;
import 'package:storage_interface/storage_interface.dart';

/// [ServerScopeInstaller] for a server's game image cache (#449): opens its
/// [GameImageDatabase] and registers it in the server's scope, or registers
/// nothing when it can't.
///
/// Each user reads it through the `GameImageCache` that
/// `UserSessionScopeInstaller` registers over it.
///
/// ## Where, and under which key
///
/// One file per server, at [relativePathFor] beneath the factory's base
/// directory. Production gives this installer a factory over the platform's
/// cache directory, which the operating system may empty; nothing here
/// needs to survive that.
///
/// The file is encrypted under the server's own key, by
/// [ServerConfig.bgeServerId], as the server's database is. sqlite3mc keeps a
/// random salt in each file's first 16 bytes, so the cache and the server's
/// database derive different page keys from that one passphrase.
///
/// ## A cache that won't open
///
/// The open is forced inside [install] (`SELECT 1`), and eviction runs right
/// after it, so a file that won't open, or opens with tables that can't be
/// read, is found here and not at a first read. What happens then depends on
/// why:
///
/// - [EncryptionUnavailableError] propagates. A build without cipher support
///   must fail loudly, never fall back to plaintext.
/// - [EncryptionKeyUnavailableError] goes to `onUnavailable`, and nothing is
///   registered. The file is kept: the key may still be stored, intact, and
///   open it next time.
/// - Anything else replaces the file: a wrong key, a file that isn't a
///   database, or an eviction that fails. The error goes to `onReplaced`,
///   so a cause that recurs at every activation shows in the log and not
///   only as a cache that keeps starting empty. Then the file is deleted,
///   with its `-wal`, `-shm` and `-journal` companions, and opened and
///   evicted once more as a new, empty cache. If that fails too, the error
///   goes to `onUnavailable` and nothing is registered. Nothing is shown to
///   the user either way.
///
/// An eviction that fails counts as a failed open because nothing else would
/// repair it: a cache with broken tables would report the same failure at
/// every activation.
///
/// Each database that fails is closed before a hook hears of it, so a hook
/// that throws leaves none open. Apart from [EncryptionUnavailableError] and
/// a hook that throws, [install] never throws. A cache that can't open never
/// fails the server's activation: its sessions run uncached, with covers
/// from the network alone.
///
/// ## Eviction on open
///
/// Images unused for [GameImageCacheImpl.unusedFor] are evicted each time
/// the database opens, before it is registered: the least recently used
/// first, until the bytes evicted reach [maxEvictedOnOpen], and the rest at
/// later opens. That last image can
/// carry the total past the budget by less than
/// `GameImageCache.maxStoredBytes`.
///
/// Bounded because activation waits for it, and the app's first screen
/// waits for activation. On a desktop, evicting a full cache's 256 MiB at
/// once took about 3 seconds, and 4 MiB about 80 milliseconds; a phone is
/// slower. Images left over
/// cost only space under the cap, and they are the least recently used, so
/// a write that takes the cache over the cap evicts them first.
///
/// ## Registration
///
/// The [GameImageDatabase], whose `dispose:` hook closes it when the server
/// scope is torn down.
class GameImageCacheScopeInstaller implements ServerScopeInstaller {
  /// Creates the installer.
  ///
  /// [cacheExecutorFactory] builds the encrypted executor and resolves file
  /// paths, beneath the base directory it was given. [now] is the clock
  /// eviction reads, [DateTime.now] when null. [_onReplaced] hears the
  /// failure that has a cache replaced with an empty one, and
  /// [_onUnavailable] every failure that leaves the server without a cache;
  /// when null, they are dropped.
  GameImageCacheScopeInstaller({
    required EncryptedExecutorFactory cacheExecutorFactory,
    DateTime Function()? now,
    this._onReplaced,
    this._onUnavailable,
  }) : _factory = cacheExecutorFactory,
       _now = now ?? DateTime.now;

  final EncryptedExecutorFactory _factory;
  final DateTime Function() _now;
  final void Function(Object error, StackTrace stackTrace)? _onReplaced;
  final void Function(Object error, StackTrace stackTrace)? _onUnavailable;

  /// The bytes of images one open evicts before it stops; the last image it
  /// evicts can take it past this (see "Eviction on open").
  static const int maxEvictedOnOpen = 4 * 1024 * 1024;

  /// The cache's path beneath the factory's base directory, by the server's
  /// local id, as [ServerConfig.databasePath] is.
  static String relativePathFor(ServerConfig config) =>
      p.join('game_images', config.id, 'game_images.db');

  @override
  Future<void> install(
    DependencyContainer container,
    ServerConfig config,
  ) async {
    final db = await _openOrReplace(config);
    if (db == null) return;

    try {
      container.registerSingleton<GameImageDatabase>(
        db,
        dispose: (database) => database.close(),
      );
    } on Object catch (_) {
      // Never leave an opened database unregistered.
      await closeQuietly(db);
      rethrow;
    }
  }

  /// The opened and evicted database, or null when neither the file nor a
  /// new one gets that far.
  Future<GameImageDatabase?> _openOrReplace(ServerConfig config) async {
    try {
      return await _openAndEvict(config);
    } on EncryptionKeyUnavailableError catch (error, stackTrace) {
      _onUnavailable?.call(error, stackTrace);
      return null;
    } on Object catch (error, stackTrace) {
      if (error is EncryptionUnavailableError) rethrow;
      // Replaced below: a cache is not worth repairing.
      _onReplaced?.call(error, stackTrace);
    }

    try {
      await deleteDatabaseFiles(
        await _factory.resolveDatabaseFile(relativePathFor(config)),
      );
      return await _openAndEvict(config);
    } on Object catch (error, stackTrace) {
      if (error is EncryptionUnavailableError) rethrow;
      _onUnavailable?.call(error, stackTrace);
      return null;
    }
  }

  /// Constructs the database over the encrypted executor, forces the open,
  /// and evicts images unused for [GameImageCacheImpl.unusedFor] until
  /// the bytes evicted reach [maxEvictedOnOpen]. On any failure the
  /// database is closed before the error leaves.
  Future<GameImageDatabase> _openAndEvict(ServerConfig config) async {
    final db = GameImageDatabase(
      _factory.serverExecutor(
        config.bgeServerId,
        relativeDatabasePath: relativePathFor(config),
      ),
    );
    try {
      await db.customSelect('SELECT 1').get();
      await db.evictUnusedBefore(
        _now().toUtc().subtract(GameImageCacheImpl.unusedFor),
        maxBytes: maxEvictedOnOpen,
      );
      return db;
    } on Object catch (_) {
      await closeQuietly(db);
      rethrow;
    }
  }
}
