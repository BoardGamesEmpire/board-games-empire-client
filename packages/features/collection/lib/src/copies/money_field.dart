import 'package:flutter/material.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/values/currency_table.dart';
import 'package:game_collection/src/values/money_format.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart';
import 'package:reactive_forms/reactive_forms.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// The errors an amount's checks set (#1134). None holds the amount.
abstract final class MoneyErrors {
  /// On an amount that isn't one in its currency.
  static const amount = 'moneyAmount';

  /// On an amount changed in a currency the table doesn't have. Its value is
  /// the currency.
  static const fixedCurrency = 'moneyFixedCurrency';

  /// On a currency the server refused. Its value is the currencies it can be
  /// that were refused: more than one where it didn't say which.
  static const currencyUnknown = 'moneyCurrencyUnknown';
}

/// The currency a new amount starts in (#1134): the one the user last gave a
/// copy's money in, else the one of [deviceLocale]'s region, else US dollars.
///
/// [deviceLocale] is the device's, not the app's: it says where the user is,
/// where the app's says only how they read.
///
/// A currency the table doesn't have is left, since no amount of one can be
/// read back. A last one that can't be read, as after the session ended, is
/// none. Never throws.
Future<String> newAmountCurrency(
  GameCollectionRepository repository, {
  required String deviceLocale,
  BgeLogger? logger,
}) async {
  String? last;
  try {
    last = await repository.lastCopyCurrency();
  } on Object catch (error, stackTrace) {
    (logger ?? BgeLogger('bge.collection.copy_form')).warn(
      'Could not read the currency last used',
      stackTrace: stackTrace,
      // By its type alone, as every storage failure over copies is: its text
      // can hold values.
      context: {'error': '${error.runtimeType}'},
    );
  }
  return last != null && iso4217Decimals.containsKey(last)
      ? last
      : localCurrency(deviceLocale) ?? 'USD';
}

/// The currencies an amount can be given in: [first], in its order, then the
/// rest of the table by code (#1134).
///
/// The server accepts what its own runtime lists, which lacks a few of them.
/// They are offered all the same, and its refusal shows at the currency: what
/// it lacks depends on the server, and a code left out here could be one
/// another server takes.
List<String> currencyChoices(Iterable<String> first) => [
  ...{...first, ...iso4217Decimals.keys.toList()..sort()},
];

/// An amount's controls (#1134): what is typed, and its currency.
///
/// A form takes [group] under a name of its own, and builds the [MoneyField]
/// of that name.
///
/// The currency always has a value, so an amount never lacks one, and an empty
/// amount is none whatever the currency.
///
/// ## An amount that was there
///
/// It starts as it is written, and as long as both are as they started it is
/// [initial] itself: what nobody touched is never read back, so it can't be
/// changed by that. One in a currency the table doesn't have, or past what the
/// server stores, starts as it is shown on the page. It can be cleared, or
/// replaced by an amount in a currency the table does have, and is refused
/// when it is changed in its own: how many decimals that has isn't known.
final class MoneyControl {
  MoneyControl({required String currency, required this.locale, this.initial})
    : _currency = initial?.currency ?? currency;

  static const String amount = 'amount';
  static const String currency = 'currency';

  /// The amount the controls start with, or null for none.
  final Money? initial;

  /// The app's locale, which the amount is written and read in.
  final String locale;

  /// The currency the controls start with.
  final String _currency;

  late final String _initialText = switch (initial) {
    null => '',
    final money =>
      amountForEditing(money, locale) ?? formatMoney(money, locale),
  };

  /// The controls. Its check is on the group, not on the amount, which can't
  /// be judged without its currency.
  late final FormGroup group = FormGroup(
    {
      amount: FormControl<String>(value: _initialText),
      currency: FormControl<String>(value: _currency),
    },
    validators: [Validators.delegate(_check)],
  );

  /// The amount said, or null when there is none or it isn't one.
  Money? get value => _moneyOf(group);

  /// Puts the server's refusal of one of [currencies] on the currency, until
  /// either control changes.
  void refuseCurrency(List<String> currencies) => group
      .control(currency)
      .setErrors({MoneyErrors.currencyUnknown: currencies}, markAsDirty: false);

  /// Takes a refusal off the currency.
  void clearRefusal() =>
      group.control(currency).removeError(MoneyErrors.currencyUnknown);

  /// [text] with each run of spaces, of any width, as one, and none round it:
  /// an amount is shown with spaces a keyboard doesn't have.
  static String _words(String text) => text.replaceAll(_spaces, ' ').trim();

  static final RegExp _spaces = RegExp(r'\s+');

  static String _typed(FormGroup group) =>
      group.control(amount).value as String? ?? '';

  static String _code(FormGroup group) =>
      group.control(currency).value! as String;

  Money? _moneyOf(FormGroup group) {
    final typed = _typed(group);
    final code = _code(group);
    if (code == _currency && _words(typed) == _words(_initialText)) {
      return initial;
    }
    final minor = parseAmount(typed, currency: code, locale: locale);
    return minor == null ? null : Money(amount: minor, currency: code);
  }

  /// Sets the amount's error, and clears both controls' where there is none, a
  /// refusal from before the change included.
  Map<String, dynamic>? _check(AbstractControl<dynamic> control) {
    if (control is! FormGroup) return null;
    final code = _code(control);
    final fine = _typed(control).trim().isEmpty || _moneyOf(control) != null;
    control
        .control(amount)
        .setErrors(
          fine
              ? const {}
              : iso4217Decimals.containsKey(code)
              ? {MoneyErrors.amount: true}
              : {MoneyErrors.fixedCurrency: code},
          markAsDirty: false,
        );
    control.control(currency).setErrors(const {}, markAsDirty: false);
    return null;
  }
}

/// An amount of money (#1134): the amount, over the menu of its currency.
///
/// Reads the [MoneyControl] whose group the enclosing form holds as [name].
///
/// The keyboard offers both separators: a decimal pad has only the one of the
/// device's region, which need not be the one the app's locale reads. What is
/// typed with the wrong one is refused rather than read, with an example of
/// the right one.
class MoneyField extends StatelessWidget {
  const MoneyField({
    required this.name,
    required this.label,
    required this.currencyLabel,
    required this.currencies,
    required this.locale,
    this.readOnly = false,
    super.key,
  });

  static Key amountKey(String name) => Key('$name.amount');
  static Key currencyKey(String name) => Key('$name.currency');

  /// The name of the amount's group in the enclosing form.
  final String name;

  final String label;

  /// Names the currency's menu, which is read on its own.
  final String currencyLabel;

  /// The currencies offered, the one the control starts with among them
  /// ([currencyChoices]).
  final List<String> currencies;

  /// The locale the control reads the amount in, which what is refused is
  /// explained in.
  final String locale;

  /// Whether a submit is in flight.
  final bool readOnly;

  /// An amount of [currency] as it can be typed.
  String _example(String currency) {
    final decimals = iso4217Decimals[currency] ?? 0;
    final minor = [1250, 125, 1250, 12500, 125000][decimals];
    return amountForEditing(Money(amount: minor, currency: currency), locale) ??
        '';
  }

  String _invalid(GameCollectionLocalizations l10n, String currency) {
    final example = _example(currency);
    final max = formatMoney(
      Money(amount: maxMoneyAmount, currency: currency),
      locale,
    );
    if (iso4217Decimals[currency] == 0) {
      return l10n.copyMoneyInvalidWhole(example, max);
    }
    final symbol = decimalSeparatorOf(locale);
    return l10n.copyMoneyInvalid(
      example,
      switch (symbol) {
        '.' => 'period',
        ',' => 'comma',
        _ => 'other',
      },
      symbol,
      max,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);

    // The amount's message is the currency's.
    return ReactiveValueListenableBuilder<String>(
      formControlName: '$name.${MoneyControl.currency}',
      builder: (context, currency, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          BgeTextField(
            key: amountKey(name),
            formControlName: '$name.${MoneyControl.amount}',
            label: label,
            readOnly: readOnly,
            keyboardType: const TextInputType.numberWithOptions(
              decimal: true,
              signed: true,
            ),
            autocorrect: false,
            enableSuggestions: false,
            validationMessages: {
              MoneyErrors.amount: (_) => _invalid(l10n, currency.value!),
              MoneyErrors.fixedCurrency: (code) =>
                  l10n.copyMoneyFixedCurrency(code as String),
            },
          ),
          const BgeGap.md(),
          BgeDropdownField<String>(
            key: currencyKey(name),
            formControlName: '$name.${MoneyControl.currency}',
            label: currencyLabel,
            readOnly: readOnly,
            items: [
              for (final code in currencies)
                BgeDropdownItem(value: code, label: code),
            ],
            validationMessages: {
              MoneyErrors.currencyUnknown: (codes) =>
                  switch (codes as List<String>) {
                    [final first, final second] =>
                      l10n.copyMoneyCurrencyOneUnknown(first, second),
                    final known => l10n.copyMoneyCurrencyUnknown(known.first),
                  },
            },
          ),
        ],
      ),
    );
  }
}
