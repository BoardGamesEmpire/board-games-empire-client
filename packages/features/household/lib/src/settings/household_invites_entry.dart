import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/bloc/awaiting_approval_count_cubit.dart';
import 'package:household/src/bloc/household_member_actions_bloc.dart';
import 'package:household/src/bloc/household_member_actions_state.dart';
import 'package:household/src/permissions/household_actions.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';

/// The way to the household's invites, with how many await approval
/// (#455, #489).
class HouseholdInvitesEntry extends StatelessWidget {
  const HouseholdInvitesEntry({
    required this.householdId,
    required this.invites,
    required this.onOpen,
    required this.hasMemberActionsBloc,
    required this.tileKey,
    super.key,
  });

  final String householdId;
  final HouseholdInviteRemoteDataSource invites;
  final void Function(BuildContext context, String householdId) onOpen;

  /// Whether a [HouseholdMemberActionsBloc] is provided above.
  final bool hasMemberActionsBloc;

  /// The key on the entry's tile: the screen it is drawn on names it.
  final Key tileKey;

  @override
  Widget build(BuildContext context) {
    final entry = BlocBuilder<AwaitingApprovalCountCubit, int?>(
      builder: (context, count) {
        final l10n = HouseholdLocalizations.of(context);
        // Read again on the way back from the invites, or from any
        // route above this screen: approving there changes the count.
        return ReadAgainWhenUncovered(
          onUncovered: () =>
              unawaited(context.read<AwaitingApprovalCountCubit>().load()),
          child: BgeRowFocusRing(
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
          ),
        );
      },
    );

    return BlocProvider<AwaitingApprovalCountCubit>(
      create: (_) {
        final cubit = AwaitingApprovalCountCubit(
          householdId: householdId,
          remote: invites,
        );
        unawaited(cubit.load());
        return cubit;
      },
      child: !hasMemberActionsBloc
          ? entry
          // Removing a member revokes the invites they sent, those awaiting
          // approval among them (backend#747), and the dialogs that start
          // it never cover this screen. So every removal's outcome reads
          // the count again. Only a request's end emits one.
          : BlocListener<
              HouseholdMemberActionsBloc,
              HouseholdMemberActionsState
            >(
              listenWhen: (_, current) =>
                  current.outcome?.action == HouseholdMemberAction.remove,
              listener: (context, _) =>
                  unawaited(context.read<AwaitingApprovalCountCubit>().load()),
              child: entry,
            ),
    );
  }
}
