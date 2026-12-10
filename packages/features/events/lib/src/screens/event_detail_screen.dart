import 'dart:async';

import 'package:events/l10n/events_localizations.dart';
import 'package:events/src/bloc/event_actions_bloc.dart';
import 'package:events/src/bloc/event_actions_event.dart';
import 'package:events/src/bloc/event_actions_state.dart';
import 'package:events/src/bloc/event_detail_bloc.dart';
import 'package:events/src/bloc/event_detail_event.dart';
import 'package:events/src/bloc/event_detail_state.dart';
import 'package:events/src/bloc/event_games_bloc.dart';
import 'package:events/src/bloc/event_games_event.dart';
import 'package:events/src/bloc/event_games_state.dart';
import 'package:events/src/bloc/event_invites_bloc.dart';
import 'package:events/src/bloc/event_invites_event.dart';
import 'package:events/src/bloc/event_invites_state.dart';
import 'package:events/src/bloc/event_lineup_bloc.dart';
import 'package:events/src/bloc/event_lineup_event.dart';
import 'package:events/src/bloc/event_lineup_state.dart';
import 'package:events/src/bloc/event_nominations_bloc.dart';
import 'package:events/src/bloc/event_nominations_event.dart';
import 'package:events/src/bloc/event_nominations_state.dart';
import 'package:events/src/bloc/event_poll_bloc.dart';
import 'package:events/src/bloc/event_poll_event.dart';
import 'package:events/src/bloc/event_poll_state.dart';
import 'package:events/src/detail/event_actions.dart';
import 'package:events/src/detail/event_date_actions.dart';
import 'package:events/src/detail/event_detail_write.dart';
import 'package:events/src/detail/event_game_offers.dart';
import 'package:events/src/detail/event_games_pool.dart';
import 'package:events/src/detail/event_invite_message.dart';
import 'package:events/src/detail/event_invite_request.dart';
import 'package:events/src/detail/event_lineup.dart';
import 'package:events/src/detail/event_nominations.dart';
import 'package:events/src/detail/event_poll.dart';
import 'package:events/src/detail/event_status_now.dart';
import 'package:events/src/widgets/cancel_reason_dialog.dart';
import 'package:events/src/widgets/confirm_dialog.dart';
import 'package:events/src/widgets/destructive_button_style.dart';
import 'package:events/src/widgets/event_date_dialogs.dart';
import 'package:events/src/widgets/event_date_poll.dart';
import 'package:events/src/widgets/event_detail_sections.dart';
import 'package:events/src/widgets/event_detail_tabs.dart';
import 'package:events/src/widgets/event_games_footer.dart';
import 'package:events/src/widgets/event_games_tab.dart';
import 'package:events/src/widgets/event_games_tab_scope.dart';
import 'package:events/src/widgets/event_invites_section.dart';
import 'package:events/src/widgets/event_labels.dart';
import 'package:events/src/widgets/event_rsvp_controls.dart';
import 'package:events/src/widgets/held_press.dart';
import 'package:events/src/widgets/rsvp_note_dialog.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:invites/invites.dart'
    show InviteAnswerResult, InviteOutcomeFocus;
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// How a Games tab quick look opens a game's page (#957):
/// [EventDetailScreen.onOpenGame], given the quick look's context and the
/// game's id.
typedef OpenEventGame = void Function(BuildContext context, String gameId);

/// One event (#498): its header, its dates and who's coming, read reactively
/// from the local cache and from the server once per open, and a tab for its
/// games (#516).
///
/// The household detail's shape: the caller resolves the repository, the
/// optional server and streams and the callbacks, and the screen owns its
/// blocs: the detail's ([EventDetailBloc], whose class doc has the state
/// table) and, where Delete can be offered, the actions'
/// ([EventActionsBloc]), the poll's ([EventPollBloc]), the games pool's
/// ([EventGamesBloc]), the nominations' ([EventNominationsBloc], #517) and
/// the lineup's ([EventLineupBloc], #519).
/// Loading, not found and error are short centred pages.
/// Ready is one scroll view of slivers ([BgePage.slivers]).
///
/// ## The page and its tabs
///
/// What answers the whole screen comes first, in the page's header: the
/// couldn't-refresh banner, where the last read failed and while its retry
/// runs, then how the last action and the last vote went. The header stays in
/// the semantics tree however far down the page is scrolled, so a banner that
/// lands while the user is far down the roster is heard as it arrives
/// ([BgePage.header] says how, per platform). An outcome banner also scrolls
/// itself into view as it arrives, which takes the page from wherever the
/// user was; the refresh banner doesn't.
///
/// Under it, where the screen has its actions' blocs and the event is one the
/// server knows, a bar of two tabs (#516): Details, with the event's header,
/// its dates and who's coming, and Games, for the games the people coming
/// offer to bring. An event made offline has nothing on the server to offer
/// games to, and a screen with no server or no way back has no games bloc,
/// so both show Details alone, with no bar. Choosing a tab swaps what is
/// under the bar and keeps the bar, so focus stays on the tab chosen. The
/// selected tab is held above the detail's builder, so no read, write or
/// clock tick sets it back.
///
/// ## The tab and the location
///
/// The screen opens on the tab its location names (#856): [tab], the location's
/// `tab` parameter, read once by [EventScreenTab.parse], so none, or a value
/// that names no tab, opens Details, and `games` opens Games on Lineup.
/// Opened on Games, the screen reads the pool, the nominations and the lineup
/// once the detail is ready, as a press of Games would. A screen with no
/// games bloc shows Details whatever the location names. An event made
/// offline shows Details alone, with no bar, and drops a Games tab the
/// location names: it puts its tabs back on Details, and the sub-tabs on
/// their first, at once, and tells [onLocationChanged] Details, so the
/// location loses the tab. Once the event reaches the server, the bar shows
/// with Details chosen.
///
/// Each tab the user chooses, or sub-tab under Games, is told to
/// [onLocationChanged] once the change has settled, and only where it differs
/// from the tab last told or taken from the location, so the caller can put it
/// in the location. Only while the screen's route is the current one in its own
/// navigator: a change that settles under a route over it there is told once
/// that route has gone, and one that settles as the screen leaves isn't told. A
/// pop-up on the root navigator over the app's shell, as [showBgePopup] and
/// [showDialog] open one, leaves the screen's route current in the shell's
/// navigator, so a change that settles under it is told at once; the app's
/// router puts it in the location only while the top location is still the
/// event's (#856). A later [tab] that names another tab moves the bars there,
/// and isn't told back. Comparing it with the tab last told, rather than the
/// tab shown, leaves the user's newer choice in place when the location an
/// earlier report asked for comes back after it. The screen is never built anew
/// for a new [tab]: its blocs and its state stay.
///
/// Beside the tab, the location can name a date, [date], its `date` parameter
/// (#1042): which of the event's dates the Games tab shows, on an event with
/// two or more. Once the event's dates are known, the tab shows the date it
/// names, or every date for `all`; where it names none, or none of the event's,
/// the default: the next date still to come, else every date. Each tab told
/// goes with the date the location is to name
/// ([EventGamesTabController.dateQuery]), so a tab change keeps it, and that
/// date is told on its own where it differs from the one last told or taken
/// from [date]. So the location names the date shown: the one the user
/// chooses; the default's, in place of a date the event doesn't have, or an
/// empty one, and of a date shown that the event no longer has; and none on an
/// event with no row. None stands for the default, so a location naming none
/// goes on naming none while the default shows, as when the row appears with a
/// date added. The sub-tab stays. Until the dates are known, the date told is
/// the one the location named, as it came; and so too a date the event's
/// cached dates can't show, with the default shown meanwhile, until a read of
/// the event has ended, and not failed: the cache can be older than the
/// server, as where the date was added since the event was last read. Where
/// the read brings it, it shows, even as what the read wrote reaches the
/// screen just after it ends. A later [date] that names another date than the
/// one last told or taken moves the Games tab there, as a later [tab] moves
/// the bars, and isn't told back, unless the location is to name another: then
/// that one is told. The screen is not built anew for it either.
///
/// ## Which actions it offers
///
/// The bloc works out what the viewer may do, and the screen offers it to a
/// viewer the role table gives it: the app bar's menu has Edit (#500), the
/// event's status changes (#502) and Delete (#501), the dates have their own
/// (#506), a poll's dates their answers (#507), who's coming has the viewer's
/// own answer to the invitation (#508), someone else's answer and removal
/// (#510) and inviting people (#1119), and the Games tab has offering a game
/// and taking it back (#516). It offers nothing on a nominated game (#518),
/// which the role table names.
///
/// ## The Games tab
///
/// Three sub-tabs (#945): Lineup, where it opens unless the location names
/// another (#856), then Nominations, then Pool, the games the attendees offer
/// to bring, one row per offered copy, with a search, a filter by person, the
/// shared filter sheet (#851), and Take back on the viewer's own rows
/// ([EventGamesTab], #516). The pool isn't cached: the [EventGamesBloc] holds
/// what was read last, and the tab filters it on the device. A pool row's
/// cover and lines open its quick look (#957), a pop-up of the copy's place in
/// this event, with its writes and, through [onOpenGame], View game.
///
/// On an event of two or more dates, a row of them above the sub-tabs
/// chooses which the tab shows (#1042): every date, or one. Lineup and
/// Nominations show that view's, and Pool the same games in every view,
/// with each row's Nominate for the view's scope and under its mode
/// (#519). Under a host-only view, where nothing can be nominated, the bar
/// has no Nominations while the view has no nominations the screen has
/// read: one made before the mode turned host-only keeps it. A Nominations
/// chosen as it goes, by a date chosen, a read, or a location that names
/// it, gives way to Lineup, which the location is told as a sub-tab chosen
/// is; a sub-tab still shown stays chosen, and focus on a sub-tab, or in
/// what one that went showed, stays on it or goes to the one chosen
/// ([EventGamesSectionBar]). Where it goes only because the answer isn't in
/// yet, before the nominations' first read has answered or while the
/// date's policy is still to come (#1063), the location goes on naming it
/// (#1066). Once the answer is in, the bar moves back to it where it now
/// shows and no sub-tab or tab was chosen meanwhile, no route is over the
/// page's, a pop-up or a page, and focus isn't in what Lineup shows, unless
/// Lineup's own read failed, taking no focus; otherwise the location is
/// told the sub-tab shown.
///
/// It is read the first time the tab shows on a ready event, or, where a read
/// of the event is running then, once that read ends, and so once; and again
/// each time a read of the event ends once the tab has shown, for the event
/// and the roster the detail shows then ([poolAttendeeIds]); and, once the
/// tab has shown, whenever those ids come to differ from the ids it was last
/// asked with, as when the roster a read wrote reaches the screen after the
/// read has ended. Never before the tab is opened, and never for ids that
/// are the same or for none. Each read is for every attendee's games where
/// the roster is a non-empty list, and otherwise the viewer's own
/// ([poolReadIds], #851). The viewer's own writes read it as they end: a run
/// of offers, however it ended, and a take-back unless it failed, which
/// changed nothing. A write the screen's re-check dropped reads nothing, and
/// Try again, on the failed state and on the stale-data banner, reads it as
/// the user asks. With nobody to read it for, nothing is read: where the roster
/// was read and withheld, the tab says the games aren't shown; where it
/// hasn't been read, as for an event cached from the list, the tab waits for
/// the event's read to bring it, and says it couldn't load the games if that
/// read fails, with Try again reading the event. A read that finds the
/// event gone reads the event again, as the poll's does, and a write that
/// ends while it does reads nothing.
///
/// The nominations (#517) aren't cached either: the [EventNominationsBloc]
/// holds what was read last. They are read when the pool is: the first time
/// the tab shows on a ready event, or once a read of the event running then
/// ends, and again each time a read of the event ends once the tab has
/// shown, for the event the detail shows then. They need no roster, so
/// they are read where it is withheld or not read yet too, and a roster
/// that changes reads nothing. The viewer's own writes change their rows
/// through the writes' answers, and the stale-data banner's Try again reads
/// them as the user asks. A read that finds the event gone reads the event
/// again, as the pool's does. They show on the tab's Nominations sub-tab, in
/// every state of the pool: a first read that fails says so there, with Try
/// again, and one that fails over nominations read before leaves them, for
/// the footer's stale-data banner to say.
///
/// The lineup (#519) isn't cached either: the [EventLineupBloc] holds what
/// was read last. It is read when the nominations are: the first time the
/// tab shows on a ready event, or once a read of the event running then
/// ends, and again each time a read of the event ends once the tab has
/// shown, which is how a supplier leaving, whose games ahead the server takes
/// out, reaches it. It is read again too as a nominations write puts a game
/// in it: a host's approval, a close of a vote that passed it, or a nominate
/// the server took straight into the lineup. It needs no roster. A read that
/// finds the event gone reads the event again, as the nominations' does. It
/// shows on the tab's Lineup sub-tab: a first read that fails says so there,
/// with Try again, and one that fails over games read before leaves them,
/// for the footer's stale-data banner to say.
///
/// The page's footer holds what answers the lists: how many games a run of
/// offers is offering while it is out, or how the pool's last write went, a
/// run of offers or a take-back, then how the viewer's last nominations write
/// went, a nominate, a vote or a withdrawal, or a host's approval, rejection
/// or close of a vote (#518), then how a host's last lineup write went, an
/// add or a removal (#519, #520), each with its own Dismiss, on either tab,
/// since a run can outlast the stay on Games; then, while Games is selected,
/// the stale-data banner of the sub-tab shown (#945), the pool's on Pool,
/// the nominations' on Nominations or the lineup's on Lineup, while what it
/// shows may be out of date. There each is on screen and heard however far
/// down the list the user is; what answers the whole screen stays in the
/// header.
///
/// *Offer games* is built where [onOfferGames] is given, the role table gives
/// the viewer `offerGame`, they have a row on the roster and the event takes
/// writes (`offerGamesGate`). It sits at the head of the Pool sub-tab, so it
/// is there in every state of the pool but the wait for a first answer and
/// the games being hidden. Where the viewer has answered Not going it is
/// disabled, saying why, and offline it is disabled, each throughout, its own
/// run included. It is disabled too while a read of the event runs, while the
/// screen's own request is out and while another of the pool's writes is,
/// except through the run its own press sent (below). Take back
/// is built wherever the gate isn't hidden, so a viewer who answered Not
/// going still has it, and it needs no [onOfferGames].
///
/// Offer games opens the page of the viewer's collection through
/// [onOfferGames], which shows the games the viewer already offers as checked
/// and disabled, so none is picked twice, and sends the games picked there once
/// it closes, in batches (#851): once a running read of the event has
/// ended, for the event, the viewer's row and the roster as the detail
/// shows them then, and not at all if the viewer may no longer
/// offer games, or has answered Not going meanwhile, which the footer says.
/// Take back is sent once a running read of the event has ended too, and only
/// if the viewer may still take games back and the game is still theirs and in
/// the pool; answering Not going doesn't stop it.
///
/// The Offer games button keeps its focus through the run it sent, which the
/// page hands it back as it closes (#607). While the run is out it stays
/// enabled, ignores presses and says it is offering. Once the run ends it is
/// available again, through the pool's read that follows it too, unless a
/// read of the event or the screen's own request holds it back as it does any
/// control.
///
/// ## Delete
///
/// An [EventActionsBloc] beside the detail's sends it (#501), straight to the
/// server, after a dialog that says it can't be undone and that nobody on the
/// event is told. It is offered only with a [remote] and an [onBack]: the
/// delete is never queued, and once the event is gone a screen that can't
/// leave has nowhere to go. The status changes, the dates' actions, the
/// viewer's answer and the roster's writes share the bloc, so they are
/// offered only there too. Where the menu offers Cancel, the dialog offers
/// *Cancel event instead*, which closes it and opens Cancel's (#502): a
/// cancel tells everyone and keeps the event.
///
/// Delete waits for the detail read, and the refresh banner's retry waits
/// for the delete: a read's answer landing after the delete would cache the
/// event again. A read that starts while the dialog is open holds the
/// delete back until it ends, and the delete is then sent if the event is
/// still there to delete. Done leaves with a snackbar, and the page holds its
/// last frame while the route leaves, since the removal's null would otherwise
/// draw not found under the exit. A done that lands under another route
/// stays, and falls to not found for the user to find on their way back.
/// Gone, refused and failed each show a
/// banner over the event, and the screen reads the event again where
/// [EventActionOutcome.rereads] says to.
///
/// The screen holds the actions' bloc, not a `BlocProvider`, so a delete the
/// user walks away from still ends (#464). Gone while one is out, the screen
/// keeps the bloc until the answer lands, and says it in a snackbar over the
/// page the user went to, in the words the screen would have used: that the
/// event was deleted, that it already was, or, since the banner went with the
/// screen, why it wasn't. Then it closes the bloc, through `closeWhenSettled`.
/// An answer that lands while the route is still on its way out is said the
/// same way. That late answer never calls [onBack]: the user has already
/// gone. No answer is said once [session] has ended, whether the screen is
/// gone or still leaving: it is no news to whoever signs in next (#694). Any
/// other request's end is a banner over the event, which went with the
/// screen, so nothing is said of it. The bloc closes either way.
///
/// ## The event's status
///
/// The menu offers Cancel or Reopen, then Archive or Unarchive, by the
/// status worked out from the dates as the page builds and by what the
/// viewer's role holds (#502): Cancel until the event is cancelled or
/// archived, Reopen once it is cancelled, Archive once it is cancelled or
/// has ended, and Unarchive once it is archived, which offers nothing else
/// until it is unarchived. Each goes straight to the server, so it waits
/// for a connection, for a running read and for a request already out, as
/// Delete does, disabled in the menu meanwhile.
///
/// Cancel asks for an optional reason, and Reopen asks first, since both
/// tell everyone on the event. Archive and Unarchive tell nobody and undo
/// each other in one tap, so they go at once. Each is sent once a read
/// that started meanwhile has ended, with the id the detail shows then,
/// and only if the menu would still offer it then: a sync can have changed
/// the status or the viewer's role while a dialog was open, and a date can
/// have ended. Every end shows a banner, done included, and is read again
/// as [EventActionOutcome.rereads] says. None leaves the screen: an
/// archived event stays, and offers Unarchive.
///
/// ## Edit
///
/// The menu's first item opens the page for editing the event (#500),
/// through [onEdit], where the role table gives the viewer `edit`: the host,
/// a co-host, an organizer or a moderator, or a household owner or admin on
/// the household's event. An organizer or a moderator holds no status
/// change and no Delete, so their menu holds Edit alone. It is offered only
/// where the menu is, with a [remote] and an [onBack], and only with an
/// [onEdit].
///
/// The page's save goes straight to the server, so Edit waits for a
/// connection, and for a running read and a request already out, as the
/// menu's writes do: a read's answer landing after the save would cache the
/// event as it was. The page sends the edit and says how it went, so none of
/// it reaches this screen's banner. Once the page has closed the screen reads
/// the event again, since the server works out other fields from an edit,
/// and one it refused may mean the viewer's role has changed. Not once the
/// screen has gone.
///
/// ## Dates
///
/// Each date has a menu of what its status and the viewer's role allow, and
/// *Add a date* sits under the dates where the event takes another (#506).
/// Each choice opens its dialog. If a read started while it was open, the
/// request waits for that read to end, as Delete's does, since the read's
/// answer landing after the write would put the date back as it was
/// (#589). Dropped, an add or edit would take what the user typed with it.
/// It is sent with the id of the event the screen shows then, and not at
/// all if that event was cancelled or archived meanwhile, which the server
/// would still let a date be edited or removed on (backend#956), or if the
/// viewer's role no longer allows it, which for a confirm, decline or
/// cancel the server doesn't check (backend#979). Nor if the date no longer
/// offers it then, as one that passed while its confirm's dialog was open,
/// which the server would still confirm (backend#1005, #655). Removing a
/// Confirmed date asks once, and is a cancel and then a remove (#446).
///
/// Every end shows a banner, done included, since the screen stays, and
/// each is read again as [EventActionOutcome.rereads] says: the server
/// derives the event's status from its dates.
///
/// On a poll, Confirm offers to decline the other proposed dates in the
/// same step (#507). The dates declined are the others proposed as the
/// event stands once the confirm is sent.
///
/// ## The poll
///
/// On a poll with a proposed date, each proposed date shows the viewer's
/// answer, its tallies, the leader's mark and how many haven't answered,
/// from an [EventPollBloc] beside the actions' (#507). The summary isn't
/// cached, so it is read when the poll first shows and again each time a
/// detail read ends, for the event the detail shows then and only while
/// it still shows a poll the server knows. Offline, the dates show from
/// the cache and the poll says it couldn't load, with a retry.
///
/// A vote goes out at once, and waits for no read: no read can overwrite
/// it, so the chips stay enabled while one runs, and a keyboard user on one
/// keeps their place. They wait for a date write or Delete, as the dates'
/// menus do, and for the viewer's own answers to be read. A vote's end other
/// than done shows a banner of its own, and reads the event again where
/// [EventActionOutcome.rereads] says to: a date no longer open for answers
/// has been confirmed, declined or cancelled meanwhile. A poll read that
/// finds the event gone reads it again too, since nothing else would tell
/// the screen. Either read waits for a running read to end, whose answer may
/// predate what the vote or the poll found, and for a date write or Delete
/// (#589), and isn't made once the event is deleted (#501). *Who answered*
/// opens a page of everyone's answers, through [onWhoAnswered], where the
/// roster can be read.
///
/// ## Your answer
///
/// Who's coming offers the viewer Going, Maybe and Not going, and a note to
/// go with their answer, where the role table gives them `rsvp` and the
/// event takes date writes: not once it is cancelled or archived (#508).
/// Elsewhere their answer shows on their row, as everyone's does. The write
/// names their row on the cached roster, so an event opened before a read
/// cached one offers nothing yet. Each goes straight to the server, so it
/// waits for a connection, for a running read and for a request already
/// out, as the dates' controls do, and the control pressed keeps its focus
/// through the write and the read it starts ([EventRsvpControls]).
///
/// Going and Maybe go at once. Not going asks first, since it pauses the
/// games the viewer nominated and takes the ones they offered off the dates
/// ahead. Coming back brings the nominations back, but not the games they
/// offered. The note opens a dialog, and goes with the answer they have. If a
/// read started while a dialog was open, the write waits for it to end, as a
/// date's does, and is sent for the event and the row the detail shows then.
/// Not at all if the event was cancelled or archived meanwhile, or the viewer
/// was taken off it. Every end shows a banner, done included, and is read
/// again as [EventActionOutcome.rereads] says, which reads a poll again too:
/// whether the viewer's answers on its dates count follows their answer.
///
/// ## The roster
///
/// Each other person on who's coming that the viewer may act on has a menu
/// beside them (#510): Going, Maybe and Not going, their current answer
/// checked and disabled, then *Remove from event*. The role table decides
/// whose and which: no Remove on the host's row, and an organizer or a
/// moderator removes only those who attend. The menus show only where the
/// role table gives the viewer the roster and the event takes date writes:
/// not once it is cancelled or archived. Each item goes straight to the
/// server, so it waits for a connection, for a running read and for a
/// request already out, as the dates' do.
///
/// Remove always asks first, naming them and saying what it does to the
/// games they're bringing and to their votes. Not going asks first too, as
/// the viewer's own does. Going and Maybe go at once, and send no note, so
/// theirs stays. If a read started while a dialog was open, the write waits
/// for it to end, and is sent for the row the detail shows then. Not at all
/// if the row has left, its menu would no longer offer the write, or the
/// event was cancelled meanwhile, and the banner says the roster changed.
/// An answer the row already has sends nothing. Every end shows a banner,
/// done included, and is read again as [EventActionOutcome.rereads] says.
///
/// ## Invites
///
/// Nobody is put on the roster directly: they are invited, and join by
/// accepting (#1119). *Invite* sits under the viewer's own answer, over the
/// roster, where the role table gives the viewer a role to offer
/// (`eventInviteRolesFor`), both invite clients are given ([inviteRemote],
/// [partyInvites]) and there is a way to the page ([onInvite]). It doesn't
/// follow the roster: an owner or admin of the event's household who
/// doesn't attend is shown no roster, and may still invite. A participant
/// has it only while the event's rules let members invite. Nobody has it
/// once the event is cancelled or archived, as nobody could add to one:
/// the server would take the invite, and seat whoever accepted it.
///
/// The page answers with one person, the role they'll have and a message,
/// and the screen sends the invite once the page has closed. Not if the
/// viewer may no longer offer that role by then, or the event was cancelled
/// or archived meanwhile. The banner then says nothing was sent, and which
/// role they can no longer give, since the same person can still be invited
/// with another, or that they can no longer invite, where no role is left.
/// Whether the person is already coming or already invited is the server's
/// to say, with a 409. The button keeps its focus through the send, which
/// the page hands it back as it closes (#607). A send writes nothing to the
/// cache, so it doesn't wait for a running read, and its end reads the
/// event again only when the server says members' invites are off, where
/// the read brings the rules and the button goes, or answers a 404, where
/// it finds out whether the event went.
///
/// The event's host, a co-host, and an owner or admin of its household
/// also see the open invites under who's coming ([EventInvitesSection]),
/// read once the screen learns the viewer is one of them, on a cancelled or
/// archived event too, where what is open can still be revoked. Each open row
/// offers *Withdraw*, on an invite the viewer sent, or *Revoke*, on anyone
/// else's, and asks first. The viewer is whom [viewerUserId] answers,
/// asked again with each thing the event shows, or the user of their own
/// row on the event while the shell names nobody.
///
/// One banner in the page's header says how the last send, revoke or
/// withdraw ended, until dismissed or replaced. Focus on a row's action as
/// its row leaves, or on Invite as it goes, moves to the banner's Dismiss,
/// and from Dismiss, as the banner goes, to the page's title, which Tab
/// skips.
///
/// ## The clock
///
/// Nothing writes to the cache as time passes, so the page is built again at
/// its next time boundary: the event's start or end, or a proposed date
/// passing (#502, #655), or an open nomination's deadline passing (#517).
/// The status line, the menu, the dates' controls and a nomination's
/// deadline line move on with the clock while the screen is open, with no
/// read.
///
/// ## Not found is an answer
///
/// The server answers 404 for an event that was deleted and for one this
/// user may no longer read, and does not say which, so neither does the
/// screen.
class EventDetailScreen extends StatelessWidget {
  const EventDetailScreen({
    required this.eventId,
    required this.repository,
    required this.session,
    this.remote,
    this.confirmSession,
    this.households,
    this.householdRole,
    this.onBack,
    this.onWhoAnswered,
    this.onEdit,
    this.inviteRemote,
    this.partyInvites,
    this.viewerUserId,
    this.onInvite,
    this.onOfferGames,
    this.onOpenGame,
    this.now,
    this.tab,
    this.date,
    this.onLocationChanged,
    super.key,
  });

