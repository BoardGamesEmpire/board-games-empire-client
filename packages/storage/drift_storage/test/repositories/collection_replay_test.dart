import 'package:drift_storage/src/repositories/collection_replay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';

const _kEntryId = 'gc-server';
final _kNow = DateTime.utc(2026, 11, 28, 12);
final _kQueuedAt = DateTime.utc(2026, 11, 20, 9);
final _kRemovedOn = PartialDate.day(2026, 11, 19);

GameCollection _entry({
  int quantity = 1,
  int? rating,
  String? comment,
  bool? favorite,
  DateTime? deletedAt,
}) => GameCollection(
  id: _kEntryId,
  userId: 'user-abc',
  platformGameId: 'pg-1',
  medium: GameMedium.physical,
  quantity: quantity,
  rating: rating,
  comment: comment,
  favorite: favorite,
  deletedAt: deletedAt,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026, 2),
);

CollectionCopy _copy(String id) =>
    CollectionCopy(id: id, createdAt: DateTime.utc(2026));

/// A copy as the owner's read lists it: under the server's id, with the key of
/// the add that made it.
CollectionCopy _keyed(String id, String key) =>
    _copy(id).copyWith(clientRequestId: key);

/// A live entry as the server sends it, owning [copyIds].
CollectionEntrySnapshot _owning(
  List<String> copyIds, {
  int? rating,
  String? comment,
}) => CollectionEntrySnapshot(
  entry: _entry(quantity: copyIds.length, rating: rating, comment: comment),
  copies: [for (final id in copyIds) _copy(id)],
);

/// A removed entry as the server sends it.
CollectionEntrySnapshot _removed({int? rating}) => CollectionEntrySnapshot(
  entry: _entry(quantity: 0, rating: rating, deletedAt: DateTime.utc(2026, 3)),
  copies: const [],
);

var _queued = 0;

/// [operation] as the queue holds it.
SyncQueueEntry _q(SyncOperation operation, {DateTime? at}) => SyncQueueEntry(
  id: 'sq-${_queued++}',
  payload: operation.serialized,
  createdAt: at ?? _kQueuedAt,
);

SyncQueueEntry _addEntry({String? copyId, int? rating, bool? raised}) => _q(
  AddToCollectionOperation(
    localId: _kEntryId,
    platformGameId: 'pg-1',
    medium: 'Physical',
    copyId: copyId,
    rating: rating,
    raised: raised,
  ),
);

SyncQueueEntry _addCopy(
  String key, {
  CopyDraft draft = CopyDraft.empty,
  DateTime? at,
}) => _q(
  AddCopyOperation(collectionId: _kEntryId, clientRequestId: key, draft: draft),
  at: at,
);

SyncQueueEntry _removeCopy(String copyId) => _q(
  RemoveCopyOperation(
    collectionId: _kEntryId,
    copyId: copyId,
    removedOn: _kRemovedOn,
  ),
);

SyncQueueEntry _removeEntry() =>
    _q(const RemoveFromCollectionOperation(collectionId: _kEntryId));

SyncQueueEntry _update({
  int? rating,
  String? comment,
  bool? favorite,
  Set<ClearableEntryField> clear = const {},
}) => _q(
  UpdateCollectionOperation(
    collectionId: _kEntryId,
    rating: rating,
    comment: comment,
    favorite: favorite,
    clear: clear,
  ),
);

CollectionEntrySnapshot _replay(
  CollectionEntrySnapshot value,
  List<SyncQueueEntry> queued,
) => replayCollectionOps(value, queued, now: _kNow);

Set<String> _owned(CollectionEntrySnapshot value) => {
  for (final copy in value.copies)
    if (copy.isOwned) copy.id,
};

Set<String> _beingRemoved(CollectionEntrySnapshot value) => {
  for (final copy in value.copies)
    if (copy.removedAt != null) copy.id,
};

