import 'dart:math';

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
const _kHouseholds = ['h-1', 'h-2'];
const _kPlatformGames = ['pg-1', 'pg-2'];
const _kReasons = <String?>['Too long', '  Spoilers  ', '   ', null, 'x'];

/// How many walks, and how long each is. Each walk is seeded with its
/// number, which its test's name and every failure carry.
const _kWalks = 12;
const _kSteps = 40;

/// One queued op as the walk expects it: for an op of the entry's own, its
/// kind and the id it names; for an exclusion or a restore, everything it
/// sends.
typedef _Queued = ({String id, String kind, String entryId, String? sends});

/// What the walk knows of one platform game's entry.
class _Entry {
  _Entry(this.id);

  /// The id the entry is stored and queued under.
  String id;

  /// Whether the server holds it: its add has landed.
  bool landed = false;

  /// Whether it is removed here, its removal queued.
  bool removed = false;

  /// The queue id of the entry add still outstanding for it, if any: its
  /// first add, or one adding it again over its removal.
  String? addId;
}

/// A random walk over the real collection and collection sharing
/// repositories on one database, against the walk's own record of what each
/// move does (#493).
///
/// The moves: add an entry here, or again over its removal; exclude it from a
/// household; set or clear the reason; put it back; land its add under a new
/// id; discard its add; remove it. The clock moves on before each.
///
/// After each move the walk checks, against its record alone, never the
/// repositories' reads:
/// - the ops queued, in queue order, each naming the id its entry has now,
///   and each exclusion sending exactly the reason it was made with;
/// - the excluded games stored, by household and entry, with their reasons;
/// - each entry's id, whether it is removed, and whether it is dirty, which
///   an exclusion never makes it.
void main() {
  for (var seed = 1; seed <= _kWalks; seed++) {
    test('walk $seed', () => _walk(seed));
  }
}

