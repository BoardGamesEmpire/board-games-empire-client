import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_collection/src/add/add_to_collection_event.dart';
import 'package:game_collection/src/add/add_to_collection_state.dart';
import 'package:game_collection/src/sync/collection_sync.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart';

/// Drives the add sheet (#45): adds a game to the user's collection on the
/// platform game chosen (#708), and says what is already there on the
/// platform and medium chosen.
///
/// The platform travels in the events rather than in the bloc, since the
/// sheet chooses it: [AddToCollectionChoiceChanged] says what is chosen, and
/// [AddToCollectionSubmitted] what to add.
///
/// ## The entry already there
///
/// Choosing a platform and a medium watches the platform's live entries
/// ([GameCollectionRepository.watchEntriesForPlatformGames]) for the one on
/// that medium, so the sheet can say what the add makes: an add on a medium
/// already owned raises its quantity. The sheet offers only the mediums free
/// when it opened, so this is the rare case of one added since (#708). A
/// removed entry is no live one: it reads as absent, and gets no note, and
/// adding it again starts over. A choice with no medium has nothing to watch,
/// and clears the entry shown.
///
/// The entry shown follows the stored one, which a hydrate can change under
/// the open sheet (#1134). Not while an add is under way, nor once it has
/// landed: the add's own write would show as copies already there. What
/// changed meanwhile shows once the add has failed.
///
/// What an earlier choice's watch read is dropped once a later choice is made
/// (#773), so the entry shown is always the one for the choice on screen. A
/// failed watch is logged and shows what was last read: the add itself still
/// works, or fails on its own.
///
/// ## The add
///
/// [GameCollectionRepository.addToCollection] writes the entry and its copies,
/// and queues the changes that make them: one for each copy, and one more for
/// a rating or comment on a game already owned (#1134). The bloc sends them at
/// once, in the order they were queued ([SendQueuedOpNow.sendNow]), as every
/// write that queues one does. [AddToCollectionState.sync] is the worst of
/// their outcomes, and [AddToCollectionState.changes] how many there were.
/// [AddToCollectionState.copiesAdded] says whether they added the game or only
/// copies of it, going by what was queued: the repository decides that over
/// the entry as stored, which the one shown may be older than.
/// Whatever it is, the entry is in the collection: a send that doesn't reach
/// the server, or that waits behind an earlier change to the entry, leaves the
/// op for the drain.
///
/// A failed send, or a claim that throws, is the last one made. Its op stays
/// queued ahead of the rest, so the sender would hold back each of them
/// without a request; the drain sends them in order. A refused one is out of
/// the way, so those after it are sent.
///
/// A submit while one is running is ignored. A failed write is logged and
/// shown until the user edits the form. Nothing is thrown out of the bloc: a
/// session ending under the sheet closes its watch and makes its repository
/// throw, and that reads as a failed add.
///
/// The bloc doesn't validate what it is sent. The sheet's form does: a
/// platform game and a medium, a quantity of 1 or more that the entry has room
/// for, a rating from 1 to 10 or none, and a comment that is not blank or
/// none. The form counts the watched entry, which may not have been read yet,
/// or may be older than the entry stored, so the repository checks the total
/// again. An add it refuses at the limit ends
/// [AddToCollectionStatus.quantityTooMany], not a failure, with the copies the
/// refusal counted as [AddToCollectionState.held], so the form counts them too
/// and a second submit isn't refused the same way (#676).
class AddToCollectionBloc
    extends Bloc<AddToCollectionEvent, AddToCollectionState> {
  AddToCollectionBloc({
    required this._repository,
    required this._sender,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.collection.add'),
       super(const AddToCollectionState()) {
    on<AddToCollectionChoiceChanged>(_onChoiceChanged);
    on<AddToCollectionEntryChanged>(_onEntryChanged);
    on<AddToCollectionSubmitted>(_onSubmitted);
    on<AddToCollectionFailureCleared>(_onFailureCleared);
  }

  final GameCollectionRepository _repository;
  final SyncOperationSender _sender;
  final BgeLogger _logger;

  /// The watch of the entries on the platform chosen, or null while there is
  /// no medium.
  StreamSubscription<List<GameCollection>>? _entries;

  /// The latest watch's number; what a watch read counts only while it is
  /// still the latest (#773).
  int _watch = 0;

  /// The entry the latest watch last read, which [state] leaves out while an
  /// add is under way.
  GameCollection? _stored;

  /// Set as [close] begins, so a choice that reaches the bloc while it closes
  /// opens no watch that [close] has already gone past.
  bool _closing = false;

  void _onChoiceChanged(
    AddToCollectionChoiceChanged event,
    Emitter<AddToCollectionState> emit,
  ) {
    emit(
      AddToCollectionState(
        platformGameId: event.platformGameId,
        medium: event.medium,
        status: state.status,
      ),
    );
    _watchEntry(event.platformGameId, event.medium);
  }

  /// Watches the live entry for [platformGameId] on [medium] in place of the
  /// one watched before, or nothing without a medium.
  void _watchEntry(String platformGameId, GameMedium? medium) {
    // Taken before the early return, so a cleared medium retires what the
    // watch before it read.
    final watch = ++_watch;
    unawaited(_entries?.cancel());
    _entries = null;
    _stored = null;
    if (medium == null || _closing) return;
    _entries = _repository
        .watchEntriesForPlatformGames({platformGameId})
        .listen(
          (entries) => add(
            AddToCollectionEntryChanged(
              entries.where((entry) => entry.medium == medium).firstOrNull,
              watch: watch,
            ),
          ),
          onError: (Object error, StackTrace stackTrace) => _logger.warn(
            'Watching the entry already in the collection failed',
            error: error,
            stackTrace: stackTrace,
          ),
        );
  }

  void _onEntryChanged(
    AddToCollectionEntryChanged event,
    Emitter<AddToCollectionState> emit,
  ) {
    // Any later choice owns the entry shown now, even one back to this same
    // pair: comparing the pair would let this older answer overwrite its
    // newer one (#773).
    if (event.watch != _watch) return;
    _stored = event.entry;
    switch (state.status) {
      case AddToCollectionStatus.submitting || AddToCollectionStatus.added:
        return;
      case AddToCollectionStatus.editing ||
          AddToCollectionStatus.failed ||
          AddToCollectionStatus.quantityTooMany:
        emit(state.withStored(event.entry));
    }
  }

  Future<void> _onSubmitted(
    AddToCollectionSubmitted event,
    Emitter<AddToCollectionState> emit,
  ) async {
    if (state.status == AddToCollectionStatus.submitting) return;
    emit(state.withStatus(AddToCollectionStatus.submitting));

    final ({GameCollection entry, List<QueuedCollectionOp> queued}) added;
    try {
      added = await _repository.addToCollection(
        platformGameId: event.platformGameId,
        medium: event.medium,
        quantity: event.quantity,
        rating: event.rating,
        comment: event.comment,
      );
    } on CollectionCopyLimitExceeded catch (error) {
      // Not a failure: the copies field says so, and the add can be sent
      // again once they are changed (#676).
      _logger.info(
        'The add passes the most copies an entry holds',
        error: error,
      );
      // What the refusal counted, over the entry read: that one hadn't
      // answered, or is older.
      return emit(
        state.withStored(
          _stored,
          // None when the request alone passed the limit, whatever is owned.
          held: error.held == 0 ? null : error.held,
          status: AddToCollectionStatus.quantityTooMany,
        ),
      );
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Adding to the collection failed',
        error: error,
        stackTrace: stackTrace,
      );
      return emit(
        state.withStored(
          _stored,
          held: _stored == state.existing ? state.held : null,
          status: AddToCollectionStatus.failed,
        ),
      );
    }

    // From here the entry is written and queued, so every outcome is an add;
    // only `sync` varies.
    final deliveries = <SyncDelivery>[];
    var claimFailed = false;
    for (final (:syncQueueId, :operation) in added.queued) {
      final delivery = await _sender.sendNow(
        syncQueueId,
        operation,
        onClaimFailed: (error, stackTrace) {
          claimFailed = true;
          _logger.error(
            'Could not claim the queued add; left queued',
            error: error,
            stackTrace: stackTrace,
          );
        },
      );
      deliveries.add(delivery);
      // It stays ahead of the rest, which would each be held behind it. A
      // claim that threw leaves it there too, and a queue disposed with its
      // session would throw for every one of the rest.
      if (delivery is SyncFailed || claimFailed) break;
    }
    emit(
      state.withStatus(
        AddToCollectionStatus.added,
        sync: CollectionSync.worstOf(deliveries),
        changes: added.queued.length,
        copiesAdded: _copiesAdded(added.queued),
      ),
    );
  }

  /// The copies [queued] adds to an entry that was there, or null when it adds
  /// the entry.
  static int? _copiesAdded(List<QueuedCollectionOp> queued) {
    final operations = queued.map((op) => op.operation);
    return operations.any((op) => op is AddToCollectionOperation)
        ? null
        : operations.whereType<AddCopyOperation>().length;
  }

  void _onFailureCleared(
    AddToCollectionFailureCleared event,
    Emitter<AddToCollectionState> emit,
  ) {
    if (state.status == AddToCollectionStatus.failed ||
        state.status == AddToCollectionStatus.quantityTooMany) {
      emit(state.withStatus(AddToCollectionStatus.editing));
    }
  }

  @override
  Future<void> close() async {
    _closing = true;
    await _entries?.cancel();
    return super.close();
  }
}
