import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/bloc/household_detail_bloc.dart';
import 'package:household/src/bloc/household_detail_state.dart';
import 'package:household/src/bloc/household_member_actions_bloc.dart';
import 'package:household/src/bloc/household_member_actions_event.dart';
import 'package:household/src/bloc/household_member_actions_state.dart';
import 'package:household/src/members/member_action_message.dart';
import 'package:household/src/permissions/household_actions.dart';
import 'package:household/src/screens/reserved_household_ids.dart';
import 'package:household/src/settings/household_departures.dart';
import 'package:household/src/sync/household_hydration_status.dart';
import 'package:household/src/widgets/awaiting_approval_count.dart';
import 'package:household/src/widgets/household_action_widgets.dart';
import 'package:household/src/widgets/household_message_pages.dart';
import 'package:household/src/widgets/household_reach_copy.dart';
import 'package:household/src/widgets/household_role_label.dart';
import 'package:hydration/hydration.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// Builds a block of a household's screens for the household [householdId],
/// its current id, with the screen's [context]: the events section (#503)
/// or the Games entry (#492) of the household screen, or the "Your sharing"
/// section of the household settings screen (#493). The composition
/// supplies each, or null to leave the block out.
typedef HouseholdBlockBuilder = Widget Function(
  BuildContext context,
  String householdId,
);

/// One household (#270): its name, its description, who is in it, what the
/// current user is in it, its events and its games.
///
/// Decoupled from DI like the list and create screens: the caller resolves
/// the user-session [HouseholdRepository] and the optional
/// [HouseholdHydrationStatus] stream and passes them in; the screen owns
/// its bloc.
///
/// ## The roster (#304)
///
/// The member count heads a list of the members: each one's name over their
/// role, by role and then by name, with the user's own row marked. A name
/// is the member's display name, else their username, which every account
/// has. A row no hydrate has named still renders, so the list is as long as
/// the count: the user's own reads "You", as on a household just created
/// here, and anyone else's reads as their role alone, or "Member" with none.
///
/// ## A member's menu (#480, #478)
///
/// To its owners and admins, a row offers a menu beside the member's name:
/// change their role, remove them, or make them owner, as the role table
/// allows the viewer on that member (#483). An admin acts only on members
/// and guests and makes no one owner, nobody acts on their own row, and on
/// another owner, an owner may only remove them. Make owner hands the
/// household over and leaves the viewer an admin, so it asks first, as
/// Remove does. Each is sent straight to the server and never queued, and
/// how it went shows in a banner under the member count until dismissed.
///
/// The menu is left out for a household the server does not know yet
/// (`isLocalOnly`), and where the composition passes no [members] client.
///
/// ## Where focus goes after a member's menu goes (#478)
///
/// An action can take away the menu it was chosen from: after a transfer
/// the viewer has no actions on the new owner, and after a removal the row
/// goes. Focus that was on it moves to the outcome banner's Dismiss, or,
/// with no outcome to show, to the member count. It moves only while the
/// page draws a roster, and not if the user has moved it meanwhile. The
/// roster's own doc has the details. Pressing that Dismiss sends focus to
/// the member count in turn (#742).
///
/// ## Events (#503)
///
/// Where the composition passes an [eventsSection], a household the server
/// knows shows an Events block to every role, guests included: a heading,
/// the section the composition builds for this household, and under it the
/// New event row, after the Games entry where there is one. The household
/// package doesn't depend on the events package, so the section arrives as
/// a builder. It is left out for a household the server does not know yet,
/// and where the composition passes none; the New event row then stays,
/// after the Games entry or the viewer's role.
///
/// The New event row (#499) goes to an owner, an admin or a member, as the
/// role table allows (#483). It opens the form for creating an event with
/// this household picked. A guest lacks `create:event:household`, so the row
/// is left out for a guest, and for a role this app does not recognise. It
/// is left out for a household the server does not know yet, whose id it
/// would not recognise, and where the composition passes no [onNewEvent].
///
/// ## Games (#492)
///
/// Where the composition passes a [gamesEntry], a household the server knows
/// shows its Games entry to every role, guests included: the row the
/// composition builds for this household, under the events block and before
/// the New event row. It opens the household's game pool, and showing it
/// reads that game pool, as the events block reads the household's events.
/// It is left out for a household the server does not know yet, which has
/// no game pool, and where the composition passes none.
///
/// ## Everything else is on the settings screen (#1272)
///
/// Edit (#476), the household's invites and the member's Invite row (#455,
/// #569), "Your sharing" (#493), Leave (#479) and Delete (#477) are on the
/// household settings screen. A settings button in the app bar opens it, for
/// every role. It is left out for a household the server does not know yet,
/// which has none of those actions, and where the composition passes no
/// [onOpenSettings].
///
/// To its owners and admins, the button shows how many invites await
/// approval as a badge, and says so in its name, so an approval is noticed
/// from this page (#489). The count is read from the server, never queued,
/// and again whenever this screen comes back into view and after a member
/// is removed. It is left out where the composition passes no [invites]
/// client.
///
/// ## Held, then gone, when the user leaves or deletes the household (#1272)
///
/// Leave and Delete are on the settings screen, above this one, and both go
/// once the user has left or deleted the household. The settings screen says
/// so through [departures]: while the household is held there, this page
/// goes on drawing it as it last was, rather than the not-found page the
/// cache write turns it into. Once it has departed, this screen closes
/// whatever is open over it, the settings screen included, and goes by
/// [onBack], still held until it is gone.
///
/// ## Where focus goes once it has gone (#743)
///
/// As it goes, the screen asks the page beneath for its heading
/// (`handFocusToHeadingBeneath`), whichever page that is: the household
/// list, or the invite inbox after an accepted invite's "Open household".
/// The framework would give focus back to the control that opened this
/// screen, which now opens a household the user is not in, or to nothing on
/// a page that never had focus, as the list beneath a link straight here.
/// The heading takes it once this screen's exit has finished, unless the
/// user has moved it meanwhile. Back asks for nothing: that is the user's
/// own way out, and the control they came from is theirs to come back to.
///
/// ## What this screen does not show
///
/// No opening a member's row yet (#540).
///
/// ## Not-found is an answer, not an error
///
/// An id the current user cannot read renders the not-found state, and it
/// is deliberately indistinguishable from a household that never existed
/// and from a tombstoned one — the repository merges those three cases at
/// the membership gate, and a screen cannot un-merge them. The literal ids
/// `create` and `deleted` land here too, so a stray `/household/create` or
/// `/household/deleted` match cannot become a query.
class HouseholdDetailScreen extends StatelessWidget {
  const HouseholdDetailScreen({
    required this.householdId,
    required this.repository,
    this.hydration,
    this.onBack,
    this.onRetry,
    this.onOpenSettings,
    this.departures,
    this.invites,
    this.onNewEvent,
    this.eventsSection,
    this.gamesEntry,
    this.members,
    this.onMembershipChanged,
    super.key,
  });

  /// Key on the settings button (#1272).
  static const Key settingsKey = Key('household_detail.settings');

  /// Key on the Events heading (#503).
  static const Key eventsHeadingKey = Key('household_detail.events_heading');

