import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/collection_sharing_repository_impl.dart';
import 'package:drift_storage/src/repositories/household_repository_impl.dart';
import 'package:drift_storage/src/repositories/sync_queue_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:models/domain.dart';

import '../support/fixed_clock.dart';
import '../support/platform_game_fixture.dart';

const _kUserId = 'user-abc';
const _kOtherUserId = 'user-other';
const _kHouseholdId = 'h-1';
const _kMyMemberId = 'm-me';
const _kOtherMemberId = 'm-other';

final _at = DateTime.utc(2026, 12, 3, 9);

/// One of the viewer's collection entries, as the picker offers it.
GameCollectionListItem _item(
  String entryId, {
  String userId = _kUserId,
  String? title,
  String? thumbnail,
}) => GameCollectionListItem(
  entry: GameCollection(
    id: entryId,
    userId: userId,
    platformGameId: 'pg-$entryId',
    medium: GameMedium.physical,
    createdAt: _at,
    updatedAt: _at,
  ),
  gameId: 'g-$entryId',
  title: title ?? 'Game $entryId',
  platformName: 'Tabletop',
  thumbnail: thumbnail,
);

/// One excluded game as the server sends it.
ExcludedGame _server(
  String entryId, {
  String? title,
  String? reason,
  DateTime? excludedAt,
  String householdId = _kHouseholdId,
}) => ExcludedGame(
  householdId: householdId,
  collectionEntryId: entryId,
  gameId: 'g-$entryId',
  title: title ?? 'Game $entryId',
  platformGameId: 'pg-$entryId',
  thumbnail: 'https://img.example/$entryId.png',
  reason: reason,
  excludedAt: excludedAt ?? _at,
);

HouseholdMember _serverMember({
  required bool collectionSharing,
  String id = _kMyMemberId,
  String userId = _kUserId,
  DateTime? updatedAt,
}) => HouseholdMember(
  id: id,
  userId: userId,
  householdId: _kHouseholdId,
  collectionSharing: collectionSharing,
  role: HouseholdRole.householdMember,
  username: 'ada',
  createdAt: _at,
  updatedAt: updatedAt ?? _at,
);

extension on CollectionSharingRepositoryImpl {
  /// Stores [fresh] as a list requested now, after every settle so far.
  Future<void> cacheRead(String householdId, List<ExcludedGame> fresh) async =>
      cacheExcludedGames(
        householdId,
        fresh,
        settledSince: await excludedGamesMark(),
      );
}

Household _household({String id = _kHouseholdId}) =>
    Household(id: id, name: 'Smiths', createdAt: _at, updatedAt: _at);

Future<void> _seedHousehold(
  ServerDatabase db, {
  String id = _kHouseholdId,
  bool localOnly = false,
}) => db
    .into(db.householdsTable)
    .insert(
      HouseholdsTableCompanion.insert(
        id: id,
        name: 'Household $id',
        isDirty: Value(localOnly),
        isLocalOnly: Value(localOnly),
        createdAt: _at,
        updatedAt: _at,
      ),
    );

Future<void> _seedMember(
  ServerDatabase db, {
  required String id,
  required String userId,
  String householdId = _kHouseholdId,
}) => db
    .into(db.householdMembersTable)
    .insert(
      HouseholdMembersTableCompanion.insert(
        id: id,
        userId: userId,
        householdId: householdId,
        createdAt: _at,
        updatedAt: _at,
      ),
    );

/// Each excluded game row of [memberId], by its entry: its state, reason and
/// when the server excluded it.
Future<Map<String, (ExcludedGameState, String?, DateTime?)>> _rows(
  ServerDatabase db, {
  String memberId = _kMyMemberId,
}) async {
  final rows = await (db.select(
    db.householdExcludedGamesTable,
  )..where((t) => t.memberId.equals(memberId))).get();
  return {
    for (final row in rows)
      row.collectionEntryId: (
        ExcludedGameState.values.byName(row.state),
        row.reason,
        row.excludedAt,
      ),
  };
}

/// The viewer's collection sharing at rest and waiting, on their member row.
Future<(bool, bool?)> _sharingColumns(ServerDatabase db) async {
  final row = await (db.select(
    db.householdMembersTable,
  )..where((t) => t.id.equals(_kMyMemberId))).getSingle();
  return (row.collectionSharing, row.pendingCollectionSharing);
}

