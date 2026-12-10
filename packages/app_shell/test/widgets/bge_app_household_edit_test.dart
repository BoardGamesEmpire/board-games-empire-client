import 'dart:async';

import 'package:app_shell/app_shell.dart';
import 'package:bge_test_support/domain.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:household/household.dart';
import 'package:hydrated_bloc/hydrated_bloc.dart';
import 'package:interfaces/repositories.dart';
import 'package:language_picker/language_picker.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

import '../support/active_server_fakes.dart';
import '../support/no_later_recoveries.dart';

class _MockAppBootstrapCubit extends MockCubit<AppBootstrapState>
    with NoLaterRecoveries
    implements AppBootstrapCubit {}

class _MockStorage extends Mock implements Storage {}

class _MockHouseholdRepository extends Mock implements HouseholdRepository {}

class _MockHouseholdRemote extends Mock implements HouseholdRemoteDataSource {}

class _MockLanguageRemote extends Mock implements LanguageRemoteDataSource {}

const _portuguese = LanguageTagRef(
  id: 'lt_pt',
  tag: 'pt-BR',
  name: 'Portuguese (Brazil)',
);

Household _household(String name) => Household(
  id: 'hh_a',
  name: name,
  settings: const HouseholdSettings(
    memberInvitePolicy: MemberInvitePolicy.needsApproval,
  ),
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

HouseholdMember _owner() => HouseholdMember(
  id: 'm-hh_a',
  userId: 'u-me',
  householdId: 'hh_a',
  role: HouseholdRole.householdOwner,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

/// #476 through the real composition: the detail screen's Edit, the edit
/// route's builder, and the way back to the detail screen after a save.
/// With #123, the language remote the form's picker reads.
void main() {
  late _MockAppBootstrapCubit cubit;
  late _MockHouseholdRemote remote;
  late _MockLanguageRemote languages;
  late _MockHouseholdRepository repository;
  late StreamController<List<Household>> households;
  late Household cached;

  setUpAll(() {
    registerFallbackValue(HouseholdUpdate(name: 'x'));
    registerFallbackValue(_household('x'));
  });

  setUp(() {
    cubit = _MockAppBootstrapCubit();
    remote = _MockHouseholdRemote();
    languages = _MockLanguageRemote();
    repository = _MockHouseholdRepository();
    households = StreamController<List<Household>>.broadcast();
    addTearDown(households.close);
    cached = _household('Alpha Crew');
    final storage = _MockStorage();
    when(() => storage.read(any())).thenReturn(null);
    when(() => storage.write(any(), any<dynamic>())).thenAnswer((_) async {});
    when(() => storage.delete(any())).thenAnswer((_) async {});
    HydratedBloc.storage = storage;

    // The cache as the household screens read it: the detail screen
    // watches the list, and the edit screen reads the row.
    when(repository.watchHouseholds).thenAnswer((_) async* {
      yield [cached];
      yield* households.stream;
    });
    when(() => repository.watchMembers(any()))
        .thenAnswer((_) => Stream.value([_owner()]));
    when(() => repository.getCurrentUserMember(any()))
        .thenAnswer((_) async => _owner());
    when(() => repository.getHousehold('hh_a')).thenAnswer((_) async => cached);
    when(() => repository.cacheHousehold(any())).thenAnswer((invocation) async {
      cached = invocation.positionalArguments.single as Household;
      households.add([cached]);
    });
  });

  Future<GoRouter> pumpApp(
    WidgetTester tester, {
    bool withRemote = true,
    bool withLanguages = true,
  }) async {
    final server = buildActiveServer(
      FakeAuthRepository(initialSession: testAuthResponse()),
      householdRepository: repository,
      householdRemoteDataSource: withRemote ? remote : null,
      languageRemoteDataSource: withLanguages ? languages : null,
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
    return tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
        as GoRouter;
  }

  /// Opens the edit form over the household's page, as Edit does.
  Future<void> openEdit(WidgetTester tester, GoRouter router) async {
    router.go(AppRoutes.householdDetailOf('hh_a'));
    await tester.pumpAndSettle();
    unawaited(router.push<void>(AppRoutes.householdEditOf('hh_a')));
    await tester.pumpAndSettle();
    expect(find.byType(EditHouseholdScreen), findsOneWidget);
  }

  /// Opens the household's settings screen from its page (#1272).
  Future<void> openSettings(WidgetTester tester, GoRouter router) async {
    router.go(AppRoutes.householdDetailOf('hh_a'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(HouseholdDetailScreen.settingsKey));
    await tester.pumpAndSettle();
    expect(find.byType(HouseholdSettingsScreen), findsOneWidget);
  }

  // Edit left the household's page for its settings screen (#1272), so each
  // of these goes through that screen.
  group(
    'from the household settings screen (#1272)',
    () {
      testWidgets('Edit opens the edit screen', (tester) async {
        final router = await pumpApp(tester);
        await openSettings(tester, router);

        await tester.tap(find.byKey(HouseholdSettingsScreen.editKey));
        await tester.pumpAndSettle();

        expect(find.byType(EditHouseholdScreen), findsOneWidget);
        expect(find.byKey(EditHouseholdForm.submitButtonKey), findsOneWidget);
      });

      testWidgets('without a household remote there is no Edit', (
        tester,
      ) async {
        final router = await pumpApp(tester, withRemote: false);
        await openSettings(tester, router);

        expect(find.byKey(HouseholdSettingsScreen.editKey), findsNothing);
      });

      testWidgets('without a language remote there is no Edit', (tester) async {
        final router = await pumpApp(tester, withLanguages: false);
        await openSettings(tester, router);

        expect(find.byKey(HouseholdSettingsScreen.editKey), findsNothing);
      });
    },
  );

  testWidgets('a save from settings pops back to settings, and the '
      'household screen beneath shows the new name', (tester) async {
    when(() => remote.updateHousehold('hh_a', any()))
        .thenAnswer((_) async => _household('Beta Crew'));
    final router = await pumpApp(tester);
    await openSettings(tester, router);
    await tester.tap(find.byKey(HouseholdSettingsScreen.editKey));
    await tester.pumpAndSettle();
    expect(find.byType(EditHouseholdScreen), findsOneWidget);

    await tester.enterText(
      find.byKey(EditHouseholdForm.nameFieldKey),
      'Beta Crew',
    );
    await tester.ensureVisible(find.byKey(EditHouseholdForm.submitButtonKey));
    await tester.tap(find.byKey(EditHouseholdForm.submitButtonKey));
    await tester.pumpAndSettle();

    expect(find.byType(EditHouseholdScreen), findsNothing);
    expect(find.byType(HouseholdSettingsScreen), findsOneWidget);
    expect(find.text('Household updated.'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.byType(HouseholdSettingsScreen), findsNothing);
    expect(find.byType(HouseholdDetailScreen), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text('Beta Crew'),
      ),
      findsOneWidget,
    );
    final update =
        verify(() => remote.updateHousehold('hh_a', captureAny()))
                .captured
                .single
            as HouseholdUpdate;
    expect(update.name, 'Beta Crew');
  });

  // #465: pages animate now, so a form the user left is still mounted for
  // its exit transition, and a save can answer inside it.
  testWidgets('a save that answers after the user went back leaves the '
      'detail screen open', (tester) async {
    final saved = Completer<Household>();
    when(() => remote.updateHousehold('hh_a', any()))
        .thenAnswer((_) => saved.future);
    final router = await pumpApp(tester);
    await openEdit(tester, router);

    await tester.enterText(
      find.byKey(EditHouseholdForm.nameFieldKey),
      'Beta Crew',
    );
    await tester.ensureVisible(find.byKey(EditHouseholdForm.submitButtonKey));
    await tester.tap(find.byKey(EditHouseholdForm.submitButtonKey));
    await tester.pump();
    await tester.tap(find.byType(BackButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      find.byType(EditHouseholdScreen, skipOffstage: false),
      findsOneWidget,
      reason: 'the form is still on its way out',
    );

    saved.complete(_household('Beta Crew'));
    await tester.pumpAndSettle();

    expect(find.byType(EditHouseholdScreen), findsNothing);
    expect(find.byType(HouseholdDetailScreen), findsOneWidget);
    expect(find.text('Household updated.'), findsOneWidget);
  });

  testWidgets('without a household remote the edit route falls back', (
    tester,
  ) async {
    final router = await pumpApp(tester, withRemote: false);

    router.go(AppRoutes.householdEditOf('hh_a'));
    await tester.pumpAndSettle();

    expect(find.byType(NotYetAvailableScreen), findsOneWidget);
  });

  // #123: the form's language picker reads the server's catalogue.
  testWidgets("the edit route passes the server's language remote", (
    tester,
  ) async {
    when(
      () => languages.fetchLanguageTags(
        name: any(named: 'name'),
        page: any(named: 'page'),
        limit: any(named: 'limit'),
      ),
    ).thenAnswer(
      (_) async => const PaginatedResult(
        items: [_portuguese],
        meta: PaginationMeta(
          page: 1,
          limit: LanguageRemoteDataSource.languageTagPageSize,
          total: 1,
          totalPages: 1,
          hasMore: false,
        ),
      ),
    );
    when(() => remote.updateHousehold('hh_a', any()))
        .thenAnswer((_) async => _household('Alpha Crew'));
    final router = await pumpApp(tester);
    await openEdit(tester, router);

    expect(
      tester
          .widget<EditHouseholdScreen>(find.byType(EditHouseholdScreen))
          .languages,
      same(languages),
    );

    // Through the real composition: the picker opens over the shell, in
    // its own words, reads the catalogue, and its answer is saved.
    final choose = find.byKey(EditHouseholdForm.languageButtonKey);
    await tester.ensureVisible(choose);
    await tester.tap(choose);
    await tester.pumpAndSettle();
    expect(find.text('Household language'), findsOneWidget);
    verify(
      () => languages.fetchLanguageTags(
        name: any(named: 'name'),
        page: any(named: 'page'),
        limit: any(named: 'limit'),
      ),
    ).called(1);
    await tester.tap(
      find.byKey(LanguageTagPickerDialog.rowKey(_portuguese.id)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Portuguese (Brazil)'), findsOneWidget);

    await tester.ensureVisible(find.byKey(EditHouseholdForm.submitButtonKey));
    await tester.tap(find.byKey(EditHouseholdForm.submitButtonKey));
    await tester.pumpAndSettle();

    final update =
        verify(() => remote.updateHousehold('hh_a', captureAny()))
                .captured
                .single
            as HouseholdUpdate;
    expect(update.language, _portuguese);
    expect(update.name, isNull);
    expect(update.reach, isNull);
    expect(update.gamePoolReach, isNull);
  });

  testWidgets('without a language remote the edit route falls back', (
    tester,
  ) async {
    final router = await pumpApp(tester, withLanguages: false);

    router.go(AppRoutes.householdEditOf('hh_a'));
    await tester.pumpAndSettle();

    expect(find.byType(NotYetAvailableScreen), findsOneWidget);
  });
}
