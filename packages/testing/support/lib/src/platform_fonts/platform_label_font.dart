import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Loads Roboto, the face Android draws the label role in, from the Flutter
/// SDK's own Material fonts, so a test measures words at the width a phone
/// gives them (#475). The test font's glyphs are each an em wide, which
/// breaks words a phone keeps whole.
///
/// Fails rather than skips without the fonts: every `flutter test` run
/// fetches them into the SDK's cache. A loaded font stays for the rest of
/// the file, so keep such tests in a file of their own.
Future<void> loadPlatformLabelFont() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  final root = Platform.environment['FLUTTER_ROOT'];
  expect(root, isNotNull, reason: 'flutter test sets FLUTTER_ROOT');
  final fonts = '$root/bin/cache/artifacts/material_fonts';
  Future<ByteData> font(String name) async {
    final file = File('$fonts/$name');
    expect(file.existsSync(), isTrue, reason: '${file.path} is missing');
    return ByteData.sublistView(file.readAsBytesSync());
  }

  await (FontLoader('Roboto')
        ..addFont(font('Roboto-Regular.ttf'))
        ..addFont(font('Roboto-Medium.ttf')))
      .load();
}
