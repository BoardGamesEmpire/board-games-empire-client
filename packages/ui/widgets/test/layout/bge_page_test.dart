import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show SemanticsRole, Tristate;

import 'package:bge_test_support/widgets.dart';
import 'package:flutter/foundation.dart'
    show ValueListenable, defaultTargetPlatform;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show DebugSemanticsDumpOrder, RenderAbstractViewport, SemanticsNode;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// A paginated list that grows by a page when a row is tapped.
///
/// Also the worked example of the style-guide rule: `semanticChildCount` tracks
/// what the list currently holds, not a total from the server, so it moves with
/// `_loaded`.
class _GrowingList extends StatefulWidget {
  const _GrowingList();

  @override
  State<_GrowingList> createState() => _GrowingListState();
}

class _GrowingListState extends State<_GrowingList> {
  static const _pageSize = 20;

  int _loaded = _pageSize;

  @override
  Widget build(BuildContext context) => BgePage.slivers(
    title: const Text('paged'),
    semanticChildCount: _loaded,
    slivers: [
      SliverList.builder(
        itemCount: _loaded,
        itemBuilder: (context, index) => SizedBox(
          height: 48,
          child: TextButton(
            onPressed: () => setState(() => _loaded += _pageSize),
            child: Text('row $index'),
          ),
        ),
      ),
    ],
  );
}

/// A text field with a `State` of its own, so a test can tell whether the
/// content under a page's header was built again.
class _StatefulField extends StatefulWidget {
  const _StatefulField();

  @override
  State<_StatefulField> createState() => _StatefulFieldState();
}

class _StatefulFieldState extends State<_StatefulField> {
  @override
  Widget build(BuildContext context) => const TextField();
}

/// The windows a floating button has to leave a list's last row reachable
/// in (#467): a phone, a phone on its side, and a desktop window.
const _windows = <(String, Size)>[
  ('a phone', Size(360, 640)),
  ('a phone on its side', Size(640, 360)),
  ('a desktop window', Size(1024, 768)),
];

/// The button every #467 case floats. Its label is what makes it wide enough
/// to reach over a row at every window above, the desktop one included.
Widget _createButton(VoidCallback onPressed) => FloatingActionButton.extended(
  onPressed: onPressed,
  icon: const Icon(Icons.group_add_outlined),
  label: const Text('Create household'),
);

/// Scrolls the page to its very end, checks the floating button leaves a 16dp
/// gap under the `ListTile` around [lastItem], then taps [lastItem] where the
/// button would reach over it.
///
/// The tap lands on the middle of the horizontal stretch the two share, at
/// the item's mid-height. Aimed at the item's own centre it could miss the
/// button altogether: under the test font a label's glyphs are a full em
/// wide, so a short row's centre sits left of a button at the right edge, and
/// a test that taps there passes without the page reserving anything.
///
/// The tap alone does not pin the reserve either: it lands at the row's
/// mid-height, so any reserve over about 20dp passes it while the bottom of
/// the row is still under the button. The gap is what pins the amount.
Future<void> _tapLastItemUnderTheButton(
  WidgetTester tester, {
  required Finder lastItem,
}) async {
  // The rows are built as they come into view, so the end is known only
  // once it is reached.
  final position = tester
      .state<ScrollableState>(find.byType(Scrollable).first)
      .position;
  double? end;
  while (end != position.maxScrollExtent) {
    end = position.maxScrollExtent;
    position.jumpTo(end);
    await tester.pumpAndSettle();
  }

  final item = tester.getRect(lastItem);
  final button = tester.getRect(find.byType(FloatingActionButton));
  final left = math.max(item.left, button.left);
  final right = math.min(item.right, button.right);
  expect(
    left,
    lessThan(right),
    reason:
        'the item $item and the button $button share no width, so a tap '
        'could never reach the button and this case would pin nothing',
  );

  // The row itself, not the text inside it: the text is only a fraction of
  // the row's height, and it is the row whose bottom edge the button covers.
  final tile = tester.getRect(
    find.ancestor(of: lastItem, matching: find.byType(ListTile)).first,
  );
  expect(
    button.top - tile.bottom,
    greaterThanOrEqualTo(16),
    reason:
        'the button $button should sit at least 16dp clear of the last '
        'row $tile once the page is scrolled to its end',
  );

  await tester.tapAt(Offset((left + right) / 2, item.center.dy));
  await tester.pumpAndSettle();
}

/// Every node in the semantics tree, in the order a screen reader reads them:
/// a viewport lists its slivers' nodes in paint order, which runs the other
/// way.
List<SemanticsNode> _semanticsNodes(WidgetTester tester) {
  final nodes = <SemanticsNode>[];
  void walk(SemanticsNode node) {
    nodes.add(node);
    node
        .debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder)
        .forEach(walk);
  }

  tester.binding.rootPipelineOwner.visitChildren((owner) {
    final root = owner.semanticsOwner?.rootSemanticsNode;
    if (root != null) walk(root);
  });
  return nodes;
}

