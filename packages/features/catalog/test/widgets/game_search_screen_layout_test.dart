import 'package:bge_test_support/access.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_catalog/game_catalog.dart';
import 'package:game_catalog/src/picks/import_picks_bar.dart';
import 'package:models/domain.dart';

import '../support/catalog_app.dart';
import '../support/fake_games_remote.dart';

/// The search screen's header and its picks bar on the smallest phone, with
/// the back button the app gives it (#595).
///
/// A file of its own because it loads the display typeface, which then draws
/// every title in the file: measured in the test font, whose letters are each
/// an em wide, a title that fits a phone reads as cut. The other text keeps
/// the test font, which is wider than any the app draws, so what fits here
/// fits on a device.
void main() {
  setUpAll(loadDisplayFont);

  /// A session that may import games: `create` on `Game` (#713).
  FakeCallerAccessRepository mayImport() => FakeCallerAccessRepository(
    const CallerAccess.known({
      ResourceType.game: ResourceAccess(
        create: AccessExtent.all,
        read: AccessExtent.all,
        update: AccessExtent.none,
        delete: AccessExtent.none,
        manage: AccessExtent.none,
      ),
    }),
  );

  /// Fails for a label under [finder] that is cut: wider than its line with
  /// no wrapping, at its last line, or taller than its box lets it be.
  void expectWholeLabels(WidgetTester tester, Finder finder) {
    final labels = find.descendant(of: finder, matching: find.byType(RichText));
    expect(labels, findsWidgets);
    for (final label in labels.evaluate()) {
      final paragraph = label.renderObject! as RenderParagraph;
      final text = paragraph.text.toPlainText();
      expect(
        paragraph.softWrap ||
            paragraph.getMaxIntrinsicWidth(double.infinity) <=
                paragraph.size.width + 0.5,
        isTrue,
        reason: '"$text" is cut at its end',
      );
      expect(
        paragraph.didExceedMaxLines,
        isFalse,
        reason: '"$text" is cut to its lines',
      );
      expect(
        paragraph.size.height,
        greaterThanOrEqualTo(
          paragraph.getMaxIntrinsicHeight(paragraph.size.width) - 0.5,
        ),
        reason: '"$text" is cut at its foot',
      );
    }
  }

  for (final scale in [1.0, 2.0]) {
    testWidgets('pushed on a 320dp screen at text scale $scale, the header '
        'and the picks bar fit', (tester) async {
      useViewSize(tester, const Size(320, 640));
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final remote = FakeGamesRemote()
        ..onSearch = (_, _, _) async => GameSearchResults(
          byDataGateway: {
            'dg_bgg': [
              for (var n = 0; n < 6; n++) hit('x_$n', title: 'Source game $n'),
            ],
          },
        );

      // Pushed, as the app reaches it, so the app bar has a back button.
      await tester.pumpWidget(catalogApp(const Scaffold(body: Text('home'))));
      Navigator.of(tester.element(find.text('home'))).push(
        MaterialPageRoute<void>(
          builder: (_) => GameSearchScreen(
            remote: remote,
            access: mayImport(),
            onOpen: (_, _) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BackButton), findsOneWidget);

      await tester.enterText(find.byKey(GameSearchScreen.fieldKey), 'game');
      await tester.pump(GameSearchBloc.defaultDebounce);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(GameSearchScreen.selectKey));
      await tester.pumpAndSettle();
      final page = find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first;
      for (final id in ['x_0', 'x_1', 'x_2']) {
        final row = find.byKey(GameSearchScreen.pickRowKey('dg_bgg', id));
        await tester.scrollUntilVisible(row, 100, scrollable: page);
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        await tester.tap(row);
        await tester.pumpAndSettle();
      }

      // Nothing overflowed on the way.
      expect(tester.takeException(), isNull);
      expect(
        tester.widget<Text>(find.byKey(ImportPicksBar.countKey)).data,
        '3 of 10 picked',
      );

      // The header, scrolled back to: Filters and Select, under the field,
      // whole.
      tester.state<ScrollableState>(page).position.jumpTo(0);
      await tester.pumpAndSettle();
      final field = tester.getRect(find.byKey(GameSearchScreen.fieldKey));
      final filters = tester.getRect(
        find.byKey(GameSearchScreen.filtersButtonKey),
      );
      final select = tester.getRect(find.byKey(GameSearchScreen.selectKey));
      expect(filters.top, greaterThanOrEqualTo(field.bottom));
      expect(select.top, greaterThanOrEqualTo(field.bottom));
      for (final control in [filters, select]) {
        expect(control.left, greaterThanOrEqualTo(0));
        expect(control.right, lessThanOrEqualTo(320));
      }
      expectWholeLabels(tester, find.byKey(GameSearchScreen.filtersButtonKey));
      expectWholeLabels(tester, find.byKey(GameSearchScreen.selectKey));

      // The bar: every control inside the window, every label whole.
      final bar = find.byType(ImportPicksBar);
      for (final key in [
        ImportPicksBar.importKey,
        ImportPicksBar.clearKey,
        ImportPicksBar.cancelKey,
      ]) {
        final rect = tester.getRect(find.byKey(key));
        expect(rect.left, greaterThanOrEqualTo(0), reason: '$key');
        expect(rect.right, lessThanOrEqualTo(320), reason: '$key');
        expect(rect.bottom, lessThanOrEqualTo(640), reason: '$key');
      }
      expectWholeLabels(tester, bar);
    });
  }

  for (final width in [390.0, 412.0]) {
    testWidgets('on a ${width.toInt()}dp screen, Filters stays beside the '
        'field where Select is offered, and Select goes under it', (
      tester,
    ) async {
      useViewSize(tester, Size(width, 844));
      await tester.pumpWidget(
        catalogApp(
          GameSearchScreen(remote: FakeGamesRemote(), access: mayImport()),
        ),
      );
      await tester.pumpAndSettle();

      final field = tester.getRect(find.byKey(GameSearchScreen.fieldKey));
      final filters = tester.getRect(
        find.byKey(GameSearchScreen.filtersButtonKey),
      );
      final select = tester.getRect(find.byKey(GameSearchScreen.selectKey));
      expect(filters.left, greaterThanOrEqualTo(field.right));
      expect(filters.top, lessThan(field.bottom));
      expect(select.top, greaterThanOrEqualTo(field.bottom));
      expect(select.left, field.left);
    });
  }

  // Android 14 and later scale large sizes less than text, so the widths the
  // header is laid out by grow with the text's own size.
  for (final (width, beside) in [(440.0, false), (800.0, true)]) {
    testWidgets('on a ${width.toInt()}dp screen where a nonlinear scaler '
        'doubles the text, Filters goes ${beside ? 'beside' : 'under'} the '
        'field, and Select under it', (tester) async {
      useViewSize(tester, Size(width, 844));
      await tester.pumpWidget(
        catalogApp(
          GameSearchScreen(remote: FakeGamesRemote(), access: mayImport()),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const _NonlinearScaler()),
            child: child!,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final field = tester.getRect(find.byKey(GameSearchScreen.fieldKey));
      final filters = tester.getRect(
        find.byKey(GameSearchScreen.filtersButtonKey),
      );
      final select = tester.getRect(find.byKey(GameSearchScreen.selectKey));
      if (beside) {
        expect(filters.left, greaterThanOrEqualTo(field.right));
        expect(filters.top, lessThan(field.bottom));
      } else {
        expect(filters.top, greaterThanOrEqualTo(field.bottom));
      }
      expect(select.top, greaterThanOrEqualTo(field.bottom));
    });
  }

  testWidgets('Select keeps its focus as the window widens and it moves '
      'beside Filters', (tester) async {
    useViewSize(tester, const Size(390, 844));
    await tester.pumpWidget(
      catalogApp(
        GameSearchScreen(remote: FakeGamesRemote(), access: mayImport()),
      ),
    );
    await tester.pumpAndSettle();
    final select = find.byKey(GameSearchScreen.selectKey);
    final node = tester.widget<FilterChip>(select).focusNode!..requestFocus();
    await tester.pump();
    final element = tester.element(select);

    tester.view.physicalSize =
        const Size(700, 844) * tester.view.devicePixelRatio;
    await tester.pumpAndSettle();

    final filters = tester.getRect(
      find.byKey(GameSearchScreen.filtersButtonKey),
    );
    expect(tester.getRect(select).left, greaterThan(filters.right));
    expect(tester.element(select), same(element));
    expect(node.hasPrimaryFocus, isTrue);
  });
}

/// Doubles a text size under 100, and leaves any other as it is, as Android
/// 14's table at 200% does.
class _NonlinearScaler extends TextScaler {
  const _NonlinearScaler();

  @override
  double scale(double fontSize) => fontSize < 100 ? fontSize * 2 : fontSize;

  @override
  double get textScaleFactor => 2;
}
