import 'dart:async';

import 'package:auth/src/bloc/auth_bloc_state.dart';
import 'package:auth/src/bloc/auth_event.dart';
import 'package:bloc_concurrency/bloc_concurrency.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/services.dart'
    show ConnectivityService, ConnectivityState;
import 'package:models/dto.dart';
import 'package:observability/observability.dart';

/// Manages authentication state for a single server context.
///
/// Receives an [AuthRepository] scoped to the active server. When the active
/// server changes, the parent widget tree should rebuild with a fresh
/// [AuthBloc] bound to the new server's repository (#37: keyed on the
/// `ActiveServer.serverId` from the `ActiveServerScope` seam).
///
/// ## Phases (#37)
///
/// The startup session check ("restore") uses dedicated states —
/// [AuthSessionCheckInProgress] / [AuthSessionCheckFailed] — so the auth
/// gate can render splash / retry without widget-local memory. Interactive
/// operations (sign-in, register, sign-out) use [AuthLoading] and the
/// sealed [AuthOperationFailure] kinds, which the auth form renders inline.
///
/// ## Rejected vs. indeterminate (#37 review)
///
/// A session check distinguishes two failure modes:
/// - **Rejected** — the server refused the stored session. The repository
///   owns this classification and expresses it by clearing the stored
///   material and returning null: a 401, a 403, or BetterAuth's
///   200-with-null-body all land here. (Note it returns rather than throws
///   — the per-server Dio sets `validateStatus: (_) => true`, so those
///   statuses arrive as responses and never become
///   [AuthInvalidCredentialsException]. The catch for that type below is
///   defensive, covering a transport-level 401/403 only.) The session is
///   genuinely gone → [AuthUnauthenticated] → sign-in form.
/// - **Indeterminate** — the check could not complete (offline, timeout,
///   5xx, or an unexpected fault such as a locked keychain thrown by token
///   retrieval). We don't know, so we never show the form. #98 makes this
///   the interesting branch: if local material is good enough, enter the
///   app on it optimistically instead of blocking on a retry view.
///
/// ## Optimistic offline restore (#98)
///
/// Two paths reach it, and both funnel through
/// [AuthRepository.restoreCachedSession] so the repository — not this bloc
/// — decides eligibility and adopts the session as its own state (which is
/// what makes the current user resolvable by user-scoped repositories, see
/// #128):
///
/// - **Restore budget** (primary): when a locally restorable session
///   exists, the startup check is bounded by [_restoreBudget] instead of
///   the full Dio timeout — this carries the offline cold start, where the
///   connectivity seed is still optimistically `online`, and also covers
///   captive portals and dead-but-routable servers. A late resolution of
///   the bounded check still lands through the repository state stream.
/// - **Offline shortcut** (best-effort): when [ConnectivityService]
///   already reports offline accurately, the round trip is skipped
///   entirely.
/// - **Fallback**: the check was attempted and came back indeterminate.
///
/// A session entered this way is [SessionVerification.unverifiedOffline]
/// until revalidation confirms it. Three triggers dispatch
/// [AuthSessionRevalidationRequested]: a connectivity `offline → online`
/// edge (#98), the periodic retry timer in [onChange] for an unverified
/// state entered while online (#98), and app resume, owned by
/// `AuthLifecycleRevalidationTrigger` in the widget layer (#141) because
/// this bloc must not reach into Flutter bindings.
///
/// ## Concurrency
///
/// All operation handlers use `droppable()`: while one is in flight,
/// further events of the same type are dropped (not queued), so a
/// double-tapped "Try Again" or submit cannot run overlapping
/// getSession/signIn calls whose out-of-order completion would clobber the
/// correct terminal state. Revalidation is droppable for the same reason:
/// a flapping connection emits repeatedly and must not stack checks.
///
/// The three credential grants, sign-in, registration and provider sign-in,
/// also drop each other (#583). Each is its own registration, so
/// `droppable()` alone would let a provider sign-in open the browser while a
/// password sign-in runs, and the first to finish would settle the screen
/// over the other. The screen disables the other controls once the loading
/// state is built, which leaves the frame before it; [_oneGrantAtATime]
/// covers that frame and any caller that isn't the screen. That loading
/// state lasts until the grant settles: the repository reporting no session
/// again does not end it (see [_onRepositoryStateChanged]).
///
/// The two ends of a session, the user's sign-out and a session that failed
/// to start, are one registration (#541), so each drops the other as well as
/// a repeat of itself.
///
/// ## i18n
///
/// This bloc emits no display strings — failures are semantic kinds and
/// the widget layer owns localization (`AuthLocalizations`).
///
/// ## Observability (#100)
///
/// Failure logging is centralised in [onTransition] and [onError] rather
/// than scattered through the handlers. The handlers *catch* their
/// [AuthException]s and *emit* failure states (they do not rethrow), so
/// [onError] alone would see almost nothing; [onTransition] categorises the
/// emitted failure states by the #100 severity buckets — warn for the
/// modelled, recoverable outcomes (invalid credentials, network, local
/// decode, session not granted, a session the device could not store, a
/// session this tab could not start, email taken, registration disabled),
/// error for [AuthFailureServer] and for an [AuthSessionCheckFailed] whose
/// cause is an unexpected non-auth fault. [onError] is the backstop for the
/// genuinely unexpected: a session end's `addError`, the credential handlers'
/// `addError` for a throw they don't model (#726), or any future uncaught
/// throw in a handler. The decision to enter on a cached session is logged by
/// the repository, which owns the reasoning; this bloc does not duplicate it.
class AuthBloc extends Bloc<AuthEvent, AuthBlocState> {
  AuthBloc({
    required this._authRepository,
    this._connectivity,
    this._restoreBudget = const Duration(seconds: 4),
    this._revalidationInterval = const Duration(seconds: 30),
  }) : super(const AuthInitial()) {
    on<AuthSessionCheckRequested>(_onSessionCheck, transformer: droppable());
    on<AuthSessionRevalidationRequested>(
      _onSessionRevalidation,
      transformer: droppable(),
    );
    on<AuthSignInRequested>(
      (event, emit) => _oneGrantAtATime(() => _onSignIn(event, emit)),
      transformer: droppable(),
    );
    on<AuthRegisterRequested>(
      (event, emit) => _oneGrantAtATime(() => _onRegister(event, emit)),
      transformer: droppable(),
    );
    on<AuthProviderSignInRequested>(
      (event, emit) => _oneGrantAtATime(() => _onProviderSignIn(event, emit)),
      transformer: droppable(),
    );
    on<AuthSessionEndEvent>(_onSessionEnd, transformer: droppable());
    on<AuthRepositoryStateChanged>(_onRepositoryStateChanged);
    on<AuthFailureCleared>(_onFailureCleared);

    // Mirror repository-level state changes into the bloc stream: a session
    // read that found the session over, such as the one a data request's 401
    // asks for (#484), and on web what another tab did to the shared cookie:
    // a sign-in or a sign-out (#432), or a revocation that deleted it (#552).
    _authStateSubscription = _authRepository.watchAuthState().listen(
      (repoState) => add(AuthRepositoryStateChanged(repoState)),
    );

    // #98: when connectivity returns, re-check a session we entered on
    // without server confirmation. `watch()` replays the current state to
    // every subscriber, so this may fire immediately — harmless, because
    // the handler no-ops unless the state is an unverified session, and at
    // construction it is [AuthInitial].
    //
    // The other in-process triggers are the periodic timer in [onChange]
    // (for an unverified state entered while ONLINE — server 5xx/timeout)
    // and `AuthLifecycleRevalidationTrigger` (app resume, #141; see that
    // widget for why resume needs its own trigger). All three dispatch the
    // same event into the same droppable handler, so they cannot stack
    // overlapping checks.
    _connectivitySubscription = _connectivity
        ?.watch()
        .where((state) => state == ConnectivityState.online)
        .listen((_) => add(const AuthSessionRevalidationRequested()));
  }

