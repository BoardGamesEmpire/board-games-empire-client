import 'dart:async';

import 'package:bge_test_support/session.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:di/di.dart' show LocalClockService;
import 'package:drift_storage/drift_storage.dart';
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/fake_copies.dart';
import '../support/list_items.dart';

class _MockGameCollectionRepository extends Mock
    implements GameCollectionRepository {}

class _MockSyncOperationSender extends Mock implements SyncOperationSender {}

class _MockRemote extends Mock implements GameCollectionRemoteDataSource {}

const _userId = 'user-abc';
const _openKey = Key('test.open_copy');
const _entryCopy = 'The entry beneath';
const _offlineReason = "You're offline. Connect to change this.";
const _unsyncedReason = 'You can edit this copy once it has synced.';
const _stuckReason =
    "This copy couldn't sync, so you can't edit it yet. See changes that "
    "couldn't sync.";
const _goneTitle = 'This copy is no longer here';
const _goneBody =
    'It may have been removed, perhaps on another device, or listed again '
    'once it synced.';
const _back = 'Back to your copies';

/// A note as its owner wrote it: Markdown, spaces and lines of its own.
const _writtenNote = '  **Missing** the bird feeder.\n\n# Kept at _home_  ';

final CollectionCopy _full = CollectionCopy(
  id: 'c1',
  release: const CopyRelease(
    id: 'r1',
    editionName: 'Deluxe Edition',
    releaseYear: 2019,
  ),
  condition: GameCondition.veryGood,
  acquiredOn: PartialDate.day(2020, 3, 2),
  acquiredFrom: 'A flea market',
  pricePaid: const Money(amount: 4999, currency: 'USD'),
  currentValue: const Money(amount: 12000, currency: 'EUR'),
  note: _writtenNote,
);

const _bare = CollectionCopy(id: 'c1');
const _unsynced = CollectionCopy(id: 'c1', isLocalOnly: true);

