import 'dart:async';

import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:game_collection/src/copies/partial_date_field.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';

import '../support/copy_form_harness.dart';
import '../support/list_items.dart';

const _removed = 'Removed a copy of Wingspan';
const _removedGame = 'Removed Wingspan';
const _refused =
    "The server didn't accept this change. See changes that couldn't sync.";
const _failed = "Couldn't remove your copy of Wingspan.";
const _onlyCopy =
    'This is your only copy, so Wingspan leaves your collection. Its plays, '
    'rating and comment are kept for if you add it again.';
const _entryText = 'The entry between';

final _today = PartialDate.day(2026, 11, 30);
final _op = RemoveCopyOperation(
  collectionId: 'gc_1',
  copyId: 'c1',
  removedOn: _today,
);
const QueuedCollectionOp? _nothing = null;

const String _date = RemoveFromCollectionDialog.removedOn;
final Key _precision = PartialDateField.precisionKey(_date);
final Key _year = PartialDateField.yearKey(_date);

/// Pins removing a copy from its own page (#1134, #264): what it is asked, what
/// it removes, what closes, what is said, and where focus goes.
void main() {
  late CopyFormHarness h;

  /// Closes both pages, as the shell does.
  var closedWithEntry = 0;

  setUpAll(CopyFormHarness.registerFallbacks);

  Future<QueuedCollectionOp?> anyRemoval() => h.repository.removeCopy(
    collectionId: any(named: 'collectionId'),
    copyId: any(named: 'copyId'),
    removedOn: any(named: 'removedOn'),
    reason: any(named: 'reason'),
  );

  /// The copy leaves what is listed as the repository answers, and the entry
  /// with it where it is the [last].
  void answering({bool last = false}) {
    when(anyRemoval).thenAnswer((_) async {
      h.copies.add(last ? const [] : const [CollectionCopy(id: 'c2')]);
      if (last) h.entries.add(null);
      return (syncQueueId: 'sq', operation: _op);
    });
    when(
      () => h.repository.getCollectionEntry(
        platformGameId: any(named: 'platformGameId'),
        medium: any(named: 'medium'),
      ),
    ).thenAnswer((_) async => last ? null : listItem('gc_1').entry);
  }

  /// Holds the removal's write open.
  Completer<QueuedCollectionOp?> holding({bool last = false}) {
    answering(last: last);
    final writing = Completer<QueuedCollectionOp?>();
    when(anyRemoval).thenAnswer((_) => writing.future);
    return writing;
  }

  setUp(() {
    h = CopyFormHarness();
    closedWithEntry = 0;
    answering();
  });

  tearDown(() => h.dispose());

  Widget page() => CopyScreen(
    repository: h.repository,
    remote: h.remote,
    sender: h.sender,
    session: h.lease,
    entryId: 'gc_1',
    copyId: 'c1',
    closeWithEntry: (context) {
      closedWithEntry++;
      Navigator.of(context)
        ..pop()
        ..pop();
    },
  );

  /// The copy's page over its entry's, over a list.
  Future<void> open(
    WidgetTester tester, {
    CollectionCopy? copy,
    bool only = false,
    ThemeData? theme,
  }) async {
    h.entries.add(listItem('gc_1', title: 'Wingspan', quantity: only ? 1 : 2));
    h.copies.add([copy ?? fullCopy, if (!only) const CollectionCopy(id: 'c2')]);
    await h.push(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => page()),
            ),
            child: const Text(_entryText),
          ),
        ),
      ),
      theme: theme,
    );
    await tester.tap(find.text(_entryText));
    await tester.pumpAndSettle();
  }

  Future<void> ask(WidgetTester tester) =>
      tapInView(tester, find.byKey(CopyScreen.removeKey));

  Future<void> confirm(WidgetTester tester) =>
      tapInView(tester, find.byKey(RemoveFromCollectionDialog.confirmKey));

  Future<void> keep(WidgetTester tester) =>
      tapInView(tester, find.byKey(RemoveFromCollectionDialog.cancelKey));

  /// The entry and copy of each removal asked for, and what was said of it.
  List<(String, String, PartialDate?, GameRemovalReason?)> removals() {
    final captured = verify(
      () => h.repository.removeCopy(
        collectionId: captureAny(named: 'collectionId'),
        copyId: captureAny(named: 'copyId'),
        removedOn: captureAny(named: 'removedOn'),
        reason: captureAny(named: 'reason'),
      ),
    ).captured;
    return [
      for (var i = 0; i < captured.length; i += 4)
        (
          captured[i] as String,
          captured[i + 1] as String,
          captured[i + 2] as PartialDate?,
          captured[i + 3] as GameRemovalReason?,
        ),
    ];
  }

  void removedNothing() => verifyNever(anyRemoval);

  /// The copy goes, removed on another device.
  Future<void> goes(WidgetTester tester) async {
    h.copies.add(const [CollectionCopy(id: 'c2')]);
    await tester.pumpAndSettle();
  }

  FocusNode focusOf(WidgetTester tester, String label) =>
      Focus.of(tester.element(find.text(label)));

  Finder bar(String text) =>
      find.descendant(of: find.byType(SnackBar), matching: find.text(text));

  /// Waits out the bar, which lies over the page's end.
  Future<void> barGone(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  }

  void expectOpen({required bool open}) => expect(
    find.byType(CopyScreen),
    open ? findsOneWidget : findsNothing,
  );

  group('asks', () {
    testWidgets('of one of several copies', (tester) async {
      await open(tester);
      await ask(tester);

      expect(find.text('Remove this copy?'), findsOneWidget);
      expect(find.text(_onlyCopy), findsNothing);
      removedNothing();
    });

    testWidgets('of the only copy, saying the game goes', (tester) async {
      await open(tester, only: true);
      await ask(tester);

      expect(find.text('Remove this copy?'), findsOneWidget);
      expect(find.text(_onlyCopy), findsOneWidget);
    });

    testWidgets('of one that is the only one once the other has gone', (
      tester,
    ) async {
      await open(tester);
      await ask(tester);
      h.entries.add(listItem('gc_1', title: 'Wingspan'));
      h.copies.add([fullCopy]);
      await tester.pumpAndSettle();

      expect(find.text(_onlyCopy), findsOneWidget);
    });

    // Copies this device doesn't hold are owned all the same.
    testWidgets('of the one copy held of several that are owned', (
      tester,
    ) async {
      await open(tester);
      h.copies.add([fullCopy]);
      await tester.pumpAndSettle();
      await ask(tester);

      expect(find.text(_onlyCopy), findsNothing);
    });

    testWidgets('and does nothing where it is kept, and gives focus back', (
      tester,
    ) async {
      await open(tester);
      focusOf(tester, 'Remove').requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await keep(tester);

      removedNothing();
      expectOpen(open: true);
      expect(focusOf(tester, 'Remove').hasPrimaryFocus, isTrue);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('once, and removes once, however often it is pressed', (
      tester,
    ) async {
      await open(tester);
      focusOf(tester, 'Remove').requestFocus();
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

      expect(removals(), hasLength(1));
      expect(find.byType(RemoveFromCollectionDialog), findsNothing);
      expect(find.text(_entryText), findsOneWidget);
    });
  });

  group('removes', () {
    testWidgets('the copy, with no reason given and its date left at today '
        'for the repository to say, and goes back to the entry', (
      tester,
    ) async {
      await open(tester);
      await ask(tester);
      await confirm(tester);

      expect(removals(), [('gc_1', 'c1', null, null)]);
      verify(() => h.sender.deliver('sq', _op)).called(1);
      expectOpen(open: false);
      expect(find.text(_entryText), findsOneWidget);
      expect(closedWithEntry, 0);
      expect(bar(_removed), findsOneWidget);
    });

    testWidgets('for the reason and on the date it was told', (tester) async {
      await open(tester);
      await ask(tester);
      await pick(tester, RemoveFromCollectionDialog.reasonKey, 'Sold');
      await pick(tester, _precision, 'Year');
      await type(tester, _year, '2025');
      await confirm(tester);

      expect(removals(), [
        ('gc_1', 'c1', PartialDate.year(2025), GameRemovalReason.sold),
      ]);
    });

    testWidgets('the only copy, and closes the entry with it', (tester) async {
      answering(last: true);
      await open(tester, only: true);
      await ask(tester);
      await confirm(tester);

      expect(closedWithEntry, 1);
      expectOpen(open: false);
      expect(find.text(_entryText), findsNothing);
      expect(find.text(beneathText), findsOneWidget);
      expect(bar(_removedGame), findsOneWidget);
    });

    testWidgets('with no connection, a copy that has not synced', (
      tester,
    ) async {
      when(() => h.sender.deliver(any(), any()))
          .thenAnswer((_) async => const SyncNotClaimed());
      h.offline.value = true;
      await open(tester, copy: bareCopy.copyWith(isLocalOnly: true));
      await ask(tester);
      await confirm(tester);

      expect(removals(), [('gc_1', 'c1', null, null)]);
      expectOpen(open: false);
      expect(
        bar('$_removed on this device. It will sync when it can.'),
        findsOneWidget,
      );
    });
  });

  group('the date', () {
    testWidgets('is refused before the copy was acquired, at its field', (
      tester,
    ) async {
      await open(
        tester,
        copy: bareCopy.copyWith(acquiredOn: PartialDate.month(2019, 3)),
      );
      await ask(tester);
      await pick(tester, _precision, 'Year');
      await type(tester, _year, '2018');
      await confirm(tester);

      expect(
        under(_year, 'You got this copy later: March 2019.'),
        findsOneWidget,
      );
      expect(focused(tester, _year), isTrue);
      removedNothing();

      // "2019" may be after "2019-03".
      await type(tester, _year, '2019');
      await confirm(tester);
      expect(removals().single.$3, PartialDate.year(2019));
    });

    testWidgets('starts where the copy was acquired, if that is later than '
        'today', (tester) async {
      final tomorrow = PartialDate.day(2026, 12, 1);
      await open(tester, copy: bareCopy.copyWith(acquiredOn: tomorrow));
      await ask(tester);
      await confirm(tester);

      expect(removals().single.$3, tomorrow);
    });
  });

  group('says', () {
    for (final (name, last, delivery, text) in [
      ('that it is gone', false, const SyncDelivered(), _removed),
      (
        'that it will sync',
        false,
        const SyncNotClaimed(),
        '$_removed on this device. It will sync when it can.',
      ),
      ('that it was refused', false, SyncParked(Exception('no')), _refused),
      ('that the game is gone', true, const SyncDelivered(), _removedGame),
      (
        'that the game going will sync',
        true,
        const SyncNotClaimed(),
        '$_removedGame on this device. It will sync when it can.',
      ),
      ('that the game was refused', true, SyncParked(Exception('')), _refused),
    ]) {
      testWidgets(name, (tester) async {
        when(() => h.sender.deliver(any(), any()))
            .thenAnswer((_) async => delivery);
        answering(last: last);
        await open(tester, only: last);
        await ask(tester);
        await confirm(tester);

        expectOpen(open: false);
        expect(bar(text), findsOneWidget);
        expect(find.byType(SnackBar), findsOneWidget);
      });
    }

    testWidgets('that it was removed where it had been already', (
      tester,
    ) async {
      when(anyRemoval).thenAnswer((_) async => _nothing);
      await open(tester);
      await ask(tester);
      await confirm(tester);

      expectOpen(open: false);
      expect(bar(_removed), findsOneWidget);
    });

    testWidgets('that it failed, and stays, with nothing held and the focus '
        'on Remove', (tester) async {
      when(anyRemoval).thenThrow(StateError('disposed'));
      await open(tester);
      focusOf(tester, 'Remove').requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await confirm(tester);

      expectOpen(open: true);
      expect(bar(_failed), findsOneWidget);
      expect(focusOf(tester, 'Remove').hasPrimaryFocus, isTrue);
      expect(
        tester.widget<OutlinedButton>(find.byKey(CopyScreen.editKey)).onPressed,
        isNotNull,
      );

      await barGone(tester);
      answering();
      await ask(tester);
      await confirm(tester);
      expectOpen(open: false);
    });
  });

  group('while it is under way', () {
    SemanticsFinder node(String label) => find.semantics.byLabel(label);

    testWidgets('Remove says so and keeps its focus, Edit is unavailable, and '
        'neither does anything', (tester) async {
      final semantics = tester.ensureSemantics();
      final writing = holding();
      await open(tester);
      focusOf(tester, 'Remove').requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await confirm(tester);

      expect(
        node('Removing…').evaluate().single,
        isSemantics(
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          isLiveRegion: true,
          isFocused: true,
          hasTapAction: false,
        ),
      );
      expect(
        tester.getSemantics(find.byKey(CopyScreen.editKey)),
        isSemantics(
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          hasTapAction: false,
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tapInView(tester, find.byKey(CopyScreen.editKey));
      await tapInView(tester, find.byKey(CopyScreen.removeKey));
      expectSheet(tester, open: false);
      expect(find.byType(RemoveFromCollectionDialog), findsNothing);

      // As it is on the page's way out, too.
      writing.complete((syncQueueId: 'sq', operation: _op));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expectOpen(open: true);
      expect(find.text('Removing…'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(removals(), hasLength(1));
      expectOpen(open: false);
      semantics.dispose();
    });

    // A screen reader's double tap on Remove leaves it there.
    testWidgets('Edit keeps the keyboard focus it has, and has it back if the '
        'removal fails', (tester) async {
      final semantics = tester.ensureSemantics();
      final writing = holding();
      await open(tester);
      final edit = focusOf(tester, 'Edit')..requestFocus();
      await tester.pumpAndSettle();
      tester.semantics.tap(node('Remove'));
      await tester.pumpAndSettle();
      await confirm(tester);
      expect(
        tester.getSemantics(find.byKey(CopyScreen.editKey)),
        isSemantics(isFocused: true, hasEnabledState: true, isEnabled: false),
      );

      writing.completeError(StateError('disposed'));
      await tester.pumpAndSettle();
      expect(edit.hasPrimaryFocus, isTrue);
      semantics.dispose();
    });

    // Edit, pressed first, reads its currency before its sheet is up.
    for (final (name, landed) in [
      ('while it is under way', false),
      ('as it has landed', true),
    ]) {
      testWidgets('no edit sheet opens over it, its currency read $name', (
        tester,
      ) async {
        final reading = Completer<String?>();
        when(h.repository.lastCopyCurrency).thenAnswer((_) => reading.future);
        final writing = holding();
        await open(tester);
        await tapInView(tester, find.byKey(CopyScreen.editKey));
        expectSheet(tester, open: false);
        await ask(tester);
        await confirm(tester);
        expect(find.text('Removing…'), findsOneWidget);

        if (landed) {
          writing.complete((syncQueueId: 'sq', operation: _op));
          await tester.pump();
          await tester.pump();
        }
        reading.complete('USD');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expectSheet(tester, open: false);

        if (!landed) writing.complete((syncQueueId: 'sq', operation: _op));
        await tester.pumpAndSettle();
        expectSheet(tester, open: false);
        expectOpen(open: false);
        expect(bar(_removed), findsOneWidget);
      });
    }

    testWidgets('an edit sheet opens once one has failed, its currency read '
        'by then', (tester) async {
      final reading = Completer<String?>();
      when(h.repository.lastCopyCurrency).thenAnswer((_) => reading.future);
      when(anyRemoval).thenThrow(StateError('disposed'));
      await open(tester);
      await tapInView(tester, find.byKey(CopyScreen.editKey));
      await ask(tester);
      await confirm(tester);
      expect(bar(_failed), findsOneWidget);

      reading.complete('USD');
      await tester.pumpAndSettle();
      expectSheet(tester, open: true);
    });

    testWidgets('its copy going, and its entry, are not shown as gone', (
      tester,
    ) async {
      final writing = holding(last: true);
      await open(tester, only: true);
      await ask(tester);
      await confirm(tester);
      h.copies.add(const []);
      h.entries.add(null);
      await tester.pumpAndSettle();

      expect(find.byKey(CopyScreen.goneKey), findsNothing);
      expect(find.text('A flea market'), findsOneWidget);

      writing.complete((syncQueueId: 'sq', operation: _op));
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          find.byKey(CopyScreen.goneKey, skipOffstage: false),
          findsNothing,
        );
      }
      await tester.pumpAndSettle();
      expect(closedWithEntry, 1);
    });

    testWidgets('one that lands under another page is said over it, and shows '
        'the copy gone, with nothing held, once that has gone', (tester) async {
      final writing = holding(last: true);
      await open(tester, only: true);
      await ask(tester);
      await confirm(tester);
      await cover(tester, CopyScreen);
      h.copies.add(const []);
      h.entries.add(null);
      writing.complete((syncQueueId: 'sq', operation: _op));
      await tester.pumpAndSettle();

      expect(find.text('A page over it'), findsOneWidget);
      expect(closedWithEntry, 0);
      expect(bar(_removedGame), findsOneWidget);

      await uncover(tester);
      expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
      // It comes back, as where its removal is discarded.
      h.entries.add(listItem('gc_1', title: 'Wingspan'));
      h.copies.add([fullCopy]);
      await barGone(tester);
      await ask(tester);
      expect(find.byType(RemoveFromCollectionDialog), findsOneWidget);
    });

    testWidgets('and the page left, it is said over the page the user went '
        'to, which stays', (tester) async {
      final writing = holding(last: true);
      await open(tester, only: true);
      await ask(tester);
      await confirm(tester);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expectOpen(open: false);

      writing.complete((syncQueueId: 'sq', operation: _op));
      await tester.pumpAndSettle();

      expect(bar(_removedGame), findsOneWidget);
      expect(find.text(_entryText), findsOneWidget);
      expect(closedWithEntry, 0);
    });

    testWidgets('and the page left, a failure is said there', (tester) async {
      final writing = holding();
      await open(tester);
      await ask(tester);
      await confirm(tester);
      await tester.pageBack();
      await tester.pumpAndSettle();

      writing.completeError(StateError('disposed'));
      await tester.pumpAndSettle();

      expect(bar(_failed), findsOneWidget);
    });

    testWidgets('and the page on its way out, it is said once, and nothing '
        'else closes', (tester) async {
      final writing = holding(last: true);
      await open(tester, only: true);
      await ask(tester);
      await confirm(tester);
      await tester.pageBack();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expectOpen(open: true);

      writing.complete((syncQueueId: 'sq', operation: _op));
      await tester.pumpAndSettle();

      expect(bar(_removedGame), findsOneWidget);
      expect(find.text(_entryText), findsOneWidget);
      expect(closedWithEntry, 0);
    });

    for (final exiting in [true, false]) {
      testWidgets(
        'and the page left${exiting ? ', still on its way out' : ''}, '
        'nothing is said once the session has ended',
        (tester) async {
          final writing = holding();
          await open(tester);
          await ask(tester);
          await confirm(tester);
          await tester.pageBack();
          await tester.pump();
          if (!exiting) await tester.pumpAndSettle();
          h.lease.isLive = false;

          writing.complete((syncQueueId: 'sq', operation: _op));
          await tester.pumpAndSettle();

          expect(find.byType(SnackBar), findsNothing);
        },
      );
    }
  });

  group('a copy that goes', () {
    /// The way the pop-up over the page is closed.
    for (final (name, close) in <(String, Future<void> Function(WidgetTester))>[
      ('kept', keep),
      ('confirmed', confirm),
    ]) {
      testWidgets('with the dialog open, and $name, shows it gone, says so '
          'once, and focus is on the way back', (tester) async {
        final semantics = tester.ensureSemantics();
        await open(tester);
        await ask(tester);
        await goes(tester);
        expect(find.byType(RemoveFromCollectionDialog), findsOneWidget);
        expect(announced('$goneTitle\n$goneBody'), findsNothing);

        await close(tester);

        removedNothing();
        expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
        expect(announced('$goneTitle\n$goneBody'), findsOne);
        expect(find.byType(SnackBar), findsNothing);
        expect(focusOf(tester, backText).hasPrimaryFocus, isTrue);
        semantics.dispose();
      });
    }

    testWidgets('with the dialog open from a keyboard, on a page that focused '
        'something before, leaves focus on the way back', (tester) async {
      await open(tester);
      focusOf(tester, 'Edit').requestFocus();
      await tester.pump();
      focusOf(tester, 'Remove').requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await goes(tester);
      await keep(tester);

      expect(focusOf(tester, backText).hasPrimaryFocus, isTrue);
    });

    // Hidden by the pop-up's barrier and shown again as it closes, a live
    // region is read again.
    for (final root in [true, false]) {
      testWidgets('is not said again as a pop-up over it closes '
          '(${root ? 'on the root navigator' : 'beside it'})', (tester) async {
        final semantics = tester.ensureSemantics();
        await open(tester);
        await goes(tester);
        expect(announced('$goneTitle\n$goneBody'), findsOne);

        unawaited(
          showDialog<void>(
            context: tester.element(find.byKey(CopyScreen.goneKey)),
            useRootNavigator: root,
            builder: (_) => const AlertDialog(content: Text('Over it')),
          ),
        );
        await tester.pumpAndSettle();
        Navigator.of(tester.element(find.text('Over it'))).pop();
        for (var i = 0; i < 30; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(announced('$goneTitle\n$goneBody'), findsNothing);
        }
        await tester.pumpAndSettle();

        // Read when it is come to.
        expect(find.semantics.byLabel('$goneTitle\n$goneBody'), findsOne);
        semantics.dispose();
      });
    }

    testWidgets('and comes back, as where its removal is discarded, hands '
        'focus on the way back to Edit', (tester) async {
      await open(tester);
      focusOf(tester, 'Remove').requestFocus();
      await tester.pumpAndSettle();
      await goes(tester);
      expect(focusOf(tester, backText).hasPrimaryFocus, isTrue);

      h.copies.add([fullCopy]);
      await tester.pumpAndSettle();

      expect(focusOf(tester, 'Edit').hasPrimaryFocus, isTrue);
    });

    testWidgets('and comes back with no connection, hands it to Remove', (
      tester,
    ) async {
      await open(tester);
      focusOf(tester, 'Remove').requestFocus();
      await tester.pumpAndSettle();
      await goes(tester);
      h.offline.value = true;
      h.copies.add([fullCopy]);
      await tester.pumpAndSettle();

      expect(focusOf(tester, 'Remove').hasPrimaryFocus, isTrue);
    });

    testWidgets('and comes back, takes no focus where there was none', (
      tester,
    ) async {
      await open(tester);
      await goes(tester);
      h.copies.add([fullCopy]);
      await tester.pumpAndSettle();

      expect(focusOf(tester, 'Edit').hasPrimaryFocus, isFalse);
      expect(focusOf(tester, 'Remove').hasPrimaryFocus, isFalse);
    });

    testWidgets('and comes back, goes again, is said again', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester);
      await goes(tester);
      h.copies.add([fullCopy]);
      await tester.pumpAndSettle();
      await goes(tester);

      expect(announced('$goneTitle\n$goneBody'), findsOne);
      semantics.dispose();
    });
  });

  testWidgets('is not asked over a page that covers it, nor once it is gone', (
    tester,
  ) async {
    await open(tester);
    final remove = tester
        .widget<OutlinedButton>(find.byKey(CopyScreen.removeKey))
        .onPressed!;
    await cover(tester, CopyScreen);
    remove();
    await tester.pumpAndSettle();
    expect(find.byType(RemoveFromCollectionDialog), findsNothing);

    await uncover(tester);
    await goes(tester);
    remove();
    await tester.pumpAndSettle();
    expect(find.byType(RemoveFromCollectionDialog), findsNothing);
  });

  group('over the real repository,', () {
    late StoredCollection stored;

    Future<void> openStored(
      WidgetTester tester,
      List<CollectionCopy> held,
    ) async {
      // Nothing reaches the server.
      when(() => h.sender.deliver(any(), any()))
          .thenAnswer((_) async => const SyncNotClaimed());
      stored = StoredCollection();
      await stored.open(tester, held);
      await h.push(
        tester,
        CollectionEntryScreen(
          repository: stored.collection,
          sender: h.sender,
          session: h.lease,
          entryId: 'gc_1',
          onOpenCopy: (context, copyId) => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => CopyScreen(
                repository: stored.collection,
                remote: h.remote,
                sender: h.sender,
                session: h.lease,
                entryId: 'gc_1',
                copyId: copyId,
                closeWithEntry: (context) => Navigator.of(context)
                  ..pop()
                  ..pop(),
              ),
            ),
          ),
        ),
      );
      await stored.settle(tester);
    }

    Future<List<SyncOperation>> queued(WidgetTester tester) async => [
      for (final entry in (await tester.runAsync(
        stored.queue.getOutstandingEntries,
      ))!)
        entry.operation,
    ];

    Future<void> openRow(WidgetTester tester, String row) async {
      await tester.ensureVisible(find.text(row));
      focusOf(tester, row).requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await stored.settle(tester);
    }

    testWidgets('the reason and the date reach the queued op, and focus lands '
        'on the copies once the copy has gone', (tester) async {
      await openStored(tester, [
        CollectionCopy(id: 'a', createdAt: DateTime.utc(2024)),
        CollectionCopy(id: 'b', createdAt: DateTime.utc(2025)),
      ]);
      await openRow(tester, 'Copy 1');
      await stored.tapAndSettle(tester, CopyScreen.removeKey);
      await pick(tester, RemoveFromCollectionDialog.reasonKey, 'Given away');
      await pick(tester, _precision, 'Month');
      await type(tester, _year, '2025');
      await stored.tapAndSettle(
        tester,
        RemoveFromCollectionDialog.confirmKey,
      );

      final [op as RemoveCopyOperation] = await queued(tester);
      expect((op.collectionId, op.copyId), ('gc_1', 'a'));
      expect(op.reason, GameRemovalReason.gifted);
      expect(op.removedOn.precision, DatePrecision.month);
      expect(op.removedOn.year, 2025);
      expect(op.removedOnAssumed, isFalse);

      expectOpen(open: false);
      expect(find.text('Copies (1)'), findsOneWidget);
      expect(focusOf(tester, 'Copy 1').hasPrimaryFocus, isTrue);
      expect(
        bar('$_removed on this device. It will sync when it can.'),
        findsOneWidget,
      );
      await stored.end(tester);
    });

    testWidgets('no reason is left out, and the date is today', (tester) async {
      await openStored(tester, [
        CollectionCopy(id: 'a', createdAt: DateTime.utc(2024)),
        CollectionCopy(id: 'b', createdAt: DateTime.utc(2025)),
      ]);
      await openRow(tester, 'Copy 2');
      await stored.tapAndSettle(tester, CopyScreen.removeKey);
      final today = stored.collection.today();
      await stored.tapAndSettle(
        tester,
        RemoveFromCollectionDialog.confirmKey,
      );

      final [op as RemoveCopyOperation] = await queued(tester);
      expect(op.copyId, 'b');
      expect(op.reason, isNull);
      expect(op.toJson(), isNot(contains('reason')));
      expect(op.removedOn, today);
      // Nobody chose it, so the server may date it instead (#1134).
      expect(op.removedOnAssumed, isTrue);
      await stored.end(tester);
    });

    testWidgets("the last copy's removal closes both pages to the list, and "
        'never shows the entry gone', (tester) async {
      await openStored(tester, [
        CollectionCopy(id: 'a', createdAt: DateTime.utc(2024)),
      ]);
      await openRow(tester, 'Copy 1');
      await stored.tapAndSettle(tester, CopyScreen.removeKey);
      expect(find.text(_onlyCopy), findsOneWidget);
      await tapInView(
        tester,
        find.byKey(RemoveFromCollectionDialog.confirmKey),
      );
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 16));
        for (final gone in [
          CollectionEntryScreen.goneKey,
          CopyScreen.goneKey,
        ]) {
          expect(find.byKey(gone, skipOffstage: false), findsNothing);
        }
      }
      await stored.settle(tester);

      expectOpen(open: false);
      expect(find.byType(CollectionEntryScreen), findsNothing);
      expect(find.text(beneathText), findsOneWidget);
      expect(
        bar('$_removedGame on this device. It will sync when it can.'),
        findsOneWidget,
      );
      expect(
        (await queued(tester)).single,
        isA<RemoveCopyOperation>().having((op) => op.copyId, 'copyId', 'a'),
      );
      await stored.end(tester);
    });

    testWidgets('the game removed whole says why and when, and which date '
        'nobody chose', (tester) async {
      for (final (chosen, assumed) in [(false, true), (true, false)]) {
        await openStored(tester, [
          CollectionCopy(id: 'a', createdAt: DateTime.utc(2024)),
          CollectionCopy(id: 'b', createdAt: DateTime.utc(2025)),
        ]);
        await stored.tapAndSettle(tester, CollectionEntryScreen.removeKey);
        await pick(tester, RemoveFromCollectionDialog.reasonKey, 'Destroyed');
        if (chosen) await pick(tester, _precision, 'Year');
        final today = stored.collection.today();
        await stored.tapAndSettle(
          tester,
          RemoveFromCollectionDialog.confirmKey,
        );

        final [op as RemoveFromCollectionOperation] = await queued(tester);
        expect(op.reason, GameRemovalReason.destroyed);
        expect(op.removedOnAssumed, assumed);
        expect(op.removedOn, chosen ? PartialDate.year(today.year) : today);
        await stored.end(tester);
      }
    });

    group('a game added and removed before the server has its add', () {
      /// The entry's page, of a game of [quantity] copies added here.
      Future<({GameCollection entry, List<QueuedCollectionOp> queued})>
      openAdded(WidgetTester tester, {required int quantity}) async {
        when(() => h.sender.deliver(any(), any()))
            .thenAnswer((_) async => const SyncNotClaimed());
        stored = StoredCollection();
        await stored.open(tester, const []);
        final added = (await tester.runAsync(
          () => stored.collection.addToCollection(
            platformGameId: 'pg-1',
            medium: GameMedium.digital,
            quantity: quantity,
          ),
        ))!;
        await h.push(
          tester,
          CollectionEntryScreen(
            repository: stored.collection,
            sender: h.sender,
            session: h.lease,
            entryId: added.entry.id,
          ),
        );
        await stored.settle(tester);
        expect(find.text('Copies ($quantity)'), findsOneWidget);
        return added;
      }

      Future<List<SyncOperation>> removals(WidgetTester tester) async => [
        for (final op in await queued(tester))
          if (op is RemoveCopyOperation || op is RemoveFromCollectionOperation)
            op,
      ];

      for (final quantity in [1, 3]) {
        testWidgets('removes each of its $quantity copies, for the reason and '
            'on the date given, and closes as any removal does', (
          tester,
        ) async {
          final added = await openAdded(tester, quantity: quantity);
          await stored.tapAndSettle(tester, CollectionEntryScreen.removeKey);
          await pick(tester, RemoveFromCollectionDialog.reasonKey, 'Lost');
          await pick(tester, _precision, 'Year');
          await tapInView(
            tester,
            find.byKey(RemoveFromCollectionDialog.confirmKey),
          );
          for (var i = 0; i < 30; i++) {
            await tester.runAsync(() => Future<void>.delayed(Duration.zero));
            await tester.pump(const Duration(milliseconds: 16));
            expect(
              find.byKey(CollectionEntryScreen.goneKey, skipOffstage: false),
              findsNothing,
            );
          }
          await stored.settle(tester);

          final made = {
            for (final (:operation, syncQueueId: _) in added.queued)
              operation.madeCopyId,
          };
          final removed = [
            for (final op in await removals(tester)) op as RemoveCopyOperation,
          ];
          expect({for (final op in removed) op.copyId}, made);
          expect(removed, hasLength(quantity));
          for (final op in removed) {
            expect(op.collectionId, added.entry.id);
            expect(op.reason, GameRemovalReason.lost);
            expect(op.removedOn, PartialDate.year(2026));
            expect(op.removedOnAssumed, isFalse);
          }
          verify(
            () =>
                h.sender.deliver(any(), any(that: isA<RemoveCopyOperation>())),
          ).called(quantity);

          expect(find.byType(CollectionEntryScreen), findsNothing);
          expect(find.text(beneathText), findsOneWidget);
          expect(
            bar('$_removedGame on this device. It will sync when it can.'),
            findsOneWidget,
          );
          await stored.end(tester);
        });
      }

      testWidgets('with its date left at today, is removed today', (
        tester,
      ) async {
        await openAdded(tester, quantity: 2);
        await stored.tapAndSettle(tester, CollectionEntryScreen.removeKey);
        await stored.tapAndSettle(
          tester,
          RemoveFromCollectionDialog.confirmKey,
        );

        for (final op in await removals(tester)) {
          op as RemoveCopyOperation;
          expect(op.removedOn, stored.collection.today());
          expect(op.removedOnAssumed, isTrue);
          expect(op.reason, isNull);
        }
        await stored.end(tester);
      });

      // What decides is the entry as it is by then, not as the dialog opened.
      testWidgets('is removed whole where the add is answered with the dialog '
          'open', (tester) async {
        final added = await openAdded(tester, quantity: 1);
        await stored.tapAndSettle(tester, CollectionEntryScreen.removeKey);
        final [add] = added.queued;
        await tester.runAsync(
          () => stored.collection.reconcileFromServer(
            CollectionEntrySnapshot(
              entry: added.entry.copyWith(
                id: 'gc_server',
                isLocalOnly: false,
                isDirty: false,
              ),
              copies: const [CollectionCopy(id: 'server')],
            ),
            completedSyncQueueId: add.syncQueueId,
            copyMove: (
              localId: add.operation.madeCopyId!,
              serverId: 'server',
            ),
          ),
        );
        await stored.settle(tester);
        await stored.tapAndSettle(
          tester,
          RemoveFromCollectionDialog.confirmKey,
        );

        final [op as RemoveFromCollectionOperation] = await removals(tester);
        expect(op.collectionId, 'gc_server');
        expect(find.byType(CollectionEntryScreen), findsNothing);
        await stored.end(tester);
      });
    });

    // A copy acquired today, further east. The day here is one the dialog
    // refuses, so it must not be the one queued.
    testWidgets('the game removed whole, on a date that started later than '
        'today, says that date, as one that was given', (tester) async {
      final acquiredOn = PartialDate.day(2026, 12, 2);
      await openStored(tester, [
        CollectionCopy(id: 'a', createdAt: DateTime.utc(2024)),
        CollectionCopy(
          id: 'b',
          acquiredOn: acquiredOn,
          createdAt: DateTime.utc(2025),
        ),
      ]);
      expect(stored.collection.today().endsBefore(acquiredOn), isTrue);
      await stored.tapAndSettle(tester, CollectionEntryScreen.removeKey);
      await stored.tapAndSettle(
        tester,
        RemoveFromCollectionDialog.confirmKey,
      );

      final [op as RemoveFromCollectionOperation] = await queued(tester);
      expect(op.removedOn, acquiredOn);
      expect(op.removedOnAssumed, isFalse);
      await stored.end(tester);
    });
  });

  group('accessibility audit', () {
    Future<void> removing(WidgetTester tester) async {
      holding();
      await ask(tester);
      await confirm(tester);
      expect(find.text('Removing…'), findsOneWidget);
    }

    auditScreen(
      'CopyScreen, removing',
      pump: (tester, theme) => open(tester, theme: theme),
      arrange: removing,
    );
    auditScreen(
      'CopyScreen, removing, whole page',
      pump: (tester, theme) => open(tester, theme: theme),
      arrange: (tester) async {
        await removing(tester);
        await useWholePage(tester);
        expectWholePage(tester);
      },
    );
    auditScreen(
      'CopyScreen, a failed removal',
      pump: (tester, theme) => open(tester, theme: theme),
      arrange: (tester) async {
        when(anyRemoval).thenThrow(StateError('disposed'));
        await ask(tester);
        await confirm(tester);
        expect(bar(_failed), findsOneWidget);
      },
    );
    auditScreen(
      'CopyScreen, the remove dialog open',
      pump: (tester, theme) => open(tester, only: true, theme: theme),
      arrange: ask,
    );
    auditScreen(
      'CopyScreen, gone under the remove dialog',
      pump: (tester, theme) => open(tester, theme: theme),
      arrange: (tester) async {
        await ask(tester);
        await goes(tester);
        await keep(tester);
      },
    );
  });
}
