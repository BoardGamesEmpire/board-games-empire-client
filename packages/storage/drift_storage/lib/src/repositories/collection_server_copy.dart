import 'dart:convert';

import 'package:flutter/foundation.dart' show immutable, setEquals;
import 'package:models/domain.dart';

/// The server's last copy of a collection entry, as a row with queued changes
/// keeps it (#548): the entry and its owned copies, with the ids of the queued
/// ops the last acknowledgement put behind it.
///
/// A discard replays the ops still queued over [snapshot], so it needs no
/// server read. [superseded] names the ops that replay leaves out.
///
/// ## What is stored
///
/// `{"entry": …, "copies": […], "superseded": […]}`: the entry's and the
/// copies' local JSON, and the superseded ids sorted. The entry is written
/// neither dirty nor local-only, and only owned copies are written, none
/// local-only: this is the server's copy, not the row's.
///
/// Each copy also stores its `clientRequestId`, which the model's JSON leaves
/// out and no column holds. A replay tells by it a copy the server made for a
/// queued add, its answer lost, from one the add has yet to make.
@immutable
class CollectionServerCopy {
  const CollectionServerCopy({
    required this.snapshot,
    this.superseded = const {},
  });

  /// The entry and its copies as the server last sent them.
  final CollectionEntrySnapshot snapshot;

  /// The ids of the queued ops [snapshot] already counts.
  final Set<String> superseded;

  /// The JSON a row stores for this copy.
  String encode() => jsonEncode({
    'entry': snapshot.entry
        .copyWith(isDirty: false, isLocalOnly: false)
        .toJson(),
    'copies': [
      for (final copy in snapshot.copies)
        if (copy.isOwned)
          {
            ...copy.copyWith(isLocalOnly: false).toJson(),
            'clientRequestId': copy.clientRequestId,
          },
    ],
    'superseded': superseded.toList()..sort(),
  });

  /// The copy [stored] holds, or null when there is none, or it won't decode.
  ///
  /// Never throws: a value a newer build wrote, such as an entry with a
  /// medium this build doesn't know, reads as none, as does a corrupt one.
  /// The caller then falls back as for a row with no copy recorded. A copy
  /// whose condition, removal reason or date this build can't read still
  /// decodes, without that value, as the model reads one anywhere.
  ///
  /// Every value is built inside the `try`, casts included, so an error
  /// thrown by the generated code is caught here too, `Error`s included.
  static CollectionServerCopy? decode(String? stored) {
    if (stored == null) return null;
    try {
      final json = jsonDecode(stored) as Map<String, dynamic>;
      return CollectionServerCopy(
        snapshot: CollectionEntrySnapshot(
          entry: GameCollection.fromJson(
            json['entry'] as Map<String, dynamic>,
          ),
          copies: [
            for (final item in json['copies'] as List)
              _copyFromJson(item as Map<String, dynamic>),
          ],
        ),
        superseded: {
          for (final id in json['superseded'] as List) id as String,
        },
      );
    } on Object catch (_) {
      return null;
    }
  }

  static CollectionCopy _copyFromJson(Map<String, dynamic> json) =>
      CollectionCopy.fromJson(
        json,
      ).copyWith(clientRequestId: json['clientRequestId'] as String?);

  @override
  bool operator ==(Object other) =>
      other is CollectionServerCopy &&
      other.snapshot == snapshot &&
      setEquals(other.superseded, superseded);

  @override
  int get hashCode =>
      Object.hash(snapshot, Object.hashAllUnordered(superseded));

  /// Names the entry and counts the copies and the superseded ops. The
  /// entry's comment and the copies' private fields must not reach a log.
  @override
  String toString() =>
      'CollectionServerCopy(entry: ${snapshot.entry.id}, '
      'copies: ${snapshot.copies.length}, superseded: ${superseded.length})';
}
