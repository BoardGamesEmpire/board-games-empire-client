import 'dart:async';

import 'package:bloc_concurrency/bloc_concurrency.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/src/bloc/edit_household_event.dart';
import 'package:household/src/bloc/edit_household_state.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

/// Saves an edit of one household's name, description and member invite
/// policy (#476), and of who can see it, its language and who can open its
/// game pool (#123).
///
/// The edit goes straight to the server, never through the sync queue: one
/// `PATCH` carrying only what changed from the household the form opened
/// with, or what an earlier failed save may have changed, and the server's
/// answer cached. Sending a field that did not change would overwrite
/// whatever another device wrote since. Nothing is
/// retried on its own, and a failure leaves the form as typed.
///
/// A submit while one is on its way is dropped, so a double tap sends one
/// edit.
class EditHouseholdBloc extends Bloc<EditHouseholdEvent, EditHouseholdState> {
  EditHouseholdBloc({
    required this._original,
    required this._remote,
    required this._repository,
    this._onRefresh,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.household.edit'),
       super(const EditHouseholdEditing()) {
    on<EditHouseholdSubmitted>(_onSubmitted, transformer: droppable());
    on<EditHouseholdEdited>(_onEdited);
  }

  /// The household as the form opened with it. Every submit is diffed
  /// against it.
  final Household _original;
  final HouseholdRemoteDataSource _remote;
  final HouseholdRepository _repository;

  /// Reads the user's households again. Started, never awaited, after an
  /// answer that says the cached household is out of date.
  final Future<void> Function()? _onRefresh;
  final BgeLogger _logger;

  /// The fields a failed save sent that the server may hold anyway: its
  /// answer was a success that could not be read, a server failure, or
  /// none at all. [_original] may no longer describe them, so each is sent
  /// on every later submit, changed from it or not: one put back as it was
  /// reverts the server instead of reading as no change.
  final Set<_Field> _maybeSaved = {};

  Future<void> _onSubmitted(
    EditHouseholdSubmitted event,
    Emitter<EditHouseholdState> emit,
  ) async {
    // Saved is final: the form is about to close.
    if (state is EditHouseholdSaved) return;

    final Household answer;
    HouseholdUpdate? update;
    try {
      update = _changes(event);
      // The server answers a patch that names nothing with a 400, and there
      // is nothing to save.
      if (update.isEmpty) {
        emit(EditHouseholdSaved(_original, changed: false));
        return;
      }
      emit(const EditHouseholdSaving());
      answer = await _remote.updateHousehold(_original.id, update);
    } on Object catch (error, stackTrace) {
      emit(EditHouseholdFailed(_failure(error, stackTrace, update)));
      return;
    }

    try {
      await _repository.cacheHousehold(answer);
    } on Object catch (error, stackTrace) {
      // The server accepted the edit, and the next hydrate brings it.
      _logger.warn(
        'Household edit saved, but its answer was not cached',
        error: error,
        stackTrace: stackTrace,
      );
    }
    emit(EditHouseholdSaved(answer));
  }

  /// What [event] changes on [_original], plus whatever [_maybeSaved]
  /// names.
  ///
  /// The form trims what it hands over, and the server stores a name or
  /// description as it was sent, so another client may have left
  /// whitespace around one. The original is compared trimmed too, or an
  /// untouched field would read as changed and be sent back over whatever
  /// was written since.
  ///
  /// The form hands over each reach and the language as it holds them,
  /// which for one it never touched is what the cache held: a rung the form
  /// doesn't offer, or the cached language. Those equal [_original] and are
  /// left out (#123).
  HouseholdUpdate _changes(EditHouseholdSubmitted event) {
    final description = event.description;
    final policy = event.memberInvitePolicy;
    final reach = event.reach;
    final language = event.language;
    final gamePoolReach = event.gamePoolReach;
    final originalDescription = _original.description?.trim() ?? '';
    final sendName =
        event.name != _original.name.trim() ||
        _maybeSaved.contains(_Field.name);
    // The form hands over a blank description as null.
    final sendDescription =
        (description ?? '') != originalDescription ||
        _maybeSaved.contains(_Field.description);
    // No choice cannot be sent, so a policy the server may hold stays.
    final sendPolicy = _sends(
      policy,
      _original.settings?.memberInvitePolicy,
      _Field.memberInvitePolicy,
    );
    // Null leaves the reach as it is.
    final sendReach = _sends(reach, _original.reach, _Field.reach);
    // Compared by the tag's id, against the language the cache holds by
    // name. The cache can hold the id without the name, and the form then
    // shows none: a pick of that same language is sent, so its answer
    // caches the name. Null is no language picked, and nothing removes one.
    final sendLanguage = _sends(
      language?.id,
      _original.language?.id,
      _Field.language,
    );
    final sendGamePoolReach = _sends(
      gamePoolReach,
      _original.settings?.gamePoolReach,
      _Field.gamePoolReach,
    );
    return HouseholdUpdate(
      name: sendName ? event.name : null,
      description: sendDescription ? description : null,
      clearDescription: sendDescription && description == null,
      memberInvitePolicy: sendPolicy ? policy : null,
      reach: sendReach ? reach : null,
      language: sendLanguage ? language : null,
      gamePoolReach: sendGamePoolReach ? gamePoolReach : null,
    );
  }

  /// Whether a value the form can leave as it is goes out: null can't be
  /// sent, and one equal to [original] goes only if [field] may have been
  /// saved already.
  bool _sends(Object? value, Object? original, _Field field) =>
      value != null && (value != original || _maybeSaved.contains(field));

  EditHouseholdFailure _failure(
    Object error,
    StackTrace stackTrace,
    HouseholdUpdate? update,
  ) {
    switch (error) {
      // A success this device could not read, whichever variant carries it:
      // the server most likely saved the edit, so the cache is the stale
      // side. Sending it again is harmless, since it sets the same values.
      case HouseholdRemoteException(statusCode: final status?)
          when status >= 200 && status < 300:
        _logger.warn(
          'Household edit answered $status, but could not be read',
          error: error,
          stackTrace: stackTrace,
        );
        _rememberMaybeSaved(update);
        _refresh();
        return EditHouseholdFailure.unexpected;
      case HouseholdRemoteTransientException(statusCode: 401):
        // The server answered, so "offline" is false, and it turned the edit
        // away before writing it. Whether the session is gone is the session
        // signal's call (#484): it re-reads the session and, if the session
        // is gone, signs the user out, which leaves the form.
        _logger.warn(
          'Household edit refused: the session was rejected',
          error: error,
          stackTrace: stackTrace,
        );
        return EditHouseholdFailure.unexpected;
      case HouseholdRemoteTransientException(:final statusCode):
        // With no answer, or the server's own failure, the edit may have
        // been written before the connection or the server gave out. A 4xx
        // here turned it away first.
        if (statusCode == null || statusCode >= 500) {
          _rememberMaybeSaved(update);
        }
        return EditHouseholdFailure.offline;
      case HouseholdNotFoundException():
        // The refresh, not this answer, removes it from the cache.
        _refresh();
        return EditHouseholdFailure.gone;
      case HouseholdRemotePermanentException(statusCode: 403):
        // The viewer's role may have changed on another device.
        _refresh();
        return EditHouseholdFailure.refused;
      case HouseholdRemotePermanentException(
        code: HouseholdErrorCode.gamePoolReachWiderThanHousehold,
      ):
        // The form caps the game pool by the household's reach as it opened
        // with it, which is wider than the server's, so the same submit
        // meets the same refusal. The refresh brings the narrower reach for
        // the next time the form opens.
        _refresh();
        return EditHouseholdFailure.householdNarrowed;
      case HouseholdRemotePermanentException(statusCode: 400):
        return EditHouseholdFailure.invalid;
      default:
        _logger.warn(
          'Household edit failed',
          error: error,
          stackTrace: stackTrace,
        );
        return EditHouseholdFailure.unexpected;
    }
  }

  void _rememberMaybeSaved(HouseholdUpdate? update) {
    if (update != null) _maybeSaved.addAll(_Field.sentBy(update));
  }

  void _refresh() {
    final onRefresh = _onRefresh;
    if (onRefresh == null) return;
    unawaited(_runRefresh(onRefresh));
  }

  Future<void> _runRefresh(Future<void> Function() onRefresh) async {
    try {
      await onRefresh();
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Household refresh after an edit failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// Retires a failure once the form changes. Every edit arrives here; only
  /// one on top of a failure does anything.
  void _onEdited(EditHouseholdEdited event, Emitter<EditHouseholdState> emit) {
    if (state is EditHouseholdFailed) emit(const EditHouseholdEditing());
  }
}

/// A field one [HouseholdUpdate] can carry.
enum _Field {
  name,
  description,
  memberInvitePolicy,
  reach,
  language,
  gamePoolReach;

  /// The fields [update] sends, a removed description included.
  static Iterable<_Field> sentBy(HouseholdUpdate update) => [
    if (update.name != null) name,
    if (update.description != null || update.clearDescription) description,
    if (update.memberInvitePolicy != null) memberInvitePolicy,
    if (update.reach != null) reach,
    if (update.language != null) language,
    if (update.gamePoolReach != null) gamePoolReach,
  ];
}
