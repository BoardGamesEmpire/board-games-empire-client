# invites

The pieces every list of invites shares (#511): the paging that fills a list
from the server and settles an action on one of its rows, the words for a
row's expiry, the filter menu, the busy spinner, and where focus goes as an
action's outcome lands.

They began in `household`, shared by the household's own invite list, the
invite inbox and the sent invites (#455, #487, #741), and moved here so event
invites can use them too. It is one of the three feature packages another
feature may depend on, with `game_filters` and `user_search`: features
otherwise don't depend on each other, and `app_shell` depends on features,
never the reverse.

## Shape

- `InvitePages<T>` — one paged list of invites of type `T`, read through the
  `fetch` the bloc gives it, with `idOf` to tell rows apart. It keeps the
  rows rather than leaving them to a bloc's state, so an action that ends
  after a reload still has a row to settle. The latest read wins, More asks
  for the page holding the first row not shown, and `settle` says when an
  action's answer means the list must be read again. `actionMark` is the
  `InviteActionMark` an action takes as it starts, for `settle`.
- `inviteExpiryLine` and `inviteSettledLabel` — the line under a row that
  says when an outstanding invite expires or an expired one did, and the
  status a settled invite shows in its place.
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

This package draws and pages invites; it doesn't read them or act on them
itself. Each bloc passes `InvitePages` its own `fetch` over its own remote,
and each screen builds its own rows from these pieces. The package imports
no other feature and touches neither routing nor DI.

## i18n

All copy comes from `InvitesLocalizations` (gitignored, regenerated —
`melos run generate`). `app_shell` registers its delegate, and a widget test
of a screen that draws these pieces adds it to its own delegates.