  /// Key on the first-read spinner.
  static const Key loadingKey = Key('event_detail.loading');

  /// Key on the not-found surface.
  static const Key notFoundKey = Key('event_detail.not_found');

  /// Key on the not-found surface's way back to the events.
  static const Key notFoundBackKey = Key('event_detail.not_found_back');

  /// Key on the failed-read surface.
  static const Key errorKey = Key('event_detail.error');

  /// Key on the failed-read surface's retry button.
  static const Key errorRetryKey = Key('event_detail.error_retry');

  /// Key on the couldn't-refresh banner.
  static const Key refreshBannerKey = Key('event_detail.refresh_banner');

  /// Key on the banner's retry button.
  static const Key refreshRetryKey = Key('event_detail.refresh_retry');

  /// Key on the dates section.
  static const Key datesKey = Key('event_detail.dates');

  /// Key on the who's-coming section.
  static const Key attendeesKey = Key('event_detail.attendees');

  /// Key on one answer's group of the who's-coming section (#508). A status
  /// this client doesn't know keys the Other answers group.
  static Key attendeeGroupKey(EventParticipationStatus status) =>
      Key('event_detail.attendees_${status.name}');

  /// Key on one of the viewer's answer chips (#508).
  static Key rsvpAnswerKey(EventParticipationStatus status) =>
      Key('event_detail.rsvp_${status.name}');

  /// Key on the viewer's *Add a note* or *Edit note* button (#508).
  static const Key rsvpNoteKey = Key('event_detail.rsvp_note');

  /// Key on the Not going dialog's confirm button (#508).
  static const Key rsvpNotGoingConfirmKey = Key(
    'event_detail.rsvp_not_going_confirm',
  );

  /// Key on the note dialog's field (#508).
  static const Key rsvpNoteFieldKey = Key('event_detail.rsvp_note_field');

  /// Key on the note dialog's Save note button (#508).
  static const Key rsvpNoteSaveKey = Key('event_detail.rsvp_note_save');

  /// Key on the menu button beside someone on the roster (#510), by their
  /// row's id.
  static Key attendeeMenuKey(String attendeeId) =>
      Key('event_detail.attendee_menu_$attendeeId');

  /// Key on one item of a roster row's menu: [item] is `going`, `maybe`,
  /// `notGoing` or `remove`.
  static Key attendeeActionKey(String attendeeId, String item) =>
      Key('event_detail.attendee_${item}_$attendeeId');

  /// Key on the remove dialog's Remove button (#510).
  static const Key attendeeRemoveConfirmKey = Key(
    'event_detail.attendee_remove_confirm',
  );

  /// Key on the Not going dialog's confirm button, when the answer is set for
  /// someone else (#510).
  static const Key attendeeNotGoingConfirmKey = Key(
    'event_detail.attendee_not_going_confirm',
  );

  /// Key on who's coming's *Invite* button (#1119).
  static const Key inviteKey = Key('event_detail.invite');

  /// Key on the open invites section (#1119).
  static const Key invitesKey = Key('event_detail.invites');

  /// Key on the open invites' *Try again*, after a read of them failed.
  static const Key invitesRetryKey = Key('event_detail.invites_retry');

  /// Key on the open invites' *Load more*.
  static const Key invitesMoreKey = Key('event_detail.invites_more');

  /// Key on one open invite's row (#1119), by the invite's id.
  static Key inviteRowKey(String inviteId) =>
      Key('event_detail.invite_$inviteId');

  /// Key on the *Revoke* under someone else's invite, by the invite's id.
  static Key inviteRevokeKey(String inviteId) =>
      Key('event_detail.invite_revoke_$inviteId');

  /// Key on the *Withdraw* under the viewer's own invite, by the invite's
  /// id.
  static Key inviteWithdrawKey(String inviteId) =>
      Key('event_detail.invite_withdraw_$inviteId');

  /// Key on the revoke dialog's Revoke button (#1119).
  static const Key inviteRevokeConfirmKey = Key(
    'event_detail.invite_revoke_confirm',
  );

  /// Key on the withdraw dialog's Withdraw button (#1119).
  static const Key inviteWithdrawConfirmKey = Key(
    'event_detail.invite_withdraw_confirm',
  );

  /// Key on the banner that says how the last invite's send, revoke or
  /// withdraw ended (#1119).
  static const Key inviteOutcomeKey = Key('event_detail.invite_outcome');

  /// Key on that banner's Dismiss.
  static const Key inviteOutcomeDismissKey = Key(
    'event_detail.invite_outcome_dismiss',
  );

  /// Key on the tab bar (#516), Details and Games, where the screen shows it.
  static const Key tabBarKey = Key('event_detail.tab_bar');

  /// Key on one tab of the bar (#516).
  static Key tabKey(EventDetailTab tab) => Key('event_detail.tab_${tab.name}');

  /// Key on the Games tab's sub-tab bar (#945), Lineup, Nominations and Pool,
  /// where the tab shows it.
  static const Key sectionBarKey = Key('event_detail.section_bar');

  /// Key on one sub-tab of the Games tab's bar (#945).
  static Key sectionTabKey(EventGamesSection section) =>
      Key('event_detail.section_${section.name}');

  /// Key on the chip of one date in the Games tab's row of dates (#1042), or,
  /// for a null [occurrenceId], on Every date's.
  static Key dateChipKey(String? occurrenceId) =>
      Key('event_detail.date_${occurrenceId ?? 'all'}');

  /// Key on what the Games tab shows under the bar (#516).
  static const Key gamesBodyKey = Key('event_detail.games_body');

  /// Key on the Games tab's search field (#516).
  static const Key poolSearchKey = Key('event_detail.pool_search');

  /// Key on the Games tab's People button, which opens *Whose games*.
  static const Key poolPeopleKey = Key('event_detail.pool_people');

  /// Key on the Games tab's "Not mine" chip.
  static const Key poolNotMineKey = Key('event_detail.pool_not_mine');

  /// Key on one person's chip in *Whose games*, by their roster row's id.
  static Key poolPersonKey(String attendeeId) =>
      Key('event_detail.pool_person_$attendeeId');

  /// Key on *Whose games*' switch that leaves the people chosen out.
  static const Key poolLeaveOutKey = Key('event_detail.pool_leave_out');

  /// Key on the chip under the search field for a person chosen, by their
  /// roster row's id.
  static Key poolInUseKey(String attendeeId) =>
      Key('event_detail.pool_in_use_$attendeeId');

  /// Key on one row of the pool, by the offered game's id.
  static Key poolRowKey(String offeredGameId) =>
      Key('event_detail.pool_row_$offeredGameId');

  /// Key on a row's Take back, by the offered game's id.
  static Key poolTakeBackKey(String offeredGameId) =>
      Key('event_detail.pool_take_back_$offeredGameId');

  /// Key on the Take back button of the dialog that asks before someone
  /// else's game is taken back (#518).
  static const Key poolTakeBackConfirmKey = Key(
    'event_detail.take_back_theirs_confirm',
  );

  /// Key on that dialog's Keep it button (#518).
  static const Key poolTakeBackKeepKey = Key(
    'event_detail.take_back_theirs_keep',
  );

  /// Key on a row's Nominate (#517), by the offered game's id.
  static Key poolNominateKey(String offeredGameId) =>
      Key('event_detail.pool_nominate_$offeredGameId');

  /// Key on a row's status line while it says "Nominated" (#517, #946), by
  /// the offered game's id: the row supplies a live nomination that its
  /// Nominate doesn't say.
  static Key poolNominatedKey(String offeredGameId) =>
      Key('event_detail.pool_nominated_$offeredGameId');

  /// Key on a row's cover and lines, the button that opens its quick look
  /// (#957), by the offered game's id.
  static Key poolRowHeadKey(String offeredGameId) =>
      Key('event_detail.pool_row_head_$offeredGameId');

  /// Key on the quick look's content (#957). One is open at a time.
  static const Key quickLookKey = Key('event_detail.quick_look');

  /// Key on the quick look's line saying its entry has left (#957).
  static const Key quickLookGoneKey = Key('event_detail.quick_look_gone');

  /// Key on the quick look's View game (#957).
  static const Key quickLookOpenGameKey = Key(
    'event_detail.quick_look_open_game',
  );

  /// Key on the Nominate in an offered copy's quick look (#957).
  static const Key quickLookNominateKey = Key(
    'event_detail.quick_look_nominate',
  );

  /// Key on the Take back in an offered copy's quick look (#957).
  static const Key quickLookTakeBackKey = Key(
    'event_detail.quick_look_take_back',
  );

  /// Key on a nomination row's cover and lines, the button that opens its
  /// quick look (#957), by the nomination's id.
  static Key nominationRowHeadKey(String nominationId) =>
      Key('event_detail.nomination_row_head_$nominationId');

  /// Key on a nomination's quick look's lines, the one node they are read
  /// as, which takes focus when a write's button goes with its write (#957).
  static const Key quickLookLinesKey = Key('event_detail.quick_look_lines');

  /// Key on the Withdraw in a nomination's quick look (#957).
  static const Key quickLookWithdrawKey = Key(
    'event_detail.quick_look_withdraw',
  );

  /// Key on a host's Approve in a nomination's quick look (#957).
  static const Key quickLookApproveKey = Key(
    'event_detail.quick_look_approve',
  );

  /// Key on a host's Reject in a nomination's quick look (#957).
  static const Key quickLookRejectKey = Key('event_detail.quick_look_reject');

  /// Key on a host's Close vote in a nomination's quick look (#957).
  static const Key quickLookCloseVoteKey = Key(
    'event_detail.quick_look_close_vote',
  );

  /// Key on *Who voted* in a nomination's quick look (#957).
  static const Key quickLookVotersKey = Key('event_detail.quick_look_voters');

  /// Key on *See in lineup* in the quick look of a nomination that put its
  /// game in the lineup (#519).
  static const Key quickLookOpenLineupKey = Key(
    'event_detail.quick_look_open_lineup',
  );

  /// Key on a pool row's Add to lineup (#519), its main action under a
  /// host-only view, by the offered game's id.
  static Key poolAddToLineupKey(String offeredGameId) =>
      Key('event_detail.pool_add_to_lineup_$offeredGameId');

  /// Key on the Add to lineup in an offered copy's quick look (#519).
  static const Key quickLookAddToLineupKey = Key(
    'event_detail.quick_look_add_to_lineup',
  );

  /// Key on the Lineup sub-tab's Add a game (#519).
  static const Key lineupAddKey = Key('event_detail.lineup_add');

  /// Key on the pop-up Add a game opens, which picks a game from the pool
  /// (#519).
  static const Key lineupPickerKey = Key('event_detail.lineup_picker');

  /// Key on that pop-up's Try again, where the pool couldn't be read (#519).
  static const Key lineupPickerRetryKey = Key(
    'event_detail.lineup_picker_retry',
  );

  /// Key on one game of that pop-up, by the offered game's id (#519).
  static Key lineupPickKey(String offeredGameId) =>
      Key('event_detail.lineup_pick_$offeredGameId');

  /// Key on one choice of the add dialog's date (#519): the date's id, or
  /// null for the whole event.
  static Key addToLineupScopeKey(String? occurrenceId) =>
      Key('event_detail.add_to_lineup_scope_${occurrenceId ?? 'event'}');

  /// Key on one choice of the add dialog's role (#519): on the choice's
  /// label, inside its segment.
  static Key addToLineupRoleKey(ScheduledGameRole role) =>
      Key('event_detail.add_to_lineup_role_${role.name}');

  /// Key on the add dialog's field for a Filler's longest play (#519).
  static const Key addToLineupMinutesKey = Key(
    'event_detail.add_to_lineup_minutes',
  );

  /// Key on the add dialog's note field (#519).
  static const Key addToLineupNotesKey = Key(
    'event_detail.add_to_lineup_notes',
  );

  /// Key on the add dialog's Add to lineup button (#519).
  static const Key addToLineupConfirmKey = Key(
    'event_detail.add_to_lineup_confirm',
  );

  /// Key on Don't add, in the dialog that asks again before an add whose
  /// date started while the add dialog was open (#519).
  static const Key addToLineupStartedKeepKey = Key(
    'event_detail.add_to_lineup_started_keep',
  );

  /// Key on Add to lineup, in the dialog that asks again before an add whose
  /// date started while the add dialog was open (#519).
  static const Key addToLineupStartedConfirmKey = Key(
    'event_detail.add_to_lineup_started_confirm',
  );

  /// Key on the count of the games the filter keeps.
  static const Key poolCountKey = Key('event_detail.pool_count');

  /// Key on the banner in the footer saying how the pool's last write went:
  /// a run of offers, or a take-back.
  static const Key poolOutcomeKey = Key('event_detail.pool_outcome');

  /// Key on the line in the footer saying how many games a run of offers is
  /// offering.
  static const Key poolProgressKey = Key('event_detail.pool_progress');

  /// Key on the footer's banner saying the games shown may be out of date,
  /// after a read of the pool failed.
  static const Key poolRefreshBannerKey = Key(
    'event_detail.pool_refresh_banner',
  );

  /// Key on the retry of a pool read that failed: the failed state's, or the
  /// refresh banner's over games read before. Never both at once.
  static const Key poolRetryKey = Key('event_detail.pool_retry');

  /// Key on Clear filters, where the filter leaves no game.
  static const Key poolClearFiltersKey = Key(
    'event_detail.pool_clear_filters',
  );

  /// Key on one row of the Games tab's Lineup sub-tab (#519), by the lineup
  /// game's id.
  static Key lineupRowKey(String lineupGameId) =>
      Key('event_detail.lineup_$lineupGameId');

  /// Key on a lineup row's cover and lines, the button that opens its quick
  /// look (#519, #957), by the lineup game's id.
  static Key lineupRowHeadKey(String lineupGameId) =>
      Key('event_detail.lineup_row_head_$lineupGameId');

  /// Key on the footer's banner saying the lineup shown may be out of date,
  /// after a read of it failed (#519).
  static const Key lineupRefreshBannerKey = Key(
    'event_detail.lineup_refresh_banner',
  );

  /// Key on the retry of a lineup read that failed (#519): the Lineup
  /// sub-tab's failed state's, with none read before, or the footer's
  /// refresh banner's, over games read before. Never both at once.
  static const Key lineupRetryKey = Key('event_detail.lineup_retry');

  /// Key on the banner in the footer saying how the viewer's last
  /// nominations write went (#517): a nominate, a vote or a withdrawal, or a
  /// host's approval, rejection or close of a vote (#518).
  static const Key nominationsOutcomeKey = Key(
    'event_detail.nominations_outcome',
  );

  /// Key on a lineup row's Remove from lineup (#520), its main action, by
  /// the lineup game's id.
  static Key lineupRemoveKey(String lineupGameId) =>
      Key('event_detail.lineup_remove_$lineupGameId');

  /// Key on the Remove from lineup in a lineup game's quick look (#520).
  static const Key quickLookLineupRemoveKey = Key(
    'event_detail.quick_look_lineup_remove',
  );

  /// Key on the Remove from lineup button of the dialog that asks before a
  /// game is taken out of the lineup (#520).
  static const Key lineupRemoveConfirmKey = Key(
    'event_detail.lineup_remove_confirm',
  );

  /// Key on that dialog's Keep it button (#520).
  static const Key lineupRemoveKeepKey = Key('event_detail.lineup_remove_keep');

  /// Key on the banner in the footer saying how a host's last lineup write
  /// went (#519, #520): an add or a removal.
  static const Key lineupOutcomeKey = Key('event_detail.lineup_outcome');

  /// Key on the footer's banner saying the nominations shown may be out of
  /// date, after a read of them failed (#517).
  static const Key nominationsRefreshBannerKey = Key(
    'event_detail.nominations_refresh_banner',
  );

  /// Key on the retry of a nominations read that failed (#517): the
  /// Nominations section's failed state's, with none read before, or the
  /// footer's refresh banner's, over nominations read before. Never both at
  /// once.
  static const Key nominationsRetryKey = Key('event_detail.nominations_retry');

  /// Key on one row of the Games tab's Nominations section (#517), by the
  /// nomination's id.
  static Key nominationRowKey(String nominationId) =>
      Key('event_detail.nomination_$nominationId');

  /// Key on one choice of a nomination's vote control (#517), by the
  /// nomination's id and the vote it casts: on the choice's label, inside
  /// its segment.
  static Key nominationVoteKey(String nominationId, VoteType voteType) =>
      Key('event_detail.nomination_vote_${voteType.name}_$nominationId');

  /// Key on a nomination's *Add a note* or *Edit note* button (#517), by
  /// the nomination's id.
  static Key nominationNoteKey(String nominationId) =>
      Key('event_detail.nomination_note_$nominationId');

  /// Key on the vote's note dialog's field (#517).
  static const Key nominationNoteFieldKey = Key(
    'event_detail.nomination_note_field',
  );

  /// Key on the vote's note dialog's Save note button (#517).
  static const Key nominationNoteSaveKey = Key(
    'event_detail.nomination_note_save',
  );

  /// Key on the withdraw dialog's Withdraw button (#517).
  static const Key withdrawConfirmKey = Key('event_detail.withdraw_confirm');

  /// Key on the withdraw dialog's Keep it button (#517).
  static const Key withdrawKeepKey = Key('event_detail.withdraw_keep');

  /// Key on the confirming button of the dialog that asks before a host's
  /// approval, rejection or close of a vote (#518): Approve, Reject or Close
  /// vote.
  static const Key hostDecisionConfirmKey = Key(
    'event_detail.host_decision_confirm',
  );

  /// Key on that dialog's Not yet button (#518).
  static const Key hostDecisionKeepKey = Key(
    'event_detail.host_decision_keep',
  );

  /// Key on the Nominations section's Filters button (#517), which opens
  /// the nominations' filters.
  static const Key nominationsFiltersKey = Key(
    'event_detail.nominations_filters',
  );

  /// Key on the Nominations section's Sort button (#517), which opens the
  /// menu of orders.
  static const Key nominationsSortKey = Key('event_detail.nominations_sort');

