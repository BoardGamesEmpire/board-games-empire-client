import 'package:app_shell/app_shell.dart';
import 'package:bge_test_support/domain.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:events/events.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:go_router/go_router.dart';
import 'package:household/household.dart';
import 'package:hydrated_bloc/hydrated_bloc.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:sync_queue/sync_queue.dart';

import '../support/active_server_fakes.dart';
import '../support/navigation.dart';
import '../support/no_later_recoveries.dart';

class _MockAppBootstrapCubit extends MockCubit<AppBootstrapState>
    with NoLaterRecoveries
    implements AppBootstrapCubit {}

class _MockStorage extends Mock implements Storage {}

class _MockQueue extends Mock implements SyncQueueRepository {}

class _MockGameCollectionRepository extends Mock
    implements GameCollectionRepository {}

class _MockHouseholdRepository extends Mock implements HouseholdRepository {}

class _MockEventRepository extends Mock implements EventRepository {}

class _MockDrain extends Mock implements SyncQueueDrain {}

class _MockSharing extends Mock implements CollectionSharingRepository {}

class _MockExcludedGamesSync extends Mock implements ExcludedGamesSync {}

/// A parked add for the game [_title] names.
final _stuckAdd = SyncQueueEntry(
  id: 'q1',
  payload: const AddToCollectionOperation(
    localId: 'gc-1',
    platformGameId: 'pg-1',
    medium: 'Physical',
  ).serialized,
  status: SyncStatus.failed,
  retryCount: SyncQueueEntry.maxRetries,
  createdAt: DateTime.utc(2026, 10),
);

/// A parked event create (#499).
final _stuckEventCreate = SyncQueueEntry(
  id: 'q2',
  payload: const CreateEventOperation(
    localId: 'ev-local',
    draft: EventDraft(title: 'Game night'),
  ).serialized,
  status: SyncStatus.failed,
  retryCount: SyncQueueEntry.maxRetries,
  createdAt: DateTime.utc(2026, 10),
);

/// A parked exclusion of an entry from the household [_householdId] (#493).
final _stuckExclusion = SyncQueueEntry(
  id: 'q3',
  payload: const ExcludeGameOperation(
    householdId: _householdId,
    collectionEntryId: 'gc-1',
  ).serialized,
  status: SyncStatus.failed,
  retryCount: SyncQueueEntry.maxRetries,
  createdAt: DateTime.utc(2026, 10),
);

const _householdId = 'h1';
const _title = 'Brass';
const _noticeCopy = "1 change couldn't be sent to the server.";

