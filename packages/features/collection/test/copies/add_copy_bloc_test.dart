import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/src/copies/add_copy_bloc.dart';
import 'package:game_collection/src/sync/collection_sync.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart';

class _MockGameCollectionRepository extends Mock
    implements GameCollectionRepository {}

class _MockSyncOperationSender extends Mock implements SyncOperationSender {}

class _MockBgeLogger extends Mock implements BgeLogger {}

final _draft = CopyDraft(
  acquiredOn: PartialDate.year(1987),
  acquiredFrom: 'A flea market',
  pricePaid: const Money(amount: 4999, currency: 'USD'),
  currentValue: const Money(amount: 12000, currency: 'USD'),
  note: 'Missing the bird feeder',
);

final _op = AddCopyOperation(
  collectionId: 'gc_1',
  clientRequestId: 'key_1',
  draft: _draft,
);

/// Pins the add sheet's bloc (#1134): one copy queued and sent at once, and
/// what a refusal or a failure leaves.
void main() {
  late _MockGameCollectionRepository repository;
  late _MockSyncOperationSender sender;
  late _MockBgeLogger logger;
  late List<String> logged;
  late AddCopyBloc bloc;

  setUpAll(() {
    registerFallbackValue(CopyDraft.empty);
    registerFallbackValue(_op);
  });

  setUp(() {
    repository = _MockGameCollectionRepository();
    sender = _MockSyncOperationSender();
    logger = _MockBgeLogger();
    logged = [];
    String printed(Invocation call) =>
        '${call.positionalArguments} ${call.namedArguments[#error]} '
        '${call.namedArguments[#context]}';
    when(
      () => logger.info(any(), context: any(named: 'context')),
    ).thenAnswer((call) => logged.add(printed(call)));
    when(
      () => logger.warn(
        any(),
        error: any(named: 'error'),
        stackTrace: any(named: 'stackTrace'),
        context: any(named: 'context'),
      ),
    ).thenAnswer((call) => logged.add(printed(call)));
    when(
      () => logger.error(
        any(),
        error: any(named: 'error'),
        stackTrace: any(named: 'stackTrace'),
        context: any(named: 'context'),
      ),
    ).thenAnswer((call) => logged.add(printed(call)));
    when(
      () => repository.addCopy(
        collectionId: any(named: 'collectionId'),
        draft: any(named: 'draft'),
      ),
    ).thenAnswer((_) async => (syncQueueId: 'sq_1', operation: _op));
    when(() => sender.deliver(any(), any()))
        .thenAnswer((_) async => const SyncDelivered());
    bloc = AddCopyBloc(
      repository: repository,
      sender: sender,
      entryId: 'gc_1',
      logger: logger,
    );
    addTearDown(bloc.close);
  });

  Future<void> submit([CopyDraft? draft]) {
    bloc.add(AddCopySubmitted(draft ?? _draft));
    return pumpEventQueue();
  }

  test('queues the copy with what was said about it, and sends it', () async {
    final states = <AddCopyStatus>[];
    final sub = bloc.stream.listen((state) => states.add(state.status));
    addTearDown(sub.cancel);

    await submit();

    verify(() => repository.addCopy(collectionId: 'gc_1', draft: _draft))
        .called(1);
    verify(() => sender.deliver('sq_1', _op)).called(1);
    expect(states, [AddCopyStatus.submitting, AddCopyStatus.added]);
    expect(bloc.state.sync, CollectionSync.synced);
  });

  test('queues an empty draft when nothing was said', () async {
    await submit(CopyDraft.empty);

    verify(() => repository.addCopy(collectionId: 'gc_1')).called(1);
  });

  for (final (name, delivery, sync) in [
    ('offline', const SyncNotClaimed(), CollectionSync.queued),
    (
      'that did not reach the server',
      SyncFailed(SyncFailure.unreachable, StateError('offline')),
      CollectionSync.queued,
    ),
    (
      'the server refused',
      SyncParked(StateError('refused')),
      CollectionSync.refused,
    ),
  ]) {
    test('a send $name is an add all the same', () async {
      when(() => sender.deliver(any(), any()))
          .thenAnswer((_) async => delivery);

      await submit();

      expect(bloc.state.status, AddCopyStatus.added);
      expect(bloc.state.sync, sync);
    });
  }

  test('a send that throws leaves it queued', () async {
    when(() => sender.deliver(any(), any())).thenThrow(
      StateError('INSERT … parameters: A flea market, 4999'),
    );

    await submit();

    expect(bloc.state.status, AddCopyStatus.added);
    expect(bloc.state.sync, CollectionSync.queued);
  });

  test('is queued once, however often it is submitted', () async {
    final sending = Completer<SyncDelivery>();
    when(() => sender.deliver(any(), any())).thenAnswer((_) => sending.future);
    bloc
      ..add(AddCopySubmitted(_draft))
      ..add(AddCopySubmitted(_draft));
    await pumpEventQueue();
    await submit();
    sending.complete(const SyncDelivered());
    await pumpEventQueue();
    // The sheet is still there for a frame after the add.
    await submit();

    verify(
      () => repository.addCopy(
        collectionId: any(named: 'collectionId'),
        draft: any(named: 'draft'),
      ),
    ).called(1);
  });

  test('at the most copies an entry holds is full, says how many it has, and '
      'can be sent again', () async {
    when(
      () => repository.addCopy(
        collectionId: any(named: 'collectionId'),
        draft: any(named: 'draft'),
      ),
    ).thenThrow(const CollectionCopyLimitExceeded(requested: 1, held: 100));

    await submit();
    expect(bloc.state.status, AddCopyStatus.full);
    expect(bloc.state.held, 100);
    verifyNever(() => sender.deliver(any(), any()));

    when(
      () => repository.addCopy(
        collectionId: any(named: 'collectionId'),
        draft: any(named: 'draft'),
      ),
    ).thenAnswer((_) async => (syncQueueId: 'sq_1', operation: _op));
    await submit();
    expect(bloc.state.status, AddCopyStatus.added);
  });

  test('that could not be written is failed, sends nothing, and can be tried '
      'again', () async {
    when(
      () => repository.addCopy(
        collectionId: any(named: 'collectionId'),
        draft: any(named: 'draft'),
      ),
    ).thenThrow(StateError('gone'));

    await submit();
    expect(bloc.state.status, AddCopyStatus.failed);
    verifyNever(() => sender.deliver(any(), any()));

    when(
      () => repository.addCopy(
        collectionId: any(named: 'collectionId'),
        draft: any(named: 'draft'),
      ),
    ).thenAnswer((_) async => (syncQueueId: 'sq_1', operation: _op));
    await submit();
    expect(bloc.state.status, AddCopyStatus.added);
  });

  test('to an entry that is gone is gone, sends nothing, and logs no '
      'failure', () async {
    when(
      () => repository.addCopy(
        collectionId: any(named: 'collectionId'),
        draft: any(named: 'draft'),
      ),
    ).thenThrow(const CollectionEntryNotFound('gc_1'));

    await submit();

    expect(bloc.state.status, AddCopyStatus.gone);
    verifyNever(() => sender.deliver(any(), any()));
  });

  // Another StateError is no word on the entry, such as a session's end.
  test('to a repository that was disposed is failed', () async {
    when(
      () => repository.addCopy(
        collectionId: any(named: 'collectionId'),
        draft: any(named: 'draft'),
      ),
    ).thenThrow(StateError('disposed'));

    await submit();

    expect(bloc.state.status, AddCopyStatus.failed);
  });

  for (final status in [
    AddCopyStatus.full,
    AddCopyStatus.gone,
    AddCopyStatus.failed,
  ]) {
    test('a $status is retired by an edit', () async {
      when(
        () => repository.addCopy(
          collectionId: any(named: 'collectionId'),
          draft: any(named: 'draft'),
        ),
      ).thenThrow(
        switch (status) {
          AddCopyStatus.full => const CollectionCopyLimitExceeded(
            requested: 1,
            held: 100,
          ),
          AddCopyStatus.gone => const CollectionEntryNotFound('gc_1'),
          _ => StateError('disk'),
        },
      );
      await submit();
      expect(bloc.state.status, status);

      bloc.add(const AddCopyEdited());
      await pumpEventQueue();

      expect(bloc.state.status, AddCopyStatus.editing);
    });
  }

  test('an edit changes nothing else', () async {
    bloc.add(const AddCopyEdited());
    await pumpEventQueue();
    expect(bloc.state.status, AddCopyStatus.editing);

    await submit();
    bloc.add(const AddCopyEdited());
    await pumpEventQueue();
    expect(bloc.state.status, AddCopyStatus.added);
  });

  test('nothing it logs or prints says what the owner keeps private', () async {
    // As a failed statement prints the values it was bound to.
    final leak = StateError(
      'INSERT … parameters: A flea market, 4999, 12000, bird feeder, 1987',
    );
    when(
      () => repository.addCopy(
        collectionId: any(named: 'collectionId'),
        draft: any(named: 'draft'),
      ),
    ).thenThrow(leak);
    await submit();
    when(
      () => repository.addCopy(
        collectionId: any(named: 'collectionId'),
        draft: any(named: 'draft'),
      ),
    ).thenAnswer((_) async => (syncQueueId: 'sq_1', operation: _op));
    when(() => sender.deliver(any(), any())).thenThrow(leak);
    await submit();

    expect(logged, hasLength(2));
    final printed = [
      ...logged,
      '${AddCopySubmitted(_draft)}',
      '${bloc.state}',
    ].join('\n');
    for (final secret in ['flea', '4999', '12000', 'bird feeder', '1987']) {
      expect(printed, isNot(contains(secret)));
    }
  });
}
