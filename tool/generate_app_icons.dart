// Generates every app's launcher icon from one square source image.
//
// Usage, from anywhere in the checkout:
//   dart run tool/generate_app_icons.dart
//   dart run tool/generate_app_icons.dart --check
//
// It reads assets/images/app_icon.png and overwrites the icons in place;
// review the result with the diff and by eye. To change the icon, replace
// assets/images/app_icon.png and run this, so the committed source and the
// generated icons stay in step.
//
// --check writes nothing. It regenerates every icon in memory, compares it
// with the committed file by decoded pixels (not bytes: zlib output
// differs between macOS and Linux), names each file that differs and exits
// 1 (#1085). CI runs it as `melos run check:app-icons`.
//
// The source must be square and opaque, and should be at least 1024 px:
// iOS and macOS both ship a 1024 px icon, and a smaller source is scaled
// up for those, with a warning.
//
// ── What each platform gets ────────────────────────────────────────
//
// Web: Icon-192/512 full-bleed, Icon-maskable-192/512 with the artwork
//   shrunk into the maskable safe zone (a centre circle of 80% diameter),
//   and a 64 px favicon.
// iOS: every size AppIcon.appiconset's Contents.json names, full-bleed
//   and opaque. iOS rounds the corners itself, and App Store Connect
//   rejects an icon with an alpha channel.
// Android: legacy ic_launcher squares, plus an ic_launcher_foreground per
//   density for the adaptive icon in mipmap-anydpi-v26. Without an
//   adaptive icon, Android 8+ shrinks a square icon onto a white tile.
// macOS: the Big Sur shape, an 824/1024 rounded square with a soft shadow
//   on a clear margin. Linux installs app_icon_256.png from this set.
// Windows: app_icon.ico, 16 to 256 px.
//
// Maskable and adaptive icons are cropped to a circle, so their artwork
// is shrunk until the emblem fits inside it. The margin that leaves is
// filled by extending the artwork's own edge pixels outward and blurring
// them, which continues the source's gradient without a visible seam.
// The building lives in src/app_icons.dart, where tool/test reaches it.

import 'dart:io';

import 'src/app_icons.dart';
import 'src/workspace_root.dart';

void main(List<String> args) {
  final check = args.length == 1 && args.single == '--check';
  if (args.isNotEmpty && !check) {
    stderr.writeln(
      'usage: dart run tool/generate_app_icons.dart [--check]\n'
      'Replace $appIconSource to change the icon.',
    );
    exit(1);
  }

  final Directory root;
  try {
    root = workspaceRoot();
  } on WorkspaceRootNotFound catch (e) {
    stderr.writeln(e.message);
    exit(1);
  }

  final Map<String, GeneratedIcon> icons;
  try {
    final source = loadAppIconSource(
      root,
      onWarning: (m) => stderr.writeln('warning: $m'),
    );
    icons = generateAppIcons(root, source);
  } on AppIconSourceException catch (e) {
    stderr.writeln(e.message);
    exit(1);
  }

  if (check) {
    final differing = diffAppIcons(root, icons);
    if (differing.isEmpty) {
      stdout.writeln('All ${icons.length} app icons match $appIconSource.');
      return;
    }
    stderr.writeln('App icons out of step with $appIconSource:');
    for (final line in differing) {
      stderr.writeln('  $line');
    }
    stderr.writeln('Run `dart run tool/generate_app_icons.dart` and commit.');
    exit(1);
  }

  for (final MapEntry(key: path, value: icon) in icons.entries) {
    File('${root.path}/$path')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(icon.encode());
  }
  stdout.writeln('Wrote ${icons.length} files from $appIconSource.');
}
