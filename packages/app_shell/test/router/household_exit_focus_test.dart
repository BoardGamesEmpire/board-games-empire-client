import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:app_shell/app_shell.dart';
import 'package:bge_test_support/domain.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:household/household.dart';
import 'package:hydrated_bloc/hydrated_bloc.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:invites/invites.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

import '../support/active_server_fakes.dart';
import '../support/navigation.dart';
import '../support/no_later_recoveries.dart';

class _MockAppBootstrapCubit extends MockCubit<AppBootstrapState>
    with NoLaterRecoveries
    implements AppBootstrapCubit {}

class _MockStorage extends Mock implements Storage {}

class _MockHouseholdRepository extends Mock implements HouseholdRepository {}

class _MockMemberRemote extends Mock
    implements HouseholdMemberRemoteDataSource {}

class _MockHouseholdRemote extends Mock implements HouseholdRemoteDataSource {}

class _MockPartyInviteRemote extends Mock
    implements PartyInviteRemoteDataSource {}

/// Delivers a create as the real sender does once the server answers: the
/// optimistic row is reconciled onto the server's id, [_id].
class _FakeSender implements SyncOperationSender {
  _FakeSender(this._repository);

  final HouseholdRepository _repository;

  @override
  Future<SyncDelivery> deliver(String entryId, SyncOperation operation) async {
    final create = operation as CreateHouseholdOperation;
    await _repository.reconcileCreatedHousehold(
      _household(_id),
      localId: create.localId,
      completedSyncQueueId: entryId,
    );
    return const SyncDelivered(householdId: _id);
  }

  @override
  Future<SyncDelivery> deliverEntry(SyncQueueEntry entry) =>
      deliver(entry.id, entry.operation);
}

/// The household the user leaves or deletes.
const _id = 'hh_1';

/// A household listed above it, which stays.
const _otherId = 'hh_0';

const _localId = 'hh_local';