/// Collection sharing and excluded games, kept here and queued (#493).
void main() {
  late ServerDatabase db;
  late FixedClockService clock;
  late SyncQueueRepositoryImpl queue;
  late CollectionSharingRepositoryImpl sharing;
  late HouseholdRepositoryImpl households;

  setUp(() async {
    db = inMemoryServerDatabase();
    clock = FixedClockService(_at);
    queue = SyncQueueRepositoryImpl(db, clock, userId: _kUserId);
    sharing = CollectionSharingRepositoryImpl(
      db,
      userId: _kUserId,
      syncQueue: queue,
      clock: clock,
    );
    households = HouseholdRepositoryImpl(
      db: db,
      currentUserId: () => _kUserId,
      syncQueue: queue,
      clock: clock,
    );
    await _seedHousehold(db);
    await _seedMember(db, id: _kMyMemberId, userId: _kUserId);
    await _seedMember(db, id: _kOtherMemberId, userId: _kOtherUserId);
  });

  tearDown(() async {
    await sharing.onDispose();
    await households.onDispose();
    await queue.onDispose();
    await db.close();
  });

  /// What every outstanding op says, in queue order.
  Future<List<Map<String, dynamic>>> outstanding() async => [
    for (final entry in await queue.getOutstandingEntries())
      entry.operation.toJson(),
  ];

  Future<HouseholdMember> me() async =>
      (await households.getCurrentUserMember(_kHouseholdId))!;

  group('collection sharing', () {
    test('a sharing change shows at once and is waiting', () async {
      final queued = await sharing.setCollectionSharing(
        _kHouseholdId,
        on: false,
      );

      final member = await me();
      expect(member.collectionSharing, isFalse);
      expect(member.collectionSharingWaiting, isTrue);
      expect(await _sharingColumns(db), (true, false));

      expect(queued.operation, isA<SetCollectionSharingOperation>());
      final entries = await queue.getOutstandingEntries();
      expect(entries.map((e) => e.id), [queued.syncQueueId]);
      expect(await outstanding(), [
        const SetCollectionSharingOperation(
          householdId: _kHouseholdId,
          collectionSharing: false,
        ).toJson(),
      ]);
      // The roster stream says the same.
      final roster = await households.watchMembers(_kHouseholdId).first;
      final mine = roster.singleWhere((m) => m.userId == _kUserId);
      expect(
        (mine.collectionSharing, mine.collectionSharingWaiting),
        (false, true),
      );
    });

    test('a roster refresh while it waits keeps the waiting value', () async {
      await sharing.setCollectionSharing(_kHouseholdId, on: false);

      // The roster was read before the change landed: it sends the old value.
      await households.cacheHouseholdWithRoster(_household(), [
        _serverMember(collectionSharing: true),
        _serverMember(
          collectionSharing: true,
          id: _kOtherMemberId,
          userId: _kOtherUserId,
        ),
      ]);

      final member = await me();
      expect(member.collectionSharing, isFalse);
      expect(member.collectionSharingWaiting, isTrue);
      expect(await _sharingColumns(db), (true, false));
    });

    test(
      'two toggles, the first settled, stay waiting on the second',
      () async {
        final off = await sharing.setCollectionSharing(
          _kHouseholdId,
          on: false,
        );
        final on = await sharing.setCollectionSharing(_kHouseholdId, on: true);

        expect(await queue.claim(off.syncQueueId), isTrue);
        await sharing.settleCollectionSharing(
          _serverMember(collectionSharing: false),
          completedSyncQueueId: off.syncQueueId,
        );

        var member = await me();
        expect(member.collectionSharing, isTrue);
        expect(member.collectionSharingWaiting, isTrue);
        expect(await _sharingColumns(db), (false, true));
        expect(
          (await queue.getEntry(off.syncQueueId))!.status,
          SyncStatus.completed,
        );

        expect(await queue.claim(on.syncQueueId), isTrue);
        await sharing.settleCollectionSharing(
          _serverMember(collectionSharing: true),
          completedSyncQueueId: on.syncQueueId,
        );

        member = await me();
        expect(member.collectionSharing, isTrue);
        expect(member.collectionSharingWaiting, isFalse);
        expect(await _sharingColumns(db), (true, null));
        expect(await queue.getOutstandingEntries(), isEmpty);
      },
    );

    test('a parked later change still counts as later', () async {
      final off = await sharing.setCollectionSharing(_kHouseholdId, on: false);
      final on = await sharing.setCollectionSharing(_kHouseholdId, on: true);
      await queue.park(on.syncQueueId, error: 'refused: 403');

      await sharing.settleCollectionSharing(
        _serverMember(collectionSharing: false),
        completedSyncQueueId: off.syncQueueId,
      );

      final member = await me();
      expect(member.collectionSharing, isTrue);
      expect(member.collectionSharingWaiting, isTrue);
    });

    test('an earlier change still outstanding is not later', () async {
      final off = await sharing.setCollectionSharing(_kHouseholdId, on: false);
      final on = await sharing.setCollectionSharing(_kHouseholdId, on: true);
      await queue.park(off.syncQueueId, error: 'refused: 403');

      await sharing.settleCollectionSharing(
        _serverMember(collectionSharing: true),
        completedSyncQueueId: on.syncQueueId,
      );

      final member = await me();
      expect(member.collectionSharing, isTrue);
      expect(member.collectionSharingWaiting, isFalse);
    });

    test('a settle whose entry is already completed counts every outstanding '
        'change as later', () async {
      final off = await sharing.setCollectionSharing(_kHouseholdId, on: false);
      await sharing.setCollectionSharing(_kHouseholdId, on: true);
      await queue.markCompleted(off.syncQueueId);
      await queue.purgeCompleted();

      await sharing.settleCollectionSharing(
        _serverMember(collectionSharing: false),
        completedSyncQueueId: off.syncQueueId,
      );

      expect(await _sharingColumns(db), (false, true));
    });

    test("another household's sharing change is not later", () async {
      await _seedHousehold(db, id: 'h-2');
      await _seedMember(db, id: 'm-me-2', userId: _kUserId, householdId: 'h-2');
      final off = await sharing.setCollectionSharing(_kHouseholdId, on: false);
      await sharing.setCollectionSharing('h-2', on: false);

      await sharing.settleCollectionSharing(
        _serverMember(collectionSharing: false),
        completedSyncQueueId: off.syncQueueId,
      );

      expect(await _sharingColumns(db), (false, null));
      final other = await households.getCurrentUserMember('h-2');
      expect(other!.collectionSharingWaiting, isTrue);
    });

    group('a change that lands supersedes the earlier ones (#493)', () {
      final landed = _at.add(const Duration(minutes: 1));

      Future<SyncStatus> statusOf(String syncQueueId) async =>
          (await queue.getEntry(syncQueueId))!.status;

      test('a stuck change is completed with a later one that lands, so a '
          'discard of the next leaves nothing waiting, and nothing is left to '
          'retry', () async {
        final turnedOff = await sharing.setCollectionSharing(
          _kHouseholdId,
          on: false,
        );
        await queue.park(turnedOff.syncQueueId, error: 'refused: 403');
        final turnedOn = await sharing.setCollectionSharing(
          _kHouseholdId,
          on: true,
        );
        expect(await queue.claim(turnedOn.syncQueueId), isTrue);
        await sharing.settleCollectionSharing(
          _serverMember(collectionSharing: true, updatedAt: landed),
          completedSyncQueueId: turnedOn.syncQueueId,
        );

        expect(await _sharingColumns(db), (true, null));
        expect(await statusOf(turnedOff.syncQueueId), SyncStatus.completed);

        final offAgain = await sharing.setCollectionSharing(
          _kHouseholdId,
          on: false,
        );
        await queue.park(offAgain.syncQueueId, error: 'refused: 403');
        expect(await sharing.discardQueuedOp(offAgain.syncQueueId), isTrue);

        // The switch shows what the user last chose that the server holds.
        expect(await _sharingColumns(db), (true, null));
        expect(await queue.getOutstandingEntries(), isEmpty);
        expect(await queue.retry(turnedOff.syncQueueId), isFalse);
      });

      test('one retried while the later one was being sent is completed with '
          'it, and is never sent', () async {
        final turnedOff = await sharing.setCollectionSharing(
          _kHouseholdId,
          on: false,
        );
        await queue.park(turnedOff.syncQueueId, error: 'refused: 403');
        final turnedOn = await sharing.setCollectionSharing(
          _kHouseholdId,
          on: true,
        );
        expect(await queue.claim(turnedOn.syncQueueId), isTrue);
        expect(await queue.retry(turnedOff.syncQueueId), isTrue);

        await sharing.settleCollectionSharing(
          _serverMember(collectionSharing: true, updatedAt: landed),
          completedSyncQueueId: turnedOn.syncQueueId,
        );

        expect(await statusOf(turnedOff.syncQueueId), SyncStatus.completed);
        expect(await queue.claim(turnedOff.syncQueueId), isFalse);
        expect(await _sharingColumns(db), (true, null));
      });

      test('one still being sent is completed with it, and its answer, when '
          'it comes, changes nothing', () async {
        final turnedOff = await sharing.setCollectionSharing(
          _kHouseholdId,
          on: false,
        );
        expect(await queue.claim(turnedOff.syncQueueId), isTrue);
        // Its sender outlived its lease, and another sent the later change.
        final turnedOn = await sharing.setCollectionSharing(
          _kHouseholdId,
          on: true,
        );
        await sharing.settleCollectionSharing(
          _serverMember(collectionSharing: true, updatedAt: landed),
          completedSyncQueueId: turnedOn.syncQueueId,
        );
        expect(await statusOf(turnedOff.syncQueueId), SyncStatus.completed);

        // Whatever the first sender comes back with. The next roster read
        // stores what the server holds.
        await sharing.settleCollectionSharing(
          _serverMember(
            collectionSharing: false,
            updatedAt: landed.add(const Duration(minutes: 1)),
          ),
          completedSyncQueueId: turnedOff.syncQueueId,
        );
        expect(await _sharingColumns(db), (true, null));
        await queue.markFailed(turnedOff.syncQueueId, error: 'busy: 503');
        await queue.park(turnedOff.syncQueueId, error: 'refused: 403');
        await queue.release(turnedOff.syncQueueId);
        expect(await statusOf(turnedOff.syncQueueId), SyncStatus.completed);
        await sharing.settleGone(
          turnedOff.operation,
          completedSyncQueueId: turnedOff.syncQueueId,
        );
        expect(await _sharingColumns(db), (true, null));
        expect(await queue.getOutstandingEntries(), isEmpty);
      });

      test("another household's stuck change is left alone", () async {
        await _seedHousehold(db, id: 'h-2');
        await _seedMember(
          db,
          id: 'm-me-2',
          userId: _kUserId,
          householdId: 'h-2',
        );
        final elsewhere = await sharing.setCollectionSharing('h-2', on: false);
        await queue.park(elsewhere.syncQueueId, error: 'refused: 403');
        final turnedOff = await sharing.setCollectionSharing(
          _kHouseholdId,
          on: false,
        );

        await sharing.settleCollectionSharing(
          _serverMember(collectionSharing: false, updatedAt: landed),
          completedSyncQueueId: turnedOff.syncQueueId,
        );

        expect(await statusOf(elsewhere.syncQueueId), SyncStatus.failed);
      });
    });

    test(
      'a member of another user is refused, and nothing is written',
      () async {
        final off = await sharing.setCollectionSharing(
          _kHouseholdId,
          on: false,
        );

        await expectLater(
          sharing.settleCollectionSharing(
            _serverMember(
              collectionSharing: false,
              id: _kOtherMemberId,
              userId: _kOtherUserId,
            ),
            completedSyncQueueId: off.syncQueueId,
          ),
          throwsArgumentError,
        );

        expect(await _sharingColumns(db), (true, false));
        expect(
          (await queue.getEntry(off.syncQueueId))!.status,
          SyncStatus.pending,
        );
      },
    );

    group('a roster read racing a settle (#493)', () {
      final read = _at.add(const Duration(minutes: 1));
      final landed = _at.add(const Duration(minutes: 2));

      List<HouseholdMember> roster({
        required bool mine,
        required DateTime stamped,
      }) => [
        _serverMember(collectionSharing: mine, updatedAt: stamped),
        _serverMember(
          collectionSharing: true,
          id: _kOtherMemberId,
          userId: _kOtherUserId,
        ),
      ];

      test('one read before the change landed, written after it settled, '
          "doesn't flip the switch back", () async {
        final off = await sharing.setCollectionSharing(
          _kHouseholdId,
          on: false,
        );
        expect(await queue.claim(off.syncQueueId), isTrue);
        await sharing.settleCollectionSharing(
          _serverMember(collectionSharing: false, updatedAt: landed),
          completedSyncQueueId: off.syncQueueId,
        );

        await households.cacheHouseholdWithRoster(
          _household(),
          roster(mine: true, stamped: read),
        );
        await households.cacheMembers(roster(mine: true, stamped: read));

        expect(await _sharingColumns(db), (false, null));
        expect((await me()).collectionSharing, isFalse);
      });

      test(
        'an answer older than a read stored since leaves that read',
        () async {
          final off = await sharing.setCollectionSharing(
            _kHouseholdId,
            on: false,
          );
          // Another device turned it back on after this change landed, and a
          // read of that reached here before this change's answer did.
          await households.cacheHouseholdWithRoster(
            _household(),
            roster(mine: true, stamped: landed),
          );

          expect(await queue.claim(off.syncQueueId), isTrue);
          await sharing.settleCollectionSharing(
            _serverMember(collectionSharing: false, updatedAt: read),
            completedSyncQueueId: off.syncQueueId,
          );

          expect(await _sharingColumns(db), (true, null));
          expect(await queue.getOutstandingEntries(), isEmpty);
        },
      );
    });

    test('a household the viewer has no member row for, or one still '
        'local-only, is refused, and nothing is queued', () async {
      await _seedHousehold(db, id: 'h-theirs');
      await _seedMember(
        db,
        id: 'm-theirs',
        userId: _kOtherUserId,
        householdId: 'h-theirs',
      );
      await _seedHousehold(db, id: 'h-local', localOnly: true);
      await _seedMember(
        db,
        id: 'm-local',
        userId: _kUserId,
        householdId: 'h-local',
      );

      for (final householdId in ['h-theirs', 'h-local', 'h-unknown']) {
        await expectLater(
          sharing.setCollectionSharing(householdId, on: false),
          throwsStateError,
        );
        await expectLater(
          sharing.excludeGames(householdId, [_item('ce-1')]),
          throwsStateError,
        );
      }

      expect(await queue.getAllEntries(), isEmpty);
      expect(await db.select(db.householdExcludedGamesTable).get(), isEmpty);
      final theirs = await (db.select(
        db.householdMembersTable,
      )..where((t) => t.id.equals('m-theirs'))).getSingle();
      expect(theirs.pendingCollectionSharing, isNull);
    });
  });

  group('excluded games', () {
    test('the list is null before the first read, then the waiting games on '
        'top, newest excluded first', () async {
      expect(await sharing.watchExcludedGames(_kHouseholdId).first, isNull);
      await sharing.excludeGames(_kHouseholdId, [_item('ce-new')]);
      // A waiting game shows before any read.
      expect(
        (await sharing
                .watchExcludedGames(
                  _kHouseholdId,
                )
                .first)!
            .map((g) => g.collectionEntryId),
        ['ce-new'],
      );

      await sharing.cacheRead(_kHouseholdId, [
        _server('ce-old', excludedAt: DateTime.utc(2026, 2)),
        _server('ce-mid', excludedAt: DateTime.utc(2026, 6)),
        _server('ce-late', excludedAt: DateTime.utc(2026, 11)),
      ]);

      final games = (await sharing.watchExcludedGames(_kHouseholdId).first)!;
      expect(games.map((g) => g.collectionEntryId), [
        'ce-new',
        'ce-late',
        'ce-mid',
        'ce-old',
      ]);
      expect(games.first.state, ExcludedGameState.waitingToExclude);
      expect(games.first.excludedAt, isNull);
      expect(
        games.skip(1).map((g) => g.state),
        everyElement(ExcludedGameState.excluded),
      );
      expect(games[1], _server('ce-late', excludedAt: DateTime.utc(2026, 11)));
    });

    test('an empty read is empty, not null', () async {
      await sharing.cacheRead(_kHouseholdId, const []);

      expect(await sharing.watchExcludedGames(_kHouseholdId).first, isEmpty);
    });

    test('platformName comes from the cached collection entry, and is null '
        'when the entry is not cached', () async {
      await seedPlatformGame(db, id: 'pg-ce-1');
      await db
          .into(db.gameCollectionsTable)
          .insert(
            GameCollectionsTableCompanion.insert(
              id: 'ce-1',
              userId: _kUserId,
              platformGameId: 'pg-ce-1',
              medium: 'Physical',
              createdAt: _at,
              updatedAt: _at,
            ),
          );

      await sharing.cacheRead(_kHouseholdId, [
        _server('ce-1', excludedAt: DateTime.utc(2026, 2)),
        _server('ce-2', excludedAt: DateTime.utc(2026)),
      ]);

      final games = (await sharing.watchExcludedGames(_kHouseholdId).first)!;
      expect(games.map((g) => (g.collectionEntryId, g.platformName)), [
        ('ce-1', 'Tabletop'),
        ('ce-2', null),
      ]);
    });

    test('the watch emits again only when what it reads changes', () async {
      await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);
      final seen = <List<ExcludedGame>?>[];
      final sub = sharing.watchExcludedGames(_kHouseholdId).listen(seen.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      expect(seen, hasLength(1));

      // A write to a table the read joins, changing nothing it reads.
      await households.cacheHouseholdWithRoster(_household(), [
        _serverMember(collectionSharing: true),
        _serverMember(
          collectionSharing: true,
          id: _kOtherMemberId,
          userId: _kOtherUserId,
        ),
      ]);
      await pumpEventQueue();
      expect(seen, hasLength(1));

      await sharing.excludeGames(_kHouseholdId, [_item('ce-2')]);
      await pumpEventQueue();
      expect(seen, hasLength(2));
    });

    test('excluding several queues one op each and skips one already '
        'excluded', () async {
      await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);
      await sharing.excludeGames(_kHouseholdId, [_item('ce-waiting')]);
      final before = await queue.getAllEntries();

      final queued = await sharing.excludeGames(_kHouseholdId, [
        _item('ce-1'),
        _item('ce-2', title: 'Brass', thumbnail: 'https://img.example/b.png'),
        _item('ce-waiting'),
        _item('ce-3'),
        _item('ce-2'),
      ]);

      expect(queued.map((q) => q.operation.toJson()), [
        const ExcludeGameOperation(
          householdId: _kHouseholdId,
          collectionEntryId: 'ce-2',
        ).toJson(),
        const ExcludeGameOperation(
          householdId: _kHouseholdId,
          collectionEntryId: 'ce-3',
        ).toJson(),
      ]);
      final entries = await queue.getAllEntries();
      expect(
        entries.skip(before.length).map((e) => e.id),
        queued.map((q) => q.syncQueueId),
      );

      final rows = await _rows(db);
      expect(rows, {
        'ce-1': (ExcludedGameState.excluded, null, _at),
        'ce-waiting': (ExcludedGameState.waitingToExclude, null, null),
        'ce-2': (ExcludedGameState.waitingToExclude, null, null),
        'ce-3': (ExcludedGameState.waitingToExclude, null, null),
      });
      final brass =
          (await sharing
                  .watchExcludedGames(
                    _kHouseholdId,
                  )
                  .first)!
              .singleWhere((g) => g.collectionEntryId == 'ce-2');
      expect(
        brass,
        const ExcludedGame(
          householdId: _kHouseholdId,
          collectionEntryId: 'ce-2',
          gameId: 'g-ce-2',
          title: 'Brass',
          thumbnail: 'https://img.example/b.png',
          platformGameId: 'pg-ce-2',
          state: ExcludedGameState.waitingToExclude,
        ),
      );
    });

    test('a refresh keeps waiting rows and drops excluded rows the server no '
        'longer lists', () async {
      await sharing.cacheRead(_kHouseholdId, [
        _server('ce-1', reason: 'kept'),
        _server('ce-2'),
        _server('ce-3'),
      ]);
      await sharing.excludeGames(_kHouseholdId, [_item('ce-4')]);
      await sharing.restoreExcludedGame(_kHouseholdId, 'ce-2');
      await sharing.setExclusionReason(_kHouseholdId, 'ce-3', 'mine');

      // The server's list from before those changes landed, without ce-1,
      // with a newer copy of ce-3 and a game excluded on another device.
      await sharing.cacheRead(_kHouseholdId, [
        _server('ce-2'),
        _server('ce-3', reason: 'theirs', title: 'Renamed'),
        _server('ce-5', reason: 'elsewhere'),
      ]);

      expect(await _rows(db), {
        'ce-2': (ExcludedGameState.waitingToRestore, null, _at),
        'ce-3': (ExcludedGameState.waitingToExclude, 'mine', _at),
        'ce-4': (ExcludedGameState.waitingToExclude, null, null),
        'ce-5': (ExcludedGameState.excluded, 'elsewhere', _at),
      });
      final games = (await sharing.watchExcludedGames(_kHouseholdId).first)!;
      expect(games.map((g) => g.collectionEntryId), ['ce-3', 'ce-4', 'ce-5']);
      expect(games.first.title, 'Game ce-3');
    });

    test('a refresh writes the server copy over an excluded row', () async {
      await sharing.cacheRead(_kHouseholdId, [
        _server('ce-1', reason: 'old'),
      ]);

      await sharing.cacheRead(_kHouseholdId, [
        _server(
          'ce-1',
          reason: 'new',
          title: 'Renamed',
          excludedAt: DateTime.utc(2026, 12),
        ),
      ]);

      expect(await sharing.watchExcludedGames(_kHouseholdId).first, [
        _server(
          'ce-1',
          reason: 'new',
          title: 'Renamed',
          excludedAt: DateTime.utc(2026, 12),
        ),
      ]);
    });

    test('a refresh for a household the viewer is not a member of stores '
        'nothing', () async {
      await _seedHousehold(db, id: 'h-theirs');

      await sharing.cacheRead('h-theirs', [
        _server('ce-1', householdId: 'h-theirs'),
      ]);

      expect(await db.select(db.householdExcludedGamesTable).get(), isEmpty);
      expect(await sharing.watchExcludedGames('h-theirs').first, isNull);
    });

    test('a reason is trimmed, blank clears it, and the exclusion is queued '
        'again with it', () async {
      await sharing.cacheRead(_kHouseholdId, [
        _server('ce-1', reason: 'old'),
      ]);

      final set = await sharing.setExclusionReason(
        _kHouseholdId,
        'ce-1',
        '  Lent to Sam  ',
      );
      expect(await _rows(db), {
        'ce-1': (ExcludedGameState.waitingToExclude, 'Lent to Sam', _at),
      });
      expect(
        set.operation.toJson(),
        const ExcludeGameOperation(
          householdId: _kHouseholdId,
          collectionEntryId: 'ce-1',
          sendsReason: true,
          reason: 'Lent to Sam',
        ).toJson(),
      );

      final cleared = await sharing.setExclusionReason(
        _kHouseholdId,
        'ce-1',
        '   ',
      );
      expect(await _rows(db), {
        'ce-1': (ExcludedGameState.waitingToExclude, null, _at),
      });
      expect(
        cleared.operation.toJson(),
        const ExcludeGameOperation(
          householdId: _kHouseholdId,
          collectionEntryId: 'ce-1',
          sendsReason: true,
        ).toJson(),
      );
      expect(await queue.getOutstandingEntries(), hasLength(2));
    });

    test('a reason or a restore for a game not excluded here is refused, and '
        'nothing is queued', () async {
      await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);
      await sharing.restoreExcludedGame(_kHouseholdId, 'ce-1');
      final before = await queue.getAllEntries();

      for (final entryId in ['ce-1', 'ce-unknown']) {
        await expectLater(
          sharing.setExclusionReason(_kHouseholdId, entryId, 'why'),
          throwsStateError,
        );
        await expectLater(
          sharing.restoreExcludedGame(_kHouseholdId, entryId),
          throwsStateError,
        );
      }

      expect(await queue.getAllEntries(), hasLength(before.length));
      expect(await _rows(db), {
        'ce-1': (ExcludedGameState.waitingToRestore, null, _at),
      });
    });

    test(
      'restoring a game still waiting to be excluded leaves no row',
      () async {
        final [excluded] = await sharing.excludeGames(_kHouseholdId, [
          _item('ce-1'),
        ]);
        await sharing.setExclusionReason(_kHouseholdId, 'ce-1', 'lent');

        final restored = await sharing.restoreExcludedGame(
          _kHouseholdId,
          'ce-1',
        );

        expect(await db.select(db.householdExcludedGamesTable).get(), isEmpty);
        // The exclusion may be on its way, so the restore follows it.
        final ids = (await queue.getOutstandingEntries()).map((e) => e.id);
        expect(ids.first, excluded.syncQueueId);
        expect(ids.last, restored.syncQueueId);
        expect(
          restored.operation.toJson(),
          const RestoreExcludedGameOperation(
            householdId: _kHouseholdId,
            collectionEntryId: 'ce-1',
          ).toJson(),
        );
      },
    );

    test('restoring an excluded game takes it off the list at once, and a '
        'refresh before the restore lands keeps it off', () async {
      await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);

      await sharing.restoreExcludedGame(_kHouseholdId, 'ce-1');
      expect(await sharing.watchExcludedGames(_kHouseholdId).first, isEmpty);

      await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);
      expect(await sharing.watchExcludedGames(_kHouseholdId).first, isEmpty);
      expect(await _rows(db), {
        'ce-1': (ExcludedGameState.waitingToRestore, null, _at),
      });
    });

    test('restoring a game the server holds while its reason change waits '
        'keeps it waiting to be put back', () async {
      await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);
      await sharing.setExclusionReason(_kHouseholdId, 'ce-1', 'lent');

      await sharing.restoreExcludedGame(_kHouseholdId, 'ce-1');

      // A refresh before the restore lands must not bring it back.
      await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);
      expect(await sharing.watchExcludedGames(_kHouseholdId).first, isEmpty);
    });

    test('excluding a game being put back excludes it again, with no '
        'reason', () async {
      await sharing.cacheRead(_kHouseholdId, [
        _server('ce-1', reason: 'lent'),
      ]);
      await sharing.restoreExcludedGame(_kHouseholdId, 'ce-1');

      final queued = await sharing.excludeGames(_kHouseholdId, [
        _item('ce-1'),
      ]);

      expect(queued, hasLength(1));
      expect(await _rows(db), {
        'ce-1': (ExcludedGameState.waitingToExclude, null, _at),
      });
      expect(
        (await queue.getOutstandingEntries()).map((e) => e.operation.toJson()),
        [
          const RestoreExcludedGameOperation(
            householdId: _kHouseholdId,
            collectionEntryId: 'ce-1',
          ).toJson(),
          const ExcludeGameOperation(
            householdId: _kHouseholdId,
            collectionEntryId: 'ce-1',
          ).toJson(),
        ],
      );
    });

    test('an exclusion settles as excluded, unless a later op for the game is '
        'outstanding', () async {
      final [first] = await sharing.excludeGames(_kHouseholdId, [
        _item('ce-1'),
      ]);
      final reason = await sharing.setExclusionReason(
        _kHouseholdId,
        'ce-1',
        'lent',
      );
      // Another household's op for the same entry is no later op of this one.
      await _seedHousehold(db, id: 'h-2');
      await _seedMember(db, id: 'm-me-2', userId: _kUserId, householdId: 'h-2');
      await sharing.excludeGames('h-2', [_item('ce-1')]);

      final landed = DateTime.utc(2026, 12, 3, 10);
      expect(await queue.claim(first.syncQueueId), isTrue);
      await sharing.settleExcluded(
        _server('ce-1', excludedAt: landed),
        completedSyncQueueId: first.syncQueueId,
      );

      // The reason change still waits, and the server now holds the game.
      expect(await _rows(db), {
        'ce-1': (ExcludedGameState.waitingToExclude, 'lent', landed),
      });
      expect(
        (await queue.getEntry(first.syncQueueId))!.status,
        SyncStatus.completed,
      );

      expect(await queue.claim(reason.syncQueueId), isTrue);
      await sharing.settleExcluded(
        _server('ce-1', reason: 'lent', excludedAt: landed),
        completedSyncQueueId: reason.syncQueueId,
      );

      // Settled before any read, it shows as the server has it.
      expect(await sharing.watchExcludedGames(_kHouseholdId).first, [
        _server('ce-1', reason: 'lent', excludedAt: landed),
      ]);
      await sharing.cacheRead(_kHouseholdId, [
        _server('ce-1', reason: 'lent', excludedAt: landed),
      ]);
      expect(await _rows(db), {
        'ce-1': (ExcludedGameState.excluded, 'lent', landed),
      });
    });

    test('an exclusion whose row is gone stores the server row', () async {
      final [excluded] = await sharing.excludeGames(_kHouseholdId, [
        _item('ce-1'),
      ]);
      await db.delete(db.householdExcludedGamesTable).go();

      await sharing.settleExcluded(
        _server('ce-1', reason: 'r'),
        completedSyncQueueId: excluded.syncQueueId,
      );

      expect(await _rows(db), {
        'ce-1': (ExcludedGameState.excluded, 'r', _at),
      });
    });

    test('a restore settles by deleting the row, unless a later op for the '
        'game is outstanding', () async {
      await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);
      final restore = await sharing.restoreExcludedGame(_kHouseholdId, 'ce-1');
      final [again] = await sharing.excludeGames(_kHouseholdId, [
        _item('ce-1'),
      ]);

      await sharing.settleRestored(
        _kHouseholdId,
        'ce-1',
        completedSyncQueueId: restore.syncQueueId,
      );

      // The server no longer holds it, and the new exclusion still waits.
      expect(await _rows(db), {
        'ce-1': (ExcludedGameState.waitingToExclude, null, null),
      });

      await sharing.settleExcluded(
        _server('ce-1'),
        completedSyncQueueId: again.syncQueueId,
      );
      final restore2 = await sharing.restoreExcludedGame(
        _kHouseholdId,
        'ce-1',
      );
      await sharing.settleRestored(
        _kHouseholdId,
        'ce-1',
        completedSyncQueueId: restore2.syncQueueId,
      );
      expect(await _rows(db), isEmpty);
      expect(await queue.getOutstandingEntries(), isEmpty);
    });

    group(
      'an op that lands supersedes the earlier ones of the game (#493)',
      () {
        final landed = DateTime.utc(2026, 12, 3, 10);

        Future<SyncStatus> statusOf(String syncQueueId) async =>
            (await queue.getEntry(syncQueueId))!.status;

        test("a restore completes the earlier exclusions, so a retry can't "
            'exclude the game again', () async {
          await sharing.cacheRead(_kHouseholdId, [
            _server('ce-1', reason: 'old'),
          ]);
          final reason = await sharing.setExclusionReason(
            _kHouseholdId,
            'ce-1',
            'lent',
          );
          await queue.park(reason.syncQueueId, error: 'refused: 409');
          final restore = await sharing.restoreExcludedGame(
            _kHouseholdId,
            'ce-1',
          );
          expect(await queue.claim(restore.syncQueueId), isTrue);

          await sharing.settleRestored(
            _kHouseholdId,
            'ce-1',
            completedSyncQueueId: restore.syncQueueId,
          );

          expect(await _rows(db), isEmpty);
          expect(await statusOf(reason.syncQueueId), SyncStatus.completed);
          expect(await queue.retry(reason.syncQueueId), isFalse);
          expect(await queue.getOutstandingEntries(), isEmpty);
        });

        test('an exclusion that sends a reason completes every earlier op of '
            'the game', () async {
          await sharing.cacheRead(_kHouseholdId, [
            _server('ce-1', reason: 'old'),
          ]);
          final restore = await sharing.restoreExcludedGame(
            _kHouseholdId,
            'ce-1',
          );
          final [again] = await sharing.excludeGames(_kHouseholdId, [
            _item('ce-1'),
          ]);
          await queue.park(restore.syncQueueId, error: 'refused: 409');
          await queue.park(again.syncQueueId, error: 'refused: 409');
          final reason = await sharing.setExclusionReason(
            _kHouseholdId,
            'ce-1',
            'new',
          );
          expect(await queue.claim(reason.syncQueueId), isTrue);

          await sharing.settleExcluded(
            _server('ce-1', reason: 'new', excludedAt: landed),
            completedSyncQueueId: reason.syncQueueId,
          );

          expect(await _rows(db), {
            'ce-1': (ExcludedGameState.excluded, 'new', landed),
          });
          expect(await statusOf(restore.syncQueueId), SyncStatus.completed);
          expect(await statusOf(again.syncQueueId), SyncStatus.completed);
          expect(await queue.getOutstandingEntries(), isEmpty);
        });

        test('an exclusion that sends none completes the earlier restores, the '
            'exclusions that send none, and a reason change a restore '
            'followed', () async {
          final [first] = await sharing.excludeGames(_kHouseholdId, [
            _item('ce-1'),
          ]);
          final reason = await sharing.setExclusionReason(
            _kHouseholdId,
            'ce-1',
            'lent',
          );
          final restore = await sharing.restoreExcludedGame(
            _kHouseholdId,
            'ce-1',
          );
          final [again] = await sharing.excludeGames(_kHouseholdId, [
            _item('ce-1'),
          ]);
          for (final stuck in [first, reason, restore]) {
            await queue.park(stuck.syncQueueId, error: 'refused: 409');
          }
          expect(await queue.claim(again.syncQueueId), isTrue);

          await sharing.settleExcluded(
            _server('ce-1', excludedAt: landed),
            completedSyncQueueId: again.syncQueueId,
          );

          // The user put the game back after giving the reason, so it doesn't
          // come back with the exclusion that followed.
          expect(await _rows(db), {
            'ce-1': (ExcludedGameState.excluded, null, landed),
          });
          for (final stuck in [first, reason, restore]) {
            expect(await statusOf(stuck.syncQueueId), SyncStatus.completed);
          }
          expect(await queue.getOutstandingEntries(), isEmpty);
        });

        test('a reason change queued since the last restore still stands over '
            'an exclusion that sends none, waiting', () async {
          // Queued with no row here, as no write of this repository leaves it.
          final reason = await queue.enqueue(
            const ExcludeGameOperation(
              householdId: _kHouseholdId,
              collectionEntryId: 'ce-1',
              sendsReason: true,
              reason: 'lent',
            ),
          );
          await queue.park(reason.id, error: 'refused: 409');
          final [exclusion] = await sharing.excludeGames(_kHouseholdId, [
            _item('ce-1'),
          ]);
          expect(await queue.claim(exclusion.syncQueueId), isTrue);

          await sharing.settleExcluded(
            _server('ce-1', excludedAt: landed),
            completedSyncQueueId: exclusion.syncQueueId,
          );

          expect(await _rows(db), {
            'ce-1': (ExcludedGameState.waitingToExclude, 'lent', landed),
          });
          expect(await statusOf(reason.id), SyncStatus.failed);
        });

        test('one still being sent is completed with it, and its answer, when '
            'it comes, changes nothing', () async {
          await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);
          final reason = await sharing.setExclusionReason(
            _kHouseholdId,
            'ce-1',
            'lent',
          );
          expect(await queue.claim(reason.syncQueueId), isTrue);
          // Its sender outlived its lease, and another sent the restore.
          final restore = await sharing.restoreExcludedGame(
            _kHouseholdId,
            'ce-1',
          );
          await sharing.settleRestored(
            _kHouseholdId,
            'ce-1',
            completedSyncQueueId: restore.syncQueueId,
          );
          expect(await statusOf(reason.syncQueueId), SyncStatus.completed);
          final mark = await sharing.excludedGamesMark();

          // Whatever the first sender comes back with. The next list read
          // stores what the server holds.
          await sharing.settleExcluded(
            _server('ce-1', reason: 'lent', excludedAt: landed),
            completedSyncQueueId: reason.syncQueueId,
          );
          expect(await _rows(db), isEmpty);
          await queue.markFailed(reason.syncQueueId, error: 'busy: 503');
          await queue.park(reason.syncQueueId, error: 'refused: 409');
          await queue.release(reason.syncQueueId);
          expect(await statusOf(reason.syncQueueId), SyncStatus.completed);
          await sharing.settleGone(
            reason.operation,
            completedSyncQueueId: reason.syncQueueId,
          );
          expect(await _rows(db), isEmpty);
          expect(await sharing.excludedGamesMark(), mark);
          expect(await queue.getOutstandingEntries(), isEmpty);
        });

        test("another game's stuck ops are left alone", () async {
          final [other, mine] = await sharing.excludeGames(_kHouseholdId, [
            _item('ce-2'),
            _item('ce-1'),
          ]);
          await queue.park(other.syncQueueId, error: 'refused: 409');

          await sharing.settleExcluded(
            _server('ce-1', excludedAt: landed),
            completedSyncQueueId: mine.syncQueueId,
          );

          expect(await statusOf(other.syncQueueId), SyncStatus.failed);
        });
      },
    );

    group('a list read racing a settle (#493)', () {
      final landed = DateTime.utc(2026, 12, 3, 10);

      test("one requested before an exclusion settled doesn't delete the "
          'game, and the rest of it is stored', () async {
        await sharing.cacheRead(_kHouseholdId, [_server('ce-old')]);
        final [excluded] = await sharing.excludeGames(_kHouseholdId, [
          _item('ce-1'),
        ]);
        final mark = await sharing.excludedGamesMark();
        // Answered before the server applied the exclusion.
        final stale = [_server('ce-2')];
        expect(await queue.claim(excluded.syncQueueId), isTrue);
        await sharing.settleExcluded(
          _server('ce-1', excludedAt: landed),
          completedSyncQueueId: excluded.syncQueueId,
        );

        await sharing.cacheExcludedGames(
          _kHouseholdId,
          stale,
          settledSince: mark,
        );

        expect(await _rows(db), {
          'ce-1': (ExcludedGameState.excluded, null, landed),
          'ce-2': (ExcludedGameState.excluded, null, _at),
        });

        // A list requested after it is stored whole.
        await sharing.cacheRead(_kHouseholdId, stale);
        expect(await _rows(db), {
          'ce-2': (ExcludedGameState.excluded, null, _at),
        });
      });

      test("one requested before a restore settled doesn't bring the game "
          'back', () async {
        await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);
        final restore = await sharing.restoreExcludedGame(
          _kHouseholdId,
          'ce-1',
        );
        final mark = await sharing.excludedGamesMark();
        expect(await queue.claim(restore.syncQueueId), isTrue);
        await sharing.settleRestored(
          _kHouseholdId,
          'ce-1',
          completedSyncQueueId: restore.syncQueueId,
        );

        await sharing.cacheExcludedGames(_kHouseholdId, [
          _server('ce-1'),
          _server('ce-2'),
        ], settledSince: mark);

        expect(await _rows(db), {
          'ce-2': (ExcludedGameState.excluded, null, _at),
        });
        expect(
          (await sharing
                  .watchExcludedGames(
                    _kHouseholdId,
                  )
                  .first)!
              .map((g) => g.collectionEntryId),
          ['ce-2'],
        );
      });

      test('nor does one requested before an op settled as gone', () async {
        await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);
        final restore = await sharing.restoreExcludedGame(
          _kHouseholdId,
          'ce-1',
        );
        final [excluded] = await sharing.excludeGames(_kHouseholdId, [
          _item('ce-2'),
        ]);
        final mark = await sharing.excludedGamesMark();
        // The server holds neither now: ce-1 was put back elsewhere, and
        // ce-2's entry was removed.
        await sharing.settleGone(
          restore.operation,
          completedSyncQueueId: restore.syncQueueId,
        );
        await sharing.settleGone(
          excluded.operation,
          completedSyncQueueId: excluded.syncQueueId,
        );

        await sharing.cacheExcludedGames(_kHouseholdId, [
          _server('ce-1'),
          _server('ce-2'),
        ], settledSince: mark);

        expect(await _rows(db), isEmpty);
      });

      test('a mark read after the settle stores the list as it is', () async {
        final [excluded] = await sharing.excludeGames(_kHouseholdId, [
          _item('ce-1'),
        ]);
        await sharing.settleExcluded(
          _server('ce-1', excludedAt: landed),
          completedSyncQueueId: excluded.syncQueueId,
        );
        final mark = await sharing.excludedGamesMark();

        await sharing.cacheExcludedGames(_kHouseholdId, [
          _server('ce-1', reason: 'Set elsewhere', excludedAt: landed),
        ], settledSince: mark);

        expect(await _rows(db), {
          'ce-1': (ExcludedGameState.excluded, 'Set elsewhere', landed),
        });
      });
    });

    group('a list read while ops of a game wait (#493)', () {
      final landed = DateTime.utc(2026, 12, 3, 10);

      test("doesn't bring back a game put back after an exclusion whose "
          'answer was lost', () async {
        await sharing.excludeGames(_kHouseholdId, [_item('ce-1')]);
        // The server applied the exclusion, and its answer never came, so
        // the restore takes the row as one the server doesn't hold.
        await sharing.restoreExcludedGame(_kHouseholdId, 'ce-1');
        expect(await _rows(db), isEmpty);

        await sharing.cacheRead(_kHouseholdId, [
          _server('ce-1', excludedAt: landed),
        ]);

        expect(await _rows(db), {
          'ce-1': (ExcludedGameState.waitingToRestore, null, landed),
        });
        expect(
          await sharing.watchExcludedGames(_kHouseholdId).first,
          isEmpty,
        );
      });

      test('stores a game with no row here whose exclusion waits as waiting '
          'to be excluded', () async {
        final [excluded] = await sharing.excludeGames(_kHouseholdId, [
          _item('ce-1'),
        ]);
        // Applied, and its answer lost.
        expect(await queue.claim(excluded.syncQueueId), isTrue);
        await queue.release(excluded.syncQueueId);
        final restore = await sharing.restoreExcludedGame(
          _kHouseholdId,
          'ce-1',
        );
        // The restore is refused and discarded. The entry isn't cached here,
        // so there is nothing to build the game's row from again: no row is
        // left, though the exclusion still waits.
        await queue.park(restore.syncQueueId, error: 'rejected: 409');
        expect(await sharing.discardQueuedOp(restore.syncQueueId), isTrue);
        expect(await _rows(db), isEmpty);

        await sharing.cacheRead(_kHouseholdId, [
          _server('ce-1', reason: 'Set elsewhere', excludedAt: landed),
        ]);

        expect(await _rows(db), {
          'ce-1': (ExcludedGameState.waitingToExclude, 'Set elsewhere', landed),
        });
      });
    });

    group('before the first read', () {
      test('a game excluded offline shows at once, waiting', () async {
        final watched = <List<ExcludedGame>?>[];
        final subscription = sharing
            .watchExcludedGames(_kHouseholdId)
            .listen(watched.add);
        addTearDown(subscription.cancel);
        await pumpEventQueue();

        await sharing.excludeGames(_kHouseholdId, [
          _item('ce-1', thumbnail: 'https://img.example/ce-1.png'),
        ]);
        await pumpEventQueue();

        expect(watched, [
          null,
          [
            const ExcludedGame(
              householdId: _kHouseholdId,
              collectionEntryId: 'ce-1',
              gameId: 'g-ce-1',
              title: 'Game ce-1',
              platformGameId: 'pg-ce-1',
              thumbnail: 'https://img.example/ce-1.png',
              state: ExcludedGameState.waitingToExclude,
            ),
          ],
        ]);
      });

      test('with no game waiting the list is null, a game excluded and put '
          'back before it was sent included', () async {
        expect(await sharing.watchExcludedGames(_kHouseholdId).first, isNull);

        await sharing.excludeGames(_kHouseholdId, [_item('ce-1')]);
        await sharing.restoreExcludedGame(_kHouseholdId, 'ce-1');

        expect(await _rows(db), isEmpty);
        expect(await sharing.watchExcludedGames(_kHouseholdId).first, isNull);
      });

      test('a settled exclusion still shows, and with only games being put '
          'back the list is null', () async {
        final [exclude] = await sharing.excludeGames(_kHouseholdId, [
          _item('ce-1'),
        ]);
        await sharing.settleExcluded(
          _server('ce-1'),
          completedSyncQueueId: exclude.syncQueueId,
        );
        expect(
          await sharing.watchExcludedGames(_kHouseholdId).first,
          [_server('ce-1')],
        );

        await sharing.restoreExcludedGame(_kHouseholdId, 'ce-1');

        expect(await _rows(db), {
          'ce-1': (ExcludedGameState.waitingToRestore, null, _at),
        });
        expect(await sharing.watchExcludedGames(_kHouseholdId).first, isNull);
      });
    });

    test('an empty refresh deletes every excluded row and keeps the waiting '
        'ones', () async {
      await sharing.cacheRead(_kHouseholdId, [
        _server('ce-gone'),
        _server('ce-reason', reason: 'old'),
        _server('ce-restore'),
      ]);
      await sharing.setExclusionReason(_kHouseholdId, 'ce-reason', 'new');
      await sharing.restoreExcludedGame(_kHouseholdId, 'ce-restore');
      await sharing.excludeGames(_kHouseholdId, [_item('ce-new')]);

      await sharing.cacheRead(_kHouseholdId, const []);

      expect(await _rows(db), {
        'ce-reason': (ExcludedGameState.waitingToExclude, 'new', _at),
        'ce-restore': (ExcludedGameState.waitingToRestore, null, _at),
        'ce-new': (ExcludedGameState.waitingToExclude, null, null),
      });
      expect(
        (await sharing
                .watchExcludedGames(
                  _kHouseholdId,
                )
                .first)!
            .map((g) => g.collectionEntryId),
        ['ce-reason', 'ce-new'],
      );
    });

    test('a game excluded and put back before either is sent, whose '
        'exclusion settles first, stays put back through a refresh, the '
        'restore parked included', () async {
      final [exclude] = await sharing.excludeGames(_kHouseholdId, [
        _item('ce-1'),
      ]);
      final restore = await sharing.restoreExcludedGame(_kHouseholdId, 'ce-1');
      expect(await _rows(db), isEmpty);

      await sharing.settleExcluded(
        _server('ce-1'),
        completedSyncQueueId: exclude.syncQueueId,
      );

      // The server holds it now, and the restore still waits: stored again,
      // waiting to be put back, which no read lists.
      expect(await _rows(db), {
        'ce-1': (ExcludedGameState.waitingToRestore, null, _at),
      });
      await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);
      expect(await sharing.watchExcludedGames(_kHouseholdId).first, isEmpty);

      await queue.park(restore.syncQueueId, error: 'refused: 500');
      await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);
      expect(await sharing.watchExcludedGames(_kHouseholdId).first, isEmpty);
      expect(await _rows(db), {
        'ce-1': (ExcludedGameState.waitingToRestore, null, _at),
      });

      await sharing.settleRestored(
        _kHouseholdId,
        'ce-1',
        completedSyncQueueId: restore.syncQueueId,
      );
      expect(await _rows(db), isEmpty);
      expect(await queue.getOutstandingEntries(), isEmpty);
    });

    test('an exclusion that settles under a later restore leaves the game a '
        'refresh brought back meanwhile waiting to be put back', () async {
      final [exclude] = await sharing.excludeGames(_kHouseholdId, [
        _item('ce-1'),
      ]);
      final restore = await sharing.restoreExcludedGame(_kHouseholdId, 'ce-1');
      // Excluded from another device before either op is sent.
      final elsewhere = DateTime.utc(2026, 12, 2);
      await sharing.cacheRead(_kHouseholdId, [
        _server('ce-1', excludedAt: elsewhere),
      ]);

      await sharing.settleExcluded(
        _server('ce-1', excludedAt: elsewhere),
        completedSyncQueueId: exclude.syncQueueId,
      );

      expect(await _rows(db), {
        'ce-1': (ExcludedGameState.waitingToRestore, null, elsewhere),
      });
      expect(await sharing.watchExcludedGames(_kHouseholdId).first, isEmpty);

      await sharing.settleRestored(
        _kHouseholdId,
        'ce-1',
        completedSyncQueueId: restore.syncQueueId,
      );
      expect(await _rows(db), isEmpty);
    });

    test('put back, excluded and put back again: each settle leaves what the '
        'ops after it make of the server', () async {
      await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);
      final first = await sharing.restoreExcludedGame(_kHouseholdId, 'ce-1');
      final [again] = await sharing.excludeGames(_kHouseholdId, [
        _item('ce-1'),
      ]);
      final last = await sharing.restoreExcludedGame(_kHouseholdId, 'ce-1');

      await sharing.settleRestored(
        _kHouseholdId,
        'ce-1',
        completedSyncQueueId: first.syncQueueId,
      );
      // The server holds none, and the last op puts it back: no row.
      expect(await _rows(db), isEmpty);

      final excludedAgain = DateTime.utc(2026, 12, 4);
      await sharing.settleExcluded(
        _server('ce-1', excludedAt: excludedAgain),
        completedSyncQueueId: again.syncQueueId,
      );
      expect(await _rows(db), {
        'ce-1': (ExcludedGameState.waitingToRestore, null, excludedAgain),
      });
      await sharing.cacheRead(_kHouseholdId, [
        _server('ce-1', excludedAt: excludedAgain),
      ]);
      expect(await sharing.watchExcludedGames(_kHouseholdId).first, isEmpty);

      await sharing.settleRestored(
        _kHouseholdId,
        'ce-1',
        completedSyncQueueId: last.syncQueueId,
      );
      expect(await _rows(db), isEmpty);
      expect(await queue.getOutstandingEntries(), isEmpty);
    });
  });

  group('settleGone', () {
    test('settleGone of each op drops only its effect', () async {
      await sharing.cacheRead(_kHouseholdId, [
        _server('ce-restored'),
        _server('ce-reason', reason: 'old'),
        _server('ce-kept'),
      ]);
      final sharingOff = await sharing.setCollectionSharing(
        _kHouseholdId,
        on: false,
      );
      final [exclude] = await sharing.excludeGames(_kHouseholdId, [
        _item('ce-new'),
      ]);
      final restore = await sharing.restoreExcludedGame(
        _kHouseholdId,
        'ce-restored',
      );
      final reason = await sharing.setExclusionReason(
        _kHouseholdId,
        'ce-reason',
        'new',
      );

      // An entry gone.
      await sharing.settleGone(
        exclude.operation,
        completedSyncQueueId: exclude.syncQueueId,
      );
      expect(await _rows(db), {
        'ce-restored': (ExcludedGameState.waitingToRestore, null, _at),
        'ce-reason': (ExcludedGameState.waitingToExclude, 'new', _at),
        'ce-kept': (ExcludedGameState.excluded, null, _at),
      });
      expect(await _sharingColumns(db), (true, false));

      // Not a member.
      await sharing.settleGone(
        sharingOff.operation,
        completedSyncQueueId: sharingOff.syncQueueId,
      );
      expect(await _sharingColumns(db), (true, null));
      expect(await _rows(db), hasLength(3));

      // A game not excluded.
      await sharing.settleGone(
        restore.operation,
        completedSyncQueueId: restore.syncQueueId,
      );
      expect(await _rows(db), {
        'ce-reason': (ExcludedGameState.waitingToExclude, 'new', _at),
        'ce-kept': (ExcludedGameState.excluded, null, _at),
      });

      // An entry gone, for one the server held.
      await sharing.settleGone(
        reason.operation,
        completedSyncQueueId: reason.syncQueueId,
      );
      expect(await _rows(db), {
        'ce-kept': (ExcludedGameState.excluded, null, _at),
      });

      expect(await queue.getOutstandingEntries(), isEmpty);
      expect(
        (await queue.getAllEntries()).map((e) => e.status),
        everyElement(SyncStatus.completed),
      );
    });

    test('settleGone with a later op outstanding keeps what the later op '
        'did', () async {
      await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);
      final restore = await sharing.restoreExcludedGame(_kHouseholdId, 'ce-1');
      await sharing.excludeGames(_kHouseholdId, [_item('ce-1')]);
      final off = await sharing.setCollectionSharing(_kHouseholdId, on: false);
      await sharing.setCollectionSharing(_kHouseholdId, on: true);

      await sharing.settleGone(
        restore.operation,
        completedSyncQueueId: restore.syncQueueId,
      );
      await sharing.settleGone(
        off.operation,
        completedSyncQueueId: off.syncQueueId,
      );

      // The server says it holds no exclusion, so none is recorded.
      expect(await _rows(db), {
        'ce-1': (ExcludedGameState.waitingToExclude, null, null),
      });
      expect(await _sharingColumns(db), (true, true));
    });

    test('settleGone with an earlier op outstanding sets the state back to '
        'what that op made it', () async {
      final off = await sharing.setCollectionSharing(_kHouseholdId, on: false);
      final on = await sharing.setCollectionSharing(_kHouseholdId, on: true);
      await queue.park(off.syncQueueId, error: 'refused: 403');

      await sharing.settleGone(
        on.operation,
        completedSyncQueueId: on.syncQueueId,
      );

      expect(await _sharingColumns(db), (true, false));
    });

    test('an exclusion gone under a later restore leaves no row, and the '
        'restore gone after it changes nothing', () async {
      await sharing.cacheRead(_kHouseholdId, [
        _server('ce-1', reason: 'old'),
      ]);
      final reason = await sharing.setExclusionReason(
        _kHouseholdId,
        'ce-1',
        'new',
      );
      final restore = await sharing.restoreExcludedGame(_kHouseholdId, 'ce-1');

      // The entry is gone on the server, and its exclusion with it.
      await sharing.settleGone(
        reason.operation,
        completedSyncQueueId: reason.syncQueueId,
      );
      expect(await _rows(db), isEmpty);
      await sharing.cacheRead(_kHouseholdId, const []);
      expect(await _rows(db), isEmpty);

      await sharing.settleGone(
        restore.operation,
        completedSyncQueueId: restore.syncQueueId,
      );
      expect(await _rows(db), isEmpty);
      expect(await queue.getOutstandingEntries(), isEmpty);
    });
  });

  group('discardQueuedOp', () {
    test('each discard restores the state before the op', () async {
      await sharing.cacheRead(_kHouseholdId, [
        _server('ce-restored'),
        _server('ce-reason', reason: 'old'),
      ]);
      final queued = [
        await sharing.setCollectionSharing(_kHouseholdId, on: false),
        ...await sharing.excludeGames(_kHouseholdId, [_item('ce-new')]),
        await sharing.restoreExcludedGame(_kHouseholdId, 'ce-restored'),
        await sharing.setExclusionReason(_kHouseholdId, 'ce-reason', 'new'),
      ];
      for (final op in queued) {
        await queue.park(op.syncQueueId, error: 'refused: 403');
      }
      final [sharingOff, exclude, restore, reason] = queued;

      expect(await sharing.discardQueuedOp(sharingOff.syncQueueId), isTrue);
      expect(await _sharingColumns(db), (true, null));
      expect((await me()).collectionSharingWaiting, isFalse);

      expect(await sharing.discardQueuedOp(exclude.syncQueueId), isTrue);
      expect((await _rows(db)).keys, isNot(contains('ce-new')));

      expect(await sharing.discardQueuedOp(restore.syncQueueId), isTrue);
      expect(
        (await _rows(db))['ce-restored'],
        (ExcludedGameState.excluded, null, _at),
      );

      expect(await sharing.discardQueuedOp(reason.syncQueueId), isTrue);
      // Excluded as before. The reason the server holds comes back with the
      // next refresh.
      expect((await _rows(db))['ce-reason']!.$1, ExcludedGameState.excluded);

      expect(await queue.getAllEntries(), isEmpty);
      expect(
        (await sharing
                .watchExcludedGames(
                  _kHouseholdId,
                )
                .first)!
            .map((g) => g.collectionEntryId)
            .toSet(),
        {'ce-restored', 'ce-reason'},
      );
    });

    test('a discard keeps what a later op did', () async {
      await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);
      final off = await sharing.setCollectionSharing(_kHouseholdId, on: false);
      await sharing.setCollectionSharing(_kHouseholdId, on: true);
      final restore = await sharing.restoreExcludedGame(_kHouseholdId, 'ce-1');
      await sharing.excludeGames(_kHouseholdId, [_item('ce-1')]);
      await queue.park(off.syncQueueId, error: 'refused: 403');
      await queue.park(restore.syncQueueId, error: 'refused: 403');

      expect(await sharing.discardQueuedOp(off.syncQueueId), isTrue);
      expect(await sharing.discardQueuedOp(restore.syncQueueId), isTrue);

      expect(await _sharingColumns(db), (true, true));
      expect(await _rows(db), {
        'ce-1': (ExcludedGameState.waitingToExclude, null, _at),
      });
    });

    test(
      'a discard between ops that stay replays them all: a reason change '
      'before a discarded restore stands under the exclusion after it',
      () async {
        await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);
        await sharing.setExclusionReason(_kHouseholdId, 'ce-1', 'Mine');
        final restore = await sharing.restoreExcludedGame(
          _kHouseholdId,
          'ce-1',
        );
        // Excluded again with no reason, which leaves the server's as it is.
        await sharing.excludeGames(_kHouseholdId, [_item('ce-1')]);
        expect((await _rows(db))['ce-1']!.$2, isNull);
        await queue.park(restore.syncQueueId, error: 'refused: 403');

        expect(await sharing.discardQueuedOp(restore.syncQueueId), isTrue);

        expect(await _rows(db), {
          'ce-1': (ExcludedGameState.waitingToExclude, 'Mine', _at),
        });
      },
    );

    test('a discard sets the state back to what an earlier outstanding op '
        'made it', () async {
      final off = await sharing.setCollectionSharing(_kHouseholdId, on: false);
      final on = await sharing.setCollectionSharing(_kHouseholdId, on: true);
      final [exclude] = await sharing.excludeGames(_kHouseholdId, [
        _item('ce-1'),
      ]);
      final first = await sharing.setExclusionReason(
        _kHouseholdId,
        'ce-1',
        'first',
      );
      final second = await sharing.setExclusionReason(
        _kHouseholdId,
        'ce-1',
        'second',
      );
      for (final op in [off, on, exclude, first, second]) {
        await queue.park(op.syncQueueId, error: 'refused: 403');
      }

      expect(await sharing.discardQueuedOp(on.syncQueueId), isTrue);
      expect(await _sharingColumns(db), (true, false));

      expect(await sharing.discardQueuedOp(second.syncQueueId), isTrue);
      expect(await _rows(db), {
        'ce-1': (ExcludedGameState.waitingToExclude, 'first', null),
      });
      expect(await sharing.discardQueuedOp(first.syncQueueId), isTrue);
      expect(await _rows(db), {
        'ce-1': (ExcludedGameState.waitingToExclude, null, null),
      });
    });

    test('a discard under a later restore keeps the game waiting to be put '
        'back through a refresh', () async {
      await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);
      final reason = await sharing.setExclusionReason(
        _kHouseholdId,
        'ce-1',
        'new',
      );
      await sharing.restoreExcludedGame(_kHouseholdId, 'ce-1');
      await queue.park(reason.syncQueueId, error: 'refused: 403');

      expect(await sharing.discardQueuedOp(reason.syncQueueId), isTrue);
      await sharing.cacheRead(_kHouseholdId, [_server('ce-1')]);

      expect(await _rows(db), {
        'ce-1': (ExcludedGameState.waitingToRestore, 'new', _at),
      });
      expect(await sharing.watchExcludedGames(_kHouseholdId).first, isEmpty);
    });

    group('a restore undone while the exclusion before it waits (#493)', () {
      late ({String restore, CollectionSharingOperation operation}) queued;

      /// The exclusion and the reason change queued before the restore.
      late List<String> before;

      setUp(() async {
        await seedPlatformGame(db, id: 'pg-ce-1');
        await db
            .into(db.gameCollectionsTable)
            .insert(
              GameCollectionsTableCompanion.insert(
                id: 'ce-1',
                userId: _kUserId,
                platformGameId: 'pg-ce-1',
                medium: 'Physical',
                createdAt: _at,
                updatedAt: _at,
              ),
            );
        final [exclude] = await sharing.excludeGames(_kHouseholdId, [
          _item('ce-1'),
        ]);
        final reason = await sharing.setExclusionReason(
          _kHouseholdId,
          'ce-1',
          'Mine',
        );
        // Put back before the server held it, so the row goes.
        final restore = await sharing.restoreExcludedGame(
          _kHouseholdId,
          'ce-1',
        );
        expect(await _rows(db), isEmpty);
        await queue.park(exclude.syncQueueId, error: 'refused: 409');
        await queue.park(reason.syncQueueId, error: 'refused: 409');
        queued = (restore: restore.syncQueueId, operation: restore.operation);
        before = [exclude.syncQueueId, reason.syncQueueId];
      });

      test('by a discard, brings the game back from its cached entry, '
          'waiting to be excluded', () async {
        await queue.park(queued.restore, error: 'refused: 409');

        expect(await sharing.discardQueuedOp(queued.restore), isTrue);

        expect(await _rows(db), {
          'ce-1': (ExcludedGameState.waitingToExclude, 'Mine', null),
        });
      });

      test('settled as gone, is put back as one that landed: the server '
          'holds no exclusion of the game, as the restore asked, so the stuck '
          'ops before it are done with', () async {
        expect(await queue.claim(queued.restore), isTrue);

        await sharing.settleGone(
          queued.operation,
          completedSyncQueueId: queued.restore,
        );

        expect(await _rows(db), isEmpty);
        for (final id in before) {
          expect((await queue.getEntry(id))!.status, SyncStatus.completed);
        }
        expect(await queue.getOutstandingEntries(), isEmpty);
      });
    });

    test('an op that is not stuck is left alone', () async {
      final off = await sharing.setCollectionSharing(_kHouseholdId, on: false);

      expect(await sharing.discardQueuedOp(off.syncQueueId), isFalse);
      expect(await sharing.discardQueuedOp('sq-unknown'), isFalse);

      expect(await _sharingColumns(db), (true, false));
      expect(await queue.getOutstandingEntries(), hasLength(1));
    });

    test('an op another repository discards is refused', () async {
      const op = CreateHouseholdOperation(localId: 'h-local', name: 'Smiths');
      final entry = await queue.enqueue(op);
      await queue.park(entry.id, error: 'refused: 400');

      await expectLater(
        sharing.discardQueuedOp(entry.id),
        throwsArgumentError,
      );
      expect(await queue.getEntry(entry.id), isNotNull);
    });
  });

  group('whose', () {
    test("another viewer's excluded games and waiting sharing change are never "
        'read', () async {
      final theirQueue = SyncQueueRepositoryImpl(
        db,
        clock,
        userId: _kOtherUserId,
      );
      final theirs = CollectionSharingRepositoryImpl(
        db,
        userId: _kOtherUserId,
        syncQueue: theirQueue,
        clock: clock,
      );
      final theirHouseholds = HouseholdRepositoryImpl(
        db: db,
        currentUserId: () => _kOtherUserId,
        syncQueue: theirQueue,
        clock: clock,
      );
      addTearDown(theirs.onDispose);
      addTearDown(theirHouseholds.onDispose);
      addTearDown(theirQueue.onDispose);

      await sharing.setCollectionSharing(_kHouseholdId, on: false);
      await sharing.cacheRead(_kHouseholdId, [
        _server('ce-mine', reason: 'mine'),
      ]);
      await sharing.excludeGames(_kHouseholdId, [_item('ce-waiting')]);

      // Nothing of mine reads as theirs, before their first read or after.
      expect(await theirs.watchExcludedGames(_kHouseholdId).first, isNull);
      await theirs.cacheRead(_kHouseholdId, const []);
      expect(await theirs.watchExcludedGames(_kHouseholdId).first, isEmpty);
      final roster = await theirHouseholds.getMembers(_kHouseholdId);
      final mine = roster.singleWhere((m) => m.userId == _kUserId);
      expect(mine.collectionSharing, isTrue);
      expect(mine.collectionSharingWaiting, isFalse);
      final watched = await theirHouseholds.watchMembers(_kHouseholdId).first;
      expect(
        watched.singleWhere((m) => m.userId == _kUserId).collectionSharing,
        isTrue,
      );

      // Their writes leave mine alone.
      await theirs.setCollectionSharing(_kHouseholdId, on: false);
      await theirs.excludeGames(_kHouseholdId, [
        _item('ce-theirs', userId: _kOtherUserId),
      ]);
      await theirs.cacheRead(_kHouseholdId, const []);
      expect(await _rows(db), {
        'ce-mine': (ExcludedGameState.excluded, 'mine', _at),
        'ce-waiting': (ExcludedGameState.waitingToExclude, null, null),
      });
      expect(
        (await sharing
                .watchExcludedGames(
                  _kHouseholdId,
                )
                .first)!
            .map((g) => g.collectionEntryId),
        ['ce-waiting', 'ce-mine'],
      );
      expect(await _sharingColumns(db), (true, false));
      final theirRow = (await households.getMembers(
        _kHouseholdId,
      )).singleWhere((m) => m.userId == _kOtherUserId);
      expect(theirRow.collectionSharingWaiting, isFalse);
    });
  });

  group('removals', () {
    Future<void> seedBoth() async {
      final theirs = CollectionSharingRepositoryImpl(
        db,
        userId: _kOtherUserId,
        syncQueue: SyncQueueRepositoryImpl(db, clock, userId: _kOtherUserId),
        clock: clock,
      );
      addTearDown(theirs.onDispose);
      await sharing.cacheRead(_kHouseholdId, [_server('ce-mine')]);
      await sharing.excludeGames(_kHouseholdId, [_item('ce-waiting')]);
      await theirs.cacheRead(_kHouseholdId, [_server('ce-theirs')]);
    }

    test("removeCachedMember removes the viewer's excluded games", () async {
      await seedBoth();

      await households.removeCachedMember(_kHouseholdId, _kUserId);

      expect(await _rows(db), isEmpty);
      expect(await _rows(db, memberId: _kOtherMemberId), {
        'ce-theirs': (ExcludedGameState.excluded, null, _at),
      });
      expect(await sharing.watchExcludedGames(_kHouseholdId).first, isNull);
    });

    test('purging a membership removes its excluded games', () async {
      await seedBoth();
      final purgeable = await households.purgeableMemberships();

      await households.purgeHouseholdsAbsentFrom(
        const {},
        purgeable: purgeable,
      );

      expect(await _rows(db), isEmpty);
      expect(await _rows(db, memberId: _kOtherMemberId), hasLength(1));
    });

    test('a roster refresh keeps excluded games, and one that drops a member '
        'removes theirs', () async {
      await seedBoth();

      await households.cacheHouseholdWithRoster(_household(), [
        _serverMember(collectionSharing: true),
      ]);

      expect(await _rows(db), {
        'ce-mine': (ExcludedGameState.excluded, null, _at),
        'ce-waiting': (ExcludedGameState.waitingToExclude, null, null),
      });
      expect(await _rows(db, memberId: _kOtherMemberId), isEmpty);
      expect(
        await sharing.watchExcludedGames(_kHouseholdId).first,
        hasLength(2),
      );
    });
  });

  test('a reason is never logged, printed or put in an error', () async {
    const reason = 'Lent to Sam until the spring';
    final records = <LogRecord>[];
    final previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    final logs = Logger.root.onRecord.listen(records.add);
    addTearDown(() async {
      await logs.cancel();
      Logger.root.level = previousLevel;
    });
    final printed = <String>[];
    final errors = <Object>[];

    await runZoned(
      () async {
        await sharing.cacheRead(_kHouseholdId, [
          _server('ce-1', reason: reason),
        ]);
        final set = await sharing.setExclusionReason(
          _kHouseholdId,
          'ce-1',
          '  $reason ',
        );
        await sharing.settleExcluded(
          _server('ce-1', reason: reason),
          completedSyncQueueId: set.syncQueueId,
        );
        final again = await sharing.setExclusionReason(
          _kHouseholdId,
          'ce-1',
          reason,
        );
        await queue.park(again.syncQueueId, error: 'refused: 403');
        await sharing.discardQueuedOp(again.syncQueueId);
        final gone = await sharing.setExclusionReason(
          _kHouseholdId,
          'ce-1',
          reason,
        );
        await sharing.settleGone(
          gone.operation,
          completedSyncQueueId: gone.syncQueueId,
        );
        await sharing.watchExcludedGames(_kHouseholdId).first;
        // Refused writes, whose errors a caller might log.
        for (final entryId in ['ce-1', 'ce-unknown']) {
          try {
            await sharing.setExclusionReason(_kHouseholdId, entryId, reason);
          } on Object catch (error) {
            errors.add(error);
          }
        }
        try {
          await sharing.setExclusionReason('h-unknown', 'ce-1', reason);
        } on Object catch (error) {
          errors.add(error);
        }
      },
      zoneSpecification: ZoneSpecification(
        print: (self, parent, zone, line) => printed.add(line),
      ),
    );

    expect(errors, hasLength(3), reason: 'every refusal was reached');
    for (final error in errors) {
      expect(error.toString(), isNot(contains('Lent to Sam')));
    }
    for (final record in records) {
      expect(record.message, isNot(contains('Lent to Sam')));
      expect('${record.object}', isNot(contains('Lent to Sam')));
      expect('${record.error}', isNot(contains('Lent to Sam')));
    }
    expect(printed.join('\n'), isNot(contains('Lent to Sam')));
  });

  test('after disposal the writes throw and a watch closes', () async {
    final closed = Completer<void>();
    final sub = sharing
        .watchExcludedGames(_kHouseholdId)
        .listen((_) {}, onDone: closed.complete);
    addTearDown(sub.cancel);
    await pumpEventQueue();

    await sharing.onDispose();

    await closed.future.timeout(const Duration(seconds: 1));
    await expectLater(
      sharing.setCollectionSharing(_kHouseholdId, on: false),
      throwsStateError,
    );
    await expectLater(
      sharing.cacheRead(_kHouseholdId, const []),
      throwsStateError,
    );
  });
}
