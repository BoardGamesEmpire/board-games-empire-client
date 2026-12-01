import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/condition_label.dart';
import 'package:game_collection/src/copies/edition_label.dart';
import 'package:game_collection/src/entry/collection_entry_state.dart';
import 'package:game_collection/src/entry/held_button.dart';
import 'package:game_collection/src/sync_label.dart';
import 'package:game_collection/src/values/partial_date_format.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// The copies of one collection entry, on its page (#1134): a heading that
/// counts them, a row for each one this device holds, and "Add a copy".
///
/// ## A row
///
/// Its edition and the edition's year, else its place in the list, "Copy 2".
/// Then, as each is known, its condition, where the entry is physical, and
/// when it was acquired, as exactly as that is known. A copy the server has
/// yet to get carries the sync badge. What the owner paid, what it is worth,
/// where it came from and the note stay off the row: they are on the copy's
/// own page.
///
/// A screen reader hears one node a row: the copy's place among the copies
/// owned first, which makes every row's name its own, then the same facts.
///
/// ## Copies not cached yet
///
/// The entry counts the copies owned, and this device can hold fewer: one
/// cached before copies were has none until a refresh brings them. A line
/// under the rows says so while any is missing. Before the copies have been
/// read there is neither a row nor the line.
///
/// The count and the copies are two reads, so a copy can be listed just
/// before it is counted. The heading then counts what is listed. A copy that
/// is counted just before it is listed shows the line for as long.
///
/// A row kept though its copy has gone ([CollectionEntryCopy.kept]) is drawn
/// and counted beside the copies owned. It stands in for none of them, listed
/// or not cached.
///
/// ## Where rows keep their place
///
/// Each row is keyed by [CollectionEntryCopy.rowId], the id its copy was first
/// listed under, so it keeps its state, focus included, as rows above it come
/// and go, and as its own copy takes the id the server gave it.
///
/// The rows are laid out whole: an entry owns at most
/// `GameCollectionRepository.maxCopies`.
///
/// ## Where a row's focus goes with it
///
/// A row whose copy goes hands the focus it has to the next row still there,
/// else to the one before it, else to "Add a copy", so a user stays among the
/// copies. So does the row whose copy's page has just closed, its copy removed
/// from there, whether or not it had the focus: a screen reader's tap gives it
/// none. Focus anywhere else on the page is left alone.
class CopiesSection extends StatefulWidget {
  const CopiesSection({
    required this.entry,
    required this.copies,
    required this.held,
    this.onOpenCopy,
    this.onAddCopy,
    super.key,
  });

  /// Key on "Add a copy".
  static const Key addKey = Key('collection_copies.add');

  /// Key on the line for copies not cached yet.
  static const Key notCachedKey = Key('collection_copies.not_cached');

  /// Per-row key: `collection_copies.row_<rowId>`.
  static Key rowKey(String rowId) => Key('collection_copies.row_$rowId');

  /// The entry the copies are of.
  final GameCollection entry;

  /// The copies held, in the order they are listed, or null until they have
  /// been read.
  final List<CollectionEntryCopy>? copies;

  /// Whether the rows and "Add a copy" do nothing for now: they stay in place
  /// and keep the focus they have, and read as disabled.
  final bool held;

  /// Opens a copy's own page, called with a context in the section and the
  /// copy's id as it is now. Null leaves the rows inert content.
  final void Function(BuildContext context, String copyId)? onOpenCopy;

  /// Asks for another copy, called with a context in the section. "Add a
  /// copy" is there only when this is set.
  final void Function(BuildContext context)? onAddCopy;

  @override
  State<CopiesSection> createState() => _CopiesSectionState();
}

class _CopiesSectionState extends State<CopiesSection> {
  /// Each row's node, by its [CollectionEntryCopy.rowId]. The rows own them.
  final Map<String, FocusNode> _rowFocus = {};

  final FocusNode _addFocus = FocusNode(debugLabel: 'Add a copy');

  /// The row whose copy's page was opened from here, until the page with this
  /// section on it is the top one again.
  String? _opened;

  /// Whether a row was pressed in this frame.
  bool _opening = false;

  List<String> get _rowIds => _rowIdsOf(widget);

