import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/condition_label.dart';
import 'package:game_collection/src/copies/copy_bloc.dart';
import 'package:game_collection/src/copies/copy_event.dart';
import 'package:game_collection/src/copies/copy_form_sheet.dart';
import 'package:game_collection/src/copies/copy_state.dart';
import 'package:game_collection/src/copies/edition_label.dart';
import 'package:game_collection/src/entry/held_button.dart';
import 'package:game_collection/src/entry/remove_from_collection_dialog.dart';
import 'package:game_collection/src/sync/collection_sync.dart';
import 'package:game_collection/src/sync_label.dart';
import 'package:game_collection/src/values/money_format.dart';
import 'package:game_collection/src/values/partial_date_format.dart';
import 'package:hydration/hydration.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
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
/// offline, and on a copy that hasn't synced. An edit goes straight to the
/// server, so Edit needs a connection, and a copy the server already has: until
/// it has synced Edit is disabled, and says why under it and as its hint. One
/// whose add is stuck never will by itself, so it points to the changes that
/// couldn't sync. Edit keeps the user's place through both (`BgeOnlineOnly`),
/// and through a removal.
///
/// Remove asks first, why and when too ([showRemoveFromCollectionDialog]).
///
/// While an edit is on its way, its sheet dismissed, both stay in place but do
/// nothing, and Edit says "Saving…". While a removal is, Remove says
/// "Removing…" and keeps the focus, and Edit is unavailable.
///
/// ## What it says
///
/// Every outcome is said in a SnackBar on the messenger above the route, and
/// none once [session] has ended (#694).
///
/// - An edit that lands is said here; one that changed nothing says nothing. A
///   failed edit is the open sheet's to show. One that fails after its sheet
///   was dismissed, or after the page was left, is said here, so it is never
///   silent.
/// - A removal that lands while this is the top page closes it, and the entry's
///   page with it where the game has left the collection ([closeWithEntry]). It
///   is said over the page beneath. One that lands while another page covers
///   this one is said over that, and this one shows the copy gone, with nothing
///   held. A failed removal is said, and the page stays.
///
/// The page holds its bloc until an edit or a removal under way has settled, as
/// the entry's does. What settles once the user has left closes nothing.
///
/// ## A copy that goes
///
/// A copy that isn't there, whether it goes while the page is open or never
/// was, shows the gone state, with a way back to the entry. The page doesn't
/// leave on its own: it says why the copy went. Its own removal is the one
/// exception, above. The ids it follows are [CopyBloc]'s.
///
/// An edit of a copy the server no longer has closes its sheet onto that state,
/// which says it once, with the focus on the way back. So does the remove
/// dialog as it closes, over a copy that went meanwhile: there is nothing left
/// to remove, whatever its user answered.
class CopyScreen extends StatefulWidget {
  const CopyScreen({
    required this.repository,
    required this.remote,
    required this.sender,
    required this.session,
    required this.entryId,
    required this.copyId,
    required this.closeWithEntry,
    this.hydration,
    this.confirmSession,
    this.refresh,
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
  /// It, [remote] and [sender] must be the active session's: the caller
  /// resolves them per route build. One held across a session change is
  /// disposed, and throws.
  final GameCollectionRepository repository;

  /// The server's collection client, which an edit goes to.
  final GameCollectionRemoteDataSource remote;

  /// Sends a removal at once, as every write that queues one does.
  final SyncOperationSender sender;

  /// The user session this page was opened in, from the same container as
  /// [repository], [remote] and [sender]. The outcome of an edit or a removal
  /// is said only while it is live, whether the page is there still or gone
  /// (#694).
  final SessionLease session;

  /// The entry the copy is of.
  final String entryId;

  /// The copy shown.
  ///
  /// The caller keys the screen by it. The bloc watches the copy it was made
  /// for, and go_router keeps the page as one copy's location replaces
  /// another's.
  final String copyId;

  /// Closes this page, the one on top, and its entry's under it, once the
  /// game's last copy was removed from here and the game has left the
  /// collection with it. Called with this page's context.
  final void Function(BuildContext context) closeWithEntry;

  /// The collection hydrate's status, or null where the composition runs
  /// none. Read once, when the screen is first built.
  final Stream<Hydration>? hydration;

  /// Whether the session is still the user's (#432), asked before an edit goes
  /// out. Null, as on native, is always yes.
  final Future<bool> Function()? confirmSession;

  /// Reads the collection again after an edit, in a pass that starts after the
  /// call, or null where the composition runs none.
  final Future<void> Function()? refresh;

  @override
  State<CopyScreen> createState() => _CopyScreenState();
}

class _CopyScreenState extends State<CopyScreen> {
  /// Held here rather than by a `BlocProvider`, which would close it with the
  /// route: an edit still under way then would never say how it ended. See
  /// [dispose].
  late final CopyBloc _bloc;

  /// The lease [widget] had when the bloc was made, beside the repository it
  /// came from: [dispose] can't trust a later build's.
  late final SessionLease _session;

  /// The messenger above the route, which says a bar only while [_session] is
  /// live, and this page's strings, captured while the page is mounted: an
  /// outcome that settles after it is gone is said with them.
  late final SessionMessenger _messenger = SessionMessenger(
    sessionIsLive: () => _session.isLive,
  );
  late GameCollectionLocalizations _l10n;

  /// Whether the edit sheet is open, or about to be: from Edit's press until
  /// the sheet starts to close. A save that fails meanwhile is the sheet's to
  /// show.
  bool _editing = false;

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
    _session = widget.session;
    _bloc = CopyBloc(
      repository: widget.repository,
      remote: widget.remote,
      sender: widget.sender,
      entryId: widget.entryId,
      copyId: widget.copyId,
      hydration: widget.hydration,
      confirmSession: widget.confirmSession,
      refresh: widget.refresh,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger.attach(context);
    _l10n = GameCollectionLocalizations.of(context);
  }

  @override
  void dispose() {
    // Left with an edit or a removal under way: it settles, is said while the
    // session lives, and the bloc closes then.
    unawaited(
      closeWhenSettled<CopyState>(
        current: _bloc.state,
        states: _bloc.stream,
        underWay: (state) =>
            state.action == CopyAction.saving ||
            state.action == CopyAction.removing,
        outcomeOf: _outcomeOf,
        say: _messenger.say,
        close: _bloc.close,
      ),
    );
    _actionsFocus.dispose();
    _backFocus.dispose();
    super.dispose();
  }

  String? _outcomeOf(CopyState state) {
    final l10n = _l10n;
    // Read only for a removal's outcome, which needs an item to begin.
    String title() => state.item!.title;

    return switch (state.action) {
      CopyAction.saved => state.changed ? l10n.collectionEntrySaved : null,
      CopyAction.saveFailed => l10n.editCollectionFailedTitle,
      CopyAction.removed => switch (state.sync) {
        CollectionSync.refused => l10n.collectionEntryRefused,
        CollectionSync.queued =>
          state.leftCollection
              ? l10n.collectionEntryRemovedQueued(title())
              : l10n.collectionCopyRemovedQueued(title()),
        // Null where it was removed already, which is what was asked.
        CollectionSync.synced || null =>
          state.leftCollection
              ? l10n.collectionEntryRemoved(title())
              : l10n.collectionCopyRemoved(title()),
      },
      CopyAction.removeFailed => l10n.collectionCopyRemoveFailed(title()),
      CopyAction.idle || CopyAction.saving || CopyAction.removing => null,
    };
  }

  Future<void> _edit() async {
    // A second press before the sheet is up, while its currency is read.
    if (_editing) return;
    _editing = true;
    try {
      await showEditCopySheet(
        context,
        bloc: _bloc,
        repository: widget.repository,
      );
    } finally {
      _editing = false;
    }
    if (mounted) _onPopUpClosed();
  }

  Future<void> _remove() async {
    if (_bloc.state.view != CopyView.ready) return;
    final choice = await showRemoveFromCollectionDialog<CopyState>(
      context,
      bloc: _bloc,
      // The bloc keeps its copy and its entry once it has them.
      subjectOf: (state) => RemovalSubject.copy(
        title: state.item!.title,
        acquiredOn: state.copy!.acquiredOn,
        isOnly: state.item!.entry.quantity <= 1,
      ),
      today: widget.repository.today(),
      latestToday: widget.repository.latestToday,
    );
    if (!mounted) return;
    _onPopUpClosed();
    if (choice == null) return;
    _bloc.add(
      CopyRemoveConfirmed(
        // An untouched today goes as none, as the entry page sends it.
        removedOn: choice.removedOnAssumed ? null : choice.removedOn,
        reason: choice.reason,
      ),
    );
  }

  /// Hands the focus on from a pop-up of this page's own that has closed, where
  /// the copy went under it. The button that opened it went too, so there is
  /// nothing for focus to go back to. It goes to what the page focused before,
  /// if anything, which is no choice of the user's.
  void _onPopUpClosed() {
    if (_bloc.state.view != CopyView.gone) return;
    handFocusOnAfterFrame(
      context,
      to: () => _backFocus,
      untouched: FocusScope.of(context, createDependency: false).focusedChild,
    );
  }

  void _onAction(BuildContext context, CopyState state) {
    // Popped or removed, and mounted only for its exit: the user has left, so
    // what settles now is said as it would be once the page had gone (#464).
    if (ModalRoute.isActiveOf(context) == false) {
      _messenger.say(_outcomeOf(state));
      return;
    }
    switch (state.action) {
      case CopyAction.idle || CopyAction.saving || CopyAction.removing:
        return;
      case CopyAction.saveFailed when _editing:
        // The open sheet shows it.
        return;
      case CopyAction.saveFailed when state.failure == CopyEditFailure.gone:
        // The gone state says it.
        return;
      case CopyAction.removed:
        // Only from the top. A pop takes whichever route is on top, so a
        // covered page would pop another.
        if (ModalRoute.isCurrentOf(context) ?? true) {
          if (state.leftCollection) {
            widget.closeWithEntry(context);
          } else {
            Navigator.of(context).pop();
          }
          _messenger.say(_outcomeOf(state));
          return;
        }
        _messenger.say(_outcomeOf(state));
        // Covered: it stays, so nothing may stay held. The bloc shows the copy
        // gone once it is.
        _bloc.add(const CopyActionCleared());
      case CopyAction.saved || CopyAction.saveFailed || CopyAction.removeFailed:
        _messenger.say(_outcomeOf(state));
        // Each outcome is said once. Cleared, the next one is a change the
        // listener sees, even when it equals this one.
        _bloc.add(const CopyActionCleared());
    }
  }

  /// Back to the entry, which is under this page however it was opened. It may
  /// have moved to another id, so it is not named.
  void _back() => Navigator.of(context).maybePop();

  /// Edit and Remove go with the copy, and one that has the focus hands it to
  /// the way back. They come back with it, as where its removal is discarded,
  /// and the way back hands it to the first of them that can take it.
  void _onViewChanged(BuildContext context, CopyState state) {
    switch (state.view) {
      case CopyView.gone when _actionsFocus.hasFocus:
        handFocusOnAfterFrame(context, to: () => _backFocus);
      case CopyView.ready when _backFocus.hasFocus:
        handFocusOnAfterFrame(
          context,
          to: () => _actionsFocus.traversalDescendants.firstOrNull,
        );
      case CopyView.gone ||
          CopyView.ready ||
          CopyView.loading ||
          CopyView.error:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);

    return BlocProvider<CopyBloc>.value(
      value: _bloc,
      child: MultiBlocListener(
        listeners: [
          BlocListener<CopyBloc, CopyState>(
            listenWhen: (previous, current) => previous.view != current.view,
            listener: _onViewChanged,
          ),
          BlocListener<CopyBloc, CopyState>(
            listenWhen: (previous, current) =>
                previous.action != current.action,
            listener: _onAction,
          ),
        ],
        child: BlocBuilder<CopyBloc, CopyState>(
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
                action: state.action,
                actionsFocus: _actionsFocus,
                onEdit: () => unawaited(_edit()),
                onRemove: () => unawaited(_remove()),
              ),
            },
          ),
        ),
      ),
    );
  }
}

