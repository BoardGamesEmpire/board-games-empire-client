import 'dart:async';

import 'package:bge_test_support/session.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/copies_section.dart';
import 'package:game_collection/src/copies/copy_form.dart';
import 'package:game_collection/src/copies/partial_date_field.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/fake_copies.dart';
import '../support/list_items.dart';

class _MockGameCollectionRepository extends Mock
    implements GameCollectionRepository {}

class _MockSyncOperationSender extends Mock implements SyncOperationSender {}

typedef _Updated = ({
  GameCollection entry,
  String syncQueueId,
  UpdateCollectionOperation operation,
});

const _updateOp = UpdateCollectionOperation(
  collectionId: 'gc_1',
  comment: 'better',
);
const _removeOp = RemoveFromCollectionOperation(collectionId: 'gc_1');

const _openKey = Key('test.open_entry');
const _listCopy = 'The list beneath';

const _thumbnailUrl = 'https://images.example.com/wingspan.jpg';
const _savedCopy = 'Saved';
const _savedQueuedCopy = 'Saved on this device. It will sync when it can.';
const _refusedCopy =
    "The server didn't accept this change. See changes that couldn't sync.";
const _saveFailedCopy = "Couldn't save your changes";
const _removedCopy = 'Removed Wingspan';
const _removedQueuedCopy =
    'Removed Wingspan on this device. It will sync when it can.';
const _removeFailedCopy = "Couldn't remove Wingspan.";
const _saveFailedGoneCopy =
    "It's no longer in your collection, perhaps removed on another device.";
const _coveringCopy = 'A page over the entry';

