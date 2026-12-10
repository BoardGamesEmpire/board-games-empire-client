import 'package:equatable/equatable.dart';

/// Input to the Recently deleted list (#461).
sealed class RecentlyDeletedEvent extends Equatable {
  const RecentlyDeletedEvent();

  @override
  List<Object?> get props => [];
}

/// Read the list from the server, from its first page. The rows on screen
/// stay while it runs.
final class RecentlyDeletedLoadRequested extends RecentlyDeletedEvent {
  const RecentlyDeletedLoadRequested();
}

/// Read the next page and add it below the rows on screen.
final class RecentlyDeletedMoreRequested extends RecentlyDeletedEvent {
  const RecentlyDeletedMoreRequested();
}

/// Restore the deleted household [householdId].
final class RecentlyDeletedRestoreRequested extends RecentlyDeletedEvent {
  const RecentlyDeletedRestoreRequested(this.householdId);

  final String householdId;

  @override
  List<Object?> get props => [householdId];
}

/// The person closed the banner saying how the last restore ended.
final class RecentlyDeletedOutcomeDismissed extends RecentlyDeletedEvent {
  const RecentlyDeletedOutcomeDismissed();
}
