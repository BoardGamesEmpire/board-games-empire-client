import 'dart:async';

import 'package:app_shell/app_shell.dart';
import 'package:auth/auth.dart';
import 'package:bge_test_support/domain.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:models/dto.dart';
import 'package:observability/observability.dart';

import '../support/active_server_fakes.dart';
import '../support/fake_platform_bootstrap.dart';

/// #135 shell wiring: the auth gate listener drives the [UserSessionScope]
/// resolved from the active server's container — activate on any transition
/// into authenticated, deactivate on any transition out — and tolerates a
/// container without the seam (web until #137). Sign-out lives in the home
/// navigation drawer (#129): open it with the menu icon first.

/// Records every [UserSessionScope] call in order so the tests can assert
/// the shell drives the seam symmetrically with the auth transitions.
class _RecordingUserSessionScope implements UserSessionScope {
  final calls = <String>[];
  String? _activeUserId;

  @override
  String? get activeUserId => _activeUserId;

  @override
  Future<void> activate(String userId) async {
    calls.add('activate:$userId');
    _activeUserId = userId;
  }

  @override
  Future<void> deactivate() async {
    calls.add('deactivate');
    _activeUserId = null;
  }
}

/// A seam that always fails: activation failure must end the session
/// (never strand an authenticated one without services), and
/// deactivation failure must be logged without breaking that end
/// (#135 review).
class _ThrowingUserSessionScope implements UserSessionScope {
  int deactivations = 0;

  @override
  String? get activeUserId => null;

  @override
  Future<void> activate(String userId) async =>
      throw StateError('activation boom');

  @override
  Future<void> deactivate() async {
    deactivations++;
    throw StateError('deactivation boom');
  }
}

/// A seam whose [activate] completes only when the test releases it — the
/// window an auth loss has to land in to be raced against the bootstrap
/// gate (#176).
///
/// Serialized on one chain, like every real [UserSessionScope]
/// (`ContainerUserSessionScope`, `ServerContextImpl`): a [deactivate] the
/// unauthenticated listener queues while [activate] is parked must run
/// *behind* it, which is exactly what the shell relies on when it declines
/// to deactivate on the stale-auth path. A fake that let the two interleave
/// would end the test with a live scope for a signed-out user and never say
/// so.
class _GatedActivateUserSessionScope implements UserSessionScope {
  final activateGate = Completer<void>();
  final calls = <String>[];
  bool activateStarted = false;

  Future<void> _ops = Future<void>.value();
  String? _activeUserId;

  @override
  String? get activeUserId => _activeUserId;

  @override
  Future<void> activate(String userId) => _enqueue(() async {
    activateStarted = true;
    calls.add('activate:$userId');
    await activateGate.future;
    _activeUserId = userId;
  });

  @override
  Future<void> deactivate() => _enqueue(() async {
    calls.add('deactivate');
    _activeUserId = null;
  });

  Future<void> _enqueue(Future<void> Function() op) {
    final result = _ops.then((_) => op());
    _ops = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }
}

/// A seam whose [deactivate] completes only when the test releases it,
/// proving the gate routes away *before* the scope pop finishes — no live
/// home widget over disposed repositories (#135 review).
class _GatedUserSessionScope implements UserSessionScope {
  final deactivateGate = Completer<void>();
  bool deactivateStarted = false;
  String? _activeUserId;

  // Reported truthfully, like every real implementation: the shell reads it
  // back after activation to confirm the scope it asked for is the one that
  // is live before advancing the gate (#176). A fake hardcoding null here
  // would keep this test on the auth screen and never say why.
  @override
  String? get activeUserId => _activeUserId;

  @override
  Future<void> activate(String userId) async => _activeUserId = userId;

  @override
  Future<void> deactivate() {
    deactivateStarted = true;
    _activeUserId = null;
    return deactivateGate.future;
  }
}

/// A repository whose [signIn] never answers, so the bloc parks in
/// [AuthLoading] — a state the shell's auth listener deliberately ignores,
/// and therefore one that queues no session-scope teardown.
///
/// It counts session ends as well, so the failure leg can be raced against a
/// bloc parked there.
class _HangingSignInAuthRepository extends SignOutCountingAuthRepository {
  _HangingSignInAuthRepository({super.initialSession});

  @override
  Future<AuthResponse> signIn({
    required String email,
    required String password,
  }) => Completer<AuthResponse>().future;
}

