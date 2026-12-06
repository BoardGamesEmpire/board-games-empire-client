import 'package:flutter/material.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/permissions/household_actions.dart';
import 'package:household/src/widgets/household_invite_awaiting_badge.dart';
import 'package:household/src/widgets/household_role_label.dart';
import 'package:invites/invites.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// One invite on a household's invite list (#455): who it is for, the role
/// it offers, who sent it and when it expires, or how it ended (#475), and
/// the actions the viewer may take on it.
///
/// Presentation only. The caller decides which [actions] to offer and
/// handles a press, confirming first where it asks to.
class HouseholdInviteTile extends StatelessWidget {
  const HouseholdInviteTile({
    required this.invite,
    required this.actions,
    required this.busy,
    required this.onAction,
    super.key,
  });

  /// Per-action button key: `household_invite_tile.<action>_<id>`.
  static Key actionKey(HouseholdInviteRowAction action, String inviteId) =>
      Key('household_invite_tile.${action.name}_$inviteId');

  final HouseholdInvite invite;

  /// The actions to offer, from [householdInviteRowActions].
  final Set<HouseholdInviteRowAction> actions;

  /// An action on this invite is running. Its buttons are disabled meanwhile
  /// rather than hidden, so the row does not jump.
  final bool busy;

  final void Function(HouseholdInviteRowAction action) onAction;

  /// What the revoke action is called on [invite]: refusing an invite that
  /// awaits approval reads as turning it down.
  static String revokeLabel(
    HouseholdLocalizations l10n,
    HouseholdInvite invite,
  ) => invite.status == HouseholdInviteStatus.awaitingApproval
      ? l10n.householdInviteTurnDown
      : l10n.householdInviteRevoke;

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final theme = Theme.of(context);
    final tokens = BgeTokens.of(context);
    final role = invite.role;
    final awaiting = invite.status == HouseholdInviteStatus.awaitingApproval;
    // A settled invite, such as a declined one (#475), says how it ended
    // in place of an expiry, as on the sent invites.
    final invitesL10n = InvitesLocalizations.of(context);
    final statusLine =
        inviteExpiryLine(
          invitesL10n,
          status: invite.status,
          expiresAt: invite.expiresAt,
        ) ??
        inviteSettledLabel(invitesL10n, invite.status);
    final offline = BgeConnectivityScope.offlineOf(context);

    return BgeOutlinedRow(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            title: Text(invite.inviteeLabel ?? l10n.householdInviteToAccount),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (role != null) Text(householdRoleLabel(l10n, role)),
                if (awaiting) const HouseholdInviteAwaitingBadge(),
                Text(l10n.householdInviteFrom(invite.inviter.label)),
                if (statusLine != null) Text(statusLine),
              ],
            ),
            trailing: busy ? const InviteBusyIndicator() : null,
          ),
          if (actions.isNotEmpty)
            Padding(
              padding: EdgeInsetsDirectional.only(
                start: tokens.spaceMd,
                end: tokens.spaceMd,
                bottom: tokens.spaceSm,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: tokens.spaceXs,
                children: [
                  Wrap(
                    spacing: tokens.spaceSm,
                    runSpacing: tokens.spaceSm,
                    children: [
                      // Each is a direct write, so each waits for a
                      // connection (#49). Each carries the reason; the row
                      // shows it once.
                      //
                      // Approve first: on a row awaiting approval it is the
                      // answer most likely wanted.
                      //
                      // Keyed, since they come and go: unkeyed, the place of
                      // one that has gone would be the next one's, and a
                      // second press would do that (#741).
                      if (actions.contains(HouseholdInviteRowAction.approve))
                        BgeOnlineOnly(
                          key: const ValueKey(HouseholdInviteRowAction.approve),
                          enabled: !busy,
                          showNote: false,
                          child: FilledButton.tonal(
                            key: actionKey(
                              HouseholdInviteRowAction.approve,
                              invite.id,
                            ),
                            onPressed: busy || offline
                                ? null
                                : () => onAction(
                                    HouseholdInviteRowAction.approve,
                                  ),
                            child: Text(l10n.householdInviteApprove),
                          ),
                        ),
                      if (actions.contains(HouseholdInviteRowAction.revoke))
                        BgeOnlineOnly(
                          key: const ValueKey(HouseholdInviteRowAction.revoke),
                          enabled: !busy,
                          showNote: false,
                          child: TextButton(
                            key: actionKey(
                              HouseholdInviteRowAction.revoke,
                              invite.id,
                            ),
                            style: TextButton.styleFrom(
                              foregroundColor: theme.colorScheme.error,
                            ),
                            onPressed: busy || offline
                                ? null
                                : () =>
                                      onAction(HouseholdInviteRowAction.revoke),
                            child: Text(revokeLabel(l10n, invite)),
                          ),
                        ),
                      if (actions.contains(HouseholdInviteRowAction.withdraw))
                        BgeOnlineOnly(
                          key: const ValueKey(
                            HouseholdInviteRowAction.withdraw,
                          ),
                          enabled: !busy,
                          showNote: false,
                          child: OutlinedButton(
                            key: actionKey(
                              HouseholdInviteRowAction.withdraw,
                              invite.id,
                            ),
                            onPressed: busy || offline
                                ? null
                                : () => onAction(
                                    HouseholdInviteRowAction.withdraw,
                                  ),
                            child: Text(l10n.householdInviteWithdraw),
                          ),
                        ),
                    ],
                  ),
                  // Only offline: online it would still take the Column's gap.
                  if (offline) const BgeOnlineOnlyNote(),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
