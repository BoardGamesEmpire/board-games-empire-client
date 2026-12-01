import 'package:interfaces/orchestration.dart';
import 'package:observability/observability.dart' show BgeLogger;

/// What [guard] says of [userId]'s session. The guard promises never to
/// throw; one that does has not answered.
///
/// A throw goes to [log], the caller's own, by its type alone: what a broken
/// guard says of itself is not known to leave the user out.
///
/// Shared by the session gate around a web session's requests (#587) and the
/// streamed games search (#666), so one that throws reads the same to both.
Future<SessionConfirmation> askSessionGuard(
  SessionIdentityGuard guard,
  String userId, {
  required BgeLogger log,
}) async {
  try {
    return await guard.confirm(userId);
  } on Object catch (error) {
    log.warn(
      'The session guard threw; the session reads as unanswered',
      context: {'cause': error.runtimeType.toString()},
    );
    return SessionConfirmation.unanswered;
  }
}
