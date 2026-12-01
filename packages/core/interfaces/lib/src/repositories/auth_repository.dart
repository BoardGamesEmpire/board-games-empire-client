import 'package:interfaces/src/repositories/provider_link.dart';
import 'package:interfaces/src/repositories/provider_sign_in.dart';
import 'package:meta/meta.dart';
import 'package:models/domain.dart';
import 'package:models/dto.dart';

/// Per-server authentication repository.
///
/// Scoped to a single BGE server. All endpoint URLs are sourced from the
/// [ServerIdentity] injected at construction — never hardcoded.
///
/// Mobile/desktop: backed by `AuthRepositoryImpl` with `TokenStorageService`.
/// Web: backed by `WebAuthRepositoryImpl` using browser-managed httpOnly
/// cookies.
abstract class AuthRepository {
  /// Signs in with email and password.
  ///
  /// Throws [AuthInvalidCredentialsException] for a 401, or a 403 whose body
  /// carries no code it recognises.
  /// Throws [AuthEmailNotVerifiedException] for a 403 `EMAIL_NOT_VERIFIED`.
  /// Throws [AuthTwoFactorRequiredException] for BetterAuth's
  /// `twoFactorRedirect` answer, with nothing stored and no reconcile (#704).
  /// Throws [AuthNetworkException] for connectivity failures.
  /// Throws [AuthLocalDecodeException] when the server answered but this
  /// device could not decode the reply.
  /// Throws [AuthSessionNotGrantedException] when the grant itself declines
  /// a session — BetterAuth's `token: null` envelope.
  /// Throws [AuthDeviceStorageException] when the server granted a session and
  /// this device could not store it; the session is revoked best-effort.
  /// Throws [AuthServerException] for unexpected server errors, including a
  /// grant that carried a session the server then reports it does not have.
  ///
  /// A declined grant is reported as declined only when nothing contradicts
  /// it. An implementation that confirms the grant against the session
  /// endpoint (web) throws that check's own failure instead when the check
  /// cannot complete: until it answers, whether a session exists is
  /// undetermined.
  Future<AuthResponse> signIn({
    required String email,
    required String password,
  });

  /// Registers a new account and signs in.
  ///
  /// Throws [AuthRegistrationDisabledException] if registration is disabled:
  /// discovery says so, or the server refuses with a 403
  /// `REGISTRATION_DISABLED`.
  /// Throws [AuthEmailAlreadyExistsException] if the email is taken.
  /// Throws [AuthNetworkException] for connectivity failures.
  /// Throws [AuthLocalDecodeException] when the server answered but this
  /// device could not decode the reply.
  /// Throws [AuthSessionNotGrantedException] when the grant itself declines
  /// a session — BetterAuth's `token: null` envelope, which is how a server
  /// requiring email verification answers a sign-up.
  /// Throws [AuthDeviceStorageException] as on [signIn].
  /// Throws [AuthServerException] for unexpected server errors, including a
  /// grant that carried a session the server then reports it does not have.
  ///
  /// A declined grant is confirmed the same way as on [signIn].
  Future<AuthResponse> signUp({
    required String email,
    required String password,
    required String username,
    String? firstName,
    String? lastName,
  });

  /// Validates the current session with the server.
  ///
  /// Returns null only when the server gives a **definitive** negative — a
  /// 401, a 403, or BetterAuth's 200-with-null-body "no session" — in which
  /// case the in-memory state transitions to [AuthStateUnauthenticated] and
  /// the stored session material is cleared or, if its delete failed, durably
  /// refused: the next cold start will not restore it (#356). The remaining
  /// cases are that refusal failing to persist as well, and a refusal that
  /// persisted but cannot be read at the next start, which falls back to the
  /// keychain. The material can then be read at the next cold start, nothing
  /// is thrown, and only the log says so. Also returns null, without touching
  /// storage or state, when the caller signed out while the request was in
  /// flight: the newer intent wins.
  ///
  /// Throws (rather than returning null) whenever the answer is
  /// **indeterminate**: [AuthNetworkException] for transport failures,
  /// [AuthLocalDecodeException] for a 2xx this device could not decode, and
  /// [AuthServerException] for any other non-2xx. This split is what lets
  /// the bloc layer distinguish "the session is gone" (→ sign-in form) from
  /// "we could not check" (→ offline restore or the retry view, #37/#98).
  /// A null return for an indeterminate outcome would land the user on the
  /// sign-in form and wrongly imply the stored session was rejected.
  ///
  /// On success, updates the persisted expiry — the only path that produces
  /// a **server-confirmed** expiry (see [getCachedSession]).
  Future<AuthResponse?> getSession();

