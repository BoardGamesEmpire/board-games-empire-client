import 'package:equatable/equatable.dart';
import 'package:models/domain.dart';

/// Input to the household edit form (#476).
sealed class EditHouseholdEvent extends Equatable {
  const EditHouseholdEvent();

  @override
  List<Object?> get props => [];
}

/// Save the form as it stands.
///
/// The values arrive as the form holds them, already trimmed: [description]
/// is null when the field is blank, and [memberInvitePolicy] is null when no
/// option is chosen. The bloc works out what changed.
///
/// [reach] and [gamePoolReach] are null when the form leaves them as they
/// are, and [language] is null when none is picked (#123). Neither reach is
/// ever [Reach.unknown], which can't be sent.
final class EditHouseholdSubmitted extends EditHouseholdEvent {
  const EditHouseholdSubmitted({
    required this.name,
    this.description,
    this.memberInvitePolicy,
    this.reach,
    this.language,
    this.gamePoolReach,
  });

  final String name;
  final String? description;
  final MemberInvitePolicy? memberInvitePolicy;

  /// Who can see the household.
  final Reach? reach;

  /// The household's language, as the form holds it: the one picked, or the
  /// cached one.
  final LanguageTagRef? language;

  /// Who can open the household's game pool.
  final Reach? gamePoolReach;

  @override
  List<Object?> get props => [
    name,
    description,
    memberInvitePolicy,
    reach,
    language,
    gamePoolReach,
  ];
}

/// The person changed the form. A failure on show describes the values
/// being replaced, so it goes.
final class EditHouseholdEdited extends EditHouseholdEvent {
  const EditHouseholdEdited();
}