/// Replaying queued ops over an entry and its copies (#429, #1134): one
/// function of the value and the ops, with no database under it.
void main() {
  test('with nothing queued the value comes back as it was', () {
    final value = _owning(['s1', 's2'], rating: 7);

    expect(_replay(value, const []), value);
  });

  group('a copy add', () {
    test('puts its copy in the entry under its key, as the local write left '
        'it', () {
      final draft = CopyDraft(
        condition: GameCondition.good,
        acquiredOn: PartialDate.month(2019, 3),
        acquiredFrom: 'A friend',
        pricePaid: const Money(amount: 4999, currency: 'USD'),
        currentValue: const Money(amount: 12000, currency: 'JPY'),
        note: 'First edition',
      );

      final replayed = _replay(_owning(['s1']), [_addCopy('k1', draft: draft)]);

      expect(replayed.entry.quantity, 2);
      expect(replayed.entry.isLocalOnly, isFalse);
      expect(
        replayed.copies.last,
        CollectionCopy(
          id: 'k1',
          condition: GameCondition.good,
          acquiredOn: PartialDate.month(2019, 3),
          acquiredFrom: 'A friend',
          pricePaid: const Money(amount: 4999, currency: 'USD'),
          currentValue: const Money(amount: 12000, currency: 'JPY'),
          note: 'First edition',
          createdAt: _kQueuedAt,
          isLocalOnly: true,
        ),
      );
    });

    test('is dated when it was queued, so a second replay leaves its copy as '
        'the first did', () {
      final first = DateTime.utc(2026, 11, 21);
      final second = DateTime.utc(2026, 11, 22);
      final ops = [_addCopy('k1', at: first), _addCopy('k2', at: second)];

      final once = _replay(_owning(['s1']), ops);
      final again = replayCollectionOps(
        _owning(['s1']),
        ops,
        now: _kNow.add(const Duration(days: 1)),
      );

      expect(once.copies.map((copy) => copy.createdAt), [
        DateTime.utc(2026),
        first,
        second,
      ]);
      expect(again, once);
    });

    test('adds nothing when the entry holds a copy under its key', () {
      final replayed = _replay(_owning(['s1', 'k1']), [_addCopy('k1')]);

      expect(replayed, _owning(['s1', 'k1']));
    });

    test('over a removed entry revives it with that copy alone, as one the '
        'server has yet to see', () {
      final replayed = _replay(_removed(rating: 6), [_addCopy('k1')]);

      expect(replayed.entry.deletedAt, isNull);
      expect(replayed.entry.isLocalOnly, isTrue);
      expect(replayed.entry.quantity, 1);
      expect(replayed.entry.rating, 6);
      expect(_owned(replayed), {'k1'});
    });

    test('after the removal that emptied the entry takes the place of the '
        'copies it held', () {
      final replayed = _replay(_owning(['s1']), [
        _removeCopy('s1'),
        _addCopy('k1'),
      ]);

      expect(replayed.entry.deletedAt, isNull);
      expect(replayed.entry.isLocalOnly, isTrue);
      expect(replayed.copies.map((copy) => copy.id), ['k1']);
    });
  });

  group('a copy removal', () {
    test('marks its copy and leaves the entry its others', () {
      final replayed = _replay(_owning(['s1', 's2']), [_removeCopy('s1')]);

      expect(replayed.entry.deletedAt, isNull);
      expect(replayed.entry.quantity, 1);
      expect(_owned(replayed), {'s2'});
      expect(_beingRemoved(replayed), {'s1'});
      expect(replayed.copies.first.removedAt, _kNow);
    });

    test('of the last copy the entry owns removes the entry, with none left '
        'to count', () {
      final replayed = _replay(_owning(['s1']), [
        _removeCopy('s1'),
      ]);

      expect(replayed.entry.deletedAt, _kNow);
      expect(replayed.entry.quantity, 0);
      expect(_beingRemoved(replayed), {'s1'});
    });

    test('that took the last copy this device knew of leaves the entry a '
        'copy the server holds since', () {
      // Another device added s2 meanwhile.
      final replayed = _replay(_owning(['s1', 's2']), [
        _removeCopy('s1'),
      ]);

      expect(replayed.entry.deletedAt, isNull);
      expect(replayed.entry.quantity, 1);
    });

    test('that left other copies here removes the entry once the server '
        'holds no other', () {
      // Another device removed s2 meanwhile.
      final replayed = _replay(_owning(['s1']), [_removeCopy('s1')]);

      expect(replayed.entry.deletedAt, _kNow);
      expect(replayed.entry.quantity, 0);
    });

    test('naming a copy the entry does not hold changes nothing', () {
      final value = _owning(['s2']);

      expect(_replay(value, [_removeCopy('s1')]), value);
    });

    test('of a copy added just before marks that copy, so none the user '
        'removed is left', () {
      final replayed = _replay(_owning(['s1']), [
        _addCopy('k1'),
        _removeCopy('k1'),
      ]);

      expect(replayed.entry.quantity, 1);
      expect(_owned(replayed), {'s1'});
      expect(_beingRemoved(replayed), {'k1'});
    });

    test('a second one for the same copy counts it once', () {
      final replayed = _replay(_owning(['s1', 's2', 's3']), [
        _removeCopy('s1'),
        _removeCopy('s1'),
      ]);

      expect(replayed.entry.quantity, 2);
    });

    test('for a removed entry changes nothing', () {
      expect(_replay(_removed(), [_removeCopy('s1')]), _removed());
    });
  });

  group('an entry add', () {
    test('over a live entry sets its rating and comment only: the server '
        'makes no copy for a game the user owns', () {
      final replayed = _replay(_owning(['s1', 's2'], comment: 'Kept'), [
        _addEntry(copyId: 'k1', rating: 8),
      ]);

      expect(replayed.entry.rating, 8);
      expect(replayed.entry.comment, 'Kept');
      expect(replayed.entry.quantity, 2);
      expect(replayed.entry.isLocalOnly, isFalse);
      expect(_owned(replayed), {'s1', 's2'});
    });

    test('over a removed entry revives it with one copy under the id it '
        'holds, in place of the copies being removed', () {
      final replayed = _replay(_owning(['s1', 's2']), [
        _removeEntry(),
        _addEntry(copyId: 'k1', rating: 8),
      ]);

      expect(replayed.entry.deletedAt, isNull);
      expect(replayed.entry.isLocalOnly, isTrue);
      expect(replayed.entry.quantity, 1);
      expect(replayed.entry.rating, 8);
      expect(replayed.copies, [
        CollectionCopy(id: 'k1', createdAt: _kQueuedAt, isLocalOnly: true),
      ]);
    });

    test('queued before copies revives it counting the one copy the server '
        'will make', () {
      final replayed = _replay(_removed(), [_addEntry()]);

      expect(replayed.entry.deletedAt, isNull);
      expect(replayed.entry.quantity, 1);
      expect(replayed.copies, isEmpty);
    });

    test('that says it found the entry there never revives one', () {
      final replayed = _replay(_removed(), [
        _addEntry(raised: true, rating: 4),
      ]);

      expect(replayed.entry.deletedAt, isNotNull);
      expect(replayed.entry.isLocalOnly, isFalse);
      expect(replayed.entry.rating, 4);
    });
  });

  group('an entry removal', () {
    test('tombstones the entry, and leaves its copies and its quantity as '
        'they are: it marks none', () {
      final replayed = _replay(_owning(['s1', 's2']), [
        _removeCopy('s1'),
        _removeEntry(),
      ]);

      expect(replayed.entry.deletedAt, _kNow);
      expect(replayed.entry.quantity, 1);
      expect(_owned(replayed), {'s2'});
      expect(_beingRemoved(replayed), {'s1'});
    });

    test('of a removed entry changes nothing', () {
      expect(_replay(_removed(), [_removeEntry()]), _removed());
    });
  });

  group('an update', () {
    test('a replay applies a clear', () {
      final replayed = _replay(_owning(['s1'], rating: 7, comment: 'Mine'), [
        _update(clear: {ClearableEntryField.rating}),
      ]);

      expect(replayed.entry.rating, isNull);
      expect(replayed.entry.comment, 'Mine');
    });

    test('a later set beats an earlier clear', () {
      final replayed = _replay(_owning(['s1'], rating: 7, comment: 'Mine'), [
        _update(
          clear: {ClearableEntryField.rating, ClearableEntryField.comment},
        ),
        _update(rating: 9),
      ]);

      expect(replayed.entry.rating, 9);
      expect(replayed.entry.comment, isNull);
    });

    test('a later clear beats an earlier set', () {
      final replayed = _replay(_owning(['s1']), [
        _update(comment: 'Edited'),
        _update(clear: {ClearableEntryField.comment}, favorite: true),
      ]);

      expect(replayed.entry.comment, isNull);
      expect(replayed.entry.favorite, isTrue);
    });

    test('sets the fields it carries and leaves the copies alone', () {
      final replayed = _replay(_owning(['s1', 's2']), [_update(rating: 3)]);

      expect(replayed.entry.rating, 3);
      expect(replayed.entry.quantity, 2);
      expect(replayed.copies, _owning(['s1', 's2']).copies);
    });

    test('queued with nothing in it changes nothing', () {
      final value = _owning(['s1'], rating: 7);

      expect(_replay(value, [_update()]), value);
    });
  });

  group('the quantity', () {
    test('is the copies the entry owns after every op', () {
      final replayed = _replay(_owning(['s1', 's2']), [
        _addCopy('k1'),
        _addCopy('k2'),
        _removeCopy('s2'),
        _removeCopy('k1'),
        _addCopy('k3'),
      ]);

      expect(replayed.entry.quantity, 3);
      expect(_owned(replayed), {'s1', 'k2', 'k3'});
      expect(_beingRemoved(replayed), {'s2', 'k1'});
    });

    test('keeps the copies the value counts and does not list', () {
      // An entry whose copies no read has brought yet.
      final uncached = CollectionEntrySnapshot(
        entry: _entry(quantity: 3),
        copies: [_copy('s1')],
      );

      final replayed = _replay(uncached, [_addCopy('k1'), _removeCopy('s1')]);

      expect(replayed.entry.quantity, 3);
      expect(replayed.entry.deletedAt, isNull);
    });

    test('counts no copy the server has removed or taken back', () {
      final value = CollectionEntrySnapshot(
        entry: _entry(),
        copies: [
          _copy('s1'),
          _copy('s2').copyWith(removedAt: DateTime.utc(2026, 4)),
          _copy('s3').copyWith(retractedAt: DateTime.utc(2026, 4)),
        ],
      );

      final replayed = _replay(value, [_addCopy('k1')]);

      expect(replayed.entry.quantity, 2);
      expect(replayed.copies.map((copy) => copy.id), ['s1', 'k1']);
    });
  });

  test('ops of no collection entry are passed over', () {
    final value = _owning(['s1']);

    final replayed = _replay(value, [
      _q(const CreateHouseholdOperation(localId: 'hh-1', name: 'Smiths')),
    ]);

    expect(replayed, value);
  });

  test('a removed entry stays removed when its only add is taken back by a '
      'removal queued after it', () {
    final replayed = _replay(_removed(), [
      _addCopy('k1'),
      _removeCopy('k1'),
    ]);

    expect(replayed.entry.deletedAt, _kNow);
    expect(replayed.entry.quantity, 0);
    expect(_owned(replayed), isEmpty);
  });

  group('a copy the server made for a queued add, its answer lost (#548)', () {
    test("a copy add the value already holds, under the server's id with the "
        "add's key, is not counted twice", () {
      final value = CollectionEntrySnapshot(
        entry: _entry(quantity: 2),
        copies: [_copy('s1'), _keyed('s9', 'k1')],
      );

      expect(_replay(value, [_addCopy('k1')]), value);
    });

    test('a copy add whose key no copy carries is added', () {
      final replayed = _replay(
        CollectionEntrySnapshot(
          entry: _entry(quantity: 2),
          copies: [_copy('s1'), _keyed('s9', 'k0')],
        ),
        [_addCopy('k1')],
      );

      expect(replayed.entry.quantity, 3);
      expect(_owned(replayed), {'s1', 's9', 'k1'});
    });

    test("a removed server copy with the add's key does not count as held: "
        'the add counts once too often until it is acknowledged', () {
      // The server lists owned copies only, so one removed or taken back
      // since can't be told from an add it never saw.
      final replayed = _replay(
        CollectionEntrySnapshot(
          entry: _entry(),
          copies: [
            _copy('s1'),
            _keyed('s9', 'k1').copyWith(removedAt: DateTime.utc(2026, 4)),
          ],
        ),
        [_addCopy('k1')],
      );

      expect(replayed.entry.quantity, 2);
      expect(_owned(replayed), {'s1', 'k1'});
    });

    test("an acknowledgement's replay over an answer holding that copy "
        'counts it once', () {
      // The answer to an acknowledged update lists the copy a later add made
      // on an attempt whose answer was lost.
      final answer = CollectionEntrySnapshot(
        entry: _entry(quantity: 2, rating: 7),
        copies: [_copy('s1'), _keyed('s9', 'k1')],
      );

      final replayed = _replay(answer, [
        _addCopy('k1'),
        _addCopy('k2'),
        _update(rating: 9),
      ]);

      expect(replayed.entry.quantity, 3);
      expect(replayed.entry.rating, 9);
      expect(replayed.copies.map((copy) => copy.id), ['s1', 's9', 'k2']);
      expect(replayed.copies[1], _keyed('s9', 'k1'));
    });

    test('an entry add whose revive the server made counts that copy once: '
        'over the live entry it makes none', () {
      final value = CollectionEntrySnapshot(
        entry: _entry(),
        copies: [_keyed('s9', 'k1')],
      );

      final replayed = _replay(value, [_addEntry(copyId: 'k1', rating: 8)]);

      expect(replayed, value.copyWith(entry: value.entry.copyWith(rating: 8)));
    });

    test("a copy removal naming the add's key marks nothing until the add "
        'is acknowledged', () {
      // The removal names the copy by the id it had here, the key. The add's
      // acknowledgement moves it to the server's id; until then the copy the
      // server made counts, once too often, as a removed one does above.
      final value = CollectionEntrySnapshot(
        entry: _entry(quantity: 2),
        copies: [_copy('s1'), _keyed('s9', 'k1')],
      );

      final replayed = _replay(value, [_addCopy('k1'), _removeCopy('k1')]);

      expect(replayed, value);
    });
  });
}
