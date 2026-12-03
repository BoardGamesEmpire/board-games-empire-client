import 'package:app_shell/app_shell.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

class _MockAppBootstrapCubit extends MockCubit<AppBootstrapState>
    implements AppBootstrapCubit {}

const _excludeKey = Key('household_exclude_games_route_marker');
const _detailKey = Key('household_detail_route_marker');

/// #493: the Exclude games page, a child of the household's detail route
/// beside its game pool page, so a `go` to it builds the detail screen
/// beneath it and leaving is a plain pop.
void main() {
  late _MockAppBootstrapCubit cubit;

  setUp(() => cubit = _MockAppBootstrapCubit());

  Future<GoRouter> pumpRouter(
    WidgetTester tester, {
    HouseholdExcludeGamesScreenBuilder? householdExcludeGamesBuilder,
    HouseholdDetailScreenBuilder? householdDetailBuilder,
  }) async {
    whenListen(
      cubit,
      const Stream<AppBootstrapState>.empty(),
      initialState: const AppBootstrapReady(),
    );
    final listenable = BootstrapStreamListenable(cubit.stream);
    final router = buildAppRouter(
      bootstrapCubit: cubit,
      refreshListenable: listenable,
      householdExcludeGamesBuilder: householdExcludeGamesBuilder,
      householdDetailBuilder: householdDetailBuilder,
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

  Widget marker(Key key) => Scaffold(body: SizedBox(key: key));

  test('householdExcludeGamesOf encodes the id', () {
    expect(
      AppRoutes.householdExcludeGamesOf('hh 1/a'),
      '/household/hh%201%2Fa/exclude-games',
    );
    expect(
      AppRoutes.householdExcludeGames,
      '/household/:householdId/exclude-games',
    );
  });

  testWidgets('/household/:id/exclude-games opens the picker, over its detail '
      'screen', (
    tester,
  ) async {
    String? seen;
    final router = await pumpRouter(
      tester,
      householdDetailBuilder: (_, _) => marker(_detailKey),
      householdExcludeGamesBuilder: (_, id) {
        seen = id;
        return marker(_excludeKey);
      },
    );

    router.go(AppRoutes.householdExcludeGamesOf('hh 1/a'));
    await tester.pumpAndSettle();

    expect(find.byKey(_excludeKey), findsOneWidget);
    expect(seen, 'hh 1/a');
    expect(find.byKey(_detailKey, skipOffstage: false), findsOneWidget);
  });

  testWidgets('no builder falls back to NotYetAvailableScreen', (tester) async {
    final router = await pumpRouter(tester);

    router.go(AppRoutes.householdExcludeGamesOf('hh_1'));
    await tester.pumpAndSettle();

    expect(find.byType(NotYetAvailableScreen), findsOneWidget);
  });

  testWidgets('a builder that answers null falls back too', (tester) async {
    final router = await pumpRouter(
      tester,
      householdExcludeGamesBuilder: (_, _) => null,
    );

    router.go(AppRoutes.householdExcludeGamesOf('hh_1'));
    await tester.pumpAndSettle();

    expect(find.byType(NotYetAvailableScreen), findsOneWidget);
  });
}
