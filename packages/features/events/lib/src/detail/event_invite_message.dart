import 'package:events/l10n/events_localizations.dart';
import 'package:events/src/bloc/event_invites_state.dart';
import 'package:events/src/widgets/event_labels.dart';
import 'package:invites/invites.dart' show InviteAnswerResult;
import 'package:network_interface/network_interface.dart';

/// What the event screen's banner says of an invite's send, revoke or
/// withdraw (#1119).
///
/// A refusal is worded from its status and its `code`, never from the
/// server's own message, which the server translates. The words for a send
/// and for a revoke or withdraw differ on the same status: a 409 on a send
/// is about the person, already coming or already invited, and on the other
/// two about the invite, which someone answered or ended meanwhile. A 409
/// whose `state` says the invite expired names that, as the invites page
/// does.
///
/// A send the screen dropped before it went out has no answer to word it
/// from. It names the role the viewer may no longer offer
/// ([EventInviteOutcome.lostRole]), not the person: they can still be
/// invited with a role that is left. With no role left it says the viewer
/// may no longer invite. Both say that nothing was sent. A revoke or a
/// withdraw the screen dropped, because the list went while its dialog was
/// open, says the viewer can no longer see the invites, and that nothing
/// was sent either. One whose row alone went says the invite is no longer
/// on the list, and that nothing was sent.
///
/// A person's name appears only in the done send, mid-sentence, so the
/// lower-case words that stand in for a missing name never start a
/// sentence.
String eventInviteMessage(
  EventsLocalizations l10n,
  EventInviteOutcome outcome,
) => switch (outcome.result) {
  InviteAnswerResult.done => switch (outcome.write) {
    EventInviteWrite.send => l10n.eventsInviteSent(
      outcome.name ?? l10n.eventsAttendeeSomeone,
    ),
    EventInviteWrite.revoke => l10n.eventsInviteRevoked,
    EventInviteWrite.withdraw => l10n.eventsInviteWithdrawn,
  },
  InviteAnswerResult.refused => _refusal(l10n, outcome),
  InviteAnswerResult.failed => _failure(l10n, outcome.error),
};

String _refusal(EventsLocalizations l10n, EventInviteOutcome outcome) {
  final error = outcome.error;
  if (error is! InviteRefusedException) {
    // A revoke or a withdraw the screen dropped before it went out.
    if (outcome.write != EventInviteWrite.send) {
      return outcome.rowGone
          ? l10n.eventsInviteEndRowGone
          : l10n.eventsInviteEndNoLonger;
    }
    // A send the screen dropped before it went out. The page offers only
    // roles that have a name, so one without reads as none.
    final lost = outcome.lostRole;
    final role = lost == null ? null : eventRolePhrase(l10n, lost);
    return role == null
        ? l10n.eventsInviteNoLonger
        : l10n.eventsInviteRoleLost(role);
  }
  return switch (outcome.write) {
    EventInviteWrite.send => switch (error.statusCode) {
      402 => l10n.eventsInviteDailyLimit,
      403 when error.code == InviteRefusedException.memberInvitesOff =>
        l10n.eventsInviteMembersOff,
      403 => l10n.eventsInviteRefused,
      404 => l10n.eventsInviteGone,
      409 => l10n.eventsInviteAlreadyThere,
      _ => l10n.eventsInviteFailedUnexpected,
    },
    EventInviteWrite.revoke ||
    EventInviteWrite.withdraw => switch (error.statusCode) {
      403 when outcome.write == EventInviteWrite.revoke =>
        l10n.eventsInviteRevokeRefused,
      404 => l10n.eventsInviteEndGone,
      409
          when error.code == InviteRefusedException.inviteNotOutstanding &&
              error.state == 'Expired' =>
        l10n.eventsInviteExpired,
      409 || 410 => l10n.eventsInviteAlreadySettled,
      _ => l10n.eventsInviteFailedUnexpected,
    },
  };
}

/// A write that ended without an answer says the server was out of reach,
/// except a session the server refused (a 401), which trying again won't
/// mend. That one takes the words for an unexpected failure, as an invite's
/// answer and its withdrawal do on the invites page: the session signal
/// (#484) signs the user out, and there is no line of its own for it.
String _failure(EventsLocalizations l10n, Object? error) =>
    error is InviteTransientException && error.statusCode != 401
    ? l10n.eventsInviteFailedOffline
    : l10n.eventsInviteFailedUnexpected;
