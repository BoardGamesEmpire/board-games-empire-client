import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:bge_test_support/images.dart';
import 'package:bge_test_support/waits.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/repositories.dart';
import 'package:native_platform/src/images/cached_game_image.dart';
import 'package:native_platform/src/images/game_image_fetch.dart';
import 'package:native_platform/src/images/game_image_loader.dart';
import 'package:ui/ui.dart';

import '../support/game_image_fakes.dart';

const _url = 'https://images.example/covers/a.png';
const _userA = 'user-a';
const _userB = 'user-b';
const _lastModified = 'Wed, 21 Oct 2015 07:28:00 GMT';

/// When every stored image in these tests was last checked.
final DateTime _checkedAt = DateTime.utc(2026, 12, 5, 12);

/// A day on: nothing stored is due a re-check yet.
final DateTime _nextDay = _checkedAt.add(const Duration(days: 1));

/// Past the 30 days a stored image goes between checks.
final DateTime _dueDay = _checkedAt.add(const Duration(days: 31));

/// What the engine throws for bytes that aren't an image.
final Matcher _invalidImageData = isA<Exception>().having(
  (e) => '$e',
  'message',
  contains('Invalid image data'),
);

/// What the engine throws for an image whose header reads but whose first
/// frame doesn't decode.
final Matcher _noFrame = isA<Exception>().having(
  (e) => '$e',
  'message',
  contains('Codec failed to produce an image'),
);

/// [png] with its pixel data scrambled and its header intact: the engine
/// reads its size and makes a codec for it, and fails only when the codec
/// is asked for a frame.
Uint8List _scrambledPixels(Uint8List png) {
  final scrambled = Uint8List.fromList(png);
  final view = ByteData.sublistView(scrambled);
  // Past the 8-byte signature, each chunk is a length, a type, its data and
  // a CRC.
  var at = 8;
  while (at + 8 <= scrambled.length) {
    final length = view.getUint32(at);
    final type = ascii.decode(scrambled.sublist(at + 4, at + 8));
    if (type == 'IDAT') {
      // Past the two-byte zlib header, so the stream starts and then breaks.
      for (var i = at + 8 + 2; i < at + 8 + length; i++) {
        scrambled[i] ^= 0xA5;
      }
      return scrambled;
    }
    at += 12 + length;
  }
  throw StateError('the PNG has no IDAT chunk');
}

/// A 1×1 GIF of two frames, a tenth of a second each: red, then blue.
final Uint8List _redThenBlueGif = Uint8List.fromList([
  ...ascii.encode('GIF89a'),
  // 1×1, a global table of two colours, no background, square pixels.
  1, 0, 1, 0, 0x80, 0, 0,
  255, 0, 0, // 0: red
  0, 0, 255, // 1: blue
  // Loops forever.
  0x21, 0xFF, 11, ...ascii.encode('NETSCAPE2.0'), 3, 1, 0, 0, 0,
  // Colour 0, then colour 1.
  for (final lzw in [0x44, 0x4C]) ...[
    // Shown for 10 hundredths of a second.
    0x21, 0xF9, 4, 0, 10, 0, 0, 0,
    // The whole screen, no local table.
    0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0,
    // LZW at two bits: clear, the frame's colour, end.
    2, 2, lzw, 0x01, 0,
  ],
  0x3B,
]);

/// A 200 that isn't an image: what a captive portal answers.
final Uint8List _notAnImage = utf8.encode(
  '<html><body>Sign in to Wi-Fi</body></html>',
);

/// What became of one load: the size the image drew at, or the error its
/// listener heard.
typedef _Loaded = ({Size? size, Object? error});

/// A PNG too large to store. Noise doesn't compress, so it encodes to about
/// the three bytes a pixel it holds.
Future<Uint8List> _noisePng(int side) async {
  final random = Random(449);
  final pixels = Uint8List(side * side * 4);
  for (var i = 0; i < pixels.length; i++) {
    pixels[i] = i % 4 == 3 ? 255 : random.nextInt(256);
  }
  final decoded = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    pixels,
    side,
    side,
    ui.PixelFormat.rgba8888,
    decoded.complete,
  );
  final image = await decoded.future;
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

