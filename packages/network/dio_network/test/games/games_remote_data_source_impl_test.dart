import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

// Every body below is shaped from the backend source, not recorded from a
// running server. At a21cd51e, `GameService.getGames` returns bare Prisma
// rows, `getGame` adds the includes listed there, and the search service's
// `queryLocalGames` / `mapProtoGame` build each result. At 83e62bb0, the
// import controller answers the start, and `GameImportStatusService`'s
// `toBatchDto` / `toJobDto` build the poll's. A game row's columns are the
// `Game` model's at cb287e07: a `reach`, and play time in minutes with no
// unit (#602).

/// A catalog row: every scalar column of the Prisma `Game` model, which
/// `findMany` returns with no `select`.
Map<String, dynamic> _gameRow({
  String id = 'g_catan',
  String title = 'Catan',
  Object? complexity = 2.3,
  String image = 'https://cf.geekdo-images.com/catan.jpg',
  String thumbnail = 'https://cf.geekdo-images.com/catan_t.jpg',
  String contentType = 'BaseGame',
  Object? reach = 'Public',
}) => {
  'id': id,
  'title': title,
  'subtitle': 'Trade, build, settle',
  'description': 'Settle **Catan**.\n\n- Trade\n- Build',
  'image': image,
  'thumbnail': thumbnail,
  'publishYear': 1995,
  'minPlayers': 3,
  'maxPlayers': 4,
  'minPlayTime': 60,
  'maxPlayTime': 120,
  'minAge': 10,
  'complexity': complexity,
  'totalPlayCount': 12,
  'averageRating': 7.1,
  'bayesRating': 6.9,
  'ratingsCount': 120000,
  'ownedByCount': 3,
  'enrichmentSource': 'bgg',
  'frozenAt': null,
  'contentType': contentType,
  'reach': ?reach,
  'createdById': 'user_service',
  'updatedById': null,
  'deletedAt': null,
  'createdAt': '2026-09-01T10:00:00.000Z',
  'updatedAt': '2026-10-01T12:30:00.000Z',
};

/// What `GET /games/:id` adds to the row: the includes in
/// `GameService.getGame`, and the [platformGames] given, if any.
Map<String, dynamic> _detailRow({Object? platformGames}) => {
  ..._gameRow(),
  'artists': [
    {
      'id': 'ga_1',
      'role': null,
      'details': null,
      'artist': {'id': 'a_1', 'name': 'Michael Menzel'},
    },
  ],
  'categories': [
    {
      'id': 'gc_1',
      'isPrimary': true,
      'category': {'id': 'c_1', 'name': 'Negotiation'},
    },
  ],
  'designers': [
    {
      'id': 'gd_1',
      'role': null,
      'designer': {'id': 'd_1', 'name': 'Klaus Teuber'},
    },
  ],
  'families': <Object>[],
  'mechanics': [
    {
      'id': 'gm_1',
      'mechanic': {
        'id': 'm_1',
        'name': 'Dice Rolling',
        'description': null,
        'complexity': null,
      },
    },
  ],
  'publishers': <Object>[],
  'tags': <Object>[],
  'expansions': <Object>[],
  'platformGames': ?platformGames,
};

/// One of the detail's `platformGames`, as backend#791 sends it: the columns
/// `PLATFORM_GAME_DETAIL_SELECT` names (`libs/api/game` at `b1019ab3`).
Map<String, dynamic> _platformGameRow({
  String id = 'pg_1',
  String platformId = 'plat_tabletop',
  String platformName = 'Tabletop',
}) => {
  'id': id,
  'gameId': 'g_catan',
  'image': null,
  'thumbnail': null,
  'minPlayers': null,
  'maxPlayers': null,
  'minPlayTime': null,
  'maxPlayTime': null,
  'supportsSolo': false,
  'supportsLocal': false,
  'supportsOnline': false,
  'hasAsyncPlay': false,
  'hasRealtime': false,
  'hasTutorial': false,
  'createdAt': '2026-01-02T03:04:05.000Z',
  'updatedAt': '2026-02-03T04:05:06.000Z',
  'platform': {
    'id': platformId,
    'name': platformName,
    'abbreviation': null,
    'platformType': 'Tabletop',
  },
};

/// The Game [_gameRow] maps to.
final _catan = Game(
  id: 'g_catan',
  title: 'Catan',
  subtitle: 'Trade, build, settle',
  description: 'Settle **Catan**.\n\n- Trade\n- Build',
  image: 'https://cf.geekdo-images.com/catan.jpg',
  thumbnail: 'https://cf.geekdo-images.com/catan_t.jpg',
  publishYear: 1995,
  minPlayers: 3,
  maxPlayers: 4,
  minPlayTime: 60,
  maxPlayTime: 120,
  minAge: 10,
  complexity: 2.3,
  totalPlayCount: 12,
  averageRating: 7.1,
  bayesRating: 6.9,
  ratingsCount: 120000,
  ownedByCount: 3,
  createdById: 'user_service',
  createdAt: DateTime.utc(2026, 9, 1, 10),
  updatedAt: DateTime.utc(2026, 10, 1, 12, 30),
);

String _catalogBody(
  List<Map<String, dynamic>> rows, {
  int page = 1,
  int limit = 100,
  bool hasMore = false,
}) => jsonEncode({
  'games': rows,
  'pagination': {
    'page': page,
    'limit': limit,
    'total': rows.length,
    'totalPages': 1,
    'hasMore': hasMore,
  },
});

/// A game summary, as `GET /games/random` and the game pool sample send it:
/// the `GAME_SUMMARY_SELECT` columns and no others. The thumbnail and the
/// description are nullable columns.
Map<String, dynamic> _summaryRow({
  String id = 'g_catan',
  String title = 'Catan',
  Object? thumbnail = 'https://cf.geekdo-images.com/catan_t.jpg',
  Object? description = 'Settle **Catan**.',
}) => {
  'id': id,
  'title': title,
  'thumbnail': thumbnail,
  'description': description,
};

/// A local search result, as `queryLocalGames` maps a row: the Platform's id
/// in `platforms[].externalId`, stored enum names, `inSystem: true`.
Map<String, dynamic> _localHit({String id = 'g_catan'}) => {
  'externalId': id,
  'title': 'Catan',
  'contentType': 'BaseGame',
  'yearPublished': 1995,
  'thumbnailUrl': 'https://cf.geekdo-images.com/catan_t.jpg',
  'sourceUrl': 'https://boardgamegeek.com/boardgame/13',
  'averageRating': 7.1,
  'minPlayers': 3,
  'maxPlayers': 4,
  'inSystem': true,
  'gameId': id,
  'platforms': [
    {
      'externalId': 'plat_tabletop',
      'name': 'Tabletop',
      'platformType': 'Tabletop',
    },
  ],
  'availableReleases': <Object>[],
};

