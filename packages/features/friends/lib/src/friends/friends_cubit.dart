import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:friends/src/data/friend_action_result.dart';
import 'package:friends/src/data/friendship_store.dart';
import 'package:friends/src/friends/friends_state.dart';
import 'package:models/domain.dart';

/// Runs the Friends screen (#1213) over the session's [FriendshipStore].
///
/// It shows the store's list as the store changes it, so an action taken on
/// another screen shows here too, and reads the list again when it opens.
/// The store belongs to the session: closing this leaves it open.
class FriendsCubit extends Cubit<FriendsState> {
  FriendsCubit({required FriendshipStore store})
    : _store = store,
      super(FriendsState(me: store.userId, snapshot: _startReading(store))) {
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

  void queryChanged(String query) {
    if (isClosed || query == state.query) return;
    emit(state.copyWith(query: query));
  }

  void sortChanged(FriendsSort sort) {
    if (isClosed || sort == state.sort) return;
    emit(state.copyWith(sort: sort));
  }

  /// Accepts, declines, withdraws or removes [row], and says how it went in
  /// [FriendsState.outcome].
  ///
  /// [row] is busy until the server answers, and another action on it in
  /// the meantime does nothing. [FriendVerb.send] isn't an action on this
  /// screen: it names a person, not a friendship, so it does nothing here.
  Future<void> act(FriendVerb verb, Friendship row) async {
    if (isClosed || state.busy.contains(row.id)) return;
    final action = switch (verb) {
      FriendVerb.accept => _store.accept,
      FriendVerb.decline => _store.decline,
      FriendVerb.withdraw => _store.withdraw,
      FriendVerb.remove => _store.remove,
      FriendVerb.send => null,
    };
    if (action == null) return;

    emit(state.copyWith(busy: {...state.busy, row.id}));
    final result = await action(row.id);
    if (isClosed) return;
    emit(
      state.copyWith(
        busy: {...state.busy}..remove(row.id),
        outcome: () => FriendsOutcome(
          verb: verb,
          person: row.otherThan(state.me),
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

  void _snapshotChanged(FriendshipSnapshot snapshot) {
    // Bloc lets a first emit equal to the seed through.
    if (isClosed || snapshot == state.snapshot) return;
    emit(state.copyWith(snapshot: snapshot));
  }
}
