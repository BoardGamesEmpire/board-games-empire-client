import 'dart:async';

import 'package:bge_test_support/session.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:ui_tokens/ui_tokens.dart';

class _MockGameCollectionRepository extends Mock
    implements GameCollectionRepository {}

class _MockSyncOperationSender extends Mock implements SyncOperationSender {}

AddCopyOperation _addCopy(int n) => AddCopyOperation(
  collectionId: 'gc_1',
  clientRequestId: 'copy_$n',
  draft: CopyDraft.empty,
);

const _queuedOp = AddToCollectionOperation(
  localId: 'gc_1',
  platformGameId: 'pg_1',
  medium: 'Physical',
);

/// What the repository queued for an add of one copy.
const List<QueuedCollectionOp> _queued = [
  (syncQueueId: 'sq_1', operation: _queuedOp),
];

const _openKey = Key('test.open_sheet');
const _homeKey = Key('test.home');
const _heading = 'Add Wingspan';
const _mediumRequired = 'Choose physical or digital.';
const _platformRequired = 'Choose a platform.';
const Set<GameMedium> _both = {GameMedium.physical, GameMedium.digital};
const _quantityInvalid = 'Enter a whole number, 1 or more.';
const _tooMany100 = 'You can add up to 100 copies. An entry holds at most 100.';
const _tooMany7 = 'You can add up to 7 copies. An entry holds at most 100.';
const _tooMany1 = 'You can add 1 copy. An entry holds at most 100.';
const _copiesFull =
    'You already have 100 copies of this. An entry holds at most 100.';
const _failedTitle = "Couldn't add the game";

/// The most copies an entry can own.
const _storedMax = 100;

