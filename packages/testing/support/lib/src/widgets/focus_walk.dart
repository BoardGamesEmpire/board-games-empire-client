import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// Keyboard walks for list screens whose rows carry actions, and for the
// filter menus above them (#475, #741). They began as copies in the
// household and invites suites' own `test/support`.

/// The focus node of the button [control], which draws a [Text].
FocusNode focusNodeOfButton(WidgetTester tester, Finder control) => Focus.of(
  tester.element(
    find.descendant(of: control, matching: find.byType(Text)).first,
  ),
);

/// Presses [key] and draws the frame it asks for.
Future<void> pressKeyAndPump(
  WidgetTester tester,
  LogicalKeyboardKey key,
) async {
  await tester.sendKeyEvent(key);
  await tester.pump();
}

/// Goes to the button [control] by Tab, or Shift+Tab: the way there decides
/// what the page focused before it. Fails if 20 presses never reach it.
Future<void> tabToButton(
  WidgetTester tester,
  Finder control, {
  bool backwards = false,
}) async {
  for (var i = 0; i < 20; i++) {
    if (focusNodeOfButton(tester, control).hasPrimaryFocus) return;
    if (backwards) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    }
    await pressKeyAndPump(tester, LogicalKeyboardKey.tab);
    if (backwards) {
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    }
  }
  fail('Tab never came to $control');
}

/// Draws the frames a landed answer and the focus hand-off it sets off
/// take.
Future<void> pumpFocusHandOff(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump();
  }
}

/// Whether keyboard focus is on [target] or inside it.
bool focusIsWithin(Finder target) {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context is! Element) return false;
  final targets = target.evaluate().toSet();
  if (targets.contains(context)) return true;
  var found = false;
  context.visitAncestorElements((element) {
    found = targets.contains(element);
    return !found;
  });
  return found;
}

/// Presses Tab until focus is on [target] or inside it, as a keyboard user
/// would. Fails if 20 presses never reach it.
Future<void> tabUntilFocusWithin(WidgetTester tester, Finder target) async {
  for (var i = 0; i < 20 && !focusIsWithin(target); i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }
  expect(focusIsWithin(target), isTrue, reason: 'Tab never reached $target');
}

/// Presses [key] and lets what it starts finish. One more frame after a
/// settle, because a menu item acts after a frame.
Future<void> pressKeyAndSettle(
  WidgetTester tester,
  LogicalKeyboardKey key,
) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
  await tester.pump();
}