void main() {
  group('BgePage content width', () {
    testWidgets('constrains the content column on a wide window', (
      tester,
    ) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          // A child that WANTS the full width. Measuring `Text('body')` would
          // measure its ~30px intrinsic width, which is under 480 whether or
          // not the constraint exists — that assertion passed with BgePage's
          // ConstrainedBox deleted entirely, so it tested nothing.
          const BgePage(
            child: SizedBox(
              key: Key('greedy'),
              width: double.infinity,
              height: 20,
            ),
          ),
          size: const Size(2560, 1440),
        ),
      );

      // Unconstrained, a form stretches across the whole monitor and a label
      // ends up a forearm away from its input. Asserted as equality, not a
      // bound: a greedy child should be capped at exactly contentMaxWidth.
      expect(
        tester.getSize(find.byKey(const Key('greedy'))).width,
        BgeTokens.standard.contentMaxWidth,
      );
    });

    testWidgets('is inert on a phone-width window', (tester) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          const BgePage(
            child: SizedBox(
              key: Key('greedy'),
              width: double.infinity,
              height: 20,
            ),
          ),
          size: const Size(360, 800),
        ),
      );

      // 480 is wider than any phone, so the constraint must not bite. Asserted
      // by measuring rather than by "nothing threw": the greedy child should
      // get the whole window minus padding, which also proves the window is
      // actually 360 wide — the earlier version set only `MediaQueryData.size`
      // and silently ran at the 800px default.
      final padding = BgeTokens.standard.spaceLg * 2;
      expect(
        tester.getSize(find.byKey(const Key('greedy'))).width,
        360 - padding,
      );
    });

    testWidgets('gives a pane-width page the wider measure', (tester) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          const BgePage(
            width: BgePageWidth.pane,
            child: SizedBox(
              key: Key('greedy'),
              width: double.infinity,
              height: 20,
            ),
          ),
          size: const Size(2560, 1440),
        ),
      );

      // A list row is a label plus a trailing control, not a line of prose, so
      // it reads badly squeezed to the 480 form measure. Still capped, though:
      // the whole point is that no surface stretches across the monitor.
      expect(
        tester.getSize(find.byKey(const Key('greedy'))).width,
        BgeTokens.standard.paneMaxWidth,
      );
    });

    testWidgets('BgePageWidth.wide caps the content at wideMaxWidth', (
      tester,
    ) async {
      // For a list that sets rows side by side in a wide window (#949): wider
      // than the pane measure, and still capped short of the monitor. On a
      // box page and on a slivers page, whose measure is a gutter instead.
      await tester.pumpWidget(
        hostAtSize(
          tester,
          const BgePage(
            width: BgePageWidth.wide,
            child: SizedBox(
              key: Key('greedy'),
              width: double.infinity,
              height: 20,
            ),
          ),
          size: const Size(2000, 1200),
        ),
      );
      expect(
        tester.getSize(find.byKey(const Key('greedy'))).width,
        BgeTokens.standard.wideMaxWidth,
      );

      await tester.pumpWidget(
        hostAtSize(
          tester,
          const BgePage.slivers(
            width: BgePageWidth.wide,
            slivers: [
              SliverToBoxAdapter(
                child: SizedBox(key: Key('greedy row'), height: 20),
              ),
            ],
          ),
          size: const Size(2000, 1200),
        ),
      );
      expect(
        tester.getSize(find.byKey(const Key('greedy row'))).width,
        BgeTokens.standard.wideMaxWidth,
      );
    });

    testWidgets('is inert on a phone at pane width too', (tester) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          const BgePage(
            width: BgePageWidth.pane,
            child: SizedBox(
              key: Key('greedy'),
              width: double.infinity,
              height: 20,
            ),
          ),
          size: const Size(360, 800),
        ),
      );

      // The cap adapts by being a cap: below it, the content simply fills the
      // window. This is why the variant needs no breakpoint check — see the
      // class doc on why a threshold would have been the wrong primitive.
      final padding = BgeTokens.standard.spaceLg * 2;
      expect(
        tester.getSize(find.byKey(const Key('greedy'))).width,
        360 - padding,
      );
    });
  });

  // ── #231: the footer/FAB exclusion is a real runtime guard ─────────
  //
  // It used to be an `assert`, which compiles away outside debug — so the
  // invariant was unenforced in exactly the builds users run. It is now a
  // throw on the build path, which fires in every build mode.
  //
  // Every invocation below is deliberately **non-const**. A `const`
  // invocation evaluates a constructor `assert` at compile time, so the
  // old check did hold for those — in every build mode, as a compile
  // error. The gap was only ever the non-const call, which is also the
  // shape a real screen uses (`household_list_screen.dart` builds its FAB
  // from widget state). A const invocation could not reach the runtime
  // path being tested here at all.
  //
  // These tests cannot themselves prove the release-mode behaviour: a
  // `flutter test` run always has asserts enabled. What they pin is that
  // the check is reached from `build()` rather than from the constructor,
  // which is what makes it survive to release — the `returnsNormally`
  // case fails if it ever reverts to a constructor assert.

  group('BgePage footer/floatingActionButton exclusion (#231)', () {
    testWidgets('the box constructor rejects both at once', (tester) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage(
            footer: const SizedBox(height: 40),
            floatingActionButton: FloatingActionButton(
              onPressed: () {},
              child: const Icon(Icons.add),
            ),
            child: const Text('body'),
          ),
        ),
      );

      final error = tester.takeException();
      expect(error, isA<FlutterError>());
      expect(error.toString(), contains('Pick one'));
    });

    testWidgets('the slivers constructor rejects both at once', (tester) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage.slivers(
            footer: const SizedBox(height: 40),
            floatingActionButton: FloatingActionButton(
              onPressed: () {},
              child: const Icon(Icons.add),
            ),
            slivers: const [SliverToBoxAdapter(child: Text('body'))],
          ),
        ),
      );

      final error = tester.takeException();
      expect(error, isA<FlutterError>());
      expect(error.toString(), contains('Pick one'));
    });

    test('constructing the widget does not throw — the guard is on build', () {
      // If the check were still a constructor `assert`, this would throw
      // here and the test would fail. Construction has to stay total so the
      // guard can be a release-mode one on the build path.
      expect(
        () => BgePage(
          footer: const SizedBox(height: 40),
          floatingActionButton: FloatingActionButton(
            onPressed: () {},
            child: const Icon(Icons.add),
          ),
          child: const Text('body'),
        ),
        returnsNormally,
      );
    });

    testWidgets('a footer alone still builds', (tester) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          const BgePage(
            footer: SizedBox(key: Key('f'), height: 40),
            child: Text('body'),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('f')), findsOneWidget);
    });

    testWidgets('a floatingActionButton alone still builds', (tester) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          const BgePage(
            floatingActionButton: FloatingActionButton(
              key: Key('fab'),
              onPressed: null,
              child: Icon(Icons.add),
            ),
            child: Text('body'),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('fab')), findsOneWidget);
    });
  });

  group('BgePage footer that gets shorter (#457)', () {
    const rowKey = Key('row');
    const actionKey = Key('action');
    const room = 120.0;

    ScrollPosition pageOf(WidgetTester tester) =>
        tester.state<ScrollableState>(find.byType(Scrollable).first).position;

    /// A page of [rows] 48dp rows in a 400x600 window, with a footer [height]
    /// says the height of, and an action at its foot.
    Future<void> pumpPage(
      WidgetTester tester,
      ValueNotifier<double> height, {
      int rows = 40,
      bool slivers = true,
    }) async {
      addTearDown(height.dispose);
      Widget row(int index) => SizedBox(
        key: index == rows - 1 ? rowKey : null,
        height: 48,
        child: Text('row $index'),
      );
      final footer = ValueListenableBuilder<double>(
        valueListenable: height,
        builder: (context, value, _) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(height: value),
            const SizedBox(key: actionKey, height: 8),
          ],
        ),
      );
      await tester.pumpWidget(
        hostAtSize(
          tester,
          slivers
              ? BgePage.slivers(
                  title: const Text('t'),
                  padding: EdgeInsets.zero,
                  footer: footer,
                  slivers: [
                    SliverList.builder(
                      itemCount: rows,
                      itemBuilder: (_, index) => row(index),
                    ),
                  ],
                )
              : BgePage(
                  title: const Text('t'),
                  padding: EdgeInsets.zero,
                  footer: footer,
                  child: Column(
                    children: [for (var n = 0; n < rows; n++) row(n)],
                  ),
                ),
          size: const Size(400, 600),
        ),
      );
    }

    Future<void> scrollToEnd(WidgetTester tester) async {
      final page = pageOf(tester);
      page.jumpTo(page.maxScrollExtent);
      await tester.pumpAndSettle();
    }

    for (final slivers in [true, false]) {
      final kind = slivers ? 'slivers' : 'box';

      testWidgets('$kind: at the end of the page, nothing on the page moves', (
        tester,
      ) async {
        final height = ValueNotifier<double>(room);
        await pumpPage(tester, height, slivers: slivers);
        await scrollToEnd(tester);
        final before = tester.getRect(find.byKey(rowKey));
        final pixels = pageOf(tester).pixels;

        height.value = 0;
        await tester.pumpAndSettle();

        expect(pageOf(tester).pixels, pixels);
        expect(tester.getRect(find.byKey(rowKey)), before);
      });
    }

    testWidgets('what is left of the footer stays where it was', (
      tester,
    ) async {
      final height = ValueNotifier<double>(room);
      await pumpPage(tester, height);
      await scrollToEnd(tester);
      final before = tester.getRect(find.byKey(actionKey));

      height.value = 0;
      await tester.pumpAndSettle();

      expect(tester.getRect(find.byKey(actionKey)), before);
    });

    testWidgets('the room goes back as the page leaves its end, and the page '
        'follows only the scroll', (tester) async {
      final height = ValueNotifier<double>(room);
      await pumpPage(tester, height);
      await scrollToEnd(tester);
      height.value = 0;
      await tester.pumpAndSettle();
      final view = tester.getSize(find.byType(Scrollable).first).height;
      final pixels = pageOf(tester).pixels;

      pageOf(tester).jumpTo(pixels - 50);
      await tester.pumpAndSettle();

      expect(pageOf(tester).pixels, pixels - 50);
      expect(tester.getSize(find.byType(Scrollable).first).height, view + 50);

      pageOf(tester).jumpTo(pixels - 200);
      await tester.pumpAndSettle();

      expect(pageOf(tester).pixels, pixels - 200);
      expect(tester.getSize(find.byType(Scrollable).first).height, view + room);
    });

    testWidgets('away from the end it goes back at once', (tester) async {
      final height = ValueNotifier<double>(room);
      await pumpPage(tester, height);
      final view = tester.getSize(find.byType(Scrollable).first).height;
      pageOf(tester).jumpTo(300);
      await tester.pumpAndSettle();

      height.value = 0;
      await tester.pumpAndSettle();

      expect(pageOf(tester).pixels, 300);
      expect(tester.getSize(find.byType(Scrollable).first).height, view + room);
    });

    testWidgets('on a page that has not moved it goes back at once', (
      tester,
    ) async {
      final height = ValueNotifier<double>(room);
      await pumpPage(tester, height, rows: 2);
      final view = tester.getSize(find.byType(Scrollable).first).height;

      height.value = 0;
      await tester.pumpAndSettle();

      expect(pageOf(tester).pixels, 0);
      expect(tester.getSize(find.byType(Scrollable).first).height, view + room);
    });

    testWidgets('on a page that can only scroll part of the way, it keeps '
        'what the page would drop by and no more', (tester) async {
      final height = ValueNotifier<double>(room);
      // Enough to scroll by a little less than the footer gives back.
      await pumpPage(tester, height, rows: 10);
      await scrollToEnd(tester);
      final pixels = pageOf(tester).pixels;
      expect(pixels, greaterThan(0));
      expect(pixels, lessThan(room));
      final before = tester.getRect(find.byKey(rowKey));

      height.value = 0;
      await tester.pumpAndSettle();

      expect(pageOf(tester).pixels, pixels);
      expect(tester.getRect(find.byKey(rowKey)), before);

      pageOf(tester).jumpTo(0);
      await tester.pumpAndSettle();
      final window = tester.getSize(find.byType(Scrollable).first).height;
      expect(pageOf(tester).pixels, 0);
      // All of it has gone back: nothing could move now.
      expect(tester.getRect(find.byKey(actionKey)).top, greaterThan(window));
    });

    testWidgets('a footer that gets taller again takes up what it kept first', (
      tester,
    ) async {
      final height = ValueNotifier<double>(room);
      await pumpPage(tester, height);
      await scrollToEnd(tester);
      height.value = 0;
      await tester.pumpAndSettle();
      final view = tester.getSize(find.byType(Scrollable).first).height;
      final pixels = pageOf(tester).pixels;

      height.value = room / 2;
      await tester.pumpAndSettle();

      expect(tester.getSize(find.byType(Scrollable).first).height, view);
      expect(pageOf(tester).pixels, pixels);
    });

    testWidgets('a window too short for what it kept holds it to the cap', (
      tester,
    ) async {
      final height = ValueNotifier<double>(room);
      await pumpPage(tester, height);
      await scrollToEnd(tester);
      height.value = 0;
      await tester.pumpAndSettle();

      await tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage.slivers(
            title: const Text('t'),
            padding: EdgeInsets.zero,
            footer: const SizedBox.shrink(),
            slivers: [
              SliverList.builder(
                itemCount: 40,
                itemBuilder: (_, index) =>
                    SizedBox(height: 48, child: Text('row $index')),
              ),
            ],
          ),
          size: const Size(400, 200),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      // The page's half of a body of 144, under the app bar.
      final view = tester.getSize(find.byType(Scrollable).first).height;
      expect(view, greaterThanOrEqualTo(72));
    });
  });

  group('BgePage footer', () {
    testWidgets('pins the footer while the content scrolls', (tester) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage(
            footer: const SizedBox(key: Key('footer'), height: 40),
            child: Column(children: List.generate(60, (i) => Text('row $i'))),
          ),
          size: const Size(400, 600),
        ),
      );

      final before = tester.getTopLeft(find.byKey(const Key('footer'))).dy;
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -300));
      await tester.pump();

      // A submit button that scrolls away is the failure here: on a long form
      // the action becomes unreachable without hunting for it. The footer sits
      // outside the scroll view, so scrolling must not move it.
      expect(tester.getTopLeft(find.byKey(const Key('footer'))).dy, before);
    });

    testWidgets('holds the footer to the same measure as the content', (
      tester,
    ) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          const BgePage(
            footer: SizedBox(
              key: Key('footer'),
              width: double.infinity,
              height: 40,
            ),
            child: SizedBox(height: 20),
          ),
          size: const Size(2560, 1440),
        ),
      );

      // The footer belongs to the content column, not to the window. Letting
      // it span the monitor would put the submit button somewhere the eye
      // never goes — and would reintroduce the measure as a second literal.
      expect(
        tester.getSize(find.byKey(const Key('footer'))).width,
        BgeTokens.standard.contentMaxWidth,
      );
    });

    testWidgets('takes only the height it needs, not the whole cap', (
      tester,
    ) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage(
            footer: const SizedBox(key: Key('footer'), height: 48),
            child: Column(children: List.generate(40, (i) => Text('row $i'))),
          ),
        ),
      );

      // The cap bounds the footer; it must not size it. Filling the cap
      // would strand a 48dp button in the middle of a 400dp empty band and
      // squeeze the content into the top half of the window.
      final scrollHeight = tester
          .getSize(find.byType(SingleChildScrollView).first)
          .height;
      expect(scrollHeight, greaterThan(800 * 0.75));
    });

    testWidgets('keeps an oversized footer reachable at 200% text scale', (
      tester,
    ) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage(
            title: const Text('t'),
            // A note plus a button — the shape a real confirmation footer
            // takes. At 1.0 it fits; at 2.0 it is taller than the cap.
            footer: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Sending shares your device details with the server '
                  'administrator so they can reproduce the problem.',
                ),
                const BgeGap.md(),
                FilledButton(
                  key: const Key('act'),
                  onPressed: () {},
                  child: const Text('Send report'),
                ),
              ],
            ),
            child: Column(children: List.generate(20, (i) => Text('row $i'))),
          ),
          size: const Size(320, 480),
          textScale: 2,
        ),
      );

      // Capping the footer alone only traded one unreachable region for
      // another: this overflowed by 450px and put the button 400dp below the
      // window, so the action was gone. The footer scrolls within its cap.
      expect(tester.takeException(), isNull);
      await tester.dragUntilVisible(
        find.byKey(const Key('act')),
        find.byType(SingleChildScrollView).last,
        const Offset(0, -50),
      );
      await tester.pumpAndSettle();

      final button = tester.getRect(find.byKey(const Key('act')));
      expect(button.top, greaterThanOrEqualTo(0));
      expect(button.bottom, lessThanOrEqualTo(480));
      await tester.tap(find.byKey(const Key('act')));
    });

    testWidgets('follows the page measure on a pane page', (tester) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          const BgePage(
            width: BgePageWidth.pane,
            // Greedy, like the real thing: BgeSubmitButton defaults to
            // `expand: true`. A footer with no intrinsic width shrink-wraps,
            // exactly as the content column does.
            footer: SizedBox(
              key: Key('footer'),
              width: double.infinity,
              height: 40,
            ),
            child: SizedBox(height: 20),
          ),
          size: const Size(2560, 1440),
        ),
      );

      // The footer follows the page's measure rather than a hardcoded one —
      // a form measure here would sit a narrow button under a wide column.
      expect(
        tester.getSize(find.byKey(const Key('footer'))).width,
        BgeTokens.standard.paneMaxWidth,
      );
    });
  });

  testWidgets('never lets a tall footer starve the content', (tester) async {
    await tester.pumpWidget(
      hostAtSize(
        tester,
        BgePage(
          title: const Text('t'),
          // A footer that wants far more room than the window has. A
          // realistic version is a note plus a button at 200% text scale
          // on a short landscape window.
          footer: const SizedBox(key: Key('footer'), height: 500),
          child: Column(children: List.generate(30, (i) => Text('row $i'))),
        ),
        size: const Size(320, 480),
        textScale: 2,
      ),
    );

    // The footer sits outside the scroll view, so RenderFlex lays it out
    // first with an unbounded main axis and hands Expanded whatever is
    // left — which was zero. That collapses the scroll view and renders
    // the whole page unreachable, the exact failure this widget's scroll
    // guarantee exists to prevent.
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(SingleChildScrollView).first).height,
      greaterThan(0),
    );
  });

  group('BgePage scrolling', () {
    testWidgets('scrolls content that overflows at large text scale', (
      tester,
    ) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage(
            child: Column(children: List.generate(40, (i) => Text('row $i'))),
          ),
          size: const Size(320, 480),
          textScale: 2,
        ),
      );

      // The failure mode this prevents is not cosmetic: without a scroll view,
      // the bottom of a form is permanently unreachable at the 200% text scale
      // the app guarantees.
      expect(tester.takeException(), isNull);
      expect(find.byType(SingleChildScrollView), findsOneWidget);
    });

    testWidgets('scrolls even when the content fits', (tester) async {
      await tester.pumpWidget(
        hostAtSize(tester, const BgePage(child: Text('short'))),
      );

      // Scroll is not opt-in per screen; each new screen re-deciding it is how
      // one of them gets it wrong.
      expect(find.byType(SingleChildScrollView), findsOneWidget);
    });
  });

  group('BgePage chrome', () {
    testWidgets('shows an app bar only when a title is given', (tester) async {
      await tester.pumpWidget(
        hostAtSize(tester, const BgePage(child: Text('b'))),
      );
      expect(find.byType(AppBar), findsNothing);

      await tester.pumpWidget(
        hostAtSize(
          tester,
          const BgePage(title: Text('Settings'), child: Text('b')),
        ),
      );
      expect(find.byType(AppBar), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);
    });

    testWidgets('centers vertically only when asked', (tester) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          const BgePage(centerVertically: true, child: Text('centered')),
        ),
      );

      final center = tester.getCenter(find.text('centered'));
      // Roughly mid-viewport rather than pinned to the top.
      expect(center.dy, greaterThan(200));
      expect(tester.takeException(), isNull);
    });
  });

  // iOS and Android read a node as a heading only when it has a level, so a
  // title with the header flag alone was skipped by a screen reader's heading
  // navigation (#1101).
  group('BgePage title heading (#1101)', () {
    /// Whether AppBar names the route by its title: where the platform reads
    /// a route's name from it.
    bool namesRoute() => switch (defaultTargetPlatform) {
      TargetPlatform.android ||
      TargetPlatform.fuchsia ||
      TargetPlatform.linux ||
      TargetPlatform.windows => true,
      TargetPlatform.iOS || TargetPlatform.macOS => false,
    };

    testWidgets(
      "its title is the page's level-1 heading",
      (tester) async {
        await tester.pumpWidget(
          hostAtSize(
            tester,
            const BgePage(title: Text('Settings'), child: Text('b')),
          ),
        );

        final title = headingNode(tester, 'Settings');
        expect(title.headingLevel, 1);
        expect(title.flagsCollection.isHeader, isTrue);
        expect(title.flagsCollection.namesRoute, namesRoute());
      },
      variant: TargetPlatformVariant.all(),
    );

    testWidgets(
      'a SizedBox with a title in it is still the level-1 heading',
      (tester) async {
        await tester.pumpWidget(
          hostAtSize(
            tester,
            const BgePage(
              title: SizedBox(width: 200, child: Text('Settings')),
              child: Text('b'),
            ),
          ),
        );

        final title = headingNode(tester, 'Settings');
        expect(title.headingLevel, 1);
        expect(title.flagsCollection.isHeader, isTrue);
        expect(title.flagsCollection.namesRoute, namesRoute());
      },
      variant: TargetPlatformVariant.all(),
    );

    testWidgets(
      'a title that parks focus stays one level-1 node',
      (tester) async {
        final node = FocusNode(debugLabel: 'title');
        addTearDown(node.dispose);
        await tester.pumpWidget(
          hostAtSize(
            tester,
            BgePage(
              title: Focus(focusNode: node, child: const Text('API keys')),
              child: const Text('b'),
            ),
          ),
        );
        node.requestFocus();
        await tester.pump();

        // One node carries the level, the header flag and the focus, so the
        // focus and the heading are the same node.
        final title = headingNode(tester, 'API keys');
        expect(title.headingLevel, 1);
        expect(title.flagsCollection.isHeader, isTrue);
        expect(title.flagsCollection.isFocused, Tristate.isTrue);
        expect(title.flagsCollection.namesRoute, namesRoute());
      },
      variant: TargetPlatformVariant.all(),
    );

    testWidgets(
      'an empty title adds no heading',
      (tester) async {
        useViewSize(tester, const Size(400, 800));
        await tester.pumpWidget(
          MaterialApp(
            theme: BgeTheme.light(),
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const BgePage(
                      title: SizedBox.shrink(),
                      child: Text('b'),
                    ),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        expect(find.byType(BackButton), findsOneWidget);
        final headings = [
          for (final data in headingNodes(tester))
            '"${data.label}" (level ${data.headingLevel})',
        ];
        expect(headings, isEmpty);
        // The tree alone can't tell: the framework leaves an empty box's
        // header flag out of the tree, as it is zero-sized. So the app bar
        // is asked, too, not to make the title a heading at all.
        expect(
          tester.widget<AppBar>(find.byType(AppBar)).excludeHeaderSemantics,
          isTrue,
        );
      },
      variant: TargetPlatformVariant.all(),
    );
  });

  // Flutter orders Tab stops by where they are on screen. Content scrolled up
  // under the app bar sits above the back button, and rows scrolled under a
  // floating button or down to a footer sit level with it. Before the page
  // grouped its content, Tab from the last field skipped the back button,
  // Shift+Tab up a scrolled form went to it between every two fields, and the
  // floating button or the footer came up halfway down the page (#50).
  group('BgePage keyboard order (#50)', () {
    const fields = 12;
    final fieldNames = [for (var i = 0; i < fields; i++) 'field $i'];

    /// Pushes [page] over a first page, so its app bar has a back button, in
    /// a window too short for its content.
    Future<void> pushPage(WidgetTester tester, Widget page) async {
      useViewSize(tester, const Size(400, 600));
      await tester.pumpWidget(
        MaterialApp(
          theme: BgeTheme.light(),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  Navigator.of(context)
                      .push(MaterialPageRoute<void>(builder: (_) => page)),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    Widget field(int index) =>
        TextField(decoration: InputDecoration(labelText: 'field $index'));

    testWidgets('a scrolled box page is walked in order both ways, the back '
        'button once', (tester) async {
      final handle = tester.ensureSemantics();
      await pushPage(
        tester,
        BgePage(
          title: const Text('t'),
          child: Column(
            children: [
              for (var i = 0; i < fields; i++) ...[field(i), const BgeGap.xl()],
            ],
          ),
        ),
      );

      await expectTraversable(tester, expectedOrder: ['Back', ...fieldNames]);
      handle.dispose();
    });

    // Few enough fields that the list scrolls but stays built at either end:
    // Tab can't reach a child the list hasn't built (#765, below).
    const builtFields = 8;

    testWidgets('a scrolled slivers page is walked in order both ways, the '
        'back button once', (tester) async {
      final handle = tester.ensureSemantics();
      await pushPage(
        tester,
        BgePage.slivers(
          title: const Text('t'),
          slivers: [
            SliverList.list(
              children: [
                for (var i = 0; i < builtFields; i++) ...[
                  field(i),
                  const BgeGap.xl(),
                ],
              ],
            ),
          ],
        ),
      );
      expect(
        pageScrollOf(tester).position.maxScrollExtent,
        greaterThan(0),
        reason: 'the page scrolls',
      );

      await expectTraversable(
        tester,
        expectedOrder: ['Back', ...fieldNames.take(builtFields)],
      );
      handle.dispose();
    });

    // Here rather than under 'BgePage refresh (#314)', for this group's page
    // and fields.
    testWidgets('with onRefresh, a scrolled slivers page is walked in order '
        'both ways, the back button once (#314)', (tester) async {
      final handle = tester.ensureSemantics();
      await pushPage(
        tester,
        BgePage.slivers(
          title: const Text('t'),
          onRefresh: () async {},
          slivers: [
            SliverList.list(
              children: [
                for (var i = 0; i < builtFields; i++) ...[
                  field(i),
                  const BgeGap.xl(),
                ],
              ],
            ),
          ],
        ),
      );
      expect(find.byType(RefreshIndicator), findsOneWidget);
      expect(
        pageScrollOf(tester).position.maxScrollExtent,
        greaterThan(0),
        reason: 'the page scrolls',
      );

      await expectTraversable(
        tester,
        expectedOrder: ['Back', ...fieldNames.take(builtFields)],
      );
      handle.dispose();
    });

    // Back at the top of a lazily built list, its last children are no
    // longer built, so Shift+Tab from the back button wraps to the last one
    // that is (field 9 of 12 here), not to the list's end. Skipped so the
    // gap stays visible until it is fixed.
    group(
      'Shift+Tab wraps to the end of a lazily built list',
      skip: 'see #765',
      () {
        testWidgets('a long slivers page', (tester) async {
          final handle = tester.ensureSemantics();
          await pushPage(
            tester,
            BgePage.slivers(
              title: const Text('t'),
              slivers: [
                SliverList.list(
                  children: [
                    for (var i = 0; i < fields; i++) ...[
                      field(i),
                      const BgeGap.xl(),
                    ],
                  ],
                ),
              ],
            ),
          );

          await expectTraversable(
            tester,
            expectedOrder: ['Back', ...fieldNames],
          );
          handle.dispose();
        });
      },
    );

    testWidgets('a floating button comes after the content, however far '
        'down the list it floats', (tester) async {
      final handle = tester.ensureSemantics();
      await pushPage(
        tester,
        BgePage.slivers(
          title: const Text('t'),
          floatingActionButton: FloatingActionButton(
            tooltip: 'add',
            onPressed: () {},
            child: const Icon(Icons.add),
          ),
          slivers: [
            SliverList.list(
              children: [
                for (var i = 0; i < fields; i++) ...[
                  field(i),
                  const BgeGap.xl(),
                ],
              ],
            ),
          ],
        ),
      );
      await expectTraversable(
        tester,
        expectedOrder: ['Back', ...fieldNames, 'add'],
      );
      handle.dispose();
    });

    testWidgets('a footer comes after the content', (tester) async {
      final handle = tester.ensureSemantics();
      await pushPage(
        tester,
        BgePage(
          title: const Text('t'),
          footer: TextButton(onPressed: () {}, child: const Text('send')),
          child: Column(
            children: [
              for (var i = 0; i < fields; i++) ...[field(i), const BgeGap.xl()],
            ],
          ),
        ),
      );
      await expectTraversable(
        tester,
        expectedOrder: ['Back', ...fieldNames, 'send'],
      );
      handle.dispose();
    });

    // A footer taller than its cap scrolls, and reaching its last control
    // takes its first up level with the page's content. Without a group of
    // its own, Tab from the last came back to the first rather than wrapping,
    // and Shift+Tab from the first went to the last.
    testWidgets('a scrolled footer is walked in order both ways', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage(
            title: const Text('t'),
            footer: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(onPressed: () {}, child: const Text('first')),
                const Text(
                  'A note long enough to take several lines between the '
                  "footer's two controls, which the cap can't hold with the "
                  'room below it.',
                ),
                const SizedBox(height: 400),
                TextButton(onPressed: () {}, child: const Text('last')),
              ],
            ),
            child: Column(
              children: [
                for (var i = 0; i < 6; i++)
                  TextButton(onPressed: () {}, child: Text('content $i')),
              ],
            ),
          ),
          size: const Size(320, 640),
        ),
      );

      await expectTraversable(
        tester,
        expectedOrder: [
          for (var i = 0; i < 6; i++) 'content $i',
          'first',
          'last',
        ],
      );
      handle.dispose();
    });
  });

  group('BgePage floating button room (#467)', () {
    for (final (label, window) in _windows) {
      testWidgets(
        'on $label, the last item of a slivers page scrolls clear of the '
        'button',
        (tester) async {
          final tapped = <int>[];
          var pressed = 0;
          await tester.pumpWidget(
            hostAtSize(
              tester,
              BgePage.slivers(
                width: BgePageWidth.pane,
                floatingActionButton: _createButton(() => pressed++),
                slivers: [
                  SliverList.builder(
                    itemCount: 20,
                    itemBuilder: (context, index) => ListTile(
                      title: Text('Row $index'),
                      onTap: () => tapped.add(index),
                    ),
                  ),
                ],
              ),
              size: window,
            ),
          );

          await _tapLastItemUnderTheButton(
            tester,
            lastItem: find.text('Row 19'),
          );

          expect(pressed, 0, reason: 'the button took the tap');
          expect(tapped, [19]);
        },
      );

      testWidgets('on $label, the end of a box page scrolls clear of the '
          'button', (tester) async {
        final tapped = <int>[];
        var pressed = 0;
        await tester.pumpWidget(
          hostAtSize(
            tester,
            BgePage(
              floatingActionButton: _createButton(() => pressed++),
              child: Column(
                children: [
                  for (var index = 0; index < 20; index++)
                    ListTile(
                      title: Text('Row $index'),
                      onTap: () => tapped.add(index),
                    ),
                ],
              ),
            ),
            size: window,
          ),
        );

        await _tapLastItemUnderTheButton(tester, lastItem: find.text('Row 19'));

        expect(pressed, 0, reason: 'the button took the tap');
        expect(tapped, [19]);
      });
    }

    testWidgets('a page with no padding of its own still scrolls the last '
        'item clear of the button', (tester) async {
      // The room is a floor on the bottom padding, not an amount added to
      // the default, so a caller's own padding cannot shrink it.
      final tapped = <int>[];
      var pressed = 0;
      await tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage.slivers(
            width: BgePageWidth.pane,
            padding: EdgeInsets.zero,
            floatingActionButton: _createButton(() => pressed++),
            slivers: [
              SliverList.builder(
                itemCount: 20,
                itemBuilder: (context, index) => ListTile(
                  title: Text('Row $index'),
                  onTap: () => tapped.add(index),
                ),
              ),
            ],
          ),
          size: const Size(360, 640),
        ),
      );

      await _tapLastItemUnderTheButton(tester, lastItem: find.text('Row 19'));

      expect(pressed, 0, reason: 'the button took the tap');
      expect(tapped, [19]);
    });

    testWidgets('an empty slivers page keeps its content on screen', (
      tester,
    ) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage.slivers(
            floatingActionButton: _createButton(() {}),
            slivers: const [
              SliverFillRemaining(child: Center(child: Text('Nothing yet'))),
            ],
          ),
          size: const Size(640, 360),
        ),
      );

      // The room is reserved whenever the button is there, rows or not, so
      // an empty state has to survive the extra padding rather than be
      // pushed past the fold by it.
      final viewport = tester.getRect(find.byType(CustomScrollView));
      final text = tester.getRect(find.text('Nothing yet'));
      expect(
        viewport.expandToInclude(text),
        viewport,
        reason: '$text should sit inside the viewport $viewport',
      );
    });
  });

  group('BgePage.slivers', () {
    testWidgets('realizes only the rows near the viewport', (tester) async {
      final built = <int>[];

      await tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage.slivers(
            title: const Text('list'),
            width: BgePageWidth.pane,
            semanticChildCount: 1000,
            slivers: [
              SliverList.builder(
                itemCount: 1000,
                itemBuilder: (context, index) {
                  built.add(index);
                  return SizedBox(height: 48, child: Text('row $index'));
                },
              ),
            ],
          ),
          size: const Size(400, 300),
        ),
      );

      // The laziness half of why this constructor exists. Bounded to a
      // fraction of the list rather than an exact count: realization follows
      // the viewport and the cache extent, so pinning a number would break on
      // any row-height change. A `ListView` shrink-wrapped in `child:` under
      // an unbounded main axis builds all 1000 instead.
      expect(built.length, lessThan(100));
      // The specific claim, not just "fewer than all": a row far past the
      // fold is never touched. `lessThan(100)` alone would also pass for a
      // list that built rows 0-11 and 988-999.
      expect(built, isNot(contains(999)));

      final realizedBefore = built.length;
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -3000));
      await tester.pump();

      // Realization keeps following the viewport rather than happening once at
      // mount — asserted by growth, because the bounds above would also hold
      // for a list that built twelve rows and then stopped working.
      expect(built.length, greaterThan(realizedBefore));
      expect(
        built.fold<int>(-1, (max, i) => i > max ? i : max),
        greaterThan(20),
      );
    });

    testWidgets('stays lazy behind a leading sliver', (tester) async {
      final built = <int>[];

      await tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage.slivers(
            title: const Text('search'),
            width: BgePageWidth.pane,
            semanticChildCount: 500,
            slivers: [
              const SliverToBoxAdapter(
                child: SizedBox(height: 60, child: Text('query field')),
              ),
              SliverList.builder(
                itemCount: 500,
                itemBuilder: (context, index) {
                  built.add(index);
                  return SizedBox(height: 48, child: Text('row $index'));
                },
              ),
              const SliverToBoxAdapter(
                child: SizedBox(height: 60, child: Text('loading more')),
              ),
            ],
          ),
          size: const Size(400, 300),
        ),
      );

      // The shape a paginated search screen actually has: a field above the
      // results and a loading tail below them. Worth its own case because the
      // slivers are wrapped in a SliverMainAxisGroup — a group that measured
      // its children to place them would defeat the laziness the single-sliver
      // case above proves, and nothing else here would notice.
      expect(built.length, lessThan(100));
      expect(find.text('query field'), findsOneWidget);
    });

    testWidgets('puts the collection count on the node that scrolls', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();

      await tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage.slivers(
            title: const Text('list'),
            semanticChildCount: 40,
            slivers: [
              SliverList.builder(
                itemCount: 40,
                itemBuilder: (context, index) =>
                    SizedBox(height: 48, child: Text('row $index')),
              ),
            ],
          ),
          size: const Size(400, 300),
        ),
      );

      // "Item 3 of 40". A CustomScrollView cannot infer this the way
      // `ListView(children:)` does, so the constructor passes it through — and
      // it has to arrive on the node that *scrolls*, because Android's
      // AccessibilityBridge derives CollectionInfo from that node. A count
      // stranded on a non-scrolling node is exactly the regression #191
      // shipped and #210 measured.
      expect(scrollChildCountOnScrollingNode(tester), 40);

      handle.dispose();
    });

    testWidgets('holds a lazily built row to the page measure', (tester) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage.slivers(
            title: const Text('list'),
            width: BgePageWidth.pane,
            semanticChildCount: 100,
            slivers: [
              SliverList.builder(
                itemCount: 100,
                itemBuilder: (context, index) => SizedBox(
                  key: index == 0 ? const Key('greedy') : null,
                  width: double.infinity,
                  height: 48,
                ),
              ),
            ],
          ),
          size: const Size(2560, 1440),
        ),
      );

      // The box path caps its content with a ConstrainedBox around a child it
      // has in hand. The sliver path cannot: it computes a gutter from the
      // constraints and applies SliverPadding, so the cap has to hold for rows
      // that do not exist yet. Equality rather than a bound — a greedy row
      // should stop at exactly the pane measure.
      expect(
        tester.getSize(find.byKey(const Key('greedy'))).width,
        BgeTokens.standard.paneMaxWidth,
      );
    });

    testWidgets('pins a footer over a lazy list at the same measure', (
      tester,
    ) async {
      final built = <int>[];

      await tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage.slivers(
            title: const Text('list'),
            width: BgePageWidth.pane,
            semanticChildCount: 300,
            footer: const SizedBox(
              key: Key('footer'),
              width: double.infinity,
              height: 40,
            ),
            slivers: [
              SliverList.builder(
                itemCount: 300,
                itemBuilder: (context, index) {
                  built.add(index);
                  return SizedBox(
                    // Greedy, so the row reports the cap rather than the
                    // intrinsic width of a label.
                    key: index == 0 ? const Key('greedy') : null,
                    width: double.infinity,
                    height: 48,
                  );
                },
              ),
            ],
          ),
          size: const Size(2560, 1440),
        ),
      );

      // `slivers:` + `footer:` is what FeedbackReviewScreen ships, and the
      // combination is covered nowhere else: the footer branch wraps the
      // content in a LayoutBuilder + Column, so the sliver viewport computes
      // its gutter against the Expanded's constraints rather than against the
      // Scaffold body's.
      //
      // The row is what makes this case see that. A footer's width comes from
      // the footer branch's own ConstrainedBox, which never touches
      // `_sliverContent` — asserted by itself it stays green with the gutter
      // deleted, and it is already covered by 'follows the page measure on a
      // pane page'. So assert the pair, which is the claim in the name: the
      // footer lines up with the lazy content column above it.
      final rowWidth = tester.getSize(find.byKey(const Key('greedy'))).width;
      expect(rowWidth, BgeTokens.standard.paneMaxWidth);
      expect(tester.getSize(find.byKey(const Key('footer'))).width, rowWidth);
      // Laziness has to survive being nested in that Column — an Expanded
      // whose child got an unbounded main axis would realize all 300.
      expect(built.length, lessThan(100));
    });

    testWidgets('follows the count when another page arrives', (tester) async {
      final handle = tester.ensureSemantics();

      await tester.pumpWidget(
        hostAtSize(tester, const _GrowingList(), size: const Size(400, 300)),
      );

      expect(scrollChildCountOnScrollingNode(tester), 20);

      await tester.tap(find.text('row 0'));
      await tester.pump();

      // A paginated list announces what it currently holds, so the count has
      // to survive a rebuild rather than be read once at mount. This is the
      // mechanism the style-guide rule rests on: without it a paginated caller
      // would have no way to report a growing count and would have to pass
      // null, which announces nothing at all.
      expect(scrollChildCountOnScrollingNode(tester), 40);

      handle.dispose();
    });
  });

  group('BgePage.slivers header (#516)', () {
    /// The live regions in the semantics tree, each by its own label: the
    /// text a screen reader announces from it.
    List<String> liveRegions(WidgetTester tester) => [
      for (final node in _semanticsNodes(tester))
        if (node.getSemanticsData().flagsCollection.isLiveRegion)
          node.getSemanticsData().label,
    ];

    bool inTree(WidgetTester tester, String label) => _semanticsNodes(
      tester,
    ).any((node) => node.getSemanticsData().label == label);

    /// A banner as `BgeInlineBanner` builds one: its text merged into the
    /// live region's own node, and its action outside it, where it stays a
    /// control of its own.
    Widget banner(String text) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        MergeSemantics(
          child: Semantics(liveRegion: true, child: Text(text)),
        ),
        TextButton(onPressed: () {}, child: const Text('Dismiss')),
      ],
    );

    /// 200 rows of 48dp, each a button.
    Widget rows() => SliverList.builder(
      itemCount: 200,
      itemBuilder: (context, index) => SizedBox(
        height: 48,
        child: TextButton(onPressed: () {}, child: Text('row $index')),
      ),
    );

    /// A page of [rows] under [header], or with the banner as the first of
    /// its slivers when [asSliver], scrolled ten viewports down.
    Future<void> scrolledFar(
      WidgetTester tester, {
      required ValueListenable<String> text,
      bool asSliver = false,
    }) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        hostAtSize(
          tester,
          ValueListenableBuilder<String>(
            valueListenable: text,
            builder: (context, text, _) => BgePage.slivers(
              title: const Text('list'),
              scrollController: controller,
              header: asSliver ? null : banner(text),
              slivers: [
                if (asSliver) SliverToBoxAdapter(child: banner(text)),
                rows(),
              ],
            ),
          ),
          size: const Size(400, 600),
        ),
      );
      controller.jumpTo(48.0 * 120);
      await tester.pump();
    }

    testWidgets('keeps the header in the semantics tree however far the page '
        'is scrolled, and its live region follows its text', (tester) async {
      final handle = tester.ensureSemantics();
      final text = ValueNotifier('One thing happened');
      addTearDown(text.dispose);

      await scrolledFar(tester, text: text);

      // Ten viewports down, well past the cache extent: the live region's own
      // label, which a screen reader announces, is in the tree, and follows
      // the text.
      expect(liveRegions(tester), ['One thing happened']);
      // Not marked hidden, which Android needs before it announces a live
      // region.
      final live = _semanticsNodes(tester).singleWhere(
        (node) => node.getSemanticsData().flagsCollection.isLiveRegion,
      );
      expect(
        live.getSemanticsData().flagsCollection.isHidden,
        isFalse,
      );
      text.value = 'Another thing happened';
      await tester.pump();
      expect(liveRegions(tester), ['Another thing happened']);
      // Nothing else that far away joins it.
      expect(inTree(tester, 'row 0'), isFalse);
      expect(inTree(tester, 'row 199'), isFalse);

      handle.dispose();
    });

    testWidgets('a banner as the first of the slivers would leave the tree', (
      tester,
    ) async {
      // Why the header is its own slot: the viewport lifts its semantics clip
      // only for a sliver directly under it, and the slivers go in a group.
      final handle = tester.ensureSemantics();
      final text = ValueNotifier('One thing happened');
      addTearDown(text.dispose);

      await scrolledFar(tester, text: text, asSliver: true);

      expect(liveRegions(tester), isEmpty);

      handle.dispose();
    });

    testWidgets('scrolls back to a header that asks to be shown', (
      tester,
    ) async {
      final text = ValueNotifier('One thing happened');
      addTearDown(text.dispose);
      await scrolledFar(tester, text: text);

      await tester.ensureVisible(
        find.text('One thing happened', skipOffstage: false),
      );
      await tester.pumpAndSettle();

      expect(find.text('One thing happened'), findsOneWidget);
      expect(
        tester.getRect(find.text('One thing happened')).top,
        greaterThanOrEqualTo(kToolbarHeight),
      );
    });

    /// A page at [width] on a wide window, with [header] over one button.
    Future<void> pumpPage(
      WidgetTester tester, {
      Widget? header,
      BgePageWidth width = BgePageWidth.form,
    }) => tester.pumpWidget(
      hostAtSize(
        tester,
        BgePage.slivers(
          title: const Text('list'),
          width: width,
          header: header,
          slivers: [
            SliverToBoxAdapter(
              child: TextButton(onPressed: () {}, child: const Text('content')),
            ),
          ],
        ),
        size: const Size(1200, 600),
      ),
    );

    // Wide windows, where the measure leaves a gutter each side (1600 for
    // the wide measure, which spans 1200), and a narrow one, where it leaves
    // none; each way round, with a padding that differs on every side and
    // follows the text direction.
    for (final width in BgePageWidth.values) {
      for (final window in [1600.0, 1200.0, 360.0]) {
        for (final direction in TextDirection.values) {
          testWidgets(
            'on a ${width.name} page ${window.toInt()}dp wide, '
            "${direction.name}, the header takes the content's measure and "
            "the page's top inset, and the bottom inset comes once",
            (tester) async {
              const headerKey = Key('header');
              const contentKey = Key('content');
              final controller = ScrollController();
              addTearDown(controller.dispose);

              Future<void> pump({required bool header}) => tester.pumpWidget(
                hostAtSize(
                  tester,
                  Directionality(
                    textDirection: direction,
                    child: BgePage.slivers(
                      title: const Text('list'),
                      width: width,
                      scrollController: controller,
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        8,
                        16,
                        48,
                        32,
                      ),
                      header: header
                          ? const SizedBox(key: headerKey, height: 40)
                          : null,
                      slivers: const [
                        SliverToBoxAdapter(
                          child: SizedBox(key: contentKey, height: 2000),
                        ),
                      ],
                    ),
                  ),
                  size: Size(window, 600),
                ),
              );

              await pump(header: false);
              final alone = tester.getRect(find.byKey(contentKey));
              final aloneExtent = controller.position.maxScrollExtent;
              // The content takes the measure where the window, less the
              // padding's 56 across, has room for it, and the rest otherwise.
              final measure = width.resolve(BgeTokens.standard);
              expect(alone.width, math.min(measure, window - 56));

              await pump(header: true);
              final header = tester.getRect(find.byKey(headerKey));
              final content = tester.getRect(find.byKey(contentKey));

              expect(header.left, alone.left);
              expect(header.right, alone.right);
              expect(header.top, alone.top);
              expect(content.left, alone.left);
              expect(content.right, alone.right);
              expect(content.top, header.bottom);
              // The page grows by the header alone: the bottom inset is
              // under the content once, and none sits under the header.
              expect(controller.position.maxScrollExtent, aloneExtent + 40);
            },
          );
        }
      }
    }

    testWidgets('a header that comes and goes leaves the content its state '
        'and its focus', (tester) async {
      Future<void> pump(Widget? header) => tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage.slivers(
            title: const Text('list'),
            header: header,
            slivers: const [SliverToBoxAdapter(child: _StatefulField())],
          ),
          size: const Size(400, 600),
        ),
      );

      await pump(null);
      final state = tester.state(find.byType(_StatefulField));
      await tester.tap(find.byType(TextField));
      await tester.pump();
      final focus = FocusManager.instance.primaryFocus;
      expect(focus, isNotNull);

      await pump(const Text('Something happened'));
      expect(tester.state(find.byType(_StatefulField)), same(state));
      expect(FocusManager.instance.primaryFocus, same(focus));

      await pump(null);
      expect(tester.state(find.byType(_StatefulField)), same(state));
      expect(FocusManager.instance.primaryFocus, same(focus));
      expect(focus!.hasPrimaryFocus, isTrue);
    });

    testWidgets('without a header, the page builds the tree it always has', (
      tester,
    ) async {
      await pumpPage(tester);

      expect(find.byType(SliverEnsureSemantics), findsNothing);
      final viewport = tester.widget<CustomScrollView>(
        find.byType(CustomScrollView),
      );
      expect(viewport.slivers, hasLength(1));
      final padding = viewport.slivers.single as SliverPadding;
      const tokens = BgeTokens.standard;
      final gutter = (1200 - 2 * tokens.spaceLg - tokens.contentMaxWidth) / 2;
      expect(
        padding.padding,
        EdgeInsets.all(tokens.spaceLg) +
            EdgeInsets.symmetric(horizontal: gutter),
      );
      expect(padding.child, isA<SliverMainAxisGroup>());
    });

    testWidgets('an empty header adds no semantics node and no height', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpPage(tester);
      final nodes = _semanticsNodes(tester).length;
      final top = tester.getRect(find.byType(TextButton)).top;

      for (final empty in [const SizedBox.shrink(), const Column()]) {
        await pumpPage(tester, header: empty);
        expect(_semanticsNodes(tester), hasLength(nodes), reason: '$empty');
        expect(tester.getRect(find.byType(TextButton)).top, top);
      }

      handle.dispose();
    });

    testWidgets('the header comes before the content, read and tabbed '
        'through', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpPage(tester, header: banner('header'));

      final labels = [
        for (final node in _semanticsNodes(tester))
          node.getSemanticsData().label,
      ];
      expect(labels.indexOf('header'), lessThan(labels.indexOf('content')));
      // The banner's action is its one Tab stop.
      expect(await tabOrder(tester), ['Dismiss', 'content']);

      handle.dispose();
    });
  });

  group('BgePage footer, from the keyboard on a phone (#457)', () {
    Widget row(int index) => SizedBox(height: 48, child: Text('row $index'));

    for (final (constructor, screen) in <(String, Widget)>[
      (
        'box',
        BgePage(
          title: const Text('t'),
          footer: const SizedBox(height: 40),
          child: Column(children: List.generate(60, row)),
        ),
      ),
      (
        'slivers',
        BgePage.slivers(
          title: const Text('t'),
          footer: const SizedBox(height: 40),
          slivers: [
            SliverList.builder(
              itemCount: 60,
              itemBuilder: (context, index) => row(index),
            ),
          ],
        ),
      ),
    ]) {
      testWidgets(
        'the $constructor constructor leaves the route one scroll position, '
        "the page's, so Page Down with focus on the page scrolls it",
        (tester) async {
          await tester.pumpWidget(
            hostAtSize(tester, screen, size: const Size(400, 600)),
          );

          // On Android and iOS a scroll view with no controller of its own
          // attaches to the route's. The footer's scroll view did too, which
          // left the keyboard's page scrolling two positions to choose from.
          final route = PrimaryScrollController.of(
            tester.element(find.byType(Scaffold)),
          );
          final page = tester
              .state<ScrollableState>(find.byType(Scrollable).first)
              .position;
          expect(route.positions, [same(page)]);

          // Focus on the page itself, as it is when a screen opens. With no
          // control focused, Page Down scrolls whatever the route's
          // controller holds.
          expect(FocusManager.instance.primaryFocus, isA<FocusScopeNode>());
          await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(page.pixels, greaterThan(0));
        },
        variant: TargetPlatformVariant.only(TargetPlatform.android),
      );
    }
  });

  group('BgePage.slivers, the rows kept built (#457)', () {
    const rows = 100;
    const footRow = 20;
    Finder rowFinder(int index) =>
        find.byKey(ValueKey<int>(index), skipOffstage: false);

    testWidgets('a control at the foot of the view stays built, and can take '
        'focus, when a footer half the body tall arrives', (tester) async {
      final footer = ValueNotifier<double>(0);
      addTearDown(footer.dispose);
      final control = FocusNode(debugLabel: 'the control at the foot');
      addTearDown(control.dispose);

      await tester.pumpWidget(
        hostAtSize(
          tester,
          ValueListenableBuilder<double>(
            valueListenable: footer,
            builder: (context, height, _) => BgePage.slivers(
              title: const Text('t'),
              // Given on every build: the page builds another tree without
              // one.
              footer: SizedBox(height: height),
              slivers: [
                SliverList.builder(
                  itemCount: rows,
                  itemBuilder: (context, index) => SizedBox(
                    key: ValueKey<int>(index),
                    height: 48,
                    child: TextButton(
                      focusNode: index == footRow ? control : null,
                      onPressed: () {},
                      child: Text('row $index'),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      final scrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        rowFinder(footRow),
        200,
        scrollable: scrollable,
      );
      await Scrollable.ensureVisible(
        tester.element(rowFinder(footRow)),
        alignment: 1,
      );
      await tester.pumpAndSettle();
      final before = tester.getRect(scrollable);
      expect(tester.getRect(rowFinder(footRow)).bottom, before.bottom);

      // Far taller than the cap, so the footer takes half the body.
      footer.value = 10000;
      await tester.pumpAndSettle();

      expect(rowFinder(footRow), findsOneWidget);
      // Well past the default cache below the view, where a list that kept
      // only the default would have let it go.
      final view = tester.getRect(scrollable);
      expect(
        tester.getRect(rowFinder(footRow)).top - view.bottom,
        greaterThan(RenderAbstractViewport.defaultCacheExtent),
      );
      control.requestFocus();
      await tester.pump();
      expect(control.hasPrimaryFocus, isTrue);
    });

    testWidgets('without a footer, only the default cache past the view is '
        'built', (tester) async {
      final built = <int>{};

      await tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage.slivers(
            title: const Text('t'),
            slivers: [
              SliverList.builder(
                itemCount: rows,
                itemBuilder: (context, index) {
                  built.add(index);
                  return SizedBox(
                    key: ValueKey<int>(index),
                    height: 48,
                    child: Text('row $index'),
                  );
                },
              ),
            ],
          ),
        ),
      );

      // The wider cache is for what a footer does to the view. Without one,
      // a list builds no more than it did.
      final view = tester.getRect(find.byType(Scrollable).first);
      final last = built.reduce(math.max);
      expect(
        tester.getRect(rowFinder(last)).top - view.bottom,
        lessThan(RenderAbstractViewport.defaultCacheExtent),
      );
    });
  });

  group('BgePage refresh (#314)', () {
    /// A refresh that runs until [held] completes, and counts its calls.
    ///
    /// Each test makes its own [held] in its body: one made in `setUp`, outside
    /// the test's fake async zone, hangs its pumps.
    late Completer<void> held;
    late int calls;

    setUp(() {
      calls = 0;
    });

    Future<void> refresh() {
      calls++;
      return held.future;
    }

    /// Forty 48dp rows: longer than any window here.
    Widget rows() => SliverList.builder(
      itemCount: 40,
      itemBuilder: (_, index) =>
          SizedBox(height: 48, child: Text('row $index')),
    );

    Future<void> pumpPage(
      WidgetTester tester, {
      Future<void> Function()? onRefresh,
      List<Widget>? slivers,
      ScrollController? scrollController,
    }) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage.slivers(
            title: const Text('t'),
            onRefresh: onRefresh,
            scrollController: scrollController,
            slivers: slivers ?? [rows()],
          ),
          size: const Size(400, 600),
        ),
      );
    }

    /// A touch pull down from the top of the page.
    Future<void> pull(WidgetTester tester) async {
      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(0, 300),
        1000,
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('without onRefresh there is no RefreshIndicator', (
      tester,
    ) async {
      await pumpPage(tester);

      expect(find.byType(RefreshIndicator), findsNothing);
    });

    testWidgets('a pull calls onRefresh once', (tester) async {
      held = Completer<void>();
      await pumpPage(tester, onRefresh: refresh);

      await pull(tester);

      expect(calls, 1);
      held.complete();
      await tester.pumpAndSettle();
    });

    testWidgets('the spinner stays until the Future completes', (
      tester,
    ) async {
      held = Completer<void>();
      await pumpPage(tester, onRefresh: refresh);

      await pull(tester);
      expect(find.byType(RefreshProgressIndicator), findsOneWidget);

      held.complete();
      await tester.pumpAndSettle();
      expect(find.byType(RefreshProgressIndicator), findsNothing);
    });

    testWidgets(
      'a page shorter than the view can still be pulled',
      (tester) async {
        held = Completer<void>();
        // With a controller of its own, as a screen may pass, a scroll view
        // no longer scrolls by default when its content fits.
        final controller = ScrollController();
        addTearDown(controller.dispose);
        await pumpPage(
          tester,
          onRefresh: refresh,
          scrollController: controller,
          slivers: const [SliverToBoxAdapter(child: Text('row'))],
        );
        expect(pageScrollOf(tester).position.maxScrollExtent, 0);

        await pull(tester);

        expect(calls, 1);
        held.complete();
        await tester.pumpAndSettle();
      },
      // A variant rather than setting `debugDefaultTargetPlatformOverride` in
      // the body: the binding checks it is unset before `addTearDown` runs.
      // Android's physics clamp at the top, and macOS's bounce past it.
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.macOS,
        TargetPlatform.linux,
      }),
    );

    testWidgets('the indicator adds no semantics node', (tester) async {
      held = Completer<void>();
      final handle = tester.ensureSemantics();
      await pumpPage(
        tester,
        onRefresh: refresh,
        slivers: const [SliverToBoxAdapter(child: Text('row'))],
      );
      final before = _semanticsNodes(tester).length;

      await pull(tester);
      expect(find.byType(RefreshProgressIndicator), findsOneWidget);

      // Read from the tree, not with `find.bySemanticsLabel`: that reads the
      // node each render object forms, and the spinner still forms one, with
      // the indicator's own "Refresh" label. It just never joins the tree.
      final nodes = [
        for (final node in _semanticsNodes(tester)) node.getSemanticsData(),
      ];
      expect(nodes, hasLength(before));
      expect(
        nodes.map((node) => node.role),
        isNot(contains(SemanticsRole.loadingSpinner)),
      );
      expect(
        nodes.map((node) => node.label),
        isNot(contains(contains('Refresh'))),
      );
      expect(nodes.map((node) => node.label), contains('row'));

      held.complete();
      await tester.pumpAndSettle();
      handle.dispose();
    });

    // While the finger is down, and as a short pull snaps back, the indicator
    // is determinate, which forms a progress-bar node rather than a spinner.
    testWidgets('the indicator adds no semantics node mid-drag or when a '
        'pull is let go short', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpPage(
        tester,
        onRefresh: refresh,
        slivers: const [SliverToBoxAdapter(child: Text('row'))],
      );
      final before = _semanticsNodes(tester).length;

      void expectNoIndicatorNode() {
        expect(find.byType(RefreshProgressIndicator), findsOneWidget);
        final nodes = [
          for (final node in _semanticsNodes(tester)) node.getSemanticsData(),
        ];
        expect(nodes, hasLength(before));
        expect(
          nodes.map((node) => node.role),
          isNot(contains(SemanticsRole.progressBar)),
        );
        expect(
          nodes.map((node) => node.label),
          isNot(contains(contains('Refresh'))),
        );
      }

      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(CustomScrollView)),
      );
      for (var i = 0; i < 5; i++) {
        await gesture.moveBy(const Offset(0, 10));
        await tester.pump();
      }
      expectNoIndicatorNode();

      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expectNoIndicatorNode();

      await tester.pumpAndSettle();
      expect(calls, 0);
      handle.dispose();
    });

    testWidgets('a spinner or a progress bar among the slivers stays in the '
        'semantics tree', (tester) async {
      held = Completer<void>();
      final handle = tester.ensureSemantics();
      await pumpPage(
        tester,
        onRefresh: refresh,
        slivers: const [
          SliverToBoxAdapter(
            child: CircularProgressIndicator(semanticsLabel: 'Loading'),
          ),
          SliverToBoxAdapter(
            child: LinearProgressIndicator(
              value: 0.5,
              semanticsLabel: 'Upload',
            ),
          ),
        ],
      );

      await pull(tester);
      expect(find.byType(RefreshProgressIndicator), findsOneWidget);

      List<String> labelled(SemanticsRole role) => [
        for (final node in _semanticsNodes(tester))
          if (node.getSemanticsData().role == role)
            node.getSemanticsData().label,
      ];
      expect(labelled(SemanticsRole.loadingSpinner), ['Loading']);
      expect(labelled(SemanticsRole.progressBar), ['Upload']);

      // Not settled: the content's spinner never stops.
      held.complete();
      await tester.pump(const Duration(seconds: 1));
      handle.dispose();
    });

    testWidgets("a footer page still pulls and still tracks the page's "
        'scroll', (tester) async {
      held = Completer<void>();
      const rowKey = Key('row');
      const room = 120.0;
      final height = ValueNotifier<double>(room);
      addTearDown(height.dispose);
      await tester.pumpWidget(
        hostAtSize(
          tester,
          BgePage.slivers(
            title: const Text('t'),
            padding: EdgeInsets.zero,
            onRefresh: refresh,
            footer: ValueListenableBuilder<double>(
              valueListenable: height,
              builder: (context, value, _) => SizedBox(height: value),
            ),
            slivers: [
              SliverList.builder(
                itemCount: 40,
                itemBuilder: (_, index) => SizedBox(
                  key: index == 39 ? rowKey : null,
                  height: 48,
                  child: Text('row $index'),
                ),
              ),
            ],
          ),
          size: const Size(400, 600),
        ),
      );

      await pull(tester);
      expect(calls, 1);
      held.complete();
      await tester.pumpAndSettle();

      // The footer keeps the room it gives back only while it hears where
      // the page is, so a page at its end that doesn't move is one whose
      // scroll still reaches the footer through the indicator.
      final page = pageScrollOf(tester).position;
      page.jumpTo(page.maxScrollExtent);
      await tester.pumpAndSettle();
      final before = tester.getRect(find.byKey(rowKey));
      final pixels = page.pixels;

      height.value = 0;
      await tester.pumpAndSettle();

      expect(page.pixels, pixels);
      expect(tester.getRect(find.byKey(rowKey)), before);
    });

    // A trackpad gesture is sent as pan-zoom events, as a trackpad sends it
    // on macOS, not as pointer moves. Measured with Flutter 3.47, it pulls.
    testWidgets(
      'a trackpad pull on macOS',
      (tester) async {
        held = Completer<void>();
        await pumpPage(tester, onRefresh: refresh);

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(CustomScrollView)),
          kind: PointerDeviceKind.trackpad,
        );
        await gesture.moveBy(const Offset(0, 300));
        await gesture.up();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));

        expect(calls, 1);
        held.complete();
        await tester.pumpAndSettle();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );
  });
}
