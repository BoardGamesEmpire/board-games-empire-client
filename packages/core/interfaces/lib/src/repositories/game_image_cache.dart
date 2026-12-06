import 'dart:typed_data';

import 'package:meta/meta.dart';

/// A game image as this device stored it, with what it takes to ask the host
/// whether it changed (#449).
@immutable
final class StoredGameImage {
  const StoredGameImage({
    required this.bytes,
    required this.checkedAt,
    this.etag,
    this.lastModified,
    this.maxAge,
  });

  /// The image as fetched, not decoded or resized.
  final Uint8List bytes;

  /// When the host last sent these bytes or said they were unchanged, in UTC.
  final DateTime checkedAt;

  /// The host's `ETag`, sent back as `If-None-Match` on a re-check.
  final String? etag;

  /// The host's `Last-Modified`, sent back as `If-Modified-Since`.
  final String? lastModified;

  /// The host's `Cache-Control: max-age`, when it sent one.
  final Duration? maxAge;

  /// How long a stored image goes before it is checked again, unless the
  /// host's [maxAge] is longer.
  static const recheckAfter = Duration(days: 30);

  /// Whether the image was checked longer ago than [recheckAfter], or than
  /// [maxAge] when that is longer.
  bool isDueAt(DateTime now) {
    final hostMaxAge = maxAge ?? Duration.zero;
    final interval = hostMaxAge > recheckAfter ? hostMaxAge : recheckAfter;
    return now.difference(checkedAt) > interval;
  }
}

/// Game images kept on this device for one signed-in user (#449).
///
/// One store per server; each user reads only the images written for them,
/// though two users who wrote the same URL share its bytes. Disposable: the
/// store may evict anything at any time, and a miss means fetching again.
abstract interface class GameImageCache {
  /// The largest image [write] accepts, in bytes as fetched.
  static const int maxStoredBytes = 1024 * 1024;

  /// The image stored for [url], or null when this user has none.
  Future<StoredGameImage?> read(String url);

  /// Stores [bytes] for [url] as just fetched and checked, replacing any
  /// earlier image, and makes it readable by this user.
  ///
  /// Throws an [ArgumentError] when [bytes] is longer than [maxStoredBytes].
  Future<void> write(
    String url,
    Uint8List bytes, {
    String? etag,
    String? lastModified,
    Duration? maxAge,
  });

  /// Records that the host said [url]'s image is unchanged (a 304), with the
  /// validators and max-age it sent this time. The bytes stay as they are.
  ///
  /// A non-null [etag], [lastModified] or [maxAge] replaces the stored one;
  /// a null one keeps it, as a 304 updates only the headers it carries
  /// (RFC 9111 §4.3.4). [write], for a 200, replaces all three, nulls
  /// included.
  ///
  /// Does nothing when no image is stored for [url], such as one evicted
  /// since it was read, or when this user can't read the one that is.
  Future<void> recordCheck(
    String url, {
    String? etag,
    String? lastModified,
    Duration? maxAge,
  });
}
