import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/services.dart';
import 'package:models/domain.dart';
import 'package:native_platform/src/images/cached_game_image.dart';
import 'package:native_platform/src/images/game_image_loader.dart';
import 'package:native_platform/src/images/game_image_log.dart';
import 'package:ui/ui.dart';

/// Registers the session's [BgeImageLoader] when a user session activates on
/// native (#449): a [GameImageLoader] over the [GameImageCache] that
/// `UserSessionScopeInstaller` registers for the same user.
///
/// It must run after that installer, which it resolves the cache from. When
/// the session has no cache, because the server's cache couldn't open, it
/// registers nothing: the app's image source then leaves every cover to the
/// network, as it does on web.
///
/// The loader re-checks a stored image unless [connectivity] says the device
/// is offline. The loader's background errors, a failed write or
/// re-check among them, are logged by [logGameImageError]. It resolves
/// nothing else, never throws, and never waits.
class GameImageLoaderInstaller implements UserScopeInstaller {
  const GameImageLoaderInstaller({this.connectivity});

  /// The device's [ConnectivityService], or null when there is none, asked
  /// each time a stored image comes due a check.
  ///
  /// A function, not a lookup in the session's container: the service is a
  /// root singleton, and no server or user scope can see the root. With no
  /// function, none answering, or one that can't tell
  /// ([ConnectivityState.unknown]), the device counts as online.
  final ConnectivityService? Function()? connectivity;

  @override
  Future<void> install(
    DependencyContainer container,
    ScopedServer server,
    String userId,
  ) async {
    if (!container.isRegistered<GameImageCache>()) return;
    final connectivity = this.connectivity;
    container.registerSingleton<BgeImageLoader>(
      GameImageLoader(
        cache: container.get<GameImageCache>(),
        userId: userId,
        isOnline: connectivity == null
            ? CachedGameImage.alwaysOnline
            : () => _isOnline(connectivity()),
        onBackgroundError: (error, stackTrace) => logGameImageError(
          'A game image could not be read, stored or re-checked; its load '
          'went on without that step',
          error,
          stackTrace,
        ),
      ),
    );
  }

  static bool _isOnline(ConnectivityService? connectivity) =>
      connectivity == null || connectivity.current != ConnectivityState.offline;
}
