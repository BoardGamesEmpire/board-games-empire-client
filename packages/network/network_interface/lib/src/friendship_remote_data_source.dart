import 'package:models/domain.dart';

import 'package:network_interface/src/paginated_result.dart';

/// Remote data source for friendships (#1213, #1212).
///
/// Online-only, like `HouseholdInviteRemoteDataSource`: nothing here is
/// stored on the device. The Friends screen reads the server when it opens,
/// and every action goes straight to it. These calls are made by a person
/// waiting on a screen, so a refusal is an answer to show them, not a failed
/// queued operation.
///
/// Implementations run over a **per-server** authenticated transport: the
/// injected client carries the base URL and the session.
///
/// ## Wire contract
///
/// Backend `libs/api/friendship`, under the `api` global prefix:
///
/// | Method | Path | Answer |
/// |---|---|---|
/// | [fetchFriendships] | `GET /api/friendships` | `{ friendships, pagination }` |
/// | [sendRequest] | `POST /api/friendships` `{ addresseeId }` | 201 `{ message, friendship }` |
/// | [accept] | `PATCH /api/friendships/:id` `{ status: Accepted }` | `{ message, friendship }` |
/// | [decline] | `PATCH /api/friendships/:id` `{ status: Declined }` | `{ message, friendship }` |
/// | [withdraw] | `PATCH /api/friendships/:id` `{ status: Withdrawn }` | `{ message, friendship }` |
/// | [remove] | `DELETE /api/friendships/:id` | `{ message }` |
///
/// The list holds every friendship the caller is in, in every status, so the
/// incoming requests are read from it and not from `GET /friendships/requests`.
/// A withdrawn request is a `PATCH`, never a `DELETE`: [remove] is only for
/// ending a friendship.
///
/// ## Failure classification
///
/// Every transport failure is wrapped as a [FriendshipRemoteException];
/// callers never see a raw transport error.
///
/// - [FriendshipRefusedException]: the API answered and said no. A 400, 403
///   or 409 carrying the API's error envelope, or a 404 carrying it from a
///   route that names one user or one friendship, which is every write. A 404
///   on [sendRequest] means the user picked has no account on this server.
/// - [FriendshipTransientException]: no response at all, 401, 407, 408, 429,
///   every 5xx, a 409 saying `retryable: true`, a 403 or 404 without the
///   envelope (a proxy answered, not the API), and a 404 with the envelope
///   from [fetchFriendships]. A list route is never absent, and Nest's
///   unmatched-route 404 carries the same envelope, so there it may mean a
///   server without the route.
/// - [FriendshipPermanentException]: any other 4xx, and a 2xx whose body
///   cannot be read as the contract above, including a row whose `status` is
///   one this client does not know.
///
/// The server's error bodies carry no stable code yet
/// (BoardGamesEmpire/board-games-empire-backend#822), so one status can mean
/// several things. A caller words a refusal from its status; it never shows
/// the body's `message`, which the server translates.
///
/// A call that cannot produce a valid request throws [ArgumentError]
/// unwrapped: a page below 1 or starting past row 100000 (the server's depth
/// ceiling), a limit out of range, or an id that would leave its route.
abstract class FriendshipRemoteDataSource {
  /// The backend's `limit` ceiling for the friendship list. A larger limit is
  /// a 400, not clamped.
  static const int maxPageSize = 100;

  /// One page of the caller's friendships, in every status.
  Future<PaginatedResult<Friendship>> fetchFriendships({
    int page = 1,
    int limit = maxPageSize,
  });

  /// Sends a friend request to [addresseeId]. The answer is the friendship as
  /// created, [FriendshipStatus.pending].
  Future<Friendship> sendRequest(String addresseeId);

  /// Accepts a pending request made to the caller.
  Future<Friendship> accept(String friendshipId);

  /// Declines a pending request made to the caller.
  Future<Friendship> decline(String friendshipId);

  /// Withdraws a pending request the caller made.
  Future<Friendship> withdraw(String friendshipId);

  /// Ends an accepted friendship.
  Future<void> remove(String friendshipId);
}

/// Base class for every friendship remote failure.
sealed class FriendshipRemoteException implements Exception {
  const FriendshipRemoteException(this.message, {this.statusCode, this.cause});

  /// A description for logs. Never shown to the user.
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

/// The API refused the request: a 4xx carrying its error envelope.
/// [statusCode] is always set.
final class FriendshipRefusedException extends FriendshipRemoteException {
  const FriendshipRefusedException(
    super.message, {
    required int super.statusCode,
    super.cause,
  });
}

/// The server refused the request in a way the API's contract does not
/// describe, and sending it again will not change that.
final class FriendshipPermanentException extends FriendshipRemoteException {
  const FriendshipPermanentException(
    super.message, {
    super.statusCode,
    super.cause,
  });
}

/// The request did not get an answer from the API that says anything about
/// it. Trying again later may work.
final class FriendshipTransientException extends FriendshipRemoteException {
  const FriendshipTransientException(
    super.message, {
    super.statusCode,
    super.cause,
  });
}
