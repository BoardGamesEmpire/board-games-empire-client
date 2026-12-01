// The retrying, checksummed download behind fetch_web_assets and
// fetch_sqlite_libraries.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import '../src/release_download.dart';

void main() {
  const body = 'the real library';
  final digest = sha256.convert(utf8.encode(body)).toString();

  late Directory tmp;
  late File target;
  late HttpServer server;
  late int requests;

  /// An answer that never comes.
  const silent = 0;

  /// What the server sends, in order. The last answer repeats.
  late List<(int, String)> answers;

  Future<void> download() => downloadRelease(
    Uri.parse('http://localhost:${server.port}/asset'),
    target,
    sha256Hex: digest,
    attempts: 3,
    firstDelay: Duration.zero,
    timeout: const Duration(seconds: 1),
    log: (_) {},
  );

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('release_download_');
    target = File('${tmp.path}/asset');
    requests = 0;
    answers = [(200, body)];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0)
      ..listen((request) async {
        final (status, text) = answers[requests.clamp(0, answers.length - 1)];
        requests++;
        if (status == silent) return;
        request.response
          ..statusCode = status
          ..write(text);
        await request.response.close();
      });
  });
  tearDown(() async {
    await server.close(force: true);
    tmp.deleteSync(recursive: true);
  });

  /// Only the target may be left: a staging file would ship or be cached.
  List<String> left() =>
      tmp.listSync().map((e) => e.uri.pathSegments.last).toList();

  test('writes a file that matches its checksum', () async {
    await download();

    expect(target.readAsStringSync(), body);
    expect(requests, 1);
    expect(left(), ['asset']);
  });

  test('tries again after an error page', () async {
    answers = [(503, 'busy'), (429, 'slow down'), (200, body)];

    await download();

    expect(target.readAsStringSync(), body);
    expect(requests, 3);
    expect(left(), ['asset']);
  });

  test('tries again after a 200 with the wrong bytes', () async {
    answers = [(200, '<html>unicorn</html>'), (200, body)];

    await download();

    expect(target.readAsStringSync(), body);
    expect(requests, 2);
  });

  test('gives up after the last attempt and leaves no file', () async {
    answers = [(503, 'busy')];

    await expectLater(
      download(),
      throwsA(
        isA<ReleaseDownloadException>().having(
          (e) => e.message,
          'message',
          allOf(contains('HTTP 503'), contains('3 attempts')),
        ),
      ),
    );
    expect(requests, 3);
    expect(left(), isEmpty);
  });

  test('names both digests when every answer has the wrong bytes', () async {
    answers = [(200, 'not it')];

    await expectLater(
      download(),
      throwsA(
        isA<ReleaseDownloadException>().having(
          (e) => e.message,
          'message',
          allOf(
            contains(digest),
            contains(sha256.convert(utf8.encode('not it')).toString()),
          ),
        ),
      ),
    );
    expect(left(), isEmpty);
  });

  test('does not repeat a 404: the release has no such file', () async {
    answers = [(404, 'Not Found')];

    await expectLater(download(), throwsA(isA<ReleaseDownloadException>()));
    expect(requests, 1);
  });

  test('tries again when the server never answers', () async {
    answers = [(silent, ''), (200, body)];

    await download();

    expect(target.readAsStringSync(), body);
    expect(requests, 2);
    expect(left(), ['asset']);
  });

  test('tries again when the connection is refused', () async {
    final port = server.port;
    await server.close(force: true);

    await expectLater(
      downloadRelease(
        Uri.parse('http://localhost:$port/asset'),
        target,
        sha256Hex: digest,
        attempts: 2,
        firstDelay: Duration.zero,
        log: (_) {},
      ),
      throwsA(
        isA<ReleaseDownloadException>().having(
          (e) => e.message,
          'message',
          contains('2 attempts'),
        ),
      ),
    );
  });
}