  /// Key on one order in the nominations' Sort menu (#517).
  static Key nominationsSortItemKey(NominationSort sort) =>
      Key('event_detail.nominations_sort_${sort.name}');

  /// Key on one status chip in the nominations' filters (#517).
  static Key nominationsStatusKey(NominationStatusGroup group) =>
      Key('event_detail.nominations_status_${group.name}');

  /// Key on one choice of the nominations' date filter (#517): any date
  /// (null), the whole event, or one date by its id.
  static Key nominationsDateKey(NominationScope? scope) => Key(
    'event_detail.nominations_date_${switch (scope) {
      null => 'any',
      WholeEventScope() => 'event',
      DateScope(:final occurrenceId) => occurrenceId,
    }}',
  );

  /// Key on the nominations' filters' Mine switch (#517).
  static const Key nominationsMineKey = Key('event_detail.nominations_mine');

  /// Key on the nominations' filters' Not voted yet switch (#517).
  static const Key nominationsNotVotedKey = Key(
    'event_detail.nominations_not_voted',
  );

  /// Key on the chip under the nominations' Filters for one filter in use
  /// (#517): `status_<group>`, `date`, `mine` or `not_voted`.
  static Key nominationsInUseKey(String id) =>
      Key('event_detail.nominations_in_use_$id');

  /// Key on the count of the nominations shown (#517).
  static const Key nominationsCountKey = Key('event_detail.nominations_count');

  /// Key on Clear filters, where the nominations' filter leaves none (#517).
  static const Key nominationsClearFiltersKey = Key(
    'event_detail.nominations_clear_filters',
  );

  /// Key on the Games tab's Offer games button.
  static const Key offerGamesKey = Key('event_detail.offer_games');

  /// Key on the viewer's role line.
  static const Key roleKey = Key('event_detail.role');

  /// Key on the app bar's More actions button (#501).
  static const Key moreActionsKey = Key('event_detail.more_actions');

  /// Key on the menu's Edit item (#500).
  static const Key editKey = Key('event_detail.edit');

  /// Key on the menu's Delete item.
  static const Key deleteKey = Key('event_detail.delete');

  /// Key on the delete dialog's confirm button.
  static const Key deleteConfirmKey = Key('event_detail.delete_confirm');

  /// Key on the delete dialog's *Cancel event instead* (#502).
  static const Key cancelInsteadKey = Key('event_detail.cancel_instead');

  /// Key on the menu's Cancel item (#502).
  static const Key cancelKey = Key('event_detail.cancel');

  /// Key on the cancel dialog's reason field.
  static const Key cancelReasonKey = Key('event_detail.cancel_reason');

  /// Key on the cancel dialog's confirm button.
  static const Key cancelConfirmKey = Key('event_detail.cancel_confirm');

  /// Key on the menu's Reopen item (#502).
  static const Key reopenKey = Key('event_detail.reopen');

  /// Key on the reopen dialog's confirm button.
  static const Key reopenConfirmKey = Key('event_detail.reopen_confirm');

  /// Key on the menu's Archive item (#502).
  static const Key archiveKey = Key('event_detail.archive');

  /// Key on the menu's Unarchive item (#502).
  static const Key unarchiveKey = Key('event_detail.unarchive');

  /// Key on the banner saying how the last action went.
  static const Key actionOutcomeKey = Key('event_detail.action_outcome');

  /// Key on a date's menu button (#506), by the date's id.
  static Key dateMenuKey(String occurrenceId) =>
      Key('event_detail.date_menu_$occurrenceId');

  /// Key on one item of a date's menu.
  static Key dateActionKey(String occurrenceId, EventAction action) =>
      Key('event_detail.date_${action.name}_$occurrenceId');

  /// Key on the dates' *Add a date* button.
  static const Key addDateKey = Key('event_detail.add_date');

  /// Key on one of a proposed date's answer chips (#507).
  static Key pollAnswerKey(
    String occurrenceId,
    AvailabilityResponse response,
  ) => Key('event_detail.poll_${response.name}_$occurrenceId');

  /// Key on a proposed date's tallies line.
  static Key pollTalliesKey(String occurrenceId) =>
      Key('event_detail.poll_tallies_$occurrenceId');

  /// Key on a proposed date's leader mark: the leader, or tied.
  static Key pollLeaderKey(String occurrenceId) =>
      Key('event_detail.poll_leader_$occurrenceId');

  /// Key on *Confirm this date*, under the leading date.
  static Key confirmLeaderKey(String occurrenceId) =>
      Key('event_detail.confirm_leader_$occurrenceId');

  /// Key on the banner saying how the last vote went.
  static const Key pollOutcomeKey = Key('event_detail.poll_outcome');

  /// Key on the retry of a poll read that failed.
  static const Key pollRetryKey = Key('event_detail.poll_retry');

  /// Key on the dates' *Who answered* button.
  static const Key whoAnsweredKey = Key('event_detail.who_answered');

  /// Key on the Confirm dialog's *Also decline the other proposed dates*:
  /// the dialog's own key, named here beside the screen's others.
  static const Key declineOthersKey = EventDateDialogKeys.declineOthers;

  /// The event to show.
  final String eventId;

  /// The user-session event repository, which the screen's read and delete
  /// write to.
  final EventRepository repository;

  /// The user session this screen was opened in, from the same container as
  /// [repository] and [remote]. A delete that ends after the screen is gone
  /// is said only while it is live (#694).
  final SessionLease session;

  /// The per-server event client, for the read every open makes, the retry
  /// and the delete (#501). Null reads nothing and offers neither a retry nor
  /// Delete: the screen shows the cache alone.
  final EventRemoteDataSource? remote;

  /// Whether the session is still the user [repository] belongs to, asked
  /// before the read or the delete goes out and before the read's answer is
  /// written (#432). Null, as on native, is always yes.
  final Future<bool> Function()? confirmSession;

  /// The cached households, for the header's household name. Null names
  /// none, and is never waited on.
  final Stream<List<Household>>? households;

  /// The viewer's role in a household, for what they may do to its events
  /// without attending. Null gives household roles no say.
  final Future<HouseholdRole?> Function(String householdId)? householdRole;

  /// Returns to the events, with this screen's context: from the not-found
  /// state, as that surface's primary action, and after a delete (#501), but
  /// not after one that lands once the user has left the screen (#464). The
  /// feature package doesn't know the route table. Null offers neither that
  /// button nor Delete, and the app bar's back button still leaves.
  final void Function(BuildContext context)? onBack;

  /// Opens the page of who answered the poll (#507), with this screen's
  /// context: the feature package doesn't know the route table. Null
  /// offers no *Who answered*, as does a roster that isn't read yet or isn't
  /// visible.
  final void Function(BuildContext context)? onWhoAnswered;

  /// Opens the page for editing the event (#500), with this screen's
  /// context, and completes once it has closed, when the screen reads the
  /// event again: the feature package doesn't know the route table. Null
  /// offers no Edit.
  final Future<void> Function(BuildContext context)? onEdit;

  /// The per-server client for the event's invites (#1119): sending one,
  /// the list of open ones and revoking another person's. Null, or a null
  /// [partyInvites], offers neither Invite nor the list.
  final EventInviteRemoteDataSource? inviteRemote;

  /// The per-server client an inviter takes back their own invite through
  /// (#1119), from the same container as [inviteRemote].
  final PartyInviteRemoteDataSource? partyInvites;

  /// Answers the signed-in user's id, which tells the viewer's own invites,
  /// which they withdraw, from other people's, which they revoke (#1119).
  ///
  /// A function, asked again with each thing the event shows, because the
  /// answer can come late: a screen built while its session is still being
  /// set up hears null, and nothing builds it again once the session names
  /// its user. While it answers null, and where the shell has nobody to ask
  /// (a null function), the screen takes the user of the viewer's own row
  /// on the event, and with neither, the open invites show with no action.
  final String? Function()? viewerUserId;

  /// Opens the invite page (#1119) with [InviteToEventArgs], with this
  /// screen's context, and completes with whom it picked, their role and a
  /// message, or null on back: the feature package doesn't know the route
  /// table. Null offers no *Invite*; the open invites still show.
  final Future<EventInviteRequest?> Function(
    BuildContext context,
    InviteToEventArgs args,
  )?
  onInvite;

  /// Opens the Offer games page (#516) with [OfferGamesArgs], with this
  /// screen's context, and completes with the games picked, or null on
  /// back: the feature package doesn't know the route table. Null builds no
  /// Offer games button; Take back doesn't need it.
  final Future<List<OfferPick>?> Function(
    BuildContext context,
    OfferGamesArgs args,
  )?
  onOfferGames;

  /// Opens a game's page from a Games tab quick look's View game (#957),
  /// with the quick look's own context, which outlives the row it was
  /// opened from, and the game's id: the feature package doesn't know the
  /// route table. The quick look stays until the page has arrived over it
  /// (`showBgePopup`). Null offers no View game.
  final OpenEventGame? onOpenGame;

  /// The clock that decides whether a date is this year's, whether a
  /// proposed one has passed, and where the event stands as its dates pass,
  /// which picks the menu's status changes (#502, #655). Defaults to the
  /// device's.
  final DateTime Function()? now;

  /// The tab the location names, as its `tab` parameter carries it, read by
  /// [EventScreenTab.parse] (#856). See "The tab and the location" above.
  final String? tab;

  /// The date the location names beside [tab], as its `date` parameter
  /// carries it (#1042): one of the event's dates, by its id, or `all`. See
  /// "The tab and the location" above.
  final String? date;

  /// Tells, with this screen's context, each tab the user's choice settles
  /// on, with the date the Games tab shows beside it, where either differs
  /// from the one last told or taken from [tab] and [date] (#856, #1042).
  /// The feature package doesn't know the route table. Null tells nobody,
  /// and the location still moves the bars and the date.
  final EventLocationChanged? onLocationChanged;

  @override
  Widget build(BuildContext context) {
    return _EventDetailBlocs(
      // go_router keeps this page when only the id changes; the key makes a
      // new id new blocs rather than the old event under them, as the
      // household detail's does (#466).
      key: ValueKey<String>(eventId),
      screen: this,
    );
  }
}

/// The screen's blocs for one event (#466), and what is said of a delete
/// that ends after the screen has gone.
///
/// The actions' bloc is held here, so a delete outlives the route (#464),
/// while the detail's, the poll's, the games pool's, the nominations' and
/// the lineup's stay on their providers.
class _EventDetailBlocs extends StatefulWidget {
  const _EventDetailBlocs({required this.screen, super.key});

  final EventDetailScreen screen;

  @override
  State<_EventDetailBlocs> createState() => _EventDetailBlocsState();
}

class _EventDetailBlocsState extends State<_EventDetailBlocs> {
  /// Held here rather than by a `BlocProvider`, which would close it with
  /// the route: a delete still out then would never say how it ended. See
  /// [dispose].
  ///
  /// Null until a build has a server and a way back. Once made it is kept
  /// until [dispose], and a later build without them offers no actions.
  EventActionsBloc? _actions;

  /// The lease of the session the actions' bloc came from: taken from the
  /// same build as its repository and server, whenever the bloc is made,
  /// since [dispose] can't trust a later build's.
  late SessionLease _session;

  /// The messenger above the route, which says a bar only while [_session] is
  /// live, and this screen's strings, captured while the screen is mounted: a
  /// delete that ends after it is gone is said with them, and [dispose] can't
  /// look them up.
  late final SessionMessenger _messenger = SessionMessenger(
    sessionIsLive: () => _session.isLive,
    sessionEnded: () => _session.ended,
  );
  late EventsLocalizations _l10n;

  @override
  void initState() {
    super.initState();
    _makeActions();
  }

  @override
  void didUpdateWidget(_EventDetailBlocs oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A server and a way back that arrive later bring the actions, as a
    // provider list that grew would have.
    if (_actions == null) _makeActions();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger.attach(context);
    _l10n = EventsLocalizations.of(context);
  }

  @override
  void dispose() {
    // Gone with a request out: it ends, a delete's end is said while the
    // session lives, and the bloc closes then. Otherwise the screen has
    // already shown whatever there was, and the bloc closes now.
    final actions = _actions;
    if (actions != null) {
      unawaited(
        closeWhenSettled<EventActionsState>(
          current: actions.state,
          states: actions.stream,
          underWay: (state) => state.busy,
          outcomeOf: (state) => _lateMessage(_l10n, state),
          say: _messenger.say,
          close: actions.close,
        ),
      );
    }
    super.dispose();
  }

  /// Makes the actions' bloc from this build's server, and takes this
  /// build's lease with it. None without a server or a way back: the delete
  /// is never queued, and once the event is gone a screen that can't leave
  /// has nowhere to go.
  void _makeActions() {
    final screen = widget.screen;
    final remote = screen.remote;
    _session = screen.session;
    _actions = remote == null || screen.onBack == null
        ? null
        : EventActionsBloc(
            repository: screen.repository,
            remote: remote,
            confirmSession: screen.confirmSession,
          );
  }

  @override
  Widget build(BuildContext context) {
    final screen = widget.screen;
    final remote = screen.remote;
    // A server and a way back, or no actions: the bloc is kept once made,
    // and a build without them offers none.
    final provided = switch ((remote, _actions)) {
      (final remote?, final actions?) when screen.onBack != null => (
        remote: remote,
        actions: actions,
      ),
      _ => null,
    };

    // The event's invites (#1119), with the actions and with both of their
    // clients: a send, the list a host reads, and a revoke or a withdraw.
    final invites = switch ((screen.inviteRemote, screen.partyInvites)) {
      (final remote?, final party?) when provided != null =>
        (Widget child) => _EventInvitesHost(
          eventId: screen.eventId,
          remote: remote,
          invites: party,
          viewerUserId: screen.viewerUserId,
          confirmSession: screen.confirmSession,
          child: child,
        ),
      _ => null,
    };
    final view = _EventDetailView(
      onBack: screen.onBack,
      onWhoAnswered: screen.onWhoAnswered,
      onEdit: screen.onEdit,
      onInvite: screen.onInvite,
      onOfferGames: screen.onOfferGames,
      onOpenGame: screen.onOpenGame,
      now: screen.now ?? DateTime.now,
      hasActions: provided != null,
      hasInvites: invites != null,
      say: _messenger.say,
      // Read once, here, where it enters the screen.
      screenTab: EventScreenTab.parse(screen.tab),
      date: screen.date,
      onLocationChanged: screen.onLocationChanged,
    );

    return MultiBlocProvider(
      providers: [
        BlocProvider<EventDetailBloc>(
          create: (_) => EventDetailBloc(
            eventId: screen.eventId,
            repository: screen.repository,
            remote: remote,
            confirmSession: screen.confirmSession,
            households: screen.households,
            householdRole: screen.householdRole,
          ),
        ),
        // None without a server or a way back, and then nothing offers
        // Delete, a date's actions, the poll or the Games tab, with its pool,
        // its nominations and its lineup.
        if (provided != null) ...[
          BlocProvider<EventActionsBloc>.value(value: provided.actions),
          BlocProvider<EventPollBloc>(
            create: (_) => EventPollBloc(
              remote: provided.remote,
              confirmSession: screen.confirmSession,
            ),
          ),
          BlocProvider<EventGamesBloc>(
            create: (_) => EventGamesBloc(
              remote: provided.remote,
              confirmSession: screen.confirmSession,
            ),
          ),
          BlocProvider<EventNominationsBloc>(
            create: (_) => EventNominationsBloc(
              remote: provided.remote,
              confirmSession: screen.confirmSession,
            ),
          ),
          BlocProvider<EventLineupBloc>(
            create: (_) => EventLineupBloc(
              remote: provided.remote,
              confirmSession: screen.confirmSession,
            ),
          ),
        ],
      ],
      child: invites == null ? view : invites(view),
    );
  }
}

/// What an invites bloc was made for: the event as the detail shows it,
/// whether the viewer may list its invites, and who the viewer is.
typedef _InvitesFor = ({String eventId, bool listable, String? viewer});

/// Holds the event's invites bloc (#1119) over the screen's view, and the
/// focus nodes its outcome banner hands focus between.
///
/// An [EventInvitesBloc] fixes, for its life, whether its viewer lists the
/// invites and who that viewer is, and the screen learns both late. The
/// viewer's household role is asked for after the event shows, and an owner
/// or admin of the household who doesn't attend lists the invites on that
/// role alone. Their row on the event, which names them where the shell
/// names nobody, comes with the event. The shell itself can name them late,
/// where the screen was built before its session named a user, and tells
/// nobody when it does. A sync can change either, and a reconcile can move
/// the event's id (#499). So the host starts with a bloc that lists
/// nothing, and makes a new one, closing the old, whenever a ready detail
/// says something else than the bloc in hand was made for, asking the shell
/// for the viewer each time. A bloc that lists reads its list as it is
/// made.
///
/// A read of the list refused with 403 reads the event again: the viewer
/// may no longer list the invites, as after a demotion on another device,
/// and the event as read still says they may, so a retry would only be
/// refused again. The read brings the role, and a lost one swaps in a bloc
/// that lists nothing, which takes the section away. Heard on the way in
/// only, so a server whose event still says they may can't start a loop of
/// reads. Heard from the bloc's stream as it is made, not by a listener
/// under the host: a bloc made in a swap can be refused before the frame
/// that would subscribe one.
///
/// The bloc is provided by value, so the tree under the host keeps one
/// shape through a swap, and the page its tabs and its scroll. A swap waits
/// while the old bloc has a write out, so a send's end, or a revoke's, is
/// still heard, and Invite stays held while a send is out. The open
/// invites follow the detail meanwhile: one that no longer lists them takes
/// the section away at once, with its rows' Revoke and Withdraw. A swap the
/// detail brings on the same event then keeps the old bloc's last outcome,
/// so the banner of the write, or of a refusal that led to the swap, stays
/// up, and with it any focus on its Dismiss. A swap to another id, as a
/// reconcile moves it, drops what the old bloc had to say.
///
/// The page reaches the host through [_EventInvitesScope]: its presses go
/// to the bloc in hand as they land, not to the one a dialog or a page was
/// opened under.
class _EventInvitesHost extends StatefulWidget {
  const _EventInvitesHost({
    required this.eventId,
    required this.remote,
    required this.invites,
    required this.viewerUserId,
    required this.confirmSession,
    required this.child,
  });

  /// The event the screen was opened for, until the detail shows it.
  final String eventId;
  final EventInviteRemoteDataSource remote;
  final PartyInviteRemoteDataSource invites;

  /// [EventDetailScreen.viewerUserId].
  final String? Function()? viewerUserId;

  /// [EventDetailScreen.confirmSession], asked before each invite write.
  final Future<bool> Function()? confirmSession;
  final Widget child;

  @override
  State<_EventInvitesHost> createState() => _EventInvitesHostState();
}

