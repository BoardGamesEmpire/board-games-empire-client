import 'package:flutter_test/flutter_test.dart';
import 'package:friends/friends.dart';
import 'package:game_catalog/game_catalog.dart';
import 'package:native_platform/native_platform.dart';

/// Native's user-scope list holds the installer that registers the session's
/// friendship store (#1213) once, right after
/// [DataGatewaySearchGrantInstaller], where the web list holds it too.
///
/// The installer's own behaviour is tested where it lives, in the friends
/// package. The web list has its own equivalent in
/// `packages/platform/web/test/web_user_scope_installers_test.dart`.
void main() {
  test('has one FriendshipStoreInstaller, right after the '
      'DataGatewaySearchGrantInstaller', () {
    final installers = buildNativeUserScopeInstallers();

    expect(installers.whereType<FriendshipStoreInstaller>(), hasLength(1));
    expect(
      installers.indexWhere((i) => i is FriendshipStoreInstaller),
      installers.indexWhere((i) => i is DataGatewaySearchGrantInstaller) + 1,
    );
  });
}
