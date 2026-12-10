// The app-icon set tool/generate_app_icons.dart writes and checks (#422,
// #1085): every icon built in memory from the one source image, so the
// generator can write them, `--check` can compare them against what is
// committed, and tool/test can assert their shape.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// The source icon, relative to the workspace root.
const appIconSource = 'assets/images/app_icon.png';

/// The sizes inside app_icon.ico.
const icoSizes = [16, 24, 32, 48, 64, 128, 256];

/// The source icon can't be used, or the asset catalogue can't be read.
final class AppIconSourceException implements Exception {
  AppIconSourceException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// One generated file, by its path from the workspace root: a PNG, or an
/// ICO that holds [frames].
final class GeneratedIcon {
  const GeneratedIcon.png(this.image) : frames = null;

  const GeneratedIcon.ico(List<img.Image> this.frames) : image = null;

  final img.Image? image;
  final List<img.Image>? frames;

  bool get isIco => frames != null;

  /// The bytes to write to disk.
  List<int> encode() =>
      isIco ? img.IcoEncoder().encodeImages(frames!) : img.encodePng(image!);
}

/// Loads and validates the source icon under [root]. [onWarning] hears
/// about a source that is usable but small.
img.Image loadAppIconSource(
  Directory root, {
  void Function(String message)? onWarning,
}) {
  final path = '${root.path}/$appIconSource';
  final file = File(path);
  if (!file.existsSync()) {
    throw AppIconSourceException('No source icon at $path.');
  }
  final decoded = img.decodeImage(file.readAsBytesSync());
  if (decoded == null) {
    throw AppIconSourceException('Could not decode $path as an image.');
  }
  if (decoded.width != decoded.height) {
    throw AppIconSourceException(
      'The source must be square; $path is '
      '${decoded.width}x${decoded.height}.',
    );
  }
  final source = decoded.convert(numChannels: 4);
  // iOS and the legacy Android icons drop the alpha channel without
  // compositing, so a transparent pixel would show whatever colour sits
  // under it.
  if (source.any((p) => p.a < 255)) {
    throw AppIconSourceException(
      'The source must be opaque; $path has transparent pixels.',
    );
  }
  if (source.width < 1024) {
    onWarning?.call(
      'the source is ${source.width} px; the 1024 px iOS and '
      'macOS icons are scaled up from it.',
    );
  }
  return source;
}

/// Every icon, keyed by path from [root]. The iOS sizes come from the
/// asset catalogue under [root].
Map<String, GeneratedIcon> generateAppIcons(Directory root, img.Image source) {
  final out = <String, GeneratedIcon>{};
  void png(String path, img.Image image) =>
      out[path] = GeneratedIcon.png(image);

  // Web / PWA.
  const web = 'apps/browser/web';
  final maskable = _padded(source, 0.78);
  png('$web/icons/Icon-192.png', _sized(source, 192));
  png('$web/icons/Icon-512.png', _sized(source, 512));
  png('$web/icons/Icon-maskable-192.png', _sized(maskable, 192));
  png('$web/icons/Icon-maskable-512.png', _sized(maskable, 512));
  png('$web/favicon.png', _sized(source, 64));

  // iOS: sizes come from the asset catalogue, so a new slot there is
  // picked up without editing this script.
  const ios = 'apps/mobile/ios/Runner/Assets.xcassets/AppIcon.appiconset';
  final contents = jsonDecode(
    File('${root.path}/$ios/Contents.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  for (final entry in contents['images'] as List<dynamic>) {
    final image = entry as Map<String, dynamic>;
    final filename = image['filename'] as String?;
    if (filename == null) continue;
    final points = double.parse((image['size'] as String).split('x').first);
    final scale = int.parse((image['scale'] as String).replaceAll('x', ''));
    final px = (points * scale).round();
    png('$ios/$filename', _opaque(_sized(source, px)));
  }

  // Android: 48 dp legacy icons, 108 dp adaptive foregrounds. The
  // adaptive safe zone is a 66 dp circle, so the artwork is shrunk to 0.6
  // of the canvas, under 66/108: the emblem's furthest point, the tip of
  // its lower-left arm, then sits about 32 dp from the centre.
  const res = 'apps/mobile/android/app/src/main/res';
  final adaptive = _padded(source, 0.6);
  const densities = {
    'mdpi': 48,
    'hdpi': 72,
    'xhdpi': 96,
    'xxhdpi': 144,
    'xxxhdpi': 192,
  };
  for (final MapEntry(key: density, value: px) in densities.entries) {
    png('$res/mipmap-$density/ic_launcher.png', _opaque(_sized(source, px)));
    png(
      '$res/mipmap-$density/ic_launcher_foreground.png',
      _opaque(_sized(adaptive, px * 108 ~/ 48)),
    );
  }

  // macOS; Linux reuses app_icon_256.png.
  const mac = 'apps/desktop/macos/Runner/Assets.xcassets/AppIcon.appiconset';
  final tile = _macosTile(source);
  for (final px in const [16, 32, 64, 128, 256, 512, 1024]) {
    png('$mac/app_icon_$px.png', _sized(tile, px));
  }

  // Windows.
  out['apps/desktop/windows/runner/resources/app_icon.ico'] = GeneratedIcon.ico(
    [for (final px in icoSizes) _sized(source, px)],
  );

  return out;
}

/// The paths under [root] whose committed pixels differ from [expected],
/// each with a reason. A missing or undecodable file differs too.
///
/// Compares decoded pixels, never bytes: zlib output differs between the
/// macOS machines that commit icons and the Linux runners that check them.
List<String> diffAppIcons(Directory root, Map<String, GeneratedIcon> expected) {
  final differing = <String>[];
  for (final MapEntry(key: path, value: icon) in expected.entries) {
    final file = File('${root.path}/$path');
    if (!file.existsSync()) {
      differing.add('$path: missing');
      continue;
    }
    final bytes = file.readAsBytesSync();
    final List<img.Image> want;
    final List<img.Image> have;
    if (icon.isIco) {
      want = icon.frames!;
      have = _decodeIco(bytes);
    } else {
      want = [icon.image!];
      final decoded = img.decodePng(bytes);
      have = [?decoded];
    }
    final reason = _mismatch(want, have);
    if (reason != null) differing.add('$path: $reason');
  }
  return differing;
}

/// The frames of an ICO, empty when it can't be read.
List<img.Image> decodeIcoFrames(Uint8List bytes) => _decodeIco(bytes);

List<img.Image> _decodeIco(Uint8List bytes) {
  final decoder = img.IcoDecoder();
  if (decoder.startDecode(bytes) == null) return const [];
  return [
    for (var i = 0; i < decoder.numFrames(); i++) ?decoder.decodeFrame(i),
  ];
}

String? _mismatch(List<img.Image> want, List<img.Image> have) {
  if (have.length != want.length) {
    return 'expected ${want.length} image(s), found ${have.length}';
  }
  for (var i = 0; i < want.length; i++) {
    final a = want[i].convert(numChannels: 4);
    final b = have[i].convert(numChannels: 4);
    if (a.width != b.width || a.height != b.height) {
      return 'expected ${a.width}x${a.height}, found ${b.width}x${b.height}';
    }
    final x = a.toUint8List();
    final y = b.toUint8List();
    for (var k = 0; k < x.length; k++) {
      if (x[k] != y[k]) {
        final px = k ~/ 4;
        return 'pixels differ (first at ${px % a.width},${px ~/ a.width})';
      }
    }
  }
  return null;
}

/// [src] scaled to [px] square: box-averaged down, cubic up.
img.Image _sized(img.Image src, int px) => img.copyResize(
  src,
  width: px,
  height: px,
  interpolation: px < src.width
      ? img.Interpolation.average
      : img.Interpolation.cubic,
);

img.Image _opaque(img.Image src) => src.convert(numChannels: 3);

/// [src] shrunk to [scale] of a 1024 px canvas, its edge pixels extended
/// outward and blurred to fill the margin.
img.Image _padded(img.Image src, double scale) {
  const n = 1024;
  final inner = (n * scale).round();
  final art = _sized(src, inner);
  final offset = (n - inner) ~/ 2;
  final canvas = img.Image(width: n, height: n, numChannels: 4);
  for (var y = 0; y < n; y++) {
    final ay = (y - offset).clamp(0, inner - 1);
    for (var x = 0; x < n; x++) {
      final ax = (x - offset).clamp(0, inner - 1);
      canvas.setPixel(x, y, art.getPixel(ax, ay));
    }
  }
  img.gaussianBlur(canvas, radius: (n * 0.03).round());
  return img.compositeImage(canvas, art, dstX: offset, dstY: offset);
}

/// The macOS Big Sur icon shape: an 824/1024 rounded square, corner
/// radius 22.5% of its side, over a soft drop shadow.
img.Image _macosTile(img.Image src) {
  const n = 1024;
  const side = 824;
  const offset = (n - side) ~/ 2;
  const radius = side * 0.225;
  const drop = 12;

  final canvas = img.Image(width: n, height: n, numChannels: 4);
  img.fillRect(
    canvas,
    x1: offset,
    y1: offset + drop,
    x2: offset + side,
    y2: offset + side + drop,
    color: img.ColorRgba8(0, 0, 0, 90),
    radius: radius,
  );
  img.gaussianBlur(canvas, radius: drop);

  final art = _sized(src, side);
  final rounded = img.copyCrop(
    art,
    x: 0,
    y: 0,
    width: side,
    height: side,
    radius: radius,
  );
  return img.compositeImage(canvas, rounded, dstX: offset, dstY: offset);
}
