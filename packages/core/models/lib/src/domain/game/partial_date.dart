import 'package:meta/meta.dart';

/// How exactly a [PartialDate] is known.
enum DatePrecision { day, month, year }

/// A date known only as well as its owner knows it: a year, a month or a day
/// (#1134).
///
/// A copy's acquisition and removal dates are often remembered loosely, "2019"
/// or "March 2019". The server keeps the precision beside the date and never
/// invents the rest, so neither does the client: a [PartialDate] holds exactly
/// the parts it was given.
///
/// The wire form is the date's own precision of ISO 8601, `2019`, `2019-03` or
/// `2019-03-02`, with no time and no zone ([toWire], [tryParse]). The year 0
/// is refused, as the server refuses it.
@immutable
final class PartialDate {
  /// A date known to the day. Throws an [ArgumentError] for a day the
  /// calendar does not have, such as 2019-02-30.
  factory PartialDate.day(int year, int month, int day) {
    _check(year, month, day);
    return PartialDate._(year, month, day);
  }

  /// A date known to the month. Throws an [ArgumentError] for a month the
  /// calendar does not have.
  factory PartialDate.month(int year, int month) {
    _check(year, month, null);
    return PartialDate._(year, month, null);
  }

  /// A date known to the year. Throws an [ArgumentError] below year 1 or
  /// past year 9999.
  factory PartialDate.year(int year) {
    _check(year, null, null);
    return PartialDate._(year, null, null);
  }

  const PartialDate._(this.year, this._month, this._day);

  /// The date [text] writes, or null when it is not one: `YYYY`, `YYYY-MM` or
  /// `YYYY-MM-DD`, all digits and padded, and a day that exists.
  static PartialDate? tryParse(String text) {
    final match = _pattern.firstMatch(text);
    if (match == null) {
      return null;
    }

    final year = int.parse(match.group(1)!);
    final month = match.group(2);
    final day = match.group(3);

    final monthNumber = month == null ? null : int.parse(month);
    final dayNumber = day == null ? null : int.parse(day);
    if (_problem(year, monthNumber, dayNumber) != null) {
      return null;
    }

    return PartialDate._(year, monthNumber, dayNumber);
  }

  /// [tryParse] for a JSON field: null for an absent value and for one that
  /// is not a date, so a value a newer server writes differently reads as
  /// unknown instead of failing the read.
  static PartialDate? fromJsonOrNull(String? text) =>
      text == null ? null : tryParse(text);

  /// [toWire] for a JSON field.
  static String? toJsonOrNull(PartialDate? date) => date?.toWire();

  static final RegExp _pattern = RegExp(r'^(\d{4})(?:-(\d{2})(?:-(\d{2}))?)?$');

  final int year;
  final int? _month;
  final int? _day;

  /// The month, 1 to 12, or null when only the year is known.
  int? get month => _month;

  /// The day of the month, or null when it is not known.
  int? get day => _day;

  DatePrecision get precision => switch ((_month, _day)) {
    (null, _) => DatePrecision.year,
    (_, null) => DatePrecision.month,
    _ => DatePrecision.day,
  };

  /// The first day the date could mean, at UTC midnight.
  DateTime get firstDay => DateTime.utc(year, _month ?? 1, _day ?? 1);

  /// The last day the date could mean, at UTC midnight: the day itself, the
  /// month's end or December 31.
  DateTime get lastDay => switch (precision) {
    DatePrecision.day => firstDay,
    DatePrecision.month => DateTime.utc(year, _month!, _daysIn(year, _month)),
    DatePrecision.year => DateTime.utc(year, 12, 31),
  };

  /// Whether the date ended before [other] began: its last day is before the
  /// other's first day. A removal that ends before the acquisition began
  /// cannot be right, and "2019" after a June 2019 acquisition is not
  /// ruled out.
  bool endsBefore(PartialDate other) => lastDay.isBefore(other.firstDay);

  /// The wire form, at the date's own precision: `2019`, `2019-03` or
  /// `2019-03-02`.
  String toWire() {
    final y = year.toString().padLeft(4, '0');
    return switch (precision) {
      DatePrecision.year => y,
      DatePrecision.month => '$y-${_two(_month!)}',
      DatePrecision.day => '$y-${_two(_month!)}-${_two(_day!)}',
    };
  }

  @override
  bool operator ==(Object other) =>
      other is PartialDate &&
      other.year == year &&
      other._month == _month &&
      other._day == _day;

  @override
  int get hashCode => Object.hash(year, _month, _day);

  /// Names the precision and not the date: a date is the owner's own record,
  /// and must not reach a log or a crash report through a printed value.
  @override
  String toString() => 'PartialDate(${precision.name})';

  static void _check(int year, int? month, int? day) {
    if (_problem(year, month, day) case final problem?) {
      throw ArgumentError(problem);
    }
  }

  /// What is wrong with the parts, or null when they name a date.
  static String? _problem(int year, int? month, int? day) {
    if (year < 1 || year > 9999) {
      return 'The year must be 1 to 9999';
    }
    if (month != null && (month < 1 || month > 12)) {
      return 'The month must be 1 to 12';
    }
    if (month != null &&
        day != null &&
        (day < 1 || day > _daysIn(year, month))) {
      return 'The day is not one of the month';
    }
    return null;
  }

  static int _daysIn(int year, int month) {
    if (month == 2) {
      final leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
      return leap ? 29 : 28;
    }
    return const [4, 6, 9, 11].contains(month) ? 30 : 31;
  }

  static String _two(int value) => value.toString().padLeft(2, '0');
}
