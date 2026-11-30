import 'dart:async';
import 'dart:ui' show ViewFocusDirection, ViewFocusEvent, ViewFocusState;

import 'package:bge_test_support/widgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/ui.dart';

const _groupLabel = 'Your vote';

/// A kind of control, in a park as a caller wraps it.
class _Kind {
  const _Kind(this.name, this.build, {this.inside = _go, this.group = false});

  final String name;

  /// The control, on or off, which calls `onPressed` when activated.
  final Widget Function({required bool on, required VoidCallback onPressed})
  build;

  /// Finds a widget inside the control's own focus stop.
  final Finder Function() inside;

  /// Whether the control is several stops, parked under [_groupLabel].
  final bool group;

  static Finder _go() => find.text('Go');
}

/// A filled button, on or off.
Widget _goButton({required bool on, VoidCallback? onPressed}) => FilledButton(
  onPressed: on ? onPressed ?? () {} : null,
  child: const Text('Go'),
);

const _button = _Kind('FilledButton', _goButton);

final _kinds = <_Kind>[
  _button,
  _Kind(
    'IconButton',
    ({required on, required onPressed}) => IconButton(
      onPressed: on ? onPressed : null,
      tooltip: 'Go',
      icon: const Icon(Icons.refresh),
    ),
    inside: () => find.byIcon(Icons.refresh),
  ),
  _Kind(
    'FilterChip',
    ({required on, required onPressed}) => FilterChip(
      label: const Text('Go'),
      onSelected: on ? (_) => onPressed() : null,
    ),
  ),
  _Kind(
    'SwitchListTile',
    ({required on, required onPressed}) => BgeRowFocusRing(
      builder: (context, row) => SwitchListTile(
        title: const Text('Go'),
        value: false,
        focusNode: row.focusNode,
        onFocusChange: row.onFocusChange,
        onChanged: on ? (_) => onPressed() : null,
      ),
    ),
  ),
  _Kind(
    'BgeSubmitButton',
    ({required on, required onPressed}) =>
        BgeSubmitButton(label: 'Go', onPressed: on ? onPressed : null),
  ),
  _Kind(
    'BgeInertButton with a null onPressed',
    ({required on, required onPressed}) => BgeInertButton(
      inert: false,
      label: 'Go',
      onPressed: on ? onPressed : null,
      builder: (context, focusNode, onPressed) => TextButton(
        focusNode: focusNode,
        onPressed: onPressed,
        child: const Text('Go'),
      ),
    ),
  ),
  _Kind(
    'SegmentedButton',
    ({required on, required onPressed}) => SegmentedButton<int>(
      segments: const [
        ButtonSegment(value: 1, label: Text('One')),
        ButtonSegment(value: 2, label: Text('Go')),
        ButtonSegment(value: 3, label: Text('Three')),
      ],
      selected: const {1},
      onSelectionChanged: on ? (_) => onPressed() : null,
    ),
    group: true,
  ),
  _Kind(
    'plain ListTile',
    ({required on, required onPressed}) => BgeRowFocusRing(
      builder: (context, row) => ListTile(
        title: const Text('Go'),
        enabled: on,
        focusNode: row.focusNode,
        onFocusChange: row.onFocusChange,
        onTap: row.onTap(onPressed),
      ),
    ),
  ),
];

/// [control] in a park, as a caller wraps it: merged with it, or for a
/// group, named for while it is parked.
Widget _parked(_Kind kind, Widget control) => kind.group
    ? BgeFocusPark(parkedLabel: _groupLabel, child: control)
    : MergeSemantics(child: BgeFocusPark(child: control));

/// [parked] between a control before it and one after.
Widget _between(Widget parked) => Column(
  children: [
    TextButton(onPressed: () {}, child: const Text('Before')),
    parked,
    TextButton(onPressed: () {}, child: const Text('After')),
  ],
);

/// A page with a control of [kind] in a park, between two buttons. The whole
/// page builds again as [on] changes, the park with it.
Widget _page(
  WidgetTester tester,
  _Kind kind,
  ValueListenable<bool> on, {
  VoidCallback? onPressed,
}) => hostAtSize(
  tester,
  Scaffold(
    body: ValueListenableBuilder<bool>(
      valueListenable: on,
      builder: (context, on, _) => _between(
        _parked(kind, kind.build(on: on, onPressed: onPressed ?? () {})),
      ),
    ),
  ),
);

/// The focus stop around [inside].
FocusNode _stopAt(WidgetTester tester, Finder inside) =>
    Focus.of(tester.element(inside));

/// The park's own focus node: the nearest one above its child. [of] picks
/// the park where a page has more than one.
FocusNode _parkNode(WidgetTester tester, {Finder? of}) {
  final park = tester.widget<BgeFocusPark>(of ?? find.byType(BgeFocusPark));
  return Focus.of(tester.element(find.byWidget(park.child)));
}

/// Gives the stop around [inside] focus, as when a user has tabbed to it.
Future<FocusNode> _focus(WidgetTester tester, Finder inside) async {
  final stop = _stopAt(tester, inside)..requestFocus();
  await tester.pump();
  expect(stop.hasPrimaryFocus, isTrue);
  return stop;
}

/// Whether the park's ring is drawn: its outer box comes first under the
/// park.
bool _ringShown(WidgetTester tester) {
  final box = tester.widget<DecoratedBox>(
    find
        .descendant(
          of: find.byType(BgeFocusPark),
          matching: find.byType(DecoratedBox),
        )
        .first,
  );
  return (box.decoration as BoxDecoration).border != null;
}

/// A button that asks for focus as it arrives, in the build that adds it.
class _TakesFocusOnArrival extends StatefulWidget {
  const _TakesFocusOnArrival({required this.focusNode});

  final FocusNode focusNode;

  @override
  State<_TakesFocusOnArrival> createState() => _TakesFocusOnArrivalState();
}

class _TakesFocusOnArrivalState extends State<_TakesFocusOnArrival> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    widget.focusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) => TextButton(
    focusNode: widget.focusNode,
    onPressed: () {},
    child: const Text('Arrival'),
  );
}

