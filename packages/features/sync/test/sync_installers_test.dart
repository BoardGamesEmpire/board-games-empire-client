import 'dart:async';

import 'package:di/di.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/services.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:sync_queue/sync_queue.dart';

import 'support/harness.dart';

class _MockAuthRepository extends Mock implements AuthRepository {}

/// Answers [confirm] with [answer], recording whom it was asked about
/// (#432).
class _FakeIdentityGuard implements SessionIdentityGuard {
  _FakeIdentityGuard({required this.answer});

  SessionConfirmation answer;
  final askedFor = <String>[];

  @override
  Future<SessionConfirmation> confirm(String userId) async {
    askedFor.add(userId);
    return answer;
  }
}

/// Counts the rejected sessions reported to it (#484).
class _FakeSessionRejectionSignal implements SessionRejectionSignal {
  int reports = 0;

  @override
  Future<void> report() async {
    reports += 1;
  }
}

/// Records the names it is asked to run under, and runs each body at once.
class _FakeLock implements CrossTabLock {
  final names = <String>[];

  @override
  Future<bool> run(
    String name,
    Future<void> Function() body, {
    Future<void>? abandon,
  }) async {
    names.add(name);
    await body();
    return true;
  }
}

const _server = ScopedServer(serverId: 'server-1', displayName: 'My Server');

