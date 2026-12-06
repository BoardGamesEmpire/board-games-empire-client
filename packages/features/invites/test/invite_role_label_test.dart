import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invites/invites.dart';
import 'package:models/domain.dart';

void main() {
  final l10n = lookupInvitesLocalizations(const Locale('en'));

  group('inviteRoleLabel', () {
    test('names a household role as a household one', () {
      const labels = {
        HouseholdRole.householdOwner: 'Household owner',
        HouseholdRole.householdAdmin: 'Household admin',
        HouseholdRole.householdMember: 'Household member',
        HouseholdRole.householdGuest: 'Household guest',
        HouseholdRole.unknown: "A role this app doesn't recognise",
      };
      expect(labels.keys, HouseholdRole.values.toSet());
      labels.forEach((role, label) {
        expect(
          inviteRoleLabel(l10n, HouseholdInviteContext(role: role)),
          label,
          reason: '$role',
        );
      });
    });

    test('names an event role as an event one', () {
      const labels = {
        EventRole.host: 'Event host',
        EventRole.coHost: 'Event co-host',
        EventRole.organizer: 'Event organizer',
        EventRole.moderator: 'Event moderator',
        EventRole.participant: 'Event participant',
        EventRole.guest: 'Event guest',
        EventRole.spectator: 'Event spectator',
        EventRole.unknown: "A role this app doesn't recognise",
      };
      expect(labels.keys, EventRole.values.toSet());
      labels.forEach((role, label) {
        expect(
          inviteRoleLabel(l10n, EventInviteContext(eventId: 'e1', role: role)),
          label,
          reason: '$role',
        );
      });
    });

    test('has nothing to say where the row names no role, or its kind is '
        'one this app does not know', () {
      expect(inviteRoleLabel(l10n, const HouseholdInviteContext()), isNull);
      expect(
        inviteRoleLabel(l10n, const EventInviteContext(eventId: 'e1')),
        isNull,
      );
      expect(
        inviteRoleLabel(l10n, const UnknownInviteContext(type: 'Campaign')),
        isNull,
      );
    });
  });
}
