import 'dart:math';

import 'package:drift/drift.dart' show BooleanExpressionOperators, Value;
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/collection_server_copy.dart';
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
  // The seed picks the kind of walk, so every 64 walks hold each mix of:
  // answers and reads that arrive late, with ops sent twice; a start from
  // entries cached before copies were, one of them edited before rows
  // recorded the server's copy, and now and then a copy a newer build
  // recorded, which this one can't read (#548); an end where every op still
  // queued is refused and discarded instead of sent, checked before any read
  // against what the server last sent (#548), from the state the walk left
  // or after a read of everything; completed ops pruned from the queue along
  // the way; and restarts along the way, and before those discards. Each of
  // the last four can be set for every walk instead: `--dart-define=ENDING=`
  // `send` or `discard`, and `--dart-define=READ_FIRST=`, `PRUNE=` or
  // `RESTART=` `true` or `false`.
  const first = int.fromEnvironment('FIRST_WALK');
  const walks = int.fromEnvironment('WALKS', defaultValue: 80);
  const ending = String.fromEnvironment('ENDING');
  const readingFirst = String.fromEnvironment('READ_FIRST');
  const pruning = String.fromEnvironment('PRUNE');
  const restarting = String.fromEnvironment('RESTART');
  // With every walk discarded at the end, how many left an entry the record
  // of what the server sent could not check.
  final unchecked = <String>[];
  for (var seed = first; seed < first + walks; seed++) {
    final late = seed.isOdd;
    final migrated = seed % 4 >= 2;
    final giveUp = ending.isEmpty ? seed % 8 >= 4 : ending == 'discard';
    final prune = pruning.isEmpty ? seed % 16 >= 8 : pruning == 'true';
    final restart = restarting.isEmpty ? seed % 32 >= 16 : restarting == 'true';
    final readFirst =
        giveUp &&
        (readingFirst.isEmpty ? seed % 64 >= 32 : readingFirst == 'true');
    final kind = [
      if (late) 'late answers',
      if (migrated) 'entries cached before copies',
      if (giveUp)
        'every op discarded at the end${readFirst ? ' after a read' : ''}',
      if (prune) 'completed ops pruned',
      if (restart) 'restarts',
    ].join(', ');
    test('a random walk ends as the server has it '
        '(seed $seed${kind.isEmpty ? '' : ', $kind'})', () async {
      _tally.walk = seed;
      await device.walk(
        Random(seed),
        steps: 70,
        late: late,
        migrated: migrated,
        giveUp: giveUp,
        readFirst: readFirst,
        prune: prune,
        restart: restart,
      );
      unchecked.addAll([
        for (final why in device.uncheckedAtTheEnd) 'seed $seed, $why',
      ]);
    });
  }
  tearDownAll(() {
    if (unchecked.isNotEmpty) {
      // A count to watch, not a failure: it names the entries the model
      // can't follow to the end (`uncheckedAtTheEnd`).
      // ignore: avoid_print
      print('Entries left unchecked at the end: $unchecked');
    }
    // `--dart-define=TALLY=true` prints how often each kind of step and
    // check came up, to show the walks reach what they claim to.
    if (const bool.fromEnvironment('TALLY')) {
      // Asked for: a count to read, not a failure.
      // ignore: avoid_print
      print(_tally.describe());
    }
  });
}

/// How often the walks reached each kind of step and check, by name.
class _Tally {
  final Map<String, int> _counts = {};
  final Map<String, Set<int>> _walks = {};
  int walk = 0;

  void count(String what) {
    _counts[what] = (_counts[what] ?? 0) + 1;
    (_walks[what] ??= {}).add(walk);
  }

  String describe() => [
    'Tally (times, walks):',
    for (final what in _counts.keys.toList()..sort())
      '  $what: ${_counts[what]}, ${_walks[what]!.length}',
  ].join('\n');
}

final _tally = _Tally();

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

  /// What the user last wrote of it, as an edit the server confirmed outside
  /// the queue writes it.
  String? note;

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

/// A read asked for and not yet merged: the entries whose removal this
/// device confirmed since it was asked, which a live copy in it must not
/// bring back.
class _Asked {
  /// Confirmed since, for certain.
  final Set<GameMedium> removed = {};

  /// Perhaps confirmed since: a removal the server reports done already is
  /// counted only when a row is stored under the id the op names, which this
  /// record doesn't follow.
  final Set<GameMedium> perhapsRemoved = {};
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
            note: copy.note,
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

  /// Whether the server gave an entry the id [id].
  bool holds(String id) => entries.any((entry) => entry.id == id);

  /// `PATCH /game-collections/:id/copies/:copyId`, with a new note: the copy
  /// as the server answers it. Like any write, it stamps the entry. A copy
  /// the entry no longer owns takes no edit here.
  CollectionCopy? editCopy(String id, String copyId, String note) {
    final entry = _entry(id);
    final copy = entry.copies
        .where((copy) => copy.id == copyId && copy.owned)
        .firstOrNull;
    if (copy == null) return null;
    copy.note = note;
    _wrote(entry);
    return CollectionCopy(
      id: copy.id,
      createdAt: copy.createdAt,
      note: note,
      clientRequestId: copy.key,
    );
  }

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
  ///
  /// A discard that goes back to the copy of the server's entry the row
  /// recorded (#548) counts what that copy counts: the row recorded an entry
  /// cached before copies were as it stood, listing none.
  final Map<String, int> _mayCountUnlisted = {};

  /// Which entry each op is for, by its game's medium: the walk holds one
  /// entry of each. An op is noted while its row is stored, and keeps its
  /// entry through every id the entry moves to.
  final Map<String, GameMedium> _entryOf = {};

