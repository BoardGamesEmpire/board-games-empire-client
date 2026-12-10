import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/copies_section.dart';
import 'package:game_collection/src/copies/copy_form_sheet.dart';
import 'package:game_collection/src/entry/collection_entry_bloc.dart';
import 'package:game_collection/src/entry/collection_entry_event.dart';
import 'package:game_collection/src/entry/collection_entry_state.dart';
import 'package:game_collection/src/entry/edit_collection_entry_sheet.dart';
import 'package:game_collection/src/entry/held_button.dart';
import 'package:game_collection/src/entry/remove_from_collection_dialog.dart';
import 'package:game_collection/src/entry/shown_entry_builder.dart';
import 'package:game_collection/src/history/copy_corrections.dart';
import 'package:game_collection/src/history/past_copies_section.dart';
import 'package:game_collection/src/history/past_copy.dart';
import 'package:game_collection/src/medium_label.dart';
import 'package:game_collection/src/sync/collection_sync.dart';
import 'package:hydration/hydration.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// One entry of the collection (#46): the game, the entry's fields, its copies
/// (#1134), and the app bar's Edit and Remove.
///
/// ## The page is thin
///
/// The content is [CollectionEntryDetail], and this screen is a `BgePage`
/// around it, plus the bloc it reads, the app bar's actions and what is said
/// of their outcomes. #680's two-pane form can host the detail beside the
/// list without this page, as it hosts the list's sliver without the list's.
///
/// The app bar has no title. The content's heading, the game's title, names
/// the screen; a section name beside Edit and Remove was cut to its first
/// letter at 320dp and 2x text.
///
/// ## Edit and Remove
///
/// Each is named by its visible label, which every screen reader reads:
/// VoiceOver doesn't take a tooltip as a name. Both are there while the entry
/// is live. While a save or a removal is under way both stay in place but do
/// nothing, read as disabled, and keep the keyboard focus a user left on
/// them (STYLE_GUIDE §5, "Disable, don't hide"). The one under way says so
/// in its label, "Saving…" or "Removing…", as it starts. So the only edit
/// sheet that can be open when a save ends is the one that submitted it.
///
/// ## What it says
///
/// Every outcome of an edit or a removal is said here, in a SnackBar on the
/// messenger above the route, since the edit sheet can be dismissed while
/// its save is under way:
///
/// - A save says whether the server has it, it waits to sync, or the server
///   refused it. A save that changed nothing says nothing.
/// - A failed save is the open sheet's to show. One that fails after its
///   sheet was dismissed is said here, so it is never silent.
/// - A removal that lands while this screen is the top route closes it, and
///   is said over the page beneath. While a removal is under way, Edit,
///   Remove, "Game details", the copies and "Add a copy" do nothing, so
///   nothing of this screen's own opens over it. One that lands while
///   another route covers it is said over that route, and the screen stays,
///   showing the entry gone, with nothing held. A failed removal is said, and
///   the screen stays.
///
/// The screen holds its bloc, not a `BlocProvider`. One left while a save or
/// a removal is under way keeps the bloc until it settles, says the outcome
/// over the page the user went to (a failure too), and then closes it, as
/// #45's dismissed add does, through `closeWhenSettled`. A copy added from here
/// is its sheet's own to say ([showAddCopySheet], #1134), and neither holds
/// Edit and Remove nor is held by them, save that a removal under way holds
/// "Add a copy". One that settles
/// while the route is still on its way out is said the same way, and
/// nothing else is done. No outcome is said once [session] has ended,
/// whether the screen is gone or still leaving: it is no news to whoever
/// signs in next (#694). The bloc closes either way. A removal that settles
/// after the user left closes nothing.
///
/// Remove asks first, why the game left and when too
/// ([showRemoveFromCollectionDialog], #1134), and says how many copies go where
/// there are several. A date the user left at today goes unsaid to the
/// repository, which dates the removal itself and lets the server correct it.
/// So it is recorded on the day it is queued, which past midnight is not the
/// one the dialog showed. A date left where the dialog started it later than
/// today, at a copy acquired further east, is sent as it was shown: today would
/// end before that copy was acquired, and the dialog refuses it.
///
/// A game the server has yet to confirm goes copy by copy, each by a removal of
/// its own, and its page says and does the same ([CollectionEntryBloc]). The
/// date of those is not corrected. A game another device has too is back once
/// they have synced, with that device's copy.
///
/// ## Under a copy's page
///
/// A copy's page opens over this one, and so can the game's. Nothing drawn here
/// goes while one does ([ShownEntryBuilder]), so an entry that goes with its
/// last copy, removed from that copy's page, is never seen or heard to go: both
/// pages close together. What else changes meanwhile is drawn at once.
///
/// ## Removed elsewhere
///
/// An entry removed on another device, which arrives with a hydrate, shows
/// the gone state with nothing to edit or remove. The screen doesn't leave on
/// its own: it says why the entry went. An entry the cache doesn't hold yet
/// is loading while [hydration] says the hydrate could still bring it (see
/// [CollectionEntryBloc]).
///
/// ## Past copies (#1134)
///
/// Under the copies, where [corrections] is given, "Past copies" lists those
/// the user removed or took back, read from the server as the page opens
/// ([PastCopiesSection]). The gone state lists them too, once the server's
/// read has the entry removed, so a copy that went with the game says so, and
/// a restore or an undo from its page can bring the game back.
///
/// ## Rating history (#1134)
///
/// Under the rating, where [onOpenRatingHistory] is given, "Rating history"
/// opens the history of the user's rating of the game.
class CollectionEntryScreen extends StatefulWidget {
  const CollectionEntryScreen({
    required this.repository,
    required this.sender,
    required this.session,
    required this.entryId,
    this.hydration,
    this.onOpenGame,
    this.onOpenCopy,
    this.corrections,
    this.onOpenPastCopy,
    this.onOpenRatingHistory,
    super.key,
  });

