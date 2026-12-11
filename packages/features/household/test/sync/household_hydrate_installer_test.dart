import 'dart:async';

import 'package:bge_test_support/domain.dart';
import 'package:bge_test_support/session.dart';
import 'package:di/di.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

class _MockHouseholdRepository extends Mock implements HouseholdRepository {}

class _MockHouseholdRemoteDataSource extends Mock
    implements HouseholdRemoteDataSource {}

class _MockHouseholdGamePoolRepository extends Mock
    implements HouseholdGamePoolRepository {}

class _MockCollectionSharingRepository extends Mock
    implements CollectionSharingRepository {}

class _MockCollectionSharingRemoteDataSource extends Mock
    implements CollectionSharingRemoteDataSource {}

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

ServerConfig _config() => ServerConfig(
  id: 'local-1',
  displayName: 'My Server',
  serverUrl: testServerUrl,
  connectionState: ConnectionState.active,
  bgeServerId: 'server-1',
  cachedIdentity: testServerIdentity().copyWith(serverId: 'server-1'),
  lastIdentityFetchedAt: DateTime.utc(2024),
);

/// The narrowed user-scope seam value (#137), derived from the same
/// fixture the config came from.
ScopedServer _server() => ScopedServer.fromConfig(_config());

PaginatedResult<HouseholdWithMembers> _emptyPage() => const PaginatedResult(
  items: [],
  meta: PaginationMeta(
    page: 1,
    limit: 100,
    total: 0,
    totalPages: 0,
    hasMore: false,
  ),
);

