import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/sharing/collection_sharing_bloc.dart';
import 'package:household/src/sharing/collection_sharing_event.dart';
import 'package:household/src/sharing/collection_sharing_state.dart';
import 'package:household/src/sharing/exclusion_reason_popup.dart';
import 'package:household/src/sync/excluded_games_sync.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// The household screen's "Your sharing" block, under its heading (#493):
/// the viewer's own collection sharing with the household [householdId],
/// and the games they keep out of its game pool. About the viewer alone,
/// never other members.
///
/// - **The switch**, "Share my games with this household", reflects the
///   viewer's member row, with a note that excluded games stay out either
///   way. It isn't drawn until that row is read.
/// - **Excluded games**, as the store lists them: waiting rows on top, then
///   the newest. Each row shows the game's thumbnail, title, platform where
///   known and reason where the viewer wrote one, as one node, and says
///   when it waits to sync, or couldn't. Its menu, a control of its own
///   beside it, has Edit reason, which opens the reason pop-up
///   ([showExclusionReasonPopup]), and Put back, which takes the row away
///   at once. An empty list says none are excluded. One this device has
///   never read shows a spinner while the first read runs, only the
///   banner's word when that read fails, and otherwise that it isn't
///   loaded yet.
/// - **Exclude games** calls [onExcludeGames], which opens the picker.
///
/// ## Every control works offline
///
/// Each write is queued: stored on the device and sent when the server can
/// be reached (`CollectionSharingRepository`), through [sender] at once. So
/// nothing here waits for a connection, and nothing is gated as
/// online-only. A change waiting to reach the server reads "Waiting to
/// sync" and stays operable.
///
/// ## When it reads
///
/// Showing the section starts a read of the viewer's excluded games through
/// [sync], even with some stored, since another device may have changed
/// them. A read that fails says the list may be out of date, or, with none
/// stored, that it couldn't be loaded, with a retry. Without a [sync] it
/// shows the store and reads nothing.
///
/// ## Where focus goes
///
/// - **A row that goes while its menu button has focus**, from Put back or
///   from a read, hands focus to the menu button of the row now in its
///   place, else of the row above, else to Exclude games.
/// - **The retry, when its banner goes** as a read succeeds, hands focus to
///   the Excluded games heading.
///
/// [householdId], [repository], [households], [sender], [sync] and
/// [currentUserId] are read once, when the section is first built: a host
/// keys it on them instead, so that new ones build a new section with its
/// own read.
class CollectionSharingSection extends StatefulWidget {
  const CollectionSharingSection({
    required this.householdId,
    required this.repository,
    required this.households,
    required this.sender,
    required this.currentUserId,
    required this.onExcludeGames,
    this.sync,
    super.key,
  });

  /// Key on the collection sharing switch.
  static const Key switchKey = Key('collection_sharing.switch');

  /// Key on the Excluded games heading.
  static const Key excludedHeadingKey = Key(
    'collection_sharing.excluded_heading',
  );

  /// Key on the retry of the banner over the excluded games.
  static const Key refreshRetryKey = Key('collection_sharing.refresh_retry');

  /// Key on the spinner shown while the first read of the excluded games
  /// runs.
  static const Key loadingKey = Key('collection_sharing.loading');

  /// Key on the Exclude games row.
  static const Key excludeGamesKey = Key('collection_sharing.exclude_games');

  /// Key on Edit reason in an excluded game's menu.
  static const Key editReasonKey = Key('collection_sharing.edit_reason');

  /// Key on Put back in an excluded game's menu.
  static const Key putBackKey = Key('collection_sharing.put_back');

  /// Key on the row of the excluded game of collection entry
  /// [collectionEntryId]: its picture and its words, as one node. Its menu
  /// sits beside it, under [rowActionsKey].
  static Key rowKey(String collectionEntryId) =>
      Key('collection_sharing.row.$collectionEntryId');

  /// Key on the button that opens the menu of the excluded game of
  /// collection entry [collectionEntryId].
  static Key rowActionsKey(String collectionEntryId) =>
      Key('collection_sharing.row_actions.$collectionEntryId');

  final String householdId;

  /// Where the viewer's collection sharing and excluded games are stored,
  /// and their writes queued.
  final CollectionSharingRepository repository;

  /// The household cache, for the viewer's member row.
  final HouseholdRepository households;

  /// Sends each write's queued op at once (#493).
  final SyncOperationSender sender;

  /// Reads the viewer's excluded games from the server, or null where this
  /// composition reads none.
  final ExcludedGamesSync? sync;

  /// The viewer, whose member row the switch reflects.
  final String currentUserId;

  /// Opens the Exclude games page.
  final VoidCallback onExcludeGames;

  @override
  State<CollectionSharingSection> createState() =>
      _CollectionSharingSectionState();
}

class _CollectionSharingSectionState extends State<CollectionSharingSection> {
  late final CollectionSharingBloc _bloc;

  /// On the Excluded games heading, where focus goes when the retry's
  /// banner leaves with it. It is no Tab stop.
  final FocusNode _heading = FocusNode(
    debugLabel: 'excluded games heading',
    skipTraversal: true,
  );

  /// Around the refresh banner, so its retry's focus can be seen from here.
  /// It can't take focus itself.
  final FocusNode _banner = FocusNode(
    debugLabel: 'excluded games banner',
    canRequestFocus: false,
    skipTraversal: true,
  );

  /// The Exclude games row's.
  final FocusNode _excludeGames = FocusNode(debugLabel: 'Exclude games');

  /// The state last drawn, which the listener compares the next with.
  late CollectionSharingState _shown;

  /// The node of the [Focus] around each excluded game's menu, by
  /// collection entry id, for as long as the game is listed. It can't take
  /// focus itself, and has it while the button inside does.
  final Map<String, FocusNode> _menus = {};

  @override
  void initState() {
    super.initState();
    final sync = widget.sync;
    final householdId = widget.householdId;
    _bloc = CollectionSharingBloc(
      householdId: householdId,
      currentUserId: widget.currentUserId,
      repository: widget.repository,
      households: widget.households,
      sender: widget.sender,
      hydration: sync?.watch(householdId),
      onRetry: sync == null ? null : () => sync.refresh(householdId),
    );
    _shown = _bloc.state;
    // Every time the section opens, even with games stored: another device
    // may have changed them. Never throws: a failed read reports through
    // the status watched above.
    unawaited(sync?.refresh(householdId));
  }

  @override
  void dispose() {
    unawaited(_bloc.close());
    _heading.dispose();
    _banner.dispose();
    _excludeGames.dispose();
    for (final node in _menus.values) {
      node.dispose();
    }
    super.dispose();
  }

  FocusNode _menuNode(String collectionEntryId) => _menus.putIfAbsent(
    collectionEntryId,
    () => FocusNode(
      debugLabel: 'excluded game menu $collectionEntryId',
      canRequestFocus: false,
      skipTraversal: true,
    ),
  );

  /// The menu button of [collectionEntryId]'s row, where it is built.
  FocusNode? _menuButton(String collectionEntryId) => _menus[collectionEntryId]
      ?.descendants
      .where((node) => node.canRequestFocus && node.context != null)
      .firstOrNull;

  static bool _showsBanner(CollectionSharingState state) =>
      state.refreshFailed || state.refreshing;

  /// Hands focus on from a row that went, or a banner that did, while it
  /// had focus, as the class doc says; then forgets the menus of rows gone.
  void _onChanged(
    CollectionSharingState previous,
    CollectionSharingState current,
  ) {
    if (_banner.hasFocus && _showsBanner(previous) && !_showsBanner(current)) {
      handFocusOnAfterFrame(
        context,
        untouched: FocusManager.instance.primaryFocus,
        to: () => _showsBanner(_bloc.state) ? null : _heading,
      );
    }

    final before = previous.excluded ?? const <ExcludedGame>[];
    final listed = {
      for (final game in current.excluded ?? const <ExcludedGame>[])
        game.collectionEntryId,
    };
    final focused = _menus.entries
        .where((entry) => entry.value.hasFocus)
        .firstOrNull
        ?.key;
    if (focused != null && !listed.contains(focused)) {
      final index = math.max(
        0,
        before.indexWhere((game) => game.collectionEntryId == focused),
      );
      handFocusOnAfterFrame(
        context,
        untouched: FocusManager.instance.primaryFocus,
        to: () {
          final now = _bloc.state.excluded ?? const <ExcludedGame>[];
          // Back before the frame: its button kept the focus.
          if (now.any((game) => game.collectionEntryId == focused)) {
            return null;
          }
          if (now.isEmpty) return _excludeGames;
          final next = now[math.min(index, now.length - 1)];
          return _menuButton(next.collectionEntryId) ?? _excludeGames;
        },
      );
    }

    // After the frame that takes them down: a [Focus] holds its node until
    // then.
    final gone = [
      for (final id in _menus.keys)
        if (!listed.contains(id)) id,
    ];
    if (gone.isEmpty) return;
    final nodes = [for (final id in gone) ?_menus.remove(id)];
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        for (final node in nodes) {
          node.dispose();
        }
      })
      ..ensureVisualUpdate();
  }

  Future<void> _editReason(BuildContext context, ExcludedGame game) async {
    final reason = await showExclusionReasonPopup(
      context,
      title: game.title,
      reason: game.reason,
    );
    if (reason == null || !mounted || _bloc.isClosed) return;
    final kept = reason.isEmpty ? null : reason;
    if (kept == game.reason) return;
    _bloc.add(CollectionSharingReasonEdited(game.collectionEntryId, kept));
  }

  /// What stands in the list's place while this device has never read it.
  /// Nothing under a banner, which says it all: that the read failed, or
  /// that it is trying again. A spinner while the first read runs, since
  /// it may be about to find some. Otherwise, that it isn't loaded yet.
  Widget? _unlisted(
    BuildContext context,
    CollectionSharingState state,
    TextStyle? note,
  ) {
    if (_showsBanner(state)) return null;
    final l10n = HouseholdLocalizations.of(context);
    if (state.reading) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: BgeTokens.of(context).spaceLg),
        child: Center(
          child: BgeLoadingState(
            key: CollectionSharingSection.loadingKey,
            label: l10n.householdExcludedGamesLoading,
          ),
        ),
      );
    }
    return _Message(l10n.householdExcludedGamesNotLoaded, style: note);
  }

  @override
  Widget build(BuildContext context) =>
      BlocListener<CollectionSharingBloc, CollectionSharingState>(
        bloc: _bloc,
        listener: (context, state) {
          final previous = _shown;
          _shown = state;
          _onChanged(previous, state);
        },
        child: BlocBuilder<CollectionSharingBloc, CollectionSharingState>(
          bloc: _bloc,
          builder: _build,
        ),
      );

  Widget _build(BuildContext context, CollectionSharingState state) {
    final l10n = HouseholdLocalizations.of(context);
    final theme = Theme.of(context);
    final sharing = state.sharing;
    final excluded = state.excluded;
    final note = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sharing != null) ...[
          _SharingSwitch(
            householdId: widget.householdId,
            sharing: sharing,
            onChanged: (on) => _bloc.add(CollectionSharingToggled(on: on)),
          ),
          const BgeGap.md(),
        ],
        Focus(
          focusNode: _heading,
          child: Semantics(
            header: true,
            headingLevel: 3,
            child: Text(
              key: CollectionSharingSection.excludedHeadingKey,
              l10n.householdExcludedGamesHeading,
              style: theme.textTheme.titleSmall,
            ),
          ),
        ),
        const BgeGap.xs(),
        if (_showsBanner(state)) ...[
          Focus(
            focusNode: _banner,
            canRequestFocus: false,
            skipTraversal: true,
            includeSemantics: false,
            child: BgeRefreshBanner(
              failedMessage: excluded == null
                  ? l10n.householdExcludedGamesLoadFailed
                  : l10n.householdListRefreshFailed,
              inProgressLabel: l10n.householdRefreshInProgress,
              retryLabel: l10n.householdRefreshRetry,
              retryKey: CollectionSharingSection.refreshRetryKey,
              refreshing: state.refreshing,
              onRetry: widget.sync == null
                  ? null
                  : () => _bloc.add(const CollectionSharingRetryRequested()),
            ),
          ),
          const BgeGap.xs(),
        ],
        if (state.excludedRead)
          if (excluded == null)
            ?_unlisted(context, state, note)
          else if (excluded.isEmpty)
            _Message(l10n.householdExcludedGamesEmpty, style: note)
          else
            for (final game in excluded)
              KeyedSubtree(
                key: ValueKey<String>(game.collectionEntryId),
                child: _ExcludedGameRow(
                  householdId: widget.householdId,
                  game: game,
                  menu: Focus(
                    focusNode: _menuNode(game.collectionEntryId),
                    canRequestFocus: false,
                    skipTraversal: true,
                    includeSemantics: false,
                    child: _ExcludedGameMenu(
                      game: game,
                      onEditReason: () => unawaited(_editReason(context, game)),
                      onPutBack: () => _bloc.add(
                        CollectionSharingPutBack(game.collectionEntryId),
                      ),
                    ),
                  ),
                ),
              ),
        const BgeGap.xs(),
        BgeRowFocusRing(
          focusNode: _excludeGames,
          outsideSides: true,
          builder: (context, row) => ListTile(
            key: CollectionSharingSection.excludeGamesKey,
            focusNode: row.focusNode,
            onFocusChange: row.onFocusChange,
            focusColor: row.focusColor,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.playlist_remove),
            title: Text(l10n.householdExcludeGamesEntry),
            trailing: const Icon(Icons.chevron_right),
            onTap: row.onTap(widget.onExcludeGames),
          ),
        ),
      ],
    );
  }
}

