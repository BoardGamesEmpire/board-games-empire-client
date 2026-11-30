@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:bge_test_support/widgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/ui.dart';

const _groupLabel = 'Your vote';

JSObject get _document => globalContext['document']! as JSObject;

/// The element that has the browser's focus.
JSObject? get _active => _document['activeElement'] as JSObject?;

String? _attribute(JSObject? element, String name) =>
    (element?.callMethod('getAttribute'.toJS, name.toJS) as JSString?)?.toDart;

/// Counts the times an element of the page loses the browser's focus, from
/// now until the test ends. `activeElement` says only where focus is now: not
/// that it left in between and came back.
int Function() _countBlurs() {
  var blurs = 0;
  final listener = ((JSObject _) {
    blurs++;
  }).toJS;
  _document.callMethod('addEventListener'.toJS, 'focusout'.toJS, listener);
  addTearDown(
    () => _document.callMethod(
      'removeEventListener'.toJS,
      'focusout'.toJS,
      listener,
    ),
  );
  return () => blurs;
}

/// The park's own focus node: the nearest one above its child.
FocusNode _parkNode(WidgetTester tester) => Focus.of(
  tester.element(
    find.byWidget(tester.widget<BgeFocusPark>(find.byType(BgeFocusPark)).child),
  ),
);

/// A turn of the browser's event loop, with a frame either side: what the
/// engine sends the framework from a browser focus event runs outside the
/// test's fake clock.
Future<void> _turn(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
}

Widget _button({required bool on}) =>
    FilledButton(onPressed: on ? () {} : null, child: const Text('Go'));

Widget _switchTile({required bool on}) => BgeRowFocusRing(
  builder: (context, row) => SwitchListTile(
    title: const Text('Go'),
    value: false,
    focusNode: row.focusNode,
    onFocusChange: row.onFocusChange,
    onChanged: on ? (_) {} : null,
  ),
);

Widget _leaveRow({required bool on}) => _LeaveRow(on: on);

/// The shape of the household's Leave row: a plain tile under a semantics
/// node of its own, which keeps the button role off and on, and is no
/// container.
class _LeaveRow extends StatefulWidget {
  const _LeaveRow({required this.on});

  final bool on;

  @override
  State<_LeaveRow> createState() => _LeaveRowState();
}

class _LeaveRowState extends State<_LeaveRow> {
  final FocusNode _row = FocusNode();

  @override
  void dispose() {
    _row.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final on = widget.on;
    return ListenableBuilder(
      listenable: _row,
      builder: (context, tile) => Semantics(
        button: true,
        enabled: on,
        focused: on ? _row.hasPrimaryFocus : null,
        label: 'Go',
        onTap: on ? () {} : null,
        onFocus: on ? _row.requestFocus : null,
        excludeSemantics: true,
        child: tile,
      ),
      child: BgeRowFocusRing(
        focusNode: _row,
        builder: (context, row) => ListTile(
          title: const Text('Go'),
          focusNode: row.focusNode,
          onFocusChange: row.onFocusChange,
          enabled: on,
          onTap: row.onTap(() {}),
        ),
      ),
    );
  }
}

Widget _segments({required bool on}) => SegmentedButton<int>(
  segments: const [
    ButtonSegment(value: 1, label: Text('One')),
    ButtonSegment(value: 2, label: Text('Go')),
  ],
  selected: const {1},
  onSelectionChanged: on ? (_) {} : null,
);

/// What [control] builds, on or off, in a park as a caller wraps it: merged
/// with it, the merged node saying not enabled itself where [saysDisabled],
/// or, with a [parkedLabel], as a group. It sits between two buttons, under
/// the app's selection region as on a desktop browser.
Widget _page(
  ValueListenable<bool> on,
  Widget Function({required bool on}) control, {
  String? parkedLabel,
  bool saysDisabled = false,
}) => MaterialApp(
  theme: pointerPlatformTheme(),
  builder: underSelectionRegion,
  home: Scaffold(
    body: ValueListenableBuilder<bool>(
      valueListenable: on,
      builder: (context, on, _) => Column(
        children: [
          TextButton(onPressed: () {}, child: const Text('Before')),
          if (parkedLabel == null)
            MergeSemantics(
              child: Semantics(
                enabled: saysDisabled && !on ? false : null,
                child: BgeFocusPark(child: control(on: on)),
              ),
            )
          else
            BgeFocusPark(
              parkedLabel: parkedLabel,
              child: control(on: on),
            ),
          TextButton(onPressed: () {}, child: const Text('After')),
        ],
      ),
    ),
  ),
);

