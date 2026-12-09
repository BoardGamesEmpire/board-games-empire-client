import 'package:models/domain.dart';
import 'package:test/test.dart';

void main() {
  group('HouseholdSettings', () {
    test('gamePoolReach defaults to unknown', () {
      const settings = HouseholdSettings(
        memberInvitePolicy: MemberInvitePolicy.off,
      );

      expect(settings.gamePoolReach, Reach.unknown);
    });

    test('gamePoolReach round-trips through JSON', () {
      const settings = HouseholdSettings(
        memberInvitePolicy: MemberInvitePolicy.off,
        gamePoolReach: Reach.friends,
      );

      expect(HouseholdSettings.fromJson(settings.toJson()), settings);
    });

    test('an unknown gamePoolReach name in JSON reads as unknown', () {
      final settings = HouseholdSettings.fromJson(const {
        'memberInvitePolicy': 'Off',
        'gamePoolReach': 'Galaxy',
      });

      expect(settings.gamePoolReach, Reach.unknown);
    });
  });
}
