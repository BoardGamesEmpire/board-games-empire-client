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
import 'package:user_search/user_search.dart';

import '../support/fake_friendship_remote.dart';
import '../support/fake_user_remote.dart';

const _onlineOnlyCopy = "Available when you're online";
const _notReadyCopy =
    "Available once we've checked who you're already friends with";

const _me = UserSummary(id: me, username: 'me');

/// Nothing between you.
const _ana = UserSummary(
  id: 'u_ana',
  username: 'ana',
  displayName: 'Ana Silva',
);

/// You sent them a friend request.
const _dan = UserSummary(id: 'u_dan', username: 'dan');

/// They sent you one.
const _hana = UserSummary(
  id: 'u_hana',
  username: 'hana_h',
  displayName: 'Hana',
);

/// They declined yours, which is no relationship (#1212).
const _ivan = UserSummary(id: 'u_ivan', username: 'ivan');

/// You're friends.
const _jana = UserSummary(id: 'u_jana', username: 'jana');

/// A block, on one side or the other.
const _nan = UserSummary(id: 'u_nan', username: 'nan');

/// Everyone a search for "an" finds, as the server sorts them, by username.
const List<UserSummary> _found = [_ana, _dan, _hana, _ivan, _jana, _nan];

Friendship _row(
  String id, {
  required UserSummary requester,
  required UserSummary addressee,
  FriendshipStatus status = FriendshipStatus.pending,
}) => Friendship(
  id: id,
  requester: requester,
  addressee: addressee,
  status: status,
  createdAt: DateTime.utc(2026, 11),
  updatedAt: DateTime.utc(2026, 11),
);

final Friendship _toDan = _row('s_dan', requester: _me, addressee: _dan);
final Friendship _fromHana = _row('i_hana', requester: _hana, addressee: _me);

