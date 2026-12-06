import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_catalog/l10n/game_catalog_localizations.dart';
import 'package:game_catalog/src/bloc/game_search_bloc.dart';
import 'package:game_catalog/src/bloc/game_search_event.dart';
import 'package:game_catalog/src/bloc/game_search_state.dart';
import 'package:game_catalog/src/expansions/expansion_checklist_cubit.dart';
import 'package:game_catalog/src/picks/import_picks_bar.dart';
import 'package:game_catalog/src/picks/import_picks_cubit.dart';
import 'package:game_catalog/src/picks/import_picks_popup.dart';
import 'package:game_catalog/src/picks/import_picks_state.dart';
import 'package:game_catalog/src/quick_look/game_quick_look.dart';
import 'package:game_catalog/src/quick_look/game_quick_look_seed.dart';
import 'package:game_catalog/src/quick_look/quick_look_layout.dart';
import 'package:game_catalog/src/quick_look/search_hit_quick_look.dart';
import 'package:game_catalog/src/screens/game_detail_collection.dart';
import 'package:game_catalog/src/search/data_gateway_search_grant.dart';
import 'package:game_catalog/src/widgets/catalog_facts.dart';
import 'package:game_catalog/src/widgets/catalog_game_row.dart';
import 'package:game_catalog/src/widgets/catalog_slivers.dart';
import 'package:game_catalog/src/widgets/game_import_panel.dart';
import 'package:game_catalog/src/widgets/summary_text.dart';
import 'package:game_filters/game_filters.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// Searches this server and its DataGateways by title (#42).
///
/// One page of results, in two sections: what this server holds, then what
/// its DataGateways found. Each result opens a quick look over the page, not
/// an import or a page (#713). A game the server holds, from either section,
/// opens its [GameQuickLook], read by its id, whose title goes to [onOpen]
/// (#798). A DataGateway result it doesn't hold opens a [SearchHitQuickLook],
/// drawn from the hit alone.
///
/// A DataGateway result's quick look also offers Import, or Re-import for a
/// game the server holds, with the expansions the user ticks: a
/// [GameImportPanel] around the quick look, with its checklist under the
/// description and its button, which counts the expansions ticked, pinned
/// under the scroll view (#1037). It is there only when [access] allows
/// `create` on `Game` as the quick look opens. The game the import makes
/// opens through [onOpen]. Opening a quick look is a read, so every row
/// opens one offline too; only the import waits for the connection.
///
/// ## As results arrive
///
/// Given a [streamSource], the screen opens one channel on the server's
/// socket, and its searches stream in as each source answers (#473). This
/// server's own rows come first, all at once. Each DataGateway's rows join
/// the end of its own run as they arrive, and while the search runs, the
/// data sources section ends in a row saying so: a section's loading tail,
/// not a [BgeLoadingState]. The page's footer says it too, and then how
/// many were found, for a screen reader (see below), so the row in the list
/// is drawn and left out of the semantics tree. Until a row has arrived,
/// both say only that the search goes on, and the result count waits. Both
/// lists are keyed by result, so a row keeps its element, and the focus on
/// it, as rows arrive above it and push it down. A search that ends before
/// every source answered keeps what it found, and says some results may be
/// missing. Over REST the answer arrives whole, as it always did.
///
/// ## What a screen reader hears
///
/// Two things, each through a live region and none of it moving focus from
/// the field the user is typing in: the first results, and the end of the
/// search (#473).
///
/// - **An answer that comes whole is both at once:** one over REST, or from
///   this device. The result count sits in a live region above the results,
///   on screen as the answer lands, so it is announced as "12 results".
/// - **A search that streams says both from the page's footer,** which is
///   always built and on screen. A live region among the results would not
///   be heard once the user had scrolled away from it, and the answers of a
///   stream arrive while they may have. The footer says the search goes on,
///   heard as the first rows arrive, with this server's half or after it,
///   and then the final count, heard once as the search ends. Before the
///   first row it is quiet, as the search was heard as it began. The count
///   above the results says nothing for such a search: the answer says
///   whether it streamed ([GameSearchReady.streamed]).
///
/// The page's scroll view counts the result rows, not the headings, for
/// "result 3 of 12", and the count grows as rows arrive.
///
/// ## When the DataGateways are left out
///
/// A user the server refuses the DataGateways, or a session that never asks
/// them, still gets this server's games (#795). Under the data sources
/// heading, a quiet note takes the place of their rows: the server's own
/// message where one came, kept as sent, and the client's copy of the same
/// words where none did. The page's footer says it too, and that is what a
/// screen reader hears, once, as the answer lands: the note in the list sits
/// after this server's rows, and a page of them takes it out of the
/// semantics tree before it could be heard (see [_SearchFooter]). No
/// still-searching row follows it, in the list or the footer, as no
/// DataGateway is being searched (#473). A refused search that streams says
/// its end from the footer too, above the note. One whose sources left out
/// this server asked nothing at all, so the note stands alone: no count and
/// no "no games match", which would say a search ran (#634).
///
/// ## Filters
///
/// A Filters button beside the field opens a sheet holding every control
/// (#474), and each filter in use shows as a chip under the field, which
/// clears it. The filter lasts while the screen is open. The sheet, the
/// button and the chips are `game_filters`' (#715), with their default
/// options: the screen holds the search's filter in its bloc, wraps it in a
/// [CollectionFilter] for them, and searches with the
/// [CollectionFilter.game] of what they hand back.
///
/// The sheet also has a Sources section, and each source chosen shows as a
/// chip beside the filters and counts on the button (#634): This server, the
/// DataGateways, or each DataGateway by name where [dataGateways] reads
/// them. A choice searches again over just what is chosen, and none chosen
/// asks every source.
///
/// ## Picking several games to import
///
/// Where [access] allows `create` on `Game`, read as the screen builds, a
/// Select toggle sits beside the Filters button where the field leaves room
/// for both. Where it leaves room for Filters alone, as on most phones,
/// Select goes under the field, so that Filters stays beside it; and where it
/// leaves room for neither, the two wrap together under it (#595). It puts the
/// DataGateway results into Select mode: a result the server doesn't hold
/// shows a checkbox, and a tap picks or unpicks it instead of opening its
/// quick look. A result the server holds opens its quick look as before,
/// where Re-import stays, unless it was picked before the server came to
/// hold it: that one shows picked until a tap unpicks it, on its own row or
/// on the row of this server's that stands for it. Where the session loses
/// the right meanwhile, the next build ends Select mode.
///
/// The picks are the screen's ([ImportPicksCubit]), kept across searches and
/// filters while it is open: a result a later search finds again shows
/// picked. At most [ImportPicksCubit.maxPicks] can be picked. At the limit,
/// an unpicked result keeps its tap, which does nothing, and says why as its
/// hint, and the bar says it too.
///
/// While selecting, a bar ends the page's footer ([ImportPicksBar]): the
/// count, Import, Clear and Cancel. The footer is always built, so the
/// results keep their scroll position, and the focus on a row, as the bar
/// comes and goes. Cancel, or Select pressed again, leaves the mode and
/// drops the picks, and gives focus to Select, wherever it was. Picking is
/// no write, so all of it works offline.
///
/// The bar's Import opens the picks in a pop-up ([showImportPicksPopup]):
/// every pick, whichever search found it, with its expansions to tick where
/// the session may ask the DataGateways, read as the pop-up opens, as a
/// quick look's import reads it. The pop-up imports them all and follows
/// each import until it is closed. Closed before its Import was pressed, it
/// changes nothing: the picks, and what was ticked for each, are there when
/// it opens again. Closed after, the picks are dropped and Select mode
/// ends, and each game the server holds by then shows as one it holds: its
/// row opens the game's quick look. A game's Open in the pop-up goes
/// through [onOpen], as a quick look's does.
class GameSearchScreen extends StatelessWidget {
  const GameSearchScreen({
    required this.remote,
    this.streamSource,
    this.cache,
    this.dataGateways,
    this.gone,
    this.onOpen,
    this.onGone,
    this.access,
    this.grant,
    this.watchOwned,
    super.key,
  });