  /// Key on the first-read spinner.
  static const Key loadingKey = Key('household_detail.loading');

  /// Key on the not-found surface.
  static const Key notFoundKey = Key('household_detail.not_found');

  /// Key on the not-found surface's heading, which takes focus when the page
  /// replaces one that had it (#743).
  static const Key notFoundHeadingKey = Key(
    'household_detail.not_found_heading',
  );

  /// Key on the not-found surface's return-to-list button.
  static const Key notFoundBackKey = Key('household_detail.not_found_back');

  /// Key on the refresh banner's retry button (#300). One key for both banners
  /// — the ready one and the not-found one — because it is one control on one
  /// screen, in whichever place the screen currently is.
  static const Key refreshRetryKey = Key('household_detail.refresh_retry');

  /// Key on the failed-read surface.
  static const Key errorKey = Key('household_detail.error');

  /// Key on the couldn't-refresh banner.
  static const Key refreshBannerKey = Key('household_detail.refresh_banner');

  /// Key on the line that says who can see the household (#123). Absent for
  /// a reach this build doesn't know.
  static const Key reachKey = Key('household_detail.reach');

  /// Key on the line that says the household's language (#123). Absent
  /// until the household has one cached with its name.
  static const Key languageKey = Key('household_detail.language');

  /// Key on the member count, which heads the roster.
  static const Key memberCountKey = Key('household_detail.member_count');

  /// Key on a member's row in the roster, by their user id: their name over
  /// their role, which a screen reader reads as one node. The row's menu
  /// sits beside it, under [memberActionsKey].
  static Key memberKey(String userId) => Key('household_detail.member.$userId');

  /// Key on the button that opens a member's menu, by their user id.
  static Key memberActionsKey(String userId) =>
      Key('household_detail.member_actions.$userId');

  /// Key on the Change role item of the open member menu.
  static const Key changeRoleKey = Key('household_detail.change_role');

  /// Key on the Remove item of the open member menu.
  static const Key removeKey = Key('household_detail.remove');

  /// Key on the Make owner item of the open member menu (#478).
  static const Key makeOwnerKey = Key('household_detail.make_owner');

  /// Key on a role's option in the change-role dialog.
  static Key roleOptionKey(HouseholdRole role) =>
      Key('household_detail.role_option.${role.name}');

  /// Key on the change-role dialog's Save button.
  static const Key roleSaveKey = Key('household_detail.role_save');

  /// Key on the remove dialog's confirm button.
  static const Key removeConfirmKey = Key('household_detail.remove_confirm');

  /// Key on the Make owner dialog's confirm button (#478).
  static const Key makeOwnerConfirmKey = Key(
    'household_detail.make_owner_confirm',
  );

  /// Key on the banner saying how the last member action went.
  static const Key memberOutcomeKey = Key('household_detail.member_outcome');

  /// Key on that banner's Dismiss button.
  static const Key memberOutcomeDismissKey = Key(
    'household_detail.member_outcome_dismiss',
  );

  /// Key on the current user's role.
  static const Key roleKey = Key('household_detail.role');

  /// Key on the New event row.
  static const Key newEventKey = Key('household_detail.new_event');

  /// The household to show. A literal `create` or `deleted` never reaches
  /// the repository — see the class doc.
  final String householdId;

  /// The user-session household repository. Read-only here.
  final HouseholdRepository repository;

  /// What the hydrate is doing, when this composition runs one. Null reads
  /// as settled rather than as forever-loading (#269).
  final Stream<Hydration>? hydration;

  /// Returns to the household list from the not-found state, as that
  /// surface's primary action: with no household to show, leaving is the
  /// likely intent, so it is offered in the body rather than left to the
  /// app bar's back button alone. Null offers no such button.
  ///
  /// Called with this screen's own context, mirroring the list's
  /// `onCreate` — the feature package does not know the route table.
  final void Function(BuildContext context)? onBack;

  /// Runs one more hydrate pass, or null where this composition has none
  /// (#300). The same callback the list screen takes, driving the same status —
  /// this screen and that one are two views of one refresh.
  final Future<void> Function()? onRetry;

  /// Opens the household settings screen, with this screen's context and
  /// the household's current id (#1272). Offered to every role. Null leaves
  /// the settings button out.
  final void Function(BuildContext context, String householdId)? onOpenSettings;

  /// The session's households on their way out (#1272). While this
  /// household is held there the page goes on drawing it as it last was,
  /// and once it has departed the screen goes, by [onBack]. Null, and the
  /// page always draws what the cache holds.
  final HouseholdDepartures? departures;

  /// The per-server invite client, read only for the settings button's
  /// count of invites awaiting approval (#489). Null leaves the button
  /// without a badge.
  final HouseholdInviteRemoteDataSource? invites;

  /// Opens the form for a new event in this household, with this screen's
  /// context and the household's current id. Offered to an owner, an admin
  /// or a member. Null leaves the New event row out (#499).
  final void Function(BuildContext context, String householdId)? onNewEvent;

  /// Builds the household's events section, with the household's current id
  /// (#503). Null leaves the Events block out, and the New event row where it
  /// was.
  final HouseholdBlockBuilder? eventsSection;

  /// Builds the household's Games entry, with the household's current id
  /// (#492). Null leaves it out.
  final HouseholdBlockBuilder? gamesEntry;

  /// The per-server member client, for changing a member's role, removing
  /// them or making them owner (#480, #478). Null, or a null
  /// [onMembershipChanged], leaves every row without a menu.
  final HouseholdMemberRemoteDataSource? members;

  /// Marks the household list stale and reads it again after a member
  /// action, as `refreshAfterMembershipChange` does. Null leaves every row
  /// without a menu, as a null [members] does.
  final Future<void> Function()? onMembershipChanged;

  @override
  Widget build(BuildContext context) {
    // A path that resolved `create` or `deleted` as an id means the route
    // table changed under us (#270, #461). Answer it locally rather than
    // asking the repository about a household nobody can have with that id.
    if (reservedHouseholdIds.contains(householdId)) {
      return HouseholdNotFoundPage(onBack: onBack);
    }

    return _HouseholdDetailBlocs(
      // go_router keeps this page when only the id changes; the key makes a
      // new id new blocs rather than the old household under them (#466).
      key: ValueKey<String>(householdId),
      screen: this,
    );
  }
}

/// The screen's blocs for one household (#466).
class _HouseholdDetailBlocs extends StatelessWidget {
  const _HouseholdDetailBlocs({required this.screen, super.key});

  final HouseholdDetailScreen screen;

