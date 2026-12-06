import 'dart:async';

import 'package:bge_test_support/widgets.dart';
import 'package:events/events.dart';
import 'package:events/l10n/events_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';
import 'package:user_search/user_search.dart';

import '../support/fake_user_remote.dart';

const _onlineOnlyCopy = "Available when you're online";

const _tooLongCopy = 'Keep the message to 1000 characters.';

const _ada = UserSummary(
  id: 'u-ada',
  username: 'ada',
  displayName: 'Ada Lovelace',
);
const _bo = UserSummary(id: 'u-bo', username: 'bo');
const _cy = UserSummary(id: 'u-cy', username: 'cy', displayName: 'Cy');

/// Someone whose username is blank, as a search can answer: no name to
/// show.
const _nameless = UserSummary(id: 'u-nameless', username: ' ');

/// What a host's page is opened with: every role they may give.
final _hostArgs = InviteToEventArgs(
  roles: assignableEventRoles(AttendeeReach.allRoles),
);

/// An organizer's: those who attend.
final _organizerArgs = InviteToEventArgs(
  roles: assignableEventRoles(AttendeeReach.attendingRoles),
);

/// Each role's label and the line under it.
const Map<EventRole, (String, String)> _roles = {
  EventRole.participant: (
    'Participant',
    'Answers, votes on dates and games, and brings games.',
  ),
  EventRole.guest: (
    'Guest',
    "Answers and votes on dates. Can't nominate or vote on games.",
  ),
  EventRole.spectator: (
    'Spectator',
    "Comes to watch. Answers whether they're coming, and has no vote.",
  ),
  EventRole.coHost: (
    'Co-host',
    "Runs the event with you: its dates, people and games. Can't delete it.",
  ),
  EventRole.organizer: (
    'Organizer',
    'Edits the event, proposes dates, and adds or removes participants, '
        'guests and spectators.',
  ),
  EventRole.moderator: (
    'Moderator',
    'Edits the event and its dates, settles nominations, and adds or removes '
        'participants, guests and spectators.',
  ),
};

