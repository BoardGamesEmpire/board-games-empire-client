import 'dart:async';

import 'package:bge_test_support/session.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/fake_restorable_households.dart';

const _onlineOnlyCopy = "Available when you're online";

Household _live(String id) => Household(
  id: id,
  name: 'Household $id',
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

/// Two rows: Sunday Crew, restorable until Nov 8, 2026, and Board Night,
/// with no end date.
///
/// The deadline is local, as the screen shows it: a UTC noon is Nov 9 at
/// UTC+12 and later.
final List<RestorableHousehold> _rows = [
  restorable(
    'h_1',
    name: 'Sunday Crew',
    members: ['Ada', 'Bea'],
    until: DateTime(2026, 11, 8, 12),
  ),
  restorable('h_2', name: 'Board Night', members: ['Cy']),
];

void main() {
  late MockHouseholdRemote remote;
  late FakeSessionLease lease;
  late HouseholdRestorer restorer;
  late int refreshes;

  setUp(() {
    remote = MockHouseholdRemote();
    lease = FakeSessionLease();
    refreshes = 0;
    restorer = HouseholdRestorer(
      remote: remote,
      onChanged: () async => refreshes++,
      // The restorer's own guard is the restorer test's. Here the screen's
      // messenger is the one asked, so a test can end the session under it.
      sessionIsLive: () => true,
    );
  });

  void listing(List<RestorableHousehold> rows, {bool hasMore = false}) =>
      when(
        () => remote.fetchRestorableHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer(
        (invocation) async => restorablePage(
          rows,
          page: invocation.namedArguments[#page] as int,
          hasMore: hasMore,
        ),
      );

  void readFails(Object error) => when(
    () => remote.fetchRestorableHouseholds(
      page: any(named: 'page'),
      limit: any(named: 'limit'),
    ),
  ).thenThrow(error);

  Widget scoped(ValueListenable<bool>? offline, Widget? child) =>
      offline == null
      ? child!
      : ValueListenableBuilder<bool>(
          valueListenable: offline,
          child: child,
          builder: (context, isOffline, child) => BgeConnectivityScope(
            offline: isOffline,
            noticeShowing: isOffline,
            onlineOnlyReason: _onlineOnlyCopy,
            child: child!,
          ),
        );

  Widget harness({ValueListenable<bool>? offline, ThemeData? theme}) =>
      MaterialApp(
        theme: theme ?? BgeTheme.light(),
        builder: (context, child) => scoped(offline, child),
        localizationsDelegates: HouseholdLocalizations.localizationsDelegates,
        supportedLocales: HouseholdLocalizations.supportedLocales,
        home: RecentlyDeletedScreen(
          remote: remote,
          restorer: restorer,
          session: lease,
        ),
      );

  /// The screen pushed over a page, so a test can leave it.
  Widget pushedHarness() => MaterialApp(
    theme: BgeTheme.light(),
    localizationsDelegates: HouseholdLocalizations.localizationsDelegates,
    supportedLocales: HouseholdLocalizations.supportedLocales,
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => RecentlyDeletedScreen(
                  remote: remote,
                  restorer: restorer,
                  session: lease,
                ),
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  );

  Finder restore(String id) => find.byKey(RecentlyDeletedScreen.restoreKey(id));
  Finder row(String id) => find.byKey(RecentlyDeletedScreen.rowKey(id));
  final dismiss = find.widgetWithText(TextButton, 'Dismiss');
  Finder inOutcome(String text) => find.descendant(
    of: find.byKey(RecentlyDeletedScreen.outcomeKey),
    matching: find.text(text),
  );

  group('reading', () {
    testWidgets('each row is outlined and shows the name, the members and '
        'until when it can be restored, or that it has no end date', (
      tester,
    ) async {
      listing(_rows);
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();

      expect(find.byType(BgeOutlinedRow), findsNWidgets(2));
      expect(
        find.descendant(of: row('h_1'), matching: find.text('Sunday Crew')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: row('h_1'),
          matching: find.text('Members: Ada, Bea'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: row('h_1'),
          matching: find.text('Restorable until Nov 8, 2026'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row('h_2'), matching: find.text('No end date')),
        findsOneWidget,
      );
      verify(
        () => remote.fetchRestorableHouseholds(limit: 25),
      ).called(1);
    });

    testWidgets('a member with no name to show is an unnamed member', (
      tester,
    ) async {
      listing([
        RestorableHousehold(
          household: (
            household: _live('h_1').copyWith(name: 'Sunday Crew'),
            members: [
              restorableMember('h_1', 'u_1', name: 'Ada'),
              restorableMember('h_1', 'u_2'),
            ],
          ),
          restorableUntil: null,
        ),
      ]);
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();

      expect(find.text('Members: Ada, Unnamed member'), findsOneWidget);
    });

    testWidgets('the rows keep the order the server lists them in, newest '
        'first', (tester) async {
      listing(_rows);
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();

      expect(
        tester.getTopLeft(row('h_1')).dy,
        lessThan(tester.getTopLeft(row('h_2')).dy),
      );
    });

    testWidgets('offline when it opens, it says it needs the server, never '
        'that there is nothing to restore', (tester) async {
      readFails(noAnswer);
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();

      expect(find.byKey(RecentlyDeletedScreen.offlineKey), findsOneWidget);
      expect(
        find.text(
          'Recently deleted households need a connection to the server.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(RecentlyDeletedScreen.emptyKey), findsNothing);
    });

    testWidgets('offline, it reads the list again once the connection is '
        'back', (tester) async {
      final offline = ValueNotifier(true);
      addTearDown(offline.dispose);
      readFails(noAnswer);
      await tester.pumpWidget(harness(offline: offline));
      await tester.pumpAndSettle();
      expect(find.byKey(RecentlyDeletedScreen.offlineKey), findsOneWidget);

      listing(_rows);
      offline.value = false;
      await tester.pumpAndSettle();

      expect(find.byKey(RecentlyDeletedScreen.offlineKey), findsNothing);
      expect(row('h_1'), findsOneWidget);
    });

    testWidgets('the connection back while a read is on its way, a read that '
        'then gets no answer is tried again, once', (tester) async {
      final offline = ValueNotifier(true);
      addTearDown(offline.dispose);
      final read = Completer<PaginatedResult<RestorableHousehold>>();
      when(
        () => remote.fetchRestorableHouseholds(limit: 25),
      ).thenAnswer((_) => read.future);
      await tester.pumpWidget(harness(offline: offline));
      await tester.pump();
      expect(find.byKey(RecentlyDeletedScreen.loadingKey), findsOneWidget);

      offline.value = false;
      await tester.pump();
      read.completeError(noAnswer);
      // The read again gets no answer either: offline, and not tried again.
      readFails(noAnswer);
      await tester.pumpAndSettle();

      // The read, and the one read again.
      verify(
        () => remote.fetchRestorableHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).called(2);
      expect(find.byKey(RecentlyDeletedScreen.offlineKey), findsOneWidget);
      verifyNoMoreInteractions(remote);
    });

    testWidgets('the connection back while a read is on its way, a read that '
        'then gets no answer is tried again and shows the list', (
      tester,
    ) async {
      final offline = ValueNotifier(true);
      addTearDown(offline.dispose);
      final read = Completer<PaginatedResult<RestorableHousehold>>();
      when(
        () => remote.fetchRestorableHouseholds(limit: 25),
      ).thenAnswer((_) => read.future);
      await tester.pumpWidget(harness(offline: offline));
      await tester.pump();

      offline.value = false;
      await tester.pump();
      listing(_rows);
      read.completeError(noAnswer);
      await tester.pumpAndSettle();

      expect(find.byKey(RecentlyDeletedScreen.offlineKey), findsNothing);
      expect(row('h_1'), findsOneWidget);
    });

    testWidgets('Try again reads the list again', (tester) async {
      readFails(noAnswer);
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();

      listing(_rows);
      await tester.tap(find.widgetWithText(FilledButton, 'Try again'));
      await tester.pumpAndSettle();

      expect(row('h_1'), findsOneWidget);
    });

    testWidgets('online with nothing listed, it says there is nothing to '
        'restore', (tester) async {
      listing(const []);
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();

      expect(find.byKey(RecentlyDeletedScreen.emptyKey), findsOneWidget);
      expect(find.text('Nothing to restore.'), findsOneWidget);
      expect(find.byKey(RecentlyDeletedScreen.offlineKey), findsNothing);
    });

    testWidgets('a read the server refused has failed, with a retry', (
      tester,
    ) async {
      readFails(serverError);
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();

      expect(find.byKey(RecentlyDeletedScreen.errorKey), findsOneWidget);
      expect(find.byKey(RecentlyDeletedScreen.offlineKey), findsNothing);
    });

    testWidgets('Show more reads the next page, and the list counts the rows '
        'loaded', (tester) async {
      final handle = tester.ensureSemantics();
      when(
        () => remote.fetchRestorableHouseholds(limit: 25),
      ).thenAnswer(
        (_) async => restorablePage([
          for (var i = 0; i < 25; i++) restorable('h_$i'),
        ], hasMore: true),
      );
      when(
        () => remote.fetchRestorableHouseholds(page: 2, limit: 25),
      ).thenAnswer(
        (_) async => restorablePage([restorable('h_25')], page: 2),
      );
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();
      expect(scrollChildCountOnScrollingNode(tester), 25);

      await scrollListToEnd(
        tester,
        find.byKey(RecentlyDeletedScreen.showMoreKey),
      );
      await tester.tap(find.byKey(RecentlyDeletedScreen.showMoreKey));
      await tester.pumpAndSettle();

      verify(
        () => remote.fetchRestorableHouseholds(page: 2, limit: 25),
      ).called(1);
      expect(find.byKey(RecentlyDeletedScreen.showMoreKey), findsNothing);
      expect(scrollChildCountOnScrollingNode(tester), 26);
      handle.dispose();
    });

    testWidgets('a Show more that failed says so above it and keeps the rows, '
        'and Show more tries again', (tester) async {
      final handle = tester.ensureSemantics();
      when(
        () => remote.fetchRestorableHouseholds(limit: 25),
      ).thenAnswer(
        (_) async => restorablePage([
          for (var i = 0; i < 25; i++) restorable('h_$i'),
        ], hasMore: true),
      );
      when(
        () => remote.fetchRestorableHouseholds(page: 2, limit: 25),
      ).thenThrow(serverError);
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();
      final more = find.byKey(RecentlyDeletedScreen.showMoreKey);
      final failed = find.byKey(RecentlyDeletedScreen.moreFailedKey);
      await scrollListToEnd(tester, more);

      await tabToButton(tester, more);
      await pressKeyAndPump(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      verify(
        () => remote.fetchRestorableHouseholds(page: 2, limit: 25),
      ).called(1);
      expect(row('h_24'), findsOneWidget);
      expect(
        find.descendant(
          of: failed,
          matching: find.text(
            "Couldn't load more recently deleted households. Choose Show "
            'more to try again.',
          ),
        ),
        findsOneWidget,
      );
      // Above the button, which keeps focus to try again.
      expect(
        tester.getRect(failed).bottom,
        lessThanOrEqualTo(tester.getRect(more).top),
      );
      expect(focusIsWithin(more), isTrue);
      expect(
        tester.getSemantics(
          find.descendant(of: failed, matching: find.byType(Text)),
        ),
        isSemantics(isLiveRegion: true),
      );

      when(
        () => remote.fetchRestorableHouseholds(page: 2, limit: 25),
      ).thenAnswer((_) async => restorablePage([restorable('h_25')], page: 2));
      await pressKeyAndPump(tester, LogicalKeyboardKey.enter);
      await pumpFocusHandOff(tester);
      await tester.pumpAndSettle();

      expect(failed, findsNothing);
      expect(row('h_25'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('Show more keeps focus while its page loads, says so, and '
        'once it goes hands focus to the first row that page brought', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final page2 = Completer<PaginatedResult<RestorableHousehold>>();
      when(
        () => remote.fetchRestorableHouseholds(limit: 25),
      ).thenAnswer(
        (_) async => restorablePage([
          for (var i = 0; i < 25; i++) restorable('h_$i'),
        ], hasMore: true),
      );
      when(
        () => remote.fetchRestorableHouseholds(page: 2, limit: 25),
      ).thenAnswer((_) => page2.future);
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();
      final more = find.byKey(RecentlyDeletedScreen.showMoreKey);
      await scrollListToEnd(tester, more);

      await tabToButton(tester, more);
      await pressKeyAndPump(tester, LogicalKeyboardKey.enter);
      await tester.pump();

      expect(focusIsWithin(more), isTrue);
      expect(
        tester.getSemantics(more),
        isSemantics(
          label: 'Loading more recently deleted households…',
          isButton: true,
          isEnabled: false,
          hasTapAction: false,
          isFocused: true,
        ),
      );

      page2.complete(restorablePage([restorable('h_25')], page: 2));
      await pumpFocusHandOff(tester);
      await tester.pumpAndSettle();

      expect(more, findsNothing);
      expect(focusIsWithin(restore('h_25')), isTrue);
      handle.dispose();
    });
  });

  group('restoring', () {
    late Completer<Household> answer;

    Future<void> opened(WidgetTester tester) async {
      answer = Completer<Household>();
      listing(_rows);
      when(
        () => remote.restoreHousehold('h_1'),
      ).thenAnswer((_) => answer.future);
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();
    }

    testWidgets('Restore is inert while it runs, says so, keeps focus, and a '
        'second press sends nothing', (tester) async {
      final handle = tester.ensureSemantics();
      await opened(tester);
      await tabToButton(tester, restore('h_1'));
      await pressKeyAndPump(tester, LogicalKeyboardKey.enter);
      await tester.pump();

      expect(focusIsWithin(restore('h_1')), isTrue);
      expect(
        tester.getSemantics(restore('h_1')),
        isSemantics(
          label: 'Restoring Sunday Crew…',
          isButton: true,
          isEnabled: false,
          hasTapAction: false,
          isFocused: true,
        ),
      );

      await pressKeyAndPump(tester, LogicalKeyboardKey.enter);
      await tester.pump();
      verify(() => remote.restoreHousehold('h_1')).called(1);
      expect(focusIsWithin(restore('h_1')), isTrue);

      answer.complete(_live('h_1'));
      await tester.pumpAndSettle();
      handle.dispose();
    });

    testWidgets('a restored household leaves the list, the footer says it is '
        'back, and the household list is read again', (tester) async {
      await opened(tester);
      await tester.tap(restore('h_1'));
      answer.complete(_live('h_1'));
      await tester.pumpAndSettle();

      expect(row('h_1'), findsNothing);
      expect(row('h_2'), findsOneWidget);
      expect(inOutcome('Sunday Crew is back.'), findsOneWidget);
      expect(refreshes, 1);
      // Said on the page that stays, not in a snack bar.
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a household already live reads as restored', (tester) async {
      await opened(tester);
      await tester.tap(restore('h_1'));
      answer.completeError(
        const HouseholdAlreadyLiveException('live', statusCode: 409),
      );
      await tester.pumpAndSettle();

      expect(row('h_1'), findsNothing);
      expect(inOutcome('Sunday Crew is back.'), findsOneWidget);
    });

    testWidgets('one that can no longer be restored leaves the list and says '
        'so', (tester) async {
      await opened(tester);
      await tester.tap(restore('h_1'));
      answer.completeError(
        const HouseholdNotFoundException('gone', statusCode: 404),
      );
      await tester.pumpAndSettle();

      expect(row('h_1'), findsNothing);
      expect(
        inOutcome("Sunday Crew can't be restored any more."),
        findsOneWidget,
      );
    });

    for (final (error, message) in [
      (
        noAnswer,
        "Restoring needs a connection. Try again once you're online.",
      ),
      (serverError, "Couldn't restore Sunday Crew."),
    ]) {
      testWidgets('"$message" keeps the row, and Restore its focus', (
        tester,
      ) async {
        await opened(tester);
        await tabToButton(tester, restore('h_1'));
        await pressKeyAndPump(tester, LogicalKeyboardKey.enter);
        answer.completeError(error);
        await pumpFocusHandOff(tester);
        await tester.pumpAndSettle();

        expect(row('h_1'), findsOneWidget);
        expect(inOutcome(message), findsOneWidget);
        expect(focusIsWithin(restore('h_1')), isTrue);
      });
    }

    testWidgets('an answer that lands after a read failed is said in the '
        'footer, over the failed read', (tester) async {
      final second = Completer<Household>();
      when(
        () => remote.fetchRestorableHouseholds(limit: 25),
      ).thenAnswer((_) async => restorablePage(_rows, hasMore: true));
      when(
        () => remote.fetchRestorableHouseholds(page: 2, limit: 25),
      ).thenAnswer(
        (_) => Completer<PaginatedResult<RestorableHousehold>>().future,
      );
      answer = Completer<Household>();
      when(
        () => remote.restoreHousehold('h_1'),
      ).thenAnswer((_) => answer.future);
      when(
        () => remote.restoreHousehold('h_2'),
      ).thenAnswer((_) => second.future);
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();

      // Both restoring, and a More asked for meanwhile: h_1's answer then
      // has the list read again, and that read fails.
      await tester.tap(restore('h_2'));
      await tester.tap(restore('h_1'));
      await tester.tap(find.byKey(RecentlyDeletedScreen.showMoreKey));
      await tester.pump();
      readFails(serverError);
      answer.complete(_live('h_1'));
      await tester.pumpAndSettle();

      expect(find.byKey(RecentlyDeletedScreen.errorKey), findsOneWidget);
      expect(inOutcome('Sunday Crew is back.'), findsOneWidget);

      second.completeError(serverError);
      await tester.pumpAndSettle();

      expect(find.byKey(RecentlyDeletedScreen.errorKey), findsOneWidget);
      expect(inOutcome("Couldn't restore Board Night."), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);

      await tester.tap(dismiss);
      await tester.pumpAndSettle();
      expect(find.byKey(RecentlyDeletedScreen.outcomeKey), findsNothing);
    });

    testWidgets('a Restore whose row goes hands focus to the Dismiss, and a '
        'second Enter restores nothing', (tester) async {
      await opened(tester);
      when(
        () => remote.restoreHousehold('h_2'),
      ).thenAnswer((_) async => _live('h_2'));
      await tabToButton(tester, restore('h_1'));
      await pressKeyAndPump(tester, LogicalKeyboardKey.enter);
      answer.complete(_live('h_1'));
      await pumpFocusHandOff(tester);

      expect(focusNodeOfButton(tester, dismiss).hasPrimaryFocus, isTrue);
      await pressKeyAndPump(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      verifyNever(() => remote.restoreHousehold('h_2'));
    });

    testWidgets("the outcome's Dismiss hands focus to the heading", (
      tester,
    ) async {
      await opened(tester);
      await tabToButton(tester, restore('h_1'));
      await pressKeyAndPump(tester, LogicalKeyboardKey.enter);
      answer.complete(_live('h_1'));
      await pumpFocusHandOff(tester);
      expect(
        focusNodeOfButton(tester, dismiss).hasPrimaryFocus,
        isTrue,
        reason: 'precondition',
      );

      await pressKeyAndPump(tester, LogicalKeyboardKey.enter);
      await pumpFocusHandOff(tester);

      expect(dismiss, findsNothing);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'RecentlyDeletedScreen.heading',
      );
    });

    testWidgets('a user who has gone on stays where they are', (tester) async {
      await opened(tester);
      await tabToButton(tester, restore('h_1'));
      await pressKeyAndPump(tester, LogicalKeyboardKey.enter);
      await tabToButton(tester, restore('h_2'));
      answer.complete(_live('h_1'));
      await pumpFocusHandOff(tester);

      expect(dismiss, findsOneWidget);
      expect(focusNodeOfButton(tester, restore('h_2')).hasPrimaryFocus, isTrue);
    });

    testWidgets('offline, Restore is disabled and says why', (tester) async {
      final handle = tester.ensureSemantics();
      final offline = ValueNotifier(true);
      addTearDown(offline.dispose);
      listing(_rows);
      await tester.pumpWidget(harness(offline: offline));
      await tester.pumpAndSettle();

      expect(tester.widget<TextButton>(restore('h_1')).onPressed, isNull);
      expect(
        tester.getSemantics(restore('h_1')),
        isSemantics(
          label: 'Restore Sunday Crew',
          hint: _onlineOnlyCopy,
          isEnabled: false,
          hasTapAction: false,
        ),
      );

      offline.value = false;
      await tester.pumpAndSettle();
      expect(tester.widget<TextButton>(restore('h_1')).onPressed, isNotNull);
      handle.dispose();
    });
  });

  group('a restore the user walks away from (#464)', () {
    late Completer<Household> answer;

    Future<void> restoreThenLeave(
      WidgetTester tester, {
      bool settle = true,
    }) async {
      answer = Completer<Household>();
      listing(_rows);
      when(
        () => remote.restoreHousehold('h_1'),
      ).thenAnswer((_) => answer.future);
      await tester.pumpWidget(pushedHarness());
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(restore('h_1'));
      await tester.pump();
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      if (settle) {
        await tester.pumpAndSettle();
        expect(find.byType(RecentlyDeletedScreen), findsNothing);
      } else {
        await tester.pump();
        expect(find.byType(RecentlyDeletedScreen), findsOneWidget);
      }
    }

    testWidgets('its answer is said in a snack bar over the page the user '
        'went to', (tester) async {
      await restoreThenLeave(tester);

      answer.complete(_live('h_1'));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text('Sunday Crew is back.'),
        ),
        findsOneWidget,
      );
      expect(refreshes, 1);
    });

    testWidgets('an answer that lands while the page is on its way out is '
        'said once, over the page beneath', (tester) async {
      await restoreThenLeave(tester, settle: false);

      answer.completeError(
        const HouseholdNotFoundException('gone', statusCode: 404),
      );
      await tester.pumpAndSettle();

      expect(find.byType(RecentlyDeletedScreen), findsNothing);
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text("Sunday Crew can't be restored any more."),
        ),
        findsOneWidget,
      );
    });

    testWidgets('nothing is said once the session has ended', (tester) async {
      await restoreThenLeave(tester);

      lease.isLive = false;
      answer.complete(_live('h_1'));
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('accessibility audit', () {
    // RecentlyDeletedScreen, in each state it shows.
    Widget Function(ThemeData) screenWith(
      void Function() seed, {
      ValueListenable<bool>? offline,
    }) => (theme) {
      seed();
      return harness(offline: offline, theme: theme);
    };

    final ready = screenWith(() => listing(_rows));

    auditScreen(
      'ready',
      build: ready,
      arrange: (tester) async {
        await tester.pumpAndSettle();
        expect(row('h_1'), findsOneWidget);
      },
    );

    auditScreen(
      'ready, scrolled to the end',
      build: ready,
      arrange: (tester) async {
        await tester.pumpAndSettle();
        await scrollPageToEnd(tester);
      },
    );

    auditScreen(
      'offline, with rows',
      build: (theme) {
        final offline = ValueNotifier(true);
        addTearDown(offline.dispose);
        return screenWith(() => listing(_rows), offline: offline)(theme);
      },
      arrange: (tester) async {
        await tester.pumpAndSettle();
        expect(find.text(_onlineOnlyCopy), findsWidgets);
      },
    );

    auditScreen(
      'offline when it opened',
      build: screenWith(() => readFails(noAnswer)),
      arrange: (tester) async {
        await tester.pumpAndSettle();
        expect(find.byKey(RecentlyDeletedScreen.offlineKey), findsOneWidget);
      },
    );

    auditScreen(
      'failed',
      build: screenWith(() => readFails(serverError)),
      arrange: (tester) async {
        await tester.pumpAndSettle();
        expect(find.byKey(RecentlyDeletedScreen.errorKey), findsOneWidget);
      },
    );

    auditScreen(
      'empty',
      build: screenWith(() => listing(const [])),
      arrange: (tester) async {
        await tester.pumpAndSettle();
        expect(find.byKey(RecentlyDeletedScreen.emptyKey), findsOneWidget);
      },
    );

    auditScreen(
      'more to load',
      build: screenWith(
        () => listing([
          for (var i = 0; i < 25; i++) restorable('h_$i'),
        ], hasMore: true),
      ),
      arrange: (tester) async {
        await tester.pumpAndSettle();
        await scrollListToEnd(
          tester,
          find.byKey(RecentlyDeletedScreen.showMoreKey),
        );
      },
    );

    auditScreen(
      'more failed',
      build: screenWith(() {
        when(
          () => remote.fetchRestorableHouseholds(limit: 25),
        ).thenAnswer(
          (_) async => restorablePage([
            for (var i = 0; i < 25; i++) restorable('h_$i'),
          ], hasMore: true),
        );
        when(
          () => remote.fetchRestorableHouseholds(page: 2, limit: 25),
        ).thenThrow(serverError);
      }),
      arrange: (tester) async {
        await tester.pumpAndSettle();
        final more = find.byKey(RecentlyDeletedScreen.showMoreKey);
        await scrollListToEnd(tester, more);
        await tester.tap(more);
        await tester.pumpAndSettle();
        expect(
          find.byKey(RecentlyDeletedScreen.moreFailedKey),
          findsOneWidget,
        );
      },
    );

    auditScreen(
      'a restore on its way',
      build: screenWith(() {
        listing(_rows);
        when(
          () => remote.restoreHousehold('h_1'),
        ).thenAnswer((_) => Completer<Household>().future);
      }),
      // The busy Restore's spinner never settles.
      settle: false,
      arrange: (tester) async {
        await tester.pump();
        await tester.pump();
        await tester.tap(restore('h_1'));
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
      },
    );

    auditScreen(
      'an outcome in the footer',
      build: screenWith(() {
        listing(_rows);
        when(
          () => remote.restoreHousehold('h_1'),
        ).thenAnswer((_) async => throw serverError);
      }),
      arrange: (tester) async {
        await tester.pumpAndSettle();
        await tester.tap(restore('h_1'));
        await tester.pumpAndSettle();
        expect(find.byKey(RecentlyDeletedScreen.outcomeKey), findsOneWidget);
      },
    );
  });
}
