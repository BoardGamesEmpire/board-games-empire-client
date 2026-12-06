import 'dart:ui';

import 'package:events/events.dart';
import 'package:events/l10n/events_localizations.dart';
import 'package:events/src/detail/event_invite_message.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invites/invites.dart' show InviteAnswerResult;
import 'package:models/domain.dart' show EventRole;
import 'package:network_interface/network_interface.dart';

import '../support/fake_event_invite_server.dart';

const _unexpected = 'Something went wrong on the server. Try again later.';
const _offline = "Couldn't reach the server. Try again.";
const _alreadySettled = 'That invite was already answered or ended.';

/// What the event screen says of an invite's send, revoke or withdraw
/// (#1119), end by end.
void main() {
  final l10n = lookupEventsLocalizations(const Locale('en'));

  String said(
    EventInviteWrite write,
    InviteAnswerResult result, {
    Object? error,
    String? name = 'Cy',
    EventRole? lostRole,
    bool rowGone = false,
  }) => eventInviteMessage(
    l10n,
    EventInviteOutcome(
      write: write,
      result: result,
      name: name,
      error: error,
      lostRole: lostRole,
      rowGone: rowGone,
    ),
  );

  String refused(
    EventInviteWrite write,
    int status, {
    String? code,
    String? state,
  }) => said(
    write,
    InviteAnswerResult.refused,
    error: inviteRefused(status, code: code, state: state),
  );

  group('done', () {
    test('a send names the person', () {
      expect(
        said(EventInviteWrite.send, InviteAnswerResult.done),
        'Invite sent to Cy.',
      );
    });

    test('a nameless pick falls mid-sentence', () {
      // The invite page answers with the words that stand in for a name.
      expect(
        said(
          EventInviteWrite.send,
          InviteAnswerResult.done,
          name: 'this person',
        ),
        'Invite sent to this person.',
      );
    });

    test('a send with no name at all says this person', () {
      expect(
        said(EventInviteWrite.send, InviteAnswerResult.done, name: null),
        'Invite sent to this person.',
      );
    });

    test('a revoke and a withdraw say which', () {
      expect(
        said(EventInviteWrite.revoke, InviteAnswerResult.done),
        'Invite revoked.',
      );
      expect(
        said(EventInviteWrite.withdraw, InviteAnswerResult.done),
        'Invite withdrawn.',
      );
    });
  });

  group('a send refused', () {
    test('402 is the daily limit', () {
      expect(
        refused(
          EventInviteWrite.send,
          402,
          code: InviteRefusedException.quotaExceeded,
        ),
        "You've reached today's limit on event invites. Try again tomorrow.",
      );
    });

    test('403 MEMBER_INVITES_OFF says the host turned it off', () {
      expect(
        refused(
          EventInviteWrite.send,
          403,
          code: InviteRefusedException.memberInvitesOff,
        ),
        'The host has turned off invites from members.',
      );
    });

    test('any other 403 says they cannot be invited', () {
      expect(
        refused(EventInviteWrite.send, 403),
        "You can't invite them to this event.",
      );
    });

    test('404 is the event or the person', () {
      expect(
        refused(EventInviteWrite.send, 404),
        'This event or person is no longer available.',
      );
    });

    test('409 is already coming or already invited', () {
      expect(
        refused(EventInviteWrite.send, 409),
        "They're already coming, or already invited.",
      );
    });

    group('by the screen, before it went out', () {
      // Nothing went out, so there is no error to word it from.
      test('names the role the viewer may no longer offer, not the '
          'person', () {
        // They may still invite the same person with another role.
        expect(
          said(
            EventInviteWrite.send,
            InviteAnswerResult.refused,
            lostRole: EventRole.coHost,
          ),
          'You can no longer invite someone to be a co-host. Nothing was '
          'sent.',
        );
      });

      test('each role an invite offers reads mid-sentence, with its '
          'article', () {
        const phrases = {
          EventRole.participant: 'a participant',
          EventRole.guest: 'a guest',
          EventRole.spectator: 'a spectator',
          EventRole.coHost: 'a co-host',
          EventRole.organizer: 'an organizer',
          EventRole.moderator: 'a moderator',
        };
        for (final MapEntry(key: role, value: phrase) in phrases.entries) {
          expect(
            said(
              EventInviteWrite.send,
              InviteAnswerResult.refused,
              lostRole: role,
            ),
            'You can no longer invite someone to be $phrase. Nothing was '
            'sent.',
            reason: role.name,
          );
        }
      });

      test('says they may no longer invite at all where no role is left', () {
        expect(
          said(EventInviteWrite.send, InviteAnswerResult.refused),
          'You can no longer invite people to this event. Nothing was sent.',
        );
      });

      test('never the words for a refusal the server sent', () {
        for (final role in [null, EventRole.participant]) {
          expect(
            said(
              EventInviteWrite.send,
              InviteAnswerResult.refused,
              lostRole: role,
            ),
            isNot("You can't invite them to this event."),
          );
        }
      });
    });

    test('a status with no words of its own is unexpected', () {
      expect(refused(EventInviteWrite.send, 400), _unexpected);
      expect(refused(EventInviteWrite.send, 410), _unexpected);
    });
  });

  group('a revoke or a withdraw refused', () {
    for (final write in [EventInviteWrite.revoke, EventInviteWrite.withdraw]) {
      test('${write.name}: 409 and 410 say it was already answered or '
          'ended', () {
        expect(
          refused(
            write,
            409,
            code: InviteRefusedException.inviteNotOutstanding,
          ),
          _alreadySettled,
        );
        expect(refused(write, 410), _alreadySettled);
      });

      test('${write.name}: a 409 whose state is Expired says it expired', () {
        expect(
          refused(
            write,
            409,
            code: InviteRefusedException.inviteNotOutstanding,
            state: 'Expired',
          ),
          'That invite has expired.',
        );
        // Any other state, or none, stays the general line.
        expect(
          refused(
            write,
            409,
            code: InviteRefusedException.inviteNotOutstanding,
            state: 'Revoked',
          ),
          _alreadySettled,
        );
      });

      test('${write.name}: 404 says the invite is gone', () {
        expect(refused(write, 404), 'That invite no longer exists.');
      });

      test('${write.name}: never the words for a send', () {
        expect(refused(write, 402), _unexpected);
      });
    }

    test('a revoke 403 says the viewer may no longer revoke', () {
      expect(
        refused(EventInviteWrite.revoke, 403),
        "You can't revoke this invite any more.",
      );
    });

    test('a withdraw 403 has no cause the screen can name', () {
      expect(refused(EventInviteWrite.withdraw, 403), _unexpected);
    });

    for (final write in [EventInviteWrite.revoke, EventInviteWrite.withdraw]) {
      test('${write.name}: one the screen dropped says the viewer can no '
          'longer see the invites, and that nothing was sent', () {
        expect(
          said(write, InviteAnswerResult.refused),
          "You can no longer see this event's invites. Nothing was sent.",
        );
      });

      test('${write.name}: one dropped because its row alone went says the '
          'invite is no longer on the list, and that nothing was sent', () {
        expect(
          said(write, InviteAnswerResult.refused, rowGone: true),
          'That invite is no longer on the list. Nothing was sent.',
        );
      });
    }
  });

  group('failed', () {
    for (final write in EventInviteWrite.values) {
      test('${write.name}: no answer says the server was out of reach', () {
        expect(
          said(write, InviteAnswerResult.failed, error: inviteOffline()),
          _offline,
        );
      });

      test('${write.name}: a session the server refused is not a '
          'connection', () {
        expect(
          said(
            write,
            InviteAnswerResult.failed,
            error: const InviteTransientException(
              'signed out',
              statusCode: 401,
            ),
          ),
          _unexpected,
        );
      });

      test('${write.name}: anything else is unexpected', () {
        expect(
          said(
            write,
            InviteAnswerResult.failed,
            error: StateError('unreadable'),
          ),
          _unexpected,
        );
        expect(said(write, InviteAnswerResult.failed), _unexpected);
      });
    }
  });
}
