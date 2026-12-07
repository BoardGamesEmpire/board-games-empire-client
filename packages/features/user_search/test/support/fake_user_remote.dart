import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// A [UserRemoteDataSource] whose answer the test scripts.
///
/// [searchUsers] records its call in [calls] and then runs [onSearchUsers].
/// An unscripted call throws [StateError], so a test can't pass by reaching a
/// route it never meant to.
class FakeUserRemote implements UserRemoteDataSource {
  final List<String> calls = [];

  Future<PaginatedResult<UserSummary>> Function(
    String query,
    int page,
    int limit,
  )?
  onSearchUsers;

  @override
  Future<PaginatedResult<UserSummary>> searchUsers(
    String query, {
    int page = 1,
    int limit = UserRemoteDataSource.maxSearchPageSize,
  }) {
    calls.add('searchUsers($query)');
    final handler =
        onSearchUsers ?? (throw StateError('searchUsers was not scripted'));
    return handler(query, page, limit);
  }

  Future<Map<ResourceType, ResourceAccess>> Function(
    Set<ResourceType> resourceTypes,
  )?
  onFetchAccess;

  @override
  Future<Map<ResourceType, ResourceAccess>> fetchAccess(
    Set<ResourceType> resourceTypes,
  ) {
    calls.add('fetchAccess');
    final handler =
        onFetchAccess ?? (throw StateError('fetchAccess was not scripted'));
    return handler(resourceTypes);
  }
}

/// One page holding [items]. [total] is how many the server says matched; it
/// is [items]'s length unless a test says more matched than this page holds.
PaginatedResult<T> pageOf<T>(List<T> items, {int? total}) => PaginatedResult(
  items: items,
  meta: PaginationMeta(
    page: 1,
    limit: UserRemoteDataSource.maxSearchPageSize,
    total: total ?? items.length,
    totalPages: 1,
    hasMore: (total ?? items.length) > items.length,
  ),
);

/// No usable answer from the API.
UserRemoteTransientException offline() =>
    const UserRemoteTransientException('offline');
