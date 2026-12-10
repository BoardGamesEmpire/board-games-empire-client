import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show KeyRepeatEvent, LogicalKeyboardKey;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/bloc/household_detail_state.dart';
import 'package:household/src/bloc/household_member_actions_state.dart';
import 'package:household/src/bloc/leave_household_bloc.dart';
import 'package:household/src/bloc/leave_household_event.dart';
import 'package:household/src/bloc/leave_household_state.dart';
import 'package:household/src/members/leave_message.dart';
import 'package:household/src/members/send_member_request.dart';
import 'package:household/src/permissions/household_actions.dart';
import 'package:household/src/settings/household_leave_outcome.dart';
import 'package:household/src/settings/household_settings_screen.dart';
import 'package:household/src/widgets/household_action_widgets.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// The Leave row (#479), with the banner saying why the last request to
/// leave did not go through directly above it. The exit once one did is
/// [HouseholdLeaveOutcome]'s. [HouseholdSettingsScreen]'s class doc says who
/// is offered it and when it is disabled.
///
/// Its states, first match wins:
///
/// - **Busy**, from the moment a request goes until the screen has gone:
///   enabled and inert, so it keeps focus (#607), with a spinner, and named
///   as leaving. Whatever the roster or the connection does meanwhile, since
///   a row busy with its own press keeps its focus, and the answer is what
///   settles the row. The left phase counts, so the row does not go back to
///   Leave on the way out.
/// - **The last owner**, with others in the household or alone: disabled,
///   with the reason as its second line. Coming back online would not lift
///   it, so it comes before offline, and the row has no online-only note.
/// - **Offline**: disabled, with the online-only reason (#49).
/// - Otherwise a press asks, then sends.
///
/// Every state is the one [ListTile], with a focus node the row owns, under
/// one semantics node the row builds. So a request going and answering, the
/// roster changing and the connection coming and going keep the row's
/// element, its focus node and its semantics node, as STYLE_GUIDE's
/// online-only controls require. Only the reason line, the online-only note
/// and the spinner come and go.
///
/// The node is built here rather than by [BgeInertButton], whose node says
/// it can take focus in every state: over a disabled tile it would offer a
/// focus action the tile can't take. Otherwise it is built as that one is:
/// not enabled and with no tap action while inert, still focusable while
/// busy, and with the tile's own semantics left out, so its label carries
/// the second line itself.
///
/// ## Where focus goes when the row turns disabled
///
/// A disabled tile can't hold focus, so a [BgeFocusPark] round the row holds
/// its place: the row reads as focused and not enabled, and has the focus
/// again once it is enabled, if the user is still there (#741, #742). That is
/// for the connection, and for a co-owner who goes.
///
/// A failure can leave the row disabled too, since busy outranks the rest
/// only until the answer. If the connection drops while the request is on
/// its way, the row is idle and offline once the failure lands. If the
/// co-owner who let the person leave goes, while the request is on its way
/// or with the refresh a refusal starts, the person is the last owner once
/// it has answered. So while a failure shows, focus moves to its banner's
/// Dismiss instead (#479).
///
/// Decided before the frame that disables the row, while it still has focus,
/// and done after that frame, as the roster's hand-off is, and after the
/// park has taken the focus. Not if the user has moved focus meanwhile.
///
/// The Dismiss goes with its banner, and focus with it. Pressed with focus on
/// it, it hands focus to the row after the frame that takes the banner away,
/// or, while the row can't take it, to the last heading above the row
/// (#742). Not if the user has moved focus meanwhile. Pressed with focus
/// elsewhere, as a touch or a screen reader's tap does, it leaves focus where
/// it is.
class HouseholdLeaveRow extends StatefulWidget {
  const HouseholdLeaveRow({
    required this.state,
    required this.lastHeading,
    super.key,
  });

  /// The household as the page draws it. It is the held one once a leave is
  /// accepted.
  final HouseholdDetailReady state;

