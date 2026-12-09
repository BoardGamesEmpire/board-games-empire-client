import 'package:flutter/material.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/widgets/household_reach_copy.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';

/// A choice of reach on the household forms (#123): who can see the
/// household, or who can open its game pool. One radio tile per rung, each
/// with a line under its name that says what it means, as the edit form's
/// invite policy options are.
///
/// The rungs are listed in [Reach.ladder]'s order, whatever order [offered]
/// gives them in. [current], a stored rung the form doesn't offer, is listed
/// in its place on the ladder too, so the user can keep it; a rung the server
/// sends that this build reads but doesn't offer yet is not lost by an
/// unrelated save.
///
/// With [offerUnchanged], a first option leaves the reach as it is: choosing
/// it hands back null. For a reach this app couldn't read.
///
/// A rung [isDisabled] picks is made unavailable by another control, so it
/// is disabled, never hidden (STYLE_GUIDE §5, "Disable, don't hide"): shown,
/// with its name and its line, read as not enabled, passed over by a tap and
/// by the arrow keys. A focused rung that becomes disabled keeps the user's
/// place through a `BgeFocusPark` (#741). The caller says why under the group,
/// and passes the same words as [disabledReason] for a screen reader.
///
/// [readOnly] is for a form whose submission is in flight (STYLE_GUIDE §4,
/// "In-flight forms"): every option stays enabled and in the focus order,
/// and a change is ignored.
class HouseholdReachOptions extends StatelessWidget {
  const HouseholdReachOptions({
    required this.keyPrefix,
    required this.value,
    required this.onChanged,
    required this.offered,
    required this.copy,
    this.current,
    this.offerUnchanged = false,
    this.isDisabled,
    this.disabledReason,
    this.readOnly = false,
    super.key,
  });

  /// The start of every option's key, as [optionKey] and [unchangedKey] build
  /// it, such as `create_household.reach`.
  final String keyPrefix;

  /// The chosen rung, or null for none, which with [offerUnchanged] is the
  /// option that leaves the reach as it is.
  final Reach? value;

  /// Invoked with the rung chosen, or null for the option that leaves the
  /// reach as it is. Never while [readOnly].
  final ValueChanged<Reach?> onChanged;

  /// The rungs the form offers, such as `householdReachesOffered`.
  final List<Reach> offered;

  /// A rung's name, and the line under it. A rung with no copy is not listed.
  final ReachWords? Function(Reach reach) copy;

  /// The stored rung. Listed in its ladder place when [offered] lacks it, so
  /// that it can be kept. Null, or [Reach.unknown], adds nothing.
  final Reach? current;

  /// Whether a first option leaves the reach as it is.
  final bool offerUnchanged;

  /// Which rungs another control makes unavailable. Those are disabled,
  /// never hidden.
  final bool Function(Reach reach)? isDisabled;

  /// Why a rung [isDisabled] picks is unavailable, read as that rung's hint.
  /// The caller's line under the group says it on screen.
  final String? disabledReason;

  /// Whether a submission is in flight: every option stays focusable, and a
  /// change is ignored.
  final bool readOnly;

  /// A rung's key: `<prefix>_<name>`, such as `create_household.reach_friends`.
  static Key optionKey(String prefix, Reach reach) =>
      Key('${prefix}_${reach.name}');

  /// The key of the option that leaves the reach as it is:
  /// `<prefix>_unchanged`.
  static Key unchangedKey(String prefix) => Key('${prefix}_unchanged');

  /// The rungs listed, in ladder order: those offered, and [current].
  List<Reach> get _listed => [
    for (final reach in Reach.ladder)
      if (offered.contains(reach) || reach == current) reach,
  ];

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    return RadioGroup<Reach?>(
      groupValue: value,
      // Read-only while submitting, as the fields are: the options stay in
      // the focus order and simply ignore a change.
      onChanged: (reach) {
        if (!readOnly) onChanged(reach);
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (offerUnchanged)
            BgeRowFocusRing(
              key: const ValueKey<String>('unchanged'),
              outsideSides: true,
              builder: (context, row) => RadioListTile<Reach?>(
                key: unchangedKey(keyPrefix),
                focusNode: row.focusNode,
                onFocusChange: row.onFocusChange,
                value: null,
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.householdReachUnchanged),
                subtitle: Text(l10n.householdReachUnchangedDetail),
              ),
            ),
          for (final reach in _listed)
            if (copy(reach) case final words?)
              _option(
                reach,
                words,
                disabled: isDisabled?.call(reach) ?? false,
              ),
        ],
      ),
    );
  }

  /// One rung. Built in one shape, enabled or not, so that a rung another
  /// control disables keeps its element, its focus and its semantics node.
  Widget _option(
    Reach reach,
    ReachWords words, {
    required bool disabled,
  }) => MergeSemantics(
    // Keyed by the rung: the leading option and [current] come and go, and
    // an unkeyed park would hand its focus to its neighbour.
    key: ValueKey<Reach>(reach),
    child: Semantics(
      // The merged node's own flag: the text-contrast check passes a
      // disabled tile's dimmed label by that alone.
      enabled: disabled ? false : null,
      // The reason another control gives is the caller's own hint, as an
      // online-only control's is (STYLE_GUIDE, "Online-only controls").
      hint: disabled ? disabledReason : null,
      child: BgeFocusPark(
        child: BgeRowFocusRing(
          outsideSides: true,
          builder: (context, row) => RadioListTile<Reach?>(
            key: optionKey(keyPrefix, reach),
            focusNode: row.focusNode,
            onFocusChange: row.onFocusChange,
            value: reach,
            enabled: !disabled,
            contentPadding: EdgeInsets.zero,
            title: Text(words.label),
            subtitle: Text(words.detail),
          ),
        ),
      ),
    ),
  );
}
