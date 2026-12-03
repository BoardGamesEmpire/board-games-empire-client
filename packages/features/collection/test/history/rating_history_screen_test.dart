import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsData;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/history/rating_change_sheet.dart';
import 'package:game_collection/src/history/rating_corrections.dart';
import 'package:game_collection/src/history/rating_history_screen.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/list_items.dart';

class _MockRepository extends Mock implements GameCollectionRepository {}

class _MockCorrections extends Mock implements RatingCorrections {}

const _offlineReason = "You're offline. Connect to change this.";
const _notSynced = 'Rating history appears once this game has synced.';
const _busy = 'Another change to this history is on its way.';

final _at = DateTime.utc(2026, 5, 2, 10);

RatingChange _change(
  String id, {
  int? rating = 7,
  PartialDate? occurredOn,
  bool takenBack = false,
}) => RatingChange(
  id: id,
  createdAt: _at,
  rating: rating,
  occurredOn: occurredOn,
  retractedAt: takenBack ? _at : null,
);

final RatingChange _undated = _change('undated', rating: 5);
final RatingChange _cleared = _change(
  'cleared',
  rating: null,
  occurredOn: PartialDate.year(2019),
);
final RatingChange _march = _change(
  'march',
  occurredOn: PartialDate.month(2019, 3),
);
final RatingChange _never = _change(
  'never',
  rating: 9,
  occurredOn: PartialDate.day(2020, 6, 2),
  takenBack: true,
);

