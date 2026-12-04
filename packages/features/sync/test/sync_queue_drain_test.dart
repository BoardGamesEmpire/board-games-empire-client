import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';
import 'package:sync_queue/sync_queue.dart';

import 'support/counting_queue.dart';
import 'support/fake_remotes.dart';
import 'support/harness.dart';

class _MockLogger extends Mock implements BgeLogger {}

class _MockQueue extends Mock implements SyncQueueRepository {}

/// A queue that passes every call through, as [CountingQueue] does, but
/// runs [beforeListing] ahead of each listing of what is outstanding, given
/// how many listings came before: a write by another sender, landing
/// between the drain's reads.
class _InterleavingQueue extends CountingQueue {
  _InterleavingQueue(super.inner, this.beforeListing);

  final Future<void> Function(int listing) beforeListing;
  int _listings = 0;

  @override
  Future<List<SyncQueueEntry>> getOutstandingEntries() async {
    await beforeListing(_listings++);
    return super.getOutstandingEntries();
  }
}

const capReached = GameCollectionRemotePermanentException(
  'Copy add returned 409',
  statusCode: 409,
  code: CollectionErrorCode.copyLimitReached,
);

/// A [CrossTabLock] held by the test: [hold] takes a name, [run] queues
/// behind it in arrival order, and a waiter whose `abandon` completes first
/// gives up without running its body, as the browser's does.
class _FakeLock implements CrossTabLock {
  /// Every name asked for, in order.
  final requested = <String>[];

  /// The abandon each request came with, in order.
  final abandons = <Future<void>?>[];

  /// The names of the requests abandoned while waiting.
  final abandoned = <String>[];

  /// Thrown by [run] when set, as a lock the browser refuses would.
  Error? failWith;

  /// Whether a waiter keeps waiting after its `abandon` completes, which a
  /// real lock never does but a grant racing the abort could look like.
  bool ignoreAbandon = false;

  final _held = <String>{};
  final _waiters = <String, List<Completer<bool>>>{};

  /// Takes [name] now, which must be free. Returns what releases it.
  void Function() hold(String name) {
    expect(_held.add(name), isTrue, reason: '$name is already held');
    return () => _release(name);
  }

  void _release(String name) {
    final waiters = _waiters[name] ?? const [];
    if (waiters.isEmpty) {
      _held.remove(name);
    } else {
      waiters.removeAt(0).complete(true);
    }
  }

  @override
  Future<bool> run(
    String name,
    Future<void> Function() body, {
    Future<void>? abandon,
  }) async {
    requested.add(name);
    abandons.add(abandon);
    final failure = failWith;
    if (failure != null) throw failure;
    if (_held.add(name)) {
      // Free: granted at once.
    } else {
      final waiter = Completer<bool>();
      (_waiters[name] ??= []).add(waiter);
      if (!ignoreAbandon) {
        unawaited(
          abandon?.then((_) {
            if (waiter.isCompleted) return;
            _waiters[name]!.remove(waiter);
            abandoned.add(name);
            waiter.complete(false);
          }),
        );
      }
      if (!await waiter.future) return false;
    }
    try {
      await body();
    } finally {
      _release(name);
    }
    return true;
  }
}

/// A [CrossTabLock] whose [run] throws before it returns a future, as a
/// non-async implementation could.
class _SyncThrowingLock implements CrossTabLock {
  @override
  Future<bool> run(
    String name,
    Future<void> Function() body, {
    Future<void>? abandon,
  }) => throw StateError('locks are unavailable');
}

