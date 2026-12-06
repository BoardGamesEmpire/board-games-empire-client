import 'package:flutter_test/flutter_test.dart';
import 'package:invites/invites.dart';
import 'package:models/domain.dart';

import '../support/fake_party_invite_remote.dart';

void main() {
  test('open and expired asks for no status, and every other filter for its '
      'own', () {
    expect(SentInviteFilter.openAndExpired.status, isNull);
    for (final f in SentInviteFilter.values.where(
      (f) => f != SentInviteFilter.openAndExpired,
    )) {
      expect(f.status!.name, f.name);
    }
  });

  test('open and expired admits pending, awaiting and expired rows only, of '
      'either kind', () {
    const admitted = {
      HouseholdInviteStatus.pending,
      HouseholdInviteStatus.awaitingApproval,
      HouseholdInviteStatus.expired,
    };
    for (final status in HouseholdInviteStatus.values) {
      for (final row in [
        householdInvite('i', status: status),
        eventInvite('i', status: status),
      ]) {
        expect(
          SentInviteFilter.openAndExpired.admits(row),
          admitted.contains(status),
          reason: '$status, ${row.context.runtimeType}',
        );
      }
    }
  });

  test('a status filter admits only its status', () {
    expect(
      SentInviteFilter.pending.admits(
        eventInvite('i', status: HouseholdInviteStatus.withdrawn),
      ),
      isFalse,
    );
    expect(
      SentInviteFilter.withdrawn.admits(
        eventInvite('i', status: HouseholdInviteStatus.withdrawn),
      ),
      isTrue,
    );
  });
}