  final AuthRepository _authRepository;

  /// Optional (#98). Absent means no connectivity awareness: no offline
  /// shortcut and no reconnect-triggered revalidation, with the restore
  /// budget and the periodic revalidation retry still intact. Nullable
  /// rather than an "always online" null object, because always-online is
  /// a lie that would both disable the shortcut and fire spurious
  /// revalidations — the same reasoning behind `AppBootstrapCubit`'s
  /// optional feedback service.
  final ConnectivityService? _connectivity;

  /// How long the startup check may hold the splash when a locally
  /// restorable session exists (#98). This — not the connectivity
  /// shortcut — is the primary offline fast path: at cold start
  /// [ConnectivityService.current] still holds its optimistic `online`
  /// seed (the eager platform check is asynchronous), so a shortcut gated
  /// on it can never fire when it matters most. Bounding the attempt also
  /// covers what a connectivity gate structurally cannot: captive portals,
  /// a dead server on a live network, and links slow enough to be
  /// indistinguishable from down. The budget applies ONLY when a cached
  /// session is eligible — with nothing to restore, waiting out the full
  /// attempt is strictly better than failing it early.
  final Duration _restoreBudget;

  /// Retry cadence for revalidating an unverified session (#98). A
  /// connectivity edge alone cannot clear the banner in the case where the
  /// unverified state was entered while ONLINE (server 5xx/timeout):
  /// connectivity never re-emits `online`, so without this the banner is
  /// permanent for the process even after the server recovers. Null
  /// disables the timer (tests). One lightweight GET per interval, running
  /// only while unverified.
  final Duration? _revalidationInterval;

  Timer? _revalidationTimer;

