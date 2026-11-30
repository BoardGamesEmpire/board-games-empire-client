import 'package:models/domain.dart';
import 'package:test/test.dart';

void main() {
  group('GameRemovalReason', () {
    test('wire names are PascalCase, as the server writes them', () {
      expect(
        {for (final r in GameRemovalReason.values) r: r.toWire()},
        {
          GameRemovalReason.sold: 'Sold',
          GameRemovalReason.traded: 'Traded',
          GameRemovalReason.gifted: 'Gifted',
          GameRemovalReason.lost: 'Lost',
          GameRemovalReason.stolen: 'Stolen',
          GameRemovalReason.destroyed: 'Destroyed',
          GameRemovalReason.other: 'Other',
        },
      );
    });

    test('every value round-trips through its wire name', () {
      for (final value in GameRemovalReason.values) {
        expect(GameRemovalReason.fromWireOrNull(value.toWire()), value);
      }
    });

    test('the JSON annotations agree with toWire for every value', () {
      for (final value in GameRemovalReason.values) {
        final json = CollectionCopy(id: 'c', removeReason: value).toJson();

        expect(json['removeReason'], value.toWire());
        expect(CollectionCopy.fromJson(json).removeReason, value);
      }
    });

    test('an unknown reason reads as null', () {
      expect(GameRemovalReason.fromWireOrNull('Recycled'), isNull);
      expect(GameRemovalReason.fromWireOrNull('sold'), isNull);
      expect(GameRemovalReason.fromWireOrNull(null), isNull);
    });
  });
}
