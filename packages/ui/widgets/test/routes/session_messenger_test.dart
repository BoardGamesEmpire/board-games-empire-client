import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker/leak_tracker.dart' show forceGC;
import 'package:ui/ui.dart';

Future<BuildContext> _pumpHost(
  WidgetTester tester, {
  bool accessibleNavigation = false,
}) async {
  // The view's, which the messenger reads: it sits above the app's builder,
  // so the MediaQuery below reaches the Scaffold alone.
  if (accessibleNavigation) {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(accessibleNavigation: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  }
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(accessibleNavigation: accessibleNavigation),
        child: child!,
      ),
      home: const Scaffold(body: SizedBox()),
    ),
  );
  return tester.element(find.byType(SizedBox));
}

SnackBarAction _undo() => SnackBarAction(label: 'Undo', onPressed: () {});

/// `sessionEnded` for a session that never ends, as an unscoped lease's.
final Future<void> _never = Completer<void>().future;
Future<void> _noEnd() => _never;

/// Settles a bar hidden as it reached the front. The hide waits for a timer
/// (see `SessionMessenger`), and one started in the frame that brought the
/// bar there runs at the next pump, which `pumpAndSettle` doesn't ask for
/// once nothing is animating.
Future<void> _settleHide(WidgetTester tester) async {
  await tester.pumpAndSettle();
  await tester.pump();
  await tester.pumpAndSettle();
}

/// A session a test ends by hand: [live] for `sessionIsLive`, [ended] for
/// `sessionEnded`. `sync` tells [ended]'s listeners inside [end], as a lease
/// whose completer is synchronous does.
final class _Session {
  _Session({bool sync = false})
    : _ended = sync ? Completer<void>.sync() : Completer<void>();

  final Completer<void> _ended;
  bool live = true;

  Future<void> ended() => _ended.future;

  void end() {
    live = false;
    _ended.complete();
  }
}

