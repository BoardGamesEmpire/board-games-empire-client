import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/condition_label.dart';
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
/// ## Where rows keep their place
///
/// Each row is keyed by [CollectionEntryCopy.rowId], the id its copy was first
/// listed under, so it keeps its state, focus included, as rows above it come
/// and go, and as its own copy takes the id the server gave it.
///
/// The rows are laid out whole: an entry owns at most
/// `GameCollectionRepository.maxCopies`.
class CopiesSection extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final copies = this.copies;
    final listed = copies?.length ?? 0;
    final owned = math.max(entry.quantity, listed);
    final open = onOpenCopy;
    final add = onAddCopy;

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
                key: rowKey(row.rowId),
                copy: row.copy,
                entry: entry,
                number: index + 1,
                owned: owned,
                held: held,
                onOpen: open == null ? null : () => open(context, row.copy.id),
              ),
          ],
        ),
        if (copies != null && listed < owned)
          Text(
            key: notCachedKey,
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
              buttonKey: addKey,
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
    required this.copy,
    required this.entry,
    required this.number,
    required this.owned,
    required this.held,
    required this.onOpen,
    super.key,
  });

  final CollectionCopy copy;
  final GameCollection entry;

  /// The copy's place in the list, from 1.
  final int number;

  /// The copies the entry owns, listed or not.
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
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  /// The copy's edition and its year, as far as the release says, else null.
  static String? _edition(
    GameCollectionLocalizations l10n,
    CopyRelease? release,
  ) {
    // A blank name is none.
    final name = switch (release?.editionName?.trim()) {
      final name? when name.isNotEmpty => name,
      _ => null,
    };
    return switch ((name, release?.releaseYear)) {
      (final name?, final year?) => l10n.collectionCopyEditionWithYear(
        name,
        '$year',
      ),
      (final name?, null) => name,
      (null, final year?) => l10n.collectionCopyEditionYearOnly('$year'),
      (null, null) => null,
    };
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
    final edition = _edition(l10n, copy.release);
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
