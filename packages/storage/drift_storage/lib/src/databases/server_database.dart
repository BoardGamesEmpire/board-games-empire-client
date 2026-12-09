import 'package:drift/drift.dart';
import 'package:drift_storage/src/databases/migration_policy.dart';
import 'package:drift_storage/src/tables/collection_copies_table.dart';
import 'package:drift_storage/src/tables/collection_moves_table.dart';
import 'package:drift_storage/src/tables/collection_refresh_markers_table.dart';
import 'package:drift_storage/src/tables/event_access_table.dart';
import 'package:drift_storage/src/tables/event_attendees_table.dart';
import 'package:drift_storage/src/tables/event_generation_table.dart';
import 'package:drift_storage/src/tables/event_moves_table.dart';
import 'package:drift_storage/src/tables/event_occurrence_policies_table.dart';
import 'package:drift_storage/src/tables/event_occurrences_table.dart';
import 'package:drift_storage/src/tables/event_policies_table.dart';
import 'package:drift_storage/src/tables/event_table.dart';
import 'package:drift_storage/src/tables/game_access_table.dart';
import 'package:drift_storage/src/tables/game_collection_table.dart';
import 'package:drift_storage/src/tables/game_table.dart';
import 'package:drift_storage/src/tables/household_excluded_games_table.dart';
import 'package:drift_storage/src/tables/household_game_pool_tables.dart';
import 'package:drift_storage/src/tables/household_members_table.dart';
import 'package:drift_storage/src/tables/household_moves_table.dart';
import 'package:drift_storage/src/tables/household_table.dart';
import 'package:drift_storage/src/tables/list_layouts_table.dart';
import 'package:drift_storage/src/tables/platform_game_access_table.dart';
import 'package:drift_storage/src/tables/platform_game_table.dart';
import 'package:drift_storage/src/tables/sync_queue_table.dart';
import 'package:drift_storage/src/tables/unsent_changes_users_table.dart';

part 'server_database.g.dart';

