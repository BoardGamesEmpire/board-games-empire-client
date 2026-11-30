import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/nested_page.dart';

/// One item in the list: a game's, when `game` is set, drawn as a [_Row] or,
/// with `stack`, as a [_Stack]; else a plain line that holds no focus, or,
/// with `button`, a button that isn't a game's, as a refresh banner's retry
/// is. A game's item folds away the games in `folded`, which take
/// `foldedPlace` when it unfolds them.
typedef _Item = ({
  String key,
  String label,
  String? game,
  String? place,
  bool stack,
  bool laidOut,
  Set<String> folded,
  String? foldedPlace,
  bool button,
});

_Item _line(String key) => (
  key: key,
  label: key,
  game: null,
  place: null,
  stack: false,
  laidOut: false,
  folded: const {},
  foldedPlace: null,
  button: false,
);

_Item _row(String key, String label, {String game = 'g', String? place}) => (
  key: key,
  label: label,
  game: game,
  place: place,
  stack: false,
  laidOut: false,
  folded: const {},
  foldedPlace: null,
  button: false,
);

_Item _stack(String key, String label, {String game = 'g', String? place}) => (
  key: key,
  label: label,
  game: game,
  place: place,
  stack: true,
  laidOut: false,
  folded: const {},
  foldedPlace: null,
  button: false,
);

_Item _laidOut(
  String key,
  String label, {
  String game = 'g',
  Set<String> folded = const {},
  String? foldedPlace,
}) => (
  key: key,
  label: label,
  game: game,
  place: null,
  stack: false,
  laidOut: true,
  folded: folded,
  foldedPlace: foldedPlace,
  button: false,
);

_Item _button(String key) => (
  key: key,
  label: key,
  game: null,
  place: null,
  stack: false,
  laidOut: false,
  folded: const {},
  foldedPlace: null,
  button: true,
);

/// One form of a game's item, as an entry's row is.
class _Row extends StatelessWidget {
  const _Row(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Material(
    child: InkWell(
      onTap: () {},
      child: SizedBox(height: 48, child: Text(label)),
    ),
  );
}

/// The other form, a widget of another type, as a stack's row is.
class _Stack extends StatelessWidget {
  const _Stack(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 8),
    child: Material(
      child: InkWell(
        onTap: () {},
        child: SizedBox(height: 48, child: Text(label)),
      ),
    ),
  );
}

/// A form with two controls, the first built at layout, inside a
/// [LayoutBuilder], as a cover tile's cover is, and the second built at once,
/// as its expansions badge is (#711). The second's focus node is attached
/// first.
class _LaidOut extends StatelessWidget {
  const _LaidOut(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Material(
    child: Row(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, _) => InkWell(
              onTap: () {},
              child: SizedBox(height: 48, child: Text(label)),
            ),
          ),
        ),
        InkWell(
          onTap: () {},
          child: SizedBox(height: 48, child: Text('$label badge')),
        ),
      ],
    ),
  );
}

typedef _Cover = NestedPageCover;

/// A page whose exit takes [reverse], the theme's own time when null.
class _PageRoute extends MaterialPageRoute<void> {
  _PageRoute({required super.builder, this.reverse});

  final Duration? reverse;

  @override
  Duration get reverseTransitionDuration =>
      reverse ?? super.reverseTransitionDuration;
}

