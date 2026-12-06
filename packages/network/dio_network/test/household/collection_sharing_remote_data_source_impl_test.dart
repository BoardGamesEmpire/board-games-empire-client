import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// A member row as the backend's `MEMBER_SELECT` renders it.
Map<String, dynamic> _member({bool collectionSharing = false}) => {
  'id': 'm1',
  'userId': 'u1',
  'householdId': 'h1',
  'collectionSharing': collectionSharing,
  'createdAt': '2026-10-19T10:00:00.000Z',
  'updatedAt': '2026-10-26T10:00:00.000Z',
  'user': {
    'id': 'u1',
    'username': 'ada',
    'profile': {'avatarUrl': null, 'displayName': 'Ada'},
  },
  'role': {
    'id': 'hmr1',
    'role': {'id': 'r1', 'name': 'HouseholdMember'},
  },
};

/// An excluded game as the backend's `ExcludedGameView` renders it.
Map<String, dynamic> _excluded({
  String entryId = 'entry_1',
  String? reason = 'house rules',
  Object? thumbnail = 'https://cdn.test/brass.png',
}) => {
  'collectionEntryId': entryId,
  'excludedAt': '2026-11-20T09:30:00.000Z',
  'platformGame': {
    'id': 'pg1',
    'game': {
      'id': 'g1',
      'title': 'Brass: Birmingham',
      'thumbnail': thumbnail,
      'description': 'Build an empire.',
    },
  },
  'reason': reason,
};

/// Nest's rendering of an `HttpException` carrying a message.
String _envelope(int status, [Map<String, dynamic> extra = const {}]) =>
    jsonEncode({
      'statusCode': status,
      'message': 'translated',
      'error': 'Error',
      ...extra,
    });

typedef _Sent = ({String method, String path, Object? body});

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
    sent.add((method: options.method, path: options.path, body: requestBody));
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

/// One answer of a [_ScriptedAdapter]: a status and body, or, with a null
/// status, no response at all.
typedef _Answer = ({int? status, String body});

/// Answers each request with the next of [answers], in order, and records
/// what it was sent.
class _ScriptedAdapter implements HttpClientAdapter {
  _ScriptedAdapter(this.answers);

