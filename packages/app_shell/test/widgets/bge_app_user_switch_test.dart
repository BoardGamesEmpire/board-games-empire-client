import 'dart:async';
import 'dart:typed_data';

import 'package:app_shell/app_shell.dart';
import 'package:auth/auth.dart';
import 'package:bge_test_support/access.dart';
import 'package:bge_test_support/domain.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:di/di.dart'
    show ContainerUserSessionScope, DependencyContainerImpl, UserScopeHost;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_catalog/game_catalog.dart';
import 'package:go_router/go_router.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';
import 'package:models/dto.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart' show BgeImageLoader, BgeImageSource;
import 'package:ui_tokens/ui_tokens.dart';

import '../support/active_server_fakes.dart';
import '../support/fake_platform_bootstrap.dart';
import '../support/tiered_container.dart';

/// Records the shell's calls in order, serialized like every real
/// [UserSessionScope].
class _RecordingUserSessionScope implements UserSessionScope {
  _RecordingUserSessionScope({this.onActivate, this.holdActivation});

  /// Runs inside [activate], where a real scope's installers would register
  /// the user's services.
  final void Function(String userId)? onActivate;

  /// What [activate] waits on for a user, as a real scope waits on its
  /// installers. Null for no wait.
  final Future<void>? Function(String userId)? holdActivation;

  final calls = <String>[];
  String? _activeUserId;
  Future<void> _ops = Future<void>.value();

  @override
  String? get activeUserId => _activeUserId;

