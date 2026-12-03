import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/condition_label.dart';
import 'package:game_collection/src/copies/copy_row_shell.dart';
import 'package:game_collection/src/copies/edition_label.dart';
import 'package:game_collection/src/history/copy_corrections.dart';
import 'package:game_collection/src/history/history_retry.dart';
import 'package:game_collection/src/history/past_copies_cubit.dart';
import 'package:game_collection/src/history/past_copy.dart';
import 'package:game_collection/src/values/partial_date_format.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// "Past copies": the copies of a game the user no longer has, on its entry's
/// page (#1134, #264).
///
/// ## What a row says
///
/// The copy's edition, then what became of it, in words: removed, when, by the
/// date the user gave and never by the server's stamp, and why, in the remove
/// dialog's words; or that it went with the game, where its removal is the
/// entry's own ([removedWithGame]); or that it was taken back. Those removed
/// come first, then those taken back. Its condition, where the entry is
/// physical, and when it was acquired follow, as on a copy's own row. What the
/// owner paid, what it was worth, where it came from and its note stay off the
/// row: they are on the copy's page, which the row opens ([onOpen]).
///
/// A screen reader hears one node a row: its place among the past copies
/// first, which makes every row's name its own, then the same words.
///
/// ## When it reads
///
/// From the server, as the page opens, and again whenever the page is
/// uncovered, since the copy's page may have changed one. Never paged
/// (backend#1591); the rows are laid out whole, as the copies' own are. A game
/// the server doesn't have yet asks nothing, and says when they appear.
/// Offline, it asks nothing and says so, and keeps what it read; it reads once
/// the connection is back, if it hasn't since, or was uncovered meanwhile, or
/// had a read waiting on one under way. A read that fails says so, with
/// a way to try again, and keeps what it read.
///
/// ## On a removed game's page
///
/// With [removedEntry], it reads the entry too, and lists copies only from a
/// read that found the game removed: that read's `deletedAt` is what says a
/// copy went with the game. A live entry has none, so on a live page none did.
/// It is hidden where the last read landed and the server doesn't have the game
/// removed, or has no such game, and where the game never synced. Until a read
/// lands, it says it loads, that it is offline, or that the read failed, with
/// its retry, as on a live page.
///
/// ## Where a row's focus goes with it
///
/// A row whose copy leaves the list, as one brought back on its page does,
/// hands the focus it has to the next past copy's row still there, else to the
/// one before it, else to the copy's own row among the copies, else to "Add a
/// copy" ([focusOwned]). So does the row whose copy's page has just closed,
/// whether or not it had the focus: a screen reader's tap gives it none. As
/// the copies' own rows do (`CopiesSection`). Focus anywhere else on the page
/// is left alone.
///
/// ## Behind the server
///
/// A copy the server has removed or taken back that this device's store still
/// holds as owned ([ownedHere]), as one taken back on another device before a
/// refresh here, reads the entry again as a correction does
/// ([CopyCorrections.readEntryAgain]), so it leaves the copies and isn't
/// listed twice. Not while the entry has changes queued: the merge leaves it
/// to the queue, which settles it. Not offline either: it is checked again
/// once back online.
class PastCopiesSection extends StatefulWidget {
  const PastCopiesSection({
    required this.corrections,
    required this.entryId,
    this.item,
    this.localOnly = false,
    this.removedEntry = false,
    this.held = false,
    this.ownedHere = const {},
    this.onOpen,
    this.focusOwned,
    super.key,
  });

  /// Key on the heading.
  static const Key headingKey = Key('past_copies.heading');

  /// Key on the failed read's retry.
  static const Key retryKey = Key('past_copies.retry');

  /// Per-row key: `past_copies.row_<copyId>`.
  static Key rowKey(String copyId) => Key('past_copies.row_$copyId');

  /// Reads the copies, and with [removedEntry] the entry.
  final CopyCorrections corrections;

  /// The entry, under the id it has now.
  final String entryId;

  /// The entry as this device last read it, or null where it never has.
  final GameCollectionListItem? item;

  /// Whether the entry is this device's alone so far.
  final bool localOnly;

  /// Whether this is a removed entry's page. See the class doc.
  final bool removedEntry;

  /// Whether the rows do nothing for now, as a removal of the game runs: they
  /// stay in place, keep the focus they have, and read as disabled.
  final bool held;

