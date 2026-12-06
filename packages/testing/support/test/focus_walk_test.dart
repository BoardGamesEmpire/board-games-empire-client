import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _three() => MaterialApp(
  home: Scaffold(
    body: Column(
      children: [
        for (final label in const ['A', 'B', 'C'])
          TextButton(
            key: ValueKey(label),
            onPressed: () {},
            child: Text(label),
          ),
      ],
    ),
  ),
);

void main() {
  testWidgets('tabToButton reaches a button by Tab and by Shift+Tab', (
    tester,
  ) async {
    await tester.pumpWidget(_three());
    final b = find.byKey(const ValueKey('B'));

    await tabToButton(tester, b);
    expect(focusNodeOfButton(tester, b).hasPrimaryFocus, isTrue);

    await tabToButton(tester, find.byKey(const ValueKey('C')));
    await tabToButton(tester, b, backwards: true);
    expect(focusNodeOfButton(tester, b).hasPrimaryFocus, isTrue);
  });

  testWidgets('focusIsWithin sees focus on a target or inside it', (
    tester,
  ) async {
    await tester.pumpWidget(_three());

    await tabUntilFocusWithin(tester, find.byKey(const ValueKey('C')));

    expect(focusIsWithin(find.byKey(const ValueKey('C'))), isTrue);
    expect(focusIsWithin(find.byType(Column)), isTrue);
    expect(focusIsWithin(find.byKey(const ValueKey('A'))), isFalse);
  });

  testWidgets('expectWholeWords passes a label that wraps between words', (
    tester,
  ) async {
    // The test font draws every glyph an em wide: three words of two
    // letters at 10px fit one word and its space to a 40px line.
    await tester.pumpWidget(
      const MaterialApp(
        home: Center(
          child: SizedBox(
            width: 40,
            child: Text('ab cd ef', style: TextStyle(fontSize: 10)),
          ),
        ),
      ),
    );

    expectWholeWords(tester, find.text('ab cd ef'));
  });
}
