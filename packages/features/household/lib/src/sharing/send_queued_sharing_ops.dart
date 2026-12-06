import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:observability/observability.dart';

/// Sends [queued], the ops one write to the viewer's say over a household's
/// game pool queued (#493), through [sender]: each at once
/// ([SendQueuedOpNow.sendNow]) and in the order queued, as every write that
/// queues an op sends it. Nothing wakes the queue's drain on an enqueue, so
/// an op left unsent would wait for the next connectivity edge.
///
/// Stops at a send that failed in a way that stops a drain's pass
/// ([SyncFailure.stopsPass]), as one the server can't be reached for, and at
/// a claim that threw, as one does for a queue disposed with its session:
/// the rest would fare the same, and the drain sends them later.
///
/// A claim that throws is logged on [logger] by its type alone, since its
/// text could quote a reason, the viewer's own note. Never throws.
Future<void> sendEachNow(
  SyncOperationSender sender,
  List<QueuedSharingOp> queued, {
  required BgeLogger logger,
}) async {
  for (final (:syncQueueId, :operation) in queued) {
    var claimFailed = false;
    final delivery = await sender.sendNow(
      syncQueueId,
      operation,
      onClaimFailed: (error, stackTrace) {
        claimFailed = true;
        logger.error(
          'Could not claim the queued sharing change; left queued',
          stackTrace: stackTrace,
          context: {'error': '${error.runtimeType}'},
        );
      },
    );
    if (claimFailed) return;
    if (delivery case SyncFailed(:final failure) when failure.stopsPass) {
      return;
    }
  }
}