/// The invite page (#510, #1119): the search and its one pick, the roles the
/// viewer may offer, an optional message the server's way of counting caps,
/// and Send, which pops all of it for the event's screen to send.
void main() {
  late FakeUserRemote users;

  /// Whether the page has popped, and what with.
  late bool popped;
  late EventInviteRequest? popResult;

  setUp(() {
    users = FakeUserRemote()
      ..onSearchUsers = (_) async => pageOf([_ada, _bo, _cy, _nameless]);
    popped = false;
    popResult = null;
  });

  /// The page, pushed above a page of its own as the shell pushes it, so
  /// that what it pops with can be read. [textScaler], when given, overrides
  /// the scale the view gives the app.
  Widget harness({
    InviteToEventArgs? args,
    bool offline = false,
    TextScaler? textScaler,
    ThemeData? theme,
  }) => MaterialApp(
    theme: theme ?? BgeTheme.light(),
    localizationsDelegates: const [
      ...EventsLocalizations.localizationsDelegates,
      UserSearchLocalizations.delegate,
    ],
    supportedLocales: EventsLocalizations.supportedLocales,
    builder: (context, child) => BgeConnectivityScope(
      offline: offline,
      noticeShowing: offline,
      onlineOnlyReason: _onlineOnlyCopy,
      child: textScaler == null
          ? child!
          : MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: textScaler),
              child: child!,
            ),
    ),
    home: Builder(
      builder: (context) {
        Future<void> open() async {
          popResult = await Navigator.of(context).push<EventInviteRequest>(
            MaterialPageRoute(
              builder: (_) =>
                  InviteToEventScreen(users: users, args: args ?? _hostArgs),
            ),
          );
          popped = true;
        }

        return Scaffold(
          body: TextButton(
            onPressed: () => unawaited(open()),
            child: const Text('open'),
          ),
        );
      },
    ),
  );

  Future<void> show(WidgetTester tester) async {
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(InviteToEventScreen), findsOneWidget);
  }

  Future<void> open(
    WidgetTester tester, {
    InviteToEventArgs? args,
    bool offline = false,
    TextScaler? textScaler,
  }) async {
    await tester.pumpWidget(
      harness(args: args, offline: offline, textScaler: textScaler),
    );
    await show(tester);
  }

  Future<void> reveal(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }

  /// Types [query] into the search and waits out its pause.
  Future<void> search(WidgetTester tester, String query) async {
    await reveal(tester, find.byKey(InviteToEventScreen.searchKey));
    await tester.enterText(find.byKey(InviteToEventScreen.searchKey), query);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
  }

  /// Taps [user]'s row among the results.
  Future<void> pick(WidgetTester tester, UserSummary user) async {
    final row = find.byKey(InviteToEventScreen.resultKey(user.id));
    await reveal(tester, row);
    await tester.tap(row);
    await tester.pumpAndSettle();
  }

  Future<void> chooseRole(WidgetTester tester, EventRole role) async {
    final option = find.byKey(InviteToEventScreen.roleKey(role));
    await reveal(tester, option);
    await tester.tap(option);
    await tester.pumpAndSettle();
  }

  /// Types [text] into the message field.
  Future<void> write(WidgetTester tester, String text) async {
    final field = find.byKey(InviteToEventScreen.messageKey);
    await reveal(tester, field);
    await tester.enterText(
      find.descendant(of: field, matching: find.byType(TextField)),
      text,
    );
    await tester.pumpAndSettle();
  }

  FilledButton sendButton(WidgetTester tester) => tester.widget<FilledButton>(
    find.descendant(
      of: find.byKey(InviteToEventScreen.sendKey),
      matching: find.byType(FilledButton),
    ),
  );

  Future<void> tapSend(WidgetTester tester) async {
    final send = find.byKey(InviteToEventScreen.sendKey);
    await reveal(tester, send);
    await tester.tap(send, warnIfMissed: false);
    await tester.pumpAndSettle();
  }

  bool selected(WidgetTester tester, UserSummary user) => tester
      .widget<ListTile>(find.byKey(InviteToEventScreen.resultKey(user.id)))
      .selected;

  testWidgets('offers only the roles in args, participant preselected', (
    tester,
  ) async {
    // Participant is chosen to start wherever it stands among them.
    await open(
      tester,
      args: const InviteToEventArgs(
        roles: [EventRole.spectator, EventRole.participant],
      ),
    );

    expect(find.text('Invite someone'), findsOneWidget);
    expect(
      tester.getSemantics(
        find.byKey(InviteToEventScreen.roleKey(EventRole.participant)),
      ),
      // Read with the line under it.
      isSemantics(
        label:
            'Participant\nAnswers, votes on dates and games, and brings games.',
        isChecked: true,
        isInMutuallyExclusiveGroup: true,
      ),
    );
    expect(
      tester.getSemantics(
        find.byKey(InviteToEventScreen.roleKey(EventRole.spectator)),
      ),
      isSemantics(isChecked: false),
    );
    for (final role in [
      EventRole.guest,
      EventRole.coHost,
      EventRole.organizer,
      EventRole.moderator,
    ]) {
      expect(
        find.byKey(InviteToEventScreen.roleKey(role)),
        findsNothing,
        reason: '$role',
      );
    }
    // In the order args gives them.
    expect(
      tester
          .getTopLeft(
            find.byKey(InviteToEventScreen.roleKey(EventRole.spectator)),
          )
          .dy,
      lessThan(
        tester
            .getTopLeft(
              find.byKey(InviteToEventScreen.roleKey(EventRole.participant)),
            )
            .dy,
      ),
    );

    // A host's offers all six, each described, participant first and
    // chosen.
    await tester.pumpWidget(const SizedBox.shrink());
    await open(tester);
    for (final MapEntry(key: role, value: (label, description))
        in _roles.entries) {
      final option = find.byKey(InviteToEventScreen.roleKey(role));
      for (final text in [label, description]) {
        expect(
          find.descendant(of: option, matching: find.text(text)),
          findsOneWidget,
          reason: text,
        );
      }
      expect(
        tester.getSemantics(option),
        isSemantics(isChecked: role == EventRole.participant),
        reason: '$role',
      );
    }
  });

  testWidgets('a focused role is ringed (#758)', (tester) async {
    await open(tester);

    expect(
      await keyboardFocusShowsRing(
        tester,
        find.descendant(
          of: find.byKey(InviteToEventScreen.roleKey(EventRole.participant)),
          matching: find.text('Participant'),
        ),
      ),
      isTrue,
    );
  });

  testWidgets("an organizer's page offers only participant, guest and "
      'spectator', (tester) async {
    await open(tester, args: _organizerArgs);

    final offered = [
      EventRole.participant,
      EventRole.guest,
      EventRole.spectator,
    ];
    // In that order, each with its label and the line under it.
    var above = double.negativeInfinity;
    for (final role in offered) {
      final option = find.byKey(InviteToEventScreen.roleKey(role));
      expect(option, findsOneWidget, reason: '$role');
      final (label, description) = _roles[role]!;
      for (final text in [label, description]) {
        expect(
          find.descendant(of: option, matching: find.text(text)),
          findsOneWidget,
          reason: text,
        );
      }
      final top = tester.getTopLeft(option).dy;
      expect(top, greaterThan(above), reason: '$role');
      above = top;
    }
    expect(find.text('Co-host'), findsNothing);
  });

  testWidgets('Send is disabled until someone is picked', (tester) async {
    await open(tester);
    expect(sendButton(tester).onPressed, isNull);

    await search(tester, 'ad');
    expect(users.calls, ['searchUsers(ad)']);
    expect(sendButton(tester).onPressed, isNull);

    await pick(tester, _ada);
    expect(selected(tester, _ada), isTrue);
    expect(sendButton(tester).onPressed, isNotNull);

    // Another pick takes its place: one person at a time.
    await pick(tester, _cy);
    expect(selected(tester, _ada), isFalse);
    expect(selected(tester, _cy), isTrue);

    // A new search drops it, as it may not be among the results.
    await search(tester, 'cyr');
    expect(sendButton(tester).onPressed, isNull);
    expect(selected(tester, _cy), isFalse);
  });

  testWidgets('someone already on the event can be picked: the server says '
      'so', (tester) async {
    // Nothing the page has says who is on the event or invited already.
    await open(tester);
    await search(tester, 'bo');

    await pick(tester, _bo);

    expect(selected(tester, _bo), isTrue);
    expect(sendButton(tester).onPressed, isNotNull);
    expect(find.textContaining('already'), findsNothing);
  });

  testWidgets('the message is optional, multi-line and labelled', (
    tester,
  ) async {
    await open(tester);
    final field = find.byKey(InviteToEventScreen.messageKey);
    await reveal(tester, field);

    final text = tester.widget<TextField>(
      find.descendant(of: field, matching: find.byType(TextField)),
    );
    expect(text.keyboardType, TextInputType.multiline);
    expect(text.textInputAction, TextInputAction.newline);
    expect(text.maxLines, greaterThan(1));
    // No length cap of the framework's, which counts graphemes, not the
    // server's way: the validator says when it is too long.
    expect(text.maxLength, isNull);
    expect(
      find.descendant(of: field, matching: find.text('Message (optional)')),
      findsOneWidget,
    );
    // Between the roles and Send.
    expect(
      tester.getTopLeft(field).dy,
      greaterThan(
        tester
            .getBottomLeft(
              find.byKey(InviteToEventScreen.roleKey(EventRole.moderator)),
            )
            .dy,
      ),
    );
    expect(
      tester.getBottomLeft(field).dy,
      lessThan(tester.getTopLeft(find.byKey(InviteToEventScreen.sendKey)).dy),
    );
  });

  testWidgets('a 1001-character message blocks Send and says why', (
    tester,
  ) async {
    await open(tester);
    await search(tester, 'ad');
    await pick(tester, _ada);
    await write(tester, 'a' * 1001);

    await tapSend(tester);

    expect(popped, isFalse);
    expect(find.byType(InviteToEventScreen), findsOneWidget);
    final field = find.byKey(InviteToEventScreen.messageKey);
    expect(
      find.descendant(of: field, matching: find.text(_tooLongCopy)),
      findsOneWidget,
    );
    // The error is the field's own, read with it, and focus is on it.
    expect(
      tester
          .widget<TextField>(
            find.descendant(of: field, matching: find.byType(TextField)),
          )
          .focusNode
          ?.hasFocus,
      isTrue,
    );

    // A thousand, counted after trimming, is sent.
    await write(tester, '  ${'a' * 1000}\n');
    await tapSend(tester);

    expect(popped, isTrue);
    expect(popResult?.message, 'a' * 1000);
  });

  testWidgets('the message is counted the way the server counts it', (
    tester,
  ) async {
    // An emoji is two UTF-16 units in Dart and one to the server, and a
    // presentation selector after a symbol counts for nothing there.
    final thousand = '\u{1F600}' * 999 + '\u{270C}\u{FE0F}';
    expect(serverStringLength(thousand), 1000);
    expect(thousand.length, greaterThan(1000));

    await open(tester);
    await search(tester, 'ad');
    await pick(tester, _ada);
    await write(tester, '$thousand\u{1F600}');
    await tapSend(tester);
    expect(popped, isFalse);
    expect(find.text(_tooLongCopy), findsOneWidget);

    await write(tester, thousand);
    await tapSend(tester);

    expect(popped, isTrue);
    expect(popResult?.message, thousand);
  });

  testWidgets('Send pops an EventInviteRequest with the trimmed message', (
    tester,
  ) async {
    await open(tester);
    await search(tester, 'ad');
    await pick(tester, _ada);
    await chooseRole(tester, EventRole.guest);
    await write(tester, '  Bring dice.\nAnd snacks.  \n');

    await tapSend(tester);

    expect(popped, isTrue);
    expect(
      popResult,
      const EventInviteRequest(
        userId: 'u-ada',
        name: 'Ada Lovelace',
        role: EventRole.guest,
        message: 'Bring dice.\nAnd snacks.',
      ),
    );
    expect(find.byType(InviteToEventScreen), findsNothing);
  });

  testWidgets('a message of only spaces pops none, and a nameless pick is '
      'named for what they are', (tester) async {
    await open(tester);
    await search(tester, 'no');
    await pick(tester, _nameless);
    await write(tester, '   \n ');

    await tapSend(tester);

    expect(
      popResult,
      const EventInviteRequest(
        userId: 'u-nameless',
        name: 'this person',
        role: EventRole.participant,
      ),
    );
  });

  testWidgets('back pops nothing', (tester) async {
    await open(tester);
    await search(tester, 'ad');
    await pick(tester, _ada);

    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(popped, isTrue);
    expect(popResult, isNull);
  });

  testWidgets('offline, Send is disabled and pops nothing', (tester) async {
    await open(tester, offline: true);
    await search(tester, 'ad');
    await pick(tester, _ada);
    expect(selected(tester, _ada), isTrue);

    expect(sendButton(tester).onPressed, isNull);
    // It says why, once under it and as its hint.
    expect(find.text(_onlineOnlyCopy), findsOneWidget);
    expect(
      tester.getTopLeft(find.text(_onlineOnlyCopy)).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.byType(FilledButton)).dy),
    );
    expect(
      tester.getSemantics(find.byKey(InviteToEventScreen.sendKey)),
      isSemantics(hint: _onlineOnlyCopy, isEnabled: false),
    );
    await tapSend(tester);

    expect(popped, isFalse);
    expect(find.byType(InviteToEventScreen), findsOneWidget);
  });

  testWidgets("at 320dp and 2.0 text each role's description wraps", (
    tester,
  ) async {
    useViewSize(tester, const Size(320, 640));
    await open(
      tester,
      textScaler: const TextScaler.linear(BgeTextScale.maxScaleFactor),
    );
    await search(tester, 'ad');
    await pick(tester, _ada);
    expect(tester.takeException(), isNull);

    for (final MapEntry(key: role, value: (label, description))
        in _roles.entries) {
      final option = find.byKey(InviteToEventScreen.roleKey(role));
      await reveal(tester, option);
      final line = find.descendant(
        of: option,
        matching: find.text(description),
      );
      final rect = tester.getRect(line);
      // Inside the window, and taller than its one-word label: it runs on
      // to more lines rather than off the edge.
      expect(rect.left, greaterThanOrEqualTo(0), reason: description);
      expect(rect.right, lessThanOrEqualTo(320), reason: description);
      expect(
        rect.height,
        greaterThan(
          tester
                  .getSize(
                    find.descendant(of: option, matching: find.text(label)),
                  )
                  .height *
              2,
        ),
        reason: description,
      );
    }

    // The message field and its error, and Send, stay within the window.
    await write(tester, 'a' * 1001);
    await tapSend(tester);
    expect(tester.takeException(), isNull);
    for (final finder in [
      find.byKey(InviteToEventScreen.messageKey),
      find.text(_tooLongCopy),
      find.byKey(InviteToEventScreen.sendKey),
    ]) {
      await reveal(tester, finder);
      final rect = tester.getRect(finder);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(320));
    }
  });

  group('accessibility audit', () {
    Widget build(ThemeData theme) => harness(theme: theme);

    Widget buildOffline(ThemeData theme) =>
        harness(theme: theme, offline: true);

    Future<void> picked(WidgetTester tester) async {
      await show(tester);
      await search(tester, 'ad');
      await pick(tester, _ada);
      expect(selected(tester, _ada), isTrue);
    }

    Future<void> written(WidgetTester tester) async {
      await picked(tester);
      await write(tester, 'Bring dice.\nAnd snacks.');
    }

    Future<void> tooLong(WidgetTester tester) async {
      await picked(tester);
      await write(tester, 'a' * 1001);
      await tapSend(tester);
      expect(find.text(_tooLongCopy), findsOneWidget);
    }

    // At 320dp × 2.0 the results and the roles run several screens tall,
    // and a scroll that shows the end leaves a row half under the top edge,
    // which Flutter's tap-target check fails at its clipped size, a limit
    // of the tool. So each state is audited as reached, and in a view tall
    // enough for the whole page.
    Future<void> wholePage(
      WidgetTester tester,
      Future<void> Function(WidgetTester) reach,
    ) async {
      await useWholePage(tester);
      await reach(tester);
      await tester.pumpAndSettle();
      expectWholePage(tester);
    }

    auditScreen('ready', build: build, arrange: show);

    // Send is on screen, disabled until someone is picked.
    auditScreen(
      'ready, whole page',
      build: build,
      arrange: (tester) => wholePage(tester, show),
    );

    auditScreen(
      'picked, whole page',
      build: build,
      arrange: (tester) => wholePage(tester, picked),
    );

    auditScreen(
      'a message written, whole page',
      build: build,
      arrange: (tester) => wholePage(tester, written),
    );

    auditScreen(
      'message too long, whole page',
      build: build,
      arrange: (tester) => wholePage(tester, tooLong),
    );

    auditScreen(
      'offline, picked, whole page',
      build: buildOffline,
      arrange: (tester) => wholePage(tester, picked),
    );
  });
}
