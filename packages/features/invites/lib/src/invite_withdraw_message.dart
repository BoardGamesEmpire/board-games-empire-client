import 'package:invites/l10n/invites_localizations.dart';
import 'package:network_interface/network_interface.dart';

/// What to tell the user when withdrawing an invite they sent failed with
/// [error] (#487, #511).
///
/// Worded from the status. A 409 is the server's answer to an invite no
/// longer outstanding: coded `INVITE_NOT_OUTSTANDING`, with the invite's
/// status in its `state`. An expired one says so, as the inbox's answers do;
/// any other is already settled, and a 410 is read the same way. A 404
/// means the server has no invite of the
/// user's with that id. A withdraw's 403 goes only to the invitee or to a
/// caller not signed in as themself, and its 400 and 402 to no one, so the
/// sent list never meets them. The body's own `message` is never shown:
/// the server translates it, and it may not be in the app's language.
String inviteWithdrawMessage(InvitesLocalizations l10n, Object error) =>
    switch (error) {
      // The server answered and refused the session (#484), so "couldn't
      // reach the server" would be false.
      InviteTransientException(statusCode: 401) => l10n.inviteErrorUnexpected,
      InviteTransientException() => l10n.inviteErrorOffline,
      InviteRefusedException(
        statusCode: 409,
        code: 'INVITE_NOT_OUTSTANDING',
        state: 'Expired',
      ) =>
        l10n.inviteErrorExpired,
      InviteRefusedException(statusCode: 409 || 410) =>
        l10n.inviteErrorAlreadySettled,
      InviteRefusedException(statusCode: 404) => l10n.inviteErrorGone,
      _ => l10n.inviteErrorUnexpected,
    };
