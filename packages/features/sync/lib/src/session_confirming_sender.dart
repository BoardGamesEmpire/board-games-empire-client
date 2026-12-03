import 'package:interfaces/orchestration.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';

/// A [SyncOperationSender] that sends only while the session is still the
/// user the session scope belongs to (#432).
///
/// An op sent once a sign-in in another tab has moved the session cookie is
/// created as the other user on the server, while this device records it as
/// the first's. So each delivery asks the [SessionIdentityGuard] first.
///
/// A refusal claims and counts nothing, and the op stays queued for a sender
/// that can send it. It comes back as the failure the same finding would be
/// from the server: [SyncFailure.sessionRejected], a 401's, when the session
/// is another user's, so a drain asks the auth layer about it; and
/// [SyncFailure.unreachable] when the guard could not ask, so an offline
/// drain does not. The inline create reads either as saved but not yet
/// sent, and a drain stops its pass on either.
///
/// Every sender of the session goes through this one — the inline creates
/// and the queue drain (#447) — so the check holds for all of them without
/// each asking. Native composes no guard, and so no wrapper.
///
/// What stays open is what `WebSessionMonitor`, in `web_network`, lists: a
/// move of the cookie this tab has not heard of, for one. A move it hears of
/// after the answer here, while [_inner] claims the entry and sends it, is
/// caught below up to the gate's own check: on web the session gate under the
/// remotes [_inner] sends through asks before the request goes out and again
/// before its answer is used (#587). Past the first of those only the answer
/// is dropped. A refusal there reads as a request that got no answer,
/// [SyncFailure.unreachable], and the op goes back to the queue.
class SessionConfirmingSender implements SyncOperationSender {
  const SessionConfirmingSender({
    required this._inner,
    required this._guard,
    required this._userId,
  });

  final SyncOperationSender _inner;
  final SessionIdentityGuard _guard;
  final String _userId;

  @override
  Future<SyncDelivery> deliver(String entryId, SyncOperation operation) async =>
      await _refusal() ?? await _inner.deliver(entryId, operation);

  @override
  Future<SyncDelivery> deliverEntry(SyncQueueEntry entry) async =>
      await _refusal() ?? await _inner.deliverEntry(entry);

  /// The failure to hand back instead of sending, or null to send.
  Future<SyncDelivery?> _refusal() async {
    final answer = await _guard.confirm(_userId);
    return switch (answer) {
      SessionConfirmation.confirmed => null,
      SessionConfirmation.notThisUser => SyncFailed(
        SyncFailure.sessionRejected,
        SessionNotConfirmedException(answer),
      ),
      SessionConfirmation.unanswered => SyncFailed(
        SyncFailure.unreachable,
        SessionNotConfirmedException(answer),
      ),
    };
  }
}
