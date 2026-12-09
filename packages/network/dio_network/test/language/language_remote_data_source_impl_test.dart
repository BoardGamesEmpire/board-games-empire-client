import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// A page in the API's list envelope: `{ <key>: [...], pagination }`.
String _pagedBody(
  List<Map<String, dynamic>> rows, {
  int page = 1,
  int limit = 50,
  int? total,
  bool hasMore = false,
}) => jsonEncode({
  'languages': rows,
  'pagination': {
    'page': page,
    'limit': limit,
    'total': total ?? rows.length,
    'totalPages': 1,
    'hasMore': hasMore,
  },
});

/// A language as `GET /api/languages` serializes it: the row with its tags.
Map<String, dynamic> _language({
  required String id,
  required String name,
  List<Map<String, dynamic>> tags = const [],
}) => {
  'id': id,
  'iso6393': 'por',
  'iso6391': 'pt',
  'name': name,
  'nativeName': null,
  'tags': tags,
  'createdAt': '2026-10-01T10:30:00.000Z',
  'updatedAt': '2026-10-14T18:00:00.000Z',
};

/// A tag of [_language], which is the whole row, not the three columns a link
/// carries.
Map<String, dynamic> _languageTag(String id, String tag, String name) => {
  'id': id,
  'tag': tag,
  'script': null,
  'region': null,
  'name': name,
  'nativeName': null,
  'systemSupported': false,
  'source': 'Curated',
  'languageId': 'lang_1',
  'createdAt': '2026-10-01T10:30:00.000Z',
  'updatedAt': '2026-10-14T18:00:00.000Z',
};

/// Nest's rendering of an `HttpException` carrying a message.
String _envelope(int status, String error, String message) =>
    jsonEncode({'statusCode': status, 'message': message, 'error': error});

/// One request as the transport received it.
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

