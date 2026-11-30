import 'package:flutter/widgets.dart';

/// After this frame, shows the control that has focus on screen, if it is
/// under [area], for a user who can see focus: in traditional highlight mode
/// only, as Tab does.
///
/// For what arrives in the frame beside a control that keeps its focus, such
/// as an outcome above a submit, and may push it out of view (#741). Call it
/// before that frame. It asks nothing for focus, so a hand-off for the same
/// frame is left alone, and then so is the view: focus that has been asked
/// for elsewhere is shown by whoever asked.
///
/// It asks for a frame of its own: a post-frame callback asks for none.
void keepFocusShownAfterFrame(FocusNode area) {
  WidgetsBinding.instance
    ..addPostFrameCallback((_) {
      if (FocusManager.instance.highlightMode !=
              FocusHighlightMode.traditional ||
          !area.hasFocus ||
          !_remembered(area)) {
        return;
      }
      final control = FocusManager.instance.primaryFocus?.context;
      if (control != null && control.mounted) {
        control.findRenderObject()?.showOnScreen();
      }
    })
    ..ensureVisualUpdate();
}

/// Whether focus under [area] is what every scope round it remembers.
///
/// A request made after this frame has yet to move the focus, but is what the
/// scopes above its target remember already, up to the one that is round
/// [area] too. Read, not applied: that would also move the focus of a control
/// this frame turned off, and a hand-off still to run would find it moved.
bool _remembered(FocusNode area) {
  var scope = area.enclosingScope;
  if (!area.descendants.contains(scope?.focusedChild)) return false;
  for (
    var above = scope?.enclosingScope;
    above != null;
    above = above.enclosingScope
  ) {
    if (above.focusedChild != scope) return false;
    scope = above;
  }
  return true;
}
