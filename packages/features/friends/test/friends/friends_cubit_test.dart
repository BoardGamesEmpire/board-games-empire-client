import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:friends/friends.dart';
import 'package:friends/src/friends/friends_cubit.dart';
import 'package:friends/src/friends/friends_state.dart';
import 'package:models/domain.dart';

import '../support/fake_friendship_remote.dart';
import '../support/watched_store.dart';

const _read = 'fetchFriendships(1, 100)';

/// An accepted friendship with [other], who goes by [displayName] if given.
Friendship _friend(
  String id,
  String other, {
  String? displayName,
  bool iAsked = true,
  DateTime? respondedAt,
  DateTime? updatedAt,
}) {
  final row = friendship(
    id,
    requester: iAsked ? me : other,
    addressee: iAsked ? other : me,
    status: FriendshipStatus.accepted,
  );
  final named = UserSummary(
    id: other,
    username: other,
    displayName: displayName,
  );
  return row.copyWith(
    requester: iAsked ? row.requester : named,
    addressee: iAsked ? named : row.addressee,
    respondedAt: respondedAt,
    updatedAt: updatedAt ?? row.updatedAt,
  );
}

/// A pending request [me] made to [other] ([iAsked]) or [other] made to
/// [me], last sent on [day] of December. Its row was made on [madeOn], by
/// default that day too: a request sent again after a decline or a
/// withdrawal reuses the row, which keeps when it was first made.
Friendship _pending(
  String id,
  String other, {
  required bool iAsked,
  int day = 1,
  DateTime? madeOn,
}) =>
    friendship(
      id,
      requester: iAsked ? me : other,
      addressee: iAsked ? other : me,
    ).copyWith(
      createdAt: madeOn ?? DateTime.utc(2026, 12, day),
      updatedAt: DateTime.utc(2026, 12, day),
    );

