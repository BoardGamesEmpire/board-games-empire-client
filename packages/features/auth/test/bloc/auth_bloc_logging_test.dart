import 'dart:async';

import 'package:auth/src/bloc/auth_bloc.dart';
import 'package:auth/src/bloc/auth_bloc_state.dart';
import 'package:auth/src/bloc/auth_event.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/repositories.dart';
import 'package:logging/logging.dart';
import 'package:mocktail/mocktail.dart';
import 'package:observability/observability.dart';

import '../support/auth_test_fixtures.dart';

/// Failure logging (#100) is centralized in `onTransition` (warn/error by
/// severity bucket) plus `onError` (backstop). These tests drive the bloc
/// through each seam and assert the level of the record it emits on its own
/// `bge.auth.bloc` logger, captured off `Logger.root` (delivery is
/// synchronous — package:logging uses a sync broadcast controller).
void main() {
  late MockAuthRepository repo;
  late List<LogRecord> records;
  late StreamSubscription<LogRecord> sub;
  late Level previous;

  setUp(() {
    repo = MockAuthRepository();
    when(() => repo.watchAuthState()).thenAnswer((_) => const Stream.empty());
    // #98: the indeterminate session-check paths consult the cached session
    // before falling back to the retry view. "Nothing cached" keeps this
    // suite asserting the log severities for AuthSessionCheckFailed.
    when(() => repo.restoreCachedSession()).thenAnswer((_) async => null);
    when(() => repo.getCachedSession()).thenAnswer((_) async => null);
    records = [];
    previous = Logger.root.level;
    Logger.root.level = Level.ALL;
    sub = Logger.root.onRecord.listen(records.add);
  });
  tearDown(() async {
    await sub.cancel();
    Logger.root.level = previous;
  });

  Iterable<LogRecord> fromBloc() =>
      records.where((r) => r.loggerName == 'bge.auth.bloc');
  Iterable<LogRecord> warns() =>
      fromBloc().where((r) => r.level == Level.WARNING);
  Iterable<LogRecord> errors() =>
      fromBloc().where((r) => r.level == Level.SEVERE);

  blocTest<AuthBloc, AuthBlocState>(
    'warns (not errors) on invalid credentials — a recoverable outcome',
    build: () {
      when(
        () => repo.signIn(
          email: any(named: 'email'),
          password: any(named: 'password'),
        ),
      ).thenThrow(const AuthInvalidCredentialsException());
      return AuthBloc(authRepository: repo);
    },
    act: (b) =>
        b.add(const AuthSignInRequested(email: 'a@b.co', password: 'x')),
    verify: (_) {
      expect(warns(), isNotEmpty);
      expect(errors(), isEmpty);
    },
  );

  blocTest<AuthBloc, AuthBlocState>(
    'warns (not errors) when this device could not decode a reply — a local, '
    'recoverable outcome (#357)',
    build: () {
      when(
        () => repo.signIn(
          email: any(named: 'email'),
          password: any(named: 'password'),
        ),
      ).thenThrow(const AuthLocalDecodeException(message: 'no isolate'));
      return AuthBloc(authRepository: repo);
    },
    act: (b) =>
        b.add(const AuthSignInRequested(email: 'a@b.co', password: 'x')),
    verify: (_) {
      expect(warns(), isNotEmpty);
      expect(errors(), isEmpty);
      // Nothing else logs this fault on native, so the record carries the
      // exception — and through it the platform's own error — or the only
      // trace of a device failing to spawn isolates is a state name.
      expect(warns().single.error, isA<AuthLocalDecodeException>());
    },
  );

  blocTest<AuthBloc, AuthBlocState>(
    'warns (not errors) when the server granted no session — an expected '
    'outcome of its configuration, which error-level noise would turn into '
    'bug reports (#331)',
    build: () {
      when(
        () => repo.signUp(
          email: any(named: 'email'),
          password: any(named: 'password'),
          username: any(named: 'username'),
          firstName: any(named: 'firstName'),
          lastName: any(named: 'lastName'),
        ),
      ).thenThrow(const AuthSessionNotGrantedException());
      return AuthBloc(authRepository: repo);
    },
    act: (b) => b.add(
      const AuthRegisterRequested(
        email: 'a@b.co',
        password: 'x',
        username: 'u',
      ),
    ),
    verify: (_) {
      expect(warns(), isNotEmpty);
      expect(errors(), isEmpty);
    },
  );

  blocTest<AuthBloc, AuthBlocState>(
    'warns (not errors) when the account needs a second sign-in step — the '
    'password was right and nothing is broken (#704)',
    build: () {
      when(
        () => repo.signIn(
          email: any(named: 'email'),
          password: any(named: 'password'),
        ),
      ).thenThrow(const AuthTwoFactorRequiredException());
      return AuthBloc(authRepository: repo);
    },
    act: (b) =>
        b.add(const AuthSignInRequested(email: 'a@b.co', password: 'x')),
    verify: (_) {
      expect(warns(), isNotEmpty);
      expect(errors(), isEmpty);
    },
  );

  blocTest<AuthBloc, AuthBlocState>(
    'warns (not errors) when the server wants the email confirmed — the '
    'user has a step to take, and nothing is broken (#394)',
    build: () {
      when(
        () => repo.signIn(
          email: any(named: 'email'),
          password: any(named: 'password'),
        ),
      ).thenThrow(const AuthEmailNotVerifiedException());
      return AuthBloc(authRepository: repo);
    },
    act: (b) =>
        b.add(const AuthSignInRequested(email: 'a@b.co', password: 'x')),
    verify: (_) {
      expect(warns(), isNotEmpty);
      expect(errors(), isEmpty);
    },
  );

  blocTest<AuthBloc, AuthBlocState>(
    'warns (not errors) when a session that failed to start ended here — the '
    'shell has logged the fault itself (#541)',
    build: () {
      when(() => repo.endSessionHere())
          .thenAnswer((_) async => SessionEndScope.here);
      return AuthBloc(authRepository: repo);
    },
    act: (b) => b.add(const AuthSessionStartFailed()),
    verify: (_) {
      expect((warns().single.object! as ContextLogMessage).context, {
        'event': 'AuthSessionStartFailed',
        'failure': 'AuthFailureSessionNotStarted',
      });
      expect(errors(), isEmpty);
    },
  );

  blocTest<AuthBloc, AuthBlocState>(
    'errors on an unexpected server failure (AuthFailureServer)',
    build: () {
      when(
        () => repo.signIn(
          email: any(named: 'email'),
          password: any(named: 'password'),
        ),
      ).thenThrow(const AuthServerException(message: 'boom', statusCode: 500));
      return AuthBloc(authRepository: repo);
    },
    act: (b) =>
        b.add(const AuthSignInRequested(email: 'a@b.co', password: 'x')),
    verify: (_) => expect(errors(), isNotEmpty),
  );

  blocTest<AuthBloc, AuthBlocState>(
    'logs a raw sign-in throw at error once, from onError, not again for the '
    'failure state it lands on (#726)',
    build: () {
      when(
        () => repo.signIn(
          email: any(named: 'email'),
          password: any(named: 'password'),
        ),
      ).thenThrow(StateError('raw'));
      return AuthBloc(authRepository: repo);
    },
    act: (b) =>
        b.add(const AuthSignInRequested(email: 'a@b.co', password: 'x')),
    verify: (_) {
      expect(errors(), hasLength(1));
      expect(errors().single.message, 'Uncaught error in AuthBloc');
      expect(errors().single.error, isA<StateError>());
    },
  );

  blocTest<AuthBloc, AuthBlocState>(
    'warns when a session check cannot complete (network) — indeterminate',
    build: () {
      when(() => repo.getSession())
          .thenThrow(const AuthNetworkException(message: 'offline'));
      return AuthBloc(authRepository: repo);
    },
    act: (b) => b.add(const AuthSessionCheckRequested()),
    verify: (_) {
      expect(warns(), isNotEmpty);
      expect(errors(), isEmpty);
    },
  );

  blocTest<AuthBloc, AuthBlocState>(
    'errors when a session check hits an unexpected non-auth fault',
    build: () {
      when(() => repo.getSession()).thenThrow(StateError('locked keychain'));
      return AuthBloc(authRepository: repo);
    },
    act: (b) => b.add(const AuthSessionCheckRequested()),
    verify: (_) => expect(errors(), isNotEmpty),
  );

  blocTest<AuthBloc, AuthBlocState>(
    'errors via the onError backstop when sign-out throws unexpectedly',
    build: () {
      when(() => repo.signOut()).thenThrow(StateError('disk gone'));
      return AuthBloc(authRepository: repo);
    },
    act: (b) => b.add(const AuthSignOutRequested()),
    // Sign-out still flips to Unauthenticated; the throw rides addError,
    // which onError logs at error.
    errors: () => [isA<StateError>()],
    verify: (_) => expect(errors(), isNotEmpty),
  );
}