  /// Signs out and clears the local session.
  ///
  /// Best-effort server call. The repository's in-memory auth state
  /// ALWAYS transitions to [AuthStateUnauthenticated] — unconditionally,
  /// even when clearing the persisted session material fails. In that
  /// case an [AuthSignOutPersistenceException] is thrown, but only after
  /// the state transition has been observed by [watchAuthState], so the
  /// stream can never re-assert a session the user just ended (#37).
  ///
  /// ## The residual, which differs by platform (#348)
  ///
  /// This clause used to bound the residual to "the surviving token
  /// restoring a session on the next **cold start**, where sign-out can be
  /// repeated". That was true of one platform and one failure only, and
  /// #348 and #356 were both filed against it. What actually holds:
  ///
  /// **Where the credential is held locally** (native token storage): a
  /// failed clear leaves a WELL-FORMED payload behind, token and user snapshot
  /// included. A durable marker written ahead of the delete keeps the next
  /// cold start from restoring it, and that cold start retries the delete
  /// (#356). If the marker could not be written either, the next cold start
  /// can read the payload. That is bounded for a sign-out, which the user can
  /// simply repeat. It is not when the session was **rejected by the server**
  /// rather than ended by the user: there is then no action to repeat and no
  /// signal that anything failed.
  ///
  /// **Where the credential is a server-set cookie** (web): nothing local
  /// exists to clear, so the residual is not deferred to a cold start at
  /// all. A revocation the server did not accept leaves the cookie live for
  /// the rest of the process, reachable by any session read. An
  /// implementation in that position must refuse session reads until a
  /// credential grant replaces the cookie (#348) — an in-memory
  /// transition is not a teardown when the credential outlives it.
  ///
  /// In both cases the session survives **server-side** until it expires.
  /// No client-side clear ends it, and nothing here retries the revocation
  /// that would (#390).
  Future<void> signOut();

  /// Ends the session in this client, and leaves it to any other client of
  /// the same credential (#541).
  ///
  /// For a session this client was given and could not start. It is the same
  /// session another web tab may be working in, so ending it there too would
  /// answer one tab's failure by signing the user out of all of them.
  ///
  /// Where the credential is a cookie several tabs share (web): sends no
  /// request and tells no other tab, and answers [SessionEndScope.here]. The
  /// state is [AuthStateUnauthenticated] before this first awaits. The cookie
  /// is still live, so session reads are refused, and one already out is
  /// discarded, until a credential grant here or in another tab. One this
  /// client has heard of since it read the session that ended is that
  /// already: the cookie may be that grant's, so it is read, and the client
  /// moves to whatever session it finds. A page that loads again reads the
  /// cookie as any new page does. Never throws.
  ///
  /// Where this process holds the only session (native): a [signOut], so it
  /// reaches [AuthStateUnauthenticated] when that does and answers
  /// [SessionEndScope.everywhere]. Throws what [signOut] throws: an
  /// [AuthSignOutPersistenceException], after that transition.
  Future<SessionEndScope> endSessionHere();

