import 'dart:convert';

import 'package:models/domain.dart';
import 'package:test/test.dart';

final _at = DateTime.utc(2024, 1, 15, 10, 30);

void main() {
  group('CollectionEntrySnapshot', () {
    final snapshot = CollectionEntrySnapshot(
      entry: GameCollection(
        id: 'col_1',
        userId: 'user_1',
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
        comment: 'Lent to Dave, never again',
        createdAt: _at,
        updatedAt: _at,
      ),
      copies: [
        CollectionCopy(
          id: 'copy_1',
          createdAt: _at,
          acquiredFrom: 'Dave',
          pricePaid: const Money(amount: 4999, currency: 'USD'),
          note: 'Signed',
        ),
      ],
    );

    test('round-trips an entry and its copies through JSON', () {
      final round = CollectionEntrySnapshot.fromJson(
        jsonDecode(jsonEncode(snapshot.toJson())) as Map<String, dynamic>,
      );

      expect(round, snapshot);
    });

    test("toString leaves out its copies' private values", () {
      final text = snapshot.toString();

      for (final private in ['4999', 'Dave', 'Signed', 'Lent', 'never again']) {
        expect(text, isNot(contains(private)), reason: private);
      }
    });
  });
}
