import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_collection/src/copies/copy_event.dart';
import 'package:game_collection/src/copies/copy_state.dart';
import 'package:hydration/hydration.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart';

/// Drives one copy's page (#1134).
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
class CopyBloc extends Bloc<CopyEvent, CopyState> {
  CopyBloc({
    required this._repository,
    required String entryId,
    required this._copyId,
    Stream<Hydration>? hydration,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.collection.copy'),
       super(const CopyState()) {
    on<CopyEntryChanged>(_onEntryChanged);
    on<CopyCopiesChanged>(_onCopiesChanged);
    on<CopyEntryWatchFailed>(_onEntryWatchFailed);
    on<CopyCopiesWatchFailed>(_onCopiesWatchFailed);
    on<CopyWatchEnded>(_onWatchEnded);
    on<CopyRetried>(_onRetried);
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

  /// Whether the copy has ever been shown. See "Before the cache has it".
  bool _everReady = false;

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
    if (item != null && copy != null) {
      _everReady = true;
      return emit(CopyState(view: CopyView.ready, copy: copy, item: item));
    }
    // Not in the cache yet is not removed: loading until the hydrate settles,
    // as it is again once the watch that failed has answered.
    if (_mayStillArrive) {
      if (state.view == CopyView.error) _emitKeeping(emit, CopyView.loading);
      return;
    }
    // Names the entry where the copy was never read, so the state has none.
    emit(
      CopyState(
        view: CopyView.gone,
        copy: state.copy,
        item: state.item ?? item,
      ),
    );
  }

  /// Emits [view] over what was last shown.
  void _emitKeeping(Emitter<CopyState> emit, CopyView view) =>
      emit(CopyState(view: view, copy: state.copy, item: state.item));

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
