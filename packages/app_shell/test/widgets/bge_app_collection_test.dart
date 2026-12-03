import 'dart:async';

import 'package:app_shell/app_shell.dart';
import 'package:bge_test_support/domain.dart';
import 'package:bge_test_support/session.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart'
    show BottomSheet, Dialog, ListTile, OutlinedButton, Scrollable;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_catalog/game_catalog.dart';
import 'package:game_collection/game_collection.dart';
import 'package:go_router/go_router.dart';
import 'package:hydrated_bloc/hydrated_bloc.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:sync_queue/sync_queue.dart' show SyncQueueDrain;

import '../support/active_server_fakes.dart';
import '../support/fake_platform_bootstrap.dart';
import '../support/navigation.dart';
import '../support/no_later_recoveries.dart';

class _MockAppBootstrapCubit extends MockCubit<AppBootstrapState>
    with NoLaterRecoveries
    implements AppBootstrapCubit {}

class _MockStorage extends Mock implements Storage {}

class _MockGameCollectionRepository extends Mock
    implements GameCollectionRepository {}

class _MockSyncOperationSender extends Mock implements SyncOperationSender {}

class _MockRemote extends Mock implements GameCollectionRemoteDataSource {}

class _MockGameRepository extends Mock implements GameRepository {}

/// A session guard that gives [answer] and records whom it was asked about.
class _RecordingGuard implements SessionIdentityGuard {
  _RecordingGuard(this.answer);

  final SessionConfirmation answer;
  final asked = <String>[];

  @override
  Future<SessionConfirmation> confirm(String userId) async {
    asked.add(userId);
    return answer;
  }
}

/// Remembers the layout in memory, as the user-session store does on disk.
class _MemoryLayouts implements ListLayoutRepository {
  final stored = <ListLayoutScreen, ListLayout>{};

  @override
  Future<ListLayout?> read(ListLayoutScreen screen) async => stored[screen];

  @override
  Future<void> write(ListLayoutScreen screen, ListLayout layout) async =>
      stored[screen] = layout;
}

