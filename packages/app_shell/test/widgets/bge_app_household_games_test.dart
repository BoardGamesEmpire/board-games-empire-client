import 'dart:async';

import 'package:app_shell/app_shell.dart';
import 'package:bge_test_support/domain.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:di/di.dart' show DependencyContainerImpl;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:household/household.dart';
import 'package:hydrated_bloc/hydrated_bloc.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/services.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart' show BgeOfflineStrip, BgeRefreshBanner;

import '../support/active_server_fakes.dart';
import '../support/fake_connectivity.dart';
import '../support/fake_user_session_scope.dart';
import '../support/no_later_recoveries.dart';

class _MockAppBootstrapCubit extends MockCubit<AppBootstrapState>
    with NoLaterRecoveries
    implements AppBootstrapCubit {}

class _MockStorage extends Mock implements Storage {}

class _MockHouseholdRepository extends Mock implements HouseholdRepository {}

class _MockHouseholdRemote extends Mock implements HouseholdRemoteDataSource {}

/// A game pool cache in memory: each watch replays the stored copy, then
/// hears each change.
class _GamePool implements HouseholdGamePoolRepository {
  _GamePool(this._stored);

  List<GamePoolGame>? _stored;
  final _changes = StreamController<List<GamePoolGame>?>.broadcast();

  @override
  Stream<List<GamePoolGame>?> watchGamePool(String householdId) async* {
    yield _stored;
    yield* _changes.stream;
  }

  @override
  Future<void> replaceGamePool(
    String householdId,
    List<GamePoolGame> games,
  ) async => _changes.add(_stored = games);

  @override
  Future<void> clearGamePool(String householdId) async =>
      _changes.add(_stored = null);
}

/// A game pool cache in memory that keeps each household's apart: each
/// watch replays the household's stored copy, then hears its changes.
class _GamePoolsByHousehold implements HouseholdGamePoolRepository {
  final _stored = <String, List<GamePoolGame>?>{};
  final _changes = StreamController<(String, List<GamePoolGame>?)>.broadcast();

  @override
  Stream<List<GamePoolGame>?> watchGamePool(String householdId) async* {
    yield _stored[householdId];
    yield* _changes.stream
        .where((change) => change.$1 == householdId)
        .map((change) => change.$2);
  }

  @override
  Future<void> replaceGamePool(
    String householdId,
    List<GamePoolGame> games,
  ) async => _changes.add((householdId, _stored[householdId] = games));

  @override
  Future<void> clearGamePool(String householdId) async =>
      _changes.add((householdId, _stored[householdId] = null));
}

/// The signed-in user:`testAuthResponse()`'s, whom the shell activates the
/// session's scope for.
const _myUserId = 'u1';

Household _household({String id = 'hh_a', String name = 'Alpha Crew'}) =>
    Household(
      id: id,
      name: name,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    );