  /// The last heading above the row, where the failure banner's Dismiss
  /// hands focus while the row can't take it (#742): the Danger zone's, on
  /// the settings screen (#1272).
  final FocusNode lastHeading;

  @override
  State<HouseholdLeaveRow> createState() => _HouseholdLeaveRowState();
}

class _HouseholdLeaveRowState extends State<HouseholdLeaveRow> {
  /// On the row's tile in every state, so focus stays put from one to the
  /// next until the tile is disabled, and comes back to it after.
  final FocusNode _row = FocusNode(
    debugLabel: 'household leave row',
    onKeyEvent: _ignoreActivationRepeat,
  );

  static final Set<LogicalKeyboardKey> _activationKeys = {
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.space,
  };

  /// A held Enter or Space presses the row once, as [BgeInertButton] has it:
  /// the repeats still arriving as the confirmation opens would open it
  /// again.
  static KeyEventResult _ignoreActivationRepeat(FocusNode _, KeyEvent event) =>
      event is KeyRepeatEvent && _activationKeys.contains(event.logicalKey)
      ? KeyEventResult.handled
      : KeyEventResult.ignored;

  /// The failure banner's Dismiss.
  final FocusNode _dismiss = FocusNode(debugLabel: 'household leave dismiss');

  /// Whether the row was disabled when last built. Null before the first
  /// build.
  bool? _wasDisabled;

