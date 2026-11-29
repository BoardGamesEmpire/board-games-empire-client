import 'dart:ui' show CheckedState, SemanticsAction, Tristate;

import 'package:bge_test_support/widgets.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_catalog/src/widgets/catalog_game_row.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/catalog_app.dart';

void main() {
  for (final scale in [1.0, 1.3]) {
    testWidgets('a row with a title alone holds its thumbnail inside its '
        'outline at text scale $scale (#647)', (tester) async {
      useViewSize(tester, const Size(390, 640));
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      await tester.pumpWidget(
        catalogApp(const Scaffold(body: CatalogGameRow(title: 'Wingspan'))),
      );

      final row = find.byType(CatalogGameRow);
      // The outline's own box: the padding around it holds the gap below.
      final outline = tester.getRect(
        find
            .descendant(
              of: find.byType(BgeOutlinedRow),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final thumbnail = tester.getRect(
        find.descendant(of: row, matching: find.byType(BgeThumbnail)),
      );

      expect(thumbnail.top, greaterThan(outline.top), reason: '$thumbnail');
      expect(thumbnail.bottom, lessThan(outline.bottom), reason: '$thumbnail');
      expect(
        outline.height,
        BgeThumbnail.listExtent + 2 * BgeTokens.standard.spaceSm,
      );
    });
  }

  group('room for the words (#595)', () {
    /// A title's box, and the row's thumbnail.
    Future<(Rect, Rect)> pumpRow(
      WidgetTester tester, {
      required double width,
      required TextScaler scaler,
      bool? picked,
      bool nested = false,
    }) async {
      useViewSize(tester, Size(width, 900));
      await tester.pumpWidget(
        catalogApp(
          Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: scaler),
              child: Scaffold(
                // A phone's page insets.
                body: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: CatalogGameRow(
                    title: 'Catan',
                    nested: nested,
                    picked: picked,
                    onTap: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      return (
        tester.getRect(find.text('Catan')),
        tester.getRect(find.byType(BgeThumbnail)),
      );
    }

    for (final (picked, nested) in [
      (null, false),
      (true, false),
      (null, true),
    ]) {
      final row =
          '${picked == null ? 'a' : 'a picked'}'
          '${nested ? ' nested' : ''} row';

      testWidgets('$row has its thumbnail beside its words on a 320dp phone', (
        tester,
      ) async {
        final (title, thumbnail) = await pumpRow(
          tester,
          width: 320,
          scaler: TextScaler.noScaling,
          picked: picked,
          nested: nested,
        );
        expect(title.left, greaterThan(thumbnail.right));
      });

      for (final (name, scaler) in [
        ('twice the text size', const TextScaler.linear(2)),
        // Android 14 and later scale text nonlinearly, and leave a width of
        // 100 or more as it is.
        ('a nonlinear twice', const _NonlinearScaler()),
      ]) {
        testWidgets('$row has it over them there at $name, and its words the '
            "row's whole width", (tester) async {
          final (title, thumbnail) = await pumpRow(
            tester,
            width: 320,
            scaler: scaler,
            picked: picked,
            nested: nested,
          );
          expect(title.top, greaterThanOrEqualTo(thumbnail.bottom));
          expect(title.left, thumbnail.left);
          // The checkbox takes nothing from them.
          expect(title.width, nested ? 208 : 232);
          expect(
            find.byType(Checkbox),
            picked == null ? findsNothing : findsOneWidget,
          );
        });
      }
    }
  });

  testWidgets('a focused row is ringed (#758)', (tester) async {
    await tester.pumpWidget(
      catalogApp(
        Scaffold(
          body: CatalogGameRow(title: 'Wingspan', onTap: () {}),
        ),
      ),
    );

    expect(
      await keyboardFocusShowsRing(tester, find.text('Wingspan')),
      isTrue,
    );
  });

  group('focus from a tap (#1038)', () {
    /// The row's tile node: the nearest focus above its title.
    FocusNode tileNode(WidgetTester tester) =>
        Focus.of(tester.element(find.text('Wingspan')));

    /// Whether the ring around the row is drawn.
    bool ringDrawn(WidgetTester tester) {
      final ring = find.ancestor(
        of: find.text('Wingspan'),
        matching: find.byType(BgeFocusRing),
      );
      final drawn = tester.widget<DecoratedBox>(
        find.descendant(of: ring, matching: find.byType(DecoratedBox)).first,
      );
      return (drawn.decoration as BoxDecoration).border != null;
    }

    testWidgets("a screen reader's tap focuses the row before its onTap runs", (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      FocusNode? focusedWhenTapped;
      await tester.pumpWidget(
        catalogApp(
          Scaffold(
            body: CatalogGameRow(
              title: 'Wingspan',
              onTap: () =>
                  focusedWhenTapped = FocusManager.instance.primaryFocus,
            ),
          ),
        ),
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();

      tester.semantics.tap(find.semantics.byLabel('Wingspan'));
      await tester.pump();

      expect(focusedWhenTapped, isNotNull);
      expect(focusedWhenTapped, same(tileNode(tester)));
      expect(tileNode(tester).hasPrimaryFocus, isTrue);
      handle.dispose();
    });

    testWidgets(
      'a mouse click on macOS focuses the row with no ring, and the next key '
      'press shows it',
      (tester) async {
        await tester.pumpWidget(
          catalogApp(
            Scaffold(
              body: CatalogGameRow(title: 'Wingspan', onTap: () {}),
            ),
          ),
        );
        final row = tester.getCenter(find.byType(CatalogGameRow));
        const away = Offset(4, 590);
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: away);
        addTearDown(mouse.removePointer);

        await mouse.moveTo(row);
        await mouse.down(row);
        await tester.pump(const Duration(milliseconds: 50));
        await mouse.up();
        await mouse.moveTo(away);
        await tester.pumpAndSettle();

        expect(tileNode(tester).hasPrimaryFocus, isTrue);
        expect(
          FocusManager.instance.highlightMode,
          FocusHighlightMode.traditional,
        );
        expect(ringDrawn(tester), isFalse, reason: 'clicked');

        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
        await tester.pump();
        expect(ringDrawn(tester), isTrue, reason: 'a key press');
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets('a row with no onTap takes no focus from Tab or a tap', (
      tester,
    ) async {
      await tester.pumpWidget(
        catalogApp(
          const Scaffold(body: CatalogGameRow(title: 'Wingspan')),
        ),
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(tileNode(tester).hasFocus, isFalse, reason: 'Tab');

      await tester.tap(find.text('Wingspan'));
      await tester.pump();
      expect(tileNode(tester).hasFocus, isFalse, reason: 'a tap');
    });
  });

  group('a row that can be picked (#595)', () {
    Future<void> pumpRow(
      WidgetTester tester, {
      bool? picked,
      String? pickHint,
      VoidCallback? onTap,
    }) => tester.pumpWidget(
      catalogApp(
        Scaffold(
          body: CatalogGameRow(
            title: 'Wingspan',
            picked: picked,
            pickHint: pickHint,
            onTap: onTap ?? () {},
          ),
        ),
      ),
    );

    test('a row that can be picked needs its toggle', () {
      expect(
        () => CatalogGameRow(title: 'Wingspan', picked: false),
        throwsAssertionError,
      );
    });

    testWidgets('picked row is one checked node', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpRow(tester, picked: true);

      final row = tester.getSemantics(find.text('Wingspan'));
      final node = row.getSemanticsData();
      expect(node.flagsCollection.isChecked, CheckedState.isTrue);
      expect(node.label, contains('Wingspan'));
      // The checkbox is drawn, and adds no node of its own.
      expect(find.byType(Checkbox), findsOneWidget);
      expect(
        tester.getSemantics(find.byType(Checkbox)),
        same(row),
        reason: 'the checkbox speaks through the row',
      );
      handle.dispose();
    });

    testWidgets('an unpicked row is unchecked', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpRow(tester, picked: false);

      final node = tester
          .getSemantics(find.text('Wingspan'))
          .getSemanticsData();
      expect(node.flagsCollection.isChecked, CheckedState.isFalse);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
      handle.dispose();
    });

    testWidgets('a row with no picked state has no checked state', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpRow(tester);

      final node = tester
          .getSemantics(find.text('Wingspan'))
          .getSemanticsData();
      expect(node.flagsCollection.isChecked, CheckedState.none);
      expect(find.byType(Checkbox), findsNothing);
      handle.dispose();
    });

    testWidgets("a pick hint is the row's hint", (tester) async {
      final handle = tester.ensureSemantics();
      await pumpRow(
        tester,
        picked: false,
        pickHint: 'Up to 10 games can be imported at once',
      );

      expect(
        tester.getSemantics(find.text('Wingspan')).getSemanticsData().hint,
        'Up to 10 games can be imported at once',
      );
      handle.dispose();
    });

    testWidgets("a tap on the checkbox is the row's tap, and takes no focus "
        'stop of its own', (tester) async {
      var taps = 0;
      await pumpRow(tester, picked: false, onTap: () => taps++);

      // The checkbox ignores the pointer, so the press is the row's: the
      // tester's warning that it misses the checkbox is the point.
      await tester.tap(find.byType(Checkbox), warnIfMissed: false);
      await tester.pump();
      expect(taps, 1);

      // The checkbox's own focus, the nearest above its painting.
      final checkbox = Focus.of(
        tester.element(
          find
              .descendant(
                of: find.byType(Checkbox),
                matching: find.byType(CustomPaint),
              )
              .first,
        ),
      );
      final row = Focus.of(tester.element(find.text('Wingspan')));
      expect(checkbox, isNot(same(row)));
      expect(checkbox.canRequestFocus, isFalse);

      // Tab only ever lands on the row.
      for (var n = 0; n < 3; n++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(checkbox.hasFocus, isFalse, reason: 'Tab $n');
      }
    });

    testWidgets('an unpicked row at the limit is one enabled node with its '
        'hint, a Tab stop, and its checkbox not drawn disabled', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      var taps = 0;
      await pumpRow(
        tester,
        picked: false,
        pickHint: 'Up to 10 games can be imported at once',
        onTap: () => taps++,
      );

      final row = tester.getSemantics(find.text('Wingspan'));
      final data = row.getSemanticsData();
      expect(data.hint, 'Up to 10 games can be imported at once');
      expect(data.flagsCollection.isChecked, CheckedState.isFalse);
      expect(data.flagsCollection.isEnabled, Tristate.isTrue);
      // Focusable: a focused state (none would mean no focus at all).
      expect(data.flagsCollection.isFocused, isNot(Tristate.none));
      expect(data.hasAction(SemanticsAction.focus), isTrue);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      expect(tester.getSemantics(find.byType(Checkbox)), same(row));

      // Drawn enabled: the checkbox has a handler, though it takes no press.
      expect(
        tester.widget<Checkbox>(find.byType(Checkbox)).onChanged,
        isNotNull,
      );

      // A Tab stop: the keyboard reaches the row, and so its hint.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
        Focus.of(tester.element(find.text('Wingspan'))).hasPrimaryFocus,
        isTrue,
      );

      // Its tap is still the caller's toggle.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(taps, 1);
      handle.dispose();
    });

    testWidgets('the checkbox takes only the room it draws, leaving the '
        'title the rest', (tester) async {
      await pumpRow(tester, picked: true);

      // The row is the target, so the checkbox pads itself to none.
      final size = tester.getSize(find.byType(Checkbox));
      expect(size.width, lessThan(kMinInteractiveDimension));
      expect(size.height, lessThan(kMinInteractiveDimension));
    });

    testWidgets('a picked row and its expansions control fit at 320dp and '
        '2.0 text scale', (tester) async {
      useViewSize(tester, const Size(320, 640));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      await tester.pumpWidget(
        catalogApp(
          Scaffold(
            body: CatalogGameRow(
              title: 'Through the Ages: A New Story of Civilization',
              picked: true,
              onTap: () {},
              expansions: BgeCoverExpansions(
                count: 2,
                expanded: false,
                onToggle: () {},
                label: 'Through the Ages expansions, 2',
                showLabel: 'Show expansions',
                hideLabel: 'Hide expansions',
              ),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      final row = tester.getRect(find.byType(CatalogGameRow));
      final box = tester.getRect(find.byType(Checkbox));
      expect(box.right, lessThanOrEqualTo(row.right));
      expect(box.left, greaterThanOrEqualTo(row.left));
    });
  });
}

/// Doubles a text size under 100, and leaves any other as it is, as Android
/// 14's table at 200% does.
class _NonlinearScaler extends TextScaler {
  const _NonlinearScaler();

  @override
  double scale(double fontSize) => fontSize < 100 ? fontSize * 2 : fontSize;

  @override
  double get textScaleFactor => 2;
}
