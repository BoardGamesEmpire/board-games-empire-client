# notifications

Your notifications on the active server (#475): one list of every
notification, read or not, each worded from its type and payload, or in the
server's words where the app can't word it, and opening what it's about.

## Shape

- `presentNotification`: a pure function from a `UserNotification` to a
  `NotificationPresentation`, an icon, a title, an optional detail line and
  quote, and a `NotificationTarget`. It never throws. The type's presenter
  comes first. Where there is none, or the payload is missing a field the
  wording needs, the server's text and target come next, each read without
  the other (#1159). With neither it is the plain row: no target, and the
  user can only mark it read.
- `NotificationTarget`: a sealed class naming what a row opens in the app's
  own terms. app_shell turns it into a location, so this package names no
  route.

The types worded today are the ones `present_notification.dart` switches over.