/// A line of text in the excluded games' place. A live region, because it
/// can take the place of the spinner, which said they were loading, or of
/// the last row, put back.
class _Message extends StatelessWidget {
  const _Message(this.text, {required this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    liveRegion: true,
    child: Text(text, style: style),
  );
}

/// The collection sharing switch, with its note and, while a change waits
/// or is stuck, the badge that says so, as one node.
class _SharingSwitch extends StatelessWidget {
  const _SharingSwitch({
    required this.householdId,
    required this.sharing,
    required this.onChanged,
  });

  final String householdId;
  final CollectionSharingSwitch sharing;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final syncState = BgeSyncStatusScope.stateOf(
      context,
      recordId: SetCollectionSharingOperation.recordIdFor(householdId),
      unsynced: sharing.waiting,
    );

    return BgeRowFocusRing(
      outsideSides: true,
      builder: (context, row) => SwitchListTile(
        key: CollectionSharingSection.switchKey,
        focusNode: row.focusNode,
        onFocusChange: row.onFocusChange,
        contentPadding: EdgeInsets.zero,
        title: Text(l10n.householdSharingSwitch),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l10n.householdSharingSwitchNote),
            if (syncState != null)
              BgeSyncBadge(
                state: syncState,
                label: _syncLabel(l10n, syncState),
              ),
          ],
        ),
        // The viewer's last choice, waiting: each is stored on the device
        // at once, so the switch stays operable through it.
        value: sharing.on,
        onChanged: onChanged,
      ),
    );
  }
}