  static List<String> _rowIdsOf(CopiesSection section) => [
    for (final row in section.copies ?? const <CollectionEntryCopy>[])
      row.rowId,
  ];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // After [didUpdateWidget], in a frame that does both.
    if (ModalRoute.isCurrentOf(context) ?? true) _opened = null;
  }

  @override
  void didUpdateWidget(CopiesSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = _rowIdsOf(oldWidget);
    final left = before.toSet().difference(_rowIds.toSet());
    final from = before.indexWhere(
      (rowId) =>
          left.contains(rowId) &&
          (rowId == _opened || (_rowFocus[rowId]?.hasFocus ?? false)),
    );
    if (from == -1) return;
    handFocusOnAfterFrame(context, to: () => _inPlaceOf(before, from));
  }

  /// What takes the focus of the row that was at [from] in [before].
  FocusNode? _inPlaceOf(List<String> before, int from) {
    final rowIds = _rowIds;
    final rowId =
        before.skip(from + 1).where(rowIds.contains).firstOrNull ??
        before.take(from).where(rowIds.contains).lastOrNull ??
        rowIds.firstOrNull;
    if (rowId != null) return _rowFocus[rowId];
    return widget.onAddCopy == null ? null : _addFocus;
  }

  @override
  void dispose() {
    _addFocus.dispose();
    super.dispose();
  }

  /// Opens [row]'s copy, unless one is being opened.
  ///
  /// A router's page is there a frame after its push, and till then nothing
  /// says it is coming. By the end of that frame it is over this one, or never
  /// will be, as where the push failed or led elsewhere, and the rows open
  /// again.
  void _open(CollectionEntryCopy row) {
    if (_opening || anyRouteOver(context)) return;
    _opening = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => _opening = false)
      ..ensureVisualUpdate();
    _opened = row.rowId;
    widget.onOpenCopy!(context, row.copy.id);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final CopiesSection(:entry, :copies, :held) = widget;
    final listed = copies?.length ?? 0;
    final kept = copies?.where((row) => row.kept).length ?? 0;
    final owned = math.max(entry.quantity, listed - kept) + kept;
    final opens = widget.onOpenCopy != null;
    final add = widget.onAddCopy;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            l10n.collectionCopiesHeading(owned),
            style: theme.textTheme.titleMedium,
          ),
        ),
        const BgeGap.sm(),
        // Their own column, so what comes and goes under them moves none.
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, row) in (copies ?? const []).indexed)
              _CopyRow(
                key: CopiesSection.rowKey(row.rowId),
                rowId: row.rowId,
                focusNodes: _rowFocus,
                copy: row.copy,
                entry: entry,
                number: index + 1,
                owned: owned,
                held: held,
                onOpen: opens ? () => _open(row) : null,
              ),
          ],
        ),
        if (copies != null && listed < owned)
          Text(
            key: CopiesSection.notCachedKey,
            l10n.collectionCopiesNotCached,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        if (add != null) ...[
          const BgeGap.sm(),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: HeldButton(
              buttonKey: CopiesSection.addKey,
              focusNode: _addFocus,
              label: l10n.collectionCopiesAdd,
              outlined: true,
              onPressed: held ? null : () => add(context),
            ),
          ),
        ],
      ],
    );
  }
}

/// One copy, as an outlined row (#647) that opens its page.
///
/// While [held] a press does nothing and the row reads as disabled, but its
/// tile stays enabled underneath, so it keeps the focus it has, as a
/// [HeldButton] does. Its node is built here for the same reason: the tile's
/// own would say it is enabled, with a tap to offer.
class _CopyRow extends StatefulWidget {
  const _CopyRow({
    required this.rowId,
    required this.focusNodes,
    required this.copy,
    required this.entry,
    required this.number,
    required this.owned,
    required this.held,
    required this.onOpen,
    super.key,
  });

  /// The row's own id, which its key says too.
  final String rowId;

  /// Where the row keeps its focus node, under its id, for as long as it is
  /// there.
  final Map<String, FocusNode> focusNodes;

  final CollectionCopy copy;
  final GameCollection entry;

  /// The copy's place in the list, from 1.
  final int number;

  /// The copies the entry owns, listed or not, and the rows kept beside them.
  final int owned;

  final bool held;

