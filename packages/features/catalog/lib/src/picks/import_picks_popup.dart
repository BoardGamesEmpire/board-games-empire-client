import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_catalog/l10n/game_catalog_localizations.dart';
import 'package:game_catalog/src/bloc/game_import_bloc.dart';
import 'package:game_catalog/src/bloc/game_import_event.dart';
import 'package:game_catalog/src/bloc/game_import_state.dart';
import 'package:game_catalog/src/expansions/expansion_checklist.dart';
import 'package:game_catalog/src/expansions/expansion_checklist_cubit.dart';
import 'package:game_catalog/src/expansions/expansion_checklist_state.dart';
import 'package:game_catalog/src/import/import_batch_list_poller.dart';
import 'package:game_catalog/src/picks/import_picks_cubit.dart';
import 'package:game_catalog/src/picks/import_picks_state.dart';
import 'package:game_catalog/src/widgets/catalog_fold_section.dart';
import 'package:game_catalog/src/widgets/game_import_progress.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// Opens the pop-up that imports the games picked on the search screen
/// (#595), through [showBgePopup]: a sheet on a phone and a dialog on a wider
/// window, on the root navigator. See [ImportPicksPopup] for what it shows.
///
/// It lists [picks]' games as they are when it opens.
/// [mayChooseExpansions] is whether the session may ask the DataGateways,
/// read by the caller as the pop-up opens: with it each game has its
/// checklist of expansions, [picks]' own, so one ticked here is still ticked
/// when the pop-up opens again. [sourceNames] names the DataGateways for
/// those checklists.
///
/// [onOpen] opens a game an import has made, from the pop-up's context: the
/// page arrives over the pop-up, which removes itself once it has. Null
/// opens nothing, and no game offers Open.
///
/// [onFinished] is called once, when the pop-up's route has left after
/// Import was pressed, with the id of every game the server holds by then,
/// by its pick. It is never called for a pop-up closed before Import, which
/// leaves [picks] as they were.
///
/// [newPoller] makes the list poller the imports are followed through, for
/// a test that sets its clock.
Future<void> showImportPicksPopup(
  BuildContext context, {
  required ImportPicksCubit picks,
  required GamesRemoteDataSource remote,
  required bool mayChooseExpansions,
  required Map<String, String> sourceNames,
  required void Function(BuildContext popup, String gameId)? onOpen,
  required void Function(Map<ImportPickKey, String> importedGameIds) onFinished,
  ImportBatchListPoller Function()? newPoller,
}) => showBgePopup<void>(
  context,
  semanticLabel: GameCatalogLocalizations.of(
    context,
  ).catalogPicksPopupLabel(picks.state.picks.length),
  builder: (_) => ImportPicksPopup(
    picks: picks,
    remote: remote,
    mayChooseExpansions: mayChooseExpansions,
    sourceNames: sourceNames,
    onOpen: onOpen,
    onFinished: onFinished,
    newPoller: newPoller,
  ),
);

