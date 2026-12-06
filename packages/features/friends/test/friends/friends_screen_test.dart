import 'dart:async';

import 'package:bge_test_support/widgets.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:friends/friends.dart';
import 'package:friends/src/widgets/person_row.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/fake_friendship_remote.dart';

const _onlineOnlyCopy = "Available when you're online";

const _me = UserSummary(id: me, username: 'me');
const _alice = UserSummary(
  id: 'u_alice',
  username: 'alice',
  displayName: 'Alice Smith',
);
const _bob = UserSummary(id: 'u_bob', username: 'bob_b', displayName: 'Bob');
const _carol = UserSummary(id: 'u_carol', username: 'carol');
const _dave = UserSummary(id: 'u_dave', username: 'dave', displayName: 'Dave');
const _erin = UserSummary(id: 'u_erin', username: 'erin');
const _frank = UserSummary(id: 'u_frank', username: 'frank');

Friendship _row(
  String id, {
  required UserSummary requester,
  required UserSummary addressee,
  FriendshipStatus status = FriendshipStatus.pending,
  int day = 1,
  DateTime? respondedAt,
}) => Friendship(
  id: id,
  requester: requester,
  addressee: addressee,
  status: status,
  createdAt: DateTime.utc(2026, 11, day),
  updatedAt: DateTime.utc(2026, 11, day),
  respondedAt: respondedAt,
);

/// A friend [other], whose request was accepted on [addedDay] of November.
Friendship _friendWith(UserSummary other, {required int addedDay}) => _row(
  'f_${other.username}',
  requester: _me,
  addressee: other,
  status: FriendshipStatus.accepted,
  respondedAt: DateTime.utc(2026, 11, addedDay),
);

Friendship _incomingFrom(UserSummary other, {int day = 1}) =>
    _row('i_${other.username}', requester: other, addressee: _me, day: day);

Friendship _sentTo(UserSummary other, {int day = 1}) =>
    _row('s_${other.username}', requester: _me, addressee: other, day: day);

/// Three friends, added in the order Alice, Carol, Bob; a request from Dave;
/// one to Erin.
final List<Friendship> _everyone = [
  _friendWith(_alice, addedDay: 3),
  _friendWith(_bob, addedDay: 10),
  _friendWith(_carol, addedDay: 5),
  _incomingFrom(_dave),
  _sentTo(_erin),
];

/// The focus node of the button [control], which draws a [Text].
FocusNode _focusNodeOf(WidgetTester tester, Finder control) => Focus.of(
  tester.element(
    find.descendant(of: control, matching: find.byType(Text)).first,
  ),
);

Future<void> _pressKey(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pump();
}

/// Goes to [control] by Tab.
Future<void> _walkTo(WidgetTester tester, Finder control) async {
  for (var i = 0; i < 30; i++) {
    if (_focusNodeOf(tester, control).hasPrimaryFocus) return;
    await _pressKey(tester, LogicalKeyboardKey.tab);
  }
  fail('Tab never came to $control');
}

/// Draws the frames a landed answer and the hand-off it sets off take.
Future<void> _pumpHandOff(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump();
  }
}

