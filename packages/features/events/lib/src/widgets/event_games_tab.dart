import 'dart:async';

import 'package:events/l10n/events_localizations.dart';
import 'package:events/src/bloc/event_detail_bloc.dart';
import 'package:events/src/bloc/event_detail_event.dart';
import 'package:events/src/bloc/event_detail_state.dart';
import 'package:events/src/bloc/event_games_bloc.dart';
import 'package:events/src/bloc/event_games_event.dart';
import 'package:events/src/bloc/event_games_state.dart';
import 'package:events/src/bloc/event_lineup_state.dart';
import 'package:events/src/bloc/event_nominations_state.dart';
import 'package:events/src/detail/event_detail_write.dart';
import 'package:events/src/detail/event_game_offers.dart';
import 'package:events/src/detail/event_games_pool.dart';
import 'package:events/src/detail/event_lineup.dart';
import 'package:events/src/detail/event_nominations.dart';
import 'package:events/src/detail/games_date_view.dart';
import 'package:events/src/detail/nominate_scopes.dart';
import 'package:events/src/screens/event_detail_screen.dart';
import 'package:events/src/widgets/event_detail_tabs.dart';
import 'package:events/src/widgets/event_game_filter_options.dart';
import 'package:events/src/widgets/event_game_quick_look.dart';
import 'package:events/src/widgets/event_game_row_head.dart';
import 'package:events/src/widgets/event_games_date_row.dart';
import 'package:events/src/widgets/event_games_footer.dart';
import 'package:events/src/widgets/event_games_row_lines.dart';
import 'package:events/src/widgets/event_games_tab_scope.dart';
import 'package:events/src/widgets/event_lineup_section.dart';
import 'package:events/src/widgets/event_nominations_section.dart';
import 'package:events/src/widgets/event_pool_people_sheet.dart';
import 'package:events/src/widgets/game_name.dart';
import 'package:events/src/widgets/held_press.dart';
import 'package:events/src/widgets/held_spinner.dart';
import 'package:events/src/widgets/lineup_row_controls.dart';
import 'package:events/src/widgets/pool_row_controls.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_filters/game_filters.dart'
    show
        GameFilterChipLabel,
        GameFiltersButton,
        GameFiltersInUse,
        InUseChips,
        gameFiltersInUseCount,
        showGameFilterSheet;
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// How the Games tab opens the Offer games page:
/// [EventDetailScreen.onOfferGames].
typedef OpenOfferGames = Future<List<OfferPick>?> Function(
  BuildContext context,
  OfferGamesArgs args,
);

/// What the games pool shows under its header, if it has one: on the Pool
/// sub-tab, and in the list the Lineup sub-tab's Add a game picks from
/// (#519), which has no filter and so never shows [noMatches].
enum EventPoolBody {
  /// The games aren't shown to this viewer, or the roster was read and
  /// withheld with no row of theirs on it, so there is nobody to read them
  /// for. No header.
  hidden,

  /// Waiting for the first answer, for the event's own read after the
  /// pool's found it gone, or for the event's read to bring a roster that
  /// hasn't been read. No header.
  loading,

  /// The read failed, with no games read before.
  failed,

  /// No roster has been read, and the event's read failed: as [failed], but
  /// Try again reads the event, since the pool has nobody to be read for.
  rosterFailed,

  /// Nobody has offered a game.
  empty,

  /// Games are offered, and the filter leaves none of them.
  noMatches,

  /// The games the filter keeps.
  rows,
}

/// What the Nominations section shows: its body, the rows when it shows
/// rows, in the date view, filtered and sorted, how many the date view
/// holds whatever the filter keeps (#1042), and the nominations' state it
/// was worked out from.
typedef _NominationsShown = ({
  EventNominationsBody body,
  List<EventNomination> rows,
  int total,
  EventNominationsState state,
});

/// What the pool shows: its body, and the games the filter keeps when it
/// shows rows, none otherwise.
typedef _PoolShown = ({EventPoolBody body, List<OfferedGame> rows});

/// What the Lineup sub-tab shows (#519): its body, the lineup's games by
/// date when it shows rows, none otherwise, and the lineup's state it was
/// worked out from.
typedef _LineupShown = ({
  EventLineupBody body,
  List<LineupGroup> groups,
  EventLineupState state,
});

/// What the Games tab shows, worked out once per build (#517): the sub-tab
/// shown (#945), that sub-tab's body and rows, and the roster's names that
/// the lists name people from. Only the sub-tab shown is worked out: the
/// Lineup sub-tab's (#519) or the Nominations section's where it is chosen,
/// else the pool's. The lineup and the nominations follow the date view
/// (#1042): the lineup's rows are its games in the view, grouped by date
/// ([lineupGroupsFor]), and the nominations' those in the view that their
/// filter keeps, in the order chosen, a date's own before the whole event's
/// ([shownNominations]). The pool's are the ones its filter keeps, the same
/// in every view. The screen counts them for the page's
/// `semanticChildCount`, and the tab draws the same value, so the two can't
/// disagree.
final class _GamesBody {
  const _GamesBody({
    required this.names,
    this.pool,
    this.nominations,
    this.lineup,
  });

  /// What the tab shows for [games], [nominations] and [lineup] on [detail],
  /// on the [controller]'s sub-tab. With no nominations' or lineup's state it
  /// is the pool alone (#945).
  factory _GamesBody.of(
    EventDetailReady detail,
    EventGamesState games,
    EventNominationsState? nominations,
    EventLineupState? lineup,
    EventGamesTabController controller,
  ) {
    final names = poolNames(detail.detail);
    if (nominations == null ||
        lineup == null ||
        controller.section == EventGamesSection.pool) {
      return _GamesBody(
        names: names,
        pool: _poolOf(detail, games, controller),
      );
    }
    if (controller.section == EventGamesSection.lineup) {
      return _GamesBody(
        names: names,
        lineup: _lineupOf(detail, lineup, controller),
      );
    }
    return _GamesBody(
      names: names,
      nominations: _nominationsOf(detail, nominations, controller),
    );
  }

