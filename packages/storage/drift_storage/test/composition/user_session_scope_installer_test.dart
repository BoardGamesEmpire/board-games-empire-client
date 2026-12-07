import 'dart:async';
import 'dart:typed_data';

import 'package:bge_test_support/domain.dart';
import 'package:di/di.dart';
import 'package:drift/native.dart';
import 'package:drift_storage/drift_storage.dart';
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/services.dart';
import 'package:models/domain.dart';
import 'package:models/dto.dart';

import '../support/event_fixture.dart';
import '../support/fixed_clock.dart';
import '../support/platform_game_fixture.dart';

const _kUserId = 'user-abc';
const _kServerId = 'server-uuid-1';

/// Minimal [AuthRepository] whose [currentAuthState] is scriptable; only
/// that getter is exercised by the lazy user-id provider (#128), so every
/// other member is intentionally unimplemented.
class _FakeAuthRepository implements AuthRepository {
  _FakeAuthRepository(this.authState);

  /// The scripted auth state; a test flips it to exercise a transition
  /// (e.g. session expiry) under one repository instance — proving the id
  /// is resolved per call, not captured at construction.
  AuthState authState;

  @override
  AuthState get currentAuthState => authState;

  @override
  Future<AuthResponse?> getSession() => throw UnimplementedError();

  @override
  Future<AuthResponse?> getCachedSession() => throw UnimplementedError();

  @override
  Future<ProviderSignInOutcome> signInWithProvider(OidcStrategy strategy) =>
      throw UnimplementedError();

  @override
  ProviderSignInAvailability get providerSignInAvailability =>
      const ProviderSignInUnsupportedDevice();

  @override
  AuthProviderSignInException? takeProviderSignInReturn() => null;

  @override
  Future<List<SignInMethod>> listSignInMethods() => throw UnimplementedError();

  @override
  bool get providerLinkSupported => false;

  @override
  Future<void> linkProvider(
    OidcStrategy strategy, {
    required String returnPath,
  }) => throw UnimplementedError();

  @override
  Future<void> unlinkSignInMethod(String id) => throw UnimplementedError();

  @override
  ProviderLinkReturn? takeProviderLinkReturn() => null;

  @override
  Future<AuthResponse?> restoreCachedSession() => throw UnimplementedError();

  @override
  Future<void> signOut() => throw UnimplementedError();

  @override
  Future<SessionEndScope> endSessionHere() => throw UnimplementedError();

  @override
  Future<AuthResponse> signIn({
    required String email,
    required String password,
  }) => throw UnimplementedError();

  @override
  Future<AuthResponse> signUp({
    required String email,
    required String password,
    required String username,
    String? firstName,
    String? lastName,
  }) => throw UnimplementedError();

  @override
  Stream<AuthState> watchAuthState() => throw UnimplementedError();
}

AuthResponse _session({String userId = _kUserId}) =>
    testAuthResponse().copyWith.user(id: userId);

ServerConfig _config() => ServerConfig(
  id: 'local-1',
  displayName: 'My Server',
  serverUrl: testServerUrl,
  connectionState: ConnectionState.active,
  bgeServerId: _kServerId,
  cachedIdentity: testServerIdentity(),
  lastIdentityFetchedAt: DateTime.utc(2024),
);

/// The narrowed user-scope seam value (#137), derived from the same
/// fixture the config came from.
ScopedServer _server() => ScopedServer.fromConfig(_config());

/// Builds a scope container carrying the three resources the installer
/// resolves — the [ServerDatabase], the [ClockService] and the
/// [AuthRepository] — mirroring what `StorageScopeInstaller` /
/// `registerServerNetwork` register in the per-server scope, which the
/// user-scope view falls through to in production (#135).
///
/// Pass [db] to put two sibling user scopes over **one** database — the
/// shared-device shape. The container then does not own the database
/// (the test closes it once, after both scopes are disposed).
DependencyContainer _scopeContainer(AuthRepository auth, {ServerDatabase? db}) {
  final database = db ?? inMemoryServerDatabase();
  return DependencyContainerImpl()
    ..registerSingleton<ServerDatabase>(
      database,
      dispose: db == null ? (d) => d.close() : null,
    )
    ..registerSingleton<ClockService>(
      FixedClockService(DateTime.utc(2024, 1, 15, 10, 30)),
    )
    ..registerSingleton<AuthRepository>(auth);
}