Household _household(
  String id, {
  String name = 'Sunday Crew',
  bool localOnly = false,
}) => Household(
  id: id,
  name: name,
  isDirty: localOnly,
  isLocalOnly: localOnly,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

HouseholdMember _member(
  String userId, {
  required String householdId,
  HouseholdRole role = HouseholdRole.householdOwner,
}) => HouseholdMember(
  id: 'm-$householdId-$userId',
  userId: userId,
  householdId: householdId,
  role: role,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

/// An invite to [_id] sent to the viewer, as the inbox reads it.
PartyInvite _received({
  HouseholdInviteStatus status = HouseholdInviteStatus.pending,
}) => PartyInvite(
  id: 'i_9',
  status: status,
  inviter: const UserSummary(id: 'u-other', username: 'bo'),
  context: const HouseholdInviteContext(
    householdId: _id,
    householdName: 'Sunday Crew',
    role: HouseholdRole.householdMember,
  ),
  expiresAt: DateTime.utc(2026, 10, 26, 12),
  createdAt: DateTime.utc(2026, 10, 19),
);

/// A way out of a household from its settings screen's Danger zone.
enum _Exit {
  leave(
    HouseholdSettingsScreen.leaveKey,
    HouseholdSettingsScreen.leaveConfirmKey,
    'You left Sunday Crew.',
  ),
  delete(
    HouseholdSettingsScreen.deleteKey,
    HouseholdSettingsScreen.deleteConfirmKey,
    'Deleted Sunday Crew.',
  );

  const _Exit(this.row, this.confirm, this.said);

  /// Key on the Danger zone's row.
  final Key row;

  /// Key on the confirm button of the dialog the row opens.
  final Key confirm;

  /// What the snack bar says once the user is out.
  final String said;
}

/// #743 through the real composition: where focus is once Leave (#479) or
/// Delete (#477) has popped the household's settings screen and the
/// household's own screen beneath it, for each way into the household.
///
/// Measured before this was built, with the keyboard: focus was on nothing
/// after a `go` straight to the household or to its settings, and after a
/// `go` to the create form the household replaced. From the list's Create
/// it was back on that button, and from the invite inbox on "Open
/// household", wherever the page's focus history happened to point. After a
/// screen reader's taps, which move no input focus, it was on nothing for
/// every way in but the list's row, which the list's own anchor covers
/// (#479).
///
/// Now the household's screen asks the page beneath for its heading as it
/// goes, so each of these ways in ends on the heading of the page the user
/// lands on, where a screen reader says it.
void main() {
  late _MockAppBootstrapCubit cubit;
  late _MockHouseholdRepository repository;
  late _MockPartyInviteRemote party;

  /// The household cache, standing in for the drift-backed one: a snapshot,
  /// then each change, for every subscriber.
  late List<Household> cache;
  late StreamController<List<Household>> cacheChanges;

  void cacheHolds(List<Household> households) {
    cache = households;
    cacheChanges.add(households);
  }

  setUpAll(() => registerFallbackValue(_household(_id)));

  setUp(() {
    cubit = _MockAppBootstrapCubit();
    final storage = _MockStorage();
    when(() => storage.read(any())).thenReturn(null);
    when(() => storage.write(any(), any<dynamic>())).thenAnswer((_) async {});
    when(() => storage.delete(any())).thenAnswer((_) async {});
    HydratedBloc.storage = storage;

    repository = _MockHouseholdRepository();
    party = _MockPartyInviteRemote();
    cacheChanges = StreamController<List<Household>>.broadcast();
    addTearDown(cacheChanges.close);
  });

  /// Pumps the app at home, signed in to a server where the viewer can take
  /// [exit] out of [_id]: a member beside its owner for Leave, its only
  /// owner for Delete. How they came by that role is not what is under
  /// test, so the roster says the same for every way in.
  ///
  /// With [cached] false the household is not on the device yet, as before a
  /// create.
  Future<GoRouter> pumpApp(
    WidgetTester tester, {
    required _Exit exit,
    bool cached = true,
  }) async {
    cache = [
      _household(_otherId, name: 'Alpha Crew'),
      if (cached) _household(_id),
    ];
    when(repository.watchHouseholds).thenAnswer((_) async* {
      yield cache;
      yield* cacheChanges.stream;
    });
    List<HouseholdMember> rosterOf(String id) => switch (exit) {
      _Exit.leave => [
        _member('u-owner', householdId: id),
        _member('u-me', householdId: id, role: HouseholdRole.householdMember),
      ],
      _Exit.delete => [_member('u-me', householdId: id)],
    };
    when(() => repository.watchMembers(any())).thenAnswer(
      (invocation) => Stream<List<HouseholdMember>>.value(
        rosterOf(invocation.positionalArguments.first as String),
      ),
    );
    when(() => repository.getCurrentUserMember(any())).thenAnswer(
      (invocation) async => rosterOf(
        invocation.positionalArguments.first as String,
      ).firstWhere((member) => member.userId == 'u-me'),
    );
    // The cache write after either exit: the viewer's own row goes, and with
    // it the household from every read.
    when(() => repository.removeCachedMember(any(), any())).thenAnswer(
      (_) async =>
          cacheHolds(cache.where((household) => household.id != _id).toList()),
    );
    when(
      () => repository.create(
        name: any(named: 'name'),
        description: any(named: 'description'),
        reach: any(named: 'reach'),
      ),
    ).thenAnswer((_) async {
      final local = _household(_localId, localOnly: true);
      cacheHolds([...cache, local]);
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
      cacheHolds([
        ...cache.where((household) => household.id != _localId),
        invocation.positionalArguments.first as Household,
      ]);
    });

    final memberRemote = _MockMemberRemote();
    when(() => memberRemote.leave(_id)).thenAnswer(
      (_) async => _member(
        'u-me',
        householdId: _id,
        role: HouseholdRole.householdMember,
      ),
    );
    final householdRemote = _MockHouseholdRemote();
    when(() => householdRemote.deleteHousehold(_id)).thenAnswer(
      (_) async => HouseholdDeletion(restorableUntil: DateTime.utc(2027, 1, 8)),
    );
    when(
      () => party.fetchInbox(
        page: any(named: 'page'),
        limit: any(named: 'limit'),
      ),
    ).thenAnswer(
      (_) async => PaginatedResult(
        items: [_received()],
        meta: const PaginationMeta(
          page: 1,
          limit: 25,
          total: 1,
          totalPages: 1,
          hasMore: false,
        ),
      ),
    );
    when(() => party.accept('i_9')).thenAnswer(
      (_) async => JoinedHousehold(
        _received(status: HouseholdInviteStatus.accepted),
        _id,
      ),
    );
    final departures = HouseholdDepartures();
    addTearDown(departures.dispose);

    when(() => cubit.activeServerScope).thenReturn(
      FakeActiveServerScope(
        buildActiveServer(
          FakeAuthRepository(initialSession: testAuthResponse()),
          householdRepository: repository,
          householdRemoteDataSource: householdRemote,
          householdMemberRemoteDataSource: memberRemote,
          householdRefresher: HouseholdRefresher(() async {}),
          householdDepartures: departures,
          householdRestorer: HouseholdRestorer(
            remote: householdRemote,
            onChanged: () async {},
            sessionIsLive: () => true,
          ),
          partyInviteRemoteDataSource: party,
          syncOperationSender: _FakeSender(repository),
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
    return tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
        as GoRouter;
  }

  /// Goes to [control] by Tab and presses Enter there, as a keyboard user
  /// does.
  Future<void> pressWithKeyboard(WidgetTester tester, Finder control) async {
    await tabUntilFocusWithin(tester, control);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  }

  /// Taps [control] as a screen reader's double tap does: a tap action on
  /// its semantics node, which moves no input focus.
  void tapWithScreenReader(WidgetTester tester, Finder control) {
    final node = tester.getSemantics(control);
    expect(
      node.getSemanticsData().hasAction(SemanticsAction.tap),
      isTrue,
      reason: 'no tap action on the node of $control',
    );
    node.owner!.performAction(node.id, SemanticsAction.tap);
  }

  /// The words a control found by [key] shows: its node is the one a screen
  /// reader taps.
  Finder wordsOf(Key key) =>
      find.descendant(of: find.byKey(key), matching: find.byType(Text)).first;

  /// From the household's own screen, or its settings screen: takes [exit]
  /// with the keyboard and lets both screens go.
  Future<void> exitWithKeyboard(WidgetTester tester, _Exit exit) async {
    if (find.byType(HouseholdSettingsScreen).evaluate().isEmpty) {
      await pressWithKeyboard(
        tester,
        find.byKey(HouseholdDetailScreen.settingsKey),
      );
      await tester.pumpAndSettle();
    }
    await pressWithKeyboard(tester, find.byKey(exit.row));
    await tester.pumpAndSettle();
    await pressWithKeyboard(tester, find.byKey(exit.confirm));
    await tester.pumpAndSettle();
  }

  /// Both screens went, and the snack bar says so.
  void expectOut(_Exit exit) {
    expect(
      find.byType(HouseholdSettingsScreen, skipOffstage: false),
      findsNothing,
    );
    expect(
      find.byType(HouseholdDetailScreen, skipOffstage: false),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.text(exit.said),
      ),
      findsOneWidget,
    );
  }

  /// Focus is on the app bar's title [title], the page's level 1 heading,
  /// and a screen reader is told so.
  void expectFocusOnHeading(WidgetTester tester, String title) {
    final heading = find.descendant(
      of: find.byType(AppBar),
      matching: find.text(title),
    );
    expect(heading, findsOneWidget);
    expect(
      FocusManager.instance.primaryFocus,
      same(Focus.of(tester.element(heading))),
      reason: 'focus is on ${FocusManager.instance.primaryFocus}',
    );
    expect(
      headingNode(tester, title, level: 1).flagsCollection.isFocused,
      Tristate.isTrue,
    );
  }

  /// Opens the create form from the list's button, fills it and sends it,
  /// all with the keyboard. The household's screen then takes the form's
  /// place.
  Future<void> createWithKeyboard(WidgetTester tester) async {
    expect(find.byType(CreateHouseholdScreen), findsOneWidget);
    await tester.enterText(
      find.byKey(CreateHouseholdForm.nameFieldKey),
      'Sunday Crew',
    );
    await pressWithKeyboard(
      tester,
      find.byKey(CreateHouseholdForm.submitButtonKey),
    );
    await tester.pumpAndSettle();
    expect(find.byType(CreateHouseholdScreen), findsNothing);
    expect(find.byType(HouseholdDetailScreen), findsOneWidget);
  }

  for (final exit in _Exit.values) {
    group('after ${exit.name} from the keyboard (#743)', () {
      testWidgets('from a go straight to the household, focus is on the '
          "list's heading", (tester) async {
        // A deep link or a web reload: go_router builds the list beneath,
        // which never had focus.
        final semantics = tester.ensureSemantics();
        // Disposed in a finally, not a teardown: flutter_test checks for
        // live handles before teardowns run.
        try {
          final router = await pumpApp(tester, exit: exit);
          router.go(AppRoutes.householdDetailOf(_id));
          await tester.pumpAndSettle();

          await exitWithKeyboard(tester, exit);

          expectOut(exit);
          expect(find.byType(HouseholdListScreen), findsOneWidget);
          expectFocusOnHeading(tester, 'Households');
        } finally {
          semantics.dispose();
        }
      });

      testWidgets("from a go straight to the household's settings, focus is "
          "on the list's heading", (tester) async {
        final semantics = tester.ensureSemantics();
        // Disposed in a finally, not a teardown: flutter_test checks for
        // live handles before teardowns run.
        try {
          final router = await pumpApp(tester, exit: exit);
          router.go(AppRoutes.householdSettingsOf(_id));
          await tester.pumpAndSettle();

          await exitWithKeyboard(tester, exit);

          expectOut(exit);
          expect(find.byType(HouseholdListScreen), findsOneWidget);
          expectFocusOnHeading(tester, 'Households');
        } finally {
          semantics.dispose();
        }
      });

      testWidgets('from a household that replaced a create form gone '
          "straight to, focus is on the list's heading", (tester) async {
        final semantics = tester.ensureSemantics();
        // Disposed in a finally, not a teardown: flutter_test checks for
        // live handles before teardowns run.
        try {
          final router = await pumpApp(tester, exit: exit, cached: false);
          router.go(AppRoutes.householdCreate);
          await tester.pumpAndSettle();
          await createWithKeyboard(tester);

          await exitWithKeyboard(tester, exit);

          expectOut(exit);
          expect(find.byType(HouseholdListScreen), findsOneWidget);
          expectFocusOnHeading(tester, 'Households');
        } finally {
          semantics.dispose();
        }
      });

      testWidgets('from a household that replaced the create form the list '
          "opened, focus is on the list's heading, not back on Create", (
        tester,
      ) async {
        // The list last focused its Create button, which opened the form
        // the household replaced. Left to the framework, focus went back
        // there.
        final semantics = tester.ensureSemantics();
        // Disposed in a finally, not a teardown: flutter_test checks for
        // live handles before teardowns run.
        try {
          await pumpApp(tester, exit: exit, cached: false);
          await openMenuEntry(tester, 'households');
          await pressWithKeyboard(
            tester,
            find.byKey(HouseholdListScreen.createFabKey),
          );
          await tester.pumpAndSettle();
          await createWithKeyboard(tester);

          await exitWithKeyboard(tester, exit);

          expectOut(exit);
          expect(find.byType(HouseholdListScreen), findsOneWidget);
          expectFocusOnHeading(tester, 'Households');
        } finally {
          semantics.dispose();
        }
      });

      testWidgets("from the invite inbox, focus is on the inbox's heading, "
          'not back on Open household', (tester) async {
        // The inbox last focused the button that opened the household,
        // which is still in its banner. Left to the framework, focus went
        // back there, on a household the user is no longer in.
        final semantics = tester.ensureSemantics();
        // Disposed in a finally, not a teardown: flutter_test checks for
        // live handles before teardowns run.
        try {
          await pumpApp(tester, exit: exit);
          await openMenuEntry(tester, 'invites');
          await pressWithKeyboard(
            tester,
            find.byKey(InviteInboxScreen.acceptKey('i_9')),
          );
          await tester.pumpAndSettle();
          await pressWithKeyboard(
            tester,
            find.byKey(InviteInboxScreen.openHouseholdKey),
          );
          await tester.pumpAndSettle();
          expect(find.byType(HouseholdDetailScreen), findsOneWidget);

          await exitWithKeyboard(tester, exit);

          expectOut(exit);
          expect(find.byType(InviteInboxScreen), findsOneWidget);
          expectFocusOnHeading(tester, 'Invites');
        } finally {
          semantics.dispose();
        }
      });

      testWidgets("from a list row, focus is on the list's heading", (
        tester,
      ) async {
        // The list's own anchor already put it there (#479): the row the
        // user came from is gone, and the framework's choice was the row
        // above.
        final semantics = tester.ensureSemantics();
        // Disposed in a finally, not a teardown: flutter_test checks for
        // live handles before teardowns run.
        try {
          await pumpApp(tester, exit: exit);
          await openMenuEntry(tester, 'households');
          await pressWithKeyboard(
            tester,
            find.byKey(HouseholdListScreen.rowKey(_id)),
          );
          await tester.pumpAndSettle();
          expect(find.byType(HouseholdDetailScreen), findsOneWidget);

          await exitWithKeyboard(tester, exit);

          expectOut(exit);
          expect(find.byKey(HouseholdListScreen.rowKey(_id)), findsNothing);
          expectFocusOnHeading(tester, 'Households');
        } finally {
          semantics.dispose();
        }
      });
    });
  }

  group('after a screen reader leaves (#743)', () {
    /// From the household's own screen: opens its settings, leaves and
    /// confirms, each by a screen reader's tap.
    Future<void> leaveWithScreenReader(WidgetTester tester) async {
      tapWithScreenReader(
        tester,
        find.byKey(HouseholdDetailScreen.settingsKey),
      );
      await tester.pumpAndSettle();
      final leave = find.byKey(HouseholdSettingsScreen.leaveKey);
      await tester.ensureVisible(leave);
      await tester.pumpAndSettle();
      tapWithScreenReader(tester, leave);
      await tester.pumpAndSettle();
      tapWithScreenReader(
        tester,
        find.byKey(HouseholdSettingsScreen.leaveConfirmKey),
      );
      await tester.pumpAndSettle();
    }

    testWidgets("from the invite inbox, focus is on the inbox's heading", (
      tester,
    ) async {
      // A tap action moves no input focus, so the inbox had none to give
      // back: focus was on the page itself, which says nothing.
      final semantics = tester.ensureSemantics();
      // Disposed in a finally, not a teardown: flutter_test checks for
      // live handles before teardowns run.
      try {
        await pumpApp(tester, exit: _Exit.leave);
        await openMenuEntry(tester, 'invites');
        tapWithScreenReader(
          tester,
          wordsOf(InviteInboxScreen.acceptKey('i_9')),
        );
        await tester.pumpAndSettle();
        tapWithScreenReader(
          tester,
          wordsOf(InviteInboxScreen.openHouseholdKey),
        );
        await tester.pumpAndSettle();
        expect(find.byType(HouseholdDetailScreen), findsOneWidget);

        await leaveWithScreenReader(tester);

        expectOut(_Exit.leave);
        expect(find.byType(InviteInboxScreen), findsOneWidget);
        expectFocusOnHeading(tester, 'Invites');
      } finally {
        semantics.dispose();
      }
    });

    testWidgets("from a go straight to the household, focus is on the list's "
        'heading', (tester) async {
      final semantics = tester.ensureSemantics();
      // Disposed in a finally, not a teardown: flutter_test checks for
      // live handles before teardowns run.
      try {
        final router = await pumpApp(tester, exit: _Exit.leave);
        router.go(AppRoutes.householdDetailOf(_id));
        await tester.pumpAndSettle();

        await leaveWithScreenReader(tester);

        expectOut(_Exit.leave);
        expect(find.byType(HouseholdListScreen), findsOneWidget);
        expectFocusOnHeading(tester, 'Households');
      } finally {
        semantics.dispose();
      }
    });
  });

  group('what the hand-off leaves alone (#743)', () {
    testWidgets('focus the user moves while the screens go stays where they '
        'put it', (tester) async {
      final router = await pumpApp(tester, exit: _Exit.leave);
      router.go(AppRoutes.householdSettingsOf(_id));
      await tester.pumpAndSettle();
      await pressWithKeyboard(
        tester,
        find.byKey(HouseholdSettingsScreen.leaveKey),
      );
      await tester.pumpAndSettle();
      await pressWithKeyboard(
        tester,
        find.byKey(HouseholdSettingsScreen.leaveConfirmKey),
      );
      // Into the exit, with both screens still on their way out.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.byType(HouseholdDetailScreen, skipOffstage: false),
        findsOneWidget,
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final moved = FocusManager.instance.primaryFocus;
      expect(moved, isNot(isA<FocusScopeNode>()));
      await tester.pumpAndSettle();

      expectOut(_Exit.leave);
      expect(FocusManager.instance.primaryFocus, same(moved));
      expect(
        focusIsWithin(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.text('Households'),
          ),
        ),
        isFalse,
      );
    });

    testWidgets('Back from a household the user is still in gives focus '
        'back to the control that opened it', (tester) async {
      // No one left or deleted anything, so nothing asks for the heading.
      final router = await pumpApp(tester, exit: _Exit.leave);
      await openMenuEntry(tester, 'invites');
      await pressWithKeyboard(
        tester,
        find.byKey(InviteInboxScreen.acceptKey('i_9')),
      );
      await tester.pumpAndSettle();
      await pressWithKeyboard(
        tester,
        find.byKey(InviteInboxScreen.openHouseholdKey),
      );
      await tester.pumpAndSettle();
      expect(find.byType(HouseholdDetailScreen), findsOneWidget);

      router.pop();
      await tester.pumpAndSettle();

      expect(find.byType(InviteInboxScreen), findsOneWidget);
      expect(
        focusIsWithin(find.byKey(InviteInboxScreen.openHouseholdKey)),
        isTrue,
      );
    });
  });
}
