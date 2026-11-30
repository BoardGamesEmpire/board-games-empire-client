import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/ui.dart';

late BuildContext _pageContext;

/// A page with two buttons and a third, [gone], that [present] takes away.
Future<void> _pumpPage(
  WidgetTester tester, {
  required FocusNode first,
  required FocusNode second,
  required FocusNode gone,
  required ValueNotifier<bool> present,
}) => tester.pumpWidget(
  MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) {
          _pageContext = context;
          return ValueListenableBuilder<bool>(
            valueListenable: present,
            builder: (_, here, _) => Column(
              children: [
                TextButton(
                  focusNode: first,
                  onPressed: () {},
                  child: const Text('first'),
                ),
                TextButton(
                  focusNode: second,
                  onPressed: () {},
                  child: const Text('second'),
                ),
                if (here)
                  TextButton(
                    focusNode: gone,
                    onPressed: () {},
                    child: const Text('gone'),
                  ),
              ],
            ),
          );
        },
      ),
    ),
  ),
);

void _useHighlight(FocusHighlightStrategy strategy) {
  FocusManager.instance.highlightStrategy = strategy;
  addTearDown(
    () => FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.automatic,
  );
}

void main() {
  late FocusNode first;
  late FocusNode second;
  late FocusNode gone;
  late ValueNotifier<bool> present;

  setUp(() {
    first = FocusNode(debugLabel: 'first');
    second = FocusNode(debugLabel: 'second');
    gone = FocusNode(debugLabel: 'gone');
    present = ValueNotifier(true);
  });
  tearDown(() {
    first.dispose();
    second.dispose();
    gone.dispose();
    present.dispose();
  });

  Future<void> pumpWithFocusOnGone(WidgetTester tester) async {
    await _pumpPage(
      tester,
      first: first,
      second: second,
      gone: gone,
      present: present,
    );
    gone.requestFocus();
    await tester.pump();
    expect(gone.hasPrimaryFocus, isTrue);
  }

  group('handFocusOnAfterFrame', () {
    testWidgets('hands focus on after the frame that takes the control away', (
      tester,
    ) async {
      await pumpWithFocusOnGone(tester);

      present.value = false;
      handFocusOnAfterFrame(_pageContext, to: () => first);
      // Nothing yet: the control still has focus until the frame.
      expect(gone.hasPrimaryFocus, isTrue);
      await tester.pump();

      expect(first.hasPrimaryFocus, isTrue);
    });

    testWidgets('leaves focus the user moved in the meantime', (tester) async {
      await pumpWithFocusOnGone(tester);

      present.value = false;
      handFocusOnAfterFrame(_pageContext, to: () => first);
      second.requestFocus();
      await tester.pump();

      expect(second.hasPrimaryFocus, isTrue);
      expect(first.hasFocus, isFalse);
    });

    testWidgets('takes focus still on the untouched node', (tester) async {
      await pumpWithFocusOnGone(tester);

      // Still on the control as the frame ends, as with an exit animation.
      handFocusOnAfterFrame(_pageContext, untouched: gone, to: () => first);
      await tester.pump();

      expect(first.hasPrimaryFocus, isTrue);
    });

    testWidgets('leaves focus that went to another route', (tester) async {
      await pumpWithFocusOnGone(tester);
      final inDialog = FocusNode(debugLabel: 'in the dialog');
      addTearDown(inDialog.dispose);

      unawaited(
        showDialog<void>(
          context: _pageContext,
          builder: (_) => AlertDialog(
            content: TextButton(
              focusNode: inDialog,
              autofocus: true,
              onPressed: () {},
              child: const Text('in the dialog'),
            ),
          ),
        ),
      );
      // The dialog has taken focus by the time the hand-off's frame ends.
      await tester.pumpAndSettle();
      expect(inDialog.hasPrimaryFocus, isTrue);

      present.value = false;
      handFocusOnAfterFrame(_pageContext, to: () => first);
      await tester.pump();

      expect(inDialog.hasPrimaryFocus, isTrue);
      expect(first.hasFocus, isFalse);
    });

    testWidgets('asks for a frame of its own', (tester) async {
      await pumpWithFocusOnGone(tester);
      await tester.pumpAndSettle();
      expect(tester.binding.hasScheduledFrame, isFalse);

      handFocusOnAfterFrame(_pageContext, to: () => first);

      expect(tester.binding.hasScheduledFrame, isTrue);
    });

    testWidgets('asks nothing of the page once it has left', (tester) async {
      await pumpWithFocusOnGone(tester);
      var asked = false;

      handFocusOnAfterFrame(
        _pageContext,
        to: () {
          asked = true;
          return first;
        },
      );
      await tester.pumpWidget(const SizedBox());

      expect(asked, isFalse);
    });

    testWidgets('null hands nothing on', (tester) async {
      await pumpWithFocusOnGone(tester);
      var asked = 0;

      present.value = false;
      handFocusOnAfterFrame(
        _pageContext,
        to: () {
          asked++;
          return null;
        },
      );
      await tester.pump();

      expect(asked, 1);
      expect(first.hasFocus, isFalse);
      expect(second.hasFocus, isFalse);
    });
  });

  group('reveal', () {
    final targetKey = GlobalKey();

    /// A page whose [target] sits far below the fold, and what scrolls it.
    Future<(FocusNode, ScrollController)> pumpTall(WidgetTester tester) async {
      final scroll = ScrollController();
      final target = FocusNode(debugLabel: 'target');
      addTearDown(scroll.dispose);
      addTearDown(target.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              controller: scroll,
              child: Column(
                children: [
                  const SizedBox(height: 3000),
                  TextButton(
                    key: targetKey,
                    focusNode: target,
                    onPressed: () {},
                    child: const Text('target'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      return (target, scroll);
    }

    /// Whether the target's middle is in the viewport: the reveal brings its
    /// text to the edge, so a button's padding may stay outside.
    bool onScreen(WidgetTester tester) {
      final viewport = tester.getRect(find.byType(SingleChildScrollView));
      return viewport.contains(tester.getCenter(find.byKey(targetKey)));
    }

    final cases = <(FocusReveal, FocusHighlightStrategy, bool)>[
      (FocusReveal.keyboard, FocusHighlightStrategy.alwaysTouch, false),
      (FocusReveal.keyboard, FocusHighlightStrategy.alwaysTraditional, true),
      (FocusReveal.always, FocusHighlightStrategy.alwaysTouch, true),
      (FocusReveal.always, FocusHighlightStrategy.alwaysTraditional, true),
      (FocusReveal.never, FocusHighlightStrategy.alwaysTouch, false),
      (FocusReveal.never, FocusHighlightStrategy.alwaysTraditional, false),
    ];

    for (final (reveal, strategy, shown) in cases) {
      final name =
          '${reveal.name} under ${strategy.name} '
          '${shown ? 'shows' : 'leaves'} the target';

      testWidgets('focusAndShow: $name', (tester) async {
        final (target, scroll) = await pumpTall(tester);
        _useHighlight(strategy);

        focusAndShow(target, reveal: reveal);
        await tester.pumpAndSettle();

        expect(target.hasPrimaryFocus, isTrue);
        expect(scroll.offset > 0, shown);
        expect(onScreen(tester), shown);
      });

      testWidgets('handFocusOnAfterFrame: $name', (tester) async {
        final (target, scroll) = await pumpTall(tester);
        _useHighlight(strategy);

        handFocusOnAfterFrame(
          tester.element(find.byKey(targetKey)),
          reveal: reveal,
          to: () => target,
        );
        await tester.pumpAndSettle();

        expect(target.hasPrimaryFocus, isTrue);
        expect(scroll.offset > 0, shown);
        expect(onScreen(tester), shown);
      });
    }

    for (final (strategy, shown) in [
      (FocusHighlightStrategy.alwaysTouch, false),
      (FocusHighlightStrategy.alwaysTraditional, true),
    ]) {
      testWidgets(
        'shows only for a keyboard by default under ${strategy.name}',
        (
          tester,
        ) async {
          final (target, scroll) = await pumpTall(tester);
          _useHighlight(strategy);

          focusAndShow(target);
          await tester.pumpAndSettle();

          expect(scroll.offset > 0, shown);
        },
      );
    }

    for (final reveal in [FocusReveal.keyboard, FocusReveal.always]) {
      testWidgets('${reveal.name} reveals nothing for a widget that is gone', (
        tester,
      ) async {
        final (target, _) = await pumpTall(tester);
        _useHighlight(FocusHighlightStrategy.alwaysTraditional);
        // The node keeps its context after the widget leaves the tree.
        expect(target.context, isNotNull);
        await tester.pumpWidget(const SizedBox());
        expect(target.context?.mounted, isFalse);

        focusAndShow(target, reveal: reveal);
        await tester.pump();

        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('handFocusOnAfterFrame shows only for a keyboard by default', (
      tester,
    ) async {
      for (final (strategy, shown) in [
        (FocusHighlightStrategy.alwaysTouch, false),
        (FocusHighlightStrategy.alwaysTraditional, true),
      ]) {
        final (target, scroll) = await pumpTall(tester);
        _useHighlight(strategy);

        handFocusOnAfterFrame(
          tester.element(find.byKey(targetKey)),
          to: () => target,
        );
        await tester.pumpAndSettle();

        expect(scroll.offset > 0, shown, reason: strategy.name);
        await tester.pumpWidget(const SizedBox());
      }
    });
  });
}
