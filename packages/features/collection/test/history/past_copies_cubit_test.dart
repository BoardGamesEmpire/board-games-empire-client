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