/// Per-server Drift database.
///
/// One instance per connected BGE server. The DB file lives at
/// `<AppSupport>/app_secure_storage/<serverId>/game_empire.db`
/// (relative path produced by `ServerConfig.databasePath`).
///
/// ## Intended lifecycle (Phase 2)
///
/// Opened lazily when the `ServerContext` activates, closed when it
/// transitions to `ServerContextState.monitoring`. The activate /
/// suspend hooks in `ServerContextImpl` currently carry
/// `TODO(phase2)` markers for the actual open/close wiring; today
/// the DB is constructed directly by whoever holds the reference
/// and stays open for the lifetime of that reference. Phase 2 will
/// move the construction and disposal under `ServerContext` so the
/// DB file is opened/closed in lockstep with the context's state
/// machine.
///
/// ## Schema
///
/// Tables: games, platform_games, game_collections, households,
/// household_members, household_moves, sync_queue, unsent_changes_users,
/// game_access, platform_game_access, events, event_occurrences,
/// event_attendees, event_policies, event_access, event_generation,
/// event_moves, list_layouts, event_occurrence_policies, collection_moves,
/// collection_refresh_markers, collection_copies, household_game_pool_reads,
/// household_game_pool_games, household_game_pool_owners,
/// household_excluded_games.
///
/// `game_collections` enforces uniqueness on
/// `(user_id, platform_game_id, medium) WHERE deleted_at IS NULL` via
/// a partial unique index — one live ownership row per triplet, with
/// tombstones (`deleted_at IS NOT NULL`) exempt from the constraint so
/// a user can resurrect a previously deleted entry.
///
/// ## Migrations
///
/// `schemaVersion` is **26**.
///
/// - **v1 → v2 (#39):** adds `households.is_dirty` and
///   `households.is_local_only`, the optimistic-write flags the household
///   create path needs. Both are additive `BOOLEAN NOT NULL DEFAULT 0`
///   columns, so the step is a pair of `addColumn` calls that back-fill
///   existing rows with `false` — no data transform, no table rebuild.
/// - **v2 → v3 (#147):** adds `sync_queue.user_id` (`TEXT NOT NULL`, no
///   default) so queue rows are attributed to the user who enqueued them,
///   and replaces the `(status, created_at)` index with
///   `(user_id, status, created_at)` — every hot query now leads with the
///   user filter. SQLite cannot `ALTER TABLE ... ADD COLUMN` a NOT NULL
///   column without a default, and the locked decision is to **drop**
///   legacy rows rather than backfill them (attributing them to whichever
///   session happens to run the migration would be wrong — the rows may
///   not be theirs), so the step drops and recreates the table: identical
///   outcome, honest mechanics. `sync_queue` has no foreign-key edges in
///   either direction, so rebuilding it needs no foreign-key handling.
/// - **v3 → v4 (#442):** adds `household_moves` (`local_id` primary key,
///   `server_id`), where the household reconcile records where an
///   optimistic household went, so every tab and a reload can follow it.
///   A new table with no foreign keys, created by one `createTable`.
/// - **v4 → v5 (#142):** adds `unsent_changes_users`, the users whose
///   unsent `sync_queue` rows the sign-in screen may mention. A new table
///   with no foreign keys, created by one `createTable`. Starts empty:
///   nothing before it recorded whose session was open.
/// - **v5 → v6 (#434, #406):** adds `game_access` and
///   `platform_game_access`, which users each cached game and platform game
///   was sent to, and a nullable `full_record_cached_at` on `games` and
///   `platform_games`, which marks a row holding a full record rather than
///   a collection summary. Additive: two `createTable` calls, an index on
///   each new table's game or platform game id, and two `addColumn` calls.
///   The columns start empty, so every existing row reads as summary-only,
///   and the access rows are backfilled from
///   `game_collections`, live and removed rows alike. Both are right
///   because the collection hydrate was the only writer of those tables
///   before this version. The access tables' foreign keys point at existing
///   tables and no table is rebuilt, so #54 stays deferred.
/// - **v6 → v7 (#496):** adds the event cache: `events`, `event_occurrences`,
///   `event_attendees`, `event_policies` and `event_access`, which records
///   which users each cached event was sent to, and `event_generation`, the
///   counter each event write stamps its events from. Additive: six
///   `createTable` calls, `events` first because four of the others
///   reference it, and four `createIndex` calls for the indexes `createTable`
///   leaves out. Nothing is backfilled, because no earlier version cached an
///   event, so all six start empty. The foreign keys point at `events`, which
///   is new, and no existing table is rebuilt, so #54 stays deferred.
/// - **v7 → v8 (#476):** adds a nullable `households.member_invite_policy`,
///   the household's member invite policy by its wire name. Additive: one
///   `addColumn`, no table rebuilt. A row cached before it holds null, read
///   as settings not read yet, until the next hydrate writes the policy the
///   list carries.
/// - **v8 → v9 (#304):** adds nullable `household_members.username`,
///   `display_name` and `avatar_url`, the member's identity as the household
///   list embeds it. Additive: three `addColumn` calls, no table rebuilt. A
///   row cached before it holds null names until the next hydrate writes the
///   ones the list carries.
/// - **v9 → v10 (#499):** adds `event_moves` (`local_id` primary key,
///   `server_id`), where the event reconcile records where an event created
///   on this device went, so every tab and a reload can follow it. A new
///   table with no foreign keys, created by one `createTable`.
/// - **v10 → v11 (#602, #471):** renames `games.visibility` to `reach`, as the
///   server renamed it, and drops `games.playing_time`,
///   `games.min_play_time_measure`, `games.max_play_time_measure`,
///   `platform_games.min_play_time_measure` and
///   `platform_games.max_play_time_measure`: play time is minutes with no
///   unit. Adds `game_collections_platform_game_id_idx`, which backs
///   `game_collections`' foreign key to `platform_games`. `ALTER TABLE`
///   renames and drops in place, so no table is rebuilt and #54 stays
///   deferred. A reach cached before it is kept as written, so an old
///   `Household` reads as unknown. A bound is kept as written too, not
///   converted from its unit or filled from `playing_time`: the server's own
///   step converted nothing (backend#869), and the cache mirrors it.
///   `DROP COLUMN` needs SQLite 3.35.
/// - **v11 → v12 (#506):** adds a nullable `event_occurrences.cancel_reason`,
///   why the host cancelled a date. Additive: one `addColumn`, no table
///   rebuilt. A row cached before it holds null, which is also what a date
///   cancelled without a reason holds.
/// - **v12 → v13 (#502):** adds a nullable `events.cancel_reason` and
///   `events.cancelled_at`, why and when the host cancelled the event.
///   Additive: two `addColumn` calls, no table rebuilt. A row cached before
///   it holds null for both, which is also what an event that isn't
///   cancelled holds.
/// - **v13 → v14 (#710):** adds `list_layouts`, the layout each user left
///   each list screen in, kept per user on this device and never synced. A
///   new table with no foreign keys, created empty by one `createTable`.
/// - **v14 → v15 (#667):** adds a nullable `event_access.attendee_id`,
///   `attendance_status`, `attendance_role` and `rsvp_date`, the user's own
///   answer as the `GET /events` row carries it, kept on their `attending`
///   row. Additive: four `addColumn` calls, no table rebuilt. A row cached
///   before it holds null for all four, which the list reads as no answer
///   kept, falling back to the user's row on a cached roster.
/// - **v15 → v16 (#708):** adds a nullable `platform_games.platform_type`,
///   the platform's type, so the game screen can tell which platforms a
///   game is on by kind. Additive: one `addColumn` call, no table rebuilt. A
///   row cached before it holds null, which the screen reads as not known.
/// - **v16 → v17 (#567):** adds `event_access.roster_shown`, a boolean that
///   defaults to false, on the user's `read` row: whether their own detail
///   read was shown the event's roster. Additive: one `addColumn` call, no
///   table rebuilt. A row cached before it holds false, which reads as not
///   shown until the user's next detail read.
/// - **v17 → v18 (#711):** adds `games.base_games_json`, the links from an
///   expansion to its base games, defaulting to `[]`. Additive: one
///   `addColumn` call, no table rebuilt. A game cached before it holds `[]`,
///   which reads as no base games until the next read writes them.
/// - **v18 → v19 (#1009):** adds `event_policies.occurrence_override_scope`,
///   how far a date's rules may depart from the event's, defaulting to
///   `'Any'`, and nullable `allowed_platform_types_json`,
///   `allowed_platform_ids_json` and `allowed_category_ids_json`, the lists a
///   restriction allows, and `occurrence_policies_read`, whether a read has
///   carried the dates' own rules, defaulting to false. Adds
///   `event_occurrence_policies`, each date's own rules, keyed by occurrence
///   id and indexed on its event. Additive: five `addColumn` calls, one
///   `createTable` and one `createIndex`, no table rebuilt. A policy cached
///   before it holds `'Any'` and null lists, which read as not carried, until
///   the next read writes them, and its dates' rules read as not known until
///   a detail read writes them. The new table references
///   `events` and not `event_occurrences`, because every read deletes and
///   reinserts an event's occurrence rows.
/// - **v19 → v20 (#693, #771):** adds `collection_moves`, where a collection
///   entry created on this device went when the server reconciled it, and
///   `collection_refresh_markers`, when each user's collection last finished
///   a successful hydration pass. Two new tables with no foreign keys, each
///   created empty by one `createTable`, so no table is rebuilt. Nothing
///   earlier recorded either, so nothing is backfilled: a cold start reads
///   no marker as a collection not yet confirmed.
/// - **v20 → v21 (#1134):** adds `collection_copies`, the copies each entry
///   holds, indexed on its entry, and drops `game_collections.release_id`:
///   each copy has its own edition. One `createTable`, one `createIndex` and
///   one `dropColumn`. The new table's foreign key points at the existing
///   `game_collections`, and `ALTER TABLE … DROP COLUMN` works in place, so no
///   table is rebuilt. Nothing is backfilled: an entry keeps its quantity, and
///   its copies arrive with the session's first full read.
/// - **v21 → v22 (#1098):** renames `household_members.show_all_games` to
///   `collection_sharing`, as the server renamed the field. One
///   `renameColumn`. `ALTER TABLE … RENAME COLUMN` renames in place and
///   SQLite rewrites the column's `CHECK` to the new name, so no table is
///   rebuilt. Each member's value is kept as written, and the column's default
///   is still true.
/// - **v22 → v23 (#492):** adds the game pool cache:
///   `household_game_pool_reads`, `household_game_pool_games` and
///   `household_game_pool_owners`, each household's game pool as each user
///   last read it whole. Additive: three `createTable` calls, the reads and
///   games tables each indexed on their household. The new tables reference
///   `households`, which exists, and each other, and no table is rebuilt.
///   Nothing is backfilled: no earlier version read a game pool, so each
///   reads as not read until its first refresh.
/// - **v23 → v24 (#493):** adds two nullable columns to `household_members`:
///   `pending_collection_sharing`, a sharing change the member made here that
///   the server has yet to confirm, and `excluded_games_read_at`, when the
///   member's own excluded games were last read. Adds
///   `household_excluded_games`, each member's own excluded games. Additive:
///   two `addColumn` calls and one `createTable`, no table rebuilt. The new
///   table references `household_members`, which exists, `ON DELETE CASCADE`
///   and `ON UPDATE CASCADE`, and its key serves that reference, so it needs
///   no index. Nothing is backfilled: no earlier version queued a sharing
///   change or read an excluded game, so every member reads with none waiting
///   and their excluded games as not read.
/// - **v24 → v25 (#548):** adds `game_collections.server_copy`, the server's
///   last copy of an entry that has queued changes: an encoded
///   `CollectionServerCopy`, which holds the entry, the copies it owns with
///   their keys, and the ids of the queued ops it superseded. One nullable
///   `addColumn`, so no table is rebuilt. Nothing is backfilled: no earlier
///   version recorded a copy, so every entry reads as having none.
/// - **v25 → v26 (#123):** adds five nullable `households` columns: `reach`
///   and `game_pool_reach`, each a reach's wire name, and `language_tag_id`,
///   `language_tag` and `language_name`, the household's language. Five
///   `addColumn` calls, so no table is rebuilt. Nothing is backfilled: no
///   earlier version read any of them, so every household reads with an
///   unknown reach and game pool reach and no language until a server read
///   writes them.
///
/// The [migration] strategy is built by `bgeMigrationStrategy()` (see
/// `migration_policy.dart`), which refuses schema *downgrades* by throwing a
/// `SchemaDowngradeError`, runs the `steps` dispatcher on upgrade in one
/// transaction with the new version (#1225), and applies the standard PRAGMAs
/// after any migration — FK enforcement always, WAL
/// journalling only where the platform supports it (`enableWriteAheadLog`,
/// #288).
///
/// Every step is a hand-written [OnUpgrade] closure using the live table
/// definitions — sufficient and safe for purely-additive changes, for
/// in-place `ALTER TABLE` renames and drops, and for a rebuild of an FK-free
/// table whose rows are deliberately discarded.
/// If/when the generated step-by-step harness is activated (#54), swap the
/// closure below for the generated `stepByStep(...)` dispatcher. Either
/// way, the committed schema snapshot must be refreshed:
/// `melos run schema:dump` writes
/// `drift_schemas/server/drift_schema_v26.json`, and
/// `melos run schema:migrations` regenerates `server_database.steps.dart`
/// plus the `test/drift/` scaffold; the CI schema freshness job
/// byte-compares the snapshot against a fresh dump.
@DriftDatabase(
  tables: [
    GamesTable,
    PlatformGamesTable,
    GameCollectionsTable,
    HouseholdsTable,
    HouseholdMembersTable,
    HouseholdMovesTable,
    SyncQueueTable,
    UnsentChangesUsersTable,
    GameAccessTable,
    PlatformGameAccessTable,
    EventsTable,
    EventOccurrencesTable,
    EventAttendeesTable,
    EventPoliciesTable,
    EventAccessTable,
    EventGenerationTable,
    EventMovesTable,
    ListLayoutsTable,
    EventOccurrencePoliciesTable,
    CollectionMovesTable,
    CollectionRefreshMarkersTable,
    CollectionCopiesTable,
    HouseholdGamePoolReadsTable,
    HouseholdGamePoolGamesTable,
    HouseholdGamePoolOwnersTable,
    HouseholdExcludedGamesTable,
  ],
)
class ServerDatabase extends _$ServerDatabase {
  /// Creates the database over a caller-supplied executor [e].
  ///
  /// [enableWriteAheadLog] must be `false` for a drift/wasm executor
  /// (#288): sqlite3-wasm does not support WAL journalling. It defaults
  /// to `true` for the native SQLCipher executor, which does. See
  /// `BgeMigrationDefaults.applyStandardPragmas` for why this is the
  /// caller's decision and not a runtime probe.
  ServerDatabase(super.e, {this.enableWriteAheadLog = true});

