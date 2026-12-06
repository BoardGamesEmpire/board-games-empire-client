import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// #493's reason popup: the reason an excluded game is held back for, the
/// member's own note, edited after the game is excluded. Save trims it and
/// blank clears it; it can't be saved longer than the server keeps.
void main() {
  /// What the popup closed with, and whether it has.
  String? result;
  late bool closed;

  setUp(() {
    result = null;
    closed = false;
  });

  Widget harness({
    String? reason,
    ThemeData? theme,
    bool offline = false,
  }) => MaterialApp(
    theme: theme ?? BgeTheme.light(),
    localizationsDelegates: HouseholdLocalizations.localizationsDelegates,
    supportedLocales: HouseholdLocalizations.supportedLocales,
    builder: (context, child) => BgeConnectivityScope(
      offline: offline,
      noticeShowing: offline,
      onlineOnlyReason: "Available when you're online",
      child: child!,
    ),
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () async {
              result = await showExclusionReasonPopup(
                context,
                title: 'Catan',
                reason: reason,
              );
              closed = true;
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );

  Future<void> open(
    WidgetTester tester, {
    String? reason,
    bool offline = false,
  }) async {
    await tester.pumpWidget(harness(reason: reason, offline: offline));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  final field = find.byKey(ExclusionReasonPopup.fieldKey);
  final save = find.byKey(ExclusionReasonPopup.saveKey);
  final cancel = find.byKey(ExclusionReasonPopup.cancelKey);

  EditableText editable(WidgetTester tester) => tester.widget<EditableText>(
    find.descendant(of: field, matching: find.byType(EditableText)),
  );

  testWidgets('names its own route by its title', (tester) async {
    await open(tester);

    final dialog = tester.widget<AlertDialog>(find.byType(AlertDialog));
    expect(dialog.semanticLabel, 'Reason for excluding Catan');
    expect(find.text('Reason for excluding Catan'), findsOneWidget);
  });

  testWidgets('opens on the reason the game has', (tester) async {
    await open(tester, reason: 'Too long for game night');

    expect(editable(tester).controller.text, 'Too long for game night');
    expect(find.text('23 of 1,000 characters'), findsOneWidget);
  });

  testWidgets('counts as it is typed, as the server counts', (tester) async {
    await open(tester);
    expect(find.text('0 of 1,000 characters'), findsOneWidget);

    // Two code units, one character to the server.
    await tester.enterText(field, 'Mine \u{1F3B2}');
    await tester.pumpAndSettle();

    expect(find.text('6 of 1,000 characters'), findsOneWidget);
  });

  testWidgets('a screen reader hears the count with the field, as its hint, '
      'as it changes, and not apart from it', (tester) async {
    final handle = tester.ensureSemantics();
    await open(tester);

    expect(
      tester.getSemantics(find.byType(EditableText)),
      isSemantics(
        isTextField: true,
        label: 'Reason (optional)',
        hint: '0 of 1,000 characters',
      ),
    );

    await tester.enterText(field, 'Mine \u{1F3B2}');
    await tester.pumpAndSettle();

    expect(
      tester.getSemantics(find.byType(EditableText)),
      isSemantics(
        isTextField: true,
        label: 'Reason (optional)',
        hint: '6 of 1,000 characters',
      ),
    );
    // Shown once, under the field, and read only with it.
    expect(find.text('6 of 1,000 characters'), findsOneWidget);
    expect(find.bySemanticsLabel('6 of 1,000 characters'), findsNothing);
    handle.dispose();
  });

  testWidgets('the count stays in sight while the field says it is too '
      'long', (tester) async {
    await open(tester);

    await tester.enterText(field, 'a' * 1001);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(
      find.text("That's 1,001 characters. At most 1,000 fit."),
      findsOneWidget,
    );
    expect(find.text('1,001 of 1,000 characters'), findsOneWidget);
  });

  testWidgets('works offline: nothing in it waits for a connection', (
    tester,
  ) async {
    await open(tester, reason: 'old', offline: true);

    expect(find.byType(BgeOnlineOnly), findsNothing);
    expect(find.text("Available when you're online"), findsNothing);
    await tester.enterText(field, 'Lent to Sam');
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(closed, isTrue);
    expect(result, 'Lent to Sam');
  });

  testWidgets('edit reason saves trimmed', (tester) async {
    await open(tester, reason: 'old');

    await tester.enterText(field, '  Lent to Sam  ');
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(closed, isTrue);
    expect(result, 'Lent to Sam');
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('edit reason clears on blank', (tester) async {
    await open(tester, reason: 'old');

    await tester.enterText(field, '   ');
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(closed, isTrue);
    expect(result, '');
  });

  testWidgets('Cancel keeps the reason as it was', (tester) async {
    await open(tester, reason: 'old');

    await tester.enterText(field, 'new');
    await tester.tap(cancel);
    await tester.pumpAndSettle();

    expect(closed, isTrue);
    expect(result, isNull);
  });

  group('a reason over 1000 server characters', () {
    testWidgets("can't be saved: it says so at the field, and keeps it", (
      tester,
    ) async {
      await open(tester);

      await tester.enterText(field, '${'a' * 1000}\u{1F3B2}');
      await tester.pumpAndSettle();
      expect(find.text('1,001 of 1,000 characters'), findsOneWidget);
      await tester.tap(save);
      await tester.pumpAndSettle();

      expect(closed, isFalse);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(
        find.text("That's 1,001 characters. At most 1,000 fit."),
        findsOneWidget,
      );
      expect(editable(tester).focusNode.hasFocus, isTrue);
    });

    testWidgets('a surrogate pair counts once, so 1000 fit', (tester) async {
      await open(tester);

      await tester.enterText(field, '${'a' * 999}\u{1F3B2}');
      await tester.pumpAndSettle();
      expect(find.text('1,000 of 1,000 characters'), findsOneWidget);
      await tester.tap(save);
      await tester.pumpAndSettle();

      expect(closed, isTrue);
      expect(result, '${'a' * 999}\u{1F3B2}');
    });

    testWidgets('trimmed, it fits', (tester) async {
      await open(tester);

      await tester.enterText(field, '  ${'a' * 1000}  ');
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();

      expect(closed, isTrue);
      expect(result, 'a' * 1000);
    });
  });

  group('accessibility audit', () {
    Future<void> pumpOpen(
      WidgetTester tester,
      ThemeData theme, {
      String? reason,
    }) async {
      await tester.pumpWidget(harness(theme: theme, reason: reason));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    auditScreen('empty', pump: pumpOpen);

    auditScreen(
      'with a reason',
      pump: (tester, theme) =>
          pumpOpen(tester, theme, reason: 'Too long for game night'),
    );

    auditScreen(
      'too long',
      pump: pumpOpen,
      arrange: (tester) async {
        await tester.enterText(field, 'a' * 1001);
        await tester.pumpAndSettle();
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(
          find.text("That's 1,001 characters. At most 1,000 fit."),
          findsOneWidget,
        );
      },
    );
  });
}
