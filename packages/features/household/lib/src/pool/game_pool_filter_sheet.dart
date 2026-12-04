import 'package:flutter/material.dart';
import 'package:game_filters/game_filters.dart' show GameFilterChipLabel;
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/pool/game_pool_filter_keys.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// One choice a facet of the game pool's filter sheet offers: the id the
/// filter holds, and what the chip says.
typedef GamePoolFilterChoice = ({String id, String label});

/// Opens the game pool page's filters in a pop-up (#492): a [showBgePopup],
/// a bottom sheet in a compact window and a dialog from `medium` up, named
/// by its heading to a screen reader.
///
/// It opens on [initial] and applies each change as it is made, with no
/// Apply button: [onChanged] gets the whole filter after every edit, so the
/// list behind it is already narrowed when it closes. [owners] and
/// [platforms] are the choices, in the order offered.
Future<void> showGamePoolFilterSheet(
  BuildContext context, {
  required GamePoolFilter initial,
  required List<GamePoolFilterChoice> owners,
  required List<GamePoolFilterChoice> platforms,
  required ValueChanged<GamePoolFilter> onChanged,
}) => showBgePopup<void>(
  context,
  semanticLabel: HouseholdLocalizations.of(context).householdGamesFiltersTitle,
  builder: (_) => GamePoolFilterSheet(
    initial: initial,
    owners: owners,
    platforms: platforms,
    onChanged: onChanged,
  ),
);

/// What the game pool page's filter sheet holds (#492): an **Owner** section
/// of the members who own a game in the game pool, then a **Platform**
/// section of the platforms its games are on. Laid out and keyed as the
/// collection's filter sheet (`game_filters`), whose sheet is built for the
/// collection's own facets, and its chips wear that package's
/// [GameFilterChipLabel].
///
/// Each section ends in a switch that flips it to leave out what it
/// matches. The switch can be turned only while its section has something
/// chosen, and says why until then. A flip goes with its section's last
/// choice, so a choice made later never starts out flipped.
///
/// It keeps its own copy of the filter and reads nothing else while it is
/// open: nothing else changes the filter then, since the page's controls sit
/// under its barrier. [GamePoolFilter.query] is the page's own, carried
/// through as given.
class GamePoolFilterSheet extends StatefulWidget {
  const GamePoolFilterSheet({
    required this.initial,
    required this.owners,
    required this.platforms,
    required this.onChanged,
    super.key,
  });

  final GamePoolFilter initial;
  final List<GamePoolFilterChoice> owners;
  final List<GamePoolFilterChoice> platforms;
  final ValueChanged<GamePoolFilter> onChanged;

  @override
  State<GamePoolFilterSheet> createState() => _GamePoolFilterSheetState();
}

class _GamePoolFilterSheetState extends State<GamePoolFilterSheet> {
  /// The filter as this sheet last sent it. Each control changes this, not
  /// the filter as it stood at the last build, so two acting in one turn
  /// don't undo each other.
  late GamePoolFilter _filter;

  @override
  void initState() {
    super.initState();
    _filter = widget.initial;
  }

  void _edit(GamePoolFilter changed) {
    setState(() => _filter = changed);
    widget.onChanged(changed);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final tokens = BgeTokens.of(context);
    final filter = _filter;

    // As tall as its controls, scrolling once they outgrow the screen. As a
    // dialog it has no drag handle above the heading, so it makes the room
    // itself.
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        key: GamePoolFilterKeys.sheet,
        padding: EdgeInsets.only(
          left: tokens.spaceMd,
          top: BgePopupForm.maybeOf(context) == BgePopupForm.dialog
              ? tokens.spaceMd
              : 0,
          right: tokens.spaceMd,
          bottom: tokens.spaceLg,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    headingLevel: 2,
                    child: Text(
                      l10n.householdGamesFiltersTitle,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                ),
                TextButton(
                  key: GamePoolFilterKeys.clearAll,
                  onPressed: filter.inUseCount == 0
                      ? null
                      : () => _edit(filter.withoutChoices),
                  child: Text(l10n.householdGamesFiltersClearAll),
                ),
              ],
            ),
            const BgeGap.md(),
            _ChipSection(
              heading: l10n.householdGamesFilterOwner,
              chips: [
                for (final (:id, :label) in widget.owners)
                  FilterChip(
                    key: GamePoolFilterKeys.owner(id),
                    chipAnimationStyle: BgeMotion.chipAnimationStyleOf(context),
                    label: GameFilterChipLabel(label),
                    selected: filter.owners.contains(id),
                    onSelected: (on) =>
                        _edit(_filter.withOwner(id, chosen: on)),
                  ),
              ],
              exclude: _exclude(
                GamePoolFacet.owner,
                name: l10n.householdGamesFilterOwner,
                narrows: filter.owners.isNotEmpty,
                value: filter.excludeOwners,
                onChanged: (on) => _edit(_filter.edited(excludeOwners: on)),
              ),
            ),
            const BgeGap.lg(),
            _ChipSection(
              heading: l10n.householdGamesFilterPlatform,
              chips: [
                for (final (:id, :label) in widget.platforms)
                  FilterChip(
                    key: GamePoolFilterKeys.platform(id),
                    chipAnimationStyle: BgeMotion.chipAnimationStyleOf(context),
                    label: GameFilterChipLabel(label),
                    selected: filter.platforms.contains(id),
                    onSelected: (on) =>
                        _edit(_filter.withPlatform(id, chosen: on)),
                  ),
              ],
              exclude: _exclude(
                GamePoolFacet.platform,
                name: l10n.householdGamesFilterPlatform,
                narrows: filter.platforms.isNotEmpty,
                value: filter.excludePlatforms,
                onChanged: (on) => _edit(_filter.edited(excludePlatforms: on)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The switch ending [facet]'s section that leaves out what the section
  /// matches instead. It can be turned only while the section [narrows],
  /// and says why until then. A screen reader hears it named for its
  /// section by [name], since both read the same on screen.
  Widget _exclude(
    GamePoolFacet facet, {
    required String name,
    required bool narrows,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final l10n = HouseholdLocalizations.of(context);
    return BgeRowFocusRing(
      outsideSides: true,
      builder: (context, tile) => SwitchListTile(
        key: GamePoolFilterKeys.exclude(facet),
        focusNode: tile.focusNode,
        onFocusChange: tile.onFocusChange,
        contentPadding: EdgeInsets.zero,
        title: Text(
          l10n.householdGamesFilterExclude,
          semanticsLabel: l10n.householdGamesFilterExcludeNamed(name),
        ),
        subtitle: narrows
            ? null
            : Text(l10n.householdGamesFilterExcludeNothingChosen),
        value: value,
        onChanged: narrows ? onChanged : null,
      ),
    );
  }
}

/// One facet's choices under its heading: any number chosen, and none
/// chosen does not narrow. Its [exclude] switch comes last.
class _ChipSection extends StatelessWidget {
  const _ChipSection({
    required this.heading,
    required this.chips,
    required this.exclude,
  });

  final String heading;
  final List<Widget> chips;
  final Widget exclude;

  @override
  Widget build(BuildContext context) {
    final tokens = BgeTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          headingLevel: 3,
          child: Text(heading, style: Theme.of(context).textTheme.labelLarge),
        ),
        const BgeGap.sm(),
        Wrap(
          spacing: tokens.spaceSm,
          runSpacing: tokens.spaceSm,
          children: chips,
        ),
        exclude,
      ],
    );
  }
}
