import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/bloc/household_detail_state.dart';
import 'package:household/src/bloc/leave_household_bloc.dart';
import 'package:household/src/bloc/leave_household_event.dart';
import 'package:household/src/bloc/leave_household_state.dart';
import 'package:household/src/members/leave_message.dart';
import 'package:household/src/permissions/household_actions.dart';
import 'package:household/src/settings/household_danger_row.dart';
import 'package:household/src/settings/household_exit_outcome.dart';
import 'package:household/src/settings/household_settings_screen.dart';
import 'package:household/src/widgets/household_action_widgets.dart';

/// The Leave row (#479), a [HouseholdDangerRow], with the banner saying why
/// the last request to leave did not go through directly above it. The exit
/// once one did is [HouseholdExitOutcome]'s. [HouseholdSettingsScreen]'s
/// class doc says who is offered it and when it is disabled.
///
/// Its states, first match wins, as [HouseholdDangerRow] orders them:
///
/// - **Busy**, from the moment a request goes until the screen has gone,
///   named as leaving. The left phase counts, so the row does not go back to
///   Leave on the way out.
/// - **The last owner**, with others in the household or alone: disabled,
///   with the reason as its second line. Alone, the reason points to Delete,
///   the next row (#477), when [deleteShown] says the screen shows it.
/// - **Offline**: disabled, with the online-only reason (#49).
/// - **[unavailable]**: disabled while a delete is on its way, so the two
///   don't race, and while a Leave or a Delete sent from a settings screen
///   the person went Back from is (#477).
/// - Otherwise a press asks, then sends.
///
/// A co-owner who goes, while the request is on its way or with the refresh
/// a refusal starts, can leave the person the last owner once it has
/// answered, and so the row disabled under its failure: focus then moves to
/// the banner's Dismiss, as [HouseholdDangerRow] says.
class HouseholdLeaveRow extends StatelessWidget {
  const HouseholdLeaveRow({
    required this.state,
    required this.lastHeading,
    this.unavailable = false,
    this.deleteShown = false,
    super.key,
  });

  /// The household as the page draws it. It is the held one once a leave is
  /// accepted.
  final HouseholdDetailReady state;

  /// The last heading above the row, where the failure banner's Dismiss
  /// hands focus while the row can't take it (#742): the Danger zone's, on
  /// the settings screen (#1272).
  final FocusNode lastHeading;

  /// Whether the Danger zone's other row is on its way, which leaves this
  /// one disabled.
  final bool unavailable;

  /// Whether the Danger zone shows the Delete row, which the reason given to
  /// the household's only member then points to.
  final bool deleteShown;

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<LeaveHouseholdBloc, LeaveHouseholdState>(
      builder: (context, leave) {
        final l10n = HouseholdLocalizations.of(context);
        final bloc = context.read<LeaveHouseholdBloc>();
        return HouseholdDangerRow(
          tileKey: HouseholdSettingsScreen.leaveKey,
          failureKey: HouseholdSettingsScreen.leaveFailureKey,
          icon: Icons.logout,
          label: leave.requested ? l10n.householdLeaving : l10n.householdLeave,
          busy: leave.requested,
          reason: switch (householdLeaveBlock(
            viewerRole: state.role,
            currentUserId: state.currentUserId,
            members: state.members,
          )) {
            HouseholdLeaveBlock.lastOwner => l10n.householdLeaveLastOwner,
            HouseholdLeaveBlock.onlyMember =>
              deleteShown
                  ? l10n.householdLeaveOnlyMemberDelete
                  : l10n.householdLeaveOnlyMember,
            null => null,
          },
          unavailable: unavailable,
          failure: leave.failure,
          describeFailure: leaveFailureMessage,
          failureShowing: () => bloc.state.failure != null,
          onDismiss: () => bloc.add(const LeaveHouseholdFailureDismissed()),
          onPress: (context) => _confirmLeave(context, bloc),
          lastHeading: lastHeading,
        );
      },
    );
  }

  Future<void> _confirmLeave(
    BuildContext context,
    LeaveHouseholdBloc bloc,
  ) async {
    // Read before the dialog opens: the page can change under it.
    final l10n = HouseholdLocalizations.of(context);
    final household = state.household;
    final confirmed = await confirmHouseholdAction(
      context,
      title: l10n.householdLeaveConfirmTitle(household.name),
      body: l10n.householdLeaveConfirmBody,
      confirmLabel: l10n.householdLeaveConfirm,
      confirmKey: HouseholdSettingsScreen.leaveConfirmKey,
      destructive: true,
    );
    if (!confirmed || bloc.isClosed) return;
    bloc.add(LeaveHouseholdRequested(household.id));
  }
}
