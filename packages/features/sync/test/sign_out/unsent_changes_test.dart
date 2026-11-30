import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart';
import 'package:sync_queue/sync_queue.dart';

class _MockQueue extends Mock implements SyncQueueRepository {}

class _MockCollection extends Mock implements GameCollectionRepository {}

/// Keeps the errors it is warned with.
class _WarnedLogger extends BgeLogger {
  _WarnedLogger() : super('test.sign_out');

  final List<Object?> errors = [];

  @override
  void warn(
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, dynamic>? context,
  }) => errors.add(error);
}

SyncQueueEntry _entry(String id, SyncStatus status, {int retryCount = 0}) =>
    SyncQueueEntry(
      id: id,
      payload: '{}',
      createdAt: DateTime.utc(2026, 11, 28),
      status: status,
      retryCount: retryCount,
    );

SyncQueueEntry _op(String id, SyncOperation op, {bool stuck = false}) =>
    SyncQueueEntry(
      id: id,
      payload: op.serialized,
      createdAt: DateTime.utc(2026, 11, 28),
      status: stuck ? SyncStatus.failed : SyncStatus.pending,
      retryCount: stuck ? SyncQueueEntry.maxRetries : 0,
    );

SyncQueueEntry _add(String id, {bool stuck = false}) => _op(
  id,
  const AddToCollectionOperation(
    localId: 'gc-1',
    platformGameId: 'pg-1',
    medium: 'Physical',
    quantity: 1,
  ),
  stuck: stuck,
);

SyncQueueEntry _update(String id, {String collectionId = 'gc-1'}) =>
    _op(id, UpdateCollectionOperation(collectionId: collectionId));

/// The read behind the sign-out question (#459).
void main() {
  late _MockQueue queue;
  late _MockCollection collection;
  late _WarnedLogger logger;

  setUp(() {
    queue = _MockQueue();
    collection = _MockCollection();
    when(() => collection.getLocalOnlyIds()).thenAnswer((_) async => const {});
    logger = _WarnedLogger();
  });

  Future<UnsentChanges?> read() =>
      readUnsentChanges(queue, collection: collection, logger: logger);

  void answer(Future<List<SyncQueueEntry>> Function() read) =>
      when(() => queue.getOutstandingEntries()).thenAnswer((_) => read());

  test('splits the outstanding entries into waiting and stuck', () async {
    answer(
      () async => [
        _entry('q1', SyncStatus.pending),
        _entry('q2', SyncStatus.inProgress),
        _entry(
          'q3',
          SyncStatus.failed,
          retryCount: SyncQueueEntry.maxRetries - 1,
        ),
        _entry('q4', SyncStatus.failed, retryCount: SyncQueueEntry.maxRetries),
        _entry('q5', SyncStatus.failed, retryCount: SyncQueueEntry.maxRetries),
      ],
    );

    expect(await read(), (
      waiting: 3,
      stuck: 2,
    ));
    expect(logger.errors, isEmpty);
  });

  test('an empty queue is zero and zero', () async {
    answer(() async => const []);

    expect(await read(), (
      waiting: 0,
      stuck: 0,
    ));
  });

  // Only a queue with something stuck can be holding anything back.
  test('with nothing stuck, the local-only entries are not read', () async {
    answer(() async => [_entry('q1', SyncStatus.pending)]);

    expect(await read(), (waiting: 1, stuck: 0));
    verifyNever(() => collection.getLocalOnlyIds());
  });

  test('with no collection, nothing is held back', () async {
    answer(
      () async => [
        _add('q1', stuck: true),
        _entry('q2', SyncStatus.pending),
      ],
    );

    expect(
      await readUnsentChanges(queue, collection: null, logger: logger),
      (waiting: 1, stuck: 1),
    );
  });

  // No sign-in sends what a stuck add holds back, so none of it is waiting.
  // Which changes those are is the drain's rule, pinned against the drain
  // itself in `sync_queue_drain_test.dart`.
  group('a change behind a stuck add', () {
    test('is stuck with it while the entry is local-only', () async {
      when(() => collection.getLocalOnlyIds())
          .thenAnswer((_) async => const {'gc-1'});
      answer(
        () async => [
          _add('q1', stuck: true),
          _update('q2'),
          _update('q3', collectionId: 'gc-2'),
        ],
      );

      expect(await read(), (waiting: 1, stuck: 2));
    });

    test('is waiting once the server has confirmed the entry', () async {
      answer(() async => [_add('q1', stuck: true), _update('q2')]);

      expect(await read(), (waiting: 1, stuck: 1));
    });
  });

  test('local-only entries that cannot be read are null, and logged', () async {
    final error = StateError('database closed');
    when(() => collection.getLocalOnlyIds()).thenThrow(error);
    answer(() async => [_add('q1', stuck: true)]);

    expect(await read(), isNull);
    expect(logger.errors, [same(error)]);
  });

  test('a read that throws is null, and is logged', () async {
    final error = StateError('database closed');
    answer(() async => throw error);

    expect(await read(), isNull);
    expect(logger.errors, [same(error)]);
  });

  test(
    'a queue that throws before it answers is null, and is logged',
    () async {
      final error = StateError('database closed');
      when(() => queue.getOutstandingEntries()).thenThrow(error);

      expect(await read(), isNull);
      expect(logger.errors, [same(error)]);
    },
  );

  group('a read that outlives the timeout is null, and is logged', () {
    // testWidgets for its fake clock: two seconds pass without being waited
    // out, and an error that escapes fails the test.
    for (final MapEntry(key: late, value: finish)
        in <String, void Function(Completer<List<SyncQueueEntry>>)>{
          'answer': (read) => read.complete([_entry('q1', SyncStatus.pending)]),
          'error': (read) => read.completeError(StateError('late')),
        }.entries) {
      testWidgets('and its late $late changes nothing', (tester) async {
        final pending = Completer<List<SyncQueueEntry>>();
        answer(() => pending.future);
        final results = <UnsentChanges?>[];
        unawaited(read().then(results.add));

        await tester.pump(const Duration(milliseconds: 1999));
        expect(results, isEmpty);
        await tester.pump(const Duration(milliseconds: 1));
        expect(results, [isNull]);
        expect(logger.errors, [isA<TimeoutException>()]);

        finish(pending);
        await tester.pump();
        expect(results, [isNull]);
        expect(logger.errors, hasLength(1));
      });
    }
  });
}
