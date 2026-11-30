import 'package:flutter/widgets.dart';
import 'package:ui/src/focus/focus_is_free.dart';

/// When a hand-off brings its target into view.
enum FocusReveal {
  /// Only in traditional highlight mode, for a user who can see focus: a
  /// touch user's view is left where they put it.
  keyboard,

  /// Whatever the last input was.
  always,

  /// Never: the caller reveals it itself, or the view must stay put.
  never,
}

/// Requests focus on [target] and shows it on screen: for
/// [FocusReveal.keyboard] only in traditional highlight mode.
///
/// [target] should be built: a node whose widget has gone takes the request
/// but is not shown.
void focusAndShow(
  FocusNode target, {
  FocusReveal reveal = FocusReveal.keyboard,
}) {
  target.requestFocus();
  final show =
      reveal == FocusReveal.always ||
      (reveal == FocusReveal.keyboard &&
          FocusManager.instance.highlightMode ==
              FocusHighlightMode.traditional);
  // A node keeps its context after its widget is gone.
  final control = target.context;
  if (show && control != null && control.mounted) {
    control.findRenderObject()?.showOnScreen();
  }
}

/// After this frame, focuses what [to] answers, unless [context] has left or
/// focus is no longer free ([focusIsFree] with [untouched]). [to] runs in
/// that callback. Null hands nothing on: there is nothing to do, or [to] has
/// moved focus itself, as to a target it shows in its own way.
///
/// Call it before the frame that takes the focused control away, passing as
/// [untouched] the node that has focus now if it can keep it until the frame
/// ends. [to] is the place for the checks that need the frame's result, such
/// as a control that is back by then.
///
/// It asks for a frame of its own: a post-frame callback asks for none.
void handFocusOnAfterFrame(
  BuildContext context, {
  required FocusNode? Function() to,
  FocusNode? untouched,
  FocusReveal reveal = FocusReveal.keyboard,
}) {
  WidgetsBinding.instance
    ..addPostFrameCallback((_) {
      if (!context.mounted || !focusIsFree(context, untouched: untouched)) {
        return;
      }
      final target = to();
      if (target != null) focusAndShow(target, reveal: reveal);
    })
    ..ensureVisualUpdate();
}
