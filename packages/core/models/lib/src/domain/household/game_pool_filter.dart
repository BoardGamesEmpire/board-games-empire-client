import 'package:meta/meta.dart';
import 'package:models/src/domain/household/game_pool_game.dart';

/// What a household's game pool is narrowed to on the device (#492).
///
/// [filterGamePool] applies it. A game is kept when its title contains
/// [query] and it passes the owner filter and the platform filter. Each of
/// those two names ids, and [excludeOwners] and [excludePlatforms] flip it to
/// keep the games the ids don't match, as the collection's filters flip.
/// Nothing chosen narrows nothing, flipped or not.
@immutable
final class GamePoolFilter {
  const GamePoolFilter({
    this.query = '',
    this.owners = const {},
    this.excludeOwners = false,
    this.platforms = const {},
    this.excludePlatforms = false,
  });

  /// Text the title contains, ignoring case.
  final String query;

  /// Household member ids ([GamePoolOwner.memberId]).
  final Set<String> owners;

  /// Whether [owners] keeps the games none of them owns.
  final bool excludeOwners;

  /// Platform ids ([GamePoolOwner.platformId]).
  final Set<String> platforms;

  /// Whether [platforms] keeps the games on none of them.
  final bool excludePlatforms;

  /// Whether this narrows nothing: no query and nothing chosen.
  bool get isEmpty => query.isEmpty && owners.isEmpty && platforms.isEmpty;

  /// How many filters are in use: one per owner and one per platform
  /// chosen, as many as the chips under the search field.
  int get inUseCount => owners.length + platforms.length;

  /// This filter with the parts given changed, and with each flip dropped
  /// whose facet is left with nothing chosen: a flip goes with its facet's
  /// last choice, so a choice made later never starts out flipped, as the
  /// collection's filters do (#715).
  GamePoolFilter edited({
    String? query,
    Set<String>? owners,
    bool? excludeOwners,
    Set<String>? platforms,
    bool? excludePlatforms,
  }) {
    final nextOwners = owners ?? this.owners;
    final nextPlatforms = platforms ?? this.platforms;
    return GamePoolFilter(
      query: query ?? this.query,
      owners: nextOwners,
      excludeOwners:
          nextOwners.isNotEmpty && (excludeOwners ?? this.excludeOwners),
      platforms: nextPlatforms,
      excludePlatforms:
          nextPlatforms.isNotEmpty &&
          (excludePlatforms ?? this.excludePlatforms),
    );
  }

  /// This filter with the owner [memberId] [chosen] or not, as [edited]
  /// makes it.
  GamePoolFilter withOwner(String memberId, {required bool chosen}) =>
      edited(owners: _toggled(owners, memberId, on: chosen));

  /// This filter with the platform [platformId] [chosen] or not, as [edited]
  /// makes it.
  GamePoolFilter withPlatform(String platformId, {required bool chosen}) =>
      edited(platforms: _toggled(platforms, platformId, on: chosen));

  /// This filter with every owner and platform choice cleared, and their
  /// flips with them. The search stays.
  GamePoolFilter get withoutChoices => GamePoolFilter(query: query);

  @override
  bool operator ==(Object other) =>
      other is GamePoolFilter &&
      other.query == query &&
      other.excludeOwners == excludeOwners &&
      other.excludePlatforms == excludePlatforms &&
      _sameIds(other.owners, owners) &&
      _sameIds(other.platforms, platforms);

  @override
  int get hashCode => Object.hash(
    query,
    excludeOwners,
    excludePlatforms,
    Object.hashAllUnordered(owners),
    Object.hashAllUnordered(platforms),
  );
}

bool _sameIds(Set<String> a, Set<String> b) =>
    a.length == b.length && a.containsAll(b);

/// [set] with [value] in it when [on], else without it.
Set<String> _toggled(Set<String> set, String value, {required bool on}) =>
    on ? {...set, value} : ({...set}..remove(value));

/// The games of [games] that [filter] keeps, in input order (#492).
///
/// A game is kept when all of these hold:
///
/// - Its title contains [GamePoolFilter.query], ignoring case.
/// - With [GamePoolFilter.owners] chosen, some owner's `memberId` is in it,
///   or, flipped, none is. A game with no owners has none, so a flipped
///   filter keeps it.
/// - With [GamePoolFilter.platforms] chosen, the same over the owners'
///   `platformId`s: a game on a platform for any one of its owners is on it.
///
/// Returns [games] itself when [filter] narrows nothing.
List<GamePoolGame> filterGamePool(
  List<GamePoolGame> games,
  GamePoolFilter filter,
) {
  if (filter.isEmpty) return games;

  final query = filter.query.toLowerCase();
  bool keeps(GamePoolGame game) {
    if (!game.title.toLowerCase().contains(query)) return false;
    if (filter.owners.isNotEmpty) {
      final owned = game.owners.any(
        (owner) => filter.owners.contains(owner.memberId),
      );
      if (owned == filter.excludeOwners) return false;
    }
    if (filter.platforms.isNotEmpty) {
      final onIt = game.owners.any(
        (owner) => filter.platforms.contains(owner.platformId),
      );
      if (onIt == filter.excludePlatforms) return false;
    }
    return true;
  }

  return games.where(keeps).toList(growable: false);
}
