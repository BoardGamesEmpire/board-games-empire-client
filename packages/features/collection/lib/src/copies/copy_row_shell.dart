import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ui/ui.dart';

/// One copy as an outlined row (#647) that opens its page (#1134): the shell
/// that a copy the user owns and a copy they no longer have are both drawn in.
///
/// A screen reader hears one node, [label], which the caller writes so that
/// every row's name is its own; [title] and [subtitle] are what is drawn.
///
/// While [held] a press does nothing and the row reads as disabled, but its
/// tile stays enabled underneath, so it keeps the focus it has, as a
/// `HeldButton` does. Its node is built here for the same reason: the tile's
/// own would say it is enabled, with a tap to offer. Its focus node is the
/// caller's, as is where it keeps it.
class CopyRowShell extends StatelessWidget {
  const CopyRowShell({
    required this.focusNode,
    required this.label,
    required this.title,
    required this.held,
    required this.onOpen,
    this.subtitle,
    super.key,
  });

  /// The row's focus node, which says whether the row has the focus, now that
  /// the one the tile builds is excluded.
  final FocusNode focusNode;

  /// What a screen reader hears for the whole row.
  final String label;

  final Widget title;
  final Widget? subtitle;

  /// Whether a press does nothing for now. Only a row that opens something is
  /// ever held.
  final bool held;

  /// Null for a row that opens nothing, and is no control.
  final VoidCallback? onOpen;

  static void _ignore() {}

  @override
  Widget build(BuildContext context) {
    final open = onOpen;
    final opens = open != null;
    final held = opens && this.held;
    final disabledColor = Theme.of(context).disabledColor;
    final clear = disabledColor.withValues(alpha: 0);

    return BgeOutlinedRow(
      child: ListenableBuilder(
        listenable: focusNode,
        builder: (context, tile) => Semantics(
          container: true,
          button: opens ? true : null,
          enabled: opens ? !held : null,
          focusable: opens ? true : null,
          focused: opens ? focusNode.hasPrimaryFocus : null,
          label: label,
          onTap: held ? null : open,
          // As `Focus` has it: withheld on iOS (flutter/flutter#150030).
          onFocus: !opens || defaultTargetPlatform == TargetPlatform.iOS
              ? null
              : focusNode.requestFocus,
          excludeSemantics: true,
          child: tile,
        ),
        child: BgeRowFocusRing(
          focusNode: focusNode,
          builder: (_, row) => ListTile(
            focusNode: row.focusNode,
            onFocusChange: row.onFocusChange,
            focusColor: row.focusColor,
            onTap: row.onTap(held ? _ignore : open),
            // Drawn as a disabled row is, and with no answer to a press or a
            // hover. The focus ring and tint stay, since they are how a
            // keyboard user sees where they are.
            textColor: held ? disabledColor : null,
            mouseCursor: held ? SystemMouseCursors.basic : null,
            hoverColor: held ? clear : null,
            splashColor: held ? clear : null,
            enableFeedback: !held,
            title: title,
            subtitle: subtitle,
          ),
        ),
      ),
    );
  }
}
