import 'package:dio_network/src/network/json_reads.dart';
import 'package:dio_network/src/user/user_summary_json.dart';
import 'package:models/domain.dart';

/// Maps a server invite row of any kind to [PartyInvite] (#1118).
///
/// The row's `type` says what it is an invite to, and `role.name` is read
/// for that kind:
///
/// - `Household`: the row's `household { id, name }` when it has one, and a
///   [HouseholdRole]. A household's own list leaves the object out, and so
///   does a single invite's answer.
/// - `Event`: the row's `event { id, title }`. A row without one, from an
///   event's own list or a single invite's answer, takes its id from
///   [eventId], and a row with neither is a [FormatException]: an event
///   invite always names its event.
/// - Any other type is an [UnknownInviteContext] carrying it, so the row
///   still shows.
PartyInvite mapPartyInvite(Map<String, dynamic> json, {String? eventId}) =>
    mapPartyInviteFields(json, context: _contextOf(json, eventId: eventId));

/// Maps a server invite row to [PartyInvite] with [context] in place of the
/// row's own, for an answer that leaves the context out.
PartyInvite mapPartyInviteFields(
  Map<String, dynamic> json, {
  required InviteContext context,
}) => PartyInvite(
  id: json['id'] as String,
  status: HouseholdInviteStatus.fromWire(json['status'] as String),
  inviter: userSummaryFromJson(requireObject(json['inviter'], 'inviter')),
  context: context,
  inviteeName: json['inviteeName'] as String?,
  inviteeEmail: json['inviteeEmail'] as String?,
  message: json['message'] as String?,
  expiresAt: DateTime.parse(json['expiresAt'] as String),
  createdAt: DateTime.parse(json['createdAt'] as String),
);

InviteContext _contextOf(Map<String, dynamic> json, {String? eventId}) {
  final type = json['type'] as String;
  final roleName = (json['role'] as Map<String, dynamic>?)?['name'] as String?;
  switch (type) {
    case 'Household':
      final household = json['household'] as Map<String, dynamic>?;
      return HouseholdInviteContext(
        householdId: household?['id'] as String?,
        householdName: household?['name'] as String?,
        role: roleName == null ? null : HouseholdRole.fromWire(roleName),
      );
    case 'Event':
      final event = json['event'] as Map<String, dynamic>?;
      final id = event?['id'] as String? ?? eventId;
      if (id == null) {
        throw const FormatException(
          'An Event invite names no event, and no eventId was given',
        );
      }
      return EventInviteContext(
        eventId: id,
        eventTitle: event?['title'] as String?,
        role: roleName == null ? null : EventRole.fromWire(roleName),
      );
    default:
      return UnknownInviteContext(type: type);
  }
}
