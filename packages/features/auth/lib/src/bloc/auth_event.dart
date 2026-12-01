import 'package:auth/src/bloc/auth_bloc_state.dart' show SignOutCause;
import 'package:equatable/equatable.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart' show OidcStrategy;
import 'package:observability/observability.dart';

sealed class AuthEvent extends Equatable {
  const AuthEvent();

  @override
  List<Object?> get props => [];
}

final class AuthSessionCheckRequested extends AuthEvent {
  const AuthSessionCheckRequested();
}

final class AuthSignInRequested extends AuthEvent {
  const AuthSignInRequested({required this.email, required this.password});
  final String email;
  final String password;

  @override
  List<Object?> get props => [email, password];

  /// Redacted stringification.
  ///
  /// [password] stays in [props] for equality (tests rely on full
  /// structural equality of events), but Equatable's default
  /// [toString] honours `EquatableConfig.stringify` — if a host
  /// app or test harness sets that flag, the password would leak
  /// into Bloc transition logs, observer output, and test-failure
  /// matcher diffs. Overriding [toString] here makes the leak
  /// impossible regardless of EquatableConfig.
  ///
  /// [email] is partially redacted via [Redaction.redactEmail] — first and
  /// last char of each dot-separated local-part segment is kept,
  /// middle is masked, domain is preserved. A debug reader can
  /// still correlate sign-in attempts by the same user (the
  /// pattern is deterministic) but doesn't see usable PII in
  /// plain.
  @override
  String toString() =>
      'AuthSignInRequested('
      'email: ${Redaction.redactEmail(email)}, '
      'password: <redacted>)';
}

final class AuthRegisterRequested extends AuthEvent {
  const AuthRegisterRequested({
    required this.email,
    required this.password,
    required this.username,
    this.firstName,
    this.lastName,
  });
  final String email;
  final String password;
  final String username;
  final String? firstName;
  final String? lastName;

  @override
  List<Object?> get props => [email, password, username, firstName, lastName];

  /// Redacted stringification — see [AuthSignInRequested.toString]
  /// for the rationale on the password and email redactions.
  ///
  /// [username], [firstName], and [lastName] are partially redacted
  /// via [Redaction.redactName] — first and last char preserved, middle
  /// masked. Null name fields render as the literal `null` so a
  /// debug reader can tell at a glance which optional fields were
  /// supplied. As with the email, the redaction is a debug-readability
  /// vs incidental-exposure compromise: a determined attacker
  /// correlating multiple events or combining with other context
  /// can still reverse short names, but the casual log or
  /// test-failure diff doesn't expose usable PII in plain.
  @override
  String toString() {
    // Locals for null-promotion inside the conditional expressions.
    final fn = firstName;
    final ln = lastName;
    return 'AuthRegisterRequested('
        'email: ${Redaction.redactEmail(email)}, '
        'password: <redacted>, '
        'username: ${Redaction.redactName(username)}, '
        'firstName: ${fn == null ? 'null' : Redaction.redactName(fn)}, '
        'lastName: ${ln == null ? 'null' : Redaction.redactName(ln)})';
  }
}

/// Ends this client's session.
///
/// One family, so one `droppable()` handler: whichever end is running, a
/// second of either kind is dropped (#541).
sealed class AuthSessionEndEvent extends AuthEvent {
  const AuthSessionEndEvent();

  /// Carried through to the `AuthUnauthenticated` this produces (#142).
  SignOutCause get cause;
}

/// The user asked to sign out.
final class AuthSignOutRequested extends AuthSessionEndEvent {
  const AuthSignOutRequested();

  @override
  SignOutCause get cause => SignOutCause.user;
}

/// The shell could not start the session this client was given: its
/// user-scope activation failed (#541).
///
/// Ends the session without ending it in any other web tab, where it may have
/// started fine. The user didn't ask for it, so the cause is
/// [SignOutCause.sessionLost] (#142).
final class AuthSessionStartFailed extends AuthSessionEndEvent {
  const AuthSessionStartFailed();

  @override
  SignOutCause get cause => SignOutCause.sessionLost;
}

/// Internal — re-checks a session that was entered without server
/// confirmation (#98).
///
/// Dispatched by `AuthBloc` when `ConnectivityService` reports that
/// connectivity has returned. Not a user-facing action: the handler no-ops
/// unless the current state is an `AuthAuthenticated` carrying
/// [SessionVerification.unverifiedOffline], so it is safe to fire
/// speculatively — which matters, because `watch()` replays the current
/// connectivity state to every new subscriber.
///
/// Deliberately distinct from [AuthSessionCheckRequested] rather than
/// reusing it. The startup check emits `AuthSessionCheckInProgress` and
/// owns the gate's splash; revalidation happens while the user is inside
/// the app and must not send them back to a splash to re-verify a session
/// they are actively using.
final class AuthSessionRevalidationRequested extends AuthEvent {
  const AuthSessionRevalidationRequested();
}

/// Internal — mirrors repository auth-stream changes into the bloc.
final class AuthRepositoryStateChanged extends AuthEvent {
  const AuthRepositoryStateChanged(this.repoState);
  final AuthState repoState;

  @override
  List<Object?> get props => [repoState];

  /// Type-only stringification.
  ///
  /// [repoState] can be [AuthStateAuthenticated] and carry a
  /// session token, refresh token, or user metadata; printing the
  /// full state via Equatable's stringify path (or any default
  /// `'$repoState'` interpolation) would leak credentials and PII
  /// into Bloc logs and test-failure output. The runtime type is
  /// the only part of this event worth surfacing in logs anyway —
  /// it tells you which transition just fired, which is what a
  /// reader of the trail actually needs.
  @override
  String toString() => 'AuthRepositoryStateChanged(${repoState.runtimeType})';
}

/// Retires an `AuthOperationFailure` that is no longer about anything the
/// user can still see.
///
/// The failure surface is an inline banner bound to bloc state (#191), so
/// unlike the SnackBar it replaced it does not fade on its own. Without
/// this, switching from sign-in to register left a credentials complaint
/// pinned above the registration form — the same defect
/// `ServerOnboardingFailureCleared` exists to prevent.
final class AuthFailureCleared extends AuthEvent {
  const AuthFailureCleared();
}

/// The user chose a sign-in provider (#583).
///
/// Dropped while another sign-in is in flight: a second provider tapped while
/// the browser is open must not start a second attempt.
final class AuthProviderSignInRequested extends AuthEvent {
  const AuthProviderSignInRequested(this.strategy);

  final OidcStrategy strategy;

  @override
  List<Object?> get props => [strategy];
}
