import 'package:equatable/equatable.dart';
import 'package:events/src/bloc/event_invites_state.dart' show EventInviteWrite;
import 'package:models/domain.dart' show EventRole;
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
  const EventInviteSendRequested(
    this.draft, {
    required this.name,
    this.offered,
  });

  final EventInviteDraft draft;
  final String name;

  /// The roles the viewer may offer as the send goes out, asked once the
  /// session is confirmed: a sync can cancel the event, or narrow the
  /// roles, while the check is out. A role no longer among them is not
  /// sent, as [EventInviteSendDropped] says. Null asks nothing.
  final List<EventRole> Function()? offered;

  @override
  List<Object?> get props => [draft, name];
}

/// The screen dropped a send before it went out: by the time the invite
/// page answered, the viewer could no longer offer what they picked.
/// Nothing is sent and nothing read. The outcome says so, so the person
/// hears why no invite went. [name] is the person the page picked.
///
/// Ignored while a send is on its way, whose own outcome is coming.
final class EventInviteSendDropped extends EventInvitesEvent {
  const EventInviteSendDropped({required this.name, required this.role});

  final String name;

  /// The role the page picked and the viewer may no longer offer, while
  /// they may still offer another: the banner names it, since the same
  /// person can still be invited with a role that is left. Null where the
  /// viewer may offer none any more, and so may not invite at all.
  final EventRole? role;

  @override
  List<Object?> get props => [name, role];
}

/// The screen dropped a revoke or a withdraw the viewer confirmed, because
/// the list it was asked from went while its dialog was open: a sync took
/// the invites from the viewer. Or, where [rowGone], only the row went: a
/// read the list took meanwhile left it out. Nothing is sent and nothing
/// read. The outcome says so, or a screen reader would hear nothing
/// happen. [name] is the name the row showed, null where it showed none.
final class EventInviteEndDropped extends EventInvitesEvent {
  const EventInviteEndDropped({
    required this.write,
    required this.name,
    this.rowGone = false,
  }) : assert(write != EventInviteWrite.send, 'a send drops as its own');

  final EventInviteWrite write;
  final String? name;
  final bool rowGone;

  @override
  List<Object?> get props => [write, name, rowGone];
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
