import 'package:interfaces/repositories.dart';
import 'package:observability/observability.dart';
import 'package:sync_queue/src/sync_queue_drain.dart';

/// How many of a session's changes haven't reached the server (#459):
/// `waiting` the app will still send on its own, and `stuck` that go nowhere
/// until a retry or a discard, counting those held behind a stuck add.
typedef UnsentChanges = ({int waiting, int stuck});

/// Counts [queue]'s outstanding entries once (#459), or is null when they
/// can't be read within [timeout].
///
/// [collection] says which entries the server has yet to confirm, which
/// decides what a stuck add holds back. A change it holds is stuck with it
/// ([SyncQueueDrain.heldByStuckAdd]): counted as waiting, it would be promised
/// to a sign-in that won't send it. It is read only when something is stuck.
/// Null is a session with no collection, whose queue holds no such change.
///
/// Never throws. A failed read is logged and left to the caller, which signs
/// out unasked: signing out loses nothing, so a read that fails must not keep
/// someone signed in. It reads this device's own database, so it works
/// offline.
Future<UnsentChanges?> readUnsentChanges(
  SyncQueueRepository queue, {
  required GameCollectionRepository? collection,
  Duration timeout = const Duration(seconds: 2),
  BgeLogger? logger,
}) async {
  try {
    return await _count(queue, collection).timeout(timeout);
  } on Object catch (error, stackTrace) {
    (logger ?? BgeLogger('bge.sync.sign_out')).warn(
      'Unsent changes read failed',
      error: error,
      stackTrace: stackTrace,
    );
    return null;
  }
}

/// The queue is read first, as the drain reads it: each add is queued in one
/// transaction with the write to its entry.
Future<UnsentChanges> _count(
  SyncQueueRepository queue,
  GameCollectionRepository? collection,
) async {
  final entries = await queue.getOutstandingEntries();
  var stuck = entries.where((entry) => entry.isStuck).length;
  if (stuck > 0 && collection != null) {
    stuck += SyncQueueDrain.heldByStuckAdd(
      entries,
      localOnly: await collection.getLocalOnlyIds(),
    ).length;
  }
  return (waiting: entries.length - stuck, stuck: stuck);
}
