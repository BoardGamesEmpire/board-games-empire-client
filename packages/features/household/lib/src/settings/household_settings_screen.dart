import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/bloc/delete_household_bloc.dart';
import 'package:household/src/bloc/delete_household_state.dart';
import 'package:household/src/bloc/household_detail_bloc.dart';
import 'package:household/src/bloc/household_detail_event.dart';
import 'package:household/src/bloc/household_detail_state.dart';
import 'package:household/src/bloc/leave_household_bloc.dart';
import 'package:household/src/bloc/leave_household_state.dart';
import 'package:household/src/members/delete_message.dart';
import 'package:household/src/members/leave_message.dart';
import 'package:household/src/permissions/household_actions.dart';
import 'package:household/src/screens/household_detail_screen.dart';
import 'package:household/src/settings/household_delete_row.dart';
import 'package:household/src/settings/household_departures.dart';
import 'package:household/src/settings/household_exit_outcome.dart';
import 'package:household/src/settings/household_invites_entry.dart';
import 'package:household/src/settings/household_leave_row.dart';
import 'package:household/src/settings/household_restorer.dart';
import 'package:household/src/widgets/household_message_pages.dart';
import 'package:hydration/hydration.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// A household's settings (#1272): what the household screen,
/// [HouseholdDetailScreen], leaves out to keep to its members, its events and
/// its games.
///
/// Decoupled from DI like the household screen: the caller resolves the
/// user-session [HouseholdRepository], the optional hydration stream and the
/// per-server clients, and passes them in; the screen owns its blocs. It
/// reads the household and the viewer's role through a [HouseholdDetailBloc]
/// of its own, so it has its own loading, error and not-found pages. A
/// household that goes while it is open, deleted by a co-owner say, turns it
/// into the not-found page, and nothing is held.
///
/// ## What it holds
///
/// Top to bottom, each under the role table's rules (#483), and none of them
/// for a household the server does not know yet (`isLocalOnly`), whose id it
/// would not recognise:
///
/// - **Edit household**, to its owners and admins, where the composition
///   passes [onEdit]. It opens the edit form (#476), whose edit is sent
///   straight to the server and its answer cached.
/// - **Invites.** To its owners and admins, the entry to the household's
///   invites, with how many await approval (#455, #489), where the
///   composition passes [invites] and [onOpenInvites]. Invites are read from
///   the server and never queued. To a member, an Invite row in the entry's
///   place when the household's member invite policy lets members invite
///   (#569), where the composition passes [onInvite]. It opens the send form,
///   since a member can't read the household's invites.
/// - **Your sharing** (#493), to every member, guests included, where the
///   composition passes a [sharingSection]: a heading and the section the
///   composition builds for this household, the viewer's own collection
///   sharing and excluded games.
/// - **The Danger zone**, a [BgeDangerZone] that ends the page, with Leave
///   and then Delete in it. It is left out when it would hold nothing.
///
/// ## Leaving (#479)
///
/// The Danger zone holds a Leave row, in the error colour, offered to every
/// role the role table gives `leave` (#483). It is left out where the
/// composition passes no [members] client, and where it passes neither
/// [departures] nor [onBack], since the screen has to go once the person has
/// left.
///
/// An owner who is the household's last is shown it disabled, with the
/// reason as its second line: with others in it, to make one of them the
/// owner first, which Make owner on their row on the household screen does
/// (#478), and alone, that they are the only member and can delete the
/// household instead, which the next row does (#477). That reason comes
/// before the online-only one, since coming back online would not lift it.
/// Otherwise the row is disabled while offline, as every direct write is
/// (#49), and while a delete is on its way. The row is one tile in every
/// state, so the connection coming and going changes only its online-only
/// note.
///
/// It asks first, then sends the request straight to the server, never
/// queued. While the request is on its way the row stays enabled and inert,
/// so it keeps focus (#607), and says it is leaving. That comes before both
/// reasons: whatever the roster or the connection does meanwhile, the answer
/// settles the row. Once the server says yes, the page is held: it goes on
/// drawing the household as it last was, rather than the not-found page the
/// membership gate turns it into, so nothing flashes on the way out. Then
/// the screen goes, and a snack bar says the person left. A refusal or a
/// failure stays on the page, in a banner directly above the row until
/// dismissed.
///
/// A failure can leave the row disabled: offline by the time it lands, or
/// the last owner once a co-owner has gone, while the request was on its way
/// or with the refresh a refusal starts. A disabled row can't hold focus, so
/// while a failure shows, focus that was on it moves to the banner's Dismiss,
/// unless the user has moved it meanwhile (#479). Pressing that Dismiss sends
/// focus back to the row, or to the Danger zone's heading while the row is
/// still disabled (#742). With no failure, the row disabled keeps the user's
/// place (#741). The row's own doc has the details.
///
/// ## Deleting (#477)
///
/// After Leave, the Danger zone holds a Delete row, in the error colour,
/// offered where the role table gives `delete`, which is to owners (#483).
/// It is left out where the composition passes no [households] client or no
/// [onMembershipChanged], and, as Leave is, where it passes neither
/// [departures] nor [onBack].
///
/// It is the Leave row's kind of row, and its rules are Leave's: disabled
/// while offline (#49) and while a leave is on its way, so the two never
/// race, parking focus when disabled under it (#741), and enabled and inert,
/// keeping focus, while its own request is on its way (#607). Its
/// confirmation is titled with the household's name, says that everyone in
/// it loses it, that its pending invites are cancelled and that owners can
/// usually restore it for 30 days, and opens with the focus on Cancel. The
/// request goes straight to the server, never queued (#122). Once the server
/// says yes, the screen holds, says and goes as for a leave, and the snack
/// bar reads "Deleted ‹name›", with an Undo that restores the household
/// through the session's [restorer] (#413). The Undo is left out where the
/// answer gives no restore window it can read: a staff delete, a delete by
/// an owner the server's operator denied the restore, or a window absent or
/// not a time. It is left out too where the composition passes no
/// [restorer].
///
/// A refusal or a failure shows in a banner directly above the row, with
/// Leave's focus rules (#742). A refusal starts a refresh, which can take the
/// viewer's ownership away, as a co-owner who changed their role makes the
/// server refuse: the row then stays, disabled, under its banner until it is
/// dismissed, rather than going with the banner and the focus.
///
/// ## How the screen goes (#1272)
///
/// The household screen is beneath this one, and both go once the person has
/// left or deleted the household. With the session's [departures], this
/// screen holds the household there once the server says yes, so the
/// household screen draws it as it was too, and departs it once the cache is
/// written: the household screen then pops both. This screen never calls
/// [onBack] after a leave or a delete then. The hold is made while the route
/// is still up, whatever is open over it, and let go by the time the screen
/// has gone when Back takes it away before the cache write is done. Without
/// [departures], [onBack] takes this screen away, after anything open over
/// it.
///
/// ## A leave or a delete the user walks away from (#464)
///
/// The screen holds the leave's and the delete's blocs, not a
/// `BlocProvider`, so a request the user walks away from still ends. Gone
/// while one is on its way, the screen keeps the bloc until the answer
/// lands, says it in a snack bar over the page the user went to, that they
/// left or deleted the household, with the delete's Undo, or, since the
/// banner went with the page, why they didn't, and then closes it, through
/// `closeWhenSettled`. An answer that lands while the route is still on its
/// way out is said the same way, and departs nothing. That late answer never
/// calls [onBack]: the user has already gone. No answer is said once
/// [session] has ended, whether the screen is gone or still leaving: it is no
/// news to whoever signs in next (#694). The bloc closes either way.
///
/// ## Not-found is an answer, not an error
///
/// As on the household screen: an id the current user cannot read renders
/// the not-found page, and so does the literal id `create`, without asking
/// the repository. Its button says it goes back to the households, and the
/// household screen beneath would only show the same page, so it is
/// [onBackToHouseholds], which takes both away, or [onBack] without one.
class HouseholdSettingsScreen extends StatelessWidget {
  const HouseholdSettingsScreen({
    required this.householdId,
    required this.repository,
    required this.session,
    this.hydration,
    this.onBack,
    this.onBackToHouseholds,
    this.onRetry,
    this.departures,
    this.invites,
    this.onOpenInvites,
    this.onEdit,
    this.onInvite,
    this.sharingSection,
    this.members,
    this.onMembershipChanged,
    this.households,
    this.restorer,
    this.isOnline,
    super.key,
  });

  /// Key on the Edit household row (#476).
  static const Key editKey = Key('household_settings.edit');

  /// Key on the entry to the household's invites (#455).
  static const Key invitesKey = Key('household_settings.invites');

  /// Key on a member's Invite row (#569).
  static const Key inviteKey = Key('household_settings.invite');

  /// Key on the Your sharing heading (#493).
  static const Key sharingHeadingKey = Key(
    'household_settings.sharing_heading',
  );

  /// Key on the Danger zone, which holds Leave and Delete.
  static const Key dangerZoneKey = Key('household_settings.danger_zone');

  /// Key on the Leave row (#479).
  static const Key leaveKey = Key('household_settings.leave');

  /// Key on the leave dialog's confirm button (#479).
  static const Key leaveConfirmKey = Key('household_settings.leave_confirm');

  /// Key on the banner saying why the last request to leave did not go
  /// through (#479).
  static const Key leaveFailureKey = Key('household_settings.leave_failure');

  /// Key on the Delete row (#477).
  static const Key deleteKey = Key('household_settings.delete');

  /// Key on the delete dialog's confirm button (#477).
  static const Key deleteConfirmKey = Key('household_settings.delete_confirm');

  /// Key on the banner saying why the last request to delete did not go
  /// through (#477).
  static const Key deleteFailureKey = Key('household_settings.delete_failure');

  /// Key on the Undo of the snack bar that says the household was deleted
  /// (#413).
  static const Key undoKey = Key('household_settings.undo');

  /// The household whose settings these are. A literal `create` never
  /// reaches the repository — see the class doc.
  final String householdId;

  /// The user-session household repository.
  final HouseholdRepository repository;

  /// The user session this screen was opened in, from the same container as
  /// [repository], [members] and [households]. A leave or a delete that
  /// settles after the screen is gone is said only while it is live (#694).
  final SessionLease session;

  /// What the hydrate is doing, when this composition runs one. Null reads
  /// as settled rather than as forever-loading (#269).
  final Stream<Hydration>? hydration;

  /// Leaves the screen from the not-found page, as that page's primary
  /// action. Null offers no such button.
  ///
  /// Also how the screen goes once the person has left or deleted the
  /// household, where the composition passes no [departures], but not when
  /// the answer lands once the user has left the screen (#464).
  ///
  /// Called with this screen's own context.
  final void Function(BuildContext context)? onBack;

  /// The not-found page's button, Back to households: takes this screen and
  /// the household screen beneath it away, to the list. The household screen
  /// would only show the same not-found page. Null leaves the button to
  /// [onBack].
  ///
  /// Called with this screen's own context.
  final void Function(BuildContext context)? onBackToHouseholds;

  /// The not-found page's button: [onBackToHouseholds], or else [onBack].
  void Function(BuildContext context)? get _notFoundBack =>
      onBackToHouseholds ?? onBack;

  /// Runs one more hydrate pass, or null where this composition has none
  /// (#300), as on the household screen.
  final Future<void> Function()? onRetry;

  /// The session's households on their way out (#1272). With them, the
  /// household screen beneath holds its drawing while a leave or a delete
  /// takes the household away, and pops this screen with itself. Null leaves
  /// the going to [onBack].
  final HouseholdDepartures? departures;

  /// The per-server invite client, for the awaiting-approval count. Null
  /// leaves the invites entry out.
  final HouseholdInviteRemoteDataSource? invites;

  /// Opens the household's invites, with this screen's context and the
  /// household's current id. The count is read again whenever this screen
  /// comes back into view. Null leaves the invites entry out.
  final void Function(BuildContext context, String householdId)? onOpenInvites;

  /// Opens the household's edit form, with this screen's context and the
  /// household's current id. Offered to its owners and admins only. Null
  /// leaves Edit out.
  final void Function(BuildContext context, String householdId)? onEdit;

  /// Opens the send-invite form, with this screen's context and the
  /// household's current id. Offered to a member whose household's policy
  /// lets members invite. Null leaves the Invite row out.
  final void Function(BuildContext context, String householdId)? onInvite;

  /// Builds the household's "Your sharing" section, with the household's
  /// current id (#493). Null leaves the block out.
  final HouseholdBlockBuilder? sharingSection;

  /// The per-server member client, for leaving the household (#479). Null,
  /// or a null [onMembershipChanged], leaves the Leave row out.
  final HouseholdMemberRemoteDataSource? members;

  /// Marks the household list stale and reads it again after a leave or a
  /// delete, as `refreshAfterMembershipChange` does. Null leaves the Leave
  /// and Delete rows out, as a null [members] or [households] does.
  final Future<void> Function()? onMembershipChanged;

  /// The per-server household client, for deleting the household (#477).
  /// Null, or a null [onMembershipChanged], leaves the Delete row out.
  final HouseholdRemoteDataSource? households;

  /// The session's restorer, behind the Undo on the snack bar that says the
  /// household was deleted (#413). It outlives this screen, as the Undo
  /// does. Null offers no Undo.
  final HouseholdRestorer? restorer;

  /// The reserved create segment, as on the household screen (#270).
  static const String _reservedCreateId = 'create';

  /// Whether the device has a connection, asked when the delete's Undo is
  /// pressed. Without one the Undo says that restoring needs a connection at
  /// once, rather than once the request has timed out (#413). Null counts as
  /// online.
  final bool Function()? isOnline;

  @override
  Widget build(BuildContext context) {
    // A path that resolved `create` as an id means the route table changed
    // under us. Answer it locally rather than asking the repository about
    // a household nobody can have created with that id.
    if (householdId == _reservedCreateId) {
      return HouseholdNotFoundPage(onBack: _notFoundBack);
    }

    return _HouseholdSettingsBlocs(
      // go_router keeps this page when only the id changes; the key makes a
      // new id new blocs rather than the old household under them (#466).
      key: ValueKey<String>(householdId),
      screen: this,
    );
  }
}

/// The screen's blocs for one household (#466), and what is said of a leave
/// or a delete.
///
/// The leave's and the delete's blocs are held here, so they outlive the
/// route (#464), while the detail's stays on its provider. The household's
/// name and the wording of each outcome are kept here too, so an answer that
/// lands while the screen is up and one that lands after it has gone are
/// worded in one place.
class _HouseholdSettingsBlocs extends StatefulWidget {
  const _HouseholdSettingsBlocs({required this.screen, super.key});

  final HouseholdSettingsScreen screen;

  @override
  State<_HouseholdSettingsBlocs> createState() =>
      _HouseholdSettingsBlocsState();
}

class _HouseholdSettingsBlocsState extends State<_HouseholdSettingsBlocs> {
  /// Held here rather than by a `BlocProvider`, which would close it with
  /// the route: a leave still on its way then would never say how it ended.
  /// Null without a member client and a refresh, which offers no Leave row.
  /// See [dispose].
  LeaveHouseholdBloc? _leave;

  /// Held as [_leave] is, for the same reason. Null without a household
  /// client and a refresh, which offers no Delete row.
  DeleteHouseholdBloc? _delete;

  /// The lease of the session the blocs came from, taken once, with the
  /// first build: [dispose] can't trust a later build's. Both blocs answer to
  /// it, so a build from another session makes neither (#694).
  late final SessionLease _session;

  /// The restorer behind a delete's Undo, and how to ask whether the device
  /// is online when it is pressed, taken with the delete's bloc: the Undo is
  /// pressed after the screen has gone (#413).
  HouseholdRestorer? _restorer;
  bool Function()? _isOnline;

  /// The messenger above the route, which says a bar only while [_session] is
  /// live, and this screen's strings, captured while the screen is mounted: an
  /// answer that settles after it is gone is said with them, and [dispose]
  /// can't look them up.
  late final SessionMessenger _messenger = SessionMessenger(
    sessionIsLive: () => _session.isLive,
    sessionEnded: () => _session.ended,
  );
  late HouseholdLocalizations _l10n;

  /// The household's name and server id as the page last drew them, for
  /// saying the person left or deleted it, and for its Undo. The cache may
  /// have let the household go by the time the answer is accepted, and the
  /// screen may be gone. Always set by then: Leave and Delete are offered
  /// only on a page that drew it.
  String? _name;
  String? _drawnId;

  @override
  void initState() {
    super.initState();
    _session = widget.screen.session;
    _makeBlocs();
  }

  @override
  void didUpdateWidget(_HouseholdSettingsBlocs oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Clients and a refresh that arrive later bring their rows, as a
    // provider list that grew would have.
    if (_leave == null || _delete == null) _makeBlocs();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger.attach(context);
    _l10n = HouseholdLocalizations.of(context);
  }

  @override
  void dispose() {
    // Gone with a request on its way: it settles, is said while the session
    // lives, and its bloc closes then. Otherwise the screen has already
    // shown whatever there was, and the bloc closes now.
    final leave = _leave;
    if (leave != null) {
      unawaited(
        closeWhenSettled<LeaveHouseholdState>(
          current: leave.state,
          states: leave.stream,
          underWay: (state) => state.busy,
          outcomeOf: _leaveOutcome,
          say: _messenger.say,
          close: leave.close,
        ),
      );
    }
    final delete = _delete;
    if (delete != null) {
      // `closeWhenSettled` hands `say` the words alone, and a delete's go
      // with an Undo: the state they were worded from is kept for it.
      DeleteHouseholdState? settled;
      unawaited(
        closeWhenSettled<DeleteHouseholdState>(
          current: delete.state,
          states: delete.stream,
          underWay: (state) => state.busy,
          outcomeOf: (state) => _deleteOutcome(settled = state),
          say: (message) {
            final state = settled;
            _messenger.say(
              message,
              action: state == null ? null : _undoFor(state),
            );
          },
          close: delete.close,
        ),
      );
    }
    super.dispose();
  }

  /// Both or neither: without the refresh, a 404 would leave the member on
  /// the list, and the banners that say the household is being read again
  /// would be wrong.
  ({HouseholdMemberRemoteDataSource remote, Future<void> Function() onChanged})?
  get _memberActions => switch ((
    widget.screen.members,
    widget.screen.onMembershipChanged,
  )) {
    (final remote?, final onChanged?) => (remote: remote, onChanged: onChanged),
    _ => null,
  };

  /// Both or neither, as [_memberActions]: a delete is followed by a refresh,
  /// which takes the household off the list.
  ({HouseholdRemoteDataSource remote, Future<void> Function() onChanged})?
  get _householdActions => switch ((
    widget.screen.households,
    widget.screen.onMembershipChanged,
  )) {
    (final remote?, final onChanged?) => (remote: remote, onChanged: onChanged),
    _ => null,
  };

  /// Makes the leave's and the delete's blocs from this build's clients, any
  /// not yet made, or none without them.
  ///
  /// None either from a build of another session than [_session]'s: its
  /// clients are that session's, and an outcome would be said, or kept
  /// back, by the wrong lease.
  void _makeBlocs() {
    final screen = widget.screen;
    if (!identical(screen.session, _session)) return;
    final members = _memberActions;
    if (_leave == null && members != null) {
      final leave = _leave = LeaveHouseholdBloc(
        remote: members.remote,
        repository: screen.repository,
        onChanged: members.onChanged,
      );
      _followExit(leave, (state) => state.requested, screen.departures);
    }
    final households = _householdActions;
    if (_delete == null && households != null) {
      _restorer = screen.restorer;
      _isOnline = screen.isOnline;
      final delete = _delete = DeleteHouseholdBloc(
        remote: households.remote,
        repository: screen.repository,
        onChanged: households.onChanged,
      );
      _followExit(delete, (state) => state.requested, screen.departures);
    }
  }

  /// Tells [departures] while a request of [bloc]'s is on its way, under the
  /// household's id as the page drew it when the request went. A settings
  /// screen opened again for the household reads it and disables both of
  /// its rows (#477). Followed until the bloc closes, which may be after
  /// this screen has gone (#464), so the count always comes down.
  void _followExit<S>(
    BlocBase<S> bloc,
    bool Function(S state) requested,
    HouseholdDepartures? departures,
  ) {
    if (departures == null) return;
    String? exiting;
    void end() {
      final id = exiting;
      if (id == null) return;
      exiting = null;
      departures.endExit(id);
    }

    bloc.stream.listen(
      (state) {
        if (!requested(state)) return end();
        final id = _drawnId;
        if (exiting != null || id == null) return;
        exiting = id;
        departures.startExit(id);
      },
      onDone: end,
    );
  }

  /// Keeps the household's name and id from a page drawn, while not held.
  void _remember(HouseholdDetailState state) {
    if (state is HouseholdDetailReady) {
      _name = state.household.name;
      _drawnId = state.household.id;
    }
  }

  /// Says [state]'s outcome in a snack bar on the messenger above the route,
  /// so it shows on the page beneath once the screen goes. Nothing when it
  /// has none to say, or [_messenger] holds it back.
  void _sayLeave(LeaveHouseholdState state) =>
      _messenger.say(_leaveOutcome(state));

  /// As [_sayLeave], with the delete's Undo when it has one.
  void _sayDelete(DeleteHouseholdState state) =>
      _messenger.say(_deleteOutcome(state), action: _undoFor(state));

  /// What a snack bar says of a leave: that the person left the household,
  /// or why they didn't, as the banner above the Leave row words it. While
  /// the screen is up only the first is asked for, since a failure is the
  /// banner's to show; once the user has left it, either is (#464).
  String? _leaveOutcome(LeaveHouseholdState state) {
    if (state.phase == LeavePhase.left) {
      final name = _name;
      return name == null ? null : _l10n.householdLeaveDone(name);
    }
    final failure = state.failure;
    return failure == null ? null : leaveFailureMessage(_l10n, failure);
  }

  /// What a snack bar says of a delete, as [_leaveOutcome] does of a leave:
  /// "Deleted ‹name›", or why it didn't go through.
  String? _deleteOutcome(DeleteHouseholdState state) {
    if (state.phase == DeletePhase.deleted) {
      final name = _name;
      return name == null ? null : _l10n.householdDeleteDone(name);
    }
    final failure = state.failure;
    return failure == null ? null : deleteFailureMessage(_l10n, failure);
  }

  /// The Undo on "Deleted ‹name›" (#413): offered once the household is
  /// deleted, while the server gives a window to restore it in and there is
  /// a restorer. A null window is a delete with no undo: a staff delete, an
  /// owner denied the restore, or an answer with no window it could read.
  ///
  /// Everything it needs is taken now, from the delete, not the cache, which
  /// may have dropped the household by the time it is pressed (#413), and
  /// not from this screen, which may have gone. The restorer says nothing
  /// once the session has ended, and nor does the messenger.
  SnackBarAction? _undoFor(DeleteHouseholdState state) {
    final restorer = _restorer;
    final id = _drawnId;
    final name = _name;
    if (state.phase != DeletePhase.deleted ||
        state.restorableUntil == null ||
        restorer == null ||
        id == null ||
        name == null) {
      return null;
    }
    final messenger = _messenger;
    final l10n = _l10n;
    final isOnline = _isOnline;
    return SnackBarAction(
      key: HouseholdSettingsScreen.undoKey,
      label: l10n.householdUndo,
      onPressed: () => unawaited(
        restorer
            .restore(id, online: isOnline?.call() ?? true)
            .then(
              (result) =>
                  messenger.say(restoreOutcomeMessage(l10n, result, name)),
            ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screen = widget.screen;
    // Both or neither: a bloc is made once there is its client and the
    // refresh, and a later build without them offers no row.
    final leave = _memberActions == null ? null : _leave;
    final delete = _householdActions == null ? null : _delete;
    final departures = screen.departures;
    final back = screen.onBack;
    // Each is offered only with a way to go once the person is out.
    final canGo = departures != null || back != null;
    final offersLeave = leave != null && canGo;
    final offersDelete = delete != null && canGo;
    final exits = <HouseholdExit<Object>>[
      if (offersLeave)
        HouseholdExit<LeaveHouseholdState>(
          bloc: leave,
          accepted: (state) => state.accepted,
          busy: (state) => state.busy,
          done: (state) => state.phase == LeavePhase.left,
          say: _sayLeave,
        ),
      if (offersDelete)
        HouseholdExit<DeleteHouseholdState>(
          bloc: delete,
          accepted: (state) => state.accepted,
          busy: (state) => state.busy,
          done: (state) => state.phase == DeletePhase.deleted,
          say: _sayDelete,
        ),
    ];

    final view = _HouseholdSettingsView(
      onBack: back,
      onNotFoundBack: screen._notFoundBack,
      canRetry: screen.onRetry != null,
      invites: screen.invites,
      onOpenInvites: screen.onOpenInvites,
      onEdit: screen.onEdit,
      onInvite: screen.onInvite,
      sharingSection: screen.sharingSection,
      offersLeave: offersLeave,
      offersDelete: offersDelete,
      departures: departures,
      held: () => isHouseholdHeld(exits),
    );

    return MultiBlocProvider(
      providers: [
        BlocProvider<HouseholdDetailBloc>(
          create: (_) => HouseholdDetailBloc(
            householdId: screen.householdId,
            repository: screen.repository,
            hydration: screen.hydration,
            onRetry: screen.onRetry,
          ),
        ),
        if (leave != null) BlocProvider<LeaveHouseholdBloc>.value(value: leave),
        if (delete != null)
          BlocProvider<DeleteHouseholdBloc>.value(value: delete),
      ],
      child: exits.isEmpty
          ? view
          : HouseholdExitOutcome(
              householdId: screen.householdId,
              exits: exits,
              departures: departures,
              onBack: back,
              onDrawn: _remember,
              child: view,
            ),
    );
  }
}

class _HouseholdSettingsView extends StatelessWidget {
  const _HouseholdSettingsView({
    required this.offersLeave,
    required this.offersDelete,
    required this.held,
    this.departures,
    this.onBack,
    this.onNotFoundBack,
    this.canRetry = false,
    this.invites,
    this.onOpenInvites,
    this.onEdit,
    this.onInvite,
    this.sharingSection,
  });

  final void Function(BuildContext context)? onBack;

  /// The not-found page's button, as the screen's class doc says.
  final void Function(BuildContext context)? onNotFoundBack;

  /// Whether this composition can re-run the drain at all (#300).
  final bool canRetry;

  final HouseholdInviteRemoteDataSource? invites;
  final void Function(BuildContext context, String householdId)? onOpenInvites;
  final void Function(BuildContext context, String householdId)? onEdit;
  final void Function(BuildContext context, String householdId)? onInvite;
  final HouseholdBlockBuilder? sharingSection;

  /// Whether Leave is offered: a [LeaveHouseholdBloc] is provided above, and
  /// the screen has a way to go once the person has left.
  final bool offersLeave;

  /// Whether Delete is offered: a [DeleteHouseholdBloc] is provided above,
  /// and the screen has a way to go once the household is deleted.
  final bool offersDelete;

  /// Whether the page is held (#479), as [isHouseholdHeld] says.
  final bool Function() held;

  /// The session's departures, which say whether a Leave or a Delete is on
  /// its way from a settings screen that has gone.
  final HouseholdDepartures? departures;

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);

    return BlocBuilder<HouseholdDetailBloc, HouseholdDetailState>(
      // The hold (#479). The builder keeps the last state it was given, so
      // a rebuild from above draws the held page too.
      buildWhen: (_, _) => !held(),
      builder: (context, state) {
        return switch (state) {
          HouseholdDetailLoading() => HouseholdMessagePage(
            title: l10n.householdSettingsTitle,
            child: BgeLoadingState(label: l10n.householdDetailLoading),
          ),
          // Nothing else to show, so the failure is the screen, with a
          // retry: another pass where this composition has one and a pass
          // can clear the failure, and otherwise the way back
          // (STYLE_GUIDE §4).
          HouseholdDetailError(:final refreshing, :final recoverable) =>
            HouseholdMessagePage(
              title: l10n.householdSettingsTitle,
              child: canRetry && recoverable
                  ? BgeErrorState(
                      icon: Icons.error_outline,
                      title: l10n.householdDetailError,
                      body: l10n.householdSettingsReadFailedBody,
                      retryLabel: l10n.householdRefreshRetry,
                      retrying: refreshing,
                      retryProgressLabel: l10n.householdRefreshInProgress,
                      onRetry: () => context.read<HouseholdDetailBloc>().add(
                        const HouseholdDetailRetryRequested(),
                      ),
                    )
                  : BgeErrorState(
                      icon: Icons.error_outline,
                      title: l10n.householdDetailError,
                      body: l10n.householdSettingsReadFailedBody,
                      retryLabel: l10n.householdSettingsBack,
                      onRetry: () => switch (onBack) {
                        final back? => back(context),
                        null => Navigator.of(context).maybePop(),
                      },
                    ),
            ),
          HouseholdDetailNotFound(:final refreshFailed, :final refreshing) =>
            HouseholdNotFoundPage(
              onBack: onNotFoundBack,
              refreshFailed: refreshFailed,
              refreshing: refreshing,
              canRetry: canRetry,
            ),
          HouseholdDetailReady() => _SettingsPage(
            state: state,
            canRetry: canRetry,
            invites: invites,
            onOpenInvites: onOpenInvites,
            onEdit: onEdit,
            onInvite: onInvite,
            sharingSection: sharingSection,
            leave: offersLeave ? context.read<LeaveHouseholdBloc>() : null,
            delete: offersDelete ? context.read<DeleteHouseholdBloc>() : null,
            departures: departures,
          ),
        };
      },
    );
  }
}

/// The settings of a household the page can draw.
class _SettingsPage extends StatefulWidget {
  const _SettingsPage({
    required this.state,
    this.leave,
    this.delete,
    this.departures,
    this.canRetry = false,
    this.invites,
    this.onOpenInvites,
    this.onEdit,
    this.onInvite,
    this.sharingSection,
  });

  final HouseholdDetailReady state;

  /// Whether a retry can be offered — see [HouseholdSettingsScreen.onRetry].
  final bool canRetry;

  final HouseholdInviteRemoteDataSource? invites;
  final void Function(BuildContext context, String householdId)? onOpenInvites;
  final void Function(BuildContext context, String householdId)? onEdit;
  final void Function(BuildContext context, String householdId)? onInvite;
  final HouseholdBlockBuilder? sharingSection;

  /// The leave's bloc where Leave is offered — see
  /// [_HouseholdSettingsView.offersLeave] — and otherwise null.
  final LeaveHouseholdBloc? leave;

  /// The delete's bloc where Delete is offered — see
  /// [_HouseholdSettingsView.offersDelete] — and otherwise null.
  final DeleteHouseholdBloc? delete;

  /// See [_HouseholdSettingsView.departures].
  final HouseholdDepartures? departures;

  @override
  State<_SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<_SettingsPage> {
  /// On the Danger zone's heading, the last heading above the Leave and
  /// Delete rows, where a failure banner's Dismiss hands focus while its row
  /// can't take it (#742). It is no Tab stop.
  final FocusNode _dangerHeading = FocusNode(
    debugLabel: 'household danger zone heading',
    skipTraversal: true,
  );

  @override
  void dispose() {
    _dangerHeading.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final state = widget.state;

    return BgePage(
      title: Text(l10n.householdSettingsTitle),
      width: BgePageWidth.pane,
      // Drawn again as Leave or Delete goes and answers, here or from a
      // settings screen that has gone, since each row's place and whether it
      // is enabled follow the other's.
      child: _followingExits(
        widget.departures,
        () => _following<LeaveHouseholdState>(
          widget.leave,
          (leave) => _following<DeleteHouseholdState>(
            widget.delete,
            (delete) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (state.refreshFailed || state.refreshing) ...[
                  householdRefreshBanner(
                    context,
                    canRetry: widget.canRetry,
                    refreshing: state.refreshing,
                  ),
                  const BgeGap.md(),
                ],
                for (final (index, block) in _blocks(
                  context,
                  leave: leave,
                  delete: delete,
                ).indexed) ...[
                  if (index > 0) const BgeGap.lg(),
                  block,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Builds again as a request of the household's starts or ends, as
  /// [departures] tell it, or once where there are none.
  /// Whether there are doesn't change while the page is up.
  static Widget _followingExits(
    HouseholdDepartures? departures,
    Widget Function() builder,
  ) => departures == null
      ? builder()
      : ListenableBuilder(
          listenable: departures.exits,
          builder: (_, _) => builder(),
        );

  /// Builds with [bloc]'s state as it changes, or with null where there is
  /// none. Whether there is one doesn't change while the page is up, so the
  /// page keeps its elements.
  static Widget _following<S>(
    StateStreamable<S>? bloc,
    Widget Function(S? state) builder,
  ) => bloc == null
      ? builder(null)
      : BlocBuilder<StateStreamable<S>, S>(
          bloc: bloc,
          builder: (_, state) => builder(state),
        );

  /// The page's blocks, top to bottom, as the class doc of
  /// [HouseholdSettingsScreen] lists them. [leave] and [delete] are the
  /// rows' states, null where the row is not offered.
  List<Widget> _blocks(
    BuildContext context, {
    required LeaveHouseholdState? leave,
    required DeleteHouseholdState? delete,
  }) {
    final l10n = HouseholdLocalizations.of(context);
    final state = widget.state;
    final household = state.household;
    final id = household.id;
    final invites = widget.invites;
    final openInvites = widget.onOpenInvites;
    final edit = widget.onEdit;
    final invite = widget.onInvite;
    final sharingSection = widget.sharingSection;
    // Empty for a household the server does not know yet, so none of the
    // blocks below is offered for one.
    final actions = householdActionsFor(household, state.role);

    // One way out at a time: a request on its way disables the other row.
    final leaving = leave?.requested ?? false;
    final deleting = delete?.requested ?? false;
    // And one sent from a settings screen the person went Back from, still
    // on its way, disables both (#477).
    final exitingElsewhere =
        !leaving &&
        !deleting &&
        (widget.departures?.isExiting(household.id) ?? false);
    final showsLeave = leave != null && actions.contains(HouseholdAction.leave);
    final mayDelete = actions.contains(HouseholdAction.delete);
    // Kept, disabled, while its own request or the banner saying how it went
    // is up, though the refresh after a refusal has taken the viewer's
    // ownership: a row that went would take its banner and the focus with
    // it.
    final showsDelete =
        delete != null && (mayDelete || deleting || delete.failure != null);

    return [
      if (edit != null && actions.contains(HouseholdAction.edit))
        BgeRowFocusRing(
          outsideSides: true,
          builder: (context, row) => ListTile(
            key: HouseholdSettingsScreen.editKey,
            focusNode: row.focusNode,
            onFocusChange: row.onFocusChange,
            focusColor: row.focusColor,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.edit_outlined),
            title: Text(l10n.householdSettingsEdit),
            trailing: const Icon(Icons.chevron_right),
            onTap: row.onTap(() => edit(context, id)),
          ),
        ),
      if (invites != null &&
          openInvites != null &&
          actions.contains(HouseholdAction.manageInvites))
        HouseholdInvitesEntry(
          // Keyed on the id, which a reconcile changes (#306): the count
          // belongs to the household the server knows by that id.
          key: ValueKey<String>(id),
          householdId: id,
          invites: invites,
          onOpen: openInvites,
          tileKey: HouseholdSettingsScreen.invitesKey,
        ),
      // In the entry's place, for a member who may invite but can't read the
      // household's invites (#569).
      if (invite != null &&
          actions.contains(HouseholdAction.sendInvite) &&
          !actions.contains(HouseholdAction.manageInvites))
        BgeRowFocusRing(
          outsideSides: true,
          builder: (context, row) => ListTile(
            key: HouseholdSettingsScreen.inviteKey,
            focusNode: row.focusNode,
            onFocusChange: row.onFocusChange,
            focusColor: row.focusColor,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.person_add_alt_1_outlined),
            title: Text(l10n.householdDetailInvite),
            trailing: const Icon(Icons.chevron_right),
            onTap: row.onTap(() => invite(context, id)),
          ),
        ),
      // Every member's own collection sharing with a household the server
      // knows, guests' too (#493).
      if (sharingSection != null && !household.isLocalOnly)
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            BgeHeading(
              key: HouseholdSettingsScreen.sharingHeadingKey,
              l10n.householdDetailSharing,
              headingLevel: 2,
            ),
            const BgeGap.xs(),
            // Keyed on the id, which a reconcile changes (#306), and tagged,
            // since the invites entry is keyed on the id too.
            KeyedSubtree(
              key: ValueKey<(String, String)>(('sharing', id)),
              child: sharingSection(context, id),
            ),
          ],
        ),
      // Last, after every other block: the actions that can't be taken
      // lightly.
      if (showsLeave || showsDelete)
        BgeDangerZone(
          key: HouseholdSettingsScreen.dangerZoneKey,
          title: l10n.householdSettingsDangerZone,
          headingFocus: _dangerHeading,
          children: [
            if (showsLeave)
              HouseholdLeaveRow(
                state: state,
                lastHeading: _dangerHeading,
                unavailable: deleting || exitingElsewhere,
                deleteShown: showsDelete,
              ),
            if (showsDelete)
              HouseholdDeleteRow(
                state: state,
                lastHeading: _dangerHeading,
                unavailable: leaving || !mayDelete || exitingElsewhere,
              ),
          ],
        ),
    ];
  }
}