/// Pins one copy's page (#1134): each field set and unset, what it says of its
/// sync, Edit's reasons and the focus it keeps, the copy it follows and the
/// state it shows once there is none.
void main() {
  late _MockGameCollectionRepository repository;
  late _MockRemote remote;
  late StreamController<GameCollectionListItem?> entries;
  late FakeCopies copies;
  late ValueNotifier<bool> offline;

  /// The records whose changes are stuck.
  late ValueNotifier<Set<String>> stuck;

  setUp(() {
    repository = _MockGameCollectionRepository();
    remote = _MockRemote();
    entries = StreamController<GameCollectionListItem?>();
    copies = FakeCopies();
    offline = ValueNotifier(false);
    stuck = ValueNotifier(const {});
    when(() => repository.watchCollectionListItem('gc_1'))
        .thenAnswer((_) => entries.stream);
    when(() => repository.watchCopies('gc_1'))
        .thenAnswer((_) => copies.watch());
  });

  tearDown(() {
    unawaited(entries.close());
    unawaited(copies.close());
    offline.dispose();
    stuck.dispose();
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
      child: ValueListenableBuilder(
        valueListenable: stuck,
        builder: (context, recordIds, child) => BgeSyncStatusScope(
          waiting: 0,
          stuck: recordIds.length,
          stuckRecordIds: recordIds,
          child: child!,
        ),
        child: child,
      ),
    ),
    home: home,
  );

  Widget screen({
    GameCollectionRepository? over,
    String entryId = 'gc_1',
    String copyId = 'c1',
  }) => CopyScreen(
    repository: over ?? repository,
    remote: remote,
    sender: _MockSyncOperationSender(),
    session: FakeSessionLease(),
    entryId: entryId,
    copyId: copyId,
    closeWithEntry: (_) => fail('nothing is removed here'),
  );

  /// The page over [copy], as the app's home.
  Future<void> show(
    WidgetTester tester,
    CollectionCopy copy, {
    GameMedium medium = GameMedium.physical,
    ThemeData? theme,
  }) async {
    entries.add(listItem('gc_1', title: 'Wingspan', medium: medium));
    copies.add([copy]);
    await tester.pumpWidget(app(screen(), theme: theme));
    await tester.pumpAndSettle();
  }

  /// A page whose one button pushes the copy's, as the entry's does.
  Widget opener(Widget Function() page) => Scaffold(
    body: Builder(
      builder: (context) => TextButton(
        key: _openKey,
        onPressed: () =>
            Navigator.of(context)
                .push(MaterialPageRoute<void>(builder: (_) => page())),
        child: const Text(_entryCopy),
      ),
    ),
  );

  Future<void> showPushed(
    WidgetTester tester,
    CollectionCopy copy, {
    ThemeData? theme,
  }) async {
    entries.add(listItem('gc_1', title: 'Wingspan'));
    copies.add([copy]);
    await tester.pumpWidget(app(opener(screen), theme: theme));
    await tester.tap(find.byKey(_openKey));
    await tester.pumpAndSettle();
  }

  Future<void> goes(WidgetTester tester) async {
    copies.add(const [CollectionCopy(id: 'another')]);
    await tester.pumpAndSettle();
  }

  /// What the field under [label] says.
  String? valueOf(WidgetTester tester, String label) => tester
      .widgetList<Text>(
        find.descendant(
          of: find.ancestor(
            of: find.text(label),
            matching: find.byType(MergeSemantics),
          ),
          matching: find.byType(Text),
        ),
      )
      .last
      .data;

  OutlinedButton editOf(WidgetTester tester) =>
      tester.widget<OutlinedButton>(find.byKey(CopyScreen.editKey));

  SemanticsNode nodeOf(WidgetTester tester, Key key) =>
      tester.getSemantics(find.byKey(key));

  FocusNode focusOf(WidgetTester tester, String label) =>
      Focus.of(tester.element(find.text(label)));

  Finder liveRegions() => find.byWidgetPredicate(
    (w) => w is Semantics && (w.properties.liveRegion ?? false),
  );

  group('the copy', () {
    testWidgets('shows the game it is of, and every field it has', (
      tester,
    ) async {
      await show(tester, _full);

      expect(find.text('Wingspan'), findsOneWidget);
      expect(valueOf(tester, 'Edition'), 'Deluxe Edition (2019)');
      expect(valueOf(tester, 'Condition'), 'Very good');
      expect(valueOf(tester, 'Acquired'), 'Mar 2, 2020');
      expect(valueOf(tester, 'From'), 'A flea market');
      expect(valueOf(tester, 'Price paid'), r'$49.99');
      expect(valueOf(tester, 'Current value'), '€120.00');
      expect(find.text(_writtenNote), findsOneWidget);
    });

    testWidgets('gives each field it does not have a value', (tester) async {
      await show(tester, _bare);

      expect(valueOf(tester, 'Edition'), 'Unknown edition');
      expect(valueOf(tester, 'Condition'), 'No condition');
      expect(valueOf(tester, 'Acquired'), 'Unknown date');
      expect(valueOf(tester, 'From'), 'Unknown');
      expect(valueOf(tester, 'Price paid'), 'No price');
      expect(valueOf(tester, 'Current value'), 'No value');
      expect(find.text('No note'), findsOneWidget);
    });

    for (final (name, copy) in const [
      (
        'blank text',
        CollectionCopy(
          id: 'c1',
          release: CopyRelease(id: 'r', editionName: ' '),
          acquiredFrom: '  ',
          note: ' \n ',
        ),
      ),
      (
        'empty text',
        CollectionCopy(id: 'c1', acquiredFrom: '', note: ''),
      ),
    ]) {
      testWidgets('reads $name as none', (tester) async {
        await show(tester, copy);

        expect(valueOf(tester, 'Edition'), 'Unknown edition');
        expect(valueOf(tester, 'From'), 'Unknown');
        expect(find.text('No note'), findsOneWidget);
      });
    }

    for (final (date, words) in [
      (PartialDate.year(2019), '2019'),
      (PartialDate.month(2019, 3), 'March 2019'),
    ]) {
      testWidgets('shows a date as exactly as it is known: $words', (
        tester,
      ) async {
        await show(tester, _bare.copyWith(acquiredOn: date));

        expect(valueOf(tester, 'Acquired'), words);
      });
    }

    for (final (copy, words) in const [
      (
        CollectionCopy(
          id: 'c1',
          release: CopyRelease(id: 'r', editionName: 'Retail'),
        ),
        'Retail',
      ),
      (
        CollectionCopy(
          id: 'c1',
          release: CopyRelease(id: 'r', releaseYear: 2019),
        ),
        '2019 edition',
      ),
    ]) {
      testWidgets('names an edition as its row does: $words', (tester) async {
        await show(tester, copy);

        expect(valueOf(tester, 'Edition'), words);
      });
    }

    testWidgets('has no condition field where the entry is digital', (
      tester,
    ) async {
      await show(tester, _full, medium: GameMedium.digital);

      expect(find.text('Condition'), findsNothing);
      expect(find.text('Very good'), findsNothing);
      expect(find.text('Acquired'), findsOneWidget);
    });

    testWidgets('starts at the side of the page, short as its values are', (
      tester,
    ) async {
      useViewSize(tester, const Size(390, 844));
      await show(tester, _bare);

      final start = BgeTokens.standard.spaceLg;
      for (final text in ['Wingspan', 'Price paid', 'No price', 'No note']) {
        expect(tester.getTopLeft(find.text(text)).dx, start, reason: text);
      }
      for (final key in [CopyScreen.editKey, CopyScreen.removeKey]) {
        expect(tester.getTopLeft(find.byKey(key)).dx, start);
      }
    });

    testWidgets('shows a zero price as one', (tester) async {
      await show(
        tester,
        _bare.copyWith(pricePaid: const Money(amount: 0, currency: 'USD')),
      );

      expect(valueOf(tester, 'Price paid'), r'$0.00');
    });

    testWidgets('its note can be selected and copied, as it was written', (
      tester,
    ) async {
      final copied = captureClipboardCopies();
      await show(tester, _full);
      await tester.ensureVisible(find.text(_writtenNote));
      await tester.pumpAndSettle();

      final start = tester.getTopLeft(find.byType(SelectableText));
      await tester.longPressAt(start + const Offset(40, 10));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Select all'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();

      expect(copied, [_writtenNote]);
    });

    testWidgets('its note is one node, read with its name', (tester) async {
      final semantics = tester.ensureSemantics();
      await show(tester, _full);

      final note = find.semantics.byLabel('Note');
      expect(note, findsOne);
      expect(note, isSemantics(label: 'Note', value: _writtenNote));
      // Its name, drawn over it, is not read again.
      expect(find.text('Note'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('changes on screen as it changes', (tester) async {
      await show(tester, _bare);
      copies.add([_full]);
      await tester.pumpAndSettle();

      expect(valueOf(tester, 'Price paid'), r'$49.99');
      expect(find.text(_writtenNote), findsOneWidget);
    });

    testWidgets('the title is a heading, and each field is read with its name '
        'and its day written out', (tester) async {
      final semantics = tester.ensureSemantics();
      await show(tester, _full);

      expect(
        tester.getSemantics(find.text('Wingspan')),
        isSemantics(label: 'Wingspan', isHeader: true),
      );
      expect(
        tester.getSemantics(find.text('Mar 2, 2020')).label,
        'Acquired\nMarch 2, 2020',
      );
      expect(
        tester.getSemantics(find.text(r'$49.99')).label,
        'Price paid\n\$49.99',
      );
      semantics.dispose();
    });

    testWidgets('is loading, named for a screen reader, until it is read', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(app(screen()));

      expect(find.byKey(CopyScreen.loadingKey), findsOneWidget);
      expect(find.semantics.byLabel('Loading this copy…'), findsOne);
      expect(find.byKey(CopyScreen.editKey), findsNothing);
      semantics.dispose();
    });

    testWidgets('that could not be read offers a retry', (tester) async {
      await show(tester, _bare);
      copies.addError(StateError('boom'));
      await tester.pumpAndSettle();
      expect(find.byKey(CopyScreen.errorKey), findsOneWidget);
      expect(find.byKey(CopyScreen.editKey), findsNothing);

      when(
        () => repository.watchCollectionListItem('gc_1'),
      ).thenAnswer((_) => StreamController<GameCollectionListItem?>().stream);
      await tester.tap(find.byKey(CopyScreen.retryKey));
      await tester.pump();

      expect(copies.watches, 2);
      expect(find.byKey(CopyScreen.loadingKey), findsOneWidget);
    });
  });

  group('its sync', () {
    testWidgets('says nothing once the server has it', (tester) async {
      await show(tester, _bare);

      expect(find.byType(BgeSyncBadge), findsNothing);
    });

    testWidgets('says it has not synced', (tester) async {
      await show(tester, _unsynced);

      expect(find.text('Not yet synced'), findsOneWidget);
    });

    testWidgets('says its own add could not sync, and no other change to its '
        'entry', (tester) async {
      await show(tester, _unsynced);
      stuck.value = {'gc_1'};
      await tester.pumpAndSettle();
      expect(find.text('Not yet synced'), findsOneWidget);

      stuck.value = {'c1'};
      await tester.pumpAndSettle();
      expect(find.text("Couldn't sync"), findsOneWidget);
    });
  });

  group('Edit', () {
    testWidgets('and Remove are offered, each named by its label', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await show(tester, _bare);

      for (final (key, label) in [
        (CopyScreen.editKey, 'Edit'),
        (CopyScreen.removeKey, 'Remove'),
      ]) {
        expect(
          nodeOf(tester, key),
          isSemantics(
            label: label,
            hint: '',
            isButton: true,
            hasEnabledState: true,
            isEnabled: true,
            hasTapAction: true,
          ),
        );
      }
      expect(find.text(_unsyncedReason), findsNothing);
      expect(find.text(_offlineReason), findsNothing);
      semantics.dispose();
    });

    testWidgets('carries the reason offline, and Remove does not', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      offline.value = true;
      await show(tester, _bare);

      expect(editOf(tester).onPressed, isNull);
      expect(find.text(_offlineReason), findsOneWidget);
      expect(
        nodeOf(tester, CopyScreen.editKey),
        isSemantics(
          label: 'Edit',
          hint: _offlineReason,
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          hasTapAction: false,
        ),
      );
      expect(
        nodeOf(tester, CopyScreen.removeKey),
        isSemantics(
          label: 'Remove',
          hint: '',
          hasEnabledState: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
      semantics.dispose();
    });

    testWidgets('of a copy that has not synced is disabled, and says why '
        'once', (tester) async {
      final semantics = tester.ensureSemantics();
      await show(tester, _unsynced);

      expect(editOf(tester).onPressed, isNull);
      expect(find.text(_unsyncedReason), findsOneWidget);
      expect(
        nodeOf(tester, CopyScreen.editKey),
        isSemantics(
          label: 'Edit',
          hint: _unsyncedReason,
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          hasTapAction: false,
        ),
      );
      // The words drawn are silent: the button says them.
      expect(find.semantics.byLabel(_unsyncedReason), findsNothing);
      expect(
        nodeOf(tester, CopyScreen.removeKey),
        isSemantics(isEnabled: true, hasEnabledState: true, hint: ''),
      );
      semantics.dispose();
    });

    testWidgets('of a copy that has not synced, offline, says both', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      offline.value = true;
      await show(tester, _unsynced);

      expect(find.text(_unsyncedReason), findsOneWidget);
      expect(find.text(_offlineReason), findsOneWidget);
      final hint = nodeOf(tester, CopyScreen.editKey).hint;
      expect(hint, contains(_unsyncedReason));
      expect(hint, contains(_offlineReason));
      semantics.dispose();
    });

    testWidgets('of a copy whose add could not sync points to the changes that '
        'could not, once', (tester) async {
      final semantics = tester.ensureSemantics();
      stuck.value = {'c1'};
      await show(tester, _unsynced);

      expect(editOf(tester).onPressed, isNull);
      expect(find.text(_stuckReason), findsOneWidget);
      expect(find.text(_unsyncedReason), findsNothing);
      expect(
        nodeOf(tester, CopyScreen.editKey),
        isSemantics(
          label: 'Edit',
          hint: _stuckReason,
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          hasTapAction: false,
        ),
      );
      expect(find.semantics.byLabel(_stuckReason), findsNothing);
      semantics.dispose();
    });

    testWidgets('of a copy that has not synced says which, as its add gets '
        'stuck and is tried again, the same button and node', (tester) async {
      final semantics = tester.ensureSemantics();
      await show(tester, _unsynced);
      final element = tester.element(find.byKey(CopyScreen.editKey));
      final node = nodeOf(tester, CopyScreen.editKey);

      // Another change to its entry is stuck, and its own add only waits.
      for (final (recordIds, reason, other) in [
        ({'gc_1'}, _unsyncedReason, _stuckReason),
        ({'c1'}, _stuckReason, _unsyncedReason),
        (const <String>{}, _unsyncedReason, _stuckReason),
      ]) {
        stuck.value = recordIds;
        await tester.pumpAndSettle();

        expect(find.text(reason), findsOneWidget);
        expect(find.text(other), findsNothing);
        expect(nodeOf(tester, CopyScreen.editKey).hint, reason);
        expect(editOf(tester).onPressed, isNull);
        expect(tester.element(find.byKey(CopyScreen.editKey)), same(element));
        expect(nodeOf(tester, CopyScreen.editKey).id, node.id);
      }
      semantics.dispose();
    });

    testWidgets('of a copy the server has says nothing of a stuck change that '
        'names it', (tester) async {
      stuck.value = {'c1'};
      await show(tester, _bare);

      expect(editOf(tester).onPressed, isNotNull);
      expect(find.text(_stuckReason), findsNothing);
    });

    testWidgets('becomes available as the copy syncs, the same button and '
        'node', (tester) async {
      final semantics = tester.ensureSemantics();
      when(() => repository.reconciledCopyId('c1')).thenReturn(null);
      await show(tester, _unsynced);
      final element = tester.element(find.byKey(CopyScreen.editKey));
      final node = nodeOf(tester, CopyScreen.editKey);

      when(() => repository.reconciledCopyId('c1')).thenReturn('server');
      copies.add(const [CollectionCopy(id: 'server')]);
      await tester.pumpAndSettle();

      expect(editOf(tester).onPressed, isNotNull);
      expect(tester.element(find.byKey(CopyScreen.editKey)), same(element));
      expect(nodeOf(tester, CopyScreen.editKey).id, node.id);
      expect(nodeOf(tester, CopyScreen.editKey).hint, isEmpty);
      expect(find.text(_unsyncedReason), findsNothing);
      semantics.dispose();
    });

    testWidgets('keeps keyboard focus as the connection drops and returns', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await show(tester, _bare);
      final edit = focusOf(tester, 'Edit')..requestFocus();
      await tester.pumpAndSettle();

      offline.value = true;
      await tester.pumpAndSettle();
      expect(
        nodeOf(tester, CopyScreen.editKey),
        isSemantics(isFocused: true, hasEnabledState: true, isEnabled: false),
      );
      expect(edit.hasPrimaryFocus, isFalse);

      offline.value = false;
      await tester.pumpAndSettle();
      expect(edit.hasPrimaryFocus, isTrue);
      semantics.dispose();
    });

    testWidgets('keeps keyboard focus as its copy syncs', (tester) async {
      final semantics = tester.ensureSemantics();
      // Focus can be on it already: it was on it as the copy was one the
      // server had yet to get again.
      await show(tester, _bare);
      final edit = focusOf(tester, 'Edit')..requestFocus();
      await tester.pumpAndSettle();
      copies.add(const [_unsynced]);
      await tester.pumpAndSettle();
      expect(
        nodeOf(tester, CopyScreen.editKey),
        isSemantics(isFocused: true, hasEnabledState: true, isEnabled: false),
      );

      when(() => repository.reconciledCopyId('c1')).thenReturn('server');
      copies.add(const [CollectionCopy(id: 'server')]);
      await tester.pumpAndSettle();

      expect(edit.hasPrimaryFocus, isTrue);
      semantics.dispose();
    });
  });

  group('gone', () {
    testWidgets('a removal elsewhere shows it, and announces it once', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await showPushed(tester, _full);
      await goes(tester);

      expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
      expect(find.text('Wingspan'), findsOneWidget);
      expect(find.byKey(CopyScreen.editKey), findsNothing);
      expect(find.byKey(CopyScreen.removeKey), findsNothing);
      // Nothing of what the copy was is left on screen.
      expect(find.text(r'$49.99'), findsNothing);
      expect(liveRegions(), findsOneWidget);
      final node = tester.getSemantics(find.text(_goneTitle));
      expect(
        node,
        isSemantics(label: '$_goneTitle\n$_goneBody', isLiveRegion: true),
      );

      // What changes after it is no news: the node and its words stay, so
      // nothing is said again.
      copies.add(const []);
      entries.add(listItem('gc_1', title: 'Wingspan', quantity: 3));
      await tester.pumpAndSettle();
      entries.add(null);
      await tester.pumpAndSettle();
      final after = tester.getSemantics(find.text(_goneTitle));
      expect(after.id, node.id);
      expect(after.label, '$_goneTitle\n$_goneBody');
      expect(liveRegions(), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('a copy not found as it is opened shows it, and announces it '
        'once', (tester) async {
      final semantics = tester.ensureSemantics();
      entries.add(listItem('gc_1', title: 'Wingspan'));
      copies.add(const [CollectionCopy(id: 'another')]);
      await tester.pumpWidget(app(screen()));
      await tester.pumpAndSettle();

      expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
      expect(liveRegions(), findsOneWidget);
      expect(
        tester.getSemantics(find.text(_goneTitle)),
        isSemantics(label: '$_goneTitle\n$_goneBody', isLiveRegion: true),
      );
      semantics.dispose();
    });

    testWidgets('a copy of an entry that is not there shows it with no title', (
      tester,
    ) async {
      entries.add(null);
      copies.add(const []);
      await tester.pumpWidget(app(screen()));
      await tester.pumpAndSettle();

      expect(find.text(_goneTitle), findsOneWidget);
      expect(find.text(_back), findsOneWidget);
    });

    testWidgets('goes back to the entry', (tester) async {
      await showPushed(tester, _full);
      await goes(tester);

      await tester.tap(find.byKey(CopyScreen.backKey));
      await tester.pumpAndSettle();

      expect(find.byType(CopyScreen), findsNothing);
      expect(find.text(_entryCopy), findsOneWidget);
    });

    testWidgets('takes keyboard focus from the control that went', (
      tester,
    ) async {
      await showPushed(tester, _full);
      focusOf(tester, 'Remove').requestFocus();
      await tester.pumpAndSettle();

      await goes(tester);

      expect(focusOf(tester, _back).hasPrimaryFocus, isTrue);
    });

    testWidgets('takes keyboard focus that Edit had, with no connection', (
      tester,
    ) async {
      await showPushed(tester, _full);
      focusOf(tester, 'Edit').requestFocus();
      await tester.pumpAndSettle();
      offline.value = true;
      await tester.pumpAndSettle();

      await goes(tester);

      expect(focusOf(tester, _back).hasPrimaryFocus, isTrue);
    });

    testWidgets('leaves focus that is elsewhere on the page', (tester) async {
      await showPushed(tester, _full);
      final back = Focus.of(
        tester.element(
          find.descendant(
            of: find.byType(BackButton),
            matching: find.byType(Icon),
          ),
        ),
      )..requestFocus();
      await tester.pumpAndSettle();

      await goes(tester);

      expect(back.hasPrimaryFocus, isTrue);
    });

    testWidgets('takes no focus where there was none', (tester) async {
      await showPushed(tester, _full);

      await goes(tester);

      expect(focusOf(tester, _back).hasPrimaryFocus, isFalse);
    });
  });

  // The whole page, from the rows drift stores.
  group('over the real repository', () {
    late ServerDatabase db;

    GameCollectionRepositoryImpl openRepository() =>
        GameCollectionRepositoryImpl(
          db: db,
          syncQueue: SyncQueueRepositoryImpl(
            db,
            const LocalClockService(),
            userId: _userId,
          ),
          currentUserId: _userId,
          clock: const LocalClockService(),
        );

    GameCollection entry(String id, {int quantity = 1}) => GameCollection(
      id: id,
      userId: _userId,
      platformGameId: 'pg-1',
      medium: GameMedium.physical,
      quantity: quantity,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026, 1, quantity),
    );

    CollectionCopy dated(String id, int year) =>
        CollectionCopy(id: id, createdAt: DateTime.utc(year));

    Future<GameCollectionRepositoryImpl> arrange(WidgetTester tester) async {
      db = inMemoryServerDatabase();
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
      return openRepository();
    }

    Future<void> hydrate(
      WidgetTester tester,
      GameCollectionRepository collection,
      List<CollectionCopy> copies,
    ) => tester.runAsync(() async {
      await collection.mergeFromServer([
        CollectionEntrySnapshot(
          entry: entry('gc-1', quantity: copies.length),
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

    Future<void> open(WidgetTester tester, Widget page) async {
      await tester.pumpWidget(app(opener(() => page)));
      await tester.tap(find.byKey(_openKey));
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

    testWidgets('a copy opened before its add syncs follows it', (
      tester,
    ) async {
      final collection = await arrange(tester);
      await hydrate(tester, collection, [dated('a', 2021)]);
      final queued = (await tester.runAsync(
        () => collection.addCopy(
          collectionId: 'gc-1',
          draft: const CopyDraft(acquiredFrom: 'A flea market'),
        ),
      ))!;
      final localId = (queued.operation as AddCopyOperation).copyId;
      await open(
        tester,
        screen(over: collection, entryId: 'gc-1', copyId: localId),
      );
      expect(find.text('Not yet synced'), findsOneWidget);
      expect(find.text('A flea market'), findsOneWidget);
      expect(editOf(tester).onPressed, isNull);

      await tester.runAsync(
        () => collection.reconcileFromServer(
          CollectionEntrySnapshot(
            entry: entry('gc-1', quantity: 2),
            copies: [
              dated('a', 2021),
              dated('server', 2022).copyWith(acquiredFrom: 'A flea market'),
            ],
          ),
          completedSyncQueueId: queued.syncQueueId,
          copyMove: (localId: localId, serverId: 'server'),
        ),
      );
      await settle(tester);

      expect(find.byKey(CopyScreen.goneKey), findsNothing);
      expect(find.text('A flea market'), findsOneWidget);
      expect(find.text('Not yet synced'), findsNothing);
      expect(editOf(tester).onPressed, isNotNull);
      await end(tester);
    });

    // The entry moves onto the server's id with its first copy (#693).
    testWidgets("a new game's copy is followed as both ids move", (
      tester,
    ) async {
      final collection = await arrange(tester);
      final added = (await tester.runAsync(
        () => collection.addToCollection(
          platformGameId: 'pg-1',
          medium: GameMedium.physical,
        ),
      ))!;
      final queued = added.queued.single;
      final localId = (queued.operation as AddToCollectionOperation).copyId!;
      await open(
        tester,
        screen(over: collection, entryId: added.entry.id, copyId: localId),
      );
      expect(find.text('Not yet synced'), findsOneWidget);

      await tester.runAsync(
        () => collection.reconcileFromServer(
          CollectionEntrySnapshot(
            entry: entry('gc-server'),
            copies: [dated('server', 2026)],
          ),
          completedSyncQueueId: queued.syncQueueId,
          copyMove: (localId: localId, serverId: 'server'),
        ),
      );
      await settle(tester);

      expect(find.byKey(CopyScreen.goneKey), findsNothing);
      expect(find.text('Wingspan'), findsOneWidget);
      expect(editOf(tester).onPressed, isNotNull);
      await end(tester);
    });

    // A reload builds a repository of its own, which knows no copy's move.
    testWidgets('a reload on a stale local id shows gone, with a way back to '
        'the entry', (tester) async {
      final before = await arrange(tester);
      final added = (await tester.runAsync(
        () => before.addToCollection(
          platformGameId: 'pg-1',
          medium: GameMedium.physical,
        ),
      ))!;
      final queued = added.queued.single;
      final localId = (queued.operation as AddToCollectionOperation).copyId!;
      await tester.runAsync(
        () => before.reconcileFromServer(
          CollectionEntrySnapshot(
            entry: entry('gc-server'),
            copies: [dated('server', 2026)],
          ),
          completedSyncQueueId: queued.syncQueueId,
          copyMove: (localId: localId, serverId: 'server'),
        ),
      );

      await open(
        tester,
        screen(
          over: openRepository(),
          entryId: added.entry.id,
          copyId: localId,
        ),
      );

      expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
      // The entry's move is stored, so it is named.
      expect(find.text('Wingspan'), findsOneWidget);
      await tester.tap(find.byKey(CopyScreen.backKey));
      await settle(tester);
      expect(find.text(_entryCopy), findsOneWidget);
      expect(find.byType(CopyScreen), findsNothing);
      await end(tester);
    });

    testWidgets('a copy that a hydrate leaves out is gone', (tester) async {
      final collection = await arrange(tester);
      await hydrate(tester, collection, [dated('a', 2021)]);
      await open(
        tester,
        screen(over: collection, entryId: 'gc-1', copyId: 'a'),
      );
      expect(find.byKey(CopyScreen.editKey), findsOneWidget);

      await hydrate(tester, collection, [dated('b', 2022), dated('c', 2023)]);
      await settle(tester);

      expect(find.byKey(CopyScreen.goneKey), findsOneWidget);
      await end(tester);
    });
  });

  testWidgets('nothing is cut or runs off the side at 320dp and 2x text', (
    tester,
  ) async {
    useViewSize(tester, const Size(320, 6000));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    offline.value = true;
    await show(
      tester,
      _full.copyWith(
        isLocalOnly: true,
        release: const CopyRelease(
          id: 'r',
          editionName: 'The Thirtieth Anniversary Collector’s Deluxe Edition',
          releaseYear: 2019,
        ),
        acquiredFrom: 'f' * 200,
        pricePaid: const Money(amount: 2147483647, currency: 'CHF'),
      ),
    );

    expect(tester.takeException(), isNull);
    final page = tester.getRect(find.byType(CopyScreen));
    for (final text in tester.widgetList<Text>(
      find.descendant(
        of: find.byType(SingleChildScrollView),
        matching: find.byType(Text),
      ),
    )) {
      final rect = tester.getRect(find.byWidget(text));
      expect(text.maxLines, isNull, reason: text.data);
      expect(rect.left, greaterThanOrEqualTo(page.left), reason: text.data);
      expect(rect.right, lessThanOrEqualTo(page.right), reason: text.data);
    }
  });

  testWidgets('a note as long as the server takes lays out', (tester) async {
    await show(tester, _bare.copyWith(note: 'note ' * 2000));

    expect(tester.takeException(), isNull);
  });

  group('accessibility audit', () {
    void auditCopy(
      String description, {
      required CollectionCopy copy,
      bool isOffline = false,
      bool isStuck = false,
      Future<void> Function(WidgetTester)? then,
    }) {
      Future<void> pump(WidgetTester tester, ThemeData theme) async {
        offline.value = isOffline;
        stuck.value = {if (isStuck) copy.id};
        await showPushed(tester, copy, theme: theme);
      }

      auditScreen('CopyScreen, $description', pump: pump, arrange: then);
      auditScreen(
        'CopyScreen, $description, whole page',
        pump: pump,
        arrange: (tester) async {
          await then?.call(tester);
          await useWholePage(tester);
          expectWholePage(tester);
        },
      );
    }

    auditCopy('every field', copy: _full);
    // Its note, which a long press selects, is one line.
    auditCopy('a short note', copy: _bare.copyWith(note: 'Ok'));
    auditCopy('no field', copy: _bare);
    auditCopy('not synced', copy: _unsynced);
    auditCopy('could not sync', copy: _unsynced, isStuck: true);
    auditCopy(
      'not synced, offline',
      copy: _full.copyWith(isLocalOnly: true),
      isOffline: true,
    );
    auditCopy('offline', copy: _full, isOffline: true);
    auditCopy('gone', copy: _full, then: goes);

    auditScreen(
      'CopyScreen, loading',
      build: (theme) => app(screen(), theme: theme),
      settle: false,
    );

    auditScreen(
      'CopyScreen, error',
      pump: (tester, theme) async {
        await showPushed(tester, _bare, theme: theme);
        copies.addError(StateError('boom'));
      },
    );
  });
}
