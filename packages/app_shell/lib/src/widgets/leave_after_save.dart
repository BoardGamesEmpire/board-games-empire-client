import 'package:flutter/widgets.dart';
import 'package:interfaces/orchestration.dart';

/// Runs [leave], a form's way out after its save, only while [context]'s
/// route is the current one (#465) and [session], the lease the form was
/// opened under, is live (#928).
///
/// Pages animate, so a form the user has already left stays mounted for its
/// exit transition, and its save can answer inside it. A pop or replacement
/// from there acts on the top route, which by then is the screen beneath the
/// form. The save happened and the form still confirms it; only the way out
/// is dropped, since the user already took one. The DataGateway form holds
/// itself to the same rule (#458).
///
/// A user switch ends the session in the same turn that it routes away, but
/// the navigator rebuilds on the next frame, so the form's route is still
/// current when a save answers in between (#928). Its way out would then act
/// on the next account's stack: household create would put the previous
/// account's household on it. The lease says the session is over, whatever
/// the route says.
///
/// Pass the same lease the form's screen receives as its `session`, so the
/// screen and its way out ask one session.
void leaveIfCurrent(
  BuildContext context,
  SessionLease session,
  VoidCallback leave,
) {
  if ((ModalRoute.isCurrentOf(context) ?? true) && session.isLive) leave();
}