class _EventInvitesHostState extends State<_EventInvitesHost>
    with InviteOutcomeFocus<_EventInvitesHost> {
  late _InvitesFor _madeFor;
  late EventInvitesBloc _bloc;

  @override
  String get focusLabel => 'EventDetailScreen.invites';

  /// The user the bloc in hand tells the viewer's own invites by.
  String? get viewerUserId => _madeFor.viewer;

  @override
  void initState() {
    super.initState();
    _madeFor =
        _wanted(context.read<EventDetailBloc>().state) ??
        (
          eventId: widget.eventId,
          listable: false,
          viewer: widget.viewerUserId?.call(),
        );
    _bloc = _make(_madeFor);
  }

  @override
  void didUpdateWidget(_EventInvitesHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Other clients are another bloc's, and so is another viewer. Whether
    // the viewer is another is asked of the function, not read off it: the
    // shell passes a new one with every build of the route, the same user
    // behind it.
    final wanted = _wanted(context.read<EventDetailBloc>().state);
    final sameClients =
        oldWidget.remote == widget.remote &&
        oldWidget.invites == widget.invites;
    if (sameClients) {
      if (wanted != null && wanted != _madeFor) _swapOnceIdle(wanted);
      return;
    }
    final old = _bloc;
    _madeFor =
        wanted ??
        (
          eventId: _madeFor.eventId,
          listable: false,
          viewer: widget.viewerUserId?.call(),
        );
    _bloc = _make(_madeFor);
    unawaited(old.close());
  }

  @override
  void dispose() {
    unawaited(_bloc.close());
    super.dispose();
  }

  /// What a bloc for [state] is made for, or null while the detail shows no
  /// event: the bloc in hand stays until it shows one.
  ///
  /// Asks the shell who the viewer is each time, so a session that names
  /// its user after the screen was built is heard with the next thing the
  /// detail shows.
  _InvitesFor? _wanted(EventDetailState state) {
    if (state is! EventDetailReady) return null;
    return (
      eventId: state.detail.snapshot.event.id,
      listable: state.listsInvites,
      viewer: widget.viewerUserId?.call() ?? state.detail.attendance?.userId,
    );
  }

  /// A bloc for [made], showing [outcome] until a write of its own
  /// replaces it.
  EventInvitesBloc _make(_InvitesFor made, {EventInviteOutcome? outcome}) {
    final bloc = EventInvitesBloc(
      eventId: made.eventId,
      remote: widget.remote,
      invites: widget.invites,
      listable: made.listable,
      viewerUserId: made.viewer,
      confirmSession: widget.confirmSession,
      outcome: outcome,
    );
    if (made.listable) {
      var forbidden = false;
      // Ends as the bloc closes.
      bloc.stream.listen((state) {
        final now = state is EventInvitesFailed && state.forbidden;
        if (now && !forbidden && mounted && identical(bloc, _bloc)) {
          unawaited(_rereadEvent(context));
        }
        forbidden = now;
      });
      bloc.add(const EventInvitesLoadRequested());
    }
    return bloc;
  }

  void _onDetail(BuildContext context, EventDetailState state) {
    final wanted = _wanted(state);
    if (wanted != null && wanted != _madeFor) _swapOnceIdle(wanted);
  }

  /// The bloc in hand whose writes a swap is waiting on, if any.
  EventInvitesBloc? _waitingOn;

  /// Swaps the bloc in hand for one made for [wanted], now or, while a
  /// write of its is out, once none is ([EventInvitesBloc.writing]). Closing
  /// it sooner would drop the write's end: its banner, and with it what
  /// held Invite while a send was out. The swap then takes what the detail
  /// asks for by then, which may be nothing new.
  void _swapOnceIdle(_InvitesFor wanted) {
    final old = _bloc;
    if (!old.writing) {
      setState(() => _swap(wanted));
      return;
    }
    if (identical(_waitingOn, old)) return;
    _waitingOn = old;
    unawaited(_swapOnceWritten(old));
  }

  /// Swaps [old], once its writes have ended, for a bloc made for what the
  /// detail asks for then. Nothing where it was swapped or closed meanwhile.
  Future<void> _swapOnceWritten(EventInvitesBloc old) async {
    await old.stream.firstWhere(
      (_) => !old.writing,
      orElse: () => old.state,
    );
    if (!identical(_waitingOn, old)) return;
    _waitingOn = null;
    if (!mounted || !identical(old, _bloc)) return;
    final now = _wanted(context.read<EventDetailBloc>().state);
    if (now != null && now != _madeFor) setState(() => _swap(now));
  }

  /// Puts a bloc made for [wanted] in the old one's place, and closes the
  /// old one.
  void _swap(_InvitesFor wanted) {
    final old = _bloc;
    // On the same event, what the last write ended in still holds.
    final outcome = wanted.eventId == _madeFor.eventId
        ? old.state.outcome
        : null;
    _madeFor = wanted;
    _bloc = _make(wanted, outcome: outcome);
    unawaited(old.close());
  }

  static bool _offersInvite(EventDetailState state) =>
      state is EventDetailReady && state.inviteRoles.isNotEmpty;

  /// Hands focus on Invite, which the detail just heard takes away, to the
  /// outcome's Dismiss where one shows, as after the refusal that says
  /// members' invites are off, and else to the page's title. Not left to
  /// the framework, which would put it on whatever the page focused before,
  /// for another press of Enter to press.
  void _handInviteFocusOn() {
    final control = FocusManager.instance.primaryFocus?.context;
    if (control == null ||
        !control.mounted ||
        control.findAncestorWidgetOfExactType<_InviteButton>() == null) {
      return;
    }
    handFocusOnAfterFrame(
      context,
      to: () {
        if (dismissFocus.context?.mounted ?? false) return dismissFocus;
        // Not where the page has gone with the button.
        return (headingFocus.context?.mounted ?? false) ? headingFocus : null;
      },
    );
  }

  /// Sends [request], as the invite page answered it, where [offered], the
  /// roles the viewer may offer now, still holds its role. Otherwise says
  /// that nothing was sent. The bloc asks the roles again once the session
  /// is confirmed, which a sync can narrow while the check is out. Answers
  /// whether the send was handed on.
  bool send(EventInviteRequest request, {required List<EventRole> offered}) {
    if (!mounted) return false;
    final bloc = _bloc;
    if (!offered.contains(request.role)) {
      bloc.add(
        EventInviteSendDropped(
          name: request.name,
          // With no role left to offer, there is none to name: they may
          // not invite at all.
          role: offered.isEmpty ? null : request.role,
        ),
      );
      return false;
    }
    // One at a time: the bloc drops a send while another is on its way.
    if (bloc.state.sending) return false;
    bloc.add(
      EventInviteSendRequested(
        EventInviteDraft(
          userId: request.userId,
          role: request.role,
          message: request.message,
        ),
        name: request.name,
        offered: _offeredNow,
      ),
    );
    return true;
  }

  /// The roles the viewer may offer as the detail shows them now: none
  /// where it shows no event, or the screen has gone.
  List<EventRole> _offeredNow() {
    if (!mounted) return const [];
    final state = context.read<EventDetailBloc>().state;
    return state is EventDetailReady ? state.inviteRoles : const [];
  }

  void revoke(String inviteId) {
    if (mounted) _bloc.add(EventInviteRevokeRequested(inviteId));
  }

  void withdraw(String inviteId) {
    if (mounted) _bloc.add(EventInviteWithdrawRequested(inviteId));
  }

  /// Says that a revoke or a withdraw confirmed after the section, or
  /// where [rowGone] only its row, went was not sent, and hands focus to
  /// the outcome's Dismiss: the row's button it would go back to has gone.
  void dropEnd(EventInviteWrite write, String? name, {required bool rowGone}) {
    if (!mounted) return;
    _bloc.add(
      EventInviteEndDropped(write: write, name: name, rowGone: rowGone),
    );
    handFocusOnAfterFrame(
      context,
      to: () => (dismissFocus.context?.mounted ?? false) ? dismissFocus : null,
    );
  }

  void more() {
    if (mounted) _bloc.add(const EventInvitesMoreRequested());
  }

  void retry() {
    if (mounted) _bloc.add(const EventInvitesLoadRequested());
  }

  /// Closes the outcome banner. Focus on its Dismiss goes to the page's
  /// title, unless another outcome has landed by then.
  void dismissOutcome() {
    if (!mounted) return;
    handDismissFocusOn(shows: () => mounted && _bloc.state.outcome != null);
    _bloc.add(const EventInvitesOutcomeDismissed());
  }

  @override
  Widget build(BuildContext context) => BlocProvider<EventInvitesBloc>.value(
    value: _bloc,
    child: _EventInvitesScope(
      host: this,
      child: MultiBlocListener(
        listeners: [
          BlocListener<EventDetailBloc, EventDetailState>(listener: _onDetail),
          BlocListener<EventDetailBloc, EventDetailState>(
            listenWhen: (previous, current) =>
                _offersInvite(previous) && !_offersInvite(current),
            listener: (_, _) => _handInviteFocusOn(),
          ),
          BlocListener<EventInvitesBloc, EventInvitesState>(
            // Named, as in _page: a lookup can miss the swap.
            bloc: _bloc,
            // A write's end can take its row away, and so can a read while
            // its banner shows, such as the one after a refusal: focus on
            // that row's action goes to the banner that says how it went.
            // Every state with an outcome, then. A row's action that is
            // still there keeps its focus, and so does a user who has gone
            // on.
            listenWhen: (_, current) => current.outcome != null,
            listener: (_, _) => handRowFocusOn<EventInviteRow>(),
          ),
        ],
        child: widget.child,
      ),
    ),
  );
}

/// Gives the page under an [_EventInvitesHost] its State, which outlives
/// every bloc it holds.
class _EventInvitesScope extends InheritedWidget {
  const _EventInvitesScope({required this.host, required super.child});

  final _EventInvitesHostState host;

  /// The host above [context]. Only where the screen has its invites
  /// ([_EventDetailView.hasInvites]): looking it up where it isn't would
  /// throw.
  static _EventInvitesHostState of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_EventInvitesScope>()!.host;

  // The host is one State for the scope's life.
  @override
  bool updateShouldNotify(_EventInvitesScope oldWidget) => false;
}

class _EventDetailView extends StatelessWidget {
  const _EventDetailView({
    required this.now,
    required this.hasActions,
    required this.hasInvites,
    required this.say,
    required this.screenTab,
    this.onBack,
    this.onWhoAnswered,
    this.onEdit,
    this.onInvite,
    this.onOfferGames,
    this.onOpenGame,
    this.date,
    this.onLocationChanged,
  });

  final DateTime Function() now;
  final void Function(BuildContext context)? onBack;
  final void Function(BuildContext context)? onWhoAnswered;
  final Future<void> Function(BuildContext context)? onEdit;
  final _OpenInvite? onInvite;
  final OpenOfferGames? onOfferGames;
  final OpenEventGame? onOpenGame;

  /// The tab [EventDetailScreen.tab] names (#856).
  final EventScreenTab screenTab;

  /// [EventDetailScreen.date] (#1042).
  final String? date;

  /// [EventDetailScreen.onLocationChanged] (#856, #1042).
  final EventLocationChanged? onLocationChanged;

  /// Whether an [EventActionsBloc] is provided above, which is whether the
  /// screen has a server and a way back. Looking it up where it isn't would
  /// throw.
  final bool hasActions;

  /// Whether an [EventInvitesBloc] and its [_EventInvitesHost] are above
  /// (#1119): only with [hasActions], and with both invite clients.
  final bool hasInvites;

  /// Says a message in a snackbar, through the screen's lease (#694).
  final void Function(String? message) say;

  @override
  Widget build(BuildContext context) {
    final page = BlocBuilder<EventDetailBloc, EventDetailState>(
      // Once the delete is done the screen is leaving, and the route's exit
      // keeps it mounted while it goes. The removal's null would draw not
      // found under the exit, so the page holds its last frame instead.
      // Unless another route covers it, which the screen stays under.
      buildWhen: hasActions
          ? (_, _) =>
                !_deleted(context.read<EventActionsBloc>().state) ||
                _covered(context)
          : null,
      builder: (context, state) {
        // A delete done or found gone removes the event, and the screen
        // falls to not found, as after a read's 404 (#501). The detail
        // derives that from the removal's null only where its last read went
        // through: after one that failed it derives the couldn't-load page,
        // whose retry would read an event the server has just said is gone.
        if (hasActions &&
            state is! EventDetailReady &&
            _removed(context.read<EventActionsBloc>().state)) {
          return _NotFoundPage(onBack: onBack);
        }

        return switch (state) {
          EventDetailLoading() => const _LoadingPage(),
          EventDetailNotFound() => _NotFoundPage(onBack: onBack),
          EventDetailError(:final refreshing, :final canRetry) => _ErrorPage(
            refreshing: refreshing,
            canRetry: canRetry,
          ),
          EventDetailReady() => _ReadyPage(
            state: state,
            now: now,
            hasActions: hasActions,
            hasInvites: hasInvites,
            onWhoAnswered: onWhoAnswered,
            onEdit: onEdit,
            onInvite: onInvite,
            onOfferGames: onOfferGames,
          ),
        };
      },
    );
    if (!hasActions) return page;

    // The selected tab (#516), held above the detail's builder so that no
    // read, write or clock tick under it sets it back to Details. It opens
    // on the tab the location names (#856), read only as the controllers
    // are made, and a later location moves it through _EventTabLocation.
    // Under reduced motion the bar's indicator moves at once; the controller
    // keeps its tab when that setting changes. Beside it, what the Games tab
    // keeps: its sub-tab, its date (#1042), its filter, and whether it has
    // shown, which decides whether a detail read reads the pool, the
    // nominations and the lineup.
    return DefaultTabController(
      length: EventDetailTab.values.length,
      initialIndex: screenTab.tab.index,
      animationDuration: BgeMotion.durationOf(
        context,
        BgeTokens.of(context).motionMedium,
      ),
      child: EventGamesTabScope(
        onFirstShown: _gamesFirstShown,
        initialSection: screenTab.section ?? EventGamesSection.lineup,
        // The date the Games tab opens on, once the event's dates are known
        // (#1042); a later location moves it through _EventTabLocation.
        initialDate: date,
        // What the tab's quick looks reach the screen by (#957).
        now: now,
        onOpenGame: onOpenGame,
        child: _EventTabLocation(
          tab: screenTab,
          date: date,
          onLocationChanged: onLocationChanged,
          child: _listeners(context, page),
        ),
      ),
    );
  }

  /// [page] under the listeners that answer the actions' and the poll's
  /// ends, read the poll, the games pool, the nominations and the lineup as
  /// the detail calls for them, read the nominations after a pool write that
  /// can change whose votes count, read the lineup after a nominations write
  /// that puts a game in it, answer a pool read, a nominations read or a
  /// lineup read that finds the event gone, and read the event after an
  /// invite the server refused with a 403, as when members' invites are
  /// off, or with a 404.
  Widget _listeners(BuildContext context, Widget page) {
    return MultiBlocListener(
      listeners: [
        if (hasInvites)
          BlocListener<EventInvitesBloc, EventInvitesState>(
            // Named, as in _page: a lookup can miss the host's swap.
            bloc: context.watch<EventInvitesBloc>(),
            // A send the event as read no longer matches (#1119): the read
            // brings the host's rules, or finds the event gone. Only a
            // write's end emits an outcome, and a dismissal clears it.
            listenWhen: (previous, current) =>
                current.outcome != previous.outcome &&
                _sendRereadsEvent(current.outcome),
            listener: (context, _) => unawaited(_rereadEvent(context)),
          ),
        BlocListener<EventActionsBloc, EventActionsState>(
          // Only a request's end emits an outcome, and a dismissal clears it.
          listenWhen: (previous, current) =>
              current.outcome != null && current.outcome != previous.outcome,
          listener: _onOutcome,
        ),
        const BlocListener<EventDetailBloc, EventDetailState>(
          listenWhen: _pollDue,
          listener: _readPoll,
        ),
        BlocListener<EventPollBloc, EventPollState>(
          // A vote's end the bloc announces, as the actions' outcomes are.
          listenWhen: (previous, current) =>
              current.outcome != null && current.outcome != previous.outcome,
          listener: (context, state) {
            if (state.outcome?.rereads ?? false) {
              unawaited(_rereadEvent(context));
            }
          },
        ),
        BlocListener<EventPollBloc, EventPollState>(
          // The poll stays gone through its later reads, so a server that
          // answers the event but not its poll can't start a loop of them.
          listenWhen: (previous, current) =>
              previous.load != EventPollLoad.gone &&
              current.load == EventPollLoad.gone,
          listener: (context, _) => unawaited(_rereadEvent(context)),
        ),
        const BlocListener<EventDetailBloc, EventDetailState>(
          listenWhen: _detailReadEnded,
          listener: _readPoolAgain,
        ),
        const BlocListener<EventDetailBloc, EventDetailState>(
          listenWhen: _poolIdsMayHaveChanged,
          listener: _readPoolForNewIds,
        ),
        BlocListener<EventGamesBloc, EventGamesState>(
          // On the way into gone only. The read after the event's re-read
          // ends gone again as failed, never into gone, so this can't start
          // a loop of reads.
          listenWhen: (previous, current) =>
              previous.load != EventGamesLoad.gone &&
              current.load == EventGamesLoad.gone,
          listener: (context, _) => unawaited(_rereadEvent(context)),
        ),
        BlocListener<EventGamesBloc, EventGamesState>(
          // Only a write's end emits an outcome, and a dismissal clears it.
          listenWhen: (previous, current) =>
              current.outcome != previous.outcome &&
              _poolChanged(current.outcome),
          listener: _readNominationsAfterPoolWrite,
        ),
        BlocListener<EventNominationsBloc, EventNominationsState>(
          // As the pool's: on the way into gone only, and the read after the
          // event's re-read ends a 404 again as failed, so no loop (#517).
          listenWhen: (previous, current) =>
              previous.load != EventNominationsLoad.gone &&
              current.load == EventNominationsLoad.gone,
          listener: (context, _) => unawaited(_rereadEvent(context)),
        ),
        BlocListener<EventNominationsBloc, EventNominationsState>(
          // Only a write's end emits an outcome, and a write's start clears
          // the last (#519).
          listenWhen: (previous, current) =>
              current.outcome != previous.outcome &&
              _joinsLineup(current.outcome),
          listener: _readLineupAfterNominationWrite,
        ),
        BlocListener<EventNominationsBloc, EventNominationsState>(
          // The pool read (#905): a nominations write that changes what a
          // pool row supplies. The lineup's read after one is the listener
          // above's, so each list is read once per outcome.
          listenWhen: (previous, current) =>
              current.outcome != previous.outcome &&
              _changesPoolRow(current.outcome),
          listener: _readPoolAfterWrite,
        ),
        BlocListener<EventLineupBloc, EventLineupState>(
          // A game added or taken out changes what its pool row supplies
          // (#519, #905). The lineup's own read follows a sent write in its
          // bloc.
          listenWhen: (previous, current) =>
              current.outcome != previous.outcome &&
              _changesPoolRow(current.outcome),
          listener: _readPoolAfterWrite,
        ),
        BlocListener<EventLineupBloc, EventLineupState>(
          // A write's answer that says the event as cached is out of date
          // (#519, #520): its end reads the pool, the nominations and the
          // lineup again ([_readPoolAgain]).
          listenWhen: (previous, current) =>
              current.outcome != previous.outcome &&
              _staleDetail(current.outcome),
          listener: (context, _) => unawaited(_rereadEvent(context)),
        ),
        BlocListener<EventLineupBloc, EventLineupState>(
          // As the nominations': on the way into gone only, and the read
          // after the event's re-read ends a 404 again as failed, so no loop
          // (#519).
          listenWhen: (previous, current) =>
              previous.load != EventLineupLoad.gone &&
              current.load == EventLineupLoad.gone,
          listener: (context, _) => unawaited(_rereadEvent(context)),
        ),
      ],
      child: page,
    );
  }

  void _onOutcome(BuildContext context, EventActionsState state) {
    final outcome = state.outcome;
    if (outcome == null) return;
    final l10n = EventsLocalizations.of(context);
    // Popped or removed, and mounted only for its exit: the user has left,
    // so a delete's end is said as it would be once the screen had gone, a
    // failure too, and nothing else is done (#464). By the screen's dispose
    // the request has ended, so `closeWhenSettled` says nothing more.
    if (ModalRoute.isActiveOf(context) == false) {
      say(_lateMessage(l10n, state));
      return;
    }
    if (_deleted(state)) {
      // The messenger is above the route, so the snackbar outlives it and
      // shows on the screen it leaves for.
      say(_deleteMessage(l10n, outcome));
      // Only from the top. Busy shows nothing, so while the DELETE was out
      // the user may have opened another route over it, and the app's way
      // back pops whichever route is on top. A covered screen stays, and
      // shows not found once the removal lands.
      if (ModalRoute.isCurrentOf(context) ?? true) onBack!(context);
      return;
    }
    if (outcome.rereads) _retry(context);
  }
}

/// Keeps the screen's tabs and its location in step (#856), under the
/// screen's tab controller and the Games tab's scope, whose sub-tabs'
/// controller it follows.
///
/// A tab the user chooses is reported through [onLocationChanged] once the
/// change has settled, with neither bar's indicator moving, where the tab the
/// bars stand on, and on Games the sub-tab, differs from the one last reported
/// or taken from the location. A change cut short by a new controller, as the
/// motion setting replaces either, is checked once that frame has ended, since
/// the new one never says it settled. Only while the screen's route is current
/// in its own navigator ([ModalRoute.isCurrent]): a report puts the tab in the
/// location, which belongs to the route over the screen while one covers it
/// there, and to the next one while the screen leaves. A change that settles
/// under such a route is reported once the screen's route is current again. A
/// pop-up on the root navigator over the app's shell, as [showBgePopup] and
/// [showDialog] open one, leaves the route current, so a change under it is
/// reported at once, and the caller keeps the location to the event's
/// ([EventDetailScreen.onLocationChanged]). Each report carries the date the
/// Games tab shows beside the tab ([EventGamesTabController.dateQuery],
/// #1042), so a tab change keeps it. That date is reported on its own too,
/// where it differs from the one last reported or taken from [date], once the
/// frame it changed in has ended, by the same rules as a tab.
///
/// A [tab] that names another tab than the location did, and than the one last
/// reported or taken, moves the bars there, and becomes the one taken. Its move
/// isn't reported. It is compared with that, not with the tab shown: the
/// location a report asked for can come back after the user has chosen again,
/// and would otherwise take the bars back. Built again with the location it
/// had, as it can be before a report's location comes back, the screen stays
/// where the user is. The sub-tab moves first, then the screen's tab, so Games
/// never shows the sub-tab it is leaving. A sub-tab the Games tab doesn't
/// show, as Nominations under a host-only view (#519), opens its first,
/// Lineup, and that is reported, as it is where a sub-tab chosen leaves the
/// bar and gives way to the first. Where it isn't shown only until the
/// answer is in ([EventGamesTabController.sectionsAnswered], #1066), it is
/// held instead, and each report names it
/// ([EventGamesTabController.locationSection]) until the user chooses a
/// sub-tab or a tab, the location names another, or the answer comes in:
/// then the Games tab moves to it, which isn't reported, where it shows, no
/// route is over the screen's, a pop-up or a page, and focus isn't in what
/// the sub-tab shown shows, unless Lineup's own read failed; otherwise the
/// sub-tab shown is reported. A tab the page can't show, as an event made
/// offline shows Details alone, doesn't wait in the controllers: the page
/// puts them back on Details at once ([_ReadyPage]), and that move is
/// reported as the user's are, so the location drops the tab.
///
/// A [date] that names another date than the location did, and than the one
/// last reported or taken, is handed to the Games tab, which shows the view
/// it opens ([EventGamesTabController.takeDate]), and becomes the one taken,
/// on the same terms as a tab. A location naming both is taken date first,
/// so its tab is looked for among the sub-tabs its date shows. Its move
/// isn't reported, except where the location is to name another, as where
/// it names none of the event's dates, or the event has no row of them:
/// then that one is reported, so the location names the view shown.
class _EventTabLocation extends StatefulWidget {
  const _EventTabLocation({
    required this.tab,
    required this.date,
    required this.onLocationChanged,
    required this.child,
  });

  /// The tab [EventDetailScreen.tab] names.
  final EventScreenTab tab;

  /// [EventDetailScreen.date].
  final String? date;

  /// [EventDetailScreen.onLocationChanged].
  final EventLocationChanged? onLocationChanged;

  final Widget child;

  @override
  State<_EventTabLocation> createState() => _EventTabLocationState();
}

class _EventTabLocationState extends State<_EventTabLocation> {
  TabController? _tabs;
  EventGamesTabController? _games;
  TabController? _sections;
  ModalRoute<Object?>? _route;

  /// The tab last reported, or last taken from the location.
  late EventScreenTab _last;

  /// The date last reported, or last taken from the location (#1042).
  String? _lastDate;

  /// Whether the location is moving the bars, whose changes aren't the
  /// user's to report.
  bool _moving = false;

  @override
  void initState() {
    super.initState();
    _last = widget.tab;
    _lastDate = widget.date;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Heard again as the route comes back on top.
    _route = ModalRoute.of(context);
    _follow();
    _changedAfterFrame();
  }