  /// Returns the locally cached session without a network call, or null
  /// when there is no session this device can vouch for offline.
  ///
  /// A **pure read** — it never mutates the in-memory auth state. Use
  /// [restoreCachedSession] when the caller intends the cached session to
  /// become the process's working session.
  ///
  /// Non-null requires all of (#98):
  ///
  /// - session material is present and not latched away by a sign-out;
  /// - the expiry is **server-confirmed** — written by a successful
  ///   [getSession], never guessed at sign-in. An unconfirmed expiry is not
  ///   "unexpired", it is *unknown*, and unknown is not good enough to
  ///   enter the app on;
  /// - that expiry is in the future by the per-server `ClockService` —
  ///   expiry lives on the *server's* timeline, so it wants the
  ///   skew-corrected reading;
  /// - a persisted user snapshot exists (the per-(server, user) scope in
  ///   #135 cannot activate without a real user id);
  /// - the *device's* clock is not provably wrong — it has not moved
  ///   backwards past the moment the material was persisted. This one is
  ///   evaluated against the raw device clock, not the corrected one:
  ///   mixing the two makes a lagging device fail the check for a window
  ///   equal to its own skew after every successful [getSession].
  ///
  /// An in-memory authenticated session takes precedence and is returned
  /// as-is, so a signed-in caller is never told "not authenticated" merely
  /// because the persisted expiry was never confirmed.
  ///
  /// ## The purity clause binds every platform (#275)
  ///
  /// This used to carry a sanction of web delegating the whole method to
  /// [getSession], which contradicted the two clauses above: [getSession]
  /// takes a network call and mutates the in-memory auth state on every
  /// outcome. The sanction is gone and the clauses stand — a "pure read
  /// without a network call" means that everywhere.
  ///
  /// What differs by platform is only how much *persisted* material there
  /// is to read. Web has none: httpOnly cookies are opaque to Dart, so
  /// every bullet in the list above is vacuous there and only the in-memory
  /// clause has anything to return. That is a narrower answer, not a
  /// different contract.
  ///
  /// Null therefore keeps its documented meaning — "no session this device
  /// can vouch for offline" — which is **not** the same as "no session
  /// exists". A caller needing the server's answer must call [getSession].
  Future<AuthResponse?> getCachedSession();

  /// Attempts an optimistic offline restore (#98): reads the cached
  /// session per [getCachedSession] and, on success, **adopts it as the
  /// in-memory auth state** with [SessionVerification.unverifiedOffline],
  /// notifying [watchAuthState] and [currentAuthState].
  ///
  /// Adoption is the point, not a side effect. Everything downstream of
  /// the repository resolves the current user from the repository's own
  /// state — most importantly the user-scoped per-server repositories,
  /// which read [currentAuthState] lazily at call time (#128). A restore
  /// that left the repository reporting [AuthStateUnknown] would put the
  /// user on the home screen while every user-scoped read failed, which
  /// is precisely the offline case this exists to serve.
  ///
  /// Returns null and leaves the state untouched when no cached session
  /// qualifies. Never throws for an absent or ineligible session; a
  /// storage fault propagates.
  ///
  /// Implementations that cannot inspect their session material offline
  /// (web, whose cookie is opaque) return null unconditionally.
  Future<AuthResponse?> restoreCachedSession();

