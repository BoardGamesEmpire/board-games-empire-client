import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:network_interface/network_interface.dart';

void main() {
  final l10n = lookupHouseholdLocalizations(const Locale('en'));

  String message(HouseholdMemberActionResult result, Object? error) =>
      deleteFailureMessage(l10n, (result: result, error: error));

  group('deleteFailureMessage', () {
    test('gone says the household was already deleted', () {
      expect(
        message(
          HouseholdMemberActionResult.gone,
          const HouseholdNotFoundException('gone', statusCode: 404),
        ),
        'This household was already deleted.',
      );
    });

    test('refused says only an owner can delete', () {
      expect(
        message(
          HouseholdMemberActionResult.refused,
          const HouseholdRemotePermanentException('no', statusCode: 403),
        ),
        'Only an owner can delete this household.',
      );
    });

    test('failed says to check the connection and try again', () {
      expect(
        message(
          HouseholdMemberActionResult.failed,
          const HouseholdRemoteTransientException('down'),
        ),
        "Couldn't delete the household. Check your connection and try again.",
      );
    });

    test("never shows the server's own message", () {
      const secret = 'Le serveur dit non';
      for (final (result, error) in [
        (
          HouseholdMemberActionResult.gone,
          const HouseholdNotFoundException(secret, statusCode: 404),
        ),
        (
          HouseholdMemberActionResult.refused,
          const HouseholdRemotePermanentException(secret, statusCode: 403),
        ),
        (
          HouseholdMemberActionResult.failed,
          const HouseholdRemoteTransientException(secret),
        ),
      ]) {
        expect(message(result, error), isNot(contains(secret)));
      }
    });
  });
}