/// The games picked on the search screen, each under a heading of its own,
/// with one button that imports them all, and then how each import goes
/// (#595).
///
/// Host it through [showImportPicksPopup]: it brings its own scroll view,
/// and needs the bounded box a pop-up gives it.
///
/// It is laid out as a quick look is: a title at the head of a scroll view,
/// and a footer pinned under it ([BgePinnedFooter]), which holds whatever
/// has to stay in view however long the list.
///
/// ## Choosing
///
/// The title counts the games. Under it, one section for each game, in the
/// order picked, headed by the game's title. Where the session may ask the
/// DataGateways, the heading folds the game's [ExpansionChecklist] away and
/// back ([CatalogFoldSection]), open at first, so a user ticks one game's
/// expansions, folds it and moves to the next. A screen reader hears the
/// heading with how many expansions it lists, once they have been read.
///
/// The checklists and the folds are the [ImportPicksCubit]'s, so they are
/// there again, with nothing read again, when a pop-up closed before Import
/// opens again.
///
/// Where the session may not ask the DataGateways, the pop-up lists the
/// games alone, as plain titles: a heading that folded nothing would be a
/// button that does nothing. A game whose checklist the server refuses
/// after the pop-up opened becomes one too, and still imports alone.
///
/// **Import is pinned in the footer**, as a quick look's is, counting the
/// games and the expansions ticked across them all. It is a direct write:
/// offline it is disabled and says why, in the same tree as online.
/// Everything else here only reads or chooses, and works offline.
///
/// ## Importing
///
/// Import starts one import for each game, with the expansions ticked under
/// it and a correlation id of its own, and each section becomes that game's
/// [GameImportProgress], unfolded, the list back at its first game. Every
/// import is followed through one [ImportBatchListPoller], so ten games cost
/// the one list request every four seconds that one costs.
///
/// **One summary says how the imports stand**, in the footer, where the
/// button was: a banner, as the outcome of an action on a long list sits in
/// the footer (STYLE_GUIDE §4). While any import runs it says how many
/// games are done, in the neutral tone. Once all have ended it says how
/// many were imported and how many weren't. It is the pop-up's one live
/// region, so a screen reader hears one line a change, not one a game: each
/// game's own status is quiet, and so is its failure's banner, which
/// doesn't scroll itself into view either. So the list stays where the user
/// is reading, and the summary says an import has ended.
///
/// So the summary is also the one place an outcome is sure to be heard and
/// seen, and it never calls a mixed end clean. It takes the success tone
/// only when every game was imported with everything else in its import.
/// Where a game was imported but another game of its import wasn't, an
/// expansion chosen with it or a base game the server added, which failed,
/// was cancelled, or was still running as the polls ran out, the summary is
/// in the warning tone and says so in a second sentence, as it is where any
/// game was left out: that game's own banner says it too, but quietly, and
/// perhaps out of view.
///
/// The summary is pinned because a live region scrolled out of view isn't
/// heard on Android, and the list is ten games long. It is in the footer,
/// not in a band of its own over the list, because the footer is the one
/// pinned place whose height is capped: at most half the pop-up, scrolling
/// within itself past that, so at a large text size in a short window the
/// list still has room. It takes focus as the button goes, in the button's
/// place, and is no Tab stop: Tab goes on into the games.
///
/// A game counts as imported once its import is done with the server
/// holding it ([GameImportState.heldGameId]), whatever became of the other
/// games of its import; one that failed, was cancelled, or is still running
/// when its polls ran out is not. That is when its section comes to offer
/// Open, so the summary never counts a game as imported that its section
/// doesn't offer. Trying one again, or checking one again, puts it back to
/// running, and the summary follows: it says how many imports are done, and
/// one being checked isn't, though its section goes on offering a game it
/// already offered.
///
/// **Nothing opens by itself**: with several games there is no one page to
/// open. Each game imported offers Open, which opens its page over the
/// pop-up, and the pop-up removes itself once the page has arrived. A press
/// while a page is on its way opens no second one.
///
/// ## Leaving
///
/// The imports stop being followed once the pop-up's route has left:
/// closed, dropped by the router, or removed under a game's page. Each
/// completes the route's `popped`, which is what this listens to: a route
/// on its way out stays mounted through its exit, and polls left running
/// until `dispose` would be sent for a pop-up nobody can see. Every import's
/// bloc closes first, and then the poller, so no bloc reads from a closed
/// poller. A request still out then ends without a word: a closed bloc drops
/// its answer or its failure. The server finishes the imports anyway.
///
/// Then, if Import was pressed, the caller hears which games the server
/// holds so far ([onFinished]).
class ImportPicksPopup extends StatefulWidget {
  const ImportPicksPopup({
    required this.picks,
    required this.remote,
    required this.mayChooseExpansions,
    required this.sourceNames,
    required this.onOpen,
    required this.onFinished,
    this.newPoller,
    super.key,
  });

  /// The Import button, pinned under the list until it is pressed.
  static const Key importKey = Key('import_picks_popup.import');

  /// The summary of the imports, there once Import has been pressed.
  static const Key summaryKey = Key('import_picks_popup.summary');

  /// The section of the picked game [key], heading and all.
  static Key sectionKey(ImportPickKey key) =>
      Key('import_picks_popup.section.${key.gatewayId}.${key.externalId}');

  /// The search screen's picks: the games listed, their checklists and
  /// which sections are folded.
  final ImportPicksCubit picks;

  final GamesRemoteDataSource remote;

