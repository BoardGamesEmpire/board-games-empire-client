import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/partial_date_field.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

class _Subject extends Cubit<RemovalSubject> {
  _Subject(super.initialState);

  void change(RemovalSubject subject) => emit(subject);
}

const _openKey = Key('test.open_dialog');
const _onlyCopy =
    'This is your only copy, so Wingspan leaves your collection. Its plays, '
    'rating and comment are kept for if you add it again.';

final _today = PartialDate.day(2026, 11, 30);
final _latest = PartialDate.day(2026, 12, 1);

const String _date = RemoveFromCollectionDialog.removedOn;
final Key _precisionKey = PartialDateField.precisionKey(_date);
final Key _yearKey = PartialDateField.yearKey(_date);
final Key _monthKey = PartialDateField.monthKey(_date);
final Key _dayKey = PartialDateField.dayKey(_date);

const _owned =
    'This says you no longer own it. Your plays, rating and comment are kept, '
    'and come back if you add it again.';

RemovalSubject _game([
  Iterable<PartialDate?> acquired = const [],
  int copies = 1,
]) => RemovalSubject.game(
  title: 'Wingspan',
  copies: copies,
  acquired: acquired,
);

RemovalSubject _copy({PartialDate? acquiredOn, bool isOnly = false}) =>
    RemovalSubject.copy(
      title: 'Wingspan',
      acquiredOn: acquiredOn,
      isOnly: isOnly,
    );

