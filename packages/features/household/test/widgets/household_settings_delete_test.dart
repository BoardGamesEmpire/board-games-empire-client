import 'dart:async';

import 'package:bge_test_support/session.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

class _MockHouseholdRepository extends Mock implements HouseholdRepository {}

class _MockHouseholdRemote extends Mock implements HouseholdRemoteDataSource {}

class _MockMemberRemote extends Mock
    implements HouseholdMemberRemoteDataSource {}

const _id = 'h-1';

Household _household(String id, {String name = 'Sunday Crew'}) => Household(
  id: id,
  name: name,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

HouseholdMember _member(
  String userId, {
  HouseholdRole? role = HouseholdRole.householdMember,
  String? displayName,
}) => HouseholdMember(
  id: 'm-$userId',
  userId: userId,
  householdId: _id,
  role: role,
  displayName: displayName,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

/// The server's yes: with [undo], the end of the window an owner has to
/// restore the household in.
HouseholdDeletion _deleted({bool undo = true}) =>
    HouseholdDeletion(restorableUntil: undo ? DateTime.utc(2027, 1, 8) : null);

const _onlineOnlyCopy = "Available when you're online";
const _deleteCopy = 'Delete household';
const _deletingCopy = 'Deleting\u{2026}';
const _leavingCopy = 'Leaving\u{2026}';
const _deletedCopy = 'Deleted Sunday Crew.';
const _restoredCopy = 'Sunday Crew is back.';
const _restoreOfflineCopy =
    "Restoring needs a connection. Try again once you're online.";
const _beneathCopy = 'The page beneath';
const _goneCopy = 'This household was already deleted.';
const _refusedCopy = 'Only an owner can delete this household.';
const _failedCopy =
    "Couldn't delete the household. Check your connection and try again.";

final HouseholdMember _owner = _member(
  'u-me',
  role: HouseholdRole.householdOwner,
);
final HouseholdMember _coOwner = _member(
  'u-2',
  role: HouseholdRole.householdOwner,
  displayName: 'Zed',
);

/// Pins the Delete row in the household settings screen's Danger zone (#477,
/// #1272): who is offered it, when it is disabled, its confirmation, the
/// request it sends, how the screens go once it is done, the "Deleted
/// ‹name›" snack bar with its Undo (#413), and the banners a failure shows.
void main() {
  late _MockHouseholdRepository repository;
  late _MockHouseholdRemote remote;
  late _MockMemberRemote memberRemote;
  late StreamController<List<Household>> households;
  late StreamController<List<HouseholdMember>> members;
  late HouseholdHydrationStatus status;
  late int backs;
  late int refreshes;
  late int restoreRefreshes;
  late FakeSessionLease lease;
  late HouseholdDepartures departures;
  late HouseholdRestorer restorer;

  /// What each notification of the departures said of the household: held,
  /// then departed.
  late List<(bool, bool)> heard;

  setUp(() {
    repository = _MockHouseholdRepository();
    remote = _MockHouseholdRemote();
    memberRemote = _MockMemberRemote();
    households = StreamController<List<Household>>.broadcast();
    members = StreamController<List<HouseholdMember>>.broadcast();
    status = HouseholdHydrationStatus();
    backs = 0;
    refreshes = 0;
    restoreRefreshes = 0;
    lease = FakeSessionLease();
    departures = HouseholdDepartures();
    restorer = HouseholdRestorer(
      remote: remote,
      onChanged: () async => restoreRefreshes++,
      sessionIsLive: () => lease.isLive,
    );
    heard = [];
    departures.addListener(
      () => heard.add((departures.isHeld(_id), departures.hasDeparted(_id))),
    );
    when(repository.watchHouseholds).thenAnswer((_) => households.stream);
    when(
      () => repository.watchMembers(any()),
    ).thenAnswer((_) => members.stream);
    when(
      () => repository.getCurrentUserMember(any()),
    ).thenAnswer((_) async => _owner);
    when(
      () => repository.removeCachedMember(any(), any()),
    ).thenAnswer((_) async {});
  });

  tearDown(() {
    unawaited(households.close());
    unawaited(members.close());
    unawaited(status.close());
    departures.dispose();
  });

  Widget harness({
    void Function(BuildContext context)? onBack,
    HouseholdDepartures? departures,
    HouseholdRemoteDataSource? households,
    HouseholdRestorer? restorer,
    HouseholdMemberRemoteDataSource? members,
    Future<void> Function()? onMembershipChanged,
    TextScaler? textScaler,
    ThemeData? theme,
    ValueListenable<bool>? offline,
    bool Function()? isOnline,
    bool pushed = false,
    SessionLease? session,
  }) {
    // Made for each route, so a screen opened again has its own hydration
    // stream, as the app's does.
    Widget settings() => HouseholdSettingsScreen(
      householdId: _id,
      repository: repository,
      session: session ?? lease,
      hydration: status.watch(),
      onBack: onBack,
      departures: departures,
      households: households,
      restorer: restorer,
      isOnline: isOnline,
      members: members,
      onMembershipChanged: onMembershipChanged,
    );
    return MaterialApp(
      theme: theme ?? BgeTheme.light(),
      localizationsDelegates: HouseholdLocalizations.localizationsDelegates,
      supportedLocales: HouseholdLocalizations.supportedLocales,
      builder: (context, child) {
        // No scale of its own unless asked: an audit cell sets the view's.
        final app = textScaler == null
            ? child!
            : MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: textScaler),
                child: child!,
              );
        if (offline == null) return app;
        // As the shell hosts it, above the navigator, so dialogs read it too.
        return ValueListenableBuilder<bool>(
          valueListenable: offline,
          child: app,
          builder: (context, isOffline, app) => BgeConnectivityScope(
            offline: isOffline,
            noticeShowing: isOffline,
            onlineOnlyReason: _onlineOnlyCopy,
            child: app!,
          ),
        );
      },
      // Pushed, the screen is a route of its own over a page, as the app has
      // it over the household.
      home: pushed ? null : settings(),
      routes: pushed
          ? {
              '/': (_) => const Scaffold(body: Text(_beneathCopy)),
              '/settings': (_) => settings(),
            }
          : const {},
      initialRoute: pushed ? '/settings' : null,
    );
  }

  /// The settings screen as the app composes it: pushed over
  /// [_beneathCopy], with the session's departures, the household client
  /// and its refresh, the restorer, Leave's member client beside them, and
  /// an `onBack` that pops. [withDepartures] false leaves the going to
  /// `onBack`.
  Widget withDelete({
    bool withDepartures = true,
    bool noRestorer = false,
    ValueListenable<bool>? offline,
    bool Function()? isOnline,
    TextScaler? textScaler,
    ThemeData? theme,
  }) => harness(
    onBack: (context) {
      backs++;
      Navigator.of(context).pop();
    },
    departures: withDepartures ? departures : null,
    households: remote,
    restorer: noRestorer ? null : restorer,
    members: memberRemote,
    onMembershipChanged: () async => refreshes++,
    offline: offline,
    isOnline: isOnline,
    textScaler: textScaler,
    theme: theme,
    pushed: true,
  );

  /// Lands the household plus its roster and lets the identity future
  /// resolve, which is the ordinary "screen has loaded" position. The viewer
  /// owns it beside a co-owner by default, so both rows are enabled.
  Future<void> settleWith(
    WidgetTester tester, {
    Household? household,
    List<HouseholdMember>? roster,
  }) async {
    households.add([household ?? _household(_id)]);
    members.add(roster ?? [_owner, _coOwner]);
    await tester.pumpAndSettle();
  }

  Finder deleteRow() => find.byKey(HouseholdSettingsScreen.deleteKey);

  Finder leaveRow() => find.byKey(HouseholdSettingsScreen.leaveKey);

  ListTile deleteTile(WidgetTester tester) =>
      tester.widget<ListTile>(deleteRow());

  ListTile leaveTile(WidgetTester tester) =>
      tester.widget<ListTile>(leaveRow());

  Finder inRow(String text) =>
      find.descendant(of: deleteRow(), matching: find.text(text));

  Finder confirm() => find.byKey(HouseholdSettingsScreen.deleteConfirmKey);

  Finder cancel() => find.widgetWithText(TextButton, 'Cancel');

  Finder failure() => find.byKey(HouseholdSettingsScreen.deleteFailureKey);

  Finder inFailure(String text) =>
      find.descendant(of: failure(), matching: find.text(text));

  Finder dismiss() => find.descendant(
    of: failure(),
    matching: find.widgetWithText(TextButton, 'Dismiss'),
  );

  BgeBannerTone toneOf(WidgetTester tester) =>
      tester.widget<BgeInlineBanner>(failure()).tone;

  Finder inSnackBar(String copy) =>
      find.descendant(of: find.byType(SnackBar), matching: find.text(copy));

  Finder undo() => find.descendant(
    of: find.byType(SnackBar),
    matching: find.byKey(HouseholdSettingsScreen.undoKey),
  );

  /// The Danger zone's heading, the last heading above the Delete row.
  Finder dangerHeading() => find.descendant(
    of: find.byKey(HouseholdSettingsScreen.dangerZoneKey),
    matching: find.text('Danger zone'),
  );

  FocusNode dangerFocus(WidgetTester tester) =>
      Focus.of(tester.element(dangerHeading()));

  Future<void> openDelete(WidgetTester tester) async {
    await tester.ensureVisible(deleteRow());
    await tester.pumpAndSettle();
    await tester.tap(deleteRow());
    await tester.pumpAndSettle();
  }

  /// Confirms against a request that has not answered. It cannot settle: the
  /// row's spinner animates until the reply lands.
  Future<void> confirmPending(WidgetTester tester) async {
    await openDelete(tester);
    await tester.tap(confirm());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  /// Confirms against a request that fails. The row is idle again after,
  /// so it settles.
  Future<void> confirmFailing(WidgetTester tester) async {
    await openDelete(tester);
    await tester.tap(confirm());
    await tester.pumpAndSettle();
  }

  /// Pumps past a 200. It cannot settle: the held row's spinner animates
  /// until the screen goes, and here nothing beneath takes it away.
  Future<void> pumpPastDeleted(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  /// Whether the primary focus is inside [finder].
  bool focusedIn(Finder finder) {
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused == null) return false;
    return find
        .descendant(
          of: finder,
          matching: find.byElementPredicate((e) => identical(e, focused)),
        )
        .evaluate()
        .isNotEmpty;
  }

  /// Whether the primary focus is the Delete row's own.
  bool rowFocused() => focusedIn(deleteRow());

  /// Where the row's focus is held while it is disabled (#741).
  FocusNode rowPark(WidgetTester tester) => Focus.of(
    tester.element(
      find.ancestor(of: deleteRow(), matching: find.byType(BgeRowFocusRing)),
    ),
  );

  Future<void> focusRow(WidgetTester tester) async {
    await tester.ensureVisible(deleteRow());
    await tester.pumpAndSettle();
    Focus.of(tester.element(inRow(_deleteCopy))).requestFocus();
    await tester.pump();
    expect(rowFocused(), isTrue);
  }

  /// From the keyboard alone: Tabs to the Delete row, presses it, moves from
  /// Cancel, which has the focus, to Delete, and confirms.
  Future<void> deleteFromKeyboard(WidgetTester tester) async {
    for (var i = 0; i < 8 && !rowFocused(); i++) {
      await press(tester, LogicalKeyboardKey.tab);
    }
    expect(rowFocused(), isTrue);
    await press(tester, LogicalKeyboardKey.enter);
    expect(confirm(), findsOneWidget);
    expect(focusedIn(cancel()), isTrue);
    await press(tester, LogicalKeyboardKey.tab);
    expect(focusedIn(confirm()), isTrue);
    await press(tester, LogicalKeyboardKey.enter);
    expect(confirm(), findsNothing);
  }

  /// The settings page itself, not a spinner, an error or the not-found
  /// page.
  void expectReady() {
    expect(find.text('Household settings'), findsOneWidget);
    expect(find.byType(BgeLoadingState), findsNothing);
    expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsNothing);
  }

  group('who is offered Delete (#477)', () {
    testWidgets('an owner alone sees Leave point to Delete, the next row', (
      tester,
    ) async {
      await tester.pumpWidget(withDelete());
      await settleWith(tester, roster: [_owner]);

      expect(leaveTile(tester).enabled, isFalse);
      expect(
        find.descendant(
          of: leaveRow(),
          matching: find.text(
            "You're the only member. Delete the household instead.",
          ),
        ),
        findsOneWidget,
      );
      expect(deleteTile(tester).enabled, isTrue);
    });

    testWidgets('an owner sees Delete after Leave in the Danger zone; an '
        'admin, member or guest does not', (tester) async {
      await tester.pumpWidget(withDelete());
      await settleWith(tester);

      final zone = find.byKey(HouseholdSettingsScreen.dangerZoneKey);
      expect(find.descendant(of: zone, matching: deleteRow()), findsOneWidget);
      expect(
        tester.getTopLeft(deleteRow()).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(leaveRow()).dy),
      );
      expect(deleteTile(tester).enabled, isTrue);
      expect(inRow(_deleteCopy), findsOneWidget);
      expect(deleteTile(tester).subtitle, isNull);
      expect(
        tester.getSemantics(deleteRow()),
        isSemantics(
          label: _deleteCopy,
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );

      // In the error colour, as Leave is.
      final error = BgeTheme.light().colorScheme.error;
      final icon = find.descendant(
        of: deleteRow(),
        matching: find.byIcon(Icons.delete_outline),
      );
      expect(icon, findsOneWidget);
      expect(IconTheme.of(tester.element(icon)).color, error);
      expect(
        tester
            .renderObject<RenderParagraph>(inRow(_deleteCopy))
            .text
            .style
            ?.color,
        error,
      );

      for (final role in [
        HouseholdRole.householdAdmin,
        HouseholdRole.householdMember,
        HouseholdRole.householdGuest,
      ]) {
        members.add([_member('u-me', role: role), _coOwner]);
        await tester.pumpAndSettle();

        expect(deleteRow(), findsNothing, reason: role.name);
        expect(leaveRow(), findsOneWidget, reason: role.name);
      }
    });

    testWidgets('a focused Delete row is ringed (#758)', (tester) async {
      await tester.pumpWidget(withDelete());
      await settleWith(tester);
      await tester.ensureVisible(deleteRow());
      await tester.pumpAndSettle();

      expect(await keyboardFocusShowsRing(tester, inRow(_deleteCopy)), isTrue);
    });

    testWidgets(
      'no Delete without a household client or its refresh, without a way '
      'to go, or for a household the server does not know yet',
      (tester) async {
        // No household client, so no bloc to delete with.
        await tester.pumpWidget(
          harness(
            onBack: (_) => backs++,
            departures: departures,
            members: memberRemote,
            onMembershipChanged: () async {},
          ),
        );
        await settleWith(tester);
        expectReady();
        expect(leaveRow(), findsOneWidget);
        expect(deleteRow(), findsNothing);

        // A household client without its refresh is no household client.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          harness(onBack: (_) => backs++, households: remote),
        );
        await settleWith(tester);
        expectReady();
        expect(deleteRow(), findsNothing);

        // Nowhere to go once it is deleted.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          harness(households: remote, onMembershipChanged: () async {}),
        );
        await settleWith(tester);
        expectReady();
        expect(deleteRow(), findsNothing);

        // With a way to go and no Leave, Delete has the Danger zone alone.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          harness(
            departures: departures,
            households: remote,
            onMembershipChanged: () async {},
          ),
        );
        await settleWith(tester);
        expect(leaveRow(), findsNothing);
        expect(
          find.descendant(
            of: find.byKey(HouseholdSettingsScreen.dangerZoneKey),
            matching: deleteRow(),
          ),
          findsOneWidget,
        );

        // The server does not know the household yet.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(withDelete());
        await settleWith(
          tester,
          household: _household(_id).copyWith(isLocalOnly: true),
        );
        expectReady();
        expect(deleteRow(), findsNothing);
      },
    );
  });

  group('why Delete is disabled', () {
    late ValueNotifier<bool> offline;

    setUp(() => offline = ValueNotifier(true));

    tearDown(() => offline.dispose());

    testWidgets('disabled offline with the online-only note (#49)', (
      tester,
    ) async {
      await tester.pumpWidget(withDelete(offline: offline));
      await settleWith(tester);

      expect(deleteTile(tester).enabled, isFalse);
      expect(inRow(_onlineOnlyCopy), findsOneWidget);
      expect(
        tester.getSemantics(deleteRow()),
        isSemantics(
          label: '$_deleteCopy\n$_onlineOnlyCopy',
          hasEnabledState: true,
          isEnabled: false,
          isFocusable: false,
          hasFocusAction: false,
        ),
      );

      await tester.ensureVisible(deleteRow());
      await tester.pumpAndSettle();
      await tester.tap(deleteRow(), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(confirm(), findsNothing);

      offline.value = false;
      await tester.pumpAndSettle();

      expect(deleteTile(tester).enabled, isTrue);
      expect(inRow(_onlineOnlyCopy), findsNothing);
    });

    testWidgets('disabled under focus, it parks focus, and has it again once '
        'enabled (#741)', (tester) async {
      offline.value = false;
      await tester.pumpWidget(withDelete(offline: offline));
      await settleWith(tester);
      final node = tester.getSemantics(deleteRow()).id;
      await focusRow(tester);

      offline.value = true;
      await tester.pump();
      expect(deleteTile(tester).enabled, isFalse);
      expect(rowPark(tester).hasPrimaryFocus, isTrue);
      await tester.pump();
      // One node, a button throughout: on the web it keeps its element, and
      // the browser's focus.
      expect(
        tester.getSemantics(deleteRow()),
        isSemantics(
          label: '$_deleteCopy\n$_onlineOnlyCopy',
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          isFocused: true,
          hasTapAction: false,
        ),
      );
      expect(tester.getSemantics(deleteRow()).id, node);

      await press(tester, LogicalKeyboardKey.enter);
      expect(confirm(), findsNothing);

      offline.value = false;
      await tester.pumpAndSettle();
      expect(rowFocused(), isTrue);
      expect(
        tester.getSemantics(deleteRow()),
        isSemantics(label: _deleteCopy, isButton: true, isFocused: true),
      );
      expect(tester.getSemantics(deleteRow()).id, node);
    });

    testWidgets('disabled while a leave is on its way, and Leave while a '
        'delete is: one way out at a time', (tester) async {
      final left = Completer<HouseholdMember>();
      when(() => memberRemote.leave(any())).thenAnswer((_) => left.future);
      final deleted = Completer<HouseholdDeletion>();
      when(
        () => remote.deleteHousehold(any()),
      ).thenAnswer((_) => deleted.future);
      await tester.pumpWidget(withDelete());
      await settleWith(tester);

      // A leave on its way.
      await tester.ensureVisible(leaveRow());
      await tester.pumpAndSettle();
      await tester.tap(leaveRow());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(HouseholdSettingsScreen.leaveConfirmKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        find.descendant(of: leaveRow(), matching: find.text(_leavingCopy)),
        findsOneWidget,
      );

      expect(deleteTile(tester).enabled, isFalse);
      // Still named, and with no line of its own: Leave says what is on its
      // way.
      expect(inRow(_deleteCopy), findsOneWidget);
      expect(deleteTile(tester).subtitle, isNull);
      expect(
        tester.getSemantics(deleteRow()),
        isSemantics(
          label: _deleteCopy,
          hasEnabledState: true,
          isEnabled: false,
          hasTapAction: false,
        ),
      );
      await tester.tap(deleteRow(), warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(confirm(), findsNothing);

      // The leave fails, and Delete is offered again.
      left.completeError(const HouseholdMemberTransientException('down'));
      await tester.pumpAndSettle();
      expect(deleteTile(tester).enabled, isTrue);

      // A delete on its way disables Leave.
      await confirmPending(tester);
      expect(inRow(_deletingCopy), findsOneWidget);
      expect(leaveTile(tester).enabled, isFalse);

      deleted.completeError(const HouseholdRemoteTransientException('down'));
      await tester.pumpAndSettle();
      expect(leaveTile(tester).enabled, isTrue);
      verify(() => memberRemote.leave(_id)).called(1);
      verify(() => remote.deleteHousehold(_id)).called(1);
    });
  });

  // Back from a settings screen with a Leave or a Delete on its way leaves
  // the request running. A settings screen opened again for the household
  // offers neither until it is answered, so a second request can't race it
  // and its late bar can't replace the second's Undo (#477).
  group('a request from a settings screen the person went Back from', () {
    /// Back to the page beneath, then the settings screen again, landed.
    Future<void> reopen(WidgetTester tester) async {
      Navigator.of(tester.element(deleteRow())).pop();
      await tester.pumpAndSettle();
      expect(find.byType(HouseholdSettingsScreen), findsNothing);
      Navigator.of(
        tester.element(find.text(_beneathCopy)),
      ).pushNamed('/settings');
      // Built, so the new screen is listening before the household lands.
      await tester.pump();
      await settleWith(tester);
    }

    void expectBothDisabled(WidgetTester tester) {
      expect(leaveTile(tester).enabled, isFalse);
      expect(deleteTile(tester).enabled, isFalse);
      // Neither names a request of its own: this screen sent none.
      expect(inRow(_deletingCopy), findsNothing);
      expect(
        find.descendant(of: leaveRow(), matching: find.text(_leavingCopy)),
        findsNothing,
      );
    }

    testWidgets('a Leave on its way disables both rows until it fails', (
      tester,
    ) async {
      final left = Completer<HouseholdMember>();
      when(() => memberRemote.leave(any())).thenAnswer((_) => left.future);
      await tester.pumpWidget(withDelete());
      await settleWith(tester);
      await tester.ensureVisible(leaveRow());
      await tester.pumpAndSettle();
      await tester.tap(leaveRow());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(HouseholdSettingsScreen.leaveConfirmKey));
      await tester.pump();

      await reopen(tester);
      expectBothDisabled(tester);
      await tester.tap(deleteRow(), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(confirm(), findsNothing);

      left.completeError(const HouseholdMemberTransientException('down'));
      await tester.pumpAndSettle();

      expect(leaveTile(tester).enabled, isTrue);
      expect(deleteTile(tester).enabled, isTrue);
      verifyNever(() => remote.deleteHousehold(any()));
    });

    testWidgets('a Delete on its way disables both rows until it fails', (
      tester,
    ) async {
      final deleted = Completer<HouseholdDeletion>();
      when(
        () => remote.deleteHousehold(any()),
      ).thenAnswer((_) => deleted.future);
      await tester.pumpWidget(withDelete());
      await settleWith(tester);
      await confirmPending(tester);

      await reopen(tester);
      expectBothDisabled(tester);
      await tester.tap(leaveRow(), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.byKey(HouseholdSettingsScreen.leaveConfirmKey), findsNothing);

      deleted.completeError(const HouseholdRemoteTransientException('down'));
      await tester.pumpAndSettle();

      expect(leaveTile(tester).enabled, isTrue);
      expect(deleteTile(tester).enabled, isTrue);
      verify(() => remote.deleteHousehold(_id)).called(1);
      verifyNever(() => memberRemote.leave(any()));
    });
  });

  group('the confirmation (#477)', () {
    testWidgets('is titled with the name, says what happens, and has Cancel, '
        'with the focus, then Delete in the error colour', (tester) async {
      await tester.pumpWidget(withDelete());
      await settleWith(tester);

      await openDelete(tester);

      expect(find.text('Delete Sunday Crew?'), findsOneWidget);
      expect(
        find.text(
          'Everyone in it loses the household, and its pending invites are '
          'cancelled. Owners can usually restore it for 30 days.',
        ),
        findsOneWidget,
      );
      // Cancel is the safe default, and comes first.
      expect(cancel(), findsOneWidget);
      expect(focusedIn(cancel()), isTrue);
      expect(
        tester.getTopLeft(cancel()).dx,
        lessThan(tester.getTopLeft(confirm()).dx),
      );
      expect(
        find.descendant(of: confirm(), matching: find.text('Delete')),
        findsOneWidget,
      );
      final style = tester.widget<TextButton>(confirm()).style;
      expect(
        style?.foregroundColor?.resolve(const {}),
        BgeTheme.light().colorScheme.error,
      );
      verifyNever(() => remote.deleteHousehold(any()));
    });

    testWidgets('Cancel sends nothing, by a tap or by Enter on the focus it '
        'opens with', (tester) async {
      await tester.pumpWidget(withDelete());
      await settleWith(tester);

      await openDelete(tester);
      await tester.tap(cancel());
      await tester.pumpAndSettle();
      expect(find.text('Delete Sunday Crew?'), findsNothing);

      await focusRow(tester);
      await press(tester, LogicalKeyboardKey.enter);
      expect(find.text('Delete Sunday Crew?'), findsOneWidget);
      await press(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('Delete Sunday Crew?'), findsNothing);

      verifyNever(() => remote.deleteHousehold(any()));
      expect(failure(), findsNothing);
      expect(deleteTile(tester).enabled, isTrue);
      expect(rowFocused(), isTrue);
      expect(backs, 0);
      expect(heard, isEmpty);
    });

    testWidgets('confirming sends one delete', (tester) async {
      final reply = Completer<HouseholdDeletion>();
      when(() => remote.deleteHousehold(any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(withDelete());
      await settleWith(tester);

      // A double tap on the row asks once.
      await tester.ensureVisible(deleteRow());
      await tester.pumpAndSettle();
      await tester.tap(deleteRow());
      await tester.tap(deleteRow(), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);

      // A double tap on the confirm: the second lands while the dialog is on
      // its way out.
      await tester.tap(confirm());
      await tester.tap(confirm(), warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      verify(() => remote.deleteHousehold(_id)).called(1);
      expect(confirm(), findsNothing);
      expectReady();
      expect(tester.takeException(), isNull);

      reply.complete(_deleted());
      await pumpPastDeleted(tester);

      verifyNoMoreInteractions(remote);
    });

    testWidgets('fits at 320dp and 2.0 text, with a long name', (tester) async {
      const name = 'Maximiliana Theodora Wolfeschlegelsteinhausen-Bergdorff';
      useViewSize(tester, const Size(320, 640));
      await tester.pumpWidget(
        withDelete(textScaler: const TextScaler.linear(2)),
      );
      await settleWith(tester, household: _household(_id, name: name));

      await openDelete(tester);

      expect(tester.takeException(), isNull);
      expect(find.text('Delete $name?'), findsOneWidget);
      // The dialog scrolls rather than pushing its buttons off the screen.
      await tester.ensureVisible(confirm());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(confirm().hitTestable(), findsOneWidget);
    });
  });

  group('while a delete is on its way', () {
    testWidgets('busy: inert, keeps focus, says Deleting\u{2026}', (
      tester,
    ) async {
      final reply = Completer<HouseholdDeletion>();
      when(() => remote.deleteHousehold(any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(withDelete());
      await settleWith(tester);
      await tester.ensureVisible(deleteRow());
      await tester.pumpAndSettle();

      await deleteFromKeyboard(tester);

      // Enabled so it can hold focus (#607); a press does nothing.
      expect(deleteTile(tester).enabled, isTrue);
      expect(inRow(_deletingCopy), findsOneWidget);
      expect(rowFocused(), isTrue);
      expect(
        tester.getSemantics(deleteRow()),
        isSemantics(
          label: _deletingCopy,
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          hasTapAction: false,
          isFocused: true,
        ),
      );
      expect(
        find.descendant(
          of: deleteRow(),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );

      await press(tester, LogicalKeyboardKey.enter);
      expect(confirm(), findsNothing);
      verify(() => remote.deleteHousehold(_id)).called(1);

      reply.completeError(const HouseholdRemoteTransientException('down'));
      await tester.pumpAndSettle();

      expect(inRow(_deleteCopy), findsOneWidget);
      expect(inRow(_deletingCopy), findsNothing);
      expect(rowFocused(), isTrue);
    });
  });

  group('the exit (#477, #413)', () {
    testWidgets('a delete accepted while current holds, departs, and says '
        'Deleted {household} with Undo', (tester) async {
      bool? heldAtWrite;
      bool? departedAtWrite;
      when(
        () => remote.deleteHousehold(any()),
      ).thenAnswer((_) async => _deleted());
      // As the cache does: the write lands a turn later, then the person's
      // own row goes, and the membership gate hides the household.
      when(() => repository.removeCachedMember(any(), any())).thenAnswer((
        _,
      ) async {
        await Future<void>.value();
        heldAtWrite = departures.isHeld(_id);
        departedAtWrite = departures.hasDeparted(_id);
        members.add([_coOwner]);
        households.add(const []);
      });
      await tester.pumpWidget(withDelete());
      await settleWith(tester);

      await openDelete(tester);
      await tester.tap(confirm());
      await pumpPastDeleted(tester);

      verify(() => remote.deleteHousehold(_id)).called(1);
      verify(() => repository.removeCachedMember(_id, 'u-me')).called(1);
      // Held by the time the cache write takes the household away, and
      // departed once it has.
      expect(heldAtWrite, isTrue);
      expect(departedAtWrite, isFalse);
      expect(heard, [(true, false), (true, true)]);
      expect(inSnackBar(_deletedCopy), findsOneWidget);
      expect(undo(), findsOneWidget);
      expect(
        find.descendant(of: undo(), matching: find.text('Undo')),
        findsOne,
      );
      expect(refreshes, 1);
      // The screen beneath pops this one, so it never goes by itself.
      expect(backs, 0);
      expect(find.byType(HouseholdSettingsScreen), findsOneWidget);
      // Held: the last ready page, not the not-found one the gate gives.
      expectReady();
      expect(inRow(_deletingCopy), findsOneWidget);
      expect(deleteTile(tester).enabled, isTrue);
    });

    testWidgets('a leave accepted with Delete beside it holds, departs, and '
        'says You left {household}, with no Undo', (tester) async {
      // The shared departure path, taken by Leave: the delete's words and
      // its Undo are the delete's alone.
      when(() => memberRemote.leave(any())).thenAnswer((_) async => _owner);
      when(() => repository.removeCachedMember(any(), any())).thenAnswer((
        _,
      ) async {
        await Future<void>.value();
        members.add([_coOwner]);
        households.add(const []);
      });
      await tester.pumpWidget(withDelete());
      await settleWith(tester);

      await tester.ensureVisible(leaveRow());
      await tester.pumpAndSettle();
      await tester.tap(leaveRow());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(HouseholdSettingsScreen.leaveConfirmKey));
      await pumpPastDeleted(tester);

      verify(() => memberRemote.leave(_id)).called(1);
      verifyNever(() => remote.deleteHousehold(any()));
      expect(heard, [(true, false), (true, true)]);
      expect(inSnackBar('You left Sunday Crew.'), findsOneWidget);
      expect(inSnackBar(_deletedCopy), findsNothing);
      expect(find.byType(SnackBarAction), findsNothing);
      expect(refreshes, 1);
      expect(backs, 0);
      // Held on its last drawing, Leave busy and Delete disabled under it.
      expectReady();
      expect(
        find.descendant(of: leaveRow(), matching: find.text(_leavingCopy)),
        findsOneWidget,
      );
      expect(deleteTile(tester).enabled, isFalse);
    });

    testWidgets('restorableUntil null says Deleted {household} with no Undo', (
      tester,
    ) async {
      when(
        () => remote.deleteHousehold(any()),
      ).thenAnswer((_) async => _deleted(undo: false));
      await tester.pumpWidget(withDelete());
      await settleWith(tester);

      await openDelete(tester);
      await tester.tap(confirm());
      await pumpPastDeleted(tester);

      expect(inSnackBar(_deletedCopy), findsOneWidget);
      expect(undo(), findsNothing);
      expect(find.byType(SnackBarAction), findsNothing);
      expect(heard, [(true, false), (true, true)]);
    });

    testWidgets('without a restorer, Deleted {household} has no Undo', (
      tester,
    ) async {
      when(
        () => remote.deleteHousehold(any()),
      ).thenAnswer((_) async => _deleted());
      await tester.pumpWidget(withDelete(noRestorer: true));
      await settleWith(tester);

      await openDelete(tester);
      await tester.tap(confirm());
      await pumpPastDeleted(tester);

      expect(inSnackBar(_deletedCopy), findsOneWidget);
      expect(find.byType(SnackBarAction), findsNothing);
    });

    testWidgets('Undo restores through the restorer and says the outcome', (
      tester,
    ) async {
      when(
        () => remote.deleteHousehold(any()),
      ).thenAnswer((_) async => _deleted());
      when(
        () => remote.restoreHousehold(any()),
      ).thenAnswer((_) async {});
      await tester.pumpWidget(withDelete());
      await settleWith(tester);

      await openDelete(tester);
      await tester.tap(confirm());
      await pumpPastDeleted(tester);
      expect(heard.last, (true, true));
      // As the household's screen does once it has departed: the settings
      // screen goes, and the bar stays, on the page beneath.
      Navigator.of(tester.element(deleteRow())).pop();
      await tester.pumpAndSettle();
      expect(find.byType(HouseholdSettingsScreen), findsNothing);
      expect(find.text(_beneathCopy), findsOneWidget);
      expect(inSnackBar(_deletedCopy), findsOneWidget);

      await tester.tap(undo());
      await tester.pumpAndSettle();

      verify(() => remote.restoreHousehold(_id)).called(1);
      expect(restoreRefreshes, 1);
      expect(inSnackBar(_restoredCopy), findsOneWidget);
      expect(inSnackBar(_deletedCopy), findsNothing);
      expect(find.text(_beneathCopy), findsOneWidget);
    });

    testWidgets('Undo pressed twice restores once', (tester) async {
      final restored = Completer<void>();
      when(
        () => remote.deleteHousehold(any()),
      ).thenAnswer((_) async => _deleted());
      when(
        () => remote.restoreHousehold(any()),
      ).thenAnswer((_) => restored.future);
      await tester.pumpWidget(withDelete());
      await settleWith(tester);

      await openDelete(tester);
      await tester.tap(confirm());
      await pumpPastDeleted(tester);
      Navigator.of(tester.element(deleteRow())).pop();
      await tester.pumpAndSettle();

      // The second press lands while the bar is still on its way out and the
      // first restore is on its way.
      await tester.tap(undo());
      await tester.pump();
      expect(undo().hitTestable(), findsOneWidget);
      await tester.tap(undo());
      await tester.pump();
      restored.complete();
      await tester.pumpAndSettle();

      verify(() => remote.restoreHousehold(_id)).called(1);
      expect(restoreRefreshes, 1);
      expect(inSnackBar(_restoredCopy), findsOneWidget);
    });

    testWidgets('an Undo the server refuses says the household cannot be '
        'restored', (tester) async {
      when(
        () => remote.deleteHousehold(any()),
      ).thenAnswer((_) async => _deleted());
      when(() => remote.restoreHousehold(any())).thenThrow(
        const HouseholdNotFoundException('gone', statusCode: 404),
      );
      await tester.pumpWidget(withDelete());
      await settleWith(tester);

      await openDelete(tester);
      await tester.tap(confirm());
      await pumpPastDeleted(tester);
      Navigator.of(tester.element(deleteRow())).pop();
      await tester.pumpAndSettle();

      await tester.tap(undo());
      await tester.pumpAndSettle();

      expect(
        inSnackBar("Sunday Crew can't be restored any more."),
        findsOneWidget,
      );
      expect(restoreRefreshes, 0);
    });

    testWidgets('an Undo pressed offline says it needs a connection at once, '
        'and sends nothing (#413)', (tester) async {
      var online = true;
      when(
        () => remote.deleteHousehold(any()),
      ).thenAnswer((_) async => _deleted());
      await tester.pumpWidget(withDelete(isOnline: () => online));
      await settleWith(tester);

      await openDelete(tester);
      await tester.tap(confirm());
      await pumpPastDeleted(tester);
      Navigator.of(tester.element(deleteRow())).pop();
      await tester.pumpAndSettle();

      // Asked when the Undo is pressed, not when the bar came up.
      online = false;
      await tester.tap(undo());
      // Only the bars' animations: nothing was sent, so nothing waits on an
      // answer.
      await tester.pumpAndSettle();

      expect(inSnackBar(_restoreOfflineCopy), findsOneWidget);
      verifyNever(() => remote.restoreHousehold(any()));
      expect(restoreRefreshes, 0);
    });

    testWidgets('without the departures, a delete pops the screen itself and '
        'says Deleted {household} with Undo on the page beneath', (
      tester,
    ) async {
      when(
        () => remote.deleteHousehold(any()),
      ).thenAnswer((_) async => _deleted());
      await tester.pumpWidget(withDelete(withDepartures: false));
      await settleWith(tester);

      await openDelete(tester);
      await tester.tap(confirm());
      await tester.pumpAndSettle();

      expect(backs, 1);
      expect(find.byType(HouseholdSettingsScreen), findsNothing);
      expect(find.text(_beneathCopy), findsOneWidget);
      expect(inSnackBar(_deletedCopy), findsOneWidget);
      expect(undo(), findsOneWidget);
    });

    testWidgets('the Deleted bar goes when the session ends, Undo and all '
        '(#694)', (tester) async {
      when(
        () => remote.deleteHousehold(any()),
      ).thenAnswer((_) async => _deleted());
      await tester.pumpWidget(withDelete());
      await settleWith(tester);

      await openDelete(tester);
      await tester.tap(confirm());
      await pumpPastDeleted(tester);
      expect(undo(), findsOneWidget);

      lease.isLive = false;
      // The bar is hidden after a timer (see `SessionMessenger`), then goes
      // by its exit.
      await tester.pump(Duration.zero);
      await pumpPastDeleted(tester);

      expect(find.byType(SnackBar), findsNothing);
    });

    // #464, #746: the delete outlives the screen. Gone before the answer
    // lands, it still says how it went, on the page beneath, with its Undo,
    // and goes nowhere: the user already has.
    group('Back during a delete', () {
      late Completer<HouseholdDeletion> reply;
      late DeleteHouseholdBloc bloc;

      /// Confirms a delete whose answer waits on [reply], then goes back to
      /// the page beneath. When [endSession], the session ends in the same
      /// turn. Pumps 50 ms into the exit, with the screen still leaving, or,
      /// with [gone], until it has gone.
      Future<void> confirmThenPop(
        WidgetTester tester, {
        required bool gone,
        bool endSession = false,
      }) async {
        reply = Completer<HouseholdDeletion>();
        when(
          () => remote.deleteHousehold(any()),
        ).thenAnswer((_) => reply.future);
        await tester.pumpWidget(withDelete());
        await settleWith(tester);
        bloc = BlocProvider.of<DeleteHouseholdBloc>(
          tester.element(deleteRow()),
        );

        await confirmPending(tester);
        expect(bloc.state.busy, isTrue);
        Navigator.of(tester.element(deleteRow())).pop();
        if (endSession) lease.isLive = false;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(HouseholdSettingsScreen), findsOneWidget);
        if (gone) {
          await tester.pumpAndSettle();
          expect(find.byType(HouseholdSettingsScreen), findsNothing);
        }
      }

      /// Gives the answer, and lets it reach the screen.
      Future<void> answer(WidgetTester tester, {required bool gone}) async {
        reply.complete(_deleted());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        if (!gone) {
          expect(find.byType(HouseholdSettingsScreen), findsOneWidget);
        }
        await tester.pumpAndSettle();
      }

      Future<bool> closed(WidgetTester tester) async {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        return bloc.isClosed;
      }

      /// The page beneath is the only route: nothing was pushed or popped
      /// after the user went back, and nothing was held for a pop.
      void expectStackUnchanged(WidgetTester tester) {
        expect(find.byType(HouseholdSettingsScreen), findsNothing);
        expect(find.text(_beneathCopy), findsOneWidget);
        expect(
          Navigator.of(tester.element(find.text(_beneathCopy))).canPop(),
          false,
        );
        expect(backs, 0);
        expect(heard, isEmpty);
      }

      for (final (moment, gone) in [
        ('while the screen is still leaving', false),
        ('once the screen has gone', true),
      ]) {
        testWidgets('Back during a delete: the answer is said over the page '
            'the user went to, with Undo, and nothing pops — $moment', (
          tester,
        ) async {
          when(
            () => remote.restoreHousehold(any()),
          ).thenAnswer((_) async {});
          await confirmThenPop(tester, gone: gone);

          await answer(tester, gone: gone);

          verify(() => repository.removeCachedMember(_id, 'u-me')).called(1);
          expect(refreshes, 1);
          expect(inSnackBar(_deletedCopy), findsOneWidget);
          expect(undo(), findsOneWidget);
          expectStackUnchanged(tester);
          expect(await closed(tester), isTrue);

          // The Undo outlives the screen that offered it.
          await tester.tap(undo());
          await tester.pumpAndSettle();
          verify(() => remote.restoreHousehold(_id)).called(1);
          expect(inSnackBar(_restoredCopy), findsOneWidget);
        });

        testWidgets('nothing is said once the session has ended — $moment', (
          tester,
        ) async {
          await confirmThenPop(tester, gone: gone, endSession: true);

          await answer(tester, gone: gone);

          expect(find.byType(SnackBar), findsNothing);
          expectStackUnchanged(tester);
          // Still closed: ending the session skips the message, not the
          // close.
          expect(await closed(tester), isTrue);
        });
      }

      testWidgets('a failure that lands once the screen has gone is said '
          'over the page the user went to', (tester) async {
        await confirmThenPop(tester, gone: true);

        reply.completeError(
          const HouseholdRemotePermanentException('no', statusCode: 403),
        );
        await tester.pumpAndSettle();

        expect(inSnackBar(_refusedCopy), findsOneWidget);
        expect(find.byType(SnackBarAction), findsNothing);
        expectStackUnchanged(tester);
        expect(await closed(tester), isTrue);
      });
    });
  });

  // #694: the leave's and the delete's outcomes are said, or kept back, by
  // the lease of the session their blocs came from.
  group('a build from another session', () {
    testWidgets('makes no bloc, so a leave from the first session is still '
        'kept back once it ends', (tester) async {
      final left = Completer<HouseholdMember>();
      when(() => memberRemote.leave(any())).thenAnswer((_) => left.future);
      // Leave only: the household client is not there yet.
      Widget build({SessionLease? session, bool withHouseholds = false}) =>
          harness(
            session: session,
            departures: departures,
            households: withHouseholds ? remote : null,
            members: memberRemote,
            onMembershipChanged: () async => refreshes++,
          );
      await tester.pumpWidget(build());
      await settleWith(tester);
      expect(deleteRow(), findsNothing);

      await tester.ensureVisible(leaveRow());
      await tester.pumpAndSettle();
      await tester.tap(leaveRow());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(HouseholdSettingsScreen.leaveConfirmKey));
      await tester.pump();

      // The first session ends, and a build of the next brings its lease and
      // its household client.
      lease.isLive = false;
      await tester.pumpWidget(
        build(session: FakeSessionLease(), withHouseholds: true),
      );
      await tester.pump();
      expect(deleteRow(), findsNothing);

      left.complete(_owner);
      await pumpPastDeleted(tester);

      verify(() => memberRemote.leave(_id)).called(1);
      expect(inSnackBar('You left Sunday Crew.'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('the answer is a failure (#477)', () {
    for (final (name, error, copy, tone, refreshed) in [
      (
        'an enveloped 404 says it was already deleted',
        const HouseholdNotFoundException('gone', statusCode: 404),
        _goneCopy,
        BgeBannerTone.warning,
        1,
      ),
      (
        'a refusal says only an owner can delete it',
        const HouseholdRemotePermanentException('no', statusCode: 403),
        _refusedCopy,
        BgeBannerTone.warning,
        1,
      ),
      (
        'no answer says to check the connection, and reads nothing again',
        const HouseholdRemoteTransientException('down'),
        _failedCopy,
        BgeBannerTone.error,
        0,
      ),
      (
        'anything else says it could not delete',
        StateError('boom'),
        _failedCopy,
        BgeBannerTone.error,
        1,
      ),
    ]) {
      testWidgets('$name, in a banner directly above the row', (tester) async {
        when(() => remote.deleteHousehold(any())).thenThrow(error);
        await tester.pumpWidget(withDelete());
        await settleWith(tester);

        await confirmFailing(tester);

        expect(inFailure(copy), findsOneWidget);
        expect(toneOf(tester), tone);
        expect(
          tester.getBottomLeft(failure()).dy,
          lessThanOrEqualTo(tester.getTopLeft(deleteRow()).dy),
        );
        expect(
          find.descendant(
            of: find.byKey(HouseholdSettingsScreen.dangerZoneKey),
            matching: failure(),
          ),
          findsOneWidget,
        );
        expect(refreshes, refreshed);
        verifyNever(() => repository.removeCachedMember(any(), any()));
        expectReady();
        expect(deleteTile(tester).enabled, isTrue);
        expect(find.byType(SnackBar), findsNothing);
        expect(heard, isEmpty);
        expect(backs, 0);

        await tester.tap(dismiss());
        await tester.pumpAndSettle();
        expect(failure(), findsNothing);
      });
    }

    testWidgets('Dismiss, pressed from the keyboard with the row enabled, '
        'hands focus back to the row (#742)', (tester) async {
      when(
        () => remote.deleteHousehold(any()),
      ).thenThrow(const HouseholdRemoteTransientException('down'));
      await tester.pumpWidget(withDelete());
      await settleWith(tester);
      await deleteFromKeyboard(tester);
      await tester.pumpAndSettle();
      expect(inFailure(_failedCopy), findsOneWidget);
      // Focus goes to the heading, then to Dismiss, so that the page's focus
      // history doesn't point at the row.
      dangerFocus(tester).requestFocus();
      await tester.pump();
      tester.widget<TextButton>(dismiss()).focusNode!.requestFocus();
      await tester.pump();
      expect(focusedIn(dismiss()), isTrue);

      await press(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(failure(), findsNothing);
      expect(rowFocused(), isTrue);
    });

    testWidgets('offline by the time a failure lands, focus moves to Dismiss, '
        'and Dismiss hands it to the Danger zone heading (#742)', (
      tester,
    ) async {
      final offline = ValueNotifier(false);
      addTearDown(offline.dispose);
      final reply = Completer<HouseholdDeletion>();
      when(() => remote.deleteHousehold(any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(withDelete(offline: offline));
      await settleWith(tester);
      await deleteFromKeyboard(tester);
      // The busy row stays enabled, so it keeps focus as the connection
      // drops.
      offline.value = true;
      await tester.pump();
      expect(rowFocused(), isTrue);

      reply.completeError(const HouseholdRemoteTransientException('down'));
      await tester.pumpAndSettle();

      expect(deleteTile(tester).enabled, isFalse);
      expect(inFailure(_failedCopy), findsOneWidget);
      expect(focusedIn(dismiss()), isTrue);

      await press(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(failure(), findsNothing);
      expect(dangerFocus(tester).hasPrimaryFocus, isTrue);
    });

    testWidgets("a refusal whose refresh takes the viewer's ownership keeps "
        'the row, disabled, under its banner, until dismissed', (
      tester,
    ) async {
      when(() => remote.deleteHousehold(any())).thenThrow(
        const HouseholdRemotePermanentException('no', statusCode: 403),
      );
      await tester.pumpWidget(withDelete());
      await settleWith(tester);
      await deleteFromKeyboard(tester);
      await tester.pumpAndSettle();
      expect(inFailure(_refusedCopy), findsOneWidget);
      expect(rowFocused(), isTrue);

      // The refresh the refusal started: a co-owner made the viewer an admin.
      members.add([
        _member('u-me', role: HouseholdRole.householdAdmin),
        _coOwner,
      ]);
      await tester.pumpAndSettle();

      // Not hidden while its banner says why: disabled, and focus moves to
      // the banner's Dismiss.
      expect(deleteRow(), findsOneWidget);
      expect(deleteTile(tester).enabled, isFalse);
      expect(inFailure(_refusedCopy), findsOneWidget);
      expect(focusedIn(dismiss()), isTrue);
      expect(leaveTile(tester).enabled, isTrue);

      await press(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      // The row goes with its banner, and focus to the Danger zone heading.
      expect(failure(), findsNothing);
      expect(deleteRow(), findsNothing);
      expect(dangerFocus(tester).hasPrimaryFocus, isTrue);
    });
  });

  group('accessibility audit', () {
    /// The screen in [theme]. [offline] holds the connection down through a
    /// notifier of the cell's own, which goes with it.
    Widget Function(ThemeData) screen({bool offline = false}) => (theme) {
      final notifier = offline ? ValueNotifier(true) : null;
      if (notifier != null) addTearDown(notifier.dispose);
      return withDelete(theme: theme, offline: notifier);
    };

    /// Brings the Delete row, which ends the page, on screen, and checks it
    /// got there: at 320dp × 2.0 it can sit below the fold.
    Future<void> toDeleteRow(WidgetTester tester) async {
      await tester.ensureVisible(deleteRow());
      await tester.pumpAndSettle();
      expect(deleteRow().hitTestable(), findsOneWidget);
    }

    auditScreen(
      'Delete disabled, offline',
      build: screen(offline: true),
      arrange: (tester) async {
        await settleWith(tester);
        await toDeleteRow(tester);
        expect(deleteTile(tester).enabled, isFalse);
        expect(inRow(_onlineOnlyCopy), findsOneWidget);
      },
    );

    auditScreen(
      'delete confirm',
      build: screen(),
      arrange: (tester) async {
        await settleWith(tester);
        await openDelete(tester);
        expect(find.text('Delete Sunday Crew?'), findsOneWidget);
        expect(confirm().hitTestable(), findsOneWidget);
      },
    );

    // The delete never answers, so the row keeps spinning.
    auditScreen(
      'deleting',
      build: screen(),
      settle: false,
      arrange: (tester) async {
        when(
          () => remote.deleteHousehold(any()),
        ).thenAnswer((_) => Completer<HouseholdDeletion>().future);
        await settleWith(tester);
        await confirmPending(tester);
        expect(inRow(_deletingCopy), findsOneWidget);
        expect(deleteRow().hitTestable(), findsOneWidget);
      },
    );

    auditScreen(
      'a refused delete',
      build: screen(),
      arrange: (tester) async {
        when(() => remote.deleteHousehold(any())).thenThrow(
          const HouseholdRemotePermanentException('no', statusCode: 403),
        );
        await settleWith(tester);
        await confirmFailing(tester);
        expect(failure(), findsOneWidget);
        // From the Leave row down: Leave, the banner and Delete, none of them
        // cut off by the top of the view.
        await tester.ensureVisible(leaveRow());
        await tester.pumpAndSettle();
        expect(leaveRow().hitTestable(), findsOneWidget);
        expect(dismiss().hitTestable(), findsOneWidget);
        expect(deleteRow().hitTestable(), findsOneWidget);
      },
    );

    // The bar is on the page beneath once the screens have gone. Undo and
    // the close icon are its controls. The Undo is Material's
    // `inversePrimary` on `inverseSurface`, a pair the palette solves for
    // the app's first bar with an action (#413).
    auditScreen(
      'Deleted, with Undo',
      build: screen(),
      arrange: (tester) async {
        when(
          () => remote.deleteHousehold(any()),
        ).thenAnswer((_) async => _deleted());
        await settleWith(tester);
        await openDelete(tester);
        await tester.tap(confirm());
        await pumpPastDeleted(tester);
        Navigator.of(tester.element(deleteRow())).pop();
        await tester.pumpAndSettle();
        expect(undo().hitTestable(), findsOneWidget);
      },
    );
  });
}