  /// Whether each game has its checklist of expansions. Without it nothing
  /// is read, and each game imports alone.
  final bool mayChooseExpansions;

  /// DataGateway names by id, for the checklists' headings and notes.
  final Map<String, String> sourceNames;

  /// Opens a game an import made, by its id, from this pop-up's context.
  /// Null opens nothing, and no game offers Open.
  final void Function(BuildContext popup, String gameId)? onOpen;

  /// Called once the pop-up's route has left after Import was pressed, with
  /// every game the server holds by then, by its pick.
  final void Function(Map<ImportPickKey, String> importedGameIds) onFinished;

  /// Makes the poller the imports are followed through. Null makes one over
  /// [remote].
  final ImportBatchListPoller Function()? newPoller;

  @override
  State<ImportPicksPopup> createState() => _ImportPicksPopupState();
}

/// One game the pop-up lists: a pick, as it was when the pop-up opened,
/// with its expansions to choose from, or none where they aren't read.
typedef _Listed = ({
  ImportPickKey key,
  String title,
  ExpansionChecklistCubit? checklist,
});

/// One game's import, once Import has been pressed, with its expansions'
/// titles as its checklist had them then, for the progress's rows, and the
/// press its progress last took, kept while its section is folded.
typedef _Import = ({
  GameImportBloc bloc,
  Map<String, String> titles,
  GameImportPress press,
});

/// How the imports stand, for the summary: how many there are, how many are
/// done, how many of those left their game on the server, and how many of
/// those left it there without everything else in its import.
typedef _Tally = ({int total, int done, int imported, int incomplete});

class _ImportPicksPopupState extends State<ImportPicksPopup> {
  /// The games listed, in the order picked. Read once, as the pop-up opens:
  /// what the pop-up lists and imports doesn't change under the user, and
  /// the checklists are asked for only while their games are picked.
  late final List<_Listed> _games;

  /// What redraws the pop-up: the picks' folds and each checklist's ticks
  /// while choosing, and each import's state after.
  final List<StreamSubscription<Object?>> _subscriptions = [];

  /// The imports, by game, once Import has been pressed.
  Map<ImportPickKey, _Import>? _imports;

  /// What the imports read their batches through.
  ImportBatchListPoller? _poller;

  /// The games whose progress the user folded away. A section's fold while
  /// choosing is the picks' own; every section starts open again as Import
  /// turns it into its progress.
  final Set<ImportPickKey> _foldedProgress = {};

  /// The summary's focus node. It takes focus as Import goes, and is no
  /// Tab stop.
  final FocusNode _summaryFocus = FocusNode(
    debugLabel: 'ImportPicksPopup summary',
    skipTraversal: true,
  );

  /// On the list's content, to find the scroll view it is in.
  final GlobalKey _listKey = GlobalKey(debugLabel: 'ImportPicksPopup list');

  /// The route this pop-up is in, once it has been read.
  ModalRoute<Object?>? _route;

  /// Whether that route has left: see "Leaving".
  bool _stopped = false;

