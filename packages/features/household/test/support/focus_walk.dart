import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The focus node of the button [control], which draws a [Text].
FocusNode focusNodeOf(WidgetTester tester, Finder control) => Focus.of(
  tester.element(
    find.descendant(of: control, matching: find.byType(Text)).first,
  ),
);

/// Presses [key] and draws the frame it asks for.
Future<void> pressKey(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pump();
}

/// Goes to [control] by Tab, or Shift+Tab: the way there decides what the
/// page focused before it.
Future<void> walkTo(
  WidgetTester tester,
  Finder control, {
  bool backwards = false,
}) async {
  for (var i = 0; i < 20; i++) {
    if (focusNodeOf(tester, control).hasPrimaryFocus) return;
    if (backwards) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    }
    await pressKey(tester, LogicalKeyboardKey.tab);
    if (backwards) {
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    }
  }
  fail('Tab never came to $control');
}

/// Draws the frames a landed answer and the hand-off it sets off take.
Future<void> pumpHandOff(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump();
  }
}
