import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_catalog/src/import/import_batch_list_poller.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

import '../support/fake_games_remote.dart';

const _first = '0b7c2f9e-3a41-4c8e-9d2a-5f6b7c8d9e0f';
const _second = '7e1d4a2b-9c3f-4b6e-8a5d-2f1e0c9b8a7d';
const _absent = '3c9a1e5d-2b4f-4d7a-8e6c-1a0b9f8e7d6c';

/// A listed batch, running.
ImportBatch _batch(String batchId) => ImportBatch(
  batchId: batchId,
  correlationId: 'corr-$batchId',
  status: ImportBatchStatus.running,
  jobs: const [],
);

void main() {
  late FakeGamesRemote remote;
  late Duration elapsed;
  late ImportBatchListPoller poller;

  setUp(() {
    remote = FakeGamesRemote();
    elapsed = const Duration(hours: 3);
    poller = ImportBatchListPoller(remote: remote, elapsed: () => elapsed);
  });

  tearDown(() => poller.close());

  /// Every list request answers both batches at once.
  void listsBoth() {
    remote.onFetchImports = (_) async => [_batch(_first), _batch(_second)];
  }

  test('reads at the same moment share one request', () async {
    final answer = Completer<List<ImportBatch>>();
    remote.onFetchImports = (_) => answer.future;

    final first = poller.read(_first);
    final second = poller.read(_second);
    answer.complete([_batch(_first), _batch(_second)]);

    expect((await first)?.batchId, _first);
    expect((await second)?.batchId, _second);
    expect(remote.calls, [
      'fetchImports(${GamesRemoteDataSource.importsPageSize})',
    ]);
  });

  test('an answer is reused while it is younger than maxAge', () async {
    listsBoth();
    await poller.read(_first);

    elapsed += const Duration(seconds: 3);
    final reused = await poller.read(_second);

    expect(reused?.batchId, _second);
    expect(remote.calls, hasLength(1));
  });

  test('an older answer asks again', () async {
    listsBoth();
    await poller.read(_first);

    elapsed += ImportBatchListPoller.defaultMaxAge;
    await poller.read(_first);

    expect(remote.calls, hasLength(2));
  });

  // Its own time is a stopwatch's, not the device clock's, which can be set
  // back and would then keep an answer young for as long as it was set back.
  test('with no time source given, an answer still ages', () async {
    listsBoth();
    final timed = ImportBatchListPoller(
      remote: remote,
      maxAge: const Duration(milliseconds: 20),
    );
    addTearDown(timed.close);
    await timed.read(_first);

    await Future<void>.delayed(const Duration(milliseconds: 60));
    await timed.read(_first);

    expect(remote.calls, hasLength(2));
  });

  test('absent batch answers null', () async {
    listsBoth();

    expect(await poller.read(_absent), isNull);
  });

  test(
    'a failed request reaches every joined read, and is held to maxAge as an '
    'answer is',
    () async {
      final answer = Completer<List<ImportBatch>>();
      remote.onFetchImports = (_) => answer.future;

      // Both expectations listen before the error lands, so neither read's
      // error goes unawaited.
      final first = expectLater(
        poller.read(_first),
        throwsA(isA<GamesRemoteTransientException>()),
      );
      final second = expectLater(
        poller.read(_second),
        throwsA(isA<GamesRemoteTransientException>()),
      );
      answer.completeError(unreachable());
      await first;
      await second;
      expect(remote.calls, hasLength(1));

      // Followers poll each at its own moment. In an outage each would send
      // its own request, past the limit the poller is there to stay under.
      listsBoth();
      elapsed += const Duration(seconds: 3);
      await expectLater(
        poller.read(_first),
        throwsA(isA<GamesRemoteTransientException>()),
      );
      expect(remote.calls, hasLength(1));

      elapsed += const Duration(seconds: 1);
      expect((await poller.read(_first))?.batchId, _first);
      expect(remote.calls, hasLength(2));
    },
  );

  test('forbidden propagates', () async {
    remote.onFetchImports = (_) async =>
        throw const GamesForbiddenException('forbidden', statusCode: 403);

    await expectLater(
      poller.read(_first),
      throwsA(isA<GamesForbiddenException>()),
    );
  });

  test('read after close throws StateError', () async {
    listsBoth();
    poller.close();

    await expectLater(poller.read(_first), throwsStateError);
    expect(remote.calls, isEmpty);
  });

  test('a read in flight at close still gets its answer', () async {
    final answer = Completer<List<ImportBatch>>();
    remote.onFetchImports = (_) => answer.future;

    final pending = poller.read(_first);
    poller.close();
    answer.complete([_batch(_first)]);

    expect((await pending)?.batchId, _first);
  });
}