  /// Whether a credential grant is in flight: a sign-in, a registration or a
  /// provider sign-in (#583). See [_oneGrantAtATime].
  bool _grantInFlight = false;

  /// The cause of the session end in flight, if any (#142).
  ///
  /// The repository publishes unauthenticated before `signOut()` resolves
  /// (#280), so the mirror reaches the bloc in the middle of a sign-out. It
  /// takes the cause from here; otherwise it would label the user's own
  /// sign-out a lost session, and the shell would act on that first.
  ///
  /// `endSessionHere()` publishes it before it resolves too (#541). Its cause
  /// is the mirror's default, a lost session, so it is recorded only to keep
  /// both ends on one rule.
  SignOutCause? _inFlightEndCause;

  late final StreamSubscription<AuthState> _authStateSubscription;
  StreamSubscription<ConnectivityState>? _connectivitySubscription;

  /// Diagnostic logger for the auth bloc's failure seams (#100).
  final BgeLogger _log = BgeLogger('bge.auth.bloc');

  /// Runs [grant] unless another credential grant is in flight, in which case
  /// the request is dropped, as `droppable()` drops a repeat of its own type
  /// (see the class docs' Concurrency section). A dropped request emits
  /// nothing.
  Future<void> _oneGrantAtATime(Future<void> Function() grant) async {
    if (_grantInFlight) return;
    _grantInFlight = true;
    try {
      await grant();
    } finally {
      _grantInFlight = false;
    }
  }

  Future<void> _onSessionCheck(
    AuthSessionCheckRequested event,
    Emitter<AuthBlocState> emit,
  ) async {
    emit(const AuthSessionCheckInProgress());

    // Offline shortcut (#98). Conditional on a cached session actually
    // existing, NOT on connectivity alone — with no stored material the
    // repository answers "unauthenticated" straight from storage without a
    // network call, and a first-run offline user needs that answer (the
    // sign-in form), not a retry view with nothing to retry into. This
    // shortcut is best-effort only: at cold start `current` still holds
    // its optimistic `online` seed, so the restore BUDGET below is what
    // actually carries the offline cold start. `unknown` does not take the
    // shortcut — undetermined is not absent.
    if (_connectivity?.current == ConnectivityState.offline) {
      final restored = await _tryRestoreCachedSession();
      if (restored != null) {
        _emitOptimistic(emit, restored);
        return;
      }
    }

    // Probe (pure read, no adoption) for whether a budget applies: only a
    // device holding an eligible cached session gets its startup check
    // bounded — everyone else waits out the full attempt, since for them
    // an early timeout only degrades the answer.
    AuthResponse? probe;
    try {
      probe = await _authRepository.getCachedSession();
    } on Object {
      probe = null;
    }

    try {
      // `.timeout` consumes the original future's late result, so a check
      // that eventually resolves AFTER the budget cannot become an
      // unhandled error — and its outcome still lands correctly: a late
      // success reaches the repository state stream as verified (the
      // mirror upgrades the optimistic session and clears the banner); a
      // late definitive rejection reaches it as unauthenticated (the gate
      // routes to the form, which is right — the session IS gone).
      final session = probe == null
          ? await _authRepository.getSession()
          : await _authRepository.getSession().timeout(_restoreBudget);
      emit(
        session != null
            ? AuthAuthenticated(session: session)
            : _noSessionState(),
      );
    } on TimeoutException catch (e, s) {
      // Budget expended with restorable material in hand: enter on it.
      await _emitRestoreOrFailed(emit, e, s);
    } on AuthInvalidCredentialsException {
      // Rejected, not indeterminate. Defensive: the repository normally
      // expresses rejection by returning null (see the class docs), so
      // this covers a transport-level 401/403 surfacing as an exception.
      // Stated, not defaulted: the cause decides whether the
      // unsent-changes notice survives sign-in (#142).
      // ignore: avoid_redundant_argument_values
      emit(const AuthUnauthenticated(cause: SignOutCause.sessionLost));
    } on AuthException catch (e, s) {
      // Indeterminate (network, timeout, 5xx).
      await _emitRestoreOrFailed(emit, e, s);
    } on Object catch (e, s) {
      // Unexpected non-auth fault — e.g. a PlatformException from a locked
      // keychain during token retrieval. Still indeterminate (we couldn't
      // verify), so try the cached session and otherwise surface the
      // retryable view rather than stranding the gate on an endless
      // splash. The stack rides along for the error log.
      await _emitRestoreOrFailed(emit, e, s);
    }
  }

  /// What a startup check that found no session lands on (#583), and the
  /// failed-check screen once a later read finds none (#552).
  ///
  /// On web a provider sign-in finishes on a fresh page load, so a refusal
  /// arrives here as a pending return rather than from the handler.
  AuthBlocState _noSessionState() {
    final failure = _authRepository.takeProviderSignInReturn();
    return failure == null
        // Stated, not defaulted: the cause decides whether the
        // unsent-changes notice survives sign-in (#142).
        // ignore: avoid_redundant_argument_values
        ? const AuthUnauthenticated(cause: SignOutCause.sessionLost)
        : AuthFailureProviderSignIn(failure.reason, cause: failure);
  }

