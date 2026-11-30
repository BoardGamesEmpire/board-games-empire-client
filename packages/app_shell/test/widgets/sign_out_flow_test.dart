import 'dart:async';

import 'package:app_shell/src/router/app_router.dart';
import 'package:app_shell/src/widgets/sign_out_flow.dart';
import 'package:auth/auth.dart';
import 'package:bge_test_support/domain.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:logging/logging.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:models/dto.dart';
import 'package:sync_queue/l10n/sync_localizations.dart';
import 'package:sync_queue/sync_queue.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/active_server_fakes.dart';

const _signOutKey = Key('test.sign_out');

class _MockQueue extends Mock implements SyncQueueRepository {}

class _MockCollection extends Mock implements GameCollectionRepository {}

/// A scope whose watch can't be opened.
class _UnwatchableScope implements ActiveServerScope {
  _UnwatchableScope(this.active);

  @override
  final ActiveServer? active;

  @override
  Stream<ActiveServer?> watchActive() => throw StateError('no watch');
}

/// The real bloc, which keeps the sign-outs it is asked for. They are
/// recorded rather than run, so a test sees the request alone.
class _RecordingAuthBloc extends AuthBloc {
  _RecordingAuthBloc({required super.authRepository})
    : super(revalidationInterval: null);

  final List<SignOutCause> signOuts = [];

  @override
  void add(AuthEvent event) {
    if (event is AuthSignOutRequested) {
      signOuts.add(event.cause);
      return;
    }
    super.add(event);
  }

  /// Moves to [next] in this turn, as a handler's emit does.
  void land(AuthBlocState next) => emit(next);
}

/// A bloc that refuses a sign-out, as one whose close has begun does.
class _RefusingAuthBloc extends _RecordingAuthBloc {
  _RefusingAuthBloc({required super.authRepository});

  @override
  void add(AuthEvent event) {
    if (event is AuthSignOutRequested) throw StateError('closing');
    super.add(event);
  }
}

SyncQueueEntry _waiting(String id) => SyncQueueEntry(
  id: id,
  payload: '{}',
  createdAt: DateTime.utc(2026, 11, 28),
);

SyncQueueEntry _stuck(String id) => SyncQueueEntry(
  id: id,
  payload: '{}',
  createdAt: DateTime.utc(2026, 11, 28),
  status: SyncStatus.failed,
  retryCount: SyncQueueEntry.maxRetries,
);

AuthResponse _sessionOf(String userId) =>
    testAuthResponse().copyWith.user(id: userId);