String _syncLabel(HouseholdLocalizations l10n, BgeSyncState state) =>
    switch (state) {
      BgeSyncState.waiting => l10n.householdSharingWaiting,
      BgeSyncState.stuck => l10n.householdListCouldNotSync,
    };

/// One excluded game: its picture, title, platform where known and reason
/// where the viewer wrote one, and whether its change waits, as one node,
/// with its [menu] beside it, a control of its own.
class _ExcludedGameRow extends StatelessWidget {
  const _ExcludedGameRow({
    required this.householdId,
    required this.game,
    required this.menu,
  });

  final String householdId;
  final ExcludedGame game;
  final Widget menu;

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final theme = Theme.of(context);
    final tokens = BgeTokens.of(context);
    final platform = game.platformName;
    final reason = game.reason;
    final syncState = BgeSyncStatusScope.stateOf(
      context,
      recordId: ExcludeGameOperation.recordIdFor(
        householdId,
        game.collectionEntryId,
      ),
      unsynced: game.state == ExcludedGameState.waitingToExclude,
    );
    final detail = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );

    return Row(
      children: [
        Expanded(
          child: MergeSemantics(
            key: CollectionSharingSection.rowKey(game.collectionEntryId),
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: tokens.spaceSm),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  BgeThumbnail(url: game.thumbnail),
                  const BgeGap.md(axis: Axis.horizontal),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(game.title, style: theme.textTheme.bodyLarge),
                        if (platform != null) Text(platform, style: detail),
                        if (reason != null)
                          Text(
                            l10n.householdExcludedGameReason(reason),
                            style: detail,
                          ),
                        if (syncState != null)
                          BgeSyncBadge(
                            state: syncState,
                            label: _syncLabel(l10n, syncState),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        menu,
      ],
    );
  }
}