  /// What the pool shows, while the tab shows the pool; null otherwise.
  final _PoolShown? pool;

  /// What the Nominations section shows, while the tab shows it; null
  /// otherwise.
  final _NominationsShown? nominations;

  /// What the Lineup sub-tab shows (#519), while the tab shows it; null
  /// otherwise.
  final _LineupShown? lineup;

  /// The roster's names, by row id: none where it is withheld or not read.
  final Map<String, String?> names;

  /// The rows the sub-tab shown holds, those its filter keeps, and none
  /// while it shows a state: the page's `semanticChildCount` while it shows
  /// the tab (#945). The lineup's are every group's (#519).
  int get rowCount => switch ((pool, nominations, lineup)) {
    ((body: EventPoolBody.rows, :final rows), _, _) => rows.length,
    (
      _,
      (body: EventNominationsBody.rows, :final rows, total: _, state: _),
      _,
    ) =>
      rows.length,
    (_, _, (body: EventLineupBody.rows, :final groups, state: _)) =>
      groups.fold(0, (count, group) => count + group.games.length),
    _ => 0,
  };

  /// What the pool shows for [games] on [detail], and the rows when it shows
  /// rows: those its filter keeps, or no match.
  static _PoolShown _poolOf(
    EventDetailReady detail,
    EventGamesState games,
    EventGamesTabController controller,
  ) {
    final body = eventPoolBody(detail, games, controller);
    if (body != EventPoolBody.rows) return (body: body, rows: const []);
    final rows = filterPool(games.games, controller.filter);
    return (
      body: rows.isEmpty ? EventPoolBody.noMatches : EventPoolBody.rows,
      rows: rows,
    );
  }

  /// What the Nominations section shows for [state] on [detail] (#517):
  /// the nominations in the [controller]'s date view ([nominationsInView],
  /// #1042) that its filter keeps, in the order it holds, a date's own
  /// before the whole event's ([shownNominations]), or no match; nothing
  /// nominated where some are held and none is in the view; else the state
  /// their read is drawn in ([EventGamesTabController.drawnNominationsLoad]).
  /// They need no roster, so they show wherever the pool can't.
  static _NominationsShown _nominationsOf(
    EventDetailReady detail,
    EventNominationsState state,
    EventGamesTabController controller,
  ) {
    final load = controller.drawnNominationsLoad(state);
    if (load != EventNominationsLoad.hidden && state.nominations.isNotEmpty) {
      final inView = nominationsInView(controller.dateView, state.nominations);
      final rows = shownNominations(
        state.nominations,
        view: controller.dateView,
        filter: controller.nominationFilter,
        sort: controller.nominationSort,
        viewerId: detail.detail.attendance?.id,
      );
      return (
        body: inView.isEmpty
            ? EventNominationsBody.empty
            : rows.isEmpty
            ? EventNominationsBody.noMatches
            : EventNominationsBody.rows,
        rows: rows,
        total: inView.length,
        state: state,
      );
    }
    final body = switch (load) {
      // Gone makes no claim of its own, as the pool's doesn't: the event's
      // read again settles it.
      EventNominationsLoad.idle ||
      EventNominationsLoad.loading ||
      EventNominationsLoad.gone => EventNominationsBody.loading,
      EventNominationsLoad.failed => EventNominationsBody.failed,
      EventNominationsLoad.loaded => EventNominationsBody.empty,
      EventNominationsLoad.hidden => EventNominationsBody.hidden,
    };
    return (body: body, rows: const [], total: 0, state: state);
  }

  /// What the Lineup sub-tab shows for [state] on [detail] (#519): the
  /// lineup's games in the [controller]'s date view, grouped by date
  /// ([lineupGroupsFor], #1042); empty where some are held and none is in
  /// the view; else the state their read is drawn in
  /// ([EventGamesTabController.drawnLineupLoad]). They need no roster, as
  /// the nominations don't.
  static _LineupShown _lineupOf(
    EventDetailReady detail,
    EventLineupState state,
    EventGamesTabController controller,
  ) {
    final load = controller.drawnLineupLoad(state);
    if (load != EventLineupLoad.hidden && state.games.isNotEmpty) {
      final groups = lineupGroupsFor(
        controller.dateView,
        state.games,
        detail.detail.snapshot.occurrences,
      );
      return (
        body: groups.isEmpty ? EventLineupBody.empty : EventLineupBody.rows,
        groups: groups,
        state: state,
      );
    }
    final body = switch (load) {
      // Gone makes no claim of its own, as the nominations' doesn't: the
      // event's read again settles it.
      EventLineupLoad.idle ||
      EventLineupLoad.loading ||
      EventLineupLoad.gone => EventLineupBody.loading,
      EventLineupLoad.failed => EventLineupBody.failed,
      EventLineupLoad.loaded => EventLineupBody.empty,
      EventLineupLoad.hidden => EventLineupBody.hidden,
    };
    return (body: body, groups: const [], state: state);
  }
}

/// What the games pool shows for [games] on [detail], whatever its filter
/// keeps (#516): [EventPoolBody.rows] wherever it holds games, else the state
/// its read is drawn in ([EventGamesTabController.drawnLoad]), and the
/// roster's where there is nobody to read the games for. One rule for the
/// Pool sub-tab and the list Add a game picks from (#519), which never
/// filters.
EventPoolBody eventPoolBody(
  EventDetailReady detail,
  EventGamesState games,
  EventGamesTabController controller,
) {
  final load = controller.drawnLoad(games);
  if (poolAttendeeIds(detail.detail).isEmpty) {
    // A roster read and withheld ([]) leaves this viewer nobody to read
    // for. One not read (null), as an event cached from the list has, says
    // nothing about the games: the event's read brings it. A read that
    // succeeded has ended a beat before the roster it wrote reaches the
    // screen, so only one that failed draws the failure.
    return detail.detail.snapshot.attendees != null
        ? EventPoolBody.hidden
        : detail.refreshFailed && !detail.reading
        ? EventPoolBody.rosterFailed
        : EventPoolBody.loading;
  }
  if (load == EventGamesLoad.hidden) return EventPoolBody.hidden;
  if (games.games.isNotEmpty) return EventPoolBody.rows;
  return switch (load) {
    // Gone makes no claim of its own: the screen reads the event again, and
    // that read's end reads the pool, which settles it. A 404 can mean only
    // that the roster read was stale, so "no games" could be false.
    EventGamesLoad.idle ||
    EventGamesLoad.loading ||
    EventGamesLoad.gone => EventPoolBody.loading,
    EventGamesLoad.failed => EventPoolBody.failed,
    EventGamesLoad.loaded => EventPoolBody.empty,
    EventGamesLoad.hidden => EventPoolBody.hidden,
  };
}

