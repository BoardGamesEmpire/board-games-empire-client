import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/bloc/household_member_actions_state.dart';
import 'package:household/src/members/send_member_request.dart';

/// What to tell the person about [outcome], a request to delete the household
/// that did not go through (#477).
///
/// Worded from the result alone. The server's error bodies carry no stable
/// code yet (BoardGamesEmpire/board-games-empire-backend#822), and their own
/// `message` is never shown: the server translates it, and it may not be in
/// the app's language.
String deleteFailureMessage(
  HouseholdLocalizations l10n,
  MemberRequestOutcome outcome,
) => switch (outcome.result) {
  HouseholdMemberActionResult.gone => l10n.householdDeleteGone,
  HouseholdMemberActionResult.refused => l10n.householdDeleteRefused,
  // Failed, and a done that should never reach here.
  _ => l10n.householdDeleteFailed,
};
