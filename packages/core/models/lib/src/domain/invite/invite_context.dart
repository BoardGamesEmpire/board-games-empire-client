import 'package:meta/meta.dart';
import 'package:models/src/domain/event/event_role.dart';
import 'package:models/src/domain/household/household_role.dart';

/// What an invite is to: a household, an event, or something this client does
/// not know yet (#1119).
///
/// The network mapper picks the case from the row's `type`, and maps a type
/// it does not know to [UnknownInviteContext] instead of failing the row.
@immutable
sealed class InviteContext {
  const InviteContext();
}

/// An invite to join a household.
///
/// [householdId] and [householdName] are null when the row sits in a
/// household's own list, since that screen already knows them.
final class HouseholdInviteContext extends InviteContext {
  const HouseholdInviteContext({
    this.householdId,
    this.householdName,
    this.role,
  });

  final String? householdId;
  final String? householdName;

  /// The role accepting would grant. Null when the server sends none.
  final HouseholdRole? role;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HouseholdInviteContext &&
          other.householdId == householdId &&
          other.householdName == householdName &&
          other.role == role;

  @override
  int get hashCode => Object.hash(householdId, householdName, role);

  @override
  String toString() =>
      'HouseholdInviteContext(householdId: $householdId, '
      'householdName: $householdName, role: $role)';
}

/// An invite to attend an event.
final class EventInviteContext extends InviteContext {
  const EventInviteContext({required this.eventId, this.eventTitle, this.role});

  final String eventId;

  /// Null when the row does not carry the title.
  final String? eventTitle;

  /// The role accepting would grant. Null when the server sends none.
  final EventRole? role;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is EventInviteContext &&
          other.eventId == eventId &&
          other.eventTitle == eventTitle &&
          other.role == role;

  @override
  int get hashCode => Object.hash(eventId, eventTitle, role);

  @override
  String toString() =>
      'EventInviteContext(eventId: $eventId, eventTitle: $eventTitle, '
      'role: $role)';
}

/// An invite whose `type` this client does not know. Kept so the row still
/// shows, and a screen can offer no action it cannot honour.
final class UnknownInviteContext extends InviteContext {
  const UnknownInviteContext({required this.type});

  /// The `type` string the server sent.
  final String type;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is UnknownInviteContext && other.type == type;

  @override
  int get hashCode => type.hashCode;

  @override
  String toString() => 'UnknownInviteContext(type: $type)';
}
