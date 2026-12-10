import 'dart:async';

import 'package:di/di.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/orchestration.dart';

/// Probe registered into a scope so tests can observe disposal.
class Probe {
  Probe(this.name);
  final String name;
  bool disposed = false;
}

/// Container whose `dispose()` throws after tearing itself down — stands in
/// for a service whose `dispose:` callback misbehaves.
class ThrowingDisposeContainer implements DependencyContainer {
  ThrowingDisposeContainer(this._inner);

  final DependencyContainer _inner;
  int disposeCalls = 0;

  @override
  T get<T extends Object>() => _inner.get<T>();

  @override
  bool isRegistered<T extends Object>() => _inner.isRegistered<T>();

  @override
  void registerSingleton<T extends Object>(
    T instance, {
    void Function(T instance)? dispose,
  }) => _inner.registerSingleton<T>(instance, dispose: dispose);

  @override
  void registerLazySingleton<T extends Object>(
    T Function() factory, {
    void Function(T instance)? dispose,
  }) => _inner.registerLazySingleton<T>(factory, dispose: dispose);

  @override
  void registerFactory<T extends Object>(T Function() factory) =>
      _inner.registerFactory<T>(factory);

  @override
  Future<void> dispose() async {
    disposeCalls++;
    await _inner.dispose();
    throw StateError('dispose callback blew up');
  }
}

