import 'dart:async';

import 'package:bge_test_support/session.dart';
import 'package:di/di.dart' show LocalClockService;
import 'package:drift_storage/drift_storage.dart';
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/copy_form.dart';
import 'package:game_collection/src/copies/money_field.dart';
import 'package:game_collection/src/copies/partial_date_field.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import 'fake_copies.dart';

class MockGameCollectionRepository extends Mock
    implements GameCollectionRepository {}

class MockSyncOperationSender extends Mock implements SyncOperationSender {}

class MockCollectionRemote extends Mock
    implements GameCollectionRemoteDataSource {}

const openKey = Key('test.open');
const beneathText = 'The page beneath';
const offlineReason = "You're offline. Connect to change this.";
const goneTitle = 'This copy is no longer here';
const goneBody =
    'It may have been removed, perhaps on another device, or listed again '
    'once it synced.';
const backText = 'Back to your copies';
const savedText = 'Saved';
const saveFailedText = "Couldn't save your changes";
const addFailedText = "Couldn't add the copy";
const entryGoneText =
    "It's no longer in your collection, perhaps removed on another device.";

/// A note as its owner wrote it: Markdown, spaces and lines of its own.
const writtenNote = '  **Missing** the bird feeder.\n\n# Kept at _home_  ';

final CollectionCopy fullCopy = CollectionCopy(
  id: 'c1',
  condition: GameCondition.veryGood,
  acquiredOn: PartialDate.day(2020, 3, 2),
  acquiredFrom: 'A flea market',
  pricePaid: const Money(amount: 4999, currency: 'USD'),
  currentValue: const Money(amount: 12000, currency: 'EUR'),
  note: writtenNote,
);

const bareCopy = CollectionCopy(id: 'c1');

final Key precisionKey = PartialDateField.precisionKey(CopyForm.acquired);
final Key yearKey = PartialDateField.yearKey(CopyForm.acquired);
final Key monthKey = PartialDateField.monthKey(CopyForm.acquired);
final Key dayKey = PartialDateField.dayKey(CopyForm.acquired);
final Key priceKey = MoneyField.amountKey(CopyForm.pricePaid);
final Key priceCurrencyKey = MoneyField.currencyKey(CopyForm.pricePaid);
final Key valueKey = MoneyField.amountKey(CopyForm.currentValue);
final Key valueCurrencyKey = MoneyField.currencyKey(
  CopyForm.currentValue,
);

/// What the copy form's suites share (#1134): the page that opens it, on a
/// navigator of its own, over mocks that answer as a quiet session does.
class CopyFormHarness {
  CopyFormHarness() {
    when(() => repository.watchCollectionListItem('gc_1'))
        .thenAnswer((_) => entries.stream);
    when(() => repository.watchCopies('gc_1'))
        .thenAnswer((_) => copies.watch());
    when(repository.lastCopyCurrency).thenAnswer((_) async => 'USD');
    when(repository.today).thenReturn(PartialDate.day(2026, 11, 30));
    when(repository.latestToday).thenReturn(PartialDate.day(2026, 12, 1));
    when(() => repository.writeOwnedCopy(any(), any()))
        .thenAnswer((_) async {});
    when(() => sender.deliver(any(), any()))
        .thenAnswer((_) async => const SyncDelivered());
  }

  /// Called from `setUpAll`.
  static void registerFallbacks() {
    registerFallbackValue(CopyDraft.empty);
    registerFallbackValue(<CopyField>{});
    registerFallbackValue(bareCopy);
    registerFallbackValue(
      const RemoveFromCollectionOperation(collectionId: 'gc_1'),
    );
    registerFallbackValue(PartialDate.day(2026, 11, 30));
    registerFallbackValue(GameMedium.physical);
  }

