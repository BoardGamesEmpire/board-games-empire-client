import 'package:flutter/material.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/condition_label.dart';
import 'package:game_collection/src/copies/edition_label.dart';
import 'package:game_collection/src/entry/held_button.dart';
import 'package:game_collection/src/history/copy_history_cubit.dart';
import 'package:game_collection/src/history/history_retry.dart';
import 'package:game_collection/src/history/past_copy.dart';
import 'package:game_collection/src/values/money_format.dart';
import 'package:game_collection/src/values/partial_date_format.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// "Earlier versions": what a copy said before each of its owner's changes,
/// newest first, each with a way to restore it, on the copy's page (#1134).
///
/// A sliver, for the copy's page of slivers: the versions are never paged
/// (backend#1591), so a copy changed hundreds of times has hundreds of them,
/// and they are built as they come into view, each keyed by its id so it keeps
/// its place and its focus as the list is read again.
///
/// ## A version
///
/// Its place among them, "Version 2 of 5", then what the copy said: whether it
/// was the user's then or removed, when and why, its edition, condition, when
/// it was acquired, where from, what was paid and what it was worth, and on a
/// line of its own its note. A version is told by what it held, not by when it
/// was kept: that is a server stamp, which orders them and is no date to show
/// (#1134). What the owner paid, and the rest, are the owner's own, on the
/// owner's own page.
///
/// ## Restore
///
/// Each version's own, and a direct write: offline it is unavailable and says
/// why, through `BgeOnlineOnly`. While its own restore runs it does nothing and
/// says "Restoring…", keeping the focus. While any other change to the copy
/// runs it is unavailable, and says why as its hint. A copy taken back takes
/// no restore until the take-back is undone, which a line under the heading
/// says.
///
/// ## What it says above the versions
///
/// While the copy isn't on the server, that they appear once it has synced,
/// and nothing is asked. While they are read for the first time, a spinner.
/// Offline, that they load once back online, or, over versions read before,
/// that those may be out of date. A read that fails says so, with a way to try
/// again, above what was read before. None, that a change keeps one.
class CopyHistorySection extends StatelessWidget {
  const CopyHistorySection({
    required this.state,
    required this.copy,
    required this.busy,
    required this.onRestore,
    required this.onRetry,
    required this.restoreFocus,
    super.key,
  });

  /// Key on the heading.
  static const Key headingKey = Key('copy_history.heading');

  /// Key on a failed read's retry.
  static const Key retryKey = Key('copy_history.retry');

  /// Per-version key, on the version's restore: `copy_history.restore_<id>`.
  static Key restoreKey(String revisionId) =>
      Key('copy_history.restore_$revisionId');

  final CopyHistoryState state;

  /// The copy the page shows.
  final CollectionCopy copy;

  /// Whether another change to the copy, an edit or a removal, is on its way.
  final bool busy;

  /// Restores the version given.
  final void Function(CopyRevision version) onRestore;

  final VoidCallback onRetry;

  /// Where each version's restore keeps the node round it, by version id, for
  /// as long as it is built, so the page can hand focus back to it.
  final Map<String, FocusNode> restoreFocus;

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final offline = BgeConnectivityScope.offlineOf(context);
    final versions = copy.isLocalOnly ? null : state.versions;
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    Widget line(String text) => Text(text, style: muted);
    final takenBack = copy.retractedAt != null;

    final above = <Widget>[
      if (copy.isLocalOnly)
        line(l10n.collectionCopyVersionsNotSynced)
      else if (offline)
        line(
          versions == null
              ? l10n.collectionCopyVersionsOffline
              : l10n.collectionHistoryOfflineKept,
        )
      else if (state.versionsFailed) ...[
        line(l10n.collectionCopyVersionsFailed),
        const BgeGap.xs(),
        HistoryRetry(
          buttonKey: CopyHistorySection.retryKey,
          label: l10n.collectionCopyVersionsRetry,
          reading: state.versionsRead == CopyVersionsRead.reading,
          onPressed: onRetry,
        ),
      ] else if (versions == null)
        BgeLoadingState(label: l10n.collectionCopyVersionsLoading)
      else if (versions.isEmpty)
        line(l10n.collectionCopyVersionsNone),
      if (takenBack && (versions?.isNotEmpty ?? false))
        line(l10n.collectionCopyVersionsTakenBack),
    ];

    final shown = versions ?? const <CopyRevision>[];
    // Each version's place, newest first, found once a build.
    final places = {
      for (final (index, version) in shown.indexed) version.id: index + 1,
    };
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const BgeGap.lg(),
              Semantics(
                key: CopyHistorySection.headingKey,
                header: true,
                child: Text(
                  l10n.collectionCopyVersionsHeading,
                  style: theme.textTheme.titleMedium,
                ),
              ),
              const BgeGap.sm(),
              ...above,
              if (above.isNotEmpty) const BgeGap.sm(),
            ],
          ),
        ),
        BgeKeyedSliverList<CopyRevision>(
          items: shown,
          keyOf: (version) => ValueKey<String>(version.id),
          itemBuilder: (context, version) => _VersionRow(
            version: version,
            number: places[version.id]!,
            total: shown.length,
            restoring: state.restoring == version.id,
            // Another change under way, or a copy taken back, which takes no
            // restore.
            available: !busy && state.running == null && !takenBack,
            busy: busy || state.running != null,
            takenBack: takenBack,
            focusNodes: restoreFocus,
            onRestore: () => onRestore(version),
          ),
        ),
      ],
    );
  }
}

