import 'dart:async';
import 'dart:convert';

import 'package:bge_test_support/domain.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/repositories.dart';
import 'package:logging/logging.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:models/dto.dart' show AuthResponse;
import 'package:observability/observability.dart' show LogRecordFormatter;
import 'package:web_network/src/auth/web_auth_repository_impl.dart';

class MockDio extends Mock implements Dio {}

/// The shared identity, with sign-up open unless [signUpDisabled].
///
/// Its endpoints are relative paths, which the per-server Dio (set via
/// WebDioFactory) resolves against the browser origin. The repository passes
/// them through to Dio unchanged.
ServerIdentity _identity({bool signUpDisabled = false}) =>
    testServerIdentity().copyWith(
      strategies: [
        testEmailAndPasswordStrategy(signUpDisabled: signUpDisabled),
      ],
    );

// BetterAuth wire shape: camelCase fields, display name under `name`
// (mapped to AuthUser.username).
Map<String, dynamic> _sessionJson() => {
  'session': {
    'id': 'sess-1',
    'token': 'session-tok-web',
    'expiresAt': '2099-01-01T00:00:00.000Z',
    'userId': 'user-1',
  },
  'user': {
    'id': 'user-1',
    'name': 'webuser',
    'email': 'web@example.com',
    'emailVerified': true,
    'createdAt': '2024-01-01T00:00:00.000Z',
    'updatedAt': '2024-01-01T00:00:00.000Z',
  },
};

// BetterAuth sign-in / sign-up grant envelope: a token and a user, but no
// expiry — that only arrives from the session endpoint. Web never uses this
// token as a credential (the browser holds the httpOnly cookie); it is the
// user identity that makes a granted session adoptable.
Map<String, dynamic> _grantJson() => {
  'token': 'grant-tok-web',
  'user': {
    'id': 'user-1',
    'name': 'webuser',
    'email': 'web@example.com',
    'emailVerified': true,
    'createdAt': '2024-01-01T00:00:00.000Z',
    'updatedAt': '2024-01-01T00:00:00.000Z',
  },
};

Response<String> _ok(Map<String, dynamic> data) => Response(
  data: jsonEncode(data),
  statusCode: 200,
  requestOptions: RequestOptions(),
);

Response<String> _status(int code, [Map<String, dynamic>? data]) => Response(
  data: data == null ? null : jsonEncode(data),
  statusCode: code,
  requestOptions: RequestOptions(),
);

/// A response whose body is passed through as given, for bodies that are
/// not a JSON envelope at all.
Response<String> _raw(int code, String? body) => Response(
  data: body,
  statusCode: code,
  requestOptions: RequestOptions(),
);

