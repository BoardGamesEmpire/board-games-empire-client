import 'package:observability/observability.dart';

/// How the history of a copy or a rating logs a failure (#1134).
extension HistoryLog on BgeLogger {
  /// Logs [message] with [error]'s type alone: its text could hold what the
  /// history says, which is the owner's own.
  void warnByType(String message, Object error, StackTrace stackTrace) => warn(
    message,
    stackTrace: stackTrace,
    context: {'error': '${error.runtimeType}'},
  );
}
