import 'package:freezed_annotation/freezed_annotation.dart';

import 'package:models/src/domain/game/collection_copy.dart';
import 'package:models/src/domain/game/game_collection.dart';

part 'collection_entry_snapshot.freezed.dart';
part 'collection_entry_snapshot.g.dart';

/// A collection entry with the copies it holds (#1134): what the screens that
/// show an entry read, as one value.
///
/// Its JSON stores or restores the pair together.
@freezed
abstract class CollectionEntrySnapshot with _$CollectionEntrySnapshot {
  const factory CollectionEntrySnapshot({
    required GameCollection entry,
    required List<CollectionCopy> copies,
  }) = _CollectionEntrySnapshot;
  const CollectionEntrySnapshot._();

  factory CollectionEntrySnapshot.fromJson(Map<String, dynamic> json) =>
      _$CollectionEntrySnapshotFromJson(json);

  /// Names the entry and counts its copies. The entry's comment and the
  /// copies' prices, sources, dates and notes are the owner's alone, and must
  /// not reach a log or a crash report through a printed object.
  @override
  String toString() =>
      'CollectionEntrySnapshot(entry: ${entry.id}, '
      'copies: ${copies.length})';
}
