import 'dart:async';

import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

import 'package:sync_queue/src/session_confirming_sender.dart';
import 'package:sync_queue/src/sync_operation_sender_impl.dart';
import 'package:sync_queue/src/sync_queue_drain.dart';

/// Registers the session's [SyncOperationSender] (#121): the one delivery
/// path the queue drain and the inline creates share, the household
/// create's and the event create form's (`CreateEventBloc`, #499).
///
/// Both composition roots hold it, `buildNativeUserScopeInstallers` and
/// `buildWebUserScopeInstallers`, because the create screens send through it
/// on both, and the queue drain runs over it on both too (#447).
///
/// It resolves the [SyncQueueRepository], [HouseholdRepository],
/// [GameCollectionRepository], [EventRepository] and
/// [CollectionSharingRepository] that `UserSessionScopeInstaller` registers,
/// and the four remotes the network installer registers per server, which
/// the user-scope container view falls through to. So it must run after
/// `UserSessionScopeInstaller` in whichever list holds it. On web the view
/// finds the session's own remotes first, which `SessionRemotesInstaller`
/// registers ahead of this (#587). The network installer registers the event
/// remote on native and web alike, so requiring it (#499) strands no
/// household or collection op on either, and the same holds for the
/// collection sharing remote (#493).
///
/// The [GamePoolRefresher] the sender asks after a collection sharing change
/// lands (#493) is optional: `HouseholdHydrateInstaller` registers one only
/// with a game pool to write to, and runs before this on both platforms.
///
/// Once a delivery ends after the sender held an op back behind an earlier
/// one, it asks the session's [SyncQueueDrain] for a pass, which sends the
/// held op in order (#493). The drain is resolved then, not here.
///
/// ## Nothing here may throw
///
/// A throw from [install] aborts activation, and the shell ends the session.
/// A missing collaborator therefore registers nothing: the create routes then
/// read as unavailable, which is the truth, rather than failing the sign-in.
/// No shipping composition reaches that guard; a container assembled by hand,
/// in a test, does.
///
/// ## Whose session it sends as (#432)
///
/// Where the server scope has a [SessionIdentityGuard] — web — the sender is
/// a [SessionConfirmingSender], which asks before each delivery whether the
/// session is still this user's. Native has none and gets the sender bare.
class SyncSenderInstaller implements UserScopeInstaller {
  const SyncSenderInstaller();

  static final BgeLogger _log = BgeLogger('bge.sync.sender.install');

  @override
  Future<void> install(
    DependencyContainer container,
    ScopedServer server,
    String userId,
  ) async {
    if (!container.isRegistered<SyncQueueRepository>() ||
        !container.isRegistered<HouseholdRepository>() ||
        !container.isRegistered<HouseholdRemoteDataSource>() ||
        !container.isRegistered<GameCollectionRepository>() ||
        !container.isRegistered<GameCollectionRemoteDataSource>() ||
        !container.isRegistered<EventRepository>() ||
        !container.isRegistered<EventRemoteDataSource>() ||
        !container.isRegistered<CollectionSharingRepository>() ||
        !container.isRegistered<CollectionSharingRemoteDataSource>()) {
      _log.debug(
        'No queue, cache or client to send through on this server; '
        'skipping the sender',
        context: {'serverId': server.serverId},
      );
      return;
    }

    final SyncOperationSender sender = SyncOperationSenderImpl(
      queue: container.get<SyncQueueRepository>(),
      households: container.get<HouseholdRepository>(),
      householdRemote: container.get<HouseholdRemoteDataSource>(),
      collection: container.get<GameCollectionRepository>(),
      collectionRemote: container.get<GameCollectionRemoteDataSource>(),
      events: container.get<EventRepository>(),
      eventRemote: container.get<EventRemoteDataSource>(),
      sharing: container.get<CollectionSharingRepository>(),
      sharingRemote: container.get<CollectionSharingRemoteDataSource>(),
      gamePool: container.isRegistered<GamePoolRefresher>()
          ? container.get<GamePoolRefresher>()
          : null,
      // Resolved when asked: [SyncQueueDrainInstaller] registers the drain
      // after this, over the sender registered here.
      onHeldOpMayGo: () {
        if (container.isRegistered<SyncQueueDrain>()) {
          unawaited(container.get<SyncQueueDrain>().drainAfterChange());
        }
      },
    );

    // Nothing to dispose: it holds no resources of its own, and what it
    // writes through goes with the session.
    container.registerSingleton<SyncOperationSender>(
      container.isRegistered<SessionIdentityGuard>()
          ? SessionConfirmingSender(
              inner: sender,
              guard: container.get<SessionIdentityGuard>(),
              userId: userId,
            )
          : sender,
    );
  }
}
