import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:native_platform/src/images/game_image_fetch.dart';

/// Lets real HTTP through. Once anything starts the test binding, it answers
/// every request with a 400; this puts `dart:io`'s own client back for the
/// zone a fetch runs in.
///
/// The fetch makes its client once, at the first call, and keeps it. So
/// every fetch in this file runs over these overrides, and a test that needs
/// a fake client has a file of its own
/// (`game_image_fetch_late_connection_test.dart`).
final class _PassThroughOverrides extends HttpOverrides {}

Future<T> _overRealHttp<T>(Future<T> Function() body) =>
    HttpOverrides.runWithHttpOverrides(body, _PassThroughOverrides());

const _lastModified = 'Wed, 21 Oct 2015 07:28:00 GMT';

/// Contract pinned (#449):
///
/// - A GET; `If-None-Match` and `If-Modified-Since` go out only when given.
/// - 200 is the body with the host's validators and max-age, 304 is "not
///   modified" with whichever of them it sent again, anything else throws
///   [GameImageFetchException].
/// - The whole fetch has one time limit, and a fetch that runs out of it
///   closes its connection.
/// - `maxAgeOf` reads `max-age` and nothing else.
void main() {
  group('fetchGameImage', () {
    late HttpServer server;

    /// What the next request is answered with.
    late void Function(HttpRequest request) respond;

    /// The headers of each request, in order.
    late List<HttpHeaders> seen;

    setUp(() async {
      seen = [];
      respond = (request) => request.response.statusCode = HttpStatus.ok;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0)
        ..listen((request) async {
          seen.add(request.headers);
          respond(request);
          await request.response.close();
        });
    });

    tearDown(() => server.close(force: true));

    Uri url() => Uri.parse('http://127.0.0.1:${server.port}/covers/a.png');

    test('a 200 returns the body and validators', () async {
      final body = Uint8List.fromList(List.generate(2000, (i) => i % 251));
      respond = (request) => request.response
        ..headers.set(HttpHeaders.etagHeader, '"v1"')
        ..headers.set(HttpHeaders.lastModifiedHeader, _lastModified)
        ..headers.set(HttpHeaders.cacheControlHeader, 'public, max-age=600')
        ..add(body);

      final response = await _overRealHttp(() => fetchGameImage(url()));

      expect(response.notModified, isFalse);
      expect(response.bytes, body);
      expect(response.etag, '"v1"');
      expect(response.lastModified, _lastModified);
      expect(response.maxAge, const Duration(seconds: 600));

      // Asked with no validators, it sends none.
      expect(seen.single.value(HttpHeaders.ifNoneMatchHeader), isNull);
      expect(seen.single.value(HttpHeaders.ifModifiedSinceHeader), isNull);
    });

    test('a 200 with no validators has none', () async {
      respond = (request) => request.response.add([1, 2, 3]);

      final response = await _overRealHttp(() => fetchGameImage(url()));

      expect(response.bytes, [1, 2, 3]);
      expect(response.etag, isNull);
      expect(response.lastModified, isNull);
      expect(response.maxAge, isNull);
    });

    test('sends the validators it is given', () async {
      await _overRealHttp(
        () => fetchGameImage(url(), etag: '"v1"', lastModified: _lastModified),
      );

      expect(seen.single.value(HttpHeaders.ifNoneMatchHeader), '"v1"');
      expect(
        seen.single.value(HttpHeaders.ifModifiedSinceHeader),
        _lastModified,
      );
    });

    test("a validator dart:io won't send is left out, and the rest still "
        'go', () async {
      // An ETag may hold bytes past ASCII. `dart:io` reads one from an
      // answer and refuses to put it in a request.
      final etag = '"caf${String.fromCharCode(0xe9)}"';
      respond = (request) => request.response.add([1, 2, 3]);

      final response = await _overRealHttp(
        () => fetchGameImage(url(), etag: etag, lastModified: _lastModified),
      );

      expect(response.bytes, [1, 2, 3]);
      expect(seen.single.value(HttpHeaders.ifNoneMatchHeader), isNull);
      expect(
        seen.single.value(HttpHeaders.ifModifiedSinceHeader),
        _lastModified,
      );
    });

    test('a 304 is not modified', () async {
      respond = (request) => request.response
        ..statusCode = HttpStatus.notModified
        ..headers.set(HttpHeaders.etagHeader, '"v2"')
        ..headers.set(HttpHeaders.cacheControlHeader, 'max-age=60');

      final response = await _overRealHttp(
        () => fetchGameImage(url(), etag: '"v1"'),
      );

      expect(response.notModified, isTrue);
      expect(response.bytes, isNull);
      // What this answer carried, and nothing it didn't.
      expect(response.etag, '"v2"');
      expect(response.lastModified, isNull);
      expect(response.maxAge, const Duration(seconds: 60));
    });

    test('a 404 throws GameImageFetchException', () async {
      respond = (request) => request.response
        ..statusCode = HttpStatus.notFound
        ..write('no such cover');

      await expectLater(
        _overRealHttp(() => fetchGameImage(url())),
        throwsA(
          isA<GameImageFetchException>()
              .having((e) => e.statusCode, 'statusCode', HttpStatus.notFound)
              .having((e) => e.url, 'url', url()),
        ),
      );
    });

    test('a validator the host sent twice is dropped', () async {
      // Two header lines: by default `dart:io` folds them into one.
      respond = (request) => request.response
        ..headers.noFolding(HttpHeaders.etagHeader)
        ..headers.add(HttpHeaders.etagHeader, '"v1"')
        ..headers.add(HttpHeaders.etagHeader, '"v2"')
        ..headers.set(HttpHeaders.lastModifiedHeader, _lastModified)
        ..add([1]);

      final response = await _overRealHttp(() => fetchGameImage(url()));

      expect(response.etag, isNull);
      expect(response.lastModified, _lastModified);
    });

    test('reads max-age from a Cache-Control sent in two lines', () async {
      respond = (request) => request.response
        ..headers.noFolding(HttpHeaders.cacheControlHeader)
        ..headers.add(HttpHeaders.cacheControlHeader, 'public')
        ..headers.add(HttpHeaders.cacheControlHeader, 'max-age=120')
        ..add([1]);

      final response = await _overRealHttp(() => fetchGameImage(url()));

      expect(response.maxAge, const Duration(seconds: 120));
    });
  });

  group('fetchGameImage, out of time', () {
    late ServerSocket host;

    /// Completes when the host sees the fetch's connection close.
    late Completer<void> closed;

    /// What the host sends back once a request arrives.
    late String reply;

    setUp(() async {
      closed = Completer<void>();
      reply = '';
      host = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0)
        ..listen((socket) {
          void close([Object? _]) {
            if (!closed.isCompleted) closed.complete();
            socket.destroy();
          }

          var answered = false;
          socket.listen(
            (_) {
              if (answered || reply.isEmpty) return;
              answered = true;
              socket.add(ascii.encode(reply));
            },
            onError: close,
            onDone: close,
          );
        });
    });

    tearDown(() => host.close());

    Uri url() => Uri.parse('http://127.0.0.1:${host.port}/covers/a.png');

    Future<void> expectTimesOutAndCloses() async {
      await expectLater(
        _overRealHttp(
          () => fetchGameImage(
            url(),
            timeout: const Duration(milliseconds: 200),
          ),
        ),
        throwsA(isA<TimeoutException>()),
      );
      await closed.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => fail('the fetch left its connection open'),
      );
    }

    test('gives up on a host that never answers, and closes the '
        'connection', () async {
      await expectTimesOutAndCloses();
    });

    test('gives up on a body that stalls, and closes the connection', () async {
      reply = 'HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nabc';

      await expectTimesOutAndCloses();
    });

    test('waits 20 seconds unless told otherwise', () {
      expect(gameImageFetchTimeout, const Duration(seconds: 20));
    });
  });

  group('GameImageFetchException', () {
    test("its text names the host and the status, not the image's "
        'address', () {
      final text = GameImageFetchException(
        Uri.parse('https://images.example/covers/a-private-game.png?size=1'),
        HttpStatus.notFound,
      ).toString();

      expect(text, contains('404'));
      expect(text, contains('images.example'));
      expect(text, isNot(contains('a-private-game')));
      expect(text, isNot(contains('size=1')));
    });
  });

  group('maxAgeOf', () {
    test('reads max-age', () {
      expect(maxAgeOf('max-age=600'), const Duration(seconds: 600));
    });

    test('reads max-age among other directives, whatever they are', () {
      expect(
        maxAgeOf('public, max-age=60, no-cache'),
        const Duration(seconds: 60),
      );
    });

    test('is null with no header, and with no max-age', () {
      expect(maxAgeOf(null), isNull);
      expect(maxAgeOf('no-store'), isNull);
      expect(maxAgeOf(''), isNull);
    });

    test('reads the directive in any case, and quoted', () {
      expect(maxAgeOf('Max-Age=30'), const Duration(seconds: 30));
      expect(maxAgeOf('max-age="30"'), const Duration(seconds: 30));
    });

    test("doesn't read s-maxage, or a max-age that isn't a count", () {
      expect(maxAgeOf('s-maxage=600'), isNull);
      expect(maxAgeOf('max-age=soon'), isNull);
      expect(maxAgeOf('max-age=-5'), isNull);
      expect(maxAgeOf('max-age='), isNull);
    });

    test('takes the first max-age of two', () {
      expect(maxAgeOf('max-age=10, max-age=20'), const Duration(seconds: 10));
    });

    test('holds a count too large to keep at 2^31 seconds', () {
      const most = Duration(seconds: 1 << 31);
      expect(maxAgeOf('max-age=99999999999'), most);
      expect(maxAgeOf('max-age=99999999999999999999999999'), most);
      expect(maxAgeOf('max-age=${1 << 31}'), most);
    });
  });
}
