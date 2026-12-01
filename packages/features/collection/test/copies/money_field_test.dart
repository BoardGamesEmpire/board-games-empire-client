import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/money_field.dart';
import 'package:game_collection/src/values/currency_table.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart';
import 'package:reactive_forms/reactive_forms.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

class _MockGameCollectionRepository extends Mock
    implements GameCollectionRepository {}

class _MockBgeLogger extends Mock implements BgeLogger {}

const _name = 'price';

/// An amount's controls and their fields (#1134): the amount as it is typed,
/// and its currency.
void main() {
  MoneyControl controlOf({
    Money? initial,
    String currency = 'USD',
    String locale = 'en',
  }) => MoneyControl(initial: initial, currency: currency, locale: locale);

  void say(MoneyControl control, {String? amount, String? currency}) =>
      control.group.patchValue({
        MoneyControl.amount: ?amount,
        MoneyControl.currency: ?currency,
      });

  Iterable<String> amountErrors(MoneyControl control) =>
      control.group.control(MoneyControl.amount).errors.keys;

  Money money(int amount, String currency) =>
      Money(amount: amount, currency: currency);

  group('the control', () {
    test('with nothing typed is no amount, whatever the currency', () {
      final control = controlOf();
      expect(control.value, isNull);

      say(control, currency: 'JPY');

      expect(control.value, isNull);
      expect(control.group.valid, isTrue);
    });

    test('an amount always has a currency', () {
      final control = controlOf(currency: 'SEK');

      say(control, amount: '12.50');

      expect(control.value, money(1250, 'SEK'));
    });

    for (final (typed, currency, locale, minor) in [
      ('0', 'USD', 'en', 0),
      ('12', 'USD', 'en', 1200),
      ('12.5', 'USD', 'en', 1250),
      ('1,234.50', 'USD', 'en', 123450),
      ('1.234,50', 'EUR', 'de', 123450),
      ('1250', 'JPY', 'en', 1250),
      ('12.345', 'KWD', 'en', 12345),
      ('21474836.47', 'USD', 'en', 2147483647),
    ]) {
      test('"$typed" in $currency and $locale is $minor', () {
        final control = controlOf(currency: currency, locale: locale);

        say(control, amount: typed);

        expect(control.group.valid, isTrue);
        expect(control.value, money(minor, currency));
      });
    }

    for (final (typed, currency) in [
      ('12,50', 'USD'),
      ('12.345', 'USD'),
      ('12.5', 'JPY'),
      ('-1', 'USD'),
      (r'$12', 'USD'),
      ('twelve', 'USD'),
      ('12.', 'USD'),
      ('21474836.48', 'USD'),
      ('1,234', 'KWD'),
    ]) {
      test('"$typed" in $currency is refused, at the amount', () {
        final control = controlOf(currency: currency);

        say(control, amount: typed);

        expect(control.group.valid, isFalse);
        expect(amountErrors(control), [MoneyErrors.amount]);
        expect(
          control.group.control(MoneyControl.currency).valid,
          isTrue,
        );
      });
    }

    test('is judged again as the currency changes', () {
      final control = controlOf();
      say(control, amount: '12.50');
      expect(control.group.valid, isTrue);

      say(control, currency: 'JPY');
      expect(amountErrors(control), [MoneyErrors.amount]);

      say(control, currency: 'KWD');
      expect(control.group.valid, isTrue);
      expect(control.value, money(12500, 'KWD'));
    });

    group('of an amount there already', () {
      test('starts as it is written, and is unchanged', () {
        final control = controlOf(initial: money(1250, 'USD'));

        expect(control.group.value, {
          MoneyControl.amount: '12.50',
          MoneyControl.currency: 'USD',
        });
        expect(control.value, money(1250, 'USD'));
      });

      test('written another way is the same amount', () {
        final control = controlOf(initial: money(1250, 'USD'));

        say(control, amount: ' 12.5');

        expect(control.value, money(1250, 'USD'));
      });

      test('emptied is none', () {
        for (final blank in ['', '  ']) {
          final control = controlOf(initial: money(1250, 'USD'));
          say(control, amount: blank);

          expect(control.value, isNull);
          expect(control.group.valid, isTrue);
        }
      });

      test('takes another currency as another amount', () {
        final control = controlOf(initial: money(1250, 'USD'));

        say(control, currency: 'EUR');

        expect(control.value, money(1250, 'EUR'));
      });

      // Nothing the client reads says how many decimals it has.
      group('in a currency outside the table', () {
        final stored = money(1234, 'XDR');

        test('is shown, unchanged, and valid', () {
          final control = controlOf(initial: stored);

          expect(control.group.valid, isTrue);
          expect(control.value, stored);
          expect(
            control.group.control(MoneyControl.amount).value,
            contains('12.34'),
          );
        });

        test('can be cleared', () {
          final control = controlOf(initial: stored);
          say(control, amount: '');

          expect(control.group.valid, isTrue);
          expect(control.value, isNull);
        });

        test('can be replaced, in a currency of the table', () {
          final control = controlOf(initial: stored);
          say(control, amount: '15', currency: 'USD');

          expect(control.group.valid, isTrue);
          expect(control.value, money(1500, 'USD'));
        });

        test('cannot be changed in its own', () {
          final control = controlOf(initial: stored);
          say(control, amount: '15');

          expect(amountErrors(control), [MoneyErrors.fixedCurrency]);
        });

        test('is refused as it stands under another currency, which its '
            'words say nothing in', () {
          final control = controlOf(initial: stored);
          say(control, currency: 'USD');

          expect(amountErrors(control), [MoneyErrors.amount]);
        });

        for (final space in [' ', '\u{00A0}', '\u{202F}', '  ']) {
          test('put back with another space is unchanged ("$space")', () {
            final control = controlOf(initial: stored);
            say(control, amount: '');
            say(control, amount: ' XDR${space}12.34 ');

            expect(control.group.valid, isTrue);
            expect(control.value, stored);
          });
        }

        test('put back as it was is unchanged again', () {
          final control = controlOf(initial: stored);
          final text = control.group.control(MoneyControl.amount).value;
          say(control, amount: '15', currency: 'USD');
          say(control, amount: text as String, currency: 'XDR');

          expect(control.group.valid, isTrue);
          expect(control.value, stored);
        });
      });

      // The wire allows none of these, but a stored one must not be rewritten.
      test('past what the server stores is left as it is', () {
        final stored = money(2147483648, 'USD');
        final control = controlOf(initial: stored);

        expect(control.group.valid, isTrue);
        expect(control.value, stored);
      });
    });

    test('a refusal of the currency lands on it, and goes with the next '
        'change', () {
      for (final change in [
        (MoneyControl control) => say(control, currency: 'EUR'),
        (MoneyControl control) => say(control, amount: '13'),
      ]) {
        final control = controlOf(initial: money(1250, 'USD'))
          ..refuseCurrency(const ['USD']);
        final currency = control.group.control(MoneyControl.currency);
        expect(currency.errors, {
          MoneyErrors.currencyUnknown: ['USD'],
        });
        expect(control.group.valid, isFalse);

        change(control);

        expect(currency.errors, isEmpty);
        expect(control.group.valid, isTrue);
      }
    });
  });

  group('newAmountCurrency()', () {
    late _MockGameCollectionRepository repository;

    setUp(() => repository = _MockGameCollectionRepository());

    Future<String> given(String? last, {required String device}) {
      when(() => repository.lastCopyCurrency()).thenAnswer((_) async => last);
      return newAmountCurrency(repository, deviceLocale: device);
    }

    test('is the last one used', () async {
      expect(await given('SEK', device: 'en-DE'), 'SEK');
    });

    test("with none used, is the device's own", () async {
      expect(await given(null, device: 'en-DE'), 'EUR');
    });

    test('with none used in a region with none, is the dollar', () async {
      expect(await given(null, device: 'en'), 'USD');
    });

    test('leaves a currency the table does not have', () async {
      expect(await given('XDR', device: 'en-GB'), 'GBP');
    });

    test('that cannot be read is as though none was used', () async {
      when(
        () => repository.lastCopyCurrency(),
      ).thenThrow(StateError('disposed'));

      expect(
        await newAmountCurrency(repository, deviceLocale: 'en-GB'),
        'GBP',
      );
    });

    test('logs the type of what failed, and not its text', () async {
      final logger = _MockBgeLogger();
      final logged = <String>[];
      when(
        () => logger.warn(
          any(),
          error: any(named: 'error'),
          stackTrace: any(named: 'stackTrace'),
          context: any(named: 'context'),
        ),
      ).thenAnswer(
        (call) => logged.add(
          '${call.positionalArguments} ${call.namedArguments[#error]} '
          '${call.namedArguments[#context]}',
        ),
      );
      when(() => repository.lastCopyCurrency()).thenThrow(
        StateError('SELECT … parameters: A flea market'),
      );

      await newAmountCurrency(
        repository,
        deviceLocale: 'en-GB',
        logger: logger,
      );

      expect(logged.single, contains('StateError'));
      expect(logged.single, isNot(contains('flea')));
    });

    test("every region's is one an amount can be given in", () {
      expect(
        iso4217Decimals.keys.toSet(),
        containsAll(regionCurrencies.values.toSet()),
      );
    });
  });

  test('currencyChoices() offers the whole table, the likely ones first and '
      'each once', () {
    final choices = currencyChoices(['XDR', 'SEK', 'EUR', 'SEK']);

    expect(choices.take(4), ['XDR', 'SEK', 'EUR', 'AED']);
    expect(choices.toSet(), {'XDR', ...iso4217Decimals.keys});
    expect(choices, hasLength(iso4217Decimals.length + 1));
    final rest = choices.skip(3).toList();
    expect(rest, [...rest]..sort());
  });

  group('the field', () {
    late MoneyControl control;
    late FormGroup form;

    Future<void> show(
      WidgetTester tester, {
      Money? initial,
      String currency = 'USD',
      bool readOnly = false,
    }) async {
      control = controlOf(initial: initial, currency: currency);
      form = FormGroup({_name: control.group});
      addTearDown(form.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: BgeTheme.light(),
          localizationsDelegates:
              GameCollectionLocalizations.localizationsDelegates,
          supportedLocales: GameCollectionLocalizations.supportedLocales,
          home: Scaffold(
            body: ReactiveForm(
              formGroup: form,
              child: SingleChildScrollView(
                padding: EdgeInsets.all(BgeTokens.standard.spaceMd),
                child: MoneyField(
                  name: _name,
                  label: 'Price paid',
                  currencyLabel: 'Price paid currency',
                  currencies: currencyChoices([?initial?.currency, currency]),
                  locale: 'en',
                  readOnly: readOnly,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    final amountKey = MoneyField.amountKey(_name);
    final currencyKey = MoneyField.currencyKey(_name);

    Future<void> type(WidgetTester tester, String text) async {
      await tester.enterText(find.byKey(amountKey), text);
      await tester.pumpAndSettle();
    }

    Finder under(Key key, String text) =>
        find.descendant(of: find.byKey(key), matching: find.text(text));

    testWidgets('shows the amount, and its currency by code', (tester) async {
      await show(tester, initial: money(1250, 'EUR'));

      expect(under(amountKey, '12.50'), findsOneWidget);
      expect(under(currencyKey, 'EUR'), findsOneWidget);
    });

    testWidgets('opens its currencies on the one it has', (tester) async {
      await show(tester, initial: money(1250, 'SEK'));
      await tester.tap(find.byKey(currencyKey));
      await tester.pumpAndSettle();

      final items = tester
          .widgetList<MenuItemButton>(find.byType(MenuItemButton))
          .toList();
      expect(items.first.autofocus, isTrue);
      expect(((items.first.child! as Semantics).child! as Text).data, 'SEK');
    });

    // A phone in a comma region has only a comma on its decimal pad, and the
    // app is in English, so its "12.50" could not be typed there at all.
    testWidgets('asks for a keyboard with both separators, and no '
        'corrections', (tester) async {
      await show(tester);

      final field = tester.widget<EditableText>(find.byType(EditableText));
      expect(
        field.keyboardType,
        const TextInputType.numberWithOptions(decimal: true, signed: true),
      );
      expect(field.autocorrect, isFalse);
      expect(field.enableSuggestions, isFalse);
    });

    for (final (currency, typed, message) in [
      (
        'USD',
        '12,50',
        'Enter it like 12.50, with a period before the decimals, and at '
            r'most $21,474,836.47.',
      ),
      (
        'JPY',
        '12.5',
        'Enter it like 1250, with no decimals, and at most JP¥2,147,483,647.',
      ),
      (
        'KWD',
        'x',
        'Enter it like 12.500, with a period before the decimals, and at '
            'most KWD\u{00A0}2,147,483.647.',
      ),
    ]) {
      testWidgets('says how $currency is written, announced, where the amount '
          'is refused', (tester) async {
        final semantics = tester.ensureSemantics();
        await show(tester, currency: currency);
        await type(tester, typed);
        form.rejectSubmit();
        await tester.pumpAndSettle();

        expect(under(amountKey, message), findsOneWidget);
        expect(
          find.semantics.byPredicate(
            (node) =>
                node.label == message &&
                node.getSemanticsData().flagsCollection.isLiveRegion,
          ),
          findsOne,
        );
        expect(
          tester
              .widget<EditableText>(find.byType(EditableText))
              .focusNode
              .hasPrimaryFocus,
          isTrue,
        );
        semantics.dispose();
      });
    }

    testWidgets('says why an amount in a currency it cannot write is not '
        'changed', (tester) async {
      await show(tester, initial: money(1234, 'XDR'));
      await type(tester, '15');
      form.rejectSubmit();
      await tester.pumpAndSettle();

      expect(
        under(
          amountKey,
          "An amount in XDR can't be changed here. Clear it, put it back, or "
          'choose another currency.',
        ),
        findsOneWidget,
      );
    });

    for (final (currencies, message) in [
      (
        ['USD'],
        "This server doesn't accept USD. Choose another currency.",
      ),
      (
        ['USD', 'XAD'],
        "This server doesn't accept one of these: USD, XAD. Choose another "
            'currency.',
      ),
    ]) {
      testWidgets('a refused currency says so at the currency, announced, and '
          'takes the focus: $currencies', (tester) async {
        final semantics = tester.ensureSemantics();
        await show(tester, initial: money(1250, 'USD'));
        control.refuseCurrency(currencies);
        form.rejectSubmit();
        await tester.pumpAndSettle();

        expect(under(currencyKey, message), findsOneWidget);
        expect(
          find.semantics.byPredicate(
            (node) =>
                node.label == message &&
                node.getSemanticsData().flagsCollection.isLiveRegion,
          ),
          findsOne,
        );
        expect(
          find.descendant(
            of: find.byKey(currencyKey),
            matching: find.byWidgetPredicate(
              (w) => w is Focus && (w.focusNode?.hasPrimaryFocus ?? false),
            ),
          ),
          findsWidgets,
        );
        semantics.dispose();
      });
    }

    testWidgets('while a submit is in flight, both are read-only', (
      tester,
    ) async {
      await show(tester, initial: money(1250, 'USD'), readOnly: true);
      await tester.tap(find.byKey(currencyKey));
      await tester.pumpAndSettle();

      expect(find.byType(MenuItemButton), findsNothing);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).readOnly,
        isTrue,
      );
    });

    testWidgets('nothing is cut at 320dp and 2x text, closed or open', (
      tester,
    ) async {
      useViewSize(tester, const Size(320, 800));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await show(tester, initial: money(2147483647, 'USD'));
      await tester.tap(find.byKey(currencyKey));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
    });
  });
}
