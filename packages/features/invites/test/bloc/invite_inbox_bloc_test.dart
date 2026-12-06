import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invites/invites.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

import '../support/fake_party_invite_remote.dart';

PartyInvite _received(
  String id, {
  HouseholdInviteStatus status = HouseholdInviteStatus.pending,
}) => householdInvite(id, status: status);

Future<void> _settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late FakePartyInviteRemote remote;
  late List<InviteAcceptance> accepted;

  setUp(() {
    remote = FakePartyInviteRemote();
    accepted = [];
  });

  InviteInboxBloc build({int pageSize = 25}) => InviteInboxBloc(
    remote: remote,
    onAccepted: (acceptance) async => accepted.add(acceptance),
    pageSize: pageSize,
  );

  InviteInboxReady ready(InviteInboxBloc bloc) =>
      bloc.state as InviteInboxReady;

  void listing(List<PartyInvite> rows) => remote.listing(rows);

  blocTest<InviteInboxBloc, InviteInboxState>(
    'loads the invites sent to you, each naming what it is to',
    setUp: () => listing([_received('i_1'), eventInvite('i_2')]),
    build: build,
    act: (bloc) => bloc.add(const InviteInboxLoadRequested()),
    expect: () => [
      const InviteInboxLoading(),
      InviteInboxReady(
        invites: [_received('i_1'), eventInvite('i_2')],
        hasMore: false,
        loadingMore: false,
      ),
    ],
    verify: (_) {
      expect(remote.calls, ['fetchInbox(1, 25)']);
    },
  );

  blocTest<InviteInboxBloc, InviteInboxState>(
    'a failed read can be tried again',
    setUp: () => remote.onFetchInbox = (_, _) async => throw offline(),
    build: build,
    act: (bloc) async {
      bloc.add(const InviteInboxLoadRequested());
      await _settle();
      listing(const []);
      bloc.add(const InviteInboxLoadRequested());
    },
    expect: () => [
      const InviteInboxLoading(),
      const InviteInboxFailed(),
      const InviteInboxLoading(),
      const InviteInboxReady(invites: [], hasMore: false, loadingMore: false),
    ],
  );

  group('accept', () {
    test('joins, removes the row, and reports the household joined', () async {
      listing([_received('i_1'), _received('i_2')]);
      remote.onAccept = (id) async => acceptanceOf(_received(id));
      final bloc = build()..add(const InviteInboxLoadRequested());
      addTearDown(bloc.close);
      await _settle();

      bloc.add(const InviteInboxAnswerRequested(InviteAnswer.accept, 'i_1'));
      await _settle();

      expect(remote.calls.last, 'accept(i_1)');
      expect(ready(bloc).invites, [_received('i_2')]);
      final joined = acceptanceOf(_received('i_1'));
      expect(accepted, [joined]);
      expect(
        ready(bloc).outcome,
        InviteInboxOutcome(
          action: InviteAnswer.accept,
          result: InviteAnswerResult.done,
          context: _received('i_1').context,
          accepted: joined,
        ),
      );
    });

    test('accepting an event invite removes the row and reports '
        'JoinedEvent', () async {
      listing([eventInvite('i_1'), _received('i_2')]);
      remote.onAccept = (id) async => acceptanceOf(eventInvite(id));
      final bloc = build()..add(const InviteInboxLoadRequested());
      addTearDown(bloc.close);
      await _settle();

      bloc.add(const InviteInboxAnswerRequested(InviteAnswer.accept, 'i_1'));
      await _settle();

      expect(ready(bloc).invites, [_received('i_2')]);
      final outcome = ready(bloc).outcome!;
      expect(outcome.result, InviteAnswerResult.done);
      expect(outcome.context, eventInvite('i_1').context);
      expect(
        outcome.accepted,
        isA<JoinedEvent>().having((j) => j.eventId, 'eventId', 'e1'),
      );
      expect(accepted, hasLength(1));
      expect(accepted.single, outcome.accepted);
    });

    test('a double tap accepts once', () async {
      final answer = Completer<InviteAcceptance>();
      listing([_received('i_1')]);
      remote.onAccept = (_) => answer.future;
      final bloc = build()..add(const InviteInboxLoadRequested());
      addTearDown(bloc.close);
      await _settle();

      const accept = InviteInboxAnswerRequested(InviteAnswer.accept, 'i_1');
      bloc
        ..add(accept)
        ..add(accept);
      await _settle();

      expect(ready(bloc).busy, {'i_1'});
      expect(remote.calls.where((c) => c.startsWith('accept')), hasLength(1));
      answer.complete(acceptanceOf(_received('i_1')));
      await _settle();
      expect(accepted, [acceptanceOf(_received('i_1'))]);
    });

    test('a 409 says why and reads the inbox again', () async {
      listing([_received('i_1')]);
      remote.onAccept = (_) async => throw refused(409);
      final bloc = build()..add(const InviteInboxLoadRequested());
      addTearDown(bloc.close);
      await _settle();

      bloc.add(const InviteInboxAnswerRequested(InviteAnswer.accept, 'i_1'));
      await _settle();

      expect(ready(bloc).outcome?.result, InviteAnswerResult.refused);
      expect(ready(bloc).outcome?.error, isA<InviteRefusedException>());
      expect(
        remote.calls.where((c) => c.startsWith('fetchInbox')),
        hasLength(2),
      );
      expect(accepted, isEmpty);
    });

    test('a 410 is refused and reads the inbox again', () async {
      listing([_received('i_1')]);
      remote.onAccept = (_) async => throw refused(410);
      final bloc = build()..add(const InviteInboxLoadRequested());
      addTearDown(bloc.close);
      await _settle();

      bloc.add(const InviteInboxAnswerRequested(InviteAnswer.accept, 'i_1'));
      await _settle();

      expect(ready(bloc).outcome?.result, InviteAnswerResult.refused);
      expect(
        remote.calls.where((c) => c.startsWith('fetchInbox')),
        hasLength(2),
      );
    });

    test('a 404 on accepting an event invite removes nothing, reports '
        'refused, and reads the inbox again', () async {
      // The event was deleted after the inbox was read. The server no
      // longer lists the invite, so the read again is what takes the row.
      final reread = Completer<PaginatedResult<PartyInvite>>();
      var reads = 0;
      remote
        ..onFetchInbox = ((_, limit) => ++reads == 1
            ? Future.value(
                pageOf([eventInvite('i_1'), _received('i_2')], limit: limit),
              )
            : reread.future)
        ..onAccept = (_) async => throw refused(404);
      final bloc = build()..add(const InviteInboxLoadRequested());
      addTearDown(bloc.close);
      await _settle();

      bloc.add(const InviteInboxAnswerRequested(InviteAnswer.accept, 'i_1'));
      await _settle();

      expect(ready(bloc).invites, [eventInvite('i_1'), _received('i_2')]);
      final outcome = ready(bloc).outcome!;
      expect(outcome.result, InviteAnswerResult.refused);
      expect(outcome.context, eventInvite('i_1').context);
      expect(outcome.accepted, isNull);
      expect(
        outcome.error,
        isA<InviteRefusedException>().having(
          (e) => e.statusCode,
          'statusCode',
          404,
        ),
      );
      expect(remote.calls.where((c) => c.startsWith('fetchInbox')), [
        'fetchInbox(1, 25)',
        'fetchInbox(1, 25)',
      ]);
      expect(accepted, isEmpty);

      reread.complete(pageOf([_received('i_2')]));
      await _settle();

      expect(ready(bloc).invites, [_received('i_2')]);
      expect(
        ready(bloc).outcome?.result,
        InviteAnswerResult.refused,
        reason: 'the banner outlives the read that takes the row',
      );
    });

    test('a failure keeps the row', () async {
      listing([_received('i_1')]);
      remote.onAccept = (_) async => throw offline();
      final bloc = build()..add(const InviteInboxLoadRequested());
      addTearDown(bloc.close);
      await _settle();

      bloc.add(const InviteInboxAnswerRequested(InviteAnswer.accept, 'i_1'));
      await _settle();

      expect(ready(bloc).invites, [_received('i_1')]);
      expect(ready(bloc).outcome?.result, InviteAnswerResult.failed);
    });
  });

  test('decline removes the row, telling the remote what it was to', () async {
    listing([_received('i_1')]);
    remote.onDecline = (id) async =>
        _received(id, status: HouseholdInviteStatus.declined);
    final bloc = build()..add(const InviteInboxLoadRequested());
    addTearDown(bloc.close);
    await _settle();

    bloc.add(const InviteInboxAnswerRequested(InviteAnswer.decline, 'i_1'));
    await _settle();

    expect(remote.calls.last, 'decline(i_1)');
    expect(remote.contexts, [_received('i_1').context]);
    expect(ready(bloc).invites, isEmpty);
    expect(ready(bloc).outcome?.result, InviteAnswerResult.done);
    expect(ready(bloc).outcome?.accepted, isNull);
    expect(accepted, isEmpty);
  });

  group('an unknown-type invite', () {
    test('can be declined but not accepted', () async {
      listing([unknownInvite('i_x'), _received('i_1')]);
      remote.onDecline = (id) async => unknownInvite(id);
      final bloc = build()..add(const InviteInboxLoadRequested());
      addTearDown(bloc.close);
      await _settle();

      final states = <InviteInboxState>[];
      final sub = bloc.stream.listen(states.add);
      addTearDown(sub.cancel);
      bloc.add(const InviteInboxAnswerRequested(InviteAnswer.accept, 'i_x'));
      await _settle();

      expect(states, isEmpty, reason: 'an accept on it emits nothing');
      expect(remote.calls.where((c) => c.startsWith('accept')), isEmpty);

      bloc.add(const InviteInboxAnswerRequested(InviteAnswer.decline, 'i_x'));
      await _settle();

      expect(remote.calls.last, 'decline(i_x)');
      expect(remote.contexts, [const UnknownInviteContext(type: 'Campaign')]);
      expect(ready(bloc).invites, [_received('i_1')]);
      expect(ready(bloc).outcome?.result, InviteAnswerResult.done);
    });

    test('offers Decline only, and the others both answers', () {
      expect(inviteAnswersFor(unknownInvite('i_x').context), {
        InviteAnswer.decline,
      });
      for (final invite in [_received('i_1'), eventInvite('i_2')]) {
        expect(inviteAnswersFor(invite.context), {
          InviteAnswer.accept,
          InviteAnswer.decline,
        });
      }
    });
  });

  test('more appends the next page', () async {
    remote.onFetchInbox = (page, limit) async => page == 1
        ? pageOf(
            [_received('i_1'), _received('i_2')],
            limit: limit,
            hasMore: true,
          )
        : pageOf([eventInvite('i_3')], page: page, limit: limit);
    final bloc = build(pageSize: 2)..add(const InviteInboxLoadRequested());
    addTearDown(bloc.close);
    await _settle();

    bloc.add(const InviteInboxMoreRequested());
    await _settle();

    expect(remote.calls.last, 'fetchInbox(2, 2)');
    expect(ready(bloc).invites.map((i) => i.id), ['i_1', 'i_2', 'i_3']);
    expect(ready(bloc).hasMore, isFalse);
  });

  test('more during a reload waits for it, then reads the next page', () async {
    final firstPage = pageOf(
      [_received('i_1'), _received('i_2')],
      limit: 2,
      hasMore: true,
    );
    var reload = Completer<PaginatedResult<PartyInvite>>()..complete(firstPage);
    remote.onFetchInbox = (page, limit) => page == 1
        ? reload.future
        : Future.value(pageOf([_received('i_3')], page: page, limit: limit));
    final bloc = build(pageSize: 2)..add(const InviteInboxLoadRequested());
    addTearDown(bloc.close);
    await _settle();

    reload = Completer();
    bloc
      ..add(const InviteInboxLoadRequested())
      ..add(const InviteInboxMoreRequested());
    await _settle();
    expect(ready(bloc).loadingMore, isTrue);

    reload.complete(firstPage);
    await _settle();
    expect(remote.calls.last, 'fetchInbox(2, 2)');
    expect(ready(bloc).invites.map((i) => i.id), ['i_1', 'i_2', 'i_3']);
  });

  test('a page that answers after an answer settled one of its rows does not '
      'bring the row back', () async {
    final more = Completer<PaginatedResult<PartyInvite>>();
    var reads = 0;
    remote
      ..onFetchInbox = ((page, limit) => switch (++reads) {
        1 => Future.value(
          pageOf(
            [_received('i_a'), _received('i_b')],
            limit: limit,
            hasMore: true,
          ),
        ),
        2 => more.future,
        // The reload the second decline asks for, once both are gone.
        _ => Future.value(pageOf([_received('i_c')], limit: limit)),
      })
      ..onDecline = (id) async =>
          _received(id, status: HouseholdInviteStatus.declined);
    final bloc = build(pageSize: 2)..add(const InviteInboxLoadRequested());
    addTearDown(bloc.close);
    await _settle();
    bloc.add(const InviteInboxAnswerRequested(InviteAnswer.decline, 'i_a'));
    await _settle();
    bloc.add(const InviteInboxMoreRequested());
    await _settle();
    expect(remote.calls.last, 'fetchInbox(1, 2)');

    bloc.add(const InviteInboxAnswerRequested(InviteAnswer.decline, 'i_b'));
    await _settle();
    // Read before i_b was declined, so it still lists i_b as pending.
    more.complete(pageOf([_received('i_b'), _received('i_c')], limit: 2));
    await _settle();

    expect(ready(bloc).invites.map((i) => i.id), ['i_c']);
  });

  for (final declineFirst in [true, false]) {
    test('a row answered while More is out reads the inbox again, so the page '
        'cannot skip a row (the decline answers '
        '${declineFirst ? 'first' : 'last'})', () async {
      // The server holds a, b, c, d. Declining a before the server reads
      // page 2 moves c onto page 1, so page 2 is d alone.
      final more = Completer<PaginatedResult<PartyInvite>>();
      final decline = Completer<PartyInvite>();
      var reads = 0;
      remote
        ..onFetchInbox = ((page, limit) => switch (++reads) {
          1 => Future.value(
            pageOf(
              [_received('i_a'), _received('i_b')],
              limit: limit,
              hasMore: true,
            ),
          ),
          2 => more.future,
          _ => Future.value(
            pageOf(
              [_received('i_b'), _received('i_c')],
              limit: limit,
              hasMore: true,
            ),
          ),
        })
        ..onDecline = (_) => decline.future;
      final bloc = build(pageSize: 2)..add(const InviteInboxLoadRequested());
      addTearDown(bloc.close);
      await _settle();
      bloc.add(const InviteInboxMoreRequested());
      await _settle();
      bloc.add(const InviteInboxAnswerRequested(InviteAnswer.decline, 'i_a'));
      await _settle();

      final declined = _received('i_a', status: HouseholdInviteStatus.declined);
      final page2 = pageOf([_received('i_d')], page: 2, limit: 2);
      if (declineFirst) {
        decline.complete(declined);
        await _settle();
        more.complete(page2);
      } else {
        more.complete(page2);
        await _settle();
        decline.complete(declined);
      }
      await _settle();

      expect(remote.calls.last, 'fetchInbox(1, 2)');
      expect(ready(bloc).invites.map((i) => i.id), ['i_b', 'i_c']);
      expect(ready(bloc).hasMore, isTrue);
    });
  }
}