/// A catalog with no games in it: enough for the browse screen to open.
class _EmptyCatalog implements GamesRemoteDataSource {
  @override
  Future<PaginatedResult<Game>> fetchPage({
    int page = 1,
    int limit = GamesRemoteDataSource.maxPageSize,
    GameSort sort = GameSort.title,
  }) async => const PaginatedResult(
    items: [],
    meta: PaginationMeta(
      page: 1,
      limit: 50,
      total: 0,
      totalPages: 0,
      hasMore: false,
    ),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// Counts passes without running any. What these tests check is who calls
/// the seam, not what it holds.
class _RecordingRehydrator implements SessionRehydrator {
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

/// A user session's sync queue: the stuck changes it holds are [stuck], read
/// when a watch starts, and its watches stay open, as Drift's do.
class _Queue implements SyncQueueRepository {
  List<SyncQueueEntry> stuck = const [];

  @override
  Stream<int> watchPendingCount() => Stream.multi((stream) => stream.add(0));

  @override
  Stream<List<SyncQueueEntry>> watchStuckEntries() =>
      Stream.multi((stream) => stream.add(stuck));

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// What a retry of a stuck change goes through. Nothing here retries.
class _Drain implements SyncQueueDrain {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// An event cache holding nothing, which is all home reads of it.
class _Events implements EventRepository {
  @override
  Stream<List<EventListItem>> watchAttendingEventListItems() =>
      Stream.multi((stream) => stream.add(const []));

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _MockHouseholdRepository extends Mock implements HouseholdRepository {}

/// A user scope that runs [onActivate] as it activates a user, where a real
/// scope's installers would register that user's services.
class _UserSessionScope implements UserSessionScope {
  _UserSessionScope({required this.onActivate});

  final void Function(String userId) onActivate;

  @override
  String? activeUserId;

  @override
  Future<void> activate(String userId) async {
    onActivate(userId);
    activeUserId = userId;
  }

  @override
  Future<void> deactivate() async => activeUserId = null;
}

/// The entry [id], of its own game unless [gameId] names one.
GameCollectionListItem _item(
  String id, {
  String? gameId,
  GameMedium medium = GameMedium.physical,
}) => GameCollectionListItem(
  entry: GameCollection(
    id: id,
    userId: 'u1',
    platformGameId: 'pg-$id',
    medium: medium,
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
  ),
  gameId: gameId ?? 'g-$id',
  title: 'Catan',
  platformName: 'Board game',
);

/// The #44 shell wiring through the real composition: the Collection
/// destination (#414) and its gate, the route resolving the session's
/// repository and status, the retry reaching the collection's own refresher,
/// and the entry trigger reaching the session's rehydrator.
///
/// The screen's own behaviour is pinned in `game_collection`. What only this
/// file can check is that the screen is handed what the session registered,
/// and that a container without the optional parts still renders it.
void main() {
  late _MockAppBootstrapCubit cubit;

  setUpAll(() {
    registerFallbackValue(PartialDate.day(2026, 11, 30));
    registerFallbackValue(GameMedium.physical);
  });

  setUp(() {
    cubit = _MockAppBootstrapCubit();
    final storage = _MockStorage();
    when(() => storage.read(any())).thenReturn(null);
    when(() => storage.write(any(), any<dynamic>())).thenAnswer((_) async {});
    when(() => storage.delete(any())).thenAnswer((_) async {});
    HydratedBloc.storage = storage;
  });

  /// Pumps home with a cache holding one entry. [withRepository] false is a
  /// signed-out session, where the user tier is gone. [failedPass] publishes
  /// a status whose last pass failed, which is where the banner and its
  /// retry live. [lease] is registered as the user session's lease, as
  /// `UserScopeHost` registers one in every user-session scope (#694).
  Future<void> pumpHome(
    WidgetTester tester, {
    bool withRepository = true,
    bool failedPass = false,
    GameCollectionRefresher? refresher,
    SessionRehydrator? rehydrator,
    List<GameCollectionListItem>? items,
    GamesRemoteDataSource? games,
    bool withSender = false,
    GameCollectionRemoteDataSource? remote,
    ListLayoutRepository? layouts,
    SessionLease? lease,
    UserSessionScope? userSessionScope,
    SessionIdentityGuard? guard,
    List<CollectionCopy> copies = const [],
    GameCollectionRepository? collection,
    GameRepository? gameRepository,
  }) async {
    final repository = collection ?? _MockGameCollectionRepository();
    when(repository.watchCollectionListItems).thenAnswer(
      (_) =>
          Stream<List<GameCollectionListItem>>.value(items ?? [_item('e-1')]),
    );
    when(() => repository.watchCollectionListItem(any())).thenAnswer(
      (invocation) => Stream<GameCollectionListItem?>.value(
        _item(invocation.positionalArguments.single as String),
      ),
    );
    when(() => repository.watchCopies(any()))
        .thenAnswer((_) => Stream.value(copies));

    GameCollectionHydrationStatus? status;
    if (failedPass) {
      status = GameCollectionHydrationStatus()
        ..started()
        ..finished(CollectionHydrateOutcome.failed);
      addTearDown(status.close);
    }

    final active = buildActiveServer(
      FakeAuthRepository(initialSession: testAuthResponse()),
      gameCollectionRepository: withRepository ? repository : null,
      syncOperationSender: withSender ? _MockSyncOperationSender() : null,
      gameCollectionHydrationStatus: status,
      gameCollectionRefresher: refresher,
      sessionRehydrator: rehydrator,
      gamesRemoteDataSource: games,
      listLayoutRepository: layouts,
      userSessionScope: userSessionScope,
      gameRepository: gameRepository,
    );
    if (lease != null) {
      active.container.registerSingleton<SessionLease>(lease);
    }
    if (remote != null) {
      active.container.registerSingleton<GameCollectionRemoteDataSource>(
        remote,
      );
    }
    if (guard != null) {
      active.container.registerSingleton<SessionIdentityGuard>(guard);
    }
    when(
      () => cubit.activeServerScope,
    ).thenReturn(FakeActiveServerScope(active));
    whenListen(
      cubit,
      const Stream<AppBootstrapState>.empty(),
      initialState: const AppBootstrapReady(),
    );
    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await tester.pumpAndSettle();
  }

  Future<void> openTheList(WidgetTester tester) =>
      goToDestination(tester, 'collection');

  group('the destination (#44, #414)', () {
    testWidgets('shows when the session has a collection repository', (
      tester,
    ) async {
      await pumpHome(tester);

      expect(
        find.byKey(NavigationShell.destinationKey('collection')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(NavigationShell.railKey),
          matching: find.text('Collection'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('hides when there is no user session', (tester) async {
      // The repository lives in the user tier, which sign-out tears down.
      await pumpHome(tester, withRepository: false);
      expect(
        find.byKey(NavigationShell.destinationKey('collection')),
        findsNothing,
      );
      // Home alone: no rail, so the menu lists the destinations.
      await openMenu(tester);

      expect(find.byKey(MenuDrawer.entryKey('collection')), findsNothing);
      expect(find.byKey(MenuDrawer.entryKey('send_feedback')), findsOneWidget);
    });

    testWidgets('opens the list', (tester) async {
      await pumpHome(tester);
      await openTheList(tester);

      expect(find.byType(GameCollectionListScreen), findsOneWidget);
      expect(
        find.byKey(GameCollectionListScreen.rowKey('e-1')),
        findsOneWidget,
      );
    });

    testWidgets('a container with no hydrate still renders the list', (
      tester,
    ) async {
      // No status reads as settled, not as loading forever.
      await pumpHome(tester);
      await openTheList(tester);

      expect(find.byKey(GameCollectionListScreen.loadingKey), findsNothing);
      expect(find.text('Catan'), findsOneWidget);
    });
  });

  group('the retry', () {
    testWidgets('the banner reaches the session refresher', (tester) async {
      var calls = 0;
      await pumpHome(
        tester,
        failedPass: true,
        refresher: GameCollectionRefresher(() async => calls++),
      );
      await openTheList(tester);

      expect(
        find.byKey(GameCollectionListScreen.refreshBannerKey),
        findsOneWidget,
      );
      await tester.tap(find.byKey(GameCollectionListScreen.refreshRetryKey));
      await tester.pumpAndSettle();

      expect(calls, 1);
    });

    testWidgets('a container with no refresher offers none', (tester) async {
      await pumpHome(tester, failedPass: true);
      await openTheList(tester);

      expect(
        find.byKey(GameCollectionListScreen.refreshBannerKey),
        findsOneWidget,
      );
      expect(
        find.byKey(GameCollectionListScreen.refreshRetryKey),
        findsNothing,
      );
    });
  });

  group('the entry trigger (#44)', () {
    testWidgets('opening the list asks the session for a stale pass', (
      tester,
    ) async {
      final rehydrator = _RecordingRehydrator();
      await pumpHome(tester, rehydrator: rehydrator);
      expect(rehydrator.passes, 0);

      await openTheList(tester);

      expect(rehydrator.passes, 1);
    });

    testWidgets('leaving and coming back fires again', (tester) async {
      final rehydrator = _RecordingRehydrator();
      await pumpHome(tester, rehydrator: rehydrator);
      await openTheList(tester);

      // A destination is a `go`, so leaving is another destination (#414).
      await goToDestination(tester, 'home');
      await openTheList(tester);

      expect(rehydrator.passes, 2);
    });

    testWidgets('the retry does not go through the rehydrator', (tester) async {
      // The rehydrator skips a pass that is already running, which is right
      // for a trigger and wrong for a button someone is waiting on.
      final rehydrator = _RecordingRehydrator();
      var calls = 0;
      await pumpHome(
        tester,
        failedPass: true,
        rehydrator: rehydrator,
        refresher: GameCollectionRefresher(() async => calls++),
      );
      await openTheList(tester);

      await tester.tap(find.byKey(GameCollectionListScreen.refreshRetryKey));
      await tester.pumpAndSettle();

      expect(calls, 1);
      expect(rehydrator.passes, 1);
    });
  });

  group('the empty list (#45)', () {
    testWidgets('browses to the catalog', (tester) async {
      await pumpHome(tester, items: const [], games: _EmptyCatalog());
      await openTheList(tester);

      await tester.tap(find.byKey(GameCollectionListScreen.browseKey));
      await tester.pumpAndSettle();

      expect(find.byType(GameBrowseScreen), findsOneWidget);

      // A push, so back returns to the collection.
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(GameCollectionListScreen), findsOneWidget);
    });

    testWidgets('offers no browse where there is no catalog', (tester) async {
      await pumpHome(tester, items: const []);
      await openTheList(tester);

      expect(find.byKey(GameCollectionListScreen.emptyKey), findsOneWidget);
      expect(find.byKey(GameCollectionListScreen.browseKey), findsNothing);
    });
  });

  testWidgets('Collection thumbnails open the entry, and the choice survives '
      'leaving and coming back', (tester) async {
    final layouts = _MemoryLayouts();
    await pumpHome(tester, withSender: true, layouts: layouts);
    await openTheList(tester);
    expect(find.byKey(GameCollectionListScreen.rowKey('e-1')), findsOneWidget);

    await tester.tap(find.byTooltip('Thumbnails'));
    await tester.pumpAndSettle();
    expect(layouts.stored[ListLayoutScreen.collection], ListLayout.thumbnails);

    await tester.tap(find.byKey(GameCollectionListScreen.tileKey('e-1')));
    await tester.pumpAndSettle();
    expect(find.byType(CollectionEntryScreen), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    // A destination is a `go`, so leaving is another destination (#414).
    await goToDestination(tester, 'home');
    expect(find.byType(GameCollectionListScreen), findsNothing);
    await openTheList(tester);

    expect(find.byKey(GameCollectionListScreen.tileKey('e-1')), findsOneWidget);
    expect(find.byKey(GameCollectionListScreen.rowKey('e-1')), findsNothing);
  });

  group('the entry (#46)', () {
    testWidgets('tapping a row opens that entry', (tester) async {
      await pumpHome(tester, withSender: true);
      await openTheList(tester);

      await tester.tap(find.byKey(GameCollectionListScreen.rowKey('e-1')));
      await tester.pumpAndSettle();

      expect(find.byType(CollectionEntryScreen), findsOneWidget);
    });

    testWidgets('back returns to the list', (tester) async {
      await pumpHome(tester, withSender: true);
      await openTheList(tester);
      await tester.tap(find.byKey(GameCollectionListScreen.rowKey('e-1')));
      await tester.pumpAndSettle();

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(GameCollectionListScreen), findsOneWidget);
      expect(find.byType(CollectionEntryScreen), findsNothing);
    });

    testWidgets('an id that needs encoding reaches the screen whole', (
      tester,
    ) async {
      await pumpHome(tester, withSender: true, items: [_item('e 1/x')]);
      await openTheList(tester);

      await tester.tap(find.byKey(GameCollectionListScreen.rowKey('e 1/x')));
      await tester.pumpAndSettle();

      final screen = tester.widget<CollectionEntryScreen>(
        find.byType(CollectionEntryScreen),
      );
      expect(screen.entryId, 'e 1/x');
    });

    testWidgets("the entry reads the session's collection hydrate", (
      tester,
    ) async {
      await pumpHome(tester, withSender: true, failedPass: true);
      await openTheList(tester);
      await tester.tap(find.byKey(GameCollectionListScreen.rowKey('e-1')));
      await tester.pumpAndSettle();

      final screen = tester.widget<CollectionEntryScreen>(
        find.byType(CollectionEntryScreen),
      );
      expect(screen.hydration, isNotNull);
    });

    testWidgets('a container with no hydrate gives the entry none', (
      tester,
    ) async {
      await pumpHome(tester, withSender: true);
      await openTheList(tester);
      await tester.tap(find.byKey(GameCollectionListScreen.rowKey('e-1')));
      await tester.pumpAndSettle();

      final screen = tester.widget<CollectionEntryScreen>(
        find.byType(CollectionEntryScreen),
      );
      expect(screen.hydration, isNull);
    });

    // #694: a late outcome asks the lease of the session the screen's
    // repository came from. Every feature test hands the screen a lease
    // directly, so only this file can see the shell pass the registered one.
    testWidgets("the entry gets the user session's lease", (tester) async {
      final lease = FakeSessionLease();
      await pumpHome(tester, withSender: true, lease: lease);
      await openTheList(tester);
      await tester.tap(find.byKey(GameCollectionListScreen.rowKey('e-1')));
      await tester.pumpAndSettle();

      final screen = tester.widget<CollectionEntryScreen>(
        find.byType(CollectionEntryScreen),
      );
      expect(screen.session, same(lease));
    });

    testWidgets('a container with no lease gives the entry the unscoped one', (
      tester,
    ) async {
      await pumpHome(tester, withSender: true);
      await openTheList(tester);
      await tester.tap(find.byKey(GameCollectionListScreen.rowKey('e-1')));
      await tester.pumpAndSettle();

      final screen = tester.widget<CollectionEntryScreen>(
        find.byType(CollectionEntryScreen),
      );
      expect(screen.session, isA<UnscopedSessionLease>());
    });

    // A composition that hosts user sessions but has no lease registered
    // has no session open: a wiring gap must silence late outcomes, never
    // read as live and say them to the next account.
    testWidgets('a container that hosts sessions but has no lease gives the '
        'entry an ended one', (tester) async {
      await pumpHome(
        tester,
        withSender: true,
        userSessionScope: _NoOpUserSessionScope(),
      );
      await openTheList(tester);
      await tester.tap(find.byKey(GameCollectionListScreen.rowKey('e-1')));
      await tester.pumpAndSettle();

      final screen = tester.widget<CollectionEntryScreen>(
        find.byType(CollectionEntryScreen),
      );
      expect(screen.session.isLive, isFalse);
    });

    testWidgets('without a sender rows stay inert', (tester) async {
      await pumpHome(tester);
      await openTheList(tester);

      await tester.tap(find.byKey(GameCollectionListScreen.rowKey('e-1')));
      await tester.pumpAndSettle();

      expect(find.byType(CollectionEntryScreen), findsNothing);
      expect(find.byType(GameCollectionListScreen), findsOneWidget);
    });

    testWidgets('a go from one entry to another drives the second', (
      tester,
    ) async {
      // go_router keys the route's page by its path pattern, so the go keeps
      // the page; the screen must not keep the first entry's bloc with it.
      await pumpHome(tester, withSender: true);
      await openTheList(tester);
      final router = GoRouter.of(
        tester.element(find.byType(GameCollectionListScreen)),
      )..go(AppRoutes.collectionEntryOf('e-1'));
      await tester.pumpAndSettle();
      router.go(AppRoutes.collectionEntryOf('e-2'));
      await tester.pumpAndSettle();

      final bloc = tester
          .element(find.byType(CollectionEntryDetail))
          .read<CollectionEntryBloc>();
      expect(bloc.entryId, 'e-2');
    });

    testWidgets('without a sender the entry route is not available', (
      tester,
    ) async {
      await pumpHome(tester);
      await openTheList(tester);

      GoRouter.of(tester.element(find.byType(GameCollectionListScreen)))
          .go(AppRoutes.collectionEntryOf('e-1'));
      await tester.pumpAndSettle();

      expect(find.byType(NotYetAvailableScreen), findsOneWidget);
      expect(find.byType(CollectionEntryScreen), findsNothing);
    });

    testWidgets('game details opens the game when there is a catalog', (
      tester,
    ) async {
      await pumpHome(tester, withSender: true, games: _EmptyCatalog());
      await openTheList(tester);
      await tester.tap(find.byKey(GameCollectionListScreen.rowKey('e-1')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(CollectionEntryScreen.gameDetailsKey),
      );
      await tester.tap(find.byKey(CollectionEntryScreen.gameDetailsKey));
      await tester.pumpAndSettle();

      expect(find.byType(GameDetailScreen), findsOneWidget);
    });

    // The router's page is there a frame after the push (#1189).
    testWidgets('game details pressed again before it is up opens it once, '
        'and Back returns to the entry', (tester) async {
      await pumpHome(tester, withSender: true, games: _EmptyCatalog());
      await openTheList(tester);
      await tester.tap(find.byKey(GameCollectionListScreen.rowKey('e-1')));
      await tester.pumpAndSettle();
      final button = find.byKey(CollectionEntryScreen.gameDetailsKey);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();

      await tester.tap(button);
      await tester.tap(button);
      final press = tester.widget<OutlinedButton>(button).onPressed!;
      // And in the frame it comes in.
      await tester.pump();
      press();
      await tester.pumpAndSettle();

      expect(
        find.byType(GameDetailScreen, skipOffstage: false),
        findsOneWidget,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(GameDetailScreen), findsNothing);
      expect(find.byType(CollectionEntryScreen), findsOneWidget);
    });

    testWidgets('offers no game details where there is no catalog', (
      tester,
    ) async {
      await pumpHome(tester, withSender: true);
      await openTheList(tester);
      await tester.tap(find.byKey(GameCollectionListScreen.rowKey('e-1')));
      await tester.pumpAndSettle();

      expect(find.byType(CollectionEntryScreen), findsOneWidget);
      expect(
        find.byKey(CollectionEntryScreen.gameDetailsKey, skipOffstage: false),
        findsNothing,
      );
    });
  });

  group('a copy (#1134)', () {
    const copies = [CollectionCopy(id: 'c-1'), CollectionCopy(id: 'c-2')];

    /// The copy the page on screen is of, as its bloc has it.
    (String, String) shown(WidgetTester tester) {
      final screen = tester.widget<CopyScreen>(find.byType(CopyScreen));
      return (screen.entryId, screen.copyId);
    }

    Future<void> pumpCopies(WidgetTester tester) => pumpHome(
      tester,
      withSender: true,
      remote: _MockRemote(),
      copies: copies,
    );

    Future<void> openEntry(WidgetTester tester) async {
      await openTheList(tester);
      await tester.tap(find.byKey(GameCollectionListScreen.rowKey('e-1')));
      await tester.pumpAndSettle();
    }

    Future<GoRouter> go(WidgetTester tester, String location) async {
      final router = GoRouter.of(
        tester.element(find.byType(GameCollectionListScreen)),
      )..go(location);
      await tester.pumpAndSettle();
      return router;
    }

    testWidgets(
      'its row on the entry opens it, and Back returns to the entry',
      (
        tester,
      ) async {
        await pumpCopies(tester);
        await openEntry(tester);

        await tester.ensureVisible(find.text('Copy 2'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Copy 2'));
        await tester.pumpAndSettle();

        expect(shown(tester), ('e-1', 'c-2'));
        expect(find.byKey(CopyScreen.editKey), findsOneWidget);

        await tester.pageBack();
        await tester.pumpAndSettle();

        expect(find.byType(CopyScreen), findsNothing);
        expect(find.byType(CollectionEntryScreen), findsOneWidget);
      },
    );

    // The router's page is there a frame after the push.
    testWidgets('its row pressed again before it is up opens it once, and '
        'opens it again once it has closed', (tester) async {
      await pumpCopies(tester);
      await openEntry(tester);
      for (final row in ['Copy 1', 'Copy 2']) {
        await tester.ensureVisible(find.text(row));
        await tester.pumpAndSettle();
        await tester.tap(find.text(row));
        await tester.tap(find.text(row));
        await tester.tap(find.text('Copy 1'), warnIfMissed: false);
        final press = tester
            .widget<ListTile>(
              find.ancestor(
                of: find.text('Copy 1'),
                matching: find.byType(ListTile),
              ),
            )
            .onTap!;
        // And in the frame it comes in.
        await tester.pump();
        press();
        await tester.pumpAndSettle();

        expect(
          find.byType(CopyScreen, skipOffstage: false),
          findsOneWidget,
        );
        expect(shown(tester), ('e-1', row == 'Copy 1' ? 'c-1' : 'c-2'));
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(CopyScreen), findsNothing);
        expect(find.byType(CollectionEntryScreen), findsOneWidget);
      }
    });

    testWidgets('opens by its location over its entry, and Back returns to '
        'it', (tester) async {
      await pumpCopies(tester);
      await openTheList(tester);

      await go(tester, AppRoutes.collectionCopyOf('e-1', 'c-1'));
      expect(shown(tester), ('e-1', 'c-1'));

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<CollectionEntryScreen>(find.byType(CollectionEntryScreen))
            .entryId,
        'e-1',
      );
    });

    testWidgets('that is gone goes back to its entry', (tester) async {
      await pumpCopies(tester);
      await openTheList(tester);
      await go(tester, AppRoutes.collectionCopyOf('e-1', 'c-9'));
      expect(find.byKey(CopyScreen.goneKey), findsOneWidget);

      await tester.tap(find.byKey(CopyScreen.backKey));
      await tester.pumpAndSettle();

      expect(find.byType(CopyScreen), findsNothing);
      expect(find.byType(CollectionEntryScreen), findsOneWidget);
    });

    testWidgets('a new copy id in the same route makes a new bloc', (
      tester,
    ) async {
      // go_router keys the route's page by its path pattern, so the go keeps
      // the page; the screen must not keep the first copy's bloc with it.
      await pumpHome(
        tester,
        withSender: true,
        remote: _MockRemote(),
        copies: const [
          CollectionCopy(id: 'c-1', acquiredFrom: 'A flea market'),
          CollectionCopy(id: 'c-2', acquiredFrom: 'A friend'),
        ],
      );
      await openTheList(tester);
      final router = await go(
        tester,
        AppRoutes.collectionCopyOf('e-1', 'c-1'),
      );
      expect(find.text('A flea market'), findsOneWidget);

      router.go(AppRoutes.collectionCopyOf('e-1', 'c-2'));
      await tester.pumpAndSettle();

      expect(find.text('A friend'), findsOneWidget);
      expect(find.text('A flea market'), findsNothing);
    });

    testWidgets('ids that need encoding reach the screen whole', (
      tester,
    ) async {
      await pumpHome(
        tester,
        withSender: true,
        remote: _MockRemote(),
        items: [_item('e 1/x')],
        copies: const [CollectionCopy(id: 'c/1?y')],
      );
      await openTheList(tester);
      await tester.tap(find.byKey(GameCollectionListScreen.rowKey('e 1/x')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Copy 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy 1'));
      await tester.pumpAndSettle();

      expect(shown(tester), ('e 1/x', 'c/1?y'));
    });

    testWidgets("its page takes the session's lease and hydration", (
      tester,
    ) async {
      final lease = FakeSessionLease();
      await pumpHome(
        tester,
        withSender: true,
        remote: _MockRemote(),
        failedPass: true,
        lease: lease,
        copies: copies,
      );
      await openTheList(tester);
      await go(tester, AppRoutes.collectionCopyOf('e-1', 'c-1'));

      final screen = tester.widget<CopyScreen>(find.byType(CopyScreen));
      expect(screen.session, same(lease));
      expect(screen.hydration, isNotNull);
    });

    testWidgets("its page edits through the server's client, has the "
        'collection read again after, and asks whose session it is', (
      tester,
    ) async {
      final remote = _MockRemote();
      var joined = 0;
      var after = 0;
      final scope = _UserSessionScope(onActivate: (_) {});
      await pumpHome(
        tester,
        withSender: true,
        remote: remote,
        refresher: GameCollectionRefresher(
          () async => joined++,
          afterChange: () async => after++,
        ),
        userSessionScope: scope,
        guard: _RecordingGuard(SessionConfirmation.notThisUser),
        copies: copies,
      );
      await openTheList(tester);
      await go(tester, AppRoutes.collectionCopyOf('e-1', 'c-1'));

      final screen = tester.widget<CopyScreen>(find.byType(CopyScreen));
      expect(screen.remote, same(remote));
      // A pass that starts after the edit: one in flight may have read the
      // copy's entry before it.
      await screen.refresh!();
      expect((joined, after), (0, 1));
      expect(await screen.confirmSession!(), isFalse);
    });

    testWidgets('its page asks no session where there is no guard, as on '
        'native, and reads nothing again where there is no hydrate', (
      tester,
    ) async {
      await pumpCopies(tester);
      await openTheList(tester);
      await go(tester, AppRoutes.collectionCopyOf('e-1', 'c-1'));

      final screen = tester.widget<CopyScreen>(find.byType(CopyScreen));
      expect(screen.confirmSession, isNull);
      expect(screen.refresh, isNull);
    });

    group('past (#1134)', () {
      final sold = CollectionCopy(
        id: 'c-9',
        removedAt: DateTime.utc(2026, 5, 2),
        removedOn: PartialDate.month(2024, 6),
        removeReason: GameRemovalReason.sold,
      );

      testWidgets("its entry lists them through the session's caches and the "
          "server's client, and one opens with the copy as read", (
        tester,
      ) async {
        final remote = _MockRemote();
        when(() => remote.fetchCopies('e-1')).thenAnswer((_) async => [sold]);
        when(
          () => remote.fetchCopyRevisions('e-1', 'c-9'),
        ).thenAnswer((_) async => const []);
        await pumpHome(
          tester,
          withSender: true,
          remote: remote,
          copies: copies,
          gameRepository: _MockGameRepository(),
        );
        await openEntry(tester);
        final row = find.text('Removed June 2024 · Sold');
        await tester.scrollUntilVisible(
          row,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        await tester.tap(row);
        await tester.pumpAndSettle();

        expect(shown(tester), ('e-1', 'c-9'));
        final screen = tester.widget<CopyScreen>(find.byType(CopyScreen));
        expect(screen.corrections, isNotNull);
        expect(
          screen.past,
          PastCopy(
            copy: sold,
            title: 'Catan',
            platformName: 'Board game',
            medium: GameMedium.physical,
          ),
        );
        expect(find.byKey(CopyScreen.goneKey), findsNothing);
        expect(find.text('Removed June 2024 · Sold'), findsOneWidget);
      });

      testWidgets('a copy opened by its location carries none', (tester) async {
        await pumpHome(
          tester,
          withSender: true,
          remote: _MockRemote(),
          copies: copies,
          gameRepository: _MockGameRepository(),
        );
        await openTheList(tester);
        await go(tester, AppRoutes.collectionCopyOf('e-1', 'c-1'));

        final screen = tester.widget<CopyScreen>(find.byType(CopyScreen));
        expect(screen.corrections, isNotNull);
        expect(screen.past, isNull);
      });

      testWidgets('without the game cache, neither page offers them', (
        tester,
      ) async {
        await pumpCopies(tester);
        await openEntry(tester);

        final entry = tester.widget<CollectionEntryScreen>(
          find.byType(CollectionEntryScreen),
        );
        expect(entry.corrections, isNull);
        await tester.pageBack();
        await tester.pumpAndSettle();
        await go(tester, AppRoutes.collectionCopyOf('e-1', 'c-1'));
        final screen = tester.widget<CopyScreen>(find.byType(CopyScreen));
        expect(screen.corrections, isNull);
      });
    });

    testWidgets("without the server's client its route is not available, and "
        'the entry offers none', (tester) async {
      await pumpHome(tester, withSender: true, copies: copies);
      await openEntry(tester);
      final entry = tester.widget<CollectionEntryScreen>(
        find.byType(CollectionEntryScreen),
      );
      expect(entry.onOpenCopy, isNull);
      await tester.pageBack();
      await tester.pumpAndSettle();

      await go(tester, AppRoutes.collectionCopyOf('e-1', 'c-1'));

      expect(find.byType(NotYetAvailableScreen), findsOneWidget);
      expect(find.byType(CopyScreen), findsNothing);
    });

    testWidgets("is added from its entry's page, through the session's "
        'repository and sender', (tester) async {
      final collection = _MockGameCollectionRepository();
      when(collection.lastCopyCurrency).thenAnswer((_) async => 'USD');
      when(
        () => collection.addCopy(collectionId: any(named: 'collectionId')),
      ).thenThrow(
        const CollectionCopyLimitExceeded(requested: 1, held: 100),
      );
      await pumpHome(
        tester,
        withSender: true,
        remote: _MockRemote(),
        lease: FakeSessionLease(),
        copies: copies,
        collection: collection,
      );
      await openEntry(tester);
      await tester.ensureVisible(find.text('Add a copy'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add a copy'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Add copy'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add copy'));
      await tester.pumpAndSettle();

      verify(() => collection.addCopy(collectionId: 'e-1')).called(1);
      expect(
        find.textContaining(
          'An entry holds at most 100.',
          findRichText: true,
        ),
        findsOneWidget,
      );
    });

    group('removed from its page', () {
      late _MockGameCollectionRepository collection;

      /// Whether the game is still in the collection after the removal.
      late bool left;

      setUp(() {
        left = true;
        collection = _MockGameCollectionRepository();
        when(collection.today).thenReturn(PartialDate.day(2026, 11, 30));
        when(collection.latestToday).thenReturn(PartialDate.day(2026, 12, 1));
        // Removed already, so there is nothing to send.
        when(
          () => collection.removeCopy(
            collectionId: any(named: 'collectionId'),
            copyId: any(named: 'copyId'),
            removedOn: any(named: 'removedOn'),
            reason: any(named: 'reason'),
          ),
        ).thenAnswer((_) async => null);
        when(
          () => collection.getCollectionEntry(
            platformGameId: any(named: 'platformGameId'),
            medium: any(named: 'medium'),
          ),
        ).thenAnswer((_) async => left ? _item('e-1').entry : null);
      });

      Future<void> remove(WidgetTester tester) async {
        await tester.ensureVisible(find.byKey(CopyScreen.removeKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(CopyScreen.removeKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(RemoveFromCollectionDialog.confirmKey));
        await tester.pumpAndSettle();
        verify(
          // Today, left as it was, is the repository's to say.
          () => collection.removeCopy(collectionId: 'e-1', copyId: 'c-1'),
        ).called(1);
      }

      Future<void> pumpRemovable(WidgetTester tester) async {
        await pumpHome(
          tester,
          withSender: true,
          remote: _MockRemote(),
          lease: FakeSessionLease(),
          copies: copies,
          collection: collection,
          games: _EmptyCatalog(),
        );
        await openTheList(tester);
      }

      /// The entry opened from its row and the copy from its, as a user does.
      Future<void> openByRows(WidgetTester tester) async {
        await tester.tap(find.byKey(GameCollectionListScreen.rowKey('e-1')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Copy 1'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Copy 1'));
        await tester.pumpAndSettle();
      }

      Future<void> openByLocation(WidgetTester tester) async {
        await go(tester, AppRoutes.collectionCopyOf('e-1', 'c-1'));
      }

      String location(WidgetTester tester, Type screen) => GoRouter.of(
        tester.element(find.byType(screen)),
      ).routerDelegate.currentConfiguration.last.matchedLocation;

      for (final (how, open) in [
        ('its row', openByRows),
        ('its location', openByLocation),
      ]) {
        testWidgets('opened by $how, goes back to the entry', (tester) async {
          await pumpRemovable(tester);
          await open(tester);
          await remove(tester);

          expect(find.byType(CopyScreen), findsNothing);
          expect(find.byType(CollectionEntryScreen), findsOneWidget);
          expect(
            location(tester, CollectionEntryScreen),
            AppRoutes.collectionEntryOf('e-1'),
          );
          expect(find.text('Removed a copy of Catan'), findsOneWidget);
        });

        testWidgets("opened by $how, the game's last, closes both pages to the "
            'list', (tester) async {
          left = false;
          await pumpRemovable(tester);
          await open(tester);
          await remove(tester);

          expect(find.byType(CopyScreen), findsNothing);
          expect(find.byType(CollectionEntryScreen), findsNothing);
          expect(find.byType(GameCollectionListScreen), findsOneWidget);
          expect(
            location(tester, GameCollectionListScreen),
            AppRoutes.collection,
          );
          expect(find.text('Removed Catan'), findsOneWidget);

          // Nothing more went with them: the list still opens.
          await openByRows(tester);
          expect(find.byType(CopyScreen), findsOneWidget);
        });
      }

      testWidgets("the game's last, opened under a page of its own, goes back "
          'to that', (tester) async {
        left = false;
        await pumpRemovable(tester);
        final list = tester.element(find.byType(GameCollectionListScreen));
        unawaited(GoRouter.of(list).push<void>(AppRoutes.games));
        await tester.pumpAndSettle();
        final router = GoRouter.of(
          tester.element(find.byType(GameBrowseScreen)),
        );
        unawaited(router.push<void>(AppRoutes.collectionEntryOf('e-1')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Copy 1'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Copy 1'));
        await tester.pumpAndSettle();
        await remove(tester);

        expect(find.byType(GameBrowseScreen), findsOneWidget);
        expect(find.byType(CollectionEntryScreen), findsNothing);
      });
    });

    testWidgets('without a sender its route is not available', (tester) async {
      await pumpHome(tester, remote: _MockRemote(), copies: copies);
      await openTheList(tester);

      await go(tester, AppRoutes.collectionCopyOf('e-1', 'c-1'));

      expect(find.byType(NotYetAvailableScreen), findsOneWidget);
      expect(find.byType(CopyScreen), findsNothing);
    });
  });

  group('rating history (#1134)', () {
    Future<void> openEntry(WidgetTester tester) async {
      await openTheList(tester);
      await tester.tap(find.byKey(GameCollectionListScreen.rowKey('e-1')));
      await tester.pumpAndSettle();
    }

    Future<void> openHistory(WidgetTester tester) async {
      await openEntry(tester);
      final button = find.byKey(CollectionEntryScreen.ratingHistoryKey);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    testWidgets("its entry's button opens it over the entry, read through "
        "the server's client, and Back returns to the entry", (tester) async {
      final remote = _MockRemote();
      when(() => remote.fetchRatings('e-1')).thenAnswer(
        (_) async => [
          RatingChange(
            id: 'rc-1',
            createdAt: DateTime.utc(2026),
            rating: 7,
            occurredOn: PartialDate.year(2019),
          ),
        ],
      );
      await pumpHome(tester, withSender: true, remote: remote);

      await openHistory(tester);

      final screen = tester.widget<RatingHistoryScreen>(
        find.byType(RatingHistoryScreen),
      );
      expect(screen.entryId, 'e-1');
      expect(find.text('7 out of 10'), findsOneWidget);
      verify(() => remote.fetchRatings('e-1')).called(1);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(RatingHistoryScreen), findsNothing);
      expect(find.byType(CollectionEntryScreen), findsOneWidget);
    });

    // The router's page is there a frame after the push.
    testWidgets("its entry's button pressed again before it is up opens it "
        'once, and Back returns to the entry', (tester) async {
      final remote = _MockRemote();
      when(() => remote.fetchRatings('e-1')).thenAnswer((_) async => []);
      await pumpHome(tester, withSender: true, remote: remote);
      await openEntry(tester);
      final button = find.byKey(CollectionEntryScreen.ratingHistoryKey);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();

      await tester.tap(button);
      await tester.tap(button);
      final press = tester.widget<OutlinedButton>(button).onPressed!;
      // And in the frame it comes in.
      await tester.pump();
      press();
      await tester.pumpAndSettle();

      expect(
        find.byType(RatingHistoryScreen, skipOffstage: false),
        findsOneWidget,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(RatingHistoryScreen), findsNothing);
      expect(find.byType(CollectionEntryScreen), findsOneWidget);
    });

    testWidgets('opens by its location, and asks whose session it is before '
        'it reads', (tester) async {
      final remote = _MockRemote();
      final guard = _RecordingGuard(SessionConfirmation.notThisUser);
      await pumpHome(
        tester,
        withSender: true,
        remote: remote,
        guard: guard,
        userSessionScope: _UserSessionScope(onActivate: (_) {})
          ..activeUserId = 'u1',
      );
      await openTheList(tester);

      GoRouter.of(
        tester.element(find.byType(GameCollectionListScreen)),
      ).go(AppRoutes.collectionRatingsOf('e-1'));
      await tester.pumpAndSettle();

      expect(find.byType(RatingHistoryScreen), findsOneWidget);
      expect(guard.asked, ['u1']);
      verifyNever(() => remote.fetchRatings(any()));
      expect(find.text("Couldn't load rating history."), findsOneWidget);
    });

    testWidgets("without the server's client its route is not available, and "
        'the entry offers none', (tester) async {
      await pumpHome(tester, withSender: true);
      await openEntry(tester);

      expect(
        find.byKey(CollectionEntryScreen.ratingHistoryKey),
        findsNothing,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      GoRouter.of(
        tester.element(find.byType(GameCollectionListScreen)),
      ).go(AppRoutes.collectionRatingsOf('e-1'));
      await tester.pumpAndSettle();

      expect(find.byType(NotYetAvailableScreen), findsOneWidget);
      expect(find.byType(RatingHistoryScreen), findsNothing);
    });
  });

  group('the picker (#709)', () {
    // A stack's picker lists the departing user's copies. It is a pop-up on
    // the root navigator, with no page of its own, so it goes with
    // Collection's page as the session's end routes away from it.
    testWidgets('the picker closes as the session ends', (tester) async {
      final repository = _MockGameCollectionRepository();
      when(repository.watchCollectionListItems).thenAnswer(
        (_) => Stream.value([
          _item('e-1'),
          _item('e-2', gameId: 'g-e-1', medium: GameMedium.digital),
        ]),
      );
      final repo = FakeAuthRepository(initialSession: testAuthResponse());
      final app = AppBootstrapCubit(
        platformBootstrap: FakePlatformBootstrap(
          activeServerScope: FakeActiveServerScope(
            buildActiveServer(
              repo,
              gameCollectionRepository: repository,
              // Without one a stack is inert.
              syncOperationSender: _MockSyncOperationSender(),
            ),
          ),
        ),
        hydratedStorageInitializer: (_) async {},
      );
      addTearDown(app.close);
      await tester.pumpWidget(BgeApp(bootstrapCubit: app));
      await app.initialize();
      await tester.pumpAndSettle();
      await openTheList(tester);

      await tester.tap(find.byKey(GameCollectionListScreen.stackKey('g-e-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(CollectionEntryPicker.tileKey('e-1')), findsOneWidget);
      expect(find.byKey(CollectionEntryPicker.tileKey('e-2')), findsOneWidget);

      repo.emitAuthState(const AuthStateUnauthenticated());
      await tester.pumpAndSettle();

      expect(find.byType(GameCollectionListScreen), findsNothing);
      for (final id in ['e-1', 'e-2']) {
        expect(
          find.byKey(CollectionEntryPicker.tileKey(id), skipOffstage: false),
          findsNothing,
        );
      }
    });

    // Another user's session on the same server replaces this one without
    // the app ever being signed out (#432), going home through
    // `_endSessionInPlace`. What a missed close would leave is the first
    // user's copies over the second user's home, with the sync state the
    // first user's queue held. This test is the picker's case of that (#778).
    //
    // The picker has more than one thing taking it down: `_closePopUps`,
    // which closes the root navigator's pop-ups as a session ends (#707),
    // `ShellModalGuard` as the page it opened over leaves (#414), and the
    // navigator as its page changes. This pins the outcome, so it fails when
    // all of them stop, not when one does.
    //
    // The closing "Couldn't sync" check shows that nothing stale is visible
    // once that path has run. It doesn't show that the relay clears when its
    // host is replaced: the host's own test pins that.
    testWidgets("picker open, a different user's session replaces this one "
        "in place: the picker is gone and nothing of the first user's shows", (
      tester,
    ) async {
      const couldNotSync = "Couldn't sync";
      final repository = _MockGameCollectionRepository();
      when(repository.watchCollectionListItems).thenAnswer(
        (_) => Stream.value([
          _item('e-1'),
          _item('e-2', gameId: 'g-e-1', medium: GameMedium.digital),
        ]),
      );
      final households = _MockHouseholdRepository();
      when(households.watchHouseholds)
          .thenAnswer((_) => Stream.value(const []));
      // The first user's copy e-1 is stuck, in the first user's queue. The
      // second user's scope starts with none, as a real one's queue is its
      // own.
      final queue = _Queue()
        ..stuck = [
          SyncQueueEntry(
            id: 'q-1',
            payload: const AddToCollectionOperation(
              localId: 'e-1',
              platformGameId: 'pg-e-1',
              medium: 'physical',
            ).serialized,
            createdAt: DateTime.utc(2026),
          ),
        ];
      final repo = FakeAuthRepository(initialSession: testAuthResponse());
      final app = AppBootstrapCubit(
        platformBootstrap: FakePlatformBootstrap(
          activeServerScope: FakeActiveServerScope(
            buildActiveServer(
              repo,
              gameCollectionRepository: repository,
              // Without one a stack is inert.
              syncOperationSender: _MockSyncOperationSender(),
              // What puts a sync scope around the shell.
              syncQueueRepository: queue,
              syncQueueDrain: _Drain(),
              householdRepository: households,
              eventRepository: _Events(),
              userSessionScope: _UserSessionScope(
                onActivate: (userId) {
                  if (userId == 'u2') queue.stuck = const [];
                },
              ),
            ),
          ),
        ),
        hydratedStorageInitializer: (_) async {},
      );
      addTearDown(app.close);
      await tester.pumpWidget(BgeApp(bootstrapCubit: app));
      await app.initialize();
      await tester.pumpAndSettle();
      await openTheList(tester);

      await tester.tap(find.byKey(GameCollectionListScreen.stackKey('g-e-1')));
      await tester.pumpAndSettle();
      Finder tile(String id) =>
          find.byKey(CollectionEntryPicker.tileKey(id), skipOffstage: false);
      expect(tile('e-1'), findsOneWidget);
      expect(tile('e-2'), findsOneWidget);
      // A dialog at the test window's width.
      expect(find.byType(Dialog, skipOffstage: false), findsOneWidget);
      // The relay carries the first user's queue to the pop-up.
      expect(
        find.descendant(
          of: tile('e-1'),
          matching: find.text(couldNotSync),
        ),
        findsOneWidget,
      );

      repo.emitAuthState(
        AuthStateAuthenticated(
          session: testAuthResponse()
              .copyWith(token: null)
              .copyWith
              .user(id: 'u2', username: 'other', email: 'u2@example.com'),
        ),
      );
      await tester.pumpAndSettle();

      // The picker first, so a path that leaves it reports that it survived
      // rather than only that home isn't showing.
      expect(tile('e-1'), findsNothing);
      expect(tile('e-2'), findsNothing);
      // Neither form of the pop-up is open. (`CollectionEntryPicker` holds
      // the picker's keys and is no widget, so a finder of it finds nothing
      // either way.)
      expect(find.byType(Dialog, skipOffstage: false), findsNothing);
      expect(find.byType(BottomSheet, skipOffstage: false), findsNothing);
      expect(find.text(couldNotSync, skipOffstage: false), findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);
    });
  });
}

/// A user-session scope that installs nothing and registers no lease.
class _NoOpUserSessionScope implements UserSessionScope {
  @override
  String? activeUserId;

  @override
  Future<void> activate(String userId) async => activeUserId = userId;

  @override
  Future<void> deactivate() async => activeUserId = null;
}