void main() {
  late _MockGameCollectionRepository repository;
  late _MockSyncOperationSender sender;

  /// The entries stored, which the repository's watches follow.
  late Map<(String, GameMedium), GameCollection> stored;
  late StreamController<void> storedChanged;
  late FakeSessionLease lease;

  /// What the sheet resolved to, once it has.
  late CollectionSync? result;
  late bool resolved;

  final wingspan = Game(
    id: 'g_wingspan',
    title: 'Wingspan',
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
  );
  PlatformGame platformGame(String id, String name, PlatformType? type) =>
      PlatformGame(
        id: id,
        gameId: 'g_wingspan',
        platformId: 'plat_$id',
        platformName: name,
        platformType: type,
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
      );

  // No type stored, so the medium starts on nothing and the user picks.
  final onSwitch = platformGame('pg_1', 'Switch', null);
  final onTabletop = platformGame(
    'pg_tabletop',
    'Tabletop',
    PlatformType.tabletop,
  );
  final onSteam = platformGame('pg_steam', 'Steam', PlatformType.pc);
  final onOther = platformGame('pg_other', 'Other', null);

  /// An option for [platformGame], offering what the catalog would: a Tabletop
  /// platform Physical only (#797), any other both unless [free] says less.
  CollectionAddOption option(
    PlatformGame platformGame, [
    Set<GameMedium>? free,
  ]) => CollectionAddOption(
    platformGame: platformGame,
    freeMediums:
        free ??
        (platformGame.platformType == PlatformType.tabletop
            ? {GameMedium.physical}
            : _both),
  );

  GameCollection entry({
    String platformGameId = 'pg_1',
    GameMedium medium = GameMedium.physical,
    int quantity = 1,
  }) => GameCollection(
    id: 'gc_1',
    userId: 'user-a',
    platformGameId: platformGameId,
    medium: medium,
    quantity: quantity,
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
  );

  setUpAll(() {
    registerFallbackValue(GameMedium.physical);
    registerFallbackValue(_queuedOp);
  });

  setUp(() {
    repository = _MockGameCollectionRepository();
    sender = _MockSyncOperationSender();
    lease = FakeSessionLease();
    when(() => sender.deliver(any(), any()))
        .thenAnswer((_) async => const SyncDelivered());
    result = null;
    resolved = false;
    stored = {};
    storedChanged = StreamController<void>.broadcast();
    addTearDown(storedChanged.close);
    when(() => repository.watchEntriesForPlatformGames(any())).thenAnswer((
      invocation,
    ) {
      final ids = invocation.positionalArguments.single as Set<String>;
      List<GameCollection> entries() => [
        for (final entry in stored.values)
          if (ids.contains(entry.platformGameId)) entry,
      ];
      return Stream.multi((watcher) {
        watcher.add(entries());
        final changes = storedChanged.stream.listen(
          (_) => watcher.add(entries()),
        );
        watcher.onCancel = changes.cancel;
      });
    });
    when(
      () => repository.addToCollection(
        platformGameId: any(named: 'platformGameId'),
        medium: any(named: 'medium'),
        quantity: any(named: 'quantity'),
        rating: any(named: 'rating'),
        comment: any(named: 'comment'),
      ),
    ).thenAnswer(
      (_) async => (entry: entry(), queued: _queued),
    );
  });

  /// Stores [quantity] copies, whoever put them there: the user's, or a
  /// hydrate's under an open sheet. None is no entry.
  void owning(
    GameMedium medium,
    int quantity, {
    String platformGameId = 'pg_1',
  }) {
    if (quantity == 0) {
      stored.remove((platformGameId, medium));
    } else {
      stored[(platformGameId, medium)] = entry(
        platformGameId: platformGameId,
        medium: medium,
        quantity: quantity,
      );
    }
    storedChanged.add(null);
  }

  void verifyNoAdd() => verifyNever(
    () => repository.addToCollection(
      platformGameId: any(named: 'platformGameId'),
      medium: any(named: 'medium'),
      quantity: any(named: 'quantity'),
      rating: any(named: 'rating'),
      comment: any(named: 'comment'),
    ),
  );

  /// A screen with a button that opens the sheet on [options], Switch alone
  /// unless given, with [platformGameId] chosen.
  ///
  /// With [pushed], that screen is pushed over a home screen, so a pop the
  /// sheet doesn't own shows as that screen gone.
  ///
  /// With [nested], that screen is on a navigator nested in the root one, as
  /// a page under the navigation shell is (#414), inside a
  /// [ScaffoldMessenger] of its own: a SnackBar sent to the root's messenger
  /// has no Scaffold to show in.
  Future<void> open(
    WidgetTester tester, {
    List<CollectionAddOption>? options,
    String? platformGameId,
    TextScaler? textScaler,
    ThemeData? theme,
    bool pushed = false,
    bool nested = false,
  }) async {
    final opener = Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          key: _openKey,
          onPressed: () async {
            result = await showAddToCollectionSheet(
              context,
              repository: repository,
              sender: sender,
              session: lease,
              game: wingspan,
              options: options ?? [option(onSwitch)],
              platformGameId: platformGameId,
            );
            resolved = true;
          },
          child: const Text('Open'),
        ),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: theme ?? BgeTheme.light(),
        localizationsDelegates:
            GameCollectionLocalizations.localizationsDelegates,
        supportedLocales: GameCollectionLocalizations.supportedLocales,
        builder: (context, child) => textScaler == null
            ? child!
            : MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: textScaler),
                child: child!,
              ),
        home: pushed
            ? Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    key: _homeKey,
                    onPressed: () => Navigator.of(context)
                        .push(MaterialPageRoute<void>(builder: (_) => opener)),
                    child: const Text('Home'),
                  ),
                ),
              )
            : nested
            ? ScaffoldMessenger(
                child: Navigator(
                  onGenerateRoute: (_) =>
                      MaterialPageRoute<void>(builder: (_) => opener),
                ),
              )
            : opener,
      ),
    );
    if (pushed) {
      await tester.tap(find.byKey(_homeKey));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byKey(_openKey));
    await tester.pumpAndSettle();
  }

  /// Brings [finder] into view, then taps it.
  Future<void> tapInView(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  /// Opens the dropdown under [field] and picks [label] from its menu.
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

  Future<void> submit(WidgetTester tester) =>
      tapInView(tester, find.byKey(AddToCollectionSheet.submitKey));

  /// [text] drawn in the closed field keyed [field].
  Finder shows(Key field, String text) =>
      find.descendant(of: find.byKey(field), matching: find.text(text));

  /// [label] offered in the open menu.
  Finder offered(String label) => find.descendant(
    of: find.byType(MenuItemButton),
    matching: find.text(label),
  );

  Future<void> dismiss(WidgetTester tester) async {
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
  }

  void verifyAdded(String platformGameId, GameMedium medium) => verify(
    () => repository.addToCollection(
      platformGameId: platformGameId,
      medium: medium,
    ),
  ).called(1);

  testWidgets('the field reads Medium and the title names the game only', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await open(tester);

    expect(find.text(_heading), findsOneWidget);
    expect(find.text('Add Wingspan (Switch)'), findsNothing);
    // The pop-up's own node carries the heading too, as its name (#762).
    expect(
      find.semantics
          .byLabel(_heading)
          .evaluate()
          .where((node) => !node.getSemanticsData().flagsCollection.namesRoute)
          .single,
      isSemantics(isHeader: true),
    );
    expect(shows(AddToCollectionSheet.platformKey, 'Platform'), findsOneWidget);
    expect(shows(AddToCollectionSheet.mediumKey, 'Medium'), findsOneWidget);
    expect(find.text('Physical or digital'), findsNothing);
    semantics.dispose();
  });

  // A screen reader says the route's name as the sheet opens. Material's
  // sheet left it empty on iOS and macOS (#762).
  testWidgets("the sheet's route is named by its heading", (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester);

    expect(routeNameNode(tester, _heading).flagsCollection.scopesRoute, isTrue);
    semantics.dispose();
  }, variant: TargetPlatformVariant.all());

  testWidgets('the platform field lists the options; one option is '
      'preselected', (tester) async {
    await open(tester, options: [option(onTabletop), option(onSteam)]);

    // Two to choose from, and neither chosen for the user: the field reads
    // as an empty medium field does.
    expect(
      shows(AddToCollectionSheet.platformKey, 'Choose one'),
      findsOneWidget,
    );
    expect(shows(AddToCollectionSheet.platformKey, 'Tabletop'), findsNothing);
    expect(shows(AddToCollectionSheet.platformKey, 'Steam'), findsNothing);
    await tapInView(tester, find.byKey(AddToCollectionSheet.platformKey));
    expect(offered('Tabletop'), findsOneWidget);
    expect(offered('Steam'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await dismiss(tester);

    await open(tester, options: [option(onSteam)]);

    expect(shows(AddToCollectionSheet.platformKey, 'Steam'), findsOneWidget);
    await submit(tester);
    verifyAdded('pg_steam', GameMedium.digital);
  });

  testWidgets('submitting with no platform chosen adds nothing and says why', (
    tester,
  ) async {
    await open(tester, options: [option(onTabletop), option(onSteam)]);

    // With no platform there are no mediums to offer yet.
    await tapInView(tester, find.byKey(AddToCollectionSheet.mediumKey));
    expect(find.byType(MenuItemButton), findsNothing);

    await submit(tester);

    expect(find.text(_platformRequired), findsOneWidget);
    expect(find.text(_mediumRequired), findsOneWidget);
    verifyNoAdd();
  });

  // Read-only, never disabled or hidden (STYLE_GUIDE §4): a keyboard or
  // screen-reader user finds the field in its place before it has anything
  // to offer, and no menu opens empty.
  testWidgets('before a platform is chosen, the medium field shows, '
      'read-only and focusable, and opens no menu', (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester, options: [option(onTabletop), option(onSteam)]);

    final field = find.byKey(AddToCollectionSheet.mediumKey);
    expect(shows(AddToCollectionSheet.mediumKey, 'Choose one'), findsOneWidget);
    expect(
      tester
          .widget<InputDecorator>(
            find.descendant(of: field, matching: find.byType(InputDecorator)),
          )
          .decoration
          .enabled,
      isTrue,
    );
    expect(
      find.semantics.byLabel(RegExp('^Medium')).evaluate().single,
      isSemantics(
        isButton: true,
        isReadOnly: true,
        isFocusable: true,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: false,
      ),
    );

    await tester.ensureVisible(field);
    await tester.pumpAndSettle();
    await tester.tap(field, warnIfMissed: false);
    await tester.pumpAndSettle();

    final menu = tester.widget<MenuAnchor>(
      find.descendant(of: field, matching: find.byType(MenuAnchor)),
    );
    expect(menu.controller!.isOpen, isFalse);
    expect(
      find.descendant(of: field, matching: find.byIcon(Icons.arrow_drop_up)),
      findsNothing,
    );
    semantics.dispose();
  });

  // A field with nothing to choose is read-only, not disabled (STYLE_GUIDE
  // §4), whatever the platform (#797).
  for (final (name, platform, free, shown) in [
    ('Tabletop', onTabletop, {GameMedium.physical}, 'Physical'),
    ('Steam', onSteam, {GameMedium.digital}, 'Digital'),
  ]) {
    testWidgets('a platform with one free medium shows it read-only '
        '($name)', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester, options: [option(platform, free)]);

      final field = find.byKey(AddToCollectionSheet.mediumKey);
      expect(shows(AddToCollectionSheet.mediumKey, shown), findsOneWidget);
      expect(
        find.semantics.byLabel(RegExp('^Medium')).evaluate().single,
        isSemantics(isReadOnly: true, isFocusable: true, isButton: true),
      );

      await tester.ensureVisible(field);
      await tester.pumpAndSettle();
      await tester.tap(field, warnIfMissed: false);
      await tester.pumpAndSettle();

      final menu = tester.widget<MenuAnchor>(
        find.descendant(of: field, matching: find.byType(MenuAnchor)),
      );
      expect(menu.controller!.isOpen, isFalse);
      expect(offered(shown), findsNothing);
      semantics.dispose();
    });
  }

  testWidgets('a preselected platform from a chip is chosen', (tester) async {
    await open(
      tester,
      options: [option(onTabletop), option(onSteam)],
      platformGameId: 'pg_steam',
    );

    expect(shows(AddToCollectionSheet.platformKey, 'Steam'), findsOneWidget);
    expect(shows(AddToCollectionSheet.mediumKey, 'Digital'), findsOneWidget);
    await submit(tester);
    verifyAdded('pg_steam', GameMedium.digital);
  });

  testWidgets('the medium field lists the free mediums when there is more '
      'than one', (tester) async {
    await open(tester, options: [option(onSteam)]);

    expect(shows(AddToCollectionSheet.mediumKey, 'Digital'), findsOneWidget);
    await tapInView(tester, find.byKey(AddToCollectionSheet.mediumKey));
    expect(offered('Digital'), findsOneWidget);
    expect(offered('Physical'), findsOneWidget);
  });

  testWidgets('Tabletop starts on Physical, Steam on Digital, an untyped '
      'platform on nothing', (tester) async {
    for (final (platform, start) in [
      (onTabletop, 'Physical'),
      (onSteam, 'Digital'),
      (onSwitch, 'Choose one'),
    ]) {
      await open(tester, options: [option(platform)]);
      expect(
        shows(AddToCollectionSheet.mediumKey, start),
        findsOneWidget,
        reason: platform.platformName,
      );
      await dismiss(tester);
    }

    // The bloc is told each start, so a note can follow it.
    verify(() => repository.watchEntriesForPlatformGames({'pg_tabletop'}))
        .called(1);
    verify(() => repository.watchEntriesForPlatformGames({'pg_steam'}))
        .called(1);
    verifyNever(() => repository.watchEntriesForPlatformGames({'pg_1'}));
  });

  testWidgets('the user can change the starting medium', (tester) async {
    await open(tester, options: [option(onSteam)]);
    expect(shows(AddToCollectionSheet.mediumKey, 'Digital'), findsOneWidget);

    // A Steam game bought on a disc.
    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');

    expect(shows(AddToCollectionSheet.mediumKey, 'Physical'), findsOneWidget);
    await submit(tester);
    verifyAdded('pg_steam', GameMedium.physical);
  });

  testWidgets('platform change re-applies the start unless the user picked a '
      'medium', (tester) async {
    await open(
      tester,
      options: [option(onTabletop), option(onSteam), option(onSwitch)],
    );

    await pick(tester, AddToCollectionSheet.platformKey, 'Tabletop');
    expect(shows(AddToCollectionSheet.mediumKey, 'Physical'), findsOneWidget);
    // The sheet chose Physical, not the user, so Steam's start applies.
    await pick(tester, AddToCollectionSheet.platformKey, 'Steam');
    expect(shows(AddToCollectionSheet.mediumKey, 'Digital'), findsOneWidget);

    // A Steam game bought on a disc.
    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
    // Switch would start on nothing and Steam on Digital: the pick stands.
    await pick(tester, AddToCollectionSheet.platformKey, 'Switch');
    expect(shows(AddToCollectionSheet.mediumKey, 'Physical'), findsOneWidget);
    await pick(tester, AddToCollectionSheet.platformKey, 'Steam');
    expect(shows(AddToCollectionSheet.mediumKey, 'Physical'), findsOneWidget);

    await submit(tester);
    verifyAdded('pg_steam', GameMedium.physical);
  });

  testWidgets('platform change drops a medium the new platform has no room '
      'for', (tester) async {
    await open(
      tester,
      options: [
        option(onSteam),
        option(onSwitch, {GameMedium.digital}),
      ],
      platformGameId: 'pg_steam',
    );
    // Picked by the user, not left at the start.
    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');

    await pick(tester, AddToCollectionSheet.platformKey, 'Switch');

    expect(shows(AddToCollectionSheet.mediumKey, 'Digital'), findsOneWidget);
    expect(shows(AddToCollectionSheet.mediumKey, 'Choose one'), findsNothing);
    // What the field shows is what is sent.
    await submit(tester);
    verifyAdded('pg_1', GameMedium.digital);
  });

  testWidgets('a medium the sheet had to change is no longer kept as the '
      "user's pick", (tester) async {
    await open(
      tester,
      options: [
        option(onSteam),
        option(onSwitch, {GameMedium.digital}),
        option(onOther),
      ],
      platformGameId: 'pg_steam',
    );
    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
    await pick(tester, AddToCollectionSheet.platformKey, 'Switch');

    // Digital was Switch's only room, not the user's choice, so a platform
    // with no start starts on nothing.
    await pick(tester, AddToCollectionSheet.platformKey, 'Other');

    expect(shows(AddToCollectionSheet.mediumKey, 'Choose one'), findsOneWidget);
  });

  group('a medium the sheet sets is announced (#776)', () {
    final onConsole = platformGame(
      'pg_console',
      'Switch',
      PlatformType.console,
    );
    final noteFinder = find.byKey(AddToCollectionSheet.mediumSetKey);

    testWidgets('picking a platform that sets the medium says so', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await open(tester, options: [option(onSteam), option(onConsole)]);

      await pick(tester, AddToCollectionSheet.platformKey, 'Steam');

      const said = 'Medium set to Digital for Steam.';
      expect(find.text(said), findsOneWidget);
      expect(noteFinder, findsOneWidget);
      expect(
        find.semantics.byLabel(said).evaluate().single,
        isSemantics(isLiveRegion: true),
      );
      semantics.dispose();
    });

    testWidgets('the note names the newest platform', (tester) async {
      await open(tester, options: [option(onSteam), option(onConsole)]);

      await pick(tester, AddToCollectionSheet.platformKey, 'Steam');
      // Switch starts on Digital too, so the value doesn't change.
      await pick(tester, AddToCollectionSheet.platformKey, 'Switch');

      expect(find.text('Medium set to Digital for Switch.'), findsOneWidget);
      expect(find.text('Medium set to Digital for Steam.'), findsNothing);
    });

    testWidgets('a read-only medium the sheet set is said too', (
      tester,
    ) async {
      await open(tester, options: [option(onTabletop), option(onSteam)]);

      await pick(tester, AddToCollectionSheet.platformKey, 'Tabletop');

      expect(find.text('Medium set to Physical for Tabletop.'), findsOneWidget);
    });

    testWidgets("the user's own medium pick clears the note", (tester) async {
      await open(tester, options: [option(onSteam), option(onConsole)]);
      await pick(tester, AddToCollectionSheet.platformKey, 'Steam');
      expect(noteFinder, findsOneWidget);

      await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');

      expect(noteFinder, findsNothing);
    });

    testWidgets("re-picking the starting medium counts as the user's", (
      tester,
    ) async {
      await open(tester, options: [option(onSteam), option(onConsole)]);
      await pick(tester, AddToCollectionSheet.platformKey, 'Steam');

      // The value is already Digital: reactive_forms reports nothing.
      await pick(tester, AddToCollectionSheet.mediumKey, 'Digital');
      expect(noteFinder, findsNothing);
      await pick(tester, AddToCollectionSheet.platformKey, 'Switch');

      expect(shows(AddToCollectionSheet.mediumKey, 'Digital'), findsOneWidget);
      expect(noteFinder, findsNothing);
    });

    testWidgets('a platform that starts on nothing leaves no note', (
      tester,
    ) async {
      await open(tester, options: [option(onSteam), option(onOther)]);
      await pick(tester, AddToCollectionSheet.platformKey, 'Steam');

      await pick(tester, AddToCollectionSheet.platformKey, 'Other');

      expect(noteFinder, findsNothing);
    });

    testWidgets('no note on opening', (tester) async {
      await open(
        tester,
        options: [option(onSteam), option(onConsole)],
        platformGameId: 'pg_steam',
      );

      expect(noteFinder, findsNothing);
    });
  });

  testWidgets('a medium owned after opening shows the existing note', (
    tester,
  ) async {
    // Free when the detail page looked, owned by the time the sheet asks.
    owning(GameMedium.physical, 1, platformGameId: 'pg_tabletop');
    await open(tester, options: [option(onTabletop)]);

    expect(find.byKey(AddToCollectionSheet.existingKey), findsOneWidget);
    expect(
      find.text('You have 1 physical copy. Adding 1 makes 2.'),
      findsOneWidget,
    );
  });

  testWidgets('submitting with no medium chosen adds nothing and says why', (
    tester,
  ) async {
    await open(tester);

    await submit(tester);

    expect(find.text(_mediumRequired), findsOneWidget);
    verifyNoAdd();
    expect(find.byKey(AddToCollectionSheet.sheetKey), findsOneWidget);
  });

  testWidgets('adds one physical copy, closes, and says so', (tester) async {
    await open(tester);

    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
    await submit(tester);

    verify(
      () => repository.addToCollection(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
      ),
    ).called(1);
    expect(find.byKey(AddToCollectionSheet.sheetKey), findsNothing);
    expect(find.text('Added Wingspan to your collection.'), findsOneWidget);
    expect(resolved, isTrue);
    expect(result, CollectionSync.synced);
  });

  // #414: a page under the navigation shell is on a nested navigator. The
  // sheet goes on the root one, so its barrier covers the shell's bar too.
  testWidgets('opened from a nested navigator, it goes on the root one, and '
      "says what became of the add on the opener's messenger", (tester) async {
    await open(tester, nested: true);

    final sheet = tester.element(find.byKey(AddToCollectionSheet.sheetKey));
    final opener = tester.element(find.byKey(_openKey));
    expect(
      Navigator.of(sheet),
      same(Navigator.of(opener, rootNavigator: true)),
    );
    expect(Navigator.of(sheet), isNot(same(Navigator.of(opener))));

    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
    await submit(tester);

    verify(
      () => repository.addToCollection(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
      ),
    ).called(1);
    expect(find.byKey(AddToCollectionSheet.sheetKey), findsNothing);
    expect(find.text('Added Wingspan to your collection.'), findsOneWidget);
    expect(result, CollectionSync.synced);
  });

  for (final (outcome, answer, said, sync)
      in <(String, SyncDelivery, String, CollectionSync)>[
        (
          'not sent yet',
          const SyncFailed(SyncFailure.unreachable, 'offline'),
          "Added Wingspan to your collection on this device. It hasn't "
              'reached the server yet.',
          CollectionSync.queued,
        ),
        (
          'refused by the server',
          const SyncParked('400'),
          "The server didn't accept Wingspan. It's saved on this device: "
              'review it from the home screen to try again or discard it.',
          CollectionSync.refused,
        ),
      ]) {
    testWidgets('an add $outcome still closes, and says so', (tester) async {
      when(() => sender.deliver(any(), any())).thenAnswer((_) async => answer);
      await open(tester);

      await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
      await submit(tester);

      verify(() => sender.deliver('sq_1', _queuedOp)).called(1);
      expect(find.byKey(AddToCollectionSheet.sheetKey), findsNothing);
      expect(find.text(said), findsOneWidget);
      expect(result, sync);
    });
  }

  testWidgets('a sheet dismissed while its add is sent still says what became '
      'of it', (tester) async {
    final send = Completer<SyncDelivery>();
    when(() => sender.deliver(any(), any())).thenAnswer((_) => send.future);
    await open(tester);
    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
    // The submit button's progress indicator never settles while it sends.
    await tester.ensureVisible(find.byKey(AddToCollectionSheet.submitKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(AddToCollectionSheet.submitKey));
    await tester.pump();
    verify(() => sender.deliver('sq_1', _queuedOp)).called(1);
    expect(find.byKey(AddToCollectionSheet.sheetKey), findsOneWidget);

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.byKey(AddToCollectionSheet.sheetKey), findsNothing);
    expect(resolved, isFalse);

    send.complete(const SyncFailed(SyncFailure.unreachable, 'timed out'));
    await tester.pumpAndSettle();

    expect(
      find.text(
        "Added Wingspan to your collection on this device. It hasn't reached "
        'the server yet.',
      ),
      findsOneWidget,
    );
    expect(resolved, isTrue);
    expect(result, CollectionSync.queued);
  });

  testWidgets('an add dismissed mid-flight says nothing once the session has '
      'ended', (tester) async {
    final send = Completer<SyncDelivery>();
    when(() => sender.deliver(any(), any())).thenAnswer((_) => send.future);
    await open(tester);
    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
    await tester.ensureVisible(find.byKey(AddToCollectionSheet.submitKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(AddToCollectionSheet.submitKey));
    await tester.pump();

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.byKey(AddToCollectionSheet.sheetKey), findsNothing);
    lease.isLive = false;

    send.complete(const SyncDelivered());
    await tester.pumpAndSettle();

    expect(find.byType(SnackBar), findsNothing);
    // The caller still gets the outcome: only the message is skipped.
    expect(resolved, isTrue);
    expect(result, CollectionSync.synced);
  });

  testWidgets('an add that lands while a dismissed sheet is still leaving '
      'pops nothing else', (tester) async {
    final send = Completer<SyncDelivery>();
    when(() => sender.deliver(any(), any())).thenAnswer((_) => send.future);
    await open(tester, pushed: true);
    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
    await tester.ensureVisible(find.byKey(AddToCollectionSheet.submitKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(AddToCollectionSheet.submitKey));
    await tester.pump();
    verify(() => sender.deliver('sq_1', _queuedOp)).called(1);

    await tester.tapAt(const Offset(10, 10));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // Still on its way out, and still listening.
    expect(find.byKey(AddToCollectionSheet.sheetKey), findsOneWidget);

    send.complete(const SyncDelivered());
    await tester.pumpAndSettle();

    expect(find.byKey(AddToCollectionSheet.sheetKey), findsNothing);
    expect(find.byKey(_openKey), findsOneWidget);
    expect(find.text('Added Wingspan to your collection.'), findsOneWidget);
    expect(result, CollectionSync.synced);
  });

  testWidgets('a sheet dismissed while its add is written says so when the '
      'write fails', (tester) async {
    final write =
        Completer<({GameCollection entry, List<QueuedCollectionOp> queued})>();
    when(
      () => repository.addToCollection(
        platformGameId: any(named: 'platformGameId'),
        medium: any(named: 'medium'),
        quantity: any(named: 'quantity'),
        rating: any(named: 'rating'),
        comment: any(named: 'comment'),
      ),
    ).thenAnswer((_) => write.future);
    await open(tester);
    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
    await tester.ensureVisible(find.byKey(AddToCollectionSheet.submitKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(AddToCollectionSheet.submitKey));
    await tester.pump();

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.byKey(AddToCollectionSheet.sheetKey), findsNothing);
    expect(resolved, isFalse);

    write.completeError(StateError('disposed'));
    await tester.pumpAndSettle();

    expect(
      find.text("Couldn't add Wingspan to your collection."),
      findsOneWidget,
    );
    expect(resolved, isTrue);
    expect(result, isNull);
    verifyNever(() => sender.deliver(any(), any()));
  });

  testWidgets('a sheet dismissed after its failure was shown says nothing '
      'more', (tester) async {
    when(
      () => repository.addToCollection(
        platformGameId: any(named: 'platformGameId'),
        medium: any(named: 'medium'),
        quantity: any(named: 'quantity'),
        rating: any(named: 'rating'),
        comment: any(named: 'comment'),
      ),
    ).thenAnswer((_) async => throw StateError('disposed'));
    await open(tester);
    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
    await submit(tester);
    expect(find.text(_failedTitle), findsOneWidget);

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    expect(find.byKey(AddToCollectionSheet.sheetKey), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(resolved, isTrue);
    expect(result, isNull);
  });

  testWidgets('closed without an add resolves to nothing', (tester) async {
    await open(tester);

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    expect(find.byKey(AddToCollectionSheet.sheetKey), findsNothing);
    expect(resolved, isTrue);
    expect(result, isNull);
    verifyNoAdd();
  });

  for (final (typed, ok) in [
    ('0', false),
    ('-1', false),
    ('1.5', false),
    ('abc', false),
    ('', false),
    (' 2 ', true),
    ('101', false),
  ]) {
    testWidgets('copies "$typed" ${ok ? 'adds' : 'is refused'}', (
      tester,
    ) async {
      await open(tester);
      await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');

      await type(tester, AddToCollectionSheet.quantityKey, typed);
      await submit(tester);

      if (ok) {
        verify(
          () => repository.addToCollection(
            platformGameId: 'pg_1',
            medium: GameMedium.physical,
            quantity: 2,
          ),
        ).called(1);
      } else {
        verifyNoAdd();
        expect(
          find.text(
            typed == '101' ? _tooMany100 : _quantityInvalid,
          ),
          findsOneWidget,
        );
        expect(find.byKey(AddToCollectionSheet.sheetKey), findsOneWidget);
      }
    });
  }

  testWidgets('an owned game takes at most the copies left', (tester) async {
    owning(GameMedium.physical, _storedMax - 7);
    await open(tester);
    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');

    await type(tester, AddToCollectionSheet.quantityKey, '8');
    await submit(tester);

    expect(find.text(_tooMany7), findsOneWidget);
    verifyNoAdd();

    await type(tester, AddToCollectionSheet.quantityKey, '7');
    await submit(tester);

    verify(
      () => repository.addToCollection(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
        quantity: 7,
      ),
    ).called(1);
  });

  testWidgets('copies typed before the medium is chosen are checked against '
      'what is already there once it is found', (tester) async {
    owning(GameMedium.physical, _storedMax - 7);
    await open(tester);
    await type(tester, AddToCollectionSheet.quantityKey, '10');

    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
    await submit(tester);

    expect(find.text(_tooMany7), findsOneWidget);
    verifyNoAdd();
  });

  bool copiesFocused(WidgetTester tester) => tester
      .widget<EditableText>(
        find.descendant(
          of: find.byKey(AddToCollectionSheet.quantityKey),
          matching: find.byType(EditableText),
        ),
      )
      .focusNode
      .hasFocus;

  /// The live regions a screen reader hears [message] from.
  Iterable<SemanticsNode> liveRegionsSaying(String message) => find.semantics
      .byPredicate(
        (node) =>
            node.getSemanticsData().flagsCollection.isLiveRegion &&
            node.getSemanticsData().label == message,
      )
      .evaluate();

  /// What the copies field holds.
  String copiesText(WidgetTester tester) => tester
      .widget<TextField>(
        find.descendant(
          of: find.byKey(AddToCollectionSheet.quantityKey),
          matching: find.byType(TextField),
        ),
      )
      .controller!
      .text;

  Future<void> decrease(WidgetTester tester) =>
      tapInView(tester, find.byKey(AddToCollectionSheet.quantityDecreaseKey));

  Future<void> increase(WidgetTester tester) =>
      tapInView(tester, find.byKey(AddToCollectionSheet.quantityIncreaseKey));

  testWidgets('plus and minus step the copies, which start at 1', (
    tester,
  ) async {
    await open(tester);
    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
    expect(copiesText(tester), '1');

    await increase(tester);
    await increase(tester);
    await increase(tester);
    expect(copiesText(tester), '4');

    await decrease(tester);
    expect(copiesText(tester), '3');

    await submit(tester);
    verify(
      () => repository.addToCollection(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
        quantity: 3,
      ),
    ).called(1);
  });

  testWidgets('minus stops at 1', (tester) async {
    await open(tester);

    await decrease(tester);
    expect(copiesText(tester), '1');

    await type(tester, AddToCollectionSheet.quantityKey, '2');
    await decrease(tester);
    await decrease(tester);
    expect(copiesText(tester), '1');
  });

  testWidgets('minus does nothing to copies that are not a number, and plus '
      'makes them 1', (tester) async {
    await open(tester);
    await type(tester, AddToCollectionSheet.quantityKey, '-4');

    await decrease(tester);
    expect(copiesText(tester), '-4');

    await increase(tester);
    expect(copiesText(tester), '1');
    expect(find.text(_quantityInvalid), findsNothing);
  });

  testWidgets('plus stops where the total reaches the most an entry holds', (
    tester,
  ) async {
    owning(GameMedium.physical, _storedMax - 2);
    await open(tester);
    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');

    await increase(tester);
    await increase(tester);
    expect(copiesText(tester), '2');
    expect(find.textContaining('An entry holds at most'), findsNothing);
  });

  testWidgets('a step button at its limit keeps the focus and reads as '
      'disabled', (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester);
    await type(tester, AddToCollectionSheet.quantityKey, '2');

    final minus = find.byKey(AddToCollectionSheet.quantityDecreaseKey);
    final button = find.descendant(
      of: minus,
      matching: find.byType(IconButton),
    );
    expect(
      tester.getSemantics(minus),
      isSemantics(
        label: 'One fewer copy',
        isButton: true,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );

    Focus.of(tester.element(find.byIcon(Icons.remove))).requestFocus();
    await tester.pump();
    await decrease(tester);
    expect(copiesText(tester), '1');

    expect(
      Focus.of(tester.element(find.byIcon(Icons.remove))).hasFocus,
      isTrue,
    );
    expect(tester.widget<IconButton>(button).onPressed, isNotNull);
    expect(
      tester.getSemantics(minus),
      isSemantics(
        label: 'One fewer copy',
        isButton: true,
        hasEnabledState: true,
        isEnabled: false,
        hasTapAction: false,
      ),
    );
    expect(
      tester.getSemantics(find.byKey(AddToCollectionSheet.quantityIncreaseKey)),
      isSemantics(label: 'One more copy', isEnabled: true, hasTapAction: true),
    );
    semantics.dispose();
  });

  testWidgets('a step tells a screen reader the copies now in the field', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await open(tester);

    await increase(tester);
    expect(
      find.semantics.byLabel('2 copies').evaluate().single,
      isSemantics(isLiveRegion: true),
    );

    await decrease(tester);
    expect(
      find.semantics.byLabel('1 copy').evaluate().single,
      isSemantics(isLiveRegion: true),
    );

    // Typed copies are the field's to read, not the region's.
    await type(tester, AddToCollectionSheet.quantityKey, '5');
    expect(find.semantics.byLabel('5 copies'), findsNothing);
    expect(find.semantics.byLabel('1 copy'), findsNothing);
    semantics.dispose();
  });

  testWidgets('a medium already owned says what the add makes', (tester) async {
    final semantics = tester.ensureSemantics();
    owning(GameMedium.physical, 2);
    await open(tester);

    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
    expect(
      find.text('You have 2 physical copies. Adding 1 makes 3.'),
      findsOneWidget,
    );

    await type(tester, AddToCollectionSheet.quantityKey, '3');
    const note = 'You have 2 physical copies. Adding 3 makes 5.';
    expect(find.text(note), findsOneWidget);
    expect(
      find.semantics.byLabel(note).evaluate().single,
      isSemantics(isLiveRegion: true),
    );

    // What the add makes needs a number to add.
    await type(tester, AddToCollectionSheet.quantityKey, 'abc');
    expect(find.text('You have 2 physical copies.'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('a medium not owned says nothing, and switching to it drops '
      'the note', (tester) async {
    owning(GameMedium.physical, 1);
    await open(tester);

    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
    expect(find.byKey(AddToCollectionSheet.existingKey), findsOneWidget);
    expect(
      find.text('You have 1 physical copy. Adding 1 makes 2.'),
      findsOneWidget,
    );

    await pick(tester, AddToCollectionSheet.mediumKey, 'Digital');
    expect(find.byKey(AddToCollectionSheet.existingKey), findsNothing);
  });

  testWidgets('a rating and a trimmed comment are sent', (tester) async {
    await open(tester);
    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');

    await pick(tester, AddToCollectionSheet.ratingKey, '7 out of 10');
    await type(tester, AddToCollectionSheet.commentKey, ' Great ');
    await submit(tester);

    verify(
      () => repository.addToCollection(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
        rating: 7,
        comment: 'Great',
      ),
    ).called(1);
  });

  testWidgets('No rating and a comment of only spaces are left out, so an '
      'entry added again keeps its old ones', (tester) async {
    await open(tester);
    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');

    await pick(tester, AddToCollectionSheet.ratingKey, '7 out of 10');
    await pick(tester, AddToCollectionSheet.ratingKey, 'No rating');
    await type(tester, AddToCollectionSheet.commentKey, '   ');
    await submit(tester);

    // Omitted named arguments are verified as null.
    verify(
      () => repository.addToCollection(
        platformGameId: 'pg_1',
        medium: GameMedium.physical,
      ),
    ).called(1);
  });

  testWidgets('a failed add keeps the sheet and what was typed', (
    tester,
  ) async {
    when(
      () => repository.addToCollection(
        platformGameId: any(named: 'platformGameId'),
        medium: any(named: 'medium'),
        quantity: any(named: 'quantity'),
        rating: any(named: 'rating'),
        comment: any(named: 'comment'),
      ),
    ).thenAnswer((_) async => throw StateError('disposed'));
    await open(tester);
    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
    await type(tester, AddToCollectionSheet.commentKey, 'Great');

    await submit(tester);

    expect(find.text(_failedTitle), findsOneWidget);
    expect(find.byKey(AddToCollectionSheet.sheetKey), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(AddToCollectionSheet.commentKey),
        matching: find.text('Great'),
      ),
      findsOneWidget,
    );
    expect(resolved, isFalse);

    // Editing retires the failure: it was about what was there before.
    await type(tester, AddToCollectionSheet.commentKey, 'Great game');
    expect(find.text(_failedTitle), findsNothing);
  });

  group('an add refused at the limit (#676)', () {
    /// The repository refusing the first add, and taking any after it.
    void refuseFirstAdd() {
      var refused = false;
      when(
        () => repository.addToCollection(
          platformGameId: any(named: 'platformGameId'),
          medium: any(named: 'medium'),
          quantity: any(named: 'quantity'),
          rating: any(named: 'rating'),
          comment: any(named: 'comment'),
        ),
      ).thenAnswer((invocation) async {
        if (!refused) {
          refused = true;
          throw const CollectionCopyLimitExceeded(
            requested: 10,
            held: _storedMax - 7,
          );
        }
        return (entry: entry(), queued: _queued);
      });
    }

    testWidgets('a submit that beats the watch and passes the limit shows '
        'the copies error', (tester) async {
      refuseFirstAdd();
      // The watch never answers, so the form has no entry to check against.
      when(() => repository.watchEntriesForPlatformGames(any()))
          .thenAnswer((_) => Stream.multi((_) {}));
      await open(tester);
      await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
      await type(tester, AddToCollectionSheet.quantityKey, '10');

      await submit(tester);

      expect(find.text(_tooMany7), findsOneWidget);
      expect(find.text(_failedTitle), findsNothing);
      expect(find.byKey(AddToCollectionSheet.sheetKey), findsOneWidget);
      expect(copiesText(tester), '10');
      expect(copiesFocused(tester), isTrue);
      expect(resolved, isFalse);
    });

    testWidgets('picking another medium after a refusal drops the error and '
        'the next submit is sent', (tester) async {
      refuseFirstAdd();
      await open(tester);
      await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
      await type(tester, AddToCollectionSheet.quantityKey, '10');
      await submit(tester);
      expect(find.text(_tooMany7), findsOneWidget);

      await pick(tester, AddToCollectionSheet.mediumKey, 'Digital');
      expect(find.text(_tooMany7), findsNothing);

      await submit(tester);

      verify(
        () => repository.addToCollection(
          platformGameId: 'pg_1',
          medium: GameMedium.digital,
          quantity: 10,
        ),
      ).called(1);
    });

    testWidgets('after a refusal the copies count the entry it counted', (
      tester,
    ) async {
      refuseFirstAdd();
      owning(GameMedium.physical, 5);
      await open(tester);
      await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
      await type(tester, AddToCollectionSheet.quantityKey, '10');

      // The refusal counts copies the watch hasn't said are there.
      await submit(tester);
      expect(find.text(_tooMany7), findsOneWidget);
      // The note above counts them too, not the five it read before.
      expect(find.text('You have 93 physical copies.'), findsOneWidget);

      // Past what the stored entry leaves room for, the form's own check
      // keeps the error rather than sending what will be refused again.
      await type(tester, AddToCollectionSheet.quantityKey, '8');
      expect(find.text(_tooMany7), findsOneWidget);
      await submit(tester);
      verify(
        () => repository.addToCollection(
          platformGameId: any(named: 'platformGameId'),
          medium: any(named: 'medium'),
          quantity: any(named: 'quantity'),
          rating: any(named: 'rating'),
          comment: any(named: 'comment'),
        ),
      ).called(1);

      await type(tester, AddToCollectionSheet.quantityKey, '7');
      expect(find.text(_tooMany7), findsNothing);
      expect(
        find.text('You have 93 physical copies. Adding 7 makes 100.'),
        findsOneWidget,
      );
    });

    testWidgets('editing the copies clears the error and the next submit is '
        'sent', (tester) async {
      refuseFirstAdd();
      await open(tester);
      await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
      await type(tester, AddToCollectionSheet.quantityKey, '10');
      await submit(tester);
      expect(find.text(_tooMany7), findsOneWidget);

      await type(tester, AddToCollectionSheet.quantityKey, '3');
      expect(find.text(_tooMany7), findsNothing);

      await submit(tester);

      verify(
        () => repository.addToCollection(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
          quantity: 3,
        ),
      ).called(1);
      expect(resolved, isTrue);
    });

    testWidgets('a submit that a sync filled the entry under says the entry '
        'is full', (tester) async {
      final semantics = tester.ensureSemantics();
      when(
        () => repository.addToCollection(
          platformGameId: any(named: 'platformGameId'),
          medium: any(named: 'medium'),
          quantity: any(named: 'quantity'),
          rating: any(named: 'rating'),
          comment: any(named: 'comment'),
        ),
      ).thenAnswer((_) async {
        owning(GameMedium.physical, _storedMax);
        throw const CollectionCopyLimitExceeded(
          requested: 1,
          held: _storedMax,
        );
      });
      owning(GameMedium.physical, _storedMax - 1);
      await open(tester);
      await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');

      await submit(tester);

      expect(find.text(_copiesFull), findsOneWidget);
      expect(liveRegionsSaying(_copiesFull), hasLength(1));
      expect(copiesFocused(tester), isTrue);
      expect(find.text(_failedTitle), findsNothing);
      semantics.dispose();
    });
  });

  group('at a hundred owned (#1134)', () {
    final full = find.byKey(AddToCollectionSheet.fullKey);

    /// Opens the sheet on Tabletop, whose one medium is chosen already, with
    /// [owned] physical copies stored.
    Future<void> openOwning(WidgetTester tester, int owned) async {
      owning(GameMedium.physical, owned, platformGameId: 'pg_tabletop');
      await open(tester, options: [option(onTabletop)]);
    }

    testWidgets('the sheet opens saying so, once, and heard', (tester) async {
      final semantics = tester.ensureSemantics();
      await openOwning(tester, _storedMax);

      expect(full, findsOneWidget);
      expect(find.text(_copiesFull), findsOneWidget);
      expect(liveRegionsSaying(_copiesFull), hasLength(1));
      // The reason says what is owned; a second count would only repeat it.
      expect(find.byKey(AddToCollectionSheet.existingKey), findsNothing);
      semantics.dispose();
    });

    testWidgets('an entry holding more, from before the limit, is full too', (
      tester,
    ) async {
      const owns120 =
          'You already have 120 copies of this. An entry holds at most 100.';
      await openOwning(tester, _storedMax + 20);

      expect(find.text(owns120), findsOneWidget);
      await submit(tester);
      verifyNoAdd();
      expect(shows(AddToCollectionSheet.quantityKey, owns120), findsOne);
      expect(find.text(owns120), findsOneWidget);
    });

    testWidgets('the copies field stays, read-only, with its value', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await openOwning(tester, _storedMax);

      final field = tester.widget<TextField>(
        find.descendant(
          of: find.byKey(AddToCollectionSheet.quantityKey),
          matching: find.byType(TextField),
        ),
      );
      expect(field.readOnly, isTrue);
      expect(field.enabled, isNot(false));
      expect(copiesText(tester), '1');

      for (final key in [
        AddToCollectionSheet.quantityDecreaseKey,
        AddToCollectionSheet.quantityIncreaseKey,
      ]) {
        expect(
          tester.getSemantics(find.byKey(key)),
          isSemantics(
            isButton: true,
            hasEnabledState: true,
            isEnabled: false,
            hasTapAction: false,
          ),
        );
      }
      await increase(tester);
      expect(copiesText(tester), '1');
      semantics.dispose();
    });

    testWidgets('the submit is refused with the reason announced', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await openOwning(tester, _storedMax);
      expect(
        find.semantics.byLabel('Add to collection').evaluate().single,
        isSemantics(isButton: true, isEnabled: true, hasTapAction: true),
      );
      final before = liveRegionsSaying(_copiesFull).single.id;

      await submit(tester);

      verifyNoAdd();
      expect(find.byKey(AddToCollectionSheet.sheetKey), findsOneWidget);
      // The field's error now, in place of the note: a new live region, so it
      // is said again, and one, so it is said once.
      expect(full, findsNothing);
      expect(shows(AddToCollectionSheet.quantityKey, _copiesFull), findsOne);
      expect(find.text(_copiesFull), findsOneWidget);
      expect(liveRegionsSaying(_copiesFull).single.id, isNot(before));
      expect(copiesFocused(tester), isTrue);

      // A second submit is refused the same way.
      await submit(tester);
      verifyNoAdd();
      expect(find.text(_copiesFull), findsOneWidget);
      expect(copiesFocused(tester), isTrue);
      semantics.dispose();
    });

    testWidgets('tabbing past the copies says nothing more', (tester) async {
      await openOwning(tester, _storedMax);

      await tester.tap(find.byKey(AddToCollectionSheet.quantityKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AddToCollectionSheet.commentKey));
      await tester.pumpAndSettle();

      expect(full, findsOneWidget);
      expect(find.text(_copiesFull), findsOneWidget);
    });

    testWidgets('what is stored changing under the open sheet moves the '
        'bound and the message', (tester) async {
      await openOwning(tester, _storedMax - 1);
      expect(find.text(_copiesFull), findsNothing);
      await type(tester, AddToCollectionSheet.quantityKey, '2');
      await submit(tester);
      expect(find.text(_tooMany1), findsOneWidget);

      owning(GameMedium.physical, _storedMax, platformGameId: 'pg_tabletop');
      await tester.pumpAndSettle();
      expect(find.text(_tooMany1), findsNothing);
      expect(find.text(_copiesFull), findsOneWidget);
      expect(copiesText(tester), '2');
      await submit(tester);
      verifyNoAdd();

      // Two sold elsewhere: the copies typed fit again, and nothing says
      // otherwise.
      owning(
        GameMedium.physical,
        _storedMax - 2,
        platformGameId: 'pg_tabletop',
      );
      await tester.pumpAndSettle();
      expect(find.text(_copiesFull), findsNothing);
      expect(
        find.text('You have 98 physical copies. Adding 2 makes 100.'),
        findsOneWidget,
      );
      await submit(tester);
      verify(
        () => repository.addToCollection(
          platformGameId: 'pg_tabletop',
          medium: GameMedium.physical,
          quantity: 2,
        ),
      ).called(1);
    });

    testWidgets('an entry removed under the open sheet counts as none', (
      tester,
    ) async {
      await openOwning(tester, _storedMax);

      owning(GameMedium.physical, 0, platformGameId: 'pg_tabletop');
      await tester.pumpAndSettle();

      expect(find.text(_copiesFull), findsNothing);
      await submit(tester);
      verifyAdded('pg_tabletop', GameMedium.physical);
    });

    testWidgets('another medium of the game has its own hundred', (
      tester,
    ) async {
      owning(GameMedium.physical, _storedMax);
      await open(tester);
      await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
      await submit(tester);
      expect(find.text(_copiesFull), findsOneWidget);

      await pick(tester, AddToCollectionSheet.mediumKey, 'Digital');

      expect(find.text(_copiesFull), findsNothing);
      await submit(tester);
      verifyAdded('pg_1', GameMedium.digital);
    });
  });

  // A failure stays until the user edits the form, whatever a sync brings.
  testWidgets('a sync under a failed add leaves its failure showing', (
    tester,
  ) async {
    when(
      () => repository.addToCollection(
        platformGameId: any(named: 'platformGameId'),
        medium: any(named: 'medium'),
        quantity: any(named: 'quantity'),
        rating: any(named: 'rating'),
        comment: any(named: 'comment'),
      ),
    ).thenAnswer((_) async => throw StateError('disposed'));
    await open(tester);
    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
    await submit(tester);
    expect(find.text(_failedTitle), findsOneWidget);

    owning(GameMedium.physical, 4);
    await tester.pumpAndSettle();

    expect(
      find.text('You have 4 physical copies. Adding 1 makes 5.'),
      findsOneWidget,
    );
    expect(find.text(_failedTitle), findsOneWidget);
  });

  // An add for a game already owned adds copies, and not the game (#1134).
  for (final (name, ops, said) in <(String, List<SyncOperation>, String)>[
    ('one copy', [_addCopy(1)], 'Added another copy of Wingspan.'),
    (
      'three copies',
      [
        for (final n in [1, 2, 3]) _addCopy(n),
      ],
      'Added 3 more copies of Wingspan.',
    ),
    (
      // The rating is a change of its own, and no copy.
      'one copy and a rating',
      [
        const UpdateCollectionOperation(collectionId: 'gc_1', rating: 7),
        _addCopy(1),
      ],
      'Added another copy of Wingspan.',
    ),
  ]) {
    testWidgets('$name of a game already owned says so', (tester) async {
      when(
        () => repository.addToCollection(
          platformGameId: any(named: 'platformGameId'),
          medium: any(named: 'medium'),
          quantity: any(named: 'quantity'),
          rating: any(named: 'rating'),
          comment: any(named: 'comment'),
        ),
      ).thenAnswer(
        (_) async => (
          entry: entry(),
          queued: [
            for (final (n, op) in ops.indexed)
              (syncQueueId: 'sq_$n', operation: op),
          ],
        ),
      );
      await open(tester);
      await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
      await submit(tester);

      expect(find.text(said), findsOneWidget);
    });
  }

  // The messages for an add not all confirmed stay as they are.
  for (final (outcome, delivery, said) in <(String, SyncDelivery, String)>[
    (
      'waiting',
      const SyncNotClaimed(),
      "Added Wingspan to your collection on this device. It hasn't reached "
          'the server yet.',
    ),
    (
      'refused',
      const SyncParked('400'),
      "The server didn't accept Wingspan. It's saved on this device: review "
          'it from the home screen to try again or discard it.',
    ),
  ]) {
    testWidgets('a copy of a game already owned, $outcome, says what the game '
        'itself would', (tester) async {
      when(() => sender.deliver(any(), any()))
          .thenAnswer((_) async => delivery);
      when(
        () => repository.addToCollection(
          platformGameId: any(named: 'platformGameId'),
          medium: any(named: 'medium'),
          quantity: any(named: 'quantity'),
          rating: any(named: 'rating'),
          comment: any(named: 'comment'),
        ),
      ).thenAnswer(
        (_) async => (
          entry: entry(),
          queued: [(syncQueueId: 'sq_1', operation: _addCopy(1))],
        ),
      );
      await open(tester);
      await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
      await submit(tester);

      expect(find.text(said), findsOneWidget);
    });
  }

  // The first copy can land while a later one waits or is refused, so what
  // is said of several doesn't say it of all of them.
  for (final (outcome, answers, said, sync)
      in <(String, List<SyncDelivery>, String, CollectionSync)>[
        (
          'all landing',
          const [SyncDelivered(), SyncDelivered(), SyncDelivered()],
          'Added Wingspan to your collection.',
          CollectionSync.synced,
        ),
        (
          'one waiting',
          const [SyncDelivered(), SyncDelivered(), SyncNotClaimed()],
          'Added Wingspan to your collection on this device. Not everything '
              'has reached the server yet.',
          CollectionSync.queued,
        ),
        (
          'one refused',
          const [SyncDelivered(), SyncParked('400'), SyncDelivered()],
          "The server didn't accept everything you added for Wingspan. It's "
              'saved on this device: review it from the home screen to try '
              'again or discard it.',
          CollectionSync.refused,
        ),
      ]) {
    testWidgets('three copies, $outcome', (tester) async {
      when(
        () => repository.addToCollection(
          platformGameId: any(named: 'platformGameId'),
          medium: any(named: 'medium'),
          quantity: any(named: 'quantity'),
          rating: any(named: 'rating'),
          comment: any(named: 'comment'),
        ),
      ).thenAnswer(
        (_) async => (
          entry: entry(),
          queued: [
            ..._queued,
            for (final n in [2, 3])
              (
                syncQueueId: 'sq_$n',
                operation: AddCopyOperation(
                  collectionId: 'gc_1',
                  clientRequestId: 'copy_$n',
                  draft: CopyDraft.empty,
                ),
              ),
          ],
        ),
      );
      final left = [...answers];
      when(() => sender.deliver(any(), any()))
          .thenAnswer((_) async => left.removeAt(0));
      await open(tester);

      await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
      await type(tester, AddToCollectionSheet.quantityKey, '3');
      await submit(tester);

      expect(find.text(said), findsOneWidget);
      expect(result, sync);
    });
  }

  testWidgets('the comment field ends above the keyboard', (tester) async {
    useViewSize(tester, const Size(400, 800));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await open(tester);

    final comment = find.byKey(AddToCollectionSheet.commentKey);
    await tester.showKeyboard(comment);
    await tester.pumpAndSettle();

    expect(tester.getRect(comment).bottom, lessThanOrEqualTo(800 - 300));
  });

  testWidgets('lays out at 320dp and 2x text', (tester) async {
    useViewSize(tester, const Size(320, 640));
    owning(GameMedium.physical, 2);
    await open(tester, textScaler: const TextScaler.linear(2));

    await pick(tester, AddToCollectionSheet.mediumKey, 'Physical');
    await pick(tester, AddToCollectionSheet.ratingKey, '10 out of 10');

    expect(tester.takeException(), isNull);
    expect(find.text(_heading), findsOneWidget);
    expect(
      find.text('You have 2 physical copies. Adding 1 makes 3.'),
      findsOneWidget,
    );
    expect(find.text('10 out of 10'), findsOneWidget);
  });

  group('accessibility audit', () {
    for (final (state, owned, arrange)
        in <(String, int, Future<void> Function(WidgetTester)?)>[
          ('nothing owned', 0, null),
          ('some owned', 2, null),
          ('a hundred owned', _storedMax, null),
          ('a hundred owned, a refused submit', _storedMax, submit),
        ]) {
      auditScreen(
        'add sheet, $state, whole page',
        pump: (tester, theme) {
          owning(GameMedium.physical, owned, platformGameId: 'pg_tabletop');
          return open(tester, options: [option(onTabletop)], theme: theme);
        },
        arrange: (tester) async {
          await useWholePage(tester);
          await arrange?.call(tester);
          expectWholePage(
            tester,
            within: find.byKey(AddToCollectionSheet.sheetKey),
          );
        },
      );
    }
  });
}
