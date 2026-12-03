import 'package:dio/dio.dart';
import 'package:interfaces/orchestration.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart' show BgeLogger;

import 'package:web_network/src/network/register_session_remotes.dart';
import 'package:web_network/src/network/session_gate_interceptors.dart';

/// Gives a web user session its own remote data sources, which send only
/// while the session cookie is still that user's (#587).
///
/// Most screens that call the server directly ask nobody whose session it
/// is. Once a sign-in in another tab has moved the cookie (#432), a request
/// of theirs would act as the other user, and its answer would be handled as
/// this one's.
///
/// So, where the server scope has a [SessionIdentityGuard] and a [Dio], this
/// registers the remote data sources again in the user scope
/// (`registerSessionRemotes`, the one function the server scope registers
/// them through), over a copy of the server's Dio with the session gate
/// around it: [SessionRequestGate] first and [SessionAnswerGate] last, both
/// bound to this scope's user. A container resolves the user scope first, so
/// every route and every later installer gets the session's own without
/// asking for it, and the server's stay registered beneath them.
///
/// It runs ahead of every installer that resolves a remote data source. One
/// that ran earlier would keep the server's, which sends nothing.
///
/// ## The copy
///
/// `Dio.clone` gives the copy an interceptor list of its own, holding the
/// server Dio's interceptors, so the gate is added to the copy alone and the
/// server's Dio stays ungated for what must not pass it. The guard reads the
/// session through the auth repository, over the server's Dio: behind the
/// gate, that read would wait on itself. The feedback transport keeps the
/// server's Dio too (#1176).
///
/// The interceptors themselves are shared, so a request through the copy is
/// still logged, still reports a 401 to the session rejection signal (#484)
/// and still feeds the server's clock. So are the options, which nothing
/// here changes, and the adapter. Sharing the adapter is why the copy is
/// never closed: closing it would close the adapter under the server's Dio.
/// Nothing owns the copy but the data sources built on it. It is not closed
/// with the server scope either, so a data source still held after that
/// scope has gone could go on sending through it. Web's server scope lasts
/// as long as the app, so none is.
///
/// ## After the session
///
/// Closing the user scope drops these registrations, and the container
/// resolves the server's again. A screen that still holds one of these keeps
/// a data source bound to the user who has left: the guard is asked for that
/// user, whoever has signed in since, so it refuses while the session is
/// anyone else's, or nobody's. A page opened meanwhile, with no user scope
/// live, gets the server's and keeps it until it is left. Those send nothing
/// ([NoSessionGate]), so it fails to load rather than send as whoever the
/// cookie belongs to.
///
/// ## Without a guard
///
/// Native composes none: its session is its own stored token, which no other
/// process can swap. Nor does a web composition without the browser's
/// session bindings, as in a VM suite. This then registers nothing, and
/// everything reads through the server's remote data sources as before.
///
/// A guard with no Dio is a wiring fault, since one function registers both,
/// and is logged as an error. This registers nothing then either.
///
/// It never throws and never waits, as a user-scope installer must not: a
/// throw would end the sign-in.
class SessionRemotesInstaller implements UserScopeInstaller {
  const SessionRemotesInstaller();

  static final BgeLogger _log = BgeLogger('bge.web.network.session_remotes');

  @override
  Future<void> install(
    DependencyContainer container,
    ScopedServer server,
    String userId,
  ) async {
    if (!container.isRegistered<SessionIdentityGuard>()) {
      _log.debug(
        'No session guard on this server; the session reads through the '
        "server's remote data sources",
        context: {'serverId': server.serverId},
      );
      return;
    }
    if (!container.isRegistered<Dio>()) {
      _log.error(
        'A session guard but no Dio on this server; the session has no '
        'remote data sources that ask whose session it is',
        context: {'serverId': server.serverId},
      );
      return;
    }

    final guard = container.get<SessionIdentityGuard>();
    final gated = container.get<Dio>().clone();
    gated.interceptors
      ..insert(0, SessionRequestGate(guard: guard, userId: userId))
      ..add(SessionAnswerGate(guard: guard, userId: userId));
    registerSessionRemotes(container, gated);
  }
}
