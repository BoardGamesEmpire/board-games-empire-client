import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/fake_game_pool.dart';

const _household = 'h1';
const _me = 'u-me';

final GamePoolOwner _alexSwitch = gamePoolOwner('alex', 'Switch', name: 'Alex');
final GamePoolOwner _alexPc = gamePoolOwner('alex', 'PC', name: 'Alex');
final GamePoolOwner _samTabletop = gamePoolOwner(
  'sam',
  'Tabletop',
  name: 'Sam',
);
final GamePoolOwner _mePc = gamePoolOwner(
  'me',
  'PC',
  name: 'Jordan',
  userId: _me,
);
final GamePoolOwner _meTabletop = gamePoolOwner(
  'me',
  'Tabletop',
  name: 'Jordan',
  userId: _me,
);

final GamePoolGame _azul = GamePoolGame(
  gameId: 'g-azul',
  title: 'Azul',
  owners: [_samTabletop],
);
final GamePoolGame _catan = GamePoolGame(
  gameId: 'g-catan',
  title: 'Catan',
  owners: [_alexSwitch, _alexPc, _samTabletop],
);
final GamePoolGame _celeste = GamePoolGame(
  gameId: 'g-celeste',
  title: 'Celeste',
  owners: [_alexSwitch, _mePc],
);
final GamePoolGame _wingspan = GamePoolGame(
  gameId: 'g-wingspan',
  title: 'Wingspan',
  owners: [_meTabletop],
);

/// The server's order: by title.
final List<GamePoolGame> _games = [_azul, _catan, _celeste, _wingspan];

const _staleCopy =
    "This list may be out of date \u{2014} we couldn't refresh it.";

