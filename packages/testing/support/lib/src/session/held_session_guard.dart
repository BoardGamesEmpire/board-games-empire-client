import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/orchestration.dart';

/// A [SessionIdentityGuard] whose every question waits for the test to answer
/// it (#587).
///
/// For suites of what happens while a question is out.
class HeldSessionGuard implements SessionIdentityGuard {
  /// Holds every question, but for the first [confirmFirst], which it
  /// confirms at once.
  HeldSessionGuard({this.confirmFirst = 0});

  /// How many more questions it confirms before it holds one.
  int confirmFirst;

  final List<Completer<SessionConfirmation>> _out = [];

  /// The user each question named, in the order asked.
  final List<String> asked = [];

  /// How many questions are still unanswered.
  int get out => _out.length;

  @override
  Future<SessionConfirmation> confirm(String userId) {
    asked.add(userId);
    if (confirmFirst > 0) {
      confirmFirst -= 1;
      return Future.value(SessionConfirmation.confirmed);
    }
    final question = Completer<SessionConfirmation>();
    _out.add(question);
    return question.future;
  }

  /// Answers the oldest question still out, and lets it be acted on.
  Future<void> answer(SessionConfirmation answer) {
    expect(_out, isNotEmpty, reason: 'the guard was not asked');
    _out.removeAt(0).complete(answer);
    return pumpEventQueue();
  }
}
