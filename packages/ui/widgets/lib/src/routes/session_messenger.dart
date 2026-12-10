import 'dart:async';

import 'package:flutter/material.dart';

import 'package:ui/src/banners/bge_snack_bars.dart';

/// Says a screen's outcomes in SnackBars on the messenger above its route,
/// while the user session the screen was opened in is live (#464, #694).
///
/// A screen that saves and then leaves makes one when it makes its bloc,
/// asking the lease it took then, and says every bar through [say]: its
/// listener's, and the late one `closeWhenSettled` says once the screen has
/// gone. One guard serves every path, so no path can say a bar the others
/// would have kept back.
///
/// The session is asked even while the screen is mounted. The shell ends a
/// session in the same turn it routes away, and a leaving route stays mounted
/// through its exit transition, so a bar said then without asking would
/// reach the next account (#694).
///
/// A bar said while the session was live is hidden when it ends. A bar with
/// an action, such as a delete's Undo, stays until someone acts on it (#413),
/// and one without stays for its few seconds, so without this either would
/// still be up, naming the last account's data, for whoever signs in next.
/// Only the bar this said is hidden, never one shown after it. One still
/// coming in, or waiting behind another, is hidden once it is up.
///
/// `ui` depends on neither the lease nor bloc, so the lease comes in as
/// callbacks: `sessionIsLive`, and `sessionEnded`, which gives the future
/// that completes when the session a bar is said in ends. Both are required,
/// so no screen can say a bar that outlives its session.
final class SessionMessenger {
  SessionMessenger({
    required this._sessionIsLive,
    required this._sessionEnded,
  });

  final bool Function() _sessionIsLive;
  final Future<void> Function() _sessionEnded;

  ScaffoldMessengerState? _messenger;

  /// The bars said and not let go, by the `ended` of the session each was
  /// said in. One listener for each session rather than each bar: an
  /// unscoped lease's session never ends, and a listener per bar would keep
  /// every bar said in it. A session's entry goes once it has ended.
  final Map<Future<void>, Set<_SessionBar>> _showing = {};

  /// The last bar said on each messenger, by any [SessionMessenger]. The next
  /// one said there lets it go: its replace hides the one in front and drops
  /// the rest from the queue, so a session's end has nothing left to hide,
  /// and a dropped bar never completes its `closed`, which is the only other
  /// thing that lets a bar go.
  ///
  /// Held weakly. A replace said straight on the messenger, not through
  /// this, drops a bar waiting in the queue just the same, and nothing here
  /// hears of it. A strong hold would keep that bar, and the screen its
  /// action calls back into, for as long as the app's messenger lives. Held
  /// weakly, it goes with its session's entry in [_showing]. A bar that can
  /// still come in is reachable through the messenger's queue anyway.
  static final Expando<WeakReference<_SessionBar>> _lastOn = Expando(
    'SessionMessenger last bar',
  );

  /// How many bars this holds for their sessions' ends, and for how many
  /// sessions, for a test that checks it lets them go.
  @visibleForTesting
  ({int bars, int sessions}) get debugHeld => (
    bars: _showing.values.fold(0, (count, bars) => count + bars.length),
    sessions: _showing.length,
  );

  /// Takes the messenger above [context]. Called from the screen's
  /// `didChangeDependencies`, while it is mounted: a save that settles after
  /// the screen has gone is said on this messenger, and `dispose` can't look
  /// it up.
  void attach(BuildContext context) {
    _messenger = ScaffoldMessenger.of(context);
  }

  /// Says [message] through `replaceSnackBar`, with its [action] and
  /// [duration]. Nothing when there is no message, no messenger has been
  /// attached or it is no longer mounted, or the session has ended.
  ///
  /// The bar is hidden when the session ends: see the class doc.
  void say(String? message, {SnackBarAction? action, Duration? duration}) {
    final messenger = _messenger;
    if (message == null ||
        messenger == null ||
        !messenger.mounted ||
        !_sessionIsLive()) {
      return;
    }
    // Asked before the bar is shown, so it names the session the bar is
    // said in, even if the screen takes another lease later.
    final ended = _sessionEnded();
    _lastOn[messenger]?.target?.release();
    final bar = _SessionBar(messenger);
    bar.controller = messenger.replaceSnackBar(
      message,
      action: action,
      duration: duration,
      onVisible: bar.cameIn,
    );
    _lastOn[messenger] = WeakReference(bar);
    // The listener takes the map, never this: the session's `ended` outlives
    // the screen, and this holds the screen's callbacks, which would keep
    // every screen that said a bar until the session ends.
    final showing = _showing;
    bar.holdIn(
      showing.putIfAbsent(ended, () {
        final bars = <_SessionBar>{};
        unawaited(
          ended.then((_) {
            showing.remove(ended);
            for (final bar in [...bars]) {
              bar.sessionEnded();
            }
          }),
        );
        return bars;
      }),
    );
    unawaited(
      bar.controller.closed.then((_) {
        bar
          ..closed = true
          ..release();
      }),
    );
  }
}

/// One bar a [SessionMessenger] said, and what it needs to hide it, and only
/// it, once its session has ended.
///
/// A bar that has come in is at the front of the messenger's queue until it
/// goes, and only its controller's `close` may be called then: called once
/// it has left the front, it would hide the bar after it, or fail the
/// messenger's assert in debug. The bar leaves the front before its `closed`
/// tells anyone: the frame that ends its exit takes it off and moves the next
/// bar up, and `closed` completes in a microtask after, or, with a screen
/// reader on, a replace takes it off at once and completes `closed` in that
/// same call. So the close waits for a timer, which runs after every
/// microtask of the turn: by then a bar that has left the front has heard
/// that it is `closed`, and is left alone. One that has not come in yet waits
/// until it has; one dropped from the queue never comes in, and is let go
/// when the next bar is said through a [SessionMessenger] on its messenger,
/// or when its session ends, whichever is first.
final class _SessionBar {
  _SessionBar(this._messenger);

  final ScaffoldMessengerState _messenger;
  late final ScaffoldFeatureController<SnackBar, SnackBarClosedReason>
  controller;

  bool _up = false;
  bool _ended = false;
  bool _hiding = false;
  bool _released = false;
  bool closed = false;

  /// The sets that hold this bar, which [release] takes it out of.
  final List<Set<_SessionBar>> _heldIn = [];

  void holdIn(Set<_SessionBar> bars) {
    bars.add(this);
    _heldIn.add(bars);
  }

  /// Lets the bar go: it has closed, or a later bar's replace has taken it
  /// out of the messenger's hands. Nothing hides it after this.
  void release() {
    _released = true;
    for (final bars in _heldIn) {
      bars.remove(this);
    }
    _heldIn.clear();
  }

  /// [SnackBar.onVisible], called once per Scaffold showing it.
  void cameIn() {
    _up = true;
    if (_ended) _hide();
  }

  void sessionEnded() {
    if (_released) return;
    _ended = true;
    if (_up) _hide();
  }

  /// After a timer, not in a microtask: see the class doc. Never inside the
  /// messenger's own animation callback that [cameIn] runs in either: with a
  /// screen reader on, the bar goes at once, which rebuilds the messenger.
  void _hide() => Timer.run(() {
    if (_hiding || closed || _released || !_messenger.mounted) return;
    _hiding = true;
    controller.close();
  });
}