void main() {
  group('UserScopeHost', () {
    late DependencyContainer parent;
    late UserScopeHost host;

    setUp(() {
      parent = DependencyContainerImpl();
      host = UserScopeHost(parent: () => parent);
    });

    test('starts with no active scope', () {
      expect(host.isActive, isFalse);
      expect(host.maybeGet<Probe>(), isNull);
    });

    test('open hands install a view that writes to the child scope', () async {
      final base = Probe('base');
      parent.registerSingleton<Probe>(base);

      late DependencyContainer view;
      await host.open((v) async {
        view = v;
        v.registerSingleton<int>(7);
      });

      expect(host.isActive, isTrue);
      // The registration landed in the child, not the parent.
      expect(host.scopeHasRegistration<int>(), isTrue);
      expect(parent.isRegistered<int>(), isFalse);
      // Resolution through the view falls through to the parent.
      expect(view.get<Probe>(), same(base));
      expect(view.get<int>(), 7);
      expect(view.isRegistered<Probe>(), isTrue);
    });

    test('the typed lookups read the child only, never the parent', () async {
      // The host's read half answers "is this in the *user* scope", which is
      // what makes an owner facade's child-first fall-through correct: the
      // facade asks here, and consults its own parent itself. A lookup that
      // fell through would make the facade's `??` unreachable and hide a
      // parent registration behind a scope that does not hold one.
      final base = Probe('base');
      parent.registerSingleton<Probe>(base);

      await host.open((v) async => v.registerSingleton<int>(7));

      expect(host.maybeGet<int>(), 7);
      expect(host.scopeHasRegistration<int>(), isTrue);
      expect(host.maybeGet<Probe>(), isNull, reason: 'parent-only');
      expect(host.scopeHasRegistration<Probe>(), isFalse);
    });

    test('the typed lookups answer for a closed scope, not throw', () async {
      await host.open((v) async => v.registerSingleton<int>(7));
      await host.close();

      expect(host.maybeGet<int>(), isNull);
      expect(host.scopeHasRegistration<int>(), isFalse);
    });

    test('the view resolves the parent at call time, not at open', () async {
      late DependencyContainer view;
      await host.open((v) async => view = v);

      final replacement = DependencyContainerImpl()
        ..registerSingleton<String>('swapped');
      parent = replacement;

      expect(view.get<String>(), 'swapped');
      expect(view.isRegistered<String>(), isTrue);
    });

    test('a child registration shadows the parent', () async {
      parent.registerSingleton<String>('parent');
      late DependencyContainer view;
      await host.open((v) async {
        view = v;
        v.registerSingleton<String>('child');
      });

      expect(view.get<String>(), 'child');
    });

    test('installers see what earlier installers registered', () async {
      // Two genuinely separate installers run in order through one view:
      // the second resolves what the first registered, alongside a
      // parent-lifetime service, through the same handle.
      parent.registerSingleton<String>('parent-service');
      final order = <String>[];

      Future<void> first(DependencyContainer c) async {
        order.add('first');
        c.registerSingleton<int>(1);
      }

      Future<void> second(DependencyContainer c) async {
        order.add('second');
        // Registered by `first`, into the child.
        expect(c.get<int>(), 1);
        // Resolved by falling through to the parent.
        expect(c.get<String>(), 'parent-service');
        c.registerSingleton<double>(c.get<int>() + 0.5);
      }

      await host.open((v) async {
        for (final installer in [first, second]) {
          await installer(v);
        }
      });

      expect(order, ['first', 'second']);
      expect(host.maybeGet<double>(), 1.5);
    });

    test('the child attaches before the installer is invoked', () async {
      // `open` is async, but a Dart async body runs synchronously up to its
      // first `await` — so the child is attached before `install` is even
      // called, and stays observable while it runs. Native's `get<T>()`
      // fall-through is not on the serialized scope-op chain, so a
      // resolution racing an in-flight activation depends on this: it must
      // see the child being installed, not fall through to the parent.
      bool? activeInsideInstaller;
      final gate = Completer<void>();

      final pending = host.open((_) {
        activeInsideInstaller = host.isActive;
        return gate.future;
      });

      // Observed from outside, with the installer still in flight.
      expect(host.isActive, isTrue);

      gate.complete();
      await pending;

      expect(activeInsideInstaller, isTrue);
    });

    test('the view refuses disposal — the host owns the lifecycle', () async {
      late DependencyContainer view;
      await host.open((v) async => view = v);

      expect(view.dispose, throwsUnsupportedError);
      expect(host.isActive, isTrue);
    });

    test('open throws when a scope is already active', () async {
      await host.open((_) async {});

      await expectLater(host.open((_) async {}), throwsStateError);
      // The pre-existing scope survives the rejected call.
      expect(host.isActive, isTrue);
    });

    test('close disposes the child and detaches it', () async {
      final probe = Probe('user');
      await host.open((v) async {
        v.registerSingleton<Probe>(probe, dispose: (p) => p.disposed = true);
      });

      await host.close();

      expect(probe.disposed, isTrue);
      expect(host.isActive, isFalse);
      expect(host.maybeGet<Probe>(), isNull);
    });

    test('close is a no-op when no scope is active', () async {
      await host.close();
      await host.close();
      expect(host.isActive, isFalse);
    });

    test('close leaves the parent scope untouched', () async {
      final base = Probe('base');
      parent.registerSingleton<Probe>(base, dispose: (p) => p.disposed = true);
      await host.open((v) async => v.registerSingleton<int>(1));

      await host.close();

      expect(base.disposed, isFalse);
      expect(parent.get<Probe>(), same(base));
    });

    test('a captured view falls through to the parent while the user scope '
        'is disposing', () async {
      final base = Probe('base');
      parent.registerSingleton<Probe>(base);
      final release = Completer<void>();
      late DependencyContainer capturedView;
      await host.open((v) async {
        capturedView = v;
        // A user-scope override of the parent's Probe, registered before
        // the slow one so it is still registered while that one disposes.
        v
          ..registerSingleton<Probe>(Probe('user'))
          ..registerSingleton<int>(1, dispose: (_) => release.future);
      });

      final closing = host.close();

      // In-flight work holding the view past sign-out degrades to the
      // per-server scope instead of throwing (#218).
      expect(capturedView.get<Probe>(), same(base));

      release.complete();
      await closing;
    });

    test('a failing install discards the partial scope and rethrows', () async {
      final base = Probe('base');
      parent.registerSingleton<Probe>(base, dispose: (p) => p.disposed = true);
      final partial = Probe('partial');

      await expectLater(
        host.open((v) async {
          v.registerSingleton<Probe>(
            partial,
            dispose: (p) => p.disposed = true,
          );
          throw StateError('installer failed');
        }),
        throwsStateError,
      );

      expect(partial.disposed, isTrue, reason: 'partial scope discarded');
      expect(base.disposed, isFalse, reason: 'parent scope untouched');
      expect(host.isActive, isFalse);
    });

    test('a retry after a failed install starts from a clean scope', () async {
      await expectLater(
        host.open((v) async {
          v.registerSingleton<int>(1);
          throw StateError('installer failed');
        }),
        throwsStateError,
      );

      await host.open((v) async => v.registerSingleton<int>(2));

      expect(host.maybeGet<int>(), 2);
    });

    test(
      'a throwing teardown cannot mask the original install error',
      () async {
        final throwing = <ThrowingDisposeContainer>[];
        final host = UserScopeHost(
          parent: () => parent,
          childFactory: () {
            final c = ThrowingDisposeContainer(DependencyContainerImpl());
            throwing.add(c);
            return c;
          },
        );

        await expectLater(
          host.open((_) async => throw ArgumentError('installer failed')),
          throwsArgumentError,
        );

        expect(throwing.single.disposeCalls, 1);
        expect(host.isActive, isFalse);
      },
    );

    test('a scope can be reopened after close', () async {
      await host.open((v) async => v.registerSingleton<int>(1));
      await host.close();
      await host.open((v) async => v.registerSingleton<int>(2));

      expect(host.maybeGet<int>(), 2);
    });

    test(
      'hosts a user scope over a plain container — no ServerContext in sight',
      () async {
        // The #289 acceptance: the primitive is reachable from a composition
        // root that is not ServerContextImpl. This is the shape web's holder
        // takes over its single origin-scoped container (#137).
        final origin = DependencyContainerImpl()
          ..registerSingleton<String>('origin-service');
        final webHost = UserScopeHost(parent: () => origin);
        final perUser = Probe('web-user');

        await webHost.open((v) async {
          expect(v.get<String>(), 'origin-service');
          v.registerSingleton<Probe>(
            perUser,
            dispose: (p) => p.disposed = true,
          );
        });

        expect(webHost.maybeGet<Probe>(), same(perUser));

        await webHost.close();

        expect(perUser.disposed, isTrue);
        expect(origin.get<String>(), 'origin-service');
      },
    );
  });

  group('session lease', () {
    late UserScopeHost host;
    final parent = DependencyContainerImpl();

    setUp(() {
      host = UserScopeHost(parent: () => parent);
    });

    test('an open scope holds a live lease', () async {
      await host.open((_) async {});

      expect(host.maybeGet<SessionLease>()!.isLive, isTrue);
    });

    test('closing the scope ends its lease', () async {
      await host.open((_) async {});
      final lease = host.maybeGet<SessionLease>()!;

      await host.close();

      expect(lease.isLive, isFalse);
    });

    test('endLease ends the lease and leaves the scope open', () async {
      await host.open((_) async {});
      final lease = host.maybeGet<SessionLease>()!;

      host.endLease();

      expect(lease.isLive, isFalse);
      expect(host.isActive, isTrue);
      expect(host.maybeGet<SessionLease>(), same(lease));
    });

    test('the lease says when it ends, once, by closing or by endLease '
        '(#413)', () async {
      await host.open((_) async {});
      final lease = host.maybeGet<SessionLease>()!;
      var ended = 0;
      unawaited(lease.ended.then((_) => ended++));
      await pumpEventQueue();
      expect(ended, 0);

      host.endLease();
      await host.close();
      await pumpEventQueue();

      expect(ended, 1);
    });

    test('endLease with no scope open does nothing', () {
      expect(host.endLease, returnsNormally);
    });

    test(
      'the next scope gets a new lease, and the old one stays ended',
      () async {
        await host.open((_) async {});
        final a = host.maybeGet<SessionLease>()!;
        await host.close();
        await host.open((_) async {});
        final b = host.maybeGet<SessionLease>()!;

        expect(identical(a, b), isFalse);
        expect(a.isLive, isFalse);
        expect(b.isLive, isTrue);
      },
    );

    test('a failed install ends the lease it was given', () async {
      late SessionLease lease;

      await expectLater(
        host.open((view) async {
          lease = view.get<SessionLease>();
          throw StateError('install failed');
        }),
        throwsStateError,
      );

      expect(lease.isLive, isFalse);
    });

    test(
      'the lease has ended before anything else in the scope is disposed',
      () async {
        bool? liveWhenDisposed;

        await host.open((view) async {
          final lease = view.get<SessionLease>();
          view.registerSingleton<Probe>(
            Probe('service'),
            dispose: (_) => liveWhenDisposed = lease.isLive,
          );
        });

        await host.close();

        expect(liveWhenDisposed, isFalse);
      },
    );
  });
}
