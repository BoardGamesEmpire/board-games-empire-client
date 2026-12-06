import 'package:events/l10n/events_localizations.dart';
import 'package:events/src/bloc/event_poll_state.dart';
import 'package:events/src/detail/event_actions.dart';
import 'package:events/src/detail/event_date_actions.dart';
import 'package:events/src/detail/event_status_now.dart';
import 'package:events/src/screens/event_detail_screen.dart';
import 'package:events/src/widgets/event_date_poll.dart';
import 'package:events/src/widgets/event_labels.dart';
import 'package:flutter/material.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// The top of an event's detail (#498): its title, as the page's heading,
/// then what kind of event it is and where it stands, whose it is, who may
/// see it, where, its link and description, and what the viewer is at it.
///
/// Where it stands is worked out from its dates as of [now]
/// ([eventStatusAt]), since the cached status goes stale as they pass
/// (#502). A cancelled event says so in a sentence of its own, with the
/// reason under it where one was given, so that the cancel is read in
/// words and not only in the status word beside the type. An archived event
/// that was cancelled first says so too, beside its Archived status.
///
/// A line with nothing to say is left out. An unknown type, status, reach
/// or role is a value a newer server sent, and a guess at it is worse than
/// no line. The household is named only where the user's own cached
/// households name it, so a friend or a public reader who isn't a member
/// sees no household line (#498).
///
/// The link is selectable text, not a link: opening it waits for a launcher
/// this package doesn't have, so for now the user can copy it. Like every
/// icon line, it wraps within the width its row leaves it, a long address
/// with no spaces included. It is at least a tap target tall, since a long
/// press selects it.
class EventDetailHeader extends StatelessWidget {
  const EventDetailHeader({
    required this.event,
    required this.occurrences,
    required this.now,
    this.householdName,
    this.role,
    super.key,
  });

  final Event event;

  /// The event's cached dates, which its status is worked out from.
  final List<EventOccurrence> occurrences;

  /// The clock the status is worked out at.
  final DateTime Function() now;

  /// The event's household, by name, or null where the cache has none.
  final String? householdName;

  /// The viewer's role at the event, from their own row on the roster.
  final EventRole? role;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    final theme = Theme.of(context);
    final tokens = BgeTokens.of(context);

    final status = eventStatusAt(event, occurrences, now: now());
    final kind = [
      ?eventTypeLabel(l10n, event.type),
      ?eventStatusLabel(l10n, status),
    ];
    // An archive keeps the cancel's time and reason, so an archived event
    // that was cancelled still says so, as its row does, and a dateless one
    // has no other place to show why. Only a write moves an event in or out
    // of either status, so the cached one is the one shown.
    final cancelled = wasCancelled(event);
    final cancelReason = cancelled ? _present(event.cancelReason) : null;
    final household = _present(householdName);
    final reach = eventReachLabel(l10n, event.reach);
    final location = _present(event.location);
    final url = _present(event.url);
    final description = _present(event.description);
    final role = this.role;
    final rolePhrase = role == null ? null : eventRolePhrase(l10n, role);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spaceSm,
      children: [
        Semantics(
          header: true,
          child: Text(event.title, style: theme.textTheme.headlineSmall),
        ),
        if (kind.isNotEmpty)
          // Joined differently for the eye and the ear, as the row's detail
          // line is: a screen reader would read the symbol out.
          Text(
            kind.join(l10n.eventsDetailSeparator),
            semanticsLabel: kind.join(l10n.eventsDetailSpokenSeparator),
            style: eventDetailQuiet(theme),
          ),
        if (cancelled)
          // The note and why, read as one.
          MergeSemantics(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.eventsDetailCancelledNote,
                  style: theme.textTheme.bodyLarge,
                ),
                if (cancelReason != null)
                  Text(
                    l10n.eventsDateCancelReason(cancelReason),
                    style: eventDetailQuiet(theme),
                  ),
              ],
            ),
          ),
        if (household != null)
          _IconLine(icon: Icons.groups_outlined, child: Text(household)),
        if (reach != null)
          _IconLine(icon: Icons.visibility_outlined, child: Text(reach)),
        if (location != null)
          _IconLine(icon: Icons.place_outlined, child: Text(location)),
        if (url != null)
          _IconLine(
            icon: Icons.link,
            // At least a tap target tall: the link is selected by a long
            // press, and a short link is a single line (#50).
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: tokens.minTapTarget),
              child: SelectableText(url),
            ),
          ),
        if (description != null)
          Padding(
            padding: EdgeInsets.only(top: tokens.spaceSm),
            child: Text(description, style: theme.textTheme.bodyLarge),
          ),
        if (rolePhrase != null)
          _IconLine(
            icon: Icons.badge_outlined,
            child: Text(
              key: EventDetailScreen.roleKey,
              l10n.eventsDetailYourRole(rolePhrase),
            ),
          ),
      ],
    );
  }
}

