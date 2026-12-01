import 'dart:async';

import 'package:di/di.dart' show replayThenForward;
import 'package:dio/dio.dart';
// Shared rather than copied, so dio's 50 KB isolate threshold, the probe's
// 4 KiB bound, the session-read rules, the wire-error mapping and the
// email/password requests each live in one place (#352, #278, #877).
import 'package:dio_network/dio_network.dart'
    show
        SessionReadCheckpoint,
        SessionReadFound,
        SessionReadNoSession,
        SessionReadStatus,
        SessionReadSuperseded,
        assertAuthSuccess,
        authRejectionCode,
        decodeAuthBody,
        decodeJsonBody,
        isAuthSuccessStatus,
        linkProviderPath,
        listSignInMethodsPath,
        mapAuthDioException,
        postSignIn,
        postSignUp,
        rateLimitedFrom,
        readSessionResponse,
        readSessionStatus,
        readSignInMethods,
        requireEmailPasswordStrategy,
        sendSignInMethodsRequest,
        signInMethodsRefusal,
        unlinkSignInMethodPath;
import 'package:http_status/http_status.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';
import 'package:models/dto.dart';
import 'package:observability/observability.dart';
import 'package:web_network/src/auth/provider_sign_in_bindings.dart';
import 'package:web_network/src/auth/session_channel.dart';

/// Web implementation of [AuthRepository].
///
/// Relies entirely on httpOnly session cookies managed by the browser.
/// The client never reads or stores the token — Dio's `withCredentials`
/// flag (configured on the injected [Dio] by `WebDioFactory`) ensures cookies
/// are sent automatically on every cross-origin request.
///
/// Differences from the mobile/desktop `AuthRepositoryImpl`:
/// - No `TokenStorageService` — the browser keychain is the cookie jar
/// - No Authorization header interceptor
/// - [getCachedSession] serves the in-memory session only: httpOnly cookies
///   are opaque to Dart, so there is no *persisted* material to read (#284).
/// - Single server only — no orchestrator or context switching
///
/// The [Dio] instance is built and owned by the per-server `WebDioFactory` and
/// injected here. This repository does not close it: it is a shared per-server
/// resource owned by the container. [onDispose] tears down only its own
/// streams.
///
/// ## Other tabs (#432)
///
/// Every tab holds its own copy of this class over one cookie, so a sign-in
/// or sign-out in one tab changes the session under all the others. This
/// class announces its own on [localChanges], and takes another tab's
/// through [signedOutInAnotherTab], [signedInInAnotherTab] and
/// [cookieClearedInAnotherTab] (a revocation that deleted the cookie, #552).
/// `WebSessionMonitor` carries them between tabs and decides when to re-read
/// the session. A session ended in this tab only ([endSessionHere], #541) is
/// not announced: the cookie is still live for the other tabs.
///
/// ## Provider sign-in (#583)
///
/// [signInWithProvider] posts the strategy's authorization endpoint and
/// leaves the page for the address the server answers with, through the
/// [WebProviderSignInBindings] `web_platform` supplies. The sign-in ends on
/// the page load the provider sends the user back to, so this class never
/// sees it finish. What that load brought back is read once in `main()` and
/// handed in with the bindings: a refusal goes to [takeProviderSignInReturn]
/// once, and a success is announced to the other tabs (see
/// [_providerReturnUnannounced]).
///
/// ## Sign-in methods (#582)
///
/// [listSignInMethods] and [unlinkSignInMethod] are plain requests that the
/// cookie authenticates, classified as the native repository's are.
/// [linkProvider] leaves the page for the provider as [signInWithProvider]
/// does, with a marker that records the link, and comes back to the page it
/// names. That load's result goes to [takeProviderLinkReturn] once, and is
/// never a sign-in's: a link moves no session, so nothing is announced.
class WebAuthRepositoryImpl implements AuthRepository, Disposable {
  WebAuthRepositoryImpl({
    required this._identity,
    required this._dio,
    this._providerSignIn,
    this._decodeJson = decodeJsonBody,
    this._pageLeaveGrace = defaultPageLeaveGrace,
  }) : _stateController = StreamController<AuthState>.broadcast(sync: true) {
    _providerReturnUnannounced = switch (_providerSignIn?.startupReturn) {
      WebProviderSignInReturn(errorCode: null, linkProviderId: null) => true,
      _ => false,
    };
  }

  final ServerIdentity _identity;
  final Dio _dio;
  final StreamController<AuthState> _stateController;

  /// The browser half of a provider sign-in, or null where the page cannot
  /// leave for a provider: every VM suite, and the storage-less bootstrap.
  final WebProviderSignInBindings? _providerSignIn;

  /// How long [signInWithProvider] waits, once it has sent the page to the
  /// provider, before it takes the page for one that did not leave.
  /// [defaultPageLeaveGrace] but in tests.
  final Duration _pageLeaveGrace;

  /// Whether [takeProviderSignInReturn] has handed out this page load's
  /// return, so that it hands it out once (#583).
  bool _providerReturnTaken = false;

  /// Whether [takeProviderLinkReturn] has handed out this page load's link
  /// return, so that it hands it out once (#582), or dropped it because this
  /// tab showed someone other than the user who started the link
  /// ([_dropLinkReturnOnSessionChange]). Apart
  /// from [_providerReturnTaken]: neither take consumes the other's.
  bool _providerLinkReturnTaken = false;

  /// Whether this page load is a provider sign-in's successful return that
  /// the other tabs have not heard of yet (#583).
  ///
  /// Never a link's return (#582): a link moves no session, and the session
  /// the page came back to is one the other tabs already know.
  ///
  /// The server set the cookie on its own callback, before this page loaded,
  /// so no grant here saw it and nothing announced it. The first session read
  /// that answers settles it ([_settleProviderReturn]). One that finds a
  /// session announces [SessionChange.signedIn], once. One that finds none
  /// drops it: a session found later belongs to a newer sign-in, which
  /// announces itself. A read that cannot be answered leaves it for the next
  /// one.
  ///
  /// Dropped as well when the cookie changes before a read has answered:
  /// this tab's own grant announces itself ([_reconcileCredentialGrant]), and
  /// another tab's sign-in is never announced back ([signedInInAnotherTab]).
  ///
  /// Settled by [getSession], the startup check's read, and by
  /// [rereadSession]: after a check that failed, the next read can be the
  /// session monitor's (#552).
  bool _providerReturnUnannounced = false;

  /// Behind [localChanges]. Asynchronous, unlike [_stateController]: a
  /// listener posting to other tabs must not run inside [signOut]'s
  /// synchronous prologue, which is ordered with care.
  final StreamController<SessionChange> _localChanges =
      StreamController<SessionChange>.broadcast();

  /// How many [getSession] calls are out (#552).
  int _sessionReadsOut = 0;

  /// Whether a [getSession] has settled yet, however it ended (#552).
  bool _sessionReadHasSettled = false;

  /// Behind [sessionReadsSettled]. Asynchronous, unlike [_stateController]:
  /// whoever awaited the read has to hear before a listener here does.
  final StreamController<void> _readsSettledController =
      StreamController<void>.broadcast();

  /// The JSON decode behind [decodeAuthBody]. Always `decodeJsonBody` in
  /// production; injectable for the same reason as the native twin's — the
  /// decode's second failure mode is the one no response body can produce
  /// (#364).
  final Future<Object?> Function(String) _decodeJson;
  final BgeLogger _log = BgeLogger('bge.web.auth.repository');

  AuthState _currentState = const AuthStateUnknown();

  /// Monotonic count of the session ends here (a sign-out, or [_endHere]),
  /// mirroring `AuthRepositoryImpl._sessionEpoch` (#146). Bumped as the first
  /// statement of each, before any await; every method that can be suspended
  /// while a session is being decided captures it in its synchronous prologue
  /// and re-compares afterwards.
  ///
  /// Without it, a [getSession] still in flight when the user signs out
  /// resolves afterwards and re-asserts [AuthStateAuthenticated] for a
  /// session whose cookie the server has already revoked — the newer intent
  /// must win.
  ///
  /// Both halves must sit ahead of every suspension point: a capture taken
  /// after an await samples a value the racing sign-out may already have
  /// bumped, which makes the later comparison match and the guard silently
  /// inert.
  ///
  /// Web needs TWO checkpoints in [_getSessionUnlatched], as native does.
  /// #352 moved body decoding below the first guard, and `decodeJsonBody`
  /// suspends, so that window now sits between the guard and the state
  /// emission it protects.
  ///
  /// How wide it is depends on the platform, and the honest answer for THIS
  /// class is: not very. `decodeJsonBody`'s 50 KB isolate offload is a no-op
  /// in a browser — Flutter's web `compute` is `await null; return
  /// callback(message);` (`foundation/_isolates_web.dart`), so the body is
  /// parsed on the main thread either way and the suspension is a single
  /// microtask. A user-initiated sign-out is an event-loop task, and
  /// microtasks drain before the next one, so in a browser this checkpoint is
  /// defence in depth rather than a live race.
  ///
  /// It is kept because it is load-bearing off the browser — this suite runs
  /// on the VM, where the offload is real and the window is milliseconds —
  /// and because the alternative is a guard whose correctness depends on a
  /// platform detail of `compute` that no reader of this class would think to
  /// check.
  ///
  /// ## What the epoch does NOT bound (#285)
  ///
  /// It bounds responses, not requests. A [getSession] **started after** the
  /// bump captures the new epoch, so the re-comparison matches and no guard
  /// fires. That gap is [_pendingSignOuts]'s job, not this counter's.
  int _sessionEpoch = 0;

  /// True from the first statement of [signOut] until its revocation POST
  /// resolves — the window in which a session request must not be made
  /// (#285).
  ///
  /// [_sessionEpoch] cannot cover this. It answers "did this response
  /// outlive its intent?"; the question here is "should this request have
  /// been made at all?", and a call starting inside the window captures the
  /// already-bumped epoch, so the guard is inert for it.
  ///
  /// The window is reachable on web and not on native, for the reason web
  /// has no local credential to clear: the session cookie stays live until
  /// the server's `Set-Cookie: Max-Age=0` comes back, so a [getSession]
  /// inside it gets a **real** session and would re-assert
  /// [AuthStateAuthenticated] behind a gate that has already shown the
  /// sign-in form. Native's `_tokenStorage.clear()` runs first, so
  /// `retrieve()` returns null and its `getSession` early-returns without
  /// asking. Window size is the POST's full duration — up to the 10s
  /// `receiveTimeout` against an unreachable server.
  ///
  /// No dispatcher reached this window when #285 was filed. That was a
  /// property of *other* components rather than of this class, and #144 is
  /// about to remove it: an optimistic offline entry that revalidates is
  /// `unverifiedOffline`, which arms `AuthBloc`'s periodic revalidation
  /// timer — a wall-clock dispatcher needing no user action to land inside
  /// the window. Fixed ahead of that rather than after it.
  ///
  /// ## What #348 changed
  ///
  /// This counter still comes down whenever the POST resolves, on every
  /// outcome. What used to travel with it — the assumption that a resolved
  /// POST means the window is closed — does not hold when the revocation
  /// FAILED: the cookie is then still live, and [signOut] raises
  /// [_unrevokedSignOut] instead, which has its own release condition. The
  /// two are separate state on purpose; the reasoning is on that field.
  ///
  /// A count rather than a flag, because the release condition is "no
  /// revocation is outstanding" and a flag cannot express it: with two
  /// [signOut] calls overlapping, the first to complete would clear a flag
  /// while the second's POST was still in flight, reopening the window this
  /// exists to close. Raised in review on #347.
  ///
  /// Not reachable through today's only caller — `AuthBloc._onSessionEnd` is
  /// a `droppable()` handler, shared by `AuthSignOutRequested` and
  /// `AuthSessionStartFailed`, so a second of either is dropped while one is
  /// being handled. That is a property of the caller, though,
  /// and this class cannot see it: [signOut] is a public interface method,
  /// and a latch whose correctness rests on "no caller happens to overlap"
  /// is the same shape of latent bug this field was added to fix.
  int _pendingSignOuts = 0;

