/// What the invite sources share: the household's own routes and the party
/// routes ask for a page the same way, and the server refuses them the same
/// way (#455, #1118).
library;

import 'package:dio_network/src/network/api_error_envelope.dart';
import 'package:dio_network/src/network/remote_failure.dart';
import 'package:dio_network/src/network/request_guards.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// The query for one page of an invite list, narrowed to [status] when one
/// is given.
///
/// Throws [ArgumentError] for a page the server would reject, and for a
/// [status] of [HouseholdInviteStatus.unknown], which has no wire name. The
/// invite lists share one `limit` ceiling, [maxInvitePageSize].
Map<String, Object> invitePageQuery({
  required int page,
  required int limit,
  HouseholdInviteStatus? status,
}) {
  checkPage(
    page: page,
    limit: limit,
    maxSize: maxInvitePageSize,
    maxDepth: serverMaxPageDepth,
  );
  if (status == HouseholdInviteStatus.unknown) {
    throw ArgumentError.value(status, 'status', 'has no wire name');
  }
  return {'page': page, 'limit': limit, 'status': ?status?.toWire()};
}

/// The backend's `limit` ceiling on every invite list, the household's own
/// list included.
const int maxInvitePageSize = PartyInviteRemoteDataSource.maxPageSize;

/// 4xx statuses the API answers an invite request with, when it carries the
/// envelope. 404 is apart, because it depends on the route: see
/// [InviteFailures.rowRoute].
const Set<int> inviteRefusalStatuses = {400, 402, 403, 409, 410};

/// The limit a 402 hit, or null for any other refusal, or a 402 whose body
/// does not say.
InviteQuota? inviteRefusalQuota(RemoteRefusal refusal) {
  if (refusal.status != 402) return null;
  final resource = apiErrorField(refusal.body, 'resource');
  final scope = apiErrorField(refusal.body, 'scope');
  if (resource == null || scope == null) return null;
  return InviteQuota(resource: resource, scope: scope);
}

/// How an invite source builds its failures for the shared classifier.
///
/// The two sources differ only in their exception types, so each passes its
/// own constructors, and [refusedAs] to build its refusal.
final class InviteFailures<E extends Exception> extends RemoteFailureFamily<E> {
  const InviteFailures({
    required super.transient,
    required super.permanent,
    required this.refusedAs,
    this.rowRoute = false,
  });

  /// Builds the source's refusal from one this family claims.
  final E Function(RemoteRefusal refusal) refusedAs;

  /// Whether the path names one invite or one household, which is what lets
  /// an application 404 mean that it is gone.
  final bool rowRoute;

  /// Every answer here is a conclusion about the caller or about a row, and
  /// only the application's own envelope licenses one, so a refusal needs
  /// [RemoteRefusal.fromApi]. The set is [inviteRefusalStatuses], plus a 404
  /// on a [rowRoute]: Nest answers an unregistered route with the same
  /// envelope, so only a route naming an invite or a household can read it as
  /// "gone". Any other 404 takes the shared default, transient.
  @override
  E? refused(RemoteRefusal refusal) {
    final status = refusal.status;
    if (!refusal.fromApi) return null;
    if (!inviteRefusalStatuses.contains(status) &&
        !(status == 404 && rowRoute)) {
      return null;
    }
    return refusedAs(refusal);
  }
}
