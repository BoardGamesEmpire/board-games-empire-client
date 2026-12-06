import 'package:flutter_test/flutter_test.dart';
import 'package:l10n_test_support/l10n_test_support.dart';

/// The #33 key-coverage check for the invites package's ARB files, with
/// the policy every other feature package uses (see l10n_test_support's
/// README): template descriptions and locale declarations are hard
/// failures, unknown keys are hard failures, partial coverage is allowed and
/// reported.
void main() {
  group('invites ARB coverage', () {
    late ArbCoverageReport report;

    setUpAll(() {
      report = analyzeArbDirectory('lib/l10n', templateFileName: 'intl_en.arb');
    });

    test("the template defines the shared rows' key surface (#511)", () {
      // The expiry and status lines are the expiry line's; the busy label
      // is the busy indicator's.
      expect(
        report.templateKeys,
        containsAll(<String>[
          'inviteExpires',
          'inviteExpired',
          'inviteBusy',
          'inviteStatusAccepted',
          'inviteStatusDeclined',
          'inviteStatusWithdrawn',
          'inviteStatusRevoked',
        ]),
      );
    });

    test('the template defines the invite inbox surface (#455, #511)', () {
      expect(
        report.templateKeys,
        containsAll(<String>[
          'inviteInboxTitle',
          'inviteInboxLoading',
          'inviteInboxEmpty',
          'inviteInboxFailed',
          'invitesFailedBody',
          'invitesRetry',
          'invitesMore',
          'inviteInboxUnknownHousehold',
          'inviteInboxEventRowTitle',
          'inviteInboxUnknownRowTitle',
          'inviteFrom',
          'inviteInboxAccept',
          'inviteInboxDecline',
          'inviteInboxDeclineConfirmTitle',
          'inviteInboxDeclineConfirmBody',
          'inviteCancel',
          'inviteInboxJoined',
          'inviteInboxAttending',
          'inviteInboxOpenHousehold',
          'inviteInboxOpenEvent',
          'inviteInboxDeclined',
          'invitesDismiss',
          'inviteInboxSentLink',
          'sentInvitesTitle',
        ]),
      );
    });

    test('the template defines the sent invites surface (#487, #511)', () {
      // With the inbox's shared strings (load more, try again, dismiss) and
      // the expiry and status lines above.
      expect(
        report.templateKeys,
        containsAll(<String>[
          'sentInvitesTitle',
          'sentInvitesLoading',
          'sentInvitesFailed',
          'sentInvitesEmpty',
          'sentInvitesEmptyFiltered',
          'sentInvitesFilterLabel',
          'sentInvitesFilterOpenAndExpired',
          'inviteStatusPending',
          'inviteStatusAwaiting',
          'inviteStatusExpired',
          'sentInviteFor',
          'sentInviteForAccount',
          'sentInviteWithdraw',
          'sentInviteDoneWithdraw',
        ]),
      );
    });

    test('the template names every role an invite offers, by its kind '
        '(#511)', () {
      // Listed one by one: `inviteRoleLabel`'s switches are exhaustive, and
      // these keys are the other half of that pairing.
      expect(
        report.templateKeys,
        containsAll(<String>[
          'inviteRoleHouseholdOwner',
          'inviteRoleHouseholdAdmin',
          'inviteRoleHouseholdMember',
          'inviteRoleHouseholdGuest',
          'inviteRoleEventHost',
          'inviteRoleEventCoHost',
          'inviteRoleEventOrganizer',
          'inviteRoleEventModerator',
          'inviteRoleEventParticipant',
          'inviteRoleEventGuest',
          'inviteRoleEventSpectator',
          'inviteRoleUnknown',
        ]),
      );
    });

    test('the template defines one message per refused answer (#455, '
        '#511)', () {
      expect(
        report.templateKeys,
        containsAll(<String>[
          'inviteErrorOffline',
          'inviteErrorUnexpected',
          'inviteErrorExpired',
          'inviteErrorGone',
          'inviteErrorGoneHousehold',
          'inviteErrorGoneEvent',
          'inviteErrorHouseholdFull',
          'inviteAnswerErrorNotYours',
          'inviteAcceptErrorConflictHousehold',
          'inviteAcceptErrorConflictEvent',
          'inviteErrorAlreadySettled',
        ]),
      );
    });

    test('every template key carries a translator description', () {
      expect(report.keysMissingDescription, isEmpty, reason: report.describe());
    });

    test('no non-template locale carries keys the template lacks', () {
      for (final locale in report.locales) {
        expect(locale.unknownKeys, isEmpty, reason: report.describe());
      }
    });

    test('declared @@locale values agree with their file names', () {
      for (final locale in report.locales) {
        expect(
          locale.declaredLocaleMatchesFileName,
          isTrue,
          reason: '${locale.fileName} declares ${locale.declaredLocale}',
        );
      }
    });

    test('partial coverage is surfaced, not failed (repo policy)', () {
      if (report.hasUntranslated) {
        // The coverage report is the test's output: partial coverage is
        // surfaced, not failed.
        // ignore: avoid_print
        print(report.describe());
      }
    });
  });
}