/// Pins the #46 detail: the summary and every field with its empty value,
/// the gone, error and loading states, the game details link, and the edit
/// and removal outcomes the screen reports itself.
void main() {
  late _MockGameCollectionRepository repository;
  late _MockSyncOperationSender sender;
  late FakeSessionLease lease;
  late StreamController<GameCollectionListItem?> watch;
  late FakeCopies copies;

  setUpAll(() {
    registerFallbackValue(_updateOp);
    registerFallbackValue(<ClearableEntryField>{});
  });

  setUp(() {
    repository = _MockGameCollectionRepository();
    sender = _MockSyncOperationSender();
    lease = FakeSessionLease();
    watch = StreamController<GameCollectionListItem?>();
    when(() => repository.watchCollectionListItem('gc_1'))
        .thenAnswer((_) => watch.stream);
    copies = FakeCopies();
    when(() => repository.watchCopies('gc_1'))
        .thenAnswer((_) => copies.watch());
    when(repository.today).thenReturn(PartialDate.day(2026, 11, 30));
    when(repository.latestToday).thenReturn(PartialDate.day(2026, 12, 1));
    when(() => sender.deliver(any(), any()))
        .thenAnswer((_) async => const SyncDelivered());
    when(
      () => repository.updateCollectionEntry(
        id: any(named: 'id'),
        rating: any(named: 'rating'),
        playAgain: any(named: 'playAgain'),
        favorite: any(named: 'favorite'),
        comment: any(named: 'comment'),
        clear: any(named: 'clear'),
      ),
    ).thenAnswer(
      (_) async => (
        entry: listItem('gc_1').entry,
        syncQueueId: 'sq_1',
        operation: _updateOp,
      ),
    );
    // Every removal asks this first; null is a confirmed entry's answer.
    when(
      () => repository.removeUnconfirmedEntry(
        any(),
        reason: any(named: 'reason'),
        removedOn: any(named: 'removedOn'),
      ),
    ).thenAnswer((_) async => null);
    // As the real one does, the removal takes the row out of the watch
    // before it returns.
    when(() => repository.removeFromCollection('gc_1')).thenAnswer((_) async {
      watch.add(null);
      return (syncQueueId: 'sq_2', operation: _removeOp);
    });
  });

  tearDown(() {
    unawaited(watch.close());
    unawaited(copies.close());
  });

  Future<_Updated> callUpdate() => repository.updateCollectionEntry(
    id: any(named: 'id'),
    rating: any(named: 'rating'),
    playAgain: any(named: 'playAgain'),
    favorite: any(named: 'favorite'),
    comment: any(named: 'comment'),
    clear: any(named: 'clear'),
  );

  /// Wingspan with every field set.
  GameCollectionListItem fullRow({String comment = 'Best with five.'}) {
    final base = listItem('gc_1');
    return GameCollectionListItem(
      entry: base.entry.copyWith(
        quantity: 2,
        rating: 7,
        favorite: true,
        playAgain: true,
        playCount: 12,
        // Midday, so the local date is the 14th in any test time zone.
        lastPlayed: DateTime.utc(2026, 3, 14, 12),
        comment: comment,
      ),
      gameId: 'g-wingspan',
      title: 'Wingspan',
      subtitle: 'Asia',
      platformName: 'Board game',
      thumbnail: _thumbnailUrl,
    );
  }

  /// Wingspan with only what an entry must have: one digital copy, and no
  /// rating, favorite, play again, plays, last played or comment.
  GameCollectionListItem bareRow() => listItem(
    'gc_1',
    gameId: 'g-wingspan',
    title: 'Wingspan',
    medium: GameMedium.digital,
  );

  /// [home] in [theme], light by default. [textScaler] overrides the
  /// device's text scale only when set.
  Widget app(Widget home, {TextScaler? textScaler, ThemeData? theme}) =>
      MaterialApp(
        theme: theme ?? BgeTheme.light(),
        localizationsDelegates:
            GameCollectionLocalizations.localizationsDelegates,
        supportedLocales: GameCollectionLocalizations.supportedLocales,
        builder: textScaler == null
            ? null
            : (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: textScaler),
                child: child!,
              ),
        home: home,
      );

  Widget screen({
    void Function(BuildContext, String)? onOpenGame,
    void Function(BuildContext, String)? onOpenCopy,
  }) => CollectionEntryScreen(
    repository: repository,
    sender: sender,
    session: lease,
    entryId: 'gc_1',
    onOpenGame: onOpenGame,
    onOpenCopy: onOpenCopy,
  );

  /// The screen as the app's home, over [item] (Wingspan, fully set, by
  /// default).
  Future<void> show(
    WidgetTester tester, {
    GameCollectionListItem? item,
    void Function(BuildContext, String)? onOpenGame,
    void Function(BuildContext, String)? onOpenCopy,
  }) async {
    watch.add(item ?? fullRow());
    await tester.pumpWidget(
      app(screen(onOpenGame: onOpenGame, onOpenCopy: onOpenCopy)),
    );
    await tester.pumpAndSettle();
  }

  /// A page whose one button pushes the screen, as the list opens it.
  Widget opener({
    void Function(BuildContext, String)? onOpenGame,
    void Function(BuildContext, String)? onOpenCopy,
  }) => Scaffold(
    body: Builder(
      builder: (context) => TextButton(
        key: _openKey,
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                screen(onOpenGame: onOpenGame, onOpenCopy: onOpenCopy),
          ),
        ),
        child: const Text(_listCopy),
      ),
    ),
  );

  /// The screen pushed over a page, as the list opens it, so that its pop
  /// and a SnackBar over the page beneath are real.
  Future<void> showPushed(
    WidgetTester tester, {
    GameCollectionListItem? item,
    void Function(BuildContext, String)? onOpenGame,
    void Function(BuildContext, String)? onOpenCopy,
    TextScaler? textScaler,
    ThemeData? theme,
  }) async {
    watch.add(item ?? fullRow());
    await tester.pumpWidget(
      app(
        opener(onOpenGame: onOpenGame, onOpenCopy: onOpenCopy),
        textScaler: textScaler,
        theme: theme,
      ),
    );
    await tester.tap(find.byKey(_openKey));
    await tester.pumpAndSettle();
  }

  CollectionEntryBloc blocOf(WidgetTester tester) =>
      BlocProvider.of<CollectionEntryBloc>(
        tester.element(find.byType(CollectionEntryDetail)),
      );

  GameCollectionLocalizations l10nOf(WidgetTester tester) =>
      GameCollectionLocalizations.of(
        tester.element(find.byType(CollectionEntryDetail)),
      );

  /// Whether [bloc] is closed, once a close begun on the test's clock has
  /// had real time to take. Measured: on fake time alone `Bloc.close` never
  /// gets as far as closing, so `isClosed` would read false either way.
  Future<bool> closed(WidgetTester tester, CollectionEntryBloc bloc) async {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    return bloc.isClosed;
  }

  /// The focus node of the button keyed [key]: the one its label sits under.
  FocusNode focusOf(WidgetTester tester, Key key, String label) => Focus.of(
    tester.element(
      find.descendant(of: find.byKey(key), matching: find.text(label)),
    ),
  );

  /// Holds the removal open until the returned completer completes.
  Completer<({String syncQueueId, RemoveFromCollectionOperation operation})?>
  holdRemoval() {
    final held =
        Completer<
          ({String syncQueueId, RemoveFromCollectionOperation operation})?
        >();
    when(() => repository.removeFromCollection('gc_1'))
        .thenAnswer((_) => held.future);
    return held;
  }

  Future<void> tapInView(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, Key field, String text) async {
    await tester.ensureVisible(find.byKey(field));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(field), text);
    await tester.pumpAndSettle();
  }

  Future<void> openSheet(WidgetTester tester) async {
    await tester.tap(find.byKey(CollectionEntryScreen.editKey));
    await tester.pumpAndSettle();
    expect(find.byKey(EditCollectionEntrySheet.sheetKey), findsOneWidget);
  }

  Future<void> submit(WidgetTester tester) =>
      tapInView(tester, find.byKey(EditCollectionEntrySheet.submitKey));

  /// Opens the sheet and submits a change to the comment, with the update held
  /// open until the returned completer completes. Pumps rather than settles:
  /// the submit spins while the save is out.
  Future<Completer<_Updated>> submitHeld(WidgetTester tester) async {
    final held = Completer<_Updated>();
    when(callUpdate).thenAnswer((_) => held.future);
    await openSheet(tester);
    await type(tester, EditCollectionEntrySheet.commentKey, 'better');
    await tester.ensureVisible(find.byKey(EditCollectionEntrySheet.submitKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(EditCollectionEntrySheet.submitKey));
    await tester.pump();
    await tester.pump();
    expect(blocOf(tester).state.action, CollectionEntryAction.saving);
    return held;
  }

  /// Submits a change to the comment from the open sheet, with the update
  /// held open, and dismisses the sheet by its barrier.
  Future<Completer<_Updated>> submitHeldThenDismiss(WidgetTester tester) async {
    final held = await submitHeld(tester);

    // Dismissed by its barrier while the save is still out.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.byKey(EditCollectionEntrySheet.sheetKey), findsNothing);
    return held;
  }

  Future<void> confirmRemove(WidgetTester tester) async {
    await tester.tap(find.byKey(CollectionEntryScreen.removeKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(RemoveFromCollectionDialog.confirmKey));
    await tester.pumpAndSettle();
  }

  Finder snackBarText(String text) =>
      find.descendant(of: find.byType(SnackBar), matching: find.text(text));

  group('the entry', () {
    testWidgets('shows the summary and every field', (tester) async {
      await show(tester);

      expect(find.text('Wingspan'), findsOneWidget);
      expect(find.text('Asia'), findsOneWidget);
      expect(find.text('Board game'), findsOneWidget);
      expect(
        tester.widget<BgeThumbnail>(find.byType(BgeThumbnail)).url,
        _thumbnailUrl,
      );
      expect(find.text('Physical'), findsOneWidget);
      expect(find.text('Copies (2)'), findsOneWidget);
      // Once, as the section's heading.
      expect(find.text('2 copies'), findsNothing);
      expect(find.text('7/10'), findsOneWidget);
      expect(find.text('Favorite'), findsOneWidget);
      expect(find.text('Would play again'), findsOneWidget);
      expect(find.text('12 plays'), findsOneWidget);
      expect(find.text('Last played Mar 14, 2026'), findsOneWidget);
      expect(find.text('Best with five.'), findsOneWidget);
    });

    testWidgets("the cover draws the game's whole image, not a crop", (
      tester,
    ) async {
      await show(tester);

      expect(
        tester.widget<BgeThumbnail>(find.byType(BgeThumbnail)).whole,
        isTrue,
      );
    });

    testWidgets("shows each field's empty value", (tester) async {
      await show(tester, item: bareRow());

      expect(find.text('Wingspan'), findsOneWidget);
      expect(find.text('Digital'), findsOneWidget);
      expect(find.text('Copies (1)'), findsOneWidget);
      expect(find.text('No rating'), findsOneWidget);
      // Said only when true: an entry that isn't a favorite says nothing
      // about it, as the list's row doesn't.
      expect(find.text('Favorite'), findsNothing);
      expect(find.text('Would play again'), findsNothing);
      expect(find.text('No plays recorded'), findsOneWidget);
      expect(find.text('Not played yet'), findsOneWidget);
      expect(find.text('No comment'), findsOneWidget);
    });

    testWidgets('shows a spinner, named for a screen reader, until the entry '
        'is read', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(app(screen()));

      expect(find.byKey(CollectionEntryScreen.loadingKey), findsOneWidget);
      expect(
        find.semantics.byLabel(l10nOf(tester).collectionEntryLoading),
        findsOne,
      );
      expect(find.byKey(CollectionEntryScreen.editKey), findsNothing);
      expect(find.byKey(CollectionEntryScreen.removeKey), findsNothing);
      semantics.dispose();
    });

    testWidgets('"Game details" calls onOpenGame with the item\'s gameId', (
      tester,
    ) async {
      final opened = <String>[];
      await show(tester, onOpenGame: (_, gameId) => opened.add(gameId));

      await tapInView(tester, find.byKey(CollectionEntryScreen.gameDetailsKey));

      expect(opened, ['g-wingspan']);
      expect(find.text('Game details'), findsOneWidget);
    });

    testWidgets('"Game details" is absent without onOpenGame', (tester) async {
      await show(tester);

      expect(find.byKey(CollectionEntryScreen.gameDetailsKey), findsNothing);
    });

    testWidgets("a row calls onOpenCopy with its copy's id", (tester) async {
      final opened = <String>[];
      copies.add(const [CollectionCopy(id: 'c1'), CollectionCopy(id: 'c2')]);
      await show(tester, onOpenCopy: (_, copyId) => opened.add(copyId));

      await tapInView(tester, find.text('Copy 2'));

      expect(opened, ['c2']);
    });

    testWidgets('a row opens nothing without onOpenCopy', (tester) async {
      copies.add(const [CollectionCopy(id: 'c1')]);
      await show(tester, item: bareRow());

      expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNull);
    });

    testWidgets('the copies fill in as they are cached', (tester) async {
      const note = 'Copy details appear once your collection has refreshed.';
      copies.add(const []);
      await show(tester);
      expect(find.text(note), findsOneWidget);

      copies.add(const [CollectionCopy(id: 'c1'), CollectionCopy(id: 'c2')]);
      await tester.pumpAndSettle();

      expect(find.text('Copy 2'), findsOneWidget);
      expect(find.text(note), findsNothing);
    });

    testWidgets('gone shows the gone state with no Edit or Remove', (
      tester,
    ) async {
      await showPushed(tester);
      expect(find.byKey(CollectionEntryScreen.editKey), findsOneWidget);

      // Removed on another device: the row watch answers null.
      watch.add(null);
      await tester.pumpAndSettle();

      expect(find.byKey(CollectionEntryScreen.goneKey), findsOneWidget);
      // Named, from the row the bloc keeps, so the user knows what went.
      expect(find.text('Wingspan'), findsOneWidget);
      expect(find.text('No longer in your collection'), findsOneWidget);
      expect(
        find.text('It was removed, perhaps on another device.'),
        findsOneWidget,
      );
      expect(find.byKey(CollectionEntryScreen.editKey), findsNothing);
      expect(find.byKey(CollectionEntryScreen.removeKey), findsNothing);
      expect(find.byKey(CollectionEntryScreen.loadingKey), findsNothing);
      // Not popped: the user reads why it went.
      expect(find.byType(CollectionEntryScreen), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('not in the cache yet is loading while the hydrate runs, and '
        'gone once it lands without it', (tester) async {
      final hydration = StreamController<Hydration>();
      addTearDown(hydration.close);
      hydration.add(const Hydration(state: HydrationState.running));
      watch.add(null);
      await tester.pumpWidget(
        app(
          CollectionEntryScreen(
            repository: repository,
            sender: sender,
            session: lease,
            entryId: 'gc_1',
            hydration: hydration.stream,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byKey(CollectionEntryScreen.loadingKey), findsOneWidget);
      expect(find.byKey(CollectionEntryScreen.goneKey), findsNothing);

      hydration.add(
        const Hydration(state: HydrationState.refreshed, everRefreshed: true),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(CollectionEntryScreen.goneKey), findsOneWidget);
      expect(find.byKey(CollectionEntryScreen.loadingKey), findsNothing);
    });

    testWidgets('removed elsewhere with the sheet open, a save fails in the '
        'sheet rather than throwing', (tester) async {
      when(callUpdate).thenThrow(StateError('not in the collection'));
      await show(tester);
      await openSheet(tester);

      watch.add(null);
      await tester.pumpAndSettle();
      await type(tester, EditCollectionEntrySheet.commentKey, 'better');
      await submit(tester);

      expect(tester.takeException(), isNull);
      expect(find.byKey(EditCollectionEntrySheet.sheetKey), findsOneWidget);
      expect(find.text(_saveFailedCopy), findsOneWidget);
      // Why, rather than to try again: a retry can't succeed.
      expect(find.text(_saveFailedGoneCopy), findsOneWidget);
      expect(find.text('Nothing was changed. Try again.'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);

      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.byKey(CollectionEntryScreen.goneKey), findsOneWidget);
      expect(find.byKey(CollectionEntryScreen.editKey), findsNothing);
    });

    // The failure is the screen (STYLE_GUIDE §4, "Error and outcome
    // surfaces"): `BgeErrorState`, with a retry.
    testWidgets('error is the error state, whose retry watches the entry '
        'again', (tester) async {
      final again = StreamController<GameCollectionListItem?>();
      addTearDown(() => unawaited(again.close()));
      final watches = [watch, again];
      when(() => repository.watchCollectionListItem('gc_1'))
          .thenAnswer((_) => watches.removeAt(0).stream);
      watch.addError(StateError('the read failed'));
      await tester.pumpWidget(app(screen()));
      await tester.pumpAndSettle();

      final error = find.byKey(CollectionEntryScreen.errorKey);
      expect(error, findsOneWidget);
      expect(tester.widget(error), isA<BgeErrorState>());
      expect(find.text("Couldn't load this entry."), findsOneWidget);
      expect(
        find.text('Try again, or go back to your collection.'),
        findsOneWidget,
      );
      expect(find.byKey(CollectionEntryScreen.editKey), findsNothing);
      expect(find.byKey(CollectionEntryScreen.removeKey), findsNothing);

      await tester.tap(find.byKey(CollectionEntryScreen.retryKey));
      await tester.pump();
      expect(find.byKey(CollectionEntryScreen.loadingKey), findsOneWidget);

      again.add(fullRow());
      await tester.pumpAndSettle();

      verify(() => repository.watchCollectionListItem('gc_1')).called(2);
      expect(error, findsNothing);
      expect(find.text('12 plays'), findsOneWidget);
      expect(find.byKey(CollectionEntryScreen.editKey), findsOneWidget);
    });
  });

  group('an edit', () {
    testWidgets('Edit opens the sheet, and a synced save says "Saved"', (
      tester,
    ) async {
      await show(tester);
      await openSheet(tester);

      await type(tester, EditCollectionEntrySheet.commentKey, 'better');
      await submit(tester);

      verify(
        () => repository.updateCollectionEntry(id: 'gc_1', comment: 'better'),
      ).called(1);
      expect(find.byKey(EditCollectionEntrySheet.sheetKey), findsNothing);
      expect(snackBarText(_savedCopy), findsOneWidget);
      expect(blocOf(tester).state.action, CollectionEntryAction.idle);
    });

    for (final (name, delivery, copy) in [
      (
        'a queued save says it will sync',
        const SyncNotClaimed(),
        _savedQueuedCopy,
      ),
      (
        'a refused save says the server refused it',
        SyncParked(Exception('rejected')),
        _refusedCopy,
      ),
    ]) {
      testWidgets(name, (tester) async {
        when(() => sender.deliver(any(), any()))
            .thenAnswer((_) async => delivery);
        await show(tester);
        await openSheet(tester);

        await type(tester, EditCollectionEntrySheet.commentKey, 'better');
        await submit(tester);

        expect(snackBarText(copy), findsOneWidget);
        expect(blocOf(tester).state.action, CollectionEntryAction.idle);
      });
    }

    testWidgets('a save with nothing changed says nothing', (tester) async {
      await show(tester);
      await openSheet(tester);

      await submit(tester);

      verifyNever(callUpdate);
      expect(find.byKey(EditCollectionEntrySheet.sheetKey), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(blocOf(tester).state.action, CollectionEntryAction.idle);
    });

    testWidgets("a save that fails with the sheet open is the sheet's to "
        'show', (tester) async {
      when(callUpdate).thenThrow(StateError('disposed'));
      await show(tester);
      await openSheet(tester);

      await type(tester, EditCollectionEntrySheet.commentKey, 'better');
      await submit(tester);

      expect(find.byKey(EditCollectionEntrySheet.sheetKey), findsOneWidget);
      expect(find.text(_saveFailedCopy), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('the sheet dismissed mid-save, then the save fails, shows the '
        'failure SnackBar', (tester) async {
      final semantics = tester.ensureSemantics();
      await show(tester);
      final l10n = l10nOf(tester);
      final held = await submitHeldThenDismiss(tester);

      // Edit and Remove wait for the save: a second sheet would not be the
      // one that submitted. They stay, held, and Edit says what is under
      // way (STYLE_GUIDE §5, "Disable, don't hide").
      expect(find.byKey(CollectionEntryScreen.editKey), findsOneWidget);
      expect(find.byKey(CollectionEntryScreen.removeKey), findsOneWidget);
      expect(
        find.semantics.byLabel(l10n.editCollectionInProgress).evaluate().single,
        isSemantics(
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          isLiveRegion: true,
          isFocusable: true,
          hasTapAction: false,
        ),
      );
      expect(
        find.semantics.byLabel(l10n.collectionEntryRemove).evaluate().single,
        isSemantics(
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          isFocusable: true,
          hasTapAction: false,
        ),
      );
      await tester.tap(find.byKey(CollectionEntryScreen.editKey));
      await tester.tap(find.byKey(CollectionEntryScreen.removeKey));
      await tester.pumpAndSettle();
      expect(find.byKey(EditCollectionEntrySheet.sheetKey), findsNothing);
      expect(find.byType(RemoveFromCollectionDialog), findsNothing);

      held.completeError(StateError('disposed'));
      await tester.pumpAndSettle();

      expect(snackBarText(_saveFailedCopy), findsOneWidget);
      expect(blocOf(tester).state.action, CollectionEntryAction.idle);
      expect(
        find.semantics.byLabel(l10n.collectionEntryEdit).evaluate().single,
        isSemantics(
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
      await tester.tap(find.byKey(CollectionEntryScreen.editKey));
      await tester.pumpAndSettle();
      expect(find.byKey(EditCollectionEntrySheet.sheetKey), findsOneWidget);
      semantics.dispose();
    });

    // As #45's dismissed add is: the outcome outlives the screen.
    testWidgets('left mid-save, a save that then fails is said over the page '
        'beneath', (tester) async {
      await showPushed(tester);
      final held = await submitHeldThenDismiss(tester);
      final bloc = blocOf(tester);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(CollectionEntryScreen), findsNothing);
      // Kept for the save still under way.
      expect(await closed(tester, bloc), isFalse);

      held.completeError(StateError('disposed'));
      await tester.pumpAndSettle();

      expect(find.text(_listCopy), findsOneWidget);
      expect(snackBarText(_saveFailedCopy), findsOneWidget);
      expect(await closed(tester, bloc), isTrue);
    });

    testWidgets('left mid-save, a save that then lands is said too', (
      tester,
    ) async {
      await showPushed(tester);
      final held = await submitHeldThenDismiss(tester);
      final bloc = blocOf(tester);

      await tester.pageBack();
      await tester.pumpAndSettle();

      held.complete((
        entry: listItem('gc_1').entry,
        syncQueueId: 'sq_1',
        operation: _updateOp,
      ));
      await tester.pumpAndSettle();

      expect(find.text(_listCopy), findsOneWidget);
      expect(snackBarText(_savedCopy), findsOneWidget);
      expect(await closed(tester, bloc), isTrue);
    });

    testWidgets('left with nothing under way, the bloc closes with the '
        'screen', (tester) async {
      await showPushed(tester);
      final bloc = blocOf(tester);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(await closed(tester, bloc), isTrue);
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('a removal', () {
    testWidgets('Remove asks, and cancel does nothing', (tester) async {
      await show(tester);

      await tester.tap(find.byKey(CollectionEntryScreen.removeKey));
      await tester.pumpAndSettle();
      expect(find.text('Remove Wingspan?'), findsOneWidget);

      await tester.tap(find.byKey(RemoveFromCollectionDialog.cancelKey));
      await tester.pumpAndSettle();

      verifyNever(() => repository.removeFromCollection(any()));
      expect(find.byType(RemoveFromCollectionDialog), findsNothing);
      expect(find.text('Wingspan'), findsOneWidget);
      expect(find.byKey(CollectionEntryScreen.removeKey), findsOneWidget);
    });

    testWidgets('confirm removes, pops the route and shows "Removed {title}"', (
      tester,
    ) async {
      await showPushed(tester);

      await confirmRemove(tester);

      verify(() => repository.removeFromCollection('gc_1')).called(1);
      expect(find.byType(CollectionEntryScreen), findsNothing);
      expect(find.text(_listCopy), findsOneWidget);
      expect(snackBarText(_removedCopy), findsOneWidget);
    });

    /// Every removal that was queued, as the repository was asked for it.
    List<(GameRemovalReason?, PartialDate?)> removals() {
      final captured = verify(
        () => repository.removeFromCollection(
          'gc_1',
          reason: captureAny(named: 'reason'),
          removedOn: captureAny(named: 'removedOn'),
        ),
      ).captured;
      return [
        for (var i = 0; i < captured.length; i += 2)
          (
            captured[i] as GameRemovalReason?,
            captured[i + 1] as PartialDate?,
          ),
      ];
    }

    void answerAnyRemoval() => when(
      () => repository.removeFromCollection(
        'gc_1',
        reason: any(named: 'reason'),
        removedOn: any(named: 'removedOn'),
      ),
    ).thenAnswer((_) async => (syncQueueId: 'sq_2', operation: _removeOp));

    Future<void> openRemove(WidgetTester tester) async {
      await tester.tap(find.byKey(CollectionEntryScreen.removeKey));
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

    final precisionKey = PartialDateField.precisionKey(
      RemoveFromCollectionDialog.removedOn,
    );
    final yearKey = PartialDateField.yearKey(
      RemoveFromCollectionDialog.removedOn,
    );

    testWidgets('says why and when, as the dialog was told', (tester) async {
      answerAnyRemoval();
      await showPushed(tester);
      await openRemove(tester);
      await pick(tester, RemoveFromCollectionDialog.reasonKey, 'Traded');
      await pick(tester, precisionKey, 'Year');
      await type(tester, yearKey, '2019');
      await tapInView(
        tester,
        find.byKey(RemoveFromCollectionDialog.confirmKey),
      );

      expect(removals(), [(GameRemovalReason.traded, PartialDate.year(2019))]);
      expect(find.byType(CollectionEntryScreen), findsNothing);
    });

    // Only a date the user gave is sent as one: one they didn't can go out
    // without it, where the server refuses it.
    testWidgets('gives no date where nobody changed the one it started with', (
      tester,
    ) async {
      answerAnyRemoval();
      await showPushed(tester);
      await openRemove(tester);
      await pick(tester, RemoveFromCollectionDialog.reasonKey, 'Lost');
      await tapInView(
        tester,
        find.byKey(RemoveFromCollectionDialog.confirmKey),
      );

      expect(removals(), [(GameRemovalReason.lost, null)]);
    });

    GameCollectionListItem owning(int quantity) =>
        listItem('gc_1', title: 'Wingspan', quantity: quantity);

    // The copies owned, whether or not this device holds each of them.
    for (final (quantity, held) in [
      (1, const [CollectionCopy(id: 'c1')]),
      (2, const [CollectionCopy(id: 'c1')]),
      (3, const <CollectionCopy>[]),
    ]) {
      testWidgets('says it takes all $quantity, with ${held.length} held', (
        tester,
      ) async {
        copies.add(held);
        await showPushed(tester, item: owning(quantity));
        await openRemove(tester);

        expect(
          find.textContaining('This removes'),
          quantity == 1 ? findsNothing : findsOneWidget,
        );
        if (quantity > 1) {
          expect(
            find.text('This removes all $quantity of your copies.'),
            findsOneWidget,
          );
        }
      });
    }

    testWidgets('says what it takes as that changes under the dialog', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await showPushed(tester, item: owning(2));
      await openRemove(tester);
      watch.add(owning(3));
      await tester.pumpAndSettle();

      expect(
        find.semantics.byPredicate(
          (node) =>
              node.label == 'This removes all 3 of your copies.' &&
              node.getSemanticsData().flagsCollection.isLiveRegion,
        ),
        findsOne,
      );
      semantics.dispose();
    });

    testWidgets('is refused before any of the copies here was acquired', (
      tester,
    ) async {
      answerAnyRemoval();
      copies.add([
        CollectionCopy(id: 'c1', acquiredOn: PartialDate.year(2018)),
        CollectionCopy(id: 'c2', acquiredOn: PartialDate.month(2020, 3)),
        const CollectionCopy(id: 'c3'),
      ]);
      await showPushed(tester);
      await openRemove(tester);
      await pick(tester, precisionKey, 'Year');
      await type(tester, yearKey, '2019');
      await tapInView(
        tester,
        find.byKey(RemoveFromCollectionDialog.confirmKey),
      );

      expect(
        find.text('You got one of your copies later: March 2020.'),
        findsOneWidget,
      );
      verifyNever(
        () => repository.removeFromCollection(
          any(),
          reason: any(named: 'reason'),
          removedOn: any(named: 'removedOn'),
        ),
      );

      await type(tester, yearKey, '2020');
      await tapInView(
        tester,
        find.byKey(RemoveFromCollectionDialog.confirmKey),
      );
      expect(removals(), [(null, PartialDate.year(2020))]);
    });

    testWidgets('a second press on Remove, and on its confirm, removes once', (
      tester,
    ) async {
      final held = holdRemoval();
      await showPushed(tester);
      final l10n = l10nOf(tester);
      focusOf(
        tester,
        CollectionEntryScreen.removeKey,
        l10n.collectionEntryRemove,
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(RemoveFromCollectionDialog), findsOneWidget);

      tester.widget<TextButton>(
          find.byKey(RemoveFromCollectionDialog.confirmKey),
        )
        ..onPressed!()
        ..onPressed!();
      await tester.pumpAndSettle();
      expect(find.byType(RemoveFromCollectionDialog), findsNothing);
      expect(find.byType(CollectionEntryScreen), findsOneWidget);

      held.complete((syncQueueId: 'sq_2', operation: _removeOp));
      await tester.pumpAndSettle();
      verify(() => repository.removeFromCollection('gc_1')).called(1);
      expect(find.text(_listCopy), findsOneWidget);
    });

    testWidgets('a Tabletop · Digital entry can be removed (#797)', (
      tester,
    ) async {
      await showPushed(
        tester,
        item: listItem(
          'gc_1',
          gameId: 'g-wingspan',
          title: 'Wingspan',
          platformName: 'Tabletop',
          platformType: PlatformType.tabletop,
          medium: GameMedium.digital,
        ),
      );

      await confirmRemove(tester);

      verify(() => repository.removeFromCollection('gc_1')).called(1);
      expect(find.byType(CollectionEntryScreen), findsNothing);
      expect(snackBarText(_removedCopy), findsOneWidget);
    });

    testWidgets('while it is under way, Edit and Remove are held, Remove says '
        "it is removing, and the removal's own vanishing row isn't shown as "
        'gone', (tester) async {
      final semantics = tester.ensureSemantics();
      final held = holdRemoval();
      await showPushed(tester);
      final l10n = l10nOf(tester);

      await confirmRemove(tester);
      expect(blocOf(tester).state.action, CollectionEntryAction.removing);
      watch.add(null);
      await tester.pumpAndSettle();

      // In place, read as disabled, and doing nothing (STYLE_GUIDE §5,
      // "Disable, don't hide").
      expect(
        find.descendant(
          of: find.byKey(CollectionEntryScreen.removeKey),
          matching: find.text(l10n.collectionEntryRemoving),
        ),
        findsOneWidget,
      );
      expect(
        find.semantics.byLabel(l10n.collectionEntryRemoving).evaluate().single,
        isSemantics(
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          isLiveRegion: true,
          isFocusable: true,
          hasTapAction: false,
        ),
      );
      expect(
        find.semantics.byLabel(l10n.collectionEntryEdit).evaluate().single,
        isSemantics(
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          isFocusable: true,
          hasTapAction: false,
        ),
      );
      await tester.tap(find.byKey(CollectionEntryScreen.editKey));
      await tester.tap(find.byKey(CollectionEntryScreen.removeKey));
      await tester.pumpAndSettle();
      expect(find.byKey(EditCollectionEntrySheet.sheetKey), findsNothing);
      expect(find.byType(RemoveFromCollectionDialog), findsNothing);
      verify(() => repository.removeFromCollection('gc_1')).called(1);

      expect(find.byKey(CollectionEntryScreen.goneKey), findsNothing);
      expect(find.text('Wingspan'), findsOneWidget);

      held.complete((syncQueueId: 'sq_2', operation: _removeOp));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // As it is on its way out.
      expect(blocOf(tester).state.action, CollectionEntryAction.removed);
      expect(find.text(l10n.collectionEntryRemoving), findsOneWidget);
      await tester.pumpAndSettle();

      expect(find.byType(CollectionEntryScreen), findsNothing);
      expect(snackBarText(_removedCopy), findsOneWidget);
      semantics.dispose();
    });

    // Measured: the dialog hands the focus back to Remove when it closes,
    // and Remove, held rather than disabled, keeps it.
    testWidgets('keyboard focus on Remove stays on it through the confirm '
        'and the removal', (tester) async {
      final semantics = tester.ensureSemantics();
      final held = holdRemoval();
      await showPushed(tester);
      final l10n = l10nOf(tester);
      final remove = focusOf(
        tester,
        CollectionEntryScreen.removeKey,
        l10n.collectionEntryRemove,
      )..requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(RemoveFromCollectionDialog), findsOneWidget);
      await tester.tap(find.byKey(RemoveFromCollectionDialog.confirmKey));
      await tester.pumpAndSettle();

      expect(blocOf(tester).state.action, CollectionEntryAction.removing);
      expect(remove.hasPrimaryFocus, isTrue);
      expect(
        find.semantics.byLabel(l10n.collectionEntryRemoving).evaluate().single,
        isSemantics(isButton: true, isEnabled: false, isFocused: true),
      );

      held.complete((syncQueueId: 'sq_2', operation: _removeOp));
      await tester.pumpAndSettle();
      expect(find.byType(CollectionEntryScreen), findsNothing);
      semantics.dispose();
    });

    // A page opened over the detail mid-removal would keep the removal from
    // closing it, and leave it showing the removed entry as live.
    testWidgets('"Game details" is held while it is under way, so the '
        'removal still closes the screen', (tester) async {
      final semantics = tester.ensureSemantics();
      final held = holdRemoval();
      final opened = <String>[];
      await showPushed(tester, onOpenGame: (_, gameId) => opened.add(gameId));
      final l10n = l10nOf(tester);

      await confirmRemove(tester);
      await tapInView(tester, find.byKey(CollectionEntryScreen.gameDetailsKey));

      expect(opened, isEmpty);
      expect(
        find.semantics
            .byLabel(l10n.collectionEntryGameDetails)
            .evaluate()
            .single,
        isSemantics(
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          isFocusable: true,
          hasTapAction: false,
        ),
      );

      held.complete((syncQueueId: 'sq_2', operation: _removeOp));
      await tester.pumpAndSettle();

      expect(find.byType(CollectionEntryScreen), findsNothing);
      expect(snackBarText(_removedCopy), findsOneWidget);
      semantics.dispose();
    });

    // The same for a copy's page.
    testWidgets('a copy is held while it is under way, so the removal still '
        'closes the screen', (tester) async {
      final semantics = tester.ensureSemantics();
      final held = holdRemoval();
      final opened = <String>[];
      copies.add(const [CollectionCopy(id: 'c1'), CollectionCopy(id: 'c2')]);
      await showPushed(tester, onOpenCopy: (_, copyId) => opened.add(copyId));

      await confirmRemove(tester);
      await tapInView(tester, find.text('Copy 2'));

      expect(opened, isEmpty);
      expect(
        find.semantics.byLabel('Copy 2 of 2').evaluate().single,
        isSemantics(
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          isFocusable: true,
          hasTapAction: false,
        ),
      );

      held.complete((syncQueueId: 'sq_2', operation: _removeOp));
      await tester.pumpAndSettle();

      expect(find.byType(CollectionEntryScreen), findsNothing);
      expect(snackBarText(_removedCopy), findsOneWidget);
      semantics.dispose();
    });

    // "Add a copy", pressed first, reads its currency before its sheet is up.
    testWidgets('no sheet opens over it to add a copy, its currency read '
        'meanwhile', (tester) async {
      final reading = Completer<String?>();
      when(repository.lastCopyCurrency).thenAnswer((_) => reading.future);
      final held = holdRemoval();
      await showPushed(tester);
      await tapInView(tester, find.byKey(CopiesSection.addKey));
      await confirmRemove(tester);
      expect(blocOf(tester).state.action, CollectionEntryAction.removing);

      reading.complete('USD');
      await tester.pumpAndSettle();
      expect(find.byKey(CopyForm.sheetKey), findsNothing);

      held.complete((syncQueueId: 'sq_2', operation: _removeOp));
      await tester.pumpAndSettle();
      expect(find.byType(CollectionEntryScreen), findsNothing);
      expect(snackBarText(_removedCopy), findsOneWidget);
    });

    testWidgets('a sheet opens to add a copy once one has failed, its currency '
        'read by then', (tester) async {
      final reading = Completer<String?>();
      when(repository.lastCopyCurrency).thenAnswer((_) => reading.future);
      when(() => repository.removeFromCollection('gc_1'))
          .thenThrow(StateError('disposed'));
      await showPushed(tester);
      await tapInView(tester, find.byKey(CopiesSection.addKey));
      await confirmRemove(tester);

      reading.complete('USD');
      await tester.pumpAndSettle();
      expect(find.byKey(CopyForm.sheetKey), findsOneWidget);
    });

    // The removal takes the copies with the row, and the screen shows them
    // until it closes.
    testWidgets("its own copies going isn't shown as copies not cached", (
      tester,
    ) async {
      final held = holdRemoval();
      copies.add(const [CollectionCopy(id: 'c1'), CollectionCopy(id: 'c2')]);
      await showPushed(tester);

      await confirmRemove(tester);
      copies.add(const []);
      watch.add(null);
      await tester.pumpAndSettle();

      expect(find.text('Copy 2'), findsOneWidget);
      expect(
        find.text('Copy details appear once your collection has refreshed.'),
        findsNothing,
      );

      held.complete((syncQueueId: 'sq_2', operation: _removeOp));
      await tester.pumpAndSettle();
      expect(find.byType(CollectionEntryScreen), findsNothing);
    });

    testWidgets('one that lands while another route covers the screen is '
        'said there, and the screen stays, gone, with nothing held', (
      tester,
    ) async {
      final held = holdRemoval();
      await showPushed(tester);
      await confirmRemove(tester);
      expect(blocOf(tester).state.action, CollectionEntryAction.removing);

      // Pushed from outside the screen, which holds its own ways out.
      Navigator.of(tester.element(find.byType(CollectionEntryDetail))).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              Scaffold(appBar: AppBar(), body: const Text(_coveringCopy)),
        ),
      );
      await tester.pumpAndSettle();

      watch.add(null);
      held.complete((syncQueueId: 'sq_2', operation: _removeOp));
      await tester.pumpAndSettle();

      // Nothing was popped: the covering page is still on top.
      expect(find.text(_coveringCopy), findsOneWidget);
      expect(snackBarText(_removedCopy), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(CollectionEntryScreen), findsOneWidget);
      expect(find.byKey(CollectionEntryScreen.goneKey), findsOneWidget);
      expect(find.byKey(CollectionEntryScreen.editKey), findsNothing);

      // Added again elsewhere: the same row comes back, and nothing is held.
      watch.add(fullRow());
      await tester.pumpAndSettle();
      expect(blocOf(tester).state.action, CollectionEntryAction.idle);
      await openSheet(tester);
    });

    // As #45's dismissed add is: the outcome outlives the screen.
    testWidgets('left mid-removal, the removal is still said over the page '
        'beneath, which stays', (tester) async {
      final held = holdRemoval();
      await showPushed(tester);
      await confirmRemove(tester);
      final bloc = blocOf(tester);
      expect(bloc.state.action, CollectionEntryAction.removing);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(CollectionEntryScreen), findsNothing);
      expect(await closed(tester, bloc), isFalse);

      held.complete((syncQueueId: 'sq_2', operation: _removeOp));
      await tester.pumpAndSettle();

      // Nothing more was popped.
      expect(find.text(_listCopy), findsOneWidget);
      expect(snackBarText(_removedCopy), findsOneWidget);
      expect(await closed(tester, bloc), isTrue);
    });

    testWidgets('a removal left mid-flight says nothing once the session has '
        'ended', (tester) async {
      final held = holdRemoval();
      await showPushed(tester);
      await confirmRemove(tester);
      final bloc = blocOf(tester);
      expect(bloc.state.action, CollectionEntryAction.removing);

      await tester.pageBack();
      await tester.pumpAndSettle();
      lease.isLive = false;

      held.complete((syncQueueId: 'sq_2', operation: _removeOp));
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsNothing);
      // Still closed: ending the session skips the message, not the close.
      expect(await closed(tester, bloc), isTrue);
    });

    for (final (name, answer, copy) in [
      (
        'a queued removal says it will sync',
        () async => (syncQueueId: 'sq_2', operation: _removeOp),
        _removedQueuedCopy,
      ),
      (
        'an entry already removed says it was removed',
        () async => null,
        _removedCopy,
      ),
    ]) {
      testWidgets(name, (tester) async {
        when(() => sender.deliver(any(), any()))
            .thenAnswer((_) async => const SyncNotClaimed());
        when(() => repository.removeFromCollection('gc_1'))
            .thenAnswer((_) => answer());
        await showPushed(tester);

        await confirmRemove(tester);

        expect(find.byType(CollectionEntryScreen), findsNothing);
        expect(snackBarText(copy), findsOneWidget);
      });
    }

    testWidgets('a refused removal says the server refused it', (tester) async {
      when(() => sender.deliver(any(), any()))
          .thenAnswer((_) async => SyncParked(Exception('rejected')));
      await showPushed(tester);

      await confirmRemove(tester);

      expect(find.byType(CollectionEntryScreen), findsNothing);
      expect(snackBarText(_refusedCopy), findsOneWidget);
    });

    testWidgets('a failed removal stays and shows the failure', (tester) async {
      when(() => repository.removeFromCollection('gc_1'))
          .thenThrow(StateError('disposed'));
      await showPushed(tester);

      await confirmRemove(tester);

      expect(find.byType(CollectionEntryScreen), findsOneWidget);
      expect(snackBarText(_removeFailedCopy), findsOneWidget);
      expect(find.text('Wingspan'), findsOneWidget);
      expect(find.byKey(CollectionEntryScreen.editKey), findsOneWidget);
      expect(find.byKey(CollectionEntryScreen.removeKey), findsOneWidget);
      expect(blocOf(tester).state.action, CollectionEntryAction.idle);
    });
  });

  // A copy's own page covers this one as it removes the copy, and with the
  // last one closes both.
  group('while a page covers it', () {
    void cover(WidgetTester tester) =>
        Navigator.of(tester.element(find.byType(CollectionEntryDetail))).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                Scaffold(appBar: AppBar(), body: const Text(_coveringCopy)),
          ),
        );

    Finder goneState() =>
        find.byKey(CollectionEntryScreen.goneKey, skipOffstage: false);

    testWidgets('the entry going is not shown, nor said, if both close', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      copies.add(const [CollectionCopy(id: 'c1')]);
      await showPushed(tester, onOpenCopy: (_, _) {});
      cover(tester);
      await tester.pumpAndSettle();

      watch.add(null);
      copies.add(const []);
      await tester.pumpAndSettle();
      expect(goneState(), findsNothing);

      Navigator.of(tester.element(find.text(_coveringCopy)))
        ..pop()
        ..pop();
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(goneState(), findsNothing);
        expect(
          find.semantics.byPredicate(
            (node) =>
                node.getSemanticsData().flagsCollection.isLiveRegion &&
                node.label.isNotEmpty,
          ),
          findsNothing,
        );
        // Its copy is on it as long as it is.
        expect(
          find.text('Copy 1', skipOffstage: false).evaluate().length,
          find
              .byType(CollectionEntryScreen, skipOffstage: false)
              .evaluate()
              .length,
        );
      }
      await tester.pumpAndSettle();
      expect(find.byType(CollectionEntryScreen), findsNothing);
      expect(find.text(_listCopy), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('the entry going is shown as that page closes alone', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await showPushed(tester);
      cover(tester);
      await tester.pumpAndSettle();
      watch.add(null);
      await tester.pumpAndSettle();

      await tester.pageBack();
      await tester.pump();
      expect(goneState(), findsOneWidget);
      await tester.pumpAndSettle();

      expect(
        find.semantics.byPredicate(
          (node) => node.getSemanticsData().flagsCollection.isLiveRegion,
        ),
        findsOne,
      );
      expect(find.byKey(CollectionEntryScreen.editKey), findsNothing);
      semantics.dispose();
    });

    testWidgets('one it was opened under is read, and stays if both close', (
      tester,
    ) async {
      // As a location that names a copy opens them together.
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          theme: BgeTheme.light(),
          localizationsDelegates:
              GameCollectionLocalizations.localizationsDelegates,
          supportedLocales: GameCollectionLocalizations.supportedLocales,
          home: const Scaffold(body: Text(_listCopy)),
        ),
      );
      navigator.currentState!
        ..push(MaterialPageRoute<void>(builder: (_) => screen()))
        ..push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text(_coveringCopy)),
          ),
        );
      await tester.pump();
      watch.add(fullRow());
      await tester.pumpAndSettle();
      watch.add(null);
      await tester.pumpAndSettle();

      navigator.currentState!
        ..pop()
        ..pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(goneState(), findsNothing);
      expect(
        find.byKey(CollectionEntryScreen.loadingKey, skipOffstage: false),
        findsNothing,
      );
      expect(find.text('Wingspan', skipOffstage: false), findsOneWidget);
      await tester.pumpAndSettle();
    });

    /// The copies' rows as they are drawn, covered or not.
    List<String?> rows(WidgetTester tester) => [
      for (final row in tester.widgetList<BgeOutlinedRow>(
        find.byType(BgeOutlinedRow, skipOffstage: false),
      ))
        tester
            .widget<Text>(
              find
                  .descendant(
                    of: find.byWidget(row, skipOffstage: false),
                    matching: find.byType(Text, skipOffstage: false),
                    skipOffstage: false,
                  )
                  .first,
            )
            .data,
    ];

    CollectionCopy edition(String id, String name) => CollectionCopy(
      id: id,
      release: CopyRelease(id: 'r-$id', editionName: name),
    );

    testWidgets('what it gains and what changes is drawn at once', (
      tester,
    ) async {
      copies.add([edition('c1', 'First')]);
      await showPushed(tester);
      cover(tester);
      await tester.pumpAndSettle();

      copies.add([edition('c1', 'First, again'), edition('c2', 'Second')]);
      watch.add(fullRow(comment: 'Best with two.'));
      await tester.pumpAndSettle();

      expect(rows(tester), ['First, again', 'Second']);
      expect(
        find.text('Best with two.', skipOffstage: false),
        findsOneWidget,
      );
    });

    testWidgets('a copy that goes is drawn where it was until then, and the '
        'others as they change', (tester) async {
      final a = edition('a', 'A');
      final b = edition('b', 'B');
      final c = edition('c', 'C');
      copies.add([a, b, c]);
      await showPushed(
        tester,
        item: listItem('gc_1', title: 'Wingspan', quantity: 3),
      );
      cover(tester);
      await tester.pumpAndSettle();

      // One goes as another changes.
      copies.add([a, edition('c', 'C, as new')]);
      watch.add(listItem('gc_1', title: 'Wingspan', quantity: 2));
      await tester.pumpAndSettle();
      expect(rows(tester), ['A', 'B', 'C, as new']);
      expect(find.text('Copies (3)', skipOffstage: false), findsOneWidget);
      expect(
        find.byKey(CopiesSection.notCachedKey, skipOffstage: false),
        findsNothing,
      );

      // Another changes later, one more arrives, and the first one goes.
      copies.add([edition('c', 'C, worn'), edition('d', 'D')]);
      await tester.pumpAndSettle();
      expect(rows(tester), ['A', 'B', 'C, worn', 'D']);

      // One comes back, as it is now.
      copies.add([
        edition('b', 'B, back'),
        edition('c', 'C, worn'),
        edition('d', 'D'),
      ]);
      await tester.pumpAndSettle();
      expect(rows(tester), ['A', 'B, back', 'C, worn', 'D']);

      await tester.pageBack();
      await tester.pump();
      expect(rows(tester), ['B, back', 'C, worn', 'D']);
      await tester.pumpAndSettle();
    });

    for (final (first, changes) in [
      (
        'listed',
        (int quantity, List<CollectionCopy> held) {
          copies.add(held);
          watch.add(listItem('gc_1', title: 'Wingspan', quantity: quantity));
        },
      ),
      (
        'counted',
        (int quantity, List<CollectionCopy> held) {
          watch.add(listItem('gc_1', title: 'Wingspan', quantity: quantity));
          copies.add(held);
        },
      ),
    ]) {
      testWidgets('a copy that goes is counted until then, and stands in for '
          'none that is not cached, whichever is $first first', (tester) async {
        final a = edition('a', 'A');
        final b = edition('b', 'B');
        void expectCopies(
          List<String> names, {
          required int owned,
          required bool notCached,
        }) {
          expect(rows(tester), names);
          expect(
            find.text('Copies ($owned)', skipOffstage: false),
            findsOneWidget,
          );
          expect(
            find.byKey(CopiesSection.notCachedKey, skipOffstage: false),
            notCached ? findsOneWidget : findsNothing,
          );
        }

        copies.add([a, b]);
        await showPushed(
          tester,
          item: listItem('gc_1', title: 'Wingspan', quantity: 3),
        );
        expectCopies(['A', 'B'], owned: 3, notCached: true);
        cover(tester);
        await tester.pumpAndSettle();

        changes(2, [a]);
        await tester.pumpAndSettle();
        expectCopies(['A', 'B'], owned: 3, notCached: true);

        // Both gone, and the one that isn't cached still owned.
        changes(1, const []);
        await tester.pumpAndSettle();
        expectCopies(['A', 'B'], owned: 3, notCached: true);

        // It is read, and the first one comes back.
        changes(2, [a, edition('c', 'C')]);
        await tester.pumpAndSettle();
        expectCopies(['A', 'B', 'C'], owned: 3, notCached: false);

        changes(3, [a, edition('c', 'C')]);
        await tester.pumpAndSettle();
        expectCopies(['A', 'B', 'C'], owned: 4, notCached: true);

        await tester.pageBack();
        await tester.pump();
        expectCopies(['A', 'C'], owned: 3, notCached: true);
        await tester.pumpAndSettle();
      });
    }

    testWidgets('a copy that goes and comes back under the id its add gave it '
        'is drawn once, and one that went stays after it', (tester) async {
      when(() => repository.reconciledCopyId(any())).thenReturn(null);
      copies.add([edition('local', 'Mine'), edition('b', 'B')]);
      await showPushed(tester);
      when(() => repository.reconciledCopyId('local')).thenReturn('server');
      copies.add([edition('server', 'Mine'), edition('b', 'B')]);
      await tester.pumpAndSettle();
      expect(
        find.byKey(CopiesSection.rowKey('local')),
        findsOneWidget,
        reason: 'it keeps its row as it moves',
      );
      cover(tester);
      await tester.pumpAndSettle();

      copies.add([edition('b', 'B')]);
      await tester.pumpAndSettle();
      expect(rows(tester), ['Mine', 'B']);

      // Its removal is discarded, say, and the other one is removed.
      copies.add([edition('server', 'Mine, back')]);
      await tester.pumpAndSettle();
      expect(rows(tester), ['Mine, back', 'B']);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(rows(tester), ['Mine, back']);
    });

    testWidgets('a copy that moves to the id its add gave it keeps its row', (
      tester,
    ) async {
      when(() => repository.reconciledCopyId(any())).thenReturn(null);
      copies.add([edition('local', 'Mine'), edition('b', 'B')]);
      await showPushed(tester);
      cover(tester);
      await tester.pumpAndSettle();

      when(() => repository.reconciledCopyId('local')).thenReturn('server');
      copies.add([edition('server', 'Mine, synced'), edition('b', 'B')]);
      await tester.pumpAndSettle();

      expect(rows(tester), ['Mine, synced', 'B']);
      expect(
        find.byKey(CopiesSection.rowKey('local'), skipOffstage: false),
        findsOneWidget,
      );
    });

    testWidgets('the last copy going is drawn until then, as is the entry', (
      tester,
    ) async {
      copies.add([edition('a', 'A')]);
      await showPushed(
        tester,
        item: listItem('gc_1', title: 'Wingspan'),
      );
      cover(tester);
      await tester.pumpAndSettle();

      copies.add(const []);
      await tester.pumpAndSettle();
      expect(rows(tester), ['A']);
      watch.add(null);
      await tester.pumpAndSettle();
      expect(rows(tester), ['A']);
      expect(goneState(), findsNothing);

      // It comes back with another copy, which is drawn beside it.
      watch.add(listItem('gc_1', title: 'Wingspan', rating: 9));
      copies.add([edition('b', 'B')]);
      await tester.pumpAndSettle();
      expect(rows(tester), ['A', 'B']);
      expect(find.text('9/10', skipOffstage: false), findsOneWidget);
    });

    // Hosted without its page, which makes a new detail as its view changes.
    testWidgets('an entry that had gone already and comes back is drawn as it '
        'is, with no row of before', (tester) async {
      final bloc = CollectionEntryBloc(
        repository: repository,
        sender: sender,
        entryId: 'gc_1',
      );
      addTearDown(bloc.close);
      copies.add([edition('a', 'A')]);
      watch.add(listItem('gc_1', title: 'Wingspan'));
      await tester.pumpWidget(
        app(
          Scaffold(
            body: BlocProvider<CollectionEntryBloc>.value(
              value: bloc,
              child: const SingleChildScrollView(
                child: CollectionEntryDetail(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      watch.add(null);
      await tester.pumpAndSettle();
      expect(goneState(), findsOneWidget);
      cover(tester);
      await tester.pumpAndSettle();

      copies.add([edition('b', 'B')]);
      watch.add(listItem('gc_1', title: 'Wingspan'));
      await tester.pumpAndSettle();

      expect(goneState(), findsNothing);
      expect(rows(tester), ['B']);
    });

    // The swipe shows the page beneath before it is let go.
    testWidgets('swiped part of the way back, it shows what it is now, and '
        'keeps a copy that went', (tester) async {
      copies.add([edition('a', 'Old edition'), edition('b', 'B')]);
      watch.add(fullRow());
      await tester.pumpWidget(
        MaterialApp(
          theme: BgeTheme.light().copyWith(platform: TargetPlatform.iOS),
          localizationsDelegates:
              GameCollectionLocalizations.localizationsDelegates,
          supportedLocales: GameCollectionLocalizations.supportedLocales,
          home: screen(onOpenCopy: (_, _) {}),
        ),
      );
      await tester.pumpAndSettle();
      cover(tester);
      await tester.pumpAndSettle();
      copies.add([edition('a', 'New edition')]);
      await tester.pumpAndSettle();

      final swipe = await tester.startGesture(const Offset(5, 300));
      await swipe.moveBy(const Offset(20, 0));
      await swipe.moveBy(const Offset(300, 0));
      await tester.pump();

      // On screen beneath the page that is being swiped off.
      expect(find.text(_coveringCopy), findsOneWidget);
      expect(find.text('New edition'), findsOneWidget);
      expect(find.text('Old edition'), findsNothing);
      expect(find.text('B'), findsOneWidget);

      await swipe.moveBy(const Offset(300, 0));
      await swipe.up();
      await tester.pumpAndSettle();
      expect(find.text(_coveringCopy), findsNothing);
      expect(find.text('New edition'), findsOneWidget);
      expect(find.text('B'), findsNothing);
    });

    testWidgets('what changes meanwhile is shown as it closes', (tester) async {
      copies.add(const [CollectionCopy(id: 'c1'), CollectionCopy(id: 'c2')]);
      await showPushed(tester);
      cover(tester);
      await tester.pumpAndSettle();
      watch.add(fullRow(comment: 'Best with two.'));
      copies.add(const [CollectionCopy(id: 'c2')]);
      await tester.pumpAndSettle();

      await tester.pageBack();
      await tester.pump();

      expect(find.text('Best with two.'), findsOneWidget);
      expect(find.text('Copy 2'), findsNothing);
      await tester.pumpAndSettle();
    });
  });

  group("as a copy's page closes, its copy removed there,", () {
    const three = [
      CollectionCopy(
        id: 'c1',
        release: CopyRelease(id: 'r1', releaseYear: 1),
      ),
      CollectionCopy(
        id: 'c2',
        release: CopyRelease(id: 'r2', releaseYear: 2),
      ),
      CollectionCopy(
        id: 'c3',
        release: CopyRelease(id: 'r3', releaseYear: 3),
      ),
    ];
    const pageCopy = 'A page of its own';

    /// The page the entry's copies open, one at a time.
    void openPage(BuildContext context, String copyId) =>
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text(pageCopy)),
          ),
        );

    Future<void> showThree(WidgetTester tester, {bool game = false}) async {
      copies.add(three);
      await showPushed(
        tester,
        onOpenCopy: openPage,
        onOpenGame: game ? (_, _) {} : null,
      );
    }

    FocusNode rowFocus(WidgetTester tester, String text) =>
        Focus.of(tester.element(find.text(text)));

    Future<void> openFromKey(WidgetTester tester, String row) async {
      await tester.ensureVisible(find.text(row));
      rowFocus(tester, row).requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text(pageCopy), findsOneWidget);
    }

    Future<void> close(WidgetTester tester) async {
      Navigator.of(tester.element(find.text(pageCopy))).pop();
      await tester.pumpAndSettle();
    }

    Future<void> removed(
      WidgetTester tester,
      List<CollectionCopy> left,
    ) async {
      copies.add(left);
      watch.add(fullRow());
      await tester.pumpAndSettle();
    }

    testWidgets('focus lands on the copy that takes its place', (tester) async {
      await showThree(tester);
      await openFromKey(tester, '2 edition');
      await removed(tester, [three[0], three[2]]);
      await close(tester);

      expect(rowFocus(tester, '3 edition').hasPrimaryFocus, isTrue);
    });

    testWidgets('focus lands on the copy before it, if it was the last', (
      tester,
    ) async {
      await showThree(tester);
      await openFromKey(tester, '3 edition');
      await removed(tester, [three[0], three[1]]);
      await close(tester);

      expect(rowFocus(tester, '2 edition').hasPrimaryFocus, isTrue);
    });

    testWidgets('focus lands there over what the page focused before', (
      tester,
    ) async {
      await showThree(tester, game: true);
      await tester.ensureVisible(
        find.byKey(CollectionEntryScreen.gameDetailsKey),
      );
      focusOf(
        tester,
        CollectionEntryScreen.gameDetailsKey,
        'Game details',
      ).requestFocus();
      await tester.pumpAndSettle();
      await openFromKey(tester, '2 edition');
      await removed(tester, [three[0], three[2]]);
      await close(tester);

      expect(rowFocus(tester, '3 edition').hasPrimaryFocus, isTrue);
    });

    // A screen reader's tap gives the row no focus.
    testWidgets('focus lands there for a row opened by a screen reader', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await showThree(tester);
      await tester.ensureVisible(find.text('2 edition'));
      await tester.pumpAndSettle();
      find.semantics
          .byLabel(RegExp('^Copy 2 of 3'))
          .evaluate()
          .single
          .owner!
          .performAction(
            find.semantics.byLabel(RegExp('^Copy 2 of 3')).evaluate().single.id,
            SemanticsAction.tap,
          );
      await tester.pumpAndSettle();
      expect(find.text(pageCopy), findsOneWidget);
      await removed(tester, [three[0], three[2]]);
      await close(tester);

      expect(rowFocus(tester, '3 edition').hasPrimaryFocus, isTrue);
      semantics.dispose();
    });

    testWidgets('focus lands on "Add a copy" where no copy is left here', (
      tester,
    ) async {
      await showThree(tester);
      await openFromKey(tester, '2 edition');
      await removed(tester, const []);
      await close(tester);

      expect(
        focusOf(tester, CopiesSection.addKey, 'Add a copy').hasPrimaryFocus,
        isTrue,
      );
    });

    testWidgets('focus goes back to the row where its copy stayed', (
      tester,
    ) async {
      await showThree(tester);
      await openFromKey(tester, '2 edition');
      await removed(tester, [three[1], three[2]]);
      await close(tester);

      expect(rowFocus(tester, '2 edition').hasPrimaryFocus, isTrue);

      // It is done with the row: gone later, with no focus on it, it moves
      // none.
      FocusManager.instance.primaryFocus!.enclosingScope!.requestScopeFocus();
      await tester.pumpAndSettle();
      await removed(tester, [three[2]]);
      expect(rowFocus(tester, '3 edition').hasPrimaryFocus, isFalse);
    });
  });

  // The shell ends a session in the same turn it routes away (sign-out, a
  // user switched in place), and a popped route stays mounted through its
  // exit. What settles there asks the screen's lease (#694), and is said as
  // it would be once the screen had gone (#464).
  group('an outcome that settles while the route is on its way out', () {
    /// Pops the screen and, in the same turn when [endSession], ends the
    /// session, then pumps 50 ms into the exit.
    Future<void> leave(WidgetTester tester, {bool endSession = false}) async {
      Navigator.of(tester.element(find.byType(CollectionEntryDetail))).pop();
      if (endSession) lease.isLive = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(CollectionEntryScreen), findsOneWidget);
    }

    /// The keys of the bars showing: a bar said again is a new key.
    Set<Key?> barKeys(WidgetTester tester) => {
      for (final bar in tester.widgetList<SnackBar>(find.byType(SnackBar)))
        bar.key,
    };

    /// Lets an answer just given reach the screen, still inside the exit.
    Future<void> answerInExit(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(CollectionEntryScreen), findsOneWidget);
    }

    /// Starts a removal, held until the returned function answers it.
    Future<void Function({required bool fails})> startRemoval(
      WidgetTester tester,
    ) async {
      final held = holdRemoval();
      await confirmRemove(tester);
      void answer({required bool fails}) => fails
          ? held.completeError(StateError('repository disposed'))
          : held.complete((syncQueueId: 'sq_2', operation: _removeOp));
      return answer;
    }

    /// Starts a save from the sheet and dismisses the sheet, held until the
    /// returned function answers it.
    Future<void Function({required bool fails})> startSave(
      WidgetTester tester,
    ) async {
      final held = await submitHeldThenDismiss(tester);
      void answer({required bool fails}) => fails
          ? held.completeError(StateError('repository disposed'))
          : held.complete((
              entry: listItem('gc_1').entry,
              syncQueueId: 'sq_1',
              operation: _updateOp,
            ));
      return answer;
    }

    for (final (name, start, fails) in [
      ('a removal that fails', startRemoval, true),
      ('a removal that lands', startRemoval, false),
      ('a save that fails', startSave, true),
      ('a save that lands', startSave, false),
    ]) {
      testWidgets('$name after the session ended there says nothing, and the '
          'bloc still closes', (tester) async {
        await showPushed(tester);
        final answer = await start(tester);
        final bloc = blocOf(tester);

        await leave(tester, endSession: true);
        answer(fails: fails);
        await answerInExit(tester);

        expect(find.byType(SnackBar), findsNothing);
        await tester.pumpAndSettle();
        expect(find.byType(CollectionEntryScreen), findsNothing);
        expect(find.text(_listCopy), findsOneWidget);
        expect(find.byType(SnackBar), findsNothing);
        expect(await closed(tester, bloc), isTrue);
      });
    }

    for (final (name, start, fails, copy) in [
      ('a removal that fails', startRemoval, true, _removeFailedCopy),
      ('a removal that lands', startRemoval, false, _removedCopy),
      ('a save that fails', startSave, true, _saveFailedCopy),
      ('a save that lands', startSave, false, _savedCopy),
    ]) {
      testWidgets('$name there is said once, over the page beneath, which '
          'stays', (tester) async {
        await showPushed(tester);
        final answer = await start(tester);
        final bloc = blocOf(tester);

        await leave(tester);
        answer(fails: fails);
        await answerInExit(tester);

        // One bar, drawn in both pages' scaffolds while the exit runs.
        expect(snackBarText(copy), findsWidgets);
        final said = barKeys(tester);
        expect(said, hasLength(1));
        await tester.pumpAndSettle();
        // Nothing more was popped, and the bar is the one said in the exit:
        // the screen's dispose said nothing more.
        expect(find.byType(CollectionEntryScreen), findsNothing);
        expect(find.text(_listCopy), findsOneWidget);
        expect(snackBarText(copy), findsOneWidget);
        expect(barKeys(tester), said);
        expect(await closed(tester, bloc), isTrue);
      });
    }
  });

  testWidgets('lays out at 320dp and 2x text', (tester) async {
    useViewSize(tester, const Size(320, 640));
    const comment =
        'Best with five, and better with the Oceania expansion on the '
        'table beside it.';
    copies.add([
      CollectionCopy(id: 'c1', acquiredOn: PartialDate.month(2019, 3)),
    ]);
    // Pushed, as the list opens it, so the app bar has its back button.
    await showPushed(
      tester,
      item: fullRow(comment: comment),
      onOpenGame: (_, _) {},
      textScaler: const TextScaler.linear(2),
    );

    expect(tester.takeException(), isNull);
    for (final text in [
      'Wingspan',
      'Asia',
      'Board game',
      'Physical',
      'Copies (2)',
      'Copy 1',
      'Acquired March 2019',
      'Copy details appear once your collection has refreshed.',
      '7/10',
      'Favorite',
      'Would play again',
      '12 plays',
      'Last played Mar 14, 2026',
      comment,
      'Game details',
    ]) {
      final finder = find.text(text);
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: text);
      // Inside the screen.
      final rect = tester.getRect(finder);
      expect(rect.left, greaterThanOrEqualTo(0), reason: text);
      expect(rect.right, lessThanOrEqualTo(320), reason: text);
    }
    // Wrapped, not cut short: the comment takes more than one line.
    final commentStyle = tester.widget<Text>(find.text(comment));
    expect(commentStyle.maxLines, isNull);
    expect(
      tester.getSize(find.text(comment)).height,
      greaterThan(tester.getSize(find.text('7/10')).height),
    );

    // The app bar names no section, which was cut to "C…" here. Its
    // actions are wholly on screen, beside the back button rather than over
    // it, and each one's label inside its button. (This test's font draws
    // every glyph an em wide, so here a label can be ellipsized where a
    // device's font fits it whole; its node keeps the whole label.)
    expect(find.text('Collection'), findsNothing);
    final back = tester.getRect(find.byType(BackButton));
    void expectActionsOnScreen(String state) {
      for (final key in [
        CollectionEntryScreen.editKey,
        CollectionEntryScreen.removeKey,
      ]) {
        final reason = '$key, $state';
        final button = tester.getRect(find.byKey(key));
        expect(button.left, greaterThanOrEqualTo(back.right), reason: reason);
        expect(button.right, lessThanOrEqualTo(320), reason: reason);
        expect(button.top, greaterThanOrEqualTo(0), reason: reason);
        expect(button.bottom, lessThanOrEqualTo(back.bottom), reason: reason);
        final label = tester.getRect(
          find.descendant(of: find.byKey(key), matching: find.byType(Text)),
        );
        expect(label.left, greaterThanOrEqualTo(button.left), reason: reason);
        expect(label.right, lessThanOrEqualTo(button.right), reason: reason);
      }
    }

    expectActionsOnScreen('at rest');

    // And with the longer label a removal shows.
    holdRemoval();
    await tester.tap(find.byKey(CollectionEntryScreen.removeKey));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(RemoveFromCollectionDialog.confirmKey),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(RemoveFromCollectionDialog.confirmKey));
    await tester.pumpAndSettle();
    expect(blocOf(tester).state.action, CollectionEntryAction.removing);
    expect(tester.takeException(), isNull);
    expectActionsOnScreen('removing');
  });

  testWidgets('the title is a header, and Edit and Remove are named buttons', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await show(tester);

    expect(
      find.semantics.byLabel('Wingspan').evaluate().single,
      isSemantics(isHeader: true),
    );
    // Named by their label, not a tooltip, which VoiceOver doesn't read as a
    // name.
    for (final label in ['Edit', 'Remove']) {
      expect(
        find.semantics.byLabel(label).evaluate().single,
        isSemantics(
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          hasTapAction: true,
        ),
        reason: label,
      );
    }
    // The rating is read as words, not "seven slash ten".
    expect(find.semantics.byLabel('Rated 7 out of 10'), findsOne);
    // A line whose text alone doesn't say what it is says so aloud.
    for (final spoken in [
      'Platform: Board game',
      'Format: Physical',
      'Your comment: Best with five.',
    ]) {
      expect(find.semantics.byLabel(spoken), findsOne, reason: spoken);
    }
    semantics.dispose();
  });

  // With no app bar title, the game's heading is the first header, and nothing
  // empty stands in for the title.
  testWidgets("the game's title and its copies are the screen's only "
      'headings', (tester) async {
    final semantics = tester.ensureSemantics();
    await show(tester);

    final headers = find.semantics.byFlag(SemanticsFlag.isHeader).evaluate();
    expect(headers.map((node) => node.getSemanticsData().label), [
      'Wingspan',
      'Copies (2)',
    ]);
    semantics.dispose();
  });

  group('accessibility audit', () {
    /// Pushes the screen in [theme] over a page, as the list opens it, so
    /// its app bar has the back button, with whatever the watch has been
    /// given. Pumps through the push rather than settling: a read that
    /// never answers spins.
    Future<void> push(WidgetTester tester, ThemeData theme) async {
      await tester.pumpWidget(app(opener(), theme: theme));
      await tester.tap(find.byKey(_openKey));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    /// [showPushed] in [theme], over [item] (Wingspan, fully set, by
    /// default), with "Game details" when [gameDetails].
    Future<void> Function(WidgetTester, ThemeData) pushed({
      GameCollectionListItem? item,
      bool gameDetails = false,
      List<CollectionCopy>? held,
    }) => (tester, theme) {
      if (held != null) copies.add(held);
      return showPushed(
        tester,
        theme: theme,
        item: item,
        onOpenGame: gameDetails ? (_, _) {} : null,
        onOpenCopy: held == null ? null : (_, _) {},
      );
    };

    final twoCopies = [
      CollectionCopy(
        id: 'c1',
        release: const CopyRelease(
          id: 'r1',
          editionName: 'Deluxe Edition',
          releaseYear: 2019,
        ),
        condition: GameCondition.veryGood,
        acquiredOn: PartialDate.day(2020, 3, 2),
      ),
      const CollectionCopy(id: 'c2', isLocalOnly: true),
    ];

    final sheet = find.byKey(EditCollectionEntrySheet.sheetKey);
    final dialog = find.byType(RemoveFromCollectionDialog);

    /// The view made tall enough to hold the page whole, then [open], whose
    /// pop-up [of] no longer scrolls either (#50).
    Future<void> openWhole(
      WidgetTester tester,
      Finder of,
      Future<void> Function(WidgetTester tester) open,
    ) async {
      await useWholePage(tester);
      expectWholePage(tester);
      await open(tester);
      expectWholePage(tester, within: of);
    }

    /// Opens the sheet, changes the comment and submits a save that fails.
    Future<void> submitFailing(WidgetTester tester) async {
      when(callUpdate).thenThrow(StateError('disposed'));
      await openSheet(tester);
      await type(tester, EditCollectionEntrySheet.commentKey, 'better');
      await submit(tester);
      expect(find.text(_saveFailedCopy), findsOneWidget);
    }

    Future<void> openDialog(WidgetTester tester) async {
      await tester.tap(find.byKey(CollectionEntryScreen.removeKey));
      await tester.pumpAndSettle();
      expect(find.text('Remove Wingspan?'), findsOneWidget);
    }

    // The watch never answers, so the spinner never settles.
    auditScreen(
      'loading',
      pump: push,
      settle: false,
      arrange: (tester) async {
        expect(find.byKey(CollectionEntryScreen.loadingKey), findsOneWidget);
        expect(find.byKey(CollectionEntryScreen.editKey), findsNothing);
      },
    );

    // Removed on another device: named, from the row the bloc keeps.
    auditScreen(
      'gone',
      pump: pushed(),
      arrange: (tester) async {
        watch.add(null);
        await tester.pumpAndSettle();
        expect(find.byKey(CollectionEntryScreen.goneKey), findsOneWidget);
        expect(find.text('Wingspan'), findsOneWidget);
        expect(find.byKey(CollectionEntryScreen.editKey), findsNothing);
      },
    );

    /// The first read fails, and the screen pushes over it.
    Future<void> pushFailing(WidgetTester tester, ThemeData theme) {
      watch.addError(StateError('the read failed'));
      return push(tester, theme);
    }

    Future<void> expectError(WidgetTester tester) async {
      await tester.pumpAndSettle();
      expect(find.byKey(CollectionEntryScreen.errorKey), findsOneWidget);
      expect(find.byKey(CollectionEntryScreen.retryKey), findsOneWidget);
    }

    auditScreen('error, with retry', pump: pushFailing, arrange: expectError);

    // At 320dp × 2.0 Try again sits on the view's bottom edge, where the
    // tap-target check skips it (#50).
    auditScreen(
      'error, with retry, scrolled to the end',
      pump: pushFailing,
      arrange: (tester) async {
        await expectError(tester);
        await scrollPageToEnd(tester);
      },
    );

    // Each field's empty value, quiet, and the way to the game's page.
    void expectEveryFieldEmpty() {
      expect(find.byKey(CollectionEntryScreen.gameDetailsKey), findsOneWidget);
      expect(find.text('No rating'), findsOneWidget);
      expect(find.text('No comment'), findsOneWidget);
    }

    void expectEveryFieldSet() {
      expect(find.text('Would play again'), findsOneWidget);
      expect(find.text('Best with five.'), findsOneWidget);
    }

    auditScreen(
      'ready, every field empty, with Game details',
      pump: pushed(item: bareRow(), gameDetails: true),
      arrange: (tester) async => expectEveryFieldEmpty(),
    );

    // At 320dp × 2.0 the page runs 436dp past its view. Audited in a view
    // tall enough to hold it. The scrolled-under bar is audited below.
    auditScreen(
      'ready, every field empty, whole page',
      pump: pushed(item: bareRow(), gameDetails: true),
      arrange: (tester) async {
        expectEveryFieldEmpty();
        await useWholePage(tester);
        expectWholePage(tester);
      },
    );

    // Every field set, where the composition has no catalog to open.
    auditScreen(
      'ready, every field set',
      pump: pushed(),
      arrange: (tester) async {
        expectEveryFieldSet();
        expect(find.byKey(CollectionEntryScreen.gameDetailsKey), findsNothing);
      },
    );

    // Content scrolled under the app bar raises it to surfaceContainer and
    // the bar keeps no tint (#802), so Edit and Remove hold 4.5:1 on it.
    auditScreen(
      'ready, scrolled to the end',
      pump: pushed(gameDetails: true),
      arrange: (tester) async {
        expectEveryFieldSet();
        await scrollPageToEnd(tester);
        expect(find.text('Best with five.').hitTestable(), findsOneWidget);
      },
    );

    // What runs below the fold at 320dp × 2.0 (689dp) is audited in a view
    // tall enough to hold it, with nothing scrolled under the app bar.
    auditScreen(
      'ready, every field set, whole page',
      pump: pushed(gameDetails: true),
      arrange: (tester) async {
        expectEveryFieldSet();
        expect(
          find.byKey(CollectionEntryScreen.gameDetailsKey),
          findsOneWidget,
        );
        await useWholePage(tester);
        expectWholePage(tester);
      },
    );

    void expectCopies() {
      expect(find.text('Copies (2)'), findsOneWidget);
      expect(find.text('Deluxe Edition (2019)'), findsOneWidget);
      expect(find.text('Copy 2'), findsOneWidget);
    }

    auditScreen(
      'ready, its copies, scrolled to the end',
      pump: pushed(gameDetails: true, held: twoCopies),
      arrange: (tester) async {
        expectCopies();
        await scrollPageToEnd(tester);
        expect(find.text('Copy 2').hitTestable(), findsOneWidget);
      },
    );

    auditScreen(
      'ready, its copies, whole page',
      pump: pushed(gameDetails: true, held: twoCopies),
      arrange: (tester) async {
        expectCopies();
        await useWholePage(tester);
        expectWholePage(tester);
      },
    );

    // The sheet dismissed by the system's back with its save still out:
    // Edit says so, and both wait.
    auditScreen(
      'saving',
      pump: pushed(),
      arrange: (tester) async {
        await submitHeld(tester);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(sheet, findsNothing);
        expect(
          find.descendant(
            of: find.byKey(CollectionEntryScreen.editKey),
            matching: find.text('Saving…'),
          ),
          findsOneWidget,
        );
      },
    );

    // Remove says so, and Edit, "Game details" and the copies wait.
    auditScreen(
      'removing',
      pump: pushed(gameDetails: true, held: twoCopies),
      arrange: (tester) async {
        holdRemoval();
        await confirmRemove(tester);
        expect(
          find.descendant(
            of: find.byKey(CollectionEntryScreen.removeKey),
            matching: find.text('Removing…'),
          ),
          findsOneWidget,
        );
        expect(blocOf(tester).state.action, CollectionEntryAction.removing);
      },
    );

    auditScreen(
      'removing, whole page',
      pump: pushed(gameDetails: true, held: twoCopies),
      arrange: (tester) async {
        await useWholePage(tester);
        expectWholePage(tester);
        holdRemoval();
        await confirmRemove(tester);
        expect(
          find.descendant(
            of: find.byKey(CollectionEntryScreen.removeKey),
            matching: find.text('Removing…'),
          ),
          findsOneWidget,
        );
        expect(blocOf(tester).state.action, CollectionEntryAction.removing);
      },
    );

    // The removal failed: said in a SnackBar, and the screen stays.
    auditScreen(
      'a failed removal',
      pump: pushed(),
      arrange: (tester) async {
        when(() => repository.removeFromCollection('gc_1'))
            .thenThrow(StateError('disposed'));
        await confirmRemove(tester);
        expect(snackBarText(_removeFailedCopy), findsOneWidget);
        expect(find.byKey(CollectionEntryScreen.removeKey), findsOneWidget);
      },
    );

    auditScreen('edit sheet open', pump: pushed(), arrange: openSheet);

    auditScreen(
      'edit sheet open, whole page',
      pump: pushed(),
      arrange: (tester) => openWhole(tester, sheet, openSheet),
    );

    auditScreen(
      'edit sheet, save failed, whole page',
      pump: pushed(),
      arrange: (tester) => openWhole(tester, sheet, submitFailing),
    );

    final ratingItem = find.widgetWithText(MenuItemButton, '1 out of 10');

    /// Opens the sheet and its rating menu, which offers "No rating" beside 1
    /// to 10, on a rated entry too.
    Future<void> openRatingMenu(WidgetTester tester) async {
      await openSheet(tester);
      await tapInView(tester, find.byKey(EditCollectionEntrySheet.ratingKey));
      expect(find.widgetWithText(MenuItemButton, 'No rating'), findsOneWidget);
      expect(ratingItem, findsOneWidget);
    }

    auditScreen(
      'edit sheet, rating menu open',
      pump: pushed(item: bareRow()),
      arrange: openRatingMenu,
    );

    auditScreen(
      'edit sheet, rating menu open on a rated entry',
      pump: pushed(),
      arrange: openRatingMenu,
    );

    // At 320dp × 2.0 the menu runs 68dp past its own fold, so "10 out of 10"
    // is in no view. Scrolled to its end, "No rating" is left a sliver high
    // under the menu's top edge, where the tap-target check measures it at
    // its clipped size, so the menu is audited whole instead (#50).
    auditScreen(
      'edit sheet, rating menu open, whole page',
      pump: pushed(item: bareRow()),
      arrange: (tester) async {
        await useWholePage(tester);
        expectWholePage(tester);
        await openRatingMenu(tester);
        // The menu's own scroll, round its items.
        expectWholePage(
          tester,
          within: find
              .ancestor(of: ratingItem, matching: find.byType(Scrollable))
              .first,
        );
        expect(find.text('10 out of 10').hitTestable(), findsOneWidget);
      },
    );

    // The submit spins while the save is out.
    auditScreen(
      'edit sheet, saving, whole page',
      pump: pushed(),
      settle: false,
      arrange: (tester) async {
        await useWholePage(tester);
        expectWholePage(tester);
        await submitHeld(tester);
        expectWholePage(tester, within: sheet);
      },
    );

    auditScreen('remove dialog open', pump: pushed(), arrange: openDialog);

    auditScreen(
      'remove dialog open, whole page',
      pump: pushed(),
      arrange: (tester) => openWhole(tester, dialog, openDialog),
    );
  });
}
