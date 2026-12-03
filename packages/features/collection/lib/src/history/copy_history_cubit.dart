import 'package:equatable/equatable.dart';
import 'package:flutter/foundation.dart' show ValueSetter;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_collection/src/copies/copy_state.dart';
import 'package:game_collection/src/history/copy_corrections.dart';
import 'package:game_collection/src/history/history_log.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

/// Where the read of a copy's earlier versions stands.
enum CopyVersionsRead {
  /// None asked for yet.
  unread,

  /// A read is under way. What an earlier one read is kept meanwhile.
  reading,

  /// [CopyHistoryState.versions] is what the server last said.
  read,

  /// The last read failed. What an earlier one read is kept.
  failed,
}

/// The corrections a copy's page makes (#1134).
enum CopyCorrection { takeBack, undoTakeBack, restore }

/// Where the page's own read of a copy it has no other word of stands.
enum CopyLookUp {
  /// Not asked for, or asked again: the last read failed
  /// ([CopyHistoryState.lookUpFailed]), or the store has held the copy since.
  unasked,

  /// Under way.
  looking,

  /// Answered: [CopyHistoryState.server] holds the copy where the server had
  /// it.
  done,
}

/// How a correction ended: landed, or [failure].
final class CopyHistoryOutcome extends Equatable {
  const CopyHistoryOutcome(
    this.correction, {
    required this.number,
    this.failure,
    this.refused,
  });

  final CopyCorrection correction;

  /// Null where it landed.
  final CopyCorrectionFailure? failure;

  /// Where [failure] is a restore's version holding a value a copy can no
  /// longer hold, which value ([CopyCorrectionFailure.refusedValueOf]).
  final CopyEditFailure? refused;

  /// Counts the outcomes, so one like the last is still news to a listener.
  final int number;

  @override
  List<Object?> get props => [correction, failure, refused, number];
}

/// A copy's history, as its page shows it (#1134).
final class CopyHistoryState extends Equatable {
  const CopyHistoryState({
    this.server,
    this.versionsRead = CopyVersionsRead.unread,
    this.versions,
    this.versionsFailed = false,
    this.running,
    this.restoring,
    this.outcome,
    this.lookUp = CopyLookUp.unasked,
    this.lookUpFailed = false,
    this.lookedUpCopy,
    this.lookedUpEntry,
  });

  /// The copy as the server last said, through the read that opened the page
  /// or a correction's answer, or null where neither has. What the page shows
  /// where this device doesn't hold the copy: one removed or taken back.
  final CollectionCopy? server;

  final CopyVersionsRead versionsRead;

  /// Its earlier versions, newest first, or null until a read has answered.
  final List<CopyRevision>? versions;

  /// Whether the last read that ended failed, until one lands: it stays while
  /// a read again is under way, so what says so, and its retry, stay put.
  final bool versionsFailed;

  /// The correction under way, or null. Another is ignored meanwhile.
  final CopyCorrection? running;

  /// The version a restore under way writes back, or null.
  final String? restoring;

  /// How the last correction ended, until it is dismissed.
  final CopyHistoryOutcome? outcome;

  /// The page's own read of the copy, where it had no other word of it.
  final CopyLookUp lookUp;

  /// Whether that read last failed, until one is answered: it stays while it
  /// is asked again, so what says so, and its retry, stay put.
  final bool lookUpFailed;

  /// The copy that read found, where it became [server]: what became of it is
  /// news while it is the one shown, and a correction's answer, which takes
  /// its place, is said by its outcome instead.
  final CollectionCopy? lookedUpCopy;

  /// The entry as that read had it, where it was asked for, for what the page
  /// says of the game.
  final GameCollectionWithSummary? lookedUpEntry;

  CopyHistoryState _with({
    CollectionCopy? server,
    CopyVersionsRead? versionsRead,
    List<CopyRevision>? versions,
    bool? versionsFailed,
    CopyLookUp? lookUp,
    bool? lookUpFailed,
    CollectionCopy? lookedUpCopy,
    GameCollectionWithSummary? lookedUpEntry,
  }) => CopyHistoryState(
    server: server ?? this.server,
    versionsRead: versionsRead ?? this.versionsRead,
    versions: versions ?? this.versions,
    versionsFailed: versionsFailed ?? this.versionsFailed,
    running: running,
    restoring: restoring,
    outcome: outcome,
    lookUp: lookUp ?? this.lookUp,
    lookUpFailed: lookUpFailed ?? this.lookUpFailed,
    lookedUpCopy: lookedUpCopy ?? this.lookedUpCopy,
    lookedUpEntry: lookedUpEntry ?? this.lookedUpEntry,
  );

  @override
  List<Object?> get props => [
    server,
    versionsRead,
    versions,
    versionsFailed,
    running,
    restoring,
    outcome,
    lookUp,
    lookUpFailed,
    lookedUpCopy,
    lookedUpEntry,
  ];
}

