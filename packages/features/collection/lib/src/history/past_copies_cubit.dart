import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_collection/src/history/copy_corrections.dart';
import 'package:game_collection/src/history/history_log.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

/// Where the read of an entry's past copies stands.
enum PastCopiesRead {
  /// None asked for yet.
  unread,

  /// The entry isn't on the server yet, so there is nothing to ask (#1134).
  notSynced,

  /// A read is under way. What an earlier one read is kept meanwhile.
  reading,

  /// [PastCopiesState.copies] is what the server last said.
  read,

  /// The last read failed. What an earlier one read is kept.
  failed,
}

/// An entry's past copies, as "Past copies" shows them (#1134).
final class PastCopiesState extends Equatable {
  const PastCopiesState({
    this.read = PastCopiesRead.unread,
    this.copies,
    this.entry,
    this.failed = false,
    this.number = 0,
  });

  final PastCopiesRead read;

  /// The copies the user no longer has, or null until a read has answered:
  /// those removed and then those taken back, each in the server's order,
  /// oldest first.
  final List<CollectionCopy>? copies;

  /// The entry as the server read it, where that was asked for: removed or
  /// not, and when. Null otherwise, and where the server has none.
  final GameCollectionWithSummary? entry;

  /// Whether the last read that ended failed, until one lands: it stays while
  /// a read again is under way, so what says so, and its retry, stay put.
  final bool failed;

  /// The number of the read that last landed, as [PastCopiesCubit.readsBegun]
  /// counted it as it began, or 0 before any has.
  final int number;

  PastCopiesState _at(PastCopiesRead read, {bool? failed, int? number}) =>
      PastCopiesState(
        read: read,
        copies: copies,
        entry: entry,
        failed: failed ?? this.failed,
        number: number ?? this.number,
      );

  @override
  List<Object?> get props => [read, copies, entry, failed, number];
}

/// Reads an entry's past copies for "Past copies" (#1134), when the page that
/// shows them opens.
///
/// An entry not on the server yet asks nothing (`notSynced`). One read at a
/// time for an entry: a load while one is under way runs once that one ends,
/// rather than being dropped, since the one under way may have been answered
/// before the change that asked, as a copy brought back on its page; several
/// such loads run one read. One the device is offline for as that read ends
/// waits, unasked, for the next load ([readPending]). A read that fails keeps
/// what an earlier one read.
/// A load for another entry starts from nothing, whatever is under way, and
/// what an older read answers, or how it fails, says nothing of it: only the
/// read begun last counts, even for an entry the section has come back to, or
/// one found to be this device's alone.
///
/// On a removed entry's page, the entry is read too ([load]'s `readEntry`), for
/// whether the server has it removed and when: a copy whose removal is the
/// entry's own went with the game.
///
/// A late answer, once the cubit is closed, changes nothing.
class PastCopiesCubit extends Cubit<PastCopiesState> {
  PastCopiesCubit({
    required this._corrections,
    this._offline,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.collection.history'),
       super(const PastCopiesState());

  final CopyCorrections _corrections;

  /// Whether the device is offline now, asked before a waiting load starts.
  /// Null is never.
  final bool Function()? _offline;

  final BgeLogger _logger;

  /// The entry last read, or asked for.
  String? _entryId;

  /// A load of [_entryId] asked for while a read of it ran, which starts once
  /// that one ends: whether it reads the entry too.
  bool? _readNext;

  int _reads = 0;

  /// How many reads have begun, a load that asks nothing included. The read
  /// that answers a load asked for now is numbered above it, whether it starts
  /// at once or once the one under way ends ([PastCopiesState.number]).
  int get readsBegun => _reads;

  /// Whether a load asked for while a read ran is still to start: one the
  /// device was offline for as that read ended waits for the next [load].
  bool get readPending => _readNext != null;

  /// Reads the past copies of the entry [entryId], and with [readEntry] the
  /// entry. An entry that is [localOnly] asks nothing.
  Future<void> load(
    String entryId, {
    bool localOnly = false,
    bool readEntry = false,
  }) async {
    if (isClosed) return;
    if (localOnly) {
      _entryId = entryId;
      _readNext = null;
      // Whatever is under way says nothing of it.
      _reads++;
      return emit(const PastCopiesState(read: PastCopiesRead.notSynced));
    }
    if (state.read == PastCopiesRead.reading && entryId == _entryId) {
      _readNext = readEntry || (_readNext ?? false);
      return;
    }
    // A load left waiting while offline is this one.
    final waiting = entryId == _entryId ? _readNext : null;
    _readNext = null;
    final number = await _read(
      entryId,
      readEntry: readEntry || (waiting ?? false),
    );
    // Only a load whose read is still the latest: one begun since, for
    // another entry or this one again, runs what was asked meanwhile. Offline,
    // it waits for the next load, as a request now would only fail.
    final next = _readNext;
    if (next == null || number != _reads || (_offline?.call() ?? false)) {
      return;
    }
    _readNext = null;
    await load(entryId, readEntry: next);
  }

  /// Reads the entry [entryId]'s past copies, and returns the read's number.
  Future<int> _read(String entryId, {required bool readEntry}) async {
    if (entryId != _entryId) _readNext = null;
    final number = ++_reads;
    final kept = entryId == _entryId ? state : const PastCopiesState();
    _entryId = entryId;
    emit(kept._at(PastCopiesRead.reading));

    final List<CollectionCopy> copies;
    final GameCollectionWithSummary? entry;
    try {
      (copies, entry) = await (
        _corrections.copiesOf(entryId),
        readEntry
            ? _entryOf(entryId)
            : Future<GameCollectionWithSummary?>.value(),
      ).wait;
    } on Object catch (error, stackTrace) {
      _logger.warnByType(
        "Reading an entry's past copies failed",
        error,
        stackTrace,
      );
      // A read one begun since has taken the place of says nothing.
      if (!isClosed && number == _reads) {
        emit(state._at(PastCopiesRead.failed, failed: true, number: number));
      }
      return number;
    }
    if (isClosed || number != _reads) return number;
    emit(
      PastCopiesState(
        read: PastCopiesRead.read,
        copies: [
          for (final copy in copies)
            if (copy.removedAt != null && copy.retractedAt == null) copy,
          for (final copy in copies)
            if (copy.retractedAt != null) copy,
        ],
        entry: entry,
        number: number,
      ),
    );
    return number;
  }

  /// The entry as the server has it, or null where it has none.
  Future<GameCollectionWithSummary?> _entryOf(String entryId) async {
    try {
      return await _corrections.entryOf(entryId);
    } on GameCollectionNotFoundException {
      return null;
    }
  }
}
