import 'package:invites/l10n/invites_localizations.dart';
import 'package:invites/src/invite_answer.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// What to tell the invitee when their [action] on an invite into [context]
/// failed with [error] (#455, #511).
///
/// Worded from the status, and from a 402's quota, as the household's
/// invite actions are. Where a status means "gone" or "can't be accepted",
/// the words name the invite's kind, because the server's reasons differ: an
/// event invite is gone when its event was deleted, and refused when the
/// invitee already attends. The body's own `message` is never shown: the
/// server translates it, and it may not be in the app's language.
String inviteAnswerMessage(
  InvitesLocalizations l10n,
  InviteAnswer action,
  Object error, {
  required InviteContext context,
}) => switch (error) {
  // The server answered and refused the session (#484), so "couldn't reach
  // the server" would be false.
  InviteTransientException(statusCode: 401) => l10n.inviteErrorUnexpected,
  InviteTransientException() => l10n.inviteErrorOffline,
  InviteRefusedException(:final statusCode, :final quota) => _refusal(
    l10n,
    action,
    context,
    statusCode!,
    quota,
  ),
  _ => l10n.inviteErrorUnexpected,
};

String _refusal(
  InvitesLocalizations l10n,
  InviteAnswer action,
  InviteContext context,
  int status,
  InviteQuota? quota,
) => switch (status) {
  410 => l10n.inviteErrorExpired,
  404 => switch (context) {
    HouseholdInviteContext() => l10n.inviteErrorGoneHousehold,
    EventInviteContext() => l10n.inviteErrorGoneEvent,
    UnknownInviteContext() => l10n.inviteErrorGone,
  },
  // The one limit an answer meets is the household's member cap, on an
  // accept. An answer is never counted against a daily invite limit, so any
  // other 402 is one the client can't place.
  402
      when context is HouseholdInviteContext &&
          quota?.resource == 'household_member_count' =>
    l10n.inviteErrorHouseholdFull,
  403 => l10n.inviteAnswerErrorNotYours,
  409 => switch ((action, context)) {
    (InviteAnswer.decline, _) => l10n.inviteErrorAlreadySettled,
    (InviteAnswer.accept, HouseholdInviteContext()) =>
      l10n.inviteAcceptErrorConflictHousehold,
    (InviteAnswer.accept, EventInviteContext()) =>
      l10n.inviteAcceptErrorConflictEvent,
    // Never asked: an invite of a kind this app doesn't know offers no
    // Accept (see `inviteAnswersFor`).
    (InviteAnswer.accept, UnknownInviteContext()) => l10n.inviteErrorUnexpected,
  },
  _ => l10n.inviteErrorUnexpected,
};
