import 'dart:async';

import 'package:app_shell/app_shell.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

class _MockAppBootstrapCubit extends MockCubit<AppBootstrapState>
    implements AppBootstrapCubit {}

const _detailMarkerKey = Key('household_detail_route_marker');
const _createMarkerKey = Key('household_create_route_marker');
const _listMarkerKey = Key('household_list_route_marker');
const _settingsMarkerKey = Key('household_settings_route_marker');
const _editMarkerKey = Key('household_edit_route_marker');
const _recentlyDeletedMarkerKey = Key('household_recently_deleted_marker');

void main() {
  late _MockAppBootstrapCubit cubit;

  setUp(() {
    cubit = _MockAppBootstrapCubit();
  });

  Future<GoRouter> pumpRouter(
    WidgetTester tester, {
    required AppBootstrapState initialState,
    HouseholdListScreenBuilder? householdListBuilder,
    HouseholdDetailScreenBuilder? householdDetailBuilder,
    CreateHouseholdScreenBuilder? createHouseholdBuilder,
    HouseholdSettingsScreenBuilder? householdSettingsBuilder,
    EditHouseholdScreenBuilder? editHouseholdBuilder,
    HouseholdRecentlyDeletedScreenBuilder? householdRecentlyDeletedBuilder,
  }) async {
    whenListen(
      cubit,
      const Stream<AppBootstrapState>.empty(),
      initialState: initialState,
    );
    final listenable = BootstrapStreamListenable(cubit.stream);
    final router = buildAppRouter(
      bootstrapCubit: cubit,
      refreshListenable: listenable,
      householdListBuilder: householdListBuilder,
      householdDetailBuilder: householdDetailBuilder,
      createHouseholdBuilder: createHouseholdBuilder,
      householdSettingsBuilder: householdSettingsBuilder,
      editHouseholdBuilder: editHouseholdBuilder,
      householdRecentlyDeletedBuilder: householdRecentlyDeletedBuilder,
    );
    addTearDown(() {
      router.dispose();
      listenable.dispose();
    });
    await tester.pumpWidget(
      MaterialApp.router(
        routerConfig: router,
        localizationsDelegates: ShellLocalizations.localizationsDelegates,
        supportedLocales: ShellLocalizations.supportedLocales,
      ),
    );
    await tester.pump();
    return router;
  }

  group('buildAppRouter — household-detail route (#270)', () {
    testWidgets('resolves the detail builder with the id from the path', (
      tester,
    ) async {
      String? seen;
      final router = await pumpRouter(
        tester,
        initialState: const AppBootstrapReady(),
        householdDetailBuilder: (_, id) {
          seen = id;
          return const Scaffold(body: SizedBox(key: _detailMarkerKey));
        },
      );

      router.go(AppRoutes.householdDetailOf('hh_abc123'));
      await tester.pumpAndSettle();

      expect(find.byKey(_detailMarkerKey), findsOneWidget);
      expect(seen, 'hh_abc123');
    });

    testWidgets('falls back to NotYetAvailable when no builder is supplied', (
      tester,
    ) async {
      final router = await pumpRouter(
        tester,
        initialState: const AppBootstrapReady(),
      );

      router.go(AppRoutes.householdDetailOf('hh_abc123'));
      await tester.pumpAndSettle();

      expect(find.byType(NotYetAvailableScreen), findsOneWidget);
    });

    testWidgets('is not a bootstrap location — a ready app is not bounced '
        'off it', (tester) async {
      final router = await pumpRouter(
        tester,
        initialState: const AppBootstrapReady(),
        householdDetailBuilder: (_, _) =>
            const Scaffold(body: SizedBox(key: _detailMarkerKey)),
      );

      router.go(AppRoutes.householdDetailOf('hh_abc123'));
      await tester.pumpAndSettle();

      expect(find.byKey(_detailMarkerKey), findsOneWidget);
    });

    testWidgets('/household/create still reaches the create flow, not the '
        'detail screen', (tester) async {
      // The hazard this route introduces. `create` is a legal
      // `:householdId`, so both routes match `/household/create` and
      // go_router takes the first declared. Create is declared first; if
      // that order is ever disturbed, the create flow silently becomes a
      // detail screen and this test is what says so.
      final router = await pumpRouter(
        tester,
        initialState: const AppBootstrapReady(),
        householdDetailBuilder: (_, _) =>
            const Scaffold(body: SizedBox(key: _detailMarkerKey)),
        createHouseholdBuilder: (_) =>
            const Scaffold(body: SizedBox(key: _createMarkerKey)),
      );

      router.go(AppRoutes.householdCreate);
      await tester.pumpAndSettle();

      expect(find.byKey(_createMarkerKey), findsOneWidget);
      expect(find.byKey(_detailMarkerKey), findsNothing);
    });

    testWidgets('the list route is unaffected by the id route beneath it', (
      tester,
    ) async {
      final router = await pumpRouter(
        tester,
        initialState: const AppBootstrapReady(),
        householdListBuilder: (_) =>
            const Scaffold(body: SizedBox(key: _listMarkerKey)),
        householdDetailBuilder: (_, _) =>
            const Scaffold(body: SizedBox(key: _detailMarkerKey)),
      );

      router.go(AppRoutes.household);
      await tester.pumpAndSettle();

      expect(find.byKey(_listMarkerKey), findsOneWidget);
      expect(find.byKey(_detailMarkerKey), findsNothing);
    });

    testWidgets('entered cold, it has the list beneath it to go back to '
        '(#308)', (tester) async {
      // The route table's half of the detail screen's back button, which
      // is a plain pop: a `go` here, with nothing pushed first, still builds
      // the list underneath. If the detail route ever stops being the list's
      // child, this is what fails — not a user stranded on it.
      final router = await pumpRouter(
        tester,
        initialState: const AppBootstrapReady(),
        householdListBuilder: (_) =>
            const Scaffold(body: SizedBox(key: _listMarkerKey)),
        householdDetailBuilder: (_, _) =>
            const Scaffold(body: SizedBox(key: _detailMarkerKey)),
      );

      router.go(AppRoutes.householdDetailOf('hh_abc123'));
      await tester.pumpAndSettle();

      expect(find.byKey(_detailMarkerKey), findsOneWidget);
      expect(router.canPop(), isTrue);

      router.pop();
      await tester.pumpAndSettle();

      expect(find.byKey(_listMarkerKey), findsOneWidget);
      expect(find.byKey(_detailMarkerKey), findsNothing);
    });

    testWidgets('an id needing encoding survives the round trip', (
      tester,
    ) async {
      String? seen;
      final router = await pumpRouter(
        tester,
        initialState: const AppBootstrapReady(),
        householdDetailBuilder: (_, id) {
          seen = id;
          return const Scaffold(body: SizedBox(key: _detailMarkerKey));
        },
      );

      // Not a cuid2, and not expected to be one — the point is that
      // householdDetailOf builds a location the router can take apart
      // again, so a future id format cannot quietly break the route.
      router.go(AppRoutes.householdDetailOf('a b/c'));
      await tester.pumpAndSettle();

      expect(seen, 'a b/c');
    });
  });

  group('buildAppRouter — household settings route (#1272)', () {
    Widget marker(Key key) => Scaffold(body: SizedBox(key: key));

    testWidgets('the settings route builds the settings screen above the '
        'household', (tester) async {
      String? seen;
      final router = await pumpRouter(
        tester,
        initialState: const AppBootstrapReady(),
        householdDetailBuilder: (_, _) => marker(_detailMarkerKey),
        householdSettingsBuilder: (_, id) {
          seen = id;
          return marker(_settingsMarkerKey);
        },
      );

      router.go(AppRoutes.householdDetailOf('hh 1/a'));
      await tester.pumpAndSettle();
      unawaited(router.push<void>(AppRoutes.householdSettingsOf('hh 1/a')));
      await tester.pumpAndSettle();

      expect(find.byKey(_settingsMarkerKey), findsOneWidget);
      expect(seen, 'hh 1/a');
      // The household is beneath it, on the same navigator, not replaced.
      expect(find.byKey(_detailMarkerKey), findsNothing);
      expect(
        find.byKey(_detailMarkerKey, skipOffstage: false),
        findsOneWidget,
      );
      expect(
        Navigator.of(tester.element(find.byKey(_settingsMarkerKey))),
        same(
          Navigator.of(
            tester.element(find.byKey(_detailMarkerKey, skipOffstage: false)),
          ),
        ),
      );

      router.pop();
      await tester.pumpAndSettle();

      expect(find.byKey(_detailMarkerKey), findsOneWidget);
      expect(find.byKey(_settingsMarkerKey), findsNothing);
    });

    testWidgets('a go straight to settings builds list, household and '
        'settings', (tester) async {
      // A deep link or a web reload: go_router builds every page the path
      // nests, so leaving the settings screen is a plain pop to the
      // household, and leaving that a pop to the list.
      final router = await pumpRouter(
        tester,
        initialState: const AppBootstrapReady(),
        householdListBuilder: (_) => marker(_listMarkerKey),
        householdDetailBuilder: (_, _) => marker(_detailMarkerKey),
        householdSettingsBuilder: (_, _) => marker(_settingsMarkerKey),
      );

      router.go(AppRoutes.householdSettingsOf('hh_1'));
      await tester.pumpAndSettle();

      expect(find.byKey(_settingsMarkerKey), findsOneWidget);
      final navigator = Navigator.of(
        tester.element(find.byKey(_settingsMarkerKey)),
      );
      for (final key in [_listMarkerKey, _detailMarkerKey]) {
        final element = tester.element(
          find.byKey(key, skipOffstage: false),
        );
        expect(Navigator.of(element), same(navigator), reason: '$key');
      }
      expect(
        router.routerDelegate.currentConfiguration.matches.last.matchedLocation,
        '/household/hh_1/settings',
      );

      router.pop();
      await tester.pumpAndSettle();
      expect(find.byKey(_detailMarkerKey), findsOneWidget);

      router.pop();
      await tester.pumpAndSettle();
      expect(find.byKey(_listMarkerKey), findsOneWidget);
      expect(find.byKey(_detailMarkerKey, skipOffstage: false), findsNothing);
      expect(find.byKey(_settingsMarkerKey, skipOffstage: false), findsNothing);
    });

    testWidgets('Edit pushed from settings lands above settings', (
      tester,
    ) async {
      // Edit's route stays the household's child (#476); a push from the
      // settings screen keeps the settings screen beneath it.
      final router = await pumpRouter(
        tester,
        initialState: const AppBootstrapReady(),
        householdDetailBuilder: (_, _) => marker(_detailMarkerKey),
        householdSettingsBuilder: (_, _) => marker(_settingsMarkerKey),
        editHouseholdBuilder: (_, _) => marker(_editMarkerKey),
      );

      router.go(AppRoutes.householdSettingsOf('hh_1'));
      await tester.pumpAndSettle();
      unawaited(router.push<void>(AppRoutes.householdEditOf('hh_1')));
      await tester.pumpAndSettle();

      expect(find.byKey(_editMarkerKey), findsOneWidget);

      router.pop();
      await tester.pumpAndSettle();

      expect(find.byKey(_settingsMarkerKey), findsOneWidget);
    });

    testWidgets('falls back to NotYetAvailable when no builder is supplied', (
      tester,
    ) async {
      final router = await pumpRouter(
        tester,
        initialState: const AppBootstrapReady(),
      );

      router.go(AppRoutes.householdSettingsOf('hh_1'));
      await tester.pumpAndSettle();

      expect(find.byType(NotYetAvailableScreen), findsOneWidget);
    });

    testWidgets('a builder that answers null falls back too', (tester) async {
      final router = await pumpRouter(
        tester,
        initialState: const AppBootstrapReady(),
        householdSettingsBuilder: (_, _) => null,
      );

      router.go(AppRoutes.householdSettingsOf('hh_1'));
      await tester.pumpAndSettle();

      expect(find.byType(NotYetAvailableScreen), findsOneWidget);
    });
  });

  group('buildAppRouter — Recently deleted route (#461)', () {
    Widget marker(Key key) => Scaffold(body: SizedBox(key: key));

    testWidgets('/household/deleted builds the Recently deleted screen, not a '
        'household', (tester) async {
      // `deleted` is a legal `:householdId` too, so this route is declared
      // before the id route, as create is.
      final router = await pumpRouter(
        tester,
        initialState: const AppBootstrapReady(),
        householdDetailBuilder: (_, _) => marker(_detailMarkerKey),
        householdRecentlyDeletedBuilder: (_) =>
            marker(_recentlyDeletedMarkerKey),
      );

      router.go(AppRoutes.householdRecentlyDeleted);
      await tester.pumpAndSettle();

      expect(AppRoutes.householdRecentlyDeleted, '/household/deleted');
      expect(find.byKey(_recentlyDeletedMarkerKey), findsOneWidget);
      expect(find.byKey(_detailMarkerKey, skipOffstage: false), findsNothing);
    });

    testWidgets('entered cold, it has the list beneath it to go back to', (
      tester,
    ) async {
      final router = await pumpRouter(
        tester,
        initialState: const AppBootstrapReady(),
        householdListBuilder: (_) => marker(_listMarkerKey),
        householdRecentlyDeletedBuilder: (_) =>
            marker(_recentlyDeletedMarkerKey),
      );

      router.go(AppRoutes.householdRecentlyDeleted);
      await tester.pumpAndSettle();
      expect(find.byKey(_recentlyDeletedMarkerKey), findsOneWidget);
      expect(router.canPop(), isTrue);

      router.pop();
      await tester.pumpAndSettle();

      expect(find.byKey(_listMarkerKey), findsOneWidget);
      expect(
        find.byKey(_recentlyDeletedMarkerKey, skipOffstage: false),
        findsNothing,
      );
    });

    testWidgets('falls back to NotYetAvailable when no builder answers', (
      tester,
    ) async {
      final router = await pumpRouter(
        tester,
        initialState: const AppBootstrapReady(),
        householdDetailBuilder: (_, _) => marker(_detailMarkerKey),
        householdRecentlyDeletedBuilder: (_) => null,
      );

      router.go(AppRoutes.householdRecentlyDeleted);
      await tester.pumpAndSettle();

      expect(find.byType(NotYetAvailableScreen), findsOneWidget);
      expect(find.byKey(_detailMarkerKey, skipOffstage: false), findsNothing);
    });

    testWidgets("a household's child under `deleted` still resolves as an "
        'id', (tester) async {
      // The route has no children, so a path below it falls through to the
      // id route, as one below `create` does; the screens there answer the
      // reserved id with their not-found page.
      String? seen;
      final router = await pumpRouter(
        tester,
        initialState: const AppBootstrapReady(),
        householdDetailBuilder: (_, _) => marker(_detailMarkerKey),
        householdSettingsBuilder: (_, id) {
          seen = id;
          return marker(_settingsMarkerKey);
        },
        householdRecentlyDeletedBuilder: (_) =>
            marker(_recentlyDeletedMarkerKey),
      );

      router.go(AppRoutes.householdSettingsOf('deleted'));
      await tester.pumpAndSettle();

      expect(find.byKey(_settingsMarkerKey), findsOneWidget);
      expect(seen, 'deleted');
    });
  });

  group('AppRoutes.householdSettingsOf', () {
    test('builds a location under the household, encoding the id', () {
      expect(AppRoutes.householdSettings, '/household/:householdId/settings');
      expect(
        AppRoutes.householdSettingsOf('hh 1/a'),
        '/household/hh%201%2Fa/settings',
      );
    });
  });

  group('AppRoutes.householdDetailOf', () {
    test('builds a location under the list, not beside it', () {
      expect(
        AppRoutes.householdDetailOf('hh_1'),
        equals('${AppRoutes.household}/hh_1'),
      );
    });

    test('percent-encodes a segment that would otherwise split the path', () {
      expect(AppRoutes.householdDetailOf('a/b'), equals('/household/a%2Fb'));
    });
  });
}
