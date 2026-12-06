import 'dart:async';
import 'dart:io' show HttpStatus;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/painting.dart';
import 'package:interfaces/repositories.dart';
import 'package:meta/meta.dart';
import 'package:native_platform/src/images/game_image_fetch.dart';

/// What Flutter's in-memory image cache files a [CachedGameImage] under: the
/// image's address and the user it was loaded for (#449).
///
/// The user is part of the key so that, after one user follows another on a
/// server, the second doesn't draw what the first left in memory: their
/// lookup misses, and goes to the images stored for them. The store and the
/// fetch are not part of it, so two providers for one user and address share
/// one decoded image.
@immutable
final class CachedGameImageKey {
  const CachedGameImageKey(this.url, this.userId);

  /// The image's address.
  final String url;

  /// The signed-in user the image was loaded for.
  final String userId;

  @override
  bool operator ==(Object other) =>
      other is CachedGameImageKey && other.url == url && other.userId == userId;

  @override
  int get hashCode => Object.hash(url, userId);
}

/// A game image drawn from the device when it is stored there, and fetched
/// and stored when it isn't (#449).
///
/// ## Load order
///
/// 1. Read [cache]. A read that throws is reported and counts as a miss.
/// 2. **Stored:** draw the stored bytes. When the stored image is due a
///    check ([StoredGameImage.isDueAt]) and the device is online
///    ([isOnline]), ask the host in the background whether it changed; the
///    draw doesn't wait. Offline, nothing is asked and nothing reported: the
///    image stays due, and a later load online checks it. Stored bytes that
///    don't decode are reported and count as a miss, and the fetch replaces
///    them.
/// 3. **Not stored:** [fetch] it. A fetch that fails, or a body that isn't
///    an image, fails the load, and whoever draws the image shows its
///    placeholder. An image that decodes is stored, unless it is over
///    [GameImageCache.maxStoredBytes]: that one draws and is fetched again
///    next time.
///
/// Bytes decode when their first frame does. The engine makes a codec from
/// a header alone, so an image whose header reads and whose pixels don't
/// would otherwise be stored, and then fail every load from the device
/// without the fetch that would replace it. The frame decoded to check this
/// is the one drawn.
///
/// ## The background check
///
/// Sends the stored validators, and stores what the host answers:
///
/// - **A 304** records the check, with the validators that answer carried.
/// - **A 200 within the cap** replaces the stored image, once its body has
///   decoded at the size this load decodes at. The replacement draws the
///   next time the image loads from the device; whatever is already
///   decoded in memory stays on screen until then.
/// - **A 200 over the cap** is dropped, and the check is recorded with none
///   of that answer's validators. The stored image keeps drawing until its
///   next check comes due, and that check sends its own validators again.
///   Were it left due, every load would download the large image again. Were
///   it given the answer's validators, the next check would get a 304 for
///   bytes the host no longer serves.
/// - **A check that fails** is reported and recorded, with the stored
///   validators: the host answers with an error status, the request fails
///   or times out, or a 200 isn't an image. The stored image keeps drawing,
///   and isn't asked about again until its next check comes due. Left due,
///   every load would ask again a host that has dropped the image, and log
///   it again.
///
/// One check runs at a time for an address in one [cache]. A due image
/// loaded again before its check ends, at another decode size or after it
/// left the in-memory cache, draws without starting a second.
///
/// ## Errors
///
/// A cache that throws never costs the image: its session may have ended
/// while a load was in flight, and the store then refuses every call. A
/// failed read or write, stored bytes that don't decode, and a failed
/// background check each go to [onBackgroundError], and nothing is thrown.
/// So does an [isOnline] that throws, and the image is then checked as if
/// online.
/// The background check runs unawaited, so it catches everything itself, a
/// reporter that throws included; an error that escaped it would reach the
/// user as a crash prompt.
///
/// ## Equality
///
/// Two providers are equal when they load one address for one user from one
/// [cache]; [fetch], [now], [isOnline] and [onBackgroundError] play no
/// part. An `Image` rebuilt with a new provider from the same loader
/// therefore keeps what it has: without this it would resolve again on every
/// rebuild, and each rebuild would fetch a cover that had failed.
@immutable
final class CachedGameImage extends ImageProvider<CachedGameImageKey> {
  /// Creates a provider for the image at [url], stored for [userId].
  const CachedGameImage(
    this.url, {
    required this.userId,
    required this.cache,
    required this.fetch,
    this.now = _utcNow,
    this.isOnline = alwaysOnline,
    this.onBackgroundError,
  });

