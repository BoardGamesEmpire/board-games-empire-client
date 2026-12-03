import 'dart:async';

import 'package:bge_test_support/session.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

    testWidgets('confirmed once the page has gone offline, sends nothing and '
        'waits for the connection', (tester) async {
      answerTakeBack(_takenBack);
      await show(tester, _owned);
      await press(tester, correction());
      offline.value = true;
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(CopyScreen.takeBackConfirmKey));
      await tester.pumpAndSettle();

      verifyNever(
        () => corrections.takeBack(
          any(),
          any(),
          answered: any(named: 'answered'),
        ),
      );
      expect(correctionLabel(tester), _takeBack);
      expect(outcome(tester), isNull);
    });

    testWidgets('landed, with the store still holding the copy, as where the '
        "entry's read again failed, shows the server's copy and its undo", (
      tester,
    ) async {
      when(
        () => corrections.takeBack(
          'gc_1',
          'c1',
          answered: any(named: 'answered'),
        ),
      ).thenAnswer((invocation) async {
        (invocation.namedArguments[#answered] as void Function(CollectionCopy)?)
            ?.call(_takenBack);
        return _takenBack;
      });
      await show(tester, _owned);

      await takeBack(tester);

      expect(find.text('Taken back'), findsOneWidget);
      expect(correctionLabel(tester), _undo);
      expect(find.byKey(CopyScreen.editKey), findsNothing);
      expect(find.byKey(CopyScreen.removeKey), findsNothing);

      // Caught up, the store lets go of it, and the page stays as it is.
      copies.add(const []);
      await tester.pumpAndSettle();
      expect(find.byKey(CopyScreen.goneKey), findsNothing);
      expect(correctionLabel(tester), _undo);
    });

    // A screen reader says the route's name as the dialog opens (#762).
    testWidgets('asks in a dialog its route names by what it asks', (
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
        'That version is no longer there.',
      );
      expect(find.byKey(CopyHistorySection.restoreKey('rev_2')), findsNothing);
      expect(find.text('Version 1 of 1'), findsOneWidget);
    });

    for (final (code, message) in [
      (
        CollectionErrorCode.dateOrder,
        'That version was removed before the day it was acquired, so it '
            "can't be restored.",
      ),
      (
        CollectionErrorCode.currencyUnknown,
        "That version has an amount in a currency the server doesn't know, so "
            "it can't be restored.",
      ),
      (
        CollectionErrorCode.conditionDigital,
        "That version has a condition, which a digital copy can't have, so it "
            "can't be restored.",
      ),
      (
        CollectionErrorCode.dateInFuture,
        "That version's date hasn't come yet, so it can't be restored.",
      ),
    ]) {
      testWidgets('${code.wire} on a restore says its own message', (
        tester,
      ) async {
        when(
          () => corrections.restore(
            'gc_1',
            'c1',
            'rev_1',
            answered: any(named: 'answered'),
          ),
        ).thenThrow(_refused(code, status: 400));
        await show(tester, _owned);

        await press(
          tester,
          find.byKey(CopyHistorySection.restoreKey('rev_1')),
        );

        expect(outcome(tester), message);
      });
    }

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

  testWidgets('brought back by its undo, edited, then let go of by the store, '
      "it is asked for afresh, not shown as the undo's answer had it", (
    tester,
  ) async {
    when(
      () => corrections.undoTakeBack(
        'gc_1',
        'c1',
        answered: any(named: 'answered'),
      ),
    ).thenAnswer((invocation) async {
      (invocation.namedArguments[#answered] as void Function(CollectionCopy))(
        _owned,
      );
      copies.add([_owned]);
      return _owned;
    });
    await showPast(tester, _takenBack);
    await press(tester, correction());
    expect(find.byKey(CopyScreen.editKey), findsOneWidget);

    // Edited here, then removed on another device and refreshed.
    copies.add([_owned.copyWith(condition: GameCondition.poor)]);
    await tester.pumpAndSettle();
    when(() => corrections.copiesOf('gc_1')).thenAnswer((_) async => [_sold]);
    copies.add(const [CollectionCopy(id: 'another')]);
    await tester.pumpAndSettle();

    verify(() => corrections.copiesOf('gc_1')).called(1);
    expect(find.text('Removed June 2024 · Sold'), findsOneWidget);
  });

  testWidgets('taken back, then brought back on another device and removed '
      'there again, it is asked for afresh, not shown as it was taken back', (
    tester,
  ) async {
    await showPast(tester, _takenBack);
    expect(find.text('Taken back'), findsOneWidget);

    copies.add([_owned]);
    await tester.pumpAndSettle();
    expect(find.byKey(CopyScreen.editKey), findsOneWidget);
    when(() => corrections.copiesOf('gc_1')).thenAnswer((_) async => [_sold]);
    copies.add(const [CollectionCopy(id: 'another')]);
    await tester.pumpAndSettle();

    verify(() => corrections.copiesOf('gc_1')).called(1);
    expect(find.text('Taken back'), findsNothing);
    expect(find.text('Removed June 2024 · Sold'), findsOneWidget);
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

    /// Every live node of the semantics tree, its words by its id, over the
    /// frames that follow.
    Future<void> hear(WidgetTester tester, Map<int, String> live) async {
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(const Duration(milliseconds: 25));
        for (final node
            in find.semantics
                .byPredicate(
                  (node) =>
                      node.getSemanticsData().flagsCollection.isLiveRegion,
                )
                .evaluate()) {
          live[node.id] = node.label;
        }
      }
    }

    bool liveNow(String label) => find.semantics
        .byPredicate(
          (node) =>
              node.getSemanticsData().flagsCollection.isLiveRegion &&
              node.label == label,
        )
        .evaluate()
        .isNotEmpty;

    testWidgets('says what became of it as it first shows, and not again as '
        'it scrolls back into view', (tester) async {
      final semantics = tester.ensureSemantics();
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(800, 600);
      addTearDown(tester.view.reset);
      when(
        () => corrections.copiesOf('gc_1'),
      ).thenAnswer((_) async => [const CollectionCopy(id: 'another'), _sold]);
      when(() => corrections.versionsOf('gc_1', 'c1')).thenAnswer(
        (_) async => [for (var n = 40; n >= 1; n--) _version(n)],
      );
      entries.add(listItem('gc_1', title: 'Wingspan'));
      copies.add(const [CollectionCopy(id: 'another')]);
      await tester.pumpWidget(app(screen()));

      final live = <int, String>{};
      await hear(tester, live);
      await tester.pumpAndSettle();
      expect(
        live.values.where((label) => label.startsWith('Removed June 2024')),
        ['Removed June 2024, Sold'],
      );

      // Far enough that its node is dropped, and back.
      final page = find.byType(Scrollable).first;
      await tester.drag(page, const Offset(0, -3000));
      await tester.pumpAndSettle();
      expect(find.byKey(CopyScreen.statusKey), findsNothing);
      live.clear();
      await tester.drag(page, const Offset(0, 3000));
      await hear(tester, live);
      await tester.pumpAndSettle();

      expect(find.byKey(CopyScreen.statusKey), findsOneWidget);
      expect(
        live.values.where((label) => label.startsWith('Removed June 2024')),
        isEmpty,
      );
      expect(liveNow('Removed June 2024, Sold'), isFalse);
      semantics.dispose();
    });

    testWidgets('brought back and taken back again, what became of it is '
        'said by the outcome alone', (tester) async {
      final semantics = tester.ensureSemantics();
      when(() => corrections.copiesOf('gc_1')).thenAnswer(
        (_) async => [const CollectionCopy(id: 'another'), _takenBack],
      );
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
        copies.add([const CollectionCopy(id: 'another'), _owned]);
        return _owned;
      });
      await showUnseeded(tester, item: listItem('gc_1', title: 'Wingspan'));
      expect(correctionLabel(tester), _undo);
      await press(tester, correction());
      expect(correctionLabel(tester), _takeBack);
      expect(find.byKey(CopyScreen.statusKey), findsNothing);

      answerTakeBack(_takenBack.copyWith(retractedAt: DateTime.utc(2026, 6)));
      final live = <int, String>{};
      await press(tester, correction());
      await tester.tap(find.byKey(CopyScreen.takeBackConfirmKey));
      await hear(tester, live);
      await tester.pumpAndSettle();

      expect(find.byKey(CopyScreen.statusKey), findsOneWidget);
      expect(live.values, isNot(contains('Taken back')));
      expect(
        live.values,
        contains(
          contains('Taken back. This copy no longer counts as one you had.'),
        ),
      );
      semantics.dispose();
    });

    testWidgets('a read that fails says so, and Try again asks again', (
      tester,
    ) async {
      var reads = 0;
      when(() => corrections.copiesOf('gc_1')).thenAnswer(
        (_) async => ++reads == 1
            ? throw const GameCollectionRemoteTransientException('down')
            : [_sold],
      );

      await showUnseeded(tester, item: listItem('gc_1'));

      expect(find.byKey(CopyScreen.goneKey), findsNothing);
      expect(find.text("Couldn't load this copy."), findsOneWidget);

      await tester.tap(find.byKey(CopyScreen.retryKey));
      await tester.pumpAndSettle();

      expect(find.text('Removed June 2024 · Sold'), findsOneWidget);
      verify(() => corrections.copiesOf('gc_1')).called(2);
    });

    testWidgets('a read that failed is asked again once back online', (
      tester,
    ) async {
      var reads = 0;
      when(() => corrections.copiesOf('gc_1')).thenAnswer(
        (_) async => ++reads == 1
            ? throw const GameCollectionRemoteTransientException('down')
            : [_sold],
      );
      await showUnseeded(tester, item: listItem('gc_1'));

      offline.value = true;
      await tester.pumpAndSettle();
      // Offline it can't be asked, which the gone state says.
      expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
      offline.value = false;
      await tester.pumpAndSettle();

      expect(find.text('Removed June 2024 · Sold'), findsOneWidget);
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
      find.descendant(of: restore, matching: find.text('Restore version 1')),
      findsOneWidget,
    );
    expect(
      tester.getSemantics(restore),
      isSemantics(label: 'Restore version 1', isButton: true, isEnabled: true),
    );
    semantics.dispose();
  });

  testWidgets('versions are numbered from the oldest, as changes are, and '
      'listed newest first', (tester) async {
    await show(tester, _owned);

    final newest = find.byKey(CopyHistorySection.restoreKey('rev_2'));
    final oldest = find.byKey(CopyHistorySection.restoreKey('rev_1'));
    expect(
      find.descendant(of: newest, matching: find.text('Restore version 2')),
      findsOneWidget,
    );
    expect(
      tester.getTopLeft(find.text('Version 2 of 2')).dy,
      lessThan(tester.getTopLeft(find.text('Version 1 of 2')).dy),
    );
    expect(
      tester.getTopLeft(newest).dy,
      lessThan(tester.getTopLeft(oldest).dy),
    );
  });

  testWidgets("a taken-back copy's restore says why it is unavailable", (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await showPast(tester, _takenBack);

    expect(
      tester.getSemantics(find.byKey(CopyHistorySection.restoreKey('rev_1'))),
      isSemantics(
        label: 'Restore version 1',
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
    // The newest, at the top, is the last made.
    await tester.scrollUntilVisible(
      find.text('Version 300 of 300'),
      300,
      scrollable: page,
    );

    final built = find.textContaining('Restore version ').evaluate().length;
    expect(built, greaterThan(0));
    expect(built, lessThan(30));

    await tester.scrollUntilVisible(
      find.text('Version 1 of 300'),
      3000,
      scrollable: page,
    );
    expect(find.text('Version 1 of 300'), findsOneWidget);
    expect(find.text('Version 300 of 300'), findsNothing);
  });

  testWidgets('while a correction runs, Edit and Remove say why they are '
      'unavailable', (tester) async {
    final semantics = tester.ensureSemantics();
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

    for (final key in [CopyScreen.editKey, CopyScreen.removeKey]) {
      expect(
        tester.getSemantics(find.byKey(key)).hint,
        'Another change to this copy is on its way.',
        reason: '$key',
      );
    }
    landed.complete(_owned);
    await tester.pumpAndSettle();
    semantics.dispose();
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

  group('offline, the reason shows once for the actions and once a version, '
      'and each control has it as its hint', () {
    Finder inVersion(String id, Finder finder) => find.descendant(
      of: find.ancestor(
        of: find.byKey(CopyHistorySection.restoreKey(id)),
        matching: find.byType(BgeOutlinedRow),
      ),
      matching: finder,
    );

    Future<void> expectOnce(WidgetTester tester) async {
      offline.value = true;
      await tester.pumpAndSettle();

      expect(find.text(_offlineReason), findsNWidgets(3));
      for (final id in ['rev_1', 'rev_2']) {
        expect(inVersion(id, find.text(_offlineReason)), findsOneWidget);
      }
      for (final finder in [
        correction(),
        find.byKey(CopyHistorySection.restoreKey('rev_1')),
      ]) {
        expect(
          tester.getSemantics(finder),
          isSemantics(hint: _offlineReason, isEnabled: false),
        );
      }
    }

    testWidgets("the store's copy, under Edit's", (tester) async {
      final semantics = tester.ensureSemantics();
      await show(tester, _owned);

      await expectOnce(tester);

      // Edit's own, which stands for the group.
      final edit = find.byKey(CopyScreen.editKey);
      expect(
        tester.getTopLeft(find.text(_offlineReason).first).dy,
        greaterThan(tester.getTopLeft(edit).dy),
      );
      expect(
        tester.getTopLeft(find.text(_offlineReason).first).dy,
        lessThan(tester.getTopLeft(correction()).dy),
      );
      semantics.dispose();
    });

    testWidgets("the server's copy, under its correction", (tester) async {
      final semantics = tester.ensureSemantics();
      await showPast(tester, _sold);

      await expectOnce(tester);

      expect(
        tester.getTopLeft(find.text(_offlineReason).first).dy,
        greaterThan(tester.getTopLeft(correction()).dy),
      );
      semantics.dispose();
    });
  });

  testWidgets('a restore keeps its focus in view as the version it kept '
      'pushes it down the page', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(800, 600);
    addTearDown(tester.view.reset);
    when(
      () => corrections.restore(
        'gc_1',
        'c1',
        'rev_1',
        answered: any(named: 'answered'),
      ),
    ).thenAnswer((_) async => _owned);
    await show(tester, _owned, lazy: true);
    final page = find.byType(Scrollable).first;
    final restore = find.byKey(CopyHistorySection.restoreKey('rev_1'));
    await tester.scrollUntilVisible(restore, 100, scrollable: page);
    // At the foot of the view, from the keyboard.
    await Scrollable.ensureVisible(tester.element(restore), alignment: 1);
    await tester.pumpAndSettle();
    tester.widget<ButtonStyleButton>(restore).focusNode!.requestFocus();
    await tester.pumpAndSettle();
    when(() => corrections.versionsOf('gc_1', 'c1')).thenAnswer(
      (_) async => [_version(3), _version(2), _version(1, removed: true)],
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(outcome(tester), 'Version restored.');
    expect(find.text('Version 3 of 3', skipOffstage: false), findsOneWidget);
    final kept = find.byKey(
      CopyHistorySection.restoreKey('rev_1'),
      skipOffstage: false,
    );
    final view = tester.getRect(page);
    // The button as drawn, as Tab shows it: its tap target's padding aside.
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
    auditCopy("the server's read of it failed", (tester, theme) async {
      when(
        () => corrections.copiesOf('gc_1'),
      ).thenThrow(const GameCollectionRemoteTransientException('down'));
      entries.add(listItem('gc_1', title: 'Wingspan'));
      copies.add(const [CollectionCopy(id: 'another')]);
      await tester.pumpWidget(app(screen(), theme: theme));
      await tester.pumpAndSettle();
    });
  });
}
