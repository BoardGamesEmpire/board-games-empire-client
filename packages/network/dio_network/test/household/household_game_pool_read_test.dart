import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

// Every body below is shaped from the backend source at 3bfa6f601:
// `HouseholdGamePoolService.listGamePool` answers the shared list envelope
// under `games`, each row the `GAME_SUMMARY_SELECT` columns plus `owners`,
// each owner `{ memberId, user, collectionEntryId, platform: { id, name } }`
// with the user as `ACTOR_SELECT` (#367).

/// One owner as the game pool sends it.
Map<String, dynamic> _ownerRow({
  String memberId = 'hm_ada',
  String userId = 'u_ada',
  String entryId = 'gc_1',
  String platformId = 'pl_pc',
  String platformName = 'PC',
  Object? user = _absent,
}) => {
  'memberId': memberId,
  'collectionEntryId': entryId,
  'platform': {'id': platformId, 'name': platformName},
  'user': identical(user, _absent)
      ? {
          'id': userId,
          'username': 'ada',
          'profile': {
            'displayName': 'Ada L.',
            'avatarUrl': 'https://img.example/ada.png',
          },
        }
      : user,
};

const Object _absent = Object();

/// One game of the game pool.
Map<String, dynamic> _gameRow(
  String id, {
  String? title,
  Object? thumbnail = 'https://img.example/t.jpg',
  List<Map<String, dynamic>>? owners,
}) => {
  'id': id,
  'title': title ?? 'Game $id',
  'thumbnail': thumbnail,
  'description': 'Ignored.',
  'owners': owners ?? [_ownerRow()],
};

/// A `GET /api/households/:id/games` body.
String _body(
  List<Map<String, dynamic>> rows, {
  int page = 1,
  bool hasMore = false,
  int? totalPages,
}) => jsonEncode({
  'games': rows,
  'pagination': {
    'page': page,
    'limit': 100,
    'total': rows.length,
    'totalPages': totalPages ?? (hasMore ? page + 1 : page),
    'hasMore': hasMore,
  },
});

/// Nest's rendering of an `HttpException` carrying a message.
String _envelope(int status, String error) => jsonEncode({
  'statusCode': status,
  'message': 'Something about it.',
  'error': error,
});

typedef _Reply = ({String body, int status});

typedef _Sent = ({String path, Map<String, dynamic> query});

/// Answers each request from [answer], and records each one.
class _PagedAdapter implements HttpClientAdapter {
  _PagedAdapter(this.answer);