Future<void> _walk(int seed) async {
  final random = Random(seed);
  final db = inMemoryServerDatabase();
  final clock = FixedClockService(DateTime.utc(2026, 12, 3, 9));
  final queue = SyncQueueRepositoryImpl(
    db,
    clock,
    userId: _kUserId,
    localNowUtc: clock.nowUtc,
  );
  final repo = GameCollectionRepositoryImpl(
    db: db,
    syncQueue: queue,
    currentUserId: _kUserId,
    clock: clock,
  );
  final sharing = CollectionSharingRepositoryImpl(
    db,
    userId: _kUserId,
    syncQueue: queue,
    clock: clock,
  );
  addTearDown(() async {
    await sharing.onDispose();
    await repo.onDispose();
    await queue.onDispose();
    await db.close();
  });

  final memberOf = <String, String>{};
  for (final (i, platformGameId) in _kPlatformGames.indexed) {
    // Another reader keeps the game cached when the walk's entry on it goes.
    await seedPlatformGame(
      db,
      id: platformGameId,
      gameId: 'game-$i',
      readableBy: _kOtherUserId,
    );
  }
  final at = clock.current;
  for (final householdId in _kHouseholds) {
    await db
        .into(db.householdsTable)
        .insert(
          HouseholdsTableCompanion.insert(
            id: householdId,
            name: householdId,
            createdAt: at,
            updatedAt: at,
          ),
        );
    final memberId = 'm-$householdId';
    memberOf[householdId] = memberId;
    await db
        .into(db.householdMembersTable)
        .insert(
          HouseholdMembersTableCompanion.insert(
            id: memberId,
            userId: _kUserId,
            householdId: householdId,
            createdAt: at,
            updatedAt: at,
          ),
        );
  }

  // The walk's record.
  final entries = <String, _Entry>{};
  final queued = <_Queued>[];
  final excluded = <(String, String), String?>{};
  var landings = 0;
  final log = <String>[];

  String exclusionSends({required bool sendsReason, String? reason}) =>
      sendsReason ? 'reason: $reason' : 'no reason';

  _Queued ownOp(String id, String kind, String entryId) =>
      (id: id, kind: kind, entryId: entryId, sends: null);

  /// What the exclusions and restores still queued for [entryId] in
  /// [householdId] leave of its row: none, unless the last is an exclusion,
  /// with the reason the last one sent since the last restore. Nothing in
  /// this walk is settled, so the server holds no exclusion to keep.
  bool leftExcluded(String householdId, String entryId) {
    final ops = [
      for (final op in queued)
        if (op.entryId == entryId &&
            op.sends != null &&
            op.kind.endsWith(householdId))
          op,
    ];
    return ops.isNotEmpty && ops.last.kind.startsWith('exclude');
  }

  String? reasonLeft(String householdId, String entryId) {
    String? reason;
    for (final op in queued) {
      if (op.entryId != entryId || !op.kind.endsWith(householdId)) continue;
      if (op.kind.startsWith('restore')) reason = null;
      if (op.sends case final sends? when sends.startsWith('reason: ')) {
        final sent = sends.substring('reason: '.length);
        reason = sent == 'null' ? null : sent;
      }
    }
    return reason;
  }

  String describe() => 'seed $seed, after:\n  ${log.join('\n  ')}';

  Future<void> check() async {
    final why = describe();
    // The queue.
    final actual = <_Queued>[];
    for (final entry in await queue.getOutstandingEntries()) {
      final op = entry.operation;
      actual.add(switch (op) {
        ExcludeGameOperation(:final householdId, :final collectionEntryId) => (
          id: entry.id,
          kind: 'exclude $householdId',
          entryId: collectionEntryId,
          sends: exclusionSends(
            sendsReason: op.sendsReason,
            reason: op.reason,
          ),
        ),
        RestoreExcludedGameOperation(
          :final householdId,
          :final collectionEntryId,
        ) =>
          (
            id: entry.id,
            kind: 'restore $householdId',
            entryId: collectionEntryId,
            sends: 'restore',
          ),
        _ => ownOp(entry.id, op.runtimeType.toString(), op.collectionEntryId!),
      });
    }
    expect(actual, queued, reason: why);

    // The excluded games.
    final rows = {
      for (final row in await db.select(db.householdExcludedGamesTable).get())
        (row.householdId, row.collectionEntryId): (
          row.state,
          row.reason,
          row.excludedAt,
        ),
    };
    expect(rows, {
      for (final MapEntry(key: (householdId, entryId), value: reason)
          in excluded.entries)
        (householdId, entryId): (
          ExcludedGameState.waitingToExclude.name,
          reason,
          null,
        ),
    }, reason: why);
    // The record agrees with itself: each game it holds excluded is what
    // the ops it holds queued leave.
    for (final householdId in _kHouseholds) {
      for (final entry in entries.values) {
        final key = (householdId, entry.id);
        expect(
          excluded.containsKey(key),
          leftExcluded(householdId, entry.id),
          reason: 'the walk itself, $key; $why',
        );
        if (excluded.containsKey(key)) {
          expect(excluded[key], reasonLeft(householdId, entry.id), reason: why);
        }
      }
    }
    for (final householdId in _kHouseholds) {
      final shown = await sharing.watchExcludedGames(householdId).first;
      final expected = {
        for (final (h, entryId) in excluded.keys)
          if (h == householdId) entryId,
      };
      expect(
        shown?.map((game) => game.collectionEntryId).toSet(),
        expected.isEmpty ? null : expected,
        reason: '$householdId; $why',
      );
    }

    // The entries.
    final stored = {
      for (final row in await db.select(db.gameCollectionsTable).get())
        row.id: (row.deletedAt != null, row.isDirty),
    };
    expect(stored, {
      for (final entry in entries.values)
        entry.id: (
          entry.removed,
          queued.any((op) => op.entryId == entry.id && op.sends == null),
        ),
    }, reason: why);
  }

  Future<void> park(String id) async {
    final entry = (await queue.getEntry(id))!;
    if (!entry.isStuck) await queue.park(id, error: 'rejected: 400');
  }

  /// The entry as the picker offers it: only its id and platform game are
  /// read.
  GameCollectionListItem itemOf(String platformGameId, _Entry entry) =>
      GameCollectionListItem(
        entry: GameCollection(
          id: entry.id,
          userId: _kUserId,
          platformGameId: platformGameId,
          medium: GameMedium.physical,
          createdAt: at,
          updatedAt: at,
        ),
        gameId: 'game-${_kPlatformGames.indexOf(platformGameId)}',
        title: platformGameId,
        platformName: 'Tabletop',
      );

  /// Whether [move] changes anything for [entry] in [householdId]: the
  /// cases the moves below leave alone are not offered.
  bool applies(int move, _Entry? entry, String householdId) {
    final excludedThere =
        entry != null && excluded.containsKey((householdId, entry.id));
    return switch (move) {
      0 =>
        entry == null || (entry.landed && entry.removed && entry.addId == null),
      1 => entry != null && !entry.removed && !excludedThere,
      2 || 3 => excludedThere,
      4 => entry != null && !entry.landed && entry.addId != null,
      5 => entry != null && entry.addId != null,
      6 => entry != null && !entry.removed,
      _ => false,
    };
  }

  for (var step = 0; step < _kSteps; step++) {
    clock.current = clock.current.add(
      Duration(milliseconds: 1 + random.nextInt(5000)),
    );
    // Only moves that change something: each step counts.
    final options = [
      for (final platformGameId in _kPlatformGames)
        for (final householdId in _kHouseholds)
          for (var move = 0; move < 7; move++)
            if (applies(move, entries[platformGameId], householdId))
              (move, platformGameId, householdId),
    ];
    final (move, platformGameId, householdId) =
        options[random.nextInt(options.length)];
    final entry = entries[platformGameId];
    try {
      switch (move) {
        case 0: // Add, or add again over a removal.
          if (entry == null) {
            final added = await repo.addToCollection(
              platformGameId: platformGameId,
              medium: GameMedium.physical,
            );
            final made = _Entry(added.entry.id)
              ..addId = added.queued.single.syncQueueId;
            entries[platformGameId] = made;
            queued.add(
              ownOp(made.addId!, 'AddToCollectionOperation', made.id),
            );
            log.add('add $platformGameId as ${made.id}');
          } else if (entry.landed && entry.removed && entry.addId == null) {
            final added = await repo.addToCollection(
              platformGameId: platformGameId,
              medium: GameMedium.physical,
            );
            expect(added.entry.id, entry.id, reason: describe());
            entry
              ..removed = false
              ..addId = added.queued.single.syncQueueId;
            queued.add(
              ownOp(entry.addId!, 'AddToCollectionOperation', entry.id),
            );
            log.add('add ${entry.id} again');
          }
        case 1: // Exclude.
          if (entry == null || entry.removed) break;
          final made = await sharing.excludeGames(householdId, [
            itemOf(platformGameId, entry),
          ]);
          final key = (householdId, entry.id);
          if (excluded.containsKey(key)) {
            expect(made, isEmpty, reason: describe());
          } else {
            excluded[key] = null;
            queued.add((
              id: made.single.syncQueueId,
              kind: 'exclude $householdId',
              entryId: entry.id,
              sends: exclusionSends(sendsReason: false),
            ));
          }
          log.add('exclude ${entry.id} from $householdId');
        case 2: // Set or clear the reason.
          if (entry == null) break;
          final key = (householdId, entry.id);
          if (!excluded.containsKey(key)) break;
          final given = _kReasons[random.nextInt(_kReasons.length)];
          final made = await sharing.setExclusionReason(
            householdId,
            entry.id,
            given,
          );
          final trimmed = given?.trim();
          final reason = trimmed == null || trimmed.isEmpty ? null : trimmed;
          excluded[key] = reason;
          queued.add((
            id: made.syncQueueId,
            kind: 'exclude $householdId',
            entryId: entry.id,
            sends: exclusionSends(sendsReason: true, reason: reason),
          ));
          log.add('reason of ${entry.id} in $householdId: $reason');
        case 3: // Put it back.
          if (entry == null) break;
          final key = (householdId, entry.id);
          if (!excluded.containsKey(key)) break;
          final made = await sharing.restoreExcludedGame(householdId, entry.id);
          excluded.remove(key);
          queued.add((
            id: made.syncQueueId,
            kind: 'restore $householdId',
            entryId: entry.id,
            sends: 'restore',
          ));
          log.add('put ${entry.id} back in $householdId');
        case 4: // Its first add lands, under a new id.
          if (entry == null || entry.landed || entry.addId == null) break;
          final addId = entry.addId!;
          if ((await queue.getEntry(addId))!.isStuck) {
            expect(await queue.retry(addId), isTrue, reason: describe());
          }
          expect(await queue.claim(addId), isTrue, reason: describe());
          final serverId = 'srv-${++landings}';
          await repo.reconcileFromServer(
            GameCollection(
              id: serverId,
              userId: _kUserId,
              platformGameId: platformGameId,
              medium: GameMedium.physical,
              createdAt: clock.current,
              updatedAt: clock.current,
            ).snapshot,
            completedSyncQueueId: addId,
          );
          final from = entry.id;
          queued.removeWhere((op) => op.id == addId);
          for (final (i, op) in queued.indexed) {
            if (op.entryId != from) continue;
            queued[i] = (
              id: op.id,
              kind: op.kind,
              entryId: serverId,
              sends: op.sends,
            );
          }
          for (final householdId in _kHouseholds) {
            if (excluded.containsKey((householdId, from))) {
              excluded[(householdId, serverId)] = excluded.remove((
                householdId,
                from,
              ));
            }
          }
          entry
            ..id = serverId
            ..landed = true
            ..addId = null;
          log.add('add of $from lands as $serverId');
        case 5: // Its add is discarded.
          if (entry == null || entry.addId == null) break;
          final addId = entry.addId!;
          await park(addId);
          expect(
            await repo.discardQueuedOp(addId),
            isTrue,
            reason: describe(),
          );
          if (!entry.landed) {
            // The entry was never on the server: everything of it goes.
            queued.removeWhere((op) => op.entryId == entry.id);
            excluded.removeWhere((key, _) => key.$2 == entry.id);
            entries.remove(platformGameId);
            log.add('discard the add of ${entry.id}, which goes');
          } else {
            // Added again over its removal: what was queued for it since
            // goes, and it is removed again, as that removal left it.
            final at = queued.indexWhere((op) => op.id == addId);
            final doomed = [
              for (final op in queued.skip(at))
                if (op.entryId == entry.id) op,
            ];
            queued.removeWhere(doomed.contains);
            for (final householdId in _kHouseholds) {
              final key = (householdId, entry.id);
              if (leftExcluded(householdId, entry.id)) {
                excluded[key] = reasonLeft(householdId, entry.id);
              } else {
                excluded.remove(key);
              }
            }
            entry
              ..removed = true
              ..addId = null;
            log.add('discard the re-add of ${entry.id}, back to removed');
          }
        case 6: // Remove it.
          if (entry == null || entry.removed) break;
          final made = await repo.removeFromCollection(entry.id);
          entry.removed = true;
          queued.add(
            ownOp(made!.syncQueueId, 'RemoveFromCollectionOperation', entry.id),
          );
          log.add('remove ${entry.id}');
      }
    } on TestFailure {
      rethrow;
    } on Object catch (error, stackTrace) {
      fail('move $move threw $error; ${describe()}\n$stackTrace');
    }
    await check();
  }
}
