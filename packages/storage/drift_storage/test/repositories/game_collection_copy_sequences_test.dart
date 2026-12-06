import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/repositories.dart' show CopyMove;
import 'package:models/domain.dart';

import '../support/collection_fixture.dart';
import '../support/platform_game_fixture.dart';

/// The collection repository and the queue against a server that keeps its
/// own entries and copies (#1134): whole sequences of adds, removals,
/// discards, retries, lost answers and another device's changes, rather than
/// one acknowledgement at a time.
///
/// [_Server] does what the backend's collection routes do, and [_Device]
/// sends as the sender does: in queue order for each entry, an op naming an
/// entry by id held behind that entry's add, a copy's removal held behind the
/// op that makes the copy, and by a stuck copy add alone, with the entry's
/// later ops but an entry add going on past it.
///
/// The user's only record on the game is the one their entries give them, as
/// for a game a hydrate brought. So the game is pruned from the cache when
/// the last entry on it is purged, and an acknowledgement that then stores an
/// entry would fail its foreign key. The game is cached again before each
/// add made here and each read, as browsing to it and a hydrate's summaries
/// do.
void main() {
  late CollectionFixture f;
  late _Server server;
  late _Device device;

  setUp(() async {
    // Both clocks move with every read, so no two writes share an instant
    // and the op claimed last is not always the one queued last.
    f = await CollectionFixture.open(ticking: true);
    server = _Server();
    device = _Device(f, server);
  });

  Future<GameCollection> entry([GameMedium medium = GameMedium.physical]) =>
      device.entry(medium).then((entry) => entry!);

  group('an add whose answer is lost', () {
    test('an entry add and its copy adds, each retried, count each copy '
        'once', () async {
      await device.add(GameMedium.physical, quantity: 3);

      for (var sent = 0; sent < 3; sent++) {
        await device.send(_Outcome.answerLost);
        await device.send(_Outcome.delivered);
      }
      await device.settle();

      expect(server.owned(GameMedium.physical), hasLength(3));
      expect((await entry()).quantity, 3);
    });

    test('a copy add retried after a hydrate has brought its copy counts it '
        'once', () async {
      await device.add(GameMedium.physical);
      await device.settle();
      await device.addCopy(to: (await entry()).id);

      await device.send(_Outcome.answerLost);
      await device.hydrate();
      expect((await entry()).quantity, 2, reason: 'the row is still its own');
      await device.settle();

      expect(server.owned(GameMedium.physical), hasLength(2));
      expect((await entry()).quantity, 2);
    });
  });

  group('a copy added and removed before either is sent', () {
    test('is removed on the server under the id the server gave it', () async {
      await device.add(GameMedium.physical);
      await device.settle();
      final id = (await entry()).id;
      final add = await device.addCopy(to: id);
      await device.removeCopy(f.copyIdOf(add), from: id);

      await device.settle();

      expect(server.strangers, isEmpty);
      expect(server.owned(GameMedium.physical), hasLength(1));
      expect(server.everMade(GameMedium.physical), hasLength(2));
      expect((await entry()).quantity, 1);
    });

    test('while its add is stuck, the removal waits, and goes with the add '
        'when that is discarded', () async {
      await device.add(GameMedium.physical);
      await device.settle();
      final id = (await entry()).id;
      final add = await device.addCopy(to: id);
      await device.send(_Outcome.refused);
      await device.removeCopy(f.copyIdOf(add), from: id);

      expect(await device.sendable(), isEmpty, reason: 'held behind the add');
      expect(await f.repo.discardQueuedOp(add.id), isTrue);
      await device.settle();

      expect(server.strangers, isEmpty);
      expect(server.owned(GameMedium.physical), hasLength(1));
      expect((await entry()).quantity, 1);
    });

    test('with the game itself added offline, removing its only copy leaves '
        'no game', () async {
      final added = await device.add(GameMedium.physical);
      final [entryAdd] = await f.queue.getOutstandingEntries();
      await device.removeCopy(f.copyIdOf(entryAdd), from: added.id);

      await device.settle();

      expect(server.strangers, isEmpty);
      expect(server.owned(GameMedium.physical), isEmpty);
      expect(await f.rows(), isEmpty);
    });
  });

  group('a game added and its copy removed before either is sent', () {
    /// Adds the game here and removes the copy that came with it.
    Future<void> addAndRemove() async {
      final added = await device.add(GameMedium.physical);
      final [entryAdd] = await f.queue.getOutstandingEntries();
      await device.removeCopy(f.copyIdOf(entryAdd), from: added.id);
    }

    test('a lost answer, then the retry: the copy is removed there '
        'too', () async {
      await addAndRemove();

      await device.send(_Outcome.answerLost);
      await device.settle();

      expect(server.everMade(GameMedium.physical), hasLength(1));
      expect(server.owned(GameMedium.physical), isEmpty);
      expect(await f.rows(), isEmpty);
    });

    test('a lost answer, the game removed and added on another device, then '
        "the retry: that device's copy stays", () async {
      await addAndRemove();

      await device.send(_Outcome.answerLost);
      server
        ..removeEntryElsewhere(GameMedium.physical)
        ..addCopyElsewhere(GameMedium.physical);
      await device.settle();

      expect(server.owned(GameMedium.physical).single.madeBy, isNull);
      expect((await entry()).quantity, 1);
    });

    test('a lost answer, its copy removed and restored on another device, '
        'then the retry: the copy is removed there too', () async {
      await addAndRemove();

      await device.send(_Outcome.answerLost);
      server
        ..removeCopyElsewhere(GameMedium.physical)
        ..restoreCopyElsewhere(GameMedium.physical);
      await device.settle();

      expect(server.everMade(GameMedium.physical), hasLength(1));
      expect(server.owned(GameMedium.physical), isEmpty);
      expect(await f.rows(), isEmpty);
    });

    test('a lost answer, its copy removed on another device, the retry, then '
        'its copy restored there: it stays, and is shown', () async {
      await addAndRemove();

      await device.send(_Outcome.answerLost);
      server.removeCopyElsewhere(GameMedium.physical);
      await device.send(_Outcome.delivered);
      expect(await f.rows(), isEmpty, reason: 'the removal ended unsent');
      server.restoreCopyElsewhere(GameMedium.physical);
      await device.settle();

      expect(server.owned(GameMedium.physical), hasLength(1));
      expect((await entry()).quantity, 1);
    });

    test("another device's add in flight, taken first: its copy stays, and "
        'this add makes none', () async {
      await addAndRemove();

      server.addCopyElsewhere(GameMedium.physical);
      await device.settle();

      expect(server.everMade(GameMedium.physical), hasLength(1));
      expect(server.owned(GameMedium.physical).single.madeBy, isNull);
      expect((await entry()).quantity, 1);
    });

    test("another device's add in flight, taken second: its copy stays, and "
        'the one made here goes', () async {
      await addAndRemove();

      // Its add of the game makes no copy by then, so it adds one.
      await device.send(_Outcome.late);
      server.addCopyElsewhere(GameMedium.physical);
      await device.settle();

      expect(server.everMade(GameMedium.physical), hasLength(2));
      expect(server.owned(GameMedium.physical).single.madeBy, isNull);
      expect((await entry()).quantity, 1);
    });
  });

  // The gesture on the entry's page, before the server has answered its add
  // (#1134): each copy goes by the add that made it.
  group('a game added and removed whole before it is sent', () {
    Future<void> addAndRemove({int quantity = 1}) async {
      final added = await device.add(GameMedium.physical, quantity: quantity);
      await device.removeGame(added.id);
      expect(await device.entry(GameMedium.physical), isNull);
    }

    /// The ids of the copy removals still queued.
    Future<List<String>> removals() async => [
      for (final queued in await f.queue.getOutstandingEntries())
        if (queued.operation is RemoveCopyOperation) queued.id,
    ];

    for (final quantity in [1, 3]) {
      test('with $quantity copies, leaves no game', () async {
        await addAndRemove(quantity: quantity);

        await device.settle();

        expect(server.everMade(GameMedium.physical), hasLength(quantity));
        expect(server.owned(GameMedium.physical), isEmpty);
        expect(server.entryRemovals, 0);
        expect(await f.rows(), isEmpty);
      });

      test('with $quantity copies, leaves the one another device added '
          'first', () async {
        await addAndRemove(quantity: quantity);

        server.addCopyElsewhere(GameMedium.physical);
        await device.settle();

        // The entry's own add made none there, and the rest one each.
        expect(server.everMade(GameMedium.physical), hasLength(quantity));
        expect(server.owned(GameMedium.physical).single.madeBy, isNull);
        expect(server.entryRemovals, 0);
        expect((await entry()).quantity, 1);
      });

      test('with $quantity copies, each answer lost once, takes each by its '
          'own id', () async {
        await addAndRemove(quantity: quantity);

        for (var op = 0; op < quantity * 2; op++) {
          await device.send(_Outcome.answerLost);
          if (op == 0) server.addCopyElsewhere(GameMedium.physical);
          await device.send(_Outcome.delivered);
        }
        await device.settle();

        expect(server.everMade(GameMedium.physical), hasLength(quantity + 1));
        expect(server.owned(GameMedium.physical).single.madeBy, isNull);
        expect((await entry()).quantity, 1);
      });

      test('with $quantity copies, its add refused, leaves nothing once that '
          'is discarded', () async {
        await addAndRemove(quantity: quantity);
        final [entryAdd, ...] = await f.queue.getOutstandingEntries();
        await device.send(_Outcome.refused);
        expect(await device.sendable(), isEmpty, reason: 'held behind it');

        expect(await f.repo.discardQueuedOp(entryAdd.id), isTrue);

        expect(await f.ops(), isEmpty);
        expect(await f.rows(), isEmpty);
        expect(await f.allCopyRows(), isEmpty);
      });

      test('with $quantity copies, its add refused, leaves no game once that '
          'is retried, and no other device loses one', () async {
        await addAndRemove(quantity: quantity);
        final [entryAdd, ...] = await f.queue.getOutstandingEntries();
        await device.send(_Outcome.refused);
        server.addCopyElsewhere(GameMedium.physical);
        await device.hydrate();
        expect(await device.sendable(), isEmpty, reason: 'held behind it');

        expect(await f.queue.retry(entryAdd.id), isTrue);
        await device.settle();

        expect(server.owned(GameMedium.physical).single.madeBy, isNull);
        expect(server.entryRemovals, 0);
        expect((await entry()).quantity, 1);
      });

      test('with $quantity copies, each removal refused, comes back with the '
          'ones whose removal is discarded', () async {
        await addAndRemove(quantity: quantity);
        for (var add = 0; add < quantity; add++) {
          await device.send(_Outcome.delivered);
        }
        for (final id in await removals()) {
          await f.queue.park(id, error: 'rejected: 400');
        }
        expect(await device.entry(GameMedium.physical), isNull);

        for (final (index, id) in (await removals()).indexed) {
          expect(await f.repo.discardQueuedOp(id), isTrue);
          await device.check('a discard');
          expect((await entry()).quantity, index + 1);
        }
        await device.settle(giveUp: Random(0));

        expect(server.owned(GameMedium.physical), hasLength(quantity));
        expect((await entry()).quantity, quantity);
      });
    }

    test('one removal refused, the others stand', () async {
      await addAndRemove(quantity: 3);
      for (var add = 0; add < 3; add++) {
        await device.send(_Outcome.delivered);
      }
      final [refused, ...] = await removals();
      await f.queue.park(refused, error: 'rejected: 400');
      await device.send(_Outcome.delivered);
      await device.send(_Outcome.delivered);
      expect(server.owned(GameMedium.physical), hasLength(1));

      expect(await f.repo.discardQueuedOp(refused), isTrue);
      await device.settle(giveUp: Random(0));

      expect(server.owned(GameMedium.physical), hasLength(1));
      expect((await entry()).quantity, 1);
    });

    test('a copy add refused behind it goes with its own removal, and the '
        'other copy has gone', () async {
      await addAndRemove(quantity: 2);
      await device.send(_Outcome.delivered);
      final copyAdd = (await f.queue.getOutstandingEntries()).first;
      expect(copyAdd.operation, isA<AddCopyOperation>());
      await device.send(_Outcome.refused);
      await device.send(_Outcome.delivered);
      expect(server.owned(GameMedium.physical), isEmpty);

      expect(await f.repo.discardQueuedOp(copyAdd.id), isTrue);
      await device.settle();

      expect(server.owned(GameMedium.physical), isEmpty);
      expect(await f.rows(), isEmpty);
    });

    test('its rating queued too, keeps it for the game another device '
        'added', () async {
      final added = await device.add(GameMedium.physical);
      await f.update(id: added.id, rating: 9);
      await device.removeGame(added.id);

      server.addCopyElsewhere(GameMedium.physical);
      await device.settle();

      final held = await entry();
      expect(held.quantity, 1);
      expect(held.rating, 9);
    });

    test('and added again, leaves the copy added last', () async {
      await addAndRemove(quantity: 2);
      await device.add(GameMedium.physical);

      await device.settle();

      expect(server.everMade(GameMedium.physical), hasLength(3));
      expect(server.owned(GameMedium.physical), hasLength(1));
      expect(server.entryRemovals, 0);
      expect((await entry()).quantity, 1);
    });

    test('after it was removed and added again, takes what was there by the '
        'first removal, and no other', () async {
      await device.add(GameMedium.physical, quantity: 2);
      await device.settle();
      await device.removeGame((await entry()).id);
      final readded = await device.add(GameMedium.physical);
      await device.removeGame(readded.id);

      // The first removal, and then another device adds the game again.
      await device.send(_Outcome.delivered);
      server.addCopyElsewhere(GameMedium.physical);
      await device.settle();

      expect(server.entryRemovals, 1);
      expect(server.everMade(GameMedium.physical), hasLength(3));
      expect(server.owned(GameMedium.physical).single.madeBy, isNull);
      expect((await entry()).quantity, 1);
    });

    test('as its add is on its way, takes the copy that made', () async {
      final added = await device.add(GameMedium.physical);
      await device.send(_Outcome.late);
      server.addCopyElsewhere(GameMedium.physical);
      await device.removeGame(added.id);

      await device.settle();

      expect(server.everMade(GameMedium.physical), hasLength(2));
      expect(server.owned(GameMedium.physical).single.madeBy, isNull);
      expect(server.entryRemovals, 0);
    });

    test('once the server has confirmed it, is removed whole', () async {
      final added = await device.add(GameMedium.physical, quantity: 2);
      await device.send(_Outcome.delivered);
      await device.send(_Outcome.delivered);

      // Under the id it had before.
      await device.removeGame(added.id);
      expect((await f.ops()).single, isA<RemoveFromCollectionOperation>());
      await device.settle();

      expect(server.entryRemovals, 1);
      expect(server.owned(GameMedium.physical), isEmpty);
      expect(await f.rows(), isEmpty);
    });
  });

  group('a lost answer, a removal on another device, then the retry', () {
    test('leaves the game removed, and nothing here', () async {
      await device.add(GameMedium.physical);

      await device.send(_Outcome.answerLost);
      server.removeEntryElsewhere(GameMedium.physical);
      await device.settle();

      expect(server.everMade(GameMedium.physical), hasLength(1));
      expect(server.owned(GameMedium.physical), isEmpty);
      expect(await f.rows(), isEmpty);
    });

    test('with a copy added behind it, leaves the game with that copy '
        'alone', () async {
      await device.add(GameMedium.physical, quantity: 2);

      await device.send(_Outcome.answerLost);
      server.removeEntryElsewhere(GameMedium.physical);
      await device.send(_Outcome.delivered);

      final held = await entry();
      expect(held.quantity, 1, reason: 'the copy add queued behind it');
      expect(held.isLocalOnly, isTrue);
      expect(server.owned(GameMedium.physical), isEmpty);

      await device.settle();

      expect(server.owned(GameMedium.physical), hasLength(1));
      expect((await entry()).quantity, 1);
    });
  });

  group('changes on another device under queued copy ops', () {
    test('the entry removed there comes back with the copy added '
        'here', () async {
      await device.add(GameMedium.physical, quantity: 2);
      await device.settle();
      final id = (await entry()).id;
      await f.update(id: id, rating: 6);
      await device.addCopy(to: id);
      server.removeEntryElsewhere(GameMedium.physical);

      await device.send(_Outcome.delivered);

      final held = await entry();
      expect(held.isLocalOnly, isTrue);
      expect(held.quantity, 1);

      await device.settle();

      expect(server.owned(GameMedium.physical), hasLength(1));
      final settled = await entry();
      expect(settled.id, id);
      expect(settled.quantity, 1);
      expect(settled.isLocalOnly, isFalse);
    });

    test('the entry removed there stays removed under a queued copy '
        'removal', () async {
      await device.add(GameMedium.physical, quantity: 2);
      await device.settle();
      final id = (await entry()).id;
      final copy = (await f.repo.watchCopies(id).first).first;
      await device.removeCopy(copy.id, from: id);
      server.removeEntryElsewhere(GameMedium.physical);

      await device.settle();

      expect(await f.rows(), isEmpty);
      expect(server.owned(GameMedium.physical), isEmpty);
    });

    test('copies added and removed there are kept and dropped under the ops '
        'queued here', () async {
      await device.add(GameMedium.physical, quantity: 2);
      await device.settle();
      final id = (await entry()).id;
      final [first, second] = await f.repo.watchCopies(id).first;
      await device.removeCopy(first.id, from: id);
      await device.addCopy(to: id);
      server
        ..removeCopyElsewhere(GameMedium.physical, second.id)
        ..addCopyElsewhere(GameMedium.physical);

      await device.settle();

      // Two here, less the one removed here and the one removed there, and
      // the one added on each device.
      expect(server.owned(GameMedium.physical), hasLength(2));
      expect((await entry()).quantity, 2);
    });
  });

  test('two entries of one game keep their own copies and ops', () async {
    await device.add(GameMedium.physical, quantity: 2);
    await device.add(GameMedium.digital);
    final digital = await entry(GameMedium.digital);
    await device.addCopy(to: digital.id);
    await device.send(_Outcome.answerLost);
    final physical = await entry();
    final copy = (await f.repo.watchCopies(physical.id).first).last;
    await device.removeCopy(copy.id, from: physical.id);

    await device.settle();

    expect(server.owned(GameMedium.physical), hasLength(1));
    expect(server.owned(GameMedium.digital), hasLength(2));
    expect((await entry()).quantity, 1);
    expect((await entry(GameMedium.digital)).quantity, 2);
  });

  // Every step is checked for a copy with no op behind it, and each walk must
  // end with this device holding what the server holds. A failed walk prints
  // its steps. `--dart-define=WALKS=2000` searches further, and
  // `--dart-define=FIRST_WALK=582 --dart-define=WALKS=1` walks one again.
  //
  // The seed picks the kind of walk, so every 32 walks hold each mix of:
  // answers and reads that arrive late, with ops sent twice; a start from
  // entries cached before copies were; an end where every op still queued
  // is refused and discarded instead of sent; completed ops pruned from the
  // queue along the way; and restarts along the way. Each of the last three
  // can be set for every walk instead: `--dart-define=ENDING=` `send` or
  // `discard`, and `--dart-define=PRUNE=` or `RESTART=` `true` or `false`.
  const first = int.fromEnvironment('FIRST_WALK');
  const walks = int.fromEnvironment('WALKS', defaultValue: 80);
  const ending = String.fromEnvironment('ENDING');
  const pruning = String.fromEnvironment('PRUNE');
  const restarting = String.fromEnvironment('RESTART');
  for (var seed = first; seed < first + walks; seed++) {
    final late = seed.isOdd;
    final migrated = seed % 4 >= 2;
    final giveUp = ending.isEmpty ? seed % 8 >= 4 : ending == 'discard';
    final prune = pruning.isEmpty ? seed % 16 >= 8 : pruning == 'true';
    final restart = restarting.isEmpty ? seed % 32 >= 16 : restarting == 'true';
    final kind = [
      if (late) 'late answers',
      if (migrated) 'entries cached before copies',
      if (giveUp) 'every op discarded at the end',
      if (prune) 'completed ops pruned',
      if (restart) 'restarts',
    ].join(', ');
    test('a random walk ends as the server has it '
        '(seed $seed${kind.isEmpty ? '' : ', $kind'})', () async {
      await device.walk(
        Random(seed),
        steps: 70,
        late: late,
        migrated: migrated,
        giveUp: giveUp,
        prune: prune,
        restart: restart,
      );
    });
  }
}

