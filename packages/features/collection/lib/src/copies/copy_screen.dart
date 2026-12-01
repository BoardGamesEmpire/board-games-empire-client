import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/condition_label.dart';
import 'package:game_collection/src/copies/copy_bloc.dart';
import 'package:game_collection/src/copies/copy_event.dart';
import 'package:game_collection/src/copies/copy_state.dart';
import 'package:game_collection/src/copies/edition_label.dart';
import 'package:game_collection/src/entry/held_button.dart';
import 'package:game_collection/src/sync_label.dart';
import 'package:game_collection/src/values/money_format.dart';
import 'package:game_collection/src/values/partial_date_format.dart';
import 'package:hydration/hydration.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// One copy of a game in the collection (#1134): all that is recorded about
/// it, and Edit and Remove.
///
/// ## Every field says something
///
/// Each field is its name over its value, and one with nothing recorded has a
/// value that says so ("No price", "Unknown date"). Only a physical entry's
/// copy has a condition. A date is shown as exactly as it is known. The note is
/// plain text that can be selected, as it was written: its Markdown isn't
/// drawn.
///
/// ## Edit and Remove
///
/// They follow the fields rather than sit in the app bar, where there is no
/// room to say why Edit is unavailable. A removal is queued, so it works
/// offline. An edit goes straight to the server, so Edit needs a connection,
/// and a copy the server already has: until it has synced Edit is disabled, and
/// says why under it and as its hint. It keeps the user's place through both
/// (`BgeOnlineOnly`).
///
/// ## A copy that goes
///
/// A copy that isn't there, whether it goes while the page is open or never
/// was, shows the gone state, with a way back to the entry. The page doesn't
/// leave on its own: it says why the copy went. The ids it follows are
/// [CopyBloc]'s.
class CopyScreen extends StatefulWidget {
  const CopyScreen({
    required this.repository,
    required this.sender,
    required this.session,
    required this.entryId,
    required this.copyId,
    this.hydration,
    super.key,
  });

  /// Key on Edit.
  static const Key editKey = Key('copy.edit');

  /// Key on Remove.
  static const Key removeKey = Key('copy.remove');

  /// Key on the gone state.
  static const Key goneKey = Key('copy.gone');

  /// Key on the gone state's way back to the entry.
  static const Key backKey = Key('copy.back');

  /// Key on the couldn't-load state.
  static const Key errorKey = Key('copy.error');

  /// Key on the couldn't-load state's retry.
  static const Key retryKey = Key('copy.retry');

  /// Key on the spinner shown until the copy is read.
  static const Key loadingKey = Key('copy.loading');

  /// The user-session collection repository.
  ///
  /// It and [sender] must be the active session's: the caller resolves them
  /// per route build. One held across a session change is disposed, and
  /// throws.
  final GameCollectionRepository repository;

  /// Sends what the page queues at once, as every write that queues does.
  final SyncOperationSender sender;

  /// The user session this page was opened in, from the same container as
  /// [repository] and [sender]. An outcome that settles after the page is gone
  /// is said only while it is live (#694).
  final SessionLease session;

  /// The entry the copy is of.
  final String entryId;

  /// The copy shown.
  ///
  /// The caller keys the screen by it. The bloc watches the copy it was made
  /// for, and go_router keeps the page as one copy's location replaces
  /// another's.
  final String copyId;

  /// The collection hydrate's status, or null where the composition runs
  /// none. Read once, when the screen is first built.
  final Stream<Hydration>? hydration;

  @override
  State<CopyScreen> createState() => _CopyScreenState();
}

class _CopyScreenState extends State<CopyScreen> {
  late final CopyBloc _bloc;

  /// Round Edit and Remove: whether either has the focus as they go.
  final FocusNode _actionsFocus = FocusNode(
    debugLabel: 'Copy actions',
    canRequestFocus: false,
    skipTraversal: true,
  );

  final FocusNode _backFocus = FocusNode(debugLabel: 'Back to copies');

  @override
  void initState() {
    super.initState();
    _bloc = CopyBloc(
      repository: widget.repository,
      entryId: widget.entryId,
      copyId: widget.copyId,
      hydration: widget.hydration,
    );
  }

  @override
  void dispose() {
    unawaited(_bloc.close());
    _actionsFocus.dispose();
    _backFocus.dispose();
    super.dispose();
  }

  void _edit() {}

  void _remove() {}

  /// Back to the entry, which is under this page however it was opened. It may
  /// have moved to another id, so it is not named.
  void _back() => Navigator.of(context).maybePop();

  /// Edit and Remove go with the copy, and one that has the focus hands it to
  /// the way back.
  void _onGone(BuildContext context, CopyState state) {
    if (!_actionsFocus.hasFocus) return;
    handFocusOnAfterFrame(context, to: () => _backFocus);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);

