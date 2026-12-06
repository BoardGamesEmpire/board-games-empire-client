import 'package:flutter_test/flutter_test.dart';
import 'package:friends/friends.dart';
import 'package:models/domain.dart';

import '../support/fake_friendship_remote.dart';

void main() {
  group('friendRelationOf (Review Focus 4)', () {
    test('no row is no relationship', () {
      expect(friendRelationOf(null, me: me), FriendRelation.none);
    });

    // Each status, with the viewer as the requester and as the addressee.
    const expected = {
      FriendshipStatus.pending: (
        asRequester: FriendRelation.requestSent,
        asAddressee: FriendRelation.requestReceived,
      ),
      FriendshipStatus.accepted: (
        asRequester: FriendRelation.friends,
        asAddressee: FriendRelation.friends,
      ),
      // A declined or withdrawn row is no relationship: either side may ask
      // again, and the server reuses the row.
      FriendshipStatus.declined: (
        asRequester: FriendRelation.none,
        asAddressee: FriendRelation.none,
      ),
      FriendshipStatus.withdrawn: (
        asRequester: FriendRelation.none,
        asAddressee: FriendRelation.none,
      ),
      // Never says who blocked whom.
      FriendshipStatus.blocked: (
        asRequester: FriendRelation.unavailable,
        asAddressee: FriendRelation.unavailable,
      ),
    };

    test('covers every status', () {
      expect(expected.keys, unorderedEquals(FriendshipStatus.values));
    });

    for (final MapEntry(key: status, value: relation) in expected.entries) {
      test('${status.name}, from the requester', () {
        final row = friendship('f_1', addressee: 'u_2', status: status);

        expect(friendRelationOf(row, me: me), relation.asRequester);
      });

      test('${status.name}, from the addressee', () {
        final row = friendship(
          'f_1',
          requester: 'u_2',
          addressee: me,
          status: status,
        );

        expect(friendRelationOf(row, me: me), relation.asAddressee);
      });
    }
  });
}