  /// True when a sign-out's revocation was **not observed to succeed**, so
  /// the browser is still holding a cookie the server never invalidated
  /// (#348), or when the session ended here without one ([_endHere]).
  ///
  /// The ends without one are another tab's sign-out
  /// ([signedOutInAnotherTab]), whose outcome this tab cannot see when it
  /// hears of it, and a session ended in this tab only ([endSessionHere]),
  /// whose cookie is left live.
  ///
  /// Separate state from [_pendingSignOuts], and deliberately NOT that
  /// counter held up. The two answer different questions and are released by
  /// different things: the counter means "a revocation is in flight" and
  /// comes down when the POST resolves; this means "a revocation resolved
  /// badly and the cookie outlived it, or the session ended here without one"
  /// and comes down only when a credential grant issues a new cookie. Keeping
  /// the counter raised instead would break the arithmetic it exists for — an
  /// overlapping [signOut]'s decrement would take down a latch this one meant
  /// to keep up — and would leave the class unable to say which of the two
  /// situations it is in.
  ///
  /// Released in [_reconcileCredentialGrant]: the server has just issued a
  /// fresh session cookie, which replaces the stale one by NAME, so nothing
  /// addressable by this client is left to adopt. That is the same reason a
  /// grant landing INSIDE the sign-out window means this is never set at all
  /// — see [signOut].
  ///
  /// What it does not do is get the old session **revoked**. That session
  /// stays valid server-side until it expires; #390 is the bounded retry
  /// that would end it, and this latch explicitly does not answer that
  /// half.
  ///
  /// ## What counts as a replacement, and why a 2xx does not
  ///
  /// An httpOnly cookie is invisible to Dart, so "a credential grant issued
  /// a new cookie" cannot be read directly — and a **2xx on the credential
  /// POST** is not a stand-in for it. `assertAuthSuccess` rejects only 401,
  /// 403, a duplicate-email envelope and non-2xx, so a 2xx that sets NO
  /// session cookie (BetterAuth sign-up with verification required, or
  /// `autoSignIn` off) once released this latch without replacing anything.
  /// The reconcile that followed read the STALE cookie and adopted the
  /// previous user's session — on a shared browser, a different person's.
  ///
  /// What this class CAN prove is whether the grant came back carrying a
  /// session, and that is the gate: [_reconcileCredentialGrant] releases the
  /// latch only for a grant that did, and refuses the unlatched read
  /// entirely for a grant that did not, because it cannot tell the stale
  /// cookie from one it set. Raised in review on the #348 PR as an adoption
  /// rule rather than a latch rule, which it still is — the two are gated
  /// together because either one alone leaves the other reachable.
  bool _unrevokedSignOut = false;

  /// Monotonic count of credential POSTs the server ACCEPTED (#348).
  ///
  /// Bumped in [_reconcileCredentialGrant] for a grant that came back
  /// CARRYING a session — the moment the server issued a fresh cookie and
  /// the browser overwrote the old one by name. A 2xx that carries no
  /// session proves no such thing and is not counted (see
  /// [_unrevokedSignOut]).
  ///
  /// [signOut] compares it rather than reading [_currentState], and the
  /// difference is a full session round trip wide. The cookie is replaced
  /// when the credential POST resolves; `AuthStateAuthenticated` is not
  /// emitted until the reconcile's GET comes back. A sign-out resolving
  /// inside that gap sees a state still reading unauthenticated, and would
  /// latch [_unrevokedSignOut] over the session the user just created — with
  /// no release path left, because the release already ran before the await.
  int _credentialGrants = 0;

  /// Monotonic count of revocations that COMPLETED successfully (#346).
  ///
  /// Distinct from [_sessionEpoch], which counts session ends here (a
  /// sign-out, or [_endHere]) as they START. The question here is the other
  /// one: has a `Set-Cookie: Max-Age=0` actually come back and deleted the
  /// cookie by name? Only a 2xx says so.
  ///
  /// [_reconcileCredentialGrant] captures it and re-compares after its
  /// session read, because a revocation completing in that window deletes
  /// the very cookie the grant just received — the #346 failure, one round
  /// trip earlier than the one [signOut] can see for itself.
  int _revocationEpoch = 0;

  /// How many times another tab said its revocation cleared the cookie
  /// ([cookieClearedInAnotherTab], #552).
  ///
  /// Apart from [_revocationEpoch], this tab's own. That one proves the
  /// cookie a grant received is gone. A message may be old, and the grant's
  /// cookie newer than what it describes, so it only asks for a fresh read.
  int _cookieClears = 0;

  /// [_credentialGrants] as it was when the read behind the current session
  /// left, or at the grant kept without one (#541).
  ///
  /// [_credentialGrants] having moved on is a sign-in heard of since that no
  /// read sent since has settled. The cookie may be that sign-in's, so
  /// [endSessionHere] leaves it to be read. It may also be the session's own:
  /// a broadcast can arrive after the read that its cookie answered.
  int _grantsAtSession = 0;

  /// [_credentialGrants] when a session was last ended here under a newer
  /// sign-in ([endSessionHere], #541).
  ///
  /// That end does not move [_sessionEpoch], which would discard the newer
  /// sign-in's read too. A read that left with fewer grants was asked before
  /// that sign-in, and is discarded by this instead.
  int _grantsAtEndHere = 0;

  @override
  AuthState get currentAuthState => _currentState;

  /// The changes this tab made to the shared cookie, for other tabs to hear
  /// (#432).
  ///
  /// A sign-out is announced when it starts, as its local transition is: the
  /// user's intent is already true here, and other tabs should stop
  /// presenting the session as soon as this one does. It is announced again
  /// if its revocation succeeds after a newer sign-in, here or in another
  /// tab: the revocation deleted that sign-in's cookie by name (#346). Every
  /// revocation that succeeds is announced as [SessionChange.cookieCleared] as
  /// well, for a sign-in in another tab this one has not heard of (#552).
  ///
  /// A sign-in is announced when the server's grant came back carrying a
  /// session, the moment the cookie was replaced. A grant that carried none
  /// set no cookie and is not announced — a receiver would release its latch
  /// over the old one (see [_unrevokedSignOut]).
  ///
  /// What another tab did is never announced back, and a session ended in
  /// this tab only ([endSessionHere]) is not announced at all.
  Stream<SessionChange> get localChanges => _localChanges.stream;

  /// Whether a [getSession] is out, or none has settled yet (#552).
  ///
  /// `AuthBloc` ignores this repository while its startup check runs, and
  /// this class cannot tell that check's read from any other, a Retry's or a
  /// 401's. So the session monitor holds its own reads back while any is
  /// out. It holds them back before the first, too: the bloc has yet to ask
  /// for it.
  ///
  /// [rereadSession], the monitor's own read, does not count. Neither does
  /// the read that settles a credential grant or a late revocation, which
  /// no startup check waits for.
  bool get sessionReadPending =>
      !_sessionReadHasSettled || _sessionReadsOut > 0;

  /// Fires when the last [getSession] out settles, whether it answered,
  /// threw or was refused (#552). Reads that overlap settle once, together.
  ///
  /// Whoever awaited the last of them hears how it ended first, so a read
  /// this starts lands after the state they drew from it.
  Stream<void> get sessionReadsSettled => _readsSettledController.stream;

  @override
  Future<AuthResponse> signIn({
    required String email,
    required String password,
  }) async {
    final response = await postSignIn(
      _dio,
      requireEmailPasswordStrategy(_identity, log: _log, dio: _dio),
      email: email,
      password: password,
    );

    final body = await _requireGrantBody(response, context: 'sign-in');
    final grant = _readGrant(
      body,
      status: response.statusCode,
      context: 'sign-in',
    );

    // The account has two-factor turned on, and this app has no second step
    // yet (#704; the step is #1121). The answer carries no session, so there
    // is nothing to reconcile. Ending here also keeps the #348 latch held: no
    // replacement cookie was proven.
    if (grant is _TwoFactorGrant) throw const AuthTwoFactorRequiredException();

    // BetterAuth set the session cookie in this response and the browser
    // stored it automatically. The reconcile that follows is for the full
    // user object and the canonical expiry — not for the credential.
    return _reconcileCredentialGrant(grant, context: 'sign-in');
  }

  @override
  Future<AuthResponse> signUp({
    required String email,
    required String password,
    required String username,
    String? firstName,
    String? lastName,
  }) async {
    final response = await postSignUp(
      _dio,
      requireEmailPasswordStrategy(_identity, log: _log, dio: _dio),
      email: email,
      password: password,
      username: username,
      firstName: firstName,
      lastName: lastName,
    );

    final body = await _requireGrantBody(response, context: 'sign-up');

    return _reconcileCredentialGrant(
      _readGrant(body, status: response.statusCode, context: 'sign-up'),
      context: 'sign-up',
    );
  }

  @override
  Future<AuthResponse?> getSession() {
    _sessionReadsOut += 1;
    // Not a `finally` inside the read: a refused read's caller would hear
    // after [sessionReadsSettled] fired.
    return _readSession().whenComplete(_onSessionReadSettled);
  }

  Future<AuthResponse?> _readSession() async {
    if (_refusingSessionReads()) return null;
    final session = await _getSessionUnlatched();
    _settleProviderReturn(session);
    return session;
  }

  void _onSessionReadSettled() {
    _sessionReadsOut -= 1;
    _sessionReadHasSettled = true;
    // A read can outlive this repository.
    if (_sessionReadsOut == 0 && !_readsSettledController.isClosed) {
      _readsSettledController.add(null);
    }
  }

  /// Re-reads the session for `WebSessionMonitor`, which moves this
  /// repository to whatever the shared cookie now says (#432).
  ///
  /// [getSession]'s refusals apply. What it adds is a grant checkpoint: the
  /// monitor reads on focus and on broadcasts, including on the sign-in
  /// form, so its read can leave before this tab's own sign-in and land
  /// after it. That read describes the cookie before the grant, and
  /// emitting it would sign the user out of the session they just created.
  /// [getSession] has no such checkpoint because its callers read its
  /// answer, and a discarded read answers null, which they would take for
  /// "no session". Only [_settleProviderReturn] reads this one's, and a grant
  /// that discards a read has settled that already.
  Future<void> rereadSession() async {
    if (_refusingSessionReads()) return;
    _settleProviderReturn(
      await _getSessionUnlatched(grantsAtEntry: _credentialGrants),
    );
  }

  /// Settles what [_providerReturnUnannounced] owes, by what a session read
  /// found. A read that threw never gets here, and leaves it owed.
  void _settleProviderReturn(AuthResponse? session) {
    if (!_providerReturnUnannounced) return;
    _providerReturnUnannounced = false;
    if (session != null) _announce(SessionChange.signedIn);
  }

  /// Whether a session read asked for now would be refused: a sign-out is
  /// outstanding ([_pendingSignOuts]), or the latch is up
  /// ([_unrevokedSignOut]).
  bool get refusesSessionReads => _pendingSignOuts > 0 || _unrevokedSignOut;