  final FutureOr<_Reply> Function(RequestOptions options) answer;
  final List<_Sent> sent = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    sent.add((path: options.path, query: Map.of(options.queryParameters)));
    final reply = await answer(options);
    return ResponseBody.fromString(
      reply.body,
      reply.status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late _PagedAdapter adapter;

  /// A data source over a real Dio, permissive about status as the
  /// production factory's is.
  HouseholdRemoteDataSource routed(
    FutureOr<_Reply> Function(RequestOptions options) answer,
  ) {
    adapter = _PagedAdapter(answer);
    final dio = Dio(BaseOptions(validateStatus: (_) => true))
      ..httpClientAdapter = adapter;
    return HouseholdRemoteDataSourceImpl(dio);
  }

  int pageOf(RequestOptions options) => options.queryParameters['page'] as int;

  _Reply ok(String body) => (body: body, status: 200);

  group('fetchGamePool', () {
    test('reads GET /api/households/:id/games a page at the most', () async {
      final remote = routed((_) => ok(_body([_gameRow('g1')])));

      await remote.fetchGamePool('hh 1');

      expect(adapter.sent.single.path, '/api/households/hh%201/games');
      expect(adapter.sent.single.query, {'page': 1, 'limit': 100});
    });

    test('reads every page and keeps a game once', () async {
      final remote = routed(
        (options) => ok(
          pageOf(options) == 1
              ? _body([_gameRow('A'), _gameRow('B')], hasMore: true)
              : _body([_gameRow('B'), _gameRow('C')], page: 2),
        ),
      );

      final games = await remote.fetchGamePool('hh_1');

      expect(games.map((game) => game.gameId), ['A', 'B', 'C']);
      expect(adapter.sent.map((sent) => sent.query['page']), [1, 2]);
    });

    test('an owner maps member, user, entry and platform', () async {
      final remote = routed(
        (_) => ok(
          _body([
            _gameRow(
              'g1',
              title: 'Brass',
              owners: [
                _ownerRow(),
                _ownerRow(
                  memberId: 'hm_bo',
                  entryId: 'gc_2',
                  platformId: 'pl_tt',
                  platformName: 'Tabletop',
                  user: {'id': 'u_bo', 'username': 'bo', 'profile': null},
                ),
              ],
            ),
          ]),
        ),
      );

      final game = (await remote.fetchGamePool('hh_1')).single;

      expect(game.gameId, 'g1');
      expect(game.title, 'Brass');
      expect(game.thumbnail, 'https://img.example/t.jpg');
      expect(game.owners, const [
        GamePoolOwner(
          memberId: 'hm_ada',
          userId: 'u_ada',
          collectionEntryId: 'gc_1',
          platformId: 'pl_pc',
          platformName: 'PC',
          username: 'ada',
          displayName: 'Ada L.',
          avatarUrl: 'https://img.example/ada.png',
        ),
        GamePoolOwner(
          memberId: 'hm_bo',
          userId: 'u_bo',
          collectionEntryId: 'gc_2',
          platformId: 'pl_tt',
          platformName: 'Tabletop',
          username: 'bo',
        ),
      ]);
      expect(game.owners.first.name, 'Ada L.');
      expect(game.owners.last.name, 'bo');
    });

    test('an empty thumbnail is none', () async {
      final remote = routed(
        (_) => ok(_body([_gameRow('g1', thumbnail: '')])),
      );

      expect((await remote.fetchGamePool('hh_1')).single.thumbnail, isNull);
    });

    test('a game with no owners maps to an empty list', () async {
      final remote = routed(
        (_) => ok(_body([_gameRow('g1', owners: const [])])),
      );

      expect((await remote.fetchGamePool('hh_1')).single.owners, isEmpty);
    });

    test('a household with no games is an empty list', () async {
      final remote = routed((_) => ok(_body(const [])));

      expect(await remote.fetchGamePool('hh_1'), isEmpty);
    });

    test('a row with no owners key is permanent', () async {
      final remote = routed(
        (_) => ok(_body([_gameRow('g1')..remove('owners')])),
      );

      await expectLater(
        remote.fetchGamePool('hh_1'),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
    });

    test('an owner with no user is permanent', () async {
      final remote = routed(
        (_) => ok(
          _body([
            _gameRow('g1', owners: [_ownerRow(user: null)]),
          ]),
        ),
      );

      await expectLater(
        remote.fetchGamePool('hh_1'),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
    });

    test('a 404 on the game pool is the household gone', () async {
      final remote = routed(
        (_) => (body: _envelope(404, 'Not Found'), status: 404),
      );

      await expectLater(
        remote.fetchGamePool('hh_1'),
        throwsA(
          isA<HouseholdNotFoundException>().having(
            (e) => e.statusCode,
            'statusCode',
            404,
          ),
        ),
      );
    });

    test('a 404 without the API envelope stays transient', () async {
      final remote = routed((_) => (body: '<html>', status: 404));

      await expectLater(
        remote.fetchGamePool('hh_1'),
        throwsA(isA<HouseholdRemoteTransientException>()),
      );
    });

    test('a 403 with the envelope is permanent, as the list is', () async {
      final remote = routed(
        (_) => (body: _envelope(403, 'Forbidden'), status: 403),
      );

      await expectLater(
        remote.fetchGamePool('hh_1'),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
    });

    test('a 503 is transient', () async {
      final remote = routed((_) => (body: '', status: 503));

      await expectLater(
        remote.fetchGamePool('hh_1'),
        throwsA(isA<HouseholdRemoteTransientException>()),
      );
    });

    test('a failure on a later page fails the whole read', () async {
      final remote = routed(
        (options) => pageOf(options) == 1
            ? ok(_body([_gameRow('A')], hasMore: true, totalPages: 2))
            : (body: _envelope(404, 'Not Found'), status: 404),
      );

      await expectLater(
        remote.fetchGamePool('hh_1'),
        throwsA(isA<HouseholdNotFoundException>()),
      );
    });

    test('a page past its own last page is permanent', () async {
      final remote = routed(
        (options) => ok(
          _body(
            [_gameRow('g${pageOf(options)}')],
            page: pageOf(options),
            hasMore: true,
            totalPages: 1,
          ),
        ),
      );

      await expectLater(
        remote.fetchGamePool('hh_1'),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
      expect(adapter.sent, hasLength(1));
    });

    test('a page that adds nothing new is permanent', () async {
      final remote = routed(
        (options) => ok(
          _body(
            [_gameRow('A')],
            page: pageOf(options),
            hasMore: true,
            totalPages: 5,
          ),
        ),
      );

      await expectLater(
        remote.fetchGamePool('hh_1'),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
      expect(adapter.sent, hasLength(2));
    });

    test('a cancel between pages sends no later page', () async {
      final cancel = Completer<void>();
      final remote = routed((options) {
        if (!cancel.isCompleted) cancel.complete();
        return ok(
          _body(
            [_gameRow('g${pageOf(options)}')],
            page: pageOf(options),
            hasMore: true,
            totalPages: 3,
          ),
        );
      });

      await expectLater(
        remote.fetchGamePool('hh_1', cancelled: cancel.future),
        throwsA(isA<HouseholdRemoteTransientException>()),
      );
      expect(adapter.sent, hasLength(1));
    });

    test('a cancel stops the request that is out', () async {
      final cancel = Completer<void>();
      final answered = Completer<void>();
      final remote = routed((options) async {
        if (!cancel.isCompleted) cancel.complete();
        await answered.future;
        return ok(_body([_gameRow('A')]));
      });

      await expectLater(
        remote
            .fetchGamePool('hh_1', cancelled: cancel.future)
            .timeout(const Duration(seconds: 2)),
        throwsA(isA<HouseholdRemoteTransientException>()),
      );
      expect(adapter.sent, hasLength(1));
      answered.complete();
    });

    test('an empty household id throws before any request', () async {
      final remote = routed((_) => ok(_body(const [])));

      await expectLater(remote.fetchGamePool(''), throwsArgumentError);
      expect(adapter.sent, isEmpty);
    });
  });
}
