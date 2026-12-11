import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:ui/src/focus/focus_is_free.dart';
import 'package:ui/src/focus/hand_focus_on.dart';

/// Names [node], on a page's heading, as where focus goes once a route over
/// the page has left by [handFocusToHeadingBeneath] (#743).
///
/// A route that leaves gives focus back to the page beneath it, to whatever
/// that page focused last. After a route that leaves because what it showed
/// is gone, that is a poor place to be: the control that opened it, which
/// would open it again, or a neighbour of a control that went with it. And
/// it is nothing at all on a page that never had focus, as one built beneath
/// a route a link opened, or one a screen reader's taps went through: a tap
/// action moves no focus.
///
/// So the page names its heading here, and the leaving route asks for it.
/// It goes around the heading, [child], and puts [node] on it itself, so the
/// node it names is always the one on the heading. One on a page: a second on
/// the same route fails an assert. [node] should be no Tab stop
/// (`skipTraversal`), so the next Tab goes on from the top of the page, and
/// should keep its semantics, so a screen reader is told where focus is.
class BgeHeadingAnchor extends StatefulWidget {
  const BgeHeadingAnchor({required this.node, required this.child, super.key});

  /// The heading's focus node, which the anchor puts on [child].
  final FocusNode node;

  /// The page's heading.
  final Widget child;

  @override
  State<BgeHeadingAnchor> createState() => _BgeHeadingAnchorState();
}

/// Every anchor in the tree. A leaving route finds the page beneath it here:
/// the navigator names no route but the one asking.
final Set<_BgeHeadingAnchorState> _anchors = {};

class _BgeHeadingAnchorState extends State<BgeHeadingAnchor> {
  /// The page's route.
  ModalRoute<Object?>? _route;

