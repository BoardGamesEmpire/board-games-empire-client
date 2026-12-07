import 'package:equatable/equatable.dart';
import 'package:friends/src/data/friend_action_result.dart';
import 'package:friends/src/data/friend_relation.dart';
import 'package:friends/src/data/friendship_store.dart';
import 'package:meta/meta.dart';
import 'package:models/domain.dart';

/// How the latest action on the Find people screen went, for its banner.
@immutable
final class FindPeopleOutcome {
  const FindPeopleOutcome({
    required this.verb,
    required this.person,
    required this.result,
  });

  final FriendVerb verb;

  /// The person the user acted on, as the search found them.
  final UserSummary person;

  final FriendActionResult result;

  @override
  bool operator ==(Object other) =>
      other is FindPeopleOutcome &&
      other.verb == verb &&
      other.person == person &&
      other.result == result;

  @override
  int get hashCode => Object.hash(verb, person, result);

  @override
  String toString() => 'FindPeopleOutcome(${verb.name}, ${person.id}, $result)';
}

/// What the Find people screen knows about friendships (#1212): the
/// session's list, to say where the user stands with each person a search
/// finds, and what the user has done from here.
///
/// The search itself is the user search's own state.
final class FindPeopleState extends Equatable {
  const FindPeopleState({
    required this.me,
    this.snapshot = const FriendshipSnapshot(),
    this.busy = const {},
    this.outcome,
  });

  /// The signed-in user whose friendships these are.
  final String me;

  /// The store's list, as it last emitted it.
  final FriendshipSnapshot snapshot;

  /// The ids of the people with an action out. Their controls are disabled
  /// until the action answers.
  final Set<String> busy;

  /// How the latest action that answered went, until it is dismissed. An
  /// action starting leaves it in place.
  final FindPeopleOutcome? outcome;

  /// The list has loaded, so each person's relation is known. Until then no
  /// action is offered: one could ask for what is already there.
  bool get ready => snapshot.rows != null;

  /// The list never loaded and no retry is out: nothing says who the user
  /// is already friends with.
  bool get friendsLoadFailed =>
      snapshot.rows == null && snapshot.failed && !snapshot.reading;

  /// The latest read failed and no retry is out, so where the user stands
  /// with each person is as the read before it found, which may be out of
  /// date.
  bool get staleAfterFailure =>
      snapshot.rows != null && snapshot.failed && !snapshot.reading;

  /// Where the user stands with [userId]. [FriendRelation.none] until the
  /// list has loaded, so check [ready] first.
  FriendRelation relationTo(String userId) {
    for (final row in snapshot.rows ?? const <Friendship>[]) {
      if (row.otherThan(me).id == userId) return friendRelationOf(row, me: me);
    }
    return FriendRelation.none;
  }

  FindPeopleState copyWith({
    FriendshipSnapshot? snapshot,
    Set<String>? busy,
    FindPeopleOutcome? Function()? outcome,
  }) => FindPeopleState(
    me: me,
    snapshot: snapshot ?? this.snapshot,
    busy: busy ?? this.busy,
    outcome: outcome != null ? outcome() : this.outcome,
  );

  @override
  List<Object?> get props => [me, snapshot, busy, outcome];
}
