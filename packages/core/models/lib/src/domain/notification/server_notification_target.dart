import 'package:equatable/equatable.dart';

/// What the server says a notification is about, for a client to open
/// (#1159).
///
/// Only the kinds this client knows have a class here; a notification with
/// any other kind has no target. Switch over it exhaustively: more kinds
/// bring more classes.
sealed class ServerNotificationTarget extends Equatable {
  const ServerNotificationTarget();
}

/// A game.
final class ServerGameTarget extends ServerNotificationTarget {
  const ServerGameTarget(this.gameId);

  final String gameId;

  @override
  List<Object?> get props => [gameId];
}

/// An event, with the date [occurrenceId] names and the nomination
/// [nominationId] names, where either is given.
final class ServerEventTarget extends ServerNotificationTarget {
  const ServerEventTarget(
    this.eventId, {
    this.occurrenceId,
    this.nominationId,
  });

  final String eventId;
  final String? occurrenceId;
  final String? nominationId;

  @override
  List<Object?> get props => [eventId, occurrenceId, nominationId];
}

/// A household.
final class ServerHouseholdTarget extends ServerNotificationTarget {
  const ServerHouseholdTarget(this.householdId);

  final String householdId;

  @override
  List<Object?> get props => [householdId];
}

/// An invite among the ones a household sent.
final class ServerHouseholdInvitesTarget extends ServerNotificationTarget {
  const ServerHouseholdInvitesTarget(
    this.householdId, {
    required this.inviteId,
  });

  final String householdId;
  final String inviteId;

  @override
  List<Object?> get props => [householdId, inviteId];
}

/// An invite the caller received, to the event [eventId] names or the
/// household [householdId] names. [inviteId] alone names the invite.
final class ServerReceivedInviteTarget extends ServerNotificationTarget {
  const ServerReceivedInviteTarget(
    this.inviteId, {
    this.eventId,
    this.householdId,
  });

  final String inviteId;
  final String? eventId;
  final String? householdId;

  @override
  List<Object?> get props => [inviteId, eventId, householdId];
}

/// A DataGateway.
final class ServerDataGatewayTarget extends ServerNotificationTarget {
  const ServerDataGatewayTarget(this.gatewayId);

  final String gatewayId;

  @override
  List<Object?> get props => [gatewayId];
}
