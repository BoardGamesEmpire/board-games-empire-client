import 'package:invites/l10n/invites_localizations.dart';
import 'package:models/domain.dart';

/// What [context] is to, as an invite's row and its outcome name it (#511):
/// the household's name or the event's title, or the kind when the row
/// names neither. The inbox and the sent list both title their rows by it.
String inviteContextName(InvitesLocalizations l10n, InviteContext context) =>
    switch (context) {
      HouseholdInviteContext(:final householdName) =>
        householdName ?? l10n.inviteInboxUnknownHousehold,
      EventInviteContext(:final eventTitle) =>
        eventTitle ?? l10n.inviteInboxEventRowTitle,
      UnknownInviteContext() => l10n.inviteInboxUnknownRowTitle,
    };
