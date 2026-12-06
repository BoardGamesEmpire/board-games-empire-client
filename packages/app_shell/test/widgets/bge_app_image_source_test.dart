import 'dart:async';
import 'dart:typed_data';

import 'package:app_shell/app_shell.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:di/di.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart' show AuthRepository;
import 'package:mocktail/mocktail.dart';
import 'package:ui/ui.dart' show BgeImageLoader, BgeImageSource;

import '../support/active_server_fakes.dart';
import '../support/no_later_recoveries.dart';

/// The shell's [BgeImageSource] (#449): every image below the app, a root
/// pop-up's included, resolves through the active session's
/// [BgeImageLoader], and through the network when the session has none.
class _MockAppBootstrapCubit extends MockCubit<AppBootstrapState>
    with NoLaterRecoveries
    implements AppBootstrapCubit {}

/// Hands out one provider for every address, and records each one asked for.
class _FakeImageLoader implements BgeImageLoader {
  final ImageProvider<Object> provider = MemoryImage(Uint8List(1));
  final List<String> urls = [];

  @override
  ImageProvider<Object> load(String url) {
    urls.add(url);
    return provider;
  }
}

/// A server's container that can be marked disposed: from then on every
/// lookup throws, as the native context's container does.
class _DisposableContainer extends DependencyContainerImpl {
  bool disposed = false;

  void _check() {
    if (disposed) throw StateError('DependencyContainer has been disposed');
  }

  @override
  bool isRegistered<T extends Object>() {
    _check();
    return super.isRegistered<T>();
  }

  @override
  T get<T extends Object>() {
    _check();
    return super.get<T>();
  }
}

/// Reports what [BgeImageSource.of] gives it for [_url].
class _Probe extends StatelessWidget {
  const _Probe(this.onResolved);

  final void Function(ImageProvider<Object> provider) onResolved;

  @override
  Widget build(BuildContext context) {
    onResolved(BgeImageSource.of(context, _url));
    return const SizedBox.shrink();
  }
}

const _url = 'https://covers.example.com/games/1.jpg';

void main() {
  late _MockAppBootstrapCubit cubit;
  late ActiveServer active;

  setUp(() {
    cubit = _MockAppBootstrapCubit();
    whenListen(
      cubit,
      const Stream<AppBootstrapState>.empty(),
      initialState: const AppBootstrapNeedsAuth(),
    );
    when(() => cubit.orchestrator).thenReturn(null);
    active = buildActiveServer(FakeAuthRepository());
    when(() => cubit.activeServerScope)
        .thenReturn(FakeActiveServerScope(active));
  });

  Future<void> pumpApp(WidgetTester tester) async {
    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await tester.pumpAndSettle();
  }

  /// The router's Navigator, the root one.
  NavigatorState rootNavigator(WidgetTester tester) =>
      tester.state<NavigatorState>(find.byType(Navigator).first);

  /// What a probe on a route pushed over the current screen resolves.
  Future<ImageProvider<Object>?> resolvedOnPushedRoute(
    WidgetTester tester,
  ) async {
    ImageProvider<Object>? resolved;
    rootNavigator(tester).push(
      MaterialPageRoute<void>(
        builder: (_) => _Probe((provider) => resolved = provider),
      ),
    );
    await tester.pumpAndSettle();
    return resolved;
  }

  testWidgets("resolves through the active session's loader", (tester) async {
    final loader = _FakeImageLoader();
    active.container.registerSingleton<BgeImageLoader>(loader);
    await pumpApp(tester);

    final resolved = await resolvedOnPushedRoute(tester);

    expect(resolved, same(loader.provider));
    expect(loader.urls, contains(_url));
  });

  testWidgets('falls back to the network image with no loader', (
    tester,
  ) async {
    await pumpApp(tester);

    final resolved = await resolvedOnPushedRoute(tester);

    expect(
      resolved,
      isA<NetworkImage>().having((image) => image.url, 'url', _url),
    );
  });

  testWidgets("a root pop-up resolves through the session's loader", (
    tester,
  ) async {
    final loader = _FakeImageLoader();
    active.container.registerSingleton<BgeImageLoader>(loader);
    await pumpApp(tester);

    ImageProvider<Object>? resolved;
    unawaited(
      showDialog<void>(
        context: rootNavigator(tester).context,
        builder: (_) => _Probe((provider) => resolved = provider),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(_Probe), findsOneWidget);
    expect(resolved, same(loader.provider));
  });

  testWidgets('keeps one resolver across rebuilds, so images below are not '
      'told to resolve again', (tester) async {
    await pumpApp(tester);
    final before = tester
        .widget<BgeImageSource>(find.byType(BgeImageSource))
        .resolve;

    // A new widget for the same state: the app's builder runs again.
    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await tester.pumpAndSettle();

    final after = tester
        .widget<BgeImageSource>(find.byType(BgeImageSource))
        .resolve;
    expect(after, equals(before));
  });

  group('reads the active session at every resolve', () {
    late SwitchableActiveServerScope scope;

    setUp(() {
      scope = SwitchableActiveServerScope(active);
      when(() => cubit.activeServerScope).thenReturn(scope);
    });

    testWidgets('a user switch on one server resolves through the next '
        "user's loader", (tester) async {
      await pumpApp(tester);
      // Registered after the first build, so a loader captured while the
      // app was built would be missed.
      final first = _FakeImageLoader();
      active.container.registerSingleton<BgeImageLoader>(first);
      expect(await resolvedOnPushedRoute(tester), same(first.provider));

      // The next user on the same server: a session whose cache, and so
      // whose loader, is their own.
      final second = _FakeImageLoader();
      scope.switchTo(
        buildActiveServer(FakeAuthRepository())
          ..container.registerSingleton<BgeImageLoader>(second),
      );
      await tester.pumpAndSettle();

      expect(await resolvedOnPushedRoute(tester), same(second.provider));
      expect(first.urls, hasLength(1));
    });

    testWidgets('a session with no loader, or none at all, falls back to the '
        'network image', (tester) async {
      active.container.registerSingleton<BgeImageLoader>(_FakeImageLoader());
      await pumpApp(tester);
      expect(await resolvedOnPushedRoute(tester), isNot(isA<NetworkImage>()));

      scope.switchTo(buildActiveServer(FakeAuthRepository()));
      await tester.pumpAndSettle();
      expect(
        await resolvedOnPushedRoute(tester),
        isA<NetworkImage>().having((image) => image.url, 'url', _url),
      );

      scope.switchTo(null);
      await tester.pumpAndSettle();
      expect(
        await resolvedOnPushedRoute(tester),
        isA<NetworkImage>().having((image) => image.url, 'url', _url),
      );
    });

    testWidgets('a session whose container is disposed falls back to the '
        'network image, and nothing throws', (tester) async {
      final container = _DisposableContainer()
        ..registerSingleton<AuthRepository>(FakeAuthRepository())
        ..registerSingleton<BgeImageLoader>(_FakeImageLoader());
      scope.switchTo(
        ActiveServer(
          serverId: active.serverId,
          displayName: active.displayName,
          identity: active.identity,
          container: container,
        ),
      );
      await pumpApp(tester);

      // The orchestrator disposes contexts while one is still the active
      // server: a cover built in that window must not throw during build.
      container.disposed = true;

      expect(
        await resolvedOnPushedRoute(tester),
        isA<NetworkImage>().having((image) => image.url, 'url', _url),
      );
      expect(tester.takeException(), isNull);
    });
  });
}
