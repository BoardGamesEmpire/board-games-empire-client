import 'package:equatable/equatable.dart';
import 'package:models/domain.dart';

/// A member the game pool page's Owner filter offers (#492): one who owns
/// a game in it.
typedef GamePoolMemberChoice = ({
  /// The household member's id, what [GamePoolFilter.owners] holds.
  String memberId,

  /// The member's user, which says whether the member is the viewer.
  String userId,

  /// The member's name, as [GamePoolOwner.name] gives it, or null.
  String? name,
});

/// A platform the game pool page's Platform filter offers (#492): one a
/// game in it is on.
typedef GamePoolPlatformChoice = ({
  /// What [GamePoolFilter.platforms] holds.
  String platformId,

  /// The platform's name, as the server sent it.
  String name,
});

/// What a household's game pool page shows (#492).
///
/// Every state carries [refreshing]: a pass the user asked for, by a retry,
/// the refresh button or a pull, can run whatever the page shows. A pass
/// nobody asked for, such as the one opening the page starts, is not
/// narrated.
sealed class HouseholdGamePoolState extends Equatable {
  const HouseholdGamePoolState({this.refreshing = false});

  /// A pass the user asked for is running.
  final bool refreshing;

  @override
  List<Object?> get props => [refreshing];
}

/// Nothing to show yet: the cache hasn't answered, or it holds no copy of
/// the game pool while a pass reads one.
final class HouseholdGamePoolLoading extends HouseholdGamePoolState {
  const HouseholdGamePoolLoading({super.refreshing});
}

/// This device holds no copy of the game pool and no pass is reading one:
/// there is no pass to run, the last one failed ([refreshFailed]), or it
/// found the household gone, which clears the copy.
final class HouseholdGamePoolNotLoaded extends HouseholdGamePoolState {
  const HouseholdGamePoolNotLoaded({
    this.refreshFailed = false,
    super.refreshing,
  });

  /// The last pass failed, so the copy is missing for want of a read.
  final bool refreshFailed;

  @override
  List<Object?> get props => [refreshFailed, refreshing];
}

/// The cache read failed, or the cache ended before it answered.
final class HouseholdGamePoolError extends HouseholdGamePoolState {
  const HouseholdGamePoolError({super.refreshing});
}

/// The household's game pool as this device holds it.
final class HouseholdGamePoolReady extends HouseholdGamePoolState {
  const HouseholdGamePoolReady({
    required this.games,
    required this.shown,
    required this.filter,
    required this.owners,
    required this.platforms,
    this.refreshFailed = false,
    super.refreshing,
  });

  /// Every game, in the server's order: by title, then by id. May be empty.
  final List<GamePoolGame> games;

  /// The games of [games] that [filter] keeps, in the same order.
  final List<GamePoolGame> shown;

  /// What the games are narrowed to. It outlasts each new copy.
  final GamePoolFilter filter;

  /// Each member who owns a game in [games], once, in the order they first
  /// appear.
  final List<GamePoolMemberChoice> owners;

  /// Each platform a game in [games] is on, once, by name.
  final List<GamePoolPlatformChoice> platforms;

  /// The last pass failed, so [games] may be out of date.
  final bool refreshFailed;

  @override
  List<Object?> get props => [
    games,
    shown,
    filter,
    owners,
    platforms,
    refreshFailed,
    refreshing,
  ];
}
