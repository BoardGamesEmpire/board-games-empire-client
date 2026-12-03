import 'package:models/domain.dart';
import 'package:test/test.dart';

const _entryAdd = AddToCollectionOperation(
  localId: 'gc',
  platformGameId: 'pg',
  medium: 'Physical',
  copyId: 'made-with-entry',
);
const _copyAdd = AddCopyOperation(
  collectionId: 'gc',
  clientRequestId: 'made',
  draft: CopyDraft.empty,
);
const _update = UpdateCollectionOperation(collectionId: 'gc', rating: 4);
const _removal = RemoveFromCollectionOperation(collectionId: 'gc');
const _exclusion = ExcludeGameOperation(
  householdId: 'h1',
  collectionEntryId: 'gc',
);
const _restoration = RestoreExcludedGameOperation(
  householdId: 'h1',
  collectionEntryId: 'gc',
);
const _sharing = SetCollectionSharingOperation(
  householdId: 'h1',
  collectionSharing: false,
);

RemoveCopyOperation _copyRemoval(String copyId) => RemoveCopyOperation(
  collectionId: 'gc',
  copyId: copyId,
  removedOn: PartialDate.year(2026),
);

/// Which ops of one collection entry wait behind one that may never be sent
/// (#121, #1134). The sender's, the drain's and the collection repository's
/// tests show each following it.
void main() {
  /// How the last of [ops] waits behind the others.
  CollectionOpHold holdOfLast(
    List<SyncOperation> ops, {
    required bool localOnly,
  }) {
    final order = CollectionOpOrder(localOnly: localOnly);
    // A list, since a lazy map would pass the order the last op alone.
    return ops.map(order.next).toList().last;
  }

  group('behind an entry add', () {
    final byId = {
      'an update': _update,
      'a removal': _removal,
      'a copy add': _copyAdd,
      'a removal of some other copy': _copyRemoval('other'),
    };
    for (final MapEntry(key: what, value: op) in byId.entries) {
      test('$what of a local-only entry waits, and what follows it', () {
        expect(
          holdOfLast([_entryAdd, op], localOnly: true),
          CollectionOpHold.withLaterOps,
        );
      });

      test('$what of a confirmed entry does not wait', () {
        expect(
          holdOfLast([_entryAdd, op], localOnly: false),
          CollectionOpHold.none,
        );
      });

      test('$what of a local-only entry no entry add is queued for does not '
          'wait', () {
        expect(holdOfLast([op], localOnly: true), CollectionOpHold.none);
      });
    }

    test('another entry add does not wait', () {
      expect(
        holdOfLast([_entryAdd, _entryAdd], localOnly: true),
        CollectionOpHold.none,
      );
    });

    for (final localOnly in [true, false]) {
      test('a removal of the copy it makes waits, and what follows it, in '
          "${localOnly ? 'a local-only' : 'a confirmed'} entry", () {
        expect(
          holdOfLast([
            _entryAdd,
            _copyRemoval('made-with-entry'),
          ], localOnly: localOnly),
          CollectionOpHold.withLaterOps,
        );
      });
    }

    test('one that makes no copy holds no removal of one', () {
      const before = AddToCollectionOperation(
        localId: 'gc',
        platformGameId: 'pg',
        medium: 'Physical',
      );

      expect(
        holdOfLast([before, _copyRemoval('other')], localOnly: false),
        CollectionOpHold.none,
      );
    });
  });

  group('a household sharing op', () {
    test("an exclusion waits behind its entry's queued add while the entry "
        'is local-only', () {
      expect(
        holdOfLast([_entryAdd, _exclusion], localOnly: true),
        CollectionOpHold.withLaterOps,
      );
    });

    test('so does putting one back', () {
      expect(
        holdOfLast([_entryAdd, _restoration], localOnly: true),
        CollectionOpHold.withLaterOps,
      );
    });

    test('an exclusion of a confirmed entry does not wait', () {
      expect(
        holdOfLast([_entryAdd, _exclusion], localOnly: false),
        CollectionOpHold.none,
      );
    });

    test('an exclusion with no entry add queued does not wait', () {
      expect(holdOfLast([_exclusion], localOnly: true), CollectionOpHold.none);
    });

    test('the sharing op names no entry, so it never waits', () {
      expect(
        holdOfLast([_entryAdd, _sharing], localOnly: true),
        CollectionOpHold.none,
      );
      expect(_sharing.collectionEntryId, isNull);
    });

    test('they name the entry they are for, and make no copy', () {
      expect(_exclusion.collectionEntryId, 'gc');
      expect(_restoration.collectionEntryId, 'gc');
      expect(_exclusion.madeCopyId, isNull);
      expect(_restoration.madeCopyId, isNull);
      expect(_sharing.madeCopyId, isNull);
    });

    test('none of them changes an entry, which only its own ops do', () {
      for (final op in <SyncOperation>[
        _entryAdd,
        _copyAdd,
        _update,
        _removal,
        _copyRemoval('made'),
      ]) {
        expect(op.changesEntry, isTrue, reason: '$op');
      }
      for (final op in <SyncOperation>[
        _exclusion,
        _restoration,
        _sharing,
        const CreateHouseholdOperation(localId: 'hh', name: 'Smiths'),
        const CreateEventOperation(
          localId: 'ev',
          draft: EventDraft(title: 'Game night'),
        ),
      ]) {
        expect(op.changesEntry, isFalse, reason: '$op');
      }
    });
  });

  group('behind a copy add', () {
    for (final localOnly in [true, false]) {
      test('a removal of its copy waits alone, in '
          "${localOnly ? 'a local-only' : 'a confirmed'} entry", () {
        expect(
          holdOfLast([_copyAdd, _copyRemoval('made')], localOnly: localOnly),
          CollectionOpHold.alone,
        );
      });
    }

    test('nothing else waits', () {
      for (final op in [
        _entryAdd,
        _update,
        _removal,
        _copyAdd,
        _copyRemoval('other'),
      ]) {
        expect(
          holdOfLast([_copyAdd, op], localOnly: false),
          CollectionOpHold.none,
        );
      }
    });

    test('an entry add behind a removal that waits so waits, and what follows '
        'it', () {
      expect(
        holdOfLast([
          _copyAdd,
          _copyRemoval('made'),
          _entryAdd,
        ], localOnly: false),
        CollectionOpHold.withLaterOps,
      );
    });

    test('an entry add behind a removal that does not wait does not '
        'either', () {
      expect(
        holdOfLast([
          _copyAdd,
          _copyRemoval('other'),
          _entryAdd,
        ], localOnly: false),
        CollectionOpHold.none,
      );
    });

    test('a removal of its copy behind an entry add too holds what follows '
        'it', () {
      expect(
        holdOfLast([
          _entryAdd,
          _copyAdd,
          _copyRemoval('made'),
        ], localOnly: true),
        CollectionOpHold.withLaterOps,
      );
    });
  });

  test('an op waits only behind what was queued before it', () {
    final order = CollectionOpOrder(localOnly: true);

    expect(order.next(_copyRemoval('made')), CollectionOpHold.none);
    expect(order.next(_update), CollectionOpHold.none);
    expect(order.next(_copyAdd), CollectionOpHold.none);
    expect(order.next(_entryAdd), CollectionOpHold.none);
  });

  group('anyGoesOut', () {
    test('is whether a sender that sends what it may, in turn, comes to one, '
        'whatever is queued', () {
      var queues = 0;
      for (final localOnly in [true, false]) {
        _everyQueue(5, (queued) {
          queues++;
          final sent = _sentInTurn(queued, localOnly: localOnly).sent;
          for (final MapEntry(key: what, value: wanted) in _wanted.entries) {
            final goesOut = CollectionOpOrder.anyGoesOut(
              queued,
              localOnly: localOnly,
              wanted: wanted,
            );
            if (goesOut == sent.any(wanted)) continue;
            final ops = [
              for (final entry in queued)
                '${entry.payload}${entry.isStuck ? ' stuck' : ''}',
            ];
            fail(
              '$what goes out: $goesOut, is sent: ${!goesOut}, '
              'localOnly: $localOnly\n${ops.join('\n')}',
            );
          }
        });
      }
      // Each queue twice. So that a change to what is enumerated shows.
      expect(queues, 205952);
    });

    test('asks of each op that goes out, and of no other', () {
      final asked = <SyncOperation>[];

      final any = CollectionOpOrder.anyGoesOut(
        [
          _queued(_copyAdd, stuck: true),
          _queued(_update),
          _queued(_copyRemoval('made')),
          _queued(_removal),
          _queued(_entryAdd),
        ],
        localOnly: false,
        wanted: (op) {
          asked.add(op);
          return false;
        },
      );

      expect(any, isFalse);
      expect(asked.map((op) => op.runtimeType), [
        UpdateCollectionOperation,
        RemoveFromCollectionOperation,
      ]);
    });

    test('is false with nothing queued', () {
      expect(
        CollectionOpOrder.anyGoesOut(
          const [],
          localOnly: true,
          wanted: (_) => true,
        ),
        isFalse,
      );
    });
  });

  group('heldByStuck', () {
    test('is what a sender that sends what it may, in turn, never comes to, '
        'whatever is queued', () {
      var queues = 0;
      for (final localOnly in [true, false]) {
        _everyQueue(5, (queued) {
          queues++;
          final unsent = [
            for (final entry in _sentInTurn(
              queued,
              localOnly: localOnly,
              addConfirms: true,
            ).left)
              if (!entry.isStuck) entry,
          ];
          final held = CollectionOpOrder.heldByStuck(
            queued,
            localOnly: localOnly,
          );
          // Each is the very entry queued, so two alike are told apart.
          var same = held.length == unsent.length;
          for (var i = 0; same && i < held.length; i++) {
            same = identical(held[i], unsent[i]);
          }
          if (same) return;
          String list(List<SyncQueueEntry> entries) => [
            for (final entry in entries)
              '${entry.payload}${entry.isStuck ? ' stuck' : ''}',
          ].join('\n');
          fail(
            'held:\n${list(held)}\nunsent:\n${list(unsent)}\n'
            'localOnly: $localOnly\n${list(queued)}',
          );
        });
      }
      // Each queue twice. So that a change to what is enumerated shows.
      expect(queues, 205952);
    });

    test('is nothing with nothing queued', () {
      expect(CollectionOpOrder.heldByStuck(const [], localOnly: true), isEmpty);
    });
  });
}

