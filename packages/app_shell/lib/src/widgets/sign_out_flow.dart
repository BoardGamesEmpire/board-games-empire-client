import 'dart:async';

import 'package:app_shell/src/router/app_router.dart' show AppRoutes;
import 'package:auth/auth.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:observability/observability.dart';
import 'package:sync_queue/sync_queue.dart';

final BgeLogger _log = BgeLogger('bge.shell.sign_out');

/// The newest flow on each [AuthBloc], so a second tap while it counts or asks
/// starts no other. One whose session has ended holds nothing up, though its
/// count may still be running.
final Expando<_TappedSession> _running = Expando('signOutFromMenu');

/// The menu's Sign out (#459): signs out, asking first when this session has
/// changes that haven't reached the server.
///
/// The changes are counted once, in [queue] and [collection], this device's
/// own database, so it works offline. A null [queue], a failed count and a
/// count of none all sign out unasked. So does any other failure before the
/// user has answered: signing out loses nothing, so it must not keep someone
/// signed in. [canReview] says whether the stuck changes have a screen to
/// open. The three are asked at the tap, inside the flow, since a container
/// whose server has gone throws at any of them.
///
/// The question goes on the root navigator, taken at the tap, so it is asked
/// though [context] has gone: the shell is built afresh when its server is
/// renamed, and a deep link can leave it.
///
/// All of it belongs to the session signed in to [server] at the tap. Once
/// that session ends, or [scope] says another server is active, or none, an
/// open question goes and nothing more is done, so a late Sign out reaches
/// neither another session nor a closed bloc.
///
/// Never throws: the menu doesn't wait for it, and an escaped error shows
/// the crash prompt.
Future<void> signOutFromMenu(
  BuildContext context, {
  required ValueGetter<SyncQueueRepository?> queue,
  required ValueGetter<GameCollectionRepository?> collection,
  required ValueGetter<bool> canReview,
  required ActiveServer server,
  required ActiveServerScope? scope,
}) async {
  try {
    final bloc = context.read<AuthBloc>();
    final state = bloc.state;
    if (state is! AuthAuthenticated) {
      // No session to count for.
      bloc.add(const AuthSignOutRequested());
      return;
    }
    if (_running[bloc]?.isLive ?? false) return;

    final navigator = Navigator.of(context, rootNavigator: true);
    final router = GoRouter.of(context);
    final session = _TappedSession(
      bloc,
      userId: state.session.user.id,
      serverId: server.serverId,
      scope: scope,
    );
    _running[bloc] = session;
    try {
      final choice = await _choose(
        navigator,
        session,
        queue: queue,
        collection: collection,
        canReview: canReview,
      );
      // Asked again: a tap just before the session ends, in the same turn,
      // still answers with what was tapped.
      if (!session.isLive) return;
      switch (choice) {
        case SignOutChoice.cancel:
          break;
        case SignOutChoice.review:
          // Already the page on top, as for a menu entry (#414). The top
          // location is the router's own, which follows a push.
          if (router.state.uri.path == AppRoutes.stuckChanges) return;
          unawaited(router.push<void>(AppRoutes.stuckChanges));
        case SignOutChoice.signOut:
          bloc.add(const AuthSignOutRequested());
      }
    } finally {
      if (identical(_running[bloc], session)) _running[bloc] = null;
      session.stopWatching();
    }
  } on Object catch (error, stackTrace) {
    _log.error(
      'Signing out from the menu failed',
      error: error,
      stackTrace: stackTrace,
    );
  }
}

/// What the user chose, or [SignOutChoice.signOut] when there is nothing to
/// ask about or asking failed. [SignOutChoice.cancel] once [session] ends.
Future<SignOutChoice> _choose(
  NavigatorState navigator,
  _TappedSession session, {
  required ValueGetter<SyncQueueRepository?> queue,
  required ValueGetter<GameCollectionRepository?> collection,
  required ValueGetter<bool> canReview,
}) async {
  try {
    final changes = queue();
    if (changes == null) return SignOutChoice.signOut;
    final review = canReview();
    final unsent = await readUnsentChanges(changes, collection: collection());
    if (!session.isLive) return SignOutChoice.cancel;
    if (unsent == null || (unsent.waiting == 0 && unsent.stuck == 0)) {
      return SignOutChoice.signOut;
    }
    // The app's own navigator: it goes only with the app.
    if (!navigator.mounted) return SignOutChoice.cancel;
    return await showSignOutUnsentDialog(
      navigator.context,
      unsent: unsent,
      canReview: review,
      sessionEnded: session.ended,
    );
  } on Object catch (error, stackTrace) {
    _log.error(
      'Asking about unsent changes failed; signing out unasked',
      error: error,
      stackTrace: stackTrace,
    );
    return SignOutChoice.signOut;
  }
}

/// The session a Sign out was tapped in, watched for its end.
///
/// The bloc alone doesn't say. A server switch unmounts its provider, but the
/// bloc's close waits on its subscriptions, and until that is done it goes on
/// reporting the departed server's session, open and signed in (#176). So the
/// active server is watched too, and asked for directly, since its stream
/// reports a switch a turn late.
class _TappedSession {
  _TappedSession(
    this.bloc, {
    required this.userId,
    required this.serverId,
    required this.scope,
  }) {
    _states = bloc.stream.listen((state) {
      if (!_isOurs(state)) _end();
    }, onDone: _end);
    _servers = _watchServers();
  }

  final AuthBloc bloc;
  final String userId;
  final String serverId;

  /// Null only where bootstrap published none, and no server can be switched.
  final ActiveServerScope? scope;

  late final StreamSubscription<AuthBlocState> _states;
  late final StreamSubscription<ActiveServer?>? _servers;
  final Completer<void> _ended = Completer<void>();

  /// Completes, without an error, once the session has ended.
  Future<void> get ended => _ended.future;

  /// Whether the session is still the one signed in, on the server that is
  /// still active.
  bool get isLive {
    final scope = this.scope;
    return !_ended.isCompleted &&
        !bloc.isClosed &&
        _isOurs(bloc.state) &&
        (scope == null || scope.active?.serverId == serverId);
  }

  /// A verification that changed leaves it the same session.
  bool _isOurs(AuthBlocState state) =>
      state is AuthAuthenticated && state.session.user.id == userId;

  /// Null with no scope, or with one that can't be watched, where [isLive]
  /// still asks it directly. Neither keeps anyone signed in.
  StreamSubscription<ActiveServer?>? _watchServers() {
    try {
      return scope?.watchActive().listen(
        (active) {
          if (active?.serverId != serverId) _end();
        },
        // The shell's own watch logs it. It ends no session.
        onError: (Object _, StackTrace _) {},
      );
    } on Object catch (error, stackTrace) {
      _log.error(
        'Watching the active server failed; signing out without it',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  void _end() {
    if (!_ended.isCompleted) _ended.complete();
  }

  void stopWatching() {
    _states.cancel().ignore();
    _servers?.cancel().ignore();
  }
}