void main() {
  testWidgets('says a message while the session is live', (tester) async {
    SessionMessenger(sessionIsLive: () => true, sessionEnded: _noEnd)
      ..attach(await _pumpHost(tester))
      ..say('Saved');
    await tester.pump();

    expect(find.text('Saved'), findsOneWidget);
  });

  testWidgets('a new message replaces the one showing', (tester) async {
    SessionMessenger(sessionIsLive: () => true, sessionEnded: _noEnd)
      ..attach(await _pumpHost(tester))
      ..say('First')
      ..say('Second');
    await tester.pumpAndSettle();

    expect(find.text('First'), findsNothing);
    expect(find.text('Second'), findsOneWidget);
  });

  testWidgets('says nothing once the session has ended (#694)', (
    tester,
  ) async {
    var live = true;
    final messenger = SessionMessenger(
      sessionIsLive: () => live,
      sessionEnded: _noEnd,
    )..attach(await _pumpHost(tester));

    live = false;
    messenger.say('Saved');
    await tester.pump();

    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('say with an action shows the action, replacing any bar', (
    tester,
  ) async {
    var pressed = 0;
    SessionMessenger(sessionIsLive: () => true, sessionEnded: _noEnd)
      ..attach(await _pumpHost(tester))
      ..say('First')
      ..say(
        'Deleted Home.',
        action: SnackBarAction(label: 'Undo', onPressed: () => pressed++),
        duration: const Duration(seconds: 10),
      );
    await tester.pumpAndSettle();

    expect(find.text('First'), findsNothing);
    expect(find.text('Deleted Home.'), findsOneWidget);
    expect(
      tester.widget<SnackBar>(find.byType(SnackBar)).duration,
      const Duration(seconds: 10),
    );
    await tester.tap(find.widgetWithText(SnackBarAction, 'Undo'));
    expect(pressed, 1);
  });

  testWidgets('say says nothing once the session has ended, action or not', (
    tester,
  ) async {
    var live = true;
    final messenger = SessionMessenger(
      sessionIsLive: () => live,
      sessionEnded: _noEnd,
    )..attach(await _pumpHost(tester));

    live = false;
    messenger
      ..say('Saved')
      ..say(
        'Deleted Home.',
        action: SnackBarAction(label: 'Undo', onPressed: () {}),
      );
    await tester.pump();

    expect(find.byType(SnackBar), findsNothing);
  });

  group('when its session ends (#694, #413)', () {
    for (final screenReader in [false, true]) {
      final variant = screenReader ? ', with a screen reader on' : '';

      testWidgets('the bar it showed is hidden$variant', (tester) async {
        final session = _Session();
        SessionMessenger(
            sessionIsLive: () => session.live,
            sessionEnded: session.ended,
          )
          ..attach(await _pumpHost(tester, accessibleNavigation: screenReader))
          ..say('Deleted Home.', action: _undo());
        await tester.pumpAndSettle();
        expect(find.text('Deleted Home.'), findsOneWidget);

        session.end();
        await tester.pumpAndSettle();

        expect(find.byType(SnackBar), findsNothing);
      });

      testWidgets('a bar still coming in is hidden at once$variant', (
        tester,
      ) async {
        final session = _Session();
        SessionMessenger(
            sessionIsLive: () => session.live,
            sessionEnded: session.ended,
          )
          ..attach(await _pumpHost(tester, accessibleNavigation: screenReader))
          ..say('Deleted Home.', action: _undo());
        await tester.pump();

        // Well before it would have finished coming in.
        session.end();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byType(SnackBar), findsNothing);
      });

      testWidgets('a bar whose session ends before it is first built is never '
          'seen$variant', (tester) async {
        final semantics = tester.ensureSemantics();
        final session = _Session();
        SessionMessenger(
            sessionIsLive: () => session.live,
            sessionEnded: session.ended,
          )
          ..attach(await _pumpHost(tester, accessibleNavigation: screenReader))
          ..say('Deleted Home.', action: _undo());

        // In the same turn: no frame has built the bar yet. With a screen
        // reader on, a bar has no entrance, so its first frame shows it all.
        session.end();
        for (var frame = 0; frame < 20; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(find.semantics.byLabel(RegExp('Deleted Home')), findsNothing);
          expect(find.semantics.byLabel('Undo'), findsNothing);
          expect(find.text('Undo').hitTestable(), findsNothing);
        }
        await tester.pumpAndSettle();

        expect(find.byType(SnackBar), findsNothing);
        semantics.dispose();
      });

      testWidgets('a session that ends in the turn its bar is said, before a '
          'replace in that turn, hides only its own$variant', (tester) async {
        final session = _Session(sync: true);
        final host = await _pumpHost(
          tester,
          accessibleNavigation: screenReader,
        );
        SessionMessenger(
            sessionIsLive: () => session.live,
            sessionEnded: session.ended,
          )
          ..attach(host)
          ..say('Deleted Home.', action: _undo());

        // Neither bar has been built: the session's end hears of the bar
        // before the replace takes it off.
        session.end();
        ScaffoldMessenger.of(host).replaceSnackBar('Later', action: _undo());
        await tester.pumpAndSettle();

        expect(find.text('Deleted Home.'), findsNothing);
        expect(find.text('Later'), findsOneWidget);
      });

      testWidgets('a bar waiting behind another is hidden at the front'
          '$variant', (tester) async {
        final session = _Session();
        final host = await _pumpHost(
          tester,
          accessibleNavigation: screenReader,
        );
        ScaffoldMessenger.of(host).replaceSnackBar('Earlier');
        await tester.pumpAndSettle();
        SessionMessenger(
            sessionIsLive: () => session.live,
            sessionEnded: session.ended,
          )
          ..attach(host)
          ..say('Deleted Home.', action: _undo());

        session.end();
        await _settleHide(tester);

        expect(find.byType(SnackBar), findsNothing);
      });

      testWidgets('a bar shown after it stays$variant', (tester) async {
        final session = _Session();
        final host = await _pumpHost(
          tester,
          accessibleNavigation: screenReader,
        );
        SessionMessenger(
            sessionIsLive: () => session.live,
            sessionEnded: session.ended,
          )
          ..attach(host)
          ..say('Deleted Home.', action: _undo());
        await tester.pumpAndSettle();
        ScaffoldMessenger.of(host).replaceSnackBar('Later', action: _undo());
        await tester.pumpAndSettle();

        session.end();
        await tester.pumpAndSettle();

        expect(find.text('Deleted Home.'), findsNothing);
        expect(find.text('Later'), findsOneWidget);
      });
    }

    // Without a screen reader alone: with one, the replace takes the bar in
    // front off at once, so nothing waits behind it.
    testWidgets('a bar waiting behind another when its session ends is never '
        'seen', (tester) async {
      final semantics = tester.ensureSemantics();
      final session = _Session();
      final host = await _pumpHost(tester);
      ScaffoldMessenger.of(host).replaceSnackBar('Earlier');
      await tester.pumpAndSettle();
      SessionMessenger(
          sessionIsLive: () => session.live,
          sessionEnded: session.ended,
        )
        ..attach(host)
        ..say('Deleted Home.', action: _undo());
      await tester.pump();
      expect(find.text('Earlier'), findsOneWidget);

      session.end();
      // Frame by frame, through the exit of the bar in front and the time
      // this one would take to come in after it. The tree a screen reader is
      // sent, not a render object's own node: the frame that first builds the
      // bar lays it out at no height, and a node with no area is left out.
      for (var frame = 0; frame < 45; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.semantics.byLabel(RegExp('Deleted Home')), findsNothing);
        expect(find.semantics.byLabel('Undo'), findsNothing);
        expect(find.text('Undo').hitTestable(), findsNothing);
      }
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsNothing);
      semantics.dispose();
    });

    for (final screenReader in [false, true]) {
      final variant = screenReader ? ', with a screen reader on' : '';

      testWidgets('a session that ends in the turn another bar replaces its '
          'bar hides only its own$variant', (tester) async {
        final session = _Session(sync: true);
        final host = await _pumpHost(
          tester,
          accessibleNavigation: screenReader,
        );
        SessionMessenger(
            sessionIsLive: () => session.live,
            sessionEnded: session.ended,
          )
          ..attach(host)
          ..say('Deleted Home.', action: _undo());
        await tester.pumpAndSettle();

        // With a screen reader on, the replace takes the bar off the front at
        // once, before its `closed` has told anyone it went.
        session.end();
        ScaffoldMessenger.of(host).replaceSnackBar('Later', action: _undo());
        await tester.pumpAndSettle();

        expect(find.text('Deleted Home.'), findsNothing);
        expect(find.text('Later'), findsOneWidget);
      });
    }

    testWidgets('one bar it showed after another is the one hidden', (
      tester,
    ) async {
      final session = _Session();
      final messenger =
          SessionMessenger(
              sessionIsLive: () => session.live,
              sessionEnded: session.ended,
            )
            ..attach(await _pumpHost(tester))
            ..say('First', action: _undo());
      await tester.pumpAndSettle();
      messenger.say('Second', action: _undo());
      await tester.pumpAndSettle();

      session.end();
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a session that never ends keeps its bar', (tester) async {
      var live = true;
      SessionMessenger(sessionIsLive: () => live, sessionEnded: _noEnd)
        ..attach(await _pumpHost(tester))
        ..say('Deleted Home.', action: _undo());
      await tester.pumpAndSettle();

      live = false;
      await tester.pumpAndSettle();

      expect(find.text('Deleted Home.'), findsOneWidget);
    });
  });

  testWidgets('says nothing for no message', (tester) async {
    SessionMessenger(sessionIsLive: () => true, sessionEnded: _noEnd)
      ..attach(await _pumpHost(tester))
      ..say(null);
    await tester.pump();

    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('says nothing once the messenger has gone', (tester) async {
    final messenger = SessionMessenger(
      sessionIsLive: () => true,
      sessionEnded: _noEnd,
    )..attach(await _pumpHost(tester));

    await tester.pumpWidget(const SizedBox());
    messenger.say('Saved');

    expect(tester.takeException(), isNull);
  });

  test('says nothing before a messenger is attached', () {
    final messenger = SessionMessenger(
      sessionIsLive: () => true,
      sessionEnded: _noEnd,
    );

    expect(() => messenger.say('Saved'), returnsNormally);
  });

  group('what it holds', () {
    testWidgets('a screen it said a bar for is let go once the bar has '
        'closed, though its session lives on', (tester) async {
      final session = _Session();
      final host = await _pumpHost(tester);

      // Stands for the screen State whose callbacks the messenger holds.
      WeakReference<Object> sayFromAScreen() {
        final screen = Object();
        SessionMessenger(
            sessionIsLive: () => identical(screen, screen) && session.live,
            sessionEnded: session.ended,
          )
          ..attach(host)
          ..say('Saved');
        return WeakReference(screen);
      }

      final screen = sayFromAScreen();
      await tester.pumpAndSettle();
      // The bar times out and closes; the session is still live.
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(find.text('Saved'), findsNothing);
      expect(session.live, isTrue);

      await tester.runAsync(() => forceGC(fullGcCycles: 3));

      expect(screen.target, isNull);
    });

    testWidgets('a bar a later one drops from the queue is let go', (
      tester,
    ) async {
      final session = _Session();
      // The second waits behind the first, which is on its way out, and the
      // third's replace drops it: it never comes in, nor completes `closed`.
      final messenger =
          SessionMessenger(
              sessionIsLive: () => session.live,
              sessionEnded: session.ended,
            )
            ..attach(await _pumpHost(tester))
            ..say('First', action: _undo());
      // Partly in: a bar replaced at its start is gone at once.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      messenger
        ..say('Second', action: _undo())
        ..say('Third', action: _undo());
      await tester.pumpAndSettle();

      expect(find.text('Third'), findsOneWidget);
      expect(messenger.debugHeld, (bars: 1, sessions: 1));
    });

    testWidgets("a bar another messenger's replace drops is let go too", (
      tester,
    ) async {
      final session = _Session();
      final host = await _pumpHost(tester);
      SessionMessenger make() => SessionMessenger(
        sessionIsLive: () => session.live,
        sessionEnded: session.ended,
      )..attach(host);
      final first = make();
      final second = make();

      first.say('First', action: _undo());
      // Partly in: a bar replaced at its start is gone at once.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      first.say('Second', action: _undo());
      second.say('Third', action: _undo());
      await tester.pumpAndSettle();

      expect(find.text('Third'), findsOneWidget);
      expect(first.debugHeld, (bars: 0, sessions: 1));
      expect(second.debugHeld, (bars: 1, sessions: 1));
    });

    testWidgets('a bar a replace straight on the messenger drops from the '
        'queue is let go once its session ends', (tester) async {
      final session = _Session();
      final host = await _pumpHost(tester);
      final messenger = SessionMessenger(
        sessionIsLive: () => session.live,
        sessionEnded: session.ended,
      )..attach(host);

      // Stands for the screen State that the bar's action calls back into.
      WeakReference<Object> sayWaiting() {
        final screen = Object();
        messenger.say(
          'Second',
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () => identical(screen, screen),
          ),
        );
        return WeakReference(screen);
      }

      messenger.say('First', action: _undo());
      // Partly in: a bar replaced at its start is gone at once.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // Waits behind First, on its way out, until a replace said around the
      // messenger drops it: it never comes in, nor completes `closed`.
      final screen = sayWaiting();
      ScaffoldMessenger.of(host).replaceSnackBar('Third');
      await tester.pumpAndSettle();
      expect(find.text('Third'), findsOneWidget);

      session.end();
      await _settleHide(tester);
      await tester.runAsync(() => forceGC(fullGcCycles: 3));

      expect(screen.target, isNull);
      expect(messenger.debugHeld, (bars: 0, sessions: 0));
    });

    testWidgets('a session that has ended is let go, with its bars', (
      tester,
    ) async {
      final session = _Session();
      final messenger =
          SessionMessenger(
              sessionIsLive: () => session.live,
              sessionEnded: session.ended,
            )
            ..attach(await _pumpHost(tester))
            ..say('Deleted', action: _undo());
      await tester.pumpAndSettle();
      expect(messenger.debugHeld, (bars: 1, sessions: 1));

      session.end();
      await _settleHide(tester);

      expect(find.text('Deleted'), findsNothing);
      expect(messenger.debugHeld, (bars: 0, sessions: 0));
    });
  });
}
