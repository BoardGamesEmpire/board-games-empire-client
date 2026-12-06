import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_collection/src/history/history_log.dart';
import 'package:game_collection/src/history/rating_corrections.dart';
import 'package:game_collection/src/history/rating_history_event.dart';
import 'package:game_collection/src/history/rating_history_state.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart';

/// Drives a rating history page (#1134): the history of an entry's rating as
/// the server has it, and its owner's corrections to it, through
/// [RatingCorrections].
///
/// ## The entry
///
/// It watches the entry in this device's store
/// ([GameCollectionRepository.watchCollectionListItem]) for the game's title
/// and for whether the server has the entry yet. One that is this device's
/// alone ([RatingHistoryRead.notSynced]) has no history there, and nothing is
/// asked. Once it has synced it has moved to the server's id
/// ([GameCollectionRepository.reconciledCollectionEntryId], #693), which is
/// watched and read from then on. A move is to another entry on the server, as
/// a merge's or a discard's can be, so what was read under the old id goes
/// with it, and the history is read afresh. An entry the store doesn't hold,
/// as on a reload before the collection has been read, is the server's to say.
///
/// The store is only watched. Correcting the history never changes the
/// entry's current rating, so nothing here writes the entry, merges it or
/// reads it again.
///
/// ## Reading
///
/// Once the entry is known and the page is online, and never paged
/// (backend#1591). Offline, nothing is asked; the first read, one that failed,
/// and one asked for offline, as after a write that landed as the connection
/// went, run once the page is back online. A read that fails keeps what was
/// read, and says why ([RatingHistoryState.readFailure]). A read asked while
/// one runs starts once that ends, so one asked after a write isn't lost to an
/// older one. A read answered from before a write that landed meanwhile is set
/// aside and read again, so it never undoes on screen what the write showed.
/// Each pass checks first that the history can still be read: one gone
/// offline meanwhile asks nothing more, and reads once back online. The list
/// keeps the server's order: those with no known date first, then oldest
/// first.
///
/// ## A write
///
/// One at a time: a write asked while one runs is dropped, so two presses send
/// one request. A state guard, not `droppable()`, since every write shares
/// it. Its end is [RatingHistoryState.outcome], numbered so one like the last
/// is news. What follows each one:
///
/// - An add's change is listed at once, and the history read again for its
///   place: its date decides where it goes. A repeat under the add's key is
///   answered with the change the key made, which is listed once. That holds
///   what the attempt that made it sent, which may not be what the repeat
///   says, as where the sheet was changed after a lost answer: the repeat's
///   rating and date then go as a correction of it, so what lands is what was
///   last asked for.
/// - A correction sends what differs from the change it opened on, and what
///   an earlier attempt from the same sheet sent without an answer
///   ([RatingChangeEdited.resend]). One that differs in nothing sends nothing,
///   and its outcome says so ([RatingHistoryOutcome.changed]). One that lands
///   reads the history again, as its date may move it, and its versions where
///   they are shown, as it kept one.
/// - A take-back, or its undo, shows the change as its answer has it. Its
///   versions stay shown: they can be read, though not restored, while it is
///   taken back.
/// - A restore reads the history and the versions again.
/// - `COLLECTION_RATING_CHANGE_NOT_FOUND` reads the history again, and
///   `COLLECTION_REVISION_NOT_FOUND` the versions.
///
/// An answer that arrives after the entry has moved is the old entry's: it
/// takes the place of a change the new entry's history lists, and joins it
/// otherwise never.
///
/// Once the bloc is closed, a late answer changes nothing. The write itself
/// has landed on the server, or not, whatever became of the page.
///
/// ## Earlier versions
///
/// Those of one change at a time, read as they are shown, and kept on a
/// failed read as the history is. A read asked for offline runs once back
/// online, and one answered for an earlier showing of them, hidden and shown
/// again since, says nothing. They go when their change goes from the
/// history. A change taken back keeps them: the server reads them, and the
/// page says they take no restore until the take-back is undone.
///
/// Nothing here logs what the history says: a failure is logged by its type
/// ([HistoryLog.warnByType]).
class RatingHistoryBloc extends Bloc<RatingHistoryEvent, RatingHistoryState> {
  RatingHistoryBloc({
    required this._repository,
    required this._corrections,
    required String entryId,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.collection.history'),
       super(RatingHistoryState(entryId: entryId)) {
    on<RatingHistoryEntryChanged>(_onEntry);
    on<RatingHistoryConnectivityChanged>(_onConnectivity);
    on<RatingHistoryRequested>((_, emit) => _read(emit));
    on<RatingChangeAdded>(_onAdded);
    on<RatingChangeEdited>(_onEdited);
    on<RatingChangeTakenBack>(_onTakenBack);
    on<RatingChangeTakeBackUndone>(_onUndone);
    on<RatingVersionRestored>(_onRestored);
    on<RatingVersionsToggled>(_onVersionsToggled);
    on<RatingVersionsRequested>((_, emit) => _readVersions(emit));
    on<RatingHistoryOutcomeDismissed>(_onDismissed);
    _watch(entryId);
  }

  final GameCollectionRepository _repository;
  final RatingCorrections _corrections;
  final BgeLogger _logger;

  StreamSubscription<GameCollectionListItem?>? _entry;
  int _outcomes = 0;

  /// Whether a read of the history is under way, and whether another was
  /// asked for meanwhile.
  bool _reading = false;
  bool _readAgain = false;

  /// How many writes have landed: a read started before the latest one may
  /// have been answered from before it.
  int _landed = 0;

  /// The change whose versions were asked for while a read of them ran.
  String? _versionsAgain;

  /// How many times versions have been shown or hidden: a read answered for
  /// an earlier showing says nothing.
  int _showings = 0;

  void _watch(String entryId) {
    unawaited(_entry?.cancel());
    _entry = _repository.watchCollectionListItem(entryId).listen(
      (item) {
        if (!isClosed) add(RatingHistoryEntryChanged(item));
      },
      onError: (Object error, StackTrace stackTrace) =>
          _logger.warnByType('Watching the entry failed', error, stackTrace),
    );
  }

  Future<void> _onEntry(
    RatingHistoryEntryChanged event,
    Emitter<RatingHistoryState> emit,
  ) async {
    final item = event.item;
    if (item == null) {
      final moved = _repository.reconciledCollectionEntryId(state.entryId);
      if (moved != null && moved != state.entryId) {
        // Another entry's history: nothing read under the old id is its. It
        // is read once the entry under the new id is known.
        _versionsAgain = null;
        emit(
          RatingHistoryState(
            entryId: moved,
            title: state.title,
            offline: state.offline,
            running: state.running,
            outcome: state.outcome,
          ),
        );
        _watch(moved);
        return;
      }
      // Not in the store: the server knows whether it has the entry.
      emit(state.copyWith(entryKnown: true, localOnly: false));
    } else {
      final localOnly = item.entry.isLocalOnly;
      emit(
        state.copyWith(
          title: item.title,
          entryKnown: true,
          localOnly: localOnly,
          read: localOnly
              ? RatingHistoryRead.notSynced
              : state.read == RatingHistoryRead.notSynced
              ? RatingHistoryRead.unread
              : null,
        ),
      );
    }
    if (state.read == RatingHistoryRead.unread) await _read(emit);
  }

  Future<void> _onConnectivity(
    RatingHistoryConnectivityChanged event,
    Emitter<RatingHistoryState> emit,
  ) async {
    emit(state.copyWith(offline: event.offline));
    if (event.offline) return;
    final read = state.read;
    final versions = state.versions?.read;
    await Future.wait([
      if (read == RatingHistoryRead.unread || read == RatingHistoryRead.failed)
        _read(emit),
      if (versions == RatingVersionsRead.unread ||
          versions == RatingVersionsRead.failed)
        _readVersions(emit),
    ]);
  }

  /// Whether the history can be read: the entry is known and on the server,
  /// and the page is online.
  bool get _readable =>
      state.entryKnown && !state.localOnly && state.offline == false;

  /// Reads the history, where it can be read ([_readable]).
  Future<void> _read(Emitter<RatingHistoryState> emit) async {
    // Asked while one runs, online or not: the pass after it checks first
    // whether it can read, so one asked offline is kept for the return.
    if (_reading) {
      _readAgain = true;
      return;
    }
    if (!_readable) {
      // Asked offline: read once back online. What was read stays shown.
      if (state.offline == true && state.read == RatingHistoryRead.read) {
        emit(state.copyWith(read: RatingHistoryRead.unread));
      }
      return;
    }
    _reading = true;
    emit(state.copyWith(read: RatingHistoryRead.reading));
    do {
      _readAgain = false;
      // Gone offline, or found to be this device's alone, since the pass
      // before: a request now would only fail. This pass was asked for all
      // the same, though the one before landed, so the history is unread
      // until it is made: back online, it reads again. One not on the server
      // stays as its entry says.
      if (!_readable) {
        if (state.read != RatingHistoryRead.notSynced) {
          emit(state.copyWith(read: RatingHistoryRead.unread));
        }
        break;
      }
      final since = _landed;
      final entryId = state.entryId;
      try {
        final changes = await _corrections.changesOf(entryId);
        if (isClosed) break;
        // Answered, maybe, from before a write that has landed since, or of
        // the entry before it moved.
        if (_landed != since || state.entryId != entryId) {
          _readAgain = true;
          continue;
        }
        emit(
          state
              .copyWith(read: RatingHistoryRead.read, changes: changes)
              .withReadFailure(null)
              .withVersions(_versionsAfter(changes)),
        );
      } on Object catch (error, stackTrace) {
        _logger.warnByType(
          'Reading the rating history failed',
          error,
          stackTrace,
        );
        if (isClosed) break;
        if (state.entryId != entryId) {
          _readAgain = true;
          continue;
        }
        emit(
          state
              .copyWith(read: RatingHistoryRead.failed)
              .withReadFailure(RatingHistoryFailure.of(error)),
        );
      }
    } while (_readAgain && !isClosed);
    _reading = false;
  }

  /// The versions shown, while their change is still listed. One taken back
  /// keeps them.
  RatingVersions? _versionsAfter(List<RatingChange> changes) {
    final versions = state.versions;
    if (versions == null) return null;
    return changes.any((c) => c.id == versions.ratingId) ? versions : null;
  }

  Future<void> _onAdded(
    RatingChangeAdded event,
    Emitter<RatingHistoryState> emit,
  ) async {
    final added = await _send(
      emit,
      const RatingHistoryRun(RatingWrite.add),
      () async {
        final entryId = state.entryId;
        final change = await _corrections.add(
          entryId,
          rating: event.rating,
          occurredOn: event.occurredOn,
          clientRequestId: event.clientRequestId,
        );
        // A repeat answered with what an earlier attempt sent: see "A write".
        final rating = change.rating != event.rating;
        final date = change.occurredOn != event.occurredOn;
        if (!rating && !date) return change;
        return _corrections.edit(
          entryId,
          change.id,
          rating: rating ? event.rating : null,
          clearRating: rating && event.rating == null,
          occurredOn: date ? event.occurredOn : null,
        );
      },
    );
    if (added == null) return;
    // Its place is the server's to say, so it is read again.
    await _read(emit);
  }

  Future<void> _onEdited(
    RatingChangeEdited event,
    Emitter<RatingHistoryState> emit,
  ) async {
    if (state.running != null) return;
    final base = event.base;
    final rating = event.rating;
    final occurredOn = event.occurredOn;
    final sent = {
      if (rating != base.rating || event.resend.contains(RatingField.rating))
        RatingField.rating,
      if (occurredOn != base.occurredOn ||
          event.resend.contains(RatingField.occurredOn))
        RatingField.occurredOn,
    };
    final run = RatingHistoryRun(RatingWrite.edit, ratingId: base.id);
    if (sent.isEmpty) {
      emit(
        state.withOutcome(
          RatingHistoryOutcome(run, number: ++_outcomes, changed: false),
        ),
      );
      return;
    }
    final sendsRating = sent.contains(RatingField.rating);
    final sendsDate = sent.contains(RatingField.occurredOn);
    final edited = await _send(
      emit,
      run,
      () => _corrections.edit(
        state.entryId,
        base.id,
        rating: sendsRating ? rating : null,
        clearRating: sendsRating && rating == null,
        occurredOn: sendsDate ? occurredOn : null,
        clearDate: sendsDate && occurredOn == null,
      ),
      sent: sent,
    );
    if (edited == null) return;
    await Future.wait([
      _read(emit),
      if (state.versions?.ratingId == base.id) _readVersions(emit),
    ]);
  }

  Future<void> _onTakenBack(
    RatingChangeTakenBack event,
    Emitter<RatingHistoryState> emit,
  ) => _send(
    emit,
    RatingHistoryRun(RatingWrite.takeBack, ratingId: event.ratingId),
    () => _corrections.takeBack(state.entryId, event.ratingId),
  );

  Future<void> _onUndone(
    RatingChangeTakeBackUndone event,
    Emitter<RatingHistoryState> emit,
  ) => _send(
    emit,
    RatingHistoryRun(RatingWrite.undoTakeBack, ratingId: event.ratingId),
    () => _corrections.undoTakeBack(state.entryId, event.ratingId),
  );

  Future<void> _onRestored(
    RatingVersionRestored event,
    Emitter<RatingHistoryState> emit,
  ) async {
    final restored = await _send(
      emit,
      RatingHistoryRun(
        RatingWrite.restore,
        ratingId: event.ratingId,
        revisionId: event.revisionId,
      ),
      () => _corrections.restore(
        state.entryId,
        event.ratingId,
        event.revisionId,
      ),
    );
    if (restored == null) return;
    // It kept a version of what the change said, and its date may move it.
    await Future.wait([_read(emit), _readVersions(emit)]);
  }

  /// Sends one write, unless another runs, and says how it ended. Its answer
  /// takes the place of the change it is, or joins the list. Null where it
  /// didn't land, or was dropped.
  Future<RatingChange?> _send(
    Emitter<RatingHistoryState> emit,
    RatingHistoryRun run,
    Future<RatingChange> Function() send, {
    Set<RatingField> sent = const {},
  }) async {
    if (state.running != null) return null;
    final entryId = state.entryId;
    emit(state.withRunning(run));
    final RatingChange change;
    try {
      change = await send();
    } on Object catch (error, stackTrace) {
      _logger.warnByType(
        'A correction of the rating history failed',
        error,
        stackTrace,
      );
      if (isClosed) return null;
      final failure = RatingHistoryFailure.of(error);
      emit(
        state.withOutcome(
          RatingHistoryOutcome(
            run,
            number: ++_outcomes,
            failure: failure,
            sent: sent,
          ),
        ),
      );
      switch (failure) {
        case RatingHistoryFailure.changeGone:
          await _read(emit);
        case RatingHistoryFailure.versionGone:
          await _readVersions(emit);
        case RatingHistoryFailure.dateInFuture ||
            RatingHistoryFailure.entryGone ||
            RatingHistoryFailure.notAllowed ||
            RatingHistoryFailure.rejected ||
            RatingHistoryFailure.failed:
          break;
      }
      return null;
    }
    if (isClosed) return null;
    _landed++;
    final changes = state.changes ?? const <RatingChange>[];
    final listed = changes.any((c) => c.id == change.id);
    // The entry moved while it ran: the change is the old entry's, so it
    // joins the list only where the new one's history has it.
    final moved = state.entryId != entryId;
    final shown = [
      for (final c in changes)
        if (c.id == change.id) change else c,
      if (!listed && !moved) change,
    ];
    emit(
      state
          .copyWith(changes: shown)
          .withOutcome(
            RatingHistoryOutcome(
              RatingHistoryRun(
                run.write,
                ratingId: change.id,
                revisionId: run.revisionId,
              ),
              number: ++_outcomes,
              sent: sent,
            ),
          ),
    );
    return change;
  }

  Future<void> _onVersionsToggled(
    RatingVersionsToggled event,
    Emitter<RatingHistoryState> emit,
  ) async {
    _showings++;
    _versionsAgain = null;
    if (state.versions?.ratingId == event.ratingId) {
      emit(state.withVersions(null));
      return;
    }
    emit(state.withVersions(RatingVersions(event.ratingId)));
    await _readVersions(emit);
  }

  /// Reads the versions shown, where there are some, and the page is online.
  /// Asked for offline, they are read once back online.
  Future<void> _readVersions(Emitter<RatingHistoryState> emit) async {
    final shown = state.versions;
    if (shown == null) return;
    // Asked while a read of them runs, online or not: it is asked again once
    // that ends, which keeps one asked offline for the return.
    if (shown.read == RatingVersionsRead.reading) {
      _versionsAgain = shown.ratingId;
      return;
    }
    if (state.offline != false) {
      if (state.offline == true && shown.read == RatingVersionsRead.read) {
        emit(state.withVersions(shown.at(RatingVersionsRead.unread)));
      }
      return;
    }
    final showing = _showings;
    // Hidden, or shown again, meanwhile, another change's shown in their
    // place, or gone with their change or the entry's move.
    bool stale() =>
        isClosed ||
        showing != _showings ||
        state.versions?.ratingId != shown.ratingId;
    emit(state.withVersions(shown.at(RatingVersionsRead.reading)));
    try {
      final versions = await _corrections.versionsOf(
        state.entryId,
        shown.ratingId,
      );
      if (stale()) return;
      emit(
        state.withVersions(
          RatingVersions(
            shown.ratingId,
            read: RatingVersionsRead.read,
            versions: versions,
          ),
        ),
      );
    } on Object catch (error, stackTrace) {
      _logger.warnByType(
        "Reading a rating change's versions failed",
        error,
        stackTrace,
      );
      if (stale()) return;
      emit(
        state.withVersions(
          state.versions!.at(RatingVersionsRead.failed, failed: true),
        ),
      );
    }
    final again = _versionsAgain;
    _versionsAgain = null;
    if (again != null && state.versions?.ratingId == again) {
      await _readVersions(emit);
    }
  }

  void _onDismissed(
    RatingHistoryOutcomeDismissed event,
    Emitter<RatingHistoryState> emit,
  ) {
    if (state.outcome?.number != event.number) return;
    emit(state.withOutcome(null).withRunning(state.running));
  }

  @override
  Future<void> close() async {
    await _entry?.cancel();
    return super.close();
  }
}
