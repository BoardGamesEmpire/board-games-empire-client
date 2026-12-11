import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/src/bloc/delete_household_event.dart';
import 'package:household/src/bloc/delete_household_state.dart';
import 'package:household/src/bloc/household_member_actions_state.dart';
import 'package:interfaces/repositories.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

/// Deletes a household the signed-in person owns (#477).
///
/// The request goes straight to the server, never through the sync queue
/// (#122). The answer to a 200 is the deleted household, and the cache write
/// removes only the person's own membership row, so the household disappears
/// behind the repository's membership gate, as after a leave (#479).
/// [_onChanged] then marks the household list stale and reads it again. A
/// restore comes back through the normal hydrate (#413).
///
/// ## Answers
///
/// | Answer | Cache | Phase | Refresh |
/// |---|---|---|---|
/// | 200 | the person's own row deleted | deleting, then deleted | started |
/// | An enveloped 404 | untouched | idle, gone | started |
/// | A refusal (see below) | untouched | idle, refused | started |
/// | Transient | untouched | idle, failed | none |
/// | Anything else | untouched | idle, failed | started |
///
/// A refusal is a [HouseholdRemotePermanentException] with a 4xx: a 400, an
/// enveloped 403 or another 4xx. A 2xx whose body can't be read is permanent
/// too, but no refusal: something other than the API, such as a captive
/// portal, may have answered it, so it says nothing about who may delete,
/// and it is failed, as anything else is.
///
/// The phase is deleting from the moment the server says yes until the cache
/// write ends, so the screen is held from popping before the household goes
/// from under it. A request while one is sending or accepted is dropped, so a
/// double tap sends one.
///
/// The bloc outlives its screen when the screen is closed with
/// `closeWhenSettled`, so an answer that lands after the person went is still
/// cached and refreshed (#746).
class DeleteHouseholdBloc
    extends Bloc<DeleteHouseholdEvent, DeleteHouseholdState> {
  DeleteHouseholdBloc({
    required this._remote,
    required this._repository,
    required this._onChanged,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.household.delete'),
       super(const DeleteHouseholdState()) {
    // The default transformer: the guard in [_onRequested] drops the second
    // request, and it needs to see the first one's state.
    on<DeleteHouseholdRequested>(_onRequested);
    on<DeleteHouseholdFailureDismissed>(_onFailureDismissed);
  }

  final HouseholdRemoteDataSource _remote;
  final HouseholdRepository _repository;

  /// Marks the household list stale and reads it again. Started, never
  /// awaited, after every answer but a transient failure.
  final Future<void> Function() _onChanged;
  final BgeLogger _logger;

  Future<void> _onRequested(
    DeleteHouseholdRequested event,
    Emitter<DeleteHouseholdState> emit,
  ) async {
    // Checked and marked before anything is awaited, so a second request,
    // handled while this one waits, finds it busy.
    if (state.busy || state.accepted) return;
    // The last failure described another request, so it goes.
    emit(const DeleteHouseholdState(phase: DeletePhase.sending));

    final HouseholdDeletion deletion;
    try {
      deletion = await _remote.deleteHousehold(event.householdId);
    } on HouseholdNotFoundException catch (error) {
      _startRefresh();
      emit(_failed(HouseholdMemberActionResult.gone, error));
      return;
    } on HouseholdRemotePermanentException catch (error, stackTrace) {
      _startRefresh();
      if ((error.statusCode ?? 0) >= 400) {
        emit(_failed(HouseholdMemberActionResult.refused, error));
        return;
      }
      _logger.warn(
        'Household delete got an answer it could not read',
        error: error,
        stackTrace: stackTrace,
      );
      emit(_failed(HouseholdMemberActionResult.failed, error));
      return;
    } on HouseholdRemoteTransientException catch (error, stackTrace) {
      // Nothing is written here and no refresh starts (#122). The server may
      // have made the change before the answer was lost, and the next hydrate
      // brings it if so.
      _logger.warn(
        'Household delete got no answer',
        error: error,
        stackTrace: stackTrace,
      );
      emit(_failed(HouseholdMemberActionResult.failed, error));
      return;
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Household delete failed',
        error: error,
        stackTrace: stackTrace,
      );
      _startRefresh();
      emit(_failed(HouseholdMemberActionResult.failed, error));
      return;
    }

    // The emitter is live: this runs inside the handler while it awaits.
    emit(
      DeleteHouseholdState(
        phase: DeletePhase.deleting,
        restorableUntil: deletion.restorableUntil,
      ),
    );
    try {
      await _repository.removeCachedMember(
        event.householdId,
        event.currentUserId,
      );
    } on Object catch (error, stackTrace) {
      // The server made the change, and the refresh brings it.
      _logger.warn(
        'Household delete done, but its answer was not cached',
        error: error,
        stackTrace: stackTrace,
      );
    }
    _startRefresh();
    emit(
      DeleteHouseholdState(
        phase: DeletePhase.deleted,
        restorableUntil: deletion.restorableUntil,
      ),
    );
  }

  DeleteHouseholdState _failed(
    HouseholdMemberActionResult result,
    Object error,
  ) => DeleteHouseholdState(failure: (result: result, error: error));

  void _startRefresh() => unawaited(_runRefresh());

  Future<void> _runRefresh() async {
    try {
      await _onChanged();
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Household refresh after a delete failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void _onFailureDismissed(
    DeleteHouseholdFailureDismissed event,
    Emitter<DeleteHouseholdState> emit,
  ) {
    if (state.failure == null) return;
    emit(DeleteHouseholdState(phase: state.phase));
  }
}
