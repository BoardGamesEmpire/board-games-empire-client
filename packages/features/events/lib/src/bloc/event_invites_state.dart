import 'package:equatable/equatable.dart';
import 'package:invites/invites.dart' show InviteAnswerResult;
import 'package:models/domain.dart';

/// What an event's invites show on its detail screen (#1119).
///
/// A send can be asked for in every state, so each carries [sending] and
/// the last write's [outcome]: a send over a list that hasn't loaded, or
/// that failed to, still reports how it went.
sealed class EventInvitesState extends Equatable {
  const EventInvitesState({this.sending = false, this.outcome});

  /// Whether a send is on its way.
  final bool sending;

  /// How the last send, revoke or withdraw ended, until dismissed or
  /// replaced.
  final EventInviteOutcome? outcome;

  @override
  List<Object?> get props => [sending, outcome];
}

/// The viewer may not list the event's invites, so none are read and no
/// section shows. Their sends still go, and report through [outcome].
final class EventInvitesHidden extends EventInvitesState {
  const EventInvitesHidden({super.sending, super.outcome});
}

/// The open invites are being read from the server.
final class EventInvitesLoading extends EventInvitesState {
  const EventInvitesLoading({super.sending, super.outcome});
}

/// The read failed or was refused. Retryable.
final class EventInvitesFailed extends EventInvitesState {
  const EventInvitesFailed({
    this.forbidden = false,
    super.sending,
    super.outcome,
  });

  /// Whether the server refused the read with 403: as far as it knows, the
  /// viewer may no longer list the invites, and the event as read, which
  /// says they may, is out of date.
  final bool forbidden;

  @override
  List<Object?> get props => [...super.props, forbidden];
}

/// The event's open and expired invites, newest first. May be empty.
final class EventInvitesReady extends EventInvitesState {
  const EventInvitesReady({
    required this.invites,
    required this.hasMore,
    required this.loadingMore,
    this.busy = const {},
    super.sending,
    super.outcome,
  });

  final List<PartyInvite> invites;

  /// Whether the server has more rows past the ones shown.
  final bool hasMore;

  /// Whether the next page is being read.
  final bool loadingMore;

  /// Ids of the rows with a revoke or withdraw in flight.
  final Set<String> busy;

  @override
  List<Object?> get props => [
    ...super.props,
    invites,
    hasMore,
    loadingMore,
    busy,
  ];
}

/// Which write an [EventInviteOutcome] reports.
enum EventInviteWrite { send, revoke, withdraw }

/// How a send, revoke or withdraw ended, for the banner on the event
/// screen.
final class EventInviteOutcome extends Equatable {
  const EventInviteOutcome({
    required this.write,
    required this.result,
    this.name,
    this.error,
    this.lostRole,
    this.rowGone = false,
  });

  final EventInviteWrite write;
  final InviteAnswerResult result;

  /// Who the invite is to: the person a send picked, or the name a revoked
  /// or withdrawn row showed. Null for a row that names nobody.
  final String? name;

  /// What the write failed with, for the banner's words. Null when it was
  /// done, and for a send the screen dropped before it went out, which is
  /// refused with no answer to word it from: [lostRole] words that one.
  final Object? error;

  /// On a send the screen dropped (`EventInviteSendDropped`), the role the
  /// viewer may no longer offer while they may still offer another. Null on
  /// a dropped send where they may offer none, and on every other outcome.
  final EventRole? lostRole;

  /// On a revoke or a withdraw the screen dropped (`EventInviteEndDropped`),
  /// whether only the row went, not the whole list. False on every other
  /// outcome.
  final bool rowGone;

  @override
  List<Object?> get props => [write, result, name, error, lostRole, rowGone];
}
