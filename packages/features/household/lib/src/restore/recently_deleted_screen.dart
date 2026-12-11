import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/restore/recently_deleted_bloc.dart';
import 'package:household/src/restore/recently_deleted_event.dart';
import 'package:household/src/restore/recently_deleted_state.dart';
import 'package:household/src/settings/household_restorer.dart';
import 'package:interfaces/orchestration.dart';
import 'package:invites/invites.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// The deleted households the user can still restore (#461): each with its
/// name, who was in it and until when it can be restored, or that there is
/// no end date, and a Restore.
///
/// Decoupled from DI like the other household screens: the caller resolves
/// the per-server [HouseholdRemoteDataSource], the session's
/// [HouseholdRestorer] and the [SessionLease] they came with, and passes them
/// in.
///
/// ## Read on demand, never cached (#413)
///
/// The list is read from the server when the page opens, a page at a time,
/// newest first, with Show more at its end. No household cache is touched:
/// the screen takes no repository. A restored household comes back through
/// the refresh the restorer starts.
///
/// The read needs the server. One that nothing answered says so, with a
/// retry, and the list is read again by itself once the connection is back,
/// even when it came back while that read was on its way: never an empty
/// list, which would say there is nothing to restore. One the server
/// answered with an error says that it failed, with a retry. A Show more
/// that failed says so above it, with the rows already shown kept.
///
/// ## Restore
///
/// A direct write (#122), so offline it is disabled and says why (#49).
/// While its restore is on its way it stays enabled, ignores presses and
/// says so, so it keeps focus (#607). A restored household, one already
/// live, and one that can no longer be restored leave the list; a restore
/// that got no answer or failed leaves its row, to be tried again.
///
/// How it ended shows in a banner in the page's footer, always built and on
/// screen wherever the user has scrolled to, with its Dismiss (STYLE_GUIDE
/// §4, "Error and outcome surfaces"): over a read that failed meanwhile
/// too, which takes the rows away. Focus on a Restore whose row goes moves
/// to that Dismiss, and from a Dismiss that is pressed to the page's
/// heading, as on the invite lists (#741). Show more keeps focus while its
/// page loads, and once it goes hands focus to the first row that page
/// brought.
///
/// ## A restore the user walks away from (#464)
///
/// The screen holds its bloc rather than a `BlocProvider`, so a restore on
/// its way when the user leaves still ends: its answer is said in a snack
/// bar over the page the user went to, and the bloc is closed once no
/// restore is left. So is an answer that lands while the page is on its way
/// out, whose banner is on a page the user has left. Nothing is said once
/// [session] has ended (#694).
class RecentlyDeletedScreen extends StatefulWidget {
  const RecentlyDeletedScreen({
    required this.remote,
    required this.restorer,
    required this.session,
    super.key,
  });

  static const Key loadingKey = Key('recently_deleted.loading');
  static const Key offlineKey = Key('recently_deleted.offline');
  static const Key errorKey = Key('recently_deleted.error');
  static const Key emptyKey = Key('recently_deleted.empty');
  static const Key showMoreKey = Key('recently_deleted.show_more');

  /// Key on the banner above Show more that says the next page failed.
  static const Key moreFailedKey = Key('recently_deleted.more_failed');

  /// Key on the banner that says how the last restore ended.
  static const Key outcomeKey = Key('recently_deleted.outcome');

  /// Per-row key: `recently_deleted.row_<householdId>`.
  ///
  /// Held by the wrapper [BgeKeyedSliverList] puts around each row, not by
  /// the row, so a finder by it reaches the whole row (#549).
  static Key rowKey(String householdId) =>
      Key('recently_deleted.row_$householdId');

  /// A row's Restore button: `recently_deleted.restore_<householdId>`.
  static Key restoreKey(String householdId) =>
      Key('recently_deleted.restore_$householdId');

  /// The per-server household client: the restorable list.
  final HouseholdRemoteDataSource remote;

