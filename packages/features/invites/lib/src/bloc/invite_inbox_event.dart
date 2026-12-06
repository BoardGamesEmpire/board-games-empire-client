import 'package:equatable/equatable.dart';

import 'package:invites/src/invite_answer.dart';

/// Input to the invite inbox (#455, #511).
sealed class InviteInboxEvent extends Equatable {
  const InviteInboxEvent();

  @override
  List<Object?> get props => [];
}

/// Read the inbox again. The rows on screen stay while it runs.
final class InviteInboxLoadRequested extends InviteInboxEvent {
  const InviteInboxLoadRequested();
}

/// Read the next page and add it below the rows on screen.
final class InviteInboxMoreRequested extends InviteInboxEvent {
  const InviteInboxMoreRequested();
}

/// Answer the invite [inviteId] with [action]. An answer its invite doesn't
/// take (see `inviteAnswersFor`) is ignored.
final class InviteInboxAnswerRequested extends InviteInboxEvent {
  const InviteInboxAnswerRequested(this.action, this.inviteId);

  final InviteAnswer action;
  final String inviteId;

  @override
  List<Object?> get props => [action, inviteId];
}

/// The person closed the last answer's banner.
final class InviteInboxOutcomeDismissed extends InviteInboxEvent {
  const InviteInboxOutcomeDismissed();
}