  @override
  void didUpdateWidget(_EventTabLocation oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The date first: which sub-tabs the Games tab shows follows it (#519),
    // so a tab is looked for among those the new date shows. A sub-tabs'
    // controller it replaces is followed as the tab is taken.
    _takeDate(oldWidget.date);
    _takeTab(oldWidget.tab);
  }

  /// Moves the bars to the tab the location names, where it names another
  /// than [old] did, and than the one last reported or taken. Built again
  /// with the location it had, as before a report's location comes back, it
  /// stays where the user is.
  void _takeTab(EventScreenTab old) {
    final wanted = widget.tab;
    if (wanted == old || wanted == _last) return;
    _last = wanted;
    // The screen's controller can have been replaced in this same build,
    // before this widget hears of it.
    _follow();
    // A sub-tab held for the location before ends with it (#1066).
    final games = _games!..releaseSection();
    _moving = true;
    try {
      // A sub-tab the date view doesn't show (#519) opens the first.
      final section = wanted.section;
      final index = section == null ? null : games.sectionIndex(section);
      if (section != null) _sections!.animateTo(index ?? 0);
      _tabs!.animateTo(wanted.tab.index);
      // Held, and the location goes on naming it, where it is left out only
      // until the answer is in (#1066); otherwise the location is told the
      // first, as a sub-tab chosen is. After the moves, since the screen's
      // tab changing ends a hold, as the user's choice would.
      if (section != null && index == null) {
        games.holdSection(section);
        if (games.locationSection != section) _changedAfterFrame();
      }
    } finally {
      _moving = false;
    }
  }

  /// Moves the Games tab's date view to the date the location names, where
  /// it names another than [old] did, and than the one last reported or
  /// taken (#1042), as [_takeTab] does the tab.
  void _takeDate(String? old) {
    final wanted = widget.date;
    if (wanted == old || wanted == _lastDate) return;
    _lastDate = wanted;
    final games = _games!;
    games.takeDate(wanted, now: games.clock());
  }

  @override
  void dispose() {
    _tabs?.removeListener(_changed);
    _sections?.removeListener(_changed);
    _games?.removeListener(_gamesChanged);
    super.dispose();
  }

  /// Listens to the screen's tab controller and the sub-tabs', moving to
  /// either one that has been replaced.
  void _follow() {
    final tabs = DefaultTabController.of(context);
    if (tabs != _tabs) {
      final replaced = _tabs != null;
      _tabs?.removeListener(_changed);
      _tabs = tabs..addListener(_changed);
      if (replaced) _changedAfterFrame();
    }
    final games = EventGamesTabScope.of(context);
    if (games != _games) {
      _games?.removeListener(_gamesChanged);
      // It says when it replaces the sub-tabs' controller, and when the date
      // the location is to name changes (#1042).
      _games = games..addListener(_gamesChanged);
    }
    _followSections();
  }

  void _gamesChanged() {
    _followSections();
    final games = _games!;
    // A new date for the location to name, as the user chooses one or the
    // event's dates change, or as the location names one the event doesn't
    // have, is reported as a settled tab is, once this frame has ended: the
    // location can move it while the screen builds. So too a new sub-tab,
    // as a hold ends with the sub-tab held left out (#1066). On Details the
    // sub-tab names nothing, so only the screen's place is compared.
    final tabs = _tabs;
    if (games.dateQuery != _lastDate ||
        tabs != null &&
            EventScreenTab.of(
                  EventDetailTab.values[tabs.index],
                  games.locationSection,
                ) !=
                _last) {
      _changedAfterFrame();
    }
  }

  void _followSections() {
    final sections = _games!.sections;
    if (sections == _sections) return;
    final replaced = _sections != null;
    _sections?.removeListener(_changed);
    _sections = sections..addListener(_changed);
    if (replaced) _changedAfterFrame();
  }

  /// Checks for a settled change once this frame has ended: the controllers
  /// are replaced, and the route comes back on top, while the screen builds,
  /// when nothing may be reported.
  void _changedAfterFrame() =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _changed();
      });

  void _changed() {
    final tabs = _tabs;
    final sections = _sections;
    if (_moving || tabs == null || sections == null) return;
    // Only from the top: while another route covers the screen, or the
    // screen is leaving, the location is someone else's.
    if (!(_route?.isCurrent ?? true)) return;
    if (tabs.indexIsChanging || sections.indexIsChanging) return;
    // A sub-tab held stands for the one shown (#1066).
    final shown = EventScreenTab.of(
      EventDetailTab.values[tabs.index],
      _games!.locationSection,
    );
    final date = _games!.dateQuery;
    if (shown == _last && date == _lastDate) return;
    _last = shown;
    _lastDate = date;
    widget.onLocationChanged?.call(context, shown, date);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Whether the screen is acting, from its actions' [state]: a request on its
/// way, or a delete done and the screen leaving. Its writes wait meanwhile,
/// on the page and in a Games tab quick look (#957). Null, with no actions'
/// bloc, is never acting.
bool eventScreenActing(EventActionsState? state) =>
    state != null && (state.busy || _deleted(state));

/// Whether [state] holds a delete the server accepted. The screen is leaving
/// then, and offers nothing that would start another request.
bool _deleted(EventActionsState state) =>
    state.outcome?.action == EventAction.delete &&
    state.outcome?.result == EventActionResult.done;

/// Whether [state] holds a delete the server accepted or found gone: either
/// way it has no live event with that id, and the event leaves the cache.
bool _removed(EventActionsState state) =>
    state.outcome?.action == EventAction.delete &&
    (state.outcome?.result == EventActionResult.done ||
        state.outcome?.result == EventActionResult.gone);

/// Whether another route is over this screen's: still in the stack, but not
/// on top. Null, with no route, is not covered.
bool _covered(BuildContext context) =>
    (ModalRoute.isActiveOf(context) ?? false) &&
    !(ModalRoute.isCurrentOf(context) ?? true);

/// Reads the event again after a vote's end that asks for it, or a poll read
/// that found the event gone (#507), or a games pool read that did (#516), or
/// a nominations read (#517) or a lineup read (#519) that did, once no read
/// is running and no date write, status write (#502) or Delete is out, and
/// not at all once the event is removed.
///
/// A vote, a poll read, a pool read or a nominations read runs beside the
/// event's read, so it can end while one is running, whose answer may have
/// been served before what this found. The detail would drop a retry then,
/// and a poll, a pool or nominations that stay gone ask only once, so this
/// waits and reads after it.
///
/// It runs beside the actions' requests too, so it can end while one of them
/// is out. A read then could land after the write's answer and put the date
/// or the event's status back as it was (#589), or cache a deleted event
/// again (#501). The write's own end reads the event where its outcome says
/// to. Where that read is running, it began after what this found, so the
/// detail drops this one, and the running read shows the event as it is.
Future<void> _rereadEvent(BuildContext context) async {
  final actions = context.read<EventActionsBloc>();
  final detail = context.read<EventDetailBloc>();
  await readEnded(detail);
  final ended = actions.state.busy
      ? await actions.stream.firstWhere(
          (state) => !state.busy,
          orElse: () => actions.state,
        )
      : actions.state;
  // The bloc can still read as open just after its provider has gone.
  if (!context.mounted || actions.isClosed || detail.isClosed) return;
  if (_removed(ended)) return;
  detail.add(const EventDetailRetryRequested());
}

/// Whether [state] shows a poll the server can be asked about (#507): one
/// with a proposed date, on an event the server knows. An event created
/// offline has an id the server has never heard of.
bool _pollShows(EventDetailState state) {
  if (state is! EventDetailReady) return false;
  final snapshot = state.detail.snapshot;
  return !snapshot.event.isLocalOnly &&
      showsPoll(snapshot.event, snapshot.occurrences);
}

/// Whether the poll is due a read as the detail goes from [previous] to
/// [current] (#507): it has just started to show, or a detail read has just
/// ended and it still shows. A detail read can change which dates are
/// proposed, and other people's answers come in only when it is read.
bool _pollDue(EventDetailState previous, EventDetailState current) {
  if (!_pollShows(current)) return false;
  if (!_pollShows(previous)) return true;
  return previous is EventDetailReady &&
      current is EventDetailReady &&
      previous.reading &&
      !current.reading;
}

/// Reads the poll of the event [state] shows, by the id it shows then, which
/// a reconcile can move (#499). Only where it shows one.
void _readPoll(BuildContext context, EventDetailState state) {
  if (state is! EventDetailReady || !_pollShows(state)) return;
  context.read<EventPollBloc>().add(
    EventPollRequested(state.detail.snapshot.event.id),
  );
}

/// Whether a detail read has just ended as the detail goes from [previous]
/// to [current] (#516): the games pool is read again then, once the Games
/// tab has shown, since a read can change the roster whose games it holds,
/// and so are the nominations (#517), which others' writes change, and the
/// lineup (#519), which a supplier leaving changes.
bool _detailReadEnded(EventDetailState previous, EventDetailState current) =>
    previous is EventDetailReady &&
    current is EventDetailReady &&
    previous.reading &&
    !current.reading;

/// Reads the games pool (#516), the nominations (#517) and the lineup (#519)
/// again after the detail read [state] ended with, where the Games tab has
/// shown at least once. The nominations and the lineup are read whether or
/// not there is anybody to read the pool for. A read of the event can carry
/// an answer changed on the roster, and someone no longer going takes their
/// games ahead out of the lineup (#519).
void _readPoolAgain(BuildContext context, EventDetailState state) {
  final scope = EventGamesTabScope.of(context);
  if (state is! EventDetailReady || !scope.shown) return;
  _readPool(context, state, scope);
  _readNominations(context, state);
  _readLineup(context, state);
}

/// Reads the games pool (#516), the nominations (#517) and the lineup (#519)
/// for the Games tab's first showing, and answers whether it showed on a
/// ready detail of an event the server knows. Only that counts as having
/// shown. Asked while Games is chosen, until it answers yes: as Games is
/// chosen, once the screen has opened, which can be on Games (#856), and on
/// each of the detail's states ([EventGamesTabScope]).
///
/// While a detail read is running, as the one every open starts may be,
/// none is read here: that read's end reads them all ([_readPoolAgain]), as
/// the tab has shown by then, and a roster that arrives after it reads the
/// pool for that ([_readPoolForNewIds]).
bool _gamesFirstShown(
  BuildContext context,
  EventGamesTabController controller,
) {
  final state = context.read<EventDetailBloc>().state;
  if (state is! EventDetailReady || state.detail.snapshot.event.isLocalOnly) {
    return false;
  }
  if (!state.reading) {
    _readPool(context, state, controller);
    _readNominations(context, state);
    _readLineup(context, state);
  }
  return true;
}

/// Whether [current] is a ready detail with no read running that isn't
/// the end of one (#516): where the ids to read the pool for can have
/// changed with nothing else reading it. A read's end reads it already.
bool _poolIdsMayHaveChanged(
  EventDetailState previous,
  EventDetailState current,
) =>
    current is EventDetailReady &&
    !current.reading &&
    !_detailReadEnded(previous, current);

/// Reads the games pool where the Games tab has shown and the roster's ids
/// ([poolAttendeeIds]) differ, as a set, from the ids it was last asked with
/// (#516), or the read they make ([poolReadIds]) changes between the whole
/// event's and the viewer's own (#851): as when a read of the event has
/// ended and the roster it wrote reaches the screen after it. The same ids
/// in another order read nothing, as the read doesn't depend on their order
/// (#851), and nor do none, which forgets the ids last asked with
/// ([_readPool]).
///
/// A read of the pool changes no detail, and each request comes of ids that
/// differ from the last asked with, so this sends one request per change of
/// the ids and can't loop. A read already out for the old roster is
/// followed by one for this, as the bloc runs one more read for the latest
/// request, unless the one out ends gone: then the event's read asks again.
void _readPoolForNewIds(BuildContext context, EventDetailState state) {
  if (state is! EventDetailReady) return;
  final scope = EventGamesTabScope.of(context);
  if (!scope.shown) return;
  final ids = poolAttendeeIds(state.detail);
  final requested = scope.requested;
  if (ids.isNotEmpty &&
      requested != null &&
      requested.wholeEvent == (poolReadIds(state.detail) == null) &&
      setEquals(ids.toSet(), requested.ids.toSet())) {
    return;
  }
  _readPool(context, state, scope);
}

/// Reads the games pool of the event [state] shows, by the id it shows then,
/// which a reconcile can move (#499), for the attendees [poolReadIds] names
/// (#851), and notes the roster's ids ([poolAttendeeIds]) and that read's
/// scope on [controller].
/// Not at all with nobody to read it for, or for an event the server
/// doesn't know.
///
/// Nobody to read it for forgets the ids last asked with. The tab shows no
/// games then, so a roster that comes back, the same one included, is read
/// for again, and the games shown are never as old as its absence.
void _readPool(
  BuildContext context,
  EventDetailReady state,
  EventGamesTabController controller,
) {
  final event = state.detail.snapshot.event;
  if (event.isLocalOnly) return;
  final ids = poolAttendeeIds(state.detail);
  if (ids.isEmpty) {
    controller.requested = null;
    return;
  }
  final readIds = poolReadIds(state.detail);
  controller.requested = (ids: ids, wholeEvent: readIds == null);
  context.read<EventGamesBloc>().add(EventGamesRequested(event.id, readIds));
}

/// Whether [outcome] ends a pool write that changed the pool: a run of
/// offers that left a pick on it, or a take-back that took a game off.
bool _poolChanged(EventGamesOutcome? outcome) => switch (outcome) {
  EventOfferOutcome(:final offered) => offered > 0,
  EventTakeBackOutcome(result: EventTakeBackResult.done) => true,
  _ => false,
};

/// Reads the nominations again after a pool write that changed the pool
/// ([_poolChanged]), where the event counts only the votes of those offering
/// games (#517). The server works out whose votes count as it answers a
/// read, so the votes read before the write count the pool as it was, while
/// the vote's hint, worked out from the pool, doesn't: the tally and the
/// hint would disagree until the next read.
void _readNominationsAfterPoolWrite(BuildContext context, EventGamesState _) {
  final state = context.read<EventDetailBloc>().state;
  if (state is! EventDetailReady) return;
  final eligibility = state.detail.snapshot.policy?.voteEligibility;
  if (eligibility != VoteEligibility.poolParticipants) return;
  _readNominations(context, state);
}

/// Reads the nominations of the event [state] shows (#517), by the id it
/// shows then, which a reconcile can move (#499). Not for an event the
/// server doesn't know.
///
/// Unlike the pool's read, it needs no roster: the nominations are the
/// event's, so where the roster is withheld or not yet read they are read
/// all the same, and a roster that changes doesn't read them again.
void _readNominations(BuildContext context, EventDetailReady state) {
  final event = state.detail.snapshot.event;
  if (event.isLocalOnly) return;
  context.read<EventNominationsBloc>().add(EventNominationsRequested(event.id));
}

/// Whether [outcome] ends a nominations write that put a game in the lineup
/// (#519): a host's approval that went through, a close of a vote that the
/// server settled as passed or approved, or a nominate it took straight into
/// the lineup, as under `GameAdditionMode.direct`.
bool _joinsLineup(EventNominationsOutcome? outcome) => switch (outcome) {
  HostDecisionOutcome(
    result: HostDecisionResult.done,
    write: NominationWrite.approve,
  ) =>
    true,
  ResolveOutcome(result: ResolveResult.decided, :final resolution?) =>
    resolution.status.inLineup,
  NominateOutcome(result: NominateResult.inLineup) => true,
  _ => false,
};

/// Reads the lineup again after a nominations write that put a game in it
/// ([_joinsLineup], #519): the write answers with the nomination, not the
/// lineup game it became.
void _readLineupAfterNominationWrite(
  BuildContext context,
  EventNominationsState _,
) {
  final state = context.read<EventDetailBloc>().state;
  if (state is! EventDetailReady) return;
  _readLineup(context, state);
}

/// Whether [outcome] ends a write that changes what a pool row supplies
/// (#905): a nominations write that went through, bar a vote, which changes
/// no row's supply, or a lineup write that put a game in the lineup or found
/// it out of it, or an add that found its pool row may be gone. A rejection
/// counts: it ends a live nomination. So does a removal that failed: the
/// server may have taken the game out before its answer was lost, and the
/// lineup's read after it can show the game gone while the pool row still
/// counts it, which keeps Take back's reason ([stillSupplies]). So, for the
/// same reason, does a failed withdrawal, host decision or close of a vote:
/// each can have ended the nomination before its answer was lost, and the
/// nominations' read after it then shows none live while the row still
/// counts one. A failed add or nominate needs no such read: the lineup's or
/// the nominations' read alone says the row supplies it.
bool _changesPoolRow(Object? outcome) => switch (outcome) {
  NominateOutcome(:final result) => switch (result) {
    NominateResult.open ||
    NominateResult.awaitingApproval ||
    NominateResult.inLineup ||
    NominateResult.settled => true,
    _ => false,
  },
  WithdrawOutcome(result: WithdrawResult.done || WithdrawResult.failed) => true,
  HostDecisionOutcome(
    result: HostDecisionResult.done || HostDecisionResult.failed,
  ) =>
    true,
  ResolveOutcome(result: ResolveResult.decided || ResolveResult.failed) => true,
  LineupAddOutcome(result: LineupAddResult.done || LineupAddResult.gone) =>
    true,
  LineupRemoveOutcome(
    result: LineupRemoveResult.done ||
        LineupRemoveResult.alreadyGone ||
        LineupRemoveResult.failed,
  ) =>
    true,
  _ => false,
};

/// Whether [outcome] ends a lineup write whose answer shows the event's
/// cached detail to be out of date (#519, #520): an add that found something
/// gone, which can be the date or the event, or a removal refused as
/// started, which the cached dates and status didn't say. Remove's gate
/// reads those ([lineupRemoveGate]), and would go on offering the same
/// refused removal.
bool _staleDetail(EventLineupOutcome? outcome) => switch (outcome) {
  LineupAddOutcome(result: LineupAddResult.gone) ||
  LineupRemoveOutcome(result: LineupRemoveResult.started) => true,
  _ => false,
};

/// Reads the games pool again after a write ([_changesPoolRow], #905), as
/// the Games tab asked for it, where it has shown.
void _readPoolAfterWrite(BuildContext context, Object _) {
  final state = context.read<EventDetailBloc>().state;
  final scope = EventGamesTabScope.of(context);
  if (state is! EventDetailReady || !scope.shown) return;
  _readPool(context, state, scope);
}

/// Reads the lineup of the event [state] shows (#519), by the id it shows
/// then, which a reconcile can move (#499). Not for an event the server
/// doesn't know. Like the nominations', it needs no roster.
void _readLineup(BuildContext context, EventDetailReady state) {
  final event = state.detail.snapshot.event;
  if (event.isLocalOnly) return;
  context.read<EventLineupBloc>().add(EventLineupRequested(event.id));
}

/// The event itself: one scroll view of slivers (#516). What answers the
/// whole screen, the refresh banner and the outcome banners, comes first, in
/// the page's header, then the tab bar where the screen shows one, then the
/// selected tab.
///
/// The bar shows where the screen has its actions' blocs and the event is
/// one the server knows: an event made offline has nothing on the server to
/// offer games to. Without the bar the page is Details alone. Where the
/// controller stands on Games then, as the location can open the screen
/// there (#856), the page puts it back on Details once the frame has ended
/// ([_leaveGames]).
class _ReadyPage extends StatelessWidget {
  const _ReadyPage({
    required this.state,
    required this.now,
    required this.hasActions,
    required this.hasInvites,
    this.onWhoAnswered,
    this.onEdit,
    this.onInvite,
    this.onOfferGames,
  });

  /// Key on the sliver that holds the tab bar.
  static const _tabBarSliverKey = ValueKey<String>(
    'event_detail.tab_bar_sliver',
  );

  /// Key on the sliver that holds Details, so it keeps its state where the
  /// bar comes in above it, as when an event made offline reaches the
  /// server.
  static const _detailsKey = ValueKey<String>('event_detail.details');

  final EventDetailReady state;
  final DateTime Function() now;

  /// Whether an [EventActionsBloc], an [EventPollBloc], an [EventGamesBloc],
  /// an [EventNominationsBloc], an [EventLineupBloc], the tabs'
  /// [TabController] and the Games tab's [EventGamesTabScope] are provided
  /// above.
  final bool hasActions;

  /// Whether an [EventInvitesBloc] and its [_EventInvitesHost] are above
  /// too (#1119).
  final bool hasInvites;
  final void Function(BuildContext context)? onWhoAnswered;
  final Future<void> Function(BuildContext context)? onEdit;
  final _OpenInvite? onInvite;
  final OpenOfferGames? onOfferGames;

  @override
  Widget build(BuildContext context) {
    final snapshot = state.detail.snapshot;
    // Each tick told to the Games tab's quick looks too, which sit on the
    // root navigator, outside the page (#957). Without actions there is no
    // Games tab, and no scope to tell.
    final onTick = hasActions
        ? EventGamesTabScope.of(context).clockTicked
        : null;
    Widget clocked(List<EventNomination> nominations) => _ClockedPage(
      event: snapshot.event,
      occurrences: snapshot.occurrences,
      nominations: nominations,
      now: now,
      onTick: onTick,
      builder: _page,
    );

    if (!hasActions) return clocked(const []);
    // Built again as the nominations change, so the page moves on at the
    // next deadline among them too (#517).
    return BlocSelector<
      EventNominationsBloc,
      EventNominationsState,
      List<EventNomination>
    >(
      selector: (state) => state.nominations,
      builder: (context, nominations) => clocked(nominations),
    );
  }

  /// The page as the clock and the blocs above have it now.
  Widget _page(BuildContext context) {
    if (!hasActions) {
      return _build(context, null, null, null, null, null, null, null);
    }
    if (!hasInvites) return _pageWith(context, null);

    // Built again as the invites change, and as the host above swaps their
    // bloc for one made for what the viewer has turned out to be (#1119).
    // The bloc is named, from a watch, not left to the builder's own
    // lookup: that one is a select, which provider skips for a builder
    // already due to build, as it is when the detail that brought the swap
    // rebuilds the page in the same frame. The builder would go on showing
    // the closed bloc's last state.
    return BlocBuilder<EventInvitesBloc, EventInvitesState>(
      bloc: context.watch<EventInvitesBloc>(),
      builder: _pageWith,
    );
  }

  /// [_page] where the screen has its actions, with the invites as they
  /// stand, or null where it has none.
  Widget _pageWith(BuildContext context, EventInvitesState? invitesState) {
    final tabs = DefaultTabController.of(context);
    final games = EventGamesTabScope.of(context);
    return BlocBuilder<EventActionsBloc, EventActionsState>(
      builder: (context, actionsState) =>
          BlocBuilder<EventPollBloc, EventPollState>(
            builder: (context, pollState) =>
                BlocBuilder<EventGamesBloc, EventGamesState>(
                  builder: (context, gamesState) =>
                      BlocBuilder<EventNominationsBloc, EventNominationsState>(
                        builder: (context, nominationsState) =>
                            BlocBuilder<EventLineupBloc, EventLineupState>(
                              builder: (context, lineupState) =>
                                  ListenableBuilder(
                                    // Built again as the selected tab
                                    // changes, and as the Games tab's filter
                                    // does.
                                    listenable: Listenable.merge([
                                      tabs,
                                      games,
                                    ]),
                                    builder: (context, _) => _build(
                                      context,
                                      actionsState,
                                      pollState,
                                      gamesState,
                                      nominationsState,
                                      lineupState,
                                      tabs,
                                      invitesState,
                                    ),
                                  ),
                            ),
                      ),
                ),
          ),
    );
  }

  /// Puts the screen's tabs back on Details, and the Games tab's sub-tabs on
  /// their first, once this frame has ended, where the page draws Details
  /// alone while the tabs stand on Games (#856): the location named a tab
  /// this event, made offline, can't show. The tab is dropped rather than
  /// held for once the event reaches the server, which would swap Games in
  /// under the reader, a change of context they didn't ask for; the bar
  /// shows on Details then. Each moves at once, with no animation, the
  /// screen's tab first, so the change is reported as the user's are, as
  /// Details alone, and the location loses the tab ([_EventTabLocation]).
  ///
  /// Both controllers are looked up once the frame has ended, not taken
  /// from the build: the motion setting replaces either, and a replaced
  /// controller is disposed.
  static void _leaveGames(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted) return;
      final tabs = DefaultTabController.of(context);
      if (tabs.index != EventDetailTab.games.index) return;
      tabs.index = EventDetailTab.details.index;
      EventGamesTabScope.of(context).sections.index = 0;
    });
  }

  /// [actionsState], [pollState], [gamesState], [nominationsState],
  /// [lineupState] and [tabs] are null where there are no such blocs, and
  /// then the app bar offers no menu, no poll shows and there are no tabs.
  /// [invitesState] is null where there is no invites bloc, and then
  /// nothing invites and no invite shows.
  Widget _build(
    BuildContext context,
    EventActionsState? actionsState,
    EventPollState? pollState,
    EventGamesState? gamesState,
    EventNominationsState? nominationsState,
    EventLineupState? lineupState,
    TabController? tabs,
    EventInvitesState? invitesState,
  ) {
    final l10n = EventsLocalizations.of(context);
    // What the invites reach the screen by: its focus nodes, and the bloc
    // as it is when a press lands (#1119).
    final invites = invitesState == null
        ? null
        : _EventInvitesScope.of(context);
    final snapshot = state.detail.snapshot;
    final event = snapshot.event;
    final acting = eventScreenActing(actionsState);
    // As the event stands now, which its dates move on (#502).
    final writes = _statusWritesFor(
      eventStatusAt(event, snapshot.occurrences, now: now()),
      state.actions,
    );
    final deletes = state.actions.contains(EventAction.delete);
    // Where there is a way to the page (#500).
    final edits = onEdit != null && state.actions.contains(EventAction.edit);
    // The bar shows only where there is a server that knows the event.
    final shownTabs = event.isLocalOnly ? null : tabs;
    if (tabs != null &&
        shownTabs == null &&
        tabs.index == EventDetailTab.games.index) {
      _leaveGames(context);
    }
    final tab = shownTabs == null
        ? EventDetailTab.details
        : EventDetailTab.values[shownTabs.index];
    // Made once, so the rows the page counts are the rows the tab draws
    // (#517). The bar shows only with a games bloc, which the tab reads.
    final gamesTab = tab == EventDetailTab.games && gamesState != null
        ? EventGamesTab(
            key: EventDetailScreen.gamesBodyKey,
            detail: state,
            games: gamesState,
            nominations: nominationsState,
            lineup: lineupState,
            controller: EventGamesTabScope.of(context),
            acting: acting,
            now: now,
            onOfferGames: onOfferGames,
          )
        : null;

    return BgePage.slivers(
      // The section name, not the event's: the title is the page's heading
      // below, where a long one wraps rather than being cut short. The app
      // bar's title is level 1 and the body's title level 2 (#1101). With
      // invites it takes the focus an invite's dismissed banner had, and
      // Tab skips it.
      title: invites == null
          ? Text(l10n.eventsTitle)
          : Focus(
              focusNode: invites.headingFocus,
              child: Text(l10n.eventsTitle),
            ),
      actions: [
        // Only with something in it: a menu would otherwise open on
        // nothing, as an archived event does for a viewer holding cancel
        // alone. An organizer or a moderator holds edit alone (#500).
        if (actionsState != null && (edits || deletes || writes.isNotEmpty))
          _ActionsMenu(
            title: event.title,
            onEdit: edits ? onEdit : null,
            writes: writes,
            deletes: deletes,
            now: now,
            // Not while a read runs, whose answer landing after the write,
            // or after the edit page's save (#500), would cache the event
            // as it was before (#501, #502). Nor while a request is out or
            // once the delete is done, when a press would send another.
            enabled: !state.reading && !acting,
          ),
      ],
      // Wide on every tab where the screen shows its tabs, for the Games
      // tab's rows two to a line in an expanded window, with Details held to
      // the pane's measure within it, so the header and the tab bar stay
      // where they are as the tabs swap (#949). Without the bar the page is
      // Details alone, at the pane's measure, its banners with it. In a
      // window narrower than the pane's measure neither binds.
      width: shownTabs == null ? BgePageWidth.pane : BgePageWidth.wide,
      // Details holds no list. The Games tab holds the rows of the sub-tab
      // it shows, the lineup's, the nominations' or the pool's, and none
      // while that shows a state (#516, #517, #519, #945).
      semanticChildCount: gamesTab?.rowCount,
      // How many games a run of offers is offering (#851) or how the pool's
      // last write went (#516), then how the viewer's last nominations write
      // went (#517), on either tab, then, on the Games tab, the stale-data
      // banner of the sub-tab shown (#945): answers on a long list, so on
      // screen and heard wherever the list is scrolled. A run can outlast
      // the stay on Games, and a footer left out on Details would silence
      // its live region. Passed on every build where there is a games bloc,
      // so the page keeps one shape as the tabs swap.
      footer: gamesState == null
          ? null
          : EventGamesFooter(
              state: gamesState,
              nominations: nominationsState,
              lineup: lineupState,
              // A take-back's 409 names the step that frees the game, as
              // Take back says up front (#520, #905).
              supplies: takeBackSuppliesById(
                state.detail,
                pool: gamesState.games,
                nominations: nominationsState?.nominations,
                lineup: knownLineup(lineupState),
                now: now(),
              ),
              viewerId: state.detail.attendance?.id,
              // Whose games a take-back of someone else's was about (#518),
              // named as the pool's rows name them.
              names: poolNames(state.detail),
              staleFor: tab == EventDetailTab.games
                  ? EventGamesTabScope.of(context).section
                  : null,
              saidInQuickLook: EventGamesTabScope.of(context).saidInQuickLook,
            ),
      // Above the tabs, and in the semantics tree however far down the page
      // is, so a banner that lands while the user is far down is heard as it
      // arrives. Passed on every build, an empty column with nothing to say,
      // so the call site keeps one shape, as the style guide's Tabs section
      // asks; an empty header adds no node and no height.
      header: _banners(
        context,
        actionsState,
        pollState,
        invitesState,
        acting: acting,
      ),
      slivers: [
        if (shownTabs != null)
          SliverToBoxAdapter(
            key: _tabBarSliverKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                EventDetailTabBar(
                  key: EventDetailScreen.tabBarKey,
                  controller: shownTabs,
                ),
                const BgeGap.lg(),
              ],
            ),
          ),
        ...switch (tab) {
          EventDetailTab.details => [
            SliverToBoxAdapter(
              key: _detailsKey,
              // The pane's measure, centred in the page's wide one where the
              // tabs show (#949).
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: BgePageWidth.pane.resolve(
                      BgeTokens.of(context),
                    ),
                  ),
                  child: _details(
                    context,
                    actionsState,
                    pollState,
                    invitesState,
                    acting: acting,
                  ),
                ),
              ),
            ),
          ],
          EventDetailTab.games => [?gamesTab],
        },
      ],
    );
  }

  /// What answers the whole screen, over every tab: the couldn't-refresh
  /// banner, then how the last action, the last vote and the last invite
  /// went. An empty column where none shows. [acting] is [_build]'s.
  Widget _banners(
    BuildContext context,
    EventActionsState? actionsState,
    EventPollState? pollState,
    EventInvitesState? invitesState, {
    required bool acting,
  }) {
    final l10n = EventsLocalizations.of(context);
    final outcome = actionsState?.outcome;
    final pollOutcome = pollState?.outcome;
    final inviteOutcome = invitesState?.outcome;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (state.refreshFailed || state.refreshing) ...[
          BgeRefreshBanner(
            key: EventDetailScreen.refreshBannerKey,
            retryKey: EventDetailScreen.refreshRetryKey,
            failedMessage: l10n.eventsDetailRefreshFailed,
            inProgressLabel: l10n.eventsRefreshInProgress,
            retryLabel: l10n.eventsRefreshRetry,
            refreshing: state.refreshing,
            // No read while the delete is out or done: its answer could land
            // after the removal and cache the event again (#501).
            onRetry: state.canRetry && !acting ? () => _retry(context) : null,
          ),
          const BgeGap.lg(),
        ],
        // A delete's done has no banner: the screen leaves with a snackbar.
        if (actionsState != null &&
            outcome != null &&
            !_deleted(actionsState)) ...[
          _ActionOutcomeBanner(
            bannerKey: EventDetailScreen.actionOutcomeKey,
            outcome: outcome,
            onDismiss: () => context.read<EventActionsBloc>().add(
              const EventActionOutcomeDismissed(),
            ),
          ),
          const BgeGap.lg(),
        ],
        // A vote's, beside the actions': nothing holds a date write back
        // for a vote that is out, so both can end (#507).
        if (pollOutcome != null) ...[
          _ActionOutcomeBanner(
            bannerKey: EventDetailScreen.pollOutcomeKey,
            outcome: pollOutcome,
            onDismiss: () => context.read<EventPollBloc>().add(
              const EventPollOutcomeDismissed(),
            ),
          ),
          const BgeGap.lg(),
        ],
        // An invite's send, revoke or withdraw (#1119), beside the others:
        // none of them holds an invite back, so each can end.
        if (inviteOutcome != null) ...[
          _InviteOutcomeBanner(
            outcome: inviteOutcome,
            invites: _EventInvitesScope.of(context),
          ),
          const BgeGap.lg(),
        ],
      ],
    );
  }

  /// The Details tab, and the whole page where there are no tabs: the
  /// event's header, its dates, who's coming, and the open invites where the
  /// viewer may list them. [acting] is [_build]'s.
  Widget _details(
    BuildContext context,
    EventActionsState? actionsState,
    EventPollState? pollState,
    EventInvitesState? invitesState, {
    required bool acting,
  }) {
    final snapshot = state.detail.snapshot;
    final event = snapshot.event;
    final invites = invitesState == null
        ? null
        : _EventInvitesScope.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        EventDetailHeader(
          event: event,
          occurrences: snapshot.occurrences,
          now: now,
          householdName: state.householdName,
          role: state.detail.attendance?.role,
        ),
        const BgeGap.xl(),
        _Dates(
          state: state,
          now: now,
          hasActions: actionsState != null,
          poll: pollState,
          onWhoAnswered: onWhoAnswered,
          acting: acting,
          // Not while a read runs, whose answer landing after the write
          // would put the date back as it was (#589). Nor while a request
          // is out or once the delete is done.
          enabled: !state.reading && !acting,
        ),
        const BgeGap.lg(),
        EventAttendeesSection(
          attendees: snapshot.attendees,
          controls: _rsvpControls(context, actionsState, acting: acting),
          reach: actionsState == null
              ? AttendeeReach.none
              : _rosterReach(state),
          viewerAttendeeId: state.detail.attendance?.id,
          // As the dates' controls are: not while a read runs, whose answer
          // landing after the write would put the row back as it was
          // (#589), nor while a request is out or once the delete is done.
          enabled: !state.reading && !acting,
          onAnswer: actionsState == null
              ? null
              : (row, answer) => unawaited(_answerFor(context, row, answer)),
          onRemove: actionsState == null
              ? null
              : (row) => unawaited(_removeAttendee(context, row)),
          inviteButton: _inviteButton(context, invitesState, acting: acting),
        ),
        // Directly under who's coming: who has been asked and hasn't
        // answered (#1119). Only for a viewer who may list them, which the
        // bloc says by not being hidden, and the detail still says: a bloc
        // that lists stays in hand while a write of its is out, after a
        // sync has taken the list away, and its rows' Revoke and Withdraw
        // would then be refused.
        if (invites != null &&
            invitesState != null &&
            invitesState is! EventInvitesHidden &&
            state.listsInvites) ...[
          const BgeGap.lg(),
          EventInvitesSection(
            state: invitesState,
            viewerUserId: invites.viewerUserId,
            onRevoke: invites.revoke,
            onWithdraw: invites.withdraw,
            onMore: invites.more,
            onRetry: invites.retry,
            onDropped: invites.dropEnd,
          ),
        ],
      ],
    );
  }

  /// The viewer's answer to the invitation (#508), or null where none is
  /// offered: no actions bloc, a role that doesn't answer, an event that no
  /// longer takes one, or no row of theirs on the cached roster to send it
  /// for. [acting] is [_build]'s.
  Widget? _rsvpControls(
    BuildContext context,
    EventActionsState? actionsState, {
    required bool acting,
  }) {
    final attendee = state.detail.attendance;
    if (actionsState == null ||
        attendee == null ||
        !state.actions.contains(EventAction.rsvp) ||
        !takesDateWrites(state.detail.snapshot.event)) {
      return null;
    }

    return EventRsvpControls(
      attendee: attendee,
      // Not while a read runs, whose answer landing after the write would
      // put the old answer back (#589). Nor while a request is out or once
      // the delete is done.
      enabled: !state.reading && !acting,
      busy: actionsState.busy,
      onAnswer: (status) => _sendRsvp(context, status),
      onEditNote: () => _sendRsvp(context, null, editNote: true),
    );
  }

  /// *Invite* (#1119), or null where it isn't offered: no way to the page,
  /// no invites bloc, or no role for the viewer to offer
  /// ([EventDetailReady.inviteRoles]), which the role table decides while
  /// the event takes writes, and which is empty once it is cancelled or
  /// archived. It doesn't follow the roster: an owner or admin of the
  /// event's household who doesn't attend is shown no roster, and may still
  /// invite. [acting] is [_build]'s.
  Widget? _inviteButton(
    BuildContext context,
    EventInvitesState? invitesState, {
    required bool acting,
  }) {
    final open = onInvite;
    if (open == null || invitesState == null || state.inviteRoles.isEmpty) {
      return null;
    }

    return _InviteButton(
      // Not while its own send is out, nor while another request is or once
      // the delete is done. A running read doesn't hold it: an invite
      // writes nothing the read could put back.
      enabled: !invitesState.sending && !acting,
      onPressed: () => _invite(context, open),
    );
  }
}

