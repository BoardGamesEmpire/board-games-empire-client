import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/ui.dart';

/// The focus of [control], read from the words or the icon it draws.
FocusNode focusOfControl(WidgetTester tester, Finder control) => Focus.of(
  tester.element(
    find
        .descendant(
          of: control,
          matching: find.byType(RichText, skipOffstage: false),
          matchRoot: true,
          skipOffstage: false,
        )
        .first,
  ),
);

/// Focuses [control], starts a detail read with [start] and ends it with
/// [end], and checks that the control keeps the user's place (#1136):
///
/// - Focus is never outside the control, in any frame.
/// - While the read runs, the control can't take focus, and its semantics
///   node reads as focused and not enabled, and says not enabled itself, as
///   the text-contrast check needs (#1123). Enter does nothing.
/// - Once the read has ended, the control has its focus back and reads as
///   enabled. An Enter held since the read presses nothing; the next one
///   does it once.
///
/// [done] counts what the control's press has done: what it sent or opened.
/// [node] is the widget whose semantics node reads as focused meanwhile, for
/// a control of a group held as one; [control]'s own by default.
Future<void> expectHeldThroughRead(
  WidgetTester tester, {
  required Finder control,
  required VoidCallback start,
  required VoidCallback end,
  required int Function() done,
  Finder? node,
}) async {
  final handle = tester.ensureSemantics();
  final held = node ?? control;

  await tester.ensureVisible(control);
  await tester.pump();
  final focus = focusOfControl(tester, control)..requestFocus();
  await tester.pump();
  expect(focus.hasPrimaryFocus, isTrue);
  expect(done(), 0);

  // What holds the place, and every focus that wasn't in it.
  final place = tester.element(
    find
        .ancestor(
          of: control,
          matching: find.byWidgetPredicate(
            (widget) => widget is BgeOnlineOnly || widget is BgeFocusPark,
            skipOffstage: false,
          ),
        )
        .first,
  );
  final strays = <FocusNode?>[];
  void watch() {
    final primary = FocusManager.instance.primaryFocus;
    var inside = false;
    (primary?.context as Element?)?.visitAncestorElements((element) {
      inside = inside || element == place;
      return !inside;
    });
    if (!inside) strays.add(primary);
  }

  FocusManager.instance.addListener(watch);
  addTearDown(() => FocusManager.instance.removeListener(watch));

  start();
  await tester.pump();
  await tester.pump();
  await tester.pump();
  expect(focus.canRequestFocus, isFalse, reason: 'the read disables it');
  watch();
  expect(strays, isEmpty, reason: 'focus left it as the read began');
  final during = tester.getSemantics(held);
  expect(
    during,
    isSemantics(hasEnabledState: true, isEnabled: false, isFocused: true),
  );
  expect(
    during.flagsCollection.isEnabled,
    Tristate.isFalse,
    reason: 'its own node says not enabled',
  );

  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pump();
  // Held from here until the read has ended.
  await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
  await tester.pump();
  expect(done(), 0, reason: 'a press while the read runs');

  end();
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  expect(focus.hasPrimaryFocus, isTrue, reason: 'it has its focus back');
  expect(strays, isEmpty, reason: 'focus left it as the read ended');
  // The focus came back a frame after the control did.
  await tester.pump();
  expect(
    tester.getSemantics(control),
    isSemantics(hasEnabledState: true, isEnabled: true, isFocused: true),
  );
  FocusManager.instance.removeListener(watch);

  await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
  await tester.pump();
  await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
  await tester.pump();
  expect(done(), 0, reason: 'a key held since the read');

  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  // Fixed pumps, not pumpAndSettle: a held control's spinner never settles.
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  expect(done(), 1);

  handle.dispose();
}
