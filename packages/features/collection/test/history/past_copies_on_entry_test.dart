import 'dart:async';

import 'package:bge_test_support/session.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/copies_section.dart';
import 'package:game_collection/src/history/past_copies_section.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/fake_copies.dart';
import '../support/list_items.dart';

class _MockRepository extends Mock implements GameCollectionRepository {}

class _MockSender extends Mock implements SyncOperationSender {}

class _MockCorrections extends Mock implements CopyCorrections {}

final _deletedAt = DateTime.utc(2026, 5, 1, 10, 0, 0, 7);

final _withGame = CollectionCopy(
  id: 'with_game',
  removedAt: _deletedAt,
  removedOn: PartialDate.day(2026, 5, 1),
  removeReason: GameRemovalReason.sold,
);

GameCollectionWithSummary _serverEntry({DateTime? deletedAt}) => (
  snapshot: CollectionEntrySnapshot(
    entry: listItem('gc_1').entry.copyWith(
      deletedAt: deletedAt,
      quantity: deletedAt == null ? 1 : 0,
    ),
    copies: const [],
  ),
  summary: const PlatformGameSummary(
    id: 'pg-gc_1',
    platformId: 'plat-1',
    platformName: 'Board game',
    game: GameSummary(id: 'g-1', title: 'Wingspan'),
  ),
);