  /// Both or neither: without the refresh, a 404 would leave the member on
  /// the list, and the banners that say the household is being read again
  /// would be wrong.
  ({HouseholdMemberRemoteDataSource remote, Future<void> Function() onChanged})?
  get _memberActions => switch ((screen.members, screen.onMembershipChanged)) {
    (final remote?, final onChanged?) => (remote: remote, onChanged: onChanged),
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final actions = _memberActions;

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
        // None without a member client and a refresh, and then no row has a
        // menu.
        if (actions != null)
          BlocProvider<HouseholdMemberActionsBloc>(
            create: (_) => HouseholdMemberActionsBloc(
              remote: actions.remote,
              repository: screen.repository,
              onChanged: actions.onChanged,
            ),
          ),
      ],
      // The callbacks stay with the bloc; the view only needs to know
      // whether there is one, to decide whether to draw a control.
      child: _HouseholdDetailView(
        householdId: screen.householdId,
        onBack: screen.onBack,
        canRetry: screen.onRetry != null,
        onOpenSettings: screen.onOpenSettings,
        departures: screen.departures,
        invites: screen.invites,
        onNewEvent: screen.onNewEvent,
        eventsSection: screen.eventsSection,
        gamesEntry: screen.gamesEntry,
        hasMemberActionsBloc: actions != null,
      ),
    );
  }
}

/// Draws the household as the bloc has it, except while the session's
/// departures hold it (#1272).
///
/// ## Held on its last drawing
///
/// Leave and Delete are on the household settings screen, above this one.
/// Once the server says yes there, the cache write turns this household into
/// one the membership gate hides, and this page into the not-found one:
/// under the settings screen at first, then in view as both screens go. So
/// while the household is held, or has departed, nothing the bloc says is
/// drawn, and the roster acts on none of it.
///
/// A hold can end without a departure. The settings screen lets go as it
/// goes, where Back was pressed between the server's yes and the cache
/// write, and the page then draws what the bloc holds by now. A
/// `BlocBuilder` that skipped the states in between could not: it builds
/// again only on the next state, and there may be none. So the page keeps
/// the state it draws itself.
///
/// ## Gone on a departure
///
/// Once the household has departed, the screen closes whatever is open over
/// it, the settings screen and anything over that, and goes by
/// [_HouseholdDetailView.onBack]. It stays held all the way out, and lets
/// go of the departure only as it is disposed: let go any sooner, a refresh
/// that lands during the exit would draw the not-found page on a screen
/// still in view. With no `onBack` it has nowhere to go, so it lets go at
/// once and draws the cache again.
///
/// A departure that finds the route already on its way out pops nothing:
/// the user has gone, and a pop then would take the page beneath (#464).
/// It is let go as the screen is disposed all the same.
///
/// ## Which household
///
/// The one the screen was opened for, and the one it draws: a reconcile
/// moves a household onto the server's id while it is open (#306), and the
/// settings screen is opened with that id, so that is the one it holds.
class _HouseholdDetailView extends StatefulWidget {
  const _HouseholdDetailView({
    required this.householdId,
    this.onBack,
    this.canRetry = false,
    this.onOpenSettings,
    this.departures,
    this.invites,
    this.onNewEvent,
    this.eventsSection,
    this.gamesEntry,
    this.hasMemberActionsBloc = false,
  });

  /// The id the screen was opened with.
  final String householdId;

  final void Function(BuildContext context)? onBack;

  /// Whether this composition can re-run the drain at all (#300).
  final bool canRetry;

  final void Function(BuildContext context, String householdId)? onOpenSettings;
  final HouseholdDepartures? departures;
  final HouseholdInviteRemoteDataSource? invites;
  final void Function(BuildContext context, String householdId)? onNewEvent;

  /// Builds the household's events section, with the household's current id
  /// (#503). Null leaves the Events block out, and the New event row where it
  /// was.
  final HouseholdBlockBuilder? eventsSection;

  /// Builds the household's Games entry, with the household's current id
  /// (#492). Null leaves it out.
  final HouseholdBlockBuilder? gamesEntry;

  /// Whether a [HouseholdMemberActionsBloc] is provided above, which is
  /// whether the composition passed a member client.
  final bool hasMemberActionsBloc;

  @override
  State<_HouseholdDetailView> createState() => _HouseholdDetailViewState();
}

class _HouseholdDetailViewState extends State<_HouseholdDetailView> {
  /// The state the page draws, which the roster follows too: the bloc's,
  /// or, while the household is held, the last one before the hold.
  late final ValueNotifier<HouseholdDetailState> _drawn;

  /// Whether a departure has sent the screen away. From then on it draws
  /// nothing new and pops nothing more.
  bool _gone = false;

  /// Whether a look at the departures waits for the end of the frame.
  bool _followScheduled = false;

  @override
  void initState() {
    super.initState();
    _drawn = ValueNotifier(context.read<HouseholdDetailBloc>().state);
    widget.departures?.addListener(_onDeparturesChanged);
  }

  @override
  void didUpdateWidget(_HouseholdDetailView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.departures, oldWidget.departures)) {
      oldWidget.departures?.removeListener(_onDeparturesChanged);
      widget.departures?.addListener(_onDeparturesChanged);
    }
  }

  @override
  void dispose() {
    final departures = widget.departures?..removeListener(_onDeparturesChanged);
    // Gone, so nothing is left to hold: the departure is let go here, and
    // no sooner (see the class doc).
    if (departures != null) _letGo(departures);
    _drawn.dispose();
    super.dispose();
  }

  /// The ids the household goes by, as the class doc says.
  Set<String> get _ids => {
    widget.householdId,
    if (_drawn.value case HouseholdDetailReady(:final household)) household.id,
  };

  /// Whether the household is held or has departed.
  bool get _held {
    final departures = widget.departures;
    if (departures == null) return false;

    return _ids.any(
      (id) => departures.isHeld(id) || departures.hasDeparted(id),
    );
  }

  /// Draws [state], unless the household is held or the screen has been
  /// sent away.
  void _draw(HouseholdDetailState state) {
    if (_gone || _held) return;
    _drawn.value = state;
  }

  void _onDeparturesChanged() {
    // The settings screen lets go of its hold as it is disposed, while the
    // frame is still building, and nothing may be marked for building then.
    // So this waits for the end of that frame.
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      _followDepartures();
      return;
    }
    if (_followScheduled) return;
    _followScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _followScheduled = false;
      if (mounted) _followDepartures();
    }, debugLabel: 'HouseholdDetailScreen.followDepartures');
  }

  void _followDepartures() {
    final departures = widget.departures;
    if (_gone || departures == null) return;
    if (_ids.any(departures.hasDeparted)) {
      _go(departures);
    } else {
      // Held, and this draws nothing. Let go, and it draws what the bloc
      // holds by now.
      _draw(context.read<HouseholdDetailBloc>().state);
    }
  }

  /// Takes the screen away, with whatever is open over it.
  void _go(HouseholdDepartures departures) {
    final route = ModalRoute.of(context);
    // Already on its way out: `dispose` lets go.
    if (route != null && !route.isActive) return;

    final onBack = widget.onBack;
    // Before anything is popped, so the page draws nothing on its way out.
    _gone = onBack != null;
    if (route != null && !route.isCurrent) {
      Navigator.of(context).popUntil((above) => above == route);
    }
    if (onBack == null) {
      _letGo(departures);
    } else {
      // #743: the page beneath is asked for its heading, whichever page it
      // is. Back to the control that opened this screen would open a
      // household the user is no longer in, and a page built beneath a link
      // has no such control.
      handFocusToHeadingBeneath(context, pop: () => onBack(context));
    }
  }

  /// Ends the departure this screen was to act on.
  void _letGo(HouseholdDepartures departures) {
    for (final id in _ids) {
      if (departures.hasDeparted(id)) departures.release(id);
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<HouseholdDetailBloc, HouseholdDetailState>(
      listener: (_, state) => _draw(state),
      child: ValueListenableBuilder<HouseholdDetailState>(
        valueListenable: _drawn,
        builder: (context, state, _) => _page(context, state),
      ),
    );
  }

  Widget _page(BuildContext context, HouseholdDetailState state) {
    final l10n = HouseholdLocalizations.of(context);

    return switch (state) {
      HouseholdDetailLoading() => HouseholdMessagePage(
        title: l10n.householdListTitle,
        child: BgeLoadingState(
          key: HouseholdDetailScreen.loadingKey,
          label: l10n.householdDetailLoading,
        ),
      ),
      HouseholdDetailError() => HouseholdMessagePage(
        title: l10n.householdListTitle,
        child: BgeInlineBanner(
          key: HouseholdDetailScreen.errorKey,
          tone: BgeBannerTone.error,
          message: l10n.householdDetailError,
        ),
      ),
      HouseholdDetailNotFound(:final refreshFailed, :final refreshing) =>
        HouseholdNotFoundPage(
          onBack: widget.onBack,
          refreshFailed: refreshFailed,
          refreshing: refreshing,
          canRetry: widget.canRetry,
        ),
      HouseholdDetailReady() => _ReadyPage(
        state: state,
        drawn: _drawn,
        canRetry: widget.canRetry,
        onOpenSettings: widget.onOpenSettings,
        invites: widget.invites,
        onNewEvent: widget.onNewEvent,
        eventsSection: widget.eventsSection,
        gamesEntry: widget.gamesEntry,
        hasMemberActionsBloc: widget.hasMemberActionsBloc,
      ),
    };
  }
}

