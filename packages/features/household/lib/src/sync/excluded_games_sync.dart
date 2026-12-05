import 'package:household/src/sync/household_refresher.dart';
import 'package:hydration/hydration.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

/// What one pass over a household's excluded games achieved.
enum ExcludedGamesOutcome {
  /// The whole list was read and the cached copy replaced with it.
  refreshed,

  /// The server answered that the viewer is not a member, or that the
  /// household is gone, and the household refresh was asked for. The answer is
  /// read, not a failure: a retry would hear the same.
  gone,

  /// The pass ended before it could write: the read failed, the session could
  /// not be confirmed, the write failed, or the sync was closed. The cached
  /// list is as it was.
  failed,
}

/// One household's pass and the status a screen reads it by.
typedef _HouseholdPass = ({
  HydrationStatus<ExcludedGamesOutcome> status,
  HydratePass<ExcludedGamesOutcome> pass,
});

/// The excluded games passes of one session: one per household, for the
/// member's own "Your sharing" section, which shows the viewer's excluded
/// games from the device (#493).
///
/// `HouseholdHydrateInstaller` registers one in the user's session scope,
/// which closes it when the session ends. It is `HouseholdGamePoolSync`'s
/// counterpart for the viewer's own excluded games, and is shaped like it.
///
/// ## Read on open, not in the hydrate
///
/// It is **not** registered with the `SessionRehydrator`, and nothing runs a
/// pass at sign-in: a member's excluded games are read for a household whose
/// "Your sharing" section is opened, and the section's retry. Offline, it
/// shows what is stored. The section calls [refresh] when it opens **even when
/// the stored list already has rows**: before the first whole read, the list
/// holds only what this device excluded.
///
/// ## One pass and one status per household
///
/// Each household gets its own `HydratePass` and [HydrationStatus], made the
/// first time [watch] or [refresh] names it and kept until [close]. A [refresh]
/// while that household's pass runs joins it. [refreshAfterChange] waits that
/// pass out and runs another instead: the running one may have read the list
/// before the change the caller has just seen land, as a stuck change's
/// discard.
///
/// ## What a pass writes
///
/// The mark of the settled exclusions and restores is read **before** the
/// request, and given to the write with the list, so a list the server
/// answered before a settle that landed here meanwhile cannot undo it (see
/// [CollectionSharingRepository.excludedGamesMark]). A read that completes
/// replaces the household's stored list, as that repository says: a game
/// waiting to be excluded or put back is kept until its change settles. A
/// failed read writes nothing, so the section keeps the last whole copy.
///
/// A viewer who is not a member, or a household that is gone, asks the
/// [HouseholdRefresher] for a household refresh, whose purge removes the
/// household and, by cascade, the viewer's excluded games. This writes nothing
/// itself.
///
/// The pass asks the session's guard before it sends the first request, and
/// the sync asks again (`confirmSession`) before either write, for the
/// reason `HouseholdGamePoolSync` gives. A refused pass writes nothing and
/// reads as failed.
///
/// ## After [close]
///
/// The read takes no cancel token, so a read in flight still comes back after
/// [close]; it writes nothing, and asks for nothing: the repository is
/// disposed with the session, and a write into it would only throw. [refresh]
/// and [refreshAfterChange] then run nothing and return, and [watch]
/// delivers the household's last reading, idle for one it never named, and
/// ends. A [refreshAfterChange] waiting out a pass starts no other.
///
/// ## Reasons
///
/// A reason is the member's own note. Nothing here logs one, nor a game's
/// title: the logs carry counts and ids only.
class ExcludedGamesSync {
  /// `userId` is the session's user, whom `guard` is asked about before a
  /// pass sends its first request. `confirmSession` answers whether the
  /// session is still that user's, asked before each write. No guard and no
  /// `confirmSession`, as on native, is a confirmed session. `households` is
  /// asked to refresh when the viewer is found not to be a member; without
  /// it, nothing is.
  ExcludedGamesSync({
    required this._repository,
    required this._remote,
    required this._userId,
    this._households,
    this._guard,
    this._confirmSession,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.household.excluded_games.sync');

  final CollectionSharingRepository _repository;
  final CollectionSharingRemoteDataSource _remote;
  final String _userId;
  final HouseholdRefresher? _households;
  final SessionIdentityGuard? _guard;
  final Future<bool> Function()? _confirmSession;
  final BgeLogger _logger;

  final Map<String, _HouseholdPass> _passes = {};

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

  /// Reads [householdId]'s excluded games again, or joins the pass running,
  /// and completes when it ends. Never throws: the pass reports failure
  /// through the household's status.
  ///
  /// The status reads running before this returns, so a section that calls it
  /// unawaited and builds at once does not read idle.
  Future<void> refresh(String householdId) async {
    if (_closed) return;
    await _passFor(householdId).pass.run();
  }

  /// Runs a pass over [householdId] that starts after this call, waiting out
  /// the one running, and completes when it ends. Never throws.
  ///
  /// A [close] while it waits starts nothing after the wait.
  Future<void> refreshAfterChange(String householdId) async {
    if (_closed) return;
    // `settled` then `run` rather than `runAfterSettled`, so the close
    // check can sit between the two.
    final pass = _passFor(householdId).pass;
    await pass.settled;
    if (_closed) return;
    await pass.run();
  }

  /// Closes every household's status; a read in flight writes nothing when
  /// it returns. Idempotent; wired as the registration's `dispose:` callback
  /// so the session scope tears it down.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await Future.wait([for (final held in _passes.values) held.status.close()]);
  }

  _HouseholdPass _passFor(String householdId) =>
      _passes.putIfAbsent(householdId, () {
        final status = HydrationStatus<ExcludedGamesOutcome>(
          landed: (outcome) => switch (outcome) {
            ExcludedGamesOutcome.refreshed || ExcludedGamesOutcome.gone => true,
            ExcludedGamesOutcome.failed => false,
          },
        );
        return (
          status: status,
          pass: HydratePass<ExcludedGamesOutcome>(
            feature: 'Excluded games',
            drain: () => _drain(householdId),
            status: status,
            failed: ExcludedGamesOutcome.failed,
            userId: _userId,
            logger: _logger,
            guard: _guard,
            context: {'householdId': householdId},
          ),
        );
      });

  /// One read and its write. Never throws: `HydratePass` would catch it, but
  /// the outcome says which kind of failure it was.
  Future<ExcludedGamesOutcome> _drain(String householdId) async {
    final List<ExcludedGame> games;
    final int mark;
    try {
      // Before the request: a settle that lands while the server answers is
      // then after the mark, and the write leaves what it settled.
      mark = await _repository.excludedGamesMark();
      games = await _remote.fetchExcludedGames(householdId);
    } on CollectionSharingNotMemberException catch (error) {
      if (!await _mayWrite(householdId)) return ExcludedGamesOutcome.failed;
      _logger.info(
        'Excluded games refresh: the server says the viewer is not a member '
        'or the household is gone; asking for a household refresh',
        context: {'householdId': householdId, 'statusCode': error.statusCode},
      );
      await _askForHouseholdRefresh(householdId);
      return ExcludedGamesOutcome.gone;
    } on Object catch (error, stackTrace) {
      // Deliberately `Object`: the read throws `ArgumentError` outside its
      // own taxonomy, and a pass must report failure rather than throw.
      if (_closed) {
        _logger.debug(
          'Excluded games refresh stopped by the session ending',
          context: {'householdId': householdId},
        );
      } else {
        _logger.warn(
          'Excluded games refresh failed to read; keeping the stored list',
          error: error,
          stackTrace: stackTrace,
          context: {'householdId': householdId},
        );
      }
      return ExcludedGamesOutcome.failed;
    }

    if (!await _mayWrite(householdId)) return ExcludedGamesOutcome.failed;

    try {
      await _repository.cacheExcludedGames(
        householdId,
        games,
        settledSince: mark,
      );
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Excluded games refresh could not write; keeping the stored list',
        error: error,
        stackTrace: stackTrace,
        context: {'householdId': householdId, 'games': games.length},
      );
      return ExcludedGamesOutcome.failed;
    }
    return ExcludedGamesOutcome.refreshed;
  }

  /// Asks the household refresh for its pass, whose purge drops a household
  /// the viewer no longer belongs to. Never throws.
  Future<void> _askForHouseholdRefresh(String householdId) async {
    final households = _households;
    if (households == null) return;
    try {
      await households.refreshAfterChange();
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Excluded games refresh could not ask for a household refresh',
        error: error,
        stackTrace: stackTrace,
        context: {'householdId': householdId},
      );
    }
  }

  /// Whether a read that has come back may be acted on: the sync is still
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
        'Excluded games refresh held off: the session could not be checked',
        error: error,
        stackTrace: stackTrace,
        context: {'householdId': householdId},
      );
      return false;
    }
    if (!confirmed) {
      _logger.info(
        'Excluded games refresh stopped: the read came back once the session '
        "could no longer be confirmed as this user's",
        context: {'householdId': householdId},
      );
      return false;
    }
    // The question took a turn, in which the session may have closed.
    return !_closed;
  }
}
