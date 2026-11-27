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
/// - **joins a list request already in flight,** and answers from it;
/// - **otherwise reuses the last answer** while that answer, timed from when
///   it arrived, is younger than [maxAge], by a stopwatch: the device's
///   clock can be set back, and an answer would then stay young until the
///   clock caught up;
/// - **otherwise sends a new request** for the first
///   [GamesRemoteDataSource.importsPageSize] batches.
///
/// A batch the answer doesn't list reads as null: imports started elsewhere
/// may have pushed it off the page, so it is no news, not a missing batch.
///
/// A failed request is never reused. Its error goes to every read that
/// joined it, as the remote threw it, and the next read asks again.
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

  Future<List<ImportBatch>>? _inFlight;
  ({List<ImportBatch> batches, Duration at})? _answer;
  bool _closed = false;

  /// The batch [batchId] as the latest list answer has it, or null when that
  /// answer doesn't list it.
  ///
  /// Throws the remote's [GamesRemoteException] when the request this read
  /// rode on failed, and a [StateError] once the poller has closed.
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
    if (_inFlight case final inFlight?) return inFlight;
    if (_answer case (:final batches, :final at)
        when _elapsed() - at < maxAge) {
      return Future.value(batches);
    }

    final request = _ask();
    _inFlight = request;
    // Frees the slot however the request ends, so a failure is not reused.
    // The reads that joined it take its error; this copy of it is dropped.
    request.whenComplete(() {
      if (identical(_inFlight, request)) _inFlight = null;
    }).ignore();
    return request;
  }

  Future<List<ImportBatch>> _ask() async {
    final batches = await _remote.fetchImports();
    _answer = (batches: batches, at: _elapsed());
    return batches;
  }
}
