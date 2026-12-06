import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invites/invites.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

import '../support/fake_party_invite_remote.dart';

const _household = HouseholdInviteContext(
  householdId: 'hh_9',
  householdName: 'Sunday Crew',
  role: HouseholdRole.householdMember,
);

const _event = EventInviteContext(
  eventId: 'e1',
  eventTitle: 'Game night',
  role: EventRole.participant,
);

/// An invite the viewer, `u_me`, sent into [context]: the household Sunday
/// Crew unless told otherwise.
PartyInvite _sent(
  String id, {
  HouseholdInviteStatus status = HouseholdInviteStatus.pending,
  InviteContext context = _household,
}) => partyInvite(
  id,
  status: status,
  context: context,
  inviterId: 'u_me',
  inviteeName: 'Invitee $id',
);

/// Lets every pending microtask and zero-delay timer run.
Future<void> _settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late FakePartyInviteRemote remote;

  setUp(() => remote = FakePartyInviteRemote());

  SentInvitesBloc build({
    int pageSize = 25,
    SentInviteFilter initialFilter = SentInviteFilter.openAndExpired,
  }) => SentInvitesBloc(
    remote: remote,
    pageSize: pageSize,
    initialFilter: initialFilter,
  );

  SentInvitesReady ready(SentInvitesBloc bloc) =>
      bloc.state as SentInvitesReady;

  void listing(List<PartyInvite> rows) =>
      remote.onFetchSent = (_, _, _) async => pageOf(rows);

  List<String> withdraws() =>
      remote.calls.where((c) => c.startsWith('withdraw')).toList();

  blocTest<SentInvitesBloc, SentInvitesState>(
    'loads open and expired invites',
    setUp: () => listing([_sent('i_1')]),
    build: build,
    act: (bloc) => bloc.add(const SentInvitesLoadRequested()),
    expect: () => [
      const SentInvitesLoading(),
      SentInvitesReady(
        invites: [_sent('i_1')],
        filter: SentInviteFilter.openAndExpired,
        hasMore: false,
        loadingMore: false,
      ),
    ],
    verify: (_) => expect(remote.calls, ['fetchSent(null, 1, 25)']),
  );

  blocTest<SentInvitesBloc, SentInvitesState>(
    'starts on declined when asked (#475)',
    setUp: () =>
        listing([_sent('i_1', status: HouseholdInviteStatus.declined)]),
    build: () => build(initialFilter: SentInviteFilter.declined),
    act: (bloc) => bloc.add(const SentInvitesLoadRequested()),
    expect: () => [
      const SentInvitesLoading(filter: SentInviteFilter.declined),
      isA<SentInvitesReady>().having(
        (s) => s.filter,
        'filter',
        SentInviteFilter.declined,
      ),
    ],
    verify: (bloc) {
      expect(bloc.filter, SentInviteFilter.declined);
      expect(remote.calls, ['fetchSent(declined, 1, 25)']);
    },
  );

  test('starts its spinner on the filter it was asked for', () {
    final bloc = build(initialFilter: SentInviteFilter.declined);
    addTearDown(bloc.close);

    expect(
      bloc.state,
      const SentInvitesLoading(filter: SentInviteFilter.declined),
    );
    expect(bloc.filter, SentInviteFilter.declined);
  });

  blocTest<SentInvitesBloc, SentInvitesState>(
    'a filter asks for its status',
    setUp: () => listing([_sent('i_1', status: HouseholdInviteStatus.revoked)]),
    build: build,
    act: (bloc) =>
        bloc.add(const SentInvitesFilterChanged(SentInviteFilter.revoked)),
    expect: () => [
      const SentInvitesLoading(filter: SentInviteFilter.revoked),
      isA<SentInvitesReady>().having(
        (s) => s.filter,
        'filter',
        SentInviteFilter.revoked,
      ),
    ],
    verify: (bloc) {
      expect(remote.calls, ['fetchSent(revoked, 1, 25)']);
      expect(bloc.filter, SentInviteFilter.revoked);
    },
  );

  test('a filter changed before the first read answers shows only the new '
      "filter's rows", () async {
    final first = Completer<PaginatedResult<PartyInvite>>();
    remote.onFetchSent = (status, _, _) => status == null
        ? first.future
        : Future.value(
            pageOf([_sent('i_2', status: HouseholdInviteStatus.revoked)]),
          );
    final bloc = build()..add(const SentInvitesLoadRequested());
    addTearDown(bloc.close);
    final states = <SentInvitesState>[];
    bloc.stream.listen(states.add);
    await _settle();
    bloc.add(const SentInvitesFilterChanged(SentInviteFilter.revoked));
    await _settle();
    // The first filter's read answers last, with a row of its own.
    first.complete(pageOf([_sent('i_1')]));
    await _settle();

    final last = states.whereType<SentInvitesReady>().last;
    expect(bloc.state, last);
    expect(last.invites.map((i) => i.id), ['i_2']);
    expect(last.filter, SentInviteFilter.revoked);
    expect(
      states
          .whereType<SentInvitesReady>()
          .expand((s) => s.invites)
          .map((i) => i.id),
      isNot(contains('i_1')),
    );
  });

  test(
    'a filter changed over loaded rows starts over from the spinner',
    () async {
      final revoked = Completer<PaginatedResult<PartyInvite>>();
      remote.onFetchSent = (status, _, _) => status == null
          ? Future.value(pageOf([_sent('i_1')]))
          : revoked.future;
      final bloc = build()..add(const SentInvitesLoadRequested());
      addTearDown(bloc.close);
      await _settle();
      expect(ready(bloc).invites.map((i) => i.id), ['i_1']);

      bloc.add(const SentInvitesFilterChanged(SentInviteFilter.revoked));
      await _settle();
      expect(
        bloc.state,
        const SentInvitesLoading(filter: SentInviteFilter.revoked),
      );

      revoked.complete(
        pageOf([_sent('i_2', status: HouseholdInviteStatus.revoked)]),
      );
      await _settle();
      expect(ready(bloc).invites.map((i) => i.id), ['i_2']);
      expect(ready(bloc).filter, SentInviteFilter.revoked);
    },
  );

  test('a read that fails is retryable', () async {
    remote.onFetchSent = (_, _, _) async => throw offline();
    final bloc = build()..add(const SentInvitesLoadRequested());
    addTearDown(bloc.close);
    await _settle();
    expect(bloc.state, const SentInvitesFailed());

    listing([_sent('i_1')]);
    bloc.add(const SentInvitesLoadRequested());
    await _settle();
    expect(ready(bloc).invites.map((i) => i.id), ['i_1']);
  });

  test('a refused read is failed too', () async {
    remote.onFetchSent = (_, _, _) async => throw refused(403);
    final bloc = build()..add(const SentInvitesLoadRequested());
    addTearDown(bloc.close);
    await _settle();
    expect(bloc.state, const SentInvitesFailed());
  });

  Future<SentInvitesBloc> loaded(SentInviteFilter filter) async {
    listing([_sent('i_1'), _sent('i_2')]);
    final bloc = build();
    addTearDown(bloc.close);
    if (filter == SentInviteFilter.openAndExpired) {
      bloc.add(const SentInvitesLoadRequested());
    } else {
      bloc.add(SentInvitesFilterChanged(filter));
    }
    await _settle();
    return bloc;
  }

  for (final filter in [
    SentInviteFilter.openAndExpired,
    SentInviteFilter.pending,
  ]) {
    test(
      filter == SentInviteFilter.pending
          ? 'withdrawing under the pending filter drops the row'
          : 'withdrawing drops the row',
      () async {
        remote.onWithdraw = (id) async =>
            _sent(id, status: HouseholdInviteStatus.withdrawn);
        final bloc = await loaded(filter);
        final before = remote.calls.length;

        bloc.add(const SentInvitesWithdrawRequested('i_1'));
        await _settle();

        expect(ready(bloc).invites.map((i) => i.id), ['i_2']);
        expect(ready(bloc).outcome?.result, InviteAnswerResult.done);
        expect(ready(bloc).busy, isEmpty);
        expect(remote.calls.skip(before), ['withdraw(i_1)']);
      },
    );
  }

  test('withdrawing an event invite sends its context and takes its row out '
      'of Open and expired', () async {
    listing([_sent('i_1', context: _event), _sent('i_2')]);
    remote.onWithdraw = (id) async => _sent(
      id,
      status: HouseholdInviteStatus.withdrawn,
      context: _event,
    );
    final bloc = build()..add(const SentInvitesLoadRequested());
    addTearDown(bloc.close);
    await _settle();

    bloc.add(const SentInvitesWithdrawRequested('i_1'));
    await _settle();

    // The server is told the row's own context: its answer names none.
    expect(withdraws(), ['withdraw(i_1)']);
    expect(remote.contexts, [_event]);
    // Withdrawn is no longer open, so the row leaves Open and expired.
    expect(ready(bloc).invites.map((i) => i.id), ['i_2']);
    expect(ready(bloc).outcome?.result, InviteAnswerResult.done);
    expect(ready(bloc).busy, isEmpty);
  });

  test('a double tap withdraws once', () async {
    final answer = Completer<PartyInvite>();
    remote.onWithdraw = (_) => answer.future;
    final bloc = await loaded(SentInviteFilter.openAndExpired);

    bloc
      ..add(const SentInvitesWithdrawRequested('i_1'))
      ..add(const SentInvitesWithdrawRequested('i_1'));
    await _settle();
    expect(ready(bloc).busy, {'i_1'});
    answer.complete(_sent('i_1', status: HouseholdInviteStatus.withdrawn));
    await _settle();

    expect(withdraws(), hasLength(1));
  });

  test('an expired row is not withdrawn', () async {
    listing([_sent('i_1', status: HouseholdInviteStatus.expired)]);
    final bloc = build()..add(const SentInvitesLoadRequested());
    addTearDown(bloc.close);
    await _settle();

    bloc.add(const SentInvitesWithdrawRequested('i_1'));
    await _settle();

    expect(withdraws(), isEmpty);
    expect(ready(bloc).outcome, isNull);
  });

  test('a row no longer listed is not withdrawn', () async {
    final bloc = await loaded(SentInviteFilter.openAndExpired);

    bloc.add(const SentInvitesWithdrawRequested('i_gone'));
    await _settle();

    expect(withdraws(), isEmpty);
  });

  test('a 410 keeps the refusal on the outcome and reads the list '
      'again', () async {
    var reads = 0;
    remote
      ..onFetchSent = ((_, _, _) async => pageOf([
        if (++reads == 1)
          _sent('i_1')
        else
          _sent('i_1', status: HouseholdInviteStatus.expired),
      ]))
      ..onWithdraw = (_) async => throw refused(410);
    final bloc = build()..add(const SentInvitesLoadRequested());
    addTearDown(bloc.close);
    await _settle();

    bloc.add(const SentInvitesWithdrawRequested('i_1'));
    await _settle();

    expect(ready(bloc).outcome?.result, InviteAnswerResult.refused);
    expect(
      (ready(bloc).outcome!.error! as InviteRefusedException).statusCode,
      410,
    );
    expect(remote.calls.where((c) => c == 'fetchSent(null, 1, 25)'), [
      'fetchSent(null, 1, 25)',
      'fetchSent(null, 1, 25)',
    ]);
    expect(ready(bloc).invites.single.status, HouseholdInviteStatus.expired);
  });

  test("changing the filter retires the last withdraw's outcome", () async {
    var reads = 0;
    remote
      ..onFetchSent = ((status, _, _) async => pageOf([
        if (status != null)
          _sent('i_2')
        else if (++reads == 1)
          _sent('i_1')
        else
          _sent('i_1', status: HouseholdInviteStatus.expired),
      ]))
      ..onWithdraw = (_) async => throw refused(410);
    final bloc = build()..add(const SentInvitesLoadRequested());
    addTearDown(bloc.close);
    await _settle();
    bloc.add(const SentInvitesWithdrawRequested('i_1'));
    await _settle();
    expect(ready(bloc).outcome?.result, InviteAnswerResult.refused);

    final states = <SentInvitesState>[];
    bloc.stream.listen(states.add);
    bloc.add(const SentInvitesFilterChanged(SentInviteFilter.pending));
    await _settle();

    expect(states, [
      const SentInvitesLoading(filter: SentInviteFilter.pending),
      SentInvitesReady(
        invites: [_sent('i_2')],
        filter: SentInviteFilter.pending,
        hasMore: false,
        loadingMore: false,
      ),
    ]);
  });

  test('a withdraw that answers after a reload settles against the reloaded '
      'rows', () async {
    final answer = Completer<PartyInvite>();
    listing([_sent('i_1')]);
    remote.onWithdraw = (_) => answer.future;
    final bloc = build()..add(const SentInvitesLoadRequested());
    addTearDown(bloc.close);
    await _settle();

    bloc.add(const SentInvitesWithdrawRequested('i_1'));
    await _settle();
    listing([_sent('i_1'), _sent('i_3')]);
    bloc.add(const SentInvitesLoadRequested());
    await _settle();
    expect(ready(bloc).invites.map((i) => i.id), ['i_1', 'i_3']);

    answer.complete(_sent('i_1', status: HouseholdInviteStatus.withdrawn));
    await _settle();

    expect(ready(bloc).invites.map((i) => i.id), ['i_3']);
  });

  test('a withdraw that spans a filter change reads the new filter again, '
      'which the server may have answered before the withdraw', () async {
    final answer = Completer<PartyInvite>();
    var withdrawn = false;
    remote
      ..onFetchSent = ((status, _, _) async => pageOf([
        if (status == null && !withdrawn) _sent('i_1'),
        if (status == HouseholdInviteStatus.withdrawn && withdrawn)
          _sent('i_1', status: HouseholdInviteStatus.withdrawn),
      ]))
      ..onWithdraw = (_) => answer.future;
    final bloc = build()..add(const SentInvitesLoadRequested());
    addTearDown(bloc.close);
    await _settle();

    bloc.add(const SentInvitesWithdrawRequested('i_1'));
    await _settle();
    bloc.add(const SentInvitesFilterChanged(SentInviteFilter.withdrawn));
    await _settle();
    expect(ready(bloc).invites, isEmpty);

    withdrawn = true;
    answer.complete(_sent('i_1', status: HouseholdInviteStatus.withdrawn));
    await _settle();

    expect(remote.calls.last, 'fetchSent(withdrawn, 1, 25)');
    expect(ready(bloc).invites.map((i) => i.id), ['i_1']);
  });

  test('a withdraw that fails after a filter change still says so', () async {
    final answer = Completer<PartyInvite>();
    listing([_sent('i_1')]);
    remote.onWithdraw = (_) => answer.future;
    final bloc = build()..add(const SentInvitesLoadRequested());
    addTearDown(bloc.close);
    await _settle();

    bloc.add(const SentInvitesWithdrawRequested('i_1'));
    await _settle();
    bloc.add(const SentInvitesFilterChanged(SentInviteFilter.pending));
    await _settle();
    expect(ready(bloc).outcome, isNull);
    final reads = remote.calls.length;

    answer.completeError(offline());
    await _settle();

    // Nothing was written, so the new filter's rows stand.
    expect(remote.calls.length, reads);
    expect(ready(bloc).outcome?.result, InviteAnswerResult.failed);
  });

  test('a failure keeps the row', () async {
    remote.onWithdraw = (_) async => throw offline();
    final bloc = await loaded(SentInviteFilter.openAndExpired);
    final before = remote.calls.length;

    bloc.add(const SentInvitesWithdrawRequested('i_1'));
    await _settle();

    expect(ready(bloc).invites.map((i) => i.id), ['i_1', 'i_2']);
    expect(ready(bloc).outcome?.result, InviteAnswerResult.failed);
    expect(remote.calls.skip(before), ['withdraw(i_1)']);
  });

  test('dismissing the outcome clears it', () async {
    remote.onWithdraw = (_) async => throw offline();
    final bloc = await loaded(SentInviteFilter.openAndExpired);
    bloc.add(const SentInvitesWithdrawRequested('i_1'));
    await _settle();
    expect(ready(bloc).outcome, isNotNull);

    bloc.add(const SentInvitesOutcomeDismissed());
    await _settle();

    expect(ready(bloc).outcome, isNull);
  });

  test('more appends the next page', () async {
    remote.onFetchSent = (_, page, limit) async => pageOf(
      [_sent('i_$page')],
      page: page,
      limit: limit,
      hasMore: page == 1,
    );
    final bloc = build(pageSize: 1)..add(const SentInvitesLoadRequested());
    addTearDown(bloc.close);
    await _settle();
    expect(ready(bloc).hasMore, isTrue);

    bloc.add(const SentInvitesMoreRequested());
    await _settle();

    expect(remote.calls.last, 'fetchSent(null, 2, 1)');
    expect(ready(bloc).invites.map((i) => i.id), ['i_1', 'i_2']);
    expect(ready(bloc).hasMore, isFalse);
  });

  for (final withdrawFirst in [true, false]) {
    test('a row withdrawn while More is out reads the list again, so the page '
        'cannot skip a row (the withdraw answers '
        '${withdrawFirst ? 'first' : 'last'})', () async {
      // The server holds a, b, c, d. Withdrawing a before the server reads
      // page 2 moves c onto page 1, so page 2 is d alone.
      final more = Completer<PaginatedResult<PartyInvite>>();
      final withdraw = Completer<PartyInvite>();
      var reads = 0;
      remote
        ..onFetchSent = ((_, page, limit) => switch (++reads) {
          1 => Future.value(
            pageOf([_sent('i_a'), _sent('i_b')], limit: limit, hasMore: true),
          ),
          2 => more.future,
          _ => Future.value(
            pageOf([_sent('i_b'), _sent('i_c')], limit: limit, hasMore: true),
          ),
        })
        ..onWithdraw = (_) => withdraw.future;
      final bloc = build(pageSize: 2)..add(const SentInvitesLoadRequested());
      addTearDown(bloc.close);
      await _settle();
      bloc.add(const SentInvitesMoreRequested());
      await _settle();
      bloc.add(const SentInvitesWithdrawRequested('i_a'));
      await _settle();

      final withdrawn = _sent('i_a', status: HouseholdInviteStatus.withdrawn);
      final page2 = pageOf([_sent('i_d')], page: 2, limit: 2);
      if (withdrawFirst) {
        withdraw.complete(withdrawn);
        await _settle();
        more.complete(page2);
      } else {
        more.complete(page2);
        await _settle();
        withdraw.complete(withdrawn);
      }
      await _settle();

      expect(remote.calls.last, 'fetchSent(null, 1, 2)');
      expect(ready(bloc).invites.map((i) => i.id), ['i_b', 'i_c']);
      expect(ready(bloc).hasMore, isTrue);
    });
  }
}
