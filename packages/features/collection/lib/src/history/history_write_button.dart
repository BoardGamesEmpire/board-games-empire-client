import 'package:flutter/material.dart';
import 'package:game_collection/src/entry/held_button.dart';
import 'package:ui/ui.dart';

/// A direct write's button on a history page (#1134): a copy's take-back, its
/// undo and a version's restore; a rating history's add, correction,
/// take-back, its undo and a version's restore.
///
/// Offline it is unavailable, and says why as its hint (`BgeOnlineOnly`). It
/// draws no note under it: the row or group it is in draws one
/// (`BgeOnlineOnlyNote`), so the reason shows once a row however many
/// controls it holds (STYLE_GUIDE, "Online-only controls").
///
/// While [own] request runs it does nothing and says [progressLabel], keeping
/// the focus (`BgeInertButton`). With a [reason], such as another write under
/// way or a copy not synced, it is unavailable, and says that as its hint.
class HistoryWriteButton extends StatelessWidget {
  const HistoryWriteButton({
    required this.buttonKey,
    required this.label,
    required this.progressLabel,
    required this.own,
    required this.reason,
    required this.onPressed,
    super.key,
  });

  /// Key on the button itself.
  final Key buttonKey;

  final String label;

  /// What it says in place of [label] while [own] request runs.
  final String progressLabel;

  /// Whether its own request is on its way.
  final bool own;

  /// Why it is unavailable, the connection apart, or null where it isn't.
  final String? reason;

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final offline = BgeConnectivityScope.offlineOf(context);
    final available = own || reason == null;
    final shown = own ? progressLabel : label;

    return BgeOnlineOnly(
      enabled: available,
      showNote: false,
      child: Semantics(
        hint: own ? null : reason,
        child: BgeInertButton(
          inert: own,
          label: shown,
          onPressed: available && !offline ? onPressed : null,
          builder: (context, focusNode, onPressed) => OutlinedButton(
            key: buttonKey,
            focusNode: focusNode,
            style: own
                ? HeldButton.heldStyle(context, outlined: true, muted: false)
                : null,
            onPressed: onPressed,
            child: Text(shown),
          ),
        ),
      ),
    );
  }
}
