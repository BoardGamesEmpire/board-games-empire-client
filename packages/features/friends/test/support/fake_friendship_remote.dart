import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// The signed-in user the tests read as.
const me = 'u_me';

/// A [FriendshipRemoteDataSource] whose every answer the test scripts.
///
/// Each method records its call in [calls] and then runs the matching
/// handler. An unscripted call throws [StateError], so a test can't pass by
/// reaching a route it never meant to.
class FakeFriendshipRemote implements FriendshipRemoteDataSource {
  final List<String> calls = [];

  Future<PaginatedResult<Friendship>> Function(int page, int limit)?
  onFetchFriendships;
  Future<Friendship> Function(String addresseeId)? onSendRequest;
  Future<Friendship> Function(String friendshipId)? onAccept;
  Future<Friendship> Function(String friendshipId)? onDecline;
  Future<Friendship> Function(String friendshipId)? onWithdraw;
  Future<void> Function(String friendshipId)? onRemove;

  /// Answers every list read with [rows], paged at the limit asked for.
  void listing(List<Friendship> rows) => onFetchFriendships = (page, limit) {
    final start = (page - 1) * limit;
    final end = start + limit < rows.length ? start + limit : rows.length;
    return Future.value(
      pageOf(
        rows.sublist(start, end),
        page: page,
        limit: limit,
        total: rows.length,
        totalPages: (rows.length / limit).ceil(),
        hasMore: end < rows.length,
      ),
    );
  };

  @override
  Future<PaginatedResult<Friendship>> fetchFriendships({
    int page = 1,
    int limit = FriendshipRemoteDataSource.maxPageSize,
  }) {
    calls.add('fetchFriendships($page, $limit)');
    return _run(onFetchFriendships, 'fetchFriendships')(page, limit);
  }

  @override
  Future<Friendship> sendRequest(String addresseeId) {
    calls.add('sendRequest($addresseeId)');
    return _run(onSendRequest, 'sendRequest')(addresseeId);
  }

  @override
  Future<Friendship> accept(String friendshipId) {
    calls.add('accept($friendshipId)');
    return _run(onAccept, 'accept')(friendshipId);
  }

  @override
  Future<Friendship> decline(String friendshipId) {
    calls.add('decline($friendshipId)');
    return _run(onDecline, 'decline')(friendshipId);
  }

  @override
  Future<Friendship> withdraw(String friendshipId) {
    calls.add('withdraw($friendshipId)');
    return _run(onWithdraw, 'withdraw')(friendshipId);
  }

  @override
  Future<void> remove(String friendshipId) {
    calls.add('remove($friendshipId)');
    return _run(onRemove, 'remove')(friendshipId);
  }

  static T _run<T extends Function>(T? handler, String name) =>
      handler ?? (throw StateError('$name was not scripted'));
}

/// One page holding [items]. [totalPages] defaults to the fewest that agree
/// with [hasMore].
PaginatedResult<T> pageOf<T>(
  List<T> items, {
  int page = 1,
  int limit = FriendshipRemoteDataSource.maxPageSize,
  int? total,
  int? totalPages,
  bool hasMore = false,
}) => PaginatedResult(
  items: items,
  meta: PaginationMeta(
    page: page,
    limit: limit,
    total: total ?? items.length,
    totalPages: totalPages ?? (hasMore ? page + 1 : page),
    hasMore: hasMore,
  ),
);

/// The API's refusal with [status].
FriendshipRefusedException refused(int status) =>
    FriendshipRefusedException('refused', statusCode: status);

/// No usable answer from the API.
FriendshipTransientException transient({int? status}) =>
    FriendshipTransientException('try later', statusCode: status);

/// A friendship row for tests, from [requester] to [addressee].
Friendship friendship(
  String id, {
  String requester = me,
  String addressee = 'u_other',
  FriendshipStatus status = FriendshipStatus.pending,
}) => Friendship(
  id: id,
  requester: UserSummary(id: requester, username: requester),
  addressee: UserSummary(id: addressee, username: addressee),
  status: status,
  createdAt: DateTime.utc(2026, 12),
  updatedAt: DateTime.utc(2026, 12),
);