/// How one attempt to send an op goes.
enum _Outcome {
  /// Sent, answered and acknowledged.
  delivered,

  /// The server did it, and its answer never arrived.
  answerLost,

  /// It never reached the server.
  dropped,

  /// The server refused it for good.
  refused,

  /// The server did it, and its answer arrives after later steps, perhaps
  /// after the op was sent a second time.
  late,
}

class _EntryGone implements Exception {}

class _CopyGone implements Exception {}

class _AlreadyRemoved implements Exception {}

class _ServerCopy {
  _ServerCopy(this.id, this.key, this.createdAt, {required this.madeBy});

  final String id;

  /// The key of the add that made it, if it had one.
  final String? key;
  final DateTime createdAt;

  /// The op of this device whose request made it, by its queue entry, or null
  /// for one another device made. The server has no such field: it is the
  /// test's own record of what happened, kept so that no check has to read
  /// the key as the sender does.
  final String? madeBy;
  bool owned = true;

  /// The moment it last became owned: made, or restored on another device.
  late int ownedSince;

  /// What tells the copy for good, whatever ids this device knew it by.
  String get identity => madeBy ?? id;
}

class _ServerEntry {
  _ServerEntry(this.id, this.medium);

  final String id;
  final GameMedium medium;
  final List<_ServerCopy> copies = [];
  int? rating;
  String? comment;
  DateTime? removedAt;
  late DateTime updatedAt;
}

