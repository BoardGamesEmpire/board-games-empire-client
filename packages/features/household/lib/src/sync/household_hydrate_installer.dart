import 'dart:async';

import 'package:household/src/settings/household_departures.dart';
import 'package:household/src/settings/household_restorer.dart';
import 'package:household/src/sync/excluded_games_sync.dart';
import 'package:household/src/sync/household_game_pool_sync.dart';
import 'package:household/src/sync/household_hydration_status.dart';
import 'package:household/src/sync/household_hydrator.dart';
import 'package:household/src/sync/household_refresher.dart';
import 'package:household/src/sync/refresh_after_membership_change.dart';
import 'package:hydration/hydration.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

/// Starts the household hydrate when a user session activates (#267).
///
/// Lives beside the hydrator it drives, and is shared by both composition
/// roots — `buildNativeUserScopeInstallers` and `buildWebUserScopeInstallers`
/// each hold this same installer rather than a platform copy of it (#125).
///
/// It sat in `native_platform` until #125, on the reasoning that only a
/// composition root can see both halves of what the hydrator needs: a
/// [HouseholdRepository] (registered in the user-session scope by
/// `UserSessionScopeInstaller`) and a [HouseholdRemoteDataSource] (registered
/// per-server by the network installer, resolved here because the user-scope
/// container view falls through to the per-server scope). The constraint was
/// real but it was `drift_storage`'s — that package does not depend on
/// `network_interface` at all. This one does, and on `interfaces` besides, so
/// it can see both halves without a platform package's help.
///
/// This installer must run **after** `UserSessionScopeInstaller` in whichever
/// list holds it; installers run in list order and may resolve what a
/// predecessor registered. On web that includes `SessionRemotesInstaller`,
/// which registers the session's own [HouseholdRemoteDataSource] for the
/// view to find ahead of the server's (#587).
///
/// ## Nothing here may throw
///
/// A throw from [install] aborts user-session scope activation, and the
/// shell **ends the session** — the bootstrap gate does not advance and
/// `AuthSessionStartFailed` is dispatched. So:
///
/// - the drain is started **unawaited**, because awaiting it would put the
///   network on the sign-in path (#267). The household list renders
///   reactively off the local cache, so hydration is a refresh, not a
///   precondition for the screen;
/// - a missing [HouseholdRemoteDataSource] is a no-op rather than a
///   resolution failure.
///
/// ## Which compositions reach that guard (#125)
///
/// This is the canonical statement; the readers of an absent
/// [HouseholdHydrationStatus] cite it rather than restating it.
///
/// [install] runs only where a composition supplied user installers, and the
/// guard fires only when the user tier registered a [HouseholdRepository]
/// while no [HouseholdRemoteDataSource] is reachable. Since #125 both network
/// installers register the remote unconditionally — `registerServerNetwork`
/// and `registerServerNetworkWeb` alike — so **no shipping composition
/// reaches it**: a container that has a user tier has a network stack too.
/// What reaches it is a container assembled by hand without one, which in
/// practice means a test scope.
///
/// Note which case is *not* this one. A composition with the network stack
/// and no user tier — the storage-less web bootstrap, and either platform
/// between sign-outs — has the remote and no repository, and never calls
/// [install] at all.
///
/// The guard stays regardless: a throw here ends the session, so the cost of
/// being wrong about the above is a user who cannot sign in.
///
/// The hydrator swallows its own failures; the `unawaited` here is
/// deliberate rather than incidental, and `HydratePass` keeps it that way
/// even if that ever changes: it catches whatever a drain throws.
///
/// ## Publishing what the drain is doing (#269)
///
/// The outcome used to be discarded here, which left the household list
/// unable to tell an empty cache that is *filling* from one that is
/// *empty*, or a failed refresh from a successful one — `watchHouseholds()`
/// answers neither. So this registers a [HouseholdHydrationStatus] in the
/// session scope, and a `HydratePass` drives it around the drain.
///
/// Where there is no household client, **nothing is registered**: a reader
/// treats an absent status as idle, which is the truth, whereas a
/// permanently-idle registered one would be a claim the screen cannot see
/// through.
///
/// The status is marked running **synchronously**, before the unawaited
/// drain takes its first turn. The list screen can be built inside that
/// window, and an idle status there would render "no households yet" over
/// a cache that is about to fill — the exact flash this decision exists to
/// prevent.
///
/// ## What this decides (#302, #563)
///
/// `HydratePass` is the one place a drain is single-flighted, checked against
/// the session and registered to be re-run; its class doc gives the
/// reasoning. This installer decides only what is the household's:
///
/// - the pass is registered with the session's [SessionRehydrator] as
///   `'household'`, and again as a [HouseholdRefresher] for the retry on the
///   list's and detail screen's refresh banners (#300). It publishes no
///   second status — it drives the one the list is already watching, so the
///   banner clears with nothing added to any screen (#270);
/// - the window a `refreshed` pass ages out of is [staleAfter] (#300).
///   **This widens what every trigger does, deliberately** (#300): after
///   this an app resume or a connectivity edge finding a cache that refreshed
///   longer ago than the window re-drains it, not only the list's own entry
///   trigger;
/// - the hydrator is deliberately not registered. Nothing resolves one by
///   type and it holds no resources to dispose; the pass closes over it. The
///   drain is bounded by the scope anyway — once the session pops, the
///   repository it writes through is disposed and the next write ends the
///   pass.
///
/// An absent [SessionRehydrator] is a no-op, on the same reasoning as an
/// absent household client: a composition without the seam must still sign
/// in normally.
///
/// ## Whose session a pass reads as (#432)
///
/// The pass asks the [SessionIdentityGuard] once per drain, before its first
/// request, and the hydrator asks again before writing each page it reads;
/// this builds that per-page closure from the same guard. On web another tab
/// can move the shared cookie to another user under a tab still presenting
/// the first, and a pass read then would cache the other user's households as
/// this user's. A refused pass reads as `failed`, so the next trigger tries
/// again; by then the shell has usually switched users and this scope is
/// gone. No guard, as on native, is a confirmed session.
class HouseholdHydrateInstaller implements UserScopeInstaller {
  /// [now] overrides the clock the published [HouseholdHydrationStatus]
  /// stamps [staleAfter] against. Production leaves it null, which is the
  /// device clock; a test drives it so a five-minute window does not cost
  /// five real minutes.
  const HouseholdHydrateInstaller({this.now});