/// The Games tab of an event's screen (#516), in three sub-tabs (#945):
/// Lineup, the games the event will play ([EventLineupSection], #519), grouped
/// by date; Nominations, the games nominated for the lineup
/// ([EventNominationsSection], #517), narrowed and ordered by its own filters
/// and sort; and Pool, the games its attendees offer to bring, one row per
/// offered copy, under a header with Offer games, a search, a filter by
/// person, "Not mine" and the shared filter sheet, as Offer games has it
/// ([eventGameFilterOptions], #851).
///
/// Each pool row is compact (#946): its cover, its name with its subtitle
/// where it has one ([gameName], #851), one status line, and one main action.
/// The line says who brings it, and "Nominated" after that where the copy
/// supplies a live nomination and Nominate can't say it (#517, #947). The main
/// action is Nominate where the viewer is offered it ([nominateGate]); under
/// a host-only view, where nothing can be nominated, Add to lineup in its
/// place, on anyone's copy, for a viewer offered a direct add
/// ([lineupAddGate], #519); else Take back on the viewer's own rows
/// ([offerGamesGate]), and on every other row where they may take back
/// anyone's game ([canTakeBackAnyGame], #518). The cover and the line are one
/// button, which opens the copy's quick look ([EventGameRowHead], #957):
/// where it is played, what it supplies, Nominate, Add to lineup, under any
/// mode that takes a direct add, and Take back under the row's rules
/// ([poolRowGates]), and View game. Take back, the dialogs Take back,
/// Nominate and Add to lineup ask with, and their outcomes name the game as
/// the row does.
///
/// Its slivers, as one group under the tab bar: first, on an event of two or
/// more dates, the row of dates ([EventGamesDateRow], #1042), whose choice,
/// the [controller]'s [EventGamesTabController.dateView], every sub-tab
/// follows; then the sub-tabs' bar ([EventGamesSectionBar]), Material's
/// secondary [TabBar], whose controller is the [controller]'s
/// [EventGamesTabController.sections]; then the chosen sub-tab's slivers
/// alone, which the bar swaps, keeping its own place, so focus stays on the
/// sub-tab chosen. Games opens on Lineup. Where there is no nominations' or
/// lineup's state, the tab is the pool alone, with no bar.
///
/// The view decides what each sub-tab holds, and its mode
/// ([viewMode], #519) which sub-tabs there are, and whether a host adds from
/// the Pool's rows or their quick looks. Lineup holds the view's
/// lineup games ([lineupGroupsFor]), and Nominations its nominations
/// ([nominationsInView]): under a date, that date's, then the event's own,
/// each of which says on its status line that it is for every date; under
/// Every date, the event's own, and on Lineup any whose date the event no
/// longer lists, under a heading of their own. Under a host-only view,
/// where nothing can be nominated, the bar has no Nominations while the
/// view has no nominations ([visibleSections]); one chosen as it goes gives
/// way to Lineup. Pool holds the same games in every view, and each row's
/// Nominate follows the view: under its mode ([nominateGate]), and for its
/// scope ([nominateScopes]).
///
/// Lineup is the Lineup section, and Nominations the Nominations section.
/// Pool is the pool's header, then its rows ([EventGamesRowLines], keyed by
/// the offered game's id, two to a line in an expanded window, #949) or one
/// state in a [BgeStateSliver]. None has a heading of its own: each
/// sub-tab's label, said as it is chosen, names its list (#946). The header
/// stays above every state but the wait for a first answer (or for the
/// event's read after the pool found it gone, or to bring a roster not read)
/// and the games being hidden. A roster not read, as an event cached from
/// the list has, is not hidden: it waits for the event's read to bring it,
/// and if that read fails, the tab says it couldn't load the games, with Try
/// again reading the event. The nominations and the lineup need no roster,
/// so their sections show in every state of the pool, hidden included. Each
/// sub-tab's filter, and the search typed in the pool's, are the
/// [controller]'s, so they outlive a switch to another sub-tab or to
/// Details.
///
/// What it shows is worked out once, as the tab is made, from the detail,
/// the chosen sub-tab's state and the [controller] (#517). The page's
/// `semanticChildCount` is [rowCount], from that same value: the rows of
/// the sub-tab shown, numbered from its first. The line saying how many
/// games a run of offers is offering and how the pool's last write went are
/// [EventGamesFooter]'s, in the page's footer on either tab; so is the
/// stale-data banner of the sub-tab shown, after a failed read of what it
/// still shows, while this tab is selected.
///
/// ## Writes
///
/// Offer games and Take back are direct writes, each disabled offline
/// through [BgeOnlineOnly], carrying the reason as its hint, with the
/// reason drawn once in the header, after Offer games where it is built.
/// Like the roster's controls they are disabled while a
/// detail read runs, whose answer landing after the write would show the
/// event as it was (#589), while the screen's own request is out or the
/// event is deleted ([acting]), and while another of the pool's writes is
/// out. The pool's own reads hold nothing back.
///
/// Take back is held, inert, from its press until its take-back is over,
/// wherever it would otherwise be unavailable, so it keeps focus
/// ([TakeBackButton]). On the viewer's own row it sends at once; on
/// someone else's it asks first, naming the game and whose it is, since
/// only they can offer it again (#518). Then it waits for any running
/// detail read to end ([readEnded]), and sends only if the viewer may still
/// take that game back and it is still in the pool; otherwise nothing is
/// sent, and the footer says so. When the row leaves, focus is handed on as
/// [EventGamesTabScope] says.
///
/// Offer games opens the Offer games page ([onOfferGames]), and sends what
/// it answers the same way: once any running detail read has ended, as a
/// run of offers for the viewer's row, only if the viewer may still offer
/// games; otherwise nothing is sent, and the footer says so. It is held,
/// inert, from its press through the run, so the focus the page hands it
/// back as it closes stays on it.
///
/// Nominate (#517) is a direct write to the nominations, disabled offline
/// the same way. It is disabled, saying why, where the nominations' first
/// read failed or they aren't shown to the viewer, where a nominate's lost
/// answer couldn't be checked, where whoever brings the game isn't going, or
/// where the row is nominated already, or its game in the lineup, for
/// everything it could be; and with nothing to say while a detail read runs,
/// the screen's own request is out, a nominations write is out, or the
/// nominations' first read is out, before which nothing says what a row
/// supplies. Its scope is the date view's (#1042): under a date, for that
/// date, and under Every date, or on an event with no row of dates, for the
/// whole event, asking nothing. Under a date that can no longer be
/// nominated for, started or cancelled, it is disabled, saying so. It sends
/// as Take back does, once any
/// running detail read has ended, and only if it still may ([nominateGame]).
/// It is held, inert, from its press through its nomination, as Offer games
/// is through its run ([NominateButton]).
///
/// Add to lineup (#519) is a direct write to the lineup, on anyone's copy,
/// disabled offline the same way, and where whoever brings the game isn't
/// going, saying why. Its scope is the date view's, as Nominate's is; with
/// no row of dates, its dialog asks whether it is for the whole event or
/// the one date, and, always, what it is played as. It
/// sends as Nominate does, and is held the same way ([addToLineup],
/// [AddToLineupButton]).
///
/// ## The filter
///
/// It narrows as it is changed, on the device ([filterPool]): the search, of
/// the title and the subtitle, on every edit; the people in *Whose games* as
/// each is chosen; and the facets of Filters' sheet as each is set (#851),
/// the sheet Offer games has ([showGameFilterSheet]): content type, platform
/// type, medium, publish year, players and play time, each of which can be
/// flipped. Each person chosen shows a chip under the field, which removes
/// them ([InUseChips], the chips of Collection's filters in use), and each
/// facet in use a chip under those ([GameFiltersInUse]). A chip's own press
/// hands focus to the chip in its place, else the one before it, else
/// People for a person's and Filters for a facet's, while focus is free.
/// *Whose games* and the sheet, closed, hand focus back to the button that
/// opened them. While the filter narrows a pool that has games, the count of
/// what it keeps is a live region.
class EventGamesTab extends StatelessWidget {
  EventGamesTab({
    required this.detail,
    required this.games,
    required this.controller,
    required this.acting,
    required this.now,
    this.nominations,
    this.lineup,
    this.onOfferGames,
    super.key,
  }) : _body = _GamesBody.of(detail, games, nominations, lineup, controller);