    return BlocProvider<CopyBloc>.value(
      value: _bloc,
      child: BlocConsumer<CopyBloc, CopyState>(
        listenWhen: (previous, current) =>
            previous.view != current.view && current.view == CopyView.gone,
        listener: _onGone,
        builder: (context, state) => BgePage(
          title: Text(l10n.collectionCopyTitle),
          // A message is centred; the copy starts at the top.
          centerVertically: state.view != CopyView.ready,
          child: switch (state.view) {
            CopyView.loading => Center(
              child: BgeLoadingState(
                key: CopyScreen.loadingKey,
                label: l10n.collectionCopyLoading,
              ),
            ),
            CopyView.gone => _Gone(
              title: state.item?.title,
              backFocus: _backFocus,
              onBack: _back,
            ),
            CopyView.error => BgeErrorState(
              key: CopyScreen.errorKey,
              retryKey: CopyScreen.retryKey,
              icon: Icons.error_outline,
              title: l10n.collectionCopyError,
              body: l10n.collectionCopyErrorBody,
              retryLabel: l10n.collectionCopyRetry,
              onRetry: () => _bloc.add(const CopyRetried()),
            ),
            // A ready view always has both.
            CopyView.ready => _Copy(
              copy: state.copy!,
              item: state.item!,
              actionsFocus: _actionsFocus,
              onEdit: _edit,
              onRemove: _remove,
            ),
          },
        ),
      ),
    );
  }
}

/// There is no such copy, or no longer. Names the game, when it is known,
/// above why.
class _Gone extends StatelessWidget {
  const _Gone({
    required this.title,
    required this.backFocus,
    required this.onBack,
  });

  final String? title;
  final FocusNode backFocus;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final title = this.title;

    return Column(
      key: CopyScreen.goneKey,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (title != null) ...[
          Semantics(
            header: true,
            child: Text(
              title,
              style: theme.textTheme.headlineSmall,
              textAlign: TextAlign.center,
            ),
          ),
          const BgeGap.md(),
        ],
        // One announcement, heard as it appears.
        BgeEmptyState(
          title: l10n.collectionCopyGoneTitle,
          body: l10n.collectionCopyGoneBody,
          action: OutlinedButton(
            key: CopyScreen.backKey,
            focusNode: backFocus,
            onPressed: onBack,
            child: Text(
              l10n.collectionCopyGoneBack,
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ],
    );
  }
}

/// The copy: the game it is of, its fields, and Edit and Remove.
class _Copy extends StatelessWidget {
  const _Copy({
    required this.copy,
    required this.item,
    required this.actionsFocus,
    required this.onEdit,
    required this.onRemove,
  });

  final CollectionCopy copy;
  final GameCollectionListItem item;
  final FocusNode actionsFocus;
  final VoidCallback onEdit;
  final VoidCallback onRemove;

  /// [text] as written, or null where it is blank.
  static String? _written(String? text) =>
      text == null || text.trim().isEmpty ? null : text;

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final locale = l10n.localeName;
    final condition = copy.condition;
    final acquiredOn = copy.acquiredOn;
    final pricePaid = copy.pricePaid;
    final currentValue = copy.currentValue;

    return Column(
      // The whole measure, or the page would centre a copy of short values.
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(item.title, style: theme.textTheme.headlineSmall),
        ),
        Text(
          item.platformName,
          semanticsLabel: l10n.collectionEntryPlatformSpoken(item.platformName),
          style: theme.textTheme.bodyLarge?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        _SyncLine(copy: copy),
        const BgeGap.lg(),
        _Field(
          label: l10n.collectionCopyEditionLabel,
          value: editionLabel(l10n, copy.release),
          unset: l10n.collectionCopyEditionNone,
        ),
        // The server takes one for a physical copy only.
        if (item.entry.medium == GameMedium.physical)
          _Field(
            label: l10n.collectionCopyConditionLabel,
            value: condition == null ? null : conditionLabel(l10n, condition),
            unset: l10n.collectionCopyConditionNone,
          ),
        _Field(
          label: l10n.collectionCopyAcquiredLabel,
          value: acquiredOn == null
              ? null
              : formatPartialDate(acquiredOn, locale),
          spoken: acquiredOn == null
              ? null
              : spokenPartialDate(acquiredOn, locale),
          unset: l10n.collectionCopyAcquiredNone,
        ),
        _Field(
          label: l10n.collectionCopyFromLabel,
          value: _written(copy.acquiredFrom),
          unset: l10n.collectionCopyFromNone,
        ),
        _Field(
          label: l10n.collectionCopyPricePaidLabel,
          value: pricePaid == null ? null : formatMoney(pricePaid, locale),
          unset: l10n.collectionCopyPricePaidNone,
        ),
        _Field(
          label: l10n.collectionCopyCurrentValueLabel,
          value: currentValue == null
              ? null
              : formatMoney(currentValue, locale),
          unset: l10n.collectionCopyCurrentValueNone,
        ),
        _Note(note: _written(copy.note)),
        const BgeGap.lg(),
        Focus(
          focusNode: actionsFocus,
          includeSemantics: false,
          child: _Actions(
            unsynced: copy.isLocalOnly,
            onEdit: onEdit,
            onRemove: onRemove,
          ),
        ),
      ],
    );
  }
}