HouseholdMember _me() => HouseholdMember(
  id: 'm-me',
  userId: _myUserId,
  householdId: 'hh_a',
  role: HouseholdRole.householdMember,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

const _azul = GamePoolGame(
  gameId: 'g-azul',
  title: 'Azul',
  owners: [
    GamePoolOwner(
      memberId: 'm-sam',
      userId: 'u-sam',
      collectionEntryId: 'e-sam',
      platformId: 'p-tabletop',
      platformName: 'Tabletop',
      displayName: 'Sam',
    ),
  ],
);
const _celeste = GamePoolGame(
  gameId: 'g-celeste',
  title: 'Celeste',
  owners: [
    GamePoolOwner(
      memberId: 'm-me',
      userId: _myUserId,
      collectionEntryId: 'e-me',
      platformId: 'p-pc',
      platformName: 'PC',
      displayName: 'Jordan',
    ),
  ],
);

/// #492 through the real composition: the household screen's Games entry and
/// its read, the game pool route's builder, and the shell's offline strip
/// over the page's cached copy.
void main() {
  late _MockAppBootstrapCubit cubit;
  late _MockHouseholdRepository households;
  late _MockHouseholdRemote remote;

  setUpAll(() => registerFallbackValue(Future<void>.value()));

  setUp(() {
    cubit = _MockAppBootstrapCubit();
    households = _MockHouseholdRepository();
    remote = _MockHouseholdRemote();
    final storage = _MockStorage();
    when(() => storage.read(any())).thenReturn(null);
    when(() => storage.write(any(), any<dynamic>())).thenAnswer((_) async {});
    when(() => storage.delete(any())).thenAnswer((_) async {});
    HydratedBloc.storage = storage;

    when(
      households.watchHouseholds,
    ).thenAnswer((_) => Stream.value([_household()]));
    when(
      () => households.watchMembers(any()),
    ).thenAnswer((_) => Stream.value([_me()]));
    when(
      () => households.getCurrentUserMember(any()),
    ).thenAnswer((_) async => _me());
  });

  /// Pumps the app signed in, with [pool] as the session's game pool cache
  /// and a sync reading through [remote], or neither without one. With
  /// [connectivity], the root container carries it, as both platforms
  /// register it.
  Future<GoRouter> pumpApp(
    WidgetTester tester, {
    HouseholdGamePoolRepository? pool,
    FakeConnectivity? connectivity,
  }) async {
    final sync = pool == null
        ? null
        : HouseholdGamePoolSync(
            repository: pool,
            remote: remote,
            userId: _myUserId,
          );
    if (sync != null) addTearDown(sync.close);
    final server = buildActiveServer(
      FakeAuthRepository(initialSession: testAuthResponse()),
      householdRepository: households,
      householdGamePoolRepository: pool,
      householdGamePoolSync: sync,
      userSessionScope: FakeUserSessionScope(),
    );
    when(
      () => cubit.activeServerScope,
    ).thenReturn(FakeActiveServerScope(server));
    whenListen(
      cubit,
      const Stream<AppBootstrapState>.empty(),
      initialState: const AppBootstrapReady(),
    );
    final root = DependencyContainerImpl();
    if (connectivity != null) {
      root.registerSingleton<ConnectivityService>(connectivity);
    }
    await tester.pumpWidget(
      BgeApp(
        bootstrapCubit: cubit,
        rootContainer: connectivity == null ? null : root,
      ),
    );
    await tester.pumpAndSettle();
    return tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
        as GoRouter;
  }

  void answerReads(Future<List<GamePoolGame>> Function() answer) => when(
    () => remote.fetchGamePool('hh_a', cancelled: any(named: 'cancelled')),
  ).thenAnswer((_) => answer());

  testWidgets('the household screen reads the game pool, so the Games entry '
      'counts the games with no page visit; the page reads again on open', (
    tester,
  ) async {
    answerReads(() async => const [_azul, _celeste]);
    final router = await pumpApp(tester, pool: _GamePool(const [_azul]));
    router.go(AppRoutes.householdDetailOf('hh_a'));
    await tester.pumpAndSettle();

    final entry = find.byKey(HouseholdGamesEntry.entryKey);
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    expect(find.text('2 games'), findsOneWidget);
    verify(
      () => remote.fetchGamePool('hh_a', cancelled: any(named: 'cancelled')),
    ).called(1);

    await tester.tap(entry);
    await tester.pumpAndSettle();

    expect(find.byType(HouseholdGamePoolScreen), findsOneWidget);
    expect(find.text('Azul'), findsOneWidget);
    expect(find.text('Celeste'), findsOneWidget);
    expect(find.text('You (PC)'), findsOneWidget);
    verify(
      () => remote.fetchGamePool('hh_a', cancelled: any(named: 'cancelled')),
    ).called(1);

    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.byType(HouseholdDetailScreen), findsOneWidget);
    expect(find.text('2 games'), findsOneWidget);
    // Coming back reads nothing: the page has just read it.
    verifyNever(
      () => remote.fetchGamePool(any(), cancelled: any(named: 'cancelled')),
    );
  });

  testWidgets("the page opened while the household screen's read runs joins "
      'it', (tester) async {
    final read = Completer<List<GamePoolGame>>();
    answerReads(() => read.future);
    final router = await pumpApp(tester, pool: _GamePool(const [_azul]));
    router.go(AppRoutes.householdDetailOf('hh_a'));
    await tester.pumpAndSettle();

    final entry = find.byKey(HouseholdGamesEntry.entryKey);
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    expect(find.text('1 game'), findsOneWidget);
    verify(
      () => remote.fetchGamePool('hh_a', cancelled: any(named: 'cancelled')),
    ).called(1);

    await tester.tap(entry);
    // Settles with the read still held: the page shows the cached row, and
    // a pass the user didn't ask for has no banner to narrate it.
    await tester.pumpAndSettle();
    expect(find.byType(HouseholdGamePoolScreen), findsOneWidget);
    expect(find.text('Azul'), findsOneWidget);
    expect(find.byType(BgeRefreshBanner), findsNothing);
    verifyNever(
      () => remote.fetchGamePool(any(), cancelled: any(named: 'cancelled')),
    );

    read.complete(const [_azul, _celeste]);
    await tester.pumpAndSettle();

    expect(find.text('Celeste'), findsOneWidget);
    verifyNever(
      () => remote.fetchGamePool(any(), cancelled: any(named: 'cancelled')),
    );
  });

  testWidgets("a failed read on the household screen keeps the entry's "
      'count and says it may be out of date', (tester) async {
    answerReads(
      () async => throw const HouseholdRemoteTransientException('offline'),
    );
    final router = await pumpApp(tester, pool: _GamePool(const [_azul]));
    router.go(AppRoutes.householdDetailOf('hh_a'));
    await tester.pumpAndSettle();

    final entry = find.byKey(HouseholdGamesEntry.entryKey);
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: entry, matching: find.text('1 game')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: entry,
        matching: find.text(
          "This may be out of date \u{2014} we couldn't refresh it.",
        ),
      ),
      findsOneWidget,
    );
  });

  testWidgets('offline, the page shows the cached game pool under the '
      "shell's offline strip", (tester) async {
    answerReads(
      () async => throw const HouseholdRemoteTransientException('offline'),
    );
    final connectivity = FakeConnectivity();
    addTearDown(connectivity.close);
    final router = await pumpApp(
      tester,
      pool: _GamePool(const [_azul, _celeste]),
      connectivity: connectivity,
    );
    connectivity.change(ConnectivityState.offline);
    await tester.pump(Duration.zero);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();

    router.go(AppRoutes.householdGamesOf('hh_a'));
    await tester.pumpAndSettle();

    expect(find.byType(BgeOfflineStrip), findsOneWidget);
    expect(
      find.text("You're offline. Changes will sync when you reconnect."),
      findsOneWidget,
    );
    expect(find.text('Azul'), findsOneWidget);
    expect(find.text('Celeste'), findsOneWidget);
    expect(
      find.text(
        "This list may be out of date \u{2014} we couldn't refresh it.",
      ),
      findsOneWidget,
    );
  });

  group('a go from one household to another', () {
    // The route's page key is its path pattern, so a `go` between two
    // households keeps the page and rebuilds it with the new id.
    setUp(() {
      when(households.watchHouseholds).thenAnswer(
        (_) => Stream.value([
          _household(),
          _household(id: 'hh_b', name: 'Beta Crew'),
        ]),
      );
      when(
        () => remote.fetchGamePool('hh_a', cancelled: any(named: 'cancelled')),
      ).thenAnswer((_) async => const [_azul]);
      when(
        () => remote.fetchGamePool('hh_b', cancelled: any(named: 'cancelled')),
      ).thenAnswer((_) async => const [_azul, _celeste]);
    });

    testWidgets("the game pool page shows the second household's games", (
      tester,
    ) async {
      final router = await pumpApp(tester, pool: _GamePoolsByHousehold());
      router.go(AppRoutes.householdGamesOf('hh_a'));
      await tester.pumpAndSettle();
      expect(find.text('Azul'), findsOneWidget);
      expect(find.text('Celeste'), findsNothing);

      router.go(AppRoutes.householdGamesOf('hh_b'));
      await tester.pumpAndSettle();

      expect(find.text('Azul'), findsOneWidget);
      expect(find.text('Celeste'), findsOneWidget);
      verify(
        () => remote.fetchGamePool('hh_b', cancelled: any(named: 'cancelled')),
      ).called(1);
    });
  });

  testWidgets('without a game pool cache there is no entry and no page', (
    tester,
  ) async {
    final router = await pumpApp(tester);

    router.go(AppRoutes.householdDetailOf('hh_a'));
    await tester.pumpAndSettle();
    expect(find.byType(HouseholdDetailScreen), findsOneWidget);
    expect(find.byKey(HouseholdGamesEntry.entryKey), findsNothing);

    router.go(AppRoutes.householdGamesOf('hh_a'));
    await tester.pumpAndSettle();
    expect(find.byType(NotYetAvailableScreen), findsOneWidget);
  });
}
