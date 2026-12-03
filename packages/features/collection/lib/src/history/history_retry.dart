import 'package:flutter/material.dart';
import 'package:game_collection/src/entry/held_button.dart';
import 'package:ui/ui.dart';

/// A failed history read's "Try again", for past copies and for a copy's
/// earlier versions (#1134).
///
/// It stays where it is, and does nothing, while the read it started runs, so
/// it keeps the focus its press had (#607).
class HistoryRetry extends StatelessWidget {
  const HistoryRetry({
    required this.buttonKey,
    required this.label,
    required this.reading,
    required this.onPressed,
    super.key,
  });

  /// The key on the button itself.
  final Key buttonKey;

  final String label;

  /// Whether the read it asks for is under way.
  final bool reading;

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: BgeInertButton(
      inert: reading,
      label: label,
      onPressed: onPressed,
      builder: (context, focusNode, onPressed) => OutlinedButton(
        key: buttonKey,
        focusNode: focusNode,
        style: reading
            ? HeldButton.heldStyle(context, outlined: true, muted: false)
            : null,
        onPressed: onPressed,
        child: Text(label),
      ),
    ),
  );
}
