import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_collection/src/sync/collection_sync.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart';

/// What happens to the sheet that adds a copy (#1134).
sealed class AddCopyEvent extends Equatable {
  const AddCopyEvent();

  @override
  List<Object?> get props => [];
}

/// The form was submitted, saying [draft] of the copy.
final class AddCopySubmitted extends AddCopyEvent {
  const AddCopySubmitted(this.draft);

  final CopyDraft draft;

  @override
  List<Object?> get props => [draft];
}

/// The form was edited, so a failure says nothing of it any more.
final class AddCopyEdited extends AddCopyEvent {
  const AddCopyEdited();
}

enum AddCopyStatus {
  /// Nothing under way.
  editing,

  /// The copy is being written and sent.
  submitting,

  /// The copy is in the collection. See [AddCopyState.sync].
  added,

  /// The entry owns the most copies it can: [AddCopyState.held].
  full,

  /// The entry isn't in the collection any more, so there is none.
  gone,

  /// The copy couldn't be written, so there is none.
  failed,
}

/// What the sheet that adds a copy is doing.
final class AddCopyState extends Equatable {
  const AddCopyState({
    this.status = AddCopyStatus.editing,
    this.sync,
    this.held = 0,
  });

  final AddCopyStatus status;

  /// What became of the send, set with [AddCopyStatus.added].
  final CollectionSync? sync;

  /// The copies the entry owns, set with [AddCopyStatus.full].
  final int held;

  @override
  List<Object?> get props => [status, sync, held];
}

/// Adds one copy to an entry the user owns (#1134).
///
/// A queued write: [GameCollectionRepository.addCopy] writes the copy and
/// queues the op that makes it, and the bloc sends that at once
/// ([SendQueuedOpNow.sendNow]), as every write that queues one does. So it
/// works with no connection, and whatever the send's outcome the copy is in
/// the collection.
///
/// One bloc adds one copy: a submit while it is being added, or once it has
/// been, does nothing. A failed write adds none, and can be tried again.
///
/// Nothing here logs what was said about the copy, nor the text of an error
/// that could: a failed statement prints the values it was bound to.
class AddCopyBloc extends Bloc<AddCopyEvent, AddCopyState> {
  AddCopyBloc({
    required this._repository,
    required this._sender,
    required this._entryId,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.collection.add_copy'),
       super(const AddCopyState()) {
    on<AddCopySubmitted>(_onSubmitted);
    on<AddCopyEdited>(_onEdited);
  }

  final GameCollectionRepository _repository;
  final SyncOperationSender _sender;

  /// The entry, under the id it had as the sheet opened. The repository follows
  /// it where it has moved since.
  final String _entryId;
  final BgeLogger _logger;

  Future<void> _onSubmitted(
    AddCopySubmitted event,
    Emitter<AddCopyState> emit,
  ) async {
    // A state guard rather than `droppable()`: `added` outlives this run, and
    // the sheet that submits is still there for its exit.
    if (state.status == AddCopyStatus.submitting ||
        state.status == AddCopyStatus.added) {
      return;
    }
    emit(const AddCopyState(status: AddCopyStatus.submitting));

    final QueuedCollectionOp queued;
    try {
      queued = await _repository.addCopy(
        collectionId: _entryId,
        draft: event.draft,
      );
    } on CollectionCopyLimitExceeded catch (error) {
      // Not a failure: a copy that goes makes room.
      _logger.info(
        'The entry holds the most copies it can',
        context: {'held': error.held},
      );
      return emit(
        AddCopyState(status: AddCopyStatus.full, held: error.held),
      );
    } on CollectionEntryNotFound {
      // Removed while the sheet was open, perhaps on another device.
      _logger.info('The entry to add a copy to is gone');
      return emit(const AddCopyState(status: AddCopyStatus.gone));
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Adding a copy failed',
        stackTrace: stackTrace,
        context: {'error': '${error.runtimeType}'},
      );
      return emit(const AddCopyState(status: AddCopyStatus.failed));
    }

    final delivery = await _sender.sendNow(
      queued.syncQueueId,
      queued.operation,
      onClaimFailed: (error, stackTrace) => _logger.error(
        'Could not claim the queued copy; left queued',
        stackTrace: stackTrace,
        context: {'error': '${error.runtimeType}'},
      ),
    );
    emit(
      AddCopyState(
        status: AddCopyStatus.added,
        sync: CollectionSync.of(delivery),
      ),
    );
  }

  void _onEdited(AddCopyEdited event, Emitter<AddCopyState> emit) {
    switch (state.status) {
      case AddCopyStatus.full || AddCopyStatus.gone || AddCopyStatus.failed:
        emit(const AddCopyState());
      case AddCopyStatus.editing ||
          AddCopyStatus.submitting ||
          AddCopyStatus.added:
        break;
    }
  }
}
