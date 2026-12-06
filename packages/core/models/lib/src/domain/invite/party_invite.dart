import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:models/src/domain/household/household_invite_status.dart';
import 'package:models/src/domain/invite/invite_context.dart';
import 'package:models/src/domain/user/user_summary.dart';

part 'party_invite.freezed.dart';

/// An invite to a household or an event (#1119).
///
/// Online-only, like `HouseholdInvite`: read from the server whenever an
/// invite screen opens and never stored on the device. [context] says what
/// the invite is to.
///
/// [status] reuses `HouseholdInviteStatus`, whose values are the backend's
/// `InviteStatus`, shared by every kind of invite. Renaming it to match is out
/// of scope here.
@freezed
abstract class PartyInvite with _$PartyInvite {
  const factory PartyInvite({
    required String id,
    required HouseholdInviteStatus status,
    required UserSummary inviter,
    required InviteContext context,
    required DateTime expiresAt,
    required DateTime createdAt,

    /// What the inviter called the invitee. Optional on send.
    String? inviteeName,

    /// The address an email invite went to.
    String? inviteeEmail,

    /// The inviter's note, if any; at most 1000 characters on send.
    String? message,
  }) = _PartyInvite;
  const PartyInvite._();

  /// Who the invite is for, as far as the row says. Null for an invite by
  /// user id that the inviter gave no name.
  String? get inviteeLabel => inviteeName ?? inviteeEmail;

  bool get isEvent => context is EventInviteContext;

  bool get isHousehold => context is HouseholdInviteContext;
}