  /// Null for a row that opens nothing, and is no control.
  final VoidCallback? onOpen;

  @override
  State<_CopyRow> createState() => _CopyRowState();
}

class _CopyRowState extends State<_CopyRow> {
  // Owned here to say whether the row has focus, which its node has to report
  // now that the one the tile builds is excluded.
  final FocusNode _focusNode = FocusNode(debugLabel: 'Collection copy');

  static void _ignore() {}

  @override
  void initState() {
    super.initState();
    widget.focusNodes[widget.rowId] = _focusNode;
  }

  @override
  void dispose() {
    widget.focusNodes.remove(widget.rowId);
    _focusNode.dispose();
    super.dispose();
  }

  /// Where the copy stands on its way to the server, or null once it has it.
  ///
  /// Looked up under the copy's own id, which a stuck add names beside its
  /// entry's. The entry's is there while any change to it is stuck, and this
  /// copy's add may only be waiting.
  BgeSyncState? _syncState(BuildContext context) => widget.copy.isLocalOnly
      ? BgeSyncStatusScope.stateOf(
          context,
          recordId: widget.copy.id,
          unsynced: true,
        )
      : null;

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final copy = widget.copy;
    final open = widget.onOpen;
    final opens = open != null;
    final held = opens && widget.held;
    final edition = editionLabel(l10n, copy.release);
    // The server takes one for a physical copy only.
    final condition = switch (widget.entry.medium) {
      GameMedium.physical => copy.condition,
      GameMedium.digital => null,
    };
    final acquiredOn = copy.acquiredOn;
    final details = [
      if (condition != null) conditionLabel(l10n, condition),
      if (acquiredOn != null)
        l10n.collectionCopyAcquired(
          formatPartialDate(acquiredOn, l10n.localeName),
        ),
    ];
    final syncState = _syncState(context);
    final syncWords = syncState == null ? null : syncLabel(l10n, syncState);
    final spoken = [
      l10n.collectionCopyPosition(widget.number, widget.owned),
      ?edition,
      if (condition != null)
        l10n.collectionCopyConditionSpoken(conditionLabel(l10n, condition)),
      if (acquiredOn != null)
        l10n.collectionCopyAcquired(
          spokenPartialDate(acquiredOn, l10n.localeName),
        ),
      ?syncWords,
    ].join(l10n.collectionListDetailSpokenSeparator);
    final disabledColor = Theme.of(context).disabledColor;
    final clear = disabledColor.withValues(alpha: 0);

    return BgeOutlinedRow(
      child: ListenableBuilder(
        listenable: _focusNode,
        builder: (context, tile) => Semantics(
          container: true,
          button: opens ? true : null,
          enabled: opens ? !held : null,
          focusable: opens ? true : null,
          focused: opens ? _focusNode.hasPrimaryFocus : null,
          label: spoken,
          onTap: held ? null : open,
          // As `Focus` has it: withheld on iOS (flutter/flutter#150030).
          onFocus: !opens || defaultTargetPlatform == TargetPlatform.iOS
              ? null
              : _focusNode.requestFocus,
          excludeSemantics: true,
          child: tile,
        ),
        child: BgeRowFocusRing(
          focusNode: _focusNode,
          builder: (_, row) => ListTile(
            focusNode: row.focusNode,
            onFocusChange: row.onFocusChange,
            focusColor: row.focusColor,
            onTap: row.onTap(held ? _ignore : open),
            // Drawn as a disabled row is, and with no answer to a press or a
            // hover. The focus ring and tint stay, since they are how a
            // keyboard user sees where they are.
            textColor: held ? disabledColor : null,
            mouseCursor: held ? SystemMouseCursors.basic : null,
            hoverColor: held ? clear : null,
            splashColor: held ? clear : null,
            enableFeedback: !held,
            title: Text(edition ?? l10n.collectionCopyNumbered(widget.number)),
            subtitle: details.isEmpty && syncState == null
                ? null
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (details.isNotEmpty)
                        Text(details.join(l10n.collectionListDetailSeparator)),
                      if (syncState != null) ...[
                        if (details.isNotEmpty) const BgeGap.xs(),
                        BgeSyncBadge(state: syncState, label: syncWords!),
                      ],
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