/// Pins the rating history page (#1134): what each change says and how a
/// screen reader hears it, what it offers, what it says of each write and
/// refusal, and that a game the server doesn't have yet asks nothing.
void main() {
  late _MockRepository repository;
  late _MockCorrections corrections;
  late ValueNotifier<bool> offline;

  setUpAll(() => registerFallbackValue(PartialDate.year(2019)));

  setUp(() {
    repository = _MockRepository();
    corrections = _MockCorrections();
    offline = ValueNotifier(false);
    when(
      () => repository.watchCollectionListItem('gc_1'),
    ).thenAnswer((_) => Stream.value(listItem('gc_1', title: 'Wingspan')));
    when(() => repository.reconciledCollectionEntryId(any())).thenReturn(null);
    when(() => repository.today()).thenReturn(PartialDate.day(2026, 12, 2));
    when(
      () => repository.latestToday(),
    ).thenReturn(PartialDate.day(2026, 12, 2));
    when(
      () => corrections.changesOf('gc_1'),
    ).thenAnswer((_) async => [_undated, _cleared, _march, _never]);
  });

  tearDown(() => offline.dispose());

  Widget app({ThemeData? theme}) => MaterialApp(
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
    home: RatingHistoryScreen(
      repository: repository,
      corrections: corrections,
      entryId: 'gc_1',
      newKey: () => 'key_1',
    ),
  );

  Future<void> show(WidgetTester tester, {ThemeData? theme}) async {
    // Tall enough to hold every row, so each is built.
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(800, 3000);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(theme: theme));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Finder inRow(String id, Finder finder) => find.descendant(
    of: find.byKey(RatingHistoryScreen.rowKey(id)),
    matching: finder,
  );

  /// The focus node of the button [key] names.
  FocusNode nodeOfButton(WidgetTester tester, Key key) =>
      tester.widget<ButtonStyleButton>(find.byKey(key)).focusNode!;

  SemanticsData nodeOf(WidgetTester tester, Finder finder) =>
      tester.getSemantics(finder).getSemanticsData();

  String outcome(WidgetTester tester) {
    final banner = tester.widget<BgeInlineBanner>(
      find.descendant(
        of: find.byKey(RatingHistoryScreen.outcomeKey),
        matching: find.byType(BgeInlineBanner),
      ),
    );
    return banner.message;
  }

  testWidgets("keeps the server's order, and says each change in words", (
    tester,
  ) async {
    await show(tester);

    expect(find.text('Wingspan'), findsOneWidget);
    expect(
      find.text("Correcting this history doesn't change your current rating."),
      findsOneWidget,
    );
    final rows = [
      for (final id in ['undated', 'cleared', 'march', 'never'])
        tester.getTopLeft(find.byKey(RatingHistoryScreen.rowKey(id))).dy,
    ];
    expect(rows, orderedEquals([...rows]..sort()));
    expect(inRow('undated', find.text('5 out of 10')), findsOneWidget);
    expect(inRow('undated', find.text('Date unknown')), findsOneWidget);
    expect(inRow('cleared', find.text('Rating cleared')), findsOneWidget);
    expect(inRow('cleared', find.text('2019')), findsOneWidget);
    expect(inRow('march', find.text('March 2019')), findsOneWidget);
    expect(inRow('never', find.text('Jun 2, 2020')), findsOneWidget);
    expect(inRow('never', find.text('Taken back')), findsOneWidget);
  });

  testWidgets('spoken labels read the date as written ("2019", "March '
      '2019"), and each change\'s place first', (tester) async {
    final semantics = tester.ensureSemantics();
    await show(tester);

    expect(
      find.semantics.byLabel('Change 1 of 4, 5 out of 10, Date unknown'),
      findsOne,
    );
    expect(
      find.semantics.byLabel('Change 2 of 4, Rating cleared, 2019'),
      findsOne,
    );
    expect(
      find.semantics.byLabel('Change 3 of 4, 7 out of 10, March 2019'),
      findsOne,
    );
    expect(
      find.semantics.byLabel(
        'Change 4 of 4, 9 out of 10, June 2, 2020, Taken back',
      ),
      findsOne,
    );
    semantics.dispose();
  });

  testWidgets('a taken-back change takes only the undo: its Edit and its '
      "versions' restores stay, unavailable, and say why", (tester) async {
    final semantics = tester.ensureSemantics();
    when(() => corrections.versionsOf('gc_1', 'never')).thenAnswer(
      (_) async => [RatingRevision(id: 'rr_9', createdAt: _at, rating: 4)],
    );
    await show(tester);

    final undo = nodeOf(
      tester,
      find.byKey(RatingHistoryScreen.correctionKey('never')),
    );
    expect(undo.label, 'Undo taking it back');
    expect(undo.flagsCollection.isEnabled, Tristate.isTrue);
    final edit = nodeOf(
      tester,
      find.byKey(RatingHistoryScreen.editKey('never')),
    );
    expect(edit.flagsCollection.isEnabled, Tristate.isFalse);
    expect(edit.hint, 'Undo taking this change back to correct it.');

    await tap(tester, find.byKey(RatingHistoryScreen.versionsKey('never')));
    expect(find.byKey(RatingHistoryScreen.versionKey('rr_9')), findsOneWidget);
    expect(
      find.text('Undo taking this change back to restore a version.'),
      findsOneWidget,
    );
    final restore = nodeOf(
      tester,
      find.byKey(RatingHistoryScreen.restoreKey('rr_9')),
    );
    expect(restore.flagsCollection.isEnabled, Tristate.isFalse);
    expect(restore.hint, 'Undo taking this change back to restore a version.');

    // A change that counts takes all three.
    final march = nodeOf(
      tester,
      find.byKey(RatingHistoryScreen.editKey('march')),
    );
    expect(march.flagsCollection.isEnabled, Tristate.isTrue);
    expect(inRow('march', find.text('Take back')), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('a local-only entry makes no request, says when its history '
      'appears, and Add says why it is unavailable', (tester) async {
    final semantics = tester.ensureSemantics();
    when(
      () => repository.watchCollectionListItem('gc_1'),
    ).thenAnswer((_) => Stream.value(listItem('gc_1', isLocalOnly: true)));

    await show(tester);

    expect(find.text(_notSynced), findsOneWidget);
    verifyZeroInteractions(corrections);
    final add = nodeOf(tester, find.byKey(RatingHistoryScreen.addKey));
    expect(add.hint, _notSynced);
    expect(add.flagsCollection.isEnabled, Tristate.isFalse);
    semantics.dispose();
  });

  testWidgets('Add waits for the store to say whether the game has synced', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final store = StreamController<GameCollectionListItem?>();
    addTearDown(store.close);
    when(
      () => repository.watchCollectionListItem('gc_1'),
    ).thenAnswer((_) => store.stream);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(800, 3000);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());
    // A spinner shows until the store answers, which never settles.
    await tester.pump(const Duration(milliseconds: 100));

    var add = nodeOf(tester, find.byKey(RatingHistoryScreen.addKey));
    expect(add.hint, 'Loading rating history…');
    expect(add.flagsCollection.isEnabled, Tristate.isFalse);

    store.add(listItem('gc_1', isLocalOnly: true));
    await tester.pumpAndSettle();

    add = nodeOf(tester, find.byKey(RatingHistoryScreen.addKey));
    expect(add.hint, _notSynced);
    expect(add.flagsCollection.isEnabled, Tristate.isFalse);
    verifyZeroInteractions(corrections);
    semantics.dispose();
  });

  testWidgets('offline it asks nothing and says so, and reads once back '
      'online', (tester) async {
    offline.value = true;
    await show(tester);

    expect(
      find.text(
        "You're offline. Rating history loads once you're back online.",
      ),
      findsOneWidget,
    );
    verifyZeroInteractions(corrections);

    offline.value = false;
    await tester.pumpAndSettle();

    expect(find.byKey(RatingHistoryScreen.rowKey('march')), findsOneWidget);
  });

  testWidgets('a read that fails says so, and its retry reads again', (
    tester,
  ) async {
    when(() => corrections.changesOf('gc_1')).thenThrow(
      const GameCollectionRemoteTransientException('down'),
    );
    await show(tester);
    expect(find.text("Couldn't load rating history."), findsOneWidget);

    when(
      () => corrections.changesOf('gc_1'),
    ).thenAnswer((_) async => [_march]);
    await tap(tester, find.byKey(RatingHistoryScreen.retryKey));

    expect(find.text("Couldn't load rating history."), findsNothing);
    expect(find.byKey(RatingHistoryScreen.rowKey('march')), findsOneWidget);
  });

  testWidgets('a read refused with the entry gone says so, with a way to '
      'try again', (tester) async {
    when(() => corrections.changesOf('gc_1')).thenThrow(
      const GameCollectionNotFoundException('gone', statusCode: 404),
    );
    await show(tester);

    expect(
      find.text('The server no longer has this game in your collection.'),
      findsOneWidget,
    );
    expect(find.text("Couldn't load rating history."), findsNothing);
    expect(find.byKey(RatingHistoryScreen.retryKey), findsOneWidget);
  });

  testWidgets('no changes says how one is kept', (tester) async {
    when(() => corrections.changesOf('gc_1')).thenAnswer((_) async => []);
    await show(tester);

    expect(
      find.text(
        'No changes yet. Each time your rating changes, the change is kept '
        'here.',
      ),
      findsOneWidget,
    );
  });

  group('taking back', () {
    testWidgets('Dismiss, while another write keeps every write button '
        "unavailable, hands the focus to its change's Earlier versions", (
      tester,
    ) async {
      final other = Completer<RatingChange>();
      when(() => corrections.takeBack('gc_1', 'march')).thenAnswer(
        (_) async => _change(
          'march',
          occurredOn: PartialDate.month(2019, 3),
          takenBack: true,
        ),
      );
      when(
        () => corrections.takeBack('gc_1', 'cleared'),
      ).thenAnswer((_) => other.future);
      await show(tester);
      await tap(tester, find.byKey(RatingHistoryScreen.correctionKey('march')));
      expect(find.byKey(RatingHistoryScreen.outcomeKey), findsOneWidget);

      await tap(
        tester,
        find.byKey(RatingHistoryScreen.correctionKey('cleared')),
      );
      final dismiss = find.byKey(RatingHistoryScreen.outcomeDismissKey);
      expect(dismiss, findsOneWidget);
      await tap(tester, dismiss);

      expect(
        nodeOfButton(
          tester,
          RatingHistoryScreen.versionsKey('march'),
        ).hasPrimaryFocus,
        isTrue,
      );
      other.complete(_change('cleared', takenBack: true));
      await tester.pumpAndSettle();
    });

    testWidgets('says it landed, keeps the focus on the button, which turns '
        'into its undo, and Dismiss hands the focus back there', (
      tester,
    ) async {
      when(() => corrections.takeBack('gc_1', 'march')).thenAnswer(
        (_) async => _change(
          'march',
          occurredOn: PartialDate.month(2019, 3),
          takenBack: true,
        ),
      );
      await show(tester);
      final button = find.byKey(RatingHistoryScreen.correctionKey('march'));
      await tester.ensureVisible(button);
      nodeOfButton(
        tester,
        RatingHistoryScreen.correctionKey('march'),
      ).requestFocus();
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(outcome(tester), 'Taken back. This change no longer counts.');
      expect(inRow('march', find.text('Undo taking it back')), findsOneWidget);
      expect(
        tester
            .widget<ButtonStyleButton>(
              find.byKey(RatingHistoryScreen.editKey('march')),
            )
            .onPressed,
        isNull,
      );
      expect(
        nodeOfButton(
          tester,
          RatingHistoryScreen.correctionKey('march'),
        ).hasPrimaryFocus,
        isTrue,
      );

      await tap(tester, find.byKey(RatingHistoryScreen.outcomeDismissKey));
      expect(find.byKey(RatingHistoryScreen.outcomeKey), findsNothing);
      expect(
        nodeOfButton(
          tester,
          RatingHistoryScreen.correctionKey('march'),
        ).hasPrimaryFocus,
        isTrue,
      );
    });

    testWidgets('two presses send one request, and the rest wait, saying '
        'why', (tester) async {
      final semantics = tester.ensureSemantics();
      final answer = Completer<RatingChange>();
      when(
        () => corrections.takeBack('gc_1', 'march'),
      ).thenAnswer((_) => answer.future);
      await show(tester);

      final button = find.byKey(RatingHistoryScreen.correctionKey('march'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pump();
      await tester.tap(button);
      await tester.pump();

      expect(inRow('march', find.text('Taking it back…')), findsOneWidget);
      final edit = nodeOf(
        tester,
        find.byKey(RatingHistoryScreen.editKey('cleared')),
      );
      expect(edit.hint, _busy);
      expect(edit.flagsCollection.isEnabled, Tristate.isFalse);

      answer.complete(_change('march', takenBack: true));
      await tester.pumpAndSettle();
      verify(() => corrections.takeBack('gc_1', 'march')).called(1);
      semantics.dispose();
    });
  });

  group("each code's message", () {
    for (final (error, message) in [
      (
        const GameCollectionRemotePermanentException(
          'gone',
          statusCode: 404,
          code: CollectionErrorCode.ratingChangeNotFound,
        ),
        'That change was taken back, or is no longer there.',
      ),
      (
        const GameCollectionNotFoundException('gone', statusCode: 404),
        'The server no longer has this game in your collection.',
      ),
      (
        const GameCollectionRemotePermanentException('no', statusCode: 403),
        "You aren't allowed to make this change.",
      ),
      (
        const GameCollectionRemotePermanentException('bad', statusCode: 400),
        "The server didn't take this change.",
      ),
      (
        const GameCollectionRemoteTransientException('lost'),
        "Couldn't confirm the change. Check your connection and try again.",
      ),
    ]) {
      testWidgets('${error.runtimeType} ${error.statusCode}', (tester) async {
        when(() => corrections.undoTakeBack('gc_1', 'never')).thenThrow(error);
        await show(tester);

        await tap(
          tester,
          find.byKey(RatingHistoryScreen.correctionKey('never')),
        );

        expect(outcome(tester), message);
      });
    }

    testWidgets('COLLECTION_RATING_CHANGE_NOT_FOUND reads the list again', (
      tester,
    ) async {
      when(() => corrections.takeBack('gc_1', 'march')).thenThrow(
        const GameCollectionRemotePermanentException(
          'gone',
          statusCode: 404,
          code: CollectionErrorCode.ratingChangeNotFound,
        ),
      );
      await show(tester);
      when(
        () => corrections.changesOf('gc_1'),
      ).thenAnswer((_) async => [_undated, _cleared]);

      await tap(tester, find.byKey(RatingHistoryScreen.correctionKey('march')));

      verify(() => corrections.changesOf('gc_1')).called(2);
      expect(find.byKey(RatingHistoryScreen.rowKey('march')), findsNothing);
      expect(find.byKey(RatingHistoryScreen.rowKey('cleared')), findsOneWidget);
    });

    testWidgets('a version that is gone says so, and its list is read '
        'again', (tester) async {
      when(() => corrections.versionsOf('gc_1', 'march')).thenAnswer(
        (_) async => [RatingRevision(id: 'rr_1', createdAt: _at, rating: 6)],
      );
      when(() => corrections.restore('gc_1', 'march', 'rr_1')).thenThrow(
        const GameCollectionRemotePermanentException(
          'gone',
          statusCode: 404,
          code: CollectionErrorCode.revisionNotFound,
        ),
      );
      await show(tester);
      await tap(tester, find.byKey(RatingHistoryScreen.versionsKey('march')));
      when(
        () => corrections.versionsOf('gc_1', 'march'),
      ).thenAnswer((_) async => []);

      await tap(tester, find.byKey(RatingHistoryScreen.restoreKey('rr_1')));

      expect(
        outcome(tester),
        'That version is no longer there.',
      );
      expect(find.byKey(RatingHistoryScreen.versionKey('rr_1')), findsNothing);
      expect(
        find.text(
          'No earlier versions. Each correction of this change keeps what it '
          'said before here.',
        ),
        findsOneWidget,
      );
    });
  });

  group('the focus, where a write finds the change taken back elsewhere', () {
    final takenBack = _change(
      'march',
      occurredOn: PartialDate.month(2019, 3),
      takenBack: true,
    );
    const gone = GameCollectionRemotePermanentException(
      'gone',
      statusCode: 404,
      code: CollectionErrorCode.ratingChangeNotFound,
    );

    /// Whether the keyboard focus is on [key] or inside it.
    bool focusIn(WidgetTester tester, Key key) {
      final primary = FocusManager.instance.primaryFocus?.context;
      if (primary == null) return false;
      var found = primary.widget.key == key;
      primary.visitAncestorElements((element) {
        found = found || element.widget.key == key;
        return !found;
      });
      return found;
    }

    testWidgets("stays on a version's restore, which stays, unavailable", (
      tester,
    ) async {
      when(() => corrections.versionsOf('gc_1', 'march')).thenAnswer(
        (_) async => [RatingRevision(id: 'rr_1', createdAt: _at, rating: 6)],
      );
      when(
        () => corrections.restore('gc_1', 'march', 'rr_1'),
      ).thenThrow(gone);
      await show(tester);
      await tap(tester, find.byKey(RatingHistoryScreen.versionsKey('march')));
      nodeOfButton(
        tester,
        RatingHistoryScreen.restoreKey('rr_1'),
      ).requestFocus();
      await tester.pumpAndSettle();
      when(
        () => corrections.changesOf('gc_1'),
      ).thenAnswer((_) async => [_undated, takenBack]);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(
        outcome(tester),
        'That change was taken back, or is no longer there.',
      );
      expect(
        find.byKey(RatingHistoryScreen.versionKey('rr_1')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<ButtonStyleButton>(
              find.byKey(RatingHistoryScreen.restoreKey('rr_1')),
            )
            .onPressed,
        isNull,
      );
      expect(focusIn(tester, RatingHistoryScreen.versionKey('rr_1')), isTrue);
    });

    testWidgets("stays in the change's row as its correction's sheet closes", (
      tester,
    ) async {
      when(
        () => corrections.edit('gc_1', 'march', rating: 9),
      ).thenThrow(gone);
      await show(tester);
      final edit = find.byKey(RatingHistoryScreen.editKey('march'));
      await tester.ensureVisible(edit);
      nodeOfButton(tester, RatingHistoryScreen.editKey('march')).requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await tap(tester, find.byKey(RatingChangeSheetKeys.rating));
      await tap(
        tester,
        find.descendant(
          of: find.byType(MenuItemButton),
          matching: find.text('9 out of 10'),
        ),
      );
      when(
        () => corrections.changesOf('gc_1'),
      ).thenAnswer((_) async => [_undated, takenBack]);

      await tap(tester, find.byKey(RatingChangeSheetKeys.submit));

      expect(find.byKey(RatingChangeSheetKeys.sheet), findsNothing);
      expect(inRow('march', find.text('Undo taking it back')), findsOneWidget);
      expect(
        nodeOfButton(
          tester,
          RatingHistoryScreen.correctionKey('march'),
        ).hasPrimaryFocus,
        isTrue,
      );
    });
  });

  testWidgets("a correction's sheet closed before the history is read again "
      'hands the focus on once the read lands, where it takes the Edit away', (
    tester,
  ) async {
    final takenBack = _change(
      'march',
      occurredOn: PartialDate.month(2019, 3),
      takenBack: true,
    );
    when(() => corrections.edit('gc_1', 'march', rating: 9)).thenThrow(
      const GameCollectionRemotePermanentException(
        'gone',
        statusCode: 404,
        code: CollectionErrorCode.ratingChangeNotFound,
      ),
    );
    await show(tester);
    final edit = find.byKey(RatingHistoryScreen.editKey('march'));
    await tester.ensureVisible(edit);
    nodeOfButton(tester, RatingHistoryScreen.editKey('march')).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(RatingChangeSheetKeys.rating));
    await tap(
      tester,
      find.descendant(
        of: find.byType(MenuItemButton),
        matching: find.text('9 out of 10'),
      ),
    );
    final reread = Completer<List<RatingChange>>();
    when(() => corrections.changesOf('gc_1')).thenAnswer((_) => reread.future);

    await tester.tap(find.byKey(RatingChangeSheetKeys.submit));
    // The read again shows a spinner, which never settles.
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byKey(RatingChangeSheetKeys.sheet), findsNothing);
    expect(
      nodeOfButton(
        tester,
        RatingHistoryScreen.editKey('march'),
      ).hasPrimaryFocus,
      isTrue,
    );

    reread.complete([_undated, takenBack]);
    await tester.pumpAndSettle();

    expect(inRow('march', find.text('Undo taking it back')), findsOneWidget);
    expect(
      nodeOfButton(
        tester,
        RatingHistoryScreen.correctionKey('march'),
      ).hasPrimaryFocus,
      isTrue,
    );
  });

  testWidgets("a correction's sheet closed before the history is read again "
      'leaves the focus where the user moved it meanwhile', (tester) async {
    final takenBack = _change(
      'march',
      occurredOn: PartialDate.month(2019, 3),
      takenBack: true,
    );
    when(() => corrections.edit('gc_1', 'march', rating: 9)).thenThrow(
      const GameCollectionRemotePermanentException(
        'gone',
        statusCode: 404,
        code: CollectionErrorCode.ratingChangeNotFound,
      ),
    );
    await show(tester);
    final edit = find.byKey(RatingHistoryScreen.editKey('march'));
    await tester.ensureVisible(edit);
    nodeOfButton(tester, RatingHistoryScreen.editKey('march')).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(RatingChangeSheetKeys.rating));
    await tap(
      tester,
      find.descendant(
        of: find.byType(MenuItemButton),
        matching: find.text('9 out of 10'),
      ),
    );
    final reread = Completer<List<RatingChange>>();
    when(() => corrections.changesOf('gc_1')).thenAnswer((_) => reread.future);
    await tester.tap(find.byKey(RatingChangeSheetKeys.submit));
    // The read again shows a spinner, which never settles.
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byKey(RatingChangeSheetKeys.sheet), findsNothing);

    // Another row's control, chosen while the read is out.
    final chosen = nodeOfButton(
      tester,
      RatingHistoryScreen.versionsKey('undated'),
    )..requestFocus();
    await tester.pump();
    expect(chosen.hasPrimaryFocus, isTrue);

    reread.complete([_undated, takenBack]);
    await tester.pumpAndSettle();

    expect(inRow('march', find.text('Undo taking it back')), findsOneWidget);
    expect(chosen.hasPrimaryFocus, isTrue);
  });

  group('earlier versions', () {
    setUp(() {
      when(() => corrections.versionsOf('gc_1', 'march')).thenAnswer(
        (_) async => [
          RatingRevision(
            id: 'rr_2',
            createdAt: _at,
            occurredOn: PartialDate.year(2018),
          ),
          RatingRevision(
            id: 'rr_1',
            createdAt: _at,
            rating: 6,
            occurredOn: PartialDate.month(2018, 11),
          ),
        ],
      );
    });

    testWidgets('are read when shown, under their change, each with its '
        'restore, and say whether they are shown', (tester) async {
      final semantics = tester.ensureSemantics();
      await show(tester);
      final toggle = find.byKey(RatingHistoryScreen.versionsKey('march'));
      expect(
        nodeOf(tester, toggle).flagsCollection.isExpanded,
        Tristate.isFalse,
      );
      verifyNever(() => corrections.versionsOf(any(), any()));

      await tap(tester, toggle);

      expect(
        nodeOf(tester, toggle).flagsCollection.isExpanded,
        Tristate.isTrue,
      );
      // Numbered from the oldest, as the changes are, and listed newest
      // first.
      expect(
        find.semantics.byLabel('Version 2 of 2, Rating cleared, 2018'),
        findsOne,
      );
      expect(
        find.semantics.byLabel('Version 1 of 2, 6 out of 10, November 2018'),
        findsOne,
      );
      expect(
        find.descendant(
          of: find.byKey(RatingHistoryScreen.restoreKey('rr_1')),
          matching: find.text('Restore version 1'),
        ),
        findsOneWidget,
      );
      final march = tester.getTopLeft(
        find.byKey(RatingHistoryScreen.rowKey('march')),
      );
      final newest = tester.getTopLeft(
        find.byKey(RatingHistoryScreen.versionKey('rr_2')),
      );
      final version = tester.getTopLeft(
        find.byKey(RatingHistoryScreen.versionKey('rr_1')),
      );
      final never = tester.getTopLeft(
        find.byKey(RatingHistoryScreen.rowKey('never')),
      );
      expect(newest.dy, lessThan(version.dy));
      expect(version.dy, inExclusiveRange(march.dy, never.dy));
      expect(version.dx, greaterThan(march.dx));

      await tap(tester, toggle);
      expect(find.byKey(RatingHistoryScreen.versionKey('rr_1')), findsNothing);
      semantics.dispose();
    });

    testWidgets('a restore says it landed, and Dismiss hands the focus back '
        'to it', (tester) async {
      when(
        () => corrections.restore('gc_1', 'march', 'rr_1'),
      ).thenAnswer((_) async => _change('march', rating: 6));
      await show(tester);
      await tap(tester, find.byKey(RatingHistoryScreen.versionsKey('march')));
      // As the server lists it once the restore has landed.
      when(() => corrections.changesOf('gc_1')).thenAnswer(
        (_) async => [
          _change('march', rating: 6, occurredOn: PartialDate.month(2019, 3)),
        ],
      );

      await tap(tester, find.byKey(RatingHistoryScreen.restoreKey('rr_1')));
      expect(outcome(tester), 'Version restored.');
      expect(inRow('march', find.text('6 out of 10')), findsOneWidget);

      await tap(tester, find.byKey(RatingHistoryScreen.outcomeDismissKey));
      expect(
        nodeOfButton(
          tester,
          RatingHistoryScreen.restoreKey('rr_1'),
        ).hasPrimaryFocus,
        isTrue,
      );
    });

    testWidgets('a restore keeps its focus in view as the version it kept '
        'pushes it down the page', (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(800, 600);
      addTearDown(tester.view.reset);
      when(
        () => corrections.restore('gc_1', 'march', 'rr_1'),
      ).thenAnswer((_) async => _march);
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      final toggle = find.byKey(RatingHistoryScreen.versionsKey('march'));
      await tester.scrollUntilVisible(
        toggle,
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tap(tester, toggle);
      final restore = find.byKey(RatingHistoryScreen.restoreKey('rr_1'));
      // At the foot of the view, from the keyboard.
      await Scrollable.ensureVisible(tester.element(restore), alignment: 1);
      await tester.pumpAndSettle();
      nodeOfButton(
        tester,
        RatingHistoryScreen.restoreKey('rr_1'),
      ).requestFocus();
      await tester.pumpAndSettle();
      when(() => corrections.versionsOf('gc_1', 'march')).thenAnswer(
        (_) async => [
          RatingRevision(id: 'rr_3', createdAt: _at, rating: 7),
          RatingRevision(
            id: 'rr_2',
            createdAt: _at,
            occurredOn: PartialDate.year(2018),
          ),
          RatingRevision(
            id: 'rr_1',
            createdAt: _at,
            rating: 6,
            occurredOn: PartialDate.month(2018, 11),
          ),
        ],
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(find.byKey(RatingHistoryScreen.versionKey('rr_3')), findsOne);
      final kept = find.byKey(
        RatingHistoryScreen.restoreKey('rr_1'),
        skipOffstage: false,
      );
      final view = tester.getRect(find.byType(Scrollable).first);
      // The button as drawn, as Tab shows it: its tap target's padding
      // aside.
      final shown = tester.getRect(
        find.descendant(
          of: kept,
          matching: find.byType(InkWell, skipOffstage: false),
          skipOffstage: false,
        ),
      );
      expect(shown.top, greaterThanOrEqualTo(view.top));
      expect(shown.bottom, lessThanOrEqualTo(view.bottom));
      expect(
        tester.widget<ButtonStyleButton>(kept).focusNode!.hasPrimaryFocus,
        isTrue,
      );
    });

    testWidgets('offline, the reason shows once under Add and once a row, '
        'and each control has it as its hint', (tester) async {
      final semantics = tester.ensureSemantics();
      await show(tester);
      await tap(tester, find.byKey(RatingHistoryScreen.versionsKey('march')));

      offline.value = true;
      await tester.pumpAndSettle();

      // Add, the four changes and the two versions shown.
      expect(find.text(_offlineReason), findsNWidgets(7));
      for (final id in ['undated', 'cleared', 'march', 'never']) {
        expect(inRow(id, find.text(_offlineReason)), findsOneWidget);
      }
      for (final id in ['rr_1', 'rr_2']) {
        expect(
          find.descendant(
            of: find.byKey(RatingHistoryScreen.versionKey(id)),
            matching: find.text(_offlineReason),
          ),
          findsOneWidget,
        );
      }
      for (final key in [
        RatingHistoryScreen.addKey,
        RatingHistoryScreen.editKey('march'),
        RatingHistoryScreen.correctionKey('march'),
        RatingHistoryScreen.restoreKey('rr_1'),
      ]) {
        final node = nodeOf(tester, find.byKey(key));
        expect(node.hint, _offlineReason);
        expect(node.flagsCollection.isEnabled, Tristate.isFalse);
      }
      semantics.dispose();
    });
  });

  group('the sheet', () {
    testWidgets('Add opens it, and what it adds is said at the foot', (
      tester,
    ) async {
      when(
        () => corrections.add(
          'gc_1',
          rating: 3,
          occurredOn: PartialDate.year(2026),
          clientRequestId: 'key_1',
        ),
      ).thenAnswer(
        (_) async =>
            _change('added', rating: 3, occurredOn: PartialDate.year(2026)),
      );
      await show(tester);

      await tap(tester, find.byKey(RatingHistoryScreen.addKey));
      expect(find.text('Add an earlier rating'), findsNWidgets(2));
      await tap(tester, find.byKey(RatingChangeSheetKeys.rating));
      await tap(
        tester,
        find.descendant(
          of: find.byType(MenuItemButton),
          matching: find.text('3 out of 10'),
        ),
      );
      final added = _change(
        'added',
        rating: 3,
        occurredOn: PartialDate.year(2026),
      );
      when(
        () => corrections.changesOf('gc_1'),
      ).thenAnswer((_) async => [_undated, _cleared, _march, _never, added]);
      await tap(tester, find.byKey(RatingChangeSheetKeys.submit));

      expect(find.byKey(RatingChangeSheetKeys.sheet), findsNothing);
      expect(outcome(tester), 'Earlier rating added.');
      expect(inRow('added', find.text('3 out of 10')), findsOneWidget);
    });

    testWidgets('Edit opens it on the change', (tester) async {
      await show(tester);

      await tap(tester, find.byKey(RatingHistoryScreen.editKey('march')));

      expect(find.text('Correct this change'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(RatingChangeSheetKeys.sheet),
          matching: find.text('7 out of 10'),
        ),
        findsOneWidget,
      );
    });

    testWidgets("a correction's lost answer, its sheet dismissed, is said "
        'at the foot', (tester) async {
      final answer = Completer<RatingChange>();
      when(
        () => corrections.edit(
          'gc_1',
          'march',
          rating: 9,
        ),
      ).thenAnswer((_) => answer.future);
      await show(tester);
      await tap(tester, find.byKey(RatingHistoryScreen.editKey('march')));
      await tap(tester, find.byKey(RatingChangeSheetKeys.rating));
      await tap(
        tester,
        find.descendant(
          of: find.byType(MenuItemButton),
          matching: find.text('9 out of 10'),
        ),
      );
      // The spinner it shows meanwhile never settles.
      await tester.tap(find.byKey(RatingChangeSheetKeys.submit));
      await tester.pump();
      Navigator.of(tester.element(find.byKey(RatingChangeSheetKeys.sheet)))
          .pop();
      await tester.pumpAndSettle();
      expect(inRow('march', find.text('Saving…')), findsOneWidget);

      answer.completeError(
        const GameCollectionRemoteTransientException('lost'),
      );
      await tester.pumpAndSettle();
      expect(inRow('march', find.text('Edit')), findsOneWidget);

      expect(
        outcome(tester),
        "Couldn't confirm the change. Check your connection and try again.",
      );
    });
  });

  testWidgets('rows are built as they come into view', (tester) async {
    when(() => corrections.changesOf('gc_1')).thenAnswer(
      (_) async => [
        for (var i = 0; i < 300; i++) _change('c$i', rating: i % 10 + 1),
      ],
    );
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.byKey(RatingHistoryScreen.rowKey('c0')), findsOneWidget);
    expect(
      find.byKey(RatingHistoryScreen.rowKey('c299'), skipOffstage: false),
      findsNothing,
    );
  });

  group('accessibility audit', () {
    void auditPage(
      String description, {
      Future<void> Function()? arrange,
      Future<void> Function(WidgetTester tester)? then,
    }) {
      Future<void> pump(WidgetTester tester, ThemeData theme) async {
        await arrange?.call();
        await tester.pumpWidget(app(theme: theme));
        await tester.pumpAndSettle();
        await then?.call(tester);
      }

      auditScreen('RatingHistoryScreen, $description', pump: pump);
    }

    auditPage('changes');
    auditPage(
      'a change taken back, with what it said',
      arrange: () async {
        when(
          () => corrections.changesOf('gc_1'),
        ).thenAnswer((_) async => [_never]);
      },
    );
    auditPage(
      'earlier versions shown, after a restore',
      arrange: () async {
        when(() => corrections.changesOf('gc_1'))
            .thenAnswer((_) async => [_march]);
        when(() => corrections.versionsOf('gc_1', 'march')).thenAnswer(
          (_) async => [RatingRevision(id: 'rr_1', createdAt: _at, rating: 6)],
        );
        when(
          () => corrections.restore('gc_1', 'march', 'rr_1'),
        ).thenAnswer((_) async => _march);
      },
      then: (tester) async {
        for (final key in [
          RatingHistoryScreen.versionsKey('march'),
          RatingHistoryScreen.restoreKey('rr_1'),
        ]) {
          await tester.ensureVisible(find.byKey(key));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(key));
          await tester.pumpAndSettle();
        }
      },
    );
    auditPage(
      'a refusal at the foot',
      arrange: () async {
        when(() => corrections.changesOf('gc_1'))
            .thenAnswer((_) async => [_march]);
        when(() => corrections.takeBack('gc_1', 'march')).thenThrow(
          const GameCollectionRemotePermanentException('no', statusCode: 403),
        );
      },
      then: (tester) async {
        final button = find.byKey(RatingHistoryScreen.correctionKey('march'));
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pumpAndSettle();
      },
    );
    auditPage(
      'not synced',
      arrange: () async => when(
        () => repository.watchCollectionListItem('gc_1'),
      ).thenAnswer((_) => Stream.value(listItem('gc_1', isLocalOnly: true))),
    );
    auditPage(
      'none',
      arrange: () async {
        when(() => corrections.changesOf('gc_1')).thenAnswer((_) async => []);
      },
    );
    auditPage(
      'failed',
      arrange: () async => when(() => corrections.changesOf('gc_1')).thenThrow(
        const GameCollectionRemoteTransientException('down'),
      ),
    );
    auditPage('offline', arrange: () async => offline.value = true);
  });
}
