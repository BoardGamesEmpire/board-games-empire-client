import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/permissions/household_actions.dart';
import 'package:household/src/widgets/household_invite_tile.dart';
import 'package:invites/invites.dart';
import 'package:models/domain.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/fake_household_invite_remote.dart';

void main() {
  Widget harness({
    required Set<HouseholdInviteRowAction> actions,
    required bool busy,
    required void Function(HouseholdInviteRowAction action) onAction,
  }) => MaterialApp(
    theme: BgeTheme.light(),
    localizationsDelegates: const [
      ...HouseholdLocalizations.localizationsDelegates,
      InvitesLocalizations.delegate,
    ],
    supportedLocales: HouseholdLocalizations.supportedLocales,
    home: Scaffold(
      body: HouseholdInviteTile(
        invite: invite('i_1', status: HouseholdInviteStatus.awaitingApproval),
        actions: actions,
        busy: busy,
        onAction: onAction,
      ),
    ),
  );

  Finder button(HouseholdInviteRowAction action) =>
      find.byKey(HouseholdInviteTile.actionKey(action, 'i_1'));

  bool hasFocus(WidgetTester tester, HouseholdInviteRowAction action) =>
      Focus.of(
        tester.element(
          find.descendant(of: button(action), matching: find.byType(Text)),
        ),
      ).hasFocus;

  // What an approved invite still offers: its own sender, withdrawing it;
  // anyone else, revoking it.
  for (final left in const [
    HouseholdInviteRowAction.withdraw,
    HouseholdInviteRowAction.revoke,
  ]) {
    testWidgets('Enter on Approve, and again once the invite is approved, '
        'approves it and does not ${left.name} it (#741)', (tester) async {
      final pressed = <HouseholdInviteRowAction>[];
      Future<void> pump({required bool approved, required bool busy}) =>
          tester.pumpWidget(
            harness(
              actions: {if (!approved) HouseholdInviteRowAction.approve, left},
              busy: busy,
              onAction: pressed.add,
            ),
          );
      await pump(approved: false, busy: false);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      // Precondition.
      expect(hasFocus(tester, HouseholdInviteRowAction.approve), isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await pump(approved: false, busy: true);
      await tester.pump();
      await pump(approved: true, busy: false);
      await tester.pump();
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(pressed, [HouseholdInviteRowAction.approve]);
      expect(hasFocus(tester, left), isFalse);
    });
  }
}
