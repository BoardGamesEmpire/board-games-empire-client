import 'package:models/domain.dart';
import 'package:test/test.dart';

void main() {
  group('PartialDate', () {
    test('round-trips through its wire form at each precision', () {
      final cases = <String, PartialDate>{
        '2019-03-02': PartialDate.day(2019, 3, 2),
        '2019-03': PartialDate.month(2019, 3),
        '2019': PartialDate.year(2019),
      };

      for (final MapEntry(key: wire, value: date) in cases.entries) {
        expect(date.toWire(), wire);
        expect(PartialDate.tryParse(wire), date);
      }
    });

    test('reads the precision it was written at', () {
      expect(PartialDate.day(2019, 3, 2).precision, DatePrecision.day);
      expect(PartialDate.month(2019, 3).precision, DatePrecision.month);
      expect(PartialDate.year(2019).precision, DatePrecision.year);
    });

    test('pads a short year, month and day', () {
      expect(PartialDate.day(987, 1, 5).toWire(), '0987-01-05');
      expect(PartialDate.tryParse('0987-01-05'), PartialDate.day(987, 1, 5));
    });

    test('refuses what is not a date at some precision', () {
      for (final text in [
        '2019-02-30',
        '2019-13',
        '2019-00',
        '2019-03-00',
        '0000',
        '19',
        '2019-3',
        '2019-03-2',
        '2019-03-02T00:00:00Z',
        ' 2019',
        '',
      ]) {
        expect(PartialDate.tryParse(text), isNull, reason: '"$text"');
      }
    });

    test('accepts the 29th of February only in a leap year', () {
      expect(PartialDate.tryParse('2024-02-29'), isNotNull);
      expect(PartialDate.tryParse('2023-02-29'), isNull);
      expect(PartialDate.tryParse('1900-02-29'), isNull);
      expect(PartialDate.tryParse('2000-02-29'), isNotNull);
    });

    test('refuses to build a date that is not on the calendar', () {
      expect(() => PartialDate.day(2019, 2, 30), throwsArgumentError);
      expect(() => PartialDate.month(2019, 13), throwsArgumentError);
      expect(() => PartialDate.year(0), throwsArgumentError);
    });

    test('firstDay and lastDay are UTC midnight of the period ends', () {
      expect(PartialDate.year(2019).firstDay, DateTime.utc(2019));
      expect(PartialDate.year(2019).lastDay, DateTime.utc(2019, 12, 31));
      expect(PartialDate.month(2024, 2).firstDay, DateTime.utc(2024, 2));
      expect(PartialDate.month(2024, 2).lastDay, DateTime.utc(2024, 2, 29));
      expect(PartialDate.day(2019, 3, 2).firstDay, DateTime.utc(2019, 3, 2));
      expect(PartialDate.day(2019, 3, 2).lastDay, DateTime.utc(2019, 3, 2));
    });

    test('an early year is not read as a 20th-century one', () {
      expect(PartialDate.year(50).firstDay.year, 50);
      expect(PartialDate.year(50).toWire(), '0050');
    });

    test('endsBefore compares the last day with the other first day', () {
      expect(
        PartialDate.year(2019).endsBefore(PartialDate.month(2019, 3)),
        isFalse,
      );
      expect(
        PartialDate.month(2019, 2).endsBefore(PartialDate.day(2019, 3, 1)),
        isTrue,
      );
      expect(
        PartialDate.day(2019, 3, 1).endsBefore(PartialDate.day(2019, 3, 1)),
        isFalse,
      );
      expect(
        PartialDate.year(2018).endsBefore(PartialDate.year(2019)),
        isTrue,
      );
    });

    test('equal dates are equal, and a month is not its first day', () {
      expect(PartialDate.month(2019, 3), PartialDate.month(2019, 3));
      expect(
        PartialDate.month(2019, 3).hashCode,
        PartialDate.month(2019, 3).hashCode,
      );
      expect(PartialDate.month(2019, 3), isNot(PartialDate.day(2019, 3, 1)));
    });

    test(
      'reads null from JSON when it is not a date, and writes null back',
      () {
        expect(
          PartialDate.fromJsonOrNull('2019-03'),
          PartialDate.month(2019, 3),
        );
        expect(PartialDate.fromJsonOrNull('soon'), isNull);
        expect(PartialDate.fromJsonOrNull(null), isNull);
        expect(PartialDate.toJsonOrNull(PartialDate.year(2019)), '2019');
        expect(PartialDate.toJsonOrNull(null), isNull);
      },
    );
  });
}
