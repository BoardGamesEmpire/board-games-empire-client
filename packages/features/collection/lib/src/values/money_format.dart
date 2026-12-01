import 'package:game_collection/src/values/currency_table.dart';
import 'package:intl/intl.dart';
import 'package:intl/number_symbols.dart';
import 'package:models/domain.dart';

/// The decimals an amount is shown with when [iso4217Decimals] does not have
/// its currency. It is never read back with them: see [parseAmount].
const int _unknownDecimals = 2;

/// [money] as [locale] writes it, with its currency: `$1,234.50`,
/// `1.234,50 €`, `KWD 12.345` (#1134).
///
/// Built from the amount's own digits and the decimals of [iso4217Decimals],
/// so nothing is rounded and `intl`'s decimals are never used. A symbol is
/// shown only when it can be no other currency's: `$` is the locale's own
/// dollar, and the rest are `US$` or `CA$`. A currency with no such symbol
/// shows its code.
///
/// A currency the table does not have shows its code at two decimals, and a
/// locale with no data reads as `en`. Never throws.
String formatMoney(Money money, String locale) {
  final verified = _verifiedLocale(locale);
  final number = NumberFormat.decimalPattern(verified);
  final decimals = iso4217Decimals[money.currency] ?? _unknownDecimals;
  final (:whole, :fraction) = _split(money.amount, decimals);

  final currency = NumberFormat.currency(
    locale: verified,
    name: money.currency,
    symbol: _symbolOf(money.currency, locale, number),
    decimalDigits: 0,
  );
  final negative = money.amount < 0;
  final prefix = negative ? currency.negativePrefix : currency.positivePrefix;
  final suffix = negative ? currency.negativeSuffix : currency.positiveSuffix;

  return [
    prefix,
    // A code is not run into the digits, as a sign is: `USD 12`, `$12`.
    if (_endsInLetter.hasMatch(prefix)) _nbsp,
    _grouped(whole, number),
    if (fraction.isNotEmpty) ...[
      number.symbols.DECIMAL_SEP,
      _localDigits(fraction, number.symbols),
    ],
    if (_startsWithLetter.hasMatch(suffix)) _nbsp,
    suffix,
  ].join();
}

/// [money]'s amount as a field starts with it, for editing: the currency's
/// decimals and [locale]'s digits and decimal separator, with no currency and
/// no groups (#1134). [parseAmount] reads it back as the same amount, whatever
/// the currency and locale.
///
/// Null when [parseAmount] would refuse it: a currency [iso4217Decimals] does
/// not have, or an amount past what the server stores. Such an amount can be
/// shown and cleared, but its decimals are not known well enough to edit.
String? amountForEditing(Money money, String locale) {
  final decimals = iso4217Decimals[money.currency];
  if (decimals == null || money.amount < 0 || money.amount > maxMoneyAmount) {
    return null;
  }

  final symbols = NumberFormat.decimalPattern(_verifiedLocale(locale)).symbols;
  final (:whole, :fraction) = _split(money.amount, decimals);
  final digits = _localDigits('$whole', symbols);
  return fraction.isEmpty
      ? digits
      : '$digits${symbols.DECIMAL_SEP}${_localDigits(fraction, symbols)}';
}

/// The mark [locale] writes before an amount's decimals, for a field to name
/// where [parseAmount] refused what was typed (#1134).
String decimalSeparatorOf(String locale) =>
    NumberFormat.decimalPattern(_verifiedLocale(locale)).symbols.DECIMAL_SEP;

/// The amount [text] says, in [currency]'s minor units, or null when it does
/// not say one for certain (#1134).
///
/// Read digit by digit into an integer, so nothing is rounded: an amount with
/// more decimals than the currency has is refused, trailing zeros and all.
/// Refused too are a sign, a currency, a letter, an amount over
/// [maxMoneyAmount], and any [currency] that [iso4217Decimals] does not have.
///
/// Separators are [locale]'s. Reading one as the other is wrong by a factor of
/// 100 or 1000, so whatever could be either is refused:
/// - A group separator must part exactly the groups the locale writes, so the
///   other convention's decimal separator is never taken for one: `12,50` is
///   refused in `en`, and `1234.50` in `de`.
/// - One comma or stop, with three digits after it and no decimal separator,
///   groups thousands only where the currency could not have three decimals.
///   `1,234` is 1234 dollars or yen in `en`, and refused for a dinar, where it
///   may be meant for 1.234.
/// - A grouped number does not start with zero: `0,123` is a decimal.
/// - Nothing follows a decimal separator that ends the text.
///
/// The digits can be of any script `intl` writes, or full-width, whatever the
/// locale, but of one script throughout. A space of any width is the same
/// group separator, as is either apostrophe. Spaces around the amount are
/// dropped, and direction marks wherever they are.
int? parseAmount(
  String text, {
  required String currency,
  required String locale,
}) {
  final decimals = iso4217Decimals[currency];
  if (decimals == null) {
    return null;
  }

  final typed = _TypedAmount.tryRead(
    text,
    NumberFormat.decimalPattern(_verifiedLocale(locale)).symbols,
  );
  if (typed == null ||
      typed.fraction.length > decimals ||
      (typed.couldBeDecimal && decimals >= 3)) {
    return null;
  }

  // Refused by length before it is an integer: past 2^53 one is inexact on the
  // web, and past 2^63 it does not parse. Ten digits with four decimals fit.
  final whole = typed.whole.replaceFirst(_leadingZeros, '');
  if (whole.length > 10) {
    return null;
  }
  final digits = whole + typed.fraction.padRight(decimals, '0');
  final amount = digits.isEmpty ? 0 : int.parse(digits);
  return amount > maxMoneyAmount ? null : amount;
}

