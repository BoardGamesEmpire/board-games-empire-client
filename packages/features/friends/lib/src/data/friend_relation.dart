import 'package:models/domain.dart';

/// Where the signed-in user stands with one other person (#1212).
enum FriendRelation {
  /// Nothing between you, so a friend request may be sent.
  none,

  /// You're friends.
  friends,

  /// You asked, and they haven't answered.
  requestSent,

  /// They asked, and you haven't answered.
  requestReceived,

  /// A block, on either side. Nothing is offered, and nothing says who
  /// blocked whom.
  unavailable,
}

/// What [row], the friendship between [me] and someone else, means to [me].
///
/// A declined or withdrawn row is no relationship: either side may send a
/// new request, which the server answers by reusing the row (#1212).
FriendRelation friendRelationOf(Friendship? row, {required String me}) =>
    switch (row?.status) {
      null ||
      FriendshipStatus.declined ||
      FriendshipStatus.withdrawn => FriendRelation.none,
      FriendshipStatus.accepted => FriendRelation.friends,
      FriendshipStatus.pending =>
        row!.isSentBy(me)
            ? FriendRelation.requestSent
            : FriendRelation.requestReceived,
      FriendshipStatus.blocked => FriendRelation.unavailable,
    };
