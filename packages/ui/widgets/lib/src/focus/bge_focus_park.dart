import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:ui/src/focus/bge_focus_ring.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// Keeps keyboard focus in place when the focused control inside it can no
/// longer hold it (#741).
///
/// A disabled Material control can't hold focus. One that is disabled under
/// a keyboard or screen-reader user drops their place: focus goes to
/// whatever the page focused before it, however far away, and doesn't come
/// back. A park takes that focus itself, in the frame that disables the
/// control, and holds it where the control is until the control can take it
/// again or the user moves on.
///
/// For a control made unavailable by something other than its own press: no
/// connection, another control's write, a read. It takes no flag. It acts
/// when a control inside it has focus and stops being able to, so a control
/// that stays focusable, as an inert `BgeInertButton` does, is left alone,
/// and so is focus that is anywhere else. A submit that disables itself while
/// it sends, as a `BgeSubmitButton` does, is parked too: the park can't tell
/// whose press it was.
///
/// While focus is parked:
///
/// - Enter and Space do nothing, and reach no handler above the park. With
///   Control, Alt or Meta held they are a shortcut, and pass.
/// - Tab and Shift+Tab go on from the park's place, which for one control
///   is the control's. For a group it is the group's box, so Tab can go to
///   a stop of the group that still takes focus, also one before the stop
///   that is parked.
/// - Within its scope, Tab never comes to the stop, and it closes once the
///   user is on another control in that scope: a control that comes back
///   after that takes no focus.
/// - A [BgeFocusRing] shows round the park's box, with
///   [BgeTokens.radiusMd] corners, for keyboard focus only: a disabled
///   control draws no focus of its own.
/// - Focus that goes outside the stop's scope leaves the stop as that
///   scope's place: to a pop-up over the page, out of the window, or to a
///   control beside the page's navigator, such as a rail. When focus comes
///   back to the scope it comes back to the stop, as it comes back to a
///   control that can take focus.
///
/// When the control can take focus again, it gets it, unless the frame it
/// comes back in asked for focus elsewhere. It gets it on the stop it left:
/// the second of three segments, not the first. If the control was replaced
/// meanwhile, focus goes to the first stop in its place that can take it.
/// While what replaced it can't take focus either, the park holds on. With
/// no stop left there, the park gives focus up as the framework has it for
/// a control that goes. A key held down as focus comes back presses nothing
/// until it is let go.
///
/// A hand-off set off for the frame that disables the control, with
/// `handFocusOnAfterFrame`, runs after the park and so wins. One set off
/// while focus is parked passes the node that has the focus then as
/// `untouched`, `FocusManager.instance.primaryFocus`. That is the park's
/// node, not the control's: given the control's, the hand-off finds focus
/// on another control and hands nothing on.
///
/// Two losses are not the park's. A focused control that leaves the tree is
/// a hand-off's job. A control disabled while a pop-up covers its page has
/// no focus for the park to take, and when the pop-up closes, focus goes to
/// what the page focused before, as it did.
///
/// Among siblings that come and go, such as a row's actions, the park, or
/// its `BgeOnlineOnly`, is keyed by its control: unkeyed, the park of one that
/// leaves is the next one's, and gives its focus to it.
///
/// A focused control that a `GlobalKey` moves into a park is looked after
/// from the park's next build on.
///
/// ## Semantics
///
/// With no [parkedLabel], the park only says focused while parked, and the
/// caller merges it with its control:
/// `MergeSemantics(child: BgeFocusPark(child: control))`. The control keeps
/// one semantics node throughout, which reads as focused and not enabled
/// while parked. Unmerged, that flag lands on a node above the park.
///
/// A group of stops, such as a segmented button, can't be merged. It passes
/// [parkedLabel], and the park is then a node of its own around the group's
/// nodes: while parked it has that label and reads as focused and not
/// enabled, and otherwise it says nothing. It is there parked or not,
/// because a node that came and went would move the group's nodes under it
/// and back, and on the web an element that is moved loses the browser's
/// focus.
///
/// The widget tree and the semantics tree each have one shape parked or
/// not, so the control keeps its element, its state and its semantics node.
///
/// Text fields are not its job: one in flight is read-only, never disabled.
class BgeFocusPark extends StatefulWidget {
  /// Creates a park round [child].
  const BgeFocusPark({required this.child, this.parkedLabel, super.key});

  /// The control, or the group of controls, whose focus is kept.
  final Widget child;

  /// For a group: names the stop while parked, on a container node of its
  /// own, which is unnamed otherwise. Null where the caller merges the park
  /// with its control.
  final String? parkedLabel;

  @override
  State<BgeFocusPark> createState() => _BgeFocusParkState();
}

/// A park's focus node, by which a park knows another park's.
class _ParkNode extends FocusNode {
  _ParkNode({super.onKeyEvent})
    : super(
        debugLabel: 'BgeFocusPark',
        skipTraversal: true,
        canRequestFocus: false,
      );