/// An excluded game's menu: Edit reason and Put back. Both are queued
/// writes, so both work offline, and the button is never busy.
class _ExcludedGameMenu extends StatelessWidget {
  const _ExcludedGameMenu({
    required this.game,
    required this.onEditReason,
    required this.onPutBack,
  });

  final ExcludedGame game;
  final VoidCallback onEditReason;
  final VoidCallback onPutBack;

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final label = l10n.householdExcludedGameActions(game.title);

    return MenuAnchor(
      // Left unconstrained, the panel sits in a hard-clipped box as wide as
      // its widest entry, which at 2.0 text runs past a phone's edge. Held
      // to the screen, the entries wrap instead.
      crossAxisUnconstrained: false,
      menuChildren: [
        MenuItemButton(
          key: CollectionSharingSection.editReasonKey,
          overflowAxis: Axis.vertical,
          onPressed: onEditReason,
          child: Text(l10n.householdExcludedGameEditReason),
        ),
        MenuItemButton(
          key: CollectionSharingSection.putBackKey,
          overflowAxis: Axis.vertical,
          onPressed: onPutBack,
          child: Text(l10n.householdExcludedGamePutBack),
        ),
      ],
      builder: (context, controller, _) => BgeInertButton(
        inert: false,
        // A label, because VoiceOver skips a node named only by its tooltip.
        label: label,
        expanded: controller.isOpen,
        onPressed: controller.isOpen ? controller.close : controller.open,
        builder: (context, focusNode, onPressed) => IconButton(
          key: CollectionSharingSection.rowActionsKey(game.collectionEntryId),
          focusNode: focusNode,
          icon: const Icon(Icons.more_vert),
          // Every row has one, so the name says whose it is to a pointer
          // user hovering one after another.
          tooltip: label,
          onPressed: onPressed,
        ),
      ),
    );
  }
}
