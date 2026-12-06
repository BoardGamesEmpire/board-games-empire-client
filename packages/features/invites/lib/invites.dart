/// Invites (#511): the invite inbox, where the user answers the invites sent
/// to them, to a household or to an event; and the paging and row helpers
/// every invite list shares, the household's own list and the sent invites
/// among them.
///
/// One of the three feature packages another feature may depend on, with
/// `game_filters` and `user_search`. It never imports another feature, and
/// touches neither routing nor DI: opening what an accept joined is a
/// callback the shell passes in. It exports its localizations because the
/// rows other packages draw word their expiry with them, and `app_shell`
/// registers the delegate.
library;

export 'l10n/invites_localizations.dart';

export 'src/bloc/invite_inbox_bloc.dart';
export 'src/bloc/invite_inbox_event.dart';
export 'src/bloc/invite_inbox_state.dart';
export 'src/bloc/invite_pages.dart';
export 'src/invite_answer.dart';
export 'src/invite_answer_message.dart';
export 'src/invite_role_label.dart';
export 'src/invites/invite_expiry_line.dart';
export 'src/screens/invite_inbox_screen.dart';
export 'src/widgets/invite_busy_indicator.dart';
export 'src/widgets/invite_filter_menu.dart';
export 'src/widgets/invite_outcome_focus.dart';