  /// Signs in through the sign-in provider [strategy] names (#583).
  ///
  /// Native: opens the provider in an in-app browser tab, checks what the tab
  /// returns, and exchanges the code for a session at the token endpoint the
  /// attempt recorded. Completes with [ProviderSignInCompleted], or with
  /// [ProviderSignInCancelled] when the user closes the tab. A second call
  /// replaces the first attempt, whether its tab is still open or its code is
  /// being exchanged: a late return from the first signs nobody in, and the
  /// first call throws [AuthSupersededException]. So does one that a
  /// sign-out, a password sign-in or a sign-up overtakes, and one whose
  /// repository is disposed, as removing its server or suspending it does.
  /// Switching servers only backgrounds the server and keeps its repository,
  /// so an attempt still open across a switch finishes on the server it
  /// started on, never on the one switched to. These checks hold until the
  /// grant is being stored. From there it is a credential grant like a
  /// password one, which only a sign-out supersedes.
  /// Web: posts to the strategy's authorization endpoint, then navigates the
  /// page to the URL the server answers with. The sign-in finishes on the
  /// page that loads when the provider sends the user back, and a failure is
  /// read there through [takeProviderSignInReturn], so a page that leaves
  /// never sees this call complete. One the user stops from leaving (Esc, or
  /// the browser's Stop) is still here a while later, and completes with
  /// [ProviderSignInCancelled]. A session that lands while the start request
  /// is out, such as another tab's sign-in, keeps the page where it is, and
  /// the call throws [AuthSupersededException].
  ///
  /// Throws [AuthProviderSignInException] when the provider or the server
  /// refuses, or when a return fails a check; its reason is mapped from the
  /// error code, never from text. Throws [AuthRateLimitedException] for a 429
  /// on the token exchange and [AuthNetworkException] for connectivity
  /// failures. Throws [AuthDeviceStorageException] as on [signIn].
  Future<ProviderSignInOutcome> signInWithProvider(OidcStrategy strategy);

  /// Whether this device can sign in through a provider on this server.
  ///
  /// Native: [ProviderSignInUnsupportedDevice] when no in-app browser tab
  /// exists; [ProviderSignInAddressMismatch] when discovery's issuer is not the
  /// address discovery was fetched from, once both are normalised (scheme and
  /// host case, default port, trailing slash); otherwise
  /// [ProviderSignInAvailable].
  /// Web: runs no address check, because the server handles the cookie flow
  /// itself. [ProviderSignInAvailable] whenever the page can leave for a
  /// provider, otherwise [ProviderSignInUnsupportedDevice].
  ProviderSignInAvailability get providerSignInAvailability;

  /// A failed provider return that arrived with this page load, or null.
  ///
  /// Web only: it is present only when this browser tab left the page for a
  /// provider and came back with an error. Take-once: the first call returns
  /// it and later calls return null, so a reload or a second reader never
  /// shows the same failure twice. Native always returns null, since a native
  /// return reaches [signInWithProvider] directly.
  AuthProviderSignInException? takeProviderSignInReturn();

  /// The sign-in methods the signed-in user has: a password row and one row
  /// per linked provider (#582).
  ///
  /// A plain session request to `list-accounts`: the bearer token on native,
  /// the cookie on web. Throws [AuthNetworkException] for connectivity
  /// failures and [AuthServerException] for a body it cannot read or a
  /// non-2xx with no code. A non-2xx with a code throws
  /// [AuthProviderLinkException]. A 429 throws [AuthRateLimitedException].
  Future<List<SignInMethod>> listSignInMethods();

  /// Whether this device can link a provider to the signed-in user.
  ///
  /// Native: false until #1029, because linking from the apps waits on the
  /// server.
  /// Web: true when the page can leave for a provider.
  bool get providerLinkSupported;

  /// Links the sign-in provider [strategy] names to the signed-in user.
  ///
  /// Native: throws [UnsupportedError] and sends nothing.
  /// Web: posts `link-social` with [returnPath] as the page to come back to,
  /// then navigates the page to the URL the server answers with. The link
  /// finishes on the page that loads when the provider sends the user back,
  /// and the result is read there through [takeProviderLinkReturn], so a page
  /// that leaves never sees this call complete. One the user stops from
  /// leaving (Esc, or the browser's Stop) is still here a while later, and
  /// completes normally after the page-leave grace. A link moves no session.
  /// A session change while the start request is out, a sign-in or a
  /// sign-out here or in another tab, keeps the page where it is, and the
  /// call throws [AuthSupersededException]: the link the server started
  /// belongs to the session that asked for it.
  ///
  /// Throws [AuthProviderLinkException] when the server refuses, its reason
  /// mapped from the error code, never from text. Throws
  /// [AuthRateLimitedException] for a 429 and [AuthNetworkException] for
  /// connectivity failures. Throws [AuthServerException] for a non-2xx with
  /// no code.
  /// Throws [AuthSupersededException] on web when the session changed while
  /// the start request was out, or no user is signed in here; the page
  /// stays.
  Future<void> linkProvider(
    OidcStrategy strategy, {
    required String returnPath,
  });