/// A DataGateway result, as `mapProtoGame` maps a coordinator frame: proto
/// enum names, and `gameId` only when the server holds the game.
Map<String, dynamic> _gatewayHit({
  String externalId = '13',
  String title = 'Catan',
  bool inSystem = false,
  String? gameId,
  String contentType = 'CONTENT_TYPE_EXPANSION',
  String thumbnailUrl = '',
  String? summary,
}) => {
  'externalId': externalId,
  'title': title,
  'contentType': contentType,
  'yearPublished': 1996,
  'thumbnailUrl': thumbnailUrl,
  'summary': ?summary,
  'sourceUrl': 'https://boardgamegeek.com/boardgame/$externalId',
  'minPlayers': 2,
  'maxPlayers': 6,
  'baseGameExternalId': '13',
  'inSystem': inSystem,
  'gameId': ?gameId,
  'platforms': [
    {
      'externalId': 'bgg-tabletop',
      'name': 'Board game',
      'abbreviation': 'BG',
      'platformType': 'PLATFORM_TYPE_TABLETOP',
    },
  ],
  'availableReleases': <Object>[],
};

/// Nest's rendering of an `HttpException` carrying a message.
String _envelope(int status, String error) => jsonEncode({
  'statusCode': status,
  'message': 'Something about it.',
  'error': error,
});

/// The envelope a deadlock that outlived the server's retry is rendered as.
final String _retryable409 = jsonEncode({
  'statusCode': 409,
  'message': 'm',
  'error': 'Conflict',
  'retryable': true,
});

/// The import batch every import body names: the server mints a v4 UUID.
const _batch = '0b7c2f9e-3a41-4c8e-9d2a-5f6b7c8d9e0f';

/// The correlation id an import is started with.
const _corr = '5a1e4b3c-2d6f-4a8b-9c0d-1e2f3a4b5c6d';

/// What `POST /games/import` answers once the import is queued.
String _receiptBody() => jsonEncode({
  'message': 'Import queued',
  'batchId': _batch,
  'baseJobId': 'job_base',
  'expansionJobIds': <String>[],
  'correlationId': _corr,
});

/// One job of a polled batch, as `toJobDto` maps a `Job` row: the result's
/// fields only once the job has one, and `undefined` left out.
///
/// As the server sends it since backend#971: `origin`, and no `isExpansion`.
/// The requested job is `job_base`, the receipt's `baseJobId`. Every other
/// job hangs off it, an added base game with ids of its own.
Map<String, dynamic> _jobRow({
  String status = 'Running',
  String? gameId,
  String? gameTitle,
  Object? platformGames,
  String? errorCode,
  String origin = 'Requested',
}) {
  final requested = origin == 'Requested';
  final (jobId, externalId) = switch (origin) {
    'Requested' => ('job_base', '926'),
    'AddedBaseGame' => ('job_added_base', '13'),
    _ => ('job_expansion', '927'),
  };
  return {
    'jobId': jobId,
    'status': status,
    'origin': origin,
    'parentJobId': requested ? null : 'job_base',
    // The coordinator snapshots the requested expansions on the requested
    // game's job only.
    if (requested) 'requestedExpansions': <String>[],
    'externalId': externalId,
    'gameId': ?gameId,
    'gameTitle': ?gameTitle,
    // A completed job's result stores its thumbnail, null or not.
    if (gameId != null) 'thumbnail': null,
    'platformGames': ?platformGames,
    'errorCode': ?errorCode,
    if (errorCode != null)
      'error': 'Fetching game data from the gateway failed.',
    'startedAt': status == 'Pending' ? null : '2026-10-26T10:00:00.000Z',
    'completedAt': const {'Pending', 'Running'}.contains(status)
        ? null
        : '2026-10-26T10:00:04.000Z',
  };
}

/// What `GET /games/import/:batchId` answers.
String _batchBody({
  String status = 'Running',
  List<Map<String, dynamic>>? jobs,
}) => jsonEncode({
  'batchId': _batch,
  'correlationId': _corr,
  'status': status,
  'jobs': jobs ?? [_jobRow()],
});

