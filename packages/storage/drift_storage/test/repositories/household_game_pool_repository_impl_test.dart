import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/household_game_pool_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import '../support/fixed_clock.dart';

const _kUserId = 'user-abc';
const _kOtherUserId = 'user-other';
const _kHouseholdId = 'h-1';

GamePoolOwner _owner(
  String entryId, {
  String memberId = 'm-1',
  String userId = 'u-1',
  String platformId = 'plat-tabletop',
  String platformName = 'Tabletop',
  String? username,
  String? displayName,
  String? avatarUrl,
}) => GamePoolOwner(
  memberId: memberId,
  userId: userId,
  collectionEntryId: entryId,
  platformId: platformId,
  platformName: platformName,
  username: username,
  displayName: displayName,
  avatarUrl: avatarUrl,
);

GamePoolGame _game(
  String id, {
  String? title,
  String? thumbnail,
  List<GamePoolOwner>? owners,
}) => GamePoolGame(
  gameId: id,
  title: title ?? 'Game $id',
  thumbnail: thumbnail,
  owners: owners ?? [_owner('ce-$id')],
);

/// The failure a repeated key gives: SQLite's primary key constraint
/// (`SQLITE_CONSTRAINT_PRIMARYKEY`), so no other throw can pass for it.
final Matcher _primaryKeyViolation = isA<SqliteException>().having(
  (e) => e.extendedResultCode,
  'extendedResultCode',
  1555,
);

Future<void> _seedHousehold(ServerDatabase db, String id) async {
  final at = DateTime.utc(2026, 12);
  await db
      .into(db.householdsTable)
      .insert(
        HouseholdsTableCompanion.insert(
          id: id,
          name: 'Household $id',
          createdAt: at,
          updatedAt: at,
        ),
      );
}