  /// Removes the sign-in method whose row [id] is given (#582).
  ///
  /// Takes [SignInMethod.id], the row's id, not the provider id. Posts to
  /// `unlink-account` with the same session auth as [listSignInMethods] (the
  /// bearer token on native, the cookie on web) and classifies a refusal the
  /// same way, so it throws the same exceptions. The last remaining row is
  /// refused as [ProviderLinkFailureReason.lastSignInMethod], and a session a
  /// day or more old as [ProviderLinkFailureReason.needsRecentSignIn].
  Future<void> unlinkSignInMethod(String id);

  /// The result of a link attempt that arrived with this page load, or null.
  ///
  /// Web only: it is present only when this browser tab left the page for a
  /// provider to link it and came back. Take-once: the first call returns it
  /// and later calls return null, so a reload or a second reader never shows
  /// the same result twice. It is only for the user who started the link:
  /// once this tab shows anyone else, or no one, it is dropped and never
  /// returned. Native always returns null, since a native link never leaves
  /// the app.
  ProviderLinkReturn? takeProviderLinkReturn();

  /// Stream of auth state changes. Replays current state on subscribe.
  Stream<AuthState> watchAuthState();

  /// Synchronous snapshot of the repository's in-memory auth state (#97)
  /// — the same value [watchAuthState] replays on subscribe.
  ///
  /// Exists for synchronous consumers that cannot await a stream, e.g.
  /// the feedback target resolver deciding per `submit`/`drain` whether
  /// the active server's transport is usable (the feedback endpoint
  /// requires an authenticated session), and the lazy current-user
  /// resolution in user-scoped per-server repositories (#128).
  /// Belt-and-braces: a session can still expire between this read and
  /// the request, which is why a 401 classifies as retryable rather than
  /// permanent. After an optimistic restore this reports
  /// [AuthStateAuthenticated] with
  /// [SessionVerification.unverifiedOffline] — authenticated as far as
  /// this device knows, unconfirmed by the server.
  AuthState get currentAuthState;
}

/// How far [AuthRepository.endSessionHere] ended the session (#541).
enum SessionEndScope {
  /// In this client only. Others using the same credential, such as another
  /// web tab, keep their session, and the credential is still live.
  here,

  /// Everywhere the credential was used: it was a full sign-out.
  everywhere,
}

/// How much the current session has been confirmed by the server (#98).
///
/// Deliberately a field on [AuthStateAuthenticated] rather than a separate
/// state: every consumer's *routing* decision is identical for both values
/// — the gate shows content, the user-session scope activates, the router
/// goes to home. Only presentation differs. A separate sealed variant
/// would force every exhaustive switch to change for no behavioural gain,
/// and invites a consumer to forget that unverified still means
/// authenticated.
enum SessionVerification {
  /// The server confirmed this session on this run — a sign-in, a
  /// sign-up, or a successful `getSession`.
  verified,

  /// Restored from local material without server confirmation because the
  /// server was unreachable (#98). The session is locally valid: present,
  /// with a server-confirmed expiry that has not passed. It is *not* proof
  /// the server still accepts it — that only arrives on revalidation.
  unverifiedOffline,
}

