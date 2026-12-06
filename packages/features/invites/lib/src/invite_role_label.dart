import 'package:invites/l10n/invites_localizations.dart';
import 'package:models/domain.dart';

/// The words for the role an invite into [context] offers, named with its
/// kind ("Household member", "Event participant"), since a list of invites
/// may hold both kinds (#511). Null where the row names no role, and for an
/// invite of a kind this app doesn't know.
///
/// An unknown role gets its own words rather than a shrug: the wire adapter
/// throws on a malformed role, so it can only mean a role name this server
/// defined and this client doesn't know.
String? inviteRoleLabel(
  InvitesLocalizations l10n,
  InviteContext context,
) => switch (context) {
  HouseholdInviteContext(:final role?) => switch (role) {
    HouseholdRole.householdOwner => l10n.inviteRoleHouseholdOwner,
    HouseholdRole.householdAdmin => l10n.inviteRoleHouseholdAdmin,
    HouseholdRole.householdMember => l10n.inviteRoleHouseholdMember,
    HouseholdRole.householdGuest => l10n.inviteRoleHouseholdGuest,
    HouseholdRole.unknown => l10n.inviteRoleUnknown,
  },
  EventInviteContext(:final role?) => switch (role) {
    EventRole.host => l10n.inviteRoleEventHost,
    EventRole.coHost => l10n.inviteRoleEventCoHost,
    EventRole.organizer => l10n.inviteRoleEventOrganizer,
    EventRole.moderator => l10n.inviteRoleEventModerator,
    EventRole.participant => l10n.inviteRoleEventParticipant,
    EventRole.guest => l10n.inviteRoleEventGuest,
    EventRole.spectator => l10n.inviteRoleEventSpectator,
    EventRole.unknown => l10n.inviteRoleUnknown,
  },
  HouseholdInviteContext() ||
  EventInviteContext() ||
  UnknownInviteContext() => null,
};