  /// Tab into a scope asks the node the scope remembers for focus, whether
  /// or not that node can take it. Shut, a park's node stays in what its
  /// scope remembers, and comes to the top once the controls focused since
  /// have gone: Tab from outside the scope would then stop there for good.
  /// So shut, and the one its scope remembers, the node hands the request
  /// to the scope, which forgets the nodes that can't take focus and goes
  /// to the next it remembers, or takes the focus itself.
  ///
  /// Not while nothing in the scope can take focus, as under an
  /// `ExcludeFocus` above it: the scope would forget all it remembers.
  @override
  void requestFocus([FocusNode? node]) {
    final scope = enclosingScope;
    if (node == null &&
        !canRequestFocus &&
        scope != null &&
        scope.focusedChild == this &&
        scope.canRequestFocus) {
      scope.requestFocus();
      return;
    }
    super.requestFocus(node);
  }
}

class _BgeFocusParkState extends State<BgeFocusPark> {
  /// Round the child. Tab skips it, and it can take focus only while parked.
  late final _ParkNode _node = _ParkNode(onKeyEvent: _onKey);

  /// The stop whose focus the park holds, while it is parked.
  FocusNode? _parkedFor;

  /// Whether [_node] itself has the focus, as last built.
  bool _focused = false;

  /// Whether [_watch]'s callback is waiting for the next frame.
  bool _watching = false;

  /// The activation keys that were down as a control got its focus back.
  final Set<LogicalKeyboardKey> _stillDown = {};

  /// The keys the app's default shortcuts activate a control with.
  static final Set<LogicalKeyboardKey> _activationKeys = {
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.space,
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.gameButtonA,
  };

  @override
  void initState() {
    super.initState();
    _node.addListener(_onFocusChange);
  }

