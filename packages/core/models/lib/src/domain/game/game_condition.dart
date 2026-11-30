import 'package:freezed_annotation/freezed_annotation.dart';

/// The condition of a physical copy (#1134).
///
/// Wire format mirrors the server `GameCondition` enum via `@JsonValue`.
/// [brandNew] is the server's `New`, renamed because `new` is a keyword. As
/// with `GameMedium`, the wire methods are [fromWireOrNull] and [toWire], to
/// stay clear of json_serializable's auto-detection of `fromJson` / `toJson`.
///
/// A value a newer server adds reads as null, so a copy still reads: put
/// `@JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)` on a JSON
/// field of this type.
enum GameCondition {
  @JsonValue('New')
  brandNew,
  @JsonValue('LikeNew')
  likeNew,
  @JsonValue('VeryGood')
  veryGood,
  @JsonValue('Good')
  good,
  @JsonValue('Acceptable')
  acceptable,
  @JsonValue('Poor')
  poor;

  /// The condition [value] names, or null when it is null or is none this
  /// build knows.
  static GameCondition? fromWireOrNull(String? value) => switch (value) {
    'New' => brandNew,
    'LikeNew' => likeNew,
    'VeryGood' => veryGood,
    'Good' => good,
    'Acceptable' => acceptable,
    'Poor' => poor,
    _ => null,
  };

  String toWire() => switch (this) {
    brandNew => 'New',
    likeNew => 'LikeNew',
    veryGood => 'VeryGood',
    good => 'Good',
    acceptable => 'Acceptable',
    poor => 'Poor',
  };
}