/// When the event happens: each cached date in the server's order, with its
/// end, its status and its own place where it has one (#498), and why a
/// cancelled one was called off where it says (#506).
///
/// With no dates, the row's copy for an undated event: a poll is choosing
/// one, and any other event has none set.
///
/// The controls (#506) are the caller's to offer: a menu beside each date
/// that [actionsFor] gives any action, and *Add a date* under the dates
/// where there is an [onAdd]. A date with nothing to offer has no menu, not
/// an empty one.
///
/// Where there is a [poll] (#507), each Proposed date shows it under the
/// date, and what it says of the whole poll sits above the dates.
class EventDatesSection extends StatelessWidget {
  const EventDatesSection({
    required this.occurrences,
    required this.schedulingMode,
    required this.now,
    this.actionsFor,
    this.onAdd,
    this.onAction,
    this.poll,
    this.enabled = true,
    super.key,
  });

  final List<EventOccurrence> occurrences;
  final EventSchedulingMode schedulingMode;

  /// The clock, which decides whether a date is this year's and whether a
  /// proposed one has passed.
  final DateTime Function() now;

  /// What a date's menu offers as of `now`, the instant the section read
  /// [now] at, so the menu and the date's status agree on whether it has
  /// passed. Null shows no menus.
  final Set<EventAction> Function(EventOccurrence occurrence, DateTime now)?
  actionsFor;

  /// Opens *Add a date*. Null shows no button.
  final VoidCallback? onAdd;

  /// Runs what was picked from a date's menu, and the poll's *Confirm this
  /// date*. Null shows no menus.
  final void Function(EventOccurrence occurrence, EventAction action)? onAction;

  /// The availability poll on the Proposed dates (#507). Null shows none.
  final DatesPollView? poll;

  /// Whether the controls may be pressed now. While they may not, they stay
  /// in place, disabled, as Delete does in the app bar's menu.
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    final at = now();
    final onAdd = this.onAdd;
    final poll = this.poll;

    return EventDetailSection(
      key: EventDetailScreen.datesKey,
      title: l10n.eventsDetailDates,
      children: [
        if (occurrences.isEmpty)
          EventDetailNote(
            schedulingMode == EventSchedulingMode.poll
                ? l10n.eventsDateBeingChosen
                : l10n.eventsNoDateYet,
          ),
        if (poll != null) _PollStatus(poll: poll),
        for (final occurrence in occurrences) _entryFor(occurrence, at),
        if (onAdd != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: BgeOnlineOnly(
              enabled: enabled,
              child: TextButton.icon(
                key: EventDetailScreen.addDateKey,
                onPressed: enabled && !BgeConnectivityScope.offlineOf(context)
                    ? onAdd
                    : null,
                icon: const Icon(Icons.add),
                label: Text(l10n.eventsDateAdd),
              ),
            ),
          ),
      ],
    );
  }

  Widget _entryFor(EventOccurrence occurrence, DateTime now) {
    final actions = actionsFor?.call(occurrence, now) ?? const <EventAction>{};
    final onAction = this.onAction;
    final poll = this.poll;

    return _OccurrenceEntry(
      // Dates come and go: unkeyed, one that goes would leave its place, and
      // the focus in it, to the next (#741).
      key: ValueKey(occurrence.id),
      occurrence: occurrence,
      now: now,
      menu: onAction == null || actions.isEmpty
          ? null
          : _DateMenu(
              occurrence: occurrence,
              actions: actions,
              onAction: onAction,
              enabled: enabled,
              now: now,
            ),
      poll: poll == null || occurrence.status != OccurrenceStatus.proposed
          ? null
          : DatePollBlock(
              occurrence: occurrence,
              poll: poll,
              now: now,
              enabled: enabled,
              // As the menu's Confirm does, so through the same dialog.
              onConfirm:
                  onAction != null && actions.contains(EventAction.confirmDate)
                  ? () => onAction(occurrence, EventAction.confirmDate)
                  : null,
            ),
    );
  }
}

