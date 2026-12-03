import 'dart:async';

import 'package:bge_test_support/session.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:di/di.dart';
import 'package:drift_storage/drift_storage.dart';
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:sync_queue/sync_queue.dart';

/// #1134's acceptance for removing what has not synced, a copy from its page
/// and the game from its entry's, over the real repository, queue, sender and
/// drain, against a server that keeps each copy's key as the backend does.
///
/// A copy added offline and removed has a removal queued behind its add, naming
/// the copy by an id the server has never heard of. What the add's answer says
/// decides what that removal takes: the copy the add made, told by its key, and
/// never another device's. A game the server has yet to confirm is removed by
/// each of its copies' removals, for the same reason.
const _userId = 'user-abc';
const _entryId = 'gc-server';
const _listKey = Key('test.list');

void main() {
  late ServerDatabase db;
  late SyncQueueRepositoryImpl queue;
  late GameCollectionRepositoryImpl collection;
  late HouseholdRepositoryImpl households;
  late EventRepositoryImpl events;
  late SyncOperationSenderImpl sender;
  late _Server server;

  /// The device's clock, which a failed attempt's cooldown is measured on.
  late DateTime deviceNow;

  /// Called from the test's body, so that the watches run on its clock.
  void open() {
    deviceNow = DateTime.utc(2026, 11, 30, 12);
    server = _Server();
    db = inMemoryServerDatabase();
    // It stands still, so no test's day can end under it.
    final clock = LocalClockService(() => DateTime.utc(2026, 11, 30, 12));
    queue = SyncQueueRepositoryImpl(
      db,
      clock,
      userId: _userId,
      localNowUtc: () => deviceNow,
    );
    collection = GameCollectionRepositoryImpl(
      db: db,
      syncQueue: queue,
      currentUserId: _userId,
      clock: clock,
    );
    households = HouseholdRepositoryImpl(
      db: db,
      currentUserId: () => _userId,
      syncQueue: queue,
      clock: clock,
    );
    events = EventRepositoryImpl(
      db,
      userId: _userId,
      syncQueue: queue,
      clock: clock,
    );
    sender = SyncOperationSenderImpl(
      queue: queue,
      households: households,
      householdRemote: _NoHouseholds(),
      collection: collection,
      collectionRemote: server,
      events: events,
      eventRemote: _NoEvents(),
      sharing: CollectionSharingRepositoryImpl(
        db,
        userId: _userId,
        syncQueue: queue,
        clock: clock,
      ),
      sharingRemote: _NoSharing(),
    );
  }

  /// Lets drift's reads and writes, which need the real event loop, finish
  /// and reach the screen.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
    }
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await settle(tester);
  }

  /// A list whose one row opens the entry's page, whose rows open the copies'.
  Future<void> pumpList(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      theme: kAuditThemes['light']!(),
      localizationsDelegates:
          GameCollectionLocalizations.localizationsDelegates,
      supportedLocales: GameCollectionLocalizations.supportedLocales,
      // As the shell's pages are, under the root navigator the dialog goes on.
      home: Navigator(
        onGenerateRoute: (_) => MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: StreamBuilder<List<GameCollection>>(
              stream: collection.watchCollection(),
              builder: (context, snapshot) => Column(
                key: _listKey,
                children: [
                  for (final entry in snapshot.data ?? const <GameCollection>[])
                    TextButton(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => CollectionEntryScreen(
                            repository: collection,
                            sender: sender,
                            session: FakeSessionLease(),
                            entryId: entry.id,
                            onOpenCopy: (context, copyId) =>
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => CopyScreen(
                                      repository: collection,
                                      remote: server,
                                      sender: sender,
                                      session: FakeSessionLease(),
                                      entryId: entry.id,
                                      copyId: copyId,
                                      closeWithEntry: (context) =>
                                          Navigator.of(context)
                                            ..pop()
                                            ..pop(),
                                    ),
                                  ),
                                ),
                          ),
                        ),
                      ),
                      child: Text('Owned: ${entry.quantity}'),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );

  /// The game added as the add sheet adds it, with [quantity] copies, and sent
  /// at once.
  Future<void> add(WidgetTester tester, {int quantity = 1}) async {
    await tester.runAsync(() async {
      await GameRepositoryImpl(
        db,
        userId: _userId,
      ).cachePlatformGameSummaries(const [
        PlatformGameSummary(
          id: 'pg-1',
          platformId: 'plat-1',
          platformName: 'Board game',
          game: GameSummary(id: 'g-1', title: 'Wingspan'),
        ),
      ]);
      final added = await collection.addToCollection(
        platformGameId: 'pg-1',
        medium: GameMedium.physical,
        quantity: quantity,
      );
      for (final (:syncQueueId, :operation) in added.queued) {
        await sender.deliver(syncQueueId, operation);
      }
    });
    await pumpList(tester);
    await settle(tester);
  }

  /// Removes the one copy listed, from its page, as sold.
  Future<void> removeCopy(WidgetTester tester) async {
    await tap(tester, find.text('Owned: 1'));
    await tap(tester, find.text('Copy 1'));
    expect(find.text('Not yet synced'), findsOneWidget);
    await tap(tester, find.byKey(CopyScreen.removeKey));
    expect(find.textContaining('This is your only copy'), findsOneWidget);
    await tap(tester, find.byKey(RemoveFromCollectionDialog.reasonKey));
    await tap(tester, find.text('Sold'));
    await tap(tester, find.byKey(RemoveFromCollectionDialog.confirmKey));

    // Queued behind its add: both pages close, and the game is out of the list.
    expect(find.byType(CopyScreen), findsNothing);
    expect(find.byType(CollectionEntryScreen), findsNothing);
    expect(
      find.text(
        'Removed Wingspan on this device. It will sync when it can.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Owned'), findsNothing);
    expect(server.removals, isEmpty);
  }

  /// Opens the entry's page, and the dialog that removes the whole game.
  Future<void> askToRemoveGame(WidgetTester tester, {int quantity = 1}) async {
    await tap(tester, find.text('Owned: $quantity'));
    await tap(tester, find.byKey(CollectionEntryScreen.removeKey));
  }

  /// Removes the whole game, from its entry's page, as sold.
  Future<void> removeGame(WidgetTester tester, {int quantity = 1}) async {
    await askToRemoveGame(tester, quantity: quantity);
    expect(
      find.text('This removes all $quantity of your copies.'),
      quantity > 1 ? findsOneWidget : findsNothing,
    );
    await tap(tester, find.byKey(RemoveFromCollectionDialog.reasonKey));
    await tap(tester, find.text('Sold'));
    await tap(tester, find.byKey(RemoveFromCollectionDialog.confirmKey));

    // Queued behind its add: the page closes, and says what any removal does.
    expect(find.byType(CollectionEntryScreen), findsNothing);
    expect(
      find.text(
        'Removed Wingspan on this device. It will sync when it can.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Owned'), findsNothing);
    expect(server.removals, isEmpty);
    expect(server.entryRemovals, 0);
  }

  Future<void> reconnect(WidgetTester tester) async {
    server.online = true;
    deviceNow = deviceNow.add(const Duration(hours: 1));
    final drain = SyncQueueDrain(
      queue: queue,
      sender: sender,
      collection: collection,
      now: () => deviceNow,
    );
    // Beside the pages' watches, on their clock: awaited on real time it would
    // wait on a query of theirs, which waits on this one.
    var done = false;
    unawaited(drain.drain().whenComplete(() => done = true));
    for (var i = 0; i < 20 && !done; i++) {
      await settle(tester);
    }
    expect(done, isTrue);
    unawaited(drain.close());
    await settle(tester);
    expect(await tester.runAsync(queue.getOutstandingEntries), isEmpty);
  }

  /// The copies this device lists, and the entry's page showing them.
  Future<void> expectListed(WidgetTester tester, List<String> copyIds) async {
    final held = await tester.runAsync(
      () => collection.watchCopies(_entryId).first,
    );
    expect([for (final copy in held!) copy.id], copyIds);
    expect(server.ownedIds, copyIds);

    await tap(tester, find.text('Owned: ${copyIds.length}'));
    expect(find.text('Copies (${copyIds.length})'), findsOneWidget);
    expect(find.text('Copy ${copyIds.length}'), findsOneWidget);
    expect(find.text('Not yet synced'), findsNothing);
  }

  /// Unmounted here, so the timers drift starts as its watches are let go run
  /// out before the test ends, and closed on the test's clock, which its
  /// streams were opened on.
  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
    unawaited(db.close());
    await tester.pump(const Duration(milliseconds: 1));
  }

  testWidgets("a copy added and removed offline takes no other device's: that "
      'one survives, and is listed', (tester) async {
    open();
    server.online = false;
    await add(tester);
    await removeCopy(tester);

    // Another device adds the game first.
    server.addElsewhere('theirs');
    await reconnect(tester);

    expect(server.removals, isEmpty);
    expect(server.entryRemovals, 0);
    await expectListed(tester, ['theirs']);
    await end(tester);
  });

  testWidgets("a copy whose add's answer was lost is removed by its own id, "
      "and another device's survives", (tester) async {
    open();
    server.losesNextAnswer = true;
    await add(tester);
    expect(server.ownedIds, hasLength(1));
    final [mine] = server.ownedIds;
    server.online = false;
    await removeCopy(tester);

    server.addElsewhere('theirs');
    await reconnect(tester);

    final [(entryId, copyId, reason, removedOn)] = server.removals;
    expect((entryId, copyId), (_entryId, mine));
    expect(reason, GameRemovalReason.sold);
    expect(removedOn, collection.today());
    expect(server.entryRemovals, 0);
    await expectListed(tester, ['theirs']);
    await end(tester);
  });

  testWidgets("a copy whose add's answer was lost is removed, and the game "
      'with it where it is the only one', (tester) async {
    open();
    server.losesNextAnswer = true;
    await add(tester);
    final [mine] = server.ownedIds;
    server.online = false;
    await removeCopy(tester);
    await reconnect(tester);

    expect(server.removals.single.$2, mine);
    expect(server.ownedIds, isEmpty);
    expect(find.textContaining('Owned'), findsNothing);
    expect(await tester.runAsync(collection.getCollection), isEmpty);
    await end(tester);
  });

  // This device thinks it the last copy, and the server's answer says it isn't.
  testWidgets('a copy removed while another device has added one goes back to '
      'the entry, which lists that one', (tester) async {
    open();
    await add(tester);
    final [mine] = server.ownedIds;
    server.addElsewhere('theirs');
    await tap(tester, find.text('Owned: 1'));
    await tap(tester, find.text('Copy 1'));
    await tap(tester, find.byKey(CopyScreen.removeKey));
    expect(find.textContaining('This is your only copy'), findsOneWidget);
    await tap(tester, find.byKey(RemoveFromCollectionDialog.confirmKey));
    await settle(tester);

    expect(server.removals.single.$2, mine);
    expect(find.byType(CopyScreen), findsNothing);
    expect(find.byType(CollectionEntryScreen), findsOneWidget);
    expect(find.byKey(CollectionEntryScreen.goneKey), findsNothing);
    expect(find.text('Copies (1)'), findsOneWidget);
    expect(find.text('Removed a copy of Wingspan'), findsOneWidget);
    expect(server.ownedIds, ['theirs']);
    await end(tester);
  });

  for (final quantity in [1, 3]) {
    group('a game of $quantity added and removed whole offline', () {
      testWidgets("takes no other device's copy: that one survives, and is "
          'listed', (tester) async {
        open();
        server.online = false;
        await add(tester, quantity: quantity);
        await removeGame(tester, quantity: quantity);

        // Another device adds the game first, so the game's add makes none.
        server.addElsewhere('theirs');
        await reconnect(tester);

        expect(server.entryRemovals, 0);
        expect(server.removals, hasLength(quantity - 1));
        expect(
          [for (final (_, copyId, _, _) in server.removals) copyId],
          isNot(contains('theirs')),
        );
        for (final (_, _, reason, removedOn) in server.removals) {
          expect(reason, GameRemovalReason.sold);
          expect(removedOn, collection.today());
        }
        await expectListed(tester, ['theirs']);
        await end(tester);
      });

      testWidgets('is gone once it has synced, with no other device', (
        tester,
      ) async {
        open();
        server.online = false;
        await add(tester, quantity: quantity);
        await removeGame(tester, quantity: quantity);
        await reconnect(tester);

        expect(server.removals, hasLength(quantity));
        expect(server.entryRemovals, 0);
        expect(server.ownedIds, isEmpty);
        expect(find.textContaining('Owned'), findsNothing);
        expect(await tester.runAsync(collection.getCollection), isEmpty);
        await end(tester);
      });

      testWidgets("its add's answer lost, goes by the ids the server gave its "
          "copies, and another device's survives", (tester) async {
        open();
        server.losesNextAnswer = true;
        await add(tester, quantity: quantity);
        final [mine] = server.ownedIds;
        server.online = false;
        await removeGame(tester, quantity: quantity);

        server.addElsewhere('theirs');
        await reconnect(tester);

        expect(server.removals, hasLength(quantity));
        expect(
          [for (final (_, copyId, _, _) in server.removals) copyId],
          allOf(contains(mine), isNot(contains('theirs'))),
        );
        expect(server.entryRemovals, 0);
        await expectListed(tester, ['theirs']);
        await end(tester);
      });

      testWidgets('its add refused, is gone once that is tried again', (
        tester,
      ) async {
        open();
        server.refusesAdds = true;
        await add(tester, quantity: quantity);
        await removeGame(tester, quantity: quantity);
        final [stuck, ...] = (await tester.runAsync(
          queue.getOutstandingEntries,
        ))!;
        expect(stuck.isStuck, isTrue);

        server.refusesAdds = false;
        await tester.runAsync(() => queue.retry(stuck.id));
        await reconnect(tester);

        expect(server.removals, hasLength(quantity));
        expect(server.entryRemovals, 0);
        expect(server.ownedIds, isEmpty);
        expect(await tester.runAsync(collection.getCollection), isEmpty);
        await end(tester);
      });

      testWidgets('its add refused, leaves nothing once that is discarded, as '
          "on another device's game", (tester) async {
        open();
        server.refusesAdds = true;
        await add(tester, quantity: quantity);
        await removeGame(tester, quantity: quantity);
        server.addElsewhere('theirs');
        final [stuck, ...] = (await tester.runAsync(
          queue.getOutstandingEntries,
        ))!;

        expect(
          await tester.runAsync(() => collection.discardQueuedOp(stuck.id)),
          isTrue,
        );
        await reconnect(tester);

        expect(server.removals, isEmpty);
        expect(server.entryRemovals, 0);
        expect(server.ownedIds, ['theirs']);
        await end(tester);
      });
    });
  }

  // It is the entry as it is by then that decides.
  testWidgets('a game whose add is answered with the dialog open is removed '
      'whole', (tester) async {
    open();
    server.online = false;
    await add(tester);
    await askToRemoveGame(tester);
    await reconnect(tester);
    expect(server.ownedIds, hasLength(1));

    await tap(tester, find.byKey(RemoveFromCollectionDialog.confirmKey));

    expect(server.entryRemovals, 1);
    expect(server.removals, isEmpty);
    expect(server.ownedIds, isEmpty);
    expect(find.byType(CollectionEntryScreen), findsNothing);
    expect(find.text('Removed Wingspan'), findsOneWidget);
    await end(tester);
  });

  testWidgets('a game the server has is removed whole', (tester) async {
    open();
    await add(tester, quantity: 2);
    await askToRemoveGame(tester, quantity: 2);
    await tap(tester, find.byKey(RemoveFromCollectionDialog.confirmKey));

    expect(server.entryRemovals, 1);
    expect(server.removals, isEmpty);
    expect(server.ownedIds, isEmpty);
    await end(tester);
  });
}

