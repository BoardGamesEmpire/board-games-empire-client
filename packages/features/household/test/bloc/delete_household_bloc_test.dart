import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';
import 'package:ui/ui.dart' show closeWhenSettled;

class MockHouseholdRemote extends Mock implements HouseholdRemoteDataSource {}

class MockHouseholdRepository extends Mock implements HouseholdRepository {}

class MockBgeLogger extends Mock implements BgeLogger {}

final _until = DateTime.utc(2027);

final _deletion = HouseholdDeletion(restorableUntil: _until);

const _gone = HouseholdNotFoundException('gone', statusCode: 404);
const _refused = HouseholdRemotePermanentException('no', statusCode: 403);
const _offline = HouseholdRemoteTransientException('down');

/// What the transport throws for a 2xx whose body is not a JSON object, such
/// as a captive portal's page.
const _unread = HouseholdRemotePermanentException('html', statusCode: 200);

void main() {
  late MockHouseholdRemote remote;
  late MockHouseholdRepository repository;
  late MockBgeLogger logger;
  late List<String> calls;

  setUp(() {
    remote = MockHouseholdRemote();
    repository = MockHouseholdRepository();
    logger = MockBgeLogger();
    calls = [];
    when(() => repository.removeCachedMember(any(), any()))
        .thenAnswer((i) async {
          final [h, u] = i.positionalArguments;
          calls.add('removeCachedMember($h, $u)');
        });
  });

  DeleteHouseholdBloc build() => DeleteHouseholdBloc(
    remote: remote,
    repository: repository,
    onChanged: () async => calls.add('onChanged'),
    logger: logger,
  );

  int refreshes() => calls.where((c) => c == 'onChanged').length;

  const request = DeleteHouseholdRequested('h-1', 'u-me');

  blocTest<DeleteHouseholdBloc, DeleteHouseholdState>(
    'a 200 goes sending, deleting, deleted, and removes your own row',
    setUp: () =>
        when(() => remote.deleteHousehold('h-1'))
            .thenAnswer((_) async => _deletion),
    build: build,
    act: (bloc) => bloc.add(request),
    expect: () => [
      const DeleteHouseholdState(phase: DeletePhase.sending),
      DeleteHouseholdState(
        phase: DeletePhase.deleting,
        restorableUntil: _until,
      ),
      DeleteHouseholdState(phase: DeletePhase.deleted, restorableUntil: _until),
    ],
    verify: (_) {
      expect(calls, ['removeCachedMember(h-1, u-me)', 'onChanged']);
    },
  );

  blocTest<DeleteHouseholdBloc, DeleteHouseholdState>(
    'a 200 with no undo window ends deleted with no restorableUntil',
    setUp: () => when(() => remote.deleteHousehold('h-1')).thenAnswer(
      (_) async => const HouseholdDeletion(restorableUntil: null),
    ),
    build: build,
    act: (bloc) => bloc.add(request),
    expect: () => const [
      DeleteHouseholdState(phase: DeletePhase.sending),
      DeleteHouseholdState(phase: DeletePhase.deleting),
      DeleteHouseholdState(phase: DeletePhase.deleted),
    ],
  );

  test('the page is held from leaving, before the cache write', () async {
    final gate = Completer<void>();
    when(() => remote.deleteHousehold('h-1'))
        .thenAnswer((_) async => _deletion);
    when(() => repository.removeCachedMember(any(), any()))
        .thenAnswer((_) => gate.future);
    final bloc = build();
    addTearDown(bloc.close);

    bloc.add(request);
    await pumpEventQueue();

    expect(bloc.state.phase, DeletePhase.deleting);
    expect(bloc.state.restorableUntil, _until);
    expect(bloc.state.busy, isTrue);
    expect(bloc.state.accepted, isTrue);

    gate.complete();
    await pumpEventQueue();
    expect(bloc.state.phase, DeletePhase.deleted);
    expect(bloc.state.busy, isFalse);
    expect(bloc.state.accepted, isTrue);
  });

  blocTest<DeleteHouseholdBloc, DeleteHouseholdState>(
    'a failed cache write still ends deleted, and refreshes',
    setUp: () {
      when(() => remote.deleteHousehold('h-1'))
          .thenAnswer((_) async => _deletion);
      when(() => repository.removeCachedMember(any(), any()))
          .thenThrow(StateError('disk'));
    },
    build: build,
    act: (bloc) => bloc.add(request),
    expect: () => [
      const DeleteHouseholdState(phase: DeletePhase.sending),
      DeleteHouseholdState(
        phase: DeletePhase.deleting,
        restorableUntil: _until,
      ),
      DeleteHouseholdState(phase: DeletePhase.deleted, restorableUntil: _until),
    ],
    verify: (_) => expect(refreshes(), 1),
  );

  blocTest<DeleteHouseholdBloc, DeleteHouseholdState>(
    'an enveloped 404 is a gone failure, and refreshes',
    setUp: () => when(() => remote.deleteHousehold('h-1')).thenThrow(_gone),
    build: build,
    act: (bloc) => bloc.add(request),
    expect: () => const [
      DeleteHouseholdState(phase: DeletePhase.sending),
      DeleteHouseholdState(
        failure: (result: HouseholdMemberActionResult.gone, error: _gone),
      ),
    ],
    verify: (_) => expect(calls, ['onChanged']),
  );

  blocTest<DeleteHouseholdBloc, DeleteHouseholdState>(
    'a permanent refusal is a refused failure, and refreshes',
    setUp: () => when(() => remote.deleteHousehold('h-1')).thenThrow(_refused),
    build: build,
    act: (bloc) => bloc.add(request),
    expect: () => const [
      DeleteHouseholdState(phase: DeletePhase.sending),
      DeleteHouseholdState(
        failure: (result: HouseholdMemberActionResult.refused, error: _refused),
      ),
    ],
    verify: (_) => expect(calls, ['onChanged']),
  );

  blocTest<DeleteHouseholdBloc, DeleteHouseholdState>(
    'a 2xx whose body could not be read is failed, not refused, and '
    'refreshes',
    setUp: () => when(() => remote.deleteHousehold('h-1')).thenThrow(_unread),
    build: build,
    act: (bloc) => bloc.add(request),
    expect: () => const [
      DeleteHouseholdState(phase: DeletePhase.sending),
      DeleteHouseholdState(
        failure: (result: HouseholdMemberActionResult.failed, error: _unread),
      ),
    ],
    verify: (_) => expect(calls, ['onChanged']),
  );

  blocTest<DeleteHouseholdBloc, DeleteHouseholdState>(
    'a transient failure ends idle with a failed failure and no refresh',
    setUp: () => when(() => remote.deleteHousehold('h-1')).thenThrow(_offline),
    build: build,
    act: (bloc) => bloc.add(request),
    expect: () => const [
      DeleteHouseholdState(phase: DeletePhase.sending),
      DeleteHouseholdState(
        failure: (result: HouseholdMemberActionResult.failed, error: _offline),
      ),
    ],
    verify: (_) => expect(calls, isEmpty),
  );

  blocTest<DeleteHouseholdBloc, DeleteHouseholdState>(
    'any other failure is failed, and refreshes',
    setUp: () =>
        when(() => remote.deleteHousehold('h-1')).thenThrow(StateError('boom')),
    build: build,
    act: (bloc) => bloc.add(request),
    expect: () => [
      const DeleteHouseholdState(phase: DeletePhase.sending),
      isA<DeleteHouseholdState>()
          .having((s) => s.phase, 'phase', DeletePhase.idle)
          .having(
            (s) => s.failure?.result,
            'result',
            HouseholdMemberActionResult.failed,
          )
          .having((s) => s.failure?.error, 'error', isA<StateError>()),
    ],
    verify: (_) => expect(calls, ['onChanged']),
  );

  blocTest<DeleteHouseholdBloc, DeleteHouseholdState>(
    'a retry after a failure sends without the failure, and a 200 ends deleted',
    setUp: () {
      var attempts = 0;
      when(() => remote.deleteHousehold('h-1')).thenAnswer((_) async {
        if (attempts++ == 0) throw _offline;
        return _deletion;
      });
    },
    build: build,
    act: (bloc) async {
      bloc.add(request);
      await pumpEventQueue();
      bloc.add(request);
    },
    expect: () => [
      const DeleteHouseholdState(phase: DeletePhase.sending),
      const DeleteHouseholdState(
        failure: (result: HouseholdMemberActionResult.failed, error: _offline),
      ),
      // The second request's sending carries no failure: the last one
      // described the first request.
      const DeleteHouseholdState(phase: DeletePhase.sending),
      DeleteHouseholdState(
        phase: DeletePhase.deleting,
        restorableUntil: _until,
      ),
      DeleteHouseholdState(phase: DeletePhase.deleted, restorableUntil: _until),
    ],
    verify: (_) {
      verify(() => remote.deleteHousehold('h-1')).called(2);
    },
  );

  test('a second request while sending is dropped', () async {
    final gate = Completer<HouseholdDeletion>();
    when(() => remote.deleteHousehold('h-1')).thenAnswer((_) => gate.future);
    final bloc = build();
    addTearDown(bloc.close);

    bloc
      ..add(request)
      ..add(request);
    await pumpEventQueue();
    gate.complete(_deletion);
    await pumpEventQueue();

    expect(bloc.state.phase, DeletePhase.deleted);
    // A request once deleted is dropped too.
    bloc.add(request);
    await pumpEventQueue();

    verify(() => remote.deleteHousehold('h-1')).called(1);
  });

  blocTest<DeleteHouseholdBloc, DeleteHouseholdState>(
    'dismissing the failure clears it',
    setUp: () => when(() => remote.deleteHousehold('h-1')).thenThrow(_refused),
    build: build,
    act: (bloc) async {
      bloc.add(request);
      await pumpEventQueue();
      bloc.add(const DeleteHouseholdFailureDismissed());
    },
    skip: 2,
    expect: () => const [DeleteHouseholdState()],
  );

  test(
    'an answer after the screen closed is still cached and refreshed',
    () async {
      final gate = Completer<HouseholdDeletion>();
      when(() => remote.deleteHousehold('h-1')).thenAnswer((_) => gate.future);
      final bloc = build();
      addTearDown(bloc.close);

      bloc.add(request);
      await pumpEventQueue();
      expect(bloc.state.phase, DeletePhase.sending);

      // The screen goes while the request is on its way. Its `dispose` hands
      // the bloc to `closeWhenSettled`, which keeps it open until the answer
      // lands (#464).
      final said = <String?>[];
      DeletePhase? phaseAtClose;
      final closing = closeWhenSettled<DeleteHouseholdState>(
        current: bloc.state,
        states: bloc.stream,
        underWay: (state) => state.busy,
        outcomeOf: (state) => state.phase.name,
        say: said.add,
        close: () {
          phaseAtClose = bloc.state.phase;
          return bloc.close();
        },
      );
      await pumpEventQueue();
      expect(bloc.isClosed, isFalse);
      expect(said, isEmpty);

      gate.complete(_deletion);
      await closing;

      expect(calls, ['removeCachedMember(h-1, u-me)', 'onChanged']);
      expect(said, ['deleted']);
      expect(phaseAtClose, DeletePhase.deleted);
      expect(bloc.isClosed, isTrue);
    },
  );

  test('a request counts as requested from the moment it goes until the '
      'screen has gone, so the row never goes back to idle on the way out', () {
    for (final phase in DeletePhase.values) {
      expect(
        DeleteHouseholdState(phase: phase).requested,
        phase != DeletePhase.idle,
        reason: '$phase',
      );
    }
  });
}
