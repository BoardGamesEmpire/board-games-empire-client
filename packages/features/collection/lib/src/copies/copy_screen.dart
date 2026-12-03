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
import 'package:game_collection/src/history/copy_corrections.dart';
import 'package:game_collection/src/history/copy_history_cubit.dart';
import 'package:game_collection/src/history/copy_history_section.dart';
import 'package:game_collection/src/history/history_outcome_banner.dart';
import 'package:game_collection/src/history/history_write_button.dart';
import 'package:game_collection/src/history/past_copy.dart';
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
///
/// ## Its history (#1134)
///
/// Where [corrections] is given, the copy takes "I never had this copy", which
/// asks first and then takes it back, and in its place, for one taken back,
/// its undo; and under the copy, "Earlier versions", read as the page opens
/// and again after an edit or a restore made here, each of which keeps one,
/// with a restore each ([CopyHistorySection]). Each is a direct write, sent at
/// once: offline it is unavailable and says why, as its hint and once under
/// the copy's actions (Edit's own note, where Edit is there); while its own
/// request runs it does nothing and says so, keeping the focus, and while any
/// other change to the copy runs it is unavailable. A copy that hasn't synced
/// takes none, and says why. How each went is said in a banner at the page's
/// foot, with a Dismiss that hands the focus back to what it answered. A
/// restore the server refuses for a value its version holds that a copy can no
/// longer hold says which, read as the copy form reads an edit's refusal.
///
/// A copy this device's store doesn't hold, removed or taken back, is shown as
/// the server has it: the one "Past copies" read, which [past] carries, or the
/// one a correction's answer gave. So a copy taken back, or removed by a
/// restore, keeps the page on it, and one brought back is the store's again,
/// with Edit and Remove; the correction keeps its place and its focus through
/// both. It says what became of it, in words, under the game, and takes only
/// the correction and the restores. A taken-back one takes only the undo.
///
/// What became of a copy is news only where the page found the copy by asking
/// the server: it is said once, while it first shows uncovered, and not again
/// as it scrolls back into view or a pop-up over it closes. A correction's
/// answer that takes its place is said by its outcome instead.
///
/// A page with no such copy, opened by its location (a reload, a link, back or
/// forward to a past copy's page), whose store doesn't hold the copy, asks the
/// server for the entry's copies once, and the entry too where the store
/// doesn't hold that either, and shows the copy from them, loading meanwhile.
/// Only where the server has none, still owns it (a removal of it waiting
/// here, or a store behind the server), or can't be asked (offline, or a game
/// not yet synced, which asks nothing), is it the gone state, as before. A
/// read that fails says so, with Try again, and is asked again as the
/// connection comes back. An owned copy the server answered with, as an undo
/// does, is dropped once the store holds the copy, and a removed or taken-back
/// one once the store holds it again after letting go of it, as when it is
/// brought back on another device. So one the store lets go of later, as
/// after an edit here and a removal elsewhere, is asked for afresh rather than
/// shown as it stood. With
/// [corrections], a copy removed or taken back on another device while its
/// page is open shows the server's copy the same way (#1134), and not only
/// after a reload or a link: what became of it is said once, as the gone state
/// would be, and an edit sheet, the remove dialog or the take-back's dialog
/// that closes over it hands the focus to the correction, or, where the server
/// has no such copy, to the way back, once the server has answered.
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
    this.corrections,
    this.past,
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

  /// Key on "I never had this copy", and on its undo, which takes its place.
  static const Key correctionKey = Key('copy.take_back');

  /// Key on the take-back's confirm, and on its cancel.
  static const Key takeBackConfirmKey = Key('copy.take_back.confirm');
  static const Key takeBackCancelKey = Key('copy.take_back.cancel');

  /// Key on what became of a copy the page shows from the server: removed,
  /// when and why, or taken back.
  static const Key statusKey = Key('copy.status');

  /// Key on the message at the page's foot that says how a correction went,
  /// and on its Dismiss.
  static const Key outcomeKey = Key('copy.outcome');
  static const Key outcomeDismissKey = Key('copy.outcome.dismiss');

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

  /// The copy's history on the server and its corrections (#1134): taking it
  /// back, undoing that, and its earlier versions with their restore. Null
  /// where the composition has none to give, and the page offers none.
  final CopyCorrections? corrections;

  /// The copy as "Past copies" read it, where the page was opened from there
  /// (#1134): one this device's store doesn't hold, removed or taken back. The
  /// page shows it, as long as the store doesn't hold the copy. Read once, when
  /// the screen is first built.
  final PastCopy? past;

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

  /// The copy's history and its corrections, or null where there are none to
  /// offer ([CopyScreen.corrections]). Closed with the page: a late answer
  /// changes nothing here.
  CopyHistoryCubit? _history;

  /// Round "I never had this copy" and its undo, which keep their own node.
  final FocusNode _correctionFocus = FocusNode(
    debugLabel: 'Copy correction',
    canRequestFocus: false,
    skipTraversal: true,
  );

  /// Round each earlier version's restore, by version id, while it is built.
  final Map<String, FocusNode> _restoreFocus = {};

  /// The version last restored from here, where its outcome hands focus back.
  String? _restored;

  /// Whether the page was offline when last built, so a return online reads
  /// what couldn't be read.
  bool? _offline;

  /// Whether an edit landed while the page was offline, so the earlier
  /// versions are read again once it is back online, whatever was read.
  bool _versionsChanged = false;

  /// Whether the focus goes on once the look-up under way is answered: the
  /// copy's actions had it, or a pop-up of the page's own closed over the copy
  /// going, and what takes it isn't known until then.
  bool _handOnWhenAnswered = false;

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
    final corrections = widget.corrections;
    if (corrections != null) {
      _history = CopyHistoryCubit(
        corrections: corrections,
        seed: widget.past?.copy,
      );
      // A copy opened from "Past copies" is shown from the first frame.
      WidgetsBinding.instance.addPostFrameCallback((_) => _readVersions());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger.attach(context);
    _l10n = GameCollectionLocalizations.of(context);
    final offline = BgeConnectivityScope.offlineOf(context);
    final cameOnline = (_offline ?? false) && !offline;
    _offline = offline;
    if (cameOnline) {
      _lookUp();
      _readVersions(again: true);
    }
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
    // A correction or a read still out changes nothing once this is closed;
    // the entry is still read again with its answer.
    _history?.close().ignore();
    _actionsFocus.dispose();
    _backFocus.dispose();
    _correctionFocus.dispose();
    super.dispose();
  }

  /// The copy the page shows, and what it shows with it, or null where it
  /// shows none: the store's copy while it holds it, else the server's, from
  /// "Past copies" or a correction's answer, so a copy that leaves the store,
  /// taken back or removed by a restore, keeps the page on it.
  ///
  /// The server's copy is shown over the store's too where the server no
  /// longer has it owned: the store is behind, as where the entry's read after
  /// a take-back failed, and lets go of it once it catches up. The cubit drops
  /// such a copy where the store holds it again, as after an undo elsewhere.
  _Shown? _shownOf(CopyState state, CopyHistoryState? history) {
    final server = history?.server;
    final behind =
        server != null && !server.isOwned && server.id == state.copy?.id;
    if (state.view == CopyView.ready && !behind) {
      final item = state.item!;
      return _Shown(
        copy: state.copy!,
        title: item.title,
        platformName: item.platformName,
        medium: item.entry.medium,
        held: true,
      );
    }
    if (server == null || state.view == CopyView.error) return null;
    final item = state.item;
    final past = widget.past;
    final read = history?.lookedUpEntry;
    return _Shown(
      copy: server,
      title:
          item?.title ??
          past?.title ??
          read?.summary.game.title ??
          _l10n.collectionCopyTitle,
      platformName:
          item?.platformName ??
          past?.platformName ??
          read?.summary.platformName ??
          '',
      medium:
          item?.entry.medium ??
          past?.medium ??
          read?.snapshot.entry.medium ??
          GameMedium.physical,
      held: false,
      // A live entry has none, and one this device last read live is newer
      // than nothing the page was opened with.
      entryDeletedAt: item != null
          ? null
          : past?.entryDeletedAt ?? read?.snapshot.entry.deletedAt,
    );
  }

  /// Asks the server for the copy, once, where the page has no other word of
  /// it: no seed from "Past copies" (a reload, a link, back or forward to a
  /// past copy's page), and a store that doesn't hold it. Online only, and
  /// never for an entry this device hasn't synced. The entry is read too where
  /// the store doesn't hold it either, for what the page says of the game.
  ///
  /// Whether it started one. With [handFocus], the focus the copy's actions
  /// had goes, once it is answered, where [_focusAfterGone] says.
  bool _lookUp({bool handFocus = false}) {
    final history = _history;
    if (history == null || !mounted || (_offline ?? false)) return false;
    final state = _bloc.state;
    if (state.view != CopyView.gone ||
        history.state.server != null ||
        history.state.lookUp != CopyLookUp.unasked) {
      return false;
    }
    final item = state.item;
    if (item?.entry.isLocalOnly ?? false) return false;
    if (handFocus) _handOnWhenAnswered = true;
    unawaited(
      history.lookUp(_bloc.entryId, _bloc.copyId, readEntry: item == null).then(
        (_) {
          if (!mounted) return;
          _readVersions();
          if (!_handOnWhenAnswered) return;
          _handOnWhenAnswered = false;
          handFocusOnAfterFrame(context, to: _focusAfterGone);
        },
      ),
    );
    return true;
  }

  /// What takes the focus of a control that went with the store's copy: the
  /// correction, where the server's copy is shown in its place, else the way
  /// back. Nothing where the server couldn't be asked: the failure's retry
  /// takes it itself.
  FocusNode? _focusAfterGone() {
    if (_showsServerCopy) {
      return _correctionFocus.traversalDescendants.firstOrNull;
    }
    return _lookUpFailed(_history?.state) ? null : _backFocus;
  }

  /// Whether the page says its own read of the copy failed: online only, as
  /// offline it can't be asked, and the gone state says so.
  bool _lookUpFailed(CopyHistoryState? history) =>
      (history?.lookUpFailed ?? false) && !(_offline ?? false);

  /// Reads the shown copy's earlier versions, where they are to be read: once,
  /// for a copy the server has, and [again], as the connection comes back, if
  /// that read failed.
  ///
  /// With [changed], whatever was read: an edit made here keeps a version of
  /// what the copy said before it, which leads the list from then on. One
  /// asked for offline, as by a save that landed as the connection went, is
  /// kept until the page is back online.
  void _readVersions({bool again = false, bool changed = false}) {
    final history = _history;
    if (history == null || !mounted) return;
    if (_offline ?? false) {
      if (changed) _versionsChanged = true;
      return;
    }
    final shown = _shownOf(_bloc.state, history.state);
    if (shown == null || shown.copy.isLocalOnly) return;
    final read = history.state.versionsRead;
    if (changed ||
        _versionsChanged ||
        read == CopyVersionsRead.unread ||
        (again && read == CopyVersionsRead.failed)) {
      _versionsChanged = false;
      history.loadVersions(_bloc.entryId, shown.copy.id).ignore();
    }
  }

  /// "I never had this copy": asks first, then takes [copy] back.
  Future<void> _takeBack(CollectionCopy copy) async {
    final history = _history;
    if (history == null || anyRouteOver(context)) return;
    final l10n = _l10n;
    final confirmed = await showBgeDialog<bool>(
      context,
      semanticLabel: l10n.collectionCopyTakeBackTitle,
      builder: (context) => AlertDialog(
        semanticLabel: l10n.collectionCopyTakeBackTitle,
        title: Text(l10n.collectionCopyTakeBackTitle),
        content: Text(l10n.collectionCopyTakeBackBody),
        actions: [
          TextButton(
            key: CopyScreen.takeBackCancelKey,
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.collectionCopyTakeBackCancel),
          ),
          TextButton(
            key: CopyScreen.takeBackConfirmKey,
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.collectionCopyTakeBackConfirm),
          ),
        ],
      ),
    );
    if (!mounted) return;
    _onPopUpClosed();
    // Gone offline while it asked: the button says so, and waits for the
    // connection.
    if (!(confirmed ?? false) || (_offline ?? false)) return;
    unawaited(history.takeBack(_bloc.entryId, copy.id));
  }

  void _undoTakeBack(CollectionCopy copy) =>
      unawaited(_history?.undoTakeBack(_bloc.entryId, copy.id));

  void _restore(CollectionCopy copy, CopyRevision version) {
    final history = _history;
    if (history == null || history.state.running != null) return;
    _restored = version.id;
    unawaited(history.restore(_bloc.entryId, copy.id, version.id));
  }

  /// Puts the outcome away, and hands its Dismiss's focus to what it answered:
  /// the version restored, where it is still there, else the correction's
  /// button.
  void _dismissOutcome() {
    final history = _history;
    final outcome = history?.state.outcome;
    if (history == null || outcome == null) return;
    final restored = outcome.correction == CopyCorrection.restore
        ? _restored
        : null;
    handFocusOnAfterFrame(
      context,
      to: () =>
          (restored == null ? null : _restoreFocus[restored])
              ?.traversalDescendants
              .firstOrNull ??
          _correctionFocus.traversalDescendants.firstOrNull,
    );
    history.dismissOutcome();
  }

  String _correctionMessage(CopyHistoryOutcome outcome) {
    final l10n = _l10n;
    return switch (outcome.failure) {
      null => switch (outcome.correction) {
        CopyCorrection.takeBack => l10n.collectionCopyTakenBackDone,
        CopyCorrection.undoTakeBack => l10n.collectionCopyTakeBackUndoneDone,
        CopyCorrection.restore => l10n.collectionCopyVersionRestoredDone,
      },
      CopyCorrectionFailure.lastCopy => l10n.collectionCopyLastCopy,
      CopyCorrectionFailure.copyLimit => l10n.collectionCopyLimitReached(
        GameCollectionRepository.maxCopies,
      ),
      CopyCorrectionFailure.versionGone => l10n.collectionCopyVersionGone,
      CopyCorrectionFailure.notAllowed =>
        l10n.collectionCopyCorrectionNotAllowed,
      CopyCorrectionFailure.gone => l10n.collectionCopyCorrectionGone,
      // A value the version holds, as the copy form reads an edit's.
      CopyCorrectionFailure.rejected => switch (outcome.refused) {
        CopyEditFailure.dateInFuture => l10n.collectionCopyVersionDateInFuture,
        CopyEditFailure.dateOrder => l10n.collectionCopyVersionDateOrder,
        CopyEditFailure.currencyUnknown =>
          l10n.collectionCopyVersionCurrencyUnknown,
        CopyEditFailure.conditionDigital =>
          l10n.collectionCopyVersionConditionDigital,
        CopyEditFailure.gone ||
        CopyEditFailure.rejected ||
        CopyEditFailure.failed ||
        null => l10n.collectionCopyCorrectionRejected,
      },
      CopyCorrectionFailure.failed => l10n.collectionCopyCorrectionFailed,
    };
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
  ///
  /// Where the server is being asked for the copy, its answer hands the focus
  /// on, as it decides what is shown; where it has answered with the copy, the
  /// focus goes to the correction, the one control the server's copy takes.
  void _onPopUpClosed() {
    if (_bloc.state.view != CopyView.gone) return;
    if (_history?.state.lookUp == CopyLookUp.looking) {
      _handOnWhenAnswered = true;
      return;
    }
    handFocusOnAfterFrame(
      context,
      to: _focusAfterGone,
      untouched: FocusScope.of(context, createDependency: false).focusedChild,
    );
  }

  /// Whether the page shows the server's copy, which the store doesn't hold.
  bool get _showsServerCopy =>
      _shownOf(_bloc.state, _history?.state)?.held == false;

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
        // The edit kept a version of what the copy said before it.
        if (state.action == CopyAction.saved && state.changed) {
          _readVersions(changed: true);
        }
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
      // The page stays on a copy the store let go of where the server's is
      // shown in its place, and so does the focus.
      case CopyView.gone when _actionsFocus.hasFocus && !_showsServerCopy:
        // Where the server is asked for it first, its answer hands it on.
        if (!_lookUp(handFocus: true)) {
          handFocusOnAfterFrame(context, to: () => _backFocus);
        }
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
    _lookUp();
    _readVersions();
  }

  @override
  Widget build(BuildContext context) {
    final history = _history;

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
          // A copy added here has its versions to read once it has synced.
          BlocListener<CopyBloc, CopyState>(
            listenWhen: (previous, current) =>
                previous.copy?.isLocalOnly != current.copy?.isLocalOnly,
            listener: (_, _) => _readVersions(),
          ),
          // Once the store holds the copy, its copy is the one to trust over
          // an owned one the server answered with before.
          if (history != null) ...[
            BlocListener<CopyBloc, CopyState>(
              listenWhen: (previous, current) =>
                  current.view == CopyView.ready &&
                  previous.view != CopyView.gone &&
                  (previous.view != current.view ||
                      previous.copy != current.copy),
              listener: (_, _) => history.storeHoldsCopy(),
            ),
            // Taken back by the store after it let go of it: newer than
            // whatever the server said of it before.
            BlocListener<CopyBloc, CopyState>(
              listenWhen: (previous, current) =>
                  previous.view == CopyView.gone &&
                  current.view == CopyView.ready,
              listener: (_, _) => history.storeHoldsCopy(again: true),
            ),
            BlocListener<CopyHistoryCubit, CopyHistoryState>(
              bloc: history,
              listenWhen: (previous, current) =>
                  previous.server != current.server &&
                  _bloc.state.view == CopyView.ready,
              listener: (_, _) => history.storeHoldsCopy(),
            ),
          ],
        ],
        child: BlocBuilder<CopyBloc, CopyState>(
          builder: (context, state) => history == null
              ? _page(context, state, null)
              : BlocBuilder<CopyHistoryCubit, CopyHistoryState>(
                  bloc: history,
                  // Its state as it is now: a look-up the view's own listener
                  // has just started is already under way.
                  builder: (context, _) => _page(context, state, history.state),
                ),
        ),
      ),
    );
  }

  Widget _page(
    BuildContext context,
    CopyState state,
    CopyHistoryState? history,
  ) {
    final l10n = GameCollectionLocalizations.of(context);
    final shown = _shownOf(state, history);
    final versions = shown == null || history == null
        ? null
        : CopyHistorySection(
            state: history,
            copy: shown.copy,
            busy:
                state.action == CopyAction.saving ||
                state.action == CopyAction.removing ||
                state.action == CopyAction.removed,
            restoreFocus: _restoreFocus,
            onRestore: (version) => _restore(shown.copy, version),
            onRetry: () => _history?.loadVersions(
              _bloc.entryId,
              shown.copy.id,
            ),
          );

    // On every build where there can be one, empty while there is none, so
    // the page keeps one tree.
    final footer = history == null ? null : _outcome(context, history.outcome);
    if (shown == null) {
      // A message is centred, on a page of its own size.
      return BgePage(
        title: Text(l10n.collectionCopyTitle),
        centerVertically: true,
        footer: footer,
        child: switch (state.view) {
          // Gone from the store, and the server couldn't be asked for it. Its
          // retry stays in place while it is asked again.
          CopyView.gone when _lookUpFailed(history) => BgeErrorState(
            key: CopyScreen.errorKey,
            retryKey: CopyScreen.retryKey,
            icon: Icons.error_outline,
            title: l10n.collectionCopyError,
            body: l10n.collectionCopyErrorBody,
            retryLabel: l10n.collectionCopyRetry,
            retrying: history!.lookUp == CopyLookUp.looking,
            retryProgressLabel: l10n.collectionCopyLoading,
            onRetry: () => _lookUp(handFocus: true),
          ),
          // Gone from the store, while the server is asked for it.
          CopyView.gone when history?.lookUp == CopyLookUp.looking => Center(
            child: BgeLoadingState(
              key: CopyScreen.loadingKey,
              label: l10n.collectionCopyLoading,
            ),
          ),
          CopyView.loading || CopyView.ready => Center(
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
        },
      );
    }

    // The copy starts at the top, and its versions, which can be hundreds,
    // are built as they come into view.
    return BgePage.slivers(
      title: Text(l10n.collectionCopyTitle),
      semanticChildCount: versions == null || shown.copy.isLocalOnly
          ? null
          : history!.versions?.length ?? 0,
      footer: footer,
      slivers: [
        SliverToBoxAdapter(
          child: _Copy(
            shown: shown,
            action: state.action,
            correction: history,
            // The copy the page's own read found, while it is the one shown.
            lookedUp:
                !shown.held &&
                history?.lookedUpCopy != null &&
                identical(history!.lookedUpCopy, shown.copy),
            actionsFocus: _actionsFocus,
            correctionFocus: _correctionFocus,
            onEdit: () => unawaited(_edit()),
            onRemove: () => unawaited(_remove()),
            onTakeBack: () => unawaited(_takeBack(shown.copy)),
            onUndoTakeBack: () => _undoTakeBack(shown.copy),
          ),
        ),
        ?versions,
      ],
    );
  }

  /// How the last correction went, at the page's foot, or nothing.
  Widget _outcome(BuildContext context, CopyHistoryOutcome? outcome) {
    if (outcome == null) return const SizedBox.shrink();
    return HistoryOutcomeBanner(
      key: CopyScreen.outcomeKey,
      number: outcome.number,
      failed: outcome.failure != null,
      message: _correctionMessage(outcome),
      dismissKey: CopyScreen.outcomeDismissKey,
      dismissLabel: _l10n.collectionCopyOutcomeDismiss,
      onDismiss: _dismissOutcome,
    );
  }
}

