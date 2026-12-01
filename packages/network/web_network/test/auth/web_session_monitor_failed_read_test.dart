import 'dart:async';
import 'dart:convert';

import 'package:bge_test_support/domain.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/orchestration.dart' show SessionConfirmation;
import 'package:mocktail/mocktail.dart';
import 'package:web_network/src/auth/session_channel.dart';
import 'package:web_network/src/auth/web_auth_repository_impl.dart';
import 'package:web_network/src/auth/web_session_monitor.dart';

import '../support/fake_session_channel.dart';
import '../support/session_body.dart';

class MockDio extends Mock implements Dio {}

const _aMillisecond = Duration(milliseconds: 1);

const _kSession = '$testAuthBasePath/get-session';

Response<String> _sessionFor(String userId) => Response(
  data: jsonEncode(sessionBodyOf(userId)),
  statusCode: 200,
  requestOptions: RequestOptions(),
);

/// How long the web session monitor holds a read of the session that failed
/// (#587): every request of every page asks it, and while reads fail each ask
/// would otherwise be another read.
///
/// Over the real repository, as the monitor's own suite is.
void main() {
  late MockDio dio;
  late WebAuthRepositoryImpl repo;
  late FakeSessionChannel channel;
  late StreamController<void> attention;
  late WebSessionMonitor monitor;
  late Duration elapsed;

  setUpAll(() => registerFallbackValue(Options()));

  setUp(() {
    dio = MockDio();
    repo = WebAuthRepositoryImpl(
      identity: testServerIdentity().copyWith(strategies: const []),
      dio: dio,
    );
    channel = FakeSessionChannel();
    attention = StreamController<void>.broadcast();
    elapsed = Duration.zero;
    monitor = WebSessionMonitor(
      repository: repo,
      channel: channel,
      attention: attention.stream,
      elapsed: () => elapsed,
    );
  });

  tearDown(() async {
    await monitor.onDispose();
    await attention.close();
    await repo.onDispose();
  });

  void stubSession(String userId) {
    when(() => dio.get<String>(_kSession, options: any(named: 'options')))
        .thenAnswer((_) async => _sessionFor(userId));
  }

  Future<void> signedInAs(String userId) async {
    stubSession(userId);
    await repo.getSession();
    clearInteractions(dio);
  }

  group('when the server cannot be reached', () {
    void stubUnreachable() =>
        when(() => dio.get<String>(_kSession, options: any(named: 'options')))
            .thenThrow(
              DioException(
                type: DioExceptionType.connectionError,
                requestOptions: RequestOptions(),
              ),
            );

    void expectReads(int count) => verify(
      () => dio.get<String>(_kSession, options: any(named: 'options')),
    ).called(count);

    setUp(() => signedInAs('user-a'));

    test('is unanswered, and reads again once the failure has been held, '
        'rather than keeping it', () async {
      stubUnreachable();
      expect(await monitor.confirm('user-a'), SessionConfirmation.unanswered);

      stubSession('user-a');
      elapsed = WebSessionMonitor.failedReadHold;

      expect(await monitor.confirm('user-a'), SessionConfirmation.confirmed);
      expectReads(2);
    });

    // Every request of every page asks, and each read counts towards the
    // server's rate limit on session reads (#587).
    test('costs one read while the failure is held, however often it is '
        'asked', () async {
      stubUnreachable();
      for (var i = 0; i < 5; i++) {
        expect(
          await monitor.confirm('user-a'),
          SessionConfirmation.unanswered,
        );
      }
      expectReads(1);

      elapsed = WebSessionMonitor.failedReadHold;
      expect(await monitor.confirm('user-a'), SessionConfirmation.unanswered);
      expectReads(1);

      // Held from the second failure, not the first.
      elapsed += WebSessionMonitor.failedReadHold - _aMillisecond;
      expect(await monitor.confirm('user-a'), SessionConfirmation.unanswered);
      verifyNever(
        () => dio.get<String>(_kSession, options: any(named: 'options')),
      );
    });

    test('the next event ends the hold', () async {
      stubUnreachable();
      expect(await monitor.confirm('user-a'), SessionConfirmation.unanswered);

      stubSession('user-a');
      attention.add(null);

      expect(await monitor.confirm('user-a'), SessionConfirmation.confirmed);
    });

    test('a failed read of an event holds too', () async {
      stubUnreachable();
      attention.add(null);
      await pumpEventQueue();

      expect(await monitor.confirm('user-a'), SessionConfirmation.unanswered);
      expectReads(1);
    });

    test('a sign-out heard meanwhile is answered, not held off', () async {
      stubUnreachable();
      expect(await monitor.confirm('user-a'), SessionConfirmation.unanswered);

      channel.deliver(SessionChange.signedOut);
      await pumpEventQueue();

      expect(
        await monitor.confirm('user-a'),
        SessionConfirmation.notThisUser,
      );
    });

    test("a change of this tab's own ends the hold", () async {
      stubUnreachable();
      expect(await monitor.confirm('user-a'), SessionConfirmation.unanswered);
      clearInteractions(dio);

      when(
        () => dio.post<String>(
          any(),
          data: any(named: 'data'),
          options: any(named: 'options'),
        ),
      ).thenAnswer(
        (_) async => Response(
          data: '{}',
          statusCode: 200,
          requestOptions: RequestOptions(),
        ),
      );
      await repo.signOut();
      await pumpEventQueue();
      expect(channel.posted, contains(SessionChange.signedOut));
      clearInteractions(dio);
      stubSession('user-a');

      // Signed out, so the read finds whoever the cookie names.
      await monitor.confirm('user-a');

      expectReads(1);
    });
  });

  // The read a sign-in heard during the startup check is owed goes out once
  // the check has decided, in the epoch of a failure still held.
  test('joins a read already out rather than answering with a failure '
      'held from before it', () async {
    final owed = Completer<Response<String>>();
    var reads = 0;
    when(() => dio.get<String>(_kSession, options: any(named: 'options')))
        .thenAnswer(
          (_) => switch (reads++) {
            0 => throw DioException(
              type: DioExceptionType.connectionError,
              requestOptions: RequestOptions(),
            ),
            1 => Future.value(_sessionFor('user-a')),
            _ => owed.future,
          },
        );
    channel.deliver(SessionChange.signedIn);
    await pumpEventQueue();
    expect(await monitor.confirm('user-a'), SessionConfirmation.unanswered);
    await repo.getSession();
    await pumpEventQueue();
    expect(reads, 3);

    final answer = monitor.confirm('user-a');
    await pumpEventQueue();
    owed.complete(_sessionFor('user-a'));

    expect(await answer, SessionConfirmation.confirmed);
    expect(reads, 3);
  });
}