  /// Whether `beforeOpen` asks for WAL journalling; see the constructor.
  final bool enableWriteAheadLog;

  // No `.memory()` constructor here (#287): `NativeDatabase.memory()` is
  // `dart:ffi`-backed, and naming it in this file would pull the whole
  // package's neutral surface out of a web build. VM tests get the
  // equivalent from `inMemoryServerDatabase()` in
  // `drift_storage_native.dart`; web gets its own executor from
  // `web_storage` (#288).

  @override
  int get schemaVersion => 26;

  @override
  MigrationStrategy get migration => bgeMigrationStrategy(
    enableWriteAheadLog: enableWriteAheadLog,
    steps: (m, from, to) async {
      // Every block is bounded on BOTH ends: `from < N` (the classic
      // guard) AND `to >= N`. In production `to` is always
      // [schemaVersion], making the upper bound a no-op — but the schema
      // verifier in test/drift/ also runs *intermediate* migrations
      // (e.g. 1 → 2 while the live schema is at 3), and an unbounded
      // block would over-migrate past the requested target. This is the
      // bounding `stepByStep(...)` would provide for free (#54).
      if (from < 2 && to >= 2) {
        // v1 → v2 (#39): additive optimistic-write flags on households.
        // withDefault(false) back-fills existing rows.
        await m.addColumn(householdsTable, householdsTable.isDirty);
        await m.addColumn(householdsTable, householdsTable.isLocalOnly);
      }
      if (from < 3 && to >= 3) {
        // v2 → v3 (#147): user-scope the sync queue. `user_id` is
        // NOT NULL with no default, which SQLite refuses to ADD COLUMN,
        // and the locked decision is that legacy (pre-column) rows are
        // DROPPED, never backfilled — the migrating session's user may
        // not own them. Dropping and recreating the table implements
        // both in one honest move; the old `(status, created_at)` index
        // goes down with the table and the new
        // `(user_id, status, created_at)` index is created explicitly
        // (createTable does not create a table's indexes). `sync_queue`
        // has no FK edges, so no FK-off wrapper is needed (#54 stays
        // deferred).
        await m.deleteTable('sync_queue');
        await m.createTable(syncQueueTable);
        await m.createIndex(syncQueueUserStatusIdx);
      }
      if (from < 4 && to >= 4) {
        // v3 → v4 (#442): where reconciled households went. A new table
        // with no FK edges and no rows to carry, so no FK-off wrapper is
        // needed (#54 stays deferred).
        await m.createTable(householdMovesTable);
      }
      if (from < 5 && to >= 5) {
        // v4 → v5 (#142): whose unsent changes the sign-in screen may
        // mention. A new table with no FK edges, created empty, so no
        // FK-off wrapper is needed (#54 stays deferred).
        await m.createTable(unsentChangesUsersTable);
      }
      if (from < 6 && to >= 6) {
        // v5 → v6 (#434, #406): which users each cached row was sent to,
        // and which rows hold a full record. Additive: two new tables and
        // two nullable columns, no table rebuilt, so no FK-off wrapper is
        // needed (#54 stays deferred).
        //
        // The columns are added empty, marking every row summary-only,
        // and the access rows are backfilled from `game_collections`, live
        // and removed alike: until now the collection hydrate was the only
        // writer of `games` and `platform_games`, and every collection row
        // names its user. The backfill is literal SQL, so its columns stay
        // this version's. The `createTable` calls use the live tables, as
        // every step here does until #54.
        await m.addColumn(gamesTable, gamesTable.fullRecordCachedAt);
        await m.addColumn(
          platformGamesTable,
          platformGamesTable.fullRecordCachedAt,
        );
        await m.createTable(gameAccessTable);
        await m.createTable(platformGameAccessTable);
        // createTable does not create a table's indexes.
        await m.createIndex(gameAccessGameIdIdx);
        await m.createIndex(platformGameAccessPlatformGameIdIdx);
        await customStatement(
          'INSERT INTO game_access (user_id, game_id, source) '
          "SELECT DISTINCT c.user_id, p.game_id, 'collection' "
          'FROM game_collections c '
          'JOIN platform_games p ON p.id = c.platform_game_id',
        );
        await customStatement(
          'INSERT INTO platform_game_access '
          '(user_id, platform_game_id, source) '
          "SELECT DISTINCT user_id, platform_game_id, 'collection' "
          'FROM game_collections',
        );
      }
      if (from < 7 && to >= 7) {
        // v6 → v7 (#496): the event cache. Six new tables, created empty:
        // nothing before this version cached an event, so there is nothing
        // to backfill. Additive, with no table rebuilt: the foreign keys
        // point at `events`, which is new, so no FK-off wrapper is needed
        // (#54 stays deferred).
        //
        // `events` goes first because four of the others reference it.
        await m.createTable(eventsTable);
        // The live table has the columns v13 adds (#502), and adding them
        // again would fail, so they go here and v13 puts them back. Dropped
        // in place from a table that is empty.
        await m.dropColumn(eventsTable, 'cancel_reason');
        await m.dropColumn(eventsTable, 'cancelled_at');
        await m.createTable(eventOccurrencesTable);
        // The live table has the column v12 adds (#506), and adding it again
        // would fail, so it goes here and v12 puts it back. Dropped in place
        // from a table that is empty.
        await m.dropColumn(eventOccurrencesTable, 'cancel_reason');
        await m.createTable(eventAttendeesTable);
        await m.createTable(eventPoliciesTable);
        // The live table has the columns v19 adds (#1009), and adding them
        // again would fail, so they go here and v19 puts them back. Dropped
        // in place from a table that is empty. None is in a key, an index or
        // a CHECK constraint, which DROP COLUMN would refuse.
        await m.dropColumn(eventPoliciesTable, 'occurrence_override_scope');
        await m.dropColumn(eventPoliciesTable, 'allowed_platform_types_json');
        await m.dropColumn(eventPoliciesTable, 'allowed_platform_ids_json');
        await m.dropColumn(eventPoliciesTable, 'allowed_category_ids_json');
        await m.dropColumn(eventPoliciesTable, 'occurrence_policies_read');
        await m.createTable(eventAccessTable);
        // The live table has the columns v15 adds (#667) and v17 adds
        // (#567), and adding them again would fail, so they go here and those
        // steps put them back. Dropped in place from a table that is empty.
        // None is in a key or an index, which DROP COLUMN would refuse.
        await m.dropColumn(eventAccessTable, 'attendee_id');
        await m.dropColumn(eventAccessTable, 'attendance_status');
        await m.dropColumn(eventAccessTable, 'attendance_role');
        await m.dropColumn(eventAccessTable, 'rsvp_date');
        await m.dropColumn(eventAccessTable, 'roster_shown');
        await m.createTable(eventGenerationTable);
        // createTable does not create a table's indexes.
        await m.createIndex(eventOccurrencesEventIdIdx);
        await m.createIndex(eventAttendeesEventIdIdx);
        await m.createIndex(eventAttendeesUserIdIdx);
        await m.createIndex(eventAccessEventIdIdx);
      }
      if (from < 8 && to >= 8) {
        // v7 → v8 (#476): the household's member invite policy. Additive
        // and nullable: every existing row holds null until the next
        // hydrate writes it, so there is nothing to backfill.
        await m.addColumn(householdsTable, householdsTable.memberInvitePolicy);
      }
      if (from < 9 && to >= 9) {
        // v8 → v9 (#304): each member's name and avatar. Additive and
        // nullable: every existing row holds null until the next hydrate
        // writes them, so there is nothing to backfill.
        await m.addColumn(
          householdMembersTable,
          householdMembersTable.username,
        );
        await m.addColumn(
          householdMembersTable,
          householdMembersTable.displayName,
        );
        await m.addColumn(
          householdMembersTable,
          householdMembersTable.avatarUrl,
        );
      }
      if (from < 10 && to >= 10) {
        // v9 → v10 (#499): where reconciled events went. A new table with no
        // FK edges and no rows to carry, so no FK-off wrapper is needed
        // (#54 stays deferred).
        await m.createTable(eventMovesTable);
      }
      if (from < 11 && to >= 11) {
        // v10 → v11 (#602, #471): the server renamed a game's visibility to
        // reach and sends play time in minutes with no unit. ALTER TABLE
        // renames and drops in place, so no table is rebuilt and no FK-off
        // wrapper is needed (#54 stays deferred). DROP COLUMN refuses a
        // column in an index, a foreign key or a trigger, and none of these
        // is; it needs SQLite 3.35. A reach cached before this is kept as
        // written: an old `Household` reads as unknown. So are the bounds,
        // which the server's own step didn't convert either (backend#869).
        await m.renameColumn(gamesTable, 'visibility', gamesTable.reach);
        await m.dropColumn(gamesTable, 'playing_time');
        await m.dropColumn(gamesTable, 'min_play_time_measure');
        await m.dropColumn(gamesTable, 'max_play_time_measure');
        await m.dropColumn(platformGamesTable, 'min_play_time_measure');
        await m.dropColumn(platformGamesTable, 'max_play_time_measure');
        // The index backs game_collections' foreign key to platform_games
        // (#471).
        await m.createIndex(gameCollectionsPlatformGameIdIdx);
      }
      if (from < 12 && to >= 12) {
        // v11 → v12 (#506): why a date was cancelled. Additive and nullable:
        // every existing row holds null until the next read writes it, so
        // there is nothing to backfill.
        await m.addColumn(
          eventOccurrencesTable,
          eventOccurrencesTable.cancelReason,
        );
      }
      if (from < 13 && to >= 13) {
        // v12 → v13 (#502): why and when an event was cancelled. Additive and
        // nullable: every existing row holds null until the next read writes
        // it, so there is nothing to backfill.
        await m.addColumn(eventsTable, eventsTable.cancelReason);
        await m.addColumn(eventsTable, eventsTable.cancelledAt);
      }
      if (from < 14 && to >= 14) {
        // v13 → v14 (#710): each user's layout per list screen. A new table
        // with no FK edges and no rows to carry, so no FK-off wrapper is
        // needed (#54 stays deferred).
        await m.createTable(listLayoutsTable);
      }
      if (from < 15 && to >= 15) {
        // v14 → v15 (#667): the user's own answer as the list carries it, on
        // their `attending` row. Additive and nullable: every existing row
        // holds null until the next hydrate writes it, and the list falls
        // back to the cached roster meanwhile, so there is nothing to
        // backfill.
        await m.addColumn(eventAccessTable, eventAccessTable.attendeeId);
        await m.addColumn(eventAccessTable, eventAccessTable.attendanceStatus);
        await m.addColumn(eventAccessTable, eventAccessTable.attendanceRole);
        await m.addColumn(eventAccessTable, eventAccessTable.rsvpDate);
      }
      if (from < 16 && to >= 16) {
        // v15 → v16 (#708): the platform's type. Additive and nullable: a
        // platform row cached before it holds null until the next hydrate
        // writes it, and the screen reads null as not known, so there is
        // nothing to backfill.
        await m.addColumn(platformGamesTable, platformGamesTable.platformType);
      }
      if (from < 17 && to >= 17) {
        // v16 → v17 (#567): whether the user's detail read was shown the
        // roster. Additive with a default: every existing row holds false
        // until their next detail read sets it, so there is nothing to
        // backfill.
        await m.addColumn(eventAccessTable, eventAccessTable.rosterShown);
      }
      if (from < 18 && to >= 18) {
        // v17 → v18 (#711): the links from an expansion to its base games.
        // Additive with a default: every existing game holds `[]` until the
        // next read writes its links, so there is nothing to backfill.
        await m.addColumn(gamesTable, gamesTable.baseGamesJson);
      }
      if (from < 19 && to >= 19) {
        // v18 → v19 (#1009): an event policy's override scope and allowed
        // lists, whether its dates' rules have been read, and each date's own
        // rules. Additive: the scope defaults to 'Any', the server's default,
        // until a read writes the event's own, the lists hold null, read as
        // not carried, until a read carries them, and the dates' rules read
        // as not known until a detail read, so there is nothing to backfill.
        // The new table starts empty and its foreign key points at the
        // existing `events`, so no table is rebuilt and no FK-off wrapper is
        // needed (#54 stays deferred).
        await m.addColumn(
          eventPoliciesTable,
          eventPoliciesTable.occurrenceOverrideScope,
        );
        await m.addColumn(
          eventPoliciesTable,
          eventPoliciesTable.allowedPlatformTypesJson,
        );
        await m.addColumn(
          eventPoliciesTable,
          eventPoliciesTable.allowedPlatformIdsJson,
        );
        await m.addColumn(
          eventPoliciesTable,
          eventPoliciesTable.allowedCategoryIdsJson,
        );
        await m.addColumn(
          eventPoliciesTable,
          eventPoliciesTable.occurrencePoliciesRead,
        );
        await m.createTable(eventOccurrencePoliciesTable);
        // createTable does not create a table's indexes.
        await m.createIndex(eventOccurrencePoliciesEventIdIdx);
      }
      if (from < 20 && to >= 20) {
        // v19 → v20 (#693, #771): the record of where a reconciled
        // collection entry went, and each user's collection refresh marker.
        // Both are new, empty tables with no foreign keys and no indexes, and
        // nothing earlier recorded either, so there is nothing to backfill, no
        // table is rebuilt and no FK-off wrapper is needed (#54 stays
        // deferred).
        await m.createTable(collectionMovesTable);
        await m.createTable(collectionRefreshMarkersTable);
      }
      if (from < 21 && to >= 21) {
        // v20 → v21 (#1134): the copies each entry holds, and the entry's own
        // release, which each copy has for itself now. The new table starts
        // empty and its foreign key points at the existing
        // `game_collections`, and ALTER TABLE drops the column in place, so no
        // table is rebuilt and no FK-off wrapper is needed (#54 stays
        // deferred). DROP COLUMN refuses a column in an index, a foreign key,
        // a CHECK or a trigger, and `release_id` is in none. Nothing is
        // backfilled: an entry keeps its quantity with no copies cached, which
        // is a valid row, and the session's first full read brings them.
        await m.createTable(collectionCopiesTable);
        // createTable does not create a table's indexes.
        await m.createIndex(collectionCopiesEntryIdIdx);
        await m.dropColumn(gameCollectionsTable, 'release_id');
      }
      if (from < 22 && to >= 22) {
        // v21 → v22 (#1098): the server renamed a member's showAllGames to
        // collectionSharing. ALTER TABLE renames the column in place and
        // SQLite rewrites its CHECK (`show_all_games IN (0, 1)`) to the new
        // name, so no table is rebuilt and no FK-off wrapper is needed (#54
        // stays deferred). No earlier step creates `household_members` from the
        // live table, only `addColumn` calls (v9), so the rename finds the
        // column under its old name on every path. Every member keeps its
        // value.
        await m.renameColumn(
          householdMembersTable,
          'show_all_games',
          householdMembersTable.collectionSharing,
        );
      }
      if (from < 23 && to >= 23) {
        // v22 → v23 (#492): each household's game pool as each user last read
        // it whole. Three new, empty tables: no earlier version read a game
        // pool, so there is nothing to backfill. Their foreign keys point at
        // the existing `households` and at each other, and no table is
        // rebuilt, so no FK-off wrapper is needed (#54 stays deferred).
        //
        // The games table goes before the owners table, which references it.
        await m.createTable(householdGamePoolReadsTable);
        await m.createTable(householdGamePoolGamesTable);
        await m.createTable(householdGamePoolOwnersTable);
        // createTable does not create a table's indexes.
        await m.createIndex(householdGamePoolReadsHouseholdIdIdx);
        await m.createIndex(householdGamePoolGamesHouseholdIdIdx);
      }
      if (from < 24 && to >= 24) {
        // v23 → v24 (#493): a member's waiting sharing change and when their
        // excluded games were last read, on their member row, and the excluded
        // games themselves. Additive: both columns are nullable, and every
        // member holds null for both, as no earlier version queued a sharing
        // change or read an excluded game, so there is nothing to backfill.
        // No earlier step creates `household_members` from the live table,
        // only `addColumn` calls (v9), so neither column is there already. The
        // new table starts empty and its foreign key points at the existing
        // `household_members`, so no table is rebuilt and no FK-off wrapper is
        // needed (#54 stays deferred). Its key leads with that column, so it
        // needs no index of its own.
        await m.addColumn(
          householdMembersTable,
          householdMembersTable.pendingCollectionSharing,
        );
        await m.addColumn(
          householdMembersTable,
          householdMembersTable.excludedGamesReadAt,
        );
        await m.createTable(householdExcludedGamesTable);
      }
      if (from < 25 && to >= 25) {
        // v24 → v25 (#548): the server's last copy of an entry that has queued
        // changes. One nullable column: ALTER TABLE ADD COLUMN adds it in place
        // and every entry reads null, which is right because nothing earlier
        // recorded a copy. No table is rebuilt, so no FK-off wrapper is needed
        // (#54 stays deferred).
        //
        // No earlier step reads `game_collections` through the live table,
        // which has this column now: v5 → v6 backfills with literal SQL, v10 →
        // v11 creates an index on `platform_game_id` and v20 → v21 drops
        // `release_id` by name, so none needs to drop the column again.
        await m.addColumn(
          gameCollectionsTable,
          gameCollectionsTable.serverCopy,
        );
      }
      if (from < 26 && to >= 26) {
        // v25 → v26 (#123): a household's reach, its game pool reach and its
        // language. Five nullable columns: ALTER TABLE ADD COLUMN adds each in
        // place and every household reads null, which is right because nothing
        // earlier read any of them. A null reach reads as unknown, and a null
        // language id as no language. No table is rebuilt, so no FK-off wrapper
        // is needed (#54 stays deferred).
        //
        // No earlier step creates `households` from the live table, only
        // `addColumn` calls (v1 → v2, v7 → v8), so none of the five is there
        // already.
        await m.addColumn(householdsTable, householdsTable.reach);
        await m.addColumn(householdsTable, householdsTable.gamePoolReach);
        await m.addColumn(householdsTable, householdsTable.languageTagId);
        await m.addColumn(householdsTable, householdsTable.languageTag);
        await m.addColumn(householdsTable, householdsTable.languageName);
      }
    },
  );
}