/// One entry on the server, and its copies: each with the key of the add that
/// made it.
class _Server implements GameCollectionRemoteDataSource {
  bool online = true;

  /// Whether the next add is applied and its answer lost.
  bool losesNextAnswer = false;

  /// Whether an add of a game is refused.
  bool refusesAdds = false;

  /// What has been removed by its copy, in order.
  final List<(String, String, GameRemovalReason?, PartialDate?)> removals = [];

  /// Removals of the whole entry.
  int entryRemovals = 0;

  final List<({String id, String? key, bool owned})> _copies = [];
  var _made = 0;
  var _writes = 0;

  List<String> get ownedIds => [
    for (final copy in _copies)
      if (copy.owned) copy.id,
  ];

  /// Another device adds a copy, under a key of its own.
  void addElsewhere(String id) {
    _writes++;
    _copies.add((id: id, key: 'key of $id', owned: true));
  }

  CollectionEntrySnapshot get _entry {
    final at = DateTime.utc(2026, 11, 30).add(Duration(seconds: _writes));
    return CollectionEntrySnapshot(
      entry: GameCollection(
        id: _entryId,
        userId: _userId,
        platformGameId: 'pg-1',
        medium: GameMedium.physical,
        quantity: ownedIds.length,
        deletedAt: ownedIds.isEmpty ? at : null,
        createdAt: DateTime.utc(2026),
        updatedAt: at,
      ),
      copies: [
        for (final copy in _copies)
          if (copy.owned)
            CollectionCopy(
              id: copy.id,
              clientRequestId: copy.key,
              createdAt: DateTime.utc(2026),
            ),
      ],
    );
  }