  /// Key on the app bar's Edit.
  static const Key editKey = Key('collection_entry.edit');

  /// Key on the app bar's Remove.
  static const Key removeKey = Key('collection_entry.remove');

  /// Key on the content's "Game details".
  static const Key gameDetailsKey = Key('collection_entry.game_details');

  /// Key on the content's "Rating history".
  static const Key ratingHistoryKey = Key('collection_entry.rating_history');

  /// Key on the gone state.
  static const Key goneKey = Key('collection_entry.gone');

  /// Key on the couldn't-load state.
  static const Key errorKey = Key('collection_entry.error');

  /// Key on the couldn't-load state's retry.
  static const Key retryKey = Key('collection_entry.retry');

  /// Key on the spinner shown until the entry is read.
  static const Key loadingKey = Key('collection_entry.loading');

  /// The user-session collection repository.
  ///
  /// It and [sender] must be the active session's: the caller resolves them
  /// per route build. One held across a session change is disposed, and
  /// throws.
  final GameCollectionRepository repository;

  /// Sends an edit or a removal at once, as every write that queues one does.
  final SyncOperationSender sender;

  /// The user session this screen was opened in, from the same container as
  /// [repository] and [sender]. An outcome that settles after the screen is
  /// gone is said only while it is live (#694).
  final SessionLease session;

  /// The entry shown.
  final String entryId;

  /// The collection hydrate's status, or null where the composition runs
  /// none. Read once, when the screen is first built.
  final Stream<Hydration>? hydration;

  /// See [CollectionEntryDetail.onOpenGame].
  final void Function(BuildContext context, String gameId)? onOpenGame;

  /// See [CollectionEntryDetail.onOpenCopy].
  final void Function(BuildContext context, String copyId)? onOpenCopy;

  /// See [CollectionEntryDetail.corrections].
  final CopyCorrections? corrections;

  /// See [CollectionEntryDetail.onOpenPastCopy].
  final void Function(BuildContext context, PastCopy copy)? onOpenPastCopy;

  /// See [CollectionEntryDetail.onOpenRatingHistory].
  final void Function(BuildContext context, String entryId)?
  onOpenRatingHistory;

  @override
  State<CollectionEntryScreen> createState() => _CollectionEntryScreenState();
}

class _CollectionEntryScreenState extends State<CollectionEntryScreen> {
  /// Held here rather than by a `BlocProvider`, which would close it with
  /// the route: a save or a removal still under way then would never say how
  /// it ended. See [dispose].
  late final CollectionEntryBloc _bloc;

  /// The lease [widget] had when the bloc was made, beside the repository it
  /// came from: [dispose] can't trust a later build's.
  late final SessionLease _session;

  /// The messenger above the route, which says a bar only while [_session] is
  /// live, and this screen's strings, captured while the screen is mounted: an
  /// outcome that settles after it is gone is said with them, and [dispose]
  /// can't look them up.
  late final SessionMessenger _messenger = SessionMessenger(
    sessionIsLive: () => _session.isLive,
    sessionEnded: () => _session.ended,
  );
  late GameCollectionLocalizations _l10n;

