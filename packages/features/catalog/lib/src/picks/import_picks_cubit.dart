import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_catalog/src/bloc/game_search_state.dart';
import 'package:game_catalog/src/expansions/expansion_checklist_cubit.dart';
import 'package:game_catalog/src/picks/import_picks_state.dart';

/// What [ImportPicksCubit.toggle] did with a result.
enum ImportPickOutcome {
  /// The game is now picked.
  picked,

  /// The game was picked and no longer is.
  unpicked,

  /// The game wasn't picked: [ImportPicksCubit.maxPicks] already are.
  atLimit,

  /// The game can't be picked: the server holds it, or the screen isn't in
  /// Select mode.
  notPickable,
}

/// The search screen's Select mode: the results picked for import, kept
/// across searches, with each pick's expansions and the pop-up sections the
/// user folded (#595).
///
/// The screen provides it, so it lives as long as the screen. It doesn't know
/// queries: a pick stays until it is unpicked, cleared, or the imports start,
/// whichever search found it, and a later search that finds the game again
/// shows it picked, because picks are identified by [ImportPickKey].
///
/// The expansion checklists live here, one per pick, rather than in the
/// import pop-up, so that closing the pop-up before importing and opening it
/// again keeps the ticks and reads nothing again. A pick's checklist is made
/// and loaded the first time it is asked for, and closed when its pick leaves
/// or this cubit closes.
class ImportPicksCubit extends Cubit<ImportPicksState> {
  ImportPicksCubit({required this._newChecklist})
    : super(const ImportPicksState());

  /// How many games can be picked at once.
  static const int maxPicks = maxImportPicks;

  final ExpansionChecklistCubit Function(GameSearchSourceHit pick)
  _newChecklist;

  /// The checklists made, by the pick they belong to. A checklist leaves
  /// this map as it is closed, so none is closed twice.
  final Map<ImportPickKey, ExpansionChecklistCubit> _checklists = {};

  /// Puts the results into Select mode.
  void startSelecting() {
    if (state.selecting) return;
    emit(ImportPicksState(selecting: true, picks: state.picks));
  }

  /// Leaves Select mode, dropping the picks.
  void stopSelecting() {
    _closeChecklists();
    emit(const ImportPicksState());
  }

  /// Picks [hit], or unpicks it if it is picked.
  ImportPickOutcome toggle(GameSearchSourceHit hit) {
    if (!state.selecting || hit.hit.isOnServer) {
      return ImportPickOutcome.notPickable;
    }
    final key = hit.pickKey;
    if (state.isPicked(hit)) {
      _closeChecklist(key);
      emit(
        ImportPicksState(
          selecting: true,
          picks: [
            for (final pick in state.picks)
              if (pick.pickKey != key) pick,
          ],
          folded: {...state.folded}..remove(key),
        ),
      );
      return ImportPickOutcome.unpicked;
    }
    if (state.atLimit) return ImportPickOutcome.atLimit;
    emit(
      ImportPicksState(
        selecting: true,
        picks: [...state.picks, hit],
        folded: state.folded,
      ),
    );
    return ImportPickOutcome.picked;
  }

  /// Drops the picks, staying in Select mode.
  void clear() {
    _closeChecklists();
    emit(const ImportPicksState(selecting: true));
  }

  /// The checklist of the expansions of [pick], made and loaded the first
  /// time it is asked for, and the same one until [pick] is unpicked.
  ///
  /// Throws a [StateError] for a game that isn't picked: nothing would close
  /// its checklist.
  ExpansionChecklistCubit checklistFor(GameSearchSourceHit pick) {
    final key = pick.pickKey;
    final held = _checklists[key];
    if (held != null) return held;
    if (!state.isPicked(pick)) {
      throw StateError('Game ${key.externalId} is not picked.');
    }
    final checklist = _newChecklist(pick);
    _checklists[key] = checklist;
    unawaited(checklist.load());
    return checklist;
  }

  /// Folds or unfolds the pop-up's section of a picked game.
  void setFolded(ImportPickKey key, {required bool folded}) {
    if (!state.picks.any((pick) => pick.pickKey == key)) return;
    if (state.folded.contains(key) == folded) return;
    emit(
      ImportPicksState(
        selecting: true,
        picks: state.picks,
        folded: folded
            ? {...state.folded, key}
            : ({...state.folded}..remove(key)),
      ),
    );
  }

  /// The imports started: drops the picks and folds, and leaves Select mode.
  void importsStarted() => stopSelecting();

  @override
  Future<void> close() {
    _closeChecklists();
    return super.close();
  }

  void _closeChecklist(ImportPickKey key) {
    final checklist = _checklists.remove(key);
    if (checklist != null) unawaited(checklist.close());
  }

  void _closeChecklists() {
    for (final checklist in _checklists.values) {
      unawaited(checklist.close());
    }
    _checklists.clear();
  }
}
