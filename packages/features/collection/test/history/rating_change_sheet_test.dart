import 'dart:async';

import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/partial_date_field.dart';
import 'package:game_collection/src/history/rating_change_sheet.dart';
import 'package:game_collection/src/history/rating_corrections.dart';
import 'package:game_collection/src/history/rating_history_bloc.dart';
import 'package:game_collection/src/history/rating_history_event.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/copy_form_harness.dart' show focused, pick, tapInView, type;
import '../support/list_items.dart';

class _MockRepository extends Mock implements GameCollectionRepository {}

class _MockCorrections extends Mock implements RatingCorrections {}

const _openKey = Key('open');
const _lost = GameCollectionRemoteTransientException('lost');

final _at = DateTime.utc(2026, 5, 2, 10);
final _today = PartialDate.day(2026, 12, 2);

RatingChange _change({int? rating = 7, PartialDate? occurredOn}) =>
    RatingChange(
      id: 'rc_1',
      createdAt: _at,
      rating: rating,
      occurredOn: occurredOn ?? PartialDate.month(2019, 3),
    );

/// Pins the sheet that adds an earlier rating, or corrects a change (#1134):
/// its key, what it sends, what it asks, and what it says of each refusal.
void main() {
  late _MockRepository repository;
  late _MockCorrections corrections;
  late RatingHistoryBloc bloc;
  late int minted;

  setUpAll(() => registerFallbackValue(PartialDate.year(2019)));

  setUp(() {
    repository = _MockRepository();
    corrections = _MockCorrections();
    minted = 0;
    when(
      () => repository.watchCollectionListItem('gc_1'),
    ).thenAnswer((_) => Stream.value(listItem('gc_1')));
    when(
      () => corrections.changesOf('gc_1'),
    ).thenAnswer((_) async => [_change()]);
  });

  /// The page's bloc, made in the test's own zone: one made in `setUp` runs
  /// its handlers outside the test's fake clock, and the pumps never see them
  /// end.
  void makeBloc() {
    bloc = RatingHistoryBloc(
      repository: repository,
      corrections: corrections,
      entryId: 'gc_1',
    )..add(const RatingHistoryConnectivityChanged(offline: false));
    addTearDown(bloc.close);
  }

  void answerAdd(Future<RatingChange> Function() answer) => when(
    () => corrections.add(
      any(),
      rating: any(named: 'rating'),
      occurredOn: any(named: 'occurredOn'),
      clientRequestId: any(named: 'clientRequestId'),
    ),
  ).thenAnswer((_) => answer());

  /// Answers every add with the change it asks for, as the server does.
  void echoAdd() =>
      when(
        () => corrections.add(
          any(),
          rating: any(named: 'rating'),
          occurredOn: any(named: 'occurredOn'),
          clientRequestId: any(named: 'clientRequestId'),
        ),
      ).thenAnswer(
        (invocation) async => RatingChange(
          id: 'rc_new',
          createdAt: _at,
          rating: invocation.namedArguments[#rating] as int?,
          occurredOn: invocation.namedArguments[#occurredOn] as PartialDate?,
        ),
      );

  void answerEdit(Future<RatingChange> Function() answer) => when(
    () => corrections.edit(
      any(),
      any(),
      rating: any(named: 'rating'),
      clearRating: any(named: 'clearRating'),
      occurredOn: any(named: 'occurredOn'),
      clearDate: any(named: 'clearDate'),
    ),
  ).thenAnswer((_) => answer());

  List<String> keysSent() => verify(
    () => corrections.add(
      any(),
      rating: any(named: 'rating'),
      occurredOn: any(named: 'occurredOn'),
      clientRequestId: captureAny(named: 'clientRequestId'),
    ),
  ).captured.cast<String>();

  Future<void> show(WidgetTester tester, {RatingChange? base}) async {
    makeBloc();
    await tester.pumpWidget(
      MaterialApp(
        theme: BgeTheme.light(),
        localizationsDelegates:
            GameCollectionLocalizations.localizationsDelegates,
        supportedLocales: GameCollectionLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              key: _openKey,
              onPressed: () => unawaited(
                showRatingChangeSheet(
                  context,
                  bloc: bloc,
                  today: _today,
                  latestToday: () => _today,
                  base: base,
                  newKey: () => 'key_${++minted}',
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_openKey));
    await tester.pumpAndSettle();
  }

  Future<void> submit(WidgetTester tester) =>
      tapInView(tester, find.byKey(RatingChangeSheetKeys.submit));

  Finder sheet() => find.byKey(RatingChangeSheetKeys.sheet);

  const name = RatingChangeSheetKeys.occurredOn;

  // A screen reader says the route's name as the sheet opens. Material's
  // sheet left it empty on iOS and macOS (#762).
  for (final (base, heading) in [
    (null, 'Add an earlier rating'),
    (_change(), 'Correct this change'),
  ]) {
    testWidgets("the sheet's route is named by its heading: $heading", (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await show(tester, base: base);

      expect(
        routeNameNode(tester, heading).flagsCollection.scopesRoute,
        isTrue,
      );
      semantics.dispose();
    }, variant: TargetPlatformVariant.all());
  }

  group('the add', () {
    testWidgets('a retry after a lost answer keeps its key', (tester) async {
      answerAdd(() async => throw _lost);
      await show(tester);
      await pick(tester, RatingChangeSheetKeys.rating, '7 out of 10');

      await submit(tester);
      expect(
        find.text(
          "Couldn't confirm the change. Check your connection and try again.",
        ),
        findsOneWidget,
      );
      echoAdd();
      await submit(tester);

      expect(keysSent(), ['key_1', 'key_1']);
      expect(sheet(), findsNothing);
    });

    testWidgets('a retry changed after a lost answer, answered with what the '
        'first attempt sent, lands what the retry says', (tester) async {
      answerAdd(() async => throw _lost);
      await show(tester);
      await pick(tester, RatingChangeSheetKeys.rating, '7 out of 10');
      await submit(tester);

      // The first attempt had landed, with 7.
      answerAdd(() async => _change(occurredOn: PartialDate.year(2026)));
      answerEdit(
        () async => _change(rating: 9, occurredOn: PartialDate.year(2026)),
      );
      await pick(tester, RatingChangeSheetKeys.rating, '9 out of 10');
      await submit(tester);

      expect(keysSent(), ['key_1', 'key_1']);
      verify(() => corrections.edit('gc_1', 'rc_1', rating: 9)).called(1);
      expect(sheet(), findsNothing);
    });

    testWidgets('a second sheet mints another', (tester) async {
      echoAdd();
      await show(tester);
      await pick(tester, RatingChangeSheetKeys.rating, '7 out of 10');
      await submit(tester);
      expect(sheet(), findsNothing);

      await tester.tap(find.byKey(_openKey));
      await tester.pumpAndSettle();
      await pick(tester, RatingChangeSheetKeys.rating, '8 out of 10');
      await submit(tester);

      expect(keysSent(), ['key_1', 'key_2']);
    });

    testWidgets('a sheet dismissed takes its key with it', (tester) async {
      answerAdd(() async => throw _lost);
      await show(tester);
      await pick(tester, RatingChangeSheetKeys.rating, '7 out of 10');
      await submit(tester);
      Navigator.of(tester.element(sheet())).pop();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(_openKey));
      await tester.pumpAndSettle();
      await pick(tester, RatingChangeSheetKeys.rating, '7 out of 10');
      await submit(tester);

      expect(keysSent(), ['key_1', 'key_2']);
    });

    testWidgets('a cleared rating is sent as null, on the date given', (
      tester,
    ) async {
      answerAdd(() async => _change(rating: null));
      await show(tester);
      await pick(tester, RatingChangeSheetKeys.rating, 'Rating cleared');
      await type(tester, PartialDateField.yearKey(name), '2019');

      await submit(tester);

      verify(
        () => corrections.add(
          'gc_1',
          rating: null,
          occurredOn: PartialDate.year(2019),
          clientRequestId: 'key_1',
        ),
      ).called(1);
    });

    testWidgets('needs a date: its precision has no Unknown, and it starts '
        'at this year', (tester) async {
      await show(tester);

      expect(find.text('2026'), findsOneWidget);
      await tapInView(tester, find.byKey(PartialDateField.precisionKey(name)));
      expect(
        find.descendant(
          of: find.byType(MenuItemButton),
          matching: find.text('Unknown'),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(MenuItemButton),
          matching: find.text('Month'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a rating has to be chosen, and nothing is sent until it '
        'is', (tester) async {
      await show(tester);

      await submit(tester);

      expect(
        find.text('Choose a rating, or that it was cleared.'),
        findsOneWidget,
      );
      expect(focused(tester, RatingChangeSheetKeys.rating), isTrue);
      verifyNever(
        () => corrections.add(
          any(),
          rating: any(named: 'rating'),
          occurredOn: any(named: 'occurredOn'),
          clientRequestId: any(named: 'clientRequestId'),
        ),
      );
    });

    testWidgets('a date the server says has not come shows at the date, '
        'and the page beneath says nothing of it', (tester) async {
      answerAdd(
        () async => throw const GameCollectionRemotePermanentException(
          'future',
          statusCode: 400,
          code: CollectionErrorCode.dateInFuture,
        ),
      );
      await show(tester);
      await pick(tester, RatingChangeSheetKeys.rating, '7 out of 10');

      await submit(tester);

      expect(find.text("This date hasn't come yet."), findsOneWidget);
      expect(focused(tester, PartialDateField.yearKey(name)), isTrue);
      expect(bloc.state.outcome, isNull);
      expect(find.byKey(RatingChangeSheetKeys.failure), findsNothing);
    });
  });

  group('the correction', () {
    testWidgets('a cleared rating is sent as null, and an unknown date as '
        'none', (tester) async {
      answerEdit(() async => _change(rating: null));
      await show(tester, base: _change());
      await pick(tester, RatingChangeSheetKeys.rating, 'Rating cleared');
      await pick(tester, PartialDateField.precisionKey(name), 'Unknown');

      await submit(tester);

      verify(
        () => corrections.edit(
          'gc_1',
          'rc_1',
          clearRating: true,
          clearDate: true,
        ),
      ).called(1);
      expect(sheet(), findsNothing);
    });

    testWidgets('starts from the change, its date at its own precision', (
      tester,
    ) async {
      await show(tester, base: _change(rating: 4));

      expect(find.text('4 out of 10'), findsOneWidget);
      expect(find.text('2019'), findsOneWidget);
      expect(find.text('March'), findsOneWidget);
    });

    testWidgets('one that changes nothing closes, sending nothing and saying '
        'nothing', (tester) async {
      await show(tester, base: _change());

      await submit(tester);

      expect(sheet(), findsNothing);
      expect(bloc.state.outcome, isNull);
      verifyNever(
        () => corrections.edit(
          any(),
          any(),
          rating: any(named: 'rating'),
          clearRating: any(named: 'clearRating'),
          occurredOn: any(named: 'occurredOn'),
          clearDate: any(named: 'clearDate'),
        ),
      );
    });

    testWidgets('after a lost answer, a later attempt sends what that one '
        'sent too', (tester) async {
      answerEdit(() async => throw _lost);
      await show(tester, base: _change());
      await pick(tester, RatingChangeSheetKeys.rating, '9 out of 10');
      await submit(tester);
      await pick(tester, RatingChangeSheetKeys.rating, '7 out of 10');
      await type(tester, PartialDateField.yearKey(name), '2018');
      answerEdit(() async => _change());

      await submit(tester);

      verify(
        () => corrections.edit(
          'gc_1',
          'rc_1',
          rating: 7,
          occurredOn: PartialDate.month(2018, 3),
        ),
      ).called(1);
    });

    testWidgets('COLLECTION_RATING_CHANGE_NOT_FOUND closes it, for the page '
        'to say', (tester) async {
      answerEdit(
        () async => throw const GameCollectionRemotePermanentException(
          'gone',
          statusCode: 404,
          code: CollectionErrorCode.ratingChangeNotFound,
        ),
      );
      await show(tester, base: _change());
      await pick(tester, RatingChangeSheetKeys.rating, '9 out of 10');

      await submit(tester);

      expect(sheet(), findsNothing);
      expect(
        bloc.state.outcome?.failure,
        RatingHistoryFailure.changeGone,
      );
    });
  });

  group("each code's message", () {
    for (final (error, message) in [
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
        _lost,
        "Couldn't confirm the change. Check your connection and try again.",
      ),
    ]) {
      testWidgets('${error.runtimeType} ${error.statusCode}: $message', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        answerAdd(() async => throw error);
        await show(tester);
        await pick(tester, RatingChangeSheetKeys.rating, '7 out of 10');

        await submit(tester);

        expect(find.text("Couldn't add the rating"), findsOneWidget);
        final said = find.semantics.byPredicate(
          (node) =>
              node.label.contains(message) &&
              node.getSemanticsData().flagsCollection.isLiveRegion,
        );
        expect(said, findsOne);
        // Said here, so not again by the page beneath as the sheet closes.
        expect(bloc.state.outcome, isNull);

        // Retired once what it is about is edited.
        await pick(tester, RatingChangeSheetKeys.rating, '8 out of 10');
        expect(said, findsNothing);
        expect(find.text(message), findsNothing);
        semantics.dispose();
      });
    }
  });

  testWidgets('offline, its button is unavailable and says why', (
    tester,
  ) async {
    makeBloc();
    await tester.pumpWidget(
      MaterialApp(
        theme: BgeTheme.light(),
        localizationsDelegates:
            GameCollectionLocalizations.localizationsDelegates,
        supportedLocales: GameCollectionLocalizations.supportedLocales,
        builder: (context, child) => BgeConnectivityScope(
          offline: true,
          noticeShowing: true,
          onlineOnlyReason: "You're offline. Connect to change this.",
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              key: _openKey,
              onPressed: () => unawaited(
                showRatingChangeSheet(
                  context,
                  bloc: bloc,
                  today: _today,
                  latestToday: () => _today,
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(_openKey));
    await tester.pumpAndSettle();

    final button = tester.widget<BgeSubmitButton>(
      find.byKey(RatingChangeSheetKeys.submit),
    );
    expect(button.onPressed, isNull);
    final submit = tester
        .getSemantics(find.byKey(RatingChangeSheetKeys.submit))
        .getSemanticsData();
    expect(submit.label, 'Add');
    expect(submit.hint, "You're offline. Connect to change this.");
  });
}