/// The household itself.
class _ReadyPage extends StatefulWidget {
  const _ReadyPage({
    required this.state,
    required this.drawn,
    this.canRetry = false,
    this.onOpenSettings,
    this.invites,
    this.onNewEvent,
    this.eventsSection,
    this.gamesEntry,
    this.hasMemberActionsBloc = false,
  });

  final HouseholdDetailReady state;

  /// Each state the page draws, [state] among them, for the roster.
  final ValueListenable<HouseholdDetailState> drawn;

  /// Whether a retry can be offered — see [HouseholdDetailScreen.onRetry].
  final bool canRetry;

  final void Function(BuildContext context, String householdId)? onOpenSettings;
  final HouseholdInviteRemoteDataSource? invites;
  final void Function(BuildContext context, String householdId)? onNewEvent;

  /// Builds the household's events section, with the household's current id
  /// (#503). Null leaves the Events block out, and the New event row where it
  /// was.
  final HouseholdBlockBuilder? eventsSection;

  /// Builds the household's Games entry, with the household's current id
  /// (#492). Null leaves it out.
  final HouseholdBlockBuilder? gamesEntry;

  /// Whether a [HouseholdMemberActionsBloc] is provided above.
  final bool hasMemberActionsBloc;

  @override
  State<_ReadyPage> createState() => _ReadyPageState();
}

class _ReadyPageState extends State<_ReadyPage> {
  /// On the member count, which the roster hands focus to. It is no Tab
  /// stop.
  final FocusNode _membersHeading = FocusNode(
    debugLabel: 'household roster heading',
    skipTraversal: true,
  );

