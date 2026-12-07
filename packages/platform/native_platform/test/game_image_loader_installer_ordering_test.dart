import 'package:drift_storage/drift_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/services.dart';
import 'package:native_platform/native_platform.dart';
import 'package:native_platform/src/images/game_image_loader_installer.dart';

/// Native's user-scope list holds the game image loader's installer (#449)
/// once, right after [UserSessionScopeInstaller]: the loader reads the
/// session's `GameImageCache`, which that installer registers, and an
/// installer can only resolve what a predecessor registered.
///
/// The installer's own behaviour is tested in
/// `test/images/game_image_loader_installer_test.dart`. The web list has no
/// equivalent: web registers no game image cache.
void main() {
  test(
    'GameImageLoaderInstaller runs right after UserSessionScopeInstaller',
    () {
      final installers = buildNativeUserScopeInstallers();

      expect(installers.whereType<GameImageLoaderInstaller>(), hasLength(1));
      expect(
        installers.indexWhere((i) => i is GameImageLoaderInstaller),
        installers.indexWhere((i) => i is UserSessionScopeInstaller) + 1,
      );
    },
  );

  test('it is given the connectivity the list is built with', () {
    ConnectivityService? connectivity() => null;

    expect(
      buildNativeUserScopeInstallers(connectivity: connectivity)
          .whereType<GameImageLoaderInstaller>()
          .single
          .connectivity,
      same(connectivity),
    );
    expect(
      buildNativeUserScopeInstallers()
          .whereType<GameImageLoaderInstaller>()
          .single
          .connectivity,
      isNull,
    );
  });
}