  final repository = MockGameCollectionRepository();
  final sender = MockSyncOperationSender();
  final remote = MockCollectionRemote();
  final lease = FakeSessionLease();
  final entries = StreamController<GameCollectionListItem?>();
  final copies = FakeCopies();
  final ValueNotifier<bool> offline = ValueNotifier(false);

  void dispose() {
    unawaited(entries.close());
    unawaited(copies.close());
    offline.dispose();
  }

  Widget app(Widget home, {ThemeData? theme}) => MaterialApp(
    theme: theme ?? BgeTheme.light(),
    localizationsDelegates: GameCollectionLocalizations.localizationsDelegates,
    supportedLocales: GameCollectionLocalizations.supportedLocales,
    builder: (context, child) => ValueListenableBuilder(
      valueListenable: offline,
      builder: (context, isOffline, child) => BgeConnectivityScope(
        offline: isOffline,
        noticeShowing: isOffline,
        onlineOnlyReason: offlineReason,
        child: child!,
      ),
      child: child,
    ),
    // As the shell's pages are: on a navigator of their own, under the root one
    // the pop-ups go on.
    home: BgeOuterRoute(
      child: Navigator(
        onGenerateRoute: (_) => MaterialPageRoute<void>(builder: (_) => home),
      ),
    ),
  );

  /// A page whose one button pushes [page].
  Widget opener(Widget page) => Scaffold(
    body: Builder(
      builder: (context) => TextButton(
        key: openKey,
        onPressed: () =>
            Navigator.of(context)
                .push(MaterialPageRoute<void>(builder: (_) => page)),
        child: const Text(beneathText),
      ),
    ),
  );

  /// Pushes [page] over a page, as the one beneath it does.
  Future<void> push(
    WidgetTester tester,
    Widget page, {
    ThemeData? theme,
  }) async {
    await tester.pumpWidget(app(opener(page), theme: theme));
    await tester.tap(find.byKey(openKey));
    await tester.pumpAndSettle();
  }
}

