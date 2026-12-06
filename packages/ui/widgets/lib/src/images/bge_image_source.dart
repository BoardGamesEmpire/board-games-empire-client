import 'package:flutter/widgets.dart';

/// Turns an image's address into the [ImageProvider] that loads it.
///
/// A platform that keeps images on the device implements this, and the app
/// shell builds a [BgeImageSource] from it. On native, the loader stores each
/// cover the first time it is fetched (#449).
abstract interface class BgeImageLoader {
  /// The provider that loads [url].
  ImageProvider<Object> load(String url);
}

/// Where the app's remote images come from.
///
/// A `BgeThumbnail` asks this for the provider of its URL, so one place
/// decides how a cover is fetched: through the network alone, or through a
/// store on the device that answers offline. Below no scope, and for a URL
/// the scope does not answer, an image loads from the network, as it always
/// did.
///
/// Wraps the app above its screens. `BgeAvatar` and the markdown images in a
/// game description draw from the network directly and do not ask it (#449
/// leaves them out).
class BgeImageSource extends InheritedWidget {
  /// Creates a scope whose images [resolve] answers for, through [source].
  const BgeImageSource({
    required this.resolve,
    required super.child,
    this.source,
    super.key,
  });

  /// The provider for `url`, or null to leave it to the network.
  ///
  /// Pass a stable function, such as a method tear-off: a scope notifies its
  /// dependents whenever this changes, so a new closure on each rebuild would
  /// rebuild every image below it.
  final ImageProvider<Object>? Function(String url) resolve;

  /// What [resolve] answers through now, such as the active session's
  /// [BgeImageLoader], or null for the network.
  ///
  /// A scope notifies its dependents when this changes as well, so an image
  /// already on screen resolves again through the new source. A [resolve]
  /// that reads its source at each call needs this: its function stays the
  /// same when the source changes, and nothing else would tell the images
  /// below.
  final Object? source;

  /// The provider that loads [url] from here: the nearest scope's answer, or
  /// [network] when there is no scope or it answers null.
  ///
  /// Depends on the scope, so a caller rebuilds when the scope's resolver
  /// or its [source] changes.
  ///
  /// Draw the provider through a [ResizeImage] or with an `errorBuilder`, as
  /// `BgeThumbnail` does. Otherwise a failure to load, such as one offline,
  /// reaches [FlutterError.onError] and brings up the crash prompt, and an
  /// `HttpException`'s text can carry the cover's URL into that report.
  static ImageProvider<Object> of(BuildContext context, String url) {
    final scope = context.dependOnInheritedWidgetOfExactType<BgeImageSource>();
    return scope?.resolve(url) ?? network(url);
  }

  /// A plain network image of [url].
  ///
  /// [WebHtmlElementStrategy.fallback], so a host that sends no CORS header
  /// still renders on web (see `BgeThumbnail`); native ignores it.
  static ImageProvider<Object> network(String url) => NetworkImage(
    url,
    webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
  );

  @override
  bool updateShouldNotify(BgeImageSource oldWidget) =>
      resolve != oldWidget.resolve || source != oldWidget.source;
}
