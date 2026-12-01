import 'package:equatable/equatable.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/dto.dart';

/// States for `AuthBloc` (#37).
///
/// Failures carry *kinds* (and diagnostic payloads excluded from
/// equality), never display strings — localization is the widget layer's
/// job, keeping the bloc free of any locale concern (#33; same convention
/// as `ServerOnboardingState`).
sealed class AuthBlocState extends Equatable {
  const AuthBlocState();

  @override
  List<Object?> get props => const [];
}

final class AuthInitial extends AuthBlocState {
  const AuthInitial();
}

/// An interactive auth operation (sign-in, register, sign-out) is in
/// flight. Rendered as inline progress by the auth form — distinct from
/// [AuthSessionCheckInProgress], which happens before any form is shown.
///
/// [providerId] names the provider whose sign-in is open, so the screen can
/// show which button was pressed (#583); null for every other operation.
final class AuthLoading extends AuthBlocState {
  const AuthLoading({this.providerId});

  final String? providerId;

  /// Whether what is running is a provider sign-in, rather than one of the
  /// forms' own submissions or a sign-out.
  bool get isProviderSignIn => providerId != null;

  @override
  List<Object?> get props => [providerId];
}

/// The startup session check (restore) is in flight (#37).
///
/// Distinct from [AuthLoading]: during the session check no form is on
/// screen — the auth gate renders the splash, continuous with the
/// bootstrap splash. Encoding the phase in the state keeps the gate a
/// pure function of bloc state (no widget-local restore latch).
final class AuthSessionCheckInProgress extends AuthBlocState {
  const AuthSessionCheckInProgress();
}

/// The user is in. [verification] says whether the server has confirmed
/// that on this run (#98).
///
/// Verification is a field rather than a sibling state because every
/// consumer's *routing* decision is identical for both values: the gate
/// shows content, the user-session scope activates, the router goes to
/// home. Only presentation differs. A separate sealed variant would force
/// every exhaustive switch to change for no behavioural gain, and invites
/// a consumer to forget that unverified still means authenticated.
///
/// [verification] participates in [props]. It must: an
/// `unverifiedOffline → verified` transition changes nothing else about
/// the state, so an equality that ignored it would make a successful
/// revalidation invisible — both to `BlocBuilder` and to
/// `AuthBloc.emit`, which skips emitting a state equal to the current
/// one.
final class AuthAuthenticated extends AuthBlocState {
  const AuthAuthenticated({
    required this.session,
    this.verification = SessionVerification.verified,
  });

  final AuthResponse session;

  /// Defaults to [SessionVerification.verified] — every construction site
  /// other than the offline-restore path reached this state through a
  /// server round trip.
  final SessionVerification verification;

  /// Whether this session came from local material the server has not yet
  /// confirmed (#98). The one bit the presentation layer needs; nothing
  /// else about routing or gating keys off it.
  bool get isUnverifiedOffline =>
      verification == SessionVerification.unverifiedOffline;

  @override
  List<Object?> get props => [session, verification];
}

/// No session. [cause] says whether the user asked for that (#142).
///
/// [cause] participates in [props], so two values differing only in cause
/// are different states. The bloc never emits one straight after the other
/// (its mirror and an overtaken sign-in check the type, and a sign-out
/// passes through [AuthLoading]), and the shell's session-end listener
/// checks the type as well, so a change of cause alone never re-runs
/// sign-out work.
final class AuthUnauthenticated extends AuthBlocState {
  const AuthUnauthenticated({this.cause = SignOutCause.sessionLost});

  final SignOutCause cause;

  @override
  List<Object?> get props => [cause];
}

/// Whether the user asked to be signed out (#142).
///
/// The shell keeps the unsent-changes notice on the sign-in screen for a
/// session the user didn't end, and lets a deliberate sign-out retire it.
/// This is how it tells the two apart. It is an auth fact, so the bloc
/// still knows nothing of the sync queue.
enum SignOutCause {
  /// The user asked to sign out, from the sign-out control.
  user,

