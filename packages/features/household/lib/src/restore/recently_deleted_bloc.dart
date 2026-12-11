import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/src/restore/recently_deleted_event.dart';
import 'package:household/src/restore/recently_deleted_state.dart';
import 'package:household/src/settings/household_restorer.dart';
import 'package:invites/invites.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

/// Drives the Recently deleted list (#461): the deleted households the user
/// can still restore, read from the server, and the restore on each row.
///
/// ## Read on demand, never cached
///
/// The list is read from the server when the page opens, page by page,
/// newest first as the server lists them. Its rows are never written into
/// the household cache, where they would look live, and a household missing
/// from it is never purged (#413). So this bloc takes no repository at all:
/// a restored household comes back through the refresh the session's
/// [HouseholdRestorer] starts, which reads the households the server says
/// are live.
///
/// A read that nothing answered, offline or timed out, is
/// [RecentlyDeletedOffline], never an empty list: an empty page says there
/// is nothing to restore. A read the server answered with an error is
/// [RecentlyDeletedFailed].
///
/// ## Pages
///
/// The rows and their pages follow the invite lists' [InvitePages]: of two
/// overlapping reads the one asked for last stands, and More asks for the
/// page holding the first row not shown yet, so a row a restore took away
/// moves no row past it. A restore that empties the rows shown while the
/// server has more reads on, rather than saying there is nothing. A More
/// that failed leaves the rows shown and says so, until More is asked for
/// again or the list is read again.
///
/// ## Restoring
///
/// Each row's restore goes through the session's [HouseholdRestorer],
/// directly, never queued (#122), one request per row at a time. While it is
/// on its way the row is busy. Then:
///
/// - restored, or already live: the row leaves the list, which the server's
///   would too, and the outcome says the household is back;
/// - gone, its window ended or its owner changed: the row leaves the list,
///   which the server's has, and the outcome says so;
/// - offline or failed: the row stays, to be tried again, and the outcome
///   says why;
/// - the session ended: nothing more is shown or said (#694).
///
/// Each answer is a new [RecentlyDeletedOutcome], so the same answer twice is
/// said twice. Every state carries the last one, so an answer that lands
/// after a read failed and took the rows away is still said.
class RecentlyDeletedBloc
    extends Bloc<RecentlyDeletedEvent, RecentlyDeletedState> {
  RecentlyDeletedBloc({
    required HouseholdRemoteDataSource remote,
    required this._restorer,
    int pageSize = defaultPageSize,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.household.recently_deleted'),
       super(const RecentlyDeletedLoading()) {
    _pages = InvitePages<RestorableHousehold>(
      fetch: (page, limit) =>
          remote.fetchRestorableHouseholds(page: page, limit: limit),
      idOf: (row) => row.household.household.id,
      pageSize: pageSize,
      logger: _logger,
    );
    on<RecentlyDeletedLoadRequested>((_, emit) => _load(emit));
    on<RecentlyDeletedMoreRequested>(_onMoreRequested);
    on<RecentlyDeletedRestoreRequested>(_onRestoreRequested);
    on<RecentlyDeletedOutcomeDismissed>(_onOutcomeDismissed);
  }

  /// Rows per page: the invite lists' page.
  static const int defaultPageSize = 25;

  final HouseholdRestorer _restorer;
  final BgeLogger _logger;

  late final InvitePages<RestorableHousehold> _pages;

  /// Ids of the rows whose restore is on its way.
  final Set<String> _busy = {};

  /// How the last restore ended, until dismissed or replaced.
  RecentlyDeletedOutcome? _outcome;

  /// Whether the last More failed.
  bool _moreFailed = false;

  final StreamController<RecentlyDeletedOutcome?> _answers =
      StreamController<RecentlyDeletedOutcome?>.broadcast();

  /// Whether a restore is on its way.
  bool get restoring => _busy.isNotEmpty;

  /// Whether a read of the list's first page is on its way.
  bool get reading => _pages.reading;

  /// Each restore's answer, as it lands: its outcome, or null for one asked
  /// in a session that has ended, which says nothing. [restoring] already
  /// counts it as done.
  ///
  /// For the page that is gone while a restore is on its way, which says the
  /// answers that land then and closes this once none is left (#464). The
  /// rows may be gone by then, after a read that failed, and with them every
  /// state that would carry the answer.
  Stream<RecentlyDeletedOutcome?> get restoreAnswers => _answers.stream;

  Future<void> _load(Emitter<RecentlyDeletedState> emit) async {
    _moreFailed = false;
    if (_pages.rows == null) emit(RecentlyDeletedLoading(outcome: _outcome));
    try {
      if (!await _pages.load()) return;
    } on HouseholdRemoteTransientException catch (error, stackTrace) {
      // A status means something answered, a server error most often; only
      // a read nothing answered needs a connection.
      final answered = error.statusCode != null;
      _logger.warn(
        answered
            ? 'Recently deleted read failed with status ${error.statusCode}'
            : 'Recently deleted read got no answer',
        error: error,
        stackTrace: stackTrace,
      );
      emit(
        answered
            ? RecentlyDeletedFailed(outcome: _outcome)
            : RecentlyDeletedOffline(outcome: _outcome),
      );
      return;
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Recently deleted read failed',
        error: error,
        stackTrace: stackTrace,
      );
      emit(RecentlyDeletedFailed(outcome: _outcome));
      return;
    }
    _show(emit);
    if (_pages.moreWaiting && !isClosed) {
      add(const RecentlyDeletedMoreRequested());
    } else {
      _readOnIfEmptied();
    }
  }

  Future<void> _onMoreRequested(
    RecentlyDeletedMoreRequested event,
    Emitter<RecentlyDeletedState> emit,
  ) async {
    _moreFailed = false;
    // A More that failed says so and leaves Show more to try again, rather
    // than asking again by itself.
    final failure = await _pages.more(() => _show(emit));
    if (failure == null) {
      _readOnIfEmptied();
    } else {
      _moreFailed = true;
      _show(emit);
    }
  }

  Future<void> _onRestoreRequested(
    RecentlyDeletedRestoreRequested event,
    Emitter<RecentlyDeletedState> emit,
  ) async {
    final id = event.householdId;
    final row = _pages.rows
        ?.where((row) => row.household.household.id == id)
        .firstOrNull;
    if (row == null || _busy.contains(id)) return;

    _busy.add(id);
    _show(emit);
    final mark = _pages.actionMark;

    final result = await _restorer.restore(id);

    _busy.remove(id);
    var readAgain = false;
    final leaves = switch (result) {
      HouseholdRestoreResult.restored ||
      HouseholdRestoreResult.alreadyLive ||
      HouseholdRestoreResult.gone => true,
      HouseholdRestoreResult.offline ||
      HouseholdRestoreResult.failed ||
      HouseholdRestoreResult.sessionEnded => false,
    };
    if (leaves) {
      // Off the server's list too, so off this one: a read under way, or a
      // More out meanwhile, may have missed that, and the list is read
      // again.
      readAgain = _pages.settle(id, row, mark, admits: (_) => false);
    }
    final outcome = result == HouseholdRestoreResult.sessionEnded
        ? null
        : RecentlyDeletedOutcome(
            result: result,
            name: row.household.household.name,
          );
    if (outcome != null) _outcome = outcome;
    _show(emit);
    if (!_answers.isClosed) _answers.add(outcome);

    if (readAgain && !isClosed) {
      add(const RecentlyDeletedLoadRequested());
    } else {
      _readOnIfEmptied();
    }
  }

  void _onOutcomeDismissed(
    RecentlyDeletedOutcomeDismissed event,
    Emitter<RecentlyDeletedState> emit,
  ) {
    if (_outcome == null) return;
    _outcome = null;
    _show(emit);
  }

  /// Asks for more when restores have emptied the rows shown and the server
  /// has more, so the page shows those rather than saying there is nothing.
  void _readOnIfEmptied() {
    final rows = _pages.rows;
    if (rows != null &&
        rows.isEmpty &&
        _pages.hasMore &&
        !_pages.loadingMore &&
        !isClosed) {
      add(const RecentlyDeletedMoreRequested());
    }
  }

  @override
  Future<void> close() async {
    await _answers.close();
    return super.close();
  }

  /// Shows the rows and how the last restore ended. With no rows, after a
  /// read that failed or before the first answered, the state shown stays,
  /// saying the outcome.
  void _show(Emitter<RecentlyDeletedState> emit) {
    final rows = _pages.rows;
    if (rows != null) {
      emit(
        RecentlyDeletedReady(
          rows: rows,
          hasMore: _pages.hasMore,
          loadingMore: _pages.loadingMore,
          moreFailed: _moreFailed,
          busy: {..._busy},
          outcome: _outcome,
        ),
      );
      return;
    }
    switch (state) {
      case RecentlyDeletedLoading():
        emit(RecentlyDeletedLoading(outcome: _outcome));
      case RecentlyDeletedOffline():
        emit(RecentlyDeletedOffline(outcome: _outcome));
      case RecentlyDeletedFailed():
        emit(RecentlyDeletedFailed(outcome: _outcome));
      case RecentlyDeletedReady():
        // A read failed and took the rows away; its state, about to be
        // emitted, carries the outcome.
        break;
    }
  }
}
