import 'package:models/domain.dart';

/// An op a [CollectionSharingRepository] write queued, and the id of its
/// queue entry.
typedef QueuedSharingOp = ({String syncQueueId, SyncOperation operation});

/// The signed-in member's own say over each household's game pool, kept on
/// this device and queued for the server (#493): their collection sharing,
/// and their excluded games, each with the reason they gave.
///
/// ## Written here first, then queued
///
/// Each write changes the local state and enqueues its op in one transaction,
/// as a collection edit does, so it works offline and the change shows at
/// once. A change the server has yet to confirm reads as waiting:
/// [HouseholdMember.collectionSharingWaiting] on the member's own row, and
/// [ExcludedGameState.waitingToExclude] on an excluded game. A game being put
/// back is [ExcludedGameState.waitingToRestore], which no read lists.
///
/// The queue sender calls a settle method with the server's answer, and the
/// stuck ops screen calls [discardQueuedOp]. Each keeps the local state of a
/// later op for the same thing: a sharing change for the same household, or
/// an exclusion or restore of the same entry in the same household. "Later"
/// is queue order, and an op counts while it is outstanding: queued, being
/// sent, failed, or parked. An op that can't be placed, because its queue
/// entry was purged or discarded, has every outstanding op as later.
///
/// ## Whose
///
/// Everything here is the viewer's, the user the session was built for, and
/// never shown to another user signed in to the same server here. Excluded
/// games are stored against the viewer's member row, so they go with it: when
/// the viewer leaves the household or is removed, when the household goes
/// from the cache, and with the rest of that server's cache. A waiting
/// sharing change lives on that row too. The household repository owns those
/// removals.
///
/// The reason is the member's own note. Nothing here logs it, and no error
/// this throws holds it.
abstract interface class CollectionSharingRepository {
  /// Turns the viewer's collection sharing with [householdId] [on] or off:
  /// their member row reads [on] at once, waiting, and the change is queued.
  ///
  /// A roster refresh while it waits writes the server's value under it, and
  /// the row still reads [on] until the change settles. Throws [StateError]
  /// when the viewer has no member row for [householdId] here, or when the
  /// household is still local-only, which the server doesn't know yet.
  Future<QueuedSharingOp> setCollectionSharing(
    String householdId, {
    required bool on,
  });

  /// Excludes each of [picked], entries of the viewer's own collection, from
  /// [householdId]'s game pool: each is stored waiting to be excluded, with
  /// no reason, and queued as its own op, in the order given.
  ///
  /// An entry already excluded, or waiting to be, is skipped, and so is a
  /// repeat in [picked]. One being put back is excluded again. Local-only
  /// entries can be picked: each op waits behind its entry's queued add, and
  /// moves with the entry to the id the server gives it when the add lands.
  /// An entry picked under a local id its add has since landed from is
  /// excluded under the server's id, here and in [setExclusionReason] and
  /// [restoreExcludedGame] (#493).
  /// Throws [StateError] as [setCollectionSharing] does.
  Future<List<QueuedSharingOp>> excludeGames(
    String householdId,
    List<GameCollectionListItem> picked,
  );

  /// Gives the excluded game of [collectionEntryId] in [householdId] the
  /// [reason], trimmed, or none when it is null or blank. The game is marked
  /// waiting to be excluded, and an exclusion that sends the reason is
  /// queued: the server replaces a reason sent again, and clears it for
  /// none.
  ///
  /// Throws [StateError] when the viewer has no such excluded game here, one
  /// being put back included, and as [setCollectionSharing] does.
  Future<QueuedSharingOp> setExclusionReason(
    String householdId,
    String collectionEntryId,
    String? reason,
  );

  /// Puts the excluded game of [collectionEntryId] in [householdId] back,
  /// and queues the restore.
  ///
  /// A game that never reached the server is deleted at once. One the server
  /// holds is marked waiting to be put back, which no read lists, so a
  /// refresh before the restore lands doesn't bring it back. Throws
  /// [StateError] as [setExclusionReason] does.
  Future<QueuedSharingOp> restoreExcludedGame(
    String householdId,
    String collectionEntryId,
  );