/// Pins where "Past copies" sits on a collection entry's page (#1134): under
/// the copies of a live entry, and on the gone view once the server's read
/// has the entry removed, where a copy that went with the game says so.
void main() {
  late _MockRepository repository;
  late _MockCorrections corrections;
  late StreamController<GameCollectionListItem?> watch;
  late FakeCopies copies;
  late List<PastCopy> opened;

  setUp(() {
    repository = _MockRepository();
    corrections = _MockCorrections();
    watch = StreamController<GameCollectionListItem?>.broadcast();
    copies = FakeCopies();
    opened = [];
    when(
      () => repository.watchCollectionListItem('gc_1'),
    ).thenAnswer((_) => watch.stream);
    when(() => repository.watchCopies('gc_1'))
        .thenAnswer((_) => copies.watch());
    when(() => repository.reconciledCollectionEntryId(any())).thenReturn(null);
    when(() => repository.reconciledCopyId(any())).thenReturn(null);
    when(
      () => corrections.copiesOf('gc_1'),
    ).thenAnswer((_) async => [_withGame]);
  });

  tearDown(() {
    unawaited(watch.close());
    unawaited(copies.close());
  });

  Widget app({ThemeData? theme}) => MaterialApp(
    theme: theme ?? BgeTheme.light(),
    localizationsDelegates: GameCollectionLocalizations.localizationsDelegates,
    supportedLocales: GameCollectionLocalizations.supportedLocales,
    home: CollectionEntryScreen(
      repository: repository,
      sender: _MockSender(),
      session: FakeSessionLease(),
      entryId: 'gc_1',
      corrections: corrections,
      onOpenPastCopy: (_, copy) => opened.add(copy),
    ),
  );

  Future<void> show(
    WidgetTester tester,
    GameCollectionListItem? item, {
    ThemeData? theme,
  }) async {
    copies.add(const [CollectionCopy(id: 'owned')]);
    await tester.pumpWidget(app(theme: theme));
    watch.add(item);
    await tester.pumpAndSettle();
  }

  Future<void> reveal(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(
      finder,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
  }

  testWidgets("a live entry lists them under its copies, and a live entry's "
      'copies went with no game', (tester) async {
    await show(tester, listItem('gc_1', title: 'Wingspan'));
    await reveal(tester, find.byKey(PastCopiesSection.rowKey('with_game')));

    expect(find.text('Removed May 1, 2026 · Sold'), findsOneWidget);
    verify(() => corrections.copiesOf('gc_1')).called(1);
    verifyNever(() => corrections.entryOf(any()));
  });

  testWidgets('the gone view lists them once the server has the entry '
      'removed, and a copy that went with the game says so', (tester) async {
    when(
      () => corrections.entryOf('gc_1'),
    ).thenAnswer((_) async => _serverEntry(deletedAt: _deletedAt));
    await show(tester, listItem('gc_1', title: 'Wingspan'));

    watch.add(null);
    await tester.pumpAndSettle();
    await reveal(tester, find.byKey(PastCopiesSection.rowKey('with_game')));

    expect(find.byKey(CollectionEntryScreen.goneKey), findsOneWidget);
    expect(
      find.text('Removed May 1, 2026 · Went with the game'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(PastCopiesSection.rowKey('with_game')));
    await tester.pumpAndSettle();
    expect(opened.single.entryDeletedAt, _deletedAt);
    expect(opened.single.title, 'Wingspan');
  });

  testWidgets("the gone view lists none where the server doesn't have the "
      'entry removed', (tester) async {
    when(() => corrections.entryOf('gc_1'))
        .thenAnswer((_) async => _serverEntry());
    await show(tester, listItem('gc_1', title: 'Wingspan'));

    watch.add(null);
    await tester.pumpAndSettle();

    expect(find.byKey(CollectionEntryScreen.goneKey), findsOneWidget);
    expect(find.byKey(PastCopiesSection.headingKey), findsNothing);
  });

  testWidgets('a game not on the server yet asks nothing, and says when they '
      'appear', (tester) async {
    await show(tester, listItem('gc_1', title: 'Wingspan', isLocalOnly: true));
    await reveal(
      tester,
      find.text('Past copies appear once this game has synced.'),
    );

    verifyZeroInteractions(corrections);
  });

  testWidgets('with nothing to read them through, there is no section', (
    tester,
  ) async {
    copies.add(const []);
    await tester.pumpWidget(
      MaterialApp(
        theme: BgeTheme.light(),
        localizationsDelegates:
            GameCollectionLocalizations.localizationsDelegates,
        supportedLocales: GameCollectionLocalizations.supportedLocales,
        home: CollectionEntryScreen(
          repository: repository,
          sender: _MockSender(),
          session: FakeSessionLease(),
          entryId: 'gc_1',
        ),
      ),
    );
    watch.add(listItem('gc_1'));
    await tester.pumpAndSettle();

    expect(find.byKey(PastCopiesSection.headingKey), findsNothing);
  });

  group('a copy the server has as past, held here as owned', () {
    const here = CollectionCopy(id: 'gone_here');
    final goneThere = here.copyWith(
      removedAt: DateTime.utc(2026, 5, 2),
      removedOn: PartialDate.month(2026, 5),
      removeReason: GameRemovalReason.sold,
    );

    setUp(() {
      when(
        () => corrections.copiesOf('gc_1'),
      ).thenAnswer((_) async => [goneThere]);
      when(() => corrections.readEntryAgain('gc_1')).thenAnswer((_) async {});
    });

    testWidgets('reads the entry again, so it leaves the copies', (
      tester,
    ) async {
      copies.add(const [CollectionCopy(id: 'owned'), here]);
      await tester.pumpWidget(app());
      watch.add(listItem('gc_1', title: 'Wingspan', quantity: 2));
      await tester.pumpAndSettle();

      verify(() => corrections.readEntryAgain('gc_1')).called(1);
    });

    testWidgets('reads nothing more while the entry has changes queued', (
      tester,
    ) async {
      copies.add(const [CollectionCopy(id: 'owned'), here]);
      await tester.pumpWidget(app());
      watch.add(
        listItem('gc_1', title: 'Wingspan', quantity: 2, isDirty: true),
      );
      await tester.pumpAndSettle();

      verify(() => corrections.copiesOf('gc_1')).called(1);
      verifyNever(() => corrections.readEntryAgain(any()));
    });

    testWidgets('reads nothing more where it holds none of them', (
      tester,
    ) async {
      copies.add(const [CollectionCopy(id: 'owned')]);
      await tester.pumpWidget(app());
      watch.add(listItem('gc_1', title: 'Wingspan'));
      await tester.pumpAndSettle();

      verify(() => corrections.copiesOf('gc_1')).called(1);
      verifyNever(() => corrections.readEntryAgain(any()));
    });
  });

  group('a past copy brought back on its page hands its focus on, back on '
      'the entry', () {
    const back = Key('test.back');
    final sold =
        const CollectionCopy(
          id: 'sold_one',
          release: CopyRelease(id: 'r1', editionName: 'Deluxe'),
        ).copyWith(
          removedAt: DateTime.utc(2026, 4, 2),
          removedOn: PartialDate.month(2026, 4),
          removeReason: GameRemovalReason.sold,
        );
    const owned = CollectionCopy(
      id: 'taken',
      release: CopyRelease(id: 'r2', editionName: 'Classic'),
    );
    final taken = owned.copyWith(retractedAt: DateTime.utc(2026, 5, 2));
    late List<CollectionCopy> serverHas;

    setUp(() {
      when(
        () => corrections.copiesOf('gc_1'),
      ).thenAnswer((_) async => serverHas);
    });

    Future<void> open(WidgetTester tester, List<CollectionCopy> past) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(800, 3000);
      addTearDown(tester.view.reset);
      serverHas = past;
      copies.add(const [CollectionCopy(id: 'owned')]);
      await tester.pumpWidget(
        MaterialApp(
          theme: BgeTheme.light(),
          localizationsDelegates:
              GameCollectionLocalizations.localizationsDelegates,
          supportedLocales: GameCollectionLocalizations.supportedLocales,
          home: CollectionEntryScreen(
            repository: repository,
            sender: _MockSender(),
            session: FakeSessionLease(),
            entryId: 'gc_1',
            onOpenCopy: (_, _) {},
            corrections: corrections,
            onOpenPastCopy: (context, _) => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (context) => Scaffold(
                  body: TextButton(
                    key: back,
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Back'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      watch.add(listItem('gc_1', title: 'Wingspan'));
      await tester.pumpAndSettle();
    }

    /// The node of the row [rowKey] keys.
    FocusNode focusOf(WidgetTester tester, Key rowKey) => Focus.of(
      tester.element(
        find
            .descendant(of: find.byKey(rowKey), matching: find.byType(Text))
            .first,
      ),
    );

    /// On the copy's page, the copy is owned again, [heldHere] the copies
    /// this device's store holds after; then Back to the entry.
    Future<void> bringBackAndReturn(
      WidgetTester tester, {
      required List<CollectionCopy> serverAfter,
      required List<CollectionCopy> heldHere,
    }) async {
      expect(find.byKey(back), findsOneWidget);
      serverHas = serverAfter;
      copies.add(heldHere);
      await tester.pump();
      await tester.tap(find.byKey(back));
      await tester.pumpAndSettle();
      expect(find.byKey(PastCopiesSection.rowKey('taken')), findsNothing);
    }

    testWidgets('from the keyboard, to the past copy before it', (
      tester,
    ) async {
      await open(tester, [sold, taken]);
      focusOf(tester, PastCopiesSection.rowKey('taken')).requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      await bringBackAndReturn(
        tester,
        serverAfter: [sold, owned],
        heldHere: const [
          CollectionCopy(id: 'owned'),
          owned,
        ],
      );

      expect(
        focusOf(tester, PastCopiesSection.rowKey('sold_one')).hasPrimaryFocus,
        isTrue,
      );
    });

    testWidgets("the last of them, to the copy's own row among the copies", (
      tester,
    ) async {
      await open(tester, [taken]);
      focusOf(tester, PastCopiesSection.rowKey('taken')).requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      await bringBackAndReturn(
        tester,
        serverAfter: [owned],
        heldHere: const [
          CollectionCopy(id: 'owned'),
          owned,
        ],
      );

      expect(
        focusOf(tester, CopiesSection.rowKey('taken')).hasPrimaryFocus,
        isTrue,
      );
    });

    testWidgets("opened by a screen reader's tap, which gave it no focus", (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await open(tester, [taken]);
      tester.semantics.tap(find.semantics.byLabel(RegExp('^Past copy 1 of 1')));
      await tester.pumpAndSettle();

      await bringBackAndReturn(
        tester,
        serverAfter: [owned],
        heldHere: const [
          CollectionCopy(id: 'owned'),
          owned,
        ],
      );

      expect(
        focusOf(tester, CopiesSection.rowKey('taken')).hasPrimaryFocus,
        isTrue,
      );
      semantics.dispose();
    });

    testWidgets("opened by a screen reader's tap, where the read as it closes "
        'fails, once Try again takes its row away', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester, [taken]);
      tester.semantics.tap(find.semantics.byLabel(RegExp('^Past copy 1 of 1')));
      await tester.pumpAndSettle();
      expect(find.byKey(back), findsOneWidget);
      when(
        () => corrections.copiesOf('gc_1'),
      ).thenThrow(const GameCollectionRemoteTransientException('down'));
      copies.add(const [CollectionCopy(id: 'owned'), owned]);
      await tester.pump();
      await tester.tap(find.byKey(back));
      await tester.pumpAndSettle();
      expect(find.byKey(PastCopiesSection.rowKey('taken')), findsOneWidget);

      serverHas = [owned];
      when(
        () => corrections.copiesOf('gc_1'),
      ).thenAnswer((_) async => serverHas);
      await tester.ensureVisible(find.byKey(PastCopiesSection.retryKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(PastCopiesSection.retryKey));
      await tester.pumpAndSettle();

      expect(find.byKey(PastCopiesSection.rowKey('taken')), findsNothing);
      expect(
        focusOf(tester, CopiesSection.rowKey('taken')).hasPrimaryFocus,
        isTrue,
      );
      semantics.dispose();
    });

    group("on a removed game's page, revived on the copy's page", () {
      final deletedAt = DateTime.utc(2026, 5, 1, 10);
      final withGame = owned.copyWith(
        removedAt: deletedAt,
        removedOn: PartialDate.day(2026, 5, 1),
        removeReason: GameRemovalReason.sold,
      );

      setUp(() {
        when(
          () => corrections.entryOf('gc_1'),
        ).thenAnswer((_) async => _serverEntry(deletedAt: deletedAt));
        when(
          () => corrections.readEntryAgain(any()),
        ).thenAnswer((_) async {});
      });

      /// The entry removed while open, so its page shows the gone view with
      /// its past copies.
      Future<void> openGone(WidgetTester tester) async {
        await open(tester, [withGame]);
        watch.add(null);
        await tester.pumpAndSettle();
        expect(find.byKey(CollectionEntryScreen.goneKey), findsOneWidget);
      }

      /// On the copy's page, the copy is restored, which brings the entry
      /// back while that page covers it; then Back.
      Future<void> reviveAndReturn(WidgetTester tester) async {
        expect(find.byKey(back), findsOneWidget);
        serverHas = [owned];
        copies.add(const [owned]);
        watch.add(listItem('gc_1', title: 'Wingspan'));
        await tester.pump();
        await tester.pump();
        await tester.tap(find.byKey(back));
        await tester.pumpAndSettle();
        expect(find.byKey(CollectionEntryScreen.goneKey), findsNothing);
      }

      testWidgets("from the keyboard, to the copy's own row among the "
          'copies', (tester) async {
        await openGone(tester);
        focusOf(tester, PastCopiesSection.rowKey('taken')).requestFocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        await reviveAndReturn(tester);

        expect(
          focusOf(tester, CopiesSection.rowKey('taken')).hasPrimaryFocus,
          isTrue,
        );
      });

      testWidgets("opened by a screen reader's tap, the same", (tester) async {
        final semantics = tester.ensureSemantics();
        await openGone(tester);
        tester.semantics.tap(
          find.semantics.byLabel(RegExp('^Past copy 1 of 1')),
        );
        await tester.pumpAndSettle();

        await reviveAndReturn(tester);

        expect(
          focusOf(tester, CopiesSection.rowKey('taken')).hasPrimaryFocus,
          isTrue,
        );
        semantics.dispose();
      });

      testWidgets('one only looked at, the entry revived later as the page '
          'is on top, moves no focus', (tester) async {
        await openGone(tester);
        focusOf(tester, PastCopiesSection.rowKey('taken')).requestFocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(back));
        await tester.pumpAndSettle();
        expect(find.byKey(CollectionEntryScreen.goneKey), findsOneWidget);

        // Brought back on another device, and hydrated here.
        serverHas = [owned];
        copies.add(const [owned]);
        watch.add(listItem('gc_1', title: 'Wingspan'));
        await tester.pumpAndSettle();

        expect(find.byKey(CollectionEntryScreen.goneKey), findsNothing);
        expect(
          focusOf(tester, CopiesSection.rowKey('taken')).hasPrimaryFocus,
          isFalse,
        );
      });
    });

    testWidgets('to "Add a copy" where its row has yet to come', (
      tester,
    ) async {
      await open(tester, [taken]);
      focusOf(tester, PastCopiesSection.rowKey('taken')).requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      await bringBackAndReturn(
        tester,
        serverAfter: [owned],
        heldHere: const [CollectionCopy(id: 'owned')],
      );

      expect(
        Focus.of(tester.element(find.text('Add a copy'))).hasPrimaryFocus,
        isTrue,
      );
    });

    testWidgets("opened by a screen reader's tap while a read from before "
        'was out, hands it on from the read made since, not that one', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      // The read from before lists as past a copy the store holds again.
      when(() => corrections.readEntryAgain('gc_1')).thenAnswer((_) async {});
      await open(tester, [taken]);
      Future<void> tapRow() async {
        tester.semantics.tap(
          find.semantics.byLabel(RegExp('^Past copy 1 of 1')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(back), findsOneWidget);
      }

      // Opened and closed once: the read that asks is still out as the row is
      // opened again.
      final out = Completer<List<CollectionCopy>>();
      when(() => corrections.copiesOf('gc_1')).thenAnswer((_) => out.future);
      await tapRow();
      await tester.tap(find.byKey(back));
      await tester.pumpAndSettle();
      await tapRow();

      when(
        () => corrections.copiesOf('gc_1'),
      ).thenAnswer((_) async => [owned]);
      copies.add(const [CollectionCopy(id: 'owned'), owned]);
      await tester.pump();
      await tester.tap(find.byKey(back));
      await tester.pumpAndSettle();
      // From before the copy was brought back.
      out.complete([taken]);
      await tester.pumpAndSettle();

      expect(find.byKey(PastCopiesSection.rowKey('taken')), findsNothing);
      expect(
        focusOf(tester, CopiesSection.rowKey('taken')).hasPrimaryFocus,
        isTrue,
      );
      semantics.dispose();
    });
  });

  group('the copy held here as owned and gone on the server, found after the '
      'read', () {
    const here = CollectionCopy(id: 'gone_here');
    final goneThere = here.copyWith(
      removedAt: DateTime.utc(2026, 5, 2),
      removedOn: PartialDate.month(2026, 5),
      removeReason: GameRemovalReason.sold,
    );

    setUp(() {
      when(
        () => corrections.copiesOf('gc_1'),
      ).thenAnswer((_) async => [goneThere]);
      when(() => corrections.readEntryAgain('gc_1')).thenAnswer((_) async {});
    });

    testWidgets('as the store comes to hold it, reads the entry again', (
      tester,
    ) async {
      copies.add(const [CollectionCopy(id: 'owned')]);
      await tester.pumpWidget(app());
      watch.add(listItem('gc_1', title: 'Wingspan'));
      await tester.pumpAndSettle();
      verifyNever(() => corrections.readEntryAgain(any()));

      copies.add(const [CollectionCopy(id: 'owned'), here]);
      await tester.pumpAndSettle();

      verify(() => corrections.copiesOf('gc_1')).called(1);
      verify(() => corrections.readEntryAgain('gc_1')).called(1);
    });

    testWidgets("as the entry's queued changes go, reads the entry again", (
      tester,
    ) async {
      copies.add(const [CollectionCopy(id: 'owned'), here]);
      await tester.pumpWidget(app());
      watch.add(
        listItem('gc_1', title: 'Wingspan', quantity: 2, isDirty: true),
      );
      await tester.pumpAndSettle();
      verifyNever(() => corrections.readEntryAgain(any()));

      watch.add(listItem('gc_1', title: 'Wingspan', quantity: 2));
      await tester.pumpAndSettle();

      verify(() => corrections.copiesOf('gc_1')).called(1);
      verify(() => corrections.readEntryAgain('gc_1')).called(1);
    });
  });

  group('accessibility audit', () {
    auditScreen(
      'CollectionEntryScreen, gone, with its past copies',
      pump: (tester, theme) async {
        when(
          () => corrections.entryOf('gc_1'),
        ).thenAnswer((_) async => _serverEntry(deletedAt: _deletedAt));
        await show(tester, listItem('gc_1', title: 'Wingspan'), theme: theme);
        watch.add(null);
        await tester.pumpAndSettle();
      },
      arrange: (tester) async {
        await useWholePage(tester);
        expectWholePage(tester);
      },
    );
  });
}
