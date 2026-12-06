import 'package:meta/meta.dart';
import 'package:models/domain.dart';

/// The actions every screen offers on a friendship (#1213, #1212).
enum FriendVerb {
  /// Ask someone to be your friend.
  send,

  /// Take a friend request someone made to you.
  accept,

  /// Turn down a friend request someone made to you.
  decline,

  /// Take back a friend request you made, while it is still pending.
  withdraw,

  /// End a friendship.
  remove,
}

/// Why the server refused an action, read from its status number: the
/// server sends no code yet (#1212).
enum FriendRefusal {
  /// A 400 or 409, or a 403 on anything but a send: the friendship isn't
  /// where the screen thought it was. The store has read the list again, so
  /// the screen can show where it is.
  changed,

  /// A 403 on a send: they aren't taking friend requests. It covers requests
  /// turned off and a block alike, so it never reveals a block.
  notTaking,

  /// A 404: the person, or the friendship, is no longer on this server.
  gone,
}

/// How one of the friendship store's actions went.
@immutable
sealed class FriendActionResult {
  const FriendActionResult();
}

/// The server took the action, and the list shows it.
final class FriendActionDone extends FriendActionResult {
  const FriendActionDone();

  @override
  bool operator ==(Object other) => other is FriendActionDone;

  @override
  int get hashCode => (FriendActionDone).hashCode;

  @override
  String toString() => 'FriendActionDone()';
}

/// The server refused the action.
final class FriendActionRefused extends FriendActionResult {
  const FriendActionRefused(this.reason, {this.now});

  final FriendRefusal reason;

  /// The pair's row after the re-read, if any. Set only for
  /// [FriendRefusal.changed], so the screen can say where things stand.
  final Friendship? now;

  @override
  bool operator ==(Object other) =>
      other is FriendActionRefused &&
      other.reason == reason &&
      other.now == now;

  @override
  int get hashCode => Object.hash(reason, now);

  @override
  String toString() => 'FriendActionRefused($reason, now: $now)';
}

/// The server answered, but in a way this app can't read: a status it
/// doesn't expect, or a body it can't parse. With a 2xx the action may have
/// been taken, so the store has read the list again, and it, not this
/// answer, says where things stand.
final class FriendActionUnclear extends FriendActionResult {
  const FriendActionUnclear(this.error);

  /// What the answer was, for logs. Never shown to the user.
  final Object error;

  @override
  bool operator ==(Object other) =>
      other is FriendActionUnclear && other.error == error;

  @override
  int get hashCode => Object.hash(FriendActionUnclear, error);

  @override
  String toString() => 'FriendActionUnclear($error)';
}

/// No answer about the action: the server couldn't be reached, or said only
/// to try later. Trying again later may work.
final class FriendActionFailed extends FriendActionResult {
  const FriendActionFailed(this.error);

  /// What went wrong, for logs. Never shown to the user.
  final Object error;

  @override
  bool operator ==(Object other) =>
      other is FriendActionFailed && other.error == error;

  @override
  int get hashCode => error.hashCode;

  @override
  String toString() => 'FriendActionFailed($error)';
}
