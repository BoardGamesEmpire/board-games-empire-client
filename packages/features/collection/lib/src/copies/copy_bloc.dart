import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_collection/src/copies/copy_event.dart';
import 'package:game_collection/src/copies/copy_state.dart';
import 'package:game_collection/src/sync/collection_sync.dart';
import 'package:hydration/hydration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

/// Drives one copy's page (#1134): what it shows, its edit and its removal.
///
/// ## What it watches
///
/// [GameCollectionRepository.watchCopies], for the copy, and
/// [GameCollectionRepository.watchCollectionListItem], for the entry it is of:
/// the game's title, and whether its copies are physical. It is `ready` once
/// both have answered with one. A copy that isn't among its entry's, for
/// whatever reason, and one whose entry isn't there, is `gone`; one that comes
/// back, as when its removal is discarded, is `ready` again.
///
/// A failed watch is `error`, logged, until that watch answers again or a
/// [CopyRetried] watches both anew. A watch that closes while the view is
/// still `loading` (the session ended) is `error` too; one that closes later
/// changes nothing.
///
/// ## Ids that change
///
/// A copy added on this device is listed under its local id until its add is
/// acknowledged, and then under the server's. Once its id is no longer listed,
/// the bloc asks [GameCollectionRepository.reconciledCopyId] where it went and
/// follows it there. Only the repository's own word moves it: that answers for
/// this session alone, so a local id opened again after a reload is `gone`.
///
/// The entry's id moves the same way (#693), and is followed on its null as
/// the entry page's bloc follows it, through
/// [GameCollectionRepository.reconciledCollectionEntryId]. What was last read
/// stays until the new watch answers. The watch on the copies goes on through
/// the move by itself.
///
/// No id is followed twice, so moves that loop end.
///
/// ## Before the cache has it
///
/// A copy that isn't in the cache yet is not one that was removed. As on the
/// entry page, one not found before any was read stays `loading` while the
/// hydration status says a pass could still bring it.
///
/// ## An edit
///
/// A direct write: it goes to the server
/// ([GameCollectionRemoteDataSource.updateCopy]) and nothing is kept on this
/// device but the answer. [CopyEditSubmitted] carries the whole form and the
/// copy it opened on, and what is sent is what differs between the two. An
/// edit that changes nothing makes no call and is `saved` with `changed` false.
///
/// Once it lands, the answer is stored over the cached copy
/// ([GameCollectionRepository.writeOwnedCopy]), so the edit shows at once, and
/// the entry is read again through [_refresh], which isn't waited for. The
/// server has the edit whatever becomes of either, so it is `saved`.
///
/// An edit that got no usable answer may have landed all the same, so the
/// collection is read again and the fields it sent are named
/// ([CopyState.sent]). Sending the identical patch again is harmless. Any other
/// has to say what those fields are now ([CopyEditSubmitted.resend]), or what
/// the lost one set would stand.
///
/// A copy or an entry the server doesn't have is `gone`, though this device may
/// still list it. It stays gone until the cache has lost it and has it again.
///
/// On web every tab shares one session cookie, and a sign-in in another tab can
/// move it to another user under this page (#432), so [_confirmSession] is
/// asked before an edit goes out. A no, or a throw, sends nothing and is
/// [CopyEditFailure.failed]. Null, as on native, is always yes.
///
/// ## A removal
///
/// A queued write: [GameCollectionRepository.removeCopy] writes it and queues
/// the op that makes it, and the bloc sends that at once
/// ([SendQueuedOpNow.sendNow]), as every write that queues one does. So it
/// works with no connection, and whatever the send's outcome
/// ([CopyState.sync]) the copy is removed here. A removal of a copy already
/// removed queues nothing and ends `removed` with no sync.
///
/// It removes the copy the page shows, under the id that has by then, and no
/// other. One whose add was acknowledged in the moment before, so that the
/// repository has it under the server's id alone, is followed there. Where the
/// repository knows no such move, the copy stands for nothing, and no other is
/// taken in its place.
///
/// From when it begins, the copy and the entry going are its own doing, and not
/// shown as `gone`. The entry goes with the last copy owned, which the page is
/// told ([CopyState.leftCollection]). That is read once the send has settled,
/// since the server's answer can bring a copy this device didn't have.
///
/// A removal that couldn't be written is `removeFailed`, or `removed` where the
/// copy isn't there by then, which is what was asked.
///
/// Nothing here logs what an edit or a removal holds, nor the text of an error
/// that could: a failed statement prints the values it was bound to.
class CopyBloc extends Bloc<CopyEvent, CopyState> {
  CopyBloc({
    required this._repository,
    required this._remote,
    required this._sender,
    required String entryId,
    required this._copyId,
    Stream<Hydration>? hydration,
    this._confirmSession,
    this._refresh,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.collection.copy'),
       super(const CopyState()) {
    on<CopyEntryChanged>(_onEntryChanged);
    on<CopyCopiesChanged>(_onCopiesChanged);
    on<CopyEntryWatchFailed>(_onEntryWatchFailed);
    on<CopyCopiesWatchFailed>(_onCopiesWatchFailed);
    on<CopyWatchEnded>(_onWatchEnded);
    on<CopyRetried>(_onRetried);
    on<CopyEditSubmitted>(_onEditSubmitted);
    on<CopyRemoveConfirmed>(_onRemoveConfirmed);
    on<CopyActionCleared>(_onActionCleared);
    on<CopyHydrationUpdated>(_onHydrationUpdated);
    on<CopyHydrationEnded>(_onHydrationEnded);

    _entryId = _repository.reconciledCollectionEntryId(entryId) ?? entryId;
    _followedEntries.addAll({entryId, _entryId});
    _followedCopies.add(_copyId);
    _entryWatch = _watchEntry();
    _copiesWatch = _watchCopies();
    _hasHydrationSource = hydration != null;
    _hydrationUpdates = hydration?.listen(
      (reading) => add(CopyHydrationUpdated(reading)),
      onError: (Object error, StackTrace stackTrace) => _logger.warn(
        'The collection hydration status stream failed',
        error: error,
        stackTrace: stackTrace,
      ),
      onDone: () => add(const CopyHydrationEnded()),
    );
  }

  /// The entry the copy is of: the id the page was opened on, or the server's
  /// once an add's reconcile moved it there (#693).
  String get entryId => _entryId;
  late String _entryId;

  /// The copy shown: the id the page was opened on, or the server's once its
  /// add was acknowledged.
  String get copyId => _copyId;
  String _copyId;

  /// Every id this bloc has been on, so a move back to one is not followed.
  final Set<String> _followedEntries = {};
  final Set<String> _followedCopies = {};

  final GameCollectionRepository _repository;
  final GameCollectionRemoteDataSource _remote;
  final SyncOperationSender _sender;
  final Future<bool> Function()? _confirmSession;

  /// Reads the collection again, in a pass that starts after the call. Null
  /// where the composition runs none.
  final Future<void> Function()? _refresh;
  final BgeLogger _logger;

  /// The current watches: the constructor's, or the last retry's, and for the
  /// entry the last move's.
  late StreamSubscription<GameCollectionListItem?> _entryWatch;
  late StreamSubscription<List<CollectionCopy>> _copiesWatch;

  StreamSubscription<Hydration>? _hydrationUpdates;

  /// Set as [close] begins, so nothing opens a watch [close] has gone past.
  bool _closing = false;

  /// Whether the entry's watch has answered, with a row or with none, and the
  /// row it last answered with. One it moves off stands until the next answers.
  bool _entryRead = false;
  GameCollectionListItem? _item;

  /// The entry's copies as last read, or null until they have been.
  List<CollectionCopy>? _copies;

  /// Whether each watch failed, and hasn't answered since.
  bool _entryFailed = false;
  bool _copiesFailed = false;

  bool get _removalBegun =>
      state.action == CopyAction.removing || state.action == CopyAction.removed;

  bool get _busy => state.action == CopyAction.saving || _removalBegun;

  /// Whether a watch last said that there is no such entry, or no such copy of
  /// it.
  bool get _absent {
    final copies = _copies;
    return (_entryRead && _item == null) ||
        (copies != null && _copyIn(copies) == null);
  }

  /// Whether the copy has ever been shown. See "Before the cache has it".
  bool _everReady = false;

  /// Whether the server said it has no such copy, and the cache has listed it
  /// ever since.
  bool _refusedAsGone = false;

  /// What the hydrate last said, and whether there is a status to say it,
  /// whether it has spoken, and whether its stream has closed.
  Hydration _hydration = const Hydration();
  bool _hasHydrationSource = false;
  bool _hydrationSeen = false;
  bool _hydrationDone = false;

  StreamSubscription<GameCollectionListItem?> _watchEntry() {
    final entryId = _entryId;
    return _repository
        .watchCollectionListItem(entryId)
        .listen(
          (item) => add(CopyEntryChanged(item, entryId: entryId)),
          onError: (Object error, StackTrace stackTrace) {
            _logger.warn(
              "Watching the copy's collection entry failed",
              error: error,
              stackTrace: stackTrace,
            );
            add(CopyEntryWatchFailed(entryId: entryId));
          },
          onDone: () => add(CopyWatchEnded(entryId: entryId)),
        );
  }

  StreamSubscription<List<CollectionCopy>> _watchCopies() => _repository
      .watchCopies(_entryId)
      .listen(
        (copies) => add(CopyCopiesChanged(copies)),
        onError: (Object error, StackTrace stackTrace) {
          _logger.warn(
            "Watching the collection entry's copies failed",
            error: error,
            stackTrace: stackTrace,
          );
          add(const CopyCopiesWatchFailed());
        },
        onDone: () => add(const CopyWatchEnded()),
      );

  /// Whether a watch event was read for an entry id this bloc has moved off:
  /// queued before the move, it says nothing of the entry now watched.
  bool _isStale(String entryId) => entryId != _entryId;

  void _onEntryChanged(CopyEntryChanged event, Emitter<CopyState> emit) {
    if (_isStale(event.entryId)) return;
    if (event.item == null && _followEntry()) return;
    _entryRead = true;
    _entryFailed = false;
    _item = event.item;
    _show(emit);
  }

  void _onCopiesChanged(CopyCopiesChanged event, Emitter<CopyState> emit) {
    _copiesFailed = false;
    _copies = event.copies;
    _show(emit);
  }

  /// Moves the bloc onto the id an add's reconcile moved its entry to, if one
  /// has, and watches that. Whether it moved.
  bool _followEntry() {
    final movedTo = _repository.reconciledCollectionEntryId(_entryId);
    if (movedTo == null || !_followedEntries.add(movedTo)) return false;
    _entryId = movedTo;
    if (!_closing) {
      unawaited(_entryWatch.cancel());
      _entryWatch = _watchEntry();
    }
    return true;
  }

  /// This page's copy in [copies], following it where its own add moved it, or
  /// null where it isn't there.
  CollectionCopy? _copyIn(List<CollectionCopy> copies) {
    while (true) {
      for (final copy in copies) {
        if (copy.id == _copyId) return copy;
      }
      final movedTo = _repository.reconciledCopyId(_copyId);
      if (movedTo == null || !_followedCopies.add(movedTo)) return null;
      _copyId = movedTo;
    }
  }

  /// Whether a copy never shown could still arrive with the hydrate, as the
  /// entry page's bloc has it: no pass this session has landed rows, and one is
  /// running or the status hasn't spoken. A status that closed can't say more.
  bool get _mayStillArrive {
    if (_everReady || _hydration.everRefreshed || _hydrationDone) return false;
    return _hydration.state == HydrationState.running ||
        (_hasHydrationSource && !_hydrationSeen);
  }

  /// Emits what the watches have said between them, once both have.
  void _show(Emitter<CopyState> emit) {
    if (_entryFailed || _copiesFailed) {
      return _emitKeeping(emit, CopyView.error);
    }
    final copies = _copies;
    if (!_entryRead || copies == null) return;

    final item = _item;
    final copy = _copyIn(copies);
    // The cache has lost it too, so one it has again is another answer.
    if (copy == null) _refusedAsGone = false;
    if (item != null && copy != null && !_refusedAsGone) {
      _everReady = true;
      return emit(state.withView(CopyView.ready, copy: copy, item: item));
    }
    // The bloc's own removal takes the copy, and the entry with its last one.
    if (_removalBegun) return;
    // Not in the cache yet is not removed: loading until the hydrate settles,
    // as it is again once the watch that failed has answered.
    if (_mayStillArrive) {
      if (state.view == CopyView.error) _emitKeeping(emit, CopyView.loading);
      return;
    }
    // Names the entry where the copy was never read, so the state has none.
    emit(state.withView(CopyView.gone, item: state.item ?? item));
  }

  /// Emits [view] over what was last shown.
  void _emitKeeping(Emitter<CopyState> emit, CopyView view) =>
      emit(state.withView(view));

  void _onEntryWatchFailed(
    CopyEntryWatchFailed event,
    Emitter<CopyState> emit,
  ) {
    if (_isStale(event.entryId)) return;
    _entryFailed = true;
    _show(emit);
  }

  void _onCopiesWatchFailed(
    CopyCopiesWatchFailed event,
    Emitter<CopyState> emit,
  ) {
    _copiesFailed = true;
    _show(emit);
  }

  void _onWatchEnded(CopyWatchEnded event, Emitter<CopyState> emit) {
    final entryId = event.entryId;
    if (entryId != null && _isStale(entryId)) return;
    // After the copy was read the page keeps showing it. A watch closed while
    // loading (a disposed session's repository) never will answer.
    if (state.view != CopyView.loading) return;
    _logger.warn("A watch for the copy's page closed before answering");
    _emitKeeping(emit, CopyView.error);
  }

  void _onRetried(CopyRetried event, Emitter<CopyState> emit) {
    if (_closing || state.view != CopyView.error) return;
    _emitKeeping(emit, CopyView.loading);
    _entryRead = _entryFailed = _copiesFailed = false;
    _item = null;
    _copies = null;
    unawaited(_entryWatch.cancel());
    unawaited(_copiesWatch.cancel());
    _entryWatch = _watchEntry();
    _copiesWatch = _watchCopies();
  }

  /// Guarded by the state rather than `droppable()`: the page is busy with an
  /// edit or a removal, whichever handler runs it, and `removed` outlives its
  /// own.
  Future<void> _onEditSubmitted(
    CopyEditSubmitted event,
    Emitter<CopyState> emit,
  ) async {
    if (_busy) return;
    final (:set, :clear) = _changes(event);
    final sent = {...set.fields, ...clear};
    if (sent.isEmpty) {
      return emit(state.withAction(CopyAction.saved, changed: false));
    }
    emit(state.withAction(CopyAction.saving));
    if (!await _confirmed()) return emit(_failed(CopyEditFailure.failed));

    final CollectionCopy copy;
    try {
      copy = await _remote.updateCopy(
        _entryId,
        _copyId,
        set: set,
        clear: clear,
      );
    } on GameCollectionRemoteException catch (error, stackTrace) {
      final failure = _failureOf(error);
      // The exception's own text names what failed and the status, never what
      // was sent or answered.
      _logger.warn(
        'The server did not take the edit of a copy',
        error: error,
        stackTrace: stackTrace,
      );
      switch (failure) {
        case CopyEditFailure.gone:
          _refusedAsGone = true;
          // So the cache loses what the server doesn't have.
          _readAgain();
          return emit(
            state
                .withView(CopyView.gone)
                .withAction(
                  CopyAction.saveFailed,
                  failure: failure,
                  sent: sent,
                ),
          );
        case CopyEditFailure.failed:
          // It may have landed.
          _readAgain();
        case CopyEditFailure.dateInFuture ||
            CopyEditFailure.dateOrder ||
            CopyEditFailure.currencyUnknown ||
            CopyEditFailure.rejected:
          break;
      }
      return emit(_failed(failure, sent: sent));
    } on Object catch (error, stackTrace) {
      _warn('Sending the edit of a copy failed', error, stackTrace);
      _readAgain();
      return emit(_failed(CopyEditFailure.failed, sent: sent));
    }

    // From here the server has it, so it is saved whatever else fails.
    try {
      await _repository.writeOwnedCopy(_entryId, copy);
    } on Object catch (error, stackTrace) {
      _warn('Storing the edited copy failed', error, stackTrace);
    }
    _readAgain();
    emit(state.withAction(CopyAction.saved));
  }

  CopyState _failed(
    CopyEditFailure failure, {
    Set<CopyField> sent = const {},
  }) => state.withAction(CopyAction.saveFailed, failure: failure, sent: sent);

  /// Whether the session is still the user's, as far as can be told.
  Future<bool> _confirmed() async {
    final confirm = _confirmSession;
    if (confirm == null) return true;
    try {
      return await confirm();
    } on Object catch (error, stackTrace) {
      _warn('Confirming the session failed', error, stackTrace);
      return false;
    }
  }

  static CopyEditFailure _failureOf(GameCollectionRemoteException error) =>
      switch (error) {
        GameCollectionCopyNotFoundException() ||
        GameCollectionNotFoundException() => CopyEditFailure.gone,
        // A success that couldn't be read, which a proxy's page can be.
        GameCollectionRemotePermanentException(:final statusCode?)
            when statusCode < 300 =>
          CopyEditFailure.failed,
        GameCollectionRemotePermanentException(:final code) => switch (code) {
          CollectionErrorCode.dateInFuture => CopyEditFailure.dateInFuture,
          CollectionErrorCode.dateOrder => CopyEditFailure.dateOrder,
          CollectionErrorCode.currencyUnknown =>
            CopyEditFailure.currencyUnknown,
          _ => CopyEditFailure.rejected,
        },
        GameCollectionRemoteTransientException() ||
        GameCollectionAlreadyRemovedException() => CopyEditFailure.failed,
      };

  /// What [event]'s form changes in its base, what it sets and what it clears,
  /// with the fields it sends whether they changed or not. The base's text is
  /// compared as the form sends it, so blank text of it is none.
  static ({CopyDraft set, Set<CopyField> clear}) _changes(
    CopyEditSubmitted event,
  ) {
    final CopyEditSubmitted(:base, :draft, :resend) = event;
    final clear = <CopyField>{};
    // [now] where it is sent, noting it where it clears the field.
    T? change<T extends Object>(CopyField field, T? was, T? now) {
      if (now == was && !resend.contains(field)) return null;
      if (now == null) clear.add(field);
      return now;
    }

    final set = CopyDraft(
      condition: change(CopyField.condition, base.condition, draft.condition),
      acquiredOn: change(
        CopyField.acquiredOn,
        base.acquiredOn,
        draft.acquiredOn,
      ),
      acquiredFrom: change(
        CopyField.acquiredFrom,
        CopyDraft.trimmedOrNone(base.acquiredFrom),
        draft.acquiredFrom,
      ),
      pricePaid: change(CopyField.pricePaid, base.pricePaid, draft.pricePaid),
      currentValue: change(
        CopyField.currentValue,
        base.currentValue,
        draft.currentValue,
      ),
      note: change(
        CopyField.note,
        CopyDraft.writtenOrNone(base.note),
        draft.note,
      ),
    );
    return (set: set, clear: clear);
  }

  /// Starts a read of the collection, and doesn't wait for it.
  void _readAgain() {
    final refresh = _refresh;
    if (refresh == null) return;
    unawaited(
      Future.sync(refresh).catchError((Object error, StackTrace stackTrace) {
        // A refresher reports through its own status; this is a backstop.
        _warn('Reading the collection after an edit failed', error, stackTrace);
      }),
    );
  }

  /// Logs a failure by its type alone: its text could hold what the edit does.
  void _warn(String message, Object error, StackTrace stackTrace) =>
      _logger.warn(
        message,
        stackTrace: stackTrace,
        context: {'error': '${error.runtimeType}'},
      );

  Future<void> _onRemoveConfirmed(
    CopyRemoveConfirmed event,
    Emitter<CopyState> emit,
  ) async {
    final item = state.item;
    // One that went while the dialog was up is shown gone, and isn't asked for
    // again.
    if (_busy || item == null || state.view == CopyView.gone) return;
    emit(state.withAction(CopyAction.removing));

    final QueuedCollectionOp? removed;
    try {
      removed = await _remove(event);
    } on Object catch (error, stackTrace) {
      _warn('Removing a copy failed', error, stackTrace);
      if (_absent) return _emitRemoved(emit, item);
      return emit(state.withAction(CopyAction.removeFailed));
    }
    // Already removed: nothing was queued, so nothing is sent.
    if (removed == null) return _emitRemoved(emit, item);

    final delivery = await _sender.sendNow(
      removed.syncQueueId,
      removed.operation,
      onClaimFailed: (error, stackTrace) => _logger.error(
        'Could not claim the queued removal of a copy; left queued',
        stackTrace: stackTrace,
        context: {'error': '${error.runtimeType}'},
      ),
    );
    await _emitRemoved(emit, item, sync: CollectionSync.of(delivery));
  }

  /// Queues the removal of the copy the page shows.
  Future<QueuedCollectionOp?> _remove(CopyRemoveConfirmed event) async {
    Future<QueuedCollectionOp?> remove(String copyId) => _repository.removeCopy(
      collectionId: _entryId,
      copyId: copyId,
      removedOn: event.removedOn,
      reason: event.reason,
    );
    final copyId = _copyId;
    try {
      return await remove(copyId);
    } on Object {
      // Not under that id, perhaps: where it has moved, it is there instead.
      final movedTo = _repository.reconciledCopyId(copyId);
      if (movedTo == null) rethrow;
      return remove(movedTo);
    }
  }

  Future<void> _emitRemoved(
    Emitter<CopyState> emit,
    GameCollectionListItem item, {
    CollectionSync? sync,
  }) async {
    final left = await _hasLeft(item.entry);
    emit(
      state.withAction(CopyAction.removed, sync: sync, leftCollection: left),
    );
  }

  /// Whether the game of [entry] isn't in the collection any more.
  Future<bool> _hasLeft(GameCollection entry) async {
    try {
      final left = await _repository.getCollectionEntry(
        platformGameId: entry.platformGameId,
        medium: entry.medium,
      );
      return left == null;
    } on Object catch (error, stackTrace) {
      _warn('Reading the entry of a removed copy failed', error, stackTrace);
      return _item == null;
    }
  }

  void _onActionCleared(CopyActionCleared event, Emitter<CopyState> emit) {
    switch (state.action) {
      case CopyAction.saving || CopyAction.removing:
        return;
      case CopyAction.removed:
        emit(state.withAction(CopyAction.idle));
        // What the removal hid until now.
        _show(emit);
      case CopyAction.idle ||
          CopyAction.saved ||
          CopyAction.saveFailed ||
          CopyAction.removeFailed:
        emit(state.withAction(CopyAction.idle));
    }
  }

  void _onHydrationUpdated(
    CopyHydrationUpdated event,
    Emitter<CopyState> emit,
  ) {
    _hydrationSeen = true;
    _hydration = event.hydration;
    _settleAbsence(emit);
  }

  void _onHydrationEnded(CopyHydrationEnded event, Emitter<CopyState> emit) {
    _hydrationDone = true;
    _settleAbsence(emit);
  }

  /// A copy not found while the hydrate could still bring it is `gone` once it
  /// can't.
  void _settleAbsence(Emitter<CopyState> emit) {
    if (state.view == CopyView.loading) _show(emit);
  }

  @override
  Future<void> close() async {
    _closing = true;
    await _hydrationUpdates?.cancel();
    await _entryWatch.cancel();
    await _copiesWatch.cancel();
    return super.close();
  }
}
