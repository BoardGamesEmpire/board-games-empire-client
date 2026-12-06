import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invites/invites.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

import 'support/fake_party_invite_remote.dart';

const _household = HouseholdInviteContext(householdId: 'hh_9');
const _event = EventInviteContext(eventId: 'e1');
const _unknown = UnknownInviteContext(type: 'Campaign');

void main() {
  final l10n = lookupInvitesLocalizations(const Locale('en'));

  String message(
    InviteAnswer action,
    Object error, {
    InviteContext context = _household,
  }) => inviteAnswerMessage(l10n, action, error, context: context);

  const offlineCopy = "Couldn't reach the server. Try again.";
  const unexpected = 'Something went wrong on the server. Try again later.';
  const contexts = [_household, _event, _unknown];

  group('inviteAnswerMessage', () {
    test('a transient failure asks to try again', () {
      for (final action in InviteAnswer.values) {
        for (final context in contexts) {
          expect(
            message(action, offline(), context: context),
            offlineCopy,
            reason: '${action.name} $context',
          );
        }
      }
    });

    test('a 401 is unexpected, not unreachable: the server answered', () {
      for (final action in InviteAnswer.values) {
        expect(
          message(
            action,
            const InviteTransientException('refused', statusCode: 401),
          ),
          unexpected,
          reason: action.name,
        );
      }
    });

    test('a permanent failure, or any other error, is unexpected', () {
      for (final action in InviteAnswer.values) {
        expect(
          message(action, const InvitePermanentException('p')),
          unexpected,
        );
        expect(message(action, StateError('boom')), unexpected);
      }
    });

    test('a 410 is an expired invite, on either answer', () {
      for (final action in InviteAnswer.values) {
        for (final context in contexts) {
          expect(
            message(action, refused(410), context: context),
            'This invite has expired.',
          );
        }
      }
    });

    test('a 404 says the invite or what it was to is gone, by its kind', () {
      for (final action in InviteAnswer.values) {
        expect(
          message(action, refused(404)),
          'This invite or its household no longer exists.',
        );
        expect(
          message(action, refused(404), context: _event),
          'This invite or its event no longer exists.',
        );
        expect(
          message(action, refused(404), context: _unknown),
          'This invite no longer exists.',
        );
      }
    });

    test('a 402 on the member cap says the household is full', () {
      expect(
        message(
          InviteAnswer.accept,
          refused(
            402,
            quota: const InviteQuota(
              resource: 'household_member_count',
              scope: 'Household',
            ),
          ),
        ),
        'This household has no room for another member.',
      );
    });

    test('any other 402 is unexpected: an answer meets no daily limit', () {
      for (final action in InviteAnswer.values) {
        expect(message(action, refused(402)), unexpected);
        expect(
          message(
            action,
            refused(
              402,
              quota: const InviteQuota(
                resource: 'household_invite_daily_count',
                scope: 'User',
              ),
            ),
          ),
          unexpected,
        );
      }
    });

    test("a 402 on an event invite is unexpected: no household's limit "
        'applies', () {
      expect(
        message(
          InviteAnswer.accept,
          refused(
            402,
            quota: const InviteQuota(
              resource: 'household_member_count',
              scope: 'Household',
            ),
          ),
          context: _event,
        ),
        unexpected,
      );
    });

    test('a 403 is not yours to answer', () {
      for (final action in InviteAnswer.values) {
        for (final context in contexts) {
          expect(
            message(action, refused(403), context: context),
            "This invite isn't yours to answer.",
          );
        }
      }
    });

    test('accept: an uncoded 409 names what refuses it, by its kind', () {
      expect(
        message(InviteAnswer.accept, refused(409)),
        "This invite can't be accepted now. It may already be answered or "
        "still awaiting approval, or you're already a member.",
      );
      expect(
        message(InviteAnswer.accept, refused(409), context: _event),
        "This invite can't be accepted now. It may already be answered, or "
        "you're already attending this event.",
      );
    });

    test('a 409 coded INVITE_NOT_OUTSTANDING says the invite is no longer '
        'open, on either answer, whatever its kind', () {
      for (final action in InviteAnswer.values) {
        for (final context in contexts) {
          expect(
            message(
              action,
              refused(409, code: 'INVITE_NOT_OUTSTANDING', state: 'Expired'),
              context: context,
            ),
            'This invite has expired.',
            reason: '${action.name} $context',
          );
          for (final state in ['Revoked', 'Accepted', 'Withdrawn', null]) {
            expect(
              message(
                action,
                refused(409, code: 'INVITE_NOT_OUTSTANDING', state: state),
                context: context,
              ),
              'This invite was already settled. The list is up to date.',
              reason: '${action.name} $context $state',
            );
          }
        }
      }
    });

    test('decline: 409 is already settled', () {
      for (final context in contexts) {
        expect(
          message(InviteAnswer.decline, refused(409), context: context),
          'This invite was already settled. The list is up to date.',
        );
      }
    });

    test('any other refused status is unexpected', () {
      for (final action in InviteAnswer.values) {
        expect(message(action, refused(400)), unexpected);
        expect(message(action, refused(422), context: _event), unexpected);
      }
    });
  });
}
