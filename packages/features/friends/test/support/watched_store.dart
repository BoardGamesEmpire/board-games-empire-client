import 'dart:async';

import 'package:friends/friends.dart';

import 'fake_friendship_remote.dart';

/// A [FriendshipStore] that counts who listens to [changes], so a test can
/// see a listener go.
final class WatchedStore extends FriendshipStore {
  WatchedStore({required super.remote}) : super(userId: me);

  int listeners = 0;

  @override
  Stream<FriendshipSnapshot> get changes => Stream.multi((controller) {
    listeners++;
    final subscription = super.changes.listen(
      controller.addSync,
      onDone: controller.closeSync,
    );
    controller.onCancel = () {
      listeners--;
      return subscription.cancel();
    };
  }, isBroadcast: true);
}