  static const Key fieldKey = Key('catalog_search.field');
  static const Key clearKey = Key('catalog_search.clear');
  static const Key idleKey = Key('catalog_search.idle');
  static const Key loadingKey = Key('catalog_search.loading');
  static const Key countKey = Key('catalog_search.count');
  static const Key noResultsKey = Key('catalog_search.no_results');
  static const Key fromCacheBannerKey = Key('catalog_search.from_cache');
  static const Key errorKey = Key('catalog_search.error');
  static const Key deniedKey = Key('catalog_search.denied');

  /// The note under the data sources heading saying why none of their rows
  /// show (#795), where they would be.
  static const Key dataGatewaysRefusedKey = Key(
    'catalog_search.data_gateways_refused',
  );

  /// The footer's note saying the same, which is what a screen reader hears
  /// (#795).
  static const Key footerDataGatewaysRefusedKey = Key(
    'catalog_search.footer_data_gateways_refused',
  );
  static const Key missingSourcesKey = Key('catalog_search.missing_sources');
  static const Key unfilterableNoteKey = Key('catalog_search.unfilterable');
  static const Key stillSearchingKey = Key('catalog_search.still_searching');
  static const Key cutShortKey = Key('catalog_search.cut_short');

  /// The footer's word that the search is still running (#473).
  static const Key footerStillSearchingKey = Key(
    'catalog_search.footer_still_searching',
  );

  /// The footer's count of what a streamed search found, once it has ended
  /// (#473).
  static const Key footerCountKey = Key('catalog_search.footer_count');
  static const Key platformOfflineNoteKey = Key(
    'catalog_search.platform_offline',
  );

  // The filter controls' keys are `GameFilterKeys`' (#715); these name them
  // for the search's callers and tests.
  static const Key filtersButtonKey = GameFilterKeys.button;
  static const Key filterSheetKey = GameFilterKeys.sheet;
  static const Key clearAllKey = GameFilterKeys.clearAll;

  /// The filter sheet's chip for [type].
  static Key filterKey(ContentType type) => GameFilterKeys.contentType(type);

  /// The filter sheet's chip for [type].
  static Key platformFilterKey(PlatformType type) =>
      GameFilterKeys.platformType(type);

  /// The chip under the field for one filter in use: `content_<name>`,
  /// `platform_<name>`, `year`, `players` or `time`.
  static Key inUseKey(String id) => GameFilterKeys.inUse(id);

  /// A range's From or To field in the filter sheet: [range] is `year`,
  /// `players` or `time`, and [end] is `from` or `to`.
  static Key rangeFieldKey(String range, String end) =>
      GameFilterKeys.rangeField(_range(range), from: _from(end));

  /// The filter sheet's switch that keeps games with no value for [range].
  static Key includeUnknownKey(String range) =>
      GameFilterKeys.includeUnknown(_range(range));

  /// The filter sheet's choice of [band] for the play time.
  static Key bandKey(GameLengthBand band) => GameFilterKeys.band(band);

  /// The range a key's `year`, `players` or `time` names.
  static CollectionFacet _range(String range) => switch (range) {
    'year' => CollectionFacet.publishYear,
    'players' => CollectionFacet.playerCount,
    'time' => CollectionFacet.playTime,
    _ => throw ArgumentError.value(range, 'range', 'names no range'),
  };

  /// Whether a key's [end] is `from`, not `to`.
  static bool _from(String end) => switch (end) {
    'from' => true,
    'to' => false,
    _ => throw ArgumentError.value(end, 'end', 'is neither from nor to'),
  };

  /// Per-row key for a result this server holds:
  /// `catalog_search.server_<externalId>`.
  ///
  /// Held by the wrapper [BgeKeyedSliverList] puts around each row, not by
  /// the row, so a finder by it reaches the whole row (#549).
  static Key serverRowKey(String externalId) =>
      Key('catalog_search.server_$externalId');

  /// Per-row key for a DataGateway's result:
  /// `catalog_search.source_<sourceId>_<externalId>`.
  ///
  /// Held by the list's wrapper, as [serverRowKey] is.
  static Key sourceRowKey(String sourceId, String externalId) =>
      Key('catalog_search.source_${sourceId}_$externalId');

  /// The row of a DataGateway's result, which Select mode picks (#595): its
  /// [sourceRowKey].
  static Key pickRowKey(String gatewayId, String externalId) =>
      sourceRowKey(gatewayId, externalId);

  /// The toggle that puts the DataGateway results into Select mode, and
  /// takes them out of it (#595).
  static const Key selectKey = Key('catalog_search.select');

  /// The content types the filter offers, in this order: the board-game
  /// kinds, then the video-game ones.
  static const List<ContentType> filterTypes =
      GameFilterOptions.searchContentTypes;

  /// The platform types the filter offers, in the backend's order: every
  /// one but unknown, which names none.
  static const List<PlatformType> platformFilterTypes =
      GameFilterOptions.searchPlatformTypes;

  final GamesRemoteDataSource remote;

  /// Opens the channel on the server's socket that this screen's searches
  /// stream over (#473). Null searches over REST alone, as does a source
  /// whose session's connection has closed by the time the screen is built.
  final GameSearchStreamSource? streamSource;

  /// The user-session games cache, searched when the server cannot be
  /// reached. Null where there is none.
  final GameRepository? cache;

  /// Reads the DataGateways: each one's name, by id, and which of them a
  /// search may ask by name (#634). Null where the user may not read
  /// DataGateways; every DataGateway result then goes unnamed, and the
  /// Sources section offers the DataGateways as one choice.
  final Future<DataGatewayDirectory> Function()? dataGateways;

  /// Each game found gone, wherever it was opened, as it is found: it is
  /// taken down from the results. Null hears of none.
  final Stream<String>? gone;

  /// Opens a game this server holds: from its quick look's title, or once
  /// an import has made it. The context is the quick look's, which a page
  /// pushed from it removes once it has arrived. Null leaves the title plain
  /// text, and an import ends in place.
  final void Function(BuildContext context, String gameId)? onOpen;

