import 'dart:math' as math;

import 'package:models/domain.dart';

/// Re-applies queued collection ops to an entry and its copies (#429, #1134),
/// and returns what they leave.
///
/// [value] is the entry and the copies it owns as the ops find them: the
/// server's answer to an acknowledged op, say. [queued] is the ops to apply,
/// in queue order, each as the queue holds it. It reads nothing else and
/// writes nothing, so the same ops over the same value always leave the same
/// entry.
///
/// Each op does what the local write that queued it did:
///
/// - **An entry add** over a removed entry revives it with one copy, under the
///   id the op holds for it, in place of any copy the removed entry held, and
///   sets the rating and comment it carries. Over a live entry it sets those
///   two alone: the server makes no copy for an entry add of a game the user
///   owns. So a revive the server made already, its answer lost, is counted
///   once: the entry is live, and lists that copy. One that says it found the
///   entry there (`raised`, queued by an earlier version) never revives.
/// - **An update** sets the fields it carries, then clears the ones it names.
/// - **An entry removal** tombstones the entry at [now], and leaves its
///   copies and its quantity as they are, as the local write does: a removed
///   entry hides its copies, and a copy is marked only by a removal of its
///   own.
/// - **A copy add** puts its copy in the entry under the op's key, unless the
///   entry holds it already: a copy under that key, or one that carries it as
///   its `clientRequestId` (#548). That is a copy the server made for the add
///   on an attempt whose answer was lost, listed under the server's id, and it
///   is not counted again. Over a removed entry it revives the entry with that
///   copy alone, as the server acquires a removed entry again when a copy is
///   added to it.
///
///   Until the add is acknowledged, the copy the server made for it can count
///   once too often. One removed or taken back on the server since is not
///   listed, so it holds nothing, and the add counts it again. And a removal
///   queued after the add names its copy by the key, so it marks nothing: the
///   acknowledgement moves it to the server's id.
/// - **A copy removal** marks its copy as being removed at [now]. When that
///   leaves the entry no owned copy it tombstones the entry too, with a
///   quantity of 0. That is decided by what the entry holds here, not by what
///   it held when the op was queued, which no op records: the server may hold
///   another copy since. One naming a copy the entry doesn't hold or no
///   longer owns, and one for a removed entry, changes nothing.
///
/// Any other op is passed over: a household, event or collection sharing op,
/// and an exclusion of the entry from a household's game pool or putting it
/// back (#493), which changes nothing the entry holds. The repository leaves
/// those last two out of what it replays (`changesEntry`).
///
/// ## What comes back
///
/// The entry, and every copy to store for it: the ones it owns, and the ones
/// being removed, which carry `removedAt`. A copy an add made here is
/// `isLocalOnly` and dated when that add was queued, so replaying an add again
/// leaves its copy as it was.
///
/// The entry's `quantity` is the copies it owns. That is the owned copies
/// listed, and any more [value]'s own quantity counted beyond the ones it
/// lists. A snapshot from the server lists every copy it counts, so for one
/// this is a recount. An entry that ends removed keeps the quantity the
/// removal left it.
///
/// `isLocalOnly` is set on the entry when an add revived it: the server has
/// yet to see it owned again. The caller sets `isDirty` and `updatedAt`.
///
/// A copy in [value] that is not owned (removed or taken back on the server)
/// is not kept: only owned copies are cached.
CollectionEntrySnapshot replayCollectionOps(
  CollectionEntrySnapshot value,
  Iterable<SyncQueueEntry> queued, {
  required DateTime now,
}) {
  var entry = value.entry;
  // By id, in the order they were listed or added.
  final copies = <String, CollectionCopy>{
    for (final copy in value.copies)
      if (copy.isOwned) copy.id: copy,
  };
  int listed() => copies.values.where((copy) => copy.isOwned).length;
  // Copies the entry counts with no row here to show for them.
  var unlisted = entry.isDeleted ? 0 : math.max(0, entry.quantity - listed());

  /// Whether the entry holds the copy of the add keyed [key]: one under the
  /// key, or one the server made for it, which carries the key.
  bool holds(String key) =>
      copies.containsKey(key) ||
      copies.values.any((copy) => copy.clientRequestId == key);

  /// Brings a removed entry back holding [copy] alone, as one the server has
  /// yet to see.
  void revive(CollectionCopy? copy) {
    copies.clear();
    if (copy != null) copies[copy.id] = copy;
    unlisted = copy == null ? 1 : 0;
    entry = entry.copyWith(deletedAt: null, isLocalOnly: true);
  }

  for (final queuedOp in queued) {
    switch (queuedOp.operation) {
      case AddToCollectionOperation(
        :final copyId,
        :final rating,
        :final comment,
        :final raised,
      ):
        if (entry.isDeleted && raised != true) {
          revive(
            copyId == null
                ? null
                : CopyDraft.empty.toLocalCopy(
                    id: copyId,
                    createdAt: queuedOp.createdAt,
                  ),
          );
        }
        entry = entry.copyWith(
          rating: rating ?? entry.rating,
          comment: comment ?? entry.comment,
        );
      case UpdateCollectionOperation(
        :final rating,
        :final playAgain,
        :final favorite,
        :final comment,
        :final clear,
      ):
        entry = entry.copyWith(
          rating: clear.contains(ClearableEntryField.rating)
              ? null
              : rating ?? entry.rating,
          playAgain: playAgain ?? entry.playAgain,
          favorite: favorite ?? entry.favorite,
          comment: clear.contains(ClearableEntryField.comment)
              ? null
              : comment ?? entry.comment,
        );
      case RemoveFromCollectionOperation():
        if (entry.isDeleted) break;
        entry = entry.copyWith(deletedAt: now, quantity: listed() + unlisted);
      case AddCopyOperation(:final clientRequestId, :final draft):
        final copy = draft.toLocalCopy(
          id: clientRequestId,
          createdAt: queuedOp.createdAt,
        );
        if (entry.isDeleted) {
          revive(copy);
        } else if (!holds(clientRequestId)) {
          copies[clientRequestId] = copy;
        }
      case RemoveCopyOperation(:final copyId):
        final copy = copies[copyId];
        if (entry.isDeleted || copy == null || !copy.isOwned) break;
        copies[copyId] = copy.copyWith(removedAt: now);
        if (listed() + unlisted == 0) {
          entry = entry.copyWith(deletedAt: now, quantity: 0);
        }
      case CreateHouseholdOperation():
      case CreateEventOperation():
        // Not an op of a collection entry.
        break;
      case SetCollectionSharingOperation():
      case ExcludeGameOperation():
      case RestoreExcludedGameOperation():
        // Changes nothing the entry's row or copies hold.
        break;
    }
  }

  return CollectionEntrySnapshot(
    entry: entry.isDeleted
        ? entry
        : entry.copyWith(quantity: listed() + unlisted),
    copies: copies.values.toList(),
  );
}
