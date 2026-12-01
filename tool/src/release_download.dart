import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// Downloads [url] to [target], trying up to [attempts] times, and throws
/// [ReleaseDownloadException] when no attempt gets a file whose SHA-256 is
/// [sha256Hex].
///
/// GitHub answers a release download with an error page now and then, and
/// one such answer used to fail a whole CI run. A refused connection, a
/// timeout, an error status and the wrong bytes are all tried again, after
/// [firstDelay] and then twice as long each time. A 404 is not: the release
/// has no such file, and asking again won't add it. [timeout] is how long
/// the server may say nothing, not how long a transfer may take.
///
/// The bytes go to a staging file first, so an interrupted transfer cannot
/// leave a truncated file that looks present, and a file that doesn't match
/// never reaches [target] at all. The staging file sits beside the target,
/// so the rename is a same-filesystem move, and it is removed on every
/// failure path. It has to be: `flutter build web` copies whatever sits in
/// `apps/browser/web/` into the build output.
Future<void> downloadRelease(
  Uri url,
  File target, {
  required String sha256Hex,
  int attempts = 5,
  Duration firstDelay = const Duration(seconds: 2),
  Duration timeout = const Duration(seconds: 30),
  void Function(String message) log = _warn,
}) async {
  var delay = firstDelay;
  for (var attempt = 1; ; attempt++) {
    try {
      await _attempt(url, target, sha256Hex, timeout);
      return;
    } on _Failure catch (e) {
      if (!e.retry) {
        throw ReleaseDownloadException('Could not download $url: ${e.reason}');
      }
      if (attempt == attempts) {
        throw ReleaseDownloadException(
          'Could not download $url in $attempts attempts. The last one: '
          '${e.reason}',
        );
      }
      log('Attempt $attempt of $attempts: ${e.reason} Trying again.');
    }
    await Future<void>.delayed(delay);
    delay *= 2;
  }
}

/// The SHA-256 of [file], as lowercase hex.
///
/// It hashes the bytes on disk, the ones that ship, for a file just
/// downloaded and for one already in place alike. The files are a few
/// megabytes at most, so reading one whole is cheap.
String sha256Of(File file) => sha256.convert(file.readAsBytesSync()).toString();

void _warn(String message) => stderr.writeln(message);

Future<void> _attempt(
  Uri url,
  File target,
  String sha256Hex,
  Duration timeout,
) async {
  final partial = File('${target.path}.part');

  // A run killed mid-transfer leaves one behind, so clear it on the way in
  // as well as on the way out.
  _discard(partial);

  final client = HttpClient()
    ..connectionTimeout = timeout
    ..findProxy = HttpClient.findProxyFromEnvironment;
  try {
    final request = await client.getUrl(url);
    final response = await request.close().timeout(timeout);
    if (response.statusCode != HttpStatus.ok) {
      throw _Failure(
        'HTTP ${response.statusCode}.',
        retry: response.statusCode != HttpStatus.notFound,
      );
    }
    await response.timeout(timeout).pipe(partial.openWrite());
    final actual = sha256Of(partial);
    if (actual != sha256Hex) {
      throw _Failure(
        'The file does not match its checksum (expected sha256 $sha256Hex, '
        'received $actual). Either the download was corrupted or the release '
        'asset changed. Find out which before changing a checksum.',
      );
    }
    partial.renameSync(target.path);
  } on TimeoutException {
    throw _Failure('No answer for ${timeout.inSeconds} seconds.');
  } on SocketException catch (e) {
    throw _Failure('Could not connect: ${e.message}.');
  } on HttpException catch (e) {
    throw _Failure('The transfer failed: ${e.message}.');
  } on HandshakeException catch (e) {
    throw _Failure('The TLS handshake failed: ${e.message}.');
  } finally {
    client.close(force: true);
    _discard(partial);
  }
}

/// Deletes [file] if it is there, ignoring a failure to do so.
///
/// A staging file left behind is litter, not corruption, so failing the
/// fetch over an undeletable one would be the worse outcome.
void _discard(File file) {
  try {
    if (file.existsSync()) {
      file.deleteSync();
    }
  } on FileSystemException {
    // Intentionally ignored; see above.
  }
}

/// [downloadRelease] got no usable file.
final class ReleaseDownloadException implements Exception {
  /// Carries [message] for the person who ran the script.
  ReleaseDownloadException(this.message);

  /// What to tell the person who ran the script.
  final String message;

  @override
  String toString() => message;
}

final class _Failure implements Exception {
  _Failure(this.reason, {this.retry = true});

  final String reason;
  final bool retry;
}