  /// The ids of the copies this device's store holds as owned. See "Behind the
  /// server".
  final Set<String> ownedHere;

  /// Opens a past copy's page, called with a context in the section and the
  /// copy as read. Null leaves the rows inert content.
  final void Function(BuildContext context, PastCopy copy)? onOpen;

  /// Where the focus of a row goes, called with its copy's id, where the copy
  /// is owned again and no past copy's row is left to take it: the copy's own
  /// row among the copies, else "Add a copy". Null, or a null answer, hands it
  /// nowhere.
  final FocusNode? Function(String copyId)? focusOwned;

  @override
  State<PastCopiesSection> createState() => _PastCopiesSectionState();
}

class _PastCopiesSectionState extends State<PastCopiesSection> {
  late final PastCopiesCubit _cubit = PastCopiesCubit(
    corrections: widget.corrections,
    offline: () => _offline ?? false,
  );

  /// What the page last was: offline, and covered by another route.
  bool? _offline;
  bool _covered = false;

  /// Whether the read asked for as the page was uncovered is still to come:
  /// one uncovered offline reads once back online, whatever was read before.
  bool _refreshDue = false;

  /// Whether a row was pressed in this frame.
  bool _opening = false;

  /// Each row's node, by its copy's id. The rows own them.
  final Map<String, FocusNode> _rowFocus = {};

  /// The copy whose page was opened from here, until a read made since that
  /// page closed has landed: one numbered from [_openedUntil] on, where the
  /// page has closed. A read under way as it closed may still list the copy.
  String? _opened;
  int? _openedUntil;