/// The #190 shell wiring through the real composition: the home notice and
/// its gate, the route it opens, and a discard reaching the session's
/// repository and its cache's refresher.
///
/// The screen's own behaviour is pinned in `sync_queue`. What only this file
/// can check is that the shell hands it what the session registered.
void main() {
  late _MockAppBootstrapCubit cubit;
  late _MockQueue queue;
  late _MockGameCollectionRepository collection;
  late _MockEventRepository events;
  late _MockHouseholdRepository households;
  late _MockDrain drain;
  late List<SyncQueueEntry> stuck;

  setUp(() {
    cubit = _MockAppBootstrapCubit();
    final storage = _MockStorage();
    when(() => storage.read(any())).thenReturn(null);
    when(() => storage.write(any(), any<dynamic>())).thenAnswer((_) async {});
    when(() => storage.delete(any())).thenAnswer((_) async {});
    HydratedBloc.storage = storage;

    stuck = [_stuckAdd];
    queue = _MockQueue();
    when(() => queue.watchStuckEntries())
        .thenAnswer((_) => Stream.value(stuck));
    // The navigation drawer's status line counts it (#47).
    when(() => queue.watchPendingCount()).thenAnswer((_) => Stream.value(0));
    when(() => queue.getEntry('q1')).thenAnswer((_) async => _stuckAdd);

    collection = _MockGameCollectionRepository();
    when(() => collection.titleOf('gc-1')).thenAnswer((_) async => _title);
    when(() => collection.discardQueuedOp('q1')).thenAnswer((_) async => true);
    // Home's stats card reads it.
    when(collection.watchCollectionListItems)
        .thenAnswer((_) => Stream.value(const []));

    events = _MockEventRepository();
    when(events.watchAttendingEventListItems)
        .thenAnswer((_) => Stream.value(const []));
    drain = _MockDrain();
    when(() => drain.drainAfterChange()).thenAnswer((_) async {});
    households = _MockHouseholdRepository();
    when(households.watchHouseholds).thenAnswer((_) => Stream.value(const []));
  });

  Future<void> pumpHome(
    WidgetTester tester, {
    bool withSession = true,
    bool withDrain = true,
    GameCollectionRefresher? refresher,
    EventRefresher? eventRefresher,
    CollectionSharingRepository? sharing,
    ExcludedGamesSync? excludedGamesSync,
  }) async {
    when(() => cubit.activeServerScope).thenReturn(
      FakeActiveServerScope(
        buildActiveServer(
          FakeAuthRepository(initialSession: testAuthResponse()),
          syncQueueRepository: withSession ? queue : null,
          syncQueueDrain: withSession && withDrain ? drain : null,
          gameCollectionRepository: withSession ? collection : null,
          householdRepository: withSession ? households : null,
          eventRepository: withSession ? events : null,
          gameCollectionRefresher: refresher,
          eventRefresher: eventRefresher,
          collectionSharingRepository: sharing,
          excludedGamesSync: excludedGamesSync,
        ),
      ),
    );
    whenListen(
      cubit,
      const Stream<AppBootstrapState>.empty(),
      initialState: const AppBootstrapReady(),
    );
    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await tester.pumpAndSettle();
  }

  group('the home notice', () {
    testWidgets('shows while something is stuck', (tester) async {
      await pumpHome(tester);

      expect(find.text(_noticeCopy), findsOneWidget);
    });

    testWidgets('shows nothing while nothing is stuck', (tester) async {
      stuck = [];
      await pumpHome(tester);

      expect(find.byKey(StuckSyncOpsNotice.bannerKey), findsNothing);
    });

    testWidgets('is absent without a user session', (tester) async {
      await pumpHome(tester, withSession: false);

      expect(find.byKey(StuckSyncOpsNotice.bannerKey), findsNothing);
    });
  });

  testWidgets('review opens the screen, which lists the stuck op', (
    tester,
  ) async {
    await pumpHome(tester);

    await tester.tap(find.byKey(StuckSyncOpsNotice.reviewKey));
    await tester.pumpAndSettle();

    expect(find.byType(StuckSyncOpsScreen), findsOneWidget);
    expect(find.text('Add $_title to your collection'), findsOneWidget);
  });

  // #47: the drawer's status line counts what couldn't sync, and its
  // Review opens the screen home's notice opens.
  group("the drawer's Review", () {
    // When it runs, once the drawer has gone, is pinned in
    // `navigation_shell_test.dart`.
    testWidgets('closes the drawer and opens the stuck changes', (
      tester,
    ) async {
      await pumpHome(tester);
      await openMenu(tester);
      expect(find.text("1 change couldn't sync"), findsOneWidget);

      await tester.tap(find.byKey(SyncStatusLine.reviewKey));
      await tester.pumpAndSettle();

      expect(find.byKey(MenuDrawer.drawerKey), findsNothing);
      expect(find.byType(StuckSyncOpsScreen), findsOneWidget);
      expect(find.text('Add $_title to your collection'), findsOneWidget);
    });

    testWidgets('on the screen it opens, only closes the drawer', (
      tester,
    ) async {
      await pumpHome(tester);
      await tester.tap(find.byKey(StuckSyncOpsNotice.reviewKey));
      await tester.pumpAndSettle();
      await openMenu(tester);

      await tester.tap(find.byKey(SyncStatusLine.reviewKey));
      await tester.pumpAndSettle();

      expect(find.byKey(MenuDrawer.drawerKey), findsNothing);
      expect(
        find.byType(StuckSyncOpsScreen, skipOffstage: false),
        findsOneWidget,
        reason: 'a second copy would only add a step to Back',
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(HomeScreen), findsOneWidget);
    });
  });

  testWidgets('without a drain registered, the stuck-changes route is not '
      'available', (tester) async {
    await pumpHome(tester, withDrain: false);
    expect(find.byKey(StuckSyncOpsNotice.bannerKey), findsNothing);

    GoRouter.of(tester.element(find.byType(HomeScreen)))
        .go(AppRoutes.stuckChanges);
    await tester.pumpAndSettle();

    expect(find.byType(NotYetAvailableScreen), findsOneWidget);
    expect(find.byType(StuckSyncOpsScreen), findsNothing);
  });

  testWidgets("a retry goes through the session's drain", (tester) async {
    when(() => queue.retry('q1')).thenAnswer((_) async => true);
    await pumpHome(tester);
    await tester.tap(find.byKey(StuckSyncOpsNotice.reviewKey));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(StuckSyncOpsScreen.retryKey('q1')));
    await tester.pumpAndSettle();

    verify(() => drain.drainAfterChange()).called(1);
  });

  testWidgets("a discard undoes through the session's repository and "
      'refreshes the collection with a pass of its own', (tester) async {
    var joins = 0;
    var refreshes = 0;
    await pumpHome(
      tester,
      refresher: GameCollectionRefresher(
        () async => joins++,
        afterChange: () async => refreshes++,
      ),
    );
    await tester.tap(find.byKey(StuckSyncOpsNotice.reviewKey));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(StuckSyncOpsScreen.discardKey('q1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(StuckSyncOpsScreen.discardConfirmKey));
    await tester.pumpAndSettle();

    verify(() => collection.discardQueuedOp('q1')).called(1);
    expect(refreshes, 1);
    expect(joins, 0, reason: 'a pass in flight may have passed the row');
  });

  testWidgets('a stuck event create can be discarded from the stuck changes '
      'screen', (tester) async {
    stuck = [_stuckEventCreate];
    when(() => queue.getEntry('q2')).thenAnswer((_) async => _stuckEventCreate);
    when(() => events.discardQueuedOp('q2')).thenAnswer((_) async => true);
    var refreshes = 0;
    await pumpHome(
      tester,
      eventRefresher: EventRefresher(() async => refreshes++),
    );
    await tester.tap(find.byKey(StuckSyncOpsNotice.reviewKey));
    await tester.pumpAndSettle();
    expect(find.text('Create the event “Game night”'), findsOneWidget);

    await tester.tap(find.byKey(StuckSyncOpsScreen.discardKey('q2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(StuckSyncOpsScreen.discardConfirmKey));
    await tester.pumpAndSettle();

    verify(() => events.discardQueuedOp('q2')).called(1);
    expect(refreshes, 1);
  });

  group('a stuck exclusion (#493)', () {
    late _MockSharing sharing;
    late _MockExcludedGamesSync excludedGames;

    setUp(() {
      sharing = _MockSharing();
      excludedGames = _MockExcludedGamesSync();
      stuck = [_stuckExclusion];
      when(() => queue.getEntry('q3')).thenAnswer((_) async => _stuckExclusion);
      when(() => sharing.discardQueuedOp('q3')).thenAnswer((_) async => true);
      when(() => households.getHousehold(_householdId))
          .thenAnswer((_) async => null);
      when(() => excludedGames.refreshAfterChange(any()))
          .thenAnswer((_) async {});
    });

    Future<void> discard(WidgetTester tester) async {
      await tester.tap(find.byKey(StuckSyncOpsNotice.reviewKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(StuckSyncOpsScreen.discardKey('q3')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(StuckSyncOpsScreen.discardConfirmKey));
      await tester.pumpAndSettle();
    }

    testWidgets("a discard undoes through the session's sharing repository "
        "and refreshes that household's excluded games with a pass of its "
        'own', (tester) async {
      await pumpHome(
        tester,
        sharing: sharing,
        excludedGamesSync: excludedGames,
      );

      await discard(tester);

      verify(() => sharing.discardQueuedOp('q3')).called(1);
      verify(() => excludedGames.refreshAfterChange(_householdId)).called(1);
    });

    testWidgets('a discard without an excluded games sync still discards', (
      tester,
    ) async {
      await pumpHome(tester, sharing: sharing);

      await discard(tester);

      verify(() => sharing.discardQueuedOp('q3')).called(1);
    });
  });
}
