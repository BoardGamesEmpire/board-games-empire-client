import 'dart:async';
import 'dart:convert';

import 'package:bge_test_support/domain.dart';
import 'package:dio/dio.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';

/// Shared by the suites that drive the web auth repository across tabs
/// (#432): the server it talks to, the answers that server gives, and the
/// stubs that have a [MockDio] give them.

class MockDio extends Mock implements Dio {}

const kSession = '$testAuthBasePath/get-session';
const kSignOut = '$testAuthBasePath/sign-out';
const kSignIn = '$testAuthBasePath/sign-in/email';

/// The shared identity with the email/password strategy these suites sign in
/// by.
ServerIdentity emailIdentity() => testServerIdentity().copyWith(
  strategies: [testEmailAndPasswordStrategy(signUpDisabled: true)],
);

Map<String, Object?> _userJson(String userId) => {
  'id': userId,
  'name': 'name-$userId',
  'email': '$userId@example.com',
  'emailVerified': true,
  'createdAt': '2024-01-01T00:00:00.000Z',
  'updatedAt': '2024-01-01T00:00:00.000Z',
};

/// The sign-in answer for [userId], which grants a session unless
/// [carriesSession] is false.
Response<String> grantFor(String userId, {bool carriesSession = true}) =>
    Response(
      data: jsonEncode({
        'token': carriesSession ? 'grant-$userId' : null,
        'user': _userJson(userId),
      }),
      statusCode: 200,
      requestOptions: RequestOptions(),
    );

/// The session read's answer while the cookie is [userId]'s.
Response<String> sessionFor(String userId) => Response(
  data: jsonEncode({
    'session': {
      'id': 'sess-$userId',
      'token': 'tok-$userId',
      'expiresAt': '2099-01-01T00:00:00.000Z',
      'userId': userId,
    },
    'user': _userJson(userId),
  }),
  statusCode: 200,
  requestOptions: RequestOptions(),
);

/// BetterAuth's answer for no session: 200 with a null body.
Response<String> noSession() => Response(
  data: 'null',
  statusCode: 200,
  requestOptions: RequestOptions(),
);

/// A request no server answered.
DioException unreachable() => DioException(
  type: DioExceptionType.connectionError,
  requestOptions: RequestOptions(),
);

extension SessionStubs on MockDio {
  /// Answers every session read with [userId]'s session.
  void stubSession(String userId) {
    when(() => get<String>(kSession, options: any(named: 'options')))
        .thenAnswer((_) async => sessionFor(userId));
  }

  /// Answers every session read with no session.
  void stubNoSession() {
    when(() => get<String>(kSession, options: any(named: 'options')))
        .thenAnswer((_) async => noSession());
  }

  /// Answers the session reads in order, one each, taking each off [answers].
  void stubSessionReads(List<Future<Response<String>>> answers) {
    when(() => get<String>(kSession, options: any(named: 'options')))
        .thenAnswer((_) => answers.removeAt(0));
  }

  /// Leaves every session read unanswered ([unreachable]).
  void failSessionRead() {
    when(() => get<String>(kSession, options: any(named: 'options')))
        .thenThrow(unreachable());
  }

  /// Answers the credential POST with [grant].
  void stubSignIn(FutureOr<Response<String>> grant) {
    when(
      () => post<String>(
        kSignIn,
        data: any(named: 'data'),
        options: any(named: 'options'),
      ),
    ).thenAnswer((_) async => grant);
  }
}