/// What the poll says above the dates (#507): that the viewer's answers
/// don't count while they aren't attending, the way to who answered, and a
/// read the server refused or that failed.
///
/// A refused read says so and offers nothing: the same read would be
/// refused again, and so would the who-answered page's. A failed one keeps
/// its banner and retry while the next read runs, so a retry that has focus
/// keeps it ([PollRetryButton]), and the banner, whose copy doesn't change,
/// isn't announced again when the retry fails too.
class _PollStatus extends StatelessWidget {
  const _PollStatus({required this.poll});

  final DatesPollView poll;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    final hidden = poll.load == EventPollLoad.hidden;
    // Nowhere to go: the page would say the same. A gone event says nothing
    // itself, since the event's own read is about to.
    final whoAnswered = hidden || poll.load == EventPollLoad.gone
        ? null
        : poll.onWhoAnswered;
    final retry = poll.onRetry;

    final children = [
      // Only to someone with answers to give.
      if (!poll.counts && poll.canVoteOn != null)
        EventDetailNote(l10n.eventsPollNotCounting),
      if (whoAnswered != null)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            key: EventDetailScreen.whoAnsweredKey,
            onPressed: whoAnswered,
            icon: const Icon(Icons.grid_view),
            label: Text(l10n.eventsPollWhoAnswered),
          ),
        ),
      if (hidden) EventDetailNote(l10n.eventsPollHidden),
      if (poll.failed)
        BgeInlineBanner(
          tone: BgeBannerTone.warning,
          message: l10n.eventsPollLoadFailed,
          // It says so when it appears, but the dates under it still show,
          // and the page stays where the user has it.
          reveal: false,
          action: retry == null
              ? null
              : PollRetryButton(
                  key: EventDetailScreen.pollRetryKey,
                  busy: poll.retrying,
                  onRetry: retry,
                ),
        ),
    ];
    if (children.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: BgeTokens.of(context).spaceXs,
      children: children,
    );
  }
}

/// A date's menu (#506): what [actions] offers of it, in a fixed order, the
/// changes that can't be undone last. Never empty: a date with nothing to
/// offer has no menu.
class _DateMenu extends StatelessWidget {
  const _DateMenu({
    required this.occurrence,
    required this.actions,
    required this.onAction,
    required this.enabled,
    required this.now,
  });

  final EventOccurrence occurrence;
  final Set<EventAction> actions;
  final void Function(EventOccurrence occurrence, EventAction action) onAction;

  /// Whether an item may be pressed now. When it may not, it stays in the
  /// menu, disabled, as Delete does.
  final bool enabled;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    // A date's changes are direct writes, so they wait for a connection
    // (#49).
    final online = !BgeConnectivityScope.offlineOf(context);
    final items = {
      EventAction.confirmDate: l10n.eventsDateConfirm,
      EventAction.editDate: l10n.eventsDateEdit,
      EventAction.declineDate: l10n.eventsDateDecline,
      EventAction.cancelDate: l10n.eventsDateCancel,
      EventAction.removeDate: l10n.eventsDateRemove,
    };