/// The server's side of one user's entries for the fixture platform game.
class _Server {
  final Map<GameMedium, _ServerEntry> _entries = {};
  int _ids = 0;
  int _moments = 0;
  DateTime _now = DateTime.utc(2026, 6);

  /// Copy ids it was asked to remove that it never gave a copy.
  final List<String> strangers = [];

  /// Entry ids a route named that it never gave an entry.
  final List<String> strangerEntries = [];

  /// Removals of a whole entry that this device sent.
  int entryRemovals = 0;

  Iterable<_ServerEntry> get entries => _entries.values;

  /// Whether the entry [answer] holds was written again after that answer
  /// was made.
  bool wroteSince(GameCollection answer) => entries.any(
    (entry) =>
        entry.id == answer.id && entry.updatedAt.isAfter(answer.updatedAt),
  );

  List<_ServerCopy> owned(GameMedium medium) => [
    for (final copy in everMade(medium))
      if (copy.owned) copy,
  ];

  List<_ServerCopy> everMade(GameMedium medium) =>
      _entries[medium]?.copies ?? const [];

  _ServerEntry _entry(String id) {
    for (final entry in entries) {
      if (entry.id == id) return entry;
    }
    strangerEntries.add(id);
    throw _EntryGone();
  }

  /// The next moment, to order what this server did.
  int moment() => ++_moments;

  _ServerCopy _newCopy(_ServerEntry entry, String? key, {String? by}) {
    final copy = _ServerCopy('copy-${_ids++}', key, _now, madeBy: by)
      ..ownedSince = moment();
    entry.copies.add(copy);
    return copy;
  }

  /// The copy [id] names, whatever became of it, or null for none.
  _ServerCopy? copy(String id) {
    for (final entry in entries) {
      for (final copy in entry.copies) {
        if (copy.id == id) return copy;
      }
    }
    return null;
  }

  /// The copy of [entry] that holds [key], whatever became of it.
  _ServerCopy? _under(_ServerEntry entry, String? key) {
    if (key == null) return null;
    for (final copy in entry.copies) {
      if (copy.key == key) return copy;
    }
    return null;
  }

  /// Brings the entry's removal into line with its copies, as every write
  /// does, and stamps it.
  void _wrote(_ServerEntry entry) {
    _now = _now.add(const Duration(seconds: 1));
    final owns = entry.copies.any((copy) => copy.owned);
    if (owns) {
      entry.removedAt = null;
    } else {
      entry.removedAt ??= _now;
    }
    entry.updatedAt = _now;
  }

  CollectionEntrySnapshot snapshot(_ServerEntry entry) {
    final copies = [
      for (final copy in entry.copies)
        if (copy.owned)
          CollectionCopy(
            id: copy.id,
            createdAt: copy.createdAt,
            clientRequestId: copy.key,
          ),
    ];
    return CollectionEntrySnapshot(
      entry: GameCollection(
        id: entry.id,
        userId: CollectionFixture.userId,
        platformGameId: kFixturePlatformGameId,
        medium: entry.medium,
        quantity: copies.length,
        rating: entry.rating,
        comment: entry.comment,
        deletedAt: entry.removedAt,
        createdAt: DateTime.utc(2026),
        updatedAt: entry.updatedAt,
      ),
      copies: copies,
    );
  }

