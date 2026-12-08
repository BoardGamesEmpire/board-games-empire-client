import 'dart:ui' show Tristate;

import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/ui.dart';

Future<void> _pump(WidgetTester tester, Widget child) => tester.pumpWidget(
  MaterialApp(
    home: Scaffold(body: child),
  ),
);

/// Runs [body] with semantics enabled, disposing the handle even if [body]
/// throws.
///
/// `addTearDown(handle.dispose)` cannot be used for this: flutter_test runs its
/// end-of-test semantics-handle verification before teardown callbacks, so a
/// deferred dispose fails with "A SemanticsHandle was active at the end of the
/// test". A `finally` keeps a failed assertion from adding that second error.
Future<void> _withSemantics(
  WidgetTester tester,
  Future<void> Function() body,
) async {
  final handle = tester.ensureSemantics();
  try {
    await body();
  } finally {
    handle.dispose();
  }
}

void main() {
  for (final level in [1, 2, 3]) {
    testWidgets(
      'it is a heading at its level ($level)',
      (tester) => _withSemantics(tester, () async {
        await _pump(tester, BgeHeading('Members', headingLevel: level));

        final node = headingNode(tester, 'Members');
        expect(node.headingLevel, level);
        expect(node.flagsCollection.isHeader, isTrue);
      }),
      variant: TargetPlatformVariant.all(),
    );
  }

  testWidgets('it keeps the style it is given, and titleMedium without one', (
    tester,
  ) async {
    await _pump(tester, const BgeHeading('Plain', headingLevel: 2));
    final theme = Theme.of(tester.element(find.text('Plain')));

    expect(
      tester.widget<Text>(find.text('Plain')).style,
      theme.textTheme.titleMedium,
    );

    await _pump(
      tester,
      BgeHeading(
        'Styled',
        headingLevel: 2,
        style: theme.textTheme.titleLarge,
        textAlign: TextAlign.end,
      ),
    );
    final text = tester.widget<Text>(find.text('Styled'));
    expect(text.style, theme.textTheme.titleLarge);
    expect(text.textAlign, TextAlign.end);
  });

  testWidgets(
    'an outer Focus merges into the heading',
    (tester) => _withSemantics(tester, () async {
      final node = FocusNode();
      addTearDown(node.dispose);
      await _pump(
        tester,
        Focus(
          focusNode: node,
          child: const BgeHeading('Events', headingLevel: 2),
        ),
      );

      node.requestFocus();
      await tester.pump();

      final data = headingNode(tester, 'Events');
      expect(data.flagsCollection.isFocused, Tristate.isTrue);
      expect(data.headingLevel, 2);
    }),
  );

  testWidgets(
    'headingNode tells two headings with the same text apart by level',
    (tester) => _withSemantics(tester, () async {
      await _pump(
        tester,
        const Column(
          children: [
            BgeHeading('Wingspan', headingLevel: 1),
            BgeHeading('Wingspan', headingLevel: 2),
          ],
        ),
      );

      expect(headingNode(tester, 'Wingspan', level: 2).headingLevel, 2);
      expect(
        () => headingNode(tester, 'Wingspan'),
        throwsA(isA<TestFailure>()),
      );
    }),
  );

  testWidgets(
    'headingNode fails on a heading with no level',
    (tester) => _withSemantics(tester, () async {
      await _pump(tester, Semantics(header: true, child: const Text('Bare')));

      expect(
        () => headingNode(tester, 'Bare'),
        throwsA(
          isA<TestFailure>().having(
            (failure) => failure.message,
            'message',
            contains('"Bare" (level 0)'),
          ),
        ),
      );
    }),
  );
}