  final EventDetailReady detail;
  final EventGamesState games;

  /// The nominations' state (#517). Null shows no Nominations section, and
  /// the pool alone.
  final EventNominationsState? nominations;

  /// The lineup's state (#519). Null shows no Lineup section, and the pool
  /// alone.
  final EventLineupState? lineup;

  /// The tab's own state, from the screen's [EventGamesTabScope].
  final EventGamesTabController controller;

  /// Whether the screen's own request is out, or the event is deleted.
  final bool acting;

  /// The screen's clock, read as the tab builds, and again as a nominate's
  /// dialog closes (#517).
  final DateTime Function() now;

  /// Opens the Offer games page. Null builds no Offer games button.
  final OpenOfferGames? onOfferGames;

  /// What the tab shows, worked out once as it is made.
  final _GamesBody _body;

  /// Key on the sliver that holds the sub-tabs' bar (#945).
  static const _sectionBarKey = ValueKey<String>('event_games.section_bar');

  /// Key on the sliver that holds the row of dates (#1042).
  static const _dateRowKey = ValueKey<String>('event_games.date_row');

  /// Key on the Nominations section, so the pool's slivers never take its
  /// place as the sub-tabs swap (#945).
  static const _nominationsKey = ValueKey<String>('event_games.nominations');

  /// Key on the Lineup section, as on the Nominations section (#519).
  static const _lineupKey = ValueKey<String>('event_games.lineup');

  /// Key on the header's sliver, so it keeps its state, and its chips their
  /// focus, as what is under it changes.
  static const _headerKey = ValueKey<String>('event_games.header');

  /// How many rows the tab shows: those of the sub-tab shown (#945), none
  /// while it shows a state. The `semanticChildCount` of the page while it
  /// shows the tab.
  int get rowCount => _body.rowCount;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    final now = this.now();
    // Nominate's choices, the same for every row: the date view's, none
    // offered where its mode offers no Nominate (#1042, #519).
    final scopes = nominateChoicesIn(
      detail,
      view: controller.dateView,
      now: now,
    );
    // Add to lineup's (#519), the same for every row and for Lineup's Add a
    // game: none where no choice's mode takes a direct add from this viewer
    // (#1070), or there is no lineup to add to.
    final addScopes = lineup == null
        ? null
        : lineupAddChoicesIn(detail, view: controller.dateView);
    final names = _body.names;
    final gate = offerGamesGate(detail);
    // Take back on someone else's row (#518), where the viewer may take
    // back anyone's game.
    final anyGame = canTakeBackAnyGame(detail);
    final viewerId = detail.detail.attendance?.id;
    // As the roster's controls are (#589): not while a detail read runs, the
    // screen's own request is out or the event is deleted, nor while another
    // of the pool's writes is out.
    final writable = !detail.reading && !acting && !games.busy;
    final nominations = this.nominations;
    // Whether the view's mode is known (#1063): until it is, a pool row's
    // main action is not yet known either, Take back included, which is
    // its main action only where neither Nominate nor Add to lineup is.
    final modeKnown = viewMode(detail, controller.dateView) != null;

