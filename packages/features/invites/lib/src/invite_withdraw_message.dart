import 'package:invites/l10n/invites_localizations.dart';
import 'package:network_interface/network_interface.dart';

/// What to tell the user when withdrawing an invite they sent failed with
/// [error] (#487, #511).
///
/// Worded from the status. A 409 is the server's answer to an invite no
/// longer outstanding, already answered, withdrawn, revoked or expired; a
/// 410 is read the same way. A 404 means the server has no invite of the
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
      InviteRefusedException(statusCode: 409 || 410) =>
        l10n.inviteErrorAlreadySettled,
      InviteRefusedException(statusCode: 404) => l10n.inviteErrorGone,
      _ => l10n.inviteErrorUnexpected,
    };
