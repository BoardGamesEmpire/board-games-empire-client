import 'package:equatable/equatable.dart';
import 'package:game_collection/src/sync/collection_sync.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart'
    show CollectionErrorCode;

/// What a copy's page knows of it.
enum CopyView {
  /// The copy or its entry hasn't been read yet.
  loading,

  /// [CopyState.copy] is the copy, and [CopyState.item] its entry.
  ready,

  /// The copy isn't among the entry's: it was removed, or never there.
  gone,

  /// A watch failed. The last copy is kept.
  error,
}

/// What a copy's edit or removal is doing.
enum CopyAction {
  /// Nothing under way.
  idle,

  /// An edit is on its way to the server. Another, or a removal, is dropped
  /// meanwhile.
  saving,

  /// The server has the edit, or there was nothing to send. See
  /// [CopyState.changed].
  saved,

  /// The edit didn't land, as far as this device knows. See
  /// [CopyState.failure].
  saveFailed,

  /// The removal is being written and sent. Another, or an edit, is dropped
  /// from now on.
  removing,

  /// The copy is removed. See [CopyState.sync] and [CopyState.leftCollection].
  removed,

  /// The removal wasn't written.
  removeFailed,
}

/// Why a copy's edit didn't land.
enum CopyEditFailure {
  /// The server refused the acquisition date: it hasn't come yet.
  dateInFuture,

  /// The server refused the acquisition date: the copy was removed before it.
  dateOrder,

  /// The server refused a currency, without saying of which amount.
  currencyUnknown,

  /// The server refused a condition on a digital copy, which takes none. The
  /// form never sends one; a restore of an earlier version can (#1134).
  conditionDigital,

  /// The server has no such copy or entry, so [CopyState.view] is gone.
  gone,

  /// The server refused the edit for a reason no field names, and sending it
  /// again won't change that.
  rejected,

  /// No usable answer, so it may have landed all the same
  /// ([CopyState.sent]), or it never went out.
  failed;

  /// The value of a copy the server refused by [code], or null where [code]
  /// names none: what an edit's refusal says at its field, and a restore's
  /// says of its version (#1134).
  static CopyEditFailure? refusedValue(CollectionErrorCode? code) =>
      switch (code) {
        CollectionErrorCode.dateInFuture => dateInFuture,
        CollectionErrorCode.dateOrder => dateOrder,
        CollectionErrorCode.currencyUnknown => currencyUnknown,
        CollectionErrorCode.conditionDigital => conditionDigital,
        _ => null,
      };
}

/// What a copy's page is showing (#1134).
final class CopyState extends Equatable {
  const CopyState({
    this.view = CopyView.loading,
    this.copy,
    this.item,
    this.action = CopyAction.idle,
    this.failure,
    this.sent = const {},
    this.changed = true,
    this.sync,
    this.leftCollection = false,
  });

  final CopyView view;

  /// The copy as last read, kept when [view] is gone or error.
  final CollectionCopy? copy;

  /// The entry the copy is of, as last read.
  final GameCollectionListItem? item;

  final CopyAction action;

  /// Set with [CopyAction.saveFailed], and null otherwise.
  final CopyEditFailure? failure;

  /// The fields that went out with an edit that didn't land, set with
  /// [CopyAction.saveFailed] and empty otherwise, or where none went out. After
  /// [CopyEditFailure.failed] the server may hold any of them.
  final Set<CopyField> sent;

  /// False on a [CopyAction.saved] that sent nothing because nothing differed.
  final bool changed;

  /// What became of the send, set with [CopyAction.removed] after one, and null
  /// otherwise.
  final CollectionSync? sync;

  /// Whether the game left the collection with the copy, its last, set with
  /// [CopyAction.removed] and false otherwise.
  final bool leftCollection;

  /// This state with a new view, and a new copy and item if they are given,
  /// keeping the action.
  CopyState withView(
    CopyView view, {
    CollectionCopy? copy,
    GameCollectionListItem? item,
  }) => CopyState(
    view: view,
    copy: copy ?? this.copy,
    item: item ?? this.item,
    action: action,
    failure: failure,
    sent: sent,
    changed: changed,
    sync: sync,
    leftCollection: leftCollection,
  );

  /// This state at [action], keeping the view, copy and item. [failure],
  /// [sent], [changed], [sync] and [leftCollection] go with the action and are
  /// not carried over.
  CopyState withAction(
    CopyAction action, {
    CopyEditFailure? failure,
    Set<CopyField> sent = const {},
    bool changed = true,
    CollectionSync? sync,
    bool leftCollection = false,
  }) => CopyState(
    view: view,
    copy: copy,
    item: item,
    action: action,
    failure: failure,
    sent: sent,
    changed: changed,
    sync: sync,
    leftCollection: leftCollection,
  );

  @override
  List<Object?> get props => [
    view,
    copy,
    item,
    action,
    failure,
    sent,
    changed,
    sync,
    leftCollection,
  ];
}