  void _reach() {
    if (!online) throw const GameCollectionRemoteTransientException('offline');
  }

  @override
  Future<CollectionEntrySnapshot> addToCollection({
    required String platformGameId,
    required GameMedium medium,
    int? rating,
    String? comment,
    bool? favorite,
    bool? playAgain,
    CopyDraft? copy,
    String? clientRequestId,
  }) async {
    _reach();
    if (refusesAdds) {
      throw const GameCollectionRemotePermanentException(
        'refused',
        statusCode: 400,
      );
    }
    _writes++;
    final replayed = _copies.any((copy) => copy.key == clientRequestId);
    // An entry still owned gets no copy from an add.
    if (!replayed && ownedIds.isEmpty) {
      _copies.add((id: 'made-${++_made}', key: clientRequestId, owned: true));
    }
    if (losesNextAnswer) {
      losesNextAnswer = false;
      throw const GameCollectionRemoteTransientException('the answer was lost');
    }
    return _entry;
  }

  @override
  Future<CollectionCopy> removeCopy(
    String entryId,
    String copyId, {
    PartialDate? removedOn,
    GameRemovalReason? reason,
  }) async {
    _reach();
    final at = _copies.indexWhere((copy) => copy.id == copyId && copy.owned);
    if (entryId != _entryId || at == -1) {
      throw const GameCollectionCopyNotFoundException('no such copy');
    }
    _writes++;
    removals.add((entryId, copyId, reason, removedOn));
    _copies[at] = (id: copyId, key: _copies[at].key, owned: false);
    return CollectionCopy(id: copyId, removedOn: removedOn);
  }