/// Two installed user scopes for different users over one database, with
/// teardown wired. Returns them in install order (A, then B).
Future<({DependencyContainer a, DependencyContainer b})> _siblingScopes(
  AuthRepository auth,
  ServerDatabase db, {
  required String userA,
  required String userB,
}) async {
  const installer = UserSessionScopeInstaller();
  final scopeA = _scopeContainer(auth, db: db);
  final scopeB = _scopeContainer(auth, db: db);
  addTearDown(() async {
    await scopeA.dispose();
    await scopeB.dispose();
    await db.close();
  });

  await installer.install(scopeA, _server(), userA);
  await installer.install(scopeB, _server(), userB);
  return (a: scopeA, b: scopeB);
}

/// A [DependencyContainer] over a real one that records what an installer
/// registers: each singleton instance under the type it was registered as,
/// and the type of anything registered lazily or as a factory, whose
/// instance does not exist yet to be checked.
class _RecordingContainer implements DependencyContainer {
  _RecordingContainer(this._inner);

  final DependencyContainer _inner;
  final registered = <Type, Object>{};
  final withCallback = <Type>[];
  final unrecorded = <Type>[];

  @override
  T get<T extends Object>() => _inner.get<T>();

  @override
  bool isRegistered<T extends Object>() => _inner.isRegistered<T>();

  @override
  void registerSingleton<T extends Object>(
    T instance, {
    FutureOr<void> Function(T instance)? dispose,
  }) {
    registered[T] = instance;
    if (dispose != null) withCallback.add(T);
    _inner.registerSingleton<T>(instance, dispose: dispose);
  }

  @override
  void registerLazySingleton<T extends Object>(
    T Function() factory, {
    FutureOr<void> Function(T instance)? dispose,
  }) {
    unrecorded.add(T);
    _inner.registerLazySingleton<T>(factory, dispose: dispose);
  }

  @override
  void registerFactory<T extends Object>(T Function() factory) {
    unrecorded.add(T);
    _inner.registerFactory<T>(factory);
  }

  @override
  Future<void> dispose() => _inner.dispose();
}

/// The #254 contract for everything an installer registered: exactly
/// [types], each instance a [Disposable] registered once with no `dispose:`
/// callback, and nothing registered lazily or as a factory.
void _expectDistinctDisposablesWithoutCallbacks(
  _RecordingContainer container,
  Set<Type> types,
) {
  expect(container.registered.keys.toSet(), types);
  expect(container.registered.values, everyElement(isA<Disposable>()));
  expect(container.withCallback, isEmpty);
  expect(
    container.registered.values.toSet(),
    hasLength(container.registered.length),
  );
  expect(container.unrecorded, isEmpty);
}

