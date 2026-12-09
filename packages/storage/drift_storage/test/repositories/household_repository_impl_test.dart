import 'package:drift/drift.dart' show Value;
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/household_game_pool_repository_impl.dart';
import 'package:drift_storage/src/repositories/household_repository_impl.dart';
import 'package:drift_storage/src/repositories/sync_queue_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/repositories.dart' show HouseholdRosterWrite;
import 'package:models/domain.dart';

import '../support/fixed_clock.dart';

// ── Fixtures ─────────────────────────────────────────────────────────────────

const _kUserId = 'user-abc';
const _kOtherUserId = 'user-other';

Future<void> _seedHousehold(
  ServerDatabase db, {
  required String id,
  String name = 'Test Household',
  DateTime? deletedAt,
  DateTime? createdAt,
}) async {
  final now = createdAt ?? DateTime.now().toUtc();
  await db
      .into(db.householdsTable)
      .insert(
        HouseholdsTableCompanion.insert(
          id: id,
          name: name,
          deletedAt: Value(deletedAt),
          createdAt: now,
          updatedAt: now,
        ),
      );
}

Future<void> _seedMember(
  ServerDatabase db, {
  required String id,
  required String userId,
  required String householdId,
  String? roleName,
}) async {
  final now = DateTime.now().toUtc();
  await db
      .into(db.householdMembersTable)
      .insert(
        HouseholdMembersTableCompanion.insert(
          id: id,
          userId: userId,
          householdId: householdId,
          roleName: Value(roleName),
          createdAt: now,
          updatedAt: now,
        ),
      );
}

// ── Tests ────────────────────────────────────────────────────────────────────