  @override
  Future<void> activate(String userId) => _enqueue(() async {
    calls.add('activate:$userId');
    await holdActivation?.call(userId);
    onActivate?.call(userId);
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

/// A session's event cache with nothing in it, counting who reads it.
class _EmptyEventRepository implements EventRepository {
  int watches = 0;

  @override
  Stream<List<EventListItem>> watchAttendingEventListItems() {
    watches++;
    return Stream.value(const []);
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');
}

/// The server's DataGateway client, which offers the admin dashboard its
/// DataGateway section (#684). Nothing here reads through it.
class _DataGateways implements DataGatewayRemoteDataSource {
  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');
}

/// One user's game image loader (#449): one provider for every address.
class _ImageLoader implements BgeImageLoader {
  final ImageProvider<Object> provider = MemoryImage(Uint8List(1));

  @override
  ImageProvider<Object> load(String url) => provider;
}

/// Reports what [BgeImageSource.of] gives it for a cover's address. One
/// instance is mounted, so it rebuilds only when the image source tells it
/// to.
class _ImageProbe extends StatelessWidget {
  const _ImageProbe(this.onResolved);

  final void Function(ImageProvider<Object> provider) onResolved;

  @override
  Widget build(BuildContext context) {
    onResolved(
      BgeImageSource.of(context, 'https://covers.example.com/games/1.jpg'),
    );
    return const SizedBox.shrink();
  }
}

/// The server's games: Catan, on every shelf that reads the newest. A game's
/// read waits on [held] while a test holds it.
class _Catalog implements GamesRemoteDataSource {
  Completer<GameWithPlatformGames>? held;

  static final _catan = Game(
    id: 'g_catan',
    title: 'Catan',
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
  );

  @override
  Future<PaginatedResult<Game>> fetchPage({
    int page = 1,
    int limit = GamesRemoteDataSource.maxPageSize,
    GameSort sort = GameSort.title,
  }) async => PaginatedResult(
    items: [_catan],
    meta: const PaginationMeta(
      page: 1,
      limit: 50,
      total: 1,
      totalPages: 1,
      hasMore: false,
    ),
  );

  @override
  Future<List<GameSummary>> fetchRandom({
    int size = GamesRemoteDataSource.defaultSampleSize,
  }) async => const [];

  @override
  Future<GameWithPlatformGames> fetchGame(String id) =>
      held?.future ??
      Future.value((game: _catan, platformGames: <PlatformGame>[]));

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');
}

AuthResponse _sessionOf(String id, String username) => testAuthResponse()
    .copyWith(token: null)
    .copyWith
    .user(id: id, username: username, email: '$id@example.com');

/// A different user arriving over a live session (#432).
///
/// On web every tab shares one session cookie, so a sign-in in another tab
/// moves this tab's session to another user without it ever being signed
/// out. The repository reports the new user; the shell ends the first
/// user's session and starts the second's, in place.
void main() {
  Future<void> noopHydrated(PlatformBootstrap _) async {}

  late FakeAuthRepository repo;
  late _RecordingUserSessionScope sessionScope;
  late AppBootstrapCubit cubit;

  final noticeText = find.text(
    'other signed in from another tab, so this tab switched to their account.',
  );

  const notStarted =
      "Couldn't start your session in this tab. Reload the page or sign in "
      'again.';

  void switchToSecondUser() => repo.emitAuthState(
    AuthStateAuthenticated(session: _sessionOf('u2', 'other')),
  );

  // Any user's notice, not only the second user's.
  final anyNotice = find.textContaining('signed in from another tab');

  Future<void> signedInAsFirstUser(
    WidgetTester tester, {
    void Function(DependencyContainerImpl container, String userId)? onActivate,
    Future<void>? Function(String userId)? holdActivation,
    FakeAuthRepository Function()? repository,
    DataGatewayRemoteDataSource? dataGateways,
  }) async {
    repo =
        repository?.call() ??
        FakeAuthRepository(initialSession: testAuthResponse());
    late final ActiveServer active;
    sessionScope = _RecordingUserSessionScope(
      holdActivation: holdActivation,
      onActivate: onActivate == null
          ? null
          : (userId) =>
                onActivate(active.container as DependencyContainerImpl, userId),
    );
    active = buildActiveServer(
      repo,
      userSessionScope: sessionScope,
      dataGatewayRemoteDataSource: dataGateways,
    );
    cubit = AppBootstrapCubit(
      platformBootstrap: FakePlatformBootstrap(
        activeServerScope: FakeActiveServerScope(active),
      ),
      hydratedStorageInitializer: noopHydrated,
    );
    addTearDown(cubit.close);

    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await cubit.initialize();
    await tester.pumpAndSettle();
    expect(find.byType(HomeScreen), findsOneWidget);
  }

  testWidgets("ends the first user's session and starts the second's, "
      'without ever showing the sign-in screen', (tester) async {
    await signedInAsFirstUser(tester);

    switchToSecondUser();
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.byType(AuthScreen), findsNothing);
    }
    await tester.pumpAndSettle();

    expect(sessionScope.calls, ['activate:u1', 'deactivate', 'activate:u2']);
    expect(sessionScope.activeUserId, 'u2');
    expect(cubit.state, const AppBootstrapReady());
    expect(find.byType(HomeScreen), findsOneWidget);
  });

  // The first user's scope is torn down as the switch begins, and home's
  // entries open screens over its services.
  testWidgets("shows no home while the second user's session is starting", (
    tester,
  ) async {
    final starting = Completer<void>();
    await signedInAsFirstUser(
      tester,
      holdActivation: (userId) => userId == 'u2' ? starting.future : null,
    );

    switchToSecondUser();
    await tester.pump();
    await tester.pump();

    expect(find.byType(HomeScreen), findsNothing);
    expect(find.byType(SplashScreen), findsOneWidget);

    starting.complete();
    await tester.pumpAndSettle();

    expect(find.byType(HomeScreen), findsOneWidget);
  });

  testWidgets('tells the user once which account the tab now shows', (
    tester,
  ) async {
    await signedInAsFirstUser(tester);
    expect(noticeText, findsNothing);

    switchToSecondUser();
    await tester.pumpAndSettle();

    expect(noticeText, findsOneWidget);
  });

  testWidgets('closes a screen the first user opened', (tester) async {
    await signedInAsFirstUser(tester);
    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();
    // Any screen pushed above home will do. Settings renders its placeholder
    // here, since this app was built without the settings cubits.
    await tester.tap(find.byKey(MenuDrawer.entryKey('settings')));
    await tester.pumpAndSettle();
    expect(find.byType(NotYetAvailableScreen), findsOneWidget);

    switchToSecondUser();
    await tester.pumpAndSettle();

    expect(find.byType(NotYetAvailableScreen), findsNothing);
    expect(find.byType(HomeScreen), findsOneWidget);
  });

  testWidgets("builds home from the second user's services", (tester) async {
    // The second user may read every DataGateway and the first may not, so
    // on a server with a DataGateway client the Admin entry is what tells the
    // two homes apart (#684). Each session has its own access, as a real scope
    // registers anew (#456).
    final first = FakeCallerAccessRepository(
      FakeCallerAccessRepository.dataGateway(),
    );
    final second = FakeCallerAccessRepository(
      FakeCallerAccessRepository.dataGateway(read: AccessExtent.all),
    );
    var current = first;
    await signedInAsFirstUser(
      tester,
      dataGateways: _DataGateways(),
      onActivate: (container, userId) {
        if (userId == 'u1') {
          container.registerFactory<CallerAccessRepository>(() => current);
        } else {
          current = second;
        }
      },
    );
    final adminEntry = find.byKey(MenuDrawer.entryKey('admin'));
    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();
    expect(adminEntry, findsNothing);
    tester.firstState<ScaffoldState>(find.byType(Scaffold)).closeDrawer();
    await tester.pumpAndSettle();

    switchToSecondUser();
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();

    expect(adminEntry, findsOneWidget);
  });

  testWidgets("home's upcoming events read the second user's cache (#613)", (
    tester,
  ) async {
    final first = _EmptyEventRepository();
    final second = _EmptyEventRepository();
    var current = first;
    await signedInAsFirstUser(
      tester,
      onActivate: (container, userId) {
        if (userId == 'u1') {
          container.registerFactory<EventRepository>(() => current);
        } else {
          current = second;
        }
      },
    );
    expect(first.watches, 1);
    expect(second.watches, 0);

    switchToSecondUser();
    await tester.pumpAndSettle();

    expect(first.watches, 1);
    expect(second.watches, 1);
  });

  // A cover drawn before the switch and still on screen after it, such as
  // one above the pages, must not keep the first user's provider: that
  // provider reads a cache the first session closed.
  testWidgets('an image already on screen resolves again through the second '
      "user's loader (#449)", (tester) async {
    final loaders = {'u1': _ImageLoader(), 'u2': _ImageLoader()};
    var current = loaders['u1']!;
    await signedInAsFirstUser(
      tester,
      onActivate: (container, userId) {
        current = loaders[userId]!;
        if (!container.isRegistered<BgeImageLoader>()) {
          container.registerFactory<BgeImageLoader>(() => current);
        }
      },
    );
    ImageProvider<Object>? resolved;
    final probe = _ImageProbe((provider) => resolved = provider);
    final entry = OverlayEntry(builder: (_) => probe);
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .overlay!
        .insert(entry);
    addTearDown(entry.remove);
    await tester.pump();
    expect(resolved, same(loaders['u1']!.provider));

    switchToSecondUser();
    await tester.pumpAndSettle();

    expect(resolved, same(loaders['u2']!.provider));
  });

  testWidgets('a new session for the same user is not a switch', (
    tester,
  ) async {
    await signedInAsFirstUser(tester);

    repo.emitAuthState(
      AuthStateAuthenticated(
        session: testAuthResponse().copyWith(
          expiresAt: DateTime(2100).toUtc(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(sessionScope.calls, ['activate:u1']);
    expect(noticeText, findsNothing);
  });

  // #432's own scenario: another tab signs out, and later signs in as
  // someone else. This tab hears the sign-out first and shows the sign-in
  // form, so the second user arrives over no session at all.
  group('another user signing in after this tab was signed out', () {
    Future<void> signedOutElsewhere(WidgetTester tester) async {
      await signedInAsFirstUser(
        tester,
        repository: () =>
            _SignsInAsSecondUser(initialSession: testAuthResponse()),
      );
      repo.emitAuthState(const AuthStateUnauthenticated());
      await tester.pumpAndSettle();
      expect(find.byType(AuthScreen), findsOneWidget);
    }

    testWidgets('tells the user which account the tab now shows', (
      tester,
    ) async {
      await signedOutElsewhere(tester);

      switchToSecondUser();
      await tester.pumpAndSettle();

      expect(find.byType(HomeScreen), findsOneWidget);
      expect(noticeText, findsOneWidget);
    });

    testWidgets('says nothing when the same user signs back in', (
      tester,
    ) async {
      await signedOutElsewhere(tester);

      repo.emitAuthState(AuthStateAuthenticated(session: testAuthResponse()));
      await tester.pumpAndSettle();

      expect(find.byType(HomeScreen), findsOneWidget);
      expect(anyNotice, findsNothing);
    });

    testWidgets('says nothing about a sign-in made in this tab', (
      tester,
    ) async {
      await signedOutElsewhere(tester);

      tester
          .element(find.byType(AuthScreen))
          .read<AuthBloc>()
          .add(const AuthSignInRequested(email: 'u2@x.io', password: 'pw'));
      await tester.pumpAndSettle();

      expect(find.byType(HomeScreen), findsOneWidget);
      expect(sessionScope.activeUserId, 'u2');
      expect(anyNotice, findsNothing);
    });
  });

  // The switch shows the splash until the second user's scope is live. A
  // failed activation never gets there, so the recovery must not leave that
  // splash behind for the next sign-in. Nor may it end the session in the tab
  // the second user signed in from (#541).
  testWidgets('a second user whose session fails to start is ended in this '
      'tab, and a later sign-in reaches home', (tester) async {
    final counting = SignOutCountingAuthRepository(
      initialSession: testAuthResponse(),
    )..endScope = SessionEndScope.here;
    await signedInAsFirstUser(
      tester,
      repository: () => counting,
      holdActivation: (userId) =>
          userId == 'u2' ? Future.error(StateError('activation')) : null,
    );

    switchToSecondUser();
    await tester.pumpAndSettle();

    expect(find.byType(AuthScreen), findsOneWidget);
    expect(cubit.state, isA<AppBootstrapNeedsAuth>());
    expect(noticeText, findsNothing);
    expect(
      find.descendant(
        of: find.byKey(AuthScreen.failureBannerKey),
        matching: find.text(notStarted),
      ),
      findsOneWidget,
    );
    expect(counting.signOutCalls, 0);
    expect(counting.endSessionHereCalls, 1);
    // The first user's, as the switch began, then the second's.
    expect(sessionScope.calls, [
      'activate:u1',
      'deactivate',
      'activate:u2',
      'deactivate',
    ]);

    repo.emitAuthState(AuthStateAuthenticated(session: testAuthResponse()));
    await tester.pumpAndSettle();

    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.byType(SplashScreen), findsNothing);
    expect(find.text(notStarted), findsNothing);
  });

  // The sign-in page arrives with the failure already landed, and its email
  // field takes focus as it does, so the banner has to bring itself into view
  // (#541).
  testWidgets('the reason a session failed to start is heard and in view as '
      'the sign-in page arrives, in a small window at 2.0 text', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await signedInAsFirstUser(
      tester,
      repository: () =>
          FakeAuthRepository(initialSession: testAuthResponse())
            ..endScope = SessionEndScope.here,
      holdActivation: (userId) =>
          userId == 'u2' ? Future.error(StateError('activation')) : null,
    );
    useViewSize(tester, const Size(320, 400));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();

    switchToSecondUser();
    await tester.pumpAndSettle();

    // Through the message, as the banner's own suite does: the merge boundary
    // sits below the banner's root.
    expect(
      tester.getSemantics(find.text(notStarted)),
      isSemantics(
        label: "Couldn't sign in\n$notStarted",
        isLiveRegion: true,
        isFocusable: false,
      ),
    );
    // Its top edge, within a step of the page's: the copy can be taller than
    // the window.
    expect(
      topInViewport(tester, find.byKey(AuthScreen.failureBannerKey)),
      inInclusiveRange(0, BgeTokens.standard.spaceMd),
    );
    // And not because everything fits.
    expect(pageScrollOf(tester).position.pixels, greaterThan(0));
    handle.dispose();
  });

  testWidgets('a second user whose session fails to start, and ended '
      'everywhere, is shown no reason (#541)', (tester) async {
    await signedInAsFirstUser(
      tester,
      holdActivation: (userId) =>
          userId == 'u2' ? Future.error(StateError('activation')) : null,
    );

    switchToSecondUser();
    await tester.pumpAndSettle();

    expect(find.byType(AuthScreen), findsOneWidget);
    expect(find.byKey(AuthScreen.failureBannerKey), findsNothing);
    expect(sessionScope.calls.where((call) => call == 'deactivate'), [
      'deactivate',
      'deactivate',
    ], reason: "the first user's and the second's, once each");
  });

  // #734: a quick look or a game's page stays up through its exit once the
  // session has ended in place, and its read can answer then. Here the scope
  // is a real one, whose lease ends with the switch, and the second user's
  // home is up before the first user's screen has gone. A refusal is the
  // first user's, and must not take the game off the second user's shelf.
  group('a game refused as the session ends in place (#734)', () {
    late _Catalog catalog;
    late ContainerUserSessionScope scope;

    final catanOnShelf = find.byKey(NewestGamesSection.coverKey('g_catan'));

    Future<void> signedInOnUserScope(WidgetTester tester) async {
      repo = FakeAuthRepository(initialSession: testAuthResponse());
      catalog = _Catalog();
      final server = buildActiveServer(repo, gamesRemoteDataSource: catalog);
      final host = UserScopeHost(parent: () => server.container);
      scope = ContainerUserSessionScope(
        host: host,
        installers: const [],
        server: ScopedServer.fromIdentity(server.identity),
      );
      final active = ActiveServer(
        serverId: server.serverId,
        displayName: server.displayName,
        identity: server.identity,
        container: TieredContainer(server.container, host)
          ..registerSingleton<UserSessionScope>(scope),
      );
      cubit = AppBootstrapCubit(
        platformBootstrap: FakePlatformBootstrap(
          activeServerScope: FakeActiveServerScope(active),
        ),
        hydratedStorageInitializer: noopHydrated,
      );
      addTearDown(cubit.close);

      await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
      await cubit.initialize();
      await tester.pumpAndSettle();
      expect(scope.activeUserId, 'u1');
      expect(catanOnShelf, findsOneWidget);
    }

    /// Switches to the second user in place, and lets their home come up,
    /// Catan on its shelf, while [leaving], opened by the first user, is
    /// still on its way out.
    Future<void> switchWhileLeaving(WidgetTester tester, Finder leaving) async {
      switchToSecondUser();
      await tester.pump();
      await tester.pump();
      expect(scope.activeUserId, 'u2');
      expect(catanOnShelf, findsOneWidget);
      expect(leaving, findsOneWidget);
    }

    testWidgets("a quick look's refusal during its exit leaves the game on "
        "the next user's shelf", (tester) async {
      await signedInOnUserScope(tester);
      final held = catalog.held = Completer();
      await tester.tap(catanOnShelf);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.byType(GameQuickLook), findsOneWidget);

      await switchWhileLeaving(tester, find.byType(GameQuickLook));
      held.completeError(const GamesForbiddenException('403'));
      await tester.pumpAndSettle();

      expect(find.byType(GameQuickLook), findsNothing);
      expect(catanOnShelf, findsOneWidget);
    });

    testWidgets("a game page's refusal during its exit leaves the game on "
        "the next user's shelf", (tester) async {
      await signedInOnUserScope(tester);
      final held = catalog.held = Completer();
      unawaited(
        GoRouter.of(
          tester.element(find.byType(HomeScreen)),
        ).push<void>(AppRoutes.gameDetailOf('g_catan')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.byKey(GameDetailScreen.loadingKey), findsOneWidget);

      await switchWhileLeaving(tester, find.byType(GameDetailScreen));
      held.completeError(const GamesForbiddenException('403'));
      await tester.pumpAndSettle();

      expect(find.byType(GameDetailScreen), findsNothing);
      expect(catanOnShelf, findsOneWidget);
    });
  });
}

/// Signs in as the second user, so a sign-in made in this tab changes the
/// user just as one heard from another tab does.
class _SignsInAsSecondUser extends FakeAuthRepository {
  _SignsInAsSecondUser({super.initialSession});

  @override
  Future<AuthResponse> signIn({
    required String email,
    required String password,
  }) async {
    final session = _sessionOf('u2', 'other');
    emitAuthState(AuthStateAuthenticated(session: session));
    return session;
  }
}