  /// Anything the user didn't ask for: the server rejected the session, at
  /// startup, on revalidation or on any request; the app ended the session to
  /// recover from a failure; or there was no session to begin with. On web
  /// that recovery ends the session in this tab only (#541).
  ///
  /// The default, because the two ways of getting it wrong differ in cost.
  /// An emit site that forgets to say keeps a notice the user can read
  /// past. Defaulting to [user] would retire it, and their unsent changes
  /// would go unmentioned.
  sessionLost,
}

/// What kept the startup session check from completing (#396). Picks the
/// retry view's copy; the cause itself is never for display.
///
/// An enum rather than a sealed family: the gate and the bloc's log match
/// [AuthSessionCheckFailed] directly, and a switch over the kind is just as
/// exhaustive.
enum SessionCheckFailureKind {
  /// Nothing answered: an [AuthNetworkException], or the check's own
  /// `TimeoutException` when its budget ran out. The one kind whose advice
  /// is the connection.
  unreachable,

  /// The server answered and failed: an [AuthServerException] (a 5xx, a 2xx
  /// that isn't JSON, an unexpected status). Worth retrying shortly.
  serverFault,

  /// Something on this device: an [AuthLocalDecodeException], any other
  /// [AuthException], or a non-auth fault such as a locked keychain's
  /// `PlatformException`.
  unexpected,
}

/// The startup session check could not be completed AND no cached session
/// was eligible to enter on (#37, narrowed by #98).
///
/// Two things must both be true to land here, which makes this rarer than
/// it was before #98 — but not obsolete, which is why the retryable view
/// survives:
///
/// 1. The check was **indeterminate** — offline, timeout, 5xx, or an
///    unexpected fault such as a locked keychain. A rejection is never
///    indeterminate: the repository clears the material and returns null
///    for a 401, a 403, or BetterAuth's 200-with-null-body, all of which
///    yield [AuthUnauthenticated] and the sign-in form.
/// 2. No cached session qualified for optimistic entry — no session
///    material at all, an expiry the server never confirmed, a missing
///    user snapshot, a passed expiry, or a device clock that has moved
///    backwards.
///
/// The auth gate renders a retryable view whose copy follows [kind], never
/// the sign-in form — which would wrongly suggest the stored session was
/// rejected. Retry re-dispatches the session check.
final class AuthSessionCheckFailed extends AuthBlocState {
  const AuthSessionCheckFailed({
    required this.kind,
    this.cause,
    this.stackTrace,
  });

  /// What failed, which decides what the retry view tells the user (#396).
  /// The only field in equality.
  final SessionCheckFailureKind kind;

  /// The underlying error — retained for the feedback pipeline
  /// (logging/reporting), excluded from equality so tests can match on
  /// the state alone. Never for display.
  final Object? cause;

  /// The stack trace captured at the catch site (#100). Threaded through so
  /// the centralised error log in `AuthBloc.onTransition` has a trace for
  /// the bucket that needs it most — an unexpected non-auth fault (e.g. a
  /// locked keychain). Excluded from equality (diagnostic, not identity),
  /// same as [cause].
  final StackTrace? stackTrace;

  @override
  List<Object?> get props => [kind];
}

/// Signed out, with a reason to show on the form: why an interactive auth
/// operation (sign-in / register) failed, or why a session that was granted
/// could not start ([AuthFailureSessionNotStarted]). Each kind maps to one
/// localized message in the widget layer.
sealed class AuthOperationFailure extends AuthBlocState {
  const AuthOperationFailure();
}

/// Sign-in rejected: wrong email or password (a 401, or a 403 that gives no
/// other reason).
final class AuthFailureInvalidCredentials extends AuthOperationFailure {
  const AuthFailureInvalidCredentials();
}

/// Registration rejected: the email is already taken (409). Implies the
/// email field — the widget layer attaches the localized error there.
final class AuthFailureEmailAlreadyExists extends AuthOperationFailure {
  const AuthFailureEmailAlreadyExists();
}

/// Registration rejected: the server disables sign-up.
final class AuthFailureRegistrationDisabled extends AuthOperationFailure {
  const AuthFailureRegistrationDisabled();
}