/// The places in the copy's actions, which keep each control's element, and
/// its focus, as others come and go beside it.
enum _Slot {
  actions,
  edit,
  afterEdit,
  remove,
  afterRemove,
  correction,
  note,
}

/// The copy a page shows, and what it shows with it.
final class _Shown {
  const _Shown({
    required this.copy,
    required this.title,
    required this.platformName,
    required this.medium,
    required this.held,
    this.entryDeletedAt,
  });

  final CollectionCopy copy;
  final String title;
  final String platformName;
  final GameMedium medium;

  /// Whether this device's store holds it. One it doesn't is the server's,
  /// removed or taken back, and takes no edit or removal.
  final bool held;

  /// When the server removed the entry, where the page knows, for whether the
  /// copy went with it.
  final DateTime? entryDeletedAt;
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

/// What became of a copy the user no longer has, in words, under the game.
///
/// Where it is [news], the page having found the copy by asking the server, it
/// is said once, as the gone state it stands in for is, and only for as long
/// as it first shows uncovered: a pop-up over the page from the start hides
/// it, and it is said as that closes. Once covered, or scrolled out of view,
/// it is no live region: either drops its node, and the node built as it
/// comes back would say it again. Nor is it said as its words change, which a
/// correction's outcome says.
class _StatusLine extends StatefulWidget {
  const _StatusLine({
    required this.shown,
    required this.spoken,
    required this.news,
  });

