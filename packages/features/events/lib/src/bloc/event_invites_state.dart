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
  const EventInvitesFailed({super.sending, super.outcome});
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
  });

  final EventInviteWrite write;
  final InviteAnswerResult result;

  /// Who the invite is to: the person a send picked, or the name a revoked
  /// or withdrawn row showed. Null for a row that names nobody.
  final String? name;

  /// What the write failed with, for the banner's words. Null when it was
  /// done.
  final Object? error;

  @override
  List<Object?> get props => [write, result, name, error];
}
