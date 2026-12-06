/// One event hydrate pass, on demand, for the screens that show what it
/// produced (#496).
///
/// Not the `SessionRehydrator`, for the household's reason (#300): that seam
/// skips an entry whose pass is already running, which is right for a trigger
/// and wrong for a button someone is waiting on. A refresh that silently does
/// nothing is the one outcome a manual affordance cannot afford.
///
/// A named class rather than a bare `Future<void> Function()`, because it is
/// resolved from a container by type, and every feature's callback would
/// share that type.
///
/// It needs no guard of its own: `HydratePass` single-flights (#302), so a
/// press landing on a running pass joins it and waits for it. A discarded
/// create (#499) can use that join: a pass in flight cannot have merged
/// around it, because a pass never writes over a local-only event, and the
/// server's copy of an event carries its own id. A change made on the server,
/// such as an accepted event invite (#511), can't: the pass in flight may
/// have read the events before it, so it has [refreshAfterChange], as the
/// household's and the collection's refreshers do.
///
/// Absent from a container that runs no event hydrate at all (see
/// `EventHydrateInstaller` for which those are), which the screens read as
/// "no retry to offer" rather than offering a button that does nothing.
class EventRefresher {
  /// Wraps `pass`, the shared pass's `run`, which the installer also
  /// registers with the `SessionRehydrator`, so a pressed refresh and a
  /// triggered one report the same way.
  ///
  /// `afterChange` backs [refreshAfterChange]; without it, that is
  /// [refresh].
  const EventRefresher(this._pass, {this._afterChange});

  final Future<void> Function() _pass;
  final Future<void> Function()? _afterChange;

  /// Runs one pass, driving the shared `EventHydrationStatus` around it.
  /// Never throws: the pass reports failure through that status.
  Future<void> refresh() => _pass();

  /// Runs a pass that starts after this call, waiting out one in flight.
  /// Never throws.
  ///
  /// For a change on the server the user is waiting to see, such as an
  /// event invite they accepted (#511). [refresh] joins a running pass,
  /// which may have read the events before the change.
  Future<void> refreshAfterChange() => (_afterChange ?? _pass)();
}
