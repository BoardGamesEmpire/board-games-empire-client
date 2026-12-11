import 'package:equatable/equatable.dart';

/// Input to deleting a household (#477).
sealed class DeleteHouseholdEvent extends Equatable {
  const DeleteHouseholdEvent();

  @override
  List<Object?> get props => [];
}

/// Delete the household [householdId], the server's id for it. [currentUserId]
/// is the signed-in person, whose own membership row the cache write removes.
final class DeleteHouseholdRequested extends DeleteHouseholdEvent {
  const DeleteHouseholdRequested(this.householdId, this.currentUserId);

  final String householdId;
  final String currentUserId;

  @override
  List<Object?> get props => [householdId, currentUserId];
}

/// The person closed the failure banner.
final class DeleteHouseholdFailureDismissed extends DeleteHouseholdEvent {
  const DeleteHouseholdFailureDismissed();
}
