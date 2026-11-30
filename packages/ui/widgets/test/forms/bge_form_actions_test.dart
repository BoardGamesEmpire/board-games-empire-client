import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

const _actionKey = Key('action');
const _bannerKey = Key('banner');

Widget _actions({BgeFormFailure? failure}) => BgeFormActions(
  failure: failure,
  action: BgeSubmitButton(key: _actionKey, label: 'Save', onPressed: () {}),
);

void main() {
  group('BgeFormActions', () {
    testWidgets('with no failure, is the action alone', (tester) async {
      await tester.pumpWidget(hostAtSize(tester, _actions()));

      expect(find.byKey(_actionKey), findsOneWidget);
      expect(find.byType(BgeInlineBanner), findsNothing);
    });

    testWidgets('puts a failure directly above the action, one spacing step '
        'away and exactly as wide', (tester) async {
      // The parent does not stretch its children, as a Center does not, so
      // the width match has to come from the unit rather than the column it
      // happens to sit in.
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Center(
            child: SizedBox(
              width: 300,
              child: Align(
                alignment: Alignment.topCenter,
                child: _actions(
                  failure: const BgeFormFailure(
                    key: _bannerKey,
                    title: null,
                    message: 'That did not work.',
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final banner = tester.getRect(find.byKey(_bannerKey));
      final action = tester.getRect(find.byKey(_actionKey));
      expect(action.top - banner.bottom, BgeTokens.standard.spaceMd);
      expect(banner.left, action.left);
      expect(banner.width, action.width);
    });

    testWidgets('titles a failure only when given a title', (tester) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          _actions(
            failure: const BgeFormFailure(
              title: "Couldn't save",
              message: 'The server did not answer.',
            ),
          ),
        ),
      );
      expect(find.text("Couldn't save"), findsOneWidget);
      expect(find.text('The server did not answer.'), findsOneWidget);

      await tester.pumpWidget(
        hostAtSize(
          tester,
          _actions(
            failure: const BgeFormFailure(
              title: null,
              message: "Couldn't save your changes.",
            ),
          ),
        ),
      );
      expect(find.text("Couldn't save"), findsNothing);
      expect(find.text("Couldn't save your changes."), findsOneWidget);
    });

    testWidgets('treats its failure as an arriving outcome: announced, and '
        'scrolled into view', (tester) async {
      final failure = ValueNotifier<BgeFormFailure?>(null);
      addTearDown(failure.dispose);
      await tester.pumpWidget(
        hostAtSize(
          tester,
          size: const Size(320, 480),
          BgePage(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                // The fields of a long form, with the action below the fold.
                const SizedBox(height: 1200),
                ValueListenableBuilder(
                  valueListenable: failure,
                  builder: (context, value, _) => _actions(failure: value),
                ),
                // Room below, so the reveal is not stopped short by the end
                // of the scroll extent.
                const SizedBox(height: 1200),
              ],
            ),
          ),
        ),
      );
      final handle = tester.ensureSemantics();

      failure.value = const BgeFormFailure(
        key: _bannerKey,
        title: null,
        message: 'That did not work.',
      );
      await tester.pumpAndSettle();

      expect(
        topInViewport(tester, find.byKey(_bannerKey)),
        moreOrLessEquals(BgeTokens.standard.spaceMd, epsilon: 0.5),
      );
      expect(
        tester.getSemantics(find.text('That did not work.')),
        isSemantics(isLiveRegion: true),
      );
      handle.dispose();
    });

    group('its failure, which goes above the action,', () {
      const size = Size(800, 600);

      /// Submits with focus on the action, on a page that shows the action
      /// at its foot, and fails. Answers how far the page is scrolled while
      /// the submit is out, and once it has failed.
      Future<(double, double)> scrollsAsItFails(
        WidgetTester tester, {
        bool moveOn = false,
        bool handedOn = false,
      }) async {
        final submitting = ValueNotifier(false);
        final failure = ValueNotifier<BgeFormFailure?>(null);
        addTearDown(submitting.dispose);
        addTearDown(failure.dispose);
        double offset() => tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position
            .pixels;

        await tester.pumpWidget(
          hostAtSize(
            tester,
            size: size,
            BgePage(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(onPressed: () {}, child: const Text('Top')),
                  const SizedBox(height: 1200),
                  TextButton(onPressed: () {}, child: const Text('Near')),
                  ListenableBuilder(
                    listenable: Listenable.merge([submitting, failure]),
                    builder: (context, _) => BgeFormActions(
                      failure: failure.value,
                      action: BgeOnlineOnly(
                        enabled: !submitting.value,
                        child: BgeSubmitButton(
                          key: _actionKey,
                          label: 'Save',
                          submitting: submitting.value,
                          onPressed: () => submitting.value = true,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.ensureVisible(find.byKey(_actionKey));
        await tester.pump();
        Focus.of(tester.element(find.text('Save'))).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(submitting.value, isTrue);
        if (moveOn) {
          // Out of view, so that bringing it in would show.
          Focus.of(tester.element(find.text('Top'))).requestFocus();
          await tester.pump();
        }
        final before = offset();

        if (handedOn) {
          // Set off before the frame the failure arrives in.
          handFocusOnAfterFrame(
            tester.element(find.byType(BgeFormActions)),
            untouched: FocusManager.instance.primaryFocus,
            to: () => Focus.of(tester.element(find.text('Near'))),
          );
        }
        submitting.value = false;
        failure.value = const BgeFormFailure(
          key: _bannerKey,
          title: null,
          message: 'That did not work.',
        );
        await tester.pumpAndSettle();
        return (before, offset());
      }

      testWidgets('leaves the action in view for a keyboard user who is on it '
          '(#741)', (tester) async {
        await scrollsAsItFails(tester);

        expect(
          Focus.of(tester.element(find.text('Save'))).hasPrimaryFocus,
          isTrue,
        );
        expect(
          (Offset.zero & size).expandToInclude(
            tester.getRect(find.byKey(_actionKey)),
          ),
          Offset.zero & size,
        );
        expect(topInViewport(tester, find.byKey(_bannerKey)), greaterThan(0));
      });

      testWidgets('scrolls nothing for a touch', (tester) async {
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTouch;
        addTearDown(
          () => FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic,
        );

        final (before, after) = await scrollsAsItFails(tester);

        expect(after, before);
      });

      testWidgets('leaves focus, and the view, to a hand-off set off before '
          'it (#741)', (tester) async {
        final (before, after) = await scrollsAsItFails(tester, handedOn: true);

        expect(
          Focus.of(tester.element(find.text('Near'))).hasPrimaryFocus,
          isTrue,
        );
        expect(after, before);
      });

      testWidgets(
        'scrolls nothing for a user who has gone on from the action',
        (
          tester,
        ) async {
          final (before, after) = await scrollsAsItFails(tester, moveOn: true);

          expect(after, before);
        },
      );
    });
  });
}
