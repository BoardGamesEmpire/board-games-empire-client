import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/orchestration.dart';

/// Matches the [SessionNotConfirmedException] a refusal carries when the
/// guard gave [answer] (#587).
Matcher isSessionNotConfirmed(SessionConfirmation answer) =>
    isA<SessionNotConfirmedException>().having(
      (e) => e.answer,
      'answer',
      answer,
    );
