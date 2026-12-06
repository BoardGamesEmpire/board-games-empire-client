# invites

The invite inbox, where the user answers the invites sent to them, to a
household or to an event (#455, #511), and the sent invites, where they take
back the ones they sent (#487, #511). And the pieces every list of invites
shares: the paging that fills a list from the server and settles an action
on one of its rows, the words for a row's expiry, the filter menu, the busy
spinner, and where focus goes as an action's outcome lands.

They began in `household`, shared by the household's own invite list, the
invite inbox and the sent invites (#455, #487, #741), and moved here so event
invites can use them too. It is one of the three feature packages another
feature may depend on, with `game_filters` and `user_search`: features
otherwise don't depend on each other, and `app_shell` depends on features,
never the reverse.

## The inbox

- `InviteInboxScreen` — the pending invites sent to the user, of every kind,
  read through the per-server `PartyInviteRemoteDataSource` the shell
  passes in. Each row names its household or its event, its role in that
  kind's words (`inviteRoleLabel`, such as "Household member" or "Event
  participant"), who sent it and when it expires.
  - **Accept** joins the household or attends the event. The shell's
    `onAccepted` brings what was joined onto the device, and the outcome
    offers Open household or Open event through `onOpenHousehold` and
    `onOpenEvent`.
  - **Decline** asks first.
  - An invite of a kind this app doesn't know shows as one it can't open,
    and offers only Decline (`inviteAnswersFor`).
- `InviteInboxBloc` — the rows, through `InvitePages<PartyInvite>`, and the
  answers. An answer refused because the invite is gone, settled or expired
  keeps its row and reads the inbox again, so an invite whose event was
  deleted meanwhile leaves once the server stops listing it, and no empty
  event opens.
- `inviteAnswerMessage` — the words for a refused or failed answer, by its
  status and the invite's kind.

## The sent invites

- `SentInvitesScreen` — the invites the user sent, households' and events'
  in one flat list (#511), by status through a `SentInviteFilter`. Each row
  names its household or its event (`inviteContextName`, with "A household",
  "An event" or "An invite this app can't open" when the row names none),
  who it is for, its role in that kind's words, and its expiry or how it
  ended. A household invite awaiting approval shows `InviteAwaitingBadge`.
  The shell may open it on another filter, as a link from a declined-invite
  notification does.
  - **Withdraw** takes back an outstanding invite of any kind, without
    asking (`canWithdrawSentInvite`). One of a kind this app doesn't know
    can still be withdrawn: the withdraw needs only the invite.
- `SentInvitesBloc` — the rows, through `InvitePages<PartyInvite>`, and the
  withdraw, which tells the remote the row's own context. A withdraw refused
  because the invite is gone, settled or expired reads the list again.
- `inviteWithdrawMessage` — the words for a refused or failed withdraw.

## Shared pieces

- `InvitePages<T>` — one paged list of invites of type `T`, read through the
  `fetch` the bloc gives it, with `idOf` to tell rows apart. It keeps the
  rows rather than leaving them to a bloc's state, so an action that ends
  after a reload still has a row to settle. The latest read wins, More asks
  for the page holding the first row not shown, and `settle` says when an
  action's answer means the list must be read again. `actionMark` is the
  `InviteActionMark` an action takes as it starts, for `settle`.
- `inviteExpiryLine` and `inviteSettledLabel` — the line under a row that
  says when an outstanding invite expires or an expired one did, and the
  status a settled invite shows in its place. They take the invite's status
  and expiry, so a `HouseholdInvite` row and a `PartyInvite` row word them
  alike.
- `InviteFilterMenu<T>` — a "Show: …" button as wide as the pane, opening a
  menu of the list's filters. Its label wraps rather than cutting the chosen
  filter short at 320dp and 2.0 text.
- `InviteOutcomeFocus` — a mixin for a list screen's `State`. Focus on a
  row's action that the answer takes away goes to the outcome banner's
  Dismiss, and focus on that Dismiss as it is pressed goes to the page's
  heading, so a second Enter never presses another invite's action.
- `InviteBusyIndicator` — a row's spinner while its action runs, announced
  in words.

## Boundaries

The inbox and the sent invites read and act on invites through the remote
the shell passes in. Every other list pages invites with these pieces: each
bloc passes `InvitePages` its own `fetch` over its own remote, and each
screen builds its own rows from them. The package imports no other feature
and touches neither routing nor DI.

## i18n

All copy comes from `InvitesLocalizations` (gitignored, regenerated —
`melos run generate`). `app_shell` registers its delegate, and a widget test
of a screen that draws these pieces adds it to its own delegates.
