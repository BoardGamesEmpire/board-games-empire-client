import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:game_filters/game_filters.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/sharing/send_queued_sharing_ops.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// What the filter sheet offers on the Exclude games page, and so what its
/// chips name and its Filters button counts: the sections, the medium, and
/// a flip under each, as on Offer games. No expansions-missing-their-base
/// switch: the list marks no row as one.
const _filterOptions = GameFilterOptions(medium: true, exclusion: true);

/// The Exclude games page (#493): the viewer's collection, less the games
/// they have excluded from the household [householdId] already, to pick
/// several from and keep out of its game pool. Built here, as the Offer
/// games page is in events, not shared with it.
///
/// Read through [collection]'s `watchCollectionListItems`, in title order,
/// and [sharing]'s excluded games, and kept up to date while the page is
/// open: a game excluded meanwhile, from another device's pass or this
/// one's, leaves the rows and the picks.
///
/// - **Rows.** One checkbox row per collection entry, flat, each one node
///   saying its title, with its subtitle as Collection's rows show it, where
///   it is played and whether it is picked. Every row can be picked, an
///   entry this device added and the server doesn't have yet too: the
///   exclusion waits with it. Such a row says it waits to sync.
/// - **Narrowing.** A search field, then the shared Filters button and
///   chips (`game_filters`) with the medium and the flips, then how many
///   rows are shown, as a live region. Applied as each changes.
/// - **Picks.** Kept by collection entry id, so a pick stays through a
///   filter that hides its row and through an update that moves rows; an
///   entry that leaves the rows leaves the picks.
/// - **The footer.** "Exclude {n} games", counting every pick, shown or
///   not, disabled with none. It excludes the picks, in the list's order,
///   on the device first, so it works offline, then calls [onDone], or pops
///   the page without one. Each exclusion's queued op is then sent at once
///   through [sender], in that order, without the page waiting for it: what
///   a send comes to shows on the household screen, waiting or not (#493).
///   A reason is not asked for here: each is edited from the household
///   screen afterwards. A write that fails says so above the button and
///   keeps the picks.
///
/// ## States
///
/// A wait for the first answers, a collection with nothing in it, one whose
/// every game is excluded already, and a search or filter that leaves
/// nothing, with Clear filters. A collection read that fails or ends, as it
/// does when the session closes, shows an error whose one button goes back
/// to the household: opening the page again reads it anew.
///
/// ## Where focus goes
///
/// - **Clear filters** leaves with the state it sits in, so its press,
///   however it came, hands focus to the Filters button, if focus is free
///   then; never to the emptied search field, whose focus would open the
///   on-screen keyboard.
/// - **A focused chip removed** goes to the chip in its place, else the one
///   before it, as `GameFiltersInUse` hands it on; after the last, to the
///   Filters button.
/// - **The footer's button and Back** close the page, and the route hands
///   focus back to Exclude games on the household screen, which opened it.
class ExcludeGamesScreen extends StatelessWidget {
  const ExcludeGamesScreen({
    required this.householdId,
    required this.collection,
    required this.sharing,
    required this.sender,
    this.onDone,
    super.key,
  });

  /// Key on the search field.
  static const Key searchKey = Key('exclude_games.search');

  /// Key on the count of the rows shown.
  static const Key countKey = Key('exclude_games.count');

  /// Key on the footer's Exclude button.
  static const Key sendKey = Key('exclude_games.send');

  /// Key on Clear filters, where nothing matches.
  static const Key clearFiltersKey = Key('exclude_games.clear_filters');

  /// Key on the failed state's way back to the household.
  static const Key backKey = Key('exclude_games.back');

  /// Key on the row of the collection entry [collectionId].
  static Key rowKey(String collectionId) =>
      Key('exclude_games.row_$collectionId');

  /// The household the picks are excluded from.
  final String householdId;

  /// The user-session collection the rows are read from.
  final GameCollectionRepository collection;

  /// Where the picks are excluded, and the games excluded already are read.
  final CollectionSharingRepository sharing;

  /// Sends each exclusion's queued op at once.
  final SyncOperationSender sender;

  /// Called once the picks are excluded. Null pops the page.
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) => _ExcludeGamesPage(
    // Another session's repositories, or another household, are read
    // afresh.
    key: ValueKey((collection, sharing, householdId)),
    householdId: householdId,
    collection: collection,
    sharing: sharing,
    sender: sender,
    onDone: onDone,
  );
}

