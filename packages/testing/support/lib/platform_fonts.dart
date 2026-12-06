/// Loads a platform's own typeface from the Flutter SDK, so a widget test
/// measures words at the width a phone gives them (#475).
///
/// Needs `dart:io`, to read the SDK's font files, which is why it is a
/// separate library from `widgets.dart`: a browser suite can still import
/// that one.
library;

export 'src/platform_fonts/platform_label_font.dart';