/// Where the copy stands on its way to the server, or nothing once it has it.
class _SyncLine extends StatelessWidget {
  const _SyncLine({required this.copy});

  final CollectionCopy copy;

  @override
  Widget build(BuildContext context) {
    if (!copy.isLocalOnly) return const SizedBox.shrink();
    // Under the copy's own id, which a stuck add names, as on its row: the
    // entry's is there while any change to it is stuck.
    final state = BgeSyncStatusScope.stateOf(
      context,
      recordId: copy.id,
      unsynced: true,
    );
    if (state == null) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(top: BgeTokens.of(context).spaceXs),
      child: BgeSyncBadge(
        state: state,
        label: syncLabel(GameCollectionLocalizations.of(context), state),
      ),
    );
  }
}

/// A field's name, over its value.
class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      text,
      style: theme.textTheme.labelLarge?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}

/// One of the copy's fields: its name over its value, read together.
class _Field extends StatelessWidget {
  const _Field({
    required this.label,
    required this.value,
    required this.unset,
    this.spoken,
  });

  final String label;

  /// Null where nothing is recorded.
  final String? value;

  /// Shown in place of no [value].
  final String unset;

  /// What a screen reader says in place of [value], when they differ.
  final String? spoken;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(vertical: BgeTokens.of(context).spaceSm),
    child: MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _FieldLabel(label),
          Text(
            value ?? unset,
            semanticsLabel: spoken,
            style: _valueStyle(context, set: value != null),
          ),
        ],
      ),
    ),
  );
}

TextStyle? _valueStyle(BuildContext context, {required bool set}) {
  final theme = Theme.of(context);
  final style = theme.textTheme.bodyLarge;
  return set
      ? style
      : style?.copyWith(color: theme.colorScheme.onSurfaceVariant);
}

/// The copy's note, as it was written, where it can be selected.
class _Note extends StatelessWidget {
  const _Note({required this.note});

  final String? note;

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final note = this.note;
    if (note == null) {
      return _Field(
        label: l10n.collectionCopyNoteLabel,
        value: null,
        unset: l10n.collectionCopyNoteNone,
      );
    }
    final tokens = BgeTokens.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: tokens.spaceSm),
      // Not merged with its label: the note is a control of its own, selected
      // by a long press.
      child: Column(
        // As wide as the page, so a short note is a tap target wide.
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The note's own node is named by it.
          ExcludeSemantics(child: _FieldLabel(l10n.collectionCopyNoteLabel)),
          // At least a tap target tall, for a note of one line.
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: tokens.minTapTarget),
            child: Semantics(
              label: l10n.collectionCopyNoteLabel,
              child: SelectableText(
                note,
                style: _valueStyle(context, set: true),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Edit, with why it is unavailable under it, and Remove.
class _Actions extends StatelessWidget {
  const _Actions({
    required this.unsynced,
    required this.onEdit,
    required this.onRemove,
  });

  /// Whether the server has yet to get the copy, so it can't be edited there.
  final bool unsynced;

  final VoidCallback onEdit;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final offline = BgeConnectivityScope.offlineOf(context);
    final reason = l10n.collectionCopyEditUnsynced;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // A column of its own, so a reason that comes and goes moves neither
        // button to another place in the tree.
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            BgeOnlineOnly(
              enabled: !unsynced,
              child: Semantics(
                hint: unsynced ? reason : null,
                child: OutlinedButton(
                  key: CopyScreen.editKey,
                  onPressed: offline || unsynced ? null : onEdit,
                  child: Text(l10n.collectionCopyEdit),
                ),
              ),
            ),
            if (unsynced)
              // The button says it, as its hint.
              ExcludeSemantics(
                child: Text(
                  reason,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
        const BgeGap.sm(),
        HeldButton(
          buttonKey: CopyScreen.removeKey,
          label: l10n.collectionCopyRemove,
          outlined: true,
          onPressed: onRemove,
        ),
      ],
    );
  }
}
