import 'package:bge_test_support/domain.dart';
import 'package:bge_test_support/network.dart';
import 'package:di/di.dart';
import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';
import 'package:native_network/native_network.dart';
import 'package:network_interface/network_interface.dart';

import '../support/in_memory_session_tombstone_store.dart';

ServerIdentity _identity() =>
    testServerIdentity().copyWith(serverId: 'bge-uuid-1');

ServerConfig _config() => ServerConfig(
  id: 'local-1',
  displayName: 'Test BGE Server',
  serverUrl: 'https://bge.example.com',
  connectionState: ConnectionState.active,
  bgeServerId: 'bge-uuid-1',
  cachedIdentity: _identity(),
  lastIdentityFetchedAt: DateTime.utc(2026),
);

/// #493: the per-server collection sharing remote is the network installer's
/// to register, beside the household member remote and for the same reason: it
/// shares the per-server Dio, which carries the base URL and the session the
/// sharing routes require. This suite pins its type, its identity and the Dio
/// it sends on.
void main() {
  late DependencyContainerImpl container;

  setUp(() {
    // The token interceptor reads the keychain before each request; the
    // plugin's own in-memory store stands in for it, empty, so requests go
    // out with no session.
    TestWidgetsFlutterBinding.ensureInitialized();
    FlutterSecureStorage.setMockInitialValues({});
    container = DependencyContainerImpl();
    registerServerNetwork(
      container: container,
      config: _config(),
      sessionTombstones: InMemorySessionTombstoneStore(),
    );
  });

  tearDown(() async {
    await container.dispose();
  });

  group('registerServerNetwork collection sharing remote (#493)', () {
    test('registers the interface, not the implementation type', () {
      expect(
        container.isRegistered<CollectionSharingRemoteDataSource>(),
        isTrue,
      );
      expect(
        container.get<CollectionSharingRemoteDataSource>(),
        isA<CollectionSharingRemoteDataSourceImpl>(),
      );
      expect(
        container.isRegistered<CollectionSharingRemoteDataSourceImpl>(),
        isFalse,
      );
    });

    test('resolves as one instance', () {
      expect(
        container.get<CollectionSharingRemoteDataSource>(),
        same(container.get<CollectionSharingRemoteDataSource>()),
      );
    });

    test('sends on the shared per-server Dio', () async {
      // The remote keeps its Dio private, so this checks it by what it
      // does: a request reaches the transport of the Dio the container
      // holds. A remote on a Dio of its own would miss it, and with it the
      // session the sharing routes require.
      final server = ScriptedServer()
        ..json('GET', '/api/households/h1/members/me/excluded-games', {
          'excludedGames': <Object>[],
        });
      container.get<Dio>().httpClientAdapter = server;

      await container
          .get<CollectionSharingRemoteDataSource>()
          .fetchExcludedGames(
            'h1',
          );

      expect(
        server.requestsTo(
          'GET',
          '/api/households/h1/members/me/excluded-games',
        ),
        hasLength(1),
      );
    });

    test('registers beside the household member remote, not instead of it', () {
      expect(container.isRegistered<HouseholdMemberRemoteDataSource>(), isTrue);
      expect(container.isRegistered<HouseholdRemoteDataSource>(), isTrue);
    });
  });
}