  final String shown;
  final String spoken;
  final bool news;

  @override
  State<_StatusLine> createState() => _StatusLineState();
}

class _StatusLineState extends State<_StatusLine> {
  /// What it first said, the only words it announces.
  late final String _first = widget.spoken;

  /// Whether it has been there to be heard, and since been covered or
  /// scrolled out of view.
  bool _heard = false;
  bool _quiet = false;

  /// The page's scroll position, followed until the line has left the view.
  ScrollPosition? _position;
  bool _checking = false;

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
      _quiet = true;
    }
    _follow(_quiet ? null : Scrollable.maybeOf(context)?.position);
  }

  @override
  void dispose() {
    _follow(null);
    super.dispose();
  }

  void _follow(ScrollPosition? position) {
    if (position == _position) return;
    _position?.removeListener(_onScroll);
    _position = position?..addListener(_onScroll);
  }

  /// After the frame a scroll lands in, quiets the line once it is out of
  /// view, where it has been heard.
  void _onScroll() {
    if (_checking || _quiet || !_heard) return;
    _checking = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checking = false;
      if (!mounted || _quiet || !_outOfView()) return;
      _follow(null);
      setState(() => _quiet = true);
    });
  }

  bool _outOfView() {
    final line = context.findRenderObject();
    final view = Scrollable.maybeOf(context)?.context.findRenderObject();
    if (line is! RenderBox || view is! RenderBox) return false;
    if (!line.attached || !view.attached) return true;
    final top = line.localToGlobal(Offset.zero, ancestor: view).dy;
    return top + line.size.height <= 0 || top >= view.size.height;
  }

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    liveRegion: widget.news && !_quiet && widget.spoken == _first,
    label: widget.spoken,
    excludeSemantics: true,
    child: Text(widget.shown, style: Theme.of(context).textTheme.titleSmall),
  );
}