  /// How long a successful pass stays current (#300).
  ///
  /// Long enough that flipping between screens does not hit the network on
  /// every visit; short enough that "I fixed the server, let me go look"
  /// works without a restart.
  ///
  /// **Recorded as a guess rather than a measurement.** #300 put the figure
  /// in writing precisely so it would be cheaper to argue with than to
  /// reverse-engineer from a constant. If it turns out wrong, this is the
  /// one place it is wrong in.
  static const Duration staleAfter = Duration(minutes: 5);

  static final BgeLogger _log = BgeLogger('bge.household.hydrate.install');

  /// See the constructor. Null is the device clock.
  final DateTime Function()? now;

  @override
  Future<void> install(
    DependencyContainer container,
    ScopedServer server,
    String userId,
  ) async {
    if (!container.isRegistered<HouseholdRemoteDataSource>()) {
      _log.debug(
        'No household client on this server; skipping hydrate',
        context: {'serverId': server.serverId},
      );
      return;
    }

    final guard = container.isRegistered<SessionIdentityGuard>()
        ? container.get<SessionIdentityGuard>()
        : null;

    final confirmSession = guard == null
        ? null
        : () async =>
              await guard.confirm(userId) == SessionConfirmation.confirmed;

    final hydrator = HouseholdHydrator(
      repository: container.get<HouseholdRepository>(),
      remote: container.get<HouseholdRemoteDataSource>(),
      confirmSession: confirmSession,
    );

    final status = HouseholdHydrationStatus(now: now);
    container.registerSingleton<HouseholdHydrationStatus>(
      status,
      // Close-on-teardown, like the repositories this scope registers. A
      // pass still in flight then reports into a closed status, which
      // drops the update rather than throwing — see
      // [HouseholdHydrationStatus].
      dispose: (s) => s.close(),
    );

    final pass = HydratePass<HydrateOutcome>(
      feature: 'Household',
      drain: hydrator.hydrate,
      status: status,
      failed: HydrateOutcome.failed,
      userId: userId,
      logger: _log,
      guard: guard,
      context: {'serverId': server.serverId},
    )..registerRehydrate(container, 'household', staleAfter: staleAfter);

    // The same pass, reachable by the screens (#300). Registered rather
    // than routed through the [SessionRehydrator]: that seam skips an
    // entry a pass is already running for, which is right for a trigger and
    // wrong for a button someone is waiting on.
    final refresher = HouseholdRefresher(
      pass.run,
      afterChange: pass.runAfterSettled,
    );
    container
      ..registerSingleton<HouseholdRefresher>(refresher)
      // The households a Leave or a Delete is taking away (#1272, #477),
      // which the household screen and its settings screen share while both
      // go. One per session: the next user's screens start with none held.
      // Disposed on teardown, so a screen still on its way out lets go into a
      // disposed one, which takes nothing in.
      ..registerSingleton<HouseholdDepartures>(
        HouseholdDepartures(),
        dispose: (d) => d.dispose(),
      );

    // The restorer behind a delete's Undo and the recently deleted list's
    // rows (#413, #461). The Undo is pressed after the screens that deleted
    // the household have gone, so it lives for the session, and asks the
    // session's lease so that nothing is sent or said once the session has
    // ended (#694). Where no lease is registered, as in a test scope, none is
    // registered, which a reader takes as no restore to offer.
    if (container.isRegistered<SessionLease>()) {
      final lease = container.get<SessionLease>();
      container.registerSingleton<HouseholdRestorer>(
        HouseholdRestorer(
          remote: container.get<HouseholdRemoteDataSource>(),
          // As a membership change does (#480): a pass already in flight may
          // have read the list before the restore. The refresher and the
          // lease are captured here, not looked up when the restore answers:
          // by then the session may have ended.
          onChanged: () => refreshAfterMembershipChange(refresher, status),
          sessionIsLive: () => lease.isLive,
        ),
      );
    }

    // A household's game pool is read when its page opens, not here (#492):
    // see [HouseholdGamePoolSync]. Registered once, as the sync the page
    // watches and as the [GamePoolRefresher] the sync queue's sender asks
    // (#493) — one instance, so a refresh either of them asks joins the
    // other's. Where the user tier has no game pool repository, as in a
    // test scope, neither is registered, which a reader takes as "nothing to
    // refresh" rather than a failure.
    if (container.isRegistered<HouseholdGamePoolRepository>()) {
      final gamePool = HouseholdGamePoolSync(
        repository: container.get<HouseholdGamePoolRepository>(),
        remote: container.get<HouseholdRemoteDataSource>(),
        userId: userId,
        guard: guard,
        confirmSession: confirmSession,
      );
      container
        // Closed on teardown, which stops a read in flight before it writes
        // into a repository the same teardown disposes.
        ..registerSingleton<HouseholdGamePoolSync>(
          gamePool,
          dispose: (s) => s.close(),
        )
        ..registerSingleton<GamePoolRefresher>(gamePool);
    }

    // The viewer's own excluded games are read when the "Your sharing"
    // section opens, not here (#493): see [ExcludedGamesSync]. Registered only
    // where both the repository and the client are, which a test scope, or a
    // server without the route's client, lacks; a reader takes that as
    // "nothing to refresh" rather than a failure.
    if (container.isRegistered<CollectionSharingRepository>() &&
        container.isRegistered<CollectionSharingRemoteDataSource>()) {
      container.registerSingleton<ExcludedGamesSync>(
        ExcludedGamesSync(
          repository: container.get<CollectionSharingRepository>(),
          remote: container.get<CollectionSharingRemoteDataSource>(),
          userId: userId,
          households: container.get<HouseholdRefresher>(),
          guard: guard,
          confirmSession: confirmSession,
        ),
        // Closed on teardown, so a read still in flight writes nothing into a
        // repository the same teardown disposes.
        dispose: (s) => s.close(),
      );
    }

    // Unawaited, and the status is running before this returns: see the
    // class doc.
    unawaited(pass.run());
  }
}
