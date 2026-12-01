import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_collection/src/entry/collection_entry_event.dart';
import 'package:game_collection/src/entry/collection_entry_state.dart';
import 'package:game_collection/src/sync/collection_sync.dart';
import 'package:game_collection/src/sync/send_queued_ops.dart';
import 'package:hydration/hydration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart';

/// Drives one collection entry's detail, edit and removal (#46).
///
/// ## What it watches
///
/// [GameCollectionRepository.watchCollectionListItem] for [entryId]. A row
/// is `ready`; a null is `gone` (removed elsewhere, or never there) and keeps
/// the last item. A failed watch is `error`, logged, and keeps the last item;
/// the next row makes the view `ready` again, as does a row after `gone`,
/// since the entry came back. A watch that closes while the view is still
/// `loading` (the session ended) is `error`; one that closes later changes
/// nothing.
///
/// A [CollectionEntryRetried] in `error` lets that watch go and watches
/// again, `loading` until the new watch answers. A retry in any other view
/// does nothing, as does one that reaches the bloc while it closes.
///
/// ## An entry whose id changes (#693)
///
/// An entry added offline is shown under its local id until the server
/// confirms the add. The reconcile then moves it onto the server's id and
/// deletes the local row, so the watch on the local id answers null. That is
/// not a removal, and must not be shown as one.
///
/// So on a null the bloc first asks
/// [GameCollectionRepository.reconciledCollectionEntryId] whether its id
/// moved. If it did, [entryId] becomes the server's id and the bloc watches
/// that instead. The entry on screen stays until the new watch answers, and
/// whatever the old watch still reports is dropped. A bloc opened on a local
/// id that has already moved starts on the server's id when the repository
/// already knows the move. Otherwise, as on a restored route or a web
/// reload, it is `loading` until the local id's first null, and follows the
/// move then.
///
/// An edit or a removal sends [entryId] as it is when sent. The edit sheet
/// and the removal confirm hold no id of their own, so one left open across
/// the move goes to the server's id. One already sent on the local id when
/// the move commits goes there too: the repository finds the local row gone
/// and follows the move it recorded, so the edit saves and the removal
/// removes the server's row. The move's null is followed rather than read as
/// gone or as the removal's, so the removal ends `removed` once, when the
/// repository returns, and only the removal's own null ends the entry.
///
/// ## The copies (#1134)
///
/// [GameCollectionRepository.watchCopies] for [entryId], which follows the
/// entry's move itself. A copy added on this device is listed under its local
/// id until its add is acknowledged, and then under the server's
/// ([GameCollectionRepository.reconciledCopyId]). Its row keeps the id it
/// first had ([CollectionEntryCopy.rowId]), so nothing on it is lost to the
/// change. Only the repository's own word moves a row: a copy that arrives as
/// another goes is a row of its own.
///
/// A failed watch is logged and changes nothing: the copies stay as last read,
/// or unread, and the entry is still there to show. A retry watches the copies
/// again too.
///
/// The bloc's own removal takes the copies with the row. As with the row,
/// what they become while it is under way changes nothing on screen. It shows
/// if the removal fails, or is cleared.
///
/// ## Before the cache has it
///
/// An entry that isn't in the cache yet is not one that was removed. The
/// hydrate runs unawaited from session activation, so a link straight to an
/// entry, or a web reload over a cache that starts empty, can read the entry
/// before the hydrate writes it. So a null before any row was read stays
/// `loading` while the hydration status says the cache could still gain
/// it, as the household detail's absence does: a pass is running, or the
/// status hasn't spoken yet. It is `gone` once the status settles, or at
/// once when a pass has landed rows before, since that pass would have
/// brought it. No status (a composition with no collection hydrate) is
/// settled. A null after a row was read is `gone` at once: the cache was
/// warm, so it is a removal.
///
/// The bloc's own removal is the exception: once it has begun (`removing`,
/// `removed`), the null that removal causes changes nothing, so the screen
/// pops on `removed` instead of flashing `gone`. A failed removal
/// wrote nothing, so a null after it is `gone` as any other.
///
/// ## What an edit sends
///
/// The edit event carries the form's whole state and the entry the sheet
/// opened on, its `base`. The bloc sends only what differs from that base,
/// not from the row on screen now, which may have changed while the sheet
/// was open:
///
/// - `rating`, if it differs, cleared if it is none now (#679).
/// - `comment`, trimmed, if it differs, cleared if it is blank now. One of
///   only whitespace is blank, the base's too.
/// - `favorite` and `playAgain`, if they differ with null read as false.
///
/// So a field nobody touched is never sent, and never writes the value the
/// sheet opened with back over one changed elsewhere since. An edit that
/// changes nothing makes no call and ends `saved` with `changed: false`. An
/// edit needs no row of the bloc's own: its base is what it is judged by.
///
/// ## How it sends
///
/// [GameCollectionRepository.updateCollectionEntry] and
/// [GameCollectionRepository.removeFromCollection] write and queue in one
/// transaction, and the bloc sends the queued op at once
/// ([SendQueuedOpNow.sendNow]), as every write that queues one does. Whatever
/// the send's outcome ([CollectionEntryState.sync]), the change is in the
/// entry. A removal of an entry already removed queues nothing and ends
/// `removed` with no sync. A removal says why the copies left and when, where
/// the user said (#1134).
///
/// An entry the server has yet to confirm is removed copy by copy
/// ([GameCollectionRepository.removeUnconfirmedEntry]), so that its add's
/// answer decides what is this device's to take. The bloc asks for that on
/// every removal, whatever it last read, and the repository decides by the row
/// it finds as the removal runs: where it says the entry isn't one, the entry's
/// own removal goes out. One removal either way, with one outcome: the
/// worst of its sends.
///
/// An edit or a removal submitted while either is under way, or after the
/// removal, is ignored.
///
/// ## What it never throws
///
/// A write that throws (the session ended, or the entry was removed
/// elsewhere) is logged and ends `saveFailed` or `removeFailed`; nothing is
/// thrown out of the bloc. A removal's is logged by its type alone, since its
/// text can hold the date. A removal that throws once the watch has answered
/// null, before the removal (`gone`) or while it was under way, ends `removed`
/// instead, with no sync: the entry is not in the collection, which is what was
/// asked.
class CollectionEntryBloc
    extends Bloc<CollectionEntryEvent, CollectionEntryState> {
  CollectionEntryBloc({
    required this._repository,
    required this._sender,
    required String entryId,
    Stream<Hydration>? hydration,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.collection.entry'),
       super(const CollectionEntryState()) {
    on<CollectionEntryRowChanged>(_onRowChanged);
    on<CollectionEntryWatchFailed>(_onWatchFailed);
    on<CollectionEntryWatchEnded>(_onWatchEnded);
    on<CollectionEntryCopiesChanged>(_onCopiesChanged);
    on<CollectionEntryEditSubmitted>(_onEditSubmitted);
    on<CollectionEntryRemoveConfirmed>(_onRemoveConfirmed);
    on<CollectionEntryActionCleared>(_onActionCleared);
    on<CollectionEntryRetried>(_onRetried);
    on<CollectionEntryHydrationUpdated>(_onHydrationUpdated);
    on<CollectionEntryHydrationEnded>(_onHydrationEnded);

    _entryId = _repository.reconciledCollectionEntryId(entryId) ?? entryId;
    _followed.addAll({entryId, _entryId});
    _watch = _watchEntry();
    _copiesWatch = _watchCopies();
    _hasHydrationSource = hydration != null;
    _hydrationUpdates = hydration?.listen(
      (reading) => add(CollectionEntryHydrationUpdated(reading)),
      onError: (Object error, StackTrace stackTrace) => _logger.warn(
        'The collection hydration status stream failed',
        error: error,
        stackTrace: stackTrace,
      ),
      onDone: () => add(const CollectionEntryHydrationEnded()),
    );
  }

  /// The entry the screen shows: the id it was opened on, or the server's
  /// id once an add's reconcile moved it there (#693).
  String get entryId => _entryId;
  late String _entryId;

  /// Every id this bloc has been on, so a move back to one of them is not
  /// followed. See [_followReconcile].
  final Set<String> _followed = {};

  final GameCollectionRepository _repository;
  final SyncOperationSender _sender;
  final BgeLogger _logger;

  /// The current watch: the constructor's, or the last retry's.
  late StreamSubscription<GameCollectionListItem?> _watch;

  /// The current watch on the copies: the constructor's, or the last retry's.
  late StreamSubscription<List<CollectionCopy>> _copiesWatch;

  /// The copies as last read, or null until they have been. What [state] shows,
  /// except while a removal is under way.
  List<CollectionEntryCopy>? _copies;

  StreamSubscription<Hydration>? _hydrationUpdates;

  /// Set as [close] begins, so a retry that reaches the bloc while it closes
  /// opens no watch that [close] has already gone past.
  bool _closing = false;

  /// Whether any watch has answered with a row. See "Before the cache has
  /// it".
  bool _everRead = false;

  /// Whether the current watch's last answer was null.
  bool _absent = false;

  /// What the hydrate last said, and whether there is a status to say it,
  /// whether it has spoken, and whether its stream has closed. The default
  /// reading is also what no status means: idle, nothing landed.
  Hydration _hydration = const Hydration();
  bool _hasHydrationSource = false;
  bool _hydrationSeen = false;
  bool _hydrationDone = false;

  StreamSubscription<GameCollectionListItem?> _watchEntry() {
    final entryId = _entryId;
    return _repository
        .watchCollectionListItem(entryId)
        .listen(
          (item) => add(CollectionEntryRowChanged(item, entryId: entryId)),
          onError: (Object error, StackTrace stackTrace) {
            _logger.warn(
              'Watching the collection entry failed',
              error: error,
              stackTrace: stackTrace,
            );
            add(CollectionEntryWatchFailed(entryId: entryId));
          },
          onDone: () => add(CollectionEntryWatchEnded(entryId: entryId)),
        );
  }

  StreamSubscription<List<CollectionCopy>> _watchCopies() => _repository
      .watchCopies(_entryId)
      .listen(
        (copies) => add(CollectionEntryCopiesChanged(copies)),
        onError: (Object error, StackTrace stackTrace) => _logger.warn(
          "Watching the collection entry's copies failed",
          error: error,
          stackTrace: stackTrace,
        ),
      );

  void _onCopiesChanged(
    CollectionEntryCopiesChanged event,
    Emitter<CollectionEntryState> emit,
  ) {
    final rows = _rowsOf(event.copies);
    _copies = rows;
    // The bloc's own removal takes them, as it does the row.
    if (_removalBegun) return;
    emit(state.withCopies(rows));
  }

  /// [copies] in their rows: the row each is in already, the one it was in
  /// under the local id it has just moved from, else a row of its own.
  List<CollectionEntryCopy> _rowsOf(List<CollectionCopy> copies) {
    final rowIds = <String, String>{};
    for (final CollectionEntryCopy(:copy, :rowId) in _copies ?? const []) {
      rowIds[copy.id] = rowId;
      final movedTo = _repository.reconciledCopyId(copy.id);
      if (movedTo != null) rowIds.putIfAbsent(movedTo, () => rowId);
    }
    final taken = <String>{};
    return [
      for (final copy in copies)
        CollectionEntryCopy(
          copy,
          rowId: _untaken(rowIds[copy.id] ?? copy.id, taken),
        ),
    ];
  }

  /// [rowId], or one like it where it is in [taken], which then holds it. No
  /// repository lists a copy under both its ids, but two rows with one key
  /// would be an error on screen.
  static String _untaken(String rowId, Set<String> taken) {
    var untaken = rowId;
    for (var n = 2; !taken.add(untaken); n++) {
      untaken = '$rowId#$n';
    }
    return untaken;
  }

  /// Moves the bloc onto the id an add's reconcile moved its entry to, if
  /// one has, and watches that (#693). Whether it moved.
  ///
  /// Asked on the watch's null, which is how the move reaches this bloc: the
  /// local row goes in the move, and the repository reads the id's move
  /// before it delivers that null, in whichever tab the reconcile ran.
  ///
  /// A move to an id the bloc has already been on is not followed, as the
  /// repository's own lookup follows none: moves that loop would otherwise
  /// swap the watch between their ids for as long as the page is open,
  /// never settling. The null is then read as any other.
  bool _followReconcile() {
    final movedTo = _repository.reconciledCollectionEntryId(_entryId);
    if (movedTo == null || !_followed.add(movedTo)) return false;
    _entryId = movedTo;
    _absent = false;
    // As for a retry: no watch that [close] has already gone past.
    if (!_closing) {
      unawaited(_watch.cancel());
      _watch = _watchEntry();
    }
    return true;
  }

  /// Whether a watch event was read for an id this bloc has moved off
  /// (#693): queued before the move, and saying nothing about the entry now
  /// on screen.
  bool _isStale(String entryId) => entryId != _entryId;

  bool get _removalBegun =>
      state.action == CollectionEntryAction.removing ||
      state.action == CollectionEntryAction.removed;

  bool get _busy =>
      state.action == CollectionEntryAction.saving || _removalBegun;

  /// Whether an entry never read could still arrive with the hydrate: no pass
  /// this session has landed rows, and one is running or the status hasn't
  /// spoken. A status stream that closed can't say more, so it settles both.
  ///
  /// This session's passes, not this device's (#771): an entry opened by
  /// link on a cold start may be one an earlier session's cache doesn't
  /// hold, and the pass may be bringing it.
  bool get _mayStillArrive {
    if (_everRead || _hydration.everRefreshed || _hydrationDone) return false;
    return _hydration.state == HydrationState.running ||
        (_hasHydrationSource && !_hydrationSeen);
  }

  void _onRowChanged(
    CollectionEntryRowChanged event,
    Emitter<CollectionEntryState> emit,
  ) {
    if (_isStale(event.entryId)) return;
    final item = event.item;
    _absent = item == null;
    if (item != null) {
      _everRead = true;
      return emit(state.withView(CollectionEntryView.ready, item: item));
    }
    // The add's reconcile moved the entry: the server's id holds it, and the
    // bloc now watches that.
    if (_followReconcile()) return;
    // The bloc's own removal makes the entry vanish; that is not "gone", and
    // changes nothing the screen shows.
    if (_removalBegun) return;
    // Not in the cache yet is not removed: loading until the hydrate settles.
    if (_mayStillArrive) return;
    emit(state.withView(CollectionEntryView.gone));
  }

  void _onHydrationUpdated(
    CollectionEntryHydrationUpdated event,
    Emitter<CollectionEntryState> emit,
  ) {
    _hydrationSeen = true;
    _hydration = event.hydration;
    _settleAbsence(emit);
  }

  void _onHydrationEnded(
    CollectionEntryHydrationEnded event,
    Emitter<CollectionEntryState> emit,
  ) {
    _hydrationDone = true;
    _settleAbsence(emit);
  }

  /// An entry the watch answered null for while the hydrate could still bring
  /// it is `gone` once it can't.
  void _settleAbsence(Emitter<CollectionEntryState> emit) {
    if (state.view != CollectionEntryView.loading || !_absent) return;
    if (_mayStillArrive) return;
    emit(state.withView(CollectionEntryView.gone));
  }

  void _onWatchEnded(
    CollectionEntryWatchEnded event,
    Emitter<CollectionEntryState> emit,
  ) {
    if (_isStale(event.entryId)) return;
    // After a row the detail keeps showing it; its writes fail visibly. A
    // watch closed while loading (a disposed session's repository), before
    // any answer or while a null waited on the hydrate, never will answer.
    if (state.view != CollectionEntryView.loading) return;
    _logger.warn('The collection entry watch closed before answering');
    emit(state.withView(CollectionEntryView.error));
  }

  void _onWatchFailed(
    CollectionEntryWatchFailed event,
    Emitter<CollectionEntryState> emit,
  ) {
    if (_isStale(event.entryId)) return;
    emit(state.withView(CollectionEntryView.error));
  }

  Future<void> _onRetried(
    CollectionEntryRetried event,
    Emitter<CollectionEntryState> emit,
  ) async {
    if (_closing || state.view != CollectionEntryView.error) return;
    // Loading before anything is awaited, so a second retry in the same turn
    // finds the view no longer `error` and opens no second watch.
    emit(state.withView(CollectionEntryView.loading));
    _absent = false;
    final failed = _watch;
    final copiesWatch = _copiesWatch;
    _watch = _watchEntry();
    _copiesWatch = _watchCopies();
    await failed.cancel();
    await copiesWatch.cancel();
  }

  Future<void> _onEditSubmitted(
    CollectionEntryEditSubmitted event,
    Emitter<CollectionEntryState> emit,
  ) async {
    if (_busy) return;

    final base = event.base;
    final rating = event.rating != base.rating ? event.rating : null;
    // Both trimmed: a comment another client saved with a trailing space is
    // untouched when the form still holds it.
    final typed = event.comment?.trim() ?? '';
    final held = base.comment?.trim() ?? '';
    final comment = typed.isNotEmpty && typed != held ? typed : null;
    final clear = {
      if (event.rating == null && base.rating != null)
        ClearableEntryField.rating,
      if (typed.isEmpty && held.isNotEmpty) ClearableEntryField.comment,
    };
    final favorite = event.favorite != (base.favorite ?? false)
        ? event.favorite
        : null;
    final playAgain = event.playAgain != (base.playAgain ?? false)
        ? event.playAgain
        : null;

    if (rating == null &&
        comment == null &&
        favorite == null &&
        playAgain == null &&
        clear.isEmpty) {
      return emit(
        state.withAction(CollectionEntryAction.saved, changed: false),
      );
    }

    emit(state.withAction(CollectionEntryAction.saving));

    final ({
      GameCollection entry,
      String syncQueueId,
      UpdateCollectionOperation operation,
    })
    updated;
    try {
      updated = await _repository.updateCollectionEntry(
        id: _entryId,
        rating: rating,
        playAgain: playAgain,
        favorite: favorite,
        comment: comment,
        clear: clear,
      );
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Updating the collection entry failed',
        error: error,
        stackTrace: stackTrace,
      );
      return emit(state.withAction(CollectionEntryAction.saveFailed));
    }

    final delivery = await _sender.sendNow(
      updated.syncQueueId,
      updated.operation,
      onClaimFailed: (error, stackTrace) => _logger.error(
        'Could not claim the queued edit; left queued',
        error: error,
        stackTrace: stackTrace,
      ),
    );
    emit(
      state.withAction(
        CollectionEntryAction.saved,
        sync: CollectionSync.of(delivery),
      ),
    );
  }

  Future<void> _onRemoveConfirmed(
    CollectionEntryRemoveConfirmed event,
    Emitter<CollectionEntryState> emit,
  ) async {
    if (_busy) return;
    emit(state.withAction(CollectionEntryAction.removing));

    final List<QueuedCollectionOp> removed;
    try {
      removed = await _remove(event);
    } on Object catch (error, stackTrace) {
      // The type alone: a failed statement prints the values it was bound to,
      // and the removal's date is the owner's.
      _logger.warn(
        'Removing the collection entry failed',
        stackTrace: stackTrace,
        context: {'error': '${error.runtimeType}'},
      );
      // Removed elsewhere and purged, while the confirm was up (`gone`) or
      // while this removal waited (its null ignored, as `removing`): it is
      // not in the collection, which is what was asked.
      if (_absent) {
        return emit(state.withAction(CollectionEntryAction.removed));
      }
      return emit(
        state
            .withCopies(_copies)
            .withAction(CollectionEntryAction.removeFailed),
      );
    }

    // Already removed: nothing was queued, so nothing is sent.
    if (removed.isEmpty) {
      return emit(state.withAction(CollectionEntryAction.removed));
    }

    final sync = await _sender.sendEachNow(
      removed,
      onClaimFailed: (error, stackTrace) => _logger.error(
        'Could not claim the queued removal; left queued',
        stackTrace: stackTrace,
        context: {'error': '${error.runtimeType}'},
      ),
    );
    emit(state.withAction(CollectionEntryAction.removed, sync: sync));
  }

  /// Queues the removal [event] confirms, and returns what it queued: nothing
  /// where the entry was removed already. See "How it sends".
  Future<List<QueuedCollectionOp>> _remove(
    CollectionEntryRemoveConfirmed event,
  ) async {
    // Asked whatever the bloc last read: the entry can have changed since,
    // either way, and only the repository's own read is current.
    final copies = await _repository.removeUnconfirmedEntry(
      _entryId,
      reason: event.reason,
      removedOn: event.removedOn,
    );
    if (copies != null) return copies;
    return [
      ?await _repository.removeFromCollection(
        _entryId,
        reason: event.reason,
        removedOn: event.removedOn,
      ),
    ];
  }

  void _onActionCleared(
    CollectionEntryActionCleared event,
    Emitter<CollectionEntryState> emit,
  ) {
    switch (state.action) {
      case CollectionEntryAction.saved ||
          CollectionEntryAction.saveFailed ||
          CollectionEntryAction.removeFailed:
        emit(state.withAction(CollectionEntryAction.idle));
      case CollectionEntryAction.removed:
        // The screen couldn't close on it. Gone once the row is: the null the
        // removal caused was ignored while it was under way.
        emit(
          state
              .withView(_absent ? CollectionEntryView.gone : state.view)
              .withCopies(_copies)
              .withAction(CollectionEntryAction.idle),
        );
      case CollectionEntryAction.idle ||
          CollectionEntryAction.saving ||
          CollectionEntryAction.removing:
        break;
    }
  }

  @override
  Future<void> close() async {
    _closing = true;
    await _hydrationUpdates?.cancel();
    await _watch.cancel();
    await _copiesWatch.cancel();
    return super.close();
  }
}
