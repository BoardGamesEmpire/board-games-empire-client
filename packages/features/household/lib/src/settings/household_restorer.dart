import 'dart:async';

import 'package:household/l10n/household_localizations.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

/// How a restore of a deleted household ended (#413).
enum HouseholdRestoreResult {
  /// The server restored it. The household list is being read again.
  restored,

  /// The server says it is live already: an earlier restore whose answer was
  /// lost went through. Read as [restored], and the list is read again.
  alreadyLive,

  /// It can no longer be restored: its window has ended, or the person is no
  /// longer one of its owners.
  gone,

  /// Nothing answered: no connection, or it timed out. The restore is not
  /// queued: the person tries again once online.
  offline,

  /// Something answered, but not with a restore: a server error, an expired
  /// session, a refusal with no message of its own.
  failed,

  /// The session it was asked in has ended, so nothing more is done or said
  /// (#694).
  sessionEnded,
}

/// Restores deleted households for one user session (#413).
///
/// The Undo on the "Deleted ‹name›" bar is pressed after the screens that
/// deleted the household have gone, so the request can't belong to them.
/// One of these is registered in the user's session scope instead, and the
/// recently deleted list's rows use it too (#461).
///
/// The restore is sent directly, never through the sync queue (#122). It
/// carries only the household's id, and reads nothing from the cache, which
/// may already have dropped the household (#413).
///
/// It answers for its own session only. The session is asked before the
/// request goes and again when it answers. Once it has ended nothing is
/// sent or refreshed, and the answer is `sessionEnded`, which says nothing
/// to whoever signs in next (#694).
final class HouseholdRestorer {
  HouseholdRestorer({
    required this._remote,
    required this._onChanged,
    required this._sessionIsLive,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.household.restore');

  final HouseholdRemoteDataSource _remote;

  /// Marks the household list stale and reads it again, so a restored
  /// household comes back through the hydrate. Started, never awaited, after
  /// a restore and after an "already live".
  final Future<void> Function() _onChanged;
  final bool Function() _sessionIsLive;
  final BgeLogger _logger;

  final Map<String, Future<HouseholdRestoreResult>> _inFlight = {};

  /// Restores [householdId] and says how it ended.
  ///
  /// One request per household at a time; a second call while one is on
  /// its way returns the same future. Never throws.
  ///
  /// [online] is whether the device has a connection, as the caller knows
  /// it. Without one the answer is `offline` at once and nothing is sent: a
  /// request would only say so once it timed out, which on web takes long
  /// enough to look like nothing happened (#413). A call while one is on its
  /// way still joins that one, whose answer is the real one.
  Future<HouseholdRestoreResult> restore(
    String householdId, {
    bool online = true,
  }) {
    final pending = _inFlight[householdId];
    if (pending != null) return pending;
    if (!online) {
      return Future.value(
        _sessionIsLive()
            ? HouseholdRestoreResult.offline
            : HouseholdRestoreResult.sessionEnded,
      );
    }

    final restoring = _restore(householdId);
    _inFlight[householdId] = restoring;
    // [_restore] never throws, so this adds no error of its own.
    unawaited(restoring.whenComplete(() => _inFlight.remove(householdId)));
    return restoring;
  }

  Future<HouseholdRestoreResult> _restore(String householdId) async {
    if (!_sessionIsLive()) return HouseholdRestoreResult.sessionEnded;

    HouseholdRestoreResult result;
    try {
      await _remote.restoreHousehold(householdId);
      result = HouseholdRestoreResult.restored;
    } on HouseholdAlreadyLiveException {
      result = HouseholdRestoreResult.alreadyLive;
    } on HouseholdNotFoundException {
      result = HouseholdRestoreResult.gone;
    } on HouseholdRemoteTransientException catch (error, stackTrace) {
      // A status means something answered, a server error most often, so
      // "needs a connection" would be wrong. Only a request nothing answered
      // is offline.
      final answered = error.statusCode != null;
      _logger.warn(
        answered
            ? 'Household restore failed with status ${error.statusCode}'
            : 'Household restore got no answer',
        error: error,
        stackTrace: stackTrace,
      );
      result = answered
          ? HouseholdRestoreResult.failed
          : HouseholdRestoreResult.offline;
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Household restore failed',
        error: error,
        stackTrace: stackTrace,
      );
      result = HouseholdRestoreResult.failed;
    }

    // The session may have ended while the request was on its way. Its
    // scope is going, so the list is not read again, and nothing is said.
    if (!_sessionIsLive()) return HouseholdRestoreResult.sessionEnded;

    if (result == HouseholdRestoreResult.restored ||
        result == HouseholdRestoreResult.alreadyLive) {
      unawaited(_refresh());
    }
    return result;
  }

  Future<void> _refresh() async {
    try {
      await _onChanged();
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Household refresh after a restore failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}

/// What to tell the person once a restore of the household called [name] has
/// ended as [result] (#413). Null for an ended session, which says nothing.
///
/// The name comes from the delete, not the cache, which may already have
/// dropped the household.
String? restoreOutcomeMessage(
  HouseholdLocalizations l10n,
  HouseholdRestoreResult result,
  String name,
) => switch (result) {
  HouseholdRestoreResult.restored ||
  HouseholdRestoreResult.alreadyLive => l10n.householdRestoreDone(name),
  HouseholdRestoreResult.gone => l10n.householdRestoreGone(name),
  HouseholdRestoreResult.offline => l10n.householdRestoreOffline,
  HouseholdRestoreResult.failed => l10n.householdRestoreFailed(name),
  HouseholdRestoreResult.sessionEnded => null,
};
