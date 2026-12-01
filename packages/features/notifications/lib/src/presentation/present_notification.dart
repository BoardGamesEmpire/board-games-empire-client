import 'package:flutter/material.dart';
import 'package:models/domain.dart';
import 'package:notifications/l10n/notifications_localizations.dart';
import 'package:notifications/src/presentation/data_gateway_presenter.dart';
import 'package:notifications/src/presentation/event_presenter.dart';
import 'package:notifications/src/presentation/game_presenter.dart';
import 'package:notifications/src/presentation/household_presenter.dart';
import 'package:notifications/src/presentation/notification_presentation.dart';
import 'package:notifications/src/presentation/server_target.dart';
import 'package:notifications/src/presentation/username_variant_presenter.dart';

/// Words [notification] for its row (#475). Never throws.
///
/// A type the app words keeps its own wording, icon and target. One this
/// version doesn't know, or whose payload is missing a field the wording
/// needs, shows the server's own text and opens what the server says it's
/// about (#1159), where the server sent them and the app has somewhere to
/// open. The server sends new kinds of notification before the client knows
/// them, and one the client can't read must never fail the list.
NotificationPresentation presentNotification(
  NotificationsLocalizations l10n,
  UserNotification notification,
) {
  final payload = notification.payload;
  final presentation = switch (notification.type) {
    'HouseholdInviteReceived' => presentHouseholdInviteReceived(l10n, payload),
    'HouseholdInviteAwaitingApproval' => presentHouseholdInviteAwaitingApproval(
      l10n,
      payload,
    ),
    'HouseholdInviteAccepted' => presentHouseholdInviteAccepted(l10n, payload),
    'HouseholdInviteDeclined' => presentHouseholdInviteDeclined(l10n, payload),
    'HouseholdOwnershipTransferred' => presentHouseholdOwnershipTransferred(
      l10n,
      payload,
    ),
    'DataGatewayAutoDisabled' => presentDataGatewayAutoDisabled(l10n, payload),
    'DataGatewayCapabilitiesLost' => presentDataGatewayCapabilitiesLost(
      l10n,
      payload,
    ),
    'EventCreated' => presentEventCreated(l10n, payload),
    'EventReopened' => presentEventReopened(l10n, payload),
    'EventCancelled' => presentEventCancelled(l10n, payload),
    'EventDeleted' => presentEventDeleted(l10n, payload),
    'EventAttendeeRemoved' => presentEventAttendeeRemoved(l10n, payload),
    'EventRsvpReceived' => presentEventRsvpReceived(l10n, payload),
    'EventRsvpChanged' => presentEventRsvpChanged(l10n, payload),
    'EventInviteReceived' => presentEventInviteReceived(l10n, payload),
    'EventInviteAccepted' => presentEventInviteAccepted(l10n, payload),
    'EventInviteDeclined' => presentEventInviteDeclined(l10n, payload),
    'EventOccurrenceProposed' => presentEventDateChange(
      l10n,
      payload,
      EventDateChange.proposed,
    ),
    'EventOccurrenceConfirmed' => presentEventDateChange(
      l10n,
      payload,
      EventDateChange.confirmed,
    ),
    'EventOccurrenceDeclined' => presentEventDateChange(
      l10n,
      payload,
      EventDateChange.declined,
    ),
    'EventOccurrenceCanceled' => presentEventDateChange(
      l10n,
      payload,
      EventDateChange.canceled,
    ),
    'EventOccurrenceRescheduled' => presentEventDateChange(
      l10n,
      payload,
      EventDateChange.rescheduled,
    ),
    'GameNominated' => presentGameNominated(l10n, payload),
    'GameNominationApproved' => presentNominationOutcome(
      l10n,
      payload,
      NominationOutcome.approved,
    ),
    'GameNominationRejected' => presentNominationOutcome(
      l10n,
      payload,
      NominationOutcome.rejected,
    ),
    'GameNominationPassed' => presentNominationOutcome(
      l10n,
      payload,
      NominationOutcome.passed,
    ),
    'GameNominationFailed' => presentNominationOutcome(
      l10n,
      payload,
      NominationOutcome.failed,
    ),
    'GameNominationQuorumNotMet' => presentNominationOutcome(
      l10n,
      payload,
      NominationOutcome.quorumNotMet,
    ),
    'GameAddedToEvent' => presentGameAddedToEvent(l10n, payload),
    'GameRemovedFromEvent' => presentGameRemovedFromEvent(l10n, payload),
    'GameImported' => presentGameImported(l10n, payload),
    'ExpansionImported' => presentExpansionImported(l10n, payload),
    'WatchedExpansionImported' => presentWatchedExpansionImported(
      l10n,
      payload,
    ),
    'ImportFailed' => presentImportFailed(l10n, payload),
    'GameShareReceived' => presentGameShareReceived(l10n, payload),
    'UsernameVariantAssigned' => presentUsernameVariantAssigned(l10n, payload),
    _ => null,
  };
  return presentation ?? _fallback(l10n, notification);
}

/// The row for a notification the app can't word: the server's text as it
/// came, and what the server says it's about (#1159). Each is read without
/// the other. With no text the title says the app can't show it, and with no
/// target, or one the app doesn't open, the row opens nothing.
NotificationPresentation _fallback(
  NotificationsLocalizations l10n,
  UserNotification notification,
) {
  final message = notification.message;
  final target = notification.target;
  return NotificationPresentation(
    icon: Icons.notifications_none,
    title: message?.title ?? l10n.notificationUnknownTitle,
    quote: message?.body,
    target: target == null ? null : notificationTargetFor(target),
  );
}