  /// The viewer's excluded games in [householdId], and again on each change.
  ///
  /// The games waiting to be excluded first, then the rest, each newest
  /// excluded first; one being put back is left out.
  /// [ExcludedGame.platformName] comes from the cached collection entry, and
  /// is null when that isn't cached.
  ///
  /// Null in two cases only: for a household the viewer has no member row
  /// for, and, until a whole list has been stored ([cacheExcludedGames]),
  /// while that list would be empty. Before the first whole read it holds
  /// what this device knows: each game excluded here, waiting or since
  /// settled, so one excluded offline shows at once. A game being put back is
  /// left out, so with only those the list is null.
  ///
  /// The stream closes when the user's session ends.
  Stream<List<ExcludedGame>?> watchExcludedGames(String householdId);

  /// Stores [fresh], the server's whole list of the viewer's excluded games
  /// in [householdId], and records that it was read.
  ///
  /// Every excluded game the server no longer lists is deleted, and every one
  /// it lists is written as it sent it. A game waiting to be excluded or put
  /// back is left as it is, until its op settles. Stores nothing for a
  /// household the viewer has no member row for here.
  Future<void> cacheExcludedGames(String householdId, List<ExcludedGame> fresh);

  /// Writes [member], the server's answer to a sharing change, onto the
  /// viewer's member row, and completes [completedSyncQueueId], in one
  /// transaction.
  ///
  /// The waiting value is cleared, unless a later sharing change for the
  /// household is outstanding, whose value it then still shows. Throws
  /// [ArgumentError] for a member of another user.
  Future<void> settleCollectionSharing(
    HouseholdMember member, {
    required String completedSyncQueueId,
  });

  /// Stores [game], the server's answer to an exclusion, as excluded, and
  /// completes [completedSyncQueueId], in one transaction.
  ///
  /// When a later op for the same game is outstanding, the row is what that
  /// op makes of [game]: one a later restore deleted before the server held
  /// it is stored again, waiting to be put back and hidden, so a refresh
  /// before the restore lands doesn't bring the game back.
  Future<void> settleExcluded(
    ExcludedGame game, {
    required String completedSyncQueueId,
  });

  /// Deletes the excluded game of [collectionEntryId] in [householdId], put
  /// back on the server, and completes [completedSyncQueueId], in one
  /// transaction. When a later op for the same game is outstanding, the row
  /// is what that op makes of none on the server.
  Future<void> settleRestored(
    String householdId,
    String collectionEntryId, {
    required String completedSyncQueueId,
  });

  /// Settles [op] as done when the server says it can no longer apply: the
  /// collection entry is gone, the game is not excluded, or the viewer is
  /// not a member. Completes [completedSyncQueueId] in the same transaction.
  ///
  /// Drops what [op] did here, unless a later op for the same thing is
  /// outstanding: a sharing change's waiting value is cleared, or set back
  /// to an earlier outstanding change's, and an excluded game is deleted, or
  /// set back to what an earlier outstanding op of it made it. With a later
  /// op outstanding, an excluded game is what that op makes of none on the
  /// server. Throws [ArgumentError] for an op of another kind.
  Future<void> settleGone(
    SyncOperation op, {
    required String completedSyncQueueId,
  });

  /// Deletes the stuck queue entry [syncQueueId] names and undoes what its op
  /// did here, in one transaction, and returns whether it did.
  ///
  /// What a later outstanding op for the same thing did stays. Otherwise the
  /// state goes back to what the server last said, with any earlier
  /// outstanding op of it applied:
  /// - a sharing change clears the waiting value;
  /// - an exclusion deletes a game that never reached the server, and marks
  ///   one the server holds excluded again;
  /// - a restore marks the game excluded again.
  ///
  /// A reason changed by a discarded exclusion stays on a game the server
  /// holds, until the next refresh writes the server's.
  ///
  /// Does nothing and returns false for an entry that isn't stuck, checked
  /// in the statement that deletes it, so one another tab retried meanwhile
  /// is left alone; and for an unknown id. An entry whose op can't be read is
  /// deleted with nothing undone. Throws [ArgumentError] for an op another
  /// repository discards.
  Future<bool> discardQueuedOp(String syncQueueId);
}
