import 'dart:async';

import 'package:bge_test_support/session.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:di/di.dart' show LocalClockService;
import 'package:drift_storage/drift_storage.dart';
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/copies_section.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/list_items.dart';

class _MockSyncOperationSender extends Mock implements SyncOperationSender {}

const _userId = 'user-abc';
const _note = 'Copy details appear once your collection has refreshed.';
const _add = 'Add a copy';

/// Everything the section never says: the price, the value, where the copy
/// came from and the note.
const _private = CollectionCopy(
  id: 'private',
  acquiredFrom: 'A flea market',
  pricePaid: Money(amount: 4999, currency: 'USD'),
  currentValue: Money(amount: 12000, currency: 'USD'),
  note: 'Missing the bird feeder',
);

CollectionCopy _copy(
  String id, {
  String? edition,
  int? year,
  GameCondition? condition,
  PartialDate? acquiredOn,
  bool isLocalOnly = false,
}) => CollectionCopy(
  id: id,
  release: edition == null && year == null
      ? null
      : CopyRelease(id: 'r-$id', editionName: edition, releaseYear: year),
  condition: condition,
  acquiredOn: acquiredOn,
  isLocalOnly: isLocalOnly,
);

final CollectionCopy _everything = _copy(
  'everything',
  edition: 'Deluxe Edition',
  year: 2019,
  condition: GameCondition.veryGood,
  acquiredOn: PartialDate.day(2020, 3, 2),
);

