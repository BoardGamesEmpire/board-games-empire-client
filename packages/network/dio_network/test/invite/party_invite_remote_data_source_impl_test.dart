import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// An invite row as the backend's party shape renders it. A listed row adds
/// its `household` or `event` through [extra]; a single invite's answer has
/// neither.
Map<String, dynamic> _row({
  String id = 'i_1',
  String type = 'Event',
  String status = 'Pending',
  String roleName = 'EventParticipant',
  Map<String, dynamic> extra = const {},
}) => {
  'id': id,
  'status': status,
  'type': type,
  'inviteeName': 'Ana',
  'inviteeEmail': null,
  'message': null,
  'expiresAt': '2026-12-10T10:00:00.000Z',
  'createdAt': '2026-12-03T10:00:00.000Z',
  'role': {'id': 'r_1', 'name': roleName},
  'inviter': {
    'id': 'u_1',
    'username': 'bo',
    'profile': {'avatarUrl': null, 'displayName': 'Bo B'},
  },
  ...extra,
};

String _list(List<Map<String, dynamic>> rows) => jsonEncode({
  'invites': rows,
  'pagination': {
    'page': 1,
    'limit': 25,
    'total': rows.length,
    'totalPages': 1,
    'hasMore': false,
  },
});

String _single(Map<String, dynamic> row) =>
    jsonEncode({'message': 'translated', 'invite': row});

/// Nest's rendering of an `HttpException` carrying a message.
String _envelope(int status, [Map<String, dynamic> extra = const {}]) =>
    jsonEncode({
      'statusCode': status,
      'message': 'translated',
      'error': 'Error',
      ...extra,
    });

typedef _Sent = ({String method, String path, Map<String, dynamic> query});

/// Answers every request with one canned response, and records what it was
/// sent.
class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter(this.body, this.status);

  final String body;
  final int status;
  final List<_Sent> sent = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    sent.add((
      method: options.method,
      path: options.path,
      query: options.queryParameters,
    ));
    return ResponseBody.fromString(
      body,
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// Fails every request at the transport, with no response.
class _UnreachableAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => throw DioException.connectionError(
    requestOptions: options,
    reason: 'offline',
  );

  @override
  void close({bool force = false}) {}
}

const _eventContext = EventInviteContext(
  eventId: 'e1',
  eventTitle: 'Game night',
  role: EventRole.participant,
);