  @override
  void didUpdateWidget(BgeFocusPark oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A focused control that a GlobalKey brought into the park tells the
    // node nothing, so the park isn't watching it yet.
    if (_node.hasFocus) _watch();
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_onFocusMove);
    _node
      ..removeListener(_onFocusChange)
      ..dispose();
    super.dispose();
  }

  /// Hears focus come under the node, leave it, and reach or leave the node
  /// itself. Not focus that moves from one stop under it to another.
  void _onFocusChange() {
    if (_parkedFor != null) {
      if (_node.hasPrimaryFocus) {
        // Back on the stop, as when a pop-up over the page closes. The
        // control may have come back under it.
        _settle();
      } else if (_left) {
        _close();
      }
    }
    if (_node.hasFocus) _watch();
    final focused = _node.hasPrimaryFocus;
    if (focused != _focused) setState(() => _focused = focused);
  }

  /// Hears every move of the focus, while parked. A move between two nodes
  /// that are neither the park's nor under it tells the park's node nothing:
  /// from a pop-up over the page straight to another control on it, say. The
  /// stop would stay open behind a user who has left it.
  void _onFocusMove() {
    if (_left) _close();
  }

  /// Looks again after every frame for as long as focus is inside the park.
  ///
  /// A build disables a control, or enables it, and it may be a build below
  /// the park that leaves the park's own widget alone. The framework has by
  /// then chosen where the lost focus goes, and moves it once the frame is
  /// over, so a request made here is in time to replace that choice: focus
  /// goes straight to the park, and never by way of another control.
  ///
  /// The callback is on the list before any that the frame's own build adds,
  /// so a hand-off set off for that frame runs after it and wins.
  ///
  /// It asks for no frame: it has nothing to do until another build draws
  /// one.
  void _watch() {
    if (_watching) return;
    _watching = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _watching = false;
      if (!mounted) return;
      _settle(afterFrame: true);
      if (_node.hasFocus) _watch();
    });
  }

  /// Parks focus that a stop under the park can no longer hold, or gives
  /// parked focus back to a stop that can take it.
  ///
  /// [afterFrame] is whether a frame has just been built, and so may have
  /// asked for a move of the focus that has yet to land.
  void _settle({bool afterFrame = false}) {
    final parkedFor = _parkedFor;
    if (parkedFor == null) {
      // Still the stop's until the frame is over, though it can't keep it.
      final focused = FocusManager.instance.primaryFocus;
      if (focused != null && !focused.canRequestFocus && _holds(focused)) {
        _park(focused);
      }
      return;
    }
    if (!_node.hasPrimaryFocus) return;
    final FocusNode? back;
    if (_node.descendants.contains(parkedFor)) {
      if (!parkedFor.canRequestFocus) return;
      back = parkedFor;
    } else {
      // The control was replaced meanwhile, and its node went with it. While
      // what replaced it can't take focus either, the park holds on. With no
      // stop left under it, there is no place to hold.
      back = _firstStop(_node, open: true);
      if (back == null && _firstStop(_node, open: false) != null) return;
    }
    // A move the frame asked for, as a control that arrives in it can, would
    // be lost to the request made here. Landed first, it ends the park, or
    // leaves the stop as its scope's place.
    if (afterFrame) {
      FocusManager.instance.applyFocusChangesIfNeeded();
      if (_parkedFor == null || !_node.hasPrimaryFocus) return;
    }
    _close(backTo: back);
  }

  /// The first stop under [node], a stop before the stops inside it: a row
  /// before its own menu button. With [open], the first that can take focus.
  /// A scope is no stop: focus asked of one stays on it when it remembers no
  /// control.
  FocusNode? _firstStop(FocusNode node, {required bool open}) {
    for (final child in node.children) {
      if (child is! FocusScopeNode &&
          !child.skipTraversal &&
          (child.canRequestFocus || !open)) {
        return child;
      }
      final inside = _firstStop(child, open: open);
      if (inside != null) return inside;
    }
    return null;
  }

  /// Takes the focus [stop] can't keep, and opens the node to hold it.
  void _park(FocusNode stop) {
    // Not where something above the park lets nothing under it take focus.
    // Asked before the node is opened: shutting it again while [stop] still
    // has the focus would unfocus the node, and that sends focus to what
    // the scope above remembers and makes the scopes forget this one.
    for (var above = _node.parent; above != null; above = above.parent) {
      if (!above.descendantsAreFocusable) return;
    }
    _parkedFor = stop;
    FocusManager.instance.addListener(_onFocusMove);
    _node
      ..canRequestFocus = true
      ..requestFocus();
  }

  /// Ends the park. Focus still on its node goes to [backTo], or with none,
  /// where the framework puts the focus of a control that goes: on what the
  /// page focused before it.
  void _close({FocusNode? backTo}) {
    _parkedFor = null;
    FocusManager.instance.removeListener(_onFocusMove);
    if (backTo != null) {
      _stillDown
        ..clear()
        ..addAll(
          HardwareKeyboard.instance.logicalKeysPressed.where(
            _activationKeys.contains,
          ),
        );
      backTo.requestFocus();
    }
    // A node with focus gives it up as it stops being able to hold it: to
    // the stop just asked for, the newest in its scope, or else to the
    // framework's choice.
    _node.canRequestFocus = false;
  }

  /// Whether focus has gone from the parked stop for good: the node's scope
  /// focuses something else now. A pop-up over the page, the window losing
  /// focus, or a control outside the scope, such as a rail beside the page's
  /// navigator, takes the focus without that, and the scope gives it back to
  /// the node afterwards, as it does to a control that can take focus.
  bool get _left =>
      !_node.hasPrimaryFocus && _node.enclosingScope?.focusedChild != _node;

  /// Whether [stop] is a control's under this park, with no other park
  /// nearer to it: the nearest one holds its focus. A park's own node isn't
  /// a control's. One inside this park that has just handed its focus back
  /// still has it until the frame is over, and can't take focus any more.
  ///
  /// Asked of each node's descendants: a node keeps its cached ancestors
  /// once it has left the tree.
  bool _holds(FocusNode stop) =>
      stop is! _ParkNode &&
      _node.descendants.contains(stop) &&
      !_node.descendants.whereType<_ParkNode>().any(
        (nearer) => nearer.descendants.contains(stop),
      );

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (!_activationKeys.contains(key)) return KeyEventResult.ignored;
    if (node.hasPrimaryFocus) {
      // With Control, Alt or Meta held it is a shortcut, not a press, and
      // no default shortcut presses a control with it.
      final keyboard = HardwareKeyboard.instance;
      if (keyboard.isControlPressed ||
          keyboard.isAltPressed ||
          keyboard.isMetaPressed) {
        return KeyEventResult.ignored;
      }
      // On the parked stop: handled here, so no shortcut or action above
      // the park, such as an enclosing row's tap, acts on it either.
      return KeyEventResult.handled;
    }
    // On its way up from a control that has its focus back. A key held
    // since before then is not a press of that control.
    if (event is KeyRepeatEvent && _stillDown.contains(key)) {
      return KeyEventResult.handled;
    }
    _stillDown.remove(key);
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final label = widget.parkedLabel;
    final group = label != null;
    final named = group && _focused;
    return BgeFocusRing(
      borderRadius: BorderRadius.circular(BgeTokens.of(context).radiusMd),
      // The ring hears of focus anywhere under the node, the control's own
      // included, and is only for the node's.
      suppressed: !_focused,
      builder: (context, onFocusChange) => Semantics(
        // A group's node stays, and takes in nothing of the group's own.
        container: group,
        explicitChildNodes: group,
        label: named ? label : null,
        enabled: named ? false : null,
        focused: _focused ? true : null,
        child: Focus(
          focusNode: _node,
          includeSemantics: false,
          onFocusChange: onFocusChange,
          child: widget.child,
        ),
      ),
    );
  }
}
