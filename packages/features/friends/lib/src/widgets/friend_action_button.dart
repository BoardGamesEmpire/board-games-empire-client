import 'package:flutter/material.dart';
import 'package:friends/src/data/friend_action_result.dart';
import 'package:ui/ui.dart';

/// One action on a friendship, as a row of people offers it (#1213, #1212):
/// a [FilledButton] where [filled], else a [TextButton].
///
/// Each action is a direct write, so it waits for a connection (#49): the
/// button sits in a `BgeOnlineOnly(showNote: false)`, and the row says why
/// once, under its actions (`PersonRow`). It is keyed by [verb], so that a
/// row's actions are matched by what they do rather than where they stand,
/// and where one action takes another's place, as Withdraw takes Add
/// friend's, the one that leaves doesn't hand its focus to the one that
/// comes (#741).
///
/// One tree whatever it is, so it keeps its focus node and its semantics node
/// (STYLE_GUIDE §5, #607):
///
/// - [waiting], its own press is out: it stays enabled and ignores presses,
///   keeping its focus, and reads as not enabled, with [reason], if any, as
///   its hint. The row's spinner says it is waiting.
/// - Not [enabled], it is unavailable for some reason other than the
///   connection, such as another action on the row: disabled, with the
///   wrapper keeping the focus it had, and [reason], if any, as its hint.
class FriendActionButton extends StatelessWidget {
  FriendActionButton({
    required this.verb,
    required this.buttonKey,
    required this.label,
    required this.semanticsLabel,
    required this.onPressed,
    this.filled = false,
    this.waiting = false,
    this.enabled = true,
    this.reason,
  }) : super(key: ValueKey<FriendVerb>(verb));

  /// What it does.
  final FriendVerb verb;

  /// The key of the button itself, for a screen's tests to find it by.
  final Key buttonKey;

  /// The visible word.
  final String label;

  /// The visible word, and whose request or friendship it acts on, for a
  /// screen reader moving from button to button.
  final String semanticsLabel;

  final VoidCallback onPressed;

  final bool filled;

  /// Its own press is waiting for the server.
  final bool waiting;

  /// Whether it is available, its own press and the connection apart.
  final bool enabled;

  /// Why it isn't [enabled], or is [waiting], read with it. Null says nothing
  /// more.
  final String? reason;

  @override
  Widget build(BuildContext context) {
    final offline = BgeConnectivityScope.offlineOf(context);
    final available = waiting || enabled;
    final style = waiting ? _inertStyle(context) : null;

    return BgeOnlineOnly(
      enabled: available,
      showNote: false,
      // Merged into the button's node by the wrapper above it, so the reason
      // is read with the button.
      child: Semantics(
        hint: waiting || !enabled ? reason : null,
        child: BgeInertButton(
          inert: waiting,
          label: semanticsLabel,
          onPressed: available && !offline ? onPressed : null,
          builder: (context, focusNode, onPressed) => filled
              ? FilledButton(
                  key: buttonKey,
                  focusNode: focusNode,
                  style: style,
                  onPressed: onPressed,
                  child: Text(label),
                )
              : TextButton(
                  key: buttonKey,
                  focusNode: focusNode,
                  style: style,
                  onPressed: onPressed,
                  child: Text(label),
                ),
        ),
      ),
    );
  }

  /// An action waiting on its own press shows no press, hover or splash; the
  /// row's spinner says it is waiting.
  static ButtonStyle _inertStyle(BuildContext context) {
    final disabled = Theme.of(context).disabledColor;
    return ButtonStyle(
      overlayColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused)
            ? null
            : disabled.withValues(alpha: 0),
      ),
      mouseCursor: const WidgetStatePropertyAll(SystemMouseCursors.basic),
      splashFactory: NoSplash.splashFactory,
      enableFeedback: false,
    );
  }
}
