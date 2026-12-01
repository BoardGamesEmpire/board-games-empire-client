import 'package:flutter/material.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:intl/intl.dart';
import 'package:models/domain.dart';
import 'package:reactive_forms/reactive_forms.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// The errors a partial date's checks set, each on the part it is about
/// (#1134).
abstract final class PartialDateErrors {
  /// On a year that isn't four digits, or is 0000.
  static const year = 'dateYear';

  /// On a month not chosen.
  static const month = 'dateMonth';

  /// On a day the month and year don't have.
  static const day = 'dateDay';

  /// On the last part asked for, of a date that hasn't come yet.
  static const inFuture = 'dateInFuture';

  /// On the last part asked for, of a date that ends before one it can't. What
  /// to say of it is the form's ([PartialDateField.messages]).
  static const tooEarly = 'dateTooEarly';
}

/// A partial date's controls (#1134): how exactly the date is known, and the
/// parts of it.
///
/// A form takes [group] under a name of its own, and builds the
/// [PartialDateField] of that name.
///
/// Only the parts the precision asks for are checked, and said: a part typed
/// before the user settled for less is kept in case they go back, and nothing
/// more. An unknown date is always valid.
///
/// ## What is refused
///
/// A part that isn't one, and a date that hasn't come yet. That is one whose
/// first possible day is after [latest], as the server has it: "2026" is not
/// in the future in 2026, whatever the month.
///
/// The date it started with is never refused as one that hasn't come. The
/// server has taken it, or it is today as this device has it, so a device whose
/// clock is wrong must not let it stop a change to something else.
///
/// With a [notBefore], a date that ends before that one began, the date it
/// started with too ([PartialDate.endsBefore]): "2019" can be after March 2019.
final class PartialDateControl {
  PartialDateControl({required this.latest, this.initial, this.notBefore});

  static const String precision = 'precision';
  static const String year = 'year';
  static const String month = 'month';
  static const String day = 'day';

  /// The date the controls start with, or null for unknown.
  final PartialDate? initial;

  /// The last day a date can be on, asked at each check:
  /// `GameCollectionRepository.latestToday`.
  final PartialDate Function() latest;

  /// The date that the date can't end before, or null for none, asked at each
  /// check.
  final PartialDate? Function()? notBefore;

  /// The controls. Its check is on the group, not on the parts: each part's
  /// depends on the precision and on the others, and a part's own check runs
  /// before it has a group to read them from.
  late final FormGroup group = FormGroup(
    {
      precision: FormControl<DatePrecision>(value: initial?.precision),
      year: FormControl<String>(
        value: initial == null ? '' : initial!.year.toString().padLeft(4, '0'),
      ),
      month: FormControl<int>(value: initial?.month),
      day: FormControl<String>(value: '${initial?.day ?? ''}'),
    },
    validators: [Validators.delegate(_check)],
  );

  /// The date said, or null when it is unknown or isn't one.
  PartialDate? get value => _dateOf(group);

  /// Checks the date again, for a [notBefore] or a [latest] that may have
  /// changed.
  void check() => group.updateValueAndValidity();

  /// Puts [error] on the last part asked for, as a refusal of the whole date,
  /// until any part changes. False, and nothing, for an unknown date, which
  /// has no part to put it on.
  bool refuse(String error) {
    final last = _partsOf(group).lastOrNull;
    if (last == null) return false;
    group.control(last).setErrors({error: true}, markAsDirty: false);
    return true;
  }

  /// The parts [group]'s precision asks for, in the order they are shown.
  static List<String> _partsOf(FormGroup group) =>
      switch (group.control(precision).value as DatePrecision?) {
        null => const [],
        DatePrecision.year => const [year],
        DatePrecision.month => const [year, month],
        DatePrecision.day => const [year, month, day],
      };

  static PartialDate? _dateOf(FormGroup group) {
    final parts = _partsOf(group);
    final y = _yearOf(group);
    if (parts.isEmpty || y == null) return null;
    final m = parts.contains(month) ? group.control(month).value as int? : null;
    final d = parts.contains(day) ? _numberOf(group, day) : null;
    if (parts.contains(month) && m == null) return null;
    if (parts.contains(day) && d == null) return null;
    return PartialDate.tryParse(
      [
        y.toString().padLeft(4, '0'),
        if (m != null) m.toString().padLeft(2, '0'),
        if (d != null) d.toString().padLeft(2, '0'),
      ].join('-'),
    );
  }

  static final RegExp _digits = RegExp(r'^[0-9]{1,4}$');

  static String _textOf(FormGroup group, String part) =>
      (group.control(part).value as String? ?? '').trim();

  static int? _numberOf(FormGroup group, String part) {
    final text = _textOf(group, part);
    return _digits.hasMatch(text) ? int.parse(text) : null;
  }

  /// Four digits: "19" is as likely 2019 as it is the year 19.
  static int? _yearOf(FormGroup group) {
    final number = _numberOf(group, year);
    return number == null || number == 0 || _textOf(group, year).length != 4
        ? null
        : number;
  }

  /// Sets each part's error, and clears it where there is none, a refusal from
  /// before the change included.
  Map<String, dynamic>? _check(AbstractControl<dynamic> control) {
    if (control is! FormGroup) return null;
    final parts = _partsOf(control);
    final date = _dateOf(control);
    final problems = {
      if (parts.contains(year) && _yearOf(control) == null)
        year: PartialDateErrors.year,
      if (parts.contains(month) && control.control(month).value == null)
        month: PartialDateErrors.month,
      if (parts.contains(day) && !_isADay(control)) day: PartialDateErrors.day,
      if (date != null && date != initial && _isInFuture(date))
        parts.last: PartialDateErrors.inFuture,
      // Over the one above: a date that can't be isn't one to wait for.
      if (date != null && _isTooEarly(date))
        parts.last: PartialDateErrors.tooEarly,
    };
    for (final part in const [year, month, day]) {
      final problem = problems[part];
      control.control(part).setErrors({?problem: true}, markAsDirty: false);
    }
    return null;
  }

