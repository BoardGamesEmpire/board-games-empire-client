import 'package:flutter_test/flutter_test.dart';
import 'package:invites/invites.dart';
import 'package:models/domain.dart';

import 'support/fake_party_invite_remote.dart';

void main() {
  group('canWithdrawSentInvite', () {
    PartyInvite unknown(HouseholdInviteStatus status) => partyInvite(
      'i',
      status: status,
      context: const UnknownInviteContext(type: 'Campaign'),
    );

    final kinds = <String, PartyInvite Function(HouseholdInviteStatus)>{
      'household': (status) => householdInvite('i', status: status),
      'event': (status) => eventInvite('i', status: status),
      'unknown': unknown,
    };

    test('an outstanding invite of any kind may be withdrawn', () {
      for (final MapEntry(key: kind, value: row) in kinds.entries) {
        for (final status in [
          HouseholdInviteStatus.pending,
          HouseholdInviteStatus.awaitingApproval,
        ]) {
          expect(
            canWithdrawSentInvite(row(status)),
            isTrue,
            reason: '$kind $status',
          );
        }
      }
    });

    test('a settled or expired invite may not', () {
      for (final MapEntry(key: kind, value: row) in kinds.entries) {
        for (final status in [
          HouseholdInviteStatus.expired,
          HouseholdInviteStatus.accepted,
          HouseholdInviteStatus.declined,
          HouseholdInviteStatus.withdrawn,
          HouseholdInviteStatus.revoked,
          HouseholdInviteStatus.unknown,
        ]) {
          expect(
            canWithdrawSentInvite(row(status)),
            isFalse,
            reason: '$kind $status',
          );
        }
      }
    });
  });
}
