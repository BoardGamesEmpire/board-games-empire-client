import 'dart:async';

import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/history/copy_corrections.dart';
import 'package:game_collection/src/history/past_copies_section.dart';
import 'package:game_collection/src/history/past_copy.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/list_items.dart';

class _MockCorrections extends Mock implements CopyCorrections {}

const _offlineReason = "You're offline. Connect to change this.";
const _offlineKept = "You're offline, so this may not be up to date.";
const _offlineNone =
    "You're offline. Past copies load once you're back online.";
const _notSynced = 'Past copies appear once this game has synced.';
const _failed = "Couldn't load past copies.";

final _entryRemovedAt = DateTime.utc(2026, 5, 1, 10, 30, 0, 250);

CollectionCopy _removed(
  String id, {
  GameRemovalReason? reason,
  PartialDate? removedOn,
  DateTime? removedAt,
  String? edition,
}) => CollectionCopy(
  id: id,
  release: edition == null
      ? null
      : CopyRelease(id: 'r-$id', editionName: edition),
  removedAt: removedAt ?? DateTime.utc(2026, 3, 9, 8),
  removedOn: removedOn ?? PartialDate.month(2019, 3),
  removeReason: reason,
);

final _takenBack = CollectionCopy(
  id: 'never',
  retractedAt: DateTime.utc(2026, 4, 4),
);

GameCollectionWithSummary _serverEntry({DateTime? deletedAt}) => (
  snapshot: CollectionEntrySnapshot(
    entry: GameCollection(
      id: 'gc_1',
      userId: 'user-abc',
      platformGameId: 'pg-gc_1',
      medium: GameMedium.physical,
      quantity: deletedAt == null ? 1 : 0,
      deletedAt: deletedAt,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    ),
    copies: const [],
  ),
  summary: const PlatformGameSummary(
    id: 'pg-gc_1',
    platformId: 'plat-1',
    platformName: 'Tabletop',
    game: GameSummary(id: 'g-1', title: 'Wingspan'),
  ),
);

