import 'dart:async';

import 'package:interfaces/orchestration.dart';

/// A [SessionLease] whose liveness a test sets by hand (#694).
///
/// Live unless started otherwise. Setting [isLive] to false ends the session
/// as `UserScopeHost` does when its scope closes, so a suite can say what a
/// late outcome does once the session is gone.
class FakeSessionLease implements SessionLease {
  /// Live by default.
  FakeSessionLease({bool isLive = true}) {
    this.isLive = isLive;
  }

  /// Synchronous, so [ended]'s listeners hear of the end inside the setter.
  /// A lease made in `setUp` is made outside a widget test's fake clock, and
  /// an ordinary completer's news would wait for real time, which the test's
  /// pumps never give it.
  Completer<void> _ended = Completer<void>.sync();

  @override
  bool get isLive => !_ended.isCompleted;

  /// False ends the session, which completes [ended]. True after that starts
  /// a fresh one with an [ended] of its own, so a test can run a case again;
  /// a real lease never comes back.
  set isLive(bool live) {
    if (live == isLive) return;
    if (live) {
      _ended = Completer<void>.sync();
    } else {
      _ended.complete();
    }
  }

  @override
  Future<void> get ended => _ended.future;
}
