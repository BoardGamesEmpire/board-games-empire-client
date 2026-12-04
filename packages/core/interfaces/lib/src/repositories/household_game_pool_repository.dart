import 'package:models/domain.dart';

/// Each household's game pool as last read whole from the server, kept on
/// this device for the signed-in user, so it can be read offline (#492).
///
/// The copy is the viewer's own: what the server sends depends on what the
/// caller can read, so one user's copy is never shown to another signed in to
/// the same server here.
///
/// It goes when the viewer leaves the household or is removed from it, when
/// the household goes from the cache, and with the rest of that server's
/// cache. Those removals belong to the household repository, which deletes
/// the household and its members.
abstract interface class HouseholdGamePoolRepository {
  /// Stores [games] as [householdId]'s whole game pool, in the order given,
  /// each game's owners in theirs.
  ///
  /// One transaction: the stored copy is deleted, [games] written, and the
  /// read recorded, so a reader sees the old game pool or the new one, never
  /// a mix. A write that fails leaves the old one. [games] holds each game
  /// once and each of its owners' collection entries once, as the read gives
  /// them; a repeat fails the write. [householdId] must be cached.
  ///
  /// Writes nothing when the viewer has no member
  /// row in [householdId]: a read that comes back after their membership was
  /// removed would otherwise put back the copy the removal deleted.
  Future<void> replaceGamePool(String householdId, List<GamePoolGame> games);

  /// Deletes [householdId]'s stored game pool, so it reads as never read.
  Future<void> clearGamePool(String householdId);

  /// [householdId]'s stored game pool, and again on each change: null until a
  /// whole game pool has been stored, then the games in their stored order,
  /// empty for a game pool with none.
  ///
  /// The stream closes when the user's session ends.
  Stream<List<GamePoolGame>?> watchGamePool(String householdId);
}
