import 'dart:async';

import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sync_queue/l10n/sync_localizations.dart';
import 'package:sync_queue/sync_queue.dart';
import 'package:ui_tokens/ui_tokens.dart';

const _askKey = Key('test.ask');

const _waitingOne =
    "1 change hasn't reached the server yet. It'll be sent the next time you "
    'sign in to this account on this device.';
const _waitingThree =
    "3 changes haven't reached the server yet. They'll be sent the next time "
    'you sign in to this account on this device.';
const _stuckOne =
    "1 change couldn't sync. It stays on this device until you retry or "
    'discard it.';
const _stuckTwo =
    "2 changes couldn't sync. They stay on this device until you retry or "
    'discard them.';

/// Runs [onPush] as each route is pushed, while its navigator is updating.
class _PushObserver extends NavigatorObserver {
  VoidCallback? onPush;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      onPush?.call();
}

/// The question before a sign-out with unsent changes (#459).
void main() {
  /// Every answer given, in order.
  late List<SignOutChoice> answers;

  /// Errors that came out of the question instead of an answer.
  late List<Object> thrown;

  setUp(() {
    answers = [];
    thrown = [];
  });

  /// A page whose button asks about [unsent].
  Widget harness({
    required UnsentChanges unsent,
    bool canReview = true,
    Future<void>? sessionEnded,
    ThemeData? theme,
    List<NavigatorObserver> observers = const [],
  }) => MaterialApp(
    theme: theme ?? BgeTheme.light(),
    localizationsDelegates: SyncLocalizations.localizationsDelegates,
    supportedLocales: SyncLocalizations.supportedLocales,
    navigatorObservers: observers,
    home: Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          key: _askKey,
          onPressed: () => unawaited(
            showSignOutUnsentDialog(
              context,
              unsent: unsent,
              canReview: canReview,
              sessionEnded: sessionEnded ?? Completer<void>().future,
            ).then(answers.add, onError: thrown.add),
          ),
          child: const Text('Ask'),
        ),
      ),
    ),
  );

  Future<void> ask(
    WidgetTester tester, {
    UnsentChanges unsent = (waiting: 3, stuck: 2),
    bool canReview = true,
    Future<void>? sessionEnded,
    List<NavigatorObserver> observers = const [],
  }) async {
    await tester.pumpWidget(
      harness(
        unsent: unsent,
        canReview: canReview,
        sessionEnded: sessionEnded,
        observers: observers,
      ),
    );
    await tester.tap(find.byKey(_askKey));
    await tester.pumpAndSettle();
  }

  final dialog = find.byType(SignOutUnsentDialog, skipOffstage: false);
  final review = find.byKey(SignOutUnsentDialog.reviewKey);

  NavigatorState navigator(WidgetTester tester) =>
      tester.state<NavigatorState>(find.byType(Navigator));

  /// Pushes a page that says "Another page".
  Future<void> pushPage(WidgetTester tester) async {
    navigator(tester).push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Another page')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Another page'), findsOneWidget);
  }

  /// The dialog went, and answered cancel once.
  void expectCancelled() {
    expect(dialog, findsNothing);
    expect(answers, [SignOutChoice.cancel]);
    expect(thrown, isEmpty);
  }

  group('what it says', () {
    testWidgets('says waiting alone', (tester) async {
      await ask(tester, unsent: (waiting: 3, stuck: 0));

      expect(find.text('Sign out with unsent changes?'), findsOneWidget);
      expect(find.text(_waitingThree), findsOneWidget);
      expect(find.textContaining("couldn't sync"), findsNothing);
      expect(answers, isEmpty);
    });

    testWidgets('says stuck alone', (tester) async {
      await ask(tester, unsent: (waiting: 0, stuck: 2));

      expect(find.text('Sign out with unsent changes?'), findsOneWidget);
      expect(find.text(_stuckTwo), findsOneWidget);
      expect(find.textContaining('reached the server'), findsNothing);
    });

    testWidgets('says both, stuck first', (tester) async {
      await ask(tester);

      expect(
        tester.getRect(find.text(_stuckTwo)).bottom,
        lessThan(tester.getRect(find.text(_waitingThree)).top),
      );
    });

    testWidgets('says one of each in the singular', (tester) async {
      await ask(tester, unsent: (waiting: 1, stuck: 1));

      expect(find.text(_stuckOne), findsOneWidget);
      expect(find.text(_waitingOne), findsOneWidget);
    });
  });

  group('what it offers', () {
    testWidgets('offers Review only with something stuck and canReview', (
      tester,
    ) async {
      for (final (stuck, canReview, offered) in [
        (2, true, true),
        (2, false, false),
        (0, true, false),
        (0, false, false),
      ]) {
        await ask(
          tester,
          unsent: (waiting: 3, stuck: stuck),
          canReview: canReview,
        );

        routeNameNode(tester, 'Sign out with unsent changes?');
        expect(
          review,
          offered ? findsOneWidget : findsNothing,
          reason: 'stuck $stuck, canReview $canReview',
        );
        expect(find.byKey(SignOutUnsentDialog.cancelKey), findsOneWidget);
        expect(find.byKey(SignOutUnsentDialog.signOutKey), findsOneWidget);
        await tester.tap(find.byKey(SignOutUnsentDialog.cancelKey));
        await tester.pumpAndSettle();
      }
    });

    testWidgets('Cancel, Review, Sign out, in that order, and Sign out is '
        'not in the error colour', (tester) async {
      await ask(tester);

      final buttons = tester
          .widgetList<TextButton>(
            find.descendant(of: dialog, matching: find.byType(TextButton)),
          )
          .toList();
      expect(
        [for (final button in buttons) button.key],
        const [
          SignOutUnsentDialog.cancelKey,
          SignOutUnsentDialog.reviewKey,
          SignOutUnsentDialog.signOutKey,
        ],
      );
      expect(find.text('Cancel'), findsOneWidget);
      expect(find.text('Review'), findsOneWidget);
      final signOut = find.text('Sign out');
      expect(signOut, findsOneWidget);
      // As drawn, whether a style or the theme chose it.
      final label = tester.widget<RichText>(
        find.descendant(of: signOut, matching: find.byType(RichText)),
      );
      expect(label.text.style?.color, isNotNull);
      expect(
        label.text.style?.color,
        isNot(Theme.of(tester.element(signOut)).colorScheme.error),
      );
    });
  });

  group('what it answers', () {
    for (final (key, choice) in [
      (SignOutUnsentDialog.cancelKey, SignOutChoice.cancel),
      (SignOutUnsentDialog.reviewKey, SignOutChoice.review),
      (SignOutUnsentDialog.signOutKey, SignOutChoice.signOut),
    ]) {
      testWidgets('its button answers ${choice.name}', (tester) async {
        await ask(tester);

        await tester.tap(find.byKey(key));
        await tester.pumpAndSettle();

        expect(dialog, findsNothing);
        expect(answers, [choice]);
      });
    }

    testWidgets('the barrier answers cancel', (tester) async {
      await ask(tester);

      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();

      expectCancelled();
    });

    testWidgets('Back answers cancel', (tester) async {
      await ask(tester);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expectCancelled();
    });

    testWidgets('a closed question gives focus back to what asked it', (
      tester,
    ) async {
      await tester.pumpWidget(harness(unsent: (waiting: 3, stuck: 2)));

      await expectFocusReturnsAfterDialog(
        tester,
        opener: find.byKey(_askKey),
        dismiss: () => tester.binding.handlePopRoute(),
      );
    });
  });

  group('when the session ends', () {
    // Each test makes its own, so its listeners run on that test's clock.
    testWidgets('closes and answers cancel', (tester) async {
      final ended = Completer<void>();
      await ask(tester, sessionEnded: ended.future);
      expect(dialog, findsOneWidget);

      ended.complete();
      await tester.pumpAndSettle();

      expectCancelled();
      expect(find.byKey(_askKey), findsOneWidget);
    });

    testWidgets('gives focus back to what asked', (tester) async {
      final ended = Completer<void>();
      await tester.pumpWidget(
        harness(unsent: (waiting: 3, stuck: 2), sessionEnded: ended.future),
      );

      await expectFocusReturnsAfterDialog(
        tester,
        opener: find.byKey(_askKey),
        dismiss: () async => ended.complete(),
      );
      expectCancelled();
    });

    testWidgets('before it was asked, it closes and answers cancel', (
      tester,
    ) async {
      final ended = Completer<void>()..complete();
      await ask(tester, sessionEnded: ended.future);

      expectCancelled();
      expect(find.byKey(_askKey), findsOneWidget);
    });

    testWidgets('with an error, it closes and answers cancel', (tester) async {
      final ended = Completer<void>();
      await ask(tester, sessionEnded: ended.future);

      ended.completeError(StateError('the stream failed'));
      await tester.pumpAndSettle();

      expectCancelled();
    });

    testWidgets('with an error before its first frame, it closes and answers '
        'cancel', (tester) async {
      final ended = Completer<void>();
      await tester.pumpWidget(
        harness(unsent: (waiting: 3, stuck: 2), sessionEnded: ended.future),
      );
      await tester.tap(find.byKey(_askKey));

      ended.completeError(StateError('the stream failed'));
      await tester.pumpAndSettle();

      expectCancelled();
    });

    testWidgets('a late Sign out answers cancel', (tester) async {
      final ended = Completer<void>();
      await ask(tester, sessionEnded: ended.future);

      // No frame between the two: the dialog is still there to be tapped.
      ended.complete();
      await tester.idle();
      expect(dialog, findsOneWidget);
      await tester.tap(find.byKey(SignOutUnsentDialog.signOutKey));
      await tester.pumpAndSettle();

      expectCancelled();
      expect(find.byKey(_askKey), findsOneWidget);
    });

    testWidgets('a session that ends after an answer pops nothing else', (
      tester,
    ) async {
      final ended = Completer<void>();
      await ask(tester, sessionEnded: ended.future);
      await tester.tap(review);
      await tester.pumpAndSettle();
      await pushPage(tester);

      ended.complete();
      await tester.pumpAndSettle();

      expect(find.text('Another page'), findsOneWidget);
      expect(answers, [SignOutChoice.review]);
    });

    testWidgets('a session that ends as an answer fades the dialog out pops '
        'nothing else', (tester) async {
      final ended = Completer<void>();
      await ask(tester, sessionEnded: ended.future);
      await tester.tap(review);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(dialog, findsOneWidget);

      ended.complete();
      await tester.pumpAndSettle();

      expect(dialog, findsNothing);
      expect(find.byKey(_askKey), findsOneWidget);
      expect(answers, [SignOutChoice.review]);
    });

    testWidgets('a route over the dialog stays', (tester) async {
      final ended = Completer<void>();
      await ask(tester, sessionEnded: ended.future);
      await pushPage(tester);

      ended.complete();
      await tester.pumpAndSettle();

      expectCancelled();
      expect(find.text('Another page'), findsOneWidget);
    });

    testWidgets('a pop to the first page in the same turn is enough', (
      tester,
    ) async {
      final ended = Completer<void>();
      await ask(tester, sessionEnded: ended.future);

      ended.complete();
      navigator(tester).popUntil((route) => route.isFirst);
      await tester.pumpAndSettle();

      expectCancelled();
      expect(find.byKey(_askKey), findsOneWidget);
    });

    testWidgets('a removal in the same turn is enough', (tester) async {
      final ended = Completer<void>();
      await ask(tester, sessionEnded: ended.future);

      final route = ModalRoute.of(tester.element(dialog))!;
      ended.complete();
      navigator(tester).removeRoute(route);
      await tester.pumpAndSettle();

      expectCancelled();
      expect(find.byKey(_askKey), findsOneWidget);
    });

    // A frame that removes the dialog before its own post-frame callback
    // runs, as the shell's modal guard does.
    testWidgets('a removal after the same frame is enough', (tester) async {
      final ended = Completer<void>();
      await ask(tester, sessionEnded: ended.future);

      final route = ModalRoute.of(tester.element(dialog))!;
      tester.binding.addPostFrameCallback((_) {
        if (route.isActive) route.navigator!.removeRoute(route);
      });
      ended.complete();
      await tester.pumpAndSettle();

      expectCancelled();
    });

    testWidgets('during a build, it closes after it', (tester) async {
      final ended = Completer<void>.sync();
      await ask(tester, sessionEnded: ended.future);

      navigator(tester).push(
        PageRouteBuilder<void>(
          opaque: false,
          pageBuilder: (_, _, _) {
            if (!ended.isCompleted) ended.complete();
            return const Text('Another page');
          },
        ),
      );
      await tester.pumpAndSettle();

      expectCancelled();
      expect(find.text('Another page'), findsOneWidget);
    });

    testWidgets('during a navigator update, it closes after it', (
      tester,
    ) async {
      final ended = Completer<void>.sync();
      final observer = _PushObserver();
      await ask(tester, sessionEnded: ended.future, observers: [observer]);

      observer.onPush = ended.complete;
      await pushPage(tester);

      expectCancelled();
      expect(find.text('Another page'), findsOneWidget);
    });

    testWidgets('after the app was torn down, it still answers cancel', (
      tester,
    ) async {
      final ended = Completer<void>();
      await ask(tester, sessionEnded: ended.future);
      await tester.pumpWidget(const SizedBox());

      ended.complete();
      await tester.pump();

      expectCancelled();
    });
  });

  testWidgets('fits 320dp at 2.0 text with both sentences and three actions', (
    tester,
  ) async {
    useViewSize(tester, const Size(320, 480));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await ask(tester);

    expect(tester.takeException(), isNull);
    const screen = Rect.fromLTWH(0, 0, 320, 480);
    // The last sentence's end can be read.
    final waiting = find.text(_waitingThree);
    final scroll = tester
        .state<ScrollableState>(
          find.descendant(of: dialog, matching: find.byType(Scrollable)),
        )
        .position;
    scroll.jumpTo(scroll.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(
      tester.getRect(waiting).bottom,
      lessThanOrEqualTo(
        tester.getRect(find.byKey(SignOutUnsentDialog.cancelKey)).top,
      ),
    );

    for (final key in [
      SignOutUnsentDialog.cancelKey,
      SignOutUnsentDialog.reviewKey,
      SignOutUnsentDialog.signOutKey,
    ]) {
      expect(find.byKey(key).hitTestable(), findsOneWidget, reason: '$key');
      final rect = tester.getRect(find.byKey(key));
      expect(screen.contains(rect.topLeft), isTrue, reason: '$key');
      expect(screen.contains(rect.bottomRight), isTrue, reason: '$key');
    }
    await tester.tap(find.byKey(SignOutUnsentDialog.signOutKey));
    await tester.pumpAndSettle();
    expect(answers, [SignOutChoice.signOut]);
  });

  group('accessibility audit', () {
    Future<void> open(WidgetTester tester) async {
      await tester.tap(find.byKey(_askKey));
      await tester.pumpAndSettle();
      expect(dialog, findsOneWidget);
    }

    for (final (name, unsent) in [
      ('waiting only', (waiting: 3, stuck: 0)),
      ('stuck, with Review', (waiting: 0, stuck: 2)),
      ('both', (waiting: 3, stuck: 2)),
    ]) {
      auditScreen(
        name,
        build: (theme) => harness(theme: theme, unsent: unsent),
        arrange: open,
      );
    }
  });
}
