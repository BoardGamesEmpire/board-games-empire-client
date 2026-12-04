import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_filters/game_filters.dart' show InUseChip, InUseChips;
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/pool/game_pool_filter_keys.dart';
import 'package:household/src/pool/game_pool_filter_sheet.dart';
import 'package:household/src/pool/household_game_pool_bloc.dart';
import 'package:household/src/pool/household_game_pool_event.dart';
import 'package:household/src/pool/household_game_pool_state.dart';
import 'package:household/src/sync/household_game_pool_sync.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// A household's game pool (#492): every game its members share with it,
/// read-only, as this device last read it.
///
/// ## What it reads
///
/// The game pool as cached ([repository]), so it is there offline. Opening
/// the page starts a read through [sync], which replaces the cached copy
/// when it lands; the shell's offline strip is what says the device is
/// offline, and a read that fails says the copy may be out of date. Opened
/// from the household screen's Games entry, whose showing started a read,
/// the page's joins that one while it runs. The refresh button, a pull and
/// the banner's retry read it again. Without a
/// [sync] the page shows the cache, reads nothing and offers no refresh.
///
/// [householdId], [repository], [sync] and [currentUserId] are read once,
/// when the page is first built: a host keys the page on them instead.
///
/// ## The rows
///
/// One row per game, in the server's order, by title, with no sort or
/// grouping here: its picture, its title, and its owners as "Alex (Switch,
/// PC), Sam (Tabletop)", each member once, with every platform they have it
/// on. The viewer is "You". A row is content, not a control: the game pool
/// has no page per game yet.
///
/// ## Narrowing
///
/// A search field, then the Filters button and the chips of the filters in
/// use, then how many games are shown, as a live region. The Filters button
/// opens [GamePoolFilterSheet]: an Owner section of the members who own a
/// game here, the viewer first and then by name, and a Platform section of
/// the platforms the games are on, each with a switch that leaves out what
/// it matches instead. Applied as each changes, on the device. A new copy
/// landing keeps them, and the place the list is scrolled to.
///
/// ## States
///
/// A spinner while the first read runs; the rows; "No one shares games with
/// this household yet"; "No games match", with Clear filters; a first read
/// that failed, with Try again; and a cache that can't be read, with Try
/// again where a read can run and a way back where it can't. Over the rows
/// or the empty text, a failed read leaves a banner saying the copy may be
/// out of date, with its retry. The page builds the same tree online and
/// offline (docs/design/STYLE_GUIDE.md).
///
/// ## Where focus goes
///
/// - **Clear filters** leaves with the state it sits in, so its press,
///   however it came, hands focus to the Filters button, if focus is free
///   then; never to the emptied search field, whose focus would open the
///   on-screen keyboard.
/// - **A focused chip removed** goes to the chip in its place, else the one
///   before it; after the last, to the Filters button: the hand-off
///   [InUseChips] makes for every list of games narrowed this way (#715).
class HouseholdGamePoolScreen extends StatefulWidget {
  const HouseholdGamePoolScreen({
    required this.householdId,
    required this.repository,
    required this.currentUserId,
    this.sync,
    this.onBack,
    super.key,
  });

  /// Key on the first read's spinner.
  static const Key loadingKey = Key('household_games.loading');

  /// Key on the text saying no one shares games with the household.
  static const Key emptyKey = Key('household_games.empty');

  /// Key on the text saying the game pool hasn't been read yet.
  static const Key notLoadedKey = Key('household_games.not_loaded');

  /// Key on the search field.
  static const Key searchKey = Key('household_games.search');

  /// Key on the count of the games shown.
  static const Key countKey = Key('household_games.count');

  /// Key on Clear filters, where nothing matches.
  static const Key clearFiltersKey = Key('household_games.clear_filters');

  /// Key on the couldn't-refresh banner's retry.
  static const Key refreshRetryKey = Key('household_games.refresh_retry');

  /// Key on the app bar's refresh button.
  static const Key refreshButtonKey = Key('household_games.refresh_button');

  /// Key on the retry, or the way back, of a page with nothing to show: the
  /// first read failed, or the cache couldn't be read.
  static const Key errorRetryKey = Key('household_games.error_retry');

  /// Per-row key, on the wrapper around the row:
  /// `household_games.row_<gameId>`.
  static Key rowKey(String gameId) => Key('household_games.row_$gameId');

  /// The household whose game pool this is.
  final String householdId;

  /// The user-session game pool cache. Read-only here: the sync writes it.
  final HouseholdGamePoolRepository repository;

  /// Reads the game pool from the server, or null where this composition
  /// has none.
  final HouseholdGamePoolSync? sync;

  /// The signed-in user, whose own games say "You".
  final String currentUserId;

  /// Leaves the page, where the cache can't be read and nothing can be
  /// tried again. Null pops the route.
  final VoidCallback? onBack;

  @override
  State<HouseholdGamePoolScreen> createState() =>
      _HouseholdGamePoolScreenState();
}

class _HouseholdGamePoolScreenState extends State<HouseholdGamePoolScreen> {
  /// Key on the banner's sliver, the header's and the rows', so each keeps
  /// its element, and its controls their focus, as the others come and go.
  static const _bannerKey = ValueKey<String>('household_games.banner');
  static const _headerKey = ValueKey<String>('household_games.header');
  static const _rowsKey = ValueKey<String>('household_games.rows');

  late final HouseholdGamePoolBloc _bloc;

  /// The filter as this page last sent it. Each change is made to this, not
  /// to the bloc's state, which lags a change sent in the same turn.
  GamePoolFilter _filter = const GamePoolFilter();

  /// How many times the filters were cleared from outside the search field.
  /// Each builds the field afresh, empty.
  int _clears = 0;

  /// The Filters button's, which takes focus after the last chip and after
  /// Clear filters.
  final _filtersFocus = FocusNode(debugLabel: 'Game pool filters');

  /// Clear filters', in the state that says nothing matches.
  final _clearFocus = FocusNode(debugLabel: 'Game pool clear filters');

  /// Every member and platform seen in the game pool, so a chip whose
  /// choice has since left it keeps its name.
  final _seenOwners = <String, GamePoolMemberChoice>{};
  final _seenPlatforms = <String, String>{};

  @override
  void initState() {
    super.initState();
    final sync = widget.sync;
    final householdId = widget.householdId;
    final repository = widget.repository;
    // Before the bloc subscribes to the status, so the reading it replays
    // already says a read is running.
    if (sync != null) unawaited(sync.refresh(householdId));
    _bloc = HouseholdGamePoolBloc(
      games: () => repository.watchGamePool(householdId),
      hydration: sync?.watch(householdId),
      onRetry: sync == null ? null : () => sync.refresh(householdId),
    );
  }

  @override
  void dispose() {
    unawaited(_bloc.close());
    _filtersFocus.dispose();
    _clearFocus.dispose();
    super.dispose();
  }

  void _setFilter(GamePoolFilter filter) {
    if (filter == _filter) return;
    setState(() => _filter = filter);
    _bloc.add(HouseholdGamePoolFilterChanged(filter));
  }

  /// Clears the search and the filters, from Clear filters, which leaves
  /// with the state it sits in: the field is emptied, and focus handed to
  /// the Filters button, if focus is free then ([focusIsFree], with Clear
  /// filters counting as free if it held focus at the press). Never to the
  /// search field: focus put on a text field opens the on-screen keyboard,
  /// over the games the user asked to see.
  void _clearFilters() {
    final held = _clearFocus.hasFocus ? _clearFocus : null;
    setState(() => _clears++);
    _setFilter(const GamePoolFilter());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !focusIsFree(context, untouched: held)) return;
      _filtersFocus.requestFocus();
    });
  }

  Future<void> _refresh() {
    final done = Completer<void>();
    _bloc.add(HouseholdGamePoolRetryRequested(done: done));
    return done.future;
  }

  /// What the page calls the member who is [userId] and called [name]:
  /// "You", their name, or "A member".
  String _ownerLabel(
    HouseholdLocalizations l10n, {
    required String userId,
    required String? name,
  }) => userId == widget.currentUserId
      ? l10n.householdGamesOwnerYou
      : name ?? l10n.householdGamesOwnerUnnamed;

  /// The Owner choices: the viewer first, then by name.
  List<GamePoolFilterChoice> _ownerChoices(
    HouseholdLocalizations l10n,
    List<GamePoolMemberChoice> owners,
  ) {
    final mine = [
      for (final owner in owners)
        if (owner.userId == widget.currentUserId) owner,
    ];
    final others =
        [
          for (final owner in owners)
            if (owner.userId != widget.currentUserId) owner,
        ]..sort((a, b) {
          final byName = _ownerLabel(l10n, userId: a.userId, name: a.name)
              .toLowerCase()
              .compareTo(
                _ownerLabel(l10n, userId: b.userId, name: b.name).toLowerCase(),
              );
          return byName != 0 ? byName : a.memberId.compareTo(b.memberId);
        });
    return [
      for (final owner in [...mine, ...others])
        (
          id: owner.memberId,
          label: _ownerLabel(l10n, userId: owner.userId, name: owner.name),
        ),
    ];
  }

  /// [game]'s owners as one line: each member once, in the server's order,
  /// with the platforms they have it on.
  String _ownersLine(HouseholdLocalizations l10n, GamePoolGame game) {
    final byMember = <String, ({String label, List<String> platforms})>{};
    for (final owner in game.owners) {
      final entry = byMember.putIfAbsent(
        owner.memberId,
        () => (
          label: _ownerLabel(l10n, userId: owner.userId, name: owner.name),
          platforms: <String>[],
        ),
      );
      if (!entry.platforms.contains(owner.platformName)) {
        entry.platforms.add(owner.platformName);
      }
    }
    final separator = l10n.householdGamesListSeparator;
    return [
      for (final (:label, :platforms) in byMember.values)
        l10n.householdGamesOwnerOn(label, platforms.join(separator)),
    ].join(separator);
  }

  void _remember(HouseholdGamePoolReady state) {
    for (final owner in state.owners) {
      _seenOwners[owner.memberId] = owner;
    }
    for (final platform in state.platforms) {
      _seenPlatforms[platform.platformId] = platform.name;
    }
  }

  Future<void> _openFilters(
    BuildContext context,
    List<GamePoolFilterChoice> owners,
    List<GamePoolFilterChoice> platforms,
  ) => showGamePoolFilterSheet(
    context,
    initial: _filter,
    owners: owners,
    platforms: platforms,
    onChanged: (filter) {
      if (mounted) _setFilter(filter);
    },
  );

  @override
  Widget build(BuildContext context) =>
      BlocConsumer<HouseholdGamePoolBloc, HouseholdGamePoolState>(
        bloc: _bloc,
        // Before the build each new copy brings, so a chip whose choice has
        // just left the game pool still has its name to show.
        listenWhen: (_, current) => current is HouseholdGamePoolReady,
        listener: (_, state) => _remember(state as HouseholdGamePoolReady),
        builder: (context, state) {
          final l10n = HouseholdLocalizations.of(context);
          final tokens = BgeTokens.of(context);
          final canRetry = _bloc.canRetry;
          final ready = state is HouseholdGamePoolReady ? state : null;
          final shown = ready?.shown ?? const <GamePoolGame>[];
          final hasGames = ready != null && ready.games.isNotEmpty;

          return BgePage.slivers(
            title: Text(l10n.householdGamesTitle),
            width: BgePageWidth.pane,
            semanticChildCount: shown.length,
            // Set or not for the page's whole life, as [canRetry] is: a page
            // that gains or loses it rebuilds its scroll view.
            onRefresh: canRetry ? _refresh : null,
            actions: canRetry
                ? [
                    BgeRefreshButton(
                      buttonKey: HouseholdGamePoolScreen.refreshButtonKey,
                      label: l10n.householdListRefreshAction,
                      inProgressLabel: l10n.householdRefreshInProgress,
                      refreshing: state.refreshing,
                      onPressed: () => _bloc.add(
                        const HouseholdGamePoolRetryRequested(),
                      ),
                    ),
                  ]
                : null,
            slivers: [
              if (ready != null && (ready.refreshFailed || ready.refreshing))
                SliverToBoxAdapter(
                  key: _bannerKey,
                  child: Padding(
                    padding: EdgeInsets.only(bottom: tokens.spaceMd),
                    child: BgeRefreshBanner(
                      failedMessage: l10n.householdListRefreshFailed,
                      inProgressLabel: l10n.householdRefreshInProgress,
                      retryLabel: l10n.householdRefreshRetry,
                      retryKey: HouseholdGamePoolScreen.refreshRetryKey,
                      refreshing: ready.refreshing,
                      onRetry: canRetry
                          ? () => _bloc.add(
                              const HouseholdGamePoolRetryRequested(),
                            )
                          : null,
                    ),
                  ),
                ),
              if (hasGames)
                SliverToBoxAdapter(
                  key: _headerKey,
                  child: _header(context, l10n, ready),
                ),
              _body(context, l10n, state, canRetry: canRetry),
            ],
          );
        },
      );

  Widget _body(
    BuildContext context,
    HouseholdLocalizations l10n,
    HouseholdGamePoolState state, {
    required bool canRetry,
  }) => switch (state) {
    HouseholdGamePoolLoading() => BgeStateSliver(
      child: BgeLoadingState(
        key: HouseholdGamePoolScreen.loadingKey,
        label: l10n.householdGamesLoading,
      ),
    ),
    HouseholdGamePoolNotLoaded(:final refreshFailed, :final refreshing)
        when refreshFailed && canRetry =>
      BgeStateSliver(
        child: BgeErrorState(
          icon: Icons.cloud_off_outlined,
          title: l10n.householdGamesLoadFailedTitle,
          body: l10n.householdGamesLoadFailedBody,
          retryLabel: l10n.householdRefreshRetry,
          retryKey: HouseholdGamePoolScreen.errorRetryKey,
          retrying: refreshing,
          retryProgressLabel: l10n.householdRefreshInProgress,
          onRetry: () => _bloc.add(const HouseholdGamePoolRetryRequested()),
        ),
      ),
    HouseholdGamePoolNotLoaded() => BgeStateSliver(
      child: BgeEmptyState(
        key: HouseholdGamePoolScreen.notLoadedKey,
        icon: Icons.casino_outlined,
        title: l10n.householdGamesNotLoaded,
      ),
    ),
    HouseholdGamePoolError(:final refreshing) => BgeStateSliver(
      child: canRetry
          ? BgeErrorState(
              icon: Icons.error_outline,
              title: l10n.householdGamesReadFailedTitle,
              body: l10n.householdGamesReadFailedBody,
              retryLabel: l10n.householdRefreshRetry,
              retryKey: HouseholdGamePoolScreen.errorRetryKey,
              retrying: refreshing,
              retryProgressLabel: l10n.householdRefreshInProgress,
              onRetry: () => _bloc.add(const HouseholdGamePoolRetryRequested()),
            )
          : BgeErrorState(
              icon: Icons.error_outline,
              title: l10n.householdGamesReadFailedTitle,
              body: l10n.householdGamesReadFailedBody,
              retryLabel: l10n.householdGamesBack,
              retryKey: HouseholdGamePoolScreen.errorRetryKey,
              onRetry: widget.onBack ?? () => Navigator.of(context).maybePop(),
            ),
    ),
    HouseholdGamePoolReady(:final games) when games.isEmpty => BgeStateSliver(
      child: BgeEmptyState(
        key: HouseholdGamePoolScreen.emptyKey,
        icon: Icons.casino_outlined,
        title: l10n.householdGamesEmptyTitle,
      ),
    ),
    HouseholdGamePoolReady(:final shown) when shown.isEmpty => BgeStateSliver(
      child: BgeEmptyState(
        icon: Icons.search_off_outlined,
        title: l10n.householdGamesNoMatchesTitle,
        action: OutlinedButton(
          key: HouseholdGamePoolScreen.clearFiltersKey,
          focusNode: _clearFocus,
          onPressed: _clearFilters,
          child: Text(l10n.householdGamesClearFilters),
        ),
      ),
    ),
    HouseholdGamePoolReady(:final shown) => BgeKeyedSliverList<GamePoolGame>(
      key: _rowsKey,
      items: shown,
      keyOf: (game) => HouseholdGamePoolScreen.rowKey(game.gameId),
      itemBuilder: (context, game) => _GameRow(
        game: game,
        owners: _ownersLine(l10n, game),
      ),
    ),
  };

  /// The chips of the filters in use, for [InUseChips]: one per owner
  /// chosen, then one per platform, in the order the sheet offers them,
  /// [owners] and [platforms]. A choice no longer offered, as when its
  /// member's games left the game pool, comes after the rest of its facet,
  /// under the name it was last offered by. A flipped facet's chips each
  /// start with "Not", shown and spoken. Removing a facet's last chip takes
  /// its flip with it.
  List<InUseChip<GamePoolFilter>> _inUseChips(
    HouseholdLocalizations l10n, {
    required List<GamePoolFilterChoice> owners,
    required List<GamePoolFilterChoice> platforms,
  }) {
    final filter = _filter;

    /// [ids] in the order of [offered], then those it doesn't offer.
    List<String> ordered(Set<String> ids, List<GamePoolFilterChoice> offered) {
      final known = [
        for (final choice in offered)
          if (ids.contains(choice.id)) choice.id,
      ];
      final gone = ids.where((id) => !known.contains(id)).toList()..sort();
      return [...known, ...gone];
    }

    String ownerName(String memberId) {
      if (owners.where((c) => c.id == memberId).firstOrNull case final c?) {
        return c.label;
      }
      final seen = _seenOwners[memberId];
      return seen == null
          ? l10n.householdGamesOwnerUnnamed
          : _ownerLabel(l10n, userId: seen.userId, name: seen.name);
    }

    String platformName(String platformId) =>
        platforms.where((c) => c.id == platformId).firstOrNull?.label ??
        _seenPlatforms[platformId] ??
        platformId;

    InUseChip<GamePoolFilter> chip(
      String id,
      String name, {
      required bool flipped,
      required GamePoolFilter without,
    }) {
      final label = flipped ? l10n.householdGamesFilterNot(name) : name;
      return (
        id: id,
        key: GamePoolFilterKeys.inUse(id),
        label: label,
        semanticsLabel: null,
        removeLabel: l10n.householdGamesFilterRemove(label),
        without: without,
      );
    }

    return [
      for (final id in ordered(filter.owners, owners))
        chip(
          'owner_$id',
          ownerName(id),
          flipped: filter.excludeOwners,
          without: filter.withOwner(id, chosen: false),
        ),
      for (final id in ordered(filter.platforms, platforms))
        chip(
          'platform_$id',
          platformName(id),
          flipped: filter.excludePlatforms,
          without: filter.withPlatform(id, chosen: false),
        ),
    ];
  }

  /// The search field, the Filters button, the chips of the filters in use,
  /// and how many games are shown.
  Widget _header(
    BuildContext context,
    HouseholdLocalizations l10n,
    HouseholdGamePoolReady state,
  ) {
    final tokens = BgeTokens.of(context);
    final owners = _ownerChoices(l10n, state.owners);
    final platforms = [
      for (final platform in state.platforms)
        (id: platform.platformId, label: platform.name),
    ];
    final inUse = _filter.inUseCount;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BgeSearchField(
          // A field built afresh, empty, only when the filters are cleared
          // from outside it.
          key: ValueKey<int>(_clears),
          fieldKey: HouseholdGamePoolScreen.searchKey,
          label: l10n.householdGamesSearchLabel,
          clearLabel: l10n.householdGamesSearchClear,
          initial: _filter.query,
          onChanged: (query) => _setFilter(_filter.edited(query: query)),
        ),
        const BgeGap.sm(),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton.icon(
            key: GamePoolFilterKeys.button,
            focusNode: _filtersFocus,
            onPressed: () =>
                unawaited(_openFilters(context, owners, platforms)),
            icon: const Icon(Icons.tune),
            label: Text(l10n.householdGamesFiltersButton(inUse)),
          ),
        ),
        // Always in the tree, drawing nothing without a chip, so that it is
        // there to hand focus on after its last chip goes. Spaced from above
        // only while it shows chips.
        Padding(
          padding: EdgeInsets.only(top: inUse > 0 ? tokens.spaceSm : 0),
          child: InUseChips<GamePoolFilter>(
            value: _filter,
            chips: _inUseChips(l10n, owners: owners, platforms: platforms),
            onRemove: (chip) => _setFilter(chip.without),
            onEmptied: _filtersFocus.requestFocus,
          ),
        ),
        const BgeGap.sm(),
        // A filter applied takes a live region on the text that changed.
        Semantics(
          key: HouseholdGamePoolScreen.countKey,
          container: true,
          liveRegion: true,
          child: Text(
            l10n.householdGamesShown(state.shown.length),
            style: Theme.of(context).textTheme.labelLarge,
          ),
        ),
        const BgeGap.md(),
      ],
    );
  }
}

/// One game of the game pool: its picture, its title, and who owns it on
/// what, as one node. Content, not a control.
class _GameRow extends StatelessWidget {
  const _GameRow({required this.game, required this.owners});

  final GamePoolGame game;

  /// The owners line, as the page words it.
  final String owners;

  @override
  Widget build(BuildContext context) {
    final tokens = BgeTokens.of(context);
    return BgeOutlinedRow(
      child: MergeSemantics(
        child: ListTile(
          titleAlignment: BgeThumbnail.titleAlignmentOf(context),
          minTileHeight: BgeThumbnail.minTileHeightOf(context),
          // The row is outlined (#647), so the picture sits a step inside
          // the border: the intra-control step, not the tile's 16/24dp.
          contentPadding: EdgeInsetsDirectional.only(
            start: tokens.spaceSm,
            end: tokens.spaceSm,
          ),
          horizontalTitleGap: tokens.spaceSm,
          leading: BgeThumbnail(
            url: game.thumbnail,
            placeholderIcon: Icons.casino_outlined,
          ),
          title: Text(game.title),
          subtitle: Text(owners),
        ),
      ),
    );
  }
}
