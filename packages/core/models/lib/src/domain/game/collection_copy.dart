import 'package:freezed_annotation/freezed_annotation.dart';

import 'package:models/src/domain/game/game_condition.dart';
import 'package:models/src/domain/game/game_removal_reason.dart';
import 'package:models/src/domain/game/money.dart';
import 'package:models/src/domain/game/partial_date.dart';

part 'collection_copy.freezed.dart';
part 'collection_copy.g.dart';

/// A copy's edition: the release's name and year (#1134).
@freezed
abstract class CopyRelease with _$CopyRelease {
  const factory CopyRelease({
    required String id,
    String? editionName,
    int? releaseYear,
  }) = _CopyRelease;

  factory CopyRelease.fromJson(Map<String, dynamic> json) =>
      _$CopyReleaseFromJson(json);
}

/// One physical or digital copy of a game in a collection entry, with its own
/// edition, condition, acquisition and removal (#1134). A game sold and bought
/// again is two copies.
///
/// A copy is [isOwned] while it is neither removed nor taken back. An entry is
/// removed with its last owned copy.
///
/// Its JSON is the local one: the remote data source maps the server's rows by
/// hand, reading a value it cannot make sense of as none. What the server
/// sends depends on whose entry it is. The owner reads every field. Anyone
/// else reads only [id], [release] and [condition], so every other field is
/// null or defaulted. The price paid, current value, where and when the copy
/// was acquired and the [note] are the owner's alone, whatever the entry's
/// reach, which is why [toString] leaves them out.
///
/// A [condition] or [removeReason] a newer server adds, and a date this build
/// cannot read, read as null instead of failing the read.
@freezed
abstract class CollectionCopy with _$CollectionCopy {
  const factory CollectionCopy({
    required String id,

    /// The copy's edition. Null when it has none, or the release was deleted.
    CopyRelease? release,

    /// Physical copies only.
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
    GameCondition? condition,

    /// When the copy was acquired, as exactly as known. Null is unknown.
    @JsonKey(
      fromJson: PartialDate.fromJsonOrNull,
      toJson: PartialDate.toJsonOrNull,
    )
    PartialDate? acquiredOn,

    /// Where the copy came from, in the owner's own words.
    String? acquiredFrom,
    Money? pricePaid,
    Money? currentValue,

    /// Kept as written, in Markdown.
    String? note,

    /// When the removal was recorded. Null while the copy is owned.
    DateTime? removedAt,

    /// The date the copy left the collection, as exactly as known.
    @JsonKey(
      fromJson: PartialDate.fromJsonOrNull,
      toJson: PartialDate.toJsonOrNull,
    )
    PartialDate? removedOn,
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
    GameRemovalReason? removeReason,

    /// When the owner took the copy back, saying they never had it. It then
    /// counts as neither owned nor removed.
    DateTime? retractedAt,

    /// Null on a copy of another user's entry, which the server does not
    /// date.
    DateTime? createdAt,

    /// The key of the add that made the copy, which tells it from the other
    /// copies an entry add is answered with.
    ///
    /// Null when the copy was made without one, on another user's entry, and
    /// on every copy read from storage: the local JSON leaves it out, as the
    /// stored row does. So a copy read from the server is not equal to the
    /// same copy read back, unless the key is left out of the comparison.
    @JsonKey(includeFromJson: false, includeToJson: false)
    String? clientRequestId,

    /// True when this copy was added offline and the server has not
    /// confirmed it.
    @Default(false) bool isLocalOnly,
  }) = _CollectionCopy;
  const CollectionCopy._();

  factory CollectionCopy.fromJson(Map<String, dynamic> json) =>
      _$CollectionCopyFromJson(json);

  /// True while the copy is neither removed nor taken back.
  bool get isOwned => removedAt == null && retractedAt == null;

  /// Names the copy, its edition and whether it is owned, and nothing the
  /// owner keeps private: no price, value, source, date or note. It can reach
  /// a log or a crash report through a printed object.
  @override
  String toString() =>
      'CollectionCopy(id: $id, release: ${release?.id}, '
      'condition: ${condition?.name}, isOwned: $isOwned, '
      'isLocalOnly: $isLocalOnly)';
}