/// Contract pinned (#449):
///
/// - **Stored first.** A stored image draws with no request. Only a miss
///   fetches, and what it fetched is stored once it has decoded.
/// - **Re-checked behind the draw.** A stored image whose last check is too
///   old draws at once and, when online, asks the host, with its
///   validators, whether it changed: a 304 moves the check, a 200 replaces
///   the bytes. Offline it stays due.
/// - **Nothing that isn't an image is stored**, on a miss or a re-check, and
///   nothing over the cap.
/// - **The image outlives its cache.** A read that throws is a miss; a write
///   or a re-check that throws is reported and the image still draws.
///   Nothing escapes as an uncaught error: the app shows a crash prompt for
///   each one.
/// - **One user's image is not another's**, in storage or in Flutter's
///   in-memory image cache: the key carries the user.
void main() {
  late FakeGameImageCache cache;
  late ScriptedGameImageFetch fetch;

  /// What `onBackgroundError` heard.
  late List<Object> reported;

  /// Every error that reached `FlutterError.onError` or a zone's uncaught
  /// error handler during a [load].
  late List<Object> escaped;

  /// The clock the provider reads, and the fake cache stamps with.
  late DateTime now;

  setUp(() {
    now = _nextDay;
    cache = FakeGameImageCache(now: () => now);
    fetch = ScriptedGameImageFetch();
    reported = [];
    escaped = [];
    imageCache
      ..clear()
      ..clearLiveImages();
  });

  tearDown(() {
    imageCache
      ..clear()
      ..clearLiveImages();
  });

  CachedGameImage provider({
    String userId = _userA,
    FakeGameImageCache? over,
    void Function(Object error, StackTrace stackTrace)? onBackgroundError,
    bool Function() isOnline = CachedGameImage.alwaysOnline,
  }) => CachedGameImage(
    _url,
    userId: userId,
    cache: over ?? cache,
    fetch: fetch.call,
    now: () => now,
    isOnline: isOnline,
    onBackgroundError: onBackgroundError ?? (error, _) => reported.add(error),
  );

  StoredGameImage storedImage(
    Uint8List bytes, {
    String? etag,
    String? lastModified,
    Duration? maxAge,
  }) => StoredGameImage(
    bytes: bytes,
    checkedAt: _checkedAt,
    etag: etag,
    lastModified: lastModified,
    maxAge: maxAge,
  );

  /// Resolves [image] in real time, as an `Image` would, and waits for it to
  /// draw or fail. Then runs [then], for what the provider does behind the
  /// draw, and lets the event queue drain so that anything still to go wrong
  /// has.
  ///
  /// The whole of it runs in a zone that catches uncaught errors, and with
  /// `FlutterError.onError` caught too: both land in [escaped].
  Future<_Loaded> load(
    WidgetTester tester,
    ImageProvider<Object> image, {
    Future<void> Function()? then,
  }) async {
    final onError = FlutterError.onError;
    FlutterError.onError = (details) => escaped.add(details.exception);
    // A failure of this helper, or of an `expect` in [then]: thrown from
    // here once the zone is left, so it fails the test as itself and isn't
    // one more caught error.
    (Object, StackTrace)? failure;
    try {
      final loaded = await tester.runAsync(() {
        final result = Completer<_Loaded?>();
        unawaited(
          runZonedGuarded(() async {
            try {
              final drawn = Completer<_Loaded>();
              final stream = image.resolve(ImageConfiguration.empty);
              final listener = ImageStreamListener(
                (info, _) {
                  final size = Size(
                    info.image.width.toDouble(),
                    info.image.height.toDouble(),
                  );
                  info.dispose();
                  if (!drawn.isCompleted) {
                    drawn.complete((size: size, error: null));
                  }
                },
                onError: (error, _) {
                  if (!drawn.isCompleted) {
                    drawn.complete((size: null, error: error));
                  }
                },
              );
              stream.addListener(listener);
              // Bounded, so a draw that waits on something it shouldn't
              // fails here and not at the runner's limit.
              final outcome = await drawn.future.timeout(
                const Duration(seconds: 5),
                onTimeout: () => fail('the image neither drew nor failed'),
              );
              stream.removeListener(listener);
              await then?.call();
              await Future<void>.delayed(const Duration(milliseconds: 20));
              result.complete(outcome);
            } on Object catch (error, stackTrace) {
              failure = (error, stackTrace);
              result.complete(null);
            }
          }, (error, _) => escaped.add(error)),
        );
        return result.future;
      });
      if (failure case (final error, final stackTrace)) {
        Error.throwWithStackTrace(error, stackTrace);
      }
      return loaded!;
    } finally {
      FlutterError.onError = onError;
    }
  }

  /// Waits for something the provider does behind the draw.
  Future<void> until(bool Function() condition, String what) => pollUntil(
    condition,
    describe: () =>
        'never $what. cache: ${cache.calls}, fetches: ${fetch.calls.length}, '
        'reported: $reported',
    timeout: const Duration(seconds: 5),
  );

  Future<Uint8List> png(WidgetTester tester, int width, int height) async =>
      (await tester.runAsync(() => solidPng(width, height)))!;

  group('a miss', () {
    testWidgets('a miss fetches, draws and stores', (tester) async {
      final image = await png(tester, 1, 1);
      fetch.answer(
        GameImageResponse.fresh(
          image,
          etag: '"v1"',
          lastModified: _lastModified,
          maxAge: const Duration(days: 60),
        ),
      );

      final loaded = await load(tester, provider());

      expect(loaded, (size: const Size(1, 1), error: null));
      // Asked plainly: there is nothing stored for a validator to speak of.
      expect(fetch.calls, [
        (url: Uri.parse(_url), etag: null, lastModified: null),
      ]);
      expect(cache.calls, ['read', 'write']);
      expect(cache.writes, [
        (
          url: _url,
          bytes: image,
          etag: '"v1"',
          lastModified: _lastModified,
          maxAge: const Duration(days: 60),
        ),
      ]);
      expect(reported, isEmpty);
      expect(escaped, isEmpty);
    });

    testWidgets('an image over 1 MiB draws and is not stored', (tester) async {
      final large = (await tester.runAsync(() => _noisePng(640)))!;
      expect(large.length, greaterThan(GameImageCache.maxStoredBytes));
      fetch.answer(GameImageResponse.fresh(large));

      final loaded = await load(tester, provider());

      expect(loaded, (size: const Size(640, 640), error: null));
      // Not offered and refused: never offered.
      expect(cache.calls, ['read']);
      expect(reported, isEmpty);
      expect(escaped, isEmpty);
    });

    testWidgets("a body that doesn't decode is not stored", (tester) async {
      fetch.answer(GameImageResponse.fresh(_notAnImage, etag: '"portal"'));

      final loaded = await load(tester, provider());

      expect(loaded.size, isNull);
      expect(loaded.error, isNotNull);
      expect(cache.calls, ['read']);
      expect(cache.stored, isEmpty);
      expect(escaped, isEmpty);
    });

    testWidgets("a body whose header reads but whose pixels don't is not "
        'stored', (tester) async {
      final broken = _scrambledPixels(await png(tester, 1, 1));
      fetch.answer(GameImageResponse.fresh(broken, etag: '"broken"'));

      final loaded = await load(tester, provider());

      expect(loaded.size, isNull);
      expect(loaded.error, _noFrame);
      expect(cache.calls, ['read']);
      expect(cache.stored, isEmpty);
      expect(escaped, isEmpty);
    });

    testWidgets('a failed fetch is an image error', (tester) async {
      fetch.fail(const SocketException('Failed host lookup'));

      final loaded = await load(tester, provider());

      expect(loaded.size, isNull);
      expect(loaded.error, isA<SocketException>());
      expect(cache.calls, ['read']);
      // The widget's error builder has it; it is nobody else's news.
      expect(reported, isEmpty);
      expect(escaped, isEmpty);
    });

    testWidgets('a 304 with nothing stored is an image error', (tester) async {
      fetch.answer(const GameImageResponse.notModified(etag: '"v1"'));

      final loaded = await load(tester, provider());

      expect(
        loaded.error,
        isA<GameImageFetchException>().having(
          (e) => e.statusCode,
          'statusCode',
          HttpStatus.notModified,
        ),
      );
      expect(cache.calls, ['read']);
      expect(escaped, isEmpty);
    });

    testWidgets('a failed load is asked for again, not remembered', (
      tester,
    ) async {
      final image = await png(tester, 1, 1);
      fetch
        ..fail(const SocketException('Failed host lookup'))
        ..answer(GameImageResponse.fresh(image));

      final offline = await load(tester, provider());
      // No clearing of the in-memory image cache between the two.
      final online = await load(tester, provider());

      expect(offline.error, isA<SocketException>());
      expect(online, (size: const Size(1, 1), error: null));
      expect(fetch.calls, hasLength(2));
      expect(escaped, isEmpty);
    });
  });

  group('a hit', () {
    testWidgets('a hit draws without fetching', (tester) async {
      cache.stored[_url] = storedImage(
        await png(tester, 2, 1),
        etag: '"v1"',
        lastModified: _lastModified,
      );

      final loaded = await load(tester, provider());

      expect(loaded, (size: const Size(2, 1), error: null));
      expect(fetch.calls, isEmpty);
      expect(cache.calls, ['read']);
      expect(reported, isEmpty);
      expect(escaped, isEmpty);
    });

    testWidgets("a hit inside the host's longer max-age isn't re-checked", (
      tester,
    ) async {
      cache.stored[_url] = storedImage(
        await png(tester, 2, 1),
        maxAge: const Duration(days: 60),
      );
      now = _dueDay;

      final loaded = await load(tester, provider());

      expect(loaded, (size: const Size(2, 1), error: null));
      expect(fetch.calls, isEmpty);
      expect(cache.calls, ['read']);
    });

    testWidgets('a hit that is due draws, then re-checks with its '
        'validators', (tester) async {
      cache.stored[_url] = storedImage(
        await png(tester, 2, 1),
        etag: '"v1"',
        lastModified: _lastModified,
      );
      now = _dueDay;
      // The host takes its time: the draw mustn't wait for it.
      fetch.answer(const GameImageResponse.notModified(), held: true);

      final loaded = await load(
        tester,
        provider(),
        then: () async {
          // Drawn, with the re-check asked and still unanswered.
          expect(fetch.calls, [
            (url: Uri.parse(_url), etag: '"v1"', lastModified: _lastModified),
          ]);
          expect(cache.calls, ['read']);
          fetch.release();
          await until(() => cache.checks.isNotEmpty, 'recorded the check');
        },
      );

      expect(loaded, (size: const Size(2, 1), error: null));
      expect(fetch.calls, hasLength(1));
      expect(reported, isEmpty);
      expect(escaped, isEmpty);
    });

    testWidgets('a due image offline draws and does not re-check', (
      tester,
    ) async {
      cache.stored[_url] = storedImage(
        await png(tester, 2, 1),
        etag: '"v1"',
        lastModified: _lastModified,
      );
      now = _dueDay;

      final offline = await load(tester, provider(isOnline: () => false));

      expect(offline, (size: const Size(2, 1), error: null));
      expect(fetch.calls, isEmpty);
      expect(cache.calls, ['read']);
      expect(reported, isEmpty);
      expect(escaped, isEmpty);

      // Still due: the next load online re-checks it.
      imageCache
        ..clear()
        ..clearLiveImages();
      fetch.answer(const GameImageResponse.notModified());
      await load(
        tester,
        provider(),
        then: () => until(() => cache.checks.isNotEmpty, 'recorded the check'),
      );

      expect(fetch.calls, [
        (url: Uri.parse(_url), etag: '"v1"', lastModified: _lastModified),
      ]);
      expect(reported, isEmpty);
    });

    testWidgets('an isOnline that throws counts as online, and is reported', (
      tester,
    ) async {
      cache.stored[_url] = storedImage(await png(tester, 2, 1), etag: '"v1"');
      now = _dueDay;
      fetch.answer(const GameImageResponse.notModified());

      final loaded = await load(
        tester,
        provider(isOnline: () => throw StateError('connectivity is gone')),
        then: () => until(() => cache.checks.isNotEmpty, 'recorded the check'),
      );

      expect(loaded, (size: const Size(2, 1), error: null));
      expect(fetch.calls, hasLength(1));
      expect(reported, [isA<StateError>()]);
      expect(escaped, isEmpty);
    });

    testWidgets('stored bytes that no longer decode are fetched again', (
      tester,
    ) async {
      final image = await png(tester, 1, 1);
      cache.stored[_url] = storedImage(_notAnImage, etag: '"v1"');
      fetch.answer(GameImageResponse.fresh(image, etag: '"v2"'));

      final loaded = await load(tester, provider());

      expect(loaded, (size: const Size(1, 1), error: null));
      // Asked plainly: a 304 would leave the bytes that don't decode.
      expect(fetch.calls, [
        (url: Uri.parse(_url), etag: null, lastModified: null),
      ]);
      expect(cache.stored[_url]!.bytes, image);
      expect(cache.stored[_url]!.etag, '"v2"');
      // Reported, so that a cache holding bad bytes leaves a trace.
      expect(reported, [_invalidImageData]);
      expect(escaped, isEmpty);
    });

    testWidgets("stored bytes whose pixels don't decode are fetched again", (
      tester,
    ) async {
      final image = await png(tester, 1, 1);
      cache.stored[_url] = storedImage(
        _scrambledPixels(await png(tester, 2, 1)),
        etag: '"v1"',
      );
      fetch.answer(GameImageResponse.fresh(image, etag: '"v2"'));

      final loaded = await load(tester, provider());

      expect(loaded, (size: const Size(1, 1), error: null));
      expect(fetch.calls, [
        (url: Uri.parse(_url), etag: null, lastModified: null),
      ]);
      expect(cache.stored[_url]!.bytes, image);
      expect(cache.stored[_url]!.etag, '"v2"');
      expect(reported, [_noFrame]);
      expect(escaped, isEmpty);
    });

    // The first frame is decoded to check the bytes; it must still be the
    // first drawn, and the second must follow it.
    for (final stored in [false, true]) {
      testWidgets('an animation ${stored ? 'from the device' : 'fetched'} '
          'starts at its first frame and goes on to its second', (
        tester,
      ) async {
        if (stored) {
          cache.stored[_url] = storedImage(_redThenBlueGif);
        } else {
          fetch.answer(GameImageResponse.fresh(_redThenBlueGif));
        }

        final frames = <ui.Image>[];
        final stream = provider().resolve(ImageConfiguration.empty);
        final listener = ImageStreamListener(
          (info, _) => frames.add(info.image.clone()),
        );
        stream.addListener(listener);
        // The decode runs in real time, and the next frame is asked for at
        // a frame of the app's, a tenth of a second on.
        for (var i = 0; i < 100 && frames.length < 2; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        stream.removeListener(listener);
        final colors = (await tester.runAsync(
          () => Future.wait([
            for (final frame in frames.take(2))
              frame.toByteData().then((pixel) => pixel!.getUint32(0)),
          ]),
        ))!;
        for (final frame in frames) {
          frame.dispose();
        }

        // RGBA, read big-endian.
        expect(colors, [0xFF0000FF, 0x0000FFFF]);
        expect(reported, isEmpty);
      });
    }
  });

  group('a re-check', () {
    late Uint8List old;

    /// Stores a due image and returns once [load] has drawn it and [then]
    /// has seen the re-check through.
    Future<_Loaded> loadDue(
      WidgetTester tester, {
      required Future<void> Function() then,
      CachedGameImage? through,
    }) async {
      old = await png(tester, 2, 1);
      cache.stored[_url] = storedImage(
        old,
        etag: '"v1"',
        lastModified: _lastModified,
        maxAge: const Duration(days: 7),
      );
      now = _dueDay;
      return load(tester, through ?? provider(), then: then);
    }

    testWidgets('a 304 re-check records the check only', (tester) async {
      fetch.answer(
        const GameImageResponse.notModified(
          etag: '"v2"',
          maxAge: Duration(days: 90),
        ),
      );

      final loaded = await loadDue(
        tester,
        then: () => until(() => cache.checks.isNotEmpty, 'recorded the check'),
      );

      expect(loaded, (size: const Size(2, 1), error: null));
      // What the 304 carried, and null for what it didn't: the cache keeps
      // the stored value of anything null.
      expect(cache.checks, [
        (
          url: _url,
          etag: '"v2"',
          lastModified: null,
          maxAge: const Duration(days: 90),
        ),
      ]);
      expect(cache.calls, ['read', 'recordCheck']);
      expect(cache.stored[_url]!.bytes, old);
      expect(reported, isEmpty);
      expect(escaped, isEmpty);
    });

    testWidgets('a 200 re-check stores the new bytes', (tester) async {
      final replacement = await png(tester, 3, 1);
      fetch.answer(GameImageResponse.fresh(replacement, etag: '"v2"'));

      final loaded = await loadDue(
        tester,
        then: () => until(() => cache.writes.isNotEmpty, 'stored the image'),
      );

      // This draw is the stored copy's.
      expect(loaded, (size: const Size(2, 1), error: null));
      // A 200 replaces every validator, the ones it didn't send included.
      expect(cache.writes, [
        (
          url: _url,
          bytes: replacement,
          etag: '"v2"',
          lastModified: null,
          maxAge: null,
        ),
      ]);
      expect(cache.calls, ['read', 'write']);
      expect(reported, isEmpty);
      expect(escaped, isEmpty);

      // The replacement draws the next time the image loads from storage.
      imageCache
        ..clear()
        ..clearLiveImages();
      final next = await load(tester, provider());

      expect(next, (size: const Size(3, 1), error: null));
      expect(fetch.calls, hasLength(1));
    });

    /// Expects the stored image kept, with its own validators, and its
    /// check recorded with none of the answer's, so the next load from
    /// storage draws it and asks nobody.
    Future<void> expectCheckedAndKept(WidgetTester tester) async {
      expect(cache.checks, [
        (url: _url, etag: null, lastModified: null, maxAge: null),
      ]);
      final kept = cache.stored[_url]!;
      expect(kept.bytes, old);
      expect(kept.etag, '"v1"');
      expect(kept.lastModified, _lastModified);
      expect(kept.maxAge, const Duration(days: 7));
      expect(kept.checkedAt, _dueDay);

      imageCache
        ..clear()
        ..clearLiveImages();
      final fetches = fetch.calls.length;
      final next = await load(tester, provider());

      expect(next, (size: const Size(2, 1), error: null));
      expect(fetch.calls, hasLength(fetches));
    }

    testWidgets("a re-check whose body doesn't decode keeps the old "
        'bytes and records the check', (tester) async {
      fetch.answer(GameImageResponse.fresh(_notAnImage, etag: '"portal"'));

      final loaded = await loadDue(
        tester,
        then: () => until(() => cache.checks.isNotEmpty, 'recorded the check'),
      );

      expect(loaded, (size: const Size(2, 1), error: null));
      expect(cache.calls, ['read', 'recordCheck']);
      expect(reported, [_invalidImageData]);
      expect(escaped, isEmpty);
      await expectCheckedAndKept(tester);
    });

    testWidgets("a re-check whose body's pixels don't decode keeps the old "
        'bytes and records the check', (tester) async {
      final broken = _scrambledPixels(await png(tester, 1, 1));
      fetch.answer(GameImageResponse.fresh(broken, etag: '"broken"'));

      final loaded = await loadDue(
        tester,
        then: () => until(() => cache.checks.isNotEmpty, 'recorded the check'),
      );

      expect(loaded, (size: const Size(2, 1), error: null));
      expect(cache.calls, ['read', 'recordCheck']);
      expect(reported, [_noFrame]);
      expect(escaped, isEmpty);
      await expectCheckedAndKept(tester);
    });

    testWidgets('a re-check the host refuses keeps the old bytes and records '
        'the check', (tester) async {
      fetch.fail(GameImageFetchException(Uri.parse(_url), HttpStatus.notFound));

      final loaded = await loadDue(
        tester,
        then: () => until(() => cache.checks.isNotEmpty, 'recorded the check'),
      );

      expect(loaded, (size: const Size(2, 1), error: null));
      expect(cache.calls, ['read', 'recordCheck']);
      expect(reported, [
        isA<GameImageFetchException>().having(
          (error) => error.statusCode,
          'statusCode',
          HttpStatus.notFound,
        ),
      ]);
      expect(escaped, isEmpty);
      await expectCheckedAndKept(tester);
    });

    testWidgets('a re-check over 1 MiB keeps the old bytes and records the '
        'check', (tester) async {
      final large = (await tester.runAsync(() => _noisePng(640)))!;
      fetch.answer(
        GameImageResponse.fresh(
          large,
          etag: '"large"',
          lastModified: 'Thu, 22 Oct 2015 07:28:00 GMT',
          maxAge: const Duration(days: 90),
        ),
      );

      final loaded = await loadDue(
        tester,
        then: () => until(() => cache.checks.isNotEmpty, 'recorded the check'),
      );

      expect(loaded, (size: const Size(2, 1), error: null));
      // Not offered and refused: never offered.
      expect(cache.calls, ['read', 'recordCheck']);
      expect(cache.writes, isEmpty);
      // With none of the answer's validators: they describe the image that
      // wasn't kept, and would make the old bytes pass for it at the next
      // check.
      expect(cache.checks, [
        (url: _url, etag: null, lastModified: null, maxAge: null),
      ]);
      final kept = cache.stored[_url]!;
      expect(kept.bytes, old);
      expect(kept.etag, '"v1"');
      expect(kept.lastModified, _lastModified);
      expect(kept.maxAge, const Duration(days: 7));
      expect(kept.checkedAt, _dueDay);
      expect(reported, isEmpty);
      expect(escaped, isEmpty);

      // So the next load from storage draws the old image and asks nobody.
      imageCache
        ..clear()
        ..clearLiveImages();
      final next = await load(tester, provider());

      expect(next, (size: const Size(2, 1), error: null));
      expect(fetch.calls, hasLength(1));
    });

    testWidgets('a re-check over 1 MiB after the session is gone reports, '
        'and nothing escapes', (tester) async {
      final large = (await tester.runAsync(() => _noisePng(640)))!;
      fetch.answer(GameImageResponse.fresh(large));
      cache.recordCheckError = StateError('GameImageCache was disposed');

      final loaded = await loadDue(
        tester,
        then: () => until(() => reported.isNotEmpty, 'reported the check'),
      );

      expect(loaded, (size: const Size(2, 1), error: null));
      expect(reported, [isA<StateError>()]);
      expect(cache.calls, ['read', 'recordCheck']);
      expect(cache.stored[_url]!.bytes, old);
      expect(escaped, isEmpty);
    });

    testWidgets('a re-check that throws reports, keeps the old bytes and '
        'records the check', (tester) async {
      fetch.fail(const SocketException('Failed host lookup'));

      final loaded = await loadDue(
        tester,
        then: () => until(() => cache.checks.isNotEmpty, 'recorded the check'),
      );

      expect(loaded, (size: const Size(2, 1), error: null));
      expect(reported, [isA<SocketException>()]);
      expect(cache.calls, ['read', 'recordCheck']);
      expect(escaped, isEmpty);
      await expectCheckedAndKept(tester);
    });

    testWidgets('a failed re-check after the session is gone reports both, '
        'and nothing escapes', (tester) async {
      fetch.fail(const SocketException('Failed host lookup'));
      cache.recordCheckError = StateError('GameImageCache was disposed');

      final loaded = await loadDue(
        tester,
        then: () => until(() => reported.length == 2, 'reported both'),
      );

      expect(loaded, (size: const Size(2, 1), error: null));
      expect(reported, [isA<SocketException>(), isA<StateError>()]);
      expect(cache.calls, ['read', 'recordCheck']);
      expect(cache.stored[_url]!.checkedAt, _checkedAt);
      expect(escaped, isEmpty);
    });

    testWidgets('a due image loaded again while its re-check runs starts no '
        'second one', (tester) async {
      fetch.answer(const GameImageResponse.notModified(), held: true);

      final loaded = await loadDue(
        tester,
        then: () async {
          // The same cover at another decode size: another in-memory key,
          // so another load from storage.
          final resized = ResizeImage(provider(), width: 1, height: 1);
          final drawn = Completer<void>();
          final stream = resized.resolve(ImageConfiguration.empty);
          final listener = ImageStreamListener((info, _) {
            info.dispose();
            if (!drawn.isCompleted) drawn.complete();
          });
          stream.addListener(listener);
          await drawn.future.timeout(const Duration(seconds: 5));
          stream.removeListener(listener);

          expect(cache.calls, ['read', 'read']);
          expect(fetch.calls, hasLength(1));
          fetch.release();
          await until(() => cache.checks.isNotEmpty, 'recorded the check');
        },
      );

      expect(loaded, (size: const Size(2, 1), error: null));
      expect(fetch.calls, hasLength(1));
      expect(cache.checks, hasLength(1));
      expect(reported, isEmpty);
      expect(escaped, isEmpty);

      // Once it has ended, the image's next check goes out when it comes due.
      now = _dueDay.add(const Duration(days: 31));
      fetch.answer(const GameImageResponse.notModified());
      imageCache
        ..clear()
        ..clearLiveImages();
      await load(
        tester,
        provider(),
        then: () => until(() => cache.checks.length == 2, 'checked again'),
      );

      expect(fetch.calls, hasLength(2));
    });

    testWidgets('a 304 re-check after the session is gone reports, and '
        'nothing escapes', (tester) async {
      fetch.answer(const GameImageResponse.notModified());
      cache.recordCheckError = StateError('GameImageCache was disposed');

      final loaded = await loadDue(
        tester,
        then: () => until(() => reported.isNotEmpty, 'reported the check'),
      );

      expect(loaded, (size: const Size(2, 1), error: null));
      expect(reported, [isA<StateError>()]);
      expect(cache.calls, ['read', 'recordCheck']);
      expect(escaped, isEmpty);
    });

    testWidgets('a 200 re-check after the session is gone reports, and '
        'nothing escapes', (tester) async {
      fetch.answer(GameImageResponse.fresh(await png(tester, 3, 1)));
      cache.writeError = StateError('GameImageCache was disposed');

      final loaded = await loadDue(
        tester,
        then: () => until(() => reported.isNotEmpty, 'reported the write'),
      );

      expect(loaded, (size: const Size(2, 1), error: null));
      expect(reported, [isA<StateError>()]);
      expect(cache.calls, ['read', 'write']);
      expect(cache.stored[_url]!.bytes, old);
      expect(escaped, isEmpty);
    });

    testWidgets("a reporter that throws doesn't escape either", (tester) async {
      fetch.fail(const SocketException('Failed host lookup'));
      var heard = 0;

      final loaded = await loadDue(
        tester,
        through: provider(
          onBackgroundError: (error, stackTrace) {
            heard++;
            throw StateError('the log is closed');
          },
        ),
        then: () => until(() => heard > 0, 'reported the fetch'),
      );

      expect(loaded, (size: const Size(2, 1), error: null));
      expect(heard, 1);
      expect(escaped, isEmpty);
    });
  });

  group('a cache that throws', () {
    testWidgets('a write that throws still draws the image, and nothing '
        'escapes', (tester) async {
      fetch.answer(GameImageResponse.fresh(await png(tester, 1, 1)));
      cache.writeError = StateError('GameImageCache was disposed');

      final loaded = await load(tester, provider());

      expect(loaded, (size: const Size(1, 1), error: null));
      expect(cache.calls, ['read', 'write']);
      expect(reported, [isA<StateError>()]);
      expect(escaped, isEmpty);
    });

    testWidgets('a read that throws is a miss', (tester) async {
      final image = await png(tester, 1, 1);
      // Stored, and unreadable: the fetch is what draws.
      cache
        ..stored[_url] = storedImage(await png(tester, 2, 1))
        ..readError = StateError('GameImageCache was disposed');
      fetch.answer(GameImageResponse.fresh(image));

      final loaded = await load(tester, provider());

      expect(loaded, (size: const Size(1, 1), error: null));
      expect(fetch.calls, [
        (url: Uri.parse(_url), etag: null, lastModified: null),
      ]);
      expect(cache.calls, ['read', 'write']);
      expect(reported, [isA<StateError>()]);
      expect(escaped, isEmpty);
    });

    testWidgets('a reporter that throws still draws the image', (tester) async {
      fetch.answer(GameImageResponse.fresh(await png(tester, 1, 1)));
      cache.writeError = StateError('GameImageCache was disposed');
      var heard = 0;

      final loaded = await load(
        tester,
        provider(
          onBackgroundError: (error, stackTrace) {
            heard++;
            throw StateError('the log is closed');
          },
        ),
      );

      expect(loaded, (size: const Size(1, 1), error: null));
      expect(heard, 1);
      expect(escaped, isEmpty);
    });

    testWidgets('with no reporter, a write that throws still draws', (
      tester,
    ) async {
      fetch.answer(GameImageResponse.fresh(await png(tester, 1, 1)));
      cache.writeError = StateError('GameImageCache was disposed');

      final loaded = await load(
        tester,
        CachedGameImage(
          _url,
          userId: _userA,
          cache: cache,
          fetch: fetch.call,
        ),
      );

      expect(loaded, (size: const Size(1, 1), error: null));
      expect(escaped, isEmpty);
    });
  });

  group('whose image it is', () {
    Future<CachedGameImageKey> keyOf(CachedGameImage image) =>
        image.obtainKey(ImageConfiguration.empty);

    testWidgets("two users' providers for one URL have different keys", (
      tester,
    ) async {
      final a = await keyOf(provider());
      final b = await keyOf(provider(userId: _userB));

      expect(a, const CachedGameImageKey(_url, _userA));
      expect(b, const CachedGameImageKey(_url, _userB));
      expect(a, isNot(b));
    });

    testWidgets('one user and URL is one key, whatever cache and fetch the '
        'provider holds', (tester) async {
      final other = CachedGameImage(
        _url,
        userId: _userA,
        cache: FakeGameImageCache(now: () => now),
        fetch: ScriptedGameImageFetch().call,
      );

      final a = await keyOf(provider());
      final b = await keyOf(other);

      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(
        await keyOf(
          CachedGameImage(
            'https://images.example/covers/b.png',
            userId: _userA,
            cache: cache,
            fetch: fetch.call,
          ),
        ),
        isNot(a),
      );
    });

    testWidgets('the key is ready at once', (tester) async {
      // A key that came a microtask late would cost every cover a frame.
      expect(
        provider().obtainKey(ImageConfiguration.empty),
        isA<SynchronousFuture<CachedGameImageKey>>(),
      );
    });

    testWidgets("a second user doesn't draw what the first has in memory", (
      tester,
    ) async {
      fetch
        ..answer(GameImageResponse.fresh(await png(tester, 1, 1)))
        ..fail(const SocketException('Failed host lookup'));
      final theirs = FakeGameImageCache(now: () => now);

      final first = await load(tester, provider());
      // Offline now, and the first user's image is still in Flutter's
      // in-memory cache.
      final second = await load(
        tester,
        provider(userId: _userB, over: theirs),
      );

      expect(first, (size: const Size(1, 1), error: null));
      expect(second.size, isNull);
      expect(second.error, isA<SocketException>());
      expect(theirs.calls, ['read']);
      expect(escaped, isEmpty);
    });

    testWidgets('the same user draws from memory, with no read', (
      tester,
    ) async {
      fetch.answer(GameImageResponse.fresh(await png(tester, 1, 1)));

      await load(tester, provider());
      final again = await load(tester, provider());

      expect(again, (size: const Size(1, 1), error: null));
      expect(cache.calls, ['read', 'write']);
      expect(fetch.calls, hasLength(1));
    });

    testWidgets('providers of one image from one cache are equal, so a '
        "rebuilt Image doesn't load again", (tester) async {
      final a = provider();

      expect(provider(), a);
      expect(provider().hashCode, a.hashCode);
      expect(provider(userId: _userB), isNot(a));
      // How it learns it's online is not what it loads.
      expect(provider(isOnline: () => false), a);
      expect(provider(isOnline: () => false).hashCode, a.hashCode);
      // Another session's cache: its provider loads from somewhere else.
      expect(
        provider(over: FakeGameImageCache(now: () => now)),
        isNot(a),
      );
    });
  });

  group('under an Image', () {
    /// As `BgeThumbnail` draws a cover: bounded, nothing until the first
    /// frame, and an error builder.
    Widget cover(ImageProvider<Object> image, {int bound = 4}) => Image(
      image: ResizeImage(
        image,
        width: bound,
        height: bound,
        policy: ResizeImagePolicy.fit,
      ),
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) =>
          frame == null ? const SizedBox() : child,
      errorBuilder: (context, error, stackTrace) =>
          const SizedBox(key: Key('failed')),
    );

    testWidgets('a stored image draws at the bounded size', (tester) async {
      cache.stored[_url] = storedImage(await png(tester, 8, 4));

      await tester.pumpWidget(cover(provider()));
      final size = await pumpUntilDecoded(tester, find.byType(Image));

      expect(size, const Size(4, 2));
      expect(fetch.calls, isEmpty);
    });

    testWidgets("a rebuild doesn't ask again for a cover that failed", (
      tester,
    ) async {
      fetch.fail(const SocketException('Failed host lookup'));

      await tester.pumpWidget(cover(provider()));
      await tester.pump();
      expect(find.byKey(const Key('failed')), findsOneWidget);
      expect(fetch.calls, hasLength(1));

      // What any rebuild of the screen does: a new provider, equal to the
      // last. Were it not equal, the Image would resolve it, and every
      // rebuild would send the host another request.
      await tester.pumpWidget(cover(provider()));
      await tester.pump();

      expect(find.byKey(const Key('failed')), findsOneWidget);
      expect(fetch.calls, hasLength(1));
      expect(cache.calls, ['read']);
    });

    testWidgets('a new Image does ask again', (tester) async {
      fetch
        ..fail(const SocketException('Failed host lookup'))
        ..fail(const SocketException('Failed host lookup'));

      await tester.pumpWidget(cover(provider()));
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(cover(provider()));
      await tester.pump();

      expect(fetch.calls, hasLength(2));
    });
  });

  group('GameImageLoader', () {
    GameImageLoader loader({bool Function()? isOnline}) => GameImageLoader(
      cache: cache,
      userId: _userA,
      fetch: fetch.call,
      isOnline: isOnline ?? CachedGameImage.alwaysOnline,
      onBackgroundError: (error, _) => reported.add(error),
    );

    testWidgets("a loaded image asks the loader's isOnline", (tester) async {
      bool offline() => false;

      final image = loader(isOnline: offline).load(_url) as CachedGameImage;

      expect(image.isOnline, same(offline));
      expect(
        (GameImageLoader(
          cache: cache,
          userId: _userA,
        ).load(_url) as CachedGameImage).isOnline,
        same(CachedGameImage.alwaysOnline),
      );
    });

    testWidgets('loads http and https through the cache', (tester) async {
      for (final url in [
        'https://images.example/covers/a.png',
        'http://images.example/covers/a.png',
        'HTTPS://images.example/covers/a.png',
      ]) {
        final image = loader().load(url);

        expect(image, isA<CachedGameImage>(), reason: url);
        final cached = image as CachedGameImage;
        expect(cached.url, url);
        expect(cached.userId, _userA);
        expect(cached.cache, same(cache));
      }
    });

    testWidgets("a loaded image goes through the loader's cache, fetch and "
        'reporter', (tester) async {
      fetch.answer(GameImageResponse.fresh(await png(tester, 1, 1)));
      cache.writeError = StateError('GameImageCache was disposed');

      final loaded = await load(tester, loader().load(_url));

      expect(loaded, (size: const Size(1, 1), error: null));
      expect(fetch.calls, hasLength(1));
      expect(cache.calls, ['read', 'write']);
      expect(reported, [isA<StateError>()]);
    });

    testWidgets('leaves other schemes to the network image', (tester) async {
      for (final url in [
        'data:image/png;base64,iVBORw0KGgo=',
        'file:///covers/a.png',
        'covers/a.png',
        '//images.example/covers/a.png',
        'https ://not a url',
        '',
      ]) {
        final image = loader().load(url);

        expect(image, isA<NetworkImage>(), reason: url);
        expect(image, BgeImageSource.network(url), reason: url);
      }
      expect(cache.calls, isEmpty);
    });
  });
}
