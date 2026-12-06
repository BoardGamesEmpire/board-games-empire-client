import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// An invite row as the backend's event invite routes render it: the row
/// carries `type` and the role offered, and no `event` object.
Map<String, dynamic> _row({
  String id = 'i_1',
  String status = 'Pending',
  String roleName = 'EventParticipant',
}) => {
  'id': id,
  'status': status,
  'type': 'Event',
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
};

String _list(List<Map<String, dynamic>> rows) => jsonEncode({
  'invites': rows,
  'pagination': {
    'page': 2,
    'limit': 25,
    'total': 30,
    'totalPages': 2,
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

typedef _Sent = ({
  String method,
  String path,
  Map<String, dynamic> query,
  Object? data,
});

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
      data: options.data,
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

void main() {
  late _RecordingAdapter adapter;

  EventInviteRemoteDataSource answering(String body, {int status = 200}) {
    adapter = _RecordingAdapter(body, status);
    final dio = Dio(BaseOptions(validateStatus: (_) => true))
      ..httpClientAdapter = adapter;
    return EventInviteRemoteDataSourceImpl(dio);
  }

  Future<Object?> failureOf(Future<Object?> call) =>
      call.then<Object?>((_) => null, onError: (Object e) => e);

  group('send', () {
    test('send posts userId, role and message, and maps the invite under '
        'the event', () async {
      final remote = answering(
        _single(_row(roleName: 'EventCoHost')),
        status: 201,
      );

      final invite = await remote.send(
        'e1',
        EventInviteDraft(
          userId: 'u1',
          role: EventRole.coHost,
          message: ' hi ',
        ),
      );

      expect(adapter.sent.single.method, 'POST');
      expect(adapter.sent.single.path, '/api/events/e1/invites');
      expect(adapter.sent.single.data, {
        'userId': 'u1',
        'role': 'EventCoHost',
        'message': 'hi',
      });
      expect(invite.id, 'i_1');
      expect(invite.status, HouseholdInviteStatus.pending);
      expect(
        invite.context,
        const EventInviteContext(eventId: 'e1', role: EventRole.coHost),
      );
    });

    test(
      'send leaves role and message out when participant and empty',
      () async {
        final remote = answering(_single(_row()), status: 201);

        await remote.send('e1', EventInviteDraft(userId: 'u1', message: '  '));

        expect(adapter.sent.single.data, {'userId': 'u1'});
      },
    );

    test('send encodes the event id into the path', () async {
      final remote = answering(_single(_row()), status: 201);

      await remote.send('a/b', EventInviteDraft(userId: 'u1'));

      expect(adapter.sent.single.path, '/api/events/a%2Fb/invites');
    });

    test('send refuses an empty event id before any request', () {
      final remote = answering(_single(_row()));

      expect(
        () => remote.send('', EventInviteDraft(userId: 'u1')),
        throwsArgumentError,
      );
      expect(adapter.sent, isEmpty);
    });

    test('a 403 coded MEMBER_INVITES_OFF is InviteRefusedException with '
        'that code', () async {
      final remote = answering(
        _envelope(403, {'code': InviteRefusedException.memberInvitesOff}),
        status: 403,
      );

      final error = await failureOf(
        remote.send('e1', EventInviteDraft(userId: 'u1')),
      );

      expect(error, isA<InviteRefusedException>());
      final refused = error! as InviteRefusedException;
      expect(refused.statusCode, 403);
      expect(refused.code, 'MEMBER_INVITES_OFF');
    });

    test('a 402 is InviteRefusedException with quota '
        'event_invite_daily_count', () async {
      final remote = answering(
        _envelope(402, {
          'code': InviteRefusedException.quotaExceeded,
          'resource': 'event_invite_daily_count',
          'scope': 'User',
        }),
        status: 402,
      );

      final error = await failureOf(
        remote.send('e1', EventInviteDraft(userId: 'u1')),
      );

      expect(error, isA<InviteRefusedException>());
      final refused = error! as InviteRefusedException;
      expect(refused.statusCode, 402);
      expect(refused.code, 'QUOTA_EXCEEDED');
      expect(refused.quota?.resource, 'event_invite_daily_count');
      expect(refused.quota?.scope, 'User');
    });

    test('an enveloped 404 is a refusal: the event is gone', () async {
      final remote = answering(_envelope(404), status: 404);

      final error = await failureOf(
        remote.send('e1', EventInviteDraft(userId: 'u1')),
      );

      expect(error, isA<InviteRefusedException>());
    });

    test('a 500 is transient', () {
      final remote = answering(_envelope(500), status: 500);

      expect(
        remote.send('e1', EventInviteDraft(userId: 'u1')),
        throwsA(isA<InviteTransientException>()),
      );
    });

    test('no response is transient', () {
      final remote = EventInviteRemoteDataSourceImpl(
        Dio()..httpClientAdapter = _UnreachableAdapter(),
      );

      expect(
        remote.send('e1', EventInviteDraft(userId: 'u1')),
        throwsA(isA<InviteTransientException>()),
      );
    });

    test('an answer without its invite is permanent', () {
      final remote = answering(jsonEncode({'message': 'x'}), status: 201);

      expect(
        remote.send('e1', EventInviteDraft(userId: 'u1')),
        throwsA(isA<InvitePermanentException>()),
      );
    });
  });

  group('fetchEventInvites', () {
    test('fetchEventInvites reads invites and pagination', () async {
      final remote = answering(
        _list([_row(), _row(id: 'i_2', roleName: 'EventOrganizer')]),
      );

      final page = await remote.fetchEventInvites('e1', page: 2);

      expect(adapter.sent.single.method, 'GET');
      expect(adapter.sent.single.path, '/api/events/e1/invites');
      expect(adapter.sent.single.query, {'page': 2, 'limit': 25});
      expect(page.items.map((invite) => invite.id), ['i_1', 'i_2']);
      expect(
        page.items.map((invite) => invite.context),
        [
          const EventInviteContext(
            eventId: 'e1',
            role: EventRole.participant,
          ),
          const EventInviteContext(eventId: 'e1', role: EventRole.organizer),
        ],
      );
      expect(page.meta.total, 30);
      expect(page.meta.hasMore, isFalse);
    });

    test('sends status as its wire name', () async {
      final remote = answering(_list([]));

      await remote.fetchEventInvites(
        'e1',
        status: HouseholdInviteStatus.revoked,
      );

      expect(adapter.sent.single.query, {
        'page': 1,
        'limit': 25,
        'status': 'Revoked',
      });
    });

    test('refuses a status of unknown, and a limit over 100, before any '
        'request', () {
      final remote = answering(_list([]));

      expect(
        () => remote.fetchEventInvites(
          'e1',
          status: HouseholdInviteStatus.unknown,
        ),
        throwsArgumentError,
      );
      expect(
        () => remote.fetchEventInvites('e1', limit: 101),
        throwsArgumentError,
      );
      expect(() => remote.fetchEventInvites(''), throwsArgumentError);
      expect(adapter.sent, isEmpty);
    });

    test('an enveloped 404 on the list is transient', () async {
      final remote = answering(_envelope(404), status: 404);

      final error = await failureOf(remote.fetchEventInvites('e1'));

      expect(error, isA<InviteTransientException>());
      expect((error! as InviteTransientException).statusCode, 404);
    });

    test('a 403 without the envelope is transient', () {
      final remote = answering('<html>no</html>', status: 403);

      expect(
        remote.fetchEventInvites('e1'),
        throwsA(isA<InviteTransientException>()),
      );
    });

    test('an enveloped 403 is a refusal', () {
      final remote = answering(_envelope(403), status: 403);

      expect(
        remote.fetchEventInvites('e1'),
        throwsA(isA<InviteRefusedException>()),
      );
    });
  });

  group('revoke', () {
    test('revoke posts to the invite and maps it under the event', () async {
      final remote = answering(_single(_row(status: 'Revoked')));

      final invite = await remote.revoke('e1', 'i_1');

      expect(adapter.sent.single.method, 'POST');
      expect(adapter.sent.single.path, '/api/events/e1/invites/i_1/revoke');
      expect(invite.status, HouseholdInviteStatus.revoked);
      expect(
        invite.context,
        const EventInviteContext(eventId: 'e1', role: EventRole.participant),
      );
    });

    test(
      'a 409 coded INVITE_NOT_OUTSTANDING on revoke keeps the code and state',
      () async {
        final remote = answering(
          _envelope(409, {
            'code': InviteRefusedException.inviteNotOutstanding,
            'state': 'Expired',
          }),
          status: 409,
        );

        final error = await failureOf(remote.revoke('e1', 'i_1'));

        expect(error, isA<InviteRefusedException>());
        final refused = error! as InviteRefusedException;
        expect(refused.statusCode, 409);
        expect(refused.code, 'INVITE_NOT_OUTSTANDING');
        expect(refused.state, 'Expired');
      },
    );

    test(
      'an enveloped 404 on revoke is a refusal: the invite is gone',
      () async {
        final remote = answering(_envelope(404), status: 404);

        final error = await failureOf(remote.revoke('e1', 'i_1'));

        expect(error, isA<InviteRefusedException>());
        expect((error! as InviteRefusedException).statusCode, 404);
      },
    );

    test('encodes both ids into the path, and refuses an empty one', () async {
      final remote = answering(_single(_row(status: 'Revoked')));

      await remote.revoke('a/b', 'c/d');

      expect(
        adapter.sent.single.path,
        '/api/events/a%2Fb/invites/c%2Fd/revoke',
      );
      adapter.sent.clear();
      expect(() => remote.revoke('e1', ''), throwsArgumentError);
      expect(() => remote.revoke('', 'i_1'), throwsArgumentError);
      expect(adapter.sent, isEmpty);
    });
  });
}
