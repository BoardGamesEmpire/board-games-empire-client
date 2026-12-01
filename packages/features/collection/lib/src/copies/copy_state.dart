import 'package:equatable/equatable.dart';
import 'package:models/domain.dart';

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

/// What a copy's edit is doing.
enum CopyAction {
  /// Nothing under way.
  idle,

  /// An edit is on its way to the server. Another is dropped meanwhile.
  saving,

  /// The server has the edit, or there was nothing to send. See
  /// [CopyState.changed].
  saved,

  /// The edit didn't land, as far as this device knows. See
  /// [CopyState.failure].
  saveFailed,
}

/// Why a copy's edit didn't land.
enum CopyEditFailure {
  /// The server refused the acquisition date: it hasn't come yet.
  dateInFuture,

  /// The server refused the acquisition date: the copy was removed before it.
  dateOrder,

  /// The server refused a currency, without saying of which amount.
  currencyUnknown,

  /// The server has no such copy or entry, so [CopyState.view] is gone.
  gone,

  /// The server refused the edit for a reason no field names, and sending it
  /// again won't change that.
  rejected,

  /// No usable answer, so it may have landed all the same
  /// ([CopyState.sent]), or it never went out.
  failed,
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
  );

  /// This state at [action], keeping the view, copy and item. [failure], [sent]
  /// and [changed] go with the action and are not carried over.
  CopyState withAction(
    CopyAction action, {
    CopyEditFailure? failure,
    Set<CopyField> sent = const {},
    bool changed = true,
  }) => CopyState(
    view: view,
    copy: copy,
    item: item,
    action: action,
    failure: failure,
    sent: sent,
    changed: changed,
  );

  @override
  List<Object?> get props => [view, copy, item, action, failure, sent, changed];
}
