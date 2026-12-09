import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift_dev/api/migrations_native.dart';
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/household_repository_impl.dart';
import 'package:drift_storage/src/repositories/sync_queue_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';

import '../../support/fixed_clock.dart';
import 'generated/schema.dart';
import 'generated/schema_v1.dart' as v1;
import 'generated/schema_v10.dart' as v10;
import 'generated/schema_v11.dart' as v11;
import 'generated/schema_v12.dart' as v12;
import 'generated/schema_v13.dart' as v13;
import 'generated/schema_v14.dart' as v14;
import 'generated/schema_v15.dart' as v15;
import 'generated/schema_v16.dart' as v16;
import 'generated/schema_v17.dart' as v17;
import 'generated/schema_v18.dart' as v18;
import 'generated/schema_v19.dart' as v19;
import 'generated/schema_v2.dart' as v2;
import 'generated/schema_v20.dart' as v20;
import 'generated/schema_v21.dart' as v21;
import 'generated/schema_v22.dart' as v22;
import 'generated/schema_v23.dart' as v23;
import 'generated/schema_v24.dart' as v24;
import 'generated/schema_v25.dart' as v25;
import 'generated/schema_v26.dart' as v26;
import 'generated/schema_v3.dart' as v3;
import 'generated/schema_v4.dart' as v4;
import 'generated/schema_v5.dart' as v5;
import 'generated/schema_v6.dart' as v6;
import 'generated/schema_v7.dart' as v7;
import 'generated/schema_v8.dart' as v8;
import 'generated/schema_v9.dart' as v9;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late SchemaVerifier verifier;

  setUpAll(() {
    verifier = SchemaVerifier(GeneratedHelper());
  });

  group('simple database migrations', () {
    // These simple tests verify all possible schema updates with a simple (no
    // data) migration. This is a quick way to ensure that written database
    // migrations properly alter the schema.
    const versions = GeneratedHelper.versions;
    for (final (i, fromVersion) in versions.indexed) {
      group('from $fromVersion', () {
        for (final toVersion in versions.skip(i + 1)) {
          test('to $toVersion', () async {
            final schema = await verifier.schemaAt(fromVersion);
            final db = ServerDatabase(schema.newConnection());
            await verifier.migrateAndValidate(db, toVersion);
            // Foreign keys are off while the steps run (#1225), so nothing
            // checked them during the upgrade. Every reference must still
            // resolve.
            final violations = await db
                .customSelect('PRAGMA foreign_key_check')
                .get();
            expect(violations, isEmpty);
            await db.close();
          });
        }
      });
    }
  });

  // Data-integrity coverage for v1 → v2 (#39): the step adds
  // `households.is_dirty` and `households.is_local_only` via `addColumn`.
  // Both are `BOOLEAN NOT NULL DEFAULT 0`, so the migration must preserve
  // every pre-existing row and back-fill the two new columns with `false`
  // (`0`) rather than dropping or rebuilding the table.
  //
  // Seeded rows are deliberately minimal but representative of the tables the
  // household create path touches: a household, its owner member (exercising
  // the `household_members.household_id` foreign key across the migration),
  // and a queued sync operation. `games` / `platform_games` /
  // `game_collections` are untouched by this step and stay empty.
  //
  // Timestamps are opaque strings here: `store_date_time_values_as_text: true`
  // means Drift persists them as text, and this step neither reads nor
  // rewrites them — they must survive byte-for-byte.
  test('migration from v1 to v2 does not corrupt data', () async {
    const householdId = 'hh_v1_1';
    const deletedHouseholdId = 'hh_v1_deleted';
    const createdAt = '2024-01-15T10:30:00.000Z';
    const updatedAt = '2024-01-16T09:00:00.000Z';
    const deletedAt = '2024-01-17T12:00:00.000Z';

    final oldGamesData = <v1.GamesData>[];
    final expectedNewGamesData = <v2.GamesData>[];

    final oldPlatformGamesData = <v1.PlatformGamesData>[];
    final expectedNewPlatformGamesData = <v2.PlatformGamesData>[];

    final oldGameCollectionsData = <v1.GameCollectionsData>[];
    final expectedNewGameCollectionsData = <v2.GameCollectionsData>[];

    // A live household and a tombstoned one, so the nullable `deleted_at`
    // column is covered in both states.
    final oldHouseholdsData = <v1.HouseholdsData>[
      const v1.HouseholdsData(
        id: householdId,
        name: 'Game Night HQ',
        description: 'Where we play',
        image: 'hq.png',
        createdAt: createdAt,
        updatedAt: updatedAt,
      ),
      const v1.HouseholdsData(
        id: deletedHouseholdId,
        name: 'Old Household',
        deletedAt: deletedAt,
        createdAt: createdAt,
        updatedAt: updatedAt,
      ),
    ];
    // Same rows, with the two new flags back-filled to false (0).
    final expectedNewHouseholdsData = <v2.HouseholdsData>[
      const v2.HouseholdsData(
        id: householdId,
        name: 'Game Night HQ',
        description: 'Where we play',
        image: 'hq.png',
        isDirty: 0,
        isLocalOnly: 0,
        createdAt: createdAt,
        updatedAt: updatedAt,
      ),
      const v2.HouseholdsData(
        id: deletedHouseholdId,
        name: 'Old Household',
        isDirty: 0,
        isLocalOnly: 0,
        deletedAt: deletedAt,
        createdAt: createdAt,
        updatedAt: updatedAt,
      ),
    ];

    // Owner member of the live household: its FK must still resolve after the
    // parent table is altered.
    final oldHouseholdMembersData = <v1.HouseholdMembersData>[
      const v1.HouseholdMembersData(
        id: 'hm_v1_1',
        userId: 'user_v1_1',
        householdId: householdId,
        showAllGames: 1,
        roleName: 'HouseholdOwner',
        createdAt: createdAt,
        updatedAt: updatedAt,
      ),
    ];
    final expectedNewHouseholdMembersData = <v2.HouseholdMembersData>[
      const v2.HouseholdMembersData(
        id: 'hm_v1_1',
        userId: 'user_v1_1',
        householdId: householdId,
        showAllGames: 1,
        roleName: 'HouseholdOwner',
        createdAt: createdAt,
        updatedAt: updatedAt,
      ),
    ];

    // A pending queued operation, so an un-drained queue is proven to survive
    // the upgrade (there is no drain worker yet — see #121). The payload is
    // the real `CreateHouseholdOperation.toJson()` shape: snake_case `type`
    // discriminator matching `CreateHouseholdOperation.type`, `local_id` for
    // the client-side cuid2, and optional fields omitted when null.
    const payload =
        '{"type":"create_household","local_id":"hh_local_1","name":"HQ"}';
    final oldSyncQueueData = <v1.SyncQueueData>[
      const v1.SyncQueueData(
        id: 'sq_v1_1',
        payload: payload,
        status: 'pending',
        retryCount: 0,
        createdAt: createdAt,
      ),
    ];
    final expectedNewSyncQueueData = <v2.SyncQueueData>[
      const v2.SyncQueueData(
        id: 'sq_v1_1',
        payload: payload,
        status: 'pending',
        retryCount: 0,
        createdAt: createdAt,
      ),
    ];

    await verifier.testWithDataIntegrity(
      oldVersion: 1,
      newVersion: 2,
      createOld: v1.DatabaseAtV1.new,
      createNew: v2.DatabaseAtV2.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch
          ..insertAll(oldDb.games, oldGamesData)
          ..insertAll(oldDb.platformGames, oldPlatformGamesData)
          ..insertAll(oldDb.gameCollections, oldGameCollectionsData)
          ..insertAll(oldDb.households, oldHouseholdsData)
          ..insertAll(oldDb.householdMembers, oldHouseholdMembersData)
          ..insertAll(oldDb.syncQueue, oldSyncQueueData);
      },
      validateItems: (newDb) async {
        expect(expectedNewGamesData, await newDb.select(newDb.games).get());
        expect(
          expectedNewPlatformGamesData,
          await newDb.select(newDb.platformGames).get(),
        );
        expect(
          expectedNewGameCollectionsData,
          await newDb.select(newDb.gameCollections).get(),
        );
        expect(
          expectedNewHouseholdsData,
          await newDb.select(newDb.households).get(),
        );
        expect(
          expectedNewHouseholdMembersData,
          await newDb.select(newDb.householdMembers).get(),
        );
        expect(
          expectedNewSyncQueueData,
          await newDb.select(newDb.syncQueue).get(),
        );
      },
    );
  });

  // Data-integrity coverage for v2 → v3 (#147): the step user-scopes the
  // sync queue by dropping and recreating `sync_queue` with the new
  // `user_id TEXT NOT NULL` column and the `(user_id, status, created_at)`
  // index. Two contracts are pinned here, both **deliberate**:
  //
  // 1. **Legacy sync_queue rows are DROPPED.** Pre-v3 rows carry no user
  //    attribution, and backfilling them from whichever session happens to
  //    run the migration would attribute work that may not be theirs —
  //    the exact cross-user hazard #147 exists to close. Destructive for
  //    this table by locked decision (acceptable pre-alpha; no production
  //    DBs exist).
  // 2. **Every other table is untouched.** The step names only
  //    `sync_queue`; households and members (seeded with live data,
  //    exercising the member FK across the migration) must survive
  //    byte-for-byte.
  test('migration from v2 to v3 drops legacy sync_queue rows and preserves '
      'everything else (#147)', () async {
    const householdId = 'hh_v2_1';
    const createdAt = '2024-01-15T10:30:00.000Z';
    const updatedAt = '2024-01-16T09:00:00.000Z';

    final oldHouseholdsData = <v2.HouseholdsData>[
      const v2.HouseholdsData(
        id: householdId,
        name: 'Game Night HQ',
        description: 'Where we play',
        isDirty: 0,
        isLocalOnly: 0,
        createdAt: createdAt,
        updatedAt: updatedAt,
      ),
    ];
    final expectedNewHouseholdsData = <v3.HouseholdsData>[
      const v3.HouseholdsData(
        id: householdId,
        name: 'Game Night HQ',
        description: 'Where we play',
        isDirty: 0,
        isLocalOnly: 0,
        createdAt: createdAt,
        updatedAt: updatedAt,
      ),
    ];

    final oldHouseholdMembersData = <v2.HouseholdMembersData>[
      const v2.HouseholdMembersData(
        id: 'hm_v2_1',
        userId: 'user_v2_1',
        householdId: householdId,
        showAllGames: 1,
        roleName: 'HouseholdOwner',
        createdAt: createdAt,
        updatedAt: updatedAt,
      ),
    ];
    final expectedNewHouseholdMembersData = <v3.HouseholdMembersData>[
      const v3.HouseholdMembersData(
        id: 'hm_v2_1',
        userId: 'user_v2_1',
        householdId: householdId,
        showAllGames: 1,
        roleName: 'HouseholdOwner',
        createdAt: createdAt,
        updatedAt: updatedAt,
      ),
    ];

    // Two queued rows in different states — both unattributed at v2,
    // both dropped at v3. A pending row is the case #98's retention rule
    // protects (a departed user's surviving offline write); pinning its removal
    // documents that the pre-alpha destructive default was chosen over a wrong
    // backfill, not overlooked.
    const payload =
        '{"type":"create_household","local_id":"hh_local_1","name":"HQ"}';
    final oldSyncQueueData = <v2.SyncQueueData>[
      const v2.SyncQueueData(
        id: 'sq_v2_pending',
        payload: payload,
        status: 'pending',
        retryCount: 0,
        createdAt: createdAt,
      ),
      const v2.SyncQueueData(
        id: 'sq_v2_completed',
        payload: payload,
        status: 'completed',
        retryCount: 0,
        createdAt: createdAt,
      ),
    ];

    await verifier.testWithDataIntegrity(
      oldVersion: 2,
      newVersion: 3,
      createOld: v2.DatabaseAtV2.new,
      createNew: v3.DatabaseAtV3.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch
          ..insertAll(oldDb.households, oldHouseholdsData)
          ..insertAll(oldDb.householdMembers, oldHouseholdMembersData)
          ..insertAll(oldDb.syncQueue, oldSyncQueueData);
      },
      validateItems: (newDb) async {
        expect(
          expectedNewHouseholdsData,
          await newDb.select(newDb.households).get(),
        );
        expect(
          expectedNewHouseholdMembersData,
          await newDb.select(newDb.householdMembers).get(),
        );
        // The locked #147 contract: legacy rows are gone, not carried.
        expect(await newDb.select(newDb.syncQueue).get(), isEmpty);
      },
    );
  });

  // Data-integrity coverage for v3 → v4 (#442): the step only creates
  // `household_moves`. Every existing table must survive byte-for-byte —
  // households and members seeded with live data (the member FK crossing the
  // migration) and a queued row, which unlike v2 → v3 is carried, not
  // dropped — and the new table starts empty.
  test('migration from v3 to v4 adds an empty household_moves and preserves '
      'everything else (#442)', () async {
    const householdId = 'hh_v3_1';
    const createdAt = '2024-01-15T10:30:00.000Z';
    const updatedAt = '2024-01-16T09:00:00.000Z';
    const payload =
        '{"type":"create_household","local_id":"hh_local_1","name":"HQ"}';

    final oldHouseholdsData = <v3.HouseholdsData>[
      const v3.HouseholdsData(
        id: householdId,
        name: 'Game Night HQ',
        isDirty: 0,
        isLocalOnly: 0,
        createdAt: createdAt,
        updatedAt: updatedAt,
      ),
    ];
    final expectedNewHouseholdsData = <v4.HouseholdsData>[
      const v4.HouseholdsData(
        id: householdId,
        name: 'Game Night HQ',
        isDirty: 0,
        isLocalOnly: 0,
        createdAt: createdAt,
        updatedAt: updatedAt,
      ),
    ];

    final oldHouseholdMembersData = <v3.HouseholdMembersData>[
      const v3.HouseholdMembersData(
        id: 'hm_v3_1',
        userId: 'user_v3_1',
        householdId: householdId,
        showAllGames: 1,
        roleName: 'HouseholdOwner',
        createdAt: createdAt,
        updatedAt: updatedAt,
      ),
    ];
    final expectedNewHouseholdMembersData = <v4.HouseholdMembersData>[
      const v4.HouseholdMembersData(
        id: 'hm_v3_1',
        userId: 'user_v3_1',
        householdId: householdId,
        showAllGames: 1,
        roleName: 'HouseholdOwner',
        createdAt: createdAt,
        updatedAt: updatedAt,
      ),
    ];

    final oldSyncQueueData = <v3.SyncQueueData>[
      const v3.SyncQueueData(
        id: 'sq_v3_1',
        userId: 'user_v3_1',
        payload: payload,
        status: 'pending',
        retryCount: 0,
        createdAt: createdAt,
      ),
    ];
    final expectedNewSyncQueueData = <v4.SyncQueueData>[
      const v4.SyncQueueData(
        id: 'sq_v3_1',
        userId: 'user_v3_1',
        payload: payload,
        status: 'pending',
        retryCount: 0,
        createdAt: createdAt,
      ),
    ];

    await verifier.testWithDataIntegrity(
      oldVersion: 3,
      newVersion: 4,
      createOld: v3.DatabaseAtV3.new,
      createNew: v4.DatabaseAtV4.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch
          ..insertAll(oldDb.households, oldHouseholdsData)
          ..insertAll(oldDb.householdMembers, oldHouseholdMembersData)
          ..insertAll(oldDb.syncQueue, oldSyncQueueData);
      },
      validateItems: (newDb) async {
        expect(
          expectedNewHouseholdsData,
          await newDb.select(newDb.households).get(),
        );
        expect(
          expectedNewHouseholdMembersData,
          await newDb.select(newDb.householdMembers).get(),
        );
        expect(
          expectedNewSyncQueueData,
          await newDb.select(newDb.syncQueue).get(),
        );
        expect(await newDb.select(newDb.householdMoves).get(), isEmpty);
      },
    );
  });

  // Data-integrity coverage for v4 → v5 (#142): the step only creates
  // `unsent_changes_users`. The queue is what the new table counts, so its
  // rows above all must be carried, not dropped; the new table starts empty,
  // because nothing before it recorded whose session was open.
  test('migration from v4 to v5 adds an empty unsent_changes_users and '
      'carries the queue (#142)', () async {
    const createdAt = '2024-01-15T10:30:00.000Z';
    const payload =
        '{"type":"create_household","local_id":"hh_local_1","name":"HQ"}';

    final oldSyncQueueData = <v4.SyncQueueData>[
      const v4.SyncQueueData(
        id: 'sq_v4_1',
        userId: 'user_v4_1',
        payload: payload,
        status: 'failed',
        retryCount: 3,
        lastError: 'rejected',
        createdAt: createdAt,
      ),
    ];
    final expectedNewSyncQueueData = <v5.SyncQueueData>[
      const v5.SyncQueueData(
        id: 'sq_v4_1',
        userId: 'user_v4_1',
        payload: payload,
        status: 'failed',
        retryCount: 3,
        lastError: 'rejected',
        createdAt: createdAt,
      ),
    ];

    final oldHouseholdMovesData = <v4.HouseholdMovesData>[
      const v4.HouseholdMovesData(localId: 'hh_local_1', serverId: 'hh_1'),
    ];
    final expectedNewHouseholdMovesData = <v5.HouseholdMovesData>[
      const v5.HouseholdMovesData(localId: 'hh_local_1', serverId: 'hh_1'),
    ];

    await verifier.testWithDataIntegrity(
      oldVersion: 4,
      newVersion: 5,
      createOld: v4.DatabaseAtV4.new,
      createNew: v5.DatabaseAtV5.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch
          ..insertAll(oldDb.syncQueue, oldSyncQueueData)
          ..insertAll(oldDb.householdMoves, oldHouseholdMovesData);
      },
      validateItems: (newDb) async {
        expect(
          expectedNewSyncQueueData,
          await newDb.select(newDb.syncQueue).get(),
        );
        expect(
          expectedNewHouseholdMovesData,
          await newDb.select(newDb.householdMoves).get(),
        );
        expect(await newDb.select(newDb.unsentChangesUsers).get(), isEmpty);
      },
    );
  });

  // Data-integrity coverage for v5 → v6 (#434, #406): the step adds the two
  // access tables and `full_record_cached_at` on `games` and
  // `platform_games`. Every row the cache already holds is carried, and
  // reads as summary-only: the hydrate is the only writer these tables have
  // had. The access tables are backfilled from `game_collections`, live and
  // removed rows alike, so each user keeps exactly the games their own
  // collection brought onto the device.
  test("migration from v5 to v6 records each collection row's user for its "
      'game and platform game, and leaves every cached row summary-only '
      '(#434, #406)', () async {
    const at = '2024-01-15T10:30:00.000Z';
    const deletedAt = '2024-01-17T12:00:00.000Z';

    v5.GamesData oldGame(String id) => v5.GamesData(
      id: id,
      title: 'Game $id',
      contentType: 'BaseGame',
      totalPlayCount: 0,
      ownedByCount: 0,
      categoriesJson: '[]',
      mechanicsJson: '[]',
      designersJson: '[]',
      publishersJson: '[]',
      tagsJson: '[]',
      visibility: 'Public',
      createdAt: at,
      updatedAt: at,
    );
    v6.GamesData newGame(String id) => v6.GamesData(
      id: id,
      title: 'Game $id',
      contentType: 'BaseGame',
      totalPlayCount: 0,
      ownedByCount: 0,
      categoriesJson: '[]',
      mechanicsJson: '[]',
      designersJson: '[]',
      publishersJson: '[]',
      tagsJson: '[]',
      visibility: 'Public',
      createdAt: at,
      updatedAt: at,
    );
    v5.PlatformGamesData oldPlatformGame(String id, String gameId) =>
        v5.PlatformGamesData(
          id: id,
          gameId: gameId,
          platformId: 'plat-$id',
          platformName: 'Tabletop',
          supportsSolo: 0,
          supportsLocal: 0,
          supportsOnline: 0,
          hasAsyncPlay: 0,
          hasRealtime: 0,
          hasTutorial: 0,
          createdAt: at,
          updatedAt: at,
        );
    v6.PlatformGamesData newPlatformGame(String id, String gameId) =>
        v6.PlatformGamesData(
          id: id,
          gameId: gameId,
          platformId: 'plat-$id',
          platformName: 'Tabletop',
          supportsSolo: 0,
          supportsLocal: 0,
          supportsOnline: 0,
          hasAsyncPlay: 0,
          hasRealtime: 0,
          hasTutorial: 0,
          createdAt: at,
          updatedAt: at,
        );
    v5.GameCollectionsData oldEntry(
      String id,
      String userId,
      String platformGameId, {
      String medium = 'Physical',
      String? deleted,
    }) => v5.GameCollectionsData(
      id: id,
      userId: userId,
      platformGameId: platformGameId,
      medium: medium,
      quantity: 1,
      isDirty: 0,
      isLocalOnly: 0,
      deletedAt: deleted,
      createdAt: at,
      updatedAt: at,
    );
    v6.GameCollectionsData newEntry(
      String id,
      String userId,
      String platformGameId, {
      String medium = 'Physical',
      String? deleted,
    }) => v6.GameCollectionsData(
      id: id,
      userId: userId,
      platformGameId: platformGameId,
      medium: medium,
      quantity: 1,
      isDirty: 0,
      isLocalOnly: 0,
      deletedAt: deleted,
      createdAt: at,
      updatedAt: at,
    );

    // A owns g-1 on pg-1 in two media, which must record one row each, and
    // removed g-2's pg-3. B owns g-1 on pg-2 only, so B gets g-1 but never
    // pg-1.
    final oldEntries = [
      oldEntry('gc-a1', 'user-a', 'pg-1'),
      oldEntry('gc-a2', 'user-a', 'pg-1', medium: 'Digital'),
      oldEntry('gc-a3', 'user-a', 'pg-3', deleted: deletedAt),
      oldEntry('gc-b1', 'user-b', 'pg-2'),
    ];
    final expectedEntries = [
      newEntry('gc-a1', 'user-a', 'pg-1'),
      newEntry('gc-a2', 'user-a', 'pg-1', medium: 'Digital'),
      newEntry('gc-a3', 'user-a', 'pg-3', deleted: deletedAt),
      newEntry('gc-b1', 'user-b', 'pg-2'),
    ];

    await verifier.testWithDataIntegrity(
      oldVersion: 5,
      newVersion: 6,
      createOld: v5.DatabaseAtV5.new,
      createNew: v6.DatabaseAtV6.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch
          ..insertAll(oldDb.games, [oldGame('g-1'), oldGame('g-2')])
          ..insertAll(oldDb.platformGames, [
            oldPlatformGame('pg-1', 'g-1'),
            oldPlatformGame('pg-2', 'g-1'),
            oldPlatformGame('pg-3', 'g-2'),
          ])
          ..insertAll(oldDb.gameCollections, oldEntries);
      },
      validateItems: (newDb) async {
        expect(await newDb.select(newDb.games).get(), [
          newGame('g-1'),
          newGame('g-2'),
        ]);
        expect(await newDb.select(newDb.platformGames).get(), [
          newPlatformGame('pg-1', 'g-1'),
          newPlatformGame('pg-2', 'g-1'),
          newPlatformGame('pg-3', 'g-2'),
        ]);
        expect(
          await newDb.select(newDb.gameCollections).get(),
          expectedEntries,
        );
        expect(
          await newDb.select(newDb.gameAccess).get(),
          unorderedEquals(const [
            v6.GameAccessData(
              userId: 'user-a',
              gameId: 'g-1',
              source: 'collection',
            ),
            v6.GameAccessData(
              userId: 'user-a',
              gameId: 'g-2',
              source: 'collection',
            ),
            v6.GameAccessData(
              userId: 'user-b',
              gameId: 'g-1',
              source: 'collection',
            ),
          ]),
        );
        expect(
          await newDb.select(newDb.platformGameAccess).get(),
          unorderedEquals(const [
            v6.PlatformGameAccessData(
              userId: 'user-a',
              platformGameId: 'pg-1',
              source: 'collection',
            ),
            v6.PlatformGameAccessData(
              userId: 'user-a',
              platformGameId: 'pg-3',
              source: 'collection',
            ),
            v6.PlatformGameAccessData(
              userId: 'user-b',
              platformGameId: 'pg-2',
              source: 'collection',
            ),
          ]),
        );
      },
    );
  });

  // Data-integrity coverage for v6 → v7 (#496): the step only creates the six
  // event tables and their four indexes. A household and a game stand for the
  // rows the cache already holds, which must come through unchanged, and every
  // new table starts empty, because no earlier version cached an event.
  test('migration from v6 to v7 adds empty event tables and preserves '
      'households and games', () async {
    const at = '2024-01-15T10:30:00.000Z';

    await verifier.testWithDataIntegrity(
      oldVersion: 6,
      newVersion: 7,
      createOld: v6.DatabaseAtV6.new,
      createNew: v7.DatabaseAtV7.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch
          ..insert(
            oldDb.households,
            const v6.HouseholdsData(
              id: 'hh_v6_1',
              name: 'Game Night HQ',
              description: 'Where we play',
              isDirty: 0,
              isLocalOnly: 0,
              createdAt: at,
              updatedAt: at,
            ),
          )
          ..insert(
            oldDb.games,
            const v6.GamesData(
              id: 'g-1',
              title: 'Game g-1',
              contentType: 'BaseGame',
              totalPlayCount: 0,
              ownedByCount: 0,
              categoriesJson: '[]',
              mechanicsJson: '[]',
              designersJson: '[]',
              publishersJson: '[]',
              tagsJson: '[]',
              visibility: 'Public',
              createdAt: at,
              updatedAt: at,
            ),
          );
      },
      validateItems: (newDb) async {
        expect(await newDb.select(newDb.households).get(), const [
          v7.HouseholdsData(
            id: 'hh_v6_1',
            name: 'Game Night HQ',
            description: 'Where we play',
            isDirty: 0,
            isLocalOnly: 0,
            createdAt: at,
            updatedAt: at,
          ),
        ]);
        expect(await newDb.select(newDb.games).get(), const [
          v7.GamesData(
            id: 'g-1',
            title: 'Game g-1',
            contentType: 'BaseGame',
            totalPlayCount: 0,
            ownedByCount: 0,
            categoriesJson: '[]',
            mechanicsJson: '[]',
            designersJson: '[]',
            publishersJson: '[]',
            tagsJson: '[]',
            visibility: 'Public',
            createdAt: at,
            updatedAt: at,
          ),
        ]);
        expect(await newDb.select(newDb.events).get(), isEmpty);
        expect(await newDb.select(newDb.eventOccurrences).get(), isEmpty);
        expect(await newDb.select(newDb.eventAttendees).get(), isEmpty);
        expect(await newDb.select(newDb.eventPolicies).get(), isEmpty);
        expect(await newDb.select(newDb.eventAccess).get(), isEmpty);
        expect(await newDb.select(newDb.eventGeneration).get(), isEmpty);
      },
    );
  });

  // Data-integrity coverage for v7 → v8 (#476): the step adds a nullable
  // `households.member_invite_policy`. A household cached before it holds
  // null, which reads as "settings not read yet", until the next hydrate
  // writes the policy the list carries.
  test('migration from v7 to v8 adds an empty member invite policy and '
      'keeps households', () async {
    const at = '2024-01-15T10:30:00.000Z';

    await verifier.testWithDataIntegrity(
      oldVersion: 7,
      newVersion: 8,
      createOld: v7.DatabaseAtV7.new,
      createNew: v8.DatabaseAtV8.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch.insert(
          oldDb.households,
          const v7.HouseholdsData(
            id: 'hh_v7_1',
            name: 'Game Night HQ',
            description: 'Where we play',
            isDirty: 0,
            isLocalOnly: 0,
            createdAt: at,
            updatedAt: at,
          ),
        );
      },
      validateItems: (newDb) async {
        expect(await newDb.select(newDb.households).get(), const [
          v8.HouseholdsData(
            id: 'hh_v7_1',
            name: 'Game Night HQ',
            description: 'Where we play',
            isDirty: 0,
            isLocalOnly: 0,
            createdAt: at,
            updatedAt: at,
          ),
        ]);
      },
    );
  });

  test('migration from v8 to v9 adds empty member names and keeps '
      'members', () async {
    const at = '2024-01-15T10:30:00.000Z';

    await verifier.testWithDataIntegrity(
      oldVersion: 8,
      newVersion: 9,
      createOld: v8.DatabaseAtV8.new,
      createNew: v9.DatabaseAtV9.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch
          ..insert(
            oldDb.households,
            const v8.HouseholdsData(
              id: 'hh_v8_1',
              name: 'Game Night HQ',
              isDirty: 0,
              isLocalOnly: 0,
              memberInvitePolicy: 'AdminsOnly',
              createdAt: at,
              updatedAt: at,
            ),
          )
          ..insert(
            oldDb.householdMembers,
            const v8.HouseholdMembersData(
              id: 'hm_v8_1',
              userId: 'user_1',
              householdId: 'hh_v8_1',
              showAllGames: 0,
              roleName: 'HouseholdOwner',
              createdAt: at,
              updatedAt: at,
            ),
          );
      },
      validateItems: (newDb) async {
        expect(await newDb.select(newDb.householdMembers).get(), const [
          v9.HouseholdMembersData(
            id: 'hm_v8_1',
            userId: 'user_1',
            householdId: 'hh_v8_1',
            showAllGames: 0,
            roleName: 'HouseholdOwner',
            createdAt: at,
            updatedAt: at,
          ),
        ]);
        expect(await newDb.select(newDb.households).get(), const [
          v9.HouseholdsData(
            id: 'hh_v8_1',
            name: 'Game Night HQ',
            isDirty: 0,
            isLocalOnly: 0,
            memberInvitePolicy: 'AdminsOnly',
            createdAt: at,
            updatedAt: at,
          ),
        ]);
      },
    );
  });

  // Data-integrity coverage for v9 → v10 (#499): the step only creates
  // `event_moves`. An event cached before it, one the sync queue owns above
  // all, must come through unchanged, and the new table starts empty because
  // no earlier version created an event on the device.
  test('migration from v9 to v10 adds an empty event_moves and preserves '
      'events', () async {
    const at = '2024-01-15T10:30:00.000Z';

    await verifier.testWithDataIntegrity(
      oldVersion: 9,
      newVersion: 10,
      createOld: v9.DatabaseAtV9.new,
      createNew: v10.DatabaseAtV10.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch.insert(
          oldDb.events,
          const v9.EventsData(
            id: 'e_v9_1',
            title: 'Game night',
            createdById: 'user_v9_1',
            householdId: 'hh_v9_1',
            description: 'Bring snacks.',
            location: 'Kitchen table',
            type: 'StrategyNight',
            reach: 'FriendsOfFriends',
            status: 'Ongoing',
            schedulingMode: 'Fixed',
            isDirty: 0,
            isLocalOnly: 1,
            generation: 4,
            createdAt: at,
            updatedAt: at,
          ),
        );
      },
      validateItems: (newDb) async {
        expect(await newDb.select(newDb.events).get(), const [
          v10.EventsData(
            id: 'e_v9_1',
            title: 'Game night',
            createdById: 'user_v9_1',
            householdId: 'hh_v9_1',
            description: 'Bring snacks.',
            location: 'Kitchen table',
            type: 'StrategyNight',
            reach: 'FriendsOfFriends',
            status: 'Ongoing',
            schedulingMode: 'Fixed',
            isDirty: 0,
            isLocalOnly: 1,
            generation: 4,
            createdAt: at,
            updatedAt: at,
          ),
        ]);
        expect(await newDb.select(newDb.eventMoves).get(), isEmpty);
      },
    );
  });

  // Data-integrity coverage for v10 → v11 (#602, #471): the step renames
  // `games.visibility` to `reach`, drops the play-time unit columns from
  // `games` and `platform_games` and `games.playing_time`, and indexes
  // `game_collections (platform_game_id)`. All of it is `ALTER TABLE` in
  // place on tables that other tables reference, so the seed is a full
  // chain: a game, a platform game on it and a collection row on that, each
  // of which must come through with every kept value as it was.
  //
  // The game's reach is `Household`, a value the server dropped. The rename
  // keeps it as written, and `Reach.fromWire` reads it as unknown, so no
  // value is mapped here.
  test('migration from v10 to v11 renames reach, drops the play-time units '
      'and indexes game_collections', () async {
    const at = '2024-01-15T10:30:00.000Z';
    const cachedAt = '2024-01-16T08:00:00.000Z';

    await verifier.testWithDataIntegrity(
      oldVersion: 10,
      newVersion: 11,
      createOld: v10.DatabaseAtV10.new,
      createNew: v11.DatabaseAtV11.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch
          ..insert(
            oldDb.games,
            const v10.GamesData(
              id: 'g_1',
              title: 'Brass',
              subtitle: 'Birmingham',
              publishYear: 2018,
              minPlayers: 2,
              maxPlayers: 4,
              playingTime: 90,
              minPlayTime: 60,
              minPlayTimeMeasure: 'Minutes',
              maxPlayTime: 120,
              maxPlayTimeMeasure: 'Minutes',
              minAge: 14,
              complexity: 3.9,
              contentType: 'BaseGame',
              totalPlayCount: 7,
              ownedByCount: 3,
              categoriesJson: '["Economic"]',
              mechanicsJson: '[]',
              designersJson: '["Martin Wallace"]',
              publishersJson: '[]',
              tagsJson: '[]',
              visibility: 'Household',
              createdById: 'user_1',
              createdAt: at,
              updatedAt: at,
              fullRecordCachedAt: cachedAt,
            ),
          )
          ..insert(
            oldDb.platformGames,
            const v10.PlatformGamesData(
              id: 'pg_1',
              gameId: 'g_1',
              platformId: 'plat_tabletop',
              platformName: 'Tabletop',
              minPlayTime: 45,
              minPlayTimeMeasure: 'Minutes',
              maxPlayTime: 90,
              maxPlayTimeMeasure: 'Minutes',
              supportsSolo: 1,
              supportsLocal: 1,
              supportsOnline: 0,
              hasAsyncPlay: 0,
              hasRealtime: 0,
              hasTutorial: 0,
              createdAt: at,
              updatedAt: at,
              fullRecordCachedAt: cachedAt,
            ),
          )
          ..insert(
            oldDb.gameCollections,
            const v10.GameCollectionsData(
              id: 'gc_1',
              userId: 'user_1',
              platformGameId: 'pg_1',
              medium: 'Physical',
              quantity: 1,
              rating: 8,
              isDirty: 0,
              isLocalOnly: 0,
              createdAt: at,
              updatedAt: at,
            ),
          );
      },
      validateItems: (newDb) async {
        expect(await newDb.select(newDb.games).get(), const [
          v11.GamesData(
            id: 'g_1',
            title: 'Brass',
            subtitle: 'Birmingham',
            publishYear: 2018,
            minPlayers: 2,
            maxPlayers: 4,
            minPlayTime: 60,
            maxPlayTime: 120,
            minAge: 14,
            complexity: 3.9,
            contentType: 'BaseGame',
            totalPlayCount: 7,
            ownedByCount: 3,
            categoriesJson: '["Economic"]',
            mechanicsJson: '[]',
            designersJson: '["Martin Wallace"]',
            publishersJson: '[]',
            tagsJson: '[]',
            reach: 'Household',
            createdById: 'user_1',
            createdAt: at,
            updatedAt: at,
            fullRecordCachedAt: cachedAt,
          ),
        ]);
        expect(await newDb.select(newDb.platformGames).get(), const [
          v11.PlatformGamesData(
            id: 'pg_1',
            gameId: 'g_1',
            platformId: 'plat_tabletop',
            platformName: 'Tabletop',
            minPlayTime: 45,
            maxPlayTime: 90,
            supportsSolo: 1,
            supportsLocal: 1,
            supportsOnline: 0,
            hasAsyncPlay: 0,
            hasRealtime: 0,
            hasTutorial: 0,
            createdAt: at,
            updatedAt: at,
            fullRecordCachedAt: cachedAt,
          ),
        ]);
        expect(await newDb.select(newDb.gameCollections).get(), const [
          v11.GameCollectionsData(
            id: 'gc_1',
            userId: 'user_1',
            platformGameId: 'pg_1',
            medium: 'Physical',
            quantity: 1,
            rating: 8,
            isDirty: 0,
            isLocalOnly: 0,
            createdAt: at,
            updatedAt: at,
          ),
        ]);
        final index = await newDb
            .customSelect(
              "SELECT name FROM sqlite_master WHERE type = 'index' "
              "AND name = 'game_collections_platform_game_id_idx'",
            )
            .get();
        expect(index, hasLength(1));
      },
    );
  });

  // Data-integrity coverage for v11 → v12 (#506): the step adds a nullable
  // `event_occurrences.cancel_reason`. A date cached before it, with its
  // event, must come through unchanged and read the new column as null.
  test('migration from v11 to v12 adds an empty cancel_reason', () async {
    const at = '2024-01-15T10:30:00.000Z';

    await verifier.testWithDataIntegrity(
      oldVersion: 11,
      newVersion: 12,
      createOld: v11.DatabaseAtV11.new,
      createNew: v12.DatabaseAtV12.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch
          ..insert(
            oldDb.events,
            const v11.EventsData(
              id: 'e_v11_1',
              title: 'Game night',
              createdById: 'user_v11_1',
              householdId: 'hh_v11_1',
              description: 'Bring snacks.',
              location: 'Kitchen table',
              type: 'StrategyNight',
              reach: 'FriendsOfFriends',
              status: 'Ongoing',
              schedulingMode: 'Fixed',
              isDirty: 0,
              isLocalOnly: 0,
              generation: 4,
              createdAt: at,
              updatedAt: at,
            ),
          )
          ..insert(
            oldDb.eventOccurrences,
            const v11.EventOccurrencesData(
              id: 'o_v11_1',
              eventId: 'e_v11_1',
              label: 'Day 1',
              startDate: at,
              endDate: at,
              location: 'Back room',
              status: 'Cancelled',
              sortOrder: 0,
              cancelledAt: at,
              createdAt: at,
              updatedAt: at,
            ),
          );
      },
      validateItems: (newDb) async {
        expect(await newDb.select(newDb.eventOccurrences).get(), const [
          v12.EventOccurrencesData(
            id: 'o_v11_1',
            eventId: 'e_v11_1',
            label: 'Day 1',
            startDate: at,
            endDate: at,
            location: 'Back room',
            status: 'Cancelled',
            sortOrder: 0,
            cancelledAt: at,
            createdAt: at,
            updatedAt: at,
          ),
        ]);
        expect(await newDb.select(newDb.events).get(), hasLength(1));
      },
    );
  });

  // Data-integrity coverage for v12 → v13 (#502): the step adds a nullable
  // `events.cancel_reason` and `events.cancelled_at`. An event cached before
  // it must come through unchanged and read both columns as null.
  test('migration from v12 to v13 adds an empty cancel_reason and '
      'cancelled_at to events', () async {
    const at = '2024-01-15T10:30:00.000Z';

    await verifier.testWithDataIntegrity(
      oldVersion: 12,
      newVersion: 13,
      createOld: v12.DatabaseAtV12.new,
      createNew: v13.DatabaseAtV13.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch.insert(
          oldDb.events,
          const v12.EventsData(
            id: 'e_v12_1',
            title: 'Game night',
            createdById: 'user_v12_1',
            householdId: 'hh_v12_1',
            description: 'Bring snacks.',
            location: 'Kitchen table',
            type: 'StrategyNight',
            reach: 'FriendsOfFriends',
            status: 'Ongoing',
            schedulingMode: 'Fixed',
            isDirty: 0,
            isLocalOnly: 0,
            generation: 4,
            createdAt: at,
            updatedAt: at,
          ),
        );
      },
      validateItems: (newDb) async {
        expect(await newDb.select(newDb.events).get(), const [
          v13.EventsData(
            id: 'e_v12_1',
            title: 'Game night',
            createdById: 'user_v12_1',
            householdId: 'hh_v12_1',
            description: 'Bring snacks.',
            location: 'Kitchen table',
            type: 'StrategyNight',
            reach: 'FriendsOfFriends',
            status: 'Ongoing',
            schedulingMode: 'Fixed',
            isDirty: 0,
            isLocalOnly: 0,
            generation: 4,
            createdAt: at,
            updatedAt: at,
          ),
        ]);
      },
    );
  });

  // Data-integrity coverage for v13 → v14 (#710): the step adds an empty
  // `list_layouts` and touches nothing else, so a cached game must come
  // through unchanged.
  test('migration from v13 to v14 adds an empty list_layouts and preserves '
      'games', () async {
    const at = '2024-01-15T10:30:00.000Z';

    await verifier.testWithDataIntegrity(
      oldVersion: 13,
      newVersion: 14,
      createOld: v13.DatabaseAtV13.new,
      createNew: v14.DatabaseAtV14.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch.insert(
          oldDb.games,
          const v13.GamesData(
            id: 'g_v13_1',
            title: 'Catan',
            contentType: 'BaseGame',
            totalPlayCount: 0,
            ownedByCount: 0,
            categoriesJson: '[]',
            mechanicsJson: '[]',
            designersJson: '[]',
            publishersJson: '[]',
            tagsJson: '[]',
            reach: 'Public',
            createdAt: at,
            updatedAt: at,
          ),
        );
      },
      validateItems: (newDb) async {
        expect(await newDb.select(newDb.listLayouts).get(), isEmpty);
        final games = await newDb.select(newDb.games).get();
        expect(games.map((g) => g.id), ['g_v13_1']);
        expect(games.single.title, 'Catan');
      },
    );
  });

  // Data-integrity coverage for v14 → v15 (#667): the step adds a nullable
  // `event_access.attendee_id`, `attendance_status`, `attendance_role` and
  // `rsvp_date`, the user's own answer as the list carried it. An access row
  // cached before it must come through unchanged and read all four as null,
  // which the list reads as no answer kept, falling back to the roster.
  test('v14 to v15 adds the attendance columns, empty', () async {
    const at = '2024-01-15T10:30:00.000Z';

    await verifier.testWithDataIntegrity(
      oldVersion: 14,
      newVersion: 15,
      createOld: v14.DatabaseAtV14.new,
      createNew: v15.DatabaseAtV15.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch
          ..insert(
            oldDb.events,
            const v14.EventsData(
              id: 'e_v14_1',
              title: 'Game night',
              createdById: 'user_v14_1',
              householdId: 'hh_v14_1',
              description: 'Bring snacks.',
              location: 'Kitchen table',
              type: 'StrategyNight',
              reach: 'FriendsOfFriends',
              status: 'Cancelled',
              cancelReason: 'Snowed in',
              cancelledAt: at,
              schedulingMode: 'Fixed',
              isDirty: 0,
              isLocalOnly: 0,
              generation: 4,
              createdAt: at,
              updatedAt: at,
            ),
          )
          ..insertAll(oldDb.eventAccess, const [
            v14.EventAccessData(
              userId: 'user_v14_1',
              eventId: 'e_v14_1',
              source: 'attending',
            ),
            v14.EventAccessData(
              userId: 'user_v14_1',
              eventId: 'e_v14_1',
              source: 'read',
            ),
          ]);
      },
      validateItems: (newDb) async {
        expect(await newDb.select(newDb.events).get(), const [
          v15.EventsData(
            id: 'e_v14_1',
            title: 'Game night',
            createdById: 'user_v14_1',
            householdId: 'hh_v14_1',
            description: 'Bring snacks.',
            location: 'Kitchen table',
            type: 'StrategyNight',
            reach: 'FriendsOfFriends',
            status: 'Cancelled',
            cancelReason: 'Snowed in',
            cancelledAt: at,
            schedulingMode: 'Fixed',
            isDirty: 0,
            isLocalOnly: 0,
            generation: 4,
            createdAt: at,
            updatedAt: at,
          ),
        ]);
        expect(
          await (newDb.select(
            newDb.eventAccess,
          )..orderBy([(t) => OrderingTerm.asc(t.source)])).get(),
          const [
            v15.EventAccessData(
              userId: 'user_v14_1',
              eventId: 'e_v14_1',
              source: 'attending',
            ),
            v15.EventAccessData(
              userId: 'user_v14_1',
              eventId: 'e_v14_1',
              source: 'read',
            ),
          ],
        );
      },
    );
  });

  // Data-integrity coverage for v15 → v16 (#708): the step adds a nullable
  // `platform_games.platform_type`, the platform's type. A platform row cached
  // before it must come through with every other column unchanged and read
  // the new one as null, which the screen reads as not known.
  test(
    'v15 → v16 adds platform_games.platform_type, rows keep their data',
    () async {
      const at = '2024-01-15T10:30:00.000Z';
      const cachedAt = '2024-02-01T08:00:00.000Z';

      await verifier.testWithDataIntegrity(
        oldVersion: 15,
        newVersion: 16,
        createOld: v15.DatabaseAtV15.new,
        createNew: v16.DatabaseAtV16.new,
        openTestedDatabase: ServerDatabase.new,
        createItems: (batch, oldDb) {
          batch.insert(
            oldDb.platformGames,
            const v15.PlatformGamesData(
              id: 'pg_v15_1',
              gameId: 'g_v15_1',
              platformId: 'plat_tabletop',
              platformName: 'Tabletop',
              minPlayers: 2,
              maxPlayers: 4,
              minPlayTime: 45,
              maxPlayTime: 90,
              image: 'https://example.test/pg.png',
              thumbnail: 'https://example.test/pg_t.png',
              supportsSolo: 1,
              supportsLocal: 1,
              supportsOnline: 0,
              hasAsyncPlay: 0,
              hasRealtime: 0,
              hasTutorial: 1,
              createdAt: at,
              updatedAt: at,
              fullRecordCachedAt: cachedAt,
            ),
          );
        },
        validateItems: (newDb) async {
          expect(await newDb.select(newDb.platformGames).get(), const [
            v16.PlatformGamesData(
              id: 'pg_v15_1',
              gameId: 'g_v15_1',
              platformId: 'plat_tabletop',
              platformName: 'Tabletop',
              minPlayers: 2,
              maxPlayers: 4,
              minPlayTime: 45,
              maxPlayTime: 90,
              image: 'https://example.test/pg.png',
              thumbnail: 'https://example.test/pg_t.png',
              supportsSolo: 1,
              supportsLocal: 1,
              supportsOnline: 0,
              hasAsyncPlay: 0,
              hasRealtime: 0,
              hasTutorial: 1,
              createdAt: at,
              updatedAt: at,
              fullRecordCachedAt: cachedAt,
            ),
          ]);
        },
      );
    },
  );

  // Data-integrity coverage for v16 → v17 (#567): the step adds
  // `event_access.roster_shown`, false until a detail read shows the user a
  // roster. Rows cached before it must come through unchanged and read false.
  test('v16 to v17 adds roster_shown, false on every existing row', () async {
    await verifier.testWithDataIntegrity(
      oldVersion: 16,
      newVersion: 17,
      createOld: v16.DatabaseAtV16.new,
      createNew: v17.DatabaseAtV17.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch
          ..insert(
            oldDb.events,
            const v16.EventsData(
              id: 'e_v16_1',
              title: 'Game night',
              createdById: 'user_v16_1',
              householdId: 'hh_v16_1',
              type: 'StrategyNight',
              reach: 'FriendsOfFriends',
              status: 'Ongoing',
              schedulingMode: 'Fixed',
              isDirty: 0,
              isLocalOnly: 0,
              generation: 4,
              createdAt: '2024-01-15T10:30:00.000Z',
              updatedAt: '2024-01-15T10:30:00.000Z',
            ),
          )
          ..insertAll(oldDb.eventAccess, const [
            v16.EventAccessData(
              userId: 'user_v16_1',
              eventId: 'e_v16_1',
              source: 'attending',
              attendeeId: 'att_v16_1',
              attendanceStatus: 'Attending',
              attendanceRole: 'Participant',
              rsvpDate: '2024-01-16T10:30:00.000Z',
            ),
            v16.EventAccessData(
              userId: 'user_v16_1',
              eventId: 'e_v16_1',
              source: 'read',
            ),
          ]);
      },
      validateItems: (newDb) async {
        expect(
          await (newDb.select(
            newDb.eventAccess,
          )..orderBy([(t) => OrderingTerm.asc(t.source)])).get(),
          const [
            v17.EventAccessData(
              userId: 'user_v16_1',
              eventId: 'e_v16_1',
              source: 'attending',
              attendeeId: 'att_v16_1',
              attendanceStatus: 'Attending',
              attendanceRole: 'Participant',
              rsvpDate: '2024-01-16T10:30:00.000Z',
              rosterShown: 0,
            ),
            v17.EventAccessData(
              userId: 'user_v16_1',
              eventId: 'e_v16_1',
              source: 'read',
              rosterShown: 0,
            ),
          ],
        );
      },
    );
  });

  // Data-integrity coverage for v17 → v18 (#711): the step adds
  // `games.base_games_json`, `[]` until a read writes a game's links. A game
  // cached before it must come through unchanged and read as having none.
  test('v17 to v18 adds base_games_json, [] on every existing game', () async {
    await verifier.testWithDataIntegrity(
      oldVersion: 17,
      newVersion: 18,
      createOld: v17.DatabaseAtV17.new,
      createNew: v18.DatabaseAtV18.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch.insert(
          oldDb.games,
          const v17.GamesData(
            id: 'g_v17_1',
            title: 'Brass: Birmingham',
            subtitle: 'Deluxe',
            description: 'An economic game',
            minPlayers: 2,
            maxPlayers: 4,
            contentType: 'Expansion',
            totalPlayCount: 7,
            ownedByCount: 3,
            categoriesJson: '["Economic"]',
            mechanicsJson: '[]',
            designersJson: '[]',
            publishersJson: '[]',
            tagsJson: '["Heavy"]',
            reach: 'Public',
            createdAt: '2024-01-15T10:30:00.000Z',
            updatedAt: '2024-01-15T10:30:00.000Z',
            fullRecordCachedAt: '2024-01-16T10:30:00.000Z',
          ),
        );
      },
      validateItems: (newDb) async {
        expect(await newDb.select(newDb.games).get(), const [
          v18.GamesData(
            id: 'g_v17_1',
            title: 'Brass: Birmingham',
            subtitle: 'Deluxe',
            description: 'An economic game',
            minPlayers: 2,
            maxPlayers: 4,
            contentType: 'Expansion',
            totalPlayCount: 7,
            ownedByCount: 3,
            categoriesJson: '["Economic"]',
            mechanicsJson: '[]',
            designersJson: '[]',
            publishersJson: '[]',
            tagsJson: '["Heavy"]',
            baseGamesJson: '[]',
            reach: 'Public',
            createdAt: '2024-01-15T10:30:00.000Z',
            updatedAt: '2024-01-15T10:30:00.000Z',
            fullRecordCachedAt: '2024-01-16T10:30:00.000Z',
          ),
        ]);
      },
    );
  });

  // Data-integrity coverage for v18 → v19 (#1009): the step adds the event
  // policy's three allowed lists, null until a read carries them, its
  // `occurrence_override_scope`, 'Any' until a read writes the event's own,
  // and `occurrence_policies_read`, false until a detail read carries the
  // dates' rules, and creates `event_occurrence_policies` empty. A policy
  // cached before it must come through unchanged.
  test(
    'v18 to v19 keeps each policy, with no lists or date rules read and '
    'scope Any',
    () async {
      await verifier.testWithDataIntegrity(
        oldVersion: 18,
        newVersion: 19,
        createOld: v18.DatabaseAtV18.new,
        createNew: v19.DatabaseAtV19.new,
        openTestedDatabase: ServerDatabase.new,
        createItems: (batch, oldDb) {
          batch
            ..insert(
              oldDb.events,
              const v18.EventsData(
                id: 'e_v18_1',
                title: 'Game night',
                createdById: 'user_v18_1',
                householdId: 'hh_v18_1',
                type: 'StrategyNight',
                reach: 'FriendsOfFriends',
                status: 'Ongoing',
                schedulingMode: 'Fixed',
                isDirty: 0,
                isLocalOnly: 0,
                generation: 4,
                createdAt: '2024-01-15T10:30:00.000Z',
                updatedAt: '2024-01-15T10:30:00.000Z',
              ),
            )
            ..insert(
              oldDb.eventPolicies,
              const v18.EventPoliciesData(
                id: 'pol_v18_1',
                eventId: 'e_v18_1',
                allowMemberInvites: 1,
                allowGuestInvites: 0,
                maxAttendees: 8,
                restrictToGameCategories: 1,
                requireHostApprovalToJoin: 0,
                allowSpectators: 1,
                maxTotalParticipants: 10,
                strictCapacity: 1,
                gameAdditionMode: 'RequiresVote',
                restrictToAttendeePool: 0,
                fillerMaxPlayTime: 30,
                voteThresholdType: 'FixedCount',
                voteThresholdValue: 60,
                voteQuorumType: 'PercentOfAttendees',
                voteQuorumValue: 3,
                voteEligibility: 'ConfirmedOnly',
                interestedWeight: 'AsAbstain',
                votingWindowHours: 48,
                createdAt: '2024-01-15T10:30:00.000Z',
                updatedAt: '2024-01-16T10:30:00.000Z',
              ),
            );
        },
        validateItems: (newDb) async {
          expect(await newDb.select(newDb.eventPolicies).get(), const [
            v19.EventPoliciesData(
              id: 'pol_v18_1',
              eventId: 'e_v18_1',
              allowMemberInvites: 1,
              allowGuestInvites: 0,
              maxAttendees: 8,
              restrictToGameCategories: 1,
              requireHostApprovalToJoin: 0,
              allowSpectators: 1,
              maxTotalParticipants: 10,
              strictCapacity: 1,
              gameAdditionMode: 'RequiresVote',
              restrictToAttendeePool: 0,
              fillerMaxPlayTime: 30,
              voteThresholdType: 'FixedCount',
              voteThresholdValue: 60,
              voteQuorumType: 'PercentOfAttendees',
              voteQuorumValue: 3,
              voteEligibility: 'ConfirmedOnly',
              interestedWeight: 'AsAbstain',
              votingWindowHours: 48,
              occurrenceOverrideScope: 'Any',
              occurrencePoliciesRead: 0,
              createdAt: '2024-01-15T10:30:00.000Z',
              updatedAt: '2024-01-16T10:30:00.000Z',
            ),
          ]);
          expect(
            await newDb.select(newDb.eventOccurrencePolicies).get(),
            isEmpty,
          );
        },
      );
    },
  );

  // Data-integrity coverage for v19 → v20 (#693, #771): the step only creates
  // `collection_moves` and `collection_refresh_markers`. A collection row
  // cached before it, seeded on its game and platform game, must come through
  // unchanged, and both new tables start empty because no earlier version
  // recorded a move or a refresh.
  test('v19 to v20 creates collection_moves and collection_refresh_markers '
      'empty and keeps game_collections rows', () async {
    const at = '2024-01-15T10:30:00.000Z';

    await verifier.testWithDataIntegrity(
      oldVersion: 19,
      newVersion: 20,
      createOld: v19.DatabaseAtV19.new,
      createNew: v20.DatabaseAtV20.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch
          ..insert(
            oldDb.games,
            const v19.GamesData(
              id: 'g_v19_1',
              title: 'Brass: Birmingham',
              contentType: 'BaseGame',
              totalPlayCount: 0,
              ownedByCount: 1,
              categoriesJson: '[]',
              mechanicsJson: '[]',
              designersJson: '[]',
              publishersJson: '[]',
              tagsJson: '[]',
              baseGamesJson: '[]',
              reach: 'Public',
              createdAt: at,
              updatedAt: at,
            ),
          )
          ..insert(
            oldDb.platformGames,
            const v19.PlatformGamesData(
              id: 'pg_v19_1',
              gameId: 'g_v19_1',
              platformId: 'plat_tabletop',
              platformName: 'Tabletop',
              supportsSolo: 1,
              supportsLocal: 1,
              supportsOnline: 0,
              hasAsyncPlay: 0,
              hasRealtime: 0,
              hasTutorial: 0,
              createdAt: at,
              updatedAt: at,
            ),
          )
          ..insert(
            oldDb.gameCollections,
            const v19.GameCollectionsData(
              id: 'gc_v19_1',
              userId: 'user_v19_1',
              platformGameId: 'pg_v19_1',
              medium: 'Physical',
              quantity: 2,
              isDirty: 1,
              isLocalOnly: 1,
              createdAt: at,
              updatedAt: at,
            ),
          );
      },
      validateItems: (newDb) async {
        expect(await newDb.select(newDb.gameCollections).get(), const [
          v20.GameCollectionsData(
            id: 'gc_v19_1',
            userId: 'user_v19_1',
            platformGameId: 'pg_v19_1',
            medium: 'Physical',
            quantity: 2,
            isDirty: 1,
            isLocalOnly: 1,
            createdAt: at,
            updatedAt: at,
          ),
        ]);
        expect(await newDb.select(newDb.collectionMoves).get(), isEmpty);
        // With a user's rows cached, so a step that backfilled a marker for
        // each of them would show here.
        expect(
          await newDb.select(newDb.collectionRefreshMarkers).get(),
          isEmpty,
        );
      },
    );
  });

  // Data-integrity coverage for v20 → v21 (#1134): the step creates
  // `collection_copies`, empty, and drops `game_collections.release_id`, which
  // named an entry's edition until each copy had its own. Every other column
  // of an entry must come through as it was, its quantity included: an entry
  // whose copies no read has brought yet is a valid row.
  test('v20 to v21 keeps every entry, its quantity and its other columns, and '
      'drops release_id', () async {
    const at = '2024-01-15T10:30:00.000Z';
    const later = '2024-02-15T10:30:00.000Z';

    await verifier.testWithDataIntegrity(
      oldVersion: 20,
      newVersion: 21,
      createOld: v20.DatabaseAtV20.new,
      createNew: v21.DatabaseAtV21.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch
          ..insert(oldDb.games, _v20Game)
          ..insert(oldDb.platformGames, _v20PlatformGame)
          ..insertAll(oldDb.gameCollections, const [
            // Every column set, so one the step disturbed would show.
            v20.GameCollectionsData(
              id: 'gc_v20_live',
              userId: 'user_v20_1',
              platformGameId: 'pg_v20_1',
              medium: 'Physical',
              releaseId: 'rel_v20_1',
              quantity: 2,
              rating: 8,
              playCount: 5,
              playAgain: 1,
              favorite: 0,
              comment: 'Lent out',
              lastPlayed: later,
              lastUpdated: later,
              isDirty: 1,
              isLocalOnly: 0,
              createdAt: at,
              updatedAt: later,
            ),
            // A tombstone, and an entry with no release.
            v20.GameCollectionsData(
              id: 'gc_v20_removed',
              userId: 'user_v20_1',
              platformGameId: 'pg_v20_1',
              medium: 'Physical',
              releaseId: 'rel_v20_2',
              quantity: 3,
              isDirty: 1,
              isLocalOnly: 0,
              deletedAt: later,
              createdAt: at,
              updatedAt: later,
            ),
            v20.GameCollectionsData(
              id: 'gc_v20_digital',
              userId: 'user_v20_2',
              platformGameId: 'pg_v20_1',
              medium: 'Digital',
              quantity: 1,
              isDirty: 0,
              isLocalOnly: 1,
              createdAt: at,
              updatedAt: at,
            ),
          ]);
      },
      validateItems: (newDb) async {
        expect(await newDb.select(newDb.gameCollections).get(), const [
          v21.GameCollectionsData(
            id: 'gc_v20_live',
            userId: 'user_v20_1',
            platformGameId: 'pg_v20_1',
            medium: 'Physical',
            quantity: 2,
            rating: 8,
            playCount: 5,
            playAgain: 1,
            favorite: 0,
            comment: 'Lent out',
            lastPlayed: later,
            lastUpdated: later,
            isDirty: 1,
            isLocalOnly: 0,
            createdAt: at,
            updatedAt: later,
          ),
          v21.GameCollectionsData(
            id: 'gc_v20_removed',
            userId: 'user_v20_1',
            platformGameId: 'pg_v20_1',
            medium: 'Physical',
            quantity: 3,
            isDirty: 1,
            isLocalOnly: 0,
            deletedAt: later,
            createdAt: at,
            updatedAt: later,
          ),
          v21.GameCollectionsData(
            id: 'gc_v20_digital',
            userId: 'user_v20_2',
            platformGameId: 'pg_v20_1',
            medium: 'Digital',
            quantity: 1,
            isDirty: 0,
            isLocalOnly: 1,
            createdAt: at,
            updatedAt: at,
          ),
        ]);
        // Nothing earlier recorded a copy, and nothing is made up.
        expect(await newDb.select(newDb.collectionCopies).get(), isEmpty);
        final columns = await newDb
            .customSelect(
              "SELECT name FROM pragma_table_info('game_collections')",
            )
            .get();
        expect(
          columns.map((row) => row.read<String>('name')),
          isNot(contains('release_id')),
        );
      },
    );
  });

  // Data-integrity coverage for v21 → v22 (#1098): the step renames
  // `household_members.show_all_games` to `collection_sharing`. Each member's
  // value must come through as it was, and a row written without the column
  // still reads true, as the column's default says.
  test('v21 to v22 renames show_all_games to collection_sharing and keeps '
      "each member's value", () async {
    const at = '2024-01-15T10:30:00.000Z';

    await verifier.testWithDataIntegrity(
      oldVersion: 21,
      newVersion: 22,
      createOld: v21.DatabaseAtV21.new,
      createNew: v22.DatabaseAtV22.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch
          ..insert(
            oldDb.households,
            const v21.HouseholdsData(
              id: 'hh_v21_1',
              name: 'Game Night HQ',
              isDirty: 0,
              isLocalOnly: 0,
              createdAt: at,
              updatedAt: at,
            ),
          )
          ..insertAll(oldDb.householdMembers, const [
            v21.HouseholdMembersData(
              id: 'hm_v21_off',
              userId: 'user_v21_1',
              householdId: 'hh_v21_1',
              showAllGames: 0,
              roleName: 'HouseholdOwner',
              username: 'ada',
              displayName: 'Ada',
              createdAt: at,
              updatedAt: at,
            ),
            v21.HouseholdMembersData(
              id: 'hm_v21_on',
              userId: 'user_v21_2',
              householdId: 'hh_v21_1',
              showAllGames: 1,
              roleName: 'HouseholdMember',
              createdAt: at,
              updatedAt: at,
            ),
          ]);
      },
      validateItems: (newDb) async {
        final members = await newDb.select(newDb.householdMembers).get();
        expect(members, const [
          v22.HouseholdMembersData(
            id: 'hm_v21_off',
            userId: 'user_v21_1',
            householdId: 'hh_v21_1',
            collectionSharing: 0,
            roleName: 'HouseholdOwner',
            username: 'ada',
            displayName: 'Ada',
            createdAt: at,
            updatedAt: at,
          ),
          v22.HouseholdMembersData(
            id: 'hm_v21_on',
            userId: 'user_v21_2',
            householdId: 'hh_v21_1',
            collectionSharing: 1,
            roleName: 'HouseholdMember',
            createdAt: at,
            updatedAt: at,
          ),
        ]);

        final columns = await newDb
            .customSelect(
              "SELECT name FROM pragma_table_info('household_members')",
            )
            .get();
        expect(
          columns.map((row) => row.read<String>('name')),
          isNot(contains('show_all_games')),
        );

        // A row written without the column still reads true.
        await newDb.customStatement(
          'INSERT INTO household_members '
          '(id, user_id, household_id, created_at, updated_at) '
          "VALUES ('hm_v22_new', 'user_v22_1', 'hh_v21_1', '$at', '$at')",
        );
        final inserted = await newDb
            .customSelect(
              'SELECT collection_sharing FROM household_members '
              "WHERE id = 'hm_v22_new'",
            )
            .getSingle();
        expect(inserted.read<int>('collection_sharing'), 1);
      },
    );
  });

  // Data-integrity coverage for v22 → v23 (#492): the step only creates the
  // three game pool tables. A household and its members cached before it must
  // come through unchanged, and the new tables start empty because no earlier
  // version read a game pool.
  test('v22 to v23 creates the three tables empty and keeps household_members '
      'rows', () async {
    const at = '2024-01-15T10:30:00.000Z';

    await verifier.testWithDataIntegrity(
      oldVersion: 22,
      newVersion: 23,
      createOld: v22.DatabaseAtV22.new,
      createNew: v23.DatabaseAtV23.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch
          ..insert(
            oldDb.households,
            const v22.HouseholdsData(
              id: 'hh_v22_1',
              name: 'Game Night HQ',
              isDirty: 0,
              isLocalOnly: 0,
              createdAt: at,
              updatedAt: at,
            ),
          )
          ..insertAll(oldDb.householdMembers, const [
            v22.HouseholdMembersData(
              id: 'hm_v22_off',
              userId: 'user_v22_1',
              householdId: 'hh_v22_1',
              collectionSharing: 0,
              roleName: 'HouseholdOwner',
              username: 'ada',
              displayName: 'Ada',
              avatarUrl: 'https://img.example/ada.png',
              createdAt: at,
              updatedAt: at,
            ),
            v22.HouseholdMembersData(
              id: 'hm_v22_on',
              userId: 'user_v22_2',
              householdId: 'hh_v22_1',
              collectionSharing: 1,
              roleName: 'HouseholdMember',
              createdAt: at,
              updatedAt: at,
            ),
          ]);
      },
      validateItems: (newDb) async {
        expect(await newDb.select(newDb.households).get(), const [
          v23.HouseholdsData(
            id: 'hh_v22_1',
            name: 'Game Night HQ',
            isDirty: 0,
            isLocalOnly: 0,
            createdAt: at,
            updatedAt: at,
          ),
        ]);
        expect(await newDb.select(newDb.householdMembers).get(), const [
          v23.HouseholdMembersData(
            id: 'hm_v22_off',
            userId: 'user_v22_1',
            householdId: 'hh_v22_1',
            collectionSharing: 0,
            roleName: 'HouseholdOwner',
            username: 'ada',
            displayName: 'Ada',
            avatarUrl: 'https://img.example/ada.png',
            createdAt: at,
            updatedAt: at,
          ),
          v23.HouseholdMembersData(
            id: 'hm_v22_on',
            userId: 'user_v22_2',
            householdId: 'hh_v22_1',
            collectionSharing: 1,
            roleName: 'HouseholdMember',
            createdAt: at,
            updatedAt: at,
          ),
        ]);
        // With a household and its members cached, so a step that made up a
        // game pool for any of them would show here.
        expect(await newDb.select(newDb.householdGamePoolReads).get(), isEmpty);
        expect(await newDb.select(newDb.householdGamePoolGames).get(), isEmpty);
        expect(
          await newDb.select(newDb.householdGamePoolOwners).get(),
          isEmpty,
        );
      },
    );
  });

  // Data-integrity coverage for v24 → v25 (#548): the step adds the nullable
  // `game_collections.server_copy`. Every entry cached before it, dirty and
  // tombstoned ones included, comes through as it was with its copies, and
  // none holds a server copy: nothing earlier recorded one, so none is made up.
  test('v24 to v25 keeps each collection entry and its copies, with no server '
      'copy recorded', () async {
    const at = '2024-01-15T10:30:00.000Z';
    const later = '2024-02-15T10:30:00.000Z';

    await verifier.testWithDataIntegrity(
      oldVersion: 24,
      newVersion: 25,
      createOld: v24.DatabaseAtV24.new,
      createNew: v25.DatabaseAtV25.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch
          ..insert(oldDb.games, _v24Game)
          ..insert(oldDb.platformGames, _v24PlatformGame)
          ..insertAll(oldDb.gameCollections, const [
            // Every column set, so one the step disturbed would show.
            v24.GameCollectionsData(
              id: 'gc_v24_dirty',
              userId: 'user_v24_1',
              platformGameId: 'pg_v24_1',
              medium: 'Physical',
              quantity: 2,
              rating: 8,
              playCount: 5,
              playAgain: 1,
              favorite: 0,
              comment: 'Lent out',
              lastPlayed: later,
              lastUpdated: later,
              isDirty: 1,
              isLocalOnly: 0,
              createdAt: at,
              updatedAt: later,
            ),
            // A tombstone awaiting its purge.
            v24.GameCollectionsData(
              id: 'gc_v24_removed',
              userId: 'user_v24_1',
              platformGameId: 'pg_v24_1',
              medium: 'Physical',
              quantity: 3,
              isDirty: 1,
              isLocalOnly: 0,
              deletedAt: later,
              createdAt: at,
              updatedAt: later,
            ),
            // One the server has never seen, and one it holds unchanged.
            v24.GameCollectionsData(
              id: 'gc_v24_local',
              userId: 'user_v24_2',
              platformGameId: 'pg_v24_1',
              medium: 'Digital',
              quantity: 1,
              isDirty: 0,
              isLocalOnly: 1,
              createdAt: at,
              updatedAt: at,
            ),
            v24.GameCollectionsData(
              id: 'gc_v24_clean',
              userId: 'user_v24_2',
              platformGameId: 'pg_v24_1',
              medium: 'Physical',
              quantity: 1,
              isDirty: 0,
              isLocalOnly: 0,
              createdAt: at,
              updatedAt: at,
            ),
          ])
          ..insertAll(oldDb.collectionCopies, const [
            v24.CollectionCopiesData(
              id: 'copy_v24_1',
              entryId: 'gc_v24_dirty',
              condition: 'Good',
              note: 'Sleeved',
              isLocalOnly: 0,
              createdAt: at,
            ),
            v24.CollectionCopiesData(
              id: 'copy_v24_2',
              entryId: 'gc_v24_dirty',
              isLocalOnly: 1,
            ),
            v24.CollectionCopiesData(
              id: 'copy_v24_3',
              entryId: 'gc_v24_removed',
              removedAt: later,
              isLocalOnly: 0,
            ),
          ]);
      },
      validateItems: (newDb) async {
        expect(await newDb.select(newDb.gameCollections).get(), const [
          v25.GameCollectionsData(
            id: 'gc_v24_dirty',
            userId: 'user_v24_1',
            platformGameId: 'pg_v24_1',
            medium: 'Physical',
            quantity: 2,
            rating: 8,
            playCount: 5,
            playAgain: 1,
            favorite: 0,
            comment: 'Lent out',
            lastPlayed: later,
            lastUpdated: later,
            isDirty: 1,
            isLocalOnly: 0,
            createdAt: at,
            updatedAt: later,
          ),
          v25.GameCollectionsData(
            id: 'gc_v24_removed',
            userId: 'user_v24_1',
            platformGameId: 'pg_v24_1',
            medium: 'Physical',
            quantity: 3,
            isDirty: 1,
            isLocalOnly: 0,
            deletedAt: later,
            createdAt: at,
            updatedAt: later,
          ),
          v25.GameCollectionsData(
            id: 'gc_v24_local',
            userId: 'user_v24_2',
            platformGameId: 'pg_v24_1',
            medium: 'Digital',
            quantity: 1,
            isDirty: 0,
            isLocalOnly: 1,
            createdAt: at,
            updatedAt: at,
          ),
          v25.GameCollectionsData(
            id: 'gc_v24_clean',
            userId: 'user_v24_2',
            platformGameId: 'pg_v24_1',
            medium: 'Physical',
            quantity: 1,
            isDirty: 0,
            isLocalOnly: 0,
            createdAt: at,
            updatedAt: at,
          ),
        ]);
        expect(await newDb.select(newDb.collectionCopies).get(), const [
          v25.CollectionCopiesData(
            id: 'copy_v24_1',
            entryId: 'gc_v24_dirty',
            condition: 'Good',
            note: 'Sleeved',
            isLocalOnly: 0,
            createdAt: at,
          ),
          v25.CollectionCopiesData(
            id: 'copy_v24_2',
            entryId: 'gc_v24_dirty',
            isLocalOnly: 1,
          ),
          v25.CollectionCopiesData(
            id: 'copy_v24_3',
            entryId: 'gc_v24_removed',
            removedAt: later,
            isLocalOnly: 0,
          ),
        ]);
        // The column is there, and every entry reads it as null.
        final copies = await newDb
            .customSelect('SELECT id, server_copy FROM game_collections')
            .get();
        expect(copies, hasLength(4));
        expect(copies.map((row) => row.read<String?>('server_copy')), [
          null,
          null,
          null,
          null,
        ]);
      },
    );
  });

  // Data-integrity coverage for v25 → v26 (#123): the step adds five nullable
  // `households` columns, the household's reach, its game pool reach and its
  // language. A household cached before it comes through as it was, its
  // policy kept, and reads with an unknown reach and game pool reach and no
  // language until a server read writes them.
  test('v25 to v26 keeps each household, with unknown reach and no '
      'language', () async {
    const at = '2024-01-15T10:30:00.000Z';
    const userId = 'user_v25_1';
    void createItems(Batch batch, v25.DatabaseAtV25 oldDb) {
      batch
        ..insert(
          oldDb.households,
          const v25.HouseholdsData(
            id: 'hh_v25_1',
            name: 'Game Night HQ',
            description: 'Where we play',
            memberInvitePolicy: 'NeedsApproval',
            isDirty: 0,
            isLocalOnly: 0,
            createdAt: at,
            updatedAt: at,
          ),
        )
        ..insert(
          oldDb.householdMembers,
          const v25.HouseholdMembersData(
            id: 'hm_v25_1',
            userId: userId,
            householdId: 'hh_v25_1',
            collectionSharing: 1,
            roleName: 'HouseholdOwner',
            createdAt: at,
            updatedAt: at,
          ),
        );
    }

    await verifier.testWithDataIntegrity(
      oldVersion: 25,
      newVersion: 26,
      createOld: v25.DatabaseAtV25.new,
      createNew: v26.DatabaseAtV26.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: createItems,
      validateItems: (newDb) async {
        expect(await newDb.select(newDb.households).get(), const [
          v26.HouseholdsData(
            id: 'hh_v25_1',
            name: 'Game Night HQ',
            description: 'Where we play',
            memberInvitePolicy: 'NeedsApproval',
            isDirty: 0,
            isLocalOnly: 0,
            createdAt: at,
            updatedAt: at,
          ),
        ]);
      },
    );

    // The same household as the app reads it, from a database the app
    // upgraded on open.
    final schema = await verifier.schemaAt(25);
    final oldDb = v25.DatabaseAtV25(schema.newConnection());
    await oldDb.batch((batch) => createItems(batch, oldDb));
    await oldDb.close();

    final db = ServerDatabase(schema.newConnection());
    addTearDown(db.close);
    final clock = FixedClockService(DateTime.utc(2026, 12, 8));
    final repo = HouseholdRepositoryImpl(
      db: db,
      currentUserId: () => userId,
      syncQueue: SyncQueueRepositoryImpl(db, clock, userId: userId),
      clock: clock,
    );

    final read = await repo.getHousehold('hh_v25_1');
    expect(read, isNotNull);
    expect(read!.name, 'Game Night HQ');
    expect(read.settings?.memberInvitePolicy, MemberInvitePolicy.needsApproval);
    expect(read.reach, Reach.unknown);
    expect(read.languageTagId, isNull);
    expect(read.language, isNull);
    expect(read.settings?.gamePoolReach, Reach.unknown);
  });

  // The upgraded database as the app opens it: foreign keys are on after the
  // step, so deleting a household cached before the tables existed has to
  // take every game pool stored for it since, owners included.
  test('deleting a household deletes its game pools in a database upgraded '
      'from v22', () async {
    final schema = await verifier.schemaAt(22);
    const at = '2024-01-15T10:30:00.000Z';
    final oldDb = v22.DatabaseAtV22(schema.newConnection());
    for (final id in ['hh_v22_1', 'hh_v22_2']) {
      await oldDb
          .into(oldDb.households)
          .insert(
            v22.HouseholdsData(
              id: id,
              name: 'Household $id',
              isDirty: 0,
              isLocalOnly: 0,
              createdAt: at,
              updatedAt: at,
            ),
          );
    }
    await oldDb.close();

    final db = ServerDatabase(schema.newConnection());
    addTearDown(db.close);
    final readAt = DateTime.utc(2026, 12, 2);
    for (final householdId in ['hh_v22_1', 'hh_v22_2']) {
      await db
          .into(db.householdGamePoolReadsTable)
          .insert(
            HouseholdGamePoolReadsTableCompanion.insert(
              userId: 'user_v22_1',
              householdId: householdId,
              readAt: readAt,
            ),
          );
      await db
          .into(db.householdGamePoolGamesTable)
          .insert(
            HouseholdGamePoolGamesTableCompanion.insert(
              userId: 'user_v22_1',
              householdId: householdId,
              gameId: 'g_1',
              title: 'Brass',
              position: 0,
            ),
          );
      await db
          .into(db.householdGamePoolOwnersTable)
          .insert(
            HouseholdGamePoolOwnersTableCompanion.insert(
              userId: 'user_v22_1',
              householdId: householdId,
              gameId: 'g_1',
              collectionEntryId: 'ce_$householdId',
              memberId: 'hm_1',
              ownerUserId: 'user_v22_2',
              platformId: 'plat_tabletop',
              platformName: 'Tabletop',
              position: 0,
            ),
          );
    }

    await (db.delete(
      db.householdsTable,
    )..where((t) => t.id.equals('hh_v22_1'))).go();

    final reads = await db.select(db.householdGamePoolReadsTable).get();
    expect(reads.map((r) => r.householdId), ['hh_v22_2']);
    final games = await db.select(db.householdGamePoolGamesTable).get();
    expect(games.map((g) => g.householdId), ['hh_v22_2']);
    final owners = await db.select(db.householdGamePoolOwnersTable).get();
    expect(owners.map((o) => o.collectionEntryId), ['ce_hh_v22_2']);
  });

  // Data-integrity coverage for v23 → v24 (#493): the step adds two nullable
  // columns to `household_members` and creates `household_excluded_games`.
  // Every member comes through with both null, as no sharing change waits and
  // no excluded games were read before the step, and the new table starts
  // empty.
  test('v23 to v24 adds the member columns null and household_excluded_games '
      'empty', () async {
    const at = '2024-01-15T10:30:00.000Z';

    await verifier.testWithDataIntegrity(
      oldVersion: 23,
      newVersion: 24,
      createOld: v23.DatabaseAtV23.new,
      createNew: v24.DatabaseAtV24.new,
      openTestedDatabase: ServerDatabase.new,
      createItems: (batch, oldDb) {
        batch
          ..insert(
            oldDb.households,
            const v23.HouseholdsData(
              id: 'hh_v23_1',
              name: 'Game Night HQ',
              isDirty: 0,
              isLocalOnly: 0,
              createdAt: at,
              updatedAt: at,
            ),
          )
          ..insertAll(oldDb.householdMembers, const [
            v23.HouseholdMembersData(
              id: 'hm_v23_off',
              userId: 'user_v23_1',
              householdId: 'hh_v23_1',
              collectionSharing: 0,
              roleName: 'HouseholdOwner',
              username: 'ada',
              displayName: 'Ada',
              avatarUrl: 'https://img.example/ada.png',
              createdAt: at,
              updatedAt: at,
            ),
            v23.HouseholdMembersData(
              id: 'hm_v23_on',
              userId: 'user_v23_2',
              householdId: 'hh_v23_1',
              collectionSharing: 1,
              roleName: 'HouseholdMember',
              createdAt: at,
              updatedAt: at,
            ),
          ]);
      },
      validateItems: (newDb) async {
        // Neither new column is given, so both read null. No order is asked
        // of the read, so none is expected.
        expect(
          await newDb.select(newDb.householdMembers).get(),
          unorderedEquals(const [
            v24.HouseholdMembersData(
              id: 'hm_v23_off',
              userId: 'user_v23_1',
              householdId: 'hh_v23_1',
              collectionSharing: 0,
              roleName: 'HouseholdOwner',
              username: 'ada',
              displayName: 'Ada',
              avatarUrl: 'https://img.example/ada.png',
              createdAt: at,
              updatedAt: at,
            ),
            v24.HouseholdMembersData(
              id: 'hm_v23_on',
              userId: 'user_v23_2',
              householdId: 'hh_v23_1',
              collectionSharing: 1,
              roleName: 'HouseholdMember',
              createdAt: at,
              updatedAt: at,
            ),
          ]),
        );
        // With members cached, so a step that made up an excluded game for
        // either would show here.
        expect(await newDb.select(newDb.householdExcludedGames).get(), isEmpty);
      },
    );
  });

  // The upgraded database as the app opens it: foreign keys are on after the
  // step, so a member row cached before the table existed takes the excluded
  // games stored for it since when it is deleted, and moves them when its id
  // moves.
  test('deleting a member deletes their excluded games, and moving its id '
      'moves them, in a database upgraded from v23', () async {
    final schema = await verifier.schemaAt(23);
    const at = '2024-01-15T10:30:00.000Z';
    final oldDb = v23.DatabaseAtV23(schema.newConnection());
    await oldDb
        .into(oldDb.households)
        .insert(
          const v23.HouseholdsData(
            id: 'hh_v23_1',
            name: 'Game Night HQ',
            isDirty: 0,
            isLocalOnly: 0,
            createdAt: at,
            updatedAt: at,
          ),
        );
    for (final (id, userId) in [
      ('hm_v23_1', 'user_v23_1'),
      ('hm_v23_2', 'user_v23_2'),
    ]) {
      await oldDb
          .into(oldDb.householdMembers)
          .insert(
            v23.HouseholdMembersData(
              id: id,
              userId: userId,
              householdId: 'hh_v23_1',
              collectionSharing: 1,
              createdAt: at,
              updatedAt: at,
            ),
          );
    }
    await oldDb.close();

    final db = ServerDatabase(schema.newConnection());
    addTearDown(db.close);
    for (final (memberId, entryId) in [
      ('hm_v23_1', 'ce_1'),
      ('hm_v23_2', 'ce_2'),
    ]) {
      await db
          .into(db.householdExcludedGamesTable)
          .insert(
            HouseholdExcludedGamesTableCompanion.insert(
              memberId: memberId,
              householdId: 'hh_v23_1',
              collectionEntryId: entryId,
              gameId: 'g_1',
              title: 'Brass',
              platformGameId: 'pg_1',
              state: 'excluded',
            ),
          );
    }

    await (db.update(db.householdMembersTable)
          ..where((t) => t.id.equals('hm_v23_2')))
        .write(const HouseholdMembersTableCompanion(id: Value('hm_v23_2b')));
    await (db.delete(
      db.householdMembersTable,
    )..where((t) => t.id.equals('hm_v23_1'))).go();

    final left = await db.select(db.householdExcludedGamesTable).get();
    expect(left.map((row) => (row.memberId, row.collectionEntryId)), [
      ('hm_v23_2b', 'ce_2'),
    ]);
  });

  // The upgraded database as the app opens it: foreign keys are off during
  // the step and on again after it, so the cascade has to hold for a database
  // that held entries before the table existed.
  test('deleting an entry deletes its copies in a database upgraded from '
      'v20', () async {
    final schema = await verifier.schemaAt(20);
    const at = '2024-01-15T10:30:00.000Z';
    final oldDb = v20.DatabaseAtV20(schema.newConnection());
    await oldDb.into(oldDb.games).insert(_v20Game);
    await oldDb.into(oldDb.platformGames).insert(_v20PlatformGame);
    for (final (id, medium) in [
      ('gc_v20_1', 'Physical'),
      ('gc_v20_2', 'Digital'),
    ]) {
      await oldDb
          .into(oldDb.gameCollections)
          .insert(
            v20.GameCollectionsData(
              id: id,
              userId: 'user_v20_1',
              platformGameId: 'pg_v20_1',
              medium: medium,
              releaseId: 'rel_v20_1',
              quantity: 2,
              isDirty: 0,
              isLocalOnly: 0,
              createdAt: at,
              updatedAt: at,
            ),
          );
    }
    await oldDb.close();

    final db = ServerDatabase(schema.newConnection());
    addTearDown(db.close);
    for (final entryId in ['gc_v20_1', 'gc_v20_2']) {
      await db
          .into(db.collectionCopiesTable)
          .insert(
            CollectionCopiesTableCompanion.insert(
              id: 'copy_of_$entryId',
              entryId: entryId,
            ),
          );
    }

    await (db.delete(
      db.gameCollectionsTable,
    )..where((t) => t.id.equals('gc_v20_1'))).go();

    final left = await db.select(db.collectionCopiesTable).get();
    expect(left.map((copy) => copy.id), ['copy_of_gc_v20_2']);
  });
}