/// The dialog that removes a copy or the whole game (#46, #1134): what it says
/// of each, the reason and the date it asks, and what it hands back.
void main() {
  late _Subject subject;
  late List<RemovalChoice?> closed;
  late PartialDate latest;

  setUp(() => latest = _latest);

  Widget app({ThemeData? theme}) => MaterialApp(
    theme: theme ?? BgeTheme.light(),
    localizationsDelegates: GameCollectionLocalizations.localizationsDelegates,
    supportedLocales: GameCollectionLocalizations.supportedLocales,
    // As the shell's pages are: on a navigator of their own, under the root one
    // the dialog goes on.
    home: BgeOuterRoute(
      child: Navigator(
        onGenerateRoute: (_) => MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                key: _openKey,
                onPressed: () async => closed.add(
                  await showRemoveFromCollectionDialog<RemovalSubject>(
                    context,
                    bloc: subject,
                    subjectOf: (state) => state,
                    today: _today,
                    latestToday: () => latest,
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Future<void> open(
    WidgetTester tester,
    RemovalSubject of, {
    ThemeData? theme,
  }) async {
    subject = _Subject(of);
    addTearDown(subject.close);
    closed = [];
    await tester.pumpWidget(app(theme: theme));
    await tester.tap(find.byKey(_openKey));
    // The dialog fades in from nothing, which drops its semantics.
    await tester.pumpAndSettle();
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

  Future<void> remove(WidgetTester tester) =>
      tapInView(tester, find.byKey(RemoveFromCollectionDialog.confirmKey));

  Future<void> keep(WidgetTester tester) =>
      tapInView(tester, find.byKey(RemoveFromCollectionDialog.cancelKey));

  Finder under(Key key, String text) =>
      find.descendant(of: find.byKey(key), matching: find.text(text));

  List<String?> offered(WidgetTester tester) => [
    for (final item in tester.widgetList<MenuItemButton>(
      find.byType(MenuItemButton),
    ))
      ((item.child! as Semantics).child! as Text).data,
  ];

  /// A live node of the semantics tree that says exactly [message].
  FinderBase<SemanticsNode> announced(String message) =>
      find.semantics.byPredicate(
        (node) =>
            node.label == message &&
            node.getSemanticsData().flagsCollection.isLiveRegion,
      );

  bool focused(Key field) => find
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

  /// What the date's fields say, as they show it.
  void expectDate(String precision, String year, [String? month, String? day]) {
    expect(under(_precisionKey, precision), findsOneWidget);
    expect(under(_yearKey, year), findsOneWidget);
    expect(
      month == null ? find.byKey(_monthKey) : under(_monthKey, month),
      month == null ? findsNothing : findsOneWidget,
    );
    expect(
      day == null ? find.byKey(_dayKey) : under(_dayKey, day),
      day == null ? findsNothing : findsOneWidget,
    );
  }

  group('says', () {
    testWidgets('which game goes, and what stays', (tester) async {
      await open(tester, _game());

      expect(find.text('Remove Wingspan?'), findsOneWidget);
      routeNameNode(tester, 'Remove Wingspan?');
      expect(find.text(_owned), findsOneWidget);
      expect(find.text('Keep it'), findsOneWidget);
    });

    for (final (copies, takes) in [
      (1, null),
      (2, 'This removes all 2 of your copies.'),
      (3, 'This removes all 3 of your copies.'),
    ]) {
      testWidgets('that a game owned $copies times goes with '
          '${takes == null ? 'nothing more' : 'every copy'}', (tester) async {
        await open(tester, _game(const [], copies));

        expect(find.text(_owned), findsOneWidget);
        expect(
          find.textContaining('This removes'),
          takes == null ? findsNothing : findsOneWidget,
        );
        if (takes != null) expect(find.text(takes), findsOneWidget);
      });
    }

    testWidgets('how many copies go as that changes with the dialog open, and '
        'announces that alone', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester, _game(const [], 2));
      const two = 'This removes all 2 of your copies.';
      expect(announced(two), findsNothing);

      for (final (copies, says) in [
        (3, 'This removes all 3 of your copies.'),
        (1, 'This removes your only copy.'),
        (2, two),
      ]) {
        subject.change(_game(const [], copies));
        await tester.pumpAndSettle();
        expect(find.text(says), findsOneWidget);
        expect(announced(says), findsOne);
        expect(find.textContaining('This removes'), findsOneWidget);
        expect(announced(_owned), findsNothing);
      }
      await keep(tester);
      semantics.dispose();
    });

    testWidgets('how many copies go as a second arrives with the dialog open', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await open(tester, _game());

      subject.change(_game(const [], 2));
      await tester.pumpAndSettle();

      expect(announced('This removes all 2 of your copies.'), findsOne);
      semantics.dispose();
    });

    testWidgets('nothing new where only a date changes', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester, _game(const [], 2));
      subject.change(_game([PartialDate.year(2019)], 2));
      await tester.pumpAndSettle();

      expect(announced('This removes all 2 of your copies.'), findsNothing);
      semantics.dispose();
    });

    // showBgeDialog names the dialog on the web with the label it was given
    // as it opened, so the alert's own label, and the title it shows, stay
    // that question too (#762).
    testWidgets('the question it opened with, as the game is renamed', (
      tester,
    ) async {
      await open(tester, _game());
      subject.change(
        RemovalSubject.game(
          title: 'Wingspan 2nd',
          copies: 1,
          acquired: const [],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Remove Wingspan?'), findsOneWidget);
      expect(
        tester.widget<AlertDialog>(find.byType(AlertDialog)).semanticLabel,
        'Remove Wingspan?',
      );
    });

    testWidgets('that one copy of several goes, and no more', (tester) async {
      await open(tester, _copy());

      expect(find.text('Remove this copy?'), findsOneWidget);
      routeNameNode(tester, 'Remove this copy?');
      expect(find.text(_onlyCopy), findsNothing);
      expect(find.textContaining('Wingspan'), findsNothing);
      expect(find.text('Keep it'), findsOneWidget);
    });

    testWidgets('that the game goes with its only copy', (tester) async {
      await open(tester, _copy(isOnly: true));

      expect(find.text('Remove this copy?'), findsOneWidget);
      expect(find.text(_onlyCopy), findsOneWidget);
    });

    testWidgets('so once the other copy has gone with the dialog open, and '
        'announces that alone', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester, _copy());
      await type(tester, _yearKey, '2025');

      subject.change(_copy(isOnly: true));
      await tester.pumpAndSettle();

      expect(announced(_onlyCopy), findsOne);
      // What was said so far stands.
      expect(under(_yearKey, '2025'), findsOneWidget);
      await keep(tester);

      // Read with the dialog where it is there from the start.
      await open(tester, _copy(isOnly: true));
      expect(announced(_onlyCopy), findsNothing);
      semantics.dispose();
    });
  });

  testWidgets('says that the game stays once another copy has come with the '
      'dialog open, and announces it', (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester, _copy(isOnly: true));

    subject.change(_copy());
    await tester.pumpAndSettle();

    expect(find.text(_onlyCopy), findsNothing);
    const stays =
        'You own another copy now, so Wingspan stays in your collection.';
    expect(find.text(stays), findsOneWidget);
    expect(announced(stays), findsOne);

    subject.change(_copy(isOnly: true));
    await tester.pumpAndSettle();
    expect(find.text(stays), findsNothing);
    expect(announced(_onlyCopy), findsOne);
    semantics.dispose();
  });

  group('asks why,', () {
    testWidgets('with no reason first, then the seven', (tester) async {
      await open(tester, _copy());
      expect(
        under(RemoveFromCollectionDialog.reasonKey, 'No reason given'),
        findsOneWidget,
      );
      await tapInView(tester, find.byKey(RemoveFromCollectionDialog.reasonKey));

      expect(offered(tester), [
        'No reason given',
        'Sold',
        'Traded',
        'Given away',
        'Lost',
        'Stolen',
        'Destroyed',
        'Other',
      ]);
    });

    for (final (reason, label) in [
      (GameRemovalReason.sold, 'Sold'),
      (GameRemovalReason.traded, 'Traded'),
      (GameRemovalReason.gifted, 'Given away'),
      (GameRemovalReason.lost, 'Lost'),
      (GameRemovalReason.stolen, 'Stolen'),
      (GameRemovalReason.destroyed, 'Destroyed'),
      (GameRemovalReason.other, 'Other'),
    ]) {
      testWidgets('and hands back ${reason.name}', (tester) async {
        await open(tester, _game());
        await pick(tester, RemoveFromCollectionDialog.reasonKey, label);
        await remove(tester);

        expect(closed, [
          RemovalChoice(
            reason: reason,
            removedOn: _today,
            removedOnAssumed: true,
          ),
        ]);
      });
    }

    testWidgets('and takes a reason back', (tester) async {
      await open(tester, _game());
      await pick(tester, RemoveFromCollectionDialog.reasonKey, 'Sold');
      await pick(
        tester,
        RemoveFromCollectionDialog.reasonKey,
        'No reason given',
      );
      await remove(tester);

      expect(closed.single!.reason, isNull);
    });
  });

  group('asks when,', () {
    testWidgets('starting at today, which nobody chose', (tester) async {
      await open(tester, _copy(acquiredOn: PartialDate.day(2020, 3, 2)));
      expectDate('Day', '2026', 'November', '30');
      await remove(tester);

      expect(closed, [
        RemovalChoice(removedOn: _today, removedOnAssumed: true),
      ]);
      expect(find.byType(RemoveFromCollectionDialog), findsNothing);
    });

    for (final (precision, date) in [
      ('Year', PartialDate.year(2026)),
      ('Month', PartialDate.month(2026, 11)),
    ]) {
      testWidgets('as exactly as it is known: its ${precision.toLowerCase()}', (
        tester,
      ) async {
        await open(tester, _copy());
        await pick(tester, _precisionKey, precision);
        await remove(tester);

        expect(closed, [RemovalChoice(removedOn: date)]);
      });
    }

    testWidgets('and hands back a day that was chosen', (tester) async {
      await open(tester, _copy());
      await type(tester, _yearKey, '2025');
      await pick(tester, _monthKey, 'March');
      await type(tester, _dayKey, '2');
      await remove(tester);

      expect(closed, [RemovalChoice(removedOn: PartialDate.day(2025, 3, 2))]);
    });

    // Today for someone further east.
    testWidgets('and takes a day that has begun anywhere', (tester) async {
      await open(tester, _copy());
      await pick(tester, _monthKey, 'December');
      await type(tester, _dayKey, '1');
      await remove(tester);

      expect(closed, [RemovalChoice(removedOn: _latest)]);
    });

    testWidgets('and a date put back is one nobody chose', (tester) async {
      await open(tester, _copy());
      await type(tester, _dayKey, '29');
      await pick(tester, _precisionKey, 'Year');
      await pick(tester, _precisionKey, 'Day');
      await type(tester, _dayKey, '30');
      await remove(tester);

      expect(closed.single!.removedOnAssumed, isTrue);
    });

    testWidgets('and it has to be one', (tester) async {
      await open(tester, _copy());
      await tapInView(tester, find.byKey(_precisionKey));

      expect(offered(tester), ['Year', 'Month', 'Day']);
    });

    for (final (name, of, shown) in [
      (
        'a copy',
        _copy(acquiredOn: PartialDate.day(2026, 12, 1)),
        ('Day', '2026', 'December', '1'),
      ),
      (
        'a copy, as exactly as that is known',
        _copy(acquiredOn: PartialDate.month(2026, 12)),
        ('Month', '2026', 'December', null),
      ),
      (
        'the latest of the copies',
        _game([
          PartialDate.day(2020, 3, 2),
          null,
          PartialDate.day(2026, 12, 2),
          PartialDate.day(2026, 12, 1),
        ]),
        ('Day', '2026', 'December', '2'),
      ),
    ]) {
      testWidgets('starting where $name was acquired, if that is later than '
          'today, and that can be handed back', (tester) async {
        await open(tester, of);
        final (precision, year, month, day) = shown;
        expectDate(precision, year, month, day);
        await remove(tester);

        // The day it is now would be refused here, so it isn't left to be
        // taken for the one removed on.
        expect(closed, [RemovalChoice(removedOn: of.acquiredOn!)]);
      });
    }

    testWidgets('and today is one somebody chose, where it started later', (
      tester,
    ) async {
      await open(tester, _copy(acquiredOn: PartialDate.day(2026, 12, 1)));
      subject.change(_copy(acquiredOn: PartialDate.day(2020, 3, 2)));
      await tester.pumpAndSettle();
      await pick(tester, _monthKey, 'November');
      await type(tester, _dayKey, '30');
      await remove(tester);

      expect(closed, [RemovalChoice(removedOn: _today)]);
    });

    for (final acquired in [
      PartialDate.day(2026, 11, 30),
      PartialDate.month(2026, 11),
      PartialDate.year(2026),
    ]) {
      testWidgets('starting at today where a copy acquired '
          '${acquired.toWire()} may have been acquired by then', (
        tester,
      ) async {
        await open(tester, _copy(acquiredOn: acquired));

        expectDate('Day', '2026', 'November', '30');
      });
    }
  });

  group('refuses', () {
    Future<void> expectRefused(
      WidgetTester tester,
      Key at,
      String message,
    ) async {
      expect(closed, isEmpty);
      expect(find.byType(RemoveFromCollectionDialog), findsOneWidget);
      expect(under(at, message), findsOneWidget);
      expect(announced(message), findsOne);
      expect(focused(at), isTrue);
    }

    testWidgets('a date before the copy was acquired, at its field, and takes '
        'one that is not', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester, _copy(acquiredOn: PartialDate.day(2020, 3, 2)));
      await type(tester, _yearKey, '2020');
      await pick(tester, _monthKey, 'March');
      await type(tester, _dayKey, '1');
      await remove(tester);

      await expectRefused(
        tester,
        _dayKey,
        'You got this copy later: March 2, 2020.',
      );

      await type(tester, _dayKey, '2');
      await remove(tester);
      expect(closed, [RemovalChoice(removedOn: PartialDate.day(2020, 3, 2))]);
      semantics.dispose();
    });

    testWidgets('a date before any of the copies was acquired', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(
        tester,
        _game([
          PartialDate.day(2018, 1, 1),
          PartialDate.month(2020, 3),
          null,
        ]),
      );
      await pick(tester, _precisionKey, 'Year');
      await type(tester, _yearKey, '2019');
      await remove(tester);

      await expectRefused(
        tester,
        _yearKey,
        'You got one of your copies later: March 2020.',
      );
      semantics.dispose();
    });

    testWidgets('no "2019" against "2019-03"', (tester) async {
      await open(tester, _copy(acquiredOn: PartialDate.month(2019, 3)));
      await pick(tester, _precisionKey, 'Year');
      await type(tester, _yearKey, '2019');
      await remove(tester);

      expect(closed, [RemovalChoice(removedOn: PartialDate.year(2019))]);
    });

    testWidgets('no date where no acquisition is known', (tester) async {
      await open(tester, _game([null]));
      await pick(tester, _precisionKey, 'Year');
      await type(tester, _yearKey, '1950');
      await remove(tester);

      expect(closed, [RemovalChoice(removedOn: PartialDate.year(1950))]);
    });

    testWidgets('the date it started with, for a copy read since to have been '
        'acquired later', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester, _copy());
      subject.change(_copy(acquiredOn: PartialDate.day(2026, 12, 1)));
      await tester.pumpAndSettle();
      await remove(tester);

      await expectRefused(
        tester,
        _dayKey,
        'You got this copy later: December 1, 2026.',
      );
      semantics.dispose();
    });

    for (final corrected in [null, PartialDate.day(2018, 3, 2)]) {
      testWidgets('nothing more, once the copy is read to have been acquired '
          '${corrected == null ? 'at no known date' : 'earlier'}', (
        tester,
      ) async {
        await open(tester, _copy(acquiredOn: PartialDate.day(2020, 3, 2)));
        await type(tester, _yearKey, '2019');
        await remove(tester);
        expect(closed, isEmpty);

        subject.change(_copy(acquiredOn: corrected));
        // In the frame that brings it: there is nothing to say it is after.
        await tester.pump();
        await tester.pump();
        expect(find.textContaining('You got this copy later'), findsNothing);

        await remove(tester);
        expect(closed, [
          RemovalChoice(removedOn: PartialDate.day(2019, 11, 30)),
        ]);
      });
    }

    testWidgets('a date already refused, by the date the copy is read to have '
        'been acquired now', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester, _copy(acquiredOn: PartialDate.day(2020, 3, 2)));
      await type(tester, _yearKey, '2019');
      await remove(tester);

      subject.change(_copy(acquiredOn: PartialDate.month(2021, 5)));
      await tester.pumpAndSettle();

      const says = 'You got this copy later: May 2021.';
      expect(under(_dayKey, says), findsOneWidget);
      expect(announced(says), findsOne);
      semantics.dispose();
    });

    testWidgets('a date the user has moved on from, as it is read to be too '
        'early', (tester) async {
      await open(tester, _copy());
      await type(tester, _yearKey, '2019');
      await tester.tap(find.byKey(_yearKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_dayKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_yearKey));
      await tester.pumpAndSettle();

      subject.change(_copy(acquiredOn: PartialDate.day(2020, 3, 2)));
      await tester.pumpAndSettle();

      expect(
        under(_dayKey, 'You got this copy later: March 2, 2020.'),
        findsOneWidget,
      );
    });

    testWidgets('a day that has not come, and takes it once it has', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await open(tester, _copy());
      await pick(tester, _monthKey, 'December');
      await type(tester, _dayKey, '2');
      await remove(tester);
      await expectRefused(tester, _dayKey, "This date hasn't come yet.");

      latest = PartialDate.day(2026, 12, 2);
      await remove(tester);

      expect(closed, [RemovalChoice(removedOn: latest)]);
      semantics.dispose();
    });

    testWidgets('a date that has not come, and a part that is not one', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await open(tester, _copy());
      await type(tester, _yearKey, '2027');
      await remove(tester);
      await expectRefused(tester, _dayKey, "This date hasn't come yet.");

      await type(tester, _yearKey, '27');
      await remove(tester);
      await expectRefused(
        tester,
        _yearKey,
        'Enter the year as four digits, like 2019.',
      );
      semantics.dispose();
    });
  });

  group('hands back nothing', () {
    for (final (name, close) in <(String, Future<void> Function(WidgetTester))>[
      ('on Keep it', keep),
      ('on the barrier', (tester) => tester.tapAt(const Offset(5, 5))),
      ('on Back', (tester) => tester.binding.handlePopRoute()),
    ]) {
      testWidgets(name, (tester) async {
        await open(tester, _copy());
        await pick(tester, RemoveFromCollectionDialog.reasonKey, 'Sold');
        await close(tester);
        await tester.pumpAndSettle();

        expect(closed, [null]);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byKey(_openKey), findsOneWidget);
      });
    }
  });

  group('a second press', () {
    for (final key in [
      RemoveFromCollectionDialog.confirmKey,
      RemoveFromCollectionDialog.cancelKey,
    ]) {
      testWidgets('on $key closes nothing but the dialog', (tester) async {
        await open(tester, _copy());
        final button = tester.widget<TextButton>(find.byKey(key));
        button.onPressed!();
        button.onPressed!();
        await tester.pumpAndSettle();

        expect(closed, hasLength(1));
        // The page is on the root navigator's own page, which a second pop
        // would have taken.
        expect(find.byKey(_openKey), findsOneWidget);
      });
    }

    testWidgets('on what opens it opens no other', (tester) async {
      subject = _Subject(_copy());
      addTearDown(subject.close);
      closed = [];
      await tester.pumpWidget(app());
      // From a key, as the navigator takes no second tap before the dialog is
      // up.
      Focus.of(tester.element(find.text('Open'))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(find.byType(RemoveFromCollectionDialog), findsOneWidget);
      expect(closed, [null]);
      await keep(tester);
      expect(find.byType(RemoveFromCollectionDialog), findsNothing);
      expect(closed, [null, null]);
    });
  });

  test('a choice prints no date', () {
    expect(
      '${RemovalChoice(removedOn: PartialDate.day(2019, 3, 2))}',
      isNot(contains('2019')),
    );
    expect(
      '${_copy(acquiredOn: PartialDate.day(2019, 3, 2))}',
      isNot(contains('2019')),
    );
  });

  group('at 320dp and 2x text', () {
    void narrow(WidgetTester tester) {
      useViewSize(tester, const Size(320, 640));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }

    testWidgets('lays out, with both buttons on screen', (tester) async {
      narrow(tester);
      await open(tester, _copy(isOnly: true));

      expect(tester.takeException(), isNull);
      const screen = Rect.fromLTWH(0, 0, 320, 640);
      for (final key in [
        RemoveFromCollectionDialog.confirmKey,
        RemoveFromCollectionDialog.cancelKey,
      ]) {
        final rect = tester.getRect(find.byKey(key));
        expect(screen.contains(rect.topLeft), isTrue, reason: '$key');
        expect(screen.contains(rect.bottomRight), isTrue, reason: '$key');
      }
    });

    testWidgets('scrolls to the refused field with the keyboard up', (
      tester,
    ) async {
      narrow(tester);
      await open(tester, _copy(acquiredOn: PartialDate.day(2026, 3, 2)));
      await type(tester, _yearKey, '2025');
      tester.view.viewInsets = const FakeViewPadding(bottom: 250);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(RemoveFromCollectionDialog.confirmKey));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(focused(_dayKey), isTrue);
      const above = Rect.fromLTRB(0, 0, 320, 640 - 250);
      final text = tester.getRect(
        find.descendant(
          of: find.byKey(_dayKey),
          matching: find.byType(EditableText),
        ),
      );
      expect(above.contains(text.topLeft), isTrue);
      expect(above.contains(text.bottomRight), isTrue);
    });
  });

  group('accessibility audit', () {
    Future<void> whole(WidgetTester tester) async {
      useViewSize(tester, Size(tester.view.physicalSize.width, 4000));
      await tester.pumpAndSettle();
      expectWholePage(
        tester,
        within: find.byType(RemoveFromCollectionDialog),
      );
    }

    void audit(
      String description,
      RemovalSubject of, {
      Future<void> Function(WidgetTester tester)? then,
    }) {
      Future<void> pump(WidgetTester tester, ThemeData theme) =>
          open(tester, of, theme: theme);
      auditScreen('the dialog, $description', pump: pump, arrange: then);
      auditScreen(
        'the dialog, $description, whole',
        pump: pump,
        arrange: (tester) async {
          await then?.call(tester);
          await whole(tester);
        },
      );
    }

    audit('for the game', _game());
    audit('for the game and several copies', _game(const [], 3));
    audit('for one copy of several', _copy());
    audit('for the only copy', _copy(isOnly: true));
    audit(
      'refused',
      _copy(acquiredOn: PartialDate.day(2026, 3, 2)),
      then: (tester) async {
        await type(tester, _yearKey, '2025');
        await remove(tester);
        expect(find.textContaining('You got this copy later'), findsOneWidget);
      },
    );
    auditScreen(
      'the dialog, the keyboard up',
      pump: (tester, theme) => open(tester, _copy(isOnly: true), theme: theme),
      arrange: (tester) async {
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();
      },
    );
    auditScreen(
      'the dialog, its reasons open',
      pump: (tester, theme) => open(tester, _copy(), theme: theme),
      arrange: (tester) async {
        await whole(tester);
        await tapInView(
          tester,
          find.byKey(RemoveFromCollectionDialog.reasonKey),
        );
        expect(offered(tester), hasLength(8));
      },
    );
  });
}
