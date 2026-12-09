import 'dart:async';

import 'package:app_shell/app_shell.dart';
import 'package:bge_test_support/domain.dart';
import 'package:bge_test_support/session.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:household/household.dart';
import 'package:hydrated_bloc/hydrated_bloc.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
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

class _MockHouseholdRemoteDataSource extends Mock
    implements HouseholdRemoteDataSource {}

/// Delivers a create the way the real sender does when the server answers:
/// the optimistic row is reconciled onto the server's id, then reported
/// delivered. With [offline] set it fails instead, leaving it queued.
class _FakeSender implements SyncOperationSender {
  _FakeSender(this._repository);

  final HouseholdRepository _repository;

  bool offline = false;

  /// When set, delivery waits for it: the server has yet to answer.
  Completer<void>? held;

  @override
  Future<SyncDelivery> deliver(String entryId, SyncOperation operation) async {
    await held?.future;
    if (offline) {
      return SyncFailed(SyncFailure.unreachable, Exception('offline'));
    }
    final create = operation as CreateHouseholdOperation;
    await _repository.reconcileCreatedHousehold(
      _household(_serverId),
      localId: create.localId,
      completedSyncQueueId: entryId,
    );
    return const SyncDelivered(householdId: _serverId);
  }

  @override
  Future<SyncDelivery> deliverEntry(SyncQueueEntry entry) =>
      deliver(entry.id, entry.operation);
}

const _localId = 'hh_local';
const _serverId = 'hh_server';