void main() {
  late _RecordingAdapter adapter;

  PartyInviteRemoteDataSource answering(String body, {int status = 200}) {
    adapter = _RecordingAdapter(body, status);
    final dio = Dio(BaseOptions(validateStatus: (_) => true))
      ..httpClientAdapter = adapter;
    return PartyInviteRemoteDataSourceImpl(dio);
  }

  group('fetchInbox', () {
    test('reads a page of rows of every kind', () async {
      final remote = answering(
        _list([
          _row(
            extra: {
              'event': {'id': 'e1', 'title': 'Game night'},
              'household': null,
            },
          ),
          _row(
            id: 'i_2',
            type: 'Household',
            roleName: 'HouseholdMember',
            extra: {
              'household': {'id': 'h1', 'name': 'The Burrow'},
              'event': null,
            },
          ),
          _row(id: 'i_3', type: 'System'),
        ]),
      );

      final page = await remote.fetchInbox();

      expect(adapter.sent.single.method, 'GET');
      expect(adapter.sent.single.path, '/api/invites');
      expect(adapter.sent.single.query, {'page': 1, 'limit': 25});
      expect(page.items.map((invite) => invite.context), [
        _eventContext,
        const HouseholdInviteContext(
          householdId: 'h1',
          householdName: 'The Burrow',
          role: HouseholdRole.householdMember,
        ),
        const UnknownInviteContext(type: 'System'),
      ]);
      expect(page.meta.hasMore, isFalse);
    });

    test('an enveloped 404 from the inbox is transient', () {
      final remote = answering(_envelope(404), status: 404);

      expect(
        remote.fetchInbox(),
        throwsA(
          isA<InviteTransientException>().having(
            (e) => e.statusCode,
            'statusCode',
            404,
          ),
        ),
      );
    });

    test('refuses a limit over 100 before any request', () {
      final remote = answering(_list([]));

      expect(() => remote.fetchInbox(limit: 101), throwsArgumentError);
      expect(adapter.sent, isEmpty);
    });
  });

  group('fetchSent', () {
    test('fetchSent sends status as its wire name', () async {
      final remote = answering(_list([]));

      await remote.fetchSent(
        status: HouseholdInviteStatus.awaitingApproval,
        page: 2,
      );

      expect(adapter.sent.single.path, '/api/invites/sent');
      expect(adapter.sent.single.query, {
        'page': 2,
        'limit': 25,
        'status': 'AwaitingApproval',
      });
    });

    test('sends no status unless one is given', () async {
      final remote = answering(_list([]));

      await remote.fetchSent();

      expect(adapter.sent.single.query, {'page': 1, 'limit': 25});
    });

    test('refuses a status filter of unknown before any request', () {
      final remote = answering(_list([]));

      expect(
        () => remote.fetchSent(status: HouseholdInviteStatus.unknown),
        throwsArgumentError,
      );
      expect(adapter.sent, isEmpty);
    });
  });

  group('accept', () {
    test('accept of an event invite answers JoinedEvent with '
        'attendee.eventId', () async {
      final remote = answering(
        jsonEncode({
          'message': 'translated',
          'type': 'Event',
          'invite': _row(status: 'Accepted'),
          'attendee': {'id': 'a_1', 'eventId': 'e1', 'status': 'Attending'},
        }),
      );

      final acceptance = await remote.accept('i_1');

      expect(adapter.sent.single.method, 'POST');
      expect(adapter.sent.single.path, '/api/invites/i_1/accept');
      expect(acceptance, isA<JoinedEvent>());
      final joined = acceptance as JoinedEvent;
      expect(joined.eventId, 'e1');
      expect(joined.invite.status, HouseholdInviteStatus.accepted);
      expect(
        joined.invite.context,
        const EventInviteContext(eventId: 'e1', role: EventRole.participant),
      );
    });

    test('accept of a household invite answers JoinedHousehold with '
        'member.householdId', () async {
      final remote = answering(
        jsonEncode({
          'message': 'translated',
          'type': 'Household',
          'invite': _row(
            type: 'Household',
            status: 'Accepted',
            roleName: 'HouseholdMember',
          ),
          'member': {'id': 'm_1', 'householdId': 'h1'},
        }),
      );

      final acceptance = await remote.accept('i_1');

      expect(acceptance, isA<JoinedHousehold>());
      final joined = acceptance as JoinedHousehold;
      expect(joined.householdId, 'h1');
      expect(
        joined.invite.context,
        const HouseholdInviteContext(
          householdId: 'h1',
          role: HouseholdRole.householdMember,
        ),
      );
    });

    test("an accept answer with no top-level type reads the invite's type "
        '(a server older than backend #1529)', () async {
      final remote = answering(
        jsonEncode({
          'message': 'translated',
          'invite': _row(status: 'Accepted'),
          'attendee': {'id': 'a_1', 'eventId': 'e1', 'status': 'Attending'},
        }),
      );

      final acceptance = await remote.accept('i_1');

      expect(acceptance, isA<JoinedEvent>());
      expect((acceptance as JoinedEvent).eventId, 'e1');
    });

    test('a household accept answer with no top-level type reads the '
        "invite's type", () async {
      final remote = answering(
        jsonEncode({
          'message': 'translated',
          'invite': _row(
            type: 'Household',
            status: 'Accepted',
            roleName: 'HouseholdMember',
          ),
          'member': {'id': 'm_1', 'householdId': 'h1'},
        }),
      );

      final acceptance = await remote.accept('i_1');

      expect(acceptance, isA<JoinedHousehold>());
      expect((acceptance as JoinedHousehold).householdId, 'h1');
    });

    test('an accept answer without its attendee is permanent', () {
      final remote = answering(
        jsonEncode({
          'message': 'translated',
          'type': 'Event',
          'invite': _row(status: 'Accepted'),
        }),
      );

      expect(remote.accept('i_1'), throwsA(isA<InvitePermanentException>()));
    });

    test('an accept answer of a type this client does not know is '
        'permanent', () {
      final remote = answering(
        jsonEncode({
          'message': 'translated',
          'type': 'Campaign',
          'invite': _row(type: 'Campaign', status: 'Accepted'),
        }),
      );

      expect(remote.accept('i_1'), throwsA(isA<InvitePermanentException>()));
    });
  });

  group('decline and withdraw', () {
    test('decline posts to the invite and keeps the context given', () async {
      final remote = answering(_single(_row(status: 'Declined')));

      final invite = await remote.decline('i_1', context: _eventContext);

      expect(adapter.sent.single.method, 'POST');
      expect(adapter.sent.single.path, '/api/invites/i_1/decline');
      expect(invite.status, HouseholdInviteStatus.declined);
      expect(invite.context, _eventContext);
    });

    test('withdraw posts to the invite and keeps the context given', () async {
      const household = HouseholdInviteContext(
        householdId: 'h1',
        householdName: 'The Burrow',
        role: HouseholdRole.householdGuest,
      );
      final remote = answering(
        _single(_row(type: 'Household', status: 'Withdrawn')),
      );

      final invite = await remote.withdraw('i_1', context: household);

      expect(adapter.sent.single.path, '/api/invites/i_1/withdraw');
      expect(invite.status, HouseholdInviteStatus.withdrawn);
      expect(invite.context, household);
    });

    test('encodes the invite id into the path', () async {
      final remote = answering(_single(_row(status: 'Declined')));

      await remote.decline('a/b', context: _eventContext);

      expect(adapter.sent.single.path, '/api/invites/a%2Fb/decline');
    });

    test('refuses an empty invite id before any request', () {
      final remote = answering(_single(_row()));

      expect(
        () => remote.withdraw('', context: _eventContext),
        throwsArgumentError,
      );
      expect(() => remote.accept('..'), throwsArgumentError);
      expect(adapter.sent, isEmpty);
    });
  });

  group('classification', () {
    test('a 402 carrying resource and scope is InviteRefusedException with '
        'its quota', () async {
      final remote = answering(
        _envelope(402, {
          'code': 'QUOTA_EXCEEDED',
          'resource': 'event_invite_daily_count',
          'scope': 'User',
        }),
        status: 402,
      );

      final error = await remote
          .accept('i_1')
          .then<Object?>(
            (_) => null,
            onError: (Object e) => e,
          );

      expect(error, isA<InviteRefusedException>());
      final refused = error! as InviteRefusedException;
      expect(refused.statusCode, 402);
      expect(refused.code, 'QUOTA_EXCEEDED');
      expect(refused.quota?.resource, 'event_invite_daily_count');
      expect(refused.quota?.scope, 'User');
    });

    test('a 403 carrying code MEMBER_INVITES_OFF keeps the code', () {
      final remote = answering(
        _envelope(403, {'code': 'MEMBER_INVITES_OFF'}),
        status: 403,
      );

      expect(
        remote.withdraw('i_1', context: _eventContext),
        throwsA(
          isA<InviteRefusedException>()
              .having((e) => e.statusCode, 'statusCode', 403)
              .having((e) => e.code, 'code', 'MEMBER_INVITES_OFF')
              .having((e) => e.quota, 'quota', isNull),
        ),
      );
    });

    for (final status in [400, 409, 410]) {
      test('an enveloped $status is a refusal', () {
        final remote = answering(_envelope(status), status: status);

        expect(
          remote.decline('i_1', context: _eventContext),
          throwsA(
            isA<InviteRefusedException>()
                .having((e) => e.statusCode, 'statusCode', status)
                .having((e) => e.code, 'code', isNull)
                .having((e) => e.state, 'state', isNull),
          ),
        );
      });
    }

    test('a 409 carrying code INVITE_NOT_OUTSTANDING keeps its state', () {
      final remote = answering(
        _envelope(409, {'code': 'INVITE_NOT_OUTSTANDING', 'state': 'Expired'}),
        status: 409,
      );

      expect(
        remote.accept('i_1'),
        throwsA(
          isA<InviteRefusedException>()
              .having((e) => e.statusCode, 'statusCode', 409)
              .having((e) => e.code, 'code', 'INVITE_NOT_OUTSTANDING')
              .having((e) => e.state, 'state', 'Expired'),
        ),
      );
    });

    test('an enveloped 404 from a route naming an invite is a refusal', () {
      final remote = answering(_envelope(404), status: 404);

      expect(
        remote.accept('i_1'),
        throwsA(
          isA<InviteRefusedException>().having(
            (e) => e.statusCode,
            'statusCode',
            404,
          ),
        ),
      );
    });

    test('a 403 without the envelope is transient', () {
      final remote = answering('<html>blocked</html>', status: 403);

      expect(remote.accept('i_1'), throwsA(isA<InviteTransientException>()));
    });

    test('a 401 is transient', () {
      final remote = answering(_envelope(401), status: 401);

      expect(remote.fetchInbox(), throwsA(isA<InviteTransientException>()));
    });

    test('no response at all is transient', () {
      final dio = Dio()..httpClientAdapter = _UnreachableAdapter();
      final remote = PartyInviteRemoteDataSourceImpl(dio);

      expect(
        remote.fetchSent(),
        throwsA(
          isA<InviteTransientException>().having(
            (e) => e.statusCode,
            'statusCode',
            isNull,
          ),
        ),
      );
    });

    test('another 4xx is permanent', () {
      final remote = answering(_envelope(422), status: 422);

      expect(remote.accept('i_1'), throwsA(isA<InvitePermanentException>()));
    });

    test('a 2xx that is not the contract is permanent', () {
      final remote = answering(jsonEncode({'nope': true}));

      expect(remote.fetchInbox(), throwsA(isA<InvitePermanentException>()));
    });
  });
}