/// There is no such copy, or no longer. Names the game, when it is known,
/// above why.
///
/// It is one announcement, heard as it appears. A pop-up over the page hides it
/// from a screen reader, which hears it as news again as the pop-up closes. So
/// once it has been heard it says nothing by itself, and one the pop-up hid
/// from the start is heard then.
class _Gone extends StatefulWidget {
  const _Gone({
    required this.title,
    required this.backFocus,
    required this.onBack,
  });

  final String? title;
  final FocusNode backFocus;
  final VoidCallback onBack;

  @override
  State<_Gone> createState() => _GoneState();
}

class _GoneState extends State<_Gone> {
  /// Whether it has been there to be heard.
  bool _heard = false;

  bool _announce = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Its own route, and the one holding the shell's navigator, which a pop-up
    // on the root one covers.
    final uncovered =
        (ModalRoute.isCurrentOf(context) ?? true) &&
        (BgeOuterRoute.maybeOf(context)?.current ?? true);
    if (uncovered) {
      _heard = true;
    } else if (_heard) {
      _announce = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final title = widget.title;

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
        BgeEmptyState(
          title: l10n.collectionCopyGoneTitle,
          body: l10n.collectionCopyGoneBody,
          announce: _announce,
          action: OutlinedButton(
            key: CopyScreen.backKey,
            focusNode: widget.backFocus,
            onPressed: widget.onBack,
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
    required this.action,
    required this.actionsFocus,
    required this.onEdit,
    required this.onRemove,
  });

  final CollectionCopy copy;
  final GameCollectionListItem item;

  /// What its edit or its removal is doing.
  final CopyAction action;

  final FocusNode actionsFocus;
  final VoidCallback onEdit;
  final VoidCallback onRemove;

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
          value: CopyDraft.writtenOrNone(copy.acquiredFrom),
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
        _Note(note: CopyDraft.writtenOrNone(copy.note)),
        const BgeGap.lg(),
        Focus(
          focusNode: actionsFocus,
          includeSemantics: false,
          child: _Actions(
            sync: _syncStateOf(context, copy),
            saving: action == CopyAction.saving,
            removing:
                action == CopyAction.removing || action == CopyAction.removed,
            onEdit: onEdit,
            onRemove: onRemove,
          ),
        ),
      ],
    );
  }
}