/// The session's friendships: one with each of [_found] but Ana.
final List<Friendship> _friendships = [
  _toDan,
  _fromHana,
  _row(
    'd_ivan',
    requester: _me,
    addressee: _ivan,
    status: FriendshipStatus.declined,
  ),
  _row(
    'f_jana',
    requester: _jana,
    addressee: _me,
    status: FriendshipStatus.accepted,
  ),
  _row(
    'b_nan',
    requester: _nan,
    addressee: _me,
    status: FriendshipStatus.blocked,
  ),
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

/// The Find people page (#1212): a search for people on the server, each
/// found with where you stand with them and what can be done about it.
void main() {
  late FakeFriendshipRemote friendships;
  late FriendshipStore store;
  late FakeUserRemote users;

  setUp(() {
    friendships = FakeFriendshipRemote()..listing(_friendships);
    store = FriendshipStore(remote: friendships, userId: me);
    users = FakeUserRemote()..onSearchUsers = (_) async => found(_found);
  });

  tearDown(() => store.dispose());

  Widget harness({
    ThemeData? theme,
    ValueListenable<bool>? offline,
    TextScaler? textScaler,
  }) => MaterialApp(
    theme: theme ?? BgeTheme.light(),
    localizationsDelegates: const [
      ...FriendsLocalizations.localizationsDelegates,
      UserSearchLocalizations.delegate,
    ],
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
    home: FindPeopleScreen(store: store, users: users),
  );

  /// The page in a view of [size], by default tall enough to build every
  /// row [_found] makes.
  Future<void> open(
    WidgetTester tester, {
    ValueListenable<bool>? offline,
    TextScaler? textScaler,
    Size size = const Size(800, 1400),
  }) async {
    useViewSize(tester, size);
    await tester.pumpWidget(harness(offline: offline, textScaler: textScaler));
    await tester.pumpAndSettle();
  }

  /// Types [query] into the search and waits out its pause.
  Future<void> search(WidgetTester tester, String query) async {
    await tester.enterText(find.byKey(FindPeopleScreen.searchFieldKey), query);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
  }

  /// The people the rows show, in order.
  List<String> shown(WidgetTester tester) => [
    for (final row in tester.widgetList<PersonRow>(find.byType(PersonRow)))
      row.person.id,
  ];

  /// [matching] within the row for [userId].
  Finder inRow(String userId, Finder matching) => find.descendant(
    of: find.byKey(FindPeopleScreen.rowKey(userId)),
    matching: matching,
  );

  Finder action(FriendVerb verb, String userId) =>
      find.byKey(FindPeopleScreen.actionKey(verb, userId));

  /// Every button on [userId]'s row.
  Finder buttonsIn(String userId) =>
      inRow(userId, find.bySubtype<ButtonStyleButton>());

  VoidCallback? onPressed(WidgetTester tester, Finder button) =>
      tester.widget<ButtonStyleButton>(button).onPressed;

  Finder outcome(String text) => find.descendant(
    of: find.byKey(FindPeopleScreen.outcomeKey),
    matching: find.text(text),
  );

  int? childCount(WidgetTester tester) => tester
      .widget<CustomScrollView>(find.byType(CustomScrollView))
      .semanticChildCount;

  List<String> writes() => [
    for (final call in friendships.calls)
      if (!call.startsWith('fetch')) call,
  ];

  List<String> reads() => [
    for (final call in friendships.calls)
      if (call.startsWith('fetch')) call,
  ];

  testWidgets('searches nothing until two characters are typed', (
    tester,
  ) async {
    await open(tester);
    expect(find.text('Find people'), findsOneWidget);
    expect(find.text('Search by name or username'), findsOneWidget);
    expect(find.text('Type at least 2 characters'), findsOneWidget);
    expect(find.byType(PersonRow), findsNothing);

    await search(tester, 'a');

    expect(users.calls, isEmpty);
    expect(find.byType(PersonRow), findsNothing);
    expect(childCount(tester), isNull);
  });

  testWidgets('typing "an" shows each person with where you stand with '
      'them, and what can be done about it', (tester) async {
    await open(tester);

    await search(tester, 'an');

    expect(users.calls, ['searchUsers(an)']);
    expect(shown(tester), [for (final user in _found) user.id]);
    expect(childCount(tester), _found.length);
    expect(find.byType(BgeOutlinedRow), findsNWidgets(_found.length));
    // The name, and the username under it only where a name is shown.
    expect(inRow('u_ana', find.text('Ana Silva')), findsOneWidget);
    expect(inRow('u_ana', find.text('ana')), findsOneWidget);

    // Nothing between you: Add friend, and no status.
    expect(buttonsIn('u_ana'), findsOneWidget);
    expect(
      tester.widget(action(FriendVerb.send, 'u_ana')),
      isA<FilledButton>(),
    );
    expect(onPressed(tester, action(FriendVerb.send, 'u_ana')), isNotNull);
    expect(
      tester.widget<PersonRow>(inRow('u_ana', find.byType(PersonRow))).status,
      isNull,
    );

    expect(inRow('u_dan', find.text('Friend request sent')), findsOneWidget);
    expect(buttonsIn('u_dan'), findsOneWidget);
    expect(
      tester.widget(action(FriendVerb.withdraw, 'u_dan')),
      isA<TextButton>(),
    );

    expect(
      inRow('u_hana', find.text('Sent you a friend request')),
      findsOneWidget,
    );
    expect(buttonsIn('u_hana'), findsOneWidget);
    expect(
      tester.widget(action(FriendVerb.accept, 'u_hana')),
      isA<FilledButton>(),
    );

    // A declined request is no relationship: either side may ask again.
    expect(buttonsIn('u_ivan'), findsOneWidget);
    expect(action(FriendVerb.send, 'u_ivan'), findsOneWidget);

    expect(inRow('u_jana', find.text('Friends')), findsOneWidget);
    expect(buttonsIn('u_jana'), findsNothing);

    expect(
      inRow('u_nan', find.text('Not taking friend requests')),
      findsOneWidget,
    );
    expect(buttonsIn('u_nan'), findsNothing);

    // Each action names whom it is for, starting with its visible words.
    expect(
      tester.getSemantics(action(FriendVerb.send, 'u_ana')),
      isSemantics(label: 'Add friend: Ana Silva', isButton: true),
    );
    expect(
      tester.getSemantics(action(FriendVerb.accept, 'u_hana')),
      isSemantics(label: "Accept Hana's friend request", isButton: true),
    );
    expect(
      tester.getSemantics(action(FriendVerb.withdraw, 'u_dan')),
      isSemantics(label: 'Withdraw your friend request to dan', isButton: true),
    );
    expect(writes(), isEmpty);
  });

  testWidgets('Add friend sends a friend request, and the row turns to '
      '"Friend request sent" with Withdraw', (tester) async {
    friendships.onSendRequest = (addresseeId) async =>
        _row('s_ana', requester: _me, addressee: _ana);
    await open(tester);
    await search(tester, 'an');

    await tester.tap(action(FriendVerb.send, 'u_ana'));
    await tester.pumpAndSettle();

    expect(writes(), ['sendRequest(u_ana)']);
    expect(inRow('u_ana', find.text('Friend request sent')), findsOneWidget);
    expect(action(FriendVerb.send, 'u_ana'), findsNothing);
    expect(onPressed(tester, action(FriendVerb.withdraw, 'u_ana')), isNotNull);
    expect(outcome('Friend request sent to Ana Silva.'), findsOneWidget);
    // An answer to an action on a list of any length: in the page's footer,
    // always built and on screen, not above the results (STYLE_GUIDE §4).
    expect(
      find.descendant(
        of: find.byType(BgePinnedFooter),
        matching: find.byKey(FindPeopleScreen.outcomeKey),
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('Dismiss'));
    await tester.pumpAndSettle();
    expect(find.byKey(FindPeopleScreen.outcomeKey), findsNothing);
  });

  testWidgets('Withdraw sends withdraw at once, never remove', (tester) async {
    friendships.onWithdraw = (_) async =>
        _toDan.copyWith(status: FriendshipStatus.withdrawn);
    await open(tester);
    await search(tester, 'an');

    await tester.tap(action(FriendVerb.withdraw, 'u_dan'));
    await tester.pump();
    expect(find.byType(AlertDialog), findsNothing);
    await tester.pumpAndSettle();

    expect(writes(), ['withdraw(s_dan)']);
    expect(outcome('Withdrew your friend request to dan.'), findsOneWidget);
    // No relationship left, so a request can be sent again.
    expect(inRow('u_dan', find.text('Friend request sent')), findsNothing);
    expect(onPressed(tester, action(FriendVerb.send, 'u_dan')), isNotNull);
  });

  testWidgets('Accept on a received request makes the row "Friends"', (
    tester,
  ) async {
    friendships.onAccept = (_) async =>
        _fromHana.copyWith(status: FriendshipStatus.accepted);
    await open(tester);
    await search(tester, 'an');

    await tester.tap(action(FriendVerb.accept, 'u_hana'));
    await tester.pumpAndSettle();

    expect(writes(), ['accept(i_hana)']);
    expect(inRow('u_hana', find.text('Friends')), findsOneWidget);
    expect(buttonsIn('u_hana'), findsNothing);
    expect(outcome('You and Hana are now friends.'), findsOneWidget);
  });

  testWidgets("a 403 says they aren't taking friend requests", (tester) async {
    friendships.onSendRequest = (_) async => throw refused(403);
    await open(tester);
    await search(tester, 'an');

    await tester.tap(action(FriendVerb.send, 'u_ana'));
    await tester.pumpAndSettle();

    expect(outcome("Ana Silva isn't taking friend requests."), findsOneWidget);
    expect(writes(), ['sendRequest(u_ana)']);
    // Nothing to read again: the list hasn't changed.
    expect(reads(), hasLength(1));
  });

  testWidgets('a 400 reads the list again and says you are already friends', (
    tester,
  ) async {
    friendships.onSendRequest = (_) async {
      // Ana sent one meanwhile, and it was accepted elsewhere.
      friendships.listing([
        ..._friendships,
        _row(
          'f_ana',
          requester: _ana,
          addressee: _me,
          status: FriendshipStatus.accepted,
        ),
      ]);
      throw refused(400);
    };
    await open(tester);
    await search(tester, 'an');

    await tester.tap(action(FriendVerb.send, 'u_ana'));
    await tester.pumpAndSettle();

    expect(outcome("You're already friends with Ana Silva."), findsOneWidget);
    expect(reads(), hasLength(2));
    expect(friendships.calls.last, 'fetchFriendships(1, 100)');
    expect(inRow('u_ana', find.text('Friends')), findsOneWidget);
    expect(buttonsIn('u_ana'), findsNothing);
  });

  testWidgets('a failed action says to try again, and the row keeps its '
      'action', (tester) async {
    friendships.onSendRequest = (_) async => throw transient();
    await open(tester);
    await search(tester, 'an');

    await tester.tap(action(FriendVerb.send, 'u_ana'));
    await tester.pumpAndSettle();

    expect(
      outcome("Couldn't reach the server. Try again in a minute."),
      findsOneWidget,
    );
    expect(onPressed(tester, action(FriendVerb.send, 'u_ana')), isNotNull);
  });

  group('while the friendships could not be read', () {
    /// The page, open over a store whose every read fails, with "an"
    /// searched.
    Future<void> openFailed(WidgetTester tester) async {
      friendships.onFetchFriendships = (_, _) async => throw transient();
      await open(tester);
      await search(tester, 'an');
    }

    testWidgets('a banner says so, and every action stays disabled with no '
        'status, saying why', (tester) async {
      await openFailed(tester);

      expect(find.byKey(FindPeopleScreen.friendsErrorKey), findsOneWidget);
      expect(
        find.text("Couldn't check who you're already friends with."),
        findsOneWidget,
      );
      // Nobody's relation is known, so each row offers Add friend, disabled,
      // and says nothing of where you stand.
      for (final user in _found) {
        expect(buttonsIn(user.id), findsOneWidget, reason: user.id);
        expect(
          onPressed(tester, action(FriendVerb.send, user.id)),
          isNull,
          reason: user.id,
        );
        expect(
          tester.widget<PersonRow>(inRow(user.id, find.byType(PersonRow))),
          isA<PersonRow>().having((row) => row.status, 'status', isNull),
        );
      }
      expect(
        tester.getSemantics(action(FriendVerb.send, 'u_jana')),
        isSemantics(
          label: 'Add friend: jana',
          hint: _notReadyCopy,
          isButton: true,
          isEnabled: false,
          hasTapAction: false,
        ),
      );

      // Jana is a friend already: nothing is sent.
      await tester.tap(
        action(FriendVerb.send, 'u_jana'),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(writes(), isEmpty);
    });

    testWidgets('its retry stays, busy, through the read, then the rows say '
        'where you stand', (tester) async {
      await openFailed(tester);
      final read = Completer<PaginatedResult<Friendship>>();
      friendships.onFetchFriendships = (_, _) => read.future;

      await tester.tap(find.byKey(FindPeopleScreen.retryKey));
      await tester.pump();

      expect(find.byKey(FindPeopleScreen.friendsErrorKey), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(FindPeopleScreen.friendsErrorKey),
          matching: find.text('Refreshing\u{2026}'),
        ),
        findsWidgets,
      );
      expect(onPressed(tester, action(FriendVerb.send, 'u_ana')), isNull);

      read.complete(pageOf(_friendships));
      await tester.pumpAndSettle();

      expect(find.byKey(FindPeopleScreen.friendsErrorKey), findsNothing);
      expect(onPressed(tester, action(FriendVerb.send, 'u_ana')), isNotNull);
      expect(inRow('u_jana', find.text('Friends')), findsOneWidget);
      expect(buttonsIn('u_jana'), findsNothing);
    });

    testWidgets('a retry that fails again leaves it at rest', (tester) async {
      await openFailed(tester);

      await tester.tap(find.byKey(FindPeopleScreen.retryKey));
      await tester.pumpAndSettle();

      expect(find.byKey(FindPeopleScreen.friendsErrorKey), findsOneWidget);
      expect(find.text('Refreshing\u{2026}'), findsNothing);
      expect(onPressed(tester, action(FriendVerb.send, 'u_ana')), isNull);
    });

    testWidgets('focus on its retry goes to the heading as it goes', (
      tester,
    ) async {
      await openFailed(tester);
      final retry = find.byKey(FindPeopleScreen.retryKey);
      await _walkTo(tester, retry);
      friendships.listing(_friendships);

      await _pressKey(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(find.byKey(FindPeopleScreen.friendsErrorKey), findsNothing);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'FindPeopleScreen.heading',
      );
    });
  });

  group('when a read fails after the friendships were read', () {
    /// The page, open over a store that read the friendships once and
    /// fails every read since, with "an" searched.
    Future<void> openStale(WidgetTester tester) async {
      await store.refresh();
      friendships.onFetchFriendships = (_, _) async => throw transient();
      await open(tester);
      await search(tester, 'an');
    }

    testWidgets('a banner says where you stand may be out of date, and the '
        'rows still say it and offer its action', (tester) async {
      await openStale(tester);

      expect(find.byKey(FindPeopleScreen.friendsErrorKey), findsOneWidget);
      expect(
        find.text(
          "Who you're friends with may be out of date \u{2014} we couldn't "
          'check again.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(FindPeopleScreen.retryKey), findsOneWidget);
      expect(inRow('u_jana', find.text('Friends')), findsOneWidget);
      expect(onPressed(tester, action(FriendVerb.send, 'u_ana')), isNotNull);
    });

    testWidgets('its retry stays, busy, through the read, and goes when the '
        'read lands', (tester) async {
      await openStale(tester);
      final read = Completer<PaginatedResult<Friendship>>();
      friendships.onFetchFriendships = (_, _) => read.future;

      await tester.tap(find.byKey(FindPeopleScreen.retryKey));
      await tester.pump();

      expect(
        find.descendant(
          of: find.byKey(FindPeopleScreen.friendsErrorKey),
          matching: find.text('Refreshing\u{2026}'),
        ),
        findsWidgets,
      );

      read.complete(pageOf(_friendships));
      await tester.pumpAndSettle();

      expect(find.byKey(FindPeopleScreen.friendsErrorKey), findsNothing);
    });
  });

  testWidgets('no banner while the friendships are still being read, and '
      'the actions wait for them', (tester) async {
    final read = Completer<PaginatedResult<Friendship>>();
    friendships.onFetchFriendships = (_, _) => read.future;
    useViewSize(tester, const Size(800, 1400));
    await tester.pumpWidget(harness());
    await search(tester, 'an');

    expect(find.byKey(FindPeopleScreen.friendsErrorKey), findsNothing);
    expect(onPressed(tester, action(FriendVerb.send, 'u_jana')), isNull);

    read.complete(pageOf(_friendships));
    await tester.pumpAndSettle();
    expect(buttonsIn('u_jana'), findsNothing);
    expect(onPressed(tester, action(FriendVerb.send, 'u_ana')), isNotNull);
  });

  group('more matches than the page shows', () {
    final twenty = [
      for (var i = 0; i < UserRemoteDataSource.maxSearchPageSize; i++)
        UserSummary(id: 'u_$i', username: 'an_$i'),
    ];

    Finder line(String text) => find.descendant(
      of: find.byKey(FindPeopleScreen.moreMatchesKey),
      matching: find.text(text),
      matchRoot: true,
    );

    /// The page's own scrollable, not the search field's or the footer's.
    final page = find
        .ancestor(
          of: find.byType(PersonRow).first,
          matching: find.byType(Scrollable),
        )
        .first;

    testWidgets('45 matches with 20 shown says 25 more match', (tester) async {
      users.onSearchUsers = (_) async => found(twenty, total: 45);
      await open(tester);
      await search(tester, 'an');

      await tester.scrollUntilVisible(
        find.byKey(FindPeopleScreen.moreMatchesKey),
        200,
        scrollable: page,
      );
      expect(
        line('25 more people match. Keep typing to narrow the search.'),
        findsOneWidget,
      );
      expect(childCount(tester), 20);
    });

    testWidgets('one more says one more person', (tester) async {
      users.onSearchUsers = (_) async => found(twenty, total: 21);
      await open(tester);
      await search(tester, 'an');

      await tester.scrollUntilVisible(
        find.byKey(FindPeopleScreen.moreMatchesKey),
        200,
        scrollable: page,
      );
      expect(
        line('1 more person matches. Keep typing to narrow the search.'),
        findsOneWidget,
      );
    });

    testWidgets('none when the page holds every match', (tester) async {
      await open(tester);
      await search(tester, 'an');

      expect(find.byKey(FindPeopleScreen.moreMatchesKey), findsNothing);
    });
  });

  testWidgets('the search says when it is out, failed or found no one', (
    tester,
  ) async {
    final answer = Completer<PaginatedResult<UserSummary>>();
    users.onSearchUsers = (_) => answer.future;
    await open(tester);

    await tester.enterText(find.byKey(FindPeopleScreen.searchFieldKey), 'an');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(FindPeopleScreen.loadingKey), findsOneWidget);
    expect(
      tester.getSemantics(find.byKey(FindPeopleScreen.loadingKey)),
      isSemantics(label: 'Searching\u{2026}', isLiveRegion: true),
    );

    answer.completeError(const UserRemoteTransientException('offline'));
    await tester.pumpAndSettle();
    expect(find.byKey(FindPeopleScreen.loadingKey), findsNothing);
    const failed =
        "Couldn't search. Check your connection and keep typing to try again.";
    expect(find.text(failed), findsOneWidget);
    // Said as it arrives, in place of what the last search found.
    expect(
      tester.getSemantics(find.text(failed)),
      isSemantics(label: failed, isLiveRegion: true),
    );

    users.onSearchUsers = (_) async => found(const []);
    await search(tester, 'zz');
    expect(find.text('No one found.'), findsOneWidget);
    expect(find.byType(PersonRow), findsNothing);
    expect(find.byKey(FindPeopleScreen.moreMatchesKey), findsNothing);
  });

  testWidgets('offline disables the actions and says why once per row', (
    tester,
  ) async {
    final offline = ValueNotifier(true);
    addTearDown(offline.dispose);
    await open(tester, offline: offline);
    await search(tester, 'an');

    final offered = {
      'u_ana': FriendVerb.send,
      'u_dan': FriendVerb.withdraw,
      'u_hana': FriendVerb.accept,
      'u_ivan': FriendVerb.send,
    };
    for (final MapEntry(key: id, value: verb) in offered.entries) {
      expect(onPressed(tester, action(verb, id)), isNull, reason: id);
      expect(inRow(id, find.text(_onlineOnlyCopy)), findsOneWidget);
    }
    // A row with nothing to do says nothing of the connection.
    expect(inRow('u_jana', find.text(_onlineOnlyCopy)), findsNothing);
    expect(inRow('u_nan', find.text(_onlineOnlyCopy)), findsNothing);
    expect(find.text(_onlineOnlyCopy), findsNWidgets(offered.length));
    expect(
      tester.getSemantics(action(FriendVerb.accept, 'u_hana')),
      matchesSemantics(
        label: "Accept Hana's friend request",
        hint: _onlineOnlyCopy,
        isButton: true,
        hasEnabledState: true,
      ),
    );

    offline.value = false;
    await tester.pumpAndSettle();

    expect(find.text(_onlineOnlyCopy), findsNothing);
    for (final MapEntry(key: id, value: verb) in offered.entries) {
      expect(onPressed(tester, action(verb, id)), isNotNull, reason: id);
    }
  });

  testWidgets('a busy row keeps its action, which takes no second press, '
      'shows a spinner, and leaves the others available', (tester) async {
    final answer = Completer<Friendship>();
    friendships.onSendRequest = (_) => answer.future;
    await open(tester);
    await search(tester, 'an');

    await tester.tap(action(FriendVerb.send, 'u_ana'));
    await tester.pump();
    await tester.tap(action(FriendVerb.send, 'u_ana'));
    await tester.pump();

    expect(writes(), ['sendRequest(u_ana)']);
    // Still named, and says it is not available now.
    expect(
      tester.getSemantics(action(FriendVerb.send, 'u_ana')),
      isSemantics(
        label: 'Add friend: Ana Silva',
        isButton: true,
        isEnabled: false,
        hasTapAction: false,
      ),
    );
    expect(
      inRow('u_ana', find.byType(CircularProgressIndicator)),
      findsOneWidget,
    );
    expect(onPressed(tester, action(FriendVerb.accept, 'u_hana')), isNotNull);
    expect(
      inRow('u_hana', find.byType(CircularProgressIndicator)),
      findsNothing,
    );

    answer.complete(_row('s_ana', requester: _me, addressee: _ana));
    await tester.pumpAndSettle();
    expect(inRow('u_ana', find.text('Friend request sent')), findsOneWidget);
    expect(
      inRow('u_ana', find.byType(CircularProgressIndicator)),
      findsNothing,
    );
  });

  group('focus as an action lands', () {
    final dismiss = find.widgetWithText(TextButton, 'Dismiss');

    testWidgets('an Add friend by keyboard hands focus to the Dismiss, and '
        'that to the heading, with nothing withdrawn', (tester) async {
      final answer = Completer<Friendship>();
      friendships
        ..onSendRequest = ((_) => answer.future)
        ..onWithdraw = ((_) async => throw StateError('withdrawn'));
      await open(tester);
      await search(tester, 'an');
      final add = action(FriendVerb.send, 'u_ana');

      await _walkTo(tester, add);
      await _pressKey(tester, LogicalKeyboardKey.enter);
      await _pressKey(tester, LogicalKeyboardKey.enter);
      // The action pressed keeps its own focus while it waits, and takes no
      // second press (#607).
      expect(_focusNodeOf(tester, add).hasPrimaryFocus, isTrue);
      expect(writes(), ['sendRequest(u_ana)']);

      answer.complete(_row('s_ana', requester: _me, addressee: _ana));
      await _pumpHandOff(tester);
      // Withdraw took Add friend's place: a second Enter mustn't press it.
      expect(action(FriendVerb.withdraw, 'u_ana'), findsOneWidget);
      expect(_focusNodeOf(tester, dismiss).hasPrimaryFocus, isTrue);

      await _pressKey(tester, LogicalKeyboardKey.enter);
      await _pumpHandOff(tester);
      expect(dismiss, findsNothing);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'FindPeopleScreen.heading',
      );

      await _pressKey(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(writes(), ['sendRequest(u_ana)']);
    });

    testWidgets('a failed action keeps its focus', (tester) async {
      friendships.onSendRequest = (_) async => throw transient();
      await open(tester);
      await search(tester, 'an');
      final add = action(FriendVerb.send, 'u_ana');

      await _walkTo(tester, add);
      await _pressKey(tester, LogicalKeyboardKey.enter);
      await _pumpHandOff(tester);

      expect(dismiss, findsOneWidget);
      expect(_focusNodeOf(tester, add).hasPrimaryFocus, isTrue);
    });
  });

  // At the default text scale, and at BgeTextScale.maxScaleFactor, the
  // largest the shell lets through.
  for (final scale in [1.0, BgeTextScale.maxScaleFactor]) {
    testWidgets('fits a 320-wide screen at text scale $scale', (tester) async {
      friendships.onSendRequest = (_) async => throw refused(403);
      users.onSearchUsers = (_) async => found([
        ..._found,
        for (var i = 0; i < 12; i++)
          UserSummary(
            id: 'u_long_$i',
            username: 'a_very_long_username_for_testing_$i',
            displayName: 'Maximiliana Konstantinopoulou-Wetherby $i',
          ),
      ], total: 40);
      await open(
        tester,
        textScaler: TextScaler.linear(scale),
        size: const Size(320, 640),
      );
      await search(tester, 'an');
      expect(tester.takeException(), isNull);

      await tester.tap(action(FriendVerb.send, 'u_ana'));
      await tester.pumpAndSettle();
      expect(find.byKey(FindPeopleScreen.outcomeKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  group('accessibility audit', () {
    /// FindPeopleScreen over the fakes as [seed] leaves them; `build` runs
    /// before the first read, so the state is chosen here.
    Widget Function(ThemeData) screenWith(
      void Function() seed, {
      bool offline = false,
    }) => (theme) {
      seed();
      final notifier = offline ? ValueNotifier(true) : null;
      if (notifier != null) addTearDown(notifier.dispose);
      return harness(theme: theme, offline: notifier);
    };

    /// The fakes as `setUp` left them.
    void asSetUp() {}

    auditScreen(
      'idle',
      build: screenWith(asSetUp),
      arrange: (tester) async {
        await tester.pumpAndSettle();
        expect(find.byKey(FindPeopleScreen.searchFieldKey), findsOneWidget);
      },
    );

    auditScreen(
      'results, with every relation',
      build: screenWith(asSetUp),
      arrange: (tester) async {
        await search(tester, 'an');
        expect(find.byType(PersonRow), findsWidgets);
      },
    );

    auditScreen(
      'more matches than shown, whole page',
      build: screenWith(
        () => users.onSearchUsers = (_) async => found(_found, total: 30),
      ),
      arrange: (tester) async {
        await useWholePage(tester);
        await search(tester, 'an');
        expectWholePage(tester);
        expect(find.byKey(FindPeopleScreen.moreMatchesKey), findsOneWidget);
      },
    );

    auditScreen(
      'the friendships could not be read',
      build: screenWith(
        () =>
            friendships.onFetchFriendships = (_, _) async => throw transient(),
      ),
      arrange: (tester) async {
        await search(tester, 'an');
        expect(find.byKey(FindPeopleScreen.friendsErrorKey), findsOneWidget);
      },
    );

    auditScreen(
      'offline',
      build: screenWith(asSetUp, offline: true),
      arrange: (tester) async {
        await search(tester, 'an');
        expect(find.text(_onlineOnlyCopy), findsWidgets);
      },
    );

    auditScreen(
      'an outcome',
      build: screenWith(
        () => friendships.onSendRequest = (_) async => throw refused(403),
      ),
      arrange: (tester) async {
        await search(tester, 'an');
        await tester.tap(action(FriendVerb.send, 'u_ana'));
        await tester.pumpAndSettle();
        expect(find.byKey(FindPeopleScreen.outcomeKey), findsOneWidget);
      },
    );

    auditScreen(
      'no one found',
      build: screenWith(() => users.onSearchUsers = (_) async => found([])),
      arrange: (tester) async {
        await search(tester, 'zz');
        expect(find.text('No one found.'), findsOneWidget);
      },
    );

    // The search never answers, so the bar never stops.
    auditScreen(
      'searching',
      build: screenWith(() {
        final answer = Completer<PaginatedResult<UserSummary>>();
        addTearDown(() => answer.complete(found(const [])));
        users.onSearchUsers = (_) => answer.future;
      }),
      arrange: (tester) async {
        await tester.pump();
        await tester.enterText(
          find.byKey(FindPeopleScreen.searchFieldKey),
          'an',
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byKey(FindPeopleScreen.loadingKey), findsOneWidget);
      },
      settle: false,
    );
  });
}