Household _household(String id, {bool localOnly = false}) => Household(
  id: id,
  name: 'Sunday Crew',
  isDirty: localOnly,
  isLocalOnly: localOnly,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

HouseholdMember _member(String householdId) => HouseholdMember(
  id: 'm-u-me',
  userId: 'u-me',
  householdId: householdId,
  role: HouseholdRole.householdOwner,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

/// Exercises `_buildCreateHouseholdRoute`'s navigation on success (#271)
/// through the real composition — the half
/// `create_household_screen_test.dart` cannot reach, because asserting "back
/// lands on the list, never on the spent form" needs a real back stack.
///
/// Both of #271's route criteria are here, and since #308 they are one
/// mechanism reached two ways:
///
/// - **The drawer path** (drawer → list → FAB → create) has the pushed list
///   route beneath the form, so the replace leaves it there and back pops
///   onto it, with home still beneath that.
/// - **Direct entry** (a `go` to the create route; nothing in the app does
///   this today) has the list beneath too, because create is the list's
///   child: go_router builds the parent for a `go`. The replace swaps create
///   for the detail screen within that stack, and back pops onto the list.
void main() {
  late _MockAppBootstrapCubit cubit;
  late Storage storage;
  late _MockHouseholdRepository repository;
  late _FakeSender sender;

  /// The local cache, standing in for the drift-backed one. Stateful on
  /// purpose: the destination renders from the cache (#271's third
  /// acceptance criterion), so a fixture that never gains the household
  /// would send every one of these tests to the not-found surface and prove
  /// nothing about where the user landed.
  late List<Household> cache;
  late StreamController<List<Household>> cacheChanges;

  void cacheHolds(List<Household> households) {
    cache = households;
    cacheChanges.add(households);
  }

  setUpAll(() => registerFallbackValue(_household(_serverId)));

  setUp(() {
    cubit = _MockAppBootstrapCubit();
    storage = _MockStorage();
    when(() => storage.read(any())).thenReturn(null);
    when(() => storage.write(any(), any<dynamic>())).thenAnswer((_) async {});
    when(() => storage.delete(any())).thenAnswer((_) async {});
    HydratedBloc.storage = storage;

    repository = _MockHouseholdRepository();
    sender = _FakeSender(repository);

    // Empty to begin with: the list is where the user starts, and the
    // household under test is the one they are about to create.
    cache = const [];
    cacheChanges = StreamController<List<Household>>.broadcast();
    addTearDown(cacheChanges.close);

    // Snapshot then updates, for every subscriber — the list bloc subscribes
    // before the create, the detail bloc after it.
    when(repository.watchHouseholds).thenAnswer((_) async* {
      yield cache;
      yield* cacheChanges.stream;
    });
    when(() => repository.watchMembers(any())).thenAnswer(
      (invocation) => Stream<List<HouseholdMember>>.value([
        _member(invocation.positionalArguments.first as String),
      ]),
    );
    when(() => repository.getCurrentUserMember(any())).thenAnswer(
      (invocation) async =>
          _member(invocation.positionalArguments.first as String),
    );
    when(
      () => repository.create(
        name: any(named: 'name'),
        description: any(named: 'description'),
        reach: any(named: 'reach'),
      ),
    ).thenAnswer((_) async {
      final local = _household(_localId, localOnly: true);
      cacheHolds([local]);
      return (
        household: local,
        syncQueueId: 'q1',
        operation: CreateHouseholdOperation(
          localId: local.id,
          name: local.name,
        ),
      );
    });
    when(
      () => repository.reconcileCreatedHousehold(
        any(),
        localId: any(named: 'localId'),
        completedSyncQueueId: any(named: 'completedSyncQueueId'),
      ),
    ).thenAnswer((invocation) async {
      // What the real reconcile does to the cache: the optimistic row is
      // replaced by the server-confirmed one, under the canonical id.
      cacheHolds([invocation.positionalArguments.first as Household]);
    });
  });

  Future<void> pumpApp(
    WidgetTester tester, {
    HouseholdHydrationStatus? hydrationStatus,
    bool withSender = true,
    HouseholdRemoteDataSource? remote,
    SessionLease? lease,
    _NextSessionContainer? nextSession,
  }) async {
    final server = buildActiveServer(
      FakeAuthRepository(initialSession: testAuthResponse()),
      householdRepository: repository,
      // The create route's guard needs the sender, unlike the list's and the
      // detail's (#269).
      syncOperationSender: withSender ? sender : null,
      householdRemoteDataSource: remote,
      householdHydrationStatus: hydrationStatus,
      sessionLease: lease,
    );
    when(() => cubit.activeServerScope).thenReturn(
      FakeActiveServerScope(
        nextSession == null
            ? server
            : ActiveServer(
                serverId: server.serverId,
                displayName: server.displayName,
                identity: server.identity,
                container: nextSession.._base = server.container,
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

  GoRouter routerOf(WidgetTester tester) =>
      tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
          as GoRouter;

  Future<void> submitTheForm(WidgetTester tester) async {
    await tester.enterText(
      find.byKey(CreateHouseholdForm.nameFieldKey),
      'Sunday Crew',
    );
    await tester.tap(find.byKey(CreateHouseholdForm.submitButtonKey));
    await tester.pumpAndSettle();
  }

  // The create route sends through the sender (#121), so a container
  // without one can't create, whatever else it holds. The household client
  // alone used to be the gate.
  group('a container without the sender offers no create (#121)', () {
    testWidgets('the list shows no create button', (tester) async {
      await pumpApp(
        tester,
        withSender: false,
        remote: _MockHouseholdRemoteDataSource(),
      );

      routerOf(tester).go(AppRoutes.household);
      await tester.pumpAndSettle();

      expect(find.byType(HouseholdListScreen), findsOneWidget);
      expect(find.byKey(HouseholdListScreen.createFabKey), findsNothing);
    });

    testWidgets('the create route falls back', (tester) async {
      await pumpApp(
        tester,
        withSender: false,
        remote: _MockHouseholdRemoteDataSource(),
      );

      routerOf(tester).go(AppRoutes.householdCreate);
      await tester.pumpAndSettle();

      expect(find.byType(CreateHouseholdScreen), findsNothing);
      expect(find.byType(NotYetAvailableScreen), findsOneWidget);
    });
  });

  group('BgeApp create-household navigation (#271)', () {
    testWidgets('the drawer path lands on the detail screen, and back goes to '
        'the list', (tester) async {
      await pumpApp(tester);

      await tester.tap(find.byIcon(Icons.menu));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(MenuDrawer.entryKey('households')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(HouseholdListScreen.createFabKey));
      await tester.pumpAndSettle();
      expect(find.byType(CreateHouseholdScreen), findsOneWidget);

      await submitTheForm(tester);

      expect(find.byType(HouseholdDetailScreen), findsOneWidget);
      expect(find.byType(CreateHouseholdScreen), findsNothing);
      expect(
        routerOf(tester).state.matchedLocation,
        AppRoutes.householdDetailOf(_serverId),
      );
      // The household itself, not the not-found surface: the destination
      // resolves from the cache the create just wrote.
      expect(find.text('Sunday Crew'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(HouseholdListScreen), findsOneWidget);
      expect(
        find.byType(CreateHouseholdScreen),
        findsNothing,
        reason: 'the spent form was replaced, not pushed over (#271)',
      );
    });

    // #465: pages animate now, so a form the user left is still mounted for
    // its exit transition, and a create can answer inside it.
    testWidgets('a create that answers after the user went back leaves the '
        'list open', (tester) async {
      await pumpApp(tester);
      routerOf(tester).go(AppRoutes.household);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(HouseholdListScreen.createFabKey));
      await tester.pumpAndSettle();

      final held = sender.held = Completer<void>();
      await tester.enterText(
        find.byKey(CreateHouseholdForm.nameFieldKey),
        'Sunday Crew',
      );
      await tester.tap(find.byKey(CreateHouseholdForm.submitButtonKey));
      await tester.pump();
      await tester.tap(find.byType(BackButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.byType(CreateHouseholdScreen, skipOffstage: false),
        findsOneWidget,
        reason: 'the form is still on its way out',
      );

      held.complete();
      await tester.pumpAndSettle();

      expect(find.byType(CreateHouseholdScreen), findsNothing);
      expect(find.byType(HouseholdDetailScreen), findsNothing);
      expect(find.byType(HouseholdListScreen), findsOneWidget);
    });

    // #928: the shell ends a session in the same turn it routes away, and the
    // form's route stays current until the next frame, so a create that
    // answers in that turn would open the previous account's household.
    testWidgets('a create that answers in the turn its session ends opens no '
        'household (#928)', (tester) async {
      final lease = FakeSessionLease();
      await pumpApp(tester, lease: lease);
      routerOf(tester).go(AppRoutes.householdCreate);
      await tester.pumpAndSettle();

      final held = sender.held = Completer<void>();
      await tester.enterText(
        find.byKey(CreateHouseholdForm.nameFieldKey),
        'Sunday Crew',
      );
      await tester.tap(find.byKey(CreateHouseholdForm.submitButtonKey));
      await tester.pump();

      lease.isLive = false;
      held.complete();
      await tester.pumpAndSettle();

      expect(find.byType(HouseholdDetailScreen), findsNothing);
      expect(routerOf(tester).state.uri.path, AppRoutes.householdCreate);
    });

    // #321: on web the form has a browser history entry of its own, which
    // the detail must take over rather than follow.
    testWidgets('browser Back from the new household goes to the list', (
      tester,
    ) async {
      final history = FakeBrowserHistory.install(tester);
      await pumpApp(tester);
      routerOf(tester).go(AppRoutes.household);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(HouseholdListScreen.createFabKey));
      await tester.pumpAndSettle();

      await submitTheForm(tester);
      expect(history.locations, [
        AppRoutes.home,
        AppRoutes.household,
        AppRoutes.householdDetailOf(_serverId),
      ]);

      await history.back();

      expect(find.byType(HouseholdListScreen), findsOneWidget);
      expect(find.byType(CreateHouseholdScreen), findsNothing);
    });

    testWidgets('direct entry lands on the detail screen, and back goes to '
        'the list', (tester) async {
      await pumpApp(tester);

      // Nothing pushed first — the case #162 was reported against, when
      // this left the new household's screen alone on the stack.
      routerOf(tester).go(AppRoutes.householdCreate);
      await tester.pumpAndSettle();
      expect(find.byType(CreateHouseholdScreen), findsOneWidget);

      await submitTheForm(tester);

      expect(find.byType(HouseholdDetailScreen), findsOneWidget);
      expect(find.byType(CreateHouseholdScreen), findsNothing);
      expect(find.text('Sunday Crew'), findsOneWidget);

      // The app bar's own back button: the list built beneath the create
      // route is still there once the form has been replaced (#308).
      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(HouseholdListScreen), findsOneWidget);
      expect(find.byType(CreateHouseholdScreen), findsNothing);
    });

    testWidgets('a queued household navigates identically, on its local id', (
      tester,
    ) async {
      // The server never answers, so the household is created locally and
      // left queued. It is still a household, and #269's badge carries the
      // state — so the destination is the same, addressed by the optimistic
      // local id. (A later reconcile remapping that id is #306.)
      sender.offline = true;

      await pumpApp(tester);
      routerOf(tester).go(AppRoutes.householdCreate);
      await tester.pumpAndSettle();

      await submitTheForm(tester);

      expect(find.byType(HouseholdDetailScreen), findsOneWidget);
      expect(
        routerOf(tester).state.matchedLocation,
        AppRoutes.householdDetailOf(_localId),
      );
      verifyNever(
        () => repository.reconcileCreatedHousehold(
          any(),
          localId: any(named: 'localId'),
          completedSyncQueueId: any(named: 'completedSyncQueueId'),
        ),
      );
    });
  });

  group('a create clears the staleness window (#300)', () {
    /// A status whose last pass succeeded and has not aged out — the state
    /// in which the window would otherwise suppress the next entry's pass.
    HouseholdHydrationStatus freshlyRefreshed() {
      final status =
          HouseholdHydrationStatus(
              now: () => DateTime.utc(2026, 8, 27, 12),
            )
            ..started()
            ..finished(HydrateOutcome.complete);
      addTearDown(status.close);
      return status;
    }

    testWidgets('creating a household drops the timestamp', (tester) async {
      // A create makes the local set stale by definition, so the next entry
      // re-hydrates rather than waiting out the remaining minutes. The
      // invalidation belongs to *mutation*, and the composition root is where
      // mutations are already wired (#300) — which is the hook a membership
      // change reaches too, through `refreshAfterMembershipChange` (#480,
      // #122).
      final status = freshlyRefreshed();
      expect(status.sinceRefresh, isNotNull);

      await pumpApp(tester, hydrationStatus: status);
      await tester.tap(find.byIcon(Icons.menu));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(MenuDrawer.entryKey('households')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(HouseholdListScreen.createFabKey));
      await tester.pumpAndSettle();

      await submitTheForm(tester);

      expect(find.byType(HouseholdDetailScreen), findsOneWidget);
      expect(status.sinceRefresh, isNull);
    });

    testWidgets('the state itself is untouched — the rows we have are still '
        'the rows we have', (tester) async {
      final status = freshlyRefreshed();

      await pumpApp(tester, hydrationStatus: status);
      await tester.tap(find.byIcon(Icons.menu));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(MenuDrawer.entryKey('households')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(HouseholdListScreen.createFabKey));
      await tester.pumpAndSettle();

      await submitTheForm(tester);

      // Not `running` and not `failed`: nothing is in flight and nothing
      // failed. Only the claim that the set is current went away.
      expect(status.state, equals(HydrationState.refreshed));
    });

    // #928: the status resolves from the container when the create answers,
    // so after a user switch it is the next user's.
    testWidgets('a create that answers after its session ended leaves the '
        "next session's window alone (#928)", (tester) async {
      final status = freshlyRefreshed();
      final lease = FakeSessionLease();
      final container = _NextSessionContainer();
      await pumpApp(
        tester,
        hydrationStatus: status,
        lease: lease,
        nextSession: container,
      );
      routerOf(tester).go(AppRoutes.householdCreate);
      await tester.pumpAndSettle();
      final held = sender.held = Completer<void>();
      await tester.enterText(
        find.byKey(CreateHouseholdForm.nameFieldKey),
        'Sunday Crew',
      );
      await tester.tap(find.byKey(CreateHouseholdForm.submitButtonKey));
      await tester.pump();

      // The next session, live, with a window of its own: what a lookup made
      // when the create answers would find.
      lease.isLive = false;
      final next = freshlyRefreshed();
      container
        ..lease = FakeSessionLease()
        ..status = next;
      held.complete();
      await tester.pumpAndSettle();

      expect(status.sinceRefresh, isNotNull);
      expect(next.sinceRefresh, isNotNull);
    });

    testWidgets('a composition with no hydration status still creates', (
      tester,
    ) async {
      // The #137 path: no household client means no status to invalidate,
      // and a create must not care.
      await pumpApp(tester);
      await tester.tap(find.byIcon(Icons.menu));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(MenuDrawer.entryKey('households')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(HouseholdListScreen.createFabKey));
      await tester.pumpAndSettle();

      await submitTheForm(tester);

      expect(find.byType(HouseholdDetailScreen), findsOneWidget);
    });
  });
}

/// A server's container whose session-scoped [SessionLease] and
/// [HouseholdHydrationStatus] the test replaces, as the next session's
/// registrations replace the last one's. Everything else is [_base]'s.
class _NextSessionContainer implements DependencyContainer {
  late DependencyContainer _base;

  SessionLease? lease;
  HouseholdHydrationStatus? status;

  Object? _replaced<T extends Object>() {
    if (T == SessionLease) return lease;
    if (T == HouseholdHydrationStatus) return status;
    return null;
  }

  @override
  T get<T extends Object>() => (_replaced<T>() as T?) ?? _base.get<T>();

  @override
  bool isRegistered<T extends Object>() =>
      _replaced<T>() != null || _base.isRegistered<T>();

  @override
  void registerSingleton<T extends Object>(
    T instance, {
    FutureOr<void> Function(T instance)? dispose,
  }) => _base.registerSingleton<T>(instance, dispose: dispose);

  @override
  void registerLazySingleton<T extends Object>(
    T Function() factory, {
    FutureOr<void> Function(T instance)? dispose,
  }) => _base.registerLazySingleton<T>(factory, dispose: dispose);

  @override
  void registerFactory<T extends Object>(T Function() factory) =>
      _base.registerFactory<T>(factory);

  @override
  Future<void> dispose() => _base.dispose();
}