/// *Invite* (#1119). Opens the invite page, and is held through the send
/// the page answers with, as the RSVP's note button is through its note
/// ([EventRsvpControls]).
///
/// The page hands the focus back to it as it closes, just before the invite
/// goes out, and a disabled button can't hold focus (#607). So while it is
/// unavailable after its own press, through the send, it stays enabled and
/// ignores presses, saying it is inviting. While it is unavailable for
/// another reason, another request, it is disabled, and offline too (#49).
/// The press is held through [HeldPress], and forgotten the first time the
/// button is built available after its invite went out, and as soon as the
/// page answers with nothing to send.
class _InviteButton extends StatefulWidget {
  const _InviteButton({required this.enabled, required this.onPressed});

  /// Whether it may be pressed now: false while an invite is on its way, a
  /// request is out or the delete is done.
  final bool enabled;

  /// Opens the page and sends what it answers. Completes true when an
  /// invite was sent, and false when nothing was.
  final Future<bool> Function() onPressed;

  @override
  State<_InviteButton> createState() => _InviteButtonState();
}

class _InviteButtonState extends State<_InviteButton>
    with HeldPress<_InviteButton> {
  /// Built available after its invite went out: the send has ended, or
  /// ended before a frame showed it.
  @override
  bool get heldActionOver => widget.enabled;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    final offline = BgeConnectivityScope.offlineOf(context);
    // Offline it is disabled, pressed or not: no press made it so (#49).
    final inert = heldInert(
      available: widget.enabled && !offline,
      disabled: offline,
    );
    final label = inert ? l10n.eventsInviteInProgress : l10n.eventsInvite;

    return BgeOnlineOnly(
      enabled: widget.enabled || inert,
      child: BgeInertButton(
        inert: inert,
        label: label,
        onPressed: (widget.enabled && !offline) || inert
            ? () => unawaited(holdPress(widget.onPressed))
            : null,
        builder: (context, focusNode, onPressed) => TextButton.icon(
          key: EventDetailScreen.inviteKey,
          focusNode: focusNode,
          onPressed: onPressed,
          icon: inert
              ? const _HeldSpinner()
              : const Icon(Icons.person_add_alt_1_outlined),
          label: Text(label),
        ),
      ),
    );
  }
}

/// The held button's icon while the invite its press sent runs: scaled with
/// the label beside it, in the button's icon colour, as the RSVP note
/// button's is.
class _HeldSpinner extends StatelessWidget {
  const _HeldSpinner();

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: BgeTextScale.clampedOf(context)
        .scale(BgeTokens.of(context).spaceMd),
    child: CircularProgressIndicator(
      strokeWidth: 2,
      color: IconTheme.of(context).color,
    ),
  );
}

/// How the screen opens the invite page: [EventDetailScreen.onInvite].
typedef _OpenInvite = Future<EventInviteRequest?> Function(
  BuildContext context,
  InviteToEventArgs args,
);

/// Builds the page again at its next time boundary (#502, #655): the
/// event's start or end, or a proposed date passing ([nextDetailBoundary]),
/// or an open nomination's deadline passing, which turns its line
/// ([nextDeadlinePassing], #517).
///
/// Nothing writes to the cache as time passes, and the page reads the clock
/// only as it builds, so without this its status line, its menu and the
/// dates' controls would stay as they were while the screen is open.
///
/// The timer is set again whenever the event or its dates may have changed,
/// and each time it fires. It waits a day at most, as the overview's does: a
/// browser fires a timeout longer than about 24.8 days at once.
///
/// Each time it fires it tells [onTick] too, for what reads the clock
/// outside the page: a Games tab quick look, on the root navigator, moves
/// on at the page's boundaries, by the page's clock (#957).
class _ClockedPage extends StatefulWidget {
  const _ClockedPage({
    required this.event,
    required this.occurrences,
    required this.nominations,
    required this.now,
    required this.builder,
    this.onTick,
  });

  final Event event;
  final List<EventOccurrence> occurrences;

  /// The event's nominations as last read, none where there are no blocs.
  final List<EventNomination> nominations;
  final DateTime Function() now;

  /// The page, built again each time the timer fires.
  final WidgetBuilder builder;

  /// Told each time the timer fires, after it is set again: the Games tab's
  /// [EventGamesTabController.clockTicked]. Null tells nobody.
  final VoidCallback? onTick;

  @override
  State<_ClockedPage> createState() => _ClockedPageState();
}

class _ClockedPageState extends State<_ClockedPage> {
  /// The longest [_timer] waits before it is set again.
  static const _maxWait = Duration(days: 1);

