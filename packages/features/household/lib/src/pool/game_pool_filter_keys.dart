import 'package:flutter/widgets.dart';

/// The two things a household's game pool is filtered by (#492).
enum GamePoolFacet {
  /// The members who own a game.
  owner,

  /// The platforms a game is on.
  platform,
}

/// The keys on the game pool page's Filters button, its filter sheet's
/// controls and the chips naming the filters in use, for tests to find them
/// by (#492). Laid out as `GameFilterKeys` is, for the collection's sheet.
abstract final class GamePoolFilterKeys {
  /// The button that opens the sheet.
  static const Key button = Key('household_games.filters');

  /// The sheet's own scroll view.
  static const Key sheet = Key('household_games.filter_sheet');

  /// The sheet's Clear all button.
  static const Key clearAll = Key('household_games.filters_clear_all');

  /// The sheet's chip for the household member [memberId].
  static Key owner(String memberId) => Key('household_games.owner_$memberId');

  /// The sheet's chip for the platform [platformId].
  static Key platform(String platformId) =>
      Key('household_games.platform_$platformId');

  /// The switch under [facet]'s section that leaves out what it matches
  /// instead of keeping it.
  static Key exclude(GamePoolFacet facet) =>
      Key('household_games.exclude_${facet.name}');

  /// The chip for one filter in use: `owner_<memberId>` or
  /// `platform_<platformId>`.
  static Key inUse(String id) => Key('household_games.in_use_$id');
}
