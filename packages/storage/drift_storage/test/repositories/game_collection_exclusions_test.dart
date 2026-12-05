import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/collection_sharing_repository_impl.dart';
import 'package:drift_storage/src/repositories/game_collection_repository_impl.dart';
import 'package:drift_storage/src/repositories/sync_queue_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';

import '../support/collection_snapshots.dart';
import '../support/fixed_clock.dart';
import '../support/platform_game_fixture.dart';

const _kUserId = 'user-abc';
const _kOtherUserId = 'user-other';
const _kServerId = 'gc-server';
const _kH1 = 'h-1';
const _kH2 = 'h-2';
const _kMe1 = 'm-me-1';
const _kMe2 = 'm-me-2';
const _kOther1 = 'm-other-1';
const _kOtherPlatformGameId = 'pg-2';

final _start = DateTime.utc(2026, 12, 3, 9);
final _serverExcludedAt = DateTime.utc(2026, 11, 20, 18);

/// The server's copy of the fixture entry.
GameCollection _server({
  String id = _kServerId,
  String platformGameId = kFixturePlatformGameId,
  int? rating,
  DateTime? deletedAt,
}) => GameCollection(
  id: id,
  userId: _kUserId,
  platformGameId: platformGameId,
  medium: GameMedium.physical,
  rating: rating,
  deletedAt: deletedAt,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026, 2),
);

/// The server's excluded game of the fixture entry.
ExcludedGame _serverExcluded({
  String householdId = _kH1,
  String entryId = _kServerId,
  String? reason,
}) => ExcludedGame(
  householdId: householdId,
  collectionEntryId: entryId,
  gameId: kFixtureGameId,
  title: 'Test Game',
  platformGameId: kFixturePlatformGameId,
  reason: reason,
  excludedAt: _serverExcludedAt,
);

/// A queue whose completion can be made to fail, as a scope popping during
/// an acknowledgement makes it.
class _FailableQueue extends SyncQueueRepositoryImpl {
  _FailableQueue(super._db, FixedClockService super._clock)
    : super(userId: _kUserId, localNowUtc: _clock.nowUtc);

  bool failCompletion = false;

  @override
  Future<void> markCompleted(String id) async {
    if (failCompletion) throw StateError('The scope popped');
    return super.markCompleted(id);
  }
}