  /// Fires when the page next moves on with the clock, if it will.
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _arm();
  }

  @override
  void didUpdateWidget(_ClockedPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A read or a sync can have moved the dates, and a nominations read the
    // deadlines, and the boundary with them.
    _arm();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _arm() {
    _timer?.cancel();
    _timer = null;
    final now = widget.now();
    final boundaries = [
      ?nextDetailBoundary(widget.event, widget.occurrences, now: now),
      ?nextDeadlinePassing(widget.nominations, now: now),
    ];
    if (boundaries.isEmpty) return;
    final next = boundaries.reduce((a, b) => a.isBefore(b) ? a : b);

    // Never negative: the boundary lies after now.
    final wait = next.difference(now);
    _timer = Timer(wait < _maxWait ? wait : _maxWait, _tick);
  }

  void _tick() {
    _arm();
    // The page reads the clock again as it builds.
    setState(() {});
    widget.onTick?.call();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

/// The app bar's More actions menu (#501): Edit where the viewer may edit
/// the event (#500), then the status changes they may make as it stands
/// (#502), then Delete where they may delete it. See [EventDetailScreen] on
/// how each is sent.
class _ActionsMenu extends StatelessWidget {
  const _ActionsMenu({
    required this.title,
    required this.writes,
    required this.deletes,
    required this.enabled,
    required this.now,
    this.onEdit,
  });

  /// The event's title, for the dialogs'.
  final String title;

  /// Opens the edit page ([EventDetailScreen.onEdit]), or null where the
  /// menu offers no Edit.
  final Future<void> Function(BuildContext context)? onEdit;

  /// The status changes the menu offers, in its order ([_statusWritesFor]).
  final List<EventStatusWrite> writes;

  /// Whether the menu offers Delete.
  final bool deletes;

  /// Whether the items may be pressed now. When they may not, they stay in
  /// the menu, disabled, rather than leaving it empty.
  final bool enabled;

  /// The screen's clock, which a status change is checked against again
  /// once its dialog closes.
  final DateTime Function() now;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    // Each is a direct write, or opens a page whose save is one (#500), so it
    // waits for a connection (#49). The anchor button stays enabled, so the
    // menu can be opened to read why.
    final pressable = enabled && !BgeConnectivityScope.offlineOf(context);
    final onEdit = this.onEdit;

    return BgeOnlineOnlyMenu(
      builder: (context, menu) => MenuAnchor(
        controller: menu,
        // Left unconstrained, the panel sits in a hard-clipped box as wide as
        // its widest entry, which at 2.0 text runs past a phone's edge. Held
        // to the screen, the entries wrap instead.
        crossAxisUnconstrained: false,
        menuChildren: [
          if (onEdit != null)
            MenuItemButton(
              key: EventDetailScreen.editKey,
              overflowAxis: Axis.vertical,
              onPressed: pressable
                  ? () => unawaited(_edit(context, onEdit))
                  : null,
              child: BgeOnlineOnlyLabel(l10n.eventsDetailEdit),
            ),
          for (final write in writes)
            MenuItemButton(
              key: switch (write) {
                EventStatusWrite.cancel => EventDetailScreen.cancelKey,
                EventStatusWrite.reopen => EventDetailScreen.reopenKey,
                EventStatusWrite.archive => EventDetailScreen.archiveKey,
                EventStatusWrite.unarchive => EventDetailScreen.unarchiveKey,
              },
              overflowAxis: Axis.vertical,
              onPressed: pressable
                  ? () => unawaited(_writeStatus(context, write))
                  : null,
              child: BgeOnlineOnlyLabel(switch (write) {
                EventStatusWrite.cancel => l10n.eventsDetailCancel,
                EventStatusWrite.reopen => l10n.eventsDetailReopen,
                EventStatusWrite.archive => l10n.eventsDetailArchive,
                EventStatusWrite.unarchive => l10n.eventsDetailUnarchive,
              }),
            ),
          if (deletes)
            MenuItemButton(
              key: EventDetailScreen.deleteKey,
              overflowAxis: Axis.vertical,
              onPressed: pressable ? () => unawaited(_delete(context)) : null,
              child: BgeOnlineOnlyLabel(l10n.eventsDetailDelete),
            ),
        ],
        builder: (context, controller, _) => MergeSemantics(
          child: Semantics(
            expanded: controller.isOpen,
            child: IconButton(
              key: EventDetailScreen.moreActionsKey,
              icon: const Icon(Icons.more_vert),
              tooltip: l10n.eventsDetailMoreActions,
              onPressed: controller.isOpen ? controller.close : controller.open,
            ),
          ),
        ),
      ),
    );
  }

  /// Opens the edit page through [open] (#500), and reads the event again
  /// once it has closed: the server works out other fields from an edit, and
  /// one it refused may mean the viewer's role has changed. Nothing is read
  /// once the screen has gone.
  Future<void> _edit(
    BuildContext context,
    Future<void> Function(BuildContext context) open,
  ) async {
    // Read before the page opens, as a write's blocs are.
    final detail = context.read<EventDetailBloc>();
    await open(context);
    // The bloc can still read as open just after its provider has gone.
    if (!context.mounted || detail.isClosed) return;
    detail.add(const EventDetailRetryRequested());
  }

  Future<void> _delete(BuildContext context) async {
    // Cancel instead runs inside ask: only Delete's dialog chooses it, and
    // that dialog opens inside ask, so the blocs are read before it opens.
    await sendDetailWrite<_DeleteChoice>(
      context,
      ask: () async {
        final choice = await _confirmDelete(context);
        if (choice == _DeleteChoice.cancelInstead && context.mounted) {
          // The delete's dialog has closed, and Cancel's opens in its place
          // (#502), to be sent as Cancel from the menu is.
          await _writeStatus(context, EventStatusWrite.cancel);
        }
        return choice == _DeleteChoice.delete ? choice : null;
      },
      // A read can have started while the dialog was open, and Delete waits
      // for it to end (#501). The id is the detail's then, not the one the
      // screen was opened on, which a reconcile can have moved (#499).
      check: (state, _) =>
          SendWrite(EventDeleteRequested(state.detail.snapshot.event.id)),
    );
  }

  /// Delete's dialog. Where the menu offers Cancel, it offers *Cancel event
  /// instead* too (#502): a cancel tells everyone on the event and keeps it,
  /// where a delete takes it from everyone and tells nobody. It has three
  /// answers, so it is built here, laid out as `showConfirmDialog` lays out
  /// its two.
  Future<_DeleteChoice> _confirmDelete(BuildContext context) async {
    final l10n = EventsLocalizations.of(context);
    final offersCancel = writes.contains(EventStatusWrite.cancel);
    final dialogTitle = l10n.eventsDeleteConfirmTitle(title);
    final choice = await showBgeDialog<_DeleteChoice>(
      context,
      semanticLabel: dialogTitle,
      builder: (dialogContext) {
        void choose(_DeleteChoice choice) =>
            Navigator.of(dialogContext).pop(choice);

        return AlertDialog(
          // At 2.0 text a long title and the body can outgrow a phone's
          // height. Buttons that don't fit side by side stack, each as wide
          // as its label needs, up to the dialog's width.
          scrollable: true,
          semanticLabel: dialogTitle,
          title: Text(dialogTitle),
          content: Text(l10n.eventsDeleteConfirmBody),
          actions: [
            TextButton(
              onPressed: () => choose(_DeleteChoice.keep),
              child: Text(l10n.eventsDeleteConfirmKeep),
            ),
            if (offersCancel)
              TextButton(
                key: EventDetailScreen.cancelInsteadKey,
                onPressed: () => choose(_DeleteChoice.cancelInstead),
                child: Text(l10n.eventsDeleteCancelInstead),
              ),
            TextButton(
              key: EventDetailScreen.deleteConfirmKey,
              style: destructiveButtonStyle(dialogContext),
              onPressed: () => choose(_DeleteChoice.delete),
              child: Text(l10n.eventsDeleteConfirm),
            ),
          ],
        );
      },
    );
    return choice ?? _DeleteChoice.keep;
  }

  /// Asks for [write] where it asks first, then sends it (#502). See
  /// [EventDetailScreen].
  Future<void> _writeStatus(
    BuildContext context,
    EventStatusWrite write,
  ) async {
    await sendDetailWrite<_StatusRequest>(
      context,
      ask: () => switch (write) {
        EventStatusWrite.cancel => _askCancel(context),
        EventStatusWrite.reopen => _askReopen(context),
        // No dialog: they tell nobody, and one tap undoes the other.
        EventStatusWrite.archive => Future.value(EventArchiveRequested.new),
        EventStatusWrite.unarchive => Future.value(EventUnarchiveRequested.new),
      },
      // A read can have started while a dialog was open, and the write waits
      // for it to end, as Delete does (#501). The event is the detail's as
      // it is then, whose id a reconcile can have moved (#499).
      check: (state, request) {
        // A sync can have changed the status or the viewer's role
        // meanwhile, or a date can have ended and moved the status on. The
        // page already shows the menu as it is then, and nothing is sent
        // that it no longer offers. Its banner says so, or a screen reader
        // would hear nothing happen, and a typed reason would go without a
        // word.
        final shown = state.detail.snapshot;
        final status = eventStatusAt(
          shown.event,
          shown.occurrences,
          now: now(),
        );
        if (!_statusWritesFor(status, state.actions).contains(write)) {
          return DropWrite(EventWriteDropped.status(write));
        }
        return SendWrite(request(shown.event.id));
      },
    );
  }

  /// Cancel's dialog, with its optional reason: null when the event is
  /// kept, else the request to send. A blank reason is sent as none.
  Future<_StatusRequest?> _askCancel(BuildContext context) async {
    final l10n = EventsLocalizations.of(context);
    final reason = await showCancelReasonDialog(
      context,
      title: l10n.eventsCancelConfirmTitle(title),
      body: l10n.eventsCancelConfirmBody,
      keepLabel: l10n.eventsCancelConfirmKeep,
      confirmLabel: l10n.eventsCancelConfirm,
      reasonKey: EventDetailScreen.cancelReasonKey,
      confirmKey: EventDetailScreen.cancelConfirmKey,
    );
    if (reason == null) return null;
    EventActionsEvent cancelRequest(String eventId) =>
        EventCancelRequested(eventId, reason: reason);
    return cancelRequest;
  }

  /// Reopen's dialog, which asks first since a reopen tells everyone on the
  /// event: null when it stays cancelled, else the request to send.
  Future<_StatusRequest?> _askReopen(BuildContext context) async {
    final l10n = EventsLocalizations.of(context);
    final confirmed = await showConfirmDialog(
      context,
      title: l10n.eventsReopenConfirmTitle(title),
      body: l10n.eventsReopenConfirmBody,
      keepLabel: l10n.eventsReopenConfirmKeep,
      confirmLabel: l10n.eventsReopenConfirm,
      confirmKey: EventDetailScreen.reopenConfirmKey,
    );
    return confirmed ? EventReopenRequested.new : null;
  }
}

/// An event status write's request, built from the id of the event as the
/// detail shows it once its dialog closes (#502).
typedef _StatusRequest = EventActionsEvent Function(String eventId);

/// How Delete's dialog closed (#502).
enum _DeleteChoice {
  /// *Keep event*, or dismissed: nothing is sent.
  keep,

  /// *Delete*.
  delete,

  /// *Cancel event instead*: Cancel's dialog opens.
  cancelInstead,
}

/// The status changes the menu offers on an event reading [status], to a
/// viewer holding [actions] (#502): Cancel or Reopen, then Archive or
/// Unarchive.
///
/// The role table gives `cancel` and `archive`, and the status picks which
/// of each pair, as the server allows them. Cancel until the event is
/// cancelled or archived, Reopen once it is cancelled. Archive once it is
/// cancelled or has ended, and Unarchive once it is archived, which offers
/// nothing else: it has to be unarchived first. An unknown status, which a
/// newer server sent, offers neither.
List<EventStatusWrite> _statusWritesFor(
  EventStatus status,
  Set<EventAction> actions,
) => [
  if (actions.contains(EventAction.cancel))
    ?switch (status) {
      EventStatus.planning ||
      EventStatus.scheduled ||
      EventStatus.ongoing ||
      EventStatus.completed => EventStatusWrite.cancel,
      EventStatus.cancelled => EventStatusWrite.reopen,
      EventStatus.archived || EventStatus.unknown => null,
    },
  if (actions.contains(EventAction.archive))
    ?switch (status) {
      EventStatus.completed ||
      EventStatus.cancelled => EventStatusWrite.archive,
      EventStatus.archived => EventStatusWrite.unarchive,
      EventStatus.planning ||
      EventStatus.scheduled ||
      EventStatus.ongoing ||
      EventStatus.unknown => null,
    },
];

/// The dates section (#498), with each date's menu and *Add a date* where
/// the viewer may use them (#506), and a poll's answers (#507). See
/// [EventDetailScreen] on how a choice is sent.
class _Dates extends StatelessWidget {
  const _Dates({
    required this.state,
    required this.now,
    required this.hasActions,
    required this.enabled,
    required this.acting,
    this.poll,
    this.onWhoAnswered,
  });

  final EventDetailReady state;
  final DateTime Function() now;

  /// Whether an [EventActionsBloc] is provided above. Without one the dates
  /// offer nothing.
  final bool hasActions;

  /// Whether the controls may be pressed now.
  final bool enabled;

  /// Whether a date write or Delete is out, or the delete is done. All that
  /// holds the poll's answers: see [EventDetailScreen].
  final bool acting;

  /// The poll's state, or null where there is no [EventPollBloc] and no
  /// poll shows.
  final EventPollState? poll;
  final void Function(BuildContext context)? onWhoAnswered;

  @override
  Widget build(BuildContext context) {
    final snapshot = state.detail.snapshot;
    final event = snapshot.event;
    return EventDatesSection(
      occurrences: snapshot.occurrences,
      schedulingMode: event.schedulingMode,
      now: now,
      actionsFor: hasActions
          ? (occurrence, at) =>
                dateActionsFor(event, occurrence, state.actions, now: at)
          : null,
      onAdd:
          hasActions && canAddDate(event, snapshot.occurrences, state.actions)
          ? () => unawaited(
              _send(context, EventAction.addDate, () => _askAdd(context)),
            )
          : null,
      onAction: hasActions
          ? (occurrence, action) => unawaited(
              _send(
                context,
                action,
                () => _ask(context, occurrence, action),
                occurrenceId: occurrence.id,
              ),
            )
          : null,
      poll: _pollView(context),
      enabled: enabled,
    );
  }

  /// The poll on the dates (#507), or null where none shows: no poll bloc,
  /// or no poll the server can be asked about, by the check the reads use.
  DatesPollView? _pollView(BuildContext context) {
    final poll = this.poll;
    if (poll == null || !_pollShows(state)) return null;

    final event = state.detail.snapshot.event;
    final onWhoAnswered = this.onWhoAnswered;
    return datesPollView(
      snapshot: state.detail.snapshot,
      viewer: state.detail.attendance,
      actions: state.actions,
      poll: poll,
      acting: acting,
      // Sent at once: no read can overwrite a vote, since the summary
      // isn't cached.
      onVote: (occurrence, response) => context.read<EventPollBloc>().add(
        EventPollVoted(event.id, occurrence.id, response),
      ),
      onRetry: () =>
          context.read<EventPollBloc>().add(EventPollRetryRequested(event.id)),
      onWhoAnswered: onWhoAnswered == null
          ? null
          : () => onWhoAnswered(context),
    );
  }

  /// Asks through [ask]'s dialog, then sends the request it answers for
  /// [action], as Delete does: on date [occurrenceId], or null for an add.
  Future<void> _send(
    BuildContext context,
    EventAction action,
    Future<_DateRequest?> Function() ask, {
    String? occurrenceId,
  }) async {
    await sendDetailWrite<_DateRequest>(
      context,
      ask: ask,
      // A read can have started while the dialog was open, and the write
      // waits for it to end (#589). The event is the detail's as it is then,
      // whose id a reconcile can have moved (#499).
      check: (state, request) {
        // A sync can have cancelled the event while the dialog was open, and
        // the server still takes an edit or a removal on a cancelled event
        // (backend#956). Or taken the action from the viewer, and the server
        // still takes a confirm, decline or cancel from an organizer
        // (backend#979). The page already shows either, without the
        // control, and its banner says the write was dropped, or a screen
        // reader would hear nothing happen (#655).
        final shown = state.detail.snapshot;
        if (!takesDateWrites(shown.event) || !state.actions.contains(action)) {
          return DropWrite(EventWriteDropped(action));
        }

        // Or the date can have passed while the dialog was open, and the
        // server still takes a confirm on a passed date (backend#1005), so
        // the clock is read again (#655). The page moved on as it passed,
        // without the control. A date that changed meanwhile is checked the
        // same way, and one gone meanwhile goes on to the server, whose
        // answer says so.
        final occurrence = occurrenceId == null
            ? null
            : shown.occurrences.where((o) => o.id == occurrenceId).firstOrNull;
        if (occurrence != null) {
          final offered = dateActionsFor(
            shown.event,
            occurrence,
            state.actions,
            now: now(),
          );
          if (!offered.contains(action)) {
            return DropWrite(EventWriteDropped(action));
          }
        }
        return SendWrite(request(shown));
      },
    );
  }

  Future<_DateRequest?> _askAdd(BuildContext context) async {
    final draft = await showAddDateDialog(context, now: now);
    if (draft == null) return null;
    // After the event's last date, as the dates stand once it is sent.
    EventActionsEvent addRequest(EventSnapshot shown) => EventDateAddRequested(
      shown.event.id,
      draft,
      sortOrder: nextSortOrder(shown.occurrences),
    );
    return addRequest;
  }

  Future<_DateRequest?> _ask(
    BuildContext context,
    EventOccurrence occurrence,
    EventAction action,
  ) async {
    final name = eventDateName(context, occurrence, now: now());
    final id = occurrence.id;

    switch (action) {
      case EventAction.editDate:
        final update = await showEditDateDialog(context, occurrence, now: now);
        if (update == null) return null;
        EventActionsEvent editRequest(EventSnapshot shown) =>
            EventDateEditRequested(shown.event.id, id, update);
        return editRequest;
      case EventAction.confirmDate:
        final confirm = await showConfirmDateDialog(
          context,
          name,
          offerDeclineOthers: _offersDeclineOthers(occurrence),
        );
        if (confirm == null) return null;
        // The others as the event stands once it is sent (#507).
        EventActionsEvent confirmRequest(EventSnapshot shown) =>
            EventDateConfirmRequested(
              shown.event.id,
              id,
              decline: confirm.declineOthers
                  ? _otherProposed(shown.occurrences, id)
                  : const [],
            );
        return confirmRequest;
      case EventAction.declineDate:
        if (!await showDeclineDateDialog(context, name)) return null;
        EventActionsEvent declineRequest(EventSnapshot shown) =>
            EventDateDeclineRequested(shown.event.id, id);
        return declineRequest;
      case EventAction.cancelDate:
        final reason = await showCancelDateDialog(
          context,
          name,
          removing: false,
        );
        if (reason == null) return null;
        EventActionsEvent cancelRequest(EventSnapshot shown) =>
            EventDateCancelRequested(shown.event.id, id, reason: reason);
        return cancelRequest;
      // The server removes a Confirmed date only once it is cancelled
      // (#446), so one dialog asks for both, and its reason goes with the
      // cancel.
      case EventAction.removeDate
          when occurrence.status == OccurrenceStatus.confirmed:
        final reason = await showCancelDateDialog(
          context,
          name,
          removing: true,
        );
        if (reason == null) return null;
        EventActionsEvent cancelAndRemoveRequest(EventSnapshot shown) =>
            EventDateRemoveRequested(
              shown.event.id,
              id,
              cancelFirst: true,
              reason: reason,
            );
        return cancelAndRemoveRequest;
      case EventAction.removeDate:
        if (!await showRemoveDateDialog(context, name)) return null;
        EventActionsEvent removeRequest(EventSnapshot shown) =>
            EventDateRemoveRequested(shown.event.id, id);
        return removeRequest;
      // A date's menu offers only the date actions above.
      case EventAction.edit:
      case EventAction.editRules:
      case EventAction.delete:
      case EventAction.cancel:
      case EventAction.archive:
      case EventAction.addDate:
      case EventAction.voteAvailability:
      case EventAction.rsvp:
      case EventAction.manageAttendees:
      case EventAction.approveGame:
      case EventAction.rejectGame:
      case EventAction.resolveNomination:
      case EventAction.offerGame:
      case EventAction.nominateGame:
      case EventAction.voteGame:
      case EventAction.manageOfferedGames:
      case EventAction.addToLineup:
      case EventAction.removeFromLineup:
        return null;
    }
  }

  /// Whether confirming [occurrence] offers to decline the event's other
  /// proposed dates in the same step (#507): on a poll that has another, to
  /// a viewer who may decline them.
  bool _offersDeclineOthers(EventOccurrence occurrence) {
    final snapshot = state.detail.snapshot;
    return snapshot.event.schedulingMode == EventSchedulingMode.poll &&
        state.actions.contains(EventAction.declineDate) &&
        _otherProposed(snapshot.occurrences, occurrence.id).isNotEmpty;
  }
}

/// The ids of [occurrences]' proposed dates other than [id], in order.
List<String> _otherProposed(List<EventOccurrence> occurrences, String id) => [
  for (final occurrence in occurrences)
    if (occurrence.id != id && occurrence.status == OccurrenceStatus.proposed)
      occurrence.id,
];

/// A date's request, built from the event as the detail shows it once the
/// dialog closes.
typedef _DateRequest = EventActionsEvent Function(EventSnapshot shown);

/// Sends the viewer's answer [status], or with [editNote] their current
/// answer with the note its dialog asks for (#508), and answers whether it
/// sent it: not when a dialog was cancelled, the note was saved unchanged,
/// the answer is already the viewer's, the read it waited for left no event to
/// show, the write was dropped, or another request is out. The controls hold
/// the control pressed only while what it sent is out. See
/// [EventDetailScreen].
Future<bool> _sendRsvp(
  BuildContext context,
  EventParticipationStatus? status, {
  bool editNote = false,
}) {
  return sendDetailWrite<_RsvpAsked>(
    context,
    ask: () async {
      if (editNote) {
        final shown = context.read<EventDetailBloc>().state;
        final shownNote = shown is EventDetailReady
            ? shown.detail.attendance?.notes
            : null;
        final notes = await showRsvpNoteDialog(context, note: shownNote);
        if (notes == null) return null;
        return (notes: notes, shownNote: shownNote);
      }
      if (status == EventParticipationStatus.notAttending) {
        // It pauses the nominations of the games the viewer is bringing,
        // whoever made them, and takes those games off the dates ahead
        // (#823). Coming back brings the nominations back, but not the
        // games.
        final l10n = EventsLocalizations.of(context);
        final confirmed = await showConfirmDialog(
          context,
          title: l10n.eventsRsvpNotGoingTitle,
          body: l10n.eventsRsvpNotGoingBody,
          keepLabel: l10n.eventsRsvpNotGoingKeep,
          confirmLabel: l10n.eventsRsvpNotGoingConfirm,
          destructive: true,
          confirmKey: EventDetailScreen.rsvpNotGoingConfirmKey,
        );
        if (!confirmed) return null;
      }
      return (notes: null, shownNote: null);
    },
    // A read can have started while a dialog was open, and the write waits
    // for it to end, as a date's does (#589). The event and the viewer's row
    // are the detail's as they are then, whose ids a reconcile can have
    // moved (#499).
    check: (state, asked) {
      final (:notes, :shownNote) = asked;
      // A sync can have cancelled or archived the event while a dialog was
      // open, taken the viewer off it, or left their row with a role or an
      // answer this client doesn't know, which a note would go out with.
      // The page already shows that, without the controls or without the
      // note, and the banner says the write was dropped, or a screen reader
      // would hear nothing happen.
      final event = state.detail.snapshot.event;
      final attendance = state.detail.attendance;
      // A note saved as the dialog showed it, or as it stands now, sends
      // nothing, and so does the answer the viewer already gave. The server
      // takes every send as a new answer: it notifies the host that the
      // viewer answered, and an answer of Going or Not going takes a new
      // date. Saving the note the dialog opened on would also put it back
      // over one another device saved while the dialog was open.
      if (notes != null &&
          (notes == (shownNote ?? '').trim() ||
              (attendance != null &&
                  notes == (attendance.notes ?? '').trim()))) {
        return const SkipWrite();
      }
      if (status != null && status == attendance?.status) {
        return const SkipWrite();
      }
      final answer = status ?? attendance?.status;
      if (attendance == null ||
          answer == null ||
          answer == EventParticipationStatus.unknown ||
          !takesDateWrites(event) ||
          !state.actions.contains(EventAction.rsvp)) {
        return const DropWrite(EventWriteDropped(EventAction.rsvp));
      }
      return SendWrite(
        EventRsvpRequested(event.id, attendance.id, answer, notes: notes),
      );
    },
  );
}

/// What an answer's dialog asked (#508): the note typed, and the note the
/// dialog opened on, for a note's edit; neither for an answer.
typedef _RsvpAsked = ({String? notes, String? shownNote});

/// Removes [row] from the roster once its dialog is confirmed (#510). See
/// [EventDetailScreen].
Future<void> _removeAttendee(BuildContext context, EventAttendee row) async {
  await sendDetailWrite<bool>(
    context,
    ask: () async {
      // It pauses the nominations of the games they're bringing, whoever
      // made them, takes those games off the dates ahead, and their votes
      // stop counting, so it always asks, naming them (#510).
      final l10n = EventsLocalizations.of(context);
      final name = row.name ?? l10n.eventsAttendeeSomeone;
      final confirmed = await showConfirmDialog(
        context,
        title: l10n.eventsAttendeeRemoveTitle(name),
        body: l10n.eventsAttendeeRemoveBody(name),
        keepLabel: l10n.eventsAttendeeRemoveKeep,
        confirmLabel: l10n.eventsAttendeeRemoveConfirm,
        destructive: true,
        confirmKey: EventDetailScreen.attendeeRemoveConfirmKey,
      );
      return confirmed ? true : null;
    },
    // A read can have started while the dialog was open, and the write waits
    // for it to end, as a date's does (#589). The event and the row are the
    // detail's as they are then.
    check: (state, _) {
      final shown = _actableRow(state, row.id, canRemoveAttendee);
      if (shown == null) {
        return DropWrite(
          EventWriteDropped.attendee(EventAttendeeWrite.remove, name: row.name),
        );
      }
      return SendWrite(
        EventAttendeeRemoveRequested(
          state.detail.snapshot.event.id,
          shown.id,
          name: row.name,
        ),
      );
    },
  );
}

/// Sets [row]'s answer to [status] for them (#510): Not going once its
/// dialog is confirmed, Going and Maybe at once. It sends no note, so theirs
/// stays. See [EventDetailScreen].
Future<void> _answerFor(
  BuildContext context,
  EventAttendee row,
  EventParticipationStatus status,
) async {
  await sendDetailWrite<EventParticipationStatus>(
    context,
    ask: () async {
      if (status != EventParticipationStatus.notAttending) return status;
      // As the viewer's own Not going does (#823), it pauses the
      // nominations of the games they're bringing and takes those games
      // off the dates ahead, and their votes stop counting, so it asks
      // first, naming them.
      final l10n = EventsLocalizations.of(context);
      final name = row.name ?? l10n.eventsAttendeeSomeone;
      final confirmed = await showConfirmDialog(
        context,
        title: l10n.eventsAttendeeNotGoingTitle(name),
        body: l10n.eventsAttendeeNotGoingBody(name),
        keepLabel: l10n.eventsAttendeeNotGoingKeep,
        confirmLabel: l10n.eventsRsvpNotGoingConfirm,
        destructive: true,
        confirmKey: EventDetailScreen.attendeeNotGoingConfirmKey,
      );
      return confirmed ? status : null;
    },
    // As Remove's does, against the detail once any read has ended.
    check: (state, status) {
      // The answer they already have sends nothing, as the viewer's own
      // doesn't: the server takes every send as a new answer, and a sync
      // can have brought it while the dialog was open.
      final roster = state.detail.snapshot.attendees ?? const [];
      if (roster.any((shown) => shown.id == row.id && shown.status == status)) {
        return const SkipWrite();
      }
      final shown = _actableRow(state, row.id, canSetAnswerFor);
      if (shown == null) {
        return DropWrite(
          EventWriteDropped.attendee(EventAttendeeWrite.answer, name: row.name),
        );
      }
      return SendWrite(
        EventAttendeeAnswerRequested(
          state.detail.snapshot.event.id,
          shown.id,
          status,
          name: row.name,
        ),
      );
    },
  );
}

/// Opens the invite page through [open] (#1119), with the roles the viewer
/// may offer as the detail shows them now, and sends the invite it answers
/// with. Answers whether the send was handed on: not when the page
/// answered nothing, or the send was dropped. See [EventDetailScreen].
///
/// The roles are asked again once the page has closed, and once any read
/// running then has ended (`readEnded`), as the detail's writes are: a
/// sync can have narrowed them meanwhile, turned members' invites off, or
/// cancelled or archived the event, which leaves none, and the read can be
/// bringing that. They are asked once more as the send goes out, after its
/// session check. A role the viewer may no longer
/// offer is not sent: the banner says so, naming the role while another is
/// left, or a screen reader would hear nothing happen (#655). Nothing else
/// is checked here.
/// Whether the person is already coming, or already invited, is the
/// server's to say, with a 409, and so is an event deleted meanwhile.
Future<bool> _invite(BuildContext context, _OpenInvite open) async {
  // Read before the page opens: the screen under it can rebuild without
  // the button, and take the context it was asked from with it.
  final invites = _EventInvitesScope.of(context);
  final detail = context.read<EventDetailBloc>();
  final shown = detail.state;
  // The detail can be a step ahead of the frame the button was built from,
  // and the button is going with the next one. The page needs a role to
  // offer.
  if (shown is! EventDetailReady || shown.inviteRoles.isEmpty) return false;

  final request = await open(
    context,
    InviteToEventArgs(roles: shown.inviteRoles),
  );
  if (request == null) return false;
  final now = await readEnded(detail);
  // Gone, or no longer read: nothing to invite to.
  if (now is! EventDetailReady) return false;
  return invites.send(request, offered: now.inviteRoles);
}

/// Whether [outcome] is a send the server refused in a way that the event,
/// as read, may be out of date (#1119): a 403, whether the event no longer
/// lets its members invite or the viewer's role no longer reaches it or the
/// role offered, or a 404, which is the event's or the invitee's to have
/// gone. A revoke's or a withdraw's 404 is the invite's, and reads only the
/// list again.
bool _sendRereadsEvent(EventInviteOutcome? outcome) {
  final error = outcome?.error;
  if (outcome?.write != EventInviteWrite.send ||
      error is! InviteRefusedException) {
    return false;
  }
  return error.statusCode == 403 || error.statusCode == 404;
}

/// Row [id] of the roster [state] shows, where its menu would still offer
/// the write [allows] decides on: the event takes it, the role table still
/// gives the viewer the roster, and [allows] still holds for the row. Null
/// where a sync changed any of that while a dialog was open, or took the
/// row off. The page already shows that, without the item, and the write's
/// banner says the roster changed, or a screen reader would hear nothing
/// happen (#655).
EventAttendee? _actableRow(
  EventDetailReady state,
  String id,
  bool Function(
    AttendeeReach reach,
    EventAttendee row, {
    required String? viewerAttendeeId,
  })
  allows,
) {
  final reach = _rosterReach(state);
  if (reach == AttendeeReach.none) return null;
  final row = state.detail.snapshot.attendees
      ?.where((shown) => shown.id == id)
      .firstOrNull;
  if (row == null ||
      !allows(reach, row, viewerAttendeeId: state.detail.attendance?.id)) {
    return null;
  }
  return row;
}

/// How far [state]'s viewer reaches over its roster (#510): as the role
/// table says while the event takes the write, and [AttendeeReach.none] once
/// it is cancelled or archived. The menus and the writes' re-checks all ask
/// this. Invite doesn't: who may invite is a table of its own (#1119),
/// which [EventDetailReady.inviteRoles] holds to the same events.
AttendeeReach _rosterReach(EventDetailReady state) =>
    takesDateWrites(state.detail.snapshot.event)
    ? state.attendeeReach
    : AttendeeReach.none;

/// How the last invite's send, revoke or withdraw ended (#1119), in the
/// page's header until dismissed or replaced by the next one's. A live
/// region, as every [BgeInlineBanner] is, so it is heard as it lands
/// wherever the page is scrolled.
///
/// A refusal is a warning: the server said no, and says why. A write that
/// ended without an answer is an error.
class _InviteOutcomeBanner extends StatelessWidget {
  const _InviteOutcomeBanner({required this.outcome, required this.invites});

  final EventInviteOutcome outcome;

  /// The host, for the Dismiss and its focus.
  final _EventInvitesHostState invites;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);

    return BgeInlineBanner(
      key: EventDetailScreen.inviteOutcomeKey,
      tone: switch (outcome.result) {
        InviteAnswerResult.done => BgeBannerTone.success,
        InviteAnswerResult.refused => BgeBannerTone.warning,
        InviteAnswerResult.failed => BgeBannerTone.error,
      },
      message: eventInviteMessage(l10n, outcome),
      action: TextButton(
        key: EventDetailScreen.inviteOutcomeDismissKey,
        focusNode: invites.dismissFocus,
        onPressed: invites.dismissOutcome,
        child: Text(l10n.eventsActionDismiss),
      ),
    );
  }
}

