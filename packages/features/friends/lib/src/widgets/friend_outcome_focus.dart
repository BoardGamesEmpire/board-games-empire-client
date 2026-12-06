import 'package:flutter/widgets.dart';
import 'package:ui/ui.dart';

/// Where focus goes on a list of people as an action on a row lands, and as
/// the outcome banner it brings is dismissed (#1213). The household invite
/// lists do the same; this feature can't import theirs.
///
/// An action such as Withdraw or Accept can take its row away: the row moves
/// to another list, or leaves every list. Where a control with focus goes,
/// the framework's focus history, or the control beside it, can be another
/// person's, and a second Enter would press it. So:
///
/// - focus on a row's action that the answer takes away, with its row or not,
///   goes to the outcome's Dismiss ([handRowFocusOn]);
/// - focus on that Dismiss as it is pressed goes to the page's heading
///   ([handDismissFocusOn]), which is no Tab stop: the next Tab goes on from
///   there.
mixin FriendOutcomeFocus<W extends StatefulWidget> on State<W> {
  /// The screen's name, for its nodes' debug labels.
  @protected
  String get focusLabel;

  /// On the outcome banner's Dismiss.
  late final FocusNode dismissFocus = FocusNode(
    debugLabel: '$focusLabel.dismiss',
  );

  /// On the page's title, which takes focus only when sent there.
  late final FocusNode headingFocus = FocusNode(
    debugLabel: '$focusLabel.heading',
    skipTraversal: true,
  );

  @override
  void dispose() {
    dismissFocus.dispose();
    headingFocus.dispose();
    super.dispose();
  }

  /// Hands focus held in a [RowWidget], which the state just heard may take
  /// away, to the Dismiss. Call it as an action's outcome is heard: before
  /// the frame it is built in.
  ///
  /// A row's action that is still there keeps its focus, and a user who has
  /// gone on stays where they are.
  void handRowFocusOn<RowWidget extends Widget>() {
    final control = FocusManager.instance.primaryFocus?.context;
    if (control == null ||
        !control.mounted ||
        control.findAncestorWidgetOfExactType<RowWidget>() == null) {
      return;
    }
    handFocusOnAfterFrame(
      context,
      // The outcome can have gone again by then.
      to: () => (dismissFocus.context?.mounted ?? false) ? dismissFocus : null,
    );
  }

  /// Hands focus on the Dismiss to the heading after the frame that takes the
  /// banner away. Call it as the Dismiss is pressed. A press with focus
  /// elsewhere, such as a touch or a screen reader's, leaves focus there.
  ///
  /// [shows] is whether an outcome shows by then: another row's answer can
  /// land before that frame, and the banner then stays, with the Dismiss and
  /// its focus.
  void handDismissFocusOn({required bool Function() shows}) {
    if (!dismissFocus.hasPrimaryFocus) return;
    handFocusOnAfterFrame(
      context,
      untouched: dismissFocus,
      to: () => shows() ? null : headingFocus,
    );
  }
}
