import 'package:drift/drift.dart'
    show
        ApplyInterceptor,
        BatchedStatements,
        QueryExecutor,
        QueryInterceptor,
        Value;
import 'package:drift/native.dart' show NativeDatabase;
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/collection_server_copy.dart';
import 'package:drift_storage/src/repositories/game_collection_repository_impl.dart';
import 'package:drift_storage/src/tables/game_access_table.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';

import '../support/collection_fixture.dart';
import '../support/collection_snapshots.dart';
import '../support/platform_game_fixture.dart';
import '../support/system_clock.dart';

class _MockSyncQueue extends Mock implements SyncQueueRepository {}

const _kUserId = 'user-abc';

/// A server-confirmed entry for the fixture platform game, as a hydrate reads
/// it.
GameCollection _server({
  String id = 'gc-server',
  int quantity = 3,
  String? comment = 'From the server',
  DateTime? deletedAt,
  DateTime? updatedAt,
}) => GameCollection(
  id: id,
  userId: _kUserId,
  platformGameId: kFixturePlatformGameId,
  medium: GameMedium.physical,
  quantity: quantity,
  comment: comment,
  deletedAt: deletedAt,
  createdAt: DateTime.utc(2026),
  updatedAt: updatedAt ?? DateTime.utc(2026, 2),
);

