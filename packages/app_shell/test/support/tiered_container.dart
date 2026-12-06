import 'dart:async';

import 'package:di/di.dart' show UserScopeHost;
import 'package:interfaces/orchestration.dart';

/// A server's container with a user tier over it, as native's context has:
/// what a session registers resolves first, and goes when the session ends.
/// Registrations made here land in [_base], the server's own tier.
///
/// The user tier is a real [UserScopeHost], so each session it opens holds
/// the real `SessionLease`, which ends as the session does.
class TieredContainer implements DependencyContainer {
  TieredContainer(this._base, this._host);

  final DependencyContainer _base;
  final UserScopeHost _host;

  @override
  T get<T extends Object>() => _host.maybeGet<T>() ?? _base.get<T>();

  @override
  bool isRegistered<T extends Object>() =>
      _host.scopeHasRegistration<T>() || _base.isRegistered<T>();

  @override
  void registerSingleton<T extends Object>(
    T instance, {
    FutureOr<void> Function(T instance)? dispose,
  }) => _base.registerSingleton<T>(instance, dispose: dispose);

  @override
  void registerLazySingleton<T extends Object>(
    T Function() factory, {
    FutureOr<void> Function(T instance)? dispose,
  }) => _base.registerLazySingleton<T>(factory, dispose: dispose);

  @override
  void registerFactory<T extends Object>(T Function() factory) =>
      _base.registerFactory<T>(factory);

  @override
  Future<void> dispose() => _base.dispose();
}
