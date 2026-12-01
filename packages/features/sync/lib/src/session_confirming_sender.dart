import 'package:interfaces/orchestration.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';

/// A [SyncOperationSender] that sends only while the session is still the
/// user the session scope belongs to (#432).
///
/// On web every tab shares one session cookie. A sign-in in another tab
/// moves it to another user under a tab still presenting the first, and an
/// op sent then is created as the other user on the server while this
/// device records it as the first. So each delivery asks the
/// [SessionIdentityGuard] first.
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
/// Known gap: the guard answers before [_inner] claims the entry and sends
/// it, and each step awaits. A sign-in in another tab that lands in that
/// window is caught further down: on web the remotes [_inner] sends through
/// ask the guard again themselves, just before the request leaves and again
/// before its answer is used (#587). A refusal there reads as a request that
/// got no answer, [SyncFailure.unreachable], and the op goes back to the
/// queue. What stays open is a cookie that changed without this tab having
/// heard of it yet. Only the server can close that, by refusing a request
/// whose session is not the user the client meant (backend#793).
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
