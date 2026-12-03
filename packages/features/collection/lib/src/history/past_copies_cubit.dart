import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_collection/src/history/copy_corrections.dart';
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

  PastCopiesState _at(PastCopiesRead read, {bool? failed}) => PastCopiesState(
    read: read,
    copies: copies,
    entry: entry,
    failed: failed ?? this.failed,
  );

  @override
  List<Object?> get props => [read, copies, entry, failed];
}

/// Reads an entry's past copies for "Past copies" (#1134), when the page that
/// shows them opens.
///
/// An entry not on the server yet asks nothing (`notSynced`). One read at a
/// time for an entry: a load while one is under way asks nothing more. A read
/// that fails keeps what an earlier one read. A load for another entry starts
/// from nothing, whatever is under way, and what an older read answers, or
/// how it fails, says nothing of it.
///
/// On a removed entry's page, the entry is read too ([load]'s `readEntry`), for
/// whether the server has it removed and when: a copy whose removal is the
/// entry's own went with the game.
///
/// A late answer, once the cubit is closed, changes nothing.
class PastCopiesCubit extends Cubit<PastCopiesState> {
  PastCopiesCubit({required this._corrections, BgeLogger? logger})
    : _logger = logger ?? BgeLogger('bge.collection.history'),
      super(const PastCopiesState());

  final CopyCorrections _corrections;
  final BgeLogger _logger;

  /// The entry last read, or asked for.
  String? _entryId;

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
      return emit(const PastCopiesState(read: PastCopiesRead.notSynced));
    }
    if (state.read == PastCopiesRead.reading && entryId == _entryId) return;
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
      _logger.warn(
        "Reading an entry's past copies failed",
        stackTrace: stackTrace,
        context: {'error': '${error.runtimeType}'},
      );
      // A read for an entry the section has moved off says nothing of it.
      if (!isClosed && entryId == _entryId) {
        emit(state._at(PastCopiesRead.failed, failed: true));
      }
      return;
    }
    if (isClosed || entryId != _entryId) return;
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
      ),
    );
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
