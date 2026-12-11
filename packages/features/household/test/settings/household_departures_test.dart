import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';

/// Pins the session's record of households on their way out (#1272): a
/// hold, then a departure, then a release, each said once.
void main() {
  late HouseholdDepartures departures;
  late int notified;

  setUp(() {
    departures = HouseholdDepartures();
    notified = 0;
    departures.addListener(() => notified++);
  });

  tearDown(() => departures.dispose());

  test('starts with nothing held and nothing gone', () {
    expect(departures.isHeld('h-1'), isFalse);
    expect(departures.hasDeparted('h-1'), isFalse);
  });

  test('hold, then depart, then release, each notifying once', () {
    departures.hold('h-1');
    expect(notified, 1);
    expect(departures.isHeld('h-1'), isTrue);
    expect(departures.hasDeparted('h-1'), isFalse);

    departures.depart('h-1');
    expect(notified, 2);
    expect(departures.isHeld('h-1'), isTrue);
    expect(departures.hasDeparted('h-1'), isTrue);

    departures.release('h-1');
    expect(notified, 3);
    expect(departures.isHeld('h-1'), isFalse);
    expect(departures.hasDeparted('h-1'), isFalse);
  });

  test('a release without a departure ends the hold', () {
    departures
      ..hold('h-1')
      ..release('h-1');

    expect(notified, 2);
    expect(departures.isHeld('h-1'), isFalse);
    expect(departures.hasDeparted('h-1'), isFalse);
  });

  test('saying the same thing twice notifies once', () {
    departures
      ..hold('h-1')
      ..hold('h-1')
      ..depart('h-1')
      ..depart('h-1')
      ..release('h-1')
      ..release('h-1');

    expect(notified, 3);
  });

  test('a release of a household never held says nothing', () {
    departures.release('h-1');

    expect(notified, 0);
  });

  test('each household is its own', () {
    departures
      ..hold('h-1')
      ..depart('h-1')
      ..hold('h-2');

    expect(departures.isHeld('h-2'), isTrue);
    expect(departures.hasDeparted('h-2'), isFalse);

    departures.release('h-1');

    expect(departures.isHeld('h-1'), isFalse);
    expect(departures.isHeld('h-2'), isTrue);
  });

  group('exits on their way (#477)', () {
    late int exitsNotified;

    setUp(() {
      exitsNotified = 0;
      departures.exits.addListener(() => exitsNotified++);
    });

    test('from the first start until its end, notifying at each', () {
      departures.startExit('h-1');
      expect(departures.isExiting('h-1'), isTrue);
      expect(departures.isExiting('h-2'), isFalse);
      expect(exitsNotified, 1);

      departures.endExit('h-1');
      expect(departures.isExiting('h-1'), isFalse);
      expect(exitsNotified, 2);
      // Holds and departures are told apart.
      expect(notified, 0);
    });

    test('two started are on their way until both have ended', () {
      departures
        ..startExit('h-1')
        ..startExit('h-1')
        ..endExit('h-1');
      expect(departures.isExiting('h-1'), isTrue);
      expect(exitsNotified, 1);

      departures.endExit('h-1');
      expect(departures.isExiting('h-1'), isFalse);
      expect(exitsNotified, 2);
    });

    test('an end with nothing started says nothing', () {
      departures.endExit('h-1');

      expect(exitsNotified, 0);
      expect(departures.isExiting('h-1'), isFalse);
    });

    test('once disposed, a late start or end does nothing', () {
      final ended = HouseholdDepartures()
        ..startExit('h-1')
        ..dispose();

      expect(() => ended.endExit('h-1'), returnsNormally);
      expect(() => ended.startExit('h-2'), returnsNormally);
    });
  });

  test('once disposed, a late release does nothing', () {
    final ended = HouseholdDepartures()
      ..hold('h-1')
      ..dispose();

    // A screen whose session has ended can let go after the session's
    // departures have gone.
    expect(() => ended.release('h-1'), returnsNormally);
    expect(() => ended.hold('h-2'), returnsNormally);
    expect(() => ended.depart('h-2'), returnsNormally);
  });
}
