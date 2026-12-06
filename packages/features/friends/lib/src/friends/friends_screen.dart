import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:friends/l10n/friends_localizations.dart';
import 'package:friends/src/data/friend_action_result.dart';
import 'package:friends/src/data/friendship_store.dart';
import 'package:friends/src/friends/friends_cubit.dart';
import 'package:friends/src/friends/friends_state.dart';
import 'package:friends/src/friends/friendship_row.dart';
import 'package:friends/src/widgets/friend_outcome_focus.dart';
import 'package:friends/src/widgets/friend_outcome_message.dart';
import 'package:friends/src/widgets/person_row.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// Your friends on the active server, with the friend requests people sent
/// you and the ones you sent (#1213): remove a friend, accept or decline a
/// request, or withdraw your own.
///
/// Online-only, over the session's [FriendshipStore], which it reads again as
/// it opens. Every action is a direct write, so each waits for a connection
/// (#49). Decoupled from DI like the other feature screens: the caller
/// resolves the store, and owns the route to Find people through
/// [onFindPeople] and the location's tab through [tab] and [onTabChanged].
class FriendsScreen extends StatelessWidget {
  const FriendsScreen({
    required this.store,
    this.onFindPeople,
    this.tab = FriendsTab.friends,
    this.onTabChanged,
    super.key,
  });

  static const Key loadingKey = Key('friends.loading');
  static const Key errorKey = Key('friends.error');
  static const Key emptyKey = Key('friends.empty');

  /// The friends filter's text field.
  static const Key filterKey = Key('friends.filter');
  static const Key sortNameKey = Key('friends.sort_name');
  static const Key sortRecentKey = Key('friends.sort_recent');

  /// The app bar's way to Find people.
  static const Key findPeopleKey = Key('friends.find_people');
  static const Key outcomeKey = Key('friends.outcome');

  /// The banner saying the list may be out of date, and its retry.
  static const Key staleKey = Key('friends.stale');
  static const Key retryKey = Key('friends.retry');

  /// The confirming button of the Remove and Decline dialogs.
  static const Key confirmKey = Key('friends.confirm');

  static Key tabKey(FriendsTab tab) => Key('friends.tab_${tab.name}');

  /// Per-row keys.
  ///
  /// [rowKey] is held by the wrapper [BgeKeyedSliverList] puts around each
  /// row, not by the row, so a finder by it reaches the whole row (#549).
  static Key rowKey(String friendshipId) => Key('friends.row_$friendshipId');
  static Key actionKey(FriendVerb verb, String friendshipId) =>
      Key('friends.${verb.name}_$friendshipId');

  final FriendshipStore store;

  /// Opens Find people. Null offers no way there.
  final void Function(BuildContext context)? onFindPeople;

  /// The tab the location names, by its enum name in the `tab`
  /// parameter (STYLE_GUIDE §4, Tabs): the one the screen opens on, and the
  /// one it moves to when a later location names another.
  final FriendsTab tab;

  /// Called with each tab the user chooses, for the location to name.
  final void Function(BuildContext context, FriendsTab tab)? onTabChanged;

  @override
  Widget build(BuildContext context) => BlocProvider<FriendsCubit>(
    // Another session's store is another list.
    key: ObjectKey(store),
    create: (_) => FriendsCubit(store: store),
    // The selected tab, held above the screen's builder so that no read or
    // write under it sets it back. Under reduced motion the bar's indicator
    // moves at once.
    child: DefaultTabController(
      length: FriendsTab.values.length,
      initialIndex: tab.index,
      animationDuration: BgeMotion.durationOf(
        context,
        BgeTokens.of(context).motionMedium,
      ),
      child: _FriendsView(
        tab: tab,
        onTabChanged: onTabChanged,
        onFindPeople: onFindPeople,
      ),
    ),
  );
}

class _FriendsView extends StatefulWidget {
  const _FriendsView({
    required this.tab,
    required this.onTabChanged,
    required this.onFindPeople,
  });

  final FriendsTab tab;
  final void Function(BuildContext context, FriendsTab tab)? onTabChanged;
  final void Function(BuildContext context)? onFindPeople;

  @override
  State<_FriendsView> createState() => _FriendsViewState();
}

class _FriendsViewState extends State<_FriendsView> with FriendOutcomeFocus {
  @override
  String get focusLabel => 'FriendsScreen';

  TabController? _tabs;

  /// The tab last reported, or last taken from the location.
  late FriendsTab _located;

