import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

Future<void> _pump(WidgetTester tester, Widget child, {ThemeData? theme}) =>
    tester.pumpWidget(
      MaterialApp(
        theme: theme ?? BgeTheme.light(),
        home: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    );

/// Runs [body] with semantics enabled, disposing the handle even if [body]
/// throws (see `bge_heading_test.dart` for why `addTearDown` won't do).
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
  group('BgeDangerZone', () {
    for (final (name, theme) in <(String, ThemeData)>[
      ('light', BgeTheme.light()),
      ('dark', BgeTheme.dark()),
    ]) {
      testWidgets('outlines the section in the error colour ($name)', (
        tester,
      ) async {
        await _pump(
          tester,
          const BgeDangerZone(title: 'Danger zone', children: [Text('Leave')]),
          theme: theme,
        );

        final box = tester.widget<DecoratedBox>(
          find.descendant(
            of: find.byType(BgeDangerZone),
            matching: find.byType(DecoratedBox),
          ),
        );
        final decoration = box.decoration as ShapeDecoration;
        final shape = decoration.shape as RoundedRectangleBorder;

        final tokens = theme.extension<BgeTokens>()!;
        expect(shape.side.color, theme.colorScheme.error);
        expect(shape.side.width, 1);
        expect(shape.borderRadius, BorderRadius.circular(tokens.radiusMd));

        final padding = tester.widget<Padding>(
          find
              .descendant(
                of: find.byType(DecoratedBox),
                matching: find.byType(Padding),
              )
              .first,
        );
        expect(padding.padding, EdgeInsets.all(tokens.spaceMd));
      });
    }

    testWidgets(
      'reads its title as a level-2 heading',
      (tester) => _withSemantics(tester, () async {
        await _pump(
          tester,
          const BgeDangerZone(title: 'Danger zone', children: [Text('Leave')]),
        );

        final node = headingNode(tester, 'Danger zone');
        expect(node.headingLevel, 2);
        expect(node.flagsCollection.isHeader, isTrue);
      }),
    );

    testWidgets(
      'keeps the heading focusable through headingFocus, out of the Tab order',
      (tester) async {
        final focus = FocusNode(skipTraversal: true);
        addTearDown(focus.dispose);
        await _pump(
          tester,
          BgeDangerZone(
            title: 'Danger zone',
            headingFocus: focus,
            children: const [Text('Leave')],
          ),
        );

        focus.requestFocus();
        await tester.pump();

        expect(focus.hasFocus, isTrue);
        expect(focus.skipTraversal, isTrue);
      },
    );

    testWidgets('Tab passes over the heading to the first focusable row', (
      tester,
    ) async {
      final focus = FocusNode(skipTraversal: true);
      addTearDown(focus.dispose);
      await _pump(
        tester,
        BgeDangerZone(
          title: 'Danger zone',
          headingFocus: focus,
          children: [
            TextButton(onPressed: () {}, child: const Text('Leave')),
          ],
        ),
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();

      expect(focus.hasFocus, isFalse);
      final leave = Focus.of(
        tester.element(
          find.descendant(
            of: find.byType(TextButton),
            matching: find.text('Leave'),
          ),
        ),
      );
      expect(leave.hasPrimaryFocus, isTrue);
    });

    testWidgets('lays out its children in order under the title', (
      tester,
    ) async {
      await _pump(
        tester,
        const BgeDangerZone(
          title: 'Danger zone',
          children: [Text('Leave'), Text('Delete')],
        ),
      );

      final title = tester.getTopLeft(find.text('Danger zone')).dy;
      final leave = tester.getTopLeft(find.text('Leave')).dy;
      final delete = tester.getTopLeft(find.text('Delete')).dy;
      expect(title, lessThan(leave));
      expect(leave, lessThan(delete));
    });
  });
}