class _ExcludeGamesPage extends StatefulWidget {
  const _ExcludeGamesPage({
    required this.householdId,
    required this.collection,
    required this.sharing,
    required this.sender,
    required this.onDone,
    super.key,
  });

  final String householdId;
  final GameCollectionRepository collection;
  final CollectionSharingRepository sharing;
  final SyncOperationSender sender;
  final VoidCallback? onDone;

  @override
  State<_ExcludeGamesPage> createState() => _ExcludeGamesPageState();
}

/// What the page shows under its header, if it has one.
enum _Body {
  /// Waiting for the first answers. No header.
  loading,

  /// The collection read failed or ended. No header.
  failed,

  /// The collection holds nothing. No header.
  empty,

  /// Every game in the collection is excluded already. No header.
  allExcluded,

  /// The search and the filters leave nothing.
  noMatches,

  /// The rows the search and the filters keep.
  rows,
}

class _ExcludeGamesPageState extends State<_ExcludeGamesPage> {
  static final _logger = BgeLogger('bge.household.exclude_games');

  /// Key on the header's sliver, so it keeps its state, and its controls
  /// their focus, as what is under it changes.
  static const _headerKey = ValueKey<String>('exclude_games.header');

  final List<StreamSubscription<Object?>> _watches = [];

  /// The collection as last read; null until the first answer.
  List<GameCollectionListItem>? _items;

  /// The entries excluded from the household already, by collection entry
  /// id; null until the first answer.
  Set<String>? _excluded;

  /// The collection read failed or ended.
  bool _failed = false;

  /// The entries picked, by collection entry id.
  final Set<String> _picked = {};

  /// What the rows are narrowed to; its query is the search field's.
  CollectionFilter _filter = const CollectionFilter();

  /// The entries of [_items] that can be picked: not excluded already.
  List<GameCollectionListItem> _offered = const [];

  /// The entries of [_offered] that [_filter] keeps. Worked out as either
  /// changes ([_narrow]), not at each build: a pick builds the page too, and
  /// narrows nothing.
  List<GameCollectionListItem> _rows = const [];

  /// How many times the filters were cleared from outside the search
  /// field. Each builds the field afresh, empty.
  int _clears = 0;

  /// Whether the picks are being excluded, or have been. The excluded
  /// games read meanwhile are held, not shown: the picks are on their way
  /// into them, and the rows stay as they were picked while the page
  /// leaves. The rows are read-only meanwhile, as a form's fields are
  /// while it submits (STYLE_GUIDE, "In-flight forms"): a pick made then
  /// would not be among those sent.
  bool _sending = false;

  /// The excluded games last read, held while [_sending].
  List<ExcludedGame>? _lastExcluded;

  /// Whether the last try to exclude them failed.
  bool _sendFailed = false;

  /// The Filters button's, which takes focus after the last chip and after
  /// Clear filters.
  final _filtersFocus = FocusNode(debugLabel: 'Exclude games filters');

  /// Clear filters', in the state that says nothing matches.
  final _clearFocus = FocusNode(debugLabel: 'Exclude games clear filters');

  @override
  void initState() {
    super.initState();
    _watches.addAll([
      widget.collection.watchCollectionListItems().listen(
        _readItems,
        onError: (Object error, StackTrace stackTrace) {
          _logger.warn(
            'Collection read failed',
            error: error,
            stackTrace: stackTrace,
          );
          _stop();
        },
        onDone: _stop,
      ),
      widget.sharing
          .watchExcludedGames(widget.householdId)
          .listen(
            _readExcluded,
            // Offered as if none were excluded, rather than waiting for ever:
            // a game excluded already is skipped when the picks are.
            onError: (Object error, StackTrace stackTrace) {
              _logger.warn(
                'Excluded games read failed',
                error: error,
                stackTrace: stackTrace,
              );
              _readExcluded(null);
            },
          ),
    ]);
  }

  @override
  void dispose() {
    for (final watch in _watches) {
      unawaited(watch.cancel());
    }
    _filtersFocus.dispose();
    _clearFocus.dispose();
    super.dispose();
  }

  void _readItems(List<GameCollectionListItem> items) {
    if (!mounted || _failed) return;
    setState(() {
      _items = items;
      _offer();
    });
  }

