import 'dart:async';

import 'package:di/di.dart' show DependencyContainerImpl;
import 'package:interfaces/orchestration.dart';

/// A [DependencyContainer] that remembers the type each registration was
/// made under, and is otherwise the real one.
///
/// A container can say whether a type is registered, but not which types
/// are. A suite that compares what two scopes hold needs the list.
class RecordingContainer implements DependencyContainer {
  final DependencyContainerImpl _inner = DependencyContainerImpl();

  /// The type of each registration, in the order made.
  final List<Type> registered = [];

  @override
  T get<T extends Object>() => _inner.get<T>();

  @override
  bool isRegistered<T extends Object>() => _inner.isRegistered<T>();

  @override
  void registerSingleton<T extends Object>(
    T instance, {
    FutureOr<void> Function(T instance)? dispose,
  }) {
    _inner.registerSingleton<T>(instance, dispose: dispose);
    registered.add(T);
  }

  @override
  void registerLazySingleton<T extends Object>(
    T Function() factory, {
    FutureOr<void> Function(T instance)? dispose,
  }) {
    _inner.registerLazySingleton<T>(factory, dispose: dispose);
    registered.add(T);
  }

  @override
  void registerFactory<T extends Object>(T Function() factory) {
    _inner.registerFactory<T>(factory);
    registered.add(T);
  }

  @override
  Future<void> dispose() => _inner.dispose();
}
