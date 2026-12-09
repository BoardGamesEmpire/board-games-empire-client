import 'dart:async';
import 'dart:convert';

import 'package:bge_test_support/domain.dart';
import 'package:bge_test_support/network.dart';
import 'package:bge_test_support/session.dart';
import 'package:bge_test_support/waits.dart';
import 'package:di/di.dart';
import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart' show ClockSkewInterceptor;
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/services.dart' show ClockSkewRecorder;
import 'package:logging/logging.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart' show LogRecordFormatter;
import 'package:web_network/src/auth/session_channel.dart';
import 'package:web_network/src/network/register_server_network_web.dart';
import 'package:web_network/src/network/session_gate_interceptors.dart';
import 'package:web_network/src/orchestration/web_server_scope_container.dart';
import 'package:web_network/web_network.dart' show SessionRemotesInstaller;

import '../support/counting_adapter.dart';
import '../support/fake_session_channel.dart';
import '../support/recording_container.dart';
import '../support/session_body.dart';

/// Where the repository reads the session: the shared identity's endpoint.
final String _sessionEndpoint = testServerIdentity().sessionEndpoint;

const _games = '/api/games';
const _dataGateways = '/api/data-gateways';

/// A catalog page with nothing on it.
const Map<String, Object?> _noGames = {
  'games': <Object>[],
  'pagination': {
    'page': 1,
    'limit': 1,
    'total': 0,
    'totalPages': 0,
    'hasMore': false,
  },
};

/// Every remote data source the web server scope registers, by the name of
/// its type, each resolved from the container it is handed. A type cannot be
/// passed as a value to `get`, so the list is written out, and the suite
/// checks it against what the server scope really registers.
final Map<String, Object Function(DependencyContainer)> _remotes = {
  'HouseholdRemoteDataSource': (c) => c.get<HouseholdRemoteDataSource>(),
  'HouseholdInviteRemoteDataSource': (c) =>
      c.get<HouseholdInviteRemoteDataSource>(),
  'PartyInviteRemoteDataSource': (c) => c.get<PartyInviteRemoteDataSource>(),
  'EventInviteRemoteDataSource': (c) => c.get<EventInviteRemoteDataSource>(),
  'ApiKeyRemoteDataSource': (c) => c.get<ApiKeyRemoteDataSource>(),
  'HouseholdMemberRemoteDataSource': (c) =>
      c.get<HouseholdMemberRemoteDataSource>(),
  'CollectionSharingRemoteDataSource': (c) =>
      c.get<CollectionSharingRemoteDataSource>(),
  'UserRemoteDataSource': (c) => c.get<UserRemoteDataSource>(),
  'FriendshipRemoteDataSource': (c) => c.get<FriendshipRemoteDataSource>(),
  'UserProfileRemoteDataSource': (c) => c.get<UserProfileRemoteDataSource>(),
  'GameCollectionRemoteDataSource': (c) =>
      c.get<GameCollectionRemoteDataSource>(),
  'DataGatewayRemoteDataSource': (c) => c.get<DataGatewayRemoteDataSource>(),
  'LanguageRemoteDataSource': (c) => c.get<LanguageRemoteDataSource>(),
  'AdminHouseholdRemoteDataSource': (c) =>
      c.get<AdminHouseholdRemoteDataSource>(),
  'SystemSettingsRemoteDataSource': (c) =>
      c.get<SystemSettingsRemoteDataSource>(),
  'NotificationRemoteDataSource': (c) => c.get<NotificationRemoteDataSource>(),
  'GamesRemoteDataSource': (c) => c.get<GamesRemoteDataSource>(),
  'EventRemoteDataSource': (c) => c.get<EventRemoteDataSource>(),
};

