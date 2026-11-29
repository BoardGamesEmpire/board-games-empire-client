import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/ui.dart';

/// Pins what a page in a nested navigator is told of the routes over the one
/// holding that navigator (#1012).
void main() {
  final root = GlobalKey<NavigatorState>();
  final middle = GlobalKey<NavigatorState>();
  final nested = GlobalKey<NavigatorState>();

  /// What the page was last built with, and how many times it was built.
  late BgeOuterRouteData? data;
  late int builds;

  setUp(() {
    data = null;
    builds = 0;
  });

  Widget page(BuildContext context) {
    data = BgeOuterRoute.maybeOf(context);
    builds++;
    return const Text('page');
  }

  Route<void> Function(RouteSettings) holding(WidgetBuilder builder) =>
      (settings) =>
          MaterialPageRoute<void>(settings: settings, builder: builder);

  /// A page on a navigator nested in a route of the root one.
  Future<void> pumpNested(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      navigatorKey: root,
      home: BgeOuterRoute(
        child: Navigator(key: nested, onGenerateRoute: holding(page)),
      ),
    ),
  );

  /// The same with a navigator between, as a shell inside another has.
  Future<void> pumpTwiceNested(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      navigatorKey: root,
      home: BgeOuterRoute(
        child: Navigator(
          key: middle,
          onGenerateRoute: holding(
            (_) => BgeOuterRoute(
              child: Navigator(key: nested, onGenerateRoute: holding(page)),
            ),
          ),
        ),
      ),
    ),
  );

  void openDialog(GlobalKey<NavigatorState> on) => unawaited(
    showDialog<void>(
      context: on.currentContext!,
      useRootNavigator: on == root,
      builder: (_) => const Text('dialog'),
    ),
  );

  void pushPage(GlobalKey<NavigatorState> on) => on.currentState!.push(
    MaterialPageRoute<void>(builder: (_) => const Text('next')),
  );

  testWidgets('a page with none above it is told nothing', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Builder(builder: page)));

    expect(data, isNull);
  });

  testWidgets('outside any route, nothing covers it', (tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: BgeOuterRoute(child: Builder(builder: page)),
      ),
    );

    expect(data!.current, isTrue);
    expect(data!.above, isNull);
  });

  testWidgets('a pop-up over the route holding the navigator covers it until '
      'it closes', (tester) async {
    await pumpNested(tester);
    expect(data!.current, isTrue);

    openDialog(root);
    await tester.pumpAndSettle();

    // The page's own route doesn't see it.
    expect(
      ModalRoute.isCurrentOf(tester.element(find.text('page'))),
      isTrue,
    );
    expect(data!.current, isFalse);

    root.currentState!.pop();
    await tester.pump();

    // From the pop's start.
    expect(find.text('dialog'), findsOneWidget);
    expect(data!.current, isTrue);
  });

  testWidgets('a route on the nested navigator does not', (tester) async {
    await pumpNested(tester);

    openDialog(nested);
    await tester.pumpAndSettle();

    expect(
      ModalRoute.isCurrentOf(tester.element(find.text('page'))),
      isFalse,
    );
    expect(data!.current, isTrue);
  });

  testWidgets('above follows a page over the route holding the navigator in '
      'and out', (tester) async {
    await pumpNested(tester);
    expect(data!.above!.status, AnimationStatus.dismissed);

    pushPage(root);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(data!.current, isFalse);
    expect(data!.above!.status, AnimationStatus.forward);
    await tester.pumpAndSettle();
    expect(data!.above!.status, AnimationStatus.completed);

    root.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(data!.current, isTrue);
    expect(data!.above!.status, AnimationStatus.reverse);
    await tester.pumpAndSettle();
    expect(data!.above!.status, AnimationStatus.dismissed);
  });

  testWidgets('a page that reads it is rebuilt as the route is covered and '
      'uncovered, and not otherwise', (tester) async {
    // One widget, which rebuilding what holds it doesn't rebuild.
    final navigator = Navigator(key: nested, onGenerateRoute: holding(page));
    Future<void> pump() => tester.pumpWidget(
      MaterialApp(
        navigatorKey: root,
        home: BgeOuterRoute(child: navigator),
      ),
    );
    await pump();
    expect(builds, 1);

    openDialog(root);
    await tester.pumpAndSettle();
    expect(builds, 2);

    root.currentState!.pop();
    await tester.pumpAndSettle();
    expect(builds, 3);

    // Built again, with the route as it was.
    await pump();
    expect(builds, 3);
  });

  group('inside another', () {
    for (final (name, navigator) in [
      ('the outermost route', root),
      ('the route between', middle),
    ]) {
      testWidgets('a pop-up over $name covers the page', (tester) async {
        await pumpTwiceNested(tester);
        expect(data!.current, isTrue);

        openDialog(navigator);
        await tester.pumpAndSettle();
        expect(data!.current, isFalse);

        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expect(data!.current, isTrue);
      });

      testWidgets('above follows a page over $name in and out', (
        tester,
      ) async {
        await pumpTwiceNested(tester);
        expect(data!.above!.isDismissed, isTrue);
        final statuses = <AnimationStatus>[];
        data!.above!.addStatusListener(statuses.add);

        pushPage(navigator);
        await tester.pumpAndSettle();
        expect(data!.current, isFalse);
        expect(data!.above!.value, 1);
        navigator.currentState!.pop();
        await tester.pumpAndSettle();

        expect(data!.current, isTrue);
        expect(data!.above!.value, 0);
        expect(statuses, [
          AnimationStatus.forward,
          AnimationStatus.completed,
          AnimationStatus.reverse,
          AnimationStatus.dismissed,
        ]);
      });
    }

    testWidgets('a page that reads it is rebuilt as either route is covered '
        'and uncovered, and not otherwise', (tester) async {
      // Both hosts are built again at will, over one navigator each, as a
      // shell is at every navigation inside it.
      final rebuild = ValueNotifier(0);
      addTearDown(rebuild.dispose);
      Widget host(Widget navigator) => ListenableBuilder(
        listenable: rebuild,
        builder: (_, _) => BgeOuterRoute(child: navigator),
      );
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: root,
          home: host(
            Navigator(
              key: middle,
              onGenerateRoute: holding(
                (_) => host(
                  Navigator(key: nested, onGenerateRoute: holding(page)),
                ),
              ),
            ),
          ),
        ),
      );
      var expected = 1;
      expect(builds, expected);

      for (final navigator in [root, middle]) {
        openDialog(navigator);
        await tester.pumpAndSettle();
        expect(builds, ++expected);
        // Covered, and built again as it was.
        rebuild.value++;
        await tester.pumpAndSettle();
        expect(builds, expected);

        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expect(builds, ++expected);
        rebuild.value++;
        await tester.pumpAndSettle();
        expect(builds, expected);
      }
    });

    testWidgets('an above read before the hosts are built again follows the '
        'same routes as one read after', (tester) async {
      final rebuild = ValueNotifier(0);
      addTearDown(rebuild.dispose);
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: root,
          home: BgeOuterRoute(
            child: Navigator(
              key: middle,
              onGenerateRoute: holding(
                (_) => ListenableBuilder(
                  listenable: rebuild,
                  builder: (_, _) => BgeOuterRoute(
                    child: Navigator(
                      key: nested,
                      onGenerateRoute: holding(page),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      Animation<double> read() =>
          BgeOuterRoute.maybeOf(tester.element(find.text('page')))!.above!;
      final before = read();
      final seen = <AnimationStatus>[];
      void see(AnimationStatus status) => seen.add(status);
      before.addStatusListener(see);

      rebuild.value++;
      await tester.pumpAndSettle();
      final after = read();
      expect(after, isNot(same(before)));
      final seenAfter = <AnimationStatus>[];
      void seeAfter(AnimationStatus status) => seenAfter.add(status);
      after.addStatusListener(seeAfter);

      const all = [
        AnimationStatus.forward,
        AnimationStatus.completed,
        AnimationStatus.reverse,
        AnimationStatus.dismissed,
      ];
      pushPage(root);
      await tester.pumpAndSettle();
      root.currentState!.pop();
      await tester.pumpAndSettle();
      expect(seen, all);
      expect(seenAfter, all);

      // A listener taken off one leaves the other's on.
      after.removeStatusListener(seeAfter);
      pushPage(root);
      await tester.pumpAndSettle();
      root.currentState!.pop();
      await tester.pumpAndSettle();
      expect(seen, [...all, ...all]);
      expect(seenAfter, all);
    });

    testWidgets('with a page over each, the page is covered, and above is '
        'not dismissed, until both have gone', (tester) async {
      for (final [first, last] in [
        [root, middle],
        [middle, root],
      ]) {
        await pumpTwiceNested(tester);
        pushPage(middle);
        await tester.pumpAndSettle();
        pushPage(root);
        await tester.pumpAndSettle();
        expect(data!.current, isFalse);
        final statuses = <AnimationStatus>[];
        data!.above!.addStatusListener(statuses.add);

        first.currentState!.pop();
        await tester.pumpAndSettle();
        expect(data!.current, isFalse);
        expect(data!.above!.isDismissed, isFalse);
        expect(statuses, isNot(contains(AnimationStatus.dismissed)));

        last.currentState!.pop();
        await tester.pumpAndSettle();
        expect(data!.current, isTrue);
        expect(data!.above!.isDismissed, isTrue);
        expect(
          statuses.where((status) => status.isDismissed),
          hasLength(1),
        );
      }
    });
  });
}
