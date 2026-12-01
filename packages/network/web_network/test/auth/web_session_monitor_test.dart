import 'dart:async';
import 'dart:convert';

import 'package:bge_test_support/domain.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/orchestration.dart' show SessionConfirmation;
import 'package:interfaces/repositories.dart';
import 'package:logging/logging.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';

import 'package:web_network/src/auth/session_channel.dart';
import 'package:web_network/src/auth/web_auth_repository_impl.dart';
import 'package:web_network/src/auth/web_session_monitor.dart';

import '../support/fake_session_channel.dart';

class MockDio extends Mock implements Dio {}

const _kSession = '$testAuthBasePath/get-session';
const _kSignOut = '$testAuthBasePath/sign-out';
const _kSignIn = '$testAuthBasePath/sign-in/email';

ServerIdentity _identity() => testServerIdentity().copyWith(
  strategies: [testEmailAndPasswordStrategy(signUpDisabled: true)],
);

Response<String> _grantFor(String userId) => Response(
  data: jsonEncode({
    'token': 'grant-$userId',
    'user': {
      'id': userId,
      'name': 'name-$userId',
      'email': '$userId@example.com',
      'emailVerified': true,
      'createdAt': '2024-01-01T00:00:00.000Z',
      'updatedAt': '2024-01-01T00:00:00.000Z',
    },
  }),
  statusCode: 200,
  requestOptions: RequestOptions(),
);

Response<String> _sessionFor(String userId) => Response(
  data: jsonEncode({
    'session': {
      'id': 'sess-$userId',
      'token': 'tok-$userId',
      'expiresAt': '2099-01-01T00:00:00.000Z',
      'userId': userId,
    },
    'user': {
      'id': userId,
      'name': 'name-$userId',
      'email': '$userId@example.com',
      'emailVerified': true,
      'createdAt': '2024-01-01T00:00:00.000Z',
      'updatedAt': '2024-01-01T00:00:00.000Z',
    },
  }),
  statusCode: 200,
  requestOptions: RequestOptions(),
);

/// BetterAuth's answer for no session: 200 with a null body.
Response<String> _noSession() => Response(
  data: 'null',
  statusCode: 200,
  requestOptions: RequestOptions(),
);

/// Matches an authenticated state for [userId].
Matcher isSessionOf(String userId) => isA<AuthStateAuthenticated>().having(
  (s) => s.session.user.id,
  'user id',
  userId,
);

