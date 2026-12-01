import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/partial_date_field.dart';
import 'package:models/domain.dart';
import 'package:reactive_forms/reactive_forms.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

const _name = 'acquired';
final PartialDate _latest = PartialDate.day(2026, 12, 1);

/// A partial date's controls and their fields (#1134): how exactly it is
/// known, and the parts that asks for.
void main() {
  PartialDateControl controlOf([PartialDate? initial]) => PartialDateControl(
    initial: initial,
    latest: () => _latest,
  );

  group('the control', () {
    void say(
      PartialDateControl control, {
      DatePrecision? precision,
      String year = '',
      int? month,
      String day = '',
    }) => control.group.patchValue({
      PartialDateControl.precision: precision,
      PartialDateControl.year: year,
      PartialDateControl.month: month,
      PartialDateControl.day: day,
    });

    Map<String, Object> errorsOf(PartialDateControl control) => {
      for (final MapEntry(key: name, value: part)
          in control.group.controls.entries)
        for (final error in part.errors.keys) name: error,
    };

    test('with no date is unknown, and valid', () {
      final control = controlOf();

      expect(control.value, isNull);
      expect(control.group.valid, isTrue);
    });

    for (final wire in ['2019', '2019-03', '2019-03-02', '0050-01-09']) {
      test('starts as $wire, and says it back', () {
        final date = PartialDate.tryParse(wire)!;
        final control = controlOf(date);

        expect(control.value, date);
        expect(control.value!.toWire(), wire);
        expect(control.group.valid, isTrue);
      });
    }

    for (final (precision, wire) in [
      (DatePrecision.year, '2019'),
      (DatePrecision.month, '2019-03'),
      (DatePrecision.day, '2019-03-02'),
      (null, null),
    ]) {
      test('known to ${precision?.name ?? 'nothing'} is $wire, whatever else '
          'was typed', () {
        final control = controlOf();
        say(control, precision: precision, year: '2019', month: 3, day: '2');

        expect(control.group.valid, isTrue);
        expect(control.value?.toWire(), wire);
      });
    }

    for (final year in [
      '',
      ' ',
      '19',
      '219',
      '02019',
      '0000',
      'year',
      '2 19',
    ]) {
      test('refuses "$year" as a year', () {
        final control = controlOf();
        say(control, precision: DatePrecision.year, year: year);

        expect(errorsOf(control), {
          PartialDateControl.year: PartialDateErrors.year,
        });
      });
    }

    test('takes a year with spaces around it', () {
      final control = controlOf();
      say(control, precision: DatePrecision.year, year: ' 2019 ');

      expect(control.value, PartialDate.year(2019));
    });

    test('refuses a month not chosen, and says nothing of a day not asked '
        'for', () {
      final control = controlOf();
      say(control, precision: DatePrecision.month, year: '2019', day: '99');

      expect(errorsOf(control), {
        PartialDateControl.month: PartialDateErrors.month,
      });
    });

    for (final (year, month, day) in [
      ('2019', 2, '29'),
      ('2019', 4, '31'),
      ('2019', 3, '0'),
      ('2019', 3, '32'),
      ('2019', 3, ''),
      ('2019', 3, '2nd'),
      ('2019', 3, '-2'),
      // With no month yet, any day some month has will do.
      ('2019', null, '32'),
    ]) {
      test('refuses "$day" as a day of $month $year', () {
        final control = controlOf();
        say(
          control,
          precision: DatePrecision.day,
          year: year,
          month: month,
          day: day,
        );

        expect(
          control.group.control(PartialDateControl.day).errors.keys,
          [PartialDateErrors.day],
        );
      });
    }

    for (final (year, month, day) in [
      ('2020', 2, '29'),
      ('2019', 3, '02'),
      ('2019', 12, ' 31 '),
    ]) {
      test('takes "$day" as a day of $month $year', () {
        final control = controlOf();
        say(
          control,
          precision: DatePrecision.day,
          year: year,
          month: month,
          day: day,
        );

        expect(control.group.valid, isTrue);
      });
    }

    test('a part asked for no longer is not refused', () {
      final control = controlOf();
      say(control, precision: DatePrecision.day, year: '2019');
      expect(control.group.valid, isFalse);

      say(control, precision: DatePrecision.year, year: '2019');

      expect(control.group.valid, isTrue);
    });

    group('is refused only once its first day is past the latest', () {
      for (final (wire, refused) in [
        ('2026-12-01', false),
        ('2026-12-02', true),
        ('2026-12', false),
        ('2027-01', true),
        ('2026', false),
        ('2027', true),
        ('9999-12-31', true),
      ]) {
        test('$wire: ${refused ? 'refused' : 'taken'}', () {
          final date = PartialDate.tryParse(wire)!;
          final control = controlOf();
          say(
            control,
            precision: date.precision,
            year: wire.substring(0, 4),
            month: date.month,
            day: '${date.day ?? ''}',
          );

          expect(control.group.valid, !refused);
          // Under the last part asked for, after the others.
          final last = switch (date.precision) {
            DatePrecision.year => PartialDateControl.year,
            DatePrecision.month => PartialDateControl.month,
            DatePrecision.day => PartialDateControl.day,
          };
          expect(
            errorsOf(control),
            refused ? {last: PartialDateErrors.inFuture} : isEmpty,
          );
        });
      }
    });

    // A device whose clock is behind must not refuse what it doesn't send.
    test('the date it started with is never refused', () {
      final control = controlOf(PartialDate.day(2027, 5, 4));

      expect(control.group.valid, isTrue);
      expect(control.value, PartialDate.day(2027, 5, 4));
    });

    group('is refused only where it ends before what it cannot be before,', () {
      for (final (floor, wire, refused) in [
        ('2019-03-02', '2019-03-01', true),
        ('2019-03-02', '2019-03-02', false),
        ('2019-03-02', '2019-03', false),
        ('2019-03-02', '2019', false),
        ('2019-03-02', '2019-02', true),
        ('2019-03-02', '2018', true),
        ('2019-03', '2019', false),
        ('2019-03', '2019-03-01', false),
        ('2019-03', '2019-02-28', true),
        ('2019', '2018-12-31', true),
        ('2019', '2019-01-01', false),
      ]) {
        test('$wire against $floor: ${refused ? 'refused' : 'taken'}', () {
          final date = PartialDate.tryParse(wire)!;
          final control = PartialDateControl(
            initial: PartialDate.day(2026, 11, 30),
            latest: () => _latest,
            notBefore: () => PartialDate.tryParse(floor),
          );
          say(
            control,
            precision: date.precision,
            year: wire.substring(0, 4),
            month: date.month,
            day: '${date.day ?? ''}',
          );

          final last = switch (date.precision) {
            DatePrecision.year => PartialDateControl.year,
            DatePrecision.month => PartialDateControl.month,
            DatePrecision.day => PartialDateControl.day,
          };
          expect(control.group.valid, !refused);
          expect(
            errorsOf(control),
            refused ? {last: PartialDateErrors.tooEarly} : isEmpty,
          );
        });
      }

      test('the date it started with too, once it is checked again', () {
        PartialDate? floor;
        final control = PartialDateControl(
          initial: PartialDate.day(2019, 3, 2),
          latest: () => _latest,
          notBefore: () => floor,
        );
        expect(control.group.valid, isTrue);

        floor = PartialDate.day(2019, 3, 3);
        control.check();
        expect(errorsOf(control), {
          PartialDateControl.day: PartialDateErrors.tooEarly,
        });

        floor = null;
        control.check();
        expect(control.group.valid, isTrue);
      });

      // A device whose clock is behind: the date that hasn't come for it can
      // still be one that has gone.
      test('and that is said of it before that it has not come', () {
        final control = PartialDateControl(
          initial: PartialDate.day(2027, 5, 4),
          latest: () => _latest,
          notBefore: () => PartialDate.day(2027, 5, 4),
        );
        expect(control.group.valid, isTrue);

        control.group.control(PartialDateControl.day).value = '3';
        expect(errorsOf(control), {
          PartialDateControl.day: PartialDateErrors.tooEarly,
        });
        control.group.control(PartialDateControl.day).value = '5';
        expect(errorsOf(control), {
          PartialDateControl.day: PartialDateErrors.inFuture,
        });
      });
    });

    test('a refusal of the whole date lands on its last part, and goes with '
        'the next change of any part', () {
      for (final (date, last) in [
        (PartialDate.year(2019), PartialDateControl.year),
        (PartialDate.month(2019, 3), PartialDateControl.month),
        (PartialDate.day(2019, 3, 2), PartialDateControl.day),
      ]) {
        final control = controlOf(date);

        expect(control.refuse('order'), isTrue);
        expect(errorsOf(control), {last: 'order'});
        expect(control.group.valid, isFalse);

        control.group.control(PartialDateControl.year).value = '2018';
        expect(control.group.valid, isTrue, reason: last);
      }
    });

    test('a refusal has nowhere to land on a date that is unknown', () {
      final control = controlOf();

      expect(control.refuse('order'), isFalse);
      expect(control.group.valid, isTrue);
    });
  });

  group('the field', () {
    late PartialDateControl control;
    late FormGroup form;

    Widget app({
      bool readOnly = false,
      bool canBeUnknown = true,
      ThemeData? theme,
    }) => MaterialApp(
      theme: theme ?? BgeTheme.light(),
      localizationsDelegates:
          GameCollectionLocalizations.localizationsDelegates,
      supportedLocales: GameCollectionLocalizations.supportedLocales,
      home: Scaffold(
        body: ReactiveForm(
          formGroup: form,
          child: SingleChildScrollView(
            padding: EdgeInsets.all(BgeTokens.standard.spaceMd),
            child: PartialDateField(
              name: _name,
              labels: const PartialDateLabels(
                precision: 'Date acquired',
                year: 'Year acquired',
                month: 'Month acquired',
                day: 'Day acquired',
              ),
              readOnly: readOnly,
              canBeUnknown: canBeUnknown,
              messages: {'order': (_) => 'Too late.'},
            ),
          ),
        ),
      ),
    );

    Future<void> show(
      WidgetTester tester, {
      PartialDate? initial,
      bool readOnly = false,
      bool canBeUnknown = true,
      ThemeData? theme,
    }) async {
      control = controlOf(initial);
      form = FormGroup({_name: control.group});
      addTearDown(form.dispose);
      await tester.pumpWidget(
        app(readOnly: readOnly, canBeUnknown: canBeUnknown, theme: theme),
      );
      await tester.pumpAndSettle();
    }

    final precisionKey = PartialDateField.precisionKey(_name);
    final yearKey = PartialDateField.yearKey(_name);
    final monthKey = PartialDateField.monthKey(_name);
    final dayKey = PartialDateField.dayKey(_name);

    Future<void> pick(WidgetTester tester, Key field, String label) async {
      await tester.ensureVisible(find.byKey(field));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(field));
      await tester.pumpAndSettle();
      final item = find.descendant(
        of: find.byType(MenuItemButton),
        matching: find.text(label),
      );
      await tester.ensureVisible(item);
      await tester.pumpAndSettle();
      await tester.tap(item);
      await tester.pumpAndSettle();
    }

    Future<void> type(WidgetTester tester, Key field, String text) async {
      await tester.enterText(find.byKey(field), text);
      await tester.pumpAndSettle();
    }

    /// What an open menu offers, in order.
    List<String?> offered(WidgetTester tester) => [
      for (final item in tester.widgetList<MenuItemButton>(
        find.byType(MenuItemButton),
      ))
        ((item.child! as Semantics).child! as Text).data,
    ];

    testWidgets('asks how exactly the date is known, and only the parts that '
        'asks for', (tester) async {
      await show(tester);

      for (final (choice, parts) in [
        ('Year', [yearKey]),
        ('Month', [yearKey, monthKey]),
        ('Day', [yearKey, monthKey, dayKey]),
        ('Unknown', <Key>[]),
      ]) {
        await pick(tester, precisionKey, choice);
        for (final part in [yearKey, monthKey, dayKey]) {
          expect(
            find.byKey(part),
            parts.contains(part) ? findsOneWidget : findsNothing,
            reason: '$choice: $part',
          );
        }
      }
    });

    testWidgets('offers Unknown, Year, Month and Day, in that order', (
      tester,
    ) async {
      await show(tester);
      expect(
        find.descendant(
          of: find.byKey(precisionKey),
          matching: find.text('Unknown'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(precisionKey));
      await tester.pumpAndSettle();

      expect(offered(tester), ['Unknown', 'Year', 'Month', 'Day']);
    });

    testWidgets('offers no Unknown for a date that has to be given', (
      tester,
    ) async {
      await show(
        tester,
        initial: PartialDate.day(2019, 3, 2),
        canBeUnknown: false,
      );
      await tester.tap(find.byKey(precisionKey));
      await tester.pumpAndSettle();

      expect(offered(tester), ['Year', 'Month', 'Day']);
    });

    testWidgets('says the date that was typed', (tester) async {
      await show(tester);
      await pick(tester, precisionKey, 'Day');
      await type(tester, yearKey, '2019');
      await pick(tester, monthKey, 'March');
      await type(tester, dayKey, '2');

      expect(form.valid, isTrue);
      expect(control.value!.toWire(), '2019-03-02');
    });

    testWidgets('starts with the date it was given', (tester) async {
      await show(tester, initial: PartialDate.day(2019, 3, 2));

      for (final (key, text) in [
        (precisionKey, 'Day'),
        (yearKey, '2019'),
        (monthKey, 'March'),
        (dayKey, '2'),
      ]) {
        expect(
          find.descendant(of: find.byKey(key), matching: find.text(text)),
          findsOneWidget,
        );
      }
    });

    testWidgets('keeps what was typed through a change of mind', (
      tester,
    ) async {
      await show(tester, initial: PartialDate.day(2019, 3, 2));
      await pick(tester, precisionKey, 'Unknown');
      expect(control.value, isNull);

      await pick(tester, precisionKey, 'Day');

      expect(control.value, PartialDate.day(2019, 3, 2));
    });

    testWidgets('a refused submit shows each problem at its part, announces '
        'it, and focuses the first', (tester) async {
      final semantics = tester.ensureSemantics();
      await show(tester);
      await pick(tester, precisionKey, 'Day');
      form.rejectSubmit();
      await tester.pumpAndSettle();

      for (final message in [
        'Enter the year as four digits, like 2019.',
        'Choose a month.',
        'Enter a day that month has.',
      ]) {
        expect(find.text(message), findsOneWidget);
        expect(
          find.semantics.byPredicate(
            (node) =>
                node.label == message &&
                node.getSemanticsData().flagsCollection.isLiveRegion,
          ),
          findsOne,
          reason: message,
        );
      }
      final editable = tester.widget<EditableText>(
        find.descendant(
          of: find.byKey(yearKey),
          matching: find.byType(EditableText),
        ),
      );
      expect(editable.focusNode.hasPrimaryFocus, isTrue);
      semantics.dispose();
    });

    for (final (precision, key) in [
      ('Year', PartialDateField.yearKey(_name)),
      ('Month', PartialDateField.monthKey(_name)),
      ('Day', PartialDateField.dayKey(_name)),
    ]) {
      testWidgets('a whole date known to its $precision is refused under that '
          'part, and it takes the focus', (tester) async {
        await show(tester, initial: PartialDate.day(2019, 3, 2));
        await pick(tester, precisionKey, precision);
        control.refuse('order');
        form.rejectSubmit();
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byKey(key),
            matching: find.text('Too late.'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(key),
            matching: find.byWidgetPredicate(
              (w) => w is Focus && (w.focusNode?.hasPrimaryFocus ?? false),
            ),
          ),
          findsWidgets,
        );
      });
    }

    testWidgets('a date that has not come is refused at its part', (
      tester,
    ) async {
      await show(tester);
      await pick(tester, precisionKey, 'Year');
      await type(tester, yearKey, '2027');
      form.rejectSubmit();
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byKey(yearKey),
          matching: find.text("This date hasn't come yet."),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a date that only has not come yet in some zones is taken', (
      tester,
    ) async {
      await show(tester);
      await pick(tester, precisionKey, 'Day');
      await type(tester, yearKey, '2026');
      await pick(tester, monthKey, 'December');
      await type(tester, dayKey, '1');

      expect(form.valid, isTrue);
    });

    testWidgets('while a submit is in flight, every field is read-only and '
        'keeps its place', (tester) async {
      await show(
        tester,
        initial: PartialDate.day(2019, 3, 2),
        readOnly: true,
      );

      for (final key in [precisionKey, monthKey]) {
        await tester.tap(find.byKey(key));
        await tester.pumpAndSettle();
        expect(find.byType(MenuItemButton), findsNothing);
      }
      for (final field in tester.widgetList<EditableText>(
        find.byType(EditableText),
      )) {
        expect(field.readOnly, isTrue);
      }
      for (final key in [precisionKey, yearKey, monthKey, dayKey]) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(
          find.descendant(
            of: find.byKey(key),
            matching: find.byWidgetPredicate(
              (w) =>
                  (w is Focus && (w.focusNode?.hasPrimaryFocus ?? false)) ||
                  (w is EditableText && w.focusNode.hasPrimaryFocus),
            ),
          ),
          findsWidgets,
          reason: '$key',
        );
      }
    });

    testWidgets('its numbers are asked for on a number keyboard, with no '
        'corrections', (tester) async {
      await show(tester, initial: PartialDate.day(2019, 3, 2));

      for (final field in tester.widgetList<EditableText>(
        find.byType(EditableText),
      )) {
        expect(field.keyboardType, TextInputType.number);
        expect(field.autocorrect, isFalse);
        expect(field.enableSuggestions, isFalse);
      }
    });

    testWidgets('nothing is cut at 320dp and 2x text, closed or open', (
      tester,
    ) async {
      useViewSize(tester, const Size(320, 800));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await show(tester, initial: PartialDate.month(2019, 9));
      await tester.tap(find.byKey(monthKey));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      for (final item in tester.elementList(find.byType(MenuItemButton))) {
        final row = tester.getRect(find.byElementPredicate((e) => e == item));
        final label = find.descendant(
          of: find.byElementPredicate((e) => e == item),
          matching: find.byType(Text),
        );
        final rect = tester.getRect(label);
        expect(rect.right, lessThanOrEqualTo(row.right));
        expect(
          tester
              .renderObject<RenderParagraph>(
                find.descendant(of: label, matching: find.byType(RichText)),
              )
              .didExceedMaxLines,
          isFalse,
        );
      }
    });
  });
}
