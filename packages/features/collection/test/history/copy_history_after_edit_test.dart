import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:game_collection/src/copies/copy_form.dart';
import 'package:game_collection/src/history/copy_history_section.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

import '../support/copy_form_harness.dart';
import '../support/list_items.dart';

class _MockCorrections extends Mock implements CopyCorrections {}

CopyRevision _version(String id, String note) => CopyRevision(
  id: id,
  createdAt: DateTime.utc(2026, 4, 2),
  values: CollectionCopy(id: 'c1', note: note),
);

/// Pins that an edit made on a copy's page shows in its earlier versions
/// (#1134): the server keeps what the copy said before each edit, and that is
/// the version to restore to undo it.
void main() {
  late CopyFormHarness h;
  late _MockCorrections corrections;

  setUpAll(CopyFormHarness.registerFallbacks);

  setUp(() {
    h = CopyFormHarness();
    corrections = _MockCorrections();
    when(
      () => h.remote.updateCopy(
        any(),
        any(),
        set: any(named: 'set'),
        clear: any(named: 'clear'),
      ),
    ).thenAnswer((_) async => fullCopy.copyWith(note: 'Sleeved'));
  });

  tearDown(() => h.dispose());

  Widget page() => CopyScreen(
    repository: h.repository,
    remote: h.remote,
    sender: h.sender,
    session: h.lease,
    entryId: 'gc_1',
    copyId: 'c1',
    closeWithEntry: (_) => fail('nothing is removed here'),
    corrections: corrections,
  );

  group('an edit of a copy gone elsewhere, its sheet up', () {
    final sold = fullCopy.copyWith(
      removedAt: DateTime.utc(2026, 5, 1, 10),
      removedOn: PartialDate.month(2026, 5),
      removeReason: GameRemovalReason.sold,
    );

    setUp(() {
      when(
        () => corrections.versionsOf('gc_1', 'c1'),
      ).thenAnswer((_) async => const []);
      when(
        () => h.remote.updateCopy(
          any(),
          any(),
          set: any(named: 'set'),
          clear: any(named: 'clear'),
        ),
      ).thenAnswer(
        (_) => Future.error(const GameCollectionCopyNotFoundException('gone')),
      );
    });

    /// Every live node of the semantics tree, its words by its id, over the
    /// frames that follow.
    Future<void> hear(WidgetTester tester, Map<int, String> live) async {
      for (var frame = 0; frame < 40; frame++) {
        await tester.pump(const Duration(milliseconds: 25));
        for (final node
            in find.semantics
                .byPredicate(
                  (node) =>
                      node.getSemanticsData().flagsCollection.isLiveRegion,
                )
                .evaluate()) {
          live[node.id] = node.label;
        }
      }
    }

    /// Opens the page and its edit sheet, from the keyboard, and sends an edit
    /// the server refuses as gone, which takes the copy out of the store.
    Future<Map<int, String>> refuse(
      WidgetTester tester, {
      void Function()? whileUp,
    }) async {
      h.entries.add(listItem('gc_1', title: 'Wingspan', quantity: 2));
      h.copies.add([fullCopy, const CollectionCopy(id: 'another')]);
      await h.push(tester, page());
      Focus.of(tester.element(find.text('Edit'))).requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await type(tester, CopyForm.noteKey, 'Sleeved');
      await tester.ensureVisible(find.byKey(CopyForm.submitKey));
      await tester.pumpAndSettle();
      final live = <int, String>{};
      await tester.tap(find.byKey(CopyForm.submitKey));
      await hear(tester, live);
      h.copies.add(const [CollectionCopy(id: 'another')]);
      await hear(tester, live);
      whileUp?.call();
      await hear(tester, live);
      return live;
    }

    bool focused(WidgetTester tester, String text) =>
        Focus.of(tester.element(find.text(text))).hasPrimaryFocus;

    testWidgets('closes onto the copy as the server has it, said once, with '
        'the focus on its correction', (tester) async {
      final semantics = tester.ensureSemantics();
      when(
        () => corrections.copiesOf('gc_1'),
      ).thenAnswer((_) async => [sold, const CollectionCopy(id: 'another')]);

      final live = await refuse(tester);

      expectSheet(tester, open: false);
      expect(find.byKey(CopyScreen.goneKey), findsNothing);
      expect(
        live.values.where((label) => label.contains('Removed May 2026')),
        ['Removed May 2026, Sold'],
      );
      expect(focused(tester, 'I never had this copy'), isTrue);
      semantics.dispose();
    });

    testWidgets('hands the focus on once a look-up still out when it closes '
        'answers', (tester) async {
      final answer = Completer<List<CollectionCopy>>();
      when(
        () => corrections.copiesOf('gc_1'),
      ).thenAnswer((_) => answer.future);

      await refuse(tester);
      expectSheet(tester, open: false);
      expect(find.byKey(CopyScreen.loadingKey), findsOneWidget);

      answer.complete([sold]);
      await tester.pumpAndSettle();

      expect(focused(tester, 'I never had this copy'), isTrue);
    });

    testWidgets('closes onto the gone state, said once, with the focus on the '
        "way back, where the server hasn't the copy either", (tester) async {
      final semantics = tester.ensureSemantics();
      when(
        () => corrections.copiesOf('gc_1'),
      ).thenAnswer((_) async => const [CollectionCopy(id: 'another')]);

      final live = await refuse(tester);

      expectSheet(tester, open: false);
      expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
      expect(
        live.values.where((label) => label.contains(goneTitle)),
        ['$goneTitle\n$goneBody'],
      );
      expect(focused(tester, backText), isTrue);
      semantics.dispose();
    });

    testWidgets('closes onto the gone state where the server still owns the '
        'copy, as when its removal waits here', (tester) async {
      when(
        () => corrections.copiesOf('gc_1'),
      ).thenAnswer((_) async => [fullCopy]);

      await refuse(tester);

      expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
      expect(find.byKey(CopyScreen.correctionKey), findsNothing);
      expect(focused(tester, backText), isTrue);
    });
  });

  group('the take-back dialog, closed over a copy gone elsewhere', () {
    final sold = fullCopy.copyWith(
      removedAt: DateTime.utc(2026, 5, 1, 10),
      removedOn: PartialDate.month(2026, 5),
      removeReason: GameRemovalReason.sold,
    );

    setUp(() {
      when(
        () => corrections.versionsOf('gc_1', 'c1'),
      ).thenAnswer((_) async => const []);
    });

    /// Opens the page and the take-back's dialog from the keyboard, takes the
    /// copy out of the store while it is up, and cancels it.
    Future<void> cancelOverGone(
      WidgetTester tester, {
      Future<void> Function()? whileUp,
    }) async {
      h.entries.add(listItem('gc_1', title: 'Wingspan', quantity: 2));
      h.copies.add([fullCopy, const CollectionCopy(id: 'another')]);
      await h.push(tester, page());
      await tester.ensureVisible(find.text('I never had this copy'));
      Focus.of(
        tester.element(find.text('I never had this copy')),
      ).requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byKey(CopyScreen.takeBackCancelKey), findsOneWidget);

      // Removed on another device, and hydrated here.
      h.copies.add(const [CollectionCopy(id: 'another')]);
      await tester.pump();
      await tester.pump();
      await whileUp?.call();

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(CopyScreen.takeBackCancelKey), findsNothing);
    }

    bool focused(WidgetTester tester, String text) =>
        Focus.of(tester.element(find.text(text))).hasPrimaryFocus;

    testWidgets("hands the focus to the server's copy's correction", (
      tester,
    ) async {
      when(
        () => corrections.copiesOf('gc_1'),
      ).thenAnswer((_) async => [sold, const CollectionCopy(id: 'another')]);

      await cancelOverGone(tester);

      expect(find.text('Removed May 2026 · Sold'), findsOneWidget);
      expect(focused(tester, 'I never had this copy'), isTrue);
    });

    testWidgets('hands it on once a look-up answered after it showed '
        'loading', (tester) async {
      final answer = Completer<List<CollectionCopy>>();
      when(
        () => corrections.copiesOf('gc_1'),
      ).thenAnswer((_) => answer.future);

      await cancelOverGone(
        tester,
        whileUp: () async {
          answer.complete([sold, const CollectionCopy(id: 'another')]);
          await tester.pumpAndSettle();
        },
      );

      expect(focused(tester, 'I never had this copy'), isTrue);
    });

    testWidgets("hands it to the way back where the server hasn't the "
        'copy', (tester) async {
      when(
        () => corrections.copiesOf('gc_1'),
      ).thenAnswer((_) async => const [CollectionCopy(id: 'another')]);

      await cancelOverGone(tester);

      expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
      expect(focused(tester, backText), isTrue);
    });
  });

  testWidgets('an edit reads them again, and the version it kept heads the '
      'list', (tester) async {
    tester.view.physicalSize = const Size(800, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final first = _version('rev_1', 'First');
    when(
      () => corrections.versionsOf('gc_1', 'c1'),
    ).thenAnswer((_) async => [first]);
    h.entries.add(listItem('gc_1', title: 'Wingspan'));
    h.copies.add([fullCopy]);
    await h.push(
      tester,
      CopyScreen(
        repository: h.repository,
        remote: h.remote,
        sender: h.sender,
        session: h.lease,
        entryId: 'gc_1',
        copyId: 'c1',
        closeWithEntry: (_) => fail('nothing is removed here'),
        corrections: corrections,
      ),
    );
    expect(find.text('Version 1 of 1'), findsOneWidget);

    await tapInView(tester, find.byKey(CopyScreen.editKey));
    await type(tester, CopyForm.noteKey, 'Sleeved');
    // Only a read made from here on, once the editor is open, finds the
    // version the save keeps.
    when(() => corrections.versionsOf('gc_1', 'c1')).thenAnswer(
      (_) async => [_version('rev_2', 'Before the edit'), first],
    );
    await submit(tester);
    await tester.pumpAndSettle();

    verify(() => corrections.versionsOf('gc_1', 'c1')).called(2);
    expect(find.text('Version 1 of 2'), findsOneWidget);
    expect(find.text('Version 2 of 2'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Note: Before the edit')).dy,
      lessThan(tester.getTopLeft(find.text('Note: First')).dy),
    );
    expect(find.byKey(CopyHistorySection.restoreKey('rev_2')), findsOneWidget);
  });

  testWidgets('an edit that lands as the page goes offline reads them again '
      'once it is back online', (tester) async {
    tester.view.physicalSize = const Size(800, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final first = _version('rev_1', 'First');
    when(
      () => corrections.versionsOf('gc_1', 'c1'),
    ).thenAnswer((_) async => [first]);
    final saved = Completer<CollectionCopy>();
    when(
      () => h.remote.updateCopy(
        any(),
        any(),
        set: any(named: 'set'),
        clear: any(named: 'clear'),
      ),
    ).thenAnswer((_) => saved.future);
    h.entries.add(listItem('gc_1', title: 'Wingspan'));
    h.copies.add([fullCopy]);
    await h.push(tester, page());
    expect(find.text('Version 1 of 1'), findsOneWidget);

    await tapInView(tester, find.byKey(CopyScreen.editKey));
    await type(tester, CopyForm.noteKey, 'Sleeved');
    await tester.ensureVisible(find.byKey(CopyForm.submitKey));
    await tester.pumpAndSettle();
    // The save's spinner never settles while it is out.
    await tester.tap(find.byKey(CopyForm.submitKey));
    await tester.pump();
    h.offline.value = true;
    await tester.pump();
    when(() => corrections.versionsOf('gc_1', 'c1')).thenAnswer(
      (_) async => [_version('rev_2', 'Before the edit'), first],
    );
    saved.complete(fullCopy.copyWith(note: 'Sleeved'));
    await tester.pumpAndSettle();
    verify(() => corrections.versionsOf('gc_1', 'c1')).called(1);

    h.offline.value = false;
    await tester.pumpAndSettle();

    verify(() => corrections.versionsOf('gc_1', 'c1')).called(1);
    expect(find.text('Version 1 of 2'), findsOneWidget);
  });
}