  /// #98: re-check a session entered without server confirmation.
  ///
  /// Deliberately emits no progress state. The user is already inside the
  /// app; yanking them back to a splash to re-check a session they are
  /// actively using would be a worse experience than the stale banner this
  /// is trying to clear. It also means [_onRepositoryStateChanged]'s
  /// in-flight guard does not apply here — which is correct, since a
  /// repository transition to unauthenticated during revalidation is
  /// exactly the outcome that should reach the gate.
  Future<void> _onSessionRevalidation(
    AuthSessionRevalidationRequested event,
    Emitter<AuthBlocState> emit,
  ) async {
    final current = state;
    if (current is! AuthAuthenticated || !current.isUnverifiedOffline) return;

    try {
      final session = await _authRepository.getSession();
      // The answer is about the session this check started from. If the
      // state has moved since, that move is newer and owns what follows.
      // Most often it's a sign-out, whose own null this would otherwise
      // report as a lost session (#142).
      if (!identical(state, current)) return;
      emit(
        session != null
            ? AuthAuthenticated(session: session)
            // Stated, not defaulted: the cause decides whether the
            // unsent-changes notice survives sign-in (#142).
            // ignore: avoid_redundant_argument_values
            : const AuthUnauthenticated(cause: SignOutCause.sessionLost),
      );
    } on AuthInvalidCredentialsException {
      if (!identical(state, current)) return;
      // Stated, not defaulted: the cause decides whether the
      // unsent-changes notice survives sign-in (#142).
      // ignore: avoid_redundant_argument_values
      emit(const AuthUnauthenticated(cause: SignOutCause.sessionLost));
    } on AuthException {
      // Still unreachable. Keep the optimistic session and its banner: the
      // user is working offline and nothing about their situation changed.
      // No emit, so no spurious transition.
    } on Object catch (error, stackTrace) {
      // Unexpected fault while revalidating. Report it, but do not evict a
      // session that is working locally on the strength of a bug.
      addError(error, stackTrace);
    }
  }

  Future<void> _onSignIn(
    AuthSignInRequested event,
    Emitter<AuthBlocState> emit,
  ) async {
    emit(const AuthLoading());
    final AuthResponse session;
    try {
      session = await _authRepository.signIn(
        email: event.email,
        password: event.password,
      );
    } on AuthException catch (e) {
      // A failure lands only if no session arrived while the request was in
      // flight. On web another tab's sign-in reaches this bloc through the
      // repository, and this form's refusal settling after it would throw
      // that live session back to the sign-in screen. Only a live session is
      // protected, as in `_onSessionEnd` (#280).
      if (state is AuthAuthenticated) return;
      switch (e) {
        case AuthInvalidCredentialsException():
          emit(const AuthFailureInvalidCredentials());
        case AuthEmailNotVerifiedException():
          emit(const AuthFailureEmailNotVerified());
        case AuthTwoFactorRequiredException():
          // The password was right and the account has two-factor turned
          // on (#704). Its own kind, not AuthFailureServer; the second step
          // is #1121. Register leaves it to the server arm: sign-up never
          // gets this answer.
          emit(const AuthFailureTwoFactorRequired());
        case _:
          _emitCredentialFailure(e, emit);
      }
      return;
    } on Object catch (error, stackTrace) {
      _landUnmodelledThrow(error, stackTrace, emit, const AuthFailureServer());
      return;
    }
    emit(AuthAuthenticated(session: session));
  }

  Future<void> _onRegister(
    AuthRegisterRequested event,
    Emitter<AuthBlocState> emit,
  ) async {
    emit(const AuthLoading());
    final AuthResponse session;
    try {
      session = await _authRepository.signUp(
        email: event.email,
        password: event.password,
        username: event.username,
        firstName: event.firstName,
        lastName: event.lastName,
      );
    } on AuthException catch (e) {
      // See _onSignIn: a session that arrived meanwhile is kept.
      if (state is AuthAuthenticated) return;
      switch (e) {
        case AuthRegistrationDisabledException():
          emit(const AuthFailureRegistrationDisabled());
        case AuthEmailAlreadyExistsException():
          emit(const AuthFailureEmailAlreadyExists());
        case _:
          _emitCredentialFailure(e, emit);
      }
      return;
    } on Object catch (error, stackTrace) {
      _landUnmodelledThrow(error, stackTrace, emit, const AuthFailureServer());
      return;
    }
    emit(AuthAuthenticated(session: session));
  }