/// A collection entry's queued exclusions and its excluded games follow the
/// entry (#493): to the id its add lands under, and out with a discarded add.
/// They are not the entry's own ops, so they take no part in its replay, its
/// dirtiness or which of its ops a discard takes.
///
/// The real repositories over the real queue on one database, as a device
/// runs them.
void main() {
  late ServerDatabase db;
  late FixedClockService clock;
  late _FailableQueue queue;
  late GameCollectionRepositoryImpl repo;
  late CollectionSharingRepositoryImpl sharing;

  Future<void> seedMembership(String householdId, String memberId) async {
    await db
        .into(db.householdsTable)
        .insertOnConflictUpdate(
          HouseholdsTableCompanion.insert(
            id: householdId,
            name: 'Household $householdId',
            createdAt: _start,
            updatedAt: _start,
          ),
        );
    await db
        .into(db.householdMembersTable)
        .insert(
          HouseholdMembersTableCompanion.insert(
            id: memberId,
            userId: memberId.startsWith('m-me') ? _kUserId : _kOtherUserId,
            householdId: householdId,
            createdAt: _start,
            updatedAt: _start,
          ),
        );
  }

  setUp(() async {
    db = inMemoryServerDatabase();
    clock = FixedClockService(_start);
    queue = _FailableQueue(db, clock);
    repo = GameCollectionRepositoryImpl(
      db: db,
      syncQueue: queue,
      currentUserId: _kUserId,
      clock: clock,
    );
    sharing = CollectionSharingRepositoryImpl(
      db,
      userId: _kUserId,
      syncQueue: queue,
      clock: clock,
    );
    // Another reader keeps the games cached when this user's last entry on
    // one goes.
    await seedPlatformGame(db, readableBy: _kOtherUserId);
    await seedPlatformGame(
      db,
      id: _kOtherPlatformGameId,
      gameId: 'game-2',
      readableBy: _kOtherUserId,
    );
    await seedMembership(_kH1, _kMe1);
    await seedMembership(_kH2, _kMe2);
    await seedMembership(_kH1, _kOther1);
  });

  tearDown(() async {
    await sharing.onDispose();
    await repo.onDispose();
    await queue.onDispose();
    await db.close();
  });

  /// Moves the clock on, so the queue orders and stamps by time.
  void tick() => clock.current = clock.current.add(const Duration(seconds: 1));

  Future<GameCollection> add({
    String platformGameId = kFixturePlatformGameId,
  }) async {
    tick();
    return (await repo.addToCollection(
      platformGameId: platformGameId,
      medium: GameMedium.physical,
    )).entry;
  }

  GameCollectionListItem itemOf(GameCollection entry) => GameCollectionListItem(
    entry: entry,
    gameId: entry.platformGameId == kFixturePlatformGameId
        ? kFixtureGameId
        : 'game-2',
    title: 'Test Game',
    platformName: 'Tabletop',
  );

  Future<void> exclude(String householdId, GameCollection entry) async {
    tick();
    await sharing.excludeGames(householdId, [itemOf(entry)]);
  }

  Future<void> setReason(
    String householdId,
    String entryId,
    String? reason,
  ) async {
    tick();
    await sharing.setExclusionReason(householdId, entryId, reason);
  }

  /// The op queued last.
  Future<SyncQueueEntry> newest() async =>
      (await queue.getOutstandingEntries()).last;

  Future<SyncQueueEntry> park(SyncQueueEntry entry) async {
    await queue.park(entry.id, error: 'rejected: 400');
    return entry;
  }

  /// [entry] sent and answered with [snapshot].
  Future<void> acknowledge(
    SyncQueueEntry entry,
    CollectionEntrySnapshot snapshot,
  ) async {
    tick();
    expect(await queue.claim(entry.id), isTrue);
    await repo.reconcileFromServer(snapshot, completedSyncQueueId: entry.id);
  }

  /// [entry], an exclusion, sent and answered with [game].
  Future<void> settleExcluded(SyncQueueEntry entry, ExcludedGame game) async {
    tick();
    expect(await queue.claim(entry.id), isTrue);
    await sharing.settleExcluded(game, completedSyncQueueId: entry.id);
  }

  /// The fixture entry added and confirmed under [_kServerId], with nothing
  /// left queued.
  Future<GameCollection> seedConfirmed() async {
    await add();
    await acknowledge(await newest(), _server().snapshot);
    await queue.purgeCompleted();
    return (await repo.getCollection()).single;
  }

  /// What every outstanding op says, in queue order.
  Future<List<Map<String, dynamic>>> queued() async => [
    for (final entry in await queue.getOutstandingEntries())
      entry.operation.toJson(),
  ];

  /// Every excluded game row, by member and entry: its state, reason and
  /// when the server excluded it.
  Future<Map<(String, String), (ExcludedGameState, String?, DateTime?)>>
  excludedRows() async => {
    for (final row in await db.select(db.householdExcludedGamesTable).get())
      (row.memberId, row.collectionEntryId): (
        ExcludedGameState.values.byName(row.state),
        row.reason,
        row.excludedAt,
      ),
  };

  /// Another user's excluded game under the entry id [entryId] in the first
  /// household, as no id should be: only the user's own rows follow an entry.
  Future<void> seedOthersRow(String entryId) => db
      .into(db.householdExcludedGamesTable)
      .insert(
        HouseholdExcludedGamesTableCompanion.insert(
          memberId: _kOther1,
          householdId: _kH1,
          collectionEntryId: entryId,
          gameId: kFixtureGameId,
          title: 'Test Game',
          platformGameId: kFixturePlatformGameId,
          state: ExcludedGameState.excluded.name,
        ),
      );

  Future<GameCollectionsTableData?> entryRow(String id) => (db.select(
    db.gameCollectionsTable,
  )..where((t) => t.id.equals(id))).getSingleOrNull();

  Map<String, dynamic> exclusion(
    String householdId,
    String entryId, {
    bool sendsReason = false,
    String? reason,
  }) => ExcludeGameOperation(
    householdId: householdId,
    collectionEntryId: entryId,
    sendsReason: sendsReason,
    reason: reason,
  ).toJson();

  /// An op of the entry's own, of [type], naming [entryId].
  Matcher ownOp(String type, String entryId) => isA<Map<String, dynamic>>()
      .having((op) => op['type'], 'type', type)
      .having((op) => op['collection_id'] ?? op['local_id'], 'entry', entryId);

  Map<String, dynamic> restore(String householdId, String entryId) =>
      RestoreExcludedGameOperation(
        householdId: householdId,
        collectionEntryId: entryId,
      ).toJson();

  group('an add that lands under the server id', () {
    test('remapping an entry rewrites its queued exclusions and their rows, '
        'and leaves every other entry alone', () async {
      final other = await add(platformGameId: _kOtherPlatformGameId);
      await exclude(_kH1, other);
      final added = await add();
      final addOp = await newest();
      await exclude(_kH1, added);
      await exclude(_kH2, added);
      await setReason(_kH1, added.id, 'Too long');

      await acknowledge(addOp, _server().snapshot);

      expect(await queued(), [
        ownOp(AddToCollectionOperation.type, other.id),
        exclusion(_kH1, other.id),
        exclusion(_kH1, _kServerId),
        exclusion(_kH2, _kServerId),
        exclusion(_kH1, _kServerId, sendsReason: true, reason: 'Too long'),
      ]);
      expect(await excludedRows(), {
        (_kMe1, other.id): (ExcludedGameState.waitingToExclude, null, null),
        (_kMe1, _kServerId): (
          ExcludedGameState.waitingToExclude,
          'Too long',
          null,
        ),
        (_kMe2, _kServerId): (ExcludedGameState.waitingToExclude, null, null),
      });
      final shown = (await sharing.watchExcludedGames(_kH2).first)!;
      expect(shown.single.collectionEntryId, _kServerId);
      expect(
        shown.single.platformName,
        'Tabletop',
        reason: 'joined to the entry under the id it moved to',
      );
      expect(
        (await entryRow(_kServerId))!.isDirty,
        isFalse,
        reason: 'an exclusion is not an op of the entry',
      );
    });

    test('the rows move with the ops, in one transaction: an acknowledgement '
        'that fails moves neither', () async {
      final added = await add();
      final addOp = await newest();
      await exclude(_kH1, added);
      final (queuedBefore, rowsBefore) = (await queued(), await excludedRows());

      queue.failCompletion = true;
      tick();
      expect(await queue.claim(addOp.id), isTrue);
      await expectLater(
        repo.reconcileFromServer(
          _server().snapshot,
          completedSyncQueueId: addOp.id,
        ),
        throwsStateError,
      );

      expect(await queued(), queuedBefore);
      expect(await excludedRows(), rowsBefore);
      expect(
        await excludedRows(),
        contains((_kMe1, added.id)),
        reason: 'still under the local id, with its op',
      );
    });

    test('landing on an entry the server already excludes keeps what the '
        'server holds, with the moved exclusions over it', () async {
      // The server lists the game excluded: another device added and
      // excluded it, and this one's add lands on that entry.
      await sharing.cacheExcludedGames(_kH1, [
        _serverExcluded(reason: 'Server note'),
      ], settledSince: await sharing.excludedGamesMark());
      await sharing.cacheExcludedGames(_kH2, [
        _serverExcluded(householdId: _kH2, reason: 'Kept'),
      ], settledSince: await sharing.excludedGamesMark());
      final added = await add();
      final addOp = await newest();
      // Excluded here too, with no reason, so the server keeps its own.
      await exclude(_kH1, added);
      // Excluded here with a reason of its own, which the server will take.
      await exclude(_kH2, added);
      await setReason(_kH2, added.id, 'Mine');

      await acknowledge(addOp, _server().snapshot);

      expect(await excludedRows(), {
        (_kMe1, _kServerId): (
          ExcludedGameState.waitingToExclude,
          'Server note',
          _serverExcludedAt,
        ),
        (_kMe2, _kServerId): (
          ExcludedGameState.waitingToExclude,
          'Mine',
          _serverExcludedAt,
        ),
      });
      expect(await queued(), [
        exclusion(_kH1, _kServerId),
        exclusion(_kH2, _kServerId),
        exclusion(_kH2, _kServerId, sendsReason: true, reason: 'Mine'),
      ]);
    });

    test('a game excluded and put back under the local id leaves the '
        "server's exclusion being put back", () async {
      await sharing.cacheExcludedGames(_kH1, [
        _serverExcluded(),
      ], settledSince: await sharing.excludedGamesMark());
      final added = await add();
      final addOp = await newest();
      await exclude(_kH1, added);
      tick();
      await sharing.restoreExcludedGame(_kH1, added.id);
      expect(await excludedRows(), {
        (_kMe1, _kServerId): (
          ExcludedGameState.excluded,
          null,
          _serverExcludedAt,
        ),
      });

      await acknowledge(addOp, _server().snapshot);

      expect(await excludedRows(), {
        (_kMe1, _kServerId): (
          ExcludedGameState.waitingToRestore,
          null,
          _serverExcludedAt,
        ),
      });
      expect(await sharing.watchExcludedGames(_kH1).first, isEmpty);
      expect(await queued(), [
        exclusion(_kH1, _kServerId),
        restore(_kH1, _kServerId),
      ]);
    });

    test("moves only the viewer's own rows", () async {
      final added = await add();
      final addOp = await newest();
      await exclude(_kH1, added);
      await seedOthersRow(added.id);

      await acknowledge(addOp, _server().snapshot);

      expect(
        (await excludedRows()).keys,
        unorderedEquals([(_kMe1, _kServerId), (_kOther1, added.id)]),
      );
    });

    test('an exclusion, a reason and a restore made on the local id just '
        'after the add lands follow the entry to the server id', () async {
      final added = await add();
      final addOp = await newest();
      await exclude(_kH1, added);

      await acknowledge(addOp, _server().snapshot);
      // The picker and the excluded games list still hold the local id.
      await exclude(_kH2, added);
      await setReason(_kH1, added.id, 'Too long');
      tick();
      final restored = await sharing.restoreExcludedGame(_kH2, added.id);

      expect(
        (restored.operation as RestoreExcludedGameOperation).collectionEntryId,
        _kServerId,
      );
      expect(await queued(), [
        exclusion(_kH1, _kServerId),
        exclusion(_kH2, _kServerId),
        exclusion(_kH1, _kServerId, sendsReason: true, reason: 'Too long'),
        restore(_kH2, _kServerId),
      ]);
      expect(await excludedRows(), {
        (_kMe1, _kServerId): (
          ExcludedGameState.waitingToExclude,
          'Too long',
          null,
        ),
      });
    });
  });

  group('an exclusion is not an op of its entry', () {
    test('an exclusion queued for a synced entry leaves the entry clean after '
        'reconcile', () async {
      final entry = await seedConfirmed();
      tick();
      await repo.updateCollectionEntry(id: _kServerId, rating: 7);
      final edit = await newest();
      await exclude(_kH1, entry);

      await acknowledge(edit, _server(rating: 7).snapshot);

      final row = (await entryRow(_kServerId))!;
      expect(row.rating, 7);
      expect(row.isDirty, isFalse);
      expect(await queued(), [exclusion(_kH1, _kServerId)]);
    });

    test('an exclusion delivered after a stuck removal does not hide that '
        'removal from its discard', () async {
      final entry = await seedConfirmed();
      await exclude(_kH1, entry);
      await settleExcluded(await newest(), _serverExcluded());
      tick();
      await repo.removeFromCollection(_kServerId);
      final removal = await park(await newest());
      // A reason change queued after the removal, and delivered: the server
      // still holds the entry, since the removal never reached it.
      await setReason(_kH1, _kServerId, 'Gone for now');
      await settleExcluded(
        await newest(),
        _serverExcluded(reason: 'Gone for now'),
      );

      expect(await repo.discardQueuedOp(removal.id), isTrue);

      final row = (await entryRow(_kServerId))!;
      expect(row.deletedAt, isNull, reason: 'back in the collection');
      expect(row.isDirty, isFalse);
      expect(await queued(), isEmpty);
    });

    test('discarding a removal takes the re-add after it, past a reason '
        'change queued between them, which stays', () async {
      final entry = await seedConfirmed();
      await exclude(_kH1, entry);
      await settleExcluded(await newest(), _serverExcluded());
      tick();
      await repo.removeFromCollection(_kServerId);
      final removal = await park(await newest());
      await setReason(_kH1, _kServerId, 'Back soon');
      await add();

      expect(await repo.discardQueuedOp(removal.id), isTrue);

      expect(await queued(), [
        exclusion(_kH1, _kServerId, sendsReason: true, reason: 'Back soon'),
      ]);
      final row = (await entryRow(_kServerId))!;
      expect(row.deletedAt, isNull);
      expect(row.isLocalOnly, isFalse);
      expect(await excludedRows(), {
        (_kMe1, _kServerId): (
          ExcludedGameState.waitingToExclude,
          'Back soon',
          _serverExcludedAt,
        ),
      });
    });

    test('discarding an exclusion or a sharing change here is refused: the '
        'sharing repository discards them', () async {
      final entry = await seedConfirmed();
      await exclude(_kH1, entry);
      final excluded = await park(await newest());
      tick();
      await sharing.setCollectionSharing(_kH1, on: false);
      final sharingChange = await park(await newest());
      final (queuedBefore, rowsBefore) = (await queued(), await excludedRows());

      for (final stuck in [excluded, sharingChange]) {
        await expectLater(
          repo.discardQueuedOp(stuck.id),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              contains('collection sharing'),
            ),
          ),
        );
      }

      expect(await queued(), queuedBefore);
      expect(await excludedRows(), rowsBefore);
      expect((await entryRow(_kServerId))!.isDirty, isFalse);
    });
  });

  group('discarding an add', () {
    test('discarding a local add drops its waiting exclusion and its op, and '
        "leaves another entry's and another user's", () async {
      final other = await add(platformGameId: _kOtherPlatformGameId);
      await exclude(_kH1, other);
      final added = await add();
      final addOp = await park(await newest());
      await exclude(_kH1, added);
      await exclude(_kH2, added);
      await setReason(_kH1, added.id, 'Too long');
      await seedOthersRow(added.id);

      expect(await repo.discardQueuedOp(addOp.id), isTrue);

      expect(await entryRow(added.id), isNull);
      expect(await excludedRows(), {
        (_kMe1, other.id): (ExcludedGameState.waitingToExclude, null, null),
        (_kOther1, added.id): (ExcludedGameState.excluded, null, null),
      });
      expect(await queued(), [
        ownOp(AddToCollectionOperation.type, other.id),
        exclusion(_kH1, other.id),
      ]);
      expect(await sharing.watchExcludedGames(_kH2).first, isNull);
    });

    test('discarding a re-add takes the exclusions queued after it, and '
        'leaves what the ones before it made', () async {
      final entry = await seedConfirmed();
      await exclude(_kH1, entry);
      await setReason(_kH1, _kServerId, 'Before');
      tick();
      await repo.removeFromCollection(_kServerId);
      await add();
      final readd = await park(await newest());
      await setReason(_kH1, _kServerId, 'After');
      await exclude(_kH2, entry);

      expect(await repo.discardQueuedOp(readd.id), isTrue);

      expect(await queued(), [
        exclusion(_kH1, _kServerId),
        exclusion(_kH1, _kServerId, sendsReason: true, reason: 'Before'),
        ownOp(RemoveFromCollectionOperation.type, _kServerId),
      ]);
      expect(await excludedRows(), {
        (_kMe1, _kServerId): (
          ExcludedGameState.waitingToExclude,
          'Before',
          null,
        ),
      });
      final row = (await entryRow(_kServerId))!;
      expect(
        row.deletedAt,
        isNotNull,
        reason: 'removed, as the removal left it',
      );
      expect(row.isLocalOnly, isFalse);
    });

    test('discarding an op that goes alone leaves the exclusions queued after '
        'it', () async {
      final entry = await seedConfirmed();
      tick();
      final copyAdd = await repo.addCopy(collectionId: _kServerId);
      await exclude(_kH1, entry);
      final stuck = await park(
        (await queue.getEntry(copyAdd.syncQueueId))!,
      );

      expect(await repo.discardQueuedOp(stuck.id), isTrue);

      expect(await queued(), [exclusion(_kH1, _kServerId)]);
      expect(await excludedRows(), {
        (_kMe1, _kServerId): (ExcludedGameState.waitingToExclude, null, null),
      });
    });

    test('a discard that would drop an exclusion being sent waits for it to '
        'settle, and changes nothing', () async {
      final added = await add();
      final addOp = await park(await newest());
      await exclude(_kH1, added);
      final sending = await newest();
      expect(await queue.claim(sending.id), isTrue);
      final queuedBefore = [
        for (final entry in await queue.getAllEntries())
          (entry.id, entry.status, entry.payload),
      ];
      final rowsBefore = await excludedRows();
      final entryBefore = await entryRow(added.id);

      await expectLater(repo.discardQueuedOp(addOp.id), throwsStateError);

      expect([
        for (final entry in await queue.getAllEntries())
          (entry.id, entry.status, entry.payload),
      ], queuedBefore);
      expect(await excludedRows(), rowsBefore);
      expect(await entryRow(added.id), entryBefore);
    });
  });

  group('removing an entry', () {
    test('removing an entry keeps its queued exclusion in order behind the '
        'removal, as its add lands and as the removal settles', () async {
      final added = await add();
      final addOp = await newest();
      await exclude(_kH1, added);
      tick();
      await repo.removeFromCollection(added.id);
      final removal = await newest();
      await setReason(_kH1, added.id, 'Sold it');

      await acknowledge(addOp, _server().snapshot);

      expect(await queued(), [
        exclusion(_kH1, _kServerId),
        ownOp(RemoveFromCollectionOperation.type, _kServerId),
        exclusion(_kH1, _kServerId, sendsReason: true, reason: 'Sold it'),
      ]);
      final row = (await entryRow(_kServerId))!;
      expect(row.deletedAt, isNotNull, reason: 'the removal replayed');
      expect(await excludedRows(), {
        (_kMe1, _kServerId): (
          ExcludedGameState.waitingToExclude,
          'Sold it',
          null,
        ),
      });

      // The exclusion queued before the removal goes out first; the removal
      // then lands, and the reason change queued after it stays queued, for
      // the server to answer that the entry is gone.
      await settleExcluded(
        (await queue.getOutstandingEntries()).first,
        _serverExcluded(),
      );
      await acknowledge(
        (await queue.getEntry(removal.id))!,
        _server(deletedAt: clock.current).snapshot,
      );

      expect(await entryRow(_kServerId), isNull);
      expect(await queued(), [
        exclusion(_kH1, _kServerId, sendsReason: true, reason: 'Sold it'),
      ]);
      // The server lists no exclusion of a removed entry, so the game is no
      // longer one it holds; the exclusion still queued keeps it waiting.
      expect(await excludedRows(), {
        (_kMe1, _kServerId): (
          ExcludedGameState.waitingToExclude,
          'Sold it',
          null,
        ),
      });
    });

    /// The fixture entry confirmed, and excluded and settled in both of the
    /// user's households, with another member's row under its id.
    Future<void> seedExcludedEverywhere() async {
      final entry = await seedConfirmed();
      await exclude(_kH1, entry);
      await settleExcluded(await newest(), _serverExcluded());
      await exclude(_kH2, entry);
      await settleExcluded(
        await newest(),
        _serverExcluded(householdId: _kH2),
      );
      await seedOthersRow(_kServerId);
    }

    test("a confirmed removal takes the entry's excluded games in every "
        'household, as the server no longer lists them', () async {
      await seedExcludedEverywhere();
      tick();
      await repo.removeFromCollection(_kServerId);

      await acknowledge(
        await newest(),
        _server(deletedAt: clock.current).snapshot,
      );

      expect(await entryRow(_kServerId), isNull);
      expect(await excludedRows(), {
        (_kOther1, _kServerId): (ExcludedGameState.excluded, null, null),
      });
    });

    test('a removal read from the server takes them too, and a restore '
        'still queued deletes its game, while an exclusion still queued '
        'keeps its game waiting', () async {
      await seedExcludedEverywhere();
      tick();
      await sharing.restoreExcludedGame(_kH1, _kServerId);
      await setReason(_kH2, _kServerId, 'Lent out');

      await repo.mergeFromServer([
        _server(deletedAt: clock.current).snapshot,
      ], removalsSince: await repo.removalMark());

      expect(await entryRow(_kServerId), isNull);
      expect(await queued(), [
        restore(_kH1, _kServerId),
        exclusion(_kH2, _kServerId, sendsReason: true, reason: 'Lent out'),
      ]);
      expect(await excludedRows(), {
        (_kMe2, _kServerId): (
          ExcludedGameState.waitingToExclude,
          'Lent out',
          null,
        ),
        (_kOther1, _kServerId): (ExcludedGameState.excluded, null, null),
      });
    });

    test(
      'a confirmed removal with a re-add still queued keeps the excluded '
      'games: the add brings the entry back, and the server kept them',
      () async {
        await seedExcludedEverywhere();
        tick();
        await repo.removeFromCollection(_kServerId);
        final removal = await newest();
        await add();

        await acknowledge(
          (await queue.getEntry(removal.id))!,
          _server(deletedAt: clock.current).snapshot,
        );

        expect(await entryRow(_kServerId), isNotNull);
        expect(await excludedRows(), {
          (_kMe1, _kServerId): (
            ExcludedGameState.excluded,
            null,
            _serverExcludedAt,
          ),
          (_kMe2, _kServerId): (
            ExcludedGameState.excluded,
            null,
            _serverExcludedAt,
          ),
          (_kOther1, _kServerId): (ExcludedGameState.excluded, null, null),
        });
      },
    );

    test('discarding a stuck removal leaves the exclusions queued around it '
        'where they are', () async {
      final entry = await seedConfirmed();
      await exclude(_kH1, entry);
      tick();
      await repo.removeFromCollection(_kServerId);
      final removal = await park(await newest());
      await setReason(_kH1, _kServerId, 'Sold it');

      expect(await repo.discardQueuedOp(removal.id), isTrue);

      expect(await queued(), [
        exclusion(_kH1, _kServerId),
        exclusion(_kH1, _kServerId, sendsReason: true, reason: 'Sold it'),
      ]);
      expect((await entryRow(_kServerId))!.deletedAt, isNull);
    });
  });
}
