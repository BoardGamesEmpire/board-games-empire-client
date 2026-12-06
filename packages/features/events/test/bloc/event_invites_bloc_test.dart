import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:events/events.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invites/invites.dart' show InviteAnswerResult;
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

import '../support/fake_event_invite_server.dart';

/// The viewer: the event's host, who sent some of its invites.
const _viewer = 'u_host';

/// A co-host, who sent the others.
const _other = 'u_cohost';

/// The read every list load sends: the event's open and expired invites.
const _read = 'fetchEventInvites(e1, null, 1, 25)';

/// Lets every pending microtask and zero-delay timer run.
Future<void> _settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// The host's side of an event's invites (#1119): sending one, reading the
/// open ones for whoever may list them, and revoking another person's or
/// withdrawing your own.
void main() {
  late FakeEventInviteServer server;

  setUp(() => server = FakeEventInviteServer());

  EventInvitesBloc build({
    bool listable = true,
    String? viewerUserId = _viewer,
    int pageSize = 25,
    Future<bool> Function()? confirmSession,
  }) => EventInvitesBloc(
    eventId: inviteEventId,
    remote: server,
    invites: server,
    listable: listable,
    viewerUserId: viewerUserId,
    confirmSession: confirmSession,
    pageSize: pageSize,
  );

  /// A listable bloc that has read [rows], closed at the test's end.
  Future<EventInvitesBloc> loaded(
    List<PartyInvite> rows, {
    String? viewerUserId = _viewer,
    Future<bool> Function()? confirmSession,
  }) async {
    server.listing(rows);
    final bloc = build(
      viewerUserId: viewerUserId,
      confirmSession: confirmSession,
    )..add(const EventInvitesLoadRequested());
    addTearDown(bloc.close);
    await _settle();
    return bloc;
  }

  /// A bloc for a viewer who may not list the invites, closed at the test's
  /// end.
  EventInvitesBloc hidden() {
    final bloc = build(listable: false);
    addTearDown(bloc.close);
    return bloc;
  }

  /// A hidden bloc asking [confirmSession] before each write, closed at the
  /// test's end.
  EventInvitesBloc hiddenWith(Future<bool> Function() confirmSession) {
    final bloc = build(listable: false, confirmSession: confirmSession);
    addTearDown(bloc.close);
    return bloc;
  }

  /// Every state [bloc] emits from now on.
  List<EventInvitesState> record(EventInvitesBloc bloc) {
    final states = <EventInvitesState>[];
    final subscription = bloc.stream.listen(states.add);
    addTearDown(subscription.cancel);
    return states;
  }

  EventInvitesReady ready(EventInvitesBloc bloc) =>
      bloc.state as EventInvitesReady;

  List<String> ids(EventInvitesBloc bloc) =>
      ready(bloc).invites.map((invite) => invite.id).toList();

  EventInviteSendRequested sendTo(String name, {String userId = 'u_avery'}) =>
      EventInviteSendRequested(EventInviteDraft(userId: userId), name: name);

  PartyInvite mine(
    String id, {
    HouseholdInviteStatus status = HouseholdInviteStatus.pending,
  }) => eventInviteRow(id, inviterId: _viewer, status: status);

  PartyInvite theirs(
    String id, {
    HouseholdInviteStatus status = HouseholdInviteStatus.pending,
  }) => eventInviteRow(id, inviterId: _other, status: status);

  group('ownInvite', () {
    test('is the viewer sending it', () {
      expect(ownInvite(mine('i_1'), _viewer), isTrue);
      expect(ownInvite(theirs('i_1'), _viewer), isFalse);
    });

    test('is nobody when the viewer is unknown', () {
      expect(ownInvite(mine('i_1'), null), isFalse);
    });
  });

  group('the list', () {
    blocTest<EventInvitesBloc, EventInvitesState>(
      'a listable bloc loads the open invites',
      setUp: () => server.listing([theirs('i_1'), mine('i_2')]),
      build: build,
      act: (bloc) => bloc.add(const EventInvitesLoadRequested()),
      expect: () => [
        const EventInvitesLoading(),
        EventInvitesReady(
          invites: [theirs('i_1'), mine('i_2')],
          hasMore: false,
          loadingMore: false,
        ),
      ],
      // No status: the server's default, open and expired invites.
      verify: (_) => expect(server.calls, [_read]),
    );

    blocTest<EventInvitesBloc, EventInvitesState>(
      'a hidden bloc never fetches',
      build: () => build(listable: false),
      act: (bloc) => bloc
        ..add(const EventInvitesLoadRequested())
        ..add(const EventInvitesMoreRequested()),
      expect: () => const <EventInvitesState>[],
      verify: (bloc) {
        expect(server.calls, isEmpty);
        expect(bloc.state, const EventInvitesHidden());
      },
    );

    test('starts with the outcome it is handed, and keeps it through its '
        'first read', () async {
      const refused = EventInviteOutcome(
        write: EventInviteWrite.revoke,
        result: InviteAnswerResult.refused,
        name: 'Ada',
      );
      final notListable = EventInvitesBloc(
        eventId: inviteEventId,
        remote: server,
        invites: server,
        listable: false,
        viewerUserId: _viewer,
        outcome: refused,
      );
      addTearDown(notListable.close);
      expect(notListable.state, const EventInvitesHidden(outcome: refused));

      server.listing([theirs('i_1')]);
      final listable = EventInvitesBloc(
        eventId: inviteEventId,
        remote: server,
        invites: server,
        listable: true,
        viewerUserId: _viewer,
        outcome: refused,
      )..add(const EventInvitesLoadRequested());
      addTearDown(listable.close);
      await _settle();
      expect(ready(listable).outcome, refused);
    });

    test('starts hidden or loading, by whether the viewer may list', () {
      final listable = build();
      final notListable = build(listable: false);
      addTearDown(listable.close);
      addTearDown(notListable.close);

      expect(listable.state, const EventInvitesLoading());
      expect(notListable.state, const EventInvitesHidden());
    });

    test('a read that fails is Failed, and a retry reads again', () async {
      server.onFetch = (_, _, _) async => throw inviteOffline();
      final bloc = build()..add(const EventInvitesLoadRequested());
      addTearDown(bloc.close);
      await _settle();
      expect(bloc.state, const EventInvitesFailed());

      server.listing([theirs('i_1')]);
      bloc.add(const EventInvitesLoadRequested());
      await _settle();

      expect(server.reads, [_read, _read]);
      expect(ids(bloc), ['i_1']);
    });

    test('a read refused with 403 is Failed and forbidden; one that fails '
        'otherwise is not forbidden', () async {
      server.onFetch = (_, _, _) async => throw inviteRefused(403);
      final bloc = build()..add(const EventInvitesLoadRequested());
      addTearDown(bloc.close);
      await _settle();
      expect(bloc.state, const EventInvitesFailed(forbidden: true));

      // The retry starts afresh, and a 400 is no lost right.
      server.onFetch = (_, _, _) async => throw inviteRefused(400);
      final states = record(bloc);
      bloc.add(const EventInvitesLoadRequested());
      await _settle();
      expect(states, const [EventInvitesLoading(), EventInvitesFailed()]);
    });

    test('More reads the next page below the rows shown', () async {
      server.onFetch = (_, page, limit) async => page == 1
          ? invitePageOf([theirs('i_1')], limit: limit, hasMore: true)
          : invitePageOf([theirs('i_2')], page: page, limit: limit);
      final bloc = build(pageSize: 1)..add(const EventInvitesLoadRequested());
      addTearDown(bloc.close);
      await _settle();
      expect(ready(bloc).hasMore, isTrue);

      bloc.add(const EventInvitesMoreRequested());
      await _settle();

      expect(server.reads, [
        'fetchEventInvites(e1, null, 1, 1)',
        'fetchEventInvites(e1, null, 2, 1)',
      ]);
      expect(ids(bloc), ['i_1', 'i_2']);
      expect(ready(bloc).hasMore, isFalse);
    });

    test('a More refused with 403 is Failed and forbidden, as a read is; '
        'one that fails otherwise keeps the rows', () async {
      InviteRemoteException? more;
      server.onFetch = (_, page, limit) async {
        if (page == 1) {
          return invitePageOf([theirs('i_1')], limit: limit, hasMore: true);
        }
        throw more!;
      };
      final bloc = build(pageSize: 1)..add(const EventInvitesLoadRequested());
      addTearDown(bloc.close);
      await _settle();

      // Offline: the rows stay, for More to be tried again.
      more = inviteOffline();
      bloc.add(const EventInvitesMoreRequested());
      await _settle();
      expect(ids(bloc), ['i_1']);
      expect(ready(bloc).hasMore, isTrue);

      // The viewer lost the list since page one was read.
      more = inviteRefused(403);
      bloc.add(const EventInvitesMoreRequested());
      await _settle();
      expect(bloc.state, const EventInvitesFailed(forbidden: true));
    });
  });

  group('sending', () {
    test('a send that lands reads the list again when listable', () async {
      var reads = 0;
      server
        ..onFetch = ((_, _, _) async => invitePageOf([
          if (++reads > 1) mine('i_new'),
          theirs('i_1'),
        ]))
        ..onSend = ((_, _) async => mine('i_new'));
      final bloc = build()..add(const EventInvitesLoadRequested());
      addTearDown(bloc.close);
      await _settle();

      bloc.add(sendTo('Avery'));
      await _settle();

      expect(server.calls, [_read, 'send(e1, u_avery)', _read]);
      expect(ids(bloc), ['i_new', 'i_1']);
    });

    test('reports done with the invitee name', () async {
      final answer = Completer<PartyInvite>();
      server.onSend = (_, _) => answer.future;
      final bloc = await loaded([theirs('i_1')]);
      final states = record(bloc);

      bloc.add(sendTo('Avery'));
      await _settle();
      expect(ready(bloc).sending, isTrue);
      expect(ready(bloc).outcome, isNull);

      server.listing([mine('i_new'), theirs('i_1')]);
      answer.complete(mine('i_new'));
      await _settle();

      const done = EventInviteOutcome(
        write: EventInviteWrite.send,
        result: InviteAnswerResult.done,
        name: 'Avery',
      );
      expect(states, [
        EventInvitesReady(
          invites: [theirs('i_1')],
          hasMore: false,
          loadingMore: false,
          sending: true,
        ),
        EventInvitesReady(
          invites: [theirs('i_1')],
          hasMore: false,
          loadingMore: false,
          outcome: done,
        ),
        // The read again keeps the banner.
        EventInvitesReady(
          invites: [mine('i_new'), theirs('i_1')],
          hasMore: false,
          loadingMore: false,
          outcome: done,
        ),
      ]);
    });

    test('a hidden bloc sends, and reports through Hidden without reading '
        'the list', () async {
      server.onSend = (_, _) async => mine('i_new');
      final bloc = hidden();
      final states = record(bloc);

      bloc.add(sendTo('Avery'));
      await _settle();

      expect(server.calls, ['send(e1, u_avery)']);
      expect(states, [
        const EventInvitesHidden(sending: true),
        const EventInvitesHidden(
          outcome: EventInviteOutcome(
            write: EventInviteWrite.send,
            result: InviteAnswerResult.done,
            name: 'Avery',
          ),
        ),
      ]);
    });

    test('sends the draft as given', () async {
      server.onSend = (_, _) async => mine('i_new');
      final bloc = hidden();
      final draft = EventInviteDraft(
        userId: 'u_avery',
        role: EventRole.coHost,
        message: 'Bring snacks',
      );

      bloc.add(EventInviteSendRequested(draft, name: 'Avery'));
      await _settle();

      expect(server.drafts, [same(draft)]);
    });

    test('a send refused with MEMBER_INVITES_OFF reports refused with that '
        'error', () async {
      final error = inviteRefused(
        403,
        code: InviteRefusedException.memberInvitesOff,
      );
      server.onSend = (_, _) async => throw error;
      // A participant: whoever meets this refusal may not list the invites.
      final bloc = hidden()..add(sendTo('Avery'));
      await _settle();

      expect(
        bloc.state,
        EventInvitesHidden(
          outcome: EventInviteOutcome(
            write: EventInviteWrite.send,
            result: InviteAnswerResult.refused,
            name: 'Avery',
            error: error,
          ),
        ),
      );
      expect(server.calls, ['send(e1, u_avery)']);
    });

    test('a send refused 409 reads the list again: someone else may have '
        'invited them since it was read', () async {
      var reads = 0;
      server
        ..onFetch = ((_, _, _) async => invitePageOf([
          if (++reads > 1) theirs('i_avery'),
          theirs('i_1'),
        ]))
        ..onSend = ((_, _) async => throw inviteRefused(409));
      final bloc = build()..add(const EventInvitesLoadRequested());
      addTearDown(bloc.close);
      await _settle();

      bloc.add(sendTo('Avery'));
      await _settle();

      expect(server.calls, [_read, 'send(e1, u_avery)', _read]);
      expect(ids(bloc), ['i_avery', 'i_1']);
      expect(ready(bloc).outcome?.result, InviteAnswerResult.refused);
    });

    test('a failed send keeps the list and does not read it again', () async {
      final error = inviteOffline();
      server.onSend = (_, _) async => throw error;
      final bloc = await loaded([theirs('i_1')]);

      bloc.add(sendTo('Avery'));
      await _settle();

      expect(server.calls, [_read, 'send(e1, u_avery)']);
      expect(ids(bloc), ['i_1']);
      expect(
        ready(bloc).outcome,
        EventInviteOutcome(
          write: EventInviteWrite.send,
          result: InviteAnswerResult.failed,
          name: 'Avery',
          error: error,
        ),
      );
      expect(ready(bloc).sending, isFalse);
    });

    test('a send over a failed list reports there, and the read after it '
        'can bring the list back', () async {
      server
        ..onFetch = ((_, _, _) async => throw inviteOffline())
        ..onSend = ((_, _) async => mine('i_new'));
      final bloc = build()..add(const EventInvitesLoadRequested());
      addTearDown(bloc.close);
      await _settle();
      final states = record(bloc);

      server.listing([mine('i_new')]);
      bloc.add(sendTo('Avery'));
      await _settle();

      const done = EventInviteOutcome(
        write: EventInviteWrite.send,
        result: InviteAnswerResult.done,
        name: 'Avery',
      );
      expect(states, [
        const EventInvitesFailed(sending: true),
        const EventInvitesFailed(outcome: done),
        const EventInvitesLoading(outcome: done),
        EventInvitesReady(
          invites: [mine('i_new')],
          hasMore: false,
          loadingMore: false,
          outcome: done,
        ),
      ]);
    });

    test('a double send while one is in flight sends once', () async {
      final answer = Completer<PartyInvite>();
      server.onSend = (_, _) => answer.future;
      final bloc = hidden()
        ..add(sendTo('Avery'))
        ..add(sendTo('Avery'));
      await _settle();
      answer.complete(mine('i_new'));
      await _settle();

      expect(server.calls, ['send(e1, u_avery)']);
      expect(bloc.state, isA<EventInvitesHidden>());
    });

    test('a send after the last one landed is sent', () async {
      server.onSend = (_, _) async => mine('i_new');
      final bloc = hidden()..add(sendTo('Avery'));
      await _settle();
      bloc.add(sendTo('Blake', userId: 'u_blake'));
      await _settle();

      expect(server.calls, ['send(e1, u_avery)', 'send(e1, u_blake)']);
      expect((bloc.state as EventInvitesHidden).outcome?.name, 'Blake');
    });

    test('closing while a send is out reads nothing after it lands', () async {
      final answer = Completer<PartyInvite>();
      server.onSend = (_, _) => answer.future;
      final bloc = await loaded([theirs('i_1')]);

      bloc.add(sendTo('Avery'));
      await _settle();
      await bloc.close();
      answer.complete(mine('i_new'));
      await _settle();

      expect(server.calls, [_read, 'send(e1, u_avery)']);
    });

    test('a send the screen dropped reports refused with no error, and '
        'reaches no server', () async {
      final bloc = await loaded([theirs('i_1')]);
      final states = record(bloc);

      bloc.add(
        const EventInviteSendDropped(name: 'Avery', role: EventRole.coHost),
      );
      await _settle();

      // With the role that was lost, for the banner's words.
      const dropped = EventInviteOutcome(
        write: EventInviteWrite.send,
        result: InviteAnswerResult.refused,
        name: 'Avery',
        lostRole: EventRole.coHost,
      );
      expect(states, [
        EventInvitesReady(
          invites: [theirs('i_1')],
          hasMore: false,
          loadingMore: false,
          outcome: dropped,
        ),
      ]);
      // Neither a send nor a read of the list.
      expect(server.calls, [_read]);
    });

    test('a hidden bloc reports a dropped send too', () async {
      // No role: the viewer may offer none any more.
      final bloc = hidden()
        ..add(const EventInviteSendDropped(name: 'Avery', role: null));
      await _settle();

      expect(bloc.state, isA<EventInvitesHidden>());
      expect(bloc.state.outcome?.result, InviteAnswerResult.refused);
      expect(bloc.state.outcome?.error, isNull);
      expect(bloc.state.outcome?.lostRole, isNull);
      expect(server.calls, isEmpty);
    });

    test('a drop while a send is out says nothing: the send own outcome is '
        'on its way', () async {
      final answer = Completer<PartyInvite>();
      server.onSend = (_, _) => answer.future;
      final bloc = hidden()..add(sendTo('Avery'));
      await _settle();

      bloc.add(
        const EventInviteSendDropped(name: 'Blake', role: EventRole.guest),
      );
      await _settle();
      expect(bloc.state.sending, isTrue);
      expect(bloc.state.outcome, isNull);

      answer.complete(mine('i_new'));
      await _settle();
      expect(bloc.state.outcome?.name, 'Avery');
      expect(bloc.state.outcome?.result, InviteAnswerResult.done);
    });
  });

  group('whose session', () {
    test('each write asks the session first, and one it fails sends '
        'nothing, fails with no error, and reads nothing again', () async {
      var asked = 0;
      final bloc = await loaded(
        [theirs('i_1'), mine('i_2')],
        confirmSession: () async {
          asked++;
          return false;
        },
      );

      bloc.add(sendTo('Avery'));
      await _settle();
      bloc.add(const EventInviteRevokeRequested('i_1'));
      await _settle();
      bloc.add(const EventInviteWithdrawRequested('i_2'));
      await _settle();

      expect(asked, 3);
      expect(server.calls, [_read]);
      expect(ids(bloc), ['i_1', 'i_2']);
      expect(ready(bloc).busy, isEmpty);
      expect(ready(bloc).sending, isFalse);
      expect(
        ready(bloc).outcome,
        const EventInviteOutcome(
          write: EventInviteWrite.withdraw,
          result: InviteAnswerResult.failed,
          name: 'Invitee i_2',
        ),
      );
    });

    test('a session check that throws sends nothing either', () async {
      final bloc = hiddenWith(() async => throw StateError('no session'))
        ..add(sendTo('Avery'));
      await _settle();

      expect(server.calls, isEmpty);
      expect(
        (bloc.state as EventInvitesHidden).outcome,
        const EventInviteOutcome(
          write: EventInviteWrite.send,
          result: InviteAnswerResult.failed,
          name: 'Avery',
        ),
      );
    });

    test('a session confirmed sends', () async {
      server.onSend = (_, _) async => mine('i_new');
      hiddenWith(() async => true).add(sendTo('Avery'));
      await _settle();

      expect(server.writes, ['send(e1, u_avery)']);
    });

    test('a revoke the session stops reads nothing again, though a read was '
        'running as it ended', () async {
      final confirmed = Completer<bool>();
      final bloc = await loaded(
        [theirs('i_1')],
        confirmSession: () => confirmed.future,
      );
      final read = Completer<PaginatedResult<PartyInvite>>();
      server.onFetch = (_, _, _) => read.future;

      bloc.add(const EventInviteRevokeRequested('i_1'));
      await _settle();
      bloc.add(const EventInvitesLoadRequested());
      await _settle();
      confirmed.complete(false);
      await _settle();
      read.complete(invitePageOf([theirs('i_1')]));
      await _settle();

      expect(server.calls, [_read, _read]);
      expect(ids(bloc), ['i_1']);
      expect(ready(bloc).busy, isEmpty);
      expect(
        ready(bloc).outcome,
        const EventInviteOutcome(
          write: EventInviteWrite.revoke,
          result: InviteAnswerResult.failed,
          name: 'Invitee i_1',
        ),
      );
    });

    group('the roles a send offers are asked again once the session is '
        'confirmed', () {
      Future<(EventInvitesBloc, Completer<bool>)> sendWhile(
        List<EventRole> Function() offered,
      ) async {
        final confirmed = Completer<bool>();
        final bloc = hiddenWith(() => confirmed.future)
          ..add(
            EventInviteSendRequested(
              EventInviteDraft(userId: 'u_avery'),
              name: 'Avery',
              offered: offered,
            ),
          );
        await _settle();
        return (bloc, confirmed);
      }

      EventInviteOutcome? outcomeOf(EventInvitesBloc bloc) =>
          (bloc.state as EventInvitesHidden).outcome;

      test('and a cancellation that left none sends nothing, naming no '
          'role', () async {
        var roles = const [EventRole.participant];
        final (bloc, confirmed) = await sendWhile(() => roles);
        // A sync cancels the event while the session check is out.
        roles = const [];
        confirmed.complete(true);
        await _settle();

        expect(server.writes, isEmpty);
        expect(bloc.state.sending, isFalse);
        expect(
          outcomeOf(bloc),
          const EventInviteOutcome(
            write: EventInviteWrite.send,
            result: InviteAnswerResult.refused,
            name: 'Avery',
          ),
        );
      });

      test('and a narrowing that left another names the role lost', () async {
        var roles = const [EventRole.participant, EventRole.guest];
        final (bloc, confirmed) = await sendWhile(() => roles);
        roles = const [EventRole.guest];
        confirmed.complete(true);
        await _settle();

        expect(server.writes, isEmpty);
        expect(
          outcomeOf(bloc),
          const EventInviteOutcome(
            write: EventInviteWrite.send,
            result: InviteAnswerResult.refused,
            name: 'Avery',
            lostRole: EventRole.participant,
          ),
        );
      });

      test('and one still offered goes', () async {
        server.onSend = (_, _) async => mine('i_new');
        final (_, confirmed) = await sendWhile(
          () => const [EventRole.participant],
        );
        confirmed.complete(true);
        await _settle();

        expect(server.writes, ['send(e1, u_avery)']);
      });

      test('but not where the session is not confirmed', () async {
        var asked = 0;
        final (_, confirmed) = await sendWhile(() {
          asked++;
          return const [EventRole.participant];
        });
        confirmed.complete(false);
        await _settle();

        expect(asked, 0);
        expect(server.writes, isEmpty);
      });
    });
  });

  group('a revoke or a withdraw the screen dropped', () {
    for (final write in [EventInviteWrite.revoke, EventInviteWrite.withdraw]) {
      test('${write.name}: reports as refused with no error, and reaches no '
          'server', () async {
        final bloc = hidden()
          ..add(EventInviteEndDropped(write: write, name: 'Invitee i_1'));
        await _settle();

        expect(server.calls, isEmpty);
        expect(
          (bloc.state as EventInvitesHidden).outcome,
          EventInviteOutcome(
            write: write,
            result: InviteAnswerResult.refused,
            name: 'Invitee i_1',
          ),
        );
      });

      test('${write.name}: one whose row alone went carries that to its '
          'outcome', () async {
        final bloc = hidden()
          ..add(
            EventInviteEndDropped(
              write: write,
              name: 'Invitee i_1',
              rowGone: true,
            ),
          );
        await _settle();

        expect(server.calls, isEmpty);
        expect(
          (bloc.state as EventInvitesHidden).outcome,
          EventInviteOutcome(
            write: write,
            result: InviteAnswerResult.refused,
            name: 'Invitee i_1',
            rowGone: true,
          ),
        );
      });
    }
  });

  group('writing', () {
    test('is true while a send or a revoke is out', () async {
      final sent = Completer<PartyInvite>();
      final revoked = Completer<PartyInvite>();
      server
        ..onSend = ((_, _) => sent.future)
        ..onRevoke = ((_) => revoked.future);
      final bloc = await loaded([theirs('i_1')]);
      expect(bloc.writing, isFalse);

      bloc.add(sendTo('Avery'));
      await _settle();
      expect(bloc.writing, isTrue);
      server.listing([theirs('i_1')]);
      sent.complete(mine('i_new'));
      await _settle();
      expect(bloc.writing, isFalse);

      bloc.add(const EventInviteRevokeRequested('i_1'));
      await _settle();
      expect(bloc.writing, isTrue);
      revoked.complete(theirs('i_1', status: HouseholdInviteStatus.revoked));
      await _settle();
      expect(bloc.writing, isFalse);
    });
  });

  group('revoke and withdraw', () {
    test('revoke on another person invite settles its row to Revoked, which '
        'takes it out of the open invites', () async {
      final answer = Completer<PartyInvite>();
      server.onRevoke = (_) => answer.future;
      final bloc = await loaded([theirs('i_1'), theirs('i_2')]);

      bloc.add(const EventInviteRevokeRequested('i_1'));
      await _settle();
      expect(ready(bloc).busy, {'i_1'});

      answer.complete(theirs('i_1', status: HouseholdInviteStatus.revoked));
      await _settle();

      expect(server.writes, ['revoke(e1, i_1)']);
      // Revoked is neither open nor expired, so the server's list no longer
      // holds it, and neither does this one.
      expect(ids(bloc), ['i_2']);
      expect(ready(bloc).busy, isEmpty);
      expect(
        ready(bloc).outcome,
        const EventInviteOutcome(
          write: EventInviteWrite.revoke,
          result: InviteAnswerResult.done,
          name: 'Invitee i_1',
        ),
      );
      // Nothing was in flight that the revoke could have outrun.
      expect(server.reads, [_read]);
    });

    test('revoke is ignored on the viewer own invite; withdraw is '
        'used', () async {
      final bloc = await loaded([mine('i_1'), theirs('i_2')]);
      final states = record(bloc);

      bloc.add(const EventInviteRevokeRequested('i_1'));
      await _settle();

      // The server refuses a revoke of your own invite with 403.
      expect(states, isEmpty);
      expect(server.writes, isEmpty);

      server.onWithdraw = (id) async =>
          mine(id, status: HouseholdInviteStatus.withdrawn);
      bloc.add(const EventInviteWithdrawRequested('i_1'));
      await _settle();

      expect(server.writes, ['withdraw(i_1)']);
      // Its answer carries no event, so it's told the row's.
      expect(server.contexts, [mine('i_1').context]);
      expect(ids(bloc), ['i_2']);
      expect(
        ready(bloc).outcome,
        const EventInviteOutcome(
          write: EventInviteWrite.withdraw,
          result: InviteAnswerResult.done,
          name: 'Invitee i_1',
        ),
      );
    });

    test('withdraw is ignored on another person invite; revoke is '
        'used', () async {
      final bloc = await loaded([theirs('i_1')]);
      final states = record(bloc);

      bloc.add(const EventInviteWithdrawRequested('i_1'));
      await _settle();

      expect(states, isEmpty);
      expect(server.writes, isEmpty);
    });

    test('an expired row is neither revoked nor withdrawn', () async {
      final bloc = await loaded([
        theirs('i_1', status: HouseholdInviteStatus.expired),
        mine('i_2', status: HouseholdInviteStatus.expired),
      ]);
      final states = record(bloc);

      bloc
        ..add(const EventInviteRevokeRequested('i_1'))
        ..add(const EventInviteWithdrawRequested('i_2'));
      await _settle();

      expect(states, isEmpty);
      expect(server.writes, isEmpty);
    });

    test('with no viewer, no row is revoked or withdrawn: whose it is '
        "can't be told", () async {
      final bloc = await loaded([mine('i_1')], viewerUserId: null);
      final states = record(bloc);

      bloc
        ..add(const EventInviteRevokeRequested('i_1'))
        ..add(const EventInviteWithdrawRequested('i_1'));
      await _settle();

      expect(states, isEmpty);
      expect(server.writes, isEmpty);
    });

    test('a row no longer listed is not revoked', () async {
      final bloc = await loaded([theirs('i_1')]);

      bloc.add(const EventInviteRevokeRequested('i_gone'));
      await _settle();

      expect(server.writes, isEmpty);
    });

    test('a 409 INVITE_NOT_OUTSTANDING on revoke reports refused and reads '
        'again', () async {
      var reads = 0;
      final error = inviteRefused(
        409,
        code: InviteRefusedException.inviteNotOutstanding,
      );
      server
        ..onFetch = ((_, _, _) async => invitePageOf([
          // Answered meanwhile, so the second read no longer lists it.
          if (++reads == 1) theirs('i_1'),
          theirs('i_2'),
        ]))
        ..onRevoke = ((_) async => throw error);
      final bloc = build()..add(const EventInvitesLoadRequested());
      addTearDown(bloc.close);
      await _settle();

      bloc.add(const EventInviteRevokeRequested('i_1'));
      await _settle();

      expect(server.calls, [_read, 'revoke(e1, i_1)', _read]);
      expect(ids(bloc), ['i_2']);
      expect(
        ready(bloc).outcome,
        EventInviteOutcome(
          write: EventInviteWrite.revoke,
          result: InviteAnswerResult.refused,
          name: 'Invitee i_1',
          error: error,
        ),
      );
    });

    test('a failed revoke keeps the row and reads nothing again', () async {
      server.onRevoke = (_) async => throw inviteOffline();
      final bloc = await loaded([theirs('i_1')]);

      bloc.add(const EventInviteRevokeRequested('i_1'));
      await _settle();

      expect(server.calls, [_read, 'revoke(e1, i_1)']);
      expect(ids(bloc), ['i_1']);
      expect(ready(bloc).busy, isEmpty);
      expect(ready(bloc).outcome?.result, InviteAnswerResult.failed);
    });

    test('revokes run one at a time', () async {
      final first = Completer<PartyInvite>();
      final second = Completer<PartyInvite>();
      server.onRevoke = (id) => id == 'i_1' ? first.future : second.future;
      final bloc = await loaded([theirs('i_1'), theirs('i_2')]);

      bloc
        ..add(const EventInviteRevokeRequested('i_1'))
        ..add(const EventInviteRevokeRequested('i_2'));
      await _settle();
      expect(server.writes, ['revoke(e1, i_1)']);
      expect(ready(bloc).busy, {'i_1'});

      first.complete(theirs('i_1', status: HouseholdInviteStatus.revoked));
      await _settle();
      expect(server.writes, ['revoke(e1, i_1)', 'revoke(e1, i_2)']);
      expect(ready(bloc).busy, {'i_2'});

      second.complete(theirs('i_2', status: HouseholdInviteStatus.revoked));
      await _settle();
      expect(ids(bloc), isEmpty);
      expect(ready(bloc).busy, isEmpty);
    });
  });

  test('dismissing the outcome clears it', () async {
    server.onSend = (_, _) async => throw inviteOffline();
    final bloc = hidden()..add(sendTo('Avery'));
    await _settle();
    expect((bloc.state as EventInvitesHidden).outcome, isNotNull);

    bloc.add(const EventInvitesOutcomeDismissed());
    await _settle();

    expect(bloc.state, const EventInvitesHidden());
  });
}
