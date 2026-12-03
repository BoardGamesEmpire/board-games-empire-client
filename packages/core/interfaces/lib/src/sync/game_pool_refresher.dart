/// Asks for a household's cached game pool to be read again (#492).
///
/// The sync queue's sender asks it once a change to collection sharing has
/// landed on the server (#493), so the game pool the device shows follows the
/// change without the user opening the page. It lives here, in `interfaces`,
/// because the sender and the household feature that implements it cannot
/// depend on each other.
///
/// Absent from a container with no household client, or with no
/// `HouseholdGamePoolRepository` to write to, which a caller reads as
/// "nothing to refresh".
abstract interface class GamePoolRefresher {
  /// Reads [householdId]'s game pool again and replaces the cached copy, in a
  /// read that starts after this call, waiting out one in flight: a read
  /// begun before the change may predate it.
  ///
  /// Completes when that read ends. Never throws: a read that fails leaves
  /// the cached game pool as it was, and a caller has nothing to do about it.
  Future<void> refreshAfterChange(String householdId);
}