  @override
  void initState() {
    super.initState();
    _anchors.add(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  // Out of the set while out of the tree, so a page built again under a new
  // key, whose old anchor goes at the end of the frame, has one.
  @override
  void activate() {
    super.activate();
    _anchors.add(this);
  }

  @override
  void deactivate() {
    _anchors.remove(this);
    super.deactivate();
  }

  @override
  void dispose() {
    _anchors.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    assert(
      _route == null ||
          !_anchors.any(
            (other) => !identical(other, this) && other._route == _route,
          ),
      'A route has more than one BgeHeadingAnchor: one on a page (#743).',
    );
    return Focus(focusNode: widget.node, child: widget.child);
  }
}

/// Takes [context]'s route away with [pop] and, once the route has gone,
/// hands focus to the heading of the page beneath it: the one its
/// [BgeHeadingAnchor] names (#743).
///
/// For a route that leaves by itself because what it showed is gone, as a
/// household's screen does once the user has left or deleted the household.
/// Not for Back: the control that opened a route is the place to come back
/// to from one the user closed.
///
/// [pop] must take the route away before it returns, and may take away
/// others above it first. A [pop] that leaves the route where it is hands
/// nothing on. Neither does a page beneath with no anchor, which keeps the
/// focus the framework gives back to it.
///
/// The heading takes focus once the route's exit has finished, from wherever
/// the framework put it on the page meanwhile, so the page reads the same
/// however the user got to the route. It takes none that has moved since
/// some other way, such as by the user's Tab or a hand-off of the page's
/// own, none that is outside the page, and none once another route has
/// opened over the page. With focus outside the leaving route as it leaves,
/// on a control around the navigator say, the framework gives the page
/// nothing back, so any move after the pop is somebody else's, though it
/// lands on the page.
void handFocusToHeadingBeneath(
  BuildContext context, {
  required VoidCallback pop,
}) {
  final route = ModalRoute.of(context);
  final navigator = route?.navigator;
  // Before the pop: the framework's hand-back comes in a microtask after it.
  final focus = FocusManager.instance.primaryFocus;
  pop();
  if (route == null || navigator == null) return;

  // The page beneath is current from the moment the pop returns. With the
  // route still there, no page beneath it is.
  final current = _anchors.where((anchor) {
    final page = anchor._route;
    return page != null && page.navigator == navigator && page.isCurrent;
  });
  assert(
    current.length <= 1,
    'More than one BgeHeadingAnchor is current on one navigator: one on a '
    'page (#743).',
  );
  final beneath = current.firstOrNull;
  if (beneath == null) return;
  final focusWasElsewhere = _focusLeftNoHandBack(focus, navigator, beneath);

  final handOff = _HeadingHandOff(beneath, focusWasElsewhere: focusWasElsewhere)
    ..follow();
  // When the route is disposed: after its exit, and after the frame that
  // takes its page out of the tree.
  unawaited(route.completed.then((_) => handOff.land()));
}

/// Whether [focus], where focus was as the route left, leaves the framework
/// nothing to give back to the page [beneath] names: it was on a control
/// outside [navigator], as on the app's bar or rail around its pages, or on
/// the page itself, under a route that opened without taking it.
///
/// Focus on the leaving route, or on one above it that the pop took away
/// too, is given back to the page. So is focus on nothing, as on a page a
/// screen reader's taps went through.
bool _focusLeftNoHandBack(
  FocusNode? focus,
  NavigatorState navigator,
  _BgeHeadingAnchorState beneath,
) {
  if (focus == null || focus == FocusManager.instance.rootScope) return false;
  if (!navigator.focusNode.descendants.contains(focus)) return true;
  final page = _routeScope(beneath.context, navigator);
  return page != null && (focus == page || page.descendants.contains(focus));
}

/// The focus scope of the route [context] is in: the one directly under
/// [navigator]'s node.
FocusNode? _routeScope(BuildContext context, NavigatorState navigator) {
  FocusNode? scope = FocusScope.of(context, createDependency: false);
  while (scope != null && scope.parent != navigator.focusNode) {
    scope = scope.parent;
  }
  return scope;
}

/// One hand-off to the heading [_beneath] names, from the pop that started
/// it until the popped route has gone.
class _HeadingHandOff {
  _HeadingHandOff(this._beneath, {required this._focusWasElsewhere});

  final _BgeHeadingAnchorState _beneath;

  /// Whether focus was outside the leaving route as it left. The framework
  /// then gives the page nothing back, so the first change after the pop is
  /// not its hand-back.
  final bool _focusWasElsewhere;

  /// Where the framework has put focus since the pop.
  FocusNode? _handedBack;

  /// Whether focus has moved some other way since the pop.
  bool _userMoved = false;

  /// Starts following focus, until [land]. Call it as the pop returns: the
  /// framework hands focus back from a microtask the pop queues, so the
  /// first change after this is that hand-back.
  void follow() => FocusManager.instance.addListener(_onFocusChanged);

  /// Records where the framework puts focus: the hand-back after the pop,
  /// and the hand-on when the node it chose goes while it has focus.
  ///
  /// A change away from that node while it is still built moved focus some
  /// other way.
  void _onFocusChanged() {
    if (_focusWasElsewhere) {
      _userMoved = true;
      return;
    }
    final handedBack = _handedBack;
    if (handedBack != null && handedBack.parent != null) {
      _userMoved = true;
      return;
    }
    _handedBack = FocusManager.instance.primaryFocus;
  }

  /// Hands focus to the heading, if it is still the heading's to take.
  void land() {
    FocusManager.instance.removeListener(_onFocusChanged);
    final anchor = _beneath;
    // Before the check on where focus is: focus the user has moved back
    // onto the node the framework chose is still theirs.
    if (_userMoved || !anchor.mounted) return;
    if (!(anchor._route?.isCurrent ?? false)) return;
    // Only what the framework gave back to this page is the heading's to
    // take. With focus outside the page as the route left, nothing was
    // given back, and the first change since was somebody else's.
    final page = FocusScope.of(anchor.context, createDependency: false);
    final handedBack = _handedBack;
    final onPage =
        handedBack != null &&
        (handedBack == page || page.descendants.contains(handedBack));
    if (!focusIsFree(anchor.context, untouched: onPage ? handedBack : null)) {
      return;
    }
    // The view stays where it is, as it does for the framework's own
    // hand-back.
    focusAndShow(anchor.widget.node, reveal: FocusReveal.never);
  }
}