/// One earlier version, as an outlined row (#647) with its restore beneath
/// what it held.
class _VersionRow extends StatefulWidget {
  const _VersionRow({
    required this.version,
    required this.number,
    required this.total,
    required this.restoring,
    required this.available,
    required this.busy,
    required this.takenBack,
    required this.focusNodes,
    required this.onRestore,
  });

  final CopyRevision version;

  /// Its place among the versions, newest first, and how many there are.
  final int number;
  final int total;

  /// Whether its own restore is on its way.
  final bool restoring;

  /// Whether a restore can start: no other change is on its way, and the copy
  /// isn't taken back.
  final bool available;

  /// Whether that is for another change on its way.
  final bool busy;

  /// Whether that is for the copy being taken back, which takes no restore
  /// until that is undone.
  final bool takenBack;

  final Map<String, FocusNode> focusNodes;
  final VoidCallback onRestore;

  @override
  State<_VersionRow> createState() => _VersionRowState();
}

class _VersionRowState extends State<_VersionRow> {
  /// Round the restore, which keeps its own node: whether it has the focus,
  /// and where the page hands it back to.
  final FocusNode _restoreFocus = FocusNode(
    debugLabel: 'Restore version',
    canRequestFocus: false,
    skipTraversal: true,
  );

  @override
  void initState() {
    super.initState();
    widget.focusNodes[widget.version.id] = _restoreFocus;
  }

  @override
  void dispose() {
    if (widget.focusNodes[widget.version.id] == _restoreFocus) {
      widget.focusNodes.remove(widget.version.id);
    }
    _restoreFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final values = widget.version.values;
    final locale = l10n.localeName;
    final separator = l10n.collectionListDetailSeparator;
    final status = values.isOwned
        ? (
            shown: [l10n.collectionCopyVersionOwned],
            spoken: [l10n.collectionCopyVersionOwned],
          )
        : pastCopyStatus(l10n, values);
    final edition =
        editionLabel(l10n, values.release) ?? l10n.collectionCopyEditionNone;
    final condition = values.condition;
    final acquiredOn = values.acquiredOn;
    final from = CopyDraft.trimmedOrNone(values.acquiredFrom);
    final paid = values.pricePaid;
    final worth = values.currentValue;
    final note = CopyDraft.writtenOrNone(values.note);
    List<String> facts({required bool spoken}) => [
      edition,
      if (condition != null && spoken)
        l10n.collectionCopyConditionSpoken(conditionLabel(l10n, condition))
      else if (condition != null)
        conditionLabel(l10n, condition),
      if (acquiredOn != null)
        l10n.collectionCopyAcquired(
          spoken
              ? spokenPartialDate(acquiredOn, locale)
              : formatPartialDate(acquiredOn, locale),
        ),
      if (from != null) l10n.collectionCopyVersionFrom(from),
      if (paid != null)
        l10n.collectionCopyVersionPaid(formatMoney(paid, locale)),
      if (worth != null)
        l10n.collectionCopyVersionWorth(formatMoney(worth, locale)),
    ];
    final title = l10n.collectionCopyVersionPosition(
      widget.number,
      widget.total,
    );
    final spoken = [
      title,
      ...status.spoken,
      ...facts(spoken: true),
      if (note != null) l10n.collectionCopyVersionNote(note),
    ].join(l10n.collectionListDetailSpokenSeparator);
    // Shown as it is named, so a voice control user can say what they see.
    final restoreLabel = widget.restoring
        ? l10n.collectionCopyVersionRestoring
        : l10n.collectionCopyVersionRestore(widget.number);
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final tokens = BgeTokens.of(context);

    return BgeOutlinedRow(
      child: Padding(
        padding: EdgeInsets.all(tokens.spaceSm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // What the version held, read as one.
            Semantics(
              container: true,
              label: spoken,
              excludeSemantics: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: theme.textTheme.titleSmall),
                  Text(status.shown.join(separator)),
                  Text(facts(spoken: false).join(separator), style: muted),
                  if (note != null)
                    Text(l10n.collectionCopyVersionNote(note), style: muted),
                ],
              ),
            ),
            const BgeGap.sm(),
            Focus(
              focusNode: _restoreFocus,
              includeSemantics: false,
              child: BgeOnlineOnly(
                enabled: widget.available || widget.restoring,
                showNote: false,
                // Why it is unavailable, where it is for something other than
                // the connection, which the wrapper says.
                child: Semantics(
                  hint: widget.restoring
                      ? null
                      : widget.takenBack
                      ? l10n.collectionCopyVersionsTakenBack
                      : widget.busy
                      ? l10n.collectionCopyCorrectionBusy
                      : null,
                  child: BgeInertButton(
                    inert: widget.restoring,
                    label: restoreLabel,
                    onPressed:
                        (widget.available || widget.restoring) &&
                            !BgeConnectivityScope.offlineOf(context)
                        ? widget.onRestore
                        : null,
                    builder: (context, focusNode, onPressed) => OutlinedButton(
                      key: CopyHistorySection.restoreKey(widget.version.id),
                      focusNode: focusNode,
                      style: widget.restoring
                          ? HeldButton.heldStyle(
                              context,
                              outlined: true,
                              muted: false,
                            )
                          : null,
                      onPressed: onPressed,
                      child: Text(restoreLabel),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
