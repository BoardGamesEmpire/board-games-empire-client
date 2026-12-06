import 'package:friends/l10n/friends_localizations.dart';
import 'package:friends/src/data/friend_action_result.dart';
import 'package:friends/src/data/friend_relation.dart';
import 'package:models/domain.dart';

/// What to tell the user once [verb] on their friendship with [person] has
/// answered with [result] (#1213, #1212), as [me], the signed-in user.
///
/// The server's own message is never shown: it is written for the server,
/// and a refusal is read from its status alone (#1212).
///
/// A refusal that the friendship had changed ([FriendRefusal.changed]) says
/// where it stands now, from the row the store read again. Where that row
/// says nothing new, the line says only that it changed:
///
/// - with no row, as when the read again failed, or no relationship left,
///   as after a decline;
/// - with a block, which is never shown;
/// - with the row where the action expected it, as a pending request that
///   was to be withdrawn: the server refused for a reason the row doesn't
///   show.
///
/// A refusal that something was gone ([FriendRefusal.gone]) names the person
/// only when sending, the one action that names a person to the server. Every
/// other action names a friendship, and its 404 means the row is gone, as
/// after the other person removed it: the line says only that it changed,
/// and the list, read again, shows how it stands.
///
/// An answer the app couldn't read ([FriendActionUnclear]) never blames the
/// connection: the server was reached, and may have done what was asked, so
/// the line sends the user to the list, read again, before trying again.
String friendOutcomeMessage(
  FriendsLocalizations l10n, {
  required FriendVerb verb,
  required FriendActionResult result,
  required String me,
  required UserSummary person,
}) {
  final name = person.label;
  return switch (result) {
    FriendActionDone() => switch (verb) {
      FriendVerb.send => l10n.friendsDoneSend(name),
      FriendVerb.accept => l10n.friendsDoneAccept(name),
      FriendVerb.decline => l10n.friendsDoneDecline(name),
      FriendVerb.withdraw => l10n.friendsDoneWithdraw(name),
      FriendVerb.remove => l10n.friendsDoneRemove(name),
    },
    FriendActionRefused(reason: FriendRefusal.changed, :final now) =>
      switch (friendRelationOf(now, me: me)) {
        final relation when relation == _expected(verb) => l10n.friendsChanged,
        FriendRelation.friends => l10n.friendsChangedFriends(name),
        FriendRelation.requestSent => l10n.friendsChangedRequestSent(name),
        FriendRelation.requestReceived => l10n.friendsChangedRequestReceived(
          name,
        ),
        FriendRelation.none ||
        FriendRelation.unavailable => l10n.friendsChanged,
      },
    FriendActionRefused(reason: FriendRefusal.notTaking) =>
      l10n.friendsRefusedNotTaking(name),
    FriendActionRefused(reason: FriendRefusal.gone) => switch (verb) {
      FriendVerb.send => l10n.friendsRefusedGone(name),
      FriendVerb.accept ||
      FriendVerb.decline ||
      FriendVerb.withdraw ||
      FriendVerb.remove => l10n.friendsChanged,
    },
    FriendActionUnclear() => l10n.friendsUnclear,
    FriendActionFailed() => l10n.friendsFailed,
  };
}

/// Where the friendship stands for [verb] to be offered at all.
FriendRelation _expected(FriendVerb verb) => switch (verb) {
  FriendVerb.send => FriendRelation.none,
  FriendVerb.accept || FriendVerb.decline => FriendRelation.requestReceived,
  FriendVerb.withdraw => FriendRelation.requestSent,
  FriendVerb.remove => FriendRelation.friends,
};
