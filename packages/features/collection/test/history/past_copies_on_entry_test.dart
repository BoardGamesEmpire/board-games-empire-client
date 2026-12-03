import 'dart:async';

import 'package:bge_test_support/session.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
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
