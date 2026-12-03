import 'package:meta/meta.dart';

import 'package:models/src/domain/game/partial_date.dart';

/// One change of a collection entry's rating, in its history (#1134): what the
/// rating became, and when.
///
/// The server keeps one each time the entry's rating changes, dated the day it
/// was written. Its owner can add an earlier one, correct one, take one back
/// and undo that, and restore an earlier version of one. None of that ever
/// changes the entry's current rating.
///
/// [rating] is the rating from then on, 1 to 10, or null for a change that
/// cleared it ([cleared]). [occurredOn] is when, as exactly as the owner knows
/// it, or null where that isn't known. [retractedAt] is set on a change taken
/// back: its owner says it never happened, and it is still listed so the
/// take-back can be undone. [createdAt] is when the server recorded it.
///
/// [retractedAt] and [createdAt] are server stamps: they order writes, and are
/// not dates to show (#1134). [occurredOn] is the date.
///
/// The history is its owner's alone, so [toString] names none of what it says.
@immutable
final class RatingChange {
  const RatingChange({
    required this.id,
    required this.createdAt,
    this.rating,
    this.occurredOn,
    this.retractedAt,
  });

  final String id;

  /// The rating from then on, or null where the change cleared it.
  final int? rating;

  /// When the rating changed, or null where that isn't known.
  final PartialDate? occurredOn;

  /// When its owner took it back, or null for a change that counts.
  final DateTime? retractedAt;

  /// When the server recorded it.
  final DateTime createdAt;

  /// Whether the change cleared the rating.
  bool get cleared => rating == null;

  /// Whether its owner took it back, saying it never happened.
  bool get isTakenBack => retractedAt != null;

  @override
  bool operator ==(Object other) =>
      other is RatingChange &&
      other.id == id &&
      other.rating == rating &&
      other.occurredOn == occurredOn &&
      other.retractedAt == retractedAt &&
      other.createdAt == createdAt;

  @override
  int get hashCode =>
      Object.hash(id, rating, occurredOn, retractedAt, createdAt);

  /// Names the change, and nothing its owner said of it.
  @override
  String toString() => 'RatingChange(id: $id)';
}

/// What a [RatingChange] said before one of its owner's corrections: an edit
/// or a restore (#1134). Restoring it writes [rating] and [occurredOn] back to
/// the change.
///
/// [createdAt] is when the correction that kept it was made, a server stamp:
/// it orders versions, and is not a date to show (#1134).
///
/// It holds no take-back: whether a change is taken back is no part of a
/// version. Its values are the owner's alone, so [toString] names none.
@immutable
final class RatingRevision {
  const RatingRevision({
    required this.id,
    required this.createdAt,
    this.rating,
    this.occurredOn,
  });

  final String id;
  final DateTime createdAt;

  /// The rating the change gave, or null where it cleared the rating.
  final int? rating;

  /// When the change said the rating changed, or null where it didn't know.
  final PartialDate? occurredOn;

  @override
  bool operator ==(Object other) =>
      other is RatingRevision &&
      other.id == id &&
      other.createdAt == createdAt &&
      other.rating == rating &&
      other.occurredOn == occurredOn;

  @override
  int get hashCode => Object.hash(id, createdAt, rating, occurredOn);

  /// Names the version, and nothing it held.
  @override
  String toString() => 'RatingRevision(id: $id)';
}
