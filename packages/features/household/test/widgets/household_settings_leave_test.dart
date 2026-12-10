import 'dart:async';
import 'dart:ui' show Tristate;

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
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

class _MockHouseholdRepository extends Mock implements HouseholdRepository {}

class _MockMemberRemote extends Mock
    implements HouseholdMemberRemoteDataSource {}

const _id = 'h-1';

Household _household(
  String id, {
  String name = 'Sunday Crew',
  String? description,
}) => Household(
  id: id,
  name: name,
  description: description,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

HouseholdMember _member(
  String userId, {
  HouseholdRole? role = HouseholdRole.householdMember,
  String? username,
  String? displayName,
}) => HouseholdMember(
  id: 'm-$userId',
  userId: userId,
  householdId: _id,
  role: role,
  username: username,
  displayName: displayName,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

const _onlineOnlyCopy = "Available when you're online";
const _leaveCopy = 'Leave household';
const _leavingCopy = 'Leaving\u{2026}';
const _lastOwnerCopy = 'Make another member the owner first.';
// #477: Delete is the next row, and the way out for an owner alone.
/// With no households client the screen shows no Delete row, so Leave's
/// reason does not point to it.
const _onlyMemberCopy = "You're the only member.";
const _beneathCopy = 'The page beneath';

final HouseholdMember _owner = _member(
  'u-me',
  role: HouseholdRole.householdOwner,
);
final HouseholdMember _coOwner = _member(
  'u-2',
  role: HouseholdRole.householdOwner,
  displayName: 'Zed',
);
final HouseholdMember _zed = _member('u-2', displayName: 'Zed');

/// Pins the Leave row in the household settings screen's Danger zone (#479,
/// #1272): who is offered it, why it is disabled, its confirmation, the
/// request it sends, what the screen does with each answer, and how it tells
/// the screens beneath through the session's departures.
void main() {
  late _MockHouseholdRepository repository;
  late _MockMemberRemote remote;
  late StreamController<List<Household>> households;
  late StreamController<List<HouseholdMember>> members;
  late HouseholdHydrationStatus status;
  late int backs;
  late int refreshes;
  late FakeSessionLease lease;
  late HouseholdDepartures departures;

  setUp(() {
    repository = _MockHouseholdRepository();
    remote = _MockMemberRemote();
    households = StreamController<List<Household>>.broadcast();
    members = StreamController<List<HouseholdMember>>.broadcast();
    status = HouseholdHydrationStatus();
    backs = 0;
    refreshes = 0;
    lease = FakeSessionLease();
    departures = HouseholdDepartures();
    when(repository.watchHouseholds).thenAnswer((_) => households.stream);
    when(() => repository.watchMembers(any()))
        .thenAnswer((_) => members.stream);
    when(() => repository.getCurrentUserMember(any()))
        .thenAnswer((_) async => _member('u-me'));
    when(() => repository.removeCachedMember(any(), any()))
        .thenAnswer((_) async {});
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
    TextScaler? textScaler,
    ThemeData? theme,
    void Function(BuildContext context, String householdId)? onEdit,
    HouseholdBlockBuilder? sharingSection,
    HouseholdMemberRemoteDataSource? members,
    Future<void> Function()? onMembershipChanged,
    ValueListenable<bool>? offline,
    bool pushed = false,
  }) {
    final settings = HouseholdSettingsScreen(
      householdId: _id,
      repository: repository,
      session: lease,
      hydration: status.watch(),
      onBack: onBack,
      departures: departures,
      onEdit: onEdit,
      sharingSection: sharingSection,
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
      home: pushed ? null : settings,
      routes: pushed
          ? {
              '/': (_) => const Scaffold(body: Text(_beneathCopy)),
              '/settings': (_) => settings,
            }
          : const {},
      initialRoute: pushed ? '/settings' : null,
    );
  }

  /// Everything Leave needs: a member client, its refresh, and a way back.
  Widget withLeave({
    TextScaler? textScaler,
    ThemeData? theme,
    ValueListenable<bool>? offline,
    void Function(BuildContext context, String householdId)? onEdit,
    HouseholdBlockBuilder? sharingSection,
  }) => harness(
    onBack: (_) => backs++,
    textScaler: textScaler,
    theme: theme,
    onEdit: onEdit,
    sharingSection: sharingSection,
    members: remote,
    onMembershipChanged: () async => refreshes++,
    offline: offline,
  );

  /// Lands the household plus its roster and lets the identity future
  /// resolve, which is the ordinary "screen has loaded" position.
  Future<void> settleWith(
    WidgetTester tester, {
    Household? household,
    List<HouseholdMember>? roster,
  }) async {
    households.add([household ?? _household(_id)]);
    members.add(roster ?? [_member('u-me')]);
    await tester.pumpAndSettle();
  }

  Finder leaveRow() => find.byKey(HouseholdSettingsScreen.leaveKey);

  ListTile leaveTile(WidgetTester tester) =>
      tester.widget<ListTile>(leaveRow());

  Finder inRow(String text) =>
      find.descendant(of: leaveRow(), matching: find.text(text));

  Finder confirm() => find.byKey(HouseholdSettingsScreen.leaveConfirmKey);

  Finder failure() => find.byKey(HouseholdSettingsScreen.leaveFailureKey);

  Finder inFailure(String text) =>
      find.descendant(of: failure(), matching: find.text(text));

  BgeBannerTone toneOf(WidgetTester tester) =>
      tester.widget<BgeInlineBanner>(failure()).tone;

  Future<void> openLeave(WidgetTester tester) async {
    await tester.ensureVisible(leaveRow());
    await tester.pumpAndSettle();
    await tester.tap(leaveRow());
    await tester.pumpAndSettle();
  }

  /// Confirms against a request that has not answered. It cannot settle: the
  /// row's spinner animates until the reply lands.
  Future<void> confirmPending(WidgetTester tester) async {
    await openLeave(tester);
    await tester.tap(confirm());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> confirmLeave(WidgetTester tester) async {
    await openLeave(tester);
    await tester.tap(confirm());
    await tester.pumpAndSettle();
  }

  /// Pumps past a 200's pop. It cannot settle: a counting `onBack` never
  /// takes the route away, and the held row's spinner animates until it
  /// goes.
  Future<void> pumpPastLeft(WidgetTester tester) async {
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

  /// Whether the primary focus is the row's own.
  bool rowFocused() => focusedIn(leaveRow());

  /// The settings page itself, not a spinner, an error or the not-found
  /// page.
  void expectReady() {
    expect(find.text('Household settings'), findsOneWidget);
    expect(find.byType(BgeLoadingState), findsNothing);
    expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsNothing);
    // The read-error page has the same title, and no spinner either.
    expect(find.text("We couldn't open this household."), findsNothing);
  }

  /// Puts focus on the row.
  Future<void> focusRow(WidgetTester tester) async {
    Focus.of(tester.element(inRow(_leaveCopy))).requestFocus();
    await tester.pump();
    expect(rowFocused(), isTrue);
  }

  /// Where the row's focus is held while it is disabled (#741).
  FocusNode rowPark(WidgetTester tester) => Focus.of(
    tester.element(
      find.ancestor(of: leaveRow(), matching: find.byType(BgeRowFocusRing)),
    ),
  );

  /// From the keyboard alone: Tabs to the Leave row, presses it and
  /// confirms.
  Future<void> leaveFromKeyboard(WidgetTester tester) async {
    for (var i = 0; i < 5 && !rowFocused(); i++) {
      await press(tester, LogicalKeyboardKey.tab);
    }
    expect(rowFocused(), isTrue);
    await press(tester, LogicalKeyboardKey.enter);
    expect(confirm(), findsOneWidget);
    // The first Tab lands on Cancel, the second on the confirm button.
    await press(tester, LogicalKeyboardKey.tab);
    await press(tester, LogicalKeyboardKey.tab);
    await press(tester, LogicalKeyboardKey.enter);
    expect(confirm(), findsNothing);
  }

  group('who is offered Leave', () {
    testWidgets('every role is offered Leave', (tester) async {
      await tester.pumpWidget(withLeave());
      await settleWith(tester, roster: [_owner, _coOwner]);

      for (final role in [
        HouseholdRole.householdOwner,
        HouseholdRole.householdAdmin,
        HouseholdRole.householdMember,
        HouseholdRole.householdGuest,
      ]) {
        // Beside another owner, so even an owner may go.
        members.add([_member('u-me', role: role), _coOwner]);
        await tester.pumpAndSettle();

        expect(leaveRow(), findsOneWidget, reason: role.name);
        expect(leaveTile(tester).enabled, isTrue, reason: role.name);
        expect(inRow(_leaveCopy), findsOneWidget, reason: role.name);
        expect(leaveTile(tester).subtitle, isNull, reason: role.name);
      }
    });

    testWidgets('a focused Leave row is ringed (#758)', (tester) async {
      await tester.pumpWidget(withLeave());
      await settleWith(tester, roster: [_member('u-me'), _coOwner]);

      expect(await keyboardFocusShowsRing(tester, inRow(_leaveCopy)), isTrue);
    });

    testWidgets('the row comes last, in the Danger zone after Your sharing, '
        'in the error colour', (tester) async {
      const sectionKey = Key('sharing');
      await tester.pumpWidget(
        withLeave(
          sharingSection: (_, _) =>
              const Placeholder(key: sectionKey, fallbackHeight: 40),
        ),
      );
      await settleWith(tester, roster: [_member('u-me'), _coOwner]);

      final section = find.byKey(sectionKey);
      expect(section, findsOneWidget);
      expect(
        tester.getTopLeft(leaveRow()).dy,
        greaterThan(tester.getBottomLeft(section).dy),
      );
      expect(
        find.descendant(
          of: find.byKey(HouseholdSettingsScreen.dangerZoneKey),
          matching: leaveRow(),
        ),
        findsOneWidget,
      );

      final error = BgeTheme.light().colorScheme.error;
      final icon = find.descendant(
        of: leaveRow(),
        matching: find.byIcon(Icons.logout),
      );
      expect(icon, findsOneWidget);
      expect(IconTheme.of(tester.element(icon)).color, error);
      expect(
        tester
            .renderObject<RenderParagraph>(inRow(_leaveCopy))
            .text
            .style
            ?.color,
        error,
      );
    });

    testWidgets(
      'no Leave without a member client, without onBack or departures, or for '
      'a local-only household',
      (tester) async {
        final roster = [_member('u-me'), _coOwner];

        // No member client, so no bloc to leave with.
        await tester.pumpWidget(harness(onBack: (_) => backs++));
        await settleWith(tester, roster: roster);
        expectReady();
        expect(leaveRow(), findsNothing);

        // A member client without its refresh is no member client.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          harness(onBack: (_) => backs++, members: remote),
        );
        await settleWith(tester, roster: roster);
        expectReady();
        expect(leaveRow(), findsNothing);

        // Nowhere to go once it has left.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          harness(members: remote, onMembershipChanged: () async {}),
        );
        await settleWith(tester, roster: roster);
        expectReady();
        expect(leaveRow(), findsNothing);

        // The screens beneath take it away once it has left (#1272).
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          harness(
            departures: departures,
            members: remote,
            onMembershipChanged: () async {},
          ),
        );
        await settleWith(tester, roster: roster);
        expect(leaveRow(), findsOneWidget);

        // The server does not know the household yet.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(withLeave());
        await settleWith(
          tester,
          household: _household(_id).copyWith(isLocalOnly: true),
          roster: roster,
        );
        expectReady();
        expect(leaveRow(), findsNothing);
      },
    );
  });

  group('why Leave is disabled', () {
    testWidgets('the last owner sees Leave disabled with the reason', (
      tester,
    ) async {
      await tester.pumpWidget(withLeave());
      await settleWith(tester, roster: [_owner, _zed]);

      expect(leaveTile(tester).enabled, isFalse);
      expect(inRow(_leaveCopy), findsOneWidget);
      expect(inRow(_lastOwnerCopy), findsOneWidget);
      // One node, read with its reason, that doesn't offer a focus it can't
      // take.
      expect(
        tester.getSemantics(leaveRow()),
        isSemantics(
          label: '$_leaveCopy\n$_lastOwnerCopy',
          hasEnabledState: true,
          isEnabled: false,
          isFocusable: false,
          hasFocusAction: false,
        ),
      );

      // The tile's own disabled look, not the error colour, for the title.
      expect(
        tester
            .renderObject<RenderParagraph>(inRow(_leaveCopy))
            .text
            .style
            ?.color,
        BgeTheme.light().disabledColor,
      );
      // The reason stays legible on the disabled row, at the online-only
      // reason's size.
      final reasonStyle = tester
          .renderObject<RenderParagraph>(inRow(_lastOwnerCopy))
          .text
          .style;
      expect(reasonStyle?.color, BgeTheme.light().colorScheme.onSurfaceVariant);
      expect(
        reasonStyle?.fontSize,
        Theme.of(tester.element(leaveRow())).textTheme.bodySmall?.fontSize,
      );

      await tester.tap(leaveRow(), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(confirm(), findsNothing);
    });

    testWidgets("an owner alone sees You're the only member", (tester) async {
      await tester.pumpWidget(withLeave());
      await settleWith(tester, roster: [_owner]);

      expect(leaveTile(tester).enabled, isFalse);
      expect(inRow(_onlyMemberCopy), findsOneWidget);
      expect(inRow(_lastOwnerCopy), findsNothing);
    });

    testWidgets('a co-owner leaving elsewhere disables Leave live', (
      tester,
    ) async {
      final amy = _member('u-3', displayName: 'Amy');
      await tester.pumpWidget(withLeave());
      await settleWith(tester, roster: [_owner, _coOwner, amy]);
      expect(leaveTile(tester).enabled, isTrue);
      expect(inRow(_lastOwnerCopy), findsNothing);

      // Zed leaves on another device, and the next hydrate says so.
      members.add([_owner, amy]);
      await tester.pumpAndSettle();

      expect(leaveTile(tester).enabled, isFalse);
      expect(inRow(_lastOwnerCopy), findsOneWidget);
    });

    testWidgets('a co-owner leaving elsewhere leaves the focused row its '
        'place, and its focus once another is made (#742)', (tester) async {
      final amy = _member('u-3', displayName: 'Amy');
      await tester.pumpWidget(withLeave());
      await settleWith(tester, roster: [_owner, _coOwner, amy]);
      await focusRow(tester);

      members.add([_owner, amy]);
      await tester.pumpAndSettle();

      expect(leaveTile(tester).enabled, isFalse);
      expect(rowPark(tester).hasPrimaryFocus, isTrue);
      expect(
        tester.getSemantics(leaveRow()),
        isSemantics(
          label: '$_leaveCopy\n$_lastOwnerCopy',
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          isFocused: true,
        ),
      );

      members.add([_owner, _member('u-3', role: HouseholdRole.householdOwner)]);
      await tester.pumpAndSettle();

      expect(leaveTile(tester).enabled, isTrue);
      expect(rowFocused(), isTrue);
    });

    group('offline (#49)', () {
      late ValueNotifier<bool> offline;

      setUp(() => offline = ValueNotifier(true));

      tearDown(() => offline.dispose());

      testWidgets('offline, Leave is disabled with the online-only reason', (
        tester,
      ) async {
        await tester.pumpWidget(withLeave(offline: offline));
        await settleWith(tester, roster: [_member('u-me'), _coOwner]);

        expect(leaveTile(tester).enabled, isFalse);
        expect(inRow(_onlineOnlyCopy), findsOneWidget);
        expect(
          tester.getSemantics(leaveRow()),
          isSemantics(
            label: '$_leaveCopy\n$_onlineOnlyCopy',
            hasEnabledState: true,
            isEnabled: false,
            isFocusable: false,
            hasFocusAction: false,
          ),
        );

        offline.value = false;
        await tester.pumpAndSettle();

        expect(leaveTile(tester).enabled, isTrue);
        expect(inRow(_onlineOnlyCopy), findsNothing);
      });

      testWidgets('a connection that drops and comes back keeps the row, and '
          'its semantics node', (tester) async {
        // One shape online and offline (STYLE_GUIDE, Online-only controls):
        // only the online-only note comes and goes.
        offline.value = false;
        await tester.pumpWidget(withLeave(offline: offline));
        await settleWith(tester, roster: [_member('u-me'), _coOwner]);
        final element = tester.element(leaveRow());
        final node = tester.getSemantics(leaveRow()).id;

        offline.value = true;
        await tester.pumpAndSettle();
        expect(leaveTile(tester).enabled, isFalse);
        expect(inRow(_onlineOnlyCopy), findsOneWidget);
        expect(tester.element(leaveRow()), same(element));
        expect(tester.getSemantics(leaveRow()).id, node);

        offline.value = false;
        await tester.pumpAndSettle();
        expect(leaveTile(tester).enabled, isTrue);
        expect(inRow(_onlineOnlyCopy), findsNothing);
        expect(tester.element(leaveRow()), same(element));
        expect(tester.getSemantics(leaveRow()).id, node);
      });

      testWidgets('a connection that drops and comes back leaves the focused '
          'row its place, and its focus (#741)', (tester) async {
        offline.value = false;
        await tester.pumpWidget(withLeave(offline: offline));
        await settleWith(tester, roster: [_member('u-me'), _coOwner]);
        final node = tester.getSemantics(leaveRow()).id;
        await focusRow(tester);

        offline.value = true;
        await tester.pump();
        expect(leaveTile(tester).enabled, isFalse);
        expect(rowPark(tester).hasPrimaryFocus, isTrue);
        await tester.pump();
        // One node, a button throughout: on the web it keeps its element, and
        // the browser's focus.
        expect(
          tester.getSemantics(leaveRow()),
          isSemantics(
            label: '$_leaveCopy\n$_onlineOnlyCopy',
            isButton: true,
            hasEnabledState: true,
            isEnabled: false,
            isFocused: true,
            hasTapAction: false,
          ),
        );
        expect(tester.getSemantics(leaveRow()).id, node);

        await press(tester, LogicalKeyboardKey.enter);
        expect(confirm(), findsNothing);

        offline.value = false;
        await tester.pumpAndSettle();
        expect(rowFocused(), isTrue);
        expect(
          tester.getSemantics(leaveRow()),
          isSemantics(label: _leaveCopy, isButton: true, isFocused: true),
        );
        expect(tester.getSemantics(leaveRow()).id, node);
      });

      testWidgets('offline and last owner, only the last-owner reason shows', (
        tester,
      ) async {
        await tester.pumpWidget(withLeave(offline: offline));
        await settleWith(tester, roster: [_owner, _zed]);

        expect(leaveTile(tester).enabled, isFalse);
        expect(inRow(_lastOwnerCopy), findsOneWidget);
        expect(inRow(_onlineOnlyCopy), findsNothing);
      });
    });
  });

  group('the confirmation', () {
    testWidgets('asks first, in the error colour', (tester) async {
      await tester.pumpWidget(withLeave());
      await settleWith(tester, roster: [_member('u-me'), _coOwner]);

      await openLeave(tester);

      expect(find.text('Leave Sunday Crew?'), findsOneWidget);
      expect(
        find.text(
          'You lose access to the household and its events. To come back, '
          'you need a new invite.',
        ),
        findsOneWidget,
      );
      expect(find.text('Cancel'), findsOneWidget);
      expect(
        find.descendant(of: confirm(), matching: find.text('Leave')),
        findsOneWidget,
      );
      final style = tester.widget<TextButton>(confirm()).style;
      expect(
        style?.foregroundColor?.resolve(const {}),
        BgeTheme.light().colorScheme.error,
      );
      verifyNever(() => remote.leave(any()));
    });

    testWidgets('confirming sends one leave', (tester) async {
      final reply = Completer<HouseholdMember>();
      when(() => remote.leave(any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(withLeave());
      await settleWith(tester, roster: [_member('u-me'), _coOwner]);

      // A double tap on the row asks once.
      await tester.ensureVisible(leaveRow());
      await tester.pumpAndSettle();
      await tester.tap(leaveRow());
      await tester.tap(leaveRow(), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);

      // A double tap on the confirm: the second lands while the dialog is on
      // its way out.
      await tester.tap(confirm());
      await tester.tap(confirm(), warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      verify(() => remote.leave(_id)).called(1);
      // The second tap took nothing else with it, the page included.
      expect(confirm(), findsNothing);
      expectReady();
      expect(tester.takeException(), isNull);

      reply.complete(_member('u-me'));
      await pumpPastLeft(tester);

      verifyNoMoreInteractions(remote);
      expect(backs, 1);
    });

    testWidgets('cancelling sends nothing', (tester) async {
      await tester.pumpWidget(withLeave());
      await settleWith(tester, roster: [_member('u-me'), _coOwner]);

      await openLeave(tester);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.text('Leave Sunday Crew?'), findsNothing);
      verifyNever(() => remote.leave(any()));
      expect(failure(), findsNothing);
      expect(leaveTile(tester).enabled, isTrue);
      expect(backs, 0);
    });
  });

  group('while a leave is on its way', () {
    testWidgets(
      'while sending, Leave stays enabled and reads Leaving\u{2026}',
      (tester) async {
        final reply = Completer<HouseholdMember>();
        when(() => remote.leave(any())).thenAnswer((_) => reply.future);
        await tester.pumpWidget(withLeave());
        await settleWith(tester, roster: [_member('u-me'), _coOwner]);

        await confirmPending(tester);

        // Enabled so it can hold focus (#607); a press does nothing.
        expect(leaveTile(tester).enabled, isTrue);
        expect(tester.getSemantics(leaveRow()).label, contains(_leavingCopy));
        // Said to a screen reader to be unavailable, with nothing to press.
        expect(
          tester.getSemantics(leaveRow()),
          isSemantics(
            label: _leavingCopy,
            isButton: true,
            hasEnabledState: true,
            isEnabled: false,
            hasTapAction: false,
          ),
        );
        expect(
          find.descendant(
            of: leaveRow(),
            matching: find.byType(CircularProgressIndicator),
          ),
          findsOneWidget,
        );

        await tester.tap(leaveRow());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(confirm(), findsNothing);
        verify(() => remote.leave(_id)).called(1);

        reply.completeError(
          const HouseholdMemberRefusedException('no', statusCode: 400),
        );
        await tester.pumpAndSettle();

        expect(inRow(_leaveCopy), findsOneWidget);
        expect(inRow(_leavingCopy), findsNothing);
      },
    );

    testWidgets('from the keyboard, Leave keeps focus while its request runs '
        'and after', (tester) async {
      final reply = Completer<HouseholdMember>();
      when(() => remote.leave(any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(withLeave());
      await settleWith(tester, roster: [_member('u-me'), _coOwner]);

      await leaveFromKeyboard(tester);

      expect(inRow(_leavingCopy), findsOneWidget);
      expect(rowFocused(), isTrue);
      expect(tester.getSemantics(leaveRow()), isSemantics(isFocused: true));

      reply.completeError(const HouseholdMemberTransientException('down'));
      await tester.pumpAndSettle();

      expect(
        inFailure("Couldn't reach the server. Try again."),
        findsOneWidget,
      );
      expect(rowFocused(), isTrue);
      expect(tester.getSemantics(leaveRow()), isSemantics(isFocused: true));
    });
  });

  group('the answer', () {
    testWidgets(
      'a 200 keeps the household on screen, pops once, and says so in a '
      'SnackBar',
      (tester) async {
        when(() => remote.leave(any()))
            .thenAnswer((_) async => _member('u-me'));
        // As the cache does: the person's own row goes, and the membership
        // gate then hides the household.
        when(() => repository.removeCachedMember(any(), any()))
            .thenAnswer((_) async {
              members.add([_coOwner]);
              households.add(const []);
            });
        await tester.pumpWidget(withLeave());
        await settleWith(tester, roster: [_member('u-me'), _coOwner]);

        await openLeave(tester);
        await tester.tap(confirm());
        await pumpPastLeft(tester);

        verify(() => repository.removeCachedMember(_id, 'u-me')).called(1);
        expect(backs, 1);
        expect(find.text('You left Sunday Crew.'), findsOneWidget);
        // Held: the last ready page, not the not-found one the gate gives.
        expectReady();
        expect(find.byKey(HouseholdSettingsScreen.dangerZoneKey), findsOne);
        // Nothing flashes on the way out.
        expect(inRow(_leavingCopy), findsOneWidget);
        expect(leaveTile(tester).enabled, isTrue);
        expect(refreshes, 1);
      },
    );

    testWidgets('an enveloped 404 stays, with the gone banner', (tester) async {
      when(() => remote.leave(any())).thenThrow(
        const HouseholdMemberRefusedException('gone', statusCode: 404),
      );
      await tester.pumpWidget(withLeave());
      await settleWith(tester, roster: [_member('u-me'), _coOwner]);

      await confirmLeave(tester);

      expect(
        inFailure("You're no longer in this household. It's being read again."),
        findsOneWidget,
      );
      expect(toneOf(tester), BgeBannerTone.warning);
      expect(backs, 0);
      expectReady();
      expect(leaveTile(tester).enabled, isTrue);
      expect(refreshes, 1);
      verifyNever(() => repository.removeCachedMember(any(), any()));
      // Directly above the row.
      expect(
        tester.getBottomLeft(failure()).dy,
        lessThanOrEqualTo(tester.getTopLeft(leaveRow()).dy),
      );

      await tester.tap(
        find.descendant(of: failure(), matching: find.text('Dismiss')),
      );
      await tester.pumpAndSettle();
      expect(failure(), findsNothing);
    });

    testWidgets('a 400 shows the last-owner banner', (tester) async {
      when(
        () => remote.leave(any()),
      ).thenThrow(const HouseholdMemberRefusedException('no', statusCode: 400));
      await tester.pumpWidget(withLeave());
      await settleWith(tester, roster: [_owner, _coOwner]);

      await confirmLeave(tester);

      expect(
        inFailure(
          "You're the household's only owner. Make another member the owner "
          'first.',
        ),
        findsOneWidget,
      );
      expect(toneOf(tester), BgeBannerTone.warning);
      expect(backs, 0);
    });

    group('offline (#49)', () {
      late ValueNotifier<bool> offline;

      setUp(() => offline = ValueNotifier(false));

      tearDown(() => offline.dispose());

      testWidgets(
        'a connection lost after confirming shows the offline banner and '
        'removes nothing',
        (tester) async {
          when(() => remote.leave(any()))
              .thenThrow(const HouseholdMemberTransientException('down'));
          await tester.pumpWidget(withLeave(offline: offline));
          await settleWith(tester, roster: [_member('u-me'), _coOwner]);

          await openLeave(tester);
          // The connection drops with the dialog open, which is not gated.
          offline.value = true;
          await tester.pumpAndSettle();
          await tester.tap(confirm());
          await tester.pumpAndSettle();

          verify(() => remote.leave(_id)).called(1);
          expect(
            inFailure("Couldn't reach the server. Try again."),
            findsOneWidget,
          );
          expect(toneOf(tester), BgeBannerTone.error);
          verifyNever(() => repository.removeCachedMember(any(), any()));
          expect(backs, 0);
          expect(refreshes, 0);
          expectReady();
        },
      );
    });
  });

  group('the Leave row and its confirmation fit at 320dp and 2.0 text', () {
    Future<void> pumpNarrow(
      WidgetTester tester, {
      required Household household,
      required List<HouseholdMember> roster,
      ValueListenable<bool>? offline,
    }) async {
      useViewSize(tester, const Size(320, 640));
      await tester.pumpWidget(
        withLeave(textScaler: const TextScaler.linear(2), offline: offline),
      );
      await settleWith(tester, household: household, roster: roster);
      await tester.ensureVisible(leaveRow());
      await tester.pumpAndSettle();
    }

    void expectWithinWidth(WidgetTester tester, Finder finder) {
      final rect = tester.getRect(finder);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(320));
    }

    testWidgets('the reason line', (tester) async {
      await pumpNarrow(
        tester,
        household: _household(_id),
        roster: [_owner, _zed],
      );

      expect(tester.takeException(), isNull);
      expect(inRow(_lastOwnerCopy), findsOneWidget);
      expectWithinWidth(tester, inRow(_lastOwnerCopy));
      expectWithinWidth(tester, leaveRow());
    });

    testWidgets('the online-only reason', (tester) async {
      final offline = ValueNotifier(true);
      addTearDown(offline.dispose);
      await pumpNarrow(
        tester,
        offline: offline,
        household: _household(_id),
        roster: [_member('u-me'), _coOwner],
      );

      expect(tester.takeException(), isNull);
      expect(inRow(_onlineOnlyCopy), findsOneWidget);
      expectWithinWidth(tester, inRow(_onlineOnlyCopy));
      expectWithinWidth(tester, leaveRow());
    });

    testWidgets('the confirmation', (tester) async {
      const name = 'Maximiliana Theodora Wolfeschlegelsteinhausen-Bergdorff';
      await pumpNarrow(
        tester,
        household: _household(_id, name: name),
        roster: [_member('u-me'), _coOwner],
      );
      expect(tester.takeException(), isNull);

      await tester.tap(leaveRow());
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Leave $name?'), findsOneWidget);
      // The dialog scrolls rather than pushing its buttons off the screen.
      await tester.ensureVisible(confirm());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(confirm().hitTestable(), findsOneWidget);
    });
  });

  group('focus while the page is held (#479)', () {
    testWidgets('stays on the Leave row once a leave is accepted, as the '
        'cache lets the household go', (tester) async {
      when(() => remote.leave(any())).thenAnswer((_) async => _member('u-me'));
      // The roster drops the viewer, then the membership gate hides the
      // household, while the page still draws it as it was.
      when(() => repository.removeCachedMember(any(), any()))
          .thenAnswer((_) async => members.add([_coOwner]));
      await tester.pumpWidget(withLeave());
      await settleWith(tester, roster: [_owner, _coOwner]);

      await leaveFromKeyboard(tester);
      await pumpPastLeft(tester);

      expect(backs, 1);
      expect(rowFocused(), isTrue);

      households.add(const []);
      await pumpPastLeft(tester);

      expectReady();
      expect(inRow(_leavingCopy), findsOneWidget);
      expect(rowFocused(), isTrue);
    });
  });

  // Without the session's departures, the screen goes itself through
  // `onBack`, as a composition without them has it.
  group('a 200 pops the screen as a real route', () {
    /// The settings screen pushed over [_beneathCopy], with an `onBack` that
    /// pops, as the app's does.
    Widget pushedOver({
      void Function(BuildContext context, String householdId)? onEdit,
      HouseholdBlockBuilder? sharingSection,
    }) => harness(
      onBack: (context) {
        backs++;
        Navigator.of(context).pop();
      },
      onEdit: onEdit,
      sharingSection: sharingSection,
      members: remote,
      onMembershipChanged: () async => refreshes++,
      pushed: true,
    );

    void expectBackBeneath() {
      expect(find.byType(HouseholdSettingsScreen), findsNothing);
      expect(find.text(_beneathCopy), findsOneWidget);
      expect(find.text('You left Sunday Crew.'), findsOneWidget);
      expect(backs, 1);
    }

    testWidgets('the screen goes, and the SnackBar shows on the page beneath', (
      tester,
    ) async {
      when(() => remote.leave(any())).thenAnswer((_) async => _member('u-me'));
      await tester.pumpWidget(pushedOver());
      await settleWith(tester, roster: [_member('u-me'), _coOwner]);
      expect(find.text(_beneathCopy), findsNothing);

      await confirmLeave(tester);

      expectBackBeneath();
    });

    testWidgets('a dialog open over the screen closes first, so the screen '
        'still goes', (tester) async {
      const dialog = 'A dialog from Your sharing';
      final reply = Completer<HouseholdMember>();
      when(() => remote.leave(any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(
        pushedOver(
          sharingSection: (context, _) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => const AlertDialog(content: Text(dialog)),
            ),
            child: const Text('Open'),
          ),
        ),
      );
      await settleWith(tester, roster: [_owner, _coOwner]);

      await confirmPending(tester);
      // The page stays live while the leave is on its way: Your sharing opens
      // a dialog.
      await tester.tap(find.text('Open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text(dialog), findsOneWidget);

      reply.complete(_member('u-me'));
      await pumpPastLeft(tester);

      expect(find.text(dialog), findsNothing);
      expectBackBeneath();
    });

    testWidgets('a route pushed over the screen goes first, so the screen '
        'still goes', (tester) async {
      const form = 'The edit form';
      final reply = Completer<HouseholdMember>();
      when(() => remote.leave(any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(
        pushedOver(
          onEdit: (context, _) => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => const Scaffold(body: Text(form)),
            ),
          ),
        ),
      );
      await settleWith(tester, roster: [_owner, _coOwner]);

      await confirmPending(tester);
      final edit = find.byKey(HouseholdSettingsScreen.editKey);
      await tester.ensureVisible(edit);
      await tester.pump();
      await tester.tap(edit);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(form), findsOneWidget);

      reply.complete(_member('u-me'));
      await pumpPastLeft(tester);

      expect(find.text(form), findsNothing);
      expectBackBeneath();
    });

    testWidgets('a household gone from the cache while the leave is on its '
        'way still goes, named as it was', (tester) async {
      final reply = Completer<HouseholdMember>();
      when(() => remote.leave(any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(pushedOver());
      await settleWith(tester, roster: [_member('u-me'), _coOwner]);

      await confirmPending(tester);
      // A hydrate that read the list after the server let the person go
      // takes the household, and the Leave row with it, off the page.
      households.add(const []);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(leaveRow(), findsNothing);

      reply.complete(_member('u-me'));
      await pumpPastLeft(tester);
      // The pop starts after the first frame here, so the exit's first tick
      // is the second one: one more interval lets it finish.
      await tester.pump(const Duration(seconds: 1));

      expectBackBeneath();
    });

    testWidgets('a screen already on its way out is not popped again', (
      tester,
    ) async {
      final reply = Completer<HouseholdMember>();
      when(() => remote.leave(any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(pushedOver());
      await settleWith(tester, roster: [_member('u-me'), _coOwner]);

      await confirmPending(tester);
      // Back while the leave is on its way, and the answer lands during the
      // screen's exit.
      Navigator.of(tester.element(leaveRow())).pop();
      await tester.pump();
      reply.complete(_member('u-me'));
      await pumpPastLeft(tester);

      expect(tester.takeException(), isNull);
      expect(find.byType(HouseholdSettingsScreen), findsNothing);
      expect(find.text(_beneathCopy), findsOneWidget);
      expect(find.text('You left Sunday Crew.'), findsOneWidget);
      expect(backs, 0);
    });

    // #464: the leave outlives the screen. Gone before the answer lands, it
    // still says how it went, on the page beneath, and goes nowhere: the
    // user already has.
    group('left mid-leave', () {
      late Completer<HouseholdMember> reply;
      late LeaveHouseholdBloc bloc;

      /// Confirms a leave whose answer waits on [reply], then goes back to
      /// the page beneath. When [endSession], the session ends in the same
      /// turn. Pumps 50 ms into the exit, with the screen still leaving.
      Future<void> confirmThenPop(
        WidgetTester tester, {
        bool endSession = false,
      }) async {
        reply = Completer<HouseholdMember>();
        when(() => remote.leave(any())).thenAnswer((_) => reply.future);
        await tester.pumpWidget(pushedOver());
        await settleWith(tester, roster: [_member('u-me'), _coOwner]);
        bloc = BlocProvider.of<LeaveHouseholdBloc>(tester.element(leaveRow()));

        await confirmPending(tester);
        expect(bloc.state.busy, isTrue);
        Navigator.of(tester.element(leaveRow())).pop();
        if (endSession) lease.isLive = false;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(HouseholdSettingsScreen), findsOneWidget);
      }

      /// Confirms a leave whose answer waits on [reply], then goes back to
      /// the page beneath, and lets the screen go, while it is on its way.
      Future<void> confirmThenGo(WidgetTester tester) async {
        await confirmThenPop(tester);
        await tester.pumpAndSettle();
        expect(find.byType(HouseholdSettingsScreen), findsNothing);
      }

      Future<bool> closed(WidgetTester tester) async {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        return bloc.isClosed;
      }

      /// The page beneath is the only route: nothing was pushed or popped
      /// after the user went back.
      void expectStackUnchanged(WidgetTester tester) {
        expect(find.text(_beneathCopy), findsOneWidget);
        expect(
          Navigator.of(tester.element(find.text(_beneathCopy))).canPop(),
          false,
        );
        expect(backs, 0);
      }

      Finder inSnackBar(String copy) =>
          find.descendant(of: find.byType(SnackBar), matching: find.text(copy));

      testWidgets('left mid-leave, the outcome is still said', (tester) async {
        await confirmThenGo(tester);
        // Kept for the leave still on its way.
        expect(await closed(tester), isFalse);

        reply.complete(_member('u-me'));
        await tester.pumpAndSettle();

        expect(inSnackBar('You left Sunday Crew.'), findsOneWidget);
        expectStackUnchanged(tester);
        expect(await closed(tester), isTrue);
      });

      testWidgets('left mid-leave, the outcome said goes when the session '
          'ends (#413)', (tester) async {
        await confirmThenGo(tester);
        reply.complete(_member('u-me'));
        await tester.pumpAndSettle();
        expect(inSnackBar('You left Sunday Crew.'), findsOneWidget);

        lease.isLive = false;
        await tester.pumpAndSettle();

        expect(find.byType(SnackBar), findsNothing);
      });

      testWidgets('left mid-leave, a failure is still said', (tester) async {
        await confirmThenGo(tester);

        reply.completeError(
          const HouseholdMemberRefusedException('no', statusCode: 400),
        );
        await tester.pumpAndSettle();

        expect(
          inSnackBar(
            "You're the household's only owner. Make another member the "
            'owner first.',
          ),
          findsOneWidget,
        );
        expectStackUnchanged(tester);
        expect(await closed(tester), isTrue);
      });

      testWidgets('left mid-leave, nothing is said once the session has '
          'ended', (tester) async {
        await confirmThenGo(tester);
        lease.isLive = false;

        reply.complete(_member('u-me'));
        await tester.pumpAndSettle();

        expect(find.byType(SnackBar), findsNothing);
        expectStackUnchanged(tester);
        // Still closed: ending the session skips the message, not the close.
        expect(await closed(tester), isTrue);
      });

      // The shell ends a session in the same turn it routes away, and the
      // popped route stays mounted through its exit. A leave that settles
      // there asks the lease (#694), is said as it would be once the screen
      // had gone, and goes nowhere (#464).
      group("on the route's way out", () {
        /// Gives the answer, and lets it reach the screen, still inside the
        /// exit.
        Future<void> settle(WidgetTester tester, {required bool fails}) async {
          if (fails) {
            reply.completeError(
              const HouseholdMemberRefusedException('no', statusCode: 400),
            );
          } else {
            reply.complete(_member('u-me'));
          }
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(find.byType(HouseholdSettingsScreen), findsOneWidget);
        }

        /// The keys of the bars showing: a bar said again is a new key.
        Set<Key?> barKeys(WidgetTester tester) => {
          for (final bar in tester.widgetList<SnackBar>(find.byType(SnackBar)))
            bar.key,
        };

        for (final (name, fails) in [('lands', false), ('fails', true)]) {
          testWidgets('a leave that $name after the session ended says '
              'nothing, and the bloc still closes', (tester) async {
            await confirmThenPop(tester, endSession: true);

            await settle(tester, fails: fails);
            expect(find.byType(SnackBar), findsNothing);
            await tester.pumpAndSettle();

            expect(find.byType(SnackBar), findsNothing);
            expectStackUnchanged(tester);
            expect(await closed(tester), isTrue);
          });
        }

        for (final (name, fails, copy) in [
          ('lands', false, 'You left Sunday Crew.'),
          (
            'fails',
            true,
            "You're the household's only owner. Make another member the "
                'owner first.',
          ),
        ]) {
          testWidgets('a leave that $name is said once, and goes nowhere', (
            tester,
          ) async {
            await confirmThenPop(tester);

            await settle(tester, fails: fails);
            // One bar, drawn in both pages' scaffolds while the exit runs.
            expect(inSnackBar(copy), findsWidgets);
            final said = barKeys(tester);
            expect(said, hasLength(1));
            await tester.pumpAndSettle();

            expect(inSnackBar(copy), findsOneWidget);
            expect(barKeys(tester), said);
            expectStackUnchanged(tester);
            expect(await closed(tester), isTrue);
          });
        }
      });
    });
  });

  // With the session's departures, the household's own screen beneath pops
  // this one: the settings screen holds the household, then departs it.
  group("with the session's departures (#1272)", () {
    /// What each notification said of the household: held, then departed.
    late List<(bool, bool)> heard;

    setUp(() {
      heard = [];
      departures.addListener(
        () => heard.add((departures.isHeld(_id), departures.hasDeparted(_id))),
      );
    });

    /// The settings screen pushed over [_beneathCopy], with the session's
    /// departures and an `onBack` that pops, as the app's does.
    Widget withDepartures({
      void Function(BuildContext context, String householdId)? onEdit,
    }) => harness(
      onBack: (context) {
        backs++;
        Navigator.of(context).pop();
      },
      departures: departures,
      onEdit: onEdit,
      members: remote,
      onMembershipChanged: () async => refreshes++,
      pushed: true,
    );

    Finder inSnackBar(String copy) =>
        find.descendant(of: find.byType(SnackBar), matching: find.text(copy));

    testWidgets('a leave accepted while the screen is current holds the '
        'household and departs it once cached', (tester) async {
      bool? heldAtWrite;
      bool? departedAtWrite;
      when(() => remote.leave(any())).thenAnswer((_) async => _member('u-me'));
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
      await tester.pumpWidget(withDepartures());
      await settleWith(tester, roster: [_member('u-me'), _coOwner]);

      await openLeave(tester);
      await tester.tap(confirm());
      await pumpPastLeft(tester);

      // Held by the time the cache write takes the household away, and
      // departed once it has.
      expect(heldAtWrite, isTrue);
      expect(departedAtWrite, isFalse);
      expect(heard, [(true, false), (true, true)]);
      expect(inSnackBar('You left Sunday Crew.'), findsOneWidget);
      expect(refreshes, 1);
      // The screen beneath pops this one, so it never goes by itself.
      expect(backs, 0);
      expect(find.byType(HouseholdSettingsScreen), findsOneWidget);
      // Held: the last ready page, not the not-found one the gate gives.
      expectReady();
      expect(inRow(_leavingCopy), findsOneWidget);

      // Popped from beneath, it leaves the hold to the screen that popped
      // it.
      Navigator.of(tester.element(leaveRow())).pop();
      await tester.pumpAndSettle();
      expect(find.byType(HouseholdSettingsScreen), findsNothing);
      expect(departures.isHeld(_id), isTrue);
      expect(heard, hasLength(2));
    });

    testWidgets('a leave accepted under a route pushed over the screen still '
        'holds, and departs', (tester) async {
      const form = 'The edit form';
      final reply = Completer<HouseholdMember>();
      when(() => remote.leave(any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(
        withDepartures(
          onEdit: (context, _) => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => const Scaffold(body: Text(form)),
            ),
          ),
        ),
      );
      await settleWith(tester, roster: [_owner, _coOwner]);

      await confirmPending(tester);
      await tester.tap(find.byKey(HouseholdSettingsScreen.editKey));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(form), findsOneWidget);

      reply.complete(_member('u-me'));
      await pumpPastLeft(tester);

      // The pop is the screen beneath's: it closes the form with the rest.
      expect(heard, [(true, false), (true, true)]);
      expect(find.text(form), findsOneWidget);
      expect(backs, 0);
    });

    testWidgets('a leave accepted after Back releases instead of holding', (
      tester,
    ) async {
      final reply = Completer<HouseholdMember>();
      when(() => remote.leave(any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(withDepartures());
      await settleWith(tester, roster: [_member('u-me'), _coOwner]);

      await confirmPending(tester);
      Navigator.of(tester.element(leaveRow())).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // The answer lands while the screen is on its way out.
      reply.complete(_member('u-me'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(HouseholdSettingsScreen), findsOneWidget);
      expect(departures.isHeld(_id), isFalse);
      expect(departures.hasDeparted(_id), isFalse);

      await tester.pumpAndSettle();

      // The user has gone already, so nothing is held for a pop.
      expect(heard, isEmpty);
      expect(inSnackBar('You left Sunday Crew.'), findsOneWidget);
      expect(find.text(_beneathCopy), findsOneWidget);
      expect(backs, 0);
    });

    testWidgets('Back between the yes and the cache write lets go of the hold '
        'as the screen goes', (tester) async {
      final write = Completer<void>();
      when(() => remote.leave(any())).thenAnswer((_) async => _member('u-me'));
      when(
        () => repository.removeCachedMember(any(), any()),
      ).thenAnswer((_) => write.future);
      await tester.pumpWidget(withDepartures());
      await settleWith(tester, roster: [_member('u-me'), _coOwner]);

      await confirmPending(tester);
      // Accepted, and the cache write is on its way.
      expect(heard, [(true, false)]);

      Navigator.of(tester.element(leaveRow())).pop();
      await tester.pumpAndSettle();

      // Gone without a departure: the screens beneath draw the cache again.
      expect(find.byType(HouseholdSettingsScreen), findsNothing);
      expect(heard, [(true, false), (false, false)]);

      write.complete();
      await tester.pumpAndSettle();

      // The late answer is still said, and departs nothing.
      expect(inSnackBar('You left Sunday Crew.'), findsOneWidget);
      expect(heard, [(true, false), (false, false)]);
      expect(backs, 0);
    });

    testWidgets('a refused leave holds nothing', (tester) async {
      when(
        () => remote.leave(any()),
      ).thenThrow(const HouseholdMemberRefusedException('no', statusCode: 400));
      await tester.pumpWidget(withDepartures());
      await settleWith(tester, roster: [_owner, _coOwner]);

      await confirmLeave(tester);

      expect(failure(), findsOneWidget);
      expect(heard, isEmpty);
      expect(backs, 0);
    });
  });

  group('focus when a failure leaves the Leave row disabled', () {
    Finder dismiss() => find.descendant(
      of: failure(),
      matching: find.widgetWithText(TextButton, 'Dismiss'),
    );

    void expectFocusOnDismiss(WidgetTester tester) {
      expect(
        focusedIn(dismiss()),
        isTrue,
        reason: 'primary focus: ${FocusManager.instance.primaryFocus}',
      );
      expect(
        tester.getSemantics(dismiss()),
        isSemantics(label: 'Dismiss', isButton: true, isFocused: true),
      );
    }

    testWidgets('offline by the time a transient failure lands, focus moves '
        'to Dismiss', (tester) async {
      final offline = ValueNotifier(false);
      addTearDown(offline.dispose);
      final reply = Completer<HouseholdMember>();
      when(() => remote.leave(any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(withLeave(offline: offline));
      await settleWith(tester, roster: [_member('u-me'), _coOwner]);

      await leaveFromKeyboard(tester);
      // The connection drops while the request is on its way. The busy row
      // stays enabled, so it keeps focus.
      offline.value = true;
      await tester.pump();
      expect(rowFocused(), isTrue);

      reply.completeError(const HouseholdMemberTransientException('down'));
      await tester.pumpAndSettle();

      // Idle and offline: disabled, which takes its focus node away.
      expect(leaveTile(tester).enabled, isFalse);
      expect(inRow(_onlineOnlyCopy), findsOneWidget);
      expect(
        inFailure("Couldn't reach the server. Try again."),
        findsOneWidget,
      );
      expectFocusOnDismiss(tester);
    });

    testWidgets('a roster without the co-owner while the leave is on its way '
        'keeps the row inert and focused, and the 400 then moves focus to '
        'Dismiss', (tester) async {
      final reply = Completer<HouseholdMember>();
      when(() => remote.leave(any())).thenAnswer((_) => reply.future);
      final amy = _member('u-3', displayName: 'Amy');
      await tester.pumpWidget(withLeave());
      await settleWith(tester, roster: [_owner, _coOwner, amy]);

      await leaveFromKeyboard(tester);
      // Zed leaves elsewhere, and the hydrate says so before the answer.
      members.add([_owner, amy]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      // Busy outranks the block: the row stays as it was, so it keeps focus.
      expect(leaveTile(tester).enabled, isTrue);
      expect(inRow(_leavingCopy), findsOneWidget);
      expect(inRow(_lastOwnerCopy), findsNothing);
      expect(
        tester.getSemantics(leaveRow()),
        isSemantics(
          label: _leavingCopy,
          hasEnabledState: true,
          isEnabled: false,
          hasTapAction: false,
          isFocused: true,
        ),
      );
      expect(rowFocused(), isTrue);

      reply.completeError(
        const HouseholdMemberRefusedException('no', statusCode: 400),
      );
      await tester.pumpAndSettle();

      expect(leaveTile(tester).enabled, isFalse);
      expect(inRow(_lastOwnerCopy), findsOneWidget);
      expect(
        inFailure(
          "You're the household's only owner. Make another member the owner "
          'first.',
        ),
        findsOneWidget,
      );
      expectFocusOnDismiss(tester);
    });

    testWidgets('a 400, then a roster without the co-owner, moves focus to '
        'Dismiss', (tester) async {
      when(
        () => remote.leave(any()),
      ).thenThrow(const HouseholdMemberRefusedException('no', statusCode: 400));
      final amy = _member('u-3', displayName: 'Amy');
      await tester.pumpWidget(withLeave());
      await settleWith(tester, roster: [_owner, _coOwner, amy]);

      await leaveFromKeyboard(tester);
      await tester.pumpAndSettle();
      // The cached roster still has Zed, so the row is still enabled.
      expect(
        inFailure(
          "You're the household's only owner. Make another member the owner "
          'first.',
        ),
        findsOneWidget,
      );
      expect(rowFocused(), isTrue);

      // The refresh the refusal started drops Zed, who left elsewhere.
      members.add([_owner, amy]);
      await tester.pumpAndSettle();

      expect(leaveTile(tester).enabled, isFalse);
      expect(inRow(_lastOwnerCopy), findsOneWidget);
      expectFocusOnDismiss(tester);
    });
  });

  group("focus when the failure banner's Dismiss is pressed (#742)", () {
    Finder dismiss() => find.descendant(
      of: failure(),
      matching: find.widgetWithText(TextButton, 'Dismiss'),
    );

    /// The Danger zone's heading, the last heading above the Leave row.
    Finder dangerHeading() => find.descendant(
      of: find.byKey(HouseholdSettingsScreen.dangerZoneKey),
      matching: find.text('Danger zone'),
    );

    FocusNode dangerFocus(WidgetTester tester) =>
        Focus.of(tester.element(dangerHeading()));

    bool onDangerHeading(WidgetTester tester) =>
        FocusManager.instance.primaryFocus == dangerFocus(tester);

    /// A transient failure with the connection up: the row stays enabled.
    /// Focus goes to the Danger zone's heading, then to Dismiss, so that the
    /// page's focus history doesn't point at the row. [sharing] is drawn
    /// above the Danger zone.
    Future<void> failOnlineThenFocusDismiss(
      WidgetTester tester, {
      Widget sharing = const Text('Sharing here'),
    }) async {
      when(
        () => remote.leave(any()),
      ).thenThrow(const HouseholdMemberTransientException('down'));
      await tester.pumpWidget(withLeave(sharingSection: (_, _) => sharing));
      await settleWith(tester, roster: [_member('u-me'), _coOwner]);
      await leaveFromKeyboard(tester);
      await tester.pumpAndSettle();
      expect(
        inFailure("Couldn't reach the server. Try again."),
        findsOneWidget,
      );
      expect(leaveTile(tester).enabled, isTrue);
      dangerFocus(tester).requestFocus();
      await tester.pump();
      tester.widget<TextButton>(dismiss()).focusNode!.requestFocus();
      await tester.pump();
      expect(focusedIn(dismiss()), isTrue);
    }

    /// A failure that lands with the connection down: the row turns
    /// disabled, and focus goes to Dismiss.
    Future<void> failOfflineWithFocusOnDismiss(WidgetTester tester) async {
      final offline = ValueNotifier(false);
      addTearDown(offline.dispose);
      final reply = Completer<HouseholdMember>();
      when(() => remote.leave(any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(withLeave(offline: offline));
      await settleWith(tester, roster: [_member('u-me'), _coOwner]);
      await leaveFromKeyboard(tester);
      offline.value = true;
      await tester.pump();
      reply.completeError(const HouseholdMemberTransientException('down'));
      await tester.pumpAndSettle();
      expect(leaveTile(tester).enabled, isFalse);
      expect(focusedIn(dismiss()), isTrue);
    }

    testWidgets('pressed from the keyboard with the row enabled, it hands '
        'focus to the row', (tester) async {
      await failOnlineThenFocusDismiss(tester);

      await press(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(failure(), findsNothing);
      expect(rowFocused(), isTrue);
      expect(
        tester.getSemantics(leaveRow()),
        isSemantics(
          label: _leaveCopy,
          hasEnabledState: true,
          isEnabled: true,
          hasTapAction: true,
          isButton: true,
          isFocused: true,
        ),
      );
    });

    testWidgets("the Danger zone heading is the Leave row's last heading: "
        'pressed from the keyboard with the row disabled, it hands focus '
        'there', (tester) async {
      await failOfflineWithFocusOnDismiss(tester);

      await press(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(failure(), findsNothing);
      expect(onDangerHeading(tester), isTrue);
      expect(
        tester.getSemantics(dangerHeading()),
        isSemantics(label: 'Danger zone', isHeader: true, isFocused: true),
      );
      // The same node is the level 2 heading, and it holds the focus (#1101).
      expect(
        headingNode(tester, 'Danger zone', level: 2).flagsCollection.isFocused,
        Tristate.isTrue,
      );
    });

    for (final (strategy, shown) in [
      (FocusHighlightStrategy.alwaysTraditional, true),
      (FocusHighlightStrategy.alwaysTouch, false),
    ]) {
      final does = shown ? 'is brought into view' : 'is left out of view';

      /// Presses the Dismiss by key with [target] out of view, above it or,
      /// with [below], under it, and expects focus on [target]. The view is
      /// [height] tall, short enough for the page to scroll [target] out.
      Future<void> pressWithTargetOutOfView(
        WidgetTester tester,
        Finder target, {
        required bool Function() focused,
        bool below = false,
        double height = 300,
      }) async {
        FocusManager.instance.highlightStrategy = strategy;
        addTearDown(
          () => FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic,
        );
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = Size(800, height);
        addTearDown(tester.view.reset);
        await tester.pumpAndSettle();
        final page = find.byType(Scrollable).first;
        final position = tester.state<ScrollableState>(page).position;
        final rect = tester.getRect(target);
        final view = tester.getRect(page);
        // Far enough under the view that it is still there once the banner
        // above it has gone.
        position.jumpTo(
          position.pixels +
              (below ? rect.top - view.bottom - 200 : rect.bottom - view.top),
        );
        await tester.pump();
        final before = position.pixels;
        expect(position.outOfRange, isFalse);
        expect(tester.getRect(target).overlaps(view), isFalse);

        await press(tester, LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        expect(failure(), findsNothing);
        expect(focused(), isTrue);
        if (shown) {
          final after = tester.getRect(target);
          expect(after.top, greaterThanOrEqualTo(view.top));
          expect(after.bottom, lessThanOrEqualTo(view.bottom));
        } else {
          expect(position.pixels, before);
          expect(tester.getRect(target).overlaps(view), isFalse);
        }
      }

      testWidgets('under ${strategy.name}, a row out of view $does', (
        tester,
      ) async {
        await failOnlineThenFocusDismiss(
          tester,
          sharing: const SizedBox(height: 600, child: Text('Sharing here')),
        );

        await pressWithTargetOutOfView(
          tester,
          leaveRow(),
          focused: rowFocused,
          below: true,
        );
      });

      testWidgets('under ${strategy.name}, a Danger zone heading out of view '
          '$does', (tester) async {
        await failOfflineWithFocusOnDismiss(tester);

        // The banner and the row are all the page has under the heading, so
        // the view is short enough for the row alone to keep it out of
        // sight once the banner has gone.
        await pressWithTargetOutOfView(
          tester,
          dangerHeading(),
          focused: () => onDangerHeading(tester),
          height: 150,
        );
      });
    }

    testWidgets('the Danger zone heading can take focus but is no Tab stop', (
      tester,
    ) async {
      await failOnlineThenFocusDismiss(
        tester,
        sharing: TextButton(onPressed: () {}, child: const Text('Sharing')),
      );
      final heading = dangerFocus(tester);
      expect(heading.canRequestFocus, isTrue);

      // From Your sharing's control, Tab goes past the Danger zone heading to
      // the Dismiss, then the row.
      Focus.of(tester.element(find.text('Sharing'))).requestFocus();
      await tester.pump();
      final visited = <FocusNode?>[];
      for (var i = 0; i < 2; i++) {
        await press(tester, LogicalKeyboardKey.tab);
        visited.add(FocusManager.instance.primaryFocus);
      }

      expect(visited, isNot(contains(heading)));
      expect(
        tester.widget<TextButton>(dismiss()).focusNode,
        same(visited.first),
      );
      expect(rowFocused(), isTrue);
    });

    testWidgets('pressed by a screen reader while focus is elsewhere, it '
        'moves nothing', (tester) async {
      await failOnlineThenFocusDismiss(tester);
      // Focus is on the Danger zone heading, not the Dismiss; a screen
      // reader's tap moves no keyboard focus.
      dangerFocus(tester).requestFocus();
      await tester.pump();
      final before = FocusManager.instance.primaryFocus;

      tester.semantics.tap(find.semantics.byLabel('Dismiss'));
      await tester.pumpAndSettle();

      expect(failure(), findsNothing);
      expect(FocusManager.instance.primaryFocus, same(before));
    });

    testWidgets('pressed by a screen reader while focus is on nothing, it '
        'hands none on', (tester) async {
      await failOnlineThenFocusDismiss(tester);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      final before = FocusManager.instance.primaryFocus;
      expect(before, isA<FocusScopeNode>());

      tester.semantics.tap(find.semantics.byLabel('Dismiss'));
      await tester.pumpAndSettle();

      expect(failure(), findsNothing);
      expect(FocusManager.instance.primaryFocus, same(before));
    });

    testWidgets('focus the user moves before the frame that takes the '
        'banner away stays where they put it', (tester) async {
      await failOnlineThenFocusDismiss(tester);

      tester.widget<TextButton>(dismiss()).onPressed!();
      final heading = dangerFocus(tester)..requestFocus();
      await tester.pumpAndSettle();

      expect(failure(), findsNothing);
      expect(heading.hasPrimaryFocus, isTrue);
    });

    testWidgets('a new failure that lands before the frame keeps the banner, '
        'and focus on its Dismiss', (tester) async {
      await failOnlineThenFocusDismiss(tester);

      // The press and a second request reach one build: the banner stays,
      // with the second failure.
      tester.widget<TextButton>(dismiss()).onPressed!();
      tester
          .element(leaveRow())
          .read<LeaveHouseholdBloc>()
          .add(const LeaveHouseholdRequested(_id));
      await tester.pumpAndSettle();

      expect(
        inFailure("Couldn't reach the server. Try again."),
        findsOneWidget,
      );
      expect(focusedIn(dismiss()), isTrue);
    });
  });

  group('accessibility audit', () {
    /// The screen in [theme]. [offline] holds the connection down through a
    /// notifier of the cell's own, which goes with it.
    Widget Function(ThemeData) screen({bool offline = false}) => (theme) {
      final notifier = offline ? ValueNotifier(true) : null;
      if (notifier != null) addTearDown(notifier.dispose);
      return withLeave(theme: theme, offline: notifier);
    };

    /// Brings the Leave row, which ends the page, on screen, and checks it got
    /// there: at 320dp × 2.0 it can sit below the fold.
    Future<void> toLeaveRow(WidgetTester tester) async {
      await tester.ensureVisible(leaveRow());
      await tester.pumpAndSettle();
      expect(leaveRow().hitTestable(), findsOneWidget);
    }

    auditScreen(
      'Leave disabled, the last owner',
      build: screen(),
      arrange: (tester) async {
        await settleWith(tester, roster: [_owner, _zed]);
        await toLeaveRow(tester);
        expect(leaveTile(tester).enabled, isFalse);
        expect(inRow(_lastOwnerCopy), findsOneWidget);
      },
    );

    auditScreen(
      'Leave disabled, the only member',
      build: screen(),
      arrange: (tester) async {
        await settleWith(tester, roster: [_owner]);
        await toLeaveRow(tester);
        expect(leaveTile(tester).enabled, isFalse);
        expect(inRow(_onlyMemberCopy), findsOneWidget);
      },
    );

    auditScreen(
      'Leave disabled, offline',
      build: screen(offline: true),
      arrange: (tester) async {
        await settleWith(tester, roster: [_member('u-me'), _coOwner]);
        await toLeaveRow(tester);
        expect(leaveTile(tester).enabled, isFalse);
        expect(inRow(_onlineOnlyCopy), findsOneWidget);
      },
    );

    auditScreen(
      'leave confirm',
      build: screen(),
      arrange: (tester) async {
        await settleWith(tester, roster: [_member('u-me'), _coOwner]);
        await openLeave(tester);
        expect(find.text('Leave Sunday Crew?'), findsOneWidget);
        expect(confirm().hitTestable(), findsOneWidget);
      },
    );

    // The leave never answers, so the row keeps spinning.
    auditScreen(
      'leaving',
      build: screen(),
      settle: false,
      arrange: (tester) async {
        when(() => remote.leave(any()))
            .thenAnswer((_) => Completer<HouseholdMember>().future);
        await settleWith(tester, roster: [_member('u-me'), _coOwner]);
        await confirmPending(tester);
        expect(inRow(_leavingCopy), findsOneWidget);
        expect(
          find.descendant(
            of: leaveRow(),
            matching: find.byType(CircularProgressIndicator),
          ),
          findsOneWidget,
        );
        expect(leaveRow().hitTestable(), findsOneWidget);
      },
    );

    auditScreen(
      'a refused leave',
      build: screen(),
      arrange: (tester) async {
        when(() => remote.leave(any())).thenThrow(
          const HouseholdMemberRefusedException('no', statusCode: 400),
        );
        await settleWith(tester, roster: [_owner, _coOwner]);
        await confirmLeave(tester);
        expect(failure(), findsOneWidget);
        expect(toneOf(tester), BgeBannerTone.warning);
        // At 320dp and twice the text, the banner and the row don't fit in
        // one view of the Danger zone's narrower column: each in turn, the
        // banner last, for the audit.
        await tester.ensureVisible(leaveRow());
        await tester.pumpAndSettle();
        expect(leaveRow().hitTestable(), findsOneWidget);
        await tester.ensureVisible(failure());
        await tester.pumpAndSettle();
        expect(
          find
              .descendant(of: failure(), matching: find.text('Dismiss'))
              .hitTestable(),
          findsOneWidget,
        );
      },
    );
  });
}
