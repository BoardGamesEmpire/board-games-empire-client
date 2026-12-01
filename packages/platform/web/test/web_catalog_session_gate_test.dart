// What #666 asks of the three catalog blocs, over the real session gate
// (#587): the game cache belongs to one user's session (#434), and the answer
// to a read sent or landing once the shared cookie is another user's neither
// fills it nor forgets any of it.
//
// The blocs ask nobody whose session it is. Everything they are spared is the
// gate's doing, so this composes what a web session composes: the server
// scope `registerServerNetworkWeb` fills, a user scope from the installers,
// and the remote a route resolves from the two. Only the transport, the guard
// and the cache are stand-ins.
//
// VM, not browser: what is under test needs no database and no cookie, and the
// guard says where the cookie went.
@TestOn('vm')
library;

import 'package:bge_test_support/domain.dart';
import 'package:bge_test_support/network.dart';
import 'package:bge_test_support/session.dart';
import 'package:di/di.dart';
import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_catalog/game_catalog.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:web_network/web_network.dart';

class _MockGameRepository extends Mock implements GameRepository {}

const _userId = 'user-a';
const _gameId = 'g_catan';

const _catalogRoute = '/api/games';
const _detailRoute = '/api/games/$_gameId';
const _searchRoute = '/api/games/search';

const SessionConfirmation _confirmed = SessionConfirmation.confirmed;
const SessionConfirmation _moved = SessionConfirmation.notThisUser;
const SessionConfirmation _unanswered = SessionConfirmation.unanswered;

/// The game as the server sends it, which is not how this device holds it.
Map<String, Object?> _gameRow(String id) => {
  'id': id,
  'title': 'As the server has it',
  'contentType': 'BaseGame',
  'reach': 'Public',
  'createdAt': '2026-09-01T10:00:00.000Z',
  'updatedAt': '2026-10-01T12:30:00.000Z',
};

/// One page of the catalog, holding [id].
Map<String, Object?> _page(String id, {bool hasMore = false}) => {
  'games': [_gameRow(id)],
  'pagination': {
    'page': 1,
    'limit': 50,
    'total': hasMore ? 51 : 1,
    'totalPages': hasMore ? 2 : 1,
    'hasMore': hasMore,
  },
};

/// The game's one platform game, which an add from the detail needs cached.
const Map<String, Object?> _platformGameRow = {
  'id': 'pg_1',
  'gameId': _gameId,
  'createdAt': '2026-01-02T03:04:05.000Z',
  'updatedAt': '2026-02-03T04:05:06.000Z',
  'platform': {'id': 'plat_1', 'name': 'Tabletop', 'platformType': 'Tabletop'},
};

/// The game as the server's search finds it.
const Map<String, Object?> _searchHit = {
  'externalId': _gameId,
  'gameId': _gameId,
  'inSystem': true,
  'title': 'As the server has it',
  'contentType': 'BaseGame',
};

const Map<String, Object?> _searchResults = {
  'resultsBySource': {
    'local': [_searchHit],
  },
};

/// A refusal in the API's own envelope, without which no status is read as
/// the application's word.
Map<String, Object?> _refusal(int status) => {
  'statusCode': status,
  'message': 'Refused',
  'error': status == 403 ? 'Forbidden' : 'Not Found',
};

/// The game as this device holds it.
final Game _cachedGame = Game(
  id: _gameId,
  title: 'As this device has it',
  createdAt: DateTime.utc(2026, 9),
  updatedAt: DateTime.utc(2026, 9),
);

/// A user's cache, holding [_cachedGame].
_MockGameRepository _cacheOfThisUser() {
  final cache = _MockGameRepository();
  when(
    () => cache.getGamesPage(
      limit: any(named: 'limit'),
      offset: any(named: 'offset'),
      sort: any(named: 'sort'),
    ),
  ).thenAnswer((_) async => [_cachedGame]);
  when(() => cache.getGame(any())).thenAnswer((_) async => _cachedGame);
  when(
    () => cache.getPlatformGamesForGame(any()),
  ).thenAnswer((_) async => const []);
  when(
    () => cache.searchGames(
      any(),
      limit: any(named: 'limit'),
      filter: any(named: 'filter'),
    ),
  ).thenAnswer((_) async => [_cachedGame]);
  when(() => cache.cacheGame(any())).thenAnswer((_) async {});
  when(() => cache.cacheGames(any())).thenAnswer((_) async {});
  when(() => cache.cachePlatformGames(any())).thenAnswer((_) async {});
  when(() => cache.forgetGame(any())).thenAnswer((_) async {});
  when(cache.forgetCatalog).thenAnswer((_) async {});
  return cache;
}