    return BgeOnlineOnlyMenu(
      builder: (context, menu) => MenuAnchor(
        controller: menu,
        // Left unconstrained, the panel sits in a hard-clipped box as wide as
        // its widest entry, which at 2.0 text runs past a phone's edge. Held
        // to the screen, the entries wrap instead.
        crossAxisUnconstrained: false,
        menuChildren: [
          for (final MapEntry(key: action, value: label) in items.entries)
            if (actions.contains(action))
              MenuItemButton(
                key: EventDetailScreen.dateActionKey(occurrence.id, action),
                overflowAxis: Axis.vertical,
                onPressed: enabled && online
                    ? () => onAction(occurrence, action)
                    : null,
                child: BgeOnlineOnlyLabel(label),
              ),
        ],
        builder: (context, controller, _) => MergeSemantics(
          child: Semantics(
            expanded: controller.isOpen,
            child: IconButton(
              key: EventDetailScreen.dateMenuKey(occurrence.id),
              icon: const Icon(Icons.more_vert),
              // Every date has one, so the name says whose it is to a screen
              // reader moving from button to button.
              tooltip: l10n.eventsDateActions(
                eventDateName(context, occurrence, now: now),
              ),
              onPressed: controller.isOpen ? controller.close : controller.open,
            ),
          ),
        ),
      ),
    );
  }
}

/// One date, as one semantics node.
///
/// Its menu, where it has one, sits beside that node and outside it, so a
/// screen reader reaches it as a control of its own rather than as part of
/// the date's label, as a household member's does (#480). Its poll (#507)
/// sits under both, outside the node too, for the same reason.
class _OccurrenceEntry extends StatelessWidget {
  const _OccurrenceEntry({
    required this.occurrence,
    required this.now,
    this.menu,
    this.poll,
    super.key,
  });

  final EventOccurrence occurrence;
  final DateTime now;

  /// The date's menu, or null for none.
  final Widget? menu;

  /// The poll on the date, or null for none.
  final Widget? poll;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    final theme = Theme.of(context);
    final label = _present(occurrence.label);
    final start = occurrence.startDate;
    final end = occurrence.endDate;
    final status = proposalHasPassed(occurrence, now)
        ? l10n.eventsOccurrencePassed
        : occurrenceStatusLabel(l10n, occurrence.status);
    final reason = occurrence.status == OccurrenceStatus.cancelled
        ? _present(occurrence.cancelReason)
        : null;
    final location = _present(occurrence.location);
    final quiet = eventDetailQuiet(theme);
    final menu = this.menu;
    final poll = this.poll;

    final entry = EventDetailEntry(
      children: [
        // Not a title role: those are the display face, which here would
        // read as one more section heading.
        if (label != null) Text(label, style: theme.textTheme.labelLarge),
        Text(
          start == null
              ? l10n.eventsNoDateYet
              : eventWhenLabel(context, start, now: now),
          style: theme.textTheme.bodyLarge,
        ),
        if (end != null) Text(_until(context, l10n, start, end)),
        if (status != null) Text(status, style: quiet),
        if (reason != null)
          Text(l10n.eventsDateCancelReason(reason), style: quiet),
        if (location != null) Text(location, style: quiet),
      ],
    );

    final row = menu == null
        ? entry
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: entry),
              menu,
            ],
          );
    if (poll == null) return row;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [row, poll],
    );
  }

  /// The end as the time of day where it falls on the start's local day,
  /// and as a full date and time where it doesn't: a multi-day date, or a
  /// night past midnight, would otherwise seem to end before it starts.
  String _until(
    BuildContext context,
    EventsLocalizations l10n,
    DateTime? start,
    DateTime end,
  ) {
    final from = start?.toLocal();
    final to = end.toLocal();
    final sameDay =
        from != null &&
        from.year == to.year &&
        from.month == to.month &&
        from.day == to.day;
    return l10n.eventsDetailUntil(
      sameDay
          ? eventTimeOfDayLabel(context, to)
          : eventWhenLabel(context, to, now: now),
    );
  }
}

