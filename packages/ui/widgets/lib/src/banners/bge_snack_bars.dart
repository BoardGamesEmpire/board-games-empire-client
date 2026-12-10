import 'package:flutter/material.dart';

/// SnackBar helpers for [ScaffoldMessengerState].
extension BgeSnackBars on ScaffoldMessengerState {
  /// Shows [message] in a SnackBar, replacing any bar already showing or
  /// waiting (#343).
  ///
  /// Cleared first because `showSnackBar` *queues*. An outcome is usually
  /// reported after something slow, so the control looks inert and people use
  /// it again; three taps stacked three confirmations that replayed for over
  /// fifteen seconds, long after the work was done. Only the newest outcome is
  /// true, and it is the only one worth showing. `clearSnackBars` rather than
  /// `removeCurrentSnackBar`: the latter merely promotes the next bar in the
  /// queue, which is the same bug one position along.
  ///
  /// The bar is the whole announcement, sighted and otherwise: Flutter's
  /// `snack_bar.dart` already wraps every bar in a live region, so do not add
  /// another, and do not pair it with `SemanticsService.announce` (#191).
  ///
  /// [action] is the bar's one button, such as an Undo (#413). A bar with an
  /// action stays until it is acted on, closed or replaced, whatever
  /// [duration] says: Flutter (3.47) makes it persist, with or without a
  /// screen reader (measured for #413), so a screen-reader user can always
  /// reach the action. So it also shows its close icon: a keyboard user can't
  /// swipe it away, and closing it must not need the action.
  ///
  /// [duration] is how long a bar with no action stays; null is Flutter's
  /// own. [onVisible] is called once the bar has come in, as
  /// [SnackBar.onVisible] is.
  ///
  /// Returns the bar's controller, whose `closed` completes once it has gone.
  /// A bar still waiting when a later one replaces it is dropped without
  /// completing it.
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> replaceSnackBar(
    String message, {
    SnackBarAction? action,
    Duration? duration,
    VoidCallback? onVisible,
  }) {
    clearSnackBars();
    final content = Text(message);
    final showCloseIcon = action == null ? null : true;
    return showSnackBar(
      duration == null
          ? SnackBar(
              content: content,
              action: action,
              showCloseIcon: showCloseIcon,
              onVisible: onVisible,
            )
          : SnackBar(
              content: content,
              action: action,
              showCloseIcon: showCloseIcon,
              onVisible: onVisible,
              duration: duration,
            ),
    );
  }
}
