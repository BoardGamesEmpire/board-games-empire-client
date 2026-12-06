import 'package:equatable/equatable.dart';
import 'package:network_interface/network_interface.dart';

/// Input to an event's invites on its detail screen (#1119).
sealed class EventInvitesEvent extends Equatable {
  const EventInvitesEvent();

  @override
  List<Object?> get props => [];
}

/// Read the open invites again from the server. The rows on screen stay
/// while it runs. Ignored for a viewer who may not list them.
final class EventInvitesLoadRequested extends EventInvitesEvent {
  const EventInvitesLoadRequested();
}

/// Read the next page and add it below the rows on screen.
final class EventInvitesMoreRequested extends EventInvitesEvent {
  const EventInvitesMoreRequested();
}

/// Invite one person as [draft] says. [name] is the person the invite page
/// picked, for the outcome: a send that is refused or fails has no answer
/// to name them from.
final class EventInviteSendRequested extends EventInvitesEvent {
  const EventInviteSendRequested(this.draft, {required this.name});

  final EventInviteDraft draft;
  final String name;

  @override
  List<Object?> get props => [draft, name];
}

/// Cancel the open invite [inviteId], which someone else sent.
final class EventInviteRevokeRequested extends EventInvitesEvent {
  const EventInviteRevokeRequested(this.inviteId);

  final String inviteId;

  @override
  List<Object?> get props => [inviteId];
}

/// Take back the open invite [inviteId], which the viewer sent.
final class EventInviteWithdrawRequested extends EventInvitesEvent {
  const EventInviteWithdrawRequested(this.inviteId);

  final String inviteId;

  @override
  List<Object?> get props => [inviteId];
}

/// The person closed the last write's banner.
final class EventInvitesOutcomeDismissed extends EventInvitesEvent {
  const EventInvitesOutcomeDismissed();
}
