// The generated app-icon set and its --check comparison (#1085).
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:test/test.dart';

import '../src/app_icons.dart';
import '../src/workspace_root.dart';

const _web = 'apps/browser/web';
const _res = 'apps/mobile/android/app/src/main/res';
const _mac = 'apps/desktop/macos/Runner/Assets.xcassets/AppIcon.appiconset';
const _ico = 'apps/desktop/windows/runner/resources/app_icon.ico';

void main() {
  late Directory root;
  late Map<String, GeneratedIcon> icons;

  setUpAll(() {
    root = workspaceRoot();
    icons = generateAppIcons(root, loadAppIconSource(root));
  });

  img.Image png(String path) => icons[path]!.image!;

  bool opaque(img.Image image) => image.every((p) => p.a == p.maxChannelValue);

  group('dimensions', () {
    test('web icons', () {
      const sizes = {
        '$_web/icons/Icon-192.png': 192,
        '$_web/icons/Icon-512.png': 512,
        '$_web/icons/Icon-maskable-192.png': 192,
        '$_web/icons/Icon-maskable-512.png': 512,
        '$_web/favicon.png': 64,
      };
      for (final MapEntry(key: path, value: px) in sizes.entries) {
        expect(png(path).width, px, reason: path);
        expect(png(path).height, px, reason: path);
      }
    });

    test('android icons: 48 dp legacy, 108 dp adaptive foreground', () {
      const densities = {
        'mdpi': 48,
        'hdpi': 72,
        'xhdpi': 96,
        'xxhdpi': 144,
        'xxxhdpi': 192,
      };
      for (final MapEntry(key: d, value: px) in densities.entries) {
        final legacy = png('$_res/mipmap-$d/ic_launcher.png');
        final fore = png('$_res/mipmap-$d/ic_launcher_foreground.png');
        expect([legacy.width, legacy.height], [px, px], reason: d);
        expect([fore.width, fore.height], [px * 108 ~/ 48, px * 108 ~/ 48]);
      }
    });

    test('macOS tile sizes', () {
      for (final px in const [16, 32, 64, 128, 256, 512, 1024]) {
        final tile = png('$_mac/app_icon_$px.png');
        expect([tile.width, tile.height], [px, px], reason: '$px');
      }
    });

    test('every iOS size is square and the 1024 px marketing icon exists', () {
      final ios = icons.entries.where((e) => e.key.contains('/ios/'));
      expect(ios, isNotEmpty);
      for (final e in ios) {
        expect(e.value.image!.width, e.value.image!.height, reason: e.key);
      }
      expect(ios.any((e) => e.value.image!.width == 1024), isTrue);
    });
  });

  group('alpha', () {
    test('iOS and Android icons carry no alpha channel', () {
      final flat = icons.entries.where(
        (e) => e.key.contains('/ios/') || e.key.contains('/mipmap-'),
      );
      expect(flat, isNotEmpty);
      for (final e in flat) {
        expect(e.value.image!.numChannels, 3, reason: e.key);
      }
    });

    test('maskable icons are opaque to the edge: the mask crops, not us', () {
      for (final px in const [192, 512]) {
        final maskable = png('$_web/icons/Icon-maskable-$px.png');
        final plain = png('$_web/icons/Icon-$px.png');
        expect(opaque(maskable), isTrue, reason: '$px');
        // The artwork is shrunk into the safe zone, so it is not just the
        // full-bleed icon.
        expect(
          maskable.toUint8List(),
          isNot(equals(plain.toUint8List())),
          reason: 'maskable $px',
        );
      }
    });

    test(
      'the Android adaptive foreground is opaque and larger than legacy',
      () {
        final fore = png('$_res/mipmap-xxxhdpi/ic_launcher_foreground.png');
        final legacy = png('$_res/mipmap-xxxhdpi/ic_launcher.png');
        expect(opaque(fore), isTrue);
        expect(fore.width, greaterThan(legacy.width));
      },
    );

    test(
      'the macOS tile is clear at the corners and margin, opaque inside',
      () {
        final tile = png('$_mac/app_icon_1024.png');
        for (final (x, y) in [(0, 0), (1023, 0), (0, 1023), (1023, 1023)]) {
          expect(tile.getPixel(x, y).a, 0, reason: '$x,$y');
        }
        expect(tile.getPixel(512, 512).a, 255);
        expect(tile.getPixel(512, 20).a, 0);
      },
    );

    test('the macOS tile has a soft, partly transparent shadow under it', () {
      final tile = png('$_mac/app_icon_1024.png');
      // The tile spans 100..924 and its shadow drops 12 px below that.
      final below = tile.getPixel(512, 930).a;
      expect(below, inExclusiveRange(0, 255));
      expect(tile.getPixel(512, 98).a, lessThan(below));
    });
  });

  group('app_icon.ico', () {
    test('has a frame for each of 16 to 256 px', () {
      final frames = icons[_ico]!.frames!;
      expect([for (final f in frames) f.width], icoSizes);
      expect(icoSizes.first, 16);
      expect(icoSizes.last, 256);
    });

    test('keeps those frame sizes once encoded', () {
      final decoded = decodeIcoFrames(
        Uint8List.fromList(icons[_ico]!.encode()),
      );
      expect([for (final f in decoded) f.width], icoSizes);
      expect([for (final f in decoded) f.height], icoSizes);
    });
  });

  group('diffAppIcons', () {
    late Directory dir;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('app_icons_');
      for (final MapEntry(key: path, value: icon) in icons.entries) {
        File('${dir.path}/$path')
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(icon.encode());
      }
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('finds nothing when the files match', () {
      expect(diffAppIcons(dir, icons), isEmpty);
    });

    test('ignores bytes: a differently compressed PNG still matches', () {
      const path = '$_web/icons/Icon-512.png';
      File(
        '${dir.path}/$path',
      ).writeAsBytesSync(img.encodePng(png(path), level: 0));
      expect(diffAppIcons(dir, icons), isEmpty);
    });

    test('names a PNG with one altered pixel', () {
      const path = '$_web/icons/Icon-192.png';
      final altered = img.Image.from(png(path))
        ..setPixelRgba(5, 5, 1, 2, 3, 255);
      File('${dir.path}/$path').writeAsBytesSync(img.encodePng(altered));
      final differing = diffAppIcons(dir, icons);
      expect(differing, hasLength(1));
      expect(differing.single, startsWith('$path: pixels differ'));
    });

    test('names a resized icon, a missing icon and an ICO missing a frame', () {
      const resized = '$_web/favicon.png';
      const missing = '$_mac/app_icon_16.png';
      File('${dir.path}/$resized').writeAsBytesSync(
        img.encodePng(img.copyResize(png(resized), width: 32, height: 32)),
      );
      File('${dir.path}/$missing').deleteSync();
      File('${dir.path}/$_ico').writeAsBytesSync(
        img.IcoEncoder().encodeImages(icons[_ico]!.frames!.skip(1).toList()),
      );
      final differing = diffAppIcons(dir, icons);
      expect(differing, hasLength(3));
      expect(differing, contains(startsWith('$resized: expected 64x64')));
      expect(differing, contains('$missing: missing'));
      expect(differing, contains(startsWith('$_ico: expected 7 image(s)')));
    });
  });
}