/// Pins "Past copies" on a collection entry's page (#1134, #264): what each
/// copy that left says of why and when, the removed-with-its-game rule, when it
/// reads, what it says offline and before the game has synced, and what a row
/// opens.
void main() {
  late _MockCorrections corrections;
  late ValueNotifier<bool> offline;
  late List<PastCopy> opened;

  setUp(() {
    corrections = _MockCorrections();
    offline = ValueNotifier(false);
    opened = [];
  });

  tearDown(() => offline.dispose());

  void answer(List<CollectionCopy> copies) =>
      when(() => corrections.copiesOf('gc_1')).thenAnswer((_) async => copies);

  Widget app(Widget body, {ThemeData? theme}) => MaterialApp(
    theme: theme ?? BgeTheme.light(),
    localizationsDelegates: GameCollectionLocalizations.localizationsDelegates,
    supportedLocales: GameCollectionLocalizations.supportedLocales,
    builder: (context, child) => ValueListenableBuilder(
      valueListenable: offline,
      builder: (context, isOffline, child) => BgeConnectivityScope(
        offline: isOffline,
        noticeShowing: isOffline,
        onlineOnlyReason: _offlineReason,
        child: child!,
      ),
      child: child,
    ),
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: body,
      ),
    ),
  );

  Widget section({
    bool localOnly = false,
    bool removedEntry = false,
    GameCollectionListItem? item,
  }) => PastCopiesSection(
    corrections: corrections,
    entryId: 'gc_1',
    item: removedEntry ? item : item ?? listItem('gc_1', title: 'Wingspan'),
    localOnly: localOnly,
    removedEntry: removedEntry,
    onOpen: (_, copy) => opened.add(copy),
  );

  Future<void> show(
    WidgetTester tester, {
    bool localOnly = false,
    bool removedEntry = false,
    GameCollectionListItem? item,
    ThemeData? theme,
  }) async {
    await tester.pumpWidget(
      app(
        section(
          localOnly: localOnly,
          removedEntry: removedEntry,
          item: item,
        ),
        theme: theme,
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder row([int index = 0]) => find.byType(BgeOutlinedRow).at(index);

  /// Every line drawn in the row at [index], top to bottom.
  List<String?> linesOf(WidgetTester tester, [int index = 0]) => [
    for (final text in tester.widgetList<Text>(
      find.descendant(of: row(index), matching: find.byType(Text)),
    ))
      text.data,
  ];

  String labelOf(WidgetTester tester, [int index = 0]) => tester
      .getSemantics(
        find.descendant(of: row(index), matching: find.byType(ListTile)),
      )
      .label;

  testWidgets('is read when its page opens, and its heading says what it '
      'is', (tester) async {
    answer([_removed('sold', reason: GameRemovalReason.sold)]);

    await show(tester);

    verify(() => corrections.copiesOf('gc_1')).called(1);
    expect(find.text('Past copies'), findsOneWidget);
    expect(
      tester
          .getSemantics(find.byKey(PastCopiesSection.headingKey))
          .getSemanticsData()
          .flagsCollection
          .isHeader,
      isTrue,
    );
  });

  testWidgets('a removed copy says why it left', (tester) async {
    answer([
      _removed('sold', reason: GameRemovalReason.sold, edition: 'Deluxe'),
    ]);

    await show(tester);

    expect(linesOf(tester), ['Deluxe', 'Removed March 2019 · Sold']);
    expect(
      labelOf(tester),
      'Past copy 1 of 1, Deluxe, Removed March 2019, Sold',
    );
  });

  testWidgets('a removed copy with no reason says only when', (tester) async {
    answer([_removed('quiet')]);

    await show(tester);

    expect(linesOf(tester), ['Unknown edition', 'Removed March 2019']);
  });

  testWidgets('a copy removed with its game says so, and one removed a '
      "millisecond earlier doesn't", (tester) async {
    when(
      () => corrections.entryOf('gc_1'),
    ).thenAnswer((_) async => _serverEntry(deletedAt: _entryRemovedAt));
    answer([
      _removed(
        'with_game',
        reason: GameRemovalReason.sold,
        removedAt: _entryRemovedAt,
      ),
      _removed(
        'just_before',
        reason: GameRemovalReason.gifted,
        removedAt: _entryRemovedAt.subtract(const Duration(milliseconds: 1)),
      ),
    ]);

    await show(tester, removedEntry: true);

    expect(linesOf(tester), [
      'Unknown edition',
      'Removed March 2019 · Went with the game',
    ]);
    expect(linesOf(tester, 1), [
      'Unknown edition',
      'Removed March 2019 · Given away',
    ]);
  });

  testWidgets('the row shows `removedOn`, not the stamp', (tester) async {
    answer([
      _removed(
        'late',
        removedOn: PartialDate.month(2024, 6),
        removedAt: DateTime.utc(2026, 5, 1, 23, 59, 59, 999),
      ),
    ]);

    await show(tester);

    expect(linesOf(tester), ['Unknown edition', 'Removed June 2024']);
    expect(labelOf(tester), isNot(contains('2026')));
  });

  testWidgets('a copy taken back says so, after those removed', (
    tester,
  ) async {
    answer([_takenBack, _removed('sold', reason: GameRemovalReason.sold)]);

    await show(tester);

    expect(linesOf(tester), ['Unknown edition', 'Removed March 2019 · Sold']);
    expect(linesOf(tester, 1), ['Unknown edition', 'Taken back']);
  });

  testWidgets('none says so', (tester) async {
    answer(const [CollectionCopy(id: 'owned')]);

    await show(tester);

    expect(find.byType(BgeOutlinedRow), findsNothing);
    expect(
      find.text(
        'No past copies. A copy you remove, or take back, is listed '
        'here.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('offline, the section says so and keeps what it read', (
    tester,
  ) async {
    answer([_removed('sold', reason: GameRemovalReason.sold)]);
    await show(tester);

    offline.value = true;
    await tester.pumpAndSettle();

    expect(find.text(_offlineKept), findsOneWidget);
    expect(find.byType(BgeOutlinedRow), findsOneWidget);
    verify(() => corrections.copiesOf('gc_1')).called(1);
  });

  testWidgets('offline before any read, it says so, asks nothing, and reads '
      'once back online', (tester) async {
    answer([_removed('sold')]);
    offline.value = true;

    await show(tester);

    expect(find.text(_offlineNone), findsOneWidget);
    verifyNever(() => corrections.copiesOf(any()));

    offline.value = false;
    await tester.pumpAndSettle();

    verify(() => corrections.copiesOf('gc_1')).called(1);
    expect(find.byType(BgeOutlinedRow), findsOneWidget);
    expect(find.text(_offlineNone), findsNothing);
  });

  testWidgets('a game not yet on the server says when they appear, and asks '
      'nothing', (tester) async {
    await show(tester, localOnly: true);

    expect(find.text(_notSynced), findsOneWidget);
    verifyZeroInteractions(corrections);
  });

  testWidgets('a game not yet on the server, offline, says when they appear', (
    tester,
  ) async {
    offline.value = true;

    await show(tester, localOnly: true);

    expect(find.text(_notSynced), findsOneWidget);
    expect(find.text(_offlineNone), findsNothing);
    verifyZeroInteractions(corrections);
  });

  testWidgets('a read that fails says so, and its retry reads again', (
    tester,
  ) async {
    when(() => corrections.copiesOf('gc_1')).thenThrow(
      const GameCollectionRemoteTransientException('down'),
    );
    await show(tester);

    expect(find.text(_failed), findsOneWidget);

    answer([_removed('sold')]);
    await tester.tap(find.byKey(PastCopiesSection.retryKey));
    await tester.pumpAndSettle();

    expect(find.text(_failed), findsNothing);
    expect(find.byType(BgeOutlinedRow), findsOneWidget);
  });

  testWidgets('a retry keeps its place, and does nothing, while its read '
      'runs', (tester) async {
    when(() => corrections.copiesOf('gc_1')).thenThrow(
      const GameCollectionRemoteTransientException('down'),
    );
    await show(tester);
    final read = Completer<List<CollectionCopy>>();
    when(() => corrections.copiesOf('gc_1')).thenAnswer((_) => read.future);
    final retry = find.byKey(PastCopiesSection.retryKey);
    final element = tester.element(retry);

    await tester.tap(retry);
    await tester.pump();
    await tester.tap(retry);
    await tester.pump();

    expect(tester.element(retry), same(element));
    expect(find.text(_failed), findsOneWidget);
    verify(() => corrections.copiesOf('gc_1')).called(2);

    read.complete([_removed('sold')]);
    await tester.pumpAndSettle();
    expect(retry, findsNothing);
    expect(find.byType(BgeOutlinedRow), findsOneWidget);
  });

  testWidgets('a row opens the copy page with the copy the section read', (
    tester,
  ) async {
    final sold = _removed('sold', reason: GameRemovalReason.sold);
    answer([sold]);
    await show(tester);

    await tester.tap(row());
    await tester.pumpAndSettle();

    expect(opened, [
      PastCopy(
        copy: sold,
        title: 'Wingspan',
        platformName: 'Board game',
        medium: GameMedium.physical,
      ),
    ]);
  });

  testWidgets("on a removed game's page, it names the game the server read, "
      'and when it went', (tester) async {
    when(
      () => corrections.entryOf('gc_1'),
    ).thenAnswer((_) async => _serverEntry(deletedAt: _entryRemovedAt));
    final withGame = _removed('with_game', removedAt: _entryRemovedAt);
    answer([withGame]);
    await show(tester, removedEntry: true);

    await tester.tap(row());
    await tester.pumpAndSettle();

    expect(opened, [
      PastCopy(
        copy: withGame,
        title: 'Wingspan',
        platformName: 'Tabletop',
        medium: GameMedium.physical,
        entryDeletedAt: _entryRemovedAt,
      ),
    ]);
  });

  testWidgets("on a removed game's page, it shows nothing where the server "
      "doesn't have the game removed", (tester) async {
    when(
      () => corrections.entryOf('gc_1'),
    ).thenAnswer((_) async => _serverEntry());
    answer([_removed('sold')]);

    await show(tester, removedEntry: true);

    expect(find.text('Past copies'), findsNothing);
    expect(find.byType(BgeOutlinedRow), findsNothing);
  });

  testWidgets("on a removed game's page, a read that fails says so, and Try "
      'again reads again', (tester) async {
    var reads = 0;
    when(() => corrections.copiesOf('gc_1')).thenAnswer(
      (_) async => ++reads == 1
          ? throw const GameCollectionRemoteTransientException('down')
          : [_removed('with_game', removedAt: _entryRemovedAt)],
    );
    when(
      () => corrections.entryOf('gc_1'),
    ).thenAnswer((_) async => _serverEntry(deletedAt: _entryRemovedAt));

    await show(tester, removedEntry: true);

    expect(find.text('Past copies'), findsOneWidget);
    expect(find.byKey(PastCopiesSection.retryKey), findsOneWidget);

    await tester.tap(find.byKey(PastCopiesSection.retryKey));
    await tester.pumpAndSettle();

    expect(find.byKey(PastCopiesSection.retryKey), findsNothing);
    expect(find.byType(BgeOutlinedRow), findsOneWidget);
  });

  testWidgets("on a removed game's page, offline before any read, it says so", (
    tester,
  ) async {
    offline.value = true;

    await show(tester, removedEntry: true);

    expect(find.text(_offlineNone), findsOneWidget);
    verifyZeroInteractions(corrections);
  });

  testWidgets('is read again when its page is uncovered', (tester) async {
    answer([_removed('sold')]);
    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => Column(
            children: [
              TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const Text('Over')),
                ),
                child: const Text('Open'),
              ),
              section(),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    verify(() => corrections.copiesOf('gc_1')).called(1);

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();

    verify(() => corrections.copiesOf('gc_1')).called(1);
  });

  testWidgets('a copy the server has as past, found held here as owned while '
      'offline, reads the entry again once back online', (tester) async {
    answer([_removed('gone_here')]);
    when(() => corrections.readEntryAgain('gc_1')).thenAnswer((_) async {});
    Widget held(Set<String> ownedHere) => app(
      PastCopiesSection(
        corrections: corrections,
        entryId: 'gc_1',
        item: listItem('gc_1', title: 'Wingspan'),
        ownedHere: ownedHere,
      ),
    );
    await tester.pumpWidget(held(const {}));
    await tester.pumpAndSettle();
    offline.value = true;
    await tester.pumpAndSettle();

    // As the store's copies come in after the read landed.
    await tester.pumpWidget(held(const {'gone_here'}));
    await tester.pumpAndSettle();
    verifyNever(() => corrections.readEntryAgain(any()));

    offline.value = false;
    await tester.pumpAndSettle();

    verify(() => corrections.readEntryAgain('gc_1')).called(1);
    verify(() => corrections.copiesOf('gc_1')).called(1);
  });

  testWidgets('uncovered offline, it reads once back online, though it read '
      'before', (tester) async {
    answer([_removed('sold')]);
    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => Column(
            children: [
              TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const Text('Over')),
                ),
                child: const Text('Open'),
              ),
              section(),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    verify(() => corrections.copiesOf('gc_1')).called(1);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    // As a copy brought back on its page, the connection going after.
    answer(const []);
    offline.value = true;
    await tester.pumpAndSettle();
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    verifyNever(() => corrections.copiesOf('gc_1'));
    expect(find.byType(BgeOutlinedRow), findsOneWidget);

    offline.value = false;
    await tester.pumpAndSettle();

    verify(() => corrections.copiesOf('gc_1')).called(1);
    expect(find.byType(BgeOutlinedRow), findsNothing);
  });

  group('accessibility audit', () {
    void auditSection(
      String description, {
      required Future<void> Function() arrange,
      bool removedEntry = false,
      bool localOnly = false,
    }) {
      Future<void> pump(WidgetTester tester, ThemeData theme) async {
        await arrange();
        await show(
          tester,
          theme: theme,
          removedEntry: removedEntry,
          localOnly: localOnly,
        );
      }

      auditScreen('PastCopiesSection, $description', pump: pump);
      auditScreen(
        'PastCopiesSection, $description, whole page',
        pump: pump,
        arrange: (tester) async {
          await useWholePage(tester);
          expectWholePage(tester);
        },
      );
    }

    auditSection(
      'removed and taken back',
      arrange: () async => answer([
        _removed('sold', reason: GameRemovalReason.sold, edition: 'Deluxe'),
        _takenBack,
      ]),
    );
    auditSection(
      'on a removed game',
      removedEntry: true,
      arrange: () async {
        when(
          () => corrections.entryOf('gc_1'),
        ).thenAnswer((_) async => _serverEntry(deletedAt: _entryRemovedAt));
        answer([_removed('with_game', removedAt: _entryRemovedAt)]);
      },
    );
    auditSection('none', arrange: () async => answer(const []));
    auditSection('not synced', localOnly: true, arrange: () async {});
    auditSection(
      'failed',
      arrange: () async => when(() => corrections.copiesOf('gc_1')).thenThrow(
        const GameCollectionRemoteTransientException('down'),
      ),
    );
    auditSection(
      'offline',
      arrange: () async {
        offline.value = true;
        answer(const []);
      },
    );
  });
}
