import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/history/history_outcome_banner.dart';
import 'package:game_collection/src/history/history_retry.dart';
import 'package:game_collection/src/history/history_write_button.dart';
import 'package:game_collection/src/history/rating_change_sheet.dart';
import 'package:game_collection/src/history/rating_corrections.dart';
import 'package:game_collection/src/history/rating_history_bloc.dart';
import 'package:game_collection/src/history/rating_history_event.dart';
import 'package:game_collection/src/history/rating_history_state.dart';
import 'package:game_collection/src/values/partial_date_format.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// The history of the user's rating of a game in their collection (#1134):
/// each time it changed, what it became and when, and their corrections to it.
///
/// ## What it says
///
/// The game's title, then that correcting the history doesn't change the
/// rating the game has now: nothing here touches the entry, nor reads it again
/// ([RatingHistoryBloc]). Then the changes, in the server's order: those with
/// no known date first, then oldest first. Each says what the rating became,
/// "7 out of 10" or "Rating cleared", and when, as exactly as it is known; a
/// screen reader hears the date as written ("2019", "March 2019") and the
/// change's place among them first, so each row's name is its own. One taken
/// back says so. They are read when the page opens, and never paged
/// (backend#1591), so the rows are built as they come into view.
///
/// A game the server doesn't have yet asks nothing, and says when its history
/// appears. Offline, nothing is asked and it says so, keeping what was read; a
/// first read, or one that failed, runs once the connection is back. A read
/// that fails says so, with a way to try again.
///
/// ## Corrections
///
/// "Add an earlier rating", and on each change Edit, Take back and Earlier
/// versions. Add and Edit open a sheet ([showRatingChangeSheet]). Earlier
/// versions shows the change's versions under it, read as they are shown, each
/// with its restore. Each write is direct: offline it is unavailable and says
/// why (`BgeOnlineOnly`), as its hint and once under each row and under Add;
/// while its own request runs it does nothing and says so, keeping the focus;
/// while another runs it is unavailable, and says why as its hint. One at a
/// time. Versions are listed newest first and numbered from the oldest, as the
/// changes are, so "Version 1" is the first the change had.
///
/// A restore keeps its focus in view as the version it kept takes the head of
/// the list and pushes it down the page.
///
/// A change taken back takes only the undo, in Take back's place, as the
/// server does. Its Edit and its versions' restores stay where they are,
/// unavailable, and say why: so a control the user is on keeps their place
/// when the change is found taken back, here or on another device. Its
/// versions can still be shown, and say above them that the take-back has to
/// be undone first.
///
/// A sheet that closes over a change it can no longer correct, taken back or
/// gone, hands the focus to the change's undo, or to Add where the change has
/// gone, once its Edit can't take it back.
///
/// How each went is said in a banner at the page's foot, whose Dismiss hands
/// the focus back to what it answered. An add's or a correction's failure that
/// its sheet showed isn't said again here. One whose sheet was dismissed
/// before it ended is.
///
/// A write still out when the page is left lands, or doesn't, on the server;
/// nothing more is said of it, as for a copy's corrections.
class RatingHistoryScreen extends StatefulWidget {
  const RatingHistoryScreen({
    required this.repository,
    required this.corrections,
    required this.entryId,
    this.newKey = uuidV4,
    super.key,
  });

  /// Key on "Add an earlier rating".
  static const Key addKey = Key('rating_history.add');

  /// Key on a failed read's retry.
  static const Key retryKey = Key('rating_history.retry');

  /// Key on a failed read of versions' retry.
  static const Key versionsRetryKey = Key('rating_history.versions_retry');

  /// Key on the message at the page's foot that says how a write went, and on
  /// its Dismiss.
  static const Key outcomeKey = Key('rating_history.outcome');
  static const Key outcomeDismissKey = Key('rating_history.outcome.dismiss');

  /// Per-change keys: its row, its Edit, its Take back or undo, and its
  /// Earlier versions.
  static Key rowKey(String ratingId) => Key('rating_history.row_$ratingId');
  static Key editKey(String ratingId) => Key('rating_history.edit_$ratingId');
  static Key correctionKey(String ratingId) =>
      Key('rating_history.take_back_$ratingId');
  static Key versionsKey(String ratingId) =>
      Key('rating_history.versions_$ratingId');

  /// Per-version keys: its row, and its restore.
  static Key versionKey(String revisionId) =>
      Key('rating_history.version_$revisionId');
  static Key restoreKey(String revisionId) =>
      Key('rating_history.restore_$revisionId');

  /// The user-session collection repository, whose store says what the entry
  /// is called and whether the server has it. Only watched.
  final GameCollectionRepository repository;

  /// The rating history on the server, and its corrections.
  final RatingCorrections corrections;

  /// The entry whose rating it is.
  final String entryId;

  /// Mints an add sheet's key, once per sheet.
  final String Function() newKey;

  @override
  State<RatingHistoryScreen> createState() => _RatingHistoryScreenState();
}

class _RatingHistoryScreenState extends State<RatingHistoryScreen> {
  late final RatingHistoryBloc _bloc = RatingHistoryBloc(
    repository: widget.repository,
    corrections: widget.corrections,
    entryId: widget.entryId,
  );

  /// Round each control a Dismiss can hand the focus back to, which keep their
  /// own nodes: Add, and by change or version id, while they are built.
  final FocusNode _addFocus = FocusNode(
    debugLabel: 'Add an earlier rating',
    canRequestFocus: false,
    skipTraversal: true,
  );
  final Map<String, FocusNode> _editFocus = {};
  final Map<String, FocusNode> _correctionFocus = {};
  final Map<String, FocusNode> _versionsFocus = {};
  final Map<String, FocusNode> _restoreFocus = {};

  bool? _offline;

  /// Whether a sheet is open, or about to be: a second press opens no other.
  bool _sheetOpen = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final offline = BgeConnectivityScope.offlineOf(context);
    if (offline != _offline) {
      _offline = offline;
      _bloc.add(RatingHistoryConnectivityChanged(offline: offline));
    }
  }

  @override
  void dispose() {
    // A write or a read still out changes nothing once this is closed.
    unawaited(_bloc.close());
    _addFocus.dispose();
    super.dispose();
  }

  Future<void> _openSheet([RatingChange? base]) async {
    if (_sheetOpen) return;
    _sheetOpen = true;
    try {
      await showRatingChangeSheet(
        context,
        bloc: _bloc,
        today: widget.repository.today(),
        latestToday: widget.repository.latestToday,
        base: base,
        newKey: widget.newKey,
      );
    } finally {
      _sheetOpen = false;
    }
    if (!mounted) return;
    // The route gives the focus back to the button that opened the sheet. One
    // that can't take it, as an Edit whose change was found taken back or
    // gone, hands it on.
    handFocusOnAfterFrame(
      context,
      untouched: FocusScope.of(context, createDependency: false).focusedChild,
      to: () => _focusAfterSheet(base),
    );
    // A history still being read again, as after an edit found its change
    // gone, may take away the Edit the focus went back to once it lands: the
    // focus is handed on again then, unless it has moved meanwhile.
    if (base == null || _bloc.state.read != RatingHistoryRead.reading) return;
    _bloc.stream
        .firstWhere((state) => state.read != RatingHistoryRead.reading)
        .then((_) {
          if (!mounted) return;
          final now = FocusScope.of(
            context,
            createDependency: false,
          ).focusedChild;
          // Moved meanwhile to anything but where the sheet's close left it:
          // the user's, and theirs to keep.
          if (now != null && now != _focusAfterSheet(base)) return;
          handFocusOnAfterFrame(
            context,
            untouched: now,
            to: () => _focusAfterSheet(base),
          );
        }, onError: (Object _) {})
        .ignore();
  }

  /// Where the focus goes as a sheet closes: back to what opened it where it
  /// can take it, else to its change's take-back or undo, else to Add.
  FocusNode? _focusAfterSheet(RatingChange? base) {
    FocusNode? first(FocusNode? around) =>
        around?.traversalDescendants.firstOrNull;
    if (base == null) return first(_addFocus);
    return first(_editFocus[base.id]) ??
        first(_correctionFocus[base.id]) ??
        first(_addFocus);
  }

  /// Puts the outcome away, and hands its Dismiss's focus to what it
  /// answered, where that is still there and can take it, else to its change's
  /// take-back or undo, else to its Earlier versions, else to Add. A write
  /// button can't take it while another write runs or the change is taken
  /// back; Earlier versions always can.
  void _dismiss(RatingHistoryOutcome outcome) {
    final RatingHistoryOutcome(:run) = outcome;
    final id = run.ratingId;
    final revision = run.revisionId;
    handFocusOnAfterFrame(
      context,
      to: () {
        final answered = switch (run.write) {
          RatingWrite.add => null,
          RatingWrite.edit => _editFocus[id],
          RatingWrite.takeBack ||
          RatingWrite.undoTakeBack => _correctionFocus[id],
          RatingWrite.restore => _restoreFocus[revision],
        };
        return [
              answered,
              _correctionFocus[id],
              _versionsFocus[id],
              _addFocus,
            ]
            .map((node) => node?.traversalDescendants.firstOrNull)
            .nonNulls
            .firstOrNull;
      },
    );
    _bloc.add(RatingHistoryOutcomeDismissed(outcome.number));
  }

  @override
  Widget build(BuildContext context) =>
      BlocBuilder<RatingHistoryBloc, RatingHistoryState>(
        bloc: _bloc,
        builder: _page,
      );

  Widget _page(BuildContext context, RatingHistoryState state) {
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final offline = BgeConnectivityScope.offlineOf(context);
    final title = state.title;
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    Widget line(String text) => Text(text, style: muted);
    final changes = state.changes;
    final running = state.running;
    final notSynced =
        state.localOnly || state.read == RatingHistoryRead.notSynced;

    final items = _itemsOf(state);
    final above = <Widget>[
      if (notSynced)
        line(l10n.ratingHistoryNotSynced)
      else if (offline)
        line(
          changes == null
              ? l10n.ratingHistoryOffline
              : l10n.collectionHistoryOfflineKept,
        )
      else if (state.readFailure case final failure?) ...[
        line(
          failure == RatingHistoryFailure.entryGone
              ? l10n.ratingEntryGone
              : l10n.ratingHistoryFailed,
        ),
        const BgeGap.xs(),
        HistoryRetry(
          buttonKey: RatingHistoryScreen.retryKey,
          label: l10n.ratingHistoryRetry,
          reading: state.read == RatingHistoryRead.reading,
          onPressed: () => _bloc.add(const RatingHistoryRequested()),
        ),
      ] else if (changes == null)
        BgeLoadingState(label: l10n.ratingHistoryLoading)
      else if (changes.isEmpty)
        line(l10n.ratingHistoryNone),
    ];
    final adding = running?.write == RatingWrite.add;

    return BgePage.slivers(
      title: Text(l10n.ratingHistoryTitle),
      semanticChildCount: items.length,
      // On every build, empty while there is nothing to say, so the page
      // keeps one tree.
      footer: _outcome(context, state.outcome),
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (title != null) ...[
                BgeHeading(
                  title,
                  headingLevel: 2,
                  style: theme.textTheme.headlineSmall,
                ),
                const BgeGap.xs(),
              ],
              Text(l10n.ratingHistoryIntro),
              const BgeGap.md(),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Focus(
                  focusNode: _addFocus,
                  includeSemantics: false,
                  child: HistoryWriteButton(
                    buttonKey: RatingHistoryScreen.addKey,
                    label: l10n.ratingHistoryAdd,
                    progressLabel: l10n.ratingHistoryAdding,
                    own: adding,
                    // A game not on the server has no history to add to, and
                    // whether this is one isn't known until the store answers.
                    reason: notSynced
                        ? l10n.ratingHistoryNotSynced
                        : !state.entryKnown
                        ? l10n.ratingHistoryLoading
                        : running != null
                        ? l10n.ratingHistoryBusy
                        : null,
                    onPressed: () => unawaited(_openSheet()),
                  ),
                ),
              ),
              if (offline) const BgeOnlineOnlyNote(),
              const BgeGap.lg(),
              ...above,
              if (above.isNotEmpty) const BgeGap.md(),
            ],
          ),
        ),
        BgeKeyedSliverList<_Item>(
          items: items,
          keyOf: (item) => item.key,
          itemBuilder: (context, item) => switch (item) {
            _ChangeItem() => _ChangeRow(
              item: item,
              state: state,
              editFocus: _editFocus,
              correctionFocus: _correctionFocus,
              versionsFocus: _versionsFocus,
              onEdit: () => unawaited(_openSheet(item.change)),
              onTakeBack: () =>
                  _bloc.add(RatingChangeTakenBack(item.change.id)),
              onUndo: () =>
                  _bloc.add(RatingChangeTakeBackUndone(item.change.id)),
              onVersions: () =>
                  _bloc.add(RatingVersionsToggled(item.change.id)),
            ),
            _VersionsLine() => _VersionsLineView(
              versions: item.versions,
              takenBack: item.takenBack,
              onRetry: () => _bloc.add(const RatingVersionsRequested()),
            ),
            _VersionItem() => _VersionRow(
              item: item,
              state: state,
              restoreFocus: _restoreFocus,
              onRestore: () => _bloc.add(
                RatingVersionRestored(
                  ratingId: item.ratingId,
                  revisionId: item.version.id,
                ),
              ),
            ),
          },
        ),
      ],
    );
  }

  /// The list's rows: each change, and under the one whose versions are
  /// shown, what is said of them and the versions.
  static List<_Item> _itemsOf(RatingHistoryState state) {
    final changes = state.changes ?? const <RatingChange>[];
    final shown = state.versions;
    return [
      for (final (index, change) in changes.indexed) ...[
        _ChangeItem(change, number: index + 1, total: changes.length),
        if (shown != null && shown.ratingId == change.id) ...[
          if (shown.versions?.isNotEmpty != true ||
              shown.failed ||
              change.isTakenBack)
            _VersionsLine(shown, takenBack: change.isTakenBack),
          for (final (place, version)
              in (shown.versions ?? const <RatingRevision>[]).indexed)
            _VersionItem(
              change.id,
              version,
              // Newest first, numbered from the oldest, as the changes are.
              number: shown.versions!.length - place,
              total: shown.versions!.length,
              takenBack: change.isTakenBack,
            ),
        ],
      ],
    ];
  }

  /// How the last write went, at the page's foot, or nothing.
  Widget _outcome(BuildContext context, RatingHistoryOutcome? outcome) {
    if (outcome == null || !outcome.changed) return const SizedBox.shrink();
    final l10n = GameCollectionLocalizations.of(context);
    return HistoryOutcomeBanner(
      key: RatingHistoryScreen.outcomeKey,
      number: outcome.number,
      failed: outcome.failure != null,
      message: _message(l10n, outcome),
      dismissKey: RatingHistoryScreen.outcomeDismissKey,
      dismissLabel: l10n.ratingOutcomeDismiss,
      onDismiss: () => _dismiss(outcome),
    );
  }

  static String _message(
    GameCollectionLocalizations l10n,
    RatingHistoryOutcome outcome,
  ) => switch (outcome.failure) {
    null => switch (outcome.run.write) {
      RatingWrite.add => l10n.ratingAddedDone,
      RatingWrite.edit => l10n.ratingSavedDone,
      RatingWrite.takeBack => l10n.ratingTakenBackDone,
      RatingWrite.undoTakeBack => l10n.ratingTakeBackUndoneDone,
      RatingWrite.restore => l10n.ratingRestoredDone,
    },
    RatingHistoryFailure.changeGone => l10n.ratingChangeGone,
    RatingHistoryFailure.versionGone => l10n.ratingVersionGone,
    RatingHistoryFailure.dateInFuture => switch (outcome.run.write) {
      RatingWrite.restore => l10n.ratingVersionDateInFuture,
      // A sheet's, said here once the sheet was dismissed.
      _ => l10n.copyDateInFuture,
    },
    RatingHistoryFailure.entryGone => l10n.ratingEntryGone,
    RatingHistoryFailure.notAllowed => l10n.ratingNotAllowed,
    RatingHistoryFailure.rejected => l10n.ratingRejected,
    RatingHistoryFailure.failed => l10n.ratingFailed,
  };
}

