import 'package:flutter/material.dart';
import 'package:notifications/l10n/notifications_localizations.dart';
import 'package:notifications/src/presentation/notification_presentation.dart';
import 'package:notifications/src/presentation/notification_target.dart';
import 'package:notifications/src/presentation/payload_fields.dart';

// The notifications about a game: an import finishing or failing, and a game
// shared with the user (#1158, #1146). Each function but `ImportFailed`'s
// returns null when a field its wording or target needs is missing or isn't
// a string, and `presentNotification` then falls back to the server's text
// and target, or the plain row (#1159). Game titles and people's names go in
// as the server sent them. The payloads also carry job, batch and share ids
// and a thumbnail, which nothing here opens or shows.

/// `GameImported`: a game reached the server for the first time, through an
/// import. Opens the game.
NotificationPresentation? presentGameImported(
  NotificationsLocalizations l10n,
  Map<String, Object?> payload,
) {
  final game = _game(payload);
  if (game == null) return null;
  return NotificationPresentation(
    icon: Icons.download_done_outlined,
    title: l10n.notificationGameImportedTitle(game.title),
    target: GameTarget(game.id),
  );
}

/// `ExpansionImported`: an expansion reached the server for the first time,
/// through an import. Opens the expansion.
NotificationPresentation? presentExpansionImported(
  NotificationsLocalizations l10n,
  Map<String, Object?> payload,
) {
  final game = _game(payload);
  if (game == null) return null;
  return NotificationPresentation(
    icon: Icons.extension_outlined,
    title: l10n.notificationExpansionImportedTitle(game.title),
    target: GameTarget(game.id),
  );
}

/// `WatchedExpansionImported`: a base game the user watches gained an
/// expansion. Opens the expansion, which is `gameId`, not the base game the
/// payload also names.
NotificationPresentation? presentWatchedExpansionImported(
  NotificationsLocalizations l10n,
  Map<String, Object?> payload,
) {
  final game = _game(payload);
  final baseGameTitle = nonBlankString(payload, 'baseGameTitle');
  if (game == null || baseGameTitle == null) return null;
  return NotificationPresentation(
    icon: Icons.new_releases_outlined,
    title: l10n.notificationWatchedExpansionImportedTitle(
      baseGameTitle,
      game.title,
    ),
    target: GameTarget(game.id),
  );
}

/// `ImportFailed`: an import failed. The row opens nothing, because the app
/// has no page for an import yet (#596), and it needs nothing from the
/// payload. `error` is the server's own message, so it is the quote,
/// untranslated, and an error the page offers to copy; with none readable the
/// row has the title alone.
NotificationPresentation presentImportFailed(
  NotificationsLocalizations l10n,
  Map<String, Object?> payload,
) {
  return NotificationPresentation(
    icon: Icons.error_outline,
    title: l10n.notificationImportFailedTitle,
    quote: nonBlankString(payload, 'error'),
    quoteIsError: true,
  );
}

/// `GameShareReceived`, sent to the user a share names, when it takes effect:
/// opens the game.
NotificationPresentation? presentGameShareReceived(
  NotificationsLocalizations l10n,
  Map<String, Object?> payload,
) {
  final game = _game(payload);
  final sharerName = nonBlankString(payload, 'sharerName');
  if (game == null || sharerName == null) return null;
  return NotificationPresentation(
    icon: Icons.share_outlined,
    title: l10n.notificationGameShareReceivedTitle(sharerName, game.title),
    target: GameTarget(game.id),
  );
}

/// The game all payloads here but `ImportFailed`'s name, or null when one
/// doesn't.
({String id, String title})? _game(Map<String, Object?> payload) {
  final id = nonBlankString(payload, 'gameId');
  final title = nonBlankString(payload, 'gameTitle');
  if (id == null || title == null) return null;
  return (id: id, title: title);
}
