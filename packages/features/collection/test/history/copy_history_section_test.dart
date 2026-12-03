import 'dart:async';

import 'package:bge_test_support/session.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/history/copy_history_section.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/fake_copies.dart';
import '../support/list_items.dart';

class _MockRepository extends Mock implements GameCollectionRepository {}

class _MockSender extends Mock implements SyncOperationSender {}

class _MockRemote extends Mock implements GameCollectionRemoteDataSource {}

class _MockCorrections extends Mock implements CopyCorrections {}

const _offlineReason = "You're offline. Connect to change this.";
const _takeBack = 'I never had this copy';
const _undo = 'Undo taking it back';
const _lastCopy =
    'This is your only copy. Add the right one first, or remove the game.';
const _copyLimit = 'You already have 100 copies of this.';

final CollectionCopy _owned = CollectionCopy(
  id: 'c1',
  release: const CopyRelease(id: 'r1', editionName: 'Deluxe'),
  condition: GameCondition.good,
  acquiredOn: PartialDate.month(2019, 3),
);

final CollectionCopy _sold = _owned.copyWith(
  removedAt: DateTime.utc(2026, 5, 1, 10),
  removedOn: PartialDate.month(2024, 6),
  removeReason: GameRemovalReason.sold,
);

final CollectionCopy _takenBack = _owned.copyWith(
  retractedAt: DateTime.utc(2026, 5, 2),
);

CopyRevision _version(int n, {bool removed = false}) => CopyRevision(
  id: 'rev_$n',
  createdAt: DateTime.utc(2026, 4, 2).add(Duration(minutes: n)),
  values: CollectionCopy(
    id: 'c1',
    condition: GameCondition.values[n % GameCondition.values.length],
    acquiredOn: PartialDate.year(2000 + n % 20),
    pricePaid: Money(amount: 100 * n, currency: 'USD'),
    removedAt: removed ? DateTime.utc(2025) : null,
    removedOn: removed ? PartialDate.year(2025) : null,
  ),
);

GameCollectionRemotePermanentException _refused(
  CollectionErrorCode? code, {
  int status = 409,
}) => GameCollectionRemotePermanentException(
  'refused',
  statusCode: status,
  code: code,
);