/// Nothing has been written to [cache] and nothing in it forgotten.
void _expectUnchanged(_MockGameRepository cache) {
  verifyNever(() => cache.cacheGame(any()));
  verifyNever(() => cache.cacheGames(any()));
  verifyNever(() => cache.cachePlatformGame(any()));
  verifyNever(() => cache.cachePlatformGames(any()));
  verifyNever(() => cache.cachePlatformGameSummaries(any()));
  verifyNever(() => cache.forgetGame(any()));
  verifyNever(cache.forgetCatalog);
}

/// A game, by id alone.
Matcher _gameOf(String id) => isA<Game>().having((g) => g.id, 'id', id);

/// One bloc's read of the catalog: how it is made, and what each end of it
/// looks like.
class _CatalogRead {
  const _CatalogRead({
    required this.bloc,
    required this.route,
    required this.answer,
    required this.refusals,
    required this.settled,
    required this.fromServer,
    required this.fromCache,
    required this.failed,
    required this.refused,
    required this.verifyKept,
    required this.verifyForgot,
  });

  final String bloc;

  /// What it asks, and the 200 the server answers with.
  final String route;
  final Map<String, Object?> answer;

  /// The statuses the bloc reads as the server's own refusal.
  final List<int> refusals;

  /// Runs the read over a remote and a cache, to the state it ends in.
  final Future<Object> Function(
    GamesRemoteDataSource remote,
    GameRepository? cache,
  )
  settled;

  final Matcher fromServer;
  final Matcher fromCache;

  /// The read failed with no cache to show instead.
  final Matcher failed;

  /// The server refused this user: denied, or unavailable.
  final Matcher refused;

  final void Function(_MockGameRepository cache) verifyKept;
  final void Function(_MockGameRepository cache) verifyForgot;
}

final List<_CatalogRead> _reads = [
  _CatalogRead(
    bloc: 'GameBrowseBloc',
    route: _catalogRoute,
    answer: _page(_gameId),
    refusals: const [403],
    settled: (remote, cache) {
      final bloc = GameBrowseBloc(remote: remote, cache: cache);
      addTearDown(bloc.close);
      final settled = bloc.stream.firstWhere((s) => s is! GameBrowseLoading);
      bloc.add(const GameBrowseLoadRequested());
      return settled;
    },
    fromServer: isA<GameBrowseReady>()
        .having((s) => s.fromCache, 'fromCache', isFalse)
        .having((s) => s.games, 'games', [isNot(_cachedGame)]),
    fromCache: isA<GameBrowseReady>()
        .having((s) => s.fromCache, 'fromCache', isTrue)
        .having((s) => s.games, 'games', [_cachedGame]),
    failed: isA<GameBrowseFailed>(),
    refused: isA<GameBrowseDenied>(),
    verifyKept: (cache) {
      final kept = verify(() => cache.cacheGames(captureAny())).captured;
      expect(kept, [
        [_gameOf(_gameId)],
      ]);
    },
    verifyForgot: (cache) => verify(cache.forgetCatalog).called(1),
  ),
  _CatalogRead(
    bloc: 'GameDetailBloc',
    route: _detailRoute,
    answer: {
      'game': {
        ..._gameRow(_gameId),
        'platformGames': [_platformGameRow],
      },
    },
    refusals: const [403, 404],
    settled: (remote, cache) {
      final bloc = GameDetailBloc(
        gameId: _gameId,
        remote: remote,
        cache: cache,
      );
      addTearDown(bloc.close);
      final settled = bloc.stream.firstWhere((s) => s is! GameDetailLoading);
      bloc.add(const GameDetailLoadRequested());
      return settled;
    },
    fromServer: isA<GameDetailReady>()
        .having((s) => s.fromCache, 'fromCache', isFalse)
        .having((s) => s.game, 'game', isNot(_cachedGame)),
    fromCache: isA<GameDetailReady>()
        .having((s) => s.fromCache, 'fromCache', isTrue)
        .having((s) => s.game, 'game', _cachedGame),
    failed: isA<GameDetailFailed>(),
    refused: isA<GameDetailUnavailable>(),
    verifyKept: (cache) {
      final kept = verify(() => cache.cacheGame(captureAny())).captured;
      expect(kept, [_gameOf(_gameId)]);
      verify(() => cache.cachePlatformGames(any())).called(1);
    },
    verifyForgot: (cache) => verify(() => cache.forgetGame(_gameId)).called(1),
  ),
  _CatalogRead(
    bloc: 'GameSearchBloc',
    route: _searchRoute,
    answer: _searchResults,
    refusals: const [403],
    // A session the DataGateways have refused already (#795), so the first
    // 403 is the catalog's own. One that may ask them is below.
    settled: (remote, cache) => _search(
      remote: remote,
      cache: cache,
      grant: DataGatewaySearchGrant()..refuse(null),
    ),
    fromServer: isA<GameSearchReady>()
        .having((s) => s.fromCache, 'fromCache', isFalse)
        .having(
          (s) => s.onServer.single.title,
          'title',
          isNot(_cachedGame.title),
        ),
    fromCache: _searchFromCache,
    failed: isA<GameSearchFailed>(),
    refused: isA<GameSearchDenied>(),
    // Search shows what it finds and keeps none of it.
    verifyKept: _expectUnchanged,
    verifyForgot: (cache) => verify(cache.forgetCatalog).called(1),
  ),
];

