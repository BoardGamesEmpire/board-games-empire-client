import 'package:dio_network/src/invite/party_invite_json.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';

/// A listed invite row as the backend's `LISTED_PARTY_INVITE_SELECT` renders
/// it: the party shape, plus the `household` or `event` it is into.
Map<String, dynamic> _row({
  String type = 'Event',
  String roleName = 'EventParticipant',
  Map<String, dynamic> extra = const {},
}) => {
  'id': 'i_1',
  'status': 'Pending',
  'type': type,
  'inviteeName': 'Ana',
  'inviteeEmail': null,
  'message': 'Come along',
  'expiresAt': '2026-12-10T10:00:00.000Z',
  'createdAt': '2026-12-03T10:00:00.000Z',
  'role': {'id': 'r_1', 'name': roleName},
  'inviter': {
    'id': 'u_1',
    'username': 'bo',
    'profile': {'avatarUrl': null, 'displayName': 'Bo B'},
  },
  'household': null,
  'event': null,
  ...extra,
};

void main() {
  group('mapPartyInvite', () {
    test(
      'an Event row maps to an EventInviteContext with its title and event '
      'role',
      () {
        final invite = mapPartyInvite(
          _row(
            roleName: 'EventCoHost',
            extra: {
              'event': {'id': 'e1', 'title': 'Game night'},
            },
          ),
        );

        expect(
          invite.context,
          const EventInviteContext(
            eventId: 'e1',
            eventTitle: 'Game night',
            role: EventRole.coHost,
          ),
        );
        expect(invite.id, 'i_1');
        expect(invite.status, HouseholdInviteStatus.pending);
        expect(invite.inviter.displayName, 'Bo B');
        expect(invite.inviteeName, 'Ana');
        expect(invite.message, 'Come along');
        expect(invite.expiresAt, DateTime.utc(2026, 12, 10, 10));
        expect(invite.createdAt, DateTime.utc(2026, 12, 3, 10));
      },
    );

    test('a Household row keeps its household and household role', () {
      final invite = mapPartyInvite(
        _row(
          type: 'Household',
          roleName: 'HouseholdAdmin',
          extra: {
            'household': {'id': 'h1', 'name': 'The Burrow'},
          },
        ),
      );

      expect(
        invite.context,
        const HouseholdInviteContext(
          householdId: 'h1',
          householdName: 'The Burrow',
          role: HouseholdRole.householdAdmin,
        ),
      );
    });

    test('a Household row with no household keeps the role alone', () {
      final invite = mapPartyInvite(_row(type: 'Household', roleName: 'X'));

      expect(
        invite.context,
        const HouseholdInviteContext(role: HouseholdRole.unknown),
      );
    });

    test('a System row maps to UnknownInviteContext and keeps its id', () {
      final invite = mapPartyInvite(_row(type: 'System'));

      expect(invite.context, const UnknownInviteContext(type: 'System'));
      expect(invite.id, 'i_1');
    });

    test('an Event row without event uses the eventId given', () {
      final invite = mapPartyInvite(_row(), eventId: 'e2');

      expect(
        invite.context,
        const EventInviteContext(
          eventId: 'e2',
          role: EventRole.participant,
        ),
      );
    });

    test("an Event row's own event wins over the eventId given", () {
      final invite = mapPartyInvite(
        _row(
          extra: {
            'event': {'id': 'e1', 'title': 'Game night'},
          },
        ),
        eventId: 'e2',
      );

      expect((invite.context as EventInviteContext).eventId, 'e1');
    });

    test(
      'an Event row with neither event nor eventId is a FormatException',
      () {
        expect(() => mapPartyInvite(_row()), throwsFormatException);
      },
    );

    test('a row with no role keeps a context with no role', () {
      final invite = mapPartyInvite(
        _row(
          extra: {
            'role': null,
            'event': {'id': 'e1', 'title': 'Game night'},
          },
        ),
      );

      expect(
        invite.context,
        const EventInviteContext(eventId: 'e1', eventTitle: 'Game night'),
      );
    });
  });
}
