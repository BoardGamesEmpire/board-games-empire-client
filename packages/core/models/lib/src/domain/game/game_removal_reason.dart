import 'package:freezed_annotation/freezed_annotation.dart';

/// Why a copy left a user's collection, recorded on its removal (#1134).
///
/// Wire format mirrors the server `GameRemovalReason` enum (PascalCase) via
/// `@JsonValue`. See `GameCondition` for the [fromWireOrNull] / [toWire]
/// naming and for how an unknown value reads as null.
enum GameRemovalReason {
  @JsonValue('Sold')
  sold,
  @JsonValue('Traded')
  traded,
  @JsonValue('Gifted')
  gifted,
  @JsonValue('Lost')
  lost,
  @JsonValue('Stolen')
  stolen,
  @JsonValue('Destroyed')
  destroyed,
  @JsonValue('Other')
  other;

  /// The reason [value] names, or null when it is null or is none this build
  /// knows.
  static GameRemovalReason? fromWireOrNull(String? value) => switch (value) {
    'Sold' => sold,
    'Traded' => traded,
    'Gifted' => gifted,
    'Lost' => lost,
    'Stolen' => stolen,
    'Destroyed' => destroyed,
    'Other' => other,
    _ => null,
  };

  String toWire() => switch (this) {
    sold => 'Sold',
    traded => 'Traded',
    gifted => 'Gifted',
    lost => 'Lost',
    stolen => 'Stolen',
    destroyed => 'Destroyed',
    other => 'Other',
  };
}
