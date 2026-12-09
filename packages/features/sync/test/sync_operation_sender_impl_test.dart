import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';
import 'package:sync_queue/sync_queue.dart';

import 'support/harness.dart';

/// A logger that keeps what it is given, as one line of text each.
class _RecordingLogger implements BgeLogger {
  final List<String> lines = [];
  int warnings = 0;

  void _add(String message, Object? error, Map<String, dynamic>? context) =>
      lines.add('$message $context $error');

  @override
  String get name => 'bge.test';

  @override
  void verbose(
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, dynamic>? context,
  }) => _add(message, error, context);

  @override
  void debug(
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, dynamic>? context,
  }) => _add(message, error, context);

  @override
  void info(
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, dynamic>? context,
  }) => _add(message, error, context);

  @override
  void warn(
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, dynamic>? context,
  }) {
    warnings++;
    _add(message, error, context);
  }

  @override
  void error(
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, dynamic>? context,
  }) {
    warnings++;
    _add(message, error, context);
  }
}

/// What the real remote throws for each answer a copy route or an entry's
/// read can give.
const throttled = GameCollectionRemoteTransientException(
  'The copy request was throttled',
  statusCode: 429,
);
const serverDown = GameCollectionRemoteTransientException(
  'The copy request returned 503',
  statusCode: 503,
);
const noAnswer = GameCollectionRemoteTransientException('connection refused');
const signedOut = GameCollectionRemoteTransientException(
  'The copy request returned 401',
  statusCode: 401,
);
const unreadable = GameCollectionRemotePermanentException(
  'The answer could not be read',
  statusCode: 200,
);
const entryGone = GameCollectionNotFoundException(
  'The copy request returned 404',
  statusCode: 404,
);
const copyGone = GameCollectionCopyNotFoundException(
  'The copy request returned 404',
  statusCode: 404,
);

/// A copy with everything said about it that its owner alone may read.
final copyDraft = CopyDraft(
  condition: GameCondition.values.first,
  acquiredOn: PartialDate.year(1987),
  acquiredFrom: 'Swapped at the fair',
  pricePaid: const Money(amount: 4999, currency: 'USD'),
  currentValue: const Money(amount: 2500, currency: 'USD'),
  note: 'From grandma',
);

/// The fixture entry removed, then added again and that copy removed, all
/// before any of it was sent, with the entry's removal since confirmed. Its row
/// is kept, removed, for the re-add still queued. The entry is [confirmed]
/// already, or is here.
Future<({AddToCollectionOperation op, String id, String removalId})>
_keptForReAdd(Harness h, {bool confirmed = false}) async {
  if (!confirmed) await h.confirmedEntry();
  final gone = await h.collection.removeFromCollection('gc-server');
  final again = await h.queuedAdd();
  final removal = await h.queuedCopyRemoval(again.op.copyId!);
  h.collectionRemote.respond = (_) =>
      serverSnapshot(deletedAt: DateTime.utc(2026, 10, 3));
  await h.sender.deliver(gone!.syncQueueId, gone.operation);
  expect(await h.collection.getLocalOnlyIds(), {'gc-server'});
  return (op: again.op, id: again.id, removalId: removal.id);
}

TypeMatcher<SyncFailed> failed(SyncFailure failure) =>
    isA<SyncFailed>().having((d) => d.failure, 'failure', failure);

/// An error whose text holds [text], as a transport error's request data
/// can (#493).
class _Leaky {
  const _Leaky(this.text);

  final String text;

  @override
  String toString() => 'request data: {"reason": "$text"}';
}

/// Throws [error], which is an [Exception] or an [Error].
Never _raise(Object error) => switch (error) {
  final Exception exception => throw exception,
  final Error thrown => throw thrown,
  _ => throw ArgumentError.value(error, 'error', 'is no Exception or Error'),
};

/// The reason an exclusion fixture gives: the member's own note.
const _privateReason = 'Lent to my sister until spring';