  /// Whether a session read must not be asked for at all just now
  /// ([refusesSessionReads]), which is logged when it is.
  bool _refusingSessionReads() {
    if (!refusesSessionReads) return false;

    // Refuse rather than ask (#285). A sign-out is outstanding, so the
    // user's intent is already "no session" — and the cookie backing this
    // request is one the server is in the middle of revoking, so a success
    // here would re-assert authenticated behind a gate that has already
    // shown the sign-in form. Null is the honest answer and the one the
    // epoch guard gives for the same situation one step later.
    //
    // Ahead of the epoch capture because it is a statement about the
    // request, not the response: there is nothing to compare afterwards.
    //
    // On the PUBLIC entry point only. `_reconcileCredentialGrant` calls
    // [_getSessionUnlatched] instead: its session read serves a credential
    // grant the server has just accepted, which is the user's *newer*
    // intent than the sign-out and must be allowed to win. Refusing it
    // turned a successful sign-in inside the window into an
    // `AuthServerException` — the reconcile's `confirmed == null` branch
    // reads a latched null as "the server reported no session", and its
    // epoch was captured after the bump so the supersession branch does not
    // fire. Ordering between a sign-out and a sign-in is #146's job, via
    // the epoch and `AuthSupersededException`; this latch is only about not
    // *asking* on behalf of a caller polling for a session.
    if (_pendingSignOuts > 0) {
      _log.warn('Refusing a session request while a sign-out is in flight');
      return true;
    }

    // #348. The session ended here, and no grant since is known to have
    // replaced its cookie. If that cookie is live, this request would adopt
    // what was ended. Same answer as above, for a window that does not close
    // on its own — see [_unrevokedSignOut] for what does close it.
    _log.warn(
      'Refusing a session request: the session ended here, and no sign-in '
      'since is known to have replaced its cookie',
    );
    return true;
  }

  /// [getSession] without the #285 sign-out latch.
  ///
  /// [getSession] (through `_readSession`) and [rereadSession] call it after
  /// checking the latch themselves. Only `_reconcileRead`, for
  /// `_reconcileCredentialGrant`, and [_settleAfterLateRevocation] call it
  /// past the latch — see the latch's rationale in [_refusingSessionReads].
  /// The [_sessionEpoch] guards below still apply, so a sign-out that lands
  /// *during* this read is still honoured.
  ///
  /// [grantsAtEntry] adds the other half of that rule, for callers whose read
  /// a credential grant can outrun. [_sessionEpoch] counts session ends here
  /// (a sign-out, or [_endHere]), so it cannot see a grant at all — and this
  /// method EMITS state. A settle read describing the cookie a revocation
  /// deleted would otherwise overwrite the authenticated state a newer grant
  /// has already reached, which is #346's own failure turned around: the
  /// sign-out clobbering the sign-in instead.
  /// `_reconcileCredentialGrant` bumps [_credentialGrants] itself before
  /// reading, so it captures the count after its own bump; only another
  /// tab's sign-in moves it from there (#432).
  ///
  /// [clearsAtEntry] is the same checkpoint on [_cookieClears], for the
  /// reconcile's read and the settle read, which can be out at once with the
  /// session monitor's (#552). The monitor puts its own reads in order, and a
  /// [getSession] out when the cookie was cleared is read again once it
  /// settles ([sessionReadsSettled]).
  Future<AuthResponse?> _getSessionUnlatched({
    int? grantsAtEntry,
    int? clearsAtEntry,
  }) async {
    // Captured in the synchronous prologue, before ANY await — see
    // [_sessionEpoch].
    final epoch = _sessionEpoch;
    final grantsAtRead = _credentialGrants;

    // Whether something newer than this read has happened since it began.
    // Evaluated ahead of every state emission below and never after one, so
    // the three checkpoints stay the only places this question is asked.
    bool superseded() =>
        epoch != _sessionEpoch ||
        grantsAtRead < _grantsAtEndHere ||
        (grantsAtEntry != null && _credentialGrants != grantsAtEntry) ||
        (clearsAtEntry != null && _cookieClears != clearsAtEntry);

    late final Response<String> response;
    try {
      response = await _dio.get<String>(
        _identity.sessionEndpoint,
        options: _plainBody,
      );
    } on DioException catch (e) {
      // A rejected session (401, 403) normally arrives as a Response, not a
      // thrown DioException — `WebDioFactory` sets validateStatus:(_)=>true,
      // so any HTTP status resolves and is classified on the response path
      // below. Reaching here therefore usually means a transport-level
      // failure (no connection, timeout, CORS), which is INDETERMINATE.
      //
      // Usually, not always: this repository takes ANY injected [Dio] and
      // `WebDioFactory` honours caller-supplied interceptors, so a rejection
      // can still surface thrown — from an interceptor, or a Dio whose
      // validateStatus is not the factory's. When it does it is the same
      // DEFINITIVE negative the response path settles, and it has to settle
      // the same way. Throwing it instead (as this did before) left
      // `_currentState` at [AuthStateUnknown] while `AuthBloc` had already
      // routed to the sign-in form, so `watchAuthState` went on replaying
      // "unknown" to every later subscriber — and, reaching
      // [_reconcileCredentialGrant] as an exception, it was bucketed as
      // indeterminate and kept a session the server had just disowned.
      //
      // A second, narrower door to the same catch: before this request
      // pinned `responseType` (see `_plainBody`, #360), an injected [Dio]
      // already set to `bytes` or `stream` let Dio's own cast throw here
      // instead of ever resolving a Response — the #352 mechanism, closed by
      // the pin rather than by asking for `Response<String>` alone.
      if (superseded()) {
        _log.warn(
          'Discarding a failed session request that was superseded while in '
          'flight',
          error: e,
        );
        return null;
      }

      // The same rules as the response path below, so a thrown 401 or 403
      // settles exactly as a resolved one does.
      final status = e.response?.statusCode;
      if (readSessionStatus(status) == SessionReadStatus.noSession) {
        _setState(const AuthStateUnauthenticated());
        return null;
      }

      throw mapAuthDioException(e, credentialGrant: false);
    }

    // The status, the body and both supersession checks are read by
    // `readSessionResponse`, which holds their order and reasons (#878).
    // What is local is the reaction to each answer.
    final BgeSessionResponse sessionResponse;
    switch (await readSessionResponse(
      response,
      decode: _decodeJson,
      superseded: superseded,
    )) {
      case SessionReadSuperseded(checkpoint: SessionReadCheckpoint.response):
        // The user signed out — or signed back in — while this request was
        // in flight. Either way, what happened since is newer than this
        // response: discard it without touching state, so sign-out stays
        // final (see [_sessionEpoch]) and a newer grant is not clobbered
        // (see [grantsAtEntry]).
        _log.warn(
          'Discarding a session response that was superseded while in flight',
          context: {'status': response.statusCode},
        );
        return null;
      case SessionReadSuperseded(checkpoint: SessionReadCheckpoint.decode):
        // Something newer landed during the decode. The state emission below
        // would re-assert a session the user has already ended, which is
        // the whole failure #146 exists to prevent.
        _log.warn(
          'Discarding a session response decoded after it was superseded',
          context: {'status': response.statusCode},
        );
        return null;
      case SessionReadNoSession():
        // A definitive "no session" means the browser's cookie is dead, and
        // there is no stored material here to clear, so this settles on
        // unauthenticated.
        _setState(const AuthStateUnauthenticated());
        return null;
      case SessionReadFound(response: final found):
        sessionResponse = found;
    }

    final auth = AuthResponse(
      // Dropped, deliberately (#291). `sessionResponse.session.token` IS
      // the real bearer credential — the same opaque string BetterAuth
      // issues to native — and web authenticates with the browser's
      // httpOnly cookie instead, so nothing here ever reads it. Carrying
      // it for shape parity put a live credential in the long-lived
      // authenticated state below, which is what a log line, a breadcrumb
      // or a feedback report could then take off the device. That partly
      // undid the point of the cookie being httpOnly at all.
      //
      // Note the bound this does NOT reach: the token still arrives in the
      // response body and is parsed into `sessionResponse` above. What is
      // removed is its RETENTION, not its presence in memory — the server
      // would have to stop vending it to cookie clients for that
      // (backend#407).
      token: null,
      user: sessionResponse.user,
      expiresAt: sessionResponse.session.expiresAt,
    );

    _adopt(auth, grants: grantsAtRead);
    return auth;
  }