/// One row of the page's list.
sealed class _Item {
  const _Item();

  Key get key;
}

final class _ChangeItem extends _Item {
  const _ChangeItem(this.change, {required this.number, required this.total});

  final RatingChange change;

  /// Its place among the changes, from 1, and how many there are.
  final int number;
  final int total;

  @override
  Key get key => ValueKey<(String, String)>(('change', change.id));
}

/// What is said above a change's versions: that they load, failed, are
/// offline, or are none.
final class _VersionsLine extends _Item {
  const _VersionsLine(this.versions, {required this.takenBack});

  final RatingVersions versions;

  /// Whether their change is taken back, so they take no restore.
  final bool takenBack;

  @override
  Key get key => ValueKey<(String, String)>(('versions', versions.ratingId));
}

final class _VersionItem extends _Item {
  const _VersionItem(
    this.ratingId,
    this.version, {
    required this.number,
    required this.total,
    required this.takenBack,
  });

  final String ratingId;
  final RatingRevision version;

  /// Whether its change is taken back, so it takes no restore.
  final bool takenBack;

  /// Its place among the versions, the oldest 1, and how many there are.
  final int number;
  final int total;

  @override
  Key get key => ValueKey<(String, String)>(('version', version.id));
}

/// What a change, or a version, set the rating to, shown and spoken alike.
String _ratingText(GameCollectionLocalizations l10n, int? rating) =>
    rating == null ? l10n.ratingChangeCleared : l10n.ratingChangeRated(rating);

