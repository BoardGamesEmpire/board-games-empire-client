import 'package:models/domain.dart';
import 'package:test/test.dart';

DateTime get _now => DateTime.parse('2024-01-15T10:30:00Z');

GameCollection _make({
  GameMedium medium = GameMedium.physical,
  int quantity = 1,
  bool isDirty = false,
  bool isLocalOnly = false,
  DateTime? deletedAt,
}) => GameCollection(
  id: 'col_1',
  userId: 'user_1',
  platformGameId: 'pg_1',
  medium: medium,
  quantity: quantity,
  isDirty: isDirty,
  isLocalOnly: isLocalOnly,
  deletedAt: deletedAt,
  createdAt: _now,
  updatedAt: _now,
);

void main() {
  group('GameCollection', () {
    test('defaults: non-deleted, non-dirty, quantity 1', () {
      final col = _make();
      expect(col.isDirty, isFalse);
      expect(col.isLocalOnly, isFalse);
      expect(col.isDeleted, isFalse);
      expect(col.quantity, equals(1));
      expect(col.deletedAt, isNull);
    });

    group('isOwned', () {
      test('true when quantity > 0 and not deleted', () {
        expect(_make(quantity: 2).isOwned, isTrue);
      });
      test('false when quantity == 0 even if not deleted', () {
        expect(_make(quantity: 0).isOwned, isFalse);
      });
      test('false when tombstoned even if quantity > 0', () {
        expect(_make(deletedAt: _now).isOwned, isFalse);
      });
    });

    test('hasFavorited reflects the favorite flag explicitly', () {
      final none = _make();
      expect(none.hasFavorited, isFalse, reason: 'null favorite ≠ true');
      expect(none.copyWith(favorite: true).hasFavorited, isTrue);
      expect(none.copyWith(favorite: false).hasFavorited, isFalse);
    });

    test('serializes deletedAt with a camelCase key', () {
      final json = _make(deletedAt: _now).toJson();

      expect(json['deletedAt'], equals(_now.toIso8601String()));
    });

    test('names no release: a copy has its own edition (#1134)', () {
      expect(_make().toJson().containsKey('releaseId'), isFalse);
    });

    test('reads a stored row that still carries a release id', () {
      final json = _make().toJson()..['releaseId'] = 'rel_42';

      expect(GameCollection.fromJson(json), equals(_make()));
    });

    test('round-trips with all fields populated', () {
      final col = GameCollection(
        id: 'col_2',
        userId: 'user_2',
        platformGameId: 'pg_2',
        medium: GameMedium.digital,
        quantity: 3,
        rating: 8,
        playCount: 12,
        playAgain: true,
        favorite: true,
        comment: 'great game',
        lastPlayed: _now,
        lastUpdated: _now,
        isDirty: true,
        createdAt: _now,
        updatedAt: _now,
      );

      final round = GameCollection.fromJson(col.toJson());
      expect(round, equals(col));
    });

    test('isDeleted is true iff deletedAt is non-null', () {
      expect(_make().isDeleted, isFalse);
      expect(_make(deletedAt: _now).isDeleted, isTrue);
    });
  });
}
