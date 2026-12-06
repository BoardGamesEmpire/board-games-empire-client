import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sync_queue/l10n/sync_localizations.dart';
import 'package:sync_queue/src/recovery/stuck_sync_op.dart';
import 'package:sync_queue/src/recovery/stuck_sync_ops_bloc.dart';
import 'package:sync_queue/src/recovery/stuck_sync_ops_event.dart';
import 'package:sync_queue/src/recovery/stuck_sync_ops_state.dart';
import 'package:sync_queue/src/recovery/sync_recovery.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// The changes that couldn't sync, each with a retry and a discard (#190).
///
/// Lists every stuck op in queue order, described in plain words. A copy's add
/// has a second line of what was said about the copy, so two of one game can be
/// told apart (#1134). The error the queue recorded is never shown: it can hold
/// server messages and URLs, and the app can't tell a refusal from an op that
/// ran out of retries, so one status line serves both.
///
/// A discard asks first, because it can delete what the op created on this
/// device, such as a household that only exists here.
///
/// Decoupled from DI like the household screens: the shell builds the
/// [SyncRecovery] from the active session's container and passes it in.
class StuckSyncOpsScreen extends StatelessWidget {
  const StuckSyncOpsScreen({required this.recovery, super.key});

  static const Key loadingKey = Key('stuck_sync_ops.loading');
  static const Key emptyKey = Key('stuck_sync_ops.empty');
  static const Key errorKey = Key('stuck_sync_ops.error');
  static const Key actionFailedKey = Key('stuck_sync_ops.action_failed');
  static const Key refusedAgainKey = Key('stuck_sync_ops.refused_again');
  static const Key discardConfirmKey = Key('stuck_sync_ops.discard_confirm');

  static Key rowKey(String entryId) => Key('stuck_sync_ops.row_$entryId');
  static Key retryKey(String entryId) => Key('stuck_sync_ops.retry_$entryId');
  static Key discardKey(String entryId) =>
      Key('stuck_sync_ops.discard_$entryId');

  final SyncRecovery recovery;

  @override
  Widget build(BuildContext context) => BlocProvider<StuckSyncOpsBloc>(
    create: (_) => StuckSyncOpsBloc(recovery: recovery),
    child: const _StuckSyncOpsView(),
  );
}

class _StuckSyncOpsView extends StatelessWidget {
  const _StuckSyncOpsView();

  @override
  Widget build(BuildContext context) {
    final l10n = SyncLocalizations.of(context);
    final tokens = BgeTokens.of(context);

    return BlocBuilder<StuckSyncOpsBloc, StuckSyncOpsState>(
      builder: (context, state) {
        final ops = switch (state) {
          StuckSyncOpsReady(:final ops) => ops,
          _ => const <StuckSyncOp>[],
        };
        return BgePage.slivers(
          title: Text(l10n.syncStuckTitle),
          width: BgePageWidth.pane,
          semanticChildCount: ops.isEmpty ? null : ops.length,
          slivers: [
            if (state case StuckSyncOpsReady(:final problem?))
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(bottom: tokens.spaceMd),
                  child: switch (problem) {
                    StuckSyncOpsProblem.actionFailed => BgeInlineBanner(
                      key: StuckSyncOpsScreen.actionFailedKey,
                      tone: BgeBannerTone.error,
                      message: l10n.syncStuckActionFailed,
                    ),
                    // Warning, not error: nothing failed on this device, and
                    // the change is still there to retry or discard.
                    StuckSyncOpsProblem.refusedAgain => BgeInlineBanner(
                      key: StuckSyncOpsScreen.refusedAgainKey,
                      tone: BgeBannerTone.warning,
                      message: l10n.syncStuckRefusedAgain,
                    ),
                  },
                ),
              ),
            switch (state) {
              StuckSyncOpsLoading() => BgeStateSliver(
                child: BgeLoadingState(
                  key: StuckSyncOpsScreen.loadingKey,
                  label: l10n.syncStuckLoading,
                ),
              ),
              StuckSyncOpsError() => SliverToBoxAdapter(
                child: BgeInlineBanner(
                  key: StuckSyncOpsScreen.errorKey,
                  tone: BgeBannerTone.error,
                  message: l10n.syncStuckError,
                ),
              ),
              StuckSyncOpsReady(:final ops) when ops.isEmpty => BgeStateSliver(
                child: BgeEmptyState(
                  key: StuckSyncOpsScreen.emptyKey,
                  title: l10n.syncStuckEmpty,
                ),
              ),
              StuckSyncOpsReady() => SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(bottom: tokens.spaceSm),
                  child: Text(l10n.syncStuckIntro),
                ),
              ),
            },
            // Its own sliver, after the intro rather than holding it, so the
            // list's children are the rows alone and a screen reader counts
            // them against [semanticChildCount].
            if (state case StuckSyncOpsReady(:final ops, :final busy)
                when ops.isNotEmpty)
              SliverList.list(
                children: [
                  // Keyed here, on the list's own child, so a row keeps its
                  // controls and their focus when a row above it leaves.
                  for (final op in ops)
                    _StuckRow(
                      key: StuckSyncOpsScreen.rowKey(op.entryId),
                      op: op,
                      busy: busy.contains(op.entryId),
                    ),
                ],
              ),
          ],
        );
      },
    );
  }
}

