import 'dart:async';
import 'dart:ui' show SemanticsAction, SemanticsFlag, Tristate;

import 'package:bge_test_support/widgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_catalog/game_catalog.dart';
import 'package:game_catalog/src/expansions/expansion_checklist.dart';
import 'package:game_catalog/src/expansions/expansion_checklist_cubit.dart';
import 'package:game_catalog/src/import/import_batch_list_poller.dart';
import 'package:game_catalog/src/picks/import_picks_cubit.dart';
import 'package:game_catalog/src/picks/import_picks_popup.dart';
import 'package:game_catalog/src/picks/import_picks_state.dart';
import 'package:game_catalog/src/widgets/catalog_fold_section.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/catalog_app.dart';
import '../support/fake_games_remote.dart';

const _gateway = 'dg_bgg';

/// A result the server doesn't hold, as the search screen picks it.
GameSearchSourceHit _game(String externalId, String title) =>
    GameSearchSourceHit(
      source: const GameSearchSource(id: _gateway, name: 'BoardGameGeek'),
      hit: hit(externalId, title: title),
    );

final GameSearchSourceHit _catan = _game('13', 'Catan');
final GameSearchSourceHit _azul = _game('230802', 'Azul');
final GameSearchSourceHit _wingspan = _game('266192', 'Wingspan');

/// The batch the server queues for the game [externalId], `b_<externalId>`,
/// with its requested job at [status] and any [others].
ImportBatch _batch(
  String externalId,
  ImportJobStatus status, {
  String? gameId,
  ImportErrorCode? errorCode,
  List<ImportJob> others = const [],
}) => ImportBatch(
  batchId: 'b_$externalId',
  correlationId: 'c_$externalId',
  status: ImportBatchStatus.running,
  jobs: [
    ImportJob(
      jobId: 'j_$externalId',
      status: status,
      origin: ImportJobOrigin.requested,
      externalId: externalId,
      gameId: gameId,
      errorCode: errorCode,
    ),
    ...others,
  ],
);

/// An expansion chosen with the game [of], as a job of its batch.
ImportJob _chosen(String of, String externalId, ImportJobStatus status) =>
    ImportJob(
      jobId: 'j_$externalId',
      status: status,
      origin: ImportJobOrigin.chosenExpansion,
      parentJobId: 'j_$of',
      externalId: externalId,
      gameId: status == ImportJobStatus.completed ? 'g_$externalId' : null,
    );

