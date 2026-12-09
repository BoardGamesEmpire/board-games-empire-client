/// Language picker (#457, #123): the cubit that searches the server's
/// languages by name, and the dialog that picks one of their tags.
///
/// Shared by the DataGateway's language review and the household edit form,
/// and one of the four feature packages another feature may depend on, with
/// `game_filters`, `invites` and `user_search`. The caller words the dialog's
/// title and does what a pick means: this package never touches a form,
/// routing or DI. It exports its localizations because `app_shell` registers
/// the delegate, and a widget test of a screen that opens the picker adds it
/// to its own.
library;

export 'l10n/language_picker_localizations.dart';

export 'src/language_tag_picker_dialog.dart';
export 'src/language_tag_search_cubit.dart';
