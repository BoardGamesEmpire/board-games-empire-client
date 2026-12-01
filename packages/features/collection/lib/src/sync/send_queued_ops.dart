import 'package:game_collection/src/sync/collection_sync.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';

/// Sends a change to a collection entry that went out as several ops (#1134).
extension SendQueuedOps on SyncOperationSender {
  /// Sends [queued], every op one write queued for one entry, in that order and
  /// each at once ([SendQueuedOpNow.sendNow]), and returns what became of the
  /// change. Never throws.
  ///
  /// Stops at one that was tried and stays queued: it is ahead of the rest,
  /// which would each be held behind it, and the drain sends them after it. So
  /// does one whose claim threw, which is handed to [onClaimFailed]. A queue
  /// disposed with its session would throw for every one of the rest.
  ///
  /// [queued] must not be empty.
  Future<CollectionSync> sendEachNow(
    List<QueuedCollectionOp> queued, {
    required void Function(Object error, StackTrace stackTrace) onClaimFailed,
  }) async {
    final deliveries = <SyncDelivery>[];
    var claimFailed = false;
    for (final (:syncQueueId, :operation) in queued) {
      final delivery = await sendNow(
        syncQueueId,
        operation,
        onClaimFailed: (error, stackTrace) {
          claimFailed = true;
          onClaimFailed(error, stackTrace);
        },
      );
      deliveries.add(delivery);
      if (delivery is SyncFailed || claimFailed) break;
    }
    return CollectionSync.worstOf(deliveries);
  }
}
