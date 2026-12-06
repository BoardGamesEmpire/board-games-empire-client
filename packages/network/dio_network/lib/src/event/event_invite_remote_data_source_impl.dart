import 'package:dio/dio.dart';
import 'package:dio_network/src/invite/invite_requests.dart';
import 'package:dio_network/src/invite/party_invite_json.dart';
import 'package:dio_network/src/network/api_error_envelope.dart';
import 'package:dio_network/src/network/json_reads.dart';
import 'package:dio_network/src/network/remote_failure.dart';
import 'package:dio_network/src/network/request_guards.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// [EventInviteRemoteDataSource] over a **per-server** Dio instance (#1119).
///
/// Built as `PartyInviteRemoteDataSourceImpl` is: the body is asked for as a
/// `String` with the response type pinned on every request, and
/// `sendForParsed` decodes and classifies it. It pages and refuses through
/// the same helpers, in `invite_requests.dart`. It does not build or own its
/// Dio; the network installer constructs it from the per-server container.
///
/// Failure taxonomy per the [EventInviteRemoteDataSource] contract.
class EventInviteRemoteDataSourceImpl implements EventInviteRemoteDataSource {
  const EventInviteRemoteDataSourceImpl(this._dio);

  final Dio _dio;

  /// See `DataGatewayRemoteDataSourceImpl._plainBody`.
  static Options get _plainBody => Options(responseType: ResponseType.plain);

  /// The event's list: a list's 404 never says a row is gone, so it is not a
  /// row route. A deleted event and a server without the route (these
  /// routes are new, #742) cannot be told apart, as for a household's list.
  static const _listFailures = InviteFailures<InviteRemoteException>(
    transient: InviteTransientException.new,
    permanent: InvitePermanentException.new,
    refusedAs: _refused,
  );

  /// A route that sends or revokes one invite to an event, where an
  /// enveloped 404 says the event, the user or the invite is gone, as for a
  /// household's send.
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
  Future<PartyInvite> send(String eventId, EventInviteDraft draft) {
    checkPathId(eventId, name: 'eventId');
    return sendForParsed(
      () => _dio.post<String>(
        _invites(eventId),
        options: _plainBody,
        data: {
          'userId': draft.userId,
          if (draft.role != EventRole.participant) 'role': draft.role.toWire(),
          'message': ?draft.message,
        },
      ),
      action: 'Event invite send',
      family: _rowFailures,
      map: (body) => _invite(body, eventId),
    );
  }

  @override
  Future<PaginatedResult<PartyInvite>> fetchEventInvites(
    String eventId, {
    HouseholdInviteStatus? status,
    int page = 1,
    int limit = EventInviteRemoteDataSource.defaultPageSize,
  }) {
    checkPathId(eventId, name: 'eventId');
    final query = invitePageQuery(page: page, limit: limit, status: status);
    return sendForParsed(
      () => _dio.get<String>(
        _invites(eventId),
        options: _plainBody,
        queryParameters: query,
      ),
      action: 'Event invites',
      family: _listFailures,
      map: (body) => PaginatedResult.fromEnvelope(
        body,
        key: 'invites',
        item: (json) => mapPartyInvite(json, eventId: eventId),
      ),
    );
  }

  @override
  Future<PartyInvite> revoke(String eventId, String inviteId) {
    checkPathId(eventId, name: 'eventId');
    checkPathId(inviteId, name: 'inviteId');
    return sendForParsed(
      () => _dio.post<String>(
        '${_invites(eventId)}/${Uri.encodeComponent(inviteId)}/revoke',
        options: _plainBody,
      ),
      action: 'Event invite revoke',
      family: _rowFailures,
      map: (body) => _invite(body, eventId),
    );
  }

  static String _invites(String eventId) =>
      '/api/events/${Uri.encodeComponent(eventId)}/invites';

  /// The invite of a `{ message, invite }` answer, under [eventId]: the
  /// event routes leave the row's `event` out.
  static PartyInvite _invite(Map<String, dynamic> body, String eventId) =>
      mapPartyInvite(requireObject(body['invite'], 'invite'), eventId: eventId);
}
