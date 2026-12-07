import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:interfaces/repositories.dart';
import 'package:native_platform/src/images/game_image_fetch.dart';

/// One `write` a [FakeGameImageCache] took.
typedef GameImageWrite = ({
  String url,
  Uint8List bytes,
  String? etag,
  String? lastModified,
  Duration? maxAge,
});

/// One `recordCheck` a [FakeGameImageCache] took.
typedef GameImageCheck = ({
  String url,
  String? etag,
  String? lastModified,
  Duration? maxAge,
});

/// One user's [GameImageCache] in memory (#449): it logs every call, and
/// each method throws the error it has been given.
///
/// Refuses an image over the cap as the real one does, so a provider that
/// leans on that refusal, where it should check the size itself, shows as a
/// reported error.
final class FakeGameImageCache implements GameImageCache {
  /// [now] stamps what `write` and `recordCheck` store.
  FakeGameImageCache({required this.now});

  final DateTime Function() now;

  /// What `read` answers from, by URL.
  final Map<String, StoredGameImage> stored = {};

  /// The name of each method called, in order, whether or not it threw.
  final List<String> calls = [];

  /// Each `write` that stored something.
  final List<GameImageWrite> writes = [];

  /// Each `recordCheck` that got through.
  final List<GameImageCheck> checks = [];

  /// Thrown by `read`, when set.
  Object? readError;

  /// Thrown by `write`, when set.
  Object? writeError;

  /// Thrown by `recordCheck`, when set.
  Object? recordCheckError;

  @override
  Future<StoredGameImage?> read(String url) async {
    calls.add('read');
    _throwIfSet(readError);
    return stored[url];
  }

  @override
  Future<void> write(
    String url,
    Uint8List bytes, {
    String? etag,
    String? lastModified,
    Duration? maxAge,
  }) async {
    calls.add('write');
    _throwIfSet(writeError);
    if (bytes.length > GameImageCache.maxStoredBytes) {
      throw ArgumentError.value(bytes.length, 'bytes.length', 'over the cap');
    }
    stored[url] = StoredGameImage(
      bytes: bytes,
      checkedAt: now(),
      etag: etag,
      lastModified: lastModified,
      maxAge: maxAge,
    );
    writes.add((
      url: url,
      bytes: bytes,
      etag: etag,
      lastModified: lastModified,
      maxAge: maxAge,
    ));
  }

  @override
  Future<void> recordCheck(
    String url, {
    String? etag,
    String? lastModified,
    Duration? maxAge,
  }) async {
    calls.add('recordCheck');
    _throwIfSet(recordCheckError);
    final image = stored[url];
    if (image != null) {
      stored[url] = StoredGameImage(
        bytes: image.bytes,
        checkedAt: now(),
        etag: etag ?? image.etag,
        lastModified: lastModified ?? image.lastModified,
        maxAge: maxAge ?? image.maxAge,
      );
    }
    checks.add((
      url: url,
      etag: etag,
      lastModified: lastModified,
      maxAge: maxAge,
    ));
  }
}

/// One call a [ScriptedGameImageFetch] took.
typedef GameImageFetchCall = ({Uri url, String? etag, String? lastModified});

/// A `GameImageFetch` that answers from a script, in order, and logs each
/// call (#449). Pass its `call` tear-off as the fetch.
///
/// A call past the end of the script throws a [StateError], so a fetch a
/// test didn't expect fails the load it was made for.
final class ScriptedGameImageFetch {
  final Queue<Future<GameImageResponse> Function()> _answers = Queue();
  late Completer<void> _held;

  /// Each call, in order, with the validators it carried.
  final List<GameImageFetchCall> calls = [];

  /// Answers the next unanswered call with [response]. A [held] answer
  /// waits for [release], as a host that is slow to answer.
  void answer(GameImageResponse response, {bool held = false}) {
    _answers.add(() async {
      if (held) {
        // Made here, in the zone of the call that waits on it. One made in a
        // widget test's body would belong to its fake clock, and completing
        // it from real time would wake nothing.
        final gate = _held = Completer<void>();
        await gate.future;
      }
      return response;
    });
  }

  /// Lets the held answer go.
  void release() => _held.complete();

  /// Fails the next unanswered call with [error].
  void fail(Object error) {
    _answers.add(
      () async => Error.throwWithStackTrace(error, StackTrace.current),
    );
  }

  Future<GameImageResponse> call(
    Uri url, {
    String? etag,
    String? lastModified,
  }) {
    calls.add((url: url, etag: etag, lastModified: lastModified));
    if (_answers.isEmpty) {
      throw StateError('No answer scripted for fetch #${calls.length}');
    }
    return _answers.removeFirst()();
  }
}

/// Throws [error] as it is, when there is one.
void _throwIfSet(Object? error) {
  if (error != null) Error.throwWithStackTrace(error, StackTrace.current);
}