  /// The backstop for a credential handler: nothing raw may leave one
  /// (#181). A throw no arm models, like the storage fault #726 found, left
  /// the form on [AuthLoading] for good.
  ///
  /// The throw is always reported first, so nothing raw is lost, even when a
  /// session that arrived meanwhile is kept. Only then does [failure] land,
  /// without the throw as its cause: [onError] has logged it, and
  /// [onTransition] logging it again would count one fault twice.
  void _landUnmodelledThrow(
    Object error,
    StackTrace stackTrace,
    Emitter<AuthBlocState> emit,
    AuthOperationFailure failure,
  ) {
    addError(error, stackTrace);
    if (state is AuthAuthenticated) return;
    emit(failure);
  }

  /// Emits the state for a sign-in or register failure the two handlers
  /// share (#880).
  ///
  /// Each handler's switch words its own two failures first and hands
  /// everything else here, so a failure one handler words never reaches
  /// these arms: the other handler's two fall through to
  /// [AuthFailureServer] as before.
  ///
  /// It emits rather than returning a state because the superseded arm
  /// hands off to [_mirrorUnauthenticated], which decides for itself
  /// whether to emit at all.
  void _emitCredentialFailure(AuthException e, Emitter<AuthBlocState> emit) {
    switch (e) {
      case AuthSupersededException():
        // A sign-out overtook the grant (#146): the system is already
        // unauthenticated and storage already reflects it. Not a failure
        // the user needs to hear about. The repository published that
        // sign-out, so this lands the way the mirror does, usually by
        // adding nothing.
        _mirrorUnauthenticated(emit);
      case AuthSessionNotGrantedException():
        emit(const AuthFailureSessionNotGranted());
      case AuthDeviceStorageException():
        // The server signed the user in and this device could not keep the
        // session, so the repository ended it (#726). The device's fault,
        // not the server's, so not AuthFailureServer.
        emit(const AuthFailureDeviceStorage());
      case final AuthLocalDecodeException decode:
        emit(AuthFailureLocalDecode(decode));
      case AuthNetworkException():
        emit(const AuthFailureNetwork());
      case AuthRateLimitedException(:final retryAfter):
        emit(AuthFailureRateLimited(retryAfter));
      case _:
        emit(AuthFailureServer(e));
    }
  }

  Future<void> _onProviderSignIn(
    AuthProviderSignInRequested event,
    Emitter<AuthBlocState> emit,
  ) async {
    emit(AuthLoading(providerId: event.strategy.providerId));

    // An attempt that ends without a session of its own lands only if no
    // session arrived while it was pending. On web another tab's sign-in
    // reaches this bloc through the repository during the start request, or
    // during the grace after a page that did not leave, and a cancel or a
    // failure settling after it would throw that live session back to the
    // sign-in screen. Only a live session is protected, as in
    // `_onSessionEnd` (#280): an attempt that fails after another tab's
    // sign-out still says why.
    final ProviderSignInOutcome outcome;
    try {
      outcome = await _authRepository.signInWithProvider(event.strategy);
    } on AuthException catch (e) {
      if (state is AuthAuthenticated) return;
      switch (e) {
        case AuthSupersededException():
          // See _onSignIn: the sign-out already won; return quietly.
          _mirrorUnauthenticated(emit);
        case AuthProviderSignInException(:final reason):
          emit(AuthFailureProviderSignIn(reason, cause: e));
        case AuthRateLimitedException(:final retryAfter):
          emit(
            AuthFailureProviderSignIn(
              ProviderSignInFailureReason.rateLimited,
              retryAfter: retryAfter,
            ),
          );
        case AuthNetworkException():
          emit(
            const AuthFailureProviderSignIn(
              ProviderSignInFailureReason.network,
            ),
          );
        case AuthDeviceStorageException():
          // See _emitCredentialFailure (#726).
          emit(
            AuthFailureProviderSignIn(
              ProviderSignInFailureReason.deviceStorage,
              cause: e,
            ),
          );
        case _:
          emit(
            AuthFailureProviderSignIn(
              ProviderSignInFailureReason.generic,
              cause: e,
            ),
          );
      }
      return;
    } on Object catch (error, stackTrace) {
      // The provider section words it, as it does every provider failure, so
      // the generic reason rather than AuthFailureServer.
      _landUnmodelledThrow(
        error,
        stackTrace,
        emit,
        AuthFailureProviderSignIn(
          ProviderSignInFailureReason.generic,
          cause: error,
        ),
      );
      return;
    }

    switch (outcome) {
      case ProviderSignInCompleted(:final session):
        emit(AuthAuthenticated(session: session));
      case ProviderSignInCancelled():
        if (state is AuthAuthenticated) return;
        // Closing the browser, or stopping a web page from leaving for the
        // provider, is a cancel, not a failure: no banner. A web page that
        // does leave never gets here; its sign-in finishes on the next load.
        emit(const AuthUnauthenticated());
    }
  }