  /// A read the user asked for, from the out-of-date banner, is out.
  bool _retrying = false;

  @override
  void initState() {
    super.initState();
    _located = widget.tab;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _follow();
  }

  @override
  void didUpdateWidget(_FriendsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wanted = widget.tab;
    // Built again with the location it had, as before a reported tab's
    // location comes back, it stays where the user is.
    if (wanted == oldWidget.tab || wanted == _located) return;
    _located = wanted;
    // The controller can have been replaced in this same build.
    _follow();
    _tabs!.animateTo(wanted.index);
  }

  @override
  void dispose() {
    _tabs?.removeListener(_tabChanged);
    super.dispose();
  }

  void _follow() {
    final tabs = DefaultTabController.of(context);
    if (tabs == _tabs) return;
    _tabs?.removeListener(_tabChanged);
    _tabs = tabs..addListener(_tabChanged);
  }

  void _tabChanged() {
    final tab = FriendsTab.values[_tabs!.index];
    if (tab == _located) return;
    _located = tab;
    widget.onTabChanged?.call(context, tab);
  }

  void _retry(FriendsCubit cubit) {
    if (_retrying) return;
    setState(() => _retrying = true);
    unawaited(
      cubit.retry().whenComplete(() {
        if (mounted) setState(() => _retrying = false);
      }),
    );
  }

  void _dismissOutcome(FriendsCubit cubit) {
    handDismissFocusOn(shows: () => cubit.state.outcome != null);
    cubit.outcomeDismissed();
  }

  @override
  Widget build(BuildContext context) {
    final tabs = _tabs!;

    return BlocConsumer<FriendsCubit, FriendsState>(
      // Each action that answers brings a new outcome, whatever it says.
      listenWhen: (previous, current) =>
          current.outcome != null &&
          !identical(current.outcome, previous.outcome),
      listener: (_, _) => handRowFocusOn<PersonRow>(),
      builder: (context, state) => ListenableBuilder(
        listenable: tabs,
        builder: (context, _) =>
            _page(context, state, FriendsTab.values[tabs.index]),
      ),
    );
  }