/// Sealed hierarchy of authentication states.
///
/// ## Value equality
///
/// All three variants implement value equality:
///
/// - [AuthStateUnknown] and [AuthStateUnauthenticated]: const-no-field
///   singletons. Dart canonicalises const constructors, so two
///   `const AuthStateUnknown()` literals are already the same
///   instance and identity equality works. The explicit
///   `==`/`hashCode` overrides defend the non-const construction
///   case (e.g. a caller writing `AuthStateUnknown()` without
///   `const`) so the type alone determines equality.
/// - [AuthStateAuthenticated]: compares by `session` (an `AuthResponse`
///   — a freezed model with built-in value equality) **and**
///   `verification`. The verification field MUST participate: a
///   `unverifiedOffline → verified` transition on the same session
///   changes nothing else about the state, so an equality that ignored
///   it would make the successful revalidation invisible to every
///   value-comparing consumer downstream (#98).
///
/// Value equality matters for `AuthRepositoryStateChanged` in the
/// bloc layer: that event extends Equatable with
/// `props = [repoState]`, and Equatable's equality only works correctly if
/// `repoState`'s own `==` is value-based. Without these overrides,
/// `AuthRepositoryStateChanged(AuthStateAuthenticated(s)) ==
/// AuthRepositoryStateChanged(AuthStateAuthenticated(s))` returned
/// false for freshly-constructed instances, breaking bloc-test
/// matchers like
/// `emits(AuthRepositoryStateChanged(
///   AuthStateAuthenticated(expectedSession)))`.
sealed class AuthState {
  const AuthState();
}

@immutable
final class AuthStateUnknown extends AuthState {
  const AuthStateUnknown();

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is AuthStateUnknown;

  @override
  int get hashCode => (AuthStateUnknown).hashCode;
}

@immutable
final class AuthStateAuthenticated extends AuthState {
  const AuthStateAuthenticated({
    required this.session,
    this.verification = SessionVerification.verified,
  });

  final AuthResponse session;

  /// Whether the server confirmed this session on this run (#98).
  /// Defaults to [SessionVerification.verified] — every pre-#98
  /// construction site reached this state through a server round trip.
  final SessionVerification verification;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is AuthStateAuthenticated &&
          other.session == session &&
          other.verification == verification);

  @override
  int get hashCode => Object.hash(runtimeType, session, verification);
}

@immutable
final class AuthStateUnauthenticated extends AuthState {
  const AuthStateUnauthenticated();

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is AuthStateUnauthenticated;

  @override
  int get hashCode => (AuthStateUnauthenticated).hashCode;
}

sealed class AuthException implements Exception {
  const AuthException({required this.message, this.cause});
  final String message;
  final Object? cause;

  @override
  // The subclass name is the intended text, and a literal per subclass
  // would change it.
  // ignore: no_runtimetype_tostring
  String toString() => '$runtimeType: $message';
}

final class AuthInvalidCredentialsException extends AuthException {
  const AuthInvalidCredentialsException({
    super.message = 'Invalid email or password.',
  });
}

final class AuthEmailAlreadyExistsException extends AuthException {
  const AuthEmailAlreadyExistsException({
    super.message = 'An account with this email already exists.',
  });
}

final class AuthRegistrationDisabledException extends AuthException {
  const AuthRegistrationDisabledException({
    super.message = 'Registration is currently disabled on this server.',
  });
}

/// The server checked the credentials and refused the sign-in because the
/// address isn't verified yet (#394).
///
/// BetterAuth sends this only on sign-in, and only after the password check
/// passes, so it is not a wrong password. A retry gets the same answer until
/// the user follows the link in their verification email.
final class AuthEmailNotVerifiedException extends AuthException {
  const AuthEmailNotVerifiedException({
    super.message = 'The server requires a verified email before signing in.',
  });
}

/// The server refused a credential grant because it was made too often (#559).
///
/// Classified on the 429 status alone: the body's `RATE_LIMITED` code confirms
/// it but is not required, since a proxy in front of the server can answer 429
/// with a different envelope. Definitive and not a fault of the credentials, so
/// it is neither [AuthInvalidCredentialsException] nor a server error: the
/// same request succeeds once [retryAfter] has passed.
final class AuthRateLimitedException extends AuthException {
  const AuthRateLimitedException({
    this.retryAfter,
    super.message = 'Too many attempts.',
  });

  /// From `X-Retry-After`; null when the header is missing or isn't a whole
  /// number of seconds.
  final Duration? retryAfter;
}

