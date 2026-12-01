import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifications/l10n/notifications_localizations_en.dart';
import 'package:notifications/notifications.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/harness.dart';

/// A notification row on the smallest phone at the largest text (#475).
///
/// A file of its own because it loads the display typeface, which then draws
/// every title in the file.
void main() {
  setUpAll(loadDisplayFont);

  final l10n = NotificationsLocalizationsEn();
  final title = l10n.notificationHouseholdInviteReceivedTitle(
    'Ana',
    'The Extraordinarily Long-Named Household of Saturday Night '
        'Boardgamers-and-Friends-of-Friends-Unlimited',
  );

  for (final (name, presentation) in [
    (
      'a row that opens',
      NotificationPresentation(
        icon: Icons.mail_outline,
        title: title,
        detail: l10n.notificationInviteeDetail('Bo'),
        quote:
            'getaddrinfo ENOTFOUND '
            'gateway.boardgames-extraordinarily-long-hostname.example',
        target: const InviteInboxTarget(),
      ),
    ),
    (
      'a row that opens nothing',
      NotificationPresentation(icon: Icons.notifications_none, title: title),
    ),
    (
      "a row in the server's text, with nowhere to break (#1159)",
      presentNotification(l10n, unbrokenServerText('a')),
    ),
  ]) {
    testWidgets('$name: a long title and quote wrap at 320dp and 2.0 text '
        'without overflow', (tester) async {
      useViewSize(tester, const Size(320, 640));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      await tester.pumpWidget(
        MaterialApp(
          theme: BgeTheme.light(),
          localizationsDelegates:
              NotificationsLocalizations.localizationsDelegates,
          supportedLocales: NotificationsLocalizations.supportedLocales,
          home: Scaffold(
            body: ListView(
              children: [
                NotificationTile(
                  presentation: presentation,
                  read: false,
                  createdAt: DateTime.utc(2026, 11, 27, 15, 4),
                  onOpen: () {},
                  onMarkRead: () {},
                ),
              ],
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(
        MediaQuery.textScalerOf(
          tester.element(find.text(presentation.title)),
        ).scale(10),
        20,
        reason: 'the row is drawn at 2.0 text',
      );

      // The title and the quote: wrapped, not cut, with every line laid out
      // and every glyph inside the row.
      for (final words in [presentation.title, ?presentation.quote]) {
        final paragraph = tester.renderObject<RenderParagraph>(
          find.text(words),
        );
        expect(paragraph.didExceedMaxLines, isFalse);
        final rect = tester.getRect(find.text(words));
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(320));
        expect(
          paragraph.getMaxIntrinsicWidth(double.infinity),
          greaterThan(paragraph.size.width),
          reason: '"$words" is longer than a line, so it has to wrap',
        );
        // And it did: its glyphs sit on more than one line, every one inside
        // its box. One line cut at the edge would have one top. The space a
        // line breaks at may hang past the edge, so only the glyphs that draw
        // are measured.
        final glyphs = [
          for (var i = 0; i < words.length; i++)
            if (words[i].trim().isNotEmpty)
              ...paragraph.getBoxesForSelection(
                TextSelection(baseOffset: i, extentOffset: i + 1),
              ),
        ];
        expect(
          {for (final box in glyphs) box.top}.length,
          greaterThan(1),
          reason: '"$words" is drawn on more than one line',
        );
        for (final box in glyphs) {
          expect(
            box.left,
            greaterThanOrEqualTo(0),
            reason: 'a glyph is drawn past the edge',
          );
          expect(
            box.right,
            lessThanOrEqualTo(paragraph.size.width + 0.01),
            reason: 'a glyph is drawn past the edge',
          );
        }
      }

      // Every line of the row, the quote's and the button's included.
      final lines = find.descendant(
        of: find.byType(NotificationTile),
        matching: find.byType(RichText),
      );
      expect(lines, findsAtLeastNWidgets(3));
      for (final element in lines.evaluate()) {
        final box = element.renderObject! as RenderParagraph;
        final words = box.text.toPlainText();
        expect(box.didExceedMaxLines, isFalse, reason: '"$words" is cut');
        expect(
          box.localToGlobal(box.size.bottomRight(Offset.zero)).dx,
          lessThanOrEqualTo(320),
          reason: '"$words" runs off the screen',
        );
      }
    });
  }
}
