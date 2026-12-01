import 'package:intl/intl.dart';
import 'package:models/domain.dart';

/// [date] as [locale] writes it, as exactly as it is known and no more (#1134):
/// `2019`, `March 2019` or `Mar 2, 2019`.
///
/// For the screen. [spokenPartialDate] is for a screen reader. A locale with no
/// data reads as `en`.
///
/// `intl`'s date symbols must be loaded first, or this throws. The global
/// localization delegates load them, so a widget under the app's always can.
String formatPartialDate(PartialDate date, String locale) =>
    _format(date, locale, day: DateFormat.yMMMd);

/// [date] as [formatPartialDate] gives it, with the month of a day written out,
/// `March 2, 2019`, so a screen reader does not read an abbreviation.
String spokenPartialDate(PartialDate date, String locale) =>
    _format(date, locale, day: DateFormat.yMMMMd);

String _format(
  PartialDate date,
  String locale, {
  required DateFormat Function(String locale) day,
}) {
  final verified =
      Intl.verifiedLocale(
        locale,
        DateFormat.localeExists,
        onFailure: (_) => 'en',
      ) ??
      'en';
  final format = switch (date.precision) {
    DatePrecision.year => DateFormat.y(verified),
    DatePrecision.month => DateFormat.yMMMM(verified),
    DatePrecision.day => day(verified),
  };
  // A UTC day, so no time zone's clock change can move it.
  return format.format(date.firstDay);
}
