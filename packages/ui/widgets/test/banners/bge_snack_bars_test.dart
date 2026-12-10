import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/ui.dart';

Future<ScaffoldMessengerState> _pumpHost(WidgetTester tester) async {
  await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
  return tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger));
}

/// Walks the clock past one bar's lifetime in one-second steps.
///
/// Stepped, never one long `pump` and never `pumpAndSettle`, for the reasons
/// on `repeated taps do not stack confirmations` in
/// `feedback_review_screen_test.dart`: a single jump fires the dismiss timer
/// without frames for the exit animation, and `pumpAndSettle` drains a queue
/// of stale bars and reports a clear screen exactly when the bug is present.
Future<void> _pastOneLifetime(WidgetTester tester) async {
  for (var second = 0; second < 8; second++) {
    await tester.pump(const Duration(seconds: 1));
  }
}

void main() {
  group('replaceSnackBar', () {
    testWidgets('shows the message', (tester) async {
      final messenger = await _pumpHost(tester);

      messenger.replaceSnackBar('Saved');
      await tester.pump();

      expect(find.text('Saved'), findsOneWidget);
    });

    testWidgets('calls in a row leave one bar, gone after one lifetime', (
      tester,
    ) async {
      final messenger = await _pumpHost(tester);

      messenger
        ..replaceSnackBar('a')
        ..replaceSnackBar('b')
        ..replaceSnackBar('c');
      await tester.pump();

      expect(find.text('c'), findsOneWidget);
      expect(find.text('a'), findsNothing);
      expect(find.text('b'), findsNothing);

      // `findsOneWidget` above holds whether one bar or three are queued,
      // because only the front of the queue is built. Only walking the clock
      // tells them apart.
      await _pastOneLifetime(tester);

      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('replaces a bar already showing', (tester) async {
      final messenger = await _pumpHost(tester);

      messenger.replaceSnackBar('first');
      await tester.pump(const Duration(seconds: 1));
      messenger.replaceSnackBar('second');

      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(find.text('first'), findsNothing);
      expect(find.text('second'), findsOneWidget);

      await _pastOneLifetime(tester);

      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('carries an action and a duration', (tester) async {
      final messenger = await _pumpHost(tester);
      var pressed = 0;

      messenger.replaceSnackBar(
        'Deleted Home.',
        action: SnackBarAction(label: 'Undo', onPressed: () => pressed++),
        duration: const Duration(seconds: 10),
      );
      // Settled, so the tap lands on the bar once it has come in.
      await tester.pumpAndSettle();

      final bar = tester.widget<SnackBar>(find.byType(SnackBar));
      expect(bar.duration, const Duration(seconds: 10));
      await tester.tap(find.widgetWithText(SnackBarAction, 'Undo'));
      expect(pressed, 1);
    });

    testWidgets('a bar with an action shows its close icon, which dismisses '
        'it without the action', (tester) async {
      final messenger = await _pumpHost(tester);
      var pressed = 0;

      messenger.replaceSnackBar(
        'Deleted Home.',
        action: SnackBarAction(label: 'Undo', onPressed: () => pressed++),
      );
      await tester.pumpAndSettle();

      expect(
        tester.widget<SnackBar>(find.byType(SnackBar)).showCloseIcon,
        isTrue,
      );
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsNothing);
      expect(pressed, 0);
    });

    testWidgets('a bar with no action shows no close icon', (tester) async {
      final messenger = await _pumpHost(tester);

      messenger.replaceSnackBar('Saved');
      await tester.pump();

      expect(find.byIcon(Icons.close), findsNothing);
    });

    testWidgets("with no duration, the bar keeps Flutter's own", (
      tester,
    ) async {
      final messenger = await _pumpHost(tester);

      messenger.replaceSnackBar('Saved');
      await tester.pump();

      expect(
        tester.widget<SnackBar>(find.byType(SnackBar)).duration,
        const SnackBar(content: SizedBox()).duration,
      );
    });
  });
}
