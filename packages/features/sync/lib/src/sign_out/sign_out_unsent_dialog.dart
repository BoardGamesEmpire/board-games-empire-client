import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:sync_queue/l10n/sync_localizations.dart';
import 'package:sync_queue/src/sign_out/unsent_changes.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// What the user chose when asked about signing out with unsent changes
/// (#459).
enum SignOutChoice {
  /// Stay signed in.
  cancel,

  /// Stay signed in, and open the stuck changes.
  review,

  /// Sign out.
  signOut,
}

/// Asks whether to sign out with [unsent] changes (#459).
///
/// Cancel, the barrier and Back all answer [SignOutChoice.cancel]. Review is
/// offered only when something is stuck and [canReview] says there is a
/// screen to review it on.
///
/// The question belongs to the session it was asked in. Once [sessionEnded]
/// completes, with a value or an error, the answer is [SignOutChoice.cancel]
/// and the dialog is removed, so a late Sign out never reaches another
/// session.
Future<SignOutChoice> showSignOutUnsentDialog(
  BuildContext context, {
  required UnsentChanges unsent,
  required bool canReview,
  required Future<void> sessionEnded,
}) async {
  final choice = await Future.any<SignOutChoice?>([
    showBgeDialog<SignOutChoice>(
      context,
      semanticLabel: SyncLocalizations.of(context).signOutUnsentTitle,
      builder: (_) => SignOutUnsentDialog(
        unsent: unsent,
        canReview: canReview,
        sessionEnded: sessionEnded,
      ),
    ),
    // Raced, not left to the dialog: a navigator torn down with the dialog on
    // it never completes the dialog's own future.
    sessionEnded.then((_) => null, onError: (Object _, StackTrace _) => null),
  ]);
  return choice ?? SignOutChoice.cancel;
}

/// The dialog behind [showSignOutUnsentDialog].
///
/// It says what happens to the stuck changes and to the waiting ones apart:
/// only the waiting ones are sent by signing in again. Sign out isn't drawn
/// as destructive, since nothing is lost. It scrolls, since at 2x text the
/// sentences can outgrow a phone's height.
class SignOutUnsentDialog extends StatefulWidget {
  const SignOutUnsentDialog({
    required this.unsent,
    required this.canReview,
    required this.sessionEnded,
    super.key,
  });

  static const Key cancelKey = Key('sign_out_unsent.cancel');
  static const Key reviewKey = Key('sign_out_unsent.review');
  static const Key signOutKey = Key('sign_out_unsent.sign_out');

  /// The changes counted. A count of zero has no sentence.
  final UnsentChanges unsent;

  /// Whether there is a screen to review the stuck changes on.
  final bool canReview;

  /// Completes, with a value or an error, when the session that asked ends.
  final Future<void> sessionEnded;

  @override
  State<SignOutUnsentDialog> createState() => _SignOutUnsentDialogState();
}

class _SignOutUnsentDialogState extends State<SignOutUnsentDialog> {
  @override
  void initState() {
    super.initState();
    widget.sessionEnded.whenComplete(_removeAfterFrame).ignore();
  }

  /// Removes this dialog's own route after the current frame, if it is still
  /// installed then: the session's end also pops to the first page, and the
  /// shell removes modals whose page left.
  ///
  /// [NavigatorState.removeRoute] can't run while a navigator is updating its
  /// history, and the session can end during one.
  void _removeAfterFrame() {
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        if (!mounted) return;
        final route = ModalRoute.of(context);
        if (route != null && route.isActive) {
          route.navigator!.removeRoute(route);
        }
      }, debugLabel: 'SignOutUnsentDialog.removeRoute')
      // A post-frame callback asks for no frame of its own.
      ..ensureVisualUpdate();
  }

  void _choose(SignOutChoice choice) => Navigator.of(context).pop(choice);

  @override
  Widget build(BuildContext context) {
    final l10n = SyncLocalizations.of(context);
    final (:waiting, :stuck) = widget.unsent;

    return AlertDialog(
      scrollable: true,
      semanticLabel: l10n.signOutUnsentTitle,
      title: Text(l10n.signOutUnsentTitle),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (stuck > 0) Text(l10n.signOutUnsentStuck(stuck)),
          if (stuck > 0 && waiting > 0) const BgeGap.md(),
          if (waiting > 0) Text(l10n.signOutUnsentWaiting(waiting)),
        ],
      ),
      actions: [
        TextButton(
          key: SignOutUnsentDialog.cancelKey,
          onPressed: () => _choose(SignOutChoice.cancel),
          child: Text(l10n.signOutUnsentCancel),
        ),
        if (stuck > 0 && widget.canReview)
          TextButton(
            key: SignOutUnsentDialog.reviewKey,
            onPressed: () => _choose(SignOutChoice.review),
            child: Text(l10n.signOutUnsentReview),
          ),
        TextButton(
          key: SignOutUnsentDialog.signOutKey,
          onPressed: () => _choose(SignOutChoice.signOut),
          child: Text(l10n.signOutUnsentConfirm),
        ),
      ],
    );
  }
}
