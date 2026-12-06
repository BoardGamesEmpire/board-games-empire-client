import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// Checks that [finder]'s text wraps between words, never inside one: each
/// word's glyphs sit on a single line (#475). A label that breaks mid-word
/// neither overflows nor exceeds its lines, so nothing else sees it.
///
/// The test font's glyphs are each an em wide, which breaks words a phone
/// keeps whole, so measure in a real face: see `loadPlatformLabelFont` in
/// `platform_fonts.dart`.
void expectWholeWords(WidgetTester tester, Finder finder) {
  final paragraph = tester.renderObject<RenderParagraph>(finder);
  final text = paragraph.text.toPlainText();
  for (final word in RegExp(r'\S+').allMatches(text)) {
    final lines = paragraph
        .getBoxesForSelection(
          TextSelection(baseOffset: word.start, extentOffset: word.end),
        )
        .map((box) => box.top.round())
        .toSet();
    expect(
      lines,
      hasLength(1),
      reason: '"${word.group(0)}" in "$text" breaks across lines',
    );
  }
}
