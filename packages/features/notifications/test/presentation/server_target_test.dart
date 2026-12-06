import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';
import 'package:notifications/notifications.dart';
import 'package:notifications/src/presentation/server_target.dart';

/// What a notification opens, from the target the server sent (#1159).
void main() {
  test('a game opens the game', () {
    expect(
      notificationTargetFor(const ServerGameTarget('g1')),
      const GameTarget('g1'),
    );
  });

  group('an event', () {
    test('opens the event', () {
      expect(
        notificationTargetFor(const ServerEventTarget('e1')),
        const EventTarget('e1'),
      );
    });

    test('with a date opens its lineup on that date', () {
      expect(
        notificationTargetFor(
          const ServerEventTarget('e1', occurrenceId: 'o1'),
        ),
        const EventTarget('e1', tab: 'lineup', date: 'o1'),
      );
    });

    test('with a nomination opens its nominations', () {
      expect(
        notificationTargetFor(
          const ServerEventTarget('e1', nominationId: 'n1'),
        ),
        const EventTarget('e1', tab: 'nominations'),
      );
    });

    test('with a nomination and a date opens its nominations on the date', () {
      expect(
        notificationTargetFor(
          const ServerEventTarget(
            'e1',
            occurrenceId: 'o1',
            nominationId: 'n1',
          ),
        ),
        const EventTarget('e1', tab: 'nominations', date: 'o1'),
      );
    });
  });

  test('a household opens the household', () {
    expect(
      notificationTargetFor(const ServerHouseholdTarget('h1')),
      const HouseholdTarget('h1'),
    );
  });

  test("a household's invite opens its invites, not only those awaiting", () {
    expect(
      notificationTargetFor(
        const ServerHouseholdInvitesTarget('h1', inviteId: 'i1'),
      ),
      const HouseholdInvitesTarget('h1', awaitingApproval: false),
    );
  });

  group('a received invite', () {
    test("to a household opens the user's invite inbox", () {
      expect(
        notificationTargetFor(
          const ServerReceivedInviteTarget('i1', householdId: 'h1'),
        ),
        const InviteInboxTarget(),
      );
    });

    // The inbox lists event invites beside household ones (#511), and opens
    // at the top for either.
    test('a received event invite target opens the invite inbox', () {
      expect(
        notificationTargetFor(
          const ServerReceivedInviteTarget('i1', eventId: 'e1'),
        ),
        const InviteInboxTarget(),
      );
    });

    test('naming both an event and a household opens nothing', () {
      expect(
        notificationTargetFor(
          const ServerReceivedInviteTarget(
            'i1',
            eventId: 'e1',
            householdId: 'h1',
          ),
        ),
        isNull,
      );
    });

    test('naming neither opens nothing', () {
      expect(
        notificationTargetFor(const ServerReceivedInviteTarget('i1')),
        isNull,
      );
    });
  });

  test('a DataGateway opens the DataGateway', () {
    expect(
      notificationTargetFor(const ServerDataGatewayTarget('gw1')),
      const DataGatewayTarget('gw1'),
    );
  });
}
