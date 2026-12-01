import 'dart:async';
import 'dart:convert';

import 'package:bge_test_support/domain.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';

import 'package:web_network/src/auth/provider_sign_in_bindings.dart';
import 'package:web_network/src/auth/session_channel.dart';
import 'package:web_network/src/auth/web_auth_repository_impl.dart';

class MockDio extends Mock implements Dio {}

const _kSession = '$testAuthBasePath/get-session';
const _kSignOut = '$testAuthBasePath/sign-out';
const _kSignIn = '$testAuthBasePath/sign-in/email';

ServerIdentity _identity() => testServerIdentity().copyWith(
  strategies: [testEmailAndPasswordStrategy(signUpDisabled: true)],
);

Response<String> _grantFor(String userId, {bool carriesSession = true}) =>
    Response(
      data: jsonEncode({
        'token': carriesSession ? 'grant-$userId' : null,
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

Response<String> _ok() =>
    Response(statusCode: 200, requestOptions: RequestOptions());

/// The three entry points another tab's broadcast drives (#432, #552), what
/// this tab announces to the others, and what the session monitor reads with
/// and waits on (#552).
///
/// Every tab holds its own copy of this repository over one shared cookie.
/// A sign-out, a sign-in or a cleared cookie in one tab reaches the others
/// only as a broadcast, and the entry points are what a receiving tab does
/// with it.
void main() {
  late MockDio dio;
  late WebAuthRepositoryImpl repo;

  setUpAll(() => registerFallbackValue(Options()));

  setUp(() {
    dio = MockDio();
    repo = WebAuthRepositoryImpl(identity: _identity(), dio: dio);
  });

  tearDown(() async => repo.onDispose());

  void stubSession(String userId) {
    when(() => dio.get<String>(_kSession, options: any(named: 'options')))
        .thenAnswer((_) async => _sessionFor(userId));
  }

  DioException unreachable() => DioException(
    type: DioExceptionType.connectionError,
    requestOptions: RequestOptions(path: _kSession),
  );

  void stubSignIn(Response<String> grant) {
    when(
      () => dio.post<String>(
        _kSignIn,
        data: any(named: 'data'),
        options: any(named: 'options'),
      ),
    ).thenAnswer((_) async => grant);
  }

  group('signedOutInAnotherTab', () {
    test('ends the session here without sending a revocation', () async {
      stubSession('user-a');
      await repo.getSession();

      repo.signedOutInAnotherTab();

      expect(repo.currentAuthState, const AuthStateUnauthenticated());
      verifyNever(
        () => dio.post<String>(any(), options: any(named: 'options')),
      );
    });

    test('refuses later session reads, as a failed revocation would, so a '
        'cookie the other tab could not revoke is not adopted here', () async {
      stubSession('user-a');
      await repo.getSession();

      repo.signedOutInAnotherTab();
      clearInteractions(dio);

      expect(await repo.getSession(), isNull);
      verifyNever(() => dio.get<String>(any(), options: any(named: 'options')));
      expect(repo.currentAuthState, const AuthStateUnauthenticated());
    });
  });

  group('signedInInAnotherTab', () {
    test('releases the latch a sign-out broadcast raised, so the next read '
        'adopts the new user', () async {
      stubSession('user-a');
      await repo.getSession();
      repo
        ..signedOutInAnotherTab()
        ..signedInInAnotherTab();
      stubSession('user-b');

      final session = await repo.getSession();
      expect(session?.user.id, 'user-b');
      expect(
        repo.currentAuthState,
        isA<AuthStateAuthenticated>().having(
          (s) => s.session.user.id,
          'user id',
          'user-b',
        ),
      );
    });

    test('a revocation of this tab that fails after the other tab signed in '
        'does not latch over the cookie that sign-in set', () async {
      stubSession('user-a');
      await repo.getSession();
      when(() => dio.post<String>(_kSignOut, options: any(named: 'options')))
          .thenAnswer(
            (_) async => Response<String>(
              statusCode: 500,
              requestOptions: RequestOptions(),
            ),
          );

      final signingOut = repo.signOut();
      repo.signedInInAnotherTab();
      await signingOut;

      stubSession('user-b');
      expect((await repo.getSession())?.user.id, 'user-b');
    });

    test('a revocation of this tab that fails after the other tab signed in '
        "reads that sign-in's cookie, which was refused while it was "
        'out', () async {
      stubSession('user-a');
      await repo.getSession();
      final revocation = Completer<Response<String>>();
      when(() => dio.post<String>(_kSignOut, options: any(named: 'options')))
          .thenAnswer((_) => revocation.future);

      final signingOut = repo.signOut();
      repo.signedInInAnotherTab();
      stubSession('user-b');
      await repo.rereadSession();
      expect(repo.currentAuthState, const AuthStateUnauthenticated());

      revocation.complete(
        Response<String>(
          statusCode: 500,
          requestOptions: RequestOptions(),
        ),
      );
      await signingOut;

      expect(
        repo.currentAuthState,
        isA<AuthStateAuthenticated>().having(
          (s) => s.session.user.id,
          'user id',
          'user-b',
        ),
      );
    });

    test('a revocation of this tab that fails after the other tab signed in '
        'and then out does not read its cookie back', () async {
      stubSession('user-a');
      await repo.getSession();
      final revocation = Completer<Response<String>>();
      when(() => dio.post<String>(_kSignOut, options: any(named: 'options')))
          .thenAnswer((_) => revocation.future);

      final signingOut = repo.signOut();
      repo
        ..signedInInAnotherTab()
        ..signedOutInAnotherTab();
      // The other tab's revocation failed too, so its cookie is still live.
      stubSession('user-b');
      clearInteractions(dio);

      revocation.complete(
        Response<String>(
          statusCode: 500,
          requestOptions: RequestOptions(),
        ),
      );
      await signingOut;

      expect(repo.currentAuthState, const AuthStateUnauthenticated());
      verifyNever(() => dio.get<String>(any(), options: any(named: 'options')));
    });

    test("a sign-in here whose reconcile lands after the other tab's newer "
        'cookie was read does not put this tab back on its own', () async {
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) async => _noSession());
      await repo.getSession();

      // This tab's reconcile left under its own cookie and is slow. The
      // other tab's sign-in replaces the cookie, and the read after its
      // broadcast comes back first.
      final reconcile = Completer<Response<String>>();
      final answers = [
        reconcile.future,
        Future.value(_sessionFor('user-b')),
        Future.value(_sessionFor('user-b')),
      ];
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => answers.removeAt(0));
      stubSignIn(_grantFor('user-a'));

      final signingIn = repo.signIn(email: 'a@example.com', password: 'pw');
      await pumpEventQueue();
      repo.signedInInAnotherTab();
      await repo.rereadSession();

      reconcile.complete(_sessionFor('user-a'));
      final session = await signingIn;

      expect(session.user.id, 'user-b');
      expect(
        repo.currentAuthState,
        isA<AuthStateAuthenticated>().having(
          (s) => s.session.user.id,
          'user id',
          'user-b',
        ),
      );
    });

    test('a sign-in here whose reconcile cannot be answered after the other '
        'tab signed in does not keep its own grant', () async {
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) async => _noSession());
      await repo.getSession();

      final reconcile = Completer<Response<String>>();
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => reconcile.future);
      stubSignIn(_grantFor('user-a'));

      final signingIn = repo.signIn(email: 'a@example.com', password: 'pw');
      await pumpEventQueue();
      repo.signedInInAnotherTab();
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenThrow(
            DioException(
              type: DioExceptionType.connectionError,
              requestOptions: RequestOptions(),
            ),
          );
      reconcile.complete(_sessionFor('user-a'));

      await expectLater(signingIn, throwsA(isA<AuthException>()));
      expect(repo.currentAuthState, isNot(isA<AuthStateAuthenticated>()));
    });

    test('a sign-in here whose reconcile cannot be answered after the other '
        "tab's cookie was read returns that tab's session rather than "
        'failing over it', () async {
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) async => _noSession());
      await repo.getSession();

      final reconcile = Completer<Response<String>>();
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => reconcile.future);
      stubSignIn(_grantFor('user-a'));

      final signingIn = repo.signIn(email: 'a@example.com', password: 'pw');
      await pumpEventQueue();
      repo.signedInInAnotherTab();
      stubSession('user-b');
      await repo.rereadSession();

      // The reconcile's first read is overtaken and asked again, and the
      // second cannot be answered.
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenThrow(
            DioException(
              type: DioExceptionType.connectionError,
              requestOptions: RequestOptions(),
            ),
          );
      reconcile.complete(_sessionFor('user-a'));

      final session = await signingIn;
      expect(session.user.id, 'user-b');
      expect(
        repo.currentAuthState,
        isA<AuthStateAuthenticated>().having(
          (s) => s.session.user.id,
          'user id',
          'user-b',
        ),
      );
    });

    test('a sign-in here whose reconcile lands after the other tab signed '
        'out, signed in again and its cookie was read returns that '
        'session rather than superseding it', () async {
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) async => _noSession());
      await repo.getSession();

      final reconcile = Completer<Response<String>>();
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => reconcile.future);
      stubSignIn(_grantFor('user-a'));

      final signingIn = repo.signIn(email: 'a@example.com', password: 'pw');
      await pumpEventQueue();
      repo
        ..signedOutInAnotherTab()
        ..signedInInAnotherTab();
      stubSession('user-b');
      await repo.rereadSession();

      // Discarded: a sign-in overtook it.
      reconcile.complete(_sessionFor('user-a'));

      final session = await signingIn;
      expect(session.user.id, 'user-b');
      expect(
        repo.currentAuthState,
        isA<AuthStateAuthenticated>().having(
          (s) => s.session.user.id,
          'user id',
          'user-b',
        ),
      );
    });

    test('a sign-in here whose reconcile fails after the other tab signed '
        'out, signed in again and its cookie was read returns that '
        'session rather than superseding it', () async {
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) async => _noSession());
      await repo.getSession();

      final reconcile = Completer<Response<String>>();
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => reconcile.future);
      stubSignIn(_grantFor('user-a'));

      final signingIn = repo.signIn(email: 'a@example.com', password: 'pw');
      await pumpEventQueue();
      repo
        ..signedOutInAnotherTab()
        ..signedInInAnotherTab();
      stubSession('user-b');
      await repo.rereadSession();

      reconcile.completeError(
        DioException(
          type: DioExceptionType.connectionError,
          requestOptions: RequestOptions(),
        ),
      );

      final session = await signingIn;
      expect(session.user.id, 'user-b');
      expect(
        repo.currentAuthState,
        isA<AuthStateAuthenticated>().having(
          (s) => s.session.user.id,
          'user id',
          'user-b',
        ),
      );
    });

    test(
      'a sign-in here whose reconcile lands after the other tab signed '
      'out and in again, before its cookie was read, is still superseded',
      () async {
        when(() => dio.get<String>(_kSession, options: any(named: 'options')))
            .thenAnswer((_) async => _noSession());
        await repo.getSession();

        final reconcile = Completer<Response<String>>();
        when(() => dio.get<String>(_kSession, options: any(named: 'options')))
            .thenAnswer((_) => reconcile.future);
        stubSignIn(_grantFor('user-a'));

        final signingIn = repo.signIn(email: 'a@example.com', password: 'pw');
        await pumpEventQueue();
        repo
          ..signedOutInAnotherTab()
          ..signedInInAnotherTab();

        reconcile.complete(_sessionFor('user-a'));

        await expectLater(signingIn, throwsA(isA<AuthSupersededException>()));
        expect(repo.currentAuthState, isNot(isA<AuthStateAuthenticated>()));
      },
    );
  });

  group('cookieClearedInAnotherTab', () {
    // A grant that declined a session set no cookie for the other tab's
    // revocation to delete, so the server's answer still stands (#552).
    test('while a sign-in here that was granted no session settles, still '
        'ends it as not granted', () async {
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) async => _noSession());
      await repo.getSession();
      final reconcile = Completer<Response<String>>();
      final answers = [reconcile.future, Future.value(_noSession())];
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => answers.removeAt(0));
      stubSignIn(_grantFor('user-a', carriesSession: false));

      final signingIn = expectLater(
        repo.signIn(email: 'a@example.com', password: 'pw'),
        throwsA(isA<AuthSessionNotGrantedException>()),
      );
      await pumpEventQueue();
      repo.cookieClearedInAnotherTab();
      reconcile.complete(_noSession());

      await signingIn;
    });

    test('twice while a sign-in here settles asks again each time', () async {
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) async => _noSession());
      await repo.getSession();
      final first = Completer<Response<String>>();
      final second = Completer<Response<String>>();
      final answers = [
        first.future,
        second.future,
        Future.value(_noSession()),
      ];
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => answers.removeAt(0));
      stubSignIn(_grantFor('user-a'));

      final signingIn = expectLater(
        repo.signIn(email: 'a@example.com', password: 'pw'),
        throwsA(isA<AuthSupersededException>()),
      );
      await pumpEventQueue();
      repo.cookieClearedInAnotherTab();
      first.complete(_sessionFor('user-a'));
      await pumpEventQueue();
      repo.cookieClearedInAnotherTab();
      second.complete(_sessionFor('user-a'));

      await signingIn;
      expect(repo.currentAuthState, const AuthStateUnauthenticated());
    });

    test('while a sign-in here settles keeps its grant when the read asked '
        'again cannot be answered', () async {
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) async => _noSession());
      await repo.getSession();
      final reconcile = Completer<Response<String>>();
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => reconcile.future);
      stubSignIn(_grantFor('user-a'));

      final signingIn = repo.signIn(email: 'a@example.com', password: 'pw');
      await pumpEventQueue();
      clearInteractions(dio);
      repo.cookieClearedInAnotherTab();
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenThrow(unreachable());
      reconcile.complete(_sessionFor('user-a'));

      expect((await signingIn).user.id, 'user-a');
      verify(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .called(1);
      expect(repo.currentAuthState, isA<AuthStateAuthenticated>());
    });

    test("while this tab's settle read is out discards it, so its older "
        'answer does not undo the read after it', () async {
      stubSession('user-a');
      await repo.getSession();
      final revocation = Completer<Response<String>>();
      when(() => dio.post<String>(_kSignOut, options: any(named: 'options')))
          .thenAnswer((_) => revocation.future);
      final settle = Completer<Response<String>>();
      final answers = [settle.future, Future.value(_noSession())];
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => answers.removeAt(0));

      final signingOut = repo.signOut();
      repo.signedInInAnotherTab();
      revocation.complete(
        Response(statusCode: 503, requestOptions: RequestOptions()),
      );
      await pumpEventQueue();
      repo.cookieClearedInAnotherTab();
      await repo.rereadSession();
      settle.complete(_sessionFor('user-b'));
      await signingOut;

      expect(answers, isEmpty);
      expect(repo.currentAuthState, const AuthStateUnauthenticated());
    });
  });

  group('rereadSession', () {
    test('a read a sign-in overtook does not undo it', () async {
      // The tab is on the sign-in form.
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) async => _noSession());
      await repo.getSession();

      // The page regains focus and re-reads, but slowly: the read left before
      // the sign-in's cookie existed. The sign-in's own read is quick.
      final slow = Completer<Response<String>>();
      final answers = [slow.future, Future.value(_sessionFor('user-a'))];
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => answers.removeAt(0));
      stubSignIn(_grantFor('user-a'));

      final rereading = repo.rereadSession();
      await repo.signIn(email: 'a@example.com', password: 'pw');
      slow.complete(_noSession());
      await rereading;

      expect(
        repo.currentAuthState,
        isA<AuthStateAuthenticated>().having(
          (s) => s.session.user.id,
          'user id',
          'user-a',
        ),
      );
    });

    test(
      'asks nothing while a sign-out latch is up, as getSession does',
      () async {
        stubSession('user-a');
        await repo.getSession();
        repo.signedOutInAnotherTab();
        clearInteractions(dio);

        await repo.rereadSession();

        verifyNever(
          () => dio.get<String>(any(), options: any(named: 'options')),
        );
        expect(repo.currentAuthState, const AuthStateUnauthenticated());
      },
    );
  });

  // What the session monitor holds its own reads back on (#552).
  group('sessionReadPending', () {
    /// How often [WebAuthRepositoryImpl.sessionReadsSettled] fired, once the
    /// event queue has run.
    late int settled;

    setUp(() {
      settled = 0;
      repo.sessionReadsSettled.listen((_) => settled += 1);
    });

    test('is true before any read, and false once the first settled', () async {
      expect(repo.sessionReadPending, isTrue);

      stubSession('user-a');
      await repo.getSession();

      expect(repo.sessionReadPending, isFalse);
    });

    test('is false once a first read has failed', () async {
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenThrow(unreachable());

      await expectLater(
        repo.getSession(),
        throwsA(isA<AuthNetworkException>()),
      );

      expect(repo.sessionReadPending, isFalse);
    });

    test('is true while one of two overlapping reads is out, and the settle '
        'fires once, after both', () async {
      final first = Completer<Response<String>>();
      final second = Completer<Response<String>>();
      final answers = [first.future, second.future];
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => answers.removeAt(0));

      final reads = [repo.getSession(), repo.getSession()];
      second.complete(_sessionFor('user-a'));
      await reads[1];
      await pumpEventQueue();
      expect(repo.sessionReadPending, isTrue);
      expect(settled, 0);

      first.complete(_sessionFor('user-a'));
      await reads[0];
      await pumpEventQueue();
      expect(repo.sessionReadPending, isFalse);
      expect(settled, 1);
    });

    test('a later read makes it true again until that read settles', () async {
      stubSession('user-a');
      await repo.getSession();
      final later = Completer<Response<String>>();
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => later.future);

      final reading = repo.getSession();
      expect(repo.sessionReadPending, isTrue);
      later.complete(_sessionFor('user-a'));
      await reading;

      expect(repo.sessionReadPending, isFalse);
    });

    test('the settle fires once for a read that throws', () async {
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenThrow(unreachable());

      await expectLater(
        repo.getSession(),
        throwsA(isA<AuthNetworkException>()),
      );
      await pumpEventQueue();

      expect(settled, 1);
    });

    test('the settle fires once for a read the latch refuses', () async {
      repo.signedOutInAnotherTab();

      expect(await repo.getSession(), isNull);
      await pumpEventQueue();

      verifyNever(() => dio.get<String>(any(), options: any(named: 'options')));
      expect(settled, 1);
      expect(repo.sessionReadPending, isFalse);
    });

    // `AuthBloc` awaits the startup check's read, and what the settle starts
    // must not overtake the state the check lands on.
    test('whoever awaited a read hears how it ended before the settle, '
        'answered, failed or refused', () async {
      final order = <String>[];
      repo.sessionReadsSettled.listen((_) => order.add('settled'));
      final answered = Completer<Response<String>>();
      final failed = Completer<Response<String>>();
      final answers = [answered.future, failed.future];
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => answers.removeAt(0));
      Future<void> read() async {
        try {
          final session = await repo.getSession();
          order.add(session == null ? 'refused' : 'answered');
        } on AuthNetworkException {
          order.add('failed');
        }
      }

      final first = read();
      answered.complete(_sessionFor('user-a'));
      await first;
      await pumpEventQueue();
      final second = read();
      failed.completeError(unreachable());
      await second;
      await pumpEventQueue();
      repo.signedOutInAnotherTab();
      await read();
      await pumpEventQueue();

      expect(order, [
        'answered',
        'settled',
        'failed',
        'settled',
        'refused',
        'settled',
      ]);
    });

    // `AuthBloc` bounds the check by a budget when a session is cached.
    test('a caller that bounds its wait hears how the read ended before the '
        'settle too', () async {
      final order = <String>[];
      repo.sessionReadsSettled.listen((_) => order.add('settled'));
      final out = Completer<Response<String>>();
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => out.future);
      Future<void> read() async {
        await repo.getSession().timeout(const Duration(seconds: 4));
        order.add('answered');
      }

      final reading = read();
      out.complete(_sessionFor('user-a'));
      await reading;
      await pumpEventQueue();

      expect(order, ['answered', 'settled']);
    });

    test('rereadSession counts as no read', () async {
      stubSession('user-a');
      await repo.getSession();
      await pumpEventQueue();
      final reread = Completer<Response<String>>();
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => reread.future);

      final rereading = repo.rereadSession();
      expect(repo.sessionReadPending, isFalse);
      reread.complete(_sessionFor('user-a'));
      await rereading;
      await pumpEventQueue();

      expect(settled, 1);
    });

    test('a read that settles after dispose answers as it would have, and '
        'fires nothing', () async {
      final out = Completer<Response<String>>();
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) => out.future);

      final reading = repo.getSession();
      await repo.onDispose();
      out.complete(_sessionFor('user-a'));

      expect((await reading)?.user.id, 'user-a');
      await pumpEventQueue();
      expect(settled, 0);
    });
  });

  group('localChanges', () {
    test('a sign-out here is announced before its revocation resolves, so '
        'other tabs stop presenting the session at once', () async {
      final announced = <SessionChange>[];
      repo.localChanges.listen(announced.add);
      when(() => dio.post<String>(_kSignOut, options: any(named: 'options')))
          .thenAnswer(
            (_) => Future.delayed(const Duration(milliseconds: 50), () {
              return Response<String>(
                statusCode: 200,
                requestOptions: RequestOptions(),
              );
            }),
          );

      final signingOut = repo.signOut();
      await pumpEventQueue();
      expect(announced, [SessionChange.signedOut]);
      await signingOut;
      await pumpEventQueue();
      expect(announced, [SessionChange.signedOut, SessionChange.cookieCleared]);
    });

    test('a sign-in whose grant carries a session is announced', () async {
      final announced = <SessionChange>[];
      repo.localChanges.listen(announced.add);
      stubSignIn(_grantFor('user-b'));
      stubSession('user-b');

      await repo.signIn(email: 'b@example.com', password: 'pw');
      await pumpEventQueue();

      expect(announced, [SessionChange.signedIn]);
    });

    test('a 2xx grant that carries no session is not announced: it set no '
        'cookie, and a receiving tab would release its latch over the old '
        'one', () async {
      final announced = <SessionChange>[];
      repo.localChanges.listen(announced.add);
      stubSignIn(_grantFor('user-b', carriesSession: false));
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer(
            (_) async => Response<String>(
              data: 'null',
              statusCode: 200,
              requestOptions: RequestOptions(),
            ),
          );

      await expectLater(
        repo.signIn(email: 'b@example.com', password: 'pw'),
        throwsA(isA<AuthException>()),
      );
      await pumpEventQueue();

      expect(announced, isEmpty);
    });

    // #346 across tabs: the revocation's `Set-Cookie: Max-Age=0` deletes by
    // name, so it took the other tab's newer cookie with it.
    test("a late revocation that deleted another tab's newer cookie is "
        'announced again, so that tab hears its cookie is gone', () async {
      stubSession('user-a');
      await repo.getSession();
      final announced = <SessionChange>[];
      repo.localChanges.listen(announced.add);
      final revocation = Completer<Response<String>>();
      when(() => dio.post<String>(_kSignOut, options: any(named: 'options')))
          .thenAnswer((_) => revocation.future);

      final signingOut = repo.signOut();
      repo.signedInInAnotherTab();
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) async => _noSession());
      revocation.complete(_ok());
      await signingOut;
      await pumpEventQueue();

      expect(announced, [
        SessionChange.signedOut,
        SessionChange.cookieCleared,
        SessionChange.signedOut,
      ]);
    });

    test('a revocation that lands before any newer sign-in is announced '
        'once', () async {
      stubSession('user-a');
      await repo.getSession();
      final announced = <SessionChange>[];
      repo.localChanges.listen(announced.add);
      when(() => dio.post<String>(_kSignOut, options: any(named: 'options')))
          .thenAnswer((_) async => _ok());

      await repo.signOut();
      await pumpEventQueue();

      expect(announced, [SessionChange.signedOut, SessionChange.cookieCleared]);
    });

    // Neither response is known to have cleared the cookie (#552).
    test('a revocation the server refused, or that never landed, announces no '
        'cookieCleared', () async {
      final announced = <SessionChange>[];
      repo.localChanges.listen(announced.add);
      when(() => dio.post<String>(_kSignOut, options: any(named: 'options')))
          .thenAnswer(
            (_) async =>
                Response(statusCode: 503, requestOptions: RequestOptions()),
          );

      await repo.signOut();
      await pumpEventQueue();
      expect(announced, [SessionChange.signedOut]);

      announced.clear();
      when(() => dio.post<String>(_kSignOut, options: any(named: 'options')))
          .thenThrow(unreachable());

      await repo.signOut();
      await pumpEventQueue();
      expect(announced, [SessionChange.signedOut]);
    });

    test('what another tab did is not announced back', () async {
      final announced = <SessionChange>[];
      repo.localChanges.listen(announced.add);

      repo
        ..signedOutInAnotherTab()
        ..signedInInAnotherTab();
      await pumpEventQueue();

      expect(announced, isEmpty);
    });
  });

  // A provider sign-in's success sets the cookie on the server's callback,
  // before this page loaded, so no grant here announced it (#583). The other
  // tabs hear it from the first session read that finds the session.
  group('a provider sign-in return (#583)', () {
    WebAuthRepositoryImpl returnedTo(WebProviderSignInReturn? startupReturn) {
      final returned = WebAuthRepositoryImpl(
        identity: _identity(),
        dio: dio,
        providerSignIn: WebProviderSignInBindings(
          leavePageFor: (_, _) {},
          startupReturn: startupReturn,
        ),
      );
      addTearDown(returned.onDispose);
      return returned;
    }

    List<SessionChange> announcedBy(WebAuthRepositoryImpl repository) {
      final announced = <SessionChange>[];
      repository.localChanges.listen(announced.add);
      return announced;
    }

    test('a successful startup return announces signedIn once when the first '
        'session read finds a session', () async {
      final returned = returnedTo(const WebProviderSignInReturn());
      final announced = announcedBy(returned);
      stubSession('user-a');

      await returned.getSession();
      await returned.getSession();
      await pumpEventQueue();

      expect(announced, [SessionChange.signedIn]);
    });

    test('a startup without a return announces nothing on its first session '
        'read', () async {
      final returned = returnedTo(null);
      final withoutBindings = announcedBy(repo);
      final announced = announcedBy(returned);
      stubSession('user-a');

      await returned.getSession();
      await repo.getSession();
      await pumpEventQueue();

      expect(announced, isEmpty);
      expect(withoutBindings, isEmpty);
    });

    test('a failed startup return announces nothing', () async {
      final returned = returnedTo(
        const WebProviderSignInReturn(errorCode: 'access_denied'),
      );
      final announced = announcedBy(returned);
      stubSession('user-a');

      await returned.getSession();
      await pumpEventQueue();

      expect(announced, isEmpty);
    });

    test('a successful return whose first read finds no session announces '
        'nothing, then or later', () async {
      final returned = returnedTo(const WebProviderSignInReturn());
      final announced = announcedBy(returned);
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenAnswer((_) async => _noSession());
      await returned.getSession();

      stubSession('user-a');
      await returned.getSession();
      await pumpEventQueue();

      expect(announced, isEmpty);
    });

    test('a first read that cannot be answered leaves the announcement to '
        'the read that can', () async {
      final returned = returnedTo(const WebProviderSignInReturn());
      final announced = announcedBy(returned);
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenThrow(
            DioException(
              type: DioExceptionType.connectionError,
              requestOptions: RequestOptions(path: _kSession),
            ),
          );
      await expectLater(
        returned.getSession(),
        throwsA(isA<AuthNetworkException>()),
      );

      stubSession('user-a');
      await returned.getSession();
      await pumpEventQueue();

      expect(announced, [SessionChange.signedIn]);
    });

    // After a check that failed, the read that finds the session can be the
    // session monitor's (#552).
    test('a re-read after a check that failed announces the session it '
        'finds, once', () async {
      final returned = returnedTo(const WebProviderSignInReturn());
      final announced = announcedBy(returned);
      when(() => dio.get<String>(_kSession, options: any(named: 'options')))
          .thenThrow(unreachable());
      await expectLater(
        returned.getSession(),
        throwsA(isA<AuthNetworkException>()),
      );

      stubSession('user-a');
      await returned.rereadSession();
      await pumpEventQueue();
      expect(announced, [SessionChange.signedIn]);

      await returned.getSession();
      await pumpEventQueue();
      expect(announced, [SessionChange.signedIn]);
    });

    // The cookie is the other tab's now, and that tab announced it.
    test("another tab's sign-in before the first read is not announced "
        'back', () async {
      final returned = returnedTo(const WebProviderSignInReturn());
      final announced = announcedBy(returned);

      returned.signedInInAnotherTab();
      stubSession('user-b');
      await returned.getSession();
      await pumpEventQueue();

      expect(announced, isEmpty);
    });

    test('a sign-in here before the first read is announced by its own grant '
        'alone', () async {
      final returned = returnedTo(const WebProviderSignInReturn());
      final announced = announcedBy(returned);
      stubSignIn(_grantFor('user-b'));
      stubSession('user-b');

      await returned.signIn(email: 'b@example.com', password: 'pw');
      await returned.getSession();
      await pumpEventQueue();

      expect(announced, [SessionChange.signedIn]);
    });
  });
}
