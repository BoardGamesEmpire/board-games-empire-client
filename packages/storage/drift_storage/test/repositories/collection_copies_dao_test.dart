import 'package:drift/drift.dart' show Value;
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/collection_copies_dao.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';

import '../support/platform_game_fixture.dart';

const _kEntryId = 'gc-1';
const _kOtherEntryId = 'gc-2';
final _kAt = DateTime.utc(2026, 11, 28, 12);

/// A copy with every field an owned copy can have, each its own value, so a
/// column read into the wrong field shows.
final _fullCopy = CollectionCopy(
  id: 'copy-full',
  release: const CopyRelease(
    id: 'rel-1',
    editionName: 'Deluxe',
    releaseYear: 2018,
  ),
  condition: GameCondition.brandNew,
  acquiredOn: PartialDate.month(2019, 3),
  acquiredFrom: 'A friend',
  pricePaid: const Money(amount: 4999, currency: 'USD'),
  currentValue: const Money(amount: 12000, currency: 'JPY'),
  note: 'First edition',
  createdAt: _kAt,
);

/// The statements over `collection_copies` (#1134).
void main() {
  late ServerDatabase db;
  late CollectionCopiesDao dao;

  setUp(() async {
    db = inMemoryServerDatabase();
    dao = CollectionCopiesDao(db);
    await seedPlatformGame(db);
    for (final (id, medium) in [
      (_kEntryId, 'Physical'),
      (_kOtherEntryId, 'Digital'),
    ]) {
      await db
          .into(db.gameCollectionsTable)
          .insert(
            GameCollectionsTableCompanion.insert(
              id: id,
              userId: 'user-1',
              platformGameId: kFixturePlatformGameId,
              medium: medium,
              createdAt: _kAt,
              updatedAt: _kAt,
            ),
          );
    }
  });

  tearDown(() => db.close());

  Future<List<CollectionCopiesTableData>> rows(String entryId) => (db.select(
    db.collectionCopiesTable,
  )..where((t) => t.entryId.equals(entryId))).get();

  Future<Set<String>> ids(String entryId) async => {
    for (final row in await rows(entryId)) row.id,
  };

  Future<CollectionCopy> only(String entryId) async =>
      CollectionCopiesDao.fromRow((await rows(entryId)).single);

  group('a stored copy', () {
    test('reads back as it was written', () async {
      await dao.replaceAll(_kEntryId, [_fullCopy]);

      expect(await only(_kEntryId), _fullCopy);
    });

    test('with nothing said about it reads back with nothing', () async {
      const bare = CollectionCopy(id: 'copy-bare');
      await dao.replaceAll(_kEntryId, const [bare]);

      expect(await only(_kEntryId), bare);
    });

    test('with an edition of no name or year keeps its id', () async {
      const copy = CollectionCopy(
        id: 'copy-1',
        release: CopyRelease(id: 'rel-1'),
      );
      await dao.replaceAll(_kEntryId, const [copy]);

      expect(await only(_kEntryId), copy);
    });

    test('holding a condition or date no build here knows reads without '
        'it', () async {
      // As a newer build left it, before a downgrade kept the database.
      await db
          .into(db.collectionCopiesTable)
          .insert(
            CollectionCopiesTableCompanion.insert(
              id: 'copy-1',
              entryId: _kEntryId,
              condition: const Value('Mint'),
              acquiredOn: const Value('spring 2019'),
              note: const Value('Kept'),
            ),
          );

      expect(
        await only(_kEntryId),
        const CollectionCopy(id: 'copy-1', note: 'Kept'),
      );
    });

    test('holding half a price reads without it', () async {
      await db
          .into(db.collectionCopiesTable)
          .insert(
            CollectionCopiesTableCompanion.insert(
              id: 'copy-1',
              entryId: _kEntryId,
              pricePaidAmount: const Value(4999),
              currentValueCurrency: const Value('USD'),
            ),
          );

      final copy = await only(_kEntryId);

      expect(copy.pricePaid, isNull);
      expect(copy.currentValue, isNull);
    });
  });

  group('insertLocal()', () {
    test('stores what was said about a copy the server has not seen', () async {
      await dao.insertLocal(
        entryId: _kEntryId,
        copyId: 'copy-key',
        draft: CopyDraft(
          condition: GameCondition.poor,
          acquiredOn: PartialDate.year(2020),
          acquiredFrom: 'A shop',
          pricePaid: const Money(amount: 100, currency: 'EUR'),
          currentValue: const Money(amount: 200, currency: 'GBP'),
          note: 'Boxed',
        ),
        createdAt: _kAt,
      );

      expect(
        await only(_kEntryId),
        CollectionCopy(
          id: 'copy-key',
          condition: GameCondition.poor,
          acquiredOn: PartialDate.year(2020),
          acquiredFrom: 'A shop',
          pricePaid: const Money(amount: 100, currency: 'EUR'),
          currentValue: const Money(amount: 200, currency: 'GBP'),
          note: 'Boxed',
          createdAt: _kAt,
          isLocalOnly: true,
        ),
      );
    });
  });

  group('replaceAll()', () {
    test("puts the copies given in place of the entry's, and leaves another "
        "entry's alone", () async {
      await dao.replaceAll(_kEntryId, const [
        CollectionCopy(id: 'copy-1'),
        CollectionCopy(id: 'copy-2'),
      ]);
      await dao.replaceAll(_kOtherEntryId, const [
        CollectionCopy(id: 'copy-other'),
      ]);

      await dao.replaceAll(_kEntryId, [
        const CollectionCopy(id: 'copy-2', note: 'Read again'),
        _fullCopy,
      ]);

      expect(await ids(_kEntryId), {'copy-2', 'copy-full'});
      expect(await ids(_kOtherEntryId), {'copy-other'});
    });

    test('keeps no copy that is removed or taken back', () async {
      await dao.replaceAll(_kEntryId, [
        const CollectionCopy(id: 'copy-owned'),
        CollectionCopy(id: 'copy-removed', removedAt: _kAt),
        CollectionCopy(id: 'copy-taken-back', retractedAt: _kAt),
      ]);

      expect(await ids(_kEntryId), {'copy-owned'});
    });

    test('takes a copy stored under another entry', () async {
      // The entry moved, and its copies came with the server's answer before
      // the stale row went.
      await dao.replaceAll(_kOtherEntryId, const [
        CollectionCopy(id: 'copy-1', note: 'Old'),
      ]);

      await dao.replaceAll(_kEntryId, const [CollectionCopy(id: 'copy-1')]);

      expect(await ids(_kOtherEntryId), isEmpty);
      expect(await only(_kEntryId), const CollectionCopy(id: 'copy-1'));
    });

    test('with none leaves none', () async {
      await dao.replaceAll(_kEntryId, const [CollectionCopy(id: 'copy-1')]);

      await dao.replaceAll(_kEntryId, const []);

      expect(await ids(_kEntryId), isEmpty);
    });
  });

  group('find()', () {
    test('finds a copy of the entry, one being removed included, and no other '
        "entry's", () async {
      await dao.replaceAll(_kEntryId, const [CollectionCopy(id: 'copy-1')]);
      await dao.markRemoved('copy-1', at: _kAt);

      final found = await dao.find(entryId: _kEntryId, copyId: 'copy-1');

      expect(found?.removedAt, _kAt);
      expect(
        await dao.find(entryId: _kOtherEntryId, copyId: 'copy-1'),
        isNull,
      );
      expect(await dao.find(entryId: _kEntryId, copyId: 'copy-2'), isNull);
    });
  });

  group('marking', () {
    setUp(() async {
      await dao.replaceAll(_kEntryId, const [
        CollectionCopy(id: 'copy-1', note: 'Kept'),
        CollectionCopy(id: 'copy-2'),
      ]);
      await dao.replaceAll(_kOtherEntryId, const [
        CollectionCopy(id: 'copy-other'),
      ]);
    });

    Future<Map<String, DateTime?>> marks() async => {
      for (final row in await db.select(db.collectionCopiesTable).get())
        row.id: row.removedAt,
    };

    test('markRemoved() marks one copy and leaves what it says', () async {
      await dao.markRemoved('copy-1', at: _kAt);

      expect(await marks(), {
        'copy-1': _kAt,
        'copy-2': null,
        'copy-other': null,
      });
      final row = (await rows(_kEntryId)).singleWhere((r) => r.id == 'copy-1');
      expect(row.note, 'Kept');
      expect(CollectionCopiesDao.fromRow(row).isOwned, isFalse);
    });

    test('markAllRemoved() marks the copies of one entry that are not marked '
        'yet', () async {
      await dao.markRemoved('copy-1', at: _kAt);
      final later = _kAt.add(const Duration(hours: 1));

      await dao.markAllRemoved(_kEntryId, at: later);

      expect(await marks(), {
        'copy-1': _kAt,
        'copy-2': later,
        'copy-other': null,
      });
    });
  });

  group('moveToEntry()', () {
    test(
      'keeps the copies when the entry they were under is deleted',
      () async {
        await dao.replaceAll(_kEntryId, [_fullCopy]);
        await dao.markRemoved(_fullCopy.id, at: _kAt);

        await dao.moveToEntry(from: _kEntryId, to: _kOtherEntryId);
        await (db.delete(
          db.gameCollectionsTable,
        )..where((t) => t.id.equals(_kEntryId))).go();

        expect(
          await only(_kOtherEntryId),
          _fullCopy.copyWith(removedAt: _kAt),
        );
      },
    );

    test('moves them to an entry of the same triplet, once the one they were '
        'under is no longer live', () async {
      // The unique index lets no two live entries share a triplet, and the
      // copies need the entry they move to.
      await dao.replaceAll(_kEntryId, [_fullCopy]);
      final server = GameCollectionsTableCompanion.insert(
        id: 'gc-server',
        userId: 'user-1',
        platformGameId: kFixturePlatformGameId,
        medium: 'Physical',
        createdAt: _kAt,
        updatedAt: _kAt,
      );

      await db.transaction(() async {
        await (db.update(db.gameCollectionsTable)
              ..where((t) => t.id.equals(_kEntryId)))
            .write(GameCollectionsTableCompanion(deletedAt: Value(_kAt)));
        await db.into(db.gameCollectionsTable).insertOnConflictUpdate(server);
        await dao.moveToEntry(from: _kEntryId, to: 'gc-server');
        await (db.delete(
          db.gameCollectionsTable,
        )..where((t) => t.id.equals(_kEntryId))).go();
      });

      expect(await only('gc-server'), _fullCopy);
    });
  });
}
