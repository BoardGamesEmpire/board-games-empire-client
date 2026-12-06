import 'package:models/domain.dart';
import 'package:test/test.dart';

void main() {
  const ada = UserSummary(id: 'u-ada', username: 'ada');
  const bo = UserSummary(id: 'u-bo', username: 'bo');

  Friendship row(FriendshipStatus status) => Friendship(
    id: 'f1',
    requester: ada,
    addressee: bo,
    status: status,
    createdAt: DateTime.utc(2026, 12),
    updatedAt: DateTime.utc(2026, 12, 2),
  );

  group('FriendshipStatus', () {
    test('fromWire round-trips every wire name', () {
      for (final status in FriendshipStatus.values) {
        expect(FriendshipStatus.fromWire(status.wireName), status);
      }
      expect(
        FriendshipStatus.values.map((s) => s.wireName),
        ['Accepted', 'Blocked', 'Declined', 'Pending', 'Withdrawn'],
      );
    });

    test('fromWire answers null for a value it does not know', () {
      expect(FriendshipStatus.fromWire('Unfriended'), isNull);
    });
  });

  group('Friendship', () {
    test('otherThan answers the participant who is not the given user', () {
      final friendship = row(FriendshipStatus.accepted);

      expect(friendship.otherThan(ada.id), bo);
      expect(friendship.otherThan(bo.id), ada);
    });

    test('isIncomingFor is true only for the addressee of a pending row', () {
      final pending = row(FriendshipStatus.pending);

      expect(pending.isIncomingFor(bo.id), isTrue);
      expect(pending.isIncomingFor(ada.id), isFalse);
      expect(row(FriendshipStatus.accepted).isIncomingFor(bo.id), isFalse);
    });

    test('isSentBy is true only for the requester of a pending row', () {
      final pending = row(FriendshipStatus.pending);

      expect(pending.isSentBy(ada.id), isTrue);
      expect(pending.isSentBy(bo.id), isFalse);
      expect(row(FriendshipStatus.accepted).isSentBy(ada.id), isFalse);
    });
  });
}
