import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/src/values/currency_table.dart';
import 'package:game_collection/src/values/money_format.dart';
import 'package:intl/number_symbols_data.dart' show numberFormatSymbols;
import 'package:models/domain.dart';

/// No-break space, and the narrow one French groups with.
const _nbsp = '\u{00A0}';
const _nnbsp = '\u{202F}';

int? _parse(String text, String currency, [String locale = 'en']) =>
    parseAmount(text, currency: currency, locale: locale);

String _format(int amount, String currency, [String locale = 'en']) =>
    formatMoney(Money(amount: amount, currency: currency), locale);

String? _edit(int amount, String currency, [String locale = 'en']) =>
    amountForEditing(Money(amount: amount, currency: currency), locale);

void main() {
  group('iso4217Decimals', () {
    const pinned = {
      'JPY': 0,
      'KRW': 0,
      'ISK': 0,
      'KWD': 3,
      'BHD': 3,
      'JOD': 3,
      'AFN': 2,
      'ALL': 2,
      'IQD': 3,
      'EUR': 2,
      'USD': 2,
      'CLF': 4,
      'UYW': 4,
    };
    for (final MapEntry(key: code, value: decimals) in pinned.entries) {
      test('$code has $decimals', () {
        expect(iso4217Decimals[code], decimals);
      });
    }

    test('gives ISO 4217 decimals, not the fewer CLDR has', () {
      // Every current code CLDR, and so `intl`, rounds to whole units, and
      // the standard does not.
      const cldrZero = [
        'AFN',
        'ALL',
        'COP',
        'HUF',
        'IDR',
        'IRR',
        'KPW',
        'LAK',
        'LBP',
        'MGA',
        'MMK',
        'PKR',
        'SOS',
        'SYP',
        'YER',
      ];
      for (final code in cldrZero) {
        expect(iso4217Decimals[code], 2, reason: code);
      }
    });

    test('lists the currencies that came and left last', () {
      expect(iso4217Decimals, containsPair('ZWG', 2));
      expect(iso4217Decimals, containsPair('XCG', 2));
      expect(iso4217Decimals, containsPair('SLE', 2));
      for (final gone in ['ANG', 'BGN', 'CUC', 'HRK', 'SLL', 'ZWL']) {
        expect(iso4217Decimals, isNot(contains(gone)), reason: gone);
      }
    });

    test('leaves out the codes with no smallest unit', () {
      for (final code in ['XAU', 'XDR', 'XTS', 'XXX']) {
        expect(iso4217Decimals, isNot(contains(code)), reason: code);
      }
    });

    test('is three capital letters to 0, 2, 3 or 4 decimals', () {
      expect(iso4217Decimals, hasLength(165));
      for (final MapEntry(key: code, value: decimals)
          in iso4217Decimals.entries) {
        expect(code, matches(RegExp(r'^[A-Z]{3}$')));
        expect(decimals, isIn(const [0, 2, 3, 4]), reason: code);
      }
    });

    test('has every currency a region uses', () {
      for (final MapEntry(key: region, value: code)
          in regionCurrencies.entries) {
        expect(region, matches(RegExp(r'^[A-Z]{2}$')));
        expect(iso4217Decimals, contains(code), reason: region);
      }
    });
  });

  group('parseAmount()', () {
    test('"1.234,50" in de is 123450 EUR minor units', () {
      expect(_parse('1.234,50', 'EUR', 'de'), 123450);
    });

    test('"1,234.50" in en is the same', () {
      expect(_parse('1,234.50', 'EUR'), 123450);
    });

    test('"1234" yen is 1234', () => expect(_parse('1234', 'JPY'), 1234));

    test('"12.345" dinar in en is 12345', () {
      expect(_parse('12.345', 'KWD'), 12345);
    });

    test('"12.345" dollars is refused, not rounded', () {
      expect(_parse('12.345', 'USD'), isNull);
      expect(_parse('12.500', 'USD'), isNull);
    });

    test('a non-breaking or narrow space group separator parses (fr)', () {
      for (final space in [' ', _nbsp, _nnbsp, '\u{2009}']) {
        expect(_parse('1${space}234,50', 'EUR', 'fr'), 123450);
      }
    });

    test('Arabic digits parse in ar', () {
      expect(_parse('١٢٣٤', 'EGP', 'ar'), 123400);
      expect(_parse('١٬٢٣٤٫٥٠', 'EGP', 'ar'), 123450);
      expect(_parse('١٬٢٣٤٫٥٠', 'EGP', 'ar_EG'), 123450);
    });

    test('Persian, Devanagari and full-width digits parse', () {
      expect(_parse('۱۲۳۴', 'IRR', 'fa'), 123400);
      expect(_parse('१,२३,४५६.५०', 'INR', 'mr'), 12345650);
      expect(_parse('１，２３４．５０', 'USD', 'ja'), 123450);
    });

    test('digits of two scripts in one amount are refused', () {
      expect(_parse('1٢', 'EGP', 'ar'), isNull);
    });

    test('no double-rounding: 0.29, 1.15 and 21474836.47', () {
      expect(_parse('0.29', 'USD'), 29);
      expect(_parse('1.15', 'USD'), 115);
      expect(_parse('21474836.47', 'USD'), 2147483647);
    });

    test('fewer decimals than the currency has are filled up', () {
      expect(_parse('12', 'USD'), 1200);
      expect(_parse('12.5', 'USD'), 1250);
      expect(_parse('12.5', 'KWD'), 12500);
      expect(_parse('1.5', 'CLF'), 15000);
      expect(_parse('.5', 'USD'), 50);
    });

    test('zero is an amount', () {
      expect(_parse('0', 'USD'), 0);
      expect(_parse('0.00', 'USD'), 0);
    });

    test('over the cap is null', () {
      expect(_parse('21474836.48', 'USD'), isNull);
      expect(_parse('21474837', 'USD'), isNull);
      expect(_parse('2147483647', 'JPY'), 2147483647);
      expect(_parse('2147483648', 'JPY'), isNull);
      expect(_parse('214748.3647', 'CLF'), 2147483647);
      expect(_parse('214748.3648', 'CLF'), isNull);
    });

    test('a digit string no integer holds is null, not wrapped round', () {
      expect(_parse('18446744073709551617', 'USD'), isNull);
      expect(_parse('9007199254740993', 'JPY'), isNull);
      expect(_parse('9' * 400, 'USD'), isNull);
      expect(_parse('0.${'0' * 400}', 'USD'), isNull);
    });

    test('leading zeros do not count against the length', () {
      expect(_parse('${'0' * 40}12.50', 'USD'), 1250);
    });

    test('spaces and direction marks around it are dropped', () {
      expect(_parse('  12.50 ', 'USD'), 1250);
      expect(_parse('${_nbsp}12.50$_nnbsp', 'USD'), 1250);
      expect(_parse('\u{200F}12.50\u{200E}', 'ILS', 'he'), 1250);
    });

    test('nothing, or no digits, is null', () {
      for (final text in ['', '   ', '.', ',', 'abc', '\u{200F}']) {
        expect(_parse(text, 'USD'), isNull, reason: '"$text"');
      }
    });

    test('a sign is refused, zero included', () {
      for (final text in ['-5', '+5', '−5', '-0', '5-', '(5)']) {
        expect(_parse(text, 'USD'), isNull, reason: text);
      }
    });

    test('a currency or a letter typed in is refused: the field beside it '
        'says the currency', () {
      for (final text in [r'$12.50', '12.50 €', 'USD 12', '1e3', '0x10']) {
        expect(_parse(text, 'USD'), isNull, reason: text);
      }
    });

    test('a decimal separator with nothing after it is refused', () {
      expect(_parse('12.', 'USD'), isNull);
      expect(_parse('12,', 'EUR', 'de'), isNull);
    });

    test('two decimal separators, or a group after one, are refused', () {
      for (final text in ['1.2.3', '1..2', '1.234,50', '1,234.50,0']) {
        expect(_parse(text, 'USD'), isNull, reason: text);
      }
    });

    test('misplaced group separators are refused', () {
      const texts = [
        '1,2,3',
        '1,23',
        '12,34',
        '1234,567',
        '1,2345',
        '1,,234',
        ',234',
        '1,234,',
        '1,23,456',
        '1 234',
      ];
      for (final text in texts) {
        expect(_parse(text, 'USD'), isNull, reason: text);
      }
    });

    test("the other locale's decimal separator is refused, not read as a "
        'group', () {
      expect(_parse('12,50', 'USD'), isNull);
      expect(_parse('12.50', 'EUR', 'de'), isNull);
      expect(_parse('12.50', 'EUR', 'fr'), isNull);
      expect(_parse('1.234', 'USD'), isNull);
      expect(_parse('1.234', 'JPY'), isNull);
    });

    test('a grouped number that starts with zero is refused', () {
      expect(_parse('0,123', 'USD'), isNull);
      expect(_parse('00.123', 'EUR', 'de'), isNull);
    });

    test('a lone group reads as one where three decimals are impossible', () {
      expect(_parse('1,234', 'USD'), 123400);
      expect(_parse('1.234', 'EUR', 'de'), 123400);
      expect(_parse('1,234', 'JPY'), 1234);
    });

    test('a lone comma or stop that could be the decimal separator of a '
        'currency with three decimals is refused', () {
      expect(_parse('12,345', 'KWD'), isNull);
      expect(_parse('12.345', 'KWD', 'de'), isNull);
      expect(_parse('1,234', 'CLF'), isNull);
    });

    test('in such a currency a group nothing could mistake is read', () {
      expect(_parse('1,234,567', 'KWD'), 1234567000);
      expect(_parse('12,345.600', 'KWD'), 12345600);
      expect(_parse('12${_nnbsp}345', 'KWD', 'fr'), 12345000);
      expect(_parse('١٢٬٣٤٥', 'KWD', 'ar'), 12345000);
    });

    test('groups cut by two kinds of separator are refused', () {
      expect(_parse('1,234٬567', 'EGP', 'ar'), isNull);
      expect(_parse('1,234,567', 'EGP', 'ar'), 123456700);
      expect(_parse('1٬234٬567', 'EGP', 'ar'), 123456700);
    });

    test('Swiss apostrophes group, straight or curly', () {
      expect(_parse("1'234.50", 'CHF', 'de_CH'), 123450);
      expect(_parse('1’234.50', 'CHF', 'de_CH'), 123450);
      expect(_parse("1'234.50", 'CHF'), isNull);
    });

    test('Indian grouping is read where the locale uses it', () {
      for (final locale in ['en_IN', 'hi', 'ta']) {
        expect(_parse('1,23,456.50', 'INR', locale), 12345650);
        expect(_parse('123,456.50', 'INR', locale), 12345650);
        expect(_parse('1,2,345', 'INR', locale), isNull);
        expect(_parse('123,45,678', 'INR', locale), isNull);
        expect(_parse('12,34,567', 'INR', locale), 123456700);
        expect(_parse('1,234,56,789', 'INR', locale), isNull);
      }
    });

    test('a hyphenated locale reads as an underscored one', () {
      expect(_parse('1.234,50', 'EUR', 'de-DE'), 123450);
      expect(_parse("1'234.50", 'CHF', 'de-CH'), 123450);
    });

    test('a locale with no data reads as en', () {
      expect(_parse('1,234.50', 'USD', 'xx'), 123450);
      expect(_parse('1,234.50', 'USD', ''), 123450);
    });

    test('a currency the table does not have is refused: its decimals would '
        'be a guess', () {
      for (final code in ['ZZZ', 'HRK', 'XXX', 'usd', '']) {
        expect(_parse('12.34', code), isNull, reason: code);
      }
    });
  });

  group('formatMoney()', () {
    test('writes the amount as the locale does', () {
      expect(_format(123450, 'USD'), r'$1,234.50');
      expect(_format(123450, 'EUR'), '€1,234.50');
      expect(_format(123450, 'EUR', 'de'), '1.234,50$_nbsp€');
      expect(_format(123450, 'EUR', 'fr'), '1${_nnbsp}234,50$_nbsp€');
      expect(_format(12345650, 'INR', 'en_IN'), '₹1,23,456.50');
      expect(
        _format(123450, 'EGP', 'ar_EG'),
        '\u{200F}١٬٢٣٤٫٥٠${_nbsp}EGP',
      );
    });

    test("uses the table's decimals, never CLDR's", () {
      expect(_format(1234, 'JPY', 'ja'), '¥1,234');
      expect(_format(12345, 'KWD'), 'KWD${_nbsp}12.345');
      expect(_format(1234, 'AFN'), 'AFN${_nbsp}12.34');
      expect(_format(1234, 'ALL'), 'ALL${_nbsp}12.34');
      expect(_format(1234, 'IQD'), 'IQD${_nbsp}1.234');
      expect(_format(123456, 'CLF'), 'CLF${_nbsp}12.3456');
    });

    test('pads a small amount', () {
      expect(_format(0, 'USD'), r'$0.00');
      expect(_format(5, 'USD'), r'$0.05');
      expect(_format(5, 'KWD'), 'KWD${_nbsp}0.005');
      expect(_format(0, 'JPY'), 'JP¥0');
    });

    test('the cap loses nothing', () {
      expect(_format(2147483647, 'USD'), r'$21,474,836.47');
      expect(_format(2147483647, 'CLF'), 'CLF${_nbsp}214,748.3647');
    });

    test('a symbol two currencies share names the one it is', () {
      expect(_format(1000, 'CAD'), r'CA$10.00');
      expect(_format(1000, 'CAD', 'en_CA'), r'$10.00');
      expect(_format(1000, 'USD', 'en_CA'), r'US$10.00');
      expect(_format(1000, 'JMD', 'en_JM'), r'$10.00');
      expect(_format(1000, 'USD', 'en_JM'), r'US$10.00');
      expect(_format(1000, 'GBP'), '£10.00');
      expect(_format(1000, 'GBP', 'en_FK'), 'GBP${_nbsp}10.00');
      expect(_format(1000, 'CNY', 'zh'), '¥10.00');
      // Many currencies are a dollar in Latin America, and none is its own.
      expect(_format(1000, 'MXN', 'es_419'), r'MX$10.00');
      expect(_format(1000, 'MXN', 'es_MX'), r'$10.00');
      expect(_format(1000, 'JPY', 'zh'), 'JP¥1,000');
    });

    test('an unknown code shows the raw amount with its code at 2 decimals, '
        'never throws', () {
      expect(_format(1234, 'ZZZ'), 'ZZZ${_nbsp}12.34');
      expect(_format(1234, 'XXX', 'de'), '12,34${_nbsp}XXX');
      for (final code in ['', 'x', "'", '¤', '#', 'toolong', ';0']) {
        expect(() => _format(1234, code), returnsNormally, reason: code);
      }
    });

    test('never throws for a locale with no data', () {
      expect(_format(123450, 'USD', 'xx'), contains('1,234.50'));
      expect(_format(123450, 'USD', ''), contains('1,234.50'));
      expect(_format(123450, 'USD', 'C.UTF-8'), contains('1,234.50'));
    });

    test('never throws for an amount the server should not send', () {
      expect(_format(-123450, 'USD'), r'-$1,234.50');
      expect(_format(-5, 'KWD'), '-KWD${_nbsp}0.005');
      // The smallest there is, which has no positive of its own.
      final smallest = int.parse('-9223372036854775808');
      expect(_format(smallest, 'JPY'), '-JP¥9,223,372,036,854,775,808');
      expect(_format(smallest, 'USD'), r'-$92,233,720,368,547,758.08');
      for (final locale in numberFormatSymbols.keys) {
        for (final code in ['JPY', 'USD', 'KWD', 'CLF', 'ZZZ']) {
          expect(
            () => _format(smallest, code, locale),
            returnsNormally,
            reason: '$code in $locale',
          );
        }
      }
    });

    test('every code in every locale ends in its own decimals', () {
      for (final locale in numberFormatSymbols.keys) {
        final symbols = numberFormatSymbols[locale]!;
        for (final MapEntry(key: code, value: decimals)
            in iso4217Decimals.entries) {
          final text = _format(2147483647, code, locale);
          final written = text.replaceAll(
            RegExp(r'[^\p{Nd}]', unicode: true),
            '',
          );
          final zero = symbols.ZERO_DIGIT.codeUnitAt(0);
          expect(
            String.fromCharCodes([
              for (final unit in written.codeUnits) unit - zero + 0x30,
            ]),
            '2147483647',
            reason: '$code in $locale',
          );
          if (decimals == 0) continue;
          expect(
            text,
            matches(
              RegExp(
                '${RegExp.escape(symbols.DECIMAL_SEP)}'
                '\\p{Nd}{$decimals}(?!\\p{Nd})',
                unicode: true,
              ),
            ),
            reason: '$code in $locale',
          );
        }
      }
    });
  });

  group('amountForEditing()', () {
    test('is the amount with its decimals, no currency and no groups', () {
      expect(_edit(123450, 'USD'), '1234.50');
      expect(_edit(123450, 'EUR', 'de'), '1234,50');
      expect(_edit(1234567, 'JPY', 'ja'), '1234567');
      expect(_edit(12345, 'KWD'), '12.345');
      expect(_edit(5, 'CLF'), '0.0005');
      expect(_edit(123450, 'EGP', 'ar_EG'), '١٢٣٤٫٥٠');
    });

    test('is null where parseAmount() would refuse it', () {
      expect(_edit(1234, 'ZZZ'), isNull);
      expect(_edit(-1, 'USD'), isNull);
      expect(_edit(2147483648, 'USD'), isNull);
    });

    test('reads back as the amount, every code in every locale', () {
      const amounts = [
        0, 1, 9, 10, 99, 100, 115, 999, 1000, 1001, 9999, 10000, 12345, //
        100000, 123456, 1000000, 1234567, 99999999, 2147483646, 2147483647,
      ];
      for (final locale in numberFormatSymbols.keys) {
        for (final code in iso4217Decimals.keys) {
          for (final amount in amounts) {
            expect(
              _parse(_edit(amount, code, locale)!, code, locale),
              amount,
              reason: '$amount $code in $locale',
            );
          }
        }
      }
    });
  });

  test('a whole amount as formatMoney() shows it, its currency left out, reads '
      'back', () {
    for (final locale in numberFormatSymbols.keys) {
      for (final code in const ['USD', 'JPY', 'KWD', 'CLF']) {
        for (final whole in const [1234, 12345, 123456]) {
          final scale = [1, 10, 100, 1000, 10000][iso4217Decimals[code]!];
          final shown = _format(whole * scale, code, locale);
          final typed = RegExp(
            r'\p{Nd}(?:.*\p{Nd})?',
            unicode: true,
          ).stringMatch(shown)!;
          expect(
            _parse(typed, code, locale),
            whole * scale,
            reason: '"$typed" $code in $locale',
          );
        }
      }
    }
  });

  group('localCurrency()', () {
    test("is the region's currency", () {
      const expected = {
        'en_US': 'USD',
        'en-GB': 'GBP',
        'en_DE': 'EUR',
        'fr_SN': 'XOF',
        'fr_CA': 'CAD',
        'de_CH': 'CHF',
        'ja_JP': 'JPY',
        'bg_BG': 'EUR',
        'nl_CW': 'XCG',
        'en_LS': 'LSL',
        'ar_KW': 'KWD',
      };
      for (final MapEntry(key: locale, value: currency) in expected.entries) {
        expect(localCurrency(locale), currency, reason: locale);
      }
    });

    test('reads past a script, and a platform encoding', () {
      expect(localCurrency('sr_Latn_RS'), 'RSD');
      expect(localCurrency('zh-Hant-TW'), 'TWD');
      expect(localCurrency('en_US.UTF-8'), 'USD');
      expect(localCurrency('en_us'), 'USD');
    });

    test('is null for a locale with no region', () {
      for (final locale in ['en', 'ja', 'sr_Latn', 'C', 'POSIX', '', 'US']) {
        expect(localCurrency(locale), isNull, reason: locale);
      }
    });

    test('is null for a region that has no one currency, or is unknown', () {
      for (final locale in ['es_419', 'en_001', 'en_AQ', 'en_XX', 'en_ZZ']) {
        expect(localCurrency(locale), isNull, reason: locale);
      }
    });

    test('takes no extension for a region', () {
      expect(localCurrency('en-u-cu-eur'), isNull);
      expect(localCurrency('en-x-us'), isNull);
      expect(localCurrency('en-US-u-hc-h23'), 'USD');
    });
  });
}
