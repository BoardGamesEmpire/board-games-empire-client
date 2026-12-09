import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';

class MockHouseholdRepository extends Mock implements HouseholdRepository {}

class MockSyncOperationSender extends Mock implements SyncOperationSender {}

Household _household({String id = 'hh_local', bool localOnly = true}) =>
    Household(
      id: id,
      name: 'HQ',
      isDirty: localOnly,
      isLocalOnly: localOnly,
      createdAt: DateTime.utc(2024, 1, 15),
      updatedAt: DateTime.utc(2024, 1, 15),
    );

/// What the repository hands back for a create: the optimistic row, the
/// entry it queued, and the op as queued.
typedef _Draft = ({
  Household household,
  String syncQueueId,
  CreateHouseholdOperation operation,
});

_Draft _draft() => (
  household: _household(),
  syncQueueId: 'q1',
  operation: const CreateHouseholdOperation(localId: 'hh_local', name: 'HQ'),
);

/// The op the bloc hands the sender, as the queue entry it names carries it.
CreateHouseholdOperation _sentOp(
  MockSyncOperationSender sender, {
  String entryId = 'q1',
}) =>
    verify(() => sender.deliver(entryId, captureAny())).captured.single
        as CreateHouseholdOperation;

void main() {
  late MockHouseholdRepository repo;
  late MockSyncOperationSender sender;

  setUpAll(() {
    registerFallbackValue(
      const CreateHouseholdOperation(localId: 'x', name: 'x'),
    );
  });

  setUp(() {
    repo = MockHouseholdRepository();
    sender = MockSyncOperationSender();

    when(
      () => repo.create(
        name: any(named: 'name'),
        description: any(named: 'description'),
        reach: any(named: 'reach'),
      ),
    ).thenAnswer((_) async => _draft());

    // The common case: the sender delivers it, and the row moves onto the
    // server's id.
    when(() => sender.deliver(any(), any()))
        .thenAnswer((_) async => const SyncDelivered(householdId: 'hh_server'));
  });

  CreateHouseholdBloc build() =>
      CreateHouseholdBloc(repository: repo, sender: sender);

  void stubDelivery(SyncDelivery delivery) {
    when(() => sender.deliver(any(), any())).thenAnswer((_) async => delivery);
  }

  group('CreateHouseholdBloc', () {
    group('CreateHouseholdFailureCleared', () {
      blocTest<CreateHouseholdBloc, CreateHouseholdState>(
        'retires a spent failure so its banner stops rendering',
        build: build,
        seed: () => const CreateHouseholdFailure(),
        act: (bloc) => bloc.add(const CreateHouseholdFailureCleared()),
        expect: () => [isA<CreateHouseholdInitial>()],
      );

      blocTest<CreateHouseholdBloc, CreateHouseholdState>(
        'is inert while a submit is in flight — an edit must not wipe it',
        build: build,
        seed: () => const CreateHouseholdSubmitting(),
        act: (bloc) => bloc.add(const CreateHouseholdFailureCleared()),
        expect: () => const <CreateHouseholdState>[],
      );
    });

    blocTest<CreateHouseholdBloc, CreateHouseholdState>(
      'a delivered create -> Submitting then Success(synced) under '
      'the canonical id',
      build: build,
      act: (bloc) => bloc.add(const CreateHouseholdSubmitted(name: 'HQ')),
      expect: () => [
        isA<CreateHouseholdSubmitting>(),
        isA<CreateHouseholdSuccess>()
            .having((s) => s.householdId, 'householdId', 'hh_server')
            .having((s) => s.sync, 'sync', CreateHouseholdSync.synced),
      ],
      verify: (_) => expect(_sentOp(sender).localId, 'hh_local'),
    );

    // Every outcome short of a delivery leaves the household written and
    // queued, so the create succeeded locally and only `sync` says
    // otherwise. A refusal says so apart: no later sync will send it, so the
    // user is told where to retry or discard it (#190).
    for (final (name, delivery) in <(String, SyncDelivery)>[
      ('held by another sender', const SyncNotClaimed()),
      ('parked', SyncParked(Exception('rejected'))),
      (
        'handed back',
        SyncFailed(SyncFailure.unreachable, Exception('offline')),
      ),
      ('counted', SyncFailed(SyncFailure.serverError, Exception('503'))),
      (
        'a client fault',
        SyncFailed(SyncFailure.invalidOp, ArgumentError('clientRequestId')),
      ),
    ]) {
      blocTest<CreateHouseholdBloc, CreateHouseholdState>(
        '$name -> Success, queued or refused, under the local id',
        setUp: () => stubDelivery(delivery),
        build: build,
        act: (bloc) => bloc.add(const CreateHouseholdSubmitted(name: 'HQ')),
        expect: () => [
          isA<CreateHouseholdSubmitting>(),
          isA<CreateHouseholdSuccess>()
              .having((s) => s.householdId, 'householdId', 'hh_local')
              .having(
                (s) => s.sync,
                'sync',
                delivery is SyncParked
                    ? CreateHouseholdSync.refused
                    : CreateHouseholdSync.queued,
              ),
        ],
      );
    }

    // The claim is the one thing the sender lets throw (a queue disposed with
    // its session). The household is written and queued all the same, so it
    // must not strand the bloc in Submitting, where the screen would show the
    // submit under way for good.
    blocTest<CreateHouseholdBloc, CreateHouseholdState>(
      'a delivery that throws -> Success(queued), not stuck in '
      'Submitting',
      setUp: () {
        when(() => sender.deliver(any(), any()))
            .thenThrow(StateError('disposed'));
      },
      build: build,
      act: (bloc) => bloc.add(const CreateHouseholdSubmitted(name: 'HQ')),
      expect: () => [
        isA<CreateHouseholdSubmitting>(),
        isA<CreateHouseholdSuccess>()
            .having((s) => s.householdId, 'householdId', 'hh_local')
            .having((s) => s.sync, 'sync', CreateHouseholdSync.queued),
      ],
    );

    blocTest<CreateHouseholdBloc, CreateHouseholdState>(
      'local create failure -> Submitting then Failure, nothing delivered',
      setUp: () {
        when(
          () => repo.create(
            name: any(named: 'name'),
            description: any(named: 'description'),
            reach: any(named: 'reach'),
          ),
        ).thenThrow(StateError('db is down'));
      },
      build: build,
      act: (bloc) => bloc.add(const CreateHouseholdSubmitted(name: 'HQ')),
      expect: () => [
        isA<CreateHouseholdSubmitting>(),
        isA<CreateHouseholdFailure>(),
      ],
      verify: (_) => verifyNever(() => sender.deliver(any(), any())),
    );

    // The op goes out as the repository queued it, under the entry it
    // names: the fields a drain would send on a retry, including the ones
    // the row has no column for, and the same key, the optimistic row's id,
    // so a lost response here can't become a second household (#131).
    late _Draft queued;
    blocTest<CreateHouseholdBloc, CreateHouseholdState>(
      'sends the op the repository queued, under the entry it names, '
      'whatever was submitted',
      setUp: () {
        queued = (
          household: _household(id: 'hh_local_7f3k'),
          syncQueueId: 'q7',
          operation: const CreateHouseholdOperation(
            localId: 'hh_local_7f3k',
            name: 'HQ',
            description: 'Fridays',
            reach: Reach.friends,
          ),
        );
        when(
          () => repo.create(
            name: any(named: 'name'),
            description: any(named: 'description'),
            reach: any(named: 'reach'),
          ),
        ).thenAnswer((_) async => queued);
      },
      build: build,
      act: (bloc) => bloc.add(
        const CreateHouseholdSubmitted(
          name: '  HQ  ',
          description: ' Fridays ',
        ),
      ),
      verify: (_) {
        // The repository takes the raw values (it does the trimming)...
        verify(
          () => repo.create(
            name: '  HQ  ',
            description: ' Fridays ',
            reach: Reach.private,
          ),
        ).called(1);
        // ...and what goes out is its op, not one rebuilt from either.
        expect(_sentOp(sender, entryId: 'q7'), same(queued.operation));
      },
    );

    // #123: the reach chosen on the form reaches the repository, which puts
    // it on the queued create.
    blocTest<CreateHouseholdBloc, CreateHouseholdState>(
      'passes the reach to create',
      build: build,
      act: (bloc) => bloc.add(
        const CreateHouseholdSubmitted(name: 'HQ', reach: Reach.friends),
      ),
      verify: (_) => verify(
        () => repo.create(name: 'HQ', reach: Reach.friends),
      ).called(1),
    );

    test('a submit names Members only unless it says otherwise', () {
      expect(const CreateHouseholdSubmitted(name: 'HQ').reach, Reach.private);
      expect(
        const CreateHouseholdSubmitted(name: 'HQ'),
        isNot(const CreateHouseholdSubmitted(name: 'HQ', reach: Reach.friends)),
      );
    });

    // #132: the bloc drops a submit while one is in flight (#196 made it
    // `droppable()`). The disabled submit button is a *different* defense
    // living in the form; this covers the bloc's own, which is what protects
    // the keyboard "done" path and any future caller that dispatches the
    // event directly.
    blocTest<CreateHouseholdBloc, CreateHouseholdState>(
      'a second submit in the same turn as the first is dropped: one '
      'Submitting, one local write, one delivery',
      build: build,
      act: (bloc) {
        // Both arrive in the same turn: the second is delivered while the
        // first's handler is still running, so it is dropped.
        bloc
          ..add(const CreateHouseholdSubmitted(name: 'HQ'))
          ..add(const CreateHouseholdSubmitted(name: 'HQ'));
      },
      expect: () => [
        isA<CreateHouseholdSubmitting>(),
        isA<CreateHouseholdSuccess>()
            .having((s) => s.householdId, 'householdId', 'hh_server')
            .having((s) => s.sync, 'sync', CreateHouseholdSync.synced),
      ],
      verify: (_) {
        verify(() => repo.create(name: 'HQ', reach: Reach.private)).called(1);
        verify(() => sender.deliver(any(), any())).called(1);
      },
    );

    // #132: the drop must not latch. Once a submit has failed, nothing is in
    // flight, so the user's retry has to be accepted — the screen keeps the
    // form mounted precisely so they can retry.
    blocTest<CreateHouseholdBloc, CreateHouseholdState>(
      'a retry after a local failure is accepted (the drop does not latch)',
      setUp: () {
        var attempt = 0;
        when(
          () => repo.create(
            name: any(named: 'name'),
            description: any(named: 'description'),
            reach: any(named: 'reach'),
          ),
        ).thenAnswer((_) async {
          attempt++;
          if (attempt == 1) throw StateError('db is down');
          return _draft();
        });
      },
      build: build,
      act: (bloc) async {
        bloc.add(const CreateHouseholdSubmitted(name: 'HQ'));
        // Wait for the terminal failure rather than a bare delay, so the
        // second submit is provably not a re-entrant one.
        await bloc.stream.firstWhere((s) => s is CreateHouseholdFailure);
        bloc.add(const CreateHouseholdSubmitted(name: 'HQ'));
      },
      expect: () => [
        isA<CreateHouseholdSubmitting>(),
        isA<CreateHouseholdFailure>(),
        isA<CreateHouseholdSubmitting>(),
        isA<CreateHouseholdSuccess>()
            .having((s) => s.householdId, 'householdId', 'hh_server')
            .having((s) => s.sync, 'sync', CreateHouseholdSync.synced),
      ],
      verify: (_) {
        verify(() => repo.create(name: 'HQ', reach: Reach.private)).called(2);
      },
    );

    // The second submit arrives while the first's local write is still
    // held, not in the same turn as the first.
    late Completer<_Draft> heldCreate;
    blocTest<CreateHouseholdBloc, CreateHouseholdState>(
      'a second submit sent after the first reaches Submitting is dropped',
      build: () {
        heldCreate = Completer<_Draft>();
        when(
          () => repo.create(
            name: any(named: 'name'),
            description: any(named: 'description'),
            reach: any(named: 'reach'),
          ),
        ).thenAnswer((_) => heldCreate.future);
        return build();
      },
      act: (bloc) async {
        bloc.add(const CreateHouseholdSubmitted(name: 'HQ'));
        await bloc.stream.firstWhere((s) => s is CreateHouseholdSubmitting);
        bloc.add(const CreateHouseholdSubmitted(name: 'HQ'));
        await pumpEventQueue();
        heldCreate.complete(_draft());
        await pumpEventQueue();
      },
      expect: () => [
        isA<CreateHouseholdSubmitting>(),
        isA<CreateHouseholdSuccess>()
            .having((s) => s.householdId, 'householdId', 'hh_server')
            .having((s) => s.sync, 'sync', CreateHouseholdSync.synced),
      ],
      verify: (_) {
        verify(() => repo.create(name: 'HQ', reach: Reach.private)).called(1);
        verify(() => sender.deliver(any(), any())).called(1);
      },
    );
  });
}
