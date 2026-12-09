# language_picker

Search the server's languages and pick one of their tags (#457, #123): the
cubit that asks the server which languages match what is being typed, and the
dialog that shows the answer.

It is shared by the two places that pick a language this way: `data_gateway`'s
language review (#457), which links a DataGateway's name for a language to one
of the server's, and `household`'s edit form (#123), which sets the
household's language. It is one of the four feature packages another feature
may depend on, with `game_filters`, `invites` and `user_search`: features
otherwise don't depend on each other, and `app_shell` depends on features,
never the reverse.

## Shape

- `showLanguageTagPicker(context, remote:, title:)` — opens the dialog and
  answers the `LanguageTagRef` the user chose, or null when it was dismissed.
  The caller words `title` for what the choice is for. The cubit is made
  inside the dialog's route, so it closes with it.
- `LanguageTagPickerDialog` — the dialog itself: a search field, a row for
  each tag, Show more, and Cancel. Its title, field, rows and footer carry
  keys the callers' tests find them by.
- `LanguageTagSearchCubit` and `LanguageTagSearchState` — the first page for
  no name as it is made, then a search once typing pauses for 300 ms, and a
  page at a time by the server's own paging. A failed first page or next page
  keeps what was read and can be tried again. A read still out when the
  dialog closes is dropped.

## Boundaries

This package reads and shows languages. What a pick means stays with the
caller: the DataGateway links the tag, and the household form sets it.

- The **title** is the caller's, since only it knows what the language is for.
- The cubit reads from a `LanguageRemoteDataSource`, which
  `registerServerNetwork` and `registerServerNetworkWeb` register per server.
  The caller passes it in. This package never resolves one itself and touches
  neither routing nor DI.

## i18n

All copy comes from `LanguagePickerLocalizations` (gitignored, regenerated —
`melos run generate`). `app_shell` registers its delegate, and a widget test
of a screen that opens the picker adds it to its own delegates.
