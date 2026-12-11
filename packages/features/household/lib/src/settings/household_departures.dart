import 'package:flutter/foundation.dart';

/// Households whose screens hold their last drawing while a Leave or
/// Delete takes them away (#1272). One per user session.
///
/// Leave and Delete are on the household settings screen, above the
/// household's own screen, and both go once the person has left or deleted
/// the household. The settings screen tells the screens beneath it through
/// this:
///
/// - [hold], once the server has said yes while the settings screen is still
///   up. A screen showing the household goes on drawing it as it last was,
///   rather than the not-found page the cache write is about to turn it into,
///   so nothing flashes on the way out.
/// - [depart], once the cache is written. The screens showing the household
///   may go.
/// - [release], once the hold is over: by the screen that pops the rest,
///   after a departure, or by the settings screen as it goes without one, as
///   Back between the two does. Every hold is released by the time the screen
///   that owns it is gone.
///
/// It also knows which households have a Leave or a Delete on its way, from
/// [startExit] until [endExit]. A settings screen the person went Back from
/// leaves its request running, and a settings screen opened again for the
/// household disables both rows until it is answered. Otherwise the second
/// request would race the first, and the first one's late answer could
/// replace the second one's bar and its Undo (#477). These changes are told
/// to [exits]' listeners, not to this one's.
///
/// Each says something only when it changes something, and nothing at all
/// once the session's scope has disposed of this: a screen still on its way
/// out can let go after the session has ended.
final class HouseholdDepartures extends ChangeNotifier {
  final Set<String> _held = {};
  final Set<String> _departed = {};

  /// How many requests to take each household away are on their way.
  final Map<String, int> _exiting = {};
  final _Exits _exits = _Exits();
  bool _disposed = false;

  /// Notifies as [isExiting] changes for any household. Apart from this
  /// one's own listeners, which hear only of holds and departures, so a
  /// request going and answering doesn't rebuild the screens that hold.
  Listenable get exits => _exits;

  /// Whether a Leave or a Delete of [householdId] is on its way, from any
  /// settings screen: from [startExit] until its [endExit].
  bool isExiting(String householdId) => _exiting.containsKey(householdId);

  /// A Leave or a Delete of [householdId] has been sent. Each is ended by
  /// one [endExit].
  void startExit(String householdId) {
    if (_disposed) return;
    final count = _exiting[householdId] ?? 0;
    _exiting[householdId] = count + 1;
    if (count == 0) _exits.changed();
  }

  /// A request [startExit] counted has been answered, or its bloc closed.
  void endExit(String householdId) {
    if (_disposed) return;
    final count = _exiting[householdId];
    if (count == null) return;
    if (count > 1) {
      _exiting[householdId] = count - 1;
      return;
    }
    _exiting.remove(householdId);
    _exits.changed();
  }

  /// Whether a screen showing [householdId] is to hold its last drawing:
  /// from [hold] until [release].
  bool isHeld(String householdId) => _held.contains(householdId);

  /// Whether a screen showing [householdId] is to go: from [depart] until
  /// [release].
  bool hasDeparted(String householdId) => _departed.contains(householdId);

  /// The server has said yes to taking [householdId] away, and the settings
  /// screen is still up.
  void hold(String householdId) {
    if (_disposed || !_held.add(householdId)) return;
    notifyListeners();
  }

  /// The cache is written: the screens showing [householdId] may go.
  void depart(String householdId) {
    if (_disposed || !_departed.add(householdId)) return;
    notifyListeners();
  }

  /// Ends the hold on [householdId], with or without a departure.
  void release(String householdId) {
    if (_disposed) return;
    final held = _held.remove(householdId);
    final departed = _departed.remove(householdId);
    if (held || departed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _exits.dispose();
    super.dispose();
  }
}

/// [HouseholdDepartures.exits].
final class _Exits extends ChangeNotifier {
  void changed() => notifyListeners();
}
