import 'dart:convert';

import 'package:models/domain.dart';
import 'package:test/test.dart';

final _at = DateTime.utc(2024, 1, 15, 10, 30);

CollectionCopy _owned() => CollectionCopy(
  id: 'copy_1',
  createdAt: _at,
  release: const CopyRelease(
    id: 'rel_1',
    editionName: '5th Edition Deluxe',
    releaseYear: 2021,
  ),
  condition: GameCondition.veryGood,
  acquiredOn: PartialDate.month(2019, 3),
  acquiredFrom: 'Dave at the Saturday market',
  pricePaid: const Money(amount: 4999, currency: 'USD'),
  currentValue: const Money(amount: 7500, currency: 'USD'),
  note: 'Signed by the designer',
);

void main() {
  group('CollectionCopy', () {
    test('round-trips every field through JSON', () {
      final copy = _owned().copyWith(
        removedAt: _at,
        removedOn: PartialDate.year(2024),
        removeReason: GameRemovalReason.sold,
        retractedAt: _at,
        isLocalOnly: true,
      );

      final round = CollectionCopy.fromJson(
        jsonDecode(jsonEncode(copy.toJson())) as Map<String, dynamic>,
      );

      expect(round, copy);
    });

    test('leaves the key of the add that made it out of its JSON, as out of '
        'storage', () {
      final copy = _owned().copyWith(clientRequestId: 'key_1');

      final json = jsonDecode(jsonEncode(copy.toJson()));

      expect(json, isNot(contains('clientRequestId')));
      expect(
        CollectionCopy.fromJson({
          ...json as Map<String, dynamic>,
          'clientRequestId': 'key_1',
        }),
        _owned(),
      );
    });

    test('writes dates and prices in their wire forms', () {
      final json = _owned().toJson();

      expect(json['acquiredOn'], '2019-03');
      expect(json['condition'], 'VeryGood');
      expect(json['pricePaid'], {'amount': 4999, 'currency': 'USD'});
      expect(json['release'], {
        'id': 'rel_1',
        'editionName': '5th Edition Deluxe',
        'releaseYear': 2021,
      });
    });

    test('reads what the server sends the entry owner', () {
      final copy = CollectionCopy.fromJson(const {
        'id': 'copy_1',
        'release': {'id': 'rel_1', 'editionName': null, 'releaseYear': 2021},
        'condition': 'LikeNew',
        'acquiredOn': '2019-03-02',
        'acquiredFrom': 'a friend',
        'pricePaid': {'amount': 2000, 'currency': 'EUR'},
        'currentValue': null,
        'note': null,
        'removedAt': '2024-06-01T09:00:00.000Z',
        'removedOn': '2024-06',
        'removeReason': 'Traded',
        'retractedAt': null,
        'createdAt': '2024-01-15T10:30:00.000Z',
      });

      expect(copy.condition, GameCondition.likeNew);
      expect(copy.acquiredOn, PartialDate.day(2019, 3, 2));
      expect(copy.removedOn, PartialDate.month(2024, 6));
      expect(copy.removeReason, GameRemovalReason.traded);
      expect(copy.removedAt, DateTime.utc(2024, 6, 1, 9));
      expect(copy.release?.editionName, isNull);
      expect(copy.isLocalOnly, isFalse);
      expect(copy.isOwned, isFalse);
    });

    test('reads a copy on a row of someone else, which names only its id, '
        'edition and condition', () {
      final copy = CollectionCopy.fromJson(const {
        'id': 'copy_9',
        'release': {
          'id': 'rel_2',
          'editionName': 'Kickstarter',
          'releaseYear': null,
        },
        'condition': 'Good',
      });

      expect(copy.id, 'copy_9');
      expect(copy.release?.id, 'rel_2');
      expect(copy.condition, GameCondition.good);
      expect(copy.acquiredOn, isNull);
      expect(copy.pricePaid, isNull);
      expect(copy.note, isNull);
      expect(copy.createdAt, isNull);
      expect(copy.isOwned, isTrue);
    });

    test('an unknown condition or removal reason reads as null', () {
      final copy = CollectionCopy.fromJson(const {
        'id': 'copy_1',
        'condition': 'Pristine',
        'removeReason': 'Recycled',
        'removedAt': '2024-06-01T09:00:00.000Z',
      });

      expect(copy.condition, isNull);
      expect(copy.removeReason, isNull);
      expect(copy.isOwned, isFalse);
    });

    test('a date that is not one reads as unknown', () {
      final copy = CollectionCopy.fromJson(const {
        'id': 'copy_1',
        'acquiredOn': '2019-02-30',
        'removedOn': 'last spring',
      });

      expect(copy.acquiredOn, isNull);
      expect(copy.removedOn, isNull);
    });

    group('isOwned', () {
      test('is true while neither removed nor taken back', () {
        expect(_owned().isOwned, isTrue);
      });

      test('is false once removed', () {
        expect(_owned().copyWith(removedAt: _at).isOwned, isFalse);
      });

      test('is false once taken back', () {
        expect(_owned().copyWith(retractedAt: _at).isOwned, isFalse);
      });
    });

    test("toString leaves out what is the owner's alone", () {
      final text = _owned()
          .copyWith(
            removedOn: PartialDate.day(2024, 6, 1),
            clientRequestId: 'key_1',
          )
          .toString();

      for (final private in [
        '4999',
        '7500',
        'Dave',
        'market',
        '2019',
        'Signed',
        '2024-06',
        'key_1',
      ]) {
        expect(text, isNot(contains(private)), reason: private);
      }
      expect(text, contains('copy_1'));
    });
  });
}