  @override
  Future<CollectionEntrySnapshot> removeEntry(
    String id, {
    GameRemovalReason? reason,
    PartialDate? removedOn,
  }) async {
    _reach();
    entryRemovals++;
    if (id != _entryId || ownedIds.isEmpty) {
      throw const GameCollectionAlreadyRemovedException('gone');
    }
    _writes++;
    for (final (index, copy) in _copies.indexed) {
      _copies[index] = (id: copy.id, key: copy.key, owned: false);
    }
    return _entry;
  }

  @override
  Future<CollectionCopy> addCopy(
    String entryId, {
    required String clientRequestId,
    CopyDraft draft = CopyDraft.empty,
  }) async {
    _reach();
    if (entryId != _entryId) {
      throw const GameCollectionNotFoundException('no entry', statusCode: 404);
    }
    _writes++;
    final at = _copies.indexWhere((copy) => copy.key == clientRequestId);
    if (at != -1) return CollectionCopy(id: _copies[at].id);
    final id = 'made-${++_made}';
    _copies.add((id: id, key: clientRequestId, owned: true));
    return CollectionCopy(id: id, clientRequestId: clientRequestId);
  }

  @override
  Future<GameCollectionWithSummary> fetchEntry(String id) async {
    _reach();
    return (
      snapshot: _entry,
      summary: const PlatformGameSummary(
        id: 'pg-1',
        platformId: 'plat-1',
        platformName: 'Board game',
        game: GameSummary(id: 'g-1', title: 'Wingspan'),
      ),
    );
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} was not expected');
}

/// Nothing in this suite queues a household create.
class _NoHouseholds implements HouseholdRemoteDataSource {
  @override
  Future<List<GamePoolGame>> fetchGamePool(
    String householdId, {
    Future<void>? cancelled,
  }) => throw UnimplementedError('fetchGamePool was not expected');

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} was not expected');
}

/// Nothing in this suite queues an event create.
class _NoEvents implements EventRemoteDataSource {
  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} was not expected');
}

/// Nothing in this suite queues a collection sharing change (#493).
class _NoSharing implements CollectionSharingRemoteDataSource {
  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} was not expected');
}
