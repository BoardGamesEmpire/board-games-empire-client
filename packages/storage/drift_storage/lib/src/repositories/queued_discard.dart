import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';

/// A queue entry a repository was asked to discard, and what it holds.
///
/// `operation` is null when the payload won't decode, such as a create a
/// newer build queued.
typedef QueuedDiscard = ({SyncQueueEntry entry, SyncOperation? operation});

/// The opening every repository's `discardQueuedOp` shares: reads the entry
/// [syncQueueId] names and decodes its op.
///
/// Returns null for an entry that isn't there. Throws an [ArgumentError]
/// saying [refusal] for an op [owns] says another repository discards. An op
/// that won't decode is returned undecoded: each repository decides what it
/// leaves behind.
///
/// Writes nothing, and doesn't call `discardStuck`: the caller does that in
/// the statement that deletes the entry, so a retry from another tab can't
/// slip in between.
Future<QueuedDiscard?> readQueuedDiscard(
  SyncQueueRepository queue,
  String syncQueueId, {
  required bool Function(SyncOperation operation) owns,
  required String refusal,
}) async {
  final entry = await queue.getEntry(syncQueueId);
  if (entry == null) return null;

  SyncOperation? operation;
  try {
    operation = entry.operation;
  } on Object {
    operation = null;
  }
  if (operation != null && !owns(operation)) {
    throw ArgumentError.value(syncQueueId, 'syncQueueId', refusal);
  }
  return (entry: entry, operation: operation);
}