void main() {
  late ServerDatabase db;
  late HouseholdRepositoryImpl repo;

  setUp(() {
    db = inMemoryServerDatabase();
    final clock = FixedClockService(DateTime.utc(2024, 1, 15, 10, 30));
    repo = HouseholdRepositoryImpl(
      db: db,
      currentUserId: () => _kUserId,
      syncQueue: SyncQueueRepositoryImpl(db, clock, userId: _kUserId),
      clock: clock,
    );
  });

  tearDown(() async => db.close());

  group('HouseholdRepositoryImpl', () {
    group('getHouseholds()', () {
      test('returns only households the current user is a member of', () async {
        await _seedHousehold(db, id: 'h-1', name: 'Mine');
        await _seedHousehold(db, id: 'h-2', name: 'Not Mine');
        await _seedMember(db, id: 'm-1', userId: _kUserId, householdId: 'h-1');
        await _seedMember(
          db,
          id: 'm-2',
          userId: _kOtherUserId,
          householdId: 'h-2',
        );

        final households = await repo.getHouseholds();
        expect(households, hasLength(1));
        expect(households.single.id, equals('h-1'));
      });

      test('excludes tombstoned households', () async {
        final now = DateTime.now().toUtc();
        await _seedHousehold(
          db,
          id: 'h-1',
          name: 'Mine (deleted)',
          deletedAt: now,
        );
        await _seedMember(db, id: 'm-1', userId: _kUserId, householdId: 'h-1');

        expect(await repo.getHouseholds(), isEmpty);
      });

      test(
        'returns empty when user is not a member of any household',
        () async {
          await _seedHousehold(db, id: 'h-1');
          // No membership for _kUserId.
          expect(await repo.getHouseholds(), isEmpty);
        },
      );

      // #269. There was no ORDER BY here at all, so the list rendered in
      // SQLite's natural order and could reshuffle on any upsert — a
      // list-screen bug independent of which order wins.
      test('orders by name, case-insensitively', () async {
        await _seedHousehold(db, id: 'h-1', name: 'banana');
        await _seedHousehold(db, id: 'h-2', name: 'Apple');
        await _seedHousehold(db, id: 'h-3', name: 'Cherry');
        for (final (i, h) in ['h-1', 'h-2', 'h-3'].indexed) {
          await _seedMember(db, id: 'm-$i', userId: _kUserId, householdId: h);
        }

        final names = (await repo.getHouseholds()).map((h) => h.name).toList();
        // Not ['Apple', 'Cherry', 'banana'] — that is what a raw byte-wise
        // sort gives, and it reads as broken to anyone scanning the list.
        expect(names, equals(['Apple', 'banana', 'Cherry']));
      });

      test('breaks a name tie on createdAt, oldest first', () async {
        // The tiebreak is deliberately NOT the id: a cuid2 sorts by an
        // opaque token nobody can predict, which is arbitrary order wearing
        // determinism (#269).
        await _seedHousehold(
          db,
          id: 'h-newer',
          name: 'Game Night',
          createdAt: DateTime.utc(2026, 3),
        );
        await _seedHousehold(
          db,
          id: 'h-older',
          name: 'Game Night',
          createdAt: DateTime.utc(2026),
        );
        await _seedMember(
          db,
          id: 'm-1',
          userId: _kUserId,
          householdId: 'h-newer',
        );
        await _seedMember(
          db,
          id: 'm-2',
          userId: _kUserId,
          householdId: 'h-older',
        );

        final ids = (await repo.getHouseholds()).map((h) => h.id).toList();
        expect(ids, equals(['h-older', 'h-newer']));
      });

      test('breaks a name tie within one millisecond oldest first '
          '(#441)', () async {
        // As ISO-8601 text the earlier stamp is written `…00.345Z` and the
        // later `…00.345001Z`, which sorts first as text.
        await _seedHousehold(
          db,
          id: 'h-earlier',
          name: 'Game Night',
          createdAt: DateTime.utc(2026, 10, 7, 12, 0, 0, 345),
        );
        await _seedHousehold(
          db,
          id: 'h-later',
          name: 'Game Night',
          createdAt: DateTime.utc(2026, 10, 7, 12, 0, 0, 345, 1),
        );
        for (final (i, h) in ['h-earlier', 'h-later'].indexed) {
          await _seedMember(db, id: 'm-$i', userId: _kUserId, householdId: h);
        }

        final ids = (await repo.getHouseholds()).map((h) => h.id).toList();
        expect(ids, equals(['h-earlier', 'h-later']));
      });
    });

    group('getHousehold()', () {
      test('returns the household when the user is a member', () async {
        await _seedHousehold(db, id: 'h-1', name: 'Mine');
        await _seedMember(db, id: 'm-1', userId: _kUserId, householdId: 'h-1');

        final h = await repo.getHousehold('h-1');
        expect(h, isNotNull);
        expect(h!.name, equals('Mine'));
      });

      test('returns null when the user is not a member', () async {
        await _seedHousehold(db, id: 'h-1');
        await _seedMember(
          db,
          id: 'm-1',
          userId: _kOtherUserId,
          householdId: 'h-1',
        );

        expect(await repo.getHousehold('h-1'), isNull);
      });

      test('returns null when the household does not exist', () async {
        expect(await repo.getHousehold('nonexistent'), isNull);
      });

      test(
        'returns null for a tombstoned household even when user is a member',
        () async {
          final now = DateTime.now().toUtc();
          await _seedHousehold(db, id: 'h-1', name: 'Removed', deletedAt: now);
          await _seedMember(
            db,
            id: 'm-1',
            userId: _kUserId,
            householdId: 'h-1',
          );

          expect(await repo.getHousehold('h-1'), isNull);
        },
      );
    });

    group('getMembers()', () {
      test('returns all members when the current '
          'user is a member of the household', () async {
        await _seedHousehold(db, id: 'h-1');
        await _seedMember(
          db,
          id: 'm-1',
          userId: _kUserId,
          householdId: 'h-1',
          roleName: 'HouseholdOwner',
        );
        await _seedMember(
          db,
          id: 'm-2',
          userId: _kOtherUserId,
          householdId: 'h-1',
          roleName: 'HouseholdMember',
        );

        final members = await repo.getMembers('h-1');
        expect(members, hasLength(2));
        expect(
          members.map((m) => m.userId),
          unorderedEquals([_kUserId, _kOtherUserId]),
        );
      });

      test(
        'returns empty when the current user is NOT a member of the household '
        '(boundary enforcement — see class doc TODO for the planned '
        'visibility-field exception)',
        () async {
          await _seedHousehold(db, id: 'h-1');
          await _seedMember(
            db,
            id: 'm-other',
            userId: _kOtherUserId,
            householdId: 'h-1',
            roleName: 'HouseholdOwner',
          );
          await _seedMember(
            db,
            id: 'm-third',
            userId: 'user-third',
            householdId: 'h-1',
          );

          expect(await repo.getMembers('h-1'), isEmpty);
        },
      );

      test('returns empty when the household has no rows at all', () async {
        expect(await repo.getMembers('nonexistent'), isEmpty);
      });

      test('returns empty for a tombstoned household '
          'even when the current user is a member', () async {
        final now = DateTime.now().toUtc();
        await _seedHousehold(db, id: 'h-1', name: 'Removed', deletedAt: now);
        await _seedMember(
          db,
          id: 'm-1',
          userId: _kUserId,
          householdId: 'h-1',
          roleName: 'HouseholdOwner',
        );
        await _seedMember(
          db,
          id: 'm-2',
          userId: _kOtherUserId,
          householdId: 'h-1',
        );

        expect(await repo.getMembers('h-1'), isEmpty);
      });
    });

    group('getCurrentUserMember()', () {
      test(
        'returns the member record for the current user in the household',
        () async {
          await _seedHousehold(db, id: 'h-1');
          await _seedMember(
            db,
            id: 'm-1',
            userId: _kUserId,
            householdId: 'h-1',
            roleName: 'HouseholdOwner',
          );
          await _seedMember(
            db,
            id: 'm-2',
            userId: _kOtherUserId,
            householdId: 'h-1',
            roleName: 'HouseholdMember',
          );

          final me = await repo.getCurrentUserMember('h-1');
          expect(me, isNotNull);
          expect(me!.id, equals('m-1'));
          expect(me.userId, equals(_kUserId));
          expect(me.role, equals(HouseholdRole.householdOwner));
        },
      );

      test('returns null when the user is not a member', () async {
        await _seedHousehold(db, id: 'h-1');
        await _seedMember(
          db,
          id: 'm-other',
          userId: _kOtherUserId,
          householdId: 'h-1',
        );

        expect(await repo.getCurrentUserMember('h-1'), isNull);
      });

      test('returns null when the household does not exist', () async {
        expect(await repo.getCurrentUserMember('nonexistent'), isNull);
      });
    });

    group('cacheHousehold()', () {
      test('upserts a household', () async {
        final now = DateTime.now().toUtc();
        final h = Household(
          id: 'h-1',
          name: 'Cached',
          createdAt: now,
          updatedAt: now,
        );

        await repo.cacheHousehold(h);

        // Make the user a member so getHousehold can see it through
        // the inner-join filter.
        await _seedMember(db, id: 'm-1', userId: _kUserId, householdId: 'h-1');

        final retrieved = await repo.getHousehold('h-1');
        expect(retrieved, isNotNull);
        expect(retrieved!.name, equals('Cached'));
      });

      group('member invite policy (#476)', () {
        Household household({
          String name = 'Cached',
          HouseholdSettings? settings,
        }) {
          final at = DateTime.utc(2024, 1, 15, 10, 30);
          return Household(
            id: 'h-1',
            name: name,
            settings: settings,
            createdAt: at,
            updatedAt: at,
          );
        }

        setUp(() async {
          await _seedHousehold(db, id: 'h-1');
          await _seedMember(
            db,
            id: 'm-1',
            userId: _kUserId,
            householdId: 'h-1',
          );
        });

        test('a cached policy reads back', () async {
          await repo.cacheHousehold(
            household(
              settings: const HouseholdSettings(
                memberInvitePolicy: MemberInvitePolicy.off,
              ),
            ),
          );

          final read = await repo.getHousehold('h-1');
          expect(
            read?.settings?.memberInvitePolicy,
            equals(MemberInvitePolicy.off),
          );
        });

        test('a household written without settings keeps the cached '
            'policy', () async {
          await repo.cacheHousehold(
            household(
              settings: const HouseholdSettings(
                memberInvitePolicy: MemberInvitePolicy.needsApproval,
              ),
            ),
          );

          // The create answer carries no settings, and neither does an
          // older server. Neither may wipe what a list read cached.
          await repo.cacheHousehold(household(name: 'Renamed'));

          final read = await repo.getHousehold('h-1');
          expect(read?.name, equals('Renamed'));
          expect(
            read?.settings?.memberInvitePolicy,
            equals(MemberInvitePolicy.needsApproval),
          );
        });

        test('an unknown policy round-trips as unknown', () async {
          await repo.cacheHousehold(
            household(
              settings: const HouseholdSettings(
                memberInvitePolicy: MemberInvitePolicy.unknown,
              ),
            ),
          );

          final read = await repo.getHousehold('h-1');
          expect(
            read?.settings?.memberInvitePolicy,
            equals(MemberInvitePolicy.unknown),
          );
        });

        test('a household never given settings reads with none', () async {
          await repo.cacheHousehold(household());

          final read = await repo.getHousehold('h-1');
          expect(read, isNotNull);
          expect(read!.settings, isNull);
        });

        test('a roster write carries the policy', () async {
          // The hydrate's write: the list read is where a policy first
          // reaches the cache.
          await repo.cacheHouseholdWithRoster(
            household(
              settings: const HouseholdSettings(
                memberInvitePolicy: MemberInvitePolicy.direct,
              ),
            ),
            const [],
          );

          final read = await repo.getHousehold('h-1');
          expect(
            read?.settings?.memberInvitePolicy,
            equals(MemberInvitePolicy.direct),
          );
        });
      });

      group('reach and language (#123)', () {
        const portuguese = LanguageTagRef(
          id: 'lang-pt-br',
          tag: 'pt-BR',
          name: 'Portuguese (Brazil)',
        );

        Household household({
          String name = 'Cached',
          Reach reach = Reach.unknown,
          String? languageTagId,
          LanguageTagRef? language,
          HouseholdSettings? settings,
        }) {
          final at = DateTime.utc(2024, 1, 15, 10, 30);
          return Household(
            id: 'h-1',
            name: name,
            reach: reach,
            languageTagId: languageTagId,
            language: language,
            settings: settings,
            createdAt: at,
            updatedAt: at,
          );
        }

        Future<HouseholdsTableData> row() => (db.select(
          db.householdsTable,
        )..where((t) => t.id.equals('h-1'))).getSingle();

        setUp(() async {
          await _seedHousehold(db, id: 'h-1');
          await _seedMember(
            db,
            id: 'm-1',
            userId: _kUserId,
            householdId: 'h-1',
          );
        });

        test('every ladder rung round-trips', () async {
          for (final rung in Reach.ladder) {
            await repo.cacheHousehold(
              household(
                reach: rung,
                settings: HouseholdSettings(
                  memberInvitePolicy: MemberInvitePolicy.direct,
                  gamePoolReach: rung,
                ),
              ),
            );

            final read = await repo.getHousehold('h-1');
            expect(read?.reach, equals(rung), reason: '$rung');
            expect(
              read?.settings?.gamePoolReach,
              equals(rung),
              reason: '$rung',
            );
            // Held as the wire name, which the server and a later build
            // both read.
            final stored = await row();
            expect(stored.reach, equals(rung.toWire()));
            expect(stored.gamePoolReach, equals(rung.toWire()));
          }
        });

        test('an unknown reach reads back unknown', () async {
          await repo.cacheHousehold(
            household(
              reach: Reach.friends,
              settings: const HouseholdSettings(
                memberInvitePolicy: MemberInvitePolicy.direct,
                gamePoolReach: Reach.friends,
              ),
            ),
          );
          await repo.cacheHousehold(
            household(
              settings: const HouseholdSettings(
                memberInvitePolicy: MemberInvitePolicy.direct,
              ),
            ),
          );

          final read = await repo.getHousehold('h-1');
          expect(read?.reach, equals(Reach.unknown));
          expect(read?.settings?.gamePoolReach, equals(Reach.unknown));
          // Unknown has no wire name, so it is held as null.
          final stored = await row();
          expect(stored.reach, isNull);
          expect(stored.gamePoolReach, isNull);
        });

        test('a read with a language object stores its id, tag and '
            'name', () async {
          await repo.cacheHousehold(
            household(languageTagId: portuguese.id, language: portuguese),
          );

          final read = await repo.getHousehold('h-1');
          expect(read?.languageTagId, equals(portuguese.id));
          expect(read?.language, equals(portuguese));
        });

        test('a read with no language clears all three', () async {
          await repo.cacheHousehold(
            household(languageTagId: portuguese.id, language: portuguese),
          );
          await repo.cacheHousehold(household());

          final read = await repo.getHousehold('h-1');
          expect(read?.languageTagId, isNull);
          expect(read?.language, isNull);
          final stored = await row();
          expect(stored.languageTagId, isNull);
          expect(stored.languageTag, isNull);
          expect(stored.languageName, isNull);
        });

        test('an answer naming the cached language id without the object '
            'keeps the tag and name', () async {
          await repo.cacheHousehold(
            household(languageTagId: portuguese.id, language: portuguese),
          );

          // What an update answers: the id, without the object.
          await repo.cacheHousehold(
            household(name: 'Renamed', languageTagId: portuguese.id),
          );

          final read = await repo.getHousehold('h-1');
          expect(read?.name, equals('Renamed'));
          expect(read?.languageTagId, equals(portuguese.id));
          expect(read?.language, equals(portuguese));
        });

        test('a roster write naming the cached language id without the object '
            'keeps the tag and name', () async {
          await repo.cacheHousehold(
            household(languageTagId: portuguese.id, language: portuguese),
          );

          // The hydrate's write, from an answer that names the id only.
          await repo.cacheHouseholdWithRoster(
            household(name: 'Renamed', languageTagId: portuguese.id),
            const [],
          );

          final read = await repo.getHousehold('h-1');
          expect(read?.name, equals('Renamed'));
          expect(read?.languageTagId, equals(portuguese.id));
          expect(read?.language, equals(portuguese));
        });

        test('an answer naming a different language id without the object '
            'keeps the id and drops the name', () async {
          await repo.cacheHousehold(
            household(languageTagId: portuguese.id, language: portuguese),
          );

          await repo.cacheHousehold(household(languageTagId: 'lang-de'));

          final read = await repo.getHousehold('h-1');
          expect(read?.languageTagId, equals('lang-de'));
          expect(read?.language, isNull);
          final stored = await row();
          expect(stored.languageTag, isNull);
          expect(stored.languageName, isNull);
        });

        test('a household with no settings leaves the cached game pool '
            'reach', () async {
          await repo.cacheHousehold(
            household(
              settings: const HouseholdSettings(
                memberInvitePolicy: MemberInvitePolicy.direct,
                gamePoolReach: Reach.friends,
              ),
            ),
          );

          // The create answer carries no settings.
          await repo.cacheHousehold(household(name: 'Renamed'));

          final read = await repo.getHousehold('h-1');
          expect(read?.name, equals('Renamed'));
          expect(read?.settings?.gamePoolReach, equals(Reach.friends));
        });
      });
    });

    group('cacheMember() / cacheMembers()', () {
      test('cacheMember persists a single row and reads it back', () async {
        await _seedHousehold(db, id: 'h-1');
        final now = DateTime.now().toUtc();

        await repo.cacheMember(
          HouseholdMember(
            id: 'm-1',
            userId: _kUserId,
            householdId: 'h-1',
            role: HouseholdRole.householdOwner,
            createdAt: now,
            updatedAt: now,
          ),
        );

        final me = await repo.getCurrentUserMember('h-1');
        expect(me, isNotNull);
        expect(me!.id, equals('m-1'));
        expect(me.role, equals(HouseholdRole.householdOwner));
        expect(me.collectionSharing, isTrue);
      });

      test(
        'cacheMember upserts on conflicting id (second cacheMember wins)',
        () async {
          await _seedHousehold(db, id: 'h-1');
          final now = DateTime.now().toUtc();

          await repo.cacheMember(
            HouseholdMember(
              id: 'm-1',
              userId: _kUserId,
              householdId: 'h-1',
              role: HouseholdRole.householdMember,
              createdAt: now,
              updatedAt: now,
            ),
          );

          // Promote the same member to owner. id, userId,
          // householdId are unchanged; only role and collectionSharing
          // differ. The upsert path must pick up the new values.
          await repo.cacheMember(
            HouseholdMember(
              id: 'm-1',
              userId: _kUserId,
              householdId: 'h-1',
              role: HouseholdRole.householdOwner,
              createdAt: now,
              updatedAt: now,
            ),
          );

          final me = await repo.getCurrentUserMember('h-1');
          expect(me, isNotNull);
          expect(me!.role, equals(HouseholdRole.householdOwner));
          expect(me.collectionSharing, isTrue);
        },
      );

      test(
        'cacheMember round-trips every HouseholdRole through the wire bridge',
        () async {
          // The repo persists `role` via the static _encodeRole
          // switch (HouseholdRole -> 'HouseholdOwner' /
          // 'HouseholdAdmin' / 'HouseholdMember' / 'HouseholdGuest'
          // / 'Unknown') and reads it back via _decodeRole. Both
          // must agree across every variant.
          //
          // Note on HouseholdRole.unknown: per the _encodeRole
          // dartdoc, the bridge collapses unknown server-defined
          // role names to 'Unknown' on the way out, so the original
          // custom name from the server is intentionally lost in
          // round-trip. The test still covers `unknown` because
          // _decodeRole('Unknown') is the inverse and a regression
          // there would silently demote unknown roles to null.
          await _seedHousehold(db, id: 'h-1');
          final now = DateTime.now().toUtc();

          for (final role in HouseholdRole.values) {
            // Fresh user id per role so we don't collide with the
            // (householdId, userId) unique index.
            final userId = 'user-${role.name}';
            await repo.cacheMember(
              HouseholdMember(
                id: 'm-${role.name}',
                userId: userId,
                householdId: 'h-1',
                role: role,
                createdAt: now,
                updatedAt: now,
              ),
            );
          }

          // Make the current user a member so getMembers will
          // surface the full roster through the boundary gate.
          await repo.cacheMember(
            HouseholdMember(
              id: 'm-mine',
              userId: _kUserId,
              householdId: 'h-1',
              createdAt: now,
              updatedAt: now,
            ),
          );

          final members = await repo.getMembers('h-1');
          // 5 role variants + the current user's row = 6 rows.
          expect(members, hasLength(HouseholdRole.values.length + 1));

          for (final role in HouseholdRole.values) {
            final m = members.firstWhere(
              (m) => m.userId == 'user-${role.name}',
            );
            expect(
              m.role,
              equals(role),
              reason: 'role round-trip failed for HouseholdRole.${role.name}',
            );
          }
        },
      );

      test('cacheMember stores null role and reads it back as null', () async {
        // Role is nullable in the model (e.g., a transient
        // invitee with no role pinned yet). _encodeRole and
        // _decodeRole both short-circuit on null without touching
        // the 'Unknown' bridge.
        await _seedHousehold(db, id: 'h-1');
        final now = DateTime.now().toUtc();

        await repo.cacheMember(
          HouseholdMember(
            id: 'm-1',
            userId: _kUserId,
            householdId: 'h-1',
            createdAt: now,
            updatedAt: now,
          ),
        );

        final me = await repo.getCurrentUserMember('h-1');
        expect(me, isNotNull);
        expect(me!.role, isNull);
      });

      test('cacheMembers persists multiple rows in one batch', () async {
        await _seedHousehold(db, id: 'h-1');
        final now = DateTime.now().toUtc();

        await repo.cacheMembers([
          HouseholdMember(
            id: 'm-mine',
            userId: _kUserId,
            householdId: 'h-1',
            role: HouseholdRole.householdOwner,
            createdAt: now,
            updatedAt: now,
          ),
          HouseholdMember(
            id: 'm-other',
            userId: _kOtherUserId,
            householdId: 'h-1',
            role: HouseholdRole.householdMember,
            createdAt: now,
            updatedAt: now,
          ),
          HouseholdMember(
            id: 'm-third',
            userId: 'user-third',
            householdId: 'h-1',
            role: HouseholdRole.householdGuest,
            createdAt: now,
            updatedAt: now,
          ),
        ]);

        final members = await repo.getMembers('h-1');
        expect(members, hasLength(3));
        expect(
          members.map((m) => m.userId),
          unorderedEquals([_kUserId, _kOtherUserId, 'user-third']),
        );
      });

      test(
        'cacheMembers upserts mixed new + existing rows on conflict',
        () async {
          // Realistic flow: server returns an initial roster, then a
          // corrected version where the existing m-mine's role
          // changed AND a new m-third was added. The batch must
          // apply both writes correctly under the
          // (householdId, userId) unique index.
          await _seedHousehold(db, id: 'h-1');
          final now = DateTime.now().toUtc();

          await repo.cacheMember(
            HouseholdMember(
              id: 'm-mine',
              userId: _kUserId,
              householdId: 'h-1',
              role: HouseholdRole.householdMember,
              createdAt: now,
              updatedAt: now,
            ),
          );

          await repo.cacheMembers([
            HouseholdMember(
              id: 'm-mine',
              userId: _kUserId,
              householdId: 'h-1',
              role: HouseholdRole.householdOwner,
              createdAt: now,
              updatedAt: now,
            ),
            HouseholdMember(
              id: 'm-third',
              userId: 'user-third',
              householdId: 'h-1',
              role: HouseholdRole.householdGuest,
              createdAt: now,
              updatedAt: now,
            ),
          ]);

          final members = await repo.getMembers('h-1');
          expect(members, hasLength(2));

          final me = members.firstWhere((m) => m.userId == _kUserId);
          expect(me.role, equals(HouseholdRole.householdOwner));

          final third = members.firstWhere((m) => m.userId == 'user-third');
          expect(third.role, equals(HouseholdRole.householdGuest));
        },
      );

      test('cacheMember replaces a synthesized owner row when the server row '
          'carries a different id (#267)', () async {
        // Same collision as the batch writer below, through the
        // single-row path. `cacheMember` is the writer a role change's
        // answer goes through (#480, #122), so it must resolve the
        // (householdId, userId) index too — not the primary key.
        await _seedHousehold(db, id: 'h-1');
        final now = DateTime.now().toUtc();

        await _seedMember(
          db,
          id: 'local-owner-cuid',
          userId: _kUserId,
          householdId: 'h-1',
          roleName: 'HouseholdOwner',
        );

        await repo.cacheMember(
          HouseholdMember(
            id: 'server-member-id',
            userId: _kUserId,
            householdId: 'h-1',
            role: HouseholdRole.householdOwner,
            createdAt: now,
            updatedAt: now,
          ),
        );

        final members = await repo.getMembers('h-1');
        expect(members, hasLength(1));
        expect(members.single.id, equals('server-member-id'));
      });

      test('cacheMembers replaces a synthesized owner row when the server row '
          'carries a different id (#267)', () async {
        // The create flow synthesizes an owner member row with a
        // CLIENT-generated id, and reconcileCreatedHousehold
        // deliberately keeps that id (this upsert is what replaces
        // it). So the server's row for the same (householdId, userId)
        // arrives under a DIFFERENT id — which collides with the
        // (householdId, userId) unique index, not with the primary key.
        // Resolving conflicts on the primary key alone makes this an
        // insert failure and kills the hydrate on the common path.
        await _seedHousehold(db, id: 'h-1');
        final now = DateTime.now().toUtc();

        await _seedMember(
          db,
          id: 'local-owner-cuid',
          userId: _kUserId,
          householdId: 'h-1',
          roleName: 'HouseholdOwner',
        );

        await repo.cacheMembers([
          HouseholdMember(
            id: 'server-member-id',
            userId: _kUserId,
            householdId: 'h-1',
            role: HouseholdRole.householdOwner,
            createdAt: now,
            updatedAt: now,
          ),
        ]);

        final members = await repo.getMembers('h-1');
        expect(members, hasLength(1));
        expect(members.single.id, equals('server-member-id'));
        expect(members.single.role, equals(HouseholdRole.householdOwner));
      });

      test('cacheMember is user-agnostic (caches a row for a different user, '
          'boundary gate prevents read leakage)', () async {
        // The repo is scoped to _kUserId, but the cache writers
        // accept payloads the server has already auth-filtered.
        // A member row for another user can legitimately land in
        // the local cache (e.g., friend-graph queries) — the
        // read-side boundary in _membersQuery is what prevents
        // non-members from seeing it. This test pins both halves
        // of that design: the write is accepted, the read is
        // gated.
        await _seedHousehold(db, id: 'h-1');
        final now = DateTime.now().toUtc();

        await repo.cacheMember(
          HouseholdMember(
            id: 'm-other',
            userId: _kOtherUserId,
            householdId: 'h-1',
            role: HouseholdRole.householdOwner,
            createdAt: now,
            updatedAt: now,
          ),
        );

        // Boundary gate fires — no row for _kUserId means the
        // roster is invisible through the public read API.
        expect(await repo.getMembers('h-1'), isEmpty);
        expect(await repo.getCurrentUserMember('h-1'), isNull);

        // But the row IS present in the raw cache, ready to be
        // unlocked when _kUserId joins.
        final rawRows = await db.select(db.householdMembersTable).get();
        expect(rawRows, hasLength(1));
        expect(rawRows.single.userId, equals(_kOtherUserId));
        expect(rawRows.single.roleName, equals('HouseholdOwner'));
      });
    });

    group('updateCachedMembers() (#478)', () {
      HouseholdMember member(
        String id,
        String userId,
        HouseholdRole role, {
        String householdId = 'h-1',
      }) {
        final now = DateTime.now().toUtc();
        return HouseholdMember(
          id: id,
          userId: userId,
          householdId: householdId,
          role: role,
          createdAt: now,
          updatedAt: now,
        );
      }

      test(
        'updateCachedMembers writes over both sides of a transfer',
        () async {
          await _seedHousehold(db, id: 'h-1');
          await _seedMember(
            db,
            id: 'm-me-1',
            userId: _kUserId,
            householdId: 'h-1',
            roleName: 'HouseholdOwner',
          );
          await _seedMember(
            db,
            id: 'm-other-1',
            userId: _kOtherUserId,
            householdId: 'h-1',
            roleName: 'HouseholdMember',
          );

          await repo.updateCachedMembers([
            member('m-other-1', _kOtherUserId, HouseholdRole.householdOwner),
            member('m-me-1', _kUserId, HouseholdRole.householdAdmin),
          ]);

          final roster = await repo.getMembers('h-1');
          expect(
            {for (final m in roster) m.userId: m.role},
            equals({
              _kUserId: HouseholdRole.householdAdmin,
              _kOtherUserId: HouseholdRole.householdOwner,
            }),
          );
        },
      );

      test('updateCachedMembers adds no row for a member not cached', () async {
        // The same user is cached in h-2 only: the match is on the pair, so
        // nothing is added to h-1 for them.
        await _seedHousehold(db, id: 'h-1');
        await _seedHousehold(db, id: 'h-2');
        await _seedMember(
          db,
          id: 'm-me-1',
          userId: _kUserId,
          householdId: 'h-1',
          roleName: 'HouseholdOwner',
        );
        await _seedMember(
          db,
          id: 'm-other-2',
          userId: _kOtherUserId,
          householdId: 'h-2',
          roleName: 'HouseholdMember',
        );

        await repo.updateCachedMembers([
          member('m-other-1', _kOtherUserId, HouseholdRole.householdOwner),
          member('m-never', 'user-never-cached', HouseholdRole.householdMember),
        ]);

        final rows = await db.select(db.householdMembersTable).get();
        expect(
          {for (final r in rows) r.id: (r.householdId, r.roleName)},
          equals({
            'm-me-1': ('h-1', 'HouseholdOwner'),
            'm-other-2': ('h-2', 'HouseholdMember'),
          }),
        );
      });

      test('a transfer answer that lands after the viewer left does not bring '
          'the household back', () async {
        // Leave's answer deletes the viewer's own row, and an older
        // transfer's answer names the viewer as its previous owner.
        await _seedHousehold(db, id: 'h-1');
        await _seedMember(
          db,
          id: 'm-me-1',
          userId: _kUserId,
          householdId: 'h-1',
          roleName: 'HouseholdOwner',
        );
        await _seedMember(
          db,
          id: 'm-other-1',
          userId: _kOtherUserId,
          householdId: 'h-1',
          roleName: 'HouseholdMember',
        );

        await repo.removeCachedMember('h-1', _kUserId);
        await repo.updateCachedMembers([
          member('m-other-1', _kOtherUserId, HouseholdRole.householdOwner),
          member('m-me-1', _kUserId, HouseholdRole.householdAdmin),
        ]);

        expect(await repo.getHousehold('h-1'), isNull);
        expect(await repo.getHouseholds(), isEmpty);
        final rows = await db.select(db.householdMembersTable).get();
        expect({
          for (final r in rows) r.id: r.roleName,
        }, equals({'m-other-1': 'HouseholdOwner'}));
      });

      test("updateCachedMembers replaces a synthesized owner row's id, as "
          'the upserts do (#267)', () async {
        await _seedHousehold(db, id: 'h-1');
        await _seedMember(
          db,
          id: 'local-owner-cuid',
          userId: _kUserId,
          householdId: 'h-1',
          roleName: 'HouseholdOwner',
        );

        await repo.updateCachedMembers([
          member('server-member-id', _kUserId, HouseholdRole.householdAdmin),
        ]);

        final members = await repo.getMembers('h-1');
        expect(members, hasLength(1));
        expect(members.single.id, equals('server-member-id'));
        expect(members.single.role, equals(HouseholdRole.householdAdmin));
      });
    });

    group('removeCachedMember() (#480)', () {
      test('removeCachedMember deletes only that member', () async {
        // The same user belongs to both households: the delete is keyed on
        // the pair, so removing them from h-1 must leave their h-2 row.
        await _seedHousehold(db, id: 'h-1');
        await _seedHousehold(db, id: 'h-2');
        await _seedMember(
          db,
          id: 'm-me-1',
          userId: _kUserId,
          householdId: 'h-1',
          roleName: 'HouseholdOwner',
        );
        await _seedMember(
          db,
          id: 'm-other-1',
          userId: _kOtherUserId,
          householdId: 'h-1',
          roleName: 'HouseholdMember',
        );
        await _seedMember(
          db,
          id: 'm-other-2',
          userId: _kOtherUserId,
          householdId: 'h-2',
          roleName: 'HouseholdMember',
        );

        await repo.removeCachedMember('h-1', _kOtherUserId);

        final remaining = await db.select(db.householdMembersTable).get();
        expect(
          remaining.map((r) => r.id),
          unorderedEquals(['m-me-1', 'm-other-2']),
        );
        final roster = await repo.getMembers('h-1');
        expect(roster.map((m) => m.userId), equals([_kUserId]));
      });

      test('removeCachedMember on a member not cached does nothing', () async {
        await _seedHousehold(db, id: 'h-1');
        await _seedMember(
          db,
          id: 'm-me-1',
          userId: _kUserId,
          householdId: 'h-1',
          roleName: 'HouseholdOwner',
        );

        await repo.removeCachedMember('h-1', 'user-never-cached');
        await repo.removeCachedMember('h-unknown', _kUserId);

        final remaining = await db.select(db.householdMembersTable).get();
        expect(remaining.map((r) => r.id), equals(['m-me-1']));
      });

      test("removeCachedMember ignores the household's sync flags", () async {
        // The flags guard the household's own fields against a server copy.
        // This applies the server's answer about one member, so a household
        // with a pending change loses the row all the same.
        await _seedHousehold(db, id: 'h-1');
        await (db.update(db.householdsTable)..where((t) => t.id.equals('h-1')))
            .write(const HouseholdsTableCompanion(isDirty: Value(true)));
        await _seedMember(
          db,
          id: 'm-me-1',
          userId: _kUserId,
          householdId: 'h-1',
          roleName: 'HouseholdOwner',
        );
        await _seedMember(
          db,
          id: 'm-other-1',
          userId: _kOtherUserId,
          householdId: 'h-1',
          roleName: 'HouseholdMember',
        );

        await repo.removeCachedMember('h-1', _kOtherUserId);

        final remaining = await db.select(db.householdMembersTable).get();
        expect(remaining.map((r) => r.id), equals(['m-me-1']));
      });
    });

    group('watchHouseholds()', () {
      test('emits only households the user is a member of', () async {
        await _seedHousehold(db, id: 'h-1');
        await _seedHousehold(db, id: 'h-2');
        await _seedMember(db, id: 'm-1', userId: _kUserId, householdId: 'h-1');
        await _seedMember(
          db,
          id: 'm-2',
          userId: _kOtherUserId,
          householdId: 'h-2',
        );

        await expectLater(repo.watchHouseholds().take(1), emits(hasLength(1)));
      });

      test('excludes tombstoned households', () async {
        final now = DateTime.now().toUtc();
        await _seedHousehold(db, id: 'h-1', deletedAt: now);
        await _seedMember(db, id: 'm-1', userId: _kUserId, householdId: 'h-1');

        await expectLater(repo.watchHouseholds().take(1), emits(isEmpty));
      });

      // The list screen's reactivity claim, end to end (#269): "create
      // writes locally, so the list updates with no refetch and no manual
      // invalidation". Every other watch test seeds rows through the table
      // directly, which exercises drift's stream but not the path the
      // create FAB actually takes — the transactional write plus enqueue.
      test('a local create reaches an open watch, with no refetch', () async {
        final arrived = expectLater(
          repo.watchHouseholds(),
          emitsThrough(
            predicate<List<Household>>(
              (households) => households.any(
                (h) => h.name == 'Sunday Crew' && h.isLocalOnly,
              ),
              'contains the locally-created household, flagged local-only',
            ),
          ),
        );

        await repo.create(name: 'Sunday Crew');

        await arrived;
      });

      // Same order as getHouseholds() — they share one selectable, and a
      // screen that reads the stream must not disagree with a screen that
      // reads the future (#269).
      test('emits in the same order getHouseholds() returns', () async {
        await _seedHousehold(db, id: 'h-1', name: 'zulu');
        await _seedHousehold(db, id: 'h-2', name: 'Alpha');
        await _seedMember(db, id: 'm-1', userId: _kUserId, householdId: 'h-1');
        await _seedMember(db, id: 'm-2', userId: _kUserId, householdId: 'h-2');

        await expectLater(
          repo.watchHouseholds().take(1),
          emits(
            isA<List<Household>>().having(
              (l) => l.map((h) => h.name).toList(),
              'names',
              equals(['Alpha', 'zulu']),
            ),
          ),
        );
      });
    });

    group('watchMembers()', () {
      test(
        'emits an empty list when the current user is not a member',
        () async {
          await _seedHousehold(db, id: 'h-1');
          await _seedMember(
            db,
            id: 'm-other',
            userId: _kOtherUserId,
            householdId: 'h-1',
          );

          await expectLater(repo.watchMembers('h-1').take(1), emits(isEmpty));
        },
      );

      test(
        'emits the full member list when the current user is a member',
        () async {
          await _seedHousehold(db, id: 'h-1');
          await _seedMember(
            db,
            id: 'm-1',
            userId: _kUserId,
            householdId: 'h-1',
            roleName: 'HouseholdOwner',
          );
          await _seedMember(
            db,
            id: 'm-2',
            userId: _kOtherUserId,
            householdId: 'h-1',
            roleName: 'HouseholdMember',
          );

          await expectLater(
            repo.watchMembers('h-1').take(1),
            emits(hasLength(2)),
          );
        },
      );

      test('emits an empty list for a tombstoned household '
          'even when the current user is a member', () async {
        final now = DateTime.now().toUtc();
        await _seedHousehold(db, id: 'h-1', name: 'Removed', deletedAt: now);
        await _seedMember(
          db,
          id: 'm-1',
          userId: _kUserId,
          householdId: 'h-1',
          roleName: 'HouseholdOwner',
        );
        await _seedMember(
          db,
          id: 'm-2',
          userId: _kOtherUserId,
          householdId: 'h-1',
        );

        await expectLater(repo.watchMembers('h-1').take(1), emits(isEmpty));
      });

      test(
        'transitions from empty to full list when the current user joins',
        () async {
          // Reactive form of the boundary check: the watch stream
          // updates automatically when the membership changes.
          // Initial state: only _kOtherUserId is a member, so the
          // current user sees empty. After _kUserId joins, the next
          // emission contains both members.
          await _seedHousehold(db, id: 'h-1');
          await _seedMember(
            db,
            id: 'm-other',
            userId: _kOtherUserId,
            householdId: 'h-1',
            roleName: 'HouseholdOwner',
          );

          final futureEmissions = repo.watchMembers('h-1').take(2).toList();
          await pumpEventQueue();

          await _seedMember(
            db,
            id: 'm-mine',
            userId: _kUserId,
            householdId: 'h-1',
            roleName: 'HouseholdMember',
          );

          final emissions = await futureEmissions.timeout(
            const Duration(seconds: 5),
          );
          expect(emissions, hasLength(2));
          expect(emissions[0], isEmpty);
          expect(emissions[1], hasLength(2));
          expect(
            emissions[1].map((m) => m.userId),
            unorderedEquals([_kUserId, _kOtherUserId]),
          );
        },
      );
    });

    // #492: a household's game pool is the viewer's own copy, and goes when
    // their membership or the household does.
    group('game pool purges (#492)', () {
      late FixedClockService clock;
      late HouseholdGamePoolRepositoryImpl myPool;
      late HouseholdGamePoolRepositoryImpl otherPool;

      setUp(() {
        clock = FixedClockService(DateTime.utc(2026, 12, 2, 18));
        myPool = HouseholdGamePoolRepositoryImpl(
          db,
          userId: _kUserId,
          clock: clock,
        );
        otherPool = HouseholdGamePoolRepositoryImpl(
          db,
          userId: _kOtherUserId,
          clock: clock,
        );
      });

      tearDown(() async {
        await myPool.onDispose();
        await otherPool.onDispose();
      });

      const games = [
        GamePoolGame(
          gameId: 'g-1',
          title: 'Brass',
          owners: [
            GamePoolOwner(
              memberId: 'm-other',
              userId: _kOtherUserId,
              collectionEntryId: 'ce-1',
              platformId: 'plat-tabletop',
              platformName: 'Tabletop',
            ),
          ],
        ),
      ];

      Future<void> seedShared(String householdId) async {
        await _seedHousehold(db, id: householdId);
        await _seedMember(
          db,
          id: 'm-me-$householdId',
          userId: _kUserId,
          householdId: householdId,
        );
        await _seedMember(
          db,
          id: 'm-other-$householdId',
          userId: _kOtherUserId,
          householdId: householdId,
        );
        await myPool.replaceGamePool(householdId, games);
        await otherPool.replaceGamePool(householdId, games);
      }

      test("purgeHouseholdsAbsentFrom removes the viewer's game pool for a "
          'household it purges', () async {
        await seedShared('h-gone');
        await seedShared('h-kept');
        final purgeable = await repo.purgeableMemberships();

        final purged = await repo.purgeHouseholdsAbsentFrom({
          'h-kept',
        }, purgeable: purgeable);

        expect(purged, {'h-gone'});
        expect(await myPool.watchGamePool('h-gone').first, isNull);
        expect(await myPool.watchGamePool('h-kept').first, games);
        // The other user is still a member, so theirs stays.
        expect(await otherPool.watchGamePool('h-gone').first, games);
      });

      test('purgeHouseholdsAbsentFrom removes every game pool of a household '
          'it deletes', () async {
        await _seedHousehold(db, id: 'h-gone');
        await _seedMember(
          db,
          id: 'm-me',
          userId: _kUserId,
          householdId: 'h-gone',
        );
        await _seedMember(
          db,
          id: 'm-other',
          userId: _kOtherUserId,
          householdId: 'h-gone',
        );
        await myPool.replaceGamePool('h-gone', games);
        await otherPool.replaceGamePool('h-gone', games);
        // Cached for a user with no member row left, as when their removal
        // landed elsewhere and left the copy.
        await (db.delete(
          db.householdMembersTable,
        )..where((t) => t.id.equals('m-other'))).go();
        final purgeable = await repo.purgeableMemberships();

        await repo.purgeHouseholdsAbsentFrom(const {}, purgeable: purgeable);

        expect(
          await db.select(db.householdsTable).get(),
          isEmpty,
        );
        expect(
          await db.select(db.householdGamePoolReadsTable).get(),
          isEmpty,
        );
        expect(
          await db.select(db.householdGamePoolGamesTable).get(),
          isEmpty,
        );
        expect(
          await db.select(db.householdGamePoolOwnersTable).get(),
          isEmpty,
        );
      });

      test("removeCachedMember removes the viewer's game pool for that "
          'household', () async {
        await seedShared('h-1');
        await seedShared('h-2');

        await repo.removeCachedMember('h-1', _kUserId);

        expect(await myPool.watchGamePool('h-1').first, isNull);
        expect(await myPool.watchGamePool('h-2').first, games);
        expect(await otherPool.watchGamePool('h-1').first, games);
      });

      test("removeCachedMember for another member leaves the viewer's game "
          'pool', () async {
        await seedShared('h-1');

        await repo.removeCachedMember('h-1', _kOtherUserId);

        expect(await myPool.watchGamePool('h-1').first, games);
        // Theirs goes with their membership.
        expect(await otherPool.watchGamePool('h-1').first, isNull);
      });

      Household household(String id) => Household(
        id: id,
        name: 'Household $id',
        createdAt: DateTime.utc(2026, 12),
        updatedAt: DateTime.utc(2026, 12),
      );

      HouseholdMember member(String householdId, String id, String userId) =>
          HouseholdMember(
            id: id,
            userId: userId,
            householdId: householdId,
            role: HouseholdRole.householdMember,
            createdAt: DateTime.utc(2026, 12),
            updatedAt: DateTime.utc(2026, 12),
          );

      test('a roster write that no longer lists another member removes their '
          "game pool and keeps the viewer's", () async {
        await seedShared('h-1');
        await seedShared('h-2');

        final write = await repo.cacheHouseholdWithRoster(household('h-1'), [
          member('h-1', 'm-me-h-1', _kUserId),
        ]);

        expect(write, HouseholdRosterWrite.replaced);
        expect(await otherPool.watchGamePool('h-1').first, isNull);
        expect(await myPool.watchGamePool('h-1').first, games);
        // Their membership of another household stands, and so does its copy.
        expect(await otherPool.watchGamePool('h-2').first, games);
      });

      test('a roster write that keeps every member, or is only merged, '
          'removes no game pool', () async {
        await seedShared('h-1');

        await repo.cacheHouseholdWithRoster(household('h-1'), [
          member('h-1', 'm-me-h-1', _kUserId),
          member('h-1', 'm-other-h-1', _kOtherUserId),
        ]);
        // Leaves the viewer out, so it is merged and deletes no one.
        final merged = await repo.cacheHouseholdWithRoster(household('h-1'), [
          member('h-1', 'm-other-h-1', _kOtherUserId),
        ]);

        expect(merged, HouseholdRosterWrite.merged);
        expect(await myPool.watchGamePool('h-1').first, games);
        expect(await otherPool.watchGamePool('h-1').first, games);
      });

      test('discarding a local-only create leaves no game pool rows and no FK '
          'failure', () async {
        final queue = SyncQueueRepositoryImpl(db, clock, userId: _kUserId);
        final local = HouseholdRepositoryImpl(
          db: db,
          currentUserId: () => _kUserId,
          syncQueue: queue,
          clock: clock,
        );
        addTearDown(local.onDispose);
        final created = await local.create(name: 'Smiths');
        final householdId = created.household.id;
        await _seedMember(
          db,
          id: 'm-other',
          userId: _kOtherUserId,
          householdId: householdId,
        );
        await myPool.replaceGamePool(householdId, games);
        await otherPool.replaceGamePool(householdId, games);
        await queue.park(created.syncQueueId, error: 'rejected: 400');

        expect(await local.discardQueuedOp(created.syncQueueId), isTrue);

        expect(await db.select(db.householdsTable).get(), isEmpty);
        expect(
          await db.select(db.householdGamePoolReadsTable).get(),
          isEmpty,
        );
        expect(
          await db.select(db.householdGamePoolGamesTable).get(),
          isEmpty,
        );
        expect(
          await db.select(db.householdGamePoolOwnersTable).get(),
          isEmpty,
        );
      });
    });

    // #493: a sharing change waiting for the server lives on the viewer's own
    // member row, and their excluded games hang off that row. No roster or
    // member write may touch the first, or delete and re-insert the row,
    // which would take the second with it.
    group('collection sharing on the member row (#493)', () {
      final at = DateTime.utc(2026, 12, 3);

      Household household() =>
          Household(id: 'h-1', name: 'Smiths', createdAt: at, updatedAt: at);

      HouseholdMember member(
        String id,
        String userId, {
        bool collectionSharing = true,
        HouseholdRole role = HouseholdRole.householdMember,
        DateTime? updatedAt,
      }) => HouseholdMember(
        id: id,
        userId: userId,
        householdId: 'h-1',
        collectionSharing: collectionSharing,
        role: role,
        createdAt: at,
        // Later than the seeded rows' wall-clock stamp unless a test says
        // otherwise, as a fresh read is.
        updatedAt: updatedAt ?? DateTime.now().toUtc(),
      );

      Future<void> setPending(String memberId, {required bool? to}) =>
          (db.update(
            db.householdMembersTable,
          )..where((t) => t.id.equals(memberId))).write(
            HouseholdMembersTableCompanion(
              pendingCollectionSharing: Value(to),
            ),
          );

      Future<Map<String, (bool, bool?)>> columns() async => {
        for (final row in await db.select(db.householdMembersTable).get())
          row.id: (row.collectionSharing, row.pendingCollectionSharing),
      };

      Future<void> seedExcluded(String memberId, String entryId) => db
          .into(db.householdExcludedGamesTable)
          .insert(
            HouseholdExcludedGamesTableCompanion.insert(
              memberId: memberId,
              householdId: 'h-1',
              collectionEntryId: entryId,
              gameId: 'g-$entryId',
              title: 'Game $entryId',
              platformGameId: 'pg-$entryId',
              state: 'excluded',
            ),
          );

      Future<Map<String, String>> excluded() async => {
        for (final row in await db.select(db.householdExcludedGamesTable).get())
          row.collectionEntryId: row.memberId,
      };

      setUp(() async {
        await _seedHousehold(db, id: 'h-1');
        await _seedMember(db, id: 'm-me', userId: _kUserId, householdId: 'h-1');
        await _seedMember(
          db,
          id: 'm-other',
          userId: _kOtherUserId,
          householdId: 'h-1',
        );
      });

      test("the viewer's own row reads its waiting value, and another "
          "member's reads what is stored", () async {
        await setPending('m-me', to: false);
        // Written by the other user's own session on this device.
        await setPending('m-other', to: false);

        final mine = (await repo.getCurrentUserMember('h-1'))!;
        expect(
          (mine.collectionSharing, mine.collectionSharingWaiting),
          (
            false,
            true,
          ),
        );

        for (final members in [
          await repo.getMembers('h-1'),
          await repo.watchMembers('h-1').first,
        ]) {
          final byUser = {
            for (final m in members)
              m.userId: (m.collectionSharing, m.collectionSharingWaiting),
          };
          expect(byUser, {
            _kUserId: (false, true),
            _kOtherUserId: (true, false),
          });
        }
      });

      test('no member write touches a waiting value, and each writes the '
          'stored one', () async {
        await setPending('m-me', to: false);
        await setPending('m-other', to: true);
        const waiting = (me: false, other: true);

        Future<void> expectKept({required bool stored}) async {
          final now = await columns();
          expect(now['m-me'], (stored, waiting.me));
          expect(now['m-other']!.$2, waiting.other);
        }

        await repo.cacheMember(member('m-me', _kUserId));
        await expectKept(stored: true);
        await repo.cacheMembers([
          member('m-me', _kUserId, collectionSharing: false),
          member('m-other', _kOtherUserId),
        ]);
        await expectKept(stored: false);
        await repo.updateCachedMembers([member('m-me', _kUserId)]);
        await expectKept(stored: true);
        expect(
          await repo.cacheHouseholdWithRoster(household(), [
            member('m-me', _kUserId, collectionSharing: false),
            member('m-other', _kOtherUserId),
          ]),
          HouseholdRosterWrite.replaced,
        );
        await expectKept(stored: false);
        expect(
          await repo.cacheHouseholdWithRoster(household(), [
            member('m-other', _kOtherUserId, collectionSharing: false),
          ]),
          HouseholdRosterWrite.merged,
        );
        await expectKept(stored: false);
        await (db.update(db.householdsTable)..where((t) => t.id.equals('h-1')))
            .write(const HouseholdsTableCompanion(isDirty: Value(true)));
        expect(
          await repo.cacheHouseholdWithRoster(household(), [
            member('m-me', _kUserId),
          ]),
          HouseholdRosterWrite.held,
        );
        await expectKept(stored: false);

        // A member row a write inserts has none.
        await repo.cacheMember(member('m-new', 'user-new'));
        expect((await columns())['m-new'], (true, null));
      });

      test('a copy the server stamped earlier than the row keeps its '
          'collection sharing and stamp, and writes the rest', () async {
        // Both later than the seeded rows' stamp.
        final read = DateTime.now().toUtc().add(const Duration(minutes: 1));
        final landed = read.add(const Duration(minutes: 1));
        // The answer to a sharing change that landed after the read below.
        await repo.cacheMember(
          member('m-me', _kUserId, collectionSharing: false, updatedAt: landed),
        );
        // Each writer gets a role other than the one stored, so each shows
        // it writes the rest of the row.
        HouseholdMember older(HouseholdRole role) =>
            member('m-me', _kUserId, role: role, updatedAt: read);

        Future<void> expectKept(String writer, String role) async {
          final row = await (db.select(
            db.householdMembersTable,
          )..where((t) => t.id.equals('m-me'))).getSingle();
          expect(
            (row.collectionSharing, row.updatedAt, row.roleName),
            (false, landed, role),
            reason: writer,
          );
          final mine = (await repo.getCurrentUserMember('h-1'))!;
          expect(mine.collectionSharing, isFalse, reason: writer);
        }

        await repo.cacheMember(older(HouseholdRole.householdAdmin));
        await expectKept('cacheMember', 'HouseholdAdmin');
        await repo.cacheMembers([older(HouseholdRole.householdMember)]);
        await expectKept('cacheMembers', 'HouseholdMember');
        await repo.updateCachedMembers([older(HouseholdRole.householdAdmin)]);
        await expectKept('updateCachedMembers', 'HouseholdAdmin');
        expect(
          await repo.cacheHouseholdWithRoster(household(), [
            older(HouseholdRole.householdMember),
            member('m-other', _kOtherUserId),
          ]),
          HouseholdRosterWrite.replaced,
        );
        await expectKept('cacheHouseholdWithRoster', 'HouseholdMember');

        // A copy stamped the same, or later, is written whole.
        await repo.cacheMembers([
          member('m-me', _kUserId, updatedAt: landed),
        ]);
        expect((await columns())['m-me'], (true, null));
        final later = landed.add(const Duration(minutes: 1));
        await repo.cacheHouseholdWithRoster(household(), [
          member('m-me', _kUserId, collectionSharing: false, updatedAt: later),
          member('m-other', _kOtherUserId),
        ]);
        expect((await columns())['m-me'], (false, null));
      });

      test('a copy under another member id is written whole, however it '
          'is stamped', () async {
        // The row this device made for the household's creator, before the
        // server's copy of that membership arrived (#267).
        final made = DateTime.now().toUtc().add(const Duration(minutes: 5));
        await repo.cacheMember(
          member(
            'm-made-here',
            _kUserId,
            collectionSharing: false,
            updatedAt: made,
          ),
        );

        await repo.cacheMembers([
          member(
            'm-server',
            _kUserId,
            updatedAt: made.subtract(
              const Duration(minutes: 1),
            ),
          ),
        ]);

        final row = await (db.select(
          db.householdMembersTable,
        )..where((t) => t.userId.equals(_kUserId))).getSingle();
        expect((row.id, row.collectionSharing), ('m-server', true));
      });

      test("another member's older copy keeps the newer one's collection "
          'sharing too', () async {
        final read = DateTime.now().toUtc().add(const Duration(minutes: 1));
        final changed = read.add(const Duration(minutes: 1));
        await repo.cacheMembers([
          member(
            'm-other',
            _kOtherUserId,
            collectionSharing: false,
            updatedAt: changed,
          ),
        ]);

        await repo.cacheMembers([
          member('m-other', _kOtherUserId, updatedAt: read),
        ]);

        expect((await columns())['m-other'], (false, null));
      });

      test('a roster refresh keeps excluded games, and so does every other '
          "write of the viewer's row", () async {
        await seedExcluded('m-me', 'ce-1');
        await seedExcluded('m-other', 'ce-2');

        await repo.cacheHouseholdWithRoster(household(), [
          member('m-me', _kUserId),
          member('m-other', _kOtherUserId),
        ]);
        await repo.cacheMember(member('m-me', _kUserId));
        await repo.cacheMembers([member('m-me', _kUserId)]);
        await repo.updateCachedMembers([member('m-me', _kUserId)]);

        expect(await excluded(), {'ce-1': 'm-me', 'ce-2': 'm-other'});
      });

      test('a membership the server answers under a new id, as after a '
          'rejoin, keeps the roster write working, and its excluded games '
          'and waiting value follow it', () async {
        await seedExcluded('m-me', 'ce-1');
        await setPending('m-me', to: false);

        final write = await repo.cacheHouseholdWithRoster(household(), [
          member('m-me-rejoined', _kUserId),
          member('m-other', _kOtherUserId),
        ]);

        expect(write, HouseholdRosterWrite.replaced);
        expect(await excluded(), {'ce-1': 'm-me-rejoined'});
        expect((await columns())['m-me-rejoined'], (true, false));
        expect((await columns()).keys, isNot(contains('m-me')));
      });
    });
  });
}
