import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:friends/l10n/friends_localizations.dart';
import 'package:friends/src/data/friend_action_result.dart';
import 'package:friends/src/friends/friends_cubit.dart';
import 'package:friends/src/friends/friends_screen.dart';
import 'package:friends/src/friends/friends_state.dart';
import 'package:friends/src/widgets/person_row.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';

/// One friendship on the Friends screen's tab [tab], with that tab's actions
/// (#1213).
///
/// Each action is a direct write, so it waits for a connection (#49), and
/// the row says why once, under them. While an action on the row is out
/// ([busy]), the one pressed stays enabled and ignores presses, keeping its
/// own focus, and the others are disabled, keeping the focus they had
/// (STYLE_GUIDE §5, #607, #741).
class FriendshipRow extends StatefulWidget {
  const FriendshipRow({
    required this.tab,
    required this.row,
    required this.me,
    required this.busy,
    super.key,
  });

  final FriendsTab tab;
  final Friendship row;

  /// The signed-in user.
  final String me;

  /// An action on [row] is waiting for the server.
  final bool busy;

  @override
  State<FriendshipRow> createState() => _FriendshipRowState();
}

class _FriendshipRowState extends State<FriendshipRow> {
  /// The action pressed, until the row is no longer [FriendshipRow.busy].
  FriendVerb? _pressed;

  @override
  void didUpdateWidget(FriendshipRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.busy) _pressed = null;
  }

  void _act(FriendsCubit cubit, FriendVerb verb) {
    // The row can have left the screen while a confirmation was open.
    if (mounted) setState(() => _pressed = verb);
    unawaited(cubit.act(verb, widget.row));
  }

  /// Removing and declining ask first: neither can be taken back, and
  /// undoing either takes a new friend request. Accepting does not ask: it
  /// is what the request is for. Nor does withdrawing, as on Find people:
  /// the request can be sent again.
  Future<void> _confirm(
    FriendVerb verb, {
    required String title,
    required String body,
    required String confirm,
  }) async {
    final l10n = FriendsLocalizations.of(context);
    // Read before the dialog opens: a read meanwhile can take this row, and
    // its context, off the screen.
    final cubit = context.read<FriendsCubit>();
    final confirmed = await showBgeDialog<bool>(
      context,
      semanticLabel: title,
      builder: (dialogContext) => AlertDialog(
        semanticLabel: title,
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.friendsCancel),
          ),
          TextButton(
            key: FriendsScreen.confirmKey,
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(dialogContext).colorScheme.error,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(confirm),
          ),
        ],
      ),
    );
    if ((confirmed ?? false) && !cubit.isClosed) _act(cubit, verb);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = FriendsLocalizations.of(context);
    final cubit = context.read<FriendsCubit>();
    final row = widget.row;
    final busy = widget.busy;
    final person = row.otherThan(widget.me);
    final name = person.label;
    final offline = BgeConnectivityScope.offlineOf(context);

    // One tree whether available, waiting on its own press, or unavailable,
    // so each keeps its focus node and its semantics node.
    Widget action(
      FriendVerb verb, {
      required String label,
      required String semanticsLabel,
      required VoidCallback onPressed,
      bool filled = false,
    }) {
      final key = FriendsScreen.actionKey(verb, row.id);
      final own = busy && _pressed == verb;
      final available = own || !busy;
      final style = own ? _inertStyle(context) : null;
      return BgeOnlineOnly(
        // Keyed by what it does: unkeyed, the park of one that leaves would
        // be the next one's, and give it focus.
        key: ValueKey<FriendVerb>(verb),
        enabled: available,
        showNote: false,
        child: BgeInertButton(
          inert: own,
          // The visible word, and whose request or friendship it acts on, for
          // a screen reader moving from button to button.
          label: semanticsLabel,
          onPressed: available && !offline ? onPressed : null,
          builder: (context, focusNode, onPressed) => filled
              ? FilledButton(
                  key: key,
                  focusNode: focusNode,
                  style: style,
                  onPressed: onPressed,
                  child: Text(label),
                )
              : TextButton(
                  key: key,
                  focusNode: focusNode,
                  style: style,
                  onPressed: onPressed,
                  child: Text(label),
                ),
        ),
      );
    }

    return PersonRow(
      person: person,
      busy: busy,
      actions: switch (widget.tab) {
        FriendsTab.friends => [
          action(
            FriendVerb.remove,
            label: l10n.friendsRemove,
            semanticsLabel: l10n.friendsRemoveFor(name),
            onPressed: () => unawaited(
              _confirm(
                FriendVerb.remove,
                title: l10n.friendsRemoveConfirmTitle(name),
                body: l10n.friendsRemoveConfirmBody,
                confirm: l10n.friendsRemove,
              ),
            ),
          ),
        ],
        FriendsTab.incoming => [
          action(
            FriendVerb.accept,
            label: l10n.friendsAccept,
            semanticsLabel: l10n.friendsAcceptFor(name),
            filled: true,
            onPressed: () => _act(cubit, FriendVerb.accept),
          ),
          action(
            FriendVerb.decline,
            label: l10n.friendsDecline,
            semanticsLabel: l10n.friendsDeclineFor(name),
            onPressed: () => unawaited(
              _confirm(
                FriendVerb.decline,
                title: l10n.friendsDeclineConfirmTitle(name),
                body: l10n.friendsDeclineConfirmBody,
                confirm: l10n.friendsDecline,
              ),
            ),
          ),
        ],
        FriendsTab.sent => [
          action(
            FriendVerb.withdraw,
            label: l10n.friendsWithdraw,
            semanticsLabel: l10n.friendsWithdrawFor(name),
            onPressed: () => _act(cubit, FriendVerb.withdraw),
          ),
        ],
      },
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
