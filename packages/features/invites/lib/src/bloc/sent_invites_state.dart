import 'package:equatable/equatable.dart';
import 'package:invites/src/invite_answer.dart';
import 'package:invites/src/invites/sent_invite_filter.dart';
import 'package:models/domain.dart';

/// What the list of invites the viewer sent is showing (#487, #511).
sealed class SentInvitesState extends Equatable {
  const SentInvitesState();

  @override
  List<Object?> get props => [];
}

/// The list is being read from the server, under [filter].
final class SentInvitesLoading extends SentInvitesState {
  const SentInvitesLoading({this.filter = SentInviteFilter.openAndExpired});

  final SentInviteFilter filter;

  @override
  List<Object?> get props => [filter];
}

/// The read failed. Retryable. The server refuses this read only to an API
/// key, so a refusal is no different from any other failure here.
final class SentInvitesFailed extends SentInvitesState {
  const SentInvitesFailed();
}

/// The server's invites under [filter], of every kind, newest first. May
/// be empty.
final class SentInvitesReady extends SentInvitesState {
  const SentInvitesReady({
    required this.invites,
    required this.filter,
    required this.hasMore,
    required this.loadingMore,
    this.busy = const {},
    this.outcome,
  });

  final List<PartyInvite> invites;
  final SentInviteFilter filter;

  /// Whether the server has more rows past the ones shown.
  final bool hasMore;

  /// Whether the next page is being read.
  final bool loadingMore;

  /// Ids of the rows with a withdraw in flight.
  final Set<String> busy;

  /// What the last withdraw answered, until dismissed or replaced.
  final SentInvitesOutcome? outcome;

  @override
  List<Object?> get props => [
    invites,
    filter,
    hasMore,
    loadingMore,
    busy,
    outcome,
  ];
}

/// How the last withdraw ended, for the banner above the list.
final class SentInvitesOutcome extends Equatable {
  const SentInvitesOutcome({required this.result, this.error});

  final InviteAnswerResult result;

  /// What the withdraw failed with, for `inviteWithdrawMessage`. Null when
  /// it was done.
  final Object? error;

  @override
  List<Object?> get props => [result, error];
}
