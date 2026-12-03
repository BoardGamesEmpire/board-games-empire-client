import 'package:equatable/equatable.dart';

/// What kind of change a stuck op carries, which decides how the screen
/// describes it.
enum StuckSyncOpKind {
  addToCollection,
  updateCollection,
  removeFromCollection,
  addCopy,
  removeCopy,
  createHousehold,
  createEvent,

  /// A change to the user's collection sharing with a household (#493).
  setCollectionSharing,

  /// An exclusion of a game from a household's game pool, or a change to the
  /// reason it is an excluded game ([StuckSyncOp.changesReason]) (#493).
  excludeGame,

  /// A restore of an excluded game to a household's game pool (#493).
  restoreExcludedGame,

  /// A payload this build can't decode. It can only be discarded usefully:
  /// a retry is counted again without being sent.
  unreadable,
}

/// One op the server refused or that ran out of retries, as the
/// retry-or-discard screen lists it (#190).
///
/// It carries what the screen says about the op and nothing it must not:
/// never the error the queue recorded, which can hold server messages and
/// URLs.
final class StuckSyncOp extends Equatable {
  const StuckSyncOp({
    required this.entryId,
    required this.kind,
    this.subject,
    this.detail,
    this.household,
    this.collectionSharing,
    this.changesReason = false,
  });

  /// The queue entry, which `SyncRecovery.retry` and
  /// `SyncRecovery.discard` take.
  final String entryId;

  final StuckSyncOpKind kind;

  /// What the op names: the game's title for a collection op, an exclusion
  /// or a restore, the household's name or the event's title for a create.
  /// Null when it can't be told, such as for a game the cache has no title
  /// for, and for a collection sharing change, which names [household].
  final String? subject;

  /// What tells the op from others of its kind and [subject], in its owner's
  /// own words: for a copy's add, where the copy came from or the start of its
  /// note (#1134). Null when there is nothing to tell it by.
  ///
  /// For the screen only. It is the owner's alone, so [toString] leaves it out,
  /// and it goes into no log.
  final String? detail;

  /// The name of the household a collection sharing op is for (#493): a
  /// sharing change, an exclusion or a restore. Null for every other op, and
  /// when the household isn't cached here.
  final String? household;

  /// Whether a [StuckSyncOpKind.setCollectionSharing] op turns collection
  /// sharing on. Null for every other kind.
  final bool? collectionSharing;

  /// Whether a [StuckSyncOpKind.excludeGame] op changes the reason of a game
  /// already excluded, rather than excluding it. The reason itself is never
  /// carried here.
  final bool changesReason;

  @override
  List<Object?> get props => [
    entryId,
    kind,
    subject,
    detail,
    household,
    collectionSharing,
    changesReason,
  ];

  /// Names the entry and the kind: [Equatable]'s own would print every field.
  @override
  String toString() => 'StuckSyncOp($entryId, ${kind.name})';
}