  @override
  void dispose() {
    _membersHeading.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final theme = Theme.of(context);
    final state = widget.state;
    final description = state.household.description;
    final hasDescription = description != null && description.isNotEmpty;
    final reach = householdReachCopy(l10n, state.household.reach);
    final language = state.household.language;
    final openSettings = widget.onOpenSettings;
    final newEvent = widget.onNewEvent;
    final eventsSection = widget.eventsSection;
    final gamesEntry = widget.gamesEntry;
    final hasMemberActionsBloc = widget.hasMemberActionsBloc;
    final showsEvents = eventsSection != null && !state.household.isLocalOnly;
    // Empty for a household the server does not know yet, so the New event
    // row is not offered for one.
    final actions = householdActionsFor(state.household, state.role);

    return BgePage(
      // The household's own name, not a generic one: the title is the first
      // thing that says where you landed, and the invite deep link (#243)
      // will land here without the user having walked past the list.
      title: Text(state.household.name),
      actions: [
        // Every role, for a household the server knows (#1272).
        if (openSettings != null && !state.household.isLocalOnly)
          _SettingsButton(
            householdId: state.household.id,
            onOpen: () => openSettings(context, state.household.id),
            // Only for those who may read the household's invites: the
            // server refuses everyone else the count.
            invites: actions.contains(HouseholdAction.manageInvites)
                ? widget.invites
                : null,
            afterMemberRemoval: hasMemberActionsBloc,
          ),
      ],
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
          if (hasDescription) ...[
            Text(description, style: theme.textTheme.bodyLarge),
            const BgeGap.lg(),
          ],
          // Each its own Text, so the contrast guideline reads it (#123).
          if (reach != null) ...[
            Text(
              l10n.householdDetailReach(reach.label),
              key: HouseholdDetailScreen.reachKey,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (language == null) const BgeGap.lg() else const BgeGap.sm(),
          ],
          if (language != null) ...[
            Text(
              l10n.householdDetailLanguage(language.name),
              key: HouseholdDetailScreen.languageKey,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const BgeGap.lg(),
          ],
          _Roster(
            state: state,
            drawn: widget.drawn,
            hasMemberActionsBloc: hasMemberActionsBloc,
            headingFocus: _membersHeading,
          ),
          // Omitted entirely when there is no role to state (#270): a null
          // binding, or an identity we could not resolve. An empty "Your role"
          // label would be a question the screen asks itself.
          if (state.role != null) ...[
            const BgeGap.lg(),
            _RoleBlock(role: state.role!),
          ],
          // Every role sees the events of a household the server knows (#503).
          if (eventsSection != null && showsEvents) ...[
            const BgeGap.lg(),
            BgeHeading(
              key: HouseholdDetailScreen.eventsHeadingKey,
              l10n.householdDetailEvents,
              headingLevel: 2,
            ),
            const BgeGap.xs(),
            // Keyed on the id, which a reconcile changes (#306): the events
            // belong to the household the server knows by that id. Tagged,
            // since the Games entry in this Column is keyed on the id too.
            KeyedSubtree(
              key: ValueKey<(String, String)>(('events', state.household.id)),
              child: eventsSection(context, state.household.id),
            ),
          ],
          // Every role sees the game pool of a household the server knows
          // (#492). Keyed on the id, which a reconcile changes (#306), and
          // tagged, as the events block is.
          if (gamesEntry != null && !state.household.isLocalOnly) ...[
            const BgeGap.lg(),
            KeyedSubtree(
              key: ValueKey<(String, String)>(('games', state.household.id)),
              child: gamesEntry(context, state.household.id),
            ),
          ],
          // Under the events and the Games entry, or after the viewer's
          // role where there is neither, for an owner, an admin or a member:
          // a guest may not create an event here (#499).
          if (newEvent != null &&
              actions.contains(HouseholdAction.createEvent)) ...[
            const BgeGap.lg(),
            BgeRowFocusRing(
              outsideSides: true,
              builder: (context, row) => ListTile(
                key: HouseholdDetailScreen.newEventKey,
                focusNode: row.focusNode,
                onFocusChange: row.onFocusChange,
                focusColor: row.focusColor,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.event_outlined),
                title: Text(l10n.householdNewEvent),
                trailing: const Icon(Icons.chevron_right),
                onTap: row.onTap(() => newEvent(context, state.household.id)),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The way to the household settings screen, in the app bar (#1272).
///
/// To those who may read the household's invites, it shows how many await
/// approval as a badge, so an approval is noticed from this page (#489). The
/// count is in the button's name, and the badge's digits are drawn only: a
/// screen reader would otherwise read the number once more, with nothing to
/// say what it counts.
///
/// A standard 48dp icon button, whose badge takes no room of its own.
///
/// The count's widgets wrap the button only while there is a client, which
/// the viewer's role decides, so a role change moves the button to another
/// place in the tree. Its element moves with it under a global key, and keeps
/// the focus the user left on it.
class _SettingsButton extends StatefulWidget {
  const _SettingsButton({
    required this.householdId,
    required this.onOpen,
    required this.invites,
    required this.afterMemberRemoval,
  });

  /// The household's current id, which the count is read for.
  final String householdId;

  final VoidCallback onOpen;

  /// The invite client to read the count with, or null to show none.
  final HouseholdInviteRemoteDataSource? invites;

  /// Whether a [HouseholdMemberActionsBloc] is provided above. Removing a
  /// member revokes their invites, so the count is read again then.
  final bool afterMemberRemoval;

  @override
  State<_SettingsButton> createState() => _SettingsButtonState();
}

class _SettingsButtonState extends State<_SettingsButton> {
  final GlobalKey _buttonKey = GlobalKey(debugLabel: 'household settings');

  @override
  Widget build(BuildContext context) {
    final invites = widget.invites;
    if (invites == null) return _button(context, null);

    return AwaitingApprovalCount(
      householdId: widget.householdId,
      invites: invites,
      afterMemberRemoval: widget.afterMemberRemoval,
      builder: _button,
    );
  }

  Widget _button(BuildContext context, int? count) {
    final l10n = HouseholdLocalizations.of(context);
    final waiting = count ?? 0;

    return KeyedSubtree(
      key: _buttonKey,
      child: IconButton(
        key: HouseholdDetailScreen.settingsKey,
        tooltip: waiting > 0
            ? l10n.householdSettingsWithApprovals(waiting)
            : l10n.householdSettingsTitle,
        onPressed: widget.onOpen,
        icon: _SettingsIcon(waiting: waiting),
      ),
    );
  }
}

/// The settings icon, with how many invites await approval as a badge over
/// its top end corner, drawn as the notifications bell's is (#475).
///
/// The badge counts to 99, and shows `99+` above that, so it stays narrow.
/// It is anchored by its end and grows toward the start, and at large text
/// it scales down to the button's width: the button is the last in the app
/// bar, at the window's edge, where a badge reaching past its end would be
/// cut off. It scales down to a height too, which leaves the lower part of
/// the icon showing: at twice the text size the badge would otherwise cover
/// the icon whole, and the button would show a number and nothing to say
/// what it opens. The button's name says the count in full.
///
/// In the tertiary colours, which are for what is pending. The error ones
/// are for failures.
class _SettingsIcon extends StatelessWidget {
  const _SettingsIcon({required this.waiting});

  /// How many invites await approval. Zero draws no badge.
  final int waiting;

  /// The most the badge counts to.
  static const int _badgeCap = 99;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = BgeTokens.of(context);

    return Stack(
      clipBehavior: Clip.none,
      children: [
        const Icon(Icons.settings_outlined),
        // The icon sits in the button with room around it. The badge may use
        // part of that room, and keeps the rest clear of the button's edge.
        // It may reach down over the icon's top two thirds and no further.
        if (waiting > 0)
          PositionedDirectional(
            top: -tokens.spaceXs,
            start: -tokens.spaceSm,
            end: -tokens.spaceSm,
            child: Align(
              alignment: AlignmentDirectional.topEnd,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: tokens.spaceMd + tokens.spaceXs,
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.topEnd,
                  child: ExcludeSemantics(
                    child: Badge.count(
                      count: waiting,
                      maxCount: _badgeCap,
                      backgroundColor: scheme.tertiary,
                      textColor: scheme.onTertiary,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// The member actions a row's menu offers: every one there is (#480, #478).
const Set<HouseholdMemberAction> _menuActions = {
  HouseholdMemberAction.changeRole,
  HouseholdMemberAction.remove,
  HouseholdMemberAction.makeOwner,
};

/// What [state]'s viewer may do to [member] from the member's menu, by the
/// role table (#483). Empty leaves the row without a menu.
Set<HouseholdMemberAction> _menuActionsOn(
  HouseholdDetailReady state,
  HouseholdMember member,
) {
  // A household the server does not know yet has no member ids it issued,
  // so its rows offer nothing, as the settings button is left out (#1272).
  if (state.household.isLocalOnly) return const {};

  return householdMemberActionsFor(
    viewerRole: state.role,
    isSelf: member.userId == state.currentUserId,
    target: member,
  ).intersection(_menuActions);
}

/// The member count over the roster (#304), with each row's menu and the
/// banner saying how the last member action went (#480).
///
/// ## Where focus goes when a member's menu goes (#478)
///
/// A member action can take away the very menu it was chosen from. After a
/// transfer the viewer is an admin, with nothing to do to the new owner, and
/// after a removal the row goes. A hydrate can take a row away too. Left to
/// go with the menu, focus would fall back on whatever the page last had
/// focused, which may be anywhere on it. So when the member whose menu has
/// focus is no longer offered one, focus goes on to:
///
/// - the outcome banner's Dismiss, while an outcome shows;
/// - else, while that member's request is still on its way, the Dismiss of
///   the outcome it will show. The roster can drop the row before the bloc
///   says how the request went. Until then focus is held on the page itself,
///   so the framework's fallback can't put it on another control;
/// - else the member count, which heads the roster. It is no Tab stop: the
///   next Tab goes on from there.
///
/// Decided before the frame that takes the menu away, while it still has
/// focus, and done after that frame. Not if the user has moved focus
/// meanwhile, and only on a roster. Any other state, such as not-found,
/// leaves focus to whatever replaces the household, even while the last
/// roster is still drawn on the way out: a hand-off then would pull focus
/// off a menu still on screen.
///
/// The roster follows the states the page draws, not the bloc's. While the
/// household is held on its way out (#1272) the page draws none, so nothing
/// is handed on from a menu that is still on screen. A hold let go without
/// a departure is followed by the state the page draws then, and focus on a
/// menu that went meanwhile is handed on as above.
///
/// ## Where focus goes when the banner is dismissed (#742)
///
/// The Dismiss goes with its banner, and focus with it. Pressed with focus on
/// it, it hands focus to the member count, which is no Tab stop, after the
/// frame that takes the banner away, unless the user has moved focus
/// meanwhile. Pressed with focus elsewhere, as a touch or a screen reader's
/// tap does, it leaves focus where it is.
class _Roster extends StatefulWidget {
  const _Roster({
    required this.state,
    required this.drawn,
    required this.hasMemberActionsBloc,
    required this.headingFocus,
  });

  final HouseholdDetailReady state;

  /// Each state the page draws, [state] among them: heard before the frame
  /// that draws it, which is when a hand-off is decided.
  final ValueListenable<HouseholdDetailState> drawn;

  /// On the member count, which takes focus only when sent there: it is no
  /// Tab stop. The page owns it.
  final FocusNode headingFocus;

  /// Whether a [HouseholdMemberActionsBloc] is provided above.
  final bool hasMemberActionsBloc;

  @override
  State<_Roster> createState() => _RosterState();
}

class _RosterState extends State<_Roster> {
  FocusNode get _heading => widget.headingFocus;

  /// The outcome banner's Dismiss.
  final FocusNode _dismiss = FocusNode(debugLabel: 'household member dismiss');

  /// The node of the [Focus] around each member's menu, by member id
  /// (`HouseholdMember.id`, which the bloc's busy set holds), for as long as
  /// the member is listed.
  ///
  /// The handle on a member's menu: the button inside has its own node. This
  /// one can't take focus itself, and has it while the button does.
  final Map<String, FocusNode> _menus = {};

  /// The member whose menu went, with focus on it, while a request for them
  /// was still on its way. Focus waits for that request's outcome.
  String? _pendingHandOff;

  FocusNode _menuNode(String memberId) => _menus.putIfAbsent(
    memberId,
    () => FocusNode(debugLabel: 'household member menu $memberId'),
  );

  static bool _offersMenu(HouseholdDetailReady state, String memberId) {
    final member = state.members.where((m) => m.id == memberId).firstOrNull;
    return member != null && _menuActionsOn(state, member).isNotEmpty;
  }

  @override
  void initState() {
    super.initState();
    widget.drawn.addListener(_onDrawn);
  }

  @override
  void didUpdateWidget(_Roster oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.drawn, oldWidget.drawn)) {
      oldWidget.drawn.removeListener(_onDrawn);
      widget.drawn.addListener(_onDrawn);
    }
  }

  /// The page is about to draw another state.
  void _onDrawn() {
    // Without a member client no row has a menu, so there is nothing to hand
    // focus on from.
    if (!widget.hasMemberActionsBloc) return;
    final state = widget.drawn.value;
    // In this order: the hand-off looks for the focused menu among the
    // nodes, and a member gone takes their node with them.
    _onRosterChanged(state);
    _forgetMembersGone(state);
  }

  /// When the member whose menu has focus is no longer offered one, hands
  /// focus on, as the class doc says.
  void _onRosterChanged(HouseholdDetailState state) {
    if (state is! HouseholdDetailReady) return;
    final memberId = _menus.entries
        .where((entry) => entry.value.hasFocus)
        .firstOrNull
        ?.key;
    if (memberId == null || _offersMenu(state, memberId)) return;

    final focused = FocusManager.instance.primaryFocus;
    final drawn = widget.drawn;
    final actions = context.read<HouseholdMemberActionsBloc>();
    handFocusOnAfterFrame(
      context,
      untouched: focused,
      to: () {
        final now = drawn.value;
        // No roster now (see the class doc), or the menu is back.
        if (now is! HouseholdDetailReady || _offersMenu(now, memberId)) {
          return null;
        }
        final answered = actions.state;
        if (answered.outcome == null && answered.busy.contains(memberId)) {
          _pendingHandOff = memberId;
          // On the page itself, which counts as free, rather than wherever
          // the framework falls back to: the control the page had focused
          // before the menu.
          FocusScope.of(context, createDependency: false).requestScopeFocus();
          return null;
        }
        return answered.outcome != null ? _dismiss : _heading;
      },
    );
  }

  /// When the request a hand-off waits on ends, hands focus to the outcome
  /// it shows.
  void _onPendingAnswered(
    BuildContext context,
    HouseholdMemberActionsState state,
  ) {
    _pendingHandOff = null;
    final drawn = widget.drawn;
    final actions = context.read<HouseholdMemberActionsBloc>();
    handFocusOnAfterFrame(
      this.context,
      to: () => drawn.value is HouseholdDetailReady
          ? (actions.state.outcome != null ? _dismiss : _heading)
          : null,
    );
  }

  /// Dismisses the outcome banner. With focus on its Dismiss, hands focus
  /// to the member count after the frame that takes the banner away, as the
  /// class doc says. A press with focus elsewhere, such as a touch or a
  /// screen reader's, leaves focus where it is.
  void _dismissOutcome(BuildContext context) {
    final actions = context.read<HouseholdMemberActionsBloc>();
    if (_dismiss.hasPrimaryFocus) {
      handFocusOnAfterFrame(
        this.context,
        untouched: _dismiss,
        // Another member's answer can land before the frame, and the banner
        // then stays, with the Dismiss and its focus.
        to: () => actions.state.outcome == null ? _heading : null,
      );
    }
    actions.add(const HouseholdMemberOutcomeDismissed());
  }

  /// Disposes the nodes of members no longer listed, after the frame that
  /// takes them down: a [Focus] holds its node until then.
  void _forgetMembersGone(HouseholdDetailState state) {
    // Only a roster says who has gone. Any other state replaces this page,
    // which disposes every node with it.
    if (state is! HouseholdDetailReady) return;
    final listed = {for (final member in state.members) member.id};
    final gone = [
      for (final id in _menus.keys)
        if (!listed.contains(id)) id,
    ];
    if (gone.isEmpty) return;
    final nodes = [for (final id in gone) ?_menus.remove(id)];
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        for (final node in nodes) {
          node.dispose();
        }
      })
      ..ensureVisualUpdate();
  }

  @override
  void dispose() {
    widget.drawn.removeListener(_onDrawn);
    _dismiss.dispose();
    for (final node in _menus.values) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Without a member client no row has a menu, so there is nothing to hand
    // focus on from.
    if (!widget.hasMemberActionsBloc) return _build(context, null);

    return BlocListener<
      HouseholdMemberActionsBloc,
      HouseholdMemberActionsState
    >(
      listenWhen: (_, current) {
        final pending = _pendingHandOff;
        return pending != null && !current.busy.contains(pending);
      },
      listener: _onPendingAnswered,
      child:
          BlocBuilder<HouseholdMemberActionsBloc, HouseholdMemberActionsState>(
            builder: _build,
          ),
    );
  }

  /// [actionsState] is null where there is no member client, and then no row
  /// has a menu.
  Widget _build(
    BuildContext context,
    HouseholdMemberActionsState? actionsState,
  ) {
    final l10n = HouseholdLocalizations.of(context);
    final state = widget.state;
    final outcome = actionsState?.outcome;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Focus(
          focusNode: _heading,
          child: BgeHeading(
            key: HouseholdDetailScreen.memberCountKey,
            l10n.householdDetailMembers(state.memberCount),
            headingLevel: 2,
          ),
        ),
        const BgeGap.xs(),
        if (outcome != null) ...[
          _MemberOutcomeBanner(
            outcome: outcome,
            dismissFocus: _dismiss,
            onDismiss: () => _dismissOutcome(context),
          ),
          const BgeGap.xs(),
        ],
        for (final member in state.members)
          _MemberRow(
            key: ValueKey<String>(member.userId),
            member: member,
            isYou: member.userId == state.currentUserId,
            menu: _menuFor(member, actionsState),
          ),
      ],
    );
  }

  /// [member]'s menu, with what the role table lets the viewer do to them
  /// (#483), or null where that is nothing.
  Widget? _menuFor(
    HouseholdMember member,
    HouseholdMemberActionsState? actionsState,
  ) {
    if (actionsState == null) return null;
    final state = widget.state;
    final offered = _menuActionsOn(state, member);
    if (offered.isEmpty) return null;

    return Focus(
      focusNode: _menuNode(member.id),
      canRequestFocus: false,
      skipTraversal: true,
      includeSemantics: false,
      child: _MemberMenu(
        member: member,
        actions: offered,
        roles: assignableMemberRoles(state.role),
        busy: actionsState.busy.contains(member.id),
      ),
    );
  }
}

/// One member of the roster: their name over their role, as one semantics
/// node (#304). The role line is left out where the member has no role
/// binding, and stands in for the name of anyone else no hydrate has named:
/// "Member" over a role of member would say the same thing twice.
///
/// The member's menu, where the viewer has one, sits beside that node and
/// outside it, so a screen reader reaches it as a control of its own rather
/// than as part of the row's label (#480). Tapping the row itself does
/// nothing yet; #540 will open the member's profile there.
class _MemberRow extends StatelessWidget {
  const _MemberRow({
    required this.member,
    required this.isYou,
    this.menu,
    super.key,
  });

  final HouseholdMember member;

  /// Whether this is the current user's own row.
  final bool isYou;

  /// The member's menu, or null for none.
  final Widget? menu;

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final theme = Theme.of(context);
    final name = member.name;
    final role = member.role;
    final roleLabel = role == null ? null : householdRoleLabel(l10n, role);
    final byRoleAlone = !isYou && name == null;
    final menu = this.menu;

    final details = MergeSemantics(
      key: HouseholdDetailScreen.memberKey(member.userId),
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: BgeTokens.of(context).spaceSm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(switch ((isYou, name)) {
              (true, final name?) => l10n.householdDetailMemberYou(name),
              (true, null) => l10n.householdDetailMemberYouUnnamed,
              (false, final name?) => name,
              (false, null) => roleLabel ?? l10n.householdDetailMemberUnnamed,
            }, style: theme.textTheme.bodyLarge),
            if (roleLabel != null && !byRoleAlone)
              Text(
                roleLabel,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
      ),
    );

    // The avatar sits outside the merged node: it is decorative, and the
    // name beside it is what a screen reader reads. A "You" row takes its
    // initials from the member's own name, not the "(you)" text (#603).
    return Row(
      children: [
        BgeAvatar(
          initials: personInitials(name),
          imageUrl: member.avatarUrl,
        ),
        const BgeGap.md(axis: Axis.horizontal),
        Expanded(child: details),
        ?menu,
      ],
    );
  }
}

/// A member's menu: change their role, remove them, or make them owner, as
/// [actions] has it (#480, #478).
///
/// While a request for the member is on its way the button stays **enabled
/// and inert** rather than disabled: `ButtonStyleButton` passes
/// `canRequestFocus: enabled`, so a disabled button drops focus and a
/// keyboard or screen-reader user loses their place when they confirm an
/// action (#607). Staying enabled takes away the greyed look that was its
/// only busy cue, so it shows a spinner instead of the icon and its
/// accessible name says what is happening.
class _MemberMenu extends StatelessWidget {
  const _MemberMenu({
    required this.member,
    required this.actions,
    required this.roles,
    required this.busy,
  });

  final HouseholdMember member;

  /// What the menu offers, never empty.
  final Set<HouseholdMemberAction> actions;

  /// The roles the viewer may give, in the order the dialog lists them.
  final List<HouseholdRole> roles;

  /// A request for this member is on its way. The menu stays shut until it
  /// answers, and the button stays enabled so it keeps focus (#607).
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final name = member.name;
    final actionsLabel = name == null
        ? l10n.householdMemberActions
        : l10n.householdMemberActionsFor(name);
    final busyLabel = name == null
        ? l10n.householdMemberBusy
        : l10n.householdMemberBusyFor(name);
    // Every item is a direct write, so each waits for a connection (#49). The
    // button stays enabled, so the menu can be opened to read why.
    final online = !BgeConnectivityScope.offlineOf(context);

    return BgeOnlineOnlyMenu(
      builder: (context, menu) => MenuAnchor(
        controller: menu,
        // Left unconstrained, the panel sits in a hard-clipped box as wide as
        // its widest entry, which at 2.0 text runs past a phone's edge. Held
        // to the screen, the entries wrap instead.
        crossAxisUnconstrained: false,
        menuChildren: [
          if (actions.contains(HouseholdMemberAction.changeRole))
            MenuItemButton(
              key: HouseholdDetailScreen.changeRoleKey,
              overflowAxis: Axis.vertical,
              onPressed: online ? () => unawaited(_changeRole(context)) : null,
              child: BgeOnlineOnlyLabel(l10n.householdMemberChangeRole),
            ),
          if (actions.contains(HouseholdMemberAction.remove))
            MenuItemButton(
              key: HouseholdDetailScreen.removeKey,
              overflowAxis: Axis.vertical,
              onPressed: online ? () => unawaited(_remove(context)) : null,
              child: BgeOnlineOnlyLabel(l10n.householdMemberRemove),
            ),
          if (actions.contains(HouseholdMemberAction.makeOwner))
            MenuItemButton(
              key: HouseholdDetailScreen.makeOwnerKey,
              overflowAxis: Axis.vertical,
              onPressed: online ? () => unawaited(_makeOwner(context)) : null,
              child: BgeOnlineOnlyLabel(l10n.householdMemberMakeOwner),
            ),
        ],
        builder: (context, controller, _) => BgeInertButton(
          // Inert while busy, so it keeps focus through a write (#607). The
          // name is a label because VoiceOver skips a node named only by its
          // tooltip.
          inert: busy,
          label: busy ? busyLabel : actionsLabel,
          expanded: controller.isOpen,
          onPressed: controller.isOpen ? controller.close : controller.open,
          builder: (context, focusNode, onPressed) => IconButton(
            key: HouseholdDetailScreen.memberActionsKey(member.userId),
            focusNode: focusNode,
            icon: busy
                ? const HouseholdBusyIconSpinner()
                : const Icon(Icons.more_vert),
            // Every row has one, so the name says whose it is to a pointer
            // user hovering one after another.
            tooltip: busy ? busyLabel : actionsLabel,
            onPressed: onPressed,
          ),
        ),
      ),
    );
  }

  Future<void> _changeRole(BuildContext context) async {
    // Read before the dialog opens: a refresh that lands meanwhile can take
    // this row, and the context it was asked from, off the screen.
    final bloc = context.read<HouseholdMemberActionsBloc>();
    final role = await showBgeDialog<HouseholdRole>(
      context,
      semanticLabel: HouseholdLocalizations.of(
        context,
      ).householdMemberRoleDialogTitle,
      builder: (_) => _RoleDialog(roles: roles, current: member.role),
    );
    if (role == null || bloc.isClosed) return;
    bloc.add(HouseholdMemberRoleChangeRequested(member, role));
  }

  Future<void> _remove(BuildContext context) async {
    final bloc = context.read<HouseholdMemberActionsBloc>();
    final l10n = HouseholdLocalizations.of(context);
    final name = member.name;
    final confirmed = await confirmHouseholdAction(
      context,
      title: name == null
          ? l10n.householdMemberRemoveConfirmTitleUnnamed
          : l10n.householdMemberRemoveConfirmTitle(name),
      body: l10n.householdMemberRemoveConfirmBody,
      confirmLabel: l10n.householdMemberRemoveConfirm,
      confirmKey: HouseholdDetailScreen.removeConfirmKey,
      destructive: true,
    );
    if (!confirmed || bloc.isClosed) return;
    bloc.add(HouseholdMemberRemovalRequested(member));
  }

  Future<void> _makeOwner(BuildContext context) async {
    final bloc = context.read<HouseholdMemberActionsBloc>();
    final l10n = HouseholdLocalizations.of(context);
    final name = member.name;
    final confirmed = await confirmHouseholdAction(
      context,
      title: name == null
          ? l10n.householdMemberMakeOwnerConfirmTitleUnnamed
          : l10n.householdMemberMakeOwnerConfirmTitle(name),
      body: l10n.householdMemberMakeOwnerConfirmBody,
      confirmLabel: l10n.householdMemberMakeOwnerConfirm,
      confirmKey: HouseholdDetailScreen.makeOwnerConfirmKey,
      // The viewer stays on, as an admin, and nobody loses access.
      destructive: false,
    );
    if (!confirmed || bloc.isClosed) return;
    bloc.add(HouseholdMemberOwnershipTransferRequested(member));
  }
}

/// Picks a member's new role from the ones the viewer may give (#480), and
/// pops with it. Cancel pops with nothing.
class _RoleDialog extends StatefulWidget {
  const _RoleDialog({required this.roles, required this.current});

  final List<HouseholdRole> roles;

  /// The member's role now, chosen when the dialog opens. Saving it would
  /// change nothing, so Save waits for another.
  final HouseholdRole? current;

  @override
  State<_RoleDialog> createState() => _RoleDialogState();
}

class _RoleDialogState extends State<_RoleDialog> {
  HouseholdRole? _chosen;

  @override
  void initState() {
    super.initState();
    _chosen = widget.current;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final chosen = _chosen;

    return AlertDialog(
      // Three options, each with a line on what the role may do, outgrow a
      // phone's height at 2.0 text.
      scrollable: true,
      semanticLabel: l10n.householdMemberRoleDialogTitle,
      title: Text(l10n.householdMemberRoleDialogTitle),
      content: RadioGroup<HouseholdRole>(
        groupValue: chosen,
        onChanged: (role) => setState(() => _chosen = role),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final role in widget.roles)
              BgeRowFocusRing(
                outsideSides: true,
                builder: (context, row) => RadioListTile<HouseholdRole>(
                  key: HouseholdDetailScreen.roleOptionKey(role),
                  focusNode: row.focusNode,
                  onFocusChange: row.onFocusChange,
                  value: role,
                  contentPadding: EdgeInsets.zero,
                  title: Text(householdRoleLabel(l10n, role)),
                  subtitle: switch (_roleDescription(l10n, role)) {
                    final description? => Text(description),
                    null => null,
                  },
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.householdMemberCancel),
        ),
        TextButton(
          key: HouseholdDetailScreen.roleSaveKey,
          onPressed: chosen == null || chosen == widget.current
              ? null
              : () => Navigator.of(context).pop(chosen),
          child: Text(l10n.householdMemberRoleSave),
        ),
      ],
    );
  }
}

/// What [role] may do, under its option in the change-role dialog.
///
/// Owner is never offered, since an owner is made only by a transfer
/// (#478), and nor is a role this app does not recognise. Neither has one.
String? _roleDescription(HouseholdLocalizations l10n, HouseholdRole role) =>
    switch (role) {
      HouseholdRole.householdAdmin => l10n.householdRoleAdminDescription,
      HouseholdRole.householdMember => l10n.householdRoleMemberDescription,
      HouseholdRole.householdGuest => l10n.householdRoleGuestDescription,
      HouseholdRole.householdOwner || HouseholdRole.unknown => null,
    };

/// How the last role change, removal or transfer went (#480, #478), under
/// the member count until dismissed or replaced. A live region, as every
/// [BgeInlineBanner] is.
class _MemberOutcomeBanner extends StatelessWidget {
  const _MemberOutcomeBanner({
    required this.outcome,
    required this.dismissFocus,
    required this.onDismiss,
  });

  final HouseholdMemberOutcome outcome;

  /// For the Dismiss button, which takes focus when the menu the action was
  /// chosen from goes (#478).
  final FocusNode dismissFocus;

  /// What the Dismiss button does: it hands focus on, as the roster's doc
  /// says (#742).
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);

    return BgeInlineBanner(
      key: HouseholdDetailScreen.memberOutcomeKey,
      tone: _tone(outcome),
      message: memberActionMessage(l10n, outcome),
      action: TextButton(
        key: HouseholdDetailScreen.memberOutcomeDismissKey,
        focusNode: dismissFocus,
        onPressed: onDismiss,
        child: Text(l10n.householdMemberDismiss),
      ),
    );
  }

  /// Success when what was asked for holds, a warning when it did not
  /// happen, and an error when nobody can say.
  static BgeBannerTone _tone(HouseholdMemberOutcome outcome) =>
      switch (outcome.result) {
        HouseholdMemberActionResult.done => BgeBannerTone.success,
        HouseholdMemberActionResult.gone => switch (outcome.action) {
          // They are out of the household, or it is gone, and either way
          // that is what removing them asked for.
          HouseholdMemberAction.remove => BgeBannerTone.success,
          // There was no one to change.
          HouseholdMemberAction.changeRole ||
          HouseholdMemberAction.makeOwner => BgeBannerTone.warning,
        },
        HouseholdMemberActionResult.refused => BgeBannerTone.warning,
        HouseholdMemberActionResult.failed => BgeBannerTone.error,
      };
}

/// "Your role" over its value, as one semantics node so a screen reader
/// reads the pair rather than a stray label.
class _RoleBlock extends StatelessWidget {
  const _RoleBlock({required this.role});

  final HouseholdRole role;

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final theme = Theme.of(context);

    return Semantics(
      key: HouseholdDetailScreen.roleKey,
      container: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.householdDetailYourRole,
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          Text(
            householdRoleLabel(l10n, role),
            style: theme.textTheme.bodyLarge,
          ),
        ],
      ),
    );
  }
}