/// Who's coming, in the roster's three states (#498): not read yet, not
/// visible to this user, or the people on it.
///
/// An empty roster is the server saying this user may not read it, not that
/// nobody is coming, so it says so rather than "nobody".
///
/// The viewer's own answer, where they may give one, sits under the heading
/// above whichever of the three shows (#508): it needs only their own row,
/// not a roster they may read. The caller's [inviteButton] sits under it,
/// over the roster, and needs none either: someone who isn't on the event,
/// and is shown no roster, may still invite to it (#1119).
///
/// Each row the viewer may act on (#510) gets a menu beside it, as each date
/// does: the answers [reach] lets them set for that person, through
/// [onAnswer], then *Remove from event* where it lets them remove them,
/// through [onRemove]. A row with nothing to offer has no menu, not an empty
/// one, and the viewer's own row ([viewerAttendeeId]) never has one: their
/// chips answer for them, and leaving is #512's.
class EventAttendeesSection extends StatelessWidget {
  const EventAttendeesSection({
    required this.attendees,
    this.controls,
    this.reach = AttendeeReach.none,
    this.viewerAttendeeId,
    this.enabled = false,
    this.onAnswer,
    this.onRemove,
    this.inviteButton,
    super.key,
  });

  /// Null where no read has carried a roster, empty where the read carried
  /// one this user may not see.
  final List<EventAttendee>? attendees;

  /// The viewer's answer to the invitation, or null where none is offered.
  final Widget? controls;

  /// How far the viewer reaches over other people's rows, which decides
  /// which rows have a menu and what each offers. None shows no menus.
  final AttendeeReach reach;

  /// The viewer's own row's id, or null where they have none.
  final String? viewerAttendeeId;

  /// Whether the menus' items may be pressed now. While they may not, they
  /// stay in the menus, disabled, as a date's do.
  final bool enabled;

  /// Sets a row's answer, as picked from its menu. Null offers no answers.
  final void Function(EventAttendee row, EventParticipationStatus answer)?
  onAnswer;

  /// Removes a row, as picked from its menu. Null offers no Remove.
  final void Function(EventAttendee row)? onRemove;

  /// A control under the heading and the viewer's answer, held to its own
  /// width, an inter-control step above the roster. Null shows none.
  final Widget? inviteButton;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    final controls = this.controls;
    final inviteButton = this.inviteButton;

    return EventDetailSection(
      key: EventDetailScreen.attendeesKey,
      title: l10n.eventsDetailAttendees,
      children: [
        if (controls != null) ...[controls, const BgeGap.md()],
        if (inviteButton != null) ...[
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: inviteButton,
          ),
          const BgeGap.md(),
        ],
        ...switch (attendees) {
          null => [EventDetailNote(l10n.eventsDetailAttendeesNotLoaded)],
          [] => [EventDetailNote(l10n.eventsDetailAttendeesHidden)],
          // A gap between the groups, so each heading reads as the start of
          // its group and not as a line of the row above it.
          final attendees => [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: BgeTokens.of(context).spaceMd,
              children: [
                for (final MapEntry(key: status, value: group) in _grouped(
                  l10n,
                  attendees,
                ).entries)
                  // By answer, so a group keeps its rows, and the focus on
                  // one, when a group above it empties and goes (#549).
                  _AttendeeGroup(
                    key: EventDetailScreen.attendeeGroupKey(status),
                    status: status,
                    attendees: group,
                    menuFor: _menuFor,
                  ),
              ],
            ),
          ],
        },
      ],
    );
  }

  /// [row]'s menu, or null where [reach] lets the viewer neither set its
  /// answer nor remove it.
  Widget? _menuFor(EventAttendee row) {
    final onAnswer = this.onAnswer;
    final onRemove = this.onRemove;
    final answers =
        onAnswer != null &&
        canSetAnswerFor(reach, row, viewerAttendeeId: viewerAttendeeId);
    final removes =
        onRemove != null &&
        canRemoveAttendee(reach, row, viewerAttendeeId: viewerAttendeeId);
    if (!answers && !removes) return null;

    return _AttendeeMenu(
      attendee: row,
      enabled: enabled,
      onAnswer: answers ? (answer) => onAnswer(row, answer) : null,
      onRemove: removes ? () => onRemove(row) : null,
    );
  }
}