void main() {
  late DependencyContainerImpl container;
  late _MockHouseholdRepository repo;
  late _MockHouseholdRemoteDataSource remote;

  setUpAll(() {
    registerFallbackValue(<String>{});
    registerFallbackValue(<String, String>{});
  });

  setUp(() {
    container = DependencyContainerImpl();
    repo = _MockHouseholdRepository();
    remote = _MockHouseholdRemoteDataSource();
    container
      ..registerSingleton<HouseholdRepository>(repo)
      ..registerSingleton<HouseholdRemoteDataSource>(remote);
    // Every single-page pass purges against what it read (#268), empty
    // pages included.
    when(() => repo.purgeableMemberships())
        .thenAnswer((_) async => <String, String>{});
    when(
      () => repo.purgeHouseholdsAbsentFrom(
        any(),
        purgeable: any(named: 'purgeable'),
      ),
    ).thenAnswer((_) async => <String>{});
  });

  tearDown(() async => container.dispose());

  test('install starts the drain', () async {
    when(
      () => remote.fetchHouseholds(
        page: any(named: 'page'),
        limit: any(named: 'limit'),
      ),
    ).thenAnswer((_) async => _emptyPage());

    await const HouseholdHydrateInstaller().install(
      container,
      _server(),
      'user-1',
    );
    // The drain is unawaited, so let its first turn run.
    await Future<void>.delayed(Duration.zero);

    verify(() => remote.fetchHouseholds()).called(1);
  });

  test('install does not wait for the drain to finish', () async {
    // THE decision that matters (#267). Scope activation is the bootstrap gate:
    // awaiting a slow or hanging fetch here would stall sign-in behind the
    // network.
    final blocked = Completer<PaginatedResult<HouseholdWithMembers>>();
    when(
      () => remote.fetchHouseholds(
        page: any(named: 'page'),
        limit: any(named: 'limit'),
      ),
    ).thenAnswer((_) => blocked.future);

    await const HouseholdHydrateInstaller()
        .install(container, _server(), 'user-1')
        .timeout(const Duration(seconds: 1));

    expect(blocked.isCompleted, isFalse);
    blocked.complete(_emptyPage());
  });

  test('install completes when the drain fails', () async {
    // A throw out of install() aborts scope activation, and the shell
    // responds by ending the session. An unreachable server must not do
    // that.
    when(
      () => remote.fetchHouseholds(
        page: any(named: 'page'),
        limit: any(named: 'limit'),
      ),
    ).thenThrow(
      const HouseholdRemoteTransientException('offline', statusCode: 503),
    );

    await expectLater(
      const HouseholdHydrateInstaller().install(container, _server(), 'user-1'),
      completes,
    );
    await Future<void>.delayed(Duration.zero);
  });

  group('hydration status (#269)', () {
    test('install publishes a status the list screen can read', () async {
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) async => _emptyPage());

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );

      expect(container.isRegistered<HouseholdHydrationStatus>(), isTrue);
    });

    test('reports the pass as running, then refreshed', () async {
      final blocked = Completer<PaginatedResult<HouseholdWithMembers>>();
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) => blocked.future);

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      final status = container.get<HouseholdHydrationStatus>();

      // Set synchronously during install, not on the drain's first turn:
      // the screen can be built before the fetch has been issued, and an
      // idle status there would render "no households" over a cache that
      // is about to fill.
      expect(status.state, equals(HydrationState.running));

      blocked.complete(_emptyPage());
      await Future<void>.delayed(Duration.zero);

      expect(status.state, equals(HydrationState.refreshed));
    });

    test('reports a failed drain as failed', () async {
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenThrow(
        const HouseholdRemoteTransientException('offline', statusCode: 503),
      );

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        container.get<HouseholdHydrationStatus>().state,
        equals(HydrationState.failed),
      );
    });

    test('publishes no status where there is no household client', () async {
      // Absent reads as idle (#269). Registering a permanently-idle status
      // instead would be a lie the screen cannot see through.
      final bare = DependencyContainerImpl()
        ..registerSingleton<HouseholdRepository>(repo);
      addTearDown(bare.dispose);

      await const HouseholdHydrateInstaller().install(
        bare,
        _server(),
        'user-1',
      );

      expect(bare.isRegistered<HouseholdHydrationStatus>(), isFalse);
    });

    test('a drain landing after the scope pops does not throw', () async {
      // The drain is unawaited, so it outlives the scope that started it.
      // The status is closed by then, and an error out of this path is an
      // unhandled async error on the sign-in path.
      final blocked = Completer<PaginatedResult<HouseholdWithMembers>>();
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) => blocked.future);

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      final status = container.get<HouseholdHydrationStatus>();

      await container.dispose();
      blocked.complete(_emptyPage());
      await Future<void>.delayed(Duration.zero);

      // Closed by the scope teardown, so the late outcome is dropped.
      expect(status.state, equals(HydrationState.running));
    });
  });

  test('install is a no-op where the server has no household client', () async {
    // A container assembled without a network stack — since #125 no shipping
    // composition, but a test scope reaches it. Resolving an unregistered
    // type throws, which here would mean an unrecoverable sign-in.
    final bare = DependencyContainerImpl()
      ..registerSingleton<HouseholdRepository>(repo);
    addTearDown(bare.dispose);

    await expectLater(
      const HouseholdHydrateInstaller().install(bare, _server(), 'user-1'),
      completes,
    );
  });

  group('re-hydrate registration (#302)', () {
    /// A container carrying the session rehydrator the leading installer
    /// registers in production.
    Future<SessionRehydrator> withRehydrator() async {
      await const SessionRehydratorInstaller().install(
        container,
        _server(),
        'user-1',
      );
      return container.get<SessionRehydrator>();
    }

    test('a failed pass is re-run by a later trigger', () async {
      final rehydrator = await withRehydrator();
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenThrow(
        const HouseholdRemoteTransientException('offline', statusCode: 503),
      );

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      await Future<void>.delayed(Duration.zero);

      // The server comes back.
      reset(remote);
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) async => _emptyPage());

      await rehydrator.rehydrateStale();

      verify(() => remote.fetchHouseholds()).called(1);
    });

    test(
      'the re-run drives the same status the screen is already watching',
      () async {
        final rehydrator = await withRehydrator();
        when(
          () => remote.fetchHouseholds(
            page: any(named: 'page'),
            limit: any(named: 'limit'),
          ),
        ).thenThrow(
          const HouseholdRemoteTransientException('offline', statusCode: 503),
        );

        await const HouseholdHydrateInstaller().install(
          container,
          _server(),
          'user-1',
        );
        await Future<void>.delayed(Duration.zero);
        final status = container.get<HouseholdHydrationStatus>();
        expect(status.state, equals(HydrationState.failed));

        final seen = <HydrationState>[];
        final subscription = status
            .watch()
            .map((h) => h.state)
            .listen(seen.add);
        addTearDown(subscription.cancel);

        reset(remote);
        when(
          () => remote.fetchHouseholds(
            page: any(named: 'page'),
            limit: any(named: 'limit'),
          ),
        ).thenAnswer((_) async => _emptyPage());
        await rehydrator.rehydrateStale();
        await Future<void>.delayed(Duration.zero);

        expect(status.state, equals(HydrationState.refreshed));
        // The banner clears because the same holder moved, with no second
        // status and nothing for the screen to re-subscribe to (#270).
        expect(
          seen,
          containsAllInOrder(<HydrationState>[
            HydrationState.failed,
            HydrationState.running,
            HydrationState.refreshed,
          ]),
        );
      },
    );

    test('a pass that succeeded inside the window is not stale, so a trigger '
        'leaves it alone', () async {
      final rehydrator = await withRehydrator();
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) async => _emptyPage());

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      await Future<void>.delayed(Duration.zero);
      reset(remote);

      await rehydrator.rehydrateStale();

      verifyNever(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      );
    });

    test('a trigger arriving during the install-time pass adds no second '
        'drain', () async {
      // Pinned here at the seam that actually decides it: `running` is not
      // stale (#302), so the entry is skipped and the trigger is dropped rather
      // than joined. `HydratePass`'s own single-flight (#302) is the backstop
      // for callers that do reach it, and is pinned in the hydration package's
      // tests.
      final rehydrator = await withRehydrator();
      final blocked = Completer<PaginatedResult<HouseholdWithMembers>>();
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) => blocked.future);

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      // The install-time pass is unawaited and still in flight — the exact
      // overlap #300 could not settle on its own.
      final triggered = rehydrator.rehydrateStale();
      blocked.complete(_emptyPage());
      await triggered;
      await Future<void>.delayed(Duration.zero);

      verify(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).called(1);
    });

    test(
      'a composition with no rehydrator still installs and drains',
      () async {
        // Nothing registers the seam on web (#137), and shell tests compose
        // containers without it. A throw here would end the session.
        when(
          () => remote.fetchHouseholds(
            page: any(named: 'page'),
            limit: any(named: 'limit'),
          ),
        ).thenAnswer((_) async => _emptyPage());

        await expectLater(
          const HouseholdHydrateInstaller().install(
            container,
            _server(),
            'user-1',
          ),
          completes,
        );
        await Future<void>.delayed(Duration.zero);

        verify(() => remote.fetchHouseholds()).called(1);
      },
    );

    test('registers nothing where there is no household client', () async {
      final bare = DependencyContainerImpl()
        ..registerSingleton<HouseholdRepository>(repo);
      addTearDown(bare.dispose);
      await const SessionRehydratorInstaller().install(
        bare,
        _server(),
        'user-1',
      );

      await const HouseholdHydrateInstaller().install(
        bare,
        _server(),
        'user-1',
      );
      await bare.get<SessionRehydrator>().rehydrateStale();

      verifyNever(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      );
    });
  });

  group('the retry the screens call (#300)', () {
    test('registers a refresher that re-runs the drain', () async {
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) async => _emptyPage());

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      await Future<void>.delayed(Duration.zero);
      expect(container.isRegistered<HouseholdRefresher>(), isTrue);

      await container.get<HouseholdRefresher>().refresh();

      // Once at install, once for the retry: unlike a #302 trigger, a
      // press is not filtered by staleness — the user asked.
      verify(() => remote.fetchHouseholds()).called(2);
    });

    test('a retry drives the status the screens already watch', () async {
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenThrow(
        const HouseholdRemoteTransientException('offline', statusCode: 503),
      );

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      await Future<void>.delayed(Duration.zero);

      final status = container.get<HouseholdHydrationStatus>();
      expect(status.state, HydrationState.failed);

      final seen = <HydrationState>[];
      final watching = status.watch().map((h) => h.state).listen(seen.add);
      addTearDown(watching.cancel);

      reset(remote);
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) async => _emptyPage());

      await container.get<HouseholdRefresher>().refresh();
      await Future<void>.delayed(Duration.zero);

      // The retry is not a second status: the banner the screens are
      // already watching is what clears (#302's reasoning, and #270).
      expect(seen, [
        HydrationState.failed,
        HydrationState.running,
        HydrationState.refreshed,
      ]);
    });

    test('registers nothing where there is no household client', () async {
      // Web until #137, and shell tests: the screens read an absent
      // refresher as "no retry to offer" and render a banner without one.
      final bare = DependencyContainerImpl()
        ..registerSingleton<HouseholdRepository>(repo);
      addTearDown(bare.dispose);

      await const HouseholdHydrateInstaller().install(
        bare,
        _server(),
        'user-1',
      );

      expect(bare.isRegistered<HouseholdRefresher>(), isFalse);
    });

    test('a retry racing the install-time pass drains once (#302)', () async {
      // The re-entrancy question #300 asked to have recorded rather than
      // assumed. It is answered by `HydratePass`'s single-flight, and this
      // is the household-side proof of it: the install-time drain is still
      // in flight when the retry arrives, and the retry joins it.
      final firstPage = Completer<PaginatedResult<HouseholdWithMembers>>();
      var calls = 0;
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) {
        calls++;
        return firstPage.future;
      });

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );

      final retry = container.get<HouseholdRefresher>().refresh();
      firstPage.complete(_emptyPage());
      await retry;

      expect(calls, 1);
      expect(
        container.get<HouseholdHydrationStatus>().state,
        HydrationState.refreshed,
      );
    });
  });

  group('the staleness window (#300)', () {
    /// A container carrying the session rehydrator, as in production.
    Future<SessionRehydrator> withRehydrator() async {
      await const SessionRehydratorInstaller().install(
        container,
        _server(),
        'user-1',
      );
      return container.get<SessionRehydrator>();
    }

    late DateTime clock;

    setUp(() => clock = DateTime.utc(2026, 8, 27, 12));

    /// Installs with a clock the test drives, so a five-minute window does
    /// not cost five real minutes.
    Future<void> installAt() =>
        HouseholdHydrateInstaller(now: () => clock)
            .install(container, _server(), 'user-1');

    void answerWithEmptyPage() {
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) async => _emptyPage());
    }

    void verifyDrained({required bool expected}) {
      Future<PaginatedResult<HouseholdWithMembers>> call() =>
          remote.fetchHouseholds(
            page: any(named: 'page'),
            limit: any(named: 'limit'),
          );
      expected ? verify(call).called(1) : verifyNever(call);
    }

    test('the window is the five minutes #300 recorded', () {
      // Pinned so the figure is a decision someone can argue with rather
      // than a constant to reverse-engineer. #300 recorded it as a guess.
      expect(
        HouseholdHydrateInstaller.staleAfter,
        equals(const Duration(minutes: 5)),
      );
    });

    test('a success older than the window is stale again', () async {
      final rehydrator = await withRehydrator();
      answerWithEmptyPage();

      await installAt();
      await Future<void>.delayed(Duration.zero);
      reset(remote);
      answerWithEmptyPage();

      clock = clock.add(
        HouseholdHydrateInstaller.staleAfter + const Duration(seconds: 1),
      );
      await rehydrator.rehydrateStale();
      await Future<void>.delayed(Duration.zero);

      verifyDrained(expected: true);
    });

    test('a success exactly at the window has aged out', () async {
      // The boundary is inclusive: at five minutes the answer is five
      // minutes old, which is what "longer ago than the window" was for.
      final rehydrator = await withRehydrator();
      answerWithEmptyPage();

      await installAt();
      await Future<void>.delayed(Duration.zero);
      reset(remote);
      answerWithEmptyPage();

      clock = clock.add(HouseholdHydrateInstaller.staleAfter);
      await rehydrator.rehydrateStale();
      await Future<void>.delayed(Duration.zero);

      verifyDrained(expected: true);
    });

    test('a create clears the window, so the next trigger drains '
        'inside it (#300)', () async {
      final rehydrator = await withRehydrator();
      answerWithEmptyPage();

      await installAt();
      await Future<void>.delayed(Duration.zero);
      reset(remote);
      answerWithEmptyPage();

      // No clock advance at all: the create is what makes the set stale,
      // not elapsed time.
      container.get<HouseholdHydrationStatus>().markStale();
      await rehydrator.rehydrateStale();
      await Future<void>.delayed(Duration.zero);

      verifyDrained(expected: true);
    });

    test('a retry that fails inside the window leaves the next trigger '
        'stale', () async {
      // The one path that reaches `failed` with a *young* stamp: the manual
      // retry (#300) runs whatever the window says, so a press a minute after a
      // success can fail with the successful pass's timestamp still well inside
      // the window. The status keeps that stamp on purpose -- the rows on
      // screen are that old -- so what has to make this stale is the state arm,
      // not the age.
      final rehydrator = await withRehydrator();
      answerWithEmptyPage();

      await installAt();
      await Future<void>.delayed(Duration.zero);

      reset(remote);
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenThrow(
        const HouseholdRemoteTransientException('offline', statusCode: 503),
      );
      clock = clock.add(const Duration(minutes: 1));
      await container.get<HouseholdRefresher>().refresh();

      expect(
        container.get<HouseholdHydrationStatus>().state,
        HydrationState.failed,
      );
      expect(
        container.get<HouseholdHydrationStatus>().sinceRefresh,
        equals(const Duration(minutes: 1)),
      );

      reset(remote);
      answerWithEmptyPage();
      await rehydrator.rehydrateStale();
      await Future<void>.delayed(Duration.zero);

      verifyDrained(expected: true);
    });

    test('a failed pass is stale regardless of the clock', () async {
      // `failed` is stale by state (#302). The window only ever makes a
      // `refreshed` entry stale; it must not make a failed one fresh.
      final rehydrator = await withRehydrator();
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenThrow(
        const HouseholdRemoteTransientException('offline', statusCode: 503),
      );

      await installAt();
      await Future<void>.delayed(Duration.zero);
      reset(remote);
      answerWithEmptyPage();

      await rehydrator.rehydrateStale();
      await Future<void>.delayed(Duration.zero);

      verifyDrained(expected: true);
    });
  });

  // #432: on web another tab can move the shared session cookie to another
  // user while this scope still belongs to the first. A pass sent then would
  // write the other user's households into this user's cache.
  group('the session identity check', () {
    void answerWithEmptyPage() => when(
      () => remote.fetchHouseholds(
        page: any(named: 'page'),
        limit: any(named: 'limit'),
      ),
    ).thenAnswer((_) async => _emptyPage());

    test('asks about the scope user before a pass, and before writing '
        'the page it reads', () async {
      final guard = _FakeIdentityGuard(answer: SessionConfirmation.confirmed);
      container.registerSingleton<SessionIdentityGuard>(guard);
      answerWithEmptyPage();

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      await pumpEventQueue();

      expect(guard.askedFor, ['user-1', 'user-1']);
      verify(() => remote.fetchHouseholds()).called(1);
    });

    test('a pass it refuses sends nothing, and reads as failed so a later '
        'trigger tries again', () async {
      container.registerSingleton<SessionIdentityGuard>(
        _FakeIdentityGuard(answer: SessionConfirmation.notThisUser),
      );
      answerWithEmptyPage();

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      await pumpEventQueue();

      verifyNever(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      );
      expect(
        container.get<HouseholdHydrationStatus>().state,
        equals(HydrationState.failed),
      );
    });

    test('a retry pressed while a pass runs reports nothing before that pass '
        'finishes, whatever the guard answers (#563)', () async {
      final guard = _FakeIdentityGuard(answer: SessionConfirmation.confirmed);
      container.registerSingleton<SessionIdentityGuard>(guard);
      final page = Completer<PaginatedResult<HouseholdWithMembers>>();
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) => page.future);

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      await pumpEventQueue();
      final status = container.get<HouseholdHydrationStatus>();
      Hydration? latest;
      final subscription = status.watch().listen((r) => latest = r);
      addTearDown(subscription.cancel);

      guard.answer = SessionConfirmation.notThisUser;
      var refreshed = false;
      unawaited(
        container.get<HouseholdRefresher>().refresh().then((_) {
          refreshed = true;
        }),
      );
      await pumpEventQueue();

      expect(latest, const Hydration(state: HydrationState.running));
      expect(refreshed, isFalse);

      // The hydrator asks again before it writes the page it was handed, so
      // the session is back before the page is released; the press is what
      // the refusal above was aimed at.
      guard.answer = SessionConfirmation.confirmed;
      page.complete(_emptyPage());
      await pumpEventQueue();

      expect(refreshed, isTrue);
      expect(status.state, HydrationState.refreshed);
    });

    test('a membership change during a pass leaves it unstamped, and '
        'refreshes again', () async {
      final pages = <Completer<PaginatedResult<HouseholdWithMembers>>>[];
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) {
        final page = Completer<PaginatedResult<HouseholdWithMembers>>();
        pages.add(page);
        return page.future;
      });

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      await pumpEventQueue();
      final status = container.get<HouseholdHydrationStatus>();

      final change = refreshAfterMembershipChange(
        container.get<HouseholdRefresher>(),
        status,
      );
      pages.single.complete(_emptyPage());
      await pumpEventQueue();
      expect(pages, hasLength(2));
      pages.last.complete(_emptyPage());
      await change;

      expect(pages, hasLength(2));
      expect(status.state, HydrationState.refreshed);
      expect(
        status.isStaleAfter(HouseholdHydrateInstaller.staleAfter),
        isFalse,
      );
    });
  });

  group('the household departures (#1272)', () {
    setUp(() {
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) async => _emptyPage());
    });

    test('registers one for the session', () async {
      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );

      expect(container.isRegistered<HouseholdDepartures>(), isTrue);
      expect(
        container.get<HouseholdDepartures>(),
        same(container.get<HouseholdDepartures>()),
      );
    });

    test('is disposed with the scope', () async {
      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      final departures = container.get<HouseholdDepartures>();
      var notified = 0;
      departures.addListener(() => notified++);

      await container.dispose();

      // A disposed one takes nothing in and says nothing.
      departures.hold('h1');
      expect(departures.isHeld('h1'), isFalse);
      expect(notified, 0);
    });

    test('registers none where there is no household client', () async {
      final bare = DependencyContainerImpl()
        ..registerSingleton<HouseholdRepository>(repo);
      addTearDown(bare.dispose);

      await const HouseholdHydrateInstaller().install(
        bare,
        _server(),
        'user-1',
      );

      expect(bare.isRegistered<HouseholdDepartures>(), isFalse);
    });
  });

  group('the household restorer (#413)', () {
    late FakeSessionLease lease;

    setUp(() {
      lease = FakeSessionLease();
      container.registerSingleton<SessionLease>(lease);
      when(() => remote.restoreHousehold('h-1')).thenAnswer((_) async {});
    });

    test('registers one for the session', () async {
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) async => _emptyPage());

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );

      expect(container.isRegistered<HouseholdRestorer>(), isTrue);
      expect(
        container.get<HouseholdRestorer>(),
        same(container.get<HouseholdRestorer>()),
      );
    });

    test('a restore marks the list stale and refreshes it once the pass in '
        'flight ends, as a membership change does', () async {
      final pages = <Completer<PaginatedResult<HouseholdWithMembers>>>[];
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) {
        final page = Completer<PaginatedResult<HouseholdWithMembers>>();
        pages.add(page);
        return page.future;
      });

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      await pumpEventQueue();
      final status = container.get<HouseholdHydrationStatus>();

      final restored = container.get<HouseholdRestorer>().restore('h-1');
      expect(await restored, HouseholdRestoreResult.restored);
      pages.single.complete(_emptyPage());
      await pumpEventQueue();

      // The install-time pass read the list before the restore, so a second
      // pass reads it again.
      expect(pages, hasLength(2));
      pages.last.complete(_emptyPage());
      await pumpEventQueue();

      expect(status.state, HydrationState.refreshed);
      expect(
        status.isStaleAfter(HouseholdHydrateInstaller.staleAfter),
        isFalse,
      );
    });

    test('asks the session lease, so once it has ended nothing is sent '
        '(#694)', () async {
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) async => _emptyPage());

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      lease.isLive = false;

      expect(
        await container.get<HouseholdRestorer>().restore('h-1'),
        HouseholdRestoreResult.sessionEnded,
      );
      verifyNever(() => remote.restoreHousehold(any()));
    });

    test('registers none without a session lease', () async {
      final bare = DependencyContainerImpl()
        ..registerSingleton<HouseholdRepository>(repo)
        ..registerSingleton<HouseholdRemoteDataSource>(remote);
      addTearDown(bare.dispose);
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) async => _emptyPage());

      await const HouseholdHydrateInstaller().install(
        bare,
        _server(),
        'user-1',
      );

      expect(bare.isRegistered<HouseholdRestorer>(), isFalse);
    });

    test('registers none where there is no household client', () async {
      final bare = DependencyContainerImpl()
        ..registerSingleton<HouseholdRepository>(repo)
        ..registerSingleton<SessionLease>(lease);
      addTearDown(bare.dispose);

      await const HouseholdHydrateInstaller().install(
        bare,
        _server(),
        'user-1',
      );

      expect(bare.isRegistered<HouseholdRestorer>(), isFalse);
    });
  });

  group('the game pool sync (#492)', () {
    setUp(() {
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) async => _emptyPage());
    });

    test(
      'is registered as the sync and as the refresher, one instance',
      () async {
        container.registerSingleton<HouseholdGamePoolRepository>(
          _MockHouseholdGamePoolRepository(),
        );

        await const HouseholdHydrateInstaller().install(
          container,
          _server(),
          'user-1',
        );

        expect(
          container.get<GamePoolRefresher>(),
          same(container.get<HouseholdGamePoolSync>()),
        );
      },
    );

    test('reads nothing at install', () async {
      container.registerSingleton<HouseholdGamePoolRepository>(
        _MockHouseholdGamePoolRepository(),
      );

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      await pumpEventQueue();

      verifyNever(
        () => remote.fetchGamePool(any(), cancelled: any(named: 'cancelled')),
      );
    });

    test('closes the sync when the scope is torn down', () async {
      container.registerSingleton<HouseholdGamePoolRepository>(
        _MockHouseholdGamePoolRepository(),
      );
      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      final sync = container.get<HouseholdGamePoolSync>();

      await container.dispose();

      // A closed sync runs nothing.
      await sync.refresh('h1');
      verifyNever(
        () => remote.fetchGamePool(any(), cancelled: any(named: 'cancelled')),
      );
    });

    test('gives the sync the session guard, so a refused one sends no '
        'request', () async {
      container
        ..registerSingleton<HouseholdGamePoolRepository>(
          _MockHouseholdGamePoolRepository(),
        )
        ..registerSingleton<SessionIdentityGuard>(
          _FakeIdentityGuard(answer: SessionConfirmation.notThisUser),
        );
      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );

      await container.get<HouseholdGamePoolSync>().refresh('h1');

      verifyNever(
        () => remote.fetchGamePool(any(), cancelled: any(named: 'cancelled')),
      );
    });

    test('registers nothing where there is no game pool repository', () async {
      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );

      expect(container.isRegistered<HouseholdGamePoolSync>(), isFalse);
      expect(container.isRegistered<GamePoolRefresher>(), isFalse);
    });
  });

  group('the excluded games sync (#493)', () {
    late _MockCollectionSharingRepository sharing;
    late _MockCollectionSharingRemoteDataSource sharingRemote;

    setUp(() {
      sharing = _MockCollectionSharingRepository();
      sharingRemote = _MockCollectionSharingRemoteDataSource();
      when(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).thenAnswer((_) async => _emptyPage());
      when(() => sharing.excludedGamesMark()).thenAnswer((_) async => 0);
      when(
        () => sharing.cacheExcludedGames(
          any(),
          any(),
          settledSince: any(named: 'settledSince'),
        ),
      ).thenAnswer((_) async {});
      when(
        () => sharingRemote.fetchExcludedGames(any()),
      ).thenAnswer((_) async => const <ExcludedGame>[]);
    });

    void registerBoth() => container
      ..registerSingleton<CollectionSharingRepository>(sharing)
      ..registerSingleton<CollectionSharingRemoteDataSource>(sharingRemote);

    test('is registered where the repository and the client are', () async {
      registerBoth();

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );

      expect(container.isRegistered<ExcludedGamesSync>(), isTrue);
    });

    test('reads nothing at install', () async {
      registerBoth();

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      await pumpEventQueue();

      verifyNever(() => sharingRemote.fetchExcludedGames(any()));
    });

    test('registers nothing without the repository', () async {
      container.registerSingleton<CollectionSharingRemoteDataSource>(
        sharingRemote,
      );

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );

      expect(container.isRegistered<ExcludedGamesSync>(), isFalse);
    });

    test('registers nothing without the client', () async {
      container.registerSingleton<CollectionSharingRepository>(sharing);

      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );

      expect(container.isRegistered<ExcludedGamesSync>(), isFalse);
    });

    test('closes the sync when the scope is torn down', () async {
      registerBoth();
      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      final sync = container.get<ExcludedGamesSync>();

      await container.dispose();

      // A closed sync runs nothing.
      await sync.refresh('h1');
      verifyNever(() => sharingRemote.fetchExcludedGames(any()));
    });

    test('gives the sync the session guard, so a refused one sends no '
        'request', () async {
      registerBoth();
      container.registerSingleton<SessionIdentityGuard>(
        _FakeIdentityGuard(answer: SessionConfirmation.notThisUser),
      );
      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );

      await container.get<ExcludedGamesSync>().refresh('h1');

      verifyNever(() => sharingRemote.fetchExcludedGames(any()));
    });

    test('gives the sync the household refresher, so a household the viewer '
        'is not in is refreshed', () async {
      registerBoth();
      when(() => sharingRemote.fetchExcludedGames('h1')).thenAnswer(
        (_) async => throw const CollectionSharingNotMemberException('gone'),
      );
      await const HouseholdHydrateInstaller().install(
        container,
        _server(),
        'user-1',
      );
      await pumpEventQueue();
      clearInteractions(remote);

      await container.get<ExcludedGamesSync>().refresh('h1');
      await pumpEventQueue();

      // The household pass ran again.
      verify(
        () => remote.fetchHouseholds(
          page: any(named: 'page'),
          limit: any(named: 'limit'),
        ),
      ).called(1);
      verifyNever(
        () => sharing.cacheExcludedGames(
          any(),
          any(),
          settledSince: any(named: 'settledSince'),
        ),
      );
    });
  });
}