  /// Signs out, **awaiting** the server POST — deliberately unlike native's
  /// fire-and-forget (`AuthRepositoryImpl.signOut`, #37 review #9).
  ///
  /// The native decision rests on a step web does not have. There, the POST
  /// is genuinely best-effort because `TokenStorageService.clear()` destroys
  /// the credential locally: sign-out is final the moment that returns,
  /// whatever the network does. Web holds no session material of its own —
  /// the httpOnly cookie is the session, Dart cannot touch it, and the
  /// server's `Set-Cookie: Max-Age=0` on THIS response is the only thing
  /// that ends it. Returning before it lands leaves the cookie live: a page
  /// reload in that window sends it again, the session endpoint honours it,
  /// and the user is silently signed back in. In-memory state is not a
  /// teardown when the credential outlives the process.
  ///
  /// Awaiting costs the user nothing. The local transition to
  /// [AuthStateUnauthenticated] happens synchronously below, before the POST
  /// is even sent, so `AuthBloc`'s mirror subscription flips the gate at
  /// once — the await governs when this future resolves, not when the app
  /// stops presenting a signed-in session. That is what makes awaiting cheap
  /// here where native judged it too expensive (#37 review #9): what native
  /// rejected was a spinner, and there is no spinner left to pay for.
  ///
  /// Residual risk, unavoidable on either posture: if the POST never lands
  /// the cookie is never cleared, and the session survives until it expires
  /// server-side. Awaiting cannot fix that — but it does mean the failure is
  /// observed, and #348 is what makes it *acted on*: a revocation that was
  /// not seen to succeed raises [_unrevokedSignOut], so no later session read
  /// in this process is handed the cookie it left behind. Ending that session
  /// server-side needs a retry, which is #390.
  ///
  /// ## What this does when the POST resolves (#348, #346)
  ///
  /// One rule, three outcomes — and the first two are the same `await`
  /// resolving in the two ways it can, which is why #348 and #346 are one
  /// change:
  ///
  /// - **Succeeded, and the state is no longer unauthenticated.** A sign-in
  ///   landed inside the window, and this response's
  ///   `Set-Cookie: Max-Age=0` deletes by NAME — so it just deleted that
  ///   sign-in's cookie. Re-validate (#346).
  /// - **Not observed to succeed.** The cookie is live: hold the latch,
  ///   unless a grant already replaced it.
  /// - **Otherwise.** Release, which is the ordinary path.
  @override
  Future<void> signOut() async {
    // Both statements run before any await, and both make the user's intent
    // locally true at once. The epoch invalidates a session response still
    // in flight (see [_sessionEpoch]); the transition means nothing
    // observing this repository waits on the network to learn the session is
    // over. Leaving the transition in a `finally` after the awaited POST
    // held `currentAuthState` at authenticated for the full 10s
    // receiveTimeout against an unreachable server, with the caller — and
    // the gate — sitting on AuthLoading for all of it.
    _sessionEpoch += 1;
    _pendingSignOuts += 1;
    _setState(const AuthStateUnauthenticated());
    _announce(SessionChange.signedOut);

    // Captured before any await, like the epoch above. A grant is "inside
    // this window" when the server accepted its credentials after this
    // point — see [_credentialGrants] for why the state cannot answer that.
    final grantsAtStart = _credentialGrants;

    // Whether the server is known to have cleared the cookie. Only a 2xx
    // says so: it is the response that carries `Set-Cookie: Max-Age=0`.
    var revoked = false;

    try {
      // `String` plus the pin, for the same reason as every other request
      // here — see `_plainBody`. Without it a revocation answered with an
      // HTML error page throws from inside the call and is logged as a
      // transport fault rather than the non-2xx it is.
      final response = await _dio.post<String>(
        _identity.signOutEndpoint,
        options: _plainBody,
      );

      final status = response.statusCode;
      if (isAuthSuccessStatus(status)) {
        revoked = true;
        // This response carried `Set-Cookie: Max-Age=0`. Anything holding a
        // cookie of that name has just lost it — see [_revocationEpoch].
        _revocationEpoch += 1;
        // Another tab's sign-in may have set the cookie this deleted, with
        // its broadcast still to arrive here (#552).
        _announce(SessionChange.cookieCleared);
      } else {
        // `validateStatus: (_) => true` (`WebDioFactory`) resolves a 5xx as
        // an ordinary Response, so the catch below only ever sees transport
        // faults. Without this branch the failure that actually matters —
        // the server declining to revoke, hence no `Set-Cookie: Max-Age=0`
        // — is the one failure logged nowhere, and the doc's promise that
        // awaiting makes it observable would hold for nothing.
        _log.warn(
          'Sign-out was not accepted; the session cookie is still live '
          'until it expires server-side',
          context: {'status': status},
        );
      }
    } on Object catch (error, stackTrace) {
      // Best-effort in the sense that it cannot fail the sign-out — the
      // user's intent stands either way. It is not best-effort in the sense
      // of being skippable; see the doc above.
      _log.warn(
        'Sign-out POST did not complete; the session cookie is still live '
        'until it expires server-side',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      // A grant that landed inside the window has already replaced the
      // cookie — same name, so the browser overwrote it — which means a
      // failed revocation left nothing THIS client can still address, and
      // raising the latch would refuse session reads for a session the user
      // just created. The old session does survive server-side either way;
      // ending it is #390's job, not a latch's.
      final supersededByGrant = _credentialGrants != grantsAtStart;
      if (!revoked && !supersededByGrant) {
        // #348. Held here rather than released with the counter below,
        // because the cookie is still live and no later `getSession` in this
        // process should be handed it. Released by a credential grant, not
        // by time — see [_unrevokedSignOut].
        _unrevokedSignOut = true;
      }

      // The COUNTER always comes down: a thrown POST must not leave it
      // raised for the life of the process, which would turn a transient
      // network fault into "this client can never read a session again"
      // (#285). What #348 changed is that the failure case now leaves
      // [_unrevokedSignOut] up instead, which has its own exit. Decrement
      // rather than reset, so an overlapping sign-out's own protection
      // survives this one completing.
      _pendingSignOuts -= 1;
    }

    // #346. The revocation succeeded, late, and its
    // `Set-Cookie: Max-Age=0` deletes by cookie NAME — so if a sign-in
    // landed inside the window, what this response just deleted is the
    // cookie that sign-in received. In-memory state would otherwise keep
    // asserting a session over a cookie that no longer exists, and the next
    // request 401s.
    //
    // Only reachable when a grant moved the state: on the ordinary path the
    // state is still unauthenticated and there is nothing to settle.
    //
    // Announced again first (#432). The grant may have been another tab's,
    // and the cookie that tab is using is gone. The cookieCleared before it
    // only asks that tab to read the cookie (#552). The read can fail, and a
    // tab on an older build drops a message it does not know. This ends the
    // session there without either.
    //
    // A grant inside the window is settled the same way when the revocation
    // failed (#432). Its cookie is then live, but a read for it may have been
    // refused while this sign-out was outstanding: another tab's broadcast
    // asks for one, and nothing asks again once the window closes.
    //
    // Not read when an end newer than that grant still holds: a sign-out of
    // this tab's own still out, another tab's ([signedOutInAnotherTab]), or
    // this tab's session ended here ([endSessionHere]). Each already left
    // this tab unauthenticated, and the cookie the read would carry may still
    // be live, which would sign the user back in (#432).
    if (_credentialGrants != grantsAtStart) {
      if (revoked) _announce(SessionChange.signedOut);
      if (refusesSessionReads) return;
      await _settleAfterLateRevocation(_credentialGrants);
    }
  }

  /// Re-reads the session after a late revocation may have deleted a cookie
  /// a sign-in issued inside the sign-out window (#346), or after a failed
  /// one left that sign-in's cookie unread here (#432).
  ///
  /// [_getSessionUnlatched] rather than [getSession] for the same reason
  /// `_reconcileCredentialGrant` uses it: the latch is about not *asking* on
  /// behalf of a caller polling for a session, and this is the class settling
  /// its own state against a change it caused. Its [_sessionEpoch] guards
  /// still apply, so a newer sign-out landing during this read wins.
  ///
  /// [grantsAtSettle] is its grant checkpoint. This read is issued AFTER the
  /// revocation completed, so a credential POST starting now gets a cookie
  /// the revocation cannot delete — and this read, sent before that cookie
  /// existed, comes back describing no session. Emitting that would sign the
  /// user out of the session they just created, one round trip after the
  /// fact.
  ///
  /// Another tab's revocation clearing the cookie overtakes it too (#552):
  /// the session monitor then reads, and this older answer must not land on
  /// that one.
  ///
  /// Never throws, and the catch is `Object` rather than [AuthException] for
  /// that reason alone. [signOut] is contractually best-effort — it cannot
  /// fail on the network, and a test pins that — so a settle-up added AFTER
  /// the revocation already succeeded must not become the first thing able
  /// to throw out of it. The sign-out is done by the time this runs; the
  /// user's intent is served whatever this returns.
  Future<void> _settleAfterLateRevocation(int grantsAtSettle) async {
    try {
      await _getSessionUnlatched(
        grantsAtEntry: grantsAtSettle,
        clearsAtEntry: _cookieClears,
      );
    } on Object catch (error, stackTrace) {
      _log.warn(
        'Could not settle the session after a late sign-out revocation; the '
        'in-memory state may name a session whose cookie it deleted',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// Ends the session in this tab only: no revocation request and no
  /// [localChanges] (#541).
  ///
  /// Other tabs may be using the session this one could not start, over the
  /// same cookie. So the cookie stays live, and [_endHere]'s latch keeps this
  /// tab from adopting it again. A credential grant releases it, this tab's
  /// own or another's ([signedInInAnotherTab]), and so does a reload, which
  /// starts this class afresh.
  ///
  /// Unless a sign-in counted since that session's read is still to be read
  /// ([_grantsAtSession]). The cookie may then no longer be the one this tab
  /// could not use, so nothing is latched, and that sign-in's read lands and
  /// wins. If it is the same session after all, it is tried once more, and a
  /// second failure latches. Should that read fail, the next event the
  /// session monitor hears reads again. A read that left before that sign-in
  /// was counted is discarded as in the ordinary case ([_grantsAtEndHere]).
  ///
  /// The body is synchronous up to its return, so the state has moved before
  /// the caller's await.
  @override
  Future<SessionEndScope> endSessionHere() async {
    if (_credentialGrants == _grantsAtSession) {
      _endHere();
    } else {
      _grantsAtEndHere = _credentialGrants;
      _becomeUnauthenticated();
    }
    return SessionEndScope.here;
  }

  /// Ends the session here because another tab signed out (#432).
  ///
  /// No revocation request: the other tab sent the one there is, and a
  /// second from every tab that heard about it would be one request per tab
  /// for a cookie the first may already have cleared. Retrying a revocation
  /// that failed is #390's.
  ///
  /// The latch goes up as a failed revocation's would ([_unrevokedSignOut]),
  /// whatever the other tab's revocation did. This tab cannot see the
  /// outcome, and if it failed the cookie is still live — a re-check here
  /// would then sign the user straight back in, against what they asked
  /// for. A credential grant releases it, this tab's own or another's
  /// ([signedInInAnotherTab]).
  void signedOutInAnotherTab() => _endHere();

  /// Ends the session in this tab with the latch up ([_unrevokedSignOut]),
  /// for an end that sends no revocation of this tab's. [endSessionHere] goes
  /// without it under a newer sign-in.
  ///
  /// The epoch moves for the same reason [signOut] moves it: a session read
  /// already in flight was asked before the end and must not land after it.
  void _endHere() {
    _sessionEpoch += 1;
    _unrevokedSignOut = true;
    _becomeUnauthenticated();
  }

  /// Already unauthenticated is not a new fact, and the stream is broadcast,
  /// so a repeat would publish an observable duplicate.
  void _becomeUnauthenticated() {
    if (_currentState is AuthStateUnauthenticated) return;
    _setState(const AuthStateUnauthenticated());
  }

  /// Counts another tab's sign-in as a credential grant here (#432).
  ///
  /// The other tab's grant replaced the shared cookie by name, which is the
  /// same fact [_reconcileCredentialGrant] acts on for this tab's own: the
  /// latch comes down, because the cookie it guarded against is no longer in
  /// the jar, and [_credentialGrants] moves, so a revocation of this tab's
  /// that fails afterwards does not latch over the new cookie (see
  /// [signOut]).
  ///
  /// Only the bookkeeping. The caller re-reads the session afterwards, and
  /// that read is what says whose cookie it is: the broadcast that led here
  /// names nobody.
  ///
  /// A provider return not yet announced here is dropped (#583): the cookie
  /// is the other tab's now, and what another tab did is not announced back.
  void signedInInAnotherTab() {
    _unrevokedSignOut = false;
    _credentialGrants += 1;
    _providerReturnUnannounced = false;
  }

  /// Discards this tab's sign-in read if one is out, because another tab's
  /// revocation cleared the cookie (#552). The sign-in then asks again
  /// ([_reconcileRead]).
  ///
  /// Only the bookkeeping, as in [signedInInAnotherTab]: the caller re-reads
  /// the session afterwards, and that read says whether this tab still has
  /// one. No latch goes up and no grant is counted. The message may be older
  /// than a sign-in this tab has made since.
  void cookieClearedInAnotherTab() => _cookieClears += 1;

  /// The in-memory session if there is one, otherwise `null` — never a
  /// network call (#284).
  ///
  /// This used to delegate to [getSession], which broke both halves of the
  /// contract's "pure read, no network call" clause: [getSession] takes a
  /// round trip and calls `_setState` on every outcome, so the documented
  /// pure read emitted on [watchAuthState] and could adopt a session before
  /// the caller had decided anything. It also cost a second full round trip
  /// on every cold-start session check, because `AuthBloc` calls this first
  /// as a cheap local *probe* — only to decide whether a restore budget
  /// applies — and then makes the real call. Paying a network request to
  /// decide whether to bound a network request is self-defeating.
  ///
  /// What remains is the contract's own in-memory clause: *"an in-memory
  /// authenticated session takes precedence and is returned as-is, so a
  /// signed-in caller is never told 'not authenticated' merely because the
  /// persisted expiry was never confirmed."* `AuthRepositoryImpl` has always
  /// implemented that; web's delegation obscured it. So this is the same
  /// rule, with web's persisted half simply empty.
  ///
  /// Empty is permanent for now, and that is the platform, not a gap:
  /// httpOnly cookies are opaque to Dart, so there is no *persisted* session
  /// material to read without asking the server. At cold start — before any
  /// [getSession] — this therefore returns null, which is the honest answer
  /// and the same one [restoreCachedSession] gives. The probe reads that as
  /// "no budget applies" and waits out the full attempt, which is the
  /// documented cost.
  ///
  /// If #144 lands a readable, non-httpOnly expiry-hint cookie, web gains a
  /// persisted signal too — though the better shape then is a narrowed
  /// interface method asking what the probe actually wants ("is a bounded
  /// check worthwhile?") rather than asking for a session.
  @override
  Future<AuthResponse?> getCachedSession() async => switch (_currentState) {
    AuthStateAuthenticated(:final session) => session,
    _ => null,
  };

  /// Always null: web never restores optimistically (#98).
  ///
  /// Not a stub awaiting an implementation — a statement about what the
  /// platform can know. Optimistic restore requires inspecting the session
  /// material offline to check it has a server-confirmed expiry that has
  /// not passed. The browser's httpOnly cookie is unreadable from Dart, so
  /// there is nothing to inspect: the only alternative would be trusting a
  /// separately persisted expiry as a proxy for a credential we cannot
  /// confirm still exists, which would let a cleared cookie present as a
  /// live session.
  ///
  /// The degenerate nature of the case makes this cheap to accept: web is
  /// same-origin with its BGE server, so a server unreachable enough to
  /// need offline restore is usually one that could not have served the app
  /// either. Web therefore keeps #37's retryable "can't reach the server"
  /// view at cold start. Revisiting this needs a readable non-httpOnly
  /// expiry hint from the server — tracked separately.
  @override
  Future<AuthResponse?> restoreCachedSession() async => null;

  /// Web provider sign-in (#583): posts the strategy's authorization endpoint,
  /// then leaves the page for the address the server answers with.
  ///
  /// The answer is classified on the start route's own terms, not a
  /// credential grant's. No credential is presented here, so a 403 is not a
  /// wrong password and a 409 is not a taken email. A 429 is a rate limit
  /// (#559). Any other refusal is worded by its envelope's `code`, as
  /// [_providerStartRefused] describes; one with no code, and a success that
  /// names no address to leave for, is the generic failure. Either way the
  /// page stays where it is.
  ///
  /// The request waits [providerStartReceiveTimeout] for its answer.
  ///
  /// A session that lands while the start request is out, such as another
  /// tab's sign-in, is the newer intent. The page stays, and the call throws
  /// [AuthSupersededException], so a start answered after it cannot take the
  /// page to the provider and replace that session with another.
  ///
  /// The server sends the browser back to the app's root with a return id
  /// this attempt chose ([providerSignInCallback]), and the page navigator
  /// keeps the same id in the marker. The page load that comes back is read
  /// as this attempt's return only when the two agree, so an address the
  /// user reaches by hand after giving up on the provider is not one.
  ///
  /// A page that leaves never sees this call complete. One that is still
  /// here [defaultPageLeaveGrace] later was stopped from leaving (Esc, or the
  /// browser's Stop), and the call completes with [ProviderSignInCancelled]
  /// so the screen comes back to rest. The marker stays: a navigation that was
  /// only slow still lands as a return.
  @override
  Future<ProviderSignInOutcome> signInWithProvider(
    OidcStrategy strategy,
  ) async {
    final providerSignIn = _providerSignIn;
    if (providerSignIn == null) {
      // The screen disables its provider buttons in this case, so reaching
      // here is a caller that skipped the check. Refused before any request.
      _log.warn(
        'Refusing to start a provider sign-in that is not available here',
        context: {'check': 'device'},
      );
      throw const AuthProviderSignInException(
        ProviderSignInFailureReason.generic,
        message: 'Provider sign-in is not available here.',
      );
    }

    final returnId = newProviderSignInReturnId();
    final callback = providerSignInCallback(returnId);
    // Before the first await: a session landing while the start is out must
    // move it (see [_credentialGrants], which another tab's sign-in moves as
    // well).
    final grantsAtStart = _credentialGrants;

    late final Response<String> response;
    try {
      // Relative, as every discovery path here is: this Dio's base URL is the
      // page origin. That is also why a relative callback is one the server's
      // origin check accepts, for a success and a failure alike.
      response = await _dio.post<String>(
        strategy.authorizationEndpoint,
        data: {
          'provider': strategy.providerId,
          'callbackURL': callback,
          'errorCallbackURL': callback,
        },
        options: _plainBody.copyWith(
          receiveTimeout: providerStartReceiveTimeout,
        ),
      );
    } on DioException catch (e) {
      throw _providerStartFailure(e);
    }

    final status = response.statusCode;
    if (status == HttpStatusCode.tooManyRequests) {
      throw rateLimitedFrom(response.headers);
    }
    if (!isAuthSuccessStatus(status)) {
      throw _providerStartRefused(status, response.data);
    }

    final (:address, :failedCheck) = await _providerAddress(response);
    if (address == null) {
      _log.warn(
        'The provider sign-in start named no address to leave for',
        context: {'check': failedCheck, 'status': status},
      );
      throw const AuthProviderSignInException(
        ProviderSignInFailureReason.generic,
        message: 'The server named no address for the provider sign-in.',
      );
    }

    // Nothing suspends between this check and the navigation.
    if (_credentialGrants != grantsAtStart) {
      _log.info(
        'A session arrived while the provider sign-in was starting; the page '
        'stays',
      );
      throw const AuthSupersededException(
        message:
            'A session arrived while the provider sign-in was starting, so '
            'the page stayed.',
      );
    }

    if (!_leavePageFor(providerSignIn, address, marker: returnId)) {
      throw const AuthProviderSignInException(
        ProviderSignInFailureReason.generic,
        message: 'The page could not leave for the sign-in provider.',
      );
    }

    _log.info('Left the page for the sign-in provider');
    await Future<void>.delayed(_pageLeaveGrace);
    _log.info('The page did not leave for the sign-in provider');
    return const ProviderSignInCancelled();
  }

  /// How long a page sent to the provider has to leave before
  /// [signInWithProvider] takes it for one the user stopped (#583).
  ///
  /// The page stays until the provider's page starts to arrive, so a slow
  /// provider keeps it up for a while. Past this the screen comes back to
  /// rest. A navigation that lands later still finishes the sign-in, and one
  /// pressed again in the meantime replaces it.
  static const Duration defaultPageLeaveGrace = Duration(seconds: 15);

  static const String _providerSignInContext = 'provider sign-in';

  /// How long the start request waits for its answer (#583).
  ///
  /// While a provider is down the server still lists it, and holds the start
  /// for up to ten seconds before answering that it is not available. The
  /// factory's receive timeout is that same ten seconds, too close to the
  /// wait to budget for it, so this one request gets the wait plus room for
  /// the server's own work and the transfer.
  ///
  /// In a browser the receive timeout is the one to raise, because the
  /// request has a body. The adapter stops its connect timer once the body is
  /// sent, and until the answer starts to arrive the request's deadline is
  /// the connect and receive timeouts together. A request with no body would
  /// need its connect timeout raised as well.
  static const Duration providerStartReceiveTimeout = Duration(seconds: 30);

  /// The address a 2xx start answer names, or the name of the check it
  /// failed: a body that is not a JSON object, a `url` that is missing or not
  /// a string, or one that is not an absolute http(s) address.
  ///
  /// `Uri.tryParse`, so an address that will not parse is a refusal rather
  /// than a raw `FormatException` (#181). Only the check's name is ever
  /// logged: the address carries the provider's `state`, and a failed
  /// decode's own message quotes the body it could not read.
  Future<({Uri? address, String? failedCheck})> _providerAddress(
    Response<String> response,
  ) async {
    final decoded = await decodeAuthBody(
      response.data,
      decode: _decodeJson,
      context: _providerSignInContext,
      status: response.statusCode,
    );
    final body = decoded.value;
    if (body is! Map<String, dynamic>) {
      return (address: null, failedCheck: 'body');
    }

    final url = body['url'];
    if (url is! String) return (address: null, failedCheck: 'url');

    final address = Uri.tryParse(url);
    if (address == null ||
        !(address.isScheme('https') || address.isScheme('http')) ||
        address.host.isEmpty) {
      return (address: null, failedCheck: 'address');
    }
    return (address: address, failedCheck: null);
  }

  /// Sets [marker] and sends the page to [address] through [bindings], for a
  /// sign-in (#583) or a link (#582). False when the browser refused.
  ///
  /// Neither the error nor its message is kept: a browser's refusal to
  /// navigate quotes the address it refused.
  bool _leavePageFor(
    WebProviderSignInBindings bindings,
    Uri address, {
    required String marker,
  }) {
    try {
      bindings.leavePageFor(address, marker);
      return true;
    } on Object catch (error) {
      _log.warn(
        'Could not leave the page for the sign-in provider',
        context: {'cause': error.runtimeType.toString()},
      );
      return false;
    }
  }

  /// A start request that threw. With a response attached (an injected Dio
  /// that throws on a non-2xx) it is classified as a resolved one is; without
  /// one, it is the transport failure it looks like.
  AuthException _providerStartFailure(DioException e) {
    final response = e.response;
    if (response == null) return mapAuthDioException(e, credentialGrant: false);
    if (response.statusCode == HttpStatusCode.tooManyRequests) {
      return rateLimitedFrom(response.headers);
    }
    return _providerStartRefused(response.statusCode, response.data);
  }

  /// A start the server refused, other than a 429.
  ///
  /// A refusal whose envelope carries a `code`, read under the same bound as
  /// every other rejection envelope, is worded by
  /// [ProviderSignInFailureReason.forCode]: a provider that is down answers a
  /// 404 `PROVIDER_NOT_FOUND` here (#583). A code outside that table, and a
  /// refusal with no readable code, is the generic failure. The credential
  /// grants' vocabulary is never read.
  AuthProviderSignInException _providerStartRefused(int? status, Object? body) {
    final code = authRejectionCode(body);
    _log.warn(
      'The server refused to start the provider sign-in',
      context: {'status': status, 'code': ?code},
    );
    return AuthProviderSignInException(
      code == null
          ? ProviderSignInFailureReason.generic
          : ProviderSignInFailureReason.forCode(code),
      code: code,
      message: 'The server refused to start the provider sign-in.',
    );
  }

  /// Available whenever the page can leave for a provider. No address check
  /// runs here: the server handles the cookie flow itself (#583).
  @override
  ProviderSignInAvailability get providerSignInAvailability =>
      _providerSignIn == null
      ? const ProviderSignInUnsupportedDevice()
      : const ProviderSignInAvailable();

  /// The refusal this page load came back with, once (#583).
  ///
  /// Once per repository. A page load builds one repository: the bootstrap
  /// builds another only after a failed attempt, whose scope nothing read.
  ///
  /// Never a link's return, whose refusal is [takeProviderLinkReturn]'s
  /// alone (#582).
  @override
  AuthProviderSignInException? takeProviderSignInReturn() {
    if (_providerReturnTaken) return null;
    _providerReturnTaken = true;

    final startupReturn = _providerSignIn?.startupReturn;
    if (startupReturn == null || startupReturn.linkProviderId != null) {
      return null;
    }
    final code = startupReturn.errorCode;
    if (code == null) return null;

    // Mapped by the code alone. `error_description` never reaches here.
    _log.warn(
      'The provider sign-in came back with an error',
      context: {'code': code},
    );
    return AuthProviderSignInException(
      ProviderSignInFailureReason.forCode(code),
      code: code,
    );
  }

  /// `list-accounts`, which the cookie authenticates (#582).
  @override
  Future<List<SignInMethod>> listSignInMethods() async {
    final response = await sendSignInMethodsRequest(
      (options) => _dio.get<String>(
        listSignInMethodsPath(_identity),
        options: options,
      ),
      options: _plainBody,
      context: 'listing sign-in methods',
    );
    return readSignInMethods(response, decode: _decodeJson);
  }

  /// Whenever the page can leave for a provider (#582).
  @override
  bool get providerLinkSupported => _providerSignIn != null;

  /// Web provider link (#582): posts `link-social`, then leaves the page for
  /// the address the server answers with, as [signInWithProvider] does.
  ///
  /// The server sends the browser back to [returnPath] carrying a return id
  /// this attempt chose ([providerLinkCallback]), for a success and a failure
  /// alike. The page navigator keeps the same id in a marker that records the
  /// link and its provider ([providerLinkMarker]), so the page load that
  /// comes back reads as this link's return, and never as a sign-in's. Its
  /// result goes to [takeProviderLinkReturn].
  ///
  /// A refusal is classified by [signInMethodsRefusal], as listing and
  /// unlinking are: a 429 is a rate limit, a refusal with a code is an
  /// [AuthProviderLinkException] worded by that code (a stale session answers
  /// 403 `PROVIDER_LINK_NEEDS_RECENT_SIGN_IN`), and one with no code is a
  /// server fault. A success that names no address to leave for is the
  /// generic failure. Either way the page stays where it is. The request
  /// waits [providerStartReceiveTimeout] for its answer, as a sign-in's start
  /// does.
  ///
  /// A link moves no session: it is no credential grant, and nothing is
  /// announced to the other tabs.
  ///
  /// The link the server starts belongs to the session that asked for it. A
  /// session change while the start request is out, a sign-in or a sign-out
  /// here or in another tab, or a session read that finds another user or
  /// none, is the newer intent: the page stays, and the call throws
  /// [AuthSupersededException], so the provider is never linked to an
  /// account this tab no longer shows. Unlike [signInWithProvider], a
  /// sign-out counts, because it ends the session the link was for.
  ///
  /// A page that leaves never sees this call complete. One that is still
  /// here [defaultPageLeaveGrace] later was stopped from leaving, and the
  /// call completes so the screen comes back to rest. The marker stays: a
  /// navigation that was only slow still lands as a return.
  @override
  Future<void> linkProvider(
    OidcStrategy strategy, {
    required String returnPath,
  }) async {
    final providerSignIn = _providerSignIn;
    if (providerSignIn == null) {
      // The screen disables Link in this case, so reaching here is a caller
      // that skipped [providerLinkSupported]. Refused before any request.
      _log.warn(
        'Refusing to start a provider link that is not available here',
        context: {'check': 'device'},
      );
      throw const AuthProviderLinkException(
        ProviderLinkFailureReason.generic,
        message: 'Linking a sign-in provider is not available here.',
      );
    }

    final returnId = newProviderSignInReturnId();
    final callback = providerLinkCallback(returnPath, returnId);
    // Before the first await, so that a session change while the start is
    // out moves one of them: a sign-in here or in another tab moves
    // [_credentialGrants], and a sign-out here or in another tab, or a
    // session ended in this tab only, moves [_sessionEpoch]. One ended with
    // a newer sign-in still to be read moves neither, and is left to the
    // third check below.
    final grantsAtStart = _credentialGrants;
    final epochAtStart = _sessionEpoch;
    // Neither counter moves for a session read that finds another user, or
    // none, without a broadcast: a session the server ended, or another
    // tab's sign-in read here before that tab announced it. The user this
    // tab shows is the third check, and the marker names them, so that the
    // return is theirs alone.
    final userAtStart = _shownUserId;
    if (userAtStart == null) {
      _log.info('No user is shown, so the provider link does not start');
      throw const AuthSupersededException(
        message: 'No user is signed in here, so the link did not start.',
      );
    }

    // Relative, as the sign-in's start is: this Dio's base URL is the page
    // origin, which is also why the server's origin check accepts a relative
    // callback.
    final response = await sendSignInMethodsRequest(
      (options) => _dio.post<String>(
        linkProviderPath(_identity),
        data: {
          'provider': strategy.providerId,
          'callbackURL': callback,
          'errorCallbackURL': callback,
        },
        options: options,
      ),
      options: _plainBody.copyWith(receiveTimeout: providerStartReceiveTimeout),
      context: 'linking a sign-in provider',
    );

    final (:address, :failedCheck) = await _providerAddress(response);
    if (address == null) {
      _log.warn(
        'The provider link start named no address to leave for',
        context: {'check': failedCheck, 'status': response.statusCode},
      );
      throw const AuthProviderLinkException(
        ProviderLinkFailureReason.generic,
        message: 'The server named no address for the provider link.',
      );
    }

    // Nothing suspends between this check and the navigation.
    if (_credentialGrants != grantsAtStart ||
        _sessionEpoch != epochAtStart ||
        _shownUserId != userAtStart) {
      _log.info(
        'The session changed while the provider link was starting; the page '
        'stays',
      );
      throw const AuthSupersededException(
        message:
            'The session changed while the provider link was starting, so '
            'the page stayed.',
      );
    }

    final marker = providerLinkMarker(
      strategy.providerId,
      returnId,
      userAtStart,
    );
    if (!_leavePageFor(providerSignIn, address, marker: marker)) {
      throw const AuthProviderLinkException(
        ProviderLinkFailureReason.generic,
        message: 'The page could not leave to link the sign-in provider.',
      );
    }

    _log.info('Left the page to link a sign-in provider');
    await Future<void>.delayed(_pageLeaveGrace);
    _log.info('The page did not leave to link a sign-in provider');
  }

  /// The user this tab shows as signed in, or null when it shows none.
  String? get _shownUserId => switch (_currentState) {
    AuthStateAuthenticated(:final session) => session.user.id,
    _ => null,
  };

  /// `unlink-account` with the row's id, which the cookie authenticates
  /// (#582).
  @override
  Future<void> unlinkSignInMethod(String id) async {
    await sendSignInMethodsRequest(
      (options) => _dio.post<String>(
        unlinkSignInMethodPath(_identity),
        data: {'accountId': id},
        options: options,
      ),
      options: _plainBody,
      context: 'unlinking a sign-in method',
    );
  }

  /// How the link this page load came back from ended, once (#582).
  ///
  /// Once per repository, as [takeProviderSignInReturn] is, and apart from
  /// it: neither take consumes the other's return, and a sign-in's return is
  /// never this one's. A refusal is mapped by its code alone, and an empty
  /// code is the generic failure.
  @override
  ProviderLinkReturn? takeProviderLinkReturn() {
    if (_providerLinkReturnTaken) return null;
    _providerLinkReturnTaken = true;

    final startupReturn = _providerSignIn?.startupReturn;
    final providerId = startupReturn?.linkProviderId;
    if (startupReturn == null || providerId == null) return null;

    final code = startupReturn.errorCode;
    if (code == null) {
      _log.info('The provider link came back linked');
      return ProviderLinkSucceeded(providerId);
    }

    // `error_description` never reaches here.
    _log.warn(
      'The provider link came back with an error',
      context: {'code': code},
    );
    return ProviderLinkFailed(
      providerId,
      AuthProviderLinkException(
        ProviderLinkFailureReason.forCode(code),
        code: code,
      ),
    );
  }

  @override
  Stream<AuthState> watchAuthState() {
    return replayThenForward(
      current: () => _currentState,
      updates: () => _stateController.stream,
    );
  }

  /// Moves to [session], recording the [grants] it was read under
  /// ([_grantsAtSession]). Every authenticated state is set here.
  void _adopt(AuthResponse session, {required int grants}) {
    _grantsAtSession = grants;
    _setState(AuthStateAuthenticated(session: session));
  }

  void _setState(AuthState next) {
    _currentState = next;
    _dropLinkReturnOnSessionChange(next);
    if (!_stateController.isClosed) _stateController.add(next);
  }

  /// Drops this page load's link return, untaken, once this tab shows
  /// anyone but the user who started the link (#582): no session, or a
  /// session for another user. The server linked the provider to the user
  /// the marker names ([providerLinkMarker]), so nobody else hears its
  /// result: not a user another tab signed in before the page came back, and
  /// not whoever signs in next on this page.
  ///
  /// Dropped once, it stays dropped. A return the screen has already taken
  /// is not affected.
  void _dropLinkReturnOnSessionChange(AuthState next) {
    if (_providerLinkReturnTaken) return;
    final linkUserId = _providerSignIn?.startupReturn?.linkUserId;
    if (linkUserId == null) return;
    final notTheirs = switch (next) {
      AuthStateAuthenticated(:final session) => session.user.id != linkUserId,
      AuthStateUnauthenticated() => true,
      _ => false,
    };
    if (!notTheirs) return;
    _providerLinkReturnTaken = true;
    _log.info(
      'Dropped the provider link return: this tab no longer shows the user '
      'who started it',
    );
  }

  void _announce(SessionChange change) {
    if (!_localChanges.isClosed) _localChanges.add(change);
  }

  /// Parses the grant envelope BetterAuth returns from sign-in / sign-up, or
  /// null when it cannot be read.
  ///
  /// The returned response never carries a token (#291). The browser holds
  /// the httpOnly cookie that actually authorises requests, so the
  /// credential in this envelope is one web has no use for. What the
  /// envelope is wanted for is the **user identity**: an authenticated state
  /// without a real `user.id` cannot activate the per-(server, user) scope
  /// (#135).
  ///
  /// Nullable on purpose, and this is where web has to diverge from native.
  /// Native needs the token — it persists it and every later request carries
  /// it — so an unreadable grant is genuinely fatal there. Here the grant is
  /// only ever a FALLBACK for an indeterminate reconcile: on the happy path
  /// [_reconcileCredentialGrant] adopts the confirmed session and discards
  /// this one untouched. Failing here would therefore reject sign-ins the
  /// session endpoint was about to confirm. Whether the sign-in stands is
  /// the reconcile's call, and the reconcile is the authority regardless.
  ///
  /// Nothing is adoptable for three shapes: no body, a body that will not
  /// parse, and BetterAuth's documented `token: null` envelope — a server
  /// that granted no session, which is not something to adopt on a reconcile
  /// that cannot reach the server to disagree.
  ///
  /// The third is a [_DeclinedGrant] and the other two an [_UnreadableGrant],
  /// because they mean different things. The envelope is the server's own
  /// statement that it declined to grant a session; a missing or unreadable
  /// body says nothing about why, so where no session follows it stays a
  /// server fault (#331).
  ///
  /// A fourth answer is read before any of them: BetterAuth's
  /// `twoFactorRedirect`, a [_TwoFactorGrant], which [signIn] ends on (#704).
  _Grant _readGrant(
    Map<String, dynamic>? data, {
    required int? status,
    required String context,
  }) {
    // Not logged here: [_requireGrantBody] is the only source of a null on
    // this path and has already said why, with more detail than this branch
    // could. A second record would double-count one event.
    if (data == null) return const _UnreadableGrant();

    // BetterAuth's two-factor hook answers a correct password with this flag
    // and no user (#704). Checked before the parse, so it is neither an
    // unreadable body nor, should it carry `token: null`, a declined grant.
    // The second step it asks for is #1121.
    if (data['twoFactorRedirect'] == true) return const _TwoFactorGrant();

    final AuthResponse granted;
    try {
      granted = AuthResponse.fromJson(data);
    } on Object catch (error, stackTrace) {
      // Native reaches straight for `response.data!` and lets a malformed
      // body escape as a raw parse error, which slips past every
      // `on AuthException` clause in AuthBloc and strands the form on
      // AuthLoading. Nothing raw leaves here.
      _log.warn(
        'Unreadable $context envelope; the session endpoint has to confirm '
        'this $context unaided',
        error: error,
        stackTrace: stackTrace,
        context: {'status': status},
      );
      return const _UnreadableGrant();
    }

    // BetterAuth's documented no-session envelope: `token: null`, returned
    // when email verification is required or `autoSignIn` is off. The
    // server accepted the credentials and deliberately granted no session,
    // so there is nothing here to adopt — decline it and let the reconcile
    // be the authority.
    //
    // Checked explicitly, and it has to be. This used to hold by accident:
    // `AuthResponse.token` was `required String`, so the envelope failed
    // inside `fromJson` and fell into the catch above. #291 made the field
    // nullable — the parse now SUCCEEDS, and without this check the
    // envelope would become an adoptable grant, signing in a user the
    // server had just declined to grant a session to on any reconcile that
    // could not reach the server to say otherwise.
    //
    // Checked AFTER the parse, not before it. A guard reading
    // `data['token']` directly cannot tell "the server granted no session"
    // from "this body is broken and happens to have no token key" — it
    // would file the second as the first and discard the parse error and
    // its stack trace, which is the only diagnostic either branch has.
    //
    // Forward hazard, tracked on backend#407: if the server stops vending
    // `token` to cookie clients, an absent token stops meaning "no session
    // granted" and this branch would decline every successful web sign-in
    // — losing the fallback that keeps a sign-in alive through an
    // indeterminate reconcile. The pre-emptive client release named there
    // has to give this check a different discriminator, not just make
    // `BgeSession.token` nullable.
    if (granted.token == null) {
      _log.warn(
        'No session granted on a successful $context; the session endpoint '
        'has to confirm this $context unaided',
        context: {'status': status},
      );
      return const _DeclinedGrant();
    }

    // The token in this envelope is the same live credential the session
    // endpoint vends, and web has no use for it either (#291) — keep the
    // user identity, which is the only part that makes a granted session
    // adoptable, and leave the credential behind.
    return _AdoptableGrant(
      AuthResponse(
        token: null,
        user: granted.user,
        expiresAt: granted.expiresAt,
      ),
    );
  }

  /// The failure for a 2xx credential grant that ends with no session: the
  /// server's own answer when it declined to grant one, and a server fault
  /// otherwise (#331).
  static AuthException _noSessionAfter(String context, _Grant grant) =>
      switch (grant) {
        // Unreachable for a two-factor grant: signIn ends before the
        // reconcile, and sign-up never gets this answer (#704).
        _DeclinedGrant() || _TwoFactorGrant() => AuthSessionNotGrantedException(
          message: 'The server accepted the $context but granted no session.',
        ),
        _AdoptableGrant() || _UnreadableGrant() => AuthServerException(
          message:
              'Authentication succeeded but the server reported no session '
              'during $context.',
        ),
      };

  /// Reconciles a freshly granted credential against the session endpoint.
  ///
  /// Native parity with `AuthRepositoryImpl._finalizeCredentialGrant`, minus
  /// its persistence half — web stores nothing, so there is no write to undo
  /// and no second epoch checkpoint.
  ///
  /// Three outcomes, and the distinction matters:
  ///
  /// - reconcile succeeds → adopt the confirmed session, which carries the
  ///   server's canonical expiry;
  /// - reconcile is **INDETERMINATE** (transport failure, 5xx) → keep the
  ///   granted session, or rethrow if the grant carried none.
  ///   Authentication genuinely happened and the browser already
  ///   holds the cookie proving it; failing here would report
  ///   "connection failed" for a sign-in that worked. The cost is an
  ///   unconfirmed expiry, which on web forfeits nothing — web never
  ///   restores optimistically ([restoreCachedSession] is unconditionally
  ///   null, #98), so there is no offline path that needed it;
  /// - reconcile returns a **DEFINITIVE** "no session" → the server accepted
  ///   the credential and then disowned the session. That is a server
  ///   contract violation, not a network condition, and it must not be
  ///   reported as success — unless the grant itself had declined a session,
  ///   in which case the reconcile only confirmed what the server said.
  Future<AuthResponse> _reconcileCredentialGrant(
    _Grant grant, {
    required String context,
  }) async {
    final granted = switch (grant) {
      _AdoptableGrant(:final session) => session,
      // A two-factor grant never reaches here (see signIn, #704).
      _DeclinedGrant() || _TwoFactorGrant() || _UnreadableGrant() => null,
    };

    // #348's release condition. Reaching here means the credential POST
    // returned a 2xx — `_requireGrantBody` never returns for anything else —
    // so the server has issued a fresh session cookie and the browser has
    // overwritten the stale one by name. A latch raised over a cookie that
    // is no longer in the jar would refuse session reads for the session the
    // user just created.
    //
    // The single funnel point: both `signIn` and `signUp` arrive here, and
    // neither can reach it without a grant the server accepted.
    // Gated on the grant actually CARRYING a session, because a 2xx alone
    // does not prove a replacement cookie. BetterAuth answers a
    // verification-required sign-up with 200, a null token and no
    // `Set-Cookie`, and an unreadable body says nothing either way. Counting
    // those as grants released the latch over the cookie a failed revocation
    // left live — and on a shared browser that cookie is the previous user's
    // session, handed to whoever signed up next.
    final replacedCookie = granted != null;
    if (replacedCookie) {
      _unrevokedSignOut = false;
      _credentialGrants += 1;
      // Every other tab's cookie is this one now (#432), and a provider
      // return not yet announced no longer describes it (#583).
      _announce(SessionChange.signedIn);
      _providerReturnUnannounced = false;
    }

    // #346's checkpoint, and a different question from [_sessionEpoch]
    // below: not "did a sign-out START after this?" but "did a revocation
    // COMPLETE while this reconcile was in flight?". If one did, its
    // `Set-Cookie: Max-Age=0` deleted the cookie this grant received —
    // deletion is by NAME — so the session read below describes a session
    // the browser can no longer authenticate.
    final revocationEpoch = _revocationEpoch;

    // Captured before the reconcile await, mirroring native's capture in
    // `_finalizeCredentialGrant`. Like native, it does not cover the
    // credential POST that preceded it — a deliberate bound, not an
    // oversight: every dispatcher of an `AuthSessionEndEvent` is either
    // unreachable while that POST is in flight or causally downstream of
    // it. The one UI dispatcher, of `AuthSignOutRequested`, is the home
    // menu's `sign_out` entry (`HomeMenuEntry` in `bge_app.dart`), reachable
    // only from the authenticated shell — and `AuthBloc._onSignIn` holds the
    // form on `AuthLoading` for the whole call, including the body decode
    // #352 added. The one programmatic dispatcher,
    // `_AuthScopeState._handleAuthenticated` (`bge_app.dart`), dispatches
    // `AuthSessionStartFailed` when `UserSessionScope.activate` fails, which
    // cannot happen until this reconcile has already emitted. (Web has
    // registered a `UserSessionScope` since #137; the bound above is what
    // holds, not its absence.)
    //
    // Widening the capture would therefore guard a race no caller can
    // produce, and it would guard it incompletely: the late credential
    // response sets a fresh cookie that Dart cannot clear, so honouring a
    // supersession there needs a second revocation POST, not an earlier
    // capture. Revisit if any screen ever offers sign-out over
    // `AuthLoading` — that, not this line, is what holds the bound.
    final epoch = _sessionEpoch;

    // Nothing proved a replacement cookie AND the latch is up, so the jar may
    // still hold the session that ended here. The read below is deliberately
    // unlatched, and it cannot tell that cookie from one this grant set — so
    // here it must not run at all. Adopting its answer would hand this caller
    // the PREVIOUS session (#348, the adoption half rather than the latch
    // half).
    //
    // Only this combination is refused. A no-session grant with no latch
    // raised still reads, and still ends at the `confirmed == null` throw
    // below, so nothing changes for an ordinary verification-required
    // sign-up. With no read to run, the envelope is the only answer there
    // is, so a grant the server declined surfaces as not granted — the same
    // answer native gives from the envelope alone (#331).
    if (!replacedCookie && _unrevokedSignOut) {
      _log.warn(
        'A 2xx $context carried no session while the latch over an ended '
        "session's cookie is up; refusing to reconcile against a cookie it "
        'did not replace',
      );
      throw _noSessionAfter(context, grant);
    }

    // After this grant's own count, so the read below does not trip over it.
    // Anything newer is another tab's sign-in (#432).
    final grantsAtReconcile = _credentialGrants;

    // Anything newer is another tab's revocation, heard of while the read
    // below was out (#552).
    final clearsAtReconcile = _cookieClears;

    final AuthResponse? confirmed;
    try {
      confirmed = await _reconcileRead(
        sessionEpoch: epoch,
        revocationEpoch: revocationEpoch,
      );
    } on AuthException catch (error, stackTrace) {
      if (epoch != _sessionEpoch || _revocationEpoch != revocationEpoch) {
        // The reconcile failed AND the sign-out won meanwhile: do not adopt
        // the granted session over the sign-out's teardown. Either half is
        // enough, and they cover different sign-outs — one that STARTED
        // after the capture above, or one already in flight when this grant
        // landed, whose revocation COMPLETED during the read.
        //
        // The second is the half [_sessionEpoch] structurally cannot see
        // here: that sign-out bumped it before this reconcile captured it,
        // so the capture reads equal for the whole window. It is also the
        // more damaging of the two, because keeping `granted` below would
        // assert an authenticated session over a cookie the revocation's
        // `Set-Cookie` has already deleted by name — #346 reached through
        // the indeterminate exit instead of the confirmed one.
        //
        // Unless another tab signed in after that sign-out and this tab has
        // already read it ([_readSince]).
        if (_readSince(grantsAtReconcile) case final session?) return session;
        throw const AuthSupersededException();
      }

      // Another tab's sign-in has replaced the cookie this grant set, so the
      // granted session no longer describes it (#432). The monitor's read
      // after that tab's broadcast says whose it is ([_readSince]).
      if (_credentialGrants != grantsAtReconcile) {
        if (_readSince(grantsAtReconcile) case final session?) return session;
        rethrow;
      }

      // The catch is deliberately broad and is NOT missing a classification
      // branch. Every definitive negative returns null rather than throwing
      // — #180 fixed that at the source in `_getSessionUnlatched` and
      // explicitly rejected adding a rethrow here — so anything arriving as an
      // exception is indeterminate by construction. That includes a 2xx whose
      // body cannot be read: "the response is definitively broken" is not "the
      // session is definitively absent", and only the second would license
      // failing a sign-in the server just accepted. #180 and the test named for
      // it in `web_auth_repository_impl_test.dart` pin that outcome. The native
      // twin's `_finalizeCredentialGrant` carries the full reasoning and the
      // conditions that would change it.
      //
      // Indeterminate reconcile and no adoptable grant ([_readGrant]):
      // nothing adoptable exists on either side. Surface the reconcile's own
      // failure rather than dressing it up as a server fault — it is what
      // actually went wrong, and its retryable copy is the honest thing to
      // show for a sign-in whose credentials the server accepted. A
      // synthesised stand-in would carry no real `user.id` and so could not
      // activate the per-(server, user) scope anyway (#135).
      //
      // A declined grant rethrows too, where native would call it not
      // granted. Here the reconcile, not the envelope, is the authority on
      // whether a session exists — backend#407's hazard is an envelope with
      // no token over a live cookie — so while it cannot answer, its own
      // retryable failure is the honest report (#331).
      if (granted == null) rethrow;

      // A sign-in that cannot be re-read after another tab's revocation
      // cleared the cookie keeps its grant too, until focus or a 401 finds
      // the cookie gone (#552).
      _log.warn(
        'Session reconcile after $context could not complete; keeping the '
        'granted session with an unconfirmed expiry',
        error: error,
        stackTrace: stackTrace,
      );
      _adopt(granted, grants: grantsAtReconcile);
      return granted;
    }

    if (confirmed == null) {
      // Null has two meanings and only one is the server's fault: the
      // reconcile's own epoch guard discards a response that resolved after
      // a sign-out and returns null. Blaming the server for the user's own
      // sign-out surfaced AuthFailureServer on the form (#146).
      //
      // The revocation half answers the same question for the sign-out that
      // was already in flight when this grant landed — the one
      // [_sessionEpoch] reads as equal here (see the catch above). The read
      // raced that revocation and lost, so an empty body is the user's own
      // sign-out too, not a server disowning the session it just issued.
      // Here too, a sign-in read since the sign-out is kept ([_readSince]).
      //
      // And so is an empty body after another tab's revocation cleared the
      // cookie this grant set (#552). A grant that did not prove it set one
      // keeps its own answer.
      if (epoch != _sessionEpoch ||
          _revocationEpoch != revocationEpoch ||
          (replacedCookie && _cookieClears != clearsAtReconcile)) {
        if (_readSince(grantsAtReconcile) case final session?) return session;
        throw const AuthSupersededException();
      }
      throw _noSessionAfter(context, grant);
    }

    // #346. A revocation completed while the read above was in
    // flight, so the cookie that read authenticated with has since been
    // deleted by name. Adopting `confirmed` would leave in-memory state
    // asserting a session over a cookie that no longer exists, and the next
    // request 401s — which is exactly #346, reached one round trip earlier
    // than the window [signOut] can settle for itself.
    //
    // The sign-out wins, as it does for every other supersession here
    // (#146). The successful read has already emitted authenticated, so the
    // state is corrected before the throw rather than left standing.
    if (_revocationEpoch != revocationEpoch) {
      _log.warn(
        'A sign-out revocation completed during the $context reconcile; its '
        'Set-Cookie deleted the cookie this grant received',
      );
      _setState(const AuthStateUnauthenticated());
      throw const AuthSupersededException();
    }

    // No epoch recheck here, unlike both failure branches above, and the
    // asymmetry is deliberate. Their window is a network round trip wide;
    // this one spans two adjacent microtasks — `getSession` emitted the
    // authenticated state synchronously and then returned, so the only way
    // to move the epoch in between is to observe that emission and call
    // [signOut] before this continuation resumes. Nothing can:
    // [watchAuthState] wraps the `sync: true` controller in
    // `replayThenForward`, whose delivery is asynchronous, so subscribers
    // are notified strictly AFTER an awaiting caller resumes. The
    // controller's synchrony never leaves this class, and it is pinned by a
    // test here and by the helper's own.
    //
    // A guard here would therefore be unreachable — the same reason the
    // dead `on DioException` 401 branch was removed rather than repaired
    // (#180). If [watchAuthState] ever delivers synchronously, that test
    // fails and this becomes a real window; fix it there, not by adding an
    // untestable check here.
    //
    // No _setState either: the successful getSession above already emitted
    // the authenticated state. Native repeats the emission; on web the
    // stream is broadcast, so repeating it would publish an observable
    // duplicate for no gain.
    return confirmed;
  }

  /// The session another tab's sign-in left this tab holding, if that
  /// sign-in landed after [grantsAtReconcile] and a read since has adopted
  /// its cookie (#432).
  ///
  /// A sign-in here whose reconcile cannot settle ends on it. `AuthBloc`
  /// mirrors the repository during a sign-in, so it already shows that
  /// session, and a failure or supersession would put the form back over
  /// it while the repository went on holding it.
  ///
  /// Another tab's sign-out leaves the state unauthenticated, and the epoch
  /// guard discards every read that left before it, so an authenticated
  /// state after one came from a read that left after it. Until that read
  /// lands, the caller's sign-out or failure stands.
  AuthResponse? _readSince(int grantsAtReconcile) {
    if (_credentialGrants == grantsAtReconcile) return null;
    return switch (_currentState) {
      AuthStateAuthenticated(:final session) => session,
      _ => null,
    };
  }

  /// The reconcile's session read, asked again for as long as another tab's
  /// sign-in overtakes it (#432), or its cleared cookie does (#552).
  ///
  /// The read carries a grant checkpoint, as [rereadSession]'s does. A read
  /// sent under this grant's cookie can land after another tab replaced it,
  /// and after this tab's monitor has already read the newer one; emitting
  /// it would put this tab back on a session the cookie no longer holds,
  /// with the monitor counting that state as read. Discarded, it is asked
  /// again, so the sign-in returns whoever the cookie now names.
  ///
  /// A read that left before another tab's revocation deleted the cookie is
  /// the same: it can land after the monitor has read that there is none. The
  /// message may also be older than this grant, so its own read decides, and
  /// a cookie still in the jar keeps the sign-in.
  ///
  /// Not asked again once a sign-out has moved either epoch: the reconcile's
  /// own checks below decide that case, as they did before.
  Future<AuthResponse?> _reconcileRead({
    required int sessionEpoch,
    required int revocationEpoch,
  }) async {
    while (true) {
      final grantsAtRead = _credentialGrants;
      final clearsAtRead = _cookieClears;
      bool overtaken() =>
          (_credentialGrants != grantsAtRead ||
              _cookieClears != clearsAtRead) &&
          sessionEpoch == _sessionEpoch &&
          revocationEpoch == _revocationEpoch;
      try {
        final confirmed = await _getSessionUnlatched(
          grantsAtEntry: grantsAtRead,
          clearsAtEntry: clearsAtRead,
        );
        if (confirmed != null || !overtaken()) return confirmed;
      } on AuthException {
        if (!overtaken()) rethrow;
      }
    }
  }

  /// Status-first validation of a credential grant, returning its decoded
  /// body — or **null** whenever that body cannot be read.
  ///
  /// The status still decides, and a rejection still throws. What an
  /// unreadable 2xx body does NOT do here is fail the sign-in, and that is the
  /// one place this deliberately diverges from the native twin (which throws)
  /// and from [_getSessionUnlatched] below (which also throws).
  ///
  /// The reason is web's, and [_readGrant] and [_reconcileCredentialGrant]
  /// are both already built on it: BetterAuth set the session cookie in **this
  /// response** and the browser has already stored it, so the grant envelope
  /// is a convenience and the reconcile is the authority. Declining an
  /// unreadable one costs an unconfirmed expiry; throwing on it would veto a
  /// sign-in that genuinely succeeded and whose credential is live — and the
  /// reconcile is about to settle the question either way. `_readGrant`
  /// already declines a body whose FIELDS are wrong; a body that is not JSON
  /// at all is the same situation reached one step earlier, and the two must
  /// not disagree.
  ///
  /// When the reconcile cannot settle it either, nothing is silently
  /// swallowed: [_reconcileCredentialGrant] rethrows the reconcile's own
  /// failure for exactly this `granted == null` case.
  Future<Map<String, dynamic>?> _requireGrantBody(
    Response<String> response, {
    required String context,
  }) async {
    final status = response.statusCode;

    // A REJECTION is settled from the status plus a bounded read of the raw
    // body, and never a full decode — see the native twin for the reasoning.
    // `assertAuthSuccess` never returns for a non-2xx.
    if (!isAuthSuccessStatus(status)) {
      assertAuthSuccess(
        status,
        response.data,
        headers: response.headers,
        context: context,
      );
    }

    // A 2xx: the body IS the payload, so it earns a real decode.
    final decoded = await decodeAuthBody(
      response.data,
      decode: _decodeJson,
      context: context,
      status: status,
    );

    // Re-run on the decoded body: the duplicate-email envelope is not
    // status-gated, and here the decode has already happened.
    assertAuthSuccess(
      status,
      decoded.value,
      headers: response.headers,
      context: context,
    );

    final failure = decoded.failure;
    if (failure != null) {
      _log.warn(
        'Unreadable $context body; the session endpoint has to confirm this '
        '$context unaided',
        error: failure,
        context: {'status': status},
      );
      return null;
    }

    // Every "nothing adoptable here" outcome is logged in THIS method, with
    // the reason that distinguishes it, and `_readGrant` no longer logs its
    // own null branch. It used to, and since its only callers hand it this
    // method's result, an unreadable body produced two warn records — the
    // second of them saying "No body on a successful $context" about a body
    // that was present and simply would not parse.
    final body = decoded.value;
    if (body == null) {
      _log.warn(
        'No body on a successful $context; the session endpoint has to '
        'confirm this $context unaided',
        context: {'status': status},
      );
      return null;
    }
    if (body is! Map<String, dynamic>) {
      _log.warn(
        'The $context body is not a JSON object; the session endpoint has to '
        'confirm this $context unaided',
        context: {'status': status},
      );
      return null;
    }
    return body;
  }

  /// Pins `responseType` so an **injected** Dio cannot put a non-`String` in
  /// the body.
  ///
  /// `DioMixin.fetch` forces `responseType` from `T`, but skips that entirely
  /// when the instance is already `bytes` or `stream`
  /// (`dio-5.11.0/lib/src/dio_mixin.dart:419-421`). `assureResponse` then
  /// casts a `Uint8List` to `String` and the `TypeError` escapes as
  /// `DioException(type: unknown)` with no response attached — the status gone
  /// before anything can classify it, which is #352's bug by another door.
  /// This class takes an arbitrary `Dio` by constructor, so the type argument
  /// alone is not enough (#360).
  ///
  /// A fresh instance per call: `Options` is mutable, and one shared across
  /// its call sites is a shared mutable default waiting to be edited. The
  /// email/password requests this class sends through `dio_network`'s
  /// `postSignIn` and `postSignUp` (#877) pin their own `_plainBody` there.
  ///
  /// Deliberately a twin of `AuthRepositoryImpl._plainBody` rather than a
  /// shared one: #278 shared the probe and the session-read rules but not
  /// this, and #360 rejected sharing the `Options` itself. Sharing whole
  /// requests, as #877 does, still gives each file its own getter.
  static Options get _plainBody => Options(responseType: ResponseType.plain);

  /// Tears down auth-state streaming, [localChanges] and
  /// [sessionReadsSettled]. Does not close the injected [Dio] — that is a
  /// shared per-server resource owned and disposed by the container.
  @override
  Future<void> onDispose() async {
    await _stateController.close();
    await _localChanges.close();
    await _readsSettledController.close();
  }
}

/// A credential grant as [WebAuthRepositoryImpl._readGrant] read it (#331).
sealed class _Grant {
  const _Grant();
}

/// A grant carrying a session to adopt should the reconcile not settle.
final class _AdoptableGrant extends _Grant {
  const _AdoptableGrant(this.session);

  final AuthResponse session;
}

/// BetterAuth's `token: null` envelope: the server's own statement that it
/// declined to grant a session.
final class _DeclinedGrant extends _Grant {
  const _DeclinedGrant();
}

/// No body, a body that would not parse, or one whose fields are wrong:
/// nothing adoptable, and nothing said about why.
final class _UnreadableGrant extends _Grant {
  const _UnreadableGrant();
}

/// BetterAuth's `twoFactorRedirect` answer: the password was right and the
/// account wants a second sign-in step, which this app does not offer yet
/// (#704; the step is #1121). It grants no session, so nothing is adoptable,
/// and [WebAuthRepositoryImpl.signIn] ends the sign-in before any reconcile.
final class _TwoFactorGrant extends _Grant {
  const _TwoFactorGrant();
}