/// A page under a navigator of its own, with a rail beside it that is
/// outside the page's focus scope, as a shell's is. The page builds again
/// as [on] changes, and as [after] does, which takes the control after the
/// park away.
Widget _pageBesideRail(
  WidgetTester tester,
  ValueListenable<bool> on, {
  ValueListenable<bool> after = const AlwaysStoppedAnimation(true),
}) => hostAtSize(
  tester,
  Scaffold(
    body: Column(
      children: [
        TextButton(onPressed: () {}, child: const Text('Rail')),
        Expanded(
          child: Navigator(
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (_) => Material(
                child: ListenableBuilder(
                  listenable: Listenable.merge([on, after]),
                  builder: (context, _) => Column(
                    children: [
                      TextButton(onPressed: () {}, child: const Text('Before')),
                      MergeSemantics(
                        child: BgeFocusPark(child: _goButton(on: on.value)),
                      ),
                      if (after.value)
                        TextButton(
                          onPressed: () {},
                          child: const Text('After'),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  ),
);

void _useHighlight(FocusHighlightStrategy strategy) {
  FocusManager.instance.highlightStrategy = strategy;
  addTearDown(
    () => FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.automatic,
  );
}

Future<void> _shiftTab(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
  await tester.sendKeyEvent(LogicalKeyboardKey.tab);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
  await tester.pump();
}

void main() {
  late ValueNotifier<bool> on;
  var presses = 0;

  setUp(() {
    on = ValueNotifier(true);
    presses = 0;
  });
  tearDown(() => on.dispose());

  /// The page with a filled button in the park, which counts its presses.
  Future<void> pumpButton(WidgetTester tester) =>
      tester.pumpWidget(_page(tester, _button, on, onPressed: () => presses++));

  /// Focuses the page's control, turns it off and lets the park take over.
  Future<FocusNode> park(WidgetTester tester, {_Kind? kind}) async {
    final stop = await _focus(tester, (kind ?? _button).inside());
    on.value = false;
    await tester.pumpAndSettle();
    expect(_parkNode(tester).hasPrimaryFocus, isTrue);
    return stop;
  }

  for (final kind in _kinds) {
    group(kind.name, () {
      testWidgets('turned off under focus keeps the focus in place, on the '
          'same semantics node, and gets it back when it is on again', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await tester.pumpWidget(_page(tester, kind, on));
        final stop = await _focus(tester, kind.inside());
        final id = tester.getSemantics(kind.inside()).id;
        expect(find.semantics.byLabel(_groupLabel), findsNothing);

        on.value = false;
        await tester.pumpAndSettle();

        expect(_parkNode(tester).hasPrimaryFocus, isTrue);
        expect(tester.getSemantics(kind.inside()).id, id);
        expect(
          kind.group
              ? find.semantics.byLabel(_groupLabel).evaluate().single
              : tester.getSemantics(kind.inside()),
          isSemantics(
            isFocused: true,
            hasEnabledState: true,
            isEnabled: false,
          ),
        );

        on.value = true;
        await tester.pumpAndSettle();

        // The stop it left, not the first in the park: for the segments, the
        // second.
        expect(stop.hasPrimaryFocus, isTrue);
        expect(_stopAt(tester, kind.inside()), same(stop));
        expect(tester.getSemantics(kind.inside()).id, id);
        expect(
          tester.getSemantics(kind.inside()),
          isSemantics(
            isFocused: true,
            hasEnabledState: true,
            isEnabled: true,
          ),
        );
        expect(find.semantics.byLabel(_groupLabel), findsNothing);
        semantics.dispose();
      });

      testWidgets('does nothing for Enter or Space while its focus is '
          'parked', (tester) async {
        await tester.pumpWidget(
          _page(tester, kind, on, onPressed: () => presses++),
        );
        await park(tester, kind: kind);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyEvent(LogicalKeyboardKey.numpadEnter);
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();
        expect(presses, 0);
        expect(_parkNode(tester).hasPrimaryFocus, isTrue);

        on.value = true;
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(presses, 1);
      });
    });
  }

  group('taking the focus', () {
    testWidgets('goes straight to the park, never by way of the control the '
        'page focused before', (tester) async {
      await pumpButton(tester);
      final before = await _focus(tester, find.text('Before'));
      var landings = 0;
      void count() {
        if (before.hasPrimaryFocus) landings++;
      }

      before.addListener(count);
      addTearDown(() => before.removeListener(count));

      await park(tester);

      expect(landings, 0);
    });

    testWidgets('happens in the frame that turns the control off, and again '
        'each time it is turned off', (tester) async {
      await pumpButton(tester);
      final stop = await _focus(tester, find.text('Go'));

      for (var round = 0; round < 2; round++) {
        on.value = false;
        await tester.pump();
        expect(_parkNode(tester).hasPrimaryFocus, isTrue);

        on.value = true;
        await tester.pump();
        expect(stop.hasPrimaryFocus, isTrue);
      }
    });

    testWidgets('is heard from a rebuild below the park that leaves the park '
        'itself alone, turning off and on', (tester) async {
      var parkBuilds = 0;
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: _between(
              Builder(
                builder: (context) {
                  parkBuilds++;
                  return MergeSemantics(
                    child: BgeFocusPark(
                      child: ValueListenableBuilder<bool>(
                        valueListenable: on,
                        builder: (context, on, _) => _goButton(on: on),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      final stop = await park(tester);

      on.value = true;
      await tester.pumpAndSettle();

      expect(stop.hasPrimaryFocus, isTrue);
      expect(parkBuilds, 1);
    });

    testWidgets('leaves an inert BgeInertButton its own focus', (tester) async {
      Widget page({required bool inert}) => hostAtSize(
        tester,
        Scaffold(
          body: _between(
            MergeSemantics(
              child: BgeFocusPark(
                child: BgeInertButton(
                  inert: inert,
                  label: 'Go',
                  onPressed: () {},
                  builder: (context, focusNode, onPressed) => TextButton(
                    focusNode: focusNode,
                    onPressed: onPressed,
                    child: const Text('Go'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpWidget(page(inert: false));
      final stop = await _focus(tester, find.text('Go'));

      await tester.pumpWidget(page(inert: true));
      await tester.pumpAndSettle();

      expect(stop.hasPrimaryFocus, isTrue);
      expect(_parkNode(tester).canRequestFocus, isFalse);
    });

    testWidgets('does nothing for a control turned off and on again before '
        'a frame builds it off', (tester) async {
      await pumpButton(tester);
      final stop = await _focus(tester, find.text('Go'));

      on
        ..value = false
        ..value = true;
      await tester.pumpAndSettle();

      expect(stop.hasPrimaryFocus, isTrue);
      expect(_parkNode(tester).canRequestFocus, isFalse);
    });

    testWidgets('leaves focus the user moved as the control was turned off', (
      tester,
    ) async {
      await pumpButton(tester);
      await _focus(tester, find.text('Go'));

      on.value = false;
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();

      expect(_stopAt(tester, find.text('After')).hasPrimaryFocus, isTrue);
      expect(_parkNode(tester).canRequestFocus, isFalse);
    });

    testWidgets('takes no focus that is elsewhere', (tester) async {
      await pumpButton(tester);
      final before = await _focus(tester, find.text('Before'));

      on.value = false;
      await tester.pumpAndSettle();

      expect(before.hasPrimaryFocus, isTrue);
      expect(_parkNode(tester).canRequestFocus, isFalse);
    });

    testWidgets('gives way to a hand-off made for the same frame', (
      tester,
    ) async {
      await pumpButton(tester);
      final stop = await _focus(tester, find.text('Go'));
      final after = _stopAt(tester, find.text('After'));

      on.value = false;
      handFocusOnAfterFrame(
        tester.element(find.byType(Scaffold)),
        untouched: stop,
        to: () => after,
      );
      await tester.pumpAndSettle();

      expect(after.hasPrimaryFocus, isTrue);
      expect(_parkNode(tester).canRequestFocus, isFalse);
      expect(_ringShown(tester), isFalse);
    });

    testWidgets('holds the focus when a hand-off made for the same frame '
        'hands nothing on', (tester) async {
      await pumpButton(tester);
      final stop = await _focus(tester, find.text('Go'));

      on.value = false;
      handFocusOnAfterFrame(
        tester.element(find.byType(Scaffold)),
        untouched: stop,
        to: () => null,
      );
      await tester.pumpAndSettle();

      expect(_parkNode(tester).hasPrimaryFocus, isTrue);
    });

    testWidgets('gives way to a hand-off to another stop inside the park', (
      tester,
    ) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: on,
              builder: (context, on, _) => _between(
                BgeFocusPark(
                  parkedLabel: _groupLabel,
                  child: Row(
                    children: [
                      _goButton(on: on),
                      TextButton(onPressed: () {}, child: const Text('Beside')),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final stop = await _focus(tester, find.text('Go'));
      final beside = _stopAt(tester, find.text('Beside'));

      on.value = false;
      handFocusOnAfterFrame(
        tester.element(find.byType(Scaffold)),
        untouched: stop,
        to: () => beside,
      );
      await tester.pumpAndSettle();

      expect(beside.hasPrimaryFocus, isTrue);
      expect(_parkNode(tester).canRequestFocus, isFalse);
    });

    testWidgets('holds the focus of a control in a focus scope of its own', (
      tester,
    ) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: on,
              builder: (context, on, _) => _between(
                MergeSemantics(
                  child: BgeFocusPark(
                    child: FocusScope(child: _goButton(on: on)),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final stop = await park(tester);

      on.value = true;
      await tester.pumpAndSettle();

      expect(stop.hasPrimaryFocus, isTrue);
    });

    testWidgets('holds the focus of a control that an ExcludeFocus inside '
        'the park turns off', (tester) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: on,
              builder: (context, on, _) => _between(
                MergeSemantics(
                  child: BgeFocusPark(
                    child: ExcludeFocus(
                      excluding: !on,
                      child: _goButton(on: true),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final stop = await park(tester);

      on.value = true;
      await tester.pumpAndSettle();

      expect(stop.hasPrimaryFocus, isTrue);
    });

    testWidgets('takes nothing, and stays closed, under an ExcludeFocus that '
        'turns the whole park off', (tester) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: on,
              builder: (context, on, _) => _between(
                ExcludeFocus(
                  excluding: !on,
                  child: MergeSemantics(
                    child: BgeFocusPark(child: _goButton(on: true)),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await _focus(tester, find.text('Go'));

      on.value = false;
      await tester.pumpAndSettle();
      expect(_parkNode(tester).hasFocus, isFalse);

      on.value = true;
      await tester.pumpAndSettle();
      expect(_parkNode(tester).canRequestFocus, isFalse);
    });

    testWidgets('leaves what the scopes above it remember alone, under an '
        'ExcludeFocus that turns those scopes off too', (tester) async {
      final shell = FocusScopeNode(debugLabel: 'shell');
      final route = FocusScopeNode(debugLabel: 'route');
      addTearDown(shell.dispose);
      addTearDown(route.dispose);
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: on,
              builder: (context, on, _) => Column(
                children: [
                  ExcludeFocus(
                    excluding: !on,
                    child: FocusScope(
                      node: shell,
                      child: FocusScope(
                        node: route,
                        child: _between(
                          MergeSemantics(
                            child: BgeFocusPark(child: _goButton(on: true)),
                          ),
                        ),
                      ),
                    ),
                  ),
                  TextButton(onPressed: () {}, child: const Text('Over')),
                ],
              ),
            ),
          ),
        ),
      );
      final stop = await _focus(tester, find.text('Go'));

      on.value = false;
      await tester.pumpAndSettle();
      await _focus(tester, find.text('Over'));
      on.value = true;
      await tester.pumpAndSettle();
      // As when what covered the app has gone, and its scope has focus again.
      shell.requestFocus();
      await tester.pumpAndSettle();

      expect(shell.focusedChild, same(route));
      expect(stop.hasPrimaryFocus, isTrue);
    });

    testWidgets('leaves a request made for another scope in the frame an '
        'ExcludeFocus above turns the park off', (tester) async {
      final arrival = FocusNode(debugLabel: 'arrival');
      addTearDown(arrival.dispose);
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: on,
              builder: (context, on, _) => Column(
                children: [
                  FocusScope(
                    child: _between(
                      ExcludeFocus(
                        excluding: !on,
                        child: MergeSemantics(
                          child: BgeFocusPark(child: _goButton(on: true)),
                        ),
                      ),
                    ),
                  ),
                  if (!on) _TakesFocusOnArrival(focusNode: arrival),
                ],
              ),
            ),
          ),
        ),
      );
      await _focus(tester, find.text('Go'));

      on.value = false;
      await tester.pumpAndSettle();

      expect(arrival.hasPrimaryFocus, isTrue);
    });

    testWidgets('watches a focused control that comes into it by a '
        'GlobalKey, once the park is built again', (tester) async {
      final wrapped = ValueNotifier(false);
      addTearDown(wrapped.dispose);
      final control = GlobalKey();
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ListenableBuilder(
              listenable: Listenable.merge([on, wrapped]),
              builder: (context, _) {
                final button = KeyedSubtree(
                  key: control,
                  child: _goButton(on: on.value),
                );
                return _between(
                  wrapped.value
                      ? MergeSemantics(child: BgeFocusPark(child: button))
                      : button,
                );
              },
            ),
          ),
        ),
      );
      final stop = await _focus(tester, find.text('Go'));
      wrapped.value = true;
      await tester.pumpAndSettle();
      expect(stop.hasPrimaryFocus, isTrue);

      on.value = false;
      await tester.pumpAndSettle();

      expect(_parkNode(tester).hasPrimaryFocus, isTrue);
    });

    testWidgets("is the inner park's, where one park is inside another", (
      tester,
    ) async {
      const outer = Key('outer');
      const inner = Key('inner');
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: on,
              builder: (context, on, _) => _between(
                BgeFocusPark(
                  key: outer,
                  parkedLabel: _groupLabel,
                  child: Padding(
                    padding: EdgeInsets.zero,
                    child: MergeSemantics(
                      child: BgeFocusPark(
                        key: inner,
                        child: _goButton(on: on),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final stop = await _focus(tester, find.text('Go'));

      on.value = false;
      await tester.pumpAndSettle();

      expect(_parkNode(tester, of: find.byKey(inner)).hasPrimaryFocus, isTrue);
      expect(_parkNode(tester, of: find.byKey(outer)).canRequestFocus, isFalse);

      on.value = true;
      await tester.pumpAndSettle();

      expect(stop.hasPrimaryFocus, isTrue);
    });
  });

  group('the parked stop', () {
    testWidgets('is no stop of its own while the control is on', (
      tester,
    ) async {
      await pumpButton(tester);
      await _focus(tester, find.text('Before'));

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(_stopAt(tester, find.text('Go')).hasPrimaryFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(_stopAt(tester, find.text('After')).hasPrimaryFocus, isTrue);
    });

    testWidgets('sends Tab on to the control after it, and closes behind the '
        'user', (tester) async {
      await pumpButton(tester);
      final stop = await park(tester);
      final parkNode = _parkNode(tester);
      // In nobody's Tab order, even while it has the focus.
      expect(
        FocusScope.of(tester.element(find.text('After'))).traversalDescendants,
        isNot(contains(parkNode)),
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(_stopAt(tester, find.text('After')).hasPrimaryFocus, isTrue);

      // Past the park and the control that is off, to the control before.
      await _shiftTab(tester);
      final before = _stopAt(tester, find.text('Before'));
      expect(before.hasPrimaryFocus, isTrue);
      expect(parkNode.canRequestFocus, isFalse);

      // The control comes back with the user elsewhere: nothing moves.
      on.value = true;
      await tester.pumpAndSettle();
      expect(before.hasPrimaryFocus, isTrue);
      expect(stop.hasFocus, isFalse);
    });

    testWidgets('sends Shift+Tab back to the control before it', (
      tester,
    ) async {
      await pumpButton(tester);
      await park(tester);

      await _shiftTab(tester);

      expect(_stopAt(tester, find.text('Before')).hasPrimaryFocus, isTrue);
    });

    testWidgets("stays the page's place while the user is on a control "
        "outside the page's scope, such as a rail beside its navigator: Tab "
        'from there comes back to the stop, as it does to a control that is '
        'on', (tester) async {
      await tester.pumpWidget(_pageBesideRail(tester, on));
      await tester.pumpAndSettle();
      await park(tester);
      final parkNode = _parkNode(tester);

      // As a click gives a control focus on the web.
      await _focus(tester, find.text('Rail'));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();

      expect(parkNode.hasPrimaryFocus, isTrue);
    });

    testWidgets('closes once that user is on another control of the page, a '
        'move the park is not on the way of', (tester) async {
      await tester.pumpWidget(_pageBesideRail(tester, on));
      await tester.pumpAndSettle();
      await park(tester);
      final parkNode = _parkNode(tester);

      await _focus(tester, find.text('Rail'));
      expect(parkNode.canRequestFocus, isTrue);
      await _focus(tester, find.text('After'));

      expect(parkNode.canRequestFocus, isFalse);
    });

    for (final (shift, keys) in [(false, 'Tab'), (true, 'Shift+Tab')]) {
      for (final focusedBefore in [true, false]) {
        testWidgets('shut, and all its scope remembers once the control the '
            'user went on to has gone, lets $keys into the page from a rail '
            'outside it, the page having had focus '
            '${focusedBefore ? 'on another control' : 'nowhere else'}', (
          tester,
        ) async {
          final after = ValueNotifier(true);
          addTearDown(after.dispose);
          await tester.pumpWidget(_pageBesideRail(tester, on, after: after));
          await tester.pumpAndSettle();
          if (focusedBefore) await _focus(tester, find.text('Before'));
          await park(tester);
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(_stopAt(tester, find.text('After')).hasPrimaryFocus, isTrue);
          // As a click gives a control focus on the web.
          await _focus(tester, find.text('Rail'));
          after.value = false;
          await tester.pumpAndSettle();

          final stops = <String>[];
          for (var press = 0; press < 3; press++) {
            if (shift) {
              await _shiftTab(tester);
            } else {
              await tester.sendKeyEvent(LogicalKeyboardKey.tab);
              await tester.pump();
            }
            stops.add(
              ['Before', 'Rail'].firstWhere(
                (stop) => _stopAt(tester, find.text(stop)).hasPrimaryFocus,
                orElse: () => 'the page',
              ),
            );
          }

          // With a control the page remembers, as with no park. With none,
          // the first press lands on the page itself.
          expect(
            stops,
            focusedBefore
                ? ['Before', 'Rail', 'Before']
                : ['the page', 'Before', 'Rail'],
          );
        });
      }
    }

    testWidgets('shut, and no longer what its scope remembers, does nothing '
        'when asked for focus, as before it was ever parked', (tester) async {
      await tester.pumpWidget(_pageBesideRail(tester, on));
      await tester.pumpAndSettle();
      await park(tester);
      final parkNode = _parkNode(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(_stopAt(tester, find.text('After')).hasPrimaryFocus, isTrue);
      final rail = await _focus(tester, find.text('Rail'));

      parkNode.requestFocus();
      await tester.pump();

      // Not to "After", which the page's scope remembers.
      expect(rail.hasPrimaryFocus, isTrue);
    });

    testWidgets('shut, and all its scope remembers, leaves the scope what it '
        'remembers when asked for focus under an ExcludeFocus that turns '
        'the scope off', (tester) async {
      final page = FocusScopeNode(debugLabel: 'page');
      final after = ValueNotifier(true);
      final excluded = ValueNotifier(false);
      addTearDown(page.dispose);
      addTearDown(after.dispose);
      addTearDown(excluded.dispose);
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ListenableBuilder(
              listenable: Listenable.merge([on, after, excluded]),
              builder: (context, _) => Column(
                children: [
                  TextButton(onPressed: () {}, child: const Text('Rail')),
                  ExcludeFocus(
                    excluding: excluded.value,
                    child: FocusScope(
                      node: page,
                      child: Column(
                        children: [
                          TextButton(
                            onPressed: () {},
                            child: const Text('Before'),
                          ),
                          MergeSemantics(
                            child: BgeFocusPark(
                              child: _goButton(on: on.value),
                            ),
                          ),
                          if (after.value)
                            TextButton(
                              onPressed: () {},
                              child: const Text('After'),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      final before = await _focus(tester, find.text('Before'));
      await park(tester);
      final parkNode = _parkNode(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(_stopAt(tester, find.text('After')).hasPrimaryFocus, isTrue);
      await _focus(tester, find.text('Rail'));
      after.value = false;
      await tester.pumpAndSettle();
      expect(page.focusedChild, same(parkNode));

      excluded.value = true;
      await tester.pumpAndSettle();
      parkNode.requestFocus();
      await tester.pump();
      excluded.value = false;
      await tester.pumpAndSettle();
      page.requestFocus();
      await tester.pump();

      // The scope still remembered "Before" under the shut node.
      expect(before.hasPrimaryFocus, isTrue);
    });

    testWidgets('closes when focus goes on from a pop-up to another control '
        'of the page', (tester) async {
      await pumpButton(tester);
      await park(tester);
      final parkNode = _parkNode(tester);
      unawaited(
        showDialog<void>(
          context: tester.element(find.byType(Scaffold)),
          builder: (_) => const AlertDialog(content: Text('Sure?')),
        ),
      );
      await tester.pumpAndSettle();
      expect(parkNode.canRequestFocus, isTrue);

      // The pop-up's caller moves focus itself as it closes.
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      final after = _stopAt(tester, find.text('After'))..requestFocus();
      await tester.pumpAndSettle();

      expect(after.hasPrimaryFocus, isTrue);
      expect(parkNode.canRequestFocus, isFalse);
    });

    testWidgets('keeps Enter and Space from a tap, a shortcut and an action '
        'above the park', (tester) async {
      var above = 0;
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: on,
              builder: (context, on, _) => Actions(
                actions: {
                  ActivateIntent: CallbackAction<ActivateIntent>(
                    onInvoke: (_) => above++,
                  ),
                },
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.enter): () =>
                        above++,
                    const SingleActivator(LogicalKeyboardKey.space): () =>
                        above++,
                  },
                  child: InkWell(
                    onTap: () => above++,
                    child: _between(
                      MergeSemantics(
                        child: BgeFocusPark(
                          child: _goButton(on: on, onPressed: () => presses++),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await park(tester);

      for (final key in [
        LogicalKeyboardKey.enter,
        LogicalKeyboardKey.numpadEnter,
        LogicalKeyboardKey.space,
        LogicalKeyboardKey.select,
        LogicalKeyboardKey.gameButtonA,
      ]) {
        await tester.sendKeyDownEvent(key);
        await tester.sendKeyRepeatEvent(key);
        await tester.sendKeyUpEvent(key);
      }
      await tester.pumpAndSettle();

      expect(above, 0);
      expect(presses, 0);
    });

    testWidgets('lets Enter through with Control, Alt or Meta held, to a '
        'shortcut above that is not a press of the control', (tester) async {
      var above = 0;
      final chords = <String>[];
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: on,
              builder: (context, on, _) => CallbackShortcuts(
                bindings: {
                  const SingleActivator(
                    LogicalKeyboardKey.enter,
                    control: true,
                  ): () =>
                      chords.add('control'),
                  const SingleActivator(
                    LogicalKeyboardKey.enter,
                    alt: true,
                  ): () =>
                      chords.add('alt'),
                  const SingleActivator(
                    LogicalKeyboardKey.enter,
                    meta: true,
                  ): () =>
                      chords.add('meta'),
                },
                child: InkWell(
                  onTap: () => above++,
                  child: _between(
                    MergeSemantics(
                      child: BgeFocusPark(
                        child: _goButton(on: on, onPressed: () => presses++),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await park(tester);

      for (final modifier in [
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.altLeft,
        LogicalKeyboardKey.metaLeft,
      ]) {
        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyUpEvent(modifier);
      }
      await tester.pumpAndSettle();

      expect(chords, ['control', 'alt', 'meta']);
      // The row round the park is not pressed, and nor is the control.
      expect(above, 0);
      expect(presses, 0);
    });

    testWidgets('keeps a key held as the control comes back from pressing '
        'it, until the key is let go', (tester) async {
      await pumpButton(tester);
      final stop = await park(tester);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      on.value = true;
      await tester.pumpAndSettle();
      expect(stop.hasPrimaryFocus, isTrue);

      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(presses, 0);

      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(presses, 2);
    });

    testWidgets('names a group only while it is parked, on a node that is '
        "always round the group's own", (tester) async {
      final semantics = tester.ensureSemantics();
      final segments = _kinds.singleWhere((kind) => kind.group);
      await tester.pumpWidget(_page(tester, segments, on));
      final group = find.semantics.byLabel(_groupLabel);
      // The node the segment's is under: one that came and went would move
      // it, and on the web a moved element loses the browser's focus.
      int around() => tester.getSemantics(find.text('Go')).parent!.id;
      final id = around();
      expect(group, findsNothing);

      await park(tester, kind: segments);
      expect(group.evaluate().single.id, id);
      expect(around(), id);

      // The user moves on: the stop closes, and its name goes with it.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(group, findsNothing);
      expect(around(), id);
      semantics.dispose();
    });

    testWidgets("takes none of a group's own words into its name", (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: on,
              builder: (context, on, _) => _between(
                BgeFocusPark(
                  parkedLabel: _groupLabel,
                  child: Row(
                    children: [
                      const Text('Vote'),
                      _goButton(on: on),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await park(tester);

      final group = find.semantics.byLabel(RegExp(_groupLabel));
      expect(group.evaluate().single.label, _groupLabel);
      expect(
        find.semantics.descendant(
          of: group,
          matching: find.semantics.byLabel('Vote'),
        ),
        findsOne,
      );
      semantics.dispose();
    });
  });

  group('while parked', () {
    testWidgets('a submit button that turns itself off keeps the focus '
        'through its own submit', (tester) async {
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: on,
              builder: (context, on, _) => _between(
                MergeSemantics(
                  child: BgeFocusPark(
                    child: BgeSubmitButton(
                      label: 'Go',
                      progressLabel: 'Going',
                      submitting: !on,
                      onPressed: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final stop = await _focus(tester, find.text('Go'));

      // No settling: the spinner never rests.
      on.value = false;
      await tester.pump();
      await tester.pump();
      expect(_parkNode(tester).hasPrimaryFocus, isTrue);

      on.value = true;
      await tester.pump();
      await tester.pump();
      expect(stop.hasPrimaryFocus, isTrue);
    });

    testWidgets('a pop-up over the page takes the focus, and its closing '
        'brings it back to the stop', (tester) async {
      await pumpButton(tester);
      await park(tester);
      final parkNode = _parkNode(tester);

      unawaited(
        showDialog<void>(
          context: tester.element(find.byType(Scaffold)),
          builder: (_) => const AlertDialog(content: Text('Sure?')),
        ),
      );
      await tester.pumpAndSettle();
      expect(parkNode.hasFocus, isFalse);

      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();

      expect(parkNode.hasPrimaryFocus, isTrue);
    });

    testWidgets('a control that comes back under a pop-up gets the focus '
        'when the pop-up closes, with no frame on the stop', (tester) async {
      _useHighlight(FocusHighlightStrategy.alwaysTraditional);
      await pumpButton(tester);
      final stop = await park(tester);

      unawaited(
        showDialog<void>(
          context: tester.element(find.byType(Scaffold)),
          builder: (_) => const AlertDialog(content: Text('Sure?')),
        ),
      );
      await tester.pumpAndSettle();
      on.value = true;
      await tester.pumpAndSettle();
      expect(stop.hasFocus, isFalse);

      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      for (var frame = 0; frame < 30; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(_ringShown(tester), isFalse);
      }
      await tester.pumpAndSettle();

      expect(stop.hasPrimaryFocus, isTrue);
    });

    testWidgets('the window losing focus and getting it back leaves the '
        'user on the stop', (tester) async {
      await pumpButton(tester);
      await park(tester);
      final parkNode = _parkNode(tester);
      void viewFocus(ViewFocusState state) =>
          tester.binding.platformDispatcher.onViewFocusChange!(
            ViewFocusEvent(
              viewId: tester.view.viewId,
              state: state,
              direction: ViewFocusDirection.undefined,
            ),
          );

      viewFocus(ViewFocusState.unfocused);
      await tester.pumpAndSettle();
      expect(parkNode.hasFocus, isFalse);

      viewFocus(ViewFocusState.focused);
      await tester.pumpAndSettle();

      expect(parkNode.hasPrimaryFocus, isTrue);
    });

    testWidgets(
      'the app going inactive and resuming leaves the user on the stop',
      (tester) async {
        await pumpButton(tester);
        await park(tester);
        final parkNode = _parkNode(tester);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pumpAndSettle();
        expect(parkNode.hasFocus, isFalse);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();

        expect(parkNode.hasPrimaryFocus, isTrue);
      },
      // Where the framework sets focus aside while the app is inactive.
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets('a rebuild of everything, as a hot reload does, keeps the '
        'stop and its way back', (tester) async {
      await pumpButton(tester);
      final stop = await park(tester);

      // Not awaited: it ends with a frame only a pump draws.
      unawaited(tester.binding.reassembleApplication());
      await tester.pumpAndSettle();
      expect(_parkNode(tester).hasPrimaryFocus, isTrue);

      on.value = true;
      await tester.pumpAndSettle();
      expect(stop.hasPrimaryFocus, isTrue);
    });

    for (final (where, scoped) in const [
      ('its scope', false),
      ('a scope beside it', true),
    ]) {
      testWidgets('a control that comes back in the frame that another, in '
          '$where, asks for focus leaves it that', (tester) async {
        final arrival = FocusNode(debugLabel: 'arrival');
        addTearDown(arrival.dispose);
        // It comes with the control's return, not with its first build.
        var arrives = false;
        await tester.pumpWidget(
          hostAtSize(
            tester,
            Scaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: on,
                builder: (context, on, _) => Column(
                  children: [
                    FocusScope(
                      child: Column(
                        children: [
                          MergeSemantics(
                            child: BgeFocusPark(child: _goButton(on: on)),
                          ),
                          if (arrives && !scoped)
                            _TakesFocusOnArrival(focusNode: arrival),
                        ],
                      ),
                    ),
                    if (arrives && scoped)
                      _TakesFocusOnArrival(focusNode: arrival),
                  ],
                ),
              ),
            ),
          ),
        );
        final stop = await park(tester);

        arrives = true;
        on.value = true;
        await tester.pumpAndSettle();

        expect(arrival.hasPrimaryFocus, isTrue);

        // In its own scope the user has moved on. From a scope beside it,
        // the scope they come back to gives the control its focus.
        _stopAt(tester, find.text('Go')).enclosingScope!.requestFocus();
        await tester.pumpAndSettle();

        expect((scoped ? stop : arrival).hasPrimaryFocus, isTrue);
        expect(_parkNode(tester).canRequestFocus, isFalse);
      });
    }

    testWidgets('its child gone in the frame that a control in a scope beside '
        'it asks for focus, it leaves that the focus', (tester) async {
      final arrival = FocusNode(debugLabel: 'arrival');
      addTearDown(arrival.dispose);
      final gone = ValueNotifier(false);
      addTearDown(gone.dispose);
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ListenableBuilder(
              listenable: Listenable.merge([on, gone]),
              builder: (context, _) => Column(
                children: [
                  FocusScope(
                    child: _between(
                      MergeSemantics(
                        child: BgeFocusPark(
                          child: gone.value
                              ? const SizedBox.shrink()
                              : _goButton(on: on.value),
                        ),
                      ),
                    ),
                  ),
                  if (gone.value) _TakesFocusOnArrival(focusNode: arrival),
                ],
              ),
            ),
          ),
        ),
      );
      await _focus(tester, find.text('Before'));
      await park(tester);

      gone.value = true;
      await tester.pumpAndSettle();

      expect(arrival.hasPrimaryFocus, isTrue);
    });

    testWidgets('a control that comes back with a new focus node gets the '
        'focus', (tester) async {
      final generation = ValueNotifier(0);
      addTearDown(generation.dispose);
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ListenableBuilder(
              listenable: Listenable.merge([on, generation]),
              builder: (context, _) => _between(
                MergeSemantics(
                  child: BgeFocusPark(
                    child: FilledButton(
                      key: ValueKey(generation.value),
                      onPressed: on.value ? () {} : null,
                      child: const Text('Go'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final stop = await park(tester);

      generation.value = 1;
      on.value = true;
      await tester.pumpAndSettle();

      final again = _stopAt(tester, find.text('Go'));
      expect(again, isNot(same(stop)));
      expect(again.hasPrimaryFocus, isTrue);
    });

    testWidgets('another control put in its place gets the focus', (
      tester,
    ) async {
      final swapped = ValueNotifier(false);
      addTearDown(swapped.dispose);
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ListenableBuilder(
              listenable: Listenable.merge([on, swapped]),
              builder: (context, _) => _between(
                MergeSemantics(
                  child: BgeFocusPark(
                    child: swapped.value
                        ? OutlinedButton(
                            onPressed: () {},
                            child: const Text('Other'),
                          )
                        : _goButton(on: on.value),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await park(tester);

      swapped.value = true;
      await tester.pumpAndSettle();

      expect(_stopAt(tester, find.text('Other')).hasPrimaryFocus, isTrue);
      expect(_parkNode(tester).canRequestFocus, isFalse);
    });

    testWidgets('a row with a control of its own put in its place gets the '
        'focus on the row, not on the control inside it', (tester) async {
      final swapped = ValueNotifier(false);
      addTearDown(swapped.dispose);
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ListenableBuilder(
              listenable: Listenable.merge([on, swapped]),
              builder: (context, _) => _between(
                BgeFocusPark(
                  parkedLabel: _groupLabel,
                  child: swapped.value
                      ? ListTile(
                          title: const Text('Row'),
                          onTap: () {},
                          trailing: IconButton(
                            onPressed: () {},
                            tooltip: 'More',
                            icon: const Icon(Icons.more_vert),
                          ),
                        )
                      : _goButton(on: on.value),
                ),
              ),
            ),
          ),
        ),
      );
      await park(tester);

      swapped.value = true;
      await tester.pumpAndSettle();

      expect(_stopAt(tester, find.text('Row')).hasPrimaryFocus, isTrue);
    });

    testWidgets('a control that is off put in its place keeps the focus on '
        'the stop, and gets it when it is turned on', (tester) async {
      final swapped = ValueNotifier(false);
      addTearDown(swapped.dispose);
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ListenableBuilder(
              listenable: Listenable.merge([on, swapped]),
              builder: (context, _) => _between(
                MergeSemantics(
                  child: BgeFocusPark(
                    child: swapped.value
                        ? OutlinedButton(
                            onPressed: on.value ? () {} : null,
                            child: const Text('Other'),
                          )
                        : _goButton(on: on.value),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await _focus(tester, find.text('Before'));
      await park(tester);

      swapped.value = true;
      await tester.pumpAndSettle();
      expect(_parkNode(tester).hasPrimaryFocus, isTrue);

      on.value = true;
      await tester.pumpAndSettle();
      expect(_stopAt(tester, find.text('Other')).hasPrimaryFocus, isTrue);
      expect(_parkNode(tester).canRequestFocus, isFalse);
    });

    testWidgets('a control in a focus scope of its own put in its place gets '
        'the focus, not the scope', (tester) async {
      final swapped = ValueNotifier(false);
      addTearDown(swapped.dispose);
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ListenableBuilder(
              listenable: Listenable.merge([on, swapped]),
              builder: (context, _) => _between(
                MergeSemantics(
                  child: BgeFocusPark(
                    child: swapped.value
                        ? FocusScope(
                            child: OutlinedButton(
                              onPressed: () {},
                              child: const Text('Other'),
                            ),
                          )
                        : _goButton(on: on.value),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await park(tester);

      swapped.value = true;
      await tester.pumpAndSettle();

      expect(_stopAt(tester, find.text('Other')).hasPrimaryFocus, isTrue);
    });

    for (final (given, wins) in [
      ("the park's node", true),
      ('its own', false),
    ]) {
      testWidgets('its child gone, a hand-off set off with $given as '
          'untouched ${wins ? 'takes the focus' : 'hands nothing on'}', (
        tester,
      ) async {
        final present = ValueNotifier(true);
        addTearDown(present.dispose);
        await tester.pumpWidget(
          hostAtSize(
            tester,
            Scaffold(
              body: ListenableBuilder(
                listenable: Listenable.merge([on, present]),
                builder: (context, _) => _between(
                  MergeSemantics(
                    child: BgeFocusPark(
                      child: present.value
                          ? _goButton(on: on.value)
                          : const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        final before = await _focus(tester, find.text('Before'));
        final stop = await park(tester);
        final after = _stopAt(tester, find.text('After'));

        present.value = false;
        handFocusOnAfterFrame(
          tester.element(find.byType(Scaffold)),
          untouched: wins ? FocusManager.instance.primaryFocus : stop,
          to: () => after,
        );
        await tester.pumpAndSettle();

        // Given the control's own node, the hand-off finds focus on another
        // control, the park's, and leaves it to the framework.
        expect((wins ? after : before).hasPrimaryFocus, isTrue);
        expect(_parkNode(tester).canRequestFocus, isFalse);
      });
    }

    testWidgets('the park gone with its control, a hand-off takes the focus '
        'whatever it was given as untouched', (tester) async {
      final present = ValueNotifier(true);
      addTearDown(present.dispose);
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ListenableBuilder(
              listenable: Listenable.merge([on, present]),
              builder: (context, _) => _between(
                present.value
                    ? MergeSemantics(
                        child: BgeFocusPark(child: _goButton(on: on.value)),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );
      await _focus(tester, find.text('Before'));
      final stop = await park(tester);
      final after = _stopAt(tester, find.text('After'));

      present.value = false;
      handFocusOnAfterFrame(
        tester.element(find.byType(Scaffold)),
        untouched: stop,
        to: () => after,
      );
      await tester.pumpAndSettle();

      expect(after.hasPrimaryFocus, isTrue);
    });

    testWidgets('its child gone, the park gives the focus up as the '
        'framework would have it', (tester) async {
      final present = ValueNotifier(true);
      addTearDown(present.dispose);
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ListenableBuilder(
              listenable: Listenable.merge([on, present]),
              builder: (context, _) => _between(
                MergeSemantics(
                  child: BgeFocusPark(
                    child: present.value
                        ? _goButton(on: on.value)
                        : const SizedBox.shrink(),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final before = await _focus(tester, find.text('Before'));
      await park(tester);
      final parkNode = _parkNode(tester);

      present.value = false;
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(parkNode.hasFocus, isFalse);
      expect(parkNode.canRequestFocus, isFalse);
      // Where the page had focus before the control.
      expect(before.hasPrimaryFocus, isTrue);
    });

    testWidgets('the park itself gone, nothing is thrown and the focus is '
        "the framework's to place", (tester) async {
      final present = ValueNotifier(true);
      addTearDown(present.dispose);
      await tester.pumpWidget(
        hostAtSize(
          tester,
          Scaffold(
            body: ListenableBuilder(
              listenable: Listenable.merge([on, present]),
              builder: (context, _) => _between(
                present.value
                    ? MergeSemantics(
                        child: BgeFocusPark(
                          child: _goButton(on: on.value),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );
      final before = await _focus(tester, find.text('Before'));
      await park(tester);

      present.value = false;
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(before.hasPrimaryFocus, isTrue);
    });
  });

  group('the ring', () {
    testWidgets('shows round a parked stop for the keyboard, and goes when '
        'the control has the focus back', (tester) async {
      _useHighlight(FocusHighlightStrategy.alwaysTraditional);
      await pumpButton(tester);
      await park(tester);
      expect(_ringShown(tester), isTrue);

      on.value = true;
      await tester.pumpAndSettle();
      expect(_ringShown(tester), isFalse);
    });

    testWidgets("does not show for the control's own focus", (tester) async {
      _useHighlight(FocusHighlightStrategy.alwaysTraditional);
      await pumpButton(tester);

      await _focus(tester, find.text('Go'));
      await tester.pumpAndSettle();

      expect(_ringShown(tester), isFalse);
    });

    testWidgets('does not show for touch', (tester) async {
      _useHighlight(FocusHighlightStrategy.alwaysTouch);
      await pumpButton(tester);

      await park(tester);

      expect(_ringShown(tester), isFalse);
    });

    testWidgets('does not show after a mouse press, until the next key '
        'press', (tester) async {
      _useHighlight(FocusHighlightStrategy.alwaysTraditional);
      await pumpButton(tester);
      await _focus(tester, find.text('Go'));
      final press = await tester.startGesture(
        tester.getBottomRight(find.byType(Scaffold)) - const Offset(10, 10),
        kind: PointerDeviceKind.mouse,
      );
      await press.up();

      on.value = false;
      await tester.pumpAndSettle();
      expect(_parkNode(tester).hasPrimaryFocus, isTrue);
      expect(_ringShown(tester), isFalse);

      await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(_ringShown(tester), isTrue);
    });
  });
}
