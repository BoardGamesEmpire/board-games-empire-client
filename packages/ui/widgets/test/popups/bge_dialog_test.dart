import 'dart:async';

import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

const _label = 'Delete key?';
const _deleteKey = Key('delete');

/// The dialog every test opens: an alert as the app's call sites build
/// one, which passes `showBgeDialog`'s label as its own (#762).
Widget _dialog(BuildContext context) => AlertDialog(
  semanticLabel: _label,
  title: const Text(_label),
  // Prose long enough to want more than the reading measure, so the theme's
  // cap is what decides the width.
  content: Text('The key stops working at once. ' * 12),
  actions: [
    TextButton(
      key: _deleteKey,
      onPressed: () => Navigator.of(context).pop('deleted'),
      child: const Text('Delete'),
    ),
  ],
);

/// The app's shape, cut down: a page on a nested navigator, as the
/// navigation shell's pages are (#414), under the app's theme. Reduced
/// motion is the OS's setting as `BgeMotion` reads it, from the
/// [MediaQuery], and a test can switch it while a dialog is open.
class _App {
  /// Made in a test's body, which disposes of [reduceMotion] as it ends.
  _App() {
    addTearDown(reduceMotion.dispose);
  }

  final reduceMotion = ValueNotifier<bool>(false);

  /// A context on the page, under the nested navigator.
  late BuildContext pageContext;

  /// The dialog builder's context, once it has been built.
  BuildContext? dialogContext;

  bool closed = false;
  String? closedWith;

  Future<void> pump(WidgetTester tester, {bool reduceMotion = false}) async {
    this.reduceMotion.value = reduceMotion;
    await tester.pumpWidget(
      ValueListenableBuilder<bool>(
        valueListenable: this.reduceMotion,
        builder: (context, reduce, app) => MediaQuery(
          data: MediaQueryData(disableAnimations: reduce),
          child: app!,
        ),
        child: MaterialApp(
          theme: BgeTheme.light(),
          home: Navigator(
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (context) {
                pageContext = context;
                return const Scaffold(body: Text('page'));
              },
            ),
          ),
        ),
      ),
    );
  }

  /// Opens the dialog from the page by calling [showBgeDialog], as a call
  /// site does. Not by tapping an opener: its ink would still be animating.
  ///
  /// [builder] stands in for [_dialog], as a call site's builder might.
  void open({bool barrierDismissible = true, WidgetBuilder? builder}) {
    closed = false;
    closedWith = null;
    unawaited(
      showBgeDialog<String>(
        pageContext,
        semanticLabel: _label,
        barrierDismissible: barrierDismissible,
        builder: (context) {
          dialogContext = context;
          return (builder ?? _dialog)(context);
        },
      ).then((value) {
        closed = true;
        closedWith = value;
      }),
    );
  }

  /// The dialog's route, while the dialog is built.
  ModalRoute<Object?> get route => ModalRoute.of(dialogContext!)!;
}

/// The ways a dialog is closed: a button in it that pops, a tap on the
/// barrier, Escape, and the system's Back.
enum _Close {
  button('a button'),
  barrier('a barrier tap'),
  escape('Escape'),
  back('Back');

  const _Close(this.description);

  final String description;

  Future<void> on(WidgetTester tester) async {
    switch (this) {
      case _Close.button:
        await tester.tap(find.byKey(_deleteKey));
      case _Close.barrier:
        await tester.tapAt(const Offset(4, 4));
      case _Close.escape:
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      case _Close.back:
        await tester.binding.handlePopRoute();
    }
  }
}

/// Nothing is animating: no ticker is waiting for a frame.
///
/// Not `hasScheduledFrame`. Measured on Flutter 3.47.1, a dialog that opens
/// or closes in no time still asks for one frame after it does, as
/// `showDialog`'s own does with `AnimationStyle.noAnimation`: focus moving
/// into it or back out, applied after the frame that moved it (#762).
void _expectStill() => expect(
  SchedulerBinding.instance.transientCallbackCount,
  0,
  reason: 'a ticker is running, so something is animating',
);

/// Every semantics node in the tree that [test] holds for.
List<SemanticsData> _nodesWhere(
  WidgetTester tester,
  bool Function(SemanticsData data) test,
) {
  final found = <SemanticsData>[];
  void walk(SemanticsNode node) {
    final data = node.getSemanticsData();
    if (test(data)) found.add(data);
    node.visitChildren((child) {
      walk(child);
      return true;
    });
  }

  tester.binding.rootPipelineOwner.visitChildren((owner) {
    final root = owner.semanticsOwner?.rootSemanticsNode;
    if (root != null) walk(root);
  });
  return found;
}