/// When a change, or a version, said the rating changed: as exactly as it is
/// known, written out in full for a screen reader when [spoken].
String _dateText(
  GameCollectionLocalizations l10n,
  PartialDate? date, {
  required bool spoken,
}) => switch (date) {
  null => l10n.ratingChangeDateUnknown,
  final date when spoken => spokenPartialDate(date, l10n.localeName),
  final date => formatPartialDate(date, l10n.localeName),
};

/// One change, as an outlined row (#647) with its actions beneath what it
/// says.
class _ChangeRow extends StatefulWidget {
  const _ChangeRow({
    required this.item,
    required this.state,
    required this.editFocus,
    required this.correctionFocus,
    required this.versionsFocus,
    required this.onEdit,
    required this.onTakeBack,
    required this.onUndo,
    required this.onVersions,
  });

  final _ChangeItem item;
  final RatingHistoryState state;
  final Map<String, FocusNode> editFocus;
  final Map<String, FocusNode> correctionFocus;
  final Map<String, FocusNode> versionsFocus;
  final VoidCallback onEdit;
  final VoidCallback onTakeBack;
  final VoidCallback onUndo;
  final VoidCallback onVersions;

  @override
  State<_ChangeRow> createState() => _ChangeRowState();
}

class _ChangeRowState extends State<_ChangeRow> {
  // Round each action, which keeps its own node: whether it has the focus,
  // and where the page hands it back to.
  late final List<(Map<String, FocusNode>, FocusNode)> _registered = [
    (widget.editFocus, _node('Edit rating change')),
    (widget.correctionFocus, _node('Take back rating change')),
    (widget.versionsFocus, _node('Rating change versions')),
  ];