/// What the two installers wire into a user session (#121): the sender, and
/// the drain that runs it, on every platform.
void main() {
  late Harness h;
  late DependencyContainerImpl container;

  setUp(() async {
    h = await Harness.open();
    container = DependencyContainerImpl();
  });

  tearDown(() async {
    await container.dispose();
    await h.close();
  });

  /// The harness owns its repositories and ends them itself, as a scope pop
  /// would ([Harness.newSession]). Registered without a callback, they would
  /// be closed by the container as `Disposable` (#254); this one leaves them
  /// open, so a teardown test sees only what the installers' own teardown
  /// stops.
  void harnessOwned(Object _) {}

  /// Registers what the session tier holds, less whatever a test leaves out.
  void register({
    bool queue = true,
    bool households = true,
    bool householdRemote = true,
    bool collection = true,
    bool collectionRemote = true,
    bool events = true,
    bool eventRemote = true,
    bool sharing = true,
    bool sharingRemote = true,
    bool gamePool = false,
  }) {
    if (queue) {
      container.registerSingleton<SyncQueueRepository>(
        h.queue,
        dispose: harnessOwned,
      );
    }
    if (households) {
      container.registerSingleton<HouseholdRepository>(
        h.households,
        dispose: harnessOwned,
      );
    }
    if (householdRemote) {
      container.registerSingleton<HouseholdRemoteDataSource>(h.householdRemote);
    }
    if (collection) {
      container.registerSingleton<GameCollectionRepository>(
        h.collection,
        dispose: harnessOwned,
      );
    }
    if (collectionRemote) {
      container.registerSingleton<GameCollectionRemoteDataSource>(
        h.collectionRemote,
      );
    }
    if (events) {
      container.registerSingleton<EventRepository>(
        h.events,
        dispose: harnessOwned,
      );
    }
    if (eventRemote) {
      container.registerSingleton<EventRemoteDataSource>(h.eventRemote);
    }
    if (sharing) {
      container.registerSingleton<CollectionSharingRepository>(
        h.sharing,
        dispose: harnessOwned,
      );
    }
    if (sharingRemote) {
      container.registerSingleton<CollectionSharingRemoteDataSource>(
        h.sharingRemote,
      );
    }
    if (gamePool) {
      container.registerSingleton<GamePoolRefresher>(h.gamePool);
    }
  }

  Future<void> installSender() =>
      const SyncSenderInstaller().install(container, _server, kUserId);

  Future<void> installDrain() =>
      SyncQueueDrainInstaller(now: h.deviceNow)
          .install(container, _server, kUserId);

  group('SyncSenderInstaller', () {
    test('registers a sender over the session tier', () async {
      register();
      final queued = await h.queuedCreate();

      await installSender();

      final sender = container.get<SyncOperationSender>();
      expect(await sender.deliver(queued.id, queued.op), isA<SyncDelivered>());
    });

    group('a collection sharing change (#493)', () {
      Future<SyncDelivery> sendSharingChange() async {
        await h.joined();
        final off = await h.sharing.setCollectionSharing(
          kHouseholdId,
          on: false,
        );
        await installSender();
        return container.get<SyncOperationSender>().deliverEntry(
          await h.entry(off.syncQueueId),
        );
      }

      test('is sent, and asks the game pool registered to refresh', () async {
        register(gamePool: true);

        expect(await sendSharingChange(), isA<SyncDelivered>());
        await pumpEventQueue();

        expect(h.sharingRemote.requests, hasLength(1));
        expect(h.gamePool.asked, [kHouseholdId]);
      });

      test('is sent with no game pool registered', () async {
        register();

        expect(await sendSharingChange(), isA<SyncDelivered>());
        expect(h.gamePool.asked, isEmpty);
      });
    });

    test('a change held behind an earlier one is sent by a drain pass once '
        'that one lands', () async {
      register();
      await h.joined();
      await installSender();
      await installDrain();
      await pumpEventQueue();
      final off = await h.sharing.setCollectionSharing(
        kHouseholdId,
        on: false,
      );
      final on = await h.sharing.setCollectionSharing(kHouseholdId, on: true);
      final sender = container.get<SyncOperationSender>();

      expect(
        await sender.deliver(on.syncQueueId, on.operation),
        isA<SyncNotClaimed>(),
      );
      expect(
        await sender.deliver(off.syncQueueId, off.operation),
        isA<SyncDelivered>(),
      );
      await pumpEventQueue();

      expect((await h.entry(on.syncQueueId)).status, SyncStatus.completed);
      expect(h.sharingRemote.requests.map((r) => r.collectionSharing), [
        false,
        true,
      ]);
    });

    // #432: on web another tab can move the shared session cookie to another
    // user while this session still belongs to the first. A create sent then
    // is owned by one user on the server and another here.
    group('with a session identity guard', () {
      test('asks about the session user, and sends what it confirms', () async {
        register();
        final guard = _FakeIdentityGuard(answer: SessionConfirmation.confirmed);
        container.registerSingleton<SessionIdentityGuard>(guard);
        final queued = await h.queuedCreate();

        await installSender();
        final delivery = await container.get<SyncOperationSender>().deliver(
          queued.id,
          queued.op,
        );

        expect(guard.askedFor, [kUserId]);
        expect(delivery, isA<SyncDelivered>());
      });

      test('sends nothing as another user, and hands it back as a refused '
          'session for a later attempt to claim', () async {
        register();
        final guard = _FakeIdentityGuard(
          answer: SessionConfirmation.notThisUser,
        );
        container.registerSingleton<SessionIdentityGuard>(guard);
        final queued = await h.queuedCreate();
        await installSender();
        final sender = container.get<SyncOperationSender>();

        final refused = await sender.deliver(queued.id, queued.op);

        expect(
          refused,
          isA<SyncFailed>().having(
            (f) => f.failure,
            'failure',
            SyncFailure.sessionRejected,
          ),
        );
        expect(h.householdRemote.creates, isEmpty);

        guard.answer = SessionConfirmation.confirmed;
        expect(
          await sender.deliver(queued.id, queued.op),
          isA<SyncDelivered>(),
        );
      });

      // Not a 401: a drain reads that as worth asking the auth layer about,
      // and offline there is nothing to ask.
      test('sends nothing it could not confirm, and hands it back as '
          'unreachable', () async {
        register();
        container.registerSingleton<SessionIdentityGuard>(
          _FakeIdentityGuard(answer: SessionConfirmation.unanswered),
        );
        final queued = await h.queuedCreate();
        await installSender();

        final refused = await container.get<SyncOperationSender>().deliver(
          queued.id,
          queued.op,
        );

        expect(
          refused,
          isA<SyncFailed>().having(
            (f) => f.failure,
            'failure',
            SyncFailure.unreachable,
          ),
        );
        expect(h.householdRemote.creates, isEmpty);
      });

      test('refuses an entry read from the queue the same way', () async {
        register();
        container.registerSingleton<SessionIdentityGuard>(
          _FakeIdentityGuard(answer: SessionConfirmation.notThisUser),
        );
        final queued = await h.queuedCreate();
        await installSender();

        final refused = await container.get<SyncOperationSender>().deliverEntry(
          await h.entry(queued.id),
        );

        expect(refused, isA<SyncFailed>());
        expect(h.householdRemote.creates, isEmpty);
      });
    });

    for (final (label, registerAllBut) in <(String, void Function())>[
      ('the queue', () => register(queue: false)),
      ('the household repository', () => register(households: false)),
      ('the household client', () => register(householdRemote: false)),
      ('the collection repository', () => register(collection: false)),
      ('the collection client', () => register(collectionRemote: false)),
      ('the event repository', () => register(events: false)),
      ('the event client', () => register(eventRemote: false)),
      ('the collection sharing repository', () => register(sharing: false)),
      ('the collection sharing client', () => register(sharingRemote: false)),
    ]) {
      test('registers nothing without $label, and does not throw', () async {
        registerAllBut();

        await installSender();

        expect(container.isRegistered<SyncOperationSender>(), isFalse);
      });
    }
  });

  group('SyncQueueDrainInstaller', () {
    test('install starts a pass: work left queued is sent', () async {
      register();
      final queued = await h.queuedCreate();
      await installSender();

      await installDrain();
      await pumpEventQueue();

      expect((await h.entry(queued.id)).status, SyncStatus.completed);
    });

    test('install does not wait for the pass', () async {
      // Activation is the bootstrap gate: awaiting the network here would
      // put it on the sign-in path.
      register();
      await h.queuedCreate();
      final blocked = Completer<Household>();
      h.householdRemote.respond = (_) => blocked.future;
      await installSender();

      await installDrain().timeout(const Duration(seconds: 1));

      expect(blocked.isCompleted, isFalse);
      blocked.complete(serverHousehold());
    });

    test('registers with the session rehydrator, which runs it only when '
        'there is something to send', () async {
      await const SessionRehydratorInstaller().install(
        container,
        _server,
        kUserId,
      );
      register();
      await installSender();
      await installDrain();
      await pumpEventQueue();
      final rehydrator = container.get<SessionRehydrator>();

      await rehydrator.rehydrateStale();
      expect(h.householdRemote.creates, isEmpty);

      await h.queuedCreate();
      await pumpEventQueue();
      await rehydrator.rehydrateStale();
      expect(h.householdRemote.creates, hasLength(1));
    });

    test('the drain revalidates through the SessionRejectionSignal when one '
        'is registered', () async {
      // Through the signal, the drain's re-read joins one already running
      // for another 401 on the same session (#484).
      final auth = _MockAuthRepository();
      when(auth.getSession).thenAnswer((_) async => null);
      container.registerSingleton<AuthRepository>(auth);
      final signal = _FakeSessionRejectionSignal();
      container.registerSingleton<SessionRejectionSignal>(signal);
      register();
      await h.queuedCreate();
      h.householdRemote.respond = (_) =>
          throw const HouseholdRemoteTransientException(
            'Household create failed',
            statusCode: 401,
          );
      await installSender();

      await installDrain();
      await pumpEventQueue();

      expect(signal.reports, 1);
      verifyNever(auth.getSession);
    });

    test('falls back to AuthRepository.getSession without a signal', () async {
      final auth = _MockAuthRepository();
      when(auth.getSession).thenAnswer((_) async => null);
      container.registerSingleton<AuthRepository>(auth);
      register();
      await h.queuedCreate();
      h.householdRemote.respond = (_) =>
          throw const HouseholdRemoteTransientException(
            'Household create failed',
            statusCode: 401,
          );
      await installSender();

      await installDrain();
      await pumpEventQueue();

      verify(auth.getSession).called(1);
    });

    test('uses the registered cross-tab lock, named for the server and the '
        'user', () async {
      final lock = _FakeLock();
      container.registerSingleton<CrossTabLock>(lock);
      register();
      final queued = await h.queuedCreate();
      await installSender();

      await installDrain();
      await pumpEventQueue();

      expect(lock.names, ['bge.sync_drain.server-1.$kUserId']);
      expect((await h.entry(queued.id)).status, SyncStatus.completed);
    });

    test('the scope teardown stops the drain', () async {
      register();
      await installSender();
      await installDrain();
      final drain = container.get<SyncQueueDrain>();
      await pumpEventQueue();

      await container.dispose();
      await h.queuedCreate();

      expect(drain.isStale, isFalse);
      await drain.drain();
      expect(h.householdRemote.creates, isEmpty);
    });

    test('without a sender it starts nothing, and does not throw', () async {
      register();
      await h.queuedCreate();

      await installDrain();
      await pumpEventQueue();

      expect(container.isRegistered<SyncQueueDrain>(), isFalse);
      expect(h.householdRemote.creates, isEmpty);
    });

    test('without the collection repository it starts nothing, and does not '
        'throw', () async {
      register(collection: false);
      container.registerSingleton<SyncOperationSender>(h.sender);
      await h.queuedCreate();

      await installDrain();
      await pumpEventQueue();

      expect(container.isRegistered<SyncQueueDrain>(), isFalse);
      expect(h.householdRemote.creates, isEmpty);
    });
  });
}