  /// Whether provider sign-in can run here (#583). The screen's only way to
  /// read it.
  ProviderSignInAvailability get providerSignInAvailability =>
      _authRepository.providerSignInAvailability;

  Future<void> _onSessionEnd(
    AuthSessionEndEvent event,
    Emitter<AuthBlocState> emit,
  ) async {
    emit(const AuthLoading());
    _inFlightEndCause = event.cause;
    var endedHereOnly = false;
    try {
      switch (event) {
        case AuthSignOutRequested():
          await _authRepository.signOut();
        case AuthSessionStartFailed():
          final scope = await _authRepository.endSessionHere();
          endedHereOnly = scope == SessionEndScope.here;
      }
    } on Object catch (error, stackTrace) {
      // Sign-out is intent-to-leave: it must ALWAYS reach
      // AuthUnauthenticated so the gate flips, regardless of what failed.
      // (This deliberately differs from the sign-in/register handlers,
      // where a failure keeps the user on the form to retry — sign-out has
      // nowhere better to land.) A session that can't start has nowhere
      // better either. The repository already guarantees its in-memory
      // state is unauthenticated before any throw
      // (AuthSignOutPersistenceException), so the mirror cannot resurrect
      // the session. Any error — typed or not — is surfaced via addError
      // for the crash channel, then we flip.
      addError(error, stackTrace);
    } finally {
      _inFlightEndCause = null;
    }

    // Conditional, not unconditional (#280). `_onSignIn` and this handler
    // are separate `droppable()` registrations, so they interleave: both
    // repositories publish unauthenticated BEFORE signOut() resolves, which
    // flips the gate to the sign-in form while the revocation is still in
    // flight — on web, for that POST's full duration (up to the 10s
    // receiveTimeout). A sign-in the server accepted inside that window
    // must not be undone by a sign-out that has already been superseded by
    // the user's newer intent.
    //
    // Only a live session is protected. Every other state — a loading
    // state, a sign-in failure, an already-unauthenticated mirror emission
    // — still flips, because sign-out is intent-to-leave and has nowhere
    // better to land.
    if (state is AuthAuthenticated) return;

    emit(AuthUnauthenticated(cause: event.cause));
    // Over the unauthenticated above rather than in its place: that is what
    // the shell ends the session on, and what carries the cause its
    // unsent-changes notice follows (#142). A mirror arriving later leaves
    // the reason standing (see [_mirrorUnauthenticated]).
    if (endedHereOnly) emit(const AuthFailureSessionNotStarted());
  }

  /// Drops a spent failure back to unauthenticated so its banner stops
  /// rendering. Guarded: only a failure is retired, so a stray event cannot
  /// knock a live session out.
  ///
  /// [AuthUnauthenticated] and not [AuthInitial]: initial routes the gate to
  /// the splash, which would throw the user off the form they are still
  /// filling in. Unauthenticated is also simply true — a failed sign-in
  /// leaves no session — and routes back to the same screen.
  ///
  /// Worth knowing: the shell's session-scope listener wakes on any
  /// transition into [AuthUnauthenticated], so it also sees this one.
  /// Deactivating a scope that was never activated is a no-op, and this
  /// event cannot fire from an authenticated state, so the effect is inert.
  /// The predicate stays that wide on purpose (#208): narrowing it to
  /// transitions out of [AuthAuthenticated] would miss every ordinary
  /// sign-out, which reaches [AuthUnauthenticated] through [AuthLoading].
  void _onFailureCleared(
    AuthFailureCleared event,
    Emitter<AuthBlocState> emit,
  ) {
    // The default cause: no session ended here, and the user didn't sign out
    // (#142).
    if (state is AuthOperationFailure) emit(const AuthUnauthenticated());
  }

  void _onRepositoryStateChanged(
    AuthRepositoryStateChanged event,
    Emitter<AuthBlocState> emit,
  ) {
    // Never override an in-flight startup check: its own handler owns the
    // terminal emit, and a stray repo Unauthenticated (e.g. the 401-clear
    // from that very getSession, or on web another tab's sign-out, #432)
    // must not flip the gate into the sign-in form mid-check — defeating
    // the indeterminate-never-shows-the-form invariant (#37 review).
    if (state is AuthSessionCheckInProgress) return;

    switch (event.repoState) {
      // Compared by VALUE, not by type (#98). A type check —
      // `if (state is! AuthAuthenticated)` — was correct while this state
      // carried only a session, but now that it also carries a
      // verification it would swallow the one transition the widened
      // equality exists to expose: unverifiedOffline → verified on the
      // same session is still an AuthAuthenticated, so a type check
      // declares there is nothing to do and the banner never clears.
      // `emit` itself skips a state equal to the current one, so this is
      // safe to hand the same value repeatedly.
      case AuthStateAuthenticated(:final session, :final verification):
        emit(AuthAuthenticated(session: session, verification: verification));
      // A credential grant's loading state is the grant's to end (#583). On
      // web the page regaining focus re-reads the session, and a read that
      // finds none publishes unauthenticated again though nothing changed.
      // Following it would show the sign-in buttons as live while
      // [_oneGrantAtATime] drops every press until the grant settles. A
      // sign-out landing meanwhile reaches the grant itself, which then
      // settles the screen: a password grant as [AuthSupersededException], a
      // provider attempt whose page stayed as its cancel. A session that
      // lands is still followed, above.
      case AuthStateUnauthenticated()
          when _grantInFlight && state is AuthLoading:
        break;
      // The answer a failed startup check never got: on web the session is
      // read again when the page regains focus, or another tab signs in or
      // clears the cookie (#552). It lands where the check would have.
      case AuthStateUnauthenticated() when state is AuthSessionCheckFailed:
        emit(_noSessionState());
      // By TYPE, unlike the authenticated case; see [_mirrorUnauthenticated].
      case AuthStateUnauthenticated():
        _mirrorUnauthenticated(emit);
      case AuthStateUnknown():
        break;
    }
  }

