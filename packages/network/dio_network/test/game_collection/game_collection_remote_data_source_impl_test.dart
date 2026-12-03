import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

class MockDio extends Mock implements Dio {}

const _path = '/api/game-collections';

/// A full server payload — every field the backend `GameCollectionDto` carries,
/// including the ones the domain model has no home for.
Map<String, dynamic> _entryJson({
  String id = 'gc_server_1',
  String userId = 'user-abc',
  String platformGameId = 'pg_1',
  String medium = 'Physical',
  int quantity = 2,
  int? rating = 8,
  int? playCount = 5,
  bool? playAgain = true,
  bool? favorite = true,
  String? comment = 'Great with four',
  String? lastPlayed = '2026-02-01T18:00:00.000Z',
  String? lastUpdated = '2026-02-02T09:00:00.000Z',
  String? deletedAt,
  String? deleteReason,
  List<Map<String, dynamic>> copies = const [],
}) => {
  'id': id,
  'userId': userId,
  'platformGameId': platformGameId,
  'medium': medium,
  'quantity': quantity,
  'rating': rating,
  'playCount': playCount,
  'playAgain': playAgain,
  'favorite': favorite,
  'comment': comment,
  'lastPlayed': lastPlayed,
  'lastUpdated': lastUpdated,
  'deletedAt': deletedAt,
  'deleteReason': deleteReason,
  'createdAt': '2026-01-15T10:30:00.000Z',
  'updatedAt': '2026-02-02T09:00:00.000Z',
  // Fields the server sends that the domain model doesn't carry (#253):
  'visibility': 'Private',
  'platformGame': {
    'id': 'pg_1',
    'image': 'pg.png',
    'thumbnail': 'pg_thumb.png',
    'platform': {'id': 'plat_1', 'name': 'Tabletop', 'slug': 'tabletop'},
    'game': {
      'id': 'g_1',
      'title': 'Brass: Birmingham',
      'subtitle': null,
      'image': 'g.png',
      'thumbnail': 'g_thumb.png',
    },
  },
  'copies': copies,
};

/// Every request asks Dio for `Response<String>` (#351), so a stubbed response
/// carries the body as the raw text the transport would have handed back —
/// undecoded, exactly as production sees it.
Response<String> _resp(Map<String, dynamic>? data, {int? statusCode = 200}) =>
    Response<String>(
      data: data == null ? null : jsonEncode(data),
      statusCode: statusCode,
      requestOptions: RequestOptions(path: _path),
    );

/// A response whose body is deliberately not a JSON object.
///
/// A `String` is passed through as the literal body — that is how a caller
/// spells "this response is not JSON at all". Anything else is encoded, so a
/// bare array or number arrives as the valid-JSON-but-wrong-shape it is meant
/// to be.
Response<String> _resp2(Object? data, {int? statusCode = 200}) =>
    Response<String>(
      data: switch (data) {
        null => null,
        final String text => text,
        _ => jsonEncode(data),
      },
      statusCode: statusCode,
      requestOptions: RequestOptions(path: _path),
    );

/// The backend's global error envelope — what every application
/// `HttpException` renders as. Its presence is what tells the data source the
/// application answered rather than a proxy in front of it.
Map<String, dynamic> _errorEnvelope(int status) => {
  'statusCode': status,
  'message': 'errors.game_collection.rejected',
  'error': _reasonPhrase[status] ?? 'Error',
};

/// Only what these tests build. `isApiErrorEnvelope` never compares the label
/// against the status, so a wrong one here would go unnoticed — which is the
/// reason to keep it right.
const Map<int, String> _reasonPhrase = {
  400: 'Bad Request',
  403: 'Forbidden',
  404: 'Not Found',
  409: 'Conflict',
  422: 'Unprocessable Entity',
};

DioException _dioError(DioExceptionType type, {int? status, Object? body}) =>
    DioException(
      type: type,
      requestOptions: RequestOptions(path: _path),
      response: status == null
          ? null
          : _resp2(body ?? _errorEnvelope(status), statusCode: status),
    );

/// The `pagination` object every list envelope carries (backend#230).
/// Defaults describe a complete single page, so a test states only the paging
/// it is about.
Map<String, dynamic> _pagination({
  int page = 1,
  int limit = 100,
  int total = 0,
  int totalPages = 1,
  bool hasMore = false,
}) => {
  'page': page,
  'limit': limit,
  'total': total,
  'totalPages': totalPages,
  'hasMore': hasMore,
};

/// A `GET /api/game-collections` body: the rows plus their paging.
Map<String, dynamic> _listEnvelope(
  List<Map<String, dynamic>> collections, {
  int page = 1,
  int limit = 100,
  int? total,
  int totalPages = 1,
  bool hasMore = false,
}) => {
  'collections': collections,
  'pagination': _pagination(
    page: page,
    limit: limit,
    total: total ?? collections.length,
    totalPages: totalPages,
    hasMore: hasMore,
  ),
};

/// A copy as the entry's owner reads it (backend `CollectionCopyDto`).
Map<String, dynamic> _copyJson({
  String id = 'copy_1',
  Object? release = const {
    'id': 'rel_1',
    'editionName': 'Deluxe',
    'releaseYear': 2018,
  },
  Object? condition = 'VeryGood',
  Object? acquiredOn = '2019-03',
  Object? acquiredFrom = 'Local shop',
  Object? pricePaid = const {'amount': 4999, 'currency': 'USD'},
  Object? currentValue = const {'amount': 6500, 'currency': 'USD'},
  Object? note = 'Sleeved',
  Object? removedAt,
  Object? removedOn,
  Object? removeReason,
  Object? retractedAt,
  Object? createdAt = '2026-01-15T10:30:00.000Z',
  Object? clientRequestId,
}) => {
  'id': id,
  'release': release,
  'condition': condition,
  'acquiredOn': acquiredOn,
  'acquiredFrom': acquiredFrom,
  'pricePaid': pricePaid,
  'currentValue': currentValue,
  'note': note,
  'removedAt': removedAt,
  'removedOn': removedOn,
  'removeReason': removeReason,
  'retractedAt': retractedAt,
  'createdAt': createdAt,
  'clientRequestId': clientRequestId,
};

/// What another reader gets of a copy: its id, edition and condition only.
Map<String, dynamic> _publicCopyJson({
  String id = 'copy_9',
  Object? condition = 'Good',
}) => {
  'id': id,
  'release': {'id': 'rel_9', 'editionName': null, 'releaseYear': null},
  'condition': condition,
};

/// A value no log, message or printed exception may carry.
const _secret = 'SECRET-a1b2c3';