final Matcher _searchFromCache = isA<GameSearchReady>()
    .having((s) => s.fromCache, 'fromCache', isTrue)
    .having((s) => s.onServer.single.title, 'title', _cachedGame.title);

/// Searches to the state the search ends in, over [stream] where given.
Future<Object> _search({
  required GamesRemoteDataSource remote,
  required GameRepository? cache,
  required DataGatewaySearchGrant grant,
  GameSearchChannel? stream,
}) {
  final bloc = GameSearchBloc(
    remote: remote,
    cache: cache,
    stream: stream,
    grant: grant,
    debounce: Duration.zero,
  );
  addTearDown(bloc.close);
  final settled = bloc.stream.firstWhere(
    (s) => switch (s) {
      GameSearchIdle() || GameSearchLoading() => false,
      GameSearchReady(:final searching) => !searching,
      GameSearchFailed() || GameSearchDenied() => true,
    },
  );
  bloc.add(const GameSearchQueryChanged('catan'));
  return settled;
}

/// The one socket the session's connection opens, driven by the test. It does
/// what one search needs: the fuller one is `FakeSocketManager`, in
/// `dio_network`'s `test/support/fake_socket_manager.dart`, which no other
/// package's tests can import.
class _FakeSocket extends Fake implements SocketManager, NamespaceSocket {
  late void Function() _onConnect;
  late void Function(String event, Object? data) _onAny;

  /// Every frame sent, in order.
  final List<({String event, Object? data})> sent = [];

  /// The correlation id of the one search sent.
  Object? get correlationId => (sent.single.data! as Map)['correlationId'];

  @override
  bool connected = false;

  @override
  bool get active => true;

  @override
  NamespaceSocket socket(
    String namespace, {
    Future<Map<String, Object?>> Function()? auth,
  }) => this;

  @override
  void connect() {}

  @override
  void disconnect() => connected = false;

  @override
  void emit(String event, Object? data) => sent.add((event: event, data: data));

  @override
  void onConnect(void Function() f) => _onConnect = f;

  @override
  void onConnectError(void Function(Object? error) f) {}

  @override
  void onDisconnect(void Function(Object? reason) f) {}

  @override
  void onAny(void Function(String event, Object? data) f) => _onAny = f;

  @override
  void dispose() {}

  @override
  void close() {}

  /// The server accepts the namespace.
  void accept() {
    connected = true;
    _onConnect();
  }

  /// The server sends [event] with [data].
  void hear(String event, Object? data) => _onAny(event, data);
}