/// The web session monitor (#432): what a tab does when another tab signs in
/// or out or clears the cookie (#552), when the page regains attention, and
/// when work asks whose session it is about to send as, with any of these
/// heard while the repository has a session read of its own out (#552), or
/// around a session ended in this tab only (#541).
///
/// Driven against the real repository over a mocked Dio, because the
/// behaviour that matters is the repository's — whether a read is refused,
/// whose session it adopts — and a fake repository would assert the
/// monitor against the author's model of it.
void main() {
  late MockDio dio;
  late WebAuthRepositoryImpl repo;
  late FakeSessionChannel channel;
  late StreamController<void> attention;
  late WebSessionMonitor monitor;

  setUpAll(() => registerFallbackValue(Options()));

  setUp(() {
    dio = MockDio();
    repo = WebAuthRepositoryImpl(identity: _identity(), dio: dio);
    channel = FakeSessionChannel();
    attention = StreamController<void>.broadcast();
    monitor = WebSessionMonitor(
      repository: repo,
      channel: channel,
      attention: attention.stream,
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

  DioException unreachable() => DioException(
    type: DioExceptionType.connectionError,
    requestOptions: RequestOptions(),
  );

  void failSessionRead() {
    when(() => dio.get<String>(_kSession, options: any(named: 'options')))
        .thenThrow(unreachable());
  }

  void stubNoSession() {
    when(() => dio.get<String>(_kSession, options: any(named: 'options')))
        .thenAnswer((_) async => _noSession());
  }

  /// Answers the credential POST with [grant].
  void stubSignIn(Future<Response<String>> grant) {
    when(
      () => dio.post<String>(
        _kSignIn,
        data: any(named: 'data'),
        options: any(named: 'options'),
      ),
    ).thenAnswer((_) => grant);
  }

  /// Answers the session reads in order, one each.
  void stubSessionReads(List<Future<Response<String>>> answers) {
    when(() => dio.get<String>(_kSession, options: any(named: 'options')))
        .thenAnswer((_) => answers.removeAt(0));
  }

  /// The warnings the auth loggers emit for the rest of the test.
  List<LogRecord> captureWarnings() {
    final records = <LogRecord>[];
    final previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    final subscription = Logger.root.onRecord.listen((record) {
      if (record.level >= Level.WARNING &&
          record.loggerName.startsWith('bge.web.auth')) {
        records.add(record);
      }
    });
    addTearDown(() async {
      await subscription.cancel();
      Logger.root.level = previousLevel;
    });
    return records;
  }

  Future<void> signedInAs(String userId) async {
    stubSession(userId);
    await repo.getSession();
    clearInteractions(dio);
  }

  group('confirm', () {
    test('is true while the cookie is still the scope user', () async {
      await signedInAs('user-a');
      stubSession('user-a');

      expect(await monitor.confirm('user-a'), SessionConfirmation.confirmed);
    });

    test('is false once the cookie is another user, and moves the tab to '
        'that user so the shell can switch', () async {
      await signedInAs('user-a');
      stubSession('user-b');

      expect(await monitor.confirm('user-a'), SessionConfirmation.notThisUser);
      expect(repo.currentAuthState, isSessionOf('user-b'));
    });

    test('calls made together share one read', () async {
      await signedInAs('user-a');
      stubSession('user-a');

      final answers = await Future.wait([
        monitor.confirm('user-a'),
        monitor.confirm('user-a'),
        monitor.confirm('user-a'),
      ]);

      expect(answers, everyElement(SessionConfirmation.confirmed));
      verify(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .called(1);
    });

    test('an answer is kept until the page regains attention', () async {
      await signedInAs('user-a');
      stubSession('user-a');
      await monitor.confirm('user-a');

      expect(await monitor.confirm('user-a'), SessionConfirmation.confirmed);
      verify(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .called(1);

      stubSession('user-b');
      attention.add(null);
      await pumpEventQueue();

      expect(await monitor.confirm('user-a'), SessionConfirmation.notThisUser);
    });

    test('an answer is kept until another tab signs in', () async {
      await signedInAs('user-a');
      stubSession('user-a');
      await monitor.confirm('user-a');

      stubSession('user-b');
      channel.deliver(SessionChange.signedIn);

      expect(await monitor.confirm('user-a'), SessionConfirmation.notThisUser);
      expect(await monitor.confirm('user-b'), SessionConfirmation.confirmed);
    });

    test('is false when the server cannot be reached, and asks again next '
        'time rather than keeping that', () async {
      await signedInAs('user-a');
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenThrow(
            DioException(
              type: DioExceptionType.connectionError,
              requestOptions: RequestOptions(),
            ),
          );

      expect(await monitor.confirm('user-a'), SessionConfirmation.unanswered);

      stubSession('user-a');
      expect(await monitor.confirm('user-a'), SessionConfirmation.confirmed);
    });

    test('is false in a tab another tab signed out', () async {
      await signedInAs('user-a');
      channel.deliver(SessionChange.signedOut);
      await pumpEventQueue();

      expect(await monitor.confirm('user-a'), SessionConfirmation.notThisUser);
      verifyZeroInteractions(dio);
    });

    // The rehydrate trigger hears focus through Flutter's lifecycle, the
    // monitor through its own DOM listener, and the two run in one dispatch
    // in an order neither controls. A hydrate the trigger starts can call in
    // before the monitor has heard the event that should void its answer.
    test(
      'an event in the same task as the call voids the kept answer',
      () async {
        await signedInAs('user-a');
        stubSession('user-a');
        await monitor.confirm('user-a');

        final answer = monitor.confirm('user-a');
        stubSession('user-b');
        attention.add(null);

        expect(await answer, SessionConfirmation.notThisUser);
      },
    );
  });

  group('what this tab does', () {
    test('a sign-out here is posted to the other tabs, and the cookie its '
        'revocation cleared after it', () async {
      await signedInAs('user-a');
      when(() => dio.post<String>(any(), options: any(named: 'options')))
          .thenAnswer(
            (_) async => Response<String>(
              statusCode: 200,
              requestOptions: RequestOptions(),
            ),
          );

      await repo.signOut();
      await pumpEventQueue();

      expect(channel.posted, [
        SessionChange.signedOut,
        SessionChange.cookieCleared,
      ]);
    });

    test('a broadcast it heard is not posted back', () async {
      await signedInAs('user-a');
      stubSession('user-b');

      channel
        ..deliver(SessionChange.signedOut)
        ..deliver(SessionChange.signedIn);
      await pumpEventQueue();

      expect(channel.posted, isEmpty);
    });
  });

  group('the page regaining attention', () {
    test('re-reads the cookie, which catches a sign-in no broadcast reached '
        'this tab with', () async {
      await signedInAs('user-a');

      stubSession('user-b');
      attention.add(null);
      await pumpEventQueue();

      expect(repo.currentAuthState, isSessionOf('user-b'));
    });

    test('leaves the startup check to decide on its own', () async {
      stubSession('user-a');

      attention.add(null);
      await pumpEventQueue();

      verifyZeroInteractions(dio);
      expect(repo.currentAuthState, const AuthStateUnknown());
    });

    test('during the startup check, costs no read once the check has '
        'decided', () async {
      attention.add(null);
      await pumpEventQueue();

      stubSession('user-a');
      await repo.getSession();
      await pumpEventQueue();

      verify(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .called(1);
    });

    test('after a startup check that failed, re-reads the cookie', () async {
      failSessionRead();
      await expectLater(
        repo.getSession(),
        throwsA(isA<AuthNetworkException>()),
      );

      stubSession('user-a');
      attention.add(null);
      await pumpEventQueue();

      expect(repo.currentAuthState, isSessionOf('user-a'));
    });

    test(
      'an attention event while a later session read is out is read once it '
      'settles',
      () async {
        await signedInAs('user-a');
        final later = Completer<Response<String>>();
        final answers = [later.future, Future.value(_sessionFor('user-b'))];
        when(() => dio.get<String>(_kSession, options: any(named: 'options')))
            .thenAnswer((_) => answers.removeAt(0));

        final reading = repo.getSession();
        attention.add(null);
        await pumpEventQueue();
        verify(() => dio.get<String>(_kSession, options: any(named: 'options')))
            .called(1);

        later.complete(_sessionFor('user-a'));
        await reading;
        await pumpEventQueue();

        verify(() => dio.get<String>(_kSession, options: any(named: 'options')))
            .called(1);
        expect(repo.currentAuthState, isSessionOf('user-b'));
      },
    );

    // A click on Retry brings the page back too, so this read and the check
    // Retry starts are out together. The bloc ignores the repository while
    // the check runs, so if the check then fails, only another read tells
    // it what this one found.
    test('a re-read that lands while a later check is out is read again once '
        'the check has failed', () async {
      failSessionRead();
      await expectLater(
        repo.getSession(),
        throwsA(isA<AuthNetworkException>()),
      );
      final reread = Completer<Response<String>>();
      final check = Completer<Response<String>>();
      final answers = [
        reread.future,
        check.future,
        Future.value(_sessionFor('user-a')),
      ];
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => answers.removeAt(0));

      attention.add(null);
      await pumpEventQueue();
      final failed = expectLater(
        repo.getSession(),
        throwsA(isA<AuthNetworkException>()),
      );
      reread.complete(_sessionFor('user-a'));
      await pumpEventQueue();

      final afterCheck = <AuthState>[];
      final subscription = repo.watchAuthState().skip(1).listen(afterCheck.add);
      addTearDown(subscription.cancel);
      check.completeError(unreachable());
      await failed;
      await pumpEventQueue();

      expect(afterCheck, [isSessionOf('user-a')]);
    });

    // Each event is a separate return to the page; the bindings fold the
    // focus and visibilitychange of one return into one. The cookie can
    // change between two returns with no broadcast, from a build of the app
    // that sends none, and the first return's read may have left before it.
    test('again before the first read is back reads again, and the later '
        'answer stands', () async {
      await signedInAs('user-a');
      final slow = Completer<Response<String>>();
      final answers = [slow.future, Future.value(_sessionFor('user-b'))];
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => answers.removeAt(0));

      attention.add(null);
      await pumpEventQueue();
      attention.add(null);
      await pumpEventQueue();
      slow.complete(_sessionFor('user-a'));
      await pumpEventQueue();

      expect(repo.currentAuthState, isSessionOf('user-b'));
      expect(await monitor.confirm('user-a'), SessionConfirmation.notThisUser);
    });

    test('after a broadcast, reads again though a read is still out', () async {
      await signedInAs('user-a');
      final slow = Completer<Response<String>>();
      final answers = [slow.future, Future.value(_sessionFor('user-b'))];
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => answers.removeAt(0));

      attention.add(null);
      await pumpEventQueue();
      channel.deliver(SessionChange.signedIn);
      attention.add(null);
      await pumpEventQueue();
      slow.complete(_sessionFor('user-a'));
      await pumpEventQueue();

      expect(repo.currentAuthState, isSessionOf('user-b'));
    });
  });

  group('a broadcast from another tab', () {
    test('a sign-out ends the session here, without a request', () async {
      await signedInAs('user-a');

      channel.deliver(SessionChange.signedOut);
      await pumpEventQueue();

      expect(repo.currentAuthState, const AuthStateUnauthenticated());
      verifyZeroInteractions(dio);
    });

    test('a sign-in after it re-reads the cookie and takes the new user, '
        'though the sign-out left the latch up', () async {
      await signedInAs('user-a');
      channel.deliver(SessionChange.signedOut);
      await pumpEventQueue();

      stubSession('user-b');
      channel.deliver(SessionChange.signedIn);
      await pumpEventQueue();

      expect(repo.currentAuthState, isSessionOf('user-b'));
    });

    // The bloc ignores the repository while its startup check runs, so a
    // read landing then would move the repository and leave the bloc behind.
    // But the check's own read may have left before the other tab's cookie
    // existed, so it is read again once the check has decided.
    test('a sign-in during the startup check is read again once the check '
        'has decided', () async {
      channel.deliver(SessionChange.signedIn);
      await pumpEventQueue();
      verifyZeroInteractions(dio);

      final answers = [_noSession(), _sessionFor('user-b')];
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) async => answers.removeAt(0));
      await repo.getSession();
      await pumpEventQueue();

      expect(repo.currentAuthState, isSessionOf('user-b'));
    });

    test('a sign-in during a startup check that then fails is read once it '
        'has failed', () async {
      final check = Completer<Response<String>>();
      final answers = [check.future, Future.value(_sessionFor('user-b'))];
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => answers.removeAt(0));

      final failed = expectLater(
        repo.getSession(),
        throwsA(isA<AuthNetworkException>()),
      );
      channel.deliver(SessionChange.signedIn);
      await pumpEventQueue();
      check.completeError(unreachable());
      await failed;
      await pumpEventQueue();

      expect(repo.currentAuthState, isSessionOf('user-b'));
    });

    test(
      'a sign-in after a startup check that failed is read at once',
      () async {
        failSessionRead();
        await expectLater(
          repo.getSession(),
          throwsA(isA<AuthNetworkException>()),
        );

        stubSession('user-b');
        channel.deliver(SessionChange.signedIn);
        await pumpEventQueue();

        expect(repo.currentAuthState, isSessionOf('user-b'));
      },
    );

    // The sign-out moves the repository to unauthenticated, so the state no
    // longer says that the check is running. Its answer, overtaken by the
    // sign-out, is discarded.
    test('a sign-out then a sign-in during the startup check ends on the new '
        'session', () async {
      final check = Completer<Response<String>>();
      final answers = [check.future, Future.value(_sessionFor('user-b'))];
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => answers.removeAt(0));

      final checking = repo.getSession();
      channel
        ..deliver(SessionChange.signedOut)
        ..deliver(SessionChange.signedIn);
      await pumpEventQueue();
      verify(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .called(1);

      check.complete(_sessionFor('user-a'));
      expect(await checking, isNull);
      await pumpEventQueue();

      expect(repo.currentAuthState, isSessionOf('user-b'));
    });

    test('two sign-ins during one check owe one read', () async {
      final check = Completer<Response<String>>();
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => check.future);

      final checking = repo.getSession();
      channel
        ..deliver(SessionChange.signedIn)
        ..deliver(SessionChange.signedIn);
      await pumpEventQueue();
      check.complete(_sessionFor('user-a'));
      await checking;
      await pumpEventQueue();
      verify(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .called(2);

      // Paid, so a later read owes nothing.
      await repo.getSession();
      await pumpEventQueue();
      verify(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .called(1);
    });

    // The read still out left under the old cookie, and can land after the
    // confirmation's own read of the new one. It then puts the old user back
    // until the read it owes has answered.
    test('a confirmation given while a session read is out does not outlive '
        "that read's older answer", () async {
      await signedInAs('user-a');
      final later = Completer<Response<String>>();
      final owed = Completer<Response<String>>();
      final answers = [
        later.future,
        Future.value(_sessionFor('user-b')),
        owed.future,
      ];
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => answers.removeAt(0));

      final reading = repo.getSession();
      channel.deliver(SessionChange.signedIn);
      expect(await monitor.confirm('user-b'), SessionConfirmation.confirmed);

      later.complete(_sessionFor('user-a'));
      await reading;
      final confirming = monitor.confirm('user-a');
      await pumpEventQueue();
      owed.complete(_sessionFor('user-b'));

      expect(await confirming, SessionConfirmation.notThisUser);
      expect(repo.currentAuthState, isSessionOf('user-b'));
    });

    test('a confirmation given while two session reads are out does not '
        'outlive the older answer of the first to settle', () async {
      await signedInAs('user-a');
      final first = Completer<Response<String>>();
      final second = Completer<Response<String>>();
      final answers = [first.future, second.future];
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer(
            (_) => answers.isEmpty
                ? Future.value(_sessionFor('user-b'))
                : answers.removeAt(0),
          );

      final reads = [repo.getSession(), repo.getSession()];
      channel.deliver(SessionChange.signedIn);
      expect(await monitor.confirm('user-b'), SessionConfirmation.confirmed);

      first.complete(_sessionFor('user-a'));
      await reads[0];
      expect(repo.currentAuthState, isSessionOf('user-a'));
      expect(await monitor.confirm('user-a'), SessionConfirmation.notThisUser);

      second.complete(_sessionFor('user-a'));
      await reads[1];
      await pumpEventQueue();
      expect(repo.currentAuthState, isSessionOf('user-b'));
    });

    // Another tab's revocation deletes the cookie by name, so it takes one a
    // sign-in here set just before it landed (#552).
    test('a cleared cookie ends the session of a tab still showing '
        'one', () async {
      await signedInAs('user-a');

      stubNoSession();
      channel.deliver(SessionChange.cookieCleared);
      await pumpEventQueue();

      expect(repo.currentAuthState, const AuthStateUnauthenticated());
    });

    test('a cleared cookie never latches: a session the cookie still holds is '
        'kept', () async {
      await signedInAs('user-a');

      stubSession('user-b');
      channel.deliver(SessionChange.cookieCleared);
      await pumpEventQueue();
      expect(repo.currentAuthState, isSessionOf('user-b'));

      expect((await repo.getSession())?.user.id, 'user-b');
    });

    // Every ordinary sign-out reaches the other tabs as these two.
    test('a cleared cookie heard by a tab signed out elsewhere sends no '
        'read, and warns of none refused', () async {
      await signedInAs('user-a');
      final warnings = captureWarnings();

      channel
        ..deliver(SessionChange.signedOut)
        ..deliver(SessionChange.cookieCleared);
      await pumpEventQueue();

      verifyZeroInteractions(dio);
      expect(warnings, isEmpty);
      expect(repo.currentAuthState, const AuthStateUnauthenticated());
    });

    // Signed out, but not refusing reads: the sign-in's read is out, and
    // left before the cookie was cleared.
    test('a cleared cookie while the read for a sign-in elsewhere is out reads '
        'again', () async {
      await signedInAs('user-a');
      final signedIn = Completer<Response<String>>();
      stubSessionReads([signedIn.future, Future.value(_noSession())]);

      channel
        ..deliver(SessionChange.signedOut)
        ..deliver(SessionChange.signedIn);
      await pumpEventQueue();
      channel.deliver(SessionChange.cookieCleared);
      await pumpEventQueue();
      signedIn.complete(_sessionFor('user-b'));
      await pumpEventQueue();

      expect(repo.currentAuthState, const AuthStateUnauthenticated());
    });

    test('a cleared cookie refused during the startup check is covered by the '
        'read of the sign-in that lifts the latch', () async {
      final check = Completer<Response<String>>();
      stubSessionReads([check.future, Future.value(_sessionFor('user-b'))]);

      final checking = repo.getSession();
      channel
        ..deliver(SessionChange.signedOut)
        ..deliver(SessionChange.cookieCleared)
        ..deliver(SessionChange.signedIn);
      await pumpEventQueue();
      check.complete(_sessionFor('user-a'));
      expect(await checking, isNull);
      await pumpEventQueue();

      expect(repo.currentAuthState, isSessionOf('user-b'));
    });

    test('a cleared cookie during the startup check is read once the check '
        'settles', () async {
      final check = Completer<Response<String>>();
      stubSessionReads([check.future, Future.value(_noSession())]);

      final checking = repo.getSession();
      channel.deliver(SessionChange.cookieCleared);
      await pumpEventQueue();
      verify(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .called(1);

      check.complete(_sessionFor('user-a'));
      expect((await checking)?.user.id, 'user-a');
      await pumpEventQueue();

      verify(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .called(1);
      expect(repo.currentAuthState, const AuthStateUnauthenticated());
    });

    // That read left before the cookie the sign-in here set.
    test('a cleared cookie whose read a sign-in here overtook does not undo '
        'it', () async {
      stubNoSession();
      await repo.getSession();
      final grant = Completer<Response<String>>();
      final reread = Completer<Response<String>>();
      stubSignIn(grant.future);
      stubSessionReads([reread.future, Future.value(_sessionFor('user-a'))]);

      final signingIn = repo.signIn(email: 'a@example.com', password: 'pw');
      channel.deliver(SessionChange.cookieCleared);
      await pumpEventQueue();
      grant.complete(_grantFor('user-a'));
      expect((await signingIn).user.id, 'user-a');
      reread.complete(_noSession());
      await pumpEventQueue();

      expect(repo.currentAuthState, isSessionOf('user-a'));
    });

    test('a cleared cookie read before the grant of a sign-in here leaves the '
        'sign-in to finish', () async {
      stubNoSession();
      await repo.getSession();
      final grant = Completer<Response<String>>();
      stubSignIn(grant.future);

      final signingIn = repo.signIn(email: 'a@example.com', password: 'pw');
      clearInteractions(dio);
      channel.deliver(SessionChange.cookieCleared);
      await pumpEventQueue();
      verify(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .called(1);
      stubSession('user-a');
      grant.complete(_grantFor('user-a'));

      expect((await signingIn).user.id, 'user-a');
      expect(repo.currentAuthState, isSessionOf('user-a'));
    });

    // Race 3's own window: the other tab's revocation lands just after this
    // tab's grant, while the read that settles the grant is out.
    test('a cleared cookie while a sign-in here settles is not undone by that '
        "sign-in's older answer", () async {
      stubNoSession();
      await repo.getSession();
      final reconcile = Completer<Response<String>>();
      stubSignIn(Future.value(_grantFor('user-a')));
      stubSessionReads([
        reconcile.future,
        Future.value(_noSession()),
        Future.value(_noSession()),
      ]);

      final signingIn = expectLater(
        repo.signIn(email: 'a@example.com', password: 'pw'),
        throwsA(isA<AuthSupersededException>()),
      );
      await pumpEventQueue();
      channel.deliver(SessionChange.cookieCleared);
      await pumpEventQueue();
      reconcile.complete(_sessionFor('user-a'));
      await signingIn;

      expect(repo.currentAuthState, const AuthStateUnauthenticated());
      expect(await monitor.confirm('user-a'), SessionConfirmation.notThisUser);
    });

    test('a cleared cookie while a sign-in here settles keeps the session '
        'the cookie still holds', () async {
      stubNoSession();
      await repo.getSession();
      final reconcile = Completer<Response<String>>();
      stubSignIn(Future.value(_grantFor('user-a')));
      stubSessionReads([
        reconcile.future,
        Future.value(_sessionFor('user-a')),
        Future.value(_sessionFor('user-a')),
      ]);

      final signingIn = repo.signIn(email: 'a@example.com', password: 'pw');
      await pumpEventQueue();
      channel.deliver(SessionChange.cookieCleared);
      await pumpEventQueue();
      reconcile.complete(_sessionFor('user-a'));

      expect((await signingIn).user.id, 'user-a');
      expect(repo.currentAuthState, isSessionOf('user-a'));
    });

    // The cookie is still live until this tab's own revocation lands, and a
    // failed one leaves it live.
    test("a cleared cookie refused over a sign-in made during this tab's own "
        'sign-out is read when the sign-out resolves', () async {
      await signedInAs('user-a');
      final revocation = Completer<Response<String>>();
      when(() => dio.post<String>(_kSignOut, options: any(named: 'options')))
          .thenAnswer((_) => revocation.future);
      stubSignIn(Future.value(_grantFor('user-b')));
      stubSession('user-b');

      final signingOut = repo.signOut();
      await repo.signIn(email: 'b@example.com', password: 'pw');
      expect(repo.currentAuthState, isSessionOf('user-b'));
      stubNoSession();
      channel.deliver(SessionChange.cookieCleared);
      await pumpEventQueue();
      revocation.completeError(unreachable());
      await signingOut;

      expect(repo.currentAuthState, const AuthStateUnauthenticated());
    });

    test("a cleared cookie while this tab's own sign-out is out sends no "
        'read, and neither does one after it failed', () async {
      await signedInAs('user-a');
      final revocation = Completer<Response<String>>();
      when(() => dio.post<String>(_kSignOut, options: any(named: 'options')))
          .thenAnswer((_) => revocation.future);

      final signingOut = repo.signOut();
      channel.deliver(SessionChange.cookieCleared);
      await pumpEventQueue();
      revocation.completeError(unreachable());
      await signingOut;
      channel.deliver(SessionChange.cookieCleared);
      await pumpEventQueue();

      verifyNever(() => dio.get<String>(any(), options: any(named: 'options')));
      expect(repo.currentAuthState, const AuthStateUnauthenticated());
    });

    test('a cleared cookie whose read is out when this tab signs out does not '
        'sign it back in', () async {
      await signedInAs('user-a');
      final reread = Completer<Response<String>>();
      stubSessionReads([reread.future]);
      when(() => dio.post<String>(_kSignOut, options: any(named: 'options')))
          .thenAnswer(
            (_) async =>
                Response(statusCode: 503, requestOptions: RequestOptions()),
          );

      channel.deliver(SessionChange.cookieCleared);
      await pumpEventQueue();
      await repo.signOut();
      reread.complete(_sessionFor('user-a'));
      await pumpEventQueue();

      expect(repo.currentAuthState, const AuthStateUnauthenticated());
    });

    test('a sign-in under a tab still presenting the old user moves it to '
        'the new one', () async {
      await signedInAs('user-a');

      stubSession('user-b');
      channel.deliver(SessionChange.signedIn);
      await pumpEventQueue();

      expect(repo.currentAuthState, isSessionOf('user-b'));
    });
  });

  // The session failed to start in this tab, and the cookie it could not use
  // is still live (#541).
  group('a session ended in this tab only', () {
    test('is not announced to the other tabs', () async {
      await signedInAs('user-a');

      await repo.endSessionHere();
      await pumpEventQueue();

      expect(channel.posted, isEmpty);
    });

    test('a tab that ended its session here is not signed back in by '
        'focus', () async {
      await signedInAs('user-a');
      await repo.endSessionHere();

      attention.add(null);
      await pumpEventQueue();

      verifyZeroInteractions(dio);
      expect(repo.currentAuthState, const AuthStateUnauthenticated());
    });

    test('a re-read already out from a focus does not restore it', () async {
      await signedInAs('user-a');
      final reread = Completer<Response<String>>();
      stubSessionReads([reread.future]);
      attention.add(null);
      await pumpEventQueue();

      await repo.endSessionHere();
      reread.complete(_sessionFor('user-a'));
      await pumpEventQueue();

      expect(repo.currentAuthState, const AuthStateUnauthenticated());
    });

    test('is not confirmed, and asking reads nothing', () async {
      await signedInAs('user-a');
      await repo.endSessionHere();

      expect(await monitor.confirm('user-a'), SessionConfirmation.notThisUser);
      verifyZeroInteractions(dio);
    });

    test('a cookie cleared in another tab does not restore it', () async {
      await signedInAs('user-a');
      await repo.endSessionHere();

      channel.deliver(SessionChange.cookieCleared);
      await pumpEventQueue();

      verifyZeroInteractions(dio);
      expect(repo.currentAuthState, const AuthStateUnauthenticated());
    });

    test('a read owed from before it does not restore it', () async {
      await signedInAs('user-a');
      final revalidation = Completer<Response<String>>();
      stubSessionReads([revalidation.future]);

      final revalidating = repo.getSession();
      attention.add(null);
      await pumpEventQueue();
      await repo.endSessionHere();
      revalidation.complete(_sessionFor('user-a'));
      expect(await revalidating, isNull);
      await pumpEventQueue();

      // The revalidation's alone: the read it made the focus owe is refused.
      verify(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .called(1);
      expect(repo.currentAuthState, const AuthStateUnauthenticated());
    });

    test('a sign-in here releases it', () async {
      await signedInAs('user-a');
      await repo.endSessionHere();
      stubSignIn(Future.value(_grantFor('user-a')));

      await repo.signIn(email: 'a@example.com', password: 'secret');
      attention.add(null);
      await pumpEventQueue();

      expect(repo.currentAuthState, isSessionOf('user-a'));
      // The sign-in's own read and the focus's.
      verify(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .called(2);
    });

    test('a sign-in in another tab releases it, and is read', () async {
      await signedInAs('user-a');
      await repo.endSessionHere();
      stubSession('user-b');

      channel.deliver(SessionChange.signedIn);
      await pumpEventQueue();

      expect(repo.currentAuthState, isSessionOf('user-b'));
    });

    // The cookie may no longer be the session that failed to start, so its
    // end does not hold this tab off the newer one.
    group('while a newer sign-in is still to be read', () {
      test("another tab's is read, and the tab settles on it", () async {
        await signedInAs('user-a');
        final reread = Completer<Response<String>>();
        stubSessionReads([reread.future]);
        channel.deliver(SessionChange.signedIn);
        await pumpEventQueue();

        expect(await repo.endSessionHere(), SessionEndScope.here);
        expect(repo.currentAuthState, const AuthStateUnauthenticated());
        expect(repo.refusesSessionReads, isFalse);
        reread.complete(_sessionFor('user-b'));
        await pumpEventQueue();

        expect(repo.currentAuthState, isSessionOf('user-b'));
      });

      test("another tab's whose read fails is read on the next "
          'focus', () async {
        await signedInAs('user-a');
        final reread = Completer<Response<String>>();
        stubSessionReads([reread.future]);
        channel.deliver(SessionChange.signedIn);
        await pumpEventQueue();

        await repo.endSessionHere();
        reread.completeError(unreachable());
        await pumpEventQueue();
        expect(repo.currentAuthState, const AuthStateUnauthenticated());

        stubSession('user-b');
        attention.add(null);
        await pumpEventQueue();

        expect(repo.currentAuthState, isSessionOf('user-b'));
      });

      test('one heard during the startup check is read once the check has '
          'settled', () async {
        final check = Completer<Response<String>>();
        final reread = Completer<Response<String>>();
        stubSessionReads([check.future, reread.future]);
        final checking = repo.getSession();
        channel.deliver(SessionChange.signedIn);
        await pumpEventQueue();
        check.complete(_sessionFor('user-a'));
        expect((await checking)?.user.id, 'user-a');

        await repo.endSessionHere();
        expect(repo.currentAuthState, const AuthStateUnauthenticated());
        reread.complete(_sessionFor('user-b'));
        await pumpEventQueue();

        expect(repo.currentAuthState, isSessionOf('user-b'));
      });

      test("this tab's own is settled, and the tab shows it", () async {
        stubNoSession();
        await repo.getSession();
        final grant = Completer<Response<String>>();
        stubSignIn(grant.future);
        final signingIn = repo.signIn(
          email: 'c@example.com',
          password: 'secret',
        );
        stubSession('user-b');
        channel.deliver(SessionChange.signedIn);
        await pumpEventQueue();
        expect(repo.currentAuthState, isSessionOf('user-b'));

        final reconcile = Completer<Response<String>>();
        stubSessionReads([reconcile.future]);
        grant.complete(_grantFor('user-c'));
        await pumpEventQueue();
        await repo.endSessionHere();
        expect(repo.currentAuthState, const AuthStateUnauthenticated());
        reconcile.complete(_sessionFor('user-c'));

        expect((await signingIn).user.id, 'user-c');
        expect(repo.currentAuthState, isSessionOf('user-c'));
        expect(repo.refusesSessionReads, isFalse);
      });

      test('a read that left before that sign-in does not restore the session '
          'that ended', () async {
        await signedInAs('user-a');
        final revalidation = Completer<Response<String>>();
        final reread = Completer<Response<String>>();
        stubSessionReads([revalidation.future, reread.future]);
        final revalidating = repo.getSession();
        channel.deliver(SessionChange.signedIn);
        await pumpEventQueue();

        await repo.endSessionHere();
        revalidation.complete(_sessionFor('user-a'));
        expect(await revalidating, isNull);
        await pumpEventQueue();
        expect(repo.currentAuthState, const AuthStateUnauthenticated());

        reread.complete(_sessionFor('user-b'));
        await pumpEventQueue();
        expect(repo.currentAuthState, isSessionOf('user-b'));
      });

      // What was heard can be the very sign-in this session came from, and
      // that session fails again. It must not start over without end.
      test('one that turns out to be the session that ended is tried once '
          'more, and a second end latches', () async {
        await signedInAs('user-a');
        final reread = Completer<Response<String>>();
        stubSessionReads([reread.future]);
        channel.deliver(SessionChange.signedIn);
        await pumpEventQueue();

        await repo.endSessionHere();
        reread.complete(_sessionFor('user-a'));
        await pumpEventQueue();
        expect(repo.currentAuthState, isSessionOf('user-a'));

        await repo.endSessionHere();
        expect(repo.refusesSessionReads, isTrue);
        stubSession('user-a');
        attention.add(null);
        await pumpEventQueue();
        expect(repo.currentAuthState, const AuthStateUnauthenticated());
      });

      test('a sign-out in another tab after it discards that read and '
          'latches', () async {
        await signedInAs('user-a');
        final reread = Completer<Response<String>>();
        stubSessionReads([reread.future]);
        channel.deliver(SessionChange.signedIn);
        await pumpEventQueue();

        await repo.endSessionHere();
        channel.deliver(SessionChange.signedOut);
        await pumpEventQueue();
        reread.complete(_sessionFor('user-b'));
        await pumpEventQueue();

        expect(repo.currentAuthState, const AuthStateUnauthenticated());
        expect(repo.refusesSessionReads, isTrue);
      });
    });

    // Nothing newer is left to read in these, so the latch goes up.
    group('once the newest sign-in has been read', () {
      test("another tab's is ended with the latch up", () async {
        await signedInAs('user-a');
        stubSession('user-b');
        channel.deliver(SessionChange.signedIn);
        await pumpEventQueue();
        expect(repo.currentAuthState, isSessionOf('user-b'));

        await repo.endSessionHere();

        expect(repo.refusesSessionReads, isTrue);
      });

      test("this tab's own is ended with the latch up", () async {
        stubSignIn(Future.value(_grantFor('user-c')));
        stubSession('user-c');
        await repo.signIn(email: 'c@example.com', password: 'secret');

        await repo.endSessionHere();

        expect(repo.refusesSessionReads, isTrue);
      });

      test("this tab's own, kept though its read could not be answered, is "
          'ended with the latch up', () async {
        stubSignIn(Future.value(_grantFor('user-c')));
        failSessionRead();
        await repo.signIn(email: 'c@example.com', password: 'secret');
        expect(repo.currentAuthState, isSessionOf('user-c'));

        await repo.endSessionHere();

        expect(repo.refusesSessionReads, isTrue);
      });
    });
  });
}
