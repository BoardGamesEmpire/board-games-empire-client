import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/src/values/partial_date_format.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:models/domain.dart';

void main() {
  setUpAll(initializeDateFormatting);

  final year = PartialDate.year(2019);
  final month = PartialDate.month(2019, 3);
  final day = PartialDate.day(2019, 3, 2);

  group('formatPartialDate()', () {
    test('a year is the year alone', () {
      expect(formatPartialDate(year, 'en'), '2019');
      expect(formatPartialDate(year, 'de'), '2019');
      expect(formatPartialDate(year, 'ja'), '2019年');
    });

    test('a month is the month and year', () {
      expect(formatPartialDate(month, 'en'), 'March 2019');
      expect(formatPartialDate(month, 'de'), 'März 2019');
      expect(formatPartialDate(month, 'ja'), '2019年3月');
    });

    test('a day is the short date', () {
      expect(formatPartialDate(day, 'en'), 'Mar 2, 2019');
      expect(formatPartialDate(day, 'de'), '2. März 2019');
      expect(formatPartialDate(day, 'ja'), '2019年3月2日');
    });
  });

  group('spokenPartialDate()', () {
    test('writes the month out', () {
      expect(spokenPartialDate(year, 'en'), '2019');
      expect(spokenPartialDate(month, 'en'), 'March 2019');
      expect(spokenPartialDate(day, 'en'), 'March 2, 2019');
      expect(spokenPartialDate(day, 'de'), '2. März 2019');
      expect(spokenPartialDate(day, 'ja'), '2019年3月2日');
    });

    test('differs from the written form where that shortens the month', () {
      final september = PartialDate.day(2019, 9, 2);

      expect(formatPartialDate(september, 'de'), '2. Sept. 2019');
      expect(spokenPartialDate(september, 'de'), '2. September 2019');
    });
  });

  test('a date keeps its own day, whatever the time zone', () {
    expect(
      formatPartialDate(PartialDate.day(2024, 2, 29), 'en'),
      'Feb 29, 2024',
    );
    expect(formatPartialDate(PartialDate.day(2023, 1, 1), 'en'), 'Jan 1, 2023');
    expect(
      formatPartialDate(PartialDate.day(2023, 12, 31), 'en'),
      'Dec 31, 2023',
    );
  });

  test('a locale with no data reads as en', () {
    expect(formatPartialDate(day, 'xx'), 'Mar 2, 2019');
    expect(formatPartialDate(day, ''), 'Mar 2, 2019');
    expect(formatPartialDate(day, 'en-GB'), '2 Mar 2019');
  });
}