Future<void> tapInView(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> pick(WidgetTester tester, Key field, String label) async {
  await tapInView(tester, find.byKey(field));
  await tapInView(
    tester,
    find.descendant(
      of: find.byType(MenuItemButton),
      matching: find.text(label),
    ),
  );
}

Future<void> type(WidgetTester tester, Key field, String text) async {
  await tester.ensureVisible(find.byKey(field));
  await tester.pumpAndSettle();
  await tester.enterText(find.byKey(field), text);
  await tester.pumpAndSettle();
}

Finder under(Key key, String text) =>
    find.descendant(of: find.byKey(key), matching: find.text(text));

Future<void> submit(WidgetTester tester) =>
    tapInView(tester, find.byKey(CopyForm.submitKey));

void expectSheet(WidgetTester tester, {required bool open}) => expect(
  find.byKey(CopyForm.sheetKey),
  open ? findsOneWidget : findsNothing,
);

Future<void> dismiss(WidgetTester tester) async {
  Navigator.of(
    tester.element(find.byKey(CopyForm.sheetKey)),
  ).pop();
  await tester.pumpAndSettle();
}

EditableText editable(WidgetTester tester, Key field) => tester.widget(
  find.descendant(of: find.byKey(field), matching: find.byType(EditableText)),
);

/// Whether what [field] holds has the keyboard focus.
bool focused(WidgetTester tester, Key field) => find
    .descendant(
      of: find.byKey(field),
      matching: find.byWidgetPredicate(
        (w) =>
            (w is Focus && (w.focusNode?.hasPrimaryFocus ?? false)) ||
            (w is EditableText && w.focusNode.hasPrimaryFocus),
      ),
    )
    .evaluate()
    .isNotEmpty;

/// A live node of the semantics tree that says exactly [message].
FinderBase<SemanticsNode> announced(String message) =>
    find.semantics.byPredicate(
      (node) =>
          node.label == message &&
          node.getSemanticsData().flagsCollection.isLiveRegion,
    );

FilledButton submitButton(WidgetTester tester) => tester.widget(
  find.descendant(
    of: find.byKey(CopyForm.submitKey),
    matching: find.byType(FilledButton),
  ),
);

/// Pushes a page over [page]'s, beside it or on the root navigator.
Future<void> cover(
  WidgetTester tester,
  Type page, {
  bool root = false,
}) async {
  Navigator.of(tester.element(find.byType(page)), rootNavigator: root).push(
    MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('A page over it')),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> uncover(WidgetTester tester) async {
  Navigator.of(tester.element(find.text('A page over it'))).pop();
  await tester.pumpAndSettle();
}

/// Opens a dialog over the sheet, as the crash prompt is. It takes the focus.
Future<void> coverSheet(WidgetTester tester) async {
  unawaited(
    showDialog<void>(
      context: tester.element(find.byKey(CopyForm.sheetKey)),
      builder: (_) => const AlertDialog(
        content: TextField(
          key: Key('test.over'),
          autofocus: true,
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

Future<void> uncoverSheet(WidgetTester tester) async {
  Navigator.of(tester.element(find.byKey(const Key('test.over')))).pop();
  await tester.pumpAndSettle();
}

/// Dismisses the sheet and stops part way through its exit.
Future<void> dismissing(WidgetTester tester) async {
  Navigator.of(
    tester.element(find.byKey(CopyForm.sheetKey)),
  ).pop();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  expectSheet(tester, open: true);
}

/// The real repository and queue over an in-memory database, for the whole of
/// a form: from what is typed to the rows drift stores and the op the queue
/// holds.
///
/// On a clock that stands still, so no test's day can end under it.
class StoredCollection {
  static const _userId = 'user-abc';

  static final _clock = LocalClockService(() => DateTime.utc(2026, 11, 30, 12));

  late final ServerDatabase db;
  late final SyncQueueRepositoryImpl queue;
  late final GameCollectionRepositoryImpl collection;

  /// Opens it over an entry that holds [held].
  Future<void> open(WidgetTester tester, List<CollectionCopy> held) async {
    db = inMemoryServerDatabase();
    queue = SyncQueueRepositoryImpl(db, _clock, userId: _userId);
    collection = GameCollectionRepositoryImpl(
      db: db,
      syncQueue: queue,
      currentUserId: _userId,
      clock: _clock,
    );
    await tester.runAsync(() async {
      await GameRepositoryImpl(
        db,
        userId: _userId,
      ).cachePlatformGameSummaries(const [
        PlatformGameSummary(
          id: 'pg-1',
          platformId: 'plat-1',
          platformName: 'Board game',
          game: GameSummary(id: 'g-1', title: 'Wingspan'),
        ),
      ]);
      await collection.mergeFromServer([
        CollectionEntrySnapshot(
          entry: GameCollection(
            id: 'gc_1',
            userId: _userId,
            platformGameId: 'pg-1',
            medium: GameMedium.physical,
            quantity: held.length,
            createdAt: DateTime.utc(2026),
            updatedAt: DateTime.utc(2026),
          ),
          copies: held,
        ),
      ], removalsSince: await collection.removalMark());
    });
  }

  /// Removes the entry, as a read does that finds it removed on another device.
  Future<void> remove(WidgetTester tester) => tester.runAsync(
    () => collection.confirmRemoved('gc_1', completedSyncQueueId: 'none'),
  );

  /// Lets drift's reads and writes, which need the real event loop, finish
  /// and reach the screen.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
    }
  }

  Future<void> tapAndSettle(WidgetTester tester, Key key) async {
    await tester.ensureVisible(find.byKey(key));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(key));
    await settle(tester);
  }

  /// Unmounted here, so the timers drift starts as its watches are let go
  /// run out before the test ends, and closed on the test's clock, which its
  /// streams were opened on.
  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
    unawaited(db.close());
    await tester.pump(const Duration(milliseconds: 1));
  }
}
