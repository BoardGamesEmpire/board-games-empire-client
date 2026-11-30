import 'package:freezed_annotation/freezed_annotation.dart';

import 'package:models/src/domain/game/collection_copy.dart';
import 'package:models/src/domain/game/game_condition.dart';
import 'package:models/src/domain/game/money.dart';
import 'package:models/src/domain/game/partial_date.dart';

part 'copy_draft.freezed.dart';
part 'copy_draft.g.dart';

/// What a person says about a copy as they add it (#1134): every field is
/// optional, and a field left null is one they did not say.
///
/// It names no release: choosing an edition for a copy is #678. Stored in a
/// queued `AddCopyOperation`, so its JSON is the operation's.
///
/// What it holds is the owner's alone, so [toString] names none of it.
@freezed
abstract class CopyDraft with _$CopyDraft {
  const factory CopyDraft({
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
    GameCondition? condition,
    @JsonKey(
      fromJson: PartialDate.fromJsonOrNull,
      toJson: PartialDate.toJsonOrNull,
    )
    PartialDate? acquiredOn,
    String? acquiredFrom,
    Money? pricePaid,
    Money? currentValue,
    String? note,
  }) = _CopyDraft;
  const CopyDraft._();

  factory CopyDraft.fromJson(Map<String, dynamic> json) =>
      _$CopyDraftFromJson(json);

  /// A copy of which nothing is said.
  static const CopyDraft empty = CopyDraft();

  /// The copy an add of this draft, queued at [createdAt], makes before the
  /// server has seen it. [id] is the one its op is queued under.
  CollectionCopy toLocalCopy({
    required String id,
    required DateTime createdAt,
  }) => CollectionCopy(
    id: id,
    condition: condition,
    acquiredOn: acquiredOn,
    acquiredFrom: acquiredFrom,
    pricePaid: pricePaid,
    currentValue: currentValue,
    note: note,
    createdAt: createdAt,
    isLocalOnly: true,
  );

  /// Says only which fields are set by name, never their values: the price,
  /// source, date and note are private and must not reach a log or a crash
  /// report through a printed object.
  @override
  String toString() =>
      'CopyDraft(set: ${[
        if (condition != null) 'condition',
        if (acquiredOn != null) 'acquiredOn',
        if (acquiredFrom != null) 'acquiredFrom',
        if (pricePaid != null) 'pricePaid',
        if (currentValue != null) 'currentValue',
        if (note != null) 'note',
      ]})';
}
