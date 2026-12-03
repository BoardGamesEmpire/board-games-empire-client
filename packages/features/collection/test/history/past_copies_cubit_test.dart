import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/src/history/copy_corrections.dart';
import 'package:game_collection/src/history/past_copies_cubit.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

class _MockCorrections extends Mock implements CopyCorrections {}

final _removedAt = DateTime.utc(2026, 5, 1, 10);

CollectionCopy _copy(
  String id, {
  bool removed = false,
  bool takenBack = false,
}) => CollectionCopy(
  id: id,
  removedAt: removed ? _removedAt : null,
  removedOn: removed ? PartialDate.month(2026, 5) : null,
  retractedAt: takenBack ? DateTime.utc(2026, 6) : null,
);

GameCollectionWithSummary _read({DateTime? deletedAt}) => (
  snapshot: CollectionEntrySnapshot(
    entry: GameCollection(
      id: 'gc_1',
      userId: 'user-abc',
      platformGameId: 'pg-1',
      medium: GameMedium.physical,
      quantity: deletedAt == null ? 1 : 0,
      deletedAt: deletedAt,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    ),
    copies: const [],
  ),
  summary: const PlatformGameSummary(
    id: 'pg-1',
    platformId: 'plat-1',
    platformName: 'Board game',
    game: GameSummary(id: 'g-1', title: 'Wingspan'),
  ),
);

