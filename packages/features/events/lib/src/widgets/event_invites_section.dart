import 'dart:async';

import 'package:events/l10n/events_localizations.dart';
import 'package:events/src/bloc/event_invites_bloc.dart';
import 'package:events/src/bloc/event_invites_state.dart';
import 'package:events/src/screens/event_detail_screen.dart';
import 'package:events/src/widgets/confirm_dialog.dart';
import 'package:events/src/widgets/event_date_poll.dart';
import 'package:events/src/widgets/event_detail_sections.dart';
import 'package:events/src/widgets/event_labels.dart';
import 'package:events/src/widgets/event_section_states.dart';
import 'package:flutter/material.dart';
import 'package:invites/invites.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// An event's open invites, under who's coming on its detail (#1119): the
/// invites nobody has answered yet, those still open and those that ran
/// out, newest first.
///
/// Only someone who may list them sees it: for anyone else [state] is
/// [EventInvitesHidden], and the section draws nothing.
///
/// Each row says who is invited, the role offered, who sent the invite and
/// when it runs out, read as one node. Under an open invite sits the one
/// action the viewer has on it: *Withdraw* on an invite they sent
/// themselves, *Revoke* on anyone else's, since the server refuses a revoke
/// of your own invite. Which it is follows [viewerUserId], the user the
/// bloc was made for, by [ownInvite]. A row the bloc would ignore the press
/// on offers neither, rather than a button that does nothing: an invite
/// that ran out, and every row while the viewer is unknown, when whose
/// invite a row is can't be told.
///
/// Both ask first, naming the person, and send through [onRevoke] and
/// [onWithdraw] once confirmed. Each is a direct write, so it waits for a
/// connection, saying why under the button while offline. While a row's
/// write is out the row shows a spinner and its button waits, keeping the
/// focus it had. How the write ended is the screen's to say, in its
/// outcome banner.
///
/// ## A read that failed
///
/// [EventInvitesFailed] shows a warning with *Try again* in the rows'
/// place, as the dates' poll does. A mid-page section can't use the
/// full-page error state, which takes the focus. The warning stays while
/// the read a retry started runs, its button saying so and keeping its
/// focus, so nothing moves under a keyboard user. It is also what shows
/// when a read that followed a refused revoke failed: the screen's banner
/// says what the revoke ended in, and this says the list couldn't load.
///
/// ## Focus
///
/// Focus on *Try again* or on *Load more* as it leaves, once the rows are
/// in, goes to the section's heading, which Tab skips: the next Tab goes
/// on into the rows, not to whatever the page had focused before. Focus on
/// a row's action as its row leaves is the screen's to hand on, to the
/// outcome it shows.
class EventInvitesSection extends StatefulWidget {
  const EventInvitesSection({
    required this.state,
    required this.viewerUserId,
    required this.onRevoke,
    required this.onWithdraw,
    required this.onMore,
    required this.onRetry,
    required this.onDropped,
    super.key,
  });

  /// What the event's invites show now.
  final EventInvitesState state;

  /// The user the list was read for, or null where nobody is known.
  final String? viewerUserId;

  /// Cancels an invite someone else sent, once the viewer has confirmed.
  final void Function(String inviteId) onRevoke;

  /// Takes back an invite the viewer sent, once they have confirmed.
  final void Function(String inviteId) onWithdraw;

  /// Reads the next page of invites.
  final VoidCallback onMore;

  /// Reads the invites again after a read that failed.
  final VoidCallback onRetry;

  /// Says that a revoke or a withdraw the viewer confirmed was not sent:
  /// the section went while its dialog was open, or, where `rowGone`, only
  /// its row did. Named by the row's name, null where it showed none.
  final void Function(
    EventInviteWrite write,
    String? name, {
    required bool rowGone,
  })
  onDropped;

  @override
  State<EventInvitesSection> createState() => _EventInvitesSectionState();
}

class _EventInvitesSectionState extends State<EventInvitesSection> {
  /// On the heading, which takes focus only when sent there.
  final FocusNode _headingFocus = FocusNode(
    debugLabel: 'EventInvitesSection.heading',
    skipTraversal: true,
  );

  /// Round the failed read's warning, and round *Load more*: each says
  /// whether focus is inside it, and takes none itself.
  final FocusNode _retryArea = FocusNode(
    debugLabel: 'EventInvitesSection.retry',
    skipTraversal: true,
    canRequestFocus: false,
  );
  final FocusNode _moreArea = FocusNode(
    debugLabel: 'EventInvitesSection.more',
    skipTraversal: true,
    canRequestFocus: false,
  );

  /// Whether the read now running follows one that failed, so the warning
  /// stays, with its retry, until it ends.
  bool _retrying = false;

