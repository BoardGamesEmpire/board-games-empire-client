import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_filters/game_filters.dart';
import 'package:models/domain.dart';

import '../support/game_filters_app.dart';

// #715: the sheet's medium section, its missing-base switch and its
// leave-out switches, each offered only where the options ask for it. The
// game search opens it with none of them; its own suite covers that sheet.

const _nothingChosen = 'Choose something above first';

/// The leave-out switch under [facet]'s section.
Finder _flip(CollectionFacet facet) =>
    find.byKey(GameFilterKeys.exclude(facet));

/// Whether the switch [finder] finds can be turned.
bool _enabled(WidgetTester tester, Finder finder) =>
    tester.widget<SwitchListTile>(finder).onChanged != null;

void main() {
  // #1101: the sheet is a page of its own, its title the first level and
  // each section's heading, chips or range, the second.
  testWidgets('the title is a level 1 heading and each section a level 2', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    try {
      await openFilterSheet(tester, options: everyOption);

      headingNode(tester, 'Filters', level: 1);
      for (final section in ['Content type', 'Platform', 'Medium']) {
        headingNode(tester, section, level: 2);
      }
      for (final range in ['Publish year', 'Players', 'Play time']) {
        headingNode(tester, range, level: 2);
      }
    } finally {
      handle.dispose();
    }
  });

  testWidgets('the default options show no medium, missing-base or leave-out '
      'controls', (tester) async {
    await openFilterSheet(tester);

    for (final medium in GameMedium.values) {
      expect(find.byKey(GameFilterKeys.medium(medium)), findsNothing);
    }
    expect(find.text('Medium'), findsNothing);
    expect(find.byKey(GameFilterKeys.missingBaseGame), findsNothing);
    for (final facet in CollectionFacet.values) {
      expect(_flip(facet), findsNothing);
    }
    // Only the three ranges' switches that keep games with no value.
    expect(find.byType(SwitchListTile), findsNWidgets(3));
  });

  testWidgets('a medium chip sends the medium', (tester) async {
    final sent = await openFilterSheet(
      tester,
      options: const GameFilterOptions(medium: true),
    );

    expect(find.text('Medium'), findsOneWidget);
    expect(find.text('Physical'), findsOneWidget);
    await tapInSheet(
      tester,
      find.byKey(GameFilterKeys.medium(GameMedium.digital)),
    );

    expect(sent.last, const CollectionFilter(mediums: {GameMedium.digital}));
    expect(
      tester
          .widget<FilterChip>(
            find.byKey(GameFilterKeys.medium(GameMedium.digital)),
          )
          .selected,
      isTrue,
    );
  });

  testWidgets('the medium section comes after Platform', (tester) async {
    await openFilterSheet(
      tester,
      options: const GameFilterOptions(medium: true),
    );

    final platform = tester.getRect(find.text('Platform'));
    final medium = tester.getRect(find.text('Medium'));
    final year = tester.getRect(find.text('Publish year'));
    expect(medium.top, greaterThan(platform.bottom));
    expect(year.top, greaterThan(medium.bottom));
  });

  testWidgets('the leave-out switch is disabled until its section narrows', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final sent = await openFilterSheet(tester, options: everyOption);
    final flip = _flip(CollectionFacet.platformType);

    // Disabled, not hidden, and it says why, shown and spoken.
    expect(_enabled(tester, flip), isFalse);
    expect(
      find.descendant(of: flip, matching: find.text(_nothingChosen)),
      findsOneWidget,
    );
    expect(
      tester.getSemantics(flip),
      isSemantics(
        label: 'Platform, leave these out instead\n$_nothingChosen',
        hasToggledState: true,
        isToggled: false,
        hasEnabledState: true,
        isEnabled: false,
      ),
    );

    await tapInSheet(
      tester,
      find.byKey(GameFilterKeys.platformType(PlatformType.tabletop)),
    );
    expect(_enabled(tester, flip), isTrue);
    expect(
      find.descendant(of: flip, matching: find.text(_nothingChosen)),
      findsNothing,
    );
    expect(
      tester.getSemantics(flip),
      isSemantics(
        label: 'Platform, leave these out instead',
        hasToggledState: true,
        isToggled: false,
        hasEnabledState: true,
        isEnabled: true,
      ),
    );

    await tapInSheet(tester, flip);
    expect(
      sent.last,
      const CollectionFilter(
        game: GameSearchFilter(platformTypes: {PlatformType.tabletop}),
        excluded: {CollectionFacet.platformType},
      ),
    );
    expect(tester.getSemantics(flip), isSemantics(isToggled: true));
    handle.dispose();
  });

  testWidgets('every section that can narrow has its own leave-out switch, '
      'under its controls', (tester) async {
    await openFilterSheet(tester, options: everyOption);

    for (final facet in CollectionFacet.values) {
      expect(_flip(facet), findsOneWidget, reason: '$facet');
      expect(_enabled(tester, _flip(facet)), isFalse, reason: '$facet');
    }
    double top(Finder finder) => tester.getRect(finder).top;
    expect(
      top(_flip(CollectionFacet.platformType)),
      greaterThan(
        top(find.byKey(GameFilterKeys.platformType(PlatformType.other))),
      ),
    );
    expect(
      top(_flip(CollectionFacet.playerCount)),
      greaterThan(
        top(
          find.byKey(
            GameFilterKeys.includeUnknown(CollectionFacet.playerCount),
          ),
        ),
      ),
    );
    expect(
      top(_flip(CollectionFacet.missingBaseGame)),
      greaterThan(top(find.byKey(GameFilterKeys.missingBaseGame))),
    );
  });

  testWidgets('a focused switch row is ringed (#758)', (tester) async {
    await openFilterSheet(
      tester,
      initial: const CollectionFilter(missingBaseGame: true),
      options: everyOption,
    );

    for (final key in [
      GameFilterKeys.missingBaseGame,
      GameFilterKeys.includeUnknown(CollectionFacet.playTime),
      GameFilterKeys.exclude(CollectionFacet.missingBaseGame),
    ]) {
      expect(
        await keyboardFocusShowsRing(
          tester,
          find.descendant(of: find.byKey(key), matching: find.byType(Text)),
        ),
        isTrue,
        reason: '$key',
      );
    }
  });

  group('the missing-base switch', () {
    testWidgets('is last, and sends the filter', (tester) async {
      final sent = await openFilterSheet(
        tester,
        options: const GameFilterOptions(missingBaseGame: true),
      );
      final missingBase = find.byKey(GameFilterKeys.missingBaseGame);

      expect(
        find.descendant(
          of: missingBase,
          matching: find.text('Only expansions missing their base game'),
        ),
        findsOneWidget,
      );
      expect(
        tester.getRect(missingBase).top,
        greaterThan(
          tester
              .getRect(
                find.byKey(
                  GameFilterKeys.includeUnknown(CollectionFacet.playTime),
                ),
              )
              .top,
        ),
      );

      await tapInSheet(tester, missingBase);
      expect(sent.last, const CollectionFilter(missingBaseGame: true));
    });

    testWidgets('can be flipped once it is on, and its flip goes when it is '
        'turned off', (tester) async {
      final sent = await openFilterSheet(tester, options: everyOption);
      final missingBase = find.byKey(GameFilterKeys.missingBaseGame);
      final flip = _flip(CollectionFacet.missingBaseGame);

      expect(_enabled(tester, flip), isFalse);
      await tapInSheet(tester, missingBase);
      expect(_enabled(tester, flip), isTrue);

      await tapInSheet(tester, flip);
      expect(
        sent.last,
        const CollectionFilter(
          missingBaseGame: true,
          excluded: {CollectionFacet.missingBaseGame},
        ),
      );

      await tapInSheet(tester, missingBase);
      expect(sent.last, const CollectionFilter());
      expect(_enabled(tester, flip), isFalse);
      expect(tester.widget<SwitchListTile>(flip).value, isFalse);
    });
  });

  group('a flip never outlives its choices', () {
    testWidgets('it stays while a choice is left, and goes with the last', (
      tester,
    ) async {
      final sent = await openFilterSheet(
        tester,
        options: everyOption,
        initial: const CollectionFilter(
          game: GameSearchFilter(
            platformTypes: {PlatformType.tabletop, PlatformType.pc},
          ),
          excluded: {CollectionFacet.platformType},
        ),
      );

      await tapInSheet(
        tester,
        find.byKey(GameFilterKeys.platformType(PlatformType.tabletop)),
      );
      expect(
        sent.last,
        const CollectionFilter(
          game: GameSearchFilter(platformTypes: {PlatformType.pc}),
          excluded: {CollectionFacet.platformType},
        ),
      );

      await tapInSheet(
        tester,
        find.byKey(GameFilterKeys.platformType(PlatformType.pc)),
      );
      expect(sent.last, const CollectionFilter());
      expect(sent, hasLength(2));
    });

    testWidgets("a range's flip goes as the range is cleared", (tester) async {
      final sent = await openFilterSheet(
        tester,
        options: everyOption,
        initial: CollectionFilter(
          game: GameSearchFilter(playTime: GameLengthBand.medium.range),
          excluded: const {CollectionFacet.playTime},
        ),
      );

      // The chosen band, tapped again, clears the play time.
      await tapInSheet(
        tester,
        find.byKey(GameFilterKeys.band(GameLengthBand.medium)),
      );

      expect(sent.last, const CollectionFilter());
    });

    testWidgets('a reversed range keeps its flip, though it narrows nothing', (
      tester,
    ) async {
      final sent = await openFilterSheet(
        tester,
        options: everyOption,
        initial: const CollectionFilter(
          game: GameSearchFilter(playerCount: GameSearchRange(min: 4, max: 2)),
          excluded: {CollectionFacet.playerCount},
        ),
      );
      final flip = _flip(CollectionFacet.playerCount);

      expect(_enabled(tester, flip), isFalse);
      expect(tester.widget<SwitchListTile>(flip).value, isTrue);

      await tapInSheet(
        tester,
        find.byKey(GameFilterKeys.contentType(ContentType.baseGame)),
      );
      expect(sent.last.excluded, {CollectionFacet.playerCount});
    });
  });

  group("a flipped range's no-value switch", () {
    // Each range, its no-value switch's two titles, and a filter with a
    // bound in it.
    const ranges = [
      (
        CollectionFacet.publishYear,
        include: 'Include games with no year',
        leaveOut: 'Leave out games with no year too',
        filter: GameSearchFilter(publishYear: GameSearchRange(min: 2000)),
      ),
      (
        CollectionFacet.playerCount,
        include: 'Include games with no player count',
        leaveOut: 'Leave out games with no player count too',
        filter: GameSearchFilter(playerCount: GameSearchRange(min: 2)),
      ),
      (
        CollectionFacet.playTime,
        include: 'Include games with no play time',
        leaveOut: 'Leave out games with no play time too',
        filter: GameSearchFilter(playTime: GameSearchRange(max: 30)),
      ),
    ];

    for (final (facet, :include, :leaveOut, :filter) in ranges) {
      testWidgets('says it leaves out under a flipped $facet, and includes '
          'once the flip is off', (tester) async {
        final handle = tester.ensureSemantics();
        final sent = await openFilterSheet(
          tester,
          options: everyOption,
          initial: CollectionFilter(game: filter, excluded: {facet}),
        );
        final unknown = find.byKey(GameFilterKeys.includeUnknown(facet));

        expect(
          find.descendant(of: unknown, matching: find.text(leaveOut)),
          findsOneWidget,
        );
        expect(find.text(include), findsNothing);
        expect(tester.getSemantics(unknown), isSemantics(label: leaveOut));

        // The switch keeps its value through the flip: only its title
        // changes.
        await tapInSheet(tester, unknown);
        expect(sent.last.excluded, {facet});
        expect(tester.widget<SwitchListTile>(unknown).value, isTrue);
        expect(
          find.descendant(of: unknown, matching: find.text(leaveOut)),
          findsOneWidget,
        );

        await tapInSheet(tester, _flip(facet));
        expect(sent.last.excluded, isEmpty);
        expect(tester.widget<SwitchListTile>(unknown).value, isTrue);
        expect(
          find.descendant(of: unknown, matching: find.text(include)),
          findsOneWidget,
        );
        expect(find.text(leaveOut), findsNothing);
        expect(tester.getSemantics(unknown), isSemantics(label: include));
        handle.dispose();
      });
    }

    testWidgets('the default options never show the leave-out wording', (
      tester,
    ) async {
      await openFilterSheet(
        tester,
        initial: const CollectionFilter(
          game: GameSearchFilter(
            publishYear: GameSearchRange(min: 2000),
            playerCount: GameSearchRange(min: 2),
            playTime: GameSearchRange(max: 30),
          ),
        ),
      );

      for (final (_, :include, :leaveOut, filter: _) in ranges) {
        expect(find.text(include), findsOneWidget);
        expect(find.text(leaveOut), findsNothing);
      }
    });
  });

  group('Clear all', () {
    testWidgets('clears the flips', (tester) async {
      final sent = await openFilterSheet(
        tester,
        options: everyOption,
        initial: const CollectionFilter(
          query: 'cat',
          game: GameSearchFilter(
            platformTypes: {PlatformType.tabletop},
            playerCount: GameSearchRange(min: 2, max: 4),
          ),
          mediums: {GameMedium.physical},
          missingBaseGame: true,
          excluded: {
            CollectionFacet.platformType,
            CollectionFacet.playerCount,
            CollectionFacet.medium,
            CollectionFacet.missingBaseGame,
          },
        ),
      );

      await tapInSheet(tester, find.byKey(GameFilterKeys.clearAll));

      expect(sent.last, const CollectionFilter(query: 'cat'));
      for (final facet in CollectionFacet.values) {
        expect(tester.widget<SwitchListTile>(_flip(facet)).value, isFalse);
      }
    });

    testWidgets('clears only what the options offer, with the flips that go '
        'with it', (tester) async {
      final sent = await openFilterSheet(
        tester,
        options: const GameFilterOptions(
          contentTypes: [ContentType.baseGame],
          exclusion: true,
        ),
        initial: const CollectionFilter(
          query: 'cat',
          game: GameSearchFilter(
            contentTypes: {ContentType.baseGame, ContentType.expansion},
            platformTypes: {PlatformType.pc},
          ),
          mediums: {GameMedium.digital},
          missingBaseGame: true,
          excluded: {
            CollectionFacet.contentType,
            CollectionFacet.platformType,
            CollectionFacet.medium,
          },
        ),
      );

      await tapInSheet(tester, find.byKey(GameFilterKeys.clearAll));

      // The expansion and the medium aren't offered, so they stay, and so do
      // their flips.
      expect(
        sent.last,
        const CollectionFilter(
          query: 'cat',
          game: GameSearchFilter(contentTypes: {ContentType.expansion}),
          mediums: {GameMedium.digital},
          missingBaseGame: true,
          excluded: {CollectionFacet.contentType, CollectionFacet.medium},
        ),
      );
      expect(
        tester
            .widget<TextButton>(find.byKey(GameFilterKeys.clearAll))
            .onPressed,
        isNull,
      );
    });

    testWidgets('is disabled while only what the options leave out is chosen', (
      tester,
    ) async {
      await openFilterSheet(
        tester,
        initial: const CollectionFilter(
          query: 'cat',
          mediums: {GameMedium.digital},
          missingBaseGame: true,
        ),
      );

      expect(
        tester
            .widget<TextButton>(find.byKey(GameFilterKeys.clearAll))
            .onPressed,
        isNull,
      );
    });
  });

  // A range field filled without focus, as an assistive tool's set-text
  // fills it, commits from its dispose as the sheet closes, when nothing may
  // be marked to build.
  testWidgets('a bound a field still holds as the sheet closes reaches a '
      'caller that rebuilds on every change', (tester) async {
    await tester.pumpWidget(gameFiltersApp(const _RebuildingOpener()));
    await tester.tap(find.byKey(openSheetKey));
    await tester.pumpAndSettle();
    final from = find.byKey(
      GameFilterKeys.rangeField(CollectionFacet.playerCount, from: true),
    );
    await tester.ensureVisible(from);
    await tester.pumpAndSettle();
    tester.widget<TextField>(from).controller!.text = '4';
    await tester.pump();

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byKey(GameFilterKeys.sheet), findsNothing);
    expect(find.text('from 4'), findsOneWidget);
  });

  // #414: a page under the navigation shell is on a nested navigator. The
  // sheet goes on the root one, so its barrier covers the shell's bar too.
  testWidgets('opened from a nested navigator, it goes on the root one, and '
      "says why a range was dropped on the opener's messenger", (tester) async {
    await openFilterSheet(tester, nested: true);

    final sheet = tester.element(find.byKey(GameFilterKeys.sheet));
    final opener = tester.element(find.byKey(openSheetKey));
    expect(
      Navigator.of(sheet),
      same(Navigator.of(opener, rootNavigator: true)),
    );
    expect(Navigator.of(sheet), isNot(same(Navigator.of(opener))));

    final from = find.byKey(
      GameFilterKeys.rangeField(CollectionFacet.playerCount, from: true),
    );
    await tester.ensureVisible(from);
    await tester.pumpAndSettle();
    await tester.enterText(from, '0');
    await tester.pump();
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    expect(find.byKey(GameFilterKeys.sheet), findsNothing);
    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.text('Player count not applied. Must be at least 1.'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('at 320x640 and text scale 2.0, the sheet with every option on '
      'has no overflow, and each switch row is at least 48dp tall', (
    tester,
  ) async {
    useNarrowWindowAndLargeText(tester);
    await openFilterSheet(
      tester,
      options: everyOption,
      initial: const CollectionFilter(
        game: GameSearchFilter(platformTypes: {PlatformType.tabletop}),
        mediums: {GameMedium.physical},
        excluded: {CollectionFacet.platformType},
      ),
    );

    expect(tester.takeException(), isNull);
    final switches = find.byType(SwitchListTile);
    // Three keep-unknown switches, the missing-base switch, and a leave-out
    // switch per facet.
    expect(switches, findsNWidgets(4 + CollectionFacet.values.length));
    for (final row in switches.evaluate()) {
      expect(
        tester.getSize(find.byWidget(row.widget)).height,
        greaterThanOrEqualTo(48),
        reason: '${row.widget.key}',
      );
    }
  });

  // #634: the game search's choice of sources, offered only where the
  // caller passes a section. The collection's sheet has none.
  group('Sources (#634)', () {
    const named = [(id: 'a', name: 'A'), (id: 'b', name: 'B')];
    const helper = 'None chosen searches them all.';

    /// Opens the sheet with a Sources section on [initial], offering
    /// [dataGateways] by name. Returns the sources it sends, in order, and
    /// the filters. What Clear all sends as one goes to [clearedAll]; with
    /// none passed, it fails the test.
    Future<({List<GameSearchSources> sources, List<CollectionFilter> filters})>
    openWithSources(
      WidgetTester tester, {
      GameSearchSources initial = const GameSearchSources(),
      List<({String id, String name})> dataGateways = const [],
      CollectionFilter filter = const CollectionFilter(),
      List<CollectionFilter>? clearedAll,
    }) async {
      final sources = <GameSearchSources>[];
      final filters = await openFilterSheet(
        tester,
        initial: filter,
        sources: GameFilterSources(
          initial: initial,
          dataGateways: dataGateways,
          onChanged: sources.add,
          onClearAll:
              clearedAll?.add ?? (_) => fail('Clear all sent both as one'),
        ),
      );
      return (sources: sources, filters: filters);
    }

    /// The keys of the sheet's first [count] chips, in the order they are
    /// built.
    List<Key?> firstChipKeys(WidgetTester tester, int count) => [
      for (final chip in tester.widgetList<FilterChip>(
        find.byType(FilterChip),
      ))
        chip.key,
    ].take(count).toList();

    bool selected(WidgetTester tester, Key key) =>
        tester.widget<FilterChip>(find.byKey(key)).selected;

    testWidgets('no sources: no Sources section', (tester) async {
      await openFilterSheet(tester, options: everyOption);

      expect(find.text('Sources'), findsNothing);
      expect(find.text(helper), findsNothing);
      expect(find.byKey(GameFilterKeys.sourceThisServer), findsNothing);
      expect(find.byKey(GameFilterKeys.sourceDataGateways), findsNothing);
    });

    testWidgets('Sources comes first, with This server and DataGateways', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await openWithSources(tester);

      final heading = tester.getRect(find.text('Sources'));
      final note = tester.getRect(find.text(helper));
      final server = tester.getRect(
        find.byKey(GameFilterKeys.sourceThisServer),
      );
      final contentType = tester.getRect(find.text('Content type'));
      expect(heading.top, lessThan(note.top));
      expect(note.bottom, lessThanOrEqualTo(server.top));
      expect(server.bottom, lessThan(contentType.top));
      expect(firstChipKeys(tester, 2), [
        GameFilterKeys.sourceThisServer,
        GameFilterKeys.sourceDataGateways,
      ]);
      expect(find.text('This server'), findsOneWidget);
      expect(find.text('DataGateways'), findsOneWidget);
      expect(
        tester.getSemantics(find.text('Sources')),
        matchesSemantics(label: 'Sources', isHeader: true),
      );
      // Nothing chosen: the search asks every source.
      expect(selected(tester, GameFilterKeys.sourceThisServer), isFalse);
      expect(selected(tester, GameFilterKeys.sourceDataGateways), isFalse);
      handle.dispose();
    });

    // Shown once under the heading, the note is read with each chip, so a
    // keyboard or switch user moving onto one hears it (STYLE_GUIDE: the
    // note shows once per group, and each control carries it as its hint).
    for (final dataGateways in [const <({String id, String name})>[], named]) {
      testWidgets('each source chip carries the note as its hint, '
          '${dataGateways.isEmpty ? 'unnamed' : 'named'}', (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await openWithSources(
            tester,
            initial: GameSearchSources.serverOnly,
            dataGateways: dataGateways,
          );

          for (final (key, label, chosen) in [
            (GameFilterKeys.sourceThisServer, 'This server', true),
            if (dataGateways.isEmpty)
              (GameFilterKeys.sourceDataGateways, 'DataGateways', false)
            else ...[
              (GameFilterKeys.sourceDataGateway('a'), 'A', false),
              (GameFilterKeys.sourceDataGateway('b'), 'B', false),
            ],
          ]) {
            expect(
              tester.getSemantics(find.byKey(key)),
              isSemantics(
                label: label,
                hint: helper,
                isButton: true,
                isSelected: chosen,
                hasTapAction: true,
                isFocusable: true,
              ),
              reason: '$key',
            );
          }
        } finally {
          handle.dispose();
        }
      });
    }

    testWidgets('named DataGateways replace the DataGateways chip', (
      tester,
    ) async {
      await openWithSources(tester, dataGateways: named);

      expect(find.byKey(GameFilterKeys.sourceDataGateways), findsNothing);
      expect(find.text('DataGateways'), findsNothing);
      expect(firstChipKeys(tester, 3), [
        GameFilterKeys.sourceThisServer,
        GameFilterKeys.sourceDataGateway('a'),
        GameFilterKeys.sourceDataGateway('b'),
      ]);
      expect(
        find.descendant(
          of: find.byKey(GameFilterKeys.sourceDataGateway('a')),
          matching: find.text('A'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(GameFilterKeys.sourceDataGateway('b')),
          matching: find.text('B'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('choosing chips sends the sources', (tester) async {
      final (:sources, :filters) = await openWithSources(
        tester,
        dataGateways: named,
      );
      const server = GameFilterKeys.sourceThisServer;
      final a = GameFilterKeys.sourceDataGateway('a');

      await tapInSheet(tester, find.byKey(server));
      await tapInSheet(tester, find.byKey(a));

      expect(
        sources.last,
        const GameSearchSources(thisServer: true, gatewayIds: {'a'}),
      );
      expect(selected(tester, server), isTrue);
      expect(selected(tester, a), isTrue);
      expect(selected(tester, GameFilterKeys.sourceDataGateway('b')), isFalse);

      await tapInSheet(tester, find.byKey(server));

      expect(sources.last, const GameSearchSources(gatewayIds: {'a'}));
      expect(selected(tester, server), isFalse);
      // The filter is the caller's other half, and nothing changed it.
      expect(filters, isEmpty);
    });

    testWidgets('the DataGateways chip chooses them all', (tester) async {
      final (:sources, filters: _) = await openWithSources(tester);

      await tapInSheet(
        tester,
        find.byKey(GameFilterKeys.sourceDataGateways),
      );
      expect(sources.last, const GameSearchSources(dataGateways: true));

      await tapInSheet(
        tester,
        find.byKey(GameFilterKeys.sourceDataGateways),
      );
      // None chosen again, which asks every source.
      expect(sources.last, const GameSearchSources());
    });

    testWidgets('every DataGateway chosen, shown by name, is every name '
        'chosen; one left out keeps the others', (tester) async {
      final (:sources, filters: _) = await openWithSources(
        tester,
        initial: const GameSearchSources(dataGateways: true),
        dataGateways: named,
      );

      expect(selected(tester, GameFilterKeys.sourceDataGateway('a')), isTrue);
      expect(selected(tester, GameFilterKeys.sourceDataGateway('b')), isTrue);

      await tapInSheet(
        tester,
        find.byKey(GameFilterKeys.sourceDataGateway('a')),
      );

      expect(sources.last, const GameSearchSources(gatewayIds: {'b'}));
    });

    testWidgets('with none named, DataGateways chosen by id show as the '
        'DataGateways chip chosen, and tapping it chooses none', (
      tester,
    ) async {
      final (:sources, filters: _) = await openWithSources(
        tester,
        initial: const GameSearchSources(gatewayIds: {'gone'}),
      );

      expect(selected(tester, GameFilterKeys.sourceDataGateways), isTrue);

      await tapInSheet(
        tester,
        find.byKey(GameFilterKeys.sourceDataGateways),
      );
      expect(sources.last, const GameSearchSources());
    });

    // Sent apart, each would start a search of its own.
    testWidgets('Clear all clears the sources too, sent with the filter as '
        'one', (tester) async {
      final clearedAll = <CollectionFilter>[];
      final (:sources, :filters) = await openWithSources(
        tester,
        initial: const GameSearchSources(thisServer: true, gatewayIds: {'a'}),
        dataGateways: named,
        filter: const CollectionFilter(
          game: GameSearchFilter(platformTypes: {PlatformType.pc}),
        ),
        clearedAll: clearedAll,
      );

      await tapInSheet(tester, find.byKey(GameFilterKeys.clearAll));

      expect(clearedAll.single, const CollectionFilter());
      expect(sources, isEmpty);
      expect(filters, isEmpty);
      expect(selected(tester, GameFilterKeys.sourceThisServer), isFalse);
      expect(selected(tester, GameFilterKeys.sourceDataGateway('a')), isFalse);
      expect(
        tester
            .widget<TextButton>(find.byKey(GameFilterKeys.clearAll))
            .onPressed,
        isNull,
      );
    });

    testWidgets('Clear all is enabled by sources alone, and sends no '
        'unchanged filter', (tester) async {
      final (:sources, :filters) = await openWithSources(
        tester,
        initial: GameSearchSources.serverOnly,
      );

      await tapInSheet(tester, find.byKey(GameFilterKeys.clearAll));

      expect(sources.single, const GameSearchSources());
      expect(filters, isEmpty);
    });

    // A field that commits as focus leaves it, and the Clear all whose tap
    // took the focus, act in one turn, before the sheet builds again: Clear
    // all reads the filter as it is then, not as it was built.
    testWidgets('Clear all clears a range committed in the same turn', (
      tester,
    ) async {
      final clearedAll = <CollectionFilter>[];
      final (:sources, :filters) = await openWithSources(
        tester,
        initial: GameSearchSources.serverOnly,
        clearedAll: clearedAll,
      );
      // Built with only the sources chosen: what a tap reaches before the
      // sheet builds again.
      final clearAll = tester
          .widget<TextButton>(find.byKey(GameFilterKeys.clearAll))
          .onPressed!;
      final from = find.byKey(
        GameFilterKeys.rangeField(CollectionFacet.playerCount, from: true),
      );
      await tester.ensureVisible(from);
      await tester.pumpAndSettle();
      await tester.enterText(from, '4');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      expect(
        filters.single.game.playerCount,
        const GameSearchRange(min: 4),
        reason: 'the field committed',
      );

      clearAll();
      await tester.pumpAndSettle();

      expect(clearedAll.single, const CollectionFilter());
      expect(filters, hasLength(1), reason: 'only the commit went alone');
      expect(sources, isEmpty);
    });

    for (final MapEntry(key: name, value: theme) in kAuditThemes.entries) {
      testWidgets('the section passes the accessibility audit at 320dp × 2.0, '
          '$name', (tester) async {
        useNarrowWindowAndLargeText(tester);
        final handle = tester.ensureSemantics();
        final sources = <GameSearchSources>[];
        await openFilterSheet(
          tester,
          theme: theme(),
          sources: GameFilterSources(
            initial: const GameSearchSources(
              thisServer: true,
              gatewayIds: {'a'},
            ),
            dataGateways: const [
              (id: 'a', name: 'A DataGateway with a very long name indeed'),
              (id: 'b', name: 'B'),
            ],
            onChanged: sources.add,
            onClearAll: (_) {},
          ),
        );

        expect(tester.takeException(), isNull);
        for (final key in [
          GameFilterKeys.sourceThisServer,
          GameFilterKeys.sourceDataGateway('a'),
          GameFilterKeys.sourceDataGateway('b'),
        ]) {
          final size = tester.getSize(find.byKey(key));
          expect(size.height, greaterThanOrEqualTo(48), reason: '$key');
          expect(size.width, lessThanOrEqualTo(320), reason: '$key');
        }
        // The guidelines measure only what is on screen, at its clipped
        // size, so the section is brought into view whole first.
        await tester.ensureVisible(find.text('Sources'));
        await tester.pumpAndSettle();
        final sheet = tester.getRect(find.byKey(GameFilterKeys.sheet));
        final window = tester.view.physicalSize / tester.view.devicePixelRatio;
        for (final part in [
          find.text('Sources'),
          find.text(helper),
          find.byKey(GameFilterKeys.sourceDataGateway('b')),
        ]) {
          final rect = tester.getRect(part);
          expect(rect.top, greaterThanOrEqualTo(sheet.top), reason: '$part');
          expect(
            rect.bottom,
            lessThanOrEqualTo(window.height),
            reason: '$part',
          );
        }
        await expectMeetsAccessibilityGuidelines(tester);
        handle.dispose();
      });
    }
  });

  group('reduced motion (#772)', () {
    // The chip's select animation runs on a ticker. A tap would start an ink
    // splash ticker too and mask the result, so the chip is selected through
    // its own `onSelected`, the callback a tap reaches, with no pointer.
    // Another type is already chosen, so Clear all is already enabled: it
    // animates as it enables, which is Material's own and not the chip's.
    testWidgets(
      'a content-type chip selects with no select or drawer animation',
      (tester) async {
        final [chosen, type, ...] = const GameFilterOptions().contentTypes;
        final sent = await openFilterSheet(
          tester,
          initial: CollectionFilter(
            game: GameSearchFilter(contentTypes: {chosen}),
          ),
          reduceMotion: true,
        );
        final chip = find.byKey(GameFilterKeys.contentType(type));
        expect(tester.widget<FilterChip>(chip).selected, isFalse);

        tester.widget<FilterChip>(chip).onSelected!(true);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        expect(tester.widget<FilterChip>(chip).selected, isTrue);
        expect(sent.last.game.contentTypes, {chosen, type});
        // 80 ms is past the 75 ms `Material` morph Flutter hard-codes, so
        // what is left running is the chip's own select and drawer animation.
        expect(SchedulerBinding.instance.transientCallbackCount, 0);
      },
    );
  });
}

/// A page that opens the sheet and draws the filter it last sent, calling
/// `setState` straight from the sheet's `onChanged`, as a caller holding the
/// filter in its own state does.
class _RebuildingOpener extends StatefulWidget {
  const _RebuildingOpener();

  @override
  State<_RebuildingOpener> createState() => _RebuildingOpenerState();
}

class _RebuildingOpenerState extends State<_RebuildingOpener> {
  CollectionFilter _filter = const CollectionFilter();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Column(
      children: [
        TextButton(
          key: openSheetKey,
          onPressed: () => showGameFilterSheet(
            context,
            initial: _filter,
            onChanged: (filter) => setState(() => _filter = filter),
          ),
          child: const Text('Open'),
        ),
        Text('from ${_filter.game.playerCount.min}'),
      ],
    ),
  );
}
