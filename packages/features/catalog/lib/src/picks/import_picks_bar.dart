import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_catalog/l10n/game_catalog_localizations.dart';
import 'package:game_catalog/src/picks/import_picks_cubit.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// The bar the search screen pins under its results while they are in
/// Select mode (#595): how many games are picked, out of the most that can
/// be imported at once, then Import, Clear and Cancel.
///
/// It reads the [ImportPicksCubit] above it. The screen builds it in the
/// page's footer, which is always built and on screen, so the count and
/// Import stay in reach however long the list, and the list keeps its
/// scroll position as the bar comes and goes.
///
/// - **Import** counts the picks, and calls [onImport]. With none picked it
///   stays where it is and does nothing: inert, not disabled. A screen
///   reader's tap on Clear, or on a row, moves no input focus, so the picks
///   can empty while Import has it, and a disabled button would drop it
///   (STYLE_GUIDE §5). Opening what imports them is no write, so it waits
///   for no connection.
/// - **Clear** unpicks every game and stays in Select mode. With nothing
///   picked it is inert too: its own press empties the picks, so a keyboard
///   user who pressed it keeps their place.
/// - **Cancel** calls [onCancel], which leaves Select mode, dropping the
///   picks. The screen gives focus to its Select toggle first, as the bar
///   goes.
/// - **Once the most are picked,** a note over the rest says so, as a live
///   region heard once as it appears. The rows draw nothing to say it, as
///   each still takes its tap and is never drawn disabled; each unpicked one
///   carries the same words as its hint.
class ImportPicksBar extends StatelessWidget {
  const ImportPicksBar({
    required this.onImport,
    required this.onCancel,
    super.key,
  });

  /// Key on the count of the picks.
  static const Key countKey = Key('import_picks_bar.count');

  /// Key on Import.
  static const Key importKey = Key('import_picks_bar.import');

  /// Key on Clear.
  static const Key clearKey = Key('import_picks_bar.clear');

  /// Key on Cancel.
  static const Key cancelKey = Key('import_picks_bar.cancel');

  /// Key on the note saying no more games can be picked.
  static const Key limitNoteKey = Key('import_picks_bar.limit_note');

  /// Imports the picks. Called only while there is one.
  final VoidCallback onImport;

  /// Leaves Select mode, dropping the picks.
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = GameCatalogLocalizations.of(context);
    final tokens = BgeTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final cubit = context.read<ImportPicksCubit>();
    final state = context.watch<ImportPicksCubit>().state;
    final count = state.picks.length;
    final none = count == 0;
    final importLabel = l10n.catalogPicksImport(count);
    final clearLabel = l10n.catalogPicksClear;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spaceXs,
      children: [
        // Added only at the limit, so it is heard as it appears, and leaves
        // no gap otherwise. Over the controls, which the footer it is in can
        // be too short for at a large text size: a live region out of view
        // isn't heard on Android. The bar stands at the foot of the window,
        // so the controls don't move as the note arrives.
        if (state.atLimit)
          Semantics(
            liveRegion: true,
            child: Text(
              l10n.catalogPicksLimit(ImportPicksCubit.maxPicks),
              key: limitNoteKey,
              style: textTheme.bodyMedium,
            ),
          ),
        Wrap(
          spacing: tokens.spaceSm,
          runSpacing: tokens.spaceXs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              l10n.catalogPicksCount(count, ImportPicksCubit.maxPicks),
              key: countKey,
              style: textTheme.labelLarge,
            ),
            BgeInertButton(
              inert: none,
              label: importLabel,
              onPressed: onImport,
              builder: (context, focusNode, onPressed) => FilledButton(
                key: importKey,
                focusNode: focusNode,
                style: none ? _inertStyle(context, filled: true) : null,
                onPressed: onPressed,
                child: Text(importLabel),
              ),
            ),
            BgeInertButton(
              inert: none,
              label: clearLabel,
              onPressed: cubit.clear,
              builder: (context, focusNode, onPressed) => TextButton(
                key: clearKey,
                focusNode: focusNode,
                style: none ? _inertStyle(context, filled: false) : null,
                onPressed: onPressed,
                child: Text(clearLabel),
              ),
            ),
            TextButton(
              key: cancelKey,
              onPressed: onCancel,
              child: Text(l10n.catalogPicksCancel),
            ),
          ],
        ),
      ],
    );
  }

  /// Drawn as a disabled button is, and with no answer to a press or a
  /// hover, as the other inert buttons are. The focus overlay stays, since
  /// it is how a keyboard user sees where they are.
  static ButtonStyle _inertStyle(
    BuildContext context, {
    required bool filled,
  }) {
    final theme = Theme.of(context);
    final color = theme.disabledColor;
    return ButtonStyle(
      // A disabled filled button's, as Material has it.
      backgroundColor: filled
          ? WidgetStatePropertyAll(
              theme.colorScheme.onSurface.withValues(alpha: 0.12),
            )
          : null,
      foregroundColor: WidgetStatePropertyAll(color),
      overlayColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused)
            ? null
            : color.withValues(alpha: 0),
      ),
      mouseCursor: const WidgetStatePropertyAll(SystemMouseCursors.basic),
      splashFactory: NoSplash.splashFactory,
      enableFeedback: false,
    );
  }
}