  @override
  void didUpdateWidget(EventInvitesSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.state;
    final now = widget.state;
    final warned = _warns(before);
    if (now is EventInvitesLoading) {
      if (before is EventInvitesFailed) _retrying = true;
    } else {
      _retrying = false;
    }

    // Before the frame that takes the control away: its node still has the
    // focus, and the hand-off lands once it has gone.
    final retryLeaves = warned && !_warns(now) && _retryArea.hasFocus;
    final moreLeaves = _hasMore(before) && !_hasMore(now) && _moreArea.hasFocus;
    if (retryLeaves || moreLeaves) {
      handFocusOnAfterFrame(
        context,
        untouched: FocusManager.instance.primaryFocus,
        // Only onto a heading that is there, and not from a control that
        // is back.
        to: () =>
            (_headingFocus.context?.mounted ?? false) &&
                !_retryArea.hasFocus &&
                !_moreArea.hasFocus
            ? _headingFocus
            : null,
      );
    }
  }

  @override
  void dispose() {
    _headingFocus.dispose();
    _retryArea.dispose();
    _moreArea.dispose();
    super.dispose();
  }

  /// Whether [state] shows the failed read's warning: failed, or reading
  /// again after it.
  bool _warns(EventInvitesState state) =>
      state is EventInvitesFailed ||
      (state is EventInvitesLoading && _retrying);

  static bool _hasMore(EventInvitesState state) =>
      state is EventInvitesReady && state.hasMore;

  /// Whether the rows shown now still offer [own]'s action on [inviteId]:
  /// the row is there, open, with nothing in flight, as the bloc asks
  /// before it sends.
  bool _offers(String inviteId, {required bool own}) {
    final state = widget.state;
    if (state is! EventInvitesReady || state.busy.contains(inviteId)) {
      return false;
    }
    final viewer = widget.viewerUserId;
    return viewer != null &&
        state.invites.any(
          (row) =>
              row.id == inviteId &&
              row.status.isOutstanding &&
              ownInvite(row, viewer) == own,
        );
  }

  /// Asks before [invite] is withdrawn, where it is the viewer's [own], or
  /// revoked, naming the person, and sends it once confirmed.
  Future<void> _ask(PartyInvite invite, {required bool own}) async {
    final l10n = EventsLocalizations.of(context);
    // Mid-sentence in both titles.
    final name = invite.inviteeLabel ?? l10n.eventsAttendeeSomeone;
    final confirmed = await showConfirmDialog(
      context,
      title: own
          ? l10n.eventsInviteWithdrawTitle(name)
          : l10n.eventsInviteRevokeTitle(name),
      body: l10n.eventsInviteEndBody,
      keepLabel: l10n.eventsInviteKeep,
      confirmLabel: own ? l10n.eventsInviteWithdraw : l10n.eventsInviteRevoke,
      destructive: true,
      confirmKey: own
          ? EventDetailScreen.inviteWithdrawConfirmKey
          : EventDetailScreen.inviteRevokeConfirmKey,
    );
    if (!confirmed) return;
    final write = own ? EventInviteWrite.withdraw : EventInviteWrite.revoke;
    // The section can have gone while the dialog was open, as when a sync
    // took the list from the viewer. Nothing is sent, and the screen says
    // so, or a screen reader would hear nothing happen.
    if (!mounted) {
      widget.onDropped(write, invite.inviteeLabel, rowGone: false);
      return;
    }
    // Or only the row went, while the section stayed: a read the list took
    // meanwhile left it out, as when the person answered it. The bloc would
    // ignore a write on a row it no longer shows, so the same holds.
    if (!_offers(invite.id, own: own)) {
      widget.onDropped(write, invite.inviteeLabel, rowGone: true);
      return;
    }
    (own ? widget.onWithdraw : widget.onRevoke)(invite.id);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    final state = widget.state;
    if (state is EventInvitesHidden) return const SizedBox.shrink();

    return EventDetailSection(
      key: EventDetailScreen.invitesKey,
      title: l10n.eventsInvitesTitle,
      headingFocus: _headingFocus,
      children: [
        if (_warns(state))
          Focus(
            focusNode: _retryArea,
            // It only watches the focus of the retry inside it, which says
            // its own.
            includeSemantics: false,
            child: BgeInlineBanner(
              tone: BgeBannerTone.warning,
              message: l10n.eventsInvitesFailed,
              // It says so when it appears, but the page stays where the
              // user has it.
              reveal: false,
              action: PollRetryButton(
                key: EventDetailScreen.invitesRetryKey,
                busy: state is EventInvitesLoading,
                onRetry: widget.onRetry,
              ),
            ),
          )
        else if (state is EventInvitesLoading)
          EventSectionSpinner(label: l10n.eventsInvitesLoading),
        if (state is EventInvitesReady) ..._rows(l10n, state),
      ],
    );
  }