/// Where [copy] stands on its way to the server, or null once it has it.
///
/// Looked up under the copy's own id, which a stuck add names, as on its row:
/// the entry's is there while any change to it is stuck.
BgeSyncState? _syncStateOf(BuildContext context, CollectionCopy copy) =>
    copy.isLocalOnly
    ? BgeSyncStatusScope.stateOf(context, recordId: copy.id, unsynced: true)
    : null;

/// Where the copy stands on its way to the server, or nothing once it has it.
class _SyncLine extends StatelessWidget {
  const _SyncLine({required this.copy});

  final CollectionCopy copy;

  @override
  Widget build(BuildContext context) {
    final state = _syncStateOf(context, copy);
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
    required this.sync,
    required this.saving,
    required this.removing,
    required this.onEdit,
    required this.onRemove,
  });

  /// Where the copy stands on its way to the server, or null once it has it. It
  /// can't be edited there until then.
  final BgeSyncState? sync;

  /// Whether an edit is on its way, when neither does anything.
  final bool saving;

  /// Whether a removal is, or has landed with the page about to close, when
  /// neither does either.
  final bool removing;

  final VoidCallback onEdit;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final offline = BgeConnectivityScope.offlineOf(context);
    final unsynced = sync != null;
    final reason = switch (sync) {
      BgeSyncState.waiting => l10n.collectionCopyEditUnsynced,
      // It won't sync on its own.
      BgeSyncState.stuck => l10n.collectionCopyEditStuck,
      null => null,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // A column of its own, so a reason that comes and goes moves neither
        // button to another place in the tree.
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            BgeOnlineOnly(
              enabled: !unsynced && !removing,
              child: Semantics(
                hint: reason,
                child: _edit(
                  context,
                  // Disabled by the connection, the copy or its removal, and
                  // inert by its own press.
                  onPressed: offline || unsynced || removing ? null : onEdit,
                ),
              ),
            ),
            if (reason != null)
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
          progressLabel: removing ? l10n.collectionEntryRemoving : null,
          outlined: true,
          onPressed: saving || removing ? null : onRemove,
        ),
      ],
    );
  }

  Widget _edit(BuildContext context, {required VoidCallback? onPressed}) {
    final l10n = GameCollectionLocalizations.of(context);
    final label = saving
        ? l10n.editCollectionInProgress
        : l10n.collectionCopyEdit;
    return BgeInertButton(
      inert: saving,
      label: label,
      onPressed: onPressed,
      builder: (context, focusNode, onPressed) => OutlinedButton(
        key: CopyScreen.editKey,
        focusNode: focusNode,
        style: saving
            ? HeldButton.heldStyle(context, outlined: true, muted: false)
            : null,
        onPressed: onPressed,
        child: Text(label),
      ),
    );
  }
}