  void _readExcluded(List<ExcludedGame>? games) {
    _lastExcluded = games;
    if (!mounted || _sending) return;
    setState(() {
      _excluded = {
        for (final game in games ?? const <ExcludedGame>[])
          game.collectionEntryId,
      };
      _offer();
    });
  }

  /// The read failed or ended: nothing read can be excluded.
  void _stop() {
    if (!mounted || _failed) return;
    setState(() {
      _failed = true;
      _picked.clear();
    });
  }

  /// Works out what can be picked, then the rows, and drops picks that
  /// can no longer be.
  void _offer() {
    final excluded = _excluded ?? const <String>{};
    _offered = [
      for (final item in _items ?? const <GameCollectionListItem>[])
        if (!excluded.contains(item.entry.id)) item,
    ];
    final offered = {for (final item in _offered) item.entry.id};
    _picked.retainWhere(offered.contains);
    _narrow();
  }

  /// Works out the rows again, for what is offered and the filter as they
  /// are now.
  void _narrow() => _rows = filterCollection(_offered, _filter);

  void _setFilter(CollectionFilter filter) {
    if (filter == _filter) return;
    setState(() {
      _filter = filter;
      _narrow();
    });
  }

  void _toggle(String id, {required bool picked}) => setState(() {
    if (_sending) return;
    _sendFailed = false;
    if (picked) {
      _picked.add(id);
    } else {
      _picked.remove(id);
    }
  });