/// Pins a copy's history on its page (#1134): "I never had this copy" and its
/// undo, Earlier versions with a restore each, what each code says, and that
/// the page stays on a copy that leaves the store, or was never in it.
void main() {
  late _MockRepository repository;
  late _MockCorrections corrections;
  late StreamController<GameCollectionListItem?> entries;
  late FakeCopies copies;
  late ValueNotifier<bool> offline;

  setUp(() {
    repository = _MockRepository();
    corrections = _MockCorrections();
    entries = StreamController<GameCollectionListItem?>();
    copies = FakeCopies();
    offline = ValueNotifier(false);
    when(
      () => repository.watchCollectionListItem('gc_1'),
    ).thenAnswer((_) => entries.stream);
    when(() => repository.watchCopies('gc_1'))
        .thenAnswer((_) => copies.watch());
    when(() => repository.reconciledCopyId(any())).thenReturn(null);
    when(() => repository.reconciledCollectionEntryId(any())).thenReturn(null);
    when(
      () => corrections.versionsOf('gc_1', 'c1'),
    ).thenAnswer((_) async => [_version(2), _version(1, removed: true)]);
  });

  tearDown(() {
    unawaited(entries.close());
    unawaited(copies.close());
    offline.dispose();
  });

  /// Answers a take-back of `c1` with [copy], which the store then lets go of.
  void answerTakeBack(CollectionCopy copy) =>
      when(
        () => corrections.takeBack(
          'gc_1',
          'c1',
          answered: any(named: 'answered'),
        ),
      ).thenAnswer((invocation) async {
        (invocation.namedArguments[#answered] as void Function(CollectionCopy)?)
            ?.call(copy);
        copies.add(const []);
        return copy;
      });

  Widget app(Widget home, {ThemeData? theme}) => MaterialApp(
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
    home: home,
  );

  Widget screen({PastCopy? past}) => CopyScreen(
    repository: repository,
    remote: _MockRemote(),
    sender: _MockSender(),
    session: FakeSessionLease(),
    entryId: 'gc_1',
    copyId: 'c1',
    closeWithEntry: (_) => fail('nothing is removed here'),
    corrections: corrections,
    past: past,
  );

  /// A view tall enough to build every version a test gives: they are built
  /// as they come into view. An audit sizes its own.
  void tall(WidgetTester tester) {
    tester.view.physicalSize = const Size(800, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  /// The page over [held], as the store holds it.
  Future<void> show(
    WidgetTester tester,
    CollectionCopy held, {
    ThemeData? theme,
    bool lazy = false,
  }) async {
    if (theme == null && !lazy) tall(tester);
    entries.add(listItem('gc_1', title: 'Wingspan', quantity: 2));
    copies.add([held]);
    await tester.pumpWidget(app(screen(), theme: theme));
    await tester.pumpAndSettle();
  }

  /// The page over [copy], opened from "Past copies": the store holds the
  /// entry, and not the copy.
  Future<void> showPast(
    WidgetTester tester,
    CollectionCopy copy, {
    ThemeData? theme,
  }) async {
    if (theme == null) tall(tester);
    entries.add(listItem('gc_1', title: 'Wingspan'));
    copies.add(const [CollectionCopy(id: 'another')]);
    await tester.pumpWidget(
      app(
        screen(
          past: PastCopy(
            copy: copy,
            title: 'Wingspan',
            platformName: 'Board game',
            medium: GameMedium.physical,
          ),
        ),
        theme: theme,
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder correction() => find.byKey(CopyScreen.correctionKey);

  String? correctionLabel(WidgetTester tester) =>
      (tester.widget<OutlinedButton>(correction()).child! as Text).data;

  Future<void> press(WidgetTester tester, Finder button) async {
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  Future<void> takeBack(WidgetTester tester) async {
    await press(tester, correction());
    await tester.tap(find.byKey(CopyScreen.takeBackConfirmKey));
    await tester.pumpAndSettle();
  }

  String? outcome(WidgetTester tester) {
    final banner = find.byType(BgeInlineBanner);
    if (banner.evaluate().isEmpty) return null;
    return tester.widget<BgeInlineBanner>(banner).message;
  }

  group('I never had this copy', () {
    testWidgets('is asked first, and the page stays on the copy, offering '
        'its undo in the same place', (tester) async {
      answerTakeBack(_takenBack);
      await show(tester, _owned);
      expect(correctionLabel(tester), _takeBack);
      final button = tester.element(correction());

      await takeBack(tester);

      verify(
        () => corrections.takeBack(
          'gc_1',
          'c1',
          answered: any(named: 'answered'),
        ),
      ).called(1);
      expect(find.byKey(CopyScreen.goneKey), findsNothing);
      expect(find.text('Taken back'), findsOneWidget);
      expect(correctionLabel(tester), _undo);
      expect(tester.element(correction()), same(button));
      expect(find.byKey(CopyScreen.editKey), findsNothing);
      expect(find.byKey(CopyScreen.removeKey), findsNothing);
      expect(
        outcome(tester),
        'Taken back. This copy no longer counts as one you had.',
      );
    });

    // A screen reader says the route's name as the dialog opens (#762).
    testWidgets("asks in a dialog its route names by what it asks", (
      tester,
    ) async {
      await show(tester, _owned);

      await press(tester, correction());

      routeNameNode(tester, 'You never had this copy?');
    });

    testWidgets('cancelled, sends nothing', (tester) async {
      await show(tester, _owned);

      await press(tester, correction());
      await tester.tap(find.byKey(CopyScreen.takeBackCancelKey));
      await tester.pumpAndSettle();

      verifyNever(
        () => corrections.takeBack(
          any(),
          any(),
          answered: any(named: 'answered'),
        ),
      );
    });

    testWidgets("of a copy that hasn't synced is unavailable, says why, and "
        'no version is asked for', (tester) async {
      await show(tester, _owned.copyWith(isLocalOnly: true));

      expect(
        find.text('You can take this copy back once it has synced.'),
        findsOneWidget,
      );
      expect(tester.widget<OutlinedButton>(correction()).onPressed, isNull);
      expect(
        find.text('Earlier versions appear once this copy has synced.'),
        findsOneWidget,
      );
      verifyNever(() => corrections.versionsOf(any(), any()));
    });
  });

  group("each code's message", () {
    testWidgets('COLLECTION_LAST_COPY', (tester) async {
      when(
        () => corrections.takeBack(
          'gc_1',
          'c1',
          answered: any(named: 'answered'),
        ),
      ).thenThrow(_refused(CollectionErrorCode.lastCopy));
      await show(tester, _owned);

      await takeBack(tester);

      expect(outcome(tester), _lastCopy);
      // Still the store's, still owned.
      expect(correctionLabel(tester), _takeBack);
    });

    testWidgets('COLLECTION_COPY_LIMIT_REACHED', (tester) async {
      when(
        () => corrections.undoTakeBack(
          'gc_1',
          'c1',
          answered: any(named: 'answered'),
        ),
      ).thenThrow(_refused(CollectionErrorCode.copyLimitReached));
      await showPast(tester, _takenBack);

      await press(tester, correction());

      expect(outcome(tester), _copyLimit);
    });

    testWidgets('COLLECTION_REVISION_NOT_FOUND reloads the list', (
      tester,
    ) async {
      when(
        () => corrections.restore(
          'gc_1',
          'c1',
          'rev_2',
          answered: any(named: 'answered'),
        ),
      ).thenThrow(_refused(CollectionErrorCode.revisionNotFound, status: 404));
      await show(tester, _owned);
      when(
        () => corrections.versionsOf('gc_1', 'c1'),
      ).thenAnswer((_) async => [_version(1, removed: true)]);

      await press(tester, find.byKey(CopyHistorySection.restoreKey('rev_2')));

      expect(
        outcome(tester),
        'That version is no longer there. The list has been read again.',
      );
      expect(find.byKey(CopyHistorySection.restoreKey('rev_2')), findsNothing);
      expect(find.text('Version 1 of 1'), findsOneWidget);
    });

    testWidgets('a 403 on a restore is a refusal, sent once', (tester) async {
      when(
        () => corrections.restore(
          'gc_1',
          'c1',
          'rev_1',
          answered: any(named: 'answered'),
        ),
      ).thenThrow(_refused(null, status: 403));
      await show(tester, _owned);

      await press(tester, find.byKey(CopyHistorySection.restoreKey('rev_1')));

      expect(outcome(tester), "You aren't allowed to make this change.");
      verify(
        () => corrections.restore(
          'gc_1',
          'c1',
          'rev_1',
          answered: any(named: 'answered'),
        ),
      ).called(1);
    });

    testWidgets('no answer says it may be tried again', (tester) async {
      when(
        () => corrections.takeBack(
          'gc_1',
          'c1',
          answered: any(named: 'answered'),
        ),
      ).thenThrow(const GameCollectionRemoteTransientException('down'));
      await show(tester, _owned);

      await takeBack(tester);

      expect(
        outcome(tester),
        "Couldn't confirm the change. Check your connection and try again.",
      );
    });
  });

  testWidgets('Dismiss puts the outcome away, and hands its focus to what it '
      'answered', (tester) async {
    answerTakeBack(_takenBack);
    await show(tester, _owned);
    await takeBack(tester);
    final dismiss = find.byKey(CopyScreen.outcomeDismissKey);
    Focus.of(tester.element(find.text('Dismiss'))).requestFocus();
    await tester.pumpAndSettle();

    await tester.tap(dismiss);
    await tester.pumpAndSettle();

    expect(find.byType(BgeInlineBanner), findsNothing);
    expect(Focus.of(tester.element(find.text(_undo))).hasPrimaryFocus, isTrue);
  });

  group('a copy opened from Past copies', () {
    testWidgets("shows the server's copy, what became of it, and only what "
        'applies', (tester) async {
      await showPast(tester, _sold);

      expect(find.text('Wingspan'), findsOneWidget);
      expect(find.text('Removed June 2024 · Sold'), findsOneWidget);
      expect(find.text('Deluxe'), findsOneWidget);
      expect(find.byKey(CopyScreen.editKey), findsNothing);
      expect(find.byKey(CopyScreen.removeKey), findsNothing);
      expect(correctionLabel(tester), _takeBack);
      expect(find.byKey(CopyScreen.goneKey), findsNothing);
      expect(find.text('Version 1 of 2'), findsOneWidget);
    });

    testWidgets('a taken-back copy offers only the undo', (tester) async {
      await showPast(tester, _takenBack);

      expect(correctionLabel(tester), _undo);
      expect(
        find.text('Undo taking this copy back to restore a version.'),
        findsOneWidget,
      );
      for (final id in ['rev_1', 'rev_2']) {
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(CopyHistorySection.restoreKey(id)),
              )
              .onPressed,
          isNull,
        );
      }
    });

    testWidgets("one brought back by its undo is the store's again", (
      tester,
    ) async {
      when(
        () => corrections.undoTakeBack(
          'gc_1',
          'c1',
          answered: any(named: 'answered'),
        ),
      ).thenAnswer((invocation) async {
        (invocation.namedArguments[#answered]
            as void Function(
              CollectionCopy,
            ))(_owned);
        copies.add([_owned]);
        return _owned;
      });
      await showPast(tester, _takenBack);
      final button = tester.element(correction());

      await press(tester, correction());

      expect(find.byKey(CopyScreen.editKey), findsOneWidget);
      expect(correctionLabel(tester), _takeBack);
      expect(tester.element(correction()), same(button));
      expect(outcome(tester), 'Undone. This copy counts again.');
    });
  });

  testWidgets('a restore that removes the copy keeps the page on it', (
    tester,
  ) async {
    when(
      () => corrections.restore(
        'gc_1',
        'c1',
        'rev_1',
        answered: any(named: 'answered'),
      ),
    ).thenAnswer((invocation) async {
      (invocation.namedArguments[#answered] as void Function(CollectionCopy))(
        _sold,
      );
      copies.add(const []);
      return _sold;
    });
    await show(tester, _owned);

    await press(tester, find.byKey(CopyHistorySection.restoreKey('rev_1')));

    expect(find.byKey(CopyScreen.goneKey), findsNothing);
    expect(find.text('Removed June 2024 · Sold'), findsOneWidget);
    expect(outcome(tester), 'Version restored.');
    verify(() => corrections.versionsOf('gc_1', 'c1')).called(2);
  });

  group('a copy the page has no word of', () {
    /// The page opened by its location: no seed, and a store that holds the
    /// entry as [item], or none, and not the copy.
    Future<void> showUnseeded(
      WidgetTester tester, {
      GameCollectionListItem? item,
    }) async {
      tall(tester);
      entries.add(item);
      copies.add(const [CollectionCopy(id: 'another')]);
      await tester.pumpWidget(app(screen()));
      await tester.pumpAndSettle();
    }

    testWidgets('is read from the server once, and shown as it has it', (
      tester,
    ) async {
      when(
        () => corrections.copiesOf('gc_1'),
      ).thenAnswer((_) async => [const CollectionCopy(id: 'another'), _sold]);

      await showUnseeded(tester, item: listItem('gc_1', title: 'Wingspan'));

      verify(() => corrections.copiesOf('gc_1')).called(1);
      verifyNever(() => corrections.entryOf(any()));
      expect(find.byKey(CopyScreen.goneKey), findsNothing);
      expect(find.text('Wingspan'), findsOneWidget);
      expect(find.text('Removed June 2024 · Sold'), findsOneWidget);
      expect(correctionLabel(tester), _takeBack);
      expect(find.text('Version 1 of 2'), findsOneWidget);
    });

    testWidgets('with the game gone from the store too, names it from the '
        "server's read of the entry", (tester) async {
      when(() => corrections.copiesOf('gc_1')).thenAnswer((_) async => [_sold]);
      when(() => corrections.entryOf('gc_1')).thenAnswer(
        (_) async => (
          snapshot: CollectionEntrySnapshot(
            entry: listItem('gc_1').entry.copyWith(
              quantity: 0,
              deletedAt: _sold.removedAt,
            ),
            copies: const [],
          ),
          summary: const PlatformGameSummary(
            id: 'pg-gc_1',
            platformId: 'plat-1',
            platformName: 'Tabletop',
            game: GameSummary(id: 'g-1', title: 'Wingspan'),
          ),
        ),
      );

      await showUnseeded(tester);

      expect(find.text('Wingspan'), findsOneWidget);
      expect(
        find.text('Removed June 2024 · Went with the game'),
        findsOneWidget,
      );
    });

    testWidgets("is gone where the server hasn't it either", (tester) async {
      when(
        () => corrections.copiesOf('gc_1'),
      ).thenAnswer((_) async => const [CollectionCopy(id: 'another')]);

      await showUnseeded(tester, item: listItem('gc_1'));

      expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
      verify(() => corrections.copiesOf('gc_1')).called(1);
    });

    testWidgets('of a game not yet synced asks nothing, and is gone', (
      tester,
    ) async {
      await showUnseeded(tester, item: listItem('gc_1', isLocalOnly: true));

      expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
      verifyNever(() => corrections.copiesOf(any()));
    });

    testWidgets('offline asks nothing and is gone, and is asked for once '
        'back online', (tester) async {
      when(() => corrections.copiesOf('gc_1')).thenAnswer((_) async => [_sold]);
      offline.value = true;

      await showUnseeded(tester, item: listItem('gc_1'));

      expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
      verifyNever(() => corrections.copiesOf(any()));

      offline.value = false;
      await tester.pumpAndSettle();

      expect(find.text('Removed June 2024 · Sold'), findsOneWidget);
      verify(() => corrections.copiesOf('gc_1')).called(1);
    });
  });

  testWidgets('a restore says, as its name, what it shows', (tester) async {
    final semantics = tester.ensureSemantics();
    await show(tester, _owned);

    final restore = find.byKey(CopyHistorySection.restoreKey('rev_1'));
    expect(
      find.descendant(of: restore, matching: find.text('Restore version 2')),
      findsOneWidget,
    );
    expect(
      tester.getSemantics(restore),
      isSemantics(label: 'Restore version 2', isButton: true, isEnabled: true),
    );
    semantics.dispose();
  });

  testWidgets("a taken-back copy's restore says why it is unavailable", (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await showPast(tester, _takenBack);

    expect(
      tester.getSemantics(find.byKey(CopyHistorySection.restoreKey('rev_1'))),
      isSemantics(
        label: 'Restore version 2',
        hint: 'Undo taking this copy back to restore a version.',
        isEnabled: false,
      ),
    );
    semantics.dispose();
  });

  testWidgets('rows are built lazily for 300 revisions', (tester) async {
    when(() => corrections.versionsOf('gc_1', 'c1')).thenAnswer(
      (_) async => [for (var n = 300; n >= 1; n--) _version(n)],
    );
    await show(tester, _owned, lazy: true);
    final page = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('Version 1 of 300'),
      300,
      scrollable: page,
    );

    final built = find.textContaining('Restore version ').evaluate().length;
    expect(built, greaterThan(0));
    expect(built, lessThan(30));

    await tester.scrollUntilVisible(
      find.text('Version 300 of 300'),
      3000,
      scrollable: page,
    );
    expect(find.text('Version 300 of 300'), findsOneWidget);
    expect(find.text('Version 1 of 300'), findsNothing);
  });

  testWidgets('two presses send one request', (tester) async {
    final landed = Completer<CollectionCopy>();
    when(
      () => corrections.restore(
        'gc_1',
        'c1',
        any(),
        answered: any(named: 'answered'),
      ),
    ).thenAnswer((_) => landed.future);
    await show(tester, _owned);
    final restore = find.byKey(CopyHistorySection.restoreKey('rev_2'));
    await tester.ensureVisible(restore);
    await tester.pumpAndSettle();

    await tester.tap(restore);
    await tester.pump();
    await tester.tap(restore);
    await tester.tap(
      find.byKey(CopyHistorySection.restoreKey('rev_1')),
      warnIfMissed: false,
    );
    await tester.pump();

    expect(find.text('Restoring…'), findsOneWidget);
    verify(
      () => corrections.restore(
        'gc_1',
        'c1',
        any(),
        answered: any(named: 'answered'),
      ),
    ).called(1);
    landed.complete(_owned);
    await tester.pumpAndSettle();
  });

  testWidgets('a late answer for a page left behind changes nothing', (
    tester,
  ) async {
    final landed = Completer<CollectionCopy>();
    when(
      () => corrections.takeBack(
        'gc_1',
        'c1',
        answered: any(named: 'answered'),
      ),
    ).thenAnswer((_) => landed.future);
    await show(tester, _owned);
    await takeBack(tester);

    await tester.pumpWidget(app(const Text('Elsewhere')));
    landed.complete(_takenBack);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(BgeInlineBanner), findsNothing);
    expect(find.text('Elsewhere'), findsOneWidget);
  });

  testWidgets('offline, Earlier versions says so and keeps what it read', (
    tester,
  ) async {
    await show(tester, _owned);

    offline.value = true;
    await tester.pumpAndSettle();

    expect(
      find.text("You're offline, so this may not be up to date."),
      findsOneWidget,
    );
    expect(find.text('Version 1 of 2'), findsOneWidget);
    expect(
      tester
          .widget<OutlinedButton>(
            find.byKey(CopyHistorySection.restoreKey('rev_1')),
          )
          .onPressed,
      isNull,
    );
    expect(tester.widget<OutlinedButton>(correction()).onPressed, isNull);
  });

  testWidgets('a read that fails says so, and reads again once back '
      'online', (tester) async {
    when(() => corrections.versionsOf('gc_1', 'c1')).thenThrow(
      const GameCollectionRemoteTransientException('down'),
    );
    await show(tester, _owned);
    expect(find.text("Couldn't load earlier versions."), findsOneWidget);

    when(
      () => corrections.versionsOf('gc_1', 'c1'),
    ).thenAnswer((_) async => [_version(1)]);
    offline.value = true;
    await tester.pumpAndSettle();
    offline.value = false;
    await tester.pumpAndSettle();

    expect(find.text('Version 1 of 1'), findsOneWidget);
  });

  group('accessibility audit', () {
    void auditCopy(
      String description,
      Future<void> Function(WidgetTester tester, ThemeData theme) pump,
    ) {
      auditScreen('CopyScreen, $description', pump: pump);
      auditScreen(
        'CopyScreen, $description, whole page',
        pump: pump,
        arrange: (tester) async {
          await useWholePage(tester);
          expectWholePage(tester);
        },
      );
    }

    auditCopy(
      'with its earlier versions',
      (tester, theme) => show(tester, _owned, theme: theme),
    );
    auditCopy(
      'a past copy',
      (tester, theme) => showPast(tester, _sold, theme: theme),
    );
    auditCopy(
      'taken back',
      (tester, theme) => showPast(tester, _takenBack, theme: theme),
    );
    auditCopy('taken back, with what it said', (tester, theme) async {
      answerTakeBack(_takenBack);
      await show(tester, _owned, theme: theme);
      await takeBack(tester);
    });
    auditCopy('refused', (tester, theme) async {
      when(
        () => corrections.takeBack(
          'gc_1',
          'c1',
          answered: any(named: 'answered'),
        ),
      ).thenThrow(_refused(CollectionErrorCode.lastCopy));
      await show(tester, _owned, theme: theme);
      await takeBack(tester);
    });
    auditCopy('offline', (tester, theme) async {
      offline.value = true;
      await show(tester, _owned, theme: theme);
    });
    auditCopy(
      'not synced',
      (tester, theme) =>
          show(tester, _owned.copyWith(isLocalOnly: true), theme: theme),
    );
  });
}
