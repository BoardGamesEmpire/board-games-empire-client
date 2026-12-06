import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:friends/src/data/friend_action_result.dart';
import 'package:friends/src/data/friendship_store.dart';
import 'package:friends/src/find_people/find_people_state.dart';
import 'package:models/domain.dart';

/// Runs the friendship side of the Find people screen (#1212) over the
/// session's [FriendshipStore]: where the user stands with each person a
/// search finds, and the friend requests sent, withdrawn and accepted from
/// there.
///
/// It follows the store as it changes, so an action taken on another screen
/// shows here too, and reads the list again when it opens. The store belongs
/// to the session: closing this leaves it open.
class FindPeopleCubit extends Cubit<FindPeopleState> {
  FindPeopleCubit({required FriendshipStore store})
    : _store = store,
      super(FindPeopleState(me: store.userId, snapshot: _startReading(store))) {
    _changes = store.changes.listen(_snapshotChanged);
  }

  /// Starts the read, then gives the snapshot that says it is out.
  ///
  /// The read goes out before the first state is made. The screen's first
  /// frame is built from that state, before the store's next snapshot
  /// arrives, so a state seeded first would show an earlier read's failure
  /// for a frame while the read that may clear it is already out.
  static FriendshipSnapshot _startReading(FriendshipStore store) {
    unawaited(store.refresh());
    return store.current;
  }

  final FriendshipStore _store;
  late final StreamSubscription<FriendshipSnapshot> _changes;

  /// Sends [person] a friend request, withdraws the one you sent them, or
  /// accepts the one they sent you, and says how it went in
  /// [FindPeopleState.outcome].
  ///
  /// Nothing is sent until the list has loaded, since until then nobody's
  /// relation is known. [person] is busy until the server answers, and
  /// another action on them in the meantime does nothing. Decline and
  /// remove aren't actions on this screen, so they do nothing here.
  ///
  /// Withdraw and accept act on the row between you as the store holds it
  /// now. With no row there, the list changed since the screen drew the
  /// action, and the snapshot on its way redraws it: nothing is sent.
  Future<void> act(FriendVerb verb, UserSummary person) async {
    if (isClosed || !state.ready || state.busy.contains(person.id)) return;
    final action = switch (verb) {
      FriendVerb.send => () => _store.send(person.id),
      FriendVerb.withdraw => _onRowWith(person, _store.withdraw),
      FriendVerb.accept => _onRowWith(person, _store.accept),
      FriendVerb.decline || FriendVerb.remove => null,
    };
    if (action == null) return;

    emit(state.copyWith(busy: {...state.busy, person.id}));
    final result = await action();
    if (isClosed) return;
    emit(
      state.copyWith(
        busy: {...state.busy}..remove(person.id),
        outcome: () => FindPeopleOutcome(
          verb: verb,
          person: person,
          result: result,
        ),
      ),
    );
  }

  void outcomeDismissed() {
    if (isClosed || state.outcome == null) return;
    emit(state.copyWith(outcome: () => null));
  }

  /// Reads the list again, after a read failed.
  Future<void> retry() async {
    if (isClosed) return;
    await _store.refresh();
  }

  @override
  Future<void> close() async {
    await _changes.cancel();
    return super.close();
  }

  /// [action] on the row between the user and [person], or null with none.
  Future<FriendActionResult> Function()? _onRowWith(
    UserSummary person,
    Future<FriendActionResult> Function(String friendshipId) action,
  ) {
    final row = _store.between(person.id);
    return row == null ? null : () => action(row.id);
  }

  void _snapshotChanged(FriendshipSnapshot snapshot) {
    // Bloc lets a first emit equal to the seed through.
    if (isClosed || snapshot == state.snapshot) return;
    emit(state.copyWith(snapshot: snapshot));
  }
}
