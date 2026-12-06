import 'package:models/domain.dart';

/// Whether the viewer may withdraw [invite], a row of their sent list
/// (#487, #511).
///
/// The server binds the sent list to its sender, so every row is the
/// viewer's own, and it lets an inviter withdraw their own outstanding
/// invite whatever their role in its household or event now (#454). So
/// this reads the status alone, whatever the invite's kind: withdrawing
/// needs nothing but the invite, so one of a kind this app doesn't know can
/// still be taken back. A settled or expired invite can't be.
///
/// Approving your own household invite awaiting approval stays on that
/// household's invite list, so the sent list offers only this.
bool canWithdrawSentInvite(PartyInvite invite) => invite.status.isOutstanding;
