import 'package:flutter/foundation.dart' show ValueSetter;
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

/// A copy's history on the server, and the corrections its owner makes to it
/// (#1134): taking a copy back, undoing that, and restoring an earlier
/// version.
///
/// Every one is a direct write, sent at once and never queued: it needs a
/// connection, and a copy the server has. None changes the sync queue.
///
/// ## After each correction
///
/// A correction answers the copy alone, and it can remove the entry with its
/// last owned copy, or bring a removed entry back. So the entry is read again
/// ([GameCollectionRemoteDataSource.fetchEntry]) and merged
/// ([GameCollectionRepository.mergeFromServer]) with the removal mark read
/// **before** the request, so a removal confirmed meanwhile isn't undone by an
/// older read. A live entry's game is cached first
/// ([GameRepository.cachePlatformGameSummaries]): an entry that was removed
/// here may have taken its game with it, and the entry can't be stored
/// without one. A merge leaves an entry with queued ops to the queue, so they
/// survive.
///
/// The correction has landed whatever becomes of that read, so a read that
/// fails is logged and the correction still answers. The next refresh brings
/// the entry. The read runs to its end even where the page that asked has gone:
/// it is the server's state, not the page's.
///
/// ## Whose session
///
/// On the web every tab shares one session cookie (#432), so `confirmSession`
/// is asked before every request, reads included: a read under another user's
/// session would show that user's copies here. A no, or a throw, sends nothing
/// and throws [CopyCorrectionUnconfirmed]. Null, as on native, is always yes.
///
/// Nothing here logs a copy's values, nor the text of an error that could hold
/// them.
class CopyCorrections {
  CopyCorrections({
    required this._collection,
    required this._games,
    required this._remote,
    this._confirmSession,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.collection.history');

  final GameCollectionRepository _collection;
  final GameRepository _games;
  final GameCollectionRemoteDataSource _remote;
  final Future<bool> Function()? _confirmSession;
  final BgeLogger _logger;

  /// Every copy of the entry [entryId]: owned, removed and taken back.
  Future<List<CollectionCopy>> copiesOf(String entryId) async {
    await _confirm();
    return _remote.fetchCopies(entryId);
  }

  /// The entry [entryId] as the server has it, removed or not.
  Future<GameCollectionWithSummary> entryOf(String entryId) async {
    await _confirm();
    return _remote.fetchEntry(entryId);
  }

  /// The earlier versions of the copy [copyId], newest first.
  Future<List<CopyRevision>> versionsOf(String entryId, String copyId) async {
    await _confirm();
    return _remote.fetchCopyRevisions(entryId, copyId);
  }

  /// Takes back the copy [copyId]. [answered] hears the server's answer as it
  /// arrives, before the entry is read again.
  Future<CollectionCopy> takeBack(
    String entryId,
    String copyId, {
    ValueSetter<CollectionCopy>? answered,
  }) => _correct(
    entryId,
    () => _remote.takeBackCopy(entryId, copyId),
    answered,
  );

  /// Undoes taking back the copy [copyId]. See [takeBack] for [answered].
  Future<CollectionCopy> undoTakeBack(
    String entryId,
    String copyId, {
    ValueSetter<CollectionCopy>? answered,
  }) => _correct(
    entryId,
    () => _remote.undoTakeBackCopy(entryId, copyId),
    answered,
  );

  /// Restores the version [revisionId] of the copy [copyId]. See [takeBack]
  /// for [answered].
  Future<CollectionCopy> restore(
    String entryId,
    String copyId,
    String revisionId, {
    ValueSetter<CollectionCopy>? answered,
  }) => _correct(
    entryId,
    () => _remote.restoreCopyRevision(entryId, copyId, revisionId),
    answered,
  );

  Future<CollectionCopy> _correct(
    String entryId,
    Future<CollectionCopy> Function() send,
    ValueSetter<CollectionCopy>? answered,
  ) async {
    await _confirm();
    // Before the request: see "After each correction".
    final mark = await _collection.removalMark();
    final copy = await send();
    answered?.call(copy);
    await _readAgain(entryId, mark);
    return copy;
  }

  /// Reads the entry [entryId] and merges it, with [mark]. Never throws.
  Future<void> _readAgain(String entryId, int mark) async {
    try {
      final (:snapshot, :summary) = await _remote.fetchEntry(entryId);
      if (!snapshot.entry.isDeleted) {
        await _games.cachePlatformGameSummaries([summary]);
      }
      await _collection.mergeFromServer([snapshot], removalsSince: mark);
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Reading the entry again after correcting a copy failed',
        stackTrace: stackTrace,
        context: {'error': '${error.runtimeType}'},
      );
    }
  }

  Future<void> _confirm() async {
    final confirm = _confirmSession;
    if (confirm == null) return;
    bool confirmed;
    try {
      confirmed = await confirm();
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Confirming the session failed',
        stackTrace: stackTrace,
        context: {'error': '${error.runtimeType}'},
      );
      confirmed = false;
    }
    if (!confirmed) throw const CopyCorrectionUnconfirmed();
  }
}

/// The session could not be confirmed as the user's, so nothing was sent
/// (#432).
final class CopyCorrectionUnconfirmed implements Exception {
  const CopyCorrectionUnconfirmed();

  @override
  String toString() => 'CopyCorrectionUnconfirmed';
}

/// Why a correction, or a read of a copy's history, didn't land (#1134).
enum CopyCorrectionFailure {
  /// The copy is the last one the user owns, which can't be taken back.
  lastCopy,

  /// The entry owns the most copies it can, so no other can count again.
  copyLimit,

  /// The version is no longer on the copy, or the server can't read it back.
  versionGone,

  /// The server's 403: the user may not make this change, as a restore that
  /// would remove the game without leave to remove it. Never retried.
  notAllowed,

  /// The server has no such copy or entry, or the copy is taken back where
  /// the route takes none.
  gone,

  /// Any other refusal: sending it again won't change it.
  rejected,

  /// No usable answer, or nothing sent: it may be tried again.
  failed;

  /// The failure [error] is.
  static CopyCorrectionFailure of(Object error) => switch (error) {
    GameCollectionCopyNotFoundException() ||
    GameCollectionNotFoundException() => gone,
    // A success that couldn't be read, which a proxy's page can be.
    GameCollectionRemotePermanentException(:final statusCode?)
        when statusCode < 300 =>
      failed,
    GameCollectionRemotePermanentException(
      code: CollectionErrorCode.lastCopy,
    ) =>
      lastCopy,
    GameCollectionRemotePermanentException(
      code: CollectionErrorCode.copyLimitReached,
    ) =>
      copyLimit,
    GameCollectionRemotePermanentException(
      code: CollectionErrorCode.revisionNotFound,
    ) =>
      versionGone,
    GameCollectionRemotePermanentException(statusCode: 403) => notAllowed,
    GameCollectionRemotePermanentException() => rejected,
    _ => failed,
  };
}
