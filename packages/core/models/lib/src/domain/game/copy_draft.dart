import 'package:freezed_annotation/freezed_annotation.dart';

import 'package:models/src/domain/game/collection_copy.dart';
import 'package:models/src/domain/game/game_condition.dart';
import 'package:models/src/domain/game/money.dart';
import 'package:models/src/domain/game/partial_date.dart';

part 'copy_draft.freezed.dart';
part 'copy_draft.g.dart';

/// A field of a copy its owner writes (#1134): what an edit clears is named by
/// these, since a null one of a [CopyDraft] is only one they did not say.
enum CopyField {
  condition,
  acquiredOn,
  acquiredFrom,
  pricePaid,
  currentValue,
  note,
}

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

  /// [text] without the spaces around it, or null where that leaves nothing:
  /// blank text is none. How [acquiredFrom] is sent.
  static String? trimmedOrNone(String? text) {
    final trimmed = text?.trim() ?? '';
    return trimmed.isEmpty ? null : trimmed;
  }

  /// [text] as it is written, or null where it is blank. How [note] is sent,
  /// since its spaces can be Markdown.
  static String? writtenOrNone(String? text) =>
      trimmedOrNone(text) == null ? null : text;

  /// The fields this draft says something about.
  Set<CopyField> get fields => {
    if (condition != null) CopyField.condition,
    if (acquiredOn != null) CopyField.acquiredOn,
    if (acquiredFrom != null) CopyField.acquiredFrom,
    if (pricePaid != null) CopyField.pricePaid,
    if (currentValue != null) CopyField.currentValue,
    if (note != null) CopyField.note,
  };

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
      'CopyDraft(set: ${[for (final field in fields) field.name]})';
}