class _StuckRow extends StatelessWidget {
  const _StuckRow({required this.op, required this.busy, super.key});

  final StuckSyncOp op;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final l10n = SyncLocalizations.of(context);
    final tokens = BgeTokens.of(context);
    final bloc = context.read<StuckSyncOpsBloc>();

    return Padding(
      padding: EdgeInsets.symmetric(vertical: tokens.spaceSm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // One node for the description, its detail and its status, read
          // together.
          MergeSemantics(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Change(op: op),
                const BgeGap.xs(),
                BgeSyncBadge(
                  state: BgeSyncState.stuck,
                  label: l10n.syncStuckStatus,
                ),
              ],
            ),
          ),
          // A Wrap, not a Row, so the two buttons stack rather than
          // overflow at large text on a narrow window.
          Wrap(
            spacing: tokens.spaceSm,
            children: [
              // A payload this build can't read would only be counted again,
              // never sent, so retrying it offers nothing.
              if (op.kind != StuckSyncOpKind.unreadable)
                TextButton(
                  key: StuckSyncOpsScreen.retryKey(op.entryId),
                  // Disabled, not removed, while it runs, and relabelled
                  // rather than a bare spinner, so focus stays put and the
                  // control still says what it is doing.
                  onPressed: busy
                      ? null
                      : () => bloc.add(StuckSyncOpsRetryRequested(op.entryId)),
                  child: Text(
                    busy ? l10n.syncStuckRetrying : l10n.syncStuckRetry,
                  ),
                ),
              TextButton(
                key: StuckSyncOpsScreen.discardKey(op.entryId),
                onPressed: busy
                    ? null
                    : () async {
                        if (await _confirmDiscard(context, op)) {
                          bloc.add(StuckSyncOpsDiscardRequested(op.entryId));
                        }
                      },
                child: Text(l10n.syncStuckDiscard),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Asks before [op] is discarded, naming it as its row does: two of one kind
  /// and game are told apart here too.
  static Future<bool> _confirmDiscard(
    BuildContext context,
    StuckSyncOp op,
  ) async {
    final l10n = SyncLocalizations.of(context);
    // An add or a removal of a game can take the changes to it queued since
    // ([GameCollectionRepository.discardQueuedOp]). An add or a removal of a
    // copy takes nothing else the user can see.
    final body = switch (op.kind) {
      StuckSyncOpKind.addToCollection || StuckSyncOpKind.removeFromCollection =>
        l10n.syncStuckDiscardBodyWithLater,
      StuckSyncOpKind.updateCollection ||
      StuckSyncOpKind.addCopy ||
      StuckSyncOpKind.removeCopy ||
      StuckSyncOpKind.createHousehold ||
      StuckSyncOpKind.createEvent ||
      StuckSyncOpKind.setCollectionSharing ||
      StuckSyncOpKind.excludeGame ||
      StuckSyncOpKind.restoreExcludedGame ||
      StuckSyncOpKind.unreadable => l10n.syncStuckDiscardBody,
    };
    final title = l10n.syncStuckDiscardTitle;
    final confirmed = await showBgeDialog<bool>(
      context,
      semanticLabel: title,
      builder: (dialogContext) => AlertDialog(
        semanticLabel: title,
        title: Text(title),
        // A detail can be long, and 2x text longer.
        scrollable: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            MergeSemantics(child: _Change(op: op)),
            const BgeGap.md(),
            Text(body),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.syncStuckDiscardCancel),
          ),
          TextButton(
            key: StuckSyncOpsScreen.discardConfirmKey,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(dialogContext).colorScheme.error,
            ),
            child: Text(l10n.syncStuckDiscardConfirm),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }
}

/// What a stuck op changes, in plain words, and under it what tells it from
/// others like it, where there is something to.
class _Change extends StatelessWidget {
  const _Change({required this.op});

  final StuckSyncOp op;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final detail = op.detail;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          _describe(SyncLocalizations.of(context), op),
          style: theme.textTheme.titleMedium,
        ),
        if (detail != null)
          Text(
            detail,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }

  static String _describe(SyncLocalizations l10n, StuckSyncOp op) {
    final subject = op.subject;
    return switch (op.kind) {
      StuckSyncOpKind.addToCollection =>
        subject == null
            ? l10n.syncStuckAddToCollectionUnnamed
            : l10n.syncStuckAddToCollection(subject),
      StuckSyncOpKind.updateCollection =>
        subject == null
            ? l10n.syncStuckUpdateCollectionUnnamed
            : l10n.syncStuckUpdateCollection(subject),
      StuckSyncOpKind.removeFromCollection =>
        subject == null
            ? l10n.syncStuckRemoveFromCollectionUnnamed
            : l10n.syncStuckRemoveFromCollection(subject),
      StuckSyncOpKind.addCopy =>
        subject == null
            ? l10n.syncStuckAddCopyUnnamed
            : l10n.syncStuckAddCopy(subject),
      StuckSyncOpKind.removeCopy =>
        subject == null
            ? l10n.syncStuckRemoveCopyUnnamed
            : l10n.syncStuckRemoveCopy(subject),
      // A household's name is required, so a create always carries one.
      StuckSyncOpKind.createHousehold => l10n.syncStuckCreateHousehold(
        subject ?? '',
      ),
      // So is an event's title.
      StuckSyncOpKind.createEvent => l10n.syncStuckCreateEvent(subject ?? ''),
      StuckSyncOpKind.setCollectionSharing => _describeSharing(l10n, op),
      StuckSyncOpKind.excludeGame when op.changesReason => _describeGame(
        op,
        named: l10n.syncStuckExclusionReason,
        unnamed: l10n.syncStuckExclusionReasonUnnamed,
        noHousehold: l10n.syncStuckExclusionReasonNoHousehold,
        unknown: l10n.syncStuckExclusionReasonUnknown,
      ),
      StuckSyncOpKind.excludeGame => _describeGame(
        op,
        named: l10n.syncStuckExcludeGame,
        unnamed: l10n.syncStuckExcludeGameUnnamed,
        noHousehold: l10n.syncStuckExcludeGameNoHousehold,
        unknown: l10n.syncStuckExcludeGameUnknown,
      ),
      StuckSyncOpKind.restoreExcludedGame => _describeGame(
        op,
        named: l10n.syncStuckRestoreExcludedGame,
        unnamed: l10n.syncStuckRestoreExcludedGameUnnamed,
        noHousehold: l10n.syncStuckRestoreExcludedGameNoHousehold,
        unknown: l10n.syncStuckRestoreExcludedGameUnknown,
      ),
      StuckSyncOpKind.unreadable => l10n.syncStuckUnreadable,
    };
  }

  /// A collection sharing change, by whether it turns sharing on (#493).
  static String _describeSharing(SyncLocalizations l10n, StuckSyncOp op) {
    final household = op.household;
    final on = op.collectionSharing ?? true;
    if (household == null) {
      return on
          ? l10n.syncStuckCollectionSharingOnUnnamed
          : l10n.syncStuckCollectionSharingOffUnnamed;
    }
    return on
        ? l10n.syncStuckCollectionSharingOn(household)
        : l10n.syncStuckCollectionSharingOff(household);
  }

  /// An op on an excluded game (#493): by its game and household, by
  /// whichever of the two is known here, or by neither. The title tells two
  /// stuck ops apart even where the household can't be read.
  static String _describeGame(
    StuckSyncOp op, {
    required String Function(String title, String household) named,
    required String Function(String household) unnamed,
    required String Function(String title) noHousehold,
    required String unknown,
  }) => switch ((op.subject, op.household)) {
    (final title?, final household?) => named(title, household),
    (null, final household?) => unnamed(household),
    (final title?, null) => noHousehold(title),
    (null, null) => unknown,
  };
}