/// A sign-in through a sign-in provider was refused (#583).
///
/// [reason] is what the screen words; it comes from the wire [code] through
/// [ProviderSignInFailureReason.forCode], never from any text the provider or
/// server sent.
final class AuthProviderSignInException extends AuthException {
  const AuthProviderSignInException(
    this.reason, {
    this.code,
    super.message = 'The provider sign-in was refused.',
    super.cause,
  });

  final ProviderSignInFailureReason reason;

  /// The wire code, for logs only.
  final String? code;
}

/// A link or unlink refused by the server or by the provider (#582).
///
/// [reason] is what the screen words; it comes from the wire [code] through
/// [ProviderLinkFailureReason.forCode], never from any text the provider or
/// server sent.
final class AuthProviderLinkException extends AuthException {
  const AuthProviderLinkException(
    this.reason, {
    this.code,
    super.message = 'The provider link was refused.',
    super.cause,
  });

  final ProviderLinkFailureReason reason;

  /// The wire code, for logs only.
  final String? code;
}

/// Reads an `X-Retry-After` header as a whole number of seconds, or null when
/// it is missing, is anything but a run of digits, or is too large to hold.
///
/// Too large to hold means more seconds than a [Duration] can count, not only
/// more than an `int` can. A [Duration] counts microseconds in an `int`, so
/// past [_maxRetryAfterSeconds] it would wrap to a negative wait on the VM.
Duration? parseRetryAfter(String? header) {
  if (header == null || !RegExp(r'^\d+$').hasMatch(header)) return null;

  final seconds = int.tryParse(header);
  if (seconds == null || seconds > _maxRetryAfterSeconds) return null;
  return Duration(seconds: seconds);
}

/// The most whole seconds a [Duration] holds: the largest 64-bit `int`,
/// 9223372036854775807, counted in microseconds. Written out because the web
/// compiler cannot represent that `int` exactly.
const int _maxRetryAfterSeconds = 9223372036854;

/// Nothing answered: the request failed in transport — a timeout, a refused
/// connection, a cancellation — so there is no status to classify by.
///
/// **Indeterminate**, but not the only type that is. Indeterminate means this
/// client could not determine whether a session exists (#98):
/// [AuthRepository.getSession] throws [AuthServerException] and
/// [AuthLocalDecodeException] for outcomes it cannot settle too, and
/// `AuthBloc`'s restore treats every [AuthException] other than
/// [AuthInvalidCredentialsException] that way. What sets this one apart is
/// its advice — the connection is the thing to check — so a fault that did
/// reach the server does not belong here (#357).
final class AuthNetworkException extends AuthException {
  const AuthNetworkException({required super.message, super.cause});
}

/// The server answered with a 2xx, and this device could not perform the
/// decode of its body — in practice, the isolate a large body is parsed on
/// would not spawn under resource pressure (#357).
///
/// Local and momentary, so **indeterminate** and retryable: it says nothing
/// about the response or the session, and filing it as definitive would clear
/// stored credentials over a fault the server had no part in. Not an
/// [AuthNetworkException] either: the server was reached, so telling the user
/// to check their connection would point at the one part of the system that
/// demonstrably worked.
///
/// Distinct from a body that is not JSON, which is a statement about the
/// response and surfaces as [AuthServerException].
final class AuthLocalDecodeException extends AuthException {
  const AuthLocalDecodeException({required super.message, super.cause});
}

final class AuthServerException extends AuthException {
  const AuthServerException({
    required super.message,
    this.statusCode,
    super.cause,
  });
  final int? statusCode;
}