  /// The image's address, an `http` or `https` URL.
  final String url;

  /// The signed-in user: whose [cache] this is.
  final String userId;

  /// The images stored on this device for [userId].
  final GameImageCache cache;

  /// Asks the host for the image.
  final GameImageFetch fetch;

  /// The clock a stored image's last check is measured against, in UTC.
  final DateTime Function() now;

  /// Whether the device is online now. A stored image that is due a check
  /// is checked only when this says so (#449). [alwaysOnline] by default.
  final bool Function() isOnline;

  /// The default [isOnline]: always online.
  static bool alwaysOnline() => true;

  /// Hears each error that didn't cost the image: a failed read or write,
  /// stored bytes that don't decode, a failed background check. Dropped when
  /// null.
  final void Function(Object error, StackTrace stackTrace)? onBackgroundError;

  @override
  Future<CachedGameImageKey> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<CachedGameImageKey>(CachedGameImageKey(url, userId));

  @override
  ImageStreamCompleter loadImage(
    CachedGameImageKey key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(
    codec: _load(key, decode),
    scale: 1,
    debugLabel: url,
  );

  Future<ui.Codec> _load(
    CachedGameImageKey key,
    ImageDecoderCallback decode,
  ) async {
    try {
      final stored = await _read();
      if (stored != null) {
        final codec = await _decodeStored(stored.bytes, decode);
        if (codec != null) {
          if (stored.isDueAt(now()) && _online()) {
            unawaited(_recheck(stored, decode));
          }
          return codec;
        }
      }
      return await _fetchAndStore(decode);
    } on Object {
      // As `NetworkImage` does: the in-memory image cache would otherwise
      // answer the next request for this key with this failure. In a
      // microtask, so the cache has filed the key by then. Only a provider
      // drawn bare is filed under this key. Under a `ResizeImage`, as
      // `BgeThumbnail` draws it, the cache files the resize key instead,
      // which `ResizeImage` evicts itself on a failure, and this is a no-op.
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
      rethrow;
    }
  }

  /// What [isOnline] says, or true, reported, when it throws.
  bool _online() {
    try {
      return isOnline();
    } on Object catch (error, stackTrace) {
      _report(error, stackTrace);
      return true;
    }
  }

  /// The stored image, or null when there is none or the read threw.
  Future<StoredGameImage?> _read() async {
    try {
      return await cache.read(url);
    } on Object catch (error, stackTrace) {
      _report(error, stackTrace);
      return null;
    }
  }

  /// The codec for stored [bytes], or null when they don't decode.
  Future<ui.Codec?> _decodeStored(
    Uint8List bytes,
    ImageDecoderCallback decode,
  ) async {
    try {
      return await _decodeFirstFrame(bytes, decode);
    } on Object catch (error, stackTrace) {
      _report(error, stackTrace);
      return null;
    }
  }

  Future<ui.Codec> _fetchAndStore(ImageDecoderCallback decode) async {
    final uri = Uri.parse(url);
    final response = await fetch(uri);
    final bytes = response.bytes;
    if (bytes == null) {
      // Asked with no validators, so there is no image a 304 could mean.
      throw GameImageFetchException(uri, HttpStatus.notModified);
    }

    // Decoded before it is stored: a 200 that isn't an image, such as a
    // captive portal's page, would otherwise fail this cover offline for as
    // long as it stayed stored.
    final codec = await _decodeFirstFrame(bytes, decode);
    if (bytes.length <= GameImageCache.maxStoredBytes) {
      try {
        await _store(bytes, response);
      } on Object catch (error, stackTrace) {
        _report(error, stackTrace);
      }
    }
    return codec;
  }

  /// The addresses whose check is running, for each [cache].
  static final Expando<Set<String>> _checking = Expando(
    'game image checks running',
  );

  /// Asks the host whether [stored] changed, and stores its answer, unless
  /// a check of [url] in [cache] is already running. A new body is checked
  /// with [decode].
  ///
  /// Runs unawaited, so it never throws.
  Future<void> _recheck(
    StoredGameImage stored,
    ImageDecoderCallback decode,
  ) async {
    final checking = _checking[cache] ??= <String>{};
    if (!checking.add(url)) return;
    try {
      final GameImageResponse response;
      try {
        response = await fetch(
          Uri.parse(url),
          etag: stored.etag,
          lastModified: stored.lastModified,
        );
        final body = response.bytes;
        if (body != null && body.length <= GameImageCache.maxStoredBytes) {
          (await _decodeFirstFrame(body, decode)).dispose();
        }
      } on Object catch (error, stackTrace) {
        // A failed check, recorded so that the next is a check interval
        // away rather than at the next load. With no validators: the stored
        // ones stay.
        _report(error, stackTrace);
        await cache.recordCheck(url);
        return;
      }
      final bytes = response.bytes;
      if (bytes == null) {
        // The validators this 304 carried: the cache keeps the stored value
        // of each one that is null.
        await cache.recordCheck(
          url,
          etag: response.etag,
          lastModified: response.lastModified,
          maxAge: response.maxAge,
        );
      } else if (bytes.length > GameImageCache.maxStoredBytes) {
        // Too large to store, so the stored image stays. Checked, with none
        // of this answer's validators: they describe the image that wasn't
        // kept.
        await cache.recordCheck(url);
      } else {
        await _store(bytes, response);
      }
    } on Object catch (error, stackTrace) {
      _report(error, stackTrace);
    } finally {
      checking.remove(url);
    }
  }

  /// Stores [bytes], the body of [response], with its validators and
  /// max-age.
  Future<void> _store(Uint8List bytes, GameImageResponse response) =>
      cache.write(
        url,
        bytes,
        etag: response.etag,
        lastModified: response.lastModified,
        maxAge: response.maxAge,
      );

  /// A codec for [bytes] whose first frame has decoded, through [decode].
  /// Throws when it doesn't.
  static Future<ui.Codec> _decodeFirstFrame(
    Uint8List bytes,
    ImageDecoderCallback decode,
  ) async {
    final codec = await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    final ui.FrameInfo first;
    try {
      first = await codec.getNextFrame();
    } on Object {
      codec.dispose();
      rethrow;
    }
    return _FirstFrameDecoded(codec, first);
  }

  void _report(Object error, StackTrace stackTrace) {
    try {
      onBackgroundError?.call(error, stackTrace);
    } on Object {
      // A reporter that throws has nowhere left to report to, and must
      // neither cost the image nor escape the background check.
    }
  }

  @override
  bool operator ==(Object other) =>
      other is CachedGameImage &&
      other.url == url &&
      other.userId == userId &&
      identical(other.cache, cache);

  @override
  int get hashCode => Object.hash(url, userId, identityHashCode(cache));
}

DateTime _utcNow() => DateTime.now().toUtc();

/// [_codec], whose first frame was decoded to check it: that frame is the
/// first [getNextFrame] answers, and the rest come from [_codec].
final class _FirstFrameDecoded implements ui.Codec {
  _FirstFrameDecoded(this._codec, this._first);

  final ui.Codec _codec;

  /// The first frame, until it is handed out.
  ui.FrameInfo? _first;

  @override
  int get frameCount => _codec.frameCount;

  @override
  int get repetitionCount => _codec.repetitionCount;

  @override
  Future<ui.FrameInfo> getNextFrame() {
    final first = _first;
    if (first == null) return _codec.getNextFrame();
    _first = null;
    return Future.value(first);
  }

  @override
  void dispose() {
    // A frame never handed out has no other owner to dispose its image.
    _first?.image.dispose();
    _first = null;
    _codec.dispose();
  }
}
