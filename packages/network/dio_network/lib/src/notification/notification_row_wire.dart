import 'package:dio_network/src/network/non_empty_string.dart';
import 'package:models/domain.dart';

// The server's own text and target on a notification row (#1159). Neither
// reader throws: a value that can't be read is null, so it costs the row that
// one field and nothing else.

/// Reads a row's `message`, `{ title, body? }`, or null when there is no
/// title to show. A body that is blank or not a string is left out. The text
/// is kept exactly as sent.
NotificationMessage? notificationMessageFromWire(Object? value) {
  if (value is! Map<String, dynamic>) return null;
  final title = nonBlankString(value['title']);
  if (title == null) return null;
  return NotificationMessage(title: title, body: nonBlankString(value['body']));
}

/// Reads a row's `target`, or null for a kind this client doesn't know or a
/// target without an id it needs. An optional id that is blank or not a
/// string is left out, and a field this client doesn't know is ignored.
ServerNotificationTarget? notificationTargetFromWire(Object? value) {
  if (value is! Map<String, dynamic>) return null;
  String? id(String field) => nonBlankString(value[field]);

  switch (value['kind']) {
    case 'game':
      final gameId = id('gameId');
      return gameId == null ? null : ServerGameTarget(gameId);
    case 'event':
      final eventId = id('eventId');
      if (eventId == null) return null;
      return ServerEventTarget(
        eventId,
        occurrenceId: id('occurrenceId'),
        nominationId: id('nominationId'),
      );
    case 'household':
      final householdId = id('householdId');
      return householdId == null ? null : ServerHouseholdTarget(householdId);
    case 'householdInvites':
      final householdId = id('householdId');
      final inviteId = id('inviteId');
      if (householdId == null || inviteId == null) return null;
      return ServerHouseholdInvitesTarget(householdId, inviteId: inviteId);
    case 'receivedInvite':
      final inviteId = id('inviteId');
      if (inviteId == null) return null;
      return ServerReceivedInviteTarget(
        inviteId,
        eventId: id('eventId'),
        householdId: id('householdId'),
      );
    case 'dataGateway':
      final gatewayId = id('gatewayId');
      return gatewayId == null ? null : ServerDataGatewayTarget(gatewayId);
    default:
      return null;
  }
}
