import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invites/invites.dart';
import 'package:network_interface/network_interface.dart';

import 'support/fake_party_invite_remote.dart';

void main() {
  final l10n = lookupInvitesLocalizations(const Locale('en'));

  String message(Object error) => inviteWithdrawMessage(l10n, error);

  const settled = 'This invite was already settled. The list is up to date.';
  const gone = 'This invite no longer exists.';
  const unexpected = 'Something went wrong on the server. Try again later.';

  group('inviteWithdrawMessage', () {
    test('a 409 or a 410 says it was already settled', () {
      expect(message(refused(409)), settled);
      expect(message(refused(409, code: 'INVITE_NOT_OUTSTANDING')), settled);
      expect(
        message(
          refused(409, code: 'INVITE_NOT_OUTSTANDING', state: 'Accepted'),
        ),
        settled,
      );
      expect(message(refused(410)), settled);
    });

    test('a 409 coded not outstanding with an Expired state says it '
        'expired', () {
      expect(
        message(
          refused(409, code: 'INVITE_NOT_OUTSTANDING', state: 'Expired'),
        ),
        'This invite has expired.',
      );
    });

    test('an uncoded 409 with an Expired state is still settled: the state '
        'is read only beside the code', () {
      expect(message(refused(409, state: 'Expired')), settled);
    });

    test('a 404 says it is gone', () {
      expect(message(refused(404)), gone);
    });

    test('any other refusal is unexpected: this list never meets it', () {
      for (final status in [400, 402, 403]) {
        expect(message(refused(status)), unexpected, reason: '$status');
      }
    });

    test('a transient failure asks to try again', () {
      expect(message(offline()), "Couldn't reach the server. Try again.");
    });

    test('a 401 is unexpected, not unreachable: the server answered', () {
      expect(
        message(const InviteTransientException('refused', statusCode: 401)),
        unexpected,
      );
    });

    test('a permanent failure, or any other error, is unexpected', () {
      expect(message(const InvitePermanentException('p')), unexpected);
      expect(message(StateError('boom')), unexpected);
    });
  });
}
