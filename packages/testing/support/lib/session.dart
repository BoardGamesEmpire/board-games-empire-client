/// Test doubles for the user session: a `SessionLease` a screen suite ends by
/// hand, in place of the one `UserScopeHost` registers in each user-session
/// scope (#694), and a `SessionIdentityGuard` that says whose session it is
/// from a script (#587).
///
/// Needs only `interfaces`, which is pure Dart, so it is separate from
/// `widgets.dart` for the same reason `access.dart` is (#354).
library;

export 'src/session/fake_session_lease.dart';
export 'src/session/scripted_session_guard.dart';
