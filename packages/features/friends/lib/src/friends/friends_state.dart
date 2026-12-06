import 'package:equatable/equatable.dart';
import 'package:friends/src/data/friend_action_result.dart';
import 'package:friends/src/data/friendship_store.dart';
import 'package:meta/meta.dart';
import 'package:models/domain.dart';

/// The Friends screen's three lists (#1213).
enum FriendsTab {
  /// Accepted friendships.
  friends,

  /// Pending requests other people made to you.
  incoming,

  /// Pending requests you made.
  sent,
}

/// How the friends list is ordered (#1213).
enum FriendsSort {
  /// By the name shown, A to Z.
  name,

  /// Newest friend first: when the request was accepted.
  recentlyAdded,
}

/// How the latest action on the Friends screen went, for its banner.
@immutable
final class FriendsOutcome {
  const FriendsOutcome({
    required this.verb,
    required this.person,
    required this.result,
  });

  final FriendVerb verb;

  /// The other person in the friendship acted on.
  final UserSummary person;

  final FriendActionResult result;

  @override
  bool operator ==(Object other) =>
      other is FriendsOutcome &&
      other.verb == verb &&
      other.person == person &&
      other.result == result;

  @override
  int get hashCode => Object.hash(verb, person, result);

  @override
  String toString() => 'FriendsOutcome(${verb.name}, ${person.id}, $result)';
}

/// What the Friends screen shows (#1213): the session's friendships, split
/// into its three lists, and what the user has done to them.
///
/// Declined, withdrawn and blocked rows are in none of the lists. A declined
/// or withdrawn row is no relationship, and a block is never shown.
final class FriendsState extends Equatable {
  const FriendsState({
    required this.me,
    this.snapshot = const FriendshipSnapshot(),
    this.query = '',
    this.sort = FriendsSort.name,
    this.busy = const {},
    this.outcome,
  });

  /// The signed-in user whose friendships these are.
  final String me;

  /// The store's list, as it last emitted it.
  final FriendshipSnapshot snapshot;

  /// The friends filter, as typed.
  final String query;

  final FriendsSort sort;

  /// The ids of the friendships with an action out. Each one's controls are
  /// disabled until the action answers.
  final Set<String> busy;

  /// How the latest action that answered went, until it is dismissed. An
  /// action starting leaves it in place.
  final FriendsOutcome? outcome;

  /// No list to show yet: the first read is out, or about to go. A retry
  /// after a failed first read counts too.
  bool get loading =>
      snapshot.rows == null && (snapshot.reading || !snapshot.failed);

  /// The first read failed and no retry is out: there is no list to show.
  bool get loadFailed =>
      snapshot.rows == null && snapshot.failed && !snapshot.reading;

  /// The latest read failed, and the list shown is the one before it. No
  /// retry is out.
  bool get staleAfterFailure =>
      snapshot.rows != null && snapshot.failed && !snapshot.reading;

  /// Accepted friendships whose other person matches [query], in [sort]
  /// order.
  List<Friendship> get friends {
    final term = query.trim().toLowerCase();
    final rows = [
      for (final row in _rows)
        if (row.status == FriendshipStatus.accepted &&
            (term.isEmpty || _matches(row.otherThan(me), term)))
          row,
    ];
    return rows..sort(switch (sort) {
      FriendsSort.name => _byName,
      FriendsSort.recentlyAdded => _byRecentlyAdded,
    });
  }

  /// How many friends there are, whatever [query] filters out: the count on
  /// the Friends tab.
  int get friendCount =>
      _rows.where((row) => row.status == FriendshipStatus.accepted).length;

  /// Pending requests with [me] as the addressee, newest first.
  List<Friendship> get incoming => [
    for (final row in _rows)
      if (row.isIncomingFor(me)) row,
  ]..sort(_newestFirst);

  /// Pending requests with [me] as the requester, newest first.
  List<Friendship> get sent => [
    for (final row in _rows)
      if (row.isSentBy(me)) row,
  ]..sort(_newestFirst);

  /// The rows [tab] lists.
  List<Friendship> rowsOf(FriendsTab tab) => switch (tab) {
    FriendsTab.friends => friends,
    FriendsTab.incoming => incoming,
    FriendsTab.sent => sent,
  };

  /// The count on [tab]'s label. The friends filter doesn't change it.
  int countOf(FriendsTab tab) => switch (tab) {
    FriendsTab.friends => friendCount,
    FriendsTab.incoming => incoming.length,
    FriendsTab.sent => sent.length,
  };

  FriendsState copyWith({
    FriendshipSnapshot? snapshot,
    String? query,
    FriendsSort? sort,
    Set<String>? busy,
    FriendsOutcome? Function()? outcome,
  }) => FriendsState(
    me: me,
    snapshot: snapshot ?? this.snapshot,
    query: query ?? this.query,
    sort: sort ?? this.sort,
    busy: busy ?? this.busy,
    outcome: outcome != null ? outcome() : this.outcome,
  );

  @override
  List<Object?> get props => [me, snapshot, query, sort, busy, outcome];

  List<Friendship> get _rows => snapshot.rows ?? const [];

  static bool _matches(UserSummary person, String term) =>
      person.username.toLowerCase().contains(term) ||
      (person.displayName?.toLowerCase().contains(term) ?? false);

  int _byName(Friendship a, Friendship b) {
    final left = a.otherThan(me);
    final right = b.otherThan(me);
    final byLabel = left.label.toLowerCase().compareTo(
      right.label.toLowerCase(),
    );
    return byLabel != 0 ? byLabel : left.username.compareTo(right.username);
  }

  int _byRecentlyAdded(Friendship a, Friendship b) {
    final byAdded = (b.respondedAt ?? b.updatedAt).compareTo(
      a.respondedAt ?? a.updatedAt,
    );
    // Two added at once read by name, so the order holds still.
    return byAdded != 0 ? byAdded : _byName(a, b);
  }

  /// A pending request by when it was last sent. Not `createdAt`: a request
  /// sent again after a decline or a withdrawal reuses the pair's row, which
  /// keeps the first request's `createdAt` and stamps `updatedAt`. Nothing
  /// else moves a pending row without taking it out of pending, so this is
  /// the server's own list order.
  static int _newestFirst(Friendship a, Friendship b) {
    final bySent = b.updatedAt.compareTo(a.updatedAt);
    return bySent != 0 ? bySent : b.id.compareTo(a.id);
  }
}
