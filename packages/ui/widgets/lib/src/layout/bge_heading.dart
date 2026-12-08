import 'package:flutter/material.dart';

/// A heading in the page's text, spoken as a heading at [headingLevel] (#931).
///
/// On Android (checked with TalkBack) and, per the engine source, on iOS, a
/// node is a heading only when it has a level, so a bare
/// `Semantics(header: true)` is skipped by a screen reader's heading
/// navigation. This widget sets both. The level follows the page outline in
/// #1101: the app bar's title is 1 (`BgePage` sets it), the body is 2 and
/// deeper, and a pop-up's own title is 1.
///
/// The level is only for a screen reader: the style never depends on it. Pass
/// [style] for a heading that isn't a `titleMedium`.
///
/// An outer `Focus` around the heading merges into its node, so it stays
/// outside this widget.
class BgeHeading extends StatelessWidget {
  /// Creates a heading that reads [text] at [headingLevel], from 1 to 6.
  const BgeHeading(
    this.text, {
    required this.headingLevel,
    this.style,
    this.textAlign,
    super.key,
  }) : assert(
         headingLevel >= 1 && headingLevel <= 6,
         'A heading level is 1 to 6.',
       );

  /// The words of the heading.
  final String text;

  /// The level in the page outline, from 1 to 6.
  final int headingLevel;

  /// The text style, `titleMedium` when null.
  final TextStyle? style;

  /// How the text lines up, as [Text.textAlign].
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    headingLevel: headingLevel,
    child: Text(
      text,
      style: style ?? Theme.of(context).textTheme.titleMedium,
      textAlign: textAlign,
    ),
  );
}