  Widget _page(BuildContext context, FriendsState state, FriendsTab tab) {
    final l10n = FriendsLocalizations.of(context);
    final tokens = BgeTokens.of(context);
    final cubit = context.read<FriendsCubit>();
    final findPeople = widget.onFindPeople;
    final inset = tokens.spaceLg;
    // Null until the first read lands. A read out or failed after that keeps
    // the list there was.
    final rows = state.snapshot.rows == null ? null : state.rowsOf(tab);

    return BgePage.slivers(
      title: Focus(focusNode: headingFocus, child: Text(l10n.friendsTitle)),
      width: BgePageWidth.pane,
      actions: [
        if (findPeople != null)
          IconButton(
            key: FriendsScreen.findPeopleKey,
            icon: const Icon(Icons.person_add_outlined),
            tooltip: l10n.friendsFindPeople,
            onPressed: () => findPeople(context),
          ),
      ],
      // What the selected tab's list holds.
      semanticChildCount: rows == null || rows.isEmpty ? null : rows.length,
      // The bottom inset ends the slivers instead. The page would put it
      // around the footer, which would then be a band with nothing in it.
      padding: EdgeInsets.fromLTRB(inset, inset, inset, 0),
      // Above the tabs, and in the semantics tree however far down the page
      // is: it answers the whole screen, not a row of one tab. Passed on
      // every build, empty while there is nothing to say, so the call site
      // keeps one shape (STYLE_GUIDE §4, Tabs).
      header: _StaleBanner(
        // A retry the user asked for keeps it, busy, until it answers, so
        // its button keeps focus through the read (#607).
        shows: rows != null && (state.staleAfterFailure || _retrying),
        retrying: _retrying,
        onRetry: () => _retry(cubit),
        heading: headingFocus,
      ),
      // What an action on a row answered: a row of a list of any length, so
      // the answer is always built and on screen, wherever the user scrolled
      // to (STYLE_GUIDE, "Error and outcome surfaces"). On every build: the
      // page builds a different tree with a footer than without one, so a
      // footer that came and went would lose the scroll position and focus.
      // It pads itself only while it says something.
      footer: switch (state.outcome) {
        // A new banner for each answer, so one that says what the last said
        // is still heard: a live region speaks as it appears or changes. The
        // Dismiss's node is the page's, so focus on it stays.
        final outcome? => KeyedSubtree(
          key: ObjectKey(outcome),
          child: Padding(
            padding: EdgeInsets.only(
              top: tokens.spaceSm,
              bottom: tokens.spaceLg,
            ),
            child: _OutcomeBanner(
              outcome: outcome,
              me: state.me,
              dismissFocus: dismissFocus,
              onDismiss: () => _dismissOutcome(cubit),
            ),
          ),
        ),
        null => const SizedBox.shrink(),
      },
      slivers: [
        if (rows == null)
          BgeStateSliver(
            child: state.loadFailed
                ? BgeErrorState(
                    key: FriendsScreen.errorKey,
                    icon: Icons.cloud_off_outlined,
                    title: l10n.friendsLoadFailed,
                    body: l10n.friendsLoadFailedBody,
                    retryLabel: l10n.friendsRetry,
                    onRetry: () => unawaited(cubit.retry()),
                  )
                : BgeLoadingState(
                    key: FriendsScreen.loadingKey,
                    label: l10n.friendsLoading,
                  ),
          )
        else ...[
          // Keyed, so the bar, and focus on a tab, stay as the tabs swap
          // what is under it.
          SliverToBoxAdapter(
            key: const ValueKey('friends.tab_bar'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _TabBar(state: state),
                const BgeGap.lg(),
              ],
            ),
          ),
          if (tab == FriendsTab.friends && state.friendCount > 0)
            SliverToBoxAdapter(
              key: const ValueKey('friends.controls'),
              child: _FriendsControls(query: state.query, sort: state.sort),
            ),
          if (rows.isEmpty)
            BgeStateSliver(
              key: const ValueKey('friends.rows'),
              child: _empty(context, state, tab),
            )
          else
            BgeKeyedSliverList<Friendship>(
              key: const ValueKey('friends.rows'),
              items: rows,
              keyOf: (row) => FriendsScreen.rowKey(row.id),
              itemBuilder: (context, row) => FriendshipRow(
                tab: tab,
                row: row,
                me: state.me,
                busy: state.busy.contains(row.id),
              ),
            ),
        ],
        const SliverToBoxAdapter(child: BgeGap.lg()),
      ],
    );
  }

  Widget _empty(BuildContext context, FriendsState state, FriendsTab tab) {
    final l10n = FriendsLocalizations.of(context);
    final findPeople = widget.onFindPeople;

    return switch (tab) {
      FriendsTab.friends when state.friendCount > 0 => BgeEmptyState(
        key: FriendsScreen.emptyKey,
        icon: Icons.search_off,
        title: l10n.friendsEmptyFiltered,
      ),
      FriendsTab.friends => BgeEmptyState(
        key: FriendsScreen.emptyKey,
        icon: Icons.people_outline,
        title: l10n.friendsEmptyFriends,
        action: findPeople == null
            ? null
            : FilledButton.tonal(
                onPressed: () => findPeople(context),
                child: Text(l10n.friendsFindPeople),
              ),
      ),
      FriendsTab.incoming => BgeEmptyState(
        key: FriendsScreen.emptyKey,
        icon: Icons.move_to_inbox_outlined,
        title: l10n.friendsEmptyIncoming,
      ),
      FriendsTab.sent => BgeEmptyState(
        key: FriendsScreen.emptyKey,
        icon: Icons.outbox_outlined,
        title: l10n.friendsEmptySent,
      ),
    };
  }
}

/// Friends, Incoming and Sent, each with its count.
///
/// Material's [TabBar], not scrollable, so each tab has the tab role, says
/// whether it is selected and where it stands ("tab 2 of 3"). A label too
/// wide for its third at large text scales down rather than being cut: a
/// tab is one line tall and can't wrap.
class _TabBar extends StatelessWidget {
  const _TabBar({required this.state});

  final FriendsState state;

  @override
  Widget build(BuildContext context) {
    final l10n = FriendsLocalizations.of(context);

    return TabBar(
      tabs: [
        for (final tab in FriendsTab.values)
          Tab(
            key: FriendsScreen.tabKey(tab),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(switch (tab) {
                FriendsTab.friends => l10n.friendsTabFriends(
                  state.countOf(tab),
                ),
                FriendsTab.incoming => l10n.friendsTabIncoming(
                  state.countOf(tab),
                ),
                FriendsTab.sent => l10n.friendsTabSent(state.countOf(tab)),
              }),
            ),
          ),
      ],
    );
  }
}

