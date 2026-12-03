import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:hydration/hydration.dart';
import 'package:models/domain.dart';

/// Events of `HouseholdGamePoolBloc` (#492).
///
/// Two are the user's: [HouseholdGamePoolFilterChanged] and
/// [HouseholdGamePoolRetryRequested]. The rest exist because the bloc's
/// stream subscriptions have to land somewhere its handlers can emit from.
sealed class HouseholdGamePoolEvent extends Equatable {
  const HouseholdGamePoolEvent();

  @override
  List<Object?> get props => [];
}

/// The cache answered: the household's game pool, or null for one this
/// device has never read.
final class HouseholdGamePoolCacheUpdated extends HouseholdGamePoolEvent {
  const HouseholdGamePoolCacheUpdated(this.games);

  final List<GamePoolGame>? games;

  @override
  List<Object?> get props => [games];
}

/// The cache read failed.
final class HouseholdGamePoolCacheFailed extends HouseholdGamePoolEvent {
  const HouseholdGamePoolCacheFailed();
}

/// The cache stream ended, as it does when the session's scope closes.
final class HouseholdGamePoolCacheEnded extends HouseholdGamePoolEvent {
  const HouseholdGamePoolCacheEnded();
}

/// The household's game pool refresh reported a change.
final class HouseholdGamePoolHydrationUpdated extends HouseholdGamePoolEvent {
  const HouseholdGamePoolHydrationUpdated(this.hydration);

  final Hydration hydration;

  @override
  List<Object?> get props => [hydration];
}

/// The user changed the search or a filter: [filter] is the whole of it.
final class HouseholdGamePoolFilterChanged extends HouseholdGamePoolEvent {
  const HouseholdGamePoolFilterChanged(this.filter);

  final GamePoolFilter filter;

  @override
  List<Object?> get props => [filter];
}

/// The user asked for the game pool to be read again: from a retry, the
/// refresh button, or a pull.
///
/// [done] completes once the pass this request started, or the one it found
/// running, has ended, and at once where there is no pass to run. It never
/// completes with an error: a pull hands its future to the spinner, which
/// ends with the pass.
final class HouseholdGamePoolRetryRequested extends HouseholdGamePoolEvent {
  const HouseholdGamePoolRetryRequested({this.done});

  /// Completed when the pass ends. Not part of [props]: two requests are
  /// the same request, whoever waits on them.
  final Completer<void>? done;
}
