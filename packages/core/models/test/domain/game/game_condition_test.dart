import 'package:models/domain.dart';
import 'package:test/test.dart';

void main() {
  group('GameCondition', () {
    test('wire names match the server', () {
      expect(
        {for (final c in GameCondition.values) c: c.toWire()},
        {
          GameCondition.brandNew: 'New',
          GameCondition.likeNew: 'LikeNew',
          GameCondition.veryGood: 'VeryGood',
          GameCondition.good: 'Good',
          GameCondition.acceptable: 'Acceptable',
          GameCondition.poor: 'Poor',
        },
      );
    });

    test('every value round-trips through its wire name', () {
      for (final value in GameCondition.values) {
        expect(GameCondition.fromWireOrNull(value.toWire()), value);
      }
    });

    test('the JSON annotations agree with toWire for every value', () {
      for (final value in GameCondition.values) {
        final json = CollectionCopy(id: 'c', condition: value).toJson();

        expect(json['condition'], value.toWire());
        expect(CollectionCopy.fromJson(json).condition, value);
      }
    });

    test('an unknown condition reads as null', () {
      expect(GameCondition.fromWireOrNull('Mint'), isNull);
      expect(GameCondition.fromWireOrNull('new'), isNull);
      expect(GameCondition.fromWireOrNull(''), isNull);
      expect(GameCondition.fromWireOrNull(null), isNull);
    });
  });
}