/// The friends filter and sort, over the Friends tab's list.
class _FriendsControls extends StatelessWidget {
  const _FriendsControls({required this.query, required this.sort});

  final String query;
  final FriendsSort sort;

  @override
  Widget build(BuildContext context) {
    final l10n = FriendsLocalizations.of(context);
    final tokens = BgeTokens.of(context);
    final cubit = context.read<FriendsCubit>();

    return Padding(
      padding: EdgeInsets.only(bottom: tokens.spaceMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spaceMd,
        children: [
          BgeSearchField(
            fieldKey: FriendsScreen.filterKey,
            label: l10n.friendsFilterLabel,
            clearLabel: l10n.friendsFilterClear,
            // Read once: the field is built again, with what was typed, as
            // the Friends tab comes back.
            initial: query,
            onChanged: cubit.queryChanged,
          ),
          Wrap(
            spacing: tokens.spaceSm,
            runSpacing: tokens.spaceSm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(l10n.friendsSortLabel),
              for (final choice in FriendsSort.values)
                ChoiceChip(
                  key: switch (choice) {
                    FriendsSort.name => FriendsScreen.sortNameKey,
                    FriendsSort.recentlyAdded => FriendsScreen.sortRecentKey,
                  },
                  chipAnimationStyle: BgeMotion.chipAnimationStyleOf(context),
                  // A chip can't wrap its label: one too wide scales down.
                  label: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(switch (choice) {
                      FriendsSort.name => l10n.friendsSortName,
                      FriendsSort.recentlyAdded => l10n.friendsSortRecent,
                    }),
                  ),
                  selected: sort == choice,
                  onSelected: (_) => cubit.sortChanged(choice),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The banner that says the list may be out of date, with its retry, while
/// [shows].
///
/// Its retry stays, busy, through a read the user asked for (#607). Once the
/// banner goes, as such a read lands, focus on that retry goes to the
/// page's heading, which is no Tab stop: left to the framework, it is lost,
/// or lands on whatever the page focused before, such as a row's action,
/// where a second Enter would press it.
class _StaleBanner extends StatefulWidget {
  const _StaleBanner({
    required this.shows,
    required this.retrying,
    required this.onRetry,
    required this.heading,
  });

  final bool shows;
  final bool retrying;
  final VoidCallback onRetry;
  final FocusNode heading;

  @override
  State<_StaleBanner> createState() => _StaleBannerState();
}

class _StaleBannerState extends State<_StaleBanner> {
  @override
  void didUpdateWidget(_StaleBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.shows || widget.shows) return;
    // Still built: this build takes it away.
    final control = FocusManager.instance.primaryFocus?.context;
    if (control == null ||
        !control.mounted ||
        control.findAncestorWidgetOfExactType<BgeRefreshBanner>() == null) {
      return;
    }
    handFocusOnAfterFrame(context, to: () => widget.heading);
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.shows) return const SizedBox.shrink();
    final l10n = FriendsLocalizations.of(context);

    return Padding(
      padding: EdgeInsets.only(bottom: BgeTokens.of(context).spaceMd),
      child: BgeRefreshBanner(
        key: FriendsScreen.staleKey,
        retryKey: FriendsScreen.retryKey,
        failedMessage: l10n.friendsStale,
        inProgressLabel: l10n.friendsRefreshing,
        retryLabel: l10n.friendsRetry,
        refreshing: widget.retrying,
        onRetry: widget.onRetry,
      ),
    );
  }
}

/// How the latest action went, with its Dismiss.
class _OutcomeBanner extends StatelessWidget {
  const _OutcomeBanner({
    required this.outcome,
    required this.me,
    required this.dismissFocus,
    required this.onDismiss,
  });

  final FriendsOutcome outcome;
  final String me;
  final FocusNode dismissFocus;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l10n = FriendsLocalizations.of(context);

    return BgeInlineBanner(
      key: FriendsScreen.outcomeKey,
      tone: switch (outcome.result) {
        FriendActionDone() => BgeBannerTone.success,
        FriendActionRefused() => BgeBannerTone.warning,
        FriendActionUnclear() || FriendActionFailed() => BgeBannerTone.error,
      },
      message: friendOutcomeMessage(
        l10n,
        verb: outcome.verb,
        result: outcome.result,
        me: me,
        person: outcome.person,
      ),
      action: TextButton(
        focusNode: dismissFocus,
        onPressed: onDismiss,
        child: Text(l10n.friendsDismiss),
      ),
    );
  }
}
