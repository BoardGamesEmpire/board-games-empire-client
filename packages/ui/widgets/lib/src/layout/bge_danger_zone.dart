import 'package:flutter/material.dart';
import 'package:ui/src/layout/bge_heading.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// A section outlined in the theme's error colour that holds a screen's
/// destructive actions, headed by [title] (#1272).
///
/// It goes last on a settings screen, as the "Danger zone" does on a
/// repository's settings page, so the actions that can't be taken lightly sit
/// apart from the rest. The outline is [BorderSide]'s default width in
/// `colorScheme.error`, with [BgeTokens.radiusMd] corners, and the content is
/// inset by [BgeTokens.spaceMd].
///
/// The title is a [BgeHeading] at level 2, a section of the page body (#1101).
/// Pass [headingFocus] to park focus on it when the control that held focus
/// goes, as a destructive row does when its action finishes or it is disabled
/// under focus (#741); give the node `skipTraversal: true` so the heading is a
/// focus target but no Tab stop.
///
/// [children] are the section's rows, in order, such as the destructive tile
/// that Leave uses. They are laid out in a column under the title, at the full
/// width of the section.
class BgeDangerZone extends StatelessWidget {
  const BgeDangerZone({
    required this.title,
    required this.children,
    this.headingFocus,
    super.key,
  });

  /// The words of the heading, such as "Danger zone".
  final String title;

  /// The section's rows, in order, under the title.
  final List<Widget> children;

  /// A node that can take focus on the heading, or null for none.
  ///
  /// The caller owns it and should create it with `skipTraversal: true`.
  final FocusNode? headingFocus;

  @override
  Widget build(BuildContext context) {
    final tokens = BgeTokens.of(context);
    final heading = BgeHeading(title, headingLevel: 2);

    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          side: BorderSide(color: Theme.of(context).colorScheme.error),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.all(tokens.spaceMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (headingFocus == null)
              heading
            else
              Focus(focusNode: headingFocus, child: heading),
            const BgeGap.sm(),
            ...children,
          ],
        ),
      ),
    );
  }
}
