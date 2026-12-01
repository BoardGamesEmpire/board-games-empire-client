import 'package:equatable/equatable.dart';
import 'package:flutter/widgets.dart';
import 'package:notifications/src/presentation/notification_target.dart';

/// How a row shows one notification (#475): an icon, a title, and at most a
/// line of detail and a quote, worded from the notification's type and
/// payload, or in the server's own words where the app can't word it (#1159).
final class NotificationPresentation extends Equatable {
  const NotificationPresentation({
    required this.icon,
    required this.title,
    this.detail,
    this.quote,
    this.quoteIsError = false,
    this.target,
  });

  final IconData icon;
  final String title;

  /// A second line, in the app's words.
  final String? detail;

  /// Text the server wrote, shown as it came and never translated: a host's
  /// reason, a DataGateway's upstream error, a failed import's error, or the
  /// body of the server's own message (#1159).
  final String? quote;

  /// Whether [quote] is an error message, such as a DataGateway's upstream
  /// error (#545) or a failed import's (#1158). The Notifications page offers
  /// to copy one, so the user can look it up or report it on any platform.
  final bool quoteIsError;

  /// What the row opens. Null makes it a row that opens nothing, with a Mark
  /// read while unread.
  final NotificationTarget? target;

  @override
  List<Object?> get props => [icon, title, detail, quote, quoteIsError, target];
}
