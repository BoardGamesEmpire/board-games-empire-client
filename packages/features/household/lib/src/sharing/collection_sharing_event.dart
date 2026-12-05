import 'package:equatable/equatable.dart';
import 'package:hydration/hydration.dart';
import 'package:models/domain.dart';

/// Events of `CollectionSharingBloc`, the "Your sharing" section's (#493).
///
/// Four are the viewer's: [CollectionSharingToggled],
/// [CollectionSharingPutBack], [CollectionSharingReasonEdited] and
/// [CollectionSharingRetryRequested]. The rest exist because the bloc's
/// stream subscriptions have to land somewhere its handlers can emit from.
sealed class CollectionSharingEvent extends Equatable {
  const CollectionSharingEvent();

  @override
  List<Object?> get props => const [];
}

/// The viewer turned their collection sharing [on] or off.
final class CollectionSharingToggled extends CollectionSharingEvent {
  const CollectionSharingToggled({required this.on});

  final bool on;

  @override
  List<Object?> get props => [on];
}

/// The viewer put back the excluded game of collection entry
/// [collectionEntryId], so it is in the household's game pool again.
final class CollectionSharingPutBack extends CollectionSharingEvent {
  const CollectionSharingPutBack(this.collectionEntryId);

  final String collectionEntryId;

  @override
  List<Object?> get props => [collectionEntryId];
}

/// The viewer saved [reason] as their note on the excluded game of
/// collection entry [collectionEntryId]; null clears it.
///
/// The reason is the viewer's own note: [toString] leaves it out, so no log
/// line carries it.
final class CollectionSharingReasonEdited extends CollectionSharingEvent {
  const CollectionSharingReasonEdited(this.collectionEntryId, this.reason);

  final String collectionEntryId;
  final String? reason;

  @override
  List<Object?> get props => [collectionEntryId, reason];

  @override
  String toString() => 'CollectionSharingReasonEdited($collectionEntryId)';
}

/// The viewer asked for their excluded games to be read from the server
/// again.
final class CollectionSharingRetryRequested extends CollectionSharingEvent {
  const CollectionSharingRetryRequested();
}

/// The household's member rows changed, the viewer's among them.
final class CollectionSharingMembersUpdated extends CollectionSharingEvent {
  const CollectionSharingMembersUpdated(this.members);

  final List<HouseholdMember> members;

  @override
  List<Object?> get props => [members];
}

/// The stored excluded games changed: the list, or null where this device
/// has never read it.
final class CollectionSharingExcludedUpdated extends CollectionSharingEvent {
  const CollectionSharingExcludedUpdated(this.games);

  final List<ExcludedGame>? games;

  @override
  List<Object?> get props => [games];
}

/// The excluded games' refresh reported a change.
final class CollectionSharingHydrationUpdated extends CollectionSharingEvent {
  const CollectionSharingHydrationUpdated(this.hydration);

  final Hydration hydration;

  @override
  List<Object?> get props => [hydration];
}