  @override
  void initState() {
    super.initState();
    final picks = widget.picks;
    _games = [
      for (final pick in picks.state.picks)
        (
          key: pick.pickKey,
          title: pick.hit.title,
          checklist: widget.mayChooseExpansions
              ? picks.checklistFor(pick)
              : null,
        ),
    ];
    _subscriptions.add(picks.stream.listen(_redraw));
    for (final game in _games) {
      final checklist = game.checklist;
      if (checklist != null) {
        _subscriptions.add(
          checklist.stream.listen((state) {
            if (state is ExpansionChecklistRefused) _parkFocusFrom(game.key);
            _redraw(state);
          }),
        );
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Called again when the route's status changes, and when the pop-up
    // changes form: each route is listened to once.
    final route = ModalRoute.of(context);
    if (route != null && !identical(route, _route)) {
      _route = route;
      unawaited(
        route.popped.then((_) {
          if (identical(_route, route)) _stop();
        }),
      );
    }
  }

  @override
  void dispose() {
    // Already done, where the route left first.
    _stop();
    _summaryFocus.dispose();
    super.dispose();
  }

  /// Gives focus held in the section of [key], while choosing, to the
  /// pop-up itself. The section's heading goes as the server refuses its
  /// checklist, and focus would otherwise fall back to whatever the pop-up
  /// focused last. Called before the frame that takes it.
  void _parkFocusFrom(ImportPickKey key) {
    if (!mounted || _imports != null) return;
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused == null || !focused.mounted) return;
    final section = ImportPicksPopup.sectionKey(key);
    var inside = false;
    focused.visitAncestorElements((element) {
      inside = element.widget.key == section;
      return !inside;
    });
    if (!inside) return;
    FocusScope.of(context, createDependency: false).requestScopeFocus();
  }

  void _redraw(Object? _) {
    if (mounted) setState(() {});
  }

  /// Stops following the imports, for good, and tells the caller what they
  /// came to: see "Leaving".
  void _stop() {
    if (_stopped) return;
    _stopped = true;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();

    final imports = _imports;
    if (imports == null) return;
    final imported = {
      for (final MapEntry(:key, value: import) in imports.entries)
        key: ?import.bloc.state.heldGameId,
    };
    // The blocs first: once closed, none reads its batch again.
    for (final import in imports.values) {
      unawaited(import.bloc.close());
    }
    _poller?.close();
    widget.onFinished(imported);
  }

  /// Starts every game's import, and turns the sections into progress.
  void _start() {
    if (_imports != null || _stopped) return;
    final poller =
        widget.newPoller?.call() ??
        ImportBatchListPoller(remote: widget.remote);
    final imports = <ImportPickKey, _Import>{};
    for (final game in _games) {
      final checklist = game.checklist;
      final bloc = GameImportBloc(
        remote: widget.remote,
        gatewayId: game.key.gatewayId,
        externalId: game.key.externalId,
        // While a checklist loads, or after it failed, none are ticked.
        expansionExternalIds:
            checklist?.tickedIn(game.key.gatewayId) ?? const [],
        readBatch: poller.read,
      );
      _subscriptions.add(bloc.stream.listen(_redraw));
      bloc.add(const GameImportRequested());
      imports[game.key] = (
        bloc: bloc,
        titles: checklist?.titlesByExternalId ?? const {},
        press: GameImportPress(),
      );
    }
    // What they would list isn't shown again, nor imported.
    widget.picks.dropWaitingReads();
    setState(() {
      _poller = poller;
      _imports = imports;
    });
    // Once the frame that takes the button away is built: a request made
    // then wins over the pop-up's focus history, and the sections are as
    // tall as their progress.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _summaryFocus.requestFocus();
      final list = _listKey.currentContext;
      if (list != null) Scrollable.maybeOf(list)?.position.jumpTo(0);
    });
  }

  /// Opens the game [gameId] from the pop-up, unless a page it opened is
  /// still on its way.
  void _open(BuildContext _, String gameId) {
    final onOpen = widget.onOpen;
    if (onOpen == null || _stopped) return;
    void open() => onOpen(context, gameId);
    if (_route case final BgeRemoveWhenCovered<Object?> route) {
      route.openPage(open);
    } else {
      open();
    }
  }

  void _setFolded(ImportPickKey key, {required bool folded}) {
    if (_imports != null) {
      setState(() {
        if (folded) {
          _foldedProgress.add(key);
        } else {
          _foldedProgress.remove(key);
        }
      });
    } else if (!widget.picks.isClosed) {
      // The pop-up hears of it from the picks, as it does of a fold made
      // anywhere else.
      widget.picks.setFolded(key, folded: folded);
    }
  }

  /// Whether an import is under way in [state]: not yet done. One under way
  /// isn't counted, whether or not the server holds its game yet, as its
  /// section offers no Open until it is done.
  static bool _runs(GameImportState state) =>
      state is GameImportStarting || state is GameImportInProgress;

  /// Whether [state] left its game on the server without everything else in
  /// its import: another game of it failed or was cancelled, or was still
  /// running as the polls ran out.
  static bool _incomplete(GameImportState state) => switch (state) {
    GameImportPartlyCompleted() => true,
    GameImportStillRunning(:final gameId) => gameId != null,
    GameImportStarting() ||
    GameImportInProgress() ||
    GameImportCompleted() ||
    GameImportFailed() => false,
  };

  /// How the imports stand: how many there are, how many are done, how many
  /// of those left their game on the server, and how many of those left it
  /// there without everything else in its import.
  static _Tally _tally(Map<ImportPickKey, _Import> imports) {
    var done = 0;
    var imported = 0;
    var incomplete = 0;
    for (final import in imports.values) {
      final state = import.bloc.state;
      if (_runs(state)) continue;
      done++;
      if (state.heldGameId != null) imported++;
      if (_incomplete(state)) incomplete++;
    }
    return (
      total: imports.length,
      done: done,
      imported: imported,
      incomplete: incomplete,
    );
  }

  /// How many expansions [checklist] lists, once it has been read.
  static int? _expansionCount(ExpansionChecklistCubit checklist) =>
      switch (checklist.state) {
        ExpansionChecklistReady(:final results) =>
          results.byDataGateway.values.fold<int>(
            0,
            (count, hits) => count + hits.length,
          ),
        _ => null,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = GameCatalogLocalizations.of(context);
    final tokens = BgeTokens.of(context);
    final imports = _imports;
    final folded = imports == null
        ? widget.picks.state.folded
        : _foldedProgress;
    // How far the summary's ring reaches in from its box. The footer is
    // inset by that much less, and the button by that much more, so the
    // summary's banner starts where the list's words do.
    final reach = tokens.focusRingGap + tokens.focusOutlineWidth;

    // One tree while choosing and while importing, so the list keeps its
    // scroll view as the button gives way to the summary.
    return BgePinnedFooter(
      // As tall as its content, which the pop-up is sized to.
      shrinkWrap: true,
      footerPadding: EdgeInsets.symmetric(
        horizontal: tokens.spaceMd - reach,
        vertical: tokens.spaceSm,
      ),
      // A traversal group each, as a page gives its content and its footer:
      // Tab takes the list first, wherever it is scrolled to.
      body: FocusTraversalGroup(
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(vertical: tokens.spaceMd),
          child: Column(
            key: _listKey,
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // In the scroll view, as a quick look's title is: pinned, it
              // would take its room from the list at every text size.
              Padding(
                padding: EdgeInsets.fromLTRB(
                  tokens.spaceMd,
                  0,
                  tokens.spaceMd,
                  tokens.spaceSm,
                ),
                // The pop-up is a page of its own, so its title is 1
                // (#1101).
                child: BgeHeading(
                  l10n.catalogPicksPopupLabel(_games.length),
                  headingLevel: 1,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              for (final game in _games)
                KeyedSubtree(
                  key: ImportPicksPopup.sectionKey(game.key),
                  child: _section(
                    context,
                    l10n,
                    tokens,
                    game,
                    folded: folded.contains(game.key),
                  ),
                ),
            ],
          ),
        ),
      ),
      footer: FocusTraversalGroup(
        child: SingleChildScrollView(
          // Never the route's primary scroll view, which is the list's.
          primary: false,
          child: imports == null
              ? Padding(
                  padding: EdgeInsets.symmetric(horizontal: reach),
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    // As tall as the button, not as the footer's cap.
                    heightFactor: 1,
                    child: _importButton(context, l10n),
                  ),
                )
              : _summary(context, l10n, tokens, reach, _tally(imports)),
        ),
      ),
    );
  }

  /// One game's section: its progress once Import has been pressed, its
  /// checklist before then where there is one, and otherwise its title
  /// alone.
  Widget _section(
    BuildContext context,
    GameCatalogLocalizations l10n,
    BgeTokens tokens,
    _Listed game, {
    required bool folded,
  }) {
    final import = _imports?[game.key];
    final checklist = game.checklist;
    final inset = EdgeInsets.symmetric(horizontal: tokens.spaceMd);

    if (import != null) {
      return CatalogFoldSection(
        title: game.title,
        folded: folded,
        onFoldedChanged: (value) => _setFolded(game.key, folded: value),
        child: Padding(
          padding: inset.copyWith(bottom: tokens.spaceMd),
          child: BlocProvider<GameImportBloc>.value(
            value: import.bloc,
            child: GameImportProgress(
              requestedTitle: game.title,
              titlesByExternalId: import.titles,
              // Folding takes the progress down, with the import still
              // running.
              press: import.press,
              // The summary says it, once for all the games, and stays in
              // view: see "Importing".
              announce: false,
              reveal: false,
              openWhenImported: false,
              onImported: widget.onOpen == null ? null : _open,
            ),
          ),
        ),
      );
    }

    if (checklist == null || checklist.state is ExpansionChecklistRefused) {
      // As a fold's heading is drawn, with nothing to press.
      return ListTile(
        title: Text(
          game.title,
          style: Theme.of(context).textTheme.titleSmall,
        ),
      );
    }

    final count = _expansionCount(checklist);
    return CatalogFoldSection(
      title: game.title,
      spokenTitle: count == null
          ? null
          : l10n.catalogPicksSectionSpoken(game.title, count),
      folded: folded,
      onFoldedChanged: (value) => _setFolded(game.key, folded: value),
      child: Padding(
        padding: inset,
        child: BlocProvider<ExpansionChecklistCubit>.value(
          value: checklist,
          child: ExpansionChecklist(
            sourceNames: widget.sourceNames,
            // The section's heading is the game's, and each Select all says
            // whose expansions it ticks.
            showHeading: false,
            subject: game.title,
          ),
        ),
      ),
    );
  }

  /// The Import button, counting the games and the expansions ticked under
  /// them all. A direct write: offline it is disabled and says why (#49),
  /// with the same tree as online.
  Widget _importButton(BuildContext context, GameCatalogLocalizations l10n) {
    final offline = BgeConnectivityScope.offlineOf(context);
    final expansions = _games.fold<int>(
      0,
      (count, game) =>
          count + (game.checklist?.tickedIn(game.key.gatewayId).length ?? 0),
    );
    final label = expansions == 0
        ? l10n.catalogPicksImport(_games.length)
        : l10n.catalogPicksImportWithExpansions(_games.length, expansions);
    return BgeOnlineOnly(
      child: FilledButton(
        key: ImportPicksPopup.importKey,
        onPressed: offline ? null : _start,
        // Where it wraps, as at a large text size, each line is centred in
        // the button's rounded ends rather than set against one of them.
        child: Text(label, textAlign: TextAlign.center),
      ),
    );
  }

  /// The summary: a banner, as the outcome of an action on a long list is
  /// in a pinned footer, saying how many games are done while any import
  /// runs, and then how many were imported, and whether any of those was
  /// imported without everything else in its import. Its tone is said by
  /// its icon and its words as well as its colour. One focus node and one
  /// merged node, a live region, through every change, as an import's own
  /// status is where it speaks for itself. Ringed while it has focus from a
  /// keyboard, with the banner [reach] inside the ring.
  Widget _summary(
    BuildContext context,
    GameCatalogLocalizations l10n,
    BgeTokens tokens,
    double reach,
    _Tally tally,
  ) {
    final (:total, :done, :imported, :incomplete) = tally;
    final BgeInlineBanner content;
    if (done < total) {
      content = BgeInlineBanner(
        message: l10n.catalogPicksSummary(done, total),
      );
    } else {
      final ended = l10n.catalogPicksSummaryEnded(imported, total - imported);
      content = BgeInlineBanner(
        // Success only for a clean end: every game imported, with everything
        // else in its import. Otherwise the tone asks for a look, and
        // doesn't say failure: a game left out, or another game of an
        // import, may have failed or may still be running on the server.
        tone: imported == total && incomplete == 0
            ? BgeBannerTone.success
            : BgeBannerTone.warning,
        // A game imported without everything else in its import says so in
        // its own section, but quietly here, and perhaps out of view: the
        // summary is the one place it is heard.
        message: incomplete == 0
            ? ended
            : l10n.catalogPicksSummaryEndedIncomplete(ended, incomplete),
      );
    }
    return BgeFocusRing(
      // The banner's corners, out by the ring's reach.
      borderRadius: BorderRadius.circular(tokens.radiusMd + reach),
      builder: (context, onFocusChange) => MergeSemantics(
        child: Focus(
          focusNode: _summaryFocus,
          onFocusChange: onFocusChange,
          child: KeyedSubtree(
            key: ImportPicksPopup.summaryKey,
            child: Padding(padding: EdgeInsets.all(reach), child: content),
          ),
        ),
      ),
    );
  }
}
