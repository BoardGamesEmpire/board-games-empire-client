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
/// Each says something only when it changes something, and nothing at all
/// once the session's scope has disposed of this: a screen still on its way
/// out can let go after the session has ended.
final class HouseholdDepartures extends ChangeNotifier {
  final Set<String> _held = {};
  final Set<String> _departed = {};
  bool _disposed = false;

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
    super.dispose();
  }
}
