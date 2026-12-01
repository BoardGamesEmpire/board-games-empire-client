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

/// What a copy's page is showing (#1134).
final class CopyState extends Equatable {
  const CopyState({this.view = CopyView.loading, this.copy, this.item});

  final CopyView view;

  /// The copy as last read, kept when [view] is gone or error.
  final CollectionCopy? copy;

  /// The entry the copy is of, as last read.
  final GameCollectionListItem? item;

  @override
  List<Object?> get props => [view, copy, item];
}
