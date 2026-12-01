import 'package:equatable/equatable.dart';

/// The server's own text for a notification, in the language the server chose
/// (#1159). Plain text, exactly as the server sent it: never markup.
final class NotificationMessage extends Equatable {
  const NotificationMessage({required this.title, this.body});

  final String title;

  /// What there is to say beyond [title], or null when there is nothing.
  final String? body;

  @override
  List<Object?> get props => [title, body];
}