  /// The ids of the copies listed, in their order, as last read.
  List<String> _listed = const [];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final offline = BgeConnectivityScope.offlineOf(context);
    final covered = !(ModalRoute.isCurrentOf(context) ?? true);
    final wasOffline = _offline;
    final uncovered = _covered && !covered;
    _offline = offline;
    _covered = covered;
    // Whether the read it asks for begins now or once one under way ends.
    if (uncovered) {
      _openedUntil = _cubit.readsBegun + 1;
      _refreshDue = true;
    }
    if (offline || covered) return;
    final state = _cubit.state;
    final neverRead =
        state.read == PastCopiesRead.unread ||
        state.read == PastCopiesRead.failed;
    final cameOnline = wasOffline ?? false;
    if (wasOffline == null ||
        _refreshDue ||
        (cameOnline && (neverRead || _cubit.readPending))) {
      _refreshDue = false;
      _load();
    } else if (cameOnline && state.read == PastCopiesRead.read) {
      // Not checked against the store's copies while offline.
      _readBehind(state);
    }
  }

  @override
  void didUpdateWidget(PastCopiesSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entryId != widget.entryId ||
        oldWidget.localOnly != widget.localOnly) {
      _load();
      return;
    }
    // A read that landed before the store's copies did, or while the entry
    // had changes queued, is checked again against them. Not under a page
    // opened from here, as a copy's that brings one back: the read made as it
    // closes checks them.
    if (_covered) return;
    final cleaned =
        (oldWidget.item?.entry.isDirty ?? false) &&
        !(widget.item?.entry.isDirty ?? true);
    final state = _cubit.state;
    if (state.read == PastCopiesRead.read &&
        (cleaned || !setEquals(oldWidget.ownedHere, widget.ownedHere))) {
      _readBehind(state);
    }
  }

  @override
  void dispose() {
    // A read still out changes nothing once this is closed.
    _cubit.close().ignore();
    super.dispose();
  }

  void _load() {
    if (_offline ?? false) return;
    _cubit
        .load(
          widget.entryId,
          localOnly: widget.localOnly,
          readEntry: widget.removedEntry,
        )
        .ignore();
  }

  /// Opens [copy], unless a row is being opened: as a copy's row does, a
  /// second press in the frame of the first, or over a route it opened, does
  /// nothing.
  void _open(PastCopy copy) {
    if (_opening || anyRouteOver(context)) return;
    _opening = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => _opening = false)
      ..ensureVisualUpdate();
    _opened = copy.copy.id;
    _openedUntil = null;
    widget.onOpen!(context, copy);
  }

  void _onState(BuildContext context, PastCopiesState state) {
    final before = _listed;
    final listed = [
      for (final copy in _listedOf(state) ?? const <CollectionCopy>[]) copy.id,
    ];
    _listed = listed;
    final from = before.indexWhere(
      (copyId) =>
          !listed.contains(copyId) &&
          (copyId == _opened || (_rowFocus[copyId]?.hasFocus ?? false)),
    );
    if (from != -1) {
      handFocusOnAfterFrame(context, to: () => _inPlaceOf(before, from));
    }
    // Only a read that landed says whether the copy has left: one that failed
    // keeps it, so a retry that takes its row away still hands the focus on.
    if (state.read == PastCopiesRead.read &&
        (ModalRoute.isCurrentOf(context) ?? true) &&
        state.number >= (_openedUntil ?? 0)) {
      _opened = null;
      _openedUntil = null;
    }
    if (state.read == PastCopiesRead.read) _readBehind(state);
  }

  /// What takes the focus of the row that was at [from] in [before].
  FocusNode? _inPlaceOf(List<String> before, int from) {
    final listed = _listed;
    final copyId =
        before.skip(from + 1).where(listed.contains).firstOrNull ??
        before.take(from).where(listed.contains).lastOrNull;
    if (copyId != null) return _rowFocus[copyId];
    return widget.focusOwned?.call(before[from]);
  }

  /// Reads the entry again where [state] has a copy this device's store still
  /// holds as owned. See "Behind the server".
  void _readBehind(PastCopiesState state) {
    final entry = widget.item?.entry;
    // Offline, it would only fail: it is checked again once back online.
    if ((_offline ?? false) ||
        widget.removedEntry ||
        widget.localOnly ||
        entry == null ||
        entry.isDirty ||
        entry.isLocalOnly) {
      return;
    }
    final ownedHere = widget.ownedHere;
    final copies = state.copies ?? const <CollectionCopy>[];
    if (!copies.any((copy) => ownedHere.contains(copy.id))) return;
    widget.corrections.readEntryAgain(widget.entryId).ignore();
  }

  /// The copies the section lists from [state], or null where it lists none
  /// yet: on a removed game's page, only those of a read that found it
  /// removed.
  List<CollectionCopy>? _listedOf(PastCopiesState state) =>
      widget.removedEntry && state.entry?.snapshot.entry.deletedAt == null
      ? null
      : state.copies;

  @override
  Widget build(BuildContext context) =>
      BlocListener<PastCopiesCubit, PastCopiesState>(
        bloc: _cubit,
        listener: _onState,
        child: BlocBuilder<PastCopiesCubit, PastCopiesState>(
          bloc: _cubit,
          builder: _build,
        ),
      );

  Widget _build(BuildContext context, PastCopiesState state) {
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final offline = BgeConnectivityScope.offlineOf(context);
    final serverEntry = state.entry;
    final deletedAt = serverEntry?.snapshot.entry.deletedAt;
    // A removed game's page lists them from a read that found it removed. A
    // read that landed otherwise, or a game that never synced, shows nothing;
    // until one lands, it says how the read stands.
    if (widget.removedEntry &&
        deletedAt == null &&
        (widget.localOnly ||
            state.read == PastCopiesRead.notSynced ||
            state.read == PastCopiesRead.read)) {
      return const SizedBox.shrink();
    }
    final copies = _listedOf(state);
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    Widget line(String text) => Text(text, style: muted);

    final item = widget.item;
    final title = item?.title ?? serverEntry?.summary.game.title;
    final platformName =
        item?.platformName ?? serverEntry?.summary.platformName;
    final medium = item?.entry.medium ?? serverEntry?.snapshot.entry.medium;
    final open = widget.onOpen;
    final opens = open != null && title != null && platformName != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          key: PastCopiesSection.headingKey,
          header: true,
          child: Text(
            l10n.collectionPastCopiesHeading,
            style: theme.textTheme.titleMedium,
          ),
        ),
        const BgeGap.sm(),
        // Their own column, so what comes and goes under them moves none.
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, copy) in (copies ?? const []).indexed)
              _PastCopyRow(
                key: PastCopiesSection.rowKey(copy.id),
                focusNodes: _rowFocus,
                copy: copy,
                number: index + 1,
                total: copies!.length,
                medium: medium,
                entryDeletedAt: deletedAt,
                held: widget.held,
                onOpen: opens
                    ? () => _open(
                        PastCopy(
                          copy: copy,
                          title: title,
                          platformName: platformName,
                          medium: medium ?? GameMedium.physical,
                          entryDeletedAt: deletedAt,
                        ),
                      )
                    : null,
              ),
          ],
        ),
        ...switch ((state.read, copies)) {
          // Before the connection: there is nothing on the server to ask for.
          _ when widget.localOnly || state.read == PastCopiesRead.notSynced => [
            line(l10n.collectionPastCopiesNotSynced),
          ],
          (_, _) when offline => [
            line(
              copies == null
                  ? l10n.collectionPastCopiesOffline
                  : l10n.collectionHistoryOfflineKept,
            ),
          ],
          (_, _) when state.failed => [
            line(l10n.collectionPastCopiesFailed),
            const BgeGap.xs(),
            HistoryRetry(
              buttonKey: PastCopiesSection.retryKey,
              label: l10n.collectionPastCopiesRetry,
              reading: state.read == PastCopiesRead.reading,
              onPressed: _load,
            ),
          ],
          (PastCopiesRead.unread || PastCopiesRead.reading, null) => [
            BgeLoadingState(label: l10n.collectionPastCopiesLoading),
          ],
          (_, final copies?) when copies.isEmpty => [
            line(l10n.collectionPastCopiesNone),
          ],
          _ => const <Widget>[],
        },
      ],
    );
  }
}