/// The currency of [locale]'s region, or null when [locale] names no region, or
/// one with no currency of its own (#1134).
///
/// From the region alone: `en_DE` is the euro. A language says nothing about
/// what its speaker pays in, and `intl` answers for one anyway, so it is not
/// asked. Takes a platform's locale too, such as `en_US.UTF-8`.
String? localCurrency(String locale) {
  for (final part in locale.split(_localeSeparators).skip(1)) {
    // A single letter starts an extension, whose parts are not regions.
    if (part.length == 1) {
      return null;
    }
    if (part.length == 2) {
      return regionCurrencies[part.toUpperCase()];
    }
  }
  return null;
}

/// An amount as it was typed: its digits, in ASCII, with the separators read.
final class _TypedAmount {
  const _TypedAmount({
    required this.whole,
    required this.fraction,
    required this.couldBeDecimal,
  });

  /// [text] in the conventions [symbols] gives, or null when it is not an
  /// amount in them.
  static _TypedAmount? tryRead(String text, NumberSymbols symbols) {
    final decimalSeparator = _canonical(symbols.DECIMAL_SEP);
    final groupSeparator = _canonical(symbols.GROUP_SEP);

    // The digits between separators: the whole part's groups, then the
    // fraction once there is a decimal separator.
    final parts = [StringBuffer()];
    String? grouping;
    var inFraction = false;
    int? script;

    for (final unit in text.replaceAll(_directionMarks, '').trim().codeUnits) {
      if (_zeroOf(unit) case final zero?) {
        if (zero != (script ??= zero)) {
          return null;
        }
        parts.last.writeCharCode(_asciiZero + unit - zero);
        continue;
      }

      // Nothing separates after the decimal separator.
      if (inFraction) {
        return null;
      }
      final separator = _canonical(String.fromCharCode(unit));
      if (separator == decimalSeparator || separator == _arabicDecimal) {
        inFraction = true;
      } else if (separator == groupSeparator || separator == _arabicGroup) {
        if (separator != (grouping ??= separator)) {
          return null;
        }
      } else {
        return null;
      }
      parts.add(StringBuffer());
    }

    final digits = [for (final part in parts) part.toString()];
    final fraction = inFraction ? digits.removeLast() : '';
    if (inFraction && fraction.isEmpty) {
      return null;
    }
    final whole = digits.join();
    if (whole.isEmpty && fraction.isEmpty) {
      return null;
    }
    if (digits.length > 1 && !_isGrouped(digits, indian: _isIndian(symbols))) {
      return null;
    }

    return _TypedAmount(
      whole: whole,
      fraction: fraction,
      couldBeDecimal:
          digits.length == 2 &&
          !inFraction &&
          (grouping == '.' || grouping == ','),
    );
  }

  /// The digits before the decimal separator, groups joined.
  final String whole;

  /// The digits after it, or empty when there is none.
  final String fraction;

  /// Whether the one group separator could have been meant as a decimal one.
  final bool couldBeDecimal;

  /// Whether [groups] are cut as thousands are: threes after a first of one to
  /// three, or, where [indian], twos and a last three after a first of one or
  /// two.
  static bool _isGrouped(List<String> groups, {required bool indian}) {
    final first = groups.first;
    if (first.isEmpty || first.startsWith('0') || groups.last.length != 3) {
      return false;
    }
    final between = groups.getRange(1, groups.length - 1);
    return (first.length <= 3 && between.every((g) => g.length == 3)) ||
        (indian && first.length <= 2 && between.every((g) => g.length == 2));
  }

  static bool _isIndian(NumberSymbols symbols) =>
      symbols.DECIMAL_PATTERN.contains(_indianGroups) ||
      symbols.CURRENCY_PATTERN.contains(_indianGroups);

  /// [separator] as it is compared: one of a kind for the spaces, the
  /// apostrophes, and the full-width comma and stop.
  static String _canonical(String separator) => switch (separator) {
    '\u{00A0}' || '\u{2009}' || '\u{202F}' => ' ',
    '\u{2019}' => "'",
    '\u{FF0C}' => ',',
    '\u{FF0E}' => '.',
    _ => separator,
  };