/// One cheap call to each of [_remotes], by the same names, to see which Dio
/// the remote sends it over.
final Map<String, Future<Object?> Function(DependencyContainer)> _calls = {
  'HouseholdRemoteDataSource': (c) =>
      c.get<HouseholdRemoteDataSource>().fetchHouseholds(),
  'HouseholdInviteRemoteDataSource': (c) => c
      .get<HouseholdInviteRemoteDataSource>()
      .fetchHouseholdInvites('household-1'),
  'PartyInviteRemoteDataSource': (c) =>
      c.get<PartyInviteRemoteDataSource>().fetchInbox(),
  'EventInviteRemoteDataSource': (c) =>
      c.get<EventInviteRemoteDataSource>().fetchEventInvites('event-1'),
  'ApiKeyRemoteDataSource': (c) =>
      c.get<ApiKeyRemoteDataSource>().fetchGrantable(),
  'HouseholdMemberRemoteDataSource': (c) =>
      c.get<HouseholdMemberRemoteDataSource>().leave('household-1'),
  'CollectionSharingRemoteDataSource': (c) =>
      c.get<CollectionSharingRemoteDataSource>().fetchExcludedGames(
        'household-1',
      ),
  'UserRemoteDataSource': (c) =>
      c.get<UserRemoteDataSource>().searchUsers('someone'),
  'FriendshipRemoteDataSource': (c) =>
      c.get<FriendshipRemoteDataSource>().fetchFriendships(),
  'UserProfileRemoteDataSource': (c) =>
      c.get<UserProfileRemoteDataSource>().fetchOwn(),
  'GameCollectionRemoteDataSource': (c) =>
      c.get<GameCollectionRemoteDataSource>().fetchCollectionPage(),
  'DataGatewayRemoteDataSource': (c) =>
      c.get<DataGatewayRemoteDataSource>().fetchPage(),
  'LanguageRemoteDataSource': (c) =>
      c.get<LanguageRemoteDataSource>().fetchLanguageTags(),
  'AdminHouseholdRemoteDataSource': (c) =>
      c.get<AdminHouseholdRemoteDataSource>().fetchPage(),
  'SystemSettingsRemoteDataSource': (c) =>
      c.get<SystemSettingsRemoteDataSource>().fetch(),
  'NotificationRemoteDataSource': (c) =>
      c.get<NotificationRemoteDataSource>().fetchUnreadCount(),
  'GamesRemoteDataSource': (c) =>
      c.get<GamesRemoteDataSource>().fetchPage(limit: 1),
  'EventRemoteDataSource': (c) => c.get<EventRemoteDataSource>().fetchEvents(),
};

/// The names of the remote data source types registered in [container].
Set<String> _remoteTypesIn(RecordingContainer container) => {
  for (final type in container.registered)
    if ('$type'.endsWith('RemoteDataSource')) '$type',
};

/// A failure a refusal by the gate became in a remote's own family: the
/// guard's [answer] under a Dio failure with no response.
Matcher _causedByRefusal(SessionConfirmation answer) => isA<DioException>()
    .having((e) => e.response, 'response', isNull)
    .having(
      (e) => e.error,
      'error',
      isSessionNotConfirmed(answer),
    );

/// Writes what it sees of each request to a shared list, in order.
class _Probe extends Interceptor {
  _Probe(this._seen);

  final List<String> _seen;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    _seen.add('request');
    handler.next(options);
  }

  @override
  void onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) {
    _seen.add('response ${response.statusCode}');
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    _seen.add('error ${err.response?.statusCode}');
    handler.next(err);
  }
}

typedef _Sample = ({DateTime sentAt, DateTime receivedAt});

class _RecordingClock implements ClockSkewRecorder {
  final List<_Sample> samples = [];

  @override
  void recordSample({
    required DateTime serverDate,
    required DateTime requestSentAt,
    required DateTime responseReceivedAt,
  }) => samples.add((sentAt: requestSentAt, receivedAt: responseReceivedAt));
}