  /// `POST /game-collections`: a new or removed entry gets one copy, which
  /// keeps [key], and an owned one gets none. A repeat under a key the entry
  /// holds only stamps it: it acquires nothing and writes none of its fields.
  ///
  /// [by] is the op whose request this is, for the test's record.
  CollectionEntrySnapshot addEntry(
    GameMedium medium, {
    int? rating,
    String? comment,
    String? key,
    String? by,
  }) {
    final entry = _entries.putIfAbsent(
      medium,
      () => _ServerEntry('gc-${_ids++}', medium),
    );
    if (_under(entry, key) != null) {
      _wrote(entry);
      return snapshot(entry);
    }
    if (!entry.copies.any((copy) => copy.owned)) _newCopy(entry, key, by: by);
    entry
      ..rating = rating ?? entry.rating
      ..comment = comment ?? entry.comment;
    _wrote(entry);
    return snapshot(entry);
  }

  /// `PATCH /game-collections/:id`, which a removed entry takes too.
  CollectionEntrySnapshot update(String id, UpdateCollectionOperation op) {
    final entry = _entry(id);
    if (op.rating != null) entry.rating = op.rating;
    if (op.comment != null) entry.comment = op.comment;
    if (op.clear.contains(ClearableEntryField.rating)) entry.rating = null;
    if (op.clear.contains(ClearableEntryField.comment)) entry.comment = null;
    _wrote(entry);
    return snapshot(entry);
  }

  /// `DELETE /game-collections/:id`.
  CollectionEntrySnapshot removeEntry(String id) {
    final entry = _entry(id);
    if (entry.removedAt != null) throw _AlreadyRemoved();
    for (final copy in entry.copies) {
      copy.owned = false;
    }
    _wrote(entry);
    return snapshot(entry);
  }

  /// `POST /game-collections/:id/copies`: a repeat under a key answers the
  /// copy the key made, as it stands, and only stamps the entry. Any other
  /// acquires a removed entry again.
  _ServerCopy addCopy(String id, String key, {String? by}) {
    final entry = _entry(id);
    final copy = _under(entry, key) ?? _newCopy(entry, key, by: by);
    _wrote(entry);
    return copy;
  }

  /// `DELETE /game-collections/:id/copies/:copyId`.
  void removeCopy(String id, String copyId) {
    final entry = _entry(id);
    final copies = entry.copies.where((copy) => copy.id == copyId);
    if (copies.isEmpty) strangers.add(copyId);
    if (copies.isEmpty || !copies.single.owned) throw _CopyGone();
    copies.single.owned = false;
    _wrote(entry);
  }

  /// `GET /game-collections/:id`, which answers its owner a removed entry.
  CollectionEntrySnapshot fetch(String id) => snapshot(_entry(id));

  // ── Another device ─────────────────────────────────────────────────────

  void removeEntryElsewhere(GameMedium medium) {
    final entry = _entries[medium];
    if (entry != null && entry.removedAt == null) removeEntry(entry.id);
  }

  void addCopyElsewhere(GameMedium medium) {
    final entry = _entries[medium];
    final key = 'elsewhere-${_ids++}';
    if (entry == null) {
      addEntry(medium, key: key);
    } else {
      _newCopy(entry, key);
      _wrote(entry);
    }
  }

  void removeCopyElsewhere(GameMedium medium, [String? copyId]) {
    final copies = owned(medium);
    if (copies.isEmpty) return;
    removeCopy(_entries[medium]!.id, copyId ?? copies.first.id);
  }

  /// Makes [copyId], or else the last-made copy that is no longer owned, owned
  /// again, by restoring an earlier version of it. A removed entry is back
  /// with it.
  void restoreCopyElsewhere(GameMedium medium, [String? copyId]) {
    final gone = [
      for (final copy in everMade(medium))
        if (!copy.owned && (copyId == null || copy.id == copyId)) copy,
    ];
    if (gone.isEmpty) return;
    gone.last
      ..owned = true
      ..ownedSince = moment();
    _wrote(_entries[medium]!);
  }
}

/// This device: the user's writes, and a sender over the queue.
class _Device {
  _Device(this.f, this.server);

  final CollectionFixture f;
  final _Server server;

  /// The copy each removal the user made here is of, by the removal's queue
  /// entry and the copy's [_identityOf], less the removals discarded since.
  final Map<String, String> _removals = {};

  /// The ones of [_removals] that a removal of the whole game queued.
  final Set<String> _gameRemovals = {};

  /// When each of [_removals] ended, by its queue entry: the server last took
  /// it, or made the answer to the add of its copy that listed no such copy
  /// owned, which ended it unsent once stored. A copy owned since then was
  /// restored, or made, after it.
  final Map<String, int> _endedAt = {};

  /// The op that made each copy added here, by the copy's local id.
  final Map<String, String> _addOf = {};

  /// Answers and reads the server has made that have yet to arrive here.
  final List<({String what, Future<void> Function() arrive})> _late = [];

  /// How many copies each entry may count beyond the ones it holds with no
  /// mark, removed or not.
  ///
  /// None, as a rule: a write from the server lists every copy it counts,
  /// and a write made here moves the count with the copy. The exceptions are
  /// an entry cached before copies were, which lists none until a read, and
  /// an entry a discard brought back after a re-add had replaced its copies,
  /// which counts one. Neither ever grows, and a removed entry carries its
  /// own until a discard brings it back or the server's answer purges it.
  final Map<String, int> _mayCountUnlisted = {};

  /// Which entry each op is for, by its game's medium: the walk holds one
  /// entry of each. An op is noted while its row is stored, and keeps its
  /// entry through every id the entry moves to.
  final Map<String, GameMedium> _entryOf = {};

  /// The ops an answer moved past: still queued, and queued before the op
  /// whose answer was stored last for their entry. The stored entry shows
  /// nothing of them (#429), so nothing queued after them assumed them.
  ///
  /// Kept here from the answers this device stored, and not asked of the
  /// repository, so a discard is checked against what happened and not
  /// against the lookup it uses itself.
  final Set<String> _movedPast = {};

  /// The removal mark the last read merged here was asked with, and the
  /// newest change it brought: what the next read goes by.
  int? _lastMark;
  DateTime? _since;

  /// Whether a read has yet to be merged.
  bool _reading = false;

  /// Whether an answer older than what the server holds was stored.
  bool _staleAnswer = false;

  Future<GameCollection?> entry(GameMedium medium) => f.repo.getCollectionEntry(
    platformGameId: kFixturePlatformGameId,
    medium: medium,
  );

  /// Caches the game again if a purge pruned it.
  Future<void> recache() async {
    if ((await f.db.select(f.db.platformGamesTable).get()).isNotEmpty) return;
    await f.db.delete(f.db.gameAccessTable).go();
    await f.db.delete(f.db.platformGameAccessTable).go();
    if ((await f.db.select(f.db.gamesTable).get()).isEmpty) {
      await seedPlatformGame(f.db, readableBy: CollectionFixture.userId);
    }
  }

  Future<GameCollection> add(GameMedium medium, {int quantity = 1}) async {
    await recache();
    final added = await f.repo.addToCollection(
      platformGameId: kFixturePlatformGameId,
      medium: medium,
      quantity: quantity,
    );
    for (final queued in added.queued) {
      final made = _copyMadeBy(queued.operation);
      if (made != null) _addOf[made] = queued.syncQueueId;
    }
    return added.entry;
  }

  /// Adds a copy to the entry [to], and returns its queue entry.
  Future<SyncQueueEntry> addCopy({required String to}) async {
    final queued = await f.addCopy(to: to);
    _addOf[f.copyIdOf(queued)] = queued.id;
    return queued;
  }

  /// Removes the copy [copyId] of the entry [from].
  Future<void> removeCopy(String copyId, {required String from}) async {
    final identity = _identityOf(copyId);
    final queued = await f.removeCopy(copyId, from: from);
    _removals[queued.id] = identity;
  }

  /// Removes the whole game of the entry [id], as its page does.
  Future<void> removeGame(String id) async {
    final identities = {
      for (final copy in await f.repo.watchCopies(id).first)
        copy.id: _identityOf(copy.id),
    };
    final copies = await f.repo.removeUnconfirmedEntry(id);
    if (copies == null) {
      await f.repo.removeFromCollection(id);
      return;
    }
    for (final (:syncQueueId, :operation) in copies) {
      _removals[syncQueueId] =
          identities[(operation as RemoveCopyOperation).copyId]!;
      _gameRemovals.add(syncQueueId);
    }
  }

