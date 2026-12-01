import 'dart:async';

import 'package:auth/src/sign_in_methods/sign_in_method_rows.dart';
import 'package:auth/src/sign_in_methods/sign_in_methods_bloc.dart';
import 'package:auth/src/sign_in_methods/sign_in_methods_event.dart';
import 'package:auth/src/sign_in_methods/sign_in_methods_state.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';

import '../support/auth_test_fixtures.dart';

OidcStrategy _strategy(String id, [String? name]) => OidcStrategy(
  providerId: id,
  displayName: name ?? id,
  discoveryUrl: 'https://example.test/$id/.well-known',
  authorizationEndpoint: '/auth/$id',
  appSignInEndpoint: '/app/$id',
  appTokenEndpoint: '/token/$id',
);

SignInMethod _method(String id, String providerId) =>
    SignInMethod(id: id, providerId: providerId);

final SignInMethod _password = _method('pw', SignInMethod.passwordProviderId);
final SignInMethod _authentik = _method('row-a', 'authentik');
final List<OidcStrategy> _strategies = [
  _strategy('authentik', 'Authentik'),
  _strategy('google', 'Google'),
];

void main() {
  late MockAuthRepository repo;
  final asked = <int>[];

  setUpAll(() => registerFallbackValue(_strategies.first));

  setUp(() {
    asked.clear();
    repo = MockAuthRepository();
    when(() => repo.providerLinkSupported).thenReturn(true);
    when(() => repo.takeProviderLinkReturn()).thenReturn(null);
    when(() => repo.listSignInMethods()).thenAnswer((_) async => [_password]);
  });

  SignInMethodsBloc build({
    bool passwordSignInOffered = true,
    Future<bool> Function()? confirmSession,
  }) => SignInMethodsBloc(
    repository: repo,
    strategies: _strategies,
    passwordSignInOffered: passwordSignInOffered,
    returnPath: '/settings/sign-in-methods',
    confirmSession: confirmSession,
  );

  /// A `confirmSession` that gives [answers] in turn, and records each ask
  /// in [asked].
  Future<bool> Function() answering(List<bool> answers) {
    var i = 0;
    return () async {
      asked.add(i);
      return answers[i++];
    };
  }

  SignInMethodsState loaded(
    List<SignInMethod> methods, {
    SignInMethodsOutcome? outcome,
    String? unlinkingId,
    String? linkingProviderId,
    bool passwordSignInOffered = true,
  }) {
    final d = describeSignInMethods(
      methods,
      _strategies,
      passwordSignInOffered: passwordSignInOffered,
    );
    return SignInMethodsState(
      status: SignInMethodsStatus.loaded,
      linkSupported: true,
      rows: d.rows,
      linkable: d.linkable,
      outcome: outcome,
      unlinkingId: unlinkingId,
      linkingProviderId: linkingProviderId,
    );
  }

  const loading = SignInMethodsState(
    status: SignInMethodsStatus.loading,
    linkSupported: true,
  );

  group('SignInMethodsBloc', () {
    blocTest<SignInMethodsBloc, SignInMethodsState>(
      'loads the methods',
      build: build,
      act: (b) => b.add(const SignInMethodsRequested()),
      // A bloc's first emit is not deduped, so loading shows once.
      expect: () => [
        loading,
        loaded([_password]),
      ],
    );

    blocTest<SignInMethodsBloc, SignInMethodsState>(
      'a password the server no longer offers is no way in',
      setUp: () => when(
        () => repo.listSignInMethods(),
      ).thenAnswer((_) async => [_password, _authentik]),
      build: () => build(passwordSignInOffered: false),
      act: (b) => b.add(const SignInMethodsRequested()),
      skip: 1,
      expect: () => [
        loaded([_password, _authentik], passwordSignInOffered: false),
      ],
      verify: (b) => expect(b.state.rows[1].unlinkIsLastWayIn, isTrue),
    );

    blocTest<SignInMethodsBloc, SignInMethodsState>(
      'reads linkSupported from the repository',
      setUp: () => when(() => repo.providerLinkSupported).thenReturn(false),
      build: build,
      verify: (b) => expect(b.state.linkSupported, isFalse),
    );

    blocTest<SignInMethodsBloc, SignInMethodsState>(
      'the startup link return becomes SignInMethodLinked',
      setUp: () => when(() => repo.takeProviderLinkReturn()).thenReturn(
        const ProviderLinkSucceeded('authentik'),
      ),
      build: build,
      act: (b) => b.add(const SignInMethodsRequested()),
      expect: () => [
        loading.copyWith(outcome: () => const SignInMethodLinked('authentik')),
        loaded([_password], outcome: const SignInMethodLinked('authentik')),
      ],
    );

    blocTest<SignInMethodsBloc, SignInMethodsState>(
      'a failed startup link return becomes SignInMethodLinkFailed',
      setUp: () => when(() => repo.takeProviderLinkReturn()).thenReturn(
        const ProviderLinkFailed(
          'authentik',
          AuthProviderLinkException(ProviderLinkFailureReason.accessDenied),
        ),
      ),
      build: build,
      act: (b) => b.add(const SignInMethodsRequested()),
      skip: 1,
      expect: () => [
        loaded(
          [_password],
          outcome: const SignInMethodLinkFailed(
            'authentik',
            ProviderLinkFailureReason.accessDenied,
          ),
        ),
      ],
    );

    blocTest<SignInMethodsBloc, SignInMethodsState>(
      'takes the link return on the first request only',
      build: build,
      act: (b) async {
        b.add(const SignInMethodsRequested());
        await b.stream.firstWhere(
          (s) => s.status == SignInMethodsStatus.loaded,
        );
        b.add(const SignInMethodsRequested());
      },
      verify: (_) => verify(() => repo.takeProviderLinkReturn()).called(1),
    );

    blocTest<SignInMethodsBloc, SignInMethodsState>(
      'a failed load is loadFailed, and a request retries it',
      setUp: () {
        var calls = 0;
        when(() => repo.listSignInMethods()).thenAnswer((_) async {
          if (calls++ == 0) {
            throw const AuthNetworkException(message: 'offline');
          }
          return [_password];
        });
      },
      build: build,
      act: (b) async {
        b.add(const SignInMethodsRequested());
        await b.stream.firstWhere(
          (s) => s.status == SignInMethodsStatus.loadFailed,
        );
        b.add(const SignInMethodsRequested());
      },
      expect: () => [
        loading,
        loading.copyWith(status: SignInMethodsStatus.loadFailed),
        loading,
        loaded([_password]),
      ],
    );

    blocTest<SignInMethodsBloc, SignInMethodsState>(
      'a request added while a read is out is dropped',
      setUp: () {
        final gate = Completer<List<SignInMethod>>();
        when(() => repo.listSignInMethods()).thenAnswer((_) => gate.future);
        addTearDown(() {
          if (!gate.isCompleted) gate.complete([_password]);
        });
      },
      build: build,
      act: (b) async {
        b
          ..add(const SignInMethodsRequested())
          ..add(const SignInMethodsRequested());
        await Future<void>.delayed(Duration.zero);
      },
      expect: () => [loading],
      verify: (_) => verify(() => repo.listSignInMethods()).called(1),
    );

    group('link', () {
      blocTest<SignInMethodsBloc, SignInMethodsState>(
        'sets and clears linkingProviderId, with no outcome when the page '
        'stayed',
        setUp: () => when(
          () => repo.linkProvider(any(), returnPath: any(named: 'returnPath')),
        ).thenAnswer((_) async {}),
        build: build,
        seed: () => loaded([_password]),
        act: (b) => b.add(SignInMethodLinkRequested(_strategies.first)),
        expect: () => [
          loaded([_password], linkingProviderId: 'authentik'),
          loaded([_password]),
        ],
        verify: (_) => verify(
          () => repo.linkProvider(
            _strategies.first,
            returnPath: '/settings/sign-in-methods',
          ),
        ).called(1),
      );

      blocTest<SignInMethodsBloc, SignInMethodsState>(
        'a second link while one is out is dropped',
        setUp: () {
          final gate = Completer<void>();
          when(
            () =>
                repo.linkProvider(any(), returnPath: any(named: 'returnPath')),
          ).thenAnswer((_) => gate.future);
          addTearDown(() {
            if (!gate.isCompleted) gate.complete();
          });
        },
        build: build,
        seed: () => loaded([_password]),
        act: (b) async {
          b
            ..add(SignInMethodLinkRequested(_strategies[0]))
            ..add(SignInMethodLinkRequested(_strategies[1]));
          await Future<void>.delayed(Duration.zero);
        },
        expect: () => [
          loaded([_password], linkingProviderId: 'authentik'),
        ],
        verify: (_) => verify(
          () => repo.linkProvider(any(), returnPath: any(named: 'returnPath')),
        ).called(1),
      );

      for (final (name, error, expected)
          in <(String, Exception, SignInMethodLinkFailed)>[
            (
              'the 403 becomes needsRecentSignIn',
              const AuthProviderLinkException(
                ProviderLinkFailureReason.needsRecentSignIn,
              ),
              const SignInMethodLinkFailed(
                'authentik',
                ProviderLinkFailureReason.needsRecentSignIn,
              ),
            ),
            (
              'a rate limit carries retryAfter',
              const AuthRateLimitedException(retryAfter: Duration(seconds: 7)),
              const SignInMethodLinkFailed(
                'authentik',
                ProviderLinkFailureReason.rateLimited,
                retryAfter: Duration(seconds: 7),
              ),
            ),
            (
              'a network failure becomes network',
              const AuthNetworkException(message: 'offline'),
              const SignInMethodLinkFailed(
                'authentik',
                ProviderLinkFailureReason.network,
              ),
            ),
            (
              'a server failure becomes generic',
              const AuthServerException(message: 'bad'),
              const SignInMethodLinkFailed(
                'authentik',
                ProviderLinkFailureReason.generic,
              ),
            ),
            (
              'a plain Exception becomes generic and does not escape',
              Exception('boom'),
              const SignInMethodLinkFailed(
                'authentik',
                ProviderLinkFailureReason.generic,
              ),
            ),
          ]) {
        blocTest<SignInMethodsBloc, SignInMethodsState>(
          name,
          setUp: () => when(
            () =>
                repo.linkProvider(any(), returnPath: any(named: 'returnPath')),
          ).thenThrow(error),
          build: build,
          seed: () => loaded([_password]),
          act: (b) => b.add(SignInMethodLinkRequested(_strategies.first)),
          skip: 1,
          expect: () => [
            loaded([_password], outcome: expected),
          ],
        );
      }

      blocTest<SignInMethodsBloc, SignInMethodsState>(
        'a superseded link clears linkingProviderId with no outcome',
        setUp: () => when(
          () => repo.linkProvider(any(), returnPath: any(named: 'returnPath')),
        ).thenThrow(const AuthSupersededException()),
        build: build,
        seed: () => loaded([_password]),
        act: (b) => b.add(SignInMethodLinkRequested(_strategies.first)),
        expect: () => [
          loaded([_password], linkingProviderId: 'authentik'),
          loaded([_password]),
        ],
      );

      blocTest<SignInMethodsBloc, SignInMethodsState>(
        'starting a link retires the previous outcome',
        setUp: () => when(
          () => repo.linkProvider(any(), returnPath: any(named: 'returnPath')),
        ).thenAnswer((_) async {}),
        build: build,
        seed: () => loaded(
          [_password],
          outcome: const SignInMethodUnlinkFailed(
            ProviderLinkFailureReason.generic,
          ),
        ),
        act: (b) => b.add(SignInMethodLinkRequested(_strategies.first)),
        expect: () => [
          loaded([_password], linkingProviderId: 'authentik'),
          loaded([_password]),
        ],
      );

      for (final (name, finish) in <(String, void Function(Completer<void>))>[
        ('completes', (g) => g.complete()),
        (
          'fails',
          (g) => g.completeError(const AuthNetworkException(message: 'x')),
        ),
      ]) {
        // A pop on web can close the bloc while linkProvider waits out its
        // page-leave grace. Finishing afterwards must raise nothing: an
        // escaped error would open the crash prompt. The test fails on any
        // uncaught error.
        test('closing the bloc while a link is out, then it $name', () async {
          final gate = Completer<void>();
          when(
            () =>
                repo.linkProvider(any(), returnPath: any(named: 'returnPath')),
          ).thenAnswer((_) => gate.future);
          final b = build()
            ..emit(loaded([_password]))
            ..add(SignInMethodLinkRequested(_strategies.first));
          await Future<void>.delayed(Duration.zero);
          verify(
            () => repo.linkProvider(
              any(),
              returnPath: any(named: 'returnPath'),
            ),
          ).called(1);
          await b.close();
          finish(gate);
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
      }
    });

    group('unlink', () {
      final row = describeSignInMethods(
        [_password, _authentik],
        _strategies,
        passwordSignInOffered: true,
      ).rows[1];

      blocTest<SignInMethodsBloc, SignInMethodsState>(
        'a successful unlink reloads and sets SignInMethodUnlinked',
        setUp: () {
          when(
            () => repo.unlinkSignInMethod(any()),
          ).thenAnswer((_) async {});
          when(
            () => repo.listSignInMethods(),
          ).thenAnswer((_) async => [_password]);
        },
        build: build,
        seed: () => loaded([_password, _authentik]),
        act: (b) => b.add(SignInMethodUnlinkRequested(row)),
        expect: () => [
          loaded([_password, _authentik], unlinkingId: 'row-a'),
          loaded([_password], outcome: SignInMethodUnlinked(row.label)),
        ],
        verify: (_) {
          verify(() => repo.unlinkSignInMethod('row-a')).called(1);
          verify(() => repo.listSignInMethods()).called(1);
        },
      );

      blocTest<SignInMethodsBloc, SignInMethodsState>(
        'a reload that fails keeps the outcome and drops the row locally',
        setUp: () {
          when(
            () => repo.unlinkSignInMethod(any()),
          ).thenAnswer((_) async {});
          when(
            () => repo.listSignInMethods(),
          ).thenAnswer((_) async => [_password, _authentik]);
        },
        build: build,
        act: (b) async {
          b.add(const SignInMethodsRequested());
          await b.stream.firstWhere(
            (s) => s.status == SignInMethodsStatus.loaded,
          );
          when(
            () => repo.listSignInMethods(),
          ).thenThrow(const AuthNetworkException(message: 'offline'));
          b.add(SignInMethodUnlinkRequested(row));
        },
        skip: 3,
        expect: () => [
          loaded([_password], outcome: SignInMethodUnlinked(row.label)),
        ],
      );

      blocTest<SignInMethodsBloc, SignInMethodsState>(
        'a refused unlink sets SignInMethodUnlinkFailed',
        setUp: () => when(() => repo.unlinkSignInMethod(any())).thenThrow(
          const AuthProviderLinkException(
            ProviderLinkFailureReason.lastSignInMethod,
          ),
        ),
        build: build,
        seed: () => loaded([_password, _authentik]),
        act: (b) => b.add(SignInMethodUnlinkRequested(row)),
        skip: 1,
        expect: () => [
          loaded(
            [_password, _authentik],
            outcome: const SignInMethodUnlinkFailed(
              ProviderLinkFailureReason.lastSignInMethod,
            ),
          ),
        ],
      );

      blocTest<SignInMethodsBloc, SignInMethodsState>(
        'a second unlink while one is out is dropped',
        setUp: () {
          final gate = Completer<void>();
          when(
            () => repo.unlinkSignInMethod(any()),
          ).thenAnswer((_) => gate.future);
          addTearDown(() {
            if (!gate.isCompleted) gate.complete();
          });
        },
        build: build,
        seed: () => loaded([_password, _authentik]),
        act: (b) async {
          b
            ..add(SignInMethodUnlinkRequested(row))
            ..add(SignInMethodUnlinkRequested(row));
          await Future<void>.delayed(Duration.zero);
        },
        expect: () => [
          loaded([_password, _authentik], unlinkingId: 'row-a'),
        ],
        verify: (_) => verify(() => repo.unlinkSignInMethod(any())).called(1),
      );

      blocTest<SignInMethodsBloc, SignInMethodsState>(
        'a rate-limited unlink carries retryAfter',
        setUp: () => when(() => repo.unlinkSignInMethod(any())).thenThrow(
          const AuthRateLimitedException(retryAfter: Duration(seconds: 3)),
        ),
        build: build,
        seed: () => loaded([_password, _authentik]),
        act: (b) => b.add(SignInMethodUnlinkRequested(row)),
        skip: 1,
        expect: () => [
          loaded(
            [_password, _authentik],
            outcome: const SignInMethodUnlinkFailed(
              ProviderLinkFailureReason.rateLimited,
              retryAfter: Duration(seconds: 3),
            ),
          ),
        ],
      );
    });

    group('one write at a time', () {
      final row = describeSignInMethods(
        [_password, _authentik],
        _strategies,
        passwordSignInOffered: true,
      ).rows[1];

      setUp(() {
        final gate = Completer<void>();
        when(
          () => repo.linkProvider(any(), returnPath: any(named: 'returnPath')),
        ).thenAnswer((_) => gate.future);
        when(() => repo.unlinkSignInMethod(any())).thenAnswer(
          (_) => gate.future,
        );
        addTearDown(() {
          if (!gate.isCompleted) gate.complete();
        });
      });

      blocTest<SignInMethodsBloc, SignInMethodsState>(
        'an unlink added while a link is starting is dropped',
        build: build,
        seed: () => loaded([_password, _authentik]),
        act: (b) async {
          b
            ..add(SignInMethodLinkRequested(_strategies[1]))
            ..add(SignInMethodUnlinkRequested(row));
          await Future<void>.delayed(Duration.zero);
        },
        expect: () => [
          loaded([_password, _authentik], linkingProviderId: 'google'),
        ],
        verify: (_) => verifyNever(() => repo.unlinkSignInMethod(any())),
      );

      blocTest<SignInMethodsBloc, SignInMethodsState>(
        'a link added while an unlink is out is dropped',
        build: build,
        seed: () => loaded([_password, _authentik]),
        act: (b) async {
          b
            ..add(SignInMethodUnlinkRequested(row))
            ..add(SignInMethodLinkRequested(_strategies[1]));
          await Future<void>.delayed(Duration.zero);
        },
        expect: () => [
          loaded([_password, _authentik], unlinkingId: 'row-a'),
        ],
        verify: (_) => verifyNever(
          () => repo.linkProvider(any(), returnPath: any(named: 'returnPath')),
        ),
      );
    });

    group('the session (#587)', () {
      final row = describeSignInMethods(
        [_password, _authentik],
        _strategies,
        passwordSignInOffered: true,
      ).rows[1];

      Future<bool> Function() throwing() =>
          () async => throw StateError('no answer');

      group('list', () {
        blocTest<SignInMethodsBloc, SignInMethodsState>(
          'a no before sends nothing and is loadFailed',
          build: () => build(confirmSession: answering([false])),
          act: (b) => b.add(const SignInMethodsRequested()),
          expect: () => [
            loading,
            loading.copyWith(status: SignInMethodsStatus.loadFailed),
          ],
          verify: (_) => verifyNever(() => repo.listSignInMethods()),
        );

        blocTest<SignInMethodsBloc, SignInMethodsState>(
          'a no after the answer is loadFailed and shows no rows',
          build: () => build(confirmSession: answering([true, false])),
          act: (b) => b.add(const SignInMethodsRequested()),
          expect: () => [
            loading,
            loading.copyWith(status: SignInMethodsStatus.loadFailed),
          ],
          verify: (b) {
            verify(() => repo.listSignInMethods()).called(1);
            expect(b.state.rows, isEmpty);
          },
        );

        blocTest<SignInMethodsBloc, SignInMethodsState>(
          'a refused list still shows the outcome the link return carried',
          setUp: () => when(() => repo.takeProviderLinkReturn()).thenReturn(
            const ProviderLinkSucceeded('authentik'),
          ),
          build: () => build(confirmSession: answering([false])),
          act: (b) => b.add(const SignInMethodsRequested()),
          expect: () => [
            loading.copyWith(
              outcome: () => const SignInMethodLinked('authentik'),
            ),
            loading.copyWith(
              status: SignInMethodsStatus.loadFailed,
              outcome: () => const SignInMethodLinked('authentik'),
            ),
          ],
        );

        blocTest<SignInMethodsBloc, SignInMethodsState>(
          'a throw before is a no',
          build: () => build(confirmSession: throwing()),
          act: (b) => b.add(const SignInMethodsRequested()),
          expect: () => [
            loading,
            loading.copyWith(status: SignInMethodsStatus.loadFailed),
          ],
          verify: (_) => verifyNever(() => repo.listSignInMethods()),
        );

        blocTest<SignInMethodsBloc, SignInMethodsState>(
          'a throw after the answer is a no',
          build: () {
            var asks = 0;
            return build(
              confirmSession: () async {
                if (asks++ == 0) return true;
                throw StateError('no answer');
              },
            );
          },
          act: (b) => b.add(const SignInMethodsRequested()),
          expect: () => [
            loading,
            loading.copyWith(status: SignInMethodsStatus.loadFailed),
          ],
        );

        blocTest<SignInMethodsBloc, SignInMethodsState>(
          'a yes before and after loads the rows, asking twice',
          build: () => build(confirmSession: answering([true, true])),
          act: (b) => b.add(const SignInMethodsRequested()),
          expect: () => [
            loading,
            loaded([_password]),
          ],
          verify: (_) => expect(asked, [0, 1]),
        );

        blocTest<SignInMethodsBloc, SignInMethodsState>(
          'no confirmSession is a yes',
          build: build,
          act: (b) => b.add(const SignInMethodsRequested()),
          expect: () => [
            loading,
            loaded([_password]),
          ],
        );

        blocTest<SignInMethodsBloc, SignInMethodsState>(
          'a refused answer is not kept for the next read to fall back on',
          setUp: () {
            var reads = 0;
            when(() => repo.listSignInMethods()).thenAnswer((_) async {
              return switch (reads++) {
                0 => [_password, _authentik],
                1 => [_password, _authentik, _method('x', 'google')],
                _ => throw const AuthNetworkException(message: 'offline'),
              };
            });
            when(() => repo.unlinkSignInMethod(any())).thenAnswer((_) async {});
          },
          // Two asks for the load, two for the second read (the last no),
          // one for the unlink, and one before its read, which throws, so its
          // answer is never asked about.
          build: () => build(
            confirmSession: answering([true, true, true, false, true, true]),
          ),
          act: (b) async {
            b.add(const SignInMethodsRequested());
            await b.stream.firstWhere(
              (s) => s.status == SignInMethodsStatus.loaded,
            );
            b.add(const SignInMethodsRequested());
            await b.stream.firstWhere(
              (s) => s.status == SignInMethodsStatus.loadFailed,
            );
            b.add(SignInMethodUnlinkRequested(row));
          },
          skip: 5,
          expect: () => [
            loaded([_password], outcome: SignInMethodUnlinked(row.label)),
          ],
        );

        test('closing while the read is out asks nothing more', () async {
          final read = Completer<List<SignInMethod>>();
          when(() => repo.listSignInMethods()).thenAnswer((_) => read.future);
          final b = build(confirmSession: answering([true, true]))
            ..add(const SignInMethodsRequested());
          await Future<void>.delayed(const Duration(milliseconds: 5));
          await b.close();
          read.complete([_password]);
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(asked, [0]);
        });

        test(
          'closing while the first ask is out sends and emits nothing',
          () async {
            final gate = Completer<bool>();
            final b = build(confirmSession: () => gate.future);
            final states = <SignInMethodsState>[];
            final sub = b.stream.listen(states.add);
            b.add(const SignInMethodsRequested());
            await Future<void>.delayed(Duration.zero);
            await b.close();
            gate.complete(true);
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await sub.cancel();
            verifyNever(() => repo.listSignInMethods());
            expect(
              states.where((s) => s.status != SignInMethodsStatus.loading),
              isEmpty,
            );
          },
        );

        test('closing while the second ask is out emits nothing', () async {
          final gate = Completer<bool>();
          var asks = 0;
          final b = build(
            confirmSession: () {
              if (asks++ == 0) return Future.value(true);
              return gate.future;
            },
          );
          final states = <SignInMethodsState>[];
          final sub = b.stream.listen(states.add);
          b.add(const SignInMethodsRequested());
          await Future<void>.delayed(Duration.zero);
          await Future<void>.delayed(Duration.zero);
          expect(asks, 2);
          await b.close();
          gate.complete(false);
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await sub.cancel();
          expect(
            states.where((s) => s.status != SignInMethodsStatus.loading),
            isEmpty,
          );
        });
      });

      group('link', () {
        setUp(() {
          when(
            () =>
                repo.linkProvider(any(), returnPath: any(named: 'returnPath')),
          ).thenAnswer((_) async {});
        });

        blocTest<SignInMethodsBloc, SignInMethodsState>(
          'a no sends nothing, clears linkingProviderId and fails generically',
          build: () => build(confirmSession: answering([false])),
          seed: () => loaded([_password]),
          act: (b) => b.add(SignInMethodLinkRequested(_strategies.first)),
          expect: () => [
            loaded([_password], linkingProviderId: 'authentik'),
            loaded(
              [_password],
              outcome: const SignInMethodLinkFailed(
                'authentik',
                ProviderLinkFailureReason.generic,
              ),
            ),
          ],
          verify: (_) => verifyNever(
            () =>
                repo.linkProvider(any(), returnPath: any(named: 'returnPath')),
          ),
        );

        blocTest<SignInMethodsBloc, SignInMethodsState>(
          'a throw is a no',
          build: () => build(confirmSession: throwing()),
          seed: () => loaded([_password]),
          act: (b) => b.add(SignInMethodLinkRequested(_strategies.first)),
          skip: 1,
          expect: () => [
            loaded(
              [_password],
              outcome: const SignInMethodLinkFailed(
                'authentik',
                ProviderLinkFailureReason.generic,
              ),
            ),
          ],
          verify: (_) => verifyNever(
            () =>
                repo.linkProvider(any(), returnPath: any(named: 'returnPath')),
          ),
        );

        blocTest<SignInMethodsBloc, SignInMethodsState>(
          'a yes sends the link',
          build: () => build(confirmSession: answering([true])),
          seed: () => loaded([_password]),
          act: (b) => b.add(SignInMethodLinkRequested(_strategies.first)),
          expect: () => [
            loaded([_password], linkingProviderId: 'authentik'),
            loaded([_password]),
          ],
          verify: (_) => verify(
            () =>
                repo.linkProvider(any(), returnPath: any(named: 'returnPath')),
          ).called(1),
        );

        test('closing while the ask is out sends nothing', () async {
          final gate = Completer<bool>();
          final b = build(confirmSession: () => gate.future)
            ..emit(loaded([_password]))
            ..add(SignInMethodLinkRequested(_strategies.first));
          await Future<void>.delayed(Duration.zero);
          await b.close();
          gate.complete(true);
          await Future<void>.delayed(const Duration(milliseconds: 20));
          verifyNever(
            () =>
                repo.linkProvider(any(), returnPath: any(named: 'returnPath')),
          );
        });
      });

      group('unlink', () {
        setUp(() {
          when(() => repo.unlinkSignInMethod(any())).thenAnswer((_) async {});
          when(
            () => repo.listSignInMethods(),
          ).thenAnswer((_) async => [_password]);
        });

        blocTest<SignInMethodsBloc, SignInMethodsState>(
          'a no sends nothing, clears unlinkingId, keeps the rows and fails '
          'generically',
          build: () => build(confirmSession: answering([false])),
          seed: () => loaded([_password, _authentik]),
          act: (b) => b.add(SignInMethodUnlinkRequested(row)),
          expect: () => [
            loaded([_password, _authentik], unlinkingId: 'row-a'),
            loaded(
              [_password, _authentik],
              outcome: const SignInMethodUnlinkFailed(
                ProviderLinkFailureReason.generic,
              ),
            ),
          ],
          verify: (_) {
            verifyNever(() => repo.unlinkSignInMethod(any()));
            verifyNever(() => repo.listSignInMethods());
          },
        );

        blocTest<SignInMethodsBloc, SignInMethodsState>(
          'a throw is a no',
          build: () => build(confirmSession: throwing()),
          seed: () => loaded([_password, _authentik]),
          act: (b) => b.add(SignInMethodUnlinkRequested(row)),
          skip: 1,
          expect: () => [
            loaded(
              [_password, _authentik],
              outcome: const SignInMethodUnlinkFailed(
                ProviderLinkFailureReason.generic,
              ),
            ),
          ],
          verify: (_) => verifyNever(() => repo.unlinkSignInMethod(any())),
        );

        // Loads [_password] and [_authentik], which takes two asks, then
        // unlinks [row]. Rows come from the load: a refused read drops the
        // row from them.
        Future<void> Function(SignInMethodsBloc) loadThenUnlink() => (b) async {
          b.add(const SignInMethodsRequested());
          await b.stream.firstWhere(
            (s) => s.status == SignInMethodsStatus.loaded,
          );
          b.add(SignInMethodUnlinkRequested(row));
        };

        void stubReads(Future<List<SignInMethod>> Function() afterUnlink) {
          var reads = 0;
          when(() => repo.listSignInMethods()).thenAnswer((_) {
            if (reads++ == 0) return Future.value([_password, _authentik]);
            return afterUnlink();
          });
        }

        blocTest<SignInMethodsBloc, SignInMethodsState>(
          'a no before the list read after it sends no read and drops the '
          'row locally',
          setUp: () => stubReads(
            () async => [_password, _authentik, _method('x', 'google')],
          ),
          build: () => build(
            confirmSession: answering([true, true, true, false]),
          ),
          act: loadThenUnlink(),
          skip: 3,
          expect: () => [
            loaded([_password], outcome: SignInMethodUnlinked(row.label)),
          ],
          verify: (_) {
            // The load's read, and no other.
            verify(() => repo.listSignInMethods()).called(1);
            expect(asked, [0, 1, 2, 3]);
          },
        );

        blocTest<SignInMethodsBloc, SignInMethodsState>(
          'a no on the list read after it drops the row locally and shows '
          'none of the answer',
          setUp: () => stubReads(
            () async => [_password, _authentik, _method('x', 'google')],
          ),
          build: () => build(
            confirmSession: answering([true, true, true, true, false]),
          ),
          act: loadThenUnlink(),
          skip: 3,
          expect: () => [
            loaded([_password], outcome: SignInMethodUnlinked(row.label)),
          ],
        );

        blocTest<SignInMethodsBloc, SignInMethodsState>(
          'a throw on the list read after it is a no',
          setUp: () => stubReads(
            () async => [_password, _authentik, _method('x', 'google')],
          ),
          build: () {
            var asks = 0;
            return build(
              confirmSession: () async {
                if (asks++ < 4) return true;
                throw StateError('no answer');
              },
            );
          },
          act: loadThenUnlink(),
          skip: 3,
          expect: () => [
            loaded([_password], outcome: SignInMethodUnlinked(row.label)),
          ],
        );

        blocTest<SignInMethodsBloc, SignInMethodsState>(
          'a failed list read asks nothing more',
          setUp: () => stubReads(
            () async => throw const AuthNetworkException(message: 'offline'),
          ),
          build: () => build(
            confirmSession: answering([true, true, true, true]),
          ),
          act: loadThenUnlink(),
          skip: 3,
          expect: () => [
            loaded([_password], outcome: SignInMethodUnlinked(row.label)),
          ],
          verify: (_) => expect(asked, [0, 1, 2, 3]),
        );

        blocTest<SignInMethodsBloc, SignInMethodsState>(
          'a yes throughout reloads the rows',
          build: () => build(confirmSession: answering([true, true, true])),
          seed: () => loaded([_password, _authentik]),
          act: (b) => b.add(SignInMethodUnlinkRequested(row)),
          expect: () => [
            loaded([_password, _authentik], unlinkingId: 'row-a'),
            loaded([_password], outcome: SignInMethodUnlinked(row.label)),
          ],
        );

        test('closing while the first ask is out sends nothing', () async {
          final gate = Completer<bool>();
          final b = build(confirmSession: () => gate.future)
            ..emit(loaded([_password, _authentik]))
            ..add(SignInMethodUnlinkRequested(row));
          await Future<void>.delayed(Duration.zero);
          await b.close();
          gate.complete(true);
          await Future<void>.delayed(const Duration(milliseconds: 20));
          verifyNever(() => repo.unlinkSignInMethod(any()));
        });

        test('closing while the list read is out asks nothing more', () async {
          final read = Completer<List<SignInMethod>>();
          when(() => repo.listSignInMethods()).thenAnswer((_) => read.future);
          final b = build(confirmSession: answering([true, true, true]))
            ..emit(loaded([_password, _authentik]))
            ..add(SignInMethodUnlinkRequested(row));
          await Future<void>.delayed(const Duration(milliseconds: 5));
          await b.close();
          read.complete([_password]);
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(asked, [0, 1]);
        });

        test(
          'closing before the list read is confirmed reads nothing',
          () async {
            final gate = Completer<bool>();
            var asks = 0;
            final b =
                build(
                    confirmSession: () =>
                        asks++ == 0 ? Future.value(true) : gate.future,
                  )
                  ..emit(loaded([_password, _authentik]))
                  ..add(SignInMethodUnlinkRequested(row));
            await Future<void>.delayed(const Duration(milliseconds: 5));
            expect(asks, 2);
            await b.close();
            gate.complete(true);
            await Future<void>.delayed(const Duration(milliseconds: 20));
            verifyNever(() => repo.listSignInMethods());
          },
        );

        test('closing while the list read is being checked emits nothing '
            'more', () async {
          final gate = Completer<bool>();
          var asks = 0;
          final b = build(
            confirmSession: () {
              if (asks++ < 2) return Future.value(true);
              return gate.future;
            },
          )..emit(loaded([_password, _authentik]));
          final states = <SignInMethodsState>[];
          final sub = b.stream.listen(states.add);
          b.add(SignInMethodUnlinkRequested(row));
          await Future<void>.delayed(const Duration(milliseconds: 5));
          expect(asks, 3);
          await b.close();
          gate.complete(true);
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await sub.cancel();
          expect(states.where((s) => s.outcome != null), isEmpty);
        });
      });
    });

    blocTest<SignInMethodsBloc, SignInMethodsState>(
      'SignInMethodsOutcomeCleared retires the outcome',
      build: build,
      seed: () => loaded(
        [_password],
        outcome: const SignInMethodLinked('authentik'),
      ),
      act: (b) => b.add(const SignInMethodsOutcomeCleared()),
      expect: () => [
        loaded([_password]),
      ],
    );
  });
}
