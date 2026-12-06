import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';
import 'package:notifications/l10n/notifications_localizations_en.dart';
import 'package:notifications/notifications.dart';

import '../support/harness.dart';

void main() {
  final l10n = NotificationsLocalizationsEn();

  NotificationPresentation present(
    String type,
    Map<String, Object?> payload, {
    NotificationMessage? message,
    ServerNotificationTarget? target,
  }) => presentNotification(
    l10n,
    UserNotification(
      id: 'n1',
      type: type,
      payload: payload,
      read: false,
      createdAt: DateTime.utc(2026, 11, 27),
      message: message,
      target: target,
    ),
  );

  const household = <String, Object?>{
    'householdId': 'h1',
    'householdName': 'The Smiths',
  };

  final plain = NotificationPresentation(
    icon: Icons.notifications_none,
    title: l10n.notificationUnknownTitle,
  );

  group('HouseholdInviteReceived', () {
    const payload = {...household, 'inviteId': 'i1', 'inviterName': 'Ana'};

    test('names the inviter and the household, and opens the invites', () {
      final presentation = present('HouseholdInviteReceived', payload);

      expect(presentation.title, contains('Ana'));
      expect(presentation.title, contains('The Smiths'));
      expect(presentation.detail, isNull);
      expect(presentation.icon, Icons.mail_outline);
      expect(presentation.target, const InviteInboxTarget());
    });

    test('with no inviter name is a plain row', () {
      final presentation = present('HouseholdInviteReceived', {
        ...household,
        'inviteId': 'i1',
      });

      expect(presentation, plain);
    });
  });

  group('HouseholdInviteAwaitingApproval', () {
    const payload = {
      ...household,
      'inviteId': 'i1',
      'inviterName': 'Ana',
      'inviteeId': 'u2',
      'inviteeName': 'Bo',
      'inviteeEmail': null,
    };

    test('names the inviter in the title and the invitee in the detail', () {
      final presentation = present('HouseholdInviteAwaitingApproval', payload);

      expect(presentation.title, contains('Ana'));
      expect(presentation.title, contains('The Smiths'));
      expect(presentation.detail, contains('Bo'));
      expect(presentation.icon, Icons.how_to_reg_outlined);
    });

    test("opens the household's invites awaiting approval", () {
      final presentation = present('HouseholdInviteAwaitingApproval', payload);

      expect(
        presentation.target,
        const HouseholdInvitesTarget('h1', awaitingApproval: true),
      );
    });

    test('names the address when the invite gave no name', () {
      final presentation = present('HouseholdInviteAwaitingApproval', {
        ...payload,
        'inviteeId': null,
        'inviteeName': null,
        'inviteeEmail': 'bo@x.org',
      });

      expect(presentation.detail, contains('bo@x.org'));
      expect(presentation.target, isNotNull);
    });

    test('says "someone" when the invite gave neither name nor address', () {
      final presentation = present('HouseholdInviteAwaitingApproval', {
        ...payload,
        'inviteeId': null,
        'inviteeName': null,
        'inviteeEmail': null,
      });

      expect(presentation.detail, l10n.notificationInviteeUnnamedDetail);
      expect(presentation.detail, contains('someone'));
      expect(presentation.target, isNotNull);
    });

    test('an invitee name that is not a string falls back to the address', () {
      final presentation = present('HouseholdInviteAwaitingApproval', {
        ...payload,
        'inviteeName': 42,
        'inviteeEmail': 'bo@x.org',
      });

      expect(presentation.detail, contains('bo@x.org'));
    });
  });

  group('HouseholdInviteAccepted', () {
    const payload = {
      ...household,
      'inviteId': 'i1',
      'memberUserId': 'u2',
      'memberName': 'Bo',
    };

    test('names the new member and opens the household', () {
      final presentation = present('HouseholdInviteAccepted', payload);

      expect(presentation.title, contains('Bo'));
      expect(presentation.title, contains('The Smiths'));
      expect(presentation.icon, Icons.group_add_outlined);
      expect(presentation.target, const HouseholdTarget('h1'));
    });

    test('with no member name is a plain row', () {
      final presentation = present('HouseholdInviteAccepted', {
        ...payload,
        'memberName': null,
      });

      expect(presentation, plain);
    });
  });

  group('HouseholdInviteDeclined', () {
    const payload = {
      ...household,
      'inviteId': 'i1',
      'inviteeId': 'u2',
      'inviteeName': 'Bo',
      'inviteeEmail': null,
    };

    test('names the invitee and opens the declined invite', () {
      final presentation = present('HouseholdInviteDeclined', payload);

      expect(presentation.title, contains('Bo'));
      expect(presentation.title, contains('The Smiths'));
      expect(presentation.icon, Icons.person_off_outlined);
      expect(presentation.target, const DeclinedInviteTarget('h1'));
    });

    test('names the address when the invite gave no name', () {
      final presentation = present('HouseholdInviteDeclined', {
        ...payload,
        'inviteeId': null,
        'inviteeName': null,
        'inviteeEmail': 'bo@x.org',
      });

      expect(presentation.title, contains('bo@x.org'));
      expect(presentation.target, const DeclinedInviteTarget('h1'));
    });

    test('says "someone" when the invite gave neither name nor address', () {
      final presentation = present('HouseholdInviteDeclined', {
        ...payload,
        'inviteeId': null,
        'inviteeName': null,
        'inviteeEmail': null,
      });

      expect(
        presentation.title,
        l10n.notificationHouseholdInviteDeclinedUnnamedTitle('The Smiths'),
      );
      expect(presentation.title, contains('Someone'));
      expect(presentation.target, const DeclinedInviteTarget('h1'));
    });
  });

  group('HouseholdOwnershipTransferred', () {
    const payload = {
      ...household,
      'previousOwnerMemberId': 'm1',
      'previousOwnerName': 'Ana',
      'newOwnerMemberId': 'm2',
      'newOwnerName': 'Bo',
    };

    test('names the previous owner and opens the household', () {
      final presentation = present('HouseholdOwnershipTransferred', payload);

      expect(presentation.title, contains('Ana'));
      expect(presentation.title, contains('The Smiths'));
      expect(presentation.icon, Icons.workspace_premium_outlined);
      expect(presentation.target, const HouseholdTarget('h1'));
    });

    test('says "the previous owner" when their user was deleted', () {
      final presentation = present('HouseholdOwnershipTransferred', {
        ...payload,
        'previousOwnerName': null,
      });

      expect(presentation.title, contains('the previous owner'));
      expect(presentation.target, const HouseholdTarget('h1'));
    });
  });

  group('DataGatewayAutoDisabled', () {
    const payload = <String, Object?>{
      'gatewayId': 'g1',
      'gatewayName': 'BoardGameGeek',
      'reason': 'repeated_connection_failure',
      'consecutiveFailures': 5,
      'firstFailureAt': '2026-11-27T10:00:00.000Z',
      'lastFailureAt': '2026-11-27T10:05:00.000Z',
      'lastError': 'connect ECONNREFUSED 10.0.0.7:443',
    };

    test('names the DataGateway in the title and opens it', () {
      final presentation = present('DataGatewayAutoDisabled', payload);

      expect(presentation.title, contains('BoardGameGeek'));
      expect(
        presentation.title,
        'BoardGameGeek was switched off automatically',
      );
      expect(presentation.icon, Icons.power_off_outlined);
      expect(presentation.target, const DataGatewayTarget('g1'));
    });

    test('words repeated_connection_failure', () {
      final presentation = present('DataGatewayAutoDisabled', payload);

      expect(presentation.detail, l10n.notificationDataGatewayConnectDetail);
      expect(presentation.detail, contains("couldn't connect"));
    });

    test('words repeated_call_failure', () {
      final presentation = present('DataGatewayAutoDisabled', {
        ...payload,
        'reason': 'repeated_call_failure',
      });

      expect(presentation.detail, l10n.notificationDataGatewayCallDetail);
      expect(presentation.detail, contains('calls kept failing'));
    });

    test('words a reason it does not know, and one that is not a string', () {
      for (final reason in <Object?>['rate_limited', 7, null, '']) {
        final presentation = present('DataGatewayAutoDisabled', {
          ...payload,
          'reason': reason,
        });

        expect(
          presentation.detail,
          l10n.notificationDataGatewayGenericDetail,
          reason: '$reason',
        );
        expect(presentation.target, const DataGatewayTarget('g1'));
      }
    });

    test('the quote is lastError, as the upstream wrote it', () {
      const error = '  Verbindung verweigert:\n\tECONNREFUSED  ';
      final presentation = present('DataGatewayAutoDisabled', {
        ...payload,
        'lastError': error,
      });

      expect(presentation.quote, error);
      // An error, which the page offers to copy (#545).
      expect(presentation.quoteIsError, isTrue);
      expect(presentation.title, isNot(contains('Verbindung')));
      expect(presentation.detail, isNot(contains('Verbindung')));
    });

    test('with no lastError has no quote but is still a row', () {
      final presentation = present('DataGatewayAutoDisabled', {
        ...payload,
        'lastError': null,
      });

      expect(presentation.quote, isNull);
      expect(presentation.title, contains('BoardGameGeek'));
      expect(presentation.target, const DataGatewayTarget('g1'));
    });

    test('missing required field is a plain row', () {
      expect(
        present('DataGatewayAutoDisabled', {...payload, 'gatewayId': null}),
        plain,
      );
      expect(
        present('DataGatewayAutoDisabled', {...payload, 'gatewayName': 3}),
        plain,
      );
      expect(present('DataGatewayAutoDisabled', const {}), plain);
    });
  });

  group('DataGatewayCapabilitiesLost', () {
    const payload = <String, Object?>{
      'gatewayId': 'g1',
      'gatewayName': 'BoardGameGeek',
      'lostCapabilities': ['Search', 'Fetch'],
    };

    test('names the DataGateway and opens it', () {
      final presentation = present('DataGatewayCapabilitiesLost', payload);

      expect(presentation.title, contains('BoardGameGeek'));
      expect(presentation.icon, Icons.extension_off_outlined);
      expect(presentation.target, const DataGatewayTarget('g1'));
      expect(presentation.quote, isNull);
    });

    test('counts the capabilities lost, in the plural', () {
      expect(
        present('DataGatewayCapabilitiesLost', payload).detail,
        l10n.notificationDataGatewayCapabilitiesLostDetail(2),
      );
      expect(
        present('DataGatewayCapabilitiesLost', {
          ...payload,
          'lostCapabilities': ['Search'],
        }).detail,
        l10n.notificationDataGatewayCapabilitiesLostDetail(1),
      );
      expect(
        l10n.notificationDataGatewayCapabilitiesLostDetail(1),
        '1 thing the server was using it for is gone',
      );
      expect(
        l10n.notificationDataGatewayCapabilitiesLostDetail(2),
        '2 things the server was using it for are gone',
      );
    });

    test('counts only the entries that are text', () {
      final presentation = present('DataGatewayCapabilitiesLost', {
        ...payload,
        'lostCapabilities': ['Search', 4, null, '', 'Fetch'],
      });

      expect(
        presentation.detail,
        l10n.notificationDataGatewayCapabilitiesLostDetail(2),
      );
    });

    test('does not count an entry with only whitespace in it', () {
      final presentation = present('DataGatewayCapabilitiesLost', {
        ...payload,
        'lostCapabilities': ['Search', '   ', '\t\n', 'Fetch'],
      });

      expect(
        presentation.detail,
        l10n.notificationDataGatewayCapabilitiesLostDetail(2),
      );
      expect(
        present('DataGatewayCapabilitiesLost', {
          ...payload,
          'lostCapabilities': ['  '],
        }).detail,
        isNull,
      );
    });

    test('an empty list is a row with no detail', () {
      final presentation = present('DataGatewayCapabilitiesLost', {
        ...payload,
        'lostCapabilities': <Object?>[],
      });

      expect(presentation.detail, isNull);
      expect(presentation.target, const DataGatewayTarget('g1'));
    });

    test('missing required field is a plain row', () {
      expect(
        present('DataGatewayCapabilitiesLost', {...payload, 'gatewayId': ''}),
        plain,
      );
      expect(
        present('DataGatewayCapabilitiesLost', {
          ...payload,
          'gatewayName': null,
        }),
        plain,
      );
      expect(
        present('DataGatewayCapabilitiesLost', {
          'gatewayId': 'g1',
          'gatewayName': 'BoardGameGeek',
        }),
        plain,
      );
      expect(
        present('DataGatewayCapabilitiesLost', {
          ...payload,
          'lostCapabilities': 'Search',
        }),
        plain,
      );
      expect(present('DataGatewayCapabilitiesLost', const {}), plain);
    });
  });

  group('UsernameVariantAssigned', () {
    const payload = <String, Object?>{
      'username': 'jason-2',
      'requestedUsername': 'jason',
      'usernameChangeAllowed': true,
    };

    test('names both usernames as-is and opens nothing', () {
      final presentation = present('UsernameVariantAssigned', payload);

      expect(
        presentation.title,
        l10n.notificationUsernameVariantAssignedTitle('jason-2', 'jason'),
      );
      expect(presentation.title, contains('jason-2'));
      expect(presentation.title, contains('jason'));
      expect(presentation.icon, Icons.alternate_email);
      expect(presentation.quote, isNull);
      expect(presentation.target, isNull);
    });

    test('inserts a username with markup or spaces unchanged', () {
      final presentation = present('UsernameVariantAssigned', {
        ...payload,
        'username': ' <b>j{0}</b> ',
        'requestedUsername': "O'Neil",
      });

      expect(
        presentation.title,
        l10n.notificationUsernameVariantAssignedTitle(
          ' <b>j{0}</b> ',
          "O'Neil",
        ),
      );
    });

    test('says they can change it when the server allows it', () {
      expect(
        present('UsernameVariantAssigned', payload).detail,
        l10n.notificationUsernameVariantAssignedChangeAllowedDetail,
      );
    });

    test('says a server admin can change it when the server does not', () {
      expect(
        present('UsernameVariantAssigned', {
          ...payload,
          'usernameChangeAllowed': false,
        }).detail,
        l10n.notificationUsernameVariantAssignedChangeNotAllowedDetail,
      );
    });

    test('a usernameChangeAllowed that is not a bool counts as false', () {
      for (final value in <Object?>[null, 'true', 1, 'yes']) {
        final presentation = present('UsernameVariantAssigned', {
          ...payload,
          'usernameChangeAllowed': value,
        });

        expect(
          presentation.detail,
          l10n.notificationUsernameVariantAssignedChangeNotAllowedDetail,
          reason: '$value',
        );
        expect(presentation.title, isNot(l10n.notificationUnknownTitle));
      }

      final missing = Map<String, Object?>.of(payload)
        ..remove('usernameChangeAllowed');
      expect(
        present('UsernameVariantAssigned', missing).detail,
        l10n.notificationUsernameVariantAssignedChangeNotAllowedDetail,
      );
    });

    test('missing required field is a plain row', () {
      expect(
        present('UsernameVariantAssigned', {...payload, 'username': null}),
        plain,
      );
      expect(
        present('UsernameVariantAssigned', {...payload, 'username': ' '}),
        plain,
      );
      expect(
        present('UsernameVariantAssigned', {
          ...payload,
          'requestedUsername': 3,
        }),
        plain,
      );
      expect(
        present('UsernameVariantAssigned', {
          'username': 'jason-2',
          'usernameChangeAllowed': true,
        }),
        plain,
      );
      expect(present('UsernameVariantAssigned', const {}), plain);
    });
  });

  group('event notifications that open the event', () {
    const event = <String, Object?>{
      'eventId': 'e1',
      'eventTitle': 'Friday Night Games',
    };

    test('EventCreated names the event and opens it', () {
      final presentation = present('EventCreated', event);

      expect(
        presentation.title,
        l10n.notificationEventCreatedTitle('Friday Night Games'),
      );
      expect(presentation.title, contains('Friday Night Games'));
      expect(presentation.target, const EventTarget('e1'));
      expect(presentation.icon, Icons.event_outlined);
    });

    test('EventReopened names the event and opens it', () {
      final presentation = present('EventReopened', event);

      expect(
        presentation.title,
        l10n.notificationEventReopenedTitle('Friday Night Games'),
      );
      expect(presentation.title, contains('reopened'));
      expect(presentation.target, const EventTarget('e1'));
    });

    test('EventCancelled quotes the reason as the host wrote it', () {
      const reason = '  Wasserschaden im <Keller>  ';
      final presentation = present('EventCancelled', {
        ...event,
        'reason': reason,
      });

      expect(
        presentation.title,
        l10n.notificationEventCancelledTitle('Friday Night Games'),
      );
      expect(presentation.title, contains('cancelled'));
      expect(presentation.quote, reason);
      // A host's words, not an error: nothing offers to copy them.
      expect(presentation.quoteIsError, isFalse);
      expect(presentation.target, const EventTarget('e1'));
    });

    test('EventCancelled with a null or non-string reason has no quote', () {
      for (final reason in <Object?>[null, '', '   ', 4]) {
        final presentation = present('EventCancelled', {
          ...event,
          'reason': reason,
        });

        expect(presentation.quote, isNull, reason: '$reason');
        expect(presentation.target, const EventTarget('e1'));
      }
      expect(present('EventCancelled', event).quote, isNull);
    });

    test('EventRsvpReceived names the attendee and opens the event', () {
      final presentation = present('EventRsvpReceived', {
        ...event,
        'attendeeName': 'Ana',
      });

      expect(
        presentation.title,
        l10n.notificationEventRsvpReceivedTitle('Ana', 'Friday Night Games'),
      );
      expect(presentation.title, contains('Ana'));
      expect(presentation.target, const EventTarget('e1'));
    });

    test('EventRsvpReceived with no attendee name says no account', () {
      for (final name in <Object?>[null, '', '   ']) {
        final presentation = present('EventRsvpReceived', {
          ...event,
          'attendeeName': name,
        });

        expect(
          presentation.title,
          l10n.notificationEventRsvpReceivedNoAccountTitle(
            'Friday Night Games',
          ),
          reason: '$name',
        );
        expect(
          presentation.title,
          'Someone without an account replied to Friday Night Games',
        );
        expect(presentation.title.toLowerCase(), isNot(contains('guest')));
        expect(presentation.target, const EventTarget('e1'));
      }
      expect(
        present('EventRsvpReceived', event).title,
        contains('without an account'),
      );
    });

    test('EventRsvpChanged names who changed it and the new answer', () {
      final presentation = present('EventRsvpChanged', {
        ...event,
        'changedByName': 'Bo',
        'status': 'NotAttending',
      });

      expect(
        presentation.title,
        l10n.notificationEventRsvpChangedTitle('Bo', 'Friday Night Games'),
      );
      expect(
        presentation.detail,
        l10n.notificationEventRsvpNowNotAttendingDetail,
      );
      expect(presentation.target, const EventTarget('e1'));
    });

    test('EventRsvpChanged words each answer', () {
      const words = {
        'Attending': 'Now: Going',
        'Maybe': 'Now: Maybe',
        'NotAttending': 'Now: Not going',
        'Invited': 'Now: Invited',
      };
      for (final MapEntry(:key, :value) in words.entries) {
        final presentation = present('EventRsvpChanged', {
          ...event,
          'changedByName': 'Bo',
          'status': key,
        });

        expect(presentation.detail, value, reason: key);
      }
    });

    test('EventRsvpChanged with a status it does not know has no detail', () {
      for (final status in <Object?>['Waitlisted', 2, null]) {
        final presentation = present('EventRsvpChanged', {
          ...event,
          'changedByName': 'Bo',
          'status': status,
        });

        expect(presentation.detail, isNull, reason: '$status');
        expect(presentation.target, const EventTarget('e1'));
      }
    });

    test('EventRsvpChanged with no name gives the generic wording', () {
      for (final name in <Object?>[null, '', '   ']) {
        final presentation = present('EventRsvpChanged', {
          ...event,
          'changedByName': name,
          'status': 'Maybe',
        });

        expect(
          presentation.title,
          l10n.notificationEventRsvpChangedUnnamedTitle('Friday Night Games'),
          reason: '$name',
        );
        expect(presentation.detail, 'Now: Maybe');
        expect(presentation.target, const EventTarget('e1'));
      }
    });

    test('EventRsvpReceived with a name that is not text is a plain row', () {
      for (final name in <Object?>[
        3,
        true,
        1.5,
        const ['Ana'],
        const {},
      ]) {
        expect(
          present('EventRsvpReceived', {...event, 'attendeeName': name}),
          plain,
          reason: '$name',
        );
      }
    });

    test('EventRsvpChanged with a name that is not text is a plain row', () {
      for (final name in <Object?>[
        3,
        true,
        1.5,
        const ['Bo'],
        const {},
      ]) {
        expect(
          present('EventRsvpChanged', {
            ...event,
            'changedByName': name,
            'status': 'Maybe',
          }),
          plain,
          reason: '$name',
        );
      }
    });

    test('EventInviteAccepted names the invitee and opens the event', () {
      final presentation = present('EventInviteAccepted', {
        ...event,
        'inviteId': 'i1',
        'inviteeName': 'Cy',
      });

      expect(
        presentation.title,
        l10n.notificationEventInviteAcceptedTitle('Cy', 'Friday Night Games'),
      );
      expect(presentation.title, contains('accepted'));
      expect(presentation.target, const EventTarget('e1'));
    });

    test('EventInviteDeclined names the invitee and opens the event', () {
      final presentation = present('EventInviteDeclined', {
        ...event,
        'inviteId': 'i1',
        'inviteeName': 'Cy',
      });

      expect(
        presentation.title,
        l10n.notificationEventInviteDeclinedTitle('Cy', 'Friday Night Games'),
      );
      expect(presentation.title, contains('declined'));
      expect(presentation.target, const EventTarget('e1'));
    });

    test('names and titles go in unchanged', () {
      const title = '  {Spiel} <b>Abend</b> \u{00DF}  ';
      final presentation = present('EventRsvpReceived', {
        'eventId': 'e1',
        'eventTitle': title,
        'attendeeName': '{who} <i>',
      });

      expect(presentation.title, contains(title));
      expect(presentation.title, contains('{who} <i>'));
    });

    // Removal takes only what attending gave: a household, public or
    // friends' event is still theirs to see.
    test('EventAttendeeRemoved says what happened and opens the event', () {
      final presentation = present('EventAttendeeRemoved', event);

      expect(
        presentation.title,
        l10n.notificationEventAttendeeRemovedTitle('Friday Night Games'),
      );
      expect(presentation.title, contains('removed'));
      expect(presentation.target, const EventTarget('e1'));
      expect(presentation.icon, Icons.person_remove_outlined);
    });

    test('missing required field is a plain row', () {
      for (final type in [
        'EventCreated',
        'EventReopened',
        'EventCancelled',
        'EventRsvpReceived',
        'EventRsvpChanged',
        'EventInviteAccepted',
        'EventInviteDeclined',
        'EventAttendeeRemoved',
      ]) {
        const full = <String, Object?>{
          'eventId': 'e1',
          'eventTitle': 'Friday Night Games',
          'attendeeName': 'Ana',
          'changedByName': 'Bo',
          'status': 'Maybe',
          'inviteeName': 'Cy',
        };
        expect(present(type, full), isNot(plain), reason: type);
        expect(present(type, {...full, 'eventId': null}), plain, reason: type);
        expect(present(type, {...full, 'eventId': 5}), plain, reason: type);
        expect(
          present(type, {...full, 'eventTitle': null}),
          plain,
          reason: type,
        );
        expect(present(type, const {}), plain, reason: type);
      }
      expect(
        present('EventInviteAccepted', {...event, 'inviteeName': null}),
        plain,
      );
      expect(
        present('EventInviteDeclined', {...event, 'inviteeName': ''}),
        plain,
      );
    });
  });

  group('event notifications that open nothing', () {
    const event = <String, Object?>{
      'eventId': 'e1',
      'eventTitle': 'Friday Night Games',
    };

    test('EventDeleted says what happened and opens nothing', () {
      final presentation = present('EventDeleted', event);

      expect(
        presentation.title,
        l10n.notificationEventDeletedTitle('Friday Night Games'),
      );
      expect(presentation.title, contains('deleted'));
      expect(presentation.target, isNull);
    });

    test('missing required field is a plain row', () {
      const full = <String, Object?>{
        'eventId': 'e1',
        'eventTitle': 'Friday Night Games',
      };
      expect(present('EventDeleted', full), isNot(plain));
      expect(present('EventDeleted', {...full, 'eventId': null}), plain);
      expect(present('EventDeleted', {...full, 'eventTitle': 7}), plain);
      expect(present('EventDeleted', const {}), plain);
    });
  });

  // An invite waiting in the inbox, which lists event invites beside
  // household ones (#511, #1133).
  group('EventInviteReceived', () {
    const event = <String, Object?>{
      'eventId': 'e1',
      'eventTitle': 'Friday Night Games',
    };

    test('EventInviteReceived opens the invite inbox', () {
      final presentation = present('EventInviteReceived', {
        ...event,
        'inviteId': 'i1',
        'inviterName': 'Ana',
      });

      expect(
        presentation.title,
        l10n.notificationEventInviteReceivedTitle('Ana', 'Friday Night Games'),
      );
      expect(presentation.title, contains('invited you'));
      expect(presentation.icon, Icons.mail_outline);
      expect(presentation.target, const InviteInboxTarget());
    });

    test('missing required field is a plain row', () {
      const full = <String, Object?>{...event, 'inviterName': 'Ana'};
      final cases = <String, Map<String, Object?>>{
        'no eventId': {...full, 'eventId': null},
        'a numeric eventTitle': {...full, 'eventTitle': 7},
        'no inviterName': {...full, 'inviterName': null},
        'an empty payload': const {},
      };
      expect(present('EventInviteReceived', full), isNot(plain));
      for (final MapEntry(:key, :value) in cases.entries) {
        expect(present('EventInviteReceived', value), plain, reason: key);
      }
    });
  });

  group('date notifications', () {
    const payload = <String, Object?>{
      'eventId': 'e1',
      'eventTitle': 'Friday Night Games',
      'occurrenceId': 'o1',
      'occurrenceLabel': 'Saturday Evening',
    };
    const target = EventTarget('e1', tab: 'lineup', date: 'o1');

    const titles = {
      'EventOccurrenceProposed': 'proposed',
      'EventOccurrenceConfirmed': 'confirmed',
      'EventOccurrenceDeclined': 'declined',
      'EventOccurrenceCanceled': 'cancelled',
      'EventOccurrenceRescheduled': 'rescheduled',
    };

    for (final MapEntry(:key, :value) in titles.entries) {
      test('$key names the event, shows the date, and opens it', () {
        final presentation = present(key, payload);

        expect(presentation.title, contains('Friday Night Games'));
        expect(presentation.title, contains(value));
        expect(presentation.detail, 'Date: Saturday Evening');
        expect(presentation.target, target);
      });

      test('$key with a null occurrenceLabel has no detail', () {
        for (final label in <Object?>[null, '', '  ', 5]) {
          final presentation = present(key, {
            ...payload,
            'occurrenceLabel': label,
          });

          expect(presentation.detail, isNull, reason: '$label');
          expect(presentation.target, target, reason: '$label');
        }
        final absent = {...payload}..remove('occurrenceLabel');
        expect(present(key, absent).target, target);
      });

      test('$key missing required field is a plain row', () {
        expect(present(key, {...payload, 'occurrenceId': null}), plain);
        expect(present(key, {...payload, 'occurrenceId': 3}), plain);
        expect(present(key, {...payload, 'eventId': null}), plain);
        expect(present(key, {...payload, 'eventTitle': null}), plain);
        expect(present(key, const {}), plain);
      });
    }

    test('words each date notification differently', () {
      final seen = {
        for (final type in titles.keys) present(type, payload).title,
      };

      expect(seen, hasLength(titles.length));
    });

    test('the date label goes in unchanged', () {
      final presentation = present('EventOccurrenceConfirmed', {
        ...payload,
        'occurrenceLabel': '  {Freitag} <b>4.</b>  ',
      });

      expect(presentation.detail, 'Date:   {Freitag} <b>4.</b>  ');
    });
  });

  group('nomination notifications', () {
    const eventPayload = <String, Object?>{
      'eventId': 'e1',
      'eventTitle': 'Friday Night Games',
      'nominationId': 'n9',
      'nominatedGameTitle': 'Catan',
    };
    const target = EventTarget('e1', tab: 'nominations');

    test('GameNominated names the game and the event, and opens the '
        'nominations', () {
      final presentation = present('GameNominated', eventPayload);

      expect(presentation.title, 'Catan was nominated for Friday Night Games');
      expect(presentation.detail, isNull);
      expect(presentation.quote, isNull);
      expect(presentation.icon, Icons.how_to_vote_outlined);
      expect(presentation.target, target);
    });

    test('GameNominated missing a required field is a plain row', () {
      for (final key in ['eventId', 'eventTitle', 'nominatedGameTitle']) {
        for (final value in <Object?>[null, '', '  ', 4]) {
          expect(
            present('GameNominated', {...eventPayload, key: value}),
            plain,
            reason: '$key $value',
          );
        }
        final absent = {...eventPayload}..remove(key);
        expect(present('GameNominated', absent), plain, reason: key);
      }
      expect(present('GameNominated', const {}), plain);
    });

    test('GameNominated puts the game and event in unchanged', () {
      final presentation = present('GameNominated', {
        ...eventPayload,
        'eventTitle': ' {Freitag} <b>1</b> ',
        'nominatedGameTitle': ' 7 Wonders {x} ',
      });

      expect(
        presentation.title,
        ' 7 Wonders {x}  was nominated for  {Freitag} <b>1</b> ',
      );
    });

    // The outcome payload names the nomination and the game but not the
    // event, so these rows can't either.
    const outcomePayload = <String, Object?>{
      'eventId': 'e1',
      'nominationId': 'n9',
      'nominatedGameTitle': 'Catan',
    };
    // Each outcome, with the title it words for a game name.
    final outcomes = <String, String Function(String)>{
      'GameNominationApproved': (name) =>
          'Your nomination of $name was approved',
      'GameNominationRejected': (name) =>
          'Your nomination of $name was turned down',
      'GameNominationPassed': (name) =>
          'Your nomination of $name passed the vote',
      'GameNominationFailed': (name) =>
          "Your nomination of $name didn't pass the vote",
      'GameNominationQuorumNotMet': (name) =>
          'Too few people voted on your nomination of $name',
    };

    for (final MapEntry(:key, value: title) in outcomes.entries) {
      test('$key words the outcome and opens the nominations', () {
        final presentation = present(key, outcomePayload);

        expect(presentation.title, title('Catan'));
        expect(presentation.detail, isNull);
        expect(presentation.quote, isNull);
        expect(presentation.target, target);
      });

      test('$key missing a required field is a plain row', () {
        for (final field in ['eventId', 'nominatedGameTitle']) {
          for (final bad in <Object?>[null, '', '  ', 4]) {
            expect(
              present(key, {...outcomePayload, field: bad}),
              plain,
              reason: '$field $bad',
            );
          }
          final absent = {...outcomePayload}..remove(field);
          expect(present(key, absent), plain, reason: field);
        }
        expect(present(key, const {}), plain);
      });
    }

    test('words each outcome and its icon differently', () {
      final titles = {
        for (final type in outcomes.keys) present(type, outcomePayload).title,
      };
      final icons = {
        for (final type in outcomes.keys) present(type, outcomePayload).icon,
      };

      expect(titles, hasLength(outcomes.length));
      expect(icons, hasLength(outcomes.length));
    });

    // Each of the six types, with the payload it comes with and the title it
    // words for a game name.
    final nominations =
        <String, (Map<String, Object?>, String Function(String))>{
          'GameNominated': (
            eventPayload,
            (name) => '$name was nominated for Friday Night Games',
          ),
          for (final MapEntry(:key, :value) in outcomes.entries)
            key: (outcomePayload, value),
        };

    for (final MapEntry(:key, value: (payload, title)) in nominations.entries) {
      Map<String, Object?> withSubtitle(Object? subtitle) => {
        ...payload,
        'nominatedGameSubtitle': subtitle,
      };

      test('$key with a subtitle names the game with it', () {
        final presentation = present(key, withSubtitle('Seafarers'));

        expect(presentation.title, title('Catan: Seafarers'));
        expect(presentation.target, target);
      });

      test('$key with a null, blank or missing subtitle names the title '
          'alone', () {
        for (final subtitle in <Object?>[null, '', '  ']) {
          expect(
            present(key, withSubtitle(subtitle)).title,
            title('Catan'),
            reason: '$subtitle',
          );
        }
        expect(present(key, payload).title, title('Catan'));
      });

      test('$key puts the subtitle in unchanged', () {
        final presentation = present(key, withSubtitle(' {2nd} <i>ed.</i> '));

        expect(presentation.title, title('Catan:  {2nd} <i>ed.</i> '));
      });

      test('$key with a subtitle that is not a string is a plain row, or '
          "the server's text", () {
        const message = NotificationMessage(
          title: 'Server title',
          body: 'Server body',
        );
        for (final subtitle in <Object?>[
          4,
          true,
          ['a'],
          {'a': 1},
        ]) {
          expect(
            present(key, withSubtitle(subtitle)),
            plain,
            reason: '$subtitle',
          );
          final worded = present(
            key,
            withSubtitle(subtitle),
            message: message,
          );
          expect(worded.title, 'Server title', reason: '$subtitle');
          expect(worded.quote, 'Server body', reason: '$subtitle');
        }
      });
    }
  });

  group('lineup notifications', () {
    const added = <String, Object?>{
      'eventId': 'e1',
      'eventTitle': 'Friday Night Games',
      'nominatedGameTitle': 'Catan',
      'nominatedGameSubtitle': null,
    };

    test('GameAddedToEvent names the game and the event, and opens the '
        'lineup', () {
      final presentation = present('GameAddedToEvent', added);

      expect(
        presentation.title,
        'Catan was added to the lineup for Friday Night Games',
      );
      expect(presentation.detail, isNull);
      expect(presentation.icon, Icons.playlist_add_outlined);
      expect(presentation.target, const EventTarget('e1', tab: 'lineup'));
    });

    test('GameAddedToEvent with a subtitle shows it after the title', () {
      final presentation = present('GameAddedToEvent', {
        ...added,
        'nominatedGameSubtitle': 'Seafarers',
      });

      expect(
        presentation.title,
        'Catan: Seafarers was added to the lineup for '
        'Friday Night Games',
      );
    });

    test('GameAddedToEvent with no subtitle key shows the title alone', () {
      final payload = {...added}..remove('nominatedGameSubtitle');
      final blank = {...added, 'nominatedGameSubtitle': '  '};

      expect(present('GameAddedToEvent', payload).title, contains('Catan was'));
      expect(present('GameAddedToEvent', blank).title, contains('Catan was'));
    });

    test('GameAddedToEvent puts the subtitle in unchanged', () {
      final presentation = present('GameAddedToEvent', {
        ...added,
        'nominatedGameSubtitle': ' {2nd} <i>ed.</i> ',
      });

      expect(presentation.title, contains('Catan:  {2nd} <i>ed.</i> '));
    });

    test('GameAddedToEvent with a subtitle that is not a string is a plain '
        'row', () {
      for (final value in <Object?>[
        3,
        true,
        ['a'],
        {'a': 1},
      ]) {
        expect(
          present('GameAddedToEvent', {
            ...added,
            'nominatedGameSubtitle': value,
          }),
          plain,
          reason: '$value',
        );
      }
    });

    test('GameAddedToEvent missing a required field is a plain row', () {
      for (final key in ['eventId', 'eventTitle', 'nominatedGameTitle']) {
        for (final value in <Object?>[null, '', '  ', 4]) {
          expect(
            present('GameAddedToEvent', {...added, key: value}),
            plain,
            reason: '$key $value',
          );
        }
        final absent = {...added}..remove(key);
        expect(present('GameAddedToEvent', absent), plain, reason: key);
      }
      expect(present('GameAddedToEvent', const {}), plain);
    });

    const removed = <String, Object?>{
      'eventId': 'e1',
      'eventTitle': 'Friday Night Games',
      'lineupGameId': 'l1',
      'occurrenceId': null,
      'gameTitle': 'Catan',
      'gameSubtitle': null,
      'reason': 'SupplierLeft',
    };

    test('GameRemovedFromEvent on the event itself opens its lineup', () {
      final presentation = present('GameRemovedFromEvent', removed);

      expect(
        presentation.title,
        'Catan left the lineup for Friday Night Games',
      );
      expect(presentation.icon, Icons.playlist_remove_outlined);
      expect(presentation.target, const EventTarget('e1', tab: 'lineup'));
    });

    test('GameRemovedFromEvent on one date opens that date', () {
      final presentation = present('GameRemovedFromEvent', {
        ...removed,
        'occurrenceId': 'o1',
      });

      expect(
        presentation.target,
        const EventTarget('e1', tab: 'lineup', date: 'o1'),
      );
    });

    test('GameRemovedFromEvent with no or a blank occurrenceId opens the '
        'event lineup', () {
      final absent = {...removed}..remove('occurrenceId');

      expect(
        present('GameRemovedFromEvent', absent).target,
        const EventTarget('e1', tab: 'lineup'),
      );
      expect(
        present('GameRemovedFromEvent', {
          ...removed,
          'occurrenceId': ' ',
        }).target,
        const EventTarget('e1', tab: 'lineup'),
      );
    });

    test('GameRemovedFromEvent with an occurrenceId that is not a string is '
        'a plain row', () {
      expect(
        present('GameRemovedFromEvent', {...removed, 'occurrenceId': 7}),
        plain,
      );
    });

    test('GameRemovedFromEvent with a subtitle shows it after the title', () {
      final presentation = present('GameRemovedFromEvent', {
        ...removed,
        'gameSubtitle': 'Seafarers',
      });

      expect(
        presentation.title,
        'Catan: Seafarers left the lineup for Friday Night Games',
      );
      expect(
        present('GameRemovedFromEvent', {...removed, 'gameSubtitle': 4}),
        plain,
      );
    });

    test('TakenOut says it was taken out, and never the host', () {
      final presentation = present('GameRemovedFromEvent', {
        ...removed,
        'reason': 'TakenOut',
      });

      expect(
        presentation.title,
        'Catan was taken out of the lineup for Friday Night Games',
      );
      expect(presentation.detail, isNull);
      expect(presentation.target, const EventTarget('e1', tab: 'lineup'));
      for (final text in [presentation.title, presentation.detail ?? '']) {
        expect(text.toLowerCase(), isNot(contains('host')));
      }
    });

    test('SupplierLeft says whoever was bringing it left the event', () {
      final presentation = present('GameRemovedFromEvent', removed);

      expect(presentation.detail, 'Whoever was bringing it left the event');
    });

    test('NobodyBringing says nobody is bringing it now', () {
      final presentation = present('GameRemovedFromEvent', {
        ...removed,
        'reason': 'NobodyBringing',
      });

      expect(presentation.detail, 'Nobody is bringing it now');
    });

    test('RemovedFromCollection says it left their collection', () {
      final presentation = present('GameRemovedFromEvent', {
        ...removed,
        'reason': 'RemovedFromCollection',
      });

      expect(
        presentation.detail,
        'Whoever was bringing it removed it from their collection',
      );
    });

    test(
      'an unknown reason has generic wording and still opens the lineup',
      () {
        final presentation = present('GameRemovedFromEvent', {
          ...removed,
          'reason': 'DateRemoved',
        });

        expect(
          presentation.title,
          'Catan left the lineup for Friday Night Games',
        );
        expect(presentation.detail, isNull);
        expect(presentation.target, const EventTarget('e1', tab: 'lineup'));
      },
    );

    test('each reason, and an unknown one, is worded differently', () {
      final seen = {
        for (final reason in [
          'TakenOut',
          'SupplierLeft',
          'NobodyBringing',
          'RemovedFromCollection',
          'DateRemoved',
        ])
          present('GameRemovedFromEvent', {...removed, 'reason': reason}),
      };

      expect(seen, hasLength(5));
    });

    test('GameRemovedFromEvent missing a required field is a plain row', () {
      for (final key in ['eventId', 'eventTitle', 'gameTitle', 'reason']) {
        for (final value in <Object?>[null, '', '  ', 4]) {
          expect(
            present('GameRemovedFromEvent', {...removed, key: value}),
            plain,
            reason: '$key $value',
          );
        }
        final absent = {...removed}..remove(key);
        expect(present('GameRemovedFromEvent', absent), plain, reason: key);
      }
      expect(present('GameRemovedFromEvent', const {}), plain);
    });
  });

  group('import and game share notifications (#1158, #1146)', () {
    const names = <String, Object?>{
      'gameId': 'g1',
      'gameTitle': 'Catan',
      'thumbnail': 'https://example.org/catan.png',
    };
    const imported = <String, Object?>{
      ...names,
      'jobId': 'j1',
      'batchId': 'b1',
    };
    const watched = <String, Object?>{
      ...names,
      'baseGameId': 'base',
      'baseGameTitle': 'Carcassonne',
    };
    const shared = <String, Object?>{
      'gameId': 'g1',
      'gameTitle': 'Catan',
      'shareId': 's1',
      'sharerName': 'Ana',
    };
    const failure = <String, Object?>{
      'jobId': 'j1',
      'batchId': 'b1',
      'jobType': 'Import',
      'errorCode': 'upstream_unavailable',
      'error': 'BoardGameGeek did not answer.',
      'externalId': '13',
      'gatewayId': 'gw1',
      'origin': 'Search',
    };

    /// What each of the worded types is: its payload, the fields its title
    /// or target needs, and the row a full payload gives.
    final rows = {
      'GameImported': (
        payload: imported,
        needed: ['gameId', 'gameTitle'],
        row: const NotificationPresentation(
          icon: Icons.download_done_outlined,
          title: 'Catan was imported',
          target: GameTarget('g1'),
        ),
      ),
      'ExpansionImported': (
        payload: imported,
        needed: ['gameId', 'gameTitle'],
        row: const NotificationPresentation(
          icon: Icons.extension_outlined,
          title: 'The expansion Catan was imported',
          target: GameTarget('g1'),
        ),
      ),
      'WatchedExpansionImported': (
        payload: watched,
        needed: ['gameId', 'gameTitle', 'baseGameTitle'],
        row: const NotificationPresentation(
          icon: Icons.new_releases_outlined,
          title: 'Carcassonne has a new expansion: Catan',
          target: GameTarget('g1'),
        ),
      ),
      'GameShareReceived': (
        payload: shared,
        needed: ['gameId', 'gameTitle', 'sharerName'],
        row: const NotificationPresentation(
          icon: Icons.share_outlined,
          title: 'Ana shared Catan with you',
          target: GameTarget('g1'),
        ),
      ),
    };

    for (final MapEntry(key: type, value: (:payload, :needed, :row))
        in rows.entries) {
      group(type, () {
        test('words its title, icon and target, with no detail or quote', () {
          expect(present(type, payload), row);
        });

        test('a field it needs that is missing, null, blank or not a string '
            'is a plain row', () {
          for (final key in needed) {
            expect(
              present(type, {...payload}..remove(key)),
              plain,
              reason: 'no $key',
            );
            for (final value in <Object?>[null, '', '  ', 4]) {
              expect(
                present(type, {...payload, key: value}),
                plain,
                reason: '$key: $value',
              );
            }
          }
          expect(present(type, const {}), plain);
        });

        test("with the server's text, a payload it can't read shows it", () {
          final presentation = present(
            type,
            const {},
            message: serverMessage,
            target: const ServerGameTarget('g2'),
          );

          expect(presentation.title, serverMessage.title);
          expect(presentation.quote, serverMessage.body);
          expect(presentation.target, const GameTarget('g2'));
        });

        test("keeps its own wording and target over the server's", () {
          expect(
            present(
              type,
              payload,
              message: serverMessage,
              target: const ServerGameTarget('g2'),
            ),
            present(type, payload),
          );
          expect(present(type, payload).target, const GameTarget('g1'));
        });

        test('puts the names in as they came', () {
          // Every field needed but the id is a name.
          final literal = {
            for (final key in needed)
              if (key != 'gameId') key: ' <b>{$key}</b> ',
          };
          final presentation = present(type, {...payload, ...literal});

          for (final name in literal.values) {
            expect(presentation.title, contains(name));
          }
        });
      });
    }

    test('a watched expansion opens the expansion, never its base game', () {
      final presentation = present('WatchedExpansionImported', watched);

      expect(presentation.target, const GameTarget('g1'));
      // Not needed: the target and title don't read it.
      expect(
        present('WatchedExpansionImported', {...watched}..remove('baseGameId')),
        present('WatchedExpansionImported', watched),
      );
    });

    group('ImportFailed', () {
      test('says an import failed, opens nothing and quotes the error as '
          'an error', () {
        expect(
          present('ImportFailed', failure),
          const NotificationPresentation(
            icon: Icons.error_outline,
            title: 'An import failed',
            quote: 'BoardGameGeek did not answer.',
            quoteIsError: true,
          ),
        );
      });

      test('quotes the error as it came', () {
        const error = '  Verbindung verweigert:\n\t<b>{x}</b>  ';
        final presentation = present('ImportFailed', {
          ...failure,
          'error': error,
        });

        expect(presentation.quote, error);
        expect(presentation.quoteIsError, isTrue);
        expect(presentation.title, 'An import failed');
      });

      test('with no readable error has the title and no quote', () {
        final bare = present('ImportFailed', {...failure}..remove('error'));
        expect(bare.title, 'An import failed');
        expect(bare.icon, Icons.error_outline);
        expect(bare.quote, isNull);
        expect(bare.target, isNull);

        for (final value in <Object?>[null, '', '  ', 4]) {
          final presentation = present('ImportFailed', {
            ...failure,
            'error': value,
          });

          expect(presentation.title, 'An import failed', reason: '$value');
          expect(presentation.quote, isNull, reason: '$value');
          expect(presentation.target, isNull, reason: '$value');
          expect(presentation, isNot(plain), reason: '$value');
        }
        expect(present('ImportFailed', const {}).title, 'An import failed');
      });

      test("keeps its own wording over the server's text and target", () {
        expect(
          present(
            'ImportFailed',
            failure,
            message: serverMessage,
            target: const ServerGameTarget('g2'),
          ),
          present('ImportFailed', failure),
        );
        expect(
          present(
            'ImportFailed',
            const {},
            message: serverMessage,
            target: const ServerGameTarget('g2'),
          ).title,
          'An import failed',
        );
      });
    });

    // It stays unworded until it has somewhere to be approved (#1146); the
    // server's own text and target for it are tested with the rest of them.
    test('GameShareAwaitingApproval is a plain row', () {
      expect(
        present('GameShareAwaitingApproval', {...household, ...shared}),
        plain,
      );
    });
  });

  group('a plain row', () {
    test('unknown type is a plain row', () {
      final presentation = present('SomethingNew', {'anything': 1});

      expect(presentation.target, isNull);
      expect(presentation.title, l10n.notificationUnknownTitle);
      expect(presentation.icon, Icons.notifications_none);
      expect(presentation.detail, isNull);
      expect(presentation.quote, isNull);
    });

    test('MailTestResult is a plain row', () {
      final presentation = present('MailTestResult', {
        'outcome': 'sent',
        'code': null,
        'message': 'The test email was sent.',
      });

      expect(presentation, plain);
    });

    test('household payload missing householdId is a plain row', () {
      final payload = {
        'householdName': 'The Smiths',
        'inviteId': 'i1',
        'inviterName': 'Ana',
      };

      expect(
        () => present('HouseholdInviteReceived', payload),
        returnsNormally,
      );
      expect(present('HouseholdInviteReceived', payload), plain);
    });

    test('householdName that is not a string is a plain row', () {
      final payload = {
        'householdId': 'h1',
        'householdName': 42,
        'memberUserId': 'u2',
        'memberName': 'Bo',
        'inviteId': 'i1',
      };

      expect(
        () => present('HouseholdInviteAccepted', payload),
        returnsNormally,
      );
      expect(present('HouseholdInviteAccepted', payload), plain);
    });

    test('a householdId that is not a string is a plain row', () {
      for (final type in [
        'HouseholdInviteReceived',
        'HouseholdInviteAwaitingApproval',
        'HouseholdInviteAccepted',
        'HouseholdInviteDeclined',
        'HouseholdOwnershipTransferred',
      ]) {
        expect(
          present(type, {
            'householdId': 7,
            'householdName': 'The Smiths',
            'inviterName': 'Ana',
            'memberName': 'Bo',
            'inviteeName': 'Bo',
            'previousOwnerName': 'Ana',
          }),
          plain,
          reason: type,
        );
      }
    });

    test('an empty payload is a plain row for every household type', () {
      for (final type in [
        'HouseholdInviteReceived',
        'HouseholdInviteAwaitingApproval',
        'HouseholdInviteAccepted',
        'HouseholdInviteDeclined',
        'HouseholdOwnershipTransferred',
      ]) {
        expect(present(type, const {}), plain, reason: type);
      }
    });
  });

  // Read only where the app can't word the notification: a type with no
  // presenter, or a payload its presenter can't read.
  group("the server's text and target (#1159)", () {
    const created = {'eventId': 'e1', 'eventTitle': 'Friday Night Games'};

    test('a type the app has no wording for shows them, under the plain '
        'icon', () {
      expect(
        present(
          'SomethingNew',
          const {},
          message: serverMessage,
          target: const ServerGameTarget('g1'),
        ),
        const NotificationPresentation(
          icon: Icons.notifications_none,
          title: 'Something new happened',
          quote: 'More about it.',
          target: GameTarget('g1'),
        ),
      );
    });

    test('a message with no body has no quote', () {
      final presentation = present(
        'SomethingNew',
        const {},
        message: const NotificationMessage(title: 'Something new happened'),
        target: const ServerGameTarget('g1'),
      );

      expect(presentation.title, 'Something new happened');
      expect(presentation.quote, isNull);
      expect(presentation.target, const GameTarget('g1'));
    });

    test('a message with no target opens nothing', () {
      final presentation = present(
        'SomethingNew',
        const {},
        message: serverMessage,
      );

      expect(presentation.title, serverMessage.title);
      expect(presentation.quote, serverMessage.body);
      expect(presentation.target, isNull);
    });

    test('a target with no message opens, under the plain title', () {
      expect(
        present(
          'SomethingNew',
          const {},
          target: const ServerGameTarget('g1'),
        ),
        NotificationPresentation(
          icon: Icons.notifications_none,
          title: l10n.notificationUnknownTitle,
          target: const GameTarget('g1'),
        ),
      );
    });

    test('a target the app has nowhere to open for opens nothing, and the '
        'text stays', () {
      expect(
        present(
          'SomethingNew',
          const {},
          message: serverMessage,
          target: const ServerReceivedInviteTarget(
            'i1',
            eventId: 'e1',
            householdId: 'h1',
          ),
        ),
        const NotificationPresentation(
          icon: Icons.notifications_none,
          title: 'Something new happened',
          quote: 'More about it.',
        ),
      );
    });

    test('with neither, it is the plain row', () {
      expect(present('SomethingNew', const {}), plain);
    });

    test('a type the app words keeps its own wording, icon and target', () {
      final worded = present('EventCreated', created);
      expect(worded.target, const EventTarget('e1'));

      expect(
        present(
          'EventCreated',
          created,
          message: serverMessage,
          target: const ServerGameTarget('g1'),
        ),
        worded,
      );
    });

    test('a type the app words that opens nothing still opens nothing', () {
      final worded = present('EventDeleted', created);
      expect(worded.title, isNot(l10n.notificationUnknownTitle));

      final presentation = present(
        'EventDeleted',
        created,
        message: serverMessage,
        target: const ServerEventTarget('e1'),
      );

      expect(presentation.target, isNull);
      expect(presentation, worded);
    });

    test("a payload the type's presenter can't read shows them", () {
      final presentation = present(
        'EventCreated',
        const {},
        message: serverMessage,
        target: const ServerEventTarget('e1'),
      );

      expect(presentation.title, serverMessage.title);
      expect(presentation.quote, serverMessage.body);
      expect(presentation.target, const EventTarget('e1'));
      expect(presentation.icon, Icons.notifications_none);
    });

    test('the text goes in as it came: no trimming, no markup', () {
      final presentation = present(
        'SomethingNew',
        const {},
        message: const NotificationMessage(
          title: ' <b>{x}</b> ',
          body: 'a\nb',
        ),
      );

      expect(presentation.title, ' <b>{x}</b> ');
      expect(presentation.quote, 'a\nb');
    });

    // It stays unworded until it has somewhere to be approved (#1146).
    test('GameShareAwaitingApproval opens the household', () {
      final presentation = present(
        'GameShareAwaitingApproval',
        {...household, 'gameId': 'g1', 'gameTitle': 'Catan'},
        message: serverMessage,
        target: const ServerHouseholdTarget('h1'),
      );

      expect(presentation.title, serverMessage.title);
      expect(presentation.target, const HouseholdTarget('h1'));
    });
  });

  group('targets', () {
    test('compare by value', () {
      expect(const HouseholdTarget('h1'), const HouseholdTarget('h1'));
      expect(const HouseholdTarget('h1'), isNot(const HouseholdTarget('h2')));
      expect(
        const HouseholdInvitesTarget('h1', awaitingApproval: true),
        isNot(const HouseholdInvitesTarget('h1', awaitingApproval: false)),
      );
      expect(
        const DeclinedInviteTarget('h1'),
        isNot(const HouseholdTarget('h1')),
      );
      expect(const InviteInboxTarget(), const InviteInboxTarget());
      expect(const GameTarget('g1'), const GameTarget('g1'));
      expect(const GameTarget('g1'), isNot(const GameTarget('g2')));
      expect(const GameTarget('g1'), isNot(const HouseholdTarget('g1')));
      expect(const DataGatewayTarget('g1'), const DataGatewayTarget('g1'));
      expect(
        const DataGatewayTarget('g1'),
        isNot(const DataGatewayTarget('g2')),
      );
      expect(
        const DataGatewayTarget('g1'),
        isNot(const HouseholdTarget('g1')),
      );
      expect(const EventTarget('e1'), const EventTarget('e1'));
      expect(
        const EventTarget('e1', tab: 'lineup', date: 'o1'),
        const EventTarget('e1', tab: 'lineup', date: 'o1'),
      );
      expect(const EventTarget('e1'), isNot(const EventTarget('e2')));
      expect(
        const EventTarget('e1'),
        isNot(const EventTarget('e1', tab: 'lineup')),
      );
      expect(
        const EventTarget('e1', tab: 'lineup', date: 'o1'),
        isNot(const EventTarget('e1', tab: 'lineup', date: 'o2')),
      );
    });
  });
}
