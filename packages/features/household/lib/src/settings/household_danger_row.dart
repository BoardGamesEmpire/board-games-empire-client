import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show KeyRepeatEvent, LogicalKeyboardKey;
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/bloc/household_member_actions_state.dart';
import 'package:household/src/members/send_member_request.dart';
import 'package:household/src/widgets/household_action_widgets.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// A row of the household settings screen's Danger zone (#1272): Leave
/// (#479) or Delete (#477), each a destructive tile in the error colour, with
/// the banner saying why its last request did not go through directly above
/// it. The rows say what they ask and send; this is what they share.
///
/// Its states, first match wins:
///
/// - **Busy**, from the moment a request goes until the screen has gone:
///   enabled and inert, so it keeps focus (#607), with a spinner, and named
///   by [label] as what it is doing. Whatever the roster or the connection
///   does meanwhile, since a row busy with its own press keeps its focus, and
///   the answer is what settles the row.
/// - **A [reason]**: disabled, with the reason as its second line. Coming
///   back online would not lift it, so it comes before offline, and the row
///   has no online-only note.
/// - **Offline**: disabled, with the online-only reason (#49).
/// - **[unavailable]**: disabled, with no line of its own, as another of the
///   Danger zone's rows on its way leaves it (STYLE_GUIDE §5).
/// - Otherwise a press runs [onPress], which asks, then sends.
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
/// for the connection, and for whatever else disables it.
///
/// A failure can leave the row disabled too, since busy outranks the rest
/// only until the answer: the connection drops while the request is on its
/// way, or the refresh a refusal starts changes the roster. So while a
/// failure shows, focus moves to its banner's Dismiss instead (#479).
///
/// Decided before the frame that disables the row, while it still has focus,
/// and done after that frame, as the roster's hand-off is, and after the
/// park has taken the focus. Not if the user has moved focus meanwhile.
///
/// The Dismiss goes with its banner, and focus with it. Pressed with focus on
/// it, it hands focus to the row after the frame that takes the banner away,
/// or, while the row can't take it or has gone with its banner, to
/// [lastHeading], the last heading above the row (#742). Not if the user has
/// moved focus meanwhile. Pressed with focus elsewhere, as a touch or a
/// screen reader's tap does, it leaves focus where it is.
class HouseholdDangerRow extends StatefulWidget {
  const HouseholdDangerRow({
    required this.tileKey,
    required this.failureKey,
    required this.icon,
    required this.label,
    required this.busy,
    required this.failure,
    required this.describeFailure,
    required this.failureShowing,
    required this.onDismiss,
    required this.onPress,
    required this.lastHeading,
    this.reason,
    this.unavailable = false,
    super.key,
  });

  /// Key on the row's tile.
  final Key tileKey;

  /// Key on the failure banner.
  final Key failureKey;

  /// The tile's leading icon.
  final IconData icon;

  /// What the row does, or, while [busy], what it is doing.
  final String label;

  /// A request is on its way, or the answer has been accepted and the screen
  /// is going.
  final bool busy;

  /// Why the row is disabled, shown as its second line, or null.
  final String? reason;

  /// Disabled for something no line of its own explains. Ignored while
  /// [busy].
  final bool unavailable;

  /// How the last request failed, until dismissed or replaced.
  final MemberRequestOutcome? failure;

  /// The words of the banner for [failure].
  final String Function(
    HouseholdLocalizations l10n,
    MemberRequestOutcome failure,
  )
  describeFailure;

  /// Whether a failure shows now: asked after a frame, when the row's
  /// [failure] may be out of date.
  final bool Function() failureShowing;

  /// Dismisses the failure.
  final VoidCallback onDismiss;

  /// Asks, then sends: called with the row's context.
  final Future<void> Function(BuildContext context) onPress;

  /// The last heading above the row, where the failure banner's Dismiss
  /// hands focus while the row can't take it (#742): the Danger zone's, on
  /// the settings screen (#1272).
  final FocusNode lastHeading;

  @override
  State<HouseholdDangerRow> createState() => _HouseholdDangerRowState();
}

class _HouseholdDangerRowState extends State<HouseholdDangerRow> {
  /// On the row's tile in every state, so focus stays put from one to the
  /// next until the tile is disabled, and comes back to it after.
  late final FocusNode _row = FocusNode(
    debugLabel: 'household danger row ${widget.tileKey}',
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
  late final FocusNode _dismiss = FocusNode(
    debugLabel: 'household danger row dismiss ${widget.tileKey}',
  );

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
    final failure = widget.failure;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (failure != null) ...[
          _DangerFailureBanner(
            bannerKey: widget.failureKey,
            message: widget.describeFailure(
              HouseholdLocalizations.of(context),
              failure,
            ),
            answered: failure.result != HouseholdMemberActionResult.failed,
            dismissFocus: _dismiss,
            onDismiss: _dismissFailure,
          ),
          const BgeGap.xs(),
        ],
        _tile(context),
      ],
    );
  }

  /// Dismisses the failure banner. With focus on its Dismiss, hands focus on
  /// after the frame that takes the banner away, as the class doc says. A
  /// press with focus elsewhere, such as a touch or a screen reader's, leaves
  /// focus where it is.
  void _dismissFailure() {
    if (_dismiss.hasPrimaryFocus) {
      // Read now: the row may go with its banner, and this state with it.
      final heading = widget.lastHeading;
      final failureShowing = widget.failureShowing;
      handFocusOnAfterFrame(
        // The heading's, which outlives a row that goes with its banner.
        heading.context ?? context,
        untouched: _dismiss,
        // A new failure can land before the frame, and the banner then
        // stays, with the Dismiss and its focus.
        to: () => failureShowing()
            ? null
            : mounted && _row.canRequestFocus
            ? _row
            : heading,
      );
    }
    widget.onDismiss();
  }

  /// When the row turns disabled with focus on it, hands focus on while a
  /// failure shows, as the class doc says. Called as the row is built, while
  /// it still has focus.
  void _onShape({required bool disabled}) {
    final wasDisabled = _wasDisabled;
    _wasDisabled = disabled;
    if (!disabled || wasDisabled != false || !_row.hasFocus) return;

    final focused = FocusManager.instance.primaryFocus;
    final failureShowing = widget.failureShowing;
    handFocusOnAfterFrame(
      context,
      untouched: focused,
      to: () => failureShowing() ? _dismiss : null,
    );
  }

  Widget _tile(BuildContext context) {
    final theme = Theme.of(context);
    // Plain colours: a disabled tile resolves them to its own disabled one.
    final error = theme.colorScheme.error;
    // In the class doc's order: busy, then the reason, then offline, then
    // anything else that makes it unavailable.
    final busy = widget.busy;
    final reason = busy ? null : widget.reason;
    final offline =
        !busy && reason == null && BgeConnectivityScope.offlineOf(context);
    final disabled = !busy && (reason != null || offline || widget.unavailable);
    final inert = busy || disabled;
    _onShape(disabled: disabled);

    final label = widget.label;
    void press() {
      if (!inert) unawaited(widget.onPress(this.context));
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
              key: widget.tileKey,
              focusNode: row.focusNode,
              onFocusChange: row.onFocusChange,
              focusColor: row.focusColor,
              contentPadding: EdgeInsets.zero,
              enabled: !disabled,
              iconColor: error,
              textColor: error,
              leading: Icon(widget.icon),
              // A row with a reason has no online-only note, and nor does a
              // busy one: neither changes when the connection does.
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
}

/// Why the last request of a Danger zone row did not go through, directly
/// above the row until dismissed or replaced: Leave's (#479) or Delete's
/// (#477). A live region, as every [BgeInlineBanner] is.
class _DangerFailureBanner extends StatelessWidget {
  const _DangerFailureBanner({
    required this.bannerKey,
    required this.message,
    required this.answered,
    required this.dismissFocus,
    required this.onDismiss,
  });

  /// Key on the [BgeInlineBanner] itself.
  final Key bannerKey;

  /// What the banner says.
  final String message;

  /// Whether the server answered no, which is a warning, rather than nobody
  /// being able to say, which is an error.
  final bool answered;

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
      key: bannerKey,
      tone: answered ? BgeBannerTone.warning : BgeBannerTone.error,
      message: message,
      action: TextButton(
        focusNode: dismissFocus,
        onPressed: onDismiss,
        child: Text(l10n.householdMemberDismiss),
      ),
    );
  }
}
