import 'package:game_collection/src/history/history_session.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

/// The history of an entry's rating on the server, and the corrections its
/// owner makes to it (#1134): adding an earlier rating, correcting a change,
/// taking one back and undoing that, and restoring an earlier version of one.
///
/// Every one is a direct write, sent at once and never queued: it needs a
/// connection, and an entry the server has. None changes the sync queue.
///
/// ## The entry's own rating
///
/// Correcting the history never changes the entry's current rating, on the
/// server or here. So nothing here reads or writes the entry: each request
/// goes to the rating routes alone, and its answer is the change, which only
/// the history shows.
///
/// ## Whose session
///
/// `confirmSession` is asked before every request, reads included
/// ([confirmHistorySession], #432). A no, or a throw, sends nothing and throws
/// [HistorySessionUnconfirmed]. Null, as on native, is always yes.
///
/// Nothing here logs what the history says, nor the text of an error.
class RatingCorrections {
  RatingCorrections({
    required this._remote,
    this._confirmSession,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.collection.history');

  final GameCollectionRemoteDataSource _remote;
  final Future<bool> Function()? _confirmSession;
  final BgeLogger _logger;

  /// Every change of the rating of the entry [entryId], as the server orders
  /// them: those with no known date, then oldest first.
  Future<List<RatingChange>> changesOf(String entryId) async {
    await _confirm();
    return _remote.fetchRatings(entryId);
  }

  /// The earlier versions of the change [ratingId], newest first.
  Future<List<RatingRevision>> versionsOf(
    String entryId,
    String ratingId,
  ) async {
    await _confirm();
    return _remote.fetchRatingRevisions(entryId, ratingId);
  }

  /// Adds an earlier change of the rating: [rating], or null for one that
  /// cleared it, from [occurredOn] on. [clientRequestId] is the add's key,
  /// which a retry sends again.
  Future<RatingChange> add(
    String entryId, {
    required int? rating,
    required PartialDate occurredOn,
    required String clientRequestId,
  }) async {
    await _confirm();
    return _remote.addRating(
      entryId,
      rating: rating,
      occurredOn: occurredOn,
      clientRequestId: clientRequestId,
    );
  }

  /// Corrects the change [ratingId]: what is set, and what is cleared.
  Future<RatingChange> edit(
    String entryId,
    String ratingId, {
    int? rating,
    bool clearRating = false,
    PartialDate? occurredOn,
    bool clearDate = false,
  }) async {
    await _confirm();
    return _remote.updateRating(
      entryId,
      ratingId,
      rating: rating,
      clearRating: clearRating,
      occurredOn: occurredOn,
      clearDate: clearDate,
    );
  }

  /// Takes the change [ratingId] back.
  Future<RatingChange> takeBack(String entryId, String ratingId) async {
    await _confirm();
    return _remote.takeBackRating(entryId, ratingId);
  }

  /// Undoes taking the change [ratingId] back.
  Future<RatingChange> undoTakeBack(String entryId, String ratingId) async {
    await _confirm();
    return _remote.undoTakeBackRating(entryId, ratingId);
  }

  /// Restores the version [revisionId] of the change [ratingId].
  Future<RatingChange> restore(
    String entryId,
    String ratingId,
    String revisionId,
  ) async {
    await _confirm();
    return _remote.restoreRatingRevision(entryId, ratingId, revisionId);
  }

  Future<void> _confirm() =>
      confirmHistorySession(_confirmSession, logger: _logger);
}

/// Why a read or a correction of the rating history didn't land (#1134).
enum RatingHistoryFailure {
  /// A date on a day that has begun nowhere on Earth yet.
  dateInFuture,

  /// The change is no longer on the entry, or is taken back where the route
  /// takes none (`COLLECTION_RATING_CHANGE_NOT_FOUND`). The history is read
  /// again.
  changeGone,

  /// The version is no longer on the change, or the server can't read it
  /// back (`COLLECTION_REVISION_NOT_FOUND`). Its list is read again.
  versionGone,

  /// The server has no such entry of the user's.
  entryGone,

  /// The server's 403: the user may not change the entry. Never retried.
  notAllowed,

  /// Any other refusal: sending it again won't change it.
  rejected,

  /// No usable answer, or nothing sent: it may be tried again.
  failed;

  /// The failure [error] is.
  static RatingHistoryFailure of(Object error) => switch (error) {
    GameCollectionNotFoundException() => entryGone,
    // A success that couldn't be read, which a proxy's page can be.
    GameCollectionRemotePermanentException(:final statusCode?)
        when statusCode < 300 =>
      failed,
    GameCollectionRemotePermanentException(
      code: CollectionErrorCode.ratingChangeNotFound,
    ) =>
      changeGone,
    GameCollectionRemotePermanentException(
      code: CollectionErrorCode.revisionNotFound,
    ) =>
      versionGone,
    GameCollectionRemotePermanentException(
      code: CollectionErrorCode.dateInFuture,
    ) =>
      dateInFuture,
    GameCollectionRemotePermanentException(statusCode: 403) => notAllowed,
    GameCollectionRemotePermanentException() => rejected,
    _ => failed,
  };
}
