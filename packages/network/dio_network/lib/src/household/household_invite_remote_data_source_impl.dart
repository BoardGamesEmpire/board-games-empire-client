import 'package:dio/dio.dart';
import 'package:dio_network/src/invite/invite_requests.dart';
import 'package:dio_network/src/network/json_reads.dart';
import 'package:dio_network/src/network/remote_failure.dart';
import 'package:dio_network/src/network/request_guards.dart';
import 'package:dio_network/src/user/user_summary_json.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// [HouseholdInviteRemoteDataSource] over a **per-server** Dio instance
/// (#455).
///
/// The body is asked for as a `String` with the response type pinned on
/// every request, and `sendForJson` decodes it after the status is read and
/// classifies a failure through [InviteFailures], whose paging and refusal
/// rules it shares with `PartyInviteRemoteDataSourceImpl`. It does not build
/// or own its Dio; the network installer constructs it from the per-server
/// container.
///
/// Failure taxonomy per the [HouseholdInviteRemoteDataSource] contract.
class HouseholdInviteRemoteDataSourceImpl
    implements HouseholdInviteRemoteDataSource {
  const HouseholdInviteRemoteDataSourceImpl(this._dio);

  final Dio _dio;

  /// See `DataGatewayRemoteDataSourceImpl._plainBody`.
  static Options get _plainBody => Options(responseType: ResponseType.plain);

  /// The household list, the inbox and the sent list: a list's 404 never
  /// says a row is gone, so none is a row route; the household's list
  /// included, for the reason on [fetchHouseholdInvites].
  static const _listFailures = InviteFailures<HouseholdInviteRemoteException>(
    transient: HouseholdInviteTransientException.new,
    permanent: HouseholdInvitePermanentException.new,
    refusedAs: _refused,
  );

  /// A route naming one invite or one household, where an enveloped 404
  /// says it is gone.
  static const _rowFailures = InviteFailures<HouseholdInviteRemoteException>(
    transient: HouseholdInviteTransientException.new,
    permanent: HouseholdInvitePermanentException.new,
    refusedAs: _refused,
    rowRoute: true,
  );

  static HouseholdInviteRemoteException _refused(RemoteRefusal refusal) =>
      HouseholdInviteRefusedException(
        refusal.message,
        statusCode: refusal.status,
        cause: refusal.cause,
        quota: inviteRefusalQuota(refusal),
      );

  @override
  Future<HouseholdInvite> send(
    String householdId,
    HouseholdInviteDraft draft,
  ) async {
    checkPathId(householdId, name: 'householdId');

    const action = 'Household invite send';
    return sendForParsed(
      () => _dio.post<String>(
        _householdInvites(householdId),
        options: _plainBody,
        data: {
          ...switch (draft.invitee) {
            InviteeUser(:final userId) => {'inviteeId': userId},
            InviteeEmail(:final email) => {'inviteeEmail': email},
          },
          'inviteeName': ?draft.inviteeName,
          'role': draft.role.toWire(),
          'message': ?draft.message,
        },
      ),
      action: action,
      // An enveloped 404 here is the server saying the household is gone or
      // the user picked has no account. A server without the route answers
      // the same way, but the list on the screen before this one would have
      // failed first.
      family: _rowFailures,
      map: (body) => _mapInvite(requireObject(body['invite'], 'invite')),
    );
  }

  @override
  Future<PaginatedResult<HouseholdInvite>> fetchHouseholdInvites(
    String householdId, {
    HouseholdInviteStatus? status,
    int page = 1,
    int limit = HouseholdInviteRemoteDataSource.defaultPageSize,
  }) async {
    checkPathId(householdId, name: 'householdId');
    // A deleted household and a server without the route both answer an
    // enveloped 404 here, and they cannot be told apart. See the contract.
    return _fetchPage(
      _householdInvites(householdId),
      action: 'Household invite list',
      status: status,
      page: page,
      limit: limit,
    );
  }

  @override
  Future<PaginatedResult<HouseholdInvite>> fetchInbox({
    int page = 1,
    int limit = HouseholdInviteRemoteDataSource.defaultPageSize,
  }) => _fetchPage(
    '/api/invites',
    action: 'Invite inbox',
    page: page,
    limit: limit,
  );

  @override
  Future<PaginatedResult<HouseholdInvite>> fetchSent({
    HouseholdInviteStatus? status,
    int page = 1,
    int limit = HouseholdInviteRemoteDataSource.defaultPageSize,
  }) => _fetchPage(
    '/api/invites/sent',
    action: 'Sent invites',
    status: status,
    page: page,
    limit: limit,
  );

  /// Reads one page of invites from the list at [path], narrowed to
  /// [status] when one is given.
  Future<PaginatedResult<HouseholdInvite>> _fetchPage(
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
        item: _mapInvite,
      ),
    );
  }

  @override
  Future<AcceptedHouseholdInvite> accept(String inviteId) async {
    checkPathId(inviteId, name: 'inviteId');

    const action = 'Household invite accept';
    return sendForParsed(
      () =>
          _dio.post<String>('${_invite(inviteId)}/accept', options: _plainBody),
      action: action,
      family: _rowFailures,
      map: (body) {
        final member = requireObject(body['member'], 'member');
        return (
          invite: _mapInvite(requireObject(body['invite'], 'invite')),
          householdId: member['householdId'] as String,
        );
      },
    );
  }

  @override
  Future<HouseholdInvite> decline(String inviteId) async {
    checkPathId(inviteId, name: 'inviteId');
    return _change('${_invite(inviteId)}/decline', 'Household invite decline');
  }

  @override
  Future<HouseholdInvite> withdraw(String inviteId) async {
    checkPathId(inviteId, name: 'inviteId');
    return _change(
      '${_invite(inviteId)}/withdraw',
      'Household invite withdraw',
    );
  }

  @override
  Future<HouseholdInvite> revoke(String householdId, String inviteId) async {
    checkPathId(householdId, name: 'householdId');
    checkPathId(inviteId, name: 'inviteId');
    return _change(
      '${_householdInvites(householdId)}/'
          '${Uri.encodeComponent(inviteId)}/revoke',
      'Household invite revoke',
    );
  }

  @override
  Future<HouseholdInvite> approve(String householdId, String inviteId) async {
    checkPathId(householdId, name: 'householdId');
    checkPathId(inviteId, name: 'inviteId');
    return _change(
      '${_householdInvites(householdId)}/'
          '${Uri.encodeComponent(inviteId)}/approve',
      'Household invite approve',
    );
  }

  static String _householdInvites(String householdId) =>
      '/api/households/${Uri.encodeComponent(householdId)}/invites';

  static String _invite(String inviteId) =>
      '/api/invites/${Uri.encodeComponent(inviteId)}';

  /// A POST to [path] answered by `{ message, invite }`.
  Future<HouseholdInvite> _change(String path, String action) async {
    return sendForParsed(
      () => _dio.post<String>(path, options: _plainBody),
      action: action,
      family: _rowFailures,
      map: (body) => _mapInvite(requireObject(body['invite'], 'invite')),
    );
  }

  // ── Mapping ─────────────────────────────────────────────────────────

  /// Maps a server invite row to [HouseholdInvite], field by field.
  ///
  /// Explicit rather than generated, so the mapping reads only what the
  /// model holds. `inviteeEmail` and `message` are absent from some rows;
  /// `household` is present only on inbox and sent rows.
  static HouseholdInvite _mapInvite(Map<String, dynamic> json) {
    final role = json['role'] as Map<String, dynamic>?;
    final household = json['household'] as Map<String, dynamic>?;
    return HouseholdInvite(
      id: json['id'] as String,
      status: HouseholdInviteStatus.fromWire(json['status'] as String),
      inviter: userSummaryFromJson(json['inviter'] as Map<String, dynamic>),
      role: role == null
          ? null
          : HouseholdRole.fromWire(role['name'] as String),
      inviteeName: json['inviteeName'] as String?,
      inviteeEmail: json['inviteeEmail'] as String?,
      message: json['message'] as String?,
      householdId: household?['id'] as String?,
      householdName: household?['name'] as String?,
      expiresAt: DateTime.parse(json['expiresAt'] as String),
      createdAt: DateTime.parse(json['createdAt'] as String),
    );
  }
}