  /// The ops an answer moved past: still queued, and queued before the op
  /// whose answer was stored last for their entry. The stored entry shows
  /// nothing of them (#429), so nothing queued after them assumed them.
  /// Also the ops still queued when a change was first made to a clean
  /// row, which showed none of them (#548).
  ///
  /// The row records these with the server's copy (#548), so a purge of the
  /// queue's history leaves them, and so does a restart. A read recorded on
  /// a row that recorded nothing before records the ones the op delivered
  /// last for it was queued after, as the queue still holds them
  /// ([_placedByDelivery]).
  ///
  /// Kept here from the answers this device stored and the changes it made,
  /// and not asked of the repository, so a discard is checked against what
  /// happened and not against the lookup it uses itself.
  final Set<String> _movedPast = {};

  /// The ops of [_movedPast] that the answer being stored last took out of
  /// it ([_noteMovedPast]): what the row's record superseded before. An
  /// answer kept behind a later copy recorded leaves them superseded.
  Set<String> _supersededBeforeAnswer = const {};

  /// The removal mark the last read merged here was asked with, and the
  /// newest change it brought: what the next read goes by.
  int? _lastMark;
  DateTime? _since;

  /// Whether a read has yet to be merged.
  bool _reading = false;

  /// Whether an answer older than what the server holds was stored.
  bool _staleAnswer = false;

  /// What each entry's row holds of the server's entry, by what the server
  /// sent this device (#548): stored on a clean row, or recorded on a dirty
  /// one for a discard to go back to. None, or a removed entry, when no row
  /// is left once every op for the entry is discarded.
  ///
  /// Kept from the answers and reads this device stored, by the rules the
  /// repository documents for them, and never read back from it: so the
  /// discard-everything ending is checked against what the server sent.
  final Map<GameMedium, CollectionEntrySnapshot?> _heard = {};

  /// The entries whose row has no copy of the server's to go back to: one
  /// dirty from before rows recorded one, or one a discard then settled. A
  /// read or an answer gives it one. Until then a discard undoes the op on
  /// the row as it stands, and once nothing is queued the row is clean and
  /// older than any copy the server holds, for a read of everything.
  final Set<GameMedium> _unrecorded = {};

  /// The ones of [_unrecorded] whose row records a copy this build can't
  /// read, as a newer build's might be: a read leaves it as it is, and only
  /// an answer, or a discard that leaves nothing queued, replaces it.
  final Set<GameMedium> _unreadable = {};

  /// The entries [_heard] can't tell, with why: a read that a removal the
  /// server reported done may have overtaken. The newest copy the server
  /// sends after that tells them again.
  final Map<GameMedium, String> _unsure = {};

  /// The newest stamp of the copies the server sent this device of each
  /// entry, in answers or in reads.
  final Map<GameMedium, DateTime> _newestSent = {};

  /// The reads asked for and not yet merged.
  final List<_Asked> _asked = [];

