import 'package:flutter/widgets.dart';

/// Round what a nested navigator's host builds: tells the pages inside
/// whether the route holding the navigator is covered (#1012).
///
/// A route on a nested navigator, as a shell's, stays the current one there
/// while a route is over the one holding that navigator, such as a pop-up on
/// the root navigator, which covers the shell and its page together. A page
/// that asks only its own route doesn't hear of it. So the host wraps what
/// it builds, its navigator included, in one of these, which sits in the
/// route holding the navigator, and a page reads that route with [maybeOf].
///
/// Where navigators nest deeper, each host has one of its own: a page reads
/// the nearest, which speaks for the ones above it too.
///
/// It tells a page as the route is covered and uncovered. For a question
/// asked as something happens, `anyRouteOver` answers without one.
///
/// It builds no render object and no semantics node.
class BgeOuterRoute extends StatelessWidget {
  /// Publishes the route this is built in to the pages in [child].
  const BgeOuterRoute({required this.child, super.key});

  /// What the navigator's host builds, with the navigator in it.
  final Widget child;

  /// What is known of the route holding the navigator [context]'s page is
  /// on, or null with no [BgeOuterRoute] above.
  ///
  /// It registers a dependency: [context] rebuilds as that route is covered
  /// and uncovered.
  static BgeOuterRouteData? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_OuterRouteScope>()?.data;

  @override
  Widget build(BuildContext context) {
    final outer = maybeOf(context);
    final outerAbove = outer?.above;
    final above = ModalRoute.of(context)?.secondaryAnimation;
    return _OuterRouteScope(
      data: BgeOuterRouteData(
        current:
            (ModalRoute.isCurrentOf(context) ?? true) &&
            (outer?.current ?? true),
        above: above == null || outerAbove == null
            ? above ?? outerAbove
            : _EitherAbove(outerAbove, above),
      ),
      child: child,
    );
  }
}

/// What a page in a nested navigator is told of the route holding it, by the
/// [BgeOuterRoute] between them.
@immutable
class BgeOuterRouteData {
  /// What a [BgeOuterRoute] says of the route it is in.
  const BgeOuterRouteData({required this.current, required this.above});

  /// Whether the route holding the navigator is the one on top of its own,
  /// and so is that of every [BgeOuterRoute] above it. True outside any
  /// route.
  ///
  /// It turns as a route is pushed over it, and back as that route's pop
  /// begins.
  final bool current;

  /// That route's secondary animation, which runs as a page route above it
  /// comes in and goes. With another [BgeOuterRoute] above, it runs for the
  /// routes of both, and is dismissed only while neither's does. Null
  /// outside any route.
  final Animation<double>? above;
}

/// Two outer routes' secondary animations as one, dismissed only while both
/// are.
class _EitherAbove extends AnimationMax<double> {
  _EitherAbove(super.first, super.next);

  @override
  AnimationStatus get status => first.isDismissed ? next.status : first.status;
}

/// Whether [a] and [b] run for the same routes.
///
/// Each build makes an [_EitherAbove] of its own, and one over the same two
/// animations is no change to tell a page of: the one it has listens to both
/// for itself, and goes on.
bool _sameAbove(Animation<double>? a, Animation<double>? b) =>
    identical(a, b) ||
    (a is _EitherAbove &&
        b is _EitherAbove &&
        _sameAbove(a.first, b.first) &&
        _sameAbove(a.next, b.next));

class _OuterRouteScope extends InheritedWidget {
  const _OuterRouteScope({required this.data, required super.child});

  final BgeOuterRouteData data;

  @override
  bool updateShouldNotify(_OuterRouteScope oldWidget) =>
      data.current != oldWidget.data.current ||
      !_sameAbove(data.above, oldWidget.data.above);
}
