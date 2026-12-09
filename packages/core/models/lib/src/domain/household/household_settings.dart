import 'package:freezed_annotation/freezed_annotation.dart';

import 'package:models/src/domain/common/reach.dart';
import 'package:models/src/domain/household/member_invite_policy.dart';

part 'household_settings.freezed.dart';
part 'household_settings.g.dart';

/// A household's settings, as the server holds them beside the household.
///
/// Read today: the member invite policy (#476) and the game pool reach (#123).
/// The server plans more settings for the same object, such as join policy.
/// The household's own reach is not here: it is a field of `Household`.
@freezed
abstract class HouseholdSettings with _$HouseholdSettings {
  const factory HouseholdSettings({
    /// Whether members may invite. A policy name this client does not know
    /// deserializes to [MemberInvitePolicy.unknown].
    @JsonKey(unknownEnumValue: MemberInvitePolicy.unknown)
    required MemberInvitePolicy memberInvitePolicy,

    /// Who can see the household's game pool. [Reach.unknown] when this client
    /// has not read it, or the server sent a name this client does not know.
    /// Never sent while unknown.
    @JsonKey(unknownEnumValue: Reach.unknown)
    @Default(Reach.unknown)
    Reach gamePoolReach,
  }) = _HouseholdSettings;

  factory HouseholdSettings.fromJson(Map<String, dynamic> json) =>
      _$HouseholdSettingsFromJson(json);
}