  static FocusNode _node(String label) =>
      FocusNode(debugLabel: label, canRequestFocus: false, skipTraversal: true);

  String get _id => widget.item.change.id;

  @override
  void initState() {
    super.initState();
    for (final (map, node) in _registered) {
      map[_id] = node;
    }
  }

  @override
  void dispose() {
    for (final (map, node) in _registered) {
      if (map[_id] == node) map.remove(_id);
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final tokens = BgeTokens.of(context);
    final _ChangeItem(:change, :number, :total) = widget.item;
    final running = widget.state.running;
    final takenBack = change.isTakenBack;
    final mine = running?.ratingId == change.id;
    final busy = running == null ? null : l10n.ratingHistoryBusy;
    final rating = _ratingText(l10n, change.rating);
    final spoken = [
      l10n.ratingChangePosition(number, total),
      rating,
      _dateText(l10n, change.occurredOn, spoken: true),
      if (takenBack) l10n.ratingChangeTakenBack,
    ].join(l10n.collectionListDetailSpokenSeparator);
    final open = widget.state.versions?.ratingId == change.id;
    final [edit, correction, versions] = _registered;
    final undoing = mine && running?.write == RatingWrite.undoTakeBack;
    final takingBack = mine && running?.write == RatingWrite.takeBack;
    final offline = BgeConnectivityScope.offlineOf(context);

    return BgeOutlinedRow(
      key: RatingHistoryScreen.rowKey(change.id),
      child: Padding(
        padding: EdgeInsets.all(tokens.spaceSm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // What the change says, read as one.
            Semantics(
              container: true,
              label: spoken,
              excludeSemantics: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(rating, style: theme.textTheme.titleSmall),
                  Text(_dateText(l10n, change.occurredOn, spoken: false)),
                  if (takenBack)
                    Text(
                      l10n.ratingChangeTakenBack,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            const BgeGap.sm(),
            // Each keyed by its place, so each keeps its element and its focus
            // as the change is taken back or brought back.
            Wrap(
              spacing: tokens.spaceSm,
              runSpacing: tokens.spaceSm,
              children: [
                Focus(
                  key: const ValueKey<String>('edit'),
                  focusNode: edit.$2,
                  includeSemantics: false,
                  child: HistoryWriteButton(
                    buttonKey: RatingHistoryScreen.editKey(change.id),
                    label: l10n.ratingChangeEdit,
                    progressLabel: l10n.ratingChangeSaving,
                    own: mine && running?.write == RatingWrite.edit,
                    // The server takes no correction of one taken back.
                    reason: takenBack ? l10n.ratingChangeEditTakenBack : busy,
                    onPressed: widget.onEdit,
                  ),
                ),
                Focus(
                  key: const ValueKey<String>('take_back'),
                  focusNode: correction.$2,
                  includeSemantics: false,
                  child: HistoryWriteButton(
                    buttonKey: RatingHistoryScreen.correctionKey(change.id),
                    label: takenBack
                        ? l10n.ratingChangeUndoTakeBack
                        : l10n.ratingChangeTakeBack,
                    progressLabel: undoing
                        ? l10n.ratingChangeUndoing
                        : l10n.ratingChangeTakingBack,
                    own: takingBack || undoing,
                    reason: busy,
                    onPressed: takenBack ? widget.onUndo : widget.onTakeBack,
                  ),
                ),
                Focus(
                  key: const ValueKey<String>('versions'),
                  focusNode: versions.$2,
                  includeSemantics: false,
                  child: BgeInertButton(
                    inert: false,
                    expanded: open,
                    label: l10n.ratingChangeVersions,
                    onPressed: widget.onVersions,
                    builder: (context, focusNode, onPressed) =>
                        OutlinedButton.icon(
                          key: RatingHistoryScreen.versionsKey(change.id),
                          focusNode: focusNode,
                          onPressed: onPressed,
                          icon: Icon(
                            open ? Icons.expand_less : Icons.expand_more,
                          ),
                          label: Text(l10n.ratingChangeVersions),
                        ),
                  ),
                ),
              ],
            ),
            // Once for the row's actions, each of which has it as its hint.
            if (offline) const BgeOnlineOnlyNote(),
          ],
        ),
      ),
    );
  }
}

/// What is said above a change's versions, indented under it.
class _VersionsLineView extends StatelessWidget {
  const _VersionsLineView({
    required this.versions,
    required this.takenBack,
    required this.onRetry,
  });

  final RatingVersions versions;
  final bool takenBack;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final tokens = BgeTokens.of(context);
    final offline = BgeConnectivityScope.offlineOf(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    Widget line(String text) => Text(text, style: muted);
    final read = versions.versions;

    return Padding(
      padding: EdgeInsetsDirectional.only(
        start: tokens.spaceLg,
        bottom: tokens.spaceSm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (offline)
            line(
              read == null
                  ? l10n.ratingVersionsOffline
                  : l10n.collectionHistoryOfflineKept,
            )
          else if (versions.failed) ...[
            line(l10n.ratingVersionsFailed),
            const BgeGap.xs(),
            HistoryRetry(
              buttonKey: RatingHistoryScreen.versionsRetryKey,
              label: l10n.ratingVersionsRetry,
              reading: versions.read == RatingVersionsRead.reading,
              onPressed: onRetry,
            ),
          ] else if (read == null)
            BgeLoadingState(label: l10n.ratingVersionsLoading)
          else if (read.isEmpty)
            line(l10n.ratingVersionsNone),
          if (takenBack && (read?.isNotEmpty ?? false))
            line(l10n.ratingVersionsTakenBack),
        ],
      ),
    );
  }
}

/// One earlier version of a change, as an outlined row indented under it, with
/// its restore beneath what it held.
class _VersionRow extends StatefulWidget {
  const _VersionRow({
    required this.item,
    required this.state,
    required this.restoreFocus,
    required this.onRestore,
  });

