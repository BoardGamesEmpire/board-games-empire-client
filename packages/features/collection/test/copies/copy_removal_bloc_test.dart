import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:game_collection/src/copies/copy_bloc.dart';
import 'package:game_collection/src/copies/copy_event.dart';
import 'package:game_collection/src/copies/copy_state.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

import '../support/fake_copies.dart';
import '../support/list_items.dart';

class _MockGameCollectionRepository extends Mock
    implements GameCollectionRepository {}

class _MockRemote extends Mock implements GameCollectionRemoteDataSource {}

class _MockSender extends Mock implements SyncOperationSender {}

class _MockBgeLogger extends Mock implements BgeLogger {}

const _c1 = CollectionCopy(id: 'c1');
const _c2 = CollectionCopy(id: 'c2');
const _local = CollectionCopy(id: 'local', isLocalOnly: true);
const _server = CollectionCopy(id: 'server');

final _on = PartialDate.day(2019, 3, 2);
final _op = RemoveCopyOperation(
  collectionId: 'gc_1',
  copyId: 'c1',
  removedOn: _on,
);

/// Pins the removal on a copy's page (#1134, #264): the copy it removes and no
/// other, what it says of it, and what its own removal hides.
void main() {
  late _MockGameCollectionRepository repository;
  late _MockRemote remote;
  late _MockSender sender;
  late _MockBgeLogger logger;
  late StreamController<GameCollectionListItem?> entries;
  late FakeCopies copies;

  /// What was logged, as text.
  late List<String> logged;

  final item = listItem('gc_1', title: 'Wingspan', quantity: 2);

  setUpAll(() {
    registerFallbackValue(_op);
    registerFallbackValue(GameMedium.physical);
    registerFallbackValue(CopyDraft.empty);
    registerFallbackValue(<CopyField>{});
    registerFallbackValue(_c1);
  });

  Future<QueuedCollectionOp?> anyRemoval() => repository.removeCopy(
    collectionId: any(named: 'collectionId'),
    copyId: any(named: 'copyId'),
    removedOn: any(named: 'removedOn'),
    reason: any(named: 'reason'),
  );

  void answering(Future<QueuedCollectionOp?> Function() answer) =>
      when(anyRemoval).thenAnswer((_) => answer());

  /// Whether the game is still in the collection, as it is read at the end.
  void entryLeft({required bool yes}) => when(
    () => repository.getCollectionEntry(
      platformGameId: 'pg-gc_1',
      medium: GameMedium.physical,
    ),
  ).thenAnswer((_) async => yes ? item.entry : null);

  setUp(() {
    registerFallbackValue(_on);
    repository = _MockGameCollectionRepository();
    remote = _MockRemote();
    sender = _MockSender();
    logger = _MockBgeLogger();
    entries = StreamController<GameCollectionListItem?>.broadcast();
    copies = FakeCopies();
    logged = [];
    when(() => repository.watchCollectionListItem(any()))
        .thenAnswer((_) => entries.stream);
    when(() => repository.watchCopies(any())).thenAnswer((_) => copies.watch());
    when(() => sender.deliver(any(), any()))
        .thenAnswer((_) async => const SyncDelivered());
    answering(() async => (syncQueueId: 'sq', operation: _op));
    entryLeft(yes: true);
    void log(Invocation call) => logged.add(
      '${call.positionalArguments} ${call.namedArguments[#error]} '
      '${call.namedArguments[#context]}',
    );
    when(
      () => logger.warn(
        any(),
        error: any(named: 'error'),
        stackTrace: any(named: 'stackTrace'),
        context: any(named: 'context'),
      ),
    ).thenAnswer(log);
    when(
      () => logger.error(
        any(),
        error: any(named: 'error'),
        stackTrace: any(named: 'stackTrace'),
        context: any(named: 'context'),
      ),
    ).thenAnswer(log);
  });

  tearDown(() {
    unawaited(entries.close());
    unawaited(copies.close());
  });

  Future<void> entry(GameCollectionListItem? item) {
    entries.add(item);
    return pumpEventQueue();
  }

  Future<void> list(List<CollectionCopy> held) {
    copies.add(held);
    return pumpEventQueue();
  }

  /// Lets a watch deliver what it was given before an answer goes on.
  Future<void> delivered() => pumpEventQueue(times: 3);

  /// A bloc that shows [copy] of [item], beside the copy c2.
  Future<CopyBloc> opened({CollectionCopy copy = _c1}) async {
    final bloc = CopyBloc(
      repository: repository,
      remote: remote,
      sender: sender,
      entryId: 'gc_1',
      copyId: copy.id,
      logger: logger,
    );
    addTearDown(bloc.close);
    await entry(item);
    await list([copy, _c2]);
    expect(bloc.state.view, CopyView.ready);
    return bloc;
  }

  Future<void> remove(CopyBloc bloc, {GameRemovalReason? reason}) {
    bloc.add(CopyRemoveConfirmed(removedOn: _on, reason: reason));
    return pumpEventQueue();
  }

  /// The entry and copy of each removal asked for, and what was said of it.
  List<(String, String, PartialDate, GameRemovalReason?)> removals() {
    final captured = verify(
      () => repository.removeCopy(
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
          captured[i + 2] as PartialDate,
          captured[i + 3] as GameRemovalReason?,
        ),
    ];
  }

  void removedNothing() => verifyNever(anyRemoval);

  test(
    'removes the copy, why and when as it was told, and sends that',
    () async {
      final bloc = await opened();
      final states = <CopyState>[];
      final watching = bloc.stream.listen(states.add);
      await remove(bloc, reason: GameRemovalReason.sold);

      expect(removals(), [('gc_1', 'c1', _on, GameRemovalReason.sold)]);
      verify(() => sender.deliver('sq', _op)).called(1);
      expect(
        [for (final state in states) state.action],
        [CopyAction.removing, CopyAction.removed],
      );
      expect(bloc.state.sync, CollectionSync.synced);
      expect(bloc.state.leftCollection, isFalse);
      await watching.cancel();
    },
  );

  test('leaves out a reason nobody gave', () async {
    await remove(await opened());

    expect(removals(), [('gc_1', 'c1', _on, null)]);
  });

  for (final (name, delivery, sync) in [
    (
      'that did not reach the server',
      const SyncNotClaimed(),
      CollectionSync.queued,
    ),
    (
      'that failed',
      SyncFailed(SyncFailure.unreachable, Exception('off')),
      CollectionSync.queued,
    ),
    ('the server refused', SyncParked(Exception('no')), CollectionSync.refused),
  ]) {
    test('$name is removed here, and says so', () async {
      when(() => sender.deliver(any(), any()))
          .thenAnswer((_) async => delivery);
      final bloc = await opened();
      await remove(bloc);

      expect(bloc.state.action, CopyAction.removed);
      expect(bloc.state.sync, sync);
    });
  }

  test('that could not be claimed stays queued', () async {
    when(() => sender.deliver(any(), any()))
        .thenThrow(Exception('bound to 2019-03-02'));
    final bloc = await opened();
    await remove(bloc);

    expect(bloc.state.action, CopyAction.removed);
    expect(bloc.state.sync, CollectionSync.queued);
    expect(logged, hasLength(1));
    expect(logged.single, isNot(contains('2019')));
    expect(logged.single, contains('Exception'));
  });

  group('says whether the game left with the copy,', () {
    test('as it is read once the removal has been sent', () async {
      entryLeft(yes: false);
      final sending = Completer<SyncDelivery>();
      when(() => sender.deliver(any(), any()))
          .thenAnswer((_) => sending.future);
      final bloc = await opened();
      await remove(bloc);
      verifyNever(
        () => repository.getCollectionEntry(
          platformGameId: any(named: 'platformGameId'),
          medium: any(named: 'medium'),
        ),
      );

      sending.complete(const SyncDelivered());
      await pumpEventQueue();

      expect(bloc.state.action, CopyAction.removed);
      expect(bloc.state.leftCollection, isTrue);
    });

    // Another device had added a copy, which the server's answer brings.
    test('which it did not where another copy has arrived, though this device '
        'had none', () async {
      final bloc = await opened();
      await list(const [_c1]);
      await entry(listItem('gc_1', title: 'Wingspan'));
      await remove(bloc);

      expect(bloc.state.leftCollection, isFalse);
    });

    for (final (gone, left) in [(true, true), (false, false)]) {
      test('as the watch last had it where that cannot be read '
          '(${gone ? 'gone' : 'there'})', () async {
        when(
          () => repository.getCollectionEntry(
            platformGameId: any(named: 'platformGameId'),
            medium: any(named: 'medium'),
          ),
        ).thenThrow(Exception('bound to 2019-03-02'));
        final bloc = await opened();
        answering(() async {
          if (gone) entries.add(null);
          await delivered();
          return (syncQueueId: 'sq', operation: _op);
        });
        await remove(bloc);

        expect(bloc.state.action, CopyAction.removed);
        expect(bloc.state.leftCollection, left);
        expect(logged.single, isNot(contains('2019')));
      });
    }
  });

  group('its own copy going', () {
    test('is not shown as gone while it is under way, nor once it has '
        'landed', () async {
      final sending = Completer<SyncDelivery>();
      when(() => sender.deliver(any(), any()))
          .thenAnswer((_) => sending.future);
      entryLeft(yes: false);
      final bloc = await opened();
      await remove(bloc);
      await list(const []);
      await entry(null);
      expect(bloc.state.view, CopyView.ready);
      expect(bloc.state.copy, _c1);
      expect(bloc.state.item, item);

      sending.complete(const SyncDelivered());
      await pumpEventQueue();
      expect(bloc.state.view, CopyView.ready);
    });

    test('shows once the outcome is cleared, as where the page could not '
        'close', () async {
      final bloc = await opened();
      answering(() async {
        copies.add(const [_c2]);
        await delivered();
        return (syncQueueId: 'sq', operation: _op);
      });
      await remove(bloc);
      expect(bloc.state.view, CopyView.ready);

      bloc.add(const CopyActionCleared());
      await pumpEventQueue();

      expect(bloc.state.view, CopyView.gone);
      expect(bloc.state.action, CopyAction.idle);
      expect(bloc.state.sync, isNull);
      expect(bloc.state.copy, _c1);
    });

    test('shows though the watch is late to say it', () async {
      final bloc = await opened();
      await remove(bloc);
      bloc.add(const CopyActionCleared());
      await pumpEventQueue();
      expect(bloc.state.view, CopyView.ready);

      await list(const [_c2]);
      expect(bloc.state.view, CopyView.gone);
    });
  });

  group('removes no other copy, as ids move:', () {
    test('the copy goes by the id it has by then', () async {
      final bloc = await opened(copy: _local);
      when(() => repository.reconciledCopyId('local')).thenReturn('server');
      await list(const [_server, _c2]);
      await remove(bloc);

      expect(removals(), [('gc_1', 'server', _on, null)]);
    });

    test('and its entry', () async {
      final bloc = await opened(copy: _local);
      when(() => repository.reconciledCollectionEntryId('gc_1'))
          .thenReturn('gc_server');
      await entry(null);
      await entry(listItem('gc_server', title: 'Wingspan'));
      await remove(bloc);

      expect(removals().single.$1, 'gc_server');
    });

    // Acknowledged in the moment before, and not heard of yet.
    test('a move the watch has not brought yet is followed', () async {
      final bloc = await opened(copy: _local);
      when(
        () => repository.removeCopy(
          collectionId: any(named: 'collectionId'),
          copyId: 'local',
          removedOn: any(named: 'removedOn'),
          reason: any(named: 'reason'),
        ),
      ).thenAnswer((_) {
        when(() => repository.reconciledCopyId('local')).thenReturn('server');
        throw StateError('not found');
      });
      await remove(bloc, reason: GameRemovalReason.lost);

      expect(removals(), [
        ('gc_1', 'local', _on, GameRemovalReason.lost),
        ('gc_1', 'server', _on, GameRemovalReason.lost),
      ]);
      expect(bloc.state.action, CopyAction.removed);
    });

    // The add made no copy, or another's: the local one stands for nothing.
    test('a copy that went nowhere takes none in its place', () async {
      final bloc = await opened(copy: _local);
      answering(() async {
        // Only another device's copy is left.
        copies.add(const [_c2]);
        await delivered();
        throw StateError('not found');
      });
      await remove(bloc);

      expect(removals(), [('gc_1', 'local', _on, null)]);
      verifyNever(() => sender.deliver(any(), any()));
      // It isn't there, which is what was asked.
      expect(bloc.state.action, CopyAction.removed);
      expect(bloc.state.sync, isNull);
    });
  });

  test('already removed sends nothing, and is removed', () async {
    answering(() async => null);
    final bloc = await opened();
    await remove(bloc);

    verifyNever(() => sender.deliver(any(), any()));
    expect(bloc.state.action, CopyAction.removed);
    expect(bloc.state.sync, isNull);
  });

  test('that could not be written is removeFailed, is logged by its type '
      'alone, and can be tried again', () async {
    answering(() async => throw Exception('bound to 2019-03-02, Sold'));
    final bloc = await opened();
    await remove(bloc, reason: GameRemovalReason.sold);

    expect(bloc.state.action, CopyAction.removeFailed);
    expect(bloc.state.view, CopyView.ready);
    verifyNever(() => sender.deliver(any(), any()));
    expect(logged, hasLength(1));
    expect(logged.single, isNot(anyOf(contains('2019'), contains('Sold'))));
    expect(logged.single, contains('Exception'));

    bloc.add(const CopyActionCleared());
    await pumpEventQueue();
    expect(bloc.state.action, CopyAction.idle);
    answering(() async => (syncQueueId: 'sq', operation: _op));
    await remove(bloc);
    expect(bloc.state.action, CopyAction.removed);
  });

  for (final (name, go) in [
    ('the copy', () => copies.add(const [_c2])),
    ('the entry', () => entries.add(null)),
  ]) {
    test('that could not be written, with $name gone by then, is removed, as '
        'was asked', () async {
      final bloc = await opened();
      answering(() async {
        go();
        await delivered();
        throw StateError('not found');
      });
      entryLeft(yes: false);
      await remove(bloc);

      expect(bloc.state.action, CopyAction.removed);
      expect(bloc.state.sync, isNull);
      expect(bloc.state.leftCollection, isTrue);
    });
  }

  test('that could not be written, with the copy gone just after, shows it '
      'gone', () async {
    final bloc = await opened();
    answering(() async => throw StateError('not found'));
    await remove(bloc);
    expect(bloc.state.action, CopyAction.removeFailed);
    await list(const [_c2]);

    expect(bloc.state.view, CopyView.gone);
  });

  group('removes nothing', () {
    test('of a copy that is gone', () async {
      final bloc = await opened();
      await list(const [_c2]);
      await remove(bloc);

      removedNothing();
      expect(bloc.state.view, CopyView.gone);
      expect(bloc.state.action, CopyAction.idle);
    });

    test('before the copy has been read', () async {
      final bloc = CopyBloc(
        repository: repository,
        remote: remote,
        sender: sender,
        entryId: 'gc_1',
        copyId: 'c1',
        logger: logger,
      );
      addTearDown(bloc.close);
      await remove(bloc);

      removedNothing();
    });

    test('while it is being edited', () async {
      when(
        () => remote.updateCopy(
          any(),
          any(),
          set: any(named: 'set'),
          clear: any(named: 'clear'),
        ),
      ).thenAnswer((_) => Completer<CollectionCopy>().future);
      final bloc = await opened();
      bloc.add(
        const CopyEditSubmitted(
          base: _c1,
          draft: CopyDraft(note: 'New'),
        ),
      );
      await pumpEventQueue();
      expect(bloc.state.action, CopyAction.saving);
      await remove(bloc);

      removedNothing();
    });

    test('more than once', () async {
      final writing = Completer<QueuedCollectionOp?>();
      answering(() => writing.future);
      final bloc = await opened();
      await remove(bloc);
      await remove(bloc);
      writing.complete((syncQueueId: 'sq', operation: _op));
      await pumpEventQueue();
      await remove(bloc);

      expect(removals(), hasLength(1));
      verify(() => sender.deliver(any(), any())).called(1);
    });
  });

  for (final landed in [false, true]) {
    test('an edit ${landed ? 'after it' : 'while it is under way'} sends '
        'nothing', () async {
      final writing = Completer<QueuedCollectionOp?>();
      if (!landed) answering(() => writing.future);
      final bloc = await opened();
      await remove(bloc);
      bloc.add(
        const CopyEditSubmitted(
          base: _c1,
          draft: CopyDraft(note: 'New'),
        ),
      );
      await pumpEventQueue();

      verifyNever(
        () => remote.updateCopy(
          any(),
          any(),
          set: any(named: 'set'),
          clear: any(named: 'clear'),
        ),
      );
      expect(
        bloc.state.action,
        landed ? CopyAction.removed : CopyAction.removing,
      );
      if (!landed) writing.complete(null);
    });
  }

  test('is not cleared while it is under way', () async {
    final writing = Completer<QueuedCollectionOp?>();
    answering(() => writing.future);
    final bloc = await opened();
    await remove(bloc);
    bloc.add(const CopyActionCleared());
    await pumpEventQueue();

    expect(bloc.state.action, CopyAction.removing);
    writing.complete(null);
  });

  test('keeps showing the copy as it changes, still removing', () async {
    final writing = Completer<QueuedCollectionOp?>();
    answering(() => writing.future);
    final bloc = await opened();
    await remove(bloc);
    await list([_c1.copyWith(condition: GameCondition.good), _c2]);

    expect(bloc.state.copy!.condition, GameCondition.good);
    expect(bloc.state.action, CopyAction.removing);
    writing.complete(null);
  });

  test('nothing it prints says when the copy left', () async {
    final bloc = await opened();
    await remove(bloc);

    expect(
      '${CopyRemoveConfirmed(removedOn: _on)} ${bloc.state} $logged',
      isNot(contains('2019')),
    );
  });
}