/// The server accepted the credentials and granted no session (#331).
///
/// BetterAuth answers a successful sign-up with `token: null` when the
/// server requires email verification or has `autoSignIn` off. On a
/// verification-required server it also answers a sign-up for an email that
/// is already registered the same way, deliberately, so that sign-up cannot
/// reveal who has an account. The response does not say which of these
/// happened, so this type names what the response says rather than why: it
/// asserts neither that an account was created nor that verification is the
/// reason.
///
/// Sign-in is guarded for the same envelope, but BetterAuth does not send it
/// there. BetterAuth refuses an unverified sign-in with a 403 instead, which
/// is [AuthEmailNotVerifiedException] (#394).
///
/// An expected outcome of the server's configuration, not a fault — and not
/// one a retry changes, since the same request gets the same answer.
final class AuthSessionNotGrantedException extends AuthException {
  const AuthSessionNotGrantedException({
    super.message =
        'The server accepted the credentials but granted no session.',
  });
}

/// The server granted a session and this device could not keep it (#726):
/// the grant's token could not be written to secure storage, or read back
/// for the reconcile that follows.
///
/// The fault is the device's (storage full, a keychain or keystore that
/// refused the write), not the server's or the credentials'. By the time this
/// is thrown the repository has cleared what it could and asked the server,
/// best-effort, to end the session it granted, so no live session is left
/// that nobody holds. [cause] carries the storage fault.
final class AuthDeviceStorageException extends AuthException {
  const AuthDeviceStorageException({
    super.message =
        'This device could not keep the session the server granted.',
    super.cause,
  });
}

/// The server checked the password and wants a second sign-in step, because
/// the account has two-factor turned on (#704).
///
/// BetterAuth's two-factor hook answers a password sign-in with
/// `twoFactorRedirect: true` and no user, and grants no usable session. This
/// app has no second step yet (#1121), so the sign-in ends here: nothing from
/// the answer is stored. Not a wrong password and not a server fault, and a
/// retry gets the same answer.
final class AuthTwoFactorRequiredException extends AuthException {
  const AuthTwoFactorRequiredException({
    super.message = 'This account needs a second sign-in step.',
  });
}

/// The operation was overtaken by a newer intent while it was in flight
/// (#146).
///
/// Thrown by [AuthRepository.signIn]/[AuthRepository.signUp] when a sign-out lands during
/// the credential grant's persist-and-reconcile window. The newer intent
/// won: state and storage already reflect the sign-out by the time this is
/// thrown. Also thrown by [AuthRepository.signInWithProvider] for an attempt
/// that something newer overtook before its grant was adopted (#583): a newer
/// attempt, a sign-out, a password sign-in or a sign-up, a disposal of its
/// repository, or on web a session that landed while its start request was
/// out. Nothing was stored for it. Thrown as well by
/// [AuthRepository.linkProvider] on web when the session changed while its
/// start request was out, before the page left (#582).
///
/// The repository's state already reflects the newer intent, and that may be
/// a session, not the unauthenticated surface: a password sign-in or another
/// tab's sign-in can be what overtook a provider attempt. So a caller keeps a
/// session it holds rather than returning to the sign-in screen. Nor is this a
/// server fault; the previous behavior reported it as an
/// [AuthServerException] "server disowned the session" contract violation,
/// which pointed a user's own sign-out at the server.
final class AuthSupersededException extends AuthException {
  const AuthSupersededException({
    super.message = 'The operation was superseded by a sign-out.',
  });
}

/// Sign-out could not clear the locally persisted session material (#37).
///
/// Thrown by [AuthRepository.signOut], and by [AuthRepository.endSessionHere]
/// where that is a sign-out, only AFTER the repository's in-memory auth state
/// has transitioned to [AuthStateUnauthenticated] — the sign-out is effective
/// for this process regardless, and [AuthRepository.watchAuthState] can never
/// re-assert the ended session.
/// The token and user snapshot stay on disk until a delete succeeds. The next
/// cold start refuses them and retries the delete (#356), unless the durable
/// marker could not be written either; then the session can be restored, and
/// signed out again. [cause] carries the underlying storage fault.
final class AuthSignOutPersistenceException extends AuthException {
  const AuthSignOutPersistenceException({
    super.message =
        'Signed out, but the stored session material could not be cleared.',
    super.cause,
  });
}