void main() {
  late MockDio mockDio;
  late GameCollectionRemoteDataSourceImpl remote;

  setUp(() {
    mockDio = MockDio();
    remote = GameCollectionRemoteDataSourceImpl(mockDio);
  });

  void stubGet(Response<String> response) {
    when(
      () => mockDio.get<String>(
        any(),
        options: any(named: 'options'),
        queryParameters: any(named: 'queryParameters'),
      ),
    ).thenAnswer((_) async => response);
  }

  void stubGetThrows(Object error) {
    when(
      () => mockDio.get<String>(
        any(),
        options: any(named: 'options'),
        queryParameters: any(named: 'queryParameters'),
      ),
    ).thenThrow(error);
  }

  void stubPost(Response<String> response) {
    when(
      () => mockDio.post<String>(
        any(),
        options: any(named: 'options'),
        data: any(named: 'data'),
      ),
    ).thenAnswer((_) async => response);
  }

  void stubPostThrows(Object error) {
    when(
      () => mockDio.post<String>(
        any(),
        options: any(named: 'options'),
        data: any(named: 'data'),
      ),
    ).thenThrow(error);
  }

  void stubPatch(Response<String> response) {
    when(
      () => mockDio.patch<String>(
        any(),
        options: any(named: 'options'),
        data: any(named: 'data'),
      ),
    ).thenAnswer((_) async => response);
  }

  void stubPatchThrows(Object error) {
    when(
      () => mockDio.patch<String>(
        any(),
        options: any(named: 'options'),
        data: any(named: 'data'),
      ),
    ).thenThrow(error);
  }

  void stubDelete(Response<String> response) {
    when(
      () => mockDio.delete<String>(
        any(),
        options: any(named: 'options'),
        queryParameters: any(named: 'queryParameters'),
      ),
    ).thenAnswer((_) async => response);
  }

  void stubDeleteThrows(Object error) {
    when(
      () => mockDio.delete<String>(
        any(),
        options: any(named: 'options'),
        queryParameters: any(named: 'queryParameters'),
      ),
    ).thenThrow(error);
  }

  Map<String, dynamic> capturedQuery() =>
      verify(
            () => mockDio.get<String>(
              any(),
              options: any(named: 'options'),
              queryParameters: captureAny(named: 'queryParameters'),
            ),
          ).captured.single
          as Map<String, dynamic>;

  group('response mapping', () {
    test('maps every field the domain model carries', () async {
      stubGet(_resp({'collection': _entryJson()}));

      final (:snapshot, summary: _) = await remote.fetchEntry('gc_server_1');
      final entry = snapshot.entry;

      expect(entry.id, 'gc_server_1');
      expect(entry.userId, 'user-abc');
      expect(entry.platformGameId, 'pg_1');
      expect(entry.medium, GameMedium.physical);
      expect(entry.quantity, 2);
      expect(entry.rating, 8);
      expect(entry.playCount, 5);
      expect(entry.playAgain, isTrue);
      expect(entry.favorite, isTrue);
      expect(entry.comment, 'Great with four');
      expect(entry.lastPlayed, DateTime.parse('2026-02-01T18:00:00.000Z'));
      expect(entry.lastUpdated, DateTime.parse('2026-02-02T09:00:00.000Z'));
      expect(entry.createdAt, DateTime.parse('2026-01-15T10:30:00.000Z'));
      expect(entry.updatedAt, DateTime.parse('2026-02-02T09:00:00.000Z'));
      expect(entry.deletedAt, isNull);
      expect(entry.isDeleted, isFalse);
    });

    test('a server-confirmed row has both sync flags false', () async {
      stubGet(_resp({'collection': _entryJson()}));

      final (:snapshot, summary: _) = await remote.fetchEntry('gc_server_1');
      final entry = snapshot.entry;

      expect(entry.isDirty, isFalse);
      expect(entry.isLocalOnly, isFalse);
    });

    test('maps a Digital medium', () async {
      stubGet(_resp({'collection': _entryJson(medium: 'Digital')}));

      final (:snapshot, summary: _) = await remote.fetchEntry('gc_server_1');
      final entry = snapshot.entry;
      expect(entry.medium, GameMedium.digital);
    });

    test('an unknown medium is a permanent failure, not a crash', () {
      stubGet(_resp({'collection': _entryJson(medium: 'Holographic')}));

      expect(
        () => remote.fetchEntry('gc_server_1'),
        throwsA(isA<GameCollectionRemotePermanentException>()),
      );
    });

    test('nullable fields map to null', () async {
      stubGet(
        _resp({
          'collection': _entryJson(
            rating: null,
            playCount: null,
            playAgain: null,
            favorite: null,
            comment: null,
            lastPlayed: null,
            lastUpdated: null,
          ),
        }),
      );

      final (:snapshot, summary: _) = await remote.fetchEntry('gc_server_1');
      final entry = snapshot.entry;

      expect(entry.rating, isNull);
      expect(entry.playCount, isNull);
      expect(entry.playAgain, isNull);
      expect(entry.favorite, isNull);
      expect(entry.comment, isNull);
      expect(entry.lastPlayed, isNull);
      expect(entry.lastUpdated, isNull);
    });

    test(
      'a tombstoned entry maps deletedAt (the removal confirmation)',
      () async {
        stubGet(
          _resp({
            'collection': _entryJson(
              deletedAt: '2026-03-01T12:00:00.000Z',
              deleteReason: 'Sold',
            ),
          }),
        );

        final (:snapshot, summary: _) = await remote.fetchEntry('gc_server_1');
        final entry = snapshot.entry;

        expect(entry.deletedAt, DateTime.parse('2026-03-01T12:00:00.000Z'));
        expect(entry.isDeleted, isTrue);
      },
    );
  });

  // The summary is what lets the hydrate store an entry at all: the local
  // collection row has a foreign key onto the platform game it names.
  group('the embedded platform game summary (#259)', () {
    test('a page returns each entry with the summary it embeds', () async {
      stubGet(_resp(_listEnvelope([_entryJson()])));

      final page = await remote.fetchCollectionPage();
      final (:snapshot, :summary) = page.items.single;
      final entry = snapshot.entry;

      expect(entry.id, 'gc_server_1');
      expect(summary.id, 'pg_1');
      expect(summary.platformId, 'plat_1');
      expect(summary.platformName, 'Tabletop');
      expect(summary.image, 'pg.png');
      expect(summary.thumbnail, 'pg_thumb.png');
      expect(summary.game.id, 'g_1');
      expect(summary.game.title, 'Brass: Birmingham');
      expect(summary.game.subtitle, isNull);
      expect(summary.game.image, 'g.png');
      expect(summary.game.thumbnail, 'g_thumb.png');
    });

    test('a single-entry read returns the summary too', () async {
      stubGet(_resp({'collection': _entryJson()}));

      final (:snapshot, :summary) = await remote.fetchEntry('gc_server_1');
      final entry = snapshot.entry;

      expect(entry.platformGameId, 'pg_1');
      expect(summary.id, 'pg_1');
      expect(summary.game.title, 'Brass: Birmingham');
    });

    test("null image overrides map to null, not the game's", () async {
      final json = _entryJson();
      json['platformGame'] = <String, dynamic>{
        ...json['platformGame'] as Map<String, dynamic>,
        'image': null,
        'thumbnail': null,
      };
      stubGet(_resp({'collection': json}));

      final (snapshot: _, :summary) = await remote.fetchEntry('gc_server_1');

      expect(summary.image, isNull);
      expect(summary.thumbnail, isNull);
    });

    // The columns can hold an empty string. Kept, one would stand in front
    // of the artwork a list falls back to (platform game's, then the game's).
    test('empty image URLs map to null', () async {
      final json = _entryJson();
      final platformGame = json['platformGame'] as Map<String, dynamic>;
      json['platformGame'] = <String, dynamic>{
        ...platformGame,
        'image': '',
        'thumbnail': '',
        'game': <String, dynamic>{
          ...platformGame['game'] as Map<String, dynamic>,
          'image': '',
          'thumbnail': '',
        },
      };
      stubGet(_resp({'collection': json}));

      final (snapshot: _, :summary) = await remote.fetchEntry('gc_server_1');

      expect(summary.image, isNull);
      expect(summary.thumbnail, isNull);
      expect(summary.game.image, isNull);
      expect(summary.game.thumbnail, isNull);
    });

    // The facts a collection filter and sort read (#715). A response that
    // lacks the keys is an older server: facts stay null so a cache write
    // leaves the cached values alone. A response that has them with null
    // values says there is no value, and that is written.
    group('the facts a filter reads (#715)', () {
      /// The entry with [game] and [platformGame] / [platform] keys merged
      /// onto the embedded summary.
      Map<String, dynamic> withFacts({
        Map<String, dynamic> game = const {},
        Map<String, dynamic> platformGame = const {},
        Map<String, dynamic> platform = const {},
      }) {
        final json = _entryJson();
        final pg = json['platformGame'] as Map<String, dynamic>;
        json['platformGame'] = <String, dynamic>{
          ...pg,
          ...platformGame,
          'platform': <String, dynamic>{
            ...pg['platform'] as Map<String, dynamic>,
            ...platform,
          },
          'game': <String, dynamic>{
            ...pg['game'] as Map<String, dynamic>,
            ...game,
          },
        };
        return json;
      }

      test('are read from the game and the platform game', () async {
        stubGet(
          _resp({
            'collection': withFacts(
              game: {
                'publishYear': 2019,
                'minPlayers': 1,
                'maxPlayers': 5,
                'minPlayTime': 40,
                'maxPlayTime': 70,
              },
              platformGame: {
                'minPlayers': 2,
                'maxPlayers': null,
                'minPlayTime': null,
                'maxPlayTime': null,
              },
              platform: {'platformType': 'Tabletop'},
            ),
          }),
        );

        final (snapshot: _, :summary) = await remote.fetchEntry('gc_server_1');

        expect(
          summary.game.facts,
          const GameSummaryFacts(
            publishYear: 2019,
            minPlayers: 1,
            maxPlayers: 5,
            minPlayTime: 40,
            maxPlayTime: 70,
          ),
        );
        expect(
          summary.facts,
          const PlatformGameSummaryFacts(
            platformType: PlatformType.tabletop,
            minPlayers: 2,
          ),
        );
      });

      test('present with null values are facts holding nothing, not '
          'absent', () async {
        stubGet(
          _resp({
            'collection': withFacts(
              game: {
                'publishYear': null,
                'minPlayers': null,
                'maxPlayers': null,
                'minPlayTime': null,
                'maxPlayTime': null,
              },
              platformGame: {
                'minPlayers': null,
                'maxPlayers': null,
                'minPlayTime': null,
                'maxPlayTime': null,
              },
              platform: {'platformType': null},
            ),
          }),
        );

        final (snapshot: _, :summary) = await remote.fetchEntry('gc_server_1');

        expect(summary.game.facts, const GameSummaryFacts());
        expect(summary.facts, const PlatformGameSummaryFacts());
      });

      test('absent from the row leave both facts null', () async {
        stubGet(_resp({'collection': _entryJson()}));

        final (snapshot: _, :summary) = await remote.fetchEntry('gc_server_1');

        expect(summary.game.facts, isNull);
        expect(summary.facts, isNull);
      });

      test('a platform type this client does not know is unknown', () async {
        stubGet(
          _resp({
            'collection': withFacts(platform: {'platformType': 'Hologram'}),
          }),
        );

        final (snapshot: _, :summary) = await remote.fetchEntry('gc_server_1');

        expect(summary.facts?.platformType, PlatformType.unknown);
      });
    });

    // Without these the entry cannot be stored, so a page lacking them is a
    // 2xx this source cannot map, like any other malformed row.
    for (final (label, strip)
        in <(String, void Function(Map<String, dynamic>))>[
          ('platformGame', (json) => json.remove('platformGame')),
          (
            'platformGame.game',
            (json) =>
                (json['platformGame'] as Map<String, dynamic>).remove('game'),
          ),
          (
            'platformGame.platform',
            (json) => (json['platformGame'] as Map<String, dynamic>).remove(
              'platform',
            ),
          ),
        ]) {
      test('a page row without $label is permanent', () {
        final json = _entryJson();
        strip(json);
        stubGet(_resp(_listEnvelope([json])));

        expect(
          () => remote.fetchCollectionPage(),
          throwsA(isA<GameCollectionRemotePermanentException>()),
        );
      });
    }

    test('a single-entry read without the summary is permanent', () {
      stubGet(_resp({'collection': _entryJson()..remove('platformGame')}));

      expect(
        () => remote.fetchEntry('gc_server_1'),
        throwsA(isA<GameCollectionRemotePermanentException>()),
      );
    });

    // The writes return the entry and its copies, which the drain reconciles
    // onto a row whose platform game is already cached; they neither need the
    // summary nor fail without it.
    test('a mutation response without the summary still maps', () async {
      stubPost(
        _resp({
          'collection': _entryJson()..remove('platformGame'),
        }, statusCode: 201),
      );

      final snapshot = await remote.addToCollection(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
      );

      expect(snapshot.entry.id, 'gc_server_1');
    });
  });

  group('fetchCollectionPage', () {
    test('maps a page of entries and reads the pagination meta', () async {
      stubGet(
        _resp(
          _listEnvelope(
            [_entryJson(), _entryJson(id: 'gc_server_2', medium: 'Digital')],
            page: 2,
            limit: 2,
            total: 5,
            totalPages: 3,
            hasMore: true,
          ),
        ),
      );

      final page = await remote.fetchCollectionPage(page: 2, limit: 2);

      expect(page.items, hasLength(2));
      expect(page.items.first.snapshot.entry.id, 'gc_server_1');
      expect(page.items.last.snapshot.entry.medium, GameMedium.digital);
      expect(page.meta.page, 2);
      expect(page.meta.limit, 2);
      expect(page.meta.total, 5);
      expect(page.meta.totalPages, 3);
      expect(page.meta.hasMore, isTrue);
    });

    // The case the retired short-page rule could not settle (#295): a page
    // exactly `limit` long says nothing about whether another follows, so the
    // old rule spent a round trip finding out. The server now says, and the
    // caller reads it.
    test('a full last page reports hasMore false', () async {
      stubGet(
        _resp(
          _listEnvelope(
            [_entryJson(), _entryJson(id: 'gc_server_2')],
            page: 2,
            limit: 2,
            total: 4,
            totalPages: 2,
          ),
        ),
      );

      final page = await remote.fetchCollectionPage(page: 2, limit: 2);

      expect(page.items, hasLength(2));
      expect(page.meta.hasMore, isFalse);
    });

    test('an empty page is a page, not a failure', () async {
      stubGet(_resp(_listEnvelope(const [])));

      final page = await remote.fetchCollectionPage();

      expect(page.items, isEmpty);
      expect(page.meta.total, 0);
      expect(page.meta.hasMore, isFalse);
    });

    test('hits the relative collection path', () async {
      stubGet(_resp(_listEnvelope(const [])));

      await remote.fetchCollectionPage();

      verify(
        () => mockDio.get<String>(
          _path,
          options: any(named: 'options'),
          queryParameters: any(named: 'queryParameters'),
        ),
      ).called(1);
    });

    group('query parameters', () {
      test('sends page and limit, and never an offset', () async {
        stubGet(_resp(_listEnvelope(const [])));

        await remote.fetchCollectionPage(page: 3, limit: 20);

        final query = capturedQuery();
        expect(query, equals({'page': 3, 'limit': 20}));
        expect(query.containsKey('offset'), isFalse);
      });

      test('defaults to the first page at the maximum size', () async {
        stubGet(_resp(_listEnvelope(const [])));

        await remote.fetchCollectionPage();

        expect(capturedQuery(), equals({'page': 1, 'limit': 100}));
      });

      test(
        'omits the tombstone flags when they are at their defaults',
        () async {
          stubGet(_resp(_listEnvelope(const [])));

          await remote.fetchCollectionPage();

          final query = capturedQuery();
          expect(query.containsKey('includeDeleted'), isFalse);
          expect(query.containsKey('deletedOnly'), isFalse);
          expect(query.containsKey('favorite'), isFalse);
          expect(query.containsKey('medium'), isFalse);
          expect(query.containsKey('updatedSince'), isFalse);
        },
      );

      test('sends every filter when supplied', () async {
        stubGet(_resp(_listEnvelope(const [])));

        await remote.fetchCollectionPage(
          includeDeleted: true,
          deletedOnly: true,
          medium: GameMedium.digital,
          favorite: false,
          updatedSince: DateTime.utc(2026, 2, 1, 18),
        );

        final query = capturedQuery();
        expect(query['includeDeleted'], isTrue);
        expect(query['deletedOnly'], isTrue);
        expect(query['medium'], 'Digital');
        expect(query['favorite'], isFalse);
        expect(query['updatedSince'], '2026-02-01T18:00:00.000Z');
      });

      test('sends updatedSince as UTC even when given a local time', () async {
        stubGet(_resp(_listEnvelope(const [])));

        final local = DateTime.utc(2026, 2, 1, 18).toLocal();
        await remote.fetchCollectionPage(updatedSince: local);

        expect(capturedQuery()['updatedSince'], '2026-02-01T18:00:00.000Z');
      });
    });

    group('paging bounds are rejected before the request', () {
      void expectNoRequest() => verifyNever(
        () => mockDio.get<String>(
          any(),
          options: any(named: 'options'),
          queryParameters: any(named: 'queryParameters'),
        ),
      );

      test('a limit above the backend cap throws ArgumentError', () {
        expect(
          () => remote.fetchCollectionPage(
            limit: GameCollectionRemoteDataSource.maxPageSize + 1,
          ),
          throwsArgumentError,
        );
        expectNoRequest();
      });

      test('a non-positive limit throws ArgumentError', () {
        expect(() => remote.fetchCollectionPage(limit: 0), throwsArgumentError);
        expect(
          () => remote.fetchCollectionPage(limit: -1),
          throwsArgumentError,
        );
        expectNoRequest();
      });

      test('page is 1-based, so 0 and below throw ArgumentError', () {
        expect(() => remote.fetchCollectionPage(page: 0), throwsArgumentError);
        expect(() => remote.fetchCollectionPage(page: -1), throwsArgumentError);
        expectNoRequest();
      });

      // The literals in this group are canaries, not oversights. Asserting
      // against `maxPageSize` or `maxPageDepth` on both sides would only prove
      // we send what we said we send. Pinning the values means a change to
      // either constant fails here and forces a look at whether the backend's
      // bound moved with it: the drift nothing else detects (#263). The
      // cap-plus-one case above stays relative, because its subject is the
      // boundary, not its value.
      test('a page past the depth ceiling throws ArgumentError', () {
        // (1002 - 1) * 100 = 100,100, past the 100,000 ceiling.
        expect(
          () => remote.fetchCollectionPage(page: 1002),
          throwsArgumentError,
        );
        expectNoRequest();
      });

      test('the depth ceiling scales with limit', () {
        // (4002 - 1) * 25 = 100,025.
        expect(
          () => remote.fetchCollectionPage(page: 4002, limit: 25),
          throwsArgumentError,
        );
        expectNoRequest();
      });

      // An int wraps on the VM, so a depth computed by multiplying can come
      // back under the ceiling: 2^62 * 100 is 25 * 2^64, which wraps to 0. On
      // the web an int is a JavaScript number, which does not wrap, and
      // `1 << 62` there is 0, so this page cannot be written: the test is the
      // VM's.
      test('a page whose depth would overflow an int is still rejected', () {
        expect(
          () => remote.fetchCollectionPage(page: (1 << 62) + 1),
          throwsArgumentError,
        );
        expectNoRequest();
      }, testOn: 'vm');

      test('the cap and the ceiling themselves are accepted', () async {
        stubGet(_resp(_listEnvelope(const [])));

        // (1001 - 1) * 100 = 100,000: exactly the ceiling, at exactly the cap.
        await remote.fetchCollectionPage(page: 1001);

        expect(capturedQuery(), equals({'page': 1001, 'limit': 100}));
      });

      test('the ceiling at a smaller limit is accepted', () async {
        stubGet(_resp(_listEnvelope(const [])));

        // (4001 - 1) * 25 = 100,000.
        await remote.fetchCollectionPage(page: 4001, limit: 25);

        expect(capturedQuery(), equals({'page': 4001, 'limit': 25}));
      });

      // The pairs above pass for any ceiling from 100,000 to 100,024. Only at
      // limit 1 does a page number pin it to the one value.
      test('at limit 1 the ceiling is exactly 100,000', () async {
        stubGet(_resp(_listEnvelope(const [])));

        // (100002 - 1) * 1 = 100,001: one past the ceiling.
        await expectLater(
          remote.fetchCollectionPage(page: 100002, limit: 1),
          throwsArgumentError,
        );
        expectNoRequest();

        // (100001 - 1) * 1 = 100,000: the ceiling itself.
        await remote.fetchCollectionPage(page: 100001, limit: 1);
        expect(capturedQuery(), equals({'page': 100001, 'limit': 1}));
      });
    });

    test('a 2xx whose body is not a JSON object is permanent, '
        'not transient', () {
      // Dio would cast the body to Map itself if we asked it for a typed
      // Response, and the TypeError would surface as a status-less transient
      // failure that retries forever. A captive-portal HTML page served with a
      // 200 is the realistic shape of this.
      stubGet(_resp2('<html>Sign in to continue</html>'));
      expect(
        () => remote.fetchCollectionPage(),
        throwsA(
          isA<GameCollectionRemotePermanentException>()
              .having((e) => e.statusCode, 'statusCode', 200)
              .having((e) => e.isRetryable, 'isRetryable', isFalse),
        ),
      );
    });

    test('a 2xx whose body is a bare array is permanent', () {
      stubGet(_resp2([<String, dynamic>{}]));
      expect(
        () => remote.fetchCollectionPage(),
        throwsA(isA<GameCollectionRemotePermanentException>()),
      );
    });

    test('a 2xx with a null body is permanent', () {
      stubGet(_resp2(null));
      expect(
        () => remote.fetchCollectionPage(),
        throwsA(isA<GameCollectionRemotePermanentException>()),
      );
    });

    // The shape a response from before backend#230 has: a cache or an old
    // proxy replaying it must not read as an empty, final page.
    test('a 2xx body missing the pagination object is permanent', () {
      stubGet(
        _resp({
          'collections': [_entryJson()],
        }),
      );
      expect(
        () => remote.fetchCollectionPage(),
        throwsA(
          isA<GameCollectionRemotePermanentException>().having(
            (e) => e.statusCode,
            'statusCode',
            200,
          ),
        ),
      );
    });

    test('a pagination object missing hasMore is permanent, not a guess', () {
      stubGet(
        _resp({
          'collections': <Map<String, dynamic>>[],
          'pagination': _pagination()..remove('hasMore'),
        }),
      );
      expect(
        () => remote.fetchCollectionPage(),
        throwsA(isA<GameCollectionRemotePermanentException>()),
      );
    });

    // These three carry a valid `pagination`, so each fails on the defect it
    // names and nothing else. For the two row tests that is load-bearing: the
    // envelope checks that `pagination` is present before it maps a single
    // row, so without it they would pass on the missing object and never
    // reach the row.
    test('a 2xx body without a "collections" array is permanent', () {
      stubGet(_resp({'message': 'ok', 'pagination': _pagination()}));
      expect(
        () => remote.fetchCollectionPage(),
        throwsA(isA<GameCollectionRemotePermanentException>()),
      );
    });

    test('a "collections" array with a non-object element is permanent', () {
      stubGet(
        _resp({
          'collections': ['nope'],
          'pagination': _pagination(total: 1),
        }),
      );
      expect(
        () => remote.fetchCollectionPage(),
        throwsA(isA<GameCollectionRemotePermanentException>()),
      );
    });

    test('a row the mapper cannot read is permanent', () {
      stubGet(_resp(_listEnvelope([_entryJson()..remove('createdAt')])));
      expect(
        () => remote.fetchCollectionPage(),
        throwsA(
          isA<GameCollectionRemotePermanentException>().having(
            (e) => e.statusCode,
            'statusCode',
            200,
          ),
        ),
      );
    });

    test('a 404 on the list is transient — the route was never reached', () {
      // An authenticated user's collection is never absent: an empty one is a
      // 200 with an empty array. A 404 here is a routing/deployment fault,
      // fixed server-side, so a hydrate must be able to retry it.
      stubGetThrows(_dioError(DioExceptionType.badResponse, status: 404));
      expect(
        () => remote.fetchCollectionPage(),
        throwsA(
          isA<GameCollectionRemoteTransientException>()
              .having((e) => e.statusCode, 'statusCode', 404)
              .having((e) => e.isRetryable, 'isRetryable', isTrue),
        ),
      );
    });

    test('a 404 on the list stays transient even with the API error envelope — '
        'the route is simply not registered', () {
      stubGetThrows(_dioError(DioExceptionType.badResponse, status: 404));
      expect(
        () => remote.fetchCollectionPage(),
        throwsA(isA<GameCollectionRemoteTransientException>()),
      );
    });

    test('a 404 on the list is neither of the row-level 404 types', () {
      stubGetThrows(_dioError(DioExceptionType.badResponse, status: 404));
      expect(
        () => remote.fetchCollectionPage(),
        throwsA(
          isNot(
            anyOf(
              isA<GameCollectionNotFoundException>(),
              isA<GameCollectionAlreadyRemovedException>(),
            ),
          ),
        ),
      );
    });
  });

  group('fetchEntry', () {
    test('hits the id path', () async {
      stubGet(_resp({'collection': _entryJson()}));

      await remote.fetchEntry('gc_server_1');

      verify(
        () => mockDio.get<String>(
          '$_path/gc_server_1',
          options: any(named: 'options'),
          queryParameters: any(named: 'queryParameters'),
        ),
      ).called(1);
    });

    test('a 2xx body without a "collection" object is permanent', () {
      stubGet(_resp({'message': 'ok'}));
      expect(
        () => remote.fetchEntry('gc_server_1'),
        throwsA(isA<GameCollectionRemotePermanentException>()),
      );
    });

    test('a 404 that names the entry means the row does not exist for this '
        'actor', () {
      stubGetThrows(
        _dioError(
          DioExceptionType.badResponse,
          status: 404,
          body: jsonEncode({
            'statusCode': 404,
            'message': 'errors.game_collection.not_found',
            'error': 'Not Found',
            'code': 'COLLECTION_ENTRY_NOT_FOUND',
          }),
        ),
      );
      expect(
        () => remote.fetchEntry('gc_server_1'),
        throwsA(
          isA<GameCollectionNotFoundException>().having(
            (e) => e.statusCode,
            'statusCode',
            404,
          ),
        ),
      );
    });

    test('a 404 that names nothing does not', () {
      stubGetThrows(_dioError(DioExceptionType.badResponse, status: 404));
      expect(
        () => remote.fetchEntry('gc_server_1'),
        throwsA(isA<GameCollectionRemoteTransientException>()),
      );
    });
  });

  group('addToCollection', () {
    Map<String, dynamic> capturedBody() =>
        verify(
              () => mockDio.post<String>(
                any(),
                options: any(named: 'options'),
                data: captureAny(named: 'data'),
              ),
            ).captured.single
            as Map<String, dynamic>;

    test('maps the created entry on 201', () async {
      stubPost(
        _resp({
          'collection': _entryJson(),
          'message': 'success.game_collection.added',
        }, statusCode: 201),
      );

      final snapshot = await remote.addToCollection(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
      );

      expect(snapshot.entry.id, 'gc_server_1');
      expect(snapshot.entry.isLocalOnly, isFalse);
    });

    test('accepts a 200 as success too', () async {
      stubPost(_resp({'collection': _entryJson()}));

      final snapshot = await remote.addToCollection(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
      );
      expect(snapshot.entry.id, 'gc_server_1');
    });

    test('hits the collection path', () async {
      stubPost(_resp({'collection': _entryJson()}, statusCode: 201));

      await remote.addToCollection(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
      );

      verify(
        () => mockDio.post<String>(
          _path,
          options: any(named: 'options'),
          data: any(named: 'data'),
        ),
      ).called(1);
    });

    test('sends only the identity when optionals are omitted', () async {
      stubPost(_resp({'collection': _entryJson()}, statusCode: 201));

      await remote.addToCollection(
        platformGameId: 'pg_1',
        medium: GameMedium.digital,
      );

      expect(
        capturedBody(),
        equals({'platformGameId': 'pg_1', 'medium': 'Digital'}),
      );
    });

    test('sends every optional when supplied', () async {
      stubPost(_resp({'collection': _entryJson()}, statusCode: 201));

      await remote.addToCollection(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
        rating: 9,
        comment: 'heavy',
        favorite: true,
        playAgain: false,
      );

      expect(
        capturedBody(),
        equals({
          'platformGameId': 'pg_1',
          'medium': 'Physical',
          'rating': 9,
          'comment': 'heavy',
          'favorite': true,
          'playAgain': false,
        }),
      );
    });

    test('a 404 (unknown platform game) is not-found, not already-removed', () {
      stubPostThrows(_dioError(DioExceptionType.badResponse, status: 404));
      expect(
        () => remote.addToCollection(
          platformGameId: 'nope',
          medium: GameMedium.physical,
        ),
        throwsA(isA<GameCollectionNotFoundException>()),
      );
    });
  });

  group('updateEntry', () {
    Map<String, dynamic> capturedBody() =>
        verify(
              () => mockDio.patch<String>(
                any(),
                options: any(named: 'options'),
                data: captureAny(named: 'data'),
              ),
            ).captured.single
            as Map<String, dynamic>;

    test('maps the updated entry', () async {
      stubPatch(_resp({'collection': _entryJson(), 'message': 'ok'}));

      final snapshot = await remote.updateEntry(id: 'gc_server_1', rating: 2);

      expect(snapshot.entry.id, 'gc_server_1');
      expect(snapshot.entry.isDirty, isFalse);
    });

    test('hits the id path with PATCH', () async {
      stubPatch(_resp({'collection': _entryJson()}));

      await remote.updateEntry(id: 'gc_server_1', rating: 2);

      verify(
        () => mockDio.patch<String>(
          '$_path/gc_server_1',
          options: any(named: 'options'),
          data: any(named: 'data'),
        ),
      ).called(1);
    });

    test('sends only the fields supplied', () async {
      stubPatch(_resp({'collection': _entryJson()}));

      await remote.updateEntry(id: 'gc_server_1', rating: 4, favorite: true);

      expect(capturedBody(), equals({'rating': 4, 'favorite': true}));
    });

    test('omits nulls rather than sending them (a null would CLEAR)', () async {
      stubPatch(_resp({'collection': _entryJson()}));

      await remote.updateEntry(id: 'gc_server_1', rating: 4);

      final body = capturedBody();
      expect(body.containsKey('comment'), isFalse);
      expect(body.containsKey('favorite'), isFalse);
      expect(body.containsKey('playAgain'), isFalse);
      expect(body, equals({'rating': 4}));
    });

    test('never sends the server-managed play fields', () async {
      stubPatch(_resp({'collection': _entryJson()}));

      await remote.updateEntry(
        id: 'gc_server_1',
        rating: 7,
        comment: 'x',
        favorite: true,
        playAgain: true,
      );

      final body = capturedBody();
      expect(body.containsKey('playCount'), isFalse);
      expect(body.containsKey('lastPlayed'), isFalse);
      expect(body.containsKey('platformGameId'), isFalse);
      expect(body.containsKey('medium'), isFalse);
    });

    test('an all-null patch is rejected before the request', () {
      expect(() => remote.updateEntry(id: 'gc_server_1'), throwsArgumentError);
      verifyNever(
        () => mockDio.patch<String>(
          any(),
          options: any(named: 'options'),
          data: any(named: 'data'),
        ),
      );
    });

    test('the empty-patch rejection is an ArgumentError, deliberately outside '
        'the remote-exception taxonomy', () {
      // Reaching this means a caller built an update with nothing in it,
      // which the repository already refuses (#258). It is a caller bug,
      // not a server answer, so it must not masquerade as one:
      // `catch (GameCollectionRemoteException)` deliberately misses it.
      expect(
        () => remote.updateEntry(id: 'gc_server_1'),
        throwsA(isNot(isA<GameCollectionRemoteException>())),
      );
    });

    test('a 404 without the API error envelope is transient, not a permanent '
        'discard of the edit', () {
      stubPatchThrows(
        _dioError(
          DioExceptionType.badResponse,
          status: 404,
          body: '<html>404</html>',
        ),
      );
      expect(
        () => remote.updateEntry(id: 'gc_server_1', rating: 2),
        throwsA(isA<GameCollectionRemoteTransientException>()),
      );
    });

    test('a 404 carrying a mismatched or partial envelope is transient, not a '
        'permanent discard of the edit', () {
      for (final body in <Map<String, dynamic>>[
        {'statusCode': 502, 'message': 'Bad gateway', 'error': 'Bad Gateway'},
        {'statusCode': 404, 'message': 'nope'},
        {'statusCode': '404', 'message': 'nope', 'error': 'Not Found'},
      ]) {
        stubPatchThrows(
          _dioError(DioExceptionType.badResponse, status: 404, body: body),
        );
        expect(
          () => remote.updateEntry(id: 'gc_server_1', rating: 2),
          throwsA(isA<GameCollectionRemoteTransientException>()),
          reason: 'body: $body',
        );
      }
    });

    test('a 404 means the row does not exist — permanent, not completion', () {
      stubPatchThrows(_dioError(DioExceptionType.badResponse, status: 404));
      expect(
        () => remote.updateEntry(id: 'gc_server_1', rating: 2),
        throwsA(
          isA<GameCollectionNotFoundException>().having(
            (e) => e.isRetryable,
            'isRetryable',
            isFalse,
          ),
        ),
      );
    });
  });

  group('removeEntry', () {
    Map<String, dynamic> capturedQueryOnDelete() =>
        verify(
              () => mockDio.delete<String>(
                any(),
                options: any(named: 'options'),
                queryParameters: captureAny(named: 'queryParameters'),
              ),
            ).captured.single
            as Map<String, dynamic>;

    test('returns the tombstoned entry the server confirms', () async {
      stubDelete(
        _resp({
          'collection': _entryJson(deletedAt: '2026-03-01T12:00:00.000Z'),
          'message': 'ok',
        }),
      );

      final snapshot = await remote.removeEntry('gc_server_1');

      expect(snapshot.entry.isDeleted, isTrue);
      expect(
        snapshot.entry.deletedAt,
        DateTime.parse('2026-03-01T12:00:00.000Z'),
      );
    });

    test('hits the id path with DELETE', () async {
      stubDelete(
        _resp({
          'collection': _entryJson(deletedAt: '2026-03-01T12:00:00.000Z'),
        }),
      );

      await remote.removeEntry('gc_server_1');

      verify(
        () => mockDio.delete<String>(
          '$_path/gc_server_1',
          options: any(named: 'options'),
          queryParameters: any(named: 'queryParameters'),
        ),
      ).called(1);
    });

    test('omits the reason when none is given', () async {
      stubDelete(
        _resp({
          'collection': _entryJson(deletedAt: '2026-03-01T12:00:00.000Z'),
        }),
      );

      await remote.removeEntry('gc_server_1');

      expect(capturedQueryOnDelete(), isEmpty);
    });

    test('sends the reason when given', () async {
      stubDelete(
        _resp({
          'collection': _entryJson(deletedAt: '2026-03-01T12:00:00.000Z'),
        }),
      );

      await remote.removeEntry('gc_server_1', reason: GameRemovalReason.sold);

      expect(capturedQueryOnDelete(), equals({'reason': 'Sold'}));
    });

    test('a 404 is already-removed, which is completion — not a failure', () {
      stubDeleteThrows(_dioError(DioExceptionType.badResponse, status: 404));

      expect(
        () => remote.removeEntry('gc_server_1'),
        throwsA(
          isA<GameCollectionAlreadyRemovedException>()
              .having((e) => e.statusCode, 'statusCode', 404)
              .having((e) => e.isRetryable, 'isRetryable', isFalse),
        ),
      );
    });

    test('an already-removed 404 is NOT a permanent failure type', () {
      stubDeleteThrows(_dioError(DioExceptionType.badResponse, status: 404));

      expect(
        () => remote.removeEntry('gc_server_1'),
        throwsA(isNot(isA<GameCollectionRemotePermanentException>())),
      );
    });

    test(
      'a 404 without the API error envelope is transient, NOT completion',
      () {
        // The whole value of already-removed is that the drain marks the
        // operation completed. A proxy or gateway answering 404 means the
        // service never saw the removal, so completing it would silently
        // discard the user's deletion and the entry would reappear on the next
        // hydrate. Without the application's envelope there is no row-level
        // conclusion to draw.
        stubDeleteThrows(
          _dioError(
            DioExceptionType.badResponse,
            status: 404,
            body: '<html>404 Not Found</html>',
          ),
        );
        expect(
          () => remote.removeEntry('gc_server_1'),
          throwsA(
            isA<GameCollectionRemoteTransientException>().having(
              (e) => e.isRetryable,
              'isRetryable',
              isTrue,
            ),
          ),
        );
      },
    );

    test('an empty-bodied 404 is transient too', () {
      stubDeleteThrows(
        _dioError(DioExceptionType.badResponse, status: 404, body: ''),
      );
      expect(
        () => remote.removeEntry('gc_server_1'),
        throwsA(isA<GameCollectionRemoteTransientException>()),
      );
    });

    test('a 404 carrying the API error envelope IS already-removed', () {
      stubDeleteThrows(_dioError(DioExceptionType.badResponse, status: 404));
      expect(
        () => remote.removeEntry('gc_server_1'),
        throwsA(isA<GameCollectionAlreadyRemovedException>()),
      );
    });

    test('a 404 whose body claims a different status is transient, NOT '
        'completion', () {
      // The filter renders `statusCode` from the exception's own status, so an
      // application 404 always carries 404. A body announcing some other
      // status arrived with this one, which means something between the app
      // and here rewrote the status — exactly the case that must not be
      // mistaken for a row-level conclusion.
      stubDeleteThrows(
        _dioError(
          DioExceptionType.badResponse,
          status: 404,
          body: {
            'statusCode': 502,
            'message': 'Bad gateway',
            'error': 'Bad Gateway',
          },
        ),
      );
      expect(
        () => remote.removeEntry('gc_server_1'),
        throwsA(isA<GameCollectionRemoteTransientException>()),
      );
    });

    test("a 404 missing the envelope's error label is transient, NOT "
        'completion', () {
      // `{ statusCode, message, error }` is one shape, not three optional
      // fields: `translateException` always sets the label. A two-field
      // lookalike is some other producer's JSON.
      stubDeleteThrows(
        _dioError(
          DioExceptionType.badResponse,
          status: 404,
          body: {'statusCode': 404, 'message': 'nope'},
        ),
      );
      expect(
        () => remote.removeEntry('gc_server_1'),
        throwsA(isA<GameCollectionRemoteTransientException>()),
      );
    });

    test('a 404 arriving as a plain response, not a DioException, classifies '
        'the same way', () {
      // The factory sets `validateStatus: (_) => true`, so in production a 404
      // comes back as an ordinary Response rather than a thrown DioException.
      // Both paths must read the envelope.
      stubDelete(_resp2(_errorEnvelope(404), statusCode: 404));
      expect(
        () => remote.removeEntry('gc_server_1'),
        throwsA(isA<GameCollectionAlreadyRemovedException>()),
      );
    });

    test('a 403 carrying the API envelope is permanent on delete', () {
      stubDeleteThrows(_dioError(DioExceptionType.badResponse, status: 403));

      expect(
        () => remote.removeEntry('gc_server_1'),
        throwsA(isA<GameCollectionRemotePermanentException>()),
      );
    });
  });

  group('copies (#1134)', () {
    Map<String, dynamic> capturedPostBody() =>
        verify(
              () => mockDio.post<String>(
                any(),
                options: any(named: 'options'),
                data: captureAny(named: 'data'),
              ),
            ).captured.single
            as Map<String, dynamic>;

    Map<String, dynamic> capturedPatchBody() =>
        verify(
              () => mockDio.patch<String>(
                any(),
                options: any(named: 'options'),
                data: captureAny(named: 'data'),
              ),
            ).captured.single
            as Map<String, dynamic>;

    Map<String, dynamic> capturedDeleteQuery() =>
        verify(
              () => mockDio.delete<String>(
                any(),
                options: any(named: 'options'),
                queryParameters: captureAny(named: 'queryParameters'),
              ),
            ).captured.single
            as Map<String, dynamic>;

    group('a row maps its copies', () {
      test('release included, owner fields and all', () async {
        stubGet(
          _resp({
            'collection': _entryJson(
              copies: [
                _copyJson(
                  removedAt: '2026-03-01T12:00:00.000Z',
                  removedOn: '2026-03',
                  removeReason: 'Sold',
                  retractedAt: '2026-03-02T12:00:00.000Z',
                ),
              ],
            ),
          }),
        );

        final (:snapshot, summary: _) = await remote.fetchEntry('gc_server_1');

        final copy = snapshot.copies.single;
        expect(copy.id, 'copy_1');
        expect(copy.release?.id, 'rel_1');
        expect(copy.release?.editionName, 'Deluxe');
        expect(copy.release?.releaseYear, 2018);
        expect(copy.condition, GameCondition.veryGood);
        expect(copy.acquiredOn, PartialDate.month(2019, 3));
        expect(copy.acquiredFrom, 'Local shop');
        expect(copy.pricePaid, const Money(amount: 4999, currency: 'USD'));
        expect(copy.currentValue, const Money(amount: 6500, currency: 'USD'));
        expect(copy.note, 'Sleeved');
        expect(copy.removedAt, DateTime.parse('2026-03-01T12:00:00.000Z'));
        expect(copy.removedOn, PartialDate.month(2026, 3));
        expect(copy.removeReason, GameRemovalReason.sold);
        expect(copy.retractedAt, DateTime.parse('2026-03-02T12:00:00.000Z'));
        expect(copy.createdAt, DateTime.parse('2026-01-15T10:30:00.000Z'));
        expect(copy.isLocalOnly, isFalse);
      });

      test("an owner's copy reads its key, and a missing, null or non-string "
          'one reads null without failing the read', () async {
        final keyless = _copyJson(id: 'copy_missing')
          ..remove('clientRequestId');
        stubGet(
          _resp({
            'collection': _entryJson(
              copies: [
                _copyJson(id: 'copy_keyed', clientRequestId: 'key_1'),
                keyless,
                _copyJson(id: 'copy_null'),
                _copyJson(id: 'copy_number', clientRequestId: 7),
                _copyJson(id: 'copy_object', clientRequestId: {'key': 'k'}),
              ],
            ),
          }),
        );

        final (:snapshot, summary: _) = await remote.fetchEntry('gc_server_1');

        expect(
          {for (final copy in snapshot.copies) copy.id: copy.clientRequestId},
          {
            'copy_keyed': 'key_1',
            'copy_missing': null,
            'copy_null': null,
            'copy_number': null,
            'copy_object': null,
          },
        );
      });

      test('with only the public fields', () async {
        stubGet(
          _resp({
            'collection': _entryJson(copies: [_publicCopyJson()]),
          }),
        );

        final (:snapshot, summary: _) = await remote.fetchEntry('gc_server_1');

        final copy = snapshot.copies.single;
        expect(copy.id, 'copy_9');
        expect(copy.release?.id, 'rel_9');
        expect(copy.release?.editionName, isNull);
        expect(copy.condition, GameCondition.good);
        expect(copy.acquiredOn, isNull);
        expect(copy.acquiredFrom, isNull);
        expect(copy.pricePaid, isNull);
        expect(copy.currentValue, isNull);
        expect(copy.note, isNull);
        expect(copy.removedAt, isNull);
        expect(copy.createdAt, isNull);
        expect(copy.clientRequestId, isNull);
        expect(copy.isOwned, isTrue);
      });

      test('a null release is none', () async {
        stubGet(
          _resp({
            'collection': _entryJson(copies: [_copyJson(release: null)]),
          }),
        );

        final (:snapshot, summary: _) = await remote.fetchEntry('gc_server_1');

        expect(snapshot.copies.single.release, isNull);
      });

      test('an unknown condition is null', () async {
        stubGet(
          _resp({
            'collection': _entryJson(
              copies: [_copyJson(condition: 'Mint')],
            ),
          }),
        );

        final (:snapshot, summary: _) = await remote.fetchEntry('gc_server_1');

        expect(snapshot.copies.single.condition, isNull);
        expect(snapshot.copies.single.id, 'copy_1');
      });

      test('a value this build cannot read is none, and the read '
          'still succeeds', () async {
        stubGet(
          _resp({
            'collection': _entryJson(
              copies: [
                _copyJson(
                  release: {'editionName': 'No id'},
                  acquiredOn: '2019-13',
                  pricePaid: {'amount': '49.99', 'currency': 'USD'},
                  currentValue: {'amount': -1, 'currency': 'USD'},
                  note: 42,
                  acquiredFrom: ['a'],
                  removedAt: 'last Tuesday',
                  removedOn: 2019,
                  removeReason: 'Vanished',
                  retractedAt: 7,
                  createdAt: 'soon',
                ),
              ],
            ),
          }),
        );

        final (:snapshot, summary: _) = await remote.fetchEntry('gc_server_1');

        final copy = snapshot.copies.single;
        expect(copy.id, 'copy_1');
        expect(copy.release, isNull);
        expect(copy.acquiredOn, isNull);
        expect(copy.pricePaid, isNull);
        expect(copy.currentValue, isNull);
        expect(copy.note, isNull);
        expect(copy.acquiredFrom, isNull);
        expect(copy.removedAt, isNull);
        expect(copy.removedOn, isNull);
        expect(copy.removeReason, isNull);
        expect(copy.retractedAt, isNull);
        expect(copy.createdAt, isNull);
      });

      test('a copy with no id is a permanent failure', () {
        stubGet(
          _resp({
            'collection': _entryJson(
              copies: [
                {'release': null, 'note': _secret},
              ],
            ),
          }),
        );

        expect(
          () => remote.fetchEntry('gc_server_1'),
          throwsA(
            isA<GameCollectionRemotePermanentException>().having(
              (e) => e.toString(),
              'toString',
              isNot(contains(_secret)),
            ),
          ),
        );
      });

      test('no copies, or none sent, is an empty list', () async {
        stubGet(_resp({'collection': _entryJson()}));
        final (:snapshot, summary: _) = await remote.fetchEntry('gc_server_1');
        expect(snapshot.copies, isEmpty);

        final bare = _entryJson()..remove('copies');
        stubGet(_resp({'collection': bare}));
        final (snapshot: noCopies, summary: _) = await remote.fetchEntry(
          'gc_server_1',
        );
        expect(noCopies.copies, isEmpty);
      });

      test('on a page, and on every write', () async {
        stubGet(
          _resp(
            _listEnvelope([
              _entryJson(copies: [_copyJson()]),
            ]),
          ),
        );
        final page = await remote.fetchCollectionPage();
        expect(page.items.single.snapshot.copies.single.id, 'copy_1');

        stubPost(
          _resp({
            'collection': _entryJson(copies: [_copyJson(id: 'copy_a')]),
          }, statusCode: 201),
        );
        final added = await remote.addToCollection(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
        );
        expect(added.copies.single.id, 'copy_a');

        stubPatch(
          _resp({
            'collection': _entryJson(copies: [_copyJson(id: 'copy_b')]),
          }),
        );
        final updated = await remote.updateEntry(id: 'gc_1', rating: 3);
        expect(updated.copies.single.id, 'copy_b');

        stubDelete(
          _resp({
            'collection': _entryJson(
              deletedAt: '2026-03-01T12:00:00.000Z',
            ),
          }),
        );
        final removed = await remote.removeEntry('gc_1');
        expect(removed.copies, isEmpty);
        expect(removed.entry.isDeleted, isTrue);
      });

      test('a removed entry still reads for its owner', () async {
        stubGet(
          _resp({
            'collection': _entryJson(deletedAt: '2026-03-01T12:00:00.000Z'),
          }),
        );

        final (:snapshot, summary: _) = await remote.fetchEntry('gc_server_1');

        expect(snapshot.entry.isDeleted, isTrue);
      });
    });

    group('no entry body carries quantity or releaseId', () {
      test('on an add with every field set', () async {
        stubPost(_resp({'collection': _entryJson()}, statusCode: 201));

        await remote.addToCollection(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
          rating: 9,
          comment: 'heavy',
          favorite: true,
          playAgain: false,
          copy: CopyDraft(
            condition: GameCondition.good,
            acquiredOn: PartialDate.year(2019),
            acquiredFrom: 'shop',
            pricePaid: const Money(amount: 1, currency: 'EUR'),
            currentValue: const Money(amount: 2, currency: 'EUR'),
            note: 'n',
          ),
        );

        final body = capturedPostBody();
        expect(body.containsKey('quantity'), isFalse);
        expect(body.containsKey('releaseId'), isFalse);
        expect(
          (body['copy'] as Map<String, dynamic>).containsKey('releaseId'),
          isFalse,
        );
      });

      test('on an update with every field set', () async {
        stubPatch(_resp({'collection': _entryJson()}));

        await remote.updateEntry(
          id: 'gc_1',
          rating: 7,
          comment: 'x',
          favorite: true,
          playAgain: true,
        );

        final body = capturedPatchBody();
        expect(body.containsKey('quantity'), isFalse);
        expect(body.containsKey('releaseId'), isFalse);
      });
    });

    group('an add', () {
      test('sends a draft as copy, unset keys absent', () async {
        stubPost(_resp({'collection': _entryJson()}, statusCode: 201));

        await remote.addToCollection(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
          copy: CopyDraft(
            condition: GameCondition.brandNew,
            acquiredOn: PartialDate.day(2019, 3, 2),
            pricePaid: const Money(amount: 4999, currency: 'USD'),
          ),
        );

        expect(
          capturedPostBody(),
          equals({
            'platformGameId': 'pg_1',
            'medium': 'Physical',
            'copy': {
              'condition': 'New',
              'acquiredOn': '2019-03-02',
              'pricePaid': {'amount': 4999, 'currency': 'USD'},
            },
          }),
        );
      });

      test('sends its key inside copy, with and without a draft', () async {
        stubPost(_resp({'collection': _entryJson()}, statusCode: 201));

        await remote.addToCollection(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
          copy: CopyDraft(
            condition: GameCondition.brandNew,
            acquiredOn: PartialDate.year(2019),
          ),
          clientRequestId: 'key_1',
        );
        expect(
          capturedPostBody(),
          equals({
            'platformGameId': 'pg_1',
            'medium': 'Physical',
            'copy': {
              'clientRequestId': 'key_1',
              'condition': 'New',
              'acquiredOn': '2019',
            },
          }),
        );

        await remote.addToCollection(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
          clientRequestId: 'key_2',
        );
        expect(
          capturedPostBody(),
          equals({
            'platformGameId': 'pg_1',
            'medium': 'Physical',
            'copy': {'clientRequestId': 'key_2'},
          }),
        );
      });

      test('with neither sends no copy', () async {
        stubPost(_resp({'collection': _entryJson()}, statusCode: 201));

        await remote.addToCollection(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
        );

        expect(capturedPostBody().containsKey('copy'), isFalse);
      });

      test('with a key empty after trimming or over 128 is refused before the '
          'request', () {
        for (final key in ['', '   ', 'k' * 129]) {
          expect(
            () => remote.addToCollection(
              platformGameId: 'pg_1',
              medium: GameMedium.physical,
              clientRequestId: key,
            ),
            throwsArgumentError,
            reason: 'key of ${key.length} characters',
          );
        }
        verifyZeroInteractions(mockDio);
      });

      test('with a key of 128 goes out', () async {
        stubPost(_resp({'collection': _entryJson()}, statusCode: 201));

        await remote.addToCollection(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
          clientRequestId: 'k' * 128,
        );

        expect(capturedPostBody()['copy'], {'clientRequestId': 'k' * 128});
      });

      test('reads the key of each copy it is answered', () async {
        stubPost(
          _resp({
            'collection': _entryJson(
              copies: [
                _copyJson(id: 'copy_theirs', clientRequestId: 'key_theirs'),
                _copyJson(id: 'copy_mine', clientRequestId: 'key_1'),
              ],
            ),
          }, statusCode: 201),
        );

        final added = await remote.addToCollection(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
          clientRequestId: 'key_1',
        );

        expect(
          {for (final copy in added.copies) copy.clientRequestId: copy.id},
          {'key_theirs': 'copy_theirs', 'key_1': 'copy_mine'},
        );
      });
    });

    group('updateEntry names what it clears', () {
      test('sends a cleared rating as null and leaves out the rest', () async {
        stubPatch(_resp({'collection': _entryJson()}));

        await remote.updateEntry(
          id: 'gc_1',
          clear: const {ClearableEntryField.rating},
        );

        expect(capturedPatchBody(), equals({'rating': null}));
      });

      test('sends a cleared comment beside a set rating', () async {
        stubPatch(_resp({'collection': _entryJson()}));

        await remote.updateEntry(
          id: 'gc_1',
          rating: 6,
          clear: const {ClearableEntryField.comment},
        );

        expect(capturedPatchBody(), equals({'rating': 6, 'comment': null}));
      });

      test('a field both set and cleared is an ArgumentError, before the '
          'request', () {
        expect(
          () => remote.updateEntry(
            id: 'gc_1',
            rating: 6,
            clear: const {ClearableEntryField.rating},
          ),
          throwsArgumentError,
        );
        expect(
          () => remote.updateEntry(
            id: 'gc_1',
            comment: 'x',
            clear: const {ClearableEntryField.comment},
          ),
          throwsArgumentError,
        );
        verifyZeroInteractions(mockDio);
      });

      test('nothing set or cleared is an ArgumentError, before the '
          'request', () {
        expect(
          () => remote.updateEntry(id: 'gc_1'),
          throwsArgumentError,
        );
        verifyZeroInteractions(mockDio);
      });
    });

    group('removals send reason and removedOn as query parameters', () {
      test('an entry removal', () async {
        stubDelete(
          _resp({
            'collection': _entryJson(deletedAt: '2026-03-01T12:00:00.000Z'),
          }),
        );

        await remote.removeEntry(
          'gc_1',
          reason: GameRemovalReason.gifted,
          removedOn: PartialDate.month(2024, 6),
        );

        expect(
          capturedDeleteQuery(),
          equals({'reason': 'Gifted', 'removedOn': '2024-06'}),
        );
      });

      test('a copy removal', () async {
        stubDelete(
          _resp({'copy': _copyJson(removedOn: '2024-06'), 'message': 'ok'}),
        );

        final copy = await remote.removeCopy(
          'gc_1',
          'copy_1',
          reason: GameRemovalReason.traded,
          removedOn: PartialDate.day(2024, 6, 2),
        );

        verify(
          () => mockDio.delete<String>(
            '$_path/gc_1/copies/copy_1',
            options: any(named: 'options'),
            queryParameters: any(named: 'queryParameters'),
          ),
        ).called(1);
        expect(copy.id, 'copy_1');
        expect(copy.removedOn, PartialDate.month(2024, 6));
      });

      test('a copy removal with no reason sends only the date', () async {
        stubDelete(_resp({'copy': _copyJson()}));

        await remote.removeCopy(
          'gc_1',
          'copy_1',
          removedOn: PartialDate.year(2020),
        );

        expect(capturedDeleteQuery(), equals({'removedOn': '2020'}));
      });

      test('a copy removal with no date sends none, for the server to '
          'date', () async {
        stubDelete(_resp({'copy': _copyJson()}));

        await remote.removeCopy(
          'gc_1',
          'copy_1',
          reason: GameRemovalReason.sold,
        );

        expect(capturedDeleteQuery(), equals({'reason': 'Sold'}));
      });
    });

    group('addCopy', () {
      test('posts the draft and its key to the copies path', () async {
        stubPost(
          _resp({'copy': _copyJson(), 'message': 'ok'}, statusCode: 201),
        );

        final copy = await remote.addCopy(
          'gc_1',
          clientRequestId: 'key_1',
          draft: CopyDraft(
            condition: GameCondition.likeNew,
            acquiredOn: PartialDate.month(2019, 3),
            acquiredFrom: 'A friend',
            pricePaid: const Money(amount: 4999, currency: 'USD'),
            currentValue: const Money(amount: 6000, currency: 'USD'),
            note: 'Sleeved',
          ),
        );

        verify(
          () => mockDio.post<String>(
            '$_path/gc_1/copies',
            options: any(named: 'options'),
            data: any(named: 'data'),
          ),
        ).called(1);
        expect(copy.id, 'copy_1');
        expect(copy.isLocalOnly, isFalse);
      });

      test('sends exactly the key and the fields that are set', () async {
        stubPost(_resp({'copy': _copyJson()}, statusCode: 201));

        await remote.addCopy(
          'gc_1',
          clientRequestId: 'key_1',
          draft: CopyDraft(
            condition: GameCondition.likeNew,
            acquiredOn: PartialDate.month(2019, 3),
            pricePaid: const Money(amount: 4999, currency: 'USD'),
          ),
        );

        expect(
          capturedPostBody(),
          equals({
            'clientRequestId': 'key_1',
            'condition': 'LikeNew',
            'acquiredOn': '2019-03',
            'pricePaid': {'amount': 4999, 'currency': 'USD'},
          }),
        );
      });

      test('a full draft sends every key', () async {
        stubPost(_resp({'copy': _copyJson()}, statusCode: 201));

        await remote.addCopy(
          'gc_1',
          clientRequestId: 'key_1',
          draft: CopyDraft(
            condition: GameCondition.poor,
            acquiredOn: PartialDate.day(2019, 3, 2),
            acquiredFrom: 'A friend',
            pricePaid: const Money(amount: 1, currency: 'USD'),
            currentValue: const Money(amount: 2, currency: 'EUR'),
            note: 'Sleeved',
          ),
        );

        expect(
          capturedPostBody(),
          equals({
            'clientRequestId': 'key_1',
            'condition': 'Poor',
            'acquiredOn': '2019-03-02',
            'acquiredFrom': 'A friend',
            'pricePaid': {'amount': 1, 'currency': 'USD'},
            'currentValue': {'amount': 2, 'currency': 'EUR'},
            'note': 'Sleeved',
          }),
        );
      });

      test('an empty draft sends only the key', () async {
        stubPost(_resp({'copy': _copyJson()}, statusCode: 201));

        await remote.addCopy('gc_1', clientRequestId: 'key_1');

        expect(capturedPostBody(), equals({'clientRequestId': 'key_1'}));
      });

      test('a 2xx with no copy object is permanent', () {
        stubPost(_resp({'message': 'ok'}, statusCode: 201));

        expect(
          () => remote.addCopy('gc_1', clientRequestId: 'key_1'),
          throwsA(isA<GameCollectionRemotePermanentException>()),
        );
      });

      test('a key the server would refuse is rejected before the request', () {
        for (final key in ['', '   ', 'k' * 129]) {
          expect(
            () => remote.addCopy('gc_1', clientRequestId: key),
            throwsArgumentError,
            reason: 'key of ${key.length} characters',
          );
        }
        verifyZeroInteractions(mockDio);
      });
    });

    group('updateCopy', () {
      test('patches the copy it names, and answers it as it is now', () async {
        stubPatch(
          _resp({
            'copy': _copyJson(note: 'Boxed', clientRequestId: 'key_1'),
            'message': 'ok',
          }),
        );

        final copy = await remote.updateCopy(
          'gc_1',
          'copy_1',
          set: const CopyDraft(note: 'Boxed'),
        );

        verify(
          () => mockDio.patch<String>(
            '$_path/gc_1/copies/copy_1',
            options: any(named: 'options'),
            data: any(named: 'data'),
          ),
        ).called(1);
        expect(copy.id, 'copy_1');
        expect(copy.note, 'Boxed');
        expect(copy.isLocalOnly, isFalse);
      });

      test('sends what is set, what is cleared as null, and nothing '
          'else', () async {
        stubPatch(_resp({'copy': _copyJson()}));

        await remote.updateCopy(
          'gc_1',
          'copy_1',
          set: CopyDraft(
            acquiredOn: PartialDate.month(2019, 3),
            pricePaid: const Money(amount: 0, currency: 'JPY'),
          ),
          clear: const {CopyField.note, CopyField.currentValue},
        );

        expect(
          capturedPatchBody(),
          equals({
            'acquiredOn': '2019-03',
            'pricePaid': {'amount': 0, 'currency': 'JPY'},
            'note': null,
            'currentValue': null,
          }),
        );
      });

      test('every field can be set', () async {
        stubPatch(_resp({'copy': _copyJson()}));

        await remote.updateCopy(
          'gc_1',
          'copy_1',
          set: CopyDraft(
            condition: GameCondition.poor,
            acquiredOn: PartialDate.day(2019, 3, 2),
            acquiredFrom: 'A friend',
            pricePaid: const Money(amount: 1, currency: 'USD'),
            currentValue: const Money(amount: 2, currency: 'EUR'),
            note: 'Sleeved',
          ),
        );

        expect(
          capturedPatchBody(),
          equals({
            'condition': 'Poor',
            'acquiredOn': '2019-03-02',
            'acquiredFrom': 'A friend',
            'pricePaid': {'amount': 1, 'currency': 'USD'},
            'currentValue': {'amount': 2, 'currency': 'EUR'},
            'note': 'Sleeved',
          }),
        );
      });

      test('every field can be cleared', () async {
        stubPatch(_resp({'copy': _copyJson()}));

        await remote.updateCopy(
          'gc_1',
          'copy_1',
          clear: CopyField.values.toSet(),
        );

        expect(
          capturedPatchBody(),
          equals({
            'condition': null,
            'acquiredOn': null,
            'acquiredFrom': null,
            'pricePaid': null,
            'currentValue': null,
            'note': null,
          }),
        );
      });

      test('nothing set or cleared is an ArgumentError, before the '
          'request', () {
        expect(
          () => remote.updateCopy('gc_1', 'copy_1'),
          throwsArgumentError,
        );
        verifyZeroInteractions(mockDio);
      });

      test('a field both set and cleared is an ArgumentError that names it and '
          'not its value, before the request', () {
        final full = CopyDraft(
          condition: GameCondition.poor,
          acquiredOn: PartialDate.day(1987, 6, 5),
          acquiredFrom: _secret,
          pricePaid: const Money(amount: 123456789, currency: 'USD'),
          currentValue: const Money(amount: 987654321, currency: 'USD'),
          note: _secret,
        );
        for (final field in CopyField.values) {
          expect(
            () => remote.updateCopy(
              'gc_1',
              'copy_1',
              set: full,
              clear: {
                field,
              },
            ),
            throwsA(
              isA<ArgumentError>()
                  .having((e) => '$e', 'text', contains(field.name))
                  .having((e) => '$e', 'text', isNot(contains(_secret)))
                  .having((e) => '$e', 'text', isNot(contains('123456789')))
                  .having((e) => '$e', 'text', isNot(contains('987654321')))
                  .having((e) => '$e', 'text', isNot(contains('1987'))),
            ),
            reason: field.name,
          );
        }
        verifyZeroInteractions(mockDio);
      });

      test('a 2xx with no copy object is permanent', () {
        stubPatch(_resp({'message': 'ok'}));

        expect(
          () => remote.updateCopy(
            'gc_1',
            'copy_1',
            clear: const {CopyField.note},
          ),
          throwsA(isA<GameCollectionRemotePermanentException>()),
        );
      });

      test('a connection fault is transient, and names nothing private', () {
        stubPatchThrows(_dioError(DioExceptionType.connectionError));

        expect(
          () => remote.updateCopy(
            'gc_1',
            'copy_1',
            set: const CopyDraft(note: _secret),
          ),
          throwsA(
            isA<GameCollectionRemoteTransientException>().having(
              (e) => '$e ${e.message} ${e.cause}',
              'text',
              isNot(contains(_secret)),
            ),
          ),
        );
      });
    });

    group('an id that is not one path segment throws before the request', () {
      for (final id in ['', 'gc/1', 'gc 1', '../gc', 'gc?x=1']) {
        test('${id.isEmpty ? '(empty)' : id}, as an entry id or a copy id', () {
          expect(
            () => remote.addCopy(id, clientRequestId: 'key_1'),
            throwsArgumentError,
          );
          expect(
            () => remote.removeCopy(
              id,
              'copy_1',
              removedOn: PartialDate.year(2020),
            ),
            throwsArgumentError,
          );
          expect(
            () => remote.removeCopy(
              'gc_1',
              id,
              removedOn: PartialDate.year(2020),
            ),
            throwsArgumentError,
          );
          for (final (entryId, copyId) in [(id, 'copy_1'), ('gc_1', id)]) {
            expect(
              () => remote.updateCopy(
                entryId,
                copyId,
                clear: const {CopyField.note},
              ),
              throwsArgumentError,
            );
          }
          verifyZeroInteractions(mockDio);
        });
      }
    });

    group('what the owner keeps private stays out of every failure', () {
      final draft = CopyDraft(
        acquiredOn: PartialDate.day(1987, 6, 5),
        acquiredFrom: _secret,
        pricePaid: const Money(amount: 123456789, currency: 'USD'),
        currentValue: const Money(amount: 987654321, currency: 'USD'),
        note: _secret,
      );

      /// Nothing the owner keeps private: not a value, not the date.
      void expectPrivateAbsent(String text) {
        expect(text, isNot(contains(_secret)));
        expect(text, isNot(contains('123456789')));
        expect(text, isNot(contains('987654321')));
        expect(text, isNot(contains('1987')));
      }

      void expectClean(GameCollectionRemoteException failure) {
        [
          failure.message,
          failure.toString(),
          '${failure.cause}',
        ].forEach(expectPrivateAbsent);
      }

      /// For a failure whose cause is the decoder's own error, which this
      /// source does not write, so only what it writes is held to the rule.
      void expectMessageClean(GameCollectionRemoteException failure) {
        expectPrivateAbsent(failure.message);
        expectPrivateAbsent(failure.toString());
      }

      DioException failing(DioExceptionType type, {int? status, Object? body}) {
        final options = RequestOptions(
          path: _path,
          data: {'note': _secret, 'acquiredFrom': _secret},
        );
        return DioException(
          type: type,
          requestOptions: options,
          response: status == null
              ? null
              : Response<String>(
                  requestOptions: options,
                  statusCode: status,
                  data: jsonEncode(body ?? _errorEnvelope(status)),
                ),
        );
      }

      test('a connection fault', () async {
        stubPostThrows(failing(DioExceptionType.connectionError));

        try {
          await remote.addCopy('gc_1', clientRequestId: 'k', draft: draft);
          fail('expected a failure');
        } on GameCollectionRemoteTransientException catch (error) {
          expectClean(error);
        }
      });

      test('a refusal and a server error', () async {
        for (final status in [400, 409, 500]) {
          stubPostThrows(
            failing(DioExceptionType.badResponse, status: status),
          );
          try {
            await remote.addCopy('gc_1', clientRequestId: 'k', draft: draft);
            fail('expected a failure');
          } on GameCollectionRemoteException catch (error) {
            expectClean(error);
          }
        }
      });

      test('an error body that echoes the private values', () async {
        final echo = {
          ..._errorEnvelope(400),
          'message': [
            'note $_secret',
            'acquiredFrom $_secret',
            'pricePaid 123456789 USD',
            'currentValue 987654321 USD',
            'acquiredOn 1987-06-05',
          ],
          'code': 'COLLECTION_DATE_IN_FUTURE',
          'field': 'acquiredOn',
        };
        stubPostThrows(
          failing(DioExceptionType.badResponse, status: 400, body: echo),
        );

        try {
          await remote.addCopy('gc_1', clientRequestId: 'k', draft: draft);
          fail('expected a failure');
        } on GameCollectionRemotePermanentException catch (error) {
          expect(error.code, CollectionErrorCode.dateInFuture);
          expectMessageClean(error);
        }
      });

      test('a 2xx cut off mid-body', () async {
        final whole = jsonEncode({
          'copy': _copyJson(
            acquiredOn: '1987-06-05',
            acquiredFrom: _secret,
            note: _secret,
            pricePaid: {'amount': 123456789, 'currency': 'USD'},
            currentValue: {'amount': 987654321, 'currency': 'USD'},
          ),
        });
        stubPost(
          Response<String>(
            data: whole.substring(0, whole.length - 40),
            statusCode: 201,
            requestOptions: RequestOptions(path: _path),
          ),
        );

        try {
          await remote.addCopy('gc_1', clientRequestId: 'k', draft: draft);
          fail('expected a failure');
        } on GameCollectionRemoteException catch (error) {
          expectMessageClean(error);
          // Held to the same rule, so a leak through the decoder's own error
          // shows up here too rather than going unremarked.
          expectClean(error);
        }
      });

      test('a copy the response cannot map', () async {
        stubPost(
          _resp({
            'copy': {'note': _secret, 'acquiredFrom': _secret},
          }, statusCode: 201),
        );

        try {
          await remote.addCopy('gc_1', clientRequestId: 'k', draft: draft);
          fail('expected a failure');
        } on GameCollectionRemoteException catch (error) {
          expectClean(error);
        }
      });
    });
  });

  group("a copy's history (#1134)", () {
    /// A coded refusal, as the backend writes one.
    Map<String, dynamic> coded(int status, String code) => {
      'statusCode': status,
      'message': 'errors.game_collection.refused',
      'error': _reasonPhrase[status] ?? 'Error',
      'code': code,
    };

    DioException refusal(int status, String code) => _dioError(
      DioExceptionType.badResponse,
      status: status,
      body: coded(status, code),
    );

    group('fetchCopies', () {
      test('reads every copy of the entry, removed and taken back too, in '
          "the server's order", () async {
        stubGet(
          _resp({
            'copies': [
              _copyJson(id: 'owned'),
              _copyJson(
                id: 'sold',
                removedAt: '2026-03-01T12:00:00.001Z',
                removedOn: '2026-02',
                removeReason: 'Sold',
              ),
              _copyJson(id: 'never', retractedAt: '2026-04-01T08:00:00.000Z'),
            ],
          }),
        );

        final copies = await remote.fetchCopies('gc_1');

        verify(
          () => mockDio.get<String>(
            '$_path/gc_1/copies',
            options: any(named: 'options'),
            queryParameters: any(named: 'queryParameters'),
          ),
        ).called(1);
        expect(copies.map((copy) => copy.id), ['owned', 'sold', 'never']);
        expect(copies[0].isOwned, isTrue);
        expect(copies[1].removedAt, DateTime.utc(2026, 3, 1, 12, 0, 0, 1));
        expect(copies[1].removedOn, PartialDate.month(2026, 2));
        expect(copies[1].removeReason, GameRemovalReason.sold);
        expect(copies[2].retractedAt, DateTime.utc(2026, 4, 1, 8));
        expect(copies.every((copy) => !copy.isLocalOnly), isTrue);
      });

      test('a reason a newer server adds reads as none', () async {
        stubGet(
          _resp({
            'copies': [
              _copyJson(
                removedAt: '2026-03-01T12:00:00.000Z',
                removedOn: '2026',
                removeReason: 'Donated',
              ),
            ],
          }),
        );

        final [copy] = await remote.fetchCopies('gc_1');

        expect(copy.removeReason, isNull);
        expect(copy.removedOn, PartialDate.year(2026));
      });

      test('a 2xx with no copies list is permanent', () {
        stubGet(_resp({'message': 'ok'}));

        expect(
          () => remote.fetchCopies('gc_1'),
          throwsA(isA<GameCollectionRemotePermanentException>()),
        );
      });

      test('an entry the server has not is not found', () {
        stubGetThrows(refusal(404, 'COLLECTION_ENTRY_NOT_FOUND'));

        expect(
          () => remote.fetchCopies('gc_1'),
          throwsA(isA<GameCollectionNotFoundException>()),
        );
      });

      test('a connection fault is transient', () {
        stubGetThrows(_dioError(DioExceptionType.connectionError));

        expect(
          () => remote.fetchCopies('gc_1'),
          throwsA(isA<GameCollectionRemoteTransientException>()),
        );
      });
    });

    group('takeBackCopy', () {
      test("posts to the copy's retraction, and answers the copy taken "
          'back', () async {
        stubPost(
          _resp({
            'copy': _copyJson(retractedAt: '2026-04-01T08:00:00.000Z'),
            'message': 'ok',
          }),
        );

        final copy = await remote.takeBackCopy('gc_1', 'copy_1');

        verify(
          () => mockDio.post<String>(
            '$_path/gc_1/copies/copy_1/retraction',
            options: any(named: 'options'),
            data: any(named: 'data'),
          ),
        ).called(1);
        expect(copy.retractedAt, DateTime.utc(2026, 4, 1, 8));
        expect(copy.isOwned, isFalse);
      });

      test('the last copy owned is refused by its code', () {
        stubPostThrows(refusal(409, 'COLLECTION_LAST_COPY'));

        expect(
          () => remote.takeBackCopy('gc_1', 'copy_1'),
          throwsA(
            isA<GameCollectionRemotePermanentException>().having(
              (e) => e.code,
              'code',
              CollectionErrorCode.lastCopy,
            ),
          ),
        );
      });

      test('a copy the entry has not is not found', () {
        stubPostThrows(refusal(404, 'COLLECTION_COPY_NOT_FOUND'));

        expect(
          () => remote.takeBackCopy('gc_1', 'copy_1'),
          throwsA(isA<GameCollectionCopyNotFoundException>()),
        );
      });
    });

    group('undoTakeBackCopy', () {
      test("deletes the copy's retraction, and answers the copy", () async {
        stubDelete(_resp({'copy': _copyJson(), 'message': 'ok'}));

        final copy = await remote.undoTakeBackCopy('gc_1', 'copy_1');

        verify(
          () => mockDio.delete<String>(
            '$_path/gc_1/copies/copy_1/retraction',
            options: any(named: 'options'),
            queryParameters: any(named: 'queryParameters'),
          ),
        ).called(1);
        expect(copy.isOwned, isTrue);
      });

      test('an entry that owns the most copies it can is refused by its '
          'code', () {
        stubDeleteThrows(refusal(409, 'COLLECTION_COPY_LIMIT_REACHED'));

        expect(
          () => remote.undoTakeBackCopy('gc_1', 'copy_1'),
          throwsA(
            isA<GameCollectionRemotePermanentException>().having(
              (e) => e.code,
              'code',
              CollectionErrorCode.copyLimitReached,
            ),
          ),
        );
      });
    });

    group('fetchCopyRevisions', () {
      test("reads each version, newest first, under the copy's id", () async {
        stubGet(
          _resp({
            'revisions': [
              {
                'id': 'rev_2',
                'createdAt': '2026-05-02T10:00:00.000Z',
                'values': {
                  'release': null,
                  'condition': 'Good',
                  'acquiredOn': '2019',
                  'acquiredFrom': null,
                  'pricePaid': null,
                  'currentValue': null,
                  'note': null,
                  'removedAt': '2026-05-01T10:00:00.000Z',
                  'removedOn': '2026-05-01',
                  'removeReason': 'Traded',
                },
              },
              {
                'id': 'rev_1',
                'createdAt': '2026-04-02T10:00:00.000Z',
                'values': {
                  'release': {
                    'id': 'rel_1',
                    'editionName': 'Deluxe',
                    'releaseYear': 2018,
                  },
                  'condition': 'VeryGood',
                  'acquiredOn': '2019-03',
                  'acquiredFrom': 'Local shop',
                  'pricePaid': {'amount': 4999, 'currency': 'USD'},
                  'currentValue': null,
                  'note': 'Sleeved',
                  'removedAt': null,
                  'removedOn': null,
                  'removeReason': null,
                },
              },
            ],
          }),
        );

        final revisions = await remote.fetchCopyRevisions('gc_1', 'copy_1');

        verify(
          () => mockDio.get<String>(
            '$_path/gc_1/copies/copy_1/revisions',
            options: any(named: 'options'),
            queryParameters: any(named: 'queryParameters'),
          ),
        ).called(1);
        expect(revisions.map((revision) => revision.id), ['rev_2', 'rev_1']);
        final [removed, owned] = revisions;
        expect(removed.createdAt, DateTime.utc(2026, 5, 2, 10));
        expect(removed.values.id, 'copy_1');
        expect(removed.values.removedOn, PartialDate.day(2026, 5, 1));
        expect(removed.values.removeReason, GameRemovalReason.traded);
        expect(removed.values.isOwned, isFalse);
        expect(owned.values.id, 'copy_1');
        expect(owned.values.release?.editionName, 'Deluxe');
        expect(
          owned.values.pricePaid,
          const Money(amount: 4999, currency: 'USD'),
        );
        expect(owned.values.isOwned, isTrue);
      });

      test('a version with no id is permanent', () {
        stubGet(
          _resp({
            'revisions': [
              {
                'createdAt': '2026-05-02T10:00:00.000Z',
                'values': <String, dynamic>{},
              },
            ],
          }),
        );

        expect(
          () => remote.fetchCopyRevisions('gc_1', 'copy_1'),
          throwsA(isA<GameCollectionRemotePermanentException>()),
        );
      });
    });

    group('restoreCopyRevision', () {
      test("posts to the version's restore, and answers the copy", () async {
        stubPost(
          _resp({
            'copy': _copyJson(
              removedAt: '2026-05-01T10:00:00.000Z',
              removedOn: '2026-05-01',
            ),
            'message': 'ok',
          }),
        );

        final copy = await remote.restoreCopyRevision(
          'gc_1',
          'copy_1',
          'rev_2',
        );

        verify(
          () => mockDio.post<String>(
            '$_path/gc_1/copies/copy_1/revisions/rev_2/restore',
            options: any(named: 'options'),
            data: any(named: 'data'),
          ),
        ).called(1);
        expect(copy.removedOn, PartialDate.day(2026, 5, 1));
      });

      test('a version the copy has not is refused by its code', () {
        stubPostThrows(refusal(404, 'COLLECTION_REVISION_NOT_FOUND'));

        expect(
          () => remote.restoreCopyRevision('gc_1', 'copy_1', 'rev_2'),
          throwsA(
            isA<GameCollectionRemotePermanentException>().having(
              (e) => e.code,
              'code',
              CollectionErrorCode.revisionNotFound,
            ),
          ),
        );
      });

      test("the server's 403 is a refusal, never retried", () {
        stubPostThrows(_dioError(DioExceptionType.badResponse, status: 403));

        expect(
          () => remote.restoreCopyRevision('gc_1', 'copy_1', 'rev_2'),
          throwsA(
            isA<GameCollectionRemotePermanentException>()
                .having((e) => e.statusCode, 'statusCode', 403)
                .having((e) => e.isRetryable, 'isRetryable', isFalse),
          ),
        );
      });

      test('a restore that would own one copy too many is refused by its '
          'code', () {
        stubPostThrows(refusal(409, 'COLLECTION_COPY_LIMIT_REACHED'));

        expect(
          () => remote.restoreCopyRevision('gc_1', 'copy_1', 'rev_2'),
          throwsA(
            isA<GameCollectionRemotePermanentException>().having(
              (e) => e.code,
              'code',
              CollectionErrorCode.copyLimitReached,
            ),
          ),
        );
      });
    });

    group('an id that is not one path segment throws before the request', () {
      for (final id in ['', 'gc/1', 'gc 1', '../gc', 'gc?x=1']) {
        test('${id.isEmpty ? '(empty)' : id}, as any id of the route', () {
          expect(() => remote.fetchCopies(id), throwsArgumentError);
          for (final (entryId, copyId) in [(id, 'copy_1'), ('gc_1', id)]) {
            expect(
              () => remote.takeBackCopy(entryId, copyId),
              throwsArgumentError,
            );
            expect(
              () => remote.undoTakeBackCopy(entryId, copyId),
              throwsArgumentError,
            );
            expect(
              () => remote.fetchCopyRevisions(entryId, copyId),
              throwsArgumentError,
            );
          }
          for (final (entryId, copyId, revisionId) in [
            (id, 'copy_1', 'rev_1'),
            ('gc_1', id, 'rev_1'),
            ('gc_1', 'copy_1', id),
          ]) {
            expect(
              () => remote.restoreCopyRevision(entryId, copyId, revisionId),
              throwsArgumentError,
            );
          }
          verifyZeroInteractions(mockDio);
        });
      }
    });
  });

  group("a rating's history (#1134)", () {
    /// A coded refusal, as the backend writes one.
    Map<String, dynamic> coded(int status, String code) => {
      'statusCode': status,
      'message': 'errors.game_collection.refused',
      'error': _reasonPhrase[status] ?? 'Error',
      'code': code,
    };

    DioException refusal(int status, String code) => _dioError(
      DioExceptionType.badResponse,
      status: status,
      body: coded(status, code),
    );

    /// A rating change as the entry's owner reads it (backend
    /// `CollectionRatingChangeDto`).
    Map<String, dynamic> changeJson({
      String id = 'rc_1',
      Object? rating = 7,
      Object? occurredOn = '2019-03',
      Object? retractedAt,
      Object? createdAt = '2026-01-15T10:30:00.000Z',
    }) => {
      'id': id,
      'rating': rating,
      'occurredOn': occurredOn,
      'retractedAt': retractedAt,
      'createdAt': createdAt,
    };

    Map<String, dynamic> capturedPostBody() =>
        verify(
              () => mockDio.post<String>(
                any(),
                options: any(named: 'options'),
                data: captureAny(named: 'data'),
              ),
            ).captured.single
            as Map<String, dynamic>;

    Map<String, dynamic> capturedPatchBody() =>
        verify(
              () => mockDio.patch<String>(
                any(),
                options: any(named: 'options'),
                data: captureAny(named: 'data'),
              ),
            ).captured.single
            as Map<String, dynamic>;

    group('fetchRatings', () {
      test(
        "reads every change, taken back too, in the server's order",
        () async {
          stubGet(
            _resp({
              'ratings': [
                changeJson(id: 'undated', occurredOn: null, rating: 5),
                changeJson(id: 'cleared', rating: null, occurredOn: '2019'),
                changeJson(
                  id: 'never',
                  occurredOn: '2020-06-02',
                  retractedAt: '2026-04-01T08:00:00.000Z',
                ),
              ],
            }),
          );

          final changes = await remote.fetchRatings('gc_1');

          verify(
            () => mockDio.get<String>(
              '$_path/gc_1/ratings',
              options: any(named: 'options'),
              queryParameters: any(named: 'queryParameters'),
            ),
          ).called(1);
          expect(changes.map((change) => change.id), [
            'undated',
            'cleared',
            'never',
          ]);
          final [undated, cleared, never] = changes;
          expect(undated.rating, 5);
          expect(undated.occurredOn, isNull);
          expect(undated.createdAt, DateTime.utc(2026, 1, 15, 10, 30));
          expect(cleared.rating, isNull);
          expect(cleared.cleared, isTrue);
          expect(cleared.occurredOn, PartialDate.year(2019));
          expect(never.occurredOn, PartialDate.day(2020, 6, 2));
          expect(never.retractedAt, DateTime.utc(2026, 4, 1, 8));
          expect(never.isTakenBack, isTrue);
        },
      );

      test('a date this build cannot read reads as unknown', () async {
        stubGet(
          _resp({
            'ratings': [changeJson(occurredOn: '2019-W12')],
          }),
        );

        final [change] = await remote.fetchRatings('gc_1');

        expect(change.occurredOn, isNull);
        expect(change.rating, 7);
      });

      test('a change with no id is permanent', () {
        stubGet(
          _resp({
            'ratings': [
              {'rating': 7, 'createdAt': '2026-01-15T10:30:00.000Z'},
            ],
          }),
        );

        expect(
          () => remote.fetchRatings('gc_1'),
          throwsA(isA<GameCollectionRemotePermanentException>()),
        );
      });

      test('a 2xx with no ratings list is permanent', () {
        stubGet(_resp({'message': 'ok'}));

        expect(
          () => remote.fetchRatings('gc_1'),
          throwsA(isA<GameCollectionRemotePermanentException>()),
        );
      });

      test('an entry the server has not is not found', () {
        stubGetThrows(refusal(404, 'COLLECTION_ENTRY_NOT_FOUND'));

        expect(
          () => remote.fetchRatings('gc_1'),
          throwsA(isA<GameCollectionNotFoundException>()),
        );
      });

      test('a connection fault is transient', () {
        stubGetThrows(_dioError(DioExceptionType.connectionError));

        expect(
          () => remote.fetchRatings('gc_1'),
          throwsA(isA<GameCollectionRemoteTransientException>()),
        );
      });
    });

    group('addRating', () {
      test(
        'posts the rating, its date and the key, and answers the change',
        () async {
          stubPost(
            _resp({
              'ratingChange': changeJson(id: 'rc_new'),
              'message': 'ok',
            }, statusCode: 201),
          );

          final change = await remote.addRating(
            'gc_1',
            rating: 7,
            occurredOn: PartialDate.month(2019, 3),
            clientRequestId: 'key_1',
          );

          expect(
            verify(
              () => mockDio.post<String>(
                '$_path/gc_1/ratings',
                options: any(named: 'options'),
                data: captureAny(named: 'data'),
              ),
            ).captured.single,
            equals({
              'rating': 7,
              'occurredOn': '2019-03',
              'clientRequestId': 'key_1',
            }),
          );
          expect(change.id, 'rc_new');
          expect(change.rating, 7);
        },
      );

      test('a cleared rating is sent as null, not left out', () async {
        stubPost(
          _resp({
            'ratingChange': changeJson(rating: null),
          }, statusCode: 201),
        );

        final change = await remote.addRating(
          'gc_1',
          rating: null,
          occurredOn: PartialDate.year(2019),
          clientRequestId: 'key_1',
        );

        final body = capturedPostBody();
        expect(body.containsKey('rating'), isTrue);
        expect(body['rating'], isNull);
        expect(body['occurredOn'], '2019');
        expect(change.cleared, isTrue);
      });

      test('a date that has begun nowhere yet is refused by its code', () {
        stubPostThrows(refusal(400, 'COLLECTION_DATE_IN_FUTURE'));

        expect(
          () => remote.addRating(
            'gc_1',
            rating: 7,
            occurredOn: PartialDate.year(2019),
            clientRequestId: 'key_1',
          ),
          throwsA(
            isA<GameCollectionRemotePermanentException>().having(
              (e) => e.code,
              'code',
              CollectionErrorCode.dateInFuture,
            ),
          ),
        );
      });

      test('a 2xx with no change in it is permanent', () {
        stubPost(_resp({'message': 'ok'}, statusCode: 201));

        expect(
          () => remote.addRating(
            'gc_1',
            rating: 7,
            occurredOn: PartialDate.year(2019),
            clientRequestId: 'key_1',
          ),
          throwsA(isA<GameCollectionRemotePermanentException>()),
        );
      });

      test('a key or a rating the server would refuse is rejected before '
          'the request', () {
        for (final key in ['', '   ', 'k' * 129]) {
          expect(
            () => remote.addRating(
              'gc_1',
              rating: 7,
              occurredOn: PartialDate.year(2019),
              clientRequestId: key,
            ),
            throwsArgumentError,
            reason: 'key of ${key.length} characters',
          );
        }
        for (final rating in [0, 11]) {
          expect(
            () => remote.addRating(
              'gc_1',
              rating: rating,
              occurredOn: PartialDate.year(2019),
              clientRequestId: 'key_1',
            ),
            throwsArgumentError,
            reason: 'rating $rating',
          );
        }
        verifyZeroInteractions(mockDio);
      });
    });

    group('updateRating', () {
      test(
        'patches the change it names with what is set, and answers it',
        () async {
          stubPatch(
            _resp({
              'ratingChange': changeJson(rating: 9),
              'message': 'ok',
            }),
          );

          final change = await remote.updateRating('gc_1', 'rc_1', rating: 9);

          expect(
            verify(
              () => mockDio.patch<String>(
                '$_path/gc_1/ratings/rc_1',
                options: any(named: 'options'),
                data: captureAny(named: 'data'),
              ),
            ).captured.single,
            equals({'rating': 9}),
          );
          expect(change.rating, 9);
        },
      );

      test('a date is sent at its own precision', () async {
        stubPatch(_resp({'ratingChange': changeJson()}));

        await remote.updateRating(
          'gc_1',
          'rc_1',
          occurredOn: PartialDate.day(2019, 3, 2),
        );

        expect(capturedPatchBody(), equals({'occurredOn': '2019-03-02'}));
      });

      test('a cleared rating and an unknown date are sent as null', () async {
        stubPatch(_resp({'ratingChange': changeJson(rating: null)}));

        await remote.updateRating(
          'gc_1',
          'rc_1',
          clearRating: true,
          clearDate: true,
        );

        expect(
          capturedPatchBody(),
          equals({'rating': null, 'occurredOn': null}),
        );
      });

      test('nothing to change, or a field both set and cleared, is rejected '
          'before the request', () {
        expect(() => remote.updateRating('gc_1', 'rc_1'), throwsArgumentError);
        expect(
          () => remote.updateRating(
            'gc_1',
            'rc_1',
            rating: 7,
            clearRating: true,
          ),
          throwsArgumentError,
        );
        expect(
          () => remote.updateRating(
            'gc_1',
            'rc_1',
            occurredOn: PartialDate.year(2019),
            clearDate: true,
          ),
          throwsArgumentError,
        );
        expect(
          () => remote.updateRating('gc_1', 'rc_1', rating: 11),
          throwsArgumentError,
        );
        verifyZeroInteractions(mockDio);
      });

      test('a change the entry has not, or one taken back, is refused by its '
          'code', () {
        stubPatchThrows(refusal(404, 'COLLECTION_RATING_CHANGE_NOT_FOUND'));

        expect(
          () => remote.updateRating('gc_1', 'rc_1', rating: 7),
          throwsA(
            isA<GameCollectionRemotePermanentException>().having(
              (e) => e.code,
              'code',
              CollectionErrorCode.ratingChangeNotFound,
            ),
          ),
        );
      });
    });

    group('takeBackRating', () {
      test(
        "posts to the change's retraction, and answers it taken back",
        () async {
          stubPost(
            _resp({
              'ratingChange': changeJson(
                retractedAt: '2026-04-01T08:00:00.000Z',
              ),
              'message': 'ok',
            }),
          );

          final change = await remote.takeBackRating('gc_1', 'rc_1');

          verify(
            () => mockDio.post<String>(
              '$_path/gc_1/ratings/rc_1/retraction',
              options: any(named: 'options'),
              data: any(named: 'data'),
            ),
          ).called(1);
          expect(change.isTakenBack, isTrue);
        },
      );

      test('a change the entry has not is refused by its code', () {
        stubPostThrows(refusal(404, 'COLLECTION_RATING_CHANGE_NOT_FOUND'));

        expect(
          () => remote.takeBackRating('gc_1', 'rc_1'),
          throwsA(
            isA<GameCollectionRemotePermanentException>().having(
              (e) => e.code,
              'code',
              CollectionErrorCode.ratingChangeNotFound,
            ),
          ),
        );
      });
    });

    group('undoTakeBackRating', () {
      test("deletes the change's retraction, and answers it", () async {
        stubDelete(_resp({'ratingChange': changeJson(), 'message': 'ok'}));

        final change = await remote.undoTakeBackRating('gc_1', 'rc_1');

        verify(
          () => mockDio.delete<String>(
            '$_path/gc_1/ratings/rc_1/retraction',
            options: any(named: 'options'),
            queryParameters: any(named: 'queryParameters'),
          ),
        ).called(1);
        expect(change.isTakenBack, isFalse);
      });
    });

    group('fetchRatingRevisions', () {
      test('reads each version, newest first', () async {
        stubGet(
          _resp({
            'revisions': [
              {
                'id': 'rr_2',
                'createdAt': '2026-05-02T10:00:00.000Z',
                'values': {'rating': null, 'occurredOn': null},
              },
              {
                'id': 'rr_1',
                'createdAt': '2026-04-02T10:00:00.000Z',
                'values': {'rating': 6, 'occurredOn': '2018-11'},
              },
            ],
          }),
        );

        final revisions = await remote.fetchRatingRevisions('gc_1', 'rc_1');

        verify(
          () => mockDio.get<String>(
            '$_path/gc_1/ratings/rc_1/revisions',
            options: any(named: 'options'),
            queryParameters: any(named: 'queryParameters'),
          ),
        ).called(1);
        expect(revisions, [
          RatingRevision(id: 'rr_2', createdAt: DateTime.utc(2026, 5, 2, 10)),
          RatingRevision(
            id: 'rr_1',
            createdAt: DateTime.utc(2026, 4, 2, 10),
            rating: 6,
            occurredOn: PartialDate.month(2018, 11),
          ),
        ]);
      });

      test('a version with no id is permanent', () {
        stubGet(
          _resp({
            'revisions': [
              {
                'createdAt': '2026-05-02T10:00:00.000Z',
                'values': {'rating': 6, 'occurredOn': null},
              },
            ],
          }),
        );

        expect(
          () => remote.fetchRatingRevisions('gc_1', 'rc_1'),
          throwsA(isA<GameCollectionRemotePermanentException>()),
        );
      });
    });

    group('restoreRatingRevision', () {
      test("posts to the version's restore, and answers the change", () async {
        stubPost(
          _resp({
            'ratingChange': changeJson(rating: 6, occurredOn: '2018-11'),
            'message': 'ok',
          }),
        );

        final change = await remote.restoreRatingRevision(
          'gc_1',
          'rc_1',
          'rr_1',
        );

        verify(
          () => mockDio.post<String>(
            '$_path/gc_1/ratings/rc_1/revisions/rr_1/restore',
            options: any(named: 'options'),
            data: any(named: 'data'),
          ),
        ).called(1);
        expect(change.rating, 6);
        expect(change.occurredOn, PartialDate.month(2018, 11));
      });

      test('a version the change has not is refused by its code', () {
        stubPostThrows(refusal(404, 'COLLECTION_REVISION_NOT_FOUND'));

        expect(
          () => remote.restoreRatingRevision('gc_1', 'rc_1', 'rr_1'),
          throwsA(
            isA<GameCollectionRemotePermanentException>().having(
              (e) => e.code,
              'code',
              CollectionErrorCode.revisionNotFound,
            ),
          ),
        );
      });

      test("the server's 403 is a refusal, never retried", () {
        stubPostThrows(_dioError(DioExceptionType.badResponse, status: 403));

        expect(
          () => remote.restoreRatingRevision('gc_1', 'rc_1', 'rr_1'),
          throwsA(
            isA<GameCollectionRemotePermanentException>()
                .having((e) => e.statusCode, 'statusCode', 403)
                .having((e) => e.isRetryable, 'isRetryable', isFalse),
          ),
        );
      });
    });

    group('an id that is not one path segment throws before the request', () {
      for (final id in ['', 'gc/1', 'gc 1', '../gc', 'gc?x=1']) {
        test('${id.isEmpty ? '(empty)' : id}, as any id of the route', () {
          expect(() => remote.fetchRatings(id), throwsArgumentError);
          expect(
            () => remote.addRating(
              id,
              rating: 7,
              occurredOn: PartialDate.year(2019),
              clientRequestId: 'key_1',
            ),
            throwsArgumentError,
          );
          for (final (entryId, ratingId) in [(id, 'rc_1'), ('gc_1', id)]) {
            expect(
              () => remote.updateRating(entryId, ratingId, rating: 7),
              throwsArgumentError,
            );
            expect(
              () => remote.takeBackRating(entryId, ratingId),
              throwsArgumentError,
            );
            expect(
              () => remote.undoTakeBackRating(entryId, ratingId),
              throwsArgumentError,
            );
            expect(
              () => remote.fetchRatingRevisions(entryId, ratingId),
              throwsArgumentError,
            );
          }
          for (final (entryId, ratingId, revisionId) in [
            (id, 'rc_1', 'rr_1'),
            ('gc_1', id, 'rr_1'),
            ('gc_1', 'rc_1', id),
          ]) {
            expect(
              () => remote.restoreRatingRevision(entryId, ratingId, revisionId),
              throwsArgumentError,
            );
          }
          verifyZeroInteractions(mockDio);
        });
      }
    });
  });

  group('an entry id that could reach another route is rejected before the '
      'request (#121)', () {
    // Empty, a second segment, a space, a parent segment, a query: each
    // leaves the entry route, and Nest answers an unmatched route with the
    // envelope 404 a missing row gets, which a removal reads as done.
    for (final id in ['', 'gc/server', 'gc server', '../gc', 'gc?x=1']) {
      test('${id.isEmpty ? '(empty)' : id}, on a fetch, an update and a '
          'removal', () {
        expect(() => remote.fetchEntry(id), throwsArgumentError);
        expect(
          () => remote.updateEntry(id: id, rating: 2),
          throwsArgumentError,
        );
        expect(() => remote.removeEntry(id), throwsArgumentError);
        verifyZeroInteractions(mockDio);
      });
    }

    test('a cuid2, the shape of every id the server mints, goes out', () async {
      stubDelete(
        _resp({
          'collection': _entryJson(deletedAt: '2026-03-01T12:00:00.000Z'),
        }),
      );

      await remote.removeEntry('tz4a98xxat96iws9zmbrgj3a');

      verify(
        () => mockDio.delete<String>(
          '$_path/tz4a98xxat96iws9zmbrgj3a',
          options: any(named: 'options'),
          queryParameters: any(named: 'queryParameters'),
        ),
      ).called(1);
    });
  });

  group('status classification', () {
    test('401, 408, 429 and every 5xx are transient', () async {
      for (final status in [401, 408, 429, 500, 502, 503]) {
        stubGetThrows(_dioError(DioExceptionType.badResponse, status: status));
        expect(
          () => remote.fetchEntry('gc_1'),
          throwsA(
            isA<GameCollectionRemoteTransientException>().having(
              (e) => e.isRetryable,
              'isRetryable',
              isTrue,
            ),
          ),
          reason: 'status $status should be transient',
        );
      }
    });

    test(
      '400, 409, 422, and an envelope-carrying 403, are permanent',
      () async {
        for (final status in [400, 403, 409, 422]) {
          stubGetThrows(
            _dioError(DioExceptionType.badResponse, status: status),
          );
          expect(
            () => remote.fetchEntry('gc_1'),
            throwsA(
              isA<GameCollectionRemotePermanentException>().having(
                (e) => e.isRetryable,
                'isRetryable',
                isFalse,
              ),
            ),
            reason: 'status $status should be permanent',
          );
        }
      },
    );

    // The counterpart to the 403 row above. Without an envelope the API did
    // not write the response, so the status says nothing about the request
    // and the entry must survive for a retry (#365).
    test('a 403 without the API envelope is transient', () async {
      stubGetThrows(
        _dioError(
          DioExceptionType.badResponse,
          status: 403,
          body: '<html>Blocked</html>',
        ),
      );

      expect(
        () => remote.fetchEntry('gc_1'),
        throwsA(
          isA<GameCollectionRemoteTransientException>().having(
            (e) => e.isRetryable,
            'isRetryable',
            isTrue,
          ),
        ),
      );
    });

    // The backend renders a deadlock that outlived its own retry as a 409
    // saying `retryable: true` (backend #398). The request was fine, so the
    // queued write must not read as rejected (#431). The plain 409 in the
    // permanent row above carries no such field.
    group('a deadlock 409 (#431)', () {
      Map<String, dynamic> deadlock({required Object retryable}) => {
        ..._errorEnvelope(409),
        'code': 'TransactionDeadlockError',
        'retryable': retryable,
      };

      test('thrown, saying retryable: true, is transient', () async {
        stubPatchThrows(
          _dioError(
            DioExceptionType.badResponse,
            status: 409,
            body: deadlock(retryable: true),
          ),
        );

        await expectLater(
          () => remote.updateEntry(id: 'gc_1', rating: 2),
          throwsA(
            isA<GameCollectionRemoteTransientException>().having(
              (e) => e.statusCode,
              'statusCode',
              409,
            ),
          ),
        );
      });

      test('returned, saying retryable: true, is transient', () async {
        stubPost(_resp2(deadlock(retryable: true), statusCode: 409));

        await expectLater(
          () => remote.addToCollection(
            platformGameId: 'pg_1',
            medium: GameMedium.physical,
          ),
          throwsA(isA<GameCollectionRemoteTransientException>()),
        );
      });

      test('retryable: false keeps it permanent', () async {
        stubPatchThrows(
          _dioError(
            DioExceptionType.badResponse,
            status: 409,
            body: deadlock(retryable: false),
          ),
        );

        await expectLater(
          () => remote.updateEntry(id: 'gc_1', rating: 2),
          throwsA(isA<GameCollectionRemotePermanentException>()),
        );
      });
    });

    test('connection faults without a status are transient', () async {
      for (final type in [
        DioExceptionType.connectionError,
        DioExceptionType.connectionTimeout,
        DioExceptionType.receiveTimeout,
        DioExceptionType.unknown,
      ]) {
        stubGetThrows(_dioError(type));
        expect(
          () => remote.fetchEntry('gc_1'),
          throwsA(isA<GameCollectionRemoteTransientException>()),
          reason: '$type should be transient',
        );
      }
    });

    test('a 2xx response with a null status is transient', () {
      stubGet(_resp({'collection': _entryJson()}, statusCode: null));
      expect(
        () => remote.fetchEntry('gc_1'),
        throwsA(isA<GameCollectionRemoteTransientException>()),
      );
    });

    test('a 3xx surfaced by a permissive validateStatus is transient', () {
      stubGet(_resp({'collection': _entryJson()}, statusCode: 302));
      expect(
        () => remote.fetchEntry('gc_1'),
        throwsA(isA<GameCollectionRemoteTransientException>()),
      );
    });

    test('a non-Dio error escaping the transport is transient', () {
      stubGetThrows(StateError('unexpected'));
      expect(
        () => remote.fetchEntry('gc_1'),
        throwsA(isA<GameCollectionRemoteTransientException>()),
      );
    });
  });

  group('path-prefix deployments', () {
    // The interface promises the per-server Dio's base URL is honoured
    // "path-prefix deployments included". Nothing tested that, and it is not
    // obvious: a leading-slash path WOULD drop the prefix under `Uri.resolve`
    // semantics. Dio does not resolve — it concatenates
    // (`url = baseUrl + url`, dio-5.9.2/lib/src/options.dart:631) — and
    // `DefaultDioFactory.normalizeBaseUrl` strips one trailing slash so the
    // join produces exactly one separator. These two halves are what make the
    // convention work, so both are pinned here.
    Uri resolve(String baseUrl, String path) => RequestOptions(
      path: path,
      baseUrl: DefaultDioFactory.normalizeBaseUrl(baseUrl),
    ).uri;

    test('a path-prefixed base URL keeps its prefix', () {
      expect(
        resolve('https://host.example.com/bge', _path).toString(),
        'https://host.example.com/bge/api/game-collections',
      );
    });

    test('a trailing slash on the base does not double the separator', () {
      expect(
        resolve('https://host.example.com/bge/', _path).toString(),
        'https://host.example.com/bge/api/game-collections',
      );
    });

    test('a bare-origin base URL still resolves', () {
      expect(
        resolve('https://host.example.com', '$_path/gc_1').toString(),
        'https://host.example.com/api/game-collections/gc_1',
      );
    });

    test('a multi-segment prefix survives', () {
      expect(
        resolve('https://host.example.com/a/b/c', _path).toString(),
        'https://host.example.com/a/b/c/api/game-collections',
      );
    });
  });

  group('exception taxonomy', () {
    test('every variant is a GameCollectionRemoteException', () {
      const variants = <GameCollectionRemoteException>[
        GameCollectionRemoteTransientException('t'),
        GameCollectionRemotePermanentException('p'),
        GameCollectionNotFoundException('n'),
        GameCollectionAlreadyRemovedException('a'),
      ];
      for (final variant in variants) {
        expect(variant, isA<GameCollectionRemoteException>());
      }
    });

    test('only the transient variant is retryable', () {
      expect(
        const GameCollectionRemoteTransientException('t').isRetryable,
        isTrue,
      );
      expect(
        const GameCollectionRemotePermanentException('p').isRetryable,
        isFalse,
      );
      expect(const GameCollectionNotFoundException('n').isRetryable, isFalse);
      expect(
        const GameCollectionAlreadyRemovedException('a').isRetryable,
        isFalse,
      );
    });

    test('the two 404 contexts are distinct types', () {
      expect(
        const GameCollectionAlreadyRemovedException('a'),
        isNot(isA<GameCollectionNotFoundException>()),
      );
      expect(
        const GameCollectionNotFoundException('n'),
        isNot(isA<GameCollectionAlreadyRemovedException>()),
      );
    });

    test('toString carries the type and status without the cause', () {
      const error = GameCollectionNotFoundException('gone', statusCode: 404);
      expect(
        error.toString(),
        'GameCollectionNotFoundException(message: gone, statusCode: 404)',
      );
    });
  });
}