void main() {
  late FakeGamesRemote remote;
  late ImportPicksCubit picks;

  /// What each `onFinished` was given, in order.
  late List<Map<ImportPickKey, String>> finished;

  /// What the list route answers: every batch being followed, as it stands.
  late List<ImportBatch> page;

  /// The list pollers the pop-ups made, one for each press of Import.
  late List<ImportBatchListPoller> pollers;

  setUp(() {
    remote = FakeGamesRemote();
    finished = [];
    page = [];
    pollers = [];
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

  /// Picks [games], in order, as taps on the search's rows would.
  void pick(List<GameSearchSourceHit> games) => games.forEach(picks.toggle);

  /// Every game has [count] expansions at its DataGateway, with the ids
  /// `<game>-1` on.
  void expansions({int count = 2}) =>
      remote.onFetchExpansions = (target) async {
        final DataGatewayExpansionsTarget(:gatewayId, :externalId) =
            target as DataGatewayExpansionsTarget;
        return GameSearchResults(
          byDataGateway: {
            gatewayId: [
              for (var n = 1; n <= count; n++)
                GameSearchHit(
                  externalId: '$externalId-$n',
                  title: 'Expansion $n of $externalId',
                  contentType: ContentType.expansion,
                ),
            ],
          },
        );
      };

  /// The server queues each import as the batch `b_<externalId>`, and the
  /// list route answers [page].
  void queues() => remote
    ..onStartImport = ((_, externalId, correlationId) async =>
        GameImportReceipt(
          batchId: 'b_$externalId',
          baseJobId: 'j_$externalId',
          correlationId: correlationId,
        ))
    ..onFetchImports = ((_) async => page);

  /// A page whose button opens the pop-up over [picks], with a list poller
  /// on the test's own clock, which moves only as the test pumps time.
  Widget opener(
    WidgetTester tester, {
    bool mayChooseExpansions = true,
    void Function(BuildContext popup, String gameId)? onOpen,
  }) => Scaffold(
    body: Center(
      child: Builder(
        builder: (context) => TextButton(
          onPressed: () => unawaited(
            showImportPicksPopup(
              context,
              picks: picks,
              remote: remote,
              mayChooseExpansions: mayChooseExpansions,
              sourceNames: const {_gateway: 'BoardGameGeek'},
              onOpen: onOpen,
              onFinished: finished.add,
              newPoller: () {
                final poller = ImportBatchListPoller(
                  remote: remote,
                  elapsed: () => Duration(
                    microseconds: tester.binding.clock
                        .now()
                        .microsecondsSinceEpoch,
                  ),
                );
                pollers.add(poller);
                return poller;
              },
            ),
          ),
          child: const Text('open'),
        ),
      ),
    ),
  );

  /// Presses the page's button, and waits for the pop-up and its checklists.
  Future<void> reopen(WidgetTester tester) async {
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(ImportPicksPopup), findsOneWidget);
  }

  /// Opens the pop-up on a phone, where it is a sheet.
  Future<void> open(
    WidgetTester tester, {
    Size view = const Size(400, 800),
    bool mayChooseExpansions = true,
    void Function(BuildContext popup, String gameId)? onOpen,
    ValueListenable<bool>? offline,
  }) async {
    useViewSize(tester, view);
    await tester.pumpWidget(
      catalogApp(
        opener(
          tester,
          mayChooseExpansions: mayChooseExpansions,
          onOpen: onOpen,
        ),
        offline: offline,
      ),
    );
    await reopen(tester);
  }

  /// Closes the pop-up with Back, and waits for it to have gone.
  Future<void> close(WidgetTester tester) async {
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.byType(ImportPicksPopup), findsNothing);
  }

  Finder section(GameSearchSourceHit game) =>
      find.byKey(ImportPicksPopup.sectionKey(game.pickKey));

  /// The fold heading of [game]'s section.
  Finder heading(GameSearchSourceHit game) => find.descendant(
    of: section(game),
    matching: find.byKey(CatalogFoldSection.headingKey),
  );

  Finder row(String externalId) =>
      find.byKey(ExpansionChecklist.rowKey(_gateway, externalId));

  final importButton = find.byKey(ImportPicksPopup.importKey);
  final summary = find.byKey(ImportPicksPopup.summaryKey);

  /// The pop-up's own scroll view, which the footer is pinned under.
  final body = find
      .descendant(
        of: find.byType(ImportPicksPopup),
        matching: find.byType(Scrollable),
      )
      .first;

  String? importLabel(WidgetTester tester) => tester
      .widget<Text>(
        find.descendant(of: importButton, matching: find.byType(Text)),
      )
      .data;

  String? summaryLabel(WidgetTester tester) => tester
      .widget<Text>(find.descendant(of: summary, matching: find.byType(Text)))
      .data;

  /// The tone of the summary's banner.
  BgeBannerTone summaryTone(WidgetTester tester) => tester
      .widget<BgeInlineBanner>(
        find.descendant(of: summary, matching: find.byType(BgeInlineBanner)),
      )
      .tone;

  bool ticked(WidgetTester tester, String externalId) =>
      tester.widget<CheckboxListTile>(row(externalId)).value ?? false;

  Future<void> tick(WidgetTester tester, String externalId) async {
    final target = row(externalId);
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  /// Folds or unfolds [game]'s section by its heading.
  Future<void> pressHeading(
    WidgetTester tester,
    GameSearchSourceHit game,
  ) async {
    await tester.ensureVisible(heading(game));
    await tester.pumpAndSettle();
    await tester.tap(heading(game));
    await tester.pumpAndSettle();
  }

  /// Presses Import, and lets every start reach the fake and answer. The
  /// progress's spinners never settle.
  Future<void> pressImport(WidgetTester tester) async {
    await tester.tap(importButton);
    await tester.pump();
    await tester.pump(Duration.zero);
  }

  /// Lets one poll's wait pass, draws what it found, and lets each section
  /// reach the height of what it now holds.
  Future<void> poll(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  /// The requests to the list route, `GET /games/import`.
  int listReads() =>
      remote.calls.where((call) => call.startsWith('fetchImports(')).length;

  /// The requests for one batch, `GET /games/import/:batchId`.
  int batchReads() =>
      remote.calls.where((call) => call.startsWith('fetchImport(')).length;

  List<String> starts() => [
    for (final call in remote.calls)
      if (call.startsWith('startImport(')) call,
  ];

  group('choosing', () {
    testWidgets('lists every pick with its checklist open', (tester) async {
      final handle = tester.ensureSemantics();
      expansions();
      pick([_catan, _azul, _wingspan]);
      await open(tester);

      expect(find.text('3 picked games'), findsOneWidget);
      // In the order they were picked.
      final tops = [
        for (final game in [_catan, _azul, _wingspan])
          tester.getTopLeft(section(game)).dy,
      ];
      expect(tops, [...tops]..sort());
      for (final game in [_catan, _azul, _wingspan]) {
        expect(
          find.descendant(
            of: section(game),
            matching: find.byType(ExpansionChecklist),
          ),
          findsOneWidget,
        );
        final node = tester.getSemantics(heading(game)).getSemanticsData();
        expect(node.label, '${game.hit.title}, 2 expansions');
        expect(node.flagsCollection.isButton, isTrue);
        expect(node.flagsCollection.isExpanded, Tristate.isTrue);
      }
      expect(
        find.descendant(of: section(_catan), matching: row('13-1')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: section(_azul), matching: row('230802-2')),
        findsOneWidget,
      );
      // Each checklist's Select all says whose expansions it ticks, and
      // none repeats the pop-up's own heading.
      expect(
        find.bySemanticsLabel('Select all expansions of Catan'),
        findsOneWidget,
      );
      expect(find.text('Expansions'), findsNothing);
      expect(importLabel(tester), 'Import 3 games');
      expect(summary, findsNothing);
      handle.dispose();
    });

    testWidgets('names the pop-up for a screen reader as it opens', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      expansions();
      pick([_catan, _azul]);
      await open(tester);

      expect(
        find.semantics.byPredicate(
          (node) =>
              node.label == '2 picked games' &&
              node.getSemanticsData().flagsCollection.namesRoute,
        ),
        findsOneWidget,
      );
      handle.dispose();
    });

    testWidgets('its title is a level 1 heading: the pop-up is a page of its '
        'own (#1101)', (tester) async {
      final handle = tester.ensureSemantics();
      try {
        expansions();
        pick([_catan, _azul]);
        await open(tester);

        headingNode(tester, '2 picked games', level: 1);
      } finally {
        handle.dispose();
      }
    });

    testWidgets("a heading says its game's expansions once they are read", (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final answer = Completer<GameSearchResults>();
      remote.onFetchExpansions = (_) => answer.future;
      pick([_catan]);
      useViewSize(tester, const Size(400, 800));
      await tester.pumpWidget(catalogApp(opener(tester)));
      await tester.tap(find.text('open'));
      // The checklist's spinner never settles.
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      String spoken() =>
          tester.getSemantics(heading(_catan)).getSemanticsData().label;
      expect(spoken(), 'Catan');
      expect(importLabel(tester), 'Import 1 game');

      answer.complete(
        const GameSearchResults(
          byDataGateway: {
            _gateway: [
              GameSearchHit(
                externalId: '926',
                title: 'Catan: Seafarers',
                contentType: ContentType.expansion,
              ),
            ],
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(spoken(), 'Catan, 1 expansion');
      handle.dispose();
    });

    testWidgets('folding a section keeps its ticks when unfolded', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      expansions();
      pick([_catan, _azul]);
      await open(tester);
      await tick(tester, '13-1');
      expect(importLabel(tester), 'Import 2 games and 1 expansion');

      await pressHeading(tester, _catan);

      expect(row('13-1'), findsNothing);
      expect(picks.state.folded, {_catan.pickKey});
      expect(
        tester
            .getSemantics(heading(_catan))
            .getSemanticsData()
            .flagsCollection
            .isExpanded,
        Tristate.isFalse,
      );
      // Folded away, its tick is still counted.
      expect(importLabel(tester), 'Import 2 games and 1 expansion');
      // The other game's section stays as it was.
      expect(row('230802-1'), findsOneWidget);

      await pressHeading(tester, _catan);

      expect(ticked(tester, '13-1'), isTrue);
      expect(ticked(tester, '13-2'), isFalse);
      expect(picks.state.folded, isEmpty);
      handle.dispose();
    });

    testWidgets('the fold is kept when the pop-up opens again', (tester) async {
      expansions();
      pick([_catan, _azul]);
      await open(tester);
      await pressHeading(tester, _catan);
      await close(tester);

      await reopen(tester);

      expect(row('13-1'), findsNothing);
      expect(row('230802-1'), findsOneWidget);
      await pressHeading(tester, _catan);
      expect(row('13-1'), findsOneWidget);
    });

    testWidgets('closing before Import keeps ticks and reads nothing again', (
      tester,
    ) async {
      expansions();
      pick([_catan, _azul, _wingspan]);
      await open(tester);
      await tick(tester, '13-2');
      final before = picks.state;

      await close(tester);

      // Nothing started, so nobody is told, and the picks stand.
      expect(finished, isEmpty);
      expect(picks.state, before);
      expect(starts(), isEmpty);

      await reopen(tester);

      expect(ticked(tester, '13-2'), isTrue);
      expect(importLabel(tester), 'Import 3 games and 1 expansion');
      expect(
        remote.calls.where((call) => call.startsWith('fetchExpansions')).length,
        3,
      );
    });

    testWidgets('Import counts games and expansions', (tester) async {
      expansions(count: 3);
      pick([_catan, _azul, _wingspan]);
      await open(tester);
      expect(importLabel(tester), 'Import 3 games');

      await tick(tester, '230802-1');
      await tick(tester, '230802-3');
      expect(importLabel(tester), 'Import 3 games and 2 expansions');

      await tick(tester, '230802-1');
      expect(importLabel(tester), 'Import 3 games and 1 expansion');
      await tick(tester, '230802-3');
      expect(importLabel(tester), 'Import 3 games');
    });

    testWidgets('one game alone reads in the singular', (tester) async {
      expansions(count: 1);
      pick([_catan]);
      await open(tester);

      expect(find.text('1 picked game'), findsOneWidget);
      expect(importLabel(tester), 'Import 1 game');
      await tick(tester, '13-1');
      expect(importLabel(tester), 'Import 1 game and 1 expansion');
    });

    testWidgets('without the right to ask the DataGateways, it lists the '
        'games alone and reads nothing', (tester) async {
      final handle = tester.ensureSemantics();
      queues();
      pick([_catan, _azul]);
      await open(tester, mayChooseExpansions: false);

      expect(remote.expansionTargets, isEmpty);
      expect(find.byType(ExpansionChecklist), findsNothing);
      for (final game in [_catan, _azul]) {
        expect(
          find.descendant(
            of: section(game),
            matching: find.text(game.hit.title),
          ),
          findsOneWidget,
        );
        // Nothing to fold, so no button that would fold nothing.
        expect(heading(game), findsNothing);
        final node = tester
            .getSemantics(
              find.descendant(
                of: section(game),
                matching: find.text(game.hit.title),
              ),
            )
            .getSemanticsData();
        expect(node.flagsCollection.isButton, isFalse);
        expect(node.hasAction(SemanticsAction.tap), isFalse);
      }
      expect(importLabel(tester), 'Import 2 games');
      // Import is the pop-up's one stop.
      expect(await tabOrder(tester), ['Import 2 games']);

      // Each then imports alone, and its progress folds as any other's.
      await pressImport(tester);
      expect(remote.importedExpansions, [<String>[], <String>[]]);
      expect(remote.expansionTargets, isEmpty);
      expect(heading(_catan), findsOneWidget);
      expect(
        find.descendant(
          of: section(_azul),
          matching: find.byType(GameImportProgress),
        ),
        findsOneWidget,
      );

      await close(tester);
      await tester.pump(const Duration(seconds: 4));
      handle.dispose();
    });

    testWidgets('a game whose checklist the server refuses is a plain title, '
        'and focus on its heading goes to the pop-up', (tester) async {
      final refusal = Completer<GameSearchResults>();
      remote.onFetchExpansions = (target) async =>
          (target as DataGatewayExpansionsTarget).externalId == '13'
          ? refusal.future
          : const GameSearchResults();
      queues();
      pick([_catan, _azul]);
      useViewSize(tester, const Size(400, 800));
      await tester.pumpWidget(catalogApp(opener(tester)));
      await tester.tap(find.text('open'));
      // Its checklist's spinner never settles.
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(heading(_catan), findsOneWidget);
      // Azul's heading first, which focus would fall back to.
      for (final game in [_azul, _catan]) {
        Focus.of(
          tester.element(
            find.descendant(
              of: heading(game),
              matching: find.text(game.hit.title),
            ),
          ),
        ).requestFocus();
        await tester.pump();
      }

      refusal.completeError(const GamesForbiddenException('403'));
      await tester.pumpAndSettle();

      expect(heading(_catan), findsNothing);
      expect(
        find.descendant(of: section(_catan), matching: find.text('Catan')),
        findsOneWidget,
      );
      // The other game's section still folds, and took no focus: the pop-up's
      // own scope has it.
      expect(heading(_azul), findsOneWidget);
      expect(
        FocusManager.instance.primaryFocus,
        same(FocusScope.of(tester.element(find.byType(ImportPicksPopup)))),
      );

      // It still imports, alone.
      await pressImport(tester);
      expect(remote.importedExpansions, [<String>[], <String>[]]);
      await close(tester);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('offline: Import is disabled with its note, same tree', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final offline = ValueNotifier(true);
      addTearDown(offline.dispose);
      expansions();
      pick([_catan, _azul]);
      await open(tester, offline: offline);

      /// The elements that have to outlive the connection coming and going.
      List<Element> kept() => [
        tester.element(find.byType(ImportPicksPopup)),
        tester.element(importButton),
        tester.element(section(_catan)),
        tester.element(heading(_catan)),
        tester.element(row('13-1')),
        tester.element(section(_azul)),
        tester.element(body),
      ];

      /// The keyed widgets under the pop-up, in tree order.
      List<Key> keys() => [
        for (final element
            in find
                .descendant(
                  of: find.byType(ImportPicksPopup),
                  matching: find.byWidgetPredicate((w) => w.key != null),
                )
                .evaluate())
          element.widget.key!,
      ];

      expect(tester.widget<FilledButton>(importButton).onPressed, isNull);
      expect(find.text(onlineOnlyCopy), findsOneWidget);
      expect(
        tester.getSemantics(importButton),
        isSemantics(
          label: 'Import 2 games',
          hint: onlineOnlyCopy,
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
        ),
      );
      // Choosing is no write: ticking and folding work offline.
      await tick(tester, '13-1');
      expect(importLabel(tester), 'Import 2 games and 1 expansion');
      await pressHeading(tester, _azul);
      expect(row('230802-1'), findsNothing);
      await pressHeading(tester, _azul);
      final offlineElements = kept();
      final offlineKeys = keys();

      // A press does nothing.
      await tester.tap(importButton, warnIfMissed: false);
      await tester.pump();
      expect(starts(), isEmpty);

      offline.value = false;
      await tester.pumpAndSettle();

      expect(tester.widget<FilledButton>(importButton).onPressed, isNotNull);
      expect(find.text(onlineOnlyCopy), findsNothing);
      expect(kept(), offlineElements);
      expect(keys(), offlineKeys);
      expect(ticked(tester, '13-1'), isTrue);

      offline.value = true;
      await tester.pumpAndSettle();
      expect(kept(), offlineElements);
      expect(keys(), offlineKeys);
      handle.dispose();
    });
  });

  group('importing', () {
    testWidgets('starts one import for each pick, with its own correlation '
        'id and its own expansions', (tester) async {
      expansions();
      queues();
      pick([_catan, _azul, _wingspan]);
      await open(tester);
      // Ticked out of order: each request lists them in its rows' order.
      await tick(tester, '13-2');
      await tick(tester, '13-1');
      await tick(tester, '266192-1');

      await pressImport(tester);

      expect(starts(), [
        startsWith('startImport($_gateway/13 '),
        startsWith('startImport($_gateway/230802 '),
        startsWith('startImport($_gateway/266192 '),
      ]);
      final correlationIds = {
        for (final start in starts())
          start.substring(start.indexOf(' ') + 1, start.length - 1),
      };
      expect(correlationIds, hasLength(3));
      expect(correlationIds, everyElement(isNotEmpty));
      expect(remote.importedExpansions, [
        ['13-1', '13-2'],
        <String>[],
        ['266192-1'],
      ]);

      // Each section is now its game's progress, and the footer is empty.
      for (final game in [_catan, _azul, _wingspan]) {
        expect(
          find.descendant(
            of: section(game),
            matching: find.byType(GameImportProgress),
          ),
          findsOneWidget,
        );
      }
      expect(find.byType(ExpansionChecklist), findsNothing);
      expect(importButton, findsNothing);
      expect(summaryLabel(tester), 'Importing: 0 of 3 games done');
      expect(pollers, hasLength(1), reason: 'one poller for every game');

      await close(tester);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets("a game's chosen expansions are named in its progress", (
      tester,
    ) async {
      expansions();
      queues();
      pick([_catan]);
      await open(tester);
      await tick(tester, '13-1');
      await pressImport(tester);
      page = [
        _batch(
          '13',
          ImportJobStatus.running,
          others: [_chosen('13', '13-1', ImportJobStatus.pending)],
        ),
      ];

      await poll(tester);

      expect(find.text('Expansion 1 of 13'), findsOneWidget);

      await close(tester);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('Import unfolds a folded section onto its progress', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      expansions();
      queues();
      pick([_catan, _azul]);
      await open(tester);
      await pressHeading(tester, _catan);

      await pressImport(tester);

      expect(
        find.descendant(
          of: section(_catan),
          matching: find.byType(GameImportProgress),
        ),
        findsOneWidget,
      );
      final node = tester.getSemantics(heading(_catan)).getSemanticsData();
      expect(node.label, 'Catan');
      expect(node.flagsCollection.isExpanded, Tristate.isTrue);

      // A game's progress folds away under its heading too.
      await tester.tap(heading(_catan));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.descendant(
          of: section(_catan),
          matching: find.byType(GameImportProgress),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: section(_azul),
          matching: find.byType(GameImportProgress),
        ),
        findsOneWidget,
      );

      await close(tester);
      await tester.pump(const Duration(seconds: 4));
      handle.dispose();
    });

    testWidgets('Import sends none of the expansion reads still waiting', (
      tester,
    ) async {
      final answers = <Completer<GameSearchResults>>[];
      remote.onFetchExpansions = (_) {
        final answer = Completer<GameSearchResults>();
        answers.add(answer);
        return answer.future;
      };
      queues();
      pick([for (var n = 0; n < 10; n++) _game('$n', 'Game $n')]);
      useViewSize(tester, const Size(400, 800));
      await tester.pumpWidget(catalogApp(opener(tester)));
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(answers, hasLength(ImportPicksCubit.maxReads));

      await pressImport(tester);
      for (final answer in answers.toList()) {
        answer.complete(const GameSearchResults());
      }
      await tester.pump();
      await tester.pump(Duration.zero);

      expect(answers, hasLength(ImportPicksCubit.maxReads));
      expect(starts(), hasLength(10));
      expect(tester.takeException(), isNull);
      await close(tester);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('folding a section while Check again runs keeps it, and the '
        'Open it offered', (tester) async {
      expansions(count: 1);
      queues();
      pick([_catan]);
      await open(tester, onOpen: (_, _) {});
      await tick(tester, '13-1');
      await pressImport(tester);
      page = [
        _batch(
          '13',
          ImportJobStatus.completed,
          gameId: 'g_catan',
          others: [_chosen('13', '13-1', ImportJobStatus.running)],
        ),
      ];
      for (var i = 0; i < 31; i++) {
        await poll(tester);
      }
      final checkAgain = find.byKey(GameImportProgress.checkAgainKey);
      final openGame = find.byKey(GameImportProgress.openKey);
      expect(openGame, findsOneWidget, reason: 'precondition');
      await tester.ensureVisible(checkAgain);
      await tester.pump();
      await tester.tap(checkAgain);
      await poll(tester);
      expect(checkAgain, findsOneWidget);
      expect(openGame, findsOneWidget);

      Future<void> fold() async {
        await tester.ensureVisible(heading(_catan));
        await tester.pump();
        await tester.tap(heading(_catan));
        await poll(tester);
      }

      await fold();
      expect(checkAgain, findsNothing);
      await fold();
      expect(checkAgain, findsOneWidget);
      expect(openGame, findsOneWidget);
      expect(
        tester
            .widget<BgeInertButton>(
              find.ancestor(
                of: checkAgain,
                matching: find.byType(BgeInertButton),
              ),
            )
            .inert,
        isTrue,
      );

      // Landed while folded: what it was is over.
      await fold();
      page = [
        _batch(
          '13',
          ImportJobStatus.completed,
          gameId: 'g_catan',
          others: [_chosen('13', '13-1', ImportJobStatus.completed)],
        ),
      ];
      await poll(tester);
      await fold();
      expect(checkAgain, findsNothing);
      expect(openGame, findsOneWidget);
      await close(tester);
    });

    testWidgets('folding a section while Try again runs keeps it', (
      tester,
    ) async {
      queues();
      final again = Completer<GameImportReceipt>();
      var tries = 0;
      remote.onStartImport = (_, _, _) async => tries++ == 0
          ? throw const GamesRemotePermanentException('500')
          : again.future;
      pick([_catan]);
      await open(tester, mayChooseExpansions: false);
      await pressImport(tester);
      await tester.pumpAndSettle();
      final tryAgain = find.byKey(GameImportProgress.tryAgainKey);
      await tester.tap(tryAgain);
      await poll(tester);
      expect(tryAgain, findsOneWidget, reason: 'precondition');

      for (var i = 0; i < 2; i++) {
        await tester.tap(heading(_catan));
        await poll(tester);
      }
      expect(tryAgain, findsOneWidget);

      // Failed again while folded: live again.
      await tester.tap(heading(_catan));
      await poll(tester);
      again.completeError(const GamesRemotePermanentException('500'));
      await poll(tester);
      await tester.tap(heading(_catan));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<BgeInertButton>(
              find.ancestor(
                of: tryAgain,
                matching: find.byType(BgeInertButton),
              ),
            )
            .inert,
        isFalse,
      );
      await close(tester);
    });

    testWidgets('ten picks poll the list route once per interval', (
      tester,
    ) async {
      queues();
      final games = [
        for (var n = 0; n < ImportPicksCubit.maxPicks; n++)
          _game('x_$n', 'Game $n'),
      ];
      pick(games);
      page = [
        for (final game in games)
          _batch(game.hit.externalId, ImportJobStatus.running),
      ];
      await open(tester, mayChooseExpansions: false);

      await pressImport(tester);
      expect(starts(), hasLength(10));

      for (var i = 0; i < 3; i++) {
        await poll(tester);
      }

      // Twelve seconds: one request each four, for all ten.
      expect(listReads(), inInclusiveRange(1, 4));
      expect(listReads(), 3);
      expect(batchReads(), 0);
      expect(remote.calls, contains('fetchImports(20)'));
      expect(summaryLabel(tester), 'Importing: 0 of 10 games done');

      await close(tester);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('progress per game is quiet and the summary speaks', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      expansions();
      queues();
      pick([_catan, _azul]);
      await open(tester);

      await pressImport(tester);

      // One live region: the summary. No game's own status is one.
      final statuses = find.byKey(GameImportProgress.statusKey);
      expect(statuses, findsNWidgets(2));
      for (final status in statuses.evaluate()) {
        expect(
          tester
              .getSemantics(find.byElementPredicate((e) => e == status))
              .getSemanticsData()
              .flagsCollection
              .isLiveRegion,
          isFalse,
        );
      }
      expect(find.semantics.byFlag(SemanticsFlag.isLiveRegion), findsOneWidget);
      expect(
        tester.getSemantics(summary),
        isSemantics(
          label: 'Importing: 0 of 2 games done',
          isLiveRegion: true,
          isFocusable: true,
          isFocused: true,
        ),
      );
      final summaryNode = Focus.of(tester.element(summary));
      expect(summaryNode.hasPrimaryFocus, isTrue);
      expect(summaryNode.skipTraversal, isTrue, reason: 'no Tab stop');
      final id = tester.getSemantics(summary).id;

      // Each change is said once, by the same node, which keeps the focus.
      page = [
        _batch('13', ImportJobStatus.completed, gameId: 'g_catan'),
        _batch('230802', ImportJobStatus.running),
      ];
      await poll(tester);
      expect(summaryLabel(tester), 'Importing: 1 of 2 games done');
      expect(tester.getSemantics(summary).id, id);
      expect(summaryNode.hasPrimaryFocus, isTrue);
      expect(find.semantics.byFlag(SemanticsFlag.isLiveRegion), findsOneWidget);

      page = [
        _batch('13', ImportJobStatus.completed, gameId: 'g_catan'),
        _batch(
          '230802',
          ImportJobStatus.failed,
          errorCode: ImportErrorCode.gatewayError,
        ),
      ];
      await poll(tester);
      await tester.pumpAndSettle();

      expect(
        tester.getSemantics(summary),
        isSemantics(
          label: '1 game imported, 1 not imported.',
          isLiveRegion: true,
          isFocused: true,
        ),
      );
      expect(tester.getSemantics(summary).id, id);
      expect(summaryNode.hasPrimaryFocus, isTrue);
      // Ended, the summary is the outcome's banner: some weren't imported.
      expect(summaryTone(tester), BgeBannerTone.warning);
      // The failed game's own banner says nothing by itself either.
      final failure = tester.widget<BgeInlineBanner>(
        find.descendant(
          of: section(_azul),
          matching: find.byType(BgeInlineBanner),
        ),
      );
      expect(failure.announce, isFalse);
      expect(failure.reveal, isFalse);
      expect(find.semantics.byFlag(SemanticsFlag.isLiveRegion), findsOneWidget);

      await close(tester);
      handle.dispose();
    });

    testWidgets('Tab goes on from the summary into the games', (tester) async {
      final handle = tester.ensureSemantics();
      queues();
      pick([_catan, _azul]);
      page = [
        _batch('13', ImportJobStatus.completed, gameId: 'g_catan'),
        _batch(
          '230802',
          ImportJobStatus.failed,
          errorCode: ImportErrorCode.gatewayError,
        ),
      ];
      await open(tester, mayChooseExpansions: false, onOpen: (_, _) {});
      await pressImport(tester);
      await poll(tester);
      await tester.pumpAndSettle();
      expect(Focus.of(tester.element(summary)).hasPrimaryFocus, isTrue);

      // The walk starts on the summary, which holds focus without being a
      // stop, goes through each game's controls in order, and never comes
      // back to it.
      expect(await tabOrder(tester), [
        '1 game imported, 1 not imported.',
        'Catan',
        'Open Catan',
        'Azul',
        'Try again',
      ]);

      await close(tester);
      handle.dispose();
    });

    testWidgets('a batch missing from every page is still running at its '
        'deadline', (tester) async {
      queues();
      pick([_catan, _azul]);
      // Imports started elsewhere pushed Azul's batch off the page.
      page = [_batch('13', ImportJobStatus.completed, gameId: 'g_catan')];
      await open(tester, mayChooseExpansions: false);
      await pressImport(tester);

      await poll(tester);
      expect(summaryLabel(tester), 'Importing: 1 of 2 games done');
      expect(
        find.descendant(
          of: section(_azul),
          matching: find.text('Waiting for the server to start the import…'),
        ),
        findsOneWidget,
      );

      // Its deadline, 90 seconds for one job, counts the polls with no news.
      for (var i = 0; i < 22; i++) {
        await poll(tester);
      }
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: section(_azul),
          matching: find.textContaining('taking longer than usual'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: section(_azul),
          matching: find.byKey(GameImportProgress.checkAgainKey),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: section(_azul),
          matching: find.byType(BgeInlineBanner),
        ),
        findsNothing,
        reason: 'not a failure',
      );
      expect(summaryLabel(tester), '1 game imported, 1 not imported.');
      expect(batchReads(), 0);

      await close(tester);
      expect(finished, [
        {_catan.pickKey: 'g_catan'},
      ]);
    });

    testWidgets('a game imported while its expansions run on counts as '
        'imported', (tester) async {
      expansions(count: 1);
      queues();
      pick([_catan]);
      await open(tester, onOpen: (_, _) {});
      await tick(tester, '13-1');
      await pressImport(tester);
      // The game itself is on the server; its expansion never ends.
      page = [
        _batch(
          '13',
          ImportJobStatus.completed,
          gameId: 'g_catan',
          others: [_chosen('13', '13-1', ImportJobStatus.running)],
        ),
      ];

      await poll(tester);
      expect(summaryLabel(tester), 'Importing: 0 of 1 game done');
      // Two jobs: two minutes.
      for (var i = 0; i < 30; i++) {
        await poll(tester);
      }
      await tester.pumpAndSettle();

      expect(find.byKey(GameImportProgress.openKey), findsOneWidget);
      // Imported, and not the whole of what was asked for: the summary says
      // both, and doesn't call it a clean end.
      expect(
        summaryLabel(tester),
        "1 game imported. The import of 1 imported game didn't finish.",
      );
      expect(summaryTone(tester), BgeBannerTone.warning);

      await close(tester);
      expect(finished, [
        {_catan.pickKey: 'g_catan'},
      ]);
    });

    testWidgets('with nothing to open a game, an imported one offers no '
        'Open', (tester) async {
      queues();
      pick([_catan]);
      await open(tester);
      await pressImport(tester);
      page = [_batch('13', ImportJobStatus.completed, gameId: 'g_catan')];
      await poll(tester);

      expect(summaryLabel(tester), '1 game imported.');
      expect(find.byKey(GameImportProgress.openKey), findsNothing);
      await close(tester);
    });

    // A game whose own job has completed while its import runs on is held
    // by the server, but its import isn't done: its section offers no Open
    // yet and the summary doesn't count it, both by the one rule on the
    // state. Closing then still reports it held, so its row isn't picked
    // again (#595).
    testWidgets('a game held while its import runs on: neither Open nor the '
        'summary counts it yet, and closing reports it', (tester) async {
      expansions(count: 1);
      queues();
      pick([_catan, _azul]);
      await open(tester, onOpen: (_, _) {});
      await tick(tester, '13-1');
      await pressImport(tester);
      page = [
        _batch(
          '13',
          ImportJobStatus.completed,
          gameId: 'g_catan',
          others: [_chosen('13', '13-1', ImportJobStatus.running)],
        ),
        _batch('230802', ImportJobStatus.completed, gameId: 'g_azul'),
      ];

      await poll(tester);

      final catanState = tester
          .element(
            find.descendant(
              of: section(_catan),
              matching: find.byType(GameImportProgress),
            ),
          )
          .read<GameImportBloc>()
          .state;
      expect(catanState, isA<GameImportInProgress>());
      expect(catanState.heldGameId, 'g_catan');
      expect(
        find.descendant(
          of: section(_catan),
          matching: find.byKey(GameImportProgress.openKey),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: section(_azul),
          matching: find.byKey(GameImportProgress.openKey),
        ),
        findsOneWidget,
      );
      expect(summaryLabel(tester), 'Importing: 1 of 2 games done');

      await close(tester);
      // Catan's next poll's wait, which its closed bloc ends in nothing.
      await tester.pump(const Duration(seconds: 4));
      expect(finished, [
        {_catan.pickKey: 'g_catan', _azul.pickKey: 'g_azul'},
      ]);
    });

    testWidgets('every game on the server but one imported in part: the '
        'summary warns, and says what the quiet section cannot', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      queues();
      pick([_catan, _azul]);
      // Azul itself was imported. An expansion chosen with it wasn't.
      page = [
        _batch('13', ImportJobStatus.completed, gameId: 'g_catan'),
        _batch(
          '230802',
          ImportJobStatus.completed,
          gameId: 'g_azul',
          others: [_chosen('230802', '230802-1', ImportJobStatus.failed)],
        ),
      ];
      await open(tester, mayChooseExpansions: false);
      await pressImport(tester);
      await poll(tester);
      await tester.pumpAndSettle();

      const said =
          "2 games imported. The import of 1 imported game didn't finish.";
      expect(summaryLabel(tester), said);
      expect(summaryTone(tester), BgeBannerTone.warning);
      // Heard, from the pop-up's one live region: Azul's own banner is quiet
      // here, and may be out of view.
      expect(
        tester.getSemantics(summary),
        isSemantics(label: said, isLiveRegion: true, isFocused: true),
      );
      final own = tester.widget<BgeInlineBanner>(
        find.descendant(
          of: section(_azul),
          matching: find.byType(BgeInlineBanner),
        ),
      );
      expect(own.tone, BgeBannerTone.warning);
      expect(own.announce, isFalse);
      expect(find.semantics.byFlag(SemanticsFlag.isLiveRegion), findsOneWidget);

      // Both games are on the server all the same.
      await close(tester);
      expect(finished, [
        {_catan.pickKey: 'g_catan', _azul.pickKey: 'g_azul'},
      ]);
      handle.dispose();
    });

    testWidgets('every game imported whole: the summary is the plain line, '
        'in the success tone', (tester) async {
      final handle = tester.ensureSemantics();
      queues();
      pick([_catan, _azul]);
      // An expansion chosen with Azul was imported too: nothing is missing.
      page = [
        _batch('13', ImportJobStatus.completed, gameId: 'g_catan'),
        _batch(
          '230802',
          ImportJobStatus.completed,
          gameId: 'g_azul',
          others: [_chosen('230802', '230802-1', ImportJobStatus.completed)],
        ),
      ];
      await open(tester, mayChooseExpansions: false);
      await pressImport(tester);
      await poll(tester);
      await tester.pumpAndSettle();

      expect(summaryLabel(tester), '2 games imported.');
      expect(summaryTone(tester), BgeBannerTone.success);
      expect(
        tester.getSemantics(summary),
        isSemantics(label: '2 games imported.', isLiveRegion: true),
      );
      expect(find.byType(BgeInlineBanner), findsOneWidget);

      await close(tester);
      handle.dispose();
    });

    testWidgets('a game left out and games imported in part are both said', (
      tester,
    ) async {
      queues();
      pick([_catan, _azul, _wingspan]);
      page = [
        _batch(
          '13',
          ImportJobStatus.failed,
          errorCode: ImportErrorCode.gatewayError,
        ),
        _batch(
          '230802',
          ImportJobStatus.completed,
          gameId: 'g_azul',
          others: [_chosen('230802', '230802-1', ImportJobStatus.failed)],
        ),
        _batch(
          '266192',
          ImportJobStatus.completed,
          gameId: 'g_wingspan',
          others: [_chosen('266192', '266192-1', ImportJobStatus.cancelled)],
        ),
      ];
      await open(tester, mayChooseExpansions: false);
      await pressImport(tester);
      await poll(tester);
      await tester.pumpAndSettle();

      expect(
        summaryLabel(tester),
        '2 games imported, 1 not imported. The imports of 2 imported games '
        "didn't finish.",
      );
      expect(summaryTone(tester), BgeBannerTone.warning);

      await close(tester);
    });

    testWidgets('Try again puts a failed game back to running, with a new '
        'correlation id, and the summary follows', (tester) async {
      queues();
      pick([_catan, _azul]);
      page = [
        _batch('13', ImportJobStatus.completed, gameId: 'g_catan'),
        _batch(
          '230802',
          ImportJobStatus.failed,
          errorCode: ImportErrorCode.gatewayError,
        ),
      ];
      await open(tester, mayChooseExpansions: false);
      await pressImport(tester);
      await poll(tester);
      await tester.pumpAndSettle();
      expect(summaryLabel(tester), '1 game imported, 1 not imported.');

      page = [
        _batch('13', ImportJobStatus.completed, gameId: 'g_catan'),
        _batch('230802', ImportJobStatus.running),
      ];
      await tester.tap(find.byKey(GameImportProgress.tryAgainKey));
      await tester.pump();
      await tester.pump(Duration.zero);

      expect(summaryLabel(tester), 'Importing: 1 of 2 games done');
      final azulStarts = [
        for (final start in starts())
          if (start.startsWith('startImport($_gateway/230802 ')) start,
      ];
      expect(azulStarts, hasLength(2));
      expect(azulStarts.toSet(), hasLength(2), reason: 'a new correlation id');

      page = [
        _batch('13', ImportJobStatus.completed, gameId: 'g_catan'),
        _batch('230802', ImportJobStatus.completed, gameId: 'g_azul'),
      ];
      await poll(tester);
      await tester.pumpAndSettle();

      expect(summaryLabel(tester), '2 games imported.');
      expect(summaryTone(tester), BgeBannerTone.success);
      await close(tester);
      expect(finished, [
        {_catan.pickKey: 'g_catan', _azul.pickKey: 'g_azul'},
      ]);
    });

    testWidgets("a failure below the view doesn't move the list", (
      tester,
    ) async {
      queues();
      final games = [
        for (var n = 0; n < ImportPicksCubit.maxPicks; n++)
          _game('x_$n', 'Game $n'),
      ];
      pick(games);
      page = [
        for (final game in games)
          _batch(game.hit.externalId, ImportJobStatus.running),
      ];
      await open(
        tester,
        view: const Size(400, 500),
        mayChooseExpansions: false,
      );
      await pressImport(tester);
      await poll(tester);
      final position = tester.state<ScrollableState>(body).position;
      expect(position.maxScrollExtent, greaterThan(0));
      expect(position.pixels, 0);

      // The last game fails, far below the view, while the user reads the
      // first.
      page = [
        for (final game in games.take(9))
          _batch(game.hit.externalId, ImportJobStatus.running),
        _batch('x_9', ImportJobStatus.failed),
      ];
      await poll(tester);
      await tester.pump(const Duration(milliseconds: 500));

      expect(
        find.descendant(
          of: section(games.last),
          matching: find.byType(BgeInlineBanner),
        ),
        findsOneWidget,
      );
      expect(position.pixels, 0);
      // The summary, pinned under the list, is what says it.
      expect(summaryLabel(tester), 'Importing: 1 of 10 games done');
      expect(tester.getRect(summary).bottom, lessThanOrEqualTo(500));
      expect(
        tester.getRect(summary).top,
        greaterThanOrEqualTo(tester.getRect(body).bottom),
      );

      await close(tester);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('pressing Import scrolls the list back to its first game', (
      tester,
    ) async {
      expansions(count: 6);
      queues();
      pick([_catan, _azul, _wingspan]);
      await open(tester, view: const Size(400, 500));
      final position = tester.state<ScrollableState>(body).position
        ..jumpTo(400);
      await tester.pumpAndSettle();

      await pressImport(tester);
      await tester.pump(const Duration(milliseconds: 500));

      expect(position.pixels, 0);
      expect(tester.getRect(section(_catan)).top, greaterThanOrEqualTo(0));

      await close(tester);
      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('leaving', () {
    testWidgets("Open pushes the game's page and removes the pop-up", (
      tester,
    ) async {
      queues();
      pick([_catan, _azul]);
      page = [
        _batch('13', ImportJobStatus.completed, gameId: 'g_catan'),
        _batch('230802', ImportJobStatus.running),
      ];
      final opened = <String>[];
      BuildContext? openedFrom;
      await open(
        tester,
        mayChooseExpansions: false,
        onOpen: (popup, gameId) {
          opened.add(gameId);
          openedFrom = popup;
          // As the app's router does: the page is pushed a frame after the
          // press, so a second press can land before there is a page.
          WidgetsBinding.instance
            ..addPostFrameCallback(
              (_) => Navigator.of(popup, rootNavigator: true).push(
                MaterialPageRoute<void>(
                  builder: (_) => const Scaffold(body: Text('page')),
                ),
              ),
            )
            ..ensureVisualUpdate();
        },
      );
      await pressImport(tester);
      await poll(tester);
      // Nothing opens by itself.
      expect(opened, isEmpty);
      final openCatan = find.descendant(
        of: section(_catan),
        matching: find.byKey(GameImportProgress.openKey),
      );
      expect(openCatan, findsOneWidget);
      expect(find.byKey(GameImportProgress.openKey), findsOneWidget);

      await tester.tap(openCatan);
      // Pressed again while the page is on its way, it opens no second one.
      await tester.tap(openCatan);
      await tester.pump();

      expect(opened, ['g_catan']);
      expect(openedFrom?.mounted, isTrue);
      expect(openedFrom?.widget, isA<ImportPicksPopup>());
      // Still following while the page arrives over it.
      expect(finished, isEmpty);

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();

      expect(find.text('page'), findsOneWidget);
      expect(
        find.byType(ImportPicksPopup, skipOffstage: false),
        findsNothing,
      );
      expect(finished, [
        {_catan.pickKey: 'g_catan'},
      ]);

      // The pop-up gone, nothing is followed, and back lands on the opener.
      final reads = listReads();
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(seconds: 4));
      }
      expect(listReads(), reads);
      Navigator.of(tester.element(find.text('page'))).pop();
      await tester.pumpAndSettle();
      expect(find.text('open'), findsOneWidget);
      expect(find.byType(ImportPicksPopup), findsNothing);
      expect(finished, hasLength(1));
    });

    testWidgets('closing after Import stops polling and reports the '
        'imported', (tester) async {
      queues();
      pick([_catan, _azul]);
      page = [
        _batch('13', ImportJobStatus.completed, gameId: 'g1'),
        _batch('230802', ImportJobStatus.running),
      ];
      await open(tester, mayChooseExpansions: false);
      await pressImport(tester);
      await poll(tester);
      expect(listReads(), 1);
      final following = [
        for (final progress in find.byType(GameImportProgress).evaluate())
          progress.read<GameImportBloc>(),
      ];
      expect(following, hasLength(2));

      // Back, as a user leaving mid-import does. The sheet stays mounted
      // through its exit, while each pump below elapses a poll's wait first.
      expect(await tester.binding.handlePopRoute(), isTrue);
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(seconds: 4));
      }

      expect(find.byType(ImportPicksPopup), findsNothing);
      expect(listReads(), 1);
      expect(batchReads(), 0);
      expect(finished, [
        {_catan.pickKey: 'g1'},
      ]);
      // Every import stopped where it stood. One left open would have asked
      // the closed poller, and taken its refusal for a failed import.
      expect(following.map((import) => import.isClosed), everyElement(isTrue));
      expect(following.last.state, isA<GameImportInProgress>());
      // And the one poller they shared answers nobody now.
      await expectLater(pollers.single.read('b_230802'), throwsStateError);
      expect(listReads(), 1);
    });

    testWidgets('closing with nothing imported yet still says the imports '
        'started', (tester) async {
      queues();
      pick([_catan]);
      page = [_batch('13', ImportJobStatus.running)];
      await open(tester, mayChooseExpansions: false);
      await pressImport(tester);

      await close(tester);
      await tester.pump(const Duration(seconds: 4));

      expect(finished, [<ImportPickKey, String>{}]);
      expect(listReads(), 0);
    });

    for (final (name, answer) in <(String, Object)>[
      (
        'its batches',
        [_batch('13', ImportJobStatus.completed, gameId: 'g1')],
      ),
      ('no answer', unreachable()),
      ('a refusal', const GamesForbiddenException('403')),
      ('a failure', StateError('boom')),
    ]) {
      testWidgets('a list request still out when the pop-up closes ends '
          'quietly, with $name', (tester) async {
        final request = Completer<List<ImportBatch>>();
        queues();
        remote.onFetchImports = (_) => request.future;
        pick([_catan, _azul]);
        await open(tester, mayChooseExpansions: false);
        await pressImport(tester);
        // Both games read: one request, which stays out.
        await tester.pump(const Duration(seconds: 4));
        expect(listReads(), 1);

        await close(tester);
        expect(finished, [<ImportPickKey, String>{}]);

        if (answer is List<ImportBatch>) {
          request.complete(answer);
        } else {
          request.completeError(answer);
        }
        for (var i = 0; i < 3; i++) {
          await tester.pump(const Duration(seconds: 4));
        }

        expect(tester.takeException(), isNull);
        expect(listReads(), 1);
        expect(batchReads(), 0);
        expect(finished, hasLength(1));
      });
    }

    testWidgets('a start still out when the pop-up closes ends quietly', (
      tester,
    ) async {
      final start = Completer<GameImportReceipt>();
      remote
        ..onStartImport = ((_, _, _) => start.future)
        ..onFetchImports = ((_) async => page);
      pick([_catan]);
      await open(tester, mayChooseExpansions: false);
      await pressImport(tester);
      expect(starts(), hasLength(1));

      await close(tester);
      start.complete(
        const GameImportReceipt(
          batchId: 'b_13',
          baseJobId: 'j_13',
          correlationId: 'c',
        ),
      );
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(seconds: 4));
      }

      expect(tester.takeException(), isNull);
      expect(listReads(), 0);
      expect(finished, [<ImportPickKey, String>{}]);
    });

    testWidgets('taken down with the whole tree, it stops the imports and '
        'tells the caller once', (tester) async {
      queues();
      pick([_catan, _azul]);
      page = [
        _batch('13', ImportJobStatus.completed, gameId: 'g_catan'),
        _batch('230802', ImportJobStatus.running),
      ];
      await open(tester, mayChooseExpansions: false);
      await pressImport(tester);
      await poll(tester);
      expect(listReads(), 1);

      // No route pops: the navigator goes, and the pop-up with it.
      await tester.pumpWidget(const SizedBox.shrink());
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(seconds: 4));
      }

      expect(tester.takeException(), isNull);
      expect(listReads(), 1);
      expect(finished, [
        {_catan.pickKey: 'g_catan'},
      ]);
    });

    testWidgets('a window that changes class mid-import keeps the imports', (
      tester,
    ) async {
      queues();
      pick([_catan, _azul]);
      page = [
        _batch('13', ImportJobStatus.running),
        _batch('230802', ImportJobStatus.running),
      ];
      await open(tester, mayChooseExpansions: false);
      expect(find.byType(BottomSheet), findsOneWidget);
      await pressImport(tester);
      await poll(tester);
      expect(listReads(), 1);
      final state = tester.state(find.byType(ImportPicksPopup));

      // Widened past the breakpoint, the sheet is redrawn as a dialog.
      tester.view.physicalSize = const Size(1000, 800);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.byType(Dialog), findsOneWidget);
      expect(tester.state(find.byType(ImportPicksPopup)), same(state));
      expect(starts(), hasLength(2), reason: 'nothing started again');
      expect(finished, isEmpty, reason: 'still followed');
      page = [
        _batch('13', ImportJobStatus.completed, gameId: 'g_catan'),
        _batch('230802', ImportJobStatus.completed, gameId: 'g_azul'),
      ];
      await poll(tester);
      await tester.pumpAndSettle();
      expect(summaryLabel(tester), '2 games imported.');

      await close(tester);
      expect(finished, [
        {_catan.pickKey: 'g_catan', _azul.pickKey: 'g_azul'},
      ]);
    });

    testWidgets('a router dropping the page under it stops the imports '
        'too', (tester) async {
      useViewSize(tester, const Size(400, 800));
      queues();
      pick([_catan]);
      page = [_batch('13', ImportJobStatus.running)];
      // A pages-driven root navigator, as go_router's is: replacing the page
      // completes it and the pop-up above it, which no PopScope hears.
      final pages = ValueNotifier<List<Page<void>>>([
        MaterialPage<void>(
          key: const ValueKey('search'),
          child: opener(tester, mayChooseExpansions: false),
        ),
      ]);
      addTearDown(pages.dispose);
      await tester.pumpWidget(
        catalogApp(
          const SizedBox.shrink(),
          builder: (context, _) => ValueListenableBuilder(
            valueListenable: pages,
            builder: (context, list, _) =>
                Navigator(pages: list, onDidRemovePage: (_) {}),
          ),
        ),
      );
      await reopen(tester);
      await pressImport(tester);
      await poll(tester);
      expect(listReads(), 1);

      pages.value = [
        const MaterialPage<void>(
          key: ValueKey('elsewhere'),
          child: Scaffold(body: Text('elsewhere')),
        ),
      ];
      await tester.pump();
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(seconds: 4));
      }

      expect(find.text('elsewhere'), findsOneWidget);
      expect(find.byType(ImportPicksPopup), findsNothing);
      expect(listReads(), 1);
      expect(finished, [<ImportPickKey, String>{}]);
    });
  });

  group('layout', () {
    testWidgets('the Import button stays in view down a long list, and the '
        'list scrolls under it', (tester) async {
      expansions(count: 8);
      pick([_catan, _azul, _wingspan]);
      await open(tester, view: const Size(400, 600));

      final position = tester.state<ScrollableState>(body).position;
      expect(position.maxScrollExtent, greaterThan(0));
      final before = tester.getRect(importButton);
      expect(before.bottom, lessThanOrEqualTo(600));

      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();

      expect(tester.getRect(importButton), before);
      // The last game's last row clears the footer.
      expect(
        tester.getRect(row('266192-8')).bottom,
        lessThanOrEqualTo(tester.getRect(importButton).top),
      );
    });

    testWidgets('in a wide window it is a dialog', (tester) async {
      expansions();
      pick([_catan, _azul]);
      await open(tester, view: const Size(1000, 800));

      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      expect(
        tester.getSize(find.byType(ImportPicksPopup)).width,
        lessThanOrEqualTo(BgeTokens.standard.contentMaxWidth),
      );
      expect(importLabel(tester), 'Import 2 games');
    });

    testWidgets('at 320dp and twice the text size nothing overflows, '
        'choosing or importing', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      expansions(count: 4);
      queues();
      final games = [
        _game('1', 'Twilight Imperium: Fourth Edition'),
        _game('2', 'Gloomhaven: Jaws of the Lion'),
        for (var n = 3; n <= ImportPicksCubit.maxPicks; n++)
          _game('$n', 'Game $n'),
      ];
      pick(games);
      await open(tester, view: const Size(320, 640));
      await tick(tester, '1-1');
      await tick(tester, '2-3');
      expect(importLabel(tester), 'Import 10 games and 2 expansions');
      expect(tester.takeException(), isNull);
      // The footer never takes more than half the pop-up, so the list keeps
      // at least half.
      double popupHeight() =>
          tester.getSize(find.byType(ImportPicksPopup)).height;
      final position = tester.state<ScrollableState>(body).position;
      expect(
        position.viewportDimension,
        greaterThanOrEqualTo(popupHeight() / 2),
      );

      page = [
        _batch('1', ImportJobStatus.completed, gameId: 'g_1'),
        _batch(
          '2',
          ImportJobStatus.failed,
          errorCode: ImportErrorCode.gatewayError,
        ),
        for (var n = 3; n <= ImportPicksCubit.maxPicks; n++)
          _batch('$n', ImportJobStatus.running),
      ];
      await pressImport(tester);
      await poll(tester);

      expect(tester.takeException(), isNull);
      expect(summaryLabel(tester), 'Importing: 2 of 10 games done');
      expect(
        position.viewportDimension,
        greaterThanOrEqualTo(popupHeight() / 2),
      );
      expect(tester.getRect(summary).bottom, lessThanOrEqualTo(640));

      await close(tester);
      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('keyboard', () {
    testWidgets('Tab reads the games in order, then Import, and nothing '
        'traps focus', (tester) async {
      final handle = tester.ensureSemantics();
      expansions(count: 1);
      pick([_catan, _azul]);
      await open(tester);

      await expectTraversable(
        tester,
        expectedOrder: [
          'Catan, 1 expansion',
          'Select all expansions of Catan',
          'Expansion 1 of 13\nExpansion',
          'Azul, 1 expansion',
          'Select all expansions of Azul',
          'Expansion 1 of 230802\nExpansion',
          'Import 2 games',
        ],
      );
      handle.dispose();
    });

    testWidgets('folding a section from inside it gives focus to its '
        'heading', (tester) async {
      expansions();
      pick([_catan, _azul]);
      await open(tester);
      final inside = Focus.of(
        tester.element(
          find.descendant(of: row('13-2'), matching: find.byType(Text)).first,
        ),
      )..requestFocus();
      await tester.pump();
      expect(inside.hasPrimaryFocus, isTrue);

      picks.setFolded(_catan.pickKey, folded: true);
      await tester.pumpAndSettle();

      expect(
        Focus.of(
          tester.element(
            find.descendant(
              of: heading(_catan),
              matching: find.text('Catan'),
            ),
          ),
        ).hasPrimaryFocus,
        isTrue,
      );
    });

    testWidgets('closed with Escape before Import, focus returns to what '
        'opened it', (tester) async {
      final handle = tester.ensureSemantics();
      expansions();
      pick([_catan]);
      useViewSize(tester, const Size(400, 800));
      await tester.pumpWidget(catalogApp(opener(tester)));

      await expectFocusReturnsAfterDialog(
        tester,
        opener: find.text('open'),
        dismiss: () async {
          expect(find.byType(ImportPicksPopup), findsOneWidget);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        },
      );
      expect(find.byType(ImportPicksPopup), findsNothing);
      handle.dispose();
    });
  });

  group('accessibility audit', () {
    // ImportPicksPopup, choosing: two games, one folded, one expansion
    // ticked.
    auditScreen(
      'choosing, one section folded',
      pump: (tester, theme) async {
        expansions();
        pick([_catan, _azul]);
        await tester.pumpWidget(catalogApp(opener(tester), theme: theme));
      },
      arrange: (tester) async {
        await reopen(tester);
        await pressHeading(tester, _catan);
        await tick(tester, '230802-1');
        expect(importLabel(tester), 'Import 2 games and 1 expansion');
      },
    );

    // The same pop-up with nothing to choose: the games alone.
    auditScreen(
      'choosing, the games alone',
      pump: (tester, theme) async {
        pick([_catan, _azul, _wingspan]);
        await tester.pumpWidget(
          catalogApp(
            opener(tester, mayChooseExpansions: false),
            theme: theme,
          ),
        );
      },
      arrange: (tester) async {
        await reopen(tester);
        expect(importLabel(tester), 'Import 3 games');
      },
    );

    // Offline, Import is disabled and says why: WCAG 1.4.3 exempts its
    // dimmed label, which the merged node says is disabled.
    auditScreen(
      'choosing, offline',
      pump: (tester, theme) async {
        final offline = ValueNotifier(true);
        addTearDown(offline.dispose);
        expansions(count: 1);
        pick([_catan]);
        await tester.pumpWidget(
          catalogApp(opener(tester), theme: theme, offline: offline),
        );
      },
      arrange: (tester) async {
        await reopen(tester);
        expect(find.text(onlineOnlyCopy), findsOneWidget);
      },
    );

    // Mid-import: one game done, and one whose start is still out, so its
    // spinner never settles, and no poll's wait outlives the test.
    auditScreen(
      'importing, one game done',
      settle: false,
      pump: (tester, theme) async {
        final start = Completer<GameImportReceipt>();
        queues();
        final queue = remote.onStartImport!;
        remote.onStartImport = (gatewayId, externalId, correlationId) =>
            externalId == '13'
            ? queue(gatewayId, externalId, correlationId)
            : start.future;
        pick([_catan, _azul]);
        page = [_batch('13', ImportJobStatus.completed, gameId: 'g_catan')];
        await tester.pumpWidget(
          catalogApp(
            opener(tester, mayChooseExpansions: false, onOpen: (_, _) {}),
            theme: theme,
          ),
        );
      },
      arrange: (tester) async {
        await reopen(tester);
        await pressImport(tester);
        await poll(tester);
        expect(summaryLabel(tester), 'Importing: 1 of 2 games done');
        expect(
          find.text('Sending the import to the server…'),
          findsOneWidget,
        );
      },
    );

    // Ended: one imported, with Open; one failed, with Try again; one
    // imported in part.
    auditScreen(
      'ended, with a failure',
      pump: (tester, theme) async {
        queues();
        pick([_catan, _azul, _wingspan]);
        page = [
          _batch('13', ImportJobStatus.completed, gameId: 'g_catan'),
          _batch(
            '230802',
            ImportJobStatus.failed,
            errorCode: ImportErrorCode.gatewayError,
          ),
          _batch(
            '266192',
            ImportJobStatus.completed,
            gameId: 'g_wingspan',
            others: [_chosen('266192', '266192-1', ImportJobStatus.failed)],
          ),
        ];
        // Tall enough to hold it whole: scrolled, a control half under the
        // list's edge fails Flutter's tap-target check at its clipped size,
        // a limit of the tool (`docs/design/ACCESSIBILITY_AUDIT.md` §3).
        useViewSize(
          tester,
          Size(
            tester.view.physicalSize.width / tester.view.devicePixelRatio,
            3000,
          ),
        );
        await tester.pumpWidget(
          catalogApp(
            opener(tester, mayChooseExpansions: false, onOpen: (_, _) {}),
            theme: theme,
          ),
        );
      },
      arrange: (tester) async {
        await reopen(tester);
        await pressImport(tester);
        await poll(tester);
        expect(
          summaryLabel(tester),
          '2 games imported, 1 not imported. The import of 1 imported game '
          "didn't finish.",
        );
        expect(
          tester.state<ScrollableState>(body).position.maxScrollExtent,
          0,
          reason: 'the pop-up still scrolls',
        );
      },
    );
  });
}