/// The copy: the game it is of, its fields, and what can be done with it.
///
/// One the store holds takes Edit and Remove. With a history to offer it takes
/// "I never had this copy", or its undo where it is taken back, last. One the
/// store doesn't hold is the server's, removed or taken back: it says which,
/// in words, under the game, and takes only the correction.
///
/// The actions and the correction are keyed in one column, so the correction
/// keeps its element, and the focus it has, as the copy goes from the store's
/// to the server's and back.
class _Copy extends StatelessWidget {
  const _Copy({
    required this.shown,
    required this.action,
    required this.correction,
    required this.lookedUp,
    required this.actionsFocus,
    required this.correctionFocus,
    required this.onEdit,
    required this.onRemove,
    required this.onTakeBack,
    required this.onUndoTakeBack,
  });

  final _Shown shown;

  /// What its edit or its removal is doing.
  final CopyAction action;

  /// The copy's history, or null where the page offers no correction.
  final CopyHistoryState? correction;

  /// Whether the page shows the copy it found by asking the server, having
  /// had no word of it, so what became of it is news: the page's own
  /// correction says it in its outcome instead, and "Past copies" said it
  /// already.
  final bool lookedUp;

  final FocusNode actionsFocus;
  final FocusNode correctionFocus;
  final VoidCallback onEdit;
  final VoidCallback onRemove;
  final VoidCallback onTakeBack;
  final VoidCallback onUndoTakeBack;

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final locale = l10n.localeName;
    final copy = shown.copy;
    final condition = copy.condition;
    final acquiredOn = copy.acquiredOn;
    final pricePaid = copy.pricePaid;
    final currentValue = copy.currentValue;
    final muted = theme.textTheme.bodyLarge?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    // Said of a copy the user no longer has.
    final status = copy.isOwned
        ? null
        : pastCopyStatus(l10n, copy, entryDeletedAt: shown.entryDeletedAt);

