import 'package:meta/meta.dart';

import 'package:models/src/domain/game/collection_copy.dart';

/// What a copy said before one of its owner's corrections: an edit, a removal
/// or a restore (#1134). Restoring it writes [values] back to the copy.
///
/// [values] is the copy as it was, under the copy's own id. It holds the
/// copy's edition, condition, acquisition, price, value, note and removal. It
/// holds no take-back, no key and no date of its own, which no version keeps.
///
/// [createdAt] is when the correction that kept it was made, a server stamp:
/// it orders versions, and is not a date to show (#1134).
///
/// The values are the owner's alone, so [toString] names none of them.
@immutable
final class CopyRevision {
  const CopyRevision({
    required this.id,
    required this.createdAt,
    required this.values,
  });

  final String id;
  final DateTime createdAt;

  /// The copy as this version had it. Its id is the copy's.
  final CollectionCopy values;

  @override
  bool operator ==(Object other) =>
      other is CopyRevision &&
      other.id == id &&
      other.createdAt == createdAt &&
      other.values == values;

  @override
  int get hashCode => Object.hash(id, createdAt, values);

  /// Names the version and its copy, and nothing the owner keeps private: no
  /// price, value, source, date or note.
  @override
  String toString() => 'CopyRevision(id: $id, copy: ${values.id})';
}