  final List<_Answer> answers;
  final List<({String method, String path})> sent = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    sent.add((method: options.method, path: options.path));
    final (:status, :body) = answers[sent.length - 1];
    if (status == null) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: 'offline',
      );
    }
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

  CollectionSharingRemoteDataSource answering(String body, {int status = 200}) {
    adapter = _RecordingAdapter(body, status);
    final dio = Dio(BaseOptions(validateStatus: (_) => true))
      ..httpClientAdapter = adapter;
    return CollectionSharingRemoteDataSourceImpl(dio);
  }

  const base = '/api/households/h1/members/me';

  group('setCollectionSharing', () {
    test('patches the flag and parses the member', () async {
      final remote = answering(
        jsonEncode({'message': 'translated', 'member': _member()}),
      );

      final member = await remote.setCollectionSharing(
        'h1',
        collectionSharing: false,
      );

      expect(adapter.sent.single.method, 'PATCH');
      expect(adapter.sent.single.path, base);
      expect(adapter.sent.single.body, {'collectionSharing': false});
      expect(member.id, 'm1');
      expect(member.collectionSharing, isFalse);
      expect(member.role, HouseholdRole.householdMember);
    });

    test('sends true as a JSON boolean', () async {
      final remote = answering(
        jsonEncode({
          'message': 'translated',
          'member': _member(collectionSharing: true),
        }),
      );

      final member = await remote.setCollectionSharing(
        'h1',
        collectionSharing: true,
      );

      expect(adapter.sent.single.body, {'collectionSharing': true});
      expect(member.collectionSharing, isTrue);
    });

    test('a 2xx with no member is permanent', () async {
      final remote = answering(jsonEncode({'message': 'translated'}));

      await expectLater(
        remote.setCollectionSharing('h1', collectionSharing: true),
        throwsA(isA<CollectionSharingPermanentException>()),
      );
    });
  });

  group('excludeGame', () {
    Future<ExcludedGame> exclude(
      CollectionSharingRemoteDataSource remote, {
      bool sendsReason = false,
      String? reason,
    }) => remote.excludeGame(
      'h1',
      'entry_1',
      sendsReason: sendsReason,
      reason: reason,
    );

    String created() =>
        jsonEncode({'message': 'translated', 'excludedGame': _excluded()});

    test(
      'posts the entry and a reason, and parses the excluded game',
      () async {
        final remote = answering(created(), status: 201);

        final game = await exclude(remote, sendsReason: true, reason: 'rules');

        expect(adapter.sent.single.method, 'POST');
        expect(adapter.sent.single.path, '$base/excluded-games');
        expect(adapter.sent.single.body, {
          'collectionEntryId': 'entry_1',
          'reason': 'rules',
        });
        expect(game.householdId, 'h1');
        expect(game.collectionEntryId, 'entry_1');
        expect(game.gameId, 'g1');
        expect(game.title, 'Brass: Birmingham');
        expect(game.thumbnail, 'https://cdn.test/brass.png');
        expect(game.platformGameId, 'pg1');
        expect(game.platformName, isNull);
        expect(game.reason, 'house rules');
        expect(game.excludedAt, DateTime.utc(2026, 11, 20, 9, 30));
        expect(game.state, ExcludedGameState.excluded);
      },
    );

    test('sends no reason key when it sends no reason', () async {
      final remote = answering(created(), status: 201);

      await exclude(remote, reason: 'ignored without sendsReason');

      expect(adapter.sent.single.body, {'collectionEntryId': 'entry_1'});
    });

    test('sends reason null to clear it', () async {
      final remote = answering(created(), status: 201);

      await exclude(remote, sendsReason: true);

      expect(adapter.sent.single.body, {
        'collectionEntryId': 'entry_1',
        'reason': null,
      });
    });

    test('reads a null reason and an empty thumbnail as none', () async {
      final remote = answering(
        jsonEncode({
          'message': 'translated',
          'excludedGame': _excluded(reason: null, thumbnail: ''),
        }),
        status: 201,
      );

      final game = await exclude(remote);

      expect(game.reason, isNull);
      expect(game.thumbnail, isNull);
    });

    test('a reason of exactly 1000 server characters is sent', () async {
      final remote = answering(created(), status: 201);

      await exclude(remote, sendsReason: true, reason: 'r' * 1000);

      expect(adapter.sent, hasLength(1));
    });

    test('counts an emoji as one character, as the server does', () async {
      final remote = answering(created(), status: 201);

      // 999 letters and one emoji: 1001 Dart characters, 1000 by the server.
      await exclude(
        remote,
        sendsReason: true,
        reason: '${'r' * 999}\u{1F3B2}',
      );

      expect(adapter.sent, hasLength(1));
    });

    test('a reason longer than 1000 server characters throws before the '
        'request', () async {
      final remote = answering(created(), status: 201);

      await expectLater(
        exclude(remote, sendsReason: true, reason: 'r' * 1001),
        throwsA(isA<ArgumentError>()),
      );
      expect(adapter.sent, isEmpty);
    });

    test('a long reason is not checked when none is sent', () async {
      final remote = answering(created(), status: 201);

      await exclude(remote, reason: 'r' * 5000);

      expect(adapter.sent, hasLength(1));
    });

    test('the error for a long reason names no part of it', () async {
      final remote = answering(created(), status: 201);
      final reason = '${'secret' * 200}!';

      await expectLater(
        exclude(remote, sendsReason: true, reason: reason),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.toString(),
            'toString',
            isNot(contains('secret')),
          ),
        ),
      );
    });

    test('a 2xx with no excluded game is permanent', () async {
      final remote = answering(jsonEncode({'message': 'translated'}));

      await expectLater(
        exclude(remote),
        throwsA(isA<CollectionSharingPermanentException>()),
      );
    });

    group('a failure of one that sends a reason has no cause, which would '
        'hold the request', () {
      const note = 'my secret note';

      Matcher noCause<E>({int? statusCode}) => isA<E>()
          .having(
            (e) => (e as CollectionSharingRemoteException).cause,
            'cause',
            isNull,
          )
          .having(
            (e) => (e as CollectionSharingRemoteException).statusCode,
            'statusCode',
            statusCode,
          );

      test('at the transport', () async {
        final dio = Dio(BaseOptions(validateStatus: (_) => true))
          ..httpClientAdapter = _UnreachableAdapter();
        final remote = CollectionSharingRemoteDataSourceImpl(dio);

        await expectLater(
          remote.excludeGame('h1', 'entry_1', sendsReason: true, reason: note),
          throwsA(noCause<CollectionSharingTransientException>()),
        );
      });

      test('in a refusal Dio throws', () async {
        adapter = _RecordingAdapter(_envelope(400), 400);
        final remote = CollectionSharingRemoteDataSourceImpl(
          Dio()..httpClientAdapter = adapter,
        );

        await expectLater(
          remote.excludeGame('h1', 'entry_1', sendsReason: true, reason: note),
          throwsA(
            noCause<CollectionSharingPermanentException>(statusCode: 400),
          ),
        );
      });

      test('in an answer that will not read', () async {
        final remote = answering(
          jsonEncode({
            'excludedGame': {'reason': note},
          }),
        );

        await expectLater(
          remote.excludeGame('h1', 'entry_1', sendsReason: true, reason: note),
          throwsA(
            noCause<CollectionSharingPermanentException>(statusCode: 200),
          ),
        );
      });

      test('while one that sends none keeps it', () async {
        final dio = Dio(BaseOptions(validateStatus: (_) => true))
          ..httpClientAdapter = _UnreachableAdapter();
        final remote = CollectionSharingRemoteDataSourceImpl(dio);

        await expectLater(
          remote.excludeGame('h1', 'entry_1'),
          throwsA(
            isA<CollectionSharingTransientException>().having(
              (e) => e.cause,
              'cause',
              isA<DioException>(),
            ),
          ),
        );
      });
    });

    test('a failure carries no reason', () async {
      final remote = answering(_envelope(400), status: 400);

      await expectLater(
        exclude(remote, sendsReason: true, reason: 'my secret note'),
        throwsA(
          isA<CollectionSharingPermanentException>().having(
            (e) => e.toString(),
            'toString',
            isNot(contains('my secret note')),
          ),
        ),
      );
    });
  });

  group('fetchExcludedGames', () {
    test('gets the list and parses each game for the household', () async {
      final remote = answering(
        jsonEncode({
          'excludedGames': [_excluded(), _excluded(entryId: 'entry_2')],
        }),
      );

      final games = await remote.fetchExcludedGames('h1');

      expect(adapter.sent.single.method, 'GET');
      expect(adapter.sent.single.path, '$base/excluded-games');
      expect(games.map((game) => game.collectionEntryId), [
        'entry_1',
        'entry_2',
      ]);
      expect(games.every((game) => game.householdId == 'h1'), isTrue);
    });

    test('an empty list is no games', () async {
      final remote = answering(jsonEncode({'excludedGames': <Object>[]}));

      expect(await remote.fetchExcludedGames('h1'), isEmpty);
    });

    test('a body with no list is permanent', () async {
      final remote = answering(jsonEncode({'message': 'translated'}));

      await expectLater(
        remote.fetchExcludedGames('h1'),
        throwsA(isA<CollectionSharingPermanentException>()),
      );
    });

    test('a row with no game is permanent', () async {
      final remote = answering(
        jsonEncode({
          'excludedGames': [
            {
              'collectionEntryId': 'entry_1',
              'excludedAt': '2026-11-20T09:30:00.000Z',
              'reason': null,
            },
          ],
        }),
      );

      await expectLater(
        remote.fetchExcludedGames('h1'),
        throwsA(isA<CollectionSharingPermanentException>()),
      );
    });
  });

  group('restoreExcludedGame', () {
    test("deletes the entry's exclusion", () async {
      final remote = answering(jsonEncode({'message': 'translated'}));

      await remote.restoreExcludedGame('h1', 'entry_1');

      expect(adapter.sent.single.method, 'DELETE');
      expect(adapter.sent.single.path, '$base/excluded-games/entry_1');
    });

    test('encodes the ids into the path', () async {
      final remote = answering(jsonEncode({'message': 'translated'}));

      await remote.restoreExcludedGame('h 1', 'a/b');

      expect(
        adapter.sent.single.path,
        '/api/households/h%201/members/me/excluded-games/a%2Fb',
      );
    });
  });

  group('arguments', () {
    test('an empty or dot id is refused before any request', () async {
      final remote = answering(jsonEncode({'message': 'translated'}));

      for (final call in <Future<Object?> Function()>[
        () => remote.setCollectionSharing('', collectionSharing: true),
        () => remote.setCollectionSharing('..', collectionSharing: true),
        () => remote.fetchExcludedGames(''),
        () => remote.excludeGame('h1', ''),
        () => remote.restoreExcludedGame('h1', ''),
        () => remote.restoreExcludedGame('h1', '..'),
        () => remote.restoreExcludedGame('', 'entry_1'),
      ]) {
        await expectLater(call(), throwsA(isA<ArgumentError>()));
      }
      expect(adapter.sent, isEmpty);
    });
  });

  group('refusals', () {
    // One row per refusal of the sharing routes: the answer, and what it
    // becomes. Each is read the same on every route.
    final rows = <({String name, int status, String body, Matcher matcher})>[
      (
        name: 'an enveloped 404 with no code is not a member',
        status: 404,
        body: _envelope(404),
        matcher: isA<CollectionSharingNotMemberException>(),
      ),
      (
        name: '404 COLLECTION_ENTRY_NOT_FOUND is an entry not found',
        status: 404,
        body: _envelope(404, {'code': 'COLLECTION_ENTRY_NOT_FOUND'}),
        matcher: isA<CollectionSharingEntryNotFoundException>(),
      ),
      (
        name:
            'a coded 404 without the envelope is transient: only the '
            "API's own envelope licenses reading a row as gone",

        status: 404,
        body: jsonEncode({
          'code': 'COLLECTION_ENTRY_NOT_FOUND',
          'message': 'translated',
        }),
        matcher: isA<CollectionSharingTransientException>(),
      ),
      (
        name: '404 EXCLUDED_GAME_NOT_FOUND is not excluded',
        status: 404,
        body: _envelope(404, {'code': 'EXCLUDED_GAME_NOT_FOUND'}),
        matcher: isA<CollectionSharingNotExcludedException>(),
      ),
      (
        name: '404 ROUTE_NOT_FOUND is transient',
        status: 404,
        body: _envelope(404, {'code': 'ROUTE_NOT_FOUND'}),
        matcher: isA<CollectionSharingTransientException>(),
      ),
      (
        name: 'a code this build does not know at 404 is transient',
        status: 404,
        body: _envelope(404, {'code': 'SOMETHING_NEW'}),
        matcher: isA<CollectionSharingTransientException>(),
      ),
      (
        name: 'a 404 with no envelope is transient',
        status: 404,
        body: '<html>not found</html>',
        matcher: isA<CollectionSharingTransientException>(),
      ),
      (
        name: 'an enveloped 403 is permanent',
        status: 403,
        body: _envelope(403),
        matcher: isA<CollectionSharingPermanentException>(),
      ),
      (
        name: 'a 403 with no envelope is transient',
        status: 403,
        body: '<html>blocked</html>',
        matcher: isA<CollectionSharingTransientException>(),
      ),
      (
        name: 'a 400 is permanent',
        status: 400,
        body: _envelope(400),
        matcher: isA<CollectionSharingPermanentException>(),
      ),
      (
        name: 'a 409 is permanent',
        status: 409,
        body: _envelope(409),
        matcher: isA<CollectionSharingPermanentException>(),
      ),
      (
        name: 'a 409 saying retryable is transient',
        status: 409,
        body: _envelope(409, {'retryable': true}),
        matcher: isA<CollectionSharingTransientException>(),
      ),
      (
        name: 'a 401 is transient',
        status: 401,
        body: _envelope(401),
        matcher: isA<CollectionSharingTransientException>(),
      ),
      (
        name: 'a 500 is transient',
        status: 500,
        body: _envelope(500),
        matcher: isA<CollectionSharingTransientException>(),
      ),
    ];

    final calls =
        <String, Future<Object?> Function(CollectionSharingRemoteDataSource)>{
          'setCollectionSharing': (remote) =>
              remote.setCollectionSharing('h1', collectionSharing: true),
          'excludeGame': (remote) => remote.excludeGame('h1', 'entry_1'),
          'fetchExcludedGames': (remote) => remote.fetchExcludedGames('h1'),
          'restoreExcludedGame': (remote) =>
              remote.restoreExcludedGame('h1', 'entry_1'),
        };

    for (final row in rows) {
      for (final MapEntry(key: route, value: call) in calls.entries) {
        test('$route: ${row.name}', () async {
          final remote = answering(row.body, status: row.status);

          await expectLater(call(remote), throwsA(row.matcher));
        });
      }
    }

    // A user in no household holds no grant to update a member row, so the
    // writes' gate answers them 403 where the service would answer a member
    // of another household 404. The read of the excluded games passes that
    // gate and answers them 404, so a write's 403 is checked against it
    // (#493).
    group('a write refused with 403 reads the excluded games', () {
      final writes =
          <String, Future<Object?> Function(CollectionSharingRemoteDataSource)>{
            'setCollectionSharing': (remote) =>
                remote.setCollectionSharing('h1', collectionSharing: true),
            'excludeGame': (remote) => remote.excludeGame('h1', 'entry_1'),
            'restoreExcludedGame': (remote) =>
                remote.restoreExcludedGame('h1', 'entry_1'),
          };

      late _ScriptedAdapter scripted;

      CollectionSharingRemoteDataSource scripting(List<_Answer> answers) {
        scripted = _ScriptedAdapter(answers);
        final dio = Dio(BaseOptions(validateStatus: (_) => true))
          ..httpClientAdapter = scripted;
        return CollectionSharingRemoteDataSourceImpl(dio);
      }

      final probes = <({String name, _Answer probe, Matcher matcher})>[
        (
          name: 'a 404 there is not a member',
          probe: (status: 404, body: _envelope(404)),
          matcher: isA<CollectionSharingNotMemberException>(),
        ),
        (
          name: 'a list there keeps the refusal',
          probe: (
            status: 200,
            body: jsonEncode({'excludedGames': <Object>[]}),
          ),
          matcher: isA<CollectionSharingPermanentException>(),
        ),
        (
          name: 'a 403 there keeps the refusal',
          probe: (status: 403, body: _envelope(403)),
          matcher: isA<CollectionSharingPermanentException>(),
        ),
        (
          name: 'no answer there is transient',
          probe: (status: null, body: ''),
          matcher: isA<CollectionSharingTransientException>(),
        ),
        (
          name: 'a 500 there is transient',
          probe: (status: 500, body: _envelope(500)),
          matcher: isA<CollectionSharingTransientException>(),
        ),
      ];

      for (final MapEntry(key: route, value: call) in writes.entries) {
        for (final row in probes) {
          test('$route: ${row.name}', () async {
            final remote = scripting([
              (status: 403, body: _envelope(403)),
              row.probe,
            ]);

            await expectLater(
              call(remote),
              throwsA(
                allOf(
                  row.matcher,
                  isA<CollectionSharingRemoteException>().having(
                    (e) => e.statusCode,
                    'statusCode',
                    403,
                  ),
                ),
              ),
            );
            expect(scripted.sent, hasLength(2));
            expect(scripted.sent.last, (
              method: 'GET',
              path: '$base/excluded-games',
            ));
          });
        }

        test('$route: a 403 with no envelope reads nothing more', () async {
          final remote = scripting([
            (status: 403, body: '<html>blocked</html>'),
          ]);

          await expectLater(
            call(remote),
            throwsA(isA<CollectionSharingTransientException>()),
          );
          expect(scripted.sent, hasLength(1));
        });
      }

      test('the read of the excluded games is not checked again', () async {
        final remote = scripting([(status: 403, body: _envelope(403))]);

        await expectLater(
          remote.fetchExcludedGames('h1'),
          throwsA(isA<CollectionSharingPermanentException>()),
        );
        expect(scripted.sent, hasLength(1));
      });
    });

    test('a refusal keeps its status', () async {
      final remote = answering(
        _envelope(404, {'code': 'EXCLUDED_GAME_NOT_FOUND'}),
        status: 404,
      );

      await expectLater(
        remote.restoreExcludedGame('h1', 'entry_1'),
        throwsA(
          isA<CollectionSharingNotExcludedException>().having(
            (e) => e.statusCode,
            'statusCode',
            404,
          ),
        ),
      );
    });

    test('no answer is transient', () async {
      final dio = Dio(BaseOptions(validateStatus: (_) => true))
        ..httpClientAdapter = _UnreachableAdapter();
      final remote = CollectionSharingRemoteDataSourceImpl(dio);

      await expectLater(
        remote.fetchExcludedGames('h1'),
        throwsA(
          isA<CollectionSharingTransientException>().having(
            (e) => e.statusCode,
            'statusCode',
            isNull,
          ),
        ),
      );
    });
  });
}
