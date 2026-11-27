import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_catalog/src/bloc/game_search_state.dart';
import 'package:game_catalog/src/expansions/expansion_checklist_cubit.dart';
import 'package:game_catalog/src/picks/import_picks_bar.dart';
import 'package:game_catalog/src/picks/import_picks_cubit.dart';
import 'package:game_catalog/src/picks/import_picks_state.dart';
import 'package:network_interface/network_interface.dart';

import '../support/catalog_app.dart';
import '../support/fake_games_remote.dart';

GameSearchSourceHit pickable(String externalId) => GameSearchSourceHit(
  source: const GameSearchSource(id: 'dg_bgg'),
  hit: hit(externalId),
);

void main() {
  late ImportPicksCubit picks;
  late int imports;
  late int cancels;

  /// The number in the next game [pick] picks.
  late int next;

  setUp(() {
    imports = 0;
    cancels = 0;
    next = 0;
    final remote = FakeGamesRemote();
    picks = ImportPicksCubit(
      newChecklist: (pick) => ExpansionChecklistCubit(
        remote: remote,
        target: GameExpansionsTarget.dataGateway(
          gatewayId: pick.source.id,
          externalId: pick.hit.externalId,
        ),
        tickOnServer: false,
      ),
    )..startSelecting();
  });

  tearDown(() => picks.close());

  Future<void> showBar(WidgetTester tester) async {
    await tester.pumpWidget(
      catalogApp(
        Scaffold(
          body: BlocProvider.value(
            value: picks,
            child: ImportPicksBar(
              onImport: () => imports++,
              onCancel: () {
                cancels++;
                picks.stopSelecting();
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// Picks [count] more games through the cubit, as rows of the screen
  /// would, and lets the bar build what they changed: the cubit's states
  /// arrive in a microtask, after a lone pump would have drawn its frame.
  Future<void> pick(WidgetTester tester, int count) async {
    for (var n = 0; n < count; n++) {
      picks.toggle(pickable('x_${next++}'));
    }
    await tester.pumpAndSettle();
  }

  /// The focus node of the control [key] names.
  FocusNode focusOf(WidgetTester tester, Key key) => Focus.of(
    tester.element(
      find.descendant(of: find.byKey(key), matching: find.byType(Text)),
    ),
  );

  String? textOf(WidgetTester tester, Finder finder) => tester
      .widget<Text>(
        find.descendant(of: finder, matching: find.byType(Text)).first,
      )
      .data;

  testWidgets('counts the picks against the limit', (tester) async {
    await showBar(tester);
    expect(
      tester.widget<Text>(find.byKey(ImportPicksBar.countKey)).data,
      '0 of 10 picked',
    );

    await pick(tester, 3);

    expect(
      tester.widget<Text>(find.byKey(ImportPicksBar.countKey)).data,
      '3 of 10 picked',
    );
    expect(
      textOf(tester, find.byKey(ImportPicksBar.importKey)),
      'Import 3 games',
    );
  });

  // A screen reader's tap on Clear or a row moves no input focus, so the
  // picks can empty while Import has it. A disabled button would drop it, so
  // Import is inert instead (STYLE_GUIDE §5, #595).
  testWidgets('Import is inert at 0 picks, and a pick wakes it', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await showBar(tester);

    final node = tester
        .getSemantics(find.byKey(ImportPicksBar.importKey))
        .getSemanticsData();
    expect(node.label, 'Import 0 games');
    expect(node.flagsCollection.isButton, isTrue);
    expect(node.flagsCollection.isEnabled, Tristate.isFalse);
    expect(node.hasAction(SemanticsAction.tap), isFalse);
    expect(node.hasAction(SemanticsAction.focus), isTrue);

    await tester.tap(find.byKey(ImportPicksBar.importKey));
    await tester.pump();
    expect(imports, 0);

    await pick(tester, 1);
    expect(
      tester
          .getSemantics(find.byKey(ImportPicksBar.importKey))
          .getSemanticsData()
          .flagsCollection
          .isEnabled,
      Tristate.isTrue,
    );
    await tester.tap(find.byKey(ImportPicksBar.importKey));
    await tester.pump();
    expect(imports, 1);
    handle.dispose();
  });

  testWidgets('Import keeps its focus as a screen reader empties the picks, '
      'and wakes again with it', (tester) async {
    final handle = tester.ensureSemantics();
    await showBar(tester);
    await pick(tester, 2);
    final import = focusOf(tester, ImportPicksBar.importKey)..requestFocus();
    await tester.pump();
    expect(import.hasPrimaryFocus, isTrue);

    // A screen reader's double-tap on Clear: the semantics action, with no
    // pointer and no focus change.
    tester.semantics.tap(find.semantics.byLabel('Clear'));
    await tester.pumpAndSettle();
    expect(picks.state, const ImportPicksState(selecting: true));
    expect(import.hasPrimaryFocus, isTrue, reason: 'inert, not disabled');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(imports, 0);

    await pick(tester, 1);
    expect(import.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(imports, 1);
    handle.dispose();
  });

  testWidgets('Clear is inert at 0 picks: a stop that does nothing', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await showBar(tester);

    final node = tester
        .getSemantics(find.byKey(ImportPicksBar.clearKey))
        .getSemanticsData();
    expect(node.label, 'Clear');
    expect(node.flagsCollection.isEnabled, Tristate.isFalse);
    // Still a focus stop, which its own press, emptying the picks, keeps.
    expect(node.hasAction(SemanticsAction.focus), isTrue);

    final clear = focusOf(tester, ImportPicksBar.clearKey)..requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(clear.hasPrimaryFocus, isTrue);
    expect(picks.state, const ImportPicksState(selecting: true));
    handle.dispose();
  });

  testWidgets('Clear drops the picks, stays in Select mode, and keeps its '
      'focus', (tester) async {
    await showBar(tester);
    await pick(tester, 2);

    final clear = focusOf(tester, ImportPicksBar.clearKey)..requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(picks.state, const ImportPicksState(selecting: true));
    expect(clear.hasPrimaryFocus, isTrue, reason: 'inert, not disabled');
  });

  testWidgets('Cancel calls onCancel', (tester) async {
    await showBar(tester);
    await pick(tester, 2);

    await tester.tap(find.byKey(ImportPicksBar.cancelKey));
    await tester.pump();

    expect(cancels, 1);
    expect(picks.state, const ImportPicksState());
  });

  testWidgets('the limit note is a live region', (tester) async {
    final handle = tester.ensureSemantics();
    await showBar(tester);
    await pick(tester, ImportPicksCubit.maxPicks - 1);
    expect(find.byKey(ImportPicksBar.limitNoteKey), findsNothing);

    await pick(tester, 1);

    final note = find.byKey(ImportPicksBar.limitNoteKey);
    expect(note, findsOneWidget);
    expect(
      tester.getSemantics(note),
      isSemantics(
        label: 'Up to 10 games can be imported at once.',
        isLiveRegion: true,
      ),
    );

    // Unpicking one makes room, and the note goes.
    picks.toggle(pickable('x_0'));
    await tester.pumpAndSettle();
    expect(note, findsNothing);
    handle.dispose();
  });
}