/// The order the groups come in. A status this client doesn't know goes last.
const List<EventParticipationStatus> _groupOrder = [
  EventParticipationStatus.attending,
  EventParticipationStatus.maybe,
  EventParticipationStatus.invited,
  EventParticipationStatus.notAttending,
  EventParticipationStatus.unknown,
];

/// [attendees] by answer, in [_groupOrder], each group in the roster's order
/// and none empty. A row that would show nothing is left out, so no heading
/// counts someone it doesn't show.
Map<EventParticipationStatus, List<EventAttendee>> _grouped(
  EventsLocalizations l10n,
  List<EventAttendee> attendees,
) {
  final byStatus = <EventParticipationStatus, List<EventAttendee>>{};
  for (final attendee in attendees) {
    if (_showsNothing(l10n, attendee)) continue;
    (byStatus[attendee.status] ??= []).add(attendee);
  }
  return {for (final status in _groupOrder) status: ?byStatus[status]};
}

/// [attendee]'s role and answer, as their row names them. Either is left
/// out where this client has no word for it.
List<String> _attendeeDetails(
  EventsLocalizations l10n,
  EventAttendee attendee,
) => [
  if (attendee.role case final role?) ?eventRoleLabel(l10n, role),
  ?eventRsvpLabel(l10n, attendee.status),
];

/// Whether [attendee]'s row would show nothing: no name, no role or answer
/// with a word, and no note. Only a status this client doesn't know has no
/// word, so only an Other answers row can.
bool _showsNothing(EventsLocalizations l10n, EventAttendee attendee) =>
    attendee.name == null &&
    _attendeeDetails(l10n, attendee).isEmpty &&
    _noteOf(attendee) == null;

/// [attendee]'s note as their row shows it: trimmed, or null where that
/// leaves nothing. The server keeps a note as it was sent, and another
/// client can send spaces.
String? _noteOf(EventAttendee attendee) {
  final note = attendee.notes?.trim();
  return note == null || note.isEmpty ? null : note;
}

/// The people who gave one answer: a heading with their count, over their
/// rows in the roster's order, each with its menu from [menuFor].
class _AttendeeGroup extends StatelessWidget {
  const _AttendeeGroup({
    required this.status,
    required this.attendees,
    required this.menuFor,
    super.key,
  });

  final EventParticipationStatus status;
  final List<EventAttendee> attendees;

  /// A row's menu, or null for none.
  final Widget? Function(EventAttendee row) menuFor;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    final count = attendees.length;
    final heading = switch (status) {
      EventParticipationStatus.attending => l10n.eventsAttendeesGoing(count),
      EventParticipationStatus.maybe => l10n.eventsAttendeesMaybe(count),
      EventParticipationStatus.invited => l10n.eventsAttendeesNotAnswered(
        count,
      ),
      EventParticipationStatus.notAttending => l10n.eventsAttendeesNotGoing(
        count,
      ),
      EventParticipationStatus.unknown => l10n.eventsAttendeesOther(count),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(heading, style: Theme.of(context).textTheme.titleSmall),
        ),
        for (final attendee in attendees)
          // By id, so a row keeps its menu, and the focus on it, when a row
          // above it in its group leaves. Keyed groups keep it when a group
          // above goes. A row whose answer moves it to another group is
          // built anew there (#549).
          _AttendeeEntry(
            key: ValueKey(attendee.id),
            attendee: attendee,
            menu: menuFor(attendee),
          ),
      ],
    );
  }
}

