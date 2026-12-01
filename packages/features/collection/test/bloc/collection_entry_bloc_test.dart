import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:game_collection/src/entry/collection_entry_event.dart'
    show CollectionEntryCopiesChanged;
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart';

import '../support/fake_copies.dart';
import '../support/list_items.dart';

class _MockGameCollectionRepository extends Mock
    implements GameCollectionRepository {}

class _MockSyncOperationSender extends Mock implements SyncOperationSender {}

class _MockLogger extends Mock implements BgeLogger {}

const _updateOp = UpdateCollectionOperation(collectionId: 'gc_1', rating: 9);
const _removeOp = RemoveFromCollectionOperation(collectionId: 'gc_1');

/// What the repository queues for an edit or a removal sent on 'gc_1' after
/// its add's reconcile moved it to 'gc_server' (#693).
const _updateServerOp = UpdateCollectionOperation(
  collectionId: 'gc_server',
  rating: 9,
);
const _removeServerOp = RemoveFromCollectionOperation(
  collectionId: 'gc_server',
);

void main() {
  late _MockGameCollectionRepository repository;
  late _MockSyncOperationSender sender;
  late _MockLogger logger;
  late StreamController<GameCollectionListItem?> watch;
  late FakeCopies copies;

  setUpAll(() {
    registerFallbackValue(_updateOp);
    registerFallbackValue(<ClearableEntryField>{});
    registerFallbackValue(StackTrace.empty);
  });

  setUp(() {
    repository = _MockGameCollectionRepository();
    sender = _MockSyncOperationSender();
    logger = _MockLogger();
    watch = StreamController<GameCollectionListItem?>();
    addTearDown(watch.close);
    when(() => repository.watchCollectionListItem('gc_1'))
        .thenAnswer((_) => watch.stream);
    copies = FakeCopies();
    addTearDown(copies.close);
    when(() => repository.watchCopies(any())).thenAnswer((_) => copies.watch());
    when(() => sender.deliver(any(), any()))
        .thenAnswer((_) async => const SyncDelivered());
    // Every removal asks first; null is the repository's "a confirmed entry".
    when(
      () => repository.removeUnconfirmedEntry(
        any(),
        reason: any(named: 'reason'),
        removedOn: any(named: 'removedOn'),
      ),
    ).thenAnswer((_) async => null);
  });

  CollectionEntryBloc build() => CollectionEntryBloc(
    repository: repository,
    sender: sender,
    entryId: 'gc_1',
    logger: logger,
  );

  /// The entry the edit tests start from: quantity 2, rating 7, comment 'ok',
  /// favorite null, play again true.
  GameCollectionListItem row({int quantity = 2}) {
    final base = listItem('gc_1', quantity: quantity);
    return GameCollectionListItem(
      entry: base.entry.copyWith(rating: 7, comment: 'ok', playAgain: true),
      gameId: base.gameId,
      title: base.title,
      subtitle: base.subtitle,
      platformName: base.platformName,
      thumbnail: base.thumbnail,
    );
  }

  CollectionEntryState ready(
    GameCollectionListItem item, {
    CollectionEntryAction action = CollectionEntryAction.idle,
    CollectionSync? sync,
    bool changed = true,
  }) => CollectionEntryState(
    view: CollectionEntryView.ready,
    item: item,
    action: action,
    sync: sync,
    changed: changed,
  );

  void answerUpdate() =>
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
        (_) async =>
            (entry: row().entry, syncQueueId: 'sq_1', operation: _updateOp),
      );

  Future<
    ({
      GameCollection entry,
      String syncQueueId,
      UpdateCollectionOperation operation,
    })
  >
  callUpdate() => repository.updateCollectionEntry(
    id: any(named: 'id'),
    rating: any(named: 'rating'),
    playAgain: any(named: 'playAgain'),
    favorite: any(named: 'favorite'),
    comment: any(named: 'comment'),
    clear: any(named: 'clear'),
  );

  void verifyNoUpdate() => verifyNever(callUpdate);

  void verifyNoSend() => verifyNever(() => sender.deliver(any(), any()));

  /// The edit sheet's submit, from a sheet opened on [base] (the entry
  /// [row] gives, by default).
  CollectionEntryEditSubmitted edit({
    int? rating = 7,
    String? comment = 'ok',
    bool favorite = false,
    bool playAgain = true,
    GameCollection? base,
  }) => CollectionEntryEditSubmitted(
    base: base ?? row().entry,
    rating: rating,
    comment: comment,
    favorite: favorite,
    playAgain: playAgain,
  );

  /// Waits for the watch's row to reach the bloc.
  Future<void> show(
    CollectionEntryBloc bloc,
    GameCollectionListItem? item,
  ) async {
    watch.add(item);
    await pumpEventQueue();
  }

  test('starts loading', () {
    final bloc = build();
    addTearDown(bloc.close);

    expect(bloc.state, const CollectionEntryState());
  });

  blocTest<CollectionEntryBloc, CollectionEntryState>(
    'the first row makes it ready',
    build: build,
    act: (bloc) => watch.add(row()),
    expect: () => [ready(row())],
  );

  blocTest<CollectionEntryBloc, CollectionEntryState>(
    'a null from the watch is gone, and keeps the last item',
    build: build,
    act: (bloc) async {
      await show(bloc, row());
      await show(bloc, null);
    },
    expect: () => [
      ready(row()),
      CollectionEntryState(view: CollectionEntryView.gone, item: row()),
    ],
  );

  blocTest<CollectionEntryBloc, CollectionEntryState>(
    'a null before any row is gone with no item',
    build: build,
    act: (bloc) => watch.add(null),
    expect: () => [const CollectionEntryState(view: CollectionEntryView.gone)],
  );

  blocTest<CollectionEntryBloc, CollectionEntryState>(
    'a row after gone is ready again',
    build: build,
    act: (bloc) async {
      await show(bloc, row());
      await show(bloc, null);
      await show(bloc, row(quantity: 5));
    },
    skip: 2,
    expect: () => [ready(row(quantity: 5))],
  );

  blocTest<CollectionEntryBloc, CollectionEntryState>(
    'a watch error is error, logged, and keeps the item',
    build: build,
    act: (bloc) async {
      await show(bloc, row());
      watch.addError(StateError('boom'));
      await pumpEventQueue();
    },
    skip: 1,
    expect: () => [
      CollectionEntryState(view: CollectionEntryView.error, item: row()),
    ],
    verify: (_) => verify(
      () => logger.warn(
        any(),
        error: any(named: 'error'),
        stackTrace: any(named: 'stackTrace'),
      ),
    ).called(1),
  );

  blocTest<CollectionEntryBloc, CollectionEntryState>(
    'a row after an error is ready again',
    build: build,
    act: (bloc) async {
      await show(bloc, row());
      watch.addError(StateError('boom'));
      await pumpEventQueue();
      await show(bloc, row(quantity: 4));
    },
    skip: 2,
    expect: () => [ready(row(quantity: 4))],
  );

  group('an edit', () {
    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'sends only the fields that changed',
      setUp: answerUpdate,
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(edit(rating: 9));
      },
      skip: 1,
      expect: () => [
        ready(row(), action: CollectionEntryAction.saving),
        ready(
          row(),
          action: CollectionEntryAction.saved,
          sync: CollectionSync.synced,
        ),
      ],
      verify: (_) {
        verify(
          () => repository.updateCollectionEntry(
            id: 'gc_1',
            rating: 9,
          ),
        ).called(1);
        verify(() => sender.deliver('sq_1', _updateOp)).called(1);
      },
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'sends a changed rating, comment, favorite and play again',
      setUp: answerUpdate,
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(
          edit(rating: 9, comment: ' fine ', favorite: true, playAgain: false),
        );
      },
      verify: (_) => verify(
        () => repository.updateCollectionEntry(
          id: 'gc_1',
          rating: 9,
          playAgain: false,
          favorite: true,
          comment: 'fine',
        ),
      ).called(1),
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'that changes nothing makes no call',
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(edit(comment: 'ok  '));
      },
      skip: 1,
      expect: () => [
        ready(row(), action: CollectionEntryAction.saved, changed: false),
      ],
      verify: (_) {
        verifyNoUpdate();
        verifyNoSend();
      },
    );

    for (final (what, submitted, clear)
        in <(String, CollectionEntryEditSubmitted, Set<ClearableEntryField>)>[
          (
            'no rating on a rated entry clears the rating',
            edit(rating: null),
            {ClearableEntryField.rating},
          ),
          (
            'an emptied comment clears the comment',
            edit(comment: ''),
            {ClearableEntryField.comment},
          ),
          (
            'a null comment clears the comment',
            edit(comment: null),
            {ClearableEntryField.comment},
          ),
          (
            'a comment of only whitespace clears the comment',
            edit(comment: ' \n '),
            {ClearableEntryField.comment},
          ),
          (
            'both emptied clears both',
            edit(rating: null, comment: ''),
            {ClearableEntryField.rating, ClearableEntryField.comment},
          ),
        ]) {
      blocTest<CollectionEntryBloc, CollectionEntryState>(
        '$what, in one change (#679)',
        setUp: answerUpdate,
        build: build,
        act: (bloc) async {
          await show(bloc, row());
          bloc.add(submitted);
        },
        skip: 2,
        expect: () => [
          ready(
            row(),
            action: CollectionEntryAction.saved,
            sync: CollectionSync.synced,
          ),
        ],
        verify: (_) {
          verify(
            () => repository.updateCollectionEntry(id: 'gc_1', clear: clear),
          ).called(1);
          verify(() => sender.deliver(any(), any())).called(1);
        },
      );
    }

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'that sets a rating and empties the comment queues one change with '
      'both',
      setUp: answerUpdate,
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(edit(rating: 9, comment: ''));
      },
      verify: (_) {
        verify(
          () => repository.updateCollectionEntry(
            id: 'gc_1',
            rating: 9,
            clear: {ClearableEntryField.comment},
          ),
        ).called(1);
        // And no other.
        verifyNever(callUpdate);
      },
    );

    // The base is what the user saw: a rating another device set since isn't
    // one this save clears.
    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'with no rating on an entry opened without one clears nothing, even when '
      'one was set since',
      build: build,
      act: (bloc) async {
        final opened = listItem('gc_1');
        await show(bloc, opened);
        await show(bloc, row());
        bloc.add(
          CollectionEntryEditSubmitted(
            base: opened.entry,
            favorite: false,
            playAgain: false,
          ),
        );
      },
      skip: 2,
      expect: () => [
        ready(row(), action: CollectionEntryAction.saved, changed: false),
      ],
      verify: (_) {
        verifyNoUpdate();
        verifyNoSend();
      },
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'that empties a comment of only whitespace changes nothing',
      build: build,
      act: (bloc) async {
        final base = listItem('gc_1').entry.copyWith(comment: '  ');
        bloc.add(
          CollectionEntryEditSubmitted(
            base: base,
            comment: '',
            favorite: false,
            playAgain: false,
          ),
        );
      },
      expect: () => [
        const CollectionEntryState(
          action: CollectionEntryAction.saved,
          changed: false,
        ),
      ],
      verify: (_) => verifyNoUpdate(),
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'with a blank comment on an entry with none is unchanged',
      build: build,
      act: (bloc) async {
        final base = listItem('gc_1');
        await show(bloc, base);
        bloc.add(
          CollectionEntryEditSubmitted(
            base: base.entry,
            comment: '   ',
            favorite: false,
            playAgain: false,
          ),
        );
      },
      skip: 1,
      expect: () => [
        ready(
          listItem('gc_1'),
          action: CollectionEntryAction.saved,
          changed: false,
        ),
      ],
      verify: (_) {
        verifyNoUpdate();
        verifyNoSend();
      },
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'whose send is parked is refused',
      setUp: () {
        answerUpdate();
        when(() => sender.deliver(any(), any()))
            .thenAnswer((_) async => const SyncParked('400'));
      },
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(edit(rating: 9));
      },
      skip: 2,
      expect: () => [
        ready(
          row(),
          action: CollectionEntryAction.saved,
          sync: CollectionSync.refused,
        ),
      ],
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'whose send is not claimed is queued',
      setUp: () {
        answerUpdate();
        when(() => sender.deliver(any(), any()))
            .thenAnswer((_) async => const SyncNotClaimed());
      },
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(edit(rating: 9));
      },
      skip: 2,
      expect: () => [
        ready(
          row(),
          action: CollectionEntryAction.saved,
          sync: CollectionSync.queued,
        ),
      ],
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'whose claim throws is queued, and the claim failure is logged',
      setUp: () {
        answerUpdate();
        when(() => sender.deliver(any(), any())).thenThrow(StateError('x'));
      },
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(edit(rating: 9));
      },
      skip: 2,
      expect: () => [
        ready(
          row(),
          action: CollectionEntryAction.saved,
          sync: CollectionSync.queued,
        ),
      ],
      verify: (_) => verify(
        () => logger.error(
          any(),
          error: any(named: 'error'),
          stackTrace: any(named: 'stackTrace'),
        ),
      ).called(1),
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'whose write throws is saveFailed and sends nothing',
      setUp: () => when(callUpdate).thenThrow(StateError('disposed')),
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(edit(rating: 9));
      },
      skip: 2,
      expect: () => [ready(row(), action: CollectionEntryAction.saveFailed)],
      verify: (_) => verifyNoSend(),
    );

    // The sheet's form is frozen when it opens, so a row that changed under
    // it (a hydrate bringing another device's edit) must not make the fields
    // nobody touched look changed, nor have them written back over it.
    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'is judged against the entry the sheet opened on, not the latest row',
      setUp: answerUpdate,
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        // Another device's change arrives while the sheet is open.
        await show(bloc, row(quantity: 5));
        bloc.add(edit(comment: 'better', base: row().entry));
      },
      verify: (_) => verify(
        () => repository.updateCollectionEntry(
          id: 'gc_1',
          comment: 'better',
        ),
      ).called(1),
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'needs no row: one with a base and no row yet still writes',
      setUp: answerUpdate,
      build: build,
      act: (bloc) => bloc.add(edit(rating: 9)),
      expect: () => [
        const CollectionEntryState(action: CollectionEntryAction.saving),
        const CollectionEntryState(
          action: CollectionEntryAction.saved,
          sync: CollectionSync.synced,
        ),
      ],
      verify: (_) => verify(
        () => repository.updateCollectionEntry(id: 'gc_1', rating: 9),
      ).called(1),
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'submitted twice while saving is sent once',
      setUp: () {
        final gate = Completer<void>();
        when(callUpdate).thenAnswer((_) async {
          await gate.future;
          return (
            entry: row().entry,
            syncQueueId: 'sq_1',
            operation: _updateOp,
          );
        });
        addTearDown(() => gate.isCompleted ? null : gate.complete());
        _gate = gate;
      },
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc
          ..add(edit(rating: 9))
          ..add(edit(rating: 10));
        await pumpEventQueue();
        _gate.complete();
      },
      skip: 1,
      expect: () => [
        ready(row(), action: CollectionEntryAction.saving),
        ready(
          row(),
          action: CollectionEntryAction.saved,
          sync: CollectionSync.synced,
        ),
      ],
      verify: (_) => verify(callUpdate).called(1),
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'while a remove is under way is ignored',
      setUp: () {
        _gate = Completer<void>();
        when(() => repository.removeFromCollection('gc_1'))
            .thenAnswer((_) async {
              await _gate.future;
              return (syncQueueId: 'sq_2', operation: _removeOp);
            });
      },
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(const CollectionEntryRemoveConfirmed());
        await pumpEventQueue();
        bloc.add(edit(rating: 9));
        await pumpEventQueue();
        _gate.complete();
      },
      verify: (_) => verifyNoUpdate(),
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'after the removal is ignored',
      setUp: () => when(() => repository.removeFromCollection('gc_1'))
          .thenAnswer((_) async => (syncQueueId: 'sq_2', operation: _removeOp)),
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(const CollectionEntryRemoveConfirmed());
        await pumpEventQueue();
        bloc.add(edit(rating: 9));
      },
      verify: (_) => verifyNoUpdate(),
    );
  });

  group('a remove', () {
    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'sends at once and ends removed',
      setUp: () => when(() => repository.removeFromCollection('gc_1'))
          .thenAnswer((_) async => (syncQueueId: 'sq_2', operation: _removeOp)),
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(const CollectionEntryRemoveConfirmed());
      },
      skip: 1,
      expect: () => [
        ready(row(), action: CollectionEntryAction.removing),
        ready(
          row(),
          action: CollectionEntryAction.removed,
          sync: CollectionSync.synced,
        ),
      ],
      verify: (_) => verify(() => sender.deliver('sq_2', _removeOp)).called(1),
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'says why and when, as it was told',
      setUp: () => when(
        () => repository.removeFromCollection(
          any(),
          reason: any(named: 'reason'),
          removedOn: any(named: 'removedOn'),
        ),
      ).thenAnswer((_) async => (syncQueueId: 'sq_2', operation: _removeOp)),
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(
          CollectionEntryRemoveConfirmed(
            reason: GameRemovalReason.sold,
            removedOn: PartialDate.month(2019, 3),
          ),
        );
      },
      verify: (_) => verify(
        () => repository.removeFromCollection(
          'gc_1',
          reason: GameRemovalReason.sold,
          removedOn: PartialDate.month(2019, 3),
        ),
      ).called(1),
    );

    // Storage errors print the values a statement was bound to, and the queued
    // removal holds when the copies left.
    for (final (name, arrange, level) in [
      (
        'that could not be written',
        () => when(
          () => repository.removeFromCollection('gc_1'),
        ).thenThrow(Exception('bound to 2019-03-02')),
        'warn',
      ),
      (
        'that could not be claimed',
        () {
          when(() => repository.removeFromCollection('gc_1')).thenAnswer(
            (_) async => (syncQueueId: 'sq_2', operation: _removeOp),
          );
          when(() => sender.deliver(any(), any()))
              .thenThrow(Exception('bound to 2019-03-02'));
        },
        'error',
      ),
    ]) {
      blocTest<CollectionEntryBloc, CollectionEntryState>(
        '$name is logged by its type alone',
        setUp: arrange,
        build: build,
        act: (bloc) async {
          await show(bloc, row());
          bloc.add(const CollectionEntryRemoveConfirmed());
        },
        verify: (_) {
          final logged = verify(
            () => level == 'warn'
                ? logger.warn(
                    captureAny(),
                    error: captureAny(named: 'error'),
                    stackTrace: any(named: 'stackTrace'),
                    context: captureAny(named: 'context'),
                  )
                : logger.error(
                    captureAny(),
                    error: captureAny(named: 'error'),
                    stackTrace: any(named: 'stackTrace'),
                    context: captureAny(named: 'context'),
                  ),
          ).captured;
          expect(logged, hasLength(3));
          expect('$logged', isNot(contains('2019')));
          expect('$logged', contains('Exception'));
        },
      );
    }

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'that returns null ends removed with no send',
      setUp: () =>
          when(() => repository.removeFromCollection('gc_1'))
              .thenAnswer((_) async => null),
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(const CollectionEntryRemoveConfirmed());
      },
      skip: 2,
      expect: () => [ready(row(), action: CollectionEntryAction.removed)],
      verify: (_) => verifyNoSend(),
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'that throws is removeFailed',
      setUp: () =>
          when(() => repository.removeFromCollection('gc_1'))
              .thenThrow(StateError('disposed')),
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(const CollectionEntryRemoveConfirmed());
      },
      skip: 2,
      expect: () => [ready(row(), action: CollectionEntryAction.removeFailed)],
      verify: (_) => verifyNoSend(),
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'needs no item',
      setUp: () => when(() => repository.removeFromCollection('gc_1'))
          .thenAnswer((_) async => (syncQueueId: 'sq_2', operation: _removeOp)),
      build: build,
      act: (bloc) => bloc.add(const CollectionEntryRemoveConfirmed()),
      skip: 1,
      expect: () => [
        const CollectionEntryState(
          action: CollectionEntryAction.removed,
          sync: CollectionSync.synced,
        ),
      ],
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'while saving is ignored',
      setUp: () {
        _gate = Completer<void>();
        when(callUpdate).thenAnswer((_) async {
          await _gate.future;
          return (
            entry: row().entry,
            syncQueueId: 'sq_1',
            operation: _updateOp,
          );
        });
      },
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(edit(rating: 9));
        await pumpEventQueue();
        bloc.add(const CollectionEntryRemoveConfirmed());
        await pumpEventQueue();
        _gate.complete();
      },
      verify: (_) => verifyNever(() => repository.removeFromCollection(any())),
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'again after removed is ignored',
      setUp: () => when(() => repository.removeFromCollection('gc_1'))
          .thenAnswer((_) async => (syncQueueId: 'sq_2', operation: _removeOp)),
      build: build,
      act: (bloc) async {
        bloc.add(const CollectionEntryRemoveConfirmed());
        await pumpEventQueue();
        bloc.add(const CollectionEntryRemoveConfirmed());
      },
      verify: (_) =>
          verify(() => repository.removeFromCollection('gc_1')).called(1),
    );
  });

  // Its add is still to be answered, and what the server holds by then can be
  // another device's (#1134).
  group('a remove of an entry the server has yet to confirm', () {
    GameCollectionListItem unconfirmed() =>
        listItem('gc_1', quantity: 3, isLocalOnly: true, isDirty: true);

    final removedOn = PartialDate.month(2019, 3);
    final ops = [
      for (final copyId in ['a', 'b', 'c'])
        RemoveCopyOperation(
          collectionId: 'gc_1',
          copyId: copyId,
          removedOn: removedOn,
        ),
    ];
    final queued = <QueuedCollectionOp>[
      for (final op in ops) (syncQueueId: 'sq_${op.copyId}', operation: op),
    ];

    Future<List<QueuedCollectionOp>?> removeCopies() =>
        repository.removeUnconfirmedEntry(
          any(),
          reason: any(named: 'reason'),
          removedOn: any(named: 'removedOn'),
        );

    void verifyNoEntryRemoval() => verifyNever(
      () => repository.removeFromCollection(
        any(),
        reason: any(named: 'reason'),
        removedOn: any(named: 'removedOn'),
      ),
    );

    setUp(() => when(removeCopies).thenAnswer((_) async => queued));

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'removes each of its copies, as it was told, sends each at once and ends '
      'removed',
      build: build,
      act: (bloc) async {
        await show(bloc, unconfirmed());
        bloc.add(
          CollectionEntryRemoveConfirmed(
            reason: GameRemovalReason.sold,
            removedOn: removedOn,
          ),
        );
      },
      skip: 1,
      expect: () => [
        ready(unconfirmed(), action: CollectionEntryAction.removing),
        ready(
          unconfirmed(),
          action: CollectionEntryAction.removed,
          sync: CollectionSync.synced,
        ),
      ],
      verify: (_) {
        verify(
          () => repository.removeUnconfirmedEntry(
            'gc_1',
            reason: GameRemovalReason.sold,
            removedOn: removedOn,
          ),
        ).called(1);
        verifyInOrder([
          for (final op in ops) () => sender.deliver('sq_${op.copyId}', op),
        ]);
        verifyNoEntryRemoval();
      },
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'with no date and no reason gives neither',
      build: build,
      act: (bloc) async {
        await show(bloc, unconfirmed());
        bloc.add(const CollectionEntryRemoveConfirmed());
      },
      verify: (_) =>
          verify(() => repository.removeUnconfirmedEntry('gc_1')).called(1),
    );

    for (final (name, deliveries, sync, sent) in [
      (
        'held behind its add',
        [for (final _ in ops) const SyncNotClaimed()],
        CollectionSync.queued,
        3,
      ),
      (
        'one refused',
        const [SyncDelivered(), SyncParked('400'), SyncDelivered()],
        CollectionSync.refused,
        3,
      ),
      // The rest would each be held behind it.
      (
        'the first not sent',
        const [SyncFailed(SyncFailure.unreachable, 'offline')],
        CollectionSync.queued,
        1,
      ),
    ]) {
      blocTest<CollectionEntryBloc, CollectionEntryState>(
        'with $name is ${sync.name}',
        setUp: () {
          final left = [...deliveries];
          when(() => sender.deliver(any(), any()))
              .thenAnswer((_) async => left.removeAt(0));
        },
        build: build,
        act: (bloc) async {
          await show(bloc, unconfirmed());
          bloc.add(const CollectionEntryRemoveConfirmed());
        },
        skip: 2,
        expect: () => [
          ready(
            unconfirmed(),
            action: CollectionEntryAction.removed,
            sync: sync,
          ),
        ],
        verify: (_) => verify(() => sender.deliver(any(), any())).called(sent),
      );
    }

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'is the one removal where it has been confirmed by then',
      setUp: () {
        when(removeCopies).thenAnswer((_) async => null);
        when(
          () => repository.removeFromCollection(
            'gc_1',
            reason: GameRemovalReason.sold,
            removedOn: removedOn,
          ),
        ).thenAnswer((_) async => (syncQueueId: 'sq_2', operation: _removeOp));
      },
      build: build,
      act: (bloc) async {
        await show(bloc, unconfirmed());
        bloc.add(
          CollectionEntryRemoveConfirmed(
            reason: GameRemovalReason.sold,
            removedOn: removedOn,
          ),
        );
      },
      skip: 2,
      expect: () => [
        ready(
          unconfirmed(),
          action: CollectionEntryAction.removed,
          sync: CollectionSync.synced,
        ),
      ],
      verify: (_) => verify(() => sender.deliver('sq_2', _removeOp)).called(1),
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'is judged as it is when the removal runs: one read as confirmed since '
      'is removed whole where the repository finds it confirmed',
      setUp: () {
        when(removeCopies).thenAnswer((_) async => null);
        when(() => repository.removeFromCollection('gc_1')).thenAnswer(
          (_) async => (syncQueueId: 'sq_2', operation: _removeOp),
        );
      },
      build: build,
      act: (bloc) async {
        await show(bloc, unconfirmed());
        await show(bloc, row());
        bloc.add(const CollectionEntryRemoveConfirmed());
      },
      verify: (_) {
        verify(() => repository.removeUnconfirmedEntry('gc_1')).called(1);
        verify(() => repository.removeFromCollection('gc_1')).called(1);
      },
    );

    // What the bloc last read can lag the row: only the repository's read, in
    // the transaction that writes, is current.
    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'one read as confirmed but unconfirmed by the time it runs goes copy by '
      'copy',
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(const CollectionEntryRemoveConfirmed());
      },
      skip: 2,
      expect: () => [
        ready(
          row(),
          action: CollectionEntryAction.removed,
          sync: CollectionSync.synced,
        ),
      ],
      verify: (_) {
        verify(() => repository.removeUnconfirmedEntry('gc_1')).called(1);
        verifyInOrder([
          for (final op in ops) () => sender.deliver('sq_${op.copyId}', op),
        ]);
        verifyNoEntryRemoval();
      },
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'and one read as unconfirmed since copy by copy',
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        await show(bloc, unconfirmed());
        bloc.add(const CollectionEntryRemoveConfirmed());
      },
      verify: (_) {
        verify(() => repository.removeUnconfirmedEntry('gc_1')).called(1);
        verifyNoEntryRemoval();
      },
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'that throws is removeFailed, with nothing else removed, and is logged '
      'by its type alone',
      setUp: () =>
          when(removeCopies).thenThrow(Exception('bound to 2019-03-02')),
      build: build,
      act: (bloc) async {
        await show(bloc, unconfirmed());
        bloc.add(const CollectionEntryRemoveConfirmed());
      },
      skip: 2,
      expect: () => [
        ready(unconfirmed(), action: CollectionEntryAction.removeFailed),
      ],
      verify: (_) {
        verifyNoEntryRemoval();
        verifyNoSend();
        final logged = verify(
          () => logger.warn(
            captureAny(),
            error: captureAny(named: 'error'),
            stackTrace: any(named: 'stackTrace'),
            context: captureAny(named: 'context'),
          ),
        ).captured;
        expect('$logged', isNot(contains('2019')));
      },
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'that could not be claimed stays queued, and is said once, by its type '
      'alone',
      setUp: () =>
          when(() => sender.deliver(any(), any()))
              .thenThrow(Exception('bound to 2019-03-02')),
      build: build,
      act: (bloc) async {
        await show(bloc, unconfirmed());
        bloc.add(const CollectionEntryRemoveConfirmed());
      },
      skip: 2,
      expect: () => [
        ready(
          unconfirmed(),
          action: CollectionEntryAction.removed,
          sync: CollectionSync.queued,
        ),
      ],
      verify: (_) {
        final logged = verify(
          () => logger.error(
            captureAny(),
            error: captureAny(named: 'error'),
            stackTrace: any(named: 'stackTrace'),
            context: captureAny(named: 'context'),
          ),
        ).captured;
        expect(logged, hasLength(3), reason: 'one call');
        expect('$logged', isNot(contains('2019')));
      },
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'takes the row and the copies without showing them gone',
      setUp: () {
        copies.add([for (final op in ops) CollectionCopy(id: op.copyId)]);
        when(removeCopies).thenAnswer((_) async {
          copies.add(const []);
          watch.add(null);
          return queued;
        });
      },
      build: build,
      act: (bloc) async {
        await show(bloc, unconfirmed());
        bloc.add(const CollectionEntryRemoveConfirmed());
        await pumpEventQueue();
      },
      verify: (bloc) {
        expect(bloc.state.view, CollectionEntryView.ready);
        expect(bloc.state.copies, hasLength(3));
        expect(bloc.state.action, CollectionEntryAction.removed);
      },
    );
  });

  group("the watch's null during the bloc's own removal", () {
    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'leaves view ready while removing',
      setUp: () {
        _gate = Completer<void>();
        when(() => repository.removeFromCollection('gc_1'))
            .thenAnswer((_) async {
              await _gate.future;
              return (syncQueueId: 'sq_2', operation: _removeOp);
            });
      },
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(const CollectionEntryRemoveConfirmed());
        await pumpEventQueue();
        await show(bloc, null);
        _gate.complete();
      },
      skip: 2,
      expect: () => [
        ready(
          row(),
          action: CollectionEntryAction.removed,
          sync: CollectionSync.synced,
        ),
      ],
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'after removed does not flash gone',
      setUp: () => when(() => repository.removeFromCollection('gc_1'))
          .thenAnswer((_) async => (syncQueueId: 'sq_2', operation: _removeOp)),
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(const CollectionEntryRemoveConfirmed());
        await pumpEventQueue();
        await show(bloc, null);
      },
      skip: 1,
      expect: () => [
        ready(row(), action: CollectionEntryAction.removing),
        ready(
          row(),
          action: CollectionEntryAction.removed,
          sync: CollectionSync.synced,
        ),
      ],
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'after removeFailed is gone',
      setUp: () =>
          when(() => repository.removeFromCollection('gc_1'))
              .thenThrow(StateError('disposed')),
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(const CollectionEntryRemoveConfirmed());
        await pumpEventQueue();
        await show(bloc, null);
      },
      skip: 3,
      expect: () => [
        CollectionEntryState(
          view: CollectionEntryView.gone,
          item: row(),
          action: CollectionEntryAction.removeFailed,
        ),
      ],
    );
  });

  group('clearing the action', () {
    for (final failed in [
      CollectionEntryAction.saveFailed,
      CollectionEntryAction.removeFailed,
    ]) {
      blocTest<CollectionEntryBloc, CollectionEntryState>(
        '$failed goes idle',
        setUp: () {
          when(callUpdate).thenThrow(StateError('x'));
          when(() => repository.removeFromCollection('gc_1'))
              .thenThrow(StateError('x'));
        },
        build: build,
        act: (bloc) async {
          await show(bloc, row());
          bloc.add(
            failed == CollectionEntryAction.saveFailed
                ? edit(rating: 9)
                : const CollectionEntryRemoveConfirmed(),
          );
          await pumpEventQueue();
          bloc.add(const CollectionEntryActionCleared());
        },
        skip: 3,
        expect: () => [ready(row())],
      );
    }

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'saved goes idle, keeping view and item',
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(edit());
        await pumpEventQueue();
        bloc.add(const CollectionEntryActionCleared());
      },
      skip: 2,
      expect: () => [ready(row())],
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'does nothing while idle',
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(const CollectionEntryActionCleared());
      },
      expect: () => [ready(row())],
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'never clears saving',
      setUp: () {
        _gate = Completer<void>();
        when(callUpdate).thenAnswer((_) async {
          await _gate.future;
          return (
            entry: row().entry,
            syncQueueId: 'sq_1',
            operation: _updateOp,
          );
        });
      },
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(edit(rating: 9));
        await pumpEventQueue();
        bloc.add(const CollectionEntryActionCleared());
        await pumpEventQueue();
        _gate.complete();
      },
      skip: 1,
      expect: () => [
        ready(row(), action: CollectionEntryAction.saving),
        ready(
          row(),
          action: CollectionEntryAction.saved,
          sync: CollectionSync.synced,
        ),
      ],
    );
  });

  blocTest<CollectionEntryBloc, CollectionEntryState>(
    'a remove begun while loading, then a null, never emits ready without '
    'an item',
    setUp: () {
      _gate = Completer<void>();
      when(() => repository.removeFromCollection('gc_1')).thenAnswer((_) async {
        await _gate.future;
        return (syncQueueId: 'sq_2', operation: _removeOp);
      });
    },
    build: build,
    act: (bloc) async {
      bloc.add(const CollectionEntryRemoveConfirmed());
      await pumpEventQueue();
      await show(bloc, null);
      _gate.complete();
    },
    expect: () => [
      const CollectionEntryState(action: CollectionEntryAction.removing),
      const CollectionEntryState(
        action: CollectionEntryAction.removed,
        sync: CollectionSync.synced,
      ),
    ],
  );

  blocTest<CollectionEntryBloc, CollectionEntryState>(
    'a watch that closes before its first row is error, logged',
    build: build,
    act: (bloc) async {
      await watch.close();
      await pumpEventQueue();
    },
    expect: () => [const CollectionEntryState(view: CollectionEntryView.error)],
    verify: (_) => verify(
      () => logger.warn(
        any(),
        error: any(named: 'error'),
        stackTrace: any(named: 'stackTrace'),
      ),
    ).called(1),
  );

  blocTest<CollectionEntryBloc, CollectionEntryState>(
    'a watch that closes after a row changes nothing',
    build: build,
    act: (bloc) async {
      await show(bloc, row());
      await watch.close();
      await pumpEventQueue();
    },
    expect: () => [ready(row())],
  );

  blocTest<CollectionEntryBloc, CollectionEntryState>(
    'an edit after the entry was removed elsewhere is saveFailed, still gone',
    setUp: () => when(callUpdate).thenThrow(StateError('removed')),
    build: build,
    act: (bloc) async {
      await show(bloc, row());
      await show(bloc, null);
      bloc.add(edit(rating: 9));
    },
    skip: 2,
    expect: () => [
      CollectionEntryState(
        view: CollectionEntryView.gone,
        item: row(),
      ).withAction(CollectionEntryAction.saving),
      CollectionEntryState(
        view: CollectionEntryView.gone,
        item: row(),
      ).withAction(CollectionEntryAction.saveFailed),
    ],
    verify: (_) => verifyNoSend(),
  );

  group('a retry', () {
    /// Each watch the bloc opened, in the order it opened them. The first is
    /// [watch], whose tear-down close waits for a listener.
    late List<StreamController<GameCollectionListItem?>> watches;

    void answerEachWatch() {
      watches = [];
      when(() => repository.watchCollectionListItem('gc_1')).thenAnswer((_) {
        final opened = watches.isEmpty
            ? watch
            : StreamController<GameCollectionListItem?>();
        if (watches.isNotEmpty) addTearDown(opened.close);
        watches.add(opened);
        return opened.stream;
      });
    }

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'after an error watches again, loading until the new watch answers',
      setUp: answerEachWatch,
      build: build,
      act: (bloc) async {
        watches.single.addError(StateError('the read failed'));
        await pumpEventQueue();
        bloc.add(const CollectionEntryRetried());
        await pumpEventQueue();
        watches.last.add(row());
        await pumpEventQueue();
      },
      expect: () => [
        const CollectionEntryState(view: CollectionEntryView.error),
        const CollectionEntryState(),
        ready(row()),
      ],
      verify: (_) {
        verify(() => repository.watchCollectionListItem('gc_1')).called(2);
        // The failed watch is let go.
        expect(watches.first.hasListener, isFalse);
      },
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'whose watch also closes before answering is error again',
      setUp: answerEachWatch,
      build: build,
      act: (bloc) async {
        await watches.single.close();
        await pumpEventQueue();
        bloc.add(const CollectionEntryRetried());
        await pumpEventQueue();
        await watches.last.close();
        await pumpEventQueue();
      },
      expect: () => [
        const CollectionEntryState(view: CollectionEntryView.error),
        const CollectionEntryState(),
        const CollectionEntryState(view: CollectionEntryView.error),
      ],
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'does nothing unless the view is error',
      setUp: answerEachWatch,
      build: build,
      act: (bloc) async {
        watches.single.add(row());
        await pumpEventQueue();
        bloc.add(const CollectionEntryRetried());
      },
      expect: () => [ready(row())],
      verify: (_) =>
          verify(() => repository.watchCollectionListItem('gc_1')).called(1),
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'twice at once watches once more, not twice',
      setUp: answerEachWatch,
      build: build,
      act: (bloc) async {
        watches.single.addError(StateError('the read failed'));
        await pumpEventQueue();
        bloc
          ..add(const CollectionEntryRetried())
          ..add(const CollectionEntryRetried());
        await pumpEventQueue();
      },
      verify: (_) =>
          verify(() => repository.watchCollectionListItem('gc_1')).called(2),
    );
  });

  group('an entry the cache has never held', () {
    late StreamController<Hydration> hydration;

    setUp(() {
      hydration = StreamController<Hydration>();
      addTearDown(hydration.close);
    });

    CollectionEntryBloc buildHydrating() => CollectionEntryBloc(
      repository: repository,
      sender: sender,
      entryId: 'gc_1',
      hydration: hydration.stream,
      logger: logger,
    );

    Future<void> say(Hydration reading) async {
      hydration.add(reading);
      await pumpEventQueue();
    }

    const running = Hydration(state: HydrationState.running);
    const refreshed = Hydration(
      state: HydrationState.refreshed,
      everRefreshed: true,
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'is loading while a pass runs, and gone once it lands without it',
      build: buildHydrating,
      act: (bloc) async {
        await say(running);
        await show(bloc, null);
        expect(bloc.state, const CollectionEntryState());
        await say(refreshed);
      },
      expect: () => [
        const CollectionEntryState(view: CollectionEntryView.gone),
      ],
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'is ready when the pass writes it',
      build: buildHydrating,
      act: (bloc) async {
        await say(running);
        await show(bloc, null);
        await show(bloc, row());
        await say(refreshed);
      },
      expect: () => [ready(row())],
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'waits for the status to speak, and an idle one settles it',
      build: buildHydrating,
      act: (bloc) async {
        await show(bloc, null);
        expect(bloc.state, const CollectionEntryState());
        await say(const Hydration());
      },
      expect: () => [
        const CollectionEntryState(view: CollectionEntryView.gone),
      ],
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'is gone at once when a pass has landed rows before, even while another '
      'runs',
      build: buildHydrating,
      act: (bloc) async {
        await say(
          const Hydration(state: HydrationState.running, everRefreshed: true),
        );
        await show(bloc, null);
      },
      expect: () => [
        const CollectionEntryState(view: CollectionEntryView.gone),
      ],
    );

    // Pinned on this session's passes (#771): an entry opened by link on a
    // cold start may be one an earlier session's cache doesn't hold yet.
    blocTest<CollectionEntryBloc, CollectionEntryState>(
      "a missing entry on a confirmed device still waits for this session's "
      'pass',
      build: buildHydrating,
      act: (bloc) async {
        await say(
          const Hydration(state: HydrationState.running, everConfirmed: true),
        );
        await show(bloc, null);
        expect(bloc.state, const CollectionEntryState());
        await say(
          const Hydration(
            state: HydrationState.refreshed,
            everRefreshed: true,
            everConfirmed: true,
          ),
        );
      },
      expect: () => [
        const CollectionEntryState(view: CollectionEntryView.gone),
      ],
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'is gone when the status stream closes without speaking',
      build: buildHydrating,
      act: (bloc) async {
        await show(bloc, null);
        await hydration.close();
        await pumpEventQueue();
      },
      expect: () => [
        const CollectionEntryState(view: CollectionEntryView.gone),
      ],
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'once read, a null is gone at once, even while a pass runs',
      build: buildHydrating,
      act: (bloc) async {
        await say(running);
        await show(bloc, row());
        await show(bloc, null);
      },
      expect: () => [
        ready(row()),
        CollectionEntryState(view: CollectionEntryView.gone, item: row()),
      ],
    );

    test('closing cancels the status subscription', () async {
      final bloc = buildHydrating();
      await pumpEventQueue();
      expect(hydration.hasListener, isTrue);

      await bloc.close();

      expect(hydration.hasListener, isFalse);
    });
  });

  blocTest<CollectionEntryBloc, CollectionEntryState>(
    'an untouched comment with surrounding space is not sent',
    setUp: answerUpdate,
    build: build,
    act: (bloc) async {
      final spaced = GameCollectionListItem(
        entry: row().entry.copyWith(comment: 'Great game '),
        gameId: row().gameId,
        title: row().title,
        subtitle: row().subtitle,
        platformName: row().platformName,
        thumbnail: row().thumbnail,
      );
      await show(bloc, spaced);
      bloc.add(
        edit(base: spaced.entry, comment: 'Great game ', favorite: true),
      );
      await pumpEventQueue();
    },
    verify: (_) => verify(
      () => repository.updateCollectionEntry(
        id: 'gc_1',
        favorite: true,
      ),
    ).called(1),
  );

  blocTest<CollectionEntryBloc, CollectionEntryState>(
    'a removal that throws once the entry is gone ends removed, with no send',
    setUp: () =>
        when(() => repository.removeFromCollection('gc_1'))
            .thenThrow(StateError('not found')),
    build: build,
    act: (bloc) async {
      await show(bloc, row());
      await show(bloc, null);
      bloc.add(const CollectionEntryRemoveConfirmed());
    },
    skip: 2,
    expect: () => [
      CollectionEntryState(
        view: CollectionEntryView.gone,
        item: row(),
        action: CollectionEntryAction.removing,
      ),
      CollectionEntryState(
        view: CollectionEntryView.gone,
        item: row(),
        action: CollectionEntryAction.removed,
      ),
    ],
    verify: (_) => verifyNoSend(),
  );

  blocTest<CollectionEntryBloc, CollectionEntryState>(
    'a removal that throws after the row went while it was under way ends '
    'removed, with no send',
    setUp: () {
      _gate = Completer<void>();
      when(() => repository.removeFromCollection('gc_1')).thenAnswer((_) async {
        await _gate.future;
        throw StateError('not found');
      });
    },
    build: build,
    act: (bloc) async {
      await show(bloc, row());
      bloc.add(const CollectionEntryRemoveConfirmed());
      await pumpEventQueue();
      // Purged by a sync while the removal waited: its null arrives first,
      // and the removal's own read then finds nothing.
      await show(bloc, null);
      _gate.complete();
      await pumpEventQueue();
      bloc.add(const CollectionEntryActionCleared());
    },
    skip: 2,
    expect: () => [
      ready(row(), action: CollectionEntryAction.removed),
      CollectionEntryState(view: CollectionEntryView.gone, item: row()),
    ],
    verify: (_) => verifyNoSend(),
  );

  group('clearing removed', () {
    void answerRemove() => when(() => repository.removeFromCollection('gc_1'))
        .thenAnswer((_) async => (syncQueueId: 'sq_2', operation: _removeOp));

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'whose row went is idle and gone, and a re-add is ready',
      setUp: answerRemove,
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(const CollectionEntryRemoveConfirmed());
        // The removal's own null, ignored while it is under way.
        await show(bloc, null);
        bloc.add(const CollectionEntryActionCleared());
        await pumpEventQueue();
        await show(bloc, row(quantity: 1));
      },
      skip: 3,
      expect: () => [
        CollectionEntryState(view: CollectionEntryView.gone, item: row()),
        ready(row(quantity: 1)),
      ],
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'before its row went is idle, and the null after is gone',
      setUp: answerRemove,
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(const CollectionEntryRemoveConfirmed());
        await pumpEventQueue();
        bloc.add(const CollectionEntryActionCleared());
        await pumpEventQueue();
        await show(bloc, null);
      },
      skip: 3,
      expect: () => [
        ready(row()),
        CollectionEntryState(view: CollectionEntryView.gone, item: row()),
      ],
    );
  });

  group('the copies (#1134)', () {
    const a = CollectionCopy(id: 'a');
    const b = CollectionCopy(id: 'b');
    const local = CollectionCopy(id: 'local', isLocalOnly: true);
    const server = CollectionCopy(id: 'server');

    /// Each copy's row id and the copy's id, in the order listed.
    List<(String, String)>? rowsOf(CollectionEntryBloc bloc) =>
        bloc.state.copies?.map((row) => (row.rowId, row.copy.id)).toList();

    /// Adds [held] to the watch and lets the bloc take it.
    Future<void> hold(List<CollectionCopy> held) async {
      copies.add(held);
      await pumpEventQueue();
    }

    void move(String localId, String serverId) =>
        when(() => repository.reconciledCopyId(localId)).thenReturn(serverId);

    test('are null until read, then each under its own id', () async {
      final bloc = build();
      await show(bloc, row());
      expect(bloc.state.copies, isNull);

      await hold([a, b]);

      expect(rowsOf(bloc), [('a', 'a'), ('b', 'b')]);
      expect(bloc.state.view, CollectionEntryView.ready);
      await bloc.close();
    });

    test('keep the id a row first had when the copy takes another', () async {
      final bloc = build();
      await hold([a, local]);
      move('local', 'server');

      await hold([server, a]);
      expect(rowsOf(bloc), [('local', 'server'), ('a', 'a')]);

      // And from then on.
      await hold([server, a, b]);
      expect(rowsOf(bloc), [('local', 'server'), ('a', 'a'), ('b', 'b')]);
      await bloc.close();
    });

    test("take no other copy's row: one that arrives as another goes is its "
        'own', () async {
      final bloc = build();
      await hold([local]);

      await hold([server]);

      expect(rowsOf(bloc), [('server', 'server')]);
      await bloc.close();
    });

    // No repository lists both, but two rows under one key would throw.
    test('never share a row id', () async {
      final bloc = build();
      await hold([local]);
      move('local', 'server');

      await hold([server, local]);
      expect(rowsOf(bloc)!.map((row) => row.$1).toSet(), hasLength(2));
      await hold([local, server]);
      expect(rowsOf(bloc)!.map((row) => row.$1).toSet(), hasLength(2));
      await hold([server]);
      await hold([local, server]);

      expect(rowsOf(bloc)!.map((row) => row.$1).toSet(), hasLength(2));
      await bloc.close();
    });

    test('stay through an edit, a move of the entry and its going', () async {
      answerUpdate();
      final bloc = build();
      await show(bloc, row());
      await hold([a]);

      bloc.add(edit(rating: 9));
      await pumpEventQueue();
      expect(bloc.state.action, CollectionEntryAction.saved);
      expect(rowsOf(bloc), [('a', 'a')]);

      await show(bloc, null);
      expect(bloc.state.view, CollectionEntryView.gone);
      expect(rowsOf(bloc), [('a', 'a')]);
      await bloc.close();
    });

    test('a watch that fails is logged and shows what was read', () async {
      final bloc = build();
      await hold([a]);

      copies.addError(StateError('the read failed'));
      await pumpEventQueue();

      expect(rowsOf(bloc), [('a', 'a')]);
      expect(bloc.state.view, CollectionEntryView.loading);
      verify(
        () => logger.warn(
          any(),
          error: any(named: 'error'),
          stackTrace: any(named: 'stackTrace'),
        ),
      ).called(1);
      await bloc.close();
    });

    // None held would say they come with a refresh, which isn't why.
    test('a watch that fails before it answers leaves them unread', () async {
      final bloc = build();
      await show(bloc, row());

      copies.addError(StateError('the read failed'));
      await pumpEventQueue();

      expect(bloc.state.copies, isNull);
      expect(bloc.state.view, CollectionEntryView.ready);
      await bloc.close();
    });

    test('are watched again by a retry', () async {
      when(() => repository.watchCollectionListItem('gc_1'))
          .thenAnswer((_) => Stream.error(StateError('the read failed')));
      watch.stream.listen(null);
      final bloc = build();
      await pumpEventQueue();
      expect(copies.watches, 1);

      bloc.add(const CollectionEntryRetried());
      await pumpEventQueue();

      expect(copies.watches, 2);
      expect(copies.live, 1);
      await bloc.close();
      expect(copies.live, 0);
    });

    test('opened on a local id that already moved, they are those of the '
        'server id', () async {
      when(() => repository.reconciledCollectionEntryId('gc_1'))
          .thenReturn('gc_server');
      when(() => repository.watchCollectionListItem('gc_server'))
          .thenAnswer((_) => watch.stream);
      final bloc = build();

      verify(() => repository.watchCopies('gc_server')).called(1);
      verifyNever(() => repository.watchCopies('gc_1'));
      await bloc.close();
    });

    group('while a removal is under way', () {
      late Completer<
        ({String syncQueueId, RemoveFromCollectionOperation operation})?
      >
      held;

      Future<CollectionEntryBloc> removing() async {
        held = Completer();
        when(() => repository.removeFromCollection('gc_1'))
            .thenAnswer((_) => held.future);
        final bloc = build();
        await show(bloc, row());
        await hold([a, b]);
        bloc.add(const CollectionEntryRemoveConfirmed());
        await pumpEventQueue();
        expect(bloc.state.action, CollectionEntryAction.removing);
        return bloc;
      }

      test('what the removal takes stays shown, also once it lands', () async {
        final bloc = await removing();

        await hold([]);
        expect(rowsOf(bloc), [('a', 'a'), ('b', 'b')]);

        held.complete((syncQueueId: 'sq_2', operation: _removeOp));
        await pumpEventQueue();
        expect(bloc.state.action, CollectionEntryAction.removed);
        expect(rowsOf(bloc), [('a', 'a'), ('b', 'b')]);
        await bloc.close();
      });

      test('what came meanwhile shows once it fails', () async {
        final bloc = await removing();
        await hold([b]);
        expect(rowsOf(bloc), [('a', 'a'), ('b', 'b')]);

        held.completeError(StateError('disposed'));
        await pumpEventQueue();

        expect(bloc.state.action, CollectionEntryAction.removeFailed);
        expect(rowsOf(bloc), [('b', 'b')]);
        await bloc.close();
      });

      test(
        'what came meanwhile shows once a covered removal is cleared',
        () async {
          final bloc = await removing();
          await hold([]);
          held.complete((syncQueueId: 'sq_2', operation: _removeOp));
          await pumpEventQueue();

          bloc.add(const CollectionEntryActionCleared());
          await pumpEventQueue();

          expect(rowsOf(bloc), isEmpty);
          await bloc.close();
        },
      );
    });

    test('closing cancels their watch', () async {
      final bloc = build();
      await pumpEventQueue();
      expect(copies.live, 1);

      await bloc.close();

      expect(copies.live, 0);
    });

    test("a state and its event print none of the owner's own", () {
      // The tear-down's close waits for a listener.
      watch.stream.listen(null);
      final mine = CollectionCopy(
        id: 'a',
        acquiredOn: PartialDate.day(1987, 6, 5),
        acquiredFrom: 'A flea market',
        pricePaid: const Money(amount: 4999, currency: 'USD'),
        currentValue: const Money(amount: 12000, currency: 'USD'),
        note: 'Missing the bird feeder',
      );
      final printed = [
        CollectionEntryCopiesChanged([mine]),
        CollectionEntryCopy(mine),
        CollectionEntryState(copies: [CollectionEntryCopy(mine)]),
      ].join(' ');

      for (final private in ['1987', 'flea', '4999', '12000', 'bird']) {
        expect(printed, isNot(contains(private)));
      }
    });
  });

  test('a retry in the same turn as close opens no watch', () async {
    final opened = <StreamController<GameCollectionListItem?>>[watch];
    when(() => repository.watchCollectionListItem('gc_1')).thenAnswer((_) {
      if (opened.length == 1 && !watch.hasListener) return watch.stream;
      final next = StreamController<GameCollectionListItem?>();
      addTearDown(next.close);
      opened.add(next);
      return next.stream;
    });
    final bloc = build();
    watch.addError(StateError('the read failed'));
    await pumpEventQueue();
    expect(bloc.state.view, CollectionEntryView.error);

    bloc.add(const CollectionEntryRetried());
    await bloc.close();

    expect(opened, hasLength(1));
    expect(watch.hasListener, isFalse);
  });

  test('closing cancels the watch', () async {
    final bloc = build();
    await bloc.close();

    expect(watch.hasListener, isFalse);
  });

  group('an entry whose add syncs, moving it to the server id (#693)', () {
    /// The watch on the server's id, for a bloc that opened on the local
    /// one ('gc_1', on [watch]).
    late StreamController<GameCollectionListItem?> serverWatch;

    /// A synchronous watch on the local id, for the tests that need its
    /// answers queued in the bloc at the moment they are sent.
    late StreamController<GameCollectionListItem?> syncWatch;

    /// The entry the reconcile moved [row] onto.
    GameCollectionListItem serverRow() {
      final local = row();
      return GameCollectionListItem(
        entry: local.entry.copyWith(id: 'gc_server'),
        gameId: local.gameId,
        title: local.title,
        subtitle: local.subtitle,
        platformName: local.platformName,
        thumbnail: local.thumbnail,
      );
    }

    void watchServer() {
      serverWatch = StreamController<GameCollectionListItem?>();
      // Not awaited: a bloc that never followed the move never listened, and
      // the close of a watch nobody listened to never completes.
      addTearDown(() => unawaited(serverWatch.close()));
      when(
        () => repository.watchCollectionListItem('gc_server'),
      ).thenAnswer((_) => serverWatch.stream);
    }

    /// Watches the local id on [syncWatch] in place of [watch], which gets
    /// the listener its tear-down close waits for.
    void watchLocalSynchronously() {
      syncWatch = StreamController<GameCollectionListItem?>(sync: true);
      addTearDown(syncWatch.close);
      watch.stream.listen(null);
      when(
        () => repository.watchCollectionListItem('gc_1'),
      ).thenAnswer((_) => syncWatch.stream);
    }

    void recordMove() => when(
      () => repository.reconciledCollectionEntryId('gc_1'),
    ).thenReturn('gc_server');

    /// The reconcile: the move is recorded, and the local id's watch answers
    /// null as its row goes.
    Future<void> reconcile(CollectionEntryBloc bloc) async {
      recordMove();
      await show(bloc, null);
    }

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'opened on a local id that already moved, it watches the server id',
      setUp: () {
        recordMove();
        // The shared watch plays the server's here, since the local id is
        // never watched.
        when(
          () => repository.watchCollectionListItem('gc_server'),
        ).thenAnswer((_) => watch.stream);
      },
      build: build,
      act: (bloc) async {
        expect(bloc.entryId, 'gc_server');
        await show(bloc, serverRow());
      },
      expect: () => [ready(serverRow())],
      verify: (_) =>
          verifyNever(() => repository.watchCollectionListItem('gc_1')),
    );

    group('a restored route on a local id, after a reload or a cold '
        'start', () {
      // The repository's moves are in memory, empty until a watch emits, so
      // nothing is known of the move when the bloc opens.
      late StreamController<Hydration> hydration;

      setUp(() {
        watchServer();
        hydration = StreamController<Hydration>();
        addTearDown(hydration.close);
      });

      blocTest<CollectionEntryBloc, CollectionEntryState>(
        'follows the move its first emission reads, with the hydrate '
        'settled, and is never gone',
        build: () => CollectionEntryBloc(
          repository: repository,
          sender: sender,
          entryId: 'gc_1',
          hydration: hydration.stream,
          logger: logger,
        ),
        act: (bloc) async {
          // Settled: a pass this session landed rows, so a null with no move
          // would be gone at once.
          hydration.add(
            const Hydration(
              state: HydrationState.refreshed,
              everRefreshed: true,
              everConfirmed: true,
            ),
          );
          await pumpEventQueue();
          expect(bloc.entryId, 'gc_1');

          // The first emission on the local id: no row, and the move the
          // repository read before delivering it.
          await reconcile(bloc);
          expect(bloc.entryId, 'gc_server');
          expect(watch.hasListener, isFalse);

          serverWatch.add(serverRow());
          await pumpEventQueue();
        },
        expect: () => [ready(serverRow())],
        verify: (_) => verify(
          () => repository.watchCollectionListItem('gc_server'),
        ).called(1),
      );
    });

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'a null from the move is followed: the entry stays shown and the '
      'watch moves to the server id',
      setUp: watchServer,
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        await reconcile(bloc);
        expect(bloc.entryId, 'gc_server');
        expect(watch.hasListener, isFalse);
        serverWatch.add(serverRow());
        await pumpEventQueue();
      },
      expect: () => [ready(row()), ready(serverRow())],
      verify: (_) => verify(
        () => repository.watchCollectionListItem('gc_server'),
      ).called(1),
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'a move back to an id it has been on is not followed: the null is '
      'gone, and the local id is watched once',
      setUp: watchServer,
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        when(
          () => repository.reconciledCollectionEntryId('gc_server'),
        ).thenReturn('gc_1');
        await reconcile(bloc);
        expect(bloc.entryId, 'gc_server');

        serverWatch.add(null);
        await pumpEventQueue();
        expect(bloc.entryId, 'gc_server');
      },
      expect: () => [
        ready(row()),
        CollectionEntryState(view: CollectionEntryView.gone, item: row()),
      ],
      verify: (_) {
        verify(() => repository.watchCollectionListItem('gc_1')).called(1);
        verify(
          () => repository.watchCollectionListItem('gc_server'),
        ).called(1);
      },
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'an edit sent after the move goes to the server id',
      setUp: () {
        watchServer();
        answerUpdate();
      },
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        // The sheet opens on the local id's entry, and stays open across the
        // move.
        final sheetOpenedOn = bloc.state.item!.entry;
        await reconcile(bloc);
        serverWatch.add(serverRow());
        await pumpEventQueue();
        bloc.add(edit(rating: 9, base: sheetOpenedOn));
        await pumpEventQueue();
      },
      skip: 2,
      expect: () => [
        ready(serverRow(), action: CollectionEntryAction.saving),
        ready(
          serverRow(),
          action: CollectionEntryAction.saved,
          sync: CollectionSync.synced,
        ),
      ],
      verify: (_) {
        verify(
          () => repository.updateCollectionEntry(
            id: 'gc_server',
            rating: 9,
            playAgain: any(named: 'playAgain'),
            favorite: any(named: 'favorite'),
            comment: any(named: 'comment'),
            clear: any(named: 'clear'),
          ),
        ).called(1);
        verify(() => sender.deliver('sq_1', _updateOp)).called(1);
      },
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'a removal confirmed across the move reports Removed only for the real '
      'removal',
      setUp: () {
        watchServer();
        when(
          () => repository.removeFromCollection('gc_server'),
        ).thenAnswer((_) async => (syncQueueId: 'sq_2', operation: _removeOp));
      },
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        // The confirm is up across the move.
        await reconcile(bloc);
        serverWatch.add(serverRow());
        await pumpEventQueue();
        bloc.add(const CollectionEntryRemoveConfirmed());
        await pumpEventQueue();
        // The removal's own null.
        serverWatch.add(null);
        await pumpEventQueue();
      },
      expect: () => [
        ready(row()),
        ready(serverRow()),
        ready(serverRow(), action: CollectionEntryAction.removing),
        ready(
          serverRow(),
          action: CollectionEntryAction.removed,
          sync: CollectionSync.synced,
        ),
      ],
      verify: (_) {
        verifyNever(() => repository.removeFromCollection('gc_1'));
        verify(() => sender.deliver('sq_2', _removeOp)).called(1);
      },
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'what the local id watch reported after the move is dropped',
      setUp: () {
        watchServer();
        watchLocalSynchronously();
      },
      build: build,
      act: (bloc) async {
        syncWatch.add(row());
        await pumpEventQueue();
        recordMove();
        // Both are queued in the bloc before it handles the null and lets
        // this watch go.
        syncWatch
          ..add(null)
          ..addError(StateError('the read failed'));
        await pumpEventQueue();
      },
      expect: () => [ready(row())],
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'a removal of the local id the move overtook removes the server row, '
      'and reports Removed once, only when that removal returns',
      setUp: () {
        watchServer();
        _gate = Completer<void>();
        // The repository finds the local row gone and follows the move.
        when(() => repository.removeFromCollection('gc_1')).thenAnswer((
          _,
        ) async {
          await _gate.future;
          return (syncQueueId: 'sq_2', operation: _removeServerOp);
        });
      },
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(const CollectionEntryRemoveConfirmed());
        await pumpEventQueue();
        // The move commits first. Its null is followed, not read as the
        // removal's.
        await reconcile(bloc);
        expect(bloc.entryId, 'gc_server');
        serverWatch.add(serverRow());
        await pumpEventQueue();
        expect(bloc.state.action, CollectionEntryAction.removing);

        _gate.complete();
        await pumpEventQueue();
        // The removal's own null.
        serverWatch.add(null);
        await pumpEventQueue();
      },
      skip: 2,
      expect: () => [
        ready(serverRow(), action: CollectionEntryAction.removing),
        ready(
          serverRow(),
          action: CollectionEntryAction.removed,
          sync: CollectionSync.synced,
        ),
      ],
      verify: (_) =>
          verify(() => sender.deliver('sq_2', _removeServerOp)).called(1),
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'a removal the move overtook, whose tombstone the server watch reads '
      'first, still reports Removed once',
      setUp: () {
        watchServer();
        _gate = Completer<void>();
        when(() => repository.removeFromCollection('gc_1')).thenAnswer((
          _,
        ) async {
          await _gate.future;
          return (syncQueueId: 'sq_2', operation: _removeServerOp);
        });
      },
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(const CollectionEntryRemoveConfirmed());
        await pumpEventQueue();
        await reconcile(bloc);
        // The server id's first answer is the removal's null.
        serverWatch.add(null);
        await pumpEventQueue();
        expect(bloc.state.action, CollectionEntryAction.removing);

        _gate.complete();
        await pumpEventQueue();
      },
      skip: 2,
      expect: () => [
        ready(
          row(),
          action: CollectionEntryAction.removed,
          sync: CollectionSync.synced,
        ),
      ],
      verify: (_) =>
          verify(() => sender.deliver('sq_2', _removeServerOp)).called(1),
    );

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'an edit of the local id the move overtook saves on the server row',
      setUp: () {
        watchServer();
        _gate = Completer<void>();
        // The repository finds the local row gone and follows the move.
        when(
          () => repository.updateCollectionEntry(
            id: 'gc_1',
            rating: 9,
            playAgain: any(named: 'playAgain'),
            favorite: any(named: 'favorite'),
            comment: any(named: 'comment'),
            clear: any(named: 'clear'),
          ),
        ).thenAnswer((_) async {
          await _gate.future;
          return (
            entry: serverRow().entry.copyWith(rating: 9),
            syncQueueId: 'sq_1',
            operation: _updateServerOp,
          );
        });
      },
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        bloc.add(edit(rating: 9));
        await pumpEventQueue();
        await reconcile(bloc);
        serverWatch.add(serverRow());
        await pumpEventQueue();

        _gate.complete();
        await pumpEventQueue();
      },
      skip: 2,
      expect: () => [
        ready(serverRow(), action: CollectionEntryAction.saving),
        ready(
          serverRow(),
          action: CollectionEntryAction.saved,
          sync: CollectionSync.synced,
        ),
      ],
      verify: (_) =>
          verify(() => sender.deliver('sq_1', _updateServerOp)).called(1),
    );

    test('a move in the same turn as close leaves no watch open', () async {
      watchServer();
      watchLocalSynchronously();
      final bloc = build();
      syncWatch.add(row());
      await pumpEventQueue();

      recordMove();
      // The null reaches the bloc after close has begun, and is handled
      // after close has let the local watch go.
      final closed = bloc.close();
      syncWatch.add(null);
      await closed;
      await pumpEventQueue();

      expect(syncWatch.hasListener, isFalse);
      expect(serverWatch.hasListener, isFalse);
    });

    blocTest<CollectionEntryBloc, CollectionEntryState>(
      'a null with no recorded move is still gone',
      build: build,
      act: (bloc) async {
        await show(bloc, row());
        await show(bloc, null);
      },
      expect: () => [
        ready(row()),
        CollectionEntryState(view: CollectionEntryView.gone, item: row()),
      ],
      verify: (bloc) {
        // Asked when it opened, and again on the null.
        verify(() => repository.reconciledCollectionEntryId('gc_1')).called(2);
        verifyNever(() => repository.watchCollectionListItem('gc_server'));
        expect(bloc.entryId, 'gc_1');
      },
    );
  });
}

/// Held by the tests that need a write to stay in flight.
late Completer<void> _gate;