void main() {
  late MockDio mockDio;
  late WebAuthRepositoryImpl repo;

  setUp(() {
    mockDio = MockDio();
    repo = WebAuthRepositoryImpl(identity: _identity(), dio: mockDio);
  });

  tearDown(() async => repo.onDispose());

  group('WebAuthRepositoryImpl', () {
    group('signIn()', () {
      test(
        'returns session from getSession() after successful sign-in',
        () async {
          when(
            () => mockDio.post<String>(
              '$testAuthBasePath/sign-in/email',
              data: any(named: 'data'),
              options: any(named: 'options'),
            ),
          ).thenAnswer((_) async => _ok(_grantJson()));

          when(
            () => mockDio.get<String>(
              '$testAuthBasePath/get-session',
              options: any(named: 'options'),
            ),
          ).thenAnswer((_) async => _ok(_sessionJson()));

          final result = await repo.signIn(email: 'a@b.com', password: 'pass');

          // #291: web returns no token. The browser holds the httpOnly
          // cookie; the server-vended token used to be carried here for
          // shape parity, which put a live credential in Dart-reachable
          // memory that nothing read.
          expect(result.token, isNull);
          expect(result.user.username, 'webuser');
          expect(result.expiresAt, isNotNull);
        },
      );

      test(
        'throws AuthServerException when session unretrievable after sign-in',
        () async {
          when(
            () => mockDio.post<String>(
              any(),
              data: any(named: 'data'),
              options: any(named: 'options'),
            ),
          ).thenAnswer((_) async => _ok(_grantJson()));

          when(() => mockDio.get<String>(any(), options: any(named: 'options')))
              .thenAnswer((_) async => _status(401));

          expect(
            () => repo.signIn(email: 'a@b.com', password: 'pass'),
            throwsA(isA<AuthServerException>()),
          );
        },
      );

      test('throws AuthInvalidCredentialsException on 401', () async {
        when(
          () => mockDio.post<String>(
            any(),
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _status(401));

        expect(
          () => repo.signIn(email: 'a@b.com', password: 'wrong'),
          throwsA(isA<AuthInvalidCredentialsException>()),
        );
      });

      // BetterAuth refuses an unverified sign-in with a 403 after the
      // password check passes (#394). The status alone reads as a wrong
      // password, so only the body code can tell the two apart.
      test('a 403 EMAIL_NOT_VERIFIED is an unverified email, not a wrong '
          'password', () {
        when(
          () => mockDio.post<String>(
            any(),
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer(
          (_) async => _status(403, {
            'code': 'EMAIL_NOT_VERIFIED',
            'message': 'Email not verified',
          }),
        );

        expect(
          () => repo.signIn(email: 'a@b.com', password: 'pass'),
          throwsA(isA<AuthEmailNotVerifiedException>()),
        );
      });

      test('a 403 without a known code stays invalid credentials', () {
        when(
          () => mockDio.post<String>(
            any(),
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _status(403, {'code': 'SOMETHING_ELSE'}));

        expect(
          () => repo.signIn(email: 'a@b.com', password: 'pass'),
          throwsA(isA<AuthInvalidCredentialsException>()),
        );
      });

      test('a 403 that is not a readable envelope stays invalid '
          'credentials', () async {
        for (final body in ['<html><body>Forbidden</body></html>', '', null]) {
          when(
            () => mockDio.post<String>(
              any(),
              data: any(named: 'data'),
              options: any(named: 'options'),
            ),
          ).thenAnswer((_) async => _raw(403, body));

          await expectLater(
            repo.signIn(email: 'a@b.com', password: 'pass'),
            throwsA(isA<AuthInvalidCredentialsException>()),
            reason: 'body: ${body == null ? 'null' : "'$body'"}',
          );
        }
      });

      test('a 401 carrying a code stays invalid credentials', () {
        when(
          () => mockDio.post<String>(
            any(),
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _status(401, {'code': 'EMAIL_NOT_VERIFIED'}));

        expect(
          () => repo.signIn(email: 'a@b.com', password: 'pass'),
          throwsA(isA<AuthInvalidCredentialsException>()),
        );
      });

      test('throws AuthNetworkException on connection error', () async {
        when(
          () => mockDio.post<String>(
            any(),
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenThrow(
          DioException(
            type: DioExceptionType.connectionError,
            requestOptions: RequestOptions(),
          ),
        );

        expect(
          () => repo.signIn(email: 'a@b.com', password: 'pass'),
          throwsA(isA<AuthNetworkException>()),
        );
      });
    });

    group('signUp()', () {
      test(
        'throws AuthRegistrationDisabledException when sign-up disabled',
        () async {
          final disabledRepo = WebAuthRepositoryImpl(
            identity: _identity(signUpDisabled: true),
            dio: mockDio,
          );

          expect(
            () => disabledRepo.signUp(
              email: 'a@b.com',
              password: 'p',
              username: 'u',
            ),
            throwsA(isA<AuthRegistrationDisabledException>()),
          );

          await disabledRepo.onDispose();
        },
      );

      test('throws AuthEmailAlreadyExistsException on 409', () async {
        when(
          () => mockDio.post<String>(
            any(),
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _status(409));

        expect(
          () => repo.signUp(email: 'dup@b.com', password: 'p', username: 'u'),
          throwsA(isA<AuthEmailAlreadyExistsException>()),
        );
      });

      test('throws AuthEmailAlreadyExistsException on BetterAuth 422 with '
          'body code USER_ALREADY_EXISTS (BetterAuth never uses 409)', () {
        when(
          () => mockDio.post<String>(
            any(),
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer(
          (_) async => _status(422, {
            'code': 'USER_ALREADY_EXISTS',
            'message': 'User already exists',
          }),
        );

        expect(
          () => repo.signUp(email: 'dup@b.com', password: 'p', username: 'u'),
          throwsA(isA<AuthEmailAlreadyExistsException>()),
        );
      });

      test('throws AuthEmailAlreadyExistsException on the versioned code '
          'USER_ALREADY_EXISTS_USE_ANOTHER_EMAIL (verbatim body observed '
          'from the BGE dev server)', () {
        when(
          () => mockDio.post<String>(
            any(),
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer(
          (_) async => _status(422, {
            'message': 'User already exists. Use another email.',
            'code': 'USER_ALREADY_EXISTS_USE_ANOTHER_EMAIL',
          }),
        );

        expect(
          () => repo.signUp(email: 'dup@b.com', password: 'p', username: 'u'),
          throwsA(isA<AuthEmailAlreadyExistsException>()),
        );
      });

      test('a 422 WITHOUT the USER_ALREADY_EXISTS code stays a generic '
          'AuthServerException (no over-mapping of validation failures)', () {
        when(
          () => mockDio.post<String>(
            any(),
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer(
          (_) async =>
              _status(422, {'code': 'OTHER', 'message': 'Invalid input'}),
        );

        expect(
          () => repo.signUp(email: 'a@b.com', password: 'p', username: 'u'),
          throwsA(isA<AuthServerException>()),
        );
      });

      // Discovery said registration was open, so the request goes out, and
      // the server's route gate refuses it (#443).
      test('a 403 REGISTRATION_DISABLED means registration closed after '
          'discovery was read', () async {
        when(
          () => mockDio.post<String>(
            any(),
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer(
          (_) async => _status(403, {
            'code': 'REGISTRATION_DISABLED',
            'message': 'Registration is disabled on this server.',
          }),
        );

        await expectLater(
          repo.signUp(email: 'a@b.com', password: 'p', username: 'u'),
          throwsA(isA<AuthRegistrationDisabledException>()),
        );
        verify(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-up/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).called(1);
      });
    });

    group('getSession()', () {
      test('returns AuthResponse with user, and no token, on 200', () async {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        final result = await repo.getSession();

        // #291: the session endpoint vends the real bearer token in
        // `session.token`, and this repository deliberately drops it. Web
        // authenticates with the browser's httpOnly cookie, so retaining
        // the credential here only widened what a log or a feedback report
        // could carry off the device.
        expect(result?.token, isNull);
        expect(result?.user.username, 'webuser');
      });

      test('does not retain the token the session endpoint vended', () async {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        final result = await repo.getSession();

        // The state emitted to every `watchAuthState` subscriber is the
        // long-lived holder — it is what makes retention a problem rather
        // than a transient parse.
        final state = repo.currentAuthState;
        expect(state, isA<AuthStateAuthenticated>());
        expect((state as AuthStateAuthenticated).session.token, isNull);
        expect(result.toString(), isNot(contains('session-tok-web')));
      });

      test('returns null and emits unauthenticated on 401', () async {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _status(401));

        final future = expectLater(
          repo.watchAuthState().take(2),
          emitsInOrder([
            isA<AuthStateUnknown>(),
            isA<AuthStateUnauthenticated>(),
          ]),
        );

        expect(await repo.getSession(), isNull);
        await future;
      });

      test('emits AuthStateAuthenticated on success', () async {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        final future = expectLater(
          repo.watchAuthState().take(2),
          emitsInOrder([
            isA<AuthStateUnknown>(),
            isA<AuthStateAuthenticated>(),
          ]),
        );

        await repo.getSession();
        await future;
      });
    });

    // Native's matrix for the same contract lives in
    // native_network/test/auth/auth_repository_restore_test.dart under
    // "getSession() definitive vs indeterminate"; these mirror it (#180).
    //
    // What makes every case below reachable at all: WebDioFactory sets
    // `validateStatus: (_) => true`, so EVERY status — 401, 403, 5xx —
    // resolves as a normal Response rather than throwing. A test that
    // stubs a DioException for these is testing a path production never
    // takes.
    group('getSession() definitive vs indeterminate', () {
      test('a 5xx THROWS rather than returning null — a transient server '
          'fault must not read as a definitive "no session" (#98)', () async {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _status(503, {'error': 'unavailable'}));

        await expectLater(
          repo.getSession(),
          throwsA(isA<AuthServerException>()),
        );
        expect(repo.currentAuthState, isA<AuthStateUnknown>());
      });

      test('a non-2xx with an EMPTY body throws: the null-body check must '
          'not outrank the status check, or a bodiless 502 signs the user '
          'out for a proxy hiccup', () async {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _status(502));

        final states = <AuthState>[];
        final sub = repo.watchAuthState().listen(states.add);

        await expectLater(
          repo.getSession(),
          throwsA(isA<AuthServerException>()),
        );

        await pumpEventQueue();
        await sub.cancel();
        expect(states.whereType<AuthStateUnauthenticated>(), isEmpty);
      });

      test(
        'a 403 is a definitive credential rejection, not indeterminate: '
        'returns null so a revoked session cannot loop the retry view',
        () async {
          // Deliberately WITH a body: a bodiless 403 was already handled by
          // the old null-body clause, so an empty one would not have caught
          // the regression this pins.
          when(
            () => mockDio.get<String>(any(), options: any(named: 'options')),
          ).thenAnswer((_) async => _status(403, {'error': 'session revoked'}));

          expect(await repo.getSession(), isNull);
          expect(repo.currentAuthState, isA<AuthStateUnauthenticated>());
        },
      );

      test('BetterAuth\'s 200-with-null-body is a definitive "no session": '
          'returns null and emits unauthenticated', () async {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _status(200));

        expect(await repo.getSession(), isNull);
        expect(repo.currentAuthState, isA<AuthStateUnauthenticated>());
      });

      test('a 204 — a 2xx that is not the documented 200 shape — is '
          'indeterminate and throws', () async {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _status(204));

        await expectLater(
          repo.getSession(),
          throwsA(isA<AuthServerException>()),
        );
      });

      test(
        'a 200 whose body is not the documented session shape is a '
        'server fault, not a raw parse error escaping the contract',
        () async {
          when(() => mockDio.get<String>(any(), options: any(named: 'options')))
              .thenAnswer((_) async => _status(200, {'unexpected': 'shape'}));

          // AuthRepository admits only AuthException subtypes out of
          // getSession. A bare CheckedFromJsonException here would slip past
          // every `on AuthException` handler in AuthBloc and strand the form
          // on AuthLoading.
          await expectLater(
            repo.getSession(),
            throwsA(isA<AuthServerException>()),
          );
        },
      );

      test('a transport failure is indeterminate: AuthNetworkException, '
          'not a sign-out', () async {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenThrow(
              DioException(
                type: DioExceptionType.connectionError,
                requestOptions: RequestOptions(),
              ),
            );

        await expectLater(
          repo.getSession(),
          throwsA(isA<AuthNetworkException>()),
        );
        expect(repo.currentAuthState, isA<AuthStateUnknown>());
      });
    });

    // Mirrors native's "credential grant reconcile" group. Web has no token
    // storage, so the grant is never persisted — but it still carries the
    // user identity, which is what makes an unconfirmed session adoptable
    // (the browser already holds the cookie that authorises it).
    group('credential grant reconcile', () {
      setUp(() {
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-in/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _ok(_grantJson()));
      });

      test('an INDETERMINATE reconcile keeps the granted session — the '
          'credential grant genuinely succeeded, and failing here would '
          'show "connection failed" for a sign-in that worked', () async {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _status(503, {'error': 'unavailable'}));

        final result = await repo.signIn(email: 'a@b.com', password: 'p');

        expect(result.user.id, 'user-1');
        expect(result.expiresAt, isNull, reason: 'expiry is unconfirmed');
        expect(repo.currentAuthState, isA<AuthStateAuthenticated>());
      });

      // #291: the grant envelope carries the same real token the session
      // endpoint does, so this is the SECOND producer of a token-bearing
      // AuthResponse on web — and the only one whose object survives, since
      // this branch is where a granted session is adopted and emitted.
      // Dropping the token in getSession alone would have left it here.
      test('the kept grant carries no token either', () async {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _status(503, {'error': 'unavailable'}));

        final result = await repo.signIn(email: 'a@b.com', password: 'p');

        expect(result.token, isNull);
        expect(result.toString(), isNot(contains('grant-tok-web')));
        expect(
          (repo.currentAuthState as AuthStateAuthenticated).session.token,
          isNull,
        );
      });

      test('a transport failure during the reconcile also keeps the granted '
          'session', () async {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenThrow(
              DioException(
                type: DioExceptionType.connectionError,
                requestOptions: RequestOptions(),
              ),
            );

        final result = await repo.signIn(email: 'a@b.com', password: 'p');

        expect(result.user.id, 'user-1');
        expect(repo.currentAuthState, isA<AuthStateAuthenticated>());
      });

      test('a DEFINITIVE "no session" after a successful grant throws — the '
          'server accepted the credential and then disowned the session, '
          'which is a contract violation, not a network condition', () async {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _status(401));

        await expectLater(
          repo.signIn(email: 'a@b.com', password: 'p'),
          throwsA(isA<AuthServerException>()),
        );
      });

      test('a sign-out during the RECONCILE window throws '
          'AuthSupersededException, not a server fault (#146)', () async {
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).thenAnswer(
          (_) async => Response<String>(
            statusCode: 200,
            requestOptions: RequestOptions(),
          ),
        );

        // A sign-out lands while the reconcile GET is in flight; the
        // response that follows describes a session the user just ended.
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async {
              await repo.signOut();
              return _ok(_sessionJson());
            });

        await expectLater(
          repo.signIn(email: 'a@b.com', password: 'p'),
          throwsA(isA<AuthSupersededException>()),
        );
        expect(repo.currentAuthState, isA<AuthStateUnauthenticated>());
      });

      test('an unreadable session body is indeterminate, so the reconcile '
          'keeps the granted session rather than failing a sign-in whose '
          'credentials the server accepted', () async {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _status(200, {'unexpected': 'shape'}));

        // The value of the getSession-side guard is that this arrives as an
        // AuthException at all: a bare parse error would escape the
        // `on AuthException` catch below, leave signIn throwing something
        // AuthBloc has no clause for, and strand the form on AuthLoading.
        final result = await repo.signIn(email: 'a@b.com', password: 'p');

        expect(result.user.id, 'user-1');
        expect(repo.currentAuthState, isA<AuthStateAuthenticated>());
      });

      // The grant envelope is a FALLBACK for an indeterminate reconcile, not
      // a credential and not a precondition: on the happy path the confirmed
      // session is returned and the grant is discarded unread. So an
      // unreadable grant must not veto a sign-in the session endpoint is
      // willing to confirm — the browser already holds the cookie that
      // proves the credential was accepted.
      test(
        'a grant response with no body does not fail the sign-in — the '
        'reconcile is the authority, and the cookie is already set',
        () async {
          when(
            () => mockDio.post<String>(
              '$testAuthBasePath/sign-in/email',
              data: any(named: 'data'),
              options: any(named: 'options'),
            ),
          ).thenAnswer((_) async => _status(200));
          when(() => mockDio.get<String>(any(), options: any(named: 'options')))
              .thenAnswer((_) async => _ok(_sessionJson()));

          final result = await repo.signIn(email: 'a@b.com', password: 'p');

          expect(result.user.id, 'user-1');
          expect(result.expiresAt, isNotNull);
          expect(repo.currentAuthState, isA<AuthStateAuthenticated>());
        },
      );

      // BetterAuth's documented shape when email verification is required or
      // `autoSignIn` is off. On web it does not fail the sign-in, because
      // nothing here uses that token as a credential — the session endpoint
      // is the authority, and it confirms this one.
      //
      // This used to hold by accident: `AuthResponse.token` was
      // `required String`, so the envelope could not be parsed and
      // `_readGrant` declined it via its catch. #291 made the field
      // nullable, which would have made the envelope parse cleanly and
      // become an *adoptable* grant — signing in a user the server had
      // explicitly declined to grant a session to. `_readGrant` now
      // rejects it deliberately; the test below pins that.
      test(
        "BetterAuth's token:null envelope does not fail the sign-in",
        () async {
          when(
            () => mockDio.post<String>(
              '$testAuthBasePath/sign-in/email',
              data: any(named: 'data'),
              options: any(named: 'options'),
            ),
          ).thenAnswer((_) async => _ok({..._grantJson(), 'token': null}));
          when(() => mockDio.get<String>(any(), options: any(named: 'options')))
              .thenAnswer((_) async => _ok(_sessionJson()));

          final result = await repo.signIn(email: 'a@b.com', password: 'p');

          expect(result.user.id, 'user-1');
          expect(repo.currentAuthState, isA<AuthStateAuthenticated>());
        },
      );

      // The other half of the same shape, and the one that would regress
      // silently: a server that granted no session AND a reconcile that
      // cannot confirm one. There is nothing adoptable on either side, so
      // the reconcile's own failure must surface. If `_readGrant` ever
      // starts treating a token:null envelope as readable, this adopts a
      // session for a user who was never signed in, and only this test
      // says so. It stays the reconcile's failure rather than "no session
      // granted" (#331): on web the reconcile is the authority, and it could
      // not answer.
      test(
        "BetterAuth's token:null envelope is not an adoptable grant",
        () async {
          when(
            () => mockDio.post<String>(
              '$testAuthBasePath/sign-in/email',
              data: any(named: 'data'),
              options: any(named: 'options'),
            ),
          ).thenAnswer((_) async => _ok({..._grantJson(), 'token': null}));
          when(() => mockDio.get<String>(any(), options: any(named: 'options')))
              .thenAnswer((_) async => _status(503, {'error': 'unavailable'}));

          await expectLater(
            repo.signIn(email: 'a@b.com', password: 'p'),
            throwsA(isA<AuthServerException>()),
          );
          expect(repo.currentAuthState, isNot(isA<AuthStateAuthenticated>()));
        },
      );

      // Sign-in reaches the same shape through the same funnel. Native's
      // guard raises it for both operations, and web matches (#331).
      test("BetterAuth's token:null envelope with no session behind it is "
          '"no session granted" on sign-in too', () async {
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-in/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _ok({..._grantJson(), 'token': null}));
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _status(401));

        await expectLater(
          repo.signIn(email: 'a@b.com', password: 'p'),
          throwsA(isA<AuthSessionNotGrantedException>()),
        );
      });

      // Both sides failed: no readable grant to fall back on and no
      // confirmation. Nothing adoptable exists, so the reconcile's own
      // failure is what surfaces — a session synthesised here would carry no
      // real user.id and could not activate the per-(server, user) scope
      // (#135).
      test('an unreadable grant AND an indeterminate reconcile surfaces the '
          "reconcile's own failure", () async {
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-in/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _status(200));
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenThrow(
              DioException(
                type: DioExceptionType.connectionError,
                requestOptions: RequestOptions(),
              ),
            );

        await expectLater(
          repo.signIn(email: 'a@b.com', password: 'p'),
          throwsA(isA<AuthNetworkException>()),
        );
      });

      // Findings that only bite through an injected Dio or a caller-supplied
      // interceptor: a 401 that arrives THROWN rather than resolved is the
      // same definitive rejection as a 401 Response, and must not be
      // bucketed as indeterminate and kept.
      test('a definitive rejection that surfaces as a thrown 401 is not kept '
          'as an indeterminate reconcile', () async {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenThrow(
              DioException(
                requestOptions: RequestOptions(),
                response: Response(
                  statusCode: 401,
                  requestOptions: RequestOptions(),
                ),
              ),
            );

        await expectLater(
          repo.signIn(email: 'a@b.com', password: 'p'),
          throwsA(isA<AuthServerException>()),
        );
        expect(repo.currentAuthState, isA<AuthStateUnauthenticated>());
      });
    });

    // signUp routes through the same _readGrant + _reconcileCredentialGrant
    // pair as signIn. Covered separately because the group above stubs only
    // the sign-in endpoint, so nothing there exercises this path.
    group('credential grant reconcile (signUp)', () {
      Future<AuthResponse> register() =>
          repo.signUp(email: 'a@b.com', password: 'p', username: 'u');

      late List<LogRecord> records;
      late StreamSubscription<LogRecord> sub;
      late Level previousLevel;

      setUp(() {
        records = [];
        previousLevel = Logger.root.level;
        Logger.root.level = Level.ALL;
        sub = Logger.root.onRecord.listen(records.add);
      });

      tearDown(() async {
        await sub.cancel();
        Logger.root.level = previousLevel;
      });

      // The log line is the only surface these two failures have: both
      // deliberately let the sign-up succeed, so a caller sees nothing. A
      // message naming the wrong flow makes the one available signal
      // misleading.
      test(
        'names the sign-up in the no-body warning, never the sign-in',
        () async {
          when(
            () => mockDio.post<String>(
              '$testAuthBasePath/sign-up/email',
              data: any(named: 'data'),
              options: any(named: 'options'),
            ),
          ).thenAnswer((_) async => _status(200));
          when(() => mockDio.get<String>(any(), options: any(named: 'options')))
              .thenAnswer((_) async => _ok(_sessionJson()));

          await register();

          final warning = records.singleWhere(
            (r) => r.message.contains('No body on a successful'),
          );
          expect(warning.message, contains('sign-up'));
          expect(warning.message, isNot(contains('sign-in')));
        },
      );

      test('names the sign-up in the unreadable-envelope warning', () async {
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-up/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer(
          (_) async => _ok({'token': 'tok', 'user': 'not-an-object'}),
        );
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        await register();

        final warning = records.singleWhere(
          (r) => r.message.contains('envelope'),
        );
        expect(warning.message, contains('sign-up'));
        expect(warning.message, isNot(contains('sign-in')));
      });

      // The two null-returning branches are told apart ONLY by their log
      // line, so misfiling one costs the whole signal. A body missing its
      // `token` key is not the same event as a server that answered
      // `token: null`: the first is a broken envelope worth a stack trace,
      // the second is a documented, routine outcome.
      //
      // The fixture above keeps a `token` key, so it cannot catch a
      // no-session check that runs ahead of the parse — this one has no
      // token key AND no readable user.
      test('an unparseable body with no token key is unreadable, not '
          '"no session granted"', () async {
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-up/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _ok({'user': 'not-an-object'}));
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        await register();

        final warning = records.singleWhere(
          (r) => r.message.contains('Unreadable'),
        );
        expect(
          warning.error,
          isNotNull,
          reason: 'the parse failure is the diagnostic; it must survive',
        );
        expect(warning.stackTrace, isNotNull);
        expect(
          records.where((r) => r.message.contains('No session granted')),
          isEmpty,
        );
      });

      // The converse, so the two stay distinguishable from both sides: a
      // well-formed envelope the server deliberately granted no session on
      // is routine, and must not be dressed up as a server fault.
      test('a well-formed token:null envelope is "no session granted", not '
          'unreadable', () async {
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-up/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _ok({..._grantJson(), 'token': null}));
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        await register();

        final warning = records.singleWhere(
          (r) => r.message.contains('No session granted'),
        );
        expect(warning.message, contains('sign-up'));
        expect(
          warning.error,
          isNull,
          reason: 'nothing failed — the server answered as documented',
        );
        expect(records.where((r) => r.message.contains('Unreadable')), isEmpty);
      });

      test('a grant response with no body does not fail the sign-up', () async {
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-up/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _status(200));
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        expect((await register()).user.id, 'user-1');
        expect(repo.currentAuthState, isA<AuthStateAuthenticated>());
      });

      test(
        "BetterAuth's token:null envelope — the documented shape when "
        'email verification is required — does not fail the sign-up',
        () async {
          when(
            () => mockDio.post<String>(
              '$testAuthBasePath/sign-up/email',
              data: any(named: 'data'),
              options: any(named: 'options'),
            ),
          ).thenAnswer((_) async => _ok({..._grantJson(), 'token': null}));
          when(() => mockDio.get<String>(any(), options: any(named: 'options')))
              .thenAnswer((_) async => _ok(_sessionJson()));

          expect((await register()).user.id, 'user-1');
        },
      );

      test('an INDETERMINATE reconcile keeps the granted session', () async {
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-up/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _ok(_grantJson()));
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _status(503, {'error': 'unavailable'}));

        final result = await register();

        expect(result.user.id, 'user-1');
        expect(result.expiresAt, isNull, reason: 'expiry is unconfirmed');
        expect(repo.currentAuthState, isA<AuthStateAuthenticated>());
      });

      test(
        'a DEFINITIVE "no session" after a successful grant throws',
        () async {
          when(
            () => mockDio.post<String>(
              '$testAuthBasePath/sign-up/email',
              data: any(named: 'data'),
              options: any(named: 'options'),
            ),
          ).thenAnswer((_) async => _ok(_grantJson()));
          when(() => mockDio.get<String>(any(), options: any(named: 'options')))
              .thenAnswer((_) async => _status(401));

          await expectLater(register(), throwsA(isA<AuthServerException>()));
        },
      );

      // #331. A server that requires email verification answers the sign-up
      // with a well-formed `token: null` envelope and sets no cookie, so the
      // reconcile finds no session either. The server did what it was
      // configured to do; reporting it as a server fault invited a retry that
      // can only get the same answer.
      test('a token:null grant with no session behind it is "no session '
          'granted", not a server fault (#331)', () async {
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-up/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _ok({..._grantJson(), 'token': null}));
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _status(401));

        await expectLater(
          register(),
          throwsA(isA<AuthSessionNotGrantedException>()),
        );
        expect(repo.currentAuthState, isNot(isA<AuthStateAuthenticated>()));
      });

      // Only a grant the server DECLINED is "not granted". A grant with no
      // body says nothing about why no session followed, so it stays a
      // server fault — filing it as "not granted" would be #331 in reverse.
      test('a bodiless grant followed by no session is still a server fault, '
          'not "no session granted"', () async {
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-up/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _status(200));
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _status(401));

        await expectLater(register(), throwsA(isA<AuthServerException>()));
      });
    });

    // A 401 normally resolves as a Response (validateStatus:(_)=>true), but
    // the repository takes any injected Dio and honours caller-supplied
    // interceptors, so it can also arrive thrown. Same definitive negative,
    // so it has to settle the same way: throwing it left _currentState at
    // AuthStateUnknown while AuthBloc had already routed to the form, and
    // watchAuthState then replayed "unknown" to every later subscriber.
    group('getSession() when a rejection arrives thrown', () {
      setUp(() {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenThrow(
              DioException(
                requestOptions: RequestOptions(),
                response: Response(
                  statusCode: 401,
                  requestOptions: RequestOptions(),
                ),
              ),
            );
      });

      test('returns null rather than throwing', () async {
        expect(await repo.getSession(), isNull);
      });

      test('settles the repository state, so watchAuthState cannot go on '
          'replaying AuthStateUnknown', () async {
        await repo.getSession();

        expect(repo.currentAuthState, isA<AuthStateUnauthenticated>());
        expect(
          await repo.watchAuthState().first,
          const AuthStateUnauthenticated(),
        );
      });
    });

    group('getCachedSession()', () {
      // #284. It used to delegate to getSession(), which broke both halves of
      // the interface's contract — "no network call" and "a pure read that
      // never mutates the in-memory auth state" — and cost a second full round
      // trip on every cold-start check, because AuthBloc uses it as a cheap
      // local probe before the real call.
      //
      // httpOnly cookies are opaque to Dart, so web has nothing it can
      // vouch for without a request. Null is the honest answer, and the
      // same one restoreCachedSession already gives for the same reason.

      test(
        'returns null at cold start, without making a network call',
        () async {
          when(() => mockDio.get<String>(any(), options: any(named: 'options')))
              .thenAnswer((_) async => _ok(_sessionJson()));

          expect(await repo.getCachedSession(), isNull);

          verifyNever(
            () => mockDio.get<String>(any(), options: any(named: 'options')),
          );
        },
      );

      test('serves the in-memory session once there is one, still without a '
          "network call — the contract's in-memory clause", () async {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));
        final live = await repo.getSession();
        clearInteractions(mockDio);

        expect(await repo.getCachedSession(), same(live));

        verifyNever(
          () => mockDio.get<String>(any(), options: any(named: 'options')),
        );
      });

      test('returns null again after a sign-out', () async {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));
        when(() => mockDio.post<String>(any(), options: any(named: 'options')))
            .thenAnswer(
              (_) async => Response(
                statusCode: 200,
                requestOptions: RequestOptions(),
              ),
            );
        await repo.getSession();
        await repo.signOut();

        expect(await repo.getCachedSession(), isNull);
      });

      test(
        'does not emit on the auth state stream — it is a pure read',
        () async {
          when(() => mockDio.get<String>(any(), options: any(named: 'options')))
              .thenAnswer((_) async => _ok(_sessionJson()));
          final emissions = <AuthState>[];
          final subscription = repo.watchAuthState().listen(emissions.add);
          addTearDown(subscription.cancel);
          await pumpEventQueue();
          emissions.clear();

          await repo.getCachedSession();
          await pumpEventQueue();

          expect(emissions, isEmpty);
        },
      );
    });

    group('signOut()', () {
      test('emits unauthenticated even when server call fails', () async {
        when(() => mockDio.post<String>(any(), options: any(named: 'options')))
            .thenThrow(
              DioException(
                type: DioExceptionType.connectionError,
                requestOptions: RequestOptions(),
              ),
            );

        final future = expectLater(
          repo.watchAuthState().take(2),
          emitsInOrder([
            isA<AuthStateUnknown>(),
            isA<AuthStateUnauthenticated>(),
          ]),
        );

        await repo.signOut();
        await future;
      });

      test('POSTs to the sign-out endpoint', () async {
        when(() => mockDio.post<String>(any(), options: any(named: 'options')))
            .thenAnswer(
              (_) async => Response(
                statusCode: 200,
                requestOptions: RequestOptions(),
              ),
            );

        await repo.signOut();

        verify(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).called(1);
      });

      // ── #285: the epoch does not bound a LATER getSession ─────────────
      //
      // The epoch answers "did this response outlive its intent?" — it
      // discards a session response that was already in flight when the
      // sign-out bumped it. It says nothing about a getSession *started
      // after* the bump: that call captures the new epoch, so the
      // re-comparison matches and no guard fires.
      //
      // On web that gap is reachable, because there is no local credential
      // to clear: the cookie stays live until the server's
      // `Set-Cookie: Max-Age=0` comes back, so a getSession inside the
      // sign-out window gets a REAL session and would sign the user back
      // in behind a gate that has already shown the sign-in form. Native
      // is structurally immune — `_tokenStorage.clear()` runs first, so
      // `retrieve()` returns null and getSession never asks.
      //
      // Window size is the sign-out POST's full duration, up to the 10s
      // receiveTimeout. #144 will arm a periodic revalidation timer on
      // web, which needs no user action to land inside it.

      test('a getSession STARTED after the sign-out bump is refused, and '
          'makes no request (#285)', () async {
        final signOutGate = Completer<Response<String>>();
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) => signOutGate.future);
        // The cookie is still live, so the server would answer with a real
        // session if we asked.
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        final signOut = repo.signOut();
        await pumpEventQueue();

        expect(await repo.getSession(), isNull);
        verifyNever(
          () => mockDio.get<String>(any(), options: any(named: 'options')),
        );
        expect(repo.currentAuthState, isA<AuthStateUnauthenticated>());

        signOutGate.complete(
          Response(statusCode: 200, requestOptions: RequestOptions()),
        );
        await signOut;
      });

      test('the refusal does not re-assert authenticated on the state '
          'stream (#285)', () async {
        final signOutGate = Completer<Response<String>>();
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) => signOutGate.future);
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        final seen = <AuthState>[];
        final sub = repo.watchAuthState().listen(seen.add);
        addTearDown(sub.cancel);

        final signOut = repo.signOut();
        await pumpEventQueue();
        await repo.getSession();
        await pumpEventQueue();

        expect(seen.whereType<AuthStateAuthenticated>(), isEmpty);

        signOutGate.complete(
          Response(statusCode: 200, requestOptions: RequestOptions()),
        );
        await signOut;
      });

      // The latch must not reach signIn's own reconcile. A credential grant
      // the server has just accepted is the user's NEWER intent than the
      // outstanding sign-out, so it has to win — ordering between the two is
      // the epoch's job (#146, AuthSupersededException), not this latch's.
      //
      // Caught in review: latching the reconcile's session read made it see
      // `confirmed == null`, and because its epoch is captured AFTER the
      // sign-out's bump the supersession branch does not fire — so a
      // successful sign-in surfaced as AuthServerException("the server
      // reported no session"). It also made #280's AuthBloc guard dead on
      // web, since the authenticated state it protects became unreachable.
      test('a sign-in inside the sign-out window still succeeds (#285 / '
          '#280)', () async {
        final signOutGate = Completer<Response<String>>();
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) => signOutGate.future);
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-in/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _ok(_grantJson()));
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        final signOut = repo.signOut();
        await pumpEventQueue();

        final session = await repo.signIn(
          email: 'web@example.com',
          password: 'securepassword',
        );

        expect(session.user.id, 'user-1');
        expect(repo.currentAuthState, isA<AuthStateAuthenticated>());

        signOutGate.complete(
          Response(statusCode: 200, requestOptions: RequestOptions()),
        );
        await signOut;

        // And the sign-in survives the sign-out resolving afterwards.
        expect(repo.currentAuthState, isA<AuthStateAuthenticated>());
      });

      // Raised by review (Copilot + CodeRabbit, independently). The latch
      // must survive until the LAST outstanding revocation settles, which a
      // bool cannot express: the first completion clears it while a second
      // POST is still in flight, reopening the window it exists to close.
      //
      // Not reachable through today's only caller —
      // `AuthBloc._onSessionEnd` is `droppable()`, so a second
      // `AuthSignOutRequested` is dropped while one is being handled. But
      // `signOut()` is a public interface method and this class cannot see
      // that property of its caller, which is the same shape of latent bug
      // #285 itself was about.
      test('an overlapping sign-out keeps the latch raised until the last '
          'revocation settles (#285, raised in review)', () async {
        final first = Completer<Response<String>>();
        final second = Completer<Response<String>>();
        final gates = <Completer<Response<String>>>[first, second];
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) => gates.removeAt(0).future);
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        final signOutA = repo.signOut();
        final signOutB = repo.signOut();
        await pumpEventQueue();

        first.complete(
          Response(statusCode: 200, requestOptions: RequestOptions()),
        );
        await signOutA;

        // B's revocation is still outstanding, so the window is still open.
        expect(await repo.getSession(), isNull);
        verifyNever(
          () => mockDio.get<String>(any(), options: any(named: 'options')),
        );

        second.complete(
          Response(statusCode: 200, requestOptions: RequestOptions()),
        );
        await signOutB;

        // Now, and only now, the latch is down.
        expect(await repo.getSession(), isNotNull);
      });

      test('the latch is released once the sign-out resolves — a later '
          'getSession works normally (#285)', () async {
        when(() => mockDio.post<String>(any(), options: any(named: 'options')))
            .thenAnswer(
              (_) async => Response(
                statusCode: 200,
                requestOptions: RequestOptions(),
              ),
            );
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        await repo.signOut();

        expect(await repo.getSession(), isNotNull);
        expect(repo.currentAuthState, isA<AuthStateAuthenticated>());
      });

      // #348 AMENDS this clause of #285 — it is not a regression
      // against it. #285 released the latch in a `finally` on every outcome
      // so a transient fault could not raise it for the life of the
      // process.
      // The other half of that trade is what #348 reports: on a failed
      // revocation the cookie is still live — `signOut` logs exactly that —
      // and releasing hands the next getSession a session the user ended.
      //
      // The objection #285 recorded ("this client can never read a session
      // again") was overstated, which is what makes the amendment possible:
      // `signIn` does not consult the latch, so an exit always existed, and
      // on web the latch is tab-lifetime so a reload clears it too.
      test('the latch is HELD when the sign-out POST throws — the cookie is '
          'still live (#348, amending #285)', () async {
        when(() => mockDio.post<String>(any(), options: any(named: 'options')))
            .thenThrow(
              DioException(
                type: DioExceptionType.connectionError,
                requestOptions: RequestOptions(),
              ),
            );
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        await repo.signOut();

        expect(await repo.getSession(), isNull);
        // Refused rather than asked: the latch is a statement about the
        // request, so no round trip is made at all.
        verifyNever(
          () => mockDio.get<String>(any(), options: any(named: 'options')),
        );
        expect(repo.currentAuthState, isA<AuthStateUnauthenticated>());
      });
    });

    // ── #348 / #346: what signOut does when its POST RESOLVES ────────────
    //
    // The two issues are the same await resolving into its two outcomes, so
    // one rule covers both:
    //
    //   - succeeded, state no longer unauthenticated -> a sign-in landed in
    //     the window and the revocation's `Set-Cookie: Max-Age=0` deletes by
    //     NAME, so it just deleted the new cookie -> re-validate (#346).
    //   - not observed to succeed -> the cookie is live -> hold the latch,
    //     unless a grant already replaced it (#348).
    //   - otherwise -> release, as before.
    group('signOut() settles by what the revocation actually did', () {
      // The gap that let #348 survive #285's review: every Response in the
      // latch group above is a 200, so the "server declined to revoke" case
      // — the one #348 is actually about — had no coverage at all.
      test('a non-2xx revocation holds the latch — the server declined, so '
          'the cookie was never cleared (#348)', () async {
        when(() => mockDio.post<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _status(500));
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        await repo.signOut();

        expect(await repo.getSession(), isNull);
        verifyNever(
          () => mockDio.get<String>(any(), options: any(named: 'options')),
        );
      });

      test('a successful revocation still releases the latch (#348 keeps '
          "#285's normal path)", () async {
        when(() => mockDio.post<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _status(200));
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        await repo.signOut();

        expect(await repo.getSession(), isNotNull);
      });

      // Raised in review on the #348 PR, and deliberately NOT changed. With
      // two sign-outs overlapping, one failing and one succeeding, the failure
      // raises the latch without knowing the other call's 2xx already cleared
      // the cookie. The latch is then held over an empty jar, and that is
      // still the right answer: BetterAuth's sign-out expires the session
      // cookie on every 2xx, so every reader answers as an unlatched one
      // would. A session read finds no session either way; a grant that
      // carries no session is refused either way; a grant that carries one
      // releases the latch before anything reads it.
      //
      // Not reachable through today's only caller either — `AuthBloc` is
      // `droppable()` on sign-out. [_pendingSignOuts] handles the same
      // overlap anyway because getting it wrong fails OPEN; this fails
      // closed. The one case that tells held from released is another tab
      // signing in over the shared jar, which a single failed sign-out's
      // latch refuses too. These pin the latch as kept, in both completion
      // orders, so that trade is visible the next time someone proposes it.
      test('overlapping sign-outs with mixed outcomes keep the latch held — '
          'the failure resolving first (#348, kept in review)', () async {
        final failing = Completer<Response<String>>();
        final succeeding = Completer<Response<String>>();
        final gates = <Completer<Response<String>>>[failing, succeeding];
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) => gates.removeAt(0).future);
        // Answers with a session so a released latch would show. The real
        // jar is empty after the 2xx.
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        final signOutA = repo.signOut();
        final signOutB = repo.signOut();
        await pumpEventQueue();

        failing.complete(_status(500));
        await signOutA;
        succeeding.complete(_status(200));
        await signOutB;

        expect(await repo.getSession(), isNull, reason: 'the latch holds');
        verifyNever(
          () => mockDio.get<String>(any(), options: any(named: 'options')),
        );
      });

      test('overlapping sign-outs with mixed outcomes keep the latch held — '
          'the success resolving first (#348, kept in review)', () async {
        final failing = Completer<Response<String>>();
        final succeeding = Completer<Response<String>>();
        final gates = <Completer<Response<String>>>[failing, succeeding];
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) => gates.removeAt(0).future);
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        final signOutA = repo.signOut();
        final signOutB = repo.signOut();
        await pumpEventQueue();

        succeeding.complete(_status(200));
        await signOutB;
        failing.complete(_status(500));
        await signOutA;

        expect(await repo.getSession(), isNull, reason: 'the latch holds');
        verifyNever(
          () => mockDio.get<String>(any(), options: any(named: 'options')),
        );
      });

      // The release condition. The exit is a credential grant because the
      // server issuing a new session cookie is what makes the old one
      // unreachable — same name, so the browser has overwritten it.
      test(
        'a successful credential grant releases a held latch (#348)',
        () async {
          when(
            () => mockDio.post<String>(
              '$testAuthBasePath/sign-out',
              options: any(named: 'options'),
            ),
          ).thenAnswer((_) async => _status(500));
          when(
            () => mockDio.post<String>(
              '$testAuthBasePath/sign-in/email',
              data: any(named: 'data'),
              options: any(named: 'options'),
            ),
          ).thenAnswer((_) async => _ok(_grantJson()));
          when(() => mockDio.get<String>(any(), options: any(named: 'options')))
              .thenAnswer((_) async => _ok(_sessionJson()));

          await repo.signOut();
          expect(await repo.getSession(), isNull, reason: 'latch is held');

          await repo.signIn(email: 'a@b.com', password: 'pass');

          expect(await repo.getSession(), isNotNull);
          expect(repo.currentAuthState, isA<AuthStateAuthenticated>());
        },
      );

      // The negative twin of the case above, and the reason the two belong
      // together: the release is gated on a grant the server ACCEPTED, not on
      // a credential POST having been attempted. Account for the grant any
      // earlier — ahead of the status check — and a rejection releases the
      // latch with no replacement cookie, which is the precise failure #348
      // exists to prevent. Nothing else in this suite pins that direction.
      test('a rejected sign-in does not release a held latch (#348)', () async {
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _status(500));
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-in/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _status(401));
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        await repo.signOut();

        await expectLater(
          repo.signIn(email: 'a@b.com', password: 'wrong'),
          throwsA(isA<AuthInvalidCredentialsException>()),
        );

        expect(
          await repo.getSession(),
          isNull,
          reason: 'the latch still holds',
        );
        verifyNever(
          () => mockDio.get<String>(any(), options: any(named: 'options')),
        );
      });

      // Nor is the status check by itself the gate. BetterAuth's
      // USER_ALREADY_EXISTS envelope is not status-gated, so a 2xx can still
      // be a rejection, and the body has to be decoded and read before the
      // grant counts. Releasing here would release the latch over a response
      // that set no cookie at all.
      test('a 2xx duplicate-email sign-up does not release a held latch '
          '(#348)', () async {
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _status(500));
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-up/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer(
          (_) async => _status(200, {
            'code': 'USER_ALREADY_EXISTS',
            'message': 'User already exists',
          }),
        );
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        await repo.signOut();

        await expectLater(
          repo.signUp(email: 'dup@b.com', password: 'p', username: 'u'),
          throwsA(isA<AuthEmailAlreadyExistsException>()),
        );

        expect(
          await repo.getSession(),
          isNull,
          reason: 'the latch still holds',
        );
        verifyNever(
          () => mockDio.get<String>(any(), options: any(named: 'options')),
        );
      });

      // #346. The mirror of the case above: the POST
      // SUCCEEDS, late, and its `Set-Cookie: Max-Age=0` deletes by cookie
      // NAME — so it clears the cookie the sign-in inside the window just
      // received. In-memory state would otherwise say authenticated over a
      // cookie that no longer exists, and the next request 401s.
      test('a late successful revocation re-validates the session a sign-in '
          'created inside the window (#346)', () async {
        final revocation = Completer<Response<String>>();
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) => revocation.future);
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-in/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _ok(_grantJson()));

        // The reconcile sees a live session; the re-validation afterwards
        // sees BetterAuth's 200-with-null-body, because the revocation's
        // header has just deleted the cookie by name.
        final sessionReads = <Response<String>>[
          _ok(_sessionJson()),
          _status(200),
        ];
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => sessionReads.removeAt(0));

        final signOut = repo.signOut();
        await pumpEventQueue();

        await repo.signIn(email: 'a@b.com', password: 'pass');
        expect(repo.currentAuthState, isA<AuthStateAuthenticated>());

        revocation.complete(_status(200));
        await signOut;

        // Settled against the server rather than left asserting a session
        // over a cookie this revocation deleted.
        expect(sessionReads, isEmpty, reason: 're-validation must have run');
        expect(repo.currentAuthState, isA<AuthStateUnauthenticated>());
      });

      // The interleaving neither issue spelled out. A grant that lands
      // inside the window has already replaced the cookie (same name), so a
      // failed revocation leaves nothing for THIS client to adopt and the
      // latch must not be raised over a session the user just created.
      //
      // The old session is still valid server-side — that is #390, not a
      // latch this class can hold.
      test('a failed revocation does NOT hold the latch when a grant landed '
          'inside the window (#348)', () async {
        final revocation = Completer<Response<String>>();
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) => revocation.future);
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-in/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _ok(_grantJson()));
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        final signOut = repo.signOut();
        await pumpEventQueue();

        await repo.signIn(email: 'a@b.com', password: 'pass');

        revocation.completeError(
          DioException(
            type: DioExceptionType.connectionError,
            requestOptions: RequestOptions(),
          ),
        );
        await signOut;

        expect(await repo.getSession(), isNotNull);
        expect(repo.currentAuthState, isA<AuthStateAuthenticated>());
      });

      // signOut() is contractually best-effort and never throws — pinned
      // elsewhere for the POST. The re-validation runs after the revocation
      // already succeeded, so it must not become the first thing able to
      // throw out of a completed sign-out.
      test('a re-validation that fails does not throw out of signOut, and '
          'leaves the granted session alone (#346)', () async {
        final revocation = Completer<Response<String>>();
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) => revocation.future);
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-in/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _ok(_grantJson()));

        var sessionReads = 0;
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async {
              sessionReads += 1;
              if (sessionReads == 1) return _ok(_sessionJson());
              throw DioException(
                type: DioExceptionType.connectionError,
                requestOptions: RequestOptions(),
              );
            });

        final signOut = repo.signOut();
        await pumpEventQueue();
        await repo.signIn(email: 'a@b.com', password: 'pass');

        revocation.complete(_status(200));

        await expectLater(signOut, completes);
        expect(sessionReads, 2, reason: 're-validation must have been tried');
        // Indeterminate: the state is left as it was rather than torn down
        // on a network fault.
        expect(repo.currentAuthState, isA<AuthStateAuthenticated>());
      });

      // ── The window between the credential POST and the reconcile ───────
      //
      // Raised in review. The cookie is replaced the moment the credential
      // POST resolves; `AuthStateAuthenticated` is not emitted until the
      // reconcile's GET comes back. Reading `currentAuthState` to decide
      // whether a grant landed misses everything in that gap, which is a
      // full round trip wide. Both tests below park a reconcile there.

      test(
        'a failed revocation does not hold the latch while the grant is '
        'still reconciling — the cookie was already replaced (#348)',
        () async {
          final revocation = Completer<Response<String>>();
          final firstRead = Completer<Response<String>>();
          when(
            () => mockDio.post<String>(
              '$testAuthBasePath/sign-out',
              options: any(named: 'options'),
            ),
          ).thenAnswer((_) => revocation.future);
          when(
            () => mockDio.post<String>(
              '$testAuthBasePath/sign-in/email',
              data: any(named: 'data'),
              options: any(named: 'options'),
            ),
          ).thenAnswer((_) async => _ok(_grantJson()));

          var reads = 0;
          when(() => mockDio.get<String>(any(), options: any(named: 'options')))
              .thenAnswer((_) {
                reads += 1;
                return reads == 1
                    ? firstRead.future
                    : Future.value(_ok(_sessionJson()));
              });

          final signOut = repo.signOut();
          await pumpEventQueue();

          final signIn = repo.signIn(email: 'a@b.com', password: 'pass');
          await pumpEventQueue();

          // The grant is accepted and its cookie is in the jar, but the state
          // still reads unauthenticated — that is the whole gap.
          expect(repo.currentAuthState, isA<AuthStateUnauthenticated>());

          revocation.completeError(
            DioException(
              type: DioExceptionType.connectionError,
              requestOptions: RequestOptions(),
            ),
          );
          await signOut;

          firstRead.complete(_ok(_sessionJson()));
          await signIn;

          expect(repo.currentAuthState, isA<AuthStateAuthenticated>());
          expect(
            await repo.getSession(),
            isNotNull,
            reason: 'the latch must not be held over the new session',
          );
        },
      );

      test('a revocation that completes mid-reconcile is not adopted over — '
          "its Set-Cookie deleted the grant's cookie (#346)", () async {
        final revocation = Completer<Response<String>>();
        final firstRead = Completer<Response<String>>();
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) => revocation.future);
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-in/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _ok(_grantJson()));

        var reads = 0;
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) {
              reads += 1;
              // The reconcile's own read is gated; the settle that follows sees
              // BetterAuth's 200-with-null-body, the cookie now being gone.
              return reads == 1 ? firstRead.future : Future.value(_status(200));
            });

        final signOut = repo.signOut();
        await pumpEventQueue();

        final signIn = repo.signIn(email: 'a@b.com', password: 'pass');
        await pumpEventQueue();

        revocation.complete(_status(200));
        await signOut;

        // The reconcile's read was sent BEFORE the deletion, so it still
        // describes a live session. Adopting it is the #346 failure.
        firstRead.complete(_ok(_sessionJson()));

        await expectLater(signIn, throwsA(isA<AuthSupersededException>()));
        expect(repo.currentAuthState, isA<AuthStateUnauthenticated>());
      });

      // The same physical race as the test above, reached through the
      // reconcile's INDETERMINATE exit. Without the revocation recheck there,
      // the readable grant is adopted with an unconfirmed expiry (#180) over
      // a cookie the revocation has already deleted by name — #346
      // reproduced inside the fix for #346.
      test('a revocation that completes mid-reconcile is not adopted over '
          'when the reconcile itself fails (#346)', () async {
        final revocation = Completer<Response<String>>();
        final firstRead = Completer<Response<String>>();
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) => revocation.future);
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-in/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _ok(_grantJson()));

        var reads = 0;
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) {
              reads += 1;
              return reads == 1 ? firstRead.future : Future.value(_status(200));
            });

        final signOut = repo.signOut();
        await pumpEventQueue();

        final signIn = repo.signIn(email: 'a@b.com', password: 'pass');
        await pumpEventQueue();

        revocation.complete(_status(200));
        await signOut;

        // Indeterminate, not definitive — the branch that would otherwise
        // keep the grant rather than fail the sign-in.
        firstRead.completeError(
          DioException(
            type: DioExceptionType.connectionError,
            requestOptions: RequestOptions(),
          ),
        );

        await expectLater(signIn, throwsA(isA<AuthSupersededException>()));
        expect(repo.currentAuthState, isA<AuthStateUnauthenticated>());
      });

      // And through the DEFINITIVE-null exit, where the cost is the error
      // type rather than the state: `AuthServerException` reaches the form as
      // AuthFailureServer, blaming the server for the user's own sign-out —
      // the symptom #146 names.
      test('a revocation that completes mid-reconcile supersedes rather than '
          'blaming the server for the empty read (#346, #146)', () async {
        final revocation = Completer<Response<String>>();
        final firstRead = Completer<Response<String>>();
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) => revocation.future);
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-in/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _ok(_grantJson()));

        var reads = 0;
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) {
              reads += 1;
              return reads == 1 ? firstRead.future : Future.value(_status(200));
            });

        final signOut = repo.signOut();
        await pumpEventQueue();

        final signIn = repo.signIn(email: 'a@b.com', password: 'pass');
        await pumpEventQueue();

        revocation.complete(_status(200));
        await signOut;

        // The read raced the deletion and lost: BetterAuth's 200-with-null
        // body, which is a definitive "no session".
        firstRead.complete(_status(200));

        await expectLater(signIn, throwsA(isA<AuthSupersededException>()));
        expect(repo.currentAuthState, isA<AuthStateUnauthenticated>());
      });

      // #346's failure turned around: the sign-out clobbering the sign-in.
      // The settle read is issued AFTER the revocation completed, so a
      // credential POST starting now receives a cookie that revocation
      // cannot delete. This read was sent before that cookie existed and
      // comes back describing no session — and `_sessionEpoch` counts
      // sign-outs, so it cannot see the grant that overtook it.
      test('a settle read does not clobber a grant that landed while it was '
          'in flight (#346)', () async {
        final revocation = Completer<Response<String>>();
        final settleRead = Completer<Response<String>>();
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) => revocation.future);
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-in/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _ok(_grantJson()));

        var reads = 0;
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) {
              reads += 1;
              // 1: the first sign-in's reconcile. 2: the settle, held open.
              // 3: the second sign-in's reconcile.
              return reads == 2
                  ? settleRead.future
                  : Future.value(_ok(_sessionJson()));
            });

        final signOut = repo.signOut();
        await pumpEventQueue();

        // A grant inside the window is what makes the settle run at all.
        await repo.signIn(email: 'a@b.com', password: 'pass');

        revocation.complete(_status(200));
        await pumpEventQueue();
        expect(reads, 2, reason: 'the settle read is in flight');

        // A NEWER grant lands while the settle is still outstanding. Its
        // cookie postdates the revocation, so it is the live one.
        await repo.signIn(email: 'a@b.com', password: 'pass');
        expect(repo.currentAuthState, isA<AuthStateAuthenticated>());

        settleRead.complete(_status(200));
        await signOut;
        await pumpEventQueue();

        expect(repo.currentAuthState, isA<AuthStateAuthenticated>());
      });

      // The ADOPTION half of #348 rather than the latch half. A 2xx is not
      // proof of a replacement cookie: BetterAuth answers a
      // verification-required sign-up with 200, a null token and no
      // `Set-Cookie`. With a revocation left unobserved the previous user's
      // cookie is still in the jar, so an unlatched reconcile read would
      // authenticate whoever signs up next AS the user who just failed to
      // sign out — on a shared browser, a different person.
      test('a 2xx grant that carries no session does not adopt the cookie a '
          'failed revocation left live (#348)', () async {
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _status(500));
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-up/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _ok({'token': null, 'user': null}));
        // The previous user's session: the revocation was declined, so their
        // cookie was never cleared.
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        await repo.signOut();
        expect(await repo.getSession(), isNull, reason: 'the latch holds');

        await expectLater(
          repo.signUp(email: 'next@b.com', password: 'p', username: 'u'),
          throwsA(isA<AuthServerException>()),
        );

        expect(repo.currentAuthState, isNot(isA<AuthStateAuthenticated>()));
        // The read never ran at all: with nothing proving a replacement, the
        // reconcile has no cookie it can trust to ask about.
        verifyNever(
          () => mockDio.get<String>(any(), options: any(named: 'options')),
        );
      });

      // The same refusal, reached by a grant the server DECLINED rather than
      // one that could not be read. The envelope says on its own that no
      // session was granted — native decides on it alone — so that is what
      // surfaces, not a server fault (#331). The read still never runs.
      test('a well-formed token:null grant refused over a held latch is "no '
          'session granted" (#331)', () async {
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-out',
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _status(500));
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-up/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _ok({..._grantJson(), 'token': null}));
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        await repo.signOut();

        await expectLater(
          repo.signUp(email: 'next@b.com', password: 'p', username: 'u'),
          throwsA(isA<AuthSessionNotGrantedException>()),
        );
        expect(repo.currentAuthState, isNot(isA<AuthStateAuthenticated>()));
        verifyNever(
          () => mockDio.get<String>(any(), options: any(named: 'options')),
        );
      });

      // And over a session ended in this tab only, whose cookie is live: no
      // revocation was sent to end it (#541).
      test('a 2xx grant that carries no session does not adopt the cookie a '
          'session ended here left live (#541)', () async {
        when(
          () => mockDio.post<String>(
            '$testAuthBasePath/sign-up/email',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => _ok({..._grantJson(), 'token': null}));
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));
        await repo.getSession();
        expect(repo.currentAuthState, isA<AuthStateAuthenticated>());
        await repo.endSessionHere();
        clearInteractions(mockDio);

        await expectLater(
          repo.signUp(email: 'next@b.com', password: 'p', username: 'u'),
          throwsA(isA<AuthSessionNotGrantedException>()),
        );

        expect(repo.currentAuthState, const AuthStateUnauthenticated());
        verifyNever(
          () => mockDio.get<String>(any(), options: any(named: 'options')),
        );
        // Nor did it release the latch.
        expect(await repo.getSession(), isNull);
        verifyNever(
          () => mockDio.get<String>(any(), options: any(named: 'options')),
        );
      });
    });

    // Pins the premise that bounds `_reconcileCredentialGrant`'s success
    // path. That branch does not recheck the epoch, which is only safe
    // because no subscriber can observe an emission and call signOut()
    // before an awaiting caller resumes. `_stateController` is `sync: true`,
    // but [watchAuthState] bridges it through `replayThenForward`, whose
    // delivery is asynchronous, so the synchrony never escapes the class.
    //
    // If this test ever fails, the success path has acquired a real
    // supersession window and needs the guard its failure branches have.
    group('watchAuthState() delivery ordering', () {
      test('subscribers are notified AFTER an awaiting caller resumes, which '
          'is what makes the reconcile success path safe without a '
          'recheck', () async {
        when(() => mockDio.get<String>(any(), options: any(named: 'options')))
            .thenAnswer((_) async => _ok(_sessionJson()));

        final order = <String>[];
        final sub = repo.watchAuthState().listen((state) {
          if (state is AuthStateAuthenticated) order.add('subscriber');
        });
        addTearDown(sub.cancel);

        await repo.getSession().then((_) => order.add('awaiting-caller'));
        await pumpEventQueue();

        expect(order, ['awaiting-caller', 'subscriber']);
      });
    });

    group('watchAuthState()', () {
      test('replays AuthStateUnknown as initial state', () async {
        await expectLater(
          repo.watchAuthState().take(1),
          emits(isA<AuthStateUnknown>()),
        );
      });
    });

    group('no email strategy', () {
      // The missing strategy is logged with the Dio's base URL, redacted.
      setUp(() {
        when(() => mockDio.options).thenReturn(
          BaseOptions(baseUrl: 'https://user:pw@bge.example.com/api?token=x'),
        );
      });

      test('signIn throws AuthServerException', () async {
        final noStrategyRepo = WebAuthRepositoryImpl(
          identity: _identity().copyWith(strategies: []),
          dio: mockDio,
        );

        expect(
          () => noStrategyRepo.signIn(email: 'a@b.com', password: 'p'),
          throwsA(isA<AuthServerException>()),
        );

        await noStrategyRepo.onDispose();
      });

      group('logs the missing strategy', () {
        late List<LogRecord> records;
        late StreamSubscription<LogRecord> sub;
        late Level previousLevel;
        late WebAuthRepositoryImpl noStrategyRepo;

        setUp(() {
          records = [];
          previousLevel = Logger.root.level;
          Logger.root.level = Level.ALL;
          sub = Logger.root.onRecord.listen(records.add);
          noStrategyRepo = WebAuthRepositoryImpl(
            identity: _identity().copyWith(strategies: []),
            dio: mockDio,
          );
        });

        tearDown(() async {
          await sub.cancel();
          Logger.root.level = previousLevel;
          await noStrategyRepo.onDispose();
        });

        Future<void> expectLoggedOnceThenThrown(
          Future<Object?> Function() call,
        ) async {
          await expectLater(
            call,
            throwsA(
              isA<AuthServerException>().having(
                (e) => e.message,
                'message',
                'This server does not support email/password authentication.',
              ),
            ),
          );

          final logged = records
              .where(
                (r) =>
                    r.loggerName == 'bge.web.auth.repository' &&
                    r.level == Level.SEVERE &&
                    r.message ==
                        'Email/password strategy missing on cached identity',
              )
              .toList();
          expect(logged, hasLength(1));
          expect(LogRecordFormatter.contextOf(logged.single), {
            'base_url': 'https://bge.example.com/api',
            'has_strategies': false,
            'strategy_count': 0,
          });
          verifyNever(
            () => mockDio.post<String>(
              any(),
              data: any(named: 'data'),
              options: any(named: 'options'),
            ),
          );
        }

        test(
          'signIn logs the missing strategy once, redacted, then throws',
          () async {
            await expectLoggedOnceThenThrown(
              () => noStrategyRepo.signIn(email: 'a@b.com', password: 'p'),
            );
          },
        );

        test(
          'signUp logs the missing strategy once, redacted, then throws',
          () async {
            await expectLoggedOnceThenThrown(
              () => noStrategyRepo.signUp(
                email: 'a@b.com',
                password: 'p',
                username: 'u',
              ),
            );
          },
        );
      });
    });
  });
}
