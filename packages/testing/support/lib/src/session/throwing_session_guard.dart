import 'package:interfaces/orchestration.dart';

/// A [SessionIdentityGuard] that breaks its promise never to throw (#587).
class ThrowingSessionGuard implements SessionIdentityGuard {
  /// Throws at every question but the first [confirmFirst], which it
  /// confirms: from the call itself where [atOnce], and otherwise through
  /// its future.
  ThrowingSessionGuard({this.confirmFirst = 0, this.atOnce = false});

  /// How many more questions it confirms before it starts throwing.
  int confirmFirst;

  /// Whether it throws from the call, rather than through its future.
  final bool atOnce;

  @override
  Future<SessionConfirmation> confirm(String userId) {
    if (confirmFirst > 0) {
      confirmFirst -= 1;
      return Future.value(SessionConfirmation.confirmed);
    }
    final error = StateError('the guard broke');
    if (atOnce) throw error;
    return Future.error(error);
  }
}