/// The drain over the real sender, the real repositories and fake remotes
/// (#121): what one pass sends, where it stops, and what it holds back.
void main() {
  late Harness h;
  late int revalidations;
  late SyncQueueDrain drain;

  SyncQueueDrain openDrain() => SyncQueueDrain(
    queue: h.queue,
    sender: h.sender,
    collection: h.collection,
    revalidateSession: () async => revalidations++,
    now: h.deviceNow,
  );

  setUp(() async {
    h = await Harness.open();
    revalidations = 0;
    drain = openDrain();
  });

  tearDown(() async {
    await drain.close();
    await h.close();
  });

  Future<SyncQueueEntry> entry(String id) => h.entry(id);

  /// The server's answer to an update: the entry with the rating it carried,
  /// and the copies it holds.
  CollectionEntrySnapshot rated(CollectionWrite write) => serverSnapshot(
    rating: write.fields['rating']! as int,
    copies: h.collectionRemote.owned('gc-server'),
  );

  /// An add as an earlier version queued it over an entry already there, to
  /// raise its quantity (#190). Nothing queues one now, and one still in a
  /// queue is still sent.
  Future<SyncQueueEntry> queuedRaise(String localId) => h.queue.enqueue(
    AddToCollectionOperation(
      localId: localId,
      platformGameId: kPlatformGameId,
      medium: GameMedium.physical.toWire(),
      raised: true,
    ),
  );

  group('one pass', () {
    test(
      'delivers every queued op, households and collections alike',
      () async {
        final create = await h.queuedCreate();
        final add = await h.queuedAdd();

        await drain.drain();

        expect((await entry(create.id)).status, SyncStatus.completed);
        expect((await entry(add.id)).status, SyncStatus.completed);
        expect(h.householdRemote.creates, hasLength(1));
        expect(h.collectionRemote.writes, hasLength(1));
      },
    );

    test('an event create goes out on a pass', () async {
      final created = await h.events.create(eventDraft());

      await drain.drain();

      expect((await entry(created.syncQueueId)).status, SyncStatus.completed);
      expect(
        h.eventRemote.creates.single.clientRequestId,
        created.operation.localId,
      );
      final events = await h.events.watchAttendingEvents().first;
      expect(events.map((e) => e.id), ['ev-server']);
    });

    test('stops at a server error, counting it, and sends nothing '
        'after', () async {
      final first = await h.queuedCreate(name: 'First');
      final second = await h.queuedAdd();
      h.householdRemote.respond = (_) =>
          throw const HouseholdRemoteTransientException(
            'Household create failed',
            statusCode: 503,
          );

      await drain.drain();

      expect((await entry(first.id)).retryCount, 1);
      expect(h.collectionRemote.writes, isEmpty);
      expect((await entry(second.id)).status, SyncStatus.pending);
    });

    test('stops when nothing answers, handing the op back uncounted', () async {
      final first = await h.queuedCreate();
      await h.queuedAdd();
      h.householdRemote.respond = (_) =>
          throw const HouseholdRemoteTransientException('connection refused');

      await drain.drain();

      final failed = await entry(first.id);
      expect(failed.status, SyncStatus.pending);
      expect(failed.retryCount, 0);
      expect(h.collectionRemote.writes, isEmpty);
    });

    test('parks a refused op and goes on to the next', () async {
      final refused = await h.queuedCreate();
      final next = await h.queuedAdd();
      h.householdRemote.respond = (_) =>
          throw const HouseholdRemotePermanentException(
            'Household create returned 422',
            statusCode: 422,
          );

      await drain.drain();

      expect((await entry(refused.id)).isExhausted, isTrue);
      expect((await entry(next.id)).status, SyncStatus.completed);
    });

    test('goes on past an op that cannot be sent as it stands', () async {
      final malformed = await h.queue.enqueue(
        const RemoveFromCollectionOperation(collectionId: ''),
      );
      // The remote refuses the empty id before any request.
      h.collectionRemote.respond = (write) =>
          throw ArgumentError.value(write.id, 'id');
      final next = await h.queuedCreate();

      await drain.drain();

      expect((await entry(malformed.id)).retryCount, 1);
      expect((await entry(next.id)).status, SyncStatus.completed);
    });

    test('counts a payload that will not decode, and goes on', () async {
      final unreadable = await h.queue.enqueue(
        const CreateHouseholdOperation(localId: 'hh-local', name: 'HQ'),
      );
      await h.db.customStatement(
        'UPDATE sync_queue SET payload = ? WHERE id = ?',
        ['{not json', unreadable.id],
      );
      final next = await h.queuedCreate();

      await drain.drain();

      final counted = await entry(unreadable.id);
      expect(counted.status, SyncStatus.failed);
      expect(counted.retryCount, 1);
      expect((await entry(next.id)).status, SyncStatus.completed);
    });
  });

  group('counted retries are spaced out', () {
    void failCreates() {
      h.householdRemote.respond = (_) =>
          throw const HouseholdRemoteTransientException(
            'Household create failed',
            statusCode: 503,
          );
    }

    test('a counted op waits out its cooldown before it is sent '
        'again', () async {
      await h.queuedCreate();
      failCreates();
      await drain.drain();
      expect(h.householdRemote.creates, hasLength(1));

      h.advance(const Duration(seconds: 59));
      await drain.drain();
      expect(h.householdRemote.creates, hasLength(1), reason: 'still cooling');

      h.advance(const Duration(seconds: 1));
      await drain.drain();
      expect(h.householdRemote.creates, hasLength(2));
    });

    test('the cooldown grows with the retry count', () async {
      final queued = await h.queuedCreate();
      failCreates();
      for (final wait in [
        Duration.zero,
        const Duration(minutes: 1),
        const Duration(minutes: 10),
      ]) {
        h.advance(wait);
        await drain.drain();
      }
      expect((await entry(queued.id)).retryCount, 3);

      h.advance(const Duration(minutes: 59));
      await drain.drain();
      expect((await entry(queued.id)).retryCount, 3, reason: 'an hour now');

      h.advance(const Duration(minutes: 1));
      await drain.drain();
      expect((await entry(queued.id)).retryCount, 4);
    });

    test('an attempt handed back uncounted does not start the cooldown '
        'again', () async {
      final queued = await h.queuedCreate();
      failCreates();
      await drain.drain();
      h.advance(const Duration(minutes: 1));
      h.householdRemote.respond = (_) =>
          throw const HouseholdRemoteTransientException('connection refused');
      await drain.drain();
      expect(h.householdRemote.creates, hasLength(2));
      expect((await entry(queued.id)).retryCount, 1);

      // Back a second later. The minute was waited out before that attempt,
      // and one that never reached the server doesn't start it again.
      h.householdRemote.respond = (_) => serverHousehold();
      h.advance(const Duration(seconds: 1));
      await pumpEventQueue();
      expect(drain.isStale, isTrue);
      await drain.drain();
      expect((await entry(queued.id)).status, SyncStatus.completed);
    });

    test('an unreadable payload waits out its cooldown like any counted '
        'failure', () async {
      final unreadable = await h.queue.enqueue(
        const CreateHouseholdOperation(localId: 'hh-local', name: 'HQ'),
      );
      await h.db.customStatement(
        'UPDATE sync_queue SET payload = ? WHERE id = ?',
        ['{not json', unreadable.id],
      );

      await drain.drain();
      await drain.drain();
      expect((await entry(unreadable.id)).retryCount, 1);
      await pumpEventQueue();
      expect(drain.isStale, isFalse, reason: 'cooling, not sendable');

      h.advance(const Duration(minutes: 1));
      expect(drain.isStale, isTrue);
      await drain.drain();
      expect((await entry(unreadable.id)).retryCount, 2);
    });

    test('an op behind a cooling op of the same entry waits with '
        'it', () async {
      await h.confirmedEntry();
      await h.queuedRating(2);
      await h.queuedRating(3);
      h.collectionRemote.respond = (_) =>
          throw const GameCollectionRemoteTransientException(
            'Collection update failed',
            statusCode: 500,
          );
      await drain.drain();
      expect(h.collectionRemote.writes, hasLength(1));

      // The server is back, but the first update is still cooling: sending
      // the second alone would land the edits out of order.
      h.collectionRemote.respond = rated;
      await drain.drain();
      expect(h.collectionRemote.writes, hasLength(1));

      h.advance(const Duration(minutes: 1));
      await drain.drain();
      expect(h.collectionRemote.writes.skip(1).map((w) => w.fields['rating']), [
        2,
        3,
      ]);
    });
  });

  group('isStale answers from the last pass', () {
    test('is true before the first pass', () {
      expect(drain.isStale, isTrue);
    });

    test('is false after a pass that left nothing to send', () async {
      await h.queuedCreate();
      await drain.drain();
      await pumpEventQueue();

      expect(drain.isStale, isFalse);
    });

    test('is false while every op is cooling, and true once one is '
        'ready', () async {
      await h.queuedCreate();
      h.householdRemote.respond = (_) =>
          throw const HouseholdRemoteTransientException(
            'Household create failed',
            statusCode: 503,
          );
      await drain.drain();
      await pumpEventQueue();
      expect(drain.isStale, isFalse);

      h.advance(const Duration(minutes: 1));
      expect(drain.isStale, isTrue);
    });

    test('turns true when an op is queued', () async {
      await drain.drain();
      await pumpEventQueue();
      expect(drain.isStale, isFalse);

      await h.queuedCreate();
      await pumpEventQueue();

      expect(drain.isStale, isTrue);
    });

    test('stays true after a pass that handed an op back', () async {
      await h.queuedCreate();
      h.householdRemote.respond = (_) =>
          throw const HouseholdRemoteTransientException('connection refused');
      await drain.drain();
      await pumpEventQueue();

      expect(drain.isStale, isTrue);
    });

    test('is false for an op only a parked add holds back', () async {
      final add = await h.queuedAdd();
      await h.queuedRating(2, id: add.local.id);
      h.collectionRemote.respond = (_) =>
          throw const GameCollectionNotFoundException(
            'Collection add returned 404',
            statusCode: 404,
          );
      await drain.drain();
      await pumpEventQueue();

      expect(drain.isStale, isFalse);
    });

    test('is true after a pass that could not settle', () async {
      // The pass sends nothing and its settling read fails, so what the pass
      // before it settled must not stand: the next trigger tries again.
      await drain.close();
      var failSettle = false;
      drain = SyncQueueDrain(
        queue: _InterleavingQueue(h.queue, (listing) async {
          if (failSettle && listing.isOdd) throw StateError('unreadable');
        }),
        sender: h.sender,
        collection: h.collection,
        now: h.deviceNow,
        logger: _MockLogger(),
      );
      await drain.drain();
      await pumpEventQueue();
      expect(drain.isStale, isFalse);

      failSettle = true;
      await drain.drain();

      expect(drain.isStale, isTrue);
    });

    test("turns true when another sender's claim runs out", () async {
      // The inline create is mid-send when the drain settles: the op is
      // claimed, so no pass lists it, and its send can fail without
      // changing the pending count.
      final queued = await h.queuedCreate();
      expect(await h.queue.claim(queued.id), isTrue);
      await drain.drain();
      await pumpEventQueue();
      expect(drain.isStale, isFalse);

      h.advance(SyncQueueEntry.claimLease);

      expect(drain.isStale, isTrue);
    });

    test("turns true when an op is queued after another sender's send lands "
        'mid-settle', () async {
      // The inline create holds its op through the pass and completes it as
      // the pass settles, just before the settling read lists the queue. The
      // next create then brings the pending count back to what it was while
      // the first was held.
      final first = await h.queuedCreate(name: 'First');
      expect(await h.queue.claim(first.id), isTrue);
      await drain.close();
      drain = SyncQueueDrain(
        queue: _InterleavingQueue(h.queue, (listing) async {
          // A pass lists once to send and once to settle.
          if (listing == 1) await h.queue.markCompleted(first.id);
        }),
        sender: h.sender,
        collection: h.collection,
        now: h.deviceNow,
      );
      await drain.drain();
      await h.queuedCreate(name: 'Second');
      await pumpEventQueue();

      expect(drain.isStale, isTrue);
      await drain.drain();
      expect(h.householdRemote.creates.map((c) => c.name), ['Second']);
    });

    test('waits out a claim stamped ahead of a clock set back, as a claim '
        'does', () async {
      // A sender died holding the claim, and the clock was then set back an
      // hour: no sender can take it until the clock passes its lease.
      final queued = await h.queuedCreate();
      expect(await h.queue.claim(queued.id), isTrue);
      h.advance(const Duration(hours: -1));
      await drain.drain();
      await pumpEventQueue();
      expect(drain.isStale, isFalse);
      expect(h.householdRemote.creates, isEmpty);

      h.advance(
        const Duration(hours: 1) +
            SyncQueueEntry.claimLease +
            const Duration(seconds: 1),
      );
      expect(drain.isStale, isTrue);
      await drain.drain();
      expect((await entry(queued.id)).status, SyncStatus.completed);
    });

    test('turns true when the clock is set back past a failure, which then '
        'waits no longer', () async {
      final queued = await h.queuedCreate();
      h.householdRemote.respond = (_) =>
          throw const HouseholdRemoteTransientException(
            'Household create failed',
            statusCode: 503,
          );
      await drain.drain();
      await pumpEventQueue();
      expect(drain.isStale, isFalse, reason: 'cooling');

      h.advance(const Duration(hours: -1));

      expect(drain.isStale, isTrue);
      h.householdRemote.respond = (_) => serverHousehold();
      await drain.drain();
      expect((await entry(queued.id)).status, SyncStatus.completed);
    });

    test('is false while a pass runs, and after close', () async {
      await h.queuedCreate();
      final pass = drain.drain();
      expect(drain.isStale, isFalse);
      await pass;

      await h.queuedCreate();
      await drain.close();
      expect(drain.isStale, isFalse);
    });
  });

  test('a pass reads the queue once to send, and once more to settle, '
      'however many ops it sends', () async {
    // Two updates to one entry, an add nothing waits on, and a household
    // create: a read per update, or a fresh listing after each add, would
    // cost the pass a read of every row per op.
    await h.confirmedEntry();
    await h.queuedRating(2);
    await h.queuedRating(3);
    await h.collection.addToCollection(
      platformGameId: kPlatformGameId,
      medium: GameMedium.digital,
    );
    final create = await h.queuedCreate();
    h.collectionRemote.respond = (write) => write.method == 'POST'
        ? CollectionEntrySnapshot(
            entry: GameCollection(
              id: 'gc-digital',
              userId: kUserId,
              platformGameId: kPlatformGameId,
              medium: GameMedium.digital,
              createdAt: DateTime.utc(2026, 10),
              updatedAt: DateTime.utc(2026, 10, 2),
            ),
            copies: const [CollectionCopy(id: 'copy-digital')],
          )
        : rated(write);
    final counted = CountingQueue(h.queue);
    await drain.close();
    drain = SyncQueueDrain(
      queue: counted,
      sender: h.sender,
      collection: h.collection,
      now: h.deviceNow,
    );

    await drain.drain();

    expect(h.collectionRemote.writes.map((w) => w.method), [
      'PATCH',
      'PATCH',
      'POST',
    ]);
    expect((await entry(create.id)).status, SyncStatus.completed);
    expect(counted.reads, 2);
  });

  group('drainAfterChange (#190)', () {
    test('sends what was queued after a pass already in flight read the '
        'queue', () async {
      final gate = Completer<Household>();
      h.householdRemote.respond = (_) => gate.future;
      await h.queuedCreate();
      final inFlight = drain.drain();
      await pumpEventQueue();
      final later = await h.queuedAdd();

      final after = drain.drainAfterChange();
      gate.complete(serverHousehold());
      await inFlight;
      await after;

      expect((await entry(later.id)).status, SyncStatus.completed);
    });

    test('runs a pass of its own when none is in flight', () async {
      final add = await h.queuedAdd();

      await drain.drainAfterChange();

      expect((await entry(add.id)).status, SyncStatus.completed);
    });
  });

  group('under a cross-tab lock (#447)', () {
    const name = 'bge.sync_drain.test';
    // Short, so a pass that gives up on the lock (#954) costs little time.
    const limit = Duration(milliseconds: 50);
    late _FakeLock lock;

    SyncQueueDrain openLocked({
      BgeLogger? logger,
      SyncQueueRepository? queue,
      Duration lockWaitLimit = SyncQueueDrain.defaultLockWaitLimit,
    }) => SyncQueueDrain(
      queue: queue ?? h.queue,
      sender: h.sender,
      collection: h.collection,
      now: h.deviceNow,
      exclusive: (lock: lock, name: name),
      lockWaitLimit: lockWaitLimit,
      logger: logger,
    );

    setUp(() async {
      lock = _FakeLock();
      await drain.close();
      drain = openLocked();
    });

    test('a pass waits for the lock, then sends', () async {
      final release = lock.hold(name);
      final queued = await h.queuedCreate();

      final pass = drain.drain();
      await pumpEventQueue();
      expect(h.householdRemote.creates, isEmpty);
      expect(lock.requested, [name]);

      release();
      await pass;

      expect(h.householdRemote.creates, hasLength(1));
      expect((await entry(queued.id)).status, SyncStatus.completed);
    });

    test('the lock is given back when the pass settles', () async {
      await h.queuedCreate();

      await drain.drain();
      await h.queuedCreate(name: 'Second');
      await drain.drain();

      expect(h.householdRemote.creates, hasLength(2));
      expect(lock.requested, [name, name]);
    });

    test(
      'close while waiting abandons the request and sends nothing',
      () async {
        final release = lock.hold(name);
        await h.queuedCreate();

        final pass = drain.drain();
        await pumpEventQueue();
        await drain.close();
        release();
        await pass;

        expect(h.householdRemote.creates, isEmpty);
        expect(lock.abandoned, [name]);
      },
    );

    test('a grant that arrives after close runs nothing', () async {
      // The scope has disposed its repositories by then, so a late pass must
      // not so much as read the queue or purge it.
      final counting = CountingQueue(h.queue);
      await drain.close();
      drain = SyncQueueDrain(
        queue: counting,
        sender: h.sender,
        collection: h.collection,
        now: h.deviceNow,
        exclusive: (lock: lock, name: name),
      );
      lock.ignoreAbandon = true;
      final release = lock.hold(name);
      await h.queuedCreate();

      final pass = drain.drain();
      await pumpEventQueue();
      await drain.close();
      final readsBefore = counting.reads;
      release();
      await pass;

      expect(counting.reads, readsBefore);
      expect(h.householdRemote.creates, isEmpty);
      expect(lock.abandoned, isEmpty);
    });

    test('drain joins the pass that waits for the lock', () async {
      final release = lock.hold(name);
      await h.queuedCreate();

      final first = drain.drain();
      final second = drain.drain();
      await pumpEventQueue();
      release();
      await Future.wait([first, second]);

      expect(lock.requested, [name]);
      expect(h.householdRemote.creates, hasLength(1));
    });

    test('drainAfterChange in a tab that waits still reads the queue after '
        'the change', () async {
      final stuck = await h.queuedAdd();
      await h.queue.park(stuck.id, error: 'rejected: 400');
      await drain.drain();
      final release = lock.hold(name);

      final waiting = drain.drain();
      await pumpEventQueue();
      expect(await h.queue.retry(stuck.id), isTrue);
      final after = drain.drainAfterChange();
      release();
      await waiting;
      await after;

      expect((await entry(stuck.id)).status, SyncStatus.completed);
    });

    test('a lock that fails before it grants is warned about, and the pass '
        'runs without it', () async {
      // A browser context can list Web Locks and still refuse every
      // request, as an opaque-origin frame does. Skipping the pass there
      // would leave the queue unsent for good.
      final logger = _MockLogger();
      await drain.close();
      drain = openLocked(logger: logger);
      final queued = await h.queuedCreate();
      lock.failWith = StateError('locks are unavailable');

      await expectLater(drain.drain(), completes);

      verify(
        () => logger.warn(
          'The cross-tab lock failed; this pass runs without it',
          error: any(named: 'error', that: isA<StateError>()),
          stackTrace: any(named: 'stackTrace'),
        ),
      ).called(1);
      expect(h.householdRemote.creates, hasLength(1));
      expect((await entry(queued.id)).status, SyncStatus.completed);
      await pumpEventQueue();
      expect(drain.isStale, isFalse, reason: 'the unlocked pass settled');
    });

    test('a lock that throws before returning a future leaves no limit '
        'timer behind (#954)', () async {
      await drain.close();
      final open = SyncQueueDrain(
        queue: h.queue,
        sender: h.sender,
        collection: h.collection,
        now: h.deviceNow,
        exclusive: (lock: _SyncThrowingLock(), name: name),
        lockWaitLimit: limit,
      );
      addTearDown(open.close);
      final queued = await h.queuedCreate();
      final limitTimers = <Timer>[];

      await runZoned(
        open.drain,
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) {
            final timer = parent.createTimer(zone, duration, callback);
            if (duration == limit) limitTimers.add(timer);
            return timer;
          },
        ),
      );

      expect((await entry(queued.id)).status, SyncStatus.completed);
      expect(limitTimers, hasLength(1));
      expect(limitTimers.single.isActive, isFalse);
    });

    test('each pass gives the lock its own abandon', () async {
      // The lock may listen to it until it completes, so one shared by every
      // pass would keep each pass's listener until close.
      await drain.drain();
      await drain.drain();

      expect(lock.abandons, hasLength(2));
      expect(lock.abandons, everyElement(isNotNull));
      expect(identical(lock.abandons[0], lock.abandons[1]), isFalse);
    });

    test('a lock that throws after close is not logged', () async {
      final logger = _MockLogger();
      await drain.close();
      drain = openLocked(logger: logger);
      lock.failWith = StateError('locks are unavailable');
      final pass = drain.drain();
      await drain.close();

      await expectLater(pass, completes);

      verifyNever(
        () => logger.error(
          any(),
          error: any(named: 'error'),
          stackTrace: any(named: 'stackTrace'),
          context: any(named: 'context'),
        ),
      );
    });

    test('isStale is false while the pass waits for the lock', () async {
      final release = lock.hold(name);
      await h.queuedCreate();
      await pumpEventQueue();
      expect(drain.isStale, isTrue, reason: 'nothing has run yet');

      final pass = drain.drain();
      await pumpEventQueue();
      expect(drain.isStale, isFalse);

      release();
      await pass;
    });

    test('a throw from the pass body behaves as without a lock', () async {
      final logger = _MockLogger();
      final queue = _MockQueue();
      when(queue.watchPendingCount).thenAnswer((_) => Stream.value(1));
      when(queue.getOutstandingEntries).thenThrow(StateError('unreadable row'));
      final open = SyncQueueDrain(
        queue: queue,
        sender: h.sender,
        collection: h.collection,
        now: h.deviceNow,
        exclusive: (lock: lock, name: name),
        logger: logger,
      );
      addTearDown(open.close);

      await expectLater(open.drain(), completes);

      verify(
        () => logger.error(
          'Sync queue pass failed',
          error: any(named: 'error', that: isA<StateError>()),
          stackTrace: any(named: 'stackTrace'),
        ),
      ).called(1);
    });

    test('a pass that waits past the limit withdraws its request and runs '
        'unlocked (#954)', () async {
      final logger = _MockLogger();
      await drain.close();
      drain = openLocked(logger: logger, lockWaitLimit: limit);
      lock.hold(name);
      final queued = await h.queuedCreate();

      await drain.drain();

      expect(h.householdRemote.creates, hasLength(1));
      expect((await entry(queued.id)).status, SyncStatus.completed);
      expect(lock.abandoned, [name]);
      verify(
        () => logger.warn(
          'The cross-tab lock was not granted within 50 ms; this pass '
          'runs without it',
        ),
      ).called(1);
      await pumpEventQueue();
      expect(drain.isStale, isFalse, reason: 'the unlocked pass settled');
    });

    test('a grant within the limit runs the pass under the lock, as '
        'before', () async {
      await drain.close();
      drain = openLocked(lockWaitLimit: limit);
      final release = lock.hold(name);
      await h.queuedCreate();

      // The request goes in at once, and the grant reaches the pass before
      // any timer can fire, so the limit can't race it.
      final pass = drain.drain();
      expect(lock.requested, [name]);
      release();
      await pass;

      expect(h.householdRemote.creates, hasLength(1));
      expect(lock.abandoned, isEmpty);
    });

    test('a grant that arrives after the limit sends nothing more', () async {
      final counting = CountingQueue(h.queue);
      await drain.close();
      drain = openLocked(queue: counting, lockWaitLimit: limit);
      lock.ignoreAbandon = true;
      final release = lock.hold(name);
      await h.queuedCreate();

      await drain.drain();
      expect(h.householdRemote.creates, hasLength(1));
      final readsBefore = counting.reads;
      release();
      await pumpEventQueue();

      expect(counting.reads, readsBefore);
      expect(h.householdRemote.creates, hasLength(1));
    });

    test('close during the wait starts no unlocked pass', () async {
      await drain.close();
      drain = openLocked(lockWaitLimit: limit);
      lock.hold(name);
      await h.queuedCreate();

      // The request goes in at once, so close lands well inside the limit.
      final pass = drain.drain();
      expect(lock.requested, [name]);
      await drain.close();
      await Future<void>.delayed(limit * 2);
      await pass;

      expect(h.householdRemote.creates, isEmpty);
      expect(lock.abandoned, [name]);
    });

    test('a later pass waits afresh, with its own limit', () async {
      await drain.close();
      drain = openLocked(lockWaitLimit: limit);
      final release = lock.hold(name);
      await h.queuedCreate();
      await drain.drain();
      expect(lock.abandoned, [name]);
      await h.queuedCreate(name: 'Second');

      final second = drain.drain();
      expect(lock.requested, [name, name]);
      expect(h.householdRemote.creates, hasLength(1));
      release();
      await second;

      expect(h.householdRemote.creates, hasLength(2));
      expect(lock.abandoned, [name], reason: 'the second pass was granted');
    });
  });

  group('completed history (#190)', () {
    test('the first pass deletes what completed more than a day ago, and '
        'keeps newer history and anything not done', () async {
      final old = await h.queuedCreate(name: 'Old');
      await drain.drain();
      h.advance(SyncQueueDrain.completedRetention + const Duration(hours: 1));
      final recent = await h.queuedCreate(name: 'Recent');
      await drain.drain();
      final stuck = await h.queuedAdd();
      await h.queue.park(stuck.id, error: 'rejected: 400');
      h.advance(const Duration(hours: 1));
      await drain.close();
      await h.newSession();
      drain = openDrain();

      await drain.drain();

      final left = (await h.queue.getAllEntries()).map((e) => e.id);
      expect(left, unorderedEquals([recent.id, stuck.id]));
      expect(left, isNot(contains(old.id)));
    });

    test('a session that stays signed in purges again on a later pass, at '
        'most once per interval', () async {
      Future<List<String>> left() async => [
        for (final e in await h.queue.getAllEntries()) e.id,
      ];
      const interval = SyncQueueDrain.purgeInterval;

      await h.queuedCreate(name: 'Old');
      await drain.drain();
      h.advance(interval * 1.5);
      final younger = await h.queuedCreate(name: 'Younger');
      await drain.drain();

      // Old has aged past the retention; Younger, delivered later, hasn't.
      h.advance(SyncQueueDrain.completedRetention - interval * 0.5);
      await drain.drain();
      expect(await left(), [younger.id]);

      // Younger has aged past it too, but the last purge was too recent.
      h.advance(interval * 0.75);
      await drain.drain();
      expect(await left(), [younger.id]);

      h.advance(interval * 0.25);
      await drain.drain();
      expect(await left(), isEmpty);
    });

    test('with nothing to send, a due purge makes the drain stale, so the '
        "rehydrator's next trigger runs it", () async {
      const interval = SyncQueueDrain.purgeInterval;
      await h.queuedCreate(name: 'Old');
      await drain.drain();
      h.advance(SyncQueueDrain.completedRetention - interval * 0.5);
      // Purges, but Old is not old enough yet; settles with nothing to send.
      await drain.drain();
      expect(await h.queue.getAllEntries(), hasLength(1));

      h.advance(interval * 0.75);
      expect(drain.isStale, isFalse, reason: 'the last purge is too recent');

      h.advance(interval * 0.25);
      expect(drain.isStale, isTrue);
      await drain.drain();
      expect(await h.queue.getAllEntries(), isEmpty);
      expect(drain.isStale, isFalse);
    });

    test('a clock set back past the last purge purges on the next pass, '
        'not once the clock catches up with it', () async {
      // The first pass purges while the clock runs a year ahead.
      h.advance(const Duration(days: 365));
      await drain.drain();
      h.advance(const Duration(days: -365));
      await h.queuedCreate(name: 'Old');
      await drain.drain();

      h.advance(
        SyncQueueDrain.completedRetention + SyncQueueDrain.purgeInterval,
      );
      expect(drain.isStale, isTrue);
      await drain.drain();

      expect(await h.queue.getAllEntries(), isEmpty);
    });
  });

  group("one entry's ops stay in order", () {
    test('a parked op holds its entry back for the rest of the pass, '
        'not after', () async {
      await h.confirmedEntry();
      await h.queuedRating(2);
      await h.queuedRating(3);
      var refused = false;
      h.collectionRemote.respond = (write) {
        if (!refused) {
          refused = true;
          throw const GameCollectionNotFoundException(
            'Collection update returned 404',
            statusCode: 404,
          );
        }
        return rated(write);
      };

      await drain.drain();
      expect(h.collectionRemote.writes, hasLength(1));

      // A parked edit doesn't hold a newer one it doesn't depend on.
      await drain.drain();
      expect(h.collectionRemote.writes.last.fields['rating'], 3);
    });

    test('an update behind an unacknowledged add is held, a parked add '
        'included', () async {
      final add = await h.queuedAdd();
      await h.queuedRating(2, id: add.local.id);
      h.collectionRemote.respond = (_) =>
          throw const GameCollectionNotFoundException(
            'Collection add returned 404',
            statusCode: 404,
          );

      await drain.drain();
      await drain.drain();

      expect(h.collectionRemote.writes.map((w) => w.method), ['POST']);
    });

    test('an update behind an add another sender holds is held', () async {
      final add = await h.queuedAdd();
      await h.queuedRating(2, id: add.local.id);
      expect(await h.queue.claim(add.id), isTrue);

      await drain.drain();

      expect(h.collectionRemote.writes, isEmpty);
    });

    test('an op waits while a later op for its entry is claimed by another '
        'sender', () async {
      // #677's order of events: an update is parked, a copy is added and
      // sent inline, and the update is retried by hand while the add is
      // still out.
      await h.confirmedEntry();
      final update = await h.queuedRating(2);
      h.collectionRemote.respond = (_) =>
          throw const GameCollectionNotFoundException(
            'Collection update returned 404',
            statusCode: 404,
          );
      await drain.drain();
      expect((await entry(update.id)).isExhausted, isTrue);
      final add = await h.queuedCopyAdd();
      expect(await h.queue.claim(add.id), isTrue);
      expect(await h.queue.retry(update.id), isTrue);
      h.collectionRemote.respond = rated;

      await drain.drain();
      await pumpEventQueue();

      expect(h.collectionRemote.requests, hasLength(1), reason: 'the 404 only');
      expect((await entry(update.id)).status, SyncStatus.pending);
      expect(drain.isStale, isFalse);

      h.advance(SyncQueueEntry.claimLease - const Duration(seconds: 1));
      expect(drain.isStale, isFalse, reason: "the add's claim still holds");

      h.advance(const Duration(seconds: 2));
      expect(drain.isStale, isTrue);
      await drain.drain();
      expect(h.collectionRemote.requests.skip(1), [
        'PATCH gc-server',
        'POST gc-server/copies',
        'GET gc-server',
      ]);
    });

    test('an op with an expired claim of its own waits while another op of '
        'its entry holds a live one', () async {
      await h.confirmedEntry();
      final first = await h.queuedRating(2);
      expect(await h.queue.claim(first.id), isTrue);
      h.advance(SyncQueueEntry.claimLease + const Duration(seconds: 1));
      final second = await h.queuedRating(3);
      expect(await h.queue.claim(second.id), isTrue);

      await drain.drain();
      await pumpEventQueue();

      expect(h.collectionRemote.writes, isEmpty);
      expect((await entry(first.id)).status, SyncStatus.inProgress);
      expect(drain.isStale, isFalse);

      h.advance(SyncQueueEntry.claimLease - const Duration(seconds: 1));
      expect(drain.isStale, isFalse, reason: "the later op's claim holds");

      h.advance(const Duration(seconds: 2));
      expect(drain.isStale, isTrue);
    });

    test('a cooling op behind a claim that outlasts its cooldown waits for '
        'the claim', () async {
      await h.confirmedEntry();
      final first = await h.queuedRating(2);
      h.collectionRemote.respond = (_) =>
          throw const GameCollectionRemoteTransientException(
            'Collection update failed',
            statusCode: 500,
          );
      await drain.drain();
      expect((await entry(first.id)).retryCount, 1);
      // The first update cools for a minute. Halfway through, another
      // sender claims a later update, whose claim runs out well after that.
      h.advance(const Duration(seconds: 30));
      final second = await h.queuedRating(3);
      expect(await h.queue.claim(second.id), isTrue);

      await drain.drain();
      await pumpEventQueue();

      h.advance(const Duration(seconds: 30));
      expect(
        drain.isStale,
        isFalse,
        reason: 'the cooldown is over, but the claim still holds',
      );

      h.advance(SyncQueueEntry.claimLease - const Duration(seconds: 30));
      expect(drain.isStale, isTrue);
    });

    test('a removal behind an add goes out under the server id once the '
        'add lands', () async {
      final add = await h.queuedAdd();
      await h.collection.removeFromCollection(add.local.id);
      h.collectionRemote.respond = (write) => write.method == 'DELETE'
          ? serverSnapshot(deletedAt: DateTime.utc(2026, 10, 3))
          : serverSnapshot();

      await drain.drain();

      expect(h.collectionRemote.writes.map((w) => (w.method, w.id)), [
        ('POST', null),
        ('DELETE', 'gc-server'),
      ]);
      expect(await h.collection.getCollection(), isEmpty);
    });

    test('a removal behind a parked copy add of a confirmed entry goes out: '
        'the server knows its id', () async {
      await h.confirmedEntry();
      await h.queuedCopyAdd();
      await h.collection.removeFromCollection('gc-server');
      h.collectionRemote
        ..respondCopy = ((_) => throw const GameCollectionNotFoundException(
          'Copy add returned 404',
          statusCode: 404,
        ))
        ..respond = (_) => serverSnapshot(deletedAt: DateTime.utc(2026, 10, 3));

      await drain.drain();
      await drain.drain();

      expect(h.collectionRemote.requests, [
        'POST gc-server/copies',
        'DELETE gc-server',
      ]);
      expect(await h.collection.getCollection(), isEmpty);
    });

    test('an update behind an older parked add goes out once a newer add '
        'lands', () async {
      final add = await h.queuedAdd();
      h.collectionRemote.respond = (_) =>
          throw const GameCollectionNotFoundException(
            'Collection add returned 404',
            statusCode: 404,
          );
      await drain.drain();
      // Adding it again lands, and the acknowledgement remaps the parked add
      // onto the server's id.
      await queuedRaise(add.local.id);
      h.collectionRemote.respond = (_) => serverSnapshot();
      await drain.drain();
      await h.queuedRating(5);

      await drain.drain();

      expect(h.collectionRemote.requests, ['POST', 'POST', 'PATCH gc-server']);
    });

    test('a newer add behind an update a parked add holds waits with it: '
        'sent first, it could be undone by the update', () async {
      final add = await h.queuedAdd();
      h.collectionRemote.respond = (_) =>
          throw const GameCollectionNotFoundException(
            'Collection add returned 404',
            statusCode: 404,
          );
      await drain.drain();
      await h.queuedRating(2, id: add.local.id);
      await queuedRaise(add.local.id);
      h.collectionRemote.respond = (_) => serverSnapshot();

      await drain.drain();
      await drain.drain();

      expect(h.collectionRemote.requests, ['POST']);
    });

    test('an update behind a parked re-add is held: the removal ahead of it '
        'takes its id away', () async {
      await h.confirmedEntry();
      await h.collection.removeFromCollection('gc-server');
      await h.queuedAdd();
      await h.queuedRating(5);
      h.collectionRemote.respond = (write) => write.method == 'DELETE'
          ? serverSnapshot(deletedAt: DateTime.utc(2026, 10, 3))
          : throw const GameCollectionNotFoundException(
              'Collection add returned 404',
              statusCode: 404,
            );

      await drain.drain();
      await drain.drain();

      expect(h.collectionRemote.writes.map((w) => (w.method, w.id)), [
        ('DELETE', 'gc-server'),
        ('POST', null),
      ]);
    });
  });

  // What the sign-out question counts as stuck (#459). Each case says what is
  // held, then lets the drain send all it will: what is left is what was held.
  group('heldByStuckAdd', () {
    void refuse(String method) =>
        h.collectionRemote.respond = (write) => write.method == method
        ? throw const GameCollectionNotFoundException(
            'Collection write returned 404',
            statusCode: 404,
          )
        : serverSnapshot();

    void accept() =>
        h.collectionRemote.respond = (write) => write.method == 'DELETE'
        ? serverSnapshot(deletedAt: DateTime.utc(2026, 10, 3))
        : serverSnapshot();

    Future<List<String>> unsent() async => [
      for (final entry in await h.queue.getOutstandingEntries())
        if (!entry.isStuck) entry.id,
    ];

    Future<Set<String>> held() async => SyncQueueDrain.heldByStuckAdd(
      await h.queue.getOutstandingEntries(),
      localOnly: await h.collection.getLocalOnlyIds(),
    );

    Future<void> expectLeftBehind(Iterable<String> ids) async {
      expect(await held(), ids.toSet());
      accept();
      await drain.drain();
      await drain.drain();
      expect(await unsent(), ids);
    }

    /// Adds the fixture game, has the add refused, and returns its local id.
    Future<String> stuckAdd() async {
      final add = await h.queuedAdd();
      refuse('POST');
      await drain.drain();
      expect((await entry(add.id)).isStuck, isTrue);
      return add.local.id;
    }

    test('is an update and a removal behind one', () async {
      final id = await stuckAdd();
      await h.queuedRating(2, id: id);
      await h.collection.removeFromCollection(id);
      final behind = await unsent();
      expect(behind, hasLength(2));

      await expectLeftBehind(behind);
    });

    test('is a later add too, behind an update it holds', () async {
      final id = await stuckAdd();
      await h.queuedRating(2, id: id);
      await queuedRaise(id);
      final behind = await unsent();
      expect(behind, hasLength(2));

      await expectLeftBehind(behind);
    });

    test('is not a later add ahead of the update, nor the update: the add '
        'goes out and confirms the entry', () async {
      final id = await stuckAdd();
      await queuedRaise(id);
      await h.queuedRating(2, id: id);
      expect(await unsent(), hasLength(2));

      await expectLeftBehind(const []);
    });

    test('is nothing behind an add that is not stuck', () async {
      final add = await h.queuedAdd();
      await h.queuedRating(2, id: add.local.id);

      await expectLeftBehind(const []);
    });

    test('is nothing behind a stuck add for a confirmed entry', () async {
      await h.confirmedEntry();
      final add = await queuedRaise('gc-server');
      refuse('POST');
      await drain.drain();
      expect((await entry(add.id)).isStuck, isTrue);
      await h.queuedRating(2);

      await expectLeftBehind(const []);
    });

    test('is nothing behind a stuck update', () async {
      await h.confirmedEntry();
      await h.queuedRating(2);
      refuse('PATCH');
      await drain.drain();
      await h.queuedRating(3);
      expect(await unsent(), hasLength(1));

      await expectLeftBehind(const []);
    });

    // An op of a copy counts as any other does (#1134).
    test('is every copy op behind one, for a local-only entry', () async {
      final add = await h.queuedAdd(quantity: 2);
      final id = add.local.id;
      await h.queue.park(add.id, error: 'refused');
      await h.queuedCopyRemoval(add.op.copyId!, collectionId: id);
      await h.queuedCopyAdd(collectionId: id);
      final behind = await unsent();
      expect(behind, hasLength(3));

      await expectLeftBehind(behind);
    });

    // The add that would confirm the entry is itself held.
    test('is a removal of the copy of one, the add queued behind it, and what '
        'that add would have freed', () async {
      final add = await h.queuedAdd();
      final id = add.local.id;
      await h.queue.park(add.id, error: 'refused');
      await h.queuedCopyRemoval(add.op.copyId!, collectionId: id);
      await h.queuedAdd();
      await h.queuedRating(2, id: id);
      final behind = await unsent();
      expect(behind, hasLength(3));

      await expectLeftBehind(behind);
    });

    test('is a removal of the copy of a stuck copy add, alone', () async {
      await h.confirmedEntry(copies: ['copy-first', 'copy-second']);
      final stuck = await h.queuedCopyAdd();
      await h.queue.park(stuck.id, error: 'refused');
      final held = await h.queuedCopyRemoval(stuck.op.copyId);
      await h.queuedCopyRemoval('copy-second');
      await h.queuedRating(2);
      expect(await unsent(), hasLength(3));

      await expectLeftBehind([held.id]);
    });

    test('is the game added again behind that removal too, with what follows '
        'it', () async {
      await h.confirmedEntry();
      final stuck = await h.queuedCopyAdd();
      await h.queue.park(stuck.id, error: 'refused');
      final held = await h.queuedCopyRemoval(stuck.op.copyId);
      await h.queuedCopyRemoval('copy-first');
      final again = await h.queuedAdd();
      final rating = await h.queuedRating(2);
      expect(await unsent(), hasLength(4));

      await expectLeftBehind([held.id, again.id, rating.id]);
    });

    test('is nothing behind a stuck copy add but a removal of its '
        'copy', () async {
      await h.confirmedEntry();
      final stuck = await h.queuedCopyAdd();
      await h.queue.park(stuck.id, error: 'refused');
      await h.queuedCopyAdd();
      await h.queuedRating(2);

      await expectLeftBehind(const []);
    });

    test('is not a removal behind a copy add that goes out', () async {
      await h.confirmedEntry();
      final stuck = await h.queuedRating(1);
      await h.queue.park(stuck.id, error: 'refused');
      final add = await h.queuedCopyAdd();
      await h.queuedCopyRemoval(add.op.copyId);

      await expectLeftBehind(const []);
    });

    test('is nothing for an op that will not decode', () {
      expect(
        SyncQueueDrain.heldByStuckAdd([
          SyncQueueEntry(
            id: 'q1',
            payload: 'not json',
            createdAt: DateTime.utc(2026, 11, 28),
          ),
        ], localOnly: const {}),
        isEmpty,
      );
    });
  });

  group("one entry's copy ops stay in order (#1134)", () {
    test('copies added with a game go out one by one behind its add, under '
        'the id the server gave it', () async {
      final add = await h.queuedAdd(quantity: 3);
      var made = 0;
      final copies = ['copy-first'];
      h.collectionRemote
        ..respondCopy = ((_) {
          copies.add('copy-${++made}');
          return CollectionCopy(id: copies.last);
        })
        ..respondRead = (_) => serverSnapshot(copies: [...copies]);

      await drain.drain();

      expect(h.collectionRemote.requests, [
        'POST',
        'POST gc-server/copies',
        'GET gc-server',
        'POST gc-server/copies',
        'GET gc-server',
      ]);
      expect(h.collectionRemote.copyWrites.map((w) => w.clientRequestId), [
        for (final copyAdd in add.copyAdds)
          (copyAdd.operation as AddCopyOperation).clientRequestId,
      ]);
      expect((await h.onlyEntry()).quantity, 3);
      expect(
        await h.copiesOf(),
        unorderedEquals(['copy-first', 'copy-1', 'copy-2']),
      );
      expect(await h.queue.getOutstandingEntries(), isEmpty);
    });

    test("a removal of a copy goes out under the server's id once the copy's "
        'add lands, in the same pass', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd();
      await h.queuedCopyRemoval(add.op.copyId);

      await drain.drain();

      expect(h.collectionRemote.requests, [
        'POST gc-server/copies',
        'GET gc-server',
        'DELETE gc-server/copies/copy-server',
        'GET gc-server',
      ]);
      expect(await h.copiesOf(), ['copy-first']);
      expect(await h.queue.getOutstandingEntries(), isEmpty);
    });

    test("so does a removal of the copy a game's own add makes", () async {
      final add = await h.queuedAdd();
      await h.queuedCopyRemoval(
        add.op.copyId!,
        collectionId: add.local.id,
      );
      h.collectionRemote
        ..respond = ((_) => serverSnapshot(
          keys: {'copy-first': add.op.copyId},
        ))
        ..respondRead = (_) =>
            serverSnapshot(deletedAt: DateTime.utc(2026, 10, 3));

      await drain.drain();

      expect(h.collectionRemote.requests, [
        'POST',
        'DELETE gc-server/copies/copy-first',
        'GET gc-server',
      ]);
      expect(await h.hydrateCanWriteFixtureGame(), isTrue);
      expect(await h.queue.getOutstandingEntries(), isEmpty);
    });

    test('a removal waits behind a stuck add of its copy', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd();
      final removal = await h.queuedCopyRemoval(add.op.copyId);
      h.collectionRemote.respondCopy = (_) => throw capReached;

      await drain.drain();
      await drain.drain();
      await pumpEventQueue();

      expect(h.collectionRemote.requests, ['POST gc-server/copies']);
      final held = await entry(removal.id);
      expect(held.status, SyncStatus.pending);
      expect(held.retryCount, 0);
      expect(drain.isStale, isFalse, reason: 'it waits for a retry by hand');
    });

    test('and goes out once that add is retried', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd();
      await h.queuedCopyRemoval(add.op.copyId);
      await h.queue.park(add.id, error: 'refused');
      await drain.drain();
      expect(await h.queue.retry(add.id), isTrue);

      await drain.drain();

      expect(h.collectionRemote.requests, [
        'POST gc-server/copies',
        'GET gc-server',
        'DELETE gc-server/copies/copy-server',
        'GET gc-server',
      ]);
      expect(await h.queue.getOutstandingEntries(), isEmpty);
    });

    test("other copies' ops, and the entry's own, go on past it", () async {
      await h.confirmedEntry(copies: ['copy-first', 'copy-second']);
      final stuck = await h.queuedCopyAdd();
      await h.queue.park(stuck.id, error: 'refused');
      final held = await h.queuedCopyRemoval(stuck.op.copyId);
      await h.queuedCopyRemoval('copy-second');
      await h.queuedCopyAdd();
      await h.queuedRating(4);
      h.collectionRemote.respond = rated;

      await drain.drain();

      expect(h.collectionRemote.requests, [
        'DELETE gc-server/copies/copy-second',
        'GET gc-server',
        'POST gc-server/copies',
        'GET gc-server',
        'PATCH gc-server',
      ]);
      expect(
        (await h.queue.getOutstandingEntries()).map((e) => e.id),
        [stuck.id, held.id],
      );
    });

    test('but not the game added again: it would make no copy of its own '
        'beside the one the stuck add made', () async {
      await h.confirmedEntry();
      final stuck = await h.queuedCopyAdd();
      // It landed, and every answer was lost: the server has the copy.
      await h.queue.park(stuck.id, error: 'timeout');
      await h.queuedCopyRemoval(stuck.op.copyId);
      await h.queuedCopyRemoval('copy-first');
      final again = await h.queuedAdd();
      h.collectionRemote
        ..respondCopy = ((write) => CollectionCopy(
          id: write.copyId ?? 'copy-landed',
        ))
        ..respondRead = ((_) => serverSnapshot(copies: ['copy-landed']))
        ..respond = (_) => serverSnapshot(copies: ['copy-again']);

      await drain.drain();
      await drain.drain();

      expect(h.collectionRemote.requests, [
        'DELETE gc-server/copies/copy-first',
        'GET gc-server',
      ]);
      expect((await entry(again.id)).status, SyncStatus.pending);

      // Retried, the copy moves to the server's id and its removal takes it.
      // Only then is the game added again.
      expect(await h.queue.retry(stuck.id), isTrue);
      var removed = false;
      h.collectionRemote
        ..respondCopy = ((write) {
          removed = removed || write.method == 'DELETE';
          return CollectionCopy(id: write.copyId ?? 'copy-landed');
        })
        ..respondRead = (_) => removed
            ? serverSnapshot(deletedAt: DateTime.utc(2026, 10, 3))
            : serverSnapshot(copies: ['copy-landed']);
      h.collectionRemote.requests.clear();
      await drain.drain();

      expect(h.collectionRemote.requests, [
        'POST gc-server/copies',
        'GET gc-server',
        'DELETE gc-server/copies/copy-landed',
        'GET gc-server',
        'POST',
      ]);
      expect(await h.copiesOf(), ['copy-again']);
      expect(await h.queue.getOutstandingEntries(), isEmpty);
    });

    test('an op after the held removal makes the drain stale', () async {
      await h.confirmedEntry();
      final stuck = await h.queuedCopyAdd();
      await h.queue.park(stuck.id, error: 'refused');
      await h.queuedCopyRemoval(stuck.op.copyId);
      await h.queuedRating(4);
      // The pass hands the update back, so the count stays what it was and
      // only the schedule can say there is something to send.
      h.collectionRemote.respond = (_) =>
          throw const GameCollectionRemoteTransientException('no answer');

      await drain.drain();
      await pumpEventQueue();

      expect(drain.isStale, isTrue);
    });

    test('a copy add and removal behind the stuck entry add of a local-only '
        'entry are held', () async {
      final add = await h.queuedAdd(quantity: 2);
      final copyAdd = add.copyAdds.single.operation as AddCopyOperation;
      await h.queuedCopyRemoval(add.op.copyId!, collectionId: add.local.id);
      await h.queuedCopyRemoval(copyAdd.copyId, collectionId: add.local.id);
      h.collectionRemote.respond = (_) =>
          throw const GameCollectionNotFoundException(
            'Collection add returned 404',
            statusCode: 404,
          );

      await drain.drain();
      await drain.drain();

      expect(h.collectionRemote.requests, ['POST']);
    });

    test('nothing goes on past a removal behind the stuck entry add that '
        'makes its copy', () async {
      final add = await h.queuedAdd();
      await h.queue.park(add.id, error: 'refused');
      await h.queuedCopyRemoval(add.op.copyId!, collectionId: add.local.id);
      await h.queuedAdd();

      await drain.drain();
      await drain.drain();

      expect(h.collectionRemote.requests, isEmpty);
    });

    test('a 429 ends the pass, and hands the op back uncounted', () async {
      await h.confirmedEntry();
      final first = await h.queuedCopyAdd();
      final second = await h.queuedCopyAdd();
      final create = await h.queuedCreate();
      h.collectionRemote.respondCopy = (_) =>
          throw const GameCollectionRemoteTransientException(
            'Copy add returned 429',
            statusCode: 429,
          );

      await drain.drain();

      expect(h.collectionRemote.requests, ['POST gc-server/copies']);
      expect(h.householdRemote.creates, isEmpty);
      for (final id in [first.id, second.id, create.id]) {
        expect((await entry(id)).status, SyncStatus.pending);
        expect((await entry(id)).retryCount, 0);
      }
    });

    test('a copy add nothing waits on costs the pass no read of the '
        'queue', () async {
      await h.confirmedEntry();
      await h.queuedCopyAdd();
      await h.queuedCopyAdd();
      await h.queuedRating(4);
      h.collectionRemote.respond = rated;
      final counted = CountingQueue(h.queue);
      await drain.close();
      drain = SyncQueueDrain(
        queue: counted,
        sender: h.sender,
        collection: h.collection,
        now: h.deviceNow,
      );

      await drain.drain();

      expect(h.collectionRemote.requests, hasLength(5));
      expect(counted.reads, 2, reason: 'to send, and to settle');
    });
  });

  test('an op rewritten after the listing waits for a pass that reads '
      'it again', () async {
    await h.confirmedEntry();
    final create = await h.queuedCreate();
    await h.queuedRating(2);
    // While the create is out, something else (a hydrate's merge, say)
    // remaps the entry's ops: the update this pass listed is stale.
    h.householdRemote.respond = (_) async {
      await h.queue.remapCollectionId(
        oldCollectionId: 'gc-server',
        newCollectionId: 'gc-moved',
      );
      return serverHousehold();
    };
    h.collectionRemote.respond = (_) => serverSnapshot(id: 'gc-moved');

    await drain.drain();
    expect((await entry(create.id)).status, SyncStatus.completed);
    expect(h.collectionRemote.writes, isEmpty);

    await drain.drain();
    expect(h.collectionRemote.writes.single.id, 'gc-moved');
  });

  group('the session ending', () {
    test('close stops the pass at the next op', () async {
      await h.queuedCreate(name: 'First');
      await h.queuedCreate(name: 'Second');
      h.householdRemote.respond = (create) async {
        await drain.close();
        return serverHousehold(id: 'hh-${create.name}');
      };

      await drain.drain();

      expect(h.householdRemote.creates.map((c) => c.name), ['First']);
    });

    test('a teardown mid-pass ends it quietly', () async {
      final logger = _MockLogger();
      await drain.close();
      drain = SyncQueueDrain(
        queue: h.queue,
        sender: h.sender,
        collection: h.collection,
        now: h.deviceNow,
        logger: logger,
      );
      await h.queuedCreate(name: 'First');
      await h.queuedCreate(name: 'Second');
      h.householdRemote.respond = (_) async {
        // The scope pop, in get_it's order: the drain was registered after
        // the repositories, so it is closed before they are disposed.
        await drain.close();
        await h.households.onDispose();
        await h.queue.onDispose();
        return serverHousehold();
      };

      await expectLater(drain.drain(), completes);
      expect(h.householdRemote.creates, hasLength(1));
      verifyNever(
        () => logger.error(
          any(),
          error: any(named: 'error'),
          stackTrace: any(named: 'stackTrace'),
          context: any(named: 'context'),
        ),
      );
    });

    test('a fault while the drain is open is logged, a StateError '
        'included', () async {
      // Say a row the queue can't read: nothing is ending, so it is a fault
      // to report, not a teardown to pass over.
      final logger = _MockLogger();
      final queue = _MockQueue();
      when(queue.watchPendingCount).thenAnswer((_) => Stream.value(1));
      when(queue.getOutstandingEntries).thenThrow(StateError('unreadable row'));
      final open = SyncQueueDrain(
        queue: queue,
        sender: h.sender,
        collection: h.collection,
        now: h.deviceNow,
        logger: logger,
      );
      addTearDown(open.close);

      await open.drain();

      verify(
        () => logger.error(
          'Sync queue pass failed',
          error: any(named: 'error', that: isA<StateError>()),
          stackTrace: any(named: 'stackTrace'),
        ),
      ).called(1);
    });

    test('a switch away between send and acknowledgement re-sends after '
        'the claim, and the key makes it a replay (#435)', () async {
      final queued = await h.queuedCreate();
      // The server creates it, but the session ends before the answer is
      // recorded: the acknowledgement meets disposed repositories, and the
      // entry is left claimed.
      h.householdRemote.respond = (_) async {
        await h.newSession();
        return serverHousehold();
      };
      await drain.drain();
      await drain.close();

      // Back on this server: a new session, a new drain.
      h.householdRemote.respond = (_) => serverHousehold();
      drain = openDrain();
      await drain.drain();
      expect(
        h.householdRemote.creates,
        hasLength(1),
        reason: 'the first claim still holds the entry',
      );

      // Past the lease: the queue frees a claim only once it is older.
      h.advance(SyncQueueEntry.claimLease + const Duration(seconds: 1));
      await drain.drain();

      expect(h.householdRemote.creates.map((c) => c.clientRequestId), [
        queued.op.localId,
        queued.op.localId,
      ]);
      expect((await entry(queued.id)).status, SyncStatus.completed);
      final households = await h.households.watchHouseholds().first;
      expect(households.map((x) => x.id), ['hh-server']);
    });

    test('a restart with work still queued delivers it', () async {
      final queued = await h.queuedCreate();
      await drain.close();
      await h.newSession();
      drain = openDrain();

      await drain.drain();

      expect((await entry(queued.id)).status, SyncStatus.completed);
    });
  });

  test('a replayed create the server has since deleted disappears '
      'locally (#438)', () async {
    // The first send landed but its answer was lost, and the household was
    // deleted on another device before this retry. The key's replay returns
    // it with deletedAt set, onto the local-only optimistic row.
    final queued = await h.queuedCreate();
    h.householdRemote.respond = (_) =>
        serverHousehold(deletedAt: DateTime.utc(2026, 10, 2));

    await drain.drain();

    expect((await entry(queued.id)).status, SyncStatus.completed);
    expect(await h.households.watchHouseholds().first, isEmpty);
    expect(
      h.households.reconciledHouseholdId(queued.household.id),
      'hh-server',
    );
  });

  group('a refused session (401)', () {
    test('hands the op back, stops, and asks the auth layer once', () async {
      final first = await h.queuedCreate(name: 'First');
      await h.queuedCreate(name: 'Second');
      h.householdRemote.respond = (_) =>
          throw const HouseholdRemoteTransientException(
            'Household create failed',
            statusCode: 401,
          );

      await drain.drain();

      expect(revalidations, 1);
      expect(h.householdRemote.creates, hasLength(1));
      final released = await entry(first.id);
      expect(released.status, SyncStatus.pending);
      expect(released.retryCount, 0);
    });

    test('a revalidation that throws stays inside the pass', () async {
      await h.queuedCreate();
      h.householdRemote.respond = (_) =>
          throw const HouseholdRemoteTransientException(
            'Household create failed',
            statusCode: 401,
          );
      await drain.close();
      drain = SyncQueueDrain(
        queue: h.queue,
        sender: h.sender,
        collection: h.collection,
        revalidateSession: () async => throw StateError('auth is down'),
        now: h.deviceNow,
      );

      await expectLater(drain.drain(), completes);
    });
  });

  group('collection sharing and excluded games (#493)', () {
    setUp(() => h.joined());

    const exclusionPath = '$kHouseholdId/excluded-games/gc-server';

    /// The viewer's excluded game rows, by entry, with their state.
    Future<Map<String, ExcludedGameState>> excluded() async => {
      for (final row
          in await h.db.select(h.db.householdExcludedGamesTable).get())
        row.collectionEntryId: ExcludedGameState.values.byName(row.state),
    };

    test('two sharing changes go out in one pass, in order', () async {
      await h.sharing.setCollectionSharing(kHouseholdId, on: false);
      await h.sharing.setCollectionSharing(kHouseholdId, on: true);
      await h.sharing.setCollectionSharing(kHouseholdId, on: false);

      await drain.drain();

      expect(h.sharingRemote.requests.map((r) => r.collectionSharing), [
        false,
        true,
        false,
      ]);
      final me = (await h.households.getCurrentUserMember(kHouseholdId))!;
      expect(
        (me.collectionSharing, me.collectionSharingWaiting),
        (
          false,
          false,
        ),
      );
      expect(await h.queue.getOutstandingEntries(), isEmpty);
    });

    test("a refused sharing change holds the household's later one for the "
        'rest of the pass, not after', () async {
      final off = await h.sharing.setCollectionSharing(kHouseholdId, on: false);
      await h.sharing.setCollectionSharing(kHouseholdId, on: true);
      h.sharingRemote.refuse = (request) {
        if (request.collectionSharing == false) {
          throw const CollectionSharingPermanentException(
            'Request returned 403',
            statusCode: 403,
          );
        }
      };

      await drain.drain();
      expect(h.sharingRemote.requests, hasLength(1));
      expect((await entry(off.syncQueueId)).isStuck, isTrue);

      await drain.drain();
      expect(h.sharingRemote.requests.map((r) => r.collectionSharing), [
        false,
        true,
      ]);
    });

    test("another household's sharing change is not held", () async {
      await h.joined(householdId: 'hh-2');
      await h.sharing.setCollectionSharing('hh-2', on: false);
      await h.sharing.setCollectionSharing(kHouseholdId, on: false);
      h.sharingRemote.refuse = (request) {
        if (request.path == 'hh-2') {
          throw const CollectionSharingPermanentException(
            'Request returned 403',
            statusCode: 403,
          );
        }
      };

      await drain.drain();

      expect(h.sharingRemote.requests.map((r) => r.path), [
        'hh-2',
        kHouseholdId,
      ]);
    });

    test("an exclusion behind its entry's local add goes out in the same "
        'pass, under the server id', () async {
      final add = await h.queuedAdd();
      final exclusion = await h.queuedExclusion();
      expect(exclusion.op.collectionEntryId, add.local.id);

      await drain.drain();

      expect(h.collectionRemote.requests, ['POST']);
      expect(h.sharingRemote.requests.map((r) => (r.method, r.path)), [
        ('POST', exclusionPath),
      ]);
      expect((await entry(exclusion.id)).status, SyncStatus.completed);
      expect(await excluded(), {'gc-server': ExcludedGameState.excluded});
    });

    test("an exclusion behind its entry's stuck add is held, and named as "
        'held by it', () async {
      await h.queuedAdd();
      final exclusion = await h.queuedExclusion();
      h.collectionRemote.respond = (_) =>
          throw const GameCollectionNotFoundException(
            'Collection add returned 404',
            statusCode: 404,
          );

      await drain.drain();
      await drain.drain();

      expect(h.sharingRemote.requests, isEmpty);
      expect(
        SyncQueueDrain.heldByStuckAdd(
          await h.queue.getOutstandingEntries(),
          localOnly: await h.collection.getLocalOnlyIds(),
        ),
        {exclusion.id},
      );
    });

    test('an exclusion of a confirmed entry goes out behind its other '
        'ops, and a restore after it', () async {
      await h.confirmedEntry();
      await h.queuedRating(2);
      await h.queuedExclusion();
      await h.sharing.restoreExcludedGame(kHouseholdId, 'gc-server');
      // Both remotes' requests, in the order they went out.
      final sent = <String>[];
      h.collectionRemote.respond = (write) {
        sent.add('collection PATCH');
        return rated(write);
      };
      h.sharingRemote.refuse = (request) =>
          sent.add('sharing ${request.method}');

      await drain.drain();

      expect(h.collectionRemote.requests, ['PATCH gc-server']);
      expect(sent, ['collection PATCH', 'sharing POST', 'sharing DELETE']);
      expect(await excluded(), isEmpty);
      expect(await h.queue.getOutstandingEntries(), isEmpty);
    });
  });
}