void main() {
  late DependencyContainerImpl origin;
  late UserScopeHost host;
  late WebServerScopeContainer scope;
  late ScriptedServer server;
  late _FakeSocket socket;
  late _MockGameRepository cache;

  setUpAll(() {
    registerFallbackValue(_cachedGame);
    registerFallbackValue(GameSort.title);
    registerFallbackValue(const GameSearchFilter());
    registerFallbackValue(
      PlatformGame(
        id: 'pg_fallback',
        gameId: _gameId,
        platformId: 'plat_1',
        platformName: 'Tabletop',
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
      ),
    );
  });

  setUp(() {
    origin = DependencyContainerImpl();
    registerServerNetworkWeb(
      container: origin,
      identity: testServerIdentity(),
      originProvider: () => testServerUrl,
    );
    // Before any user scope opens: a scope's copy of the Dio sends through
    // the adapter the server's had when the copy was made.
    server = ScriptedServer();
    origin.get<Dio>().httpClientAdapter = server;
    socket = _FakeSocket();
    cache = _cacheOfThisUser();
    host = UserScopeHost(parent: () => origin);
    scope = WebServerScopeContainer(base: origin, host: host);
  });

  tearDown(() async {
    await scope.dispose();
    expect(server.unrouted, isEmpty);
  });

  /// Signs in over [guard], and returns the games remote a route resolves.
  Future<GamesRemoteDataSource> signIn(ScriptedSessionGuard guard) async {
    origin.registerSingleton<SessionIdentityGuard>(guard);
    final scopedServer = ScopedServer.fromIdentity(testServerIdentity());
    await host.open((view) async {
      await const SessionRemotesInstaller().install(
        view,
        scopedServer,
        _userId,
      );
      await RealtimeInstaller(
        managerFactory: (_) => socket,
      ).install(view, scopedServer, _userId);
    });
    return scope.get<GamesRemoteDataSource>();
  }

  for (final read in _reads) {
    group('${read.bloc} (#666)', () {
      test('sends nothing on a session that has moved, and reads the cache as '
          'it was', () async {
        server.json('GET', read.route, read.answer);
        final guard = ScriptedSessionGuard([_moved]);
        final remote = await signIn(guard);

        expect(await read.settled(remote, cache), read.fromCache);

        expect(server.requests, isEmpty);
        expect(guard.asked, [_userId]);
        _expectUnchanged(cache);
      });

      test('keeps nothing of an answer whose session moved while it was '
          'out', () async {
        server.json('GET', read.route, read.answer);
        final guard = ScriptedSessionGuard([_confirmed, _moved]);
        final remote = await signIn(guard);

        expect(await read.settled(remote, cache), read.fromCache);

        expect(server.requestsTo('GET', read.route), hasLength(1));
        expect(guard.asked, [_userId, _userId]);
        _expectUnchanged(cache);
      });

      for (final status in read.refusals) {
        test('forgets nothing over a $status whose session moved while it was '
            'out', () async {
          server.json('GET', read.route, _refusal(status), status: status);
          final guard = ScriptedSessionGuard([_confirmed, _moved]);
          final remote = await signIn(guard);

          final state = await read.settled(remote, cache);

          expect(state, isNot(read.refused));
          expect(state, read.fromCache);
          expect(server.requestsTo('GET', read.route), hasLength(1));
          _expectUnchanged(cache);
        });
      }

      test('reads a session no one could confirm as a failed read', () async {
        server.json('GET', read.route, read.answer);
        final remote = await signIn(ScriptedSessionGuard([_unanswered]));

        expect(await read.settled(remote, cache), read.fromCache);

        expect(server.requests, isEmpty);
        _expectUnchanged(cache);
      });

      test('reads an answer whose session no one could confirm as a failed '
          'read', () async {
        server.json('GET', read.route, read.answer);
        final remote = await signIn(
          ScriptedSessionGuard([_confirmed, _unanswered]),
        );

        expect(await read.settled(remote, cache), read.fromCache);

        expect(server.requestsTo('GET', read.route), hasLength(1));
        _expectUnchanged(cache);
      });

      test('reads a check that throws as a failed read', () async {
        server.json('GET', read.route, read.answer);
        final remote = await signIn(
          ScriptedSessionGuard([_confirmed])
            ..onAsked = (() => throw StateError('the guard broke')),
        );

        expect(await read.settled(remote, cache), read.fromCache);

        expect(server.requests, isEmpty);
        _expectUnchanged(cache);
      });

      test('reads a check of its answer that throws as a failed '
          'read', () async {
        server.json('GET', read.route, read.answer);
        final guard = ScriptedSessionGuard([_confirmed]);
        guard.onAsked = () {
          if (guard.asked.length > 1) throw StateError('the guard broke');
        };
        final remote = await signIn(guard);

        expect(await read.settled(remote, cache), read.fromCache);

        expect(server.requestsTo('GET', read.route), hasLength(1));
        expect(guard.asked, [_userId, _userId]);
        _expectUnchanged(cache);
      });

      test('has failed on a session that has moved, with no cache to '
          'read', () async {
        server.json('GET', read.route, read.answer);
        final remote = await signIn(ScriptedSessionGuard([_moved]));

        expect(await read.settled(remote, null), read.failed);
      });

      // Controls: the same answers, on a session that stayed this user's. The
      // cases above would pass over an answer the remote could not read.
      test('still shows, and keeps, an answer on its own session', () async {
        server.json('GET', read.route, read.answer);
        final remote = await signIn(ScriptedSessionGuard([_confirmed]));

        expect(await read.settled(remote, cache), read.fromServer);

        read.verifyKept(cache);
      });

      for (final status in read.refusals) {
        test('still forgets over a $status on its own session', () async {
          server.json('GET', read.route, _refusal(status), status: status);
          final remote = await signIn(ScriptedSessionGuard([_confirmed]));

          expect(await read.settled(remote, cache), read.refused);

          read.verifyForgot(cache);
        });
      }
    });
  }

  group('GameBrowseBloc, on a later page (#666)', () {
    /// Reads the first page as this user, then asks for the second, which the
    /// server refuses, with the session as [last] says when that lands.
    Future<Object> secondPageRefused(SessionConfirmation last) async {
      server.on(
        'GET',
        _catalogRoute,
        (request) => '${request.queryParameters['page']}' == '1'
            ? ScriptedResponse.json(_page(_gameId, hasMore: true))
            : ScriptedResponse.json(_refusal(403), status: 403),
      );
      final remote = await signIn(
        ScriptedSessionGuard([_confirmed, _confirmed, _confirmed, last]),
      );
      final bloc = GameBrowseBloc(remote: remote, cache: cache);
      addTearDown(bloc.close);
      final first = bloc.stream.firstWhere((s) => s is! GameBrowseLoading);
      bloc.add(const GameBrowseLoadRequested());
      expect(
        await first,
        isA<GameBrowseReady>().having((s) => s.hasMore, 'hasMore', isTrue),
      );
      clearInteractions(cache);

      final second = bloc.stream.firstWhere(
        (s) => !(s is GameBrowseReady && s.loadingMore),
      );
      bloc.add(const GameBrowseMoreRequested());
      final state = await second;

      expect(server.requestsTo('GET', _catalogRoute), hasLength(2));
      return state;
    }

    test('keeps the pages shown, and the catalog, over a 403 whose session '
        'moved', () async {
      expect(
        await secondPageRefused(_moved),
        isA<GameBrowseReady>()
            .having((s) => s.games, 'games', [_gameOf(_gameId)])
            .having((s) => s.loadMoreFailed, 'loadMoreFailed', isTrue),
      );

      _expectUnchanged(cache);
    });

    test('still takes them down over a 403 on its own session', () async {
      expect(await secondPageRefused(_confirmed), isA<GameBrowseDenied>());

      verify(cache.forgetCatalog).called(1);
    });
  });

  group('GameDetailBloc, told of a game gone (#666)', () {
    /// Opens the game, which the server says is not there, with the session
    /// as [last] says when that lands. The games the lists are told are gone.
    Future<List<String>> toldGone(SessionConfirmation last) async {
      server.json('GET', _detailRoute, _refusal(404), status: 404);
      final remote = await signIn(ScriptedSessionGuard([_confirmed, last]));
      final gone = <String>[];
      final bloc = GameDetailBloc(
        gameId: _gameId,
        remote: remote,
        cache: cache,
        onGone: gone.add,
      );
      addTearDown(bloc.close);
      final settled = bloc.stream.firstWhere((s) => s is! GameDetailLoading);
      bloc.add(const GameDetailLoadRequested());
      await settled;
      return gone;
    }

    test('tells no list over a 404 whose session moved', () async {
      expect(await toldGone(_moved), isEmpty);
    });

    test('still tells them over a 404 on its own session', () async {
      expect(await toldGone(_confirmed), [_gameId]);
    });
  });

  // A search that asked the DataGateways tries a 403 again without them, and
  // it is the second that says the catalog is refused (#795).
  group('GameSearchBloc, asking the DataGateways (#666)', () {
    late DataGatewaySearchGrant grant;

    setUp(() {
      grant = DataGatewaySearchGrant();
      server.json('GET', _searchRoute, _refusal(403), status: 403);
    });

    Future<Object> searchOver(List<SessionConfirmation> answers) async =>
        _search(
          remote: await signIn(ScriptedSessionGuard(answers)),
          cache: cache,
          grant: grant,
        );

    test('tries nothing again over a 403 whose session moved, and remembers '
        'no refusal', () async {
      expect(await searchOver([_confirmed, _moved]), _searchFromCache);

      expect(server.requestsTo('GET', _searchRoute), hasLength(1));
      expect(grant.mayAsk, isTrue);
      _expectUnchanged(cache);
    });

    // The case the answer gate carries: the one above passes without it,
    // since the request gate refuses the second try on its own.
    test('forgets nothing where the session moved during the second '
        'try', () async {
      expect(
        await searchOver([_confirmed, _confirmed, _confirmed, _moved]),
        _searchFromCache,
      );

      expect(server.requestsTo('GET', _searchRoute), hasLength(2));
      expect(grant.mayAsk, isTrue);
      _expectUnchanged(cache);
    });

    test('still forgets over both on its own session', () async {
      expect(await searchOver([_confirmed]), isA<GameSearchDenied>());

      expect(server.requestsTo('GET', _searchRoute), hasLength(2));
      verify(cache.forgetCatalog).called(1);
    });
  });

  // Over the socket no Dio sees the search, so its source asks for itself.
  group('GameSearchBloc, over the socket (#666)', () {
    /// Searches over the session's own source, whose 403 the server sends
    /// with the session as [last] says when it lands.
    Future<Object> refusedOverTheSocket(SessionConfirmation last) async {
      final remote = await signIn(ScriptedSessionGuard([_confirmed, last]));
      final channel = scope.get<GameSearchStreamSource>().open();
      socket.accept();
      final settled = _search(
        remote: remote,
        cache: cache,
        stream: channel,
        grant: DataGatewaySearchGrant()..refuse(null),
      );
      await pumpEventQueue();
      expect(socket.sent.single.event, 'search:start');

      socket.hear('exception', {
        ..._refusal(403),
        'correlationId': socket.correlationId,
      });
      final state = await settled;

      // Neither end of it goes to REST, which would hide what the socket did.
      expect(server.requests, isEmpty);
      return state;
    }

    test('sends nothing on a session that has moved, and reads the '
        'cache', () async {
      final guard = ScriptedSessionGuard([_moved]);
      final remote = await signIn(guard);
      final channel = scope.get<GameSearchStreamSource>().open();
      socket.accept();

      final state = await _search(
        remote: remote,
        cache: cache,
        stream: channel,
        grant: DataGatewaySearchGrant()..refuse(null),
      );
      await pumpEventQueue();

      expect(state, _searchFromCache);
      expect(guard.asked, [_userId]);
      expect(socket.sent, isEmpty);
      expect(server.requests, isEmpty);
      _expectUnchanged(cache);
    });

    test('forgets nothing over a 403 whose session moved, and reads the '
        'cache', () async {
      final state = await refusedOverTheSocket(_moved);

      expect(state, isNot(isA<GameSearchDenied>()));
      expect(state, _searchFromCache);
      _expectUnchanged(cache);
    });

    test('keeps the results on screen when no one can say whose session it '
        'is any more', () async {
      // Asked before the search, about each of its first two answers, and
      // about the next.
      final remote = await signIn(
        ScriptedSessionGuard([_confirmed, _confirmed, _confirmed, _unanswered]),
      );
      final channel = scope.get<GameSearchStreamSource>().open();
      socket.accept();
      final settled = _search(
        remote: remote,
        cache: cache,
        stream: channel,
        grant: DataGatewaySearchGrant(),
      );
      await pumpEventQueue();

      final correlationId = socket.correlationId;
      socket
        ..hear('search:result', {
          'source': 'local',
          'correlationId': correlationId,
          'games': [_searchHit],
        })
        ..hear('search:source_done', {
          'source': 'local',
          'correlationId': correlationId,
        })
        ..hear('search:error', {
          'source': 'bgg',
          'correlationId': correlationId,
        });
      final state = await settled;

      expect(
        state,
        isA<GameSearchReady>()
            .having((s) => s.fromCache, 'fromCache', isFalse)
            .having((s) => s.streamed, 'streamed', isTrue)
            .having((s) => s.cutShort, 'cutShort', isTrue)
            .having(
              (s) => s.onServer.single.title,
              'shown',
              _searchHit['title'],
            ),
      );
      verifyNever(
        () => cache.searchGames(
          any(),
          limit: any(named: 'limit'),
          filter: any(named: 'filter'),
        ),
      );
      expect(server.requests, isEmpty);
      _expectUnchanged(cache);
    });

    test('still forgets over a 403 on its own session', () async {
      expect(
        await refusedOverTheSocket(_confirmed),
        isA<GameSearchDenied>(),
      );

      verify(cache.forgetCatalog).called(1);
    });
  });
}