SyncQueueEntry _queued(SyncOperation op, {bool stuck = false}) =>
    SyncQueueEntry(
      id: 'q',
      payload: op.serialized,
      createdAt: DateTime.utc(2026),
      status: stuck ? SyncStatus.failed : SyncStatus.pending,
      retryCount: stuck ? SyncQueueEntry.maxRetries : 0,
    );

/// What the enumeration asks for, each in turn.
final Map<String, bool Function(SyncOperation op)> _wanted = {
  'an add': (op) => op is AddCopyOperation || op is AddToCollectionOperation,
  'a copy add': (op) => op is AddCopyOperation,
  'a copy removal': (op) => op is RemoveCopyOperation,
  'an entry removal': (op) => op is RemoveFromCollectionOperation,
};

/// The ops of [queued] a sender comes to send, in turn, by what
/// [CollectionOpOrder.next] holds back each time, with nothing retried or
/// discarded, and the entries left when it has no more to send. With
/// [addConfirms], an entry add sent leaves the entry confirmed.
({List<SyncOperation> sent, List<SyncQueueEntry> left}) _sentInTurn(
  List<SyncQueueEntry> queued, {
  required bool localOnly,
  bool addConfirms = false,
}) {
  final sent = <SyncOperation>[];
  var left = [for (final entry in queued) (entry: entry, op: entry.operation)];
  var unconfirmed = localOnly;
  while (true) {
    final order = CollectionOpOrder(localOnly: unconfirmed);
    var next = -1;
    for (final (index, (:entry, :op)) in left.indexed) {
      final hold = order.next(op);
      // A stuck op, and one held alone, let the ops behind them go first.
      if (entry.isStuck || hold == CollectionOpHold.alone) continue;
      if (hold == CollectionOpHold.none) next = index;
      break;
    }
    if (next < 0) return (sent: sent, left: [for (final l in left) l.entry]);
    final op = left[next].op;
    sent.add(op);
    if (addConfirms && op is AddToCollectionOperation) unconfirmed = false;
    left = [...left.take(next), ...left.skip(next + 1)];
  }
}

/// Calls [visit] with every queue of one to [length] ops of one entry, each op
/// stuck or not: entry adds and copy adds, a removal of each copy they make
/// and of one they don't, and a removal of the entry.
void _everyQueue(int length, void Function(List<SyncQueueEntry>) visit) {
  void extend(List<SyncQueueEntry> queue, List<String> copies) {
    if (queue.isNotEmpty) visit(queue);
    if (queue.length == length) return;
    final made = 'copy-${queue.length}';
    for (final stuck in [false, true]) {
      for (final (op, copy) in <(SyncOperation, String?)>[
        (
          AddToCollectionOperation(
            localId: 'gc',
            platformGameId: 'pg',
            medium: 'Physical',
            copyId: made,
          ),
          made,
        ),
        (
          AddCopyOperation(
            collectionId: 'gc',
            clientRequestId: made,
            draft: CopyDraft.empty,
          ),
          made,
        ),
        for (final copyId in [...copies, 'other']) (_copyRemoval(copyId), null),
        (_removal, null),
      ]) {
        extend([...queue, _queued(op, stuck: stuck)], [...copies, ?copy]);
      }
    }
  }

  extend(const [], const []);
}
