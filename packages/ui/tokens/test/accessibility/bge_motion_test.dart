import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui_tokens/ui_tokens.dart';

void main() {
  Future<BuildContext> pumpWithReducedMotion(
    WidgetTester tester, {
    required bool disableAnimations,
  }) async {
    late BuildContext captured;
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(disableAnimations: disableAnimations),
        child: Builder(
          builder: (context) {
            captured = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    return captured;
  }

  group('BgeMotion', () {
    testWidgets('durationOf passes the standard duration through when the '
        'OS does not request reduced motion', (tester) async {
      final context = await pumpWithReducedMotion(
        tester,
        disableAnimations: false,
      );

      expect(BgeMotion.reduceMotionOf(context), isFalse);
      expect(
        BgeMotion.durationOf(context, BgeTokens.standard.motionMedium),
        BgeTokens.standard.motionMedium,
      );
    });

    testWidgets('durationOf collapses to zero under OS reduced motion', (
      tester,
    ) async {
      final context = await pumpWithReducedMotion(
        tester,
        disableAnimations: true,
      );

      expect(BgeMotion.reduceMotionOf(context), isTrue);
      expect(
        BgeMotion.durationOf(context, BgeTokens.standard.motionMedium),
        Duration.zero,
      );
    });
  });

  group('BgeMotion.chipAnimationStyleOf', () {
    testWidgets('is null without reduced motion', (
      tester,
    ) async {
      final context = await pumpWithReducedMotion(
        tester,
        disableAnimations: false,
      );

      expect(BgeMotion.chipAnimationStyleOf(context), isNull);
    });

    testWidgets('under reduced motion every chip animation is zero', (
      tester,
    ) async {
      final context = await pumpWithReducedMotion(
        tester,
        disableAnimations: true,
      );

      final style = BgeMotion.chipAnimationStyleOf(context)!;
      for (final animation in [
        style.enableAnimation,
        style.selectAnimation,
        style.avatarDrawerAnimation,
        style.deleteDrawerAnimation,
      ]) {
        expect(animation, isNotNull);
        expect(animation!.duration, Duration.zero);
        expect(animation.reverseDuration, Duration.zero);
      }
    });

    // Selects a FilterChip by rebuilding it with `selected: true` (a tap would
    // start an ink splash ticker and mask the result), then looks at 80ms.
    // The chip's `Material` morph (`pressedAnimationDuration`, 75ms) is
    // hard-coded and still runs, so the check is at 80ms, past it (#772).
    Future<bool> tickerRunningAt80msAfterSelecting(
      WidgetTester tester, {
      required bool withStyle,
    }) async {
      final selected = ValueNotifier<bool>(false);
      addTearDown(selected.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: Center(
                child: ValueListenableBuilder<bool>(
                  valueListenable: selected,
                  builder: (context, value, _) => FilterChip(
                    label: const Text('Chip'),
                    selected: value,
                    onSelected: (_) {},
                    chipAnimationStyle: withStyle
                        ? BgeMotion.chipAnimationStyleOf(context)
                        : null,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      selected.value = true;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      return SchedulerBinding.instance.transientCallbackCount > 0;
    }

    testWidgets(
      'a FilterChip selecting under reduced motion has no select or drawer '
      'animation',
      (tester) async {
        expect(
          await tickerRunningAt80msAfterSelecting(tester, withStyle: true),
          isFalse,
        );
      },
    );

    testWidgets('a FilterChip selecting without the style is still animating '
        'at 80ms', (tester) async {
      expect(
        await tickerRunningAt80msAfterSelecting(tester, withStyle: false),
        isTrue,
      );
    });
  });
}