/// Pins how a game's focus follows it from one form of its item to the next
/// (#769, #711): the focused item hands focus to its replacement, and so does
/// the item a covered route will give focus back to, once that route has
/// gone.
void main() {
  late FocusNode other;
  late FocusNode elsewhere;
  late ValueNotifier<List<_Item>> items;

  setUp(() {
    other = FocusNode(debugLabel: 'other');
    elsewhere = FocusNode(debugLabel: 'elsewhere');
    items = ValueNotifier([]);
  });

  tearDown(() {
    other.dispose();
    elsewhere.dispose();
    items.dispose();
  });

  /// A page with a button above the list, so that the page's focus history
  /// holds something besides the game's item, as a real page's does.
  ///
  /// [isShown] is the scope's, and [controller] the page's scroll.
  Widget page({
    bool Function(Object identity, Object? place)? isShown,
    ScrollController? controller,
  }) => Scaffold(
    body: CustomScrollView(
      controller: controller,
      slivers: [
        SliverToBoxAdapter(
          child: Row(
            children: [
              TextButton(
                focusNode: other,
                onPressed: () {},
                child: const Text('other'),
              ),
              TextButton(
                focusNode: elsewhere,
                onPressed: () {},
                child: const Text('elsewhere'),
              ),
            ],
          ),
        ),
        BgeFocusHandoffScope(
          isShown: isShown,
          child: SliverMainAxisGroup(
            slivers: [
              ValueListenableBuilder<List<_Item>>(
                valueListenable: items,
                builder: (_, items, _) => BgeKeyedSliverList<_Item>(
                  items: items,
                  keyOf: (item) => ValueKey(item.key),
                  itemBuilder: (_, item) => switch (item.game) {
                    null when item.button => TextButton(
                      onPressed: () {},
                      child: Text(item.label),
                    ),
                    null => SizedBox(height: 48, child: Text(item.label)),
                    final game => BgeFocusHandoff(
                      identity: game,
                      place: item.place,
                      folded: item.folded,
                      foldedPlace: item.foldedPlace,
                      // A laid-out item's second control, as a cover's
                      // expansions badge is.
                      foldedControl: 1,
                      child: item.laidOut
                          ? _LaidOut(item.label)
                          : item.stack
                          ? _Stack(item.label)
                          : _Row(item.label),
                    ),
                  },
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  /// The page, with [initial] in its list.
  Future<void> show(
    WidgetTester tester,
    List<_Item> initial, {
    bool Function(Object identity, Object? place)? isShown,
    ScrollController? controller,
  }) async {
    items.value = initial;
    await tester.pumpWidget(
      MaterialApp(
        home: page(isShown: isShown, controller: controller),
      ),
    );
  }

  FocusNode control(WidgetTester tester, String label) =>
      Focus.of(tester.element(find.text(label)));

  /// Focuses the button above the list, then [label]'s item.
  Future<void> focus(WidgetTester tester, String label) async {
    other.requestFocus();
    await tester.pump();
    control(tester, label).requestFocus();
    await tester.pump();
    expect(control(tester, label).hasPrimaryFocus, isTrue);
  }

  BuildContext pageContext(WidgetTester tester) =>
      tester.element(find.text('other'));

  /// Whether the list has the game [identity] at [place], built or not, as
  /// a screen's lookup over what it placed says.
  bool shown(Object identity, Object? place) =>
      items.value.any((item) => item.game == identity && item.place == place);

  group(
    'hands focus to the replacement when the focused item changes form',
    () {
      final cases = <(String, List<_Item>, List<_Item>)>[
        (
          'in its place',
          [_line('a'), _row('row-g', 'Wingspan')],
          [_line('a'), _stack('stack-g', 'Wingspan copies')],
        ),
        (
          'moving up the list',
          [_line('a'), _line('b'), _line('c'), _row('row-g', 'Wingspan')],
          [
            _line('a'),
            _row('nested-g', 'Wingspan nested', place: 'a'),
            _line('b'),
            _line('c'),
          ],
        ),
        (
          'moving down the list',
          [
            _line('a'),
            _row('nested-g', 'Wingspan', place: 'a'),
            _line('b'),
            _line('c'),
          ],
          [_line('a'), _line('b'), _line('c'), _row('row-g', 'Wingspan top')],
        ),
      ];
      for (final (name, before, after) in cases) {
        testWidgets(name, (tester) async {
          await show(tester, before);
          await focus(tester, 'Wingspan');

          items.value = after;
          await tester.pump();

          final replacement = after.last.game == null
              ? after[1].label
              : after.last.label;
          // In the frame that replaced the item: no frame of focus elsewhere.
          expect(control(tester, replacement).hasPrimaryFocus, isTrue);
          await tester.pumpAndSettle();
          expect(control(tester, replacement).hasPrimaryFocus, isTrue);
        });
      }
    },
  );

  testWidgets("hands focus to the replacement's first control in the tree, "
      'though a later one was attached first', (tester) async {
    await show(tester, [_line('a'), _row('row-g', 'Wingspan')]);
    await focus(tester, 'Wingspan');

    items.value = [_line('a'), _laidOut('laid-g', 'Wingspan cover')];
    await tester.pumpAndSettle();

    expect(control(tester, 'Wingspan cover').hasPrimaryFocus, isTrue);
  });

  testWidgets("hands focus to the replacement's control in the place of the "
      'one that had it', (tester) async {
    await show(tester, [_line('a'), _laidOut('laid-g', 'Wingspan')]);
    await focus(tester, 'Wingspan badge');

    items.value = [_line('a'), _laidOut('laid-g-2', 'Wingspan again')];
    await tester.pumpAndSettle();

    expect(control(tester, 'Wingspan again badge').hasPrimaryFocus, isTrue);
  });

  testWidgets('hands focus to the first control when the replacement has '
      "none in the focused one's place", (tester) async {
    await show(tester, [_line('a'), _laidOut('laid-g', 'Wingspan')]);
    await focus(tester, 'Wingspan badge');

    items.value = [_line('a'), _row('row-g', 'Wingspan row')];
    await tester.pumpAndSettle();

    expect(control(tester, 'Wingspan row').hasPrimaryFocus, isTrue);
  });

  testWidgets('hands focus to the copy under the same base game', (
    tester,
  ) async {
    // The copy under the other base game comes first, so it is built first.
    await show(tester, [
      _line('p2'),
      _row('row-g-p2', 'Wingspan under p2', place: 'p2'),
      _line('p1'),
      _row('row-g-p1', 'Wingspan under p1', place: 'p1'),
    ]);
    await focus(tester, 'Wingspan under p1');

    items.value = [
      _line('p2'),
      _stack('stack-g-p2', 'Wingspan copies under p2', place: 'p2'),
      _line('p1'),
      _stack('stack-g-p1', 'Wingspan copies under p1', place: 'p1'),
    ];
    await tester.pump();

    expect(control(tester, 'Wingspan copies under p1').hasPrimaryFocus, isTrue);
  });

  testWidgets('hands focus to a copy in another place when its own has none', (
    tester,
  ) async {
    await show(tester, [
      _line('p2'),
      _row('row-g-p2', 'Wingspan under p2', place: 'p2'),
      _line('p1'),
      _row('row-g-p1', 'Wingspan under p1', place: 'p1'),
    ]);
    await focus(tester, 'Wingspan under p1');

    // The base game p1 has gone, and the copy under it with it.
    items.value = [
      _line('p2'),
      _row('row-g-p2', 'Wingspan under p2', place: 'p2'),
    ];
    await tester.pump();

    expect(control(tester, 'Wingspan under p2').hasPrimaryFocus, isTrue);
  });

  testWidgets('does nothing when the leaving item had no focus', (
    tester,
  ) async {
    await show(tester, [_line('a'), _row('row-g', 'Wingspan')]);
    // Focus is on the page itself, where a hand-off would be free to take
    // it.
    final page = FocusManager.instance.primaryFocus;
    expect(page, isA<FocusScopeNode>());

    items.value = [_line('a'), _stack('stack-g', 'Wingspan copies')];
    await tester.pumpAndSettle();

    expect(FocusManager.instance.primaryFocus, page);
    expect(control(tester, 'Wingspan copies').hasFocus, isFalse);
  });

  group("hands the pop's restore to the replacement", () {
    for (final escape in [false, true]) {
      testWidgets(escape ? 'closed by Escape' : 'closed by Navigator.pop', (
        tester,
      ) async {
        await show(tester, [_line('a'), _row('row-g', 'Wingspan')]);
        await focus(tester, 'Wingspan');

        late BuildContext above;
        final button = FocusNode(debugLabel: 'above');
        addTearDown(button.dispose);
        Navigator.of(pageContext(tester)).push(
          MaterialPageRoute<void>(
            barrierDismissible: escape,
            builder: (context) {
              above = context;
              return Scaffold(
                body: TextButton(
                  focusNode: button,
                  onPressed: () {},
                  child: const Text('above'),
                ),
              );
            },
          ),
        );
        await tester.pumpAndSettle();
        // A focused button takes Escape for itself, so Escape is pressed
        // with focus on the route.
        if (!escape) {
          button.requestFocus();
          await tester.pump();
        }

        items.value = [_line('a'), _stack('stack-g', 'Wingspan copies')];
        await tester.pump();

        if (escape) {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        } else {
          Navigator.of(above).pop();
        }
        await tester.pumpAndSettle();

        expect(find.text('above'), findsNothing);
        expect(control(tester, 'Wingspan copies').hasPrimaryFocus, isTrue);
      });
    }
  });

  testWidgets('keeps the game focused last when an item focused before it '
      'leaves too', (tester) async {
    await show(tester, [
      _row('row-h', 'Azul', game: 'h'),
      _row('row-g', 'Wingspan'),
    ]);
    // The page's history: other, then Azul, then Wingspan.
    await focus(tester, 'Azul');
    control(tester, 'Wingspan').requestFocus();
    await tester.pump();

    late BuildContext above;
    Navigator.of(pageContext(tester)).push(
      MaterialPageRoute<void>(
        builder: (context) {
          above = context;
          return const Text('above');
        },
      ),
    );
    await tester.pumpAndSettle();

    // Wingspan changes form, then Azul, the item the pop would land on
    // instead.
    items.value = [
      _row('row-h', 'Azul', game: 'h'),
      _stack('stack-g', 'Wingspan copies'),
    ];
    await tester.pump();
    items.value = [
      _stack('stack-h', 'Azul copies', game: 'h'),
      _stack('stack-g', 'Wingspan copies'),
    ];
    await tester.pump();

    Navigator.of(above).pop();
    await tester.pumpAndSettle();

    expect(control(tester, 'Wingspan copies').hasPrimaryFocus, isTrue);
  });

  testWidgets('leaves focus the user has moved since the pop', (tester) async {
    await show(tester, [_line('a'), _row('row-g', 'Wingspan')]);
    await focus(tester, 'Wingspan');

    late BuildContext above;
    Navigator.of(pageContext(tester)).push(
      MaterialPageRoute<void>(
        builder: (context) {
          above = context;
          return const Text('above');
        },
      ),
    );
    await tester.pumpAndSettle();
    items.value = [_line('a'), _stack('stack-g', 'Wingspan copies')];
    await tester.pump();

    Navigator.of(above).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // The user moves focus while the page above is still leaving.
    elsewhere.requestFocus();
    await tester.pumpAndSettle();

    expect(find.text('above'), findsNothing);
    expect(elsewhere.hasPrimaryFocus, isTrue);
  });

  group("hands a pop-up's restore to the replacement", () {
    for (final escape in [false, true]) {
      testWidgets(escape ? 'closed by Escape' : 'closed by Navigator.pop', (
        tester,
      ) async {
        await show(tester, [_line('a'), _row('row-g', 'Wingspan')]);
        await focus(tester, 'Wingspan');

        late BuildContext dialog;
        unawaited(
          showDialog<void>(
            context: pageContext(tester),
            builder: (context) {
              dialog = context;
              return const AlertDialog(content: Text('picker'));
            },
          ),
        );
        await tester.pumpAndSettle();

        items.value = [_line('a'), _stack('stack-g', 'Wingspan copies')];
        await tester.pump();

        if (escape) {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        } else {
          Navigator.of(dialog).pop();
        }
        await tester.pumpAndSettle();

        expect(find.text('picker'), findsNothing);
        expect(control(tester, 'Wingspan copies').hasPrimaryFocus, isTrue);
      });
    }
  });

  group('drops a pending hand-off when no replacement arrives', () {
    for (final popUp in [false, true]) {
      testWidgets(popUp ? 'under a pop-up' : 'under a page', (tester) async {
        await show(tester, [_line('a'), _row('row-g', 'Wingspan')]);
        await focus(tester, 'Wingspan');

        Future<void> openAndClose({bool gameLeaves = false}) async {
          late BuildContext above;
          Widget build(BuildContext context) {
            above = context;
            return const Text('above');
          }

          unawaited(
            popUp
                ? showDialog<void>(context: pageContext(tester), builder: build)
                : Navigator.of(pageContext(tester))
                      .push(MaterialPageRoute<void>(builder: build)),
          );
          await tester.pumpAndSettle();
          if (gameLeaves) {
            // The game leaves while it is covered, with no other form.
            items.value = [_line('a')];
            await tester.pump();
          }
          Navigator.of(above).pop();
          await tester.pumpAndSettle();
        }

        await openAndClose(gameLeaves: true);
        // The pop gives focus to what the page focused before.
        expect(other.hasPrimaryFocus, isTrue);

        // The game comes back too late to be handed anything, by this pop
        // or the next.
        items.value = [_line('a'), _stack('stack-g', 'Wingspan copies')];
        await tester.pumpAndSettle();
        expect(other.hasPrimaryFocus, isTrue);
        await openAndClose();

        expect(other.hasPrimaryFocus, isTrue);
        expect(control(tester, 'Wingspan copies').hasFocus, isFalse);
      });
    }
  });

  group('a scroll-out (#819)', () {
    late ScrollController controller;

    setUp(() => controller = ScrollController());
    tearDown(() => controller.dispose());

    /// Wingspan under the base game a, at the top, and under b, at the end:
    /// more than a screen and the list's cache apart.
    List<_Item> twoPlaces() => [
      _line('a'),
      _row('row-g-a', 'Wingspan under a', place: 'a'),
      for (var i = 0; i < 40; i++) _line('line $i'),
      _line('b'),
      _row('row-g-b', 'Wingspan under b', place: 'b'),
    ];

    /// Jumps the page to its end, where Wingspan under b is built and
    /// Wingspan under a is out of the list's cache.
    Future<void> scrollOut(WidgetTester tester) async {
      expect(find.text('Wingspan under b', skipOffstage: false), findsNothing);
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.text('Wingspan under a', skipOffstage: false), findsNothing);
      expect(find.text('Wingspan under b'), findsOneWidget);
    }

    testWidgets('a focused item scrolled out of the cache while its game is '
        'still shown hands nothing on', (tester) async {
      await show(tester, twoPlaces(), isShown: shown, controller: controller);
      await focus(tester, 'Wingspan under a');

      await scrollOut(tester);

      expect(control(tester, 'Wingspan under b').hasFocus, isFalse);
    });

    testWidgets('without isShown, a scroll-out still hands focus to the other '
        'copy', (tester) async {
      await show(tester, twoPlaces(), controller: controller);
      await focus(tester, 'Wingspan under a');

      await scrollOut(tester);

      expect(control(tester, 'Wingspan under b').hasPrimaryFocus, isTrue);
    });

    // Measured, for the scope's doc: the framework's choice.
    group('where focus goes on a scroll-out', () {
      testWidgets('to the control the page focused most recently that is '
          'still built, even off screen', (tester) async {
        await show(tester, twoPlaces(), isShown: shown, controller: controller);
        await focus(tester, 'Wingspan under a');

        await scrollOut(tester);

        // The button above the list, off screen at the page's top. A button
        // doesn't scroll itself into view, and the scope scrolls nothing.
        expect(FocusManager.instance.primaryFocus, other);
        expect(controller.offset, controller.position.maxScrollExtent);
      });

      testWidgets('to the page, when it focused nothing else before', (
        tester,
      ) async {
        await show(tester, twoPlaces(), isShown: shown, controller: controller);
        final page = FocusScope.of(pageContext(tester));
        control(tester, 'Wingspan under a').requestFocus();
        await tester.pump();

        await scrollOut(tester);

        expect(FocusManager.instance.primaryFocus, page);
      });
    });

    testWidgets('an item whose place has left the list hands focus to the '
        'copy elsewhere', (tester) async {
      await show(tester, [
        _line('p2'),
        _row('row-g-p2', 'Wingspan under p2', place: 'p2'),
        _line('p1'),
        _row('row-g-p1', 'Wingspan under p1', place: 'p1'),
      ], isShown: shown);
      await focus(tester, 'Wingspan under p1');

      // The base game p1 has gone, and the copy under it with it.
      items.value = [
        _line('p2'),
        _row('row-g-p2', 'Wingspan under p2', place: 'p2'),
      ];
      await tester.pump();

      expect(control(tester, 'Wingspan under p2').hasPrimaryFocus, isTrue);
    });

    // A replacement in the game's place, where the game is still shown, and
    // a scroll-out look the same as the item leaves. Only the replacement is
    // built by the frame's end. A game that leaves its place for another
    // hands focus on as before.
    group('the replacement still takes focus', () {
      final cases = <(String, List<_Item>, String, List<_Item>, String)>[
        (
          'in its place at top level',
          [_line('a'), _row('row-g', 'Wingspan')],
          'Wingspan',
          [_line('a'), _stack('stack-g', 'Wingspan copies')],
          'Wingspan copies',
        ),
        (
          'in its place under its base game',
          [_line('p'), _row('row-g-p', 'Wingspan', place: 'p')],
          'Wingspan',
          [_line('p'), _stack('stack-g-p', 'Wingspan copies', place: 'p')],
          'Wingspan copies',
        ),
        (
          'in its place, with a copy in another place built first',
          [
            _line('p2'),
            _row('row-g-p2', 'Wingspan under p2', place: 'p2'),
            _line('p1'),
            _row('row-g-p1', 'Wingspan under p1', place: 'p1'),
          ],
          'Wingspan under p1',
          [
            _line('p2'),
            _stack('stack-g-p2', 'Wingspan copies under p2', place: 'p2'),
            _line('p1'),
            _stack('stack-g-p1', 'Wingspan copies under p1', place: 'p1'),
          ],
          'Wingspan copies under p1',
        ),
        (
          'moving from top level to under its base game',
          [_line('a'), _line('b'), _row('row-g', 'Wingspan')],
          'Wingspan',
          [
            _line('a'),
            _row('nested-g', 'Wingspan nested', place: 'a'),
            _line('b'),
          ],
          'Wingspan nested',
        ),
      ];
      for (final (name, before, focused, after, replacement) in cases) {
        testWidgets(name, (tester) async {
          await show(tester, before, isShown: shown);
          await focus(tester, focused);

          items.value = after;
          await tester.pump();

          expect(control(tester, replacement).hasPrimaryFocus, isTrue);
          await tester.pumpAndSettle();
          expect(control(tester, replacement).hasPrimaryFocus, isTrue);
        });
      }
    });

    for (final lookup in [true, false]) {
      testWidgets(
        lookup
            ? 'a game moved past the cache under a pop-up is left to the '
                  'framework by the pop'
            : 'without isShown, a game moved past the cache under a pop-up '
                  'gives the pop to the other copy',
        (tester) async {
          await show(tester, [
            _line('b'),
            _row('row-g-b', 'Wingspan under b', place: 'b'),
            _line('a'),
            _row('row-g-a', 'Wingspan under a', place: 'a'),
          ], isShown: lookup ? shown : null);
          await focus(tester, 'Wingspan under a');
          late BuildContext dialog;
          unawaited(
            showDialog<void>(
              context: pageContext(tester),
              builder: (context) {
                dialog = context;
                return const AlertDialog(content: Text('picker'));
              },
            ),
          );
          await tester.pumpAndSettle();

          // A sync puts games above the copy under a, which moves past the
          // list's cache, still in its place.
          items.value = [
            _line('b'),
            _row('row-g-b', 'Wingspan under b', place: 'b'),
            for (var i = 0; i < 40; i++) _line('line $i'),
            _line('a'),
            _row('row-g-a', 'Wingspan under a', place: 'a'),
          ];
          await tester.pump();
          expect(
            find.text('Wingspan under a', skipOffstage: false),
            findsNothing,
          );

          Navigator.of(dialog).pop();
          await tester.pumpAndSettle();

          expect(find.text('picker'), findsNothing);
          expect(
            control(tester, 'Wingspan under b').hasPrimaryFocus,
            !lookup,
          );
          if (lookup) expect(FocusManager.instance.primaryFocus, other);
        },
      );
    }
  });

  group('a sync while away (#813)', () {
    /// Covers the page with a page route, or a pop-up, and returns a context
    /// inside it to pop it from.
    Future<BuildContext> cover(
      WidgetTester tester, {
      bool popUp = false,
    }) async {
      late BuildContext above;
      Widget build(BuildContext context) {
        above = context;
        return const Text('above');
      }

      unawaited(
        popUp
            ? showDialog<void>(context: pageContext(tester), builder: build)
            : Navigator.of(
                pageContext(tester),
              ).push(MaterialPageRoute<void>(builder: build)),
      );
      await tester.pumpAndSettle();
      return above;
    }

    /// Wingspan, focused after other and then a retry, changes form under a
    /// covering route, so that the pop would put focus on the retry. Then
    /// the retry goes too, as a refresh banner's does once a sync succeeds,
    /// and the pop would put focus on other.
    Future<BuildContext> loseTheFallback(
      WidgetTester tester, {
      bool popUp = false,
    }) async {
      await show(tester, [_button('retry'), _row('row-g', 'Wingspan')]);
      // The page's history: other, then the retry, then Wingspan.
      other.requestFocus();
      await tester.pump();
      control(tester, 'retry').requestFocus();
      await tester.pump();
      control(tester, 'Wingspan').requestFocus();
      await tester.pump();
      final above = await cover(tester, popUp: popUp);

      items.value = [_button('retry'), _stack('stack-g', 'Wingspan copies')];
      await tester.pump();
      items.value = [_stack('stack-g', 'Wingspan copies')];
      await tester.pump();
      return above;
    }

    group('a noted fallback that leaves under the route still lets the '
        'replacement take the pop', () {
      for (final popUp in [false, true]) {
        testWidgets(popUp ? 'under a pop-up' : 'under a page', (tester) async {
          final above = await loseTheFallback(tester, popUp: popUp);

          Navigator.of(above).pop();
          await tester.pumpAndSettle();

          expect(find.text('above'), findsNothing);
          expect(control(tester, 'Wingspan copies').hasPrimaryFocus, isTrue);
        });
      }
    });

    group("focus the route's caller moves as the route closes stays where "
        'it is', () {
      for (final popUp in [false, true]) {
        testWidgets(popUp ? 'under a pop-up' : 'under a page', (tester) async {
          await show(tester, [_line('a'), _row('row-g', 'Wingspan')]);
          await focus(tester, 'Wingspan');

          late BuildContext above;
          Widget build(BuildContext context) {
            above = context;
            return const Text('above');
          }

          // The caller hands focus on once the route has closed, as a
          // filter pop-up's caller gives it to its Filters button.
          unawaited(
            (popUp
                    ? showDialog<void>(
                        context: pageContext(tester),
                        builder: build,
                      )
                    : Navigator.of(
                        pageContext(tester),
                      ).push(MaterialPageRoute<void>(builder: build)))
                .then((_) => elsewhere.requestFocus()),
          );
          await tester.pumpAndSettle();
          // The pop would put focus on other now.
          items.value = [_line('a'), _stack('stack-g', 'Wingspan copies')];
          await tester.pump();

          Navigator.of(above).pop();
          await tester.pumpAndSettle();

          expect(find.text('above'), findsNothing);
          expect(elsewhere.hasPrimaryFocus, isTrue);
          expect(control(tester, 'Wingspan copies').hasFocus, isFalse);
        });
      }
    });

    for (final popUp in [false, true]) {
      testWidgets('a noted fallback that leaves as the pop begins, with no '
          'frame between, still lets the replacement take the pop, under a '
          '${popUp ? 'pop-up' : 'page'}', (tester) async {
        await show(tester, [_button('retry'), _row('row-g', 'Wingspan')]);
        other.requestFocus();
        await tester.pump();
        control(tester, 'retry').requestFocus();
        await tester.pump();
        control(tester, 'Wingspan').requestFocus();
        await tester.pump();
        final above = await cover(tester, popUp: popUp);
        items.value = [_button('retry'), _stack('stack-g', 'Wingspan copies')];
        await tester.pump();

        items.value = [_stack('stack-g', 'Wingspan copies')];
        Navigator.of(above).pop();
        await tester.pumpAndSettle();

        expect(control(tester, 'Wingspan copies').hasPrimaryFocus, isTrue);
      });
    }

    for (final moves in [false, true]) {
      testWidgets(
        'a noted fallback that leaves under a second cover, opened '
        "during the first one's exit, "
        '${moves ? 'leaves the focus the caller moves' : 'hands on the pop'}',
        (
          tester,
        ) async {
          await show(tester, [_button('retry'), _row('row-g', 'Wingspan')]);
          other.requestFocus();
          await tester.pump();
          control(tester, 'retry').requestFocus();
          await tester.pump();
          control(tester, 'Wingspan').requestFocus();
          await tester.pump();
          final first = await cover(tester);
          items.value = [
            _button('retry'),
            _stack('stack-g', 'Wingspan copies'),
          ];
          await tester.pump();
          Navigator.of(first).pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(control(tester, 'retry').hasPrimaryFocus, isTrue);

          late BuildContext second;
          unawaited(
            Navigator.of(pageContext(tester))
                .push(
                  MaterialPageRoute<void>(
                    builder: (context) {
                      second = context;
                      return const Text('second');
                    },
                  ),
                )
                .then((_) {
                  if (moves) elsewhere.requestFocus();
                }),
          );
          await tester.pumpAndSettle();
          items.value = [_stack('stack-g', 'Wingspan copies')];
          await tester.pump();
          Navigator.of(second).pop();
          await tester.pumpAndSettle();

          expect(elsewhere.hasPrimaryFocus, moves);
          expect(control(tester, 'Wingspan copies').hasPrimaryFocus, !moves);
        },
      );
    }

    testWidgets('focus the user moves during the exit stays where it is', (
      tester,
    ) async {
      final above = await loseTheFallback(tester);

      Navigator.of(above).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // The pop has put focus on other, and the user tabs on while the page
      // above is still leaving.
      expect(find.text('above'), findsOneWidget);
      expect(other.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();

      expect(find.text('above'), findsNothing);
      expect(elsewhere.hasPrimaryFocus, isTrue);
      expect(control(tester, 'Wingspan copies').hasFocus, isFalse);
    });

    /// Wingspan, focused after other and then a retry, changes form under a
    /// covering page, and the pop begins, putting focus on the retry. The
    /// page above is still leaving.
    Future<void> popOntoTheFallback(WidgetTester tester) async {
      await show(tester, [_button('retry'), _row('row-g', 'Wingspan')]);
      other.requestFocus();
      await tester.pump();
      control(tester, 'retry').requestFocus();
      await tester.pump();
      control(tester, 'Wingspan').requestFocus();
      await tester.pump();
      final above = await cover(tester);
      items.value = [_button('retry'), _stack('stack-g', 'Wingspan copies')];
      await tester.pump();

      Navigator.of(above).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('above'), findsOneWidget);
      expect(control(tester, 'retry').hasPrimaryFocus, isTrue);
    }

    testWidgets('a noted fallback that leaves during the exit still lets the '
        'replacement take the pop', (tester) async {
      await popOntoTheFallback(tester);

      // The retry goes while the page above leaves, and the framework puts
      // its focus on other.
      items.value = [_stack('stack-g', 'Wingspan copies')];
      await tester.pump();
      expect(other.hasPrimaryFocus, isTrue);
      await tester.pumpAndSettle();

      expect(find.text('above'), findsNothing);
      expect(control(tester, 'Wingspan copies').hasPrimaryFocus, isTrue);
    });

    testWidgets('focus the user moves during the exit stays where it is when '
        'the noted fallback leaves after', (tester) async {
      await popOntoTheFallback(tester);

      // The user tabs on from the retry, which then goes.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final moved = FocusManager.instance.primaryFocus;
      expect(moved, isNot(control(tester, 'retry')));
      items.value = [_stack('stack-g', 'Wingspan copies')];
      await tester.pumpAndSettle();

      expect(find.text('above'), findsNothing);
      expect(FocusManager.instance.primaryFocus, moved);
    });

    group('a focused game that folds into another item gives focus to that '
        "item's folded control", () {
      // Wingspan's base game arrives, an item of two controls that folds
      // Wingspan away, as a base game's cover does with its strip folded.
      final before = [_line('a'), _row('row-g', 'Wingspan')];
      final after = [
        _line('a'),
        _laidOut('laid-b', 'Base', game: 'b', folded: {'g'}),
      ];

      testWidgets('at once', (tester) async {
        await show(tester, before, isShown: shown);
        await focus(tester, 'Wingspan');

        items.value = after;
        await tester.pumpAndSettle();

        expect(find.text('Wingspan'), findsNothing);
        expect(control(tester, 'Base badge').hasPrimaryFocus, isTrue);
      });

      testWidgets('after a pop, when it folds away under a covering route', (
        tester,
      ) async {
        await show(tester, before, isShown: shown);
        await focus(tester, 'Wingspan');
        final above = await cover(tester);

        items.value = after;
        await tester.pump();
        Navigator.of(above).pop();
        await tester.pumpAndSettle();

        expect(find.text('above'), findsNothing);
        expect(control(tester, 'Base badge').hasPrimaryFocus, isTrue);
      });
    });

    testWidgets('a game still shown in its place gets nothing from an item '
        'that folds it', (tester) async {
      // A standalone expansion's own cover at top level, and its base
      // game's cover, which folds it away in its strip too: the cover
      // scrolls out of the cache, its game still in its place.
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await show(
        tester,
        [
          _row('row-g', 'Wingspan'),
          for (var i = 0; i < 40; i++) _line('line $i'),
          _laidOut('laid-b', 'Base', game: 'b', folded: {'g'}),
        ],
        isShown: shown,
        controller: controller,
      );
      await focus(tester, 'Wingspan');

      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();

      expect(find.text('Wingspan', skipOffstage: false), findsNothing);
      expect(find.text('Base badge'), findsOneWidget);
      expect(control(tester, 'Base badge').hasFocus, isFalse);
      expect(FocusManager.instance.primaryFocus, other);
    });

    testWidgets('focus the user moves during the exit stays where it is, '
        'when the game has folded away under the route', (tester) async {
      await show(tester, [
        _line('a'),
        _row('row-g', 'Wingspan'),
      ], isShown: shown);
      await focus(tester, 'Wingspan');
      final above = await cover(tester);
      items.value = [
        _line('a'),
        _laidOut('laid-b', 'Base', game: 'b', folded: {'g'}),
      ];
      await tester.pump();

      Navigator.of(above).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // The pop has put focus on other, and the user tabs on while the page
      // above is still leaving.
      expect(find.text('above'), findsOneWidget);
      expect(other.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();

      expect(find.text('above'), findsNothing);
      expect(elsewhere.hasPrimaryFocus, isTrue);
      expect(control(tester, 'Base badge').hasFocus, isFalse);
    });

    group('a focused game whose place folds away gives focus to the item '
        'that folds it', () {
      // Wingspan in b's strip, which b's cover unfolds, as a screen reader's
      // Hide expansions on b's cover folds it while Wingspan's cover holds
      // focus.
      final open = [
        _laidOut('laid-b', 'Base', game: 'b', foldedPlace: 'strip:b'),
        _row('row-g', 'Wingspan', place: 'strip:b'),
        _line('c'),
      ];
      final folded = [
        _laidOut(
          'laid-b',
          'Base',
          game: 'b',
          folded: {'g'},
          foldedPlace: 'strip:b',
        ),
        _line('c'),
      ];

      /// The screen's lookup, which counts a strip's games whether it is
      /// open or folded, as it can't see which: Wingspan is shown in b's
      /// strip while b is.
      bool everyStrip(Object identity, Object? place) =>
          shown(identity, place) ||
          (identity == 'g' &&
              place == 'strip:b' &&
              items.value.any((item) => item.game == 'b'));

      testWidgets('at once', (tester) async {
        await show(tester, open, isShown: everyStrip);
        await focus(tester, 'Wingspan');

        items.value = folded;
        await tester.pump();
        expect(find.text('Wingspan'), findsNothing);
        expect(everyStrip('g', 'strip:b'), isTrue);
        await tester.pumpAndSettle();

        expect(control(tester, 'Base badge').hasPrimaryFocus, isTrue);
      });

      testWidgets('after a pop, when it folds under a covering route', (
        tester,
      ) async {
        await show(tester, open, isShown: everyStrip);
        await focus(tester, 'Wingspan');
        final above = await cover(tester);

        items.value = folded;
        await tester.pump();
        Navigator.of(above).pop();
        await tester.pumpAndSettle();

        expect(find.text('above'), findsNothing);
        expect(control(tester, 'Base badge').hasPrimaryFocus, isTrue);
      });
    });

    testWidgets('a focused item scrolled out of an open place hands nothing '
        'on to the item that unfolds it', (tester) async {
      // b's cover unfolds Wingspan's place, so it folds nothing, and
      // Wingspan's item scrolls out of the cache, still in its place.
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await show(
        tester,
        [
          _row('row-g', 'Wingspan', place: 'strip:b'),
          for (var i = 0; i < 40; i++) _line('line $i'),
          _laidOut('laid-b', 'Base', game: 'b', foldedPlace: 'strip:b'),
        ],
        isShown: shown,
        controller: controller,
      );
      await focus(tester, 'Wingspan');

      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();

      expect(find.text('Wingspan', skipOffstage: false), findsNothing);
      expect(find.text('Base badge'), findsOneWidget);
      expect(control(tester, 'Base badge').hasFocus, isFalse);
      expect(FocusManager.instance.primaryFocus, other);
    });
  });

  // A navigation shell's page: on a navigator nested in a route of another,
  // below the root one, which the app's pop-ups go on (#1012). The page's own
  // route stays current under those, and the outer one says they cover it.
  group('a page on a nested navigator (#1012)', () {
    /// Counted up to build the hosts of the nested navigators again, as a
    /// shell is at every navigation inside it.
    late ValueNotifier<int> hosts;

    setUp(() => hosts = ValueNotifier(0));
    tearDown(() => hosts.dispose());

    Future<void> pumpHome(WidgetTester tester, Widget home) =>
        tester.pumpWidget(
          MaterialApp(
            theme: BgeTheme.light().copyWith(platform: defaultTargetPlatform),
            home: home,
          ),
        );

    /// Covers the page, and returns a context inside the cover to pop it
    /// from. [from] is the page's, unless a cover opens it, and [onClosed]
    /// runs as it closes.
    Future<BuildContext> coverWith(
      WidgetTester tester,
      _Cover cover, {
      BuildContext? from,
      VoidCallback? onClosed,
    }) => coverNestedPage(
      tester,
      cover,
      page: from ?? pageContext(tester),
      onClosed: onClosed,
    );

    void pop(BuildContext above) => Navigator.of(above).pop();

    /// Every node focus comes to from now on, in turn.
    List<FocusNode?> watchFocus() {
      final seen = <FocusNode?>[];
      void onMoved() => seen.add(FocusManager.instance.primaryFocus);
      FocusManager.instance.addListener(onMoved);
      addTearDown(() => FocusManager.instance.removeListener(onMoved));
      return seen;
    }

    // One navigator below the root one, and two, as the app's pages are: each
    // of its two shells has one.
    for (final deep in [false, true]) {
      group(deep ? 'two deep' : 'one deep', () {
        Widget hosted(Widget page) =>
            onNestedNavigator(page, deep: deep, rebuild: hosts);

        Future<void> showNested(WidgetTester tester, List<_Item> initial) {
          items.value = initial;
          return pumpHome(tester, hosted(page(isShown: shown)));
        }

        for (final cover in _Cover.values) {
          group('under a ${cover.label}', () {
            testWidgets("hands the pop's restore to the replacement", (
              tester,
            ) async {
              await showNested(tester, [_line('a'), _row('row-g', 'Wingspan')]);
              await focus(tester, 'Wingspan');
              final above = await coverWith(tester, cover);

              items.value = [_line('a'), _stack('stack-g', 'Wingspan copies')];
              await tester.pump();
              final seen = watchFocus();
              pop(above);
              await tester.pumpAndSettle();

              expect(find.text('above'), findsNothing);
              final replacement = control(tester, 'Wingspan copies');
              expect(replacement.hasPrimaryFocus, isTrue);
              expect(seen.where((node) => node == replacement), hasLength(1));
            });

            testWidgets('a noted fallback that leaves too still lets the '
                'replacement take the pop', (tester) async {
              await showNested(tester, [
                _button('retry'),
                _row('row-g', 'Wingspan'),
              ]);
              // The page's history: other, then the retry, then Wingspan.
              other.requestFocus();
              await tester.pump();
              control(tester, 'retry').requestFocus();
              await tester.pump();
              control(tester, 'Wingspan').requestFocus();
              await tester.pump();
              final above = await coverWith(tester, cover);

              items.value = [
                _button('retry'),
                _stack('stack-g', 'Wingspan copies'),
              ];
              await tester.pump();
              items.value = [_stack('stack-g', 'Wingspan copies')];
              await tester.pump();
              pop(above);
              await tester.pumpAndSettle();

              expect(find.text('above'), findsNothing);
              expect(
                control(tester, 'Wingspan copies').hasPrimaryFocus,
                isTrue,
              );
            });

            testWidgets('a game that folds away gives focus to the folded '
                'control of the item that folds it', (tester) async {
              await showNested(tester, [_line('a'), _row('row-g', 'Wingspan')]);
              await focus(tester, 'Wingspan');
              final above = await coverWith(tester, cover);

              items.value = [
                _line('a'),
                _laidOut('laid-b', 'Base', game: 'b', folded: {'g'}),
              ];
              await tester.pump();
              pop(above);
              await tester.pumpAndSettle();

              expect(find.text('above'), findsNothing);
              expect(control(tester, 'Base badge').hasPrimaryFocus, isTrue);
            });

            testWidgets('a badge that goes gives the pop to its cover (#813)', (
              tester,
            ) async {
              final badge = ValueNotifier<BgeCoverExpansions?>(
                BgeCoverExpansions(
                  count: 2,
                  expanded: false,
                  onToggle: () {},
                  label: 'Azul expansions, 2',
                  showLabel: 'Show expansions',
                  hideLabel: 'Hide expansions',
                ),
              );
              addTearDown(badge.dispose);
              await pumpHome(
                tester,
                hosted(
                  Scaffold(
                    body: Column(
                      children: [
                        TextButton(
                          focusNode: other,
                          onPressed: () {},
                          child: const Text('other'),
                        ),
                        BgeFocusHandoffScope(
                          child: BgeFocusHandoff(
                            identity: 'azul',
                            child: ValueListenableBuilder(
                              valueListenable: badge,
                              builder: (_, badge, _) => BgeCoverTile(
                                label: 'Azul',
                                onTap: () {},
                                expansions: badge,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
              await tester.pumpAndSettle();
              other.requestFocus();
              await tester.pump();
              Focus.of(
                tester.element(
                  find.descendant(
                    of: find.byKey(BgeCoverTile.expansionsBadgeKey),
                    matching: find.byType(Icon),
                  ),
                ),
              ).requestFocus();
              await tester.pump();
              expect(
                _focusIsWithin(
                  tester,
                  find.byKey(BgeCoverTile.expansionsBadgeKey),
                ),
                isTrue,
              );
              final above = await coverWith(tester, cover);

              badge.value = null;
              await tester.pump();
              pop(above);
              await tester.pumpAndSettle();

              expect(find.text('above'), findsNothing);
              expect(find.byKey(BgeCoverTile.expansionsBadgeKey), findsNothing);
              expect(_focusIsWithin(tester, find.byType(BgeCoverTile)), isTrue);
            });

            testWidgets(
              'focus the opener moves as it closes stays where it is',
              (
                tester,
              ) async {
                await showNested(tester, [
                  _line('a'),
                  _row('row-g', 'Wingspan'),
                ]);
                await focus(tester, 'Wingspan');
                final above = await coverWith(
                  tester,
                  cover,
                  onClosed: elsewhere.requestFocus,
                );

                items.value = [
                  _line('a'),
                  _stack('stack-g', 'Wingspan copies'),
                ];
                await tester.pump();
                pop(above);
                await tester.pumpAndSettle();

                expect(find.text('above'), findsNothing);
                expect(elsewhere.hasPrimaryFocus, isTrue);
                expect(control(tester, 'Wingspan copies').hasFocus, isFalse);
              },
            );

            testWidgets('focus the opener moves as it closes stays where it '
                'is, though the noted fallback left under it', (tester) async {
              await showNested(tester, [
                _button('retry'),
                _row('row-g', 'Wingspan'),
              ]);
              // The page's history: other, then the retry, then Wingspan.
              other.requestFocus();
              await tester.pump();
              control(tester, 'retry').requestFocus();
              await tester.pump();
              control(tester, 'Wingspan').requestFocus();
              await tester.pump();
              final above = await coverWith(
                tester,
                cover,
                onClosed: elsewhere.requestFocus,
              );

              items.value = [
                _button('retry'),
                _stack('stack-g', 'Wingspan copies'),
              ];
              await tester.pump();
              items.value = [_stack('stack-g', 'Wingspan copies')];
              await tester.pump();
              pop(above);
              await tester.pumpAndSettle();

              expect(find.text('above'), findsNothing);
              expect(elsewhere.hasPrimaryFocus, isTrue);
              expect(control(tester, 'Wingspan copies').hasFocus, isFalse);
            });
          });
        }

        // A row moved under a GlobalKey leaves its place and comes back, with
        // its controls, in one frame.
        for (final cover in _Cover.values) {
          group('a row that moves under a ${cover.label}', () {
            /// The row's place, or null once another form of it is built, and
            /// whether the other game has changed form.
            late ValueNotifier<({int? place, bool changed})> list;
            late List<FocusNode> controls;

            setUp(() {
              list = ValueNotifier((place: 0, changed: false));
              controls = [
                for (var i = 0; i < 3; i++) FocusNode(debugLabel: 'c$i'),
              ];
            });
            tearDown(() {
              list.dispose();
              for (final control in controls) {
                control.dispose();
              }
            });

            /// Two places, with the row in the first, and another game's
            /// item. The first of the row's three controls is disabled once
            /// it has moved.
            ///
            /// The row's second control is focused, and the page covered.
            /// Returns a context inside the cover, to pop it from.
            Future<BuildContext> showAndCover(WidgetTester tester) async {
              final rowKey = GlobalKey();
              Widget button(
                String label, {
                FocusNode? node,
                bool enabled = true,
              }) => TextButton(
                focusNode: node,
                onPressed: enabled ? () {} : null,
                child: Text(label),
              );
              await pumpHome(
                tester,
                hosted(
                  Scaffold(
                    body: BgeFocusHandoffScope(
                      child: ValueListenableBuilder(
                        valueListenable: list,
                        builder: (_, now, _) {
                          final row = BgeFocusHandoff(
                            key: rowKey,
                            identity: 'g',
                            child: Row(
                              children: [
                                for (final (i, node) in controls.indexed)
                                  button(
                                    'c$i',
                                    node: node,
                                    enabled: i > 0 || now.place == 0,
                                  ),
                              ],
                            ),
                          );
                          return Column(
                            children: [
                              button('other', node: other),
                              SizedBox(child: now.place == 0 ? row : null),
                              SizedBox(child: now.place == 1 ? row : null),
                              if (now.place == null)
                                BgeFocusHandoff(
                                  identity: 'g',
                                  child: Row(
                                    children: [
                                      button('first form'),
                                      button('second form'),
                                    ],
                                  ),
                                ),
                              BgeFocusHandoff(
                                key: ValueKey(now.changed),
                                identity: 'h',
                                child: button(now.changed ? 'h copies' : 'h'),
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ),
              );
              other.requestFocus();
              await tester.pump();
              controls[1].requestFocus();
              await tester.pump();
              return coverWith(tester, cover);
            }

            testWidgets('keeps the focus on its own control, though one '
                'before it was disabled', (tester) async {
              final above = await showAndCover(tester);

              list.value = (place: 1, changed: false);
              await tester.pump();
              pop(above);
              await tester.pumpAndSettle();

              expect(find.text('above'), findsNothing);
              expect(controls[1].hasPrimaryFocus, isTrue);
            });

            testWidgets('and is replaced later hands the focus on from where '
                'it was by then', (tester) async {
              final above = await showAndCover(tester);

              list.value = (place: 1, changed: false);
              await tester.pump();
              // Its first control can't take the focus now, so the second
              // is the first of those that can.
              list.value = (place: null, changed: false);
              await tester.pump();
              pop(above);
              await tester.pumpAndSettle();

              expect(control(tester, 'first form').hasPrimaryFocus, isTrue);
            });

            testWidgets('still gives the pop to the game it comes before in '
                "the page's history", (tester) async {
              final above = await showAndCover(tester);
              Navigator.of(above).pop();
              await tester.pumpAndSettle();
              control(tester, 'h').requestFocus();
              await tester.pump();
              final again = await coverWith(tester, cover);

              list.value = (place: 0, changed: true);
              await tester.pump();
              list.value = (place: 1, changed: true);
              await tester.pump();
              pop(again);
              await tester.pumpAndSettle();

              expect(control(tester, 'h copies').hasPrimaryFocus, isTrue);
            });
          });
        }

        for (final cover in [_Cover.rootPage, _Cover.nestedPage]) {
          testWidgets(
            'waits out the exit of a ${cover.label}, and leaves focus '
            'the user moves during it',
            (tester) async {
              await showNested(tester, [_line('a'), _row('row-g', 'Wingspan')]);
              await focus(tester, 'Wingspan');
              final above = await coverWith(tester, cover);
              items.value = [_line('a'), _stack('stack-g', 'Wingspan copies')];
              await tester.pump();

              pop(above);
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 50));
              expect(find.text('above'), findsOneWidget);
              expect(other.hasPrimaryFocus, isTrue);
              elsewhere.requestFocus();
              await tester.pumpAndSettle();

              expect(find.text('above'), findsNothing);
              expect(elsewhere.hasPrimaryFocus, isTrue);
            },
          );
        }

        testWidgets(
          'hands focus on once, after the last of a dialog over a root '
          'pop-up and the pop-up',
          (tester) async {
            await showNested(tester, [_line('a'), _row('row-g', 'Wingspan')]);
            await focus(tester, 'Wingspan');
            final popUp = await coverWith(tester, _Cover.rootPopUp);
            late BuildContext dialog;
            unawaited(
              showDialog<void>(
                context: popUp,
                builder: (context) {
                  dialog = context;
                  return const Text('dialog');
                },
              ),
            );
            await tester.pumpAndSettle();
            items.value = [_line('a'), _stack('stack-g', 'Wingspan copies')];
            await tester.pump();
            final seen = watchFocus();

            pop(dialog);
            await tester.pumpAndSettle();
            expect(find.text('dialog'), findsNothing);
            expect(find.text('above'), findsOneWidget);
            final replacement = control(tester, 'Wingspan copies');
            expect(replacement.hasFocus, isFalse);
            // Where the pop-up's own pop would still put focus.
            expect(FocusScope.of(pageContext(tester)).focusedChild, other);

            pop(popUp);
            await tester.pumpAndSettle();
            expect(find.text('above'), findsNothing);
            expect(replacement.hasPrimaryFocus, isTrue);
            expect(seen.where((node) => node == replacement), hasLength(1));
          },
        );

        // As a page is opened from a quick look: beneath the pop-up, which
        // goes once the page has arrived.
        for (final underPopUp in [true, false]) {
          testWidgets(
            'hands focus on once a page opened from a root pop-up has gone, '
            "the game's item replaced under the "
            '${underPopUp ? 'pop-up' : 'page'}',
            (tester) async {
              await showNested(tester, [_line('a'), _row('row-g', 'Wingspan')]);
              await focus(tester, 'Wingspan');
              final popUp = await coverWith(tester, _Cover.rootPopUp);
              final replaced = [
                _line('a'),
                _stack('stack-g', 'Wingspan copies'),
              ];
              if (underPopUp) {
                items.value = replaced;
                await tester.pump();
              }
              final seen = watchFocus();
              final detail = await coverWith(tester, _Cover.nestedPage);
              expect(popUp.mounted, isFalse);
              expect(find.text('above', skipOffstage: false), findsOneWidget);
              if (!underPopUp) {
                items.value = replaced;
                await tester.pump();
              }
              expect(other.hasFocus, isFalse);

              pop(detail);
              await tester.pumpAndSettle();

              expect(find.text('above'), findsNothing);
              final replacement = control(tester, 'Wingspan copies');
              expect(replacement.hasPrimaryFocus, isTrue);
              expect(seen.where((node) => node == replacement), hasLength(1));
            },
          );
        }

        // A cover on each navigator, the root one's above, closed in turn.
        for (final nested in [_Cover.nestedDialog, _Cover.nestedPage]) {
          for (final rootFirst in [true, false]) {
            testWidgets('hands focus on once, after the last of a root pop-up '
                'over a ${nested.label}, '
                '${rootFirst ? 'the pop-up' : 'the other'} closed first', (
              tester,
            ) async {
              await showNested(tester, [_line('a'), _row('row-g', 'Wingspan')]);
              await focus(tester, 'Wingspan');
              final under = await coverWith(tester, nested);
              final popUp = await coverWith(
                tester,
                _Cover.rootPopUp,
                from: under,
              );
              items.value = [_line('a'), _stack('stack-g', 'Wingspan copies')];
              await tester.pump();
              final seen = watchFocus();

              final (first, last) = rootFirst ? (popUp, under) : (under, popUp);
              pop(first);
              await tester.pumpAndSettle();
              expect(find.text('above', skipOffstage: false), findsOneWidget);
              expect(other.hasFocus, isFalse);

              pop(last);
              await tester.pumpAndSettle();
              expect(find.text('above'), findsNothing);
              final replacement = control(tester, 'Wingspan copies');
              expect(replacement.hasPrimaryFocus, isTrue);
              expect(seen.where((node) => node == replacement), hasLength(1));
            });
          }
        }

        // A page on each navigator, closed at once, their exits ending in turn.
        for (final rootLast in [true, false]) {
          testWidgets('hands focus on once the last of two pages has gone, the '
              '${rootLast ? 'root' : 'nested'} one', (tester) async {
            await showNested(tester, [_line('a'), _row('row-g', 'Wingspan')]);
            await focus(tester, 'Wingspan');
            final page = pageContext(tester);
            final nested = Navigator.of(page);
            final root = Navigator.of(page, rootNavigator: true);
            const slow = Duration(seconds: 2);
            for (final (navigator, text, isLast) in [
              (nested, 'nested page', !rootLast),
              (root, 'root page', rootLast),
            ]) {
              navigator.push(
                _PageRoute(
                  reverse: isLast ? slow : null,
                  builder: (_) => Text(text),
                ),
              );
              await tester.pumpAndSettle();
            }
            items.value = [_line('a'), _stack('stack-g', 'Wingspan copies')];
            await tester.pump();
            final seen = watchFocus();

            root.pop();
            nested.pop();
            // The nested page's exit starts once the root one's shows it.
            await tester.pump();
            await tester.pump();
            await tester.pump(slow ~/ 2);
            await tester.pump();
            // The first has gone, and the last hasn't.
            expect(
              find.text(rootLast ? 'nested page' : 'root page'),
              findsNothing,
            );
            expect(
              find.text(rootLast ? 'root page' : 'nested page'),
              findsOneWidget,
            );
            expect(other.hasPrimaryFocus, isTrue);

            await tester.pumpAndSettle();
            final replacement = control(tester, 'Wingspan copies');
            expect(replacement.hasPrimaryFocus, isTrue);
            expect(seen.where((node) => node == replacement), hasLength(1));
          });
        }

        for (final cover in [_Cover.rootPopUp, _Cover.nestedDialog]) {
          testWidgets(
            'a ${cover.label} that opens during the exit gives focus to '
            'the replacement as it closes',
            (tester) async {
              await showNested(tester, [_line('a'), _row('row-g', 'Wingspan')]);
              await focus(tester, 'Wingspan');
              final above = await coverWith(tester, _Cover.nestedPage);
              items.value = [_line('a'), _stack('stack-g', 'Wingspan copies')];
              await tester.pump();

              pop(above);
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 50));
              expect(find.text('above'), findsOneWidget);
              // The page above goes under the pop-up.
              final popUp = await coverWith(tester, cover);
              expect(find.text('above'), findsOneWidget);
              expect(control(tester, 'Wingspan copies').hasFocus, isFalse);

              pop(popUp);
              await tester.pumpAndSettle();
              expect(
                control(tester, 'Wingspan copies').hasPrimaryFocus,
                isTrue,
              );
            },
          );

          testWidgets(
            'a ${cover.label} that opens during the exit, from a game the '
            'user moved to, gives focus back to that game',
            (tester) async {
              await showNested(tester, [
                _row('row-g', 'Wingspan'),
                _row('row-h', 'Azul', game: 'h'),
              ]);
              await focus(tester, 'Wingspan');
              final above = await coverWith(tester, _Cover.nestedPage);
              items.value = [
                _stack('stack-g', 'Wingspan copies'),
                _row('row-h', 'Azul', game: 'h'),
              ];
              await tester.pump();

              pop(above);
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 50));
              expect(find.text('above'), findsOneWidget);
              control(tester, 'Azul').requestFocus();
              await tester.pump();
              final popUp = await coverWith(tester, cover);
              items.value = [
                _stack('stack-g', 'Wingspan copies'),
                _stack('stack-h', 'Azul copies', game: 'h'),
              ];
              await tester.pump();

              pop(popUp);
              await tester.pumpAndSettle();
              expect(control(tester, 'Azul copies').hasPrimaryFocus, isTrue);
            },
          );
        }

        for (final cover in [_Cover.rootPage, _Cover.nestedPage]) {
          testWidgets(
            'stops listening for the exit of a ${cover.label} when the '
            'list goes during it',
            (tester) async {
              final present = ValueNotifier(true);
              addTearDown(present.dispose);
              items.value = [_line('a'), _row('row-g', 'Wingspan')];
              await pumpHome(
                tester,
                hosted(
                  ValueListenableBuilder(
                    valueListenable: present,
                    builder: (_, present, _) => present
                        ? page(isShown: shown)
                        : const SizedBox.shrink(),
                  ),
                ),
              );
              await focus(tester, 'Wingspan');
              final above = await coverWith(tester, cover);
              items.value = [_line('a'), _stack('stack-g', 'Wingspan copies')];
              await tester.pump();

              pop(above);
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 50));
              expect(find.text('above'), findsOneWidget);
              // The scope is told nothing of what the hosts publish afresh.
              hosts.value++;
              await tester.pump();
              present.value = false;
              // A listener left behind would end the hand-off a second time,
              // which throws.
              await tester.pumpAndSettle();

              expect(find.text('above'), findsNothing);
              expect(tester.takeException(), isNull);
            },
          );
        }

        for (final cover in [_Cover.rootPage, _Cover.nestedPage]) {
          testWidgets('hands focus on once though the hosts are built again, '
              'under a ${cover.label} and during its exit', (tester) async {
            await showNested(tester, [_line('a'), _row('row-g', 'Wingspan')]);
            await focus(tester, 'Wingspan');
            hosts.value++;
            await tester.pump();
            final above = await coverWith(tester, cover);
            items.value = [_line('a'), _stack('stack-g', 'Wingspan copies')];
            hosts.value++;
            await tester.pump();
            final seen = watchFocus();

            pop(above);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 50));
            hosts.value++;
            await tester.pump();
            expect(find.text('above'), findsOneWidget);
            expect(other.hasPrimaryFocus, isTrue);
            await tester.pumpAndSettle();

            expect(find.text('above'), findsNothing);
            final replacement = control(tester, 'Wingspan copies');
            expect(replacement.hasPrimaryFocus, isTrue);
            expect(seen.where((node) => node == replacement), hasLength(1));
          });
        }
      });
    }

    testWidgets('hands focus on when the outer route stops being published '
        "during its cover's exit", (tester) async {
      final published = ValueNotifier(true);
      addTearDown(published.dispose);
      final shell = KeyedSubtree(
        key: GlobalKey(),
        child: onNavigator(page(isShown: shown)),
      );
      items.value = [_line('a'), _row('row-g', 'Wingspan')];
      await pumpHome(
        tester,
        ValueListenableBuilder(
          valueListenable: published,
          builder: (_, published, _) =>
              published ? BgeOuterRoute(child: shell) : shell,
        ),
      );

      await focus(tester, 'Wingspan');
      final above = await coverWith(tester, _Cover.rootPage);
      items.value = [_line('a'), _stack('stack-g', 'Wingspan copies')];
      await tester.pump();
      pop(above);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(other.hasPrimaryFocus, isTrue);
      published.value = false;
      await tester.pumpAndSettle();

      expect(control(tester, 'Wingspan copies').hasPrimaryFocus, isTrue);
    });

    testWidgets('follows the outer route when another is published above it', (
      tester,
    ) async {
      // A shell inside another, whose own route is published late.
      final published = ValueNotifier(false);
      addTearDown(published.dispose);
      final shell = KeyedSubtree(
        key: GlobalKey(),
        child: onNavigator(
          BgeOuterRoute(child: onNavigator(page(isShown: shown))),
        ),
      );
      items.value = [_line('a'), _row('row-g', 'Wingspan')];
      await pumpHome(
        tester,
        ValueListenableBuilder(
          valueListenable: published,
          builder: (_, published, _) =>
              published ? BgeOuterRoute(child: shell) : shell,
        ),
      );
      published.value = true;
      await tester.pump();

      await focus(tester, 'Wingspan');
      final above = await coverWith(tester, _Cover.rootPage);
      items.value = [_line('a'), _stack('stack-g', 'Wingspan copies')];
      await tester.pump();
      pop(above);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('above'), findsOneWidget);
      expect(other.hasPrimaryFocus, isTrue);
      await tester.pumpAndSettle();

      expect(control(tester, 'Wingspan copies').hasPrimaryFocus, isTrue);
    });
  });

  group('carries focus a mouse gave, hidden until a key press', () {
    /// The game's form: `stack`, a stack of two; `single` or `third`, one
    /// entry's cover, each under its own key; or null once it has gone.
    late ValueNotifier<String?> form;
    late TestGesture mouse;
    const away = Offset(700, 500);

    setUp(() => form = ValueNotifier('stack'));
    tearDown(() => form.dispose());

    /// The game's cover, a stack of two or one entry's, under the button
    /// above the list, which has had focus. [first] comes before it in the
    /// list.
    Future<void> showCover(WidgetTester tester, {Widget? first}) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: BgeTheme.light(),
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: TextButton(
                    focusNode: other,
                    onPressed: () {},
                    child: const Text('other'),
                  ),
                ),
                BgeFocusHandoffScope(
                  child: SliverMainAxisGroup(
                    slivers: [
                      if (first != null) SliverToBoxAdapter(child: first),
                      ValueListenableBuilder<String?>(
                        valueListenable: form,
                        builder: (_, form, _) => BgeKeyedSliverList<String>(
                          items: [?form],
                          keyOf: ValueKey.new,
                          itemBuilder: (_, form) => BgeFocusHandoff(
                            identity: 'g',
                            child: Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: BgeCoverTile(
                                label: form == 'stack'
                                    ? 'Azul, 2 copies'
                                    : 'Azul',
                                stackCount: form == 'stack' ? 2 : null,
                                onTap: () {},
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: away);
      addTearDown(mouse.removePointer);
      // So the page's focus history holds something besides the cover.
      other.requestFocus();
      await tester.pump();
    }

    Finder cover(String key) => find.byKey(ValueKey(key));

    /// Clicks the cover [key], then moves the mouse away, so no hover is
    /// drawn.
    Future<void> click(WidgetTester tester, String key) async {
      final at = tester.getCenter(
        find.descendant(of: cover(key), matching: find.byType(BgeCoverTile)),
      );
      await mouse.moveTo(at);
      await mouse.down(at);
      await tester.pump(const Duration(milliseconds: 50));
      await mouse.up();
      await mouse.moveTo(away);
      await tester.pumpAndSettle();
    }

    BgeFocusRing ring(WidgetTester tester, String key) =>
        tester.widget<BgeFocusRing>(
          find.descendant(of: cover(key), matching: find.byType(BgeFocusRing)),
        );

    /// Whether the cover [key]'s ink draws a tint: any of its features
    /// painted with some strength. Once settled, with the mouse away, only
    /// the focus highlight is left to paint.
    bool tinted(WidgetTester tester, String key) {
      var strength = 0.0;
      expect(
        tester.renderObject(
          find.descendant(of: cover(key), matching: find.byType(Material)),
        ),
        paints..everything((method, arguments) {
          for (final argument in arguments) {
            if (argument is Paint && argument.color.a > strength) {
              strength = argument.color.a;
            }
          }
          return true;
        }),
      );
      return strength > 0;
    }

    /// Whether the cover [key] has focus, and its ring and its ink's tint
    /// are drawn.
    ({bool focused, bool ringed, bool tinted}) state(
      WidgetTester tester,
      String key,
    ) {
      final box = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.descendant(
                of: cover(key),
                matching: find.byType(BgeFocusRing),
              ),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      return (
        focused: _focusIsWithin(tester, cover(key)),
        ringed: (box.decoration as BoxDecoration).border != null,
        tinted: tinted(tester, key),
      );
    }

    /// Tabs away from the cover [key] and back, as a keyboard user would.
    Future<void> tabAwayAndBack(WidgetTester tester, String key) async {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(state(tester, key).focused, isFalse);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
    }

    testWidgets('when the focused item changes form', (tester) async {
      await showCover(tester);
      await click(tester, 'stack');
      expect(state(tester, 'stack'), (
        focused: true,
        ringed: false,
        tinted: false,
      ));
      // A mouse leaves the highlight mode at the keyboard's on a desktop.
      expect(
        FocusManager.instance.highlightMode,
        FocusHighlightMode.traditional,
      );

      form.value = 'single';
      await tester.pumpAndSettle();

      expect(state(tester, 'single'), (
        focused: true,
        ringed: false,
        tinted: false,
      ));
      expect(ring(tester, 'single').suppressed, isTrue);

      // The ring comes back at the key press; the tint, as for any control,
      // from the control's next focus (`BgePointerFocus`).
      await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(state(tester, 'single').ringed, isTrue);
      await tabAwayAndBack(tester, 'single');

      expect(state(tester, 'single'), (
        focused: true,
        ringed: true,
        tinted: true,
      ));
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('leaves focus the user moves while the replacement rebuilds', (
      tester,
    ) async {
      await showCover(tester);
      await click(tester, 'stack');

      form.value = 'single';
      await tester.pump();
      // The replacement was built for keyboard focus, so focus waits a frame
      // on the page; the user moves it in that frame.
      expect(state(tester, 'single').focused, isFalse);
      other.requestFocus();
      await tester.pumpAndSettle();

      expect(other.hasPrimaryFocus, isTrue);
      expect(state(tester, 'single').focused, isFalse);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    /// The page's focus scope, where focus waits while a replacement
    /// rebuilds.
    FocusNode page(WidgetTester tester) =>
        FocusScope.of(tester.element(find.text('other')));

    testWidgets('to the newest replacement when the game changes form again '
        'while focus waits', (tester) async {
      await showCover(tester);
      await click(tester, 'stack');

      form.value = 'single';
      await tester.pump();
      // Focus waits a frame on the page while the replacement rebuilds; the
      // game changes form again in that frame.
      expect(FocusManager.instance.primaryFocus, page(tester));
      form.value = 'third';
      await tester.pumpAndSettle();

      expect(state(tester, 'third'), (
        focused: true,
        ringed: false,
        tinted: false,
      ));
      expect(ring(tester, 'third').suppressed, isTrue);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('and draws it when a key is pressed while focus waits', (
      tester,
    ) async {
      await showCover(tester);
      await click(tester, 'stack');

      form.value = 'single';
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, page(tester));
      await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();

      expect(state(tester, 'single'), (
        focused: true,
        ringed: true,
        tinted: true,
      ));
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('to the newest replacement when the game changes form again '
        "while a pop-up's restore waits", (tester) async {
      await showCover(tester);
      await click(tester, 'stack');
      late BuildContext dialog;
      unawaited(
        showDialog<void>(
          context: tester.element(find.text('other')),
          builder: (context) {
            dialog = context;
            return const AlertDialog(content: Text('picker'));
          },
        ),
      );
      await tester.pumpAndSettle();
      form.value = 'single';
      await tester.pump();

      Navigator.of(dialog).pop();
      // Until the restore parks focus on the page for the replacement to
      // rebuild; the game changes form again in that frame.
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump();
        if (FocusManager.instance.primaryFocus == page(tester)) break;
      }
      expect(FocusManager.instance.primaryFocus, page(tester));
      form.value = 'third';
      await tester.pumpAndSettle();

      expect(find.text('picker'), findsNothing);
      expect(state(tester, 'third'), (
        focused: true,
        ringed: false,
        tinted: false,
      ));
      expect(ring(tester, 'third').suppressed, isTrue);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    /// Covers the page with a page or a pop-up, and runs [onClosed] as it
    /// closes. Call the result to close it, once it is built.
    VoidCallback open(
      WidgetTester tester, {
      required bool popUp,
      VoidCallback? onClosed,
    }) {
      BuildContext? above;
      Widget build(BuildContext context) {
        above = context;
        return const Text('above');
      }

      final context = tester.element(
        find.text('other', skipOffstage: false),
      );
      unawaited(
        (popUp
                ? showDialog<void>(context: context, builder: build)
                : Navigator.of(
                    context,
                  ).push(MaterialPageRoute<void>(builder: build)))
            .then((_) => onClosed?.call()),
      );
      return () => Navigator.of(above!).pop();
    }

    /// Pumps until focus waits on the page for a replacement to rebuild.
    Future<void> pumpToWait(WidgetTester tester) async {
      for (var frame = 0; frame < 60; frame++) {
        if (FocusManager.instance.primaryFocus == page(tester)) break;
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(FocusManager.instance.primaryFocus, page(tester));
    }

    for (final popUp in [false, true]) {
      group('a ${popUp ? 'pop-up' : 'page'} opened while focus waits', () {
        testWidgets('keeps the hand-off of an item that left', (tester) async {
          await showCover(tester);
          await click(tester, 'stack');
          form.value = 'single';
          await tester.pump();
          await pumpToWait(tester);

          final close = open(tester, popUp: popUp);
          await tester.pumpAndSettle();
          expect(find.text('above'), findsOneWidget);
          close();
          await tester.pumpAndSettle();

          expect(find.text('above'), findsNothing);
          expect(state(tester, 'single'), (
            focused: true,
            ringed: false,
            tinted: false,
          ));
        }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

        for (final sameFrame in [false, true]) {
          testWidgets(
            "keeps a pop-up's restore, opened "
            '${sameFrame ? 'in the frame that uncovers the page' : 'next'}',
            (tester) async {
              await showCover(tester);
              await click(tester, 'stack');
              late VoidCallback closeSecond;
              void openSecond() => closeSecond = open(tester, popUp: popUp);
              // Added as the pop-up closes, so it runs in the frame that
              // uncovers the page, before that frame's restore.
              final closeFirst = open(
                tester,
                popUp: true,
                onClosed: sameFrame
                    ? () => WidgetsBinding.instance.addPostFrameCallback(
                        (_) => openSecond(),
                      )
                    : null,
              );
              await tester.pumpAndSettle();
              form.value = 'single';
              await tester.pump();

              closeFirst();
              if (!sameFrame) {
                await tester.pump();
                await pumpToWait(tester);
                openSecond();
              }
              await tester.pumpAndSettle();
              expect(find.text('above'), findsOneWidget);
              closeSecond();
              await tester.pumpAndSettle();

              expect(find.text('above'), findsNothing);
              expect(state(tester, 'single'), (
                focused: true,
                ringed: false,
                tinted: false,
              ));
            },
            variant: TargetPlatformVariant.only(TargetPlatform.macOS),
          );
        }

        testWidgets('draws the focus if a key is pressed on it', (
          tester,
        ) async {
          await showCover(tester);
          await click(tester, 'stack');
          form.value = 'single';
          await tester.pump();
          await pumpToWait(tester);

          final close = open(tester, popUp: popUp);
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
          await tester.pumpAndSettle();
          close();
          await tester.pumpAndSettle();

          expect(state(tester, 'single').focused, isTrue);
          expect(state(tester, 'single').ringed, isTrue);
        }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

        testWidgets('keeps the hand-off though the control it would give '
            'focus back to goes under it', (tester) async {
          final retry = FocusNode(debugLabel: 'retry');
          addTearDown(retry.dispose);
          final shown = ValueNotifier(true);
          addTearDown(shown.dispose);
          await showCover(
            tester,
            first: ValueListenableBuilder(
              valueListenable: shown,
              builder: (_, shown, _) => shown
                  ? TextButton(
                      focusNode: retry,
                      onPressed: () {},
                      child: const Text('retry'),
                    )
                  : const SizedBox.shrink(),
            ),
          );
          retry.requestFocus();
          await tester.pump();
          await click(tester, 'stack');
          form.value = 'single';
          await tester.pump();
          await pumpToWait(tester);

          final close = open(tester, popUp: popUp);
          await tester.pumpAndSettle();
          shown.value = false;
          await tester.pump();
          close();
          await tester.pumpAndSettle();

          expect(state(tester, 'single').focused, isTrue);
        }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

        testWidgets("gives way to another game's item the user moved to "
            'before it opened', (tester) async {
          final node = FocusNode(debugLabel: 'another');
          addTearDown(node.dispose);
          final replacement = FocusNode(debugLabel: 'another, replaced');
          addTearDown(replacement.dispose);
          final replaced = ValueNotifier(false);
          addTearDown(replaced.dispose);
          await showCover(
            tester,
            first: ValueListenableBuilder(
              valueListenable: replaced,
              builder: (_, replaced, _) => BgeFocusHandoff(
                key: ValueKey(replaced),
                identity: 'another',
                child: TextButton(
                  focusNode: replaced ? replacement : node,
                  onPressed: () {},
                  child: const Text('another'),
                ),
              ),
            ),
          );
          await click(tester, 'stack');
          form.value = 'single';
          await tester.pump();
          await pumpToWait(tester);

          node.requestFocus();
          final close = open(tester, popUp: popUp);
          await tester.pumpAndSettle();
          replaced.value = true;
          await tester.pump();
          close();
          await tester.pumpAndSettle();

          expect(replacement.hasPrimaryFocus, isTrue);
          expect(state(tester, 'single').focused, isFalse);
        }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
      });
    }

    testWidgets("a keyboard's focus stays drawn, and moves at once", (
      tester,
    ) async {
      await showCover(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(state(tester, 'stack'), (
        focused: true,
        ringed: true,
        tinted: true,
      ));

      form.value = 'single';
      await tester.pump();
      // In the frame that replaced the item.
      expect(state(tester, 'single').focused, isTrue);
      await tester.pumpAndSettle();

      expect(state(tester, 'single'), (
        focused: true,
        ringed: true,
        tinted: true,
      ));
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    for (final keyPressed in [false, true]) {
      testWidgets(
        keyPressed
            ? 'to the restore, unless a key is pressed while it is covered'
            : "to the pop's restore",
        (tester) async {
          await showCover(tester);
          await click(tester, 'stack');
          late BuildContext above;
          Navigator.of(tester.element(find.text('other'))).push(
            MaterialPageRoute<void>(
              builder: (context) {
                above = context;
                return const Text('above');
              },
            ),
          );
          await tester.pumpAndSettle();
          form.value = 'single';
          await tester.pump();
          if (keyPressed) {
            await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
            await tester.pump();
          }

          Navigator.of(above).pop();
          await tester.pumpAndSettle();

          // A key press while it waited is the keyboard's focus: drawn.
          expect(state(tester, 'single'), (
            focused: true,
            ringed: keyPressed,
            tinted: keyPressed,
          ));
        },
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );
    }

    for (final listGoes in [false, true]) {
      testWidgets(
        listGoes
            ? 'and stops listening for keys when the list goes while it waits'
            : 'and stops listening for keys when the hand-off is dropped',
        (tester) async {
          await showCover(tester);
          await click(tester, 'stack');
          late BuildContext above;
          Navigator.of(tester.element(find.text('other'))).push(
            MaterialPageRoute<void>(
              builder: (context) {
                above = context;
                return const Text('above');
              },
            ),
          );
          await tester.pumpAndSettle();
          // The game leaves under the page with no other form.
          form.value = null;
          await tester.pump();

          if (listGoes) {
            await tester.pumpWidget(
              MaterialApp(
                theme: BgeTheme.light(),
                home: const SizedBox.shrink(),
              ),
            );
          } else {
            Navigator.of(above).pop();
            await tester.pumpAndSettle();
            expect(other.hasPrimaryFocus, isTrue);
          }
          // A handler left behind would set a disposed flag, which throws.
          await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
          await tester.pump();

          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );
    }
  });
}

/// Whether the primary focus is on the widget [finder] finds, or inside it.
bool _focusIsWithin(WidgetTester tester, Finder finder) {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return false;
  final target = tester.element(finder);
  var within = identical(context, target);
  context.visitAncestorElements((ancestor) {
    within = within || identical(ancestor, target);
    return !within;
  });
  return within;
}