/// A seam whose [activate] parks until released and then **fails** — the
/// recovery leg, raced against an auth loss that already converged.
class _GatedFailingUserSessionScope implements UserSessionScope {
  final activateGate = Completer<void>();
  final calls = <String>[];
  bool activateStarted = false;

  Future<void> _ops = Future<void>.value();

  @override
  String? get activeUserId => null;

  @override
  Future<void> activate(String userId) => _enqueue(() async {
    activateStarted = true;
    calls.add('activate:$userId');
    await activateGate.future;
    throw StateError('activation boom');
  });

  @override
  Future<void> deactivate() => _enqueue(() async => calls.add('deactivate'));

  Future<void> _enqueue(Future<void> Function() op) {
    final result = _ops.then((_) => op());
    _ops = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }
}

/// A repository whose startup session check never answers, so the bloc
/// keyed to it parks in [AuthLoading] and emits nothing the shell's auth
/// listener acts on.
///
/// The server a switch lands *on*, when the test needs the switch itself —
/// rather than the new bloc's first emission — to be the only thing that
/// stands the departed handler down.
class _HangingSessionCheckAuthRepository extends FakeAuthRepository {
  @override
  Future<AuthResponse?> getSession() => Completer<AuthResponse?>().future;
}

/// A seam whose **first** activation parks until released and then fails,
/// while a later one succeeds — the supersession the failure leg cannot see
/// from the world alone (#383).
///
/// Serialized on an `_ops` chain like every real implementation, so the
/// sign-out/sign-back-in queues behind the parked activation exactly as it
/// does in production.
class _FailFirstThenSucceedUserSessionScope implements UserSessionScope {
  final activateGate = Completer<void>();
  final calls = <String>[];
  int activateCount = 0;
  String? _activeUserId;

  Future<void> _ops = Future<void>.value();

  // Reported truthfully: the point of this fake is that `activeUserId`
  // reads as the live user by the time the failed handler resumes, which
  // is why the scope cannot answer the supersession question here.
  @override
  String? get activeUserId => _activeUserId;

  @override
  Future<void> activate(String userId) => _enqueue(() async {
    final attempt = ++activateCount;
    calls.add('activate#$attempt:$userId');
    if (attempt == 1) {
      await activateGate.future;
      throw StateError('activation boom');
    }
    _activeUserId = userId;
  });

  @override
  Future<void> deactivate() => _enqueue(() async {
    calls.add('deactivate');
    _activeUserId = null;
  });

  Future<void> _enqueue(Future<void> Function() op) {
    final result = _ops.then((_) => op());
    _ops = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }
}

class _MockHouseholdRepository extends Mock implements HouseholdRepository {}

Household _household(String id) => Household(
  id: id,
  name: 'Sunday Crew',
  createdAt: DateTime.utc(2024),
  updatedAt: DateTime.utc(2024),
);

/// Counts the queued-feedback drains the gate callback would trigger.
///
/// The stale-auth path must not reach the drain at all: it posts queued
/// reports to a server that has just disowned this session (#176).
class _CountingFeedbackService implements FeedbackService {
  int drainCalls = 0;

  @override
  Future<int> drainPending() async {
    drainCalls++;
    return 0;
  }

  @override
  FeedbackReport buildReport({
    required FeedbackCategory category,
    FeedbackSeverity? severity,
    String? title,
    String? errorMessage,
    String? stackTrace,
    String? userComment,
  }) => throw UnimplementedError();

  @override
  Future<FeedbackSubmitResult> submit(FeedbackReport report) =>
      throw UnimplementedError();
}

/// Counts the passes the shell's trigger asks for.
class _SpyRehydrator implements SessionRehydrator {
  int passes = 0;

  @override
  void register(
    String key, {
    required bool Function() isStale,
    required Future<void> Function() run,
  }) {}

  @override
  Future<void> rehydrateStale() async => passes++;
}

