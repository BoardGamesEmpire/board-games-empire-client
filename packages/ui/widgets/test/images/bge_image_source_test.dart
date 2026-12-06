import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/ui.dart';

const _url = 'https://example.com/a.png';

/// Builds the probe and returns what [BgeImageSource.of] answers for [_url]
/// from where it stands.
Future<ImageProvider<Object>> _resolve(
  WidgetTester tester, {
  ImageProvider<Object>? Function(String url)? resolve,
}) async {
  late ImageProvider<Object> result;
  final probe = Builder(
    builder: (context) {
      result = BgeImageSource.of(context, _url);
      return const SizedBox();
    },
  );
  await tester.pumpWidget(
    resolve == null ? probe : BgeImageSource(resolve: resolve, child: probe),
  );
  return result;
}

void main() {
  group('BgeImageSource', () {
    testWidgets('with no scope, resolves the network image with the fallback '
        'web strategy', (tester) async {
      final provider = await _resolve(tester);

      expect(provider, isA<NetworkImage>());
      final network = provider as NetworkImage;
      expect(network.url, _url);
      expect(network.webHtmlElementStrategy, WebHtmlElementStrategy.fallback);
    });

    testWidgets("with a scope, resolves the scope's provider", (tester) async {
      final memory = MemoryImage(Uint8List(0));
      final provider = await _resolve(
        tester,
        resolve: (url) => url == _url ? memory : null,
      );

      expect(provider, same(memory));
    });

    testWidgets('a scope that answers null falls back to the network image', (
      tester,
    ) async {
      final provider = await _resolve(tester, resolve: (_) => null);

      expect(provider, isA<NetworkImage>());
      expect((provider as NetworkImage).url, _url);
    });

    group('rebuilding dependents', () {
      final first = MemoryImage(Uint8List(1));
      final second = MemoryImage(Uint8List(2));
      var builds = 0;
      late ImageProvider<Object> result;
      // One instance for every pump, so a rebuild can only come from the
      // dependency on the scope, not from a new widget.
      final probe = Builder(
        builder: (context) {
          builds++;
          result = BgeImageSource.of(context, _url);
          return const SizedBox();
        },
      );

      setUp(() => builds = 0);

      testWidgets('a scope with a new resolver notifies its dependents', (
        tester,
      ) async {
        await tester.pumpWidget(
          BgeImageSource(resolve: (_) => first, child: probe),
        );
        await tester.pumpWidget(
          BgeImageSource(resolve: (_) => second, child: probe),
        );

        expect(builds, 2);
        expect(result, same(second));
      });

      testWidgets('a scope with the same resolver does not', (tester) async {
        ImageProvider<Object>? resolve(String _) => first;

        await tester.pumpWidget(BgeImageSource(resolve: resolve, child: probe));
        await tester.pumpWidget(BgeImageSource(resolve: resolve, child: probe));

        expect(builds, 1);
        expect(result, same(first));
      });

      testWidgets('a scope whose source changes notifies its dependents, '
          'though its resolver is the same', (tester) async {
        var current = first;
        ImageProvider<Object>? resolve(String _) => current;

        await tester.pumpWidget(
          BgeImageSource(resolve: resolve, source: first, child: probe),
        );
        current = second;
        await tester.pumpWidget(
          BgeImageSource(resolve: resolve, source: second, child: probe),
        );

        expect(builds, 2);
        expect(result, same(second));
      });

      testWidgets('a scope with the same source and resolver does not', (
        tester,
      ) async {
        ImageProvider<Object>? resolve(String _) => first;

        await tester.pumpWidget(
          BgeImageSource(resolve: resolve, source: first, child: probe),
        );
        await tester.pumpWidget(
          BgeImageSource(resolve: resolve, source: first, child: probe),
        );

        expect(builds, 1);
      });
    });
  });
}
