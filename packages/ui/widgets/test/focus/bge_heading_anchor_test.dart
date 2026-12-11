import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/ui.dart';

const _title = 'Beneath';
const _overCopy = 'The route that leaves';
const _aboveCopy = 'A route above it';

/// A page with two buttons, and its title, on [heading], named by a
/// [BgeHeadingAnchor] unless [anchored] is false. [opener] is on the first
/// button, which [openerPresent] takes away.
class _Page extends StatelessWidget {
  const _Page({
    required this.heading,
    required this.opener,
    this.anchored = true,
    this.openerPresent,
    this.title = _title,
  });

  final FocusNode heading;
  final FocusNode opener;
  final bool anchored;
  final ValueNotifier<bool>? openerPresent;
  final String title;

  Widget _buttons({required bool withOpener}) => Column(
    children: [
      if (withOpener)
        TextButton(
          focusNode: opener,
          onPressed: () {},
          child: const Text('Open'),
        ),
      TextButton(onPressed: () {}, child: const Text('Another')),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final present = openerPresent;
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: Semantics(
          headingLevel: 1,
          child: anchored
              ? BgeHeadingAnchor(node: heading, child: Text(title))
              : Focus(focusNode: heading, child: Text(title)),
        ),
      ),
      body: present == null
          ? _buttons(withOpener: true)
          : ValueListenableBuilder<bool>(
              valueListenable: present,
              builder: (_, here, _) => _buttons(withOpener: here),
            ),
    );
  }
}

/// What a route over the page shows: a button of its own, which takes
/// focus unless [takesFocus] is false.
class _OverPage extends StatelessWidget {
  const _OverPage({this.copy = _overCopy, this.takesFocus = true, super.key});

  final String copy;
  final bool takesFocus;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: TextButton(
      autofocus: takesFocus,
      onPressed: () {},
      child: Text(copy),
    ),
  );
}

/// A route over the page, with [key] on what it shows. With [takesFocus]
/// false it opens without asking for focus, as a pop-up a pointer opened
/// can.
Route<void> _over({
  required GlobalKey key,
  String copy = _overCopy,
  Duration duration = const Duration(milliseconds: 300),
  bool takesFocus = true,
}) => PageRouteBuilder<void>(
  transitionDuration: duration,
  reverseTransitionDuration: duration,
  requestFocus: takesFocus,
  pageBuilder: (_, _, _) =>
      _OverPage(key: key, copy: copy, takesFocus: takesFocus),
);

