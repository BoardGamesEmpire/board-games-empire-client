import 'dart:async';

import 'package:bge_test_support/network.dart';
import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/orchestration.dart';
import 'package:logging/logging.dart';
import 'package:observability/observability.dart' show LogRecordFormatter;
import 'package:web_network/src/auth/web_session_monitor.dart';
import 'package:web_network/src/network/session_gate_interceptors.dart';

import '../support/counting_adapter.dart';
import '../support/scripted_session_guard.dart';

const _userId = 'user-a';

/// A guard that breaks its promise never to throw.
class _ThrowingGuard implements SessionIdentityGuard {
  _ThrowingGuard({this.confirmFirst = 0});

  /// How many questions it confirms before it starts throwing.
  int confirmFirst;

  @override
  Future<SessionConfirmation> confirm(String userId) async {
    if (confirmFirst > 0) {
      confirmFirst -= 1;
      return SessionConfirmation.confirmed;
    }
    throw StateError('the guard broke');
  }
}

/// A guard that holds its answer until a suite releases it.
class _HeldGuard implements SessionIdentityGuard {
  _HeldGuard({this.confirmFirst = 0});

  /// How many questions it confirms at once before it holds one.
  int confirmFirst;

  /// Completes when the held question arrives.
  final asked = Completer<void>();
  final answer = Completer<SessionConfirmation>();

  @override
  Future<SessionConfirmation> confirm(String userId) {
    if (confirmFirst > 0) {
      confirmFirst -= 1;
      return Future.value(SessionConfirmation.confirmed);
    }
    asked.complete();
    return answer.future;
  }
}

/// A refusal the gate raised for [answer]: no response, not a timeout, and
/// the guard's answer as its error.
Matcher _isRefusal(SessionConfirmation answer) => isA<DioException>()
    .having((e) => e.type, 'type', DioExceptionType.unknown)
    .having((e) => e.response, 'response', isNull)
    .having(
      (e) => e.error,
      'error',
      isA<SessionNotConfirmedException>().having(
        (e) => e.answer,
        'answer',
        answer,
      ),
    );

