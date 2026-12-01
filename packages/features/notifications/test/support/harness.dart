import 'package:flutter/material.dart';
import 'package:models/domain.dart';
import 'package:notifications/l10n/notifications_localizations.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// The reason the shell gives a control that waits for a connection.
const onlineOnlyCopy = "Available when you're online";

/// What the server says of a notification this version can't word (#1159).
const serverMessage = NotificationMessage(
  title: 'Something new happened',
  body: 'More about it.',
);

/// A notification of a kind this version can't word, in the server's text,
/// that opens what [target] names, or nothing (#1159).
UserNotification serverText(
  String id, {
  NotificationMessage message = serverMessage,
  ServerNotificationTarget? target,
}) => UserNotification(
  id: id,
  type: 'SomethingNew',
  payload: const {},
  read: false,
  createdAt: DateTime.utc(2026, 11, 25, 12),
  message: message,
  target: target,
);

/// A failed import, whose server error is [error]: a row that opens nothing
/// and quotes it as an error (#1158).
UserNotification failedImport(
  String id, {
  String error = 'BoardGameGeek did not answer.',
}) => UserNotification(
  id: id,
  type: 'ImportFailed',
  payload: {'jobId': 'j1', 'batchId': 'b1', 'error': error},
  read: false,
  createdAt: DateTime.utc(2026, 11, 26, 12),
);

/// [serverText] with [unbrokenTitle] and [unbrokenBody].
UserNotification unbrokenServerText(
  String id, {
  ServerNotificationTarget? target,
}) => serverText(
  id,
  message: NotificationMessage(title: unbrokenTitle, body: unbrokenBody),
  target: target,
);

/// A title with nowhere to break but between any two letters.
final String unbrokenTitle = 't' * 200;

/// A body with nowhere to break but between any two letters.
final String unbrokenBody = 'b' * 200;

/// [child] under the app's theme, this feature's strings and a connectivity
/// scope that is [offline] or not, as the shell hosts a screen.
Widget hostScreen(Widget child, {ThemeData? theme, bool offline = false}) =>
    MaterialApp(
      theme: theme ?? BgeTheme.light(),
      localizationsDelegates: NotificationsLocalizations.localizationsDelegates,
      supportedLocales: NotificationsLocalizations.supportedLocales,
      home: BgeConnectivityScope(
        offline: offline,
        noticeShowing: offline,
        onlineOnlyReason: onlineOnlyCopy,
        child: child,
      ),
    );

/// [page] as the page a pop-up opens from, under the app's theme, this
/// feature's strings and a connectivity scope that is [offline] or not.
///
/// The scope is above the navigator, where the shell puts it, so a pop-up on
/// the root navigator reads it as the app's do. [hostScreen] puts it inside
/// the page's route, where no pop-up can reach it.
Widget hostPopupOpener(Widget page, {ThemeData? theme, bool offline = false}) =>
    MaterialApp(
      theme: theme ?? BgeTheme.light(),
      localizationsDelegates: NotificationsLocalizations.localizationsDelegates,
      supportedLocales: NotificationsLocalizations.supportedLocales,
      builder: (context, navigator) => BgeConnectivityScope(
        offline: offline,
        noticeShowing: offline,
        onlineOnlyReason: onlineOnlyCopy,
        child: navigator ?? const SizedBox.shrink(),
      ),
      home: page,
    );