  /// Whether the day typed is one of its month. While the year or the month
  /// isn't known, any day that some month has will do.
  static bool _isADay(FormGroup group) {
    final number = _numberOf(group, day);
    if (number == null) return false;
    // A leap year and a long month, which have every day there is.
    final y = _yearOf(group) ?? 2000;
    final m = group.control(month).value as int? ?? 1;
    final text = [
      y.toString().padLeft(4, '0'),
      m.toString().padLeft(2, '0'),
      number.toString().padLeft(2, '0'),
    ].join('-');
    return PartialDate.tryParse(text) != null;
  }

  bool _isInFuture(PartialDate date) =>
      date.firstDay.isAfter(latest().firstDay);

  bool _isTooEarly(PartialDate date) {
    final floor = notBefore?.call();
    return floor != null && date.endsBefore(floor);
  }
}

/// What a [PartialDateField]'s fields are called: each is read on its own, so
/// each says which date it is of.
@immutable
final class PartialDateLabels {
  const PartialDateLabels({
    required this.precision,
    required this.year,
    required this.month,
    required this.day,
  });

  final String precision;
  final String year;
  final String month;
  final String day;
}

/// A date known as exactly as its owner knows it (#1134): a menu of Unknown,
/// where it can be, Year, Month and Day, then a field for each part that asks
/// for.
///
/// Reads the [PartialDateControl] whose group the enclosing form holds as
/// [name]. Nothing else of the date is asked: its parts are typed or chosen,
/// so none needs a calendar, and no part is ever filled in for the user.
class PartialDateField extends StatelessWidget {
  const PartialDateField({
    required this.name,
    required this.labels,
    this.readOnly = false,
    this.canBeUnknown = true,
    this.messages = const {},
    super.key,
  });

  static Key precisionKey(String name) => Key('$name.precision');
  static Key yearKey(String name) => Key('$name.year');
  static Key monthKey(String name) => Key('$name.month');
  static Key dayKey(String name) => Key('$name.day');

  /// The name of the date's group in the enclosing form.
  final String name;

  final PartialDateLabels labels;

  /// Whether a submit is in flight.
  final bool readOnly;

  /// Whether the menu offers Unknown. Where it doesn't, the date has to start
  /// as one.
  final bool canBeUnknown;

  /// What to say for [PartialDateErrors.tooEarly], and for an error the form
  /// itself puts on the date ([PartialDateControl.refuse]).
  final Map<String, String Function(Object)> messages;

  String _part(String part) => '$name.$part';

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);

    return ReactiveValueListenableBuilder<DatePrecision>(
      formControlName: _part(PartialDateControl.precision),
      builder: (context, control, _) {
        final precision = control.value;
        // Any of them can be the last part, which carries what is said of the
        // whole date.
        final whole = {
          PartialDateErrors.inFuture: (Object _) => l10n.copyDateInFuture,
          ...messages,
        };
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            BgeDropdownField<DatePrecision?>(
              key: precisionKey(name),
              formControlName: _part(PartialDateControl.precision),
              label: labels.precision,
              readOnly: readOnly,
              items: [
                if (canBeUnknown)
                  BgeDropdownItem(value: null, label: l10n.copyDateUnknown),
                BgeDropdownItem(
                  value: DatePrecision.year,
                  label: l10n.copyDateYear,
                ),
                BgeDropdownItem(
                  value: DatePrecision.month,
                  label: l10n.copyDateMonth,
                ),
                BgeDropdownItem(
                  value: DatePrecision.day,
                  label: l10n.copyDateDay,
                ),
              ],
            ),
            if (precision != null) ...[
              const BgeGap.md(),
              _number(
                key: yearKey(name),
                part: PartialDateControl.year,
                label: labels.year,
                messages: {
                  PartialDateErrors.year: (_) => l10n.copyDateYearInvalid,
                  ...whole,
                },
              ),
            ],
            if (precision case DatePrecision.month || DatePrecision.day) ...[
              const BgeGap.md(),
              BgeDropdownField<int>(
                key: monthKey(name),
                formControlName: _part(PartialDateControl.month),
                label: labels.month,
                hint: l10n.copyDateMonthHint,
                readOnly: readOnly,
                items: [
                  for (final (index, month) in _months(l10n.localeName).indexed)
                    BgeDropdownItem(value: index + 1, label: month),
                ],
                validationMessages: {
                  PartialDateErrors.month: (_) => l10n.copyDateMonthRequired,
                  ...whole,
                },
              ),
            ],
            if (precision == DatePrecision.day) ...[
              const BgeGap.md(),
              _number(
                key: dayKey(name),
                part: PartialDateControl.day,
                label: labels.day,
                messages: {
                  PartialDateErrors.day: (_) => l10n.copyDateDayInvalid,
                  ...whole,
                },
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _number({
    required Key key,
    required String part,
    required String label,
    required Map<String, String Function(Object)> messages,
  }) => BgeTextField(
    key: key,
    formControlName: _part(part),
    label: label,
    readOnly: readOnly,
    keyboardType: TextInputType.number,
    autocorrect: false,
    enableSuggestions: false,
    validationMessages: messages,
  );

  /// The months as [locale] names them on their own, from January.
  static List<String> _months(String locale) =>
      DateFormat(null, locale).dateSymbols.STANDALONEMONTHS;
}
