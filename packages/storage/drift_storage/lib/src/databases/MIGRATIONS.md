# Drift schema migrations

How `drift_storage` versions its three databases. Two are migrated:
`ServerDatabase` (one file per connected server) and `MetaDatabase` (one file
per device). We use drift's first-party tooling for them; we do **not**
hand-write SQL snapshots or a bespoke migration registry. The third,
`GameImageDatabase` (one game image cache file per server), is wiped rather
than migrated (see below).

## Current state

`ServerDatabase` is at `schemaVersion == 26`; `MetaDatabase` is at
`schemaVersion == 2`. Both databases have real forward migrations, so each has
a generated `<name>_database.steps.dart` and a `test/drift/<name>/**` scaffold
(schema helpers + migration tests), all **committed** — regenerate them with
`melos run schema:migrations` after every schema change. Both databases build
their strategy with `bgeMigrationStrategy()` (in `migration_policy.dart`),
which refuses downgrades ahead of the steps and applies the standard PRAGMAs
on open.

Server schema history:

- **v1 → v2 (#39):** additive `households.is_dirty` / `households.is_local_only`
  flags via `addColumn` with back-filled `false`.
- **v2 → v3 (#147):** user-scopes the sync queue — `sync_queue.user_id`
  (`TEXT NOT NULL`, no default) plus the `(user_id, status, created_at)` index
  replacing `(status, created_at)`. SQLite cannot ADD COLUMN a NOT NULL column
  without a default, and legacy rows are deliberately **dropped** rather than
  backfilled (attributing them to the migrating session's user would be
  wrong), so the step drops and recreates the table. `sync_queue` has no FK
  edges, so the FK-off wrapper question (#54) stays deferred.
- **v3 → v4 (#442):** adds `household_moves` (`local_id` primary key,
  `server_id`), the persisted record of where a reconciled household went.
  A new table with no FK edges, created by one `createTable`, so #54 stays
  deferred.
- **v4 → v5 (#142):** adds `unsent_changes_users` (`user_id` primary key,
  `recorded_order`), the users whose unsent `sync_queue` rows the sign-in
  screen may mention. A new, empty table with no FK edges, created by one
  `createTable`, so #54 stays deferred.
- **v5 → v6 (#434, #406):** adds `game_access` (`user_id`, `game_id`,
  `source`) and `platform_game_access` (`user_id`, `platform_game_id`,
  `source`), which users each cached row was sent to, each with an index
  on its game or platform game id, plus a nullable
  `full_record_cached_at` on `games` and `platform_games` marking a full
  record. The columns start empty, so every existing row reads as
  summary-only. The access rows are backfilled with literal SQL from
  `game_collections`, live and removed rows alike, with source
  `collection`. Both are right because the collection hydrate was the only
  writer of those tables before v6. Additive (new tables whose foreign keys
  point at existing ones, nullable columns, no rebuild), so #54 stays
  deferred.
- **v6 → v7 (#496):** adds the event cache: `events`, `event_occurrences`,
  `event_attendees`, `event_policies` and `event_access` (`user_id`,
  `event_id`, `source`), which users each cached event was sent to, and
  `event_generation`, the one-row counter each event write stamps
  `events.generation` from. Six `createTable` calls, `events` first because
  four of the others reference it, and four `createIndex` calls, because
  `createTable` creates none of a table's indexes: `event_occurrences` and
  `event_access` on `event_id`, and `event_attendees` on `event_id` and on
  `user_id`. All six start empty, because no earlier version cached an
  event. Additive (new tables whose foreign keys point at the new `events`,
  no rebuild), so #54 stays deferred.
- **v7 → v8 (#476):** adds a nullable `households.member_invite_policy`, the
  household's member invite policy by its wire name, by one `addColumn`. A
  row cached before it holds null, read as settings not read yet, until the
  next hydrate writes the policy the list carries. Additive (one nullable
  column, no rebuild), so #54 stays deferred.
- **v8 → v9 (#304):** adds nullable `household_members.username`,
  `display_name` and `avatar_url`, the member's identity as the household
  list embeds it, by three `addColumn` calls. A row cached before it holds
  null names until the next hydrate writes the ones the list carries.
  Additive (nullable columns, no rebuild), so #54 stays deferred.
- **v9 → v10 (#499):** adds `event_moves` (`local_id` primary key,
  `server_id`), the persisted record of where a reconciled event went, so
  every tab and a reload can follow an event created on this device. A new
  table with no FK edges, created by one `createTable`, so #54 stays
  deferred.
- **v10 → v11 (#602, #471):** renames `games.visibility` to `reach`, drops
  `games.playing_time` and the `min_play_time_measure` /
  `max_play_time_measure` columns on `games` and `platform_games`, and adds
  `game_collections_platform_game_id_idx`, which backs `game_collections`'
  foreign key to `platform_games`. `renameColumn`, five `dropColumn` calls
  (`ALTER TABLE … DROP COLUMN`, SQLite 3.35+) and one `createIndex`, all in
  place, so #54 stays deferred. A reach cached before it is kept as written,
  and so is a bound: none is converted from its unit or filled from
  `playing_time`, since the server's own step converted nothing
  (backend#869).
- **v11 → v12 (#506):** adds a nullable `event_occurrences.cancel_reason`,
  why the host cancelled a date, by one `addColumn`. A row cached before it
  holds null, as does a date cancelled without a reason. Additive (nullable
  column, no rebuild), so #54 stays deferred. The v6 → v7 step creates
  `event_occurrences` from the live table, which now has the column, so it
  drops `cancel_reason` again right after, from the empty table, and this
  step adds it back.
- **v12 → v13 (#502):** adds a nullable `events.cancel_reason` and
  `events.cancelled_at`, why and when the host cancelled the event, by two
  `addColumn` calls. A row cached before it holds null for both, as does an
  event that isn't cancelled. Additive (nullable columns, no rebuild), so #54
  stays deferred. The v6 → v7 step creates `events` from the live table, which
  now has the columns, so it drops both again right after, from the empty
  table, and this step adds them back.
- **v13 → v14 (#710):** adds `list_layouts` (`user_id`, `screen`, `layout`,
  primary key `(user_id, screen)`), the layout each user left each list screen
  in, kept per user on this device and never synced. A new empty table with no
  foreign-key edges, created by one `createTable`, so #54 stays deferred.
  Nothing earlier references it, so no older step needs to drop anything.
- **v14 → v15 (#667):** adds a nullable `event_access.attendee_id`,
  `attendance_status`, `attendance_role` and `rsvp_date`, the user's own
  answer as the `GET /events` row carries it, kept on their `attending` row,
  by four `addColumn` calls. A row cached before it holds null for all four,
  which the list reads as no answer kept, falling back to the user's row on a
  cached roster until the next hydrate writes it. Additive (nullable columns,
  no rebuild), so #54 stays deferred. The v6 → v7 step creates `event_access`
  from the live table, which now has the columns, so it drops all four again
  right after, from the empty table, and this step adds them back. None is
  in a key or an index, which `DROP COLUMN` would refuse.
- **v15 → v16 (#708):** adds a nullable `platform_games.platform_type`, the
  platform's type, by one `addColumn`. A row cached before it holds null, read
  as not known, until the next hydrate writes it. Additive (one nullable
  column, no rebuild), so #54 stays deferred. No earlier step creates
  `platform_games` from the live table, so none needs to drop the column.
- **v16 → v17 (#567):** adds `event_access.roster_shown`, a boolean defaulting
  to false, on the user's `read` row: whether their own detail read was shown
  the event's roster, so a cached roster is served to a user it names and to
  one it was shown to. One `addColumn` call. A row cached before it holds
  false, read as not shown until the user's next detail read. Additive (one
  defaulted column, no rebuild), so #54 stays deferred. The v6 → v7 step
  creates `event_access` from the live table, which now has the column, so it
  drops it again right after, beside the four v15 columns, from the empty
  table, and this step adds it back.
- **v17 → v18 (#711):** adds `games.base_games_json` (`TEXT NOT NULL`,
  default `'[]'`), the links from an expansion to its base games, each
  `{gameId, isStandalone}`, by one `addColumn`. A game cached before it holds
  `[]`, read as no base games until the next read writes them. Additive (one
  defaulted column, no rebuild), so #54 stays deferred. No earlier step
  creates `games` from the live table (the v1 and later steps that touch it
  use `addColumn`, `renameColumn` and `dropColumn`, and onCreate runs only on a
  fresh database), so none needs to drop the column.
- **v18 → v19 (#1009):** adds `event_policies.occurrence_override_scope`
  (`TEXT NOT NULL`, default `'Any'`, the server's default), how far a date's
  rules may depart from the event's allowed platform types, platforms,
  categories and capacity (not its game addition mode or voting rules, which
  a date may override whatever the scope), and nullable
  `allowed_platform_types_json`, `allowed_platform_ids_json` and
  `allowed_category_ids_json`, the lists a restriction allows as JSON arrays
  of strings, and `occurrence_policies_read` (`INTEGER NOT NULL`, default
  `0`, a boolean), whether a read has carried the event's dates' own rules,
  by five `addColumn` calls. A policy cached before it holds `'Any'`, null
  lists, read as not carried, and false, read as the dates' rules not known,
  until the next read writes them. The lists can't stand in for the flag: a
  create's answer and a policy edit's carry them without the dates' rules.
  Also adds `event_occurrence_policies` (`occurrence_id` primary key,
  `event_id` referencing `events`), each date's own rules, by one
  `createTable`, and its `event_occurrence_policies_event_id_idx` by one
  `createIndex`; it starts empty. It doesn't reference `event_occurrences`:
  every read deletes and reinserts an event's occurrence rows, and with
  foreign keys enforced a reference would refuse that delete. Additive (a
  defaulted and three nullable columns, a new table whose foreign key points
  at an existing one, no rebuild), so #54 stays deferred. The v6 → v7 step
  creates `event_policies` from the live table, which now has the columns, so
  it drops all five again right after, from the empty table, and this step
  adds them back. None is in a key, an index or a CHECK constraint naming
  another column, which `DROP COLUMN` would refuse; the flag's own boolean
  CHECK goes with it, as `event_access.roster_shown`'s does. No step between v7 and v18 rebuilds
  `event_policies`, so none needs to drop them.
- **v19 → v20 (#693, #771):** adds `collection_moves` (`local_id` primary key,
  `server_id`), the persisted record of where a reconciled collection entry
  went, so every tab and a reload can follow an entry created on this device,
  and `collection_refresh_markers` (`user_id` primary key, `confirmed_at`),
  when each user's collection last finished a successful hydration pass, kept
  per server and user and not cleared on sign-out. Two new, empty tables with
  no FK edges and no indexes, each created by one `createTable`, so #54 stays
  deferred. Nothing earlier recorded either, so nothing is backfilled: a user
  with no marker reads as a collection not yet confirmed. Nothing earlier
  references them, so no older step needs to drop anything.
- **v20 → v21 (#1134):** adds `collection_copies`, the copies each collection
  entry holds, keyed by the copy's id, with `entry_id` referencing
  `game_collections` `ON DELETE CASCADE`, and its
  `collection_copies_entry_id_idx`, and drops `game_collections.release_id`,
  since each copy has its own edition. One `createTable`, one `createIndex` and
  one `dropColumn` (`ALTER TABLE … DROP COLUMN`, SQLite 3.35+, in place).
  `release_id` is in no key, index, CHECK, trigger or view, which `DROP COLUMN`
  would refuse. The new table's foreign key points at an existing one and no
  table is rebuilt, so #54 stays deferred. Nothing is backfilled: an entry
  keeps its quantity with no copies cached, which is a valid row, and the
  session's first pass, a full drain, brings them. No earlier step creates
  `game_collections` from the live table, so none needs to put the column
  back, and nothing earlier references the new table. Because deleting an
  entry deletes its copies, `game_collections` must never be written with a
  `REPLACE`, which deletes the row first. No queued op is rewritten, so one an
  earlier version queued with a `quantity` loses it: an add makes one copy, and
  an update of a quantity alone is completed with the entry as the server has
  it, and neither shows as stuck. Accepted, as nothing is deployed (#1134).
- **v21 → v22 (#1098):** renames `household_members.show_all_games` to
  `collection_sharing`, as the server renamed the field (backend PR #1501). One
  `renameColumn` (`ALTER TABLE … RENAME COLUMN`, in place). The column's
  `CHECK (show_all_games IN (0, 1))` is rewritten by SQLite to the new name, so
  nothing is rebuilt and #54 stays deferred. Each member keeps their value, and
  the column's default is still true. No earlier step creates `household_members`
  from the live table, only `addColumn` calls (v9), so none needs to put the
  old name back.
- **v22 → v23 (#492):** adds the game pool cache, each household's game pool as
  each user last read it whole: `household_game_pool_reads` (that a whole game
  pool was stored, and when), `household_game_pool_games` and
  `household_game_pool_owners`. Every row carries the viewer's `user_id`. Three
  `createTable` calls, reads and games before owners, and two `createIndex`
  calls, on the reads' and the games' `household_id`. The reads and games
  tables reference `households` and the owners table references its game, all
  `ON DELETE CASCADE`. Additive, with nothing rebuilt, so #54 stays deferred.
  Nothing is backfilled: no earlier version read a game pool, so each reads as
  not read until its first refresh.
- **v23 → v24 (#493):** adds the member's own collection sharing controls,
  kept on this device so they work offline. Two nullable `household_members`
  columns, `pending_collection_sharing` (a sharing change the server has yet to
  confirm) and `excluded_games_read_at` (when the member's excluded games were
  last read whole), by two `addColumn` calls, and one `createTable`,
  `household_excluded_games`, keyed on `(member_id, collection_entry_id)`. Its
  `member_id` references `household_members`, `ON DELETE CASCADE` and
  `ON UPDATE CASCADE`: the rows go with their member row, and follow it when a
  roster write gives it the server's new id. So `household_members` must never
  be written with a `REPLACE`, which deletes the row first. Additive, with
  nothing rebuilt, so #54 stays deferred. Nothing is backfilled: every member
  row holds no waiting change, and each household's excluded games read as not
  read until their first refresh.
- **v24 → v25 (#548):** adds a nullable `game_collections.server_copy`, the
  server's last copy of an entry that has queued changes, by one `addColumn`
  (`ALTER TABLE … ADD COLUMN`, in place). It holds an encoded
  `CollectionServerCopy`: the entry, the copies it owns with their keys, and
  the ids of the queued ops it superseded. An entry cached before it holds
  null, read as no copy kept. The JSON carries no version key, so a later
  change to its format must leave it unreadable to older builds by
  construction, which then read it as no copy kept and fall back, never
  readable with a different meaning. A value the model already reads as none
  when this build can't read it, such as a copy's condition, removal reason or
  date, is not a format change: the copy decodes without it, as it would from
  the server or the copies table. Additive (one nullable column, no rebuild),
  so #54 stays deferred. No earlier step reads `game_collections` through the
  live table: v5 → v6 backfills the access rows with literal SQL, v10 → v11
  creates an index by its columns and v20 → v21 drops `release_id` by name, so
  none needs to drop the column again.
- **v25 → v26 (#123):** adds five nullable `households` columns by five
  `addColumn` calls (`ALTER TABLE … ADD COLUMN`, in place): `reach` and
  `game_pool_reach`, each a reach's wire name, and `language_tag_id`,
  `language_tag` and `language_name`, the household's language. A household
  cached before it holds null in all five, read as an unknown reach and game
  pool reach and no language until a server read writes them. Additive (five
  nullable columns, no rebuild), so #54 stays deferred. No earlier step
  creates `households` from the live table, only `addColumn` calls (v1 → v2,
  v7 → v8), so none needs to drop a column again.

Meta schema history:

- **v1 → v2 (#356):** a nullable `server_configs.session_revoked_at`, the
  durable record that a server's stored session must not be restored, by one
  `addColumn`. A row registered before it holds null, read as not revoked.
  Additive (one nullable column, no rebuild), so #54 stays deferred.

Committed, generated artefacts (never hand-edited):

- `drift_schemas/server/drift_schema_v1.json` … `drift_schema_v26.json`
- `drift_schemas/meta/drift_schema_v1.json`, `drift_schema_v2.json`

CI fails if the latest snapshot of either database drifts from the live
schema.

## `GameImageDatabase`: no migration history, by design

`GameImageDatabase` (#449), one game image cache file per server, is a cache:
the operating system may delete it, a file that won't open is replaced, and
nothing in it is worth carrying across a schema change. So it keeps no schema
history. It is not in `build.yaml`'s `databases:`, has no snapshots under
`drift_schemas/`, no `.steps.dart` and no `test/drift/` scaffold, and does not
use `bgeMigrationStrategy()`:

- **`onCreate`** runs `PRAGMA auto_vacuum = INCREMENTAL` before `createAll`.
  The setting only takes on a file with no tables yet; eviction then gives
  freed pages back with `PRAGMA incremental_vacuum`.
- **`onUpgrade`**, which drift also calls on a downgrade, drops every table
  on disk and creates the current schema, in one transaction. A downgrade is
  wiped, not refused: there is no `SchemaDowngradeError` to handle. The file
  keeps its `auto_vacuum` mode, since that lives in the header. Unlike
  `bgeMigrationStrategy()`, the transaction does not also write
  `user_version`; drift writes it after `onUpgrade` returns. That is on
  purpose: a crash between the two leaves the old version, and the next open
  wipes again, which is harmless. Don't move this database to
  `bgeMigrationStrategy()` to "fix" it.
- **`beforeOpen`** applies the standard PRAGMAs, as the other databases do.

A schema change bumps `schemaVersion` and nothing else; every device's cache
starts empty at the new version.

## Adding a schema change

1. Edit the table / database definitions.
2. Bump `schemaVersion` on the affected database class.
3. Refresh the committed snapshot(s): `melos run schema:dump`.
4. Generate the step-by-step scaffold + migration tests:
   `melos run schema:migrations`. This writes `<name>_database.steps.dart`
   next to the database and migration tests under `test/drift/`. **Commit
   these** — they are not produced by `melos run generate`, and CI does not
   regenerate them.
5. Extend the `steps:` closure passed to the shared factory — the factory
   keeps the downgrade guard ahead of it automatically. The shipped steps are
   hand-written `if (from < N && to >= N)` blocks against the live table
   definitions (the `to` bound matters: the schema verifier runs
   *intermediate* migrations, and an unbounded block would over-migrate past
   the requested target)
   (sufficient for additive columns, new tables, in-place `ALTER TABLE`
   renames and drops, and FK-free table rebuilds); switching
   to the generated `stepByStep(...)` dispatcher remains an open option under
   #54 and becomes compelling with the first rebuild of an FK-referenced
   table. An in-place rename or drop, as v11 makes, copies no table, so it
   doesn't count (#602):

   ```dart
   @override
   MigrationStrategy get migration => bgeMigrationStrategy(
     steps: (Migrator m, int from, int to) async {
       if (from < N && to >= N) {
         // e.g. await m.addColumn(gamesTable, gamesTable.newField);
       }
     },
   );
   ```
6. Implement each version block, run `melos run test`, then commit.

> **The factory owns the transaction (#1225).** `bgeMigrationStrategy` runs
> `steps` and `PRAGMA user_version = <to>` in one `transaction(...)`, so a step
> needs no transaction or foreign-key handling of its own. Drift's generated
> `stepByStep` would not conflict: in drift 2.35.4, `runMigrationSteps` only
> dispatches the steps and leaves the transaction to its caller
> (`lib/src/runtime/query_builder/migration.dart`).

## Invariants

**Downgrades are refused, never attempted.** Drift routes both directions
through `onUpgrade`. `guardAgainstDowngrade(from, to)` (in
`migration_policy.dart`) throws `SchemaDowngradeError` (defined in
`storage_interface`) when `from > to`. The storage layer throws; the **app
layer catches and localizes** — it refuses to open that database and shows a
localized message (suggested ARB key `storageSchemaDowngradeMessage`, integer
placeholders `{onDisk}` / `{supported}`). The error carries only version
numbers, never user-facing copy.

**Foreign keys must be off during destructive migrations.** SQLite cannot
rewrite tables with FK enforcement on, and `PRAGMA foreign_keys` is a no-op
inside a transaction (so it has to be toggled outside one). FKs are re-enabled
in `beforeOpen` via `applyStandardPragmas()`, which drift runs *after*
migrations — `beforeOpen` is the single place FKs are turned on; never enable
them in `onCreate` or `onUpgrade`. Nothing turns them on before that: the
native executor sends only `PRAGMA key` first, and the web executor sends no
PRAGMA. So the steps already run with foreign keys off, and no step needs to
turn them off. Inside the factory's transaction that PRAGMA would do nothing
anyway (#1225).

**An upgrade lands whole or not at all.** drift wraps no transaction around
`onUpgrade` and writes `user_version` only after it returns. Run bare, a step
whose first statement committed before the app stopped would leave the old
version over a changed schema. The next open would run the step again, and a
rename or an added column would fail on every later start. So
`bgeMigrationStrategy` runs every step of the upgrade, and the new
`user_version`, in one transaction. SQLite keeps `user_version` in the file's
header, so it commits and rolls back with the steps. `beforeOpen` still writes
the version for a newly created database (#608). Steps therefore don't have
to be safe to run twice (#1225).

**Migrations are pure and server-agnostic.** `ServerDatabase` has one file per
connected server, but every file shares one class, one schema, and one
migration path. Migration callbacks take only `(Migrator, schema)` /
`(from, to)` — never a `serverId` or any ambient / global state — so each
server's file migrates independently on open and cross-server contamination is
impossible by construction. `MetaDatabase` keeps its own separate schema
history and snapshot directory; the two never intersect.

**Runtime schema validation stays out of production code.**
`validateDatabaseSchema()` is a `drift_dev` API. Importing it into `lib/` would
promote `drift_dev` from a dev-dependency to a runtime dependency, so it is
**not** called in `beforeOpen`. The equivalent guarantee lives in the generated
`test/drift/**` schema tests (dev-only) plus the CI snapshot-freshness gate.

## Deferred items

- **#54 — step-by-step harness activation.** The `stepByStep` dispatcher.
  The transaction it would have needed is the factory's own now (#1225).
  Every migration so far has shipped without it: additive ones, one FK-free
  rebuild (v3), and the in-place renames and drops of v11, v21 and v22. The
  trigger is the first rebuild of an FK-referenced table (see "Adding a
  schema change"). The
  generated `test/drift/**` migration tests already exist and are committed.
- **#55 — app-layer downgrade handling.** Catching `SchemaDowngradeError`,
  refusing to open the affected database, and rendering the localized
  `storageSchemaDowngradeMessage` are the app layer's responsibility, pending
  the Phase 2 open/close path.