List<String> _ids(List<Friendship> rows) => [for (final row in rows) row.id];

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
  Future<void> settled(FriendsCubit _) => pumpEventQueue();

  final alice = _friend('f_alice', 'u_alice', displayName: 'Alice Smith');
  final bob = _friend('f_bob', 'u_bob', displayName: 'Bob', iAsked: false);
  final carol = _friend('f_carol', 'carol');

  group('creation', () {
    blocTest<FriendsCubit, FriendsState>(
      'reads the list, and shows it once it lands',
      setUp: () => remote.listing([alice]),
      build: () {
        final cubit = FriendsCubit(store: store);
        // The read is out before the first state is made.
        expect(
          cubit.state,
          const FriendsState(
            me: me,
            snapshot: FriendshipSnapshot(reading: true),
          ),
        );
        return cubit;
      },
      expect: () => [
        FriendsState(
          me: me,
          snapshot: FriendshipSnapshot(rows: [alice]),
        ),
      ],
      verify: (_) => expect(remote.calls, [_read]),
    );

    test('starts from the list another screen already read', () async {
      await loaded([alice]);

      final cubit = FriendsCubit(store: store);
      addTearDown(cubit.close);

      expect(cubit.state.me, me);
      expect(cubit.state.friends, [alice]);
    });

    // The screen's first frame is built from the first state, before the
    // store's next snapshot arrives: it must not show a failure the read
    // it just started may clear.
    test('after a failed first read, starts out loading, not failed', () async {
      remote.onFetchFriendships = (_, _) async => throw transient();
      await store.refresh();
      expect(store.current.failed, isTrue);

      final cubit = FriendsCubit(store: store);
      addTearDown(cubit.close);

      expect(cubit.state.loading, isTrue);
      expect(cubit.state.loadFailed, isFalse);
    });

    test('after a failed read over a list, starts out without the stale '
        'banner', () async {
      await loaded([alice]);
      remote.onFetchFriendships = (_, _) async => throw transient();
      await store.refresh();
      expect(store.current.failed, isTrue);

      final cubit = FriendsCubit(store: store);
      addTearDown(cubit.close);

      expect(cubit.state.staleAfterFailure, isFalse);
      expect(cubit.state.friends, [alice]);
    });
  });

  group('the three lists', () {
    blocTest<FriendsCubit, FriendsState>(
      'split a mixed list, and leave out declined, withdrawn and blocked '
      'rows',
      setUp: () => loaded([
        alice,
        bob,
        _pending('f_in_old', 'u_in_old', iAsked: false, day: 2),
        _pending('f_in_new', 'u_in_new', iAsked: false, day: 3),
        _pending('f_out_old', 'u_out_old', iAsked: true, day: 2),
        _pending('f_out_new', 'u_out_new', iAsked: true, day: 3),
        for (final status in [
          FriendshipStatus.declined,
          FriendshipStatus.withdrawn,
          FriendshipStatus.blocked,
        ]) ...[
          friendship(
            'f_${status.name}_mine',
            addressee: 'u_${status.name}a',
            status: status,
          ),
          friendship(
            'f_${status.name}_theirs',
            requester: 'u_${status.name}b',
            addressee: me,
            status: status,
          ),
        ],
      ]),
      build: () => FriendsCubit(store: store),
      act: settled,
      verify: (cubit) {
        final state = cubit.state;
        expect(_ids(state.friends), ['f_alice', 'f_bob']);
        expect(_ids(state.incoming), ['f_in_new', 'f_in_old']);
        expect(_ids(state.sent), ['f_out_new', 'f_out_old']);
        expect(
          [for (final tab in FriendsTab.values) state.countOf(tab)],
          [2, 2, 2],
        );
        expect(state.rowsOf(FriendsTab.incoming), state.incoming);
      },
    );

    // The server reuses a declined or withdrawn row for a new request, so
    // its createdAt is the first request's (#1213).
    blocTest<FriendsCubit, FriendsState>(
      'list a request sent again by when it was sent again',
      setUp: () => loaded([
        _pending('f_in_month', 'u_in_month', iAsked: false, day: 2),
        _pending(
          'f_in_again',
          'u_in_again',
          iAsked: false,
          day: 3,
          madeOn: DateTime.utc(2026, 3),
        ),
        _pending('f_out_month', 'u_out_month', iAsked: true, day: 2),
        _pending(
          'f_out_again',
          'u_out_again',
          iAsked: true,
          day: 3,
          madeOn: DateTime.utc(2026, 3),
        ),
      ]),
      build: () => FriendsCubit(store: store),
      act: settled,
      verify: (cubit) {
        expect(_ids(cubit.state.incoming), ['f_in_again', 'f_in_month']);
        expect(_ids(cubit.state.sent), ['f_out_again', 'f_out_month']);
      },
    );

    test('are empty, and loading, before the first read lands', () {
      const state = FriendsState(
        me: me,
        snapshot: FriendshipSnapshot(reading: true),
      );

      expect(state.friends, isEmpty);
      expect(state.incoming, isEmpty);
      expect(state.sent, isEmpty);
      expect(state.loading, isTrue);
      expect(state.loadFailed, isFalse);
    });

    test('a failed first read is failed until a retry goes out', () {
      const failed = FriendsState(
        me: me,
        snapshot: FriendshipSnapshot(failed: true),
      );
      const retrying = FriendsState(
        me: me,
        snapshot: FriendshipSnapshot(failed: true, reading: true),
      );

      expect([failed.loading, failed.loadFailed], [false, true]);
      expect([retrying.loading, retrying.loadFailed], [true, false]);
    });

    test('a failed read over a list is stale until a retry goes out', () {
      final stale = FriendsState(
        me: me,
        snapshot: FriendshipSnapshot(rows: [alice], failed: true),
      );
      final retrying = FriendsState(
        me: me,
        snapshot: FriendshipSnapshot(
          rows: [alice],
          failed: true,
          reading: true,
        ),
      );

      expect([stale.loading, stale.staleAfterFailure], [false, true]);
      expect([retrying.loading, retrying.staleAfterFailure], [false, false]);
    });
  });

  group('the filter', () {
    blocTest<FriendsCubit, FriendsState>(
      'matches a display name, trimmed and in any case',
      setUp: () => loaded([alice, bob, carol]),
      build: () => FriendsCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        cubit.queryChanged('  aLiCe ');
      },
      verify: (cubit) {
        expect(cubit.state.friends, [alice]);
        expect(cubit.state.countOf(FriendsTab.friends), 3);
      },
    );

    blocTest<FriendsCubit, FriendsState>(
      'matches a username in any case',
      setUp: () => loaded([alice, bob, carol]),
      build: () => FriendsCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        cubit.queryChanged('U_BO');
      },
      verify: (cubit) => expect(cubit.state.friends, [bob]),
    );

    blocTest<FriendsCubit, FriendsState>(
      'leaves the requests alone',
      setUp: () => loaded([
        alice,
        _pending('f_in', 'u_in', iAsked: false),
        _pending('f_out', 'u_out', iAsked: true),
      ]),
      build: () => FriendsCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        cubit.queryChanged('nobody');
      },
      verify: (cubit) {
        expect(cubit.state.friends, isEmpty);
        expect(_ids(cubit.state.incoming), ['f_in']);
        expect(_ids(cubit.state.sent), ['f_out']);
      },
    );
  });

  group('the sorts', () {
    // "alice" twice: once as a display name, once as a username.
    final zed = _friend(
      'f_zed',
      'u_zed',
      displayName: 'alice',
      respondedAt: DateTime.utc(2026, 12, 2),
    );
    final lowerAlice = _friend(
      'f_lower',
      'alice',
      updatedAt: DateTime.utc(2026, 12, 4),
    );
    final bobLatest = _friend(
      'f_bob',
      'u_bob',
      displayName: 'Bob',
      respondedAt: DateTime.utc(2026, 12, 3),
      updatedAt: DateTime.utc(2026, 12, 5),
    );
    final upperAlice = _friend(
      'f_upper',
      'u_upper',
      displayName: 'Alice Smith',
      respondedAt: DateTime.utc(2026, 12),
    );

    blocTest<FriendsCubit, FriendsState>(
      'by name: by the name shown in any case, then by username',
      setUp: () => loaded([bobLatest, zed, upperAlice, lowerAlice]),
      build: () => FriendsCubit(store: store),
      act: settled,
      verify: (cubit) => expect(
        _ids(cubit.state.friends),
        ['f_lower', 'f_zed', 'f_upper', 'f_bob'],
      ),
    );

    blocTest<FriendsCubit, FriendsState>(
      'recently added: by when the request was accepted, else last change, '
      'newest first',
      setUp: () => loaded([bobLatest, zed, upperAlice, lowerAlice]),
      build: () => FriendsCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        cubit.sortChanged(FriendsSort.recentlyAdded);
      },
      verify: (cubit) => expect(
        _ids(cubit.state.friends),
        ['f_lower', 'f_bob', 'f_zed', 'f_upper'],
      ),
    );

    // Bloc drops an emit equal to the state it has, so this holds with or
    // without the cubit's own check: it covers bloc's dedupe of a choice
    // that changes nothing, not that check.
    blocTest<FriendsCubit, FriendsState>(
      'a sort or a filter already in place emits nothing (bloc dedupes it)',
      setUp: () => loaded([alice]),
      build: () => FriendsCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        cubit
          ..sortChanged(FriendsSort.name)
          ..queryChanged('');
      },
      // The list the read made on creation lands, and nothing after it.
      skip: 1,
      expect: () => <FriendsState>[],
    );
  });

  group('acting', () {
    blocTest<FriendsCubit, FriendsState>(
      'remove marks the row busy, then drops it and says it was done',
      setUp: () async {
        await loaded([alice, bob]);
        remote.onRemove = (_) async {};
      },
      build: () => FriendsCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        await cubit.act(FriendVerb.remove, alice);
      },
      skip: 1,
      expect: () => [
        FriendsState(
          me: me,
          snapshot: FriendshipSnapshot(rows: [alice, bob]),
          busy: const {'f_alice'},
        ),
        FriendsState(
          me: me,
          snapshot: FriendshipSnapshot(rows: [bob]),
          busy: const {'f_alice'},
        ),
        FriendsState(
          me: me,
          snapshot: FriendshipSnapshot(rows: [bob]),
          outcome: FriendsOutcome(
            verb: FriendVerb.remove,
            person: alice.otherThan(me),
            result: const FriendActionDone(),
          ),
        ),
      ],
      verify: (_) => expect(remote.calls, [_read, 'remove(f_alice)']),
    );

    blocTest<FriendsCubit, FriendsState>(
      'accept moves the row to the friends list',
      setUp: () async {
        final incoming = _pending('f_in', 'u_in', iAsked: false);
        await loaded([incoming]);
        remote.onAccept = (_) async =>
            incoming.copyWith(status: FriendshipStatus.accepted);
      },
      build: () => FriendsCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        await cubit.act(FriendVerb.accept, cubit.state.incoming.single);
      },
      verify: (cubit) {
        expect(cubit.state.incoming, isEmpty);
        expect(_ids(cubit.state.friends), ['f_in']);
        expect(cubit.state.outcome?.person.id, 'u_in');
        expect(remote.calls, [_read, 'accept(f_in)']);
      },
    );

    blocTest<FriendsCubit, FriendsState>(
      'decline drops the request',
      setUp: () async {
        final incoming = _pending('f_in', 'u_in', iAsked: false);
        await loaded([incoming]);
        remote.onDecline = (_) async =>
            incoming.copyWith(status: FriendshipStatus.declined);
      },
      build: () => FriendsCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        await cubit.act(FriendVerb.decline, cubit.state.incoming.single);
      },
      verify: (cubit) {
        expect(cubit.state.incoming, isEmpty);
        expect(cubit.state.friends, isEmpty);
        expect(cubit.state.outcome?.verb, FriendVerb.decline);
        expect(remote.calls, [_read, 'decline(f_in)']);
      },
    );

    blocTest<FriendsCubit, FriendsState>(
      'a second action on a busy row makes no second call',
      setUp: () => loaded([alice]),
      build: () => FriendsCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        final held = Completer<void>();
        remote.onRemove = (_) => held.future;

        final first = cubit.act(FriendVerb.remove, alice);
        await cubit.act(FriendVerb.remove, alice);
        await cubit.act(FriendVerb.decline, alice);
        expect(cubit.state.busy, {'f_alice'});

        held.complete();
        await first;
      },
      verify: (cubit) {
        expect(remote.calls, [_read, 'remove(f_alice)']);
        expect(cubit.state.busy, isEmpty);
      },
    );

    blocTest<FriendsCubit, FriendsState>(
      'actions on two rows run side by side',
      setUp: () => loaded([alice, bob]),
      build: () => FriendsCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        final held = Completer<void>();
        remote.onRemove = (_) => held.future;

        final both = [
          cubit.act(FriendVerb.remove, alice),
          cubit.act(FriendVerb.remove, bob),
        ];
        expect(cubit.state.busy, {'f_alice', 'f_bob'});

        held.complete();
        await Future.wait(both);
      },
      verify: (cubit) {
        expect(remote.calls, [_read, 'remove(f_alice)', 'remove(f_bob)']);
        expect(cubit.state.busy, isEmpty);
        expect(cubit.state.friends, isEmpty);
      },
    );

    blocTest<FriendsCubit, FriendsState>(
      'a refused withdraw says so, with the row as it stands now',
      setUp: () async {
        final sent = _pending('f_out', 'u_out', iAsked: true);
        await loaded([sent]);
        remote.onWithdraw = (_) async {
          // They accepted it meanwhile.
          remote.listing([sent.copyWith(status: FriendshipStatus.accepted)]);
          throw refused(409);
        };
      },
      build: () => FriendsCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        await cubit.act(FriendVerb.withdraw, cubit.state.sent.single);
      },
      verify: (cubit) {
        final now = _pending(
          'f_out',
          'u_out',
          iAsked: true,
        ).copyWith(status: FriendshipStatus.accepted);
        expect(
          cubit.state.outcome,
          FriendsOutcome(
            verb: FriendVerb.withdraw,
            person: const UserSummary(id: 'u_out', username: 'u_out'),
            result: FriendActionRefused(FriendRefusal.changed, now: now),
          ),
        );
        expect(cubit.state.busy, isEmpty);
        expect(cubit.state.sent, isEmpty);
        expect(cubit.state.friends, [now]);
        expect(remote.calls, [_read, 'withdraw(f_out)', _read]);
      },
    );

    blocTest<FriendsCubit, FriendsState>(
      'a failed action frees the row and says so',
      setUp: () async {
        await loaded([alice]);
        remote.onRemove = (_) async => throw transient(status: 503);
      },
      build: () => FriendsCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        await cubit.act(FriendVerb.remove, alice);
      },
      verify: (cubit) {
        expect(cubit.state.outcome?.result, isA<FriendActionFailed>());
        expect(cubit.state.busy, isEmpty);
        expect(cubit.state.friends, [alice]);
      },
    );

    blocTest<FriendsCubit, FriendsState>(
      'send is not an action on this screen, and sends nothing',
      setUp: () => loaded([_pending('f_out', 'u_out', iAsked: true)]),
      build: () => FriendsCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        await cubit.act(FriendVerb.send, cubit.state.sent.single);
      },
      skip: 1,
      expect: () => <FriendsState>[],
      verify: (_) => expect(remote.calls, [_read]),
    );

    blocTest<FriendsCubit, FriendsState>(
      'a new action leaves the last outcome until it answers',
      setUp: () async {
        await loaded([alice, bob]);
        remote.onRemove = (_) async {};
      },
      build: () => FriendsCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        await cubit.act(FriendVerb.remove, alice);
        final first = cubit.state.outcome;
        final held = Completer<void>();
        remote.onRemove = (_) => held.future;

        final second = cubit.act(FriendVerb.remove, bob);
        expect(cubit.state.outcome, first);

        held.complete();
        await second;
      },
      verify: (cubit) => expect(cubit.state.outcome?.person.id, 'u_bob'),
    );

    blocTest<FriendsCubit, FriendsState>(
      'dismissing the outcome clears it',
      setUp: () async {
        await loaded([alice]);
        remote.onRemove = (_) async {};
      },
      build: () => FriendsCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        await cubit.act(FriendVerb.remove, alice);
        cubit.outcomeDismissed();
      },
      verify: (cubit) => expect(cubit.state.outcome, isNull),
    );
  });

  group('retry', () {
    blocTest<FriendsCubit, FriendsState>(
      'reads the list again',
      setUp: () =>
          remote.onFetchFriendships = (_, _) async => throw transient(),
      build: () => FriendsCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        expect(cubit.state.loadFailed, isTrue);

        remote.listing([alice]);
        await cubit.retry();
      },
      verify: (cubit) {
        expect(cubit.state.friends, [alice]);
        expect(cubit.state.loadFailed, isFalse);
        expect(remote.calls, [_read, _read]);
      },
    );
  });

  group('closing', () {
    late WatchedStore watched;

    blocTest<FriendsCubit, FriendsState>(
      'stops listening to the store',
      setUp: () {
        watched = WatchedStore(remote: remote);
        remote.listing([alice]);
      },
      build: () => FriendsCubit(store: watched),
      act: (_) => expect(watched.listeners, 1),
      verify: (_) => expect(watched.listeners, 0),
      tearDown: () => watched.dispose(),
    );

    blocTest<FriendsCubit, FriendsState>(
      'an action that answers after the close emits nothing',
      setUp: () => loaded([alice]),
      build: () => FriendsCubit(store: store),
      act: (cubit) async {
        await settled(cubit);
        final held = Completer<void>();
        remote.onRemove = (_) => held.future;

        final pending = cubit.act(FriendVerb.remove, alice);
        await cubit.close();
        held.complete();
        await pending;
      },
      skip: 2,
      expect: () => <FriendsState>[],
    );

    test('nothing goes out after the close', () async {
      await loaded([alice]);
      final cubit = FriendsCubit(store: store);
      await pumpEventQueue();
      await cubit.close();
      remote.calls.clear();

      await cubit.act(FriendVerb.remove, alice);
      await cubit.retry();
      cubit
        ..queryChanged('a')
        ..sortChanged(FriendsSort.recentlyAdded)
        ..outcomeDismissed();

      expect(remote.calls, isEmpty);
    });
  });
}
