import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:models/domain.dart';

/// The name of [condition] wherever the collection shows one (#1134).
///
/// One switch for all of them, so a condition added to the enum is named in
/// one place and every surface calls it the same.
String conditionLabel(
  GameCollectionLocalizations l10n,
  GameCondition condition,
) => switch (condition) {
  GameCondition.brandNew => l10n.collectionConditionBrandNew,
  GameCondition.likeNew => l10n.collectionConditionLikeNew,
  GameCondition.veryGood => l10n.collectionConditionVeryGood,
  GameCondition.good => l10n.collectionConditionGood,
  GameCondition.acceptable => l10n.collectionConditionAcceptable,
  GameCondition.poor => l10n.collectionConditionPoor,
};
