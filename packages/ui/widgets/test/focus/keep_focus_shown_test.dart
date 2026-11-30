import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/ui.dart';

void main() {
  late FocusNode area;
  late FocusNode inside;
  late FocusNode second;
  late FocusNode outside;
  late ScrollController scroll;

  setUp(() {
    area = FocusNode(canRequestFocus: false, skipTraversal: true);
    inside = FocusNode();
    second = FocusNode();
    outside = FocusNode();
    scroll = ScrollController();
  });

  tearDown(() {
    area.dispose();
    inside.dispose();
    second.dispose();
    outside.dispose();
    scroll.dispose();
  });

  /// A page whose area, with two controls, is below the view until it is
  /// scrolled to, and whose other control is at its top. [scoped] gives that
  /// one a scope of its own, beside the area's.
  Future<void> pumpPage(
    WidgetTester tester, {
    bool withArea = true,
    bool scoped = false,
    bool on = true,
  }) {
    final other = TextButton(
      focusNode: outside,
      onPressed: () {},
      child: const Text('outside'),
    );
    Widget scopeOf(Widget child) => scoped ? FocusScope(child: child) : child;
    return tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            controller: scroll,
            child: Column(
              children: [
                scopeOf(other),
                const SizedBox(height: 2000),
                if (withArea)
                  scopeOf(
                    Focus(
                      focusNode: area,
                      child: Column(
                        children: [
                          TextButton(
                            focusNode: inside,
                            onPressed: on ? () {} : null,
                            child: const Text('inside'),
                          ),
                          TextButton(
                            focusNode: second,
                            onPressed: () {},
                            child: const Text('second'),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void useHighlight(FocusHighlightStrategy strategy) {
    FocusManager.instance.highlightStrategy = strategy;
    addTearDown(
      () => FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.automatic,
    );
  }

  Future<void> focus(WidgetTester tester, FocusNode node) async {
    node.requestFocus();
    await tester.pump();
    // Whatever put it there, it is out of view now.
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(node.hasPrimaryFocus, isTrue, reason: 'precondition');
  }

  bool shown(WidgetTester tester, String label) {
    final rect = tester.getRect(find.text(label));
    return rect.top >= 0 && rect.bottom <= 600;
  }

  testWidgets('shows the control under the area that has focus, after a frame '
      'it asks for, and moves no focus', (tester) async {
    useHighlight(FocusHighlightStrategy.alwaysTraditional);
    await pumpPage(tester);
    await focus(tester, inside);
    expect(tester.binding.hasScheduledFrame, isFalse);

    keepFocusShownAfterFrame(area);
    expect(tester.binding.hasScheduledFrame, isTrue);
    expect(scroll.offset, 0);
    await tester.pump();
    await tester.pump();

    expect(shown(tester, 'inside'), isTrue);
    expect(inside.hasPrimaryFocus, isTrue);
  });

  testWidgets('scrolls nothing in touch mode', (tester) async {
    useHighlight(FocusHighlightStrategy.alwaysTouch);
    await pumpPage(tester);
    await focus(tester, inside);

    keepFocusShownAfterFrame(area);
    await tester.pump();
    await tester.pump();

    expect(scroll.offset, 0);
  });

  for (final scoped in const [false, true]) {
    testWidgets('scrolls nothing for a user who has gone on from the area'
        '${scoped ? ' to a scope beside it' : ''}', (tester) async {
      useHighlight(FocusHighlightStrategy.alwaysTraditional);
      await pumpPage(tester, scoped: scoped);
      await focus(tester, inside);
      await focus(tester, outside);
      // Out of view, so that showing it would show.
      scroll.jumpTo(scroll.position.maxScrollExtent);
      final before = scroll.offset;

      keepFocusShownAfterFrame(area);
      await tester.pump();
      await tester.pump();

      expect(scroll.offset, before);
    });
  }

  for (final scoped in const [false, true]) {
    testWidgets('leaves focus, and the view, to a hand-off set off before it'
        '${scoped ? ', to a scope beside the area' : ''}', (tester) async {
      useHighlight(FocusHighlightStrategy.alwaysTraditional);
      await pumpPage(tester, scoped: scoped);
      await focus(tester, inside);

      handFocusOnAfterFrame(
        tester.element(find.byType(Scaffold)),
        untouched: inside,
        to: () => outside,
      );
      keepFocusShownAfterFrame(area);
      await tester.pump();
      await tester.pump();

      expect(outside.hasPrimaryFocus, isTrue);
      expect(scroll.offset, 0);
    });
  }

  testWidgets('leaves the view to a hand-off set off after it', (tester) async {
    useHighlight(FocusHighlightStrategy.alwaysTraditional);
    await pumpPage(tester);
    await focus(tester, inside);

    keepFocusShownAfterFrame(area);
    handFocusOnAfterFrame(
      tester.element(find.byType(Scaffold)),
      untouched: inside,
      to: () => outside,
    );
    await tester.pump();
    await tester.pump();

    expect(outside.hasPrimaryFocus, isTrue);
    expect(shown(tester, 'outside'), isTrue);
  });

  testWidgets('leaves focus to a hand-off set off after it for a control the '
      'frame turns off', (tester) async {
    useHighlight(FocusHighlightStrategy.alwaysTraditional);
    await pumpPage(tester);
    await focus(tester, second);
    await focus(tester, inside);

    keepFocusShownAfterFrame(area);
    handFocusOnAfterFrame(
      tester.element(find.byType(Scaffold)),
      untouched: inside,
      to: () => outside,
    );
    await pumpPage(tester, on: false);
    await tester.pump();

    expect(outside.hasPrimaryFocus, isTrue);
  });

  testWidgets('shows the control that has focus now where another under the '
      'area has asked for it', (tester) async {
    useHighlight(FocusHighlightStrategy.alwaysTraditional);
    await pumpPage(tester);
    await focus(tester, inside);

    handFocusOnAfterFrame(
      tester.element(find.byType(Scaffold)),
      untouched: inside,
      to: () => second,
      reveal: FocusReveal.never,
    );
    keepFocusShownAfterFrame(area);
    await tester.pump();
    await tester.pump();

    expect(second.hasPrimaryFocus, isTrue);
    expect(shown(tester, 'inside'), isTrue);
  });

  testWidgets('does nothing once the area has gone', (tester) async {
    useHighlight(FocusHighlightStrategy.alwaysTraditional);
    await pumpPage(tester);
    await focus(tester, inside);

    keepFocusShownAfterFrame(area);
    await pumpPage(tester, withArea: false);
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(scroll.offset, 0);
  });
}
