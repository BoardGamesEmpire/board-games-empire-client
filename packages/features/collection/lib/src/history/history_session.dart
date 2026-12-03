import 'package:observability/observability.dart';

/// Asks that the session is still the user's before a request about their own
/// history (#432, #1134): a copy's, or their rating's.
///
/// On the web every tab shares one session cookie, so a read under another
/// user's session would show that user's history here, and a write would
/// correct theirs. So [confirm] is asked before every request, reads included.
/// A no, or a throw, which is logged by its type alone, sends nothing and
/// throws [HistorySessionUnconfirmed]. Null, as on native, is always yes.
Future<void> confirmHistorySession(
  Future<bool> Function()? confirm, {
  required BgeLogger logger,
}) async {
  if (confirm == null) return;
  bool confirmed;
  try {
    confirmed = await confirm();
  } on Object catch (error, stackTrace) {
    logger.warn(
      'Confirming the session failed',
      stackTrace: stackTrace,
      context: {'error': '${error.runtimeType}'},
    );
    confirmed = false;
  }
  if (!confirmed) throw const HistorySessionUnconfirmed();
}

/// The session could not be confirmed as the user's, so nothing was sent
/// (#432).
final class HistorySessionUnconfirmed implements Exception {
  const HistorySessionUnconfirmed();

  @override
  String toString() => 'HistorySessionUnconfirmed';
}
