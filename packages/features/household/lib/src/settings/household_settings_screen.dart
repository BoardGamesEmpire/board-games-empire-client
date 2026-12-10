import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/bloc/household_detail_bloc.dart';
import 'package:household/src/bloc/household_detail_state.dart';
import 'package:household/src/bloc/leave_household_bloc.dart';
import 'package:household/src/bloc/leave_household_state.dart';
import 'package:household/src/members/leave_message.dart';
import 'package:household/src/permissions/household_actions.dart';
import 'package:household/src/screens/household_detail_screen.dart';
import 'package:household/src/settings/household_departures.dart';
import 'package:household/src/settings/household_invites_entry.dart';
import 'package:household/src/settings/household_leave_outcome.dart';
import 'package:household/src/settings/household_leave_row.dart';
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
/// - **The Danger zone**, a [BgeDangerZone] that ends the page, with Leave in
///   it. It is left out when it would hold nothing.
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
/// (#478), and alone, that they are the only member. That reason comes before
/// the online-only one, since coming back online would not lift it.
/// Otherwise the row is disabled while offline, as every direct write is
/// (#49). The row is one tile in every state, so the connection coming and
/// going changes only its online-only note.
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
/// ## How the screen goes (#1272)
///
/// The household screen is beneath this one, and both go once the person has
/// left. With the session's [departures], this screen holds the household
/// there once the server says yes, so the household screen draws it as it
/// was too, and departs it once the cache is written: the household screen
/// then pops both. This screen never calls [onBack] after a leave then. The
/// hold is made while the route is still up, whatever is open over it, and
/// let go by the time the screen has gone when Back takes it away before the
/// cache write is done. Without [departures], [onBack] takes this screen
/// away, after anything open over it.
///
/// ## A leave the user walks away from (#464)
///
/// The screen holds the leave's bloc, not a `BlocProvider`, so a leave the
/// user walks away from still ends. Gone while one is on its way, the screen
/// keeps the bloc until the answer lands, says it in a snack bar over the
/// page the user went to, that they left or, since the banner went with the
/// page, why they didn't, and then closes it, through `closeWhenSettled`. An
/// answer that lands while the route is still on its way out is said the
/// same way, and departs nothing. That late answer never calls [onBack]: the
/// user has already gone. No answer is said once [session] has ended,
/// whether the screen is gone or still leaving: it is no news to whoever
/// signs in next (#694). The bloc closes either way.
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

  /// Key on the Danger zone, which holds Leave.
  static const Key dangerZoneKey = Key('household_settings.danger_zone');

  /// Key on the Leave row (#479).
  static const Key leaveKey = Key('household_settings.leave');

  /// Key on the leave dialog's confirm button (#479).
  static const Key leaveConfirmKey = Key('household_settings.leave_confirm');

  /// Key on the banner saying why the last request to leave did not go
  /// through (#479).
  static const Key leaveFailureKey = Key('household_settings.leave_failure');

  /// The household whose settings these are. A literal `create` never
  /// reaches the repository — see the class doc.
  final String householdId;

  /// The user-session household repository.
  final HouseholdRepository repository;

  /// The user session this screen was opened in, from the same container as
  /// [repository] and [members]. A leave that settles after the screen is
  /// gone is said only while it is live (#694).
  final SessionLease session;

  /// What the hydrate is doing, when this composition runs one. Null reads
  /// as settled rather than as forever-loading (#269).
  final Stream<Hydration>? hydration;

  /// Leaves the screen from the not-found page, as that page's primary
  /// action. Null offers no such button.
  ///
  /// Also how the screen goes once the person has left the household, where
  /// the composition passes no [departures], but not when the leave lands
  /// once the user has left the screen (#464).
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
  /// household screen beneath holds its drawing while a leave takes the
  /// household away, and pops this screen with itself. Null leaves the going
  /// to [onBack].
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

  /// Marks the household list stale and reads it again after a leave, as
  /// `refreshAfterMembershipChange` does. Null leaves the Leave row out, as
  /// a null [members] does.
  final Future<void> Function()? onMembershipChanged;

  /// The reserved create segment, as on the household screen (#270).
  static const String _reservedCreateId = 'create';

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