/// A roster row's menu (#510): Going, Maybe and Not going where [onAnswer]
/// offers them, then *Remove from event* where [onRemove] does. Never
/// empty: a row with nothing to offer has no menu.
///
/// The row's current answer stays in the menu, checked and disabled, so the
/// menu says what it is and offers only a change. Invited is never offered:
/// nobody is put back to not having answered (#508).
class _AttendeeMenu extends StatelessWidget {
  const _AttendeeMenu({
    required this.attendee,
    required this.enabled,
    this.onAnswer,
    this.onRemove,
  });

  final EventAttendee attendee;

  /// Whether an item may be pressed now. When it may not, it stays in the
  /// menu, disabled, as a date's do.
  final bool enabled;

  final void Function(EventParticipationStatus answer)? onAnswer;
  final VoidCallback? onRemove;

  /// The answers the menu offers, in its order, with their items' names.
  static const List<(EventParticipationStatus, String)> _answers = [
    (EventParticipationStatus.attending, 'going'),
    (EventParticipationStatus.maybe, 'maybe'),
    (EventParticipationStatus.notAttending, 'notGoing'),
  ];

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    // Each is a direct write, so it waits for a connection (#49). The
    // button stays enabled, so the menu can be opened to read why.
    final pressable = enabled && !BgeConnectivityScope.offlineOf(context);
    final id = attendee.id;
    final onAnswer = this.onAnswer;
    final onRemove = this.onRemove;

    return BgeOnlineOnlyMenu(
      builder: (context, menu) => MenuAnchor(
        controller: menu,
        // Left unconstrained, the panel sits in a hard-clipped box as wide as
        // its widest entry, which at 2.0 text runs past a phone's edge. Held
        // to the screen, the entries wrap instead.
        crossAxisUnconstrained: false,
        menuChildren: [
          if (onAnswer != null)
            for (final (answer, item) in _answers)
              _answerItem(
                l10n,
                answer,
                item,
                onPressed: pressable ? () => onAnswer(answer) : null,
              ),
          if (onRemove != null)
            MenuItemButton(
              key: EventDetailScreen.attendeeActionKey(id, 'remove'),
              // An empty icon, in line with the answers' labels.
              leadingIcon: const Icon(null),
              overflowAxis: Axis.vertical,
              onPressed: pressable ? onRemove : null,
              child: BgeOnlineOnlyLabel(l10n.eventsAttendeeRemove),
            ),
        ],
        builder: (context, controller, _) => MergeSemantics(
          child: Semantics(
            expanded: controller.isOpen,
            child: IconButton(
              key: EventDetailScreen.attendeeMenuKey(id),
              icon: const Icon(Icons.more_vert),
              // Every row the viewer may act on has one, so the name says
              // whose it is to a screen reader moving from button to button.
              tooltip: l10n.eventsAttendeeActions(
                attendee.name ?? l10n.eventsAttendeeSomeone,
              ),
              onPressed: controller.isOpen ? controller.close : controller.open,
            ),
          ),
        ),
      ),
    );
  }

  /// [answer]'s item, keyed [item]. The row's current answer is checked and
  /// disabled.
  Widget _answerItem(
    EventsLocalizations l10n,
    EventParticipationStatus answer,
    String item, {
    required VoidCallback? onPressed,
  }) {
    final current = attendee.status == answer;

    return MenuItemButton(
      key: EventDetailScreen.attendeeActionKey(attendee.id, item),
      // An empty icon on the others keeps their labels in line.
      leadingIcon: Icon(current ? Icons.check : null),
      overflowAxis: Axis.vertical,
      onPressed: current ? null : onPressed,
      // The check is only drawn, so the label says it is the answer given.
      // Inside the item, where it merges into the item's own node; around
      // it, it would stand as a node of its own.
      child: Semantics(
        selected: current,
        // The RSVP chips' words, so the viewer's answers and others' read
        // alike.
        child: BgeOnlineOnlyLabel(eventRsvpLabel(l10n, answer)!),
      ),
    );
  }
}

