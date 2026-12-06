import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:friends/friends.dart';
import 'package:friends/src/widgets/person_row.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

const _onlineOnlyCopy = "Available when you're online";

void main() {
  const alice = UserSummary(
    id: 'u_alice',
    username: 'alice',
    displayName: 'Alice Smith',
  );
  const bob = UserSummary(id: 'u_bob', username: 'bob');

  Widget host(Widget row, {bool offline = false}) => MaterialApp(
    theme: BgeTheme.light(),
    localizationsDelegates: FriendsLocalizations.localizationsDelegates,
    supportedLocales: FriendsLocalizations.supportedLocales,
    home: Scaffold(
      body: BgeConnectivityScope(
        offline: offline,
        noticeShowing: offline,
        onlineOnlyReason: _onlineOnlyCopy,
        child: row,
      ),
    ),
  );

  Widget button(String label) => BgeOnlineOnly(
    showNote: false,
    child: TextButton(onPressed: () {}, child: Text(label)),
  );

  testWidgets('shows the name, the username under a display name, and the '
      'status', (tester) async {
    await tester.pumpWidget(
      host(const PersonRow(person: alice, status: 'Friends')),
    );

    expect(find.text('Alice Smith'), findsOneWidget);
    expect(find.text('alice'), findsOneWidget);
    expect(find.text('Friends'), findsOneWidget);
    expect(find.byType(BgeAvatar), findsOneWidget);
    expect(find.byType(BgeOutlinedRow), findsOneWidget);
  });

  testWidgets('names someone with no display name once, by username', (
    tester,
  ) async {
    await tester.pumpWidget(host(const PersonRow(person: bob)));

    expect(find.text('bob'), findsOneWidget);
  });

  testWidgets('reads the name, username and status as one node, without '
      'the avatar', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      await tester.pumpWidget(
        host(const PersonRow(person: alice, status: 'Friends')),
      );

      expect(
        tester.getSemantics(find.text('Alice Smith')),
        isSemantics(label: 'Alice Smith\nalice\nFriends'),
      );
    } finally {
      handle.dispose();
    }
  });

  testWidgets('a busy row keeps its actions and shows a spinner that says '
      'so', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      await tester.pumpWidget(
        host(PersonRow(person: alice, busy: true, actions: [button('Go')])),
      );

      expect(find.text('Go'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.bySemanticsLabel('Updating\u{2026}'), findsOneWidget);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('a row at rest shows no spinner', (tester) async {
    await tester.pumpWidget(
      host(PersonRow(person: alice, actions: [button('Go')])),
    );

    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('offline, one note says why under its actions', (tester) async {
    await tester.pumpWidget(
      host(
        PersonRow(person: alice, actions: [button('Go'), button('Stop')]),
        offline: true,
      ),
    );

    expect(find.text(_onlineOnlyCopy), findsOneWidget);
  });

  testWidgets('offline, a row with no actions says nothing', (tester) async {
    await tester.pumpWidget(
      host(const PersonRow(person: alice, status: 'Friends'), offline: true),
    );

    expect(find.text(_onlineOnlyCopy), findsNothing);
  });
}