/// Drives a copy's history on its page (#1134): its earlier versions, and
/// taking it back, undoing that and restoring a version, through
/// [CopyCorrections].
///
/// ## Earlier versions
///
/// Read when asked ([loadVersions]): the page asks once it has a copy the
/// server has, and they are never paged (backend#1591). A read that fails
/// keeps what was read before. A restore reads them again once it lands, as it
/// keeps a version of its own, and so does a version that is gone
/// (`COLLECTION_REVISION_NOT_FOUND`).
///
/// ## A correction
///
/// One at a time: a press while one is under way is dropped, so two presses
/// send one request. Its answer is [CopyHistoryState.server] as soon as it
/// arrives, before the entry is read again, so a page whose copy leaves this
/// device's store with it, taken back or removed by a restore, stays on it.
/// Its end is [CopyHistoryState.outcome]. A take-back or an undo already
/// done is answered as the copy stands, and reads as done.
///
/// A 403 is said, never sent again. Nothing here retries.
///
/// ## Once the page has gone
///
/// A late answer changes nothing: nothing is emitted once the cubit is closed.
/// The entry is still read again and merged by [CopyCorrections], since that
/// is the server's state, not the page's.
class CopyHistoryCubit extends Cubit<CopyHistoryState> {
  CopyHistoryCubit({
    required this._corrections,
    CollectionCopy? seed,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.collection.history'),
       super(CopyHistoryState(server: seed));

  final CopyCorrections _corrections;
  final BgeLogger _logger;

  int _outcomes = 0;

  /// A read asked for while another ran, which starts once that one ends: a
  /// restore's or an edit's, which must not be lost to an older read.
  ({String entryId, String copyId})? _readNext;

  /// Reads the earlier versions of the copy [copyId]. Asked while a read is
  /// under way, it runs once that one has ended, rather than being dropped:
  /// the one under way may have been answered before the change that asked.
  Future<void> loadVersions(String entryId, String copyId) async {
    if (isClosed) return;
    if (state.versionsRead == CopyVersionsRead.reading) {
      _readNext = (entryId: entryId, copyId: copyId);
      return;
    }
    await _readVersions(entryId, copyId);
    final next = _readNext;
    _readNext = null;
    if (next != null) await loadVersions(next.entryId, next.copyId);
  }

  Future<void> _readVersions(String entryId, String copyId) async {
    emit(state._with(versionsRead: CopyVersionsRead.reading));
    final List<CopyRevision> versions;
    try {
      versions = await _corrections.versionsOf(entryId, copyId);
    } on Object catch (error, stackTrace) {
      _logger.warnByType(
        "Reading a copy's earlier versions failed",
        error,
        stackTrace,
      );
      if (!isClosed) {
        emit(
          state._with(
            versionsRead: CopyVersionsRead.failed,
            versionsFailed: true,
          ),
        );
      }
      return;
    }
    if (isClosed) return;
    emit(
      state._with(
        versionsRead: CopyVersionsRead.read,
        versions: versions,
        versionsFailed: false,
      ),
    );
  }

  /// Reads the copy [copyId] from the server, for a page that has no other
  /// word of it: no seed from "Past copies", and a store that doesn't hold it,
  /// as after a reload or a link straight to a past copy (#1134). With
  /// [readEntry], the entry too, for what the page says of a game the store
  /// doesn't hold either. A copy the server has removed or taken back is
  /// [CopyHistoryState.server]; one it hasn't, or one it still owns, leaves
  /// none. Not asked again once answered. A read that fails is
  /// [CopyHistoryState.lookUpFailed], and can be asked again.
  Future<void> lookUp(
    String entryId,
    String copyId, {
    bool readEntry = false,
  }) async {
    if (isClosed || state.lookUp != CopyLookUp.unasked) return;
    emit(state._with(lookUp: CopyLookUp.looking));
    List<CollectionCopy> copies;
    GameCollectionWithSummary? entry;
    try {
      (copies, entry) = await (
        _corrections.copiesOf(entryId),
        readEntry
            ? _corrections.entryOf(entryId)
            : Future<GameCollectionWithSummary?>.value(),
      ).wait;
    } on Object catch (error, stackTrace) {
      _logger.warnByType(
        'Reading a copy the page had no word of failed',
        error,
        stackTrace,
      );
      if (!isClosed) {
        emit(state._with(lookUp: CopyLookUp.unasked, lookUpFailed: true));
      }
      return;
    }
    if (isClosed) return;
    // One the server still owns is one this device is between on: a removal
    // of it waiting here, or a store behind the server. The gone state is the
    // honest answer there, and a page that took it as owned would offer only
    // its corrections, live, and no word of the removal.
    final found = copies
        .where((copy) => copy.id == copyId && !copy.isOwned)
        .firstOrNull;
    emit(
      state._with(
        server: state.server ?? found,
        lookUp: CopyLookUp.done,
        lookUpFailed: false,
        lookedUpCopy: state.server == null ? found : null,
        lookedUpEntry: found == null ? null : entry,
      ),
    );
  }

  /// The store holds the copy, [again] where it had let go of it. An owned
  /// copy the server answered with, as an undo or a restore does, is the
  /// store's from then on, and no newer than it: it is dropped, so a copy the
  /// store lets go of later is never shown as it stood before an edit made
  /// since. So is a look-up's answer that found none, so such a copy is asked
  /// for afresh.
  ///
  /// A copy the server has removed or taken back is dropped only [again], as
  /// when it is brought back on another device: the store's copy is then the
  /// newer. One the store has held all along is kept, since the store is
  /// behind the server and lets go of it once it catches up. So is one a
  /// correction under way answered with, whose store may still be behind.
  void storeHoldsCopy({bool again = false}) {
    if (isClosed) return;
    final server = state.server;
    final drop =
        server != null && (server.isOwned || (again && state.running == null));
    if (!drop && (server != null || state.lookUp != CopyLookUp.done)) return;
    emit(
      CopyHistoryState(
        versionsRead: state.versionsRead,
        versions: state.versions,
        versionsFailed: state.versionsFailed,
        running: state.running,
        restoring: state.restoring,
        outcome: state.outcome,
        // One under way, or failed, is asked again as it was.
        lookUp: state.lookUp == CopyLookUp.done
            ? CopyLookUp.unasked
            : state.lookUp,
        lookUpFailed: state.lookUpFailed,
      ),
    );
  }

  /// Takes back the copy [copyId].
  Future<void> takeBack(String entryId, String copyId) => _correct(
    CopyCorrection.takeBack,
    (answered) => _corrections.takeBack(entryId, copyId, answered: answered),
  );

  /// Undoes taking back the copy [copyId].
  Future<void> undoTakeBack(String entryId, String copyId) => _correct(
    CopyCorrection.undoTakeBack,
    (answered) =>
        _corrections.undoTakeBack(entryId, copyId, answered: answered),
  );

  /// Restores the version [revisionId] of the copy [copyId].
  Future<void> restore(String entryId, String copyId, String revisionId) =>
      _correct(
        CopyCorrection.restore,
        (answered) => _corrections.restore(
          entryId,
          copyId,
          revisionId,
          answered: answered,
        ),
        restoring: revisionId,
        readAgain: () => loadVersions(entryId, copyId),
      );

  /// Forgets the last outcome, once the page has said it and the user is done
  /// with it.
  void dismissOutcome() {
    if (isClosed || state.outcome == null) return;
    emit(
      CopyHistoryState(
        server: state.server,
        versionsRead: state.versionsRead,
        versions: state.versions,
        versionsFailed: state.versionsFailed,
        lookUp: state.lookUp,
        lookUpFailed: state.lookUpFailed,
        lookedUpCopy: state.lookedUpCopy,
        lookedUpEntry: state.lookedUpEntry,
        running: state.running,
        restoring: state.restoring,
      ),
    );
  }

  Future<void> _correct(
    CopyCorrection correction,
    Future<CollectionCopy> Function(ValueSetter<CollectionCopy> answered)
    send, {
    String? restoring,
    Future<void> Function()? readAgain,
  }) async {
    if (isClosed || state.running != null) return;
    emit(_running(correction, restoring));

    CollectionCopy? answer;
    CollectionCopy? heard;
    CopyCorrectionFailure? failure;
    CopyEditFailure? refused;
    try {
      answer = await send((copy) {
        heard = copy;
        if (!isClosed) emit(state._with(server: copy));
      });
    } on Object catch (error, stackTrace) {
      failure = CopyCorrectionFailure.of(error);
      refused = CopyCorrectionFailure.refusedValueOf(error);
      _logger.warnByType('A correction of a copy failed', error, stackTrace);
    }
    if (isClosed) return;
    emit(
      CopyHistoryState(
        // An answer already heard may since have gone to the store.
        server: answer == null || identical(answer, heard)
            ? state.server
            : answer,
        versionsRead: state.versionsRead,
        versions: state.versions,
        versionsFailed: state.versionsFailed,
        lookUp: state.lookUp,
        lookUpFailed: state.lookUpFailed,
        lookedUpCopy: state.lookedUpCopy,
        lookedUpEntry: state.lookedUpEntry,
        outcome: CopyHistoryOutcome(
          correction,
          number: ++_outcomes,
          failure: failure,
          refused: refused,
        ),
      ),
    );
    // A restore keeps a version of its own, and one that is gone is gone from
    // the list too.
    if (failure == null || failure == CopyCorrectionFailure.versionGone) {
      await readAgain?.call();
    }
  }

  CopyHistoryState _running(CopyCorrection correction, String? restoring) =>
      CopyHistoryState(
        server: state.server,
        versionsRead: state.versionsRead,
        versions: state.versions,
        versionsFailed: state.versionsFailed,
        lookUp: state.lookUp,
        lookUpFailed: state.lookUpFailed,
        lookedUpCopy: state.lookedUpCopy,
        lookedUpEntry: state.lookedUpEntry,
        running: correction,
        restoring: restoring,
        outcome: state.outcome,
      );
}
