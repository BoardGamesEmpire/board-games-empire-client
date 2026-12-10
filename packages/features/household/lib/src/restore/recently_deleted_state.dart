import 'package:equatable/equatable.dart';
import 'package:flutter/foundation.dart';
import 'package:household/src/settings/household_restorer.dart';
import 'package:network_interface/network_interface.dart';

/// What the Recently deleted list is showing (#461).
sealed class RecentlyDeletedState extends Equatable {
  const RecentlyDeletedState();

  @override
  List<Object?> get props => [];
}

/// The list is being read from the server.
final class RecentlyDeletedLoading extends RecentlyDeletedState {
  const RecentlyDeletedLoading();
}

/// Nothing answered the read: no connection, or it timed out. Said as such,
/// never as an empty list, which would mean there is nothing to restore.
final class RecentlyDeletedOffline extends RecentlyDeletedState {
  const RecentlyDeletedOffline();
}

/// The server answered the read with an error. Retryable.
final class RecentlyDeletedFailed extends RecentlyDeletedState {
  const RecentlyDeletedFailed();
}

/// The deleted households the user can still restore, newest first, as the
/// server lists them. May be empty.
final class RecentlyDeletedReady extends RecentlyDeletedState {
  const RecentlyDeletedReady({
    required this.rows,
    required this.hasMore,
    required this.loadingMore,
    this.busy = const {},
    this.outcome,
  });

  final List<RestorableHousehold> rows;

  /// Whether the server has more rows past the ones shown.
  final bool hasMore;

  /// Whether the next page is being read.
  final bool loadingMore;

  /// Ids of the households whose restore is on its way.
  final Set<String> busy;

  /// How the last restore ended, until dismissed or replaced.
  final RecentlyDeletedOutcome? outcome;

  @override
  List<Object?> get props => [rows, hasMore, loadingMore, busy, outcome];
}

/// How a restore of the household called [name] ended (#461).
///
/// Each answer is a new outcome, equal only to itself, so the same answer
/// twice is still news: the banner that says it is made again, and its live
/// region heard again.
@immutable
final class RecentlyDeletedOutcome {
  const RecentlyDeletedOutcome({required this.result, required this.name});

  final HouseholdRestoreResult result;

  /// The household's name as its row showed it.
  final String name;
}
