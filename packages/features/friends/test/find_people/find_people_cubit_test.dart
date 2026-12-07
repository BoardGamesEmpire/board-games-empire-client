import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:friends/friends.dart';
import 'package:friends/src/find_people/find_people_cubit.dart';
import 'package:friends/src/find_people/find_people_state.dart';
import 'package:models/domain.dart';

import '../support/fake_friendship_remote.dart';
import '../support/watched_store.dart';

const _read = 'fetchFriendships(1, 100)';

/// Someone a search found.
UserSummary _person(String id) => UserSummary(id: id, username: id);

/// The row between [me] and [other], with [me] as the requester if
/// [iAsked].
Friendship _row(
  String id,
  String other, {
  required FriendshipStatus status,
  bool iAsked = true,
}) => friendship(
  id,
  requester: iAsked ? me : other,
  addressee: iAsked ? other : me,
  status: status,
);

void main() {
  late FakeFriendshipRemote remote;
  late FriendshipStore store;

  setUp(() {
    remote = FakeFriendshipRemote();
    store = FriendshipStore(remote: remote, userId: me);
  });

  tearDown(() => store.dispose());

  /// Reads [rows] into the store, then forgets the calls that took.
  Future<void> loaded(List<Friendship> rows) async {
    remote.listing(rows);
    await store.refresh();
    remote.calls.clear();
  }

  /// Lets the read the cubit makes on creation land.
  Future<void> settled(FindPeopleCubit _) => pumpEventQueue();

  final ann = _person('u_ann');
  final sentToAnn = _row(
    'f_ann',
    'u_ann',
    status: FriendshipStatus.pending,
  );
  final annFriends = _row('f_ann', 'u_ann', status: FriendshipStatus.accepted);

  group('creation', () {
    blocTest<FindPeopleCubit, FindPeopleState>(
      'reads the list, and is ready once it lands',
      setUp: () => remote.listing([annFriends]),
      build: () {
        final cubit = FindPeopleCubit(store: store);
        // The read is out before the first state is made.
        expect(
          cubit.state,
          const FindPeopleState(
            me: me,
            snapshot: FriendshipSnapshot(reading: true),
          ),
        );
        expect(cubit.state.ready, isFalse);
        return cubit;
      },
      expect: () => [
        FindPeopleState(
          me: me,
          snapshot: FriendshipSnapshot(rows: [annFriends]),
        ),
      ],
      verify: (cubit) {
        expect(cubit.state.ready, isTrue);
        expect(remote.calls, [_read]);
      },
    );

    test('starts from the list another screen already read', () async {
      await loaded([annFriends]);

      final cubit = FindPeopleCubit(store: store);
      addTearDown(cubit.close);

      expect(cubit.state.ready, isTrue);
      expect(cubit.state.relationTo('u_ann'), FriendRelation.friends);
    });

    // The screen's first frame is built from the first state, before the
    // store's next snapshot arrives: it must not show a failure the read
    // it just started may clear.
    test('after a failed first read, starts out reading, not failed', () async {
      remote.onFetchFriendships = (_, _) async => throw transient();
      await store.refresh();
      expect(store.current.failed, isTrue);

      final cubit = FindPeopleCubit(store: store);
      addTearDown(cubit.close);

      expect(cubit.state.ready, isFalse);
      expect(cubit.state.friendsLoadFailed, isFalse);
    });
  });

  group('relationTo', () {
    blocTest<FindPeopleCubit, FindPeopleState>(
      'covers all five relations',
      setUp: () => loaded([
        annFriends,
        _row('f_bo', 'u_bo', status: FriendshipStatus.pending),
        _row(
          'f_cy',
          'u_cy',
          status: FriendshipStatus.pending,
          iAsked: false,
        ),
        _row(
          'f_di',
          'u_di',
          status: FriendshipStatus.blocked,
          iAsked: false,
        ),
        _row('f_ed', 'u_ed', status: FriendshipStatus.declined),
        _row('f_flo', 'u_flo', status: FriendshipStatus.withdrawn),
      ]),
      build: () => FindPeopleCubit(store: store),
      act: settled,
      verify: (cubit) {
        final state = cubit.state;
        expect(
          {
            for (final id in [
              'u_ann',
              'u_bo',
              'u_cy',
              'u_di',
              'u_ed',
              'u_flo',
              'u_nobody',
            ])
              id: state.relationTo(id),
          },
          {
            'u_ann': FriendRelation.friends,
            'u_bo': FriendRelation.requestSent,
            'u_cy': FriendRelation.requestReceived,
            'u_di': FriendRelation.unavailable,
            'u_ed': FriendRelation.none,
            'u_flo': FriendRelation.none,
            'u_nobody': FriendRelation.none,
          },
        );
      },
    );
  });

  group('while the list is not loaded', () {
    test('ready is false, and only a failed read with no retry out is '
        'friendsLoadFailed', () {
      const reading = FindPeopleState(
        me: me,
        snapshot: FriendshipSnapshot(reading: true),
      );
      const failed = FindPeopleState(
        me: me,
        snapshot: FriendshipSnapshot(failed: true),
      );
      const retrying = FindPeopleState(
        me: me,
        snapshot: FriendshipSnapshot(failed: true, reading: true),
      );
      final staleAfterFailure = FindPeopleState(
        me: me,
        snapshot: FriendshipSnapshot(rows: [annFriends], failed: true),
      );

      expect(
        [reading.ready, reading.friendsLoadFailed],
        [false, false],
      );
      expect([failed.ready, failed.friendsLoadFailed], [false, true]);
      expect([retrying.ready, retrying.friendsLoadFailed], [false, false]);
      expect(
        [staleAfterFailure.ready, staleAfterFailure.friendsLoadFailed],
        [true, false],
      );
    });

    test('staleAfterFailure is a failed read, no retry out, over a list '
        'read before', () {
      FindPeopleState over(FriendshipSnapshot snapshot) =>
          FindPeopleState(me: me, snapshot: snapshot);

      expect(
        over(FriendshipSnapshot(rows: [annFriends], failed: true))
            .staleAfterFailure,
        isTrue,
      );
      expect(
        over(
          FriendshipSnapshot(rows: [annFriends], failed: true, reading: true),
        ).staleAfterFailure,
        isFalse,
      );
      expect(
        over(FriendshipSnapshot(rows: [annFriends])).staleAfterFailure,
        isFalse,
      );
      expect(
        over(const FriendshipSnapshot(failed: true)).staleAfterFailure,
        isFalse,
      );
    });

    blocTest<FindPeopleCubit, FindPeopleState>(
      'after a failed read, act sends nothing, and a retry that lands makes '
      'it ready',
      setUp: () {
        remote
          ..onFetchFriendships = ((_, _) async => throw transient())
          ..onSendRequest = (_) async => sentToAnn;
      },
      build: () => FindPeopleCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        expect(cubit.state.ready, isFalse);
        expect(cubit.state.friendsLoadFailed, isTrue);

        await cubit.act(FriendVerb.send, ann);
        expect(cubit.state.busy, isEmpty);

        remote.listing([]);
        await cubit.retry();
        await pumpEventQueue();
      },
      verify: (cubit) {
        expect(cubit.state.ready, isTrue);
        expect(cubit.state.friendsLoadFailed, isFalse);
        expect(cubit.state.relationTo('u_ann'), FriendRelation.none);
        expect(remote.calls, [_read, _read]);
      },
    );
  });

  group('acting', () {
    blocTest<FindPeopleCubit, FindPeopleState>(
      'send marks the person busy, then shows the request sent',
      setUp: () async {
        await loaded([]);
        remote.onSendRequest = (_) async => sentToAnn;
      },
      build: () => FindPeopleCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        await cubit.act(FriendVerb.send, ann);
      },
      skip: 1,
      expect: () => [
        const FindPeopleState(
          me: me,
          snapshot: FriendshipSnapshot(rows: []),
          busy: {'u_ann'},
        ),
        FindPeopleState(
          me: me,
          snapshot: FriendshipSnapshot(rows: [sentToAnn]),
          busy: const {'u_ann'},
        ),
        FindPeopleState(
          me: me,
          snapshot: FriendshipSnapshot(rows: [sentToAnn]),
          outcome: FindPeopleOutcome(
            verb: FriendVerb.send,
            person: ann,
            result: const FriendActionDone(),
          ),
        ),
      ],
      verify: (cubit) {
        expect(cubit.state.relationTo('u_ann'), FriendRelation.requestSent);
        expect(remote.calls, [_read, 'sendRequest(u_ann)']);
      },
    );

    blocTest<FindPeopleCubit, FindPeopleState>(
      'a refused send says so, and shows where things stand now',
      setUp: () async {
        await loaded([]);
        remote.onSendRequest = (_) async {
          // They had sent one first, and the server accepted it for us.
          remote.listing([annFriends]);
          throw refused(409);
        };
      },
      build: () => FindPeopleCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        await cubit.act(FriendVerb.send, ann);
      },
      verify: (cubit) {
        expect(
          cubit.state.outcome,
          FindPeopleOutcome(
            verb: FriendVerb.send,
            person: ann,
            result: FriendActionRefused(FriendRefusal.changed, now: annFriends),
          ),
        );
        expect(cubit.state.relationTo('u_ann'), FriendRelation.friends);
        expect(cubit.state.busy, isEmpty);
        expect(remote.calls, [_read, 'sendRequest(u_ann)', _read]);
      },
    );

    blocTest<FindPeopleCubit, FindPeopleState>(
      'a second action on a busy person makes no second call',
      setUp: () => loaded([]),
      build: () => FindPeopleCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        final held = Completer<Friendship>();
        remote.onSendRequest = (_) => held.future;

        final first = cubit.act(FriendVerb.send, ann);
        await cubit.act(FriendVerb.send, ann);
        await cubit.act(FriendVerb.withdraw, ann);
        expect(cubit.state.busy, {'u_ann'});

        held.complete(sentToAnn);
        await first;
      },
      verify: (cubit) {
        expect(remote.calls, [_read, 'sendRequest(u_ann)']);
        expect(cubit.state.busy, isEmpty);
      },
    );

    blocTest<FindPeopleCubit, FindPeopleState>(
      'actions on two people run side by side',
      setUp: () => loaded([]),
      build: () => FindPeopleCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        final held = Completer<void>();
        remote.onSendRequest = (id) async {
          await held.future;
          return _row('f_$id', id, status: FriendshipStatus.pending);
        };

        final both = [
          cubit.act(FriendVerb.send, ann),
          cubit.act(FriendVerb.send, _person('u_bo')),
        ];
        expect(cubit.state.busy, {'u_ann', 'u_bo'});

        held.complete();
        await Future.wait(both);
      },
      verify: (cubit) {
        expect(remote.calls, [
          _read,
          'sendRequest(u_ann)',
          'sendRequest(u_bo)',
        ]);
        expect(cubit.state.busy, isEmpty);
        expect(cubit.state.relationTo('u_ann'), FriendRelation.requestSent);
        expect(cubit.state.relationTo('u_bo'), FriendRelation.requestSent);
      },
    );

    blocTest<FindPeopleCubit, FindPeopleState>(
      'withdraw takes back the request between you',
      setUp: () async {
        await loaded([sentToAnn]);
        remote.onWithdraw = (_) async =>
            sentToAnn.copyWith(status: FriendshipStatus.withdrawn);
      },
      build: () => FindPeopleCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        await cubit.act(FriendVerb.withdraw, ann);
      },
      verify: (cubit) {
        expect(cubit.state.relationTo('u_ann'), FriendRelation.none);
        expect(cubit.state.outcome?.verb, FriendVerb.withdraw);
        expect(cubit.state.outcome?.person, ann);
        expect(remote.calls, [_read, 'withdraw(f_ann)']);
      },
    );

    blocTest<FindPeopleCubit, FindPeopleState>(
      'accept takes the request they made',
      setUp: () async {
        final theirs = _row(
          'f_ann',
          'u_ann',
          status: FriendshipStatus.pending,
          iAsked: false,
        );
        await loaded([theirs]);
        remote.onAccept = (_) async =>
            theirs.copyWith(status: FriendshipStatus.accepted);
      },
      build: () => FindPeopleCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        await cubit.act(FriendVerb.accept, ann);
      },
      verify: (cubit) {
        expect(cubit.state.relationTo('u_ann'), FriendRelation.friends);
        expect(
          cubit.state.outcome?.result,
          const FriendActionDone(),
        );
        expect(remote.calls, [_read, 'accept(f_ann)']);
      },
    );

    blocTest<FindPeopleCubit, FindPeopleState>(
      'withdraw or accept with no row between you sends nothing',
      setUp: () => loaded([]),
      build: () => FindPeopleCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        await cubit.act(FriendVerb.withdraw, ann);
        await cubit.act(FriendVerb.accept, ann);
      },
      skip: 1,
      expect: () => <FindPeopleState>[],
      verify: (_) => expect(remote.calls, [_read]),
    );

    blocTest<FindPeopleCubit, FindPeopleState>(
      'decline and remove are not actions on this screen, and send nothing',
      setUp: () => loaded([
        annFriends,
        _row(
          'f_bo',
          'u_bo',
          status: FriendshipStatus.pending,
          iAsked: false,
        ),
      ]),
      build: () => FindPeopleCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        await cubit.act(FriendVerb.remove, ann);
        await cubit.act(FriendVerb.decline, _person('u_bo'));
      },
      skip: 1,
      expect: () => <FindPeopleState>[],
      verify: (_) => expect(remote.calls, [_read]),
    );

    blocTest<FindPeopleCubit, FindPeopleState>(
      'a failed action frees the person and says so',
      setUp: () async {
        await loaded([]);
        remote.onSendRequest = (_) async => throw transient(status: 503);
      },
      build: () => FindPeopleCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        await cubit.act(FriendVerb.send, ann);
      },
      verify: (cubit) {
        expect(cubit.state.outcome?.result, isA<FriendActionFailed>());
        expect(cubit.state.busy, isEmpty);
        expect(cubit.state.relationTo('u_ann'), FriendRelation.none);
      },
    );

    blocTest<FindPeopleCubit, FindPeopleState>(
      'dismissing the outcome clears it',
      setUp: () async {
        await loaded([]);
        remote.onSendRequest = (_) async => sentToAnn;
      },
      build: () => FindPeopleCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        await cubit.act(FriendVerb.send, ann);
        cubit.outcomeDismissed();
      },
      verify: (cubit) => expect(cubit.state.outcome, isNull),
    );
  });

  group('closing', () {
    late WatchedStore watched;

    blocTest<FindPeopleCubit, FindPeopleState>(
      'stops listening to the store',
      setUp: () {
        watched = WatchedStore(remote: remote);
        remote.listing([]);
      },
      build: () => FindPeopleCubit(store: watched),
      act: (_) => expect(watched.listeners, 1),
      verify: (_) => expect(watched.listeners, 0),
      tearDown: () => watched.dispose(),
    );

    blocTest<FindPeopleCubit, FindPeopleState>(
      'an action that answers after the close emits nothing',
      setUp: () => loaded([]),
      build: () => FindPeopleCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        final held = Completer<Friendship>();
        remote.onSendRequest = (_) => held.future;

        final pending = cubit.act(FriendVerb.send, ann);
        await cubit.close();
        held.complete(sentToAnn);
        await pending;
      },
      // The list the read made on creation, then the busy mark.
      skip: 2,
      expect: () => <FindPeopleState>[],
    );

    test('nothing goes out after the close', () async {
      await loaded([]);
      final cubit = FindPeopleCubit(store: store);
      await pumpEventQueue();
      await cubit.close();
      remote.calls.clear();

      await cubit.act(FriendVerb.send, ann);
      await cubit.retry();
      cubit.outcomeDismissed();

      expect(remote.calls, isEmpty);
    });
  });
}