/// The session gate (#587): the two interceptors a web user scope puts around
/// its copy of the server's Dio. Driven over a real Dio, so that what a
/// refusal does to the rest of Dio's chain is Dio's own doing.
void main() {
  /// A Dio as `WebDioFactory` builds one, every status a response, unless
  /// [strict], with the gate around [adapter].
  Dio gatedDio(
    SessionIdentityGuard guard,
    HttpClientAdapter adapter, {
    bool strict = false,
    List<Duration> asksAgain = const [],
  }) =>
      Dio(
          BaseOptions(
            baseUrl: 'https://bge.example.com',
            validateStatus: strict ? null : (_) => true,
          ),
        )
        ..httpClientAdapter = adapter
        ..interceptors.addAll([
          SessionRequestGate(guard: guard, userId: _userId),
          SessionAnswerGate(
            guard: guard,
            userId: _userId,
            asksAgain: asksAgain,
          ),
        ]);

  CountingAdapter answering(int status) => CountingAdapter(
    CannedAdapter(body: '{"ok":true}', statusCode: status),
  );

  for (final method in ['GET', 'POST']) {
    Future<Response<String>> send(Dio dio, {CancelToken? cancelToken}) =>
        dio.request<String>(
          '/api/things',
          data: method == 'POST' ? {'name': 'a thing'} : null,
          options: Options(method: method, responseType: ResponseType.plain),
          cancelToken: cancelToken,
        );

    group('a $method through the session gate', () {
      test('is sent once, and its answer delivered, while the session is '
          "the user's", () async {
        final guard = ScriptedSessionGuard([SessionConfirmation.confirmed]);
        final adapter = answering(200);

        final response = await send(gatedDio(guard, adapter));

        expect(response.statusCode, 200);
        expect(response.data, '{"ok":true}');
        expect(adapter.calls, 1);
        // Once before it was sent, once before its answer was handed over,
        // and for the scope's own user both times.
        expect(guard.asked, [_userId, _userId]);
      });

      for (final answer in [
        SessionConfirmation.notThisUser,
        SessionConfirmation.unanswered,
      ]) {
        test('is never sent when the guard says ${answer.name}', () async {
          final guard = ScriptedSessionGuard([answer]);
          final adapter = answering(200);

          await expectLater(
            send(gatedDio(guard, adapter)),
            throwsA(_isRefusal(answer)),
          );

          expect(adapter.calls, 0);
          expect(guard.asked, [_userId]);
        });
      }

      for (final status in [200, 403]) {
        for (final answer in [
          SessionConfirmation.notThisUser,
          SessionConfirmation.unanswered,
        ]) {
          test('answered $status is not delivered when the guard says '
              '${answer.name} by then', () async {
            final guard = ScriptedSessionGuard([
              SessionConfirmation.confirmed,
              answer,
            ]);
            final adapter = answering(status);

            await expectLater(
              send(gatedDio(guard, adapter)),
              throwsA(_isRefusal(answer)),
            );

            expect(adapter.calls, 1);
            expect(guard.asked, [_userId, _userId]);
          });
        }
      }

      test('that fails with no response keeps its own failure, and the '
          'guard is asked once', () async {
        final guard = ScriptedSessionGuard([
          SessionConfirmation.confirmed,
          SessionConfirmation.notThisUser,
        ]);
        final adapter = CountingAdapter(
          FailingAdapter(DioExceptionType.connectionError),
        );

        await expectLater(
          send(gatedDio(guard, adapter)),
          throwsA(
            isA<DioException>()
                .having((e) => e.type, 'type', DioExceptionType.connectionError)
                .having((e) => e.error, 'error', isNull),
          ),
        );

        expect(adapter.calls, 1);
        // Nothing arrived, so there is no answer to ask about.
        expect(guard.asked, [_userId]);
      });

      test('is never sent when the guard throws, which reads as '
          'unanswered', () async {
        final adapter = answering(200);

        await expectLater(
          send(gatedDio(_ThrowingGuard(), adapter)),
          throwsA(_isRefusal(SessionConfirmation.unanswered)),
        );

        expect(adapter.calls, 0);
      });

      test('is not delivered when the guard throws once it is answered, '
          'which reads as unanswered', () async {
        final adapter = answering(200);

        await expectLater(
          send(gatedDio(_ThrowingGuard(confirmFirst: 1), adapter)),
          throwsA(_isRefusal(SessionConfirmation.unanswered)),
        );

        expect(adapter.calls, 1);
      });

      group('over a Dio that throws for a status', () {
        test('a 403 on a session that changed meanwhile is refused, and '
            'carries no response', () async {
          final guard = ScriptedSessionGuard([
            SessionConfirmation.confirmed,
            SessionConfirmation.notThisUser,
          ]);
          final adapter = answering(403);

          await expectLater(
            send(gatedDio(guard, adapter, strict: true)),
            throwsA(_isRefusal(SessionConfirmation.notThisUser)),
          );

          expect(adapter.calls, 1);
          expect(guard.asked, [_userId, _userId]);
        });

        test("a 403 on the user's own session keeps its response", () async {
          final guard = ScriptedSessionGuard([SessionConfirmation.confirmed]);

          await expectLater(
            send(gatedDio(guard, answering(403), strict: true)),
            throwsA(
              isA<DioException>()
                  .having((e) => e.type, 'type', DioExceptionType.badResponse)
                  .having((e) => e.response?.statusCode, 'status', 403),
            ),
          );

          expect(guard.asked, [_userId, _userId]);
        });
      });

      test('cancelled while the guard is asked is never sent', () async {
        final guard = _HeldGuard();
        final adapter = answering(200);
        final cancelToken = CancelToken();

        final sent = send(gatedDio(guard, adapter), cancelToken: cancelToken);
        // Listened to now, so the cancellation has somewhere to land.
        final outcome = expectLater(
          sent,
          throwsA(
            isA<DioException>().having(
              (e) => e.type,
              'type',
              DioExceptionType.cancel,
            ),
          ),
        );
        await guard.asked.future;
        cancelToken.cancel();
        await outcome;

        guard.answer.complete(SessionConfirmation.confirmed);
        await pumpEventQueue();

        expect(adapter.calls, 0);
      });

      for (final answer in [
        SessionConfirmation.confirmed,
        SessionConfirmation.notThisUser,
      ]) {
        test('cancelled while the guard is asked about its answer ends as '
            'cancelled, though the guard then says ${answer.name}', () async {
          final guard = _HeldGuard(confirmFirst: 1);
          final adapter = answering(200);
          final cancelToken = CancelToken();

          final sent = send(gatedDio(guard, adapter), cancelToken: cancelToken);
          // Listened to now, so the cancellation has somewhere to land.
          final outcome = expectLater(
            sent,
            throwsA(
              isA<DioException>().having(
                (e) => e.type,
                'type',
                DioExceptionType.cancel,
              ),
            ),
          );
          await guard.asked.future;
          expect(adapter.calls, 1);
          cancelToken.cancel();
          await outcome;

          // The gate still ends its wait, with the caller gone. A refusal
          // nobody was left to hear would reach this test's zone as an
          // uncaught error, and fail it.
          guard.answer.complete(answer);
          await pumpEventQueue();

          expect(adapter.calls, 1);
        });
      }
    });
  }

  group('a refusal is logged', () {
    late List<LogRecord> records;
    late StreamSubscription<LogRecord> sub;
    late Level previous;

    setUp(() {
      records = [];
      previous = Logger.root.level;
      Logger.root.level = Level.ALL;
      sub = Logger.root.onRecord.listen(records.add);
    });

    tearDown(() async {
      await sub.cancel();
      Logger.root.level = previous;
    });

    List<LogRecord> gateRecords() => records
        .where((r) => r.loggerName == 'bge.web.network.session_gate')
        .toList();

    test('at info with the method, the address without its query and the '
        "guard's answer, and neither the user nor a query value", () async {
      final guard = ScriptedSessionGuard([SessionConfirmation.notThisUser]);
      final dio = gatedDio(guard, answering(200));

      await expectLater(
        dio.get<String>(
          '/api/users/search',
          queryParameters: {'q': 'someone-private'},
        ),
        throwsA(_isRefusal(SessionConfirmation.notThisUser)),
      );

      final record = gateRecords().single;
      expect(record.level, Level.INFO);
      expect(record.message, 'Session not confirmed; the request was not sent');
      expect(LogRecordFormatter.contextOf(record), {
        'method': 'GET',
        'uri': 'https://bge.example.com/api/users/search',
        'answer': 'notThisUser',
      });
      final printed = '${record.message} ${record.object} ${record.error}';
      expect(printed, isNot(contains(_userId)));
      expect(printed, isNot(contains('someone-private')));
    });

    test('once for an answer that is dropped, saying which it was', () async {
      final guard = ScriptedSessionGuard([
        SessionConfirmation.confirmed,
        SessionConfirmation.unanswered,
      ]);
      final dio = gatedDio(guard, answering(200));

      await expectLater(
        dio.post<String>('/api/things', data: {'name': 'a thing'}),
        throwsA(_isRefusal(SessionConfirmation.unanswered)),
      );

      final record = gateRecords().single;
      expect(record.level, Level.INFO);
      // Told apart from a request that never left: this one reached the
      // server, which may have acted on it.
      expect(record.message, 'Session not confirmed; the answer was dropped');
      expect(LogRecordFormatter.contextOf(record), {
        'method': 'POST',
        'uri': 'https://bge.example.com/api/things',
        'answer': 'unanswered',
      });
    });

    test('and a guard that throws is logged as a warning, by its type '
        'alone', () async {
      final dio = gatedDio(_ThrowingGuard(), answering(200));

      await expectLater(
        dio.get<String>('/api/things'),
        throwsA(_isRefusal(SessionConfirmation.unanswered)),
      );

      final warning = gateRecords().singleWhere(
        (r) => r.level == Level.WARNING,
      );
      // Its text is not logged: what a broken guard says of itself is not
      // known to leave the user out.
      expect(LogRecordFormatter.contextOf(warning), {'cause': 'StateError'});
      expect(warning.error, isNull);
      expect(warning.message, isNot(contains('the guard broke')));
      // The refusal it led to is still recorded as one.
      expect(gateRecords().where((r) => r.level == Level.INFO), hasLength(1));
    });

    test('and nothing is logged while the session is confirmed', () async {
      final guard = ScriptedSessionGuard([SessionConfirmation.confirmed]);

      await gatedDio(guard, answering(200)).get<String>('/api/things');

      expect(gateRecords(), isEmpty);
    });
  });

  // A write's answer may hold what nothing can ask for again: an API key's
  // secret is in no other.
  group('an answer the guard could not be asked about', () {
    const waits = [Duration(seconds: 1), Duration(seconds: 2)];
    const unanswered = SessionConfirmation.unanswered;

    /// What [request]'s outcome came to: its answer's body, or the guard's
    /// answer it was refused with.
    List<Object?> outcomeOf(Future<Response<String>> request) {
      final outcome = <Object?>[];
      unawaited(
        request.then<void>(
          (response) => outcome.add(response.data),
          onError: (Object error) => outcome.add(
            ((error as DioException).error! as SessionNotConfirmedException)
                .answer,
          ),
        ),
      );
      return outcome;
    }

    Future<Response<String>> send(
      Dio dio,
      String method,
    ) => dio.request<String>(
      '/api/things',
      options: Options(method: method, responseType: ResponseType.plain),
    );

    for (final method in ['POST', 'PUT', 'PATCH', 'DELETE', 'post']) {
      for (final strict in [false, true]) {
        test(
          'to a $method is asked about again, and delivered once the session '
          "is the user's${strict ? ', over a Dio that throws for it' : ''}",
          () => fakeAsync((time) {
            final guard = ScriptedSessionGuard([
              SessionConfirmation.confirmed,
              unanswered,
              unanswered,
              SessionConfirmation.confirmed,
            ]);
            final adapter = answering(strict ? 500 : 201);
            final outcome = <Object?>[];
            unawaited(
              send(
                gatedDio(guard, adapter, strict: strict, asksAgain: waits),
                method,
              ).then<void>(
                (response) => outcome.add(response.statusCode),
                onError: (Object error) =>
                    outcome.add((error as DioException).response?.statusCode),
              ),
            );
            time.elapse(Duration.zero);
            expect(guard.asked, hasLength(2));

            time.elapse(waits[0]);
            expect(guard.asked, hasLength(3));
            expect(outcome, isEmpty);

            time.elapse(waits[1]);
            expect(guard.asked, hasLength(4));
            expect(outcome, [if (strict) 500 else 201]);
            expect(adapter.calls, 1, reason: 'the write is never sent again');
          }),
        );
      }
    }

    test(
      'to a POST is dropped once each further question has gone unanswered',
      () => fakeAsync((time) {
        final guard = ScriptedSessionGuard([
          SessionConfirmation.confirmed,
          unanswered,
        ]);
        final outcome = outcomeOf(
          send(gatedDio(guard, answering(201), asksAgain: waits), 'POST'),
        );
        time.elapse(waits[0] + waits[1]);

        expect(outcome, [unanswered]);
        expect(guard.asked, hasLength(4));
        expect(time.pendingTimers, isEmpty);
      }),
    );

    test(
      "to a POST is dropped at once when the session is found another user's",
      () => fakeAsync((time) {
        final guard = ScriptedSessionGuard([
          SessionConfirmation.confirmed,
          unanswered,
          SessionConfirmation.notThisUser,
        ]);
        final outcome = outcomeOf(
          send(gatedDio(guard, answering(201), asksAgain: waits), 'POST'),
        );
        time.elapse(waits[0]);

        expect(outcome, [SessionConfirmation.notThisUser]);
        expect(guard.asked, hasLength(3));
        expect(time.pendingTimers, isEmpty);
      }),
    );

    for (final method in ['GET', 'HEAD']) {
      test(
        'to a $method is dropped at once, since it can be asked for again',
        () => fakeAsync((time) {
          final guard = ScriptedSessionGuard([
            SessionConfirmation.confirmed,
            unanswered,
          ]);
          final outcome = outcomeOf(
            send(gatedDio(guard, answering(200), asksAgain: waits), method),
          );
          time.elapse(Duration.zero);

          expect(outcome, [unanswered]);
          expect(guard.asked, hasLength(2));
        }),
      );
    }

    test(
      'is not asked about again before a write is sent',
      () => fakeAsync((time) {
        final guard = ScriptedSessionGuard([unanswered]);
        final adapter = answering(201);
        final outcome = outcomeOf(
          send(gatedDio(guard, adapter, asksAgain: waits), 'POST'),
        );
        time.elapse(Duration.zero);

        expect(outcome, [unanswered]);
        expect(guard.asked, hasLength(1));
        expect(adapter.calls, 0);
      }),
    );

    // Sooner, and the monitor would answer with the failure it holds.
    test('is asked about again by default only past the hold a failed read '
        'has', () {
      for (final wait in SessionAnswerGate.defaultAsksAgain) {
        expect(wait, greaterThan(WebSessionMonitor.failedReadHold));
      }
    });
  });

  group('the gate of remotes that are no user session\u{2019}s', () {
    test('sends nothing, and reaches no interceptor behind it', () async {
      final adapter = answering(200);
      final seen = <RequestOptions>[];
      final dio = Dio(BaseOptions(baseUrl: 'https://bge.example.com'))
        ..httpClientAdapter = adapter
        ..interceptors.addAll([
          NoSessionGate(),
          InterceptorsWrapper(
            onRequest: (options, handler) {
              seen.add(options);
              handler.next(options);
            },
          ),
        ]);

      await expectLater(
        dio.get<String>('/api/things'),
        throwsA(_isRefusal(SessionConfirmation.notThisUser)),
      );

      expect(adapter.calls, 0);
      expect(seen, isEmpty);
    });
  });
}