/// Pins what "Past copies" reads (#1134): the copies that left, removed and
/// then taken back, read when the page opens, never for an entry the server
/// hasn't got, and kept when a read again fails.
void main() {
  late _MockCorrections corrections;

  setUp(() {
    corrections = _MockCorrections();
    when(() => corrections.copiesOf('gc_1')).thenAnswer(
      (_) async => [
        _copy('owned'),
        _copy('never', takenBack: true),
        _copy('sold', removed: true),
        _copy('both', removed: true, takenBack: true),
        _copy('gifted', removed: true),
      ],
    );
  });

  test(
    'lists the copies removed, then those taken back, and none owned',
    () async {
      final cubit = PastCopiesCubit(corrections: corrections);

      await cubit.load('gc_1');

      expect(cubit.state.read, PastCopiesRead.read);
      expect(cubit.state.copies?.map((copy) => copy.id), [
        'sold',
        'gifted',
        'never',
        'both',
      ]);
      verifyNever(() => corrections.entryOf(any()));
      await cubit.close();
    },
  );

  test('an entry not yet on the server makes no request', () async {
    final cubit = PastCopiesCubit(corrections: corrections);

    await cubit.load('local-1', localOnly: true);

    expect(cubit.state.read, PastCopiesRead.notSynced);
    verifyZeroInteractions(corrections);
    await cubit.close();
  });

  test('on a removed entry, reads the entry too, for when it went', () async {
    when(
      () => corrections.entryOf('gc_1'),
    ).thenAnswer((_) async => _read(deletedAt: _removedAt));
    final cubit = PastCopiesCubit(corrections: corrections);

    await cubit.load('gc_1', readEntry: true);

    expect(cubit.state.entry?.snapshot.entry.deletedAt, _removedAt);
    expect(cubit.state.copies, hasLength(4));
    await cubit.close();
  });

  test('a read again that fails keeps what it read', () async {
    final cubit = PastCopiesCubit(corrections: corrections);
    await cubit.load('gc_1');
    when(() => corrections.copiesOf('gc_1')).thenThrow(
      const GameCollectionRemoteTransientException('offline'),
    );

    await cubit.load('gc_1');

    expect(cubit.state.read, PastCopiesRead.failed);
    expect(cubit.state.copies, hasLength(4));
    await cubit.close();
  });

  test('loads while one runs read once more, once it ends, and that read '
      'stands', () async {
    final first = Completer<List<CollectionCopy>>();
    var reads = 0;
    when(() => corrections.copiesOf('gc_1')).thenAnswer(
      (_) => ++reads == 1 ? first.future : Future.value(const []),
    );
    final cubit = PastCopiesCubit(corrections: corrections);

    final load = cubit.load('gc_1');
    // As a copy brought back on its page asks, while the first read is out.
    unawaited(cubit.load('gc_1'));
    unawaited(cubit.load('gc_1'));
    first.complete([_copy('brought_back', removed: true)]);
    await load;

    verify(() => corrections.copiesOf('gc_1')).called(2);
    expect(cubit.state.read, PastCopiesRead.read);
    expect(cubit.state.copies, isEmpty);
    await cubit.close();
  });

  test('a load waiting on one that ends offline waits, unasked, for the next '
      'load, which runs it', () async {
    final first = Completer<List<CollectionCopy>>();
    var reads = 0;
    when(() => corrections.copiesOf('gc_1')).thenAnswer(
      (_) => ++reads == 1 ? first.future : Future.value(const []),
    );
    var offline = false;
    final cubit = PastCopiesCubit(
      corrections: corrections,
      offline: () => offline,
    );

    final load = cubit.load('gc_1');
    // Asked on the page's removed-game read, while the first read is out.
    unawaited(cubit.load('gc_1', readEntry: true));
    offline = true;
    first.complete([_copy('brought_back', removed: true)]);
    await load;

    verify(() => corrections.copiesOf('gc_1')).called(1);
    expect(cubit.readPending, isTrue);
    expect(cubit.state.copies?.map((copy) => copy.id), ['brought_back']);

    when(() => corrections.entryOf('gc_1')).thenAnswer((_) async => _read());
    offline = false;
    await cubit.load('gc_1');

    verify(() => corrections.copiesOf('gc_1')).called(1);
    // What the load left waiting asked for, the entry too.
    verify(() => corrections.entryOf('gc_1')).called(1);
    expect(cubit.readPending, isFalse);
    expect(cubit.state.copies, isEmpty);
    await cubit.close();
  });

  test(
    'a load asked meanwhile for another entry drops the one queued',
    () async {
      final first = Completer<List<CollectionCopy>>();
      when(() => corrections.copiesOf('gc_1')).thenAnswer((_) => first.future);
      when(() => corrections.copiesOf('gc_2'))
          .thenAnswer((_) async => const []);
      final cubit = PastCopiesCubit(corrections: corrections);

      final load = cubit.load('gc_1');
      unawaited(cubit.load('gc_1'));
      await cubit.load('gc_2');
      first.complete(const []);
      await load;

      verify(() => corrections.copiesOf('gc_1')).called(1);
      await cubit.close();
    },
  );

  test(
    'a read for an entry since left says nothing, answered or failed',
    () async {
      final first = Completer<List<CollectionCopy>>();
      when(() => corrections.copiesOf('gc_1')).thenAnswer((_) => first.future);
      when(
        () => corrections.copiesOf('gc_2'),
      ).thenAnswer((_) async => [_copy('gifted', removed: true)]);
      final cubit = PastCopiesCubit(corrections: corrections);

      unawaited(cubit.load('gc_1'));
      await cubit.load('gc_2');
      first.completeError(
        const GameCollectionRemoteTransientException('offline'),
      );
      await pumpEventQueue();

      expect(cubit.state.read, PastCopiesRead.read);
      expect(cubit.state.failed, isFalse);
      expect(cubit.state.copies?.map((copy) => copy.id), ['gifted']);
      await cubit.close();
    },
  );

  test('a read of an entry come back to, answered after the newer one, says '
      'nothing, and runs nothing queued', () async {
    final older = Completer<List<CollectionCopy>>();
    final newer = Completer<List<CollectionCopy>>();
    final answers = [older, newer];
    when(
      () => corrections.copiesOf('gc_1'),
    ).thenAnswer((_) => answers.removeAt(0).future);
    when(() => corrections.copiesOf('gc_2')).thenAnswer((_) async => const []);
    final cubit = PastCopiesCubit(corrections: corrections);

    final first = cubit.load('gc_1');
    await cubit.load('gc_2');
    final second = cubit.load('gc_1');
    newer.complete([_copy('gifted', removed: true)]);
    await second;
    older.completeError(const GameCollectionRemoteTransientException('down'));
    await first;

    expect(cubit.state.read, PastCopiesRead.read);
    expect(cubit.state.failed, isFalse);
    expect(cubit.state.copies?.map((copy) => copy.id), ['gifted']);
    verify(() => corrections.copiesOf('gc_1')).called(2);
    await cubit.close();
  });

  test("a read under way says nothing once the entry is found this device's "
      'alone', () async {
    final read = Completer<List<CollectionCopy>>();
    when(() => corrections.copiesOf('gc_1')).thenAnswer((_) => read.future);
    final cubit = PastCopiesCubit(corrections: corrections);

    final load = cubit.load('gc_1');
    await cubit.load('gc_1', localOnly: true);
    read.complete([_copy('sold', removed: true)]);
    await load;

    expect(cubit.state.read, PastCopiesRead.notSynced);
    await cubit.close();
  });

  test('numbers each read that lands, above what had begun when it was '
      'asked for, queued or not', () async {
    final first = Completer<List<CollectionCopy>>();
    var reads = 0;
    when(() => corrections.copiesOf('gc_1')).thenAnswer(
      (_) => ++reads == 1 ? first.future : Future.value(const []),
    );
    final cubit = PastCopiesCubit(corrections: corrections);

    final load = cubit.load('gc_1');
    final asked = cubit.readsBegun;
    unawaited(cubit.load('gc_1'));
    first.complete([_copy('sold', removed: true)]);
    await pumpEventQueue();
    await load;

    expect(cubit.state.number, greaterThan(asked));
    expect(cubit.state.copies, isEmpty);
    await cubit.close();
  });

  test('a late answer for a page left behind changes nothing', () async {
    final read = Completer<List<CollectionCopy>>();
    when(() => corrections.copiesOf('gc_1')).thenAnswer((_) => read.future);
    final cubit = PastCopiesCubit(corrections: corrections);
    unawaited(cubit.load('gc_1'));
    await pumpEventQueue();
    final before = cubit.state;

    await cubit.close();
    read.complete([_copy('sold', removed: true)]);
    await pumpEventQueue();

    expect(cubit.state, before);
  });
}
