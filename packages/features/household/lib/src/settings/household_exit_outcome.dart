import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/src/bloc/household_detail_bloc.dart';
import 'package:household/src/bloc/household_detail_state.dart';
import 'package:household/src/settings/household_departures.dart';

/// One way out of a household from its settings screen (#1272): Leave
/// (#479) or Delete (#477), as [HouseholdExitOutcome] follows it.
///
/// [bloc] is the screen's own, and the rest read its state: [accepted] from
/// the server's yes until the screen has gone, [busy] while a request is on
/// its way or being cached, and [done] once the cache is written and the
/// person is out. [say] says how it ended, in the screen's words and through
/// its lease (#694).
final class HouseholdExit<S> {
  const HouseholdExit({
    required this.bloc,
    required this.accepted,
    required this.busy,
    required this.done,
    required this.say,
  });

  final StateStreamable<S> bloc;
  final bool Function(S state) accepted;
  final bool Function(S state) busy;
  final bool Function(S state) done;
  final void Function(S state) say;

  /// Whether the server has said yes, so the page is held (#479): it goes on
  /// drawing the household as it last was while the screen pops, rather than
  /// the not-found page the membership gate turns it into. A detail state
  /// that arrives meanwhile is neither drawn nor acted on.
  bool get isAccepted => accepted(bloc.state);

  /// [child] under this exit's two listeners: the server's yes, before the
  /// cache write, and the end, either way.
  ///
  /// Here rather than in [HouseholdExitOutcome], where `S` is not known.
  Widget _listen({
    required void Function(BuildContext context) onAccepted,
    required void Function(
      BuildContext context, {
      required bool done,
      required VoidCallback say,
    })
    onEnded,
    required Widget child,
  }) => BlocListener<StateStreamable<S>, S>(
    bloc: bloc,
    listenWhen: (previous, current) => !accepted(previous) && accepted(current),
    listener: (context, _) => onAccepted(context),
    child: BlocListener<StateStreamable<S>, S>(
      bloc: bloc,
      listenWhen: (previous, current) => busy(previous) && !busy(current),
      listener: (context, state) =>
          onEnded(context, done: done(state), say: () => say(state)),
      child: child,
    ),
  );
}

/// Whether any of [exits] holds the page: see [HouseholdExit.isAccepted].
bool isHouseholdHeld(Iterable<HouseholdExit<Object>> exits) =>
    exits.any((exit) => exit.isAccepted);

/// Says how a Leave or a Delete went, and sees the screen go once one has
/// gone through (#479, #477). On the route's way out, says how either ended,
/// and goes nowhere (#464).
///
/// The one departure path for both of [exits], so a leave and a delete hold,
/// say and go alike. Above the page rather than in the rows, so it happens
/// even when a row has gone from under its request: a hydrate that read the
/// list after the server let the person go turns the page into the not-found
/// one while the answer is on its way. The hold then keeps that page drawn
/// until the screen has gone.
///
/// The words are the screen's, through each exit's [HouseholdExit.say],
/// which also words an answer that lands after the screen has gone (#464).
/// So is the household's name they use, which this keeps current through
/// [onDrawn].
///
/// ## How the screen goes (#1272)
///
/// With the session's [departures], the screen beneath it, the household's
/// own, pops this one with itself. Once the server says yes with the route
/// still up, this holds [householdId] there, so the screen beneath draws the
/// household as it was while the cache write takes it away. Once the person
/// is out, it says so and departs the household, and goes nowhere itself. A
/// hold is released when the route is on its way out by the time the exit
/// ends, and when the screen goes without a departure, as Back between the
/// yes and the cache write has it. Once departed, the hold is the popping
/// screen's to release.
///
/// Without [departures], [onBack] takes the screen away instead.
class HouseholdExitOutcome extends StatefulWidget {
  const HouseholdExitOutcome({
    required this.householdId,
    required this.exits,
    required this.onDrawn,
    required this.child,
    this.departures,
    this.onBack,
    super.key,
  }) : assert(
         departures != null || onBack != null,
         'The screen needs a way to go once the person is out.',
       );

  /// The household the screen was opened for, as [departures] knows it.
  final String householdId;

  /// The ways out the screen offers. The same blocs, in the same order, on
  /// every build.
  final List<HouseholdExit<Object>> exits;

  /// The session's households on their way out. With them, the screen
  /// beneath pops this one, and [onBack] is never called after an exit.
  final HouseholdDepartures? departures;

  /// Where the screen goes once the person is out, without [departures].
  final void Function(BuildContext context)? onBack;

  /// Given each household state the page draws, from the one it is first
  /// built with, but none while it is held: the name in the snack bar is
  /// the household as the page last drew it.
  final void Function(HouseholdDetailState state) onDrawn;

  final Widget child;

  @override
  State<HouseholdExitOutcome> createState() => _HouseholdExitOutcomeState();
}

class _HouseholdExitOutcomeState extends State<HouseholdExitOutcome> {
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
    var child = widget.child;
    for (final exit in widget.exits.reversed) {
      child = exit._listen(
        onAccepted: _onAccepted,
        onEnded: _onEnded,
        child: child,
      );
    }
    return BlocListener<HouseholdDetailBloc, HouseholdDetailState>(
      // Not while the page is held, which draws none of them.
      listenWhen: (_, _) => !isHouseholdHeld(widget.exits),
      listener: (_, state) => widget.onDrawn(state),
      child: child,
    );
  }

  /// Holds the household in the departures while the route is still up,
  /// whatever is open over it: the screen beneath pops that too. A route on
  /// its way out holds nothing, since the user has already gone.
  void _onAccepted(BuildContext context) {
    final departures = widget.departures;
    final route = ModalRoute.of(context);
    if (departures == null || (route != null && !route.isActive)) return;
    _holding = true;
    departures.hold(widget.householdId);
  }

  /// Once the person is out ([done]), says so, then sees the screen go.
  /// [say] uses the messenger above the route, so the snack bar shows on the
  /// page beneath. A refusal or a failure is the banner's to show.
  ///
  /// A route already on its way out, by its back button say, says how the
  /// exit ended, a failure too, since its banner is on a page the user has
  /// left, lets go of any hold, and goes nowhere: popping then would take the
  /// page beneath with it (#464). By the screen's `dispose` the exit has
  /// ended, so `closeWhenSettled` says nothing more. One already gone hears
  /// no answer here: the screen says it as it closes the bloc.
  ///
  /// With the departures, the screen beneath pops this one, after closing
  /// anything open over it. Without them, the page stays live while a
  /// request is on its way, so a dialog or a route can be open over it when
  /// the answer lands, and an [HouseholdExitOutcome.onBack] that pops would
  /// take whichever is on top. Those go first.
  void _onEnded(
    BuildContext context, {
    required bool done,
    required VoidCallback say,
  }) {
    final route = ModalRoute.of(context);
    if (route != null && !route.isActive) {
      say();
      _release();
      return;
    }
    if (!done) return;

    final departures = widget.departures;
    if (departures != null) {
      say();
      // Handed on: the screen that pops this one releases it.
      _holding = false;
      departures.depart(widget.householdId);
      return;
    }
    if (route != null && !route.isCurrent) {
      Navigator.of(context).popUntil((r) => r == route);
    }
    say();
    widget.onBack!(context);
  }

  /// Ends this screen's hold, if it still has one.
  void _release() {
    if (!_holding) return;
    _holding = false;
    widget.departures?.release(widget.householdId);
  }
}
