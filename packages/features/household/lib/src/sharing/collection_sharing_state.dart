import 'package:equatable/equatable.dart';
import 'package:models/domain.dart';

/// What the collection sharing switch shows (#493): whether it is [on],
/// and whether a change to it is [waiting] to reach the server.
final class CollectionSharingSwitch extends Equatable {
  const CollectionSharingSwitch({required this.on, required this.waiting});

  final bool on;
  final bool waiting;

  @override
  List<Object?> get props => [on, waiting];
}

/// The "Your sharing" section's state (#493).
final class CollectionSharingState extends Equatable {
  const CollectionSharingState({
    this.sharing,
    this.excludedRead = false,
    this.excluded,
    this.refreshFailed = false,
    this.refreshing = false,
    this.reading = false,
  });

  /// The switch, or null until the viewer's member row is read: a member
  /// row is what the switch reflects, and with none there is nothing to
  /// turn.
  final CollectionSharingSwitch? sharing;

  /// Whether the store has answered with the excluded games.
  final bool excludedRead;

  /// The viewer's excluded games in the store's order, waiting rows first
  /// and then the newest, less those put back on this screen whose write
  /// hasn't landed. Null where this device has never read them.
  final List<ExcludedGame>? excluded;

  /// Whether the last read of the excluded games from the server failed.
  final bool refreshFailed;

  /// Whether a read the viewer asked for is running.
  final bool refreshing;

  /// Whether any read of the excluded games from the server is running:
  /// the one the section starts as it opens, as well as a retry.
  final bool reading;

  @override
  List<Object?> get props => [
    sharing,
    excludedRead,
    excluded,
    refreshFailed,
    refreshing,
    reading,
  ];
}
