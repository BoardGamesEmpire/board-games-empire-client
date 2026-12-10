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
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

import '../support/active_server_fakes.dart';
import '../support/fake_user_session_scope.dart';
import '../support/no_later_recoveries.dart';

class _MockAppBootstrapCubit extends MockCubit<AppBootstrapState>
    with NoLaterRecoveries
    implements AppBootstrapCubit {}

class _MockStorage extends Mock implements Storage {}

class _MockHouseholdRepository extends Mock implements HouseholdRepository {}

class _MockSharingRemote extends Mock
    implements CollectionSharingRemoteDataSource {}

/// Records each queue id it is asked to send, in order, and delivers it.
class _Sender implements SyncOperationSender {
  final sent = <String>[];

  @override
  Future<SyncDelivery> deliver(String entryId, SyncOperation operation) async {
    sent.add(entryId);
    return const SyncDelivered();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// The viewer's excluded games in memory: each watch replays the stored
/// list, then hears each change. An exclusion lands on top, waiting, and
/// each is queued as its own op, `q-{entry}`.
class _Sharing implements CollectionSharingRepository {
  List<ExcludedGame>? _stored;
  final _changes = StreamController<List<ExcludedGame>?>.broadcast();
  final excluded = <String>[];

  void _store(List<ExcludedGame>? games) => _changes.add(_stored = games);

  @override
  Stream<List<ExcludedGame>?> watchExcludedGames(String householdId) async* {
    yield _stored;
    yield* _changes.stream;
  }

  @override
  Future<List<QueuedSharingOp>> excludeGames(
    String householdId,
    List<GameCollectionListItem> picked,
  ) async {
    excluded.addAll([for (final item in picked) item.entry.id]);
    _store([
      for (final item in picked)
        ExcludedGame(
          householdId: householdId,
          collectionEntryId: item.entry.id,
          gameId: item.gameId,
          title: item.title,
          platformGameId: item.entry.platformGameId,
          platformName: item.platformName,
          state: ExcludedGameState.waitingToExclude,
        ),
      ...?_stored,
    ]);
    return [
      for (final item in picked)
        (
          syncQueueId: 'q-${item.entry.id}',
          operation: ExcludeGameOperation(
            householdId: householdId,
            collectionEntryId: item.entry.id,
          ),
        ),
    ];
  }

  @override
  Future<int> excludedGamesMark() async => 0;

  @override
  Future<void> cacheExcludedGames(
    String householdId,
    List<ExcludedGame> fresh, {
    required int settledSince,
  }) async => _store(fresh);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// The viewer's collection, answered once and held open.
class _Collection implements GameCollectionRepository {
  _Collection(this.items);

  final List<GameCollectionListItem> items;

  @override
  Stream<List<GameCollectionListItem>> watchCollectionListItems() =>
      Stream.multi((stream) => stream.add(items));

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// The signed-in user: `testAuthResponse()`'s, whom the shell activates the
/// session's scope for.
const _myUserId = 'u1';

Household _household() => Household(
  id: 'hh_a',
  name: 'Alpha Crew',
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

final _at = DateTime.utc(2026);

GameCollectionListItem _item(String id, String title) => GameCollectionListItem(
  entry: GameCollection(
    id: id,
    userId: _myUserId,
    platformGameId: 'pg-$id',
    medium: GameMedium.physical,
    createdAt: _at,
    updatedAt: _at,
  ),
  gameId: 'g-$id',
  title: title,
  platformName: 'Tabletop',
  platformType: PlatformType.tabletop,
);

/// #493 through the real composition: the household screen's "Your
/// sharing" section, its read of the excluded games, and the Exclude games
/// route's builder.
void main() {
  late _MockAppBootstrapCubit cubit;
  late _MockHouseholdRepository households;
  late _MockSharingRemote remote;

  setUp(() {
    cubit = _MockAppBootstrapCubit();
    households = _MockHouseholdRepository();
    remote = _MockSharingRemote();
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
    when(
      () => remote.fetchExcludedGames('hh_a'),
    ).thenAnswer((_) async => const []);
  });

  /// Pumps the app signed in, with [sharing] as the session's sharing
  /// repository and a sync reading through [remote], or neither without
  /// one, and [sender] as the session's sender.
  Future<GoRouter> pumpApp(
    WidgetTester tester, {
    _Sharing? sharing,
    GameCollectionRepository? collection,
    SyncOperationSender? sender,
  }) async {
    final sync = sharing == null
        ? null
        : ExcludedGamesSync(
            repository: sharing,
            remote: remote,
            userId: _myUserId,
          );
    if (sync != null) addTearDown(sync.close);
    final server = buildActiveServer(
      FakeAuthRepository(initialSession: testAuthResponse()),
      householdRepository: households,
      collectionSharingRepository: sharing,
      excludedGamesSync: sync,
      gameCollectionRepository: collection,
      syncOperationSender: sender,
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
    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await tester.pumpAndSettle();
    return tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
        as GoRouter;
  }

  // "Your sharing" left the household's page for its settings screen
  // (#1272), so each of these goes through that screen. Skipped until the
  // app routes it.
  group(
    'on the household settings screen (#1272)',
    skip: '#1272: the household settings screen has no route yet',
    () {
      /// Opens the settings screen of hh_a from its page.
      Future<void> openSettings(WidgetTester tester, GoRouter router) async {
        router.go(AppRoutes.householdDetailOf('hh_a'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(HouseholdDetailScreen.settingsKey));
        await tester.pumpAndSettle();
        expect(find.byType(HouseholdSettingsScreen), findsOneWidget);
      }

      testWidgets('the screen shows Your sharing and reads the excluded games; '
          'Exclude games opens the picker, and confirming excludes the picks, '
          "sends them through the session's sender and comes back", (
        tester,
      ) async {
        final sharing = _Sharing();
        final sender = _Sender();
        final router = await pumpApp(
          tester,
          sharing: sharing,
          sender: sender,
          collection: _Collection([
            _item('c-azul', 'Azul'),
            _item('c-root', 'Root'),
          ]),
        );
        await openSettings(tester, router);

        expect(find.text('Your sharing'), findsOneWidget);
        expect(find.text('Share my games with this household'), findsOneWidget);
        verify(() => remote.fetchExcludedGames('hh_a')).called(1);
        expect(find.text('None of your games are excluded.'), findsOneWidget);

        final open = find.byKey(CollectionSharingSection.excludeGamesKey);
        await tester.ensureVisible(open);
        await tester.pumpAndSettle();
        await tester.tap(open);
        await tester.pumpAndSettle();

        expect(find.byType(ExcludeGamesScreen), findsOneWidget);
        await tester.tap(find.byKey(ExcludeGamesScreen.rowKey('c-root')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ExcludeGamesScreen.sendKey));
        await tester.pumpAndSettle();

        expect(sharing.excluded, ['c-root']);
        expect(sender.sent, ['q-c-root']);
        expect(find.byType(ExcludeGamesScreen), findsNothing);
        expect(find.byType(HouseholdSettingsScreen), findsOneWidget);
        final row = find.byKey(CollectionSharingSection.rowKey('c-root'));
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: row, matching: find.text('Waiting to sync')),
          findsOneWidget,
        );
      });

      testWidgets('without a sharing repository there is no section', (
        tester,
      ) async {
        final router = await pumpApp(tester);
        await openSettings(tester, router);

        expect(find.byType(CollectionSharingSection), findsNothing);
        expect(find.text('Your sharing'), findsNothing);
      });

      testWidgets('without a sender there is no section: a write would be '
          'queued and never sent', (tester) async {
        final router = await pumpApp(
          tester,
          sharing: _Sharing(),
          collection: _Collection([_item('c-azul', 'Azul')]),
        );
        await openSettings(tester, router);

        expect(find.byType(CollectionSharingSection), findsNothing);
      });
    },
  );

  testWidgets('without a sharing repository there is no page', (tester) async {
    final router = await pumpApp(tester);

    router.go(AppRoutes.householdExcludeGamesOf('hh_a'));
    await tester.pumpAndSettle();
    expect(find.byType(NotYetAvailableScreen), findsOneWidget);
  });

  testWidgets('without a sender there is no page: a write would be queued '
      'and never sent', (tester) async {
    final router = await pumpApp(
      tester,
      sharing: _Sharing(),
      collection: _Collection([_item('c-azul', 'Azul')]),
    );

    router.go(AppRoutes.householdExcludeGamesOf('hh_a'));
    await tester.pumpAndSettle();
    expect(find.byType(NotYetAvailableScreen), findsOneWidget);
  });

  testWidgets('without a collection there is no page', (tester) async {
    final router = await pumpApp(
      tester,
      sharing: _Sharing(),
      sender: _Sender(),
    );

    router.go(AppRoutes.householdExcludeGamesOf('hh_a'));
    await tester.pumpAndSettle();
    expect(find.byType(NotYetAvailableScreen), findsOneWidget);
  });
}