/// How the last action went (#501, #502, #506, #508, #510), or the last vote
/// (#507), over the event until dismissed or replaced. A live region, as every
/// [BgeInlineBanner] is. A delete's done has none: the screen leaves. Nor
/// does a vote's: its chip shows it.
class _ActionOutcomeBanner extends StatelessWidget {
  const _ActionOutcomeBanner({
    required this.outcome,
    required this.onDismiss,
    required this.bannerKey,
  });

  final EventActionOutcome outcome;

  /// Clears the outcome from the bloc that holds it.
  final VoidCallback onDismiss;

  /// The screen's key for this banner, on the [BgeInlineBanner] itself.
  final Key bannerKey;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    final action = outcome.action;
    final message = switch (outcome) {
      // Cancel and reopen share an action, as archive and unarchive do, so
      // the outcome says which it was (#502). So do the roster's two
      // writes (#510).
      EventActionOutcome(:final statusWrite?) => _statusWriteMessage(
        l10n,
        statusWrite,
      ),
      EventActionOutcome(:final attendeeWrite?) => _attendeeMessage(
        l10n,
        attendeeWrite,
      ),
      _ => _actionMessage(l10n),
    };
    if (message == null) return const SizedBox.shrink();

    return BgeInlineBanner(
      key: bannerKey,
      tone: switch (outcome.result) {
        EventActionResult.done => BgeBannerTone.success,
        // Gone is what deleting, removing a date and removing someone
        // asked for: a second press after an answer was lost finds it so.
        // Any other write's is what it named gone from under it.
        EventActionResult.gone =>
          action == EventAction.delete ||
                  action == EventAction.removeDate ||
                  outcome.attendeeWrite == EventAttendeeWrite.remove
              ? BgeBannerTone.success
              : BgeBannerTone.warning,
        EventActionResult.refused ||
        EventActionResult.changed ||
        EventActionResult.partlyDone => BgeBannerTone.warning,
        EventActionResult.failed => BgeBannerTone.error,
      },
      message: message,
      action: TextButton(
        onPressed: onDismiss,
        child: Text(l10n.eventsActionDismiss),
      ),
    );
  }

  /// The copy of an outcome that is not a status write, by its action, or
  /// null for an action whose outcome this banner never shows.
  String? _actionMessage(EventsLocalizations l10n) => switch (outcome.action) {
    EventAction.addDate => _dateMessage(l10n, done: l10n.eventsDateAdded),
    EventAction.editDate => _dateMessage(l10n, done: l10n.eventsDateSaved),
    EventAction.confirmDate => _dateMessage(
      l10n,
      done: l10n.eventsDateConfirmed,
    ),
    EventAction.declineDate => _dateMessage(
      l10n,
      done: l10n.eventsDateDeclined,
    ),
    EventAction.cancelDate => _dateMessage(
      l10n,
      done: l10n.eventsDateCancelled,
    ),
    EventAction.removeDate => _dateMessage(l10n, done: l10n.eventsDateRemoved),
    EventAction.voteAvailability => _voteMessage(l10n),
    EventAction.rsvp => _rsvpMessage(l10n),
    // An offer never travels through the actions bloc: the games pool's
    // bloc sends it and owns its outcome, which the page's footer shows
    // (#516). So this banner has no copy for it, and shows none.
    EventAction.offerGame => null,
    // Nor does a nomination or a vote (#517): the nominations' bloc owns
    // theirs.
    EventAction.nominateGame || EventAction.voteGame => null,
    // Nor does a take-back of someone else's game (#518): the games pool's
    // bloc sends it, as it does an offer.
    EventAction.manageOfferedGames => null,
    // Delete is the only other action whose outcome reaches here: a status
    // write's and a roster write's take the arms above. Edit and its rules
    // (#500) open a page of their own, whose bloc sends the edit and whose
    // banner and SnackBar say how it went, so none reaches here.
    _ => _deleteMessage(l10n, outcome),
  };

  /// A status write's copy (#502), saying which was done where it was.
  ///
  /// No failure says the status didn't change. A transient one's answer was
  /// lost, and the write may have landed, so it may be pressed again. Any
  /// other failure doesn't ask for that: a rejection, or one that sent
  /// nothing, would end the same way pressed again. It points at the status
  /// instead, which the screen reads again after it, since an answer this
  /// device could not read may follow a write that landed.
  String _statusWriteMessage(
    EventsLocalizations l10n,
    EventStatusWrite write,
  ) => switch (outcome.result) {
    EventActionResult.done => switch (write) {
      EventStatusWrite.cancel => l10n.eventsCancelled,
      EventStatusWrite.reopen => l10n.eventsReopened,
      EventStatusWrite.archive => l10n.eventsArchived,
      EventStatusWrite.unarchive => l10n.eventsUnarchived,
    },
    EventActionResult.gone => l10n.eventsStatusWriteGone,
    EventActionResult.refused => l10n.eventsStatusWriteRefused,
    EventActionResult.changed => l10n.eventsStatusWriteChanged,
    // A status write is one request, so it never ends partly done.
    EventActionResult.failed || EventActionResult.partlyDone =>
      outcome.error is EventRemoteTransientException
          ? l10n.eventsStatusWriteFailed
          : l10n.eventsStatusWriteFailedUnexpected,
  };

  /// A roster write's copy (#510). An end that names the person names them
  /// as the write did, or says "this person" where they have no name: "This
  /// person" where the sentence starts with them.
  ///
  /// No failure says the write didn't land: a transient one's answer was
  /// lost, and it may have. Nor that the roster below is up to date: the
  /// read after it can fail too, and one that sent nothing isn't read again
  /// ([EventActionOutcome.rereads]). Each asks for the roster to be checked.
  String _attendeeMessage(EventsLocalizations l10n, EventAttendeeWrite write) {
    final name = outcome.attendeeName ?? l10n.eventsAttendeeSomeone;
    final leading = outcome.attendeeName ?? l10n.eventsAttendeeSomeoneStart;
    return switch (outcome.result) {
      EventActionResult.done => switch (write) {
        EventAttendeeWrite.remove => l10n.eventsAttendeeRemoved(name),
        EventAttendeeWrite.answer => l10n.eventsAttendeeAnswerSaved(name),
      },
      // A 404: the person's row, or the event.
      EventActionResult.gone => switch (write) {
        EventAttendeeWrite.remove => l10n.eventsAttendeeRemoveGone(leading),
        EventAttendeeWrite.answer => l10n.eventsAttendeeAnswerGone(leading),
      },
      // A 403: a grant gone.
      EventActionResult.refused => switch (write) {
        EventAttendeeWrite.remove => l10n.eventsAttendeeRemoveRefused(name),
        EventAttendeeWrite.answer => l10n.eventsAttendeeAnswerRefused(name),
      },
      // A write the screen dropped, or a 400 for a roster that moved.
      EventActionResult.changed => l10n.eventsAttendeeRosterChanged,
      // Each is one request, so it never ends partly done.
      EventActionResult.failed || EventActionResult.partlyDone =>
        outcome.error is EventRemoteTransientException
            ? l10n.eventsAttendeeWriteFailed
            : l10n.eventsAttendeeWriteFailedUnexpected,
    };
  }

  /// A vote's copy (#507). A failure never says the answer wasn't saved:
  /// one whose answer was lost may have landed.
  String _voteMessage(EventsLocalizations l10n) => switch (outcome.result) {
    EventActionResult.changed => l10n.eventsPollVoteChanged,
    EventActionResult.gone => l10n.eventsDateGone,
    EventActionResult.refused => l10n.eventsPollVoteRefused,
    // Done and partly done never come here: done shows on the chip, and a
    // vote is one request.
    EventActionResult.failed ||
    EventActionResult.done ||
    EventActionResult.partlyDone => l10n.eventsPollVoteFailed,
  };

  /// The viewer's answer's copy (#508). No failure says the answer wasn't
  /// saved: a transient one's answer was lost, and the write may have
  /// landed, so it may be pressed again. Any other points at the answer,
  /// which the screen reads again after it, as a status write's does.
  String _rsvpMessage(EventsLocalizations l10n) => switch (outcome.result) {
    EventActionResult.done => l10n.eventsRsvpSaved,
    // The event or the viewer's row on it, and the read after says which.
    EventActionResult.gone => l10n.eventsRsvpGone,
    EventActionResult.refused => l10n.eventsRsvpRefused,
    EventActionResult.changed => l10n.eventsRsvpChanged,
    // An RSVP is one request, so it never ends partly done.
    EventActionResult.failed || EventActionResult.partlyDone =>
      outcome.error is EventRemoteTransientException
          ? l10n.eventsRsvpFailed
          : l10n.eventsRsvpFailedUnexpected,
  };

  /// A date write's copy (#506), saying [done] where it was.
  ///
  /// A failure never says the change didn't happen: a write whose answer
  /// was lost may have landed. An add that went out is read again before
  /// Add can be pressed twice, since a second add is a second date
  /// (backend#902), so it asks the user to look first. Any other failure
  /// that was transient may be pressed again. One that wasn't, or that sent
  /// nothing, would end the same way.
  String _dateMessage(EventsLocalizations l10n, {required String done}) =>
      switch (outcome.result) {
        EventActionResult.done => done,
        EventActionResult.gone => l10n.eventsDateGone,
        EventActionResult.refused => l10n.eventsDateRefused,
        EventActionResult.changed => l10n.eventsDateChanged,
        // A confirm whose declines didn't all land (#507), or a cancel whose
        // remove didn't (#446).
        EventActionResult.partlyDone =>
          outcome.action == EventAction.confirmDate
              ? l10n.eventsDateConfirmedNotAllDeclined
              : l10n.eventsDateCancelledRemoveUnconfirmed,
        EventActionResult.failed =>
          outcome.action == EventAction.addDate && outcome.error != null
              ? l10n.eventsDateAddFailed
              : outcome.error is EventRemoteTransientException
              ? l10n.eventsDateFailed
              : l10n.eventsDateFailedUnexpected,
      };
}

/// What is said of a request that ends once the user has left the screen,
/// after it has gone or while it was going (#464): a delete's end, in the
/// words the screen would have used. Any other request's end is a banner over
/// the event, which went with the screen, so nothing is said of it.
String? _lateMessage(EventsLocalizations l10n, EventActionsState state) {
  final outcome = state.outcome;
  if (outcome == null || outcome.action != EventAction.delete) return null;
  return _deleteMessage(l10n, outcome);
}

/// A delete's copy (#501), in one place: the banner's while the screen is up,
/// the snackbar's for a done, and the snackbar's for any end that lands once
/// the user has left the screen (#464).
String _deleteMessage(
  EventsLocalizations l10n,
  EventActionOutcome outcome,
) => switch (outcome.result) {
  EventActionResult.done => l10n.eventsDeleted,
  EventActionResult.gone => l10n.eventsDeleteGone,
  EventActionResult.refused => l10n.eventsDeleteRefused,
  // Only a date write (#506) ends changed or partlyDone.
  EventActionResult.changed => l10n.eventsDateChanged,
  EventActionResult.partlyDone => l10n.eventsDateCancelledRemoveUnconfirmed,
  // Only a transient failure is worth pressing again (#501). A session
  // that moved sent nothing, and a permanent failure (a 4xx) stays one: the
  // same press would end the same way.
  EventActionResult.failed =>
    outcome.error is EventRemoteTransientException
        ? l10n.eventsDeleteFailed
        : l10n.eventsDeleteFailedUnexpected,
};

/// Nothing cached to show and nothing that will answer: the overview's two
/// failed-read surfaces, for one event.
///
/// Where the bloc would read again ([EventDetailError.canRetry]), #102's
/// error-with-retry. The retry stays in place while it runs, disabled and
/// saying so, rather than giving way to a spinner: a press that left the
/// failure up would otherwise look like one that did nothing. Where it
/// wouldn't, with no server or once the cache has ended, the failure alone,
/// with no button that would do nothing.
class _ErrorPage extends StatelessWidget {
  const _ErrorPage({required this.refreshing, required this.canRetry});

  final bool refreshing;
  final bool canRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);

    return _MessagePage(
      child: canRetry
          ? BgeErrorState(
              key: EventDetailScreen.errorKey,
              retryKey: EventDetailScreen.errorRetryKey,
              icon: Icons.error_outline,
              title: l10n.eventsDetailError,
              body: l10n.eventsDetailErrorBody,
              retryLabel: l10n.eventsRefreshRetry,
              retryProgressLabel: l10n.eventsRefreshInProgress,
              retrying: refreshing,
              onRetry: () => _retry(context),
            )
          : BgeInlineBanner(
              key: EventDetailScreen.errorKey,
              tone: BgeBannerTone.error,
              message: l10n.eventsDetailError,
            ),
    );
  }
}

/// No event the user may read at this id; see [EventDetailScreen].
class _NotFoundPage extends StatelessWidget {
  const _NotFoundPage({this.onBack});

  final void Function(BuildContext context)? onBack;

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    final theme = Theme.of(context);
    final back = onBack;

    return _MessagePage(
      child: Column(
        key: EventDetailScreen.notFoundKey,
        mainAxisSize: MainAxisSize.min,
        children: [
          BgeHeading(
            l10n.eventsDetailNotFoundTitle,
            headingLevel: 2,
            style: theme.textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
          const BgeGap.sm(),
          Text(
            l10n.eventsDetailNotFoundBody,
            style: theme.textTheme.bodyMedium,
            textAlign: TextAlign.center,
          ),
          // The app bar's back button does the same. This one is here
          // because leaving is the likely intent on this surface.
          if (back != null) ...[
            const BgeGap.lg(),
            FilledButton.icon(
              key: EventDetailScreen.notFoundBackKey,
              onPressed: () => back(context),
              icon: const Icon(Icons.event_outlined),
              label: Text(l10n.eventsDetailNotFoundAction),
            ),
          ],
        ],
      ),
    );
  }
}

class _LoadingPage extends StatelessWidget {
  const _LoadingPage();

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);

    return _MessagePage(
      child: Center(
        child: BgeLoadingState(
          key: EventDetailScreen.loadingKey,
          label: l10n.eventsDetailLoading,
        ),
      ),
    );
  }
}

/// A short message centred on an otherwise empty page.
class _MessagePage extends StatelessWidget {
  const _MessagePage({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => BgePage(
    title: Text(EventsLocalizations.of(context).eventsTitle),
    width: BgePageWidth.pane,
    centerVertically: true,
    child: child,
  );
}

/// The only event the screen sends the detail bloc (#498): read the event
/// again.
void _retry(BuildContext context) =>
    context.read<EventDetailBloc>().add(const EventDetailRetryRequested());
