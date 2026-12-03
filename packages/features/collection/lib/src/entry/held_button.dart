import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// A button that is held, rather than disabled or hidden, while an edit or
/// a removal is under way (STYLE_GUIDE §5, "Disable, don't hide").
///
/// While [onPressed] is null it stays in place, is drawn as a disabled
/// button is, and reads as disabled, but underneath it stays enabled and a
/// press does nothing. A disabled button gives up the focus, so one held
/// under a keyboard user's focus would drop it. While [progressLabel] is
/// set it is shown and read in place of [label], in a live region, so the
/// action under way is said as it starts.
///
/// Its node is built here: the button's own sets its own enabled flag, which
/// a `Semantics` around it can't override. It is named in its label, not by
/// a tooltip, which VoiceOver doesn't read as a name, and says whether it
/// has the focus, as the `Focus` it excludes would. As `BgeShelf`'s move
/// buttons are.
class HeldButton extends StatefulWidget {
  const HeldButton({
    required this.buttonKey,
    required this.label,
    required this.onPressed,
    this.progressLabel,
    this.outlined = false,
    this.focusNode,
    this.hint,
    super.key,
  });

  /// The key on the button itself.
  final Key buttonKey;

  final String label;

  /// Null while held.
  final VoidCallback? onPressed;

  /// Shown and read in place of [label] while the action is under way.
  final String? progressLabel;

  /// An outlined button in the content, whose label wraps, rather than a
  /// text one in the app bar, whose label is one line.
  final bool outlined;

  /// The button's focus node, where a caller moves focus to it, or null for one
  /// of its own. The caller that gives one disposes of it.
  final FocusNode? focusNode;

  /// Why it is held, read as its hint, where that is something other than an
  /// edit or a removal under way, which its label says. Null for none.
  final String? hint;

  /// With no answer to a press or a hover, and, [muted], drawn as a disabled
  /// button is. A `BgeInertButton` busy with its own press isn't muted, since
  /// its label says why a press does nothing. The focus overlay stays, since it
  /// is how a keyboard user sees where they are.
  static ButtonStyle heldStyle(
    BuildContext context, {
    required bool outlined,
    bool muted = true,
  }) {
    final color = Theme.of(context).disabledColor;
    return ButtonStyle(
      foregroundColor: muted ? WidgetStatePropertyAll(color) : null,
      side: muted && outlined
          ? WidgetStatePropertyAll(BorderSide(color: color))
          : null,
      overlayColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused)
            ? null
            : color.withValues(alpha: 0),
      ),
      mouseCursor: const WidgetStatePropertyAll(SystemMouseCursors.basic),
      splashFactory: NoSplash.splashFactory,
      enableFeedback: false,
    );
  }

  @override
  State<HeldButton> createState() => _HeldButtonState();
}

class _HeldButtonState extends State<HeldButton> {
  // Held here to say whether it has focus, which the node here has to report
  // now that the one `Focus` builds is excluded.
  FocusNode? _own;
  FocusNode get _focusNode =>
      widget.focusNode ??
      (_own ??= FocusNode(debugLabel: 'Collection entry action'));

  static void _ignore() {}

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final onPressed = widget.onPressed;
    final progressLabel = widget.progressLabel;
    final shown = progressLabel ?? widget.label;
    final style = onPressed == null
        ? HeldButton.heldStyle(context, outlined: widget.outlined)
        : null;
    // The content's outlined button wraps, as the content does. The app
    // bar's are one line, ellipsized where the entry screen's app
    // bar runs out of room; the node below reads the whole label.
    final child = widget.outlined
        ? Text(shown)
        : Text(
            shown,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            softWrap: false,
          );
    final button = widget.outlined
        ? OutlinedButton(
            key: widget.buttonKey,
            focusNode: _focusNode,
            style: style,
            onPressed: onPressed ?? _ignore,
            child: child,
          )
        : TextButton(
            key: widget.buttonKey,
            focusNode: _focusNode,
            style: style,
            onPressed: onPressed ?? _ignore,
            child: child,
          );

    return ListenableBuilder(
      listenable: _focusNode,
      builder: (context, button) => Semantics(
        container: true,
        button: true,
        enabled: onPressed != null,
        focusable: true,
        focused: _focusNode.hasPrimaryFocus,
        liveRegion: progressLabel != null,
        label: shown,
        hint: widget.hint,
        onTap: onPressed,
        // As `Focus` has it: withheld on iOS (flutter/flutter#150030).
        onFocus: defaultTargetPlatform == TargetPlatform.iOS
            ? null
            : _focusNode.requestFocus,
        excludeSemantics: true,
        child: button,
      ),
      child: button,
    );
  }
}
