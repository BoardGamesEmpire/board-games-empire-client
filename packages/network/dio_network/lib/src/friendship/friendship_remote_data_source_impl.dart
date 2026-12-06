import 'package:dio/dio.dart';
import 'package:dio_network/src/network/json_reads.dart';
import 'package:dio_network/src/network/remote_failure.dart';
import 'package:dio_network/src/network/request_guards.dart';
import 'package:dio_network/src/user/user_summary_json.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// [FriendshipRemoteDataSource] over a **per-server** Dio instance (#1213).
///
/// The body is asked for as a `String` with the response type pinned on
/// every request, and `sendForJson` decodes it after the status is read and
/// classifies a failure through [_FriendshipFailures]. It does not build or
/// own its Dio; the network installer constructs it from the per-server
/// container.
///
/// Failure taxonomy per the [FriendshipRemoteDataSource] contract.
class FriendshipRemoteDataSourceImpl implements FriendshipRemoteDataSource {
  const FriendshipRemoteDataSourceImpl(this._dio);

  final Dio _dio;

  static const String _path = '/api/friendships';

  /// See `DataGatewayRemoteDataSourceImpl._plainBody`.
  static Options get _plainBody => Options(responseType: ResponseType.plain);

  /// 4xx statuses the API answers a friendship request with, when it carries
  /// the envelope. 404 is handled apart, because it depends on the route.
  static const Set<int> _refusals = {400, 403, 409};

  @override
  Future<PaginatedResult<Friendship>> fetchFriendships({
    int page = 1,
    int limit = FriendshipRemoteDataSource.maxPageSize,
  }) async {
    checkPage(
      page: page,
      limit: limit,
      maxSize: FriendshipRemoteDataSource.maxPageSize,
      maxDepth: serverMaxPageDepth,
    );

    // A list's 404 never says a row is gone, so this is not a row route.
    const failures = _FriendshipFailures();
    return sendForParsed(
      () => _dio.get<String>(
        _path,
        options: _plainBody,
        queryParameters: {'page': page, 'limit': limit},
      ),
      action: 'Friendship list',
      family: failures,
      map: (body) => PaginatedResult.fromEnvelope(
        body,
        key: 'friendships',
        item: _mapFriendship,
      ),
    );
  }

  @override
  Future<Friendship> sendRequest(String addresseeId) async {
    checkPathId(addresseeId, name: 'addresseeId');

    // An enveloped 404 here is the server saying the user picked has no
    // account on it. A server without the route answers the same way, but the
    // screen this is sent from would have failed on the list first.
    const failures = _FriendshipFailures(rowRoute: true);
    return sendForParsed(
      () => _dio.post<String>(
        _path,
        options: _plainBody,
        data: {'addresseeId': addresseeId},
      ),
      action: 'Friend request send',
      family: failures,
      map: _mapSingle,
    );
  }

  @override
  Future<Friendship> accept(String friendshipId) async {
    checkPathId(friendshipId, name: 'friendshipId');
    return _respond(friendshipId, FriendshipStatus.accepted, 'accept');
  }

  @override
  Future<Friendship> decline(String friendshipId) async {
    checkPathId(friendshipId, name: 'friendshipId');
    return _respond(friendshipId, FriendshipStatus.declined, 'decline');
  }

  @override
  Future<Friendship> withdraw(String friendshipId) async {
    checkPathId(friendshipId, name: 'friendshipId');
    return _respond(friendshipId, FriendshipStatus.withdrawn, 'withdraw');
  }

  @override
  Future<void> remove(String friendshipId) async {
    checkPathId(friendshipId, name: 'friendshipId');

    const failures = _FriendshipFailures(rowRoute: true);
    await sendForJson(
      () => _dio.delete<String>(_row(friendshipId), options: _plainBody),
      action: 'Friendship remove',
      family: failures,
      // The answer is `{ message }`, which nothing here needs.
      readBody: false,
    );
  }

  static String _row(String friendshipId) =>
      '$_path/${Uri.encodeComponent(friendshipId)}';

  /// A PATCH moving the friendship to [status], answered by
  /// `{ message, friendship }`.
  Future<Friendship> _respond(
    String friendshipId,
    FriendshipStatus status,
    String verb,
  ) async {
    const failures = _FriendshipFailures(rowRoute: true);
    return sendForParsed(
      () => _dio.patch<String>(
        _row(friendshipId),
        options: _plainBody,
        data: {'status': status.wireName},
      ),
      action: 'Friendship $verb',
      family: failures,
      map: _mapSingle,
    );
  }

  // ── Mapping ─────────────────────────────────────────────────────────

  static Friendship _mapSingle(Map<String, dynamic> body) =>
      _mapFriendship(requireObject(body['friendship'], 'friendship'));

  /// Maps a server friendship row to [Friendship], field by field.
  ///
  /// Explicit rather than generated, so the mapping reads only what the
  /// model holds: the participants' ids come from `requester` and
  /// `addressee`, so the row's own `requesterId` and `addresseeId` are not
  /// read. A `status` this client does not know fails the row with a
  /// [FormatException], so the page is permanent and no row is guessed at.
  static Friendship _mapFriendship(Map<String, dynamic> json) {
    final wireStatus = json['status'] as String;
    final status = FriendshipStatus.fromWire(wireStatus);
    if (status == null) {
      throw FormatException('Unknown friendship status', wireStatus);
    }
    return Friendship(
      id: json['id'] as String,
      requester: userSummaryFromJson(
        requireObject(json['requester'], 'requester'),
      ),
      addressee: userSummaryFromJson(
        requireObject(json['addressee'], 'addressee'),
      ),
      status: status,
      message: json['message'] as String?,
      respondedAt: dateOrNull(json['respondedAt']),
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
    );
  }
}

/// How the friendship source builds its failures for the shared classifier.
final class _FriendshipFailures
    extends RemoteFailureFamily<FriendshipRemoteException> {
  const _FriendshipFailures({this.rowRoute = false})
    : super(
        transient: FriendshipTransientException.new,
        permanent: FriendshipPermanentException.new,
      );

  /// Whether the path names one user or one friendship, which is what lets
  /// an application 404 mean that it is gone.
  final bool rowRoute;

  /// Every answer here is a conclusion about the caller or about a row, and
  /// only the application's own envelope licenses one, so a refusal needs
  /// [RemoteRefusal.fromApi]. The set is
  /// [FriendshipRemoteDataSourceImpl._refusals], plus a 404 on a [rowRoute]:
  /// Nest answers an unregistered route with the same envelope, so only a
  /// route naming a user or a friendship can read it as "gone". Any other 404
  /// takes the shared default, transient.
  @override
  FriendshipRemoteException? refused(RemoteRefusal refusal) {
    final status = refusal.status;
    if (!refusal.fromApi) return null;
    if (!FriendshipRemoteDataSourceImpl._refusals.contains(status) &&
        !(status == 404 && rowRoute)) {
      return null;
    }
    return FriendshipRefusedException(
      refusal.message,
      statusCode: status,
      cause: refusal.cause,
    );
  }
}