    return SliverMainAxisGroup(
      slivers: [
        // The row of dates (#1042) above the sub-tabs it chooses for, where
        // the event has one ([EventGamesTabController.dateView]). A date
        // chosen builds the page again, which listens to the controller.
        if (nominations != null && lineup != null)
          SliverToBoxAdapter(
            key: _dateRowKey,
            child: ListenableBuilder(
              listenable: controller,
              builder: (context, _) => switch (controller.dateView) {
                final view? => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    EventGamesDateRow(
                      dates: detail.detail.snapshot.occurrences,
                      selected: view,
                      onSelected: controller.chooseDate,
                      now: now,
                    ),
                    const BgeGap.md(),
                  ],
                ),
                null => const SizedBox.shrink(),
              },
            ),
          ),
        // The sub-tabs' bar (#945), where there are sub-tabs to show: with no
        // nominations' or lineup's state the pool shows alone, with no bar.
        // Keyed, so it keeps its place, and the sub-tab chosen its focus, as
        // the sub-tabs swap under it. The controller is read as the tab is
        // made: the scope replaces it when the motion setting changes.
        if (nominations != null && lineup != null)
          SliverToBoxAdapter(
            key: _sectionBarKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                EventGamesSectionBar(
                  key: EventDetailScreen.sectionBarKey,
                  sections: controller.visibleSections,
                  controller: controller.sections,
                  // The sub-tab already shown, chosen, ends a hold too,
                  // which changes no index (#1066).
                  onTap: (_) => controller.releaseSection(),
                ),
                const BgeGap.lg(),
              ],
            ),
          ),
        // What the sub-tab shown shows, in one focus area: focus in it is
        // the user at work there, which a held sub-tab's move waits for
        // (#1066). It draws nothing, and adds no node to the semantics tree.
        Focus(
          focusNode: controller.sectionArea,
          includeSemantics: false,
          child: SliverMainAxisGroup(
            slivers: [
              if (_body.lineup case final shown?)
                EventLineupSection(
                  key: _lineupKey,
                  body: shown.body,
                  groups: shown.groups,
                  detail: detail,
                  state: shown.state,
                  controller: controller,
                  now: now,
                  names: names,
                  addScopes: addScopes,
                  acting: acting,
                  clock: this.now,
                ),
              if (_body.nominations case final shown?)
                EventNominationsSection(
                  key: _nominationsKey,
                  body: shown.body,
                  rows: shown.rows,
                  total: shown.total,
                  detail: detail,
                  state: shown.state,
                  controller: controller,
                  pool: games.games,
                  poolRead: controller.isPoolRead(games),
                  acting: acting,
                  now: now,
                ),
              if (_body.pool case (:final body, :final rows)) ...[
                if (body != EventPoolBody.hidden &&
                    body != EventPoolBody.loading)
                  SliverToBoxAdapter(
                    key: _headerKey,
                    child: _PoolHeader(
                      controller: controller,
                      games: games,
                      gate: gate,
                      anyGame: anyGame,
                      viewerId: viewerId,
                      names: names,
                      writable: writable,
                      shown: rows.length,
                      onOfferGames: onOfferGames,
                    ),
                  ),
                switch (body) {
                  EventPoolBody.hidden => BgeStateSliver(
                    child: BgeEmptyState(
                      icon: Icons.visibility_off_outlined,
                      title: l10n.eventsGamesHiddenTitle,
                    ),
                  ),
                  EventPoolBody.loading => BgeStateSliver(
                    child: BgeLoadingState(label: l10n.eventsGamesLoading),
                  ),
                  EventPoolBody.failed => BgeStateSliver(
                    child: BgeErrorState(
                      icon: Icons.cloud_off_outlined,
                      title: l10n.eventsGamesFailedTitle,
                      body: l10n.eventsGamesFailedBody,
                      retryLabel: l10n.eventsRefreshRetry,
                      retryProgressLabel: l10n.eventsRefreshInProgress,
                      retryKey: EventDetailScreen.poolRetryKey,
                      retrying: games.refreshing,
                      onRetry: () => retryEventGamesPool(context),
                    ),
                  ),
                  EventPoolBody.rosterFailed => BgeStateSliver(
                    child: BgeErrorState(
                      icon: Icons.cloud_off_outlined,
                      title: l10n.eventsGamesFailedTitle,
                      body: l10n.eventsGamesFailedBody,
                      retryLabel: l10n.eventsRefreshRetry,
                      retryProgressLabel: l10n.eventsRefreshInProgress,
                      retryKey: EventDetailScreen.poolRetryKey,
                      retrying: detail.refreshing,
                      // The event's read brings the roster, whose end reads
                      // the pool.
                      onRetry: () => context.read<EventDetailBloc>().add(
                        const EventDetailRetryRequested(),
                      ),
                    ),
                  ),
                  EventPoolBody.empty => BgeStateSliver(
                    child: BgeEmptyState(
                      icon: Icons.casino_outlined,
                      title: l10n.eventsGamesEmptyTitle,
                      body: l10n.eventsGamesEmptyBody,
                    ),
                  ),
                  EventPoolBody.noMatches => BgeStateSliver(
                    child: BgeEmptyState(
                      icon: Icons.search_off_outlined,
                      title: l10n.eventsGamesNoMatchesTitle,
                      action: OutlinedButton(
                        key: EventDetailScreen.poolClearFiltersKey,
                        focusNode: controller.clearFiltersFocus,
                        onPressed: () => controller.clearFilters(context),
                        child: Text(l10n.eventsGamesClearFilters),
                      ),
                    ),
                  ),
                  EventPoolBody.rows => EventGamesRowLines<OfferedGame>(
                    items: rows,
                    keyOf: (game) => EventDetailScreen.poolRowKey(game.id),
                    identityOf: (game) => OfferedCopyEntry(game.id),
                    itemBuilder: (context, game) {
                      // The row's rules, which its quick look builds by too
                      // (#957).
                      final gates = poolRowGates(
                        l10n,
                        game: game,
                        detail: detail,
                        games: games,
                        nominations: nominations,
                        controller: controller,
                        names: names,
                        acting: acting,
                        scopes: scopes,
                        addScopes: addScopes,
                        now: now,
                        lineup: lineup,
                      );
                      final buttons = poolRowButtons(
                        context,
                        game: game,
                        gates: gates,
                        controller: controller,
                        viewerId: viewerId,
                        names: names,
                        clock: this.now,
                      );
                      // Under a host-only view, Add to lineup takes Nominate's
                      // place (#519).
                      final add = gates.addToLineup?.onRow ?? false
                          ? buttons.addToLineup
                          : null;
                      final nominate = buttons.nominate;
                      return _PoolRow(
                        game: game,
                        area: controller.poolRowArea(game.id),
                        head: controller.rowHeadFocus(
                          OfferedCopyEntry(game.id),
                        ),
                        who: gates.who,
                        nominated: gates.nominatedLine,
                        // Why the main action can't be pressed: the one
                        // reason its hint says for the ear (STYLE_GUIDE §4),
                        // where its label doesn't draw it already, as
                        // Nominated does (#947). Take back's, where it is that
                        // action, says what the game still supplies (#905).
                        note: !modeKnown
                            ? null
                            : add != null
                            ? gates.addToLineup?.reason
                            : nominate != null
                            ? gates.nominate?.drawnReason
                            : gates.takeBack?.blockedReason,
                        // One main action (#946): Nominate where the viewer
                        // is offered it, or Add to lineup in its place, else
                        // Take back where they may take it back. Take back
                        // beside either is the quick look's, and so is every
                        // one while the view's mode is unknown (#1063): none
                        // shows, then gives way.
                        action: !modeKnown
                            ? null
                            : add ?? nominate ?? buttons.takeBack,
                      );
                    },
                  ),
                },
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// The people offering games, as *Whose games* and the chips list them: the
/// viewer first, then the roster's order, then anyone else in the pool's,
/// and anyone chosen whose games have left. Each named as their chip names
/// them.
List<PoolPerson> _poolPeople(
  EventsLocalizations l10n, {
  required List<OfferedGame> games,
  required Set<String> chosen,
  required String? viewerId,
  required Map<String, String?> names,
}) {
  final offering = {for (final game in games) game.attendeeId, ...chosen};
  final order = <String>[
    ?viewerId,
    ...names.keys,
    for (final game in games) game.attendeeId,
    ...chosen,
  ];
  final seen = <String>{};
  return [
    for (final id in order)
      if (offering.contains(id) && seen.add(id))
        (
          id: id,
          label: id == viewerId
              ? l10n.eventsGamesPersonYou
              : names[id] ?? l10n.eventsAttendeeSomeoneStart,
        ),
  ];
}

/// The tab's header: Offer games, the search, People, "Not mine" and
/// Filters (#851), the people chosen, the facets in use, and the count while
/// the filter narrows a pool that has games. Each row of chips is always in
/// the tree, drawing nothing and spaced from above only while it shows a
/// chip, so that it is there to hand focus on after its last chip goes.
class _PoolHeader extends StatelessWidget {
  const _PoolHeader({
    required this.controller,
    required this.games,
    required this.gate,
    required this.anyGame,
    required this.viewerId,
    required this.names,
    required this.writable,
    required this.shown,
    this.onOfferGames,
  });

  final EventGamesTabController controller;
  final EventGamesState games;
  final OfferGamesGate gate;

  /// Whether the viewer may take back anyone's game (#518), so Take back
  /// is built on other people's rows too.
  final bool anyGame;
  final String? viewerId;
  final Map<String, String?> names;

  /// Whether a write may be sent now, connection aside.
  final bool writable;

  /// How many rows the filter keeps.
  final int shown;
  final OpenOfferGames? onOfferGames;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    final tokens = BgeTokens.of(context);
    final offline = BgeConnectivityScope.offlineOf(context);
    final filter = controller.filter;
    final facets = gameFiltersInUseCount(
      filter.game,
      options: eventGameFilterOptions,
    );
    final viewerId = this.viewerId;
    final open = onOfferGames;
    final people = _poolPeople(
      l10n,
      games: games.games,
      chosen: filter.attendeeIds,
      viewerId: viewerId,
      names: names,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (gate != OfferGamesGate.hidden && open != null) ...[
          _OfferGamesButton(
            area: controller.offerArea,
            notGoing: gate == OfferGamesGate.notGoing,
            enabled: gate == OfferGamesGate.open && writable,
            runOver:
                games.sending == null && games.load != EventGamesLoad.loading,
            onPressed: () => _offer(context, open),
          ),
          const BgeGap.md(),
        ],
        // Once for the tab, after Offer games where it is built: it, each
        // Nominate and each Take back carry it as their hint. Take back can
        // be built where Offer games isn't, on other people's rows (#518).
        if (offline && (gate != OfferGamesGate.hidden || anyGame)) ...[
          const BgeOnlineOnlyNote(),
          const BgeGap.md(),
        ],
        Focus(
          focusNode: controller.searchArea,
          includeSemantics: false,
          child: BgeSearchField(
            // A new field, empty, only when the filter is cleared from
            // outside it.
            key: ValueKey<int>(controller.searchEpoch),
            fieldKey: EventDetailScreen.poolSearchKey,
            label: l10n.eventsGamesSearchLabel,
            clearLabel: l10n.eventsGamesSearchClear,
            initial: filter.query,
            onChanged: controller.setQuery,
          ),
        ),
        const BgeGap.sm(),
        Wrap(
          spacing: tokens.spaceSm,
          runSpacing: tokens.spaceSm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              key: EventDetailScreen.poolPeopleKey,
              focusNode: controller.peopleFocus,
              onPressed: people.isEmpty
                  ? null
                  : () => unawaited(_choosePeople(context, people)),
              icon: const Icon(Icons.people_outline),
              label: Text(l10n.eventsGamesPeople(filter.attendeeIds.length)),
            ),
            if (viewerId != null)
              FilterChip(
                key: EventDetailScreen.poolNotMineKey,
                chipAnimationStyle: BgeMotion.chipAnimationStyleOf(context),
                label: GameFilterChipLabel(l10n.eventsGamesNotMine),
                selected: controller.isNotMine(viewerId),
                onSelected: (on) => controller.setNotMine(viewerId, on: on),
              ),
            GameFiltersButton(
              count: facets,
              semanticsLabel: l10n.eventsGamesFiltersNamed(facets),
              focusNode: controller.filtersFocus,
              onPressed: () => unawaited(_openFilters(context)),
            ),
          ],
        ),
        // A chip per person chosen, which lets them go. Always in the tree,
        // drawing nothing without a chip, so that it is there to hand focus
        // to People after its last chip goes. Spaced from above only while
        // it shows chips.
        Padding(
          padding: EdgeInsets.only(
            top: filter.attendeeIds.isEmpty ? 0 : tokens.spaceSm,
          ),
          child: InUseChips<PoolFilter>(
            value: filter,
            chips: [
              for (final person in people)
                if (filter.attendeeIds.contains(person.id))
                  if (_chosenLabel(l10n, person, filter) case final label)
                    (
                      id: person.id,
                      key: EventDetailScreen.poolInUseKey(person.id),
                      label: label,
                      semanticsLabel: null,
                      removeLabel: l10n.eventsGamesPersonRemove(label),
                      without: filter.withoutPerson(person.id),
                    ),
            ],
            onRemove: (chip) => controller.choose(chip.id, chosen: false),
            onEmptied: controller.peopleFocus.requestFocus,
          ),
        ),
        // A chip per facet in use (#851), which clears it, under the
        // people's: the same rule, handing focus to Filters after its last.
        Padding(
          padding: EdgeInsets.only(top: facets > 0 ? tokens.spaceSm : 0),
          child: GameFiltersInUse(
            filter: filter.game,
            options: eventGameFilterOptions,
            onChanged: controller.setGameFilter,
            onEmptied: controller.filtersFocus.requestFocus,
          ),
        ),
        // With nothing offered there is nothing to count.
        if (filter.narrows && games.games.isNotEmpty) ...[
          const BgeGap.sm(),
          // A filter applied takes a live region on the text that changed.
          Semantics(
            key: EventDetailScreen.poolCountKey,
            container: true,
            liveRegion: true,
            child: Text(
              l10n.eventsGamesCount(shown, games.games.length),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ],
        const BgeGap.md(),
      ],
    );
  }

  /// How the chip of [person], chosen in [filter], names them: as *Whose
  /// games* does, or, while the people chosen are left out, with "Not".
  String _chosenLabel(
    EventsLocalizations l10n,
    PoolPerson person,
    PoolFilter filter,
  ) => !filter.leaveOut
      ? person.label
      : person.id == viewerId
      ? l10n.eventsGamesPersonYouLeftOut
      // Mid-phrase, so the unnamed form for there.
      : l10n.eventsGamesPersonLeftOut(
          names[person.id] ?? l10n.eventsAttendeeSomeone,
        );

  /// Opens the Offer games page with the collection entries the viewer's
  /// own rows hold, so it can show them as already offered and pick none of
  /// them twice, and the date the tab is on, which the page's location
  /// keeps (#1064); and sends the games it answers with (#516). Completes
  /// true when a run was sent, and false when nothing was.
  ///
  /// No picks, or Back, send nothing and say nothing. With picks, the send
  /// waits for any running detail read to end ([readEnded]), then goes for
  /// the event, the viewer's row and the roster as the detail shows them
  /// then, whose ids a reconcile can have moved (#499), but only if the
  /// viewer may still offer games: otherwise nothing is sent, and the
  /// footer says the picks weren't offered, as Take back's drop does.
  Future<bool> _offer(BuildContext context, OpenOfferGames open) async {
    // Read before anything is awaited: the page covers the tab, and a
    // rebuild can take this context with the header.
    final detail = context.read<EventDetailBloc>();
    final pool = context.read<EventGamesBloc>();
    final viewerId = this.viewerId;
    final picks = await open(
      context,
      OfferGamesArgs(
        offeredCollectionIds: {
          for (final game in games.games)
            if (game.attendeeId == viewerId) game.collectionId,
        },
        date: controller.dateQuery,
      ),
    );
    if (picks == null || picks.isEmpty || pool.isClosed) return false;

    final state = await readEnded(detail);
    if (state is! EventDetailReady || pool.isClosed) return false;
    final viewer = state.detail.attendance;
    if (offerGamesGate(state) != OfferGamesGate.open || viewer == null) {
      pool.add(const EventGamesWriteDropped(EventGamesWrite.offer));
      return false;
    }
    // One write at a time; the bloc would ignore this one.
    if (pool.state.busy) return false;
    pool.add(
      EventGamesOffered(
        state.detail.snapshot.event.id,
        viewer.id,
        picks,
        attendeeIds: poolReadIds(state.detail),
      ),
    );
    return true;
  }

  /// Opens *Whose games*, and puts focus back on People once it has closed.
  Future<void> _choosePeople(
    BuildContext context,
    List<PoolPerson> people,
  ) async {
    final focus = controller.peopleFocus;
    await showEventPoolPeopleSheet(
      context,
      controller: controller,
      people: people,
    );
    if (focus.context != null) focus.requestFocus();
  }

  /// Opens the filter sheet on the pool's facets (#851), each change applied
  /// as it is made, and puts focus back on Filters once it has closed, where
  /// Filters is still built: a node asked while it isn't would take focus
  /// whenever it is built again.
  Future<void> _openFilters(BuildContext context) async {
    final focus = controller.filtersFocus;
    await showGameFilterSheet(
      context,
      initial: controller.filter.game,
      options: eventGameFilterOptions,
      onChanged: controller.setGameFilter,
    );
    if (focus.context?.mounted ?? false) focus.requestFocus();
  }
}

/// Offer games (#516). Opens the Offer games page, and is held through the
/// run of offers the page answers with, as Add people is through its add.
///
/// The page hands the focus back to it as it closes, just before the run
/// goes out, and a disabled button can't hold focus (#607). So while it is
/// unavailable after its own press, through the run, it stays enabled and
/// ignores presses, saying it is offering. While it is unavailable for
/// another reason, another of the pool's writes, a detail read or the
/// screen's own request, it is disabled; offline too, through
/// [BgeOnlineOnly] (#49), and while the viewer has answered Not going, with
/// that reason as its hint and under it. The press is held through
/// [HeldPress], and forgotten as soon as the page answers with nothing to
/// send, the first time the button is built available after its run went
/// out, or once the run and the read of the pool after it are over
/// ([runOver]), whatever else is running then. The read of the pool after
/// its run holds it back no more than any read of the pool holds back the
/// tab's other controls: the run over, it is available through that read,
/// and a press then opens the page. A detail read still running as the run
/// ends, which the run didn't start, keeps it from being available, and
/// once [runOver] it is disabled then, as any control is.
class _OfferGamesButton extends StatefulWidget {
  const _OfferGamesButton({
    required this.area,
    required this.notGoing,
    required this.enabled,
    required this.runOver,
    required this.onPressed,
  });

  /// Holds the button, so a hand-off can find it.
  final FocusNode area;
  final bool notGoing;

  /// Whether it may be pressed, connection aside: false while another
  /// of the pool's writes is out, a detail read runs, or the screen's own
  /// request is out.
  final bool enabled;

  /// Whether no run of offers is out and no read of the pool is running,
  /// as the read a run's end starts is: once a run went out, its own
  /// action is over, if the button wasn't let go sooner by being built
  /// available.
  final bool runOver;

  /// Opens the page and sends what it answers. Completes true when a run
  /// was sent, and false when nothing was.
  final Future<bool> Function() onPressed;

  @override
  State<_OfferGamesButton> createState() => _OfferGamesButtonState();
}

class _OfferGamesButtonState extends State<_OfferGamesButton>
    with HeldPress<_OfferGamesButton> {
  @override
  bool get heldActionOver => widget.runOver;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    final theme = Theme.of(context);
    final offline = BgeConnectivityScope.offlineOf(context);
    final notGoing = widget.notGoing;
    final reason = notGoing ? l10n.eventsGamesOfferNotGoing : null;
    // Offline, or not going, it is disabled, pressed or not: no press made
    // it so (#49).
    final inert = heldInert(
      available: widget.enabled && !notGoing && !offline,
      disabled: offline || notGoing,
    );
    final label = inert
        ? l10n.eventsGamesOfferInProgress
        : l10n.eventsGamesOffer;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Focus(
          focusNode: widget.area,
          includeSemantics: false,
          child: BgeOnlineOnly(
            enabled: (widget.enabled && !notGoing) || inert,
            showNote: false,
            child: Semantics(
              hint: reason,
              child: BgeInertButton(
                inert: inert,
                label: label,
                onPressed: (widget.enabled && !notGoing && !offline) || inert
                    ? () => unawaited(holdPress(widget.onPressed))
                    : null,
                builder: (context, focusNode, onPressed) => FilledButton.icon(
                  key: EventDetailScreen.offerGamesKey,
                  focusNode: focusNode,
                  onPressed: onPressed,
                  icon: inert ? const HeldSpinner() : const Icon(Icons.add),
                  label: Text(label),
                ),
              ),
            ),
          ),
        ),
        if (reason != null) ...[
          const BgeGap.xs(),
          // Its hint already says it.
          ExcludeSemantics(
            child: Text(
              reason,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// One offered copy (#516), compact (#946): its picture, its name, the
/// title with the subtitle where it has one ([gameName], #851), and one
/// status line, who brings it ([who]) and, where [nominated] says so,
/// "Nominated" after it (#947), spoken with a comma; as one button, which
/// opens the copy's quick look (#957, [EventGameRowHead]), focused through
/// [head]. Then its one main action, a node of its own ([action]): Nominate
/// where the viewer is offered it, or Add to lineup in its place under a
/// host-only view (#519), else Take back where they may take it back. Then
/// [note], why that action can't be pressed, which its hint already says.
/// Where it is played, what it supplies, and Take back beside Nominate or
/// Add to lineup, are the quick look's. The whole row is held by [area], so a
/// row that leaves can say it held focus
/// ([EventGamesTabController.poolChanged]).
class _PoolRow extends StatelessWidget {
  const _PoolRow({
    required this.game,
    required this.area,
    required this.head,
    required this.who,
    required this.nominated,
    this.note,
    this.action,
  });

  final OfferedGame game;

  /// Holds the row ([EventGamesTabController.poolRowArea]).
  final FocusNode area;

  /// The focus of the row's head ([EventGamesTabController.rowHeadFocus]).
  final FocusNode head;

  /// Who brings it, as its status line says it.
  final String who;

  /// Whether its status line says Nominated: it supplies a live nomination
  /// and Nominate, which says so where it can't be pressed, isn't there to
  /// (#947).
  final bool nominated;

  /// Drawn under the main action, and left out of the semantics tree.
  final String? note;

  /// Its main action, Nominate, Add to lineup or Take back, where it has
  /// one.
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    final theme = Theme.of(context);
    final tokens = BgeTokens.of(context);
    final quiet = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final action = this.action;
    final note = this.note;

    return Focus(
      focusNode: area,
      includeSemantics: false,
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: tokens.spaceSm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            EventGameRowHead(
              key: EventDetailScreen.poolRowHeadKey(game.id),
              thumbnail: game.thumbnail,
              title: gameName(l10n, game.title, game.subtitle),
              entry: OfferedCopyEntry(game.id),
              focusNode: head,
              lines: [
                if (nominated)
                  Text(
                    l10n.eventsPoolStatusNominated(who),
                    key: EventDetailScreen.poolNominatedKey(game.id),
                    // The symbol between the two would be read out.
                    semanticsLabel: l10n.eventsPoolStatusNominatedSpoken(who),
                    style: quiet,
                  )
                else
                  Text(who, style: quiet),
              ],
            ),
            // Outside the head, whose one button can't hold another (#957),
            // and inset past the cover, so the action and its note line up
            // under the title and the status line.
            Padding(
              padding: EdgeInsetsDirectional.only(
                start: BgeThumbnail.listExtent + tokens.spaceMd,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ?action,
                  if (note != null)
                    // The action's hint already says it.
                    ExcludeSemantics(
                      child: Text(
                        note,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
