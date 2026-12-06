import 'package:flutter/painting.dart';
import 'package:interfaces/repositories.dart';
import 'package:native_platform/src/images/cached_game_image.dart';
import 'package:native_platform/src/images/game_image_fetch.dart';
import 'package:ui/ui.dart';

/// The [BgeImageLoader] of one signed-in user on native (#449): an image
/// loads through that user's [GameImageCache], as a [CachedGameImage].
///
/// Only an `http` or `https` address does. Anything else, a `data:` URL or
/// an address that doesn't parse among them, is left to the plain network
/// image, which is what would have drawn it with no loader.
final class GameImageLoader implements BgeImageLoader {
  /// Creates a loader over [_cache], the images stored for [_userId].
  ///
  /// [_fetch] asks a host for an image, [fetchGameImage] by default.
  /// [_isOnline] says whether the device is online, so a stored image due a
  /// check is checked only then (see [CachedGameImage.isOnline]); always
  /// online by default.
  /// [_onBackgroundError] hears each error that didn't cost an image (see
  /// [CachedGameImage.onBackgroundError]); when null, they are dropped.
  GameImageLoader({
    required this._cache,
    required this._userId,
    this._fetch = fetchGameImage,
    this._isOnline = CachedGameImage.alwaysOnline,
    this._onBackgroundError,
  });

  final GameImageCache _cache;
  final String _userId;
  final GameImageFetch _fetch;
  final bool Function() _isOnline;
  final void Function(Object error, StackTrace stackTrace)? _onBackgroundError;

  @override
  ImageProvider<Object> load(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      return BgeImageSource.network(url);
    }
    return CachedGameImage(
      url,
      userId: _userId,
      cache: _cache,
      fetch: _fetch,
      isOnline: _isOnline,
      onBackgroundError: _onBackgroundError,
    );
  }
}
