import 'package:equatable/equatable.dart';
import 'package:models/domain.dart';

/// What the household detail screen is showing (#270).
///
/// Four states, where the list has three. The extra one is
/// [HouseholdDetailNotFound], and it is not an error: the repository
/// answering "no" is the documented contract of an id-addressed read, not
/// a fault. [HouseholdDetailError] is the read itself failing.
sealed class HouseholdDetailState extends Equatable {
  const HouseholdDetailState();

  @override
  List<Object?> get props => [];
}

/// Nothing to show yet. Either the cache has not answered, or it answered
/// without this household while a hydrate is still filling it (#270, the same
/// distinction #269 draws for the list).
final class HouseholdDetailLoading extends HouseholdDetailState {
  const HouseholdDetailLoading();
}

/// The household, as the cache currently holds it.
///
/// [members] is the roster as the cache holds it, ordered for display
/// (#304). Its length is [memberCount], since `Household` carries no count
/// and the server's is not cached. [currentUserId] says which row is the
/// user's own, and is null while that is unknown. [role] is the current
/// user's own, read off the same roster (#270) — null when their member row
/// carries no role binding, or when the row could not be identified at all.
///
/// [refreshFailed] says the last hydrate pass ended early, so this copy may
/// be stale. Orthogonal to everything else here: a household can be shown
/// and unverified at once, and the screen says both (#269's reasoning, applied
/// to one household).
///
/// [refreshing] says a pass **the user asked for** is running (#300) — not
/// merely that a pass is running, which the #302 triggers cause without anyone
/// asking.
final class HouseholdDetailReady extends HouseholdDetailState {
  const HouseholdDetailReady({
    required this.household,
    required this.members,
    this.currentUserId,
    this.refreshFailed = false,
    this.refreshing = false,
  });

  final Household household;
  final List<HouseholdMember> members;
  final String? currentUserId;
  final bool refreshFailed;
  final bool refreshing;

  int get memberCount => members.length;

  HouseholdRole? get role {
    final userId = currentUserId;
    if (userId == null) return null;
    return members.where((m) => m.userId == userId).firstOrNull?.role;
  }

  @override
  List<Object?> get props => [
    household,
    members,
    currentUserId,
    refreshFailed,
    refreshing,
  ];
}

/// No readable household at this id.
///
/// Deliberately one state for three causes — not cached, not a member,
/// tombstoned — because the repository deliberately makes them
/// indistinguishable, and a screen cannot un-merge what the gate merged.
/// Reached only once the hydrate has settled, so it is an answer rather
/// than an early guess.
///
/// [refreshFailed] qualifies it: the last pass to finish failed, so the
/// absence is unverified or may be out of date. The screen says "we
/// couldn't find it" and "we couldn't check" together rather than
/// presenting it as a settled one.
///
/// A retry is offered here too (#300) — this is the surface where asking again
/// is worth the most, since a household missing from a cache whose last pass
/// failed may well be on the server.
///
/// [refreshing] says a pass **the user asked for** is running, as on
/// [HouseholdDetailReady]. An absence no pass has confirmed seldom shows
/// it: once the pass reports `running`, #270's rule above turns this state
/// into [HouseholdDetailLoading], and that spinner is the feedback. An
/// absence an earlier pass confirmed is an answer, so it stays here while
/// the pass runs (#300), and [refreshFailed] stays with it until a pass
/// lands (#453). Without this flag a press there would show nothing, leave
/// the retry enabled, and drop a second press unseen.
final class HouseholdDetailNotFound extends HouseholdDetailState {
  const HouseholdDetailNotFound({
    this.refreshFailed = false,
    this.refreshing = false,
  });

  final bool refreshFailed;
  final bool refreshing;

  @override
  List<Object?> get props => [refreshFailed, refreshing];
}

/// The local read failed outright.
///
/// Same two ways in as the list's error state, for the same reasons: the
/// unauthenticated read the repository delivers as a stream **error**, and
/// a stream that **closes** on scope teardown before it ever emitted.
final class HouseholdDetailError extends HouseholdDetailState {
  const HouseholdDetailError({
    this.refreshing = false,
    this.recoverable = true,
  });

  /// A pass the user asked for is running, as on the other states, so the
  /// error's retry can say it is (#497).
  final bool refreshing;

  /// Whether a stream the page needs can still answer, so a refresh may
  /// clear the error. False once one has closed with its failure or without
  /// answering: nothing reopens it, so a retry would only return to this
  /// page.
  final bool recoverable;

  @override
  List<Object?> get props => [refreshing, recoverable];
}
