import 'package:di/di.dart' show LocalClockService;
import 'package:drift_storage/drift_storage.dart';
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/src/history/copy_corrections.dart';
import 'package:game_collection/src/history/history_session.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

class _MockRemote extends Mock implements GameCollectionRemoteDataSource {}

class _MockCollection extends Mock implements GameCollectionRepository {}

class _MockGames extends Mock implements GameRepository {}

const _userId = 'user-abc';

const _summary = PlatformGameSummary(
  id: 'pg-1',
  platformId: 'plat-1',
  platformName: 'Board game',
  game: GameSummary(id: 'g-1', title: 'Wingspan'),
);

GameCollection _entry({int quantity = 1, DateTime? deletedAt, int? rating}) =>
    GameCollection(
      id: 'gc_1',
      userId: _userId,
      platformGameId: 'pg-1',
      medium: GameMedium.physical,
      quantity: quantity,
      rating: rating,
      deletedAt: deletedAt,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026, 2),
    );

final _removedAt = DateTime.utc(2026, 5, 1, 10);

/// The copy the server answers, as removed at [_removedAt] or as owned.
CollectionCopy _copy(
  String id, {
  bool removed = false,
  bool takenBack = false,
}) => CollectionCopy(
  id: id,
  createdAt: DateTime.utc(2026),
  removedAt: removed ? _removedAt : null,
  removedOn: removed ? PartialDate.day(2026, 5, 1) : null,
  retractedAt: takenBack ? DateTime.utc(2026, 5, 2) : null,
);