  /// The walk's discard-everything ending, when [_unsure] left an entry it
  /// could not check.
  final List<String> uncheckedAtTheEnd = [];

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
    await _beforeChange(medium: medium);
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
    await _beforeChange(id: to);
    final queued = await f.addCopy(to: to);
    _addOf[f.copyIdOf(queued)] = queued.id;
    return queued;
  }

  /// Removes the copy [copyId] of the entry [from].
  Future<void> removeCopy(String copyId, {required String from}) async {
    final identity = _identityOf(copyId);
    await _beforeChange(id: from);
    final queued = await f.removeCopy(copyId, from: from);
    _removals[queued.id] = identity;
  }

  /// Removes the whole game of the entry [id], as its page does.
  Future<void> removeGame(String id) async {
    final identities = {
      for (final copy in await f.repo.watchCopies(id).first)
        copy.id: _identityOf(copy.id),
    };
    await _beforeChange(id: id);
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
  ///
  /// What the entry had moved past before is kept aside, for an answer the
  /// row keeps a later copy over ([_heardAnswer]): that copy still
  /// supersedes them.
  Future<void> _noteMovedPast(String id) async {
    await _noteEntries();
    final medium = _entryOf[id];
    if (medium == null) return;
    final ofEntry = [
      for (final queued in await f.queue.getAllEntries())
        if (_entryOf[queued.id] == medium) queued,
    ];
    _supersededBeforeAnswer = {
      for (final queued in ofEntry)
        if (_movedPast.contains(queued.id)) queued.id,
    };
    _movedPast.removeAll(ofEntry.map((queued) => queued.id));
    final at = ofEntry.indexWhere((queued) => queued.id == id);
    if (at < 0) return;
    for (final queued in ofEntry.take(at)) {
      if (queued.status != SyncStatus.completed) _movedPast.add(queued.id);
    }
  }

  /// Prunes the completed ops from the queue, as the daily sweep does. What
  /// each row recorded of the ops an answer moved past stays with the row
  /// (#548), and so does [_movedPast].
  Future<void> prune() async {
    if (await f.queue.purgeCompleted() > 0) _tally.count('prune');
  }

  /// Notes what a first change to the row of [medium] records (#548), just
  /// before it is made: the row [id] names, or for an add the row it lands
  /// on, live first. A clean row records the server's copy, which it is,
  /// with every op still queued for it superseded: it shows none of them.
  /// A dirty row keeps what it recorded, and a row the server has yet to
  /// see, or one a discard left with no copy of the server's, records none.
  ///
  /// Whether the row is clean is read off it, as [_discard] reads whether
  /// it is removed: the record says what it holds, not which write last
  /// touched it.
  Future<void> _beforeChange({GameMedium? medium, String? id}) async {
    final rows =
        [
          for (final row in await f.rows())
            if (id == null ? row.medium == medium!.toWire() : row.id == id) row,
        ]..sort(
          (a, b) => (a.deletedAt == null) != (b.deletedAt == null)
              ? (a.deletedAt == null ? -1 : 1)
              : b.updatedAt.compareTo(a.updatedAt),
        );
    final row = rows.firstOrNull;
    if (row == null || row.isDirty || row.isLocalOnly) return;
    final of = GameMedium.fromWire(row.medium);
    if (_unrecorded.contains(of)) return;
    final queued = [
      for (final queued in await f.queue.getOutstandingEntries())
        if (_targetOf(queued.operation) == row.id) queued.id,
    ];
    _forgetMovedPast(of);
    _movedPast.addAll(queued);
    _tally.count('first change to a clean row');
    if (queued.isNotEmpty) _tally.count('first change supersedes ops');
  }

  /// Starts the app again over the same database: a new repository, which
  /// remembers nothing the old one held in memory. Answers and reads on
  /// their way are lost, claims are handed back, and the first read is of
  /// everything.
  Future<void> restart() async {
    _tally.count('restart');
    _late.clear();
    _asked.clear();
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
        _tally.count('answer lost');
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
    ]) => () async {
      // An answer that shows the entry owned, arriving after the server
      // wrote the entry again, is stored all the same (#430 accepts that).
      // What it leaves stale is put right by the next read of everything,
      // and not by a read of what changed: the entry did not, since the read
      // before. One that shows it removed moves the removal mark itself.
      if (answer.entry.deletedAt == null && server.wroteSince(answer.entry)) {
        _staleAnswer = true;
      }
      await _heardAnswer(answer, id);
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
            return () {
              _heardConfirmed(collectionId, id);
              return f.repo.confirmRemoved(
                collectionId,
                completedSyncQueueId: id,
              );
            };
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
      return () {
        _heardConfirmed(_targetOf(op), id);
        return f.repo.confirmRemoved(_targetOf(op), completedSyncQueueId: id);
      };
    }
  }

  // ── The record of what the server sent (#548) ─────────────────────────

  /// Notes the server's [sent] copy of an entry as what its row holds now.
  void _hold(CollectionEntrySnapshot sent) {
    final medium = sent.entry.medium;
    _heard[medium] = sent;
    _unrecorded.remove(medium);
    _unreadable.remove(medium);
    _unsure.remove(medium);
    _noteSent(sent);
  }

  void _noteSent(CollectionEntrySnapshot sent) {
    final medium = sent.entry.medium;
    final newest = _newestSent[medium];
    if (newest == null || sent.entry.updatedAt.isAfter(newest)) {
      _newestSent[medium] = sent.entry.updatedAt;
    }
  }

  /// An answer to the op [opId] stored: the entry is the answer, clean or
  /// with the ops still queued over it, which record it. A live one is not
  /// stored when the game is cached no more: a late answer, for an entry
  /// purged since with the last record of its game. Nor is a live one that
  /// leaves ops queued recorded over a copy of the entry the row recorded and
  /// the server stamped later ([_keepsLaterRecord]). A removed one is
  /// weighed the same way when an add still queued holds the row under the
  /// entry's id: a read of the entry acquired again may have been recorded
  /// there while the answer was on its way.
  Future<void> _heardAnswer(CollectionEntrySnapshot answer, String opId) async {
    if (answer.entry.deletedAt != null) {
      _removalConfirmed(answer.entry.medium, certain: true);
      if (!await _heldUnderItsId(answer, opId)) {
        _hold(answer);
        return;
      }
    } else if ((await f.db.select(f.db.platformGamesTable).get()).isEmpty) {
      return;
    }
    switch (await _keepsLaterRecord(answer, opId)) {
      case true:
        _tally.count(
          answer.entry.deletedAt == null
              ? 'an answer kept behind a later copy recorded'
              : 'a removal kept behind a later copy recorded',
        );
        // The row keeps the copy it recorded, and what that superseded with
        // what this answer moved past ([_recordingOver]).
        _movedPast.addAll(_supersededBeforeAnswer);
        _noteSent(answer);
      case null:
        _noteSent(answer);
        _unsure[answer.entry.medium] =
            'an answer the row may keep a later copy over';
      case false:
        _hold(answer);
    }
  }

  /// Whether the removed [answer] to [opId] is stored on a row an add still
  /// queued holds, the one under the entry's own id: the only row whose
  /// recorded copy the repository weighs against a removal's
  /// (`_settleRemoved`).
  Future<bool> _heldUnderItsId(
    CollectionEntrySnapshot answer,
    String opId,
  ) async {
    final medium = answer.entry.medium;
    final held = (await f.queue.getOutstandingEntries()).any(
      (queued) =>
          queued.id != opId &&
          _entryOf[queued.id] == medium &&
          _acquires(queued.operation),
    );
    return held && (await f.rows()).any((row) => row.id == answer.entry.id);
  }

  /// Whether the row of [answer]'s entry, an answer to [opId] that leaves ops
  /// queued for it, keeps the copy it records over the answer: one of the
  /// same entry the server stamped later, a read merged while the answer
  /// waited (#548). Null when the walk can't tell what the row records.
  Future<bool?> _keepsLaterRecord(
    CollectionEntrySnapshot answer,
    String opId,
  ) async {
    final medium = answer.entry.medium;
    final remaining = (await f.queue.getOutstandingEntries()).any(
      (queued) => queued.id != opId && _entryOf[queued.id] == medium,
    );
    if (!remaining) return false;
    final waiting = (await f.rows()).any(
      (row) =>
          row.medium == medium.toWire() && (row.isDirty || row.isLocalOnly),
    );
    // A clean row records nothing, and a row with nothing readable recorded
    // takes the answer.
    if (!waiting || _unrecorded.contains(medium)) return false;
    if (_unsure.containsKey(medium)) {
      final newest = _newestSent[medium];
      return newest != null && answer.entry.updatedAt.isBefore(newest)
          ? null
          : false;
    }
    final heard = _heard[medium];
    return heard != null &&
        heard.entry.id == answer.entry.id &&
        heard.entry.updatedAt.isAfter(answer.entry.updatedAt);
  }

  /// A removal of the entry [target] the server reports done already
  /// (`confirmRemoved`), for the op [opId]. A row under [target] records a
  /// removed entry older than any copy the server sends, so the next read of
  /// the entry is recorded over it, and the removal is counted.
  ///
  /// Whether a row is stored under [target] is something this record follows
  /// only for an entry it holds live under that id. Otherwise no row is left
  /// of the entry once every op is discarded, either way: what changes is
  /// whether a read asked before this brings the entry back.
  void _heardConfirmed(String target, String opId) {
    final medium = _entryOf[opId];
    if (medium == null) return;
    final heard = _heard[medium];
    final live = heard != null && heard.entry.deletedAt == null;
    if (live && heard.entry.id != target) {
      _unsure[medium] = 'a removal of $target confirmed beside $heard';
    }
    if (live && heard.entry.id == target) {
      _removalConfirmed(medium, certain: true);
    } else {
      _removalConfirmed(medium, certain: false);
    }
    if (!live || heard.entry.id == target) {
      _heard[medium] = null;
      _unrecorded.remove(medium);
      _unreadable.remove(medium);
    }
  }

  /// Notes a removal of the entry [medium] confirmed here, after every read
  /// asked for so far.
  void _removalConfirmed(GameMedium medium, {required bool certain}) {
    for (final asked in _asked) {
      (certain ? asked.removed : asked.perhapsRemoved).add(medium);
    }
  }

  /// A read's copy of an entry merged. A live one of a removal confirmed
  /// since the read was asked writes nothing. Otherwise it is held unless the
  /// row holds a copy the server stamped later: a clean row keeps it, and a
  /// dirty row keeps the one it recorded. An equal stamp writes. Nothing held
  /// of the entry holds nothing a copy is compared with. A removed entry
  /// held is compared like any other: a row kept for an add records it, and
  /// keeps it over a read asked before it.
  Future<void> _heardRead(CollectionEntrySnapshot sent, _Asked asked) async {
    final medium = sent.entry.medium;
    final live = sent.entry.deletedAt == null;
    if (live && asked.removed.contains(medium)) return;
    final newest = _newestSent[medium];
    final newer = newest == null || !sent.entry.updatedAt.isBefore(newest);
    if (live && asked.perhapsRemoved.contains(medium)) {
      _noteSent(sent);
      _unsure[medium] = 'a read a removal confirmed here may have overtaken';
      return;
    }
    if (_unsure.containsKey(medium)) {
      if (newer) _hold(sent);
      return;
    }
    if (_unreadable.contains(medium)) {
      // Kept, unless the row is one kept for an add that won't go out: a
      // live copy is written over that whatever it recorded, and with the
      // list of ops it put behind it unread, every op left is replayed.
      if (live && await _keptForAStuckAdd(sent.entry.id, medium)) {
        _tally.count('a read written over a record it cannot read');
        await _movedPastByDelivery(medium);
        _hold(sent);
      } else {
        _noteSent(sent);
      }
      return;
    }
    if (_unrecorded.contains(medium)) {
      _tally.count('a read records a row that recorded nothing');
      // Recorded with the ops the op delivered last placed behind it: the
      // row had no list to keep.
      await _movedPastByDelivery(medium);
    }
    final heard = _heard[medium];
    if (heard == null ||
        _unrecorded.contains(medium) ||
        !sent.entry.updatedAt.isBefore(heard.entry.updatedAt)) {
      _hold(sent);
    } else {
      if (sent.entry.updatedAt
          .add(const Duration(milliseconds: 1))
          .isAtSameMomentAs(heard.entry.updatedAt)) {
        _tally.count('a read made before a copy edit kept out');
      }
      _noteSent(sent);
    }
  }

  /// Whether the entry [medium]'s one row is [id], removed and local-only,
  /// with no add queued for it that will go out by itself, by the order
  /// [_sendableOf] keeps: one a read of the entry live is written over
  /// (#1134).
  Future<bool> _keptForAStuckAdd(String id, GameMedium medium) async {
    final rows = [
      for (final row in await f.rows())
        if (row.medium == medium.toWire() || row.id == id) row,
    ];
    if (rows.length != 1) return false;
    final row = rows.single;
    if (row.id != id || row.deletedAt == null || !row.isLocalOnly) {
      return false;
    }
    // By the walk's own model of the sender's order, not the repository's.
    return !(await _awaitingAnAdd()).contains(id);
  }

  void _forgetMovedPast(GameMedium medium) => _movedPast.removeWhere(
    (id) => _entryOf[id] == medium,
  );

  /// The ops still queued for the entry [target] that were queued before the
  /// op delivered last for it, by the claim that delivered it and then by
  /// queue order: the ones a row with no copy of the server's it can read
  /// shows nothing of (#548). None once a prune took every op delivered.
  ///
  /// Read off the queue's entries as they stand, by the order the queue
  /// documents, rather than asked of its lookup.
  Future<Set<String>> _placedByDelivery(String target) async {
    final ofEntry = [
      for (final queued in await f.queue.getAllEntries())
        if (_targetOf(queued.operation) == target) queued,
    ];
    final never = DateTime.utc(0);
    SyncQueueEntry? last;
    for (final queued in ofEntry) {
      if (queued.status != SyncStatus.completed) continue;
      final at = queued.lastAttemptAt ?? never;
      if (last == null || !at.isBefore(last.lastAttemptAt ?? never)) {
        last = queued;
      }
    }
    if (last == null) return const {};
    return {
      for (final queued in ofEntry.take(ofEntry.indexOf(last)))
        if (queued.status != SyncStatus.completed) queued.id,
    };
  }

  /// [_movedPast] for the entry [medium], as a row with no copy of the
  /// server's it can read records it with a read: the ops placed by the op
  /// delivered last for the row ([_placedByDelivery]).
  Future<void> _movedPastByDelivery(GameMedium medium) async {
    final rows = [
      for (final row in await f.rows())
        if (row.medium == medium.toWire()) row,
    ];
    _forgetMovedPast(medium);
    for (final row in rows) {
      _movedPast.addAll(await _placedByDelivery(row.id));
    }
  }

  /// Another tab, on a newer build, records on each dirty row of the entry
  /// [medium] a copy this build can't read. A clean row records none.
  Future<void> recordUnreadable(GameMedium medium) async {
    final written =
        await (f.db.update(f.db.gameCollectionsTable)..where(
              (t) => t.medium.equals(medium.toWire()) & t.isDirty.equals(true),
            ))
            .write(
              const GameCollectionsTableCompanion(
                serverCopy: Value('{"entry": "from a newer build"}'),
              ),
            );
    if (written == 0) return;
    _tally.count('a newer build recorded a dirty row');
    _unrecorded.add(medium);
    _unreadable.add(medium);
  }

  /// A copy edit the server confirmed outside the queue, written here: a
  /// row that holds the server's copy of [copy] holds the edit too, stamped
  /// a millisecond on, the earliest the server can have stamped the edit. A
  /// read made before the edit is then older than what the row holds. A row
  /// that recorded nothing it can read, or holds what a discard left it with
  /// no copy to go back to, holds no stamp of the server's to move.
  void _heardCopyEdit(GameMedium medium, CollectionCopy copy) {
    final heard = _heard[medium];
    if (heard == null || !heard.copies.any((held) => held.id == copy.id)) {
      return;
    }
    final moved =
        !_unrecorded.contains(medium) && !_unreadable.contains(medium);
    _heard[medium] = heard.copyWith(
      entry: moved
          ? heard.entry.copyWith(
              updatedAt: heard.entry.updatedAt.add(
                const Duration(milliseconds: 1),
              ),
            )
          : heard.entry,
      copies: [
        for (final held in heard.copies)
          if (held.id == copy.id) held.copyWith(note: copy.note) else held,
      ],
    );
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
    final asked = _Asked();
    _asked.add(asked);
    return () async {
      _reading = false;
      _asked.remove(asked);
      for (final sent in page) {
        await _heardRead(sent, asked);
      }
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
  /// with no copy stored. The physical one was edited then too, and its row
  /// records no copy of the server's: rows recorded none then (#548).
  Future<void> seedMigrated() async {
    _tally.count('a start from rows that recorded nothing');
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
    for (final medium in _mediums) {
      _heard[medium] = _heard[medium]?.copyWith(copies: const []);
    }
    final physical = await entry(GameMedium.physical);
    await f.repo.updateCollectionEntry(id: physical!.id, rating: 9);
    await f.db
        .update(f.db.gameCollectionsTable)
        .write(const GameCollectionsTableCompanion(serverCopy: Value(null)));
    _unrecorded.add(GameMedium.physical);
  }

  /// Edits the note of the copy [copyId] of the entry [held] online, as its
  /// page does (#1134): the server answers the copy, which is written here
  /// outside the queue. Then, unless [reread] is false (the read failed),
  /// the entry is read again, merged with a removal mark taken before the
  /// edit was sent. Returns whether the server took the edit.
  Future<bool> editCopy(
    GameCollection held,
    String copyId, {
    required String note,
    required bool reread,
  }) async {
    if (!server.holds(held.id)) return false;
    final mark = await f.repo.removalMark();
    final answered = server.editCopy(held.id, copyId, note);
    if (answered == null) return false;
    _heardCopyEdit(held.medium, answered);
    _tally.count(
      'writeOwnedCopy on a ${held.isDirty ? 'dirty' : 'clean'} entry'
      '${reread ? ', read again' : ''}',
    );
    await f.repo.writeOwnedCopy(held.id, answered);
    if (!reread) return true;
    final sent = server.fetch(held.id);
    await _heardRead(sent, _Asked());
    await recache();
    await f.repo.mergeFromServer([sent], removalsSince: mark);
    return true;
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

  /// Discards [stuck], and checks it took exactly the ops its own rule
  /// takes: a removal or an add the user still wants must stay queued, and
  /// one that assumed the op discarded must go with it.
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
    // when the row does not show it. Nor an entry removal that is not
    // followed as one the entry shows is: a removed entry takes no op but an
    // entry add, so either that is the op queued right after it, or nothing
    // is and the entry is removed. This reads the queue and the row as they
    // are. Any other op goes alone, but for the removals of the copy an add
    // made.
    //
    // The row shows every op queued for it but the ones [_movedPast] holds
    // (#548). A clean row is the server's copy and shows none, and a row
    // with no copy of the server's it can read shows every op but the ones
    // queued before the op delivered last for it ([_placedByDelivery]).
    final medium = _entryOf[stuck.id];
    final clean = row != null && !row.isDirty && !row.isLocalOnly;
    final unlisted = await _unlisted();
    final placed = await _placedByDelivery(target);
    bool shown(String id) =>
        !clean &&
        (_unrecorded.contains(medium)
            ? !placed.contains(id)
            : !_movedPast.contains(id));
    final passed = !shown(stuck.id);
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
    final goes = {
      for (final queued in later)
        if (takesLater ||
            (made != null &&
                queued.operation is RemoveCopyOperation &&
                (queued.operation as RemoveCopyOperation).copyId == made))
          queued.id,
    };
    // Exact only where the walk knows which entry the op is for.
    final exact = medium != null;
    _tally.count(
      'discard ${exact ? 'checked exactly' : 'checked for what may go'}',
    );
    if (row != null && clean) _tally.count('discard on a clean row');
    if (row != null && !clean && _unrecorded.contains(medium)) {
      _tally.count('discard with no copy recorded (fallback)');
    }
    if (row != null && !clean && !_unrecorded.contains(medium)) {
      _tally.count('discard back to a recorded copy');
    }
    if (_movedPast.contains(stuck.id) && !clean) {
      _tally.count('discard of an op the row does not show');
    }
    if (goes.isNotEmpty) _tally.count('discard takes later ops');
    // The refusal the repository documents: an op the discard would take
    // with it is being sent, and nothing changes.
    final refused = goes.any(
      (id) => before.any(
        (queued) => queued.id == id && queued.status == SyncStatus.inProgress,
      ),
    );

    try {
      await f.repo.discardQueuedOp(stuck.id);
      // The refusal the repository documents, checked below.
      // ignore: avoid_catching_errors
    } on StateError {
      expect(
        refused || !exact,
        isTrue,
        reason:
            'discarding ${op.runtimeType} refused, with none of what it '
            'takes being sent',
      );
      expect(
        await _outstanding(),
        {for (final queued in before) queued.id},
        reason: 'a refused discard changed the queue',
      );
      _tally.count('discard refused');
      return;
    }
    if (exact) {
      expect(
        refused,
        isFalse,
        reason:
            'discarding ${op.runtimeType} went ahead while an op it takes '
            'was being sent',
      );
    }

    final after = await _outstanding();
    // A row with nothing left queued records nothing: not the copy it
    // couldn't read either.
    if (medium != null &&
        !before.any(
          (queued) =>
              after.contains(queued.id) && _entryOf[queued.id] == medium,
        )) {
      _unreadable.remove(medium);
    }
    for (final queued in before) {
      if (queued.id == stuck.id) continue;
      final went = !after.contains(queued.id);
      if (!went && !exact) continue;
      expect(
        went,
        goes.contains(queued.id),
        reason:
            'discarding ${op.runtimeType} ${went ? 'took' : 'left'} '
            '${queued.operation.runtimeType} ${queued.payload}',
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
    // [check] holds that to what it was allowed after every step. Or the
    // ones the server's copy the discard went back to counts beyond those it
    // lists (#548), by what the server sent.
    final heard = medium == null || _unrecorded.contains(medium)
        ? null
        : _heard[medium];
    final heardUnlisted = heard == null
        ? 0
        : heard.entry.quantity - heard.copies.where((c) => c.isOwned).length;
    final unlistedNow = await _unlisted();
    final rowsNow = await f.rows();
    for (final rowNow in rowsNow) {
      if (rowNow.deletedAt != null) continue;
      final extra = unlistedNow[rowNow.id]!;
      if (rowNow.quantity > 1) {
        final mayBe = rowNow.medium == medium?.toWire()
            ? max(unlisted[rowNow.id] ?? 0, heardUnlisted)
            : unlisted[rowNow.id] ?? 0;
        expect(
          extra,
          lessThanOrEqualTo(mayBe),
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
    // again now. The walk's record says which were moved past. The queue as
    // it stood says it too, by the rule above:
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
    if (medium != null && !clean) {
      await _expectDiscarded(medium, target: target, shown: shown);
    }
  }

  /// What a discard that went back to the row's record must leave of the
  /// entry [medium], by [_heard] (#548), where the walk can say.
  ///
  /// - With nothing left queued for the entry, its rows are what the server
  ///   last sent, as at the discard-everything ending ([_expectAsHeard]).
  /// - With ops left on a row that recorded the server's entry under its own
  ///   id, the row is that entry with the ops it [shown] replayed over it.
  ///   Of its values the walk changes only the rating: the last edit left
  ///   that sets or clears it, or else the server's.
  Future<void> _expectDiscarded(
    GameMedium medium, {
    required String target,
    required bool Function(String id) shown,
  }) async {
    if (_unsure.containsKey(medium)) return;
    await _noteEntries();
    final left = await f.queue.getOutstandingEntries();
    if (left.every(
      (queued) =>
          _entryOf.containsKey(queued.id) && _entryOf[queued.id] != medium,
    )) {
      _tally.count('discard checked: nothing left, as heard');
      return _expectAsHeard(medium, 'a discard left nothing queued');
    }
    final heard = _heard[medium];
    if (_unrecorded.contains(medium) ||
        heard == null ||
        heard.entry.id != target) {
      return;
    }
    final row = (await f.rows()).where((row) => row.id == target).firstOrNull;
    if (row == null) return;
    var rating = heard.entry.rating;
    for (final queued in left) {
      if (_targetOf(queued.operation) != target || !shown(queued.id)) continue;
      if (queued.operation case UpdateCollectionOperation(
        rating: final set,
        :final clear,
      )) {
        rating = clear.contains(ClearableEntryField.rating)
            ? null
            : set ?? rating;
      }
    }
    _tally.count('discard checked: ops left, rating');
    expect(
      row.rating,
      rating,
      reason:
          'a discard left ${row.id} rated ${row.rating}, not the rating the '
          'server last sent (${heard.entry.rating}) with the edits it shows '
          'over it',
    );
  }

  /// Lets every late answer arrive, and empties the queue: by retrying every
  /// stuck op and sending until nothing is queued, or, with [giveUp], by
  /// refusing every op and discarding them in an order [giveUp] draws. Then
  /// reads the server once more, and checks this device holds what it holds.
  ///
  /// The discards go back to the copy of the server's entry each row
  /// recorded, with no read (#548). So before that last read every row is
  /// checked against [_heard]: the server's entry and copies as the server
  /// last sent them here, clean. With [readFirst], a read of everything
  /// comes before the discards, and that is the entry the server holds now.
  /// With [restartFirst], the app starts again before them.
  Future<void> settle({
    Random? giveUp,
    bool readFirst = false,
    bool restartFirst = false,
  }) async {
    while (_late.isNotEmpty) {
      final late = _late.removeAt(0);
      await late.arrive();
      printOnFailure('settling: ${late.what}\n${await _state()}');
      await check('settling, ${late.what}');
    }
    if (giveUp != null && readFirst) {
      _lastMark = null;
      await hydrate();
      printOnFailure('settling: a read of everything\n${await _state()}');
      await check('settling, a read of everything');
      // Each entry is as the server holds it now, but one whose row records
      // a copy this build can't read: a read leaves that as it is.
      for (final medium in _mediums) {
        if (_unreadable.contains(medium)) continue;
        final held = server._entries[medium];
        expect(
          _heard[medium]?.entry.updatedAt,
          held?.updatedAt,
          reason: 'the record of what the server sent missed a read',
        );
      }
    }
    if (giveUp != null && restartFirst) {
      await restart();
      printOnFailure('settling: restarted');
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
    if (giveUp != null) await _expectAllAsHeard();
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
      expect(row.serverCopy, isNull);
      expect(row.quantity, owned.length);
      expect(row.rating, entry.rating);
      expect(row.comment, entry.comment);
      expect({
        for (final copy in copies)
          if (copy.entryId == row.id) copy.id,
      }, owned);
      expect(
        {
          for (final copy in copies)
            if (copy.entryId == row.id) (copy.id, copy.note),
        },
        {
          for (final copy in entry.copies)
            if (copy.owned) (copy.id, copy.note),
        },
        reason: 'the notes the server holds',
      );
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

  static const List<GameMedium> _mediums = [
    GameMedium.physical,
    GameMedium.digital,
  ];

  /// With every op discarded and no read since (#548): each row is the
  /// server's entry as the server last sent it here ([_heard]), with its
  /// copies, clean, recording nothing. No row is left of an entry it sent
  /// removed, or never sent. A row with nothing to go back to
  /// ([_unrecorded]) is clean and older than any copy the server holds, for
  /// the read of everything that follows.
  Future<void> _expectAllAsHeard() async {
    for (final medium in _mediums) {
      if (_unsure[medium] case final why?) {
        uncheckedAtTheEnd.add('${medium.name}: $why');
      }
      await _expectAsHeard(medium, 'every op discarded');
    }
  }

  /// [_expectAllAsHeard] for the entry [medium], with nothing queued for it,
  /// after [after]. An entry [_unsure] holds is checked only for being
  /// clean.
  Future<void> _expectAsHeard(GameMedium medium, String after) async {
    final rows = await f.rows();
    final copies = await f.allCopyRows();
    final mine = [
      for (final row in rows)
        if (row.medium == medium.toWire()) row,
    ];
    final heard = _heard[medium];
    final reason =
        '$after, ${medium.name}: the server last sent '
        '${heard == null ? 'nothing' : _describe(heard)}';
    for (final row in mine) {
      expect(row.isDirty, isFalse, reason: reason);
      expect(row.serverCopy, isNull, reason: reason);
    }
    if (_unsure.containsKey(medium)) return;
    if (_unrecorded.contains(medium)) {
      for (final row in mine) {
        expect(row.updatedAt.toUtc(), DateTime.utc(1970), reason: reason);
      }
      return;
    }
    if (heard == null || heard.entry.deletedAt != null) {
      expect(mine, isEmpty, reason: reason);
      return;
    }
    expect(mine, hasLength(1), reason: reason);
    final row = mine.single;
    expect(
      (
        id: row.id,
        removed: row.deletedAt != null,
        isLocalOnly: row.isLocalOnly,
        updatedAt: row.updatedAt.toUtc(),
        quantity: row.quantity,
        rating: row.rating,
        comment: row.comment,
      ),
      (
        id: heard.entry.id,
        removed: false,
        isLocalOnly: false,
        updatedAt: heard.entry.updatedAt,
        quantity: heard.entry.quantity,
        rating: heard.entry.rating,
        comment: heard.entry.comment,
      ),
      reason: reason,
    );
    expect(
      {
        for (final copy in copies)
          if (copy.entryId == row.id)
            (copy.id, copy.note, copy.removedAt != null, copy.isLocalOnly),
      },
      {
        for (final copy in heard.copies)
          if (copy.isOwned) (copy.id, copy.note, false, false),
      },
      reason: reason,
    );
  }

  static String _describe(CollectionEntrySnapshot sent) {
    final entry = sent.entry;
    final copies = [
      for (final copy in sent.copies)
        [
          copy.id,
          if (copy.clientRequestId != null) '=${copy.clientRequestId}',
          if (copy.note != null) ' "${copy.note}"',
        ].join(),
    ];
    return '${entry.id}${entry.deletedAt != null ? ' removed' : ''} '
        'x${entry.quantity} rating ${entry.rating} at '
        '${entry.updatedAt.toIso8601String()} $copies';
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
      if (!row.isDirty) {
        expect(
          row.serverCopy,
          isNull,
          reason: 'after $after: a clean row recording a copy (#548)',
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
    await _tallyRemovalsByKey(rows, copies);
  }

  /// Counts the steps that reach the accepted limit on a copy removal
  /// queued behind an add whose answer was lost (#548): the removal names
  /// the copy by the add's key until the add is acknowledged, so over a
  /// record that lists the server's copy under the server's id it marks
  /// nothing. The walk neither fails on it nor pins it: both endings settle
  /// the add, and the limits test pins what shows meanwhile.
  Future<void> _tallyRemovalsByKey(
    Map<String, GameCollectionsTableData> rows,
    List<CollectionCopiesTableData> copies,
  ) async {
    final outstanding = await f.queue.getOutstandingEntries();
    for (final medium in _mediums) {
      final heard = _heard[medium];
      if (heard == null || _unrecorded.contains(medium)) continue;
      for (final queued in outstanding) {
        if (queued.operation case RemoveCopyOperation(copyId: final key)) {
          if (!outstanding.any((add) => _copyMadeBy(add.operation) == key)) {
            continue;
          }
          final listed = heard.copies
              .where(
                (copy) =>
                    copy.isOwned &&
                    copy.clientRequestId == key &&
                    copy.id != key,
              )
              .firstOrNull;
          if (listed == null) continue;
          _tally.count('removal by key: reached');
          if (copies.any(
            (copy) =>
                copy.id == listed.id &&
                copy.removedAt == null &&
                rows[copy.entryId]?.deletedAt == null,
          )) {
            _tally.count('removal by key: the copy shows owned');
          }
        }
      }
    }
  }

  /// [steps] random steps of the user, the sender, another device and a
  /// hydrate, each checked, and then [settle].
  ///
  /// With [late], some answers and reads arrive after later steps, and some
  /// ops are sent a second time before their first answer arrives. With
  /// [migrated], the walk starts from entries cached before copies were,
  /// and a newer build records on a dirty row, now and then, a copy this one
  /// can't read.
  /// With [giveUp], it ends with every op still queued refused and
  /// discarded, in a random order, instead of sent: after a read of
  /// everything with [readFirst], and from the state the walk left without.
  /// With [prune], completed ops are pruned from the queue before some
  /// steps, and with [restart], the app starts again before some, and before
  /// the discards of [giveUp].
  Future<void> walk(
    Random random, {
    required int steps,
    bool late = false,
    bool migrated = false,
    bool giveUp = false,
    bool readFirst = false,
    bool prune = false,
    bool restart = false,
  }) async {
    if (migrated) await seedMigrated();
    const mediums = _mediums;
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
      if (migrated && random.nextInt(16) == 0) {
        await recordUnreadable(medium);
        printOnFailure('$step: a newer build recorded ${medium.name}');
      }
      // A copy edited online takes a draw of its own: 15, or 12 without
      // late answers, where 12 to 14 are for those.
      final draw = random.nextInt(late ? 16 : 13);
      switch (!late && draw == 12 ? 15 : draw) {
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
            await _beforeChange(id: held.id);
            await f.repo.removeFromCollection(held.id);
          }
        case 5 when held != null:
          did = 'edit';
          await _beforeChange(id: held.id);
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
        case 15 when held != null:
          final copies = [
            for (final copy in await f.repo.watchCopies(held.id).first)
              if (!copy.isLocalOnly && copy.isOwned) copy.id,
          ]..sort();
          if (copies.isEmpty) continue;
          final copyId = copies[random.nextInt(copies.length)];
          final note = 'Note $step';
          final reread = random.nextBool();
          if (!await editCopy(held, copyId, note: note, reread: reread)) {
            continue;
          }
          did = 'edit $copyId online${reread ? ', and read it again' : ''}';
        case 12:
          if (_reading) continue;
          did = 'a read, to be merged later';
          _late.add((what: 'a read', arrive: await _read()));
        case 13 || 14:
          if (_late.isEmpty) continue;
          final arriving = _late.removeAt(random.nextInt(_late.length));
          did = 'arrives: ${arriving.what}';
          _tally.count('a late answer or read arrives mid-walk');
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
    await settle(
      giveUp: giveUp ? Random(17) : null,
      readFirst: readFirst,
      restartFirst: restart,
    );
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
      if (copy.note != null) ' "${copy.note}"',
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
      final recorded = CollectionServerCopy.decode(row.serverCopy);
      lines.add(
        '  row ${row.id} ${row.medium} x${row.quantity}$marks at '
        '${row.updatedAt.toUtc().toIso8601String()}'
        '${recorded == null ? '' : ', records ${_describe(recorded.snapshot)} '
                  'past ${recorded.superseded}'}',
      );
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
      lines.add(
        '  server ${entry.id} ${entry.medium.name}$marks $copies at '
        '${entry.updatedAt.toIso8601String()}',
      );
    }
    for (final medium in _mediums) {
      final heard = _heard[medium];
      final marks = flags({
        'unrecorded': _unrecorded.contains(medium),
        'unreadable': _unreadable.contains(medium),
        'unsure': _unsure.containsKey(medium),
      });
      lines.add(
        '  heard ${medium.name}$marks '
        '${heard == null ? 'nothing' : _describe(heard)}',
      );
    }
    return lines.join('\n');
  }
}
