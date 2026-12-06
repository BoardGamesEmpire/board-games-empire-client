import 'package:friends/src/data/friendship_store.dart';
import 'package:interfaces/orchestration.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

/// Registers the session's [FriendshipStore] when a user session activates
/// (#1213).
///
/// It lives in the user scope so the list ends with the session: the next
/// user starts with none, and a read still out when the scope closes emits
/// nothing (see [FriendshipStore.dispose]).
///
/// It resolves the [FriendshipRemoteDataSource] the network installer
/// registers, per server on native and per session on web, which the
/// user-scope container view falls through to. On web it must therefore run
/// after `SessionRemotesInstaller`.
///
/// ## Nothing here may throw or wait
///
/// A throw from [install] aborts activation, and the shell ends the session.
/// So a missing remote registers nothing, which the shell reads as Friends
/// being unavailable. No shipping composition reaches that guard; a
/// container assembled by hand, in a test, does. Nothing is read here
/// either: each screen reads the list when it opens.
class FriendshipStoreInstaller implements UserScopeInstaller {
  const FriendshipStoreInstaller();

  static final BgeLogger _log = BgeLogger('bge.friends.install');

  @override
  Future<void> install(
    DependencyContainer container,
    ScopedServer server,
    String userId,
  ) async {
    if (!container.isRegistered<FriendshipRemoteDataSource>()) {
      _log.debug(
        'No friendship client on this server; skipping the store',
        context: {'serverId': server.serverId},
      );
      return;
    }

    container.registerSingleton<FriendshipStore>(
      FriendshipStore(
        remote: container.get<FriendshipRemoteDataSource>(),
        userId: userId,
      ),
      dispose: (store) => store.dispose(),
    );
  }
}