/// The dialog's role node, which the web engine builds its `alertdialog`
/// element from.
SemanticsData _alertDialogNode(WidgetTester tester) {
  final found = _nodesWhere(
    tester,
    (data) => data.role == SemanticsRole.alertDialog,
  );
  expect(found, hasLength(1), reason: 'one alertDialog role node');
  return found.single;
}

/// The nodes that name a route [label]. Each gets an element of its own,
/// with that name, on the web.
List<SemanticsData> _routeNames(WidgetTester tester, String label) =>
    _nodesWhere(
      tester,
      (data) => data.flagsCollection.namesRoute && data.label == label,
    );

void main() {
  group('showBgeDialog', () {
    tearDown(() => debugBgeWebSemanticsOverride = null);

    testWidgets('the route is named once, by its label', (tester) async {
      final app = _App();
      await app.pump(tester);
      app.open();
      await tester.pumpAndSettle();

      // Natively the alert's own label names it, on a node that scopes the
      // route: a screen reader hears it as the dialog arrives, and doesn't
      // stop on it as it reads the dialog through.
      final name = routeNameNode(tester, _label);
      expect(name.flagsCollection.scopesRoute, isTrue);
      // The role node adds no name of its own, which would be read again
      // before the title.
      final role = _alertDialogNode(tester);
      expect(role.flagsCollection.namesRoute, isFalse);
      expect(role.label, isEmpty);
    }, variant: TargetPlatformVariant.all());

    // The web engine names a dialog's element only from that element's own
    // node, so the alert's label, on a node inside it, leaves it unnamed
    // there (#762). Each platform's browser builds the alert its own way.
    testWidgets('on the web the alertdialog element carries the name', (
      tester,
    ) async {
      debugBgeWebSemanticsOverride = true;
      final app = _App();
      await app.pump(tester);
      app.open();
      await tester.pumpAndSettle();

      final role = _alertDialogNode(tester);
      expect(role.flagsCollection.namesRoute, isTrue);
      expect(role.label, _label);
      // The alert's own node keeps the name too, and the web engine gives it
      // an element of its own inside the dialog's, so a browser may read the
      // name twice. Nothing here can take it away without the caller's
      // AlertDialog; no browser has checked it (#482).
      expect(_routeNames(tester, _label), hasLength(2));
    }, variant: TargetPlatformVariant.all());

    for (final close in _Close.values) {
      testWidgets('under reduced motion it opens and closes with no frames, '
          'closed by ${close.description}', (tester) async {
        final app = _App();
        await app.pump(tester, reduceMotion: true);

        app.open();
        await tester.pump();

        _expectStill();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(app.route.animation!.isCompleted, isTrue);

        await close.on(tester);
        await tester.pump();

        _expectStill();
        expect(find.byType(AlertDialog), findsNothing);
        expect(app.closed, isTrue);
      });

      testWidgets('reduced motion switched on while open governs the close, '
          'closed by ${close.description}', (tester) async {
        final app = _App();
        await app.pump(tester);
        app.open();
        await tester.pumpAndSettle();

        app.reduceMotion.value = true;
        await tester.pump();
        await close.on(tester);
        await tester.pump();

        _expectStill();
        expect(find.byType(AlertDialog), findsNothing);
        expect(app.closed, isTrue);
      });
    }

    // The other way round: the close follows the setting it has as it
    // runs, whichever way that changed. Escape, which leaves no ink.
    testWidgets('reduced motion switched off while open lets the close fade', (
      tester,
    ) async {
      final app = _App();
      await app.pump(tester, reduceMotion: true);
      app.open();
      await tester.pumpAndSettle();

      app.reduceMotion.value = false;
      await tester.pump();
      await _Close.escape.on(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(SchedulerBinding.instance.transientCallbackCount, greaterThan(0));
      expect(find.byType(AlertDialog), findsOneWidget);

      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('without reduced motion it fades as showDialog does', (
      tester,
    ) async {
      final app = _App();
      await app.pump(tester);

      app.open();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(SchedulerBinding.instance.transientCallbackCount, greaterThan(0));
      expect(app.route.animation!.value, inExclusiveRange(0, 1));

      await tester.pumpAndSettle();
      await _Close.escape.on(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(SchedulerBinding.instance.transientCallbackCount, greaterThan(0));
      expect(find.byType(AlertDialog), findsOneWidget);

      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('it goes on the root navigator', (tester) async {
      final app = _App();
      await app.pump(tester);
      final root = Navigator.of(app.pageContext, rootNavigator: true);
      expect(Navigator.of(app.pageContext), isNot(same(root)));

      app.open();
      await tester.pumpAndSettle();

      // So its barrier covers the navigation shell's bar or rail, as
      // showDialog's does (#414).
      expect(app.route.navigator, same(root));
      // A route with no page of its own, which the navigation shell's modal
      // guard takes down with the page it was opened over (#414).
      expect(app.route.settings, isNot(isA<Page<Object?>>()));
    });

    testWidgets("it keeps showDialog's barrier, Tab, timing and width", (
      tester,
    ) async {
      useViewSize(tester, const Size(1600, 900));
      final app = _App();
      await app.pump(tester);
      final surface = find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(Material),
          )
          .first;

      ({
        Color? barrierColor,
        String? barrierLabel,
        TraversalEdgeBehavior? traversalEdgeBehavior,
        Duration transitionDuration,
        Duration reverseTransitionDuration,
        Size size,
      })
      traitsOf(ModalRoute<Object?> route) => (
        barrierColor: route.barrierColor,
        barrierLabel: route.barrierLabel,
        traversalEdgeBehavior: route.traversalEdgeBehavior,
        transitionDuration: route.transitionDuration,
        reverseTransitionDuration: route.reverseTransitionDuration,
        size: tester.getSize(surface),
      );

      late BuildContext referenceContext;
      unawaited(
        showDialog<void>(
          context: app.pageContext,
          builder: (context) {
            referenceContext = context;
            return _dialog(context);
          },
        ),
      );
      await tester.pumpAndSettle();
      final expected = traitsOf(ModalRoute.of(referenceContext)!);
      Navigator.of(referenceContext).pop();
      await tester.pumpAndSettle();

      app.open();
      await tester.pumpAndSettle();

      expect(traitsOf(app.route), expected);
      expect(expected.traversalEdgeBehavior, TraversalEdgeBehavior.closedLoop);
      expect(
        expected.size.width,
        BgeTokens.of(app.pageContext).contentMaxWidth,
      );
    });

    group("in debug builds it checks the builder's AlertDialog", () {
      /// The error a debug build reports after the dialog's first frame, if
      /// any, once the dialog [builder] builds has opened.
      Future<Object?> errorOpening(
        WidgetTester tester,
        WidgetBuilder builder,
      ) async {
        final app = _App();
        await app.pump(tester);
        app.open(builder: builder);
        await tester.pump();
        return tester.takeException();
      }

      testWidgets("a label that differs from showBgeDialog's fails", (
        tester,
      ) async {
        final error = await errorOpening(
          tester,
          (context) => const AlertDialog(
            semanticLabel: 'Remove key?',
            title: Text(_label),
          ),
        );

        expect(
          error,
          isA<FlutterError>().having(
            (error) => error.toString(),
            'message',
            allOf(contains('"$_label"'), contains('"Remove key?"')),
          ),
        );
      });

      testWidgets('an AlertDialog with no label fails', (tester) async {
        final error = await errorOpening(
          tester,
          (context) => const AlertDialog(title: Text(_label)),
        );

        expect(
          error,
          isA<FlutterError>().having(
            (error) => error.toString(),
            'message',
            allOf(contains('"$_label"'), contains('no semanticLabel')),
          ),
        );
      });

      testWidgets('a builder with no AlertDialog fails', (tester) async {
        final error = await errorOpening(
          tester,
          (context) => const Dialog(child: Text(_label)),
        );

        expect(
          error,
          isA<FlutterError>().having(
            (error) => error.toString(),
            'message',
            allOf(contains('"$_label"'), contains('no AlertDialog')),
          ),
        );
      });

      testWidgets('the same label, deeper in the builder, is clean', (
        tester,
      ) async {
        final error = await errorOpening(
          tester,
          (context) => const Builder(builder: _dialog),
        );

        expect(error, isNull);
      });
    });

    testWidgets('with barrierDismissible false a barrier tap leaves it open', (
      tester,
    ) async {
      final app = _App();
      await app.pump(tester);
      app.open(barrierDismissible: false);
      await tester.pumpAndSettle();

      await _Close.barrier.on(tester);
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(app.closed, isFalse);

      await _Close.button.on(tester);
      await tester.pumpAndSettle();

      expect(app.closedWith, 'deleted');
    });
  });
}