void main() {
  Future<void> noopHydrated(PlatformBootstrap _) async {}

  AppBootstrapCubit buildCubit(
    FakeAuthRepository repo, {
    UserSessionScope? sessionScope,
    FeedbackService? feedbackService,
  }) => AppBootstrapCubit(
    platformBootstrap: FakePlatformBootstrap(
      activeServerScope: FakeActiveServerScope(
        buildActiveServer(repo, userSessionScope: sessionScope),
      ),
    ),
    hydratedStorageInitializer: noopHydrated,
    feedbackService: feedbackService,
  );

  /// Sign-out lives in the navigation drawer (#129).
  Future<void> signOutFromDrawer(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.logout));
    await tester.pumpAndSettle();
  }

  testWidgets('a restored session activates the user-session scope for the '
      'session user before home renders', (tester) async {
    final repo = FakeAuthRepository(initialSession: testAuthResponse());
    final sessionScope = _RecordingUserSessionScope();
    final cubit = buildCubit(repo, sessionScope: sessionScope);
    addTearDown(cubit.close);

    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await cubit.initialize();
    await tester.pumpAndSettle();

    expect(find.byType(HomeScreen), findsOneWidget);
    expect(sessionScope.calls, ['activate:u1']);
    expect(sessionScope.activeUserId, 'u1');
  });

  testWidgets('an auth loss during session-scope activation keeps the gate '
      'on the auth leg instead of routing to home', (tester) async {
    final repo = FakeAuthRepository(initialSession: testAuthResponse());
    final sessionScope = _GatedActivateUserSessionScope();
    final feedback = _CountingFeedbackService();
    final cubit = buildCubit(
      repo,
      sessionScope: sessionScope,
      feedbackService: feedback,
    );
    addTearDown(cubit.close);

    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await cubit.initialize();
    await tester.pump();
    expect(
      sessionScope.activateStarted,
      isTrue,
      reason: 'activation must be parked inside the gate',
    );

    // The repository disowns the session mid-activation — #98/#141
    // revalidation rejecting the restored token.
    repo.emitAuthState(const AuthStateUnauthenticated());
    await tester.pump();

    sessionScope.activateGate.complete();
    await tester.pumpAndSettle();

    expect(cubit.state, const AppBootstrapNeedsAuth());
    expect(find.byType(HomeScreen), findsNothing);
    expect(find.byType(AuthScreen), findsOneWidget);
    expect(
      feedback.drainCalls,
      0,
      reason: 'the stale path must not drain against a disowned session',
    );
    // The reason the stale path deactivates nothing itself: the
    // unauthenticated listener already queued one, and the scope ran it
    // behind the activation it was racing.
    expect(sessionScope.calls, ['activate:u1', 'deactivate']);
    expect(sessionScope.activeUserId, isNull);
  });

  testWidgets('a sign-out and sign-back-in during activation leaves the gate '
      'to the handler whose scope is actually live', (tester) async {
    final repo = FakeAuthRepository(initialSession: testAuthResponse());
    final sessionScope = _GatedActivateUserSessionScope();
    final feedback = _CountingFeedbackService();
    final cubit = buildCubit(
      repo,
      sessionScope: sessionScope,
      feedbackService: feedback,
    );
    addTearDown(cubit.close);

    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await cubit.initialize();
    await tester.pump();
    expect(sessionScope.activateStarted, isTrue);

    // Rejected, then signed straight back in as the SAME user while the
    // first activation is still parked. Both a deactivate and a second
    // activate queue behind it, so when the first handler resumes the auth
    // state reads "authenticated, same user" while its own scope has been
    // torn down and not yet rebuilt — a user-id comparison alone cannot
    // tell this apart from the ordinary happy path (#176).
    repo.emitAuthState(const AuthStateUnauthenticated());
    await tester.pump();
    repo.emitAuthState(AuthStateAuthenticated(session: testAuthResponse()));
    await tester.pump();

    sessionScope.activateGate.complete();
    await tester.pumpAndSettle();

    expect(sessionScope.calls, ['activate:u1', 'deactivate', 'activate:u1']);
    expect(sessionScope.activeUserId, 'u1');
    // The system still converges — the second handler owns the gate.
    expect(find.byType(HomeScreen), findsOneWidget);
    // ...and it got there once. The drain fires on every invocation that
    // reaches the callback, so this counts the handlers that advanced the
    // gate: two means the stale one advanced it too, on the strength of a
    // session whose scope no longer existed.
    expect(
      feedback.drainCalls,
      1,
      reason: 'only the handler whose activation is live may advance the gate',
    );
  });

  testWidgets('a server switch during activation leaves the gate alone — the '
      'disposed bloc still reports the departed session', (tester) async {
    final repoA = FakeAuthRepository(initialSession: testAuthResponse());
    final sessionScope = _GatedActivateUserSessionScope();
    final feedback = _CountingFeedbackService();

    final scope = SwitchableActiveServerScope(
      buildActiveServer(repoA, userSessionScope: sessionScope),
    );
    final cubit = AppBootstrapCubit(
      platformBootstrap: FakePlatformBootstrap(activeServerScope: scope),
      hydratedStorageInitializer: noopHydrated,
      feedbackService: feedback,
    );
    addTearDown(cubit.close);

    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await cubit.initialize();
    await tester.pump();
    expect(sessionScope.activateStarted, isTrue);

    // The user switches servers while the first server's activation is
    // parked. The keyed BlocProvider disposes server A's bloc; server B
    // has no session.
    scope.switchTo(
      buildActiveServer(FakeAuthRepository(), serverId: 'server-uuid-2'),
    );
    await tester.pumpAndSettle();

    sessionScope.activateGate.complete();
    await tester.pumpAndSettle();

    // Server A's scope is still live for u1 — nothing deactivated it — and
    // A's bloc still answers AuthAuthenticated(u1) *and* isClosed == false,
    // because `AuthBloc.close` awaits its subscriptions and the unmount
    // has not finished landing. Both of the other clauses read "fine";
    // only the active-server check stands this handler down.
    expect(sessionScope.activeUserId, 'u1');
    expect(cubit.state, const AppBootstrapNeedsAuth());
    expect(find.byType(HomeScreen), findsNothing);
    expect(
      feedback.drainCalls,
      0,
      reason: "the departed server's handler must not advance the gate",
    );
  });

  testWidgets('a fresh sign-in attempt during activation keeps the gate on '
      'the auth leg — AuthLoading queues no teardown', (tester) async {
    final repo = _HangingSignInAuthRepository(
      initialSession: testAuthResponse(),
    );
    final sessionScope = _GatedActivateUserSessionScope();
    final feedback = _CountingFeedbackService();
    final cubit = buildCubit(
      repo,
      sessionScope: sessionScope,
      feedbackService: feedback,
    );
    addTearDown(cubit.close);

    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await cubit.initialize();
    // Fixed pumps throughout: the auth screen animates a progress
    // indicator, so pumpAndSettle never returns on this leg.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(sessionScope.activateStarted, isTrue);

    // The auth screen is on display precisely *because* the gate is still
    // behind this activation, so the user can start a sign-in from it. The
    // bloc leaves the authenticated state for AuthLoading, which the
    // listener ignores — no deactivate is queued, so the session scope
    // stays live for u1 and only the auth predicate can catch this.
    // Anchored on the trigger rather than the auth screen: it sits
    // directly under the BlocProvider and is present for the whole auth
    // leg, screen transitions included.
    BlocProvider.of<AuthBloc>(
      tester.element(find.byType(AuthLifecycleRevalidationTrigger)),
    ).add(const AuthSignInRequested(email: 'u1@example.com', password: 'pw'));
    await tester.pump();

    sessionScope.activateGate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(sessionScope.activeUserId, 'u1');
    expect(cubit.state, const AppBootstrapNeedsAuth());
    expect(find.byType(HomeScreen), findsNothing);
    expect(feedback.drainCalls, 0);
  });

  testWidgets('an activation that fails after auth already ended drives no '
      'second session end', (tester) async {
    final repo = SignOutCountingAuthRepository(
      initialSession: testAuthResponse(),
    );
    final sessionScope = _GatedFailingUserSessionScope();
    final cubit = buildCubit(repo, sessionScope: sessionScope);
    addTearDown(cubit.close);

    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await cubit.initialize();
    await tester.pump();
    expect(sessionScope.activateStarted, isTrue);

    // The token is rejected while the activation is parked: the
    // unauthenticated listener has already converged the system.
    repo.emitAuthState(const AuthStateUnauthenticated());
    await tester.pump();

    sessionScope.activateGate.complete();
    await tester.pumpAndSettle();

    // The recovery exists to stop an authenticated session being
    // stranded without services. There is no such session left to strand,
    // and dispatching anyway costs a second onSignedOut/deactivate pair, and
    // on native a network round trip, for a session the server already
    // rejected (#176).
    expect(repo.signOutCalls, 0);
    expect(repo.endSessionHereCalls, 0);
    expect(sessionScope.calls, ['activate:u1', 'deactivate']);
    expect(cubit.state, const AppBootstrapNeedsAuth());
  });

  testWidgets('an activation that fails after the same user signed back in '
      'leaves the newer session alone', (tester) async {
    final repo = SignOutCountingAuthRepository(
      initialSession: testAuthResponse(),
    );
    final sessionScope = _FailFirstThenSucceedUserSessionScope();
    final cubit = buildCubit(repo, sessionScope: sessionScope);
    addTearDown(cubit.close);

    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await cubit.initialize();
    await tester.pump();
    expect(sessionScope.activateCount, 1);

    // Sign out and straight back in as the SAME user, while the first
    // activation is still parked. Both queue behind it on the scope chain.
    repo.emitAuthState(const AuthStateUnauthenticated());
    await tester.pump();
    repo.emitAuthState(AuthStateAuthenticated(session: testAuthResponse()));
    await tester.pump();

    // Release the first activation, which now fails.
    sessionScope.activateGate.complete();
    await tester.pumpAndSettle();

    // Server and user id both read live — for the *newer* session. Only
    // the epoch distinguishes them, and without it this leg ends a
    // session that activated successfully moments earlier (#383).
    expect(repo.signOutCalls, 0);
    expect(repo.endSessionHereCalls, 0);
    expect(sessionScope.calls, [
      'activate#1:u1',
      'deactivate',
      'activate#2:u1',
    ], reason: 'no trailing deactivate: the new session survives');
    expect(sessionScope.activeUserId, 'u1');
  });

  testWidgets('an activation that fails while a sign-in is in flight leaves '
      'the recovery to that sign-in', (tester) async {
    final repo = _HangingSignInAuthRepository(
      initialSession: testAuthResponse(),
    );
    final sessionScope = _GatedFailingUserSessionScope();
    final cubit = buildCubit(repo, sessionScope: sessionScope);
    addTearDown(cubit.close);

    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await cubit.initialize();
    // Fixed pumps: the auth screen animates a progress indicator, so
    // pumpAndSettle never returns on this leg.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(sessionScope.activateStarted, isTrue);

    // AuthAuthenticated → AuthLoading. The listener ignores AuthLoading, so
    // no epoch is burned and no teardown is queued — this is the one window
    // where the auth predicate is the only clause that can stand the
    // failed handler down.
    BlocProvider.of<AuthBloc>(
      tester.element(find.byType(AuthLifecycleRevalidationTrigger)),
    ).add(const AuthSignInRequested(email: 'u1@example.com', password: 'pw'));
    await tester.pump();

    sessionScope.activateGate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // The sign-in will converge on its own — to authenticated, whose
    // handler activates afresh, or to unauthenticated, which has already
    // converged. Either way ending the session from here only cancels it.
    expect(repo.signOutCalls, 0);
    expect(repo.endSessionHereCalls, 0);
    expect(cubit.state, const AppBootstrapNeedsAuth());
  });

  testWidgets('an activation that fails after a server switch drives no '
      'session end into the departed bloc', (tester) async {
    final repoA = SignOutCountingAuthRepository(
      initialSession: testAuthResponse(),
    );
    final sessionScope = _GatedFailingUserSessionScope();
    final scope = SwitchableActiveServerScope(
      buildActiveServer(repoA, userSessionScope: sessionScope),
    );
    final cubit = AppBootstrapCubit(
      platformBootstrap: FakePlatformBootstrap(activeServerScope: scope),
      hydratedStorageInitializer: noopHydrated,
    );
    addTearDown(cubit.close);

    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await cubit.initialize();
    await tester.pump();
    expect(sessionScope.activateStarted, isTrue);

    // Server B's session check never answers, so its bloc parks in
    // AuthLoading and the shell's listener never fires for it. No epoch is
    // burned by the switch, and A's bloc goes on reporting
    // AuthAuthenticated(u1) with isClosed == false (#176) — so the active
    // server is the only clause that can stand this handler down.
    scope.switchTo(
      buildActiveServer(
        _HangingSessionCheckAuthRepository(),
        serverId: 'server-uuid-2',
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    sessionScope.activateGate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(repoA.signOutCalls, 0);
    expect(repoA.endSessionHereCalls, 0);
    expect(cubit.state, const AppBootstrapNeedsAuth());
  });

  testWidgets('sign-out deactivates the user-session scope', (tester) async {
    final repo = FakeAuthRepository(initialSession: testAuthResponse());
    final sessionScope = _RecordingUserSessionScope();
    final cubit = buildCubit(repo, sessionScope: sessionScope);
    addTearDown(cubit.close);

    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await cubit.initialize();
    await tester.pumpAndSettle();
    expect(sessionScope.calls, ['activate:u1']);

    await signOutFromDrawer(tester);

    expect(find.byType(AuthScreen), findsOneWidget);
    expect(sessionScope.calls, ['activate:u1', 'deactivate']);
    expect(sessionScope.activeUserId, isNull);
  });

  testWidgets('the no-session startup path only issues an idempotent '
      'deactivate', (tester) async {
    final repo = FakeAuthRepository(); // no session
    final sessionScope = _RecordingUserSessionScope();
    final cubit = buildCubit(repo, sessionScope: sessionScope);
    addTearDown(cubit.close);

    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await cubit.initialize();
    await tester.pumpAndSettle();

    expect(find.byType(AuthScreen), findsOneWidget);
    // The unauthenticated startup transition drives a deactivate; the seam
    // contract makes it a harmless no-op. No activation may occur.
    expect(sessionScope.calls, isNot(contains(startsWith('activate:'))));
  });

  testWidgets('a container without a UserSessionScope keeps the auth flow '
      'working (web until #137)', (tester) async {
    final repo = FakeAuthRepository(initialSession: testAuthResponse());
    final cubit = buildCubit(repo); // seam not registered
    addTearDown(cubit.close);

    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await cubit.initialize();
    await tester.pumpAndSettle();
    expect(find.byType(HomeScreen), findsOneWidget);

    await signOutFromDrawer(tester);

    expect(find.byType(AuthScreen), findsOneWidget);
  });

  group('a failed activation', () {
    // Whichever way the session ends: here on web, everywhere on native
    // (#541).
    for (final endScope in SessionEndScope.values) {
      testWidgets('ends the session (${endScope.name}) instead of stranding '
          'an authenticated one without services', (tester) async {
        final repo = SignOutCountingAuthRepository(
          initialSession: testAuthResponse(),
        )..endScope = endScope;
        final sessionScope = _ThrowingUserSessionScope();
        final cubit = buildCubit(repo, sessionScope: sessionScope);
        addTearDown(cubit.close);

        await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
        await cubit.initialize();
        await tester.pumpAndSettle();

        // Activation threw → the gate never advanced; the dispatched end
        // converged the session to unauthenticated, through the one call
        // that may end it here. The deactivation on that transition also
        // threw and was logged — the flow survives both.
        expect(find.byType(HomeScreen), findsNothing);
        expect(find.byType(AuthScreen), findsOneWidget);
        expect(repo.endSessionHereCalls, 1);
        expect(repo.signOutCalls, 0);
        // Once: the reason that follows unauthenticated is no second end.
        expect(sessionScope.deactivations, 1);
      });
    }

    testWidgets('says why on the sign-in form when the session ended here '
        'only (#541)', (tester) async {
      final repo = FakeAuthRepository(initialSession: testAuthResponse())
        ..endScope = SessionEndScope.here;
      final cubit = buildCubit(repo, sessionScope: _ThrowingUserSessionScope());
      addTearDown(cubit.close);

      await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
      await cubit.initialize();
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byKey(AuthScreen.failureBannerKey),
          matching: find.text(
            "Couldn't start your session in this tab. Reload the page or "
            'sign in again.',
          ),
        ),
        findsOneWidget,
      );
    });

    testWidgets('says nothing more when the session ended everywhere (#541)', (
      tester,
    ) async {
      final repo = FakeAuthRepository(initialSession: testAuthResponse());
      final cubit = buildCubit(repo, sessionScope: _ThrowingUserSessionScope());
      addTearDown(cubit.close);

      await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
      await cubit.initialize();
      await tester.pumpAndSettle();

      expect(find.byType(AuthScreen), findsOneWidget);
      expect(find.byKey(AuthScreen.failureBannerKey), findsNothing);
    });
  });

  testWidgets('a registered UserSessionScope whose factory throws fails '
      'activation, rather than reading as a composition without one '
      '(#219)', (tester) async {
    final repo = FakeAuthRepository(initialSession: testAuthResponse());
    final active = buildActiveServer(repo);
    active.container.registerLazySingleton<UserSessionScope>(
      () => throw StateError('scope factory boom'),
    );
    final cubit = AppBootstrapCubit(
      platformBootstrap: FakePlatformBootstrap(
        activeServerScope: FakeActiveServerScope(active),
      ),
      hydratedStorageInitializer: noopHydrated,
    );
    addTearDown(cubit.close);

    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await cubit.initialize();
    await tester.pumpAndSettle();

    // Read as absent, the session would go live with none of its per-user
    // services. As a failed activation, the shell ends the session.
    expect(tester.takeException(), isNull);
    expect(find.byType(HomeScreen), findsNothing);
    expect(find.byType(AuthScreen), findsOneWidget);
  });

  testWidgets('sign-out routes away before the scope pop completes — no '
      'live home widget over disposed repositories', (tester) async {
    final repo = FakeAuthRepository(initialSession: testAuthResponse());
    final sessionScope = _GatedUserSessionScope();
    final cubit = buildCubit(repo, sessionScope: sessionScope);
    addTearDown(cubit.close);

    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await cubit.initialize();
    await tester.pumpAndSettle();
    expect(find.byType(HomeScreen), findsOneWidget);

    await signOutFromDrawer(tester);

    // The pop is still held open by the gate, yet home is already gone.
    expect(sessionScope.deactivateStarted, isTrue);
    expect(find.byType(HomeScreen), findsNothing);
    expect(find.byType(AuthScreen), findsOneWidget);

    sessionScope.deactivateGate.complete();
    await tester.pumpAndSettle();
    expect(find.byType(AuthScreen), findsOneWidget);
  });

  group('the #302 re-hydrate trigger', () {
    testWidgets('an app resume during an active session asks the session '
        'rehydrator for a pass', (tester) async {
      final repo = FakeAuthRepository(initialSession: testAuthResponse());
      final rehydrator = _SpyRehydrator();
      final cubit = AppBootstrapCubit(
        platformBootstrap: FakePlatformBootstrap(
          activeServerScope: FakeActiveServerScope(
            buildActiveServer(repo, sessionRehydrator: rehydrator),
          ),
        ),
        hydratedStorageInitializer: noopHydrated,
      );
      addTearDown(cubit.close);

      await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
      await cubit.initialize();
      await tester.pumpAndSettle();
      expect(rehydrator.passes, isZero, reason: 'mounting is not a trigger');

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(rehydrator.passes, equals(1));
    });

    testWidgets('keeps triggering after the app navigates to a screen the '
        'menu opens', (tester) async {
      // The household list is the screen showing "couldn't refresh", and the
      // menu pushes it inside the navigation shell (#414). The trigger lives
      // above the router, so no route change unmounts it.
      final repo = FakeAuthRepository(initialSession: testAuthResponse());
      final rehydrator = _SpyRehydrator();
      final households = _MockHouseholdRepository();
      when(
        households.watchHouseholds,
      ).thenAnswer((_) => Stream<List<Household>>.value([_household('h-1')]));
      final cubit = AppBootstrapCubit(
        platformBootstrap: FakePlatformBootstrap(
          activeServerScope: FakeActiveServerScope(
            buildActiveServer(
              repo,
              householdRepository: households,
              sessionRehydrator: rehydrator,
            ),
          ),
        ),
        hydratedStorageInitializer: noopHydrated,
      );
      addTearDown(cubit.close);

      await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
      await cubit.initialize();
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.menu));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(MenuDrawer.entryKey('households')));
      await tester.pumpAndSettle();
      expect(find.byType(HouseholdListScreen), findsOneWidget);

      // The invariant, stated structurally rather than by walking to a
      // route that drops the shell: the trigger is an ANCESTOR of the
      // router's Navigator. Mounted inside the auth ShellRoute it would be
      // a descendant, and every `go` to a top-level route — a consumed deep
      // link, once #243 lands — would unmount it for the rest of the
      // session.
      expect(
        find.ancestor(
          of: find.byType(Navigator).last,
          matching: find.byType(SessionRehydrateTrigger),
        ),
        findsOneWidget,
      );

      // A delta rather than a total: this test walks to the household list, and
      // entering it is itself a trigger now (#300). What is being pinned here
      // is that the *resume* still reaches the rehydrator from the list, which
      // the absolute count would conflate.
      final before = rehydrator.passes;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(rehydrator.passes - before, equals(1));
    });

    testWidgets('a composition with no rehydrator registered signs in '
        'normally', (tester) async {
      // Web registers no session scope (#137), and a resume there must not
      // fault the shell.
      final repo = FakeAuthRepository(initialSession: testAuthResponse());
      final cubit = buildCubit(repo);
      addTearDown(cubit.close);

      await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
      await cubit.initialize();
      await tester.pumpAndSettle();

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.byType(HomeScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
