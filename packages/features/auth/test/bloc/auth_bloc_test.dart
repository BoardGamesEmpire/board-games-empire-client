import 'dart:async';

import 'package:auth/src/bloc/auth_bloc.dart';
import 'package:auth/src/bloc/auth_bloc_state.dart';
import 'package:auth/src/bloc/auth_event.dart';
import 'package:bge_test_support/domain.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/dto.dart';

import '../support/auth_test_fixtures.dart';

/// Lets a `blocTest` `build` hand the gate its session end waits on, a
/// sign-out or a session that failed to start, to `act` (#280, #541).
Completer<void>? _endGate;

void main() {
  late MockAuthRepository mockRepo;

  setUp(() {
    _endGate = null;
    mockRepo = MockAuthRepository();
    when(() => mockRepo.watchAuthState())
        .thenAnswer((_) => const Stream.empty());
    // #98: the indeterminate session-check paths now consult the cached
    // session before falling back to the retry view. Default to "nothing
    // cached" so these suites keep asserting the pre-#98 behaviour; the
    // restore paths are covered in auth_bloc_offline_restore_test.dart.
    when(() => mockRepo.restoreCachedSession()).thenAnswer((_) async => null);
    // #98 review: the check path probes the cached session (pure read) to
    // decide whether a restore budget applies.
    when(() => mockRepo.getCachedSession()).thenAnswer((_) async => null);
  });

  group('AuthBloc', () {
    group('AuthFailureCleared', () {
      // The widget tests for this run against a mock bloc and only verify
      // that the event was dispatched, so they would pass just the same if
      // this handler emitted the wrong state or stopped clearing at all.
      blocTest<AuthBloc, AuthBlocState>(
        'retires a spent failure to unauthenticated so its banner stops '
        'rendering',
        build: () => AuthBloc(authRepository: mockRepo),
        seed: () => const AuthFailureInvalidCredentials(),
        act: (b) => b.add(const AuthFailureCleared()),
        expect: () => [const AuthUnauthenticated()],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'leaves an authenticated session alone — clearing a banner must not '
        'look like a sign-out',
        build: () => AuthBloc(authRepository: mockRepo),
        seed: () => AuthAuthenticated(session: testAuthResponse()),
        act: (b) => b.add(const AuthFailureCleared()),
        expect: () => const <AuthBlocState>[],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'is inert when no failure is showing',
        build: () => AuthBloc(authRepository: mockRepo),
        seed: () => const AuthUnauthenticated(),
        act: (b) => b.add(const AuthFailureCleared()),
        expect: () => const <AuthBlocState>[],
      );
    });

    group('AuthSessionCheckRequested', () {
      blocTest<AuthBloc, AuthBlocState>(
        'emits [session check in progress, authenticated] when session '
        'exists',
        build: () {
          when(() => mockRepo.getSession())
              .thenAnswer((_) async => testAuthResponse());
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(const AuthSessionCheckRequested()),
        expect: () => [
          const AuthSessionCheckInProgress(),
          isA<AuthAuthenticated>(),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'emits [session check in progress, unauthenticated] when no session',
        build: () {
          when(() => mockRepo.getSession()).thenAnswer((_) async => null);
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(const AuthSessionCheckRequested()),
        expect: () => [
          const AuthSessionCheckInProgress(),
          const AuthUnauthenticated(),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'emits [session check in progress, session check failed] on a '
        'network error — indeterminate, never the sign-in form (#37)',
        build: () {
          when(() => mockRepo.getSession())
              .thenThrow(const AuthNetworkException(message: 'offline'));
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(const AuthSessionCheckRequested()),
        expect: () => [
          const AuthSessionCheckInProgress(),
          const AuthSessionCheckFailed(
            kind: SessionCheckFailureKind.unreachable,
          ),
        ],
        verify: (b) => expect(
          (b.state as AuthSessionCheckFailed).cause,
          isA<AuthNetworkException>(),
        ),
      );

      blocTest<AuthBloc, AuthBlocState>(
        'emits [session check in progress, session check failed] on a '
        'server error — a 5xx cannot verify the session either',
        build: () {
          when(() => mockRepo.getSession()).thenThrow(
            const AuthServerException(
              message: 'Server error 503.',
              statusCode: 503,
            ),
          );
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(const AuthSessionCheckRequested()),
        expect: () => [
          const AuthSessionCheckInProgress(),
          const AuthSessionCheckFailed(
            kind: SessionCheckFailureKind.serverFault,
          ),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'emits [session check in progress, unauthenticated] on a rejected '
        'session (403 → invalid-credentials) — gone, not indeterminate; '
        'goes to the form, never the retry view (#37 review)',
        build: () {
          when(() => mockRepo.getSession())
              .thenThrow(const AuthInvalidCredentialsException());
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(const AuthSessionCheckRequested()),
        expect: () => [
          const AuthSessionCheckInProgress(),
          const AuthUnauthenticated(),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'emits [session check in progress, session check failed] on an '
        'unexpected non-auth fault (e.g. locked keychain) — indeterminate, '
        'never an endless splash (#37 review)',
        build: () {
          when(() => mockRepo.getSession())
              .thenThrow(StateError('keychain locked'));
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(const AuthSessionCheckRequested()),
        expect: () => [
          const AuthSessionCheckInProgress(),
          const AuthSessionCheckFailed(
            kind: SessionCheckFailureKind.unexpected,
          ),
        ],
        verify: (b) => expect(
          (b.state as AuthSessionCheckFailed).cause,
          isA<StateError>(),
        ),
      );

      // What failed decides the copy (#396): only a check nothing answered
      // tells the user to look at their connection.
      group('the failure kind follows the cause (#396)', () {
        blocTest<AuthBloc, AuthBlocState>(
          'a session check that times out fails as unreachable',
          build: () {
            // A cached session bounds the check. The restore it would enter
            // on then fails, so the timeout is what surfaces.
            when(() => mockRepo.getCachedSession())
                .thenAnswer((_) async => testAuthResponse());
            when(() => mockRepo.restoreCachedSession())
                .thenThrow(StateError('keychain unavailable'));
            when(() => mockRepo.getSession())
                .thenAnswer((_) => Completer<AuthResponse?>().future);
            return AuthBloc(
              authRepository: mockRepo,
              restoreBudget: const Duration(milliseconds: 20),
            );
          },
          act: (b) => b.add(const AuthSessionCheckRequested()),
          wait: const Duration(milliseconds: 100),
          expect: () => [
            const AuthSessionCheckInProgress(),
            const AuthSessionCheckFailed(
              kind: SessionCheckFailureKind.unreachable,
            ),
          ],
          verify: (b) => expect(
            (b.state as AuthSessionCheckFailed).cause,
            isA<TimeoutException>(),
          ),
        );

        for (final (name, Object cause, kind) in [
          (
            'a network failure fails as unreachable',
            const AuthNetworkException(message: 'offline'),
            SessionCheckFailureKind.unreachable,
          ),
          (
            'a server fault fails as serverFault',
            const AuthServerException(message: 'm', statusCode: 502),
            SessionCheckFailureKind.serverFault,
          ),
          (
            'a local decode failure fails as unexpected',
            const AuthLocalDecodeException(message: 'no isolate'),
            SessionCheckFailureKind.unexpected,
          ),
          (
            'a keychain fault fails as unexpected',
            PlatformException(code: 'locked'),
            SessionCheckFailureKind.unexpected,
          ),
        ]) {
          blocTest<AuthBloc, AuthBlocState>(
            name,
            build: () {
              when(() => mockRepo.getSession()).thenThrow(cause);
              return AuthBloc(authRepository: mockRepo);
            },
            act: (b) => b.add(const AuthSessionCheckRequested()),
            expect: () => [
              const AuthSessionCheckInProgress(),
              AuthSessionCheckFailed(kind: kind),
            ],
          );
        }
      });

      blocTest<AuthBloc, AuthBlocState>(
        'drops a second concurrent session check while the first is in '
        'flight (droppable) — no overlapping getSession (#37 review)',
        build: () {
          var calls = 0;
          when(() => mockRepo.getSession()).thenAnswer((_) async {
            calls++;
            await Future<void>.delayed(const Duration(milliseconds: 20));
            return calls == 1 ? testAuthResponse() : null;
          });
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) {
          b
            ..add(const AuthSessionCheckRequested())
            ..add(const AuthSessionCheckRequested());
        },
        wait: const Duration(milliseconds: 60),
        expect: () => [
          const AuthSessionCheckInProgress(),
          isA<AuthAuthenticated>(),
        ],
        verify: (_) => verify(() => mockRepo.getSession()).called(1),
      );
    });

    group('AuthSignInRequested', () {
      blocTest<AuthBloc, AuthBlocState>(
        'emits [loading, authenticated] on success',
        build: () {
          when(
            () => mockRepo.signIn(
              email: any(named: 'email'),
              password: any(named: 'password'),
            ),
          ).thenAnswer((_) async => testAuthResponse());
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(
          const AuthSignInRequested(email: 'a@b.com', password: 'pass'),
        ),
        expect: () => [const AuthLoading(), isA<AuthAuthenticated>()],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'emits the invalid-credentials kind on rejection — no display '
        'strings in the bloc (#37 i18n)',
        build: () {
          when(
            () => mockRepo.signIn(
              email: any(named: 'email'),
              password: any(named: 'password'),
            ),
          ).thenThrow(const AuthInvalidCredentialsException());
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(
          const AuthSignInRequested(email: 'a@b.com', password: 'wrong'),
        ),
        expect: () => [
          const AuthLoading(),
          const AuthFailureInvalidCredentials(),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'emits the network kind on a connectivity failure',
        build: () {
          when(
            () => mockRepo.signIn(
              email: any(named: 'email'),
              password: any(named: 'password'),
            ),
          ).thenThrow(const AuthNetworkException(message: 'timeout'));
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) =>
            b.add(const AuthSignInRequested(email: 'a@b.com', password: 'p')),
        expect: () => [const AuthLoading(), const AuthFailureNetwork()],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'sign-in maps AuthRateLimitedException to AuthFailureRateLimited with '
        'its wait',
        build: () {
          when(
            () => mockRepo.signIn(
              email: any(named: 'email'),
              password: any(named: 'password'),
            ),
          ).thenThrow(
            const AuthRateLimitedException(retryAfter: Duration(seconds: 7)),
          );
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) =>
            b.add(const AuthSignInRequested(email: 'a@b.com', password: 'p')),
        expect: () => [
          const AuthLoading(),
          const AuthFailureRateLimited(Duration(seconds: 7)),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'register maps AuthRateLimitedException to AuthFailureRateLimited',
        build: () {
          when(
            () => mockRepo.signUp(
              email: any(named: 'email'),
              password: any(named: 'password'),
              username: any(named: 'username'),
              firstName: any(named: 'firstName'),
              lastName: any(named: 'lastName'),
            ),
          ).thenThrow(
            const AuthRateLimitedException(retryAfter: Duration(seconds: 7)),
          );
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(
          const AuthRegisterRequested(
            email: 'a@b.com',
            password: 'p',
            username: 'u',
            firstName: 'f',
            lastName: 'l',
          ),
        ),
        expect: () => [
          const AuthLoading(),
          const AuthFailureRateLimited(Duration(seconds: 7)),
        ],
      );

      // No switch over AuthException exists, so a missing clause would compile
      // and quietly fall to the catch-all's server kind. Each handler pins its
      // own mapping (#357).
      blocTest<AuthBloc, AuthBlocState>(
        'emits the local-decode kind, not the network one, when the server '
        'answered and this device could not decode the reply',
        build: () {
          when(
            () => mockRepo.signIn(
              email: any(named: 'email'),
              password: any(named: 'password'),
            ),
          ).thenThrow(const AuthLocalDecodeException(message: 'no isolate'));
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) =>
            b.add(const AuthSignInRequested(email: 'a@b.com', password: 'p')),
        expect: () => [const AuthLoading(), const AuthFailureLocalDecode()],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'emits the session-not-granted kind, not the server one, when the '
        'server accepted the credentials but granted no session (#331)',
        build: () {
          when(
            () => mockRepo.signIn(
              email: any(named: 'email'),
              password: any(named: 'password'),
            ),
          ).thenThrow(const AuthSessionNotGrantedException());
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) =>
            b.add(const AuthSignInRequested(email: 'a@b.com', password: 'p')),
        expect: () => [
          const AuthLoading(),
          const AuthFailureSessionNotGranted(),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'sign-in refused for an unverified email emits '
        'AuthFailureEmailNotVerified',
        build: () {
          when(
            () => mockRepo.signIn(
              email: any(named: 'email'),
              password: any(named: 'password'),
            ),
          ).thenThrow(const AuthEmailNotVerifiedException());
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) =>
            b.add(const AuthSignInRequested(email: 'a@b.com', password: 'p')),
        expect: () => [
          const AuthLoading(),
          const AuthFailureEmailNotVerified(),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'emits the server kind (cause retained) on an unexpected failure',
        build: () {
          when(
            () => mockRepo.signIn(
              email: any(named: 'email'),
              password: any(named: 'password'),
            ),
          ).thenThrow(
            const AuthServerException(message: 'boom', statusCode: 500),
          );
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) =>
            b.add(const AuthSignInRequested(email: 'a@b.com', password: 'p')),
        expect: () => [const AuthLoading(), const AuthFailureServer()],
        verify: (b) => expect(
          (b.state as AuthFailureServer).cause,
          isA<AuthServerException>(),
        ),
      );

      // On web another tab's sign-in reaches this bloc through the
      // repository while this form's request is in flight. The request's
      // own failure must not throw that live session back to the form.
      group('a session that lands while the request is in flight is kept '
          'when it fails as', () {
        for (final (name, error) in <(String, AuthException)>[
          ('superseded', const AuthSupersededException()),
          ('invalid credentials', const AuthInvalidCredentialsException()),
          ('a network failure', const AuthNetworkException(message: 'x')),
        ]) {
          late StreamController<AuthState> repoStates;
          late Completer<AuthResponse> gate;

          blocTest<AuthBloc, AuthBlocState>(
            name,
            build: () {
              repoStates = StreamController<AuthState>();
              addTearDown(repoStates.close);
              gate = Completer<AuthResponse>();
              when(() => mockRepo.watchAuthState())
                  .thenAnswer((_) => repoStates.stream);
              when(
                () => mockRepo.signIn(
                  email: any(named: 'email'),
                  password: any(named: 'password'),
                ),
              ).thenAnswer((_) => gate.future);
              return AuthBloc(authRepository: mockRepo);
            },
            act: (b) async {
              b.add(
                const AuthSignInRequested(email: 'a@b.com', password: 'pass'),
              );
              await pumpEventQueue();
              repoStates.add(
                AuthStateAuthenticated(session: testAuthResponse()),
              );
              await pumpEventQueue();
              gate.completeError(error);
            },
            expect: () => [
              const AuthLoading(),
              AuthAuthenticated(session: testAuthResponse()),
            ],
          );
        }
      });
    });

    group('AuthRegisterRequested', () {
      blocTest<AuthBloc, AuthBlocState>(
        'emits [loading, authenticated] on success',
        build: () {
          when(
            () => mockRepo.signUp(
              email: any(named: 'email'),
              password: any(named: 'password'),
              username: any(named: 'username'),
              firstName: any(named: 'firstName'),
              lastName: any(named: 'lastName'),
            ),
          ).thenAnswer((_) async => testAuthResponse());
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(
          const AuthRegisterRequested(
            email: 'new@b.com',
            password: 'pass',
            username: 'newuser',
          ),
        ),
        expect: () => [const AuthLoading(), isA<AuthAuthenticated>()],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'emits the email-exists kind on duplicate email — the kind implies '
        'the email field, no stringly-typed field name (#37 i18n)',
        build: () {
          when(
            () => mockRepo.signUp(
              email: any(named: 'email'),
              password: any(named: 'password'),
              username: any(named: 'username'),
              firstName: any(named: 'firstName'),
              lastName: any(named: 'lastName'),
            ),
          ).thenThrow(const AuthEmailAlreadyExistsException());
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(
          const AuthRegisterRequested(
            email: 'dup@b.com',
            password: 'p',
            username: 'u',
          ),
        ),
        expect: () => [
          const AuthLoading(),
          const AuthFailureEmailAlreadyExists(),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'emits the registration-disabled kind when the server disables '
        'sign-up',
        build: () {
          when(
            () => mockRepo.signUp(
              email: any(named: 'email'),
              password: any(named: 'password'),
              username: any(named: 'username'),
              firstName: any(named: 'firstName'),
              lastName: any(named: 'lastName'),
            ),
          ).thenThrow(const AuthRegistrationDisabledException());
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(
          const AuthRegisterRequested(
            email: 'a@b.com',
            password: 'p',
            username: 'u',
          ),
        ),
        expect: () => [
          const AuthLoading(),
          const AuthFailureRegistrationDisabled(),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'emits the local-decode kind when the server answered and this device '
        'could not decode the reply',
        build: () {
          when(
            () => mockRepo.signUp(
              email: any(named: 'email'),
              password: any(named: 'password'),
              username: any(named: 'username'),
              firstName: any(named: 'firstName'),
              lastName: any(named: 'lastName'),
            ),
          ).thenThrow(const AuthLocalDecodeException(message: 'no isolate'));
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(
          const AuthRegisterRequested(
            email: 'a@b.com',
            password: 'p',
            username: 'u',
          ),
        ),
        expect: () => [const AuthLoading(), const AuthFailureLocalDecode()],
      );

      // The case #331 was filed for: a server requiring email verification
      // accepts the sign-up and grants no session.
      blocTest<AuthBloc, AuthBlocState>(
        'emits the session-not-granted kind when the server accepted the '
        'registration but granted no session (#331)',
        build: () {
          when(
            () => mockRepo.signUp(
              email: any(named: 'email'),
              password: any(named: 'password'),
              username: any(named: 'username'),
              firstName: any(named: 'firstName'),
              lastName: any(named: 'lastName'),
            ),
          ).thenThrow(const AuthSessionNotGrantedException());
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(
          const AuthRegisterRequested(
            email: 'a@b.com',
            password: 'p',
            username: 'u',
          ),
        ),
        expect: () => [
          const AuthLoading(),
          const AuthFailureSessionNotGranted(),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'emits the network kind on a connectivity failure',
        build: () {
          when(
            () => mockRepo.signUp(
              email: any(named: 'email'),
              password: any(named: 'password'),
              username: any(named: 'username'),
              firstName: any(named: 'firstName'),
              lastName: any(named: 'lastName'),
            ),
          ).thenThrow(const AuthNetworkException(message: 'timeout'));
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(
          const AuthRegisterRequested(
            email: 'a@b.com',
            password: 'p',
            username: 'u',
          ),
        ),
        expect: () => [const AuthLoading(), const AuthFailureNetwork()],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'emits the server kind (cause retained) on an unexpected failure',
        build: () {
          when(
            () => mockRepo.signUp(
              email: any(named: 'email'),
              password: any(named: 'password'),
              username: any(named: 'username'),
              firstName: any(named: 'firstName'),
              lastName: any(named: 'lastName'),
            ),
          ).thenThrow(
            const AuthServerException(message: 'boom', statusCode: 500),
          );
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(
          const AuthRegisterRequested(
            email: 'a@b.com',
            password: 'p',
            username: 'u',
          ),
        ),
        expect: () => [const AuthLoading(), const AuthFailureServer()],
        verify: (b) => expect(
          (b.state as AuthFailureServer).cause,
          isA<AuthServerException>(),
        ),
      );

      // See the same group under AuthSignInRequested.
      group('a session that lands while the request is in flight is kept '
          'when it fails as', () {
        for (final (name, error) in <(String, AuthException)>[
          ('superseded', const AuthSupersededException()),
          ('an existing email', const AuthEmailAlreadyExistsException()),
          ('a network failure', const AuthNetworkException(message: 'x')),
        ]) {
          late StreamController<AuthState> repoStates;
          late Completer<AuthResponse> gate;

          blocTest<AuthBloc, AuthBlocState>(
            name,
            build: () {
              repoStates = StreamController<AuthState>();
              addTearDown(repoStates.close);
              gate = Completer<AuthResponse>();
              when(() => mockRepo.watchAuthState())
                  .thenAnswer((_) => repoStates.stream);
              when(
                () => mockRepo.signUp(
                  email: any(named: 'email'),
                  password: any(named: 'password'),
                  username: any(named: 'username'),
                  firstName: any(named: 'firstName'),
                  lastName: any(named: 'lastName'),
                ),
              ).thenAnswer((_) => gate.future);
              return AuthBloc(authRepository: mockRepo);
            },
            act: (b) async {
              b.add(
                const AuthRegisterRequested(
                  email: 'new@b.com',
                  password: 'pass',
                  username: 'newuser',
                ),
              );
              await pumpEventQueue();
              repoStates.add(
                AuthStateAuthenticated(session: testAuthResponse()),
              );
              await pumpEventQueue();
              gate.completeError(error);
            },
            expect: () => [
              const AuthLoading(),
              AuthAuthenticated(session: testAuthResponse()),
            ],
          );
        }
      });
    });

    group('AuthSignOutRequested', () {
      blocTest<AuthBloc, AuthBlocState>(
        'emits [loading, unauthenticated]',
        build: () {
          when(() => mockRepo.signOut()).thenAnswer((_) async {});
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(const AuthSignOutRequested()),
        expect: () => [
          const AuthLoading(),
          const AuthUnauthenticated(cause: SignOutCause.user),
        ],
        verify: (_) => verify(() => mockRepo.signOut()).called(1),
      );

      blocTest<AuthBloc, AuthBlocState>(
        'still emits [loading, unauthenticated] on '
        'AuthSignOutPersistenceException — the repo has already '
        'transitioned to unauthenticated per contract; the error is '
        'surfaced via addError, not swallowed (#37)',
        build: () {
          when(() => mockRepo.signOut()).thenThrow(
            const AuthSignOutPersistenceException(
              cause: 'secure storage clear failed',
            ),
          );
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(const AuthSignOutRequested()),
        expect: () => [
          const AuthLoading(),
          const AuthUnauthenticated(cause: SignOutCause.user),
        ],
        errors: () => [isA<AuthSignOutPersistenceException>()],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'a non-AuthException from signOut still flips to unauthenticated — '
        'sign-out is intent-to-leave, so the gate must flip regardless; '
        'the error is surfaced via addError (#37 review)',
        build: () {
          when(() => mockRepo.signOut())
              .thenThrow(StateError('unexpected in signOut path'));
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(const AuthSignOutRequested()),
        expect: () => [
          const AuthLoading(),
          const AuthUnauthenticated(cause: SignOutCause.user),
        ],
        errors: () => [isA<StateError>()],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'no resurrection: a failed persisted clear followed by the '
        "repository's (fixed-contract) unauthenticated mirror emission "
        'lands and STAYS on unauthenticated — never authenticated '
        '(#37 review regression)',
        build: () {
          final repoStates = Stream<AuthState>.fromIterable(const [
            AuthStateUnauthenticated(),
          ]);
          when(() => mockRepo.watchAuthState()).thenAnswer((_) => repoStates);
          when(() => mockRepo.signOut()).thenThrow(
            const AuthSignOutPersistenceException(
              cause: 'secure storage clear failed',
            ),
          );
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) async {
          b.add(const AuthSignOutRequested());
          // Let the sign-out handler and the mirrored repo emission both
          // settle, in whichever order they interleave.
          await Future<void>.delayed(Duration.zero);
        },
        expect: () => isNot(contains(isA<AuthAuthenticated>())),
        errors: () => [isA<AuthSignOutPersistenceException>()],
        verify: (b) => expect(
          b.state,
          const AuthUnauthenticated(cause: SignOutCause.user),
        ),
      );

      // ── #280: the terminal emit must not clobber a live session ─────
      //
      // `_onSignIn` and `_onSessionEnd` are separate droppable handlers, so
      // they interleave freely. Both repositories publish unauthenticated
      // BEFORE signOut() resolves, so the gate shows the sign-in form
      // while the sign-out is still in flight — on web, for as long as the
      // revocation POST takes (up to the 10s receiveTimeout). A sign-in
      // completing inside that window used to be undone by the sign-out's
      // unconditional terminal emit.

      blocTest<AuthBloc, AuthBlocState>(
        'a sign-in that completes while the sign-out is in flight is NOT '
        'clobbered by the terminal emit (#280)',
        build: () {
          final signOutGate = Completer<void>();
          when(() => mockRepo.signOut()).thenAnswer((_) => signOutGate.future);
          when(
            () => mockRepo.signIn(
              email: any(named: 'email'),
              password: any(named: 'password'),
            ),
          ).thenAnswer((_) async => testAuthResponse());
          // Handed to `act` through the closure below.
          _endGate = signOutGate;
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) async {
          b.add(const AuthSignOutRequested());
          await Future<void>.delayed(Duration.zero);
          // The user is looking at the sign-in form now, because both
          // repositories publish unauthenticated before signOut() resolves.
          b.add(
            const AuthSignInRequested(
              email: 'u1@example.com',
              password: 'securepassword',
            ),
          );
          await Future<void>.delayed(Duration.zero);
          // Only now does the revocation POST come back.
          _endGate!.complete();
          await Future<void>.delayed(Duration.zero);
        },
        verify: (b) => expect(b.state, isA<AuthAuthenticated>()),
      );

      blocTest<AuthBloc, AuthBlocState>(
        'the guard is narrow: with no sign-in in the window the sign-out '
        'still lands on unauthenticated (#280)',
        build: () {
          final signOutGate = Completer<void>();
          when(() => mockRepo.signOut()).thenAnswer((_) => signOutGate.future);
          _endGate = signOutGate;
          return AuthBloc(authRepository: mockRepo);
        },
        seed: () => AuthAuthenticated(session: testAuthResponse()),
        act: (b) async {
          b.add(const AuthSignOutRequested());
          await Future<void>.delayed(Duration.zero);
          _endGate!.complete();
          await Future<void>.delayed(Duration.zero);
        },
        expect: () => [
          const AuthLoading(),
          const AuthUnauthenticated(cause: SignOutCause.user),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'a failed sign-in in the window does not block the sign-out from '
        'landing (#280)',
        build: () {
          final signOutGate = Completer<void>();
          when(() => mockRepo.signOut()).thenAnswer((_) => signOutGate.future);
          when(
            () => mockRepo.signIn(
              email: any(named: 'email'),
              password: any(named: 'password'),
            ),
          ).thenThrow(const AuthInvalidCredentialsException());
          _endGate = signOutGate;
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) async {
          b.add(const AuthSignOutRequested());
          await Future<void>.delayed(Duration.zero);
          b.add(
            const AuthSignInRequested(email: 'u1@example.com', password: 'x'),
          );
          await Future<void>.delayed(Duration.zero);
          _endGate!.complete();
          await Future<void>.delayed(Duration.zero);
        },
        verify: (b) => expect(
          b.state,
          const AuthUnauthenticated(cause: SignOutCause.user),
        ),
      );
    });

    // The shell's recovery from a session whose services could not be started
    // (#541). On web it ends the session in this tab alone, and the form says
    // why; on native the session ends everywhere, with no more said than a
    // sign-out says.
    group('AuthSessionStartFailed', () {
      late StreamController<AuthState> repoStates;
      // Not `blocTest`'s `errors:`, which would let a handler stranded on
      // AuthLoading pass: see `recordBlocErrors`.
      late List<Object> reported;

      setUp(() {
        reported = recordBlocErrors();
        repoStates = StreamController<AuthState>.broadcast();
        addTearDown(repoStates.close);
        when(() => mockRepo.watchAuthState())
            .thenAnswer((_) => repoStates.stream);
      });

      /// Ends as the web repository does: unauthenticated before the first
      /// await, and [scope] once [gate], if any, opens.
      void stubEnd(SessionEndScope scope, {Future<void>? gate}) =>
          when(() => mockRepo.endSessionHere()).thenAnswer((_) async {
            repoStates.add(const AuthStateUnauthenticated());
            if (gate != null) await gate;
            return scope;
          });

      AuthBloc build() => AuthBloc(authRepository: mockRepo);

      AuthBlocState signedIn() =>
          AuthAuthenticated(session: testAuthResponse());

      // Pins the cause itself, not whatever the default is.
      // ignore: avoid_redundant_argument_values
      const lost = AuthUnauthenticated(cause: SignOutCause.sessionLost);

      blocTest<AuthBloc, AuthBlocState>(
        'a session that fails to start ends here: unauthenticated, then the '
        'reason',
        build: () {
          stubEnd(SessionEndScope.here);
          return build();
        },
        seed: signedIn,
        act: (b) => b.add(const AuthSessionStartFailed()),
        expect: () => const [
          AuthLoading(),
          lost,
          AuthFailureSessionNotStarted(),
        ],
        verify: (_) {
          verify(() => mockRepo.endSessionHere()).called(1);
          verifyNever(() => mockRepo.signOut());
        },
      );

      // The mirror and the handler land in either order, and the states are
      // the same.
      blocTest<AuthBloc, AuthBlocState>(
        "the repository's unauthenticated arriving before the end resolves "
        'changes nothing that is seen',
        build: () {
          final gate = _endGate = Completer<void>();
          stubEnd(SessionEndScope.here, gate: gate.future);
          return build();
        },
        seed: signedIn,
        act: (b) async {
          b.add(const AuthSessionStartFailed());
          await pumpEventQueue();
          expect(b.state, lost, reason: 'the mirror landed first');
          _endGate!.complete();
        },
        expect: () => const [
          AuthLoading(),
          lost,
          AuthFailureSessionNotStarted(),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'one that ended everywhere gives no reason',
        build: () {
          stubEnd(SessionEndScope.everywhere);
          return build();
        },
        seed: signedIn,
        act: (b) => b.add(const AuthSessionStartFailed()),
        expect: () => const [AuthLoading(), lost],
        verify: (_) => verifyNever(() => mockRepo.signOut()),
      );

      blocTest<AuthBloc, AuthBlocState>(
        'one whose end throws still lands unauthenticated',
        build: () {
          when(() => mockRepo.endSessionHere()).thenAnswer((_) async {
            repoStates.add(const AuthStateUnauthenticated());
            throw const AuthSignOutPersistenceException(
              cause: 'secure storage clear failed',
            );
          });
          return build();
        },
        seed: signedIn,
        act: (b) => b.add(const AuthSessionStartFailed()),
        expect: () => const [AuthLoading(), lost],
        verify: (_) =>
            expect(reported, [isA<AuthSignOutPersistenceException>()]),
      );

      blocTest<AuthBloc, AuthBlocState>(
        'a sign-in that lands meanwhile is kept, with no reason over it',
        build: () {
          final gate = _endGate = Completer<void>();
          stubEnd(SessionEndScope.here, gate: gate.future);
          return build();
        },
        seed: signedIn,
        act: (b) async {
          b.add(const AuthSessionStartFailed());
          await pumpEventQueue();
          // Another tab's sign-in, which the repository reports.
          repoStates.add(AuthStateAuthenticated(session: testAuthResponse()));
          await pumpEventQueue();
          _endGate!.complete();
        },
        expect: () => [const AuthLoading(), lost, signedIn()],
      );

      // A session read while signed out says it again: the web page regaining
      // focus, or another tab clearing the cookie.
      blocTest<AuthBloc, AuthBlocState>(
        'a repository unauthenticated afterwards keeps the reason',
        build: () {
          stubEnd(SessionEndScope.here);
          return build();
        },
        seed: signedIn,
        act: (b) async {
          b.add(const AuthSessionStartFailed());
          await pumpEventQueue();
          repoStates.add(const AuthStateUnauthenticated());
        },
        expect: () => const [
          AuthLoading(),
          lost,
          AuthFailureSessionNotStarted(),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'a session another tab signs in afterwards replaces the reason',
        build: () {
          stubEnd(SessionEndScope.here);
          return build();
        },
        seed: signedIn,
        act: (b) async {
          b.add(const AuthSessionStartFailed());
          await pumpEventQueue();
          repoStates.add(AuthStateAuthenticated(session: testAuthResponse()));
        },
        expect: () => [
          const AuthLoading(),
          lost,
          const AuthFailureSessionNotStarted(),
          signedIn(),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'a sign-out while it is ending is dropped',
        build: () {
          final gate = _endGate = Completer<void>();
          stubEnd(SessionEndScope.here, gate: gate.future);
          when(() => mockRepo.signOut()).thenAnswer((_) async {});
          return build();
        },
        seed: signedIn,
        act: (b) async {
          b.add(const AuthSessionStartFailed());
          await pumpEventQueue();
          b.add(const AuthSignOutRequested());
          await pumpEventQueue();
          _endGate!.complete();
        },
        expect: () => const [
          AuthLoading(),
          lost,
          AuthFailureSessionNotStarted(),
        ],
        verify: (_) => verifyNever(() => mockRepo.signOut()),
      );

      blocTest<AuthBloc, AuthBlocState>(
        'and one that fails to start during a sign-out is dropped',
        build: () {
          final gate = _endGate = Completer<void>();
          stubEnd(SessionEndScope.here);
          when(() => mockRepo.signOut()).thenAnswer((_) {
            repoStates.add(const AuthStateUnauthenticated());
            return gate.future;
          });
          return build();
        },
        seed: signedIn,
        act: (b) async {
          b.add(const AuthSignOutRequested());
          await pumpEventQueue();
          b.add(const AuthSessionStartFailed());
          await pumpEventQueue();
          _endGate!.complete();
        },
        expect: () => const [
          AuthLoading(),
          AuthUnauthenticated(cause: SignOutCause.user),
        ],
        verify: (_) => verifyNever(() => mockRepo.endSessionHere()),
      );

      // Droppable only while one runs: the end is over once it has landed.
      blocTest<AuthBloc, AuthBlocState>(
        'a session that fails to start again, after a sign-in, says so again',
        build: () {
          stubEnd(SessionEndScope.here);
          return build();
        },
        seed: signedIn,
        act: (b) async {
          b.add(const AuthSessionStartFailed());
          await pumpEventQueue();
          repoStates.add(AuthStateAuthenticated(session: testAuthResponse()));
          await pumpEventQueue();
          b.add(const AuthSessionStartFailed());
        },
        expect: () => [
          const AuthLoading(),
          lost,
          const AuthFailureSessionNotStarted(),
          signedIn(),
          const AuthLoading(),
          lost,
          const AuthFailureSessionNotStarted(),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'the reason is retired like any other failure',
        build: build,
        seed: () => const AuthFailureSessionNotStarted(),
        act: (b) => b.add(const AuthFailureCleared()),
        expect: () => const [lost],
      );
    });

    // #142: the shell keeps the unsent-changes notice for a session the user
    // didn't end, so unauthenticated says which kind this was.
    group('sign-out cause', () {
      blocTest<AuthBloc, AuthBlocState>(
        'a sign-out the user asked for lands with cause user',
        build: () {
          when(() => mockRepo.signOut()).thenAnswer((_) async {});
          return AuthBloc(authRepository: mockRepo);
        },
        seed: () => AuthAuthenticated(session: testAuthResponse()),
        act: (b) => b.add(const AuthSignOutRequested()),
        expect: () => [
          const AuthLoading(),
          const AuthUnauthenticated(cause: SignOutCause.user),
        ],
      );

      // Both repositories publish unauthenticated BEFORE signOut() resolves
      // (#280), so the mirror reaches the bloc while the sign-out is still
      // in flight. Labelled a loss, it would reach the shell first.
      blocTest<AuthBloc, AuthBlocState>(
        "the repository's mirror during a sign-out carries the sign-out's "
        'cause, never sessionLost',
        build: () {
          final repoStates = StreamController<AuthState>();
          addTearDown(repoStates.close);
          when(() => mockRepo.watchAuthState())
              .thenAnswer((_) => repoStates.stream);
          final signOutGate = Completer<void>();
          when(() => mockRepo.signOut()).thenAnswer((_) {
            repoStates.add(const AuthStateUnauthenticated());
            return signOutGate.future;
          });
          _endGate = signOutGate;
          return AuthBloc(authRepository: mockRepo);
        },
        seed: () => AuthAuthenticated(session: testAuthResponse()),
        act: (b) async {
          b.add(const AuthSignOutRequested());
          await Future<void>.delayed(Duration.zero);
          _endGate!.complete();
          await Future<void>.delayed(Duration.zero);
        },
        expect: () => [
          const AuthLoading(),
          const AuthUnauthenticated(cause: SignOutCause.user),
        ],
      );

      // A revalidation can still be waiting on the server when the user
      // signs out. The repository answers it null once the sign-out has
      // started, and that null is the sign-out's doing, not the server's.
      blocTest<AuthBloc, AuthBlocState>(
        'a revalidation that comes back during a sign-out leaves the cause '
        'to the sign-out',
        build: () {
          final session = Completer<AuthResponse?>();
          when(() => mockRepo.getSession()).thenAnswer((_) => session.future);
          final signOutGate = Completer<void>();
          when(() => mockRepo.signOut()).thenAnswer((_) {
            session.complete(null);
            return signOutGate.future;
          });
          _endGate = signOutGate;
          return AuthBloc(authRepository: mockRepo, revalidationInterval: null);
        },
        seed: () => AuthAuthenticated(
          session: testAuthResponse(),
          verification: SessionVerification.unverifiedOffline,
        ),
        act: (b) async {
          b.add(const AuthSessionRevalidationRequested());
          await Future<void>.delayed(Duration.zero);
          b.add(const AuthSignOutRequested());
          await Future<void>.delayed(Duration.zero);
          _endGate!.complete();
          await Future<void>.delayed(Duration.zero);
        },
        expect: () => [
          const AuthLoading(),
          const AuthUnauthenticated(cause: SignOutCause.user),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        "outside a sign-out, the repository's unauthenticated is a lost "
        'session — an interceptor or drain 401',
        build: () {
          when(
            () => mockRepo.watchAuthState(),
          ).thenAnswer((_) => Stream.value(const AuthStateUnauthenticated()));
          return AuthBloc(authRepository: mockRepo);
        },
        seed: () => AuthAuthenticated(session: testAuthResponse()),
        expect: () => [
          // Pins the cause itself, not whatever the default is.
          // ignore: avoid_redundant_argument_values
          const AuthUnauthenticated(cause: SignOutCause.sessionLost),
        ],
      );

      // A sign-out the bloc didn't run can overtake a sign-in (#146). The
      // repository publishes it, so the mirror has usually said why by the
      // time the sign-in hears; the sign-in mustn't say it again differently.
      blocTest<AuthBloc, AuthBlocState>(
        "a sign-in overtaken after the mirror's unauthenticated adds no "
        'second one',
        build: () {
          final repoStates = StreamController<AuthState>();
          addTearDown(repoStates.close);
          when(() => mockRepo.watchAuthState())
              .thenAnswer((_) => repoStates.stream);
          when(
            () => mockRepo.signIn(
              email: any(named: 'email'),
              password: any(named: 'password'),
            ),
          ).thenAnswer((_) async {
            repoStates.add(const AuthStateUnauthenticated());
            await Future<void>.delayed(Duration.zero);
            throw const AuthSupersededException();
          });
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(
          const AuthSignInRequested(email: 'u1@example.com', password: 'x'),
        ),
        expect: () => [
          const AuthLoading(),
          // Pins the cause itself, not whatever the default is.
          // ignore: avoid_redundant_argument_values
          const AuthUnauthenticated(cause: SignOutCause.sessionLost),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'a sign-in overtaken by a sign-out the bloc never ran is a lost '
        'session',
        build: () {
          when(
            () => mockRepo.signIn(
              email: any(named: 'email'),
              password: any(named: 'password'),
            ),
          ).thenThrow(const AuthSupersededException());
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(
          const AuthSignInRequested(email: 'u1@example.com', password: 'x'),
        ),
        expect: () => [
          const AuthLoading(),
          // Pins the cause itself, not whatever the default is.
          // ignore: avoid_redundant_argument_values
          const AuthUnauthenticated(cause: SignOutCause.sessionLost),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'and the same for a registration it overtakes',
        build: () {
          when(
            () => mockRepo.signUp(
              email: any(named: 'email'),
              password: any(named: 'password'),
              username: any(named: 'username'),
            ),
          ).thenThrow(const AuthSupersededException());
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(
          const AuthRegisterRequested(
            email: 'u1@example.com',
            password: 'x',
            username: 'u',
          ),
        ),
        expect: () => [
          const AuthLoading(),
          // Pins the cause itself, not whatever the default is.
          // ignore: avoid_redundant_argument_values
          const AuthUnauthenticated(cause: SignOutCause.sessionLost),
        ],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'a stored session the server rejects at startup is a lost session',
        build: () {
          when(() => mockRepo.getSession()).thenAnswer((_) async => null);
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) => b.add(const AuthSessionCheckRequested()),
        expect: () => [
          const AuthSessionCheckInProgress(),
          // Pins the cause itself, not whatever the default is.
          // ignore: avoid_redundant_argument_values
          const AuthUnauthenticated(cause: SignOutCause.sessionLost),
        ],
      );

      test('the two causes are different states', () {
        expect(
          const AuthUnauthenticated(cause: SignOutCause.user),
          // Pins the cause itself, not whatever the default is.
          // ignore: avoid_redundant_argument_values
          isNot(const AuthUnauthenticated(cause: SignOutCause.sessionLost)),
        );
      });
    });

    group('repository state mirroring', () {
      blocTest<AuthBloc, AuthBlocState>(
        'reflects unauthenticated from repo stream',
        build: () {
          when(
            () => mockRepo.watchAuthState(),
          ).thenAnswer((_) => Stream.value(const AuthStateUnauthenticated()));
          return AuthBloc(authRepository: mockRepo);
        },
        expect: () => [const AuthUnauthenticated()],
      );

      blocTest<AuthBloc, AuthBlocState>(
        'does not clobber an in-flight session check — a stray repo '
        'Unauthenticated during the check is ignored; the check owns the '
        'terminal emit (#37 review, indeterminate-never-shows-form)',
        build: () {
          when(() => mockRepo.getSession()).thenAnswer((_) async {
            // While the check is in flight, the repo mirrors an
            // Unauthenticated (e.g. an interceptor 401 on another request).
            await Future<void>.delayed(const Duration(milliseconds: 10));
            throw const AuthNetworkException(message: 'offline');
          });
          return AuthBloc(authRepository: mockRepo);
        },
        act: (b) {
          b
            ..add(const AuthSessionCheckRequested())
            ..add(const AuthRepositoryStateChanged(AuthStateUnauthenticated()));
        },
        wait: const Duration(milliseconds: 30),
        expect: () => [
          const AuthSessionCheckInProgress(),
          const AuthSessionCheckFailed(
            kind: SessionCheckFailureKind.unreachable,
          ),
        ],
      );

      // A failure state already means "signed out, with a reason" (#1033).
      // The web repository publishes unauthenticated on every session
      // re-read while signed out, so the mirror must not erase the reason.
      group('a failure banner', () {
        late StreamController<AuthState> repoStates;

        setUp(() {
          repoStates = StreamController<AuthState>();
          addTearDown(repoStates.close);
          when(() => mockRepo.watchAuthState())
              .thenAnswer((_) => repoStates.stream);
        });

        blocTest<AuthBloc, AuthBlocState>(
          'a provider-return failure at startup survives the first '
          'repository unauthenticated',
          build: () {
            when(() => mockRepo.getSession()).thenAnswer((_) async => null);
            when(() => mockRepo.takeProviderSignInReturn()).thenReturn(
              const AuthProviderSignInException(
                ProviderSignInFailureReason.accountNotLinked,
              ),
            );
            return AuthBloc(authRepository: mockRepo);
          },
          act: (b) async {
            b.add(const AuthSessionCheckRequested());
            await pumpEventQueue();
            repoStates.add(const AuthStateUnauthenticated());
          },
          expect: () => [
            const AuthSessionCheckInProgress(),
            const AuthFailureProviderSignIn(
              ProviderSignInFailureReason.accountNotLinked,
            ),
          ],
        );

        // The startup race: the session read itself publishes
        // unauthenticated before it returns, so the repository's word can
        // land either during the check (the in-progress guard) or after the
        // provider failure (the failure-state guard).
        blocTest<AuthBloc, AuthBlocState>(
          'a provider-return failure at startup survives an unauthenticated '
          'the session read publishes itself',
          build: () {
            when(() => mockRepo.getSession()).thenAnswer((_) async {
              repoStates.add(const AuthStateUnauthenticated());
              return null;
            });
            when(() => mockRepo.takeProviderSignInReturn()).thenReturn(
              const AuthProviderSignInException(
                ProviderSignInFailureReason.accountNotLinked,
              ),
            );
            return AuthBloc(authRepository: mockRepo);
          },
          act: (b) async {
            b.add(const AuthSessionCheckRequested());
            await pumpEventQueue();
          },
          expect: () => [
            const AuthSessionCheckInProgress(),
            const AuthFailureProviderSignIn(
              ProviderSignInFailureReason.accountNotLinked,
            ),
          ],
        );

        blocTest<AuthBloc, AuthBlocState>(
          'a password failure survives a later repository unauthenticated '
          '(focus re-read)',
          build: () => AuthBloc(authRepository: mockRepo),
          seed: () => const AuthFailureInvalidCredentials(),
          act: (b) async {
            repoStates.add(const AuthStateUnauthenticated());
            await pumpEventQueue();
          },
          expect: () => const <AuthBlocState>[],
        );

        blocTest<AuthBloc, AuthBlocState>(
          'a session-check failure is still replaced by a repository '
          'unauthenticated',
          build: () => AuthBloc(authRepository: mockRepo),
          seed: () => const AuthSessionCheckFailed(
            kind: SessionCheckFailureKind.unreachable,
          ),
          act: (b) async {
            repoStates.add(const AuthStateUnauthenticated());
            await pumpEventQueue();
          },
          expect: () => [
            // Pins the cause itself, not whatever the default is.
            // ignore: avoid_redundant_argument_values
            const AuthUnauthenticated(cause: SignOutCause.sessionLost),
          ],
        );

        // On web the page regaining focus re-reads the session after a check
        // that failed (#552), so the check's answer can come through here.
        blocTest<AuthBloc, AuthBlocState>(
          'a provider-return failure at startup outlives a check that failed, '
          'for the repository unauthenticated that answers it',
          build: () {
            when(() => mockRepo.getSession())
                .thenThrow(const AuthNetworkException(message: 'offline'));
            when(() => mockRepo.restoreCachedSession())
                .thenAnswer((_) async => null);
            when(() => mockRepo.takeProviderSignInReturn()).thenReturn(
              const AuthProviderSignInException(
                ProviderSignInFailureReason.accountNotLinked,
              ),
            );
            return AuthBloc(authRepository: mockRepo);
          },
          act: (b) async {
            b.add(const AuthSessionCheckRequested());
            await pumpEventQueue();
            repoStates.add(const AuthStateUnauthenticated());
          },
          expect: () => [
            const AuthSessionCheckInProgress(),
            const AuthSessionCheckFailed(
              kind: SessionCheckFailureKind.unreachable,
            ),
            const AuthFailureProviderSignIn(
              ProviderSignInFailureReason.accountNotLinked,
            ),
          ],
        );

        blocTest<AuthBloc, AuthBlocState>(
          'a check that failed is answered by the session the repository '
          'finds later (#552)',
          build: () {
            when(() => mockRepo.getSession())
                .thenThrow(const AuthNetworkException(message: 'offline'));
            when(() => mockRepo.restoreCachedSession())
                .thenAnswer((_) async => null);
            return AuthBloc(authRepository: mockRepo);
          },
          act: (b) async {
            b.add(const AuthSessionCheckRequested());
            await pumpEventQueue();
            repoStates.add(AuthStateAuthenticated(session: testAuthResponse()));
          },
          expect: () => [
            const AuthSessionCheckInProgress(),
            const AuthSessionCheckFailed(
              kind: SessionCheckFailureKind.unreachable,
            ),
            AuthAuthenticated(session: testAuthResponse()),
          ],
        );

        blocTest<AuthBloc, AuthBlocState>(
          'sign-out from a failure state still flips it',
          build: () {
            when(() => mockRepo.signOut()).thenAnswer((_) async {});
            return AuthBloc(authRepository: mockRepo);
          },
          seed: () => const AuthFailureInvalidCredentials(),
          act: (b) => b.add(const AuthSignOutRequested()),
          expect: () => [
            const AuthLoading(),
            const AuthUnauthenticated(cause: SignOutCause.user),
          ],
        );
      });
    });
  });
}
