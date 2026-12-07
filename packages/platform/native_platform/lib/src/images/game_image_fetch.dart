import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:meta/meta.dart';

/// What a host answered when asked for a game image (#449).
@immutable
final class GameImageResponse {
  /// A 200: the image, with the validators and max-age the host sent.
  const GameImageResponse.fresh(
    Uint8List this.bytes, {
    this.etag,
    this.lastModified,
    this.maxAge,
  });

  /// A 304: the image the caller holds is still the host's. The validators
  /// and max-age are the ones this answer carried, null for any it left out.
  const GameImageResponse.notModified({
    this.etag,
    this.lastModified,
    this.maxAge,
  }) : bytes = null;

  /// The image as the host sent it, or null when it is [notModified].
  final Uint8List? bytes;

  /// The host's `ETag`.
  final String? etag;

  /// The host's `Last-Modified`, as sent.
  final String? lastModified;

  /// The host's `Cache-Control: max-age`.
  final Duration? maxAge;

  /// Whether the host said the image is unchanged, and sent none.
  bool get notModified => bytes == null;
}

/// Asks a host for the game image at `url`.
///
/// Given the `etag` or `lastModified` of an image the caller holds, the host
/// may answer that it is unchanged. Throws when the host can't be reached or
/// answers anything but the image or "not modified".
typedef GameImageFetch = Future<GameImageResponse> Function(
  Uri url, {
  String? etag,
  String? lastModified,
});

/// A host answered a game image request with a status that is neither the
/// image nor "not modified".
final class GameImageFetchException implements Exception {
  const GameImageFetchException(this.url, this.statusCode);

  /// The image that was asked for.
  final Uri url;

  /// The HTTP status the host answered with.
  final int statusCode;

  // The host and not the address: a cover's address says which game is in a
  // collection, and this text can end up in a log.
  @override
  String toString() =>
      'GameImageFetchException: HTTP $statusCode from ${url.host}';
}

/// How long [fetchGameImage] gives a host, from opening the connection to
/// the last byte of the image.
const Duration gameImageFetchTimeout = Duration(seconds: 20);

// One client for every fetch, as `NetworkImage` keeps one: a screen of covers
// from one host shares its connections. Made at the first fetch, under
// whatever `HttpOverrides` that call runs in.
final HttpClient _client = HttpClient()
  ..connectionTimeout = gameImageFetchTimeout;

/// The [GameImageFetch] the app uses: a GET of [url] (#449).
///
/// [etag] goes out as `If-None-Match` and [lastModified] as
/// `If-Modified-Since`. A 200 is [GameImageResponse.fresh], a 304 is
/// [GameImageResponse.notModified], and any other status throws a
/// [GameImageFetchException].
///
/// The whole fetch has [timeout]. Past it, this throws a [TimeoutException]
/// and closes its connection: a deadline that only stopped waiting would
/// leave the connection open for as long as the host kept it.
///
/// `no-store` and `no-cache` are ignored on purpose. The server sent this
/// address as a game's image, and the store the answer goes into exists to
/// draw that image offline. Of `Cache-Control`, only `max-age` is read
/// ([maxAgeOf]).
Future<GameImageResponse> fetchGameImage(
  Uri url, {
  String? etag,
  String? lastModified,
  Duration timeout = gameImageFetchTimeout,
}) {
  // What the deadline closes, as far as the fetch has got.
  HttpClientRequest? request;
  StreamSubscription<List<int>>? body;
  var timedOut = false;

  TimeoutException outOfTime() =>
      TimeoutException('No game image from ${url.host}', timeout);

  Future<GameImageResponse> get() async {
    final sent = request = await _client.getUrl(url);
    if (timedOut) {
      // Connected after the deadline. Nobody is waiting for the image.
      sent.abort();
      throw outOfTime();
    }
    _setIfSendable(sent.headers, HttpHeaders.ifNoneMatchHeader, etag);
    _setIfSendable(
      sent.headers,
      HttpHeaders.ifModifiedSinceHeader,
      lastModified,
    );
    final response = await sent.close();

    // Read whatever the status, so the connection goes back to the client
    // for the next fetch. By hand, so the deadline has a subscription to
    // cancel.
    final received = Completer<Uint8List>();
    final bytes = BytesBuilder(copy: false);
    body = response.listen(
      bytes.add,
      onError: received.completeError,
      onDone: () => received.complete(bytes.takeBytes()),
      cancelOnError: true,
    );
    final image = await received.future;

    final headers = response.headers;
    final etagSent = _sentOnce(headers, HttpHeaders.etagHeader);
    final lastModifiedSent = _sentOnce(headers, HttpHeaders.lastModifiedHeader);
    final maxAge = maxAgeOf(headers[HttpHeaders.cacheControlHeader]?.join(','));
    return switch (response.statusCode) {
      HttpStatus.ok => GameImageResponse.fresh(
        image,
        etag: etagSent,
        lastModified: lastModifiedSent,
        maxAge: maxAge,
      ),
      HttpStatus.notModified => GameImageResponse.notModified(
        etag: etagSent,
        lastModified: lastModifiedSent,
        maxAge: maxAge,
      ),
      final status => throw GameImageFetchException(url, status),
    };
  }

  return get().timeout(
    timeout,
    onTimeout: () {
      timedOut = true;
      // Before the answer's headers this ends the request; after them it
      // does nothing, and cancelling the body closes the connection.
      request?.abort();
      body?.cancel().ignore();
      throw outOfTime();
    },
  );
}

/// Sets the request header [name] to [value], unless there is none or
/// `dart:io` won't send it.
///
/// It sends visible ASCII only, and reads more: an `ETag` may hold other
/// bytes (RFC 9110 §8.8.3), and one that does comes out of an answer intact.
/// The request then goes without that validator, and the host answers with
/// the whole image.
void _setIfSendable(HttpHeaders headers, String name, String? value) {
  if (value == null) return;
  try {
    headers.set(name, value);
  } on FormatException {
    // Left out.
  }
}

/// The value of a header the host sent exactly once.
///
/// A validator sent twice names no one version, so it is dropped: the image
/// is then asked for in full at its next check.
String? _sentOnce(HttpHeaders headers, String name) {
  final values = headers[name];
  return values != null && values.length == 1 ? values.single : null;
}

/// The greatest `max-age` kept. RFC 9111 §1.2.2 has a cache treat a count it
/// can't hold as 2^31 seconds, some 68 years.
const int _maxDeltaSeconds = 1 << 31;

final RegExp _maxAgeDirective = RegExp(
  r'^max-age="?(\d+)"?$',
  caseSensitive: false,
);

/// The `max-age` of a `Cache-Control` header, or null when it has none.
///
/// Reads that one directive, the first when it is repeated, and no other.
Duration? maxAgeOf(String? cacheControl) {
  if (cacheControl == null) return null;
  for (final directive in cacheControl.split(',')) {
    final match = _maxAgeDirective.firstMatch(directive.trim());
    if (match == null) continue;
    // Null when the digits overflow an int.
    final seconds = int.tryParse(match.group(1)!);
    return Duration(
      seconds: seconds == null || seconds > _maxDeltaSeconds
          ? _maxDeltaSeconds
          : seconds,
    );
  }
  return null;
}
