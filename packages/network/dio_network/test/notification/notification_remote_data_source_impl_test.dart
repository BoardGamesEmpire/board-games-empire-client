import 'dart:convert';
import 'dart:typed_data';

import 'package:bge_test_support/network.dart';
import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart' show LogRecordFormatter;

Map<String, dynamic> _entry(String id, {String type = 'MailTestResult'}) => {
  'id': id,
  'type': type,
  'payload': {'outcome': 'sent', 'message': 'ok'},
  'read': false,
  'createdAt': '2026-11-12T10:30:00.000Z',
};

class _MockDio extends Mock implements Dio {}

/// A real Dio whose every request is answered with no status, before it
/// reaches an adapter.
Dio _statuslessDio(String body) => Dio()
  ..interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) => handler.resolve(
        Response<String>(requestOptions: options, data: body),
      ),
    ),
  );

const Object _unset = Object();

typedef _Sent = ({
  String method,
  String path,
  Object? data,
  Map<String, dynamic> query,
});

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
      data: options.data,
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

void main() {
  late _RecordingAdapter adapter;

  NotificationRemoteDataSource answering(String body, {int status = 200}) {
    adapter = _RecordingAdapter(body, status);
    final dio = Dio(BaseOptions(validateStatus: (_) => true))
      ..httpClientAdapter = adapter;
    return NotificationRemoteDataSourceImpl(dio);
  }

  group('fetchUnread', () {
    test('maps the entries in order', () async {
      final remote = answering(jsonEncode([_entry('n2'), _entry('n1')]));

      final unread = await remote.fetchUnread();

      expect(adapter.sent.single.method, 'GET');
      expect(adapter.sent.single.path, '/api/notifications/unread');
      expect(unread, [
        UnreadNotification(
          id: 'n2',
          type: 'MailTestResult',
          payload: const {'outcome': 'sent', 'message': 'ok'},
          createdAt: DateTime.utc(2026, 11, 12, 10, 30),
        ),
        UnreadNotification(
          id: 'n1',
          type: 'MailTestResult',
          payload: const {'outcome': 'sent', 'message': 'ok'},
          createdAt: DateTime.utc(2026, 11, 12, 10, 30),
        ),
      ]);
    });

    test('an empty array is no notifications', () async {
      final remote = answering('[]');

      expect(await remote.fetchUnread(), isEmpty);
    });

    test('a top-level object is permanent', () async {
      final remote = answering(jsonEncode({'notifications': <Object>[]}));

      await expectLater(
        remote.fetchUnread(),
        throwsA(isA<NotificationPermanentException>()),
      );
    });

    test(
      'a payload that is not an object reads as an empty payload',
      () async {
        final missing = _entry('n1')..remove('payload');
        final nul = _entry('n2')..['payload'] = null;
        final text = _entry('n3')..['payload'] = 'sent';
        final list = _entry('n4')..['payload'] = [1, 2];
        final remote = answering(
          jsonEncode([missing, nul, text, list, _entry('n5')]),
        );

        final unread = await remote.fetchUnread();

        expect(unread.map((n) => n.id), ['n1', 'n2', 'n3', 'n4', 'n5']);
        expect(unread.take(4).map((n) => n.payload), everyElement(isEmpty));
        expect(unread.last.payload, {'outcome': 'sent', 'message': 'ok'});
      },
    );

    test(
      'an entry whose id, type or createdAt cannot be read is left out',
      () async {
        final remote = answering(
          jsonEncode([
            _entry('n1'),
            _entry('n2')..remove('id'),
            _entry('n3')..['id'] = 3,
            _entry('n4')..remove('type'),
            _entry('n5')..['type'] = ['MailTestResult'],
            _entry('n6'),
            _entry('n7')..remove('createdAt'),
            _entry('n8')..['createdAt'] = 'last week',
            _entry('n9')..['createdAt'] = 1700000000,
            _entry('n10'),
          ]),
        );

        final unread = await remote.fetchUnread();

        expect(unread.map((n) => n.id), ['n1', 'n6', 'n10']);
      },
    );

    test('an entry that is not an object is left out', () async {
      final remote = answering(
        jsonEncode([_entry('n1'), 'n2', null, 7, <Object>[], _entry('n3')]),
      );

      final unread = await remote.fetchUnread();

      expect(unread.map((n) => n.id), ['n1', 'n3']);
    });

    test('an array with no entry it can read is no notifications', () async {
      final remote = answering('[7, null]');

      expect(await remote.fetchUnread(), isEmpty);
    });

    test('a body that is not JSON is permanent', () async {
      final remote = answering('<html></html>');

      await expectLater(
        remote.fetchUnread(),
        throwsA(isA<NotificationPermanentException>()),
      );
    });

    test('a 500 is transient', () async {
      final remote = answering('oops', status: 500);

      await expectLater(
        remote.fetchUnread(),
        throwsA(isA<NotificationTransientException>()),
      );
    });

    test('a 400 is permanent', () async {
      final remote = answering('{}', status: 400);

      await expectLater(
        remote.fetchUnread(),
        throwsA(isA<NotificationPermanentException>()),
      );
    });

    test('an empty body is permanent', () async {
      final remote = answering('');

      await expectLater(
        remote.fetchUnread(),
        throwsA(isA<NotificationPermanentException>()),
      );
    });

    test('an unreachable server is transient', () async {
      final remote = NotificationRemoteDataSourceImpl(
        unreachableDio(DioExceptionType.connectionError),
      );

      await expectLater(
        remote.fetchUnread(),
        throwsA(isA<NotificationTransientException>()),
      );
    });

    test('a response with no status is transient', () async {
      final remote = NotificationRemoteDataSourceImpl(_statuslessDio('[]'));

      await expectLater(
        remote.fetchUnread(),
        throwsA(isA<NotificationTransientException>()),
      );
    });

    test("a failure that is not Dio's is transient", () async {
      final dio = _MockDio();
      when(
        () => dio.get<String>(any(), options: any(named: 'options')),
      ).thenThrow(StateError('boom'));

      await expectLater(
        NotificationRemoteDataSourceImpl(dio).fetchUnread(),
        throwsA(isA<NotificationTransientException>()),
      );
    });
  });

  group('markRead', () {
    // The server takes the ids alone.
    test('posts the ids', () async {
      final remote = answering('');

      await remote.markRead(['n1']);

      expect(adapter.sent.single.method, 'POST');
      expect(adapter.sent.single.path, '/api/notifications/mark-read');
      expect(adapter.sent.single.data, {
        'notificationIds': ['n1'],
      });
    });

    test('an empty list is an ArgumentError with nothing sent', () async {
      final remote = answering('');

      await expectLater(remote.markRead([]), throwsA(isA<ArgumentError>()));
      expect(adapter.sent, isEmpty);
    });

    test('refuses more than 100 ids before any request', () async {
      final remote = answering('');
      final ids = [for (var i = 0; i < 101; i++) 'n$i'];

      await expectLater(remote.markRead(ids), throwsArgumentError);
      expect(adapter.sent, isEmpty);
    });

    test('sends exactly 100 ids', () async {
      final remote = answering('');
      final ids = [for (var i = 0; i < 100; i++) 'n$i'];

      await remote.markRead(ids);

      expect(adapter.sent.single.data, {'notificationIds': ids});
    });

    test('a 503 is transient', () async {
      final remote = answering('', status: 503);

      await expectLater(
        remote.markRead(['n1']),
        throwsA(isA<NotificationTransientException>()),
      );
    });
  });

  group('markAllRead', () {
    test('posts to /api/notifications/mark-all-read with no body', () async {
      final remote = answering('');

      await remote.markAllRead();

      expect(adapter.sent.single.method, 'POST');
      expect(adapter.sent.single.path, '/api/notifications/mark-all-read');
      expect(adapter.sent.single.data, isNull);
    });

    // The shared rules read a 401 as an expired session a later attempt can
    // survive, so it is transient, not permanent.
    test('maps 401 to NotificationTransientException', () async {
      final remote = answering('', status: 401);

      await expectLater(
        remote.markAllRead(),
        throwsA(isA<NotificationTransientException>()),
      );
    });

    test('maps a 400 to NotificationPermanentException', () async {
      final remote = answering('{}', status: 400);

      await expectLater(
        remote.markAllRead(),
        throwsA(isA<NotificationPermanentException>()),
      );
    });

    test('maps a timeout to NotificationTransientException', () async {
      final remote = NotificationRemoteDataSourceImpl(
        unreachableDio(DioExceptionType.receiveTimeout),
      );

      await expectLater(
        remote.markAllRead(),
        throwsA(isA<NotificationTransientException>()),
      );
    });
  });

  group('fetchPage', () {
    Map<String, dynamic> page(
      List<Map<String, dynamic>> notifications, {
      String? nextCursor,
      Object? pagination = _unset,
    }) => {
      'notifications': notifications,
      'pagination': identical(pagination, _unset)
          ? {
              'limit': 25,
              'hasMore': nextCursor != null,
              'nextCursor': nextCursor,
            }
          : pagination,
    };

    test(
      'sends limit and the cursor as query parameters, the cursor unchanged',
      () async {
        final remote = answering(jsonEncode(page([])));

        await remote.fetchPage(cursor: 'a b+c/d=', limit: 10);

        expect(adapter.sent.single.method, 'GET');
        expect(adapter.sent.single.path, '/api/notifications');
        expect(adapter.sent.single.query, {'limit': 10, 'cursor': 'a b+c/d='});
      },
    );

    test('leaves the cursor out on the first page', () async {
      final remote = answering(jsonEncode(page([])));

      await remote.fetchPage();

      expect(adapter.sent.single.query, {
        'limit': NotificationRemoteDataSource.defaultPageSize,
      });
    });

    test(
      'parses notifications with read and readAt, readAt null while unread',
      () async {
        final read = _entry('n1')
          ..['read'] = true
          ..['readAt'] = '2026-11-13T08:00:00.000Z';
        final unread = _entry('n2')..['readAt'] = null;
        final remote = answering(
          jsonEncode(page([read, unread], nextCursor: 'c')),
        );

        final result = await remote.fetchPage();

        expect(result.items, [
          UserNotification(
            id: 'n1',
            type: 'MailTestResult',
            payload: const {'outcome': 'sent', 'message': 'ok'},
            read: true,
            readAt: DateTime.utc(2026, 11, 13, 8),
            createdAt: DateTime.utc(2026, 11, 12, 10, 30),
          ),
          UserNotification(
            id: 'n2',
            type: 'MailTestResult',
            payload: const {'outcome': 'sent', 'message': 'ok'},
            read: false,
            createdAt: DateTime.utc(2026, 11, 12, 10, 30),
          ),
        ]);
        expect(result.nextCursor, 'c');
        expect(result.hasMore, isTrue);
      },
    );

    test('a null pagination.nextCursor means no more', () async {
      final remote = answering(jsonEncode(page([_entry('n1')])));

      final result = await remote.fetchPage();

      expect(result.nextCursor, isNull);
      expect(result.hasMore, isFalse);
    });

    test('refuses a limit of 0 or 101 before any request', () async {
      final remote = answering(jsonEncode(page([])));

      await expectLater(remote.fetchPage(limit: 0), throwsArgumentError);
      await expectLater(remote.fetchPage(limit: 101), throwsArgumentError);
      expect(adapter.sent, isEmpty);
    });

    test(
      'a 400 for a malformed cursor is NotificationPermanentException',
      () async {
        final remote = answering('{}', status: 400);

        await expectLater(
          remote.fetchPage(cursor: 'garbage'),
          throwsA(isA<NotificationPermanentException>()),
        );
      },
    );

    // One entry the client can't read must not fail the list (#475): a
    // payload it can't read is a plain row, and an entry it can neither show
    // nor mark is left out. Only a broken envelope fails the page.
    test(
      'a payload that is not an object reads as an empty payload',
      () async {
        final missing = _entry('n1')..remove('payload');
        final text = _entry('n2')..['payload'] = 'sent';
        final list = _entry('n3')..['payload'] = [1, 2];
        final nul = _entry('n4')..['payload'] = null;
        final remote = answering(
          jsonEncode(page([missing, text, list, nul, _entry('n5')])),
        );

        final result = await remote.fetchPage();

        expect(result.items.map((n) => n.id), ['n1', 'n2', 'n3', 'n4', 'n5']);
        expect(
          result.items.take(4).map((n) => n.payload),
          everyElement(isEmpty),
        );
        expect(result.items.last.payload, {'outcome': 'sent', 'message': 'ok'});
      },
    );

    test('a read that is not a bool follows readAt', () async {
      final readAtOnly = _entry('n1')
        ..['read'] = 'yes'
        ..['readAt'] = '2026-11-13T08:00:00.000Z';
      final neither = _entry('n2')..remove('read');
      final remote = answering(jsonEncode(page([readAtOnly, neither])));

      final result = await remote.fetchPage();

      expect(result.items.map((n) => n.read), [true, false]);
      expect(result.items.first.readAt, DateTime.utc(2026, 11, 13, 8));
    });

    test('a readAt that is missing or unparseable is null', () async {
      final missing = _entry('n1')..['read'] = true;
      final garbage = _entry('n2')
        ..['read'] = true
        ..['readAt'] = 'yesterday';
      final number = _entry('n3')
        ..['read'] = true
        ..['readAt'] = 42;
      final remote = answering(jsonEncode(page([missing, garbage, number])));

      final result = await remote.fetchPage();

      expect(result.items.map((n) => n.readAt), [null, null, null]);
      expect(result.items.map((n) => n.read), [true, true, true]);
    });

    test(
      'an entry whose id, type or createdAt cannot be read is left out',
      () async {
        final remote = answering(
          jsonEncode(
            page([
              _entry('n1'),
              _entry('n2')..remove('id'),
              _entry('n3')..['id'] = 3,
              _entry('n4')..remove('type'),
              _entry('n5')..['type'] = ['MailTestResult'],
              _entry('n6')..remove('createdAt'),
              _entry('n7')..['createdAt'] = 'last week',
              _entry('n8')..['createdAt'] = 1700000000,
              _entry('n9'),
            ]),
          ),
        );

        final result = await remote.fetchPage();

        expect(result.items.map((n) => n.id), ['n1', 'n9']);
      },
    );

    test('an entry that is not an object is left out', () async {
      final remote = answering(
        jsonEncode({
          'notifications': [_entry('n1'), 'n2', null, 7, _entry('n3')],
          'pagination': {'limit': 25, 'hasMore': false, 'nextCursor': null},
        }),
      );

      final result = await remote.fetchPage();

      expect(result.items.map((n) => n.id), ['n1', 'n3']);
    });

    group('message and target', () {
      const message = {'title': 'T', 'body': 'B'};
      const target = {'kind': 'game', 'gameId': 'g1'};

      /// The one row of a page whose entry also holds [fields].
      Future<UserNotification> row(Map<String, Object?> fields) async {
        final remote = answering(
          jsonEncode(
            page([
              {..._entry('n1'), ...fields},
            ]),
          ),
        );
        return (await remote.fetchPage()).items.single;
      }

      test('reads message and target', () async {
        final result = await row({'message': message, 'target': target});

        expect(
          result.message,
          const NotificationMessage(title: 'T', body: 'B'),
        );
        expect(result.target, const ServerGameTarget('g1'));
      });

      test('with neither, both are null', () async {
        final result = await row({});

        expect(result.id, 'n1');
        expect(result.message, isNull);
        expect(result.target, isNull);
      });

      test("a message that can't be read is dropped", () async {
        for (final value in <Object?>[
          null,
          'T',
          <Object?>[],
          <String, Object?>{},
          {'title': null},
          {'title': 4},
          {'title': ''},
          {'title': ' '},
          {'body': 'B'},
        ]) {
          final result = await row({'message': value, 'target': target});

          expect(result.message, isNull, reason: '$value');
          expect(
            result.target,
            const ServerGameTarget('g1'),
            reason: '$value',
          );
        }
      });

      test("a body that can't be read drops only the body", () async {
        for (final body in <Object?>[null, 4, '', ' ', <String, Object?>{}]) {
          final result = await row({
            'message': {'title': 'T', 'body': body},
          });

          expect(
            result.message,
            const NotificationMessage(title: 'T'),
            reason: '$body',
          );
        }
      });

      test('server text is read unchanged', () async {
        final result = await row({
          'message': {'title': ' <b>{x}</b> ', 'body': 'a\nb'},
        });

        expect(result.message?.title, ' <b>{x}</b> ');
        expect(result.message?.body, 'a\nb');
      });

      test("a target that can't be read is dropped", () async {
        for (final value in <Object?>[
          null,
          'game',
          <Object?>[],
          <String, Object?>{},
          {'kind': 4},
          {'kind': 'spaceship', 'id': '1'},
          {'kind': 'importBatch', 'batchId': 'b1'},
        ]) {
          final result = await row({'message': message, 'target': value});

          expect(result.target, isNull, reason: '$value');
          expect(
            result.message,
            const NotificationMessage(title: 'T', body: 'B'),
            reason: '$value',
          );
        }
      });

      test('reads a game', () async {
        final result = await row({
          'target': {'kind': 'game', 'gameId': 'g1'},
        });

        expect(result.target, const ServerGameTarget('g1'));
      });

      test('reads an event', () async {
        final result = await row({
          'target': {
            'kind': 'event',
            'eventId': 'e1',
            'occurrenceId': 'o1',
            'nominationId': 'm1',
          },
        });

        expect(
          result.target,
          const ServerEventTarget(
            'e1',
            occurrenceId: 'o1',
            nominationId: 'm1',
          ),
        );
      });

      test('reads a household', () async {
        final result = await row({
          'target': {'kind': 'household', 'householdId': 'h1'},
        });

        expect(result.target, const ServerHouseholdTarget('h1'));
      });

      test("reads a household's invites", () async {
        final result = await row({
          'target': {
            'kind': 'householdInvites',
            'householdId': 'h1',
            'inviteId': 'i1',
          },
        });

        expect(
          result.target,
          const ServerHouseholdInvitesTarget('h1', inviteId: 'i1'),
        );
      });

      test('reads a received invite', () async {
        final result = await row({
          'target': {
            'kind': 'receivedInvite',
            'inviteId': 'i1',
            'eventId': 'e1',
            'householdId': 'h1',
          },
        });

        expect(
          result.target,
          const ServerReceivedInviteTarget(
            'i1',
            eventId: 'e1',
            householdId: 'h1',
          ),
        );
      });

      test('reads a DataGateway', () async {
        final result = await row({
          'target': {'kind': 'dataGateway', 'gatewayId': 'd1'},
        });

        expect(result.target, const ServerDataGatewayTarget('d1'));
      });

      test('an id is read unchanged', () async {
        final result = await row({
          'target': {
            'kind': 'event',
            'eventId': ' e1 ',
            'occurrenceId': ' o1 ',
          },
        });

        expect(
          result.target,
          const ServerEventTarget(' e1 ', occurrenceId: ' o1 '),
        );
      });

      const required = [
        {'kind': 'game', 'gameId': 'g1'},
        {'kind': 'event', 'eventId': 'e1'},
        {'kind': 'household', 'householdId': 'h1'},
        {'kind': 'householdInvites', 'householdId': 'h1', 'inviteId': 'i1'},
        {'kind': 'receivedInvite', 'inviteId': 'i1'},
        {'kind': 'dataGateway', 'gatewayId': 'd1'},
      ];

      for (final complete in required) {
        for (final id in complete.keys.where((key) => key != 'kind')) {
          test(
            'a target without a required id is dropped: '
            '${complete['kind']} $id',
            () async {
              // Whole, it reads, so what drops it below is the id alone.
              expect((await row({'target': complete})).target, isNotNull);

              for (final bad in <Map<String, Object?>>[
                {...complete}..remove(id),
                for (final value in <Object?>[null, '', '  ', 4])
                  {...complete, id: value},
              ]) {
                final result = await row({'message': message, 'target': bad});

                expect(result.id, 'n1', reason: '$bad');
                expect(result.target, isNull, reason: '$bad');
                expect(result.message, isNotNull, reason: '$bad');
              }
            },
          );
        }
      }

      test("an optional id that can't be read is left out", () async {
        for (final value in <Object?>[null, '', '  ', 4]) {
          final noOccurrence = await row({
            'target': {
              'kind': 'event',
              'eventId': 'e1',
              'occurrenceId': value,
              'nominationId': 'm1',
            },
          });
          final noNomination = await row({
            'target': {
              'kind': 'event',
              'eventId': 'e1',
              'occurrenceId': 'o1',
              'nominationId': value,
            },
          });
          final noEvent = await row({
            'target': {
              'kind': 'receivedInvite',
              'inviteId': 'i1',
              'eventId': value,
              'householdId': 'h1',
            },
          });
          final noHousehold = await row({
            'target': {
              'kind': 'receivedInvite',
              'inviteId': 'i1',
              'eventId': 'e1',
              'householdId': value,
            },
          });

          expect(
            noOccurrence.target,
            const ServerEventTarget('e1', nominationId: 'm1'),
            reason: '$value',
          );
          expect(
            noNomination.target,
            const ServerEventTarget('e1', occurrenceId: 'o1'),
            reason: '$value',
          );
          expect(
            noEvent.target,
            const ServerReceivedInviteTarget('i1', householdId: 'h1'),
            reason: '$value',
          );
          expect(
            noHousehold.target,
            const ServerReceivedInviteTarget('i1', eventId: 'e1'),
            reason: '$value',
          );
        }
      });

      test("a field it doesn't know is ignored", () async {
        final result = await row({
          'target': {'kind': 'game', 'gameId': 'g1', 'tab': 'x'},
        });

        expect(result.target, const ServerGameTarget('g1'));
      });
    });

    test(
      'a nextCursor that is not a string fails the page as '
      'NotificationPermanentException',
      () async {
        for (final cursor in [7, true, <String, dynamic>{}]) {
          final remote = answering(
            jsonEncode(
              page(
                [_entry('n1')],
                pagination: {
                  'limit': 25,
                  'hasMore': true,
                  'nextCursor': cursor,
                },
              ),
            ),
          );

          await expectLater(
            remote.fetchPage(),
            throwsA(isA<NotificationPermanentException>()),
            reason: '$cursor',
          );
        }
      },
    );

    test(
      'a pagination without hasMore or nextCursor, or with the two '
      'disagreeing, fails the page as NotificationPermanentException',
      () async {
        for (final pagination in [
          <String, dynamic>{},
          {'limit': 25, 'nextCursor': null},
          {'limit': 25, 'hasMore': false},
          {'limit': 25, 'hasMore': 'no', 'nextCursor': null},
          {'limit': 25, 'hasMore': true, 'nextCursor': null},
          {'limit': 25, 'hasMore': false, 'nextCursor': 'c'},
        ]) {
          final remote = answering(
            jsonEncode(page([_entry('n1')], pagination: pagination)),
          );

          await expectLater(
            remote.fetchPage(),
            throwsA(isA<NotificationPermanentException>()),
            reason: '$pagination',
          );
        }
      },
    );

    test(
      'a body with no notifications array, or no pagination object, is '
      'NotificationPermanentException',
      () async {
        for (final body in [
          {'pagination': <String, dynamic>{}},
          {'notifications': <Object>[]},
          {'notifications': <Object>[], 'pagination': 'next'},
          {'notifications': 'none', 'pagination': <String, dynamic>{}},
        ]) {
          final remote = answering(jsonEncode(body));

          await expectLater(
            remote.fetchPage(),
            throwsA(isA<NotificationPermanentException>()),
            reason: '$body',
          );
        }
      },
    );
  });

  group('logging', () {
    late List<LogRecord> records;

    setUp(() {
      records = <LogRecord>[];
      final previousLevel = Logger.root.level;
      Logger.root.level = Level.ALL;
      final subscription = Logger.root.onRecord.listen(records.add);
      addTearDown(() async {
        Logger.root.level = previousLevel;
        await subscription.cancel();
      });
    });

    // Each read that leaves entries out, by the name the log gives it. It
    // answers the ids it kept.
    final reads = <String, Future<List<String>> Function(List<Object?>)>{
      'page': (entries) async {
        final remote = answering(
          jsonEncode({
            'notifications': entries,
            'pagination': {'limit': 25, 'hasMore': false, 'nextCursor': null},
          }),
        );
        return [for (final n in (await remote.fetchPage()).items) n.id];
      },
      'unread': (entries) async {
        final remote = answering(jsonEncode(entries));
        return [for (final n in await remote.fetchUnread()) n.id];
      },
    };

    for (final MapEntry(key: list, value: read) in reads.entries) {
      group('$list:', () {
        test(
          'one warning a read, with each position and reason in it',
          () async {
            await read([
              _entry('n1'),
              _entry('n2')..remove('id'),
              _entry('n3')..['type'] = 3,
              _entry('n4')..['createdAt'] = 'last week',
              7,
            ]);

            final record = records.single;
            expect(record.loggerName, 'bge.network.notifications');
            expect(record.level, Level.WARNING);
            expect(
              record.message,
              'Left out notifications that could not be read',
            );
            expect(record.error, isNull);
            expect(record.stackTrace, isNull);
            expect(LogRecordFormatter.contextOf(record), {
              'list': list,
              'leftOut': [
                {'position': 1, 'reason': 'no readable id'},
                {'position': 2, 'reason': 'no readable type'},
                {'position': 3, 'reason': 'no readable createdAt'},
                {'position': 4, 'reason': 'not an object'},
              ],
            });
          },
        );

        // `MailTestBloc` reads the unread list every few seconds, and the
        // breadcrumbs a report carries hold 100 records.
        test('one warning for each read, however many it left out', () async {
          final entries = [
            for (var i = 0; i < 5; i++) _entry('n$i')..remove('createdAt'),
          ];
          for (var i = 0; i < 3; i++) {
            await read(entries);
          }

          expect(records, hasLength(3));
        });

        test('an entry left out, with the first reason that applies', () async {
          await read([
            <String, Object?>{},
            {'id': 'n1'},
            {'id': 'n2', 'type': 'MailTestResult'},
          ]);

          final leftOut =
              LogRecordFormatter.contextOf(records.single)!['leftOut']
                  as List<Object?>;
          expect(
            [for (final e in leftOut) (e! as Map<String, Object?>)['reason']],
            ['no readable id', 'no readable type', 'no readable createdAt'],
          );
        });

        test('an entry left out, without anything the server sent', () async {
          final payload = {'name': 'Ana', 'email': 'ana@example.com'};
          await read([
            for (final field in ['id', 'type', 'createdAt'])
              _entry('n1')
                ..['payload'] = payload
                ..remove(field),
            // The entry is itself text, and a bad field that holds some.
            'Ana',
            'ana@example.com',
            _entry('n2')..['id'] = ['Ana', 'ana@example.com'],
            _entry('n3')..['type'] = ['Ana', 'ana@example.com'],
            _entry('n4')..['createdAt'] = 'Ana ana@example.com',
          ]);

          final leftOut =
              LogRecordFormatter.contextOf(records.single)!['leftOut']
                  as List<Object?>;
          expect(leftOut, hasLength(8));
          for (final record in records) {
            final logged =
                '${record.message} ${LogRecordFormatter.contextOf(record)} '
                '${record.error}';
            expect(logged, isNot(contains('Ana')));
            expect(logged, isNot(contains('ana@example.com')));
          }
        });

        test('nothing for an entry that is kept', () async {
          final kept = await read([
            _entry('n1'),
            _entry('n2')..['payload'] = null,
            _entry('n3')..['message'] = 4,
            _entry('n4')..['target'] = {'kind': 'spaceship'},
          ]);

          expect(kept, ['n1', 'n2', 'n3', 'n4']);
          expect(records, isEmpty);
        });
      });
    }
  });

  group('fetchUnreadCount', () {
    test('reads count from GET /api/notifications/unread/count', () async {
      final remote = answering(jsonEncode({'count': 7}));

      expect(await remote.fetchUnreadCount(), 7);
      expect(adapter.sent.single.method, 'GET');
      expect(adapter.sent.single.path, '/api/notifications/unread/count');
    });

    test(
      'a count that is not a non-negative integer is '
      'NotificationPermanentException',
      () async {
        for (final count in <Object?>[-1, 1.5, '3', null]) {
          final remote = answering(jsonEncode({'count': count}));

          await expectLater(
            remote.fetchUnreadCount(),
            throwsA(isA<NotificationPermanentException>()),
            reason: '$count',
          );
        }
      },
    );

    test('a timeout is NotificationTransientException', () async {
      final remote = NotificationRemoteDataSourceImpl(
        unreachableDio(DioExceptionType.connectionTimeout),
      );

      await expectLater(
        remote.fetchUnreadCount(),
        throwsA(isA<NotificationTransientException>()),
      );
    });
  });
}