void main() {
  late _RecordingAdapter adapter;

  /// A data source over a real Dio, permissive about status like the
  /// production factories.
  LanguageRemoteDataSource answering(String body, {int status = 200}) {
    adapter = _RecordingAdapter(body, status);
    final dio = Dio(BaseOptions(validateStatus: (_) => true))
      ..httpClientAdapter = adapter;
    return LanguageRemoteDataSourceImpl(dio);
  }

  group('language tag catalogue (#123)', () {
    test('fetchLanguageTags filters by name and flattens tags', () async {
      final remote = answering(
        _pagedBody(
          [
            _language(
              id: 'lang_pt',
              name: 'Portuguese',
              tags: [
                _languageTag('t1', 'pt-BR', 'Portuguese (Brazil)'),
                _languageTag('t2', 'pt-PT', 'Portuguese (Portugal)'),
              ],
            ),
          ],
          total: 7,
          hasMore: true,
        ),
      );

      final page = await remote.fetchLanguageTags(name: 'port');

      final sent = adapter.sent.single;
      expect(sent.method, 'GET');
      expect(sent.path, '/api/languages');
      expect(sent.query, {'page': 1, 'limit': 50, 'name': 'port'});
      expect(page.items, const [
        LanguageTagRef(id: 't1', tag: 'pt-BR', name: 'Portuguese (Brazil)'),
        LanguageTagRef(id: 't2', tag: 'pt-PT', name: 'Portuguese (Portugal)'),
      ]);
      // The languages' paging, which is what the server pages, and not a
      // count of the tags that came out of them.
      expect(page.meta.total, 7);
      expect(page.meta.hasMore, isTrue);
    });

    test('fetchLanguageTags leaves out a blank name', () async {
      for (final blank in <String?>[null, '', '   ']) {
        final remote = answering(_pagedBody([]));

        await remote.fetchLanguageTags(name: blank);

        expect(adapter.sent.single.query, {
          'page': 1,
          'limit': 50,
        }, reason: '"$blank"');
      }
    });

    test('fetchLanguageTags trims the name: the server matches the text as '
        'typed', () async {
      final remote = answering(_pagedBody([]));

      await remote.fetchLanguageTags(name: '  port ');

      expect(adapter.sent.single.query['name'], 'port');
    });

    test(
      'fetchLanguageTags asks for the page and limit it was given',
      () async {
        final remote = answering(_pagedBody([]));

        await remote.fetchLanguageTags(page: 2, limit: 10);

        expect(adapter.sent.single.query, {'page': 2, 'limit': 10});
      },
    );

    test(
      'fetchLanguageTags keeps the catalogue order across languages',
      () async {
        final remote = answering(
          _pagedBody([
            _language(
              id: 'lang_cs',
              name: 'Czech',
              tags: [_languageTag('c1', 'cs', 'Czech')],
            ),
            _language(id: 'lang_tlh', name: 'Klingon'),
            _language(
              id: 'lang_pt',
              name: 'Portuguese',
              tags: [
                _languageTag('p1', 'pt-BR', 'Portuguese (Brazil)'),
                _languageTag('p2', 'pt-PT', 'Portuguese (Portugal)'),
              ],
            ),
          ]),
        );

        final page = await remote.fetchLanguageTags();

        expect(page.items.map((tag) => tag.id), ['c1', 'p1', 'p2']);
      },
    );

    test('a page of languages with no tags has no items, and more behind '
        'it', () async {
      // The server pages languages, and a language may have no tags yet. It
      // adds nothing to the flattened page, so the item count says nothing
      // about whether there is more: only meta.hasMore does.
      final remote = answering(
        _pagedBody(
          [
            _language(id: 'lang_an', name: 'Aragonese'),
            _language(id: 'lang_ast', name: 'Asturian'),
          ],
          total: 120,
          hasMore: true,
        ),
      );

      final page = await remote.fetchLanguageTags();

      expect(page.items, isEmpty);
      expect(page.meta.page, 1);
      expect(page.meta.hasMore, isTrue);
    });
  });

  group('paging ceilings (#123)', () {
    test('a limit over the ceiling throws ArgumentError, before anything is '
        'sent', () async {
      final remote = answering(_pagedBody([]));

      // The server answers a larger limit with a 400, not a clamp.
      const ceiling = LanguageRemoteDataSource.languageTagPageSize;
      expect(ceiling, 50);
      await expectLater(
        remote.fetchLanguageTags(limit: ceiling + 1),
        throwsArgumentError,
      );
      expect(adapter.sent, isEmpty);
    });

    test('a page or limit below one throws ArgumentError, before anything is '
        'sent', () async {
      final remote = answering(_pagedBody([]));

      await expectLater(remote.fetchLanguageTags(page: 0), throwsArgumentError);
      await expectLater(
        remote.fetchLanguageTags(limit: 0),
        throwsArgumentError,
      );
      expect(adapter.sent, isEmpty);
    });
  });

  group('failures (#123)', () {
    test('a 404 from the catalogue is transient even from the API: a list '
        'route is never absent, so it is not deployed', () async {
      final remote = answering(
        _envelope(404, 'Not Found', 'Cannot GET /api/languages'),
        status: 404,
      );

      await expectLater(
        remote.fetchLanguageTags(),
        throwsA(isA<LanguageRemoteTransientException>()),
      );
    });

    test('a 404 with no envelope is transient: something in front of the API '
        'answered', () async {
      final remote = answering('<html>Not Found</html>', status: 404);

      await expectLater(
        remote.fetchLanguageTags(),
        throwsA(isA<LanguageRemoteTransientException>()),
      );
    });

    test('a 409 from the API is permanent: the catalogue has no row to '
        'conflict with, and it will not change', () async {
      final remote = answering(
        _envelope(409, 'Conflict', 'Refused as things stand.'),
        status: 409,
      );

      await expectLater(
        remote.fetchLanguageTags(),
        throwsA(
          isA<LanguageRemotePermanentException>().having(
            (e) => e.statusCode,
            'statusCode',
            409,
          ),
        ),
      );
    });

    test('a 403 from the API is permanent', () async {
      final remote = answering(
        _envelope(403, 'Forbidden', 'No.'),
        status: 403,
      );

      await expectLater(
        remote.fetchLanguageTags(),
        throwsA(isA<LanguageRemotePermanentException>()),
      );
    });

    test('a 403 with no envelope is transient: a proxy answered', () async {
      final remote = answering('blocked', status: 403);

      await expectLater(
        remote.fetchLanguageTags(),
        throwsA(isA<LanguageRemoteTransientException>()),
      );
    });

    test('a 400 with no envelope is transient: a proxy answered, and it '
        'says nothing about the request', () async {
      final remote = answering('Bad Request', status: 400);

      await expectLater(
        remote.fetchLanguageTags(),
        throwsA(
          isA<LanguageRemoteTransientException>().having(
            (e) => e.statusCode,
            'statusCode',
            400,
          ),
        ),
      );
    });

    test('a 400 from the API is permanent: the server refused the page or '
        'the limit', () async {
      final remote = answering(
        _envelope(400, 'Bad Request', 'limit must not be greater than 50'),
        status: 400,
      );

      await expectLater(
        remote.fetchLanguageTags(),
        throwsA(isA<LanguageRemotePermanentException>()),
      );
    });

    test('a 500 is transient', () async {
      final remote = answering(
        _envelope(500, 'Internal Server Error', 'Oops.'),
        status: 500,
      );

      await expectLater(
        remote.fetchLanguageTags(),
        throwsA(isA<LanguageRemoteTransientException>()),
      );
    });

    test('a 2xx body that breaks the contract is permanent', () async {
      final remote = answering(jsonEncode({'languages': 'nope'}));

      await expectLater(
        remote.fetchLanguageTags(),
        throwsA(isA<LanguageRemotePermanentException>()),
      );
    });

    test('a connection failure is transient', () async {
      final dio = Dio(BaseOptions(validateStatus: (_) => true))
        ..httpClientAdapter = _FailingAdapter();
      final remote = LanguageRemoteDataSourceImpl(dio);

      await expectLater(
        remote.fetchLanguageTags(),
        throwsA(isA<LanguageRemoteTransientException>()),
      );
    });
  });
}

class _FailingAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => throw DioException.connectionError(
    requestOptions: options,
    reason: 'no route to host',
  );

  @override
  void close({bool force = false}) {}
}