  /// Follows the repository to unauthenticated, from the mirror or from a
  /// sign-in a sign-out overtook (#146).
  ///
  /// Checked by TYPE: if the bloc is already unauthenticated, a state
  /// differing only in cause is not a new fact, and emitting it would
  /// relabel the one the shell has acted on (#142). The same goes for a
  /// failure state ([AuthOperationFailure]): it already means "signed out,
  /// with a reason", so the repository saying no one is signed in adds
  /// nothing, and emitting over it would erase the reason (#1033). The web
  /// repository says it on every session re-read while signed out, so a
  /// startup provider-return failure, or a password failure after a tab
  /// switch, would otherwise lose its banner. A sign-out flips a failure
  /// state itself, in `_onSessionEnd`, not through here.
  ///
  /// Otherwise the cause is that of the bloc's own session end in flight.
  /// Failing that, the user didn't ask here: the server ended the session (a
  /// session read that found it over, or the sync drain's 401 check),
  /// another tab signed out on web (#432), or the repository signed out
  /// without this bloc.
  void _mirrorUnauthenticated(Emitter<AuthBlocState> emit) {
    if (state is AuthUnauthenticated || state is AuthOperationFailure) return;
    emit(
      AuthUnauthenticated(
        cause: _inFlightEndCause ?? SignOutCause.sessionLost,
      ),
    );
  }

  /// Emits the restored session with the verification the REPOSITORY
  /// reports, not an assumed `unverifiedOffline` (#98 review). The
  /// repository's `restoreCachedSession` deliberately does not downgrade a
  /// session it already holds as verified (a same-server bloc rebuild hits
  /// this), so unconditionally labelling the result unverified put bloc
  /// and repository in disagreement — banner showing for a verified
  /// session, and nothing to correct it because the repository, being
  /// verified all along, never re-emits.
  void _emitOptimistic(Emitter<AuthBlocState> emit, AuthResponse session) {
    final verification = switch (_authRepository.currentAuthState) {
      AuthStateAuthenticated(:final verification) => verification,
      _ => SessionVerification.unverifiedOffline,
    };
    emit(AuthAuthenticated(session: session, verification: verification));
  }

  /// Emits an optimistic session if one is available, else the retryable
  /// failure carrying the ORIGINAL cause — not whatever the restore
  /// attempt did. The user's problem is whatever kept the check from
  /// completing; a keychain hiccup during the fallback would be a misleading
  /// substitute, and would pick the wrong kind for the view.
  Future<void> _emitRestoreOrFailed(
    Emitter<AuthBlocState> emit,
    Object cause,
    StackTrace stackTrace,
  ) async {
    final restored = await _tryRestoreCachedSession();
    if (restored != null) {
      _emitOptimistic(emit, restored);
      return;
    }
    emit(
      AuthSessionCheckFailed(
        kind: _sessionCheckFailureKind(cause),
        cause: cause,
        stackTrace: stackTrace,
      ),
    );
  }

  /// What the retry view tells the user, from what kept the check from
  /// completing (#396). Only a check nothing answered points at the
  /// connection. Unlike the form, an [AuthException] this doesn't name is
  /// [SessionCheckFailureKind.unexpected], not a server fault: the server
  /// faults a session check can meet are all [AuthServerException].
  static SessionCheckFailureKind _sessionCheckFailureKind(Object cause) =>
      switch (cause) {
        AuthNetworkException() ||
        TimeoutException() => SessionCheckFailureKind.unreachable,
        AuthServerException() => SessionCheckFailureKind.serverFault,
        _ => SessionCheckFailureKind.unexpected,
      };

