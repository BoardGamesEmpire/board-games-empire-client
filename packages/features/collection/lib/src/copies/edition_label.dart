import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:models/domain.dart';

/// The name of a copy's edition and its year, as far as [release] says, else
/// null (#1134). A blank name is none.
///
/// A copy's row and its own page name it alike.
String? editionLabel(GameCollectionLocalizations l10n, CopyRelease? release) {
  final name = switch (release?.editionName?.trim()) {
    final name? when name.isNotEmpty => name,
    _ => null,
  };
  return switch ((name, release?.releaseYear)) {
    (final name?, final year?) => l10n.collectionCopyEditionWithYear(
      name,
      '$year',
    ),
    (final name?, null) => name,
    (null, final year?) => l10n.collectionCopyEditionYearOnly('$year'),
    (null, null) => null,
  };
}
