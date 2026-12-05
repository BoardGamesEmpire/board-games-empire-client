import 'package:models/domain.dart';

/// An op a [CollectionSharingRepository] write queued, and the id of its
/// queue entry.
typedef QueuedSharingOp = ({
  String syncQueueId,
  CollectionSharingOperation operation,
});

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
/// A settle of an op the server applied also completes the earlier
/// outstanding ops of the same thing that it makes moot, stuck ones
/// included, as each settle method says: sent after it, one would undo what
/// the user chose last (#493). An answer that comes for an op already
/// completed, as one still being sent when a later op made it moot, changes
/// nothing here; the next read of the roster or the excluded games stores
/// what the server holds.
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
  /// excluded first; one being put back is left out. So, as the server's list
  /// leaves it out, is one whose collection entry's removal has been
  /// confirmed, unless an exclusion of it is still queued: that one stays
  /// waiting until its answer, that the entry is gone, settles it.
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
  /// back is left as it is, until its op settles. So is one with no row here
  /// whose exclusions or restores are still queued, as one excluded here
  /// whose answer was lost and then put back: it is stored as the server sent
  /// it with those ops applied, as a settle stores it, so a game the user put
  /// back stays off the list (#493). Stores nothing for a household the
  /// viewer has no member row for here.
  ///
  /// A game whose exclusion or restore settled here after [settledSince], the
  /// [excludedGamesMark] read before [fresh] was requested, is left as that
  /// settle left it, whatever [fresh] says of it. The server may have
  /// answered the list before it applied that op, so writing [fresh] would
  /// delete a game just excluded, or bring back one just put back (#493).
  /// The next read stores it.
  Future<void> cacheExcludedGames(
    String householdId,
    List<ExcludedGame> fresh, {
    required int settledSince,
  });

  /// A mark of the exclusions and restores settled here so far, for
  /// [cacheExcludedGames].
  ///
  /// Read it **before** requesting the list that call stores, and pass it
  /// with it: any read can race a settle. Every settle of an exclusion or a
  /// restore moves it ([settleExcluded], [settleRestored], and [settleGone]
  /// of either).
  ///
  /// The mark lives in this instance, not the database, as
  /// `GameCollectionRepository.removalMark` does. A settle made through
  /// another instance over the same database, such as another browser tab's
  /// drain, doesn't move it, so a list this instance has in flight can undo
  /// that settle here until the next read.
  Future<int> excludedGamesMark();

  /// Writes [member], the server's answer to a sharing change, onto the
  /// viewer's member row, and completes [completedSyncQueueId], in one
  /// transaction.
  ///
  /// Every earlier sharing change for the household still outstanding is
  /// completed with it: each sends a whole value, so the server holds the
  /// last one sent.
  ///
  /// The waiting value is cleared, unless a later sharing change for the
  /// household is outstanding, whose value it then still shows. The value
  /// at rest is written only over a row the server stamped no later than
  /// [member], as every member write is (`HouseholdRepository`): a roster
  /// read since that is newer stands. Throws [ArgumentError] for a member of
  /// another user.
  Future<void> settleCollectionSharing(
    HouseholdMember member, {
    required String completedSyncQueueId,
  });

  /// Stores [game], the server's answer to an exclusion, as excluded, and
  /// completes [completedSyncQueueId], in one transaction.
  ///
  /// An exclusion that sent a reason completes every earlier outstanding
  /// exclusion and restore of the game with it. One that sent none leaves
  /// the server's reason as it was: it completes the earlier restores, the
  /// earlier exclusions that sent none, and a reason change queued before
  /// an earlier restore, which putting the game back cleared. A reason
  /// change queued since stands over [game], as a later op does.
  ///
  /// When a later op for the same game is outstanding, the row is what that
  /// op makes of [game]: one a later restore deleted before the server held
  /// it is stored again, waiting to be put back, which no read lists, so a
  /// refresh before the restore lands doesn't bring the game back.
  Future<void> settleExcluded(
    ExcludedGame game, {
    required String completedSyncQueueId,
  });

  /// Deletes the excluded game of [collectionEntryId] in [householdId], put
  /// back on the server, and completes [completedSyncQueueId], in one
  /// transaction, with every earlier outstanding exclusion and restore of
  /// the game. When a later op for the same game is outstanding, the row is
  /// what that op makes of none on the server.
  Future<void> settleRestored(
    String householdId,
    String collectionEntryId, {
    required String completedSyncQueueId,
  });

  /// Settles [op] as done when the server says it can no longer apply: the
  /// collection entry is gone, the game is not excluded, or the viewer is
  /// not a member. Completes [completedSyncQueueId] in the same transaction.
  ///
  /// A restore is settled as [settleRestored] settles one: each of those
  /// answers says the server holds no exclusion of the game, which is what
  /// the restore asks.
  ///
  /// Any other op is dropped: what it did here goes, unless a later op for
  /// the same thing is outstanding. A sharing change's waiting value is
  /// cleared, or set back to an earlier outstanding change's, and an
  /// excluded game is deleted, or set back to what an earlier outstanding op
  /// of it made it. With a later op outstanding, an excluded game is what
  /// that op makes of none on the server.
  Future<void> settleGone(
    CollectionSharingOperation op, {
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