  final _VersionItem item;
  final RatingHistoryState state;
  final Map<String, FocusNode> restoreFocus;
  final VoidCallback onRestore;

  @override
  State<_VersionRow> createState() => _VersionRowState();
}

class _VersionRowState extends State<_VersionRow> {
  final FocusNode _restoreFocus = FocusNode(
    debugLabel: 'Restore rating version',
    canRequestFocus: false,
    skipTraversal: true,
  );

  String get _id => widget.item.version.id;

  /// Whether its own restore is on its way.
  bool _ownOf(RatingHistoryState state) {
    final running = state.running;
    return running?.write == RatingWrite.restore && running?.revisionId == _id;
  }

  @override
  void initState() {
    super.initState();
    widget.restoreFocus[_id] = _restoreFocus;
  }

  @override
  void didUpdateWidget(_VersionRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A restore's outcome lands at the page's foot, and the version it kept
    // heads the list, pushing this one down: its restore, where it has the
    // focus, stays in view.
    if (oldWidget.item.number != widget.item.number ||
        oldWidget.item.total != widget.item.total ||
        _ownOf(oldWidget.state) != _ownOf(widget.state)) {
      keepFocusShownAfterFrame(_restoreFocus);
    }
  }

  @override
  void dispose() {
    if (widget.restoreFocus[_id] == _restoreFocus) {
      widget.restoreFocus.remove(_id);
    }
    _restoreFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final tokens = BgeTokens.of(context);
    final _VersionItem(:version, :number, :total, :takenBack) = widget.item;
    final running = widget.state.running;
    final own = _ownOf(widget.state);
    final title = l10n.ratingVersionPosition(number, total);
    final rating = _ratingText(l10n, version.rating);
    final spoken = [
      title,
      rating,
      _dateText(l10n, version.occurredOn, spoken: true),
    ].join(l10n.collectionListDetailSpokenSeparator);
    final shown = [
      rating,
      _dateText(l10n, version.occurredOn, spoken: false),
    ].join(l10n.collectionListDetailSeparator);

    return Padding(
      // A nested row is indented outside its outline.
      padding: EdgeInsetsDirectional.only(start: tokens.spaceLg),
      child: BgeOutlinedRow(
        key: RatingHistoryScreen.versionKey(_id),
        child: Padding(
          padding: EdgeInsets.all(tokens.spaceSm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                container: true,
                label: spoken,
                excludeSemantics: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.titleSmall),
                    Text(shown),
                  ],
                ),
              ),
              const BgeGap.sm(),
              Focus(
                focusNode: _restoreFocus,
                includeSemantics: false,
                // Shown as it is named, so a voice control user can say what
                // they see.
                child: HistoryWriteButton(
                  buttonKey: RatingHistoryScreen.restoreKey(_id),
                  label: l10n.ratingVersionRestore(number),
                  progressLabel: l10n.ratingVersionRestoring,
                  own: own,
                  // A change taken back takes no restore until it is undone.
                  reason: takenBack
                      ? l10n.ratingVersionsTakenBack
                      : running == null
                      ? null
                      : l10n.ratingHistoryBusy,
                  onPressed: widget.onRestore,
                ),
              ),
              if (BgeConnectivityScope.offlineOf(context))
                const BgeOnlineOnlyNote(),
            ],
          ),
        ),
      ),
    );
  }
}