/// The household game pool cache (#492): stored whole, read per viewer.
void main() {
  late ServerDatabase db;
  late FixedClockService clock;
  late HouseholdGamePoolRepositoryImpl pool;

  setUp(() async {
    db = inMemoryServerDatabase();
    clock = FixedClockService(DateTime.utc(2026, 12, 2, 18));
    pool = HouseholdGamePoolRepositoryImpl(db, userId: _kUserId, clock: clock);
    await _seedHousehold(db, _kHouseholdId);
  });

  tearDown(() async {
    await pool.onDispose();
    await db.close();
  });

  test('watch is null before any read, then the stored game pool in order '
      'with owners in order', () async {
    expect(await pool.watchGamePool(_kHouseholdId).first, isNull);

    // Neither list is sorted by anything this side could recompute: the
    // stored order is the server's.
    final games = [
      _game(
        'g-z',
        title: 'Azul',
        thumbnail: 'https://img.example/azul.png',
        owners: [
          _owner(
            'ce-2',
            memberId: 'm-2',
            userId: 'u-2',
            username: 'zed',
            displayName: 'Zed',
            avatarUrl: 'https://img.example/zed.png',
          ),
          _owner('ce-1', username: 'ada'),
          _owner(
            'ce-3',
            platformId: 'plat-bga',
            platformName: 'Board Game Arena',
            username: 'ada',
          ),
        ],
      ),
      _game('g-a', title: 'Brass'),
      _game('g-m', title: 'Cascadia'),
    ];

    await pool.replaceGamePool(_kHouseholdId, games);

    expect(await pool.watchGamePool(_kHouseholdId).first, games);
    final read = await db.select(db.householdGamePoolReadsTable).getSingle();
    expect(read.userId, _kUserId);
    expect(read.householdId, _kHouseholdId);
    expect(read.readAt, clock.current);
  });

  test('a game pool read whole with no games is empty, not null', () async {
    await pool.replaceGamePool(_kHouseholdId, const []);

    expect(await pool.watchGamePool(_kHouseholdId).first, isEmpty);
  });

  test('replace swaps the whole game pool at once', () async {
    final before = [
      _game('g-1', owners: [_owner('ce-1'), _owner('ce-2')]),
      _game('g-2'),
    ];
    final after = [
      _game('g-2', owners: [_owner('ce-9', memberId: 'm-9')]),
      _game('g-3'),
      _game('g-4'),
    ];
    await pool.replaceGamePool(_kHouseholdId, before);

    final seen = <List<GamePoolGame>?>[];
    final sub = pool.watchGamePool(_kHouseholdId).listen(seen.add);
    addTearDown(sub.cancel);
    await pumpEventQueue();

    await pool.replaceGamePool(_kHouseholdId, after);
    await pumpEventQueue();

    expect(seen, isNotEmpty);
    expect(seen.first, before);
    expect(seen.last, after);
    // A watcher never sees a mix of the two.
    expect(seen, everyElement(anyOf(equals(before), equals(after))));
  });

  test('a replace that throws part-way leaves the old game pool', () async {
    final before = [_game('g-1'), _game('g-2')];
    await pool.replaceGamePool(_kHouseholdId, before);
    final readBefore = await db
        .select(db.householdGamePoolReadsTable)
        .getSingle();
    clock.current = DateTime.utc(2026, 12, 3);

    // The third write repeats the first game's key, which the database
    // refuses after the old rows are deleted and two new ones written.
    await expectLater(
      pool.replaceGamePool(_kHouseholdId, [
        _game('g-7'),
        _game('g-8'),
        _game('g-7', title: 'Again'),
      ]),
      throwsA(_primaryKeyViolation),
    );

    expect(await pool.watchGamePool(_kHouseholdId).first, before);
    expect(
      await db.select(db.householdGamePoolReadsTable).getSingle(),
      readBefore,
    );
  });

  test(
    'a replace whose owners repeat an entry leaves the old game pool',
    () async {
      final before = [_game('g-1')];
      await pool.replaceGamePool(_kHouseholdId, before);

      await expectLater(
        pool.replaceGamePool(_kHouseholdId, [
          _game('g-2', owners: [_owner('ce-1'), _owner('ce-1')]),
        ]),
        throwsA(_primaryKeyViolation),
      );

      expect(await pool.watchGamePool(_kHouseholdId).first, before);
    },
  );

  test("another viewer's game pool is never read", () async {
    final other = HouseholdGamePoolRepositoryImpl(
      db,
      userId: _kOtherUserId,
      clock: clock,
    );
    addTearDown(other.onDispose);
    final mine = [_game('g-1')];
    final theirs = [_game('g-2'), _game('g-3')];

    await pool.replaceGamePool(_kHouseholdId, mine);
    expect(await other.watchGamePool(_kHouseholdId).first, isNull);

    await other.replaceGamePool(_kHouseholdId, theirs);
    expect(await pool.watchGamePool(_kHouseholdId).first, mine);
    expect(await other.watchGamePool(_kHouseholdId).first, theirs);

    await other.clearGamePool(_kHouseholdId);
    expect(await pool.watchGamePool(_kHouseholdId).first, mine);
    expect(await other.watchGamePool(_kHouseholdId).first, isNull);
  });

  test('each household keeps its own game pool', () async {
    await _seedHousehold(db, 'h-2');
    final first = [_game('g-1')];
    final second = [_game('g-1'), _game('g-2')];

    await pool.replaceGamePool(_kHouseholdId, first);
    await pool.replaceGamePool('h-2', second);
    await pool.clearGamePool('h-2');

    expect(await pool.watchGamePool(_kHouseholdId).first, first);
    expect(await pool.watchGamePool('h-2').first, isNull);
  });

  test('clear leaves null', () async {
    await pool.replaceGamePool(_kHouseholdId, [_game('g-1'), _game('g-2')]);

    final seen = <List<GamePoolGame>?>[];
    final sub = pool.watchGamePool(_kHouseholdId).listen(seen.add);
    addTearDown(sub.cancel);
    await pumpEventQueue();

    await pool.clearGamePool(_kHouseholdId);
    await pumpEventQueue();

    expect(seen.last, isNull);
    expect(await db.select(db.householdGamePoolReadsTable).get(), isEmpty);
    expect(await db.select(db.householdGamePoolGamesTable).get(), isEmpty);
    expect(await db.select(db.householdGamePoolOwnersTable).get(), isEmpty);
  });

  test(
    'deleting the household deletes every game pool stored for it',
    () async {
      final other = HouseholdGamePoolRepositoryImpl(
        db,
        userId: _kOtherUserId,
        clock: clock,
      );
      addTearDown(other.onDispose);
      await pool.replaceGamePool(_kHouseholdId, [_game('g-1')]);
      await other.replaceGamePool(_kHouseholdId, [_game('g-1')]);

      await (db.delete(
        db.householdsTable,
      )..where((t) => t.id.equals(_kHouseholdId))).go();

      expect(await db.select(db.householdGamePoolReadsTable).get(), isEmpty);
      expect(await db.select(db.householdGamePoolGamesTable).get(), isEmpty);
      expect(await db.select(db.householdGamePoolOwnersTable).get(), isEmpty);
    },
  );

  test('disposal closes a live watch and refuses writes', () async {
    var done = false;
    Object? error;
    final sub = pool
        .watchGamePool(_kHouseholdId)
        .listen(
          (_) {},
          onError: (Object e) => error = e,
          onDone: () {
            done = true;
          },
        );
    addTearDown(sub.cancel);
    await pumpEventQueue();

    await pool.onDispose();
    await pumpEventQueue();

    expect(done, isTrue);
    expect(error, isNull);
    await expectLater(
      pool.replaceGamePool(_kHouseholdId, const []),
      throwsStateError,
    );
    await expectLater(pool.clearGamePool(_kHouseholdId), throwsStateError);
  });
}
