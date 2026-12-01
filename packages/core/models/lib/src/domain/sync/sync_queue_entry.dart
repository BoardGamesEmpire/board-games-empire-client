import 'package:freezed_annotation/freezed_annotation.dart';

import 'package:models/src/domain/sync/sync_operation.dart';
import 'package:models/src/domain/sync/sync_status.dart';

part 'sync_queue_entry.freezed.dart';
part 'sync_queue_entry.g.dart';

/// A pending write operation waiting to reach the server.
///
/// Entries are created immediately when the user performs an offline-capable
/// write. The drain sends them in [createdAt] order whenever a pass runs
/// (#121).
@freezed
abstract class SyncQueueEntry with _$SyncQueueEntry {
  const factory SyncQueueEntry({
    required String id,

    /// Serialised [SyncOperation]. Use [operation] to deserialize.
    required String payload,

    required DateTime createdAt,
    @Default(SyncStatus.pending) SyncStatus status,

    /// Counted failed attempts (#121). At [maxRetries] the entry is
    /// exhausted and no pass sends it again; a parked entry is raised to it
    /// at once.
    @Default(0) int retryCount,

    /// Last error message for diagnostics. Null on first attempt.
    String? lastError,
    DateTime? lastAttemptAt,
  }) = _SyncQueueEntry;
  const SyncQueueEntry._();

  factory SyncQueueEntry.fromJson(Map<String, dynamic> json) =>
      _$SyncQueueEntryFromJson(json);

  static const int maxRetries = 5;

  /// How long a claim holds an entry before another sender may take it
  /// (#430). A sender that dies mid-send leaves its claim behind, and the
  /// lease is what frees it.
  ///
  /// Requests time out at 10s to connect plus 10s to receive, and the
  /// payloads are small JSON, so a live send finishes well inside this: one
  /// request, or for a copy op two in turn, the op and the entry's re-read
  /// (#1134). A send that outlives it can be delivered twice. The second
  /// delivery adds no data: household and event creates, an entry add and a
  /// copy add are keyed (#131, #499, #1134), an update writes absolute values,
  /// and a second remove reports already-removed. Two costs are accepted. One
  /// is ordering: a late update can land after a newer one. The other is an
  /// entry add that found its entry owned: it made no copy, so it keeps no
  /// key, and its second delivery writes its rating and comment again, and
  /// acquires the entry again if it was removed in between.
  static const Duration claimLease = Duration(minutes: 2);

  /// Deserializes the stored payload into a typed [SyncOperation].
  SyncOperation get operation => SyncOperation.deserialize(payload);

  bool get isPending => status == SyncStatus.pending;
  bool get isExhausted => retryCount >= maxRetries;
  bool get canRetry => status == SyncStatus.failed && !isExhausted;

  /// Out of retries, parked included, and not yet completed: no sender takes
  /// it and nothing drops it until someone retries or discards it by hand
  /// (#190). The rule `SyncQueueRepository.watchStuckEntries` lists by.
  bool get isStuck => isExhausted && status != SyncStatus.completed;

  /// Names the entry and where it stands, and leaves out [payload] and
  /// [lastError]. A payload holds what its owner alone may read, such as a
  /// copy's price and note (#1134), and a printed object can reach a log or a
  /// crash report.
  @override
  String toString() =>
      'SyncQueueEntry(id: $id, createdAt: $createdAt, status: ${status.name}, '
      'retryCount: $retryCount, lastAttemptAt: $lastAttemptAt)';
}
