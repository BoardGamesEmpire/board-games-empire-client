import 'package:flutter/material.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/widgets/awaiting_approval_count.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';

/// The way to the household's invites, with how many await approval
/// (#455, #489). The count is read as [AwaitingApprovalCount] reads it, and
/// again when a member leaves the roster of the household bloc above,
/// which the settings screen provides.
class HouseholdInvitesEntry extends StatelessWidget {
  const HouseholdInvitesEntry({
    required this.householdId,
    required this.invites,
    required this.onOpen,
    required this.tileKey,
    super.key,
  });

  final String householdId;
  final HouseholdInviteRemoteDataSource invites;
  final void Function(BuildContext context, String householdId) onOpen;

  /// The key on the entry's tile: the screen it is drawn on names it.
  final Key tileKey;

  @override
  Widget build(BuildContext context) {
    return AwaitingApprovalCount(
      householdId: householdId,
      invites: invites,
      afterMemberLeaves: true,
      builder: (context, count) {
        final l10n = HouseholdLocalizations.of(context);
        return BgeRowFocusRing(
          outsideSides: true,
          builder: (context, row) => ListTile(
            key: tileKey,
            focusNode: row.focusNode,
            onFocusChange: row.onFocusChange,
            focusColor: row.focusColor,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.mail_outline),
            title: Text(l10n.householdDetailInvites),
            subtitle: count == null || count == 0
                ? null
                : Text(l10n.householdDetailInvitesAwaiting(count)),
            trailing: const Icon(Icons.chevron_right),
            onTap: row.onTap(() => onOpen(context, householdId)),
          ),
        );
      },
    );
  }
}
