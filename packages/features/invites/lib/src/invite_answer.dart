import 'package:models/domain.dart';

/// What an invitee does with an invite sent to them (#455, #511).
enum InviteAnswer { accept, decline }

/// How an answer to an invite ended: the invitee's accept or decline in the
/// inbox, or the inviter's withdraw in the sent list.
enum InviteAnswerResult {
  /// The server did it.
  done,

  /// The server said no. The outcome's error says why.
  refused,

  /// No answer that says anything about the invite.
  failed,
}

/// The answers an invite into [context] takes in the inbox.
///
/// An invite of a kind this app doesn't know takes only a decline (#511).
/// Accepting it would join something the app can't show, and the server's
/// answer wouldn't say what that was. Declining needs nothing but the
/// invite's id, so a row the app can't read can still be cleared.
Set<InviteAnswer> inviteAnswersFor(InviteContext context) => switch (context) {
  HouseholdInviteContext() || EventInviteContext() => const {
    InviteAnswer.accept,
    InviteAnswer.decline,
  },
  UnknownInviteContext() => const {InviteAnswer.decline},
};