void main() {
  const installer = UserSessionScopeInstaller();

  // #254: the container closes a Disposable registration itself, so a
  // user's streams leak past sign-out only if a repository is not
  // Disposable (it forgot WatchDisposal), or if its registration passes a
  // callback, which replaces the default. One instance registered under two
  // types would be closed twice. A new registration fails the key-set check
  // whatever it is, so adding it to the set is the moment to check the rest
  // still hold for it.
  test('every instance the installer registers is a distinct Disposable '
      'with no callback, so scope teardown closes it once', () async {
    final container = _RecordingContainer(
      _scopeContainer(
        _FakeAuthRepository(AuthStateAuthenticated(session: _session())),
      ),
    );
    addTearDown(container.dispose);

    await installer.install(container, _server(), _kUserId);

    _expectDistinctDisposablesWithoutCallbacks(container, {
      SyncQueueRepository,
      HouseholdRepository,
      GameCollectionRepository,
      GameRepository,
      EventRepository,
      ListLayoutRepository,
      HouseholdGamePoolRepository,
      CollectionSharingRepository,
    });
  });

  // #449: the conditional registration joins the set when the server scope
  // has a game image database, and holds to the same contract.
  test('with a GameImageDatabase in the server scope, GameImageCache joins '
      'them as a distinct Disposable with no callback', () async {
    final container = _RecordingContainer(
      _scopeContainer(
        _FakeAuthRepository(AuthStateAuthenticated(session: _session())),
      )..registerSingleton<GameImageDatabase>(
        GameImageDatabase(NativeDatabase.memory()),
        dispose: (d) => d.close(),
      ),
    );
    addTearDown(container.dispose);

    await installer.install(container, _server(), _kUserId);

    _expectDistinctDisposablesWithoutCallbacks(container, {
      SyncQueueRepository,
      HouseholdRepository,
      GameCollectionRepository,
      GameRepository,
      EventRepository,
      ListLayoutRepository,
      HouseholdGamePoolRepository,
      CollectionSharingRepository,
      GameImageCache,
    });
  });

  test('install never reads the auth state itself — resolution stays lazy '
      '(#128), so it succeeds under an unknown state', () async {
    final container = _scopeContainer(
      _FakeAuthRepository(const AuthStateUnknown()),
    );
    addTearDown(container.dispose);

    // An eager session read would throw here; the lazy provider defers
    // resolution, so install succeeds regardless of the live auth state.
    await installer.install(container, _server(), _kUserId);

    expect(container.isRegistered<HouseholdRepository>(), isTrue);
    expect(container.isRegistered<SyncQueueRepository>(), isTrue);
    expect(container.isRegistered<GameCollectionRepository>(), isTrue);
  });

  test(
    'the registered repository resolves the live user id at call time',
    () async {
      final container = _scopeContainer(
        _FakeAuthRepository(AuthStateAuthenticated(session: _session())),
      );
      addTearDown(container.dispose);
      await installer.install(container, _server(), _kUserId);

      final repo = container.get<HouseholdRepository>();

      // getHouseholds() reads the provider internally; on the empty DB the
      // authenticated id yields an empty result rather than throwing.
      await expectLater(repo.getHouseholds(), completion(isEmpty));
    },
  );

  test(
    'a household action while unauthenticated throws (programmer error)',
    () async {
      final container = _scopeContainer(
        _FakeAuthRepository(const AuthStateUnauthenticated()),
      );
      addTearDown(container.dispose);
      await installer.install(container, _server(), _kUserId);

      final repo = container.get<HouseholdRepository>();

      await expectLater(repo.getHouseholds(), throwsA(isA<StateError>()));
    },
  );

  test('resolves the user id on each call, not once at construction', () async {
    final auth = _FakeAuthRepository(
      AuthStateAuthenticated(session: _session()),
    );
    final container = _scopeContainer(auth);
    addTearDown(container.dispose);
    await installer.install(container, _server(), _kUserId);
    final repo = container.get<HouseholdRepository>();

    await expectLater(repo.getHouseholds(), completion(isEmpty));

    // Session expires under the same repository instance; the next call
    // must re-resolve and throw. A regression that captured the id at
    // construction would still succeed here.
    auth.authState = const AuthStateUnauthenticated();
    await expectLater(repo.getHouseholds(), throwsA(isA<StateError>()));
  });

  test(
    'an authenticated user who is not the scope user throws — a missed '
    'scope pop must fail loudly, never serve cross-user data (#135)',
    () async {
      final auth = _FakeAuthRepository(
        AuthStateAuthenticated(session: _session()),
      );
      final container = _scopeContainer(auth);
      addTearDown(container.dispose);
      await installer.install(container, _server(), _kUserId);
      final repo = container.get<HouseholdRepository>();

      // A different user authenticates while the old user scope is somehow
      // still live (the shell failed to pop it).
      auth.authState = AuthStateAuthenticated(
        session: _session(userId: 'user-someone-else'),
      );

      await expectLater(repo.getHouseholds(), throwsA(isA<StateError>()));
    },
  );

  test(
    'watch* deliver an unauthenticated id as a stream error, not a throw',
    () async {
      final container = _scopeContainer(
        _FakeAuthRepository(const AuthStateUnauthenticated()),
      );
      addTearDown(container.dispose);
      await installer.install(container, _server(), _kUserId);
      final repo = container.get<HouseholdRepository>();

      // Invoking the watch methods must not throw synchronously; the
      // StateError has to arrive on the stream so StreamBuilder / .handleError
      // / bloc onError can observe it.
      await expectLater(repo.watchHouseholds(), emitsError(isA<StateError>()));
      await expectLater(
        repo.watchMembers('household-1'),
        emitsError(isA<StateError>()),
      );
    },
  );

  test('disposing the container closes a live watch stream — the dispose '
      'wiring behind close-on-scope-pop (#135)', () async {
    final container = _scopeContainer(
      _FakeAuthRepository(AuthStateAuthenticated(session: _session())),
    );
    await installer.install(container, _server(), _kUserId);
    final repo = container.get<HouseholdRepository>();

    var done = false;
    final sub = repo.watchHouseholds().listen(
      (_) {},
      onDone: () => done = true,
    );
    addTearDown(sub.cancel);
    await pumpEventQueue();
    expect(done, isFalse);

    await container.dispose();
    await pumpEventQueue();

    expect(done, isTrue);
  });

  test('disposing the container closes a live sync-queue count stream — '
      'the #138 close-on-scope-pop wiring for the queue', () async {
    final container = _scopeContainer(
      _FakeAuthRepository(AuthStateAuthenticated(session: _session())),
    );
    await installer.install(container, _server(), _kUserId);
    final queue = container.get<SyncQueueRepository>();

    var done = false;
    final sub = queue.watchPendingCount().listen(
      (_) {},
      onDone: () => done = true,
    );
    addTearDown(sub.cancel);
    await pumpEventQueue();
    expect(done, isFalse);

    await container.dispose();
    await pumpEventQueue();

    expect(done, isTrue);
  });

  test(
    'the registered sync queue is data-scoped to the install user id '
    '(#147): a sibling scope for another user sees none of its rows',
    () async {
      final auth = _FakeAuthRepository(
        AuthStateAuthenticated(session: _session()),
      );
      // Two user scopes over the SAME database — the shared-device shape.
      final db = inMemoryServerDatabase();
      final (a: scopeA, b: scopeB) = await _siblingScopes(
        auth,
        db,
        userA: _kUserId,
        userB: 'user-someone-else',
      );

      final queueA = scopeA.get<SyncQueueRepository>();
      await queueA.enqueue(
        const CreateHouseholdOperation(localId: 'hh-1', name: 'HQ'),
      );

      expect(await queueA.getPendingCount(), 1);
      expect(
        await scopeB.get<SyncQueueRepository>().getPendingCount(),
        0,
        reason: "#147: another user's scope must not see the rows",
      );
    },
  );

  test(
    'disposing the container closes a live collection stream — the #138 '
    'close-on-scope-pop wiring for the collection repository (#150)',
    () async {
      final container = _scopeContainer(
        _FakeAuthRepository(AuthStateAuthenticated(session: _session())),
      );
      await installer.install(container, _server(), _kUserId);
      final collections = container.get<GameCollectionRepository>();

      var done = false;
      Object? streamError;
      final sub = collections.watchCollection().listen(
        (_) {},
        onError: (Object e) => streamError = e,
        onDone: () => done = true,
      );
      addTearDown(sub.cancel);
      await pumpEventQueue();
      expect(done, isFalse);

      await container.dispose();
      await pumpEventQueue();

      expect(done, isTrue, reason: 'the dispose: callback must be wired');
      expect(streamError, isNull, reason: 'close, not error');
    },
  );

  test(
    'the registered collection repository rejects reads after the scope pops '
    '(#150): a stale reference cannot serve the departed user',
    () async {
      final container = _scopeContainer(
        _FakeAuthRepository(AuthStateAuthenticated(session: _session())),
      );
      await installer.install(container, _server(), _kUserId);
      final collections = container.get<GameCollectionRepository>();

      await expectLater(collections.getCollection(), completion(isEmpty));

      await container.dispose();

      await expectLater(collections.getCollection(), throwsStateError);
    },
  );

  test(
    'the registered collection repository is data-scoped to the install user '
    'id: a sibling scope for another user sees none of its rows (#150)',
    () async {
      final auth = _FakeAuthRepository(
        AuthStateAuthenticated(session: _session()),
      );
      // Two user scopes over the SAME database — the shared-device shape.
      // The repository already filters on userId; this pins the *wiring*,
      // proving the installer hands each scope its own user's id.
      final db = inMemoryServerDatabase();
      final (a: scopeA, b: scopeB) = await _siblingScopes(
        auth,
        db,
        userA: _kUserId,
        userB: 'user-someone-else',
      );

      await seedPlatformGame(db);

      final collectionsA = scopeA.get<GameCollectionRepository>();
      final added = (await collectionsA.addToCollection(
        platformGameId: kFixturePlatformGameId,
        medium: GameMedium.physical,
      )).entry;
      expect(added.userId, _kUserId);

      expect(await collectionsA.getCollection(), hasLength(1));
      expect(
        await scopeB.get<GameCollectionRepository>().getCollection(),
        isEmpty,
        reason: "another user's scope must not see the rows",
      );
      // End-to-end through the container: B cannot observe A's row by id
      // either, and B's live stream never carries it.
      await expectLater(
        scopeB.get<GameCollectionRepository>().watchEntry(added.id).first,
        completion(isNull),
      );
    },
  );

  test(
    "the collection repository enqueues through the same scope's sync queue "
    '— one user session, one outbound queue (#147)',
    () async {
      final container = _scopeContainer(
        _FakeAuthRepository(AuthStateAuthenticated(session: _session())),
      );
      addTearDown(container.dispose);
      await installer.install(container, _server(), _kUserId);
      await seedPlatformGame(container.get<ServerDatabase>());

      await container.get<GameCollectionRepository>().addToCollection(
        platformGameId: kFixturePlatformGameId,
        medium: GameMedium.physical,
      );

      expect(
        await container.get<SyncQueueRepository>().getPendingCount(),
        1,
        reason: 'the add must be queued for the drain worker (#121)',
      );
    },
  );

  // ── GameRepository (#434) ────────────────────────────────────────────

  test('disposing the container closes a live game cache stream, and a '
      'stale reference throws (#434, #138)', () async {
    // The database outlives the scope, as the per-server one does, so only
    // the repository's own dispose hook can close the stream.
    final db = inMemoryServerDatabase();
    addTearDown(db.close);
    final container = _scopeContainer(
      _FakeAuthRepository(AuthStateAuthenticated(session: _session())),
      db: db,
    );
    await installer.install(container, _server(), _kUserId);
    final games = container.get<GameRepository>();

    var done = false;
    Object? streamError;
    final sub = games.watchGames().listen(
      (_) {},
      onError: (Object e) => streamError = e,
      onDone: () => done = true,
    );
    addTearDown(sub.cancel);
    await pumpEventQueue();
    expect(done, isFalse);

    await container.dispose();
    await pumpEventQueue();

    expect(done, isTrue, reason: 'the dispose: callback must be wired');
    expect(streamError, isNull, reason: 'close, not error');
    await expectLater(games.getGame('g-1'), throwsStateError);
  });

  test('the registered game cache is data-scoped to the install user id, '
      'whoever is signed in when it writes (#434)', () async {
    final auth = _FakeAuthRepository(
      AuthStateAuthenticated(session: _session()),
    );
    final db = inMemoryServerDatabase();
    final (a: scopeA, b: scopeB) = await _siblingScopes(
      auth,
      db,
      userA: _kUserId,
      userB: 'user-someone-else',
    );

    // B is signed in by the time A's scope writes, as when a hydrate page
    // lands before A's scope finishes popping. It writes what a page writes:
    // the summary.
    auth.authState = AuthStateAuthenticated(
      session: _session(userId: 'user-someone-else'),
    );
    await scopeA.get<GameRepository>().cachePlatformGameSummaries(const [
      PlatformGameSummary(
        id: 'pg-1',
        platformId: 'plat-1',
        platformName: 'Tabletop',
        game: GameSummary(id: 'g-1', title: 'Brass'),
      ),
    ]);

    // A summary alone reads as not cached (#406), so a third user caches
    // the full records. Whoever the summary was recorded for can now read
    // them.
    final third = GameRepositoryImpl(db, userId: 'user-third');
    final at = DateTime.utc(2026, 10);
    await third.cacheGame(
      Game(id: 'g-1', title: 'Brass', createdAt: at, updatedAt: at),
    );
    await third.cachePlatformGame(
      PlatformGame(
        id: 'pg-1',
        gameId: 'g-1',
        platformId: 'plat-1',
        platformName: 'Tabletop',
        createdAt: at,
        updatedAt: at,
      ),
    );

    final gamesA = scopeA.get<GameRepository>();
    expect(await gamesA.getGame('g-1'), isNotNull);
    expect(await gamesA.getPlatformGame('pg-1'), isNotNull);

    final gamesB = scopeB.get<GameRepository>();
    expect(await gamesB.getGame('g-1'), isNull);
    expect(await gamesB.getGames(['g-1']), isEmpty);
    expect(await gamesB.searchGames('brass'), isEmpty);
    expect(await gamesB.watchGame('g-1').first, isNull);
    expect(await gamesB.watchGames().first, isEmpty);
    expect(await gamesB.getPlatformGame('pg-1'), isNull);
    expect(await gamesB.getPlatformGamesForGame('g-1'), isEmpty);
  });

  // ── EventRepository (#496) ───────────────────────────────────────────

  test('disposing the container closes a live attending-events stream, and a '
      'stale reference throws (#496, #138)', () async {
    // The database outlives the scope, as the per-server one does, so only
    // the repository's own dispose hook can close the stream.
    final db = inMemoryServerDatabase();
    addTearDown(db.close);
    final container = _scopeContainer(
      _FakeAuthRepository(AuthStateAuthenticated(session: _session())),
      db: db,
    );
    await installer.install(container, _server(), _kUserId);
    final events = container.get<EventRepository>();

    var done = false;
    Object? streamError;
    final sub = events.watchAttendingEvents().listen(
      (_) {},
      onError: (Object e) => streamError = e,
      onDone: () => done = true,
    );
    addTearDown(sub.cancel);
    await pumpEventQueue();
    expect(done, isFalse);

    await container.dispose();
    await pumpEventQueue();

    expect(done, isTrue, reason: 'the dispose: callback must be wired');
    expect(streamError, isNull, reason: 'close, not error');
    await expectLater(events.getEvent('e-1'), throwsStateError);
  });

  test('the registered event cache is data-scoped to the install user id, '
      'whoever is signed in when it writes (#496)', () async {
    final auth = _FakeAuthRepository(
      AuthStateAuthenticated(session: _session()),
    );
    final db = inMemoryServerDatabase();
    final (a: scopeA, b: scopeB) = await _siblingScopes(
      auth,
      db,
      userA: _kUserId,
      userB: 'user-someone-else',
    );

    // B is signed in by the time A's scope writes, as when a hydrate page
    // lands before A's scope finishes popping. The write is still A's.
    auth.authState = AuthStateAuthenticated(
      session: _session(userId: 'user-someone-else'),
    );
    await scopeA.get<EventRepository>().cacheEvent(
      testSnapshot('e-1', attendees: [testAttendee('att-1', userId: _kUserId)]),
      source: EventAccessSource.attending,
    );

    final eventsA = scopeA.get<EventRepository>();
    expect(await eventsA.getEvent('e-1'), isNotNull);
    expect(await eventsA.getCurrentUserAttendance('e-1'), isNotNull);
    expect(await eventsA.watchAttendingEvents().first, hasLength(1));

    final eventsB = scopeB.get<EventRepository>();
    expect(await eventsB.getEvent('e-1'), isNull);
    expect(await eventsB.getCurrentUserAttendance('e-1'), isNull);
    expect(await eventsB.watchAttendingEvents().first, isEmpty);
  });

  // ── GameImageCache (#449) ────────────────────────────────────────────

  test('registers GameImageCache when the server scope has a '
      'GameImageDatabase', () async {
    final images = GameImageDatabase(NativeDatabase.memory());
    final serverScope = _scopeContainer(
      _FakeAuthRepository(AuthStateAuthenticated(session: _session())),
    )..registerSingleton<GameImageDatabase>(images, dispose: (d) => d.close());
    addTearDown(serverScope.dispose);
    // The user-session scope as production opens it: a child whose lookups
    // fall through to the server scope. Two of them, one per user, over the
    // one database, both installed while _kUserId is the one signed in.
    Future<GameImageCache?> openFor(String userId) async {
      final host = UserScopeHost(parent: () => serverScope);
      addTearDown(host.close);
      await host.open((view) => installer.install(view, _server(), userId));
      return host.maybeGet<GameImageCache>();
    }

    final cache = await openFor(_kUserId);
    final other = await openFor('user-someone-else');
    expect(cache, isA<GameImageCacheImpl>());
    // Read for the install user only, whoever is signed in.
    const url = 'https://img.example/a.png';
    await cache!.write(url, Uint8List.fromList([1, 2, 3]));
    expect(await cache.read(url), isNotNull);
    expect(await other!.read(url), isNull);
  });

  test('registers none without one (the web shape)', () async {
    final container = _scopeContainer(
      _FakeAuthRepository(AuthStateAuthenticated(session: _session())),
    );
    addTearDown(container.dispose);

    await installer.install(container, _server(), _kUserId);

    expect(container.isRegistered<GameImageCache>(), isFalse);
  });

  // ── HouseholdGamePoolRepository (#492) ───────────────────────────────

  test('disposing the container closes a live game pool stream, and a stale '
      'reference throws (#492)', () async {
    // The database outlives the scope, as the per-server one does, so only
    // the repository's own dispose hook can close the stream.
    final db = inMemoryServerDatabase();
    addTearDown(db.close);
    final container = _scopeContainer(
      _FakeAuthRepository(AuthStateAuthenticated(session: _session())),
      db: db,
    );
    await installer.install(container, _server(), _kUserId);
    final pool = container.get<HouseholdGamePoolRepository>();

    var done = false;
    Object? streamError;
    final sub = pool
        .watchGamePool('h-1')
        .listen(
          (_) {},
          onError: (Object e) => streamError = e,
          onDone: () => done = true,
        );
    addTearDown(sub.cancel);
    await pumpEventQueue();
    expect(done, isFalse);

    await container.dispose();
    await pumpEventQueue();

    expect(done, isTrue, reason: 'the scope must close it');
    expect(streamError, isNull, reason: 'close, not error');
    await expectLater(pool.clearGamePool('h-1'), throwsStateError);
  });

  test('the registered game pool cache is data-scoped to the install user id, '
      'whoever is signed in when it writes (#492)', () async {
    final auth = _FakeAuthRepository(
      AuthStateAuthenticated(session: _session()),
    );
    final db = inMemoryServerDatabase();
    final (a: scopeA, b: scopeB) = await _siblingScopes(
      auth,
      db,
      userA: _kUserId,
      userB: 'user-someone-else',
    );
    final at = DateTime.utc(2026, 12);
    await db
        .into(db.householdsTable)
        .insert(
          HouseholdsTableCompanion.insert(
            id: 'h-1',
            name: 'Smiths',
            createdAt: at,
            updatedAt: at,
          ),
        );
    // Both are members: a game pool is stored only for one.
    for (final userId in [_kUserId, 'user-someone-else']) {
      await db
          .into(db.householdMembersTable)
          .insert(
            HouseholdMembersTableCompanion.insert(
              id: 'm-$userId',
              userId: userId,
              householdId: 'h-1',
              createdAt: at,
              updatedAt: at,
            ),
          );
    }

    // B is signed in by the time A's scope writes, as when a refresh lands
    // before A's scope finishes popping. The write is still A's.
    auth.authState = AuthStateAuthenticated(
      session: _session(userId: 'user-someone-else'),
    );
    const games = [GamePoolGame(gameId: 'g-1', title: 'Brass', owners: [])];
    await scopeA.get<HouseholdGamePoolRepository>().replaceGamePool(
      'h-1',
      games,
    );

    expect(
      await scopeA
          .get<HouseholdGamePoolRepository>()
          .watchGamePool('h-1')
          .first,
      games,
    );
    expect(
      await scopeB
          .get<HouseholdGamePoolRepository>()
          .watchGamePool('h-1')
          .first,
      isNull,
    );
  });

  // ── CollectionSharingRepository (#493) ───────────────────────────────

  test('disposing the container closes a live excluded games stream, and a '
      'stale reference throws (#493)', () async {
    // The database outlives the scope, as the per-server one does, so only
    // the repository's own dispose hook can close the stream.
    final db = inMemoryServerDatabase();
    addTearDown(db.close);
    final container = _scopeContainer(
      _FakeAuthRepository(AuthStateAuthenticated(session: _session())),
      db: db,
    );
    await installer.install(container, _server(), _kUserId);
    final sharing = container.get<CollectionSharingRepository>();

    var done = false;
    Object? streamError;
    final sub = sharing
        .watchExcludedGames('h-1')
        .listen(
          (_) {},
          onError: (Object e) => streamError = e,
          onDone: () => done = true,
        );
    addTearDown(sub.cancel);
    await pumpEventQueue();
    expect(done, isFalse);

    await container.dispose();
    await pumpEventQueue();

    expect(done, isTrue, reason: 'the scope must close it');
    expect(streamError, isNull, reason: 'close, not error');
    await expectLater(
      sharing.cacheExcludedGames('h-1', const [], settledSince: 0),
      throwsStateError,
    );
  });

  test('the registered collection sharing store is data-scoped to the '
      'install user id, and queues on its own queue (#493)', () async {
    final auth = _FakeAuthRepository(
      AuthStateAuthenticated(session: _session()),
    );
    final db = inMemoryServerDatabase();
    const userB = 'user-someone-else';
    final (a: scopeA, b: scopeB) = await _siblingScopes(
      auth,
      db,
      userA: _kUserId,
      userB: userB,
    );
    final at = DateTime.utc(2026, 12, 3);
    await db
        .into(db.householdsTable)
        .insert(
          HouseholdsTableCompanion.insert(
            id: 'h-1',
            name: 'Smiths',
            createdAt: at,
            updatedAt: at,
          ),
        );
    for (final (id, userId) in [('m-a', _kUserId), ('m-b', userB)]) {
      await db
          .into(db.householdMembersTable)
          .insert(
            HouseholdMembersTableCompanion.insert(
              id: id,
              userId: userId,
              householdId: 'h-1',
              createdAt: at,
              updatedAt: at,
            ),
          );
    }

    // B is signed in by the time A's scope writes, as when a write lands
    // before A's scope finishes popping. The write is still A's.
    auth.authState = AuthStateAuthenticated(session: _session(userId: userB));
    final sharingA = scopeA.get<CollectionSharingRepository>();
    final mark = await sharingA.excludedGamesMark();
    await sharingA.cacheExcludedGames('h-1', [
      ExcludedGame(
        householdId: 'h-1',
        collectionEntryId: 'ce-1',
        gameId: 'g-1',
        title: 'Brass',
        platformGameId: 'pg-1',
        excludedAt: at,
      ),
    ], settledSince: mark);
    final queued = await sharingA.setCollectionSharing('h-1', on: false);

    expect(await sharingA.watchExcludedGames('h-1').first, hasLength(1));
    expect(
      await scopeB
          .get<CollectionSharingRepository>()
          .watchExcludedGames('h-1')
          .first,
      isNull,
    );
    expect(
      (await scopeA.get<SyncQueueRepository>().getAllEntries()).map(
        (e) => e.id,
      ),
      [queued.syncQueueId],
    );
    expect(await scopeB.get<SyncQueueRepository>().getAllEntries(), isEmpty);
  });
}