/// The one delivery path both the inline create and the drain take (#121).
///
/// Runs the real repositories over one in-memory database, so what a test
/// reads back is what the queue and the cache actually hold, and fakes only
/// the network.
void main() {
  late Harness h;

  setUp(() async => h = await Harness.open());
  tearDown(() => h.close());

  group('a household create', () {
    test('is sent keyed by its localId, reconciled, and completed', () async {
      final queued = await h.queuedCreate(name: 'Game Night');

      final delivery = await h.sender.deliver(queued.id, queued.op);

      expect(delivery, isA<SyncDelivered>());
      expect((delivery as SyncDelivered).householdId, 'hh-server');
      expect(
        h.householdRemote.creates.single.clientRequestId,
        queued.op.localId,
      );
      expect(h.householdRemote.creates.single.name, 'Game Night');
      expect((await h.entry(queued.id)).status, SyncStatus.completed);
      final household = (await h.households.watchHouseholds().first).single;
      expect(household.id, 'hh-server');
      expect(household.isLocalOnly, isFalse);
    });

    test("the sender passes the op's reach to createHousehold", () async {
      final queued = await h.queuedCreate(reach: Reach.friends);

      await h.sender.deliver(queued.id, queued.op);

      expect(h.householdRemote.creates.single.reach, Reach.friends);
    });

    test('a create that names no reach sends none', () async {
      final queued = await h.queuedCreate();

      await h.sender.deliver(queued.id, queued.op);

      expect(h.householdRemote.creates.single.reach, isNull);
    });

    test('is not sent when another sender holds it', () async {
      final queued = await h.queuedCreate();
      expect(await h.queue.claim(queued.id), isTrue);

      final delivery = await h.sender.deliver(queued.id, queued.op);

      expect(delivery, isA<SyncNotClaimed>());
      expect(h.householdRemote.creates, isEmpty);
    });

    test('refused as it stands, is parked, not cancelled', () async {
      final queued = await h.queuedCreate();
      h.householdRemote.respond = (_) =>
          throw const HouseholdRemotePermanentException(
            'Household create returned 400',
            statusCode: 400,
          );

      final delivery = await h.sender.deliver(queued.id, queued.op);

      expect(delivery, isA<SyncParked>());
      final entry = await h.entry(queued.id);
      expect(entry.status, SyncStatus.failed);
      expect(entry.isExhausted, isTrue);
      expect(entry.lastError, contains('400'));
      final household = (await h.households.watchHouseholds().first).single;
      expect(
        household.id,
        queued.household.id,
        reason: 'kept, not rolled back',
      );
      expect(household.isLocalOnly, isTrue);
    });

    test('a 2xx whose body would not parse is counted, never parked: the '
        'server made the household, and the retry settles it', () async {
      final queued = await h.queuedCreate();
      h.householdRemote.respond = (_) =>
          throw const HouseholdRemotePermanentException(
            'Household create response missing a "household" object',
            statusCode: 201,
          );

      final unread = await h.sender.deliver(queued.id, queued.op);

      expect(
        unread,
        isA<SyncFailed>().having(
          (d) => d.failure,
          'failure',
          SyncFailure.localFault,
        ),
      );
      final entry = await h.entry(queued.id);
      expect(entry.retryCount, 1);
      expect(entry.isExhausted, isFalse);

      // The retry carries the same key (#131), so the server answers with
      // the household the first attempt made, and the optimistic row moves
      // onto it instead of sitting beside the hydrate's copy.
      h.householdRemote.respond = (_) => serverHousehold();
      final retried = await h.sender.deliver(queued.id, queued.op);

      expect(retried, isA<SyncDelivered>());
      expect(h.householdRemote.creates.map((c) => c.clientRequestId).toSet(), {
        queued.op.localId,
      });
      final households = await h.households.watchHouseholds().first;
      expect(households.single.id, 'hh-server');
    });

    group('a transient failure', () {
      Future<(SyncDelivery, SyncQueueEntry)> failWith(int? status) async {
        final queued = await h.queuedCreate();
        h.householdRemote.respond = (_) =>
            throw HouseholdRemoteTransientException(
              'Household create failed',
              statusCode: status,
            );
        final delivery = await h.sender.deliver(queued.id, queued.op);
        return (delivery, await h.entry(queued.id));
      }

      for (final status in [500, 502, 503, 409]) {
        test('$status is counted: the application processed it', () async {
          final (delivery, entry) = await failWith(status);

          expect(
            delivery,
            isA<SyncFailed>().having(
              (d) => d.failure,
              'failure',
              SyncFailure.serverError,
            ),
          );
          expect(entry.status, SyncStatus.failed);
          expect(entry.retryCount, 1);
        });
      }

      for (final status in [null, 403, 404, 407, 408, 429, 302]) {
        test('$status is handed back uncounted: it never reached the '
            'application', () async {
          final (delivery, entry) = await failWith(status);

          expect(
            delivery,
            isA<SyncFailed>().having(
              (d) => d.failure,
              'failure',
              SyncFailure.unreachable,
            ),
          );
          expect(entry.status, SyncStatus.pending);
          expect(entry.retryCount, 0);
        });
      }

      test('401 is handed back uncounted as a refused session', () async {
        final (delivery, entry) = await failWith(401);

        expect(
          delivery,
          isA<SyncFailed>().having(
            (d) => d.failure,
            'failure',
            SyncFailure.sessionRejected,
          ),
        );
        expect(entry.status, SyncStatus.pending);
        expect(entry.retryCount, 0);
      });

      test('a 2xx this device could not decode is counted', () async {
        final (delivery, entry) = await failWith(201);

        expect(
          delivery,
          isA<SyncFailed>().having(
            (d) => d.failure,
            'failure',
            SyncFailure.localFault,
          ),
        );
        expect(entry.retryCount, 1);
      });
    });

    test('a request the server would refuse is a counted client fault, '
        'never parked', () async {
      final queued = await h.queuedCreate();
      h.householdRemote.respond = (_) =>
          throw ArgumentError.value('', 'clientRequestId');

      final delivery = await h.sender.deliver(queued.id, queued.op);

      expect(
        delivery,
        isA<SyncFailed>().having(
          (d) => d.failure,
          'failure',
          SyncFailure.invalidOp,
        ),
      );
      final entry = await h.entry(queued.id);
      expect(entry.retryCount, 1);
      expect(entry.isExhausted, isFalse);
    });

    test('a reconcile that fails after the server created it is counted, '
        'not handed back', () async {
      final queued = await h.queuedCreate();
      // The household repository goes with its session; the queue is still
      // open, so the failure can be recorded.
      await h.households.onDispose();

      final delivery = await h.sender.deliver(queued.id, queued.op);

      expect(
        delivery,
        isA<SyncFailed>().having(
          (d) => d.failure,
          'failure',
          SyncFailure.localFault,
        ),
      );
      final entry = await h.entry(queued.id);
      expect(entry.status, SyncStatus.failed);
      expect(entry.retryCount, 1);
    });

    test('a queue write that fails is logged, and the outcome still '
        'returned', () async {
      final queued = await h.queuedCreate();
      h.householdRemote.respond = (_) async {
        // The session ends mid-send: every write after this throws.
        await h.queue.onDispose();
        throw const HouseholdRemoteTransientException(
          'Household create failed',
          statusCode: 503,
        );
      };

      final delivery = await h.sender.deliver(queued.id, queued.op);

      expect(delivery, isA<SyncFailed>());
    });

    test('a claim that throws is the one failure deliver lets out', () async {
      final queued = await h.queuedCreate();
      await h.queue.onDispose();

      await expectLater(
        h.sender.deliver(queued.id, queued.op),
        throwsStateError,
      );
      expect(h.householdRemote.creates, isEmpty);
    });
  });

  group('sendNow', () {
    test('sends as deliver does', () async {
      final queued = await h.queuedCreate();

      final delivery = await h.sender.sendNow(
        queued.id,
        queued.op,
        onClaimFailed: (_, _) => fail('the claim did not fail'),
      );

      expect(delivery, isA<SyncDelivered>());
      expect(h.householdRemote.creates, hasLength(1));
    });

    test('hands a claim that throws to onClaimFailed, and reads as not '
        'claimed', () async {
      final queued = await h.queuedCreate();
      await h.queue.onDispose();
      Object? failed;

      final delivery = await h.sender.sendNow(
        queued.id,
        queued.op,
        onClaimFailed: (error, _) => failed = error,
      );

      expect(delivery, isA<SyncNotClaimed>());
      expect(failed, isStateError);
      expect(h.householdRemote.creates, isEmpty);
    });
  });

  group('deliverEntry', () {
    Future<void> corrupt(String entryId) => h.db.customStatement(
      'UPDATE sync_queue SET payload = ? WHERE id = ?',
      ['{not json', entryId],
    );

    test('sends the op the entry holds', () async {
      final queued = await h.queuedCreate();

      final delivery = await h.sender.deliverEntry(await h.entry(queued.id));

      expect(delivery, isA<SyncDelivered>());
      expect(
        h.householdRemote.creates.single.clientRequestId,
        queued.op.localId,
      );
    });

    test('leaves an op rewritten since it was read for a sender that reads '
        'it again', () async {
      await h.confirmedEntry(serverId: 'gc-old');
      await h.queuedRating(4, id: 'gc-old');
      final read = (await h.queue.getPendingEntries()).single;
      await h.queue.remapCollectionId(
        oldCollectionId: 'gc-old',
        newCollectionId: 'gc-server',
      );
      h.collectionRemote.respond = (_) => serverSnapshot(rating: 4);

      final stale = await h.sender.deliverEntry(read);

      expect(stale, isA<SyncNotClaimed>());
      expect(h.collectionRemote.writes, isEmpty);

      final reread = (await h.queue.getPendingEntries()).single;
      expect(await h.sender.deliverEntry(reread), isA<SyncDelivered>());
      expect(h.collectionRemote.writes.single.id, 'gc-server');
    });

    test('counts a payload that will not decode, and sends nothing', () async {
      final queued = await h.queuedCreate();
      await corrupt(queued.id);

      final delivery = await h.sender.deliverEntry(await h.entry(queued.id));

      expect(
        delivery,
        isA<SyncFailed>().having(
          (d) => d.failure,
          'failure',
          SyncFailure.invalidOp,
        ),
      );
      expect(h.householdRemote.creates, isEmpty);
      final entry = await h.entry(queued.id);
      expect(entry.retryCount, 1);
      expect(entry.isExhausted, isFalse, reason: 'counted, never parked');
    });

    test('leaves an unreadable entry alone while another sender holds '
        'it', () async {
      final queued = await h.queuedCreate();
      await corrupt(queued.id);
      expect(await h.queue.claim(queued.id), isTrue);

      final delivery = await h.sender.deliverEntry(await h.entry(queued.id));

      expect(delivery, isA<SyncNotClaimed>());
      expect((await h.entry(queued.id)).retryCount, 0);
    });
  });

  group('a collection write', () {
    Future<SyncQueueEntry> onlyPending() async =>
        (await h.queue.getPendingEntries()).single;

    test('an add is sent and reconciled onto the server id', () async {
      final queued = await h.queuedAdd();

      final delivery = await h.sender.deliver(queued.id, queued.op);

      expect(delivery, isA<SyncDelivered>());
      final write = h.collectionRemote.writes.single;
      expect(write.method, 'POST');
      expect(write.fields['platformGameId'], kPlatformGameId);
      expect(write.fields['medium'], GameMedium.physical);
      expect(write.fields['copy'], isNull, reason: 'nothing is said of it');
      expect(write.fields['clientRequestId'], queued.op.copyId);
      final added = await h.onlyEntry();
      expect(added.id, 'gc-server');
      expect(added.quantity, 1);
      expect(await h.copiesOf(), ['copy-first']);
      expect(added.isDirty, isFalse);
      expect(added.isLocalOnly, isFalse);
      expect((await h.entry(queued.id)).status, SyncStatus.completed);
    });

    test('a re-add queued behind the removal of its entry is left for the '
        'drain, unclaimed (#45)', () async {
      await h.confirmedEntry();
      await h.collection.removeFromCollection('gc-server');
      final again = await h.queuedAdd();
      expect(again.op.localId, 'gc-server');

      final delivery = await h.sender.deliver(again.id, again.op);

      expect(delivery, isA<SyncNotClaimed>());
      expect(h.collectionRemote.requests, isEmpty);
      expect((await h.entry(again.id)).status, SyncStatus.pending);
      expect((await h.entry(again.id)).retryCount, 0);
    });

    test('a re-add behind a parked removal of its entry is sent, as the '
        'drain would send it (#45)', () async {
      await h.confirmedEntry();
      await h.collection.removeFromCollection('gc-server');
      final removal = (await h.queue.getPendingEntries()).single;
      await h.queue.park(removal.id, error: 'refused');
      final again = await h.queuedAdd();

      final delivery = await h.sender.deliver(again.id, again.op);

      expect(delivery, isA<SyncDelivered>());
      expect(h.collectionRemote.requests, ['POST']);
    });

    test('an update behind a parked add for a local-only entry is left for '
        'the drain (#45)', () async {
      final add = await h.queuedAdd();
      await h.queue.park(add.id, error: 'refused');
      final update = await h.queuedRating(4, id: add.local.id);

      final delivery = await h.sender.deliver(update.id, update.op);

      expect(delivery, isA<SyncNotClaimed>());
      expect(h.collectionRemote.writes, isEmpty);
      expect((await h.entry(update.id)).status, SyncStatus.pending);
    });

    test('a re-add whose entry an earlier ack moved to the server id is held '
        'behind the removal queued before it there (#45)', () async {
      final first = await h.queuedAdd();
      await h.collection.removeFromCollection(first.local.id);
      final second = await h.queuedAdd();
      // The first add's acknowledgement moves both ops behind it to
      // gc-server, while the second's caller still holds the local id.
      await h.collection.reconcileFromServer(
        serverSnapshot(),
        completedSyncQueueId: first.id,
      );
      expect(second.op.localId, first.local.id);

      final delivery = await h.sender.deliver(second.id, second.op);

      expect(delivery, isA<SyncNotClaimed>());
      expect(h.collectionRemote.writes, isEmpty);
      final held = await h.entry(second.id);
      expect(held.status, SyncStatus.pending);
      expect((held.operation as AddToCollectionOperation).localId, 'gc-server');
    });

    test('an add is sent once the ops queued before it for its entry are '
        'done', () async {
      await h.confirmedEntry();
      await h.collection.removeFromCollection('gc-server');
      final again = await h.queuedAdd();
      h.collectionRemote.respond = (write) => write.method == 'DELETE'
          ? serverSnapshot(deletedAt: DateTime.utc(2026, 10, 3))
          : serverSnapshot(copies: ['copy-again']);
      final removal = (await h.queue.getPendingEntries()).first;
      await h.sender.deliver(removal.id, removal.operation);

      final delivery = await h.sender.deliver(again.id, again.op);

      expect(delivery, isA<SyncDelivered>());
      expect(h.collectionRemote.requests, ['DELETE gc-server', 'POST']);
      expect(await h.copiesOf(), ['copy-again']);
    });

    test('an add whose 2xx body would not parse is counted, never '
        'parked', () async {
      final queued = await h.queuedAdd();
      h.collectionRemote.respond = (_) =>
          throw const GameCollectionRemotePermanentException(
            'Collection add returned a body that is not JSON',
            statusCode: 201,
          );

      final delivery = await h.sender.deliver(queued.id, queued.op);

      expect(
        delivery,
        isA<SyncFailed>().having(
          (d) => d.failure,
          'failure',
          SyncFailure.localFault,
        ),
      );
      final entry = await h.entry(queued.id);
      expect(entry.retryCount, 1);
      expect(entry.isExhausted, isFalse);
    });

    test('an update is sent to the entry it names', () async {
      await h.confirmedEntry();
      final update = await h.queuedRating(4);
      h.collectionRemote.respond = (_) => serverSnapshot(rating: 4);

      final delivery = await h.sender.deliver(update.id, update.op);

      expect(delivery, isA<SyncDelivered>());
      final write = h.collectionRemote.writes.single;
      expect(write.method, 'PATCH');
      expect(write.id, 'gc-server');
      expect(write.fields['rating'], 4);
      expect(write.fields['clear'], isEmpty);
      final updated = await h.onlyEntry();
      expect(updated.rating, 4);
      expect(updated.isDirty, isFalse);
    });

    test('an update the server answers with a tombstone purges the '
        'entry', () async {
      // Removed on another device: the backend answers a PATCH on a
      // tombstoned entry with 200 and `deletedAt` set.
      await h.confirmedEntry();
      final update = await h.queuedRating(4);
      h.collectionRemote.respond = (_) =>
          serverSnapshot(rating: 4, deletedAt: DateTime.utc(2026, 10, 3));

      final delivery = await h.sender.deliver(update.id, update.op);

      expect(delivery, isA<SyncDelivered>());
      expect(await h.collection.getCollection(), isEmpty);
      expect(await h.hydrateCanWriteFixtureGame(), isTrue);
      expect((await h.entry(update.id)).status, SyncStatus.completed);
    });

    test('a removal is sent, and the tombstone purged', () async {
      await h.confirmedEntry();
      await h.collection.removeFromCollection('gc-server');
      final remove = await onlyPending();
      h.collectionRemote.respond = (_) =>
          serverSnapshot(deletedAt: DateTime.utc(2026, 10, 3));

      final delivery = await h.sender.deliver(remove.id, remove.operation);

      expect(delivery, isA<SyncDelivered>());
      expect(h.collectionRemote.writes.single.method, 'DELETE');
      expect(await h.hydrateCanWriteFixtureGame(), isTrue);
      expect((await h.entry(remove.id)).status, SyncStatus.completed);
    });

    test('a removal the server already applied is settled as a '
        'delivery', () async {
      await h.confirmedEntry();
      await h.collection.removeFromCollection('gc-server');
      final remove = await onlyPending();
      h.collectionRemote.respond = (_) =>
          throw const GameCollectionAlreadyRemovedException(
            'Collection remove returned 404',
            statusCode: 404,
          );

      final delivery = await h.sender.deliver(remove.id, remove.operation);

      expect(delivery, isA<SyncDelivered>());
      expect(
        await h.hydrateCanWriteFixtureGame(),
        isTrue,
        reason: 'no dirty tombstone left for a merge to skip',
      );
      expect((await h.entry(remove.id)).status, SyncStatus.completed);
    });

    test('an entry the server does not have is parked', () async {
      await h.confirmedEntry();
      final update = await h.queuedRating(4);
      h.collectionRemote.respond = (_) =>
          throw const GameCollectionNotFoundException(
            'Collection update returned 404',
            statusCode: 404,
          );

      final delivery = await h.sender.deliver(update.id, update.op);

      expect(delivery, isA<SyncParked>());
      expect((await h.entry(update.id)).isExhausted, isTrue);
      expect((await h.onlyEntry()).isDirty, isTrue);
    });

    test('a proxy 404 on a collection write is handed back', () async {
      await h.confirmedEntry();
      await h.collection.removeFromCollection('gc-server');
      final remove = await onlyPending();
      h.collectionRemote.respond = (_) =>
          throw const GameCollectionRemoteTransientException(
            'Collection remove returned 404 — the route was not reachable',
            statusCode: 404,
          );

      final delivery = await h.sender.deliver(remove.id, remove.operation);

      expect(
        delivery,
        isA<SyncFailed>().having(
          (d) => d.failure,
          'failure',
          SyncFailure.unreachable,
        ),
      );
      final entry = await h.entry(remove.id);
      expect(entry.status, SyncStatus.pending);
      expect(entry.retryCount, 0);
    });

    test('an id the remote will not put in a path is a counted client '
        'fault', () async {
      final entry = await h.queue.enqueue(
        const RemoveFromCollectionOperation(collectionId: 'gc/server'),
      );
      // What the real remote throws, before any request, for an id that
      // could reach another route.
      h.collectionRemote.respond = (write) =>
          throw ArgumentError.value(write.id, 'id');

      final delivery = await h.sender.deliver(entry.id, entry.operation);

      expect(
        delivery,
        isA<SyncFailed>().having(
          (d) => d.failure,
          'failure',
          SyncFailure.invalidOp,
        ),
      );
      final counted = await h.entry(entry.id);
      expect(counted.retryCount, 1);
      expect(counted.isExhausted, isFalse, reason: 'never parked');
    });

    test(
      'a medium this build does not know is a counted client fault',
      () async {
        final entry = await h.queue.enqueue(
          const AddToCollectionOperation(
            localId: 'gc-local',
            platformGameId: kPlatformGameId,
            medium: 'Holographic',
          ),
        );

        final delivery = await h.sender.deliver(entry.id, entry.operation);

        expect(
          delivery,
          isA<SyncFailed>().having(
            (d) => d.failure,
            'failure',
            SyncFailure.invalidOp,
          ),
        );
        expect(h.collectionRemote.writes, isEmpty);
      },
    );
  });

  group('a collection write (#1134)', () {
    test('an add answered with the copy under its key moves its local copy to '
        "the server's, and a removal queued against it", () async {
      final add = await h.queuedAdd();
      final copyId = add.op.copyId!;
      final removal = await h.queuedCopyRemoval(
        copyId,
        collectionId: add.local.id,
      );
      h.collectionRemote.respond = (_) => serverSnapshot(
        copies: ['copy-server'],
        keys: {'copy-server': copyId},
      );

      final delivery = await h.sender.deliver(add.id, add.op);

      expect(delivery, isA<SyncDelivered>());
      final moved = await h.entry(removal.id);
      expect(moved.status, SyncStatus.pending);
      final op = moved.operation as RemoveCopyOperation;
      expect(op.collectionId, 'gc-server');
      expect(op.copyId, 'copy-server');
      expect(op.removedOn, kRemovedOn);
      expect(h.collection.reconciledCopyId(copyId), 'copy-server');
    });

    test("the copy under the add's key is the one it made, with others "
        'listed', () async {
      // Two copies of other devices are listed, one on each side of it.
      final add = await h.queuedAdd();
      final copyId = add.op.copyId!;
      final removal = await h.queuedCopyRemoval(
        copyId,
        collectionId: add.local.id,
      );
      h.collectionRemote.respond = (_) => serverSnapshot(
        copies: ['copy-theirs', 'copy-mine', 'copy-older'],
        keys: {'copy-theirs': 'key-theirs', 'copy-mine': copyId},
      );

      await h.sender.deliver(add.id, add.op);
      await h.sender.deliverEntry(await h.entry(removal.id));

      expect(h.collection.reconciledCopyId(copyId), 'copy-mine');
      expect(h.collectionRemote.requests, [
        'POST',
        'DELETE gc-server/copies/copy-mine',
        'GET gc-server',
      ]);
      expect(await h.copiesOf(), ['copy-older', 'copy-theirs']);
      expect(await h.queue.getOutstandingEntries(), isEmpty);
    });

    for (final (what, keys) in <(String, Map<String, String?>)>[
      ('under another key', {'copy-theirs': 'key-theirs'}),
      ('under no key', const {}),
    ]) {
      test('a copy $what is not taken for it: the removal is completed unsent, '
          "and the other device's copy stays", () async {
        // Another device had added the game already, with one copy: the
        // server made none for this add.
        final add = await h.queuedAdd();
        final removal = await h.queuedCopyRemoval(
          add.op.copyId!,
          collectionId: add.local.id,
        );
        h.collectionRemote.respond = (_) =>
            serverSnapshot(copies: ['copy-theirs'], keys: keys);

        await h.sender.deliver(add.id, add.op);

        expect((await h.entry(removal.id)).status, SyncStatus.completed);
        expect(h.collectionRemote.requests, ['POST']);
        expect(await h.copiesOf(), ['copy-theirs']);
        expect(h.collection.reconciledCopyId(add.op.copyId!), isNull);
      });
    }

    test('an add answered with several copies, none under its key, completes '
        'a queued removal of its local copy unsent', () async {
      // Another device had added the game already, with two copies: the
      // server made none for this add.
      final add = await h.queuedAdd();
      final removal = await h.queuedCopyRemoval(
        add.op.copyId!,
        collectionId: add.local.id,
      );
      h.collectionRemote.respond = (_) =>
          serverSnapshot(copies: ['copy-first', 'copy-second']);

      final delivery = await h.sender.deliver(add.id, add.op);

      expect(delivery, isA<SyncDelivered>());
      expect((await h.entry(removal.id)).status, SyncStatus.completed);
      expect(h.collectionRemote.requests, ['POST']);
      expect((await h.onlyEntry()).quantity, 2);
      expect(await h.copiesOf(), ['copy-first', 'copy-second']);
    });

    test('an add answered with no copy completes it unsent too', () async {
      final add = await h.queuedAdd();
      final removal = await h.queuedCopyRemoval(
        add.op.copyId!,
        collectionId: add.local.id,
      );
      h.collectionRemote.respond = (_) =>
          serverSnapshot(deletedAt: DateTime.utc(2026, 10, 3));

      final delivery = await h.sender.deliver(add.id, add.op);

      expect(delivery, isA<SyncDelivered>());
      expect((await h.entry(removal.id)).status, SyncStatus.completed);
    });

    for (final (what, sold, takenBack) in [
      ('removed', true, false),
      ('taken back', false, true),
    ]) {
      test('a copy under its key that is $what is no copy to remove', () async {
        final add = await h.queuedAdd();
        final removal = await h.queuedCopyRemoval(
          add.op.copyId!,
          collectionId: add.local.id,
        );
        final gone = DateTime.utc(2026, 10, 3);
        h.collectionRemote.respond = (_) => CollectionEntrySnapshot(
          entry: serverEntry(),
          copies: [
            CollectionCopy(
              id: 'copy-mine',
              removedAt: sold ? gone : null,
              retractedAt: takenBack ? gone : null,
              clientRequestId: add.op.copyId,
            ),
            const CollectionCopy(id: 'copy-theirs'),
          ],
        );

        await h.sender.deliver(add.id, add.op);

        expect((await h.entry(removal.id)).status, SyncStatus.completed);
        expect(h.collectionRemote.requests, ['POST']);
        expect(await h.copiesOf(), ['copy-theirs']);
        expect(h.collection.reconciledCopyId(add.op.copyId!), isNull);
      });
    }

    for (final restarted in [false, true]) {
      test('a removal of a game added again never takes a copy the entry was '
          'already shown to own'
          "${restarted ? ', after a restart' : ''}", () async {
        // A copy add was refused, and a rating went past it, so the entry
        // shows its first copy alone. Offline, the user removes that one, adds
        // the game again and removes the copy that came with it.
        await h.confirmedEntry();
        final stuck = await h.queuedCopyAdd();
        await h.queue.park(stuck.id, error: 'refused');
        final rating = await h.queuedRating(3);
        await h.sender.deliver(rating.id, rating.op);
        final removal = await h.queuedCopyRemoval('copy-first');
        final again = await h.queuedAdd();
        final removalAgain = await h.queuedCopyRemoval(again.op.copyId!);

        // Back online, the refused add is retried, and its copy is there to
        // see.
        expect(await h.queue.retry(stuck.id), isTrue);
        await h.sender.deliver(stuck.id, stuck.op);
        await h.sender.deliver(removal.id, removal.op);
        expect(await h.copiesOf(), ['copy-server']);
        if (restarted) await h.newSession();

        // The entry is owned, so the server makes no copy for the re-add, and
        // answers the one it owns.
        h.collectionRemote.respond = (_) =>
            h.collectionRemote.entries['gc-server']!;
        expect(
          await h.sender.deliver(again.id, again.op),
          isA<SyncDelivered>(),
        );

        expect((await h.entry(removalAgain.id)).status, SyncStatus.completed);
        expect(h.collectionRemote.owned('gc-server'), ['copy-server']);
        expect(await h.copiesOf(), ['copy-server']);
        expect(await h.queue.getOutstandingEntries(), isEmpty);
        expect(
          h.collectionRemote.requests,
          isNot(contains('DELETE gc-server/copies/copy-server')),
        );
      });
    }

    test('nor one a copy add made, though a removal of the whole game queued '
        'since hides it', () async {
      await h.confirmedEntry();
      final stuck = await h.queuedCopyAdd();
      await h.queue.park(stuck.id, error: 'refused');
      final rating = await h.queuedRating(3);
      await h.sender.deliver(rating.id, rating.op);
      final removal = await h.queuedCopyRemoval('copy-first');
      final again = await h.queuedAdd();
      await h.queuedCopyAdd();
      final removalAgain = await h.queuedCopyRemoval(again.op.copyId!);
      await h.collection.removeFromCollection('gc-server');
      expect(await h.queue.retry(stuck.id), isTrue);
      await h.sender.deliver(stuck.id, stuck.op);
      await h.sender.deliver(removal.id, removal.op);
      expect(h.collectionRemote.owned('gc-server'), ['copy-server']);
      expect(await h.copiesOf(), isEmpty);

      h.collectionRemote.respond = (_) =>
          h.collectionRemote.entries['gc-server']!;
      await h.sender.deliver(again.id, again.op);

      expect((await h.entry(removalAgain.id)).status, SyncStatus.completed);
    });

    test('every attempt of an add sends the same key', () async {
      final add = await h.queuedAdd();
      h.collectionRemote.respond = (_) => throw noAnswer;
      await h.sender.deliver(add.id, add.op);
      h.collectionRemote.respond = (_) => throw serverDown;
      await h.sender.deliverEntry(await h.entry(add.id));
      // Another session sends it, from what the queue holds.
      await h.newSession();
      h.collectionRemote.respond = (_) => serverSnapshot();
      await h.sender.deliverEntry(await h.entry(add.id));

      expect(
        [
          for (final write in h.collectionRemote.writes)
            write.fields['clientRequestId'],
        ],
        List.filled(3, add.op.copyId),
      );
    });

    group('an add whose answer was lost', () {
      test('sends the removal of its copy once a retry is answered', () async {
        final add = await h.queuedAdd();
        final removal = await h.queuedCopyRemoval(
          add.op.copyId!,
          collectionId: add.local.id,
        );
        h.collectionRemote.respond = (_) => throw noAnswer;
        await h.sender.deliver(add.id, add.op);

        // Landed the first time, and owned with a copy another device added
        // since.
        h.collectionRemote.respond = (_) => serverSnapshot(
          copies: ['copy-server', 'copy-theirs'],
          keys: {'copy-server': add.op.copyId},
        );
        final retried = await h.sender.deliverEntry(await h.entry(add.id));
        final removed = await h.sender.deliverEntry(await h.entry(removal.id));

        expect(retried, isA<SyncDelivered>());
        expect(removed, isA<SyncDelivered>());
        expect(
          h.collectionRemote.requests,
          contains('DELETE gc-server/copies/copy-server'),
        );
        expect(h.collectionRemote.owned('gc-server'), ['copy-theirs']);
        expect(await h.copiesOf(), ['copy-theirs']);
        expect(await h.queue.getOutstandingEntries(), isEmpty);
      });

      test('and answered with the entry removed since, settles, and leaves '
          'nothing behind', () async {
        final add = await h.queuedAdd();
        await h.queuedCopyRemoval(
          add.op.copyId!,
          collectionId: add.local.id,
        );
        h.collectionRemote.respond = (_) => throw noAnswer;
        await h.sender.deliver(add.id, add.op);

        h.collectionRemote.respond = (_) =>
            serverSnapshot(deletedAt: DateTime.utc(2026, 10, 3));
        final retried = await h.sender.deliverEntry(await h.entry(add.id));

        expect(retried, isA<SyncDelivered>());
        expect(await h.queue.getOutstandingEntries(), isEmpty);
        expect(await h.collection.getCollection(), isEmpty);
        expect(await h.collection.getLocalOnlyIds(), isEmpty);
        expect(await h.hydrateCanWriteFixtureGame(), isTrue);
        expect(h.collectionRemote.requests, ['POST', 'POST']);
      });

      test('with its copy still wanted, and answered with the entry removed '
          'since, settles, and leaves nothing behind either', () async {
        final add = await h.queuedAdd();
        h.collectionRemote.respond = (_) => throw noAnswer;
        await h.sender.deliver(add.id, add.op);

        h.collectionRemote.respond = (_) =>
            serverSnapshot(deletedAt: DateTime.utc(2026, 10, 3));
        final retried = await h.sender.deliverEntry(await h.entry(add.id));

        expect(retried, isA<SyncDelivered>());
        expect(await h.queue.getOutstandingEntries(), isEmpty);
        expect(await h.collection.getCollection(), isEmpty);
        expect(await h.collection.getLocalOnlyIds(), isEmpty);
        expect(await h.hydrateCanWriteFixtureGame(), isTrue);
      });

      test('a read in between leaves the entry to the retry: it is '
          'local-only', () async {
        final add = await h.queuedAdd();
        final landed = serverSnapshot(
          copies: ['copy-server'],
          keys: {'copy-server': add.op.copyId},
        );
        h.collectionRemote.respond = (_) => throw noAnswer;
        await h.sender.deliver(add.id, add.op);
        await h.collection.mergeFromServer([
          landed,
        ], removalsSince: await h.collection.removalMark());
        expect(await h.copiesOf(add.local.id), [add.op.copyId]);

        h.collectionRemote.respond = (_) => landed;
        await h.sender.deliverEntry(await h.entry(add.id));

        expect(await h.copiesOf(), ['copy-server']);
      });

      test('and so does one over an entry kept, removed, for it', () async {
        final again = await _keptForReAdd(h);
        h.collectionRemote.respond = (_) => throw noAnswer;
        await h.sender.deliver(again.id, again.op);
        final landed = serverSnapshot(
          copies: ['copy-again'],
          keys: {'copy-again': again.op.copyId},
        );
        await h.collection.mergeFromServer([
          landed,
        ], removalsSince: await h.collection.removalMark());
        expect(await h.copiesOf(), isEmpty, reason: 'the user removed it');

        h.collectionRemote.respond = (_) => landed;
        final retried = await h.sender.deliverEntry(await h.entry(again.id));

        expect(retried, isA<SyncDelivered>());
        final op =
            (await h.entry(again.removalId)).operation as RemoveCopyOperation;
        expect(op.copyId, 'copy-again');
      });

      test('and got it stuck, with a read that stored the copy since, sends '
          'the removal once it is retried', () async {
        final again = await _keptForReAdd(h);
        await h.queue.park(again.id, error: 'timeout');
        final landed = serverSnapshot(
          copies: ['copy-again'],
          keys: {'copy-again': again.op.copyId},
        );
        await h.collection.mergeFromServer([
          landed,
        ], removalsSince: await h.collection.removalMark());
        expect(await h.copiesOf(), ['copy-again']);

        expect(await h.queue.retry(again.id), isTrue);
        h.collectionRemote.respond = (_) => landed;
        final retried = await h.sender.deliverEntry(await h.entry(again.id));

        expect(retried, isA<SyncDelivered>());
        final removal = await h.entry(again.removalId);
        expect(removal.status, SyncStatus.pending);
        expect(
          (removal.operation as RemoveCopyOperation).copyId,
          'copy-again',
        );
        expect(await h.copiesOf(), isEmpty, reason: 'being removed again');
      });

      test("and got it stuck, with a read that stored another device's copy "
          'since, leaves that copy alone', () async {
        final again = await _keptForReAdd(h);
        await h.queue.park(again.id, error: 'timeout');
        final theirs = serverSnapshot(copies: ['copy-theirs']);
        await h.collection.mergeFromServer([
          theirs,
        ], removalsSince: await h.collection.removalMark());

        expect(await h.queue.retry(again.id), isTrue);
        h.collectionRemote.respond = (_) => theirs;
        final retried = await h.sender.deliverEntry(await h.entry(again.id));

        expect(retried, isA<SyncDelivered>());
        expect((await h.entry(again.removalId)).status, SyncStatus.completed);
        expect(await h.copiesOf(), ['copy-theirs']);
        expect(await h.queue.getOutstandingEntries(), isEmpty);
      });
    });

    test('a read that finds the entry owned while its add is out leaves it to '
        'the answer', () async {
      final again = await _keptForReAdd(h);
      h.collectionRemote.respond = (_) async {
        final landed = serverSnapshot(
          copies: ['copy-again'],
          keys: {'copy-again': again.op.copyId},
        );
        await h.collection.mergeFromServer([
          landed,
        ], removalsSince: await h.collection.removalMark());
        expect(await h.copiesOf(), isEmpty, reason: 'the user removed it');
        return landed;
      };

      expect(
        await h.sender.deliver(again.id, again.op),
        isA<SyncDelivered>(),
      );

      final op =
          (await h.entry(again.removalId)).operation as RemoveCopyOperation;
      expect(op.copyId, 'copy-again');
    });

    test('a late answer to an earlier op, stored while the add is out, leaves '
        "the add's own answer to name its copy", () async {
      await h.confirmedEntry();
      final edit = await h.queuedRating(4);
      await h.queue.park(edit.id, error: 'refused');
      final again = await _keptForReAdd(h, confirmed: true);
      final landed = serverSnapshot(
        copies: ['copy-again'],
        keys: {'copy-again': again.op.copyId},
        rating: 4,
      );
      h.collectionRemote.respond = (_) async {
        await h.collection.reconcileFromServer(
          landed,
          completedSyncQueueId: edit.id,
        );
        expect(await h.copiesOf(), ['copy-again']);
        return landed;
      };

      expect(
        await h.sender.deliver(again.id, again.op),
        isA<SyncDelivered>(),
      );

      final op =
          (await h.entry(again.removalId)).operation as RemoveCopyOperation;
      expect(op.copyId, 'copy-again');
    });

    test('a copy stored under the id its entry moved to while the add was '
        'out is not taken for the one it made', () async {
      // Purged with an edit still stuck on it, the game is added again under
      // an id of its own. Another device has added it too, and the edit is
      // retried while the add is out.
      await h.confirmedEntry();
      final edit = await h.queuedRating(4);
      await h.queue.park(edit.id, error: 'refused');
      final gone = await h.collection.removeFromCollection('gc-server');
      await h.collection.confirmRemoved(
        'gc-server',
        completedSyncQueueId: gone!.syncQueueId,
      );
      await h.cacheSummary();
      final add = await h.queuedAdd();
      expect(add.op.localId, isNot('gc-server'));
      final removal = await h.queuedCopyRemoval(
        add.op.copyId!,
        collectionId: add.local.id,
      );
      final theirs = serverSnapshot(copies: ['copy-theirs'], rating: 4);
      h.collectionRemote.respond = (write) async {
        if (write.method == 'POST') {
          expect(await h.queue.retry(edit.id), isTrue);
          expect(
            await h.sender.deliver(edit.id, edit.op),
            isA<SyncDelivered>(),
          );
          expect(await h.copiesOf(), ['copy-theirs']);
        }
        return theirs;
      };

      expect(await h.sender.deliver(add.id, add.op), isA<SyncDelivered>());

      expect(h.collectionRemote.requests, ['POST', 'PATCH gc-server']);
      expect((await h.entry(removal.id)).status, SyncStatus.completed);
      expect(await h.copiesOf(), ['copy-theirs']);
    });

    test('an add queued before copies sends no key, names none, and is '
        'reconciled without a move', () async {
      final add = await h.queuedAdd();
      await h.db.customStatement(
        r"UPDATE sync_queue SET payload = json_remove(payload, '$.copy_id')",
      );

      final delivery = await h.sender.deliver(add.id, add.op);

      expect(delivery, isA<SyncDelivered>());
      expect(
        h.collectionRemote.writes.single.fields['clientRequestId'],
        isNull,
      );
      expect(await h.copiesOf(), ['copy-first']);
      expect(h.collection.reconciledCopyId(add.op.copyId!), isNull);
    });

    test('an update names the fields it clears', () async {
      await h.confirmedEntry();
      await h.collection.updateCollectionEntry(
        id: 'gc-server',
        favorite: true,
        clear: const {ClearableEntryField.rating, ClearableEntryField.comment},
      );
      final update = await h.queue.getPendingEntries();

      await h.sender.deliverEntry(update.single);

      final fields = h.collectionRemote.writes.single.fields;
      expect(fields['favorite'], isTrue);
      expect(fields['clear'], ClearableEntryField.values.toSet());
    });

    test('an update queued with only copies is completed without a '
        'PATCH', () async {
      await h.confirmedEntry();
      // As an earlier version queued it. The quantity is not sent any more,
      // and an update that says nothing else would be an empty patch.
      final entry = await h.queue.enqueue(
        const UpdateCollectionOperation(collectionId: 'gc-server'),
      );
      await h.db.customStatement(
        r"UPDATE sync_queue SET payload = json_set(payload, '$.quantity', 4) "
        'WHERE id = ?',
        [entry.id],
      );
      h.collectionRemote.respondRead = (_) =>
          serverSnapshot(copies: ['copy-first', 'copy-second']);

      final delivery = await h.sender.deliverEntry(await h.entry(entry.id));

      expect(delivery, isA<SyncDelivered>());
      expect(h.collectionRemote.requests, ['GET gc-server']);
      expect((await h.entry(entry.id)).status, SyncStatus.completed);
      expect((await h.onlyEntry()).quantity, 2);
      expect((await h.onlyEntry()).isDirty, isFalse);
    });

    test('an update with nothing to send, for an entry the server does not '
        'have, settles: there is nothing of it to keep', () async {
      await h.confirmedEntry();
      final entry = await h.queue.enqueue(
        const UpdateCollectionOperation(collectionId: 'gc-server'),
      );
      h.collectionRemote.respondRead = (_) => throw entryGone;

      final delivery = await h.sender.deliver(entry.id, entry.operation);

      expect(delivery, isA<SyncDelivered>());
      expect((await h.entry(entry.id)).status, SyncStatus.completed);
      expect(await h.collection.getCollection(), isEmpty);
    });

    test('an update with nothing to send, whose read the server did not '
        'answer, is handed back', () async {
      await h.confirmedEntry();
      final entry = await h.queue.enqueue(
        const UpdateCollectionOperation(collectionId: 'gc-server'),
      );
      h.collectionRemote.respondRead = (_) => throw throttled;

      final delivery = await h.sender.deliver(entry.id, entry.operation);

      expect(delivery, failed(SyncFailure.unreachable));
      expect((await h.entry(entry.id)).status, SyncStatus.pending);
      expect((await h.entry(entry.id)).retryCount, 0);
    });

    test('a removal says why and when the copies left', () async {
      await h.confirmedEntry();
      await h.collection.removeFromCollection(
        'gc-server',
        reason: GameRemovalReason.sold,
        removedOn: kRemovedOn,
      );
      final removal = (await h.queue.getPendingEntries()).single;
      h.collectionRemote.respond = (_) =>
          serverSnapshot(deletedAt: DateTime.utc(2026, 10, 12));

      await h.sender.deliverEntry(removal);

      expect(h.collectionRemote.writes.single.fields, {
        'reason': GameRemovalReason.sold,
        'removedOn': kRemovedOn,
      });
    });
  });

  group('an entry removal the server refuses for its date (#1134)', () {
    GameCollectionRemotePermanentException refusal(CollectionErrorCode code) =>
        GameCollectionRemotePermanentException(
          'Collection removal returned 400',
          statusCode: 400,
          code: code,
        );

    List<Object?> sentDates() => [
      for (final write in h.collectionRemote.writes) write.fields['removedOn'],
    ];

    for (final code in [
      CollectionErrorCode.dateOrder,
      CollectionErrorCode.dateInFuture,
    ]) {
      test('${code.wire} is sent again with no date, when the user gave '
          'none', () async {
        // A copy added on another device since, dated after the day the
        // removal was queued, or a device clock a day fast.
        await h.confirmedEntry();
        final today = h.collection.today();
        final removal = await h.collection.removeFromCollection(
          'gc-server',
          reason: GameRemovalReason.sold,
        );
        h.collectionRemote.respond = (write) =>
            write.fields['removedOn'] == null
            ? serverSnapshot(deletedAt: DateTime.utc(2026, 10, 3))
            : throw refusal(code);

        final delivery = await h.sender.deliver(
          removal!.syncQueueId,
          removal.operation,
        );

        expect(delivery, isA<SyncDelivered>());
        expect(sentDates(), [today, null]);
        expect(
          h.collectionRemote.writes.last.fields['reason'],
          GameRemovalReason.sold,
        );
        expect(await h.hydrateCanWriteFixtureGame(), isTrue);
      });

      test('${code.wire} parks it, when the user gave the date', () async {
        await h.confirmedEntry();
        final removal = await h.collection.removeFromCollection(
          'gc-server',
          removedOn: kRemovedOn,
        );
        h.collectionRemote.respond = (_) => throw refusal(code);

        final delivery = await h.sender.deliver(
          removal!.syncQueueId,
          removal.operation,
        );

        expect(delivery, isA<SyncParked>());
        expect(sentDates(), [kRemovedOn]);
      });
    }

    test('any other refusal parks it, sent once', () async {
      await h.confirmedEntry();
      final removal = await h.collection.removeFromCollection('gc-server');
      h.collectionRemote.respond = (_) =>
          throw const GameCollectionRemotePermanentException(
            'Collection removal returned 400',
            statusCode: 400,
          );

      final delivery = await h.sender.deliver(
        removal!.syncQueueId,
        removal.operation,
      );

      expect(delivery, isA<SyncParked>());
      expect(sentDates(), hasLength(1));
    });

    test('a second request that fails is judged as the attempt', () async {
      await h.confirmedEntry();
      final removal = await h.collection.removeFromCollection('gc-server');
      h.collectionRemote.respond = (write) =>
          throw write.fields['removedOn'] == null
              ? noAnswer
              : refusal(CollectionErrorCode.dateOrder);

      final delivery = await h.sender.deliver(
        removal!.syncQueueId,
        removal.operation,
      );

      expect(delivery, failed(SyncFailure.unreachable));
      expect((await h.entry(removal.syncQueueId)).retryCount, 0);
    });

    test('a second request answered as already removed settles', () async {
      await h.confirmedEntry();
      final removal = await h.collection.removeFromCollection('gc-server');
      h.collectionRemote.respond = (write) =>
          throw write.fields['removedOn'] == null
              ? const GameCollectionAlreadyRemovedException(
                  'Collection removal returned 404',
                  statusCode: 404,
                )
              : refusal(CollectionErrorCode.dateOrder);

      final delivery = await h.sender.deliver(
        removal!.syncQueueId,
        removal.operation,
      );

      expect(delivery, isA<SyncDelivered>());
      expect(await h.hydrateCanWriteFixtureGame(), isTrue);
    });
  });

  group('a copy add (#1134)', () {
    test('is acknowledged with the entry re-read', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd(draft: copyDraft);
      h.collectionRemote.respondRead = (_) =>
          serverSnapshot(copies: ['copy-first', 'copy-server']);

      final delivery = await h.sender.deliver(add.id, add.op);

      expect(delivery, isA<SyncDelivered>());
      expect(h.collectionRemote.requests, [
        'POST gc-server/copies',
        'GET gc-server',
      ]);
      final write = h.collectionRemote.copyWrites.single;
      expect(write.clientRequestId, add.op.clientRequestId);
      expect(write.fields['draft'], copyDraft);
      expect((await h.entry(add.id)).status, SyncStatus.completed);
      final entry = await h.onlyEntry();
      expect(entry.quantity, 2);
      expect(entry.isDirty, isFalse);
      expect(await h.copiesOf(), ['copy-first', 'copy-server']);
      expect(h.collection.reconciledCopyId(add.op.copyId), 'copy-server');
    });

    for (final (what, failure, expected, retries) in [
      ('a server error', serverDown, SyncFailure.serverError, 1),
      ('no answer', noAnswer, SyncFailure.unreachable, 0),
      ('a 429', throttled, SyncFailure.unreachable, 0),
      ('a 401', signedOut, SyncFailure.sessionRejected, 0),
      ('an answer it could not read', unreadable, SyncFailure.localFault, 1),
    ]) {
      test('a re-read that fails with $what is retried under the same '
          'key', () async {
        await h.confirmedEntry();
        final add = await h.queuedCopyAdd();
        h.collectionRemote.respondRead = (_) => throw failure;

        final lost = await h.sender.deliverEntry(await h.entry(add.id));

        expect(lost, failed(expected));
        final after = await h.entry(add.id);
        expect(after.retryCount, retries, reason: 'one attempt, not two');
        expect(after.isExhausted, isFalse);
        expect((await h.onlyEntry()).quantity, 2);
        expect(await h.copiesOf(), ['copy-first', add.op.copyId]);

        // The server holds the copy the first request made, and answers it
        // again under its key.
        h.collectionRemote.respondRead = (_) =>
            serverSnapshot(copies: ['copy-first', 'copy-server']);
        final retried = await h.sender.deliverEntry(await h.entry(add.id));

        expect(retried, isA<SyncDelivered>());
        expect(
          h.collectionRemote.copyWrites.map((write) => write.clientRequestId),
          [add.op.clientRequestId, add.op.clientRequestId],
        );
        expect((await h.onlyEntry()).quantity, 2);
        expect(await h.copiesOf(), ['copy-first', 'copy-server']);
        expect((await h.entry(add.id)).status, SyncStatus.completed);
      });
    }

    test('a 429 hands the op back uncounted, and nothing is read', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd();
      h.collectionRemote.respondCopy = (_) => throw throttled;

      final delivery = await h.sender.deliver(add.id, add.op);

      expect(delivery, failed(SyncFailure.unreachable));
      final after = await h.entry(add.id);
      expect(after.status, SyncStatus.pending);
      expect(after.retryCount, 0);
      expect(h.collectionRemote.requests, ['POST gc-server/copies']);
    });

    test('a copy cap refusal parks the add', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd();
      h.collectionRemote.respondCopy = (_) =>
          throw const GameCollectionRemotePermanentException(
            'Copy add returned 409',
            statusCode: 409,
            code: CollectionErrorCode.copyLimitReached,
          );

      final delivery = await h.sender.deliver(add.id, add.op);

      expect(delivery, isA<SyncParked>());
      expect((await h.entry(add.id)).isExhausted, isTrue);
      expect(h.collectionRemote.requests, ['POST gc-server/copies']);
      expect(await h.copiesOf(), ['copy-first', add.op.copyId]);
    });

    test('an entry gone parks the add: the copy was never made', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd();
      h.collectionRemote.respondCopy = (_) => throw entryGone;

      final delivery = await h.sender.deliver(add.id, add.op);

      expect(delivery, isA<SyncParked>());
      expect((await h.entry(add.id)).isExhausted, isTrue);
      expect(h.collectionRemote.requests, ['POST gc-server/copies']);
      expect(
        await h.copiesOf(),
        ['copy-first', add.op.copyId],
        reason: 'kept, not rolled back',
      );
    });

    test('an entry gone by the re-read settles the add: the server made the '
        'copy, and the entry went after it', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd();
      h.collectionRemote.respondRead = (_) => throw entryGone;

      final delivery = await h.sender.deliver(add.id, add.op);

      expect(delivery, isA<SyncDelivered>());
      expect((await h.entry(add.id)).status, SyncStatus.completed);
      expect(await h.collection.getCollection(), isEmpty);
      expect(await h.hydrateCanWriteFixtureGame(), isTrue);
    });

    test('an entry gone by the re-read leaves a removal queued against the '
        "copy naming it by the server's id", () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd();
      final removal = await h.queuedCopyRemoval(add.op.copyId);
      h.collectionRemote.respondRead = (_) => throw entryGone;

      await h.sender.deliver(add.id, add.op);
      expect(h.collection.reconciledCopyId(add.op.copyId), 'copy-server');

      h.collectionRemote
        ..requests.clear()
        ..respondCopy = (_) => throw entryGone;
      final delivery = await h.sender.deliver(removal.id, removal.op);

      expect(delivery, isA<SyncDelivered>());
      expect(h.collectionRemote.requests, [
        'DELETE gc-server/copies/copy-server',
        'GET gc-server',
      ]);
      expect(await h.queue.getOutstandingEntries(), isEmpty);
    });

    test('an entry removed by the re-read is reconciled as removed', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd();
      h.collectionRemote.respondRead = (_) =>
          serverSnapshot(deletedAt: DateTime.utc(2026, 10, 3));

      final delivery = await h.sender.deliver(add.id, add.op);

      expect(delivery, isA<SyncDelivered>());
      expect((await h.entry(add.id)).status, SyncStatus.completed);
      expect(await h.hydrateCanWriteFixtureGame(), isTrue);
    });

    test('a replay answered with a copy no longer owned still moves a removal '
        'queued against it', () async {
      // The add landed and its answer was lost; the copy was then removed on
      // another device.
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd();
      final removal = await h.queuedCopyRemoval(add.op.copyId);
      h.collectionRemote
        ..respondCopy = ((_) => CollectionCopy(
          id: 'copy-server',
          removedAt: DateTime.utc(2026, 10, 3),
        ))
        ..respondRead = (_) => serverSnapshot();

      final delivery = await h.sender.deliver(add.id, add.op);

      expect(delivery, isA<SyncDelivered>());
      final moved = await h.entry(removal.id);
      expect(
        (moved.operation as RemoveCopyOperation).copyId,
        'copy-server',
        reason: 'never sent under an id the server does not know',
      );
      expect(await h.copiesOf(), ['copy-first']);
    });

    test('a copy whose answer could not be read is counted, never '
        'parked', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd();
      h.collectionRemote.respondCopy = (_) => throw unreadable;

      final delivery = await h.sender.deliver(add.id, add.op);

      expect(delivery, failed(SyncFailure.localFault));
      expect((await h.entry(add.id)).retryCount, 1);
      expect((await h.entry(add.id)).isExhausted, isFalse);
    });

    test('a copy the server says is gone parks the add, as any '
        'refusal does', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd();
      h.collectionRemote.respondCopy = (_) => throw copyGone;

      final delivery = await h.sender.deliver(add.id, add.op);

      expect(delivery, isA<SyncParked>());
      expect((await h.entry(add.id)).isExhausted, isTrue);
    });

    test('an acknowledgement that fails is counted, and the retry sends the '
        'same key', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd();
      h.collectionRemote.respondRead = (_) => CollectionEntrySnapshot(
        // Another user's entry, which the repository refuses to store.
        entry: serverEntry().copyWith(userId: 'user-other'),
        copies: const [],
      );

      final delivery = await h.sender.deliver(add.id, add.op);

      expect(delivery, failed(SyncFailure.localFault));
      expect((await h.entry(add.id)).retryCount, 1);

      h.collectionRemote.respondRead = (_) =>
          serverSnapshot(copies: ['copy-first', 'copy-server']);
      await h.sender.deliverEntry(await h.entry(add.id));

      expect(
        h.collectionRemote.copyWrites.map((w) => w.clientRequestId).toSet(),
        {add.op.clientRequestId},
      );
      expect((await h.entry(add.id)).status, SyncStatus.completed);
    });
  });

  group('a copy removal (#1134)', () {
    test('says when and why the copy left, and is acknowledged with the '
        'entry re-read', () async {
      await h.confirmedEntry(copies: ['copy-first', 'copy-second']);
      final removal = await h.queuedCopyRemoval(
        'copy-second',
        reason: GameRemovalReason.gifted,
      );

      final delivery = await h.sender.deliver(removal.id, removal.op);

      expect(delivery, isA<SyncDelivered>());
      expect(h.collectionRemote.requests, [
        'DELETE gc-server/copies/copy-second',
        'GET gc-server',
      ]);
      expect(h.collectionRemote.copyWrites.single.fields, {
        'removedOn': kRemovedOn,
        'reason': GameRemovalReason.gifted,
      });
      expect((await h.entry(removal.id)).status, SyncStatus.completed);
      final entry = await h.onlyEntry();
      expect(entry.quantity, 1);
      expect(entry.isDirty, isFalse);
      expect(await h.copiesOf(), ['copy-first']);
    });

    test('of the last copy purges the entry the server removed with '
        'it', () async {
      await h.confirmedEntry();
      final removal = await h.queuedCopyRemoval('copy-first');
      h.collectionRemote.respondRead = (_) =>
          serverSnapshot(deletedAt: DateTime.utc(2026, 10, 3));

      final delivery = await h.sender.deliver(removal.id, removal.op);

      expect(delivery, isA<SyncDelivered>());
      expect((await h.entry(removal.id)).status, SyncStatus.completed);
      expect(await h.hydrateCanWriteFixtureGame(), isTrue);
    });

    test('the server already made settles', () async {
      await h.confirmedEntry(copies: ['copy-first', 'copy-second']);
      final removal = await h.queuedCopyRemoval('copy-second');
      h.collectionRemote
        ..entries['gc-server'] = serverSnapshot()
        ..respondCopy = (_) => throw copyGone;

      final delivery = await h.sender.deliver(removal.id, removal.op);

      expect(delivery, isA<SyncDelivered>());
      expect(h.collectionRemote.requests, [
        'DELETE gc-server/copies/copy-second',
        'GET gc-server',
      ]);
      expect((await h.entry(removal.id)).status, SyncStatus.completed);
      expect((await h.onlyEntry()).isDirty, isFalse);
      expect(await h.copiesOf(), ['copy-first']);
    });

    for (final (what, refuse) in <(String, void Function(Harness h))>[
      (
        'the removal',
        (h) => h.collectionRemote
          ..respondCopy = ((_) => throw entryGone)
          ..entries.clear(),
      ),
      (
        'the re-read',
        (h) => h.collectionRemote.respondRead = (_) => throw entryGone,
      ),
    ]) {
      test('settles when $what answers that the entry is gone', () async {
        await h.confirmedEntry(copies: ['copy-first', 'copy-second']);
        final removal = await h.queuedCopyRemoval('copy-second');
        refuse(h);

        final delivery = await h.sender.deliver(removal.id, removal.op);

        expect(delivery, isA<SyncDelivered>());
        expect((await h.entry(removal.id)).status, SyncStatus.completed);
        expect(await h.collection.getCollection(), isEmpty);
        expect(await h.hydrateCanWriteFixtureGame(), isTrue);
      });
    }

    test('of an entry the user may read but not change is parked, and takes '
        'nothing', () async {
      await h.confirmedEntry(copies: ['copy-first', 'copy-second']);
      final removal = await h.queuedCopyRemoval('copy-second');
      h.collectionRemote.respondCopy = (_) => throw entryGone;

      final delivery = await h.sender.deliver(removal.id, removal.op);

      expect(delivery, isA<SyncParked>());
      expect(h.collectionRemote.requests, [
        'DELETE gc-server/copies/copy-second',
        'GET gc-server',
      ]);
      expect((await h.entry(removal.id)).isExhausted, isTrue);
      expect((await h.onlyEntry()).quantity, 1);
      expect(await h.copiesOf(), ['copy-first']);
    });

    test('answered that its entry is gone, of a copy the read shows gone, '
        'settles with the read', () async {
      await h.confirmedEntry(copies: ['copy-first', 'copy-second']);
      final removal = await h.queuedCopyRemoval('copy-second');
      h.collectionRemote
        ..entries['gc-server'] = serverSnapshot()
        ..respondCopy = (_) => throw entryGone;

      final delivery = await h.sender.deliver(removal.id, removal.op);

      expect(delivery, isA<SyncDelivered>());
      expect((await h.onlyEntry()).isDirty, isFalse);
      expect(await h.copiesOf(), ['copy-first']);
    });

    test('answered that its entry is gone, with a read that fails, is judged '
        'by the read', () async {
      await h.confirmedEntry(copies: ['copy-first', 'copy-second']);
      final removal = await h.queuedCopyRemoval('copy-second');
      h.collectionRemote
        ..respondCopy = ((_) => throw entryGone)
        ..respondRead = (_) => throw noAnswer;

      final delivery = await h.sender.deliver(removal.id, removal.op);

      expect(delivery, failed(SyncFailure.unreachable));
      expect((await h.entry(removal.id)).retryCount, 0);
      expect(await h.copiesOf(), ['copy-first']);
    });

    test('for an entry with no row here any more settles', () async {
      // Discarding an entry's add deletes its row, and leaves a removal of
      // another of its copies queued with nothing to remove.
      final entry = await h.queue.enqueue(
        RemoveCopyOperation(
          collectionId: 'gc-local',
          copyId: 'copy-local',
          removedOn: kRemovedOn,
        ),
      );
      h.collectionRemote.respondCopy = (_) => throw entryGone;

      final delivery = await h.sender.deliver(entry.id, entry.operation);

      expect(delivery, isA<SyncDelivered>());
      expect((await h.entry(entry.id)).status, SyncStatus.completed);
    });

    test('a 429 hands the op back uncounted', () async {
      await h.confirmedEntry(copies: ['copy-first', 'copy-second']);
      final removal = await h.queuedCopyRemoval('copy-second');
      h.collectionRemote.respondCopy = (_) => throw throttled;

      final delivery = await h.sender.deliver(removal.id, removal.op);

      expect(delivery, failed(SyncFailure.unreachable));
      final after = await h.entry(removal.id);
      expect(after.status, SyncStatus.pending);
      expect(after.retryCount, 0);
    });

    test('a re-read that fails is retried, and the copy already removed '
        'settles it', () async {
      await h.confirmedEntry(copies: ['copy-first', 'copy-second']);
      final removal = await h.queuedCopyRemoval('copy-second');
      h.collectionRemote.respondRead = (_) => throw serverDown;

      final lost = await h.sender.deliver(removal.id, removal.op);

      expect(lost, failed(SyncFailure.serverError));
      expect((await h.entry(removal.id)).retryCount, 1);

      h.collectionRemote
        ..respondCopy = ((_) => throw copyGone)
        ..respondRead = (_) => serverSnapshot();
      final retried = await h.sender.deliverEntry(await h.entry(removal.id));

      expect(retried, isA<SyncDelivered>());
      expect(await h.copiesOf(), ['copy-first']);
    });

    test('a date the server refuses parks it', () async {
      await h.confirmedEntry(copies: ['copy-first', 'copy-second']);
      final removal = await h.queuedCopyRemoval('copy-second');
      h.collectionRemote.respondCopy = (_) =>
          throw const GameCollectionRemotePermanentException(
            'Copy removal returned 400',
            statusCode: 400,
            code: CollectionErrorCode.dateOrder,
          );

      final delivery = await h.sender.deliver(removal.id, removal.op);

      expect(delivery, isA<SyncParked>());
      expect((await h.entry(removal.id)).isExhausted, isTrue);
      expect(h.collectionRemote.requests, hasLength(1));
    });

    group('of a date the user left at today', () {
      GameCollectionRemotePermanentException refusal(
        CollectionErrorCode code,
      ) => GameCollectionRemotePermanentException(
        'Copy removal returned 400',
        statusCode: 400,
        code: code,
      );

      List<Object?> sentDates() => [
        for (final write in h.collectionRemote.copyWrites)
          write.fields['removedOn'],
      ];

      /// The removal of `copy-second`, dated by nobody.
      Future<({RemoveCopyOperation op, String id})> queuedUndated() async {
        await h.confirmedEntry(copies: ['copy-first', 'copy-second']);
        final queued = await h.collection.removeCopy(
          collectionId: 'gc-server',
          copyId: 'copy-second',
          reason: GameRemovalReason.sold,
        );
        return (
          op: queued!.operation as RemoveCopyOperation,
          id: queued.syncQueueId,
        );
      }

      for (final code in [
        CollectionErrorCode.dateOrder,
        CollectionErrorCode.dateInFuture,
      ]) {
        test('${code.wire} is sent again with no date', () async {
          // A device clock a day fast: the server's today is still the day
          // before.
          final removal = await queuedUndated();
          final today = h.collection.today();
          expect(removal.op.removedOn, today);
          expect(removal.op.removedOnAssumed, isTrue);
          h.collectionRemote.respondCopy = (write) =>
              write.fields['removedOn'] == null
              ? CollectionCopy(
                  id: write.copyId!,
                  removedAt: DateTime.utc(2026, 10, 3),
                )
              : throw refusal(code);

          final delivery = await h.sender.deliver(removal.id, removal.op);

          expect(delivery, isA<SyncDelivered>());
          expect(sentDates(), [today, null]);
          expect(
            h.collectionRemote.copyWrites.last.fields['reason'],
            GameRemovalReason.sold,
          );
          expect((await h.entry(removal.id)).status, SyncStatus.completed);
        });
      }

      test('any other refusal parks it, sent once', () async {
        final removal = await queuedUndated();
        h.collectionRemote.respondCopy = (_) =>
            throw const GameCollectionRemotePermanentException(
              'Copy removal returned 400',
              statusCode: 400,
            );

        final delivery = await h.sender.deliver(removal.id, removal.op);

        expect(delivery, isA<SyncParked>());
        expect(sentDates(), hasLength(1));
      });

      test('a second request answered as already removed settles', () async {
        final removal = await queuedUndated();
        h.collectionRemote
          ..entries['gc-server'] = serverSnapshot()
          ..respondCopy = (write) => throw write.fields['removedOn'] == null
              ? copyGone
              : refusal(CollectionErrorCode.dateInFuture);

        final delivery = await h.sender.deliver(removal.id, removal.op);

        expect(delivery, isA<SyncDelivered>());
        expect(sentDates(), hasLength(2));
      });
    });
  });

  group('a copy op is held back (#1134)', () {
    Future<void> expectHeld(String id, SyncOperation op) async {
      final sent = h.collectionRemote.requests.length;

      expect(await h.sender.deliver(id, op), isA<SyncNotClaimed>());

      expect(h.collectionRemote.requests, hasLength(sent));
      expect((await h.entry(id)).status, SyncStatus.pending);
      expect((await h.entry(id)).retryCount, 0);
    }

    test('a copy add, behind the entry add of a local-only entry, a stuck one '
        'included', () async {
      final add = await h.queuedAdd(quantity: 2);
      final copyAdd = add.copyAdds.single;
      await expectHeld(copyAdd.syncQueueId, copyAdd.operation);

      await h.queue.park(add.id, error: 'refused');

      await expectHeld(copyAdd.syncQueueId, copyAdd.operation);
    });

    test('a copy removal, behind the stuck entry add that makes its '
        'copy', () async {
      final add = await h.queuedAdd(quantity: 2);
      await h.queue.park(add.id, error: 'refused');
      await h.queue.discard(add.copyAdds.single.syncQueueId);
      final removal = await h.queuedCopyRemoval(
        add.op.copyId!,
        collectionId: add.local.id,
      );

      await expectHeld(removal.id, removal.op);
    });

    test('a removal waits behind a stuck add of its copy', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd();
      final removal = await h.queuedCopyRemoval(add.op.copyId);
      await expectHeld(removal.id, removal.op);

      await h.queue.park(add.id, error: 'refused');

      await expectHeld(removal.id, removal.op);
    });

    test("other copies' ops go on past it", () async {
      await h.confirmedEntry(copies: ['copy-first', 'copy-second']);
      final stuck = await h.queuedCopyAdd();
      await h.queue.park(stuck.id, error: 'refused');
      await h.queuedCopyRemoval(stuck.op.copyId);
      final removal = await h.queuedCopyRemoval('copy-second');
      final added = await h.queuedCopyAdd();

      expect(
        await h.sender.deliver(removal.id, removal.op),
        isA<SyncDelivered>(),
      );
      expect(await h.sender.deliver(added.id, added.op), isA<SyncDelivered>());
      expect(h.collectionRemote.copyWrites.map((w) => (w.method, w.copyId)), [
        ('DELETE', 'copy-second'),
        ('POST', null),
      ]);
    });

    test('but not the game added again', () async {
      await h.confirmedEntry();
      final stuck = await h.queuedCopyAdd();
      await h.queue.park(stuck.id, error: 'timeout');
      await h.queuedCopyRemoval(stuck.op.copyId);
      final removal = await h.queuedCopyRemoval('copy-first');
      final again = await h.queuedAdd();
      await h.sender.deliver(removal.id, removal.op);

      await expectHeld(again.id, again.op);
    });

    test('nothing goes on past a removal behind the stuck entry add that '
        'makes its copy', () async {
      final add = await h.queuedAdd();
      await h.queue.park(add.id, error: 'refused');
      await h.queuedCopyRemoval(add.op.copyId!, collectionId: add.local.id);
      // The removal took the entry's only copy, so the game can be added
      // again. Sent first, its copy would be the one the server answers the
      // stuck add with, and the removal would take it.
      final again = await h.queuedAdd();

      await expectHeld(again.id, again.op);
    });

    test('a copy add of a local-only entry no entry add is queued for is '
        'sent', () async {
      await h.confirmedEntry();
      final rating = await h.queuedRating(4);
      final add = await h.queuedCopyAdd();
      // Removed on another device. The queued copy add acquires the entry
      // again, so it is kept, local-only.
      h.collectionRemote.respond = (_) =>
          serverSnapshot(deletedAt: DateTime.utc(2026, 10, 3));
      await h.sender.deliver(rating.id, rating.op);
      expect(await h.collection.getLocalOnlyIds(), {'gc-server'});

      final delivery = await h.sender.deliver(add.id, add.op);

      expect(delivery, isA<SyncDelivered>());
      expect(h.collectionRemote.requests, [
        'PATCH gc-server',
        'POST gc-server/copies',
        'GET gc-server',
      ]);
    });

    test('a removal is judged as the queue holds it now, not as its caller '
        'does', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd();
      final removal = await h.queuedCopyRemoval(add.op.copyId);
      await h.sender.deliver(add.id, add.op);
      h.collectionRemote.requests.clear();

      // Its caller still holds the op as it was queued, with the local id.
      final delivery = await h.sender.deliver(removal.id, removal.op);

      expect(delivery, isA<SyncDelivered>());
      expect(
        h.collectionRemote.requests.first,
        'DELETE gc-server/copies/copy-server',
      );
    });

    test("a removal read before its copy's add was acknowledged is never "
        'sent as it was read', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd();
      final removal = await h.queuedCopyRemoval(add.op.copyId);
      final read = await h.entry(removal.id);
      await h.sender.deliver(add.id, add.op);
      h.collectionRemote.requests.clear();

      expect(await h.sender.deliverEntry(read), isA<SyncNotClaimed>());
      expect(h.collectionRemote.requests, isEmpty);
    });
  });

  group('what the owner keeps private (#1134) is never logged', () {
    late _RecordingLogger logger;

    setUp(() {
      logger = _RecordingLogger();
      h.sender = h.openSender(logger: logger);
    });

    void expectNothingPrivate(Iterable<Object?> texts) {
      final log = [...logger.lines, for (final text in texts) '$text'].join(
        '\n',
      );
      for (final secret in [
        'From grandma',
        'Swapped at the fair',
        '4999',
        '2500',
        '1987',
        '2026-10-11',
        'gifted',
        'Gifted',
      ]) {
        expect(log, isNot(contains(secret)));
      }
    }

    test('whatever becomes of a copy add', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd(draft: copyDraft);
      for (final failure in [throttled, serverDown, unreadable, entryGone]) {
        h.collectionRemote.respondCopy = (_) => throw failure;
        await h.sender.deliverEntry(await h.entry(add.id));
      }
      expect(logger.warnings, isPositive);

      expectNothingPrivate([(await h.entry(add.id)).lastError]);
    });

    test('whatever becomes of a copy removal', () async {
      await h.confirmedEntry(copies: ['copy-first', 'copy-second']);
      final removal = await h.queuedCopyRemoval(
        'copy-second',
        reason: GameRemovalReason.gifted,
      );
      for (final failure in [throttled, serverDown, unreadable]) {
        h.collectionRemote.respondCopy = (_) => throw failure;
        await h.sender.deliverEntry(await h.entry(removal.id));
      }
      expect(logger.warnings, isPositive);
      final lastError = (await h.entry(removal.id)).lastError;
      h.collectionRemote.respondCopy = (_) => throw copyGone;
      await h.sender.deliverEntry(await h.entry(removal.id));
      expect((await h.entry(removal.id)).status, SyncStatus.completed);

      expectNothingPrivate([lastError]);
    });

    test('a payload that will not decode', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd(draft: copyDraft);
      // Cut short, so the decoder stops inside the note.
      await h.db.customStatement(
        'UPDATE sync_queue SET payload = substr(payload, 1, '
        "instr(payload, 'grandma') + 6) WHERE id = ?",
        [add.id],
      );

      final delivery = await h.sender.deliverEntry(await h.entry(add.id));

      expect(delivery, failed(SyncFailure.invalidOp));
      expect(logger.warnings, isPositive);
      expectNothingPrivate([
        (delivery as SyncFailed).error,
        (await h.entry(add.id)).lastError,
      ]);
    });

    test('a database failure, whose text names the values it was bound '
        'to', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd(draft: copyDraft);
      h.collectionRemote.respondRead = (_) => serverSnapshot().copyWith(
        copies: [
          const CollectionCopy(id: 'copy-first'),
          CollectionCopy(
            id: 'copy-server',
            acquiredOn: copyDraft.acquiredOn,
            acquiredFrom: copyDraft.acquiredFrom,
            pricePaid: copyDraft.pricePaid,
            currentValue: copyDraft.currentValue,
            note: copyDraft.note,
          ),
        ],
      );
      await h.db.customStatement(
        'CREATE TRIGGER refuse_copies BEFORE INSERT ON collection_copies '
        "WHEN NEW.note IS NOT NULL BEGIN SELECT RAISE(ABORT, 'refused'); END",
      );

      final delivery = await h.sender.deliverEntry(await h.entry(add.id));

      expect(delivery, failed(SyncFailure.localFault));
      expect(
        '${(delivery as SyncFailed).error}',
        contains('From grandma'),
        reason: 'the failure does name what it was bound to',
      );
      // The logger under test records what it is given. The sinks strip the
      // same values from a logged error.
      logger.lines.clear();
      final lastError = (await h.entry(add.id)).lastError;
      expect(lastError, contains('INSERT INTO "collection_copies"'));
      expectNothingPrivate([lastError]);
    });

    test('a refusal that names the values of a failed statement', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd(draft: copyDraft);
      h.collectionRemote.respondCopy = (_) =>
          throw const GameCollectionRemotePermanentException(
            'Causing statement: INSERT INTO copies (note) VALUES (?), '
            'parameters: From grandma',
            statusCode: 400,
          );

      expect(
        await h.sender.deliverEntry(await h.entry(add.id)),
        isA<SyncParked>(),
      );

      logger.lines.clear();
      final lastError = (await h.entry(add.id)).lastError;
      expect(lastError, contains('Causing statement'));
      expectNothingPrivate([lastError]);
    });
  });

  group('an inline send and a retried op for one entry', () {
    late SyncQueueDrain drain;

    // A drain over the same queue, sender and collection, as a session
    // holds one beside the inline sends.
    setUp(() {
      drain = SyncQueueDrain(
        queue: h.queue,
        sender: h.sender,
        collection: h.collection,
        now: h.deviceNow,
      );
    });

    // Before the database closes under it.
    tearDown(() => drain.close());

    /// A parked update to a confirmed entry: the stuck op #677 starts from.
    Future<SyncQueueEntry> parkedUpdate() async {
      await h.confirmedEntry();
      final update = await h.queuedRating(2);
      await h.queue.park(update.id, error: 'refused');
      return h.entry(update.id);
    }

    // A copy added after it is one a user can make while the update is stuck,
    // and it goes out as two requests, the copy and the entry's re-read, under
    // the one claim (#1134).
    test('#677: a retried earlier op and an inline later add end with the '
        'row matching the server', () async {
      final update = await parkedUpdate();
      final gate = Completer<CollectionEntrySnapshot>();
      final both = ['copy-first', 'copy-server'];
      h.collectionRemote
        ..respondRead = ((_) => gate.future)
        ..respond = ((_) => serverSnapshot(copies: both, rating: 2));
      final add = await h.queuedCopyAdd();
      final inline = h.sender.sendNow(
        add.id,
        add.op,
        onClaimFailed: (_, _) => fail('the claim did not fail'),
      );
      await pumpEventQueue();
      const added = ['POST gc-server/copies', 'GET gc-server'];
      expect(h.collectionRemote.requests, added);

      expect(await h.queue.retry(update.id), isTrue);
      await drain.drain();
      expect(
        h.collectionRemote.requests,
        added,
        reason: "the update waits for the add's answer",
      );

      gate.complete(serverSnapshot(copies: both));
      expect(await inline, isA<SyncDelivered>());
      await drain.drain();

      expect(h.collectionRemote.requests, [...added, 'PATCH gc-server']);
      expect(await h.onlyEntry(), serverEntry(quantity: 2, rating: 2));
      expect(await h.copiesOf(), both);
    });

    test('#677: an inline later add behind a retried earlier op in flight '
        'is left for the drain, and the row ends matching the '
        'server', () async {
      final update = await parkedUpdate();
      expect(await h.queue.retry(update.id), isTrue);
      final gate = Completer<CollectionEntrySnapshot>();
      final both = ['copy-first', 'copy-server'];
      h.collectionRemote
        ..respond = ((_) => gate.future)
        ..respondRead = ((_) => serverSnapshot(copies: both, rating: 2));
      final pass = drain.drain();
      await pumpEventQueue();
      expect(h.collectionRemote.requests, ['PATCH gc-server']);

      final add = await h.queuedCopyAdd();
      final inline = await h.sender.sendNow(
        add.id,
        add.op,
        onClaimFailed: (_, _) => fail('the claim did not fail'),
      );
      expect(inline, isA<SyncNotClaimed>());
      final held = await h.entry(add.id);
      expect(held.status, SyncStatus.pending);
      expect(held.retryCount, 0);

      gate.complete(serverSnapshot(rating: 2));
      await pass;
      await drain.drain();

      expect(h.collectionRemote.requests, [
        'PATCH gc-server',
        'POST gc-server/copies',
        'GET gc-server',
      ]);
      expect(await h.onlyEntry(), serverEntry(quantity: 2, rating: 2));
      expect(await h.copiesOf(), both);
    });
  });

  group('an event create', () {
    test('is sent keyed by its localId, reconciled, and completed', () async {
      final created = await h.events.create(eventDraft());
      final localId = created.operation.localId;

      final delivery = await h.sender.deliver(
        created.syncQueueId,
        created.operation,
      );

      expect(
        delivery,
        isA<SyncDelivered>()
            .having((d) => d.eventId, 'eventId', 'ev-server')
            .having((d) => d.householdId, 'householdId', isNull),
      );
      final sent = h.eventRemote.creates.single;
      expect(sent.clientRequestId, localId);
      expect(sent.draft, created.operation.draft);
      expect((await h.entry(created.syncQueueId)).status, SyncStatus.completed);
      final events = await h.events.watchAttendingEvents().first;
      expect(events.single.id, 'ev-server');
      expect(events.single.isLocalOnly, isFalse);
      expect(await h.events.getEvent(localId), isNull);
      expect(h.events.reconciledEventId(localId), 'ev-server');
    });

    test('a retry after a lost response sends the same key and caches one '
        'event', () async {
      final created = await h.events.create(eventDraft());
      // The server made the event, and its answer never arrived.
      var calls = 0;
      h.eventRemote.respond = (_) => calls++ == 0
          ? throw const EventRemoteTransientException('lost')
          : (snapshot: serverEvent(), deletedAt: null);

      final lost = await h.sender.deliverEntry(
        await h.entry(created.syncQueueId),
      );
      expect(lost, isA<SyncFailed>());
      final retried = await h.sender.deliverEntry(
        await h.entry(created.syncQueueId),
      );

      expect(retried, isA<SyncDelivered>());
      expect(h.eventRemote.creates, hasLength(2));
      expect(h.eventRemote.creates.map((c) => c.clientRequestId).toSet(), {
        created.operation.localId,
      });
      final events = await h.events.watchAttendingEvents().first;
      expect(events.map((e) => e.id), ['ev-server']);
    });

    test('a refused invitee parks it, and the event stays', () async {
      final created = await h.events.create(eventDraft());
      h.eventRemote.respond = (_) => throw const EventCreateRefusedException(
        'Event create returned 403',
        statusCode: 403,
      );

      final delivery = await h.sender.deliver(
        created.syncQueueId,
        created.operation,
      );

      expect(delivery, isA<SyncParked>());
      final entry = await h.entry(created.syncQueueId);
      expect(entry.status, SyncStatus.failed);
      expect(entry.isExhausted, isTrue);
      final kept = await h.events.getEvent(created.event.id);
      expect(kept?.event.isLocalOnly, isTrue, reason: 'kept, not rolled back');
    });

    test('an unknown invitee parks it', () async {
      final created = await h.events.create(eventDraft());
      h.eventRemote.respond = (_) => throw const EventCreateRefusedException(
        'Event create returned 404',
        statusCode: 404,
      );

      final delivery = await h.sender.deliver(
        created.syncQueueId,
        created.operation,
      );

      expect(delivery, isA<SyncParked>());
      expect((await h.entry(created.syncQueueId)).isExhausted, isTrue);
      expect(await h.events.getEvent(created.event.id), isNotNull);
    });

    test('a request the server rejects parks it', () async {
      final created = await h.events.create(eventDraft());
      h.eventRemote.respond = (_) => throw const EventRemotePermanentException(
        'Event create returned 400',
        statusCode: 400,
      );

      final delivery = await h.sender.deliver(
        created.syncQueueId,
        created.operation,
      );

      expect(delivery, isA<SyncParked>());
      expect((await h.entry(created.syncQueueId)).isExhausted, isTrue);
      expect(await h.events.getEvent(created.event.id), isNotNull);
    });

    test('a 2xx whose body would not parse is counted, never parked', () async {
      final created = await h.events.create(eventDraft());
      h.eventRemote.respond = (_) => throw const EventRemotePermanentException(
        'Event create response has no roster',
        statusCode: 201,
      );

      final delivery = await h.sender.deliver(
        created.syncQueueId,
        created.operation,
      );

      expect(
        delivery,
        isA<SyncFailed>().having(
          (d) => d.failure,
          'failure',
          SyncFailure.localFault,
        ),
      );
      final entry = await h.entry(created.syncQueueId);
      expect(entry.retryCount, 1);
      expect(entry.isExhausted, isFalse);
    });

    test('an answer from no server is handed back', () async {
      final created = await h.events.create(eventDraft());
      h.eventRemote.respond = (_) =>
          throw const EventRemoteTransientException('connection refused');

      final delivery = await h.sender.deliver(
        created.syncQueueId,
        created.operation,
      );

      expect(
        delivery,
        isA<SyncFailed>().having(
          (d) => d.failure,
          'failure',
          SyncFailure.unreachable,
        ),
      );
      final entry = await h.entry(created.syncQueueId);
      expect(entry.status, SyncStatus.pending);
      expect(entry.retryCount, 0);
    });

    test('a deleted replay completes the op and leaves no event', () async {
      final created = await h.events.create(eventDraft());
      final localId = created.operation.localId;
      // A repeat of a create whose event was deleted since: the server
      // answers with that event and when it was deleted.
      h.eventRemote.respond = (_) =>
          (snapshot: serverEvent(), deletedAt: DateTime.utc(2026, 10, 3));

      final delivery = await h.sender.deliver(
        created.syncQueueId,
        created.operation,
      );

      expect(
        delivery,
        isA<SyncDelivered>().having((d) => d.eventId, 'eventId', isNull),
      );
      expect((await h.entry(created.syncQueueId)).status, SyncStatus.completed);
      expect(await h.events.watchAttendingEvents().first, isEmpty);
      expect(await h.events.getEvent(localId), isNull);
      expect(await h.events.getEvent('ev-server'), isNull);
      expect(h.events.reconciledEventId(localId), isNull);
    });
  });

  group('collection sharing and excluded games (#493)', () {
    setUp(() => h.joined());

    Future<HouseholdMember> me() async =>
        (await h.households.getCurrentUserMember(kHouseholdId))!;

    /// The viewer's excluded game rows, by entry: their state and reason.
    Future<Map<String, (ExcludedGameState, String?)>> excluded() async => {
      for (final row
          in await h.db.select(h.db.householdExcludedGamesTable).get())
        row.collectionEntryId: (
          ExcludedGameState.values.byName(row.state),
          row.reason,
        ),
    };

    /// Everything a sharing op can leave here: the viewer's collection
    /// sharing at rest and whether it waits, and their excluded games.
    Future<List<Object>> local() async {
      final member = await me();
      return [
        member.collectionSharing,
        member.collectionSharingWaiting,
        await excluded(),
      ];
    }

    Future<SyncDelivery> send(String id) async =>
        h.sender.deliverEntry(await h.entry(id));

    /// The fixture entry, confirmed, and its exclusion sent: the server
    /// holds it excluded.
    Future<void> excludedOnServer() async {
      await h.confirmedEntry();
      final exclusion = await h.queuedExclusion();
      expect(await send(exclusion.id), isA<SyncDelivered>());
    }

    const exclusionPath = '$kHouseholdId/excluded-games/gc-server';

    group('each op is sent, settled and completed', () {
      test('a sharing change', () async {
        final off = await h.sharing.setCollectionSharing(
          kHouseholdId,
          on: false,
        );

        expect(await send(off.syncQueueId), isA<SyncDelivered>());

        expect(
          h.sharingRemote.requests.map(
            (r) => (r.method, r.path, r.collectionSharing),
          ),
          [('PATCH', kHouseholdId, false)],
        );
        expect((await h.entry(off.syncQueueId)).status, SyncStatus.completed);
        expect(await local(), [false, false, isEmpty]);
      });

      test('an exclusion, then a reason for it', () async {
        await h.confirmedEntry();
        final exclusion = await h.queuedExclusion();

        expect(await send(exclusion.id), isA<SyncDelivered>());
        expect(await excluded(), {
          'gc-server': (ExcludedGameState.excluded, null),
        });

        final reason = await h.sharing.setExclusionReason(
          kHouseholdId,
          'gc-server',
          '  $_privateReason ',
        );
        expect(await send(reason.syncQueueId), isA<SyncDelivered>());

        expect(
          h.sharingRemote.requests.map(
            (r) => (r.method, r.path, r.sendsReason, r.reason),
          ),
          [
            ('POST', exclusionPath, false, null),
            ('POST', exclusionPath, true, _privateReason),
          ],
        );
        expect(await excluded(), {
          'gc-server': (ExcludedGameState.excluded, _privateReason),
        });
        expect(await h.queue.getOutstandingEntries(), isEmpty);
      });

      test('a restore', () async {
        await excludedOnServer();
        final restore = await h.sharing.restoreExcludedGame(
          kHouseholdId,
          'gc-server',
        );

        expect(await send(restore.syncQueueId), isA<SyncDelivered>());

        expect(h.sharingRemote.requests.map((r) => (r.method, r.path)).last, (
          'DELETE',
          exclusionPath,
        ));
        expect(await excluded(), isEmpty);
        expect(
          (await h.entry(restore.syncQueueId)).status,
          SyncStatus.completed,
        );
      });
    });

    group('a refusal', () {
      // Each op kind, queued and ready to send.
      final kinds = <(String, Future<String> Function())>[
        (
          'a sharing change',
          () async => (await h.sharing.setCollectionSharing(
            kHouseholdId,
            on: false,
          )).syncQueueId,
        ),
        (
          'an exclusion',
          () async {
            await h.confirmedEntry();
            return (await h.queuedExclusion()).id;
          },
        ),
        (
          'a restore',
          () async {
            await excludedOnServer();
            return (await h.sharing.restoreExcludedGame(
              kHouseholdId,
              'gc-server',
            )).syncQueueId;
          },
        ),
      ];

      // The server can no longer apply the op: each settles as done, and
      // what it did here is dropped.
      for (final (refusal, error) in <(String, Object)>[
        (
          'not a member',
          const CollectionSharingNotMemberException(
            'Request returned 404',
            statusCode: 404,
          ),
        ),
        (
          'the entry gone',
          const CollectionSharingEntryNotFoundException(
            'Request returned 404',
            statusCode: 404,
          ),
        ),
        (
          'the game not excluded',
          const CollectionSharingNotExcludedException(
            'Request returned 404',
            statusCode: 404,
          ),
        ),
      ]) {
        for (final (kind, queue) in kinds) {
          test('$refusal settles $kind, and drops what it did', () async {
            final id = await queue();
            // The game pool asked about the setup's own changes.
            await pumpEventQueue();
            final askedBefore = h.gamePool.asked.length;
            h.sharingRemote.refuse = (_) => _raise(error);

            expect(await send(id), isA<SyncDelivered>());

            expect((await h.entry(id)).status, SyncStatus.completed);
            expect(await local(), [true, false, isEmpty]);
            await pumpEventQueue();
            expect(h.gamePool.asked.skip(askedBefore), [kHouseholdId]);
          });
        }
      }

      for (final (refusal, error, outcome, status)
          in <
            (
              String,
              Object,
              Matcher,
              SyncStatus,
            )
          >[
            (
              'a 400',
              const CollectionSharingPermanentException(
                'Request returned 400',
                statusCode: 400,
              ),
              isA<SyncParked>(),
              SyncStatus.failed,
            ),
            (
              'a 403',
              const CollectionSharingPermanentException(
                'Request returned 403',
                statusCode: 403,
              ),
              isA<SyncParked>(),
              SyncStatus.failed,
            ),
            (
              'a 409',
              const CollectionSharingPermanentException(
                'Request returned 409',
                statusCode: 409,
              ),
              isA<SyncParked>(),
              SyncStatus.failed,
            ),
            (
              'a reason too long to send',
              ArgumentError(
                'is longer than 1000 characters (the server refuses it with a '
                    '400)',
                'reason',
              ),
              isA<SyncParked>(),
              SyncStatus.failed,
            ),
            (
              'a 503',
              const CollectionSharingTransientException(
                'Request returned 503',
                statusCode: 503,
              ),
              failed(SyncFailure.serverError),
              SyncStatus.failed,
            ),
            (
              'a 401',
              const CollectionSharingTransientException(
                'Request returned 401',
                statusCode: 401,
              ),
              failed(SyncFailure.sessionRejected),
              SyncStatus.pending,
            ),
            (
              'no answer',
              const CollectionSharingTransientException('connection refused'),
              failed(SyncFailure.unreachable),
              SyncStatus.pending,
            ),
            (
              'a success that could not be read',
              const CollectionSharingPermanentException(
                'The answer could not be read',
                statusCode: 200,
              ),
              failed(SyncFailure.localFault),
              SyncStatus.failed,
            ),
          ]) {
        for (final (kind, queue) in kinds) {
          final counted = status == SyncStatus.pending
              ? 'uncounted'
              : 'recorded';
          test('$refusal leaves $kind as it was, $counted', () async {
            final id = await queue();
            // The game pool asked about the setup's own changes.
            await pumpEventQueue();
            final before = await local();
            final askedBefore = h.gamePool.asked.length;
            h.sharingRemote.refuse = (_) => _raise(error);

            expect(await send(id), outcome);

            final entry = await h.entry(id);
            expect(entry.status, status);
            if (outcome is TypeMatcher<SyncParked>) {
              expect(entry.isStuck, isTrue);
            }
            expect(await local(), before);
            await pumpEventQueue();
            expect(h.gamePool.asked.length, askedBefore);
          });
        }
      }
    });

    test("an exclusion waits behind its entry's local add, then goes out "
        'under the server id', () async {
      final add = await h.queuedAdd();
      final exclusion = await h.queuedExclusion();
      expect(exclusion.op.collectionEntryId, add.op.localId);
      final asQueued = await h.entry(exclusion.id);

      expect(
        await h.sender.deliver(exclusion.id, exclusion.op),
        isA<SyncNotClaimed>(),
      );
      expect(h.sharingRemote.requests, isEmpty);

      expect(await h.sender.deliver(add.id, add.op), isA<SyncDelivered>());
      final moved = await h.entry(exclusion.id);
      expect(
        (moved.operation as ExcludeGameOperation).collectionEntryId,
        'gc-server',
      );
      // The payload read before the add landed is never sent.
      expect(await h.sender.deliverEntry(asQueued), isA<SyncNotClaimed>());
      expect(h.sharingRemote.requests, isEmpty);

      expect(
        await h.sender.deliver(exclusion.id, exclusion.op),
        isA<SyncDelivered>(),
      );
      expect(h.sharingRemote.requests.map((r) => r.path), [exclusionPath]);
      expect(await excluded(), {
        'gc-server': (ExcludedGameState.excluded, null),
      });
    });

    group('two sharing changes', () {
      test('go out in order', () async {
        final off = await h.sharing.setCollectionSharing(
          kHouseholdId,
          on: false,
        );
        final on = await h.sharing.setCollectionSharing(kHouseholdId, on: true);

        expect(
          await h.sender.deliver(on.syncQueueId, on.operation),
          isA<SyncNotClaimed>(),
        );
        expect(h.sharingRemote.requests, isEmpty);

        expect(
          await h.sender.deliver(off.syncQueueId, off.operation),
          isA<SyncDelivered>(),
        );
        expect(await local(), [true, true, isEmpty]);
        expect(
          await h.sender.deliver(on.syncQueueId, on.operation),
          isA<SyncDelivered>(),
        );

        expect(h.sharingRemote.requests.map((r) => r.collectionSharing), [
          false,
          true,
        ]);
        expect(await local(), [true, false, isEmpty]);
      });

      test('a parked earlier change holds the later one no longer', () async {
        final off = await h.sharing.setCollectionSharing(
          kHouseholdId,
          on: false,
        );
        final on = await h.sharing.setCollectionSharing(kHouseholdId, on: true);
        await h.queue.park(off.syncQueueId, error: 'refused');

        expect(
          await h.sender.deliver(on.syncQueueId, on.operation),
          isA<SyncDelivered>(),
        );
        expect(h.sharingRemote.requests.map((r) => r.collectionSharing), [
          true,
        ]);
      });

      test('a held change asks for a drain pass once a delivery ends, '
          'once', () async {
        var asked = 0;
        h.sender = h.openSender(onHeldOpMayGo: () => asked++);
        final off = await h.sharing.setCollectionSharing(
          kHouseholdId,
          on: false,
        );
        final on = await h.sharing.setCollectionSharing(kHouseholdId, on: true);

        expect(
          await h.sender.deliver(on.syncQueueId, on.operation),
          isA<SyncNotClaimed>(),
        );
        expect(asked, 0, reason: 'nothing has been delivered');

        expect(await send(off.syncQueueId), isA<SyncDelivered>());
        expect(asked, 1);

        expect(await send(on.syncQueueId), isA<SyncDelivered>());
        expect(asked, 1, reason: 'nothing was held since');
      });

      test('a change held while the one it waits on ends asks for a drain '
          'pass at once', () async {
        var asked = 0;
        final queue = h.openHoldingQueue();
        h.sender = h.openSender(
          onHeldOpMayGo: () => asked++,
          queueOverride: queue,
        );
        final off = await h.sharing.setCollectionSharing(
          kHouseholdId,
          on: false,
        );
        final on = await h.sharing.setCollectionSharing(kHouseholdId, on: true);
        final answer = Completer<void>();
        h.sharingRemote.until = answer.future;
        final sending = send(off.syncQueueId);
        await pumpEventQueue();

        // The later change reads the earlier one as still to go, and the
        // earlier one's delivery ends before the later is held.
        final hold = Completer<void>();
        queue.holdNextOutstandingRead = hold;
        final holding = h.sender.deliver(on.syncQueueId, on.operation);
        await queue.heldRead.future;
        answer.complete();
        expect(await sending, isA<SyncDelivered>());
        expect(asked, 0, reason: 'nothing was held yet');
        hold.complete();

        expect(await holding, isA<SyncNotClaimed>());
        expect(asked, 1);

        // The delivery that ended may not have been the one it waits on, so
        // the next one to end asks again.
        expect(await send(on.syncQueueId), isA<SyncDelivered>());
        expect(asked, 2);
      });

      test('a change whose claim is refused asks for a drain pass once a '
          'delivery ends', () async {
        var asked = 0;
        h.sender = h.openSender(onHeldOpMayGo: () => asked++);
        await h.joined(householdId: 'hh-2');
        final off = await h.sharing.setCollectionSharing(
          kHouseholdId,
          on: false,
        );
        final other = await h.sharing.setCollectionSharing('hh-2', on: false);
        // Another sender holds it.
        expect(await h.queue.claim(off.syncQueueId), isTrue);

        expect(
          await h.sender.deliver(off.syncQueueId, off.operation),
          isA<SyncNotClaimed>(),
        );
        expect(await send(other.syncQueueId), isA<SyncDelivered>());
        expect(asked, 1);
      });

      test('a delivery with nothing held asks for no drain pass', () async {
        var asked = 0;
        h.sender = h.openSender(onHeldOpMayGo: () => asked++);
        final off = await h.sharing.setCollectionSharing(
          kHouseholdId,
          on: false,
        );

        expect(
          await h.sender.deliver(off.syncQueueId, off.operation),
          isA<SyncDelivered>(),
        );
        expect(asked, 0);
      });

      test(
        'a drain pass that throws to be asked for fails no delivery',
        () async {
          h.sender = h.openSender(
            onHeldOpMayGo: () => throw StateError('the session has ended'),
          );
          final off = await h.sharing.setCollectionSharing(
            kHouseholdId,
            on: false,
          );
          final on = await h.sharing.setCollectionSharing(
            kHouseholdId,
            on: true,
          );
          await h.sender.deliver(on.syncQueueId, on.operation);

          expect(await send(off.syncQueueId), isA<SyncDelivered>());
        },
      );

      test("another household's change holds nothing", () async {
        await h.joined(householdId: 'hh-2');
        await h.sharing.setCollectionSharing('hh-2', on: false);
        final off = await h.sharing.setCollectionSharing(
          kHouseholdId,
          on: false,
        );

        expect(
          await h.sender.deliver(off.syncQueueId, off.operation),
          isA<SyncDelivered>(),
        );
      });
    });

    group('the game pool', () {
      test('is asked to refresh once, when the last change still to go '
          'lands', () async {
        final off = await h.sharing.setCollectionSharing(
          kHouseholdId,
          on: false,
        );
        await h.confirmedEntry();
        final exclusion = await h.queuedExclusion();

        expect(await send(off.syncQueueId), isA<SyncDelivered>());
        await pumpEventQueue();
        expect(h.gamePool.asked, isEmpty, reason: 'the exclusion is to go');

        expect(await send(exclusion.id), isA<SyncDelivered>());
        await pumpEventQueue();
        expect(h.gamePool.asked, [kHouseholdId]);
      });

      test('is asked once when two changes in flight land together', () async {
        // Of two lanes, so both can be in flight at once.
        final off = await h.sharing.setCollectionSharing(
          kHouseholdId,
          on: false,
        );
        await h.confirmedEntry();
        final exclusion = await h.queuedExclusion();
        final answer = Completer<void>();
        h.sharingRemote.until = answer.future;

        final sends = [send(off.syncQueueId), send(exclusion.id)];
        await pumpEventQueue();
        expect(h.sharingRemote.requests, hasLength(2));
        answer.complete();
        expect(await Future.wait(sends), everyElement(isA<SyncDelivered>()));
        await pumpEventQueue();

        expect(h.gamePool.asked, [kHouseholdId]);
      });

      test('is not put off for a stuck change', () async {
        final off = await h.sharing.setCollectionSharing(
          kHouseholdId,
          on: false,
        );
        final on = await h.sharing.setCollectionSharing(kHouseholdId, on: true);
        await h.queue.park(on.syncQueueId, error: 'refused');

        expect(await send(off.syncQueueId), isA<SyncDelivered>());
        await pumpEventQueue();
        expect(h.gamePool.asked, [kHouseholdId]);
      });

      test('put off, is read once the last change fails, and not while '
          'another is still to go', () async {
        final changes = [
          for (final on in [false, true, false])
            await h.sharing.setCollectionSharing(kHouseholdId, on: on),
        ];
        final [first, second, third] = [
          for (final change in changes) change.syncQueueId,
        ];

        expect(await send(first), isA<SyncDelivered>());
        h.sharingRemote.refuse = (_) => _raise(
          const CollectionSharingTransientException(
            'Request returned 503',
            statusCode: 503,
          ),
        );
        expect(await send(second), isA<SyncFailed>());
        await pumpEventQueue();
        expect(h.gamePool.asked, isEmpty, reason: 'the third is to go');

        h.sharingRemote.refuse = null;
        expect(await send(second), isA<SyncDelivered>());
        h.sharingRemote.refuse = (_) => _raise(
          const CollectionSharingTransientException(
            'Request returned 503',
            statusCode: 503,
          ),
        );
        expect(await send(third), isA<SyncFailed>());
        await pumpEventQueue();
        expect(h.gamePool.asked, [kHouseholdId]);
      });

      test('is not read for a change that fails with none owed', () async {
        final off = await h.sharing.setCollectionSharing(
          kHouseholdId,
          on: false,
        );
        h.sharingRemote.refuse = (_) => _raise(
          const CollectionSharingTransientException(
            'Request returned 503',
            statusCode: 503,
          ),
        );

        expect(await send(off.syncQueueId), isA<SyncFailed>());
        await pumpEventQueue();
        expect(h.gamePool.asked, isEmpty);
      });

      test('is not waited for, and its failure fails nothing', () async {
        final read = Completer<void>();
        h.gamePool
          ..until = read.future
          ..failure = StateError('the game pool could not be read');
        final off = await h.sharing.setCollectionSharing(
          kHouseholdId,
          on: false,
        );

        expect(await send(off.syncQueueId), isA<SyncDelivered>());
        expect(h.gamePool.asked, [kHouseholdId]);
        expect((await h.entry(off.syncQueueId)).status, SyncStatus.completed);

        // An escaped error would fail this test.
        read.complete();
        await pumpEventQueue();
      });

      test('a change lands without one', () async {
        h.sender = h.openSender(withGamePool: false);
        final off = await h.sharing.setCollectionSharing(
          kHouseholdId,
          on: false,
        );

        expect(await send(off.syncQueueId), isA<SyncDelivered>());
        expect(h.gamePool.asked, isEmpty);
      });
    });

    group('a reason is never logged', () {
      late _RecordingLogger logger;

      setUp(() async {
        logger = _RecordingLogger();
        h.sender = h.openSender(logger: logger);
        await excludedOnServer();
      });

      void expectNoReason(Iterable<Object?> texts) {
        final log = [
          ...logger.lines,
          for (final text in texts) '$text',
        ].join('\n');
        expect(log, isNot(contains('Lent to my sister')));
      }

      test('whatever becomes of a reason change', () async {
        final kept = <Object?>[];
        for (final failure in <Object>[
          const CollectionSharingTransientException(
            'Request returned 503',
            statusCode: 503,
            cause: _Leaky(_privateReason),
          ),
          const CollectionSharingTransientException(
            'connection refused',
            cause: _Leaky(_privateReason),
          ),
          const CollectionSharingPermanentException(
            'Request returned 400',
            statusCode: 400,
            cause: _Leaky(_privateReason),
          ),
          ArgumentError(
            'is longer than 1000 characters (the server refuses it with a '
                '400)',
            'reason',
          ),
          const CollectionSharingNotExcludedException(
            'Request returned 404',
            statusCode: 404,
            cause: _Leaky(_privateReason),
          ),
        ]) {
          final change = await h.sharing.setExclusionReason(
            kHouseholdId,
            'gc-server',
            _privateReason,
          );
          h.sharingRemote.refuse = (_) => _raise(failure);
          final delivery = await send(change.syncQueueId);
          kept
            ..add((await h.entry(change.syncQueueId)).lastError)
            ..add(delivery);
        }
        expect(logger.warnings, isPositive);

        expectNoReason(kept);
      });

      test('a payload that will not decode', () async {
        final change = await h.sharing.setExclusionReason(
          kHouseholdId,
          'gc-server',
          _privateReason,
        );
        // Cut short, so the decoder stops inside the reason.
        await h.db.customStatement(
          'UPDATE sync_queue SET payload = substr(payload, 1, '
          "instr(payload, 'sister') + 5) WHERE id = ?",
          [change.syncQueueId],
        );

        final delivery = await send(change.syncQueueId);

        expect(delivery, failed(SyncFailure.invalidOp));
        expectNoReason([
          (delivery as SyncFailed).error,
          (await h.entry(change.syncQueueId)).lastError,
        ]);
      });
    });
  });
}
