import 'dart:async';

import 'package:bge_test_support/session.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:game_collection/src/copies/copy_form.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';

import '../support/copy_form_harness.dart';
import '../support/fake_copies.dart';
import '../support/list_items.dart';

/// Pins editing a copy through its form (#1134), from its own page.
void main() {
  late CopyFormHarness h;
  late MockGameCollectionRepository repository;
  late MockSyncOperationSender sender;
  late MockCollectionRemote remote;
  late int refreshes;
  late FakeSessionLease lease;
  late StreamController<GameCollectionListItem?> entries;
  late FakeCopies copies;
  late ValueNotifier<bool> offline;

  setUpAll(CopyFormHarness.registerFallbacks);

  setUp(() {
    h = CopyFormHarness();
    repository = h.repository;
    sender = h.sender;
    lease = h.lease;
    entries = h.entries;
    copies = h.copies;
    offline = h.offline;
    remote = h.remote;
    refreshes = 0;
  });

  tearDown(() => h.dispose());

  void answering(Future<CollectionCopy> Function() answer) => when(
    () => remote.updateCopy(
      any(),
      any(),
      set: any(named: 'set'),
      clear: any(named: 'clear'),
    ),
  ).thenAnswer((_) => answer());

  setUp(() => answering(() async => fullCopy));

  void refusingCurrency() => answering(
    () async => throw const GameCollectionRemotePermanentException(
      'refused',
      statusCode: 400,
      code: CollectionErrorCode.currencyUnknown,
    ),
  );

  /// Each patch that went out, in order.
  List<(CopyDraft, Set<CopyField>)> sent() {
    final captured = verify(
      () => remote.updateCopy(
        'gc_1',
        'c1',
        set: captureAny(named: 'set'),
        clear: captureAny(named: 'clear'),
      ),
    ).captured;
    return [
      for (var i = 0; i < captured.length; i += 2)
        (captured[i] as CopyDraft, captured[i + 1] as Set<CopyField>),
    ];
  }

  void expectSent(CopyDraft set, [Set<CopyField> clear = const {}]) {
    final [(sentSet, sentClear)] = sent();
    expect(sentSet, set);
    expect(sentClear, clear);
  }

  void nothingSent() => verifyNever(
    () => remote.updateCopy(
      any(),
      any(),
      set: any(named: 'set'),
      clear: any(named: 'clear'),
    ),
  );

  Widget page() => CopyScreen(
    repository: repository,
    remote: remote,
    sender: sender,
    session: lease,
    entryId: 'gc_1',
    copyId: 'c1',
    closeWithEntry: (_) => fail('nothing is removed here'),
    refresh: () async => refreshes++,
  );

  Future<void> openPage(
    WidgetTester tester, {
    CollectionCopy? copy,
    GameMedium medium = GameMedium.physical,
    ThemeData? theme,
  }) async {
    entries.add(listItem('gc_1', title: 'Wingspan', medium: medium));
    copies.add([copy ?? fullCopy]);
    await h.push(tester, page(), theme: theme);
  }

  Future<void> open(
    WidgetTester tester, {
    CollectionCopy? copy,
    GameMedium medium = GameMedium.physical,
    ThemeData? theme,
  }) async {
    await openPage(tester, copy: copy, medium: medium, theme: theme);
    await tapInView(tester, find.byKey(CopyScreen.editKey));
  }

  Future<void> press(WidgetTester tester) async {
    await tester.ensureVisible(find.byKey(CopyForm.submitKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(CopyForm.submitKey));
    await tester.pump();
    await tester.pump();
  }

  testWidgets('starts from what the copy is', (tester) async {
    await open(tester);

    expect(find.text('Edit your copy of Wingspan'), findsOneWidget);
    for (final (key, text) in [
      (CopyForm.conditionKey, 'Very good'),
      (precisionKey, 'Day'),
      (yearKey, '2020'),
      (monthKey, 'March'),
      (dayKey, '2'),
      (CopyForm.fromKey, 'A flea market'),
      (priceKey, '49.99'),
      (priceCurrencyKey, 'USD'),
      (valueKey, '120.00'),
      (valueCurrencyKey, 'EUR'),
      (CopyForm.noteKey, writtenNote),
    ]) {
      expect(under(key, text), findsOneWidget, reason: '$key');
    }
  });

  // A screen reader says the route's name as the sheet opens. Material's
  // sheet left it empty on iOS and macOS (#762).
  testWidgets("the sheet's route is named by its heading", (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester);

    expect(
      routeNameNode(
        tester,
        'Edit your copy of Wingspan',
      ).flagsCollection.scopesRoute,
      isTrue,
    );
    semantics.dispose();
  }, variant: TargetPlatformVariant.all());

  testWidgets('that changes nothing sends nothing, closes and says nothing', (
    tester,
  ) async {
    await open(tester);
    await submit(tester);

    nothingSent();
    expectSheet(tester, open: false);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('that puts things back as they were sends nothing', (
    tester,
  ) async {
    await open(tester);
    await type(tester, CopyForm.fromKey, 'Elsewhere');
    await type(tester, CopyForm.fromKey, ' A flea market');
    await type(tester, priceKey, '50');
    await type(tester, priceKey, '49.990'.substring(0, 5));
    await pick(tester, precisionKey, 'Unknown');
    await pick(tester, precisionKey, 'Day');
    await submit(tester);

    nothingSent();
  });

  testWidgets('sends what changed, says it is saved, and has the entry read '
      'again', (tester) async {
    await open(tester);
    await type(tester, priceKey, '50');
    await submit(tester);

    expectSent(
      const CopyDraft(pricePaid: Money(amount: 5000, currency: 'USD')),
    );
    expectSheet(tester, open: false);
    expect(find.text(savedText), findsOneWidget);
    expect(refreshes, 1);
    verify(() => repository.writeOwnedCopy('gc_1', fullCopy)).called(1);
  });

  testWidgets('after one that was saved, closes though it changes nothing', (
    tester,
  ) async {
    await open(tester);
    await type(tester, priceKey, '50');
    await submit(tester);
    expectSheet(tester, open: false);

    await tapInView(tester, find.byKey(CopyScreen.editKey));
    expectSheet(tester, open: true);
    await submit(tester);

    expectSheet(tester, open: false);
    expect(sent(), hasLength(1));
  });

  testWidgets('a cleared field is sent as a clear, and an untouched one not '
      'at all', (tester) async {
    await open(tester);
    await pick(tester, CopyForm.conditionKey, 'No condition');
    await pick(tester, precisionKey, 'Unknown');
    await type(tester, CopyForm.fromKey, '');
    await type(tester, priceKey, '');
    await submit(tester);

    expectSent(CopyDraft.empty, {
      CopyField.condition,
      CopyField.acquiredOn,
      CopyField.acquiredFrom,
      CopyField.pricePaid,
    });
  });

  testWidgets('everything can be cleared', (tester) async {
    await open(tester);
    await pick(tester, CopyForm.conditionKey, 'No condition');
    await pick(tester, precisionKey, 'Unknown');
    for (final key in [
      CopyForm.fromKey,
      priceKey,
      valueKey,
      CopyForm.noteKey,
    ]) {
      await type(tester, key, '');
    }
    await submit(tester);

    expectSent(CopyDraft.empty, CopyField.values.toSet());
  });

  testWidgets('a digital copy keeps a condition it has no field for', (
    tester,
  ) async {
    await open(tester, medium: GameMedium.digital);
    expect(find.byKey(CopyForm.conditionKey), findsNothing);
    await type(tester, CopyForm.fromKey, 'A friend');
    await submit(tester);

    expectSent(const CopyDraft(acquiredFrom: 'A friend'));
  });

  // The wire keeps both within the caps, but a stored one is not sent.
  testWidgets('text longer than it can be, left as it was, refuses nothing', (
    tester,
  ) async {
    await open(
      tester,
      copy: bareCopy.copyWith(acquiredFrom: 'a' * 201, note: 'b' * 10001),
    );
    await type(tester, priceKey, '50');
    await submit(tester);

    expectSent(
      const CopyDraft(pricePaid: Money(amount: 5000, currency: 'USD')),
    );
  });

  group('an amount in a currency the app cannot write', () {
    final copy = bareCopy.copyWith(
      pricePaid: const Money(amount: 1234, currency: 'XDR'),
    );

    testWidgets('is shown, and is not sent untouched', (tester) async {
      await open(tester, copy: copy);
      expect(under(priceCurrencyKey, 'XDR'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(priceKey),
          matching: find.textContaining('12.34'),
        ),
        findsOneWidget,
      );
      await type(tester, CopyForm.fromKey, 'A friend');
      await submit(tester);

      expectSent(const CopyDraft(acquiredFrom: 'A friend'));
    });

    testWidgets('can be cleared', (tester) async {
      await open(tester, copy: copy);
      await type(tester, priceKey, '');
      await submit(tester);

      expectSent(CopyDraft.empty, {CopyField.pricePaid});
    });

    testWidgets('can be replaced', (tester) async {
      await open(tester, copy: copy);
      await type(tester, priceKey, '15');
      await pick(tester, priceCurrencyKey, 'USD');
      await submit(tester);

      expectSent(
        const CopyDraft(pricePaid: Money(amount: 1500, currency: 'USD')),
      );
    });

    // It is shown with a no-break space, which no keyboard types.
    testWidgets('typed back as it is shown, is not sent', (tester) async {
      await open(tester, copy: copy);
      await type(tester, priceKey, '');
      await type(tester, priceKey, 'XDR 12.34');
      await submit(tester);

      nothingSent();
      expectSheet(tester, open: false);
    });

    testWidgets('is refused changed in its own currency', (tester) async {
      await open(tester, copy: copy);
      await type(tester, priceKey, '15');
      await submit(tester);

      nothingSent();
      expect(
        under(
          priceKey,
          "An amount in XDR can't be changed here. Clear it, put it back, "
          'or choose another currency.',
        ),
        findsOneWidget,
      );
    });
  });

  testWidgets('a copy that changes under the form is not written over it, '
      'nor sent', (tester) async {
    await open(tester);
    await type(tester, CopyForm.fromKey, 'A friend');
    copies.add([fullCopy.copyWith(note: 'Changed elsewhere')]);
    await tester.pumpAndSettle();
    expect(under(CopyForm.noteKey, writtenNote), findsOneWidget);
    await submit(tester);

    expectSent(const CopyDraft(acquiredFrom: 'A friend'));
  });

  group('refused by the server', () {
    void refusing(CollectionErrorCode? code) => answering(
      () async => throw GameCollectionRemotePermanentException(
        'refused',
        statusCode: 400,
        code: code,
      ),
    );

    for (final (code, message) in [
      (CollectionErrorCode.dateInFuture, "This date hasn't come yet."),
      (
        CollectionErrorCode.dateOrder,
        'This is later than the day the copy was removed.',
      ),
    ]) {
      for (final (precision, key) in [
        ('Year', yearKey),
        ('Month', monthKey),
        ('Day', dayKey),
      ]) {
        testWidgets('with ${code.wire} says so at the $precision, announced '
            'and focused, with no banner, until the date changes', (
          tester,
        ) async {
          final semantics = tester.ensureSemantics();
          refusing(code);
          await open(tester);
          await pick(tester, precisionKey, precision);
          await type(tester, yearKey, '2021');
          await submit(tester);

          expectSheet(tester, open: true);
          expect(under(key, message), findsOneWidget);
          expect(announced(message), findsOne);
          expect(focused(tester, key), isTrue);
          expect(find.byKey(CopyForm.failureKey), findsNothing);
          expect(find.byType(SnackBar), findsNothing);
          // What was typed is kept.
          expect(under(yearKey, '2021'), findsOneWidget);

          await type(tester, yearKey, '2018');
          expect(find.text(message), findsNothing);
          answering(() async => fullCopy);
          await submit(tester);
          expectSheet(tester, open: false);
          semantics.dispose();
        });
      }
    }

    testWidgets('with COLLECTION_CURRENCY_UNKNOWN says so at the currency '
        'sent, announced and focused', (tester) async {
      final semantics = tester.ensureSemantics();
      refusing(CollectionErrorCode.currencyUnknown);
      await open(tester);
      await pick(tester, valueCurrencyKey, 'XAD');
      await submit(tester);

      const message =
          "This server doesn't accept XAD. Choose another currency.";
      expect(under(valueCurrencyKey, message), findsOneWidget);
      expect(announced(message), findsOne);
      expect(focused(tester, valueCurrencyKey), isTrue);
      // The price wasn't sent, so it can't be what was refused.
      expect(find.text(message), findsOneWidget);
      expect(find.byKey(CopyForm.failureKey), findsNothing);

      await pick(tester, valueCurrencyKey, 'GBP');
      expect(find.text(message), findsNothing);
      semantics.dispose();
    });

    group('with COLLECTION_CURRENCY_UNKNOWN, both amounts sent', () {
      const oneOf =
          "This server doesn't accept one of these: XAD, USD. Choose "
          'another currency.';

      Future<void> refused(
        WidgetTester tester, {
        String value = 'USD',
      }) async {
        refusing(CollectionErrorCode.currencyUnknown);
        await open(tester, copy: bareCopy);
        await type(tester, priceKey, '10');
        await pick(tester, priceCurrencyKey, 'XAD');
        await type(tester, valueKey, '20');
        if (value != 'USD') await pick(tester, valueCurrencyKey, value);
        await submit(tester);
      }

      testWidgets('says so at both', (tester) async {
        await refused(tester);

        expect(under(priceCurrencyKey, oneOf), findsOneWidget);
        expect(under(valueCurrencyKey, oneOf), findsOneWidget);
        expect(focused(tester, priceCurrencyKey), isTrue);
      });

      // Which was refused isn't known, so a change of either can be the one.
      for (final (name, change, price, currentValue) in [
        (
          "the price's currency",
          (WidgetTester tester) => pick(tester, priceCurrencyKey, 'GBP'),
          const Money(amount: 1000, currency: 'GBP'),
          const Money(amount: 2000, currency: 'USD'),
        ),
        (
          "the value's currency",
          (WidgetTester tester) => pick(tester, valueCurrencyKey, 'GBP'),
          const Money(amount: 1000, currency: 'XAD'),
          const Money(amount: 2000, currency: 'GBP'),
        ),
        (
          'the price, cleared',
          (WidgetTester tester) => type(tester, priceKey, ''),
          null,
          const Money(amount: 2000, currency: 'USD'),
        ),
        (
          'the value itself',
          (WidgetTester tester) => type(tester, valueKey, '21'),
          const Money(amount: 1000, currency: 'XAD'),
          const Money(amount: 2100, currency: 'USD'),
        ),
      ]) {
        testWidgets('$name changed, it can be sent again', (tester) async {
          await refused(tester);
          await change(tester);
          expect(find.text(oneOf), findsNothing);

          answering(() async => fullCopy);
          await submit(tester);

          final [_, (set, _)] = sent();
          expect(set.pricePaid, price);
          expect(set.currentValue, currentValue);
          expectSheet(tester, open: false);
        });
      }

      testWidgets('in one currency, each stays refused until it changes '
          'itself', (tester) async {
        const both = "This server doesn't accept XAD. Choose another currency.";
        await refused(tester, value: 'XAD');
        expect(under(priceCurrencyKey, both), findsOneWidget);
        expect(under(valueCurrencyKey, both), findsOneWidget);

        await pick(tester, priceCurrencyKey, 'GBP');
        expect(under(priceCurrencyKey, both), findsNothing);
        expect(under(valueCurrencyKey, both), findsOneWidget);
        await submit(tester);
        expect(sent(), hasLength(1));
        expect(focused(tester, valueCurrencyKey), isTrue);
      });
    });

    for (final (name, code, copy) in [
      ('no code', null, bareCopy),
      ('a code no field has', CollectionErrorCode.conditionDigital, bareCopy),
      // Nothing of what was sent has a field to show these at.
      (
        'a date refused that was not sent, there being none',
        CollectionErrorCode.dateInFuture,
        bareCopy,
      ),
      (
        'a date refused that was not sent, being untouched',
        CollectionErrorCode.dateOrder,
        fullCopy,
      ),
      (
        'a currency refused that was not sent, there being none',
        CollectionErrorCode.currencyUnknown,
        bareCopy,
      ),
      (
        'a currency refused that was not sent, being untouched',
        CollectionErrorCode.currencyUnknown,
        fullCopy,
      ),
    ]) {
      testWidgets('with $name is a banner, until an edit', (tester) async {
        final semantics = tester.ensureSemantics();
        refusing(code);
        await open(tester, copy: copy);
        await type(tester, CopyForm.noteKey, 'A note');
        await submit(tester);

        expectSheet(tester, open: true);
        expect(
          find.semantics.byPredicate(
            (node) =>
                node.label.contains(saveFailedText) &&
                node.label.contains(
                  "The server didn't accept these changes.",
                ) &&
                node.getSemanticsData().flagsCollection.isLiveRegion,
          ),
          findsOne,
        );
        expect(under(CopyForm.noteKey, 'A note'), findsOneWidget);

        await type(tester, CopyForm.noteKey, 'Another note');
        expect(find.byKey(CopyForm.failureKey), findsNothing);
        semantics.dispose();
      });
    }
  });

  group('with the connection', () {
    testWidgets('dropped, keeps the form and what was typed, says why Save '
        'is unavailable, and saves once it returns', (tester) async {
      await open(tester);
      await type(tester, CopyForm.fromKey, 'A friend');
      offline.value = true;
      await tester.pumpAndSettle();

      expectSheet(tester, open: true);
      expect(under(CopyForm.fromKey, 'A friend'), findsOneWidget);
      expect(submitButton(tester).onPressed, isNull);
      expect(
        find.descendant(
          of: find.byKey(CopyForm.sheetKey),
          matching: find.text(offlineReason),
        ),
        findsOneWidget,
      );
      // It can be typed in meanwhile.
      await type(tester, CopyForm.fromKey, 'A good friend');

      offline.value = false;
      await tester.pumpAndSettle();
      await submit(tester);
      expectSent(const CopyDraft(acquiredFrom: 'A good friend'));
    });

    testWidgets('lost as it is sent, keeps what was typed and says so, and '
        'sends the same again', (tester) async {
      answering(
        () async => throw const GameCollectionRemoteTransientException('off'),
      );
      await open(tester);
      await type(tester, priceKey, '50');
      await submit(tester);

      expectSheet(tester, open: true);
      expect(
        find.descendant(
          of: find.byKey(CopyForm.failureKey),
          matching: find.textContaining(
            'The changes may not have reached the server. Try again.',
            findRichText: true,
          ),
        ),
        findsOneWidget,
      );
      expect(under(priceKey, '50'), findsOneWidget);

      answering(() async => fullCopy);
      await submit(tester);
      final patches = sent();
      expect(patches, hasLength(2));
      expect(patches.first.$1, patches.last.$1);
      expectSheet(tester, open: false);
    });

    testWidgets('dropped as it is sent, keeps the focus on Save', (
      tester,
    ) async {
      final answer = Completer<CollectionCopy>();
      answering(() => answer.future);
      await open(tester);
      await type(tester, priceKey, '50');
      final save = Focus.of(tester.element(find.text('Save')))..requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      answer.completeError(
        const GameCollectionRemoteTransientException('off'),
      );
      await tester.pumpAndSettle();

      expect(save.hasPrimaryFocus, isTrue);
    });
  });

  testWidgets('a second press while it is sent sends nothing more, and every '
      'field is read-only', (tester) async {
    final answer = Completer<CollectionCopy>();
    answering(() => answer.future);
    await open(tester);
    await type(tester, priceKey, '50');
    await press(tester);

    expect(find.text('Saving…'), findsWidgets);
    expect(submitButton(tester).onPressed, isNull);
    for (final key in [
      yearKey,
      dayKey,
      CopyForm.fromKey,
      priceKey,
      valueKey,
      CopyForm.noteKey,
    ]) {
      expect(editable(tester, key).readOnly, isTrue, reason: '$key');
    }
    for (final key in [
      CopyForm.conditionKey,
      precisionKey,
      monthKey,
      priceCurrencyKey,
      valueCurrencyKey,
    ]) {
      final field = tester.widget(find.byKey(key)) as BgeDropdownField;
      expect(field.readOnly, isTrue, reason: '$key');
    }
    answer.complete(fullCopy);
    await tester.pumpAndSettle();
    expect(sent(), hasLength(1));
  });

  group('after one whose answer was lost, which the server may hold', () {
    void lost() => answering(
      () async => throw const GameCollectionRemoteTransientException('off'),
    );

    testWidgets('a change undone is sent as it was', (tester) async {
      lost();
      await open(tester);
      await type(tester, priceKey, '99');
      await submit(tester);
      await type(tester, priceKey, '49.99');
      answering(() async => fullCopy);
      await submit(tester);

      final [(first, _), (second, cleared)] = sent();
      expect(
        first,
        const CopyDraft(pricePaid: Money(amount: 9900, currency: 'USD')),
      );
      expect(
        second,
        const CopyDraft(pricePaid: Money(amount: 4999, currency: 'USD')),
      );
      expect(cleared, isEmpty);
      expectSheet(tester, open: false);
      expect(find.text(savedText), findsOneWidget);
    });

    testWidgets('a clear undone is set, and a set undone is cleared', (
      tester,
    ) async {
      lost();
      await open(tester, copy: bareCopy.copyWith(acquiredFrom: 'A friend'));
      await type(tester, CopyForm.fromKey, '');
      await type(tester, CopyForm.noteKey, 'A note');
      await submit(tester);
      await type(tester, CopyForm.fromKey, 'A friend');
      await type(tester, CopyForm.noteKey, '');
      answering(() async => fullCopy);
      await submit(tester);

      final [_, (set, clear)] = sent();
      expect(set, const CopyDraft(acquiredFrom: 'A friend'));
      expect(clear, {CopyField.note});
    });

    testWidgets('what it sent goes with every later one, and nothing else '
        'nobody touched', (tester) async {
      lost();
      await open(tester);
      await type(tester, priceKey, '99');
      await submit(tester);
      await type(tester, priceKey, '49.99');
      await type(tester, CopyForm.fromKey, 'A friend');
      answering(
        () async => throw const GameCollectionRemotePermanentException(
          'refused',
          statusCode: 400,
        ),
      );
      await submit(tester);
      await type(tester, CopyForm.fromKey, 'A flea market');
      answering(() async => fullCopy);
      await submit(tester);

      final [_, (second, _), (third, cleared)] = sent();
      expect(
        second,
        const CopyDraft(
          acquiredFrom: 'A friend',
          pricePaid: Money(amount: 4999, currency: 'USD'),
        ),
      );
      // The refused one wrote nothing.
      expect(
        third,
        const CopyDraft(pricePaid: Money(amount: 4999, currency: 'USD')),
      );
      expect(cleared, isEmpty);
    });

    testWidgets('its refusal shows at the currency it sent again', (
      tester,
    ) async {
      lost();
      await open(
        tester,
        copy: bareCopy.copyWith(
          pricePaid: const Money(amount: 1234, currency: 'XDR'),
        ),
      );
      await type(tester, priceKey, '15');
      await pick(tester, priceCurrencyKey, 'USD');
      await submit(tester);
      await type(tester, priceKey, 'XDR 12.34');
      await pick(tester, priceCurrencyKey, 'XDR');
      refusingCurrency();
      await submit(tester);

      expect(
        under(
          priceCurrencyKey,
          "This server doesn't accept XDR. Choose another currency.",
        ),
        findsOneWidget,
      );
      expect(find.byKey(CopyForm.failureKey), findsNothing);
    });

    testWidgets('the collection is read again, as it may have landed', (
      tester,
    ) async {
      lost();
      await open(tester);
      await type(tester, priceKey, '99');
      await submit(tester);

      expect(refreshes, 1);
    });

    testWidgets('a sheet opened after it starts from what is read by then', (
      tester,
    ) async {
      lost();
      await open(tester);
      await type(tester, priceKey, '99');
      await submit(tester);
      await dismiss(tester);
      // The read it asked for finds that it had landed.
      copies.add([
        fullCopy.copyWith(
          pricePaid: const Money(amount: 9900, currency: 'USD'),
        ),
      ]);
      await tester.pumpAndSettle();
      await tapInView(tester, find.byKey(CopyScreen.editKey));
      expect(editable(tester, priceKey).controller.text, '99.00');

      // So there is nothing left to send.
      answering(() async => fullCopy);
      await submit(tester);
      expect(sent(), hasLength(1));
      expectSheet(tester, open: false);
    });
  });

  group('under a pop-up over its sheet', () {
    late Completer<CollectionCopy> answer;

    Future<void> covered(WidgetTester tester) async {
      answer = Completer();
      answering(() => answer.future);
      await open(tester);
      await pick(tester, valueCurrencyKey, 'XAD');
      await press(tester);
      await coverSheet(tester);
    }

    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const Key('test.over')), findsOneWidget);
      expectSheet(tester, open: true);
      expect(focused(tester, const Key('test.over')), isTrue);
    }

    testWidgets('a save that lands closes it once the pop-up has gone, and '
        'leaves no live form meanwhile', (tester) async {
      await covered(tester);
      answer.complete(fullCopy);
      await settle(tester);
      expect(submitButton(tester).onPressed, isNull);
      expect(editable(tester, priceKey).readOnly, isTrue);

      await uncoverSheet(tester);
      expectSheet(tester, open: false);
      expect(find.byType(CopyScreen), findsOneWidget);
      expect(find.text(savedText), findsOneWidget);
    });

    testWidgets('a copy that is gone closes it once the pop-up has gone', (
      tester,
    ) async {
      await covered(tester);
      answer.completeError(
        const GameCollectionCopyNotFoundException('gone'),
      );
      await settle(tester);

      await uncoverSheet(tester);
      expectSheet(tester, open: false);
      expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
      expect(
        Focus.of(tester.element(find.text(backText))).hasPrimaryFocus,
        isTrue,
      );
    });

    testWidgets('a refusal shows at its field, and takes no focus from the '
        'pop-up', (tester) async {
      await covered(tester);
      answer.completeError(
        const GameCollectionRemotePermanentException(
          'refused',
          statusCode: 400,
          code: CollectionErrorCode.currencyUnknown,
        ),
      );
      await settle(tester);

      await uncoverSheet(tester);
      expectSheet(tester, open: true);
      expect(
        under(
          valueCurrencyKey,
          "This server doesn't accept XAD. Choose another currency.",
        ),
        findsOneWidget,
      );
    });
  });

  group('dismissed as it is sent', () {
    late Completer<CollectionCopy> answer;

    Future<void> leave(WidgetTester tester) async {
      answer = Completer();
      answering(() => answer.future);
      await open(tester);
      await type(tester, priceKey, '50');
      await press(tester);
      await dismiss(tester);
    }

    OutlinedButton edit(WidgetTester tester) =>
        tester.widget(find.byKey(CopyScreen.editKey));

    testWidgets('its refusal, landing on the way out, is said by the page '
        'alone', (tester) async {
      answer = Completer();
      answering(() => answer.future);
      await open(tester);
      await pick(tester, valueCurrencyKey, 'XAD');
      await press(tester);
      await dismissing(tester);
      answer.completeError(
        const GameCollectionRemotePermanentException(
          'refused',
          statusCode: 400,
          code: CollectionErrorCode.currencyUnknown,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expectSheet(tester, open: true);
      expect(
        find.textContaining("This server doesn't accept XAD"),
        findsNothing,
      );
      expect(focused(tester, valueCurrencyKey), isFalse);
      await tester.pumpAndSettle();

      expect(find.text(saveFailedText), findsOneWidget);
    });

    testWidgets('closes no page as it lands on the way out', (tester) async {
      answer = Completer();
      answering(() => answer.future);
      await open(tester);
      await type(tester, priceKey, '50');
      await press(tester);
      await dismissing(tester);
      answer.complete(fullCopy);
      await tester.pumpAndSettle();

      expect(find.byType(CopyScreen), findsOneWidget);
      expect(find.text(savedText), findsOneWidget);
    });

    testWidgets('Edit says it is saving and does nothing, as Remove', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await leave(tester);

      expect(
        find.descendant(
          of: find.byKey(CopyScreen.editKey),
          matching: find.text('Saving…'),
        ),
        findsOneWidget,
      );
      // Busy with its own press, which its label says, so it is not drawn as
      // unavailable, nor said to be by the gate round it.
      final edit = find.byKey(CopyScreen.editKey);
      expect(
        tester
            .widget<BgeOnlineOnly>(
              find.ancestor(of: edit, matching: find.byType(BgeOnlineOnly)),
            )
            .enabled,
        isTrue,
      );
      expect(
        tester
            .widget<RichText>(
              find.descendant(of: edit, matching: find.byType(RichText)),
            )
            .text
            .style!
            .color,
        Theme.of(tester.element(edit)).colorScheme.primary,
      );
      await tapInView(tester, find.byKey(CopyScreen.editKey));
      expectSheet(tester, open: false);
      for (final key in [CopyScreen.editKey, CopyScreen.removeKey]) {
        expect(
          tester.getSemantics(find.byKey(key)),
          isSemantics(
            hasEnabledState: true,
            isEnabled: false,
            isFocusable: true,
            hasTapAction: false,
          ),
        );
      }
      answer.complete(fullCopy);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(CopyScreen.editKey),
          matching: find.text('Edit'),
        ),
        findsOneWidget,
      );
      semantics.dispose();
    });

    testWidgets('Edit keeps the keyboard focus it had', (tester) async {
      answer = Completer();
      answering(() => answer.future);
      await openPage(tester);
      final node = Focus.of(tester.element(find.text('Edit')))..requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await type(tester, priceKey, '50');
      await press(tester);
      await dismiss(tester);
      expect(node.hasPrimaryFocus, isTrue);

      answer.complete(fullCopy);
      await tester.pumpAndSettle();
      expect(node.hasPrimaryFocus, isTrue);
      expect(edit(tester).focusNode, same(node));
    });

    testWidgets('says it once it is saved', (tester) async {
      await leave(tester);
      expect(find.byType(SnackBar), findsNothing);
      answer.complete(fullCopy);
      await tester.pumpAndSettle();

      expect(find.text(savedText), findsOneWidget);
      expect(find.byType(CopyScreen), findsOneWidget);
    });

    testWidgets('says a failure, and the next sheet does not', (
      tester,
    ) async {
      await leave(tester);
      answer.completeError(
        const GameCollectionRemoteTransientException('off'),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text(saveFailedText),
        ),
        findsOneWidget,
      );

      await tapInView(tester, find.byKey(CopyScreen.editKey));
      expectSheet(tester, open: true);
      expect(find.byKey(CopyForm.failureKey), findsNothing);
    });

    testWidgets('says nothing once the session has ended', (tester) async {
      for (final settle in [
        () => answer.complete(fullCopy),
        () => answer.completeError(
          const GameCollectionRemoteTransientException('off'),
        ),
      ]) {
        lease.isLive = true;
        entries = StreamController();
        addTearDown(entries.close);
        when(() => repository.watchCollectionListItem('gc_1'))
            .thenAnswer((_) => entries.stream);
        await tester.pumpWidget(const SizedBox.shrink());
        await leave(tester);
        lease.isLive = false;
        settle();
        await tester.pumpAndSettle();

        expect(find.byType(SnackBar), findsNothing);
      }
    });

    for (final (name, said, settle) in [
      (
        'saved',
        savedText,
        (Completer<CollectionCopy> a) => a.complete(fullCopy),
      ),
      (
        'failed',
        saveFailedText,
        (Completer<CollectionCopy> a) => a.completeError(
          const GameCollectionRemoteTransientException('off'),
        ),
      ),
      (
        'of a copy that was gone',
        saveFailedText,
        (Completer<CollectionCopy> a) => a.completeError(
          const GameCollectionCopyNotFoundException('gone'),
        ),
      ),
    ]) {
      testWidgets('and the page left, is said over the page the user went '
          'to: $name', (tester) async {
        await leave(tester);
        Navigator.of(tester.element(find.byType(CopyScreen))).pop();
        await tester.pumpAndSettle();
        settle(answer);
        await tester.pumpAndSettle();

        expect(find.text(said), findsOneWidget);
        expect(find.text(beneathText), findsOneWidget);
      });

      testWidgets('and the page left, says nothing once the session has '
          'ended: $name', (tester) async {
        await leave(tester);
        Navigator.of(tester.element(find.byType(CopyScreen))).pop();
        await tester.pumpAndSettle();
        lease.isLive = false;
        settle(answer);
        await tester.pumpAndSettle();

        expect(find.byType(SnackBar), findsNothing);
      });
    }
  });

  group('of a copy the server no longer has', () {
    void gone([GameCollectionRemoteException? error]) => answering(
      () => Future.error(
        error ?? const GameCollectionCopyNotFoundException('gone'),
      ),
    );

    /// Every live node of the semantics tree, its words by its id, over the
    /// frames that follow.
    Future<void> hear(WidgetTester tester, Map<int, String> live) async {
      for (var frame = 0; frame < 40; frame++) {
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

    for (final (name, error) in [
      ('the copy', const GameCollectionCopyNotFoundException('gone')),
      ('its entry', const GameCollectionNotFoundException('gone')),
    ]) {
      testWidgets(
        '($name) closes to the gone state, which is announced once, '
        'with the focus on the way back',
        (tester) async {
          final semantics = tester.ensureSemantics();
          gone(error);
          await open(tester);
          await type(tester, priceKey, '50');
          await tester.ensureVisible(find.byKey(CopyForm.submitKey));
          await tester.pumpAndSettle();
          final live = <int, String>{};
          await tester.tap(find.byKey(CopyForm.submitKey));
          await hear(tester, live);
          // The read it starts takes the copy out of the cache.
          copies.add(const [CollectionCopy(id: 'another')]);
          await hear(tester, live);
          entries.add(listItem('gc_1', title: 'Wingspan', quantity: 3));
          await hear(tester, live);

          expectSheet(tester, open: false);
          expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
          expect(refreshes, 1);
          expect(
            live.values.where((label) => label.contains(goneTitle)),
            ['$goneTitle\n$goneBody'],
          );
          expect(find.byType(SnackBar), findsNothing);
          expect(
            Focus.of(tester.element(find.text(backText))).hasPrimaryFocus,
            isTrue,
          );
          semantics.dispose();
        },
      );
    }

    testWidgets('focuses the way back from a keyboard alone, whatever the '
        'page focused before', (tester) async {
      gone();
      await openPage(tester);
      // The page remembers its back button, and Edit after it.
      Focus.of(
        tester.element(
          find.descendant(
            of: find.byType(BackButton),
            matching: find.byType(Icon),
          ),
        ),
      ).requestFocus();
      await tester.pumpAndSettle();
      Focus.of(tester.element(find.text('Edit'))).requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await type(tester, priceKey, '50');
      Focus.of(tester.element(find.text('Save'))).requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
      expect(
        Focus.of(tester.element(find.text(backText))).hasPrimaryFocus,
        isTrue,
      );
    });

    testWidgets('stays gone while the cache still lists it', (tester) async {
      gone();
      await open(tester);
      await type(tester, priceKey, '50');
      await submit(tester);
      copies.add([fullCopy.copyWith(note: 'Read again')]);
      await tester.pumpAndSettle();

      expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
    });

    testWidgets('dismissed as it is sent, shows the gone state and says no '
        'more', (tester) async {
      final answer = Completer<CollectionCopy>();
      answering(() => answer.future);
      await open(tester);
      await type(tester, priceKey, '50');
      await press(tester);
      await dismiss(tester);
      answer.completeError(
        const GameCollectionCopyNotFoundException('gone'),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  testWidgets('a copy that goes under the open form leaves it open, and the '
      'way back takes the focus as it closes', (tester) async {
    await openPage(tester);
    Focus.of(tester.element(find.text('Edit'))).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await type(tester, CopyForm.fromKey, 'A friend');
    copies.add(const [CollectionCopy(id: 'another')]);
    await tester.pumpAndSettle();
    expectSheet(tester, open: true);
    expect(under(CopyForm.fromKey, 'A friend'), findsOneWidget);

    await dismiss(tester);
    expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
    expect(
      Focus.of(tester.element(find.text(backText))).hasPrimaryFocus,
      isTrue,
    );
  });

  testWidgets('a copy that goes under the open form, on a page that focused '
      'something before Edit, gives the way back the focus too', (
    tester,
  ) async {
    await openPage(tester);
    Focus.of(
      tester.element(
        find.descendant(
          of: find.byType(BackButton),
          matching: find.byType(Icon),
        ),
      ),
    ).requestFocus();
    await tester.pumpAndSettle();
    Focus.of(tester.element(find.text('Edit'))).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await type(tester, CopyForm.fromKey, 'A friend');
    copies.add(const [CollectionCopy(id: 'another')]);
    await tester.pumpAndSettle();

    await dismiss(tester);
    expect(
      Focus.of(tester.element(find.text(backText))).hasPrimaryFocus,
      isTrue,
    );
  });

  testWidgets('gives focus back to Edit', (tester) async {
    await openPage(tester);
    final edit = Focus.of(tester.element(find.text('Edit')))..requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await type(tester, priceKey, '50');
    await submit(tester);

    expect(edit.hasPrimaryFocus, isTrue);
  });

  testWidgets('is opened once, however often it is asked for before it is '
      'up, and shows its own failure', (tester) async {
    final reading = Completer<String?>();
    when(() => repository.lastCopyCurrency()).thenAnswer((_) => reading.future);
    answering(
      () async => throw const GameCollectionRemoteTransientException('off'),
    );
    await openPage(tester);
    await tester.ensureVisible(find.byKey(CopyScreen.editKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(CopyScreen.editKey));
    await tester.tap(find.byKey(CopyScreen.editKey));
    reading.complete('USD');
    await tester.pumpAndSettle();
    expectSheet(tester, open: true);
    await type(tester, priceKey, '50');
    await submit(tester);
    expect(find.byKey(CopyForm.failureKey), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    await dismiss(tester);

    expectSheet(tester, open: false);
  });

  for (final root in [false, true]) {
    testWidgets('is not opened over a page that covers it meanwhile, '
        '${root ? 'on the root navigator' : 'beside it'}, nor once the copy '
        'is gone', (tester) async {
      var reading = Completer<String?>();
      when(() => repository.lastCopyCurrency())
          .thenAnswer((_) => reading.future);
      await openPage(tester);
      await tester.ensureVisible(find.byKey(CopyScreen.editKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(CopyScreen.editKey));
      await cover(tester, CopyScreen, root: root);
      reading.complete('USD');
      await tester.pumpAndSettle();
      expectSheet(tester, open: false);

      await uncover(tester);
      reading = Completer();
      await tester.tap(find.byKey(CopyScreen.editKey));
      copies.add(const [CollectionCopy(id: 'another')]);
      await tester.pumpAndSettle();
      reading.complete('USD');
      await tester.pumpAndSettle();
      expectSheet(tester, open: false);
      expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
    });
  }

  group('accessibility audit', () {
    Future<void> whole(WidgetTester tester) async {
      useViewSize(tester, Size(tester.view.physicalSize.width, 6000));
      await tester.pumpAndSettle();
      expectWholePage(tester, within: find.byKey(CopyForm.sheetKey));
    }

    auditScreen(
      'the sheet that edits a copy, the keyboard up',
      pump: (tester, theme) => open(tester, theme: theme),
      arrange: (tester) async {
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.pumpAndSettle();
      },
    );
    auditScreen(
      'the sheet that edits a copy, whole',
      pump: (tester, theme) => open(tester, theme: theme),
      arrange: whole,
    );
    auditScreen(
      'the sheet that edits a copy, offline, whole',
      pump: (tester, theme) => open(tester, theme: theme),
      arrange: (tester) async {
        offline.value = true;
        await whole(tester);
      },
    );
    auditScreen(
      'the sheet that edits a copy, refused at a field, whole',
      pump: (tester, theme) async {
        answering(
          () async => throw const GameCollectionRemotePermanentException(
            'refused',
            statusCode: 400,
            code: CollectionErrorCode.currencyUnknown,
          ),
        );
        await open(tester, theme: theme);
      },
      arrange: (tester) async {
        await type(tester, priceKey, '50');
        await submit(tester);
        await whole(tester);
      },
    );
    auditScreen(
      'the sheet that edits a copy, saving',
      pump: (tester, theme) async {
        answering(() => Completer<CollectionCopy>().future);
        await open(tester, theme: theme);
      },
      arrange: (tester) async {
        await type(tester, priceKey, '50');
        await press(tester);
      },
      settle: false,
    );
    auditScreen(
      'CopyScreen, saving, its sheet dismissed',
      pump: (tester, theme) async {
        answering(() => Completer<CollectionCopy>().future);
        await open(tester, theme: theme);
      },
      arrange: (tester) async {
        await type(tester, priceKey, '50');
        await press(tester);
        await dismiss(tester);
        await useWholePage(tester);
      },
    );
  });

  // From the form to the rows drift stores.
  group('over the real repository', () {
    testWidgets('an edit shows on the page as the server answered it, with '
        'nothing queued', (tester) async {
      final stored = StoredCollection();
      await stored.open(tester, [
        fullCopy.copyWith(createdAt: DateTime.utc(2025)),
      ]);
      when(
        () => remote.updateCopy(
          any(),
          any(),
          set: any(named: 'set'),
          clear: any(named: 'clear'),
        ),
      ).thenAnswer(
        (_) async => fullCopy.copyWith(
          condition: null,
          pricePaid: const Money(amount: 5000, currency: 'USD'),
        ),
      );
      await h.push(
        tester,
        CopyScreen(
          repository: stored.collection,
          remote: remote,
          sender: sender,
          session: lease,
          entryId: 'gc_1',
          copyId: 'c1',
          closeWithEntry: (_) => fail('nothing is removed here'),
        ),
      );
      await stored.settle(tester);
      await stored.tapAndSettle(tester, CopyScreen.editKey);
      await type(tester, priceKey, '50');
      await pick(tester, CopyForm.conditionKey, 'No condition');
      await stored.tapAndSettle(tester, CopyForm.submitKey);

      expectSheet(tester, open: false);
      expect(find.text(r'$50.00'), findsOneWidget);
      expect(find.text('No condition'), findsOneWidget);
      expect(find.text('A flea market'), findsOneWidget);
      expect(
        await tester.runAsync(stored.queue.getOutstandingEntries),
        isEmpty,
      );
      await stored.end(tester);
    });
  });
}