/// Pins the copies section of a collection entry's page (#1134, #404): what
/// each row shows and says, the line for copies not cached yet, the rows'
/// presses and their hold, and their focus as copies come and move.
void main() {
  setUpAll(
    () => registerFallbackValue(
      const RemoveFromCollectionOperation(collectionId: 'fallback'),
    ),
  );

  late List<String> opened;
  late int added;

  setUp(() {
    opened = [];
    added = 0;
  });

  Widget app(Widget body, {ThemeData? theme, Locale? locale}) => MaterialApp(
    theme: theme ?? BgeTheme.light(),
    locale: locale,
    localizationsDelegates: GameCollectionLocalizations.localizationsDelegates,
    supportedLocales: [
      ...GameCollectionLocalizations.supportedLocales,
      ?locale,
    ],
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: body,
      ),
    ),
  );

  /// The section over [copies], each under its own id. [quantity] is what the
  /// entry says it owns: as many as are held, unless given.
  Widget section(
    List<CollectionCopy>? copies, {
    int? quantity,
    GameMedium medium = GameMedium.physical,
    bool held = false,
    bool opens = true,
    bool adds = true,
  }) => CopiesSection(
    entry: listItem(
      'gc_1',
      medium: medium,
      quantity: quantity ?? copies?.length ?? 1,
    ).entry,
    copies: copies == null
        ? null
        : [for (final copy in copies) CollectionEntryCopy(copy)],
    held: held,
    onOpenCopy: opens ? (_, copyId) => opened.add(copyId) : null,
    onAddCopy: adds ? (_) => added++ : null,
  );

  /// The one row drawn, or the one at [index].
  Finder row([int index = 0]) => find.byType(BgeOutlinedRow).at(index);

  /// Every line drawn in the row at [index], top to bottom.
  List<String?> linesOf(WidgetTester tester, [int index = 0]) => [
    for (final text in tester.widgetList<Text>(
      find.descendant(of: row(index), matching: find.byType(Text)),
    ))
      text.data,
  ];

  /// The row at [index]'s one node.
  SemanticsNode nodeOf(WidgetTester tester, [int index = 0]) =>
      tester.getSemantics(
        find.descendant(of: row(index), matching: find.byType(ListTile)),
      );

  FocusNode focusOf(WidgetTester tester, String text) =>
      Focus.of(tester.element(find.text(text)));

  group('a row shows', () {
    for (final (name, copy, medium, lines) in [
      (
        'the edition and its year, the condition and the date',
        _everything,
        GameMedium.physical,
        ['Deluxe Edition (2019)', 'Very good · Acquired Mar 2, 2020'],
      ),
      (
        'an edition with no year',
        _copy('c', edition: 'Deluxe Edition'),
        GameMedium.physical,
        ['Deluxe Edition'],
      ),
      (
        'a year with no edition name',
        _copy('c', year: 2019),
        GameMedium.physical,
        ['2019 edition'],
      ),
      (
        'a blank edition name as none',
        _copy('c', edition: '  ', year: 2019),
        GameMedium.physical,
        ['2019 edition'],
      ),
      (
        'its number where nothing is known',
        _copy('c'),
        GameMedium.physical,
        ['Copy 1'],
      ),
      (
        'its number where the release says nothing',
        const CollectionCopy(
          id: 'c',
          release: CopyRelease(id: 'r'),
        ),
        GameMedium.physical,
        ['Copy 1'],
      ),
      (
        'a month as it is known',
        _copy('c', acquiredOn: PartialDate.month(2019, 3)),
        GameMedium.physical,
        ['Copy 1', 'Acquired March 2019'],
      ),
      (
        'a year as it is known',
        _copy('c', acquiredOn: PartialDate.year(2019)),
        GameMedium.physical,
        ['Copy 1', 'Acquired 2019'],
      ),
      (
        'no condition where the entry is digital',
        _everything,
        GameMedium.digital,
        ['Deluxe Edition (2019)', 'Acquired Mar 2, 2020'],
      ),
      (
        'a copy the server has yet to get as such',
        _copy('c', isLocalOnly: true),
        GameMedium.physical,
        ['Copy 1', 'Not yet synced'],
      ),
      (
        'nothing of the price, the value, where from or the note',
        _private,
        GameMedium.physical,
        ['Copy 1'],
      ),
    ]) {
      testWidgets(name, (tester) async {
        await tester.pumpWidget(app(section([copy], medium: medium)));

        expect(linesOf(tester), lines);
      });
    }

    for (final (condition, words) in const [
      (GameCondition.brandNew, 'New'),
      (GameCondition.likeNew, 'Like new'),
      (GameCondition.veryGood, 'Very good'),
      (GameCondition.good, 'Good'),
      (GameCondition.acceptable, 'Acceptable'),
      (GameCondition.poor, 'Poor'),
    ]) {
      testWidgets('the condition ${condition.name} as "$words"', (
        tester,
      ) async {
        await tester.pumpWidget(
          app(section([_copy('c', condition: condition)])),
        );

        expect(linesOf(tester), ['Copy 1', words]);
      });
    }

    Widget stuck(Set<String> recordIds, List<CollectionCopy> copies) => app(
      BgeSyncStatusScope(
        waiting: 1,
        stuck: 1,
        stuckRecordIds: recordIds,
        child: section(copies),
      ),
    );

    testWidgets('a copy that only waits as such while another change to its '
        'entry is stuck', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        stuck(const {'gc_1'}, [_copy('a'), _copy('b', isLocalOnly: true)]),
      );

      expect(linesOf(tester), ['Copy 1']);
      expect(linesOf(tester, 1), ['Copy 2', 'Not yet synced']);
      expect(nodeOf(tester, 1).label, 'Copy 2 of 2, Not yet synced');
      semantics.dispose();
    });

    // A stuck add names its entry and the copy it makes.
    testWidgets('the copy of a stuck add as such, and of two adds only that '
        'one', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        stuck(
          const {'gc_1', 'b'},
          [_copy('a', isLocalOnly: true), _copy('b', isLocalOnly: true)],
        ),
      );

      expect(linesOf(tester), ['Copy 1', 'Not yet synced']);
      expect(linesOf(tester, 1), ['Copy 2', "Couldn't sync"]);
      expect(nodeOf(tester, 1).label, "Copy 2 of 2, Couldn't sync");
      semantics.dispose();
    });
  });

  group('the heading', () {
    testWidgets('counts the copies, as a heading', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(app(section([_copy('a'), _copy('b')])));

      expect(
        tester.getSemantics(find.text('Copies (2)')),
        isSemantics(label: 'Copies (2)', isHeader: true),
      );
      semantics.dispose();
    });

    // The entry and its copies are two reads, so a new copy can be listed
    // just before it is counted.
    testWidgets('never counts fewer than are listed', (tester) async {
      await tester.pumpWidget(
        app(section([_copy('a'), _copy('b')], quantity: 1)),
      );

      expect(find.text('Copies (2)'), findsOneWidget);
      expect(find.text(_note), findsNothing);
    });
  });

  group('a row kept though its copy has gone', () {
    Future<void> showKept(
      WidgetTester tester, {
      required int quantity,
      required List<CollectionEntryCopy> copies,
    }) => tester.pumpWidget(
      app(
        CopiesSection(
          entry: listItem('gc_1', quantity: quantity).entry,
          copies: copies,
          held: false,
        ),
      ),
    );

    for (final (quantity, owned, notCached) in [
      (1, 2, false),
      (2, 3, true),
      // Listed before it is counted.
      (0, 2, false),
    ]) {
      testWidgets('is one more than the $quantity the entry counts', (
        tester,
      ) async {
        await showKept(
          tester,
          quantity: quantity,
          copies: [
            CollectionEntryCopy(_copy('a')),
            CollectionEntryCopy(_copy('b'), kept: true),
          ],
        );

        expect(find.text('Copies ($owned)'), findsOneWidget);
        expect(nodeOf(tester, 1).label, startsWith('Copy 2 of $owned'));
        expect(
          find.byKey(CopiesSection.notCachedKey),
          notCached ? findsOneWidget : findsNothing,
        );
      });
    }
  });

  group('copies not cached yet', () {
    testWidgets('are said where none is held', (tester) async {
      await tester.pumpWidget(app(section([], quantity: 2)));

      expect(find.text('Copies (2)'), findsOneWidget);
      expect(find.byType(BgeOutlinedRow), findsNothing);
      expect(find.text(_note), findsOneWidget);
    });

    testWidgets('are said under the ones that are held', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(app(section([_everything], quantity: 2)));

      expect(find.text('Copies (2)'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text(_note)).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(row()).dy),
      );
      // Its place is among the copies owned, as the heading counts them.
      expect(nodeOf(tester).label, startsWith('Copy 1 of 2, '));
      semantics.dispose();
    });

    testWidgets('are not said when every copy is held', (tester) async {
      await tester.pumpWidget(app(section([_copy('a'), _copy('b')])));

      expect(find.text(_note), findsNothing);
    });

    // Not read yet is not "not cached": a line that goes a frame later would
    // be noise.
    testWidgets('are not said before the copies have been read', (
      tester,
    ) async {
      await tester.pumpWidget(app(section(null, quantity: 2)));

      expect(find.text('Copies (2)'), findsOneWidget);
      expect(find.byType(BgeOutlinedRow), findsNothing);
      expect(find.text(_note), findsNothing);
    });
  });

  group('a row says', () {
    for (final (name, copy, label) in [
      (
        'its position and its facts, with the day written out',
        _everything,
        'Copy 1 of 1, Deluxe Edition (2019), Condition: Very good, '
            'Acquired March 2, 2020',
      ),
      (
        'a month as written',
        _copy('c', acquiredOn: PartialDate.month(2019, 3)),
        'Copy 1 of 1, Acquired March 2019',
      ),
      (
        'a year as written',
        _copy('c', acquiredOn: PartialDate.year(2019)),
        'Copy 1 of 1, Acquired 2019',
      ),
      ('its position alone where nothing is known', _copy('c'), 'Copy 1 of 1'),
      (
        'that it is not yet synced',
        _copy('c', year: 2019, isLocalOnly: true),
        'Copy 1 of 1, 2019 edition, Not yet synced',
      ),
      (
        'nothing of the price, the value, where from or the note',
        _private,
        'Copy 1 of 1',
      ),
    ]) {
      testWidgets(name, (tester) async {
        final semantics = tester.ensureSemantics();
        await tester.pumpWidget(app(section([copy])));

        expect(
          nodeOf(tester),
          isSemantics(
            label: label,
            isButton: true,
            hasEnabledState: true,
            isEnabled: true,
            isFocusable: true,
            hasTapAction: true,
          ),
        );
        // One node: none of its lines has one of its own.
        expect(nodeOf(tester).childrenCount, 0);
        semantics.dispose();
      });
    }

    testWidgets('a name of its own, alike as the copies may be', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        app(
          section([
            _copy('a', edition: 'Deluxe Edition'),
            _copy('b', edition: 'Deluxe Edition'),
            _copy('c'),
          ]),
        ),
      );

      expect(
        [for (var i = 0; i < 3; i++) nodeOf(tester, i).label],
        [
          'Copy 1 of 3, Deluxe Edition',
          'Copy 2 of 3, Deluxe Edition',
          'Copy 3 of 3',
        ],
      );
      semantics.dispose();
    });

    testWidgets('that it is content where it opens nothing', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(app(section([_copy('a')], opens: false)));

      expect(
        nodeOf(tester),
        isSemantics(
          label: 'Copy 1 of 1',
          isButton: false,
          hasEnabledState: false,
          isFocusable: false,
          hasTapAction: false,
        ),
      );
      semantics.dispose();
    });
  });

  group('a press', () {
    testWidgets('on a row opens its copy', (tester) async {
      await tester.pumpWidget(app(section([_copy('a'), _copy('b')])));

      await tester.tap(find.text('Copy 2'));

      expect(opened, ['b']);
    });

    testWidgets('from a screen reader or the keyboard opens it too', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(app(section([_copy('a'), _copy('b')])));

      tester.semantics.tap(find.semantics.byLabel('Copy 1 of 2'));
      focusOf(tester, 'Copy 2').requestFocus();
      await tester.pump();
      expect(nodeOf(tester, 1), isSemantics(isFocused: true));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);

      expect(opened, ['a', 'b']);
      semantics.dispose();
    });

    // The page it opens is there a frame later, to a router's push.
    testWidgets('on a row opens one copy, though it or another row is pressed '
        'again in the frame', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(app(section([_copy('a'), _copy('b')])));

      await tester.tap(find.text('Copy 1'));
      await tester.tap(find.text('Copy 1'));
      await tester.tap(find.text('Copy 2'));
      tester.semantics.tap(find.semantics.byLabel('Copy 2 of 2'));
      expect(opened, ['a']);
      semantics.dispose();
    });

    testWidgets('on a row that opened nothing opens it the next time', (
      tester,
    ) async {
      await tester.pumpWidget(app(section([_copy('a'), _copy('b')])));

      for (final text in ['Copy 1', 'Copy 1', 'Copy 2']) {
        await tester.tap(find.text(text));
        await tester.pump();
      }
      expect(opened, ['a', 'a', 'b']);
    });

    testWidgets('on a row that threw opens it the next time', (tester) async {
      await tester.pumpWidget(
        app(
          CopiesSection(
            entry: listItem('gc_1').entry,
            copies: [CollectionEntryCopy(_copy('a'))],
            held: false,
            onOpenCopy: (_, copyId) {
              opened.add(copyId);
              if (opened.length == 1) throw StateError('no such route');
            },
          ),
        ),
      );

      await tester.tap(find.text('Copy 1'));
      await tester.pump();
      expect(tester.takeException(), isStateError);
      await tester.tap(find.text('Copy 1'));
      expect(opened, ['a', 'a']);
    });

    testWidgets('on a row under a page opens nothing', (tester) async {
      await tester.pumpWidget(app(section([_copy('a')])));
      final open = tester.widget<ListTile>(find.byType(ListTile)).onTap!;
      Navigator.of(tester.element(find.byType(CopiesSection))).push(
        MaterialPageRoute<void>(builder: (_) => const SizedBox()),
      );
      await tester.pumpAndSettle();

      open();
      expect(opened, isEmpty);
    });

    testWidgets('on "Add a copy" adds one', (tester) async {
      await tester.pumpWidget(app(section([_copy('a')])));

      await tester.tap(find.text(_add));

      expect(added, 1);
    });

    testWidgets('on a row does nothing where nothing opens, and there is no '
        '"Add a copy" where nothing adds', (tester) async {
      await tester.pumpWidget(
        app(section([_copy('a')], opens: false, adds: false)),
      );

      await tester.tap(find.text('Copy 1'));
      await tester.pump();

      expect(find.text(_add), findsNothing);
      expect(opened, isEmpty);
      expect(focusOf(tester, 'Copy 1').hasPrimaryFocus, isFalse);
    });
  });

  group('held', () {
    testWidgets('a row and "Add a copy" read as disabled and do nothing', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(app(section([_everything], held: true)));

      await tester.tap(find.text('Deluxe Edition (2019)'));
      await tester.tap(find.text(_add));
      await tester.pump();

      expect(opened, isEmpty);
      expect(added, 0);
      final disabled = isSemantics(
        isButton: true,
        hasEnabledState: true,
        isEnabled: false,
        isFocusable: true,
        hasTapAction: false,
      );
      expect(nodeOf(tester), disabled);
      expect(nodeOf(tester).label, startsWith('Copy 1 of 1, Deluxe Edition'));
      expect(find.semantics.byLabel(_add).evaluate().single, disabled);
      semantics.dispose();
    });

    for (final text in ['Copy 1', _add]) {
      testWidgets('"$text" keeps the focus it had, and works again after', (
        tester,
      ) async {
        await tester.pumpWidget(app(section([_copy('a')])));
        final node = focusOf(tester, text)..requestFocus();
        await tester.pump();

        await tester.pumpWidget(app(section([_copy('a')], held: true)));
        await tester.pump();
        expect(node.hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        expect(opened, isEmpty);
        expect(added, 0);

        await tester.pumpWidget(app(section([_copy('a')])));
        await tester.pump();
        expect(node.hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        expect(opened.length + added, 1);
      });
    }
  });

  group('focus stays', () {
    testWidgets('on a row as a copy arrives above it', (tester) async {
      await tester.pumpWidget(app(section([_copy('b')], quantity: 2)));
      final node = focusOf(tester, 'Copy 1')..requestFocus();
      await tester.pump();

      await tester.pumpWidget(app(section([_copy('a'), _copy('b')])));
      await tester.pump();

      expect(node.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(opened, ['b']);
    });

    testWidgets('on "Add a copy" as rows and the line under them come and go', (
      tester,
    ) async {
      await tester.pumpWidget(app(section(null, quantity: 2)));
      final node = focusOf(tester, _add)..requestFocus();
      await tester.pump();

      for (final (copies, quantity) in [
        ([_copy('a')], 2),
        ([_copy('a'), _copy('b')], 2),
        ([_copy('b')], 1),
        (<CollectionCopy>[], 1),
      ]) {
        await tester.pumpWidget(app(section(copies, quantity: quantity)));
        await tester.pump();
        expect(node.hasPrimaryFocus, isTrue);
      }
    });

    testWidgets('on a row as its copy takes the id the server gave it', (
      tester,
    ) async {
      Widget under(CollectionCopy copy) => app(
        CopiesSection(
          entry: listItem('gc_1', quantity: 2).entry,
          copies: [
            CollectionEntryCopy(copy, rowId: 'local'),
            CollectionEntryCopy(_copy('a')),
          ],
          held: false,
          onOpenCopy: (_, copyId) => opened.add(copyId),
        ),
      );
      await tester.pumpWidget(under(_copy('local', isLocalOnly: true)));
      final node = focusOf(tester, 'Copy 1')..requestFocus();
      await tester.pump();

      await tester.pumpWidget(under(_copy('server')));
      await tester.pump();

      expect(node.hasPrimaryFocus, isTrue);
      // It opens the copy as it is now.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(opened, ['server']);
    });
  });

  group('focus on a row whose copy goes lands on', () {
    final a = _copy('a', edition: 'First');
    final b = _copy('b', edition: 'Second');
    final c = _copy('c', edition: 'Third');
    final d = _copy('d', edition: 'Fourth');

    for (final (name, before, on, after, quantity, lands) in [
      ('the row that takes its place', [a, b, c], 'Second', [a, c], 2, 'Third'),
      (
        'the one before, if it was last',
        [a, b, c],
        'Third',
        [a, b],
        2,
        'Second',
      ),
      (
        'the first still there after it',
        [a, b, c, d],
        'Second',
        [a, d],
        2,
        'Fourth',
      ),
      (
        'the nearest before it, with none after',
        [a, b, c, d],
        'Third',
        [a],
        1,
        'First',
      ),
      ('one that arrives as it goes', [a], 'First', [d], 1, 'Fourth'),
      (
        '"Add a copy", with no row left',
        [a],
        'First',
        <CollectionCopy>[],
        1,
        _add,
      ),
    ]) {
      testWidgets(name, (tester) async {
        await tester.pumpWidget(app(section(before)));
        focusOf(tester, on).requestFocus();
        await tester.pump();

        await tester.pumpWidget(app(section(after, quantity: quantity)));
        await tester.pumpAndSettle();

        expect(focusOf(tester, lands).hasPrimaryFocus, isTrue);
      });
    }

    testWidgets('nothing, with nothing left to take it', (tester) async {
      await tester.pumpWidget(app(section([a], adds: false)));
      focusOf(tester, 'First').requestFocus();
      await tester.pump();

      await tester.pumpWidget(
        app(section(const [], quantity: 1, adds: false)),
      );
      await tester.pumpAndSettle();

      expect(
        FocusManager.instance.primaryFocus,
        isA<FocusScopeNode>(),
      );
    });

    testWidgets('its place though the rows are held', (tester) async {
      await tester.pumpWidget(app(section([a, b], held: true)));
      focusOf(tester, 'First').requestFocus();
      await tester.pump();

      await tester.pumpWidget(app(section([b], held: true)));
      await tester.pumpAndSettle();

      expect(focusOf(tester, 'Second').hasPrimaryFocus, isTrue);
    });

    testWidgets('the row as its copy moves at the same time', (tester) async {
      Widget under(List<(CollectionCopy, String)> rows) => app(
        CopiesSection(
          entry: listItem('gc_1', quantity: rows.length).entry,
          copies: [
            for (final (copy, rowId) in rows)
              CollectionEntryCopy(copy, rowId: rowId),
          ],
          held: false,
          onOpenCopy: (_, copyId) => opened.add(copyId),
        ),
      );
      await tester.pumpWidget(
        under([
          (a, 'a'),
          (_copy('local', edition: 'Mine'), 'local'),
        ]),
      );
      focusOf(tester, 'First').requestFocus();
      await tester.pump();

      await tester.pumpWidget(
        under([(_copy('server', edition: 'Mine'), 'local')]),
      );
      await tester.pumpAndSettle();

      expect(focusOf(tester, 'Mine').hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(opened, ['server']);
    });

    testWidgets("nothing of the section's, where it is elsewhere", (
      tester,
    ) async {
      await tester.pumpWidget(app(section([a, b, c])));
      final node = focusOf(tester, 'Third')..requestFocus();
      await tester.pump();

      await tester.pumpWidget(app(section([c])));
      await tester.pumpAndSettle();

      expect(node.hasPrimaryFocus, isTrue);
    });

    testWidgets('nothing, where there was none', (tester) async {
      await tester.pumpWidget(app(section([a, b])));
      await tester.pumpWidget(app(section([b])));
      await tester.pumpAndSettle();

      expect(focusOf(tester, 'Second').hasPrimaryFocus, isFalse);
      expect(focusOf(tester, _add).hasPrimaryFocus, isFalse);
    });
  });

  // The whole page, from the rows drift stores to the focus on one of them.
  group('over the real repository', () {
    late ServerDatabase db;
    late GameCollectionRepositoryImpl collection;

    GameCollection entry({String id = 'gc-1', int quantity = 1}) =>
        GameCollection(
          id: id,
          userId: _userId,
          platformGameId: 'pg-1',
          medium: GameMedium.physical,
          quantity: quantity,
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        );

    CollectionCopy dated(String id, int year) =>
        CollectionCopy(id: id, createdAt: DateTime.utc(year));

    Future<void> arrange(WidgetTester tester) async {
      db = inMemoryServerDatabase();
      collection = GameCollectionRepositoryImpl(
        db: db,
        syncQueue: SyncQueueRepositoryImpl(
          db,
          const LocalClockService(),
          userId: _userId,
        ),
        currentUserId: _userId,
        clock: const LocalClockService(),
      );
      await tester.runAsync(
        () =>
            GameRepositoryImpl(db, userId: _userId).cachePlatformGameSummaries(
              const [
                PlatformGameSummary(
                  id: 'pg-1',
                  platformId: 'plat-1',
                  platformName: 'Board game',
                  game: GameSummary(id: 'g-1', title: 'Wingspan'),
                ),
              ],
            ),
      );
    }

    Future<void> hydrate(WidgetTester tester, List<CollectionCopy> copies) =>
        tester.runAsync(() async {
          await collection.mergeFromServer([
            CollectionEntrySnapshot(
              entry: entry(
                quantity: copies.length,
              ).copyWith(updatedAt: DateTime.utc(2026, 1, copies.length)),
              copies: copies,
            ),
          ], removalsSince: await collection.removalMark());
        });

    /// Lets drift's reads and writes, which need the real event loop, finish
    /// and reach the screen.
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pumpAndSettle();
      }
    }

    Future<void> open(WidgetTester tester, {String entryId = 'gc-1'}) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: BgeTheme.light(),
          localizationsDelegates:
              GameCollectionLocalizations.localizationsDelegates,
          supportedLocales: GameCollectionLocalizations.supportedLocales,
          home: CollectionEntryScreen(
            repository: collection,
            sender: _MockSyncOperationSender(),
            session: FakeSessionLease(),
            entryId: entryId,
            onOpenCopy: (_, copyId) => opened.add(copyId),
          ),
        ),
      );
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

    Future<FocusNode> focusRow(WidgetTester tester, String text) async {
      final node = focusOf(tester, text)..requestFocus();
      await tester.pumpAndSettle();
      expect(node.hasPrimaryFocus, isTrue);
      return node;
    }

    /// Enter on the row with focus, and the copy it opens.
    Future<String> openedByEnter(WidgetTester tester) async {
      opened.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      return opened.single;
    }

    testWidgets('a copy arriving by hydrate keeps focus on the row below', (
      tester,
    ) async {
      await arrange(tester);
      await hydrate(tester, [dated('b', 2022)]);
      await open(tester);
      final node = await focusRow(tester, 'Copy 1');

      await hydrate(tester, [dated('a', 2021), dated('b', 2022)]);
      await settle(tester);

      expect(find.text('Copies (2)'), findsOneWidget);
      expect(node.hasPrimaryFocus, isTrue);
      expect(await openedByEnter(tester), 'b');
      await end(tester);
    });

    testWidgets("a local copy's row keeps its focus when the server id "
        'arrives', (tester) async {
      await arrange(tester);
      await hydrate(tester, [dated('a', 2021)]);
      final queued = (await tester.runAsync(
        () => collection.addCopy(collectionId: 'gc-1'),
      ))!;
      final localId = (queued.operation as AddCopyOperation).copyId;
      await open(tester);
      expect(find.text('Not yet synced'), findsOneWidget);
      final node = await focusRow(tester, 'Copy 2');
      expect(await openedByEnter(tester), localId);

      // Dated by the server before the copy that was there, so it moves up.
      await tester.runAsync(
        () => collection.reconcileFromServer(
          CollectionEntrySnapshot(
            entry: entry(
              quantity: 2,
            ).copyWith(updatedAt: DateTime.utc(2026, 2)),
            copies: [dated('server', 2020), dated('a', 2021)],
          ),
          completedSyncQueueId: queued.syncQueueId,
          copyMove: (localId: localId, serverId: 'server'),
        ),
      );
      await settle(tester);

      expect(find.text('Not yet synced'), findsNothing);
      expect(node.hasPrimaryFocus, isTrue);
      expect(await openedByEnter(tester), 'server');
      await end(tester);
    });

    // The entry moves onto the server's id with its first copy (#693).
    testWidgets("a new game's copy keeps its row's focus as both ids move", (
      tester,
    ) async {
      await arrange(tester);
      final added = (await tester.runAsync(
        () => collection.addToCollection(
          platformGameId: 'pg-1',
          medium: GameMedium.physical,
        ),
      ))!;
      final queued = added.queued.single;
      final localId = (queued.operation as AddToCollectionOperation).copyId!;
      await open(tester, entryId: added.entry.id);
      final node = await focusRow(tester, 'Copy 1');

      await tester.runAsync(
        () => collection.reconcileFromServer(
          CollectionEntrySnapshot(
            entry: entry(id: 'gc-server'),
            copies: [dated('server', 2026)],
          ),
          completedSyncQueueId: queued.syncQueueId,
          copyMove: (localId: localId, serverId: 'server'),
        ),
      );
      await settle(tester);

      expect(find.text('Not yet synced'), findsNothing);
      expect(node.hasPrimaryFocus, isTrue);
      expect(await openedByEnter(tester), 'server');
      await end(tester);
    });
  });

  testWidgets('the most copies an entry can own lay out', (tester) async {
    await tester.pumpWidget(
      app(
        section([
          for (var i = 0; i < GameCollectionRepository.maxCopies; i++)
            _copy('c$i'),
        ]),
      ),
    );

    expect(find.text('Copy 100'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('nothing is cut or runs off the side at 320dp and 2x text', (
    tester,
  ) async {
    useViewSize(tester, const Size(320, 640));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final long = _copy(
      'c',
      edition: 'The Thirtieth Anniversary Collector’s Deluxe Edition',
      year: 2019,
      condition: GameCondition.acceptable,
      acquiredOn: PartialDate.day(2020, 9, 30),
      isLocalOnly: true,
    );
    await tester.pumpWidget(app(section([long], quantity: 2)));

    expect(tester.takeException(), isNull);

    /// Whether [text], whole, lies inside [bounds].
    void expectInside(Text text, Rect bounds) {
      final rect = tester.getRect(find.byWidget(text));
      final reason = '"${text.data}" at $rect, in $bounds';
      expect(text.maxLines, isNull, reason: reason);
      expect(rect.left, greaterThanOrEqualTo(bounds.left), reason: reason);
      expect(rect.right, lessThanOrEqualTo(bounds.right), reason: reason);
      expect(rect.top, greaterThanOrEqualTo(bounds.top), reason: reason);
      expect(rect.bottom, lessThanOrEqualTo(bounds.bottom), reason: reason);
    }

    final inRow = tester
        .widgetList<Text>(
          find.descendant(of: row(), matching: find.byType(Text)),
        )
        .toList();
    expect(inRow, hasLength(3));
    for (final text in inRow) {
      expectInside(text, tester.getRect(row()));
    }
    for (final text in tester.widgetList<Text>(find.byType(Text))) {
      expectInside(text, tester.getRect(find.byType(CopiesSection)));
    }
  });

  group('accessibility audit', () {
    final rows = [
      _everything,
      _copy('plain'),
      _copy('local', edition: 'Retail', isLocalOnly: true),
    ];

    void auditSection(
      String description,
      Widget Function() build, {
      required Future<void> Function(WidgetTester) arrange,
    }) {
      auditScreen(
        description,
        build: (theme) => app(build(), theme: theme),
        arrange: arrange,
      );
      // At 320dp × 2.0 it runs past its view.
      auditScreen(
        '$description, whole page',
        build: (theme) => app(build(), theme: theme),
        arrange: (tester) async {
          await arrange(tester);
          await useWholePage(tester);
          expectWholePage(tester);
        },
      );
    }

    auditSection(
      'CopiesSection, with copies not cached',
      () => section(rows, quantity: 4),
      arrange: (_) async {
        expect(find.byType(BgeOutlinedRow), findsNWidgets(3));
        expect(find.text(_note), findsOneWidget);
        expect(find.text(_add), findsOneWidget);
      },
    );

    auditSection(
      'CopiesSection, none cached',
      () => section(const [], quantity: 2),
      arrange: (_) async => expect(find.text(_note), findsOneWidget),
    );

    auditSection(
      'CopiesSection, held',
      () => section(rows, held: true),
      arrange: (_) async => expect(find.text(_note), findsNothing),
    );

    auditSection(
      'CopiesSection, with nothing to open or add',
      () => section(rows, opens: false, adds: false),
      arrange: (_) async => expect(find.text(_add), findsNothing),
    );
  });
}
