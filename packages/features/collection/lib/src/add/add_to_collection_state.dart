import 'package:equatable/equatable.dart';
import 'package:game_collection/src/sync/collection_sync.dart';
import 'package:models/domain.dart';

/// Where an add stands.
enum AddToCollectionStatus {
  /// The form is open for changes.
  editing,

  /// The add is being written and sent. Another submit is ignored
  /// meanwhile.
  submitting,

  /// The add failed and nothing was saved. The form keeps what was typed.
  failed,

  /// The add would take the entry past the most copies it can own, and
  /// nothing was saved. The form keeps what was typed and shows the copies
  /// field's own error instead of a failure (#676). See
  /// [AddToCollectionState.held].
  quantityTooMany,

  /// The game is in the collection: see [AddToCollectionState.sync] for
  /// whether the server has it.
  added,
}

/// What the add sheet is showing (#45).
final class AddToCollectionState extends Equatable {
  const AddToCollectionState({
    this.platformGameId,
    this.medium,
    this.existing,
    this.held,
    this.status = AddToCollectionStatus.editing,
    this.sync,
    this.changes = 1,
    this.copiesAdded,
  });

  /// The platform game chosen, or null until one is.
  final String? platformGameId;

  /// The medium chosen, or null until one is.
  final GameMedium? medium;

  /// The live entry already in the collection for [platformGameId] on
  /// [medium], as it is stored now, or null: none is, the watch hasn't
  /// answered, or it failed. An add on it raises its quantity.
  final GameCollection? existing;

  /// The copies the last refusal at the limit counted, until the stored entry
  /// changes or another choice is made, and null otherwise. It counts where
  /// [existing] is older, or hasn't been read (#676).
  final int? held;

  /// The copies owned of [platformGameId] on [medium], as far as is known. An
  /// entry that was removed owns none (#1134).
  int get owned => held ?? existing?.quantity ?? 0;

  final AddToCollectionStatus status;

  /// What became of the add's sends, the worst of them, set with
  /// [AddToCollectionStatus.added].
  final CollectionSync? sync;

  /// How many changes the add queued, each with a send of its own (#1134), set
  /// with [AddToCollectionStatus.added]. With more than one, [sync] may be
  /// true of some and not of the rest.
  final int changes;

  /// The copies the add made of a game already owned, or null when it added
  /// the game itself (#1134). Set with [AddToCollectionStatus.added].
  final int? copiesAdded;

  /// This state at [next], keeping the choice and what is owned. [sync],
  /// [changes] and [copiesAdded] go with [AddToCollectionStatus.added].
  AddToCollectionState withStatus(
    AddToCollectionStatus next, {
    CollectionSync? sync,
    int changes = 1,
    int? copiesAdded,
  }) => AddToCollectionState(
    platformGameId: platformGameId,
    medium: medium,
    existing: existing,
    held: held,
    status: next,
    sync: sync,
    changes: changes,
    copiesAdded: copiesAdded,
  );

  /// This state with [stored] as the entry there now, at [status] unless null.
  /// [held] is not carried over: an entry just read is newer than what an
  /// earlier refusal counted.
  AddToCollectionState withStored(
    GameCollection? stored, {
    int? held,
    AddToCollectionStatus? status,
  }) => AddToCollectionState(
    platformGameId: platformGameId,
    medium: medium,
    existing: stored,
    held: held,
    status: status ?? this.status,
  );

  @override
  List<Object?> get props => [
    platformGameId,
    medium,
    existing,
    held,
    status,
    sync,
    changes,
    copiesAdded,
  ];
}
