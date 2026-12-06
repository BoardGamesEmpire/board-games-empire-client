import 'dart:async';

import 'package:app_shell/app_shell.dart';
import 'package:bge_test_support/domain.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:friends/friends.dart';
import 'package:go_router/go_router.dart';
import 'package:hydrated_bloc/hydrated_bloc.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

import '../support/active_server_fakes.dart';
import '../support/fake_browser_history.dart';
import '../support/no_later_recoveries.dart';

class _MockAppBootstrapCubit extends MockCubit<AppBootstrapState>
    with NoLaterRecoveries
    implements AppBootstrapCubit {}

class _MockStorage extends Mock implements Storage {}

class _MockHouseholdRepository extends Mock implements HouseholdRepository {}

class _MockInviteRemote extends Mock
    implements HouseholdInviteRemoteDataSource {}

class _MockPartyInviteRemote extends Mock
    implements PartyInviteRemoteDataSource {}

class _MockFriendshipRemote extends Mock
    implements FriendshipRemoteDataSource {}

class _MockUserRemote extends Mock implements UserRemoteDataSource {}

const _me = UserSummary(id: 'u1', username: 'me');
const _ana = UserSummary(
  id: 'u_ana',
  username: 'ana',
  displayName: 'Ana Silva',
);

/// #1213 through the real composition: the drawer entry and its gate, the
/// route and its fallback, and the tab the location names. #1212: Find
/// people, opened from Friends over the same store.
void main() {
  late _MockAppBootstrapCubit cubit;
  late _MockFriendshipRemote remote;
  late FriendshipStore store;
  late _MockUserRemote users;

  setUp(() {
    cubit = _MockAppBootstrapCubit();
    users = _MockUserRemote();
    when(
      () => users.searchUsers(
        any(),
        page: any(named: 'page'),
        limit: any(named: 'limit'),
      ),
    ).thenAnswer(
      (_) async => const PaginatedResult(
        items: [_ana],
        meta: PaginationMeta(
          page: 1,
          limit: UserRemoteDataSource.maxSearchPageSize,
          total: 1,
          totalPages: 1,
          hasMore: false,
        ),
      ),
    );
    remote = _MockFriendshipRemote();
    when(
      () => remote.fetchFriendships(
        page: any(named: 'page'),
        limit: any(named: 'limit'),
      ),
    ).thenAnswer(
      (_) async => const PaginatedResult(
        items: <Friendship>[],
        meta: PaginationMeta(
          page: 1,
          limit: 100,
          total: 0,
          totalPages: 1,
          hasMore: false,
        ),
      ),
    );
    store = FriendshipStore(remote: remote, userId: 'u1');
    addTearDown(store.dispose);

    final storage = _MockStorage();
    when(() => storage.read(any())).thenReturn(null);
    when(() => storage.write(any(), any<dynamic>())).thenAnswer((_) async {});
    when(() => storage.delete(any())).thenAnswer((_) async {});
    HydratedBloc.storage = storage;
  });

  GoRouter routerOf(WidgetTester tester) =>
      tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
          as GoRouter;

  /// Pumps home in a session with a household repository, both invite
  /// clients, so the menu shows Invites as a live session's does,
  /// the friendship store unless not [withFriends], and the user search
  /// unless not [withUsers].
  Future<GoRouter> pumpApp(
    WidgetTester tester, {
    bool withFriends = true,
    bool withUsers = true,
  }) async {
    final households = _MockHouseholdRepository();
    when(households.watchHouseholds).thenAnswer((_) => Stream.value([]));
    final invites = _MockInviteRemote();

    final server = buildActiveServer(
      FakeAuthRepository(initialSession: testAuthResponse()),
      householdRepository: households,
      householdInviteRemoteDataSource: invites,
      partyInviteRemoteDataSource: _MockPartyInviteRemote(),
      friendshipStore: withFriends ? store : null,
      userRemoteDataSource: withUsers ? users : null,
    );
    when(() => cubit.activeServerScope)
        .thenReturn(FakeActiveServerScope(server));
    whenListen(
      cubit,
      const Stream<AppBootstrapState>.empty(),
      initialState: const AppBootstrapReady(),
    );
    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await tester.pumpAndSettle();
    return routerOf(tester);
  }

  Future<void> openDrawer(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();
  }

  Finder entry(String id) => find.byKey(MenuDrawer.entryKey(id));

  Finder tab(FriendsTab tab) => find.byKey(FriendsScreen.tabKey(tab));

  void expectSelected(WidgetTester tester, FriendsTab selected) {
    for (final each in FriendsTab.values) {
      expect(
        tester.getSemantics(tab(each)),
        isSemantics(isSelected: each == selected, hasSelectedState: true),
        reason: '${each.name} tab',
      );
    }
  }

  group('the drawer entry', () {
    testWidgets('shows right after Households while the session has a '
        'friendship store, and opens Friends', (tester) async {
      await pumpApp(tester);
      await openDrawer(tester);

      expect(entry('friends'), findsOneWidget);
      expect(
        find.descendant(of: entry('friends'), matching: find.text('Friends')),
        findsOneWidget,
      );
      final households = tester.getTopLeft(entry('households')).dy;
      final friends = tester.getTopLeft(entry('friends')).dy;
      final invites = tester.getTopLeft(entry('invites')).dy;
      expect(households, lessThan(friends));
      expect(friends, lessThan(invites));

      await tester.tap(entry('friends'));
      await tester.pumpAndSettle();

      expect(find.byType(FriendsScreen), findsOneWidget);
      expect(routerOf(tester).state.uri.toString(), AppRoutes.friends);
      expectSelected(tester, FriendsTab.friends);
    });

    testWidgets('is hidden without one', (tester) async {
      await pumpApp(tester, withFriends: false);
      await openDrawer(tester);

      expect(entry('friends'), findsNothing);
      expect(entry('households'), findsOneWidget);
    });
  });

  testWidgets('/friends without a session to read shows '
      'NotYetAvailableScreen', (tester) async {
    final router = await pumpApp(tester, withFriends: false);

    router.go(AppRoutes.friends);
    await tester.pumpAndSettle();

    expect(find.byType(NotYetAvailableScreen), findsOneWidget);
    expect(find.byType(FriendsScreen), findsNothing);
  });

  group('the tab in the location (#1213)', () {
    test('the location names every tab but the first', () {
      expect(AppRoutes.friendsOf(), AppRoutes.friends);
      expect(AppRoutes.friendsOf(tab: 'sent'), '/friends?tab=sent');
    });

    testWidgets('/friends?tab=sent opens on Sent', (tester) async {
      final router = await pumpApp(tester);

      router.go('/friends?tab=sent');
      await tester.pumpAndSettle();

      expect(find.byType(FriendsScreen), findsOneWidget);
      expectSelected(tester, FriendsTab.sent);
    });

    testWidgets('/friends?tab=incoming opens on Incoming', (tester) async {
      final router = await pumpApp(tester);

      router.go('/friends?tab=incoming');
      await tester.pumpAndSettle();

      expect(find.byType(FriendsScreen), findsOneWidget);
      expectSelected(tester, FriendsTab.incoming);
    });

    testWidgets('a tab the location names wrongly opens on Friends', (
      tester,
    ) async {
      final router = await pumpApp(tester);

      router.go('/friends?tab=blocked');
      await tester.pumpAndSettle();

      expectSelected(tester, FriendsTab.friends);
    });

    testWidgets('choosing a tab replaces the location, keeps the screen and '
        'keeps Back', (tester) async {
      final history = FakeBrowserHistory.install(tester);
      await pumpApp(tester);
      await openDrawer(tester);
      await tester.tap(entry('friends'));
      await tester.pumpAndSettle();
      expect(history.locations.last, AppRoutes.friends);
      final entries = history.allLocations.length;
      // FriendsScreen is stateless. The first state beneath it is its tab
      // controller's, which sits under the provider of the screen's cubit:
      // while that state stays, so do the provider and its cubit.
      final cubitHost = find
          .descendant(
            of: find.byType(FriendsScreen),
            matching: find.byWidgetPredicate((w) => w is StatefulWidget),
          )
          .first;
      final state = tester.state(cubitHost);

      await tester.tap(tab(FriendsTab.sent));
      await tester.pumpAndSettle();

      expect(history.locations.last, AppRoutes.friendsOf(tab: 'sent'));
      expect(routerOf(tester).state.uri.toString(), '/friends?tab=sent');
      expectSelected(tester, FriendsTab.sent);

      await tester.tap(tab(FriendsTab.friends));
      await tester.pumpAndSettle();

      expect(history.locations.last, AppRoutes.friends);
      expectSelected(tester, FriendsTab.friends);
      // Each change took the screen's entry; none was added.
      expect(history.allLocations, hasLength(entries));
      expect(state.mounted, isTrue);
      expect(tester.state(cubitHost), same(state));

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(FriendsScreen), findsNothing);
      expect(history.locations.last, AppRoutes.home);
    });

    testWidgets('a tab told while another page covers the screen leaves that '
        'page and its location', (tester) async {
      // A replace while another page is on top would put the friends
      // location in its place.
      final history = FakeBrowserHistory.install(tester);
      final router = await pumpApp(tester);
      router.go(AppRoutes.friends);
      await tester.pumpAndSettle();
      final screen = find.byType(FriendsScreen, skipOffstage: false);
      final context = tester.element(
        find
            .descendant(
              of: screen,
              matching: find.byType(Scaffold, skipOffstage: false),
              skipOffstage: false,
            )
            .first,
      );
      unawaited(router.push<void>(AppRoutes.notifications));
      await tester.pumpAndSettle();
      expect(history.locations.last, AppRoutes.notifications);
      final entries = history.allLocations.length;

      tester.widget<FriendsScreen>(screen).onTabChanged!(
        context,
        FriendsTab.sent,
      );
      await tester.pumpAndSettle();

      expect(history.locations.last, AppRoutes.notifications);
      expect(history.allLocations, hasLength(entries));
      expect(router.state.uri.toString(), AppRoutes.notifications);
    });
  });

  group('Find people (#1212)', () {
    Finder appBarAction() => find.byKey(FriendsScreen.findPeopleKey);

    /// The empty Friends tab's own way in.
    Finder emptyAction() => find.descendant(
      of: find.byKey(FriendsScreen.emptyKey),
      matching: find.widgetWithText(FilledButton, 'Find people'),
    );

    testWidgets("the Friends app bar's action opens it", (tester) async {
      final router = await pumpApp(tester);
      router.go(AppRoutes.friends);
      await tester.pumpAndSettle();

      await tester.tap(appBarAction());
      await tester.pumpAndSettle();

      expect(find.byType(FindPeopleScreen), findsOneWidget);
      expect(router.state.uri.toString(), AppRoutes.friendsFind);
    });

    testWidgets("the empty Friends tab's action opens it", (tester) async {
      final router = await pumpApp(tester);
      router.go(AppRoutes.friends);
      await tester.pumpAndSettle();
      expect(emptyAction(), findsOneWidget);

      await tester.tap(emptyAction());
      await tester.pumpAndSettle();

      expect(find.byType(FindPeopleScreen), findsOneWidget);
    });

    testWidgets('Back returns to Friends, whose Sent tab shows a request '
        'sent there with no read by hand', (tester) async {
      final sent = Friendship(
        id: 'f_ana',
        requester: _me,
        addressee: _ana,
        status: FriendshipStatus.pending,
        createdAt: DateTime.utc(2026, 12),
        updatedAt: DateTime.utc(2026, 12),
      );
      when(() => remote.sendRequest(_ana.id)).thenAnswer((_) async => sent);
      final router = await pumpApp(tester);
      router.go(AppRoutes.friends);
      await tester.pumpAndSettle();
      await tester.tap(appBarAction());
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(FindPeopleScreen.searchFieldKey),
        'an',
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(FindPeopleScreen.actionKey(FriendVerb.send, _ana.id)),
      );
      await tester.pumpAndSettle();
      verify(() => remote.sendRequest(_ana.id)).called(1);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(FindPeopleScreen), findsNothing);
      expect(find.byType(FriendsScreen), findsOneWidget);
      expect(router.state.uri.toString(), AppRoutes.friends);

      await tester.tap(tab(FriendsTab.sent));
      await tester.pumpAndSettle();

      // The server's list still reads empty: the row is the one the send
      // put in the store both screens share.
      expect(find.byKey(FriendsScreen.rowKey(sent.id)), findsOneWidget);
    });

    testWidgets('the tab the location names survives the push and the pop', (
      tester,
    ) async {
      final history = FakeBrowserHistory.install(tester);
      final router = await pumpApp(tester);
      router.go(AppRoutes.friendsOf(tab: 'sent'));
      await tester.pumpAndSettle();
      expectSelected(tester, FriendsTab.sent);

      await tester.tap(appBarAction());
      await tester.pumpAndSettle();

      expect(find.byType(FindPeopleScreen), findsOneWidget);
      expect(history.locations.last, AppRoutes.friendsFind);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(FindPeopleScreen), findsNothing);
      expectSelected(tester, FriendsTab.sent);
      expect(router.state.uri.toString(), AppRoutes.friendsOf(tab: 'sent'));
      expect(history.locations.last, AppRoutes.friendsOf(tab: 'sent'));
    });

    testWidgets('a tab told while it covers Friends leaves it and its '
        'location', (tester) async {
      final history = FakeBrowserHistory.install(tester);
      final router = await pumpApp(tester);
      router.go(AppRoutes.friends);
      await tester.pumpAndSettle();
      final screen = find.byType(FriendsScreen, skipOffstage: false);
      final context = tester.element(
        find
            .descendant(
              of: screen,
              matching: find.byType(Scaffold, skipOffstage: false),
              skipOffstage: false,
            )
            .first,
      );
      await tester.tap(appBarAction());
      await tester.pumpAndSettle();
      final entries = history.allLocations.length;

      tester.widget<FriendsScreen>(screen).onTabChanged!(
        context,
        FriendsTab.sent,
      );
      await tester.pumpAndSettle();

      expect(find.byType(FindPeopleScreen), findsOneWidget);
      expect(router.state.uri.toString(), AppRoutes.friendsFind);
      expect(history.locations.last, AppRoutes.friendsFind);
      expect(history.allLocations, hasLength(entries));
    });

    testWidgets('/friends/find opens it over Friends, and Back returns to '
        'Friends', (tester) async {
      final router = await pumpApp(tester);

      router.go(AppRoutes.friendsFind);
      await tester.pumpAndSettle();

      expect(find.byType(FindPeopleScreen), findsOneWidget);
      // Built beneath it, as a child route's parent is.
      expect(
        find.byType(FriendsScreen, skipOffstage: false),
        findsOneWidget,
      );
      expect(router.state.uri.toString(), AppRoutes.friendsFind);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(FindPeopleScreen), findsNothing);
      expect(find.byType(FriendsScreen), findsOneWidget);
      expect(router.state.uri.toString(), AppRoutes.friends);
    });

    testWidgets('without the user search, neither way in shows', (
      tester,
    ) async {
      final router = await pumpApp(tester, withUsers: false);
      router.go(AppRoutes.friends);
      await tester.pumpAndSettle();

      expect(find.byType(FriendsScreen), findsOneWidget);
      expect(appBarAction(), findsNothing);
      expect(find.byKey(FriendsScreen.emptyKey), findsOneWidget);
      expect(emptyAction(), findsNothing);
    });

    testWidgets('/friends/find without the user search shows '
        'NotYetAvailableScreen', (tester) async {
      final router = await pumpApp(tester, withUsers: false);

      router.go(AppRoutes.friendsFind);
      await tester.pumpAndSettle();

      expect(find.byType(NotYetAvailableScreen), findsOneWidget);
      expect(find.byType(FindPeopleScreen), findsNothing);
    });
  });
}