  /// Clears the search and the filters, from Clear filters, which leaves
  /// with the state it sits in: the field is emptied, and focus handed to
  /// the Filters button, if focus is free then ([focusIsFree], with Clear
  /// filters counting as free if it held focus at the press). Never to the
  /// search field: focus put on a text field opens the on-screen keyboard,
  /// over the rows the user asked to see.
  void _clearFilters() {
    final held = _clearFocus.hasFocus ? _clearFocus : null;
    setState(() {
      _clears++;
      _filter = const CollectionFilter();
      _narrow();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !focusIsFree(context, untouched: held)) return;
      _filtersFocus.requestFocus();
    });
  }

  Future<void> _openFilters(BuildContext context) => showGameFilterSheet(
    context,
    initial: _filter,
    options: _filterOptions,
    onChanged: (filter) {
      if (mounted) _setFilter(filter);
    },
  );

  /// Excludes the picks, in the list's order, then leaves.
  Future<void> _send() async {
    final picks = [
      for (final item in _offered)
        if (_picked.contains(item.entry.id)) item,
    ];
    if (picks.isEmpty || _sending) return;
    setState(() {
      _sending = true;
      _sendFailed = false;
    });
    final List<QueuedSharingOp> queued;
    try {
      queued = await widget.sharing.excludeGames(widget.householdId, picks);
    } on Object catch (error, stackTrace) {
      // A household the server doesn't know yet, or no member row: the
      // household screen offers no way here for either, so this is a race.
      _logger.warn(
        'Excluding games failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) return;
      setState(() {
        _sending = false;
        _sendFailed = true;
      });
      // What was held while sending.
      _readExcluded(_lastExcluded);
      return;
    }
    // Sent past this page, which leaves now: nothing here waits for it.
    unawaited(sendEachNow(widget.sender, queued, logger: _logger));
    if (!mounted) return;
    final done = widget.onDone;
    if (done != null) {
      done();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final items = _items;
    final rows = items == null || _failed
        ? const <GameCollectionListItem>[]
        : _rows;
    final body = _failed
        ? _Body.failed
        : items == null || _excluded == null
        ? _Body.loading
        : items.isEmpty
        ? _Body.empty
        : _offered.isEmpty
        ? _Body.allExcluded
        : rows.isEmpty
        ? _Body.noMatches
        : _Body.rows;

    return BgePage.slivers(
      title: Text(l10n.householdExcludeGamesTitle),
      width: BgePageWidth.pane,
      semanticChildCount: body == _Body.rows ? rows.length : 0,
      // Passed on every build, so the page keeps one shape.
      footer: Padding(
        padding: EdgeInsets.only(top: BgeTokens.of(context).spaceSm),
        child: BgeFormActions(
          failure: _sendFailed
              ? BgeFormFailure(
                  title: l10n.householdExcludeGamesFailedWriteTitle,
                  message: l10n.householdExcludeGamesFailedWrite,
                )
              : null,
          action: BgeSubmitButton(
            key: ExcludeGamesScreen.sendKey,
            label: l10n.householdExcludeGamesSend(_picked.length),
            progressLabel: l10n.householdExcludeGamesSending,
            submitting: _sending,
            onPressed: _picked.isEmpty || _failed
                ? null
                : () => unawaited(_send()),
          ),
        ),
      ),
      slivers: [
        if (body == _Body.rows || body == _Body.noMatches)
          SliverToBoxAdapter(
            key: _headerKey,
            child: _header(context, l10n, rows),
          ),
        switch (body) {
          _Body.loading => BgeStateSliver(
            child: BgeLoadingState(label: l10n.householdExcludeGamesLoading),
          ),
          _Body.failed => BgeStateSliver(
            child: BgeErrorState(
              icon: Icons.error_outline,
              title: l10n.householdExcludeGamesFailedTitle,
              body: l10n.householdExcludeGamesFailedBody,
              retryLabel: l10n.householdExcludeGamesBack,
              retryKey: ExcludeGamesScreen.backKey,
              onRetry: () => Navigator.of(context).maybePop(),
            ),
          ),
          _Body.empty => BgeStateSliver(
            child: BgeEmptyState(
              icon: Icons.casino_outlined,
              title: l10n.householdExcludeGamesEmptyTitle,
            ),
          ),
          _Body.allExcluded => BgeStateSliver(
            child: BgeEmptyState(
              icon: Icons.block_outlined,
              title: l10n.householdExcludeGamesAllExcluded,
            ),
          ),
          _Body.noMatches => BgeStateSliver(
            child: BgeEmptyState(
              icon: Icons.search_off_outlined,
              title: l10n.householdExcludeGamesNoMatchesTitle,
              action: OutlinedButton(
                key: ExcludeGamesScreen.clearFiltersKey,
                focusNode: _clearFocus,
                onPressed: _clearFilters,
                child: Text(l10n.householdExcludeGamesClearFilters),
              ),
            ),
          ),
          _Body.rows => BgeKeyedSliverList<GameCollectionListItem>(
            items: rows,
            keyOf: (item) => ExcludeGamesScreen.rowKey(item.entry.id),
            itemBuilder: (context, item) {
              final id = item.entry.id;
              return _ExcludeRow(
                item: item,
                checked: _picked.contains(id),
                readOnly: _sending,
                syncState: BgeSyncStatusScope.stateOf(
                  context,
                  recordId: id,
                  unsynced: item.entry.isLocalOnly,
                ),
                onChanged: (picked) => _toggle(id, picked: picked),
              );
            },
          ),
        },
      ],
    );
  }

  /// The search field, the Filters button, the chips of the filters in
  /// use, and how many of [rows] are shown.
  Widget _header(
    BuildContext context,
    HouseholdLocalizations l10n,
    List<GameCollectionListItem> rows,
  ) {
    final tokens = BgeTokens.of(context);
    final inUse = gameFiltersInUseCount(_filter, options: _filterOptions);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BgeSearchField(
          // A field built afresh, empty, only when the filters are cleared
          // from outside it.
          key: ValueKey<int>(_clears),
          fieldKey: ExcludeGamesScreen.searchKey,
          label: l10n.householdExcludeGamesSearchLabel,
          clearLabel: l10n.householdExcludeGamesSearchClear,
          initial: _filter.query,
          onChanged: (query) => _setFilter(_filter.copyWith(query: query)),
        ),
        const BgeGap.sm(),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: GameFiltersButton(
            count: inUse,
            focusNode: _filtersFocus,
            onPressed: () => unawaited(_openFilters(context)),
          ),
        ),
        // Always in the tree, drawing nothing without a chip, so that it is
        // there to hand focus on after its last chip goes. Spaced from above
        // only while it shows chips.
        Padding(
          padding: EdgeInsets.only(top: inUse > 0 ? tokens.spaceSm : 0),
          child: GameFiltersInUse(
            filter: _filter,
            options: _filterOptions,
            onChanged: _setFilter,
            onEmptied: _filtersFocus.requestFocus,
          ),
        ),
        const BgeGap.sm(),
        // A filter applied takes a live region on the text that changed.
        Semantics(
          key: ExcludeGamesScreen.countKey,
          container: true,
          liveRegion: true,
          child: Text(
            l10n.householdExcludeGamesCount(rows.length),
            style: Theme.of(context).textTheme.labelLarge,
          ),
        ),
        const BgeGap.md(),
      ],
    );
  }
}

