import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// A [UserRemoteDataSource] whose search the test scripts, for Find people
/// (#1212). The user_search, household and events packages keep their own:
/// `bge_test_support`, where shared test code lives, does not depend on
/// `network_interface`, which this implements.
///
/// [searchUsers] records its call in [calls] and then runs [onSearchUsers].
/// An unscripted call throws [StateError], so a test can't pass by reaching a
/// route it never meant to.
class FakeUserRemote implements UserRemoteDataSource {
  final List<String> calls = [];

  Future<PaginatedResult<UserSummary>> Function(String query)? onSearchUsers;

  @override
  Future<PaginatedResult<UserSummary>> searchUsers(
    String query, {
    int page = 1,
    int limit = UserRemoteDataSource.maxSearchPageSize,
  }) {
    calls.add('searchUsers($query)');
    final handler =
        onSearchUsers ?? (throw StateError('searchUsers was not scripted'));
    return handler(query);
  }

  @override
  Future<Map<ResourceType, ResourceAccess>> fetchAccess(
    Set<ResourceType> resourceTypes,
  ) {
    calls.add('fetchAccess');
    throw StateError('fetchAccess is not something Find people asks');
  }
}

/// A search's answer: [users], the first page of [total] matches, which is
/// [users]' length unless a test says more matched than the page holds.
PaginatedResult<UserSummary> found(List<UserSummary> users, {int? total}) {
  final matched = total ?? users.length;
  const limit = UserRemoteDataSource.maxSearchPageSize;
  return PaginatedResult(
    items: users,
    meta: PaginationMeta(
      page: 1,
      limit: limit,
      total: matched,
      totalPages: matched == 0 ? 1 : (matched / limit).ceil(),
      hasMore: matched > users.length,
    ),
  );
}
