import 'package:dio/dio.dart';
import 'package:dio_network/src/invite/invite_requests.dart';
import 'package:dio_network/src/invite/party_invite_json.dart';
import 'package:dio_network/src/network/api_error_envelope.dart';
import 'package:dio_network/src/network/json_reads.dart';
import 'package:dio_network/src/network/remote_failure.dart';
import 'package:dio_network/src/network/request_guards.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// [PartyInviteRemoteDataSource] over a **per-server** Dio instance
/// (#1118).
///
/// Built as `HouseholdInviteRemoteDataSourceImpl` is: the body is asked for as
/// a `String` with the response type pinned on every request, and
/// `sendForParsed` decodes and classifies it. It pages and refuses through
/// the same helpers, in `invite_requests.dart`. It does not build or own its
/// Dio; the network installer constructs it from the per-server container.
///
/// Failure taxonomy per the [PartyInviteRemoteDataSource] contract.
class PartyInviteRemoteDataSourceImpl implements PartyInviteRemoteDataSource {
  const PartyInviteRemoteDataSourceImpl(this._dio);

  final Dio _dio;

  /// See `DataGatewayRemoteDataSourceImpl._plainBody`.
  static Options get _plainBody => Options(responseType: ResponseType.plain);

  /// The inbox and the sent list: a 404 there may be a server without the
  /// route, so it is never a refusal.
  static const _listFailures = InviteFailures<InviteRemoteException>(
    transient: InviteTransientException.new,
    permanent: InvitePermanentException.new,
    refusedAs: _refused,
  );

  /// A route naming one invite, where an enveloped 404 says it is gone.
  static const _rowFailures = InviteFailures<InviteRemoteException>(
    transient: InviteTransientException.new,
    permanent: InvitePermanentException.new,
    refusedAs: _refused,
    rowRoute: true,
  );

  static InviteRemoteException _refused(RemoteRefusal refusal) =>
      InviteRefusedException(
        refusal.message,
        statusCode: refusal.status,
        code: apiErrorField(refusal.body, 'code'),
        state: apiErrorField(refusal.body, 'state'),
        quota: inviteRefusalQuota(refusal),
        cause: refusal.cause,
      );

  @override
  Future<PaginatedResult<PartyInvite>> fetchInbox({
    int page = 1,
    int limit = PartyInviteRemoteDataSource.defaultPageSize,
  }) => _fetchPage(
    '/api/invites',
    action: 'Invite inbox',
    page: page,
    limit: limit,
  );

  @override
  Future<PaginatedResult<PartyInvite>> fetchSent({
    HouseholdInviteStatus? status,
    int page = 1,
    int limit = PartyInviteRemoteDataSource.defaultPageSize,
  }) => _fetchPage(
    '/api/invites/sent',
    action: 'Sent invites',
    status: status,
    page: page,
    limit: limit,
  );

  Future<PaginatedResult<PartyInvite>> _fetchPage(
    String path, {
    required String action,
    required int page,
    required int limit,
    HouseholdInviteStatus? status,
  }) async {
    final query = invitePageQuery(page: page, limit: limit, status: status);
    return sendForParsed(
      () => _dio.get<String>(path, options: _plainBody, queryParameters: query),
      action: action,
      family: _listFailures,
      map: (body) => PaginatedResult.fromEnvelope(
        body,
        key: 'invites',
        item: mapPartyInvite,
      ),
    );
  }

  /// The answer's top-level `type` says which context the accept joined,
  /// and that context's id is read from what the accept created. A server
  /// older than backend #1529 sends no top-level `type`, so the invite's own
  /// `type` stands in. A type this client does not know cannot say what was
  /// joined, and is permanent.
  @override
  Future<InviteAcceptance> accept(String inviteId) async {
    checkPathId(inviteId, name: 'inviteId');
    return sendForParsed(
      () =>
          _dio.post<String>('${_invite(inviteId)}/accept', options: _plainBody),
      action: 'Invite accept',
      family: _rowFailures,
      map: (body) {
        final invite = requireObject(body['invite'], 'invite');
        switch (body['type'] ?? invite['type']) {
          case 'Household':
            final member = requireObject(body['member'], 'member');
            final householdId = member['householdId'] as String;
            final accepted = mapPartyInvite(invite);
            final role = switch (accepted.context) {
              HouseholdInviteContext(:final role) => role,
              _ => null,
            };
            return JoinedHousehold(
              accepted.copyWith(
                context: HouseholdInviteContext(
                  householdId: householdId,
                  role: role,
                ),
              ),
              householdId,
            );
          case 'Event':
            final attendee = requireObject(body['attendee'], 'attendee');
            final eventId = attendee['eventId'] as String;
            return JoinedEvent(
              mapPartyInvite(invite, eventId: eventId),
              eventId,
            );
          case final type:
            throw FormatException('An accept of an unknown type: $type');
        }
      },
    );
  }

  @override
  Future<PartyInvite> decline(
    String inviteId, {
    required InviteContext context,
  }) async {
    checkPathId(inviteId, name: 'inviteId');
    return _change(
      '${_invite(inviteId)}/decline',
      'Invite decline',
      context: context,
    );
  }

  @override
  Future<PartyInvite> withdraw(
    String inviteId, {
    required InviteContext context,
  }) async {
    checkPathId(inviteId, name: 'inviteId');
    return _change(
      '${_invite(inviteId)}/withdraw',
      'Invite withdraw',
      context: context,
    );
  }

  static String _invite(String inviteId) =>
      '/api/invites/${Uri.encodeComponent(inviteId)}';

  /// A POST to [path] answered by `{ message, invite }`, whose invite leaves
  /// its context out, so it keeps [context].
  Future<PartyInvite> _change(
    String path,
    String action, {
    required InviteContext context,
  }) => sendForParsed(
    () => _dio.post<String>(path, options: _plainBody),
    action: action,
    family: _rowFailures,
    map: (body) => mapPartyInviteFields(
      requireObject(body['invite'], 'invite'),
      context: context,
    ),
  );
}