/// One past copy, as an outlined row (#647) that opens its page, in the shell a
/// copy's own row has ([CopyRowShell]).
///
/// Held, a press does nothing and the row reads as disabled, but it keeps the
/// focus it has, as a copy's own row does.
class _PastCopyRow extends StatefulWidget {
  const _PastCopyRow({
    required this.focusNodes,
    required this.copy,
    required this.number,
    required this.total,
    required this.medium,
    required this.entryDeletedAt,
    required this.held,
    required this.onOpen,
    super.key,
  });

  /// Where the row keeps its focus node, under its copy's id, for as long as
  /// it is there.
  final Map<String, FocusNode> focusNodes;

  final CollectionCopy copy;

  /// Its place among the past copies, from 1, and how many there are.
  final int number;
  final int total;

  /// Whether the entry's copies are physical, or null where it isn't known.
  final GameMedium? medium;

  /// When the server removed the entry, or null.
  final DateTime? entryDeletedAt;

  final bool held;

  /// Null for a row that opens nothing, and is no control.
  final VoidCallback? onOpen;

  @override
  State<_PastCopyRow> createState() => _PastCopyRowState();
}

class _PastCopyRowState extends State<_PastCopyRow> {
  // Owned here to say whether the row has focus, which its node has to report
  // now that the one the tile builds is excluded.
  final FocusNode _focusNode = FocusNode(debugLabel: 'Past copy');

  @override
  void initState() {
    super.initState();
    widget.focusNodes[widget.copy.id] = _focusNode;
  }

  @override
  void dispose() {
    if (widget.focusNodes[widget.copy.id] == _focusNode) {
      widget.focusNodes.remove(widget.copy.id);
    }
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final copy = widget.copy;
    final edition =
        editionLabel(l10n, copy.release) ?? l10n.collectionCopyEditionNone;
    final status = pastCopyStatus(
      l10n,
      copy,
      entryDeletedAt: widget.entryDeletedAt,
    );
    // The server takes one for a physical copy only.
    final condition = widget.medium == GameMedium.digital
        ? null
        : copy.condition;
    final acquiredOn = copy.acquiredOn;
    final locale = l10n.localeName;
    final details = [
      if (condition != null) conditionLabel(l10n, condition),
      if (acquiredOn != null)
        l10n.collectionCopyAcquired(formatPartialDate(acquiredOn, locale)),
    ];
    final spoken = [
      l10n.collectionPastCopyPosition(widget.number, widget.total),
      edition,
      ...status.spoken,
      if (condition != null)
        l10n.collectionCopyConditionSpoken(conditionLabel(l10n, condition)),
      if (acquiredOn != null)
        l10n.collectionCopyAcquired(spokenPartialDate(acquiredOn, locale)),
    ].join(l10n.collectionListDetailSpokenSeparator);
    final separator = l10n.collectionListDetailSeparator;

    return CopyRowShell(
      focusNode: _focusNode,
      label: spoken,
      held: widget.held,
      onOpen: widget.onOpen,
      title: Text(edition),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(status.shown.join(separator)),
          if (details.isNotEmpty) Text(details.join(separator)),
        ],
      ),
    );
  }
}