  /// Told the id of a game a quick look finds gone. Null tells no one.
  final void Function(String gameId)? onGone;

  /// What this session may do on the server (#456), read as each quick look
  /// opens: `create` on `Game` offers a DataGateway result's import (#713).
  /// Null, as where the session has none to ask, offers none.
  final CallerAccessRepository? access;

  /// Whether this session may ask the DataGateways, and what the server
  /// said when it refused (#795). Null remembers for this screen alone; the
  /// shell passes the session's, so a refusal outlasts the screen.
  ///
  /// A quick look's import asks them for the game's expansions only while
  /// this says it may, and records a refusal here too: the bloc's
  /// [GameSearchBloc.grant] is the one both use.
  final DataGatewaySearchGrant? grant;

  /// What the user owns of a game's platforms, which the quick look of a
  /// game this server holds marks on its chips (#799). Null, as where the
  /// session can't write the collection, marks nothing.
  final WatchOwnedEntries? watchOwned;

  @override
  Widget build(BuildContext context) => MultiBlocProvider(
    providers: [
      BlocProvider<GameSearchBloc>(
        // The bloc owns the channel and closes it with itself, so the
        // channel goes when the screen does.
        create: (_) => GameSearchBloc(
          remote: remote,
          cache: cache,
          stream: _openChannel(),
          dataGateways: dataGateways,
          gone: gone,
          grant: grant,
        ),
      ),
      // The picks outlive each search and go with the screen (#595).
      BlocProvider<ImportPicksCubit>(create: _newPicks),
    ],
    child: _GameSearchPage(
      remote: remote,
      cache: cache,
      onOpen: onOpen,
      onGone: onGone,
      access: access,
      watchOwned: watchOwned,
    ),
  );

  /// The screen's picks, each with the expansions it can be imported with
  /// (#595). They are read from the DataGateway the result came from, as
  /// the quick look's are, under the search's grant, so a refusal either
  /// meets is kept for both (#795). Only results the server doesn't hold
  /// are picked, so an expansion it holds can't be ticked (#713).
  ImportPicksCubit _newPicks(BuildContext context) {
    final grant = context.read<GameSearchBloc>().grant;
    return ImportPicksCubit(
      newChecklist: (pick) => ExpansionChecklistCubit(
        remote: remote,
        target: GameExpansionsTarget.dataGateway(
          gatewayId: pick.source.id,
          externalId: pick.hit.externalId,
        ),
        tickOnServer: false,
        grant: grant,
      ),
    );
  }

  /// This screen's channel on the server's socket, or null where its
  /// searches go over REST: there is no [streamSource], or its session's
  /// connection has closed, as under a route built just before sign-out
  /// (#473).
  GameSearchChannel? _openChannel() {
    final source = streamSource;
    if (source == null) return null;
    try {
      return source.open();
      // The source throws StateError once its session's connection has
      // closed. That is a race with sign-out, not a fault, and REST can
      // still answer the screen's searches.
      // ignore: avoid_catching_errors
    } on StateError {
      return null;
    }
  }
}

class _GameSearchPage extends StatefulWidget {
  const _GameSearchPage({
    required this.remote,
    this.cache,
    this.onOpen,
    this.onGone,
    this.access,
    this.watchOwned,
  });

  final GamesRemoteDataSource remote;
  final GameRepository? cache;
  final void Function(BuildContext context, String gameId)? onOpen;
  final void Function(String gameId)? onGone;
  final CallerAccessRepository? access;
  final WatchOwnedEntries? watchOwned;

  @override
  State<_GameSearchPage> createState() => _GameSearchPageState();
}

class _GameSearchPageState extends State<_GameSearchPage> {
  /// The narrowest row, scaled by the text size, that holds the Filters
  /// button beside the field and leaves the field room for its label.
  static const double _besideFieldWidth = 320;

  /// What the Select toggle adds to that row to sit in it too, scaled the
  /// same way: its width, the same on and off, and the gap before it (#595).
  static const double _selectToggleWidth = 112;

  /// On the Select toggle, which keeps its element, and its focus, as the
  /// window's width moves it between the Filters button's line and one of
  /// its own (#595).
  final GlobalKey _selectToggle = GlobalKey(
    debugLabel: 'GameSearchScreen select toggle',
  );

  /// The refusal note's sliver (#795). Keyed, so the note keeps its node as
  /// slivers arrive above it, and a screen reader's place on it stays.
  static const Key _refusalSliverKey = Key(
    'catalog_search.data_gateways_refused_sliver',
  );

  final TextEditingController _query = TextEditingController();

  /// The Filters button's, which takes focus when the last chip under the
  /// field is removed, however the press arrived, if focus is free then
  /// (#715).
  final _filtersFocus = FocusNode(debugLabel: 'GameSearchScreen filters');

  /// The Select toggle's, which takes the focus held in the picks bar as
  /// the bar goes with Select mode (#595).
  final _selectFocus = FocusNode(debugLabel: 'GameSearchScreen select');

  @override
  void dispose() {
    _query.dispose();
    _filtersFocus.dispose();
    _selectFocus.dispose();
    super.dispose();
  }

  /// Whether this session may import games (#713), read now: it offers
  /// each quick look's Import, and Select (#595).
  bool get _mayImport =>
      widget.access?.current.allows(ResourceType.game, AccessAction.create) ??
      false;

  /// Whether a frame's callback will end Select mode for a right lost:
  /// see [_endSelectingAfterBuild].
  bool _endingSelect = false;

  /// Whether the pop-up that imports the picks is open: see
  /// [_endSelectingAfterBuild].
  bool _picksPopupOpen = false;

  /// Turns Select mode on, or off, which drops the picks (#595).
  void _toggleSelecting(ImportPicksCubit picks) =>
      picks.state.selecting ? _cancelSelecting(picks) : picks.startSelecting();

  /// Leaves Select mode from a press of Cancel, or of Select while it is on,
  /// with focus parked on Select first, whatever had it (#595). A screen
  /// reader's tap moves no input focus, so the press can't be told from
  /// where focus is, and the reader's place would go with the bar.
  void _cancelSelecting(ImportPicksCubit picks) {
    _parkFocusOnSelect();
    picks.stopSelecting();
  }