  /// What tells the copy [copyId] for good, under its local id or the
  /// server's: the op that made it, for one added here, and the server's id
  /// for any other.
  String _identityOf(String copyId) =>
      _addOf[copyId] ?? server.copy(copyId)?.identity ?? copyId;

  /// The ids of the queue entries not yet completed.
  Future<Set<String>> _outstanding() async => {
    for (final queued in await f.queue.getOutstandingEntries()) queued.id,
  };

  static String _targetOf(SyncOperation op) => switch (op) {
    AddToCollectionOperation(:final localId) => localId,
    UpdateCollectionOperation(:final collectionId) => collectionId,
    RemoveFromCollectionOperation(:final collectionId) => collectionId,
    AddCopyOperation(:final collectionId) => collectionId,
    RemoveCopyOperation(:final collectionId) => collectionId,
    SetCollectionSharingOperation() ||
    ExcludeGameOperation() ||
    RestoreExcludedGameOperation() ||
    CreateHouseholdOperation() ||
    CreateEventOperation() => throw StateError('not a collection op'),
  };

  static String? _copyMadeBy(SyncOperation op) => switch (op) {
    AddCopyOperation(:final clientRequestId) => clientRequestId,
    AddToCollectionOperation(:final copyId) => copyId,
    _ => null,
  };

  /// Whether [op] makes the server own the entry again: either add.
  static bool _acquires(SyncOperation op) =>
      op is AddCopyOperation || op is AddToCollectionOperation;

  /// Notes the entry of each op not noted yet, while its row can say.
  Future<void> _noteEntries() async {
    final rows = {for (final row in await f.rows()) row.id: row.medium};
    for (final queued in await f.queue.getOutstandingEntries()) {
      if (_entryOf.containsKey(queued.id)) continue;
      final op = queued.operation;
      final medium = op is AddToCollectionOperation
          ? op.medium
          : rows[_targetOf(op)] ??
                server.entries
                    .where((entry) => entry.id == _targetOf(op))
                    .firstOrNull
                    ?.medium
                    .toWire();
      if (medium != null) _entryOf[queued.id] = GameMedium.fromWire(medium);
    }
  }

  /// Notes what the answer to the op [id] moves past, just before it is
  /// stored: the ops of its entry queued before it, which the entry then
  /// shows nothing of. The ones queued after it are replayed over the
  /// answer, so the entry shows them again, whatever an earlier answer had
  /// moved past.
  ///
  /// An op the queue no longer holds (pruned since its first answer, or
  /// discarded) has no place in it: its answer is stored with every op of
  /// the entry over it.
  Future<void> _noteMovedPast(String id) async {
    await _noteEntries();
    final medium = _entryOf[id];
    if (medium == null) return;
    final ofEntry = [
      for (final queued in await f.queue.getAllEntries())
        if (_entryOf[queued.id] == medium) queued,
    ];
    _movedPast.removeAll(ofEntry.map((queued) => queued.id));
    final at = ofEntry.indexWhere((queued) => queued.id == id);
    if (at < 0) return;
    for (final queued in ofEntry.take(at)) {
      if (queued.status != SyncStatus.completed) _movedPast.add(queued.id);
    }
  }

  /// Prunes the completed ops from the queue, as the daily sweep does. The
  /// repository can then no longer tell which op was delivered last, and
  /// takes every op still queued as one the entry shows.
  Future<void> prune() async {
    await f.queue.purgeCompleted();
    _movedPast.clear();
  }

  /// Starts the app again over the same database: a new repository, which
  /// remembers nothing the old one held in memory. Answers and reads on
  /// their way are lost, claims are handed back, and the first read is of
  /// everything.
  Future<void> restart() async {
    _late.clear();
    _reading = false;
    f.repo = f.otherTab();
    _lastMark = null;
    _since = null;
    for (final queued in await f.queue.getOutstandingEntries()) {
      if (queued.status == SyncStatus.inProgress) {
        await f.queue.release(queued.id);
      }
    }
  }

  /// The ops a sender may take now, by the order rules it keeps.
  Future<List<SyncQueueEntry>> sendable() async => _sendableOf(
    await f.queue.getOutstandingEntries(),
    localOnly: await f.repo.getLocalOnlyIds(),
  );

  /// The entries whose queued ops, sent in turn with nothing retried or
  /// discarded, include an add that acquires the entry.
  Future<Set<String>> _awaitingAnAdd() async {
    final localOnly = await f.repo.getLocalOnlyIds();
    final awaiting = <String>{};
    var left = await f.queue.getOutstandingEntries();
    while (true) {
      final next = _sendableOf(left, localOnly: localOnly).firstOrNull;
      if (next == null) return awaiting;
      if (_acquires(next.operation)) awaiting.add(_targetOf(next.operation));
      left = [
        for (final queued in left)
          if (queued.id != next.id) queued,
      ];
    }
  }

  /// The ops of [outstanding] a sender may take.
  static List<SyncQueueEntry> _sendableOf(
    List<SyncQueueEntry> outstanding, {
    required Set<String> localOnly,
  }) {
    final ready = <SyncQueueEntry>[];
    for (final (index, queued) in outstanding.indexed) {
      if (queued.isExhausted) continue;
      final op = queued.operation;
      final earlier = [
        for (final other in outstanding.take(index))
          if (_targetOf(other.operation) == _targetOf(op)) other,
      ];
      bool behindEntryAdd(SyncOperation op, Iterable<SyncQueueEntry> earlier) =>
          op is! AddToCollectionOperation &&
          localOnly.contains(_targetOf(op)) &&
          earlier.any((other) => other.operation is AddToCollectionOperation);
      bool heldAlone(SyncQueueEntry other) {
        final before = earlier.takeWhile((first) => first.id != other.id);
        return !behindEntryAdd(other.operation, before) &&
            _behindCopyAdd(other.operation, before);
      }

      if (earlier.any((other) => !other.isExhausted && !heldAlone(other))) {
        continue;
      }
      if (behindEntryAdd(op, earlier)) continue;
      if (op is AddToCollectionOperation && earlier.any(heldAlone)) continue;
      if (op is RemoveCopyOperation &&
          earlier.any((other) => _copyMadeBy(other.operation) == op.copyId)) {
        continue;
      }
      ready.add(queued);
    }
    return ready;
  }

  /// Whether [op] removes a copy that a copy add in [earlier] makes.
  static bool _behindCopyAdd(
    SyncOperation op,
    Iterable<SyncQueueEntry> earlier,
  ) =>
      op is RemoveCopyOperation &&
      earlier.any((other) {
        final add = other.operation;
        return add is AddCopyOperation && add.copyId == op.copyId;
      });

  /// Sends the first op a sender may take, if there is one.
  Future<bool> send(_Outcome outcome, [Random? random]) async {
    final ready = await sendable();
    if (ready.isEmpty) return false;
    await _deliver(
      random == null ? ready.first : ready[random.nextInt(ready.length)],
      outcome,
      again: random != null && random.nextInt(3) == 0,
    );
    return true;
  }

  /// One attempt at [queued]. [again] hands a claim whose answer is late back
  /// at once, as an expired lease does, so the op can be sent a second time
  /// before the first answer arrives.
  Future<void> _deliver(
    SyncQueueEntry queued,
    _Outcome outcome, {
    bool again = false,
  }) async {
    final id = queued.id;
    if (outcome == _Outcome.refused) {
      return f.queue.park(id, error: 'rejected: 400');
    }
    if (!await f.queue.claim(id, payload: queued.payload)) return;
    if (outcome == _Outcome.dropped) {
      return f.queue.markFailed(id, error: 'timeout');
    }
    final answer = await _request(queued);
    // Refused by the server for good, and parked.
    if (answer == null) return;
    Future<void> acknowledge() async {
      await _noteMovedPast(id);
      await answer();
    }

    switch (outcome) {
      case _Outcome.delivered:
        await acknowledge();
      case _Outcome.answerLost:
        await f.queue.markFailed(id, error: 'timeout');
      case _Outcome.late:
        _late.add((
          what: 'the answer to ${queued.operation.runtimeType} $id',
          arrive: acknowledge,
        ));
        if (again) await f.queue.release(id);
      case _Outcome.dropped || _Outcome.refused:
        throw StateError('handled above');
    }
  }