/// One request as the transport received it.
typedef _Sent = ({
  String method,
  String path,
  Map<String, dynamic> query,
  Duration? receiveTimeout,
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
      receiveTimeout: options.receiveTimeout,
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

void main() {
  late _RecordingAdapter adapter;

  /// A data source over a real Dio, permissive about status and holding the
  /// production factories' ten-second receive timeout.
  GamesRemoteDataSource answering(String body, {int status = 200}) {
    adapter = _RecordingAdapter(body, status);
    final dio = Dio(
      BaseOptions(
        validateStatus: (_) => true,
        receiveTimeout: const Duration(seconds: 10),
      ),
    )..httpClientAdapter = adapter;
    return GamesRemoteDataSourceImpl(dio);
  }

  group('fetchPage', () {
    test('reads a catalog row and the paging', () async {
      final remote = answering(_catalogBody([_gameRow()], hasMore: true));

      final page = await remote.fetchPage();

      expect(page.items, [_catan]);
      expect(page.meta.hasMore, isTrue);
    });

    test('asks for the page and limit it was given', () async {
      final remote = answering(_catalogBody([]));

      await remote.fetchPage(page: 3, limit: 50);

      expect(adapter.sent.single.method, 'GET');
      expect(adapter.sent.single.path, '/api/games');
      expect(adapter.sent.single.query, {'page': 3, 'limit': 50});
    });

    test('newest sends sort=newest', () async {
      final remote = answering(_catalogBody([]));

      await remote.fetchPage(limit: 10, sort: GameSort.newest);

      expect(adapter.sent.single.path, '/api/games');
      expect(adapter.sent.single.query, {
        'page': 1,
        'limit': 10,
        'sort': 'newest',
      });
    });

    test("title sends no sort, as the server's default", () async {
      final remote = answering(_catalogBody([]));

      await remote.fetchPage(limit: 10);

      expect(adapter.sent.single.query, {'page': 1, 'limit': 10});
      expect(adapter.sent.single.query, isNot(contains('sort')));
    });

    test('reads a float column the server sent as a whole number', () async {
      final remote = answering(_catalogBody([_gameRow(complexity: 3)]));

      final game = (await remote.fetchPage()).items.single;

      expect(game.complexity, 3.0);
    });

    test("reads each row's base games, with isStandalone per link", () async {
      final remote = answering(
        _catalogBody([
          {
            ..._gameRow(),
            'baseGames': [
              {'gameId': 'b1', 'isStandalone': false},
              {'gameId': 'b2', 'isStandalone': true},
            ],
          },
        ]),
      );

      final game = (await remote.fetchPage()).items.single;

      expect(game.baseGames, const [
        ExpansionLink(gameId: 'b1', isStandalone: false),
        ExpansionLink(gameId: 'b2', isStandalone: true),
      ]);
    });

    test('a row without baseGames has none', () async {
      final remote = answering(_catalogBody([_gameRow()]));

      final game = (await remote.fetchPage()).items.single;

      expect(game.baseGames, isEmpty);
    });

    test('reads an empty image or thumbnail as none', () async {
      // The server's own search treats an empty thumbnail as none
      // (`game.thumbnail || undefined`), so the column can hold one.
      final remote = answering(
        _catalogBody([_gameRow(image: '', thumbnail: '')]),
      );

      final game = (await remote.fetchPage()).items.single;

      expect((game.image, game.thumbnail), (null, null));
    });

    test('degrades names it does not know rather than failing the page', () {
      final remote = answering(
        _catalogBody([_gameRow(contentType: 'Miniature', reach: 'Guild')]),
      );

      return expectLater(
        remote.fetchPage().then((page) => page.items.single),
        completion(
          isA<Game>()
              .having((g) => g.contentType, 'type', ContentType.unknown)
              .having((g) => g.reach, 'reach', Reach.unknown),
        ),
      );
    });

    test('reads a row with no reach as unknown', () {
      final remote = answering(_catalogBody([_gameRow(reach: null)]));
      return expectLater(
        remote.fetchPage().then((page) => page.items.single.reach),
        completion(Reach.unknown),
      );
    });

    test('refuses a page the server would reject, before sending it', () {
      final remote = answering(_catalogBody([]));

      expect(() => remote.fetchPage(page: 0), throwsArgumentError);
      expect(() => remote.fetchPage(limit: 0), throwsArgumentError);
      expect(() => remote.fetchPage(limit: 101), throwsArgumentError);
      expect(
        () => remote.fetchPage(page: 1002),
        throwsArgumentError,
      );
      // (page - 1) * limit is 2^63 here, which wraps negative on the VM and
      // would pass a multiplying check.
      expect(
        () => remote.fetchPage(page: (1 << 62) + 1, limit: 2),
        throwsArgumentError,
      );
      expect(adapter.sent, isEmpty);
    });

    test('a 404 from the list route is transient, envelope or not', () {
      final remote = answering(_envelope(404, 'Not Found'), status: 404);

      expect(remote.fetchPage(), throwsA(isA<GamesRemoteTransientException>()));
    });

    test('a body that is not the catalog envelope is permanent', () {
      final remote = answering(jsonEncode({'rows': <Object>[]}));

      expect(remote.fetchPage(), throwsA(isA<GamesRemotePermanentException>()));
    });
  });

  group('fetchRandom', () {
    test('reads GET /api/games/random?size=10', () async {
      final remote = answering(
        jsonEncode({
          'games': [
            _summaryRow(),
            _summaryRow(id: 'g_azul', title: 'Azul', thumbnail: ''),
            _summaryRow(id: 'g_brass', title: 'Brass', thumbnail: null),
          ],
        }),
      );

      final games = await remote.fetchRandom();

      expect(adapter.sent.single.method, 'GET');
      expect(adapter.sent.single.path, '/api/games/random');
      expect(adapter.sent.single.query, {'size': 10});
      // The description is dropped, and an empty thumbnail is none.
      expect(games, const [
        GameSummary(
          id: 'g_catan',
          title: 'Catan',
          thumbnail: 'https://cf.geekdo-images.com/catan_t.jpg',
        ),
        GameSummary(id: 'g_azul', title: 'Azul'),
        GameSummary(id: 'g_brass', title: 'Brass'),
      ]);
    });

    test('asks for the size it was given', () async {
      final remote = answering(jsonEncode({'games': <Object>[]}));

      await remote.fetchRandom(size: 50);

      expect(adapter.sent.single.query, {'size': 50});
    });

    test('an empty sample is a sample, not a failure', () async {
      final remote = answering(jsonEncode({'games': <Object>[]}));

      expect(await remote.fetchRandom(), isEmpty);
    });

    test('refuses size 0 and 51, before sending it', () {
      final remote = answering(jsonEncode({'games': <Object>[]}));

      expect(() => remote.fetchRandom(size: 0), throwsArgumentError);
      expect(() => remote.fetchRandom(size: 51), throwsArgumentError);
      expect(adapter.sent, isEmpty);
    });

    test('fetchRandom 403 with envelope is a forbidden read', () {
      final remote = answering(_envelope(403, 'Forbidden'), status: 403);

      expect(remote.fetchRandom(), throwsA(isA<GamesForbiddenException>()));
    });

    test('a 403 without the envelope came from a proxy, so it is '
        'transient', () {
      final remote = answering('<html>Forbidden</html>', status: 403);

      expect(
        remote.fetchRandom(),
        throwsA(isA<GamesRemoteTransientException>()),
      );
    });

    test('fetchRandom 404 with envelope is transient: a list route is never '
        'absent', () {
      final remote = answering(_envelope(404, 'Not Found'), status: 404);

      expect(
        remote.fetchRandom(),
        throwsA(isA<GamesRemoteTransientException>()),
      );
    });

    test('a row with no id is permanent', () {
      final remote = answering(
        jsonEncode({
          'games': [
            {'title': 'Catan'},
          ],
        }),
      );

      expect(
        remote.fetchRandom(),
        throwsA(isA<GamesRemotePermanentException>()),
      );
    });

    test('a body with no games array is permanent', () {
      final remote = answering(jsonEncode({'sample': <Object>[]}));

      expect(
        remote.fetchRandom(),
        throwsA(isA<GamesRemotePermanentException>()),
      );
    });
  });

  group('fetchGame', () {
    test('reads the game and drops the nested relations', () async {
      final remote = answering(jsonEncode({'game': _detailRow()}));

      final read = await remote.fetchGame('g_catan');

      expect(read.game, _catan);
      expect(adapter.sent.single.path, '/api/games/g_catan');
    });

    test("reads the detail's base games from its linked-game rows", () async {
      final remote = answering(
        jsonEncode({
          'game': {
            ..._detailRow(),
            'baseGames': [
              {
                'gameId': 'b1',
                'isStandalone': true,
                'game': {
                  'id': 'b1',
                  'title': 'Base',
                  'thumbnail': null,
                  'contentType': 'BaseGame',
                },
              },
            ],
          },
        }),
      );

      final read = await remote.fetchGame('g_catan');

      expect(read.game.baseGames, const [
        ExpansionLink(gameId: 'b1', isStandalone: true),
      ]);
    });

    test('has no platform games while the server sends none', () async {
      final remote = answering(jsonEncode({'game': _detailRow()}));

      final read = await remote.fetchGame('g_catan');

      expect(read.platformGames, isEmpty);
    });

    test('has no platform games when the server sends an empty list: a game '
        'on no platform, or one the caller may not read them for', () async {
      final remote = answering(
        jsonEncode({'game': _detailRow(platformGames: <Object>[])}),
      );

      final read = await remote.fetchGame('g_catan');

      expect(read.game, _catan);
      expect(read.platformGames, isEmpty);
    });

    test('reads the platform games once the server sends them', () async {
      final remote = answering(
        jsonEncode({
          'game': _detailRow(
            platformGames: [
              {
                ..._platformGameRow(),
                'minPlayers': 3,
                'supportsSolo': true,
                // The column can hold an empty string, as the game's can.
                'image': '',
              },
            ],
          ),
        }),
      );

      final read = await remote.fetchGame('g_catan');

      expect(read.platformGames, [
        PlatformGame(
          id: 'pg_1',
          gameId: 'g_catan',
          platformId: 'plat_tabletop',
          platformName: 'Tabletop',
          platformType: PlatformType.tabletop,
          minPlayers: 3,
          supportsSolo: true,
          createdAt: DateTime.utc(2026, 1, 2, 3, 4, 5),
          updatedAt: DateTime.utc(2026, 2, 3, 4, 5, 6),
        ),
      ]);
    });

    test("reads each platform game's type", () async {
      Map<String, dynamic> withPlatform(String id, Map<String, dynamic> p) => {
        ..._platformGameRow(id: id),
        'platform': {'id': 'plat_$id', 'name': 'P', ...p},
      };

      final remote = answering(
        jsonEncode({
          'game': _detailRow(
            platformGames: [
              withPlatform('pg_a', {'platformType': 'Tabletop'}),
              withPlatform('pg_b', {'platformType': 'Hovercraft'}),
              withPlatform('pg_c', {}),
              withPlatform('pg_d', {'platformType': 7}),
            ],
          ),
        }),
      );

      final read = await remote.fetchGame('g_catan');

      expect(read.platformGames.map((pg) => pg.platformType), [
        PlatformType.tabletop,
        PlatformType.unknown,
        null,
        null,
      ]);
    });

    test('skips a platform game it cannot read, and still reads the '
        'game', () async {
      final remote = answering(
        jsonEncode({
          'game': _detailRow(
            platformGames: [
              {..._platformGameRow()}..remove('createdAt'),
              _platformGameRow(id: 'pg_2'),
              {..._platformGameRow(id: 'pg_3'), 'platform': null},
              {..._platformGameRow(id: 'pg_4'), 'updatedAt': 'yesterday'},
            ],
          ),
        }),
      );

      final read = await remote.fetchGame('g_catan');

      expect(read.platformGames.map((pg) => pg.id), ['pg_2']);
      expect(read.game.id, 'g_catan');
    });

    test('keeps the order the server sent', () async {
      final remote = answering(
        jsonEncode({
          'game': _detailRow(
            platformGames: [
              _platformGameRow(
                id: 'pg_b',
                platformId: 'plat_bga',
                platformName: 'Board Game Arena',
              ),
              _platformGameRow(id: 'pg_a'),
            ],
          ),
        }),
      );

      final read = await remote.fetchGame('g_catan');

      expect(read.platformGames.map((pg) => pg.id), ['pg_b', 'pg_a']);
      expect(read.platformGames.map((pg) => pg.platformName), [
        'Board Game Arena',
        'Tabletop',
      ]);
    });

    test('an application 404 is a missing game', () {
      final remote = answering(_envelope(404, 'Not Found'), status: 404);

      expect(remote.fetchGame('g_gone'), throwsA(isA<GameNotFoundException>()));
    });

    test('an application 403 is a game the caller may not read', () {
      final remote = answering(_envelope(403, 'Forbidden'), status: 403);

      expect(
        remote.fetchGame('g_private'),
        throwsA(isA<GamesForbiddenException>()),
      );
    });

    test('a 404 without the envelope came from a proxy, so it is '
        'transient', () {
      final remote = answering('<html>Not Found</html>', status: 404);

      expect(
        remote.fetchGame('g_catan'),
        throwsA(isA<GamesRemoteTransientException>()),
      );
    });

    test('a 409 saying retryable: true is transient', () {
      final remote = answering(_retryable409, status: 409);

      expect(
        remote.fetchGame('g_catan'),
        throwsA(
          isA<GamesRemoteTransientException>().having(
            (e) => e.statusCode,
            'statusCode',
            409,
          ),
        ),
      );
    });

    test('any other 409 is permanent', () {
      final remote = answering(_envelope(409, 'Conflict'), status: 409);

      expect(
        remote.fetchGame('g_catan'),
        throwsA(isA<GamesRemotePermanentException>()),
      );
    });

    test('a 407 is transient', () {
      final remote = answering('', status: 407);

      expect(
        remote.fetchGame('g_catan'),
        throwsA(
          isA<GamesRemoteTransientException>().having(
            (e) => e.statusCode,
            'statusCode',
            407,
          ),
        ),
      );
    });

    test('refuses an id that is not one path segment', () {
      final remote = answering(jsonEncode({'game': _detailRow()}));

      expect(() => remote.fetchGame(''), throwsArgumentError);
      expect(() => remote.fetchGame('a/b'), throwsArgumentError);
      expect(() => remote.fetchGame('x' * 129), throwsArgumentError);
      expect(adapter.sent, isEmpty);
    });
  });

  group('search', () {
    String searchBody() => jsonEncode({
      'correlationId': 'c-1',
      'resultsBySource': {
        'local': [_localHit()],
        'dg_bgg': [
          _gatewayHit(inSystem: true, gameId: 'g_catan'),
          _gatewayHit(externalId: '926', title: 'Catan: Seafarers'),
        ],
      },
      'errors': {
        'dg_igdb': {'message': 'Unknown error'},
      },
      'rateLimitedSources': ['dg_steam'],
      'unavailableSources': ['dg_down'],
    });

    test('reads a local result, named the stored way', () async {
      final remote = answering(searchBody());

      final results = await remote.search('catan');

      expect(results.local, [
        const GameSearchHit(
          externalId: 'g_catan',
          title: 'Catan',
          contentType: ContentType.baseGame,
          gameId: 'g_catan',
          yearPublished: 1995,
          minPlayers: 3,
          maxPlayers: 4,
          thumbnailUrl: 'https://cf.geekdo-images.com/catan_t.jpg',
          platforms: [
            GameSearchPlatform(
              name: 'Tabletop',
              platformType: PlatformType.tabletop,
            ),
          ],
        ),
      ]);
    });

    test('reads a DataGateway result, named the proto way', () async {
      final remote = answering(searchBody());

      final hits = (await remote.search('catan')).byDataGateway['dg_bgg']!;

      expect(
        hits[1],
        const GameSearchHit(
          externalId: '926',
          title: 'Catan: Seafarers',
          contentType: ContentType.expansion,
          yearPublished: 1996,
          minPlayers: 2,
          maxPlayers: 6,
          platforms: [
            GameSearchPlatform(
              name: 'Board game',
              abbreviation: 'BG',
              platformType: PlatformType.tabletop,
            ),
          ],
        ),
      );
    });

    test(
      'keeps the game id of a DataGateway result the server holds',
      () async {
        final remote = answering(searchBody());

        final hits = (await remote.search('catan')).byDataGateway['dg_bgg']!;

        expect(hits[0].gameId, 'g_catan');
        expect(hits[1].isOnServer, isFalse);
      },
    );

    Future<GameSearchHit> hitWith({String? summary}) async {
      final remote = answering(
        jsonEncode({
          'correlationId': 'c-1',
          'resultsBySource': {
            'dg_bgg': [_gatewayHit(summary: summary)],
          },
        }),
      );
      return (await remote.search('catan')).byDataGateway['dg_bgg']!.single;
    }

    test("search reads a DataGateway result's summary", () async {
      expect((await hitWith(summary: '**Big** box')).summary, '**Big** box');
    });

    test('search reads no summary as null', () async {
      expect((await hitWith()).summary, isNull);
    });

    test('search reads an empty summary as null', () async {
      expect((await hitWith(summary: '')).summary, isNull);
    });

    test('names every source that did not answer, by how', () async {
      final remote = answering(searchBody());

      final results = await remote.search('catan');

      expect(results.failedDataGateways, {'dg_igdb'});
      expect(results.rateLimitedDataGateways, {'dg_steam'});
      expect(results.unavailableDataGateways, {'dg_down'});
    });

    test('reads a search with no local results and nothing missing', () async {
      final remote = answering(
        jsonEncode({
          'correlationId': 'c-2',
          'resultsBySource': <String, dynamic>{},
        }),
      );

      final results = await remote.search('zzz');

      expect(results, const GameSearchResults());
    });

    test('sends the query, the page and both filters by their stored '
        'names', () async {
      final remote = answering(searchBody());

      await remote.search(
        'catan',
        limit: 10,
        offset: 20,
        filter: const GameSearchFilter(
          contentTypes: {ContentType.baseGame, ContentType.standaloneExpansion},
          platformTypes: {PlatformType.tabletop, PlatformType.pc},
        ),
      );

      final sent = adapter.sent.single;
      expect(sent.path, '/api/games/search');
      expect(sent.query, {
        'query': 'catan',
        'limit': 10,
        'offset': 20,
        'contentTypes': 'BaseGame,StandaloneExpansion',
        'platformTypes': 'Tabletop,PC',
      });
    });

    test('leaves an empty filter out', () async {
      final remote = answering(searchBody());

      await remote.search('catan');

      expect(adapter.sent.single.query, {
        'query': 'catan',
        'limit': GamesRemoteDataSource.searchPageSize,
        'offset': 0,
      });
    });

    test('sends each range that narrows, and keeps-unknown only as '
        'true', () async {
      final remote = answering(searchBody());

      await remote.search(
        'catan',
        filter: const GameSearchFilter(
          publishYear: GameSearchRange(
            min: -3000,
            max: 500,
            includeUnknown: true,
          ),
          playerCount: GameSearchRange(min: 5),
          playTime: GameSearchRange(max: 120),
        ),
      );

      expect(adapter.sent.single.query, {
        'query': 'catan',
        'limit': 20,
        'offset': 0,
        'publishYearMin': -3000,
        'publishYearMax': 500,
        'publishYearIncludeUnknown': 'true',
        'playerCountMin': 5,
        'playTimeMax': 120,
      });
    });

    test('leaves out a range with no bound, even when it keeps unknown '
        'values', () async {
      final remote = answering(searchBody());

      await remote.search(
        'catan',
        filter: const GameSearchFilter(
          playTime: GameSearchRange(includeUnknown: true),
        ),
      );

      expect(adapter.sent.single.query, {
        'query': 'catan',
        'limit': GamesRemoteDataSource.searchPageSize,
        'offset': 0,
      });
    });

    test('refuses a reversed range before sending', () {
      final remote = answering(searchBody());
      const reversed = GameSearchRange(min: 5, max: 3);

      for (final filter in const [
        GameSearchFilter(publishYear: reversed),
        GameSearchFilter(playerCount: reversed),
        GameSearchFilter(playTime: reversed),
      ]) {
        expect(
          () => remote.search('x', filter: filter),
          throwsArgumentError,
          reason: '$filter',
        );
      }
      expect(adapter.sent, isEmpty);
    });

    test("refuses a bound past the server's limits", () async {
      final remote = answering(searchBody());

      for (final filter in const [
        GameSearchFilter(playerCount: GameSearchRange(min: 0)),
        GameSearchFilter(playTime: GameSearchRange(min: -1)),
        GameSearchFilter(publishYear: GameSearchRange(max: 2147483648)),
      ]) {
        expect(
          () => remote.search('x', filter: filter),
          throwsArgumentError,
          reason: '$filter',
        );
      }
      expect(adapter.sent, isEmpty);

      await remote.search(
        'x',
        filter: const GameSearchFilter(
          publishYear: GameSearchRange(min: -2147483648),
        ),
      );
      expect(adapter.sent.single.query['publishYearMin'], -2147483648);
    });

    test('reads the DataGateways the filter skipped', () async {
      final skipped = answering(
        jsonEncode({
          'correlationId': 'c-3',
          'resultsBySource': {'local': <Object>[]},
          'unfilterableSources': ['dg_bgg', 'dg_igdb'],
        }),
      );
      expect((await skipped.search('catan')).unfilterableDataGateways, {
        'dg_bgg',
        'dg_igdb',
      });

      final none = answering(searchBody());
      expect((await none.search('catan')).unfilterableDataGateways, isEmpty);
    });

    test("waits longer than the server's 15-second cutoff", () async {
      final remote = answering(searchBody());

      await remote.search('catan');

      expect(
        adapter.sent.single.receiveTimeout,
        greaterThan(const Duration(seconds: 15)),
      );
    });

    test('refuses a filter naming an unknown type, and a page out of '
        'range', () {
      final remote = answering(searchBody());

      expect(
        () => remote.search(
          'x',
          filter: const GameSearchFilter(contentTypes: {ContentType.unknown}),
        ),
        throwsArgumentError,
      );
      expect(
        () => remote.search(
          'x',
          filter: const GameSearchFilter(platformTypes: {PlatformType.unknown}),
        ),
        throwsArgumentError,
      );
      expect(() => remote.search('x', limit: 0), throwsArgumentError);
      expect(() => remote.search('x', offset: -1), throwsArgumentError);
      expect(adapter.sent, isEmpty);
    });

    test('search sends source fields only when the choice narrows', () async {
      final remote = answering(searchBody());

      await remote.search('catan');
      await remote.search('catan', sources: GameSearchSources.serverOnly);
      await remote.search(
        'catan',
        sources: const GameSearchSources(
          thisServer: true,
          gatewayIds: {'b', 'a'},
        ),
      );
      await remote.search(
        'catan',
        sources: const GameSearchSources(gatewayIds: {'b', 'a'}),
      );

      final [none, serverOnly, serverAndNamed, named] = [
        for (final sent in adapter.sent) sent.query,
      ];
      for (final key in ['includeLocal', 'includeExternal', 'gatewayIds']) {
        expect(none, isNot(contains(key)));
      }
      expect(serverOnly, containsPair('includeExternal', 'false'));
      expect(serverOnly, isNot(contains('includeLocal')));
      expect(serverOnly, isNot(contains('gatewayIds')));
      expect(serverAndNamed, containsPair('gatewayIds', 'a,b'));
      expect(serverAndNamed, isNot(contains('includeLocal')));
      expect(serverAndNamed, isNot(contains('includeExternal')));
      expect(named, containsPair('gatewayIds', 'a,b'));
      expect(named, containsPair('includeLocal', 'false'));
    });

    test('search refuses a blank DataGateway id before sending', () {
      final remote = answering(searchBody());

      expect(
        () => remote.search(
          'x',
          sources: const GameSearchSources(gatewayIds: {''}),
        ),
        throwsArgumentError,
      );
      expect(adapter.sent, isEmpty);
    });

    test("a 403 keeps the server's message as apiMessage", () {
      final remote = answering(
        jsonEncode({
          'statusCode': 403,
          'message': 'Searching beyond this server is not available to you.',
          'error': 'Forbidden',
        }),
        status: 403,
      );

      expect(
        remote.search('catan'),
        throwsA(
          isA<GamesForbiddenException>().having(
            (e) => e.apiMessage,
            'apiMessage',
            'Searching beyond this server is not available to you.',
          ),
        ),
      );
    });

    test('a 404 from the search route is transient, envelope or not', () {
      final remote = answering(_envelope(404, 'Not Found'), status: 404);

      expect(
        remote.search('catan'),
        throwsA(isA<GamesRemoteTransientException>()),
      );
    });
  });

  group('fetchExpansions', () {
    test('sends gatewayId and externalId for a DataGateway result', () async {
      final remote = answering(
        jsonEncode({
          'resultsBySource': {
            'bgg': [_gatewayHit(inSystem: true, gameId: 'g1')],
          },
          'unavailableSources': ['igdb'],
        }),
      );

      final results = await remote.fetchExpansions(
        const GameExpansionsTarget.dataGateway(
          gatewayId: 'bgg',
          externalId: '13',
        ),
      );

      final sent = adapter.sent.single;
      expect(sent.method, 'GET');
      expect(sent.path, '/api/games/search/expansions');
      expect(sent.query, {'gatewayId': 'bgg', 'externalId': '13'});
      expect(results.byDataGateway['bgg']!.single.gameId, 'g1');
      expect(results.unavailableDataGateways, {'igdb'});
    });

    test('sends gameId for a game on the server', () async {
      final remote = answering(
        jsonEncode({'resultsBySource': <String, Object>{}}),
      );

      final results = await remote.fetchExpansions(
        const GameExpansionsTarget.game('g1'),
      );

      expect(adapter.sent.single.query, {'gameId': 'g1'});
      expect(results.byDataGateway, isEmpty);
    });

    test('maps a 403 to GamesForbiddenException', () {
      final remote = answering(_envelope(403, 'Forbidden'), status: 403);

      expect(
        remote.fetchExpansions(const GameExpansionsTarget.game('g1')),
        throwsA(isA<GamesForbiddenException>()),
      );
    });

    test('maps a 404 for a game to GameNotFoundException', () {
      final remote = answering(_envelope(404, 'Not Found'), status: 404);

      expect(
        remote.fetchExpansions(const GameExpansionsTarget.game('g_gone')),
        throwsA(isA<GameNotFoundException>()),
      );
    });

    test('waits as long as a search', () async {
      final remote = answering(
        jsonEncode({'resultsBySource': <String, Object>{}}),
      );

      await remote.fetchExpansions(const GameExpansionsTarget.game('g1'));

      expect(
        adapter.sent.single.receiveTimeout,
        GamesRemoteDataSourceImpl.searchReceiveTimeout,
      );
    });

    test('refuses a malformed game id before the request', () {
      final remote = answering(
        jsonEncode({'resultsBySource': <String, Object>{}}),
      );

      expect(
        () => remote.fetchExpansions(const GameExpansionsTarget.game('a/b')),
        throwsArgumentError,
      );
      expect(
        () => remote.fetchExpansions(const GameExpansionsTarget.game('')),
        throwsArgumentError,
      );
      expect(adapter.sent, isEmpty);
    });

    test('refuses an empty gateway or external id before the request', () {
      final remote = answering(
        jsonEncode({'resultsBySource': <String, Object>{}}),
      );

      expect(
        () => remote.fetchExpansions(
          const GameExpansionsTarget.dataGateway(
            gatewayId: '',
            externalId: '13',
          ),
        ),
        throwsArgumentError,
      );
      expect(
        () => remote.fetchExpansions(
          const GameExpansionsTarget.dataGateway(
            gatewayId: 'bgg',
            externalId: '',
          ),
        ),
        throwsArgumentError,
      );
      expect(adapter.sent, isEmpty);
    });
  });

  group('import', () {
    Future<GameImportReceipt> start(GamesRemoteDataSource remote) =>
        remote.startImport(
          gatewayId: 'dg_bgg',
          externalId: '926',
          correlationId: _corr,
        );

    test('startImport sends the three fields and reads the receipt', () async {
      final remote = answering(_receiptBody(), status: 201);

      final receipt = await start(remote);

      final sent = adapter.sent.single;
      expect(sent.method, 'POST');
      expect(sent.path, '/api/games/import');
      expect(sent.data, {
        'gatewayId': 'dg_bgg',
        'externalId': '926',
        'correlationId': _corr,
      });
      expect(
        receipt,
        const GameImportReceipt(
          batchId: _batch,
          baseJobId: 'job_base',
          correlationId: _corr,
        ),
      );
    });

    test(
      'startImport sends expansionExternalIds when there are some',
      () async {
        final remote = answering(_receiptBody(), status: 201);

        await remote.startImport(
          gatewayId: 'dg_bgg',
          externalId: '926',
          correlationId: _corr,
          expansionExternalIds: const ['21', '22'],
        );

        expect(
          (adapter.sent.single.data!
              as Map<String, dynamic>)['expansionExternalIds'],
          [
            '21',
            '22',
          ],
        );
      },
    );

    test('startImport leaves expansionExternalIds out when there are '
        'none', () async {
      final remote = answering(_receiptBody(), status: 201);

      await start(remote);

      expect(
        (adapter.sent.single.data! as Map<String, dynamic>).containsKey(
          'expansionExternalIds',
        ),
        isFalse,
      );
    });

    test('the poll reads parentJobId', () async {
      final remote = answering(
        _batchBody(
          jobs: [
            _jobRow(),
            _jobRow(status: 'Pending', origin: 'ChosenExpansion'),
          ],
        ),
      );

      final jobs = (await remote.fetchImport(_batch)).jobs;

      expect(jobs[0].parentJobId, isNull);
      expect(jobs[1].parentJobId, 'job_base');
    });

    test('startImport refuses a correlation id that is not a UUID, before '
        'sending', () {
      final remote = answering(_receiptBody(), status: 201);

      expect(
        () => remote.startImport(
          gatewayId: 'dg_bgg',
          externalId: '926',
          correlationId: 'ck1abc',
        ),
        throwsArgumentError,
      );
      expect(adapter.sent, isEmpty);
    });

    test('startImport refuses an empty gateway or external id, before '
        'sending', () {
      final remote = answering(_receiptBody(), status: 201);

      expect(
        () => remote.startImport(
          gatewayId: '',
          externalId: '926',
          correlationId: _corr,
        ),
        throwsArgumentError,
      );
      expect(
        () => remote.startImport(
          gatewayId: 'dg_bgg',
          externalId: '',
          correlationId: _corr,
        ),
        throwsArgumentError,
      );
      expect(adapter.sent, isEmpty);
    });

    test('fetchImport reads a completed requested job, as the server sends it '
        'since backend#971, and its platform games', () async {
      final remote = answering(
        _batchBody(
          status: 'Completed',
          jobs: [
            _jobRow(
              status: 'Completed',
              gameId: 'g_seafarers',
              gameTitle: 'Catan: Seafarers',
              platformGames: [
                {'platformId': 'plat_tabletop', 'platformGameId': 'pg_1'},
              ],
            ),
          ],
        ),
      );

      final batch = await remote.fetchImport(_batch);

      expect(adapter.sent.single.path, '/api/games/import/$_batch');
      expect(
        batch,
        const ImportBatch(
          batchId: _batch,
          correlationId: _corr,
          status: ImportBatchStatus.completed,
          jobs: [
            ImportJob(
              jobId: 'job_base',
              status: ImportJobStatus.completed,
              origin: ImportJobOrigin.requested,
              externalId: '926',
              gameId: 'g_seafarers',
              gameTitle: 'Catan: Seafarers',
              platformGames: [
                ImportPlatformGame(
                  platformId: 'plat_tabletop',
                  platformGameId: 'pg_1',
                ),
              ],
            ),
          ],
        ),
      );
    });

    test("fetchImport reads each job's origin", () async {
      final remote = answering(
        _batchBody(
          jobs: [
            _jobRow(),
            _jobRow(status: 'Pending', origin: 'ChosenExpansion'),
            _jobRow(status: 'Pending', origin: 'AddedBaseGame'),
          ],
        ),
      );

      final batch = await remote.fetchImport(_batch);

      expect(
        batch.jobs.map((job) => (job.jobId, job.externalId, job.origin)),
        [
          ('job_base', '926', ImportJobOrigin.requested),
          ('job_expansion', '927', ImportJobOrigin.chosenExpansion),
          ('job_added_base', '13', ImportJobOrigin.addedBaseGame),
        ],
      );
    });

    test('fetchImport reads a job with no origin as unknown', () async {
      final remote = answering(
        _batchBody(jobs: [_jobRow()..remove('origin')]),
      );

      final job = (await remote.fetchImport(_batch)).jobs.single;

      expect(job.origin, ImportJobOrigin.unknown);
      expect(job.status, ImportJobStatus.running);
    });

    test('fetchImport reads an origin that is not a name as unknown', () async {
      final remote = answering(
        _batchBody(jobs: [_jobRow()..['origin'] = 1]),
      );

      final job = (await remote.fetchImport(_batch)).jobs.single;

      expect(job.origin, ImportJobOrigin.unknown);
      expect(job.status, ImportJobStatus.running);
    });

    test("fetchImport reads a failed job's error code", () async {
      final remote = answering(
        _batchBody(
          status: 'Failed',
          jobs: [_jobRow(status: 'Failed', errorCode: 'GATEWAY_ERROR')],
        ),
      );

      final job = (await remote.fetchImport(_batch)).jobs.single;

      expect(job.status, ImportJobStatus.failed);
      expect(job.errorCode, ImportErrorCode.gatewayError);
    });

    test('fetchImport reads names it does not know as unknown', () async {
      final remote = answering(
        _batchBody(
          status: 'Paused',
          jobs: [
            _jobRow(
              status: 'Paused',
              errorCode: 'TIMEOUT',
              origin: 'Suggested',
            ),
          ],
        ),
      );

      final batch = await remote.fetchImport(_batch);

      expect(batch.status, ImportBatchStatus.unknown);
      expect(batch.jobs.single.status, ImportJobStatus.unknown);
      expect(batch.jobs.single.errorCode, ImportErrorCode.unknown);
      expect(batch.jobs.single.origin, ImportJobOrigin.unknown);
    });

    test('an application 404 on the poll is an unknown import', () {
      final remote = answering(_envelope(404, 'Not Found'), status: 404);

      expect(
        remote.fetchImport(_batch),
        throwsA(isA<GameImportNotFoundException>()),
      );
    });

    test('a 404 on the poll without the envelope came from a proxy, so it is '
        'transient', () {
      final remote = answering('<html>Not Found</html>', status: 404);

      expect(
        remote.fetchImport(_batch),
        throwsA(isA<GamesRemoteTransientException>()),
      );
    });

    test('an application 403 on either route is forbidden', () async {
      final remote = answering(_envelope(403, 'Forbidden'), status: 403);

      await expectLater(start(remote), throwsA(isA<GamesForbiddenException>()));
      await expectLater(
        remote.fetchImport(_batch),
        throwsA(isA<GamesForbiddenException>()),
      );
    });

    test('a 409 saying retryable: true is transient on either route', () async {
      final remote = answering(_retryable409, status: 409);

      for (final call in [
        () => start(remote),
        () => remote.fetchImport(_batch),
      ]) {
        await expectLater(
          call(),
          throwsA(
            isA<GamesRemoteTransientException>().having(
              (e) => e.statusCode,
              'statusCode',
              409,
            ),
          ),
        );
      }
    });

    test('any other 409 on the start route is permanent', () async {
      final remote = answering(_envelope(409, 'Conflict'), status: 409);

      await expectLater(
        start(remote),
        throwsA(isA<GamesRemotePermanentException>()),
      );
    });

    test('a 407 on the start route is transient', () async {
      final remote = answering('', status: 407);

      await expectLater(
        start(remote),
        throwsA(
          isA<GamesRemoteTransientException>().having(
            (e) => e.statusCode,
            'statusCode',
            407,
          ),
        ),
      );
    });

    test('a 404 on the start route is transient, envelope or not', () async {
      for (final body in [
        _envelope(404, 'Not Found'),
        '<html>Not Found</html>',
      ]) {
        await expectLater(
          start(answering(body, status: 404)),
          throwsA(isA<GamesRemoteTransientException>()),
          reason: body,
        );
      }
    });

    test('fetchImport refuses a batch id that is not a UUID, before '
        'sending', () {
      final remote = answering(_batchBody());

      expect(() => remote.fetchImport('../games'), throwsArgumentError);
      expect(adapter.sent, isEmpty);
    });

    test('a poll body without jobs is permanent', () {
      final remote = answering(
        jsonEncode({
          'batchId': _batch,
          'correlationId': _corr,
          'status': 'Running',
        }),
      );

      expect(
        remote.fetchImport(_batch),
        throwsA(isA<GamesRemotePermanentException>()),
      );
    });
  });

  group('fetchImports', () {
    // Wire shape, from the backend's `listImports` in
    // `libs/api/game-import/src/lib/game-import.controller.ts` and the
    // `paginated('batches', ...)` helper it calls: `GET /api/games/import`
    // takes `?page=` (1-based) and `?limit=`, and answers
    // `{ batches: [...], pagination: { page, limit, total, totalPages,
    // hasMore } }`, newest batch first. Each row has the shape of
    // `GET /api/games/import/:batchId`.
    String page(List<Map<String, dynamic>> batches) => jsonEncode({
      'batches': batches,
      'pagination': {
        'page': 1,
        'limit': 20,
        'total': batches.length,
        'totalPages': batches.isEmpty ? 0 : 1,
        'hasMore': false,
      },
    });

    Map<String, dynamic> batchRow(String id, List<Map<String, dynamic>> jobs) =>
        {
          'batchId': id,
          'correlationId': _corr,
          'status': 'Running',
          'jobs': jobs,
        };

    const otherBatch = '7d3e8a10-5b2c-4f6d-8e1a-9c0b2d3e4f5a';

    test('sends page 1 and the limit', () async {
      final remote = answering(page([]));

      await remote.fetchImports();

      final sent = adapter.sent.single;
      expect(sent.method, 'GET');
      expect(sent.path, '/api/games/import');
      expect(sent.query, {'page': '1', 'limit': '20'});
    });

    test('sends the limit it is given', () async {
      final remote = answering(page([]));

      await remote.fetchImports(limit: 5);

      expect(adapter.sent.single.query, {'page': '1', 'limit': '5'});
    });

    test('maps every batch', () async {
      final rows = [
        batchRow(_batch, [
          _jobRow(),
          _jobRow(status: 'Pending', origin: 'ChosenExpansion'),
        ]),
        batchRow(otherBatch, [
          _jobRow(
            status: 'Completed',
            gameId: 'game_1',
            gameTitle: 'Catan',
            platformGames: [
              {'platformId': 'plat_1', 'platformGameId': 'pg_1'},
            ],
          ),
        ]),
      ];
      final remote = answering(page(rows));

      final batches = await remote.fetchImports();

      // What `fetchImport` makes of the same rows.
      final expected = <ImportBatch>[];
      for (final row in rows) {
        expected.add(
          await answering(jsonEncode(row))
              .fetchImport(row['batchId'] as String),
        );
      }
      expect(batches, hasLength(2));
      expect(batches, expected);
      expect(batches.first.jobs, hasLength(2));
      expect(batches.last.jobs.single.gameTitle, 'Catan');
    });

    // Each import followed is read from this one list, so a batch that can't
    // be read must not fail the others.
    for (final (what, row) in <(String, Object?)>[
      (
        'a platform game with no id',
        batchRow(otherBatch, [
          _jobRow(
            platformGames: [
              {'platformId': 'plat_1'},
            ],
          ),
        ]),
      ),
      ('no batch id', batchRow(otherBatch, [_jobRow()])..remove('batchId')),
      (
        'a job that is no object',
        {
          ...batchRow(otherBatch, []),
          'jobs': ['job'],
        },
      ),
      ('no jobs', batchRow(otherBatch, [])..remove('jobs')),
      ('a row that is no object', 'batch'),
    ]) {
      test('leaves out a batch it cannot read: $what', () async {
        final remote = answering(
          jsonEncode({
            'batches': [
              row,
              batchRow(_batch, [_jobRow()]),
            ],
          }),
        );

        final batches = await remote.fetchImports();

        expect([for (final batch in batches) batch.batchId], [_batch]);
      });
    }

    test('a page whose every batch cannot be read is permanent', () {
      final remote = answering(
        jsonEncode({
          'batches': [
            {'id': _batch},
          ],
        }),
      );

      expect(
        remote.fetchImports(),
        throwsA(isA<GamesRemotePermanentException>()),
      );
    });

    test('an empty page is an empty list', () async {
      final remote = answering(page([]));

      expect(await remote.fetchImports(), isEmpty);
    });

    test('403 with the envelope is GamesForbiddenException', () {
      final remote = answering(_envelope(403, 'Forbidden'), status: 403);

      expect(remote.fetchImports(), throwsA(isA<GamesForbiddenException>()));
    });

    test('429 is GamesRemoteTransientException', () {
      final remote = answering(
        _envelope(429, 'Too Many Requests'),
        status: 429,
      );

      expect(
        remote.fetchImports(),
        throwsA(
          isA<GamesRemoteTransientException>().having(
            (e) => e.statusCode,
            'statusCode',
            429,
          ),
        ),
      );
    });

    test('a 404 is transient even with the envelope: the list route is not '
        'deployed, no import is gone', () {
      final remote = answering(_envelope(404, 'Not Found'), status: 404);

      expect(
        remote.fetchImports(),
        throwsA(isA<GamesRemoteTransientException>()),
      );
    });

    test('refuses a limit the server would reject, before sending', () {
      final remote = answering(page([]));

      expect(() => remote.fetchImports(limit: 0), throwsArgumentError);
      expect(() => remote.fetchImports(limit: 101), throwsArgumentError);
      expect(adapter.sent, isEmpty);
    });

    test('a body without the batches key is permanent', () {
      final remote = answering(jsonEncode({'pagination': <String, Object>{}}));

      expect(
        remote.fetchImports(),
        throwsA(isA<GamesRemotePermanentException>()),
      );
    });
  });
}
