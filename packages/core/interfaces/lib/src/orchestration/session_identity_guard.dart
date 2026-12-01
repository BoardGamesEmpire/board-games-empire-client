/// Answers whether the session the server will see is still the user a
/// per-user scope belongs to (#432).
///
/// On web every tab shares one session cookie while each holds its own
/// user scope. A sign-in in another tab moves the cookie to another user
/// under a tab that goes on presenting the first, and every request that tab
/// sends then acts as the second: a hydrate writes the second user's rows
/// into the first's cache, and a create is owned by one user on the server
/// and another here.
///
/// So the work that sends as the session asks first, and work that keeps
/// what came back asks again before it does. Anything but
/// [SessionConfirmation.confirmed] means abandon this attempt. It is not a
/// sign-out — whatever found the mismatch has already moved the auth state,
/// and the shell switches users from there.
///
/// ## Who asks
///
/// - **The session gate,** below the remote data sources of a web user scope,
///   before each request and again before its answer is handed over (#587).
///   Every screen, installer and sender that resolves a remote data source
///   in the session is behind it, so what is below asks in addition to it,
///   or sends where it does not reach.
/// - **The streamed games search,** which passes no Dio, before a search and
///   before each of its answers and failures (#666).
/// - **The sign-in methods,** which go through the auth repository, over the
///   server's own Dio, which is not gated, before each action and before a
///   list is shown (#587).
/// - **The household, collection and event hydrates,** before each pass. The
///   household's and the event's ask again before they write a page.
/// - **The caller's access read,** before its answer is kept.
/// - **The session's sync sender,** before each delivery.
/// - **The event detail, edit and availability screens,** before each request
///   to the event remote, and most of them again before they use an answer.
/// - **The profile screen,** before its save.
///
/// Feedback asks nothing yet (#1176).
///
/// ## Where it is registered
///
/// In the **server** scope, by web's network composition, and resolved
/// through the user-scope view's fall-through. Native registers none: a
/// native session is its own stored token, which no other process can swap.
/// Callers treat an absent guard as confirmed.
abstract interface class SessionIdentityGuard {
  /// Whether the session is [userId]'s.
  ///
  /// Never throws: a question it cannot answer is
  /// [SessionConfirmation.unanswered].
  Future<SessionConfirmation> confirm(String userId);
}

/// What a [SessionIdentityGuard] found (#432).
///
/// The two refusals are kept apart because the sync sender reports them
/// differently: one is about the session, the other about the network.
enum SessionConfirmation {
  /// The session is the user's.
  confirmed,

  /// The session is not the user's: another user's, or none at all.
  notThisUser,

  /// Whose session it is could not be asked, because the server could not
  /// be reached, say. Sending anyway would risk the write this exists to
  /// stop, so it is a refusal too. Work with a trigger of its own, such as a
  /// hydrate, tries again on the next one, and a screen's request has failed.
  unanswered,
}

/// What a refusal carries as its error when the work that asked
/// [SessionIdentityGuard] could not go on (#432).
///
/// Carried by the sync sender's refusal of a delivery, by a refusal from the
/// gate below the screens that call the server directly (#587), and by the
/// streamed games search's (#666).
final class SessionNotConfirmedException implements Exception {
  const SessionNotConfirmedException(this.answer);

  /// What the guard said instead of confirming.
  final SessionConfirmation answer;

  @override
  String toString() =>
      'SessionNotConfirmedException: the session could not be confirmed as '
      "this scope's user (${answer.name})";
}