const _v20Game = v20.GamesData(
  id: 'g_v20_1',
  title: 'Brass: Birmingham',
  contentType: 'BaseGame',
  totalPlayCount: 0,
  ownedByCount: 1,
  categoriesJson: '[]',
  mechanicsJson: '[]',
  designersJson: '[]',
  publishersJson: '[]',
  tagsJson: '[]',
  baseGamesJson: '[]',
  reach: 'Public',
  createdAt: '2024-01-15T10:30:00.000Z',
  updatedAt: '2024-01-15T10:30:00.000Z',
);

const _v20PlatformGame = v20.PlatformGamesData(
  id: 'pg_v20_1',
  gameId: 'g_v20_1',
  platformId: 'plat_tabletop',
  platformName: 'Tabletop',
  supportsSolo: 1,
  supportsLocal: 1,
  supportsOnline: 0,
  hasAsyncPlay: 0,
  hasRealtime: 0,
  hasTutorial: 0,
  createdAt: '2024-01-15T10:30:00.000Z',
  updatedAt: '2024-01-15T10:30:00.000Z',
);

const _v24Game = v24.GamesData(
  id: 'g_v24_1',
  title: 'Brass: Birmingham',
  contentType: 'BaseGame',
  totalPlayCount: 0,
  ownedByCount: 1,
  categoriesJson: '[]',
  mechanicsJson: '[]',
  designersJson: '[]',
  publishersJson: '[]',
  tagsJson: '[]',
  baseGamesJson: '[]',
  reach: 'Public',
  createdAt: '2024-01-15T10:30:00.000Z',
  updatedAt: '2024-01-15T10:30:00.000Z',
);

const _v24PlatformGame = v24.PlatformGamesData(
  id: 'pg_v24_1',
  gameId: 'g_v24_1',
  platformId: 'plat_tabletop',
  platformName: 'Tabletop',
  supportsSolo: 1,
  supportsLocal: 1,
  supportsOnline: 0,
  hasAsyncPlay: 0,
  hasRealtime: 0,
  hasTutorial: 0,
  createdAt: '2024-01-15T10:30:00.000Z',
  updatedAt: '2024-01-15T10:30:00.000Z',
);
