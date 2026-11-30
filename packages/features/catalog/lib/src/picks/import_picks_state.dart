import 'package:equatable/equatable.dart';
import 'package:game_catalog/src/bloc/game_search_state.dart';

/// Which game a pick is: its DataGateway, and its id in that DataGateway.
///
/// Picks are identified by this, not by the [GameSearchSourceHit] object, so
/// a later search that finds the same game as a new instance still finds its
/// pick (#595).
typedef ImportPickKey = ({String gatewayId, String externalId});

extension ImportPickKeyOf on GameSearchSourceHit {
  /// The pick this result stands for.
  ImportPickKey get pickKey =>
      (gatewayId: source.id, externalId: hit.externalId);
}

/// How many games can be picked at once: ten starts, plus retries, stay under
/// the server's 20 requests a route a minute (#595). So do the ten reads of
/// their expansions, as no game's are read twice: see `ImportPicksCubit`.
const int maxImportPicks = 10;

/// The Select mode of the search screen and what it has picked (#595).
final class ImportPicksState extends Equatable {
  const ImportPicksState({
    this.selecting = false,
    this.picks = const [],
    this.folded = const {},
  });

  /// Whether the search results are in Select mode.
  final bool selecting;

  /// The picked results, in the order they were picked.
  final List<GameSearchSourceHit> picks;

  /// The pop-up's sections the user folded.
  final Set<ImportPickKey> folded;

  /// Whether [hit], or an instance of the same game, is picked.
  bool isPicked(GameSearchSourceHit hit) {
    final key = hit.pickKey;
    return picks.any((pick) => pick.pickKey == key);
  }

  /// Whether no more games can be picked.
  bool get atLimit => picks.length >= maxImportPicks;

  @override
  List<Object?> get props => [selecting, picks, folded];
}