  @override
  void dispose() {
    _row.dispose();
    _dismiss.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<LeaveHouseholdBloc, LeaveHouseholdState>(
      builder: (context, leave) {
        final failure = leave.failure;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (failure != null) ...[
              HouseholdLeaveFailureBanner(
                failure: failure,
                dismissFocus: _dismiss,
                onDismiss: () => _dismissFailure(context),
              ),
              const BgeGap.xs(),
            ],
            _tile(context, leave),
          ],
        );
      },
    );
  }

  /// Dismisses the failure banner. With focus on its Dismiss, hands focus on
  /// after the frame that takes the banner away, as the class doc says. A
  /// press with focus elsewhere, such as a touch or a screen reader's, leaves
  /// focus where it is.
  void _dismissFailure(BuildContext context) {
    final leave = context.read<LeaveHouseholdBloc>();
    if (_dismiss.hasPrimaryFocus) {
      handFocusOnAfterFrame(
        this.context,
        untouched: _dismiss,
        // A new failure can land before the frame, and the banner then
        // stays, with the Dismiss and its focus.
        to: () => leave.state.failure != null
            ? null
            : _row.canRequestFocus
            ? _row
            : widget.lastHeading,
      );
    }
    leave.add(const LeaveHouseholdFailureDismissed());
  }

  /// When the row turns disabled with focus on it, hands focus on while a
  /// failure shows, as the class doc says. Called as the row is built, while
  /// it still has focus.
  void _onShape({required bool disabled}) {
    final wasDisabled = _wasDisabled;
    _wasDisabled = disabled;
    if (!disabled || wasDisabled != false || !_row.hasFocus) return;

    final focused = FocusManager.instance.primaryFocus;
    handFocusOnAfterFrame(
      context,
      untouched: focused,
      to: () => context.read<LeaveHouseholdBloc>().state.failure == null
          ? null
          : _dismiss,
    );
  }

  Widget _tile(BuildContext context, LeaveHouseholdState leave) {
    final l10n = HouseholdLocalizations.of(context);
    final theme = Theme.of(context);
    final state = widget.state;
    // Plain colours: a disabled tile resolves them to its own disabled one.
    final error = theme.colorScheme.error;
    // In the class doc's order: busy, then the last owner, then offline.
    final busy = leave.phase != LeavePhase.idle;
    final reason = busy
        ? null
        : switch (householdLeaveBlock(
            viewerRole: state.role,
            currentUserId: state.currentUserId,
            members: state.members,
          )) {
            HouseholdLeaveBlock.lastOwner => l10n.householdLeaveLastOwner,
            HouseholdLeaveBlock.onlyMember => l10n.householdLeaveOnlyMember,
            null => null,
          };
    final offline =
        !busy && reason == null && BgeConnectivityScope.offlineOf(context);
    final disabled = reason != null || offline;
    final inert = busy || disabled;
    _onShape(disabled: disabled);

    final label = busy ? l10n.householdLeaving : l10n.householdLeave;
    void press() {
      if (!inert) unawaited(_confirmLeave(context));
    }

    // The merge makes the one node, so that the park's flag is on it.
    return MergeSemantics(
      child: BgeFocusPark(
        child: ListenableBuilder(
          listenable: _row,
          builder: (context, tile) => Semantics(
            // In every state: on the web a node that loses its role loses its
            // element, and the browser's focus with it.
            button: true,
            enabled: !inert,
            // Only while the tile can take focus. While the park holds its
            // place, the park says it has focus.
            focused: disabled ? null : _row.hasPrimaryFocus,
            // The tile's own semantics are left out, so the label carries its
            // second line, as a merged tile would read it.
            label: [
              label,
              ?reason,
              if (offline) ?BgeConnectivityScope.onlineOnlyReasonOf(context),
            ].join('\n'),
            onTap: inert ? null : press,
            // As `Focus` has it: withheld on iOS (flutter/flutter#150030).
            onFocus: disabled || defaultTargetPlatform == TargetPlatform.iOS
                ? null
                : _row.requestFocus,
            excludeSemantics: true,
            child: tile,
          ),
          child: BgeRowFocusRing(
            outsideSides: true,
            focusNode: _row,
            builder: (context, row) => ListTile(
              key: HouseholdSettingsScreen.leaveKey,
              focusNode: row.focusNode,
              onFocusChange: row.onFocusChange,
              focusColor: row.focusColor,
              contentPadding: EdgeInsets.zero,
              enabled: !disabled,
              iconColor: error,
              textColor: error,
              leading: const Icon(Icons.logout),
              // A last owner's row has no online-only note, and nor does a busy
              // one: neither changes when the connection does.
              title: busy || reason != null
                  ? Text(label)
                  : BgeOnlineOnlyLabel(label),
              // In the online-only reason's style, `bodySmall` in
              // `onSurfaceVariant`, so the two reason lines match and this one
              // stays legible on the disabled row.
              subtitle: reason == null
                  ? null
                  : Text(
                      reason,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
              trailing: busy ? const HouseholdBusyIconSpinner() : null,
              onTap: row.onTap(press),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _confirmLeave(BuildContext context) async {
    // Read before the dialog opens: the page can change under it.
    final bloc = context.read<LeaveHouseholdBloc>();
    final l10n = HouseholdLocalizations.of(context);
    final household = widget.state.household;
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

/// Why the last request to leave did not go through (#479), directly above
/// the Leave row until dismissed or replaced. A live region, as every
/// [BgeInlineBanner] is.
class HouseholdLeaveFailureBanner extends StatelessWidget {
  const HouseholdLeaveFailureBanner({
    required this.failure,
    required this.dismissFocus,
    required this.onDismiss,
    super.key,
  });

  /// Gone, refused or failed.
  final MemberRequestOutcome failure;

  /// For the Dismiss button, which takes focus when the failure leaves the
  /// row disabled.
  final FocusNode dismissFocus;

  /// What the Dismiss button does: it hands focus on, as the row's doc says
  /// (#742).
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);

    return BgeInlineBanner(
      key: HouseholdSettingsScreen.leaveFailureKey,
      // A warning when the server answered no, and an error when nobody can
      // say.
      tone: failure.result == HouseholdMemberActionResult.failed
          ? BgeBannerTone.error
          : BgeBannerTone.warning,
      message: leaveFailureMessage(l10n, failure),
      action: TextButton(
        focusNode: dismissFocus,
        onPressed: onDismiss,
        child: Text(l10n.householdMemberDismiss),
      ),
    );
  }
}