  List<Widget> _rows(EventsLocalizations l10n, EventInvitesReady state) {
    final viewer = widget.viewerUserId;
    return [
      if (state.invites.isEmpty) EventDetailNote(l10n.eventsInvitesEmpty),
      for (final invite in state.invites)
        EventInviteRow(
          key: EventDetailScreen.inviteRowKey(invite.id),
          invite: invite,
          busy: state.busy.contains(invite.id),
          // As the bloc decides it: nothing on a row that is no longer
          // open, or while whose row it is can't be told.
          write: viewer == null || !invite.status.isOutstanding
              ? null
              : ownInvite(invite, viewer)
              ? EventInviteWrite.withdraw
              : EventInviteWrite.revoke,
          onWrite: (write) => unawaited(
            _ask(invite, own: write == EventInviteWrite.withdraw),
          ),
        ),
      if (state.hasMore) ...[
        const BgeGap.sm(),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Focus(
            focusNode: _moreArea,
            includeSemantics: false,
            // Disabled while the page is read, it keeps the focus it had.
            child: MergeSemantics(
              child: BgeFocusPark(
                child: OutlinedButton(
                  key: EventDetailScreen.invitesMoreKey,
                  onPressed: state.loadingMore ? null : widget.onMore,
                  child: Text(l10n.eventsInvitesMore),
                ),
              ),
            ),
          ),
        ),
      ],
    ];
  }
}

/// One invite in [EventInvitesSection]: its lines, read as one node, a
/// spinner while its write is out, and under them the action the viewer
/// has on it, if any.
class EventInviteRow extends StatelessWidget {
  const EventInviteRow({
    required this.invite,
    required this.busy,
    required this.write,
    required this.onWrite,
    super.key,
  });

  final PartyInvite invite;

  /// Whether a revoke or a withdraw of this invite is out.
  final bool busy;

  /// The write the row offers: [EventInviteWrite.withdraw] on the viewer's
  /// own invite, [EventInviteWrite.revoke] on anyone else's. Null offers
  /// none.
  final EventInviteWrite? write;

  /// Asks for [write], as its button is pressed.
  final void Function(EventInviteWrite write) onWrite;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    final theme = Theme.of(context);
    final quiet = eventDetailQuiet(theme);
    final role = switch (invite.context) {
      EventInviteContext(:final role?) => eventRoleLabel(l10n, role),
      _ => null,
    };
    final expiry = inviteExpiryLine(
      InvitesLocalizations.of(context),
      status: invite.status,
      expiresAt: invite.expiresAt,
    );
    final write = this.write;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: EventDetailEntry(
                children: [
                  // The row starts with them.
                  Text(
                    invite.inviteeLabel ?? l10n.eventsAttendeeSomeoneStart,
                    style: theme.textTheme.bodyLarge,
                  ),
                  if (role != null) Text(role, style: quiet),
                  Text(
                    l10n.eventsInviteFrom(invite.inviter.label),
                    style: quiet,
                  ),
                  if (expiry != null) Text(expiry, style: quiet),
                ],
              ),
            ),
            if (busy) ...[
              const BgeGap.md(axis: Axis.horizontal),
              const InviteBusyIndicator(),
            ],
          ],
        ),
        if (write != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: _action(context, l10n, write),
          ),
      ],
    );
  }

  /// The row's button. A direct write, so it waits for a connection, and
  /// says why under itself while offline (#49). Keyed by its write: a row
  /// has one or the other, and a button that took the other's place would
  /// take its focus too (#741).
  Widget _action(
    BuildContext context,
    EventsLocalizations l10n,
    EventInviteWrite write,
  ) {
    final own = write == EventInviteWrite.withdraw;
    // Mid-sentence in both names.
    final name = invite.inviteeLabel ?? l10n.eventsAttendeeSomeone;
    final offline = BgeConnectivityScope.offlineOf(context);

    return BgeOnlineOnly(
      key: ValueKey<EventInviteWrite>(write),
      enabled: !busy,
      child: TextButton(
        key: own
            ? EventDetailScreen.inviteWithdrawKey(invite.id)
            : EventDetailScreen.inviteRevokeKey(invite.id),
        onPressed: busy || offline ? null : () => onWrite(write),
        // Each row's button names whose invite it is, for a screen reader
        // moving by control.
        child: Text(
          own ? l10n.eventsInviteWithdraw : l10n.eventsInviteRevoke,
          semanticsLabel: own
              ? l10n.eventsInviteWithdrawFor(name)
              : l10n.eventsInviteRevokeFor(name),
        ),
      ),
    );
  }
}
