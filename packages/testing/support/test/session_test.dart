import 'package:bge_test_support/session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/orchestration.dart';

void main() {
  group('FakeSessionLease', () {
    test('is live unless started otherwise', () {
      expect(FakeSessionLease().isLive, isTrue);
      expect(FakeSessionLease(isLive: false).isLive, isFalse);
    });

    test('ends when a test sets it', () {
      final lease = FakeSessionLease()..isLive = false;

      expect(lease.isLive, isFalse);
    });
  });

  group('ScriptedSessionGuard', () {
    test('gives its answers in order, then goes on giving the last', () async {
      final guard = ScriptedSessionGuard([
        SessionConfirmation.confirmed,
        SessionConfirmation.unanswered,
        SessionConfirmation.notThisUser,
      ]);

      expect(
        [for (var i = 0; i < 4; i++) await guard.confirm('user-a')],
        [
          SessionConfirmation.confirmed,
          SessionConfirmation.unanswered,
          SessionConfirmation.notThisUser,
          SessionConfirmation.notThisUser,
        ],
      );
    });

    test('keeps no hold on the list it was given', () async {
      final answers = [
        SessionConfirmation.confirmed,
        SessionConfirmation.notThisUser,
      ];
      final guard = ScriptedSessionGuard(answers);
      answers.clear();

      expect(await guard.confirm('user-a'), SessionConfirmation.confirmed);
      expect(answers, isEmpty);
    });

    test('names the user each question asked about, in order', () async {
      final guard = ScriptedSessionGuard([SessionConfirmation.confirmed]);

      await guard.confirm('user-a');
      await guard.confirm('user-b');

      expect(guard.asked, ['user-a', 'user-b']);
    });

    test('says a question has arrived before it answers it', () async {
      final guard = ScriptedSessionGuard([SessionConfirmation.confirmed]);
      final events = <String>[];
      guard.onAsked = () => events.add('asked ${guard.asked.single}');

      final answer = guard
          .confirm('user-a')
          .then((_) => events.add('answered'));
      expect(events, ['asked user-a']);

      await answer;
      expect(events, ['asked user-a', 'answered']);
    });

    test('must have an answer to give', () {
      expect(() => ScriptedSessionGuard([]), throwsAssertionError);
    });
  });
}