  /// Whether this screen's edit sheet is open: from its opening until it
  /// starts to close, when the sheet's future completes. A save that fails
  /// meanwhile is the sheet's to show.
  bool _sheetOpen = false;

  /// Whether "Add a copy" has been pressed, until its sheet closes: a second
  /// press before it is up opens no other.
  bool _adding = false;

  /// The past copy last opened from the gone view's "Past copies", until the
  /// screen is the top one again: where it is brought back on its page, the
  /// entry revives, and the live view built in the gone view's place while
  /// that page covers this one takes it, to hand its row the focus (#1134).
  String? _openedFromGone;

  /// The past copy opened from the gone view, taken once.
  String? _takeOpenedFromGone() {
    final copyId = _openedFromGone;
    _openedFromGone = null;
    return copyId;
  }

  @override
  void initState() {
    super.initState();
    _session = widget.session;
    _bloc = CollectionEntryBloc(
      repository: widget.repository,
      sender: widget.sender,
      entryId: widget.entryId,
      hydration: widget.hydration,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger.attach(context);
    _l10n = GameCollectionLocalizations.of(context);
    // Back on top: a live view built while that copy's page covered this one
    // has taken it already.
    if (ModalRoute.isCurrentOf(context) ?? true) _openedFromGone = null;
  }

  @override
  void dispose() {
    // Left with a save or a removal under way: it settles, is said while the
    // session lives, and the bloc closes then. Otherwise there is nothing
    // left to say.
    unawaited(
      closeWhenSettled<CollectionEntryState>(
        current: _bloc.state,
        states: _bloc.stream,
        underWay: (state) => _underWay(state.action),
        outcomeOf: _outcomeOf,
        say: _messenger.say,
        close: _bloc.close,
      ),
    );
    super.dispose();
  }

  static bool _underWay(CollectionEntryAction action) =>
      action == CollectionEntryAction.saving ||
      action == CollectionEntryAction.removing;

  String? _outcomeOf(CollectionEntryState state) {
    final l10n = _l10n;
    // Read only for a removal's outcome: Remove is offered only once there
    // is an item, and the bloc keeps it through the removal.
    String title() => state.item!.title;

    return switch (state.action) {
      // A save that changed nothing made no call, and says nothing.
      CollectionEntryAction.saved when !state.changed => null,
      CollectionEntryAction.saved => switch (state.sync) {
        CollectionSync.queued => l10n.collectionEntrySavedQueued,
        CollectionSync.refused => l10n.collectionEntryRefused,
        // A save that changed something sent it, so it has a sync; it is in
        // the entry either way.
        CollectionSync.synced || null => l10n.collectionEntrySaved,
      },
      CollectionEntryAction.saveFailed => l10n.editCollectionFailedTitle,
      CollectionEntryAction.removed => switch (state.sync) {
        CollectionSync.queued => l10n.collectionEntryRemovedQueued(title()),
        CollectionSync.refused => l10n.collectionEntryRefused,
        // Null when it was already removed, which is what was asked.
        CollectionSync.synced || null => l10n.collectionEntryRemoved(title()),
      },
      CollectionEntryAction.removeFailed => l10n.collectionEntryRemoveFailed(
        title(),
      ),
      CollectionEntryAction.idle ||
      CollectionEntryAction.saving ||
      CollectionEntryAction.removing => null,
    };
  }

  Future<void> _edit() async {
    _sheetOpen = true;
    try {
      await showEditCollectionEntrySheet(context, bloc: _bloc);
    } finally {
      _sheetOpen = false;
    }
  }

  Future<void> _addCopy() async {
    final item = _bloc.state.item;
    if (_adding || item == null) return;
    _adding = true;
    try {
      await showAddCopySheet(
        context,
        repository: widget.repository,
        sender: widget.sender,
        session: widget.session,
        entryId: _bloc.entryId,
        title: item.title,
        medium: item.entry.medium,
        // It would open over a page about to close.
        canOpen: () => !_removalBegun(_bloc.state.action),
      );
    } finally {
      _adding = false;
    }
  }

  Future<void> _remove() async {
    // Read before the dialog opens: the screen can go while it is up, and
    // take its context with it.
    final bloc = _bloc;
    if (bloc.state.item == null) return;
    final choice = await showRemoveFromCollectionDialog<CollectionEntryState>(
      context,
      bloc: bloc,
      subjectOf: (state) => RemovalSubject.game(
        // The bloc keeps its item once it has one.
        title: state.item!.title,
        copies: state.item!.entry.quantity,
        acquired: [
          for (final row in state.copies ?? const <CollectionEntryCopy>[])
            row.copy.acquiredOn,
        ],
      ),
      today: widget.repository.today(),
      latestToday: widget.repository.latestToday,
    );
    if (choice == null || !mounted) return;
    bloc.add(
      CollectionEntryRemoveConfirmed(
        reason: choice.reason,
        // Today, where nobody chose it, is the repository's to say.
        removedOn: choice.removedOnAssumed ? null : choice.removedOn,
      ),
    );
  }

  void _onAction(BuildContext context, CollectionEntryState state) {
    // Popped or removed, and mounted only for its exit: the user has left,
    // so what settles now is said as it would be once the screen had gone,
    // and nothing else is done (#464). By [dispose] it has settled, so
    // `closeWhenSettled` says nothing more.
    if (ModalRoute.isActiveOf(context) == false) {
      _messenger.say(_outcomeOf(state));
      return;
    }
    switch (state.action) {
      case CollectionEntryAction.idle ||
          CollectionEntryAction.saving ||
          CollectionEntryAction.removing:
        return;
      case CollectionEntryAction.saveFailed when _sheetOpen:
        // The open sheet shows it, and clears it when it next opens.
        return;
      case CollectionEntryAction.removed:
        // Only from the top. A pop takes whichever route is on top, so a
        // covered screen would pop another.
        if (ModalRoute.isCurrentOf(context) ?? true) {
          Navigator.of(context).pop();
          _messenger.say(_outcomeOf(state));
          return;
        }
        _messenger.say(_outcomeOf(state));
        // Covered: it stays, so nothing may stay held. The bloc shows the
        // entry gone once its row is.
        _bloc.add(const CollectionEntryActionCleared());
      case CollectionEntryAction.saved ||
          CollectionEntryAction.saveFailed ||
          CollectionEntryAction.removeFailed:
        _messenger.say(_outcomeOf(state));
        // Each outcome is said once. Cleared, the next one is a change the
        // listener sees, even when it equals this one.
        _bloc.add(const CollectionEntryActionCleared());
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);

    return BlocProvider<CollectionEntryBloc>.value(
      value: _bloc,
      child: BlocListener<CollectionEntryBloc, CollectionEntryState>(
        listenWhen: (previous, current) => previous.action != current.action,
        listener: _onAction,
        child: ShownEntryBuilder(
          buildWhen: (previous, current) =>
              previous.view != current.view ||
              previous.action != current.action,
          builder: (context, state) {
            final action = state.action;
            final ready = state.view == CollectionEntryView.ready;
            final saving = action == CollectionEntryAction.saving;
            final removing = _removalBegun(action);
            final held = saving || removing;

            return BgePage(
              // An empty title rather than none, which would drop the app
              // bar and its back button with it. The game's title, the
              // content's heading, names the screen.
              title: const SizedBox.shrink(),
              actions: [
                if (ready)
                  _ActionsBesideBack(
                    // The one whose label grows gives way: Edit's while it
                    // says "Saving…", Remove's otherwise.
                    yielding: saving ? 0 : 1,
                    children: [
                      HeldButton(
                        buttonKey: CollectionEntryScreen.editKey,
                        label: l10n.collectionEntryEdit,
                        progressLabel: saving
                            ? l10n.editCollectionInProgress
                            : null,
                        onPressed: held ? null : () => unawaited(_edit()),
                      ),
                      HeldButton(
                        buttonKey: CollectionEntryScreen.removeKey,
                        label: l10n.collectionEntryRemove,
                        progressLabel: removing
                            ? l10n.collectionEntryRemoving
                            : null,
                        onPressed: held ? null : () => unawaited(_remove()),
                      ),
                    ],
                  ),
              ],
              // A message is centred; the entry starts at the top.
              centerVertically: !ready,
              child: CollectionEntryDetail(
                onOpenGame: widget.onOpenGame,
                onOpenCopy: widget.onOpenCopy,
                onAddCopy: (_) => unawaited(_addCopy()),
                corrections: widget.corrections,
                onOpenPastCopy: widget.onOpenPastCopy,
                onOpenRatingHistory: widget.onOpenRatingHistory,
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Whether the entry's removal is under way, or has landed with the page about
/// to close.
bool _removalBegun(CollectionEntryAction action) =>
    action == CollectionEntryAction.removing ||
    action == CollectionEntryAction.removed;

/// One collection entry's content, without its page (#46).
///
/// Reads a [CollectionEntryBloc] from context. [CollectionEntryScreen]
/// provides one inside a page; #680's two-pane form provides its own, puts
/// this in its own scroll view, and offers Edit and Remove its own way.
///
/// ## Each view
///
/// Loading is a spinner, named for a screen reader. Gone (the entry went
/// while it was open) is a message, which a screen reader hears as it
/// appears; it names the game that went. Error is the screen's failure,
/// `BgeErrorState`, whose retry watches the entry again. A live entry is its
/// summary, its fields and, last, as there can be many, its copies
/// ([CopiesSection], #1134).
///
/// ## Every field says something
///
/// Rating, plays, last played and comment each have a value for
/// unset ("No rating", "No plays recorded", "Not played yet", "No comment"),
/// so a field left empty reads as empty rather than missing. Favorite and
/// would-play-again are said only when true, as the list's row shows the
/// favorite's heart only then. Plays and the last played date are shown, not
/// edited: the edit sheet doesn't send them (#258).
///
/// A line whose text alone doesn't say what it is (the platform, physical or
/// digital, and the comment) is read with what it is: "Platform: Board game",
/// "Your comment: …". The rating is read in words, as the list reads it.
///
/// Nothing is cut short. Every field wraps, at 320dp with 2x text too.
///
/// ## What opens a page
///
/// "Game details", "Rating history", a copy's row, a past copy's and "Add a
/// copy" do nothing while a removal is under way, held as Edit and Remove are,
/// so nothing opens over the screen the removal is about to close. "Game
/// details" and "Rating history" open one page a frame, and none while
/// another route covers the screen, as a copy's row does (#1189).
///
/// ## Rating history (#1134)
///
/// With [onOpenRatingHistory], "Rating history" sits under the rating. A game
/// the server doesn't have yet has no history there: the button stays, held,
/// and says why under it and as its hint.
///
/// ## Past copies (#1134)
///
/// With [corrections], the last section, under the copies, is "Past copies"
/// ([PastCopiesSection]). The gone view shows it too, once the server's read
/// has the entry removed. A past copy opened from there and brought back on
/// its page revives the entry, and the live view takes the gone view's place
/// while that page covers it: back on top, the focus goes to the copy's own
/// row, else to "Add a copy". [CollectionEntryScreen] keeps which copy that
/// was, as the detail is built anew with the view.
class CollectionEntryDetail extends StatelessWidget {
  const CollectionEntryDetail({
    this.onOpenGame,
    this.onOpenCopy,
    this.onAddCopy,
    this.corrections,
    this.onOpenPastCopy,
    this.onOpenRatingHistory,
    super.key,
  });

  /// Opens the game's own page, or null where there is none to open. Called
  /// with this context and the entry's game id, and offered as "Game
  /// details" only when set.
  final void Function(BuildContext context, String gameId)? onOpenGame;

  /// See [CopiesSection.onOpenCopy].
  final void Function(BuildContext context, String copyId)? onOpenCopy;

  /// See [CopiesSection.onAddCopy].
  final void Function(BuildContext context)? onAddCopy;

  /// The entry's past copies on the server, or null where there are none to
  /// read, and the section isn't shown.
  final CopyCorrections? corrections;

  /// See [PastCopiesSection.onOpen].
  final void Function(BuildContext context, PastCopy copy)? onOpenPastCopy;

  /// Opens the history of the entry's rating, called with this context and
  /// the entry's id as it is now. Null where there is none to open, and no
  /// "Rating history" is offered.
  final void Function(BuildContext context, String entryId)?
  onOpenRatingHistory;

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final corrections = this.corrections;
    final onOpenPastCopy = this.onOpenPastCopy;
    // Null where the detail sits in a page of another's.
    final screen = context
        .findAncestorStateOfType<_CollectionEntryScreenState>();

    return ShownEntryBuilder(
      buildWhen: (previous, current) =>
          previous.view != current.view ||
          previous.item != current.item ||
          previous.copies != current.copies,
      builder: (context, state) => switch (state.view) {
        CollectionEntryView.loading => Center(
          child: BgeLoadingState(
            key: CollectionEntryScreen.loadingKey,
            label: l10n.collectionEntryLoading,
          ),
        ),
        CollectionEntryView.gone => _Gone(
          title: state.item?.title,
          past: corrections == null
              ? null
              : PastCopiesSection(
                  corrections: corrections,
                  entryId: context.read<CollectionEntryBloc>().entryId,
                  item: state.item,
                  localOnly: state.item?.entry.isLocalOnly ?? false,
                  removedEntry: true,
                  onOpen: onOpenPastCopy == null
                      ? null
                      : (context, copy) {
                          screen?._openedFromGone = copy.copy.id;
                          onOpenPastCopy(context, copy);
                        },
                ),
        ),
        CollectionEntryView.error => BgeErrorState(
          key: CollectionEntryScreen.errorKey,
          retryKey: CollectionEntryScreen.retryKey,
          icon: Icons.error_outline,
          title: l10n.collectionEntryError,
          body: l10n.collectionEntryErrorBody,
          retryLabel: l10n.collectionEntryRetry,
          onRetry: () => context.read<CollectionEntryBloc>().add(
            const CollectionEntryRetried(),
          ),
        ),
        // A ready view always has its row.
        CollectionEntryView.ready => _Entry(
          item: state.item!,
          copies: state.copies,
          onOpenGame: onOpenGame,
          onOpenCopy: onOpenCopy,
          onAddCopy: onAddCopy,
          corrections: corrections,
          onOpenPastCopy: onOpenPastCopy,
          onOpenRatingHistory: onOpenRatingHistory,
          takeRevived: screen?._takeOpenedFromGone,
        ),
      },
    );
  }
}

/// The entry went while it was open. Names the game, when it was ever read,
/// above why, and lists its past copies under that, where it can.
class _Gone extends StatelessWidget {
  const _Gone({this.title, this.past});

  final String? title;

  /// "Past copies", which shows once the server's read has the entry removed.
  final Widget? past;

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final title = this.title;

    return Column(
      key: CollectionEntryScreen.goneKey,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (title != null) ...[
          BgeHeading(
            title,
            headingLevel: 1,
            style: theme.textTheme.headlineSmall,
            textAlign: TextAlign.center,
          ),
          const BgeGap.md(),
        ],
        // One announcement, heard as it appears, rather than a heading and
        // then a fragment.
        BgeEmptyState(
          title: l10n.collectionEntryGoneTitle,
          body: l10n.collectionEntryGoneBody,
        ),
        ?past,
      ],
    );
  }
}

/// A live entry: the game's thumbnail, title, subtitle and platform, the way
/// to its page, the entry's fields, and its copies.
///
/// It holds the way from "Past copies" into the copies' focus, so a past copy
/// brought back hands its row's focus to the copy's own row (#1134). So does
/// one brought back from the gone view, which this took the place of while
/// the copy's page covered the screen ([takeRevived]).
class _Entry extends StatefulWidget {
  const _Entry({
    required this.item,
    required this.copies,
    this.onOpenGame,
    this.onOpenCopy,
    this.onAddCopy,
    this.corrections,
    this.onOpenPastCopy,
    this.onOpenRatingHistory,
    this.takeRevived,
  });

  /// Twice the list row's, so the detail shows more of the cover than the
  /// row it was opened from.
  static const double _thumbnailExtent = BgeThumbnail.listExtent * 2;

  final GameCollectionListItem item;
  final List<CollectionEntryCopy>? copies;
  final void Function(BuildContext context, String gameId)? onOpenGame;
  final void Function(BuildContext context, String copyId)? onOpenCopy;
  final void Function(BuildContext context)? onAddCopy;
  final CopyCorrections? corrections;
  final void Function(BuildContext context, PastCopy copy)? onOpenPastCopy;
  final void Function(BuildContext context, String entryId)?
  onOpenRatingHistory;

  /// Takes the past copy the gone view opened, if any, once.
  final String? Function()? takeRevived;

  /// [builder] with whether a removal is under way. A page opened over the
  /// screen then would keep it from closing when the removal lands.
  static Widget _heldByRemoval(
    Widget Function(BuildContext context, {required bool held}) builder,
  ) => BlocSelector<CollectionEntryBloc, CollectionEntryState, bool>(
    selector: (state) => _removalBegun(state.action),
    builder: (context, held) => builder(context, held: held),
  );

  @override
  State<_Entry> createState() => _EntryState();
}

class _EntryState extends State<_Entry> {
  final CopiesSectionFocus _copiesFocus = CopiesSectionFocus();

  bool _started = false;

  /// The past copy the gone view opened, where this took the gone view's
  /// place while that copy's page covered the screen: the copy came back
  /// there, and its row takes the focus once the screen is the top one again.
  String? _revived;

  /// Whether "Game details" or "Rating history" opened a page this frame.
  /// The page is there a frame later, to a router's push, so a second press
  /// in the frame would push it twice (#1189).
  bool _opening = false;

  /// Runs [open] unless a page was opened this frame or one covers the
  /// screen.
  void _openOnce(VoidCallback open) {
    if (_opening || anyRouteOver(context)) return;
    _opening = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => _opening = false)
      ..ensureVisualUpdate();
    open();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final current = ModalRoute.isCurrentOf(context) ?? true;
    if (!_started) {
      _started = true;
      if (!current) _revived = widget.takeRevived?.call();
    }
    final revived = _revived;
    if (!current || revived == null) return;
    _revived = null;
    // The gone view's row that had the focus went while the page was covered,
    // so what the page holds now is no choice of the user's.
    handFocusOnAfterFrame(
      context,
      untouched: FocusScope.of(context, createDependency: false).focusedChild,
      to: () => _copiesFocus.rowOrAdd(revived),
    );
  }

  @override
  Widget build(BuildContext context) {
    final _Entry(
      :item,
      :copies,
      :onOpenGame,
      :onOpenCopy,
      :onAddCopy,
      :corrections,
      :onOpenPastCopy,
      :onOpenRatingHistory,
    ) = widget;
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyLarge?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final entry = item.entry;
    final subtitle = item.subtitle;
    final rating = entry.rating;
    final plays = entry.playCount ?? 0;
    final lastPlayed = entry.lastPlayed;
    // A blank one is no comment.
    final comment = switch (entry.comment) {
      final text? when text.trim().isNotEmpty => text,
      _ => null,
    };
    final medium = mediumLabel(l10n, entry.medium);
    final open = onOpenGame;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Above the title rather than beside it, so a long title has the
        // whole width to wrap in at large text.
        BgeThumbnail(
          url: item.thumbnail,
          extent: _Entry._thumbnailExtent,
          placeholderIcon: Icons.casino_outlined,
          whole: true,
        ),
        const BgeGap.md(),
        // The screen's name: the app bar has no title, so this is the page's
        // level 1 (#1101).
        BgeHeading(
          item.title,
          headingLevel: 1,
          style: theme.textTheme.headlineSmall,
        ),
        if (subtitle != null && subtitle.isNotEmpty)
          Text(subtitle, style: theme.textTheme.titleMedium),
        const BgeGap.xs(),
        Text(
          item.platformName,
          semanticsLabel: l10n.collectionEntryPlatformSpoken(item.platformName),
          style: muted,
        ),
        if (open != null) ...[
          const BgeGap.md(),
          _Entry._heldByRemoval(
            (context, {required held}) => HeldButton(
              buttonKey: CollectionEntryScreen.gameDetailsKey,
              label: l10n.collectionEntryGameDetails,
              outlined: true,
              onPressed: held
                  ? null
                  : () => _openOnce(() => open(context, item.gameId)),
            ),
          ),
        ],
        const BgeGap.lg(),
        _Field(
          icon: switch (entry.medium) {
            GameMedium.physical => Icons.inventory_2_outlined,
            GameMedium.digital => Icons.cloud_outlined,
          },
          text: medium,
          spoken: l10n.collectionEntryMediumSpoken(medium),
        ),
        if (rating != null)
          _Field(
            icon: Icons.star,
            text: l10n.collectionListRating(rating),
            // "7/10" read aloud is "seven slash ten".
            spoken: l10n.collectionListRatingSpoken(rating),
          )
        else
          _Field(
            icon: Icons.star_outline,
            text: l10n.addToCollectionRatingNone,
            style: muted,
          ),
        if (onOpenRatingHistory case final openRatings?) ...[
          const BgeGap.xs(),
          _Entry._heldByRemoval(
            (context, {required held}) => HeldButton(
              buttonKey: CollectionEntryScreen.ratingHistoryKey,
              label: l10n.collectionEntryRatingHistory,
              outlined: true,
              hint: entry.isLocalOnly ? l10n.ratingHistoryNotSynced : null,
              // A game not on the server has no history there yet.
              onPressed: held || entry.isLocalOnly
                  ? null
                  : () => _openOnce(
                      () => openRatings(
                        context,
                        context.read<CollectionEntryBloc>().entryId,
                      ),
                    ),
            ),
          ),
          if (entry.isLocalOnly)
            // The button says it, as its hint.
            ExcludeSemantics(
              child: Text(
                l10n.ratingHistoryNotSynced,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          const BgeGap.xs(),
        ],
        if (entry.hasFavorited)
          _Field(icon: Icons.favorite, text: l10n.collectionListFavorite),
        if (entry.playAgain ?? false)
          _Field(icon: Icons.replay, text: l10n.collectionEntryPlayAgain),
        _Field(
          icon: Icons.casino_outlined,
          text: l10n.collectionEntryPlays(plays),
          style: plays == 0 ? muted : null,
        ),
        _Field(
          icon: Icons.event_outlined,
          // The server stamps it in UTC; the user played it on their own
          // day.
          text: lastPlayed == null
              ? l10n.collectionEntryLastPlayedNever
              : l10n.collectionListLastPlayed(lastPlayed.toLocal()),
          style: lastPlayed == null ? muted : null,
        ),
        _Field(
          icon: Icons.notes,
          text: comment ?? l10n.collectionEntryNoComment,
          spoken: comment == null
              ? null
              : l10n.collectionEntryCommentSpoken(comment),
          style: comment == null ? muted : null,
        ),
        const BgeGap.lg(),
        // Last: the rows can be many, and what followed them would read as
        // part of the last one.
        _Entry._heldByRemoval(
          (context, {required held}) => CopiesSection(
            entry: entry,
            copies: copies,
            held: held,
            onOpenCopy: onOpenCopy,
            onAddCopy: onAddCopy,
            focus: _copiesFocus,
          ),
        ),
        if (corrections case final corrections?) ...[
          const BgeGap.lg(),
          _Entry._heldByRemoval(
            (context, {required held}) => PastCopiesSection(
              corrections: corrections,
              entryId: context.read<CollectionEntryBloc>().entryId,
              item: item,
              localOnly: entry.isLocalOnly,
              held: held,
              ownedHere: {
                for (final row in copies ?? const <CollectionEntryCopy>[])
                  if (!row.kept) row.copy.id,
              },
              onOpen: onOpenPastCopy,
              focusOwned: _copiesFocus.rowOrAdd,
            ),
          ),
        ],
      ],
    );
  }
}

/// One of the entry's fields: a decorative icon beside text that wraps.
class _Field extends StatelessWidget {
  const _Field({
    required this.icon,
    required this.text,
    this.spoken,
    this.style,
  });

  final IconData icon;
  final String text;

  /// What a screen reader says in place of [text], when they differ.
  final String? spoken;

  /// The text's style, when not the body's.
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: EdgeInsets.symmetric(vertical: BgeTokens.of(context).spaceXs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Unlabelled, so silent: the text says what the field is.
          Icon(icon, color: theme.colorScheme.onSurfaceVariant),
          const BgeGap.sm(axis: Axis.horizontal),
          Expanded(
            child: Text(
              text,
              semanticsLabel: spoken,
              style: style ?? theme.textTheme.bodyLarge,
            ),
          ),
        ],
      ),
    );
  }
}

/// The app bar's actions, kept to the room beside its back button.
///
/// The bar lays its actions out across its whole width, so a row of them
/// wider than the room beside the back button runs under it, and one wider
/// than the bar overflows. At 320dp and 2x text, "Removing…" beside Edit
/// can be. So the row is held to that room, and the child at [yielding]
/// gives way: its label is ellipsized rather than the row overflowing, as
/// `BgeSubmitButton`'s progress label is. Its node keeps the whole label.
/// The others keep their own width. Every child stays in place whichever
/// gives way, so none loses its state or its focus.
class _ActionsBesideBack extends StatelessWidget {
  const _ActionsBesideBack({required this.yielding, required this.children});

  /// The index of the child that gives way.
  final int yielding;

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    // The bar's leading slot is a toolbar's height wide (`AppBar`'s default
    // `leadingWidth`), inside the horizontal safe area.
    final room =
        MediaQuery.sizeOf(context).width -
        MediaQuery.paddingOf(context).horizontal -
        kToolbarHeight;

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: room),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (index, child) in children.indexed)
            // A flex of 0 lays the child out at its own width.
            Flexible(flex: index == yielding ? 1 : 0, child: child),
        ],
      ),
    );
  }
}