void main() {
  late FakeFriendshipRemote remote;
  late FriendshipStore store;

  setUp(() {
    remote = FakeFriendshipRemote();
    store = FriendshipStore(remote: remote, userId: me);
  });

  tearDown(() => store.dispose());

  Widget harness({
    ThemeData? theme,
    ValueListenable<bool>? offline,
    TextScaler? textScaler,
    void Function(BuildContext context)? onFindPeople,
    FriendsTab tab = FriendsTab.friends,
    void Function(BuildContext context, FriendsTab tab)? onTabChanged,
  }) => MaterialApp(
    theme: theme ?? BgeTheme.light(),
    localizationsDelegates: FriendsLocalizations.localizationsDelegates,
    supportedLocales: FriendsLocalizations.supportedLocales,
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
    home: FriendsScreen(
      store: store,
      onFindPeople: onFindPeople,
      tab: tab,
      onTabChanged: onTabChanged,
    ),
  );

  /// The people the rows show, in order.
  List<String> shown(WidgetTester tester) => [
    for (final row in tester.widgetList<PersonRow>(find.byType(PersonRow)))
      row.person.id,
  ];

  /// [matching] within the row for the friendship [id].
  Finder inRow(String id, Finder matching) => find.descendant(
    of: find.byKey(FriendsScreen.rowKey(id)),
    matching: matching,
  );

  Finder action(FriendVerb verb, String id) =>
      find.byKey(FriendsScreen.actionKey(verb, id));

  Finder outcome(String text) => find.descendant(
    of: find.byKey(FriendsScreen.outcomeKey),
    matching: find.text(text),
  );

  Future<void> openTab(WidgetTester tester, FriendsTab tab) async {
    await tester.tap(find.byKey(FriendsScreen.tabKey(tab)));
    await tester.pumpAndSettle();
  }

  int? childCount(WidgetTester tester) => tester
      .widget<CustomScrollView>(find.byType(CustomScrollView))
      .semanticChildCount;

  List<String> writes() => [
    for (final call in remote.calls)
      if (!call.startsWith('fetch')) call,
  ];

  testWidgets('loads, then shows three tabs with their counts', (
    tester,
  ) async {
    final read = Completer<PaginatedResult<Friendship>>();
    remote.onFetchFriendships = (_, _) => read.future;

    await tester.pumpWidget(harness());
    await tester.pump();

    expect(find.byKey(FriendsScreen.loadingKey), findsOneWidget);
    expect(find.byType(TabBar), findsNothing);

    read.complete(pageOf(_everyone));
    await tester.pumpAndSettle();

    expect(find.byKey(FriendsScreen.loadingKey), findsNothing);
    expect(find.text('Friends (3)'), findsOneWidget);
    expect(find.text('Incoming (1)'), findsOneWidget);
    expect(find.text('Sent (1)'), findsOneWidget);
    expect(shown(tester), ['u_alice', 'u_bob', 'u_carol']);
    expect(childCount(tester), 3);
    expect(find.byType(BgeOutlinedRow), findsNWidgets(3));
    // The name, and the username under it only where a name is shown.
    expect(inRow('f_alice', find.text('Alice Smith')), findsOneWidget);
    expect(inRow('f_alice', find.text('alice')), findsOneWidget);
    expect(inRow('f_carol', find.text('carol')), findsOneWidget);
    expect(action(FriendVerb.remove, 'f_alice'), findsOneWidget);

    await openTab(tester, FriendsTab.incoming);
    expect(shown(tester), ['u_dave']);
    expect(childCount(tester), 1);
    expect(action(FriendVerb.accept, 'i_dave'), findsOneWidget);
    expect(action(FriendVerb.decline, 'i_dave'), findsOneWidget);
    // The friends filter belongs to the Friends tab.
    expect(find.byKey(FriendsScreen.filterKey), findsNothing);

    await openTab(tester, FriendsTab.sent);
    expect(shown(tester), ['u_erin']);
    expect(action(FriendVerb.withdraw, 's_erin'), findsOneWidget);

    expect(remote.calls, ['fetchFriendships(1, 100)']);
  });

  testWidgets('the error state retries', (tester) async {
    remote.onFetchFriendships = (_, _) async => throw transient();
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    expect(find.byKey(FriendsScreen.errorKey), findsOneWidget);
    expect(find.text("Couldn't load your friends"), findsOneWidget);
    expect(find.byType(TabBar), findsNothing);

    remote.listing(_everyone);
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    expect(find.byKey(FriendsScreen.errorKey), findsNothing);
    expect(shown(tester), ['u_alice', 'u_bob', 'u_carol']);
    expect(remote.calls, [
      'fetchFriendships(1, 100)',
      'fetchFriendships(1, 100)',
    ]);
  });

  testWidgets('the filter narrows the Friends tab, and the sorts reorder it', (
    tester,
  ) async {
    remote.listing(_everyone);
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    // Names and usernames are not prose (STYLE_GUIDE §4).
    final filter = tester.widget<TextField>(
      find.byKey(FriendsScreen.filterKey),
    );
    expect([filter.autocorrect, filter.enableSuggestions], [false, false]);

    await tester.enterText(find.byKey(FriendsScreen.filterKey), 'ali');
    await tester.pumpAndSettle();
    expect(shown(tester), ['u_alice']);
    expect(childCount(tester), 1);
    // The count is how many friends there are, whatever the filter shows.
    expect(find.text('Friends (3)'), findsOneWidget);

    // By username too.
    await tester.enterText(find.byKey(FriendsScreen.filterKey), 'BOB_');
    await tester.pumpAndSettle();
    expect(shown(tester), ['u_bob']);

    await tester.enterText(find.byKey(FriendsScreen.filterKey), 'zz');
    await tester.pumpAndSettle();
    expect(shown(tester), isEmpty);
    expect(
      find.descendant(
        of: find.byKey(FriendsScreen.emptyKey),
        matching: find.text('No friends match your filter.'),
      ),
      findsOneWidget,
    );
    // The field stays, with what was typed.
    expect(find.byKey(FriendsScreen.filterKey), findsOneWidget);

    await tester.enterText(find.byKey(FriendsScreen.filterKey), '');
    await tester.pumpAndSettle();
    expect(shown(tester), ['u_alice', 'u_bob', 'u_carol']);

    await tester.tap(find.byKey(FriendsScreen.sortRecentKey));
    await tester.pumpAndSettle();
    expect(shown(tester), ['u_bob', 'u_carol', 'u_alice']);
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(FriendsScreen.sortRecentKey))
          .selected,
      isTrue,
    );
    expect(
      tester.widget<ChoiceChip>(find.byKey(FriendsScreen.sortNameKey)).selected,
      isFalse,
    );

    await tester.tap(find.byKey(FriendsScreen.sortNameKey));
    await tester.pumpAndSettle();
    expect(shown(tester), ['u_alice', 'u_bob', 'u_carol']);
  });

  testWidgets('the filter keeps what was typed across a tab switch', (
    tester,
  ) async {
    remote.listing(_everyone);
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(FriendsScreen.filterKey), 'ali');
    await tester.pumpAndSettle();

    await openTab(tester, FriendsTab.sent);
    await openTab(tester, FriendsTab.friends);

    expect(
      tester
          .widget<TextField>(find.byKey(FriendsScreen.filterKey))
          .controller!
          .text,
      'ali',
    );
    expect(shown(tester), ['u_alice']);
  });

  testWidgets('Remove asks first, Cancel sends nothing, and confirming '
      'removes the row and says so', (tester) async {
    remote
      ..listing(_everyone)
      ..onRemove = (_) async {};
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    await tester.tap(action(FriendVerb.remove, 'f_alice'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('Remove Alice Smith from your friends?'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(writes(), isEmpty);
    expect(find.byKey(FriendsScreen.rowKey('f_alice')), findsOneWidget);

    await tester.tap(action(FriendVerb.remove, 'f_alice'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(FriendsScreen.confirmKey));
    await tester.pumpAndSettle();

    expect(writes(), ['remove(f_alice)']);
    expect(find.byKey(FriendsScreen.rowKey('f_alice')), findsNothing);
    expect(find.text('Friends (2)'), findsOneWidget);
    expect(outcome('Removed Alice Smith from your friends.'), findsOneWidget);

    await tester.tap(find.text('Dismiss'));
    await tester.pumpAndSettle();
    expect(find.byKey(FriendsScreen.outcomeKey), findsNothing);
  });

  testWidgets('Decline asks first, then declines', (tester) async {
    remote
      ..listing(_everyone)
      ..onDecline = (_) async =>
          _incomingFrom(_dave).copyWith(status: FriendshipStatus.declined);
    await tester.pumpWidget(harness(tab: FriendsTab.incoming));
    await tester.pumpAndSettle();

    await tester.tap(action(FriendVerb.decline, 'i_dave'));
    await tester.pumpAndSettle();
    expect(find.text("Decline Dave's friend request?"), findsOneWidget);
    expect(writes(), isEmpty);

    await tester.tap(find.byKey(FriendsScreen.confirmKey));
    await tester.pumpAndSettle();

    expect(writes(), ['decline(i_dave)']);
    expect(find.byKey(FriendsScreen.rowKey('i_dave')), findsNothing);
    expect(outcome("Declined Dave's friend request."), findsOneWidget);
    expect(find.text('Incoming (0)'), findsOneWidget);
    expect(find.byKey(FriendsScreen.emptyKey), findsOneWidget);
  });

  testWidgets('Accept on Incoming moves the row to Friends', (tester) async {
    // Tall enough to build every row under the banner.
    useViewSize(tester, const Size(800, 1400));
    remote
      ..listing(_everyone)
      ..onAccept = (_) async => _incomingFrom(_dave).copyWith(
        status: FriendshipStatus.accepted,
        respondedAt: DateTime.utc(2026, 12),
      );
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();
    await openTab(tester, FriendsTab.incoming);

    await tester.tap(action(FriendVerb.accept, 'i_dave'));
    await tester.pump();
    // Accepting is what the request is for: it asks nothing.
    expect(find.byType(AlertDialog), findsNothing);
    await tester.pumpAndSettle();

    expect(writes(), ['accept(i_dave)']);
    expect(find.byKey(FriendsScreen.rowKey('i_dave')), findsNothing);
    expect(find.text('Incoming (0)'), findsOneWidget);
    expect(find.text('Friends (4)'), findsOneWidget);
    expect(outcome('You and Dave are now friends.'), findsOneWidget);

    await openTab(tester, FriendsTab.friends);
    expect(shown(tester), ['u_alice', 'u_bob', 'u_carol', 'u_dave']);
    // The banner answers the screen, so it stays over every tab.
    expect(outcome('You and Dave are now friends.'), findsOneWidget);
  });

  testWidgets('Withdraw on Sent sends withdraw at once, never remove', (
    tester,
  ) async {
    remote
      ..listing(_everyone)
      ..onWithdraw = (_) async =>
          _sentTo(_erin).copyWith(status: FriendshipStatus.withdrawn);
    await tester.pumpWidget(harness(tab: FriendsTab.sent));
    await tester.pumpAndSettle();

    await tester.tap(action(FriendVerb.withdraw, 's_erin'));
    await tester.pump();
    expect(find.byType(AlertDialog), findsNothing);
    await tester.pumpAndSettle();

    expect(writes(), ['withdraw(s_erin)']);
    expect(find.byKey(FriendsScreen.rowKey('s_erin')), findsNothing);
    expect(outcome('Withdrew your friend request to erin.'), findsOneWidget);
  });

  testWidgets('a busy row takes no second press and shows a spinner, and '
      'the others stay available', (tester) async {
    final answer = Completer<Friendship>();
    remote
      ..listing([..._everyone, _sentTo(_frank, day: 2)])
      ..onWithdraw = (_) => answer.future;
    await tester.pumpWidget(harness(tab: FriendsTab.sent));
    await tester.pumpAndSettle();

    await tester.tap(action(FriendVerb.withdraw, 's_erin'));
    await tester.pump();
    await tester.tap(action(FriendVerb.withdraw, 's_erin'));
    await tester.pump();

    expect(writes(), ['withdraw(s_erin)']);
    // Still named, and says it is not available now.
    final handle = tester.ensureSemantics();
    try {
      expect(
        tester.getSemantics(action(FriendVerb.withdraw, 's_erin')),
        isSemantics(
          label: 'Withdraw your friend request to erin',
          isButton: true,
          isEnabled: false,
          hasTapAction: false,
        ),
      );
    } finally {
      handle.dispose();
    }
    expect(
      inRow('s_erin', find.byType(CircularProgressIndicator)),
      findsOneWidget,
    );
    expect(
      tester
          .widget<ButtonStyleButton>(action(FriendVerb.withdraw, 's_frank'))
          .onPressed,
      isNotNull,
    );
    expect(
      inRow('s_frank', find.byType(CircularProgressIndicator)),
      findsNothing,
    );

    answer.complete(
      _sentTo(_erin).copyWith(status: FriendshipStatus.withdrawn),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(FriendsScreen.rowKey('s_erin')), findsNothing);
  });

  // Another reason than the connection is the caller's own hint
  // (STYLE_GUIDE §4, Online-only controls), so the row's other action says
  // why it is disabled, and the one pressed why it ignores presses.
  testWidgets('a busy row says why on each of its actions', (tester) async {
    final answer = Completer<Friendship>();
    remote
      ..listing(_everyone)
      ..onAccept = (_) => answer.future;
    await tester.pumpWidget(harness(tab: FriendsTab.incoming));
    await tester.pumpAndSettle();

    final accept = action(FriendVerb.accept, 'i_dave');
    final decline = action(FriendVerb.decline, 'i_dave');
    final handle = tester.ensureSemantics();
    try {
      expect(tester.getSemantics(decline), isSemantics(hint: ''));

      await tester.tap(accept);
      await tester.pump();

      expect(tester.widget<ButtonStyleButton>(decline).onPressed, isNull);
      expect(
        tester.getSemantics(decline),
        isSemantics(
          label: "Decline Dave's friend request",
          hint: 'Updating\u{2026}',
          isButton: true,
          isEnabled: false,
        ),
      );
      expect(
        tester.getSemantics(accept),
        isSemantics(
          label: "Accept Dave's friend request",
          hint: 'Updating\u{2026}',
          isButton: true,
          isEnabled: false,
        ),
      );
    } finally {
      handle.dispose();
    }

    answer.complete(
      _incomingFrom(_dave).copyWith(status: FriendshipStatus.accepted),
    );
    await tester.pumpAndSettle();
  });

  testWidgets('offline disables the actions and says why once per row', (
    tester,
  ) async {
    final offline = ValueNotifier(true);
    addTearDown(offline.dispose);
    remote.listing(_everyone);
    await tester.pumpWidget(
      harness(offline: offline, tab: FriendsTab.incoming),
    );
    await tester.pumpAndSettle();

    final accept = action(FriendVerb.accept, 'i_dave');
    final decline = action(FriendVerb.decline, 'i_dave');
    expect(tester.widget<ButtonStyleButton>(accept).onPressed, isNull);
    expect(tester.widget<ButtonStyleButton>(decline).onPressed, isNull);
    expect(inRow('i_dave', find.text(_onlineOnlyCopy)), findsOneWidget);
    expect(
      tester.getSemantics(accept),
      matchesSemantics(
        label: "Accept Dave's friend request",
        hint: _onlineOnlyCopy,
        isButton: true,
        hasEnabledState: true,
      ),
    );

    offline.value = false;
    await tester.pumpAndSettle();

    expect(find.text(_onlineOnlyCopy), findsNothing);
    expect(tester.widget<ButtonStyleButton>(accept).onPressed, isNotNull);
    expect(tester.widget<ButtonStyleButton>(decline).onPressed, isNotNull);
  });

  testWidgets('offline, each row of several says why once', (tester) async {
    final offline = ValueNotifier(true);
    addTearDown(offline.dispose);
    remote.listing(_everyone);
    await tester.pumpWidget(harness(offline: offline));
    await tester.pumpAndSettle();

    expect(shown(tester), ['u_alice', 'u_bob', 'u_carol']);
    expect(find.text(_onlineOnlyCopy), findsNWidgets(3));
    for (final id in ['f_alice', 'f_bob_b', 'f_carol']) {
      expect(inRow(id, find.text(_onlineOnlyCopy)), findsOneWidget, reason: id);
      expect(
        tester
            .widget<ButtonStyleButton>(action(FriendVerb.remove, id))
            .onPressed,
        isNull,
        reason: id,
      );
    }
  });

  testWidgets('with no onFindPeople, neither way to Find people shows', (
    tester,
  ) async {
    remote.listing(const []);
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    expect(find.byKey(FriendsScreen.emptyKey), findsOneWidget);
    expect(find.byKey(FriendsScreen.findPeopleKey), findsNothing);
    expect(find.text('Find people'), findsNothing);
  });

  testWidgets('both ways to Find people call onFindPeople', (tester) async {
    var opened = 0;
    remote.listing(const []);
    await tester.pumpWidget(harness(onFindPeople: (_) => opened++));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(FriendsScreen.findPeopleKey));
    expect(opened, 1);
    expect(
      tester
          .widget<IconButton>(find.byKey(FriendsScreen.findPeopleKey))
          .tooltip,
      'Find people',
    );

    await tester.tap(
      find.descendant(
        of: find.byKey(FriendsScreen.emptyKey),
        matching: find.text('Find people'),
      ),
    );
    expect(opened, 2);
  });

  testWidgets('a refused withdraw says it changed meanwhile, and shows how it '
      'stands', (tester) async {
    remote
      ..listing(_everyone)
      ..onWithdraw = (_) async {
        // Erin declined it meanwhile.
        remote.listing([
          for (final row in _everyone)
            if (row.id != 's_erin') row,
          _sentTo(_erin).copyWith(status: FriendshipStatus.declined),
        ]);
        throw refused(400);
      };
    await tester.pumpWidget(harness(tab: FriendsTab.sent));
    await tester.pumpAndSettle();

    await tester.tap(action(FriendVerb.withdraw, 's_erin'));
    await tester.pumpAndSettle();

    expect(
      outcome('That changed meanwhile.'),
      findsOneWidget,
    );
    expect(writes(), ['withdraw(s_erin)']);
    expect(remote.calls.last, 'fetchFriendships(1, 100)');
    expect(find.byKey(FriendsScreen.rowKey('s_erin')), findsNothing);
  });

  testWidgets('a withdraw refused because they accepted says you are friends', (
    tester,
  ) async {
    remote
      ..listing(_everyone)
      ..onWithdraw = (_) async {
        remote.listing([
          for (final row in _everyone)
            if (row.id != 's_erin') row,
          _sentTo(_erin).copyWith(status: FriendshipStatus.accepted),
        ]);
        throw refused(409);
      };
    await tester.pumpWidget(harness(tab: FriendsTab.sent));
    await tester.pumpAndSettle();

    await tester.tap(action(FriendVerb.withdraw, 's_erin'));
    await tester.pumpAndSettle();

    expect(outcome("You're already friends with erin."), findsOneWidget);
    expect(find.text('Friends (4)'), findsOneWidget);
  });

  // An answer to an action on a row of a list of any length: in the page's
  // footer, always built and on screen, wherever the user scrolled to, not
  // above the tabs (STYLE_GUIDE, "Error and outcome surfaces").
  testWidgets('a failed Remove far down the list is said in the footer, on '
      'screen', (tester) async {
    final many = [
      for (var i = 0; i < 40; i++)
        _friendWith(
          UserSummary(id: 'u_$i', username: 'friend_${'$i'.padLeft(2, '0')}'),
          addedDay: 1,
        ),
    ];
    remote
      ..listing(many)
      ..onRemove = (_) async => throw transient();
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    final remove = action(FriendVerb.remove, 'f_friend_34');
    await tester.scrollUntilVisible(
      remove,
      200,
      scrollable: find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.ensureVisible(remove);
    await tester.pumpAndSettle();
    await tester.tap(remove);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(FriendsScreen.confirmKey));
    await tester.pumpAndSettle();

    final banner = find.byKey(FriendsScreen.outcomeKey);
    expect(
      find.descendant(of: find.byType(BgePinnedFooter), matching: banner),
      findsOneWidget,
    );
    final screen =
        Offset.zero & tester.view.physicalSize / tester.view.devicePixelRatio;
    expect(screen.contains(tester.getRect(banner).topLeft), isTrue);
    expect(screen.contains(tester.getRect(banner).bottomRight), isTrue);
    expect(
      outcome("Couldn't reach the server. Try again in a minute."),
      findsOneWidget,
    );
    expect(find.byKey(FriendsScreen.rowKey('f_friend_34')), findsOneWidget);
  });

  testWidgets('a failed action says to try again, and the row stays', (
    tester,
  ) async {
    remote
      ..listing(_everyone)
      ..onWithdraw = (_) async => throw transient();
    await tester.pumpWidget(harness(tab: FriendsTab.sent));
    await tester.pumpAndSettle();

    await tester.tap(action(FriendVerb.withdraw, 's_erin'));
    await tester.pumpAndSettle();

    expect(
      outcome("Couldn't reach the server. Try again in a minute."),
      findsOneWidget,
    );
    expect(find.byKey(FriendsScreen.rowKey('s_erin')), findsOneWidget);
    expect(
      tester
          .widget<ButtonStyleButton>(action(FriendVerb.withdraw, 's_erin'))
          .onPressed,
      isNotNull,
    );
  });

  group('a list that could not be read again', () {
    /// The store holds [_everyone] already, as another screen left it, and
    /// the read the screen makes as it opens fails.
    Future<void> openStale(WidgetTester tester) async {
      // Tall enough to build every row under the banner.
      useViewSize(tester, const Size(800, 1400));
      remote.listing(_everyone);
      await store.refresh();
      remote.onFetchFriendships = (_, _) async => throw transient();
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();
    }

    testWidgets('keeps the list and says it may be out of date', (
      tester,
    ) async {
      await openStale(tester);

      expect(find.byKey(FriendsScreen.staleKey), findsOneWidget);
      expect(
        find.text(
          "This list may be out of date \u{2014} we couldn't refresh it.",
        ),
        findsOneWidget,
      );
      expect(shown(tester), ['u_alice', 'u_bob', 'u_carol']);
    });

    testWidgets('its retry stays, busy, through the read, then goes', (
      tester,
    ) async {
      await openStale(tester);
      final read = Completer<PaginatedResult<Friendship>>();
      remote.onFetchFriendships = (_, _) => read.future;

      await tester.tap(find.byKey(FriendsScreen.retryKey));
      await tester.pump();

      expect(find.byKey(FriendsScreen.staleKey), findsOneWidget);
      expect(find.byKey(FriendsScreen.retryKey), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(FriendsScreen.staleKey),
          matching: find.text('Refreshing\u{2026}'),
        ),
        findsWidgets,
      );

      read.complete(pageOf(_everyone));
      await tester.pumpAndSettle();
      expect(find.byKey(FriendsScreen.staleKey), findsNothing);
    });

    testWidgets('a retry that fails again leaves it at rest', (tester) async {
      await openStale(tester);

      await tester.tap(find.byKey(FriendsScreen.retryKey));
      await tester.pumpAndSettle();

      expect(find.byKey(FriendsScreen.staleKey), findsOneWidget);
      expect(find.text('Refreshing\u{2026}'), findsNothing);
    });

    testWidgets('focus on its retry goes to the heading as it goes', (
      tester,
    ) async {
      await openStale(tester);
      final retry = find.byKey(FriendsScreen.retryKey);
      // Through a row's action first, so the page's focus history has one
      // to fall back to.
      await _walkTo(tester, action(FriendVerb.remove, 'f_alice'));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      for (var i = 0; i < 10 && !_focusNodeOf(tester, retry).hasFocus; i++) {
        await _pressKey(tester, LogicalKeyboardKey.tab);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(_focusNodeOf(tester, retry).hasFocus, isTrue);
      remote.listing(_everyone);

      await _pressKey(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(find.byKey(FriendsScreen.staleKey), findsNothing);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'FriendsScreen.heading',
      );
    });
  });

  group('the tab in the location', () {
    testWidgets('opens on the tab it names', (tester) async {
      remote.listing(_everyone);
      await tester.pumpWidget(harness(tab: FriendsTab.sent));
      await tester.pumpAndSettle();

      expect(shown(tester), ['u_erin']);
      expect(
        tester.getSemantics(find.byKey(FriendsScreen.tabKey(FriendsTab.sent))),
        isSemantics(isSelected: true, hasSelectedState: true),
      );
    });

    testWidgets('reports each tab the user chooses', (tester) async {
      final chosen = <FriendsTab>[];
      remote.listing(_everyone);
      await tester.pumpWidget(
        harness(onTabChanged: (_, tab) => chosen.add(tab)),
      );
      await tester.pumpAndSettle();

      await openTab(tester, FriendsTab.incoming);
      await openTab(tester, FriendsTab.incoming);
      await openTab(tester, FriendsTab.friends);

      expect(chosen, [FriendsTab.incoming, FriendsTab.friends]);
    });

    testWidgets('moves to a tab a later location names, and reports none', (
      tester,
    ) async {
      final chosen = <FriendsTab>[];
      remote.listing(_everyone);
      await tester.pumpWidget(
        harness(onTabChanged: (_, tab) => chosen.add(tab)),
      );
      await tester.pumpAndSettle();

      await tester.pumpWidget(
        harness(
          tab: FriendsTab.incoming,
          onTabChanged: (_, tab) => chosen.add(tab),
        ),
      );
      await tester.pumpAndSettle();

      expect(shown(tester), ['u_dave']);
      expect(chosen, isEmpty);
    });
  });

  group('focus as an action lands', () {
    final dismiss = find.widgetWithText(TextButton, 'Dismiss');

    testWidgets('a Withdraw by keyboard hands focus to the Dismiss, and that '
        'to the heading, with no other request withdrawn', (tester) async {
      remote
        ..listing([..._everyone, _sentTo(_frank, day: 2)])
        ..onWithdraw = (id) async =>
            (id == 's_erin' ? _sentTo(_erin) : _sentTo(_frank, day: 2))
                .copyWith(status: FriendshipStatus.withdrawn);
      await tester.pumpWidget(harness(tab: FriendsTab.sent));
      await tester.pumpAndSettle();

      // Frank's is newer, so it comes first: Erin's is the last stop.
      await _walkTo(tester, action(FriendVerb.withdraw, 's_erin'));
      await _pressKey(tester, LogicalKeyboardKey.enter);
      await _pumpHandOff(tester);
      expect(_focusNodeOf(tester, dismiss).hasPrimaryFocus, isTrue);

      await _pressKey(tester, LogicalKeyboardKey.enter);
      await _pumpHandOff(tester);
      expect(dismiss, findsNothing);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'FriendsScreen.heading',
      );

      await _pressKey(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(writes(), ['withdraw(s_erin)']);
    });

    testWidgets('a Remove opened by keyboard and confirmed hands focus to '
        'the Dismiss', (
      tester,
    ) async {
      remote
        ..listing(_everyone)
        ..onRemove = (_) async {};
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();

      await _walkTo(tester, action(FriendVerb.remove, 'f_bob_b'));
      await _pressKey(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(FriendsScreen.confirmKey));
      await tester.pumpAndSettle();

      expect(writes(), ['remove(f_bob_b)']);
      expect(_focusNodeOf(tester, dismiss).hasPrimaryFocus, isTrue);
    });

    // Its own press made it wait, so it stays enabled and ignores presses,
    // as the refresh banner's retry does, rather than handing its focus to
    // a park (STYLE_GUIDE §5, #607).
    testWidgets('the action pressed keeps its own focus while its row '
        'waits, and takes no second press', (tester) async {
      final answer = Completer<Friendship>();
      remote
        ..listing(_everyone)
        ..onAccept = (_) => answer.future;
      await tester.pumpWidget(harness(tab: FriendsTab.incoming));
      await tester.pumpAndSettle();
      final accept = action(FriendVerb.accept, 'i_dave');

      await _walkTo(tester, accept);
      await _pressKey(tester, LogicalKeyboardKey.enter);
      await tester.pump();
      await _pressKey(tester, LogicalKeyboardKey.enter);
      await tester.pump();

      expect(_focusNodeOf(tester, accept).hasPrimaryFocus, isTrue);
      expect(writes(), ['accept(i_dave)']);
      expect(
        tester
            .widget<ButtonStyleButton>(action(FriendVerb.decline, 'i_dave'))
            .onPressed,
        isNull,
      );

      answer.complete(
        _incomingFrom(_dave).copyWith(status: FriendshipStatus.accepted),
      );
      await _pumpHandOff(tester);
    });

    testWidgets('a failed action keeps its focus', (tester) async {
      remote
        ..listing(_everyone)
        ..onWithdraw = (_) async => throw transient();
      await tester.pumpWidget(harness(tab: FriendsTab.sent));
      await tester.pumpAndSettle();

      await _walkTo(tester, action(FriendVerb.withdraw, 's_erin'));
      await _pressKey(tester, LogicalKeyboardKey.enter);
      await _pumpHandOff(tester);

      expect(dismiss, findsOneWidget);
      expect(
        _focusNodeOf(
          tester,
          action(FriendVerb.withdraw, 's_erin'),
        ).hasPrimaryFocus,
        isTrue,
      );
    });
  });

  testWidgets('an answer that says what the last said is a new banner, and '
      'focus on the Dismiss stays', (tester) async {
    remote
      ..listing([..._everyone, _sentTo(_frank, day: 2)])
      ..onWithdraw = (_) async => throw transient();
    await tester.pumpWidget(harness(tab: FriendsTab.sent));
    await tester.pumpAndSettle();
    await tester.tap(action(FriendVerb.withdraw, 's_erin'));
    await tester.pumpAndSettle();
    final first = tester.state(
      find.byKey(FriendsScreen.outcomeKey),
    );
    final dismiss = find.widgetWithText(TextButton, 'Dismiss');
    await _walkTo(tester, dismiss);

    // A touch, which leaves keyboard focus where it is.
    await tester.tap(action(FriendVerb.withdraw, 's_frank'));
    await tester.pumpAndSettle();

    expect(writes(), ['withdraw(s_erin)', 'withdraw(s_frank)']);
    expect(
      tester.state(find.byKey(FriendsScreen.outcomeKey)),
      isNot(same(first)),
    );
    expect(_focusNodeOf(tester, dismiss).hasPrimaryFocus, isTrue);
  });

  // At the default text scale, and at BgeTextScale.maxScaleFactor, the
  // largest the shell lets through.
  for (final scale in [1.0, BgeTextScale.maxScaleFactor]) {
    testWidgets('fits a 320-wide screen at text scale $scale', (tester) async {
      useViewSize(tester, const Size(320, 640));
      remote.listing([
        ..._everyone,
        for (var i = 0; i < 12; i++)
          _incomingFrom(
            UserSummary(
              id: 'u_long_$i',
              username: 'a_very_long_username_for_testing_$i',
              displayName: 'Maximiliana Konstantinopoulou-Wetherby $i',
            ),
          ),
      ]);
      await tester.pumpWidget(harness(textScaler: TextScaler.linear(scale)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      for (final tab in FriendsTab.values) {
        await openTab(tester, tab);
        expect(tester.takeException(), isNull, reason: '$tab');
      }
      expect(find.text('Incoming (13)'), findsOneWidget);
    });
  }

  group('accessibility audit', () {
    /// FriendsScreen over the fake as [seed] leaves it; `build` runs before
    /// the first read, so the state is chosen here.
    Widget Function(ThemeData) screenWith(
      void Function() seed, {
      ValueListenable<bool>? offline,
      FriendsTab tab = FriendsTab.friends,
      void Function(BuildContext context)? onFindPeople,
    }) => (theme) {
      seed();
      return harness(
        theme: theme,
        offline: offline,
        tab: tab,
        onFindPeople: onFindPeople,
      );
    };

    void everyone() => remote.listing(_everyone);

    for (final tab in FriendsTab.values) {
      auditScreen(
        'ready, on ${tab.name}',
        build: screenWith(everyone, tab: tab, onFindPeople: (_) {}),
        arrange: (tester) async {
          await tester.pumpAndSettle();
          expect(find.byType(PersonRow), findsWidgets);
        },
      );
    }

    auditScreen(
      'empty',
      build: screenWith(() => remote.listing(const []), onFindPeople: (_) {}),
      arrange: (tester) async {
        await tester.pumpAndSettle();
        expect(find.byKey(FriendsScreen.emptyKey), findsOneWidget);
      },
    );

    auditScreen(
      'error',
      build: screenWith(
        () => remote.onFetchFriendships = (_, _) async => throw transient(),
      ),
      arrange: (tester) async {
        await tester.pumpAndSettle();
        expect(find.byKey(FriendsScreen.errorKey), findsOneWidget);
      },
    );

    auditScreen(
      'offline',
      build: (theme) {
        final offline = ValueNotifier(true);
        addTearDown(offline.dispose);
        return screenWith(
          everyone,
          offline: offline,
          tab: FriendsTab.incoming,
        )(theme);
      },
      arrange: (tester) async {
        await tester.pumpAndSettle();
        expect(find.text(_onlineOnlyCopy), findsWidgets);
      },
    );

    auditScreen(
      'an outcome and a stale list',
      build: screenWith(() {
        remote
          ..listing(_everyone)
          ..onWithdraw = (_) async {
            remote.onFetchFriendships = (_, _) async => throw transient();
            throw refused(400);
          };
      }, tab: FriendsTab.sent),
      arrange: (tester) async {
        await tester.pumpAndSettle();
        await tester.tap(action(FriendVerb.withdraw, 's_erin'));
        await tester.pumpAndSettle();
        expect(find.byKey(FriendsScreen.outcomeKey), findsOneWidget);
        expect(find.byKey(FriendsScreen.staleKey), findsOneWidget);
      },
    );

    // The first read never answers, so the spinner never stops.
    auditScreen(
      'loading',
      build: screenWith(() {
        final read = Completer<PaginatedResult<Friendship>>();
        addTearDown(() => read.complete(pageOf(const <Friendship>[])));
        remote.onFetchFriendships = (_, _) => read.future;
      }),
      arrange: (tester) async {
        await tester.pump();
        expect(find.byKey(FriendsScreen.loadingKey), findsOneWidget);
      },
      settle: false,
    );
  });
}
