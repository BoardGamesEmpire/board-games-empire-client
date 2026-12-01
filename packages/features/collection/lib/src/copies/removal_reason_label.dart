import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:models/domain.dart';

/// The words for why a copy left the collection, wherever it says so (#1134).
///
/// One switch for all of them, as `conditionLabel` is.
String removalReasonLabel(
  GameCollectionLocalizations l10n,
  GameRemovalReason reason,
) => switch (reason) {
  GameRemovalReason.sold => l10n.removalReasonSold,
  GameRemovalReason.traded => l10n.removalReasonTraded,
  GameRemovalReason.gifted => l10n.removalReasonGifted,
  GameRemovalReason.lost => l10n.removalReasonLost,
  GameRemovalReason.stolen => l10n.removalReasonStolen,
  GameRemovalReason.destroyed => l10n.removalReasonDestroyed,
  GameRemovalReason.other => l10n.removalReasonOther,
};
