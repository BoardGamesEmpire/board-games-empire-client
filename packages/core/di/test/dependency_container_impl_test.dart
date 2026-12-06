import 'dart:async';

import 'package:di/di.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/orchestration.dart';

class _FakeService {}

/// A BGE [Disposable] that counts its closes, and throws [error] from
/// [onDispose] when given one.
class _Closeable implements Disposable {
  _Closeable({this.error});

  final Error? error;
  int closes = 0;

  @override
  Future<void> onDispose() async {
    closes++;
    if (error case final error?) throw error;
  }
}

/// An interface that is not itself [Disposable].
abstract class _Port {}

/// A [_Port] whose instance is [Disposable], as `ConnectivityService` and
/// `ConnectivityPlusService` are.
class _CloseablePort extends _Closeable implements _Port {}

void main() {
  late DependencyContainerImpl container;

  setUp(() => container = DependencyContainerImpl());
  tearDown(() async => container.dispose());

  group('DependencyContainerImpl', () {
    group('registerSingleton / get', () {
      test('returns the same instance on every call', () {
        final instance = _FakeService();
        container.registerSingleton<_FakeService>(instance);

        expect(container.get<_FakeService>(), same(instance));
        expect(container.get<_FakeService>(), same(instance));
      });

      test('throws when type not registered', () {
        expect(() => container.get<_FakeService>(), throwsA(isA<Error>()));
      });
    });

    group('registerLazySingleton', () {
      test('calls factory only once', () {
        var callCount = 0;
        container
          ..registerLazySingleton<_FakeService>(() {
            callCount++;
            return _FakeService();
          })
          ..get<_FakeService>()
          ..get<_FakeService>();

        expect(callCount, 1);
      });

      test('returns same instance on subsequent calls', () {
        container.registerLazySingleton<_FakeService>(_FakeService.new);

        final a = container.get<_FakeService>();
        final b = container.get<_FakeService>();

        expect(a, same(b));
      });
    });

    group('registerFactory', () {
      test('returns a new instance on each call', () {
        container.registerFactory<_FakeService>(_FakeService.new);

        final a = container.get<_FakeService>();
        final b = container.get<_FakeService>();

        expect(a, isNot(same(b)));
      });
    });

    group('isRegistered', () {
      test('returns true after registration', () {
        container.registerSingleton<_FakeService>(_FakeService());
        expect(container.isRegistered<_FakeService>(), isTrue);
      });

      test('returns false for unregistered type', () {
        expect(container.isRegistered<_FakeService>(), isFalse);
      });
    });

    group('dispose', () {
      test('is idempotent — second call does not throw', () async {
        await container.dispose();
        await expectLater(container.dispose(), completes);
      });

      test('throws on get after disposal', () async {
        container.registerSingleton<_FakeService>(_FakeService());
        await container.dispose();

        expect(() => container.get<_FakeService>(), throwsStateError);
      });

      test('throws on register after disposal', () async {
        await container.dispose();

        expect(
          () => container.registerSingleton<_FakeService>(_FakeService()),
          throwsStateError,
        );
      });

      test('isRegistered is false from the moment dispose starts', () async {
        final release = Completer<void>();
        container.registerSingleton<_FakeService>(
          _FakeService(),
          dispose: (_) => release.future,
        );

        final disposing = container.dispose();

        // GetIt keeps every registration until the last dispose callback
        // returns; get already refuses, so isRegistered must agree.
        expect(container.isRegistered<_FakeService>(), isFalse);
        expect(() => container.get<_FakeService>(), throwsStateError);

        release.complete();
        await disposing;
      });
    });

    // #254: a registration that omits `dispose:` used to leak a Disposable's
    // resources silently. The container closes it instead, and an explicit
    // callback still replaces that.
    group('Disposable default', () {
      test('a Disposable singleton registered without a callback is closed on '
          'dispose', () async {
        final service = _Closeable();
        container.registerSingleton<_Closeable>(service);

        await container.dispose();

        expect(service.closes, 1);
      });

      test(
        'a resolved Disposable lazy singleton is closed on dispose',
        () async {
          container.registerLazySingleton<_Closeable>(_Closeable.new);
          final service = container.get<_Closeable>();

          await container.dispose();

          expect(service.closes, 1);
        },
      );

      test(
        'an unresolved lazy singleton is not constructed just to be closed',
        () async {
          var created = 0;
          container.registerLazySingleton<_Closeable>(() {
            created++;
            return _Closeable();
          });

          await container.dispose();

          expect(created, 0);
        },
      );

      test(
        'a lazy singleton registered by interface type is closed through its '
        'instance',
        () async {
          container.registerLazySingleton<_Port>(_CloseablePort.new);
          final service = container.get<_Port>() as _CloseablePort;

          await container.dispose();

          expect(service.closes, 1);
        },
      );

      test(
        'an explicit callback wins over the default, for a singleton',
        () async {
          final service = _Closeable();
          var callbacks = 0;
          container.registerSingleton<_Closeable>(
            service,
            dispose: (_) => callbacks++,
          );

          await container.dispose();

          expect(callbacks, 1);
          expect(service.closes, 0);
        },
      );

      test(
        'an explicit callback wins over the default, for a lazy singleton',
        () async {
          var callbacks = 0;
          container.registerLazySingleton<_Closeable>(
            _Closeable.new,
            dispose: (_) => callbacks++,
          );
          final service = container.get<_Closeable>();

          await container.dispose();

          expect(callbacks, 1);
          expect(service.closes, 0);
        },
      );

      test('a throwing onDispose surfaces from dispose', () async {
        final error = StateError('close failed');
        container.registerSingleton<_Closeable>(_Closeable(error: error));

        // The shared tearDown's second dispose returns early: the container
        // is marked disposed before the reset runs.
        await expectLater(container.dispose(), throwsA(same(error)));
      });

      test(
        'a non-Disposable singleton without a callback disposes quietly',
        () async {
          container.registerSingleton<_FakeService>(_FakeService());

          await expectLater(container.dispose(), completes);
        },
      );
    });

    group('isolation', () {
      test('two containers do not share registrations', () {
        final other = DependencyContainerImpl();
        container.registerSingleton<_FakeService>(_FakeService());

        expect(other.isRegistered<_FakeService>(), isFalse);

        unawaited(other.dispose());
      });
    });
  });
}
