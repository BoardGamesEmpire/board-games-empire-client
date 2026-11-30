import 'package:models/domain.dart';

/// The server's snapshot of a collection entry, for tests that say only what
/// the entry holds (#1134).
extension ServerSnapshot on GameCollection {
  /// This entry as the server sends it: with one copy for each it counts,
  /// under ids made from its own, or none when it is removed. The server's
  /// quantity is always the number of copies it sends.
  CollectionEntrySnapshot get snapshot => withCopies([
    if (deletedAt == null)
      for (var n = 1; n <= quantity; n++) serverCopy('$id-copy-$n'),
  ]);

  /// This entry as the server sends it with [copies], counting them.
  CollectionEntrySnapshot withCopies(List<CollectionCopy> copies) =>
      CollectionEntrySnapshot(
        entry: copyWith(quantity: copies.length),
        copies: copies,
      );
}

/// A copy as the server sends one the user owns, dated long before any local
/// write in these tests.
CollectionCopy serverCopy(String id, {String? note}) =>
    CollectionCopy(id: id, note: note, createdAt: DateTime.utc(2026));
