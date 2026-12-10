import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/bloc/delete_household_bloc.dart';
import 'package:household/src/bloc/delete_household_event.dart';
import 'package:household/src/bloc/delete_household_state.dart';
import 'package:household/src/bloc/household_detail_state.dart';
import 'package:household/src/members/delete_message.dart';
import 'package:household/src/settings/household_danger_row.dart';
import 'package:household/src/settings/household_exit_outcome.dart';
import 'package:household/src/settings/household_settings_screen.dart';
import 'package:household/src/widgets/household_action_widgets.dart';

/// The Delete row (#477), a [HouseholdDangerRow] after Leave in the Danger
/// zone, with the banner saying why the last request to delete did not go
/// through directly above it. The exit once one did, and the "Deleted
/// ‹name›" snack bar with its Undo (#413), are [HouseholdExitOutcome]'s and
/// the screen's. [HouseholdSettingsScreen]'s class doc says who is offered
/// it and when it is disabled.
///
/// Its states, first match wins, as [HouseholdDangerRow] orders them:
///
/// - **Busy**, from the moment a request goes until the screen has gone,
///   named as deleting. The deleted phase counts, so the row does not go back
///   to Delete on the way out.
/// - **Offline**: disabled, with the online-only reason (#49).
/// - **[unavailable]**: disabled, while a leave is on its way, so the two
///   don't race, and so is a Leave or a Delete sent from a settings screen
///   the person went Back from (#477). Also while the screen keeps the row
///   for its banner after the role table has stopped offering it.
/// - Otherwise a press asks, with Cancel as the safe default, then sends.
class HouseholdDeleteRow extends StatelessWidget {
  const HouseholdDeleteRow({
    required this.state,
    required this.lastHeading,
    this.unavailable = false,
    super.key,
  });

  /// The household as the page draws it. It is the held one once a delete is
  /// accepted.
  final HouseholdDetailReady state;

  /// The last heading above the row, where the failure banner's Dismiss
  /// hands focus while the row can't take it, or once it has gone with its
  /// banner (#742): the Danger zone's.
  final FocusNode lastHeading;

  /// Whether something other than the connection leaves the row disabled:
  /// see the class doc.
  final bool unavailable;

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<DeleteHouseholdBloc, DeleteHouseholdState>(
      builder: (context, delete) {
        final l10n = HouseholdLocalizations.of(context);
        final bloc = context.read<DeleteHouseholdBloc>();
        return HouseholdDangerRow(
          tileKey: HouseholdSettingsScreen.deleteKey,
          failureKey: HouseholdSettingsScreen.deleteFailureKey,
          icon: Icons.delete_outline,
          label: delete.requested
              ? l10n.householdDeleting
              : l10n.householdDelete,
          busy: delete.requested,
          unavailable: unavailable,
          failure: delete.failure,
          describeFailure: deleteFailureMessage,
          failureShowing: () => bloc.state.failure != null,
          onDismiss: () => bloc.add(const DeleteHouseholdFailureDismissed()),
          onPress: (context) => _confirmDelete(context, bloc),
          lastHeading: lastHeading,
        );
      },
    );
  }

  Future<void> _confirmDelete(
    BuildContext context,
    DeleteHouseholdBloc bloc,
  ) async {
    // Read before the dialog opens: the page can change under it.
    final l10n = HouseholdLocalizations.of(context);
    final household = state.household;
    final userId = state.currentUserId;
    final confirmed = await confirmHouseholdAction(
      context,
      title: l10n.householdDeleteConfirmTitle(household.name),
      body: l10n.householdDeleteConfirmBody,
      confirmLabel: l10n.householdDeleteConfirm,
      confirmKey: HouseholdSettingsScreen.deleteConfirmKey,
      destructive: true,
      cancelFirst: true,
    );
    // An owner is always known by id: the role table offers Delete only to
    // a viewer whose own row says owner.
    if (!confirmed || bloc.isClosed || userId == null) return;
    bloc.add(DeleteHouseholdRequested(household.id, userId));
  }
}
