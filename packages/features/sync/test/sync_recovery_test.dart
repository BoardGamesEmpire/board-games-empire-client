import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/repositories.dart';
import 'package:logging/logging.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';
import 'package:sync_queue/sync_queue.dart';

import 'support/harness.dart';

class _MockQueue extends Mock implements SyncQueueRepository {}

class _MockCollection extends Mock implements GameCollectionRepository {}

class _MockHouseholds extends Mock implements HouseholdRepository {}

class _MockEvents extends Mock implements EventRepository {}

/// Retrying and discarding stuck ops (#190), over the real repositories and
/// sender with fake remotes.
void main() {
  late Harness h;
  late int collectionRefreshes;
  late int householdRefreshes;
  late int eventRefreshes;
  late List<String> excludedGamesRefreshes;
  late SyncQueueDrain drain;

  SyncRecovery recovery({bool withSharing = true}) => SyncRecovery(
    queue: h.queue,
    collection: h.collection,
    households: h.households,
    events: h.events,
    sharing: withSharing ? h.sharing : null,
    drain: drain.drainAfterChange,
    refreshCollection: () async => collectionRefreshes++,
    refreshHouseholds: () async => householdRefreshes++,
    refreshEvents: () async => eventRefreshes++,
    refreshExcludedGames: (householdId) async =>
        excludedGamesRefreshes.add(householdId),
  );

  setUp(() async {
    h = await Harness.open();
    drain = SyncQueueDrain(
      queue: h.queue,
      sender: h.sender,
      collection: h.collection,
      now: h.deviceNow,
    );
    collectionRefreshes = 0;
    householdRefreshes = 0;
    eventRefreshes = 0;
    excludedGamesRefreshes = [];
  });

  tearDown(() async {
    await drain.close();
    await h.close();
  });

  void refuseEverything() {
    h.householdRemote.respond = (_) =>
        throw const HouseholdRemotePermanentException('rejected: 400');
    h.collectionRemote
      ..respond = ((_) =>
          throw const GameCollectionRemotePermanentException('rejected: 400'))
      ..respondCopy = (_) =>
          throw const GameCollectionRemotePermanentException('rejected: 400');
    h.eventRemote.respond = (_) =>
        throw const EventCreateRefusedException('rejected: 403');
    h.sharingRemote.refuse = (_) =>
        throw const CollectionSharingPermanentException(
          'rejected: 400',
          statusCode: 400,
        );
  }

  void acceptEverything() {
    h.householdRemote.respond = (_) => serverHousehold();
    h.collectionRemote.respond = (_) => serverSnapshot();
    h.eventRemote.respond = (_) => (snapshot: serverEvent(), deletedAt: null);
    h.sharingRemote.refuse = null;
  }

  /// Sends [id] once while every send is refused, which parks it.
  Future<void> park(String id) async {
    refuseEverything();
    await h.sender.deliverEntry(await h.entry(id));
    expect((await h.entry(id)).isExhausted, isTrue);
  }

  /// A stuck entry whose payload no build can read.
  Future<String> garbledStuckEntry() async {
    final entry = await h.queue.enqueue(
      const CreateHouseholdOperation(localId: 'hh-local', name: 'HQ'),
    );
    await h.queue.park(entry.id, error: 'rejected: 400');
    await h.db.customStatement(
      'UPDATE sync_queue SET payload = ? WHERE id = ?',
      ['{not json', entry.id],
    );
    return entry.id;
  }

  group('watch', () {
    test('lists stuck ops in queue order, each with what it names', () async {
      final create = await h.queuedCreate(name: 'Smiths');
      final add = await h.queuedAdd();
      await h.queuedCreate(name: 'Still sending');
      await park(create.id);
      await park(add.id);

      final stuck = await recovery().watch().first;

      expect(stuck, [
        StuckSyncOp(
          entryId: create.id,
          kind: StuckSyncOpKind.createHousehold,
          subject: 'Smiths',
        ),
        StuckSyncOp(
          entryId: add.id,
          kind: StuckSyncOpKind.addToCollection,
          subject: 'Brass',
        ),
      ]);
    });

    test('names an update and a removal by their game', () async {
      await h.confirmedEntry();
      final update = await h.queuedRating(2);
      await park(update.id);
      await h.collection.removeFromCollection('gc-server');
      final remove = (await h.queue.getOutstandingEntries()).last;
      await park(remove.id);

      final stuck = await recovery().watch().first;

      expect(stuck.map((s) => (s.kind, s.subject)), [
        (StuckSyncOpKind.updateCollection, 'Brass'),
        (StuckSyncOpKind.removeFromCollection, 'Brass'),
      ]);
    });

    test("a stuck copy op is listed with its game's title (#1134)", () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd();
      await park(add.id);
      final removal = await h.queuedCopyRemoval('copy-first');
      await park(removal.id);

      final stuck = await recovery().watch().first;

      expect(stuck, [
        StuckSyncOp(
          entryId: add.id,
          kind: StuckSyncOpKind.addCopy,
          subject: 'Brass',
        ),
        StuckSyncOp(
          entryId: removal.id,
          kind: StuckSyncOpKind.removeCopy,
          subject: 'Brass',
        ),
      ]);
    });

    group("a stuck copy add says what tells it from the game's others", () {
      for (final (name, draft, detail) in [
        ('nothing was said of it', CopyDraft.empty, null),
        (
          'where it came from',
          const CopyDraft(acquiredFrom: ' A friend ', note: 'Sleeved'),
          'A friend',
        ),
        (
          "its note's first line, with nowhere it came from",
          const CopyDraft(note: '# Sleeved\nMissing the bird feeder'),
          '# Sleeved',
        ),
        (
          "its note's first line, where it came from being blank",
          const CopyDraft(acquiredFrom: '  ', note: 'Sleeved\r\nAnd more'),
          'Sleeved',
        ),
        (
          "its note's first line that says something",
          const CopyDraft(note: '\n  \n  Sleeved  \nAnd more'),
          'Sleeved',
        ),
        ('a blank note', const CopyDraft(note: ' \n '), null),
        (
          'its price, date and condition alone',
          CopyDraft(
            condition: GameCondition.poor,
            acquiredOn: PartialDate.year(1987),
            pricePaid: const Money(amount: 4999, currency: 'USD'),
            currentValue: const Money(amount: 12000, currency: 'USD'),
          ),
          null,
        ),
        (
          'a note of one long line, by as much as where from can be',
          CopyDraft(note: '🎲' * 10000),
          '${'🎲' * 200}…',
        ),
        (
          'a long note, cut by character as the user sees it',
          // 199 letters, then a family of three emoji joined by U+200D, which
          // runs from code point 200 to 204: kept whole, then cut after it.
          CopyDraft(
            note: '${'a' * 199}\u{1F468}\u200D\u{1F469}\u200D\u{1F467}bc',
          ),
          '${'a' * 199}\u{1F468}\u200D\u{1F469}\u200D\u{1F467}…',
        ),
      ]) {
        test(name, () async {
          await h.confirmedEntry();
          final add = await h.queuedCopyAdd(draft: draft);
          await park(add.id);

          final [stuck] = await recovery().watch().first;

          expect(stuck.kind, StuckSyncOpKind.addCopy);
          expect(stuck.subject, 'Brass');
          expect(stuck.detail, detail);
        });
      }

      test('so two with different details can be told apart', () async {
        await h.confirmedEntry();
        for (final from in ['A friend', 'A flea market']) {
          final add = await h.queuedCopyAdd(
            draft: CopyDraft(acquiredFrom: from),
          );
          await park(add.id);
        }

        final stuck = await recovery().watch().first;

        expect(stuck.map((s) => (s.kind, s.subject, s.detail)), [
          (StuckSyncOpKind.addCopy, 'Brass', 'A friend'),
          (StuckSyncOpKind.addCopy, 'Brass', 'A flea market'),
        ]);
        expect(
          const StuckSyncOp(
            entryId: 'q',
            kind: StuckSyncOpKind.addCopy,
            detail: 'A friend',
          ),
          isNot(
            const StuckSyncOp(
              entryId: 'q',
              kind: StuckSyncOpKind.addCopy,
              detail: 'A flea market',
            ),
          ),
        );
      });

      test('and no other op has one', () async {
        await h.confirmedEntry();
        final removal = await h.queuedCopyRemoval('copy-first');
        await park(removal.id);

        expect((await recovery().watch().first).single.detail, isNull);
      });

      test('and it reaches no log, and no object that prints itself', () async {
        const secrets = ['A flea market', 'bird feeder'];
        final lines = <String>[];
        final level = Logger.root.level;
        Logger.root.level = Level.ALL;
        final records = Logger.root.onRecord.listen(
          (record) => lines.add(
            '${record.message} ${record.object} ${record.error} '
            '${switch (record.object) {
              ContextLogMessage(:final context) => context,
              _ => '',
            }}',
          ),
        );
        addTearDown(() async {
          await records.cancel();
          Logger.root.level = level;
        });
        await h.confirmedEntry();
        final from = await h.queuedCopyAdd(
          draft: const CopyDraft(acquiredFrom: 'A flea market'),
        );
        final note = await h.queuedCopyAdd(
          draft: const CopyDraft(note: 'Missing the bird feeder'),
        );
        await park(from.id);
        await park(note.id);

        final bloc = StuckSyncOpsBloc(recovery: recovery());
        addTearDown(bloc.close);
        final printed = <String>[];
        final states = bloc.stream.listen((state) => printed.add('$state'));
        addTearDown(states.cancel);
        await pumpEventQueue();
        final listed = (bloc.state as StuckSyncOpsReady).ops;
        expect(listed.map((op) => op.detail), [
          'A flea market',
          'Missing the bird feeder',
        ]);

        // Refused again, unreachable, and discarded.
        bloc.add(StuckSyncOpsRetryRequested(from.id));
        await pumpEventQueue(times: 200);
        h.collectionRemote.respondCopy = (_) =>
            throw const GameCollectionRemoteTransientException('off');
        bloc.add(StuckSyncOpsRetryRequested(note.id));
        await pumpEventQueue(times: 200);
        await park(note.id);
        for (final add in [from, note]) {
          bloc.add(StuckSyncOpsDiscardRequested(add.id));
        }
        await pumpEventQueue(times: 200);

        printed
          ..addAll(listed.map((op) => '$op'))
          ..add('${StuckSyncOpsUpdated(listed)}')
          ..add('${await h.queue.getAllEntries()}')
          ..add('${from.op} ${note.op}');
        expect(lines, isNotEmpty, reason: 'it was listening');
        expect(printed, isNotEmpty);
        for (final secret in secrets) {
          expect(lines.join('\n'), isNot(contains(secret)));
          expect(printed.join('\n'), isNot(contains(secret)));
        }
      });
    });

    test('a stuck event create is listed by its title', () async {
      final created = await h.events.create(eventDraft());
      await park(created.syncQueueId);

      final stuck = await recovery().watch().first;

      expect(stuck, [
        StuckSyncOp(
          entryId: created.syncQueueId,
          kind: StuckSyncOpKind.createEvent,
          subject: 'Game night',
        ),
      ]);
    });

    test('describes the stuck set again only when it changes', () async {
      final queue = _MockQueue();
      final collection = _MockCollection();
      final emissions = StreamController<List<SyncQueueEntry>>();
      addTearDown(emissions.close);
      when(queue.watchStuckEntries).thenAnswer((_) => emissions.stream);
      when(() => collection.titleOf(any())).thenAnswer((_) async => 'Brass');
      final stuck = SyncQueueEntry(
        id: 'q1',
        payload: const RemoveFromCollectionOperation(collectionId: 'gc-1')
            .serialized,
        status: SyncStatus.failed,
        retryCount: SyncQueueEntry.maxRetries,
        createdAt: DateTime.utc(2026, 10),
      );
      final described = <List<StuckSyncOp>>[];
      final subscription = SyncRecovery(
        queue: queue,
        collection: collection,
        households: _MockHouseholds(),
        events: _MockEvents(),
        drain: () async {},
      ).watch().listen(described.add);
      addTearDown(subscription.cancel);

      // The queue re-reads on every write to it, a drain's claims included,
      // and emits the same stuck set each time.
      emissions
        ..add([stuck])
        ..add([stuck])
        ..add([stuck]);
      await pumpEventQueue();

      expect(described, hasLength(1));
      verify(() => collection.titleOf('gc-1')).called(1);
    });

    group('collection sharing and excluded games (#493)', () {
      setUp(() => h.joined());

      test('names a sharing change by its household, and whether it turns '
          'collection sharing on', () async {
        final off = await h.sharing.setCollectionSharing(
          kHouseholdId,
          on: false,
        );
        await park(off.syncQueueId);
        acceptEverything();
        final on = await h.sharing.setCollectionSharing(kHouseholdId, on: true);
        await park(on.syncQueueId);

        expect(await recovery().watch().first, [
          StuckSyncOp(
            entryId: off.syncQueueId,
            kind: StuckSyncOpKind.setCollectionSharing,
            household: 'Household $kHouseholdId',
            collectionSharing: false,
          ),
          StuckSyncOp(
            entryId: on.syncQueueId,
            kind: StuckSyncOpKind.setCollectionSharing,
            household: 'Household $kHouseholdId',
            collectionSharing: true,
          ),
        ]);
      });

      test('names an exclusion, a reason change and a restore by their game '
          'and household, and never the reason', () async {
        await h.confirmedEntry();
        final exclusion = await h.queuedExclusion();
        await park(exclusion.id);
        final reason = await h.sharing.setExclusionReason(
          kHouseholdId,
          'gc-server',
          'Lent to my sister',
        );
        await park(reason.syncQueueId);
        final restore = await h.sharing.restoreExcludedGame(
          kHouseholdId,
          'gc-server',
        );
        await park(restore.syncQueueId);

        final stuck = await recovery().watch().first;

        expect(stuck, [
          StuckSyncOp(
            entryId: exclusion.id,
            kind: StuckSyncOpKind.excludeGame,
            subject: 'Brass',
            household: 'Household $kHouseholdId',
          ),
          StuckSyncOp(
            entryId: reason.syncQueueId,
            kind: StuckSyncOpKind.excludeGame,
            subject: 'Brass',
            household: 'Household $kHouseholdId',
            changesReason: true,
          ),
          StuckSyncOp(
            entryId: restore.syncQueueId,
            kind: StuckSyncOpKind.restoreExcludedGame,
            subject: 'Brass',
            household: 'Household $kHouseholdId',
          ),
        ]);
        expect(stuck.map((op) => op.detail), everyElement(isNull));
      });

      test('names neither for a household this device no longer has, nor a '
          'game it has no title for', () async {
        final exclusion = await h.sharing.excludeGames(kHouseholdId, [
          Harness.itemOf(
            GameCollection(
              id: 'gc-unknown',
              userId: kUserId,
              platformGameId: 'pg-unknown',
              medium: GameMedium.physical,
              createdAt: DateTime.utc(2026, 10),
              updatedAt: DateTime.utc(2026, 10),
            ),
          ),
        ]);
        await park(exclusion.single.syncQueueId);
        // The user is no longer a member, and the household leaves the cache.
        await h.households.purgeHouseholdsAbsentFrom(
          const {},
          purgeable: await h.households.purgeableMemberships(),
        );

        expect(
          (await recovery().watch().first).map(
            (op) => (op.kind, op.subject, op.household),
          ),
          [(StuckSyncOpKind.excludeGame, null, null)],
        );
      });
    });

    test('lists a payload that will not decode as unreadable', () async {
      final garbled = await garbledStuckEntry();

      final stuck = await recovery().watch().first;

      expect(stuck, [
        StuckSyncOp(entryId: garbled, kind: StuckSyncOpKind.unreadable),
      ]);
    });
  });

  group('retry', () {
    test('sends the op through the drain', () async {
      final create = await h.queuedCreate(name: 'Smiths');
      await park(create.id);
      acceptEverything();

      await recovery().retry(create.id);

      expect((await h.entry(create.id)).status, SyncStatus.completed);
      expect(await recovery().watch().first, isEmpty);
    });

    test(
      'a retried copy add sends the key it was queued with (#1134)',
      () async {
        await h.confirmedEntry();
        final add = await h.queuedCopyAdd();
        await park(add.id);
        h.collectionRemote
          ..respondCopy = ((_) => const CollectionCopy(id: 'copy-server'))
          ..respondRead = (_) =>
              serverSnapshot(copies: ['copy-first', 'copy-server']);

        expect(await recovery().retry(add.id), isTrue);

        expect(h.collectionRemote.copyWrites.map((w) => w.clientRequestId), [
          add.op.clientRequestId,
          add.op.clientRequestId,
        ]);
        expect(await h.copiesOf(), ['copy-first', 'copy-server']);
      },
    );

    test('a retry the server refuses again parks the op again, and says '
        'so', () async {
      final create = await h.queuedCreate(name: 'Smiths');
      await park(create.id);

      expect(await recovery().retry(create.id), isFalse);

      expect((await recovery().watch().first).map((s) => s.entryId), [
        create.id,
      ]);
    });

    test('sends nothing for an op that is not stuck', () async {
      final add = await h.queuedAdd();

      expect(await recovery().retry(add.id), isTrue);

      expect(h.collectionRemote.writes, isEmpty);
      expect((await h.entry(add.id)).status, SyncStatus.pending);
    });
  });

  group('discard', () {
    test('undoes a collection op and refreshes the collection', () async {
      final add = await h.queuedAdd();
      await park(add.id);

      await recovery().discard(add.id);

      expect(await h.collection.getCollection(), isEmpty);
      expect(await h.queue.getAllEntries(), isEmpty);
      expect(collectionRefreshes, 1);
      expect(householdRefreshes, 0);
    });

    test('undoes a copy add through the collection, and refreshes it '
        '(#1134)', () async {
      await h.confirmedEntry();
      final add = await h.queuedCopyAdd();
      final removal = await h.queuedCopyRemoval(add.op.copyId);
      await park(add.id);

      await recovery().discard(add.id);

      expect(await h.copiesOf(), ['copy-first']);
      expect((await h.onlyEntry()).quantity, 1);
      expect(
        await h.queue.getEntry(removal.id),
        isNull,
        reason: 'its copy went with it',
      );
      expect(collectionRefreshes, 1);
      expect(householdRefreshes, 0);
    });

    test('undoes a copy removal through the collection, and refreshes it '
        '(#1134)', () async {
      await h.confirmedEntry(copies: ['copy-first', 'copy-second']);
      final removal = await h.queuedCopyRemoval('copy-second');
      await park(removal.id);

      await recovery().discard(removal.id);

      expect(await h.copiesOf(), ['copy-first', 'copy-second']);
      expect((await h.onlyEntry()).quantity, 2);
      expect(await h.queue.getOutstandingEntries(), isEmpty);
      expect(collectionRefreshes, 1);
    });

    test("an offline discard shows the server's value at once, with no "
        'request (#548)', () async {
      final add = await h.queuedAdd();
      await h.collection.reconcileFromServer(
        h.collectionRemote.entries['gc-server'] = serverSnapshot(rating: 4),
        completedSyncQueueId: add.id,
        copyMove: (localId: add.op.copyId!, serverId: 'copy-first'),
      );
      final edit = await h.queuedRating(9);
      await park(edit.id);
      // Offline: every request fails, the refresh after the discard too.
      h.collectionRemote
        ..respond = ((_) =>
            throw const GameCollectionRemoteTransientException('offline'))
        ..respondRead = (_) =>
            throw const GameCollectionRemoteTransientException('offline');
      final requests = [...h.collectionRemote.requests];
      var refreshes = 0;
      final offline = SyncRecovery(
        queue: h.queue,
        collection: h.collection,
        households: h.households,
        events: h.events,
        drain: drain.drainAfterChange,
        refreshCollection: () async {
          refreshes++;
          throw const GameCollectionRemoteTransientException('offline');
        },
      );

      await offline.discard(edit.id);

      final entry = await h.onlyEntry();
      expect(entry.rating, 4, reason: "the server's, as before the edit");
      expect(entry.isDirty, isFalse);
      expect(await h.copiesOf(), ['copy-first']);
      expect(await h.queue.getOutstandingEntries(), isEmpty);
      expect(h.collectionRemote.requests, requests);
      expect(refreshes, 1, reason: 'started, and failed, after the undo');
    });

    test('undoes a household create and refreshes the households', () async {
      final create = await h.queuedCreate(name: 'Smiths');
      await park(create.id);

      await recovery().discard(create.id);

      expect(await h.households.getHouseholds(), isEmpty);
      expect(await h.queue.getAllEntries(), isEmpty);
      expect(householdRefreshes, 1);
      expect(collectionRefreshes, 0);
    });

    test('undoes a stuck event create and refreshes the events', () async {
      final created = await h.events.create(eventDraft());
      await park(created.syncQueueId);

      await recovery().discard(created.syncQueueId);

      expect(await h.events.getEvent(created.event.id), isNull);
      expect(await h.events.watchAttendingEvents().first, isEmpty);
      expect(await h.queue.getAllEntries(), isEmpty);
      expect(eventRefreshes, 1);
      expect(householdRefreshes, 0);
      expect(collectionRefreshes, 0);
    });

    test('deletes an entry that will not decode', () async {
      final garbled = await garbledStuckEntry();

      await recovery().discard(garbled);

      expect(await h.queue.getAllEntries(), isEmpty);
    });

    test('undoes an event create a newer build queued, and refreshes the '
        'events', () async {
      // Another tab, on a newer build, queued it with a type this one can't
      // read. Its local event would otherwise stay on the overview for good.
      final created = await h.events.create(eventDraft());
      await park(created.syncQueueId);
      await h.db.customStatement(
        'UPDATE sync_queue SET payload = ? WHERE id = ?',
        [
          jsonEncode({
            ...created.operation.toJson(),
            'event_type': 'Tournament2027',
          }),
          created.syncQueueId,
        ],
      );
      expect(
        (await recovery().watch().first).single.kind,
        StuckSyncOpKind.unreadable,
      );

      await recovery().discard(created.syncQueueId);

      expect(await h.events.getEvent(created.event.id), isNull);
      expect(await h.events.watchAttendingEvents().first, isEmpty);
      expect(await h.queue.getAllEntries(), isEmpty);
      expect(eventRefreshes, 1);
    });

    test('undoes a household create a newer build queued, and refreshes the '
        'households', () async {
      // As above, with a household: another tab, on a newer build, queued a
      // create with a field this one can't read. Its local household would
      // otherwise stay in the list for good.
      final created = await h.households.create(name: 'Smiths');
      await park(created.syncQueueId);
      await h.db.customStatement(
        'UPDATE sync_queue SET payload = ? WHERE id = ?',
        [
          jsonEncode({...created.operation.toJson(), 'name': 7}),
          created.syncQueueId,
        ],
      );
      expect(
        (await recovery().watch().first).single.kind,
        StuckSyncOpKind.unreadable,
      );

      await recovery().discard(created.syncQueueId);

      expect(await h.households.getHouseholds(), isEmpty);
      expect(await h.queue.getAllEntries(), isEmpty);
      expect(householdRefreshes, 1);
      expect(eventRefreshes, 0);
      expect(collectionRefreshes, 0);
    });

    test('leaves an op that is not stuck alone', () async {
      final add = await h.queuedAdd();

      await recovery().discard(add.id);

      expect(await h.collection.getCollection(), hasLength(1));
      expect(await h.queue.getAllEntries(), hasLength(1));
      expect(collectionRefreshes, 0);
    });

    test('leaves an unreadable entry alone once it is retried', () async {
      final garbled = await garbledStuckEntry();
      await h.queue.retry(garbled);

      await recovery().discard(garbled);

      expect(await h.queue.getAllEntries(), hasLength(1));
    });

    group('collection sharing and excluded games (#493)', () {
      setUp(() => h.joined());

      Future<Map<String, ExcludedGameState>> excluded() async => {
        for (final row
            in await h.db.select(h.db.householdExcludedGamesTable).get())
          row.collectionEntryId: ExcludedGameState.values.byName(row.state),
      };

      test('undoes a sharing change through the sharing repository, and '
          'refreshes the households', () async {
        final off = await h.sharing.setCollectionSharing(
          kHouseholdId,
          on: false,
        );
        await park(off.syncQueueId);

        await recovery().discard(off.syncQueueId);

        final me = (await h.households.getCurrentUserMember(kHouseholdId))!;
        expect(
          (me.collectionSharing, me.collectionSharingWaiting),
          (
            true,
            false,
          ),
        );
        expect(await h.queue.getAllEntries(), isEmpty);
        expect(householdRefreshes, 1);
        expect(excludedGamesRefreshes, isEmpty);
        expect(collectionRefreshes, 0);
      });

      test("undoes an exclusion, and refreshes that household's excluded "
          'games', () async {
        await h.confirmedEntry();
        final exclusion = await h.queuedExclusion();
        await park(exclusion.id);

        await recovery().discard(exclusion.id);

        expect(await excluded(), isEmpty);
        expect(await h.queue.getOutstandingEntries(), isEmpty);
        expect(excludedGamesRefreshes, [kHouseholdId]);
        expect(householdRefreshes, 0);
        expect(collectionRefreshes, 0);
      });

      test('undoes a restore, and refreshes the excluded games', () async {
        await h.confirmedEntry();
        final exclusion = await h.queuedExclusion();
        await h.sender.deliverEntry(await h.entry(exclusion.id));
        final restore = await h.sharing.restoreExcludedGame(
          kHouseholdId,
          'gc-server',
        );
        await park(restore.syncQueueId);

        await recovery().discard(restore.syncQueueId);

        expect(await excluded(), {'gc-server': ExcludedGameState.excluded});
        expect(excludedGamesRefreshes, [kHouseholdId]);
      });

      test("a stuck add discarded takes its entry's exclusion with it, and "
          'leaves nothing stuck', () async {
        final add = await h.queuedAdd();
        await h.queuedExclusion();
        await park(add.id);

        await recovery().discard(add.id);

        expect(await h.collection.getCollection(), isEmpty);
        expect(await excluded(), isEmpty);
        expect(await h.queue.getAllEntries(), isEmpty);
        expect(await recovery().watch().first, isEmpty);
      });

      test('leaves one that is not stuck alone', () async {
        final off = await h.sharing.setCollectionSharing(
          kHouseholdId,
          on: false,
        );

        await recovery().discard(off.syncQueueId);

        expect(await h.queue.getAllEntries(), hasLength(1));
        expect(householdRefreshes, 0);
      });

      test(
        'without a sharing repository, refuses and changes nothing',
        () async {
          final off = await h.sharing.setCollectionSharing(
            kHouseholdId,
            on: false,
          );
          await park(off.syncQueueId);

          await expectLater(
            recovery(withSharing: false).discard(off.syncQueueId),
            throwsStateError,
          );

          expect(await h.queue.getAllEntries(), hasLength(1));
          expect(householdRefreshes, 0);
        },
      );
    });
  });
}