    return Column(
      // The whole measure, or the page would centre a copy of short values.
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(shown.title, style: theme.textTheme.headlineSmall),
        ),
        Text(
          shown.platformName,
          semanticsLabel: l10n.collectionEntryPlatformSpoken(
            shown.platformName,
          ),
          style: muted,
        ),
        _SyncLine(copy: copy),
        if (status != null)
          Padding(
            key: CopyScreen.statusKey,
            padding: EdgeInsets.only(top: BgeTokens.of(context).spaceXs),
            child: _StatusLine(
              shown: status.shown.join(l10n.collectionListDetailSeparator),
              spoken: status.spoken.join(
                l10n.collectionListDetailSpokenSeparator,
              ),
              news: lookedUp,
            ),
          ),
        const BgeGap.lg(),
        _Field(
          label: l10n.collectionCopyEditionLabel,
          value: editionLabel(l10n, copy.release),
          unset: l10n.collectionCopyEditionNone,
        ),
        // The server takes one for a physical copy only.
        if (shown.medium == GameMedium.physical)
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
          key: const ValueKey<_Slot>(_Slot.actions),
          focusNode: actionsFocus,
          includeSemantics: false,
          child: _Actions(
            held: shown.held,
            sync: _syncStateOf(context, copy),
            saving: action == CopyAction.saving,
            removing:
                action == CopyAction.removing || action == CopyAction.removed,
            correcting: correction?.running != null,
            onEdit: onEdit,
            onRemove: onRemove,
            correction: correction == null
                ? null
                : _CorrectionButton(
                    copy: copy,
                    focusNode: correctionFocus,
                    running: correction!.running,
                    busy:
                        action == CopyAction.saving ||
                        action == CopyAction.removing ||
                        action == CopyAction.removed ||
                        correction!.running == CopyCorrection.restore,
                    onTakeBack: onTakeBack,
                    onUndo: onUndoTakeBack,
                  ),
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

/// Edit, with why it is unavailable under it, and Remove, for a copy the
/// store holds; then the correction, where there is one.
class _Actions extends StatelessWidget {
  const _Actions({
    required this.held,
    required this.sync,
    required this.saving,
    required this.removing,
    required this.correcting,
    required this.onEdit,
    required this.onRemove,
    this.correction,
  });

  /// Whether the store holds the copy, which Edit and Remove need.
  final bool held;

  /// Where the copy stands on its way to the server, or null once it has it. It
  /// can't be edited there until then.
  final BgeSyncState? sync;

  /// Whether an edit is on its way, when neither does anything.
  final bool saving;

  /// Whether a removal is, or has landed with the page about to close, when
  /// neither does either.
  final bool removing;

  /// Whether a correction is on its way, when neither is available.
  final bool correcting;

  final VoidCallback onEdit;
  final VoidCallback onRemove;

  /// "I never had this copy", or its undo.
  final Widget? correction;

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
    final correction = this.correction;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (held) ...[
          // A column of its own, so a reason that comes and goes moves neither
          // button to another place in the tree.
          Column(
            key: const ValueKey<_Slot>(_Slot.edit),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              BgeOnlineOnly(
                enabled: !unsynced && !removing && !correcting,
                child: Semantics(
                  hint:
                      reason ??
                      (correcting ? l10n.collectionCopyCorrectionBusy : null),
                  child: _edit(
                    context,
                    // Disabled by the connection, the copy, its removal or a
                    // correction, and inert by its own press.
                    onPressed: offline || unsynced || removing || correcting
                        ? null
                        : onEdit,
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
          const BgeGap.sm(key: ValueKey<_Slot>(_Slot.afterEdit)),
          HeldButton(
            key: const ValueKey<_Slot>(_Slot.remove),
            buttonKey: CopyScreen.removeKey,
            label: l10n.collectionCopyRemove,
            progressLabel: removing ? l10n.collectionEntryRemoving : null,
            outlined: true,
            hint: correcting ? l10n.collectionCopyCorrectionBusy : null,
            onPressed: saving || removing || correcting ? null : onRemove,
          ),
          if (correction != null)
            const BgeGap.sm(key: ValueKey<_Slot>(_Slot.afterRemove)),
        ],
        if (correction != null)
          KeyedSubtree(
            key: const ValueKey<_Slot>(_Slot.correction),
            child: correction,
          ),
        // Once for the group, each control having it as its hint: under Edit,
        // its own, where Edit is there, else here.
        if (offline && !held && correction != null)
          const BgeOnlineOnlyNote(key: ValueKey<_Slot>(_Slot.note)),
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

/// "I never had this copy", which takes the copy back, or for one taken back,
/// its undo, in the same place (#1134).
///
/// A direct write ([HistoryWriteButton]): offline it is unavailable and says
/// why as its hint. While its own request runs it does nothing and says so,
/// keeping the focus, and the label it then turns to keeps it too. While
/// another change to the copy runs, or the copy has yet to sync, it is
/// unavailable, and says why: as its hint, and for a copy not synced under it
/// too.
class _CorrectionButton extends StatelessWidget {
  const _CorrectionButton({
    required this.copy,
    required this.focusNode,
    required this.running,
    required this.busy,
    required this.onTakeBack,
    required this.onUndo,
  });

  final CollectionCopy copy;

  /// Round the button, which keeps its own node.
  final FocusNode focusNode;

  /// The correction under way, or null.
  final CopyCorrection? running;

  /// Whether another change to the copy is on its way.
  final bool busy;

  final VoidCallback onTakeBack;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final takenBack = copy.retractedAt != null;
    final unsynced = copy.isLocalOnly;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Focus(
          focusNode: focusNode,
          includeSemantics: false,
          child: HistoryWriteButton(
            buttonKey: CopyScreen.correctionKey,
            label: takenBack
                ? l10n.collectionCopyUndoTakeBack
                : l10n.collectionCopyTakeBack,
            progressLabel: running == CopyCorrection.undoTakeBack
                ? l10n.collectionCopyUndoingTakeBack
                : l10n.collectionCopyTakingBack,
            own:
                running == CopyCorrection.takeBack ||
                running == CopyCorrection.undoTakeBack,
            reason: unsynced
                ? l10n.collectionCopyTakeBackUnsynced
                : busy
                ? l10n.collectionCopyCorrectionBusy
                : null,
            onPressed: takenBack ? onUndo : onTakeBack,
          ),
        ),
        if (unsynced)
          // The button says it, as its hint.
          ExcludeSemantics(
            child: Text(
              l10n.collectionCopyTakeBackUnsynced,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }
}
