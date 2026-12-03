import 'dart:async';

import 'package:hydration/hydration.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

/// What one pass over a household's game pool achieved.
enum GamePoolOutcome {
  /// The whole game pool was read and the cached copy replaced with it.
  refreshed,

  /// The server answered that the household is gone, and its cached game pool
  /// was cleared. The answer is read, not a failure: a retry would hear the
  /// same.
  gone,

  /// The pass ended before it could write: the read failed, the session could
  /// not be confirmed, the write failed, or the sync was closed. The cached
  /// game pool is as it was.
  failed,
}

/// One household's pass and the status a screen reads it by.
typedef _HouseholdPass = ({
  HydrationStatus<GamePoolOutcome> status,
  HydratePass<GamePoolOutcome> pass,
});

/// The game pool passes of one session: one per household, for the page that
/// shows a household's game pool from the cache (#492).
///
/// `HouseholdHydrateInstaller` registers one in the user's session scope,
/// which closes it when the session ends. The same instance is the
/// [GamePoolRefresher] the sync queue's sender asks once a sharing change has
/// landed (#493).
///
/// ## Read on open, not in the hydrate
///
/// Like `HouseholdEventsSync`, it is **not** registered with the
/// `SessionRehydrator`, and nothing runs a pass at sign-in. A household's game
/// pool is read whole, every page, for a household the user may never open;
/// only the household screen's Games entry, when it is shown, and the game
/// pool page's open and its retry call [refresh]. Offline, both show what is
/// cached.
///
/// ## One pass and one status per household
///
/// Each household gets its own `HydratePass` and [HydrationStatus], made the
/// first time [watch] or [refresh] names it and kept until [close]. A [refresh]
/// while that household's pass runs joins it, which is what a retry pressed
/// during the open's pass wants. [refreshAfterChange] waits that pass out and
/// runs another instead: the running one may have read the game pool before the
/// change the caller has just seen land.
///
/// ## What a pass writes
///
/// A read that completes replaces the household's cached game pool, in one
/// transaction. A household found gone clears that household's cached game
/// pool and nothing more: the cached household and its members go with the
/// household repository's own purge, and the next successful read restores a
/// game pool the server's answer wrongly cleared (see
/// [HouseholdRemoteDataSource.fetchGamePool]). A failed read writes nothing,
/// so the page keeps showing the last whole copy.
///
/// The pass asks the session's guard before it sends the first request, and
/// the sync asks again (`confirmSession`) before either write, for the
/// reason `HouseholdHydrator` gives: on web another tab can move the shared
/// cookie to another user, and a game pool read then is that user's, which
/// the rows carry nothing to tell. The first question keeps a request from
/// going out under that cookie at all. A refused pass writes nothing and
/// reads as failed.
///
/// ## After [close]
///
/// [close] completes the `cancelled` future given to the read in flight, so
/// the next page is not sent, and a read that comes back anyway writes nothing:
/// the repository is disposed with the session, and a write into it would
/// only throw. [refresh] and [refreshAfterChange] then run nothing and
/// return, and [watch] delivers the household's last reading, idle for one it
/// never named, and ends. A [refreshAfterChange] waiting out a pass starts no
/// other.
class HouseholdGamePoolSync implements GamePoolRefresher {
  /// `userId` is the session's user, whom `guard` is asked about before a
  /// pass sends its first request. `confirmSession` answers whether the
  /// session is still that user's, asked before each write. No guard and no
  /// `confirmSession`, as on native, is a confirmed session.
  HouseholdGamePoolSync({
    required this._repository,
    required this._remote,
    required this._userId,
    this._guard,
    this._confirmSession,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.household.game_pool.sync');

  final HouseholdGamePoolRepository _repository;
  final HouseholdRemoteDataSource _remote;
  final String _userId;
  final SessionIdentityGuard? _guard;
  final Future<bool> Function()? _confirmSession;
  final BgeLogger _logger;

  final Map<String, _HouseholdPass> _passes = {};

  /// Completes on [close], stopping the read in flight before its next page.
  final Completer<void> _closing = Completer<void>();

  bool _closed = false;

  /// [householdId]'s current reading, then every change, as
  /// [HydrationStatus.watch] gives them. Idle until its first [refresh].
  Stream<Hydration> watch(String householdId) {
    if (_closed) {
      return _passes[householdId]?.status.watch() ??
          Stream.value(const Hydration());
    }
    return _passFor(householdId).status.watch();
  }

  /// Reads [householdId]'s game pool again, or joins the pass running, and
  /// completes when it ends. Never throws: the pass reports failure through
  /// the household's status.
  ///
  /// The status reads running before this returns, so a page that calls it
  /// unawaited and builds at once does not read idle.
  Future<void> refresh(String householdId) async {
    if (_closed) return;
    await _passFor(householdId).pass.run();
  }

  /// Runs a pass over [householdId] that starts after this call, waiting out
  /// the one running, and completes when it ends. Never throws.
  ///
  /// A [close] while it waits starts nothing after the wait.
  @override
  Future<void> refreshAfterChange(String householdId) async {
    if (_closed) return;
    // `settled` then `run` rather than `runAfterSettled`, so the close
    // check can sit between the two.
    final pass = _passFor(householdId).pass;
    await pass.settled;
    if (_closed) return;
    await pass.run();
  }

  /// Stops the read in flight, and closes every household's status.
  /// Idempotent; wired as the registration's `dispose:` callback so the
  /// session scope tears it down.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _closing.complete();
    await Future.wait([for (final held in _passes.values) held.status.close()]);
  }

  _HouseholdPass _passFor(String householdId) =>
      _passes.putIfAbsent(householdId, () {
        final status = HydrationStatus<GamePoolOutcome>(
          landed: (outcome) => switch (outcome) {
            GamePoolOutcome.refreshed || GamePoolOutcome.gone => true,
            GamePoolOutcome.failed => false,
          },
        );
        return (
          status: status,
          pass: HydratePass<GamePoolOutcome>(
            feature: 'Household game pool',
            drain: () => _drain(householdId),
            status: status,
            failed: GamePoolOutcome.failed,
            userId: _userId,
            logger: _logger,
            guard: _guard,
            context: {'householdId': householdId},
          ),
        );
      });

  /// One read and its write. Never throws: `HydratePass` would catch it, but
  /// the outcome says which kind of failure it was.
  Future<GamePoolOutcome> _drain(String householdId) async {
    final List<GamePoolGame> games;
    try {
      games = await _remote.fetchGamePool(
        householdId,
        cancelled: _closing.future,
      );
    } on HouseholdNotFoundException catch (error) {
      if (!await _mayWrite(householdId)) return GamePoolOutcome.failed;
      try {
        await _repository.clearGamePool(householdId);
      } on Object catch (clearError, clearStackTrace) {
        _logger.warn(
          'Game pool refresh found the household gone but could not clear '
          'its cached game pool',
          error: clearError,
          stackTrace: clearStackTrace,
          context: {'householdId': householdId},
        );
        return GamePoolOutcome.failed;
      }
      _logger.info(
        'Game pool refresh: the server says the household is gone; cleared '
        'its cached game pool',
        context: {'householdId': householdId, 'statusCode': error.statusCode},
      );
      return GamePoolOutcome.gone;
    } on Object catch (error, stackTrace) {
      // Deliberately `Object`: the read throws `ArgumentError` outside its
      // own taxonomy, and a pass must report failure rather than throw.
      if (_closed) {
        _logger.debug(
          'Game pool refresh stopped by the session ending',
          context: {'householdId': householdId},
        );
      } else {
        _logger.warn(
          'Game pool refresh failed to read; keeping the cached game pool',
          error: error,
          stackTrace: stackTrace,
          context: {'householdId': householdId},
        );
      }
      return GamePoolOutcome.failed;
    }

    if (!await _mayWrite(householdId)) return GamePoolOutcome.failed;

    try {
      await _repository.replaceGamePool(householdId, games);
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Game pool refresh could not write; keeping the cached game pool',
        error: error,
        stackTrace: stackTrace,
        context: {'householdId': householdId, 'games': games.length},
      );
      return GamePoolOutcome.failed;
    }
    return GamePoolOutcome.refreshed;
  }

  /// Whether a read that has come back may be written: the sync is still
  /// open, and the session is still this user's.
  Future<bool> _mayWrite(String householdId) async {
    if (_closed) return false;
    final confirm = _confirmSession;
    if (confirm == null) return true;

    final bool confirmed;
    try {
      confirmed = await confirm();
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Game pool refresh held off: the session could not be checked',
        error: error,
        stackTrace: stackTrace,
        context: {'householdId': householdId},
      );
      return false;
    }
    if (!confirmed) {
      _logger.info(
        'Game pool refresh stopped: the read came back once the session '
        "could no longer be confirmed as this user's",
        context: {'householdId': householdId},
      );
      return false;
    }
    // The question took a turn, in which the session may have closed.
    return !_closed;
  }
}
