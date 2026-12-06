/// Invites (#511): the paging and row helpers every invite list shares, the
/// household's own list, the invite inbox and the sent invites among them.
///
/// One of the three feature packages another feature may depend on, with
/// `game_filters` and `user_search`. It never imports another feature, and
/// touches neither routing nor DI. It exports its localizations because the
/// rows other packages draw word their expiry with them, and `app_shell`
/// registers the delegate.
library;

export 'l10n/invites_localizations.dart';

export 'src/bloc/invite_pages.dart';
export 'src/invites/invite_expiry_line.dart';
export 'src/widgets/invite_busy_indicator.dart';
export 'src/widgets/invite_filter_menu.dart';
export 'src/widgets/invite_outcome_focus.dart';