void main() {
  late FocusNode heading;
  late FocusNode opener;
  late GlobalKey over;
  final navigator = GlobalKey<NavigatorState>();

  setUp(() {
    heading = FocusNode(debugLabel: 'heading', skipTraversal: true);
    opener = FocusNode(debugLabel: 'opener');
    over = GlobalKey(debugLabel: 'over');
  });
  tearDown(() {
    heading.dispose();
    opener.dispose();
  });

  /// The page, with focus on its first button and the route that will
  /// leave open over it: the button is what the framework gives focus back
  /// to.
  Future<void> pumpOpenedFromTheButton(
    WidgetTester tester, {
    bool anchored = true,
    ValueNotifier<bool>? openerPresent,
    Duration duration = const Duration(milliseconds: 300),
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: _Page(
          heading: heading,
          opener: opener,
          anchored: anchored,
          openerPresent: openerPresent,
        ),
      ),
    );
    opener.requestFocus();
    await tester.pump();
    expect(opener.hasPrimaryFocus, isTrue);
    navigator.currentState!.push(_over(key: over, duration: duration));
    await tester.pumpAndSettle();
    expect(opener.hasPrimaryFocus, isFalse);
  }

  /// Takes the route away as a screen that has nothing left to show does.
  void leave() => handFocusToHeadingBeneath(
    over.currentContext!,
    pop: () => Navigator.of(over.currentContext!).pop(),
  );

  testWidgets('the heading takes focus once the route has gone, not the '
      'control that opened it', (tester) async {
    final semantics = tester.ensureSemantics();
    // Disposed in a finally, not a teardown: flutter_test checks for
    // live handles before teardowns run.
    try {
      await pumpOpenedFromTheButton(tester);

      leave();
      await tester.pumpAndSettle();

      expect(find.text(_overCopy), findsNothing);
      expect(heading.hasPrimaryFocus, isTrue);
      // And a screen reader is told so.
      expect(
        tester
            .getSemantics(find.text(_title))
            .getSemanticsData()
            .flagsCollection
            .isFocused,
        Tristate.isTrue,
      );
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('not before the exit has finished: until then focus is where '
      'the framework gave it back', (tester) async {
    await pumpOpenedFromTheButton(tester);

    leave();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    expect(find.text(_overCopy), findsOneWidget);
    expect(opener.hasPrimaryFocus, isTrue);

    await tester.pumpAndSettle();

    expect(heading.hasPrimaryFocus, isTrue);
  });

  testWidgets('on a page that never had focus, the heading takes it', (
    tester,
  ) async {
    // As a page built beneath a route a link opened.
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        initialRoute: '/over',
        routes: {
          '/': (_) => _Page(heading: heading, opener: opener),
          '/over': (_) => _OverPage(key: over),
        },
      ),
    );
    await tester.pumpAndSettle();

    leave();
    await tester.pumpAndSettle();

    expect(find.text(_overCopy), findsNothing);
    expect(heading.hasPrimaryFocus, isTrue);
  });

  testWidgets('takes focus from where the framework hands it on, when the '
      'control it chose goes during the exit', (tester) async {
    final present = ValueNotifier(true);
    addTearDown(present.dispose);
    await pumpOpenedFromTheButton(tester, openerPresent: present);

    leave();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(opener.hasPrimaryFocus, isTrue);
    present.value = false;
    await tester.pumpAndSettle();

    expect(heading.hasPrimaryFocus, isTrue);
  });

  testWidgets('a route that leaves in no time hands focus on too', (
    tester,
  ) async {
    await pumpOpenedFromTheButton(tester, duration: Duration.zero);

    leave();
    await tester.pumpAndSettle();

    expect(find.text(_overCopy), findsNothing);
    expect(heading.hasPrimaryFocus, isTrue);
  });

  testWidgets('a pop that takes the routes above away first hands focus on '
      'from the lowest', (tester) async {
    await pumpOpenedFromTheButton(tester);
    final above = GlobalKey(debugLabel: 'above');
    navigator.currentState!.push(_over(key: above, copy: _aboveCopy));
    await tester.pumpAndSettle();
    final route = ModalRoute.of(over.currentContext!);

    handFocusToHeadingBeneath(
      over.currentContext!,
      pop: () => navigator.currentState!
        ..popUntil((candidate) => candidate == route)
        ..pop(),
    );
    await tester.pumpAndSettle();

    expect(find.text(_aboveCopy), findsNothing);
    expect(find.text(_overCopy), findsNothing);
    expect(heading.hasPrimaryFocus, isTrue);
  });

  group('what it leaves alone', () {
    testWidgets('focus the user moves during the exit', (tester) async {
      await pumpOpenedFromTheButton(tester);

      leave();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final moved = FocusManager.instance.primaryFocus;
      expect(moved, isNot(same(opener)));
      await tester.pumpAndSettle();

      expect(FocusManager.instance.primaryFocus, same(moved));
    });

    testWidgets('focus the user moves away and back onto the control the '
        'framework chose', (tester) async {
      await pumpOpenedFromTheButton(tester);

      leave();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(opener.hasPrimaryFocus, isFalse);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();

      expect(opener.hasPrimaryFocus, isTrue);
    });

    testWidgets('a page with no anchor, which keeps what the framework gave '
        'back', (tester) async {
      await pumpOpenedFromTheButton(tester, anchored: false);

      leave();
      await tester.pumpAndSettle();

      expect(find.text(_overCopy), findsNothing);
      expect(opener.hasPrimaryFocus, isTrue);
    });

    testWidgets('a pop that takes nothing away, then and when the route '
        'goes by Back later', (tester) async {
      await pumpOpenedFromTheButton(tester);

      handFocusToHeadingBeneath(over.currentContext!, pop: () {});
      await tester.pumpAndSettle();
      expect(find.text(_overCopy), findsOneWidget);
      expect(heading.hasFocus, isFalse);

      navigator.currentState!.pop();
      await tester.pumpAndSettle();

      expect(find.text(_overCopy), findsNothing);
      expect(opener.hasPrimaryFocus, isTrue);
    });

    testWidgets('a page another route has opened over meanwhile, then and '
        'when that route closes', (tester) async {
      await pumpOpenedFromTheButton(tester);

      leave();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // One that asks for no focus, so focus is still where the framework
      // gave it back: only the route over the page says to leave it.
      final above = GlobalKey(debugLabel: 'above');
      navigator.currentState!.push(
        _over(key: above, copy: _aboveCopy, takesFocus: false),
      );
      await tester.pumpAndSettle();

      expect(find.text(_overCopy), findsNothing);
      expect(find.text(_aboveCopy), findsOneWidget);
      expect(opener.hasPrimaryFocus, isTrue);

      navigator.currentState!.pop();
      await tester.pumpAndSettle();

      expect(opener.hasPrimaryFocus, isTrue);
    });

    group('focus on a control outside the navigator', () {
      // As on the app's own bar or rail, around its pages.
      late FocusNode outside;
      late FocusNode beside;

      setUp(() {
        outside = FocusNode(debugLabel: 'outside');
        beside = FocusNode(debugLabel: 'beside');
      });
      tearDown(() {
        outside.dispose();
        beside.dispose();
      });

      /// The route open over the page, with focus on [outside].
      Future<void> pumpWithFocusOutside(WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navigator,
            builder: (context, child) => Column(
              children: [
                Material(
                  child: Row(
                    children: [
                      TextButton(
                        focusNode: outside,
                        onPressed: () {},
                        child: const Text('Outside'),
                      ),
                      TextButton(
                        focusNode: beside,
                        onPressed: () {},
                        child: const Text('Beside'),
                      ),
                    ],
                  ),
                ),
                Expanded(child: child!),
              ],
            ),
            home: _Page(heading: heading, opener: opener),
          ),
        );
        navigator.currentState!.push(_over(key: over));
        await tester.pumpAndSettle();
        outside.requestFocus();
        await tester.pump();
        expect(outside.hasPrimaryFocus, isTrue);
      }

      testWidgets('that stays there', (tester) async {
        await pumpWithFocusOutside(tester);

        leave();
        await tester.pumpAndSettle();

        expect(find.text(_overCopy), findsNothing);
        expect(outside.hasPrimaryFocus, isTrue);
      });

      testWidgets('that moves to another one during the exit', (tester) async {
        // The framework gave nothing back to the page, so this is the first
        // change since the pop. It is not the page's to take either.
        await pumpWithFocusOutside(tester);

        leave();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        beside.requestFocus();
        await tester.pumpAndSettle();

        expect(find.text(_overCopy), findsNothing);
        expect(beside.hasPrimaryFocus, isTrue);
      });

      testWidgets('that the user moves into the page during the exit', (
        tester,
      ) async {
        // The framework gave nothing back to the page, so the first change
        // since the pop is the user's, though it lands on the page, as a
        // click on one of its controls puts it.
        await pumpWithFocusOutside(tester);

        leave();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        opener.requestFocus();
        await tester.pump();
        expect(find.text(_overCopy), findsOneWidget, reason: 'still leaving');
        await tester.pumpAndSettle();

        expect(find.text(_overCopy), findsNothing);
        expect(heading.hasFocus, isFalse);
        expect(opener.hasPrimaryFocus, isTrue);
      });
    });

    testWidgets('a dialog on the navigator above that opens as the route '
        'leaves', (tester) async {
      // As a pop-up on the app's root navigator, over its shell's pages,
      // where the page beneath stays its navigator's current route. The
      // dialog keeps focus on itself: none of its controls asks for it.
      final pages = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: Navigator(
            key: pages,
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (_) => _Page(heading: heading, opener: opener),
            ),
          ),
        ),
      );
      opener.requestFocus();
      await tester.pump();
      pages.currentState!.push(_over(key: over));
      await tester.pumpAndSettle();

      leave();
      navigator.currentState!.push(
        DialogRoute<void>(
          context: navigator.currentContext!,
          builder: (_) => AlertDialog(
            actions: [
              TextButton(onPressed: () {}, child: const Text('Dialog')),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(_overCopy), findsNothing);
      expect(heading.hasFocus, isFalse);
      final dialog = FocusScope.of(tester.element(find.text('Dialog')));
      expect(dialog.hasPrimaryFocus, isTrue);
    });
  });

  testWidgets('puts its node on the heading it goes around', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: _Page(heading: heading, opener: opener),
      ),
    );

    expect(heading.context, isNotNull);
    expect(
      find.ancestor(
        of: find.text(_title),
        matching: find.byWidgetPredicate(
          (widget) => widget is Focus && widget.focusNode == heading,
        ),
      ),
      findsOneWidget,
    );
  });

  testWidgets('a second anchor on the same page fails an assert: one on a '
      'page', (tester) async {
    final second = FocusNode(debugLabel: 'second');
    addTearDown(second.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Column(
          children: [
            // Bounded, so the error the assert builds lays out.
            SizedBox(
              height: 40,
              child: BgeHeadingAnchor(node: heading, child: const Text('One')),
            ),
            SizedBox(
              height: 40,
              child: BgeHeadingAnchor(node: second, child: const Text('Two')),
            ),
          ],
        ),
      ),
    );

    expect(tester.takeException(), isAssertionError);
  });

  testWidgets('a page built again under a new key has one anchor, not two', (
    tester,
  ) async {
    Widget page(String key) => MaterialApp(
      home: KeyedSubtree(
        key: ValueKey(key),
        child: BgeHeadingAnchor(node: heading, child: const Text(_title)),
      ),
    );
    await tester.pumpWidget(page('a'));
    await tester.pumpWidget(page('b'));

    expect(tester.takeException(), isNull);
  });

  testWidgets("asks the page on the leaving route's own navigator, not a "
      'page that is current on another', (tester) async {
    final otherHeading = FocusNode(debugLabel: 'other heading');
    final otherOpener = FocusNode(debugLabel: 'other opener');
    addTearDown(otherHeading.dispose);
    addTearDown(otherOpener.dispose);
    final pages = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        home: Row(
          children: [
            // First in the tree, and so the first anchor.
            Expanded(
              child: Navigator(
                onGenerateRoute: (_) => MaterialPageRoute<void>(
                  builder: (_) => _Page(
                    heading: otherHeading,
                    opener: otherOpener,
                    title: 'Other',
                  ),
                ),
              ),
            ),
            Expanded(
              child: Navigator(
                key: pages,
                onGenerateRoute: (_) => MaterialPageRoute<void>(
                  builder: (_) => _Page(heading: heading, opener: opener),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    pages.currentState!.push(_over(key: over));
    await tester.pumpAndSettle();

    leave();
    await tester.pumpAndSettle();

    expect(find.text(_overCopy), findsNothing);
    expect(otherHeading.hasFocus, isFalse);
    expect(heading.hasPrimaryFocus, isTrue);
  });
}
