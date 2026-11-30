import 'dart:async';
import 'dart:collection';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_catalog/src/bloc/game_search_state.dart';
import 'package:game_catalog/src/expansions/expansion_checklist_cubit.dart';
import 'package:game_catalog/src/expansions/expansion_checklist_state.dart';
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
  /// Select mode. A game already picked is never this in Select mode: it
  /// unpicks, held or not.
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
/// again keeps the ticks and reads nothing again. A pick's checklist is made,
/// and its read asked for, the first time the checklist is asked for.
///
/// ## Reading the expansions
///
/// Opening the pop-up asks for every pick's expansions at once, up to
/// [maxPicks] reads, each of which the server passes on to a DataGateway. The
/// server allows 20 such reads a minute, and a DataGateway limits its own
/// requests. So the reads are few and spaced:
///
/// - **At most [maxReads] run at once,** in the order asked for. A checklist
///   waiting its turn shows as loading, and one whose pick leaves before its
///   turn is closed, never read, as is every one still waiting when the
///   imports start ([dropWaitingReads]). One whose turn comes after the
///   server has refused the DataGateways is refused without a request. A
///   retry on a checklist is the user's own, and doesn't wait.
/// - **A game picked again isn't read again.** When a pick leaves, what was
///   read for it is kept, as is a read still out, and its ticks go when the
///   game is next picked and its checklist asked for. A read that failed, or
///   that its DataGateway didn't answer, is dropped, so it is made afresh.
///
/// Every checklist, kept ones included, is closed when the imports start,
/// since the server then holds games it didn't, and when this cubit closes.
class ImportPicksCubit extends Cubit<ImportPicksState> {
  ImportPicksCubit({required this._newChecklist})
    : super(const ImportPicksState());

  /// How many games can be picked at once.
  static const int maxPicks = maxImportPicks;

  /// How many expansion reads run at once: see "Reading the expansions".
  static const int maxReads = 3;

  final ExpansionChecklistCubit Function(GameSearchSourceHit pick)
  _newChecklist;

  /// The checklists made, by the game they belong to: those of the picks,
  /// and those [_kept]. A checklist leaves this map as it is closed, so none
  /// is closed twice.
  final Map<ImportPickKey, ExpansionChecklistCubit> _checklists = {};

  /// The games whose pick has left, and whose checklist is kept for the next
  /// time they are picked.
  final Set<ImportPickKey> _kept = {};

  /// The checklists whose read waits for one of the [maxReads] running.
  final Queue<ExpansionChecklistCubit> _waiting = Queue();

  /// How many reads are running.
  int _reads = 0;

  /// Puts the results into Select mode.
  void startSelecting() {
    if (state.selecting) return;
    emit(ImportPicksState(selecting: true, picks: state.picks));
  }

  /// Leaves Select mode, dropping the picks.
  void stopSelecting() {
    _leaveChecklists();
    emit(const ImportPicksState());
  }

  /// Picks [hit], or unpicks it if it is picked.
  ///
  /// A picked game unpicks even where the server has come to hold it since,
  /// as through an import started elsewhere, so it isn't imported again
  /// from here (#595). Only a game not picked is refused for being held.
  ImportPickOutcome toggle(GameSearchSourceHit hit) {
    if (!state.selecting) return ImportPickOutcome.notPickable;
    final key = hit.pickKey;
    if (state.isPicked(hit)) {
      _leaveChecklist(key);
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
    if (hit.hit.isOnServer) return ImportPickOutcome.notPickable;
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
    _leaveChecklists();
    emit(const ImportPicksState(selecting: true));
  }

  /// The checklist of the expansions of [pick], made the first time it is
  /// asked for, with its read asked for then, and the same one until [pick]
  /// is unpicked. Where an earlier pick of the game left one to keep, it is
  /// that one, with nothing ticked: see "Reading the expansions".
  ///
  /// Throws a [StateError] for a game that isn't picked: nothing would close
  /// its checklist.
  ExpansionChecklistCubit checklistFor(GameSearchSourceHit pick) {
    final key = pick.pickKey;
    if (!state.isPicked(pick)) {
      throw StateError('Game ${key.externalId} is not picked.');
    }
    if (_kept.remove(key)) {
      // A read still out when its pick left may have failed since.
      if (_worthKeeping(_checklists[key])) {
        _checklists[key]!.untickAll();
      } else {
        _closeChecklist(key);
      }
    }
    final held = _checklists[key];
    if (held != null) return held;
    final checklist = _newChecklist(pick);
    _checklists[key] = checklist;
    _waiting.add(checklist);
    _readNext();
    return checklist;
  }

  /// Sends the reads waiting, while fewer than [maxReads] run.
  void _readNext() {
    while (_reads < maxReads && _waiting.isNotEmpty) {
      final checklist = _waiting.removeFirst();
      _reads++;
      unawaited(
        checklist.load().whenComplete(() {
          _reads--;
          _readNext();
        }),
      );
    }
  }

  /// Drops the reads waiting their turn: the imports are starting, and
  /// nothing reads their answers. Their checklists are closed, never read. A
  /// read already out is left to end.
  void dropWaitingReads() {
    final waiting = {..._waiting};
    for (final MapEntry(:key, :value) in _checklists.entries.toList()) {
      if (waiting.contains(value)) _closeChecklist(key);
    }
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
  /// The server comes to hold games it didn't, so nothing read is kept.
  void importsStarted() {
    _closeChecklists();
    stopSelecting();
  }

  @override
  Future<void> close() {
    _closeChecklists();
    return super.close();
  }

  /// Whether a checklist whose pick leaves is kept: read, with every
  /// DataGateway's answer, or its read out.
  bool _worthKeeping(ExpansionChecklistCubit? checklist) =>
      switch (checklist?.state) {
        ExpansionChecklistReady(:final results) =>
          results.failedDataGateways.isEmpty &&
              results.rateLimitedDataGateways.isEmpty &&
              results.unavailableDataGateways.isEmpty,
        ExpansionChecklistLoading() => !_waiting.contains(checklist),
        _ => false,
      };

  /// The pick of [key] leaves: its checklist is kept or closed.
  void _leaveChecklist(ImportPickKey key) {
    if (!_worthKeeping(_checklists[key])) return _closeChecklist(key);
    _kept.add(key);
  }

  void _leaveChecklists() => _checklists.keys.toList().forEach(_leaveChecklist);

  void _closeChecklist(ImportPickKey key) {
    _kept.remove(key);
    final checklist = _checklists.remove(key);
    if (checklist == null) return;
    _waiting.remove(checklist);
    unawaited(checklist.close());
  }

  void _closeChecklists() => _checklists.keys.toList().forEach(_closeChecklist);
}
