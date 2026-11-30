import 'dart:ui' show Tristate;

import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_catalog/src/widgets/catalog_fold_section.dart';

import '../support/catalog_app.dart';

/// A section whose folded state the test holds, as a pop-up would.
class _Host extends StatefulWidget {
  const _Host({required this.initiallyFolded, this.onChanged});

  final bool initiallyFolded;
  final ValueChanged<bool>? onChanged;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late bool folded = widget.initiallyFolded;

  void fold() => setState(() => folded = true);

  void unfold() => setState(() => folded = false);

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextButton(onPressed: () {}, child: const Text('Before')),
      CatalogFoldSection(
        title: 'Catan',
        spokenTitle: 'Catan, 12 expansions',
        folded: folded,
        onFoldedChanged: (value) {
          widget.onChanged?.call(value);
          setState(() => folded = value);
        },
        child: TextButton(onPressed: () {}, child: const Text('Inside')),
      ),
    ],
  );
}

void main() {
  Future<_HostState> pumpHost(
    WidgetTester tester, {
    bool folded = false,
    ValueChanged<bool>? onChanged,
    bool reduceMotion = false,
  }) async {
    Widget body = _Host(initiallyFolded: folded, onChanged: onChanged);
    if (reduceMotion) {
      body = Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: _Host(initiallyFolded: folded, onChanged: onChanged),
        ),
      );
    }
    await tester.pumpWidget(catalogApp(Scaffold(body: body)));
    await tester.pumpAndSettle();
    return tester.state<_HostState>(find.byType(_Host));
  }

  Finder heading() => find.descendant(
    of: find.byType(CatalogFoldSection),
    matching: find.byKey(CatalogFoldSection.headingKey),
  );

  /// The heading's focus node: the nearest focus above its title.
  FocusNode headingNode(WidgetTester tester) =>
      Focus.of(tester.element(find.text('Catan')));

  testWidgets('heading reads expanded state', (tester) async {
    final handle = tester.ensureSemantics();
    final changes = <bool>[];
    final host = await pumpHost(tester, onChanged: changes.add);

    var node = tester.getSemantics(heading()).getSemanticsData();
    expect(node.label, 'Catan, 12 expansions');
    expect(node.flagsCollection.isButton, isTrue);
    expect(node.flagsCollection.isExpanded, Tristate.isTrue);
    expect(find.text('Inside'), findsOneWidget);

    await tester.tap(heading());
    await tester.pumpAndSettle();
    expect(changes, [true]);
    expect(host.folded, isTrue);

    node = tester.getSemantics(heading()).getSemanticsData();
    expect(node.flagsCollection.isExpanded, Tristate.isFalse);
    // Dropped from the tree while folded.
    expect(find.text('Inside'), findsNothing);
    handle.dispose();
  });

  testWidgets('the drawn title speaks once, as the spoken title', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpHost(tester);

    expect(find.bySemanticsLabel('Catan, 12 expansions'), findsOneWidget);
    expect(find.bySemanticsLabel('Catan'), findsNothing);
    handle.dispose();
  });

  for (final reduceMotion in [false, true]) {
    testWidgets('folding with focus inside moves focus to the heading'
        '${reduceMotion ? ', under reduced motion' : ''}', (tester) async {
      final host = await pumpHost(tester, reduceMotion: reduceMotion);
      final inside = Focus.of(tester.element(find.text('Inside')))
        ..requestFocus();
      await tester.pump();
      expect(inside.hasPrimaryFocus, isTrue);

      host.fold();
      await tester.pumpAndSettle();

      expect(find.text('Inside'), findsNothing);
      expect(headingNode(tester).hasPrimaryFocus, isTrue);
    });
  }

  testWidgets('a screen reader folding the section from inside moves focus '
      'to the heading', (tester) async {
    final handle = tester.ensureSemantics();
    final host = await pumpHost(tester);
    final inside = Focus.of(tester.element(find.text('Inside')))
      ..requestFocus();
    await tester.pump();
    expect(inside.hasPrimaryFocus, isTrue);

    // A screen reader's activation moves no input focus by itself.
    tester.semantics.tap(find.semantics.byLabel('Catan, 12 expansions'));
    await tester.pumpAndSettle();

    expect(host.folded, isTrue);
    expect(headingNode(tester).hasPrimaryFocus, isTrue);
    handle.dispose();
  });

  testWidgets('folding with focus elsewhere leaves it there', (tester) async {
    final host = await pumpHost(tester);
    final before = Focus.of(tester.element(find.text('Before')))
      ..requestFocus();
    await tester.pump();

    host.fold();
    await tester.pumpAndSettle();

    expect(before.hasPrimaryFocus, isTrue);
  });

  testWidgets('unfolding moves no focus', (tester) async {
    final host = await pumpHost(tester, folded: true);
    final before = Focus.of(tester.element(find.text('Before')))
      ..requestFocus();
    await tester.pump();

    host.unfold();
    await tester.pumpAndSettle();

    expect(find.text('Inside'), findsOneWidget);
    expect(before.hasPrimaryFocus, isTrue);
  });

  testWidgets('Enter on the focused heading folds it, and focus stays', (
    tester,
  ) async {
    final host = await pumpHost(tester);
    headingNode(tester).requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(host.folded, isTrue);
    expect(headingNode(tester).hasPrimaryFocus, isTrue);
  });

  testWidgets('a focused heading is ringed', (tester) async {
    await pumpHost(tester);

    expect(await keyboardFocusShowsRing(tester, find.text('Catan')), isTrue);
  });

  testWidgets('reduced motion builds no AnimatedSize', (tester) async {
    final host = await pumpHost(tester, reduceMotion: true);
    expect(find.byType(AnimatedSize), findsNothing);
    expect(find.text('Inside'), findsOneWidget);

    host.fold();
    await tester.pump();

    expect(find.byType(AnimatedSize), findsNothing);
    expect(find.text('Inside'), findsNothing);
    // The chevron turns at once, with nothing left to settle.
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('with motion, the fold animates its size', (tester) async {
    await pumpHost(tester);

    expect(find.byType(AnimatedSize), findsOneWidget);
  });
}
