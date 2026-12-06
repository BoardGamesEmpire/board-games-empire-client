import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:friends/friends.dart';
import 'package:interfaces/orchestration.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

import '../support/fake_friendship_remote.dart';

/// A container that holds singletons and disposes them through their
/// callbacks, and nothing else. A feature package may not depend on `di`, so
/// the real one is not here.
class _Container extends Fake implements DependencyContainer {
  final _instances = <Type, Object>{};
  final _disposers = <FutureOr<void> Function()>[];

  @override
  bool isRegistered<T extends Object>() => _instances.containsKey(T);

  @override
  T get<T extends Object>() =>
      _instances[T] as T? ?? (throw StateError('$T is not registered'));

  @override
  void registerSingleton<T extends Object>(
    T instance, {
    FutureOr<void> Function(T instance)? dispose,
  }) {
    _instances[T] = instance;
    if (dispose != null) _disposers.add(() => dispose(instance));
  }

  @override
  Future<void> dispose() async {
    for (final dispose in _disposers.reversed) {
      await dispose();
    }
    _disposers.clear();
    _instances.clear();
  }
}

const _server = ScopedServer(serverId: 'server-1', displayName: 'Server');

void main() {
  late _Container container;
  late FakeFriendshipRemote remote;

  setUp(() {
    container = _Container();
    remote = FakeFriendshipRemote();
  });

  tearDown(() => container.dispose());

  test('registers a store for the session, and reads nothing', () async {
    container.registerSingleton<FriendshipRemoteDataSource>(remote);

    await const FriendshipStoreInstaller().install(container, _server, me);

    final store = container.get<FriendshipStore>();
    expect(store.userId, me);
    expect(store.current, const FriendshipSnapshot());
    expect(remote.calls, isEmpty);
  });

  test('registers nothing without a friendship remote', () async {
    await const FriendshipStoreInstaller().install(container, _server, me);

    expect(container.isRegistered<FriendshipStore>(), isFalse);
  });

  test('disposing the container disposes the store', () async {
    container.registerSingleton<FriendshipRemoteDataSource>(remote);
    await const FriendshipStoreInstaller().install(container, _server, me);
    final store = container.get<FriendshipStore>();

    await container.dispose();

    await expectLater(store.changes, emitsDone);
    await store.refresh();
    expect(remote.calls, isEmpty);
  });
}