  /// Has the server do [queued], and returns what stores its answer here, to
  /// run when that answer arrives. Null when the server refused the op for
  /// good, which parks it.
  Future<Future<void> Function()?> _request(SyncQueueEntry queued) async {
    final id = queued.id;
    final op = queued.operation;
    Future<void> Function() reconcile(
      CollectionEntrySnapshot answer, [
      CopyMove? copyMove,
    ]) => () {
      // An answer that shows the entry owned, arriving after the server
      // wrote the entry again, is stored all the same (#430 accepts that).
      // What it leaves stale is put right by the next read of everything,
      // and not by a read of what changed: the entry did not, since the read
      // before. One that shows it removed moves the removal mark itself.
      if (answer.entry.deletedAt == null && server.wroteSince(answer.entry)) {
        _staleAnswer = true;
      }
      return f.repo.reconcileFromServer(
        answer,
        completedSyncQueueId: id,
        copyMove: copyMove,
      );
    };

    try {
      switch (op) {
        case AddToCollectionOperation(:final copyId):
          final answer = server.addEntry(
            GameMedium.fromWire(op.medium),
            rating: op.rating,
            comment: op.comment,
            key: copyId,
            by: id,
          );
          final listed = server
              .owned(GameMedium.fromWire(op.medium))
              .any((copy) => copy.madeBy == id);
          final answeredAt = server.moment();
          // As the sender tells the copy an add made: by its key.
          final store = reconcile(
            answer,
            copyId == null
                ? null
                : (
                    localId: copyId,
                    serverId: [
                      for (final copy in answer.copies)
                        if (copy.isOwned && copy.clientRequestId == copyId)
                          copy.id,
                    ].firstOrNull,
                  ),
          );
          return () async {
            final before = await _outstanding();
            await store();
            if (listed) return;
            // The removals of its copy that this answer ended unsent.
            final ended = before.difference(await _outstanding());
            for (final removal in _removals.keys) {
              if (_removals[removal] == id && ended.contains(removal)) {
                _endedAt[removal] = answeredAt;
              }
            }
          };
        case UpdateCollectionOperation(:final collectionId):
          return reconcile(
            op.isEmpty
                ? server.fetch(collectionId)
                : server.update(collectionId, op),
          );
        case RemoveFromCollectionOperation(:final collectionId):
          server.entryRemovals++;
          try {
            return reconcile(server.removeEntry(collectionId));
          } on _AlreadyRemoved {
            return () => f.repo.confirmRemoved(
              collectionId,
              completedSyncQueueId: id,
            );
          }
        case AddCopyOperation(:final collectionId, :final clientRequestId):
          final copy = server.addCopy(collectionId, clientRequestId, by: id);
          return reconcile(server.fetch(collectionId), (
            localId: clientRequestId,
            serverId: copy.id,
          ));
        case RemoveCopyOperation(:final collectionId, :final copyId):
          // What can't be undone: another device's copy deleted, or any but
          // the one the user removed with this op.
          expect(
            _identityOf(copyId),
            _removals[id],
            reason: 'a removal sent for a copy the user did not remove with it',
          );
          try {
            server.removeCopy(collectionId, copyId);
          } on _CopyGone {
            // Removed already: the work is done.
          }
          _endedAt[id] = server.moment();
          return reconcile(server.fetch(collectionId));
        case SetCollectionSharingOperation() ||
            ExcludeGameOperation() ||
            RestoreExcludedGameOperation() ||
            CreateHouseholdOperation() ||
            CreateEventOperation():
          throw StateError('not a collection op');
      }
    } on _EntryGone {
      // The copy was never made, or there is nothing left to edit: the op
      // waits to be discarded. A removal of nothing is done.
      if (op is AddCopyOperation || op is UpdateCollectionOperation) {
        await f.queue.park(id, error: 'rejected: 404');
        return null;
      }
      return () => f.repo.confirmRemoved(
        _targetOf(op),
        completedSyncQueueId: id,
      );
    }
  }

  /// Reads what the server holds now, removed entries included, and returns
  /// what merges it here.
  ///
  /// As the hydrator does, it reads everything only when the removal mark
  /// has moved since the last read that was merged. Otherwise it reads what
  /// changed since that one. So an entry this device holds wrongly, that did
  /// not change on the server, is put right only if the mark moved for it.
  Future<Future<void> Function()> _read() async {
    final mark = await f.repo.removalMark();
    final since = mark == _lastMark ? _since : null;
    final page = [
      for (final entry in server.entries)
        if (since == null || !entry.updatedAt.isBefore(since))
          server.snapshot(entry),
    ];
    _reading = true;
    return () async {
      _reading = false;
      // A hydrate caches its page's summaries before it merges the entries.
      await recache();
      await f.repo.mergeFromServer(page, removalsSince: mark);
      _lastMark = mark;
      for (final snapshot in page) {
        final at = snapshot.entry.updatedAt;
        if (_since == null || at.isAfter(_since!)) _since = at;
      }
    };
  }

  /// Merges what the server holds, as a read asked for just now. One read
  /// runs at a time: while one has yet to be merged, this does nothing.
  ///
  /// Checks what becomes of an entry that stands here removed and local-only,
  /// kept for an add. It is left as it was while an add for it is still to be
  /// sent. Otherwise it is stored when the server owns it, whether the read
  /// was of everything or of what changed: no owned game stays hidden behind
  /// an add that only the user can free, unless a removal of theirs still
  /// queued hides it.
  Future<void> hydrate() async {
    if (_reading) return;
    // Without the row's record of the server's copy, which the read refreshes
    // (#548) while it writes nothing else of the row.
    List<GameCollectionsTableData> kept(List<GameCollectionsTableData> rows) =>
        [
          for (final row in rows)
            if (row.deletedAt != null && row.isLocalOnly)
              row.copyWith(serverCopy: const Value(null)),
        ];
    final before = kept(await f.rows());
    final awaiting = await _awaitingAnAdd();

    await (await _read())();

    final after = kept(await f.rows());
    for (final row in before) {
      if (!awaiting.contains(row.id)) continue;
      expect(
        after,
        contains(row),
        reason: 'a read wrote over an entry an add is still to settle',
      );
    }
    final outstanding = await f.queue.getOutstandingEntries();
    for (final entry in server.entries) {
      if (entry.removedAt != null || awaiting.contains(entry.id)) continue;
      // Whole, by its own removal or by each copy's, which hides what another
      // device has added too.
      final removedHere = outstanding.any(
        (queued) =>
            _targetOf(queued.operation) == entry.id &&
            (queued.operation is RemoveFromCollectionOperation ||
                _gameRemovals.contains(queued.id)),
      );
      // By what each removal is of, since one behind a stuck add that landed
      // still names the copy by its local id.
      final removing = {
        for (final queued in outstanding) ?_removals[queued.id],
      };
      if (removedHere ||
          entry.copies.every(
            (copy) => !copy.owned || removing.contains(copy.identity),
          )) {
        continue;
      }
      expect(
        after.map((row) => row.id),
        isNot(contains(entry.id)),
        reason: 'an owned entry hidden behind a stuck add',
      );
    }
  }

  /// Starts with both entries as an earlier version cached them: counted,
  /// with no copy stored.
  Future<void> seedMigrated() async {
    for (final medium in GameMedium.values.take(2)) {
      server
        ..addEntry(medium, rating: 4)
        ..addCopyElsewhere(medium);
    }
    server.addCopyElsewhere(GameMedium.physical);
    await hydrate();
    await f.db.delete(f.db.collectionCopiesTable).go();
    for (final row in await f.rows()) {
      _mayCountUnlisted[row.id] = row.quantity;
    }
  }

  /// How many copies each entry counts beyond the ones it lists as owned. A
  /// removed entry that kept its count lists none.
  Future<Map<String, int>> _unlisted() async {
    final copies = await f.allCopyRows();
    return {
      for (final row in await f.rows())
        row.id:
            row.quantity -
            copies
                .where(
                  (copy) => copy.entryId == row.id && copy.removedAt == null,
                )
                .length,
    };
  }