/// #492's game pool page: the household's games as cached, narrowed on the
/// device by a title search and by owner and platform filters.
void main() {
  late FakeGamePoolRepository repository;
  late FakeGamePoolRemote remote;
  late HouseholdGamePoolSync sync;

  setUp(() {
    repository = FakeGamePoolRepository();
    remote = FakeGamePoolRemote(games: _games);
    sync = HouseholdGamePoolSync(
      repository: repository,
      remote: remote,
      userId: _me,
    );
  });

  tearDown(() => sync.close());

  Widget harness({
    ThemeData? theme,
    bool offline = false,
    bool withSync = true,
  }) => MaterialApp(
    theme: theme ?? BgeTheme.light(),
    localizationsDelegates: HouseholdLocalizations.localizationsDelegates,
    supportedLocales: HouseholdLocalizations.supportedLocales,
    home: BgeConnectivityScope(
      offline: offline,
      noticeShowing: offline,
      onlineOnlyReason: 'Needs a connection',
      child: HouseholdGamePoolScreen(
        householdId: _household,
        repository: repository,
        sync: withSync ? sync : null,
        currentUserId: _me,
      ),
    ),
  );

  Future<void> open(
    WidgetTester tester, {
    bool offline = false,
    bool withSync = true,
    bool settle = true,
  }) async {
    await tester.pumpWidget(
      harness(offline: offline, withSync: withSync),
    );
    if (settle) await tester.pumpAndSettle();
  }

  Finder row(String gameId) =>
      find.byKey(HouseholdGamePoolScreen.rowKey(gameId));
  Finder search() => find.byKey(HouseholdGamePoolScreen.searchKey);
  Finder count() => find.byKey(HouseholdGamePoolScreen.countKey);
  Finder filters() => find.byKey(GamePoolFilterKeys.button);
  final clear = find.byKey(HouseholdGamePoolScreen.clearFiltersKey);

  /// The rows shown, by game id, in order down the page.
  List<String> rowsShown(WidgetTester tester, [List<GamePoolGame>? games]) {
    final ids = [
      for (final game in games ?? _games)
        if (row(game.gameId).evaluate().isNotEmpty) game.gameId,
    ];
    return ids..sort(
      (a, b) =>
          tester.getTopLeft(row(a)).dy.compareTo(tester.getTopLeft(row(b)).dy),
    );
  }

  String countText(WidgetTester tester) => tester
      .widget<Text>(find.descendant(of: count(), matching: find.byType(Text)))
      .data!;

  Future<void> reveal(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }

  Future<void> openFilters(WidgetTester tester) async {
    await reveal(tester, filters());
    await tester.tap(filters());
    await tester.pumpAndSettle();
  }

  Future<void> tapInSheet(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  /// Closes the filter sheet by tapping the barrier above it.
  Future<void> closeFilters(WidgetTester tester) async {
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
  }

  Future<void> filterByOwner(WidgetTester tester, String memberId) async {
    await openFilters(tester);
    await tapInSheet(tester, find.byKey(GamePoolFilterKeys.owner(memberId)));
    await closeFilters(tester);
  }

  testWidgets('page lists games in title order with their owners, you '
      'first-person', (tester) async {
    repository.store(_household, _games);
    await open(tester);

    expect(find.text('Game pool'), findsOneWidget);
    expect(rowsShown(tester), [
      'g-azul',
      'g-catan',
      'g-celeste',
      'g-wingspan',
    ]);
    for (final (id, owners) in [
      ('g-azul', 'Sam (Tabletop)'),
      ('g-catan', 'Alex (Switch, PC), Sam (Tabletop)'),
      ('g-celeste', 'Alex (Switch), You (PC)'),
      ('g-wingspan', 'You (Tabletop)'),
    ]) {
      expect(
        find.descendant(of: row(id), matching: find.text(owners)),
        findsOneWidget,
        reason: id,
      );
    }
    expect(find.textContaining('Jordan'), findsNothing);
    expect(
      find.descendant(of: row('g-catan'), matching: find.text('Catan')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row('g-catan'), matching: find.byType(BgeThumbnail)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: row('g-catan'),
        matching: find.byType(BgeOutlinedRow),
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .semanticChildCount,
      4,
    );
    expect(countText(tester), '4 games shown');
  });

  testWidgets('opening the page reads the game pool once', (tester) async {
    await open(tester);

    expect(remote.reads, [_household]);
    expect(rowsShown(tester), hasLength(4));
  });

  testWidgets('loading the first read shows a spinner, then the rows', (
    tester,
  ) async {
    final held = remote.holdNext();
    await open(tester, settle: false);
    await tester.pump();

    expect(find.byKey(HouseholdGamePoolScreen.loadingKey), findsOneWidget);
    expect(find.byType(BgeLoadingState), findsOneWidget);

    held.complete(_games);
    await tester.pumpAndSettle();

    expect(find.byKey(HouseholdGamePoolScreen.loadingKey), findsNothing);
    expect(rowsShown(tester), hasLength(4));
  });

  testWidgets('an empty game pool says no one shares games', (tester) async {
    remote.games = const [];
    await open(tester);

    expect(
      find.descendant(
        of: find.byType(BgeEmptyState),
        matching: find.text('No one shares games with this household yet'),
      ),
      findsOneWidget,
    );
    expect(search(), findsNothing);
    expect(filters(), findsNothing);
  });

  testWidgets('search narrows by title', (tester) async {
    repository.store(_household, _games);
    await open(tester);

    await tester.enterText(search(), 'CA');
    await tester.pumpAndSettle();

    expect(rowsShown(tester), ['g-catan']);
    expect(countText(tester), '1 game shown');
    expect(
      tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .semanticChildCount,
      1,
    );
  });

  testWidgets('an owner filter, then flipped', (tester) async {
    repository.store(_household, _games);
    await open(tester);

    await filterByOwner(tester, 'm-alex');

    expect(rowsShown(tester), ['g-catan', 'g-celeste']);
    expect(find.text('Filters (1)'), findsOneWidget);
    final chip = find.byKey(GamePoolFilterKeys.inUse('owner_m-alex'));
    expect(
      find.descendant(of: chip, matching: find.text('Alex')),
      findsOneWidget,
    );

    await openFilters(tester);
    await tapInSheet(
      tester,
      find.byKey(GamePoolFilterKeys.exclude(GamePoolFacet.owner)),
    );
    await closeFilters(tester);

    expect(rowsShown(tester), ['g-azul', 'g-wingspan']);
    expect(
      find.descendant(of: chip, matching: find.text('Not Alex')),
      findsOneWidget,
    );
  });

  testWidgets('a platform filter keeps the games any owner has on it', (
    tester,
  ) async {
    repository.store(_household, _games);
    await open(tester);

    await openFilters(tester);
    await tapInSheet(tester, find.byKey(GamePoolFilterKeys.platform('p-pc')));
    await closeFilters(tester);

    expect(rowsShown(tester), ['g-catan', 'g-celeste']);
    expect(
      find.descendant(
        of: find.byKey(GamePoolFilterKeys.inUse('platform_p-pc')),
        matching: find.text('PC'),
      ),
      findsOneWidget,
    );
  });

  group('the filter sheet', () {
    testWidgets('its title and its facets read as headings, by level', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      repository.store(_household, _games);
      await open(tester);
      await openFilters(tester);

      // iOS and Android read the level, not the flag (#1101). The sheet is
      // a page of its own, so its title is 1 and its facets 2.
      for (final (text, level) in [
        ('Filters', 1),
        ('Owner', 2),
        ('Platform', 2),
      ]) {
        final heading = tester
            .getSemantics(
              find.descendant(
                of: find.byKey(GamePoolFilterKeys.sheet),
                matching: find.text(text),
              ),
            )
            .getSemanticsData();
        expect(heading.flagsCollection.isHeader, isTrue, reason: text);
        expect(heading.headingLevel, level, reason: text);
      }
      handle.dispose();
    });

    testWidgets('offers the members and the platforms that appear, you '
        'first, then by name', (tester) async {
      repository.store(_household, _games);
      await open(tester);
      await openFilters(tester);

      expect(find.byKey(GamePoolFilterKeys.sheet), findsOneWidget);
      expect(find.text('Owner'), findsOneWidget);
      expect(find.text('Platform'), findsOneWidget);
      double left(Finder f) => tester.getTopLeft(f).dx;
      double top(Finder f) => tester.getTopLeft(f).dy;
      final you = find.byKey(GamePoolFilterKeys.owner('m-me'));
      final alex = find.byKey(GamePoolFilterKeys.owner('m-alex'));
      final sam = find.byKey(GamePoolFilterKeys.owner('m-sam'));
      expect(
        find.descendant(of: you, matching: find.text('You')),
        findsOneWidget,
      );
      for (final (a, b) in [(you, alex), (alex, sam)]) {
        expect(
          top(a) < top(b) || (top(a) == top(b) && left(a) < left(b)),
          isTrue,
        );
      }
      for (final id in ['p-pc', 'p-switch', 'p-tabletop']) {
        expect(find.byKey(GamePoolFilterKeys.platform(id)), findsOneWidget);
      }
    });

    testWidgets("a facet's flip can't be turned until something is chosen, "
        'and goes with its last choice', (tester) async {
      repository.store(_household, _games);
      await open(tester);
      await openFilters(tester);

      SwitchListTile flip() => tester.widget<SwitchListTile>(
        find.byKey(GamePoolFilterKeys.exclude(GamePoolFacet.platform)),
      );
      expect(flip().onChanged, isNull);
      expect(find.text('Choose something above first'), findsNWidgets(2));

      final pc = find.byKey(GamePoolFilterKeys.platform('p-pc'));
      await tapInSheet(tester, pc);
      await tapInSheet(
        tester,
        find.byKey(GamePoolFilterKeys.exclude(GamePoolFacet.platform)),
      );
      expect(flip().value, isTrue);

      await tapInSheet(tester, pc);
      expect(flip().value, isFalse);
      expect(flip().onChanged, isNull);
    });

    testWidgets('Clear all clears both facets and their flips', (
      tester,
    ) async {
      repository.store(_household, _games);
      await open(tester);
      await openFilters(tester);
      final clearAll = find.byKey(GamePoolFilterKeys.clearAll);
      expect(tester.widget<TextButton>(clearAll).onPressed, isNull);

      await tapInSheet(tester, find.byKey(GamePoolFilterKeys.owner('m-sam')));
      await tapInSheet(tester, find.byKey(GamePoolFilterKeys.platform('p-pc')));
      await tapInSheet(tester, clearAll);
      await closeFilters(tester);

      expect(rowsShown(tester), hasLength(4));
      expect(find.text('Filters'), findsOneWidget);
    });

    testWidgets('the search survives a filter chosen in the sheet', (
      tester,
    ) async {
      repository.store(_household, _games);
      await open(tester);
      await tester.enterText(search(), 'c');
      await tester.pumpAndSettle();

      await filterByOwner(tester, 'm-sam');

      expect(rowsShown(tester), ['g-catan']);
      expect(tester.widget<TextField>(search()).controller!.text, 'c');
    });
  });

  testWidgets('nothing matches \u{2192} Clear filters restores all and focus '
      'goes to Filters', (tester) async {
    repository.store(_household, _games);
    await open(tester);
    await filterByOwner(tester, 'm-sam');
    await tester.enterText(search(), 'wingspan');
    await tester.pumpAndSettle();

    expect(find.text('No games match'), findsOneWidget);
    expect(countText(tester), '0 games shown');
    expect(
      tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .semanticChildCount,
      0,
    );
    await reveal(tester, clear);
    await tester.tap(clear);
    await tester.pumpAndSettle();

    expect(clear, findsNothing);
    expect(rowsShown(tester), hasLength(4));
    expect(tester.widget<TextField>(search()).controller!.text, isEmpty);
    expect(find.text('Filters'), findsOneWidget);
    expect(
      Focus.of(tester.element(find.text('Filters'))).hasPrimaryFocus,
      isTrue,
    );
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('Clear filters from the keyboard hands focus to Filters', (
    tester,
  ) async {
    repository.store(_household, _games);
    await open(tester);
    await tester.enterText(search(), 'zzz');
    await tester.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();

    await activateByKeyboard(tester, clear);

    expect(clear, findsNothing);
    expect(
      Focus.of(tester.element(find.text('Filters'))).hasPrimaryFocus,
      isTrue,
    );
  });

  testWidgets('removing the last chip in use hands focus to Filters', (
    tester,
  ) async {
    repository.store(_household, _games);
    await open(tester);
    await filterByOwner(tester, 'm-alex');
    final chip = find.byKey(GamePoolFilterKeys.inUse('owner_m-alex'));

    await activateByKeyboard(tester, chip);

    expect(chip, findsNothing);
    expect(rowsShown(tester), hasLength(4));
    expect(
      Focus.of(tester.element(find.text('Filters'))).hasPrimaryFocus,
      isTrue,
    );
  });

  testWidgets('a chip whose member left the game pool keeps its name', (
    tester,
  ) async {
    repository.store(_household, _games);
    await open(tester);
    await filterByOwner(tester, 'm-alex');

    repository.store(_household, [_azul, _wingspan]);
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byKey(GamePoolFilterKeys.inUse('owner_m-alex')),
        matching: find.text('Alex'),
      ),
      findsOneWidget,
    );
    expect(find.text('No games match'), findsOneWidget);
  });

  testWidgets('a cache update keeps the filter and the scroll position', (
    tester,
  ) async {
    useViewSize(tester, const Size(390, 600));
    final many = [
      for (var i = 0; i < 30; i++)
        GamePoolGame(
          gameId: 'g-$i',
          title: 'Game ${i.toString().padLeft(2, '0')}',
          owners: [if (i.isEven) _alexSwitch else _samTabletop],
        ),
    ];
    remote.games = many;
    await open(tester);
    await filterByOwner(tester, 'm-alex');
    expect(countText(tester), '15 games shown');

    final position =
        tester.state<ScrollableState>(find.byType(Scrollable).first).position
          ..jumpTo(400);
    await tester.pumpAndSettle();

    repository.store(_household, [
      ...many,
      GamePoolGame(gameId: 'g-new', title: 'Zoo', owners: [_alexSwitch]),
    ]);
    await tester.pumpAndSettle();

    expect(position.pixels, 400);
    position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.text('Filters (1)'), findsOneWidget);
    expect(countText(tester), '16 games shown');
  });

  testWidgets('offline shows the cached game pool, and a read landing back '
      'online keeps every row and the header in place', (tester) async {
    repository.store(_household, _games);
    remote.error = Exception('no connection');
    await open(tester, offline: true);

    expect(rowsShown(tester), hasLength(4));
    expect(find.text(_staleCopy), findsOneWidget);
    final rows = {
      for (final game in _games) game.gameId: tester.element(row(game.gameId)),
    };
    final header = tester.element(search());

    // Back online, and the next read lands: the banner above them goes.
    remote.error = null;
    await open(tester);
    await tester.tap(find.byKey(HouseholdGamePoolScreen.refreshButtonKey));
    await tester.pumpAndSettle();

    expect(remote.reads, hasLength(2));
    expect(find.text(_staleCopy), findsNothing);
    for (final MapEntry(key: id, value: element) in rows.entries) {
      expect(tester.element(row(id)), same(element), reason: id);
    }
    expect(tester.element(search()), same(header));
  });

  testWidgets('a failed refresh keeps rows and shows Retry', (tester) async {
    repository.store(_household, _games);
    remote.error = Exception('server down');
    await open(tester);

    expect(rowsShown(tester), hasLength(4));
    expect(find.text(_staleCopy), findsOneWidget);
    final retry = find.byKey(HouseholdGamePoolScreen.refreshRetryKey);
    expect(retry, findsOneWidget);

    final extra = GamePoolGame(
      gameId: 'g-zoo',
      title: 'Zoo',
      owners: [_samTabletop],
    );
    remote
      ..error = null
      ..games = [..._games, extra];
    await tester.tap(retry);
    await tester.pumpAndSettle();

    expect(find.text(_staleCopy), findsNothing);
    expect(rowsShown(tester, [..._games, extra]), hasLength(5));
    expect(remote.reads, hasLength(2));
  });

  testWidgets('a first read that fails says so, and Try again reads again', (
    tester,
  ) async {
    remote.error = Exception('server down');
    await open(tester);

    expect(find.text("Couldn't load this household's games"), findsOneWidget);
    final retry = find.byKey(HouseholdGamePoolScreen.errorRetryKey);
    expect(retry, findsOneWidget);

    remote.error = null;
    await tester.tap(retry);
    await tester.pumpAndSettle();

    expect(rowsShown(tester), hasLength(4));
  });

  testWidgets('a cache that cannot be read says so', (tester) async {
    await open(tester, withSync: false);
    repository.fail(_household, StateError('read failed'));
    await tester.pumpAndSettle();

    expect(find.text("Couldn't open this household's games"), findsOneWidget);
  });

  group('not loaded yet', () {
    testWidgets('without a sync and nothing cached', (tester) async {
      await open(tester, withSync: false);

      expect(find.byKey(HouseholdGamePoolScreen.notLoadedKey), findsOneWidget);
      expect(find.text('Not loaded yet'), findsOneWidget);
      expect(search(), findsNothing);
    });

    testWidgets('after a read finds the household gone', (tester) async {
      repository.store(_household, _games);
      remote.error = const HouseholdNotFoundException('gone', statusCode: 404);
      await open(tester);

      expect(find.byKey(HouseholdGamePoolScreen.notLoadedKey), findsOneWidget);
      expect(rowsShown(tester), isEmpty);
      expect(find.text(_staleCopy), findsNothing);
    });
  });

  group('a cache that cannot be read, with no read to run', () {
    /// The page pushed over the household's screen, with no sync, and its
    /// cache then failing.
    Future<void> openOverHousehold(
      WidgetTester tester, {
      VoidCallback? onBack,
    }) async {
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          theme: BgeTheme.light(),
          localizationsDelegates: HouseholdLocalizations.localizationsDelegates,
          supportedLocales: HouseholdLocalizations.supportedLocales,
          home: const Scaffold(body: Text('The household')),
        ),
      );
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => BgeConnectivityScope(
            offline: false,
            noticeShowing: false,
            onlineOnlyReason: 'Needs a connection',
            child: HouseholdGamePoolScreen(
              householdId: _household,
              repository: repository,
              currentUserId: _me,
              onBack: onBack,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      repository.fail(_household, StateError('read failed'));
      await tester.pumpAndSettle();
    }

    Finder back() => find.byKey(HouseholdGamePoolScreen.errorRetryKey);

    testWidgets('Back to the household leaves the page', (tester) async {
      await openOverHousehold(tester);

      expect(
        find.descendant(
          of: back(),
          matching: find.text('Back to the household'),
        ),
        findsOneWidget,
      );
      await tester.tap(back());
      await tester.pumpAndSettle();

      expect(find.byType(HouseholdGamePoolScreen), findsNothing);
      expect(find.text('The household'), findsOneWidget);
    });

    testWidgets('Back to the household calls onBack where one is given', (
      tester,
    ) async {
      var backs = 0;
      await openOverHousehold(tester, onBack: () => backs++);

      await tester.tap(back());
      await tester.pumpAndSettle();

      expect(backs, 1);
      expect(find.byType(HouseholdGamePoolScreen), findsOneWidget);
    });
  });

  group('a pull', () {
    /// A touch pull down from the top of the page, held for the indicator to
    /// snap into place and call for the refresh.
    Future<void> pull(WidgetTester tester) async {
      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(0, 300),
        1000,
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    final spinner = find.byType(RefreshProgressIndicator);

    testWidgets('reads the game pool again, its spinner holding until the '
        'read lands', (tester) async {
      await open(tester);
      expect(remote.reads, hasLength(1));

      final held = remote.holdNext();
      await pull(tester);

      expect(remote.reads, hasLength(2));
      expect(spinner, findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(spinner, findsOneWidget);

      held.complete(_games);
      await tester.pumpAndSettle();

      expect(spinner, findsNothing);
      expect(rowsShown(tester), hasLength(4));
    });

    testWidgets('during a read the refresh button started waits for it, and '
        'reads no more', (tester) async {
      await open(tester);
      final held = remote.holdNext();
      await tester.tap(find.byKey(HouseholdGamePoolScreen.refreshButtonKey));
      await tester.pump();
      await tester.pump();
      expect(remote.reads, hasLength(2));

      await pull(tester);

      expect(remote.reads, hasLength(2));
      expect(spinner, findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(spinner, findsOneWidget);

      held.complete(_games);
      await tester.pumpAndSettle();

      expect(remote.reads, hasLength(2));
      expect(spinner, findsNothing);
    });

    testWidgets("during the read the page's opening started joins it", (
      tester,
    ) async {
      repository.store(_household, _games);
      final held = remote.holdNext();
      await open(tester, settle: false);
      await tester.pump();
      expect(remote.reads, hasLength(1));

      await pull(tester);

      expect(remote.reads, hasLength(1));
      expect(spinner, findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(spinner, findsOneWidget);

      held.complete(_games);
      await tester.pumpAndSettle();

      expect(remote.reads, hasLength(1));
      expect(spinner, findsNothing);
    });
  });

  testWidgets('the refresh button reads the game pool again', (tester) async {
    repository.store(_household, _games);
    await open(tester);
    expect(remote.reads, hasLength(1));

    await tester.tap(find.byKey(HouseholdGamePoolScreen.refreshButtonKey));
    await tester.pumpAndSettle();

    expect(remote.reads, hasLength(2));
  });

  testWidgets('without a sync there is no refresh button and no read', (
    tester,
  ) async {
    repository.store(_household, _games);
    await open(tester, withSync: false);

    expect(find.byKey(HouseholdGamePoolScreen.refreshButtonKey), findsNothing);
    expect(remote.reads, isEmpty);
    expect(rowsShown(tester), hasLength(4));
  });

  group('accessibility audit', () {
    Future<void> pumpAudited(
      WidgetTester tester,
      ThemeData theme, {
      bool settle = true,
    }) async {
      await tester.pumpWidget(harness(theme: theme));
      if (settle) await tester.pumpAndSettle();
    }

    auditScreen(
      'rows',
      pump: (tester, theme) async {
        repository.store(_household, _games);
        await pumpAudited(tester, theme);
      },
    );

    auditScreen(
      'rows, with filters in use',
      pump: (tester, theme) async {
        repository.store(_household, _games);
        await pumpAudited(tester, theme);
      },
      arrange: (tester) async {
        await filterByOwner(tester, 'm-alex');
        expect(rowsShown(tester), hasLength(2));
      },
    );

    auditScreen(
      'loading',
      settle: false,
      pump: (tester, theme) async {
        remote.holdNext();
        await pumpAudited(tester, theme, settle: false);
      },
    );

    auditScreen(
      'empty',
      pump: (tester, theme) async {
        remote.games = const [];
        await pumpAudited(tester, theme);
      },
    );

    auditScreen(
      'no matches',
      pump: (tester, theme) async {
        repository.store(_household, _games);
        await pumpAudited(tester, theme);
      },
      arrange: (tester) async {
        await tester.enterText(search(), 'zzz');
        await tester.pumpAndSettle();
        FocusManager.instance.primaryFocus?.unfocus();
        expect(clear, findsOneWidget);
      },
    );

    auditScreen(
      'refresh failed',
      pump: (tester, theme) async {
        repository.store(_household, _games);
        remote.error = Exception('server down');
        await pumpAudited(tester, theme);
      },
      arrange: (tester) async {
        expect(find.text(_staleCopy), findsOneWidget);
      },
    );

    auditScreen(
      'first read failed',
      pump: (tester, theme) async {
        remote.error = Exception('server down');
        await pumpAudited(tester, theme);
      },
      arrange: (tester) async {
        expect(
          find.byKey(HouseholdGamePoolScreen.errorRetryKey),
          findsOneWidget,
        );
      },
    );

    auditScreen(
      'filter sheet',
      pump: (tester, theme) async {
        repository.store(_household, _games);
        await pumpAudited(tester, theme);
      },
      arrange: (tester) async {
        await openFilters(tester);
        expect(find.byKey(GamePoolFilterKeys.sheet), findsOneWidget);
      },
    );

    auditScreen(
      'filter sheet, with a flip on',
      pump: (tester, theme) async {
        repository.store(_household, _games);
        await pumpAudited(tester, theme);
      },
      arrange: (tester) async {
        await openFilters(tester);
        await tapInSheet(
          tester,
          find.byKey(GamePoolFilterKeys.owner('m-alex')),
        );
        await tapInSheet(
          tester,
          find.byKey(GamePoolFilterKeys.exclude(GamePoolFacet.owner)),
        );
        await tester.ensureVisible(find.byKey(GamePoolFilterKeys.clearAll));
        await tester.pumpAndSettle();
      },
    );
  });
}