  /// Never throws. An optimistic restore is an enhancement over the retry
  /// view, so a fault here must degrade to "no cached session" rather than
  /// replacing a diagnosable network failure with a storage one.
  Future<AuthResponse?> _tryRestoreCachedSession() async {
    try {
      return await _authRepository.restoreCachedSession();
    } on Object catch (error) {
      _log.warn(
        'Cached session restore failed; falling back to the retry view',
        context: {'cause': error.runtimeType.toString()},
      );
      return null;
    }
  }

  /// Keeps the periodic revalidation timer (#98) alive exactly while the
  /// state is an unverified session, from wherever that state was entered
  /// — the offline shortcut, the budget expiry, or the indeterminate
  /// fallback (which can happen while ONLINE, where no connectivity edge
  /// will ever fire). Cancelled the moment the state is anything else, so
  /// the retry GET runs only while there is something to retry for.
  @override
  void onChange(Change<AuthBlocState> change) {
    super.onChange(change);
    final interval = _revalidationInterval;
    if (interval == null) return;
    final next = change.nextState;
    final unverified = next is AuthAuthenticated && next.isUnverifiedOffline;
    if (unverified) {
      _revalidationTimer ??= Timer.periodic(
        interval,
        (_) => add(const AuthSessionRevalidationRequested()),
      );
    } else {
      _revalidationTimer?.cancel();
      _revalidationTimer = null;
    }
  }

  /// Centralised failure logging (#100). Runs on every state change; only
  /// failure states are logged, categorised by the #100 severity buckets.
  /// Success and progress states are intentionally silent here (per-request
  /// activity, when wanted, is the network interceptor's debug trail).
  @override
  void onTransition(Transition<AuthEvent, AuthBlocState> transition) {
    super.onTransition(transition);
    final next = transition.nextState;
    final event = transition.event.runtimeType.toString();
    switch (next) {
      // Recoverable, expected outcomes → warn.
      case AuthFailureInvalidCredentials():
      case AuthFailureEmailAlreadyExists():
      case AuthFailureRegistrationDisabled():
      case AuthFailureNetwork():
      case AuthFailureSessionNotGranted():
      case AuthFailureDeviceStorage():
      case AuthFailureTwoFactorRequired():
      case AuthFailureEmailNotVerified():
      case AuthFailureRateLimited():
      case AuthFailureSessionNotStarted():
        _log.warn(
          'Auth operation failed',
          context: {'event': event, 'failure': next.runtimeType.toString()},
        );
      // The cause can hold the returned address, so only the reason (and the
      // wire code) are logged, never the exception itself (#583).
      case AuthFailureProviderSignIn(:final reason, :final cause):
        _log.warn(
          'Provider sign-in failed',
          context: {
            'event': event,
            'failure': 'AuthFailureProviderSignIn',
            'reason': reason.name,
            if (cause is AuthProviderSignInException && cause.code != null)
              'code': cause.code,
          },
        );
      // Recoverable too, but nothing else records it: keep the cause.
      case AuthFailureLocalDecode(:final cause):
        _log.warn(
          'Auth operation failed',
          error: cause,
          context: {'event': event, 'failure': 'AuthFailureLocalDecode'},
        );
      // A raw throw the credential backstop landed: it went through
      // addError, so onError has logged it at error already (#726).
      case AuthFailureServer(cause: null):
        break;
      // Anything unanticipated (unexpected status, malformed body, …) → error.
      case AuthFailureServer(:final cause):
        _log.error(
          'Auth operation failed unexpectedly',
          error: cause,
          context: {'event': event, 'failure': 'AuthFailureServer'},
        );
      // Indeterminate restore with no cached session to fall back on:
      // severity keys off the CAUSE, not the state — a modelled
      // AuthException (network/timeout/5xx) is expected (warn); a non-auth
      // fault (e.g. locked keychain) is a system problem (error).
      case AuthSessionCheckFailed(:final cause, :final stackTrace):
        if (cause is AuthException) {
          _log.warn(
            'Session check could not complete',
            context: {'event': event, 'cause': cause.runtimeType.toString()},
          );
        } else {
          _log.error(
            'Session check failed with an unexpected fault',
            error: cause,
            stackTrace: stackTrace,
            context: {'event': event},
          );
        }
      case _:
        break;
    }
  }

  /// Backstop for the genuinely unexpected (#100): a session end's `addError`,
  /// revalidation's non-auth faults, a credential handler's throw it does not
  /// model (#726), or any uncaught throw in a handler that is not modelled as
  /// a failure state. Modelled failures are logged in [onTransition]; this
  /// catches what would otherwise vanish into the error sink.
  @override
  void onError(Object error, StackTrace stackTrace) {
    _log.error(
      'Uncaught error in AuthBloc',
      error: error,
      stackTrace: stackTrace,
    );
    super.onError(error, stackTrace);
  }

  @override
  Future<void> close() async {
    _revalidationTimer?.cancel();
    await _authStateSubscription.cancel();
    await _connectivitySubscription?.cancel();
    return super.close();
  }
}