/// One collection entry (#493): its picture, its title with its subtitle
/// where it has one, where it is played and, where it waits to sync, the
/// badge that says so, with its checkbox, as one node.
///
/// Every row can be picked. A [syncState] is the `BgeSyncBadge` every row
/// the sync queue owns shows, an icon and words in the state's status
/// colour (#47): an entry this device added that the server doesn't have
/// yet waits, and its exclusion waits with it.
/// One game the user may pick, as a checkbox row.
///
/// While [readOnly] it is read-only, not disabled, as `BgeSwitchField` is:
/// drawn enabled, still in the focus order, and its value still read, while
/// nothing toggles it. [IgnorePointer] takes the pointer, the semantic tap
/// and the focus action, which the row's node gives back; the keyboard's
/// activation reaches the tile and does nothing.
class _ExcludeRow extends StatefulWidget {
  const _ExcludeRow({
    required this.item,
    required this.checked,
    required this.readOnly,
    required this.syncState,
    required this.onChanged,
  });

  final GameCollectionListItem item;
  final bool checked;
  final bool readOnly;
  final BgeSyncState? syncState;
  final ValueChanged<bool> onChanged;

  @override
  State<_ExcludeRow> createState() => _ExcludeRowState();
}

class _ExcludeRowState extends State<_ExcludeRow> {
  // Owned here so the node can give back the focus action [IgnorePointer]
  // takes while read-only.
  final FocusNode _focusNode = FocusNode(debugLabel: '_ExcludeRow');

  static void _ignore(bool? _) {}

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final readOnly = widget.readOnly;
    final l10n = HouseholdLocalizations.of(context);
    final medium = switch (item.entry.medium) {
      GameMedium.physical => l10n.householdExcludeGamesMediumPhysical,
      GameMedium.digital => l10n.householdExcludeGamesMediumDigital,
    };
    final subtitle = item.subtitle;
    final syncState = widget.syncState;
    final tokens = BgeTokens.of(context);

    return BgeOutlinedRow(
      // One node: the tile's merges into this one, which adds what
      // read-only changes.
      child: MergeSemantics(
        child: Semantics(
          readOnly: readOnly,
          // As `Focus` has it: withheld on iOS (flutter/flutter#150030).
          onFocus: readOnly && defaultTargetPlatform != TargetPlatform.iOS
              ? _focusNode.requestFocus
              : null,
          child: IgnorePointer(
            ignoring: readOnly,
            child: BgeRowFocusRing(
              focusNode: _focusNode,
              builder: (context, tile) => CheckboxListTile(
                // No `focusColor` parameter here, so a mouse press's tint
                // is not suppressed on this row.
                focusNode: tile.focusNode,
                onFocusChange: tile.onFocusChange,
                titleAlignment: BgeThumbnail.titleAlignmentOf(context),
                minTileHeight: BgeThumbnail.minTileHeightOf(context),
                value: widget.checked,
                // Set while read-only too, so the tile stays enabled and
                // focusable; a toggle then changes nothing.
                onChanged: readOnly
                    ? _ignore
                    : (value) => widget.onChanged(value ?? false),
                // The row is outlined (#647), so the picture sits a step
                // inside the border; the checkbox's own slack around its box
                // insets it at the end.
                contentPadding: EdgeInsetsDirectional.only(
                  start: tokens.spaceSm,
                ),
                horizontalTitleGap: tokens.spaceSm,
                secondary: BgeThumbnail(url: item.thumbnail),
                title: Text(
                  subtitle == null || subtitle.isEmpty
                      ? item.title
                      : l10n.householdExcludeGamesTitleWithSubtitle(
                          item.title,
                          subtitle,
                        ),
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      l10n.householdExcludeGamesWhere(
                        item.platformName,
                        medium,
                      ),
                      semanticsLabel: l10n.householdExcludeGamesWhereSpoken(
                        item.platformName,
                        medium,
                      ),
                    ),
                    if (syncState != null)
                      BgeSyncBadge(
                        state: syncState,
                        label: switch (syncState) {
                          BgeSyncState.waiting => l10n.householdListNotSynced,
                          BgeSyncState.stuck => l10n.householdListCouldNotSync,
                        },
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