/// Connectivity failure or timeout reaching the server.
final class AuthFailureNetwork extends AuthOperationFailure {
  const AuthFailureNetwork();
}

/// The server answered, and this device could not decode the reply — a
/// local, momentary fault (#357). Separate from [AuthFailureNetwork] so the
/// message does not send the user to check a connection that worked.
final class AuthFailureLocalDecode extends AuthOperationFailure {
  const AuthFailureLocalDecode([this.cause]);

  /// The exception behind it, carrying the platform's own error. Retained for
  /// the log, which has no other record of this fault on native, and excluded
  /// from equality like [AuthFailureServer.cause].
  final Object? cause;
}

/// The server accepted the credentials and granted no session — typically a
/// sign-up on a server that requires email verification (#331). An expected
/// outcome of its configuration, not a fault, and one a retry cannot change.
final class AuthFailureSessionNotGranted extends AuthOperationFailure {
  const AuthFailureSessionNotGranted();
}

/// The server signed the user in and this device could not store the session,
/// so the repository ended it (#726). The fault is the device's, perhaps a
/// full disk or a locked keychain, so the copy must not blame the server or
/// the password.
final class AuthFailureDeviceStorage extends AuthOperationFailure {
  const AuthFailureDeviceStorage();
}

/// Sign-in stopped: the password was right and the account has two-factor
/// turned on, and this app has no second step yet (#704; the step is #1121).
/// The copy must not suggest the password was wrong or the server failed.
final class AuthFailureTwoFactorRequired extends AuthOperationFailure {
  const AuthFailureTwoFactorRequired();
}

/// Sign-in refused: the server checked the credentials and wants the email
/// confirmed first (#394). Not a wrong password, so the copy must not send
/// the user to fix one.
final class AuthFailureEmailNotVerified extends AuthOperationFailure {
  const AuthFailureEmailNotVerified();
}

/// The server refused a sign-in or sign-up for coming too often (a 429, #559).
///
/// [retryAfter] is the wait the server asked for, when it said. Retrying is
/// the right move once it has passed, so this is its own kind rather than
/// [AuthFailureServer], whose copy says the server broke.
final class AuthFailureRateLimited extends AuthOperationFailure {
  const AuthFailureRateLimited([this.retryAfter]);

  final Duration? retryAfter;

  @override
  List<Object?> get props => [retryAfter];
}

/// A sign-in through a provider failed (#583).
///
/// Its own kind, not [AuthFailureServer]: the provider section shows it, the
/// email form does not, so exactly one surface shows a given failure.
final class AuthFailureProviderSignIn extends AuthOperationFailure {
  const AuthFailureProviderSignIn(this.reason, {this.retryAfter, this.cause});

  final ProviderSignInFailureReason reason;

  /// The wait the server asked for; only for
  /// [ProviderSignInFailureReason.rateLimited].
  final Duration? retryAfter;

  /// The exception behind it, for the log. Excluded from equality like
  /// [AuthFailureServer.cause], and never logged whole: it can carry the
  /// returned address.
  final Object? cause;

  @override
  List<Object?> get props => [reason, retryAfter];
}

/// The session could not be started in this tab, and ended in this tab only
/// (#541).
///
/// The one kind that answers no submit: the session was granted, here or in
/// another tab, and what failed is this tab's own start of it. It may be live
/// in another tab, so the copy must not say the user is signed out everywhere.
/// A session that ended everywhere lands on [AuthUnauthenticated] alone.
final class AuthFailureSessionNotStarted extends AuthOperationFailure {
  const AuthFailureSessionNotStarted();
}

/// Anything unanticipated (unexpected status, malformed body, …). The
/// original error is retained for the feedback pipeline, but excluded
/// from equality so tests can match on the state alone.
final class AuthFailureServer extends AuthOperationFailure {
  const AuthFailureServer([this.cause]);

  /// The [AuthException] behind it. Null for a raw throw the credential
  /// handlers' backstop landed: that one was reported through `addError`
  /// instead, and logged there (#726).
  final Object? cause;
}
