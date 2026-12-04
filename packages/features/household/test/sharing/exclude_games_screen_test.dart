import 'dart:async';

import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_filters/game_filters.dart';
import 'package:household/household.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/fake_collection_sharing.dart';

const _household = 'h1';

// In title order, as the repository gives them.
final GameCollectionListItem _ark = collectionItem(
  'c-ark',
  'Ark Nova',
  platform: 'Steam',
  type: PlatformType.pc,
  medium: GameMedium.digital,
);
final GameCollectionListItem _azul = collectionItem('c-azul', 'Azul');
final GameCollectionListItem _catan = collectionItem('c-catan', 'Catan');
final GameCollectionListItem _root = collectionItem(
  'c-root',
  'Root',
  platform: 'Board Game Arena',
  type: PlatformType.pc,
  medium: GameMedium.digital,
);
final GameCollectionListItem _wingspan = collectionItem(
  'c-wing',
  'Wingspan',
  localOnly: true,
);

final List<GameCollectionListItem> _five = [
  _ark,
  _azul,
  _catan,
  _root,
  _wingspan,
];

/// Catan is excluded already.
final ExcludedGame _catanExcluded = excludedGame(
  _household,
  'c-catan',
  'Catan',
  platform: 'Tabletop',
);

/// #493's Exclude games page: the viewer's collection less what is
/// excluded from the household already, to pick several from, with the
/// search and the shared Filters as on Offer games. Confirming excludes
/// the picks, on the device first, and goes back.
void main() {
  late FakeCollection collection;
  late FakeCollectionSharingRepository sharing;
  late FakeSyncOperationSender sender;
  late bool popped;

  setUp(() {
    collection = FakeCollection();
    sharing = FakeCollectionSharingRepository()
      ..store(_household, [_catanExcluded]);
    sender = FakeSyncOperationSender();
    popped = false;
  });

  /// The page, pushed above a page of its own as the shell pushes it.
  Widget harness({
    ThemeData? theme,
    Set<String> stuck = const {},
    bool offline = false,
  }) => MaterialApp(
    theme: theme ?? BgeTheme.light(),
    builder: (context, child) => BgeConnectivityScope(
      offline: offline,
      noticeShowing: offline,
      onlineOnlyReason: "Available when you're online",
      child: BgeSyncStatusScope(
        stuck: stuck.length,
        stuckRecordIds: stuck,
        child: child!,
      ),
    ),
    localizationsDelegates: const [
      ...HouseholdLocalizations.localizationsDelegates,
      GameFiltersLocalizations.delegate,
    ],
    supportedLocales: HouseholdLocalizations.supportedLocales,
    home: Builder(
      builder: (context) {
        Future<void> open() async {
          await Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => ExcludeGamesScreen(
                householdId: _household,
                collection: collection,
                sharing: sharing,
                sender: sender,
              ),
            ),
          );
          popped = true;
        }

        return Scaffold(
          body: TextButton(
            onPressed: () => unawaited(open()),
            child: const Text('open'),
          ),
        );
      },
    ),
  );

  /// Opens the page; with [items], the collection answers with them, and
  /// without, the page waits.
  Future<void> reach(
    WidgetTester tester, {
    List<GameCollectionListItem>? items,
  }) async {
    if (items != null) collection.items(items);
    await tester.tap(find.text('open'));
    if (items != null) {
      await tester.pumpAndSettle();
    } else {
      // Fixed pumps: the spinner never settles.
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.byType(ExcludeGamesScreen), findsOneWidget);
  }

  Future<void> open(
    WidgetTester tester, {
    List<GameCollectionListItem>? items,
    bool offline = false,
  }) async {
    await tester.pumpWidget(harness(offline: offline));
    await reach(tester, items: items ?? _five);
  }

  Finder row(String id) =>
      find.byKey(ExcludeGamesScreen.rowKey(id), skipOffstage: false);
  CheckboxListTile tile(WidgetTester tester, String id) =>
      tester.widget<CheckboxListTile>(
        find.descendant(
          of: row(id),
          matching: find.byType(CheckboxListTile, skipOffstage: false),
          skipOffstage: false,
        ),
      );
  final send = find.byKey(ExcludeGamesScreen.sendKey);
  FilledButton sendButton(WidgetTester tester) => tester.widget<FilledButton>(
    find.descendant(of: send, matching: find.byType(FilledButton)),
  );
  final search = find.byKey(ExcludeGamesScreen.searchKey);
  final count = find.byKey(ExcludeGamesScreen.countKey);

  /// The rows shown, by entry id, in order down the page.
  List<String> rowsShown(WidgetTester tester) {
    final ids = [
      for (final item in _five)
        if (row(item.entry.id).evaluate().isNotEmpty) item.entry.id,
    ];
    return ids..sort(
      (a, b) =>
          tester.getTopLeft(row(a)).dy.compareTo(tester.getTopLeft(row(b)).dy),
    );
  }

  Future<void> reveal(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }

  Future<void> pick(WidgetTester tester, String id) async {
    await reveal(tester, row(id));
    await tester.tap(row(id));
    await tester.pumpAndSettle();
  }

  Future<void> tapSend(WidgetTester tester) async {
    await tester.tap(send, warnIfMissed: false);
    await tester.pumpAndSettle();
  }

  Future<void> filterBy(WidgetTester tester, PlatformType type) async {
    await reveal(tester, find.byKey(GameFilterKeys.button));
    await tester.tap(find.byKey(GameFilterKeys.button));
    await tester.pumpAndSettle();
    final chip = find.byKey(GameFilterKeys.platformType(type));
    await tester.ensureVisible(chip);
    await tester.pumpAndSettle();
    await tester.tap(chip);
    await tester.pumpAndSettle();
    // Closes the sheet by tapping the barrier above it.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
  }

  String countText(WidgetTester tester) => tester
      .widget<Text>(find.descendant(of: count, matching: find.byType(Text)))
      .data!;

  testWidgets('the picker leaves out excluded games: the rows are the '
      'collection less them, in title order', (tester) async {
    await open(tester);

    expect(rowsShown(tester), ['c-ark', 'c-azul', 'c-root', 'c-wing']);
    expect(row('c-catan'), findsNothing);
    expect(countText(tester), '4 games shown');
    expect(find.text('Exclude games'), findsWidgets);
  });

  testWidgets('a game waiting to be excluded is left out too', (
    tester,
  ) async {
    sharing.store(_household, [
      _catanExcluded,
      excludedGame(
        _household,
        'c-root',
        'Root',
        state: ExcludedGameState.waitingToExclude,
      ),
    ]);
    await open(tester);

    expect(rowsShown(tester), ['c-ark', 'c-azul', 'c-wing']);
  });

  testWidgets('with no excluded games read yet, every game is offered', (
    tester,
  ) async {
    sharing.store(_household, null);
    await open(tester);

    expect(rowsShown(tester), hasLength(5));
  });

  testWidgets('a game excluded while the page is open leaves the rows and '
      'the picks', (tester) async {
    await open(tester);
    await pick(tester, 'c-azul');
    await pick(tester, 'c-root');

    sharing.store(_household, [
      _catanExcluded,
      excludedGame(_household, 'c-root', 'Root'),
    ]);
    await tester.pumpAndSettle();

    expect(row('c-root'), findsNothing);
    expect(
      find.descendant(of: send, matching: find.text('Exclude 1 game')),
      findsOneWidget,
    );
  });

  testWidgets('a local-only entry can be picked, and says it waits to sync', (
    tester,
  ) async {
    await open(tester);
    await reveal(tester, row('c-wing'));

    final badge = find.descendant(
      of: row('c-wing'),
      matching: find.byType(BgeSyncBadge),
    );
    expect(tester.widget<BgeSyncBadge>(badge).state, BgeSyncState.waiting);
    expect(
      find.descendant(of: badge, matching: find.text('Not yet synced')),
      findsOneWidget,
    );
    expect(tile(tester, 'c-wing').onChanged, isNotNull);

    await pick(tester, 'c-wing');
    expect(tile(tester, 'c-wing').value, isTrue);
    await tapSend(tester);

    expect(sharing.writes, ['exclude h1 c-wing']);
  });

  testWidgets('multi-selects, and confirms N: Exclude 2 games excludes '
      'them in list order and goes back', (tester) async {
    await open(tester);
    expect(sendButton(tester).onPressed, isNull);
    expect(
      find.descendant(of: send, matching: find.text('Exclude games')),
      findsOneWidget,
    );

    // Root first, then Ark Nova: the order ticked isn't the order sent.
    await pick(tester, 'c-root');
    expect(
      find.descendant(of: send, matching: find.text('Exclude 1 game')),
      findsOneWidget,
    );
    await pick(tester, 'c-ark');
    expect(
      find.descendant(of: send, matching: find.text('Exclude 2 games')),
      findsOneWidget,
    );
    expect(sendButton(tester).onPressed, isNotNull);

    await tapSend(tester);

    expect(sharing.writes, ['exclude h1 c-ark,c-root']);
    expect(popped, isTrue);
    expect(find.byType(ExcludeGamesScreen), findsNothing);
  });

  // Nothing wakes the queue's drain when a write enqueues, so the page
  // sends each exclusion it queued at once (#493).
  group('while the picks are written', () {
    SemanticsNode node(WidgetTester tester, String id) => tester.getSemantics(
      find.descendant(of: row(id), matching: find.byType(CheckboxListTile)),
    );

    /// Picks c-azul and confirms, with the write held.
    Future<void> confirmHeld(WidgetTester tester) async {
      sharing.holdWrites = true;
      await open(tester);
      await pick(tester, 'c-azul');
      await tester.tap(send, warnIfMissed: false);
      // Fixed pumps: the button's spinner never settles.
      await tester.pump();
      await tester.pump();
      expect(sharing.held, hasLength(1));
    }

    testWidgets('the rows are read-only: a pick changes nothing, and each '
        'row stays in the focus order, enabled', (tester) async {
      final handle = tester.ensureSemantics();
      await confirmHeld(tester);

      await tester.ensureVisible(row('c-ark'));
      await tester.pump();
      await tester.tap(row('c-ark'), warnIfMissed: false);
      await tester.pump();

      expect(tile(tester, 'c-ark').value, isFalse);
      expect(tile(tester, 'c-azul').value, isTrue);
      expect(
        node(tester, 'c-ark'),
        isSemantics(
          isReadOnly: true,
          isEnabled: true,
          isFocusable: true,
          hasTapAction: false,
        ),
      );

      sharing.held.single.complete();
      await tester.pumpAndSettle();
      expect(sharing.writes, ['exclude h1 c-azul']);
      expect(popped, isTrue);
      handle.dispose();
    });

    testWidgets('a write that fails gives the rows back', (tester) async {
      await confirmHeld(tester);
      sharing.writeError = StateError('no member row');

      sharing.held.single.complete();
      await tester.pumpAndSettle();
      await pick(tester, 'c-ark');

      expect(tile(tester, 'c-ark').value, isTrue);
      expect(popped, isFalse);
    });
  });

  testWidgets('confirming sends each exclusion it queued, in list order', (
    tester,
  ) async {
    await open(tester);
    await pick(tester, 'c-root');
    await pick(tester, 'c-ark');

    await tapSend(tester);

    expect(sender.sent, ['q-1', 'q-2']);
    expect(
      [
        for (final op in sender.ops)
          (op as ExcludeGameOperation).collectionEntryId,
      ],
      ['c-ark', 'c-root'],
    );
  });

  for (final (name, fail) in <(String, void Function(FakeSyncOperationSender))>[
    (
      'stays queued',
      (sender) => sender.answer = SyncFailed(
        SyncFailure.unreachable,
        StateError('offline'),
      ),
    ),
    ('is parked', (sender) => sender.answer = SyncParked(StateError('no'))),
    (
      "can't be claimed",
      (sender) => sender.claimError = StateError('disposed'),
    ),
  ]) {
    testWidgets('a send that $name changes nothing: the page goes back, and '
        'nothing escapes', (tester) async {
      fail(sender);
      await open(tester);
      await pick(tester, 'c-azul');

      await tapSend(tester);

      expect(tester.takeException(), isNull);
      expect(sharing.writes, ['exclude h1 c-azul']);
      expect(sender.attempted, ['q-1']);
      expect(popped, isTrue);
      expect(find.byType(ExcludeGamesScreen), findsNothing);
    });
  }

  testWidgets("sends after one the server can't be reached for wait for the "
      'drain', (tester) async {
    sender.answer = SyncFailed(SyncFailure.unreachable, StateError('offline'));
    await open(tester);
    await pick(tester, 'c-azul');
    await pick(tester, 'c-root');

    await tapSend(tester);

    expect(sender.sent, ['q-1']);
  });

  testWidgets('a second tap on a row unpicks it', (tester) async {
    await open(tester);
    await pick(tester, 'c-azul');
    await pick(tester, 'c-azul');

    expect(tile(tester, 'c-azul').value, isFalse);
    expect(sendButton(tester).onPressed, isNull);
  });

  testWidgets('filters: a platform filter narrows the rows, and a pick it '
      'hides is still counted and sent', (tester) async {
    await open(tester);
    await pick(tester, 'c-azul');

    await filterBy(tester, PlatformType.pc);

    expect(rowsShown(tester), ['c-ark', 'c-root']);
    expect(countText(tester), '2 games shown');
    expect(find.text('Filters (1)'), findsOneWidget);
    await pick(tester, 'c-root');
    expect(
      find.descendant(of: send, matching: find.text('Exclude 2 games')),
      findsOneWidget,
    );

    await tapSend(tester);
    expect(sharing.writes, ['exclude h1 c-azul,c-root']);
  });

  testWidgets('a search narrows by title', (tester) async {
    await open(tester);

    await tester.enterText(search, 'wing');
    await tester.pumpAndSettle();

    expect(rowsShown(tester), ['c-wing']);
    expect(countText(tester), '1 game shown');
  });

  testWidgets('the sheet offers the medium and the flips', (tester) async {
    await open(tester);
    await reveal(tester, find.byKey(GameFilterKeys.button));
    await tester.tap(find.byKey(GameFilterKeys.button));
    await tester.pumpAndSettle();

    expect(
      find.byKey(GameFilterKeys.medium(GameMedium.digital)),
      findsOneWidget,
    );
    expect(
      find.byKey(GameFilterKeys.exclude(CollectionFacet.platformType)),
      findsOneWidget,
    );
    expect(find.byKey(GameFilterKeys.missingBaseGame), findsNothing);
  });

  testWidgets('a write that fails says so and stays, with the picks', (
    tester,
  ) async {
    sharing.writeError = StateError('no member row');
    await open(tester);
    await pick(tester, 'c-azul');

    await tapSend(tester);

    expect(tester.takeException(), isNull);
    expect(popped, isFalse);
    expect(find.text("Couldn't exclude these games"), findsOneWidget);
    expect(tile(tester, 'c-azul').value, isTrue);
    expect(sender.sent, isEmpty);
  });

  testWidgets('works offline: the picks are excluded on the device, and it '
      'goes back', (tester) async {
    await open(tester, offline: true);

    expect(find.byType(BgeOnlineOnly), findsNothing);
    expect(find.text("Available when you're online"), findsNothing);
    await tester.enterText(search, 'a');
    await tester.pumpAndSettle();
    await pick(tester, 'c-azul');
    await pick(tester, 'c-wing');
    expect(sendButton(tester).onPressed, isNotNull);

    await tapSend(tester);

    expect(sharing.writes, ['exclude h1 c-azul,c-wing']);
    expect(popped, isTrue);
  });

  testWidgets('leaving without confirming excludes nothing', (tester) async {
    await open(tester);
    await pick(tester, 'c-azul');

    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(popped, isTrue);
    expect(sharing.writes, isEmpty);
  });

  group('states', () {
    testWidgets('loading until the collection first answers', (tester) async {
      await tester.pumpWidget(harness());
      await reach(tester);

      expect(find.byType(BgeLoadingState), findsOneWidget);
      expect(search, findsNothing);
      expect(sendButton(tester).onPressed, isNull);

      collection.items(_five);
      await tester.pumpAndSettle();
      expect(find.byType(BgeLoadingState), findsNothing);
      expect(row('c-azul'), findsOneWidget);
    });

    testWidgets('an empty collection says so', (tester) async {
      await open(tester, items: const []);

      expect(find.text('Your collection is empty'), findsOneWidget);
      expect(sendButton(tester).onPressed, isNull);
    });

    testWidgets('a collection all excluded says so', (tester) async {
      await open(tester, items: [_catan]);

      expect(
        find.text('Every game in your collection is excluded'),
        findsOneWidget,
      );
      expect(search, findsNothing);
    });

    testWidgets('a search that leaves nothing says No games match, and Clear '
        'filters clears it and hands focus to Filters', (tester) async {
      await open(tester);
      await tester.enterText(search, 'gloomhaven');
      await tester.pumpAndSettle();

      expect(find.text('No games match'), findsOneWidget);
      expect(countText(tester), '0 games shown');
      final clear = find.byKey(ExcludeGamesScreen.clearFiltersKey);
      await reveal(tester, clear);
      await activateByKeyboard(tester, clear);

      expect(clear, findsNothing);
      expect(rowsShown(tester), hasLength(4));
      expect(tester.widget<TextField>(search).controller!.text, isEmpty);
      expect(
        Focus.of(tester.element(find.text('Filters'))).hasPrimaryFocus,
        isTrue,
      );
    });

    for (final (name, stop) in [
      ('fails', (FakeCollection c) async => c.fail()),
      ('ends', (FakeCollection c) => c.end()),
    ]) {
      testWidgets('a collection read that $name says so, and its button goes '
          'back', (tester) async {
        await open(tester);
        await pick(tester, 'c-azul');

        await stop(collection);
        await tester.pumpAndSettle();

        expect(find.byType(BgeErrorState), findsOneWidget);
        expect(find.text("Couldn't read your collection"), findsOneWidget);
        expect(sendButton(tester).onPressed, isNull);

        await tester.tap(find.byKey(ExcludeGamesScreen.backKey));
        await tester.pumpAndSettle();
        expect(popped, isTrue);
        expect(sharing.writes, isEmpty);
      });
    }
  });

  group('accessibility audit', () {
    testWidgets('each row is one node saying its title, where it is played, '
        'whether it is picked and, local-only, that it waits', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await open(tester);
      await pick(tester, 'c-root');

      SemanticsNode node(String id) => tester.getSemantics(
        find.descendant(of: row(id), matching: find.byType(CheckboxListTile)),
      );
      expect(
        node('c-root'),
        isSemantics(
          label: 'Root\nBoard Game Arena, Digital',
          hasCheckedState: true,
          isChecked: true,
          hasEnabledState: true,
          isEnabled: true,
          isFocusable: true,
          hasTapAction: true,
          hasFocusAction: true,
        ),
      );
      await reveal(tester, row('c-wing'));
      expect(
        node('c-wing'),
        isSemantics(
          label: 'Wingspan\nTabletop, Physical\nNot yet synced',
          hasCheckedState: true,
          isChecked: false,
          hasEnabledState: true,
          isEnabled: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('at 320×640 and 200% text: no overflow, and the footer '
        'button is whole', (tester) async {
      useViewSize(tester, const Size(320, 640));
      tester.platformDispatcher.textScaleFactorTestValue =
          BgeTextScale.maxScaleFactor;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await open(tester);
      await pick(tester, 'c-azul');
      await pick(tester, 'c-ark');

      expect(tester.takeException(), isNull);
      final label = find.descendant(
        of: send,
        matching: find.text('Exclude 2 games'),
      );
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: label, matching: find.byType(RichText)),
      );
      expect(paragraph.didExceedMaxLines, isFalse);
      final button = tester.getRect(send);
      expect(button.left, greaterThanOrEqualTo(0));
      expect(button.right, lessThanOrEqualTo(320));
      expect(button.bottom, lessThanOrEqualTo(640));
    });

    Widget build(ThemeData theme) => harness(theme: theme);

    Future<void> ready(WidgetTester tester) async {
      await reach(tester, items: _five);
      await pick(tester, 'c-azul');
      await scrollPageToTop(tester);
    }

    auditScreen('ExcludeGamesScreen, with picks', build: build, arrange: ready);

    auditScreen(
      'ExcludeGamesScreen, with picks, whole page',
      build: build,
      arrange: (tester) async {
        await useWholePage(tester);
        await ready(tester);
        expectWholePage(tester);
      },
    );

    auditScreen(
      'ExcludeGamesScreen, when no game matches',
      build: build,
      arrange: (tester) async {
        await reach(tester, items: _five);
        await tester.enterText(search, 'gloomhaven');
        await tester.pumpAndSettle();
        expect(find.text('No games match'), findsOneWidget);
      },
    );

    auditScreen(
      'ExcludeGamesScreen, with every game excluded',
      build: build,
      arrange: (tester) => reach(tester, items: [_catan]),
    );

    auditScreen(
      'ExcludeGamesScreen, when the collection fails',
      build: build,
      arrange: (tester) async {
        await reach(tester);
        collection.fail();
        await tester.pumpAndSettle();
        expect(find.byType(BgeErrorState), findsOneWidget);
      },
    );

    auditScreen(
      'ExcludeGamesScreen, while the collection loads',
      build: build,
      settle: false,
      arrange: reach,
    );
  });
}
