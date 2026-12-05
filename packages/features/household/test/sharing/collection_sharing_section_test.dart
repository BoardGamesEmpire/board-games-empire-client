import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/fake_collection_sharing.dart';

const _household = 'h1';
const _me = 'u-me';

const _switchTitle = 'Share my games with this household';
const _waiting = 'Waiting to sync';

final ExcludedGame _brass = excludedGame(
  _household,
  'e-brass',
  'Brass: Birmingham',
  platform: 'Tabletop',
  reason: 'Too long for game night',
  excludedAt: DateTime.utc(2026, 3),
);
final ExcludedGame _catan = excludedGame(
  _household,
  'e-catan',
  'Catan',
  excludedAt: DateTime.utc(2026, 2),
);
final ExcludedGame _root = excludedGame(
  _household,
  'e-root',
  'Root',
  platform: 'Board Game Arena',
  state: ExcludedGameState.waitingToExclude,
);

/// #493's "Your sharing" section: the viewer's own collection sharing
/// switch and their excluded games, each with Edit reason and Put back, and
/// the way to the Exclude games page. Every write is queued, so every
/// control works offline.
void main() {
  late FakeMemberStore members;
  late FakeCollectionSharingRepository repository;
  late FakeSyncOperationSender sender;
  late int excludeOpened;

  setUp(() {
    members = FakeMemberStore()
      ..setRoster(_household, [sharingMember(_household)]);
    repository = FakeCollectionSharingRepository(members: members);
    sender = FakeSyncOperationSender();
    excludeOpened = 0;
  });

  /// The section under a page, as the household screen hosts it.
  Widget harness({
    ThemeData? theme,
    bool offline = false,
    Set<String> stuck = const {},
    ExcludedGamesSync? sync,
  }) => MaterialApp(
    theme: theme ?? BgeTheme.light(),
    localizationsDelegates: HouseholdLocalizations.localizationsDelegates,
    supportedLocales: HouseholdLocalizations.supportedLocales,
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
    home: BgePage(
      title: const Text('Sunday Crew'),
      width: BgePageWidth.pane,
      child: CollectionSharingSection(
        householdId: _household,
        repository: repository,
        households: members,
        sender: sender,
        sync: sync,
        currentUserId: _me,
        onExcludeGames: () => excludeOpened++,
      ),
    ),
  );

  Future<void> show(
    WidgetTester tester, {
    List<ExcludedGame>? excluded,
    bool offline = false,
    Set<String> stuck = const {},
  }) async {
    if (excluded != null) repository.store(_household, excluded);
    await tester.pumpWidget(
      harness(offline: offline, stuck: stuck),
    );
    await tester.pumpAndSettle();
  }

  final toggle = find.byKey(CollectionSharingSection.switchKey);
  Finder row(String id) => find.byKey(CollectionSharingSection.rowKey(id));
  Finder actions(String id) =>
      find.byKey(CollectionSharingSection.rowActionsKey(id));
  final editReason = find.byKey(CollectionSharingSection.editReasonKey);
  final putBack = find.byKey(CollectionSharingSection.putBackKey);
  final excludeGames = find.byKey(CollectionSharingSection.excludeGamesKey);
  final loading = find.byKey(CollectionSharingSection.loadingKey);

  SwitchListTile switchTile(WidgetTester tester) =>
      tester.widget<SwitchListTile>(toggle);
  FocusNode actionsFocus(WidgetTester tester, String id) =>
      tester.widget<IconButton>(actions(id)).focusNode!;

  /// The rows shown, by entry id, top to bottom.
  List<String> rowsShown(WidgetTester tester) {
    final ids = [
      for (final game in [_brass, _catan, _root])
        if (row(game.collectionEntryId).evaluate().isNotEmpty)
          game.collectionEntryId,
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

  /// Opens [id]'s menu with a tap.
  Future<void> openMenu(WidgetTester tester, String id) async {
    await reveal(tester, actions(id));
    await tester.tap(actions(id));
    await tester.pumpAndSettle();
  }

  /// Taps a menu item. Its onPressed runs after the frame.
  Future<void> choose(WidgetTester tester, Finder item) async {
    await tester.tap(item);
    await tester.pump();
    await tester.pumpAndSettle();
  }

  group('the switch', () {
    testWidgets('reflects the member row', (tester) async {
      members.setRoster(_household, [sharingMember(_household, on: false)]);
      await show(tester);

      expect(find.text(_switchTitle), findsOneWidget);
      expect(switchTile(tester).value, isFalse);
      expect(
        find.text(
          "Puts your games in this household's game pool. Excluded games "
          'stay out either way.',
        ),
        findsOneWidget,
      );
      expect(find.text(_waiting), findsNothing);
    });

    testWidgets('a change shows at once, reads Waiting to sync, and stays '
        'operable', (tester) async {
      await show(tester);
      expect(switchTile(tester).value, isTrue);

      await tester.tap(toggle);
      await tester.pumpAndSettle();

      expect(repository.writes, ['sharing h1 off']);
      expect(switchTile(tester).value, isFalse);
      expect(
        find.descendant(of: toggle, matching: find.text(_waiting)),
        findsOneWidget,
      );
      expect(switchTile(tester).onChanged, isNotNull);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(repository.writes, ['sharing h1 off', 'sharing h1 on']);
      expect(switchTile(tester).value, isTrue);
      // Each change is sent at once, as it is queued (#493).
      expect(sender.sent, ['q-1', 'q-2']);
    });

    testWidgets('a member row already waiting says so', (tester) async {
      members.setRoster(_household, [
        sharingMember(_household, on: false, waiting: true),
      ]);
      await show(tester);

      expect(switchTile(tester).value, isFalse);
      expect(
        find.descendant(of: toggle, matching: find.text(_waiting)),
        findsOneWidget,
      );
    });

    testWidgets("a stuck change says Couldn't sync", (tester) async {
      members.setRoster(_household, [
        sharingMember(_household, on: false, waiting: true),
      ]);
      await show(tester, stuck: {'collection-sharing:h1'});

      final badge = find.descendant(
        of: toggle,
        matching: find.byType(BgeSyncBadge),
      );
      expect(tester.widget<BgeSyncBadge>(badge).state, BgeSyncState.stuck);
      expect(
        find.descendant(of: badge, matching: find.text("Couldn't sync")),
        findsOneWidget,
      );
    });

    testWidgets('is one node, saying its state and what it does', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      members.setRoster(_household, [
        sharingMember(_household, on: false, waiting: true),
      ]);
      await show(tester);

      expect(
        tester.getSemantics(toggle),
        isSemantics(
          label:
              "$_switchTitle\nPuts your games in this household's game "
              'pool. Excluded games stay out either way.\n$_waiting',
          hasToggledState: true,
          isToggled: false,
          hasEnabledState: true,
          isEnabled: true,
          isFocusable: true,
          hasTapAction: true,
          hasFocusAction: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('a write that fails shows the member row again, and nothing '
        'reaches the crash prompt', (tester) async {
      await show(tester);
      repository.writeError = StateError('a local-only household');

      await tester.tap(toggle);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(switchTile(tester).value, isTrue);
      expect(find.text(_waiting), findsNothing);
    });

    testWidgets("isn't drawn until the viewer's member row is read", (
      tester,
    ) async {
      members.setRoster(_household, [
        sharingMember(_household, userId: 'u-someone-else'),
      ]);
      await show(tester, excluded: const []);

      expect(toggle, findsNothing);
      // The rest of the section still shows.
      expect(excludeGames, findsOneWidget);
    });
  });

  group('the excluded games', () {
    testWidgets('list in the order stored, newest first, with waiting on '
        'top', (tester) async {
      await show(tester, excluded: [_root, _brass, _catan]);

      expect(find.text('Excluded games'), findsOneWidget);
      expect(rowsShown(tester), ['e-root', 'e-brass', 'e-catan']);
    });

    testWidgets('sit under a heading a level below the section', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await show(tester, excluded: [_brass]);

      final heading = tester
          .getSemantics(find.byKey(CollectionSharingSection.excludedHeadingKey))
          .getSemanticsData();
      // iOS and Android read the level, not the flag (#1101).
      expect(heading.flagsCollection.isHeader, isTrue);
      expect(heading.headingLevel, 3);
      handle.dispose();
    });

    testWidgets('a row shows its title, its platform when known, its reason, '
        'and waiting when it waits', (tester) async {
      await show(tester, excluded: [_root, _brass, _catan]);

      for (final text in [
        'Brass: Birmingham',
        'Tabletop',
        'Reason: Too long for game night',
      ]) {
        expect(
          find.descendant(of: row('e-brass'), matching: find.text(text)),
          findsOneWidget,
          reason: text,
        );
      }
      expect(
        find.descendant(of: row('e-brass'), matching: find.text(_waiting)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: row('e-brass'),
          matching: find.byType(BgeThumbnail),
        ),
        findsOneWidget,
      );
      // No platform, no reason: the title alone.
      expect(
        find.descendant(of: row('e-catan'), matching: find.byType(Text)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row('e-root'), matching: find.text(_waiting)),
        findsOneWidget,
      );
    });

    testWidgets('a row is one node, its menu a control of its own named for '
        'its game', (tester) async {
      final handle = tester.ensureSemantics();
      await show(tester, excluded: [_root, _brass]);

      expect(
        tester.getSemantics(row('e-brass')),
        isSemantics(
          label: 'Brass: Birmingham\nTabletop\nReason: Too long for game night',
        ),
      );
      expect(
        tester.getSemantics(row('e-root')),
        isSemantics(label: 'Root\nBoard Game Arena\n$_waiting'),
      );
      expect(
        tester.getSemantics(actions('e-brass')),
        isSemantics(
          label: 'Actions for Brass: Birmingham',
          isButton: true,
          hasTapAction: true,
          isFocusable: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('a stuck exclusion says so', (tester) async {
      await show(
        tester,
        excluded: [_root],
        stuck: {'excluded-game:h1:e-root'},
      );

      final badge = find.descendant(
        of: row('e-root'),
        matching: find.byType(BgeSyncBadge),
      );
      expect(tester.widget<BgeSyncBadge>(badge).state, BgeSyncState.stuck);
    });

    testWidgets('an empty list says none are excluded', (tester) async {
      await show(tester, excluded: const []);

      expect(find.text('None of your games are excluded.'), findsOneWidget);
      expect(excludeGames, findsOneWidget);
    });

    testWidgets('a list never read says Not loaded yet', (tester) async {
      await show(tester);

      expect(find.text('Not loaded yet'), findsOneWidget);
      expect(find.text('None of your games are excluded.'), findsNothing);
      expect(excludeGames, findsOneWidget);
    });

    testWidgets('Exclude games opens the picker', (tester) async {
      await show(tester, excluded: const []);

      await reveal(tester, excludeGames);
      await tester.tap(excludeGames);
      await tester.pumpAndSettle();

      expect(excludeOpened, 1);
    });
  });

  group('put back', () {
    testWidgets('takes the row away at once, before the write lands', (
      tester,
    ) async {
      repository.holdWrites = true;
      await show(tester, excluded: [_brass, _catan]);

      await openMenu(tester, 'e-brass');
      await choose(tester, putBack);

      expect(row('e-brass'), findsNothing);
      expect(repository.writes, isEmpty);
      expect(row('e-catan'), findsOneWidget);

      repository.holdWrites = false;
      repository.held.single.complete();
      await tester.pumpAndSettle();
      expect(repository.writes, ['restore h1 e-brass']);
      expect(row('e-brass'), findsNothing);
    });

    testWidgets('a put back that fails brings the row back', (tester) async {
      await show(tester, excluded: [_brass, _catan]);
      repository.writeError = StateError('gone');

      await openMenu(tester, 'e-brass');
      await choose(tester, putBack);

      expect(tester.takeException(), isNull);
      expect(rowsShown(tester), ['e-brass', 'e-catan']);
    });

    group('hands focus on from the row that went', () {
      Future<void> focusActions(WidgetTester tester, String id) async {
        // A key press puts focus in traditional highlight mode, as a
        // keyboard user's is.
        await tester.sendKeyEvent(LogicalKeyboardKey.shift);
        actionsFocus(tester, id).requestFocus();
        await tester.pumpAndSettle();
        expect(actionsFocus(tester, id).hasPrimaryFocus, isTrue);
      }

      testWidgets('to the row now in its place', (tester) async {
        await show(tester, excluded: [_brass, _catan]);
        await focusActions(tester, 'e-brass');

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        await choose(tester, putBack);

        expect(row('e-brass'), findsNothing);
        expect(actionsFocus(tester, 'e-catan').hasPrimaryFocus, isTrue);
      });

      testWidgets('to the row above, from the last row', (tester) async {
        await show(tester, excluded: [_brass, _catan]);
        await focusActions(tester, 'e-catan');

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        await choose(tester, putBack);

        expect(row('e-catan'), findsNothing);
        expect(actionsFocus(tester, 'e-brass').hasPrimaryFocus, isTrue);
      });

      testWidgets('to Exclude games, from the only row', (tester) async {
        await show(tester, excluded: [_brass]);
        await focusActions(tester, 'e-brass');

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        await choose(tester, putBack);

        expect(row('e-brass'), findsNothing);
        expect(
          Focus.of(
            tester.element(
              find.descendant(
                of: excludeGames,
                matching: find.text('Exclude games'),
              ),
            ),
          ).hasPrimaryFocus,
          isTrue,
        );
      });

      testWidgets('a row a refresh takes away does the same', (tester) async {
        await show(tester, excluded: [_brass, _catan]);
        await focusActions(tester, 'e-brass');

        repository.store(_household, [_catan]);
        await tester.pumpAndSettle();

        expect(actionsFocus(tester, 'e-catan').hasPrimaryFocus, isTrue);
      });
    });
  });

  group('edit reason', () {
    final field = find.byKey(ExclusionReasonPopup.fieldKey);
    final save = find.byKey(ExclusionReasonPopup.saveKey);

    Future<void> editTo(WidgetTester tester, String id, String text) async {
      await openMenu(tester, id);
      await choose(tester, editReason);
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.enterText(field, text);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
    }

    testWidgets('opens the popup on the reason the game has', (tester) async {
      await show(tester, excluded: [_brass]);

      await openMenu(tester, 'e-brass');
      await choose(tester, editReason);

      expect(
        find.text('Reason for excluding Brass: Birmingham'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<EditableText>(
              find.descendant(of: field, matching: find.byType(EditableText)),
            )
            .controller
            .text,
        'Too long for game night',
      );
    });

    testWidgets('saves trimmed, and the row shows it, waiting', (
      tester,
    ) async {
      await show(tester, excluded: [_brass, _catan]);

      await editTo(tester, 'e-catan', '  Lent to Sam  ');

      expect(repository.writes, ['reason h1 e-catan Lent to Sam']);
      expect(rowsShown(tester).first, 'e-catan');
      expect(
        find.descendant(
          of: row('e-catan'),
          matching: find.text('Reason: Lent to Sam'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row('e-catan'), matching: find.text(_waiting)),
        findsOneWidget,
      );
    });

    testWidgets('clears on blank', (tester) async {
      await show(tester, excluded: [_brass]);

      await editTo(tester, 'e-brass', '   ');

      expect(repository.writes, ['reason h1 e-brass null']);
      expect(find.textContaining('Reason:'), findsNothing);
    });

    testWidgets('the same reason saved again writes nothing', (tester) async {
      await show(tester, excluded: [_brass]);

      await editTo(tester, 'e-brass', 'Too long for game night ');

      expect(repository.writes, isEmpty);
    });

    testWidgets('Cancel writes nothing', (tester) async {
      await show(tester, excluded: [_brass]);

      await openMenu(tester, 'e-brass');
      await choose(tester, editReason);
      await tester.enterText(field, 'Something else');
      await tester.tap(find.byKey(ExclusionReasonPopup.cancelKey));
      await tester.pumpAndSettle();

      expect(repository.writes, isEmpty);
    });

    group('by keyboard, focus comes back to the menu button', () {
      /// Opens Catan's popup from its menu with the keyboard: Enter on the
      /// menu button, then Enter on Edit reason.
      Future<void> openByKeyboard(WidgetTester tester) async {
        // A key press puts focus in traditional highlight mode, as a
        // keyboard user's is.
        await tester.sendKeyEvent(LogicalKeyboardKey.shift);
        actionsFocus(tester, 'e-catan').requestFocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        // Put on Edit reason directly: which control an arrow key reaches
        // from the button depends on the page around it, and isn't what
        // these tests are about.
        Focus.of(
          tester.element(
            find.descendant(of: editReason, matching: find.byType(Text)),
          ),
        ).requestFocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
      }

      testWidgets('after Save, on the row where it moved to', (tester) async {
        await show(tester, excluded: [_brass, _catan]);
        await openByKeyboard(tester);

        await tester.enterText(field, 'Lent to Sam');
        await tester.pumpAndSettle();
        // From the field to Cancel, then to Save.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        expect(find.byType(AlertDialog), findsNothing);
        expect(repository.writes, ['reason h1 e-catan Lent to Sam']);
        // Saved, it waits, so it moved to the top.
        expect(rowsShown(tester), ['e-catan', 'e-brass']);
        expect(actionsFocus(tester, 'e-catan').hasPrimaryFocus, isTrue);
      });

      testWidgets('after Cancel', (tester) async {
        await show(tester, excluded: [_brass, _catan]);
        await openByKeyboard(tester);

        await tester.enterText(field, 'Lent to Sam');
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        expect(find.byType(AlertDialog), findsNothing);
        expect(repository.writes, isEmpty);
        expect(rowsShown(tester), ['e-brass', 'e-catan']);
        expect(actionsFocus(tester, 'e-catan').hasPrimaryFocus, isTrue);
      });

      testWidgets('after Escape', (tester) async {
        await show(tester, excluded: [_brass, _catan]);
        await openByKeyboard(tester);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        expect(find.byType(AlertDialog), findsNothing);
        expect(repository.writes, isEmpty);
        expect(actionsFocus(tester, 'e-catan').hasPrimaryFocus, isTrue);
      });
    });

    testWidgets("a reason over 1000 server characters can't be saved", (
      tester,
    ) async {
      await show(tester, excluded: [_brass]);

      await editTo(tester, 'e-brass', 'a' * 1001);

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(repository.writes, isEmpty);
    });
  });

  group('offline, every control works', () {
    testWidgets('the switch, Edit reason, Put back and Exclude games', (
      tester,
    ) async {
      await show(tester, excluded: [_brass, _catan], offline: true);

      expect(find.byType(BgeOnlineOnly), findsNothing);
      expect(find.text("Available when you're online"), findsNothing);

      await tester.tap(toggle);
      await tester.pumpAndSettle();

      await openMenu(tester, 'e-catan');
      final edit = tester.widget<MenuItemButton>(editReason);
      expect(edit.onPressed, isNotNull);
      await choose(tester, editReason);
      await tester.enterText(find.byKey(ExclusionReasonPopup.fieldKey), 'x');
      await tester.tap(find.byKey(ExclusionReasonPopup.saveKey));
      await tester.pumpAndSettle();

      await openMenu(tester, 'e-brass');
      await choose(tester, putBack);

      await reveal(tester, excludeGames);
      await tester.tap(excludeGames);
      await tester.pumpAndSettle();

      expect(repository.writes, [
        'sharing h1 off',
        'reason h1 e-catan x',
        'restore h1 e-brass',
      ]);
      expect(excludeOpened, 1);
    });
  });

  group('the refresh', () {
    late FakeSharingRemote remote;
    late ExcludedGamesSync sync;

    setUp(() {
      remote = FakeSharingRemote();
      sync = ExcludedGamesSync(
        repository: repository,
        remote: remote,
        userId: _me,
      );
    });

    tearDown(() => sync.close());

    testWidgets('opening the section reads the excluded games, even with '
        'some stored', (tester) async {
      repository.store(_household, [_catan]);
      remote.games = [_brass, _catan];

      await tester.pumpWidget(harness(sync: sync));
      await tester.pumpAndSettle();

      expect(remote.reads, [_household]);
      expect(rowsShown(tester), ['e-brass', 'e-catan']);
    });

    testWidgets('a failed read keeps the list and says it may be out of '
        'date; Try again reads again', (tester) async {
      repository.store(_household, [_catan]);
      remote.error = Exception('offline');

      await tester.pumpWidget(harness(sync: sync));
      await tester.pumpAndSettle();

      expect(rowsShown(tester), ['e-catan']);
      expect(
        find.text(
          "This list may be out of date \u{2014} we couldn't refresh it.",
        ),
        findsOneWidget,
      );

      remote
        ..error = null
        ..games = [_brass, _catan];
      final retry = find.byKey(CollectionSharingSection.refreshRetryKey);
      await reveal(tester, retry);
      await tester.tap(retry);
      await tester.pumpAndSettle();

      expect(remote.reads, [_household, _household]);
      expect(rowsShown(tester), ['e-brass', 'e-catan']);
      expect(
        find.text(
          "This list may be out of date \u{2014} we couldn't refresh it.",
        ),
        findsNothing,
      );
    });

    testWidgets('while the first read runs with none stored, a spinner says '
        'they are loading; what it finds takes its place, read out', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final read = remote.holdNext();

      await tester.pumpWidget(harness(sync: sync));
      // Fixed pumps: the spinner never settles.
      await tester.pump();
      await tester.pump();

      expect(loading, findsOneWidget);
      expect(
        find.bySemanticsLabel('Loading your excluded games\u{2026}'),
        findsOneWidget,
      );
      expect(find.text('Not loaded yet'), findsNothing);
      expect(find.text('None of your games are excluded.'), findsNothing);
      expect(excludeGames, findsOneWidget);

      read.complete(const []);
      await tester.pumpAndSettle();

      expect(loading, findsNothing);
      expect(
        tester.getSemantics(find.text('None of your games are excluded.')),
        isSemantics(
          label: 'None of your games are excluded.',
          isLiveRegion: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('with some stored, the read on opening shows them, and no '
        'spinner', (tester) async {
      repository.store(_household, [_catan]);
      final read = remote.holdNext();

      await tester.pumpWidget(harness(sync: sync));
      await tester.pump();
      await tester.pump();

      expect(loading, findsNothing);
      expect(rowsShown(tester), ['e-catan']);

      read.complete([_brass, _catan]);
      await tester.pumpAndSettle();
      expect(rowsShown(tester), ['e-brass', 'e-catan']);
    });

    testWidgets('a first read that fails says only that the list could not '
        'be loaded; Try again shows its progress in the banner', (
      tester,
    ) async {
      remote.error = Exception('offline');

      await tester.pumpWidget(harness(sync: sync));
      await tester.pumpAndSettle();

      expect(
        find.text("We couldn't load your excluded games."),
        findsOneWidget,
      );
      expect(find.text('Not loaded yet'), findsNothing);
      expect(loading, findsNothing);

      final read = remote.holdNext();
      final retry = find.byKey(CollectionSharingSection.refreshRetryKey);
      await reveal(tester, retry);
      await tester.tap(retry);
      await tester.pump();
      await tester.pump();

      // The banner says it is trying again; there is no second spinner.
      expect(remote.reads, [_household, _household]);
      expect(find.text('Refreshing\u{2026}'), findsWidgets);
      expect(loading, findsNothing);
      expect(find.text('Not loaded yet'), findsNothing);

      read.complete([_brass]);
      await tester.pumpAndSettle();
      expect(rowsShown(tester), ['e-brass']);
      expect(
        find.text("We couldn't load your excluded games."),
        findsNothing,
      );
    });
  });

  // The household screen's own audit covers the section with its games
  // read; these are the states of its first read, which that screen's
  // harness doesn't run.
  group('accessibility audit', () {
    late FakeSharingRemote remote;
    late ExcludedGamesSync sync;

    setUp(() {
      remote = FakeSharingRemote();
      sync = ExcludedGamesSync(
        repository: repository,
        remote: remote,
        userId: _me,
      );
    });

    tearDown(() => sync.close());

    auditScreen(
      'the first read running, with none stored',
      // The spinner never settles.
      settle: false,
      pump: (tester, theme) async {
        remote.holdNext();
        await tester.pumpWidget(harness(theme: theme, sync: sync));
        await tester.pump();
        await tester.pump();
        expect(loading, findsOneWidget);
      },
    );

    auditScreen(
      'the first read failed, with none stored',
      pump: (tester, theme) async {
        remote.error = Exception('offline');
        await tester.pumpWidget(harness(theme: theme, sync: sync));
        await tester.pumpAndSettle();
        expect(
          find.text("We couldn't load your excluded games."),
          findsOneWidget,
        );
      },
    );
  });

  group('at 320dp and 200% text', () {
    testWidgets('nothing overflows, and the row menu sits whole on the '
        'screen', (tester) async {
      useViewSize(tester, const Size(320, 640));
      tester.platformDispatcher.textScaleFactorTestValue =
          BgeTextScale.maxScaleFactor;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final long = excludedGame(
        _household,
        'e-long',
        'Twilight Imperium: Fourth Edition, Prophecy of Kings',
        platform: 'Tabletop',
        reason: 'Takes a whole weekend, and the table with it',
        state: ExcludedGameState.waitingToExclude,
      );
      members.setRoster(_household, [
        sharingMember(_household, on: false, waiting: true),
      ]);
      await show(tester, excluded: [long, _brass]);

      expect(tester.takeException(), isNull);
      await openMenu(tester, 'e-long');
      expect(tester.takeException(), isNull);
      for (final item in [editReason, putBack]) {
        final rect = tester.getRect(item);
        expect(rect.left, greaterThanOrEqualTo(0), reason: '$item');
        expect(rect.right, lessThanOrEqualTo(320), reason: '$item');
        expect(rect.bottom, lessThanOrEqualTo(640), reason: '$item');
        final label = tester.renderObject<RenderParagraph>(
          find.descendant(of: item, matching: find.byType(RichText)).first,
        );
        expect(label.didExceedMaxLines, isFalse, reason: '$item');
      }
    });
  });
}
