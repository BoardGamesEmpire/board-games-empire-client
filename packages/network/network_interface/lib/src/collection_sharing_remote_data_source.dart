import 'package:models/domain.dart';

/// Remote data source for a member's own say over how their games join a
/// household's game pool: their collection sharing and their excluded games
/// (#493).
///
/// Unlike `HouseholdMemberRemoteDataSource`, these calls are queued: the sync
/// queue's sender sends them, so what a failure is classified as decides
/// whether an operation is retried, parked or settled. They are a separate
/// interface for the same reason that one is: the refusals here are answers
/// about a row, not about a person.
///
/// Implementations run over a **per-server** authenticated transport: the
/// injected client carries the base URL and the session.
///
/// ## Wire contract
///
/// Backend `libs/api/household`, under the `api` global prefix. Every route
/// acts on the caller's own membership, whatever their household role.
///
/// | Method | Path | Answer |
/// |---|---|---|
/// | [setCollectionSharing] | `PATCH /api/households/:hid/members/me` | 200 `{ message, member }` |
/// | [excludeGame] | `POST /api/households/:hid/members/me/excluded-games` | 201 `{ message, excludedGame }` |
/// | [fetchExcludedGames] | `GET /api/households/:hid/members/me/excluded-games` | 200 `{ excludedGames }`, unpaged |
/// | [restoreExcludedGame] | `DELETE /api/households/:hid/members/me/excluded-games/:entryId` | 200 `{ message }` |
///
/// An `excludedGame` is `{ collectionEntryId, excludedAt, platformGame: { id,
/// game: { id, title, thumbnail, description } }, reason }`.
///
/// ## Failure classification
///
/// Every transport failure is wrapped as a [CollectionSharingRemoteException];
/// callers never see a raw transport error.
///
/// - [CollectionSharingNotMemberException]: an enveloped 404 with no code. The
///   caller holds no membership of the household, or it is gone. A write's
///   enveloped 403 comes to this too when a read of the excluded games then
///   answers that 404: the writes' gate refuses a user in no household at all
///   with a 403 before the service can say they are no member (#493).
/// - [CollectionSharingEntryNotFoundException]: 404
///   `COLLECTION_ENTRY_NOT_FOUND`. The entry is gone, or is not the
///   caller's.
/// - [CollectionSharingNotExcludedException]: 404 `EXCLUDED_GAME_NOT_FOUND`.
///   The game is not excluded, or its entry was removed.
/// - [CollectionSharingTransientException]: no response at all, 401, 407,
///   408, 429, every 5xx, a 409 saying `retryable: true`, a 403 or 404
///   without the envelope (a proxy answered, not the API), a 404
///   `ROUTE_NOT_FOUND` (a server without the route), a 404 naming a code this
///   build does not know, and a status that is no verdict, a 1xx or 3xx. A
///   write's enveloped 403 comes to this too when the read of the excluded
///   games after it gets no verdict.
/// - [CollectionSharingPermanentException]: any other 4xx, including a 403
///   (a membership exists and the policy refuses) and a 400 (an invalid
///   body), and a 2xx whose body cannot be read as the contract above.
///
/// A caller words a refusal from its type; it never shows the body's
/// `message`, which the server translates.
///
/// A call that cannot produce a valid request throws [ArgumentError]
/// unwrapped, before any request: an empty or path-unsafe id, or a reason
/// over [maxReasonLength].
abstract class CollectionSharingRemoteDataSource {
  /// The most a reason can hold, in the server's count
  /// (`EXCLUDED_GAME_MAX_REASON_LENGTH`), which `serverStringLength` measures.
  static const int maxReasonLength = 1000;

  /// Turns the caller's collection sharing with the household on or off.
  ///
  /// The answer is the caller's membership as it now stands.
  Future<HouseholdMember> setCollectionSharing(
    String householdId, {
    required bool collectionSharing,
  });

  /// Holds the caller's collection entry [collectionEntryId] back from the
  /// household's game pool.
  ///
  /// Excluding a game again answers success too. The body has `reason` only
  /// when [sendsReason] is true: the server then replaces the stored reason
  /// with [reason], and a null or blank one clears it. With [sendsReason]
  /// false the stored reason stays as it is, and [reason] is ignored.
  ///
  /// The reason is trimmed by the server, and a blank one is none. It is the
  /// caller's own note, so nothing here logs it.
  ///
  /// The answer is the excluded game, as the server holds it.
  ///
  /// Throws [ArgumentError], before any request, when [reason] is longer than
  /// [maxReasonLength] by the server's count.
  Future<ExcludedGame> excludeGame(
    String householdId,
    String collectionEntryId, {
    bool sendsReason = false,
    String? reason,
  });

  /// The caller's own excluded games for the household, newest first, of the
  /// entries they still hold. Not paged.
  Future<List<ExcludedGame>> fetchExcludedGames(String householdId);

  /// Puts the excluded game [collectionEntryId] back into the household's
  /// game pool.
  ///
  /// A game that is not excluded is a
  /// [CollectionSharingNotExcludedException].
  Future<void> restoreExcludedGame(
    String householdId,
    String collectionEntryId,
  );
}

/// Base class for every collection sharing remote failure.
sealed class CollectionSharingRemoteException implements Exception {
  const CollectionSharingRemoteException(
    this.message, {
    this.statusCode,
    this.cause,
  });

  /// A description for logs. Never shown to the user, and never holds a
  /// reason.
  final String message;

  /// The HTTP status, when the failure carried a response.
  final int? statusCode;

  /// The underlying error, when there was one.
  final Object? cause;

  @override
  String toString() =>
      // toString names the concrete subclass, so it needs the runtime type.
      // ignore: no_runtimetype_tostring
      '$runtimeType(message: $message, statusCode: $statusCode)';
}

/// The request did not get an answer from the API that says anything about
/// it. Trying again later may work.
final class CollectionSharingTransientException
    extends CollectionSharingRemoteException {
  const CollectionSharingTransientException(
    super.message, {
    super.statusCode,
    super.cause,
  });
}

/// The server refused the request, and sending it again will not change that:
/// a 400, a 403, a 409, any other 4xx, or a 2xx that cannot be read.
final class CollectionSharingPermanentException
    extends CollectionSharingRemoteException {
  const CollectionSharingPermanentException(
    super.message, {
    super.statusCode,
    super.cause,
  });
}

/// An enveloped 404 with no code: the caller holds no membership of the
/// household, or the household is gone. Permanent.
final class CollectionSharingNotMemberException
    extends CollectionSharingRemoteException {
  const CollectionSharingNotMemberException(
    super.message, {
    super.statusCode,
    super.cause,
  });
}

/// 404 `COLLECTION_ENTRY_NOT_FOUND`: the entry is gone, or is not the
/// caller's, which the 404 never tells apart. Permanent.
final class CollectionSharingEntryNotFoundException
    extends CollectionSharingRemoteException {
  const CollectionSharingEntryNotFoundException(
    super.message, {
    super.statusCode,
    super.cause,
  });
}

/// 404 `EXCLUDED_GAME_NOT_FOUND`: the game is not excluded, or its entry was
/// removed. Permanent.
final class CollectionSharingNotExcludedException
    extends CollectionSharingRemoteException {
  const CollectionSharingNotExcludedException(
    super.message, {
    super.statusCode,
    super.cause,
  });
}