/// One person on the roster, with their role and their answer and, under
/// them, the note they left, as one semantics node. Never one of whom it
/// would show nothing: [_grouped] leaves them out.
///
/// Their menu, where they have one (#510), sits beside that node and outside
/// it, as a date's does, so a screen reader reaches it as a control of its
/// own rather than as part of the person's label.
class _AttendeeEntry extends StatelessWidget {
  const _AttendeeEntry({required this.attendee, this.menu, super.key});

  final EventAttendee attendee;

  /// The row's menu, or null for none.
  final Widget? menu;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    final theme = Theme.of(context);
    final name = attendee.name;
    final note = _noteOf(attendee);
    final details = _attendeeDetails(l10n, attendee);
    final menu = this.menu;

    final entry = EventDetailEntry(
      children: [
        if (name != null) Text(name, style: theme.textTheme.bodyLarge),
        if (details.isNotEmpty)
          Text(
            details.join(l10n.eventsDetailSeparator),
            semanticsLabel: details.join(l10n.eventsDetailSpokenSeparator),
            style: eventDetailQuiet(theme),
          ),
        if (note != null) Text(note, style: eventDetailQuiet(theme)),
      ],
    );

    // The avatar sits outside the merged entry: it is decorative, and the
    // name is what a screen reader reads (#603).
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(
            vertical: BgeTokens.of(context).spaceSm,
          ),
          child: BgeAvatar(
            initials: personInitials(name),
            imageUrl: attendee.avatarUrl,
          ),
        ),
        const BgeGap.md(axis: Axis.horizontal),
        Expanded(child: entry),
        ?menu,
      ],
    );
  }
}

/// A section of an event's detail: its heading, announced as one, over its
/// content. The dates, who's coming and the invites (#1119) share it, so
/// they are headed and spaced alike.
///
/// [headingFocus] goes on the heading, for a section that sends focus there
/// when the control that had it leaves: a node Tab skips, so the next Tab
/// goes on into the section.
class EventDetailSection extends StatelessWidget {
  const EventDetailSection({
    required this.title,
    required this.children,
    this.headingFocus,
    super.key,
  });

  final String title;
  final List<Widget> children;

  /// On the heading, or null for a heading that never takes focus.
  final FocusNode? headingFocus;

  @override
  Widget build(BuildContext context) {
    final headingFocus = this.headingFocus;
    final heading = Semantics(
      header: true,
      child: Text(title, style: Theme.of(context).textTheme.titleMedium),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (headingFocus == null)
          heading
        else
          Focus(focusNode: headingFocus, child: heading),
        const BgeGap.xs(),
        ...children,
      ],
    );
  }
}

/// One date, one person or one invite: its lines, read as one semantics
/// node.
class EventDetailEntry extends StatelessWidget {
  const EventDetailEntry({required this.children, super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Padding(
      padding: EdgeInsets.symmetric(vertical: BgeTokens.of(context).spaceSm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    ),
  );
}

/// A section's single line where it has nothing to list.
class EventDetailNote extends StatelessWidget {
  const EventDetailNote(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(vertical: BgeTokens.of(context).spaceSm),
    child: Text(text, style: eventDetailQuiet(Theme.of(context))),
  );
}

/// A header line after an icon that says what it is. The icon is the eye's
/// alone: the words carry the meaning, so it has no label of its own.
class _IconLine extends StatelessWidget {
  const _IconLine({required this.icon, required this.child});

  final IconData icon;
  final Widget child;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(icon, color: Theme.of(context).colorScheme.onSurfaceVariant),
      const BgeGap.sm(axis: Axis.horizontal),
      Expanded(child: child),
    ],
  );
}

/// [text], or null where there is nothing in it to show.
String? _present(String? text) =>
    text == null || text.trim().isEmpty ? null : text;

/// A secondary line's style in an event's detail: body text in the theme's
/// quieter color.
TextStyle? eventDetailQuiet(ThemeData theme) =>
    theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