/// The menu's Sign out, from the tap to the sign-out (#459).
///
/// The question itself and the count behind it are pinned in `sync_queue`,
/// and the drawer's entry in `bge_app_navigation_shell_test.dart`.
void main() {
  late _MockQueue queue;
  late _MockCollection collection;
  late FakeAuthRepository repo;
  late _RecordingAuthBloc bloc;
  late SwitchableActiveServerScope scope;
  late ActiveServer server;
  late GoRouter router;

  /// Bumped, the shell is built afresh, as a renamed server's is.
  late ValueNotifier<int> shellKey;

  setUp(() {
    queue = _MockQueue();
    collection = _MockCollection();
    when(() => collection.getLocalOnlyIds()).thenAnswer((_) async => const {});
    shellKey = ValueNotifier(0);
    addTearDown(shellKey.dispose);
    repo = FakeAuthRepository();
    server = buildActiveServer(repo);
    scope = SwitchableActiveServerScope(server);
  });

  void outstanding(List<SyncQueueEntry> entries) =>
      when(() => queue.getOutstandingEntries())
          .thenAnswer((_) async => entries);

  /// Pumps a signed-in app over [bloc], whose menu's Sign out is a button
  /// above every page, in the place the navigation shell has.
  Future<void> pumpApp(
    WidgetTester tester, {
    ValueGetter<SyncQueueRepository?>? queueOf,
    ValueGetter<bool>? canReview,
    ActiveServerScope? scopeOf,
    AuthBlocState? state,
    _RecordingAuthBloc Function({required AuthRepository authRepository})
        createBloc =
        _RecordingAuthBloc.new,
  }) async {
    bloc = createBloc(authRepository: repo);
    addTearDown(() => unawaited(bloc.close()));
    bloc.land(state ?? AuthAuthenticated(session: testAuthResponse()));
    Widget page(String name) => Scaffold(body: Text(name));
    router = GoRouter(
      initialLocation: AppRoutes.home,
      routes: [
        ShellRoute(
          builder: (_, _, child) => ValueListenableBuilder<int>(
            valueListenable: shellKey,
            builder: (_, key, _) => Builder(
              key: ValueKey(key),
              builder: (shell) => Column(
                children: [
                  Material(
                    child: TextButton(
                      key: _signOutKey,
                      onPressed: () => unawaited(
                        signOutFromMenu(
                          shell,
                          queue: queueOf ?? () => queue,
                          collection: () => collection,
                          canReview: canReview ?? () => true,
                          server: server,
                          scope: scopeOf ?? scope,
                        ),
                      ),
                      child: const Text('Menu sign out'),
                    ),
                  ),
                  Expanded(child: child),
                ],
              ),
            ),
          ),
          routes: [
            GoRoute(path: AppRoutes.home, builder: (_, _) => page('Home')),
            GoRoute(
              path: AppRoutes.stuckChanges,
              builder: (_, _) => page('Stuck changes'),
            ),
          ],
        ),
        GoRoute(path: '/outside', builder: (_, _) => page('Outside')),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      BlocProvider<AuthBloc>.value(
        value: bloc,
        child: MaterialApp.router(
          theme: BgeTheme.light(),
          localizationsDelegates: SyncLocalizations.localizationsDelegates,
          supportedLocales: SyncLocalizations.supportedLocales,
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tapSignOut(WidgetTester tester) async {
    await tester.tap(find.byKey(_signOutKey));
    await tester.pumpAndSettle();
  }

  final dialog = find.byType(SignOutUnsentDialog, skipOffstage: false);

  /// Presses the dialog's button [key] without letting a turn pass, so a
  /// test can end the session in the same one.
  void press(WidgetTester tester, Key key) =>
      tester.widget<TextButton>(find.byKey(key)).onPressed!();

  group('without asking', () {
    testWidgets('nothing outstanding signs out with no dialog', (tester) async {
      outstanding(const []);
      await pumpApp(tester);

      await tapSignOut(tester);

      expect(dialog, findsNothing);
      expect(bloc.signOuts, [SignOutCause.user]);
    });

    testWidgets('no queue does too', (tester) async {
      await pumpApp(tester, queueOf: () => null);

      await tapSignOut(tester);

      expect(dialog, findsNothing);
      expect(bloc.signOuts, [SignOutCause.user]);
    });

    testWidgets('a failed read does too', (tester) async {
      when(() => queue.getOutstandingEntries())
          .thenThrow(StateError('no database'));
      await pumpApp(tester);

      await tapSignOut(tester);

      expect(dialog, findsNothing);
      expect(bloc.signOuts, [SignOutCause.user]);
    });

    testWidgets('a state with no session in it does too, with no read', (
      tester,
    ) async {
      await pumpApp(tester, state: const AuthUnauthenticated());

      await tapSignOut(tester);

      expect(dialog, findsNothing);
      expect(bloc.signOuts, [SignOutCause.user]);
      verifyNever(() => queue.getOutstandingEntries());
    });

    testWidgets('the shell leaving while the count is read stops nothing', (
      tester,
    ) async {
      final read = Completer<List<SyncQueueEntry>>();
      when(() => queue.getOutstandingEntries()).thenAnswer((_) => read.future);
      await pumpApp(tester);
      await tapSignOut(tester);

      router.go('/outside');
      await tester.pumpAndSettle();
      read.complete(const []);
      await tester.pumpAndSettle();

      expect(bloc.signOuts, [SignOutCause.user]);
    });
  });

  group('with changes outstanding', () {
    testWidgets('waiting changes ask first, and Cancel keeps the session', (
      tester,
    ) async {
      outstanding([_waiting('q1'), _waiting('q2')]);
      await pumpApp(tester);

      await tapSignOut(tester);
      expect(dialog, findsOneWidget);
      expect(
        tester.widget<SignOutUnsentDialog>(dialog).unsent,
        (waiting: 2, stuck: 0),
      );
      expect(find.byKey(SignOutUnsentDialog.reviewKey), findsNothing);
      expect(bloc.signOuts, isEmpty);

      await tester.tap(find.byKey(SignOutUnsentDialog.cancelKey));
      await tester.pumpAndSettle();

      expect(dialog, findsNothing);
      expect(bloc.signOuts, isEmpty);
      expect(bloc.state, isA<AuthAuthenticated>());
    });

    testWidgets('Sign out dispatches with SignOutCause.user', (tester) async {
      outstanding([_waiting('q1')]);
      await pumpApp(tester);
      await tapSignOut(tester);

      await tester.tap(find.byKey(SignOutUnsentDialog.signOutKey));
      await tester.pumpAndSettle();

      expect(dialog, findsNothing);
      expect(bloc.signOuts, [SignOutCause.user]);
    });

    testWidgets('Review opens the stuck changes and keeps the session', (
      tester,
    ) async {
      outstanding([_stuck('q1')]);
      await pumpApp(tester);
      await tapSignOut(tester);

      await tester.tap(find.byKey(SignOutUnsentDialog.reviewKey));
      await tester.pumpAndSettle();

      expect(dialog, findsNothing);
      expect(find.text('Stuck changes'), findsOneWidget);
      expect(bloc.signOuts, isEmpty);
      router.pop();
      await tester.pumpAndSettle();
      expect(find.text('Home'), findsOneWidget);
    });

    testWidgets('Review from that screen pushes no second copy', (
      tester,
    ) async {
      outstanding([_stuck('q1')]);
      await pumpApp(tester);
      unawaited(router.push<void>(AppRoutes.stuckChanges));
      await tester.pumpAndSettle();
      await tapSignOut(tester);

      await tester.tap(find.byKey(SignOutUnsentDialog.reviewKey));
      await tester.pumpAndSettle();

      expect(dialog, findsNothing);
      expect(
        find.text('Stuck changes', skipOffstage: false),
        findsOneWidget,
      );
      router.pop();
      await tester.pumpAndSettle();
      expect(find.text('Home'), findsOneWidget);
    });

    testWidgets('no Review where the stuck changes cannot open', (
      tester,
    ) async {
      outstanding([_stuck('q1')]);
      await pumpApp(tester, canReview: () => false);

      await tapSignOut(tester);

      expect(dialog, findsOneWidget);
      expect(find.byKey(SignOutUnsentDialog.reviewKey), findsNothing);
    });

    testWidgets('a second tap while the count is read opens one dialog', (
      tester,
    ) async {
      final read = Completer<List<SyncQueueEntry>>();
      when(() => queue.getOutstandingEntries()).thenAnswer((_) => read.future);
      await pumpApp(tester);
      await tapSignOut(tester);
      await tapSignOut(tester);

      read.complete([_waiting('q1')]);
      await tester.pumpAndSettle();

      expect(dialog, findsOneWidget);
      verify(() => queue.getOutstandingEntries()).called(1);

      // Answered, the next tap asks again.
      await tester.tap(find.byKey(SignOutUnsentDialog.cancelKey));
      await tester.pumpAndSettle();
      outstanding([_waiting('q1')]);
      await tapSignOut(tester);
      expect(dialog, findsOneWidget);
    });

    testWidgets('a revalidation while the dialog is open leaves it up', (
      tester,
    ) async {
      outstanding([_waiting('q1')]);
      await pumpApp(
        tester,
        state: AuthAuthenticated(
          session: testAuthResponse(),
          verification: SessionVerification.unverifiedOffline,
        ),
      );
      await tapSignOut(tester);

      bloc.land(AuthAuthenticated(session: testAuthResponse()));
      await tester.pumpAndSettle();
      expect(dialog, findsOneWidget);

      await tester.tap(find.byKey(SignOutUnsentDialog.signOutKey));
      await tester.pumpAndSettle();
      expect(bloc.signOuts, [SignOutCause.user]);
    });

    testWidgets('a failing watch on the active server leaves it up', (
      tester,
    ) async {
      outstanding([_waiting('q1')]);
      await pumpApp(tester);
      await tapSignOut(tester);

      scope.fail();
      await tester.pumpAndSettle();

      expect(dialog, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  // The session goes on, so the tap does too.
  group('the shell goes while the session stays', () {
    for (final MapEntry(key: name, value: leave) in <String, void Function()>{
      'built afresh': () => shellKey.value++,
      'left for a page outside it': () => router.go('/outside'),
    }.entries) {
      testWidgets('$name while the count is read, it asks all the same', (
        tester,
      ) async {
        final read = Completer<List<SyncQueueEntry>>();
        when(() => queue.getOutstandingEntries())
            .thenAnswer((_) => read.future);
        await pumpApp(tester);
        await tapSignOut(tester);

        leave();
        await tester.pumpAndSettle();
        read.complete([_waiting('q1')]);
        await tester.pumpAndSettle();
        expect(dialog, findsOneWidget);

        await tester.tap(find.byKey(SignOutUnsentDialog.signOutKey));
        await tester.pumpAndSettle();
        expect(dialog, findsNothing);
        expect(bloc.signOuts, [SignOutCause.user]);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('built afresh under the dialog, Sign out signs out', (
      tester,
    ) async {
      outstanding([_waiting('q1')]);
      await pumpApp(tester);
      await tapSignOut(tester);

      shellKey.value++;
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(SignOutUnsentDialog.signOutKey));
      await tester.pumpAndSettle();

      expect(dialog, findsNothing);
      expect(bloc.signOuts, [SignOutCause.user]);
    });

    testWidgets('built afresh under the dialog, Review opens the stuck '
        'changes', (tester) async {
      outstanding([_stuck('q1')]);
      await pumpApp(tester);
      await tapSignOut(tester);

      shellKey.value++;
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(SignOutUnsentDialog.reviewKey));
      await tester.pumpAndSettle();

      expect(find.text('Stuck changes'), findsOneWidget);
      expect(bloc.signOuts, isEmpty);
    });
  });

  // The question belongs to the session it was asked in.
  group('the session ends', () {
    /// The ways it can end, each in the turn it is called.
    final endsAtOnce = <String, void Function()>{
      'a sign-out elsewhere': () => bloc.land(const AuthUnauthenticated()),
      "another user's session": () =>
          bloc.land(AuthAuthenticated(session: _sessionOf('u2'))),
      'a switch of server': () => scope.switchTo(
        buildActiveServer(FakeAuthRepository(), serverId: 'server-uuid-2'),
      ),
      'the last server going': () => scope.switchTo(null),
    };
    final ends = <String, Future<void> Function(WidgetTester)>{
      for (final MapEntry(key: name, value: end) in endsAtOnce.entries)
        name: (_) async => end(),
      // Not at once: the close waits on the bloc's subscriptions, whose end is
      // reported outside the test's fake time.
      'the bloc closing': (tester) async {
        unawaited(bloc.close());
        for (var turn = 0; turn < 10; turn++) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump();
        }
        expect(bloc.isClosed, isTrue);
      },
    };

    for (final MapEntry(key: name, value: end) in ends.entries) {
      testWidgets('$name while the dialog is open closes it and dispatches '
          'nothing', (tester) async {
        outstanding([_waiting('q1')]);
        await pumpApp(tester);
        await tapSignOut(tester);
        expect(dialog, findsOneWidget);

        await end(tester);
        await tester.pumpAndSettle();

        expect(dialog, findsNothing);
        expect(bloc.signOuts, isEmpty);
        expect(tester.takeException(), isNull);
      });

      testWidgets('$name while the count is read opens no dialog', (
        tester,
      ) async {
        final read = Completer<List<SyncQueueEntry>>();
        when(() => queue.getOutstandingEntries())
            .thenAnswer((_) => read.future);
        await pumpApp(tester);
        await tapSignOut(tester);

        await end(tester);
        read.complete([_waiting('q1')]);
        // One frame: a dialog that opened would not have gone yet.
        await tester.pump();

        expect(dialog, findsNothing);
        await tester.pumpAndSettle();
        expect(dialog, findsNothing);
        expect(bloc.signOuts, isEmpty);
        expect(tester.takeException(), isNull);
      });

      testWidgets('$name while a count of none is read signs no one out', (
        tester,
      ) async {
        final read = Completer<List<SyncQueueEntry>>();
        when(() => queue.getOutstandingEntries())
            .thenAnswer((_) => read.future);
        await pumpApp(tester);
        await tapSignOut(tester);

        await end(tester);
        read.complete(const []);
        await tester.pumpAndSettle();

        expect(bloc.signOuts, isEmpty);
        expect(tester.takeException(), isNull);
      });
    }

    for (final MapEntry(key: name, value: end) in endsAtOnce.entries) {
      testWidgets('$name in the turn Sign out is tapped dispatches nothing', (
        tester,
      ) async {
        outstanding([_waiting('q1')]);
        await pumpApp(tester);
        await tapSignOut(tester);

        press(tester, SignOutUnsentDialog.signOutKey);
        end();
        await tester.pumpAndSettle();

        expect(dialog, findsNothing);
        expect(bloc.signOuts, isEmpty);
        expect(tester.takeException(), isNull);
      });

      testWidgets('$name in the turn Review is tapped opens nothing', (
        tester,
      ) async {
        outstanding([_stuck('q1')]);
        await pumpApp(tester);
        await tapSignOut(tester);

        press(tester, SignOutUnsentDialog.reviewKey);
        end();
        await tester.pumpAndSettle();

        expect(dialog, findsNothing);
        expect(find.text('Stuck changes'), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    // The state reads as it did, and only the stream says it changed.
    testWidgets('a session that ended and came back is another session', (
      tester,
    ) async {
      final read = Completer<List<SyncQueueEntry>>();
      when(() => queue.getOutstandingEntries()).thenAnswer((_) => read.future);
      await pumpApp(tester);
      await tapSignOut(tester);

      bloc
        ..land(const AuthUnauthenticated())
        ..land(AuthAuthenticated(session: testAuthResponse()));
      await tester.pump();
      read.complete(const []);
      await tester.pumpAndSettle();

      expect(bloc.signOuts, isEmpty);

      // And it can be signed out of.
      outstanding(const []);
      await tapSignOut(tester);
      expect(bloc.signOuts, [SignOutCause.user]);
    });

    // A read can outlive its session, until its time limit.
    testWidgets('a read still running from it holds up no other session, and '
        'ends without letting a second question open', (tester) async {
      final read = Completer<List<SyncQueueEntry>>();
      when(() => queue.getOutstandingEntries()).thenAnswer((_) => read.future);
      await pumpApp(tester);
      await tapSignOut(tester);

      bloc
        ..land(const AuthUnauthenticated())
        ..land(AuthAuthenticated(session: testAuthResponse()));
      await tester.pump();
      outstanding([_waiting('q1')]);
      await tapSignOut(tester);
      expect(dialog, findsOneWidget);

      read.complete([_waiting('q1')]);
      await tester.pumpAndSettle();
      expect(dialog, findsOneWidget);

      // Pressed, not tapped: the dialog's barrier is over it.
      press(tester, _signOutKey);
      await tester.pumpAndSettle();
      expect(dialog, findsOneWidget);
      verify(() => queue.getOutstandingEntries()).called(2);

      await tester.tap(find.byKey(SignOutUnsentDialog.cancelKey));
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(bloc.signOuts, isEmpty);
      expect(tester.takeException(), isNull);
    });
  });

  group('nothing escapes', () {
    /// What the flow logged.
    late List<LogRecord> logged;

    setUp(() {
      logged = [];
      final records = Logger.root.onRecord.listen(logged.add);
      addTearDown(records.cancel);
    });

    // Nothing here loses anything, so nothing here keeps someone signed in.
    for (final MapEntry(key: name, value: fail)
        in <String, Future<void> Function(WidgetTester)>{
          'a queue that cannot be resolved': (tester) =>
              pumpApp(tester, queueOf: () => throw StateError('disposed')),
          'a Review that cannot be resolved': (tester) =>
              pumpApp(tester, canReview: () => throw StateError('disposed')),
        }.entries) {
      testWidgets('$name is logged, and signs out unasked', (tester) async {
        outstanding([_waiting('q1')]);
        await fail(tester);

        await tapSignOut(tester);

        expect(dialog, findsNothing);
        expect(bloc.signOuts, [SignOutCause.user]);
        expect(tester.takeException(), isNull);
        expect(logged.map((record) => record.loggerName), [
          'bge.shell.sign_out',
        ]);
        expect(logged.single.level, Level.SEVERE);
      });
    }

    testWidgets('a watch that cannot be opened is logged, and it asks all the '
        'same', (tester) async {
      outstanding([_waiting('q1')]);
      await pumpApp(tester, scopeOf: _UnwatchableScope(server));

      await tapSignOut(tester);
      expect(dialog, findsOneWidget);
      expect(logged.single.level, Level.SEVERE);

      await tester.tap(find.byKey(SignOutUnsentDialog.signOutKey));
      await tester.pumpAndSettle();
      expect(bloc.signOuts, [SignOutCause.user]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a container whose session has ended signs no one out', (
      tester,
    ) async {
      await pumpApp(
        tester,
        queueOf: () {
          bloc.land(const AuthUnauthenticated());
          throw StateError('disposed');
        },
      );

      await tapSignOut(tester);

      expect(bloc.signOuts, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a bloc that refuses the sign-out is logged', (tester) async {
      outstanding(const []);
      await pumpApp(tester, createBloc: _RefusingAuthBloc.new);

      await tapSignOut(tester);

      expect(tester.takeException(), isNull);
      expect(logged.map((record) => record.loggerName), ['bge.shell.sign_out']);
      expect(logged.single.level, Level.SEVERE);
    });
  });
}
