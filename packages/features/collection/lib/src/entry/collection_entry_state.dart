import 'package:equatable/equatable.dart';
import 'package:game_collection/src/sync/collection_sync.dart';
import 'package:models/domain.dart';

/// What the screen knows about the entry itself.
enum CollectionEntryView {
  /// The watch hasn't answered yet.
  loading,

  /// The entry is live and [CollectionEntryState.item] is it.
  ready,

  /// The entry is absent: removed elsewhere, or never there. The last
  /// [CollectionEntryState.item] is kept to show what was lost.
  gone,

  /// The watch failed. The last item is kept; a later row clears this.
  error,
}

/// What the entry's edit or removal is doing.
enum CollectionEntryAction {
  /// Nothing under way.
  idle,

  /// An edit is being written and sent. Another edit or a remove is ignored
  /// meanwhile.
  saving,

  /// The edit is in the entry. See [CollectionEntryState.changed] and
  /// [CollectionEntryState.sync].
  saved,

  /// The edit wasn't written.
  saveFailed,

  /// The removal is being written and sent.
  removing,

  /// The entry is removed. See [CollectionEntryState.sync].
  removed,

  /// The removal wasn't written.
  removeFailed,
}

/// One copy of the entry, and the row it is shown in (#1134).
final class CollectionEntryCopy extends Equatable {
  /// A [copy] in the row [rowId], the copy's own id unless given.
  CollectionEntryCopy(this.copy, {String? rowId, this.kept = false})
    : rowId = rowId ?? copy.id;

  final CollectionCopy copy;

  /// The id the copy was first listed under, which its row is keyed by. A copy
  /// added on this device takes the server's id once its add is acknowledged,
  /// and keeps its row. No two rows have the same.
  final String rowId;

  /// Whether the copy has gone, and its row is only kept drawn
  /// (`ShownEntryBuilder`). The entry no longer counts it.
  final bool kept;

  /// This row, kept though its copy has gone.
  CollectionEntryCopy get asKept =>
      CollectionEntryCopy(copy, rowId: rowId, kept: true);

  @override
  List<Object?> get props => [copy, rowId, kept];
}

/// What the collection entry screen is showing (#46).
final class CollectionEntryState extends Equatable {
  const CollectionEntryState({
    this.view = CollectionEntryView.loading,
    this.item,
    this.copies,
    this.action = CollectionEntryAction.idle,
    this.sync,
    this.changed = true,
  });

  final CollectionEntryView view;

  /// The last live row, kept when [view] is gone or error.
  final GameCollectionListItem? item;

  /// The entry's copies that this device holds, in the order they are listed,
  /// or null until they have been read. They can be fewer than the entry's
  /// quantity (#1134).
  final List<CollectionEntryCopy>? copies;

  final CollectionEntryAction action;

  /// What became of the send, set with [CollectionEntryAction.saved] and
  /// [CollectionEntryAction.removed] after a send, and null otherwise.
  final CollectionSync? sync;

  /// False on a [CollectionEntryAction.saved] that made no call because
  /// nothing differed.
  final bool changed;

  /// This state with a new view, and a new item if one is given, keeping the
  /// copies and the action.
  CollectionEntryState withView(
    CollectionEntryView view, {
    GameCollectionListItem? item,
  }) => CollectionEntryState(
    view: view,
    item: item ?? this.item,
    copies: copies,
    action: action,
    sync: sync,
    changed: changed,
  );

  /// This state with [copies], keeping the rest.
  CollectionEntryState withCopies(List<CollectionEntryCopy>? copies) =>
      CollectionEntryState(
        view: view,
        item: item,
        copies: copies,
        action: action,
        sync: sync,
        changed: changed,
      );

  /// This state at [action], keeping the view, item and copies. [sync] and
  /// [changed] go with the action and are not carried over.
  CollectionEntryState withAction(
    CollectionEntryAction action, {
    CollectionSync? sync,
    bool changed = true,
  }) => CollectionEntryState(
    view: view,
    item: item,
    copies: copies,
    action: action,
    sync: sync,
    changed: changed,
  );

  @override
  List<Object?> get props => [view, item, copies, action, sync, changed];
}
