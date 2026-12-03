import 'package:models/domain.dart';
import 'package:test/test.dart';

DateTime get _now => DateTime.parse('2024-01-15T10:30:00Z');

HouseholdMember _make({
  HouseholdRole? role,
  bool collectionSharing = true,
  String? username,
  String? displayName,
  String? avatarUrl,
}) => HouseholdMember(
  id: 'hm_1',
  userId: 'user_1',
  householdId: 'h_1',
  role: role,
  collectionSharing: collectionSharing,
  username: username,
  displayName: displayName,
  avatarUrl: avatarUrl,
  createdAt: _now,
  updatedAt: _now,
);

void main() {
  group('HouseholdMember', () {
    test('defaults: collectionSharing true, role null', () {
      final m = _make();
      expect(m.collectionSharing, isTrue);
      expect(m.role, isNull);
    });

    group('isOwner', () {
      test('true only for HouseholdRole.householdOwner', () {
        expect(_make(role: HouseholdRole.householdOwner).isOwner, isTrue);
        expect(_make(role: HouseholdRole.householdAdmin).isOwner, isFalse);
        expect(_make(role: HouseholdRole.householdMember).isOwner, isFalse);
        expect(_make(role: HouseholdRole.householdGuest).isOwner, isFalse);
        expect(_make(role: HouseholdRole.unknown).isOwner, isFalse);
        expect(_make().isOwner, isFalse, reason: 'null role is not owner');
      });
    });

    group('isAdmin', () {
      test('true for owner or admin only', () {
        expect(_make(role: HouseholdRole.householdOwner).isAdmin, isTrue);
        expect(_make(role: HouseholdRole.householdAdmin).isAdmin, isTrue);
        expect(_make(role: HouseholdRole.householdMember).isAdmin, isFalse);
        expect(_make(role: HouseholdRole.householdGuest).isAdmin, isFalse);
        expect(_make(role: HouseholdRole.unknown).isAdmin, isFalse);
        expect(_make().isAdmin, isFalse);
      });
    });

    test('round-trips with role enum field', () {
      final m = _make(
        role: HouseholdRole.householdAdmin,
        collectionSharing: false,
      );
      final round = HouseholdMember.fromJson(m.toJson());
      expect(round, equals(m));
    });

    // #493: a sharing change waiting for the server is this device's state,
    // so no payload can claim one and none is sent.
    group('a waiting collection sharing change (#493)', () {
      test('is not waiting by default', () {
        expect(_make().collectionSharingWaiting, isFalse);
      });

      test('is never written to JSON or read from it', () {
        final waiting = _make().copyWith(collectionSharingWaiting: true);

        final json = waiting.toJson();
        expect(json, isNot(contains('collectionSharingWaiting')));

        final read = HouseholdMember.fromJson({
          ...json,
          'collectionSharingWaiting': true,
        });
        expect(read.collectionSharingWaiting, isFalse);
      });
    });

    test(
      'json contains collectionSharing as boolean and role as PascalCase',
      () {
        final json = _make(role: HouseholdRole.householdOwner).toJson();
        expect(json['collectionSharing'], isTrue);
        expect(json['role'], equals('HouseholdOwner'));
      },
    );

    group("the member's name (#304)", () {
      test('name prefers the display name', () {
        expect(_make(username: 'alexd', displayName: 'Alex').name, 'Alex');
        expect(_make(username: 'alexd').name, 'alexd');
      });

      test('name is null for a member with no identity cached', () {
        expect(_make().name, isNull);
      });

      test('the names survive a JSON round trip', () {
        final m = _make(
          username: 'alexd',
          displayName: 'Alex',
          avatarUrl: 'https://x/a.png',
        );
        expect(HouseholdMember.fromJson(m.toJson()), equals(m));
      });
    });
  });
}
