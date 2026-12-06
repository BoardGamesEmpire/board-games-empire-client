import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:friends/friends.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

import '../support/fake_friendship_remote.dart';

const _read = 'fetchFriendships(1, 100)';

void main() {
  late FakeFriendshipRemote remote;
  late FriendshipStore store;
  late List<FriendshipSnapshot> emitted;
  late StreamSubscription<FriendshipSnapshot> subscription;

  setUp(() {
    remote = FakeFriendshipRemote();
    store = FriendshipStore(remote: remote, userId: me);
    emitted = [];
    subscription = store.changes.listen(emitted.add);
  });

  tearDown(() async {
    await subscription.cancel();
    await store.dispose();
  });

  /// Reads [rows] into the store, then forgets the calls and emissions that
  /// took.
  Future<void> loaded(List<Friendship> rows) async {
    remote.listing(rows);
    await store.refresh();
    await pumpEventQueue();
    remote.calls.clear();
    emitted.clear();
  }

  /// Answers the list reads from [answers], one per page read, in order.
  /// Each is a page, a `Future` of one, or an exception to throw.
  void reads(List<Object> answers) {
    final queue = [...answers];
    remote.onFetchFriendships = (_, _) async {
      final next = queue.removeAt(0);
      if (next is Exception) throw next;
      if (next is Future<PaginatedResult<Friendship>>) return next;
      return next as PaginatedResult<Friendship>;
    };
  }

  group('reading', () {
    test('reads every page, then emits all 250 rows at once', () async {
      final rows = [
        for (var i = 0; i < 250; i++) friendship('f_$i', addressee: 'u_$i'),
      ];
      remote.listing(rows);

      await store.refresh();
      await pumpEventQueue();

      expect(remote.calls, [
        'fetchFriendships(1, 100)',
        'fetchFriendships(2, 100)',
        'fetchFriendships(3, 100)',
      ]);
      expect(emitted, [
        const FriendshipSnapshot(reading: true),
        FriendshipSnapshot(rows: rows),
      ]);
      expect(store.current, FriendshipSnapshot(rows: rows));
    });

    group('a read the list changes under', () {
      // The list is newest activity first. These pages hold two rows, not
      // 100, to keep the rows few; the store reads them the same way.
      final a = friendship('f_a', addressee: 'u_a');
      final b = friendship('f_b', addressee: 'u_b');
      final c = friendship('f_c', addressee: 'u_c');
      final d = friendship('f_d', addressee: 'u_d');
      const page2 = 'fetchFriendships(2, 100)';

      test('a repeated row tears it, and it is read again', () async {
        // [a, b, c]. Someone else changes c between the pages: it moves to
        // the front, page 2 repeats b, and c is never read.
        reads([
          pageOf([a, b], total: 3, totalPages: 2, hasMore: true),
          pageOf([b], page: 2, total: 3, totalPages: 2),
          pageOf([c, a], total: 3, totalPages: 2, hasMore: true),
          pageOf([b], page: 2, total: 3, totalPages: 2),
        ]);

        await store.refresh();
        await pumpEventQueue();

        expect(remote.calls, [_read, page2, _read, page2]);
        expect(emitted, [
          const FriendshipSnapshot(reading: true),
          FriendshipSnapshot(rows: [c, a, b]),
        ]);
      });

      test('a new total tears it, and it is read again', () async {
        // [a, b, c, d]. Someone else removes a between the pages: page 2
        // is [d], and c is never read.
        reads([
          pageOf([a, b], total: 4, totalPages: 2, hasMore: true),
          pageOf([d], page: 2, total: 3, totalPages: 2),
          pageOf([b, c], total: 3, totalPages: 2, hasMore: true),
          pageOf([d], page: 2, total: 3, totalPages: 2),
        ]);

        await store.refresh();

        expect(remote.calls, [_read, page2, _read, page2]);
        expect(store.current, FriendshipSnapshot(rows: [b, c, d]));
      });

      test('three torn reads in a row are a failed read', () async {
        await loaded([a]);
        remote.onFetchFriendships = (page, _) async => page == 1
            ? pageOf([b, c], total: 3, totalPages: 2, hasMore: true)
            : pageOf([c], page: 2, total: 3, totalPages: 2);

        await store.refresh();

        expect(remote.calls, [_read, page2, _read, page2, _read, page2]);
        expect(store.current, FriendshipSnapshot(rows: [a], failed: true));
      });

      test(
        'a list that never ends is read no further than its last page',
        () async {
          // New rows on every page, and never hasMore: false.
          remote.onFetchFriendships = (page, _) async => pageOf(
            [friendship('f_$page', addressee: 'u_$page')],
            page: page,
            total: 2,
            totalPages: 2,
            hasMore: true,
          );

          await store.refresh();

          expect(remote.calls, [_read, page2, _read, page2, _read, page2]);
          expect(store.current, const FriendshipSnapshot(failed: true));
        },
      );
    });

    test('two calls while a read is out make one set of fetches', () async {
      final answer = Completer<PaginatedResult<Friendship>>();
      final row = friendship('f_1');
      reads([
        answer.future,
        pageOf([row]),
      ]);

      final first = store.refresh();
      final second = store.refresh();
      answer.complete(pageOf([row]));
      await Future.wait([first, second]);

      expect(remote.calls, [_read]);
      expect(store.current.rows, [row]);

      await store.refresh();

      expect(remote.calls, [_read, _read]);
    });

    test('a failed read keeps the rows and sets failed', () async {
      final row = friendship('f_1');
      await loaded([row]);
      reads([
        transient(),
        pageOf([row]),
      ]);

      await store.refresh();
      await pumpEventQueue();

      expect(emitted, [
        FriendshipSnapshot(rows: [row], reading: true),
        FriendshipSnapshot(rows: [row], failed: true),
      ]);

      // Failed stays up while the retry is out, and clears when it lands.
      emitted.clear();
      await store.refresh();
      await pumpEventQueue();

      expect(emitted, [
        FriendshipSnapshot(rows: [row], reading: true, failed: true),
        FriendshipSnapshot(rows: [row]),
      ]);
    });

    test('a refused read is a failed read, never an error', () async {
      // An enveloped 400 or 403 on the list arrives as a refusal.
      reads([refused(403)]);

      await expectLater(store.refresh(), completes);

      expect(store.current, const FriendshipSnapshot(failed: true));
    });

    test('a send that lands while a read is out survives that read '
        '(Review Focus 1)', () async {
      await loaded([]);
      final stale = Completer<PaginatedResult<Friendship>>();
      final fresh = Completer<PaginatedResult<Friendship>>();
      reads([stale.future, fresh.future]);
      final sent = friendship('f_2', addressee: 'u_2');
      remote.onSendRequest = (_) async => sent;

      var settled = false;
      final read = store.refresh().then((_) => settled = true);
      expect(await store.send('u_2'), const FriendActionDone());
      expect(store.between('u_2'), sent);

      // The server answered the read before it took the send.
      stale.complete(pageOf([]));
      await pumpEventQueue();

      expect(store.between('u_2'), sent);
      expect(remote.calls, [_read, 'sendRequest(u_2)', _read]);
      expect(settled, isFalse, reason: 'the read callers hold is the new one');
      expect(store.current.reading, isTrue);

      fresh.complete(pageOf([sent]));
      await read;
      await pumpEventQueue();

      expect(store.current, FriendshipSnapshot(rows: [sent]));
      expect(
        emitted.skip(1),
        everyElement(
          isA<FriendshipSnapshot>().having((s) => s.rows, 'rows', [sent]),
        ),
      );
    });

    test('a send that lands during the first read is not lost to it', () async {
      final stale = Completer<PaginatedResult<Friendship>>();
      final sent = friendship('f_2', addressee: 'u_2');
      reads([
        stale.future,
        pageOf([sent]),
      ]);
      remote.onSendRequest = (_) async => sent;

      final read = store.refresh();
      await store.send('u_2');
      stale.complete(pageOf([]));
      await read;

      expect(remote.calls, [_read, 'sendRequest(u_2)', _read]);
      expect(store.current, FriendshipSnapshot(rows: [sent]));
    });

    test('a send that lands after the first read failed reads again', () async {
      final sent = friendship('f_2', addressee: 'u_2');
      reads([
        transient(),
        pageOf([sent]),
      ]);
      remote.onSendRequest = (_) async => sent;
      await store.refresh();
      expect(store.current, const FriendshipSnapshot(failed: true));

      expect(await store.send('u_2'), const FriendActionDone());
      await pumpEventQueue();

      expect(remote.calls, [_read, 'sendRequest(u_2)', _read]);
      expect(store.current, FriendshipSnapshot(rows: [sent]));
      expect(store.between('u_2'), sent);
    });

    test('an overtaken read that fails is made again', () async {
      await loaded([]);
      final stale = Completer<PaginatedResult<Friendship>>();
      final sent = friendship('f_2', addressee: 'u_2');
      reads([
        stale.future,
        pageOf([sent]),
      ]);
      remote.onSendRequest = (_) async => sent;

      final read = store.refresh();
      await store.send('u_2');
      stale.completeError(transient());
      await read;

      expect(remote.calls, [_read, 'sendRequest(u_2)', _read]);
      expect(store.current, FriendshipSnapshot(rows: [sent]));
    });
  });

  group('actions', () {
    test('send puts a pending row into rows', () async {
      await loaded([]);
      final sent = friendship('f_1', addressee: 'u_2');
      remote.onSendRequest = (_) async => sent;

      expect(await store.send('u_2'), const FriendActionDone());
      await pumpEventQueue();

      expect(remote.calls, ['sendRequest(u_2)']);
      expect(emitted, [
        FriendshipSnapshot(rows: [sent]),
      ]);
      expect(store.between('u_2'), sent);
    });

    test('send over a withdrawn row leaves one row for the pair '
        '(Review Focus 4)', () async {
      final keep = friendship('f_0', addressee: 'u_3');
      final withdrawn = friendship(
        'f_1',
        addressee: 'u_2',
        status: FriendshipStatus.withdrawn,
      );
      await loaded([keep, withdrawn]);
      final sent = friendship('f_9', addressee: 'u_2');
      remote.onSendRequest = (_) async => sent;

      await store.send('u_2');

      expect(store.current.rows, [sent, keep]);
    });

    test('accept replaces the row', () async {
      final incoming = friendship('f_1', requester: 'u_2', addressee: me);
      final other = friendship('f_0', addressee: 'u_3');
      await loaded([other, incoming]);
      final accepted = incoming.copyWith(status: FriendshipStatus.accepted);
      remote.onAccept = (_) async => accepted;

      expect(await store.accept('f_1'), const FriendActionDone());

      expect(remote.calls, ['accept(f_1)']);
      expect(store.current.rows, [accepted, other]);
    });

    test('decline and withdraw send their own verbs', () async {
      final incoming = friendship('f_1', requester: 'u_2', addressee: me);
      final outgoing = friendship('f_2', addressee: 'u_3');
      await loaded([incoming, outgoing]);
      final declined = incoming.copyWith(status: FriendshipStatus.declined);
      final withdrawn = outgoing.copyWith(status: FriendshipStatus.withdrawn);
      remote
        ..onDecline = ((_) async => declined)
        ..onWithdraw = ((_) async => withdrawn);

      expect(await store.decline('f_1'), const FriendActionDone());
      expect(await store.withdraw('f_2'), const FriendActionDone());

      // Withdraw is never a delete (#1212).
      expect(remote.calls, ['decline(f_1)', 'withdraw(f_2)']);
      expect(store.between('u_2'), declined);
      expect(store.between('u_3'), withdrawn);
    });

    test('remove drops the row', () async {
      final friend = friendship(
        'f_1',
        addressee: 'u_2',
        status: FriendshipStatus.accepted,
      );
      await loaded([friend]);
      remote.onRemove = (_) async {};

      expect(await store.remove('f_1'), const FriendActionDone());
      await pumpEventQueue();

      expect(remote.calls, ['remove(f_1)']);
      expect(emitted, [const FriendshipSnapshot(rows: [])]);
      expect(store.between('u_2'), isNull);
    });

    for (final status in [400, 409]) {
      test('a $status re-reads and returns the row as it is now', () async {
        await loaded([]);
        final accepted = friendship(
          'f_1',
          requester: 'u_2',
          addressee: me,
          status: FriendshipStatus.accepted,
        );
        remote
          ..onSendRequest = ((_) async => throw refused(status))
          ..listing([accepted]);

        final result = await store.send('u_2');

        expect(
          result,
          FriendActionRefused(FriendRefusal.changed, now: accepted),
        );
        expect(remote.calls, ['sendRequest(u_2)', _read]);
        expect(store.between('u_2'), accepted);
      });
    }

    // The row the list still holds is the one the action was refused over:
    // it says nothing of how things stand now.
    test('a 409 whose re-read fails returns no row', () async {
      final sent = friendship('f_1', addressee: 'u_2');
      await loaded([sent]);
      remote
        ..onWithdraw = ((_) async => throw refused(409))
        ..onFetchFriendships = ((_, _) async => throw transient());

      expect(
        await store.withdraw('f_1'),
        const FriendActionRefused(FriendRefusal.changed),
      );
      expect(remote.calls, ['withdraw(f_1)', _read]);
      expect(store.current, FriendshipSnapshot(rows: [sent], failed: true));
    });

    test('a 400 while a read is out re-reads after the refusal', () async {
      await loaded([]);
      final stale = Completer<PaginatedResult<Friendship>>();
      final accepted = friendship(
        'f_1',
        requester: 'u_2',
        addressee: me,
        status: FriendshipStatus.accepted,
      );
      reads([
        stale.future,
        pageOf([accepted]),
      ]);
      remote.onSendRequest = (_) async => throw refused(400);

      final read = store.refresh();
      final result = store.send('u_2');
      await pumpEventQueue();
      // The read went out before the other person accepted.
      stale.complete(pageOf([]));

      expect(
        await result,
        FriendActionRefused(FriendRefusal.changed, now: accepted),
      );
      await read;
      expect(remote.calls, [_read, 'sendRequest(u_2)', _read]);
    });

    test('a 400 while a read is out re-reads after the refusal even when '
        'that read fails', () async {
      await loaded([]);
      final stale = Completer<PaginatedResult<Friendship>>();
      final accepted = friendship(
        'f_1',
        requester: 'u_2',
        addressee: me,
        status: FriendshipStatus.accepted,
      );
      reads([
        stale.future,
        pageOf([accepted]),
      ]);
      remote.onSendRequest = (_) async => throw refused(400);

      final read = store.refresh();
      final result = store.send('u_2');
      await pumpEventQueue();
      stale.completeError(transient());

      expect(
        await result,
        FriendActionRefused(FriendRefusal.changed, now: accepted),
      );
      await read;
      expect(remote.calls, [_read, 'sendRequest(u_2)', _read]);
      expect(store.current, FriendshipSnapshot(rows: [accepted]));
    });

    test('a 403 is notTaking, with no re-read', () async {
      await loaded([]);
      remote.onSendRequest = (_) async => throw refused(403);

      expect(
        await store.send('u_2'),
        const FriendActionRefused(FriendRefusal.notTaking),
      );
      expect(remote.calls, ['sendRequest(u_2)']);
    });

    // The server answers 403 to an action on a row that moved under it: a
    // block makes the blocker the requester, and a row deleted while the
    // action was out is not the user's to change.
    group('a 403 on anything but a send is changed, after a re-read', () {
      final blocked = friendship(
        'f_1',
        requester: 'u_2',
        addressee: me,
        status: FriendshipStatus.blocked,
      );
      final cases =
          <String, (Friendship, Future<FriendActionResult> Function())>{
            'withdraw': (
              friendship('f_1', addressee: 'u_2'),
              () => store.withdraw('f_1'),
            ),
            'accept': (
              friendship('f_1', requester: 'u_2', addressee: me),
              () => store.accept('f_1'),
            ),
            'decline': (
              friendship('f_1', requester: 'u_2', addressee: me),
              () => store.decline('f_1'),
            ),
            'remove': (
              friendship(
                'f_1',
                addressee: 'u_2',
                status: FriendshipStatus.accepted,
              ),
              () => store.remove('f_1'),
            ),
          };
      for (final MapEntry(key: verb, value: (stale, act)) in cases.entries) {
        test(verb, () async {
          await loaded([stale]);
          remote
            ..onWithdraw = ((_) async => throw refused(403))
            ..onAccept = ((_) async => throw refused(403))
            ..onDecline = ((_) async => throw refused(403))
            ..onRemove = ((_) async => throw refused(403))
            ..listing([blocked]);

          expect(
            await act(),
            FriendActionRefused(FriendRefusal.changed, now: blocked),
          );
          expect(remote.calls, ['$verb(f_1)', _read]);
          expect(store.between('u_2'), blocked);
        });
      }
    });

    group('an answer it cannot read is unclear, after a re-read', () {
      const error = FriendshipPermanentException('unknown status');

      test('a send the server may have taken shows as sent', () async {
        await loaded([]);
        final sent = friendship('f_1', addressee: 'u_2');
        remote
          ..onSendRequest = ((_) async => throw error)
          ..listing([sent]);

        expect(await store.send('u_2'), const FriendActionUnclear(error));
        expect(remote.calls, ['sendRequest(u_2)', _read]);
        expect(store.between('u_2'), sent);
      });

      test('a re-read that fails still returns unclear', () async {
        final incoming = friendship('f_1', requester: 'u_2', addressee: me);
        await loaded([incoming]);
        remote
          ..onAccept = ((_) async => throw error)
          ..onFetchFriendships = ((_, _) async => throw transient());

        expect(await store.accept('f_1'), const FriendActionUnclear(error));
        expect(remote.calls, ['accept(f_1)', _read]);
        expect(
          store.current,
          FriendshipSnapshot(rows: [incoming], failed: true),
        );
      });
    });

    test('a 404 is gone, after a re-read', () async {
      final incoming = friendship('f_1', requester: 'u_2', addressee: me);
      await loaded([incoming]);
      remote
        ..onAccept = ((_) async => throw refused(404))
        ..listing([]);

      expect(
        await store.accept('f_1'),
        const FriendActionRefused(FriendRefusal.gone),
      );
      expect(remote.calls, ['accept(f_1)', _read]);
      expect(store.between('u_2'), isNull);
    });

    test('a 429 is a failure, with no re-read', () async {
      await loaded([]);
      final error = transient(status: 429);
      remote.onSendRequest = (_) async => throw error;

      expect(
        await store.send('u_2'),
        isA<FriendActionFailed>().having((f) => f.error, 'error', error),
      );
      expect(remote.calls, ['sendRequest(u_2)']);
      expect(store.current, const FriendshipSnapshot(rows: []));
    });
  });

  group('dispose (Review Focus 5)', () {
    test('mid-read: nothing emits after it, and changes is done', () async {
      final answer = Completer<PaginatedResult<Friendship>>();
      reads([answer.future]);
      var done = false;
      store.changes.listen((_) {}, onDone: () => done = true);

      final read = store.refresh();
      await pumpEventQueue();
      emitted.clear();
      await store.dispose();

      await expectLater(read, completes);
      answer.complete(pageOf([friendship('f_1')]));
      await pumpEventQueue();

      expect(emitted, isEmpty);
      expect(done, isTrue);
      await expectLater(store.changes, emitsDone);
      expect(store.current.rows, isNull);
    });

    test(
      'mid-action: it resolves, and the late answer emits nothing',
      () async {
        await loaded([]);
        final answer = Completer<Friendship>();
        remote.onSendRequest = (_) => answer.future;

        final result = store.send('u_2');
        await pumpEventQueue();
        await store.dispose();

        expect(await result, isA<FriendActionFailed>());
        answer.complete(friendship('f_1', addressee: 'u_2'));
        await pumpEventQueue();

        expect(emitted, isEmpty);
        expect(store.between('u_2'), isNull);
      },
    );

    test('after it: refresh and actions send nothing and resolve', () async {
      await store.dispose();

      await expectLater(store.refresh(), completes);
      expect(await store.send('u_2'), isA<FriendActionFailed>());
      expect(await store.remove('f_1'), isA<FriendActionFailed>());

      expect(remote.calls, isEmpty);
      expect(emitted, isEmpty);
    });
  });
}