  /// Discards [stuck], and checks it took nothing with it that its own rule
  /// does not cover: a removal or an add the user still wants must stay
  /// queued.
  Future<void> _discard(SyncQueueEntry stuck) async {
    final op = stuck.operation;
    final target = _targetOf(op);
    final before = await f.queue.getOutstandingEntries();
    final later = [
      for (final queued in before.skipWhile((q) => q.id != stuck.id).skip(1))
        if (_targetOf(queued.operation) == target) queued,
    ];
    final rows = await f.rows();
    final row = rows.where((row) => row.id == target).firstOrNull;
    await _noteEntries();
    // An entry removal, and an entry add of an entry the server has yet to
    // see, go with every op queued after them: those ops assumed it. Not
    // when an answer stored since moved past it. Nor an entry removal that
    // is not followed as one the entry shows is: a removed entry takes no
    // op but an entry add, so either that is the op queued right after it,
    // or nothing is and the entry is removed. This reads the queue and the
    // row as they are, whatever the queue still remembers of what was
    // delivered. Any other op goes alone, but for the removals of the copy
    // an add made.
    final passed = _movedPast.contains(stuck.id);
    final takesLater = switch (op) {
      RemoveFromCollectionOperation() =>
        row == null ||
            (!passed &&
                (later.isEmpty
                    ? row.deletedAt != null
                    : later.first.operation is AddToCollectionOperation)),
      AddToCollectionOperation() => row == null || (!passed && row.isLocalOnly),
      _ => false,
    };
    final made = _copyMadeBy(op);
    final mayGo = {
      for (final queued in later)
        if (takesLater ||
            (made != null &&
                queued.operation is RemoveCopyOperation &&
                (queued.operation as RemoveCopyOperation).copyId == made))
          queued.id,
    };
    final unlisted = await _unlisted();

    try {
      await f.repo.discardQueuedOp(stuck.id);
      // The refusal the repository documents: an op the discard would take
      // with it is being sent, and nothing changed.
      // ignore: avoid_catching_errors
    } on StateError {
      return;
    }

    final after = await _outstanding();
    for (final queued in before) {
      if (queued.id == stuck.id || after.contains(queued.id)) continue;
      expect(
        mayGo,
        contains(queued.id),
        reason:
            'discarding ${op.runtimeType} took ${queued.operation.runtimeType} '
            '${queued.payload} with it',
      );
    }
    // The removals given up: the one discarded, and the ones it took with it.
    for (final queued in before) {
      if (!after.contains(queued.id)) _removals.remove(queued.id);
    }
    // A discard never makes an entry count copies it does not list: only
    // the ones it counted so before, or the one a live entry always counts.
    // "Before" holds for a removed entry as for a live one. A removed entry
    // keeps its copies with no mark and the count that goes with them, so
    // what it counts beyond them is what it carried into its removal, and
    // [check] holds that to what it was allowed after every step.
    final unlistedNow = await _unlisted();
    final rowsNow = await f.rows();
    for (final rowNow in rowsNow) {
      if (rowNow.deletedAt != null) continue;
      final extra = unlistedNow[rowNow.id]!;
      if (rowNow.quantity > 1) {
        expect(
          extra,
          lessThanOrEqualTo(unlisted[rowNow.id] ?? 0),
          reason:
              'discarding ${op.runtimeType} left ${rowNow.id} counting '
              '${rowNow.quantity} and owning ${rowNow.quantity - extra}',
        );
      }
      _mayCountUnlisted[rowNow.id] = extra;
    }
    // Nor does discarding anything but an entry removal bring back an entry
    // that an entry removal still queued removes, with no add queued after
    // it. Only a removal the entry shows counts: with one an answer moved
    // past still queued, the entry was back in the collection, as it is
    // again now. The walk's record says which were moved past, until a
    // prune empties it. The queue as it stood says it too, by the rule above:
    // a removal the entry shows is followed by an entry add or by nothing.
    if (row != null &&
        row.deletedAt != null &&
        op is! RemoveFromCollectionOperation) {
      final stood = [
        for (final queued in before)
          if (_targetOf(queued.operation) == target) queued,
      ];
      final removing = {
        for (final (index, queued) in stood.indexed)
          if (queued.operation is RemoveFromCollectionOperation &&
              !_movedPast.contains(queued.id) &&
              (index == stood.length - 1 ||
                  stood[index + 1].operation is AddToCollectionOperation))
            queued.id,
      };
      final left = [
        for (final queued in await f.queue.getOutstandingEntries())
          if (_targetOf(queued.operation) == target &&
              !_movedPast.contains(queued.id))
            queued,
      ];
      final removal = left.lastIndexWhere(
        (queued) => removing.contains(queued.id),
      );
      if (removal >= 0 &&
          !left
              .skip(removal + 1)
              .any((queued) => _acquires(queued.operation))) {
        expect(
          rowsNow.where((now) => now.id == target && now.deletedAt == null),
          isEmpty,
          reason:
              'discarding ${op.runtimeType} brought back an entry whose '
              'removal is still queued',
        );
      }
    }
  }