/// The screen's blocs for one household (#466), and what is said of a leave.
///
/// The leave's bloc is held here, so it outlives the route (#464), while
/// the detail's stays on its provider. The household's name and the wording
/// of a leave's outcome are kept here too, so a leave that lands while the
/// screen is up and one that lands after it has gone are worded in one place.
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

  /// The lease of the session the leave's bloc came from: taken from the
  /// same build as its repository and member client, whenever the bloc is
  /// made, since [dispose] can't trust a later build's.
  late SessionLease _session;

  /// The messenger above the route, which says a bar only while [_session] is
  /// live, and this screen's strings, captured while the screen is mounted: a
  /// leave that settles after it is gone is said with them, and [dispose] can't
  /// look them up.
  late final SessionMessenger _messenger = SessionMessenger(
    sessionIsLive: () => _session.isLive,
    sessionEnded: () => _session.ended,
  );
  late HouseholdLocalizations _l10n;

  /// The household's name as the page last drew it, for saying the person
  /// left it. The cache may have let the household go by the time the leave
  /// is accepted, and the screen may be gone. Always set by then: Leave is
  /// offered only on a page that drew it.
  String? _name;

  @override
  void initState() {
    super.initState();
    _makeLeave();
  }

  @override
  void didUpdateWidget(_HouseholdSettingsBlocs oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A member client and a refresh that arrive later bring the Leave row,
    // as a provider list that grew would have.
    if (_leave == null) _makeLeave();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger.attach(context);
    _l10n = HouseholdLocalizations.of(context);
  }

  @override
  void dispose() {
    // Gone with a leave on its way: it settles, is said while the session
    // lives, and the bloc closes then. Otherwise the screen has already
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

  /// Makes the leave's bloc from this build's member client, or none
  /// without one, and takes this build's lease with it.
  void _makeLeave() {
    final screen = widget.screen;
    final actions = _memberActions;
    _session = screen.session;
    _leave = actions == null
        ? null
        : LeaveHouseholdBloc(
            remote: actions.remote,
            repository: screen.repository,
            onChanged: actions.onChanged,
          );
  }

  /// Keeps the household's name from a page drawn, while not held.
  void _remember(HouseholdDetailState state) {
    if (state is HouseholdDetailReady) _name = state.household.name;
  }

  /// Says [state]'s outcome in a snack bar on the messenger above the route,
  /// so it shows on the page beneath once the screen goes. Nothing when it
  /// has none to say, or [_messenger] holds it back.
  void _sayLeave(LeaveHouseholdState state) =>
      _messenger.say(_leaveOutcome(state));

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

  @override
  Widget build(BuildContext context) {
    final screen = widget.screen;
    // Both or neither: the leave's bloc is made once there is a member
    // client, and a later build without one offers no Leave.
    final leave = _memberActions == null ? null : _leave;
    final departures = screen.departures;
    final back = screen.onBack;
    // Leave is offered only with a way to go once the person has left.
    final offersLeave = leave != null && (departures != null || back != null);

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
      ],
      child: !offersLeave
          ? view
          : HouseholdLeaveOutcome(
              householdId: screen.householdId,
              departures: departures,
              onBack: back,
              onDrawn: _remember,
              say: _sayLeave,
              child: view,
            ),
    );
  }
}

class _HouseholdSettingsView extends StatelessWidget {
  const _HouseholdSettingsView({
    required this.offersLeave,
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

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final leave = offersLeave ? context.read<LeaveHouseholdBloc>() : null;

    return BlocBuilder<HouseholdDetailBloc, HouseholdDetailState>(
      // The hold (#479). The builder keeps the last state it was given, so
      // a rebuild from above draws the held page too.
      buildWhen: (_, _) => !isLeaveHeld(leave),
      builder: (context, state) {
        return switch (state) {
          HouseholdDetailLoading() => HouseholdMessagePage(
            title: l10n.householdSettingsTitle,
            child: BgeLoadingState(label: l10n.householdDetailLoading),
          ),
          HouseholdDetailError() => HouseholdMessagePage(
            title: l10n.householdSettingsTitle,
            child: BgeInlineBanner(
              tone: BgeBannerTone.error,
              message: l10n.householdDetailError,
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
            offersLeave: offersLeave,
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
    required this.offersLeave,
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

  /// Whether Leave is offered — see [_HouseholdSettingsView.offersLeave].
  final bool offersLeave;

  @override
  State<_SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<_SettingsPage> {
  /// On the Danger zone's heading, the last heading above the Leave row,
  /// where the failure banner's Dismiss hands focus while the row can't take
  /// it (#742). It is no Tab stop.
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

    final blocks = [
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
      // lightly. Leave is the only one yet.
      if (widget.offersLeave && actions.contains(HouseholdAction.leave))
        BgeDangerZone(
          key: HouseholdSettingsScreen.dangerZoneKey,
          title: l10n.householdSettingsDangerZone,
          headingFocus: _dangerHeading,
          children: [
            HouseholdLeaveRow(state: state, lastHeading: _dangerHeading),
          ],
        ),
    ];

    return BgePage(
      title: Text(l10n.householdSettingsTitle),
      width: BgePageWidth.pane,
      child: Column(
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
          for (final (index, block) in blocks.indexed) ...[
            if (index > 0) const BgeGap.lg(),
            block,
          ],
        ],
      ),
    );
  }
}
