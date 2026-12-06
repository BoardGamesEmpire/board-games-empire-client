import 'package:models/domain.dart';
import 'package:test/test.dart';

PartyInvite _invite({
  InviteContext context = const EventInviteContext(eventId: 'e_1'),
  String? inviteeName,
  String? inviteeEmail,
}) => PartyInvite(
  id: 'i_1',
  status: HouseholdInviteStatus.pending,
  inviter: const UserSummary(id: 'u_1', username: 'ana'),
  context: context,
  inviteeName: inviteeName,
  inviteeEmail: inviteeEmail,
  expiresAt: DateTime.utc(2026, 10, 26),
  createdAt: DateTime.utc(2026, 10, 19),
);

void main() {
  group('InviteContext', () {
    test('two event contexts with the same fields are equal', () {
      const a = EventInviteContext(
        eventId: 'e_1',
        eventTitle: 'Game night',
        role: EventRole.participant,
      );
      const b = EventInviteContext(
        eventId: 'e_1',
        eventTitle: 'Game night',
        role: EventRole.participant,
      );

      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a, isNot(equals(const EventInviteContext(eventId: 'e_2'))));
    });

    test('an event context and a household context are never equal', () {
      const event = EventInviteContext(eventId: 'h_1');
      const household = HouseholdInviteContext(householdId: 'h_1');

      expect(event, isNot(equals(household)));
      expect(household, isNot(equals(event)));
    });

    test('household and unknown contexts compare by their fields', () {
      expect(
        const HouseholdInviteContext(
          householdId: 'h_1',
          householdName: 'Home',
          role: HouseholdRole.householdMember,
        ),
        equals(
          const HouseholdInviteContext(
            householdId: 'h_1',
            householdName: 'Home',
            role: HouseholdRole.householdMember,
          ),
        ),
      );
      expect(
        const UnknownInviteContext(type: 'Club'),
        equals(const UnknownInviteContext(type: 'Club')),
      );
      expect(
        const UnknownInviteContext(type: 'Club'),
        isNot(equals(const UnknownInviteContext(type: 'Team'))),
      );
    });
  });

  group('PartyInvite', () {
    test('isEvent and isHousehold follow the context', () {
      final event = _invite();
      final household = _invite(context: const HouseholdInviteContext());
      final unknown = _invite(context: const UnknownInviteContext(type: 'X'));

      expect(event.isEvent, isTrue);
      expect(event.isHousehold, isFalse);
      expect(household.isEvent, isFalse);
      expect(household.isHousehold, isTrue);
      expect(unknown.isEvent, isFalse);
      expect(unknown.isHousehold, isFalse);
    });

    test('inviteeLabel prefers the name over the email', () {
      expect(
        _invite(inviteeName: 'Sam', inviteeEmail: 'sam@x.test').inviteeLabel,
        'Sam',
      );
      expect(_invite(inviteeEmail: 'sam@x.test').inviteeLabel, 'sam@x.test');
      expect(_invite().inviteeLabel, isNull);
    });
  });
}
