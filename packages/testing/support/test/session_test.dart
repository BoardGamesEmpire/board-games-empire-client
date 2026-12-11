import 'dart:async';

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

    test('says it has ended once a test ends it (#413)', () async {
      final lease = FakeSessionLease();
      var ended = 0;
      unawaited(lease.ended.then((_) => ended++));
      await pumpEventQueue();
      expect(ended, 0);

      lease
        ..isLive = false
        ..isLive = false;
      await pumpEventQueue();

      expect(ended, 1);
    });

    test('started ended, has ended', () async {
      await expectLater(FakeSessionLease(isLive: false).ended, completes);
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

  group('HeldSessionGuard', () {
    test('holds each question until it is answered, oldest first', () async {
      final guard = HeldSessionGuard();
      final answers = <String>[];
      for (final userId in ['user-a', 'user-b']) {
        unawaited(
          guard
              .confirm(userId)
              .then((answer) => answers.add('$userId ${answer.name}')),
        );
      }
      await pumpEventQueue();

      expect(guard.asked, ['user-a', 'user-b']);
      expect(guard.out, 2);
      expect(answers, isEmpty);

      await guard.answer(SessionConfirmation.notThisUser);
      expect(answers, ['user-a notThisUser']);
      expect(guard.out, 1);

      await guard.answer(SessionConfirmation.confirmed);
      expect(answers, ['user-a notThisUser', 'user-b confirmed']);
      expect(guard.out, 0);
    });

    test('confirms at once as many as it is told to', () async {
      final guard = HeldSessionGuard(confirmFirst: 1);

      expect(await guard.confirm('user-a'), SessionConfirmation.confirmed);
      unawaited(guard.confirm('user-a'));

      expect(guard.asked, ['user-a', 'user-a']);
      expect(guard.out, 1);
    });

    test('has nothing to answer until it is asked', () {
      expect(
        () => HeldSessionGuard().answer(SessionConfirmation.confirmed),
        throwsA(isA<TestFailure>()),
      );
    });
  });

  group('ThrowingSessionGuard', () {
    test('throws through its future', () async {
      final answer = ThrowingSessionGuard().confirm('user-a');

      await expectLater(answer, throwsStateError);
    });

    test('throws at once where told to', () {
      expect(
        () => unawaited(ThrowingSessionGuard(atOnce: true).confirm('user-a')),
        throwsStateError,
      );
    });

    test('confirms as many as it is told to first', () async {
      final guard = ThrowingSessionGuard(confirmFirst: 1);

      expect(await guard.confirm('user-a'), SessionConfirmation.confirmed);
      await expectLater(guard.confirm('user-a'), throwsStateError);
    });
  });

  group('isSessionNotConfirmed', () {
    test('matches the exception that carries the answer, and no other', () {
      final matcher = isSessionNotConfirmed(SessionConfirmation.unanswered);

      expect(
        const SessionNotConfirmedException(SessionConfirmation.unanswered),
        matcher,
      );
      expect(
        const SessionNotConfirmedException(SessionConfirmation.notThisUser),
        isNot(matcher),
      );
      expect(StateError('something else'), isNot(matcher));
    });
  });
}