  /// Ends Select mode after the frame being built, as Cancel does, where
  /// the session may no longer import (#595): Select goes as the right
  /// does, and the rows and the bar would offer what it no longer may. A
  /// cubit can't emit during a build.
  ///
  /// Not under the open pop-up of the picks, whose headings would stop
  /// folding: the mode ends once the pop-up has gone, and an import the
  /// server refuses meanwhile says so there.
  void _endSelectingAfterBuild(ImportPicksCubit picks) {
    if (_endingSelect || _picksPopupOpen) return;
    _endingSelect = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _endingSelect = false;
      if (!mounted || picks.isClosed || !picks.state.selecting) return;
      if (_mayImport) return;
      picks.stopSelecting();
    });
  }

  /// Gives focus held in the picks bar to the Select toggle as Select mode
  /// ends (#595). The bar's controls go with it, and focus would otherwise
  /// fall back to whatever the page focused last. Called as the mode's end
  /// is heard, before the frame that takes the bar down.
  void _parkFocusFromBar() {
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused == null || !focused.mounted) return;
    if (focused.findAncestorWidgetOfExactType<ImportPicksBar>() == null) {
      return;
    }
    _parkFocusOnSelect();
  }

  /// Focuses the Select toggle, or, with no toggle to take it, as where the
  /// session has lost the right to import, the page's scope. A node keeps
  /// its context once its widget has gone, so whether the toggle is there
  /// is asked of that context.
  ///
  /// The toggle is at the head of the results, and the bar is pinned under
  /// them wherever they are scrolled to, so a keyboard user's view goes to
  /// the toggle with their focus.
  void _parkFocusOnSelect() {
    if (_selectFocus.context?.mounted ?? false) {
      focusAndShow(_selectFocus);
    } else {
      FocusScope.of(context, createDependency: false).requestScopeFocus();
    }
  }

  /// Opens the pop-up that imports the picked games, each with the
  /// expansions the user ticks there (#595).
  ///
  /// The pop-up is on the root navigator, above the search's providers, so
  /// the picks and the search's bloc are read here and handed to it. So is
  /// whether the session may ask the DataGateways, as the pop-up opens: the
  /// picks' checklists share the search's grant, so a refusal one meets
  /// leaves the next pop-up to list the games alone (#795).
  ///
  /// The pop-up tells the screen once it has gone, if it started the
  /// imports: the picks are dropped, which ends Select mode, and the games
  /// the server holds by then show as held. The route gives focus back to
  /// the bar's Import as it leaves, before this hears of it, so the bar
  /// going hands that focus to Select, as Cancel does. The screen may have
  /// gone by then, with its blocs, and a closed one is left alone.
  void _importPicks() {
    final picks = context.read<ImportPicksCubit>();
    final search = context.read<GameSearchBloc>();
    if (picks.state.picks.isEmpty) return;
    if (!_mayImport) {
      // The right went since the bar was built: no pop-up that the server
      // would refuse, and the build this asks for ends Select mode.
      setState(() {});
      return;
    }
    _picksPopupOpen = true;
    unawaited(
      showImportPicksPopup(
        context,
        picks: picks,
        remote: widget.remote,
        mayChooseExpansions: search.grant.mayAsk,
        // As known now, not as each pick was found: one found before the
        // names had been read carries none.
        sourceNames: search.sourceNames,
        onOpen: widget.onOpen,
        onFinished: (imported) {
          if (!picks.isClosed) picks.importsStarted();
          if (imported.isNotEmpty && !search.isClosed) {
            search.add(GameSearchGamesImported(imported));
          }
        },
      ).whenComplete(() {
        _picksPopupOpen = false;
        // Where the right to import went under the pop-up, the build this
        // asks for ends Select mode.
        if (mounted) setState(() {});
      }),
    );
  }

  void _changed(String text) =>
      context.read<GameSearchBloc>().add(GameSearchQueryChanged(text));

  void _clear() {
    _query.clear();
    _changed('');
  }

  /// Searches with a filter the sheet or a chip hands back: the part of it
  /// the server narrows by.
  static void _filterChanged(GameSearchBloc bloc, CollectionFilter filter) =>
      bloc.add(GameSearchFilterChanged(filter.game));

  /// Searches the sources the sheet or a chip hands back (#634).
  static void _sourcesChanged(GameSearchBloc bloc, GameSearchSources sources) =>
      bloc.add(GameSearchSourcesChanged(sources));

  /// Opens the filter sheet on the filter and sources as the bloc holds
  /// them. The DataGateways it offers by name are those the bloc has read by
  /// now, so a sheet opened before that read lands offers them as one choice
  /// (#634).
  static Future<void> _openFilters(BuildContext context) {
    // The sheet's route sits above the screen's provider, so the bloc is
    // held here. A field closing with the sheet commits too, after the
    // screen and its bloc may have gone.
    final bloc = context.read<GameSearchBloc>();
    return showGameFilterSheet(
      context,
      initial: CollectionFilter(game: bloc.state.filter),
      onChanged: (filter) {
        if (bloc.isClosed) return;
        _filterChanged(bloc, filter);
      },
      sources: GameFilterSources(
        initial: bloc.state.sources,
        dataGateways: [
          for (final source in bloc.searchableSources)
            (id: source.id, name: source.name ?? source.id),
        ],
        onChanged: (sources) {
          if (bloc.isClosed) return;
          _sourcesChanged(bloc, sources);
        },
        onClearAll: (filter) {
          if (bloc.isClosed) return;
          bloc.add(
            GameSearchFilterAndSourcesChanged(
              filter.game,
              const GameSearchSources(),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) =>
      BlocListener<ImportPicksCubit, ImportPicksState>(
        listenWhen: (before, now) => before.selecting && !now.selecting,
        listener: (_, _) => _parkFocusFromBar(),
        child: BlocBuilder<ImportPicksCubit, ImportPicksState>(
          builder: (context, picks) =>
              BlocBuilder<GameSearchBloc, GameSearchState>(
                builder: (context, state) => _page(context, state, picks),
              ),
        ),
      );

  /// The page, as the search's [state] and Select mode's [picks] have it.
  Widget _page(
    BuildContext context,
    GameSearchState state,
    ImportPicksState picks,
  ) {
    final l10n = GameCatalogLocalizations.of(context);
    final tokens = BgeTokens.of(context);
    final inset = tokens.spaceLg;
    final mayImport = _mayImport;
    final picksCubit = context.read<ImportPicksCubit>();
    if (picks.selecting && !mayImport) _endSelectingAfterBuild(picksCubit);

    return BgePage.slivers(
      title: Text(l10n.catalogSearchTitle),
      width: BgePageWidth.pane,
      semanticChildCount: switch (state) {
        GameSearchReady(:final resultCount) when resultCount > 0 => resultCount,
        _ => null,
      },
      // The bottom inset ends the slivers instead. The page would put it
      // around the footer, which would then be a band with nothing in it.
      padding: EdgeInsets.fromLTRB(inset, inset, inset, 0),
      // On every build, in every state: BgePage builds a different tree
      // with a footer than without one, so a footer that came and went
      // would lose the scroll position and focus. The picks bar comes and
      // goes inside it, for the same reason (#595).
      footer: _SearchFooter(
        state: state,
        selecting: picks.selecting,
        onImport: _importPicks,
        onCancel: () => _cancelSelecting(picksCubit),
      ),
      slivers: [
        SliverToBoxAdapter(
          // The Filters button sits beside the field where it has room, and
          // under it where it doesn't, as at a large text size, so the field
          // is never squeezed to its icons. Select joins Filters where the
          // field still has its room, or where they are under the field, and
          // otherwise has a line of its own under it. One Flex whichever it
          // is keeps the field, and its focus, when the layout changes.
          child: LayoutBuilder(
            builder: (context, constraints) {
              // The scale the buttons' own text gets, as a nonlinear scaler
              // leaves a width alone.
              final size =
                  Theme.of(context).textTheme.labelLarge?.fontSize ??
                  kDefaultFontSize;
              final scale = MediaQuery.textScalerOf(context).scale(size) / size;
              final width = constraints.maxWidth;
              final beside = width >= _besideFieldWidth * scale;
              final selectByFilters =
                  !beside ||
                  width >= (_besideFieldWidth + _selectToggleWidth) * scale;
              final select = mayImport
                  ? KeyedSubtree(
                      key: _selectToggle,
                      child: _selectChip(context, l10n, picks, picksCubit),
                    )
                  : null;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Flex(
                    direction: beside ? Axis.horizontal : Axis.vertical,
                    crossAxisAlignment: beside
                        ? CrossAxisAlignment.center
                        : CrossAxisAlignment.stretch,
                    children: [
                      Flexible(
                        flex: beside ? 1 : 0,
                        fit: FlexFit.tight,
                        child: ValueListenableBuilder<TextEditingValue>(
                          valueListenable: _query,
                          builder: (context, value, _) => TextField(
                            key: GameSearchScreen.fieldKey,
                            controller: _query,
                            autofocus: true,
                            textInputAction: TextInputAction.search,
                            onChanged: _changed,
                            decoration: InputDecoration(
                              labelText: l10n.catalogSearchFieldLabel,
                              prefixIcon: const Icon(Icons.search),
                              suffixIcon: value.text.isEmpty
                                  ? null
                                  : IconButton(
                                      key: GameSearchScreen.clearKey,
                                      tooltip: l10n.catalogSearchClear,
                                      icon: const Icon(Icons.clear),
                                      onPressed: _clear,
                                    ),
                            ),
                          ),
                        ),
                      ),
                      BgeGap.sm(
                        axis: beside ? Axis.horizontal : Axis.vertical,
                      ),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        widthFactor: 1,
                        heightFactor: 1,
                        // One group, so under the field the two wrap together
                        // where they don't fit on one line.
                        child: Wrap(
                          spacing: tokens.spaceSm,
                          runSpacing: tokens.spaceSm,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            GameFiltersButton(
                              focusNode: _filtersFocus,
                              count: gameFiltersInUseCount(
                                CollectionFilter(game: state.filter),
                                sources: state.sources,
                              ),
                              onPressed: () => _openFilters(context),
                            ),
                            if (selectByFilters) ?select,
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (!selectByFilters && select != null) ...[
                    const BgeGap.sm(),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: select,
                    ),
                  ],
                ],
              );
            },
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.only(
              top: tokens.spaceSm,
              bottom: tokens.spaceMd,
            ),
            child: GameFiltersInUse(
              filter: CollectionFilter(game: state.filter),
              onChanged: (filter) =>
                  _filterChanged(context.read<GameSearchBloc>(), filter),
              sources: state.sources,
              sourceNames: context.read<GameSearchBloc>().sourceNames,
              onSourcesChanged: (sources) =>
                  _sourcesChanged(context.read<GameSearchBloc>(), sources),
              onEmptied: _filtersFocus.requestFocus,
            ),
          ),
        ),
        ..._results(context, state, picks, picksCubit),
        const SliverToBoxAdapter(child: BgeGap.lg()),
      ],
    );
  }

  /// The toggle that turns Select mode on and off (#595).
  Widget _selectChip(
    BuildContext context,
    GameCatalogLocalizations l10n,
    ImportPicksState picks,
    ImportPicksCubit picksCubit,
  ) => FilterChip(
    key: GameSearchScreen.selectKey,
    chipAnimationStyle: BgeMotion.chipAnimationStyleOf(context),
    focusNode: _selectFocus,
    // A checkbox's picture, empty or ticked, in place of the check mark a chip
    // adds when on: its state isn't told by its colour alone, and it keeps its
    // width as it toggles. One that grew wrapped under Filters at 320dp and
    // twice the text size.
    showCheckmark: false,
    avatar: Icon(
      picks.selecting ? Icons.check_box : Icons.check_box_outline_blank,
    ),
    label: GameFilterChipLabel(
      l10n.catalogPicksSelect,
      semanticsLabel: l10n.catalogPicksSelectSpoken,
    ),
    selected: picks.selecting,
    onSelected: (_) => _toggleSelecting(picksCubit),
  );

  List<Widget> _results(
    BuildContext context,
    GameSearchState state,
    ImportPicksState picks,
    ImportPicksCubit picksCubit,
  ) {
    final l10n = GameCatalogLocalizations.of(context);
    final tokens = BgeTokens.of(context);
    void retry() =>
        context.read<GameSearchBloc>().add(const GameSearchRetryRequested());

    return switch (state) {
      GameSearchIdle() => [
        BgeStateSliver(
          child: BgeEmptyState(
            key: GameSearchScreen.idleKey,
            title: l10n.catalogSearchIdle,
          ),
        ),
      ],
      GameSearchLoading() => [
        BgeStateSliver(
          child: BgeLoadingState(
            key: GameSearchScreen.loadingKey,
            label: l10n.catalogSearchLoading,
          ),
        ),
      ],
      final GameSearchFailed failed => [
        BgeStateSliver(
          child: CatalogErrorState(
            key: GameSearchScreen.errorKey,
            title: l10n.catalogSearchFailedTitle,
            // A failed search falls back to this device's copy of this
            // server's games. One that left them out had none to fall back
            // to, whatever it failed with, so it says how to get it (#634).
            body: failed.sources.includesServer
                ? l10n.catalogSearchFailedBody
                : l10n.catalogSearchFailedBodyServerLeftOut,
            onRetry: retry,
          ),
        ),
      ],
      GameSearchDenied() => [
        BgeStateSliver(
          child: CatalogErrorState(
            key: GameSearchScreen.deniedKey,
            icon: Icons.lock_outline,
            title: l10n.catalogDeniedTitle,
            body: l10n.catalogDeniedBody,
            onRetry: retry,
          ),
        ),
      ],
      final GameSearchReady ready => [
        if (ready.fromCache)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(bottom: tokens.spaceMd),
              child: CatalogFromCacheBanner(
                key: GameSearchScreen.fromCacheBannerKey,
                message: l10n.catalogSearchFromCache,
                onRetry: retry,
              ),
            ),
          ),
        // The cache holds no platform types (#474), so say why nothing
        // matches rather than let it read as no results.
        if (ready.fromCache && ready.filter.platformTypes.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(bottom: tokens.spaceMd),
              child: Text(
                l10n.catalogSearchPlatformOffline,
                key: GameSearchScreen.platformOfflineNoteKey,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ),
        // The announcement for an answer that came whole, over REST or from
        // this device: a live region whose label changes with each answer,
        // so a screen reader reads the count when results land.
        //
        // Not for a search that streamed (#473). Its answers arrive while
        // the user may have scrolled on, and a live region among the slivers
        // leaves the semantics tree once it is out of view and past the
        // cache extent, so the footer says what they say. While answers are
        // arriving the count would only change, and until a row has arrived
        // it waits, as "No results" would say the opposite of what is
        // happening.
        //
        // Nor for a refused search that left out this server: it asked no
        // source, so no count or "no games match" is true of it. Its
        // refusal, below and in the footer, says why (#634).
        if (!_searchedNothing(ready) &&
            (!ready.searching || ready.resultCount > 0))
          SliverToBoxAdapter(
            child: Semantics(
              liveRegion: !ready.streamed,
              child: Text(
                l10n.catalogSearchResultCount(ready.resultCount),
                key: GameSearchScreen.countKey,
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
          ),
        // Nothing found yet is not an answer while the data sources are
        // still searching (#473).
        if (ready.resultCount == 0 &&
            !ready.searching &&
            !_searchedNothing(ready))
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(top: tokens.spaceMd),
              child: BgeEmptyState(
                key: GameSearchScreen.noResultsKey,
                title: l10n.catalogSearchNoResults(ready.query),
              ),
            ),
          ),
        if (ready.onServer.isNotEmpty) ...[
          SliverToBoxAdapter(
            child: CatalogSectionHeading(
              ready.fromCache
                  ? l10n.catalogSearchOnDevice
                  : l10n.catalogSearchOnServer,
            ),
          ),
          BgeKeyedSliverList<GameSearchHit>(
            items: ready.onServer,
            keyOf: (hit) => GameSearchScreen.serverRowKey(hit.externalId),
            itemBuilder: (context, hit) =>
                _serverRow(context, hit, ready, picks, picksCubit),
          ),
        ],
        // A refused search asked no DataGateways, so nothing is still being
        // searched there: its section is the heading and why (#795).
        if (ready.dataGatewaysRefused && !ready.fromCache) ...[
          SliverToBoxAdapter(
            child: CatalogSectionHeading(l10n.catalogSearchFromSources),
          ),
          SliverToBoxAdapter(
            // Keyed, so the note keeps its node as the count and the
            // no-results line arrive above it when the search ends (#473).
            key: _refusalSliverKey,
            child: Padding(
              padding: EdgeInsets.only(bottom: tokens.spaceMd),
              // Read where the DataGateways' rows would be, and heard from
              // the footer, which says the same (#795).
              child: Text(
                ready.refusalMessage ?? l10n.catalogSearchDataGatewaysRefused,
                key: GameSearchScreen.dataGatewaysRefusedKey,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
          ),
        ] else if (ready.fromSources.isNotEmpty || ready.searching) ...[
          // Headed while the search runs, before any of their rows, so the
          // still-searching row sits where they will (#473).
          SliverToBoxAdapter(
            child: CatalogSectionHeading(l10n.catalogSearchFromSources),
          ),
          if (ready.fromSources.isNotEmpty)
            BgeKeyedSliverList<GameSearchSourceHit>(
              items: ready.fromSources,
              keyOf: (result) => GameSearchScreen.sourceRowKey(
                result.source.id,
                result.hit.externalId,
              ),
              itemBuilder: (context, result) =>
                  _sourceRow(context, result, picks, picksCubit),
              // The rows above hold the first indexes: one count across both
              // lists, as the page's semanticChildCount says.
              semanticIndexOffset: ready.onServer.length,
            ),
          // The section's loading tail, drawn here and said by the footer:
          // read here too, its words would come twice.
          if (ready.searching)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: tokens.spaceSm),
                child: ExcludeSemantics(
                  child: _StillSearchingRow(
                    key: GameSearchScreen.stillSearchingKey,
                    noneYet: ready.resultCount == 0,
                  ),
                ),
              ),
            ),
        ],
        if (ready.missingSources.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(top: tokens.spaceMd),
              child: _MissingSourcesNote(missing: ready.missingSources),
            ),
          ),
        // Once the search has ended: an answer cut short can arrive before
        // its end, and the note says the search ended (#473).
        if (ready.cutShort && !ready.searching)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(top: tokens.spaceMd),
              child: const _CutShortNote(),
            ),
          ),
        if (ready.unfilterableSources.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(top: tokens.spaceMd),
              child: _UnfilterableNote(
                skipped: ready.unfilterableSources,
                filter: ready.filter,
              ),
            ),
          ),
      ],
    };
  }

  /// Whether [ready] is a refused search that left out this server (#634):
  /// it asked no source at all, so it found nothing because nothing was
  /// searched. Its sources are still the user's, shown as chips and changed
  /// from Filters: it is never widened to this server.
  static bool _searchedNothing(GameSearchReady ready) =>
      ready.dataGatewaysRefused && !ready.sources.includesServer;

  /// A game this server holds, which opens its quick look.
  ///
  /// In Select mode it can stand for a result picked before the server came
  /// to hold the game, whose own row a later search leaves out as this one is
  /// the same game. It then shows picked, and its tap unpicks that result, as
  /// the result's own row does (#595): see [_sourceRow]. Otherwise the pick
  /// could only be dropped with every other.
  Widget _serverRow(
    BuildContext context,
    GameSearchHit hit,
    GameSearchReady ready,
    ImportPicksState picks,
    ImportPicksCubit picksCubit,
  ) {
    final l10n = GameFiltersLocalizations.of(context);
    final picked = [
      if (picks.selecting)
        ...?ready.mergedSources[hit.gameId]?.where(picks.isPicked),
    ];
    return CatalogGameRow(
      title: hit.title,
      thumbnailUrl: hit.thumbnailUrl,
      facts: _facts(l10n, hit),
      picked: picked.isEmpty ? null : true,
      onTap: picked.isNotEmpty
          ? () => picked.forEach(picksCubit.toggle)
          // Every result this server sends has its game id.
          : hit.gameId == null
          ? null
          : () => _openServerHit(hit),
    );
  }

  /// A DataGateway's result. In Select mode, one the server doesn't hold is
  /// picked by its tap, and shows whether it is (#595). At the limit, an
  /// unpicked one keeps its tap, which then does nothing, and its hint says
  /// why: it is never drawn disabled, so it stays a stop the keyboard
  /// reaches. One the server holds opens its quick look, in Select mode too,
  /// unless it was picked before the server came to hold it: that one shows
  /// picked, and its tap unpicks it, after which it is a held row like any
  /// other.
  Widget _sourceRow(
    BuildContext context,
    GameSearchSourceHit result,
    ImportPicksState picks,
    ImportPicksCubit picksCubit,
  ) {
    final l10n = GameFiltersLocalizations.of(context);
    final hit = result.hit;
    final sourceName = result.source.name;
    final summary = hit.summary == null ? null : summaryPlainText(hit.summary!);
    final pickable =
        picks.selecting && (!hit.isOnServer || picks.isPicked(result));
    final picked = pickable && picks.isPicked(result);
    return CatalogGameRow(
      title: hit.title,
      thumbnailUrl: hit.thumbnailUrl,
      facts: [
        ..._facts(l10n, hit),
        if (sourceName != null) sameFact(sourceName),
      ],
      summary: summary == null || summary.isEmpty ? null : summary,
      picked: pickable ? picked : null,
      pickHint: pickable && !picked && picks.atLimit
          ? GameCatalogLocalizations.of(
              context,
            ).catalogPicksLimit(ImportPicksCubit.maxPicks)
          : null,
      onTap: pickable
          ? () => picksCubit.toggle(result)
          : () => _openSourceHit(result),
    );
  }

  /// Opens the quick look of a result this server holds, by its game id.
  /// With [importHost], it offers the import too: see [_importHost].
  ///
  /// Each quick look opens from the screen's context rather than the row's,
  /// which can be taken down beneath it, as a game found gone is.
  void _openServerHit(GameSearchHit hit, {QuickLookHost? importHost}) =>
      unawaited(
        showGameQuickLook(
          context,
          seed: GameQuickLookSeed.fromHit(hit),
          remote: widget.remote,
          cache: widget.cache,
          onGone: widget.onGone,
          onViewDetails: widget.onOpen,
          host: importHost,
          sections: _importSections(importHost),
          footer: _importFooter(importHost),
          watchOwned: widget.watchOwned,
        ),
      );

  /// Opens a DataGateway result's quick look: the ordinary one where the
  /// server holds the game, and one drawn from the hit where it doesn't.
  /// Either offers the import where the session may import games, read now,
  /// as the quick look opens.
  void _openSourceHit(GameSearchSourceHit result) {
    final hit = result.hit;
    final importHost = _mayImport ? _importHost(result) : null;
    if (hit.isOnServer) {
      _openServerHit(hit, importHost: importHost);
      return;
    }
    unawaited(
      showSearchHitQuickLook(
        context,
        hit: hit,
        sourceName: result.source.name,
        host: importHost,
        sections: _importSections(importHost),
        footer: _importFooter(importHost),
      ),
    );
  }

  /// The import's checklist, and later its progress, under the quick look's
  /// description, where [importHost] holds an import for it to draw.
  static List<Widget> _importSections(QuickLookHost? importHost) =>
      importHost == null ? const [] : const [GameImportSection()];

  /// The import's button, pinned under the quick look's scroll view so its
  /// count stays in view down a long checklist (#1037).
  static Widget? _importFooter(QuickLookHost? importHost) =>
      importHost == null ? null : const GameImportButton();

  /// The import of [result] around its quick look, with the expansions the
  /// user ticks where this session may ask the DataGateways. It shares the
  /// search's grant, so a refusal either meets is kept for both (#795).
  ///
  /// The grant is read here, as the quick look opens: the host is built in
  /// the pop-up, on the root navigator, above the search's bloc.
  QuickLookHost _importHost(GameSearchSourceHit result) {
    final grant = context.read<GameSearchBloc>().grant;
    final mayChooseExpansions = grant.mayAsk;
    final GameSearchSourceHit(:source, :hit) = result;
    final sourceName = source.name;
    final remote = widget.remote;
    final open = widget.onOpen;
    return (_, layout) => GameImportPanel(
      remote: remote,
      gatewayId: source.id,
      hit: hit,
      mayChooseExpansions: mayChooseExpansions,
      grant: grant,
      sourceNames: {source.id: ?sourceName},
      // The pop-up's context, which the game's page removes once it has
      // arrived over it (#707).
      onImported: open,
      child: layout,
    );
  }

  static List<GameFact> _facts(
    GameFiltersLocalizations l10n,
    GameSearchHit hit,
  ) => rowFacts(
    l10n,
    year: hit.yearPublished,
    minPlayers: hit.minPlayers,
    maxPlayers: hit.maxPlayers,
    contentType: hit.contentType,
  );
}