/// `BgeFocusPark` on the real web engine with its semantics tree on, the
/// state a screen-reader user is in (#741): the browser's focus stays on the
/// element it was on. Here, not in `ui`, whose test configuration doesn't
/// compile for a browser.
void main() {
  late ValueNotifier<bool> on;

  setUpAll(() {
    // The engine's placeholder turns its semantics tree on, as a screen
    // reader does, and it stays on for the rest of the page's life.
    (_document.callMethod(
      'querySelector'.toJS,
      'flt-semantics-placeholder'.toJS,
    ) as JSObject?)?.callMethod('click'.toJS);
  });

  setUp(() => on = ValueNotifier(true));
  tearDown(() => on.dispose());

  /// Pumps [page] with the browser's focus in it, tabs to the control, and
  /// returns its focus node.
  Future<FocusNode> tabToControl(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(page);
    await tester.pumpAndSettle();
    (_document.callMethod('querySelector'.toJS, 'flutter-view'.toJS)!
            as JSObject)
        .callMethod('focus'.toJS);
    await _turn(tester);
    final stop = Focus.of(tester.element(find.text('Go')));
    for (var i = 0; i < 10 && !stop.hasPrimaryFocus; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(stop.hasPrimaryFocus, isTrue);
    await _turn(tester);
    return stop;
  }

  /// A test with the semantics tree held on for its body.
  void parkTest(String description, WidgetTesterCallback body) =>
      testWidgets(description, (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await body(tester);
        } finally {
          handle.dispose();
        }
        // The engine clears what it announced on timers the fake clock owns.
        await tester.pump(const Duration(milliseconds: 300));
      });

  for (final (name, role, control, saysDisabled) in [
    ('button', 'button', _button, false),
    ('switch tile', 'switch', _switchTile, false),
    // As a DataGateway's capability switch is.
    ('switch tile whose merged node says so', 'switch', _switchTile, true),
    ('plain tile with a constant role', 'button', _leaveRow, false),
  ]) {
    parkTest("a $name turned off under focus keeps the browser's focus on "
        'its element, which says disabled, and has it still when on again', (
      tester,
    ) async {
      final stop = await tabToControl(
        tester,
        _page(on, control, saysDisabled: saysDisabled),
      );
      final element = _active;
      expect(_attribute(element, 'id'), startsWith('flt-semantic-node-'));
      final blurs = _countBlurs();
      expect(_attribute(_active, 'role'), role);
      expect(_attribute(_active, 'aria-disabled'), isNot('true'));

      on.value = false;
      await _turn(tester);

      expect(_parkNode(tester).hasPrimaryFocus, isTrue);
      expect(_active, same(element));
      expect(blurs(), 0);
      expect(_attribute(_active, 'role'), role);
      expect(_attribute(_active, 'aria-disabled'), 'true');

      on.value = true;
      await _turn(tester);

      expect(stop.hasPrimaryFocus, isTrue);
      expect(_active, same(element));
      expect(blurs(), 0);
      expect(_attribute(_active, 'aria-disabled'), isNot('true'));
    });
  }

  parkTest("a group turned off under focus keeps the browser's focus on the "
      "segment's element: the park's own node is round it parked or not, so "
      'the element is never moved', (tester) async {
    final stop = await tabToControl(
      tester,
      _page(on, _segments, parkedLabel: _groupLabel),
    );
    final element = _active;
    expect(_attribute(element, 'id'), startsWith('flt-semantic-node-'));
    final blurs = _countBlurs();

    on.value = false;
    await _turn(tester);

    expect(_parkNode(tester).hasPrimaryFocus, isTrue);
    expect(_active, same(element));
    expect(blurs(), 0);
    expect(_attribute(_active, 'aria-disabled'), 'true');
    // The park's node, named while parked, is the element round it.
    final group = _active!['parentElement'] as JSObject?;
    expect(_attribute(group, 'role'), 'group');
    expect(_attribute(group, 'aria-label'), _groupLabel);

    on.value = true;
    await _turn(tester);

    expect(stop.hasPrimaryFocus, isTrue);
    expect(_active, same(element));
    expect(blurs(), 0);
    expect(_attribute(_active, 'aria-disabled'), isNot('true'));
  });
}
