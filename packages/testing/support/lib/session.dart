/// Test doubles for the user session: a `SessionLease` a screen suite ends by
/// hand, in place of the one `UserScopeHost` registers in each user-session
/// scope (#694), and the `SessionIdentityGuard`s that say whose session it is
/// from a script, when a test answers, or not at all (#587).
///
/// Needs `interfaces`, and `flutter_test` for the held guard and the matcher.
/// It needs no theme, so it is separate from `widgets.dart` (#354).
library;

export 'src/session/fake_session_lease.dart';
export 'src/session/held_session_guard.dart';
export 'src/session/scripted_session_guard.dart';
export 'src/session/session_not_confirmed.dart';
export 'src/session/throwing_session_guard.dart';
