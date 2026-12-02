import 'dart:async';

import 'package:bge_test_support/session.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:game_collection/src/copies/copies_section.dart';
import 'package:game_collection/src/copies/copy_form.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';

import '../support/copy_form_harness.dart';
import '../support/fake_copies.dart';
import '../support/list_items.dart';

/// Pins adding a copy through its form (#1134), from its entry's page.
void main() {
  late CopyFormHarness h;
  late MockGameCollectionRepository repository;
  late MockSyncOperationSender sender;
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
  });

  tearDown(() => h.dispose());

  void queueing(Future<QueuedCollectionOp> Function(CopyDraft draft) write) =>
      when(
        () => repository.addCopy(
          collectionId: any(named: 'collectionId'),
          draft: any(named: 'draft'),
        ),
      ).thenAnswer(
        (call) => write(call.namedArguments[#draft] as CopyDraft),
      );

  QueuedCollectionOp queued(CopyDraft draft) => (
    syncQueueId: 'sq_1',
    operation: AddCopyOperation(
      collectionId: 'gc_1',
      clientRequestId: 'key_1',
      draft: draft,
    ),
  );

  setUp(() => queueing((draft) async => queued(draft)));

  /// The one draft that was queued.
  CopyDraft added() =>
      verify(
            () => repository.addCopy(
              collectionId: 'gc_1',
              draft: captureAny(named: 'draft'),
            ),
          ).captured.single
          as CopyDraft;

  void nothingAdded() => verifyNever(
    () => repository.addCopy(
      collectionId: any(named: 'collectionId'),
      draft: any(named: 'draft'),
    ),
  );

  Widget page() => CollectionEntryScreen(
    repository: repository,
    sender: sender,
    session: lease,
    entryId: 'gc_1',
  );

  Future<void> openPage(
    WidgetTester tester, {
    GameMedium medium = GameMedium.physical,
    ThemeData? theme,
  }) async {
    entries.add(
      listItem('gc_1', title: 'Wingspan', medium: medium, quantity: 2),
    );
    copies.add(const [bareCopy]);
    await h.push(tester, page(), theme: theme);
  }

  Future<void> open(
    WidgetTester tester, {
    GameMedium medium = GameMedium.physical,
    ThemeData? theme,
  }) async {
    await openPage(tester, medium: medium, theme: theme);
    await tapInView(tester, find.byKey(CopiesSection.addKey));
  }

  testWidgets('needs nothing filled in, and an empty add queues an empty '
      'draft', (tester) async {
    await open(tester);
    expect(find.text('Add a copy of Wingspan'), findsOneWidget);
    expect(
      find.text('Say what you know about it. Nothing here is required.'),
      findsOneWidget,
    );

    await submit(tester);

    expect(added(), CopyDraft.empty);
    verify(() => sender.deliver('sq_1', any())).called(1);
    expectSheet(tester, open: false);
    expect(find.text('Added another copy of Wingspan.'), findsOneWidget);
  });

  // A screen reader says the route's name as the sheet opens. Material's
  // sheet left it empty on iOS and macOS (#762).
  testWidgets("the sheet's route is named by its heading", (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester);

    expect(
      routeNameNode(
        tester,
        'Add a copy of Wingspan',
      ).flagsCollection.scopesRoute,
      isTrue,
    );
    semantics.dispose();
  }, variant: TargetPlatformVariant.all());

  testWidgets('queues all that was said', (tester) async {
    await open(tester);
    await pick(tester, CopyForm.conditionKey, 'Like new');
    await pick(tester, precisionKey, 'Month');
    await type(tester, yearKey, '2019');
    await pick(tester, monthKey, 'March');
    await type(tester, CopyForm.fromKey, ' A friend ');
    await type(tester, priceKey, '1,234.50');
    await type(tester, valueKey, '1250');
    await pick(tester, valueCurrencyKey, 'JPY');
    await type(tester, CopyForm.noteKey, writtenNote);
    await submit(tester);

    expect(
      added(),
      CopyDraft(
        condition: GameCondition.likeNew,
        acquiredOn: PartialDate.month(2019, 3),
        acquiredFrom: 'A friend',
        pricePaid: const Money(amount: 123450, currency: 'USD'),
        currentValue: const Money(amount: 1250, currency: 'JPY'),
        note: writtenNote,
      ),
    );
  });

  testWidgets('text of only spaces says nothing', (tester) async {
    await open(tester);
    await type(tester, CopyForm.fromKey, '  ');
    await type(tester, CopyForm.noteKey, ' \n ');
    await submit(tester);

    expect(added(), CopyDraft.empty);
  });

  for (final (precision, wire) in [
    ('Year', '2019'),
    ('Month', '2019-03'),
    ('Day', '2019-03-02'),
    ('Unknown', null),
  ]) {
    testWidgets('a date known to its $precision reaches the wire as $wire', (
      tester,
    ) async {
      await open(tester);
      await pick(tester, precisionKey, 'Day');
      await type(tester, yearKey, '2019');
      await pick(tester, monthKey, 'March');
      await type(tester, dayKey, '2');
      if (precision != 'Day') await pick(tester, precisionKey, precision);
      await submit(tester);

      final sent = verify(() => sender.deliver('sq_1', captureAny()));
      final json = (sent.captured.single as AddCopyOperation).toJson();
      expect((json['draft'] as Map)['acquiredOn'], wire);
    });
  }

  // It is the 1st already at UTC+14, and the 30th still in UTC.
  testWidgets('today for a user east of UTC is accepted, and the day after '
      'is refused at its field', (tester) async {
    await open(tester);
    await pick(tester, precisionKey, 'Day');
    await type(tester, yearKey, '2026');
    await pick(tester, monthKey, 'December');
    await type(tester, dayKey, '2');
    await submit(tester);

    nothingAdded();
    expect(under(dayKey, "This date hasn't come yet."), findsOneWidget);
    expect(focused(tester, dayKey), isTrue);

    await type(tester, dayKey, '1');
    await submit(tester);
    expect(added().acquiredOn, PartialDate.day(2026, 12, 1));
  });

  testWidgets('asks no condition of a digital copy', (tester) async {
    await open(tester, medium: GameMedium.digital);

    expect(find.byKey(CopyForm.conditionKey), findsNothing);
    expect(find.byKey(precisionKey), findsOneWidget);
    await submit(tester);
    expect(added(), CopyDraft.empty);
  });

  group('a new amount', () {
    void device(WidgetTester tester, Locale locale) {
      tester.platformDispatcher.localeTestValue = locale;
      addTearDown(tester.platformDispatcher.clearLocaleTestValue);
    }

    for (final (last, locale, currency) in [
      ('SEK', const Locale('en', 'DE'), 'SEK'),
      (null, const Locale('en', 'DE'), 'EUR'),
      ('XDR', const Locale('en', 'GB'), 'GBP'),
      (null, const Locale('en'), 'USD'),
    ]) {
      testWidgets('starts in $currency, $last used last, on a device in '
          '$locale', (tester) async {
        device(tester, locale);
        when(() => repository.lastCopyCurrency()).thenAnswer((_) async => last);
        await open(tester);

        for (final key in [priceCurrencyKey, valueCurrencyKey]) {
          expect(under(key, currency), findsOneWidget);
        }
        // Written and read in the app's locale, not the device's.
        await type(tester, priceKey, '12.50');
        await submit(tester);
        expect(
          added().pricePaid,
          Money(amount: 1250, currency: currency),
        );
      });
    }

    testWidgets("offers the device's currency beside the last used", (
      tester,
    ) async {
      device(tester, const Locale('en', 'DE'));
      when(() => repository.lastCopyCurrency()).thenAnswer((_) async => 'SEK');
      await open(tester);
      await tapInView(tester, find.byKey(priceCurrencyKey));

      expect(
        [
          for (final item
              in tester
                  .widgetList<MenuItemButton>(find.byType(MenuItemButton))
                  .take(3))
            ((item.child! as Semantics).child! as Text).data,
        ],
        ['SEK', 'EUR', 'AED'],
      );
    });

    testWidgets('with no amount typed says nothing, whatever its currency', (
      tester,
    ) async {
      await open(tester);
      await pick(tester, priceCurrencyKey, 'JPY');
      await submit(tester);

      expect(added(), CopyDraft.empty);
    });

    testWidgets('that is malformed is refused at its field, and nothing is '
        'queued', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester);
      await type(tester, priceKey, '12,50');
      await submit(tester);

      nothingAdded();
      expectSheet(tester, open: true);
      const message =
          'Enter it like 12.50, with a period before the decimals, and at '
          r'most $21,474,836.47.';
      expect(under(priceKey, message), findsOneWidget);
      expect(announced(message), findsOne);
      expect(focused(tester, priceKey), isTrue);
      expect(editable(tester, priceKey).controller.text, '12,50');
      semantics.dispose();
    });
  });

  group('text too long', () {
    for (final (name, key, max, length) in [
      ('where from', CopyForm.fromKey, '200', 201),
      ('the note', CopyForm.noteKey, '10,000', 10001),
    ]) {
      testWidgets('$name refuses $length characters, and takes one fewer', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await open(tester);
        await type(tester, key, 'a' * length);
        await submit(tester);

        nothingAdded();
        final count = length == 201 ? '201' : '10,001';
        final message = "That's $count characters. At most $max fit.";
        expect(under(key, message), findsOneWidget);
        expect(announced(message), findsOne);
        expect(focused(tester, key), isTrue);

        await type(tester, key, 'a' * (length - 1));
        await submit(tester);
        expectSheet(tester, open: false);
        semantics.dispose();
      });
    }

    // The server counts an emoji once, where Dart counts it twice.
    testWidgets('200 emoji are accepted as where from, and 201 are not', (
      tester,
    ) async {
      await open(tester);
      await type(tester, CopyForm.fromKey, '🎲' * 201);
      await submit(tester);
      nothingAdded();

      await type(tester, CopyForm.fromKey, '🎲' * 200);
      await submit(tester);
      expect(added().acquiredFrom, '🎲' * 200);
    });

    testWidgets('spaces around where from are not counted', (tester) async {
      await open(tester);
      await type(tester, CopyForm.fromKey, '  ${'a' * 200}  ');
      await submit(tester);

      expect(added().acquiredFrom, 'a' * 200);
    });
  });

  group('what became of it', () {
    testWidgets('works with no connection, and says it waits', (
      tester,
    ) async {
      offline.value = true;
      when(() => sender.deliver(any(), any())).thenAnswer(
        (_) async => SyncFailed(SyncFailure.unreachable, StateError('off')),
      );
      await open(tester);
      expect(submitButton(tester).onPressed, isNotNull);
      expect(find.text(offlineReason), findsNothing);
      await submit(tester);

      expect(added(), CopyDraft.empty);
      expect(
        find.text(
          "Added another copy of Wingspan on this device. It hasn't reached "
          'the server yet.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('says the server refused it', (tester) async {
      when(() => sender.deliver(any(), any()))
          .thenAnswer((_) async => SyncParked(StateError('refused')));
      await open(tester);
      await submit(tester);

      expect(
        find.text(
          "The server didn't accept your copy of Wingspan. It's saved on "
          'this device: review it from the home screen to try again or '
          'discard it.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('is queued once, on a double press', (tester) async {
      await open(tester);
      await tester.ensureVisible(find.byKey(CopyForm.submitKey));
      await tester.pumpAndSettle();
      final press = submitButton(tester).onPressed!;
      press();
      press();
      await tester.pumpAndSettle();

      added();
    });

    testWidgets('while it is being added every field is read-only and the '
        'button says so', (tester) async {
      final sending = Completer<SyncDelivery>();
      when(() => sender.deliver(any(), any()))
          .thenAnswer((_) => sending.future);
      await open(tester);
      await pick(tester, precisionKey, 'Day');
      await type(tester, yearKey, '2019');
      await pick(tester, monthKey, 'March');
      await type(tester, dayKey, '2');
      await tester.ensureVisible(find.byKey(CopyForm.submitKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(CopyForm.submitKey));
      await tester.pump();
      await tester.pump();

      expect(find.text('Adding…'), findsOneWidget);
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
      sending.complete(const SyncDelivered());
      await tester.pumpAndSettle();
      expectSheet(tester, open: false);
    });

    testWidgets('dismissed meanwhile, says so once it settles', (
      tester,
    ) async {
      final sending = Completer<SyncDelivery>();
      when(() => sender.deliver(any(), any()))
          .thenAnswer((_) => sending.future);
      await open(tester);
      await tester.ensureVisible(find.byKey(CopyForm.submitKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(CopyForm.submitKey));
      await tester.pump();
      await dismiss(tester);
      expect(find.byType(SnackBar), findsNothing);

      sending.complete(const SyncDelivered());
      await tester.pumpAndSettle();
      expect(find.text('Added another copy of Wingspan.'), findsOneWidget);
      expect(find.byType(CollectionEntryScreen), findsOneWidget);
    });

    testWidgets('landing as its sheet is on the way out closes no page', (
      tester,
    ) async {
      final sending = Completer<SyncDelivery>();
      when(() => sender.deliver(any(), any()))
          .thenAnswer((_) => sending.future);
      await open(tester);
      await tester.ensureVisible(find.byKey(CopyForm.submitKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(CopyForm.submitKey));
      await tester.pump();
      await dismissing(tester);
      sending.complete(const SyncDelivered());
      await tester.pumpAndSettle();

      expect(find.byType(CollectionEntryScreen), findsOneWidget);
      expect(find.text('Added another copy of Wingspan.'), findsOneWidget);
    });

    testWidgets('landing under a pop-up over its sheet, closes once that has '
        'gone, and is said', (tester) async {
      final sending = Completer<SyncDelivery>();
      when(() => sender.deliver(any(), any()))
          .thenAnswer((_) => sending.future);
      await open(tester);
      await tester.ensureVisible(find.byKey(CopyForm.submitKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(CopyForm.submitKey));
      await tester.pump();
      await coverSheet(tester);
      sending.complete(const SyncDelivered());
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      // The pop-up is not taken for it.
      expect(find.byKey(const Key('test.over')), findsOneWidget);
      expectSheet(tester, open: true);

      await uncoverSheet(tester);
      expectSheet(tester, open: false);
      expect(find.byType(CollectionEntryScreen), findsOneWidget);
      expect(find.text('Added another copy of Wingspan.'), findsOneWidget);
    });

    testWidgets('another copy can be added while a dismissed one is on its '
        'way', (tester) async {
      final sending = Completer<SyncDelivery>();
      when(() => sender.deliver(any(), any()))
          .thenAnswer((_) => sending.future);
      await open(tester);
      await tester.ensureVisible(find.byKey(CopyForm.submitKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(CopyForm.submitKey));
      await tester.pump();
      await dismiss(tester);

      await tapInView(tester, find.byKey(CopiesSection.addKey));
      expectSheet(tester, open: true);
      await tester.ensureVisible(find.byKey(CopyForm.submitKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(CopyForm.submitKey));
      sending.complete(const SyncDelivered());
      await tester.pumpAndSettle();

      verify(
        () => repository.addCopy(
          collectionId: 'gc_1',
          draft: any(named: 'draft'),
        ),
      ).called(2);
    });

    testWidgets('dismissed meanwhile, a failure is said too', (tester) async {
      final writing = Completer<QueuedCollectionOp>();
      queueing((_) => writing.future);
      await open(tester);
      await tester.ensureVisible(find.byKey(CopyForm.submitKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(CopyForm.submitKey));
      await tester.pump();
      await dismiss(tester);
      writing.completeError(StateError('gone'));
      await tester.pumpAndSettle();

      expect(
        find.text("Couldn't add another copy of Wingspan."),
        findsOneWidget,
      );
    });

    for (final (name, end) in [
      (
        'sent',
        (Completer<SyncDelivery> s) => s.complete(const SyncDelivered()),
      ),
      (
        'failed',
        (Completer<SyncDelivery> s) => s.completeError(StateError('')),
      ),
    ]) {
      testWidgets('is not said once the session has ended: $name', (
        tester,
      ) async {
        final sending = Completer<SyncDelivery>();
        when(() => sender.deliver(any(), any()))
            .thenAnswer((_) => sending.future);
        await open(tester);
        await tester.ensureVisible(find.byKey(CopyForm.submitKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(CopyForm.submitKey));
        await tester.pump();
        lease.isLive = false;
        end(sending);
        await tester.pumpAndSettle();

        expect(find.byType(SnackBar), findsNothing);
      });
    }

    testWidgets('closed with nothing added, says nothing', (tester) async {
      await open(tester);
      await type(tester, CopyForm.fromKey, 'A friend');
      await dismiss(tester);

      nothingAdded();
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('that could not be written', () {
    testWidgets('keeps what was typed and says nothing was saved, until an '
        'edit', (tester) async {
      final semantics = tester.ensureSemantics();
      queueing((_) async => throw StateError('disk'));
      await open(tester);
      await type(tester, CopyForm.fromKey, 'A friend');
      await submit(tester);

      expectSheet(tester, open: true);
      expect(
        find.descendant(
          of: find.byKey(CopyForm.failureKey),
          matching: find.textContaining(addFailedText, findRichText: true),
        ),
        findsOneWidget,
      );
      expect(
        find.semantics.byPredicate(
          (node) =>
              node.label.contains('Nothing was saved. Try again.') &&
              node.getSemanticsData().flagsCollection.isLiveRegion,
        ),
        findsOne,
      );
      expect(
        editable(tester, CopyForm.fromKey).controller.text,
        'A friend',
      );

      await type(tester, CopyForm.fromKey, 'A friend of mine');
      expect(find.byKey(CopyForm.failureKey), findsNothing);

      queueing((draft) async => queued(draft));
      await submit(tester);
      expectSheet(tester, open: false);
      semantics.dispose();
    });

    testWidgets('at the most copies an entry holds says so, announced, and '
        'keeps what was typed', (tester) async {
      final semantics = tester.ensureSemantics();
      queueing(
        (_) async => throw const CollectionCopyLimitExceeded(
          requested: 1,
          held: 100,
        ),
      );
      await open(tester);
      await type(tester, CopyForm.noteKey, 'A note');
      await submit(tester);

      expectSheet(tester, open: true);
      expect(
        find.semantics.byPredicate(
          (node) =>
              node.label.contains(
                'You already have 100 copies of this. An entry holds at most '
                '100.',
              ) &&
              node.getSemanticsData().flagsCollection.isLiveRegion,
        ),
        findsOne,
      );
      expect(
        editable(tester, CopyForm.noteKey).controller.text,
        'A note',
      );
      verifyNever(() => sender.deliver(any(), any()));
      semantics.dispose();
    });

    testWidgets('to an entry that is gone says so, announced, keeps what was '
        'typed, and does not ask to try again', (tester) async {
      final semantics = tester.ensureSemantics();
      queueing((_) async => throw const CollectionEntryNotFound('gc_1'));
      await open(tester);
      await type(tester, CopyForm.noteKey, 'A note');
      await submit(tester);

      expectSheet(tester, open: true);
      expect(
        find.semantics.byPredicate(
          (node) =>
              node.label.contains(addFailedText) &&
              node.label.contains(entryGoneText) &&
              node.getSemanticsData().flagsCollection.isLiveRegion,
        ),
        findsOne,
      );
      expect(
        find.textContaining('Try again', findRichText: true),
        findsNothing,
      );
      expect(
        editable(tester, CopyForm.noteKey).controller.text,
        'A note',
      );
      semantics.dispose();
    });

    testWidgets('to an entry that is gone, dismissed meanwhile, says so', (
      tester,
    ) async {
      final writing = Completer<QueuedCollectionOp>();
      queueing((_) => writing.future);
      await open(tester);
      await tester.ensureVisible(find.byKey(CopyForm.submitKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(CopyForm.submitKey));
      await tester.pump();
      await dismiss(tester);
      writing.completeError(const CollectionEntryNotFound('gc_1'));
      await tester.pumpAndSettle();

      expect(
        find.text("Couldn't add another copy of Wingspan. $entryGoneText"),
        findsOneWidget,
      );
    });

    testWidgets('leaves keyboard focus on its button', (tester) async {
      final writing = Completer<QueuedCollectionOp>();
      queueing((_) => writing.future);
      await open(tester);
      final button = Focus.of(tester.element(find.text('Add copy')))
        ..requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(button.hasPrimaryFocus, isFalse, reason: 'it is disabled');
      writing.completeError(StateError('disk'));
      await tester.pumpAndSettle();

      expect(button.hasPrimaryFocus, isTrue);
    });
  });

  group('its sheet', () {
    testWidgets('is opened once, however often it is asked for before it is '
        'up', (tester) async {
      final reading = Completer<String?>();
      when(() => repository.lastCopyCurrency())
          .thenAnswer((_) => reading.future);
      await openPage(tester);
      await tester.ensureVisible(find.byKey(CopiesSection.addKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(CopiesSection.addKey));
      await tester.tap(find.byKey(CopiesSection.addKey));
      reading.complete('USD');
      await tester.pumpAndSettle();
      expectSheet(tester, open: true);
      await dismiss(tester);

      expectSheet(tester, open: false);
      await tapInView(tester, find.byKey(CopiesSection.addKey));
      expectSheet(tester, open: true);
    });

    testWidgets('is not opened again by a second press whose currency is '
        'read once the first has closed', (tester) async {
      final reads = [Completer<String?>(), Completer<String?>()];
      var asked = 0;
      when(() => repository.lastCopyCurrency())
          .thenAnswer((_) => reads[asked++].future);
      await openPage(tester);
      await tester.ensureVisible(find.byKey(CopiesSection.addKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(CopiesSection.addKey));
      await tester.tap(find.byKey(CopiesSection.addKey));
      reads.first.complete('USD');
      await tester.pumpAndSettle();
      await dismiss(tester);
      reads.last.complete('USD');
      await tester.pumpAndSettle();

      expectSheet(tester, open: false);
    });

    testWidgets('is not opened over a page the user went to meanwhile', (
      tester,
    ) async {
      final reading = Completer<String?>();
      when(() => repository.lastCopyCurrency())
          .thenAnswer((_) => reading.future);
      await openPage(tester);
      await tester.ensureVisible(find.byKey(CopiesSection.addKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(CopiesSection.addKey));
      Navigator.of(tester.element(find.byType(CollectionEntryScreen))).pop();
      await tester.pumpAndSettle();
      reading.complete('USD');
      await tester.pumpAndSettle();

      expectSheet(tester, open: false);
      expect(find.text(beneathText), findsOneWidget);
    });

    for (final root in [false, true]) {
      testWidgets('is not opened over a page that covers it meanwhile, '
          '${root ? 'on the root navigator' : 'beside it'}', (tester) async {
        final reading = Completer<String?>();
        when(() => repository.lastCopyCurrency())
            .thenAnswer((_) => reading.future);
        await openPage(tester);
        await tester.ensureVisible(find.byKey(CopiesSection.addKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(CopiesSection.addKey));
        await cover(tester, CollectionEntryScreen, root: root);
        reading.complete('USD');
        await tester.pumpAndSettle();

        expectSheet(tester, open: false);
        expect(find.text('A page over it'), findsOneWidget);
      });
    }

    testWidgets('opens on the currency to start with though the last one '
        'could not be read', (tester) async {
      when(() => repository.lastCopyCurrency())
          .thenThrow(StateError('disposed'));
      await open(tester);

      expectSheet(tester, open: true);
      expect(under(priceCurrencyKey, 'USD'), findsOneWidget);
    });

    testWidgets('gives focus back to what opened it', (tester) async {
      await openPage(tester);
      await tester.ensureVisible(find.byKey(CopiesSection.addKey));
      final add = Focus.of(
        tester.element(
          find.descendant(
            of: find.byKey(CopiesSection.addKey),
            matching: find.byType(Text),
          ),
        ),
      )..requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await submit(tester);

      expect(add.hasPrimaryFocus, isTrue);
    });

    testWidgets('keeps the field being typed in above the keyboard, and '
        'ends above it', (tester) async {
      useViewSize(tester, const Size(320, 800));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await open(tester);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      for (final key in [CopyForm.fromKey, priceKey, valueKey]) {
        await tester.ensureVisible(find.byKey(key));
        await tester.pumpAndSettle();
        await tester.showKeyboard(find.byKey(key));
        await tester.pumpAndSettle();

        expect(
          tester
              .getRect(
                find.descendant(
                  of: find.byKey(key),
                  matching: find.byType(EditableText),
                ),
              )
              .bottom,
          lessThanOrEqualTo(500),
          reason: '$key',
        );
      }
      final position = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byKey(CopyForm.sheetKey),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.byKey(CopyForm.submitKey)).bottom,
        lessThanOrEqualTo(500),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('accessibility audit', () {
    Future<void> keyboard(WidgetTester tester) async {
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
    }

    Future<void> everyField(WidgetTester tester) async {
      await pick(tester, precisionKey, 'Day');
      await type(tester, yearKey, '2019');
      await pick(tester, monthKey, 'March');
      await type(tester, dayKey, '2');
    }

    Future<void> whole(WidgetTester tester) async {
      useViewSize(tester, Size(tester.view.physicalSize.width, 6000));
      await tester.pumpAndSettle();
      expectWholePage(tester, within: find.byKey(CopyForm.sheetKey));
    }

    auditScreen(
      'the sheet that adds a copy, the keyboard up',
      pump: (tester, theme) => open(tester, theme: theme),
      arrange: keyboard,
    );
    auditScreen(
      'the sheet that adds a copy, the keyboard up, at its end',
      pump: (tester, theme) => open(tester, theme: theme),
      arrange: (tester) async {
        await keyboard(tester);
        await tester.ensureVisible(find.byKey(CopyForm.submitKey));
      },
    );
    auditScreen(
      'the sheet that adds a copy, every field, whole',
      pump: (tester, theme) => open(tester, theme: theme),
      arrange: (tester) async {
        await everyField(tester);
        await whole(tester);
      },
    );
    auditScreen(
      'the sheet that adds a copy, refused, whole',
      pump: (tester, theme) => open(tester, theme: theme),
      arrange: (tester) async {
        await pick(tester, precisionKey, 'Day');
        await type(tester, CopyForm.fromKey, 'a' * 201);
        await type(tester, priceKey, 'x');
        await submit(tester);
        await whole(tester);
      },
    );
    auditScreen(
      'the sheet that adds a copy, failed, whole',
      pump: (tester, theme) async {
        queueing((_) async => throw StateError('disk'));
        await open(tester, theme: theme);
      },
      arrange: (tester) async {
        await submit(tester);
        await whole(tester);
      },
    );
    auditScreen(
      'the sheet that adds a copy, adding',
      pump: (tester, theme) async {
        queueing((_) => Completer<QueuedCollectionOp>().future);
        await open(tester, theme: theme);
      },
      arrange: (tester) async {
        await tester.ensureVisible(find.byKey(CopyForm.submitKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(CopyForm.submitKey));
      },
      settle: false,
    );
  });

  // From the form to the rows drift stores and the op the queue holds.
  group('over the real repository', () {
    testWidgets('a copy added offline is listed at once, waiting, and the '
        'queue holds what was said of it', (tester) async {
      offline.value = true;
      when(() => sender.deliver(any(), any())).thenAnswer(
        (_) async => SyncFailed(SyncFailure.unreachable, StateError('off')),
      );
      final stored = StoredCollection();
      await stored.open(tester, [
        fullCopy.copyWith(createdAt: DateTime.utc(2025)),
      ]);
      await h.push(
        tester,
        CollectionEntryScreen(
          repository: stored.collection,
          sender: sender,
          session: lease,
          entryId: 'gc_1',
        ),
      );
      await stored.settle(tester);
      await stored.tapAndSettle(tester, CopiesSection.addKey);
      // The last currency used, read from the copy there already.
      expect(under(priceCurrencyKey, 'USD'), findsOneWidget);
      await type(tester, CopyForm.fromKey, 'A friend');
      await type(tester, priceKey, '12.50');
      await pick(tester, precisionKey, 'Year');
      await type(tester, yearKey, '2019');
      await stored.tapAndSettle(tester, CopyForm.submitKey);

      expectSheet(tester, open: false);
      expect(find.text('Copies (2)'), findsOneWidget);
      expect(find.text('Not yet synced'), findsOneWidget);
      expect(find.text('Acquired 2019'), findsOneWidget);
      final outstanding = (await tester.runAsync(
        stored.queue.getOutstandingEntries,
      ))!;
      expect(
        (outstanding.single.operation as AddCopyOperation).draft,
        CopyDraft(
          acquiredOn: PartialDate.year(2019),
          acquiredFrom: 'A friend',
          pricePaid: const Money(amount: 1250, currency: 'USD'),
        ),
      );
      await stored.end(tester);
    });

    testWidgets('a copy of an entry removed under the open sheet says the '
        'entry is gone, and queues nothing', (tester) async {
      final stored = StoredCollection();
      await stored.open(tester, [
        fullCopy.copyWith(createdAt: DateTime.utc(2025)),
      ]);
      await h.push(
        tester,
        CollectionEntryScreen(
          repository: stored.collection,
          sender: sender,
          session: lease,
          entryId: 'gc_1',
        ),
      );
      await stored.settle(tester);
      await stored.tapAndSettle(tester, CopiesSection.addKey);
      await type(tester, CopyForm.noteKey, 'A note');
      await stored.remove(tester);
      await stored.tapAndSettle(tester, CopyForm.submitKey);

      expectSheet(tester, open: true);
      expect(
        find.textContaining(entryGoneText, findRichText: true),
        findsOneWidget,
      );
      expect(under(CopyForm.noteKey, 'A note'), findsOneWidget);
      expect(
        await tester.runAsync(stored.queue.getOutstandingEntries),
        isEmpty,
      );
      await stored.end(tester);
    });

    testWidgets('a copy cannot be added past the most an entry holds', (
      tester,
    ) async {
      final stored = StoredCollection();
      await stored.open(tester, [
        for (var i = 0; i < 100; i++)
          CollectionCopy(id: 'c$i', createdAt: DateTime.utc(2025)),
      ]);
      await h.push(
        tester,
        CollectionEntryScreen(
          repository: stored.collection,
          sender: sender,
          session: lease,
          entryId: 'gc_1',
        ),
      );
      await stored.settle(tester);
      await stored.tapAndSettle(tester, CopiesSection.addKey);
      await type(tester, CopyForm.noteKey, 'One too many');
      await stored.tapAndSettle(tester, CopyForm.submitKey);

      expectSheet(tester, open: true);
      expect(
        find.textContaining(
          'You already have 100 copies of this.',
          findRichText: true,
        ),
        findsOneWidget,
      );
      expect(under(CopyForm.noteKey, 'One too many'), findsOneWidget);
      expect(
        await tester.runAsync(stored.queue.getOutstandingEntries),
        isEmpty,
      );
      await stored.end(tester);
    });
  });
}
