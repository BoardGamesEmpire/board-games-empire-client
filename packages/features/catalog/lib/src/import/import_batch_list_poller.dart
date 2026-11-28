import 'dart:async';

import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// Answers the import batches several followers poll from one
/// `GET /games/import` list request (#595).
///
/// It exists for the request limit. Each import follower polls every 4
/// seconds, and the server allows 20 requests a route a minute, so N batches
/// polled on their own route, `GET /games/import/:batchId`, would be 15N
/// requests a minute against those 20: two followed imports already pass
/// it. Read through one poller, they cost one list request every [maxAge]
/// at most, 15 a minute however many there are.
///
/// Hand [read] to each follower as its `ImportBatchRead`. A read:
///
/// - **joins a list request already in flight,** and ends as it does;
/// - **otherwise reuses the last request's end,** an answer or a failure
///   alike, while that end, timed from when it came, is younger than
///   [maxAge], by a stopwatch: the device's clock can be set back, and an
///   answer would then stay young until the clock caught up;
/// - **otherwise sends a new request** for the first
///   [GamesRemoteDataSource.importsPageSize] batches.
///
/// A batch the answer doesn't list reads as null: imports started elsewhere
/// may have pushed it off the page, so it is no news, not a missing batch.
///
/// A failed request's error goes to every read that joined it or reused it,
/// as the remote threw it. Failures are held to [maxAge] as answers are, or
/// the bound would go as the server failed: each follower polls at its own
/// moment, so ten of them in an outage, or refused by the request limit
/// itself, would send ten requests every 4 seconds.
///
/// ## Closing
///
/// [close] refuses later reads with a [StateError]. A request already in
/// flight is left to finish, since the remote can't cancel one: the reads
/// that joined it get its answer or its error as they would have, and each
/// follower, closed first, checks for that itself. So nothing a close
/// interrupts is left as an error that nobody awaits.
class ImportBatchListPoller {
  ImportBatchListPoller({
    required this._remote,
    this.maxAge = defaultMaxAge,
    Duration Function()? elapsed,
  }) : _elapsed = elapsed ?? _stopwatch();

  /// The time since the poller was made, which only ever moves forward.
  static Duration Function() _stopwatch() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }

  /// How long an answer is reused: the followers' poll interval, so a
  /// follower that reads every 4 seconds never gets the same answer twice.
  static const Duration defaultMaxAge = Duration(seconds: 4);

  /// How long an answer is reused before a read asks again.
  final Duration maxAge;

  final GamesRemoteDataSource _remote;

  /// A time that only moves forward, from any start, to age answers by.
  final Duration Function() _elapsed;

  /// The latest request, in flight or ended.
  Future<List<ImportBatch>>? _request;

  /// When [_request] ended, with an answer or a failure. Null while it is in
  /// flight.
  Duration? _endedAt;
  bool _closed = false;

  /// The batch [batchId] as the latest list answer has it, or null when that
  /// answer doesn't list it.
  ///
  /// Throws the remote's [GamesRemoteException] when the request this read
  /// joined or reused failed, and a [StateError] once the poller has closed.
  Future<ImportBatch?> read(String batchId) async {
    if (_closed) {
      throw StateError('ImportBatchListPoller read after close');
    }
    final batches = await _batches();
    for (final batch in batches) {
      if (batch.batchId == batchId) return batch;
    }
    return null;
  }

  /// Stops answering: every later [read] throws a [StateError].
  void close() => _closed = true;

  Future<List<ImportBatch>> _batches() {
    if (_request case final latest?) {
      final endedAt = _endedAt;
      if (endedAt == null || _elapsed() - endedAt < maxAge) return latest;
    }

    final request = _remote.fetchImports();
    _request = request;
    _endedAt = null;
    // However the request ends, so a failure is held to [maxAge] too. The
    // reads that joined it take its error; this copy of it is dropped.
    request.whenComplete(() => _endedAt = _elapsed()).ignore();
    return request;
  }
}