/// Pins what follows every correction of a copy (#1134): the entry is read
/// again and merged with a mark read before the request, so a removal or a
/// revival of the entry follows, and queued ops survive it.
void main() {
  setUpAll(() {
    registerFallbackValue(<CollectionEntrySnapshot>[]);
    registerFallbackValue(<PlatformGameSummary>[]);
    registerFallbackValue(const CollectionCopy(id: 'fallback'));
  });

  group('over the real repository', () {
    late ServerDatabase db;
    late SyncQueueRepositoryImpl queue;
    late GameCollectionRepositoryImpl collection;
    late _MockRemote remote;
    late CopyCorrections corrections;

    setUp(() async {
      db = inMemoryServerDatabase();
      const clock = LocalClockService();
      queue = SyncQueueRepositoryImpl(db, clock, userId: _userId);
      collection = GameCollectionRepositoryImpl(
        db: db,
        syncQueue: queue,
        currentUserId: _userId,
        clock: clock,
      );
      final games = GameRepositoryImpl(db, userId: _userId);
      remote = _MockRemote();
      corrections = CopyCorrections(
        collection: collection,
        games: games,
        remote: remote,
      );
      await games.cachePlatformGameSummaries(const [_summary]);
    });

    tearDown(() => db.close());

    Future<void> hold(List<CollectionCopy> copies, {int? rating}) async =>
        collection.mergeFromServer([
          CollectionEntrySnapshot(
            entry: _entry(quantity: copies.length, rating: rating),
            copies: copies,
          ),
        ], removalsSince: await collection.removalMark());

    void answerRead(CollectionEntrySnapshot snapshot) => when(
      () => remote.fetchEntry('gc_1'),
    ).thenAnswer((_) async => (snapshot: snapshot, summary: _summary));

    Future<GameCollection?> held() => collection.getCollectionEntry(
      platformGameId: 'pg-1',
      medium: GameMedium.physical,
    );

    test('a restore that removes the last copy leaves the entry gone, and one '
        'that revives it brings it back', () async {
      await hold([_copy('c1')]);

      when(
        () => remote.restoreCopyRevision('gc_1', 'c1', 'rev_removal'),
      ).thenAnswer((_) async => _copy('c1', removed: true));
      answerRead(
        CollectionEntrySnapshot(
          entry: _entry(quantity: 0, deletedAt: _removedAt),
          copies: const [],
        ),
      );

      await corrections.restore('gc_1', 'c1', 'rev_removal');

      expect(await held(), isNull);
      expect(await collection.watchCollectionListItem('gc_1').first, isNull);

      when(
        () => remote.restoreCopyRevision('gc_1', 'c1', 'rev_owned'),
      ).thenAnswer((_) async => _copy('c1'));
      answerRead(
        CollectionEntrySnapshot(entry: _entry(), copies: [_copy('c1')]),
      );

      await corrections.restore('gc_1', 'c1', 'rev_owned');

      expect((await held())?.quantity, 1);
      expect(
        (await collection.watchCollectionListItem('gc_1').first)?.title,
        'Wingspan',
      );
      expect(
        (await collection.watchCopies('gc_1').first).map((copy) => copy.id),
        ['c1'],
      );
    });

    test('an entry with queued ops keeps them', () async {
      await hold([_copy('c1'), _copy('c2')]);
      await collection.updateCollectionEntry(id: 'gc_1', rating: 7);
      final queued = await queue.getPendingEntries();
      expect(queued, hasLength(1));

      when(
        () => remote.takeBackCopy('gc_1', 'c2'),
      ).thenAnswer((_) async => _copy('c2', takenBack: true));
      answerRead(
        CollectionEntrySnapshot(entry: _entry(), copies: [_copy('c1')]),
      );

      await corrections.takeBack('gc_1', 'c2');

      expect(
        (await queue.getPendingEntries()).map((entry) => entry.id),
        queued.map((entry) => entry.id),
      );
      final entry = await held();
      expect(entry?.rating, 7);
      expect(entry?.isDirty, isTrue);
    });

    test('reading the entry again lets go of a copy the server no longer '
        'counts', () async {
      await hold([_copy('c1'), _copy('c2')]);
      answerRead(
        CollectionEntrySnapshot(
          entry: _entry(),
          copies: [_copy('c1'), _copy('c2', takenBack: true)],
        ),
      );

      await corrections.readEntryAgain('gc_1');

      expect((await held())?.quantity, 1);
      expect(
        (await collection.watchCopies('gc_1').first).map((copy) => copy.id),
        ['c1'],
      );
    });

    test('a read again that fails still answers the correction', () async {
      await hold([_copy('c1'), _copy('c2')]);
      when(
        () => remote.takeBackCopy('gc_1', 'c2'),
      ).thenAnswer((_) async => _copy('c2', takenBack: true));
      when(() => remote.fetchEntry('gc_1')).thenThrow(
        const GameCollectionRemoteTransientException('offline'),
      );

      final copy = await corrections.takeBack('gc_1', 'c2');

      expect(copy.retractedAt, isNotNull);
      expect((await held())?.quantity, 2);
    });

    test('a restore of an owned copy is stored as it answers, whatever '
        'becomes of the read again', () async {
      await hold([
        CollectionCopy(id: 'c1', createdAt: DateTime.utc(2026), note: 'Old'),
      ]);
      when(
        () => remote.restoreCopyRevision('gc_1', 'c1', 'rev_1'),
      ).thenAnswer(
        (_) async => CollectionCopy(
          id: 'c1',
          createdAt: DateTime.utc(2026),
          note: 'Restored',
        ),
      );
      when(() => remote.fetchEntry('gc_1')).thenThrow(
        const GameCollectionRemoteTransientException('offline'),
      );

      await corrections.restore('gc_1', 'c1', 'rev_1');

      expect(
        (await collection.watchCopies('gc_1').first).map((copy) => copy.note),
        ['Restored'],
      );
    });
  });

  group('over fakes', () {
    late _MockRemote remote;
    late _MockCollection collection;
    late _MockGames games;

    setUp(() {
      remote = _MockRemote();
      collection = _MockCollection();
      games = _MockGames();
      when(() => collection.removalMark()).thenAnswer((_) async => 41);
      when(
        () => collection.mergeFromServer(
          any(),
          removalsSince: any(named: 'removalsSince'),
        ),
      ).thenAnswer((_) async {});
      when(
        () => games.cachePlatformGameSummaries(any()),
      ).thenAnswer((_) async {});
      when(
        () => collection.writeOwnedCopy(any(), any()),
      ).thenAnswer((_) async {});
    });

    CopyCorrections build({Future<bool> Function()? confirmSession}) =>
        CopyCorrections(
          collection: collection,
          games: games,
          remote: remote,
          confirmSession: confirmSession,
        );

    test('reads the mark before the request, the entry after it, and merges '
        'it with that mark, its game first', () async {
      final snapshot = CollectionEntrySnapshot(
        entry: _entry(),
        copies: [_copy('c1')],
      );
      when(
        () => remote.undoTakeBackCopy('gc_1', 'c1'),
      ).thenAnswer((_) async => _copy('c1'));
      when(
        () => remote.fetchEntry('gc_1'),
      ).thenAnswer((_) async => (snapshot: snapshot, summary: _summary));

      final answered = <CollectionCopy>[];
      await build().undoTakeBack('gc_1', 'c1', answered: answered.add);

      verifyInOrder([
        () => collection.removalMark(),
        () => remote.undoTakeBackCopy('gc_1', 'c1'),
        () => remote.fetchEntry('gc_1'),
        () => games.cachePlatformGameSummaries([_summary]),
        () => collection.mergeFromServer([snapshot], removalsSince: 41),
      ]);
      expect(answered, [_copy('c1')]);
    });

    test('reading the entry again reads the mark first, as after a '
        'correction', () async {
      final snapshot = CollectionEntrySnapshot(
        entry: _entry(),
        copies: [_copy('c1')],
      );
      when(
        () => remote.fetchEntry('gc_1'),
      ).thenAnswer((_) async => (snapshot: snapshot, summary: _summary));
      var asked = 0;

      await build(
        confirmSession: () async {
          asked++;
          return true;
        },
      ).readEntryAgain('gc_1');

      expect(asked, 1);
      verifyInOrder([
        () => collection.removalMark(),
        () => remote.fetchEntry('gc_1'),
        () => games.cachePlatformGameSummaries([_summary]),
        () => collection.mergeFromServer([snapshot], removalsSince: 41),
      ]);
    });

    test('reading the entry again never throws, and sends nothing for a '
        'session not confirmed', () async {
      await build(
        confirmSession: () async => false,
      ).readEntryAgain('gc_1');
      verifyZeroInteractions(remote);

      when(() => remote.fetchEntry('gc_1')).thenThrow(
        const GameCollectionRemoteTransientException('down'),
      );
      await build().readEntryAgain('gc_1');
      verifyNever(
        () => collection.mergeFromServer(
          any(),
          removalsSince: any(named: 'removalsSince'),
        ),
      );
    });

    test('a removed entry is merged without its game', () async {
      final snapshot = CollectionEntrySnapshot(
        entry: _entry(quantity: 0, deletedAt: _removedAt),
        copies: const [],
      );
      when(
        () => remote.takeBackCopy('gc_1', 'c1'),
      ).thenAnswer((_) async => _copy('c1', removed: true, takenBack: true));
      when(
        () => remote.fetchEntry('gc_1'),
      ).thenAnswer((_) async => (snapshot: snapshot, summary: _summary));

      await build().takeBack('gc_1', 'c1');

      verifyNever(() => games.cachePlatformGameSummaries(any()));
      verify(
        () => collection.mergeFromServer([snapshot], removalsSince: 41),
      ).called(1);
    });

    test('a session that is not confirmed sends nothing', () async {
      await expectLater(
        build(confirmSession: () async => false).takeBack('gc_1', 'c1'),
        throwsA(isA<HistorySessionUnconfirmed>()),
      );

      verifyZeroInteractions(remote);
    });

    test('the session is asked last before the correction, and again before '
        'the entry is read: one changed meanwhile reads nothing, and the '
        'correction still answers', () async {
      final asked = <String>[];
      final confirms = [true, false];
      when(() => collection.removalMark()).thenAnswer((_) async {
        asked.add('mark');
        return 41;
      });
      when(() => remote.takeBackCopy('gc_1', 'c1')).thenAnswer((_) async {
        asked.add('send');
        return _copy('c1', takenBack: true);
      });

      final copy = await build(
        confirmSession: () async {
          asked.add('confirm');
          return confirms.removeAt(0);
        },
      ).takeBack('gc_1', 'c1');

      expect(asked, ['mark', 'confirm', 'send', 'confirm']);
      expect(copy, _copy('c1', takenBack: true));
      verifyNever(() => remote.fetchEntry(any()));
      verifyNever(
        () => collection.mergeFromServer(
          any(),
          removalsSince: any(named: 'removalsSince'),
        ),
      );
    });

    test('a refusal is thrown as it came, and nothing is read again', () async {
      when(() => remote.takeBackCopy('gc_1', 'c1')).thenThrow(
        const GameCollectionRemotePermanentException(
          'refused',
          statusCode: 409,
          code: CollectionErrorCode.lastCopy,
        ),
      );

      await expectLater(
        build().takeBack('gc_1', 'c1'),
        throwsA(isA<GameCollectionRemotePermanentException>()),
      );
      verifyNever(() => remote.fetchEntry(any()));
    });
  });
}
