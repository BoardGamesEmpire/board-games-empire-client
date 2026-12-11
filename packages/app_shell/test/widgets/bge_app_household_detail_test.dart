import 'dart:async';

import 'package:app_shell/app_shell.dart';
import 'package:bge_test_support/domain.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:events/events.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:household/household.dart';
import 'package:hydrated_bloc/hydrated_bloc.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart' show BgeLoadingState;

import '../support/active_server_fakes.dart';
import '../support/no_later_recoveries.dart';

class _MockAppBootstrapCubit extends MockCubit<AppBootstrapState>
    with NoLaterRecoveries
    implements AppBootstrapCubit {}

class _MockStorage extends Mock implements Storage {}

class _MockHouseholdRepository extends Mock implements HouseholdRepository {}

class _MockEventRepository extends Mock implements EventRepository {}

class _MockEventRemote extends Mock implements EventRemoteDataSource {}

class _MockMemberRemote extends Mock
    implements HouseholdMemberRemoteDataSource {}

class _MockInviteRemote extends Mock
    implements HouseholdInviteRemoteDataSource {}

class _MockHouseholdRemote extends Mock implements HouseholdRemoteDataSource {}

const _id = 'hh_1';

Household _household(String id, {String name = 'Sunday Crew'}) => Household(
  id: id,
  name: name,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

HouseholdMember _member(
  String userId, {
  String householdId = _id,
  HouseholdRole role = HouseholdRole.householdOwner,
}) => HouseholdMember(
  id: 'm-$householdId-$userId',
  userId: userId,
  householdId: householdId,
  role: role,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

/// [text] in the current user's "Your role" block. Each roster row says its
/// member's role too (#304).
Finder _inYourRole(String text) => find.descendant(
  of: find.byKey(HouseholdDetailScreen.roleKey),
  matching: find.text(text),
);

/// Exercises `_buildHouseholdDetailRoute` (#270) through the real
/// composition, which is the half `household_detail_route_test.dart` cannot
/// reach: that file pins the *route table* against injected builders, this
/// one pins the **builder's own guard** and the list → detail path a user
/// actually walks.
///
/// The guard is [HouseholdRepository] **alone**, matching the list's (#269) and
/// deliberately not the create route's: the detail screen reads the local cache
/// and never calls the server to show itself, so a container without a
/// `HouseholdRemoteDataSource` must still reach it. The member actions it
/// offers (#480) do call the server, and are left out where the member client
/// is not registered.
void main() {
  late _MockAppBootstrapCubit cubit;
  late Storage storage;

  setUp(() {
    cubit = _MockAppBootstrapCubit();
    storage = _MockStorage();
    when(() => storage.read(any())).thenReturn(null);
    when(() => storage.write(any(), any<dynamic>())).thenAnswer((_) async {});
    when(() => storage.delete(any())).thenAnswer((_) async {});
    HydratedBloc.storage = storage;
  });

  /// Pumps the app at home with a household cache holding one household.
  /// [withRepository] false is the signed-out native state and web until its
  /// user tier lands (#137).
  ///
  /// [laterCache] carries what the cache says after that first answer, to
  /// every subscriber — for a household that disappears under an open
  /// screen.
  Future<void> pumpHome(
    WidgetTester tester, {
    bool withRepository = true,
    Stream<List<Household>>? laterCache,
    List<Household>? households,
    Map<String, List<HouseholdMember>> rosters = const {},
    HouseholdMemberRemoteDataSource? memberRemote,
    HouseholdRefresher? refresher,
    HouseholdHydrationStatus? status,
    EventRepository? eventRepository,
    HouseholdEventsSync? eventsSync,
    HouseholdDepartures? departures,
    HouseholdInviteRemoteDataSource? inviteRemote,
    HouseholdRemoteDataSource? householdRemote,
    HouseholdRestorer? restorer,
    Future<void> Function()? onCacheWrite,
  }) async {
    final repository = _MockHouseholdRepository();
    when(repository.watchHouseholds).thenAnswer((_) async* {
      yield households ?? [_household(_id)];
      if (laterCache != null) yield* laterCache;
    });
    // A household without a roster of its own has the viewer as its owner.
    List<HouseholdMember> rosterOf(String id) =>
        rosters[id] ?? [_member('u-me', householdId: id)];
    when(() => repository.watchMembers(any())).thenAnswer(
      (invocation) => Stream<List<HouseholdMember>>.value(
        rosterOf(invocation.positionalArguments.first as String),
      ),
    );
    when(() => repository.removeCachedMember(any(), any())).thenAnswer(
      (_) async => onCacheWrite?.call(),
    );
    when(() => repository.getCurrentUserMember(any())).thenAnswer(
      (invocation) async =>
          rosterOf(invocation.positionalArguments.first as String)
              .firstWhere((member) => member.userId == 'u-me'),
    );

    when(() => cubit.activeServerScope).thenReturn(
      FakeActiveServerScope(
        buildActiveServer(
          FakeAuthRepository(initialSession: testAuthResponse()),
          // The detail route must not need a household remote: only the
          // settings screen's Delete passes one. A member client is
          // optional, and only the member-menu and Leave tests pass one.
          householdRepository: withRepository ? repository : null,
          householdRemoteDataSource: householdRemote,
          householdMemberRemoteDataSource: memberRemote,
          householdRefresher: refresher,
          householdDepartures: departures,
          householdRestorer: restorer,
          householdInviteRemoteDataSource: inviteRemote,
          householdHydrationStatus: status,
          eventRepository: eventRepository,
          householdEventsSync: eventsSync,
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

  /// Walks the real path: menu → list → tap the row.
  Future<void> openDetailFromTheList(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(MenuDrawer.entryKey('households')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(HouseholdListScreen.rowKey(_id)));
    await tester.pumpAndSettle();
  }

  /// Removes [userId] through their menu, and confirms.
  Future<void> removeThroughTheMenu(WidgetTester tester, String userId) async {
    await tester.tap(
      find.byKey(HouseholdDetailScreen.memberActionsKey(userId)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(HouseholdDetailScreen.removeKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(HouseholdDetailScreen.removeConfirmKey));
    await tester.pumpAndSettle();
  }

  group('BgeApp household detail wiring (#270)', () {
    testWidgets('a list row opens the real detail screen', (tester) async {
      await pumpHome(tester);

      await openDetailFromTheList(tester);

      expect(find.byType(HouseholdDetailScreen), findsOneWidget);
      expect(find.byType(HouseholdListScreen), findsNothing);
    });

    testWidgets('the detail screen renders the household it was opened for', (
      tester,
    ) async {
      await pumpHome(tester);

      await openDetailFromTheList(tester);

      expect(find.text('Sunday Crew'), findsOneWidget);
      expect(find.text('1 member'), findsOneWidget);
      expect(_inYourRole('Owner'), findsOneWidget);
    });

    testWidgets('back from the detail screen lands on the list', (
      tester,
    ) async {
      // The row pushes rather than replaces, so the list is still beneath.
      await pumpHome(tester);
      await openDetailFromTheList(tester);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(HouseholdListScreen), findsOneWidget);
    });

    testWidgets('the not-found way back returns to the list, with home still '
        'beneath it (#308)', (tester) async {
      // Purge (#268) can delete a household under an open detail screen,
      // which is how the ordinary drawer path reaches not-found. That
      // surface's button used to `go` to the list, replacing the whole stack
      // with it: no back button, no drawer, and on desktop no way out.
      final cache = StreamController<List<Household>>.broadcast();
      addTearDown(cache.close);
      await pumpHome(tester, laterCache: cache.stream);
      await openDetailFromTheList(tester);
      expect(find.text('Sunday Crew'), findsOneWidget);

      cache.add(const []);
      await tester.pumpAndSettle();
      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);

      await tester.tap(find.byKey(HouseholdDetailScreen.notFoundBackKey));
      await tester.pumpAndSettle();

      expect(find.byType(HouseholdListScreen), findsOneWidget);
      expect(find.byType(HouseholdDetailScreen), findsNothing);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(HomeScreen), findsOneWidget);
    });

    testWidgets('reaches the detail screen with no HouseholdRemoteDataSource '
        '— it never calls the server to show itself (#269)', (tester) async {
      // No test in this file registers a HouseholdRemoteDataSource.
      // Reinstating that requirement in the detail guard would fail here and
      // nowhere else.
      await pumpHome(tester);

      await openDetailFromTheList(tester);

      expect(find.byType(HouseholdDetailScreen), findsOneWidget);
    });

    testWidgets('going from one household straight to another shows the '
        'second (#466)', (tester) async {
      // go_router keeps the page when only the id parameter changes, so the
      // screen is rebuilt in place. A bloc created for the first id would
      // go on showing it under the second id's path.
      await pumpHome(
        tester,
        households: [
          _household('hh_a', name: 'Alpha Crew'),
          _household('hh_b', name: 'Beta Crew'),
        ],
        rosters: {
          'hh_b': [
            _member('u-owner', householdId: 'hh_b'),
            _member(
              'u-me',
              householdId: 'hh_b',
              role: HouseholdRole.householdMember,
            ),
          ],
        },
      );
      final router =
          tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
                as GoRouter
            ..go(AppRoutes.householdDetailOf('hh_a'));
      await tester.pumpAndSettle();
      expect(find.text('Alpha Crew'), findsOneWidget);
      expect(find.text('1 member'), findsOneWidget);
      expect(_inYourRole('Owner'), findsOneWidget);

      router.go(AppRoutes.householdDetailOf('hh_b'));
      await tester.pumpAndSettle();

      expect(find.text('Beta Crew'), findsOneWidget);
      expect(find.text('Alpha Crew'), findsNothing);
      expect(find.text('2 members'), findsOneWidget);
      expect(_inYourRole('Member'), findsOneWidget);
      expect(_inYourRole('Owner'), findsNothing);
    });

    testWidgets('an owner sees member menus when the server has a member '
        'client (#480)', (tester) async {
      await pumpHome(
        tester,
        memberRemote: _MockMemberRemote(),
        refresher: HouseholdRefresher(() async {}),
        rosters: {
          _id: [
            _member('u-me'),
            _member('u-guest', role: HouseholdRole.householdGuest),
          ],
        },
      );

      await openDetailFromTheList(tester);

      // Another member's row has the menu; the viewer's own never does.
      expect(
        find.byKey(HouseholdDetailScreen.memberActionsKey('u-guest')),
        findsOneWidget,
      );
      expect(
        find.byKey(HouseholdDetailScreen.memberActionsKey('u-me')),
        findsNothing,
      );
    });

    testWidgets('a removal through the menu is sent to the server, and the '
        'households are read again (#480, #122)', (tester) async {
      final memberRemote = _MockMemberRemote();
      final guest = _member('u-guest', role: HouseholdRole.householdGuest);
      when(() => memberRemote.remove(any(), any()))
          .thenAnswer((_) async => guest);
      var refreshes = 0;
      await pumpHome(
        tester,
        memberRemote: memberRemote,
        refresher: HouseholdRefresher(() async => refreshes++),
        rosters: {
          _id: [_member('u-me'), guest],
        },
      );
      await openDetailFromTheList(tester);

      await removeThroughTheMenu(tester, 'u-guest');

      verify(() => memberRemote.remove(_id, guest.id)).called(1);
      expect(refreshes, 1);
    });

    testWidgets('a removal marks the households stale and runs a pass that '
        'starts after any in flight (#480, #122)', (tester) async {
      // A pass in flight may have read the roster before the removal, so
      // `refreshAfterMembershipChange` waits it out and runs another. It
      // marks the set stale through the hydration status, which the route
      // has to hand it.
      final memberRemote = _MockMemberRemote();
      final guest = _member('u-guest', role: HouseholdRole.householdGuest);
      when(() => memberRemote.remove(any(), any()))
          .thenAnswer((_) async => guest);
      var refreshes = 0;
      var afterChanges = 0;
      final status = HouseholdHydrationStatus()
        ..started()
        ..finished(HydrateOutcome.complete);
      addTearDown(status.close);
      await pumpHome(
        tester,
        memberRemote: memberRemote,
        refresher: HouseholdRefresher(
          () async => refreshes++,
          afterChange: () async => afterChanges++,
        ),
        status: status,
        rosters: {
          _id: [_member('u-me'), guest],
        },
      );
      await openDetailFromTheList(tester);
      expect(status.sinceRefresh, isNotNull);

      await removeThroughTheMenu(tester, 'u-guest');

      verify(() => memberRemote.remove(_id, guest.id)).called(1);
      expect(afterChanges, 1);
      expect(refreshes, 0);
      expect(status.sinceRefresh, isNull);
    });

    testWidgets('no member client, no member menus (#480)', (tester) async {
      await pumpHome(
        tester,
        rosters: {
          _id: [
            _member('u-me'),
            _member('u-guest', role: HouseholdRole.householdGuest),
          ],
        },
      );

      await openDetailFromTheList(tester);

      // The roster still lists them; only the way to act on them is gone.
      expect(
        find.byKey(HouseholdDetailScreen.memberKey('u-guest')),
        findsOneWidget,
      );
      expect(
        find.byKey(HouseholdDetailScreen.memberActionsKey('u-guest')),
        findsNothing,
      );
    });

    testWidgets('falls back to NotYetAvailable when the per-user repository '
        'is absent (#135)', (tester) async {
      await pumpHome(tester, withRepository: false);

      // The drawer entry is gated too, so navigate the route directly, as
      // a consumed deep link will (#243).
      (tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
              as GoRouter)
          .go(AppRoutes.householdDetailOf(_id));
      await tester.pumpAndSettle();

      expect(find.byType(NotYetAvailableScreen), findsOneWidget);
      expect(find.byType(HouseholdDetailScreen), findsNothing);
    });
  });

  group('BgeApp household settings (#1272)', () {
    late _MockMemberRemote memberRemote;
    late HouseholdDepartures departures;
    late StreamController<List<Household>> cache;
    late int refreshes;

    /// The viewer is a member of [_id], beside its owner, so Leave is
    /// offered and enabled.
    final rosters = {
      _id: [
        _member('u-owner'),
        _member('u-me', role: HouseholdRole.householdMember),
      ],
    };

    setUp(() {
      memberRemote = _MockMemberRemote();
      departures = HouseholdDepartures();
      addTearDown(departures.dispose);
      cache = StreamController<List<Household>>.broadcast();
      addTearDown(cache.close);
      refreshes = 0;
      // The server's yes: the viewer's own member row, which the cache
      // write then takes out, and with it the household.
      when(() => memberRemote.leave(_id)).thenAnswer(
        (_) async => _member('u-me', role: HouseholdRole.householdMember),
      );
    });

    Future<void> pumpWithSettings(WidgetTester tester) => pumpHome(
      tester,
      rosters: rosters,
      laterCache: cache.stream,
      memberRemote: memberRemote,
      refresher: HouseholdRefresher(() async => refreshes++),
      departures: departures,
      // The cache write drops the household from every read, which is what
      // would draw the not-found page on both screens if they weren't held.
      onCacheWrite: () async => cache.add(const []),
    );

    GoRouter routerOf(WidgetTester tester) =>
        tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
            as GoRouter;

    /// Leaves through the settings screen's Danger zone, then pumps frame
    /// by frame through both exits, checking that no frame draws either
    /// screen's not-found page, before settling.
    Future<void> leaveAndWatchTheExit(WidgetTester tester) async {
      final leave = find.byKey(HouseholdSettingsScreen.leaveKey);
      await tester.ensureVisible(leave);
      await tester.pumpAndSettle();
      await tester.tap(leave);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(HouseholdSettingsScreen.leaveConfirmKey));

      final notFound = find.byKey(
        HouseholdDetailScreen.notFoundKey,
        skipOffstage: false,
      );
      for (var frame = 0; frame < 90; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(notFound, findsNothing, reason: 'frame $frame');
      }
      await tester.pumpAndSettle();
      expect(notFound, findsNothing);
    }

    /// Both screens went, and the list is what shows.
    void expectOnTheListWithBothGone() {
      verify(() => memberRemote.leave(_id)).called(1);
      expect(
        find.byType(HouseholdSettingsScreen, skipOffstage: false),
        findsNothing,
      );
      expect(
        find.byType(HouseholdDetailScreen, skipOffstage: false),
        findsNothing,
      );
      expect(find.byType(HouseholdListScreen), findsOneWidget);
      // The list has the cache write too: the household is off it.
      expect(find.byKey(HouseholdListScreen.rowKey(_id)), findsNothing);
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text('You left Sunday Crew.'),
        ),
        findsOneWidget,
      );
      expect(refreshes, 1);
      // Nothing stays held for the next time the household is opened.
      expect(departures.isHeld(_id), isFalse);
      expect(departures.hasDeparted(_id), isFalse);
    }

    testWidgets('the settings button opens the settings screen above the '
        'household', (tester) async {
      await pumpWithSettings(tester);
      await openDetailFromTheList(tester);

      await tester.tap(find.byKey(HouseholdDetailScreen.settingsKey));
      await tester.pumpAndSettle();

      expect(find.byType(HouseholdSettingsScreen), findsOneWidget);
      expect(routerOf(tester).state.uri.path, '/household/$_id/settings');
      expect(
        find.byType(HouseholdDetailScreen, skipOffstage: false),
        findsOneWidget,
      );

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(HouseholdSettingsScreen), findsNothing);
      expect(find.byType(HouseholdDetailScreen), findsOneWidget);
    });

    testWidgets('Leave from settings lands on the list, with settings and '
        'household both gone', (tester) async {
      await pumpWithSettings(tester);
      await openDetailFromTheList(tester);
      await tester.tap(find.byKey(HouseholdDetailScreen.settingsKey));
      await tester.pumpAndSettle();
      expect(find.byType(HouseholdSettingsScreen), findsOneWidget);

      await leaveAndWatchTheExit(tester);

      expectOnTheListWithBothGone();
      expect(routerOf(tester).state.uri.path, AppRoutes.household);
    });

    testWidgets('Leave from a cold go to settings lands on the list, with '
        'settings and household both gone', (tester) async {
      // A deep link or a web reload: go_router builds the list and the
      // household beneath the settings screen, and the household's page
      // takes both away as it does when they were pushed.
      await pumpWithSettings(tester);
      routerOf(tester).go(AppRoutes.householdSettingsOf(_id));
      await tester.pumpAndSettle();
      expect(find.byType(HouseholdSettingsScreen), findsOneWidget);
      expect(
        find.byType(HouseholdDetailScreen, skipOffstage: false),
        findsOneWidget,
      );

      await leaveAndWatchTheExit(tester);

      expectOnTheListWithBothGone();
      expect(routerOf(tester).state.uri.path, AppRoutes.household);
    });

    testWidgets('the not-found way back from settings returns to the list, '
        'with the household screen gone and home still beneath', (
      tester,
    ) async {
      // The household screen beneath reads the same cache, so it would only
      // show the not-found page again: the button that says it goes back to
      // the households takes both away.
      await pumpHome(tester, laterCache: cache.stream);
      await openDetailFromTheList(tester);
      await tester.tap(find.byKey(HouseholdDetailScreen.settingsKey));
      await tester.pumpAndSettle();
      expect(find.byType(HouseholdSettingsScreen), findsOneWidget);

      cache.add(const []);
      await tester.pumpAndSettle();
      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);

      await tester.tap(find.byKey(HouseholdDetailScreen.notFoundBackKey));
      await tester.pumpAndSettle();

      expect(
        find.byType(HouseholdSettingsScreen, skipOffstage: false),
        findsNothing,
      );
      expect(
        find.byType(HouseholdDetailScreen, skipOffstage: false),
        findsNothing,
      );
      expect(find.byType(HouseholdListScreen), findsOneWidget);
      expect(routerOf(tester).state.uri.path, AppRoutes.household);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(HomeScreen), findsOneWidget);
    });

    testWidgets('the not-found way back from a cold go to settings returns to '
        'the list', (tester) async {
      await pumpHome(tester);
      routerOf(tester).go(AppRoutes.householdSettingsOf('missing'));
      await tester.pumpAndSettle();
      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);

      await tester.tap(find.byKey(HouseholdDetailScreen.notFoundBackKey));
      await tester.pumpAndSettle();

      expect(
        find.byType(HouseholdDetailScreen, skipOffstage: false),
        findsNothing,
      );
      expect(find.byType(HouseholdListScreen), findsOneWidget);
      expect(routerOf(tester).state.uri.path, AppRoutes.household);
    });

    testWidgets('a cold go to settings with an empty cache shows its '
        'loading page, then the settings once the hydrate lands the '
        'household', (tester) async {
      // A deep link or a web reload before the first pass has filled the
      // cache, as Edit's cold-cache case (#572).
      final status = HouseholdHydrationStatus()..started();
      addTearDown(status.close);
      await pumpHome(
        tester,
        households: const [],
        rosters: rosters,
        laterCache: cache.stream,
        memberRemote: memberRemote,
        refresher: HouseholdRefresher(() async => refreshes++),
        departures: departures,
        status: status,
      );
      routerOf(tester).go(AppRoutes.householdSettingsOf(_id));
      // A spinner never settles, so the route's transition is pumped by
      // time.
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      final settings = find.byType(HouseholdSettingsScreen);
      expect(settings, findsOneWidget);
      expect(
        find.descendant(of: settings, matching: find.byType(BgeLoadingState)),
        findsOneWidget,
      );
      expect(
        find.byKey(HouseholdDetailScreen.notFoundKey, skipOffstage: false),
        findsNothing,
      );
      expect(find.byKey(HouseholdSettingsScreen.leaveKey), findsNothing);

      cache.add([_household(_id)]);
      status.finished(HydrateOutcome.complete);
      await tester.pumpAndSettle();

      expect(settings, findsOneWidget);
      expect(
        find.descendant(of: settings, matching: find.byType(BgeLoadingState)),
        findsNothing,
      );
      expect(
        find.byKey(HouseholdSettingsScreen.dangerZoneKey),
        findsOneWidget,
      );
      expect(find.byKey(HouseholdSettingsScreen.leaveKey), findsOneWidget);
      expect(
        find.byType(HouseholdDetailScreen, skipOffstage: false),
        findsOneWidget,
      );
    });

    testWidgets('Delete from settings lands on the list, then Undo brings '
        'the household back after the refresh', (tester) async {
      final householdRemote = _MockHouseholdRemote();
      when(() => householdRemote.deleteHousehold(_id)).thenAnswer(
        (_) async =>
            HouseholdDeletion(restorableUntil: DateTime.utc(2027, 1, 8)),
      );
      when(
        () => householdRemote.restoreHousehold(_id),
      ).thenAnswer((_) async {});
      // The session's restorer, as the hydrate installer registers it. Its
      // refresh reads the household back, as the hydrate does after a
      // restore (#413).
      final restorer = HouseholdRestorer(
        remote: householdRemote,
        onChanged: () async => cache.add([_household(_id)]),
        sessionIsLive: () => true,
      );
      // The viewer owns the household, alone, so Delete is offered.
      await pumpHome(
        tester,
        laterCache: cache.stream,
        memberRemote: memberRemote,
        householdRemote: householdRemote,
        restorer: restorer,
        refresher: HouseholdRefresher(() async => refreshes++),
        departures: departures,
        onCacheWrite: () async => cache.add(const []),
      );
      await openDetailFromTheList(tester);
      await tester.tap(find.byKey(HouseholdDetailScreen.settingsKey));
      await tester.pumpAndSettle();

      final delete = find.byKey(HouseholdSettingsScreen.deleteKey);
      await tester.ensureVisible(delete);
      await tester.pumpAndSettle();
      await tester.tap(delete);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(HouseholdSettingsScreen.deleteConfirmKey));
      final notFound = find.byKey(
        HouseholdDetailScreen.notFoundKey,
        skipOffstage: false,
      );
      for (var frame = 0; frame < 90; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(notFound, findsNothing, reason: 'frame $frame');
      }
      await tester.pumpAndSettle();

      verify(() => householdRemote.deleteHousehold(_id)).called(1);
      expect(
        find.byType(HouseholdSettingsScreen, skipOffstage: false),
        findsNothing,
      );
      expect(
        find.byType(HouseholdDetailScreen, skipOffstage: false),
        findsNothing,
      );
      expect(find.byType(HouseholdListScreen), findsOneWidget);
      expect(routerOf(tester).state.uri.path, AppRoutes.household);
      expect(find.byKey(HouseholdListScreen.rowKey(_id)), findsNothing);
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text('Deleted Sunday Crew.'),
        ),
        findsOneWidget,
      );
      expect(refreshes, 1);
      expect(departures.isHeld(_id), isFalse);
      expect(departures.hasDeparted(_id), isFalse);

      await tester.tap(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.byKey(HouseholdSettingsScreen.undoKey),
        ),
      );
      await tester.pumpAndSettle();

      verify(() => householdRemote.restoreHousehold(_id)).called(1);
      expect(find.byKey(HouseholdListScreen.rowKey(_id)), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text('Sunday Crew is back.'),
        ),
        findsOneWidget,
      );
    });

    testWidgets("the settings button's badge counts through the "
        "composition's invite client", (tester) async {
      final inviteRemote = _MockInviteRemote();
      when(
        () => inviteRemote.fetchHouseholdInvites(
          any(),
          status: any(named: 'status'),
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer(
        (_) async => const PaginatedResult<HouseholdInvite>(
          items: [],
          meta: PaginationMeta(
            page: 1,
            limit: 1,
            total: 2,
            totalPages: 2,
            hasMore: true,
          ),
        ),
      );
      // The viewer owns it, so the count is read.
      await pumpHome(tester, inviteRemote: inviteRemote);

      await openDetailFromTheList(tester);

      verify(
        () => inviteRemote.fetchHouseholdInvites(
          _id,
          status: HouseholdInviteStatus.awaitingApproval,
          page: any(named: 'page'),
          limit: 1,
        ),
      ).called(greaterThanOrEqualTo(1));
      expect(
        find.byTooltip('Household settings, 2 awaiting approval'),
        findsOneWidget,
      );
    });

    testWidgets('without the session departures there is no Leave: nothing '
        'could take the household away with the settings screen', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rosters: rosters,
        memberRemote: memberRemote,
        refresher: HouseholdRefresher(() async {}),
      );
      routerOf(tester).go(AppRoutes.householdSettingsOf(_id));
      await tester.pumpAndSettle();

      expect(find.byType(HouseholdSettingsScreen), findsOneWidget);
      expect(find.byKey(HouseholdSettingsScreen.leaveKey), findsNothing);
    });

    testWidgets('falls back to NotYetAvailable when the per-user repository '
        'is absent', (tester) async {
      await pumpHome(tester, withRepository: false);

      routerOf(tester).go(AppRoutes.householdSettingsOf(_id));
      await tester.pumpAndSettle();

      expect(find.byType(NotYetAvailableScreen), findsOneWidget);
      expect(find.byType(HouseholdSettingsScreen), findsNothing);
    });
  });

  group('BgeApp recently deleted (#461)', () {
    late _MockHouseholdRemote householdRemote;
    late HouseholdRestorer restorer;

    setUp(() {
      householdRemote = _MockHouseholdRemote();
      when(
        () => householdRemote.fetchRestorableHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer(
        (_) async => PaginatedResult(
          items: [
            RestorableHousehold(
              household: (
                household: _household('hh_gone', name: 'Old Crew'),
                members: [_member('u-me', householdId: 'hh_gone')],
              ),
              restorableUntil: null,
            ),
          ],
          meta: const PaginationMeta(
            page: 1,
            limit: 25,
            total: 1,
            totalPages: 1,
            hasMore: false,
          ),
        ),
      );
      restorer = HouseholdRestorer(
        remote: householdRemote,
        onChanged: () async {},
        sessionIsLive: () => true,
      );
    });

    Future<void> openTheList(WidgetTester tester) async {
      await tester.tap(find.byIcon(Icons.menu));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(MenuDrawer.entryKey('households')));
      await tester.pumpAndSettle();
    }

    testWidgets("the list's Recently deleted row opens the page, which reads "
        'the server', (tester) async {
      await pumpHome(
        tester,
        householdRemote: householdRemote,
        restorer: restorer,
      );
      await openTheList(tester);

      final row = find.byKey(HouseholdListScreen.recentlyDeletedKey);
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();

      expect(find.byType(RecentlyDeletedScreen), findsOneWidget);
      expect(
        GoRouter.of(
          tester.element(find.byType(RecentlyDeletedScreen)),
        ).state.uri.path,
        AppRoutes.householdRecentlyDeleted,
      );
      // The first page, which the default page is.
      verify(
        () => householdRemote.fetchRestorableHouseholds(
          limit: any(named: 'limit'),
        ),
      ).called(1);
      expect(find.text('Old Crew'), findsOneWidget);

      // Back is a pop to the list.
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(HouseholdListScreen), findsOneWidget);
      expect(find.byType(RecentlyDeletedScreen), findsNothing);
    });

    testWidgets("without the session's restorer there is no row, and the "
        'route falls back to NotYetAvailable', (tester) async {
      await pumpHome(tester, householdRemote: householdRemote);
      await openTheList(tester);

      expect(find.byType(HouseholdListScreen), findsOneWidget);
      expect(
        find.byKey(HouseholdListScreen.recentlyDeletedKey),
        findsNothing,
      );

      GoRouter.of(
        tester.element(find.byType(HouseholdListScreen)),
      ).go(AppRoutes.householdRecentlyDeleted);
      await tester.pumpAndSettle();

      expect(find.byType(NotYetAvailableScreen), findsOneWidget);
      expect(find.byType(RecentlyDeletedScreen), findsNothing);
    });

    testWidgets('without the household client there is no row either', (
      tester,
    ) async {
      await pumpHome(tester, restorer: restorer);
      await openTheList(tester);

      expect(find.byType(HouseholdListScreen), findsOneWidget);
      expect(
        find.byKey(HouseholdListScreen.recentlyDeletedKey),
        findsNothing,
      );
    });
  });

  group('BgeApp household events (#503)', () {
    final upcoming = EventListItem(
      event: Event(
        id: 'e-1',
        title: 'Game night',
        createdById: 'u-me',
        householdId: _id,
        type: EventType.casualGathering,
        reach: Reach.friends,
        status: EventStatus.planning,
        schedulingMode: EventSchedulingMode.fixed,
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
      ),
      occurrences: [
        EventOccurrence(
          id: 'o-1',
          eventId: 'e-1',
          startDate: DateTime.utc(2099, 1, 1, 18),
          status: OccurrenceStatus.confirmed,
          sortOrder: 0,
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
      ],
    );

    late _MockEventRepository events;
    late _MockEventRemote remote;
    late HouseholdEventsSync sync;

    setUpAll(() => registerFallbackValue(EventAccessSource.household));

    setUp(() {
      events = _MockEventRepository();
      when(() => events.watchHouseholdEventListItems(_id))
          .thenAnswer((_) => Stream.value([upcoming]));
      // Home sits beneath the detail and lists the user's own events.
      when(events.watchAttendingEventListItems)
          .thenAnswer((_) => Stream.value(const <EventListItem>[]));
      when(() => events.watchEvent(any()))
          .thenAnswer((_) => Stream<EventDetail?>.value(null));
      when(() => events.purgeableHouseholdEvents(any()))
          .thenAnswer((_) async => <String, int>{});
      when(() => events.cacheEvents(any(), source: any(named: 'source')))
          .thenAnswer((_) async {});
      when(
        () => events.purgeHouseholdEventsAbsentFrom(
          any(),
          any(),
          purgeable: any(named: 'purgeable'),
        ),
      ).thenAnswer((_) async => <String>{});
      remote = _MockEventRemote();
      when(
        () => remote.fetchHouseholdEvents(
          any(),
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer(
        (_) async => const PaginatedResult<EventSnapshot>(
          items: [],
          meta: PaginationMeta(
            page: 1,
            limit: 50,
            total: 0,
            totalPages: 1,
            hasMore: false,
          ),
        ),
      );
      sync = HouseholdEventsSync(
        hydrator: HouseholdEventsHydrator(repository: events, remote: remote),
        userId: 'u-me',
      );
    });

    tearDown(() => sync.close());

    testWidgets('the household screen shows its events and reads them on '
        'open', (tester) async {
      await pumpHome(tester, eventRepository: events, eventsSync: sync);

      await openDetailFromTheList(tester);

      expect(
        find.byKey(HouseholdDetailScreen.eventsHeadingKey),
        findsOneWidget,
      );
      expect(find.byKey(HouseholdEventsSection.rowKey('e-1')), findsOneWidget);
      verify(
        () => remote.fetchHouseholdEvents(
          _id,
          limit: any(named: 'limit'),
        ),
      ).called(1);
    });

    testWidgets('tapping a household event opens its detail', (tester) async {
      await pumpHome(tester, eventRepository: events, eventsSync: sync);
      await openDetailFromTheList(tester);

      await tester.tap(find.byKey(HouseholdEventsSection.rowKey('e-1')));
      await tester.pumpAndSettle();

      final router =
          tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
              as GoRouter;
      expect(
        router.routerDelegate.currentConfiguration.last.matchedLocation,
        AppRoutes.eventDetailOf('e-1'),
      );
    });

    testWidgets('no event cache, no section', (tester) async {
      await pumpHome(tester);

      await openDetailFromTheList(tester);

      expect(find.byType(HouseholdDetailScreen), findsOneWidget);
      expect(find.byKey(HouseholdDetailScreen.eventsHeadingKey), findsNothing);
    });
  });
}