  /// The session's restorer, which sends each restore and starts the refresh
  /// that brings a restored household back (#413).
  final HouseholdRestorer restorer;

  /// The user session this screen was opened in, from the same container as
  /// [remote] and [restorer]. A restore that ends after the screen is gone is
  /// said only while it is live (#694).
  final SessionLease session;

  @override
  State<RecentlyDeletedScreen> createState() => _RecentlyDeletedScreenState();
}

class _RecentlyDeletedScreenState extends State<RecentlyDeletedScreen>
    with InviteOutcomeFocus {
  @override
  String get focusLabel => 'RecentlyDeletedScreen';

  /// Held here rather than by a `BlocProvider`, which would close it with
  /// the route: a restore still on its way then would never say how it
  /// ended. See [dispose].
  late final RecentlyDeletedBloc _bloc = RecentlyDeletedBloc(
    remote: widget.remote,
    restorer: widget.restorer,
  )..add(const RecentlyDeletedLoadRequested());

  /// The lease the bloc's clients came with, taken once: [dispose] can't
  /// trust a later build's.
  late final SessionLease _session = widget.session;

  /// The messenger above the route, which says a bar only while [_session]
  /// is live, and this screen's strings, captured while it is mounted: an
  /// answer that lands after it is gone is said with them.
  late final SessionMessenger _messenger = SessionMessenger(
    sessionIsLive: () => _session.isLive,
    sessionEnded: () => _session.ended,
  );
  late HouseholdLocalizations _l10n;

  /// Whether the connection was lost, as the page last read it.
  bool? _offline;

  /// Whether the connection came back while a read was on its way. Should
  /// that read have got no answer, it is tried once more.
  bool _backWhileReading = false;

  /// The last outcome heard, so each is acted on once.
  RecentlyDeletedOutcome? _heard;

  /// Around Show more. It takes no focus itself.
  final FocusNode _more = FocusNode(
    debugLabel: 'RecentlyDeletedScreen.more',
    canRequestFocus: false,
  );

  /// Around each row's Restore, by household id. They take no focus
  /// themselves.
  final Map<String, FocusNode> _restores = {};

  /// The ids of the rows the page last showed.
  Set<String> _listed = const {};

  FocusNode _restoreNode(String id) => _restores.putIfAbsent(
    id,
    () => FocusNode(
      debugLabel: 'RecentlyDeletedScreen.restore $id',
      canRequestFocus: false,
    ),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger.attach(context);
    _l10n = HouseholdLocalizations.of(context);
    final offline = BgeConnectivityScope.offlineOf(context);
    // Back online after a read that needed the connection: read again. Back
    // while a read is on its way, which may yet get no answer: see _onState.
    if (_offline == true && !offline) {
      final state = _bloc.state;
      if (state is RecentlyDeletedOffline) {
        _bloc.add(const RecentlyDeletedLoadRequested());
      } else if (state is RecentlyDeletedLoading || _bloc.reading) {
        _backWhileReading = true;
      }
    }
    _offline = offline;
  }

  @override
  void dispose() {
    final bloc = _bloc;
    if (bloc.restoring) {
      // Gone with a restore on its way: each answer that lands is said over
      // the page the user went to, while the session lives, and the bloc
      // closes once none is left.
      final messenger = _messenger;
      final l10n = _l10n;
      late final StreamSubscription<RecentlyDeletedOutcome?> answers;
      answers = bloc.restoreAnswers.listen((outcome) {
        if (outcome != null) {
          messenger.say(
            restoreOutcomeMessage(l10n, outcome.result, outcome.name),
          );
        }
        if (!bloc.restoring) {
          unawaited(answers.cancel());
          unawaited(bloc.close());
        }
      });
    } else {
      unawaited(bloc.close());
    }
    _more.dispose();
    for (final node in _restores.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _onState(BuildContext context, RecentlyDeletedState state) {
    _readAgainIfBack(state);
    final ready = state is RecentlyDeletedReady ? state : null;
    final outcome = state.outcome;
    if (outcome != null && !identical(outcome, _heard)) {
      _heard = outcome;
      final route = ModalRoute.of(context);
      if (route != null && !route.isActive) {
        // On its way out: the banner is on a page the user has left.
        _messenger.say(
          restoreOutcomeMessage(_l10n, outcome.result, outcome.name),
        );
      } else {
        handRowFocusOn<_RestorableRow>();
      }
    }
    if (ready == null) return;
    _handOnFromMore(ready);
    _forgetRowsGone();
  }

  /// Reads again, once, when the connection came back while a read was on
  /// its way and that read then got no answer: no connection change is left
  /// to start one.
  void _readAgainIfBack(RecentlyDeletedState state) {
    if (!_backWhileReading ||
        _bloc.reading ||
        state is RecentlyDeletedLoading) {
      return;
    }
    _backWhileReading = false;
    if (state is RecentlyDeletedOffline && _offline == false) {
      _bloc.add(const RecentlyDeletedLoadRequested());
    }
  }

  /// When Show more, with focus, goes as its last page lands, hands focus to
  /// the first row that page brought, or to the heading. Runs before the
  /// frame that takes it away.
  void _handOnFromMore(RecentlyDeletedReady state) {
    final listed = _listed;
    _listed = {for (final row in state.rows) _idOf(row)};
    if (state.hasMore || !_more.hasFocus) return;
    final firstNew = state.rows
        .map(_idOf)
        .where((id) => !listed.contains(id))
        .firstOrNull;
    handFocusOnAfterFrame(
      context,
      to: () =>
          _restores[firstNew]?.traversalDescendants.firstOrNull ?? headingFocus,
    );
  }

  /// Disposes the nodes of rows the page no longer shows, after the frame
  /// that takes them down: a [Focus] holds its node until then.
  void _forgetRowsGone() {
    final gone = [
      for (final id in _restores.keys)
        if (!_listed.contains(id)) id,
    ];
    if (gone.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Gone meanwhile: [dispose] has disposed every node.
      if (!mounted) return;
      for (final id in gone) {
        if (_listed.contains(id)) continue;
        _restores.remove(id)?.dispose();
      }
    });
  }

  void _dismissOutcome() {
    handDismissFocusOn(
      shows: () => _bloc.state.outcome != null,
    );
    _bloc.add(const RecentlyDeletedOutcomeDismissed());
  }

  void _retry() {
    // The retry goes as the read starts, and would take focus with it.
    headingFocus.requestFocus();
    _bloc.add(const RecentlyDeletedLoadRequested());
  }

  @override
  Widget build(BuildContext context) =>
      BlocConsumer<RecentlyDeletedBloc, RecentlyDeletedState>(
        bloc: _bloc,
        listener: _onState,
        builder: _page,
      );

  Widget _page(BuildContext context, RecentlyDeletedState state) {
    final l10n = HouseholdLocalizations.of(context);
    final tokens = BgeTokens.of(context);
    final ready = state is RecentlyDeletedReady ? state : null;
    final outcome = state.outcome;
    final message = outcome == null
        ? null
        : restoreOutcomeMessage(l10n, outcome.result, outcome.name);
    final inset = tokens.spaceLg;

    return BgePage.slivers(
      title: Focus(
        focusNode: headingFocus,
        child: Text(l10n.householdRecentlyDeletedTitle),
      ),
      width: BgePageWidth.pane,
      // The rows loaded so far.
      semanticChildCount: ready == null || ready.rows.isEmpty
          ? null
          : ready.rows.length,
      // The bottom inset ends the slivers instead. The page would put it
      // around the footer, which would then be a band with nothing in it.
      padding: EdgeInsets.fromLTRB(inset, inset, inset, 0),
      // What a restore answered: a row of a list of any length, so the answer
      // is always built and on screen, wherever the user scrolled to. On
      // every build: the page builds a different tree with a footer than
      // without one, so a footer that came and went would lose the scroll
      // position and focus. A new banner for each answer, so one that says
      // what the last said is still heard; the Dismiss's node is the page's,
      // so focus on it stays.
      footer: outcome == null || message == null
          ? const SizedBox.shrink()
          : KeyedSubtree(
              key: ObjectKey(outcome),
              child: Padding(
                padding: EdgeInsets.only(
                  top: tokens.spaceSm,
                  bottom: tokens.spaceLg,
                ),
                child: BgeInlineBanner(
                  key: RecentlyDeletedScreen.outcomeKey,
                  tone: switch (outcome.result) {
                    HouseholdRestoreResult.restored ||
                    HouseholdRestoreResult.alreadyLive => BgeBannerTone.success,
                    HouseholdRestoreResult.gone => BgeBannerTone.warning,
                    HouseholdRestoreResult.offline ||
                    HouseholdRestoreResult.failed ||
                    HouseholdRestoreResult.sessionEnded => BgeBannerTone.error,
                  },
                  message: message,
                  action: TextButton(
                    focusNode: dismissFocus,
                    onPressed: _dismissOutcome,
                    child: Text(l10n.householdRecentlyDeletedDismiss),
                  ),
                ),
              ),
            ),
      slivers: [
        switch (state) {
          RecentlyDeletedLoading() => BgeStateSliver(
            child: BgeLoadingState(
              key: RecentlyDeletedScreen.loadingKey,
              label: l10n.householdRecentlyDeletedLoading,
            ),
          ),
          RecentlyDeletedOffline() => BgeStateSliver(
            child: BgeErrorState(
              key: RecentlyDeletedScreen.offlineKey,
              icon: Icons.cloud_off_outlined,
              title: l10n.householdRecentlyDeletedOffline,
              body: l10n.householdRecentlyDeletedOfflineBody,
              retryLabel: l10n.householdRecentlyDeletedRetry,
              onRetry: _retry,
            ),
          ),
          RecentlyDeletedFailed() => BgeStateSliver(
            child: BgeErrorState(
              key: RecentlyDeletedScreen.errorKey,
              icon: Icons.error_outline,
              title: l10n.householdRecentlyDeletedFailed,
              body: l10n.householdRecentlyDeletedFailedBody,
              retryLabel: l10n.householdRecentlyDeletedRetry,
              onRetry: _retry,
            ),
          ),
          // Restores can empty a list that has more to load, and the bloc
          // reads on.
          RecentlyDeletedReady(:final rows, :final hasMore)
              when rows.isEmpty && !hasMore =>
            BgeStateSliver(
              child: BgeEmptyState(
                key: RecentlyDeletedScreen.emptyKey,
                icon: Icons.restore_from_trash_outlined,
                title: l10n.householdRecentlyDeletedEmpty,
              ),
            ),
          final RecentlyDeletedReady ready =>
            BgeKeyedSliverList<RestorableHousehold>(
              items: ready.rows,
              keyOf: (row) => RecentlyDeletedScreen.rowKey(_idOf(row)),
              itemBuilder: (context, row) => _RestorableRow(
                row: row,
                busy: ready.busy.contains(_idOf(row)),
                restoreFocus: _restoreNode(_idOf(row)),
                onRestore: () =>
                    _bloc.add(RecentlyDeletedRestoreRequested(_idOf(row))),
              ),
            ),
        },
        if (ready != null && ready.hasMore)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(top: tokens.spaceMd),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: tokens.spaceMd,
                children: [
                  if (ready.moreFailed)
                    BgeInlineBanner(
                      key: RecentlyDeletedScreen.moreFailedKey,
                      tone: BgeBannerTone.error,
                      message: l10n.householdRecentlyDeletedMoreFailed,
                    ),
                  Center(
                    child: Focus(
                      focusNode: _more,
                      includeSemantics: false,
                      // Keeps its place and its focus while the page loads,
                      // ignoring presses and saying what it is doing (#607).
                      child: BgeInertButton(
                        inert: ready.loadingMore,
                        label: ready.loadingMore
                            ? l10n.householdRecentlyDeletedMoreLoading
                            : l10n.householdRecentlyDeletedMore,
                        onPressed: () =>
                            _bloc.add(const RecentlyDeletedMoreRequested()),
                        builder: (context, node, onPressed) => OutlinedButton(
                          key: RecentlyDeletedScreen.showMoreKey,
                          focusNode: node,
                          onPressed: onPressed,
                          child: Text(l10n.householdRecentlyDeletedMore),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        const SliverToBoxAdapter(child: BgeGap.lg()),
      ],
    );
  }
}

String _idOf(RestorableHousehold row) => row.household.household.id;

/// One deleted household: its name, who was in it, until when it can be
/// restored or that there is no end date, and its Restore.
class _RestorableRow extends StatelessWidget {
  const _RestorableRow({
    required this.row,
    required this.busy,
    required this.restoreFocus,
    required this.onRestore,
  });

  final RestorableHousehold row;

  /// Its restore is on its way.
  final bool busy;

  /// Around the Restore, for a hand-off to it. It takes no focus itself.
  final FocusNode restoreFocus;

  final VoidCallback onRestore;

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final tokens = BgeTokens.of(context);
    final household = row.household.household;
    final members = row.household.members;
    final until = row.restorableUntil;

    return BgeOutlinedRow(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            title: Text(household.name),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (members.isNotEmpty)
                  Text(
                    l10n.householdRecentlyDeletedMembers(
                      members
                          .map(
                            (member) =>
                                member.name ??
                                l10n.householdRecentlyDeletedMemberUnnamed,
                          )
                          .join(l10n.householdRecentlyDeletedMemberSeparator),
                    ),
                  ),
                Text(
                  until == null
                      ? l10n.householdRestorableNoEnd
                      : l10n.householdRestorableUntil(until.toLocal()),
                ),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsetsDirectional.only(
              start: tokens.spaceMd,
              end: tokens.spaceMd,
              bottom: tokens.spaceSm,
            ),
            child: Focus(
              focusNode: restoreFocus,
              includeSemantics: false,
              child: _RestoreButton(
                id: household.id,
                name: household.name,
                busy: busy,
                onPressed: onRestore,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A row's Restore: a direct write, so disabled offline and saying why (#49),
/// and enabled but ignoring presses while its restore runs, so it keeps
/// focus (#607).
class _RestoreButton extends StatelessWidget {
  const _RestoreButton({
    required this.id,
    required this.name,
    required this.busy,
    required this.onPressed,
  });

  final String id;
  final String name;
  final bool busy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);

    return BgeOnlineOnly(
      child: BgeInertButton(
        inert: busy,
        // Names the household, since every row has one, and while its
        // restore runs says so, since the node is not enabled then. A label,
        // because VoiceOver doesn't read a tooltip on a control that can't be
        // pressed.
        label: busy
            ? l10n.householdRecentlyDeletedRestoring(name)
            : l10n.householdRecentlyDeletedRestoreLabel(name),
        onPressed: BgeConnectivityScope.offlineOf(context) ? null : onPressed,
        builder: (context, focusNode, onPressed) => TextButton(
          key: RecentlyDeletedScreen.restoreKey(id),
          focusNode: focusNode,
          onPressed: onPressed,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // The busy cue for a sighted user; the node says not available.
              if (busy) ...[
                const _Spinner(),
                const BgeGap.sm(axis: Axis.horizontal),
              ],
              Flexible(child: Text(l10n.householdRecentlyDeletedRestore)),
            ],
          ),
        ),
      ),
    );
  }
}

/// A busy Restore's spinner: scaled with the label beside it, in the
/// button's colour.
class _Spinner extends StatelessWidget {
  const _Spinner();

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: BgeTextScale.clampedOf(
      context,
    ).scale(BgeTokens.of(context).spaceMd),
    child: CircularProgressIndicator(
      strokeWidth: 2,
      color: DefaultTextStyle.of(context).style.color,
    ),
  );
}
