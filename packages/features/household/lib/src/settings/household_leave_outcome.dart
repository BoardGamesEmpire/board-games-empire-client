import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/src/bloc/household_detail_bloc.dart';
import 'package:household/src/bloc/household_detail_state.dart';
import 'package:household/src/bloc/leave_household_bloc.dart';
import 'package:household/src/bloc/leave_household_state.dart';
import 'package:household/src/settings/household_departures.dart';

/// Whether the page is held (#479): the server has accepted a leave, so the
/// page goes on drawing the household as it last was while the screen pops,
/// rather than the not-found page the membership gate turns it into. A
/// detail state that arrives meanwhile is neither drawn nor acted on.
///
/// [leave] is null where no [LeaveHouseholdBloc] is provided, and then the
/// page is never held.
bool isLeaveHeld(LeaveHouseholdBloc? leave) => leave?.state.accepted ?? false;

/// Says the person left, and sees the screen go, once a leave has gone
/// through (#479). On the route's way out, says how any leave ended, and
/// goes nowhere (#464).
///
/// Above the page rather than in the Leave row, so it happens even when the
/// row has gone from under the request: a hydrate that read the list after
/// the server let the person go turns the page into the not-found one while
/// the answer is on its way. The hold then keeps that page drawn until the
/// screen has gone.
///
/// The words are the screen's, through [say], which also words a leave that
/// lands after the screen has gone (#464). So is the household's name they
/// use, which this keeps current through [onDrawn].
///
/// ## How the screen goes (#1272)
///
/// With the session's [departures], the screen beneath it, the household's
/// own, pops this one with itself. Once the server says yes with the route
/// still up, this holds [householdId] there, so the screen beneath draws the
/// household as it was while the cache write takes it away. Once the person
/// has left, it says so and departs the household, and goes nowhere itself.
/// A hold is released when the route is on its way out by the time the leave
/// ends, and when the screen goes without a departure, as Back between the
/// yes and the cache write has it. Once departed, the hold is the popping
/// screen's to release.
///
/// Without [departures], [onBack] takes the screen away instead.
class HouseholdLeaveOutcome extends StatefulWidget {
  const HouseholdLeaveOutcome({
    required this.householdId,
    required this.onDrawn,
    required this.say,
    required this.child,
    this.departures,
    this.onBack,
    super.key,
  }) : assert(
         departures != null || onBack != null,
         'The screen needs a way to go once the person has left.',
       );

  /// The household the screen was opened for, as [departures] knows it.
  final String householdId;

  /// The session's households on their way out. With them, the screen
  /// beneath pops this one, and [onBack] is never called after a leave.
  final HouseholdDepartures? departures;

  /// Where the screen goes once the person has left, without [departures].
  final void Function(BuildContext context)? onBack;

  /// Given each household state the page draws, from the one it is first
  /// built with, but none while it is held: the name in the snack bar is
  /// the household as the page last drew it.
  final void Function(HouseholdDetailState state) onDrawn;

  /// Says how a leave ended, through the screen's lease (#694).
  final void Function(LeaveHouseholdState state) say;

  final Widget child;

  @override
  State<HouseholdLeaveOutcome> createState() => _HouseholdLeaveOutcomeState();
}

class _HouseholdLeaveOutcomeState extends State<HouseholdLeaveOutcome> {
  /// Whether this screen holds the household in the departures, and has not
  /// yet handed the hold on with a departure.
  bool _holding = false;

  @override
  void initState() {
    super.initState();
    widget.onDrawn(context.read<HouseholdDetailBloc>().state);
  }

  @override
  void dispose() {
    // Gone without a departure: the screens beneath draw the cache again.
    _release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiBlocListener(
      listeners: [
        BlocListener<HouseholdDetailBloc, HouseholdDetailState>(
          // Not while the page is held, which draws none of them.
          listenWhen: (_, _) =>
              !isLeaveHeld(context.read<LeaveHouseholdBloc>()),
          listener: (_, state) => widget.onDrawn(state),
        ),
        BlocListener<LeaveHouseholdBloc, LeaveHouseholdState>(
          // The server's yes, before the cache write.
          listenWhen: (previous, current) =>
              !previous.accepted && current.accepted,
          listener: _onAccepted,
        ),
        BlocListener<LeaveHouseholdBloc, LeaveHouseholdState>(
          // A leave's end, either way.
          listenWhen: (previous, current) => previous.busy && !current.busy,
          listener: _onEnded,
        ),
      ],
      child: widget.child,
    );
  }

  /// Holds the household in the departures while the route is still up,
  /// whatever is open over it: the screen beneath pops that too. A route on
  /// its way out holds nothing, since the user has already gone.
  void _onAccepted(BuildContext context, LeaveHouseholdState _) {
    final departures = widget.departures;
    final route = ModalRoute.of(context);
    if (departures == null || (route != null && !route.isActive)) return;
    _holding = true;
    departures.hold(widget.householdId);
  }

  /// Once the person has left, says so, then sees the screen go.
  /// [HouseholdLeaveOutcome.say] uses the messenger above the route, so the
  /// snack bar shows on the page beneath. A refusal or a failure is the
  /// banner's to show.
  ///
  /// A route already on its way out, by its back button say, says how the
  /// leave ended, a failure too, since its banner is on a page the user has
  /// left, lets go of any hold, and goes nowhere: popping then would take the
  /// page beneath with it (#464). By the screen's `dispose` the leave has
  /// ended, so `closeWhenSettled` says nothing more. One already gone hears
  /// no answer here: the screen says it as it closes the bloc.
  ///
  /// With the departures, the screen beneath pops this one, after closing
  /// anything open over it. Without them, the page stays live while a leave
  /// is on its way, so a dialog or a route can be open over it when the
  /// answer lands, and an [HouseholdLeaveOutcome.onBack] that pops would
  /// take whichever is on top. Those go first.
  void _onEnded(BuildContext context, LeaveHouseholdState state) {
    final route = ModalRoute.of(context);
    if (route != null && !route.isActive) {
      widget.say(state);
      _release();
      return;
    }
    if (state.phase != LeavePhase.left) return;

    final departures = widget.departures;
    if (departures != null) {
      widget.say(state);
      // Handed on: the screen that pops this one releases it.
      _holding = false;
      departures.depart(widget.householdId);
      return;
    }
    if (route != null && !route.isCurrent) {
      Navigator.of(context).popUntil((r) => r == route);
    }
    widget.say(state);
    widget.onBack!(context);
  }

  /// Ends this screen's hold, if it still has one.
  void _release() {
    if (!_holding) return;
    _holding = false;
    widget.departures?.release(widget.householdId);
  }
}
