import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:native_platform/src/images/game_image_fetch.dart';

/// Gives the fetch [client] in place of `dart:io`'s own.
final class _ClientOverrides extends HttpOverrides {
  _ClientOverrides(this.client);

  final HttpClient client;

  @override
  HttpClient createHttpClient(SecurityContext? context) => client;
}

/// A client whose connection to any host takes [connectsAfter].
class _SlowToConnect extends Fake implements HttpClient {
  _SlowToConnect(this.request, {required this.connectsAfter});

  final _Request request;
  final Duration connectsAfter;

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> getUrl(Uri url) =>
      Future.delayed(connectsAfter, () => request);
}

/// A request that records what became of it.
class _Request extends Fake implements HttpClientRequest {
  final Completer<void> aborted = Completer<void>();
  bool prepared = false;
  bool sent = false;

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {
    if (!aborted.isCompleted) aborted.complete();
  }

  @override
  HttpHeaders get headers {
    prepared = true;
    throw StateError('a request nobody waits for was given headers');
  }

  @override
  Future<HttpClientResponse> close() {
    sent = true;
    return Completer<HttpClientResponse>().future;
  }
}

/// The one case the loopback tests in `game_image_fetch_test.dart` can't
/// stage: a connection that opens after the fetch has run out of time
/// (#449).
///
/// A file of its own because the fetch makes its client once, at the first
/// call, and keeps it: a fake client has to be the first this isolate sees.
void main() {
  test('a connection made after the deadline is dropped, unsent', () async {
    final request = _Request();
    final client = _SlowToConnect(
      request,
      connectsAfter: const Duration(milliseconds: 300),
    );

    await HttpOverrides.runWithHttpOverrides(() async {
      await expectLater(
        fetchGameImage(
          Uri.parse('http://images.example/covers/a.png'),
          etag: '"v1"',
          timeout: const Duration(milliseconds: 50),
        ),
        throwsA(isA<TimeoutException>()),
      );
      // The deadline passed with nothing open to close. The connection
      // arrives later, and is closed then.
      expect(request.aborted.isCompleted, isFalse);
      await request.aborted.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => fail('the late connection was kept'),
      );
    }, _ClientOverrides(client));

    expect(request.prepared, isFalse);
    expect(request.sent, isFalse);
  });
}
