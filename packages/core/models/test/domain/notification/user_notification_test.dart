import 'package:models/domain.dart';
import 'package:test/test.dart';

void main() {
  final created = DateTime.utc(2026, 11, 12, 10, 30);

  UserNotification unread() => UserNotification(
    id: 'n1',
    type: 'HouseholdInviteReceived',
    payload: const {'householdId': 'h1'},
    read: false,
    createdAt: created,
  );

  test('compares by value', () {
    expect(unread(), unread());
    expect(unread().markedRead(created), isNot(unread()));
  });

  test('markedRead sets read and readAt and keeps the rest', () {
    final readAt = DateTime.utc(2026, 11, 13);

    final marked = unread().markedRead(readAt);

    expect(marked.read, isTrue);
    expect(marked.readAt, readAt);
    expect(marked.id, 'n1');
    expect(marked.type, 'HouseholdInviteReceived');
    expect(marked.payload, const {'householdId': 'h1'});
    expect(marked.createdAt, created);
  });

  test('markedRead keeps the message and the target', () {
    final marked = UserNotification(
      id: 'n1',
      type: 'X',
      payload: const {},
      read: false,
      createdAt: created,
      message: const NotificationMessage(title: 'T', body: 'B'),
      target: const ServerGameTarget('g1'),
    ).markedRead(DateTime.utc(2026, 11, 13));

    expect(marked.message, const NotificationMessage(title: 'T', body: 'B'));
    expect(marked.target, const ServerGameTarget('g1'));
  });

  test('compares the message and the target', () {
    UserNotification row({
      NotificationMessage? message,
      ServerNotificationTarget? target,
    }) => UserNotification(
      id: 'n1',
      type: 'X',
      payload: const {},
      read: false,
      createdAt: created,
      message: message,
      target: target,
    );
    const message = NotificationMessage(title: 'T');
    const target = ServerGameTarget('g1');

    expect(
      row(message: message, target: target),
      row(message: message, target: target),
    );
    expect(row(message: message), isNot(row()));
    expect(
      row(message: message),
      isNot(row(message: const NotificationMessage(title: 'U'))),
    );
    expect(row(target: target), isNot(row()));
    expect(
      row(target: target),
      isNot(row(target: const ServerGameTarget('g2'))),
    );
  });

  // The values below are built from arguments, so they aren't const: two
  // equal consts are one object, and would be equal whatever props held.
  test('NotificationMessage compares by value', () {
    NotificationMessage message(String title, [String? body]) =>
        NotificationMessage(title: title, body: body);

    expect(message('T', 'B'), message('T', 'B'));
    expect(message('T', 'B'), isNot(message('U', 'B')));
    expect(message('T', 'B'), isNot(message('T', 'C')));
    expect(message('T', 'B'), isNot(message('T')));
  });

  group('ServerNotificationTarget', () {
    test('each target compares by its required id', () {
      final builders = <ServerNotificationTarget Function(String)>[
        ServerGameTarget.new,
        ServerEventTarget.new,
        ServerHouseholdTarget.new,
        (id) => ServerHouseholdInvitesTarget(id, inviteId: 'i1'),
        ServerReceivedInviteTarget.new,
        ServerDataGatewayTarget.new,
      ];

      for (final build in builders) {
        expect(build('a'), build('a'));
        expect(build('a'), isNot(build('b')));
      }
      expect(
        {for (final build in builders) build('a')},
        hasLength(builders.length),
        reason: 'targets of different kinds with one id are unequal',
      );
    });

    test('an event target compares its occurrence and its nomination', () {
      ServerEventTarget event({String? occurrence, String? nomination}) =>
          ServerEventTarget(
            'e1',
            occurrenceId: occurrence,
            nominationId: nomination,
          );

      expect(
        event(occurrence: 'a', nomination: 'b'),
        event(occurrence: 'a', nomination: 'b'),
      );
      expect(event(occurrence: 'a'), isNot(event()));
      expect(event(nomination: 'a'), isNot(event()));
      expect(event(occurrence: 'a'), isNot(event(nomination: 'a')));
    });

    test('a household invites target compares its invite', () {
      ServerHouseholdInvitesTarget invites(String inviteId) =>
          ServerHouseholdInvitesTarget('h1', inviteId: inviteId);

      expect(invites('a'), invites('a'));
      expect(invites('a'), isNot(invites('b')));
    });

    test('a received invite target compares its event and its household', () {
      ServerReceivedInviteTarget invite({String? event, String? household}) =>
          ServerReceivedInviteTarget(
            'i1',
            eventId: event,
            householdId: household,
          );

      expect(
        invite(event: 'a', household: 'b'),
        invite(event: 'a', household: 'b'),
      );
      expect(invite(event: 'a'), isNot(invite()));
      expect(invite(household: 'a'), isNot(invite()));
      expect(invite(event: 'a'), isNot(invite(household: 'a')));
    });
  });

  group('NotificationPage', () {
    test('hasMore follows nextCursor', () {
      expect(
        NotificationPage(items: [unread()], nextCursor: 'c1').hasMore,
        isTrue,
      );
      expect(NotificationPage(items: [unread()]).hasMore, isFalse);
    });

    test('compares by value', () {
      expect(
        NotificationPage(items: [unread()], nextCursor: 'c1'),
        NotificationPage(items: [unread()], nextCursor: 'c1'),
      );
      expect(
        NotificationPage(items: [unread()], nextCursor: 'c1'),
        isNot(NotificationPage(items: [unread()])),
      );
    });
  });
}