/// A small spinner, and a line saying the results shown are the first and
/// more may come, or, while nothing has been found, only that the search
/// goes on (#473).
///
/// Drawn twice while a search streams. As the data sources section's last
/// row it is the section's loading tail, not a [BgeLoadingState]: that
/// stands in for a whole surface with nothing to show yet, and this sits
/// in a section, under any results. There it is left out of the semantics
/// tree, as the footer says the same words. In the page's footer it
/// [announces] the first results: see [_SearchFooter].
class _StillSearchingRow extends StatelessWidget {
  const _StillSearchingRow({
    required this.noneYet,
    this.announces = false,
    super.key,
  });

  /// Whether nothing has been found yet.
  final bool noneYet;

  /// Whether this is the live region that says the first results have
  /// come: the footer's, once a row has arrived. Before then it is quiet,
  /// as the search was heard as it began.
  final bool announces;

  @override
  Widget build(BuildContext context) {
    final l10n = GameCatalogLocalizations.of(context);
    final tokens = BgeTokens.of(context);
    return Semantics(
      liveRegion: announces && !noneYet,
      child: Row(
        children: [
          // The line beside it says what it means.
          ExcludeSemantics(
            child: SizedBox.square(
              // Scaled with the line beside it, which it reads as part of,
              // rather than a speck beside 200% text.
              dimension: BgeTextScale.clampedOf(
                context,
              ).scale(tokens.spaceMd),
              child: const CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
          const BgeGap.sm(axis: Axis.horizontal),
          Expanded(
            child: Text(
              noneYet
                  ? l10n.catalogSearchStillSearchingNoneYet
                  : l10n.catalogSearchStillSearching,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }
}

/// The page's footer (#795, #473): why a search shows only this server's
/// games, and what a streamed search says, the first results and the end,
/// said to a screen reader wherever the page is scrolled.
///
/// A live region among the slivers is in the semantics tree only while it
/// is near the view: past the cache extent the page drops it, and out of
/// view within it Android hears nothing. The note under the data sources
/// heading comes after this server's rows, and a page of them puts it there
/// before the answer lands; a stream's answers arrive while the user may
/// have scrolled far down a page of results. So all of it is said here,
/// where it is always built and on screen, and moves no row. Each thing it
/// says is a line of its own, one under another.
///
/// - **A search refused the DataGateways** shows the note from its answer
///   until the next search starts or the text is cleared, as a live region
///   heard once. The answer shown again, as games are found gone, the
///   DataGateways' names arrive or more of a stream's answers come, keeps
///   its node, so it isn't heard again. The next search's note is a node of
///   its own, heard as that answer lands: the note goes while the search
///   loads, and is keyed by the text searched for, which tells two answers
///   apart where no frame of loading came between them. Such a search asks
///   no DataGateway, so it is not said to be searching them, as its section
///   isn't (#795).
/// - **While a stream runs,** it says the search goes on. Once a row has
///   arrived that is a live region, heard once, with the first results: its
///   words don't change while more arrive, and it keeps its node. Before
///   then it is quiet, so the first row's arrival makes it a new node, heard
///   once on every platform. The web says nothing for a node repeating the
///   last words it said, as one would if the rows found were taken down and
///   others arrived.
/// - **When a stream ends,** it holds the final count, as a new live region,
///   heard once. It stays until the next search starts or the text is
///   cleared, and follows the count as games are found gone, as the count
///   above the results does for an answer that came whole. Where there is a
///   note it goes above it, which keeps its node and is not heard again: the
///   note can be long, and the footer holds at most half the body, so a
///   count under it could be out of the footer's view, where Android does
///   not hear it (at 320dp and twice the text size, it was).
/// - **While selecting,** the picks bar ends it ([ImportPicksBar], #595): a
///   long list's action that counts its picks is pinned, in reach however
///   far the list is scrolled. The lines above come before it, each keyed, so
///   they keep their nodes, and aren't heard again, as the bar comes and
///   goes. They come first because the footer holds at most half the body
///   and scrolls within itself past that: a line under the bar was out of
///   the footer's view at 320dp and twice the text size, where Android does
///   not hear it. The bar's controls are a scroll or a Tab away there. And
///   as the footer grows upward, a line that comes or goes moves no control
///   of the bar's under a finger.
/// - **Otherwise it renders nothing,** and pads itself only while it says
///   something, so the page leaves no empty band. An answer that came whole
///   is said by the count above the results, as it always was.
///
/// Given to the page on every build: [BgePage] builds a different tree with
/// a footer than without one.
class _SearchFooter extends StatelessWidget {
  const _SearchFooter({
    required this.state,
    required this.selecting,
    required this.onImport,
    required this.onCancel,
  });

  final GameSearchState state;

  /// Whether the results are in Select mode, which the picks bar is for.
  final bool selecting;

  /// The picks bar's Import.
  final VoidCallback onImport;

  /// The picks bar's Cancel.
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final tokens = BgeTokens.of(context);
    final l10n = GameCatalogLocalizations.of(context);
    final said = [
      if (state case GameSearchReady(
        streamed: true,
        searching: false,
        :final resultCount,
      ))
        Semantics(
          key: GameSearchScreen.footerCountKey,
          liveRegion: true,
          child: Text(
            l10n.catalogSearchResultCount(resultCount),
            style: Theme.of(context).textTheme.labelLarge,
          ),
        ),
      if (state case GameSearchReady(
        dataGatewaysRefused: true,
        fromCache: false,
        :final query,
        :final refusalMessage,
      ))
        KeyedSubtree(
          key: GameSearchScreen.footerDataGatewaysRefusedKey,
          child: Semantics(
            // A node of its own for each search's answer.
            key: ValueKey<String>(query),
            liveRegion: true,
            child: Text(
              refusalMessage ?? l10n.catalogSearchDataGatewaysRefused,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ),
      if (state case GameSearchReady(
        searching: true,
        dataGatewaysRefused: false,
        :final resultCount,
      ))
        KeyedSubtree(
          // A new node when the first row arrives.
          key: ValueKey<bool>(resultCount == 0),
          child: _StillSearchingRow(
            key: GameSearchScreen.footerStillSearchingKey,
            noneYet: resultCount == 0,
            announces: true,
          ),
        ),
    ];
    if (said.isEmpty && !selecting) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(top: tokens.spaceSm, bottom: tokens.spaceLg),
      // Each line at the page's measure, starting where the page's do.
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spaceSm,
        children: [
          ...said,
          // Last, so it keeps its element, and the focus in it, as the lines
          // come and go.
          if (selecting) ImportPicksBar(onImport: onImport, onCancel: onCancel),
        ],
      ),
    );
  }
}

/// The quiet note under the results naming the DataGateways that did not
/// answer, so a missing source does not read as one that found nothing.
///
/// It names them when it can name every one, and counts them otherwise.
class _MissingSourcesNote extends StatelessWidget {
  const _MissingSourcesNote({required this.missing});

  final List<GameSearchSource> missing;

  @override
  Widget build(BuildContext context) {
    final l10n = GameCatalogLocalizations.of(context);
    final names = [for (final source in missing) ?source.name];

    return Text(
      names.length == missing.length
          ? l10n.catalogSearchMissingNamed(
              names.join(l10n.catalogSearchSourceSeparator),
            )
          : l10n.catalogSearchMissingUnnamed(missing.length),
      key: GameSearchScreen.missingSourcesKey,
      style: Theme.of(context).textTheme.bodySmall,
    );
  }
}

/// The quiet note under the results when the search ended before every
/// source answered (#473): the connection dropped, nothing came for too
/// long, or the server's search of the DataGateways failed as a whole. What
/// was found stands, and some results may be missing.
///
/// Beside [_MissingSourcesNote], which names the DataGateways the server
/// reported as not answering; this covers those it never reported on. Not a
/// live region: the footer's final count is what is heard as the search
/// ends, and this is there to be read with the results.
class _CutShortNote extends StatelessWidget {
  const _CutShortNote();

  @override
  Widget build(BuildContext context) => Text(
    GameCatalogLocalizations.of(context).catalogSearchCutShort,
    key: GameSearchScreen.cutShortKey,
    style: Theme.of(context).textTheme.bodySmall,
  );
}

/// The quiet note under the results naming the DataGateways the filter
/// skipped (#580): they can't apply its player count or play time. It names
/// the filter that caused it and the way back, the switch that keeps games
/// with no value.
///
/// It names them when it can name every one, and counts them otherwise, as
/// [_MissingSourcesNote] does.
class _UnfilterableNote extends StatelessWidget {
  const _UnfilterableNote({required this.skipped, required this.filter});

  final List<GameSearchSource> skipped;
  final GameSearchFilter filter;

  /// Whether [range] skips a DataGateway that can't apply it: the server
  /// asks every one when the range keeps unknown values.
  static bool _skips(GameSearchRange range) =>
      range.narrows && !range.includeUnknown;

  @override
  Widget build(BuildContext context) {
    final l10n = GameCatalogLocalizations.of(context);
    final names = [for (final source in skipped) ?source.name];
    final count = skipped.length;
    final (players, time) = (
      _skips(filter.playerCount),
      _skips(filter.playTime),
    );

    // With both ranges skipping, the server names the sources but not which
    // range skipped each, so the note says either or both, and asks for both
    // switches: that alone is sure to bring every one back.
    final String text;
    if (names.length == count) {
      final sources = names.join(l10n.catalogSearchSourceSeparator);
      text = switch ((players, time)) {
        (true, false) => l10n.catalogSearchUnfilterableNamedPlayers(
          sources,
          count,
        ),
        (false, true) => l10n.catalogSearchUnfilterableNamedTime(
          sources,
          count,
        ),
        _ => l10n.catalogSearchUnfilterableNamedBoth(sources, count),
      };
    } else {
      text = switch ((players, time)) {
        (true, false) => l10n.catalogSearchUnfilterableUnnamedPlayers(count),
        (false, true) => l10n.catalogSearchUnfilterableUnnamedTime(count),
        _ => l10n.catalogSearchUnfilterableUnnamedBoth(count),
      };
    }

    return Text(
      text,
      key: GameSearchScreen.unfilterableNoteKey,
      style: Theme.of(context).textTheme.bodySmall,
    );
  }
}