/// The installer that gives a web user scope its own remote data sources
/// (#587), each over a copy of the server's Dio that asks the session guard
/// before a request is sent and again before its answer is handed over.
///
/// Through the real `UserScopeHost`, whose view the installer registers into
/// and whose close ends the session, and resolved the way a route resolves:
/// the user scope first, then the server's.
void main() {
  final scopedServer = ScopedServer.fromIdentity(testServerIdentity());

  group('over the web server scope, with the session monitor', () {
    late RecordingContainer origin;
    late RecordingContainer userScope;
    late UserScopeHost host;
    late WebServerScopeContainer scope;
    late ScriptedServer server;
    late CountingAdapter adapter;
    late FakeSessionChannel channel;
    late StreamController<void> attention;

    setUp(() {
      origin = RecordingContainer();
      attention = StreamController<void>.broadcast();
      registerServerNetworkWeb(
        container: origin,
        identity: testServerIdentity(),
        originProvider: () => testServerUrl,
        sessionBindings: WebSessionBindings(
          openChannel: (name) => channel = FakeSessionChannel(name),
          attention: () => attention.stream,
        ),
      );
      server = ScriptedServer()..json('GET', _games, _noGames);
      // Before any user scope opens: a scope's copy of the Dio sends through
      // the adapter the server's had when the copy was made.
      adapter = CountingAdapter(server);
      origin.get<Dio>().httpClientAdapter = adapter;
      host = UserScopeHost(
        parent: () => origin,
        childFactory: () => userScope = RecordingContainer(),
      );
      scope = WebServerScopeContainer(base: origin, host: host);
    });

    tearDown(() async {
      await scope.dispose();
      await attention.close();
    });

    AuthRepository auth() => origin.get<AuthRepository>();

    bool sessionIs(String userId) => switch (auth().currentAuthState) {
      AuthStateAuthenticated(:final session) => session.user.id == userId,
      _ => false,
    };

    /// Signs the tab in as [userId], the cookie its own.
    Future<void> signedInAs(String userId) async {
      server.json('GET', _sessionEndpoint, sessionBodyOf(userId));
      await auth().getSession();
      expect(sessionIs(userId), isTrue);
    }

    /// Another tab signs in as [userId]: the cookie moves, this tab hears of
    /// it, and its re-read finds the new user.
    Future<void> anotherTabSignsInAs(String userId) async {
      server.json('GET', _sessionEndpoint, sessionBodyOf(userId));
      channel.deliver(SessionChange.signedIn);
      await pollUntil(
        () => sessionIs(userId),
        describe: () => 'the tab never moved to $userId',
      );
    }

    Future<void> openScopeFor(String userId) => host.open(
      (view) =>
          const SessionRemotesInstaller().install(view, scopedServer, userId),
    );

    test('every remote the server scope has is shadowed in a user '
        'scope', () async {
      await signedInAs('user-a');
      final servers = {
        for (final MapEntry(key: name, value: resolve) in _remotes.entries)
          name: resolve(origin),
      };

      await openScopeFor('user-a');

      // Whatever remote the server scope registers, the user scope registers
      // too: one added to the server scope alone would stay ungated.
      final inServerScope = _remoteTypesIn(origin);
      expect(inServerScope, isNotEmpty);
      expect(_remoteTypesIn(userScope), inServerScope);
      // And each is resolved below, and called in the group of their calls,
      // none left out of this suite's lists.
      expect(_remotes.keys.toSet(), inServerScope);
      expect(_calls.keys.toSet(), inServerScope);
      for (final MapEntry(key: name, value: resolve) in _remotes.entries) {
        final own = resolve(scope);
        expect(own, isNot(same(servers[name])), reason: name);
        // The same implementation, over another Dio.
        expect(own.runtimeType, servers[name].runtimeType, reason: name);
        // The server's own registration is still the server's.
        expect(resolve(origin), same(servers[name]), reason: name);
      }
    });

    test('the server Dio keeps its own interceptors', () async {
      await signedInAs('user-a');
      final dio = origin.get<Dio>();
      final interceptors = [...dio.interceptors];
      final options = dio.options;
      final headers = {...options.headers};
      final extra = {...options.extra};

      await openScopeFor('user-a');
      await scope.get<GamesRemoteDataSource>().fetchPage(limit: 1);

      expect(dio.interceptors, orderedEquals(interceptors));
      expect(dio.interceptors.whereType<SessionRequestGate>(), isEmpty);
      expect(dio.interceptors.whereType<SessionAnswerGate>(), isEmpty);
      // The copy shares the server's options, so a change there would be a
      // change here.
      expect(dio.options, same(options));
      expect(options.baseUrl, testServerUrl);
      expect(options.headers, headers);
      expect(options.extra, extra);
    });

    test("the guard's own session read does not pass the gate", () async {
      await signedInAs('user-a');
      await openScopeFor('user-a');
      final remote = scope.get<GamesRemoteDataSource>();
      // So the monitor has read the session, and only the event below can
      // make the next request wait on a read of it. That read is the first a
      // gate on the auth repository would deadlock.
      await remote.fetchPage(limit: 1).timeout(const Duration(seconds: 5));
      server.clear();
      final read = Completer<ScriptedResponse>();
      server.hold('GET', _sessionEndpoint, read.future);

      // The page comes back into view: what the monitor knew of the cookie
      // is void, so the next request waits on a read of the session. A read
      // that had to pass the gate would wait on itself.
      attention.add(null);
      final fetched = remote
          .fetchPage(limit: 1)
          .timeout(const Duration(seconds: 5));
      await pollUntil(
        () => server.requestsTo('GET', _sessionEndpoint).isNotEmpty,
        describe: () => 'the session was never read again',
      );
      await pumpEventQueue();
      expect(server.requestsTo('GET', _games), isEmpty);

      read.complete(ScriptedResponse.json(sessionBodyOf('user-a')));
      final page = await fetched;

      expect(page.items, isEmpty);
      expect(server.requestsTo('GET', _sessionEndpoint), hasLength(1));
      expect(server.requestsTo('GET', _games), hasLength(1));
    });

    test("a previous user's remote is refused though the new user is "
        'confirmed', () async {
      await signedInAs('user-a');
      await openScopeFor('user-a');
      final previous = scope.get<GamesRemoteDataSource>();

      // Switched in place: the shell closes one user's scope and opens the
      // next, while a screen of the first may still hold its remote.
      await anotherTabSignsInAs('user-b');
      await host.close();
      await openScopeFor('user-b');
      server.clear();

      await expectLater(
        previous.fetchPage(limit: 1),
        throwsA(
          isA<GamesRemoteTransientException>()
              .having((e) => e.statusCode, 'statusCode', isNull)
              .having(
                (e) => e.cause,
                'cause',
                _causedByRefusal(SessionConfirmation.notThisUser),
              ),
        ),
      );
      // Nothing left the tab: not the read, and no second look at the
      // session either.
      expect(server.requests, isEmpty);

      final page = await scope.get<GamesRemoteDataSource>().fetchPage(limit: 1);
      expect(page.items, isEmpty);
      expect(server.requestsTo('GET', _games), hasLength(1));
    });

    test('closing the session leaves the server Dio usable', () async {
      await signedInAs('user-a');
      final servers = origin.get<GamesRemoteDataSource>();
      await openScopeFor('user-a');
      await scope.get<GamesRemoteDataSource>().fetchPage(limit: 1);

      await host.close();

      // The copy shares the server Dio's adapter, so closing the copy would
      // close it under the server.
      expect(adapter.closes, 0);
      expect(scope.get<GamesRemoteDataSource>(), same(servers));
      final response = await origin.get<Dio>().get<String>(_games);
      expect(response.statusCode, 200);
    });

    // What a page built between one user's scope and the next one's gets, and
    // keeps until it is left.
    group('with no user scope live, sends nothing:', () {
      for (final MapEntry(key: name, value: call) in _calls.entries) {
        test(name, () async {
          await signedInAs('user-a');
          server.clear();

          await expectLater(call(scope), throwsA(isA<Exception>()));

          expect(server.requests, isEmpty);
        });
      }
    });

    test('a page built between two users sends nothing, as the next one '
        'either', () async {
      await signedInAs('user-a');
      await openScopeFor('user-a');
      await anotherTabSignsInAs('user-b');
      await host.close();
      final between = scope.get<GamesRemoteDataSource>();
      await openScopeFor('user-b');
      server.clear();

      await expectLater(
        between.fetchPage(limit: 1),
        throwsA(
          isA<GamesRemoteTransientException>().having(
            (e) => e.cause,
            'cause',
            _causedByRefusal(SessionConfirmation.notThisUser),
          ),
        ),
      );
      expect(server.requests, isEmpty);

      await scope.get<GamesRemoteDataSource>().fetchPage(limit: 1);
      expect(server.requestsTo('GET', _games), hasLength(1));
    });

    test('closing the origin scope closes the shared adapter once', () async {
      await scope.dispose();

      expect(adapter.closes, 1);
    });

    test('a 401 through a user scope remote still re-reads the session '
        '(#484)', () async {
      await signedInAs('user-a');
      await openScopeFor('user-a');
      final remote = scope.get<GamesRemoteDataSource>();
      // So the monitor has read the session, and the gate asks for no more.
      await remote.fetchPage(limit: 1);
      server
        ..clear()
        ..on('GET', _games, (_) => const ScriptedResponse('', status: 401))
        ..on('GET', _sessionEndpoint, (_) => const ScriptedResponse('null'));

      await expectLater(
        remote.fetchPage(limit: 1),
        throwsA(isA<GamesRemoteTransientException>()),
      );
      await pollUntil(
        () => auth().currentAuthState is AuthStateUnauthenticated,
        describe: () => 'the session was never read again',
      );

      expect(server.requestsTo('GET', _sessionEndpoint), hasLength(1));
    });

    group('a refused DataGateway', () {
      const input = DataGatewayInput(
        name: 'Shelf',
        connectionUrl: 'gateway.example.com',
        connectionPort: 50051,
      );

      test('create is transient, not timed out', () async {
        await signedInAs('user-a');
        await openScopeFor('user-a');
        await anotherTabSignsInAs('user-b');
        server.clear();

        await expectLater(
          scope.get<DataGatewayRemoteDataSource>().create(input),
          throwsA(
            allOf(
              isA<DataGatewayTransientException>().having(
                (e) => e.cause,
                'cause',
                _causedByRefusal(SessionConfirmation.notThisUser),
              ),
              isNot(isA<DataGatewayTimedOutException>()),
            ),
          ),
        );

        expect(server.requestsTo('POST', _dataGateways), isEmpty);
      });

      // The one route that reads a timeout as "the server may still be
      // working": a refusal there must not read as one.
      test('interview whose answer is dropped is transient, not timed '
          'out', () async {
        await signedInAs('user-a');
        await openScopeFor('user-a');
        final answer = Completer<ScriptedResponse>();
        server.hold('POST', '/interview', answer.future);

        final interview = scope.get<DataGatewayRemoteDataSource>().interview(
          'gw-1',
        );
        // Listened to now, so its failure has somewhere to land.
        final outcome = expectLater(
          interview,
          throwsA(
            allOf(
              isA<DataGatewayTransientException>().having(
                (e) => e.cause,
                'cause',
                _causedByRefusal(SessionConfirmation.notThisUser),
              ),
              isNot(isA<DataGatewayTimedOutException>()),
            ),
          ),
        );
        await pollUntil(
          () => server.requestsTo('POST', '/interview').isNotEmpty,
          describe: () => 'the interview was never sent',
        );
        await anotherTabSignsInAs('user-b');
        answer.complete(const ScriptedResponse('{}'));
        await outcome;

        expect(server.requestsTo('POST', '/interview'), hasLength(1));
      });
    });
  });

  group('over a server scope with no session monitor', () {
    late DependencyContainerImpl origin;
    late UserScopeHost host;
    late WebServerScopeContainer scope;

    setUp(() {
      origin = DependencyContainerImpl();
      registerServerNetworkWeb(
        container: origin,
        identity: testServerIdentity(),
        originProvider: () => testServerUrl,
      );
      host = UserScopeHost(parent: () => origin);
      scope = WebServerScopeContainer(base: origin, host: host);
    });

    tearDown(() => scope.dispose());

    test('registers nothing without a guard, which is no fault', () async {
      final records = <LogRecord>[];
      final listening = Logger.root.onRecord.listen(records.add);
      addTearDown(listening.cancel);
      await host.open(
        (view) => const SessionRemotesInstaller().install(
          view,
          scopedServer,
          'user-a',
        ),
      );

      expect(host.isActive, isTrue);
      for (final MapEntry(key: name, value: resolve) in _remotes.entries) {
        expect(resolve(scope), same(resolve(origin)), reason: name);
      }
      expect(host.scopeHasRegistration<GamesRemoteDataSource>(), isFalse);
      expect(records.where((r) => r.level > Level.INFO), isEmpty);
    });
  });

  group('over a server scope built by hand', () {
    late DependencyContainerImpl origin;
    late UserScopeHost host;
    late WebServerScopeContainer scope;
    late List<String> seen;

    setUp(() {
      origin = DependencyContainerImpl();
      host = UserScopeHost(parent: () => origin);
      scope = WebServerScopeContainer(base: origin, host: host);
      seen = [];
    });

    tearDown(() => scope.dispose());

    /// Registers [guard] and a Dio answering every request with [status],
    /// whose own interceptors are [interceptors], then opens a user scope
    /// through the installer. Each question to the guard and each request
    /// sent is written to [seen] beside what the interceptors write.
    Future<void> openScopeOver({
      required ScriptedSessionGuard guard,
      required List<Interceptor> interceptors,
      int status = 200,
      bool strict = false,
      Map<String, List<String>> headers = const {},
    }) async {
      guard.onAsked = () => seen.add('asked');
      final server = ScriptedServer()
        ..on('GET', _games, (_) {
          seen.add('sent');
          return ScriptedResponse(
            jsonEncode(_noGames),
            status: status,
            headers: headers,
          );
        });
      final dio =
          Dio(
              BaseOptions(
                baseUrl: testServerUrl,
                validateStatus: strict ? null : (_) => true,
              ),
            )
            ..httpClientAdapter = server
            ..interceptors.addAll(interceptors);
      origin
        ..registerSingleton<Dio>(dio, dispose: (_) => dio.close())
        ..registerSingleton<SessionIdentityGuard>(guard);
      await host.open(
        (view) => const SessionRemotesInstaller().install(
          view,
          scopedServer,
          'user-a',
        ),
      );
    }

    group('every remote sends over the copy', () {
      for (final MapEntry(key: name, value: call) in _calls.entries) {
        test('$name does', () async {
          final guard = ScriptedSessionGuard([
            SessionConfirmation.notThisUser,
            SessionConfirmation.confirmed,
          ]);
          await openScopeOver(guard: guard, interceptors: [_Probe(seen)]);

          // Refused before it is sent. Over the server's own Dio nothing
          // would be asked, and the request would be seen instead.
          await expectLater(call(scope), throwsA(isA<Exception>()));
          expect(seen, ['asked']);

          // And sent once the session is the user's, so the call above could
          // have been. Most have no route, and what the remote makes of that
          // is no part of this.
          seen.clear();
          await call(scope).then<void>((_) {}, onError: (Object _) {});
          expect(seen.take(2), ['asked', 'request']);
        });
      }
    });

    test('asks before any other interceptor sees the request, and after '
        'every other has seen its answer', () async {
      final guard = ScriptedSessionGuard([SessionConfirmation.confirmed]);
      await openScopeOver(guard: guard, interceptors: [_Probe(seen)]);

      await scope.get<GamesRemoteDataSource>().fetchPage(limit: 1);

      expect(seen, ['asked', 'request', 'sent', 'response 200', 'asked']);
      expect(guard.asked, ['user-a', 'user-a']);
    });

    test('asks after every other interceptor has seen a status the Dio '
        'throws for', () async {
      final guard = ScriptedSessionGuard([SessionConfirmation.confirmed]);
      await openScopeOver(
        guard: guard,
        interceptors: [_Probe(seen)],
        status: 500,
        strict: true,
      );

      await expectLater(
        scope.get<GamesRemoteDataSource>().fetchPage(limit: 1),
        throwsA(
          isA<GamesRemoteTransientException>().having(
            (e) => e.statusCode,
            'statusCode',
            500,
          ),
        ),
      );

      expect(seen, ['asked', 'request', 'sent', 'error 500', 'asked']);
    });

    test('a request it refuses reaches no other interceptor, as a request '
        'or as a failure', () async {
      final guard = ScriptedSessionGuard([SessionConfirmation.notThisUser]);
      await openScopeOver(guard: guard, interceptors: [_Probe(seen)]);

      await expectLater(
        scope.get<GamesRemoteDataSource>().fetchPage(limit: 1),
        throwsA(isA<GamesRemoteTransientException>()),
      );

      expect(seen, ['asked']);
    });

    for (final strict in [false, true]) {
      test(
        'an answer it drops is not handed to the others again as a '
        'failure${strict ? ', over a Dio that throws for a status' : ''}',
        () async {
          final guard = ScriptedSessionGuard([
            SessionConfirmation.confirmed,
            SessionConfirmation.notThisUser,
          ]);
          await openScopeOver(
            guard: guard,
            interceptors: [_Probe(seen)],
            status: 403,
            strict: strict,
          );

          await expectLater(
            scope.get<GamesRemoteDataSource>().fetchPage(limit: 1),
            throwsA(
              isA<GamesRemoteTransientException>()
                  .having((e) => e.statusCode, 'statusCode', isNull)
                  .having(
                    (e) => e.cause,
                    'cause',
                    _causedByRefusal(SessionConfirmation.notThisUser),
                  ),
            ),
          );

          expect(seen, [
            'asked',
            'request',
            'sent',
            if (strict) 'error 403' else 'response 403',
            'asked',
          ]);
        },
      );
    }

    test('a wait on the guard stays out of the clock sample', () async {
      var now = DateTime.utc(2026, 9, 10, 12);
      final clock = _RecordingClock();
      final guard = ScriptedSessionGuard([SessionConfirmation.confirmed]);
      await openScopeOver(
        guard: guard,
        interceptors: [
          ClockSkewInterceptor(recorder: clock, nowUtc: () => now),
        ],
        headers: {
          'date': ['Thu, 10 Sep 2026 12:00:00 GMT'],
        },
      );
      // Each question takes the guard a minute, as a read of the session
      // might take it a round trip.
      guard.onAsked = () => now = now.add(const Duration(minutes: 1));

      await scope.get<GamesRemoteDataSource>().fetchPage(limit: 1);

      // Stamped after the first wait and read before the second: the round
      // trip measured is the request's own.
      expect(clock.samples, [
        (
          sentAt: DateTime.utc(2026, 9, 10, 12, 1),
          receivedAt: DateTime.utc(2026, 9, 10, 12, 1),
        ),
      ]);
      expect(now, DateTime.utc(2026, 9, 10, 12, 2));
    });

    test('registers nothing without a Dio, and reports the wiring '
        'fault', () async {
      final records = <LogRecord>[];
      final listening = Logger.root.onRecord.listen(records.add);
      addTearDown(listening.cancel);
      origin.registerSingleton<SessionIdentityGuard>(
        ScriptedSessionGuard([SessionConfirmation.confirmed]),
      );

      await host.open(
        (view) => const SessionRemotesInstaller().install(
          view,
          scopedServer,
          'user-a',
        ),
      );

      expect(host.isActive, isTrue);
      expect(host.scopeHasRegistration<GamesRemoteDataSource>(), isFalse);
      final record = records.single;
      expect(record.loggerName, 'bge.web.network.session_remotes');
      expect(record.level, Level.SEVERE);
      expect(LogRecordFormatter.contextOf(record), {
        'serverId': scopedServer.serverId,
      });
    });
  });
}