  /// Lets every late answer arrive, and empties the queue: by retrying every
  /// stuck op and sending until nothing is queued, or, with [giveUp], by
  /// refusing every op and discarding them in an order [giveUp] draws. Then
  /// reads the server once more, and checks this device holds what it holds.
  Future<void> settle({Random? giveUp}) async {
    while (_late.isNotEmpty) {
      final late = _late.removeAt(0);
      await late.arrive();
      printOnFailure('settling: ${late.what}\n${await _state()}');
      await check('settling, ${late.what}');
    }
    for (var round = 0; ; round++) {
      final outstanding = await f.queue.getOutstandingEntries();
      if (outstanding.isEmpty) break;
      if (giveUp != null) {
        for (final queued in outstanding) {
          if (queued.status == SyncStatus.inProgress) {
            await f.queue.release(queued.id);
          }
          await f.queue.park(queued.id, error: 'rejected: 400');
        }
        final one = outstanding[giveUp.nextInt(outstanding.length)];
        await _discard(await f.queued(one.id));
        printOnFailure(
          'settling: discarded ${one.operation.runtimeType} ${one.id}\n'
          '${await _state()}',
        );
        await check('settling, a discard');
        continue;
      }
      expect(
        round,
        lessThan(200),
        reason:
            'ops that never settle: ${[
              for (final queued in outstanding) queued.operation,
            ]}',
      );
      for (final queued in outstanding) {
        if (queued.isStuck) await f.queue.retry(queued.id);
      }
      await send(_Outcome.delivered);
      printOnFailure('settling: sent\n${await _state()}');
      await check('settling');
    }
    // A stale answer stored along the way waits for a read of everything.
    if (_staleAnswer) _lastMark = null;
    await hydrate();
    printOnFailure('the last read\n${await _state()}');
    await check('the last read');

    final rows = await f.rows();
    final copies = await f.allCopyRows();
    final live = [
      for (final entry in server.entries)
        if (entry.removedAt == null) entry,
    ];
    expect(
      {for (final row in rows) row.id},
      {
        for (final entry in live) entry.id,
      },
      reason: 'the entries the server has, and no removed one',
    );
    for (final entry in live) {
      final row = rows.singleWhere((row) => row.id == entry.id);
      final owned = {
        for (final copy in entry.copies)
          if (copy.owned) copy.id,
      };
      expect(row.deletedAt, isNull);
      expect(row.isDirty, isFalse);
      expect(row.isLocalOnly, isFalse);
      expect(row.quantity, owned.length);
      expect(row.rating, entry.rating);
      expect(row.comment, entry.comment);
      expect({
        for (final copy in copies)
          if (copy.entryId == row.id) copy.id,
      }, owned);
    }
    expect(copies.where((copy) => copy.isLocalOnly), isEmpty);
    expect(copies.where((copy) => copy.removedAt != null), isEmpty);
    // No copy survives a removal the user made here, unless they gave every
    // change up, or the copy became owned again after that removal ended.
    if (giveUp != null) return;
    for (final entry in server.entries) {
      for (final copy in entry.copies) {
        if (!copy.owned) continue;
        for (final MapEntry(key: removal, value: of) in _removals.entries) {
          if (of != copy.identity) continue;
          expect(
            _endedAt[removal],
            allOf(isNotNull, lessThan(copy.ownedSince)),
            reason: 'a copy removed here is still owned: ${copy.id}',
          );
        }
      }
    }
  }

  /// What must hold after every step, whatever is queued.
  Future<void> check(String after) async {
    await _noteEntries();
    expect(server.strangers, isEmpty, reason: 'after $after');
    expect(server.strangerEntries, isEmpty, reason: 'after $after');

    final rows = {for (final row in await f.rows()) row.id: row};
    final copies = await f.allCopyRows();
    final ops = await f.ops();
    final made = {for (final op in ops) ?_copyMadeBy(op)};
    final removing = {
      for (final op in ops)
        if (op case RemoveCopyOperation(:final copyId)) copyId,
    };
    final targets = {for (final op in ops) _targetOf(op)};
    final acquired = {
      for (final op in ops)
        if (_acquires(op)) _targetOf(op),
    };

    for (final copy in copies) {
      if (copy.isLocalOnly) {
        expect(
          made,
          contains(copy.id),
          reason: 'after $after: a copy added here with no add queued',
        );
      }
      // A copy is marked by a removal of its own alone: the removal of its
      // entry marks none.
      if (copy.removedAt != null) {
        expect(
          removing,
          contains(copy.id),
          reason: 'after $after: a copy being removed with no removal queued',
        );
      }
    }
    for (final row in rows.values) {
      final owned = copies
          .where((copy) => copy.entryId == row.id && copy.removedAt == null)
          .length;
      if (row.deletedAt == null) {
        expect(
          row.quantity,
          greaterThan(0),
          reason: 'after $after: a live entry counting none',
        );
      }
      // An entry counts the copies it holds with no mark, removed or not: a
      // removed one keeps them, and its count, for a discard to bring back.
      // What it may count beyond them never grows.
      final unlisted = row.quantity - owned;
      final state = row.deletedAt == null ? 'a live' : 'a removed';
      expect(
        unlisted,
        inInclusiveRange(0, _mayCountUnlisted[row.id] ?? 0),
        reason:
            'after $after: $state entry counting ${row.quantity} and '
            'holding $owned with no mark',
      );
      _mayCountUnlisted[row.id] = unlisted;
      if (!targets.contains(row.id)) {
        expect(
          row.isDirty,
          isFalse,
          reason: 'after $after: an entry waiting on no op',
        );
      }
      if (row.isLocalOnly) {
        expect(
          acquired,
          contains(row.id),
          reason:
              'after $after: an entry the server has yet to see, with no '
              'add queued that would show it',
        );
      }
    }
    // An add that will make the server own its entry again always has that
    // entry here, removed or not: its answer is stored over it, and the game
    // it names stays cached for that.
    for (final id in acquired) {
      expect(
        rows,
        contains(id),
        reason: 'after $after: an add queued for an entry that is not stored',
      );
      // Dirty, so no read purges or replaces it meanwhile.
      expect(
        rows[id]!.isDirty,
        isTrue,
        reason: 'after $after: an add queued for an entry a read may purge',
      );
    }
  }

  /// [steps] random steps of the user, the sender, another device and a
  /// hydrate, each checked, and then [settle].
  ///
  /// With [late], some answers and reads arrive after later steps, and some
  /// ops are sent a second time before their first answer arrives. With
  /// [migrated], the walk starts from entries cached before copies were.
  /// With [giveUp], it ends with every op still queued refused and
  /// discarded, in a random order, instead of sent. With [prune], completed
  /// ops are pruned from the queue before some steps, and with [restart],
  /// the app starts again before some.
  Future<void> walk(
    Random random, {
    required int steps,
    bool late = false,
    bool migrated = false,
    bool giveUp = false,
    bool prune = false,
    bool restart = false,
  }) async {
    if (migrated) await seedMigrated();
    const mediums = [GameMedium.physical, GameMedium.digital];
    for (var step = 0; step < steps; step++) {
      final medium = mediums[random.nextInt(mediums.length)];
      final held = await entry(medium);
      final String did;
      // Not while an answer is on its way: its op would be pruned under it.
      if (prune && _late.isEmpty && random.nextInt(8) == 0) {
        await this.prune();
        printOnFailure('$step: completed ops pruned');
      }
      if (restart && !_reading && random.nextInt(12) == 0) {
        await this.restart();
        printOnFailure('$step: restarted');
      }
      switch (random.nextInt(late ? 15 : 12)) {
        case 0:
          did = 'add';
          await add(medium, quantity: 1 + random.nextInt(3));
        case 1 when held != null:
          did = 'add a copy';
          await addCopy(to: held.id);
        case 2 || 3 when held != null:
          did = 'remove a copy';
          final copies = await _ownedCopies(held.id);
          if (copies.isEmpty) continue;
          final copyId = copies[random.nextInt(copies.length)];
          await removeCopy(copyId, from: held.id);
        case 4 when held != null:
          // Not by a draw, which would make every other step another.
          if (step.isEven) {
            did = 'remove the game';
            await removeGame(held.id);
          } else {
            did = 'remove the entry';
            await f.repo.removeFromCollection(held.id);
          }
        case 5 when held != null:
          did = 'edit';
          await f.repo.updateCollectionEntry(
            id: held.id,
            rating: held.rating == null ? 1 + random.nextInt(10) : null,
            clear: {if (held.rating != null) ClearableEntryField.rating},
          );
        case 6:
          did = 'another device';
          switch (random.nextInt(4)) {
            case 0:
              server.addCopyElsewhere(medium);
            case 1:
              server.removeCopyElsewhere(medium);
            case 2:
              final gone = [
                for (final copy in server.everMade(medium))
                  if (!copy.owned) copy.id,
              ];
              if (gone.isEmpty) continue;
              server.restoreCopyElsewhere(
                medium,
                gone[random.nextInt(gone.length)],
              );
            default:
              server.removeEntryElsewhere(medium);
          }
        case 7:
          did = 'hydrate';
          await hydrate();
        case 8:
          final stuck = [
            for (final queued in await f.queue.getOutstandingEntries())
              if (queued.isStuck) queued,
          ];
          if (stuck.isEmpty) continue;
          final one = stuck[random.nextInt(stuck.length)];
          if (random.nextBool()) {
            did = 'discard ${one.operation.runtimeType} ${one.id}';
            await _discard(one);
          } else {
            did = 'retry';
            await f.queue.retry(one.id);
          }
        case 12:
          if (_reading) continue;
          did = 'a read, to be merged later';
          _late.add((what: 'a read', arrive: await _read()));
        case 13 || 14:
          if (_late.isEmpty) continue;
          final arriving = _late.removeAt(random.nextInt(_late.length));
          did = 'arrives: ${arriving.what}';
          await arriving.arrive();
        default:
          final outcome = switch (random.nextInt(late ? 13 : 10)) {
            < 6 => _Outcome.delivered,
            < 8 => _Outcome.answerLost,
            8 => _Outcome.dropped,
            9 => _Outcome.refused,
            _ => _Outcome.late,
          };
          did = 'send, ${outcome.name}';
          if (!await send(outcome, random)) continue;
      }
      printOnFailure('$step: $did, $medium\n${await _state()}');
      await check('step $step ($did)');
    }
    await settle(giveUp: giveUp ? Random(17) : null);
  }

  /// The copies the user owns of [entryId] here, in an order that does not
  /// depend on the ids minted for them, so a seed walks the same way every
  /// run: the server's by id, then this device's as their adds were queued.
  Future<List<String>> _ownedCopies(String entryId) async {
    final copies = await f.repo.watchCopies(entryId).first;
    final queuedAt = <String, int>{};
    for (final (index, op) in (await f.ops()).indexed) {
      final made = _copyMadeBy(op);
      if (made != null) queuedAt[made] = index;
    }
    return [
      ...[
        for (final copy in copies)
          if (!copy.isLocalOnly) copy.id,
      ]..sort(),
      ...[
        for (final copy in copies)
          if (copy.isLocalOnly) copy.id,
      ]..sort((a, b) => (queuedAt[a] ?? -1).compareTo(queuedAt[b] ?? -1)),
    ];
  }

  /// Everything stored, queued and held by the server, for a failed walk to
  /// print.
  Future<String> _state() async {
    String flags(Map<String, bool> named) => [
      for (final MapEntry(:key, :value) in named.entries)
        if (value) ' $key',
    ].join();
    String serverCopy(_ServerCopy copy) => [
      copy.id,
      if (copy.key != null) '=${copy.key}',
      if (copy.madeBy != null) ' by ${copy.madeBy}',
      if (!copy.owned) ' gone',
    ].join();

    final lines = <String>[];
    for (final row in await f.rows()) {
      final marks = flags({
        'removed': row.deletedAt != null,
        'dirty': row.isDirty,
        'local-only': row.isLocalOnly,
      });
      lines.add('  row ${row.id} ${row.medium} x${row.quantity}$marks');
    }
    for (final copy in await f.allCopyRows()) {
      final marks = flags({
        'being removed': copy.removedAt != null,
        'local-only': copy.isLocalOnly,
      });
      lines.add('  copy ${copy.id} of ${copy.entryId}$marks');
    }
    for (final queued in await f.queue.getOutstandingEntries()) {
      final tried = '${queued.status.name} ${queued.retryCount}';
      lines.add('  op ${queued.payload} $tried');
    }
    for (final entry in server.entries) {
      final marks = flags({'removed': entry.removedAt != null});
      final copies = entry.copies.map(serverCopy).toList();
      lines.add('  server ${entry.id} ${entry.medium.name}$marks $copies');
    }
    return lines.join('\n');
  }
}
