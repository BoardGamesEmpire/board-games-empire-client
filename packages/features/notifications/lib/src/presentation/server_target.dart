import 'package:models/domain.dart';
import 'package:notifications/src/presentation/notification_target.dart';

/// What the app opens for the target the server sent (#1159), or null when
/// it opens nothing.
///
/// A date opens the event's lineup on that date, and a nomination its
/// nominations, on the date too when there is one. An invite to a household
/// or to an event opens the invite inbox, which lists both (#511, #1133).
/// One that names both an event and a household, or neither, opens nothing.
/// A household's invites open on the Open filter, which includes those
/// awaiting approval.
NotificationTarget? notificationTargetFor(ServerNotificationTarget target) =>
    switch (target) {
      ServerGameTarget(:final gameId) => GameTarget(gameId),
      ServerEventTarget(
        :final eventId,
        :final occurrenceId,
        nominationId: != null,
      ) =>
        EventTarget(
          eventId,
          tab: EventTarget.nominationsTab,
          date: occurrenceId,
        ),
      ServerEventTarget(:final eventId, :final occurrenceId?) => EventTarget(
        eventId,
        tab: EventTarget.lineupTab,
        date: occurrenceId,
      ),
      ServerEventTarget(:final eventId) => EventTarget(eventId),
      ServerHouseholdTarget(:final householdId) => HouseholdTarget(householdId),
      ServerHouseholdInvitesTarget(:final householdId) =>
        HouseholdInvitesTarget(householdId, awaitingApproval: false),
      ServerReceivedInviteTarget(
        eventId: null,
        householdId: != null,
      ) =>
        const InviteInboxTarget(),
      ServerReceivedInviteTarget(
        eventId: != null,
        householdId: null,
      ) =>
        const InviteInboxTarget(),
      ServerReceivedInviteTarget() => null,
      ServerDataGatewayTarget(:final gatewayId) => DataGatewayTarget(gatewayId),
    };