/// A server-driven write must leave a row the sync queue still owns alone
/// (#259). The hydrate is the first caller that writes server state over rows
/// the user may have changed offline, and `reconcileFromServer` would clear
/// their flags and overwrite their values — the bug #298 fixed for households.
void main() {
  setUpAll(() {
    registerFallbackValue(
      const AddToCollectionOperation(
        localId: '',
        platformGameId: '',
        medium: '',
      ),
    );
  });

  late _CopyStatements statements;
  late ServerDatabase db;
  late _MockSyncQueue queue;
  late GameCollectionRepositoryImpl repo;

  /// The removal mark every page here is merged with, read before any of
  /// them. No test here confirms a removal, so it holds nothing back; the
  /// rule it feeds is tested in game_collection_removal_mark_test.dart.
  late int mark;

  setUp(() async {
    statements = _CopyStatements();
    db = ServerDatabase(NativeDatabase.memory().interceptWith(statements));
    queue = _MockSyncQueue();
    when(() => queue.enqueue(any())).thenAnswer(
      (_) async => SyncQueueEntry(
        id: 'sq-1',
        payload: '{}',
        createdAt: DateTime.now().toUtc(),
      ),
    );
    when(
      () => queue.remapCollectionId(
        oldCollectionId: any(named: 'oldCollectionId'),
        newCollectionId: any(named: 'newCollectionId'),
      ),
    ).thenAnswer((_) async => 0);
    // A first local change lists what is queued for its entry (#548).
    when(
      () => queue.getOutstandingOpsFor(
        any(),
        including: any(named: 'including'),
      ),
    ).thenAnswer((_) async => const []);
    // A read recorded on a row that recorded none places its ops (#548).
    when(() => queue.lastDeliveredOpFor(any())).thenAnswer((_) async => null);
    repo = GameCollectionRepositoryImpl(
      db: db,
      syncQueue: queue,
      currentUserId: _kUserId,
      clock: const SystemClockService(),
    );
    mark = await repo.removalMark();
    await seedPlatformGame(db, readableBy: _kUserId);
  });

  tearDown(() async => db.close());

  /// Every row for the user, tombstones included — what the read paths hide.
  Future<List<GameCollectionsTableData>> allRows() =>
      db.select(db.gameCollectionsTable).get();

  group('mergeFromServer (#259)', () {
    test('stores a server entry the cache does not have, clean', () async {
      await repo.mergeFromServer([_server().snapshot], removalsSince: mark);

      final entry = (await repo.getCollection()).single;
      expect(entry.id, 'gc-server');
      expect(entry.quantity, 3);
      expect(entry.isDirty, isFalse);
      expect(entry.isLocalOnly, isFalse);
    });

    test('refreshes a clean row with the server values', () async {
      await repo.mergeFromServer([_server().snapshot], removalsSince: mark);
      await repo.mergeFromServer([
        _server(quantity: 5, comment: 'Edited').snapshot,
      ], removalsSince: mark);

      final entry = (await repo.getCollection()).single;
      expect(entry.quantity, 5);
      expect(entry.comment, 'Edited');
    });

    test('leaves a dirty row untouched, values and flags', () async {
      await repo.mergeFromServer([_server().snapshot], removalsSince: mark);
      await repo.updateCollectionEntry(id: 'gc-server', rating: 9);

      await repo.mergeFromServer([_server().snapshot], removalsSince: mark);

      final entry = (await repo.getCollection()).single;
      expect(entry.rating, 9);
      expect(entry.isDirty, isTrue);
    });

    test('leaves a local tombstone in place rather than bringing the entry '
        'back', () async {
      await repo.mergeFromServer([_server().snapshot], removalsSince: mark);
      await repo.removeFromCollection('gc-server');

      await repo.mergeFromServer([_server().snapshot], removalsSince: mark);

      expect(await repo.getCollection(), isEmpty);
      expect((await allRows()).single.deletedAt, isNotNull);
    });

    test('leaves a local-only entry alone when the server holds the same '
        'game under its own id', () async {
      final local = (await repo.addToCollection(
        platformGameId: kFixturePlatformGameId,
        medium: GameMedium.physical,
        quantity: 2,
      )).entry;

      await repo.mergeFromServer([
        _server(id: 'gc-other-device').snapshot,
      ], removalsSince: mark);

      final entry = (await repo.getCollection()).single;
      expect(entry.id, local.id);
      expect(entry.quantity, 2);
      expect(entry.isLocalOnly, isTrue);
      verifyNever(
        () => queue.remapCollectionId(
          oldCollectionId: any(named: 'oldCollectionId'),
          newCollectionId: any(named: 'newCollectionId'),
        ),
      );
    });

    test('a server tombstone purges a clean row', () async {
      await repo.mergeFromServer([_server().snapshot], removalsSince: mark);

      await repo.mergeFromServer([
        _server(deletedAt: DateTime.utc(2026, 3)).snapshot,
      ], removalsSince: mark);

      expect(await allRows(), isEmpty);
    });

    test('a server tombstone skips a dirty row', () async {
      await repo.mergeFromServer([_server().snapshot], removalsSince: mark);
      await repo.updateCollectionEntry(id: 'gc-server', rating: 9);

      await repo.mergeFromServer([
        _server(deletedAt: DateTime.utc(2026, 3)).snapshot,
      ], removalsSince: mark);

      final entry = (await repo.getCollection()).single;
      expect(entry.rating, 9);
      expect(entry.isDirty, isTrue);
    });

    // An older read must not roll a clean row back: a hydrate page fetched
    // before the drain acknowledged an edit still carries the pre-edit copy.
    test('keeps a clean row the server stamped later than this copy', () async {
      await repo.mergeFromServer([
        _server(quantity: 5, updatedAt: DateTime.utc(2026, 3)).snapshot,
      ], removalsSince: mark);

      await repo.mergeFromServer([_server().snapshot], removalsSince: mark);

      expect((await repo.getCollection()).single.quantity, 5);
    });

    test('an older server tombstone keeps a clean row stamped later', () async {
      await repo.mergeFromServer([
        _server(updatedAt: DateTime.utc(2026, 4)).snapshot,
      ], removalsSince: mark);

      await repo.mergeFromServer([
        _server(
          deletedAt: DateTime.utc(2026, 3),
          updatedAt: DateTime.utc(2026, 3),
        ).snapshot,
      ], removalsSince: mark);

      expect(await repo.getCollection(), hasLength(1));
    });

    test("rejects a page holding another user's entry, and writes none of "
        'it', () async {
      final foreign = _server(id: 'gc-foreign')
          .copyWith(userId: 'someone-else');

      await expectLater(
        repo.mergeFromServer([
          _server().snapshot,
          foreign.snapshot,
        ], removalsSince: mark),
        throwsStateError,
      );
      expect(await allRows(), isEmpty);
    });

    test('never closes a queue entry', () async {
      await repo.mergeFromServer([_server().snapshot], removalsSince: mark);

      verifyNever(() => queue.markCompleted(any()));
    });
  });

  group('the collection record (#469)', () {
    test('a merge with a removal and a live entry for the same platform game '
        'keeps the record and the rows', () async {
      await repo.mergeFromServer([_server().snapshot], removalsSince: mark);

      // Removed in one medium and added in the other, on another device.
      await repo.mergeFromServer([
        _server(deletedAt: DateTime.utc(2026, 3)).snapshot,
        _server(id: 'gc-digital').copyWith(medium: GameMedium.digital).snapshot,
      ], removalsSince: mark);

      expect((await allRows()).single.id, 'gc-digital');
      expect(await platformGameRecords(db, _kUserId), {
        cacheAccessSourceCollection,
      });
      expect(await gameRecords(db, _kUserId), {cacheAccessSourceCollection});
      expect(await db.select(db.platformGamesTable).get(), hasLength(1));
      expect(await db.select(db.gamesTable).get(), hasLength(1));
    });

    test('a merged removal of the last entry ends the record', () async {
      await repo.mergeFromServer([_server().snapshot], removalsSince: mark);

      await repo.mergeFromServer([
        _server(deletedAt: DateTime.utc(2026, 3)).snapshot,
      ], removalsSince: mark);

      expect(await platformGameRecords(db, _kUserId), isEmpty);
      expect(await gameRecords(db, _kUserId), isEmpty);
      expect(await db.select(db.platformGamesTable).get(), isEmpty);
      expect(await db.select(db.gamesTable).get(), isEmpty);
    });
  });

  group('copies (#1134)', () {
    late CollectionFixture f;

    setUp(() => f = CollectionFixture.over(db));

    test("stores a new entry's copies with it, owner fields and all", () async {
      final copy = CollectionCopy(
        id: 's1',
        release: const CopyRelease(
          id: 'rel-1',
          editionName: 'Deluxe',
          releaseYear: 2018,
        ),
        condition: GameCondition.good,
        acquiredOn: PartialDate.year(2019),
        acquiredFrom: 'A friend',
        pricePaid: const Money(amount: 4999, currency: 'USD'),
        currentValue: const Money(amount: 12000, currency: 'JPY'),
        note: 'First edition',
        createdAt: DateTime.utc(2026),
      );

      await f.hydrate(f.server().withCopies([copy, serverCopy('s2')]));

      expect((await f.row()).quantity, 2);
      expect(await f.repo.watchCopies(CollectionFixture.serverId).first, [
        copy,
        serverCopy('s2'),
      ]);
    });

    test("a hydrate refreshes a clean entry's copies", () async {
      await f.hydrate(f.owning(['s1', 's2']));

      // One edited, one removed and one added on another device.
      await f.hydrate(
        f.server().withCopies([
          serverCopy('s1', note: 'Edited'),
          serverCopy('s3'),
        ]),
      );

      final copies = await f.copyRows();
      expect(copies.map((copy) => copy.id), ['s1', 's3']);
      expect(copies.first.note, 'Edited');
      expect((await f.row()).quantity, 2);
    });

    test("and leaves a dirty entry's alone", () async {
      await f.hydrate(f.owning(['s1', 's2']));
      await f.removeCopy('s2');
      final add = await f.addCopy();

      await f.hydrate(f.owning(['s1', 's2', 's3']));

      expect(await f.owned(), {'s1', f.copyIdOf(add)});
      expect(await f.beingRemoved(), {'s2'});
      expect((await f.row()).quantity, 2);
    });

    test('a null release clears it on a clean row (#404)', () async {
      await f.hydrate(
        f.server().withCopies([
          serverCopy('s1').copyWith(
            release: const CopyRelease(
              id: 'rel-1',
              editionName: 'Deluxe',
              releaseYear: 2018,
            ),
          ),
        ]),
      );
      expect((await f.copyRows()).single.releaseId, 'rel-1');

      // The edition was deleted, or taken off the copy.
      await f.hydrate(f.owning(['s1']));

      final copy = (await f.copyRows()).single;
      expect(copy.releaseId, isNull);
      expect(copy.editionName, isNull);
      expect(copy.releaseYear, isNull);
    });

    test('an entry cached before copies were gets its own from a read no '
        'newer than its row', () async {
      // As the upgrade leaves one: a quantity, and no copy.
      final cached = f.server();
      await db
          .into(db.gameCollectionsTable)
          .insert(
            GameCollectionsTableCompanion.insert(
              id: cached.id,
              userId: cached.userId,
              platformGameId: cached.platformGameId,
              medium: cached.medium.toWire(),
              quantity: const Value(2),
              createdAt: cached.createdAt,
              updatedAt: cached.updatedAt,
            ),
          );

      await f.hydrate(f.owning(['s1', 's2']));

      expect(await f.owned(), {'s1', 's2'});
    });

    test('stores no copy the server has removed or taken back', () async {
      await f.hydrate(
        f.server().withCopies([
          serverCopy('s1'),
          serverCopy('s2').copyWith(removedAt: DateTime.utc(2026, 4)),
          serverCopy('s3').copyWith(retractedAt: DateTime.utc(2026, 4)),
        ]),
      );

      expect((await f.copyRows()).map((copy) => copy.id), ['s1']);
    });

    test("a server tombstone takes the entry's copies with it", () async {
      await f.hydrate(f.owning(['s1', 's2']));

      await f.hydrate(f.removed());

      expect(await f.rows(), isEmpty);
      expect(await f.allCopyRows(), isEmpty);
    });

    test("a clean row under another id gives way to the server's entry and "
        'its copies', () async {
      await f.hydrate(f.owning(['old-1', 'old-2'], id: 'gc-old'));

      await f.hydrate(f.owning(['s1']));

      expect((await f.row()).id, CollectionFixture.serverId);
      expect((await f.allCopyRows()).map((copy) => copy.id), ['s1']);
      expect(f.repo.reconciledCollectionEntryId('gc-old'), 'gc-server');
    });

    test('each entry of a page gets its own copies', () async {
      await seedPlatformGame(db, id: 'pg-2', gameId: 'game-2');
      final other = f
          .server(id: 'gc-other')
          .copyWith(platformGameId: 'pg-2')
          .withCopies([serverCopy('o1'), serverCopy('o2')]);

      await f.repo.mergeFromServer([
        f.owning(['s1']),
        other,
      ], removalsSince: await f.repo.removalMark());

      expect(await f.owned(), {'s1'});
      expect(await f.owned('gc-other'), {'o1', 'o2'});
    });

    test('a page with a tombstone and the live entry of one game, under '
        "another id, keeps the live entry's copies", () async {
      await f.hydrate(f.owning(['s1', 's2']));

      // The purge for the tombstone takes the live row and its copies, and
      // the live entry after it puts both back.
      await f.repo.mergeFromServer([
        f.removed(id: 'gc-old'),
        f.owning(['s1', 's2']),
      ], removalsSince: await f.repo.removalMark());

      final row = await f.row();
      expect(row.id, CollectionFixture.serverId);
      expect(row.quantity, 2);
      expect(await f.owned(), {'s1', 's2'});
    });

    group('a page is cheap to merge', () {
      Future<List<CollectionEntrySnapshot>> page() async {
        await seedPlatformGame(db, id: 'pg-2', gameId: 'game-2');
        await seedPlatformGame(db, id: 'pg-3', gameId: 'game-3');
        return [
          f.owning(['s1', 's2']),
          f.server(id: 'gc-2').copyWith(platformGameId: 'pg-2').withCopies([
            serverCopy('t1'),
          ]),
          f.server(id: 'gc-3').copyWith(platformGameId: 'pg-3').withCopies([
            // Added under a key, as the owner reads it.
            serverCopy('u1').copyWith(clientRequestId: 'key-u1'),
          ]),
        ];
      }

      test('the copies stored for its entries are read once', () async {
        final entries = await page();
        final mark = await f.repo.removalMark();
        statements.clear();

        await f.repo.mergeFromServer(entries, removalsSince: mark);

        expect(statements.reads, 1);
      });

      test('copies that come back as they are stored are not written '
          'again', () async {
        final entries = await page();
        final mark = await f.repo.removalMark();
        await f.repo.mergeFromServer(entries, removalsSince: mark);
        statements.clear();

        await f.repo.mergeFromServer(entries, removalsSince: mark);

        expect(statements.writes, isEmpty);
        expect(await f.allCopyRows(), hasLength(4));
      });

      test('only the entry whose copies changed is written', () async {
        final entries = await page();
        final mark = await f.repo.removalMark();
        await f.repo.mergeFromServer(entries, removalsSince: mark);
        statements.clear();

        await f.repo.mergeFromServer([
          entries[0],
          f.server(id: 'gc-2').copyWith(platformGameId: 'pg-2').withCopies([
            serverCopy('t1', note: 'Edited'),
          ]),
          entries[2],
        ], removalsSince: mark);

        // The entry's copies deleted, and the one put back.
        expect(statements.writes, hasLength(2));
        expect((await f.copyRows('gc-2')).single.note, 'Edited');
      });

      test('an entry the page names twice ends as its last copy of it, '
          'though that is what was stored before the first', () async {
        await f.hydrate(f.owning(['s1']));

        await f.repo.mergeFromServer([
          f.owning(['s1', 's2']),
          f.owning(['s1']),
        ], removalsSince: await f.repo.removalMark());

        expect(await f.owned(), {'s1'});
        expect((await f.row()).quantity, 1);
      });
    });
  });

  group("a row the queue owns takes the server's copy as its record of it, "
      'and nothing else (#548)', () {
    late CollectionFixture f;

    setUp(() => f = CollectionFixture.over(db));

    test('its values, flags and copies stay as they were', () async {
      await f.seedConfirmed(['s1', 's2'], rating: 7);
      await f.update(comment: 'Mine');
      final before = await f.row();
      final copies = await f.allCopyRows();
      statements.clear();

      await f.hydrate(
        f.owning(['s1', 's3'], rating: 9, updatedAt: DateTime.utc(2026, 4)),
      );

      final after = await f.row();
      final copy = CollectionServerCopy.decode(after.serverCopy)!.snapshot;
      expect(copy.entry.rating, 9);
      expect({for (final listed in copy.copies) listed.id}, {'s1', 's3'});
      expect(after.copyWith(serverCopy: Value(before.serverCopy)), before);
      expect(await f.allCopyRows(), copies);
      expect(statements.writes, isEmpty);
    });

    test('a page that changes nothing wakes no watcher, entries and copies '
        'both', () async {
      await f.seedConfirmed(['s1'], rating: 7);
      await f.update(comment: 'Mine');
      final page = f.owning(
        ['s1', 's2'],
        rating: 9,
        updatedAt: DateTime.utc(2026, 4),
      );
      await f.hydrate(page);
      final recorded = (await f.row()).serverCopy;
      final entries = <List<GameCollection>>[];
      final copies = <List<CollectionCopy>>[];
      final watching = [
        f.repo.watchCollection().listen(entries.add),
        f.repo.watchCopies(CollectionFixture.serverId).listen(copies.add),
      ];
      addTearDown(
        () => Future.wait([
          for (final subscription in watching) subscription.cancel(),
        ]),
      );
      await pumpEventQueue();

      // The same page again, and one older than it.
      await f.hydrate(page);
      await f.hydrate(f.owning(['s1'], updatedAt: DateTime.utc(2026, 3)));
      await pumpEventQueue();

      expect((await f.row()).serverCopy, recorded);
      expect(entries, hasLength(1));
      expect(copies, hasLength(1));
    });
  });
}

/// Counts the statements that name `collection_copies`. A copy deleted with
/// its entry is SQLite's own doing, and is not one.
class _CopyStatements extends QueryInterceptor {
  int reads = 0;
  final List<String> writes = [];

  void clear() {
    reads = 0;
    writes.clear();
  }

  static bool _namesCopies(String statement) =>
      statement.contains('collection_copies');

  void _wrote(String statement) {
    if (_namesCopies(statement)) writes.add(statement);
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (_namesCopies(statement)) reads++;
    return executor.runSelect(statement, args);
  }

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _wrote(statement);
    return executor.runInsert(statement, args);
  }

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _wrote(statement);
    return executor.runUpdate(statement, args);
  }

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _wrote(statement);
    return executor.runDelete(statement, args);
  }

  @override
  Future<void> runBatched(
    QueryExecutor executor,
    BatchedStatements statements,
  ) {
    statements.statements.forEach(_wrote);
    return executor.runBatched(statements);
  }
}
