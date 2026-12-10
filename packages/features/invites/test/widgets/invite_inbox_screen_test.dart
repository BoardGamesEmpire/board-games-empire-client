import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:bge_test_support/widgets.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invites/invites.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/fake_party_invite_remote.dart';

const _onlineOnlyCopy = "Available when you're online";

PartyInvite _received(
  String id, {
  HouseholdInviteStatus status = HouseholdInviteStatus.pending,
}) => householdInvite(id, status: status);

void main() {
  late FakePartyInviteRemote remote;
  late List<String> opened;
  late List<String> openedEvents;

  setUp(() {
    remote = FakePartyInviteRemote();
    opened = [];
    openedEvents = [];
  });

  /// [textScaler], when given, overrides the scale the view gives the app.
  Widget harness({
    void Function(BuildContext context)? onOpenSent,
    void Function(BuildContext context, String householdId)? onOpenHousehold,
    TextScaler? textScaler,
    ValueListenable<bool>? offline,
    ThemeData? theme,
  }) => MaterialApp(
    theme: theme ?? BgeTheme.light(),
    localizationsDelegates: InvitesLocalizations.localizationsDelegates,
    supportedLocales: InvitesLocalizations.supportedLocales,
    builder: (context, child) {
      final app = textScaler == null
          ? child!
          : MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: textScaler),
              child: child!,
            );
      if (offline == null) return app;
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
    home: InviteInboxScreen(
      remote: remote,
      onAccepted: (_) async {},
      onOpenHousehold:
          onOpenHousehold ?? (_, householdId) => opened.add(householdId),
      onOpenEvent: (_, eventId) => openedEvents.add(eventId),
      onOpenSent: onOpenSent,
    ),
  );

  group('focus on an answer as it lands (#741)', () {
    final dismiss = find.widgetWithText(TextButton, 'Dismiss');

    Finder accept(String id) => find.byKey(InviteInboxScreen.acceptKey(id));
    Finder decline(String id) => find.byKey(InviteInboxScreen.declineKey(id));

    /// Three pending invites, all answered with success.
    Future<void> load(WidgetTester tester) async {
      remote
        ..onFetchInbox = ((_, _) async => pageOf([
          for (final id in const ['i_1', 'i_2', 'i_3']) _received(id),
        ]))
        ..onAccept = ((id) async => acceptanceOf(_received(id)))
        ..onDecline = (id) async =>
            _received(id, status: HouseholdInviteStatus.declined);
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();
    }

    for (final backwards in const [false, true]) {
      testWidgets('hands it from Accept to the Dismiss, and that to the '
          'heading, with no other invite answered'
          '${backwards ? ', by Shift+Tab' : ''}', (tester) async {
        await load(tester);
        await tabToButton(tester, accept(backwards ? 'i_3' : 'i_1'));
        await tabToButton(tester, accept('i_2'), backwards: backwards);
        await pressKeyAndPump(tester, LogicalKeyboardKey.enter);
        await pumpFocusHandOff(tester);
        expect(focusNodeOfButton(tester, dismiss).hasPrimaryFocus, isTrue);

        await pressKeyAndPump(tester, LogicalKeyboardKey.enter);
        await pumpFocusHandOff(tester);
        expect(dismiss, findsNothing);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'InviteInboxScreen.heading',
        );

        await pressKeyAndPump(tester, LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(
          remote.calls.where((call) => !call.startsWith('fetch')),
          ['accept(i_2)'],
        );
      });
    }

    testWidgets('hands it from Decline, answered in its dialog, to no other '
        "invite's button", (tester) async {
      await load(tester);
      await tabToButton(tester, accept('i_2'));
      await tabToButton(tester, decline('i_2'));
      await pressKeyAndPump(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await tabToButton(
        tester,
        find.byKey(InviteInboxScreen.declineConfirmKey),
      );
      await pressKeyAndPump(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(focusNodeOfButton(tester, dismiss).hasPrimaryFocus, isTrue);

      await pressKeyAndPump(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(
        remote.calls.where((call) => !call.startsWith('fetch')),
        ['decline(i_2)'],
      );
    });
  });

  testWidgets('every row is outlined (#647)', (tester) async {
    remote.listing([
      _received('i_1'),
      eventInvite('i_2'),
      unknownInvite('i_3'),
    ]);

    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    expect(find.byType(BgeOutlinedRow), findsNWidgets(3));
  });

  testWidgets("a row's buttons lie inside its outline (#647)", (tester) async {
    remote.listing([_received('i_1')]);

    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    final outline = tester.getRect(
      find
          .descendant(
            of: find.byType(BgeOutlinedRow),
            matching: find.byType(DecoratedBox),
          )
          .first,
    );
    for (final key in [
      InviteInboxScreen.acceptKey('i_1'),
      InviteInboxScreen.declineKey('i_1'),
    ]) {
      final button = tester.getRect(find.byKey(key));
      expect(outline.contains(button.topLeft), isTrue);
      expect(outline.contains(button.bottomRight), isTrue);
    }
  });

  testWidgets('a row names the household and who sent it', (tester) async {
    remote.listing([_received('i_1')]);

    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    expect(find.text('Sunday Crew'), findsOneWidget);
    expect(find.text('Invited by u_other'), findsOneWidget);
    expect(find.text('Household member'), findsOneWidget);
    expect(find.text('Expires Oct 26, 2026'), findsOneWidget);
  });

  testWidgets('an event row names the event, the inviter and the event role', (
    tester,
  ) async {
    remote.listing([eventInvite('i_1')]);

    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    expect(find.text('Game night'), findsOneWidget);
    expect(find.text('Invited by u_other'), findsOneWidget);
    expect(find.text('Event participant'), findsOneWidget);
    expect(find.text('Expires Oct 26, 2026'), findsOneWidget);
    expect(find.byKey(InviteInboxScreen.acceptKey('i_1')), findsOneWidget);
    expect(find.byKey(InviteInboxScreen.declineKey('i_1')), findsOneWidget);
  });

  testWidgets('a row that does not name what it is to says what kind it is', (
    tester,
  ) async {
    remote.listing([
      partyInvite('i_1', context: const HouseholdInviteContext()),
      partyInvite('i_2', context: const EventInviteContext(eventId: 'e2')),
    ]);

    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    expect(find.text('A household'), findsOneWidget);
    expect(find.text('An event'), findsOneWidget);
  });

  testWidgets('an unknown-type row offers Decline and no Accept', (
    tester,
  ) async {
    remote
      ..listing([_received('i_1'), unknownInvite('i_x'), eventInvite('i_2')])
      ..onDecline = (id) async => unknownInvite(id);

    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    // It shows, and so do the rows around it.
    expect(find.text("An invite this app can't open"), findsOneWidget);
    expect(find.text('Sunday Crew'), findsOneWidget);
    expect(find.text('Game night'), findsOneWidget);
    expect(find.byKey(InviteInboxScreen.acceptKey('i_x')), findsNothing);
    expect(find.byKey(InviteInboxScreen.declineKey('i_x')), findsOneWidget);

    await tester.tap(find.byKey(InviteInboxScreen.declineKey('i_x')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(InviteInboxScreen.declineConfirmKey));
    await tester.pumpAndSettle();

    expect(remote.calls.last, 'decline(i_x)');
    expect(find.text('Invite declined.'), findsOneWidget);
  });

  testWidgets('online, the buttons sit in the same padding as before the '
      'offline note', (tester) async {
    remote.listing([_received('i_1')]);
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    final wrap = find.byType(Wrap);
    final padding = find
        .ancestor(of: wrap, matching: find.byType(Padding))
        .first;
    // Only the 8dp bottom inset, no gap for a note.
    expect(tester.getSize(padding).height - tester.getSize(wrap).height, 8.0);
  });

  testWidgets('Accept and Decline are disabled offline and say why', (
    tester,
  ) async {
    final offline = ValueNotifier(true);
    addTearDown(offline.dispose);
    remote.listing([_received('i_1')]);
    await tester.pumpWidget(harness(offline: offline));
    await tester.pumpAndSettle();

    final accept = find.byKey(InviteInboxScreen.acceptKey('i_1'));
    final decline = find.byKey(InviteInboxScreen.declineKey('i_1'));
    for (final (button, label) in [(accept, 'Accept'), (decline, 'Decline')]) {
      expect(tester.widget<ButtonStyleButton>(button).onPressed, isNull);
      expect(
        tester.getSemantics(button),
        matchesSemantics(
          label: label,
          hint: _onlineOnlyCopy,
          isButton: true,
          hasEnabledState: true,
        ),
      );
    }
    // Once under the pair, not once a button.
    expect(find.text(_onlineOnlyCopy), findsOneWidget);

    offline.value = false;
    await tester.pumpAndSettle();

    expect(find.text(_onlineOnlyCopy), findsNothing);
    expect(tester.widget<ButtonStyleButton>(accept).onPressed, isNotNull);
    expect(tester.widget<ButtonStyleButton>(decline).onPressed, isNotNull);
  });

  testWidgets('Accept joins, then offers to open the household', (
    tester,
  ) async {
    remote
      ..listing([_received('i_1')])
      ..onAccept = (id) async => acceptanceOf(_received(id));
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(InviteInboxScreen.acceptKey('i_1')));
    await tester.pumpAndSettle();

    expect(remote.calls.last, 'accept(i_1)');
    expect(find.text('You joined Sunday Crew.'), findsOneWidget);
    expect(find.byKey(InviteInboxScreen.openEventKey), findsNothing);

    await tester.tap(find.byKey(InviteInboxScreen.openHouseholdKey));
    expect(opened, ['hh_9']);
    expect(openedEvents, isEmpty);
  });

  testWidgets('a household screen opened from here that leaves by itself '
      'hands focus to the heading, not back to Open household (#743)', (
    tester,
  ) async {
    // As the household's screen does once the user has left or deleted the
    // household: the banner's button would open it again.
    const household = 'The household screen';
    final semantics = tester.ensureSemantics();
    // Disposed in a finally, not a teardown: flutter_test checks for
    // live handles before teardowns run.
    try {
      remote
        ..listing([_received('i_1')])
        ..onAccept = (id) async => acceptanceOf(_received(id));
      await tester.pumpWidget(
        harness(
          onOpenHousehold: (context, _) => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text(household)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final open = find.byKey(InviteInboxScreen.openHouseholdKey);
      await tabToButton(tester, find.byKey(InviteInboxScreen.acceptKey('i_1')));
      await pressKeyAndSettle(tester, LogicalKeyboardKey.enter);
      await tabToButton(tester, open);
      await pressKeyAndSettle(tester, LogicalKeyboardKey.enter);
      expect(find.text(household), findsOneWidget);

      final screen = tester.element(find.text(household));
      handFocusToHeadingBeneath(screen, pop: () => Navigator.of(screen).pop());
      await tester.pumpAndSettle();

      expect(find.text(household), findsNothing);
      expect(open, findsOneWidget);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'InviteInboxScreen.heading',
      );
      expect(
        headingNode(tester, 'Invites', level: 1).flagsCollection.isFocused,
        Tristate.isTrue,
      );
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('the outcome after accepting an event invite offers Open event, '
      'which calls onOpenEvent with its id', (tester) async {
    remote
      ..listing([eventInvite('i_1')])
      ..onAccept = (id) async => acceptanceOf(eventInvite(id));
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(InviteInboxScreen.acceptKey('i_1')));
    await tester.pumpAndSettle();

    expect(remote.calls.last, 'accept(i_1)');
    expect(find.text("You're attending Game night."), findsOneWidget);
    expect(find.byKey(InviteInboxScreen.openHouseholdKey), findsNothing);

    await tester.tap(find.byKey(InviteInboxScreen.openEventKey));
    expect(openedEvents, ['e1']);
    expect(opened, isEmpty);
  });

  testWidgets('an event invite whose event is gone says so, and opens '
      'nothing', (tester) async {
    var reads = 0;
    remote
      ..onFetchInbox = ((_, _) async =>
          pageOf([if (++reads == 1) eventInvite('i_1'), _received('i_2')]))
      ..onAccept = (_) async => throw refused(404);
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(InviteInboxScreen.acceptKey('i_1')));
    await tester.pumpAndSettle();

    expect(
      find.text('This invite or its event no longer exists.'),
      findsOneWidget,
    );
    expect(find.byKey(InviteInboxScreen.openEventKey), findsNothing);
    expect(find.text('Game night'), findsNothing, reason: 'read again');
    expect(find.text('Sunday Crew'), findsOneWidget);
    expect(openedEvents, isEmpty);
  });

  testWidgets("the joined outcome's two actions lay out at 320dp and 200% "
      '(#452)', (tester) async {
    // The outcome's action is two buttons, the widest action any banner
    // carries. At 200% on this window both together are wider than the
    // banner, so their right edges are what show whether they wrap inside
    // it or run off the window.
    const width = 320.0;
    remote
      ..listing([_received('i_1')])
      ..onAccept = (id) async => acceptanceOf(_received(id));
    useViewSize(tester, const Size(width, 800));
    await tester.pumpWidget(
      harness(textScaler: const TextScaler.linear(BgeTextScale.maxScaleFactor)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(InviteInboxScreen.acceptKey('i_1')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('You joined Sunday Crew.'), findsOneWidget);
    final dismiss = find.descendant(
      of: find.byKey(InviteInboxScreen.outcomeKey),
      matching: find.widgetWithText(TextButton, 'Dismiss'),
    );
    expect(dismiss, findsOneWidget);
    final open = find.byKey(InviteInboxScreen.openHouseholdKey);
    for (final button in [open, dismiss]) {
      expect(tester.getRect(button).right, lessThanOrEqualTo(width));
    }

    // On two lines, both buttons keep to the end edge, where the banner
    // puts its action.
    expect(
      tester.getRect(dismiss).top,
      greaterThanOrEqualTo(tester.getRect(open).bottom),
      reason: 'sanity: the buttons are on separate lines',
    );
    expect(
      tester.getRect(dismiss).right,
      moreOrLessEquals(tester.getRect(open).right),
    );
  });

  testWidgets('Decline asks first', (tester) async {
    remote
      ..listing([_received('i_1')])
      ..onDecline = (id) async =>
          _received(id, status: HouseholdInviteStatus.declined);
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(InviteInboxScreen.declineKey('i_1')));
    await tester.pumpAndSettle();
    routeNameNode(tester, 'Decline this invite?');
    expect(remote.calls.where((c) => c.startsWith('decline')), isEmpty);

    await tester.tap(find.byKey(InviteInboxScreen.declineConfirmKey));
    await tester.pumpAndSettle();

    expect(remote.calls.last, 'decline(i_1)');
    expect(find.text('Invite declined.'), findsOneWidget);
  });

  testWidgets('an empty inbox says so', (tester) async {
    remote.listing(const []);
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    expect(find.byKey(InviteInboxScreen.emptyKey), findsOneWidget);
    expect(find.text('You have no invites.'), findsOneWidget);
  });

  testWidgets('a failed read offers to try again', (tester) async {
    remote.onFetchInbox = (_, _) async => throw offline();
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    expect(find.byKey(InviteInboxScreen.failedKey), findsOneWidget);
  });

  testWidgets('the sent action and empty link open the sent invites', (
    tester,
  ) async {
    remote.listing(const []);
    var opens = 0;
    await tester.pumpWidget(harness(onOpenSent: (_) => opens++));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(InviteInboxScreen.sentKey));
    expect(opens, 1);
    expect(find.byTooltip('Sent invites'), findsOneWidget);

    expect(
      find.descendant(
        of: find.byKey(InviteInboxScreen.sentLinkKey),
        matching: find.text('See the invites you sent'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(InviteInboxScreen.sentLinkKey));
    expect(opens, 2);
  });

  testWidgets('without onOpenSent there is no way to the sent invites', (
    tester,
  ) async {
    remote.listing(const []);
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    expect(find.byKey(InviteInboxScreen.emptyKey), findsOneWidget);
    expect(find.byKey(InviteInboxScreen.sentKey), findsNothing);
    expect(find.byKey(InviteInboxScreen.sentLinkKey), findsNothing);
  });

  group('accessibility audit', () {
    /// The screen over the fake as [seed] leaves it; `build` runs before the
    /// first read, so the state is chosen here.
    Widget Function(ThemeData) screenWith(
      void Function() seed, {
      ValueListenable<bool>? offline,
      void Function(BuildContext)? onOpenSent,
    }) => (theme) {
      seed();
      return harness(theme: theme, offline: offline, onOpenSent: onOpenSent);
    };

    void rows() => remote.listing([
      _received('i_1'),
      eventInvite('i_2'),
      unknownInvite('i_x'),
      _received('i_3', status: HouseholdInviteStatus.accepted),
    ]);

    void accepting() {
      rows();
      remote.onAccept = (id) async => acceptanceOf(
        id == 'i_2' ? eventInvite(id) : _received(id),
      );
    }

    void declining() {
      rows();
      remote.onDecline = (id) async =>
          _received(id, status: HouseholdInviteStatus.declined);
    }

    void openSent(BuildContext _) {}

    Future<void> shown(WidgetTester tester) => tester.pumpAndSettle();

    Future<void> Function(WidgetTester) acceptOn(String id) => (tester) async {
      await tester.pumpAndSettle();
      // At 320dp and 2.0 the second row starts below the view.
      await tester.ensureVisible(find.byKey(InviteInboxScreen.acceptKey(id)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(InviteInboxScreen.acceptKey(id)));
      await tester.pumpAndSettle();
      expect(find.byKey(InviteInboxScreen.outcomeKey), findsOneWidget);
    };

    Future<void> decline(WidgetTester tester) async {
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(InviteInboxScreen.declineKey('i_1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(InviteInboxScreen.declineConfirmKey));
      await tester.pumpAndSettle();
      expect(find.text('Invite declined.'), findsOneWidget);
    }

    auditScreen(
      'ready',
      build: screenWith(rows, onOpenSent: openSent),
      arrange: (tester) async {
        await shown(tester);
        expect(find.byKey(InviteInboxScreen.acceptKey('i_1')), findsOneWidget);
        expect(find.byKey(InviteInboxScreen.sentKey), findsOneWidget);
      },
    );

    auditScreen(
      'ready, scrolled to the end',
      build: screenWith(rows, onOpenSent: openSent),
      arrange: (tester) async {
        await shown(tester);
        await scrollPageToEnd(tester);
      },
    );

    auditScreen(
      'offline',
      build: screenWith(rows, offline: ValueNotifier(true)),
      arrange: (tester) async {
        await shown(tester);
        expect(find.text(_onlineOnlyCopy), findsWidgets);
      },
    );

    auditScreen(
      'joined',
      build: screenWith(accepting),
      arrange: acceptOn('i_1'),
    );

    auditScreen(
      'joined, scrolled to the end',
      build: screenWith(accepting),
      arrange: (tester) async {
        await acceptOn('i_1')(tester);
        await scrollPageToEnd(tester);
      },
    );

    auditScreen(
      'attending an event',
      build: screenWith(accepting),
      arrange: (tester) async {
        await acceptOn('i_2')(tester);
        expect(find.byKey(InviteInboxScreen.openEventKey), findsOneWidget);
      },
    );

    auditScreen('declined', build: screenWith(declining), arrange: decline);

    auditScreen(
      'more to load',
      build: screenWith(
        () => remote.onFetchInbox = (_, _) async => pageOf([
          for (var i = 0; i < 25; i++) _received('i_$i'),
        ], hasMore: true),
      ),
      arrange: (tester) =>
          scrollListToEnd(tester, find.byKey(InviteInboxScreen.moreKey)),
    );

    auditScreen(
      'empty',
      build: screenWith(
        () => remote.listing(const []),
        onOpenSent: openSent,
      ),
      arrange: (tester) async {
        await shown(tester);
        expect(find.byKey(InviteInboxScreen.emptyKey), findsOneWidget);
        expect(find.byKey(InviteInboxScreen.sentLinkKey), findsOneWidget);
      },
    );

    auditScreen(
      'failure',
      build: screenWith(
        () => remote.onFetchInbox = (_, _) async => throw offline(),
      ),
      arrange: (tester) async {
        await shown(tester);
        expect(find.byKey(InviteInboxScreen.failedKey), findsOneWidget);
      },
    );

    // The first read never answers, so the spinner never stops.
    auditScreen(
      'loading',
      build: screenWith(() {
        final read = Completer<PaginatedResult<PartyInvite>>();
        addTearDown(() => read.complete(pageOf(const <PartyInvite>[])));
        remote.onFetchInbox = (_, _) => read.future;
      }),
      arrange: (tester) async {
        await tester.pump();
        expect(find.byKey(InviteInboxScreen.loadingKey), findsOneWidget);
      },
      settle: false,
    );
  });
}
