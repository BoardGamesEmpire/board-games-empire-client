import 'package:events/events.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';

import '../support/event_list_items.dart';

/// Who may invite to an event and who sees its open invites (#1119), asserted
/// row by row. The role lists are written out here rather than derived from
/// the implementation, so the rule can't drift without a test saying so.
void main() {
  EventPolicy policy({required bool allowMemberInvites}) => EventPolicy(
    id: 'p',
    eventId: 'e',
    allowMemberInvites: allowMemberInvites,
    allowGuestInvites: false,
    restrictToGameCategories: false,
    requireHostApprovalToJoin: false,
    allowSpectators: false,
    strictCapacity: false,
    gameAdditionMode: GameAdditionMode.direct,
    restrictToAttendeePool: false,
    voteThresholdType: VoteThresholdType.simpleMajority,
    voteQuorumType: VoteQuorumType.none,
    voteEligibility: VoteEligibility.allAttendees,
    interestedWeight: InterestedWeight.asAbstain,
    createdAt: kItemInstant,
    updatedAt: kItemInstant,
  );

  const attending = [
    EventRole.participant,
    EventRole.guest,
    EventRole.spectator,
  ];
  const all = [
    ...attending,
    EventRole.coHost,
    EventRole.organizer,
    EventRole.moderator,
  ];

  final plain = item('e-plain').event;
  final inHousehold = item('e-household', householdId: 'h-1').event;

  group('eventInviteRolesFor', () {
    test('a host offers every role but host', () {
      expect(eventInviteRolesFor(plain, eventRole: EventRole.host), all);
    });

    test('a co-host offers what a host does', () {
      expect(eventInviteRolesFor(plain, eventRole: EventRole.coHost), all);
    });

    test('an organizer offers participant, guest and spectator', () {
      expect(
        eventInviteRolesFor(plain, eventRole: EventRole.organizer),
        attending,
      );
    });

    test('a moderator may not invite, though they may add attendees', () {
      expect(
        eventInviteRolesFor(plain, eventRole: EventRole.moderator),
        isEmpty,
      );
      expect(
        attendeeReachFor(plain, eventRole: EventRole.moderator),
        AttendeeReach.attendingRoles,
      );
    });

    test('a participant offers participant while members may invite', () {
      expect(
        eventInviteRolesFor(
          plain,
          eventRole: EventRole.participant,
          policy: policy(allowMemberInvites: true),
        ),
        [EventRole.participant],
      );
    });

    test('a participant may not invite while members may not', () {
      expect(
        eventInviteRolesFor(
          plain,
          eventRole: EventRole.participant,
          policy: policy(allowMemberInvites: false),
        ),
        isEmpty,
      );
    });

    test('a participant may invite when the policy is not known: on', () {
      expect(
        eventInviteRolesFor(plain, eventRole: EventRole.participant),
        [EventRole.participant],
      );
    });

    test('the switch leaves the host, co-host and organizer their roles', () {
      final off = policy(allowMemberInvites: false);

      expect(
        eventInviteRolesFor(plain, eventRole: EventRole.host, policy: off),
        all,
      );
      expect(
        eventInviteRolesFor(plain, eventRole: EventRole.coHost, policy: off),
        all,
      );
      expect(
        eventInviteRolesFor(plain, eventRole: EventRole.organizer, policy: off),
        attending,
      );
    });

    test('a guest or spectator may not invite', () {
      expect(eventInviteRolesFor(plain, eventRole: EventRole.guest), isEmpty);
      expect(
        eventInviteRolesFor(plain, eventRole: EventRole.spectator),
        isEmpty,
      );
    });

    test('no role, or an unknown one, may not invite', () {
      expect(eventInviteRolesFor(plain), isEmpty);
      expect(eventInviteRolesFor(plain, eventRole: EventRole.unknown), isEmpty);
    });

    test('a household owner or admin, not attending, offers every role', () {
      for (final role in [
        HouseholdRole.householdOwner,
        HouseholdRole.householdAdmin,
      ]) {
        expect(eventInviteRolesFor(inHousehold, householdRole: role), all);
      }
    });

    test("the switch does not take a household admin's grant", () {
      expect(
        eventInviteRolesFor(
          inHousehold,
          householdRole: HouseholdRole.householdAdmin,
          eventRole: EventRole.participant,
          policy: policy(allowMemberInvites: false),
        ),
        all,
      );
    });

    test('a household admin on a non-household event has no grant', () {
      expect(
        eventInviteRolesFor(
          plain,
          householdRole: HouseholdRole.householdAdmin,
        ),
        isEmpty,
      );
    });

    test('a household member or guest has no grant', () {
      for (final role in [
        HouseholdRole.householdMember,
        HouseholdRole.householdGuest,
        HouseholdRole.unknown,
      ]) {
        expect(eventInviteRolesFor(inHousehold, householdRole: role), isEmpty);
      }
    });

    test('a household admin who is a moderator offers every role', () {
      expect(
        eventInviteRolesFor(
          inHousehold,
          eventRole: EventRole.moderator,
          householdRole: HouseholdRole.householdAdmin,
        ),
        all,
      );
    });

    test('a household admin who is a participant lists participant once', () {
      final roles = eventInviteRolesFor(
        inHousehold,
        eventRole: EventRole.participant,
        householdRole: HouseholdRole.householdAdmin,
      );

      expect(roles, all);
      expect(roles.toSet(), hasLength(roles.length));
    });

    test('a local-only event offers nobody anything', () {
      final local = inHousehold.copyWith(isLocalOnly: true);

      for (final role in EventRole.values) {
        expect(
          eventInviteRolesFor(
            local,
            eventRole: role,
            householdRole: HouseholdRole.householdOwner,
          ),
          isEmpty,
        );
      }
    });

    test('answers a list nothing can change', () {
      final roles = eventInviteRolesFor(plain, eventRole: EventRole.host);

      expect(() => roles.add(EventRole.host), throwsUnsupportedError);
      expect(
        () => eventInviteRolesFor(
          plain,
          eventRole: EventRole.participant,
        ).add(EventRole.guest),
        throwsUnsupportedError,
      );
    });

    test('never offers host or unknown', () {
      for (final role in EventRole.values) {
        final roles = eventInviteRolesFor(
          inHousehold,
          eventRole: role,
          householdRole: HouseholdRole.householdOwner,
        );

        expect(roles, isNot(contains(EventRole.host)));
        expect(roles, isNot(contains(EventRole.unknown)));
      }
    });
  });

  group('canListEventInvites', () {
    test('the host and a co-host see the list', () {
      expect(canListEventInvites(plain, eventRole: EventRole.host), isTrue);
      expect(canListEventInvites(plain, eventRole: EventRole.coHost), isTrue);
    });

    test('an organizer may invite but does not see the list', () {
      expect(
        canListEventInvites(plain, eventRole: EventRole.organizer),
        isFalse,
      );
    });

    test('no other event role sees the list', () {
      for (final role in [
        EventRole.moderator,
        EventRole.participant,
        EventRole.guest,
        EventRole.spectator,
        EventRole.unknown,
      ]) {
        expect(canListEventInvites(plain, eventRole: role), isFalse);
      }
      expect(canListEventInvites(plain), isFalse);
    });

    test("a household owner or admin sees a household event's list", () {
      for (final role in [
        HouseholdRole.householdOwner,
        HouseholdRole.householdAdmin,
      ]) {
        expect(canListEventInvites(inHousehold, householdRole: role), isTrue);
      }
    });

    test("a household admin does not see a non-household event's list", () {
      expect(
        canListEventInvites(
          plain,
          householdRole: HouseholdRole.householdAdmin,
        ),
        isFalse,
      );
    });

    test('a household member or guest does not see the list', () {
      for (final role in [
        HouseholdRole.householdMember,
        HouseholdRole.householdGuest,
        HouseholdRole.unknown,
      ]) {
        expect(
          canListEventInvites(inHousehold, householdRole: role),
          isFalse,
        );
      }
    });

    test('a local-only event has no list', () {
      final local = inHousehold.copyWith(isLocalOnly: true);

      expect(
        canListEventInvites(
          local,
          eventRole: EventRole.host,
          householdRole: HouseholdRole.householdOwner,
        ),
        isFalse,
      );
    });
  });
}
