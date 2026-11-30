import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio_network/src/network/network_log_interceptor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:observability/observability.dart';

/// Minimal adapter: returns a response with a scripted status/body, or
/// throws a scripted [DioException] to exercise the transport-failure path.
class _StubAdapter implements HttpClientAdapter {
  int status = 200;
  DioException? error;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final err = error;
    if (err != null) throw err;
    return ResponseBody.fromString(
      '{}',
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }
}

void main() {
  late List<LogRecord> records;
  late StreamSubscription<LogRecord> sub;
  late Level previous;

  setUp(() {
    records = [];
    previous = Logger.root.level;
    Logger.root.level = Level.ALL;
    sub = Logger.root.onRecord.listen(records.add);
  });
  tearDown(() async {
    await sub.cancel();
    Logger.root.level = previous;
  });

  // Mirror DefaultDioFactory: validateStatus:(_)=>true means 4xx/5xx come
  // back as a Response (through onResponse), never as a throw.
  Dio buildDio(_StubAdapter adapter, {bool traceRequests = true}) =>
      Dio(BaseOptions(baseUrl: 'https://api.test', validateStatus: (_) => true))
        ..httpClientAdapter = adapter
        ..interceptors.add(NetworkLogInterceptor(traceRequests: traceRequests));

  Iterable<Map<String, dynamic>> contextsOf(Iterable<LogRecord> rs) =>
      rs.map(LogRecordFormatter.contextOf).whereType<Map<String, dynamic>>();

  test('logs request + response at debug with a redacted URI', () async {
    final dio = buildDio(_StubAdapter());

    await dio.get<dynamic>('/session', queryParameters: {'token': 'secret'});

    final debug = records.where((r) => r.level == Level.FINE).toList();
    expect(debug, isNotEmpty);
    final uris = contextsOf(debug)
        .map((c) => c['uri'])
        .whereType<String>()
        .toList();
    expect(uris, contains('https://api.test/session'));
    // The query secret is never present in any logged context.
    expect(contextsOf(records).toString(), isNot(contains('secret')));
  });

  test(
    'logs a 5xx response at warn, even when tracing is off (ungated)',
    () async {
      final adapter = _StubAdapter()..status = 503;
      final dio = buildDio(adapter, traceRequests: false);

      await dio.get<dynamic>('/session');

      final warns = records.where((r) => r.level == Level.WARNING).toList();
      expect(warns, hasLength(1));
      expect(LogRecordFormatter.contextOf(warns.single)?['status'], 503);
      // A 5xx is not a transport failure, so nothing logs at error.
      expect(records.where((r) => r.level == Level.SEVERE), isEmpty);
    },
  );

  test('a 4xx response is not warned at the transport layer', () async {
    final adapter = _StubAdapter()..status = 401;
    final dio = buildDio(adapter);

    await dio.get<dynamic>('/session');

    expect(records.where((r) => r.level == Level.WARNING), isEmpty);
  });

  test('logs a transport failure at error with the dio error type', () async {
    final adapter = _StubAdapter();
    final dio = buildDio(adapter);
    adapter.error = DioException.connectionError(
      requestOptions: RequestOptions(path: '/session'),
      reason: 'no route to host',
    );

    await expectLater(
      dio.get<dynamic>('/session'),
      throwsA(isA<DioException>()),
    );

    final errors = records.where((r) => r.level == Level.SEVERE).toList();
    expect(errors, hasLength(1));
    expect(
      LogRecordFormatter.contextOf(errors.single)?['dio_error_type'],
      'connectionError',
    );
  });

  group('a transport error that names the request URI is logged without '
      'its query', () {
    const query = 'removedOn=2019-03&reason=Sold&token=SECRET-q';
    final uri = Uri.parse('https://api.test/api/game-collections/gc_1?$query');

    Future<LogRecord> failWith(Object error) async {
      final adapter = _StubAdapter();
      final dio = buildDio(adapter);
      adapter.error = DioException(
        requestOptions: RequestOptions(path: '/session'),
        type: DioExceptionType.connectionError,
        error: error,
      );

      await expectLater(
        dio.get<dynamic>('/session'),
        throwsA(isA<DioException>()),
      );
      return records.singleWhere((r) => r.level == Level.SEVERE);
    }

    void expectNoQuery(LogRecord record) {
      final text = '${record.error} ${record.message}';
      expect(text, isNot(contains('removedOn')));
      expect(text, isNot(contains('SECRET-q')));
      expect(text, isNot(contains('?')));
    }

    test('dart:io HttpException, which prints its uri', () async {
      final record = await failWith(
        HttpException('Connection closed before full header', uri: uri),
      );

      expectNoQuery(record);
      expect(
        '${record.error}',
        allOf(
          contains('HttpException'),
          contains('Connection closed before full header'),
          contains('https://api.test/api/game-collections/gc_1'),
        ),
      );
    });

    test('any other error that embeds a URI in its text', () async {
      final record = await failWith(FormatException('bad $uri#frag'));

      expectNoQuery(record);
      expect('${record.error}', isNot(contains('#frag')));
    });

    test(
      'a FormatException contributes its message, never its source',
      () async {
        final record = await failWith(
          const FormatException(
            'Unexpected end of input',
            '{"note":"SECRET-body","pricePaid":{"amount":123',
            20,
          ),
        );

        final text = '${record.error}';
        expect(text, contains('FormatException'));
        expect(text, contains('Unexpected end of input'));
        expect(text, isNot(contains('SECRET-body')));
        expect(text, isNot(contains('pricePaid')));
        expect(text, isNot(contains('amount')));
      },
    );

    test('a URI in parentheses or brackets is cut at the query and keeps '
        'its surroundings', () async {
      final record = await failWith(
        Exception(
          'failed (see https://api.test/a?q=SECRET-q) and '
          '[https://api.test/b?q=SECRET-q] and https://[::1]:8080/c?q=SECRET-q.',
        ),
      );

      final text = '${record.error}';
      expect(text, isNot(contains('SECRET-q')));
      expect(
        text,
        allOf(
          contains('(see https://api.test/a)'),
          contains('[https://api.test/b]'),
          contains('https://[::1]:8080/c.'),
        ),
      );
    });

    for (final (where, text) in [
      ('a comma in the query', 'https://api.test/a?x=1,token=SECRET-q'),
      ('a semicolon in the query', 'https://api.test/a?x=1;token=SECRET-q'),
      ('a parenthesis in the query', 'https://api.test/a?x=(1)&token=SECRET-q'),
      ('a comma in the fragment', 'https://api.test/a#x,SECRET-q'),
      ('a comma in the path', 'https://api.test/a,b?token=SECRET-q'),
      ('a comma in the password', 'https://me:pw,SECRET-q@api.test/a'),
      (
        'a second URI right after a comma',
        'https://api.test/a,https://me:SECRET-q@api.test/b',
      ),
      (
        'a second URI right after a bracket',
        '(https://api.test/a)(https://me:SECRET-q@api.test/b)',
      ),
    ]) {
      test('$where hides nothing of the URI from the redaction', () async {
        final record = await failWith(Exception('failed on $text'));

        expect('${record.error}', isNot(contains('SECRET-q')));
        expect('${record.error}', contains('failed on'));
      });
    }

    test('punctuation after a URI, and text after a space, are kept', () async {
      final record = await failWith(
        Exception(
          'tried https://api.test/a?q=SECRET-q, https://api.test/b_(c); '
          '(https://api.test/d), then stopped',
        ),
      );

      expect(
        '${record.error}',
        contains(
          'tried https://api.test/a, https://api.test/b_(c); '
          '(https://api.test/d), then stopped',
        ),
      );
    });

    test('an error with no URI keeps its type and message', () async {
      final record = await failWith(
        const SocketException('Connection refused'),
      );

      expect(
        '${record.error}',
        allOf(contains('SocketException'), contains('Connection refused')),
      );
    });
  });

  test(
    'suppresses request/response debug when traceRequests is false',
    () async {
      final dio = buildDio(_StubAdapter(), traceRequests: false);

      await dio.get<dynamic>('/session');

      expect(records.where((r) => r.level == Level.FINE), isEmpty);
    },
  );
}
