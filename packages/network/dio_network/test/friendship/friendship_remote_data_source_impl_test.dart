import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// A friendship row as the backend's friendship select renders it.
Map<String, dynamic> _row({
  String id = 'f_1',
  String status = 'Pending',
  String? message,
  String? respondedAt,
  Object? addresseeProfile = const {'avatarUrl': null, 'displayName': 'Cy C'},
}) => {
  'id': id,
  'requesterId': 'u_1',
  'addresseeId': 'u_2',
  'status': status,
  'message': message,
  'respondedAt': respondedAt,
  'createdAt': '2026-12-01T10:00:00.000Z',
  'updatedAt': '2026-12-02T10:00:00.000Z',
  'requester': {
    'id': 'u_1',
    'username': 'bo',
    'profile': {'avatarUrl': 'https://x/a.png', 'displayName': 'Bo B'},
  },
  'addressee': {'id': 'u_2', 'username': 'cy', 'profile': addresseeProfile},
};

String _list(
  List<Map<String, dynamic>> rows, {
  int total = 2,
  bool hasMore = false,
}) => jsonEncode({
  'friendships': rows,
  'pagination': {
    'page': 1,
    'limit': 100,
    'total': total,
    'totalPages': 1,
    'hasMore': hasMore,
  },
});

String _single(Map<String, dynamic> row) =>
    jsonEncode({'message': 'translated', 'friendship': row});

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
  Object? body,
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
    Object? requestBody;
    if (requestStream != null) {
      final bytes = await requestStream.expand((chunk) => chunk).toList();
      requestBody = jsonDecode(utf8.decode(bytes));
    }
    sent.add((
      method: options.method,
      path: options.path,
      query: options.queryParameters,
      body: requestBody,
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

  FriendshipRemoteDataSource answering(String body, {int status = 200}) {
    adapter = _RecordingAdapter(body, status);
    final dio = Dio(BaseOptions(validateStatus: (_) => true))
      ..httpClientAdapter = adapter;
    return FriendshipRemoteDataSourceImpl(dio);
  }

  group('fetchFriendships', () {
    test('asks for the largest page by default', () async {
      final remote = answering(_list([_row()], total: 1));

      await remote.fetchFriendships();

      expect(adapter.sent.single.method, 'GET');
      expect(adapter.sent.single.path, '/api/friendships');
      expect(adapter.sent.single.query, {'page': 1, 'limit': 100});
    });

    test('maps a row, with both participants', () async {
      final remote = answering(
        _list([
          _row(
            status: 'Accepted',
            message: 'Hi',
            respondedAt: '2026-12-03T10:00:00.000Z',
          ),
        ], total: 1),
      );

      final page = await remote.fetchFriendships();

      final friendship = page.items.single;
      expect(friendship.id, 'f_1');
      expect(friendship.status, FriendshipStatus.accepted);
      expect(friendship.message, 'Hi');
      expect(friendship.respondedAt, DateTime.utc(2026, 12, 3, 10));
      expect(friendship.createdAt, DateTime.utc(2026, 12, 1, 10));
      expect(friendship.updatedAt, DateTime.utc(2026, 12, 2, 10));
      expect(
        friendship.requester,
        const UserSummary(id: 'u_1', username: 'bo', displayName: 'Bo B'),
      );
      expect(
        friendship.addressee,
        const UserSummary(id: 'u_2', username: 'cy', displayName: 'Cy C'),
      );
    });

    test('keeps an unanswered row with no message or response time', () async {
      final remote = answering(_list([_row(addresseeProfile: null)], total: 1));

      final friendship = (await remote.fetchFriendships()).items.single;

      expect(friendship.status, FriendshipStatus.pending);
      expect(friendship.message, isNull);
      expect(friendship.respondedAt, isNull);
      expect(friendship.addressee.displayName, isNull);
    });

    test('reads the paging', () async {
      final remote = answering(
        _list([_row(), _row(id: 'f_2')], total: 7, hasMore: true),
      );

      final page = await remote.fetchFriendships();

      expect(page.items, hasLength(2));
      expect(page.meta.total, 7);
      expect(page.meta.hasMore, isTrue);
    });
  });

  group('sendRequest', () {
    test('posts the addressee and returns the friendship from a 201', () async {
      final remote = answering(_single(_row()), status: 201);

      final friendship = await remote.sendRequest('u_2');

      expect(adapter.sent.single.method, 'POST');
      expect(adapter.sent.single.path, '/api/friendships');
      expect(adapter.sent.single.body, {'addresseeId': 'u_2'});
      expect(friendship.id, 'f_1');
      expect(friendship.status, FriendshipStatus.pending);
      expect(friendship.addressee.id, 'u_2');
    });
  });

  group('answers and actions', () {
    final actions =
        <
          String,
          (
            String,
            FriendshipStatus,
            Future<Friendship> Function(FriendshipRemoteDataSource),
          )
        >{
          'accept': (
            'Accepted',
            FriendshipStatus.accepted,
            (r) => r.accept('f_1'),
          ),
          'decline': (
            'Declined',
            FriendshipStatus.declined,
            (r) => r.decline('f_1'),
          ),
          'withdraw': (
            'Withdrawn',
            FriendshipStatus.withdrawn,
            (r) => r.withdraw('f_1'),
          ),
        };
    for (final MapEntry(key: name, value: (wire, status, call))
        in actions.entries) {
      test('$name patches the status $wire and maps the answer', () async {
        final remote = answering(_single(_row(status: wire)));

        final friendship = await call(remote);

        expect(adapter.sent.single.method, 'PATCH');
        expect(adapter.sent.single.path, '/api/friendships/f_1');
        expect(adapter.sent.single.body, {'status': wire});
        expect(friendship.status, status);
      });
    }

    test('remove deletes the row and completes on a message', () async {
      final remote = answering(jsonEncode({'message': 'translated'}));

      await remote.remove('f_1');

      expect(adapter.sent.single.method, 'DELETE');
      expect(adapter.sent.single.path, '/api/friendships/f_1');
      expect(adapter.sent.single.body, isNull);
    });
  });

  group('path ids', () {
    test('an id with a slash is percent-encoded', () async {
      final remote = answering(_single(_row()));

      await remote.accept('a/b');
      await remote.remove('a/b');

      expect(adapter.sent[0].path, '/api/friendships/a%2Fb');
      expect(adapter.sent[1].path, '/api/friendships/a%2Fb');
    });

    test('every id route refuses an id that would leave its route', () async {
      final remote = answering('{}');
      List<(String, Future<Object?> Function())> calls(String id) => [
        ('addresseeId', () => remote.sendRequest(id)),
        ('friendshipId', () => remote.accept(id)),
        ('friendshipId', () => remote.decline(id)),
        ('friendshipId', () => remote.withdraw(id)),
        ('friendshipId', () => remote.remove(id)),
      ];

      for (final id in ['', '.', '..']) {
        for (final (name, call) in calls(id)) {
          await expectLater(
            call(),
            throwsA(isA<ArgumentError>().having((e) => e.name, 'name', name)),
            reason: '$name "$id"',
          );
        }
      }
      expect(adapter.sent, isEmpty);
    });
  });

  group('paging guards', () {
    test('refuses a limit over 100 before any request', () {
      final remote = answering(_list(const [], total: 0));

      expect(() => remote.fetchFriendships(limit: 101), throwsArgumentError);
      expect(adapter.sent, isEmpty);
    });

    test('refuses page 0 before any request', () {
      final remote = answering(_list(const [], total: 0));

      expect(() => remote.fetchFriendships(page: 0), throwsArgumentError);
      expect(adapter.sent, isEmpty);
    });
  });

  group('classification', () {
    Matcher refused(int status) => throwsA(
      isA<FriendshipRefusedException>().having(
        (e) => e.statusCode,
        'statusCode',
        status,
      ),
    );
    final transient = throwsA(isA<FriendshipTransientException>());
    final permanent = throwsA(isA<FriendshipPermanentException>());

    test('no response at all is transient', () {
      final dio = Dio()..httpClientAdapter = _UnreachableAdapter();
      final remote = FriendshipRemoteDataSourceImpl(dio);

      expect(remote.withdraw('f_1'), transient);
      expect(remote.fetchFriendships(), transient);
    });

    for (final status in [500, 503, 401, 407, 408, 429]) {
      test('$status is transient', () {
        expect(
          answering(_envelope(status), status: status).withdraw('f_1'),
          transient,
        );
        expect(
          answering(_envelope(status), status: status).fetchFriendships(),
          transient,
        );
      });
    }

    test('a 409 saying retryable is transient', () {
      expect(
        answering(
          _envelope(409, {'retryable': true}),
          status: 409,
        ).sendRequest('u_2'),
        transient,
      );
    });

    for (final status in [403, 404]) {
      test('a $status without the envelope is transient', () {
        expect(
          answering('<html>blocked</html>', status: status).sendRequest('u_2'),
          transient,
        );
        expect(
          answering('<html>blocked</html>', status: status).remove('f_1'),
          transient,
        );
      });
    }

    test('an enveloped 404 from the list route is transient', () {
      expect(
        answering(_envelope(404), status: 404).fetchFriendships(),
        transient,
      );
    });

    for (final status in [400, 403, 409]) {
      test('an enveloped $status is a refusal', () {
        expect(
          answering(_envelope(status), status: status).sendRequest('u_2'),
          refused(status),
        );
      });
    }

    test('an enveloped 404 from a route naming a user or row is a refusal', () {
      expect(
        answering(_envelope(404), status: 404).sendRequest('u_2'),
        refused(404),
      );
      expect(
        answering(_envelope(404), status: 404).withdraw('f_1'),
        refused(404),
      );
      expect(
        answering(_envelope(404), status: 404).remove('f_1'),
        refused(404),
      );
    });

    test('a refusal that is not 400, 403, 404 or 409 is not one', () {
      expect(
        answering(_envelope(410), status: 410).sendRequest('u_2'),
        permanent,
      );
    });

    test('another 4xx is permanent', () {
      expect(answering(_envelope(422), status: 422).accept('f_1'), permanent);
      expect(
        answering('<html>no</html>', status: 400).accept('f_1'),
        permanent,
      );
    });

    test('a 2xx that is not the contract is permanent', () {
      expect(answering('{"friendship": 1}').accept('f_1'), permanent);
      expect(answering('not json').accept('f_1'), permanent);
      expect(answering('{"friendships": []}').fetchFriendships(), permanent);
    });

    test('a row with a status this client does not know is permanent', () {
      expect(
        answering(_single(_row(status: 'Unfriended'))).accept('f_1'),
        permanent,
      );
      expect(
        answering(
          _list([_row(status: 'Unfriended')], total: 1),
        ).fetchFriendships(),
        permanent,
      );
    });
  });
}
