import 'package:interfaces/orchestration.dart';

/// A [SessionIdentityGuard] that gives its answers in order, and its last
/// one for every question after that (#587).
///
/// Shared by the session gate's suite and its installer's, which both need to
/// say what the guard answers before a request and again before its answer.
class ScriptedSessionGuard implements SessionIdentityGuard {
  /// Answers with each of [answers] in turn, then goes on giving the last.
  ScriptedSessionGuard(List<SessionConfirmation> answers)
    : assert(answers.isNotEmpty, 'a guard needs an answer to give'),
      _answers = [...answers];

  final List<SessionConfirmation> _answers;

  /// The user each question named, in the order asked.
  final List<String> asked = [];

  /// Run as each question arrives, before it is answered: where a suite does
  /// what a wait on the guard would let happen.
  void Function()? onAsked;

  @override
  Future<SessionConfirmation> confirm(String userId) async {
    asked.add(userId);
    onAsked?.call();
    return _answers.length > 1 ? _answers.removeAt(0) : _answers.single;
  }
}