  /// The zero of the script [unit] is a digit of, or null when it is no digit.
  static int? _zeroOf(int unit) {
    for (final zero in _zeros) {
      if (unit >= zero && unit <= zero + 9) {
        return zero;
      }
    }
    return null;
  }

  /// The zero of each script `intl` writes numbers in, and the full-width one:
  /// ASCII, Arabic, Persian, Devanagari, Bengali, Myanmar.
  static const List<int> _zeros = [
    _asciiZero,
    0x0660,
    0x06F0,
    0x0966,
    0x09E6,
    0x1040,
    0xFF10,
  ];

  /// The Arabic separators, which are never each other's, so they are read in
  /// every locale.
  static const _arabicDecimal = '\u{066B}';
  static const _arabicGroup = '\u{066C}';

  static const _indianGroups = ',##,';
}

const int _asciiZero = 0x30;

const String _nbsp = '\u{00A0}';

final RegExp _leadingZeros = RegExp('^0+');
final RegExp _directionMarks = RegExp('[\u{061C}\u{200E}\u{200F}]');
final RegExp _localeSeparators = RegExp('[-_.@]');
final RegExp _endsInLetter = RegExp(r'\p{L}$', unicode: true);
final RegExp _startsWithLetter = RegExp(r'^\p{L}', unicode: true);

/// The symbols CLDR gives in every locale but the currency's own, each of them
/// one currency's.
const Map<String, String> _distinctSymbols = {
  'AUD': r'A$',
  'BRL': r'R$',
  'CAD': r'CA$',
  'CNY': 'CN¥',
  'EUR': '€',
  'GBP': '£',
  'HKD': r'HK$',
  'ILS': '₪',
  'INR': '₹',
  'JPY': 'JP¥',
  'KRW': '₩',
  'MXN': r'MX$',
  'NZD': r'NZ$',
  'PHP': '₱',
  'TWD': r'NT$',
  'USD': r'US$',
  'VND': '₫',
  'XCD': r'EC$',
};

/// The symbol [code] is shown by in [locale]: its short sign where it is the
/// locale's own currency, else one no other currency has, else its code.
String _symbolOf(String code, String locale, NumberFormat format) {
  final own = localCurrency(locale) ?? _languageCurrency(locale, format);
  final ownSign = own == null ? null : _signOf(own, format);
  if (code == own && ownSign != null) {
    return ownSign;
  }

  final distinct = _distinctSymbols[code];
  return distinct == null || distinct == ownSign ? code : distinct;
}

/// The currency `intl` writes for a language with no region: `en` the US
/// dollar, `ja` the yen. Null for a locale it answers with another's data, and
/// for one that names part of the world, such as `es_419`, where many
/// currencies are a dollar.
String? _languageCurrency(String locale, NumberFormat format) =>
    locale == format.locale && !locale.contains(_localeSeparators)
    ? format.symbols.DEF_CURRENCY_CODE
    : null;

/// `intl`'s short sign for [code] where it is one mark, such as `$`. Its longer
/// ones are words several currencies share, such as `kr` and `din`.
String? _signOf(String code, NumberFormat format) {
  final symbol = format.simpleCurrencySymbol(code);
  return symbol.length == 1 && !_endsInLetter.hasMatch(symbol) ? symbol : null;
}

/// The locale `intl` has number data for that is nearest [locale], or `en`.
///
/// [locale] is one the app ships, the one the screen is written in, and not the
/// device's. A regional locale `intl` lacks falls back to its language, whose
/// separators can be the other way round: `es_PA` writes `1,234.50` and gets
/// `es`, which reads that comma as the decimal separator.
String _verifiedLocale(String locale) =>
    Intl.verifiedLocale(
      locale,
      NumberFormat.localeExists,
      onFailure: (_) => 'en',
    ) ??
    'en';

/// [amount] cut where its [decimals] begin: the whole part, which keeps its
/// sign, and the digits after it.
///
/// Nothing is negated or parsed, since the smallest integer has no positive and
/// its digits do not parse.
({int whole, String fraction}) _split(int amount, int decimals) {
  final scale = const [1, 10, 100, 1000, 10000][decimals];
  final fraction = amount.remainder(scale).abs();
  return (
    whole: amount ~/ scale,
    fraction: decimals == 0 ? '' : '$fraction'.padLeft(decimals, '0'),
  );
}

/// [whole] in [number]'s digits and groups, without its sign.
String _grouped(int whole, NumberFormat number) {
  final text = number.format(whole);
  return whole < 0
      ? text.substring(
          number.negativePrefix.length,
          text.length - number.negativeSuffix.length,
        )
      : text;
}

/// The ASCII [digits] in the script [symbols] writes.
String _localDigits(String digits, NumberSymbols symbols) {
  final zero = symbols.ZERO_DIGIT.codeUnitAt(0);
  return String.fromCharCodes([
    for (final unit in digits.codeUnits) unit - _asciiZero + zero,
  ]);
}
