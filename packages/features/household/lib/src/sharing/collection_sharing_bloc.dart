import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/src/sharing/collection_sharing_event.dart';
import 'package:household/src/sharing/collection_sharing_state.dart';
import 'package:household/src/sharing/send_queued_sharing_ops.dart';
import 'package:hydration/hydration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart';

/// Drives the household screen's "Your sharing" section (#493): the
/// viewer's own collection sharing, from their member row, and their
/// excluded games, from the store, with the writes that change them.
///
/// ## Every write is queued
///
/// Each write lands on the device first and is sent when the server can be
/// reached, so each works offline. They go one at a time, in the order the
/// viewer asked for them, so a reason saved and then a put back reach the
/// store, and the server, in that order.
///
/// Once a write lands, the op it queued is sent at once through the
/// `sender` ([sendEachNow]), as every write that queues one does: nothing
/// wakes the queue's drain on an enqueue (#493). The sends go one at a time
/// too, in the same order, without holding the next write back. What a send
/// comes to shows nowhere here: the store says when the change lands, and an
/// op that stays queued is the drain's. A claim that throws is logged by its
/// type alone, since its text could quote a reason.
///
/// A write that throws, as one does for a household the server doesn't
/// know yet or with no member row for the viewer, changes nothing, and its
/// error is logged here and goes no further: nothing reaches the crash
/// prompt.
///
/// ## What shows at once
///
/// - **The switch** shows the viewer's last choice, waiting, from the
///   moment they make it until the member row agrees, through any earlier
///   writes still landing. A write that fails leaves the member row as it
///   was, and the switch shows it again.
/// - **Put back** takes the row away at once. It stays away until the store
///   no longer lists it; a write that fails brings it back.
/// - **A reason** shows once the store has it, which is at once: the
///   store's own list puts the row on top, waiting.
///
/// A reason is the viewer's own note: no log line here names it.
///
/// ## The reads
///
/// `onRetry` runs one read of the excluded games from the server; a second
/// request while it runs waits for it. The state says while that retry
/// runs, and, from `hydration`, while any read runs, the one the section
/// starts as it opens included, and whether the last one failed. A null
/// `hydration` stream means there is no read to report on: nothing runs,
/// and nothing failed.
class CollectionSharingBloc
    extends Bloc<CollectionSharingEvent, CollectionSharingState> {
  CollectionSharingBloc({
    required String householdId,
    required this._currentUserId,
    required CollectionSharingRepository repository,
    required HouseholdRepository households,
    required this._sender,
    Stream<Hydration>? hydration,
    this._onRetry,
    BgeLogger? logger,
  }) : _householdId = householdId,
       _repository = repository,
       _logger = logger ?? BgeLogger('bge.household.collection_sharing'),
       super(const CollectionSharingState()) {
    on<CollectionSharingMembersUpdated>(_onMembersUpdated);
    on<CollectionSharingExcludedUpdated>(_onExcludedUpdated);
    on<CollectionSharingHydrationUpdated>(_onHydrationUpdated);
    on<CollectionSharingToggled>(_onToggled);
    on<CollectionSharingPutBack>(_onPutBack);
    on<CollectionSharingReasonEdited>(_onReasonEdited);
    on<CollectionSharingRetryRequested>(_onRetryRequested);

    _subscriptions.addAll([
      households
          .watchMembers(householdId)
          .listen(
            (members) => add(CollectionSharingMembersUpdated(members)),
            // The switch keeps what it showed: the member row it reflects
            // is what is lost, not the control.
            onError: (Object error, StackTrace stackTrace) => _logger.warn(
              'Member read failed',
              error: error,
              stackTrace: stackTrace,
            ),
          ),
      repository
          .watchExcludedGames(householdId)
          .listen(
            (games) => add(CollectionSharingExcludedUpdated(games)),
            // The list keeps what it showed.
            onError: (Object error, StackTrace stackTrace) => _logger.warn(
              'Excluded games read failed',
              error: error,
              stackTrace: stackTrace,
            ),
          ),
      ?hydration?.listen(
        (reading) => add(CollectionSharingHydrationUpdated(reading)),
        // Nothing errors this stream today. If something does, the stale
        // banner is what is lost, not the list it annotates.
        onError: (Object error, StackTrace stackTrace) => _logger.warn(
          'Excluded games refresh status stream failed',
          error: error,
          stackTrace: stackTrace,
        ),
      ),
    ]);
  }

  final String _householdId;
  final String _currentUserId;
  final CollectionSharingRepository _repository;
  final SyncOperationSender _sender;
  final Future<void> Function()? _onRetry;
  final BgeLogger _logger;

  final List<StreamSubscription<Object?>> _subscriptions = [];

  /// The viewer's member row, or null while there is none.
  HouseholdMember? _member;

  /// Whether the store has answered.
  bool _excludedRead = false;

  /// The store's last answer.
  List<ExcludedGame>? _excluded;

  /// What the last refresh reported. The default is also what an absent
  /// refresh means: nothing failed.
  Hydration _hydration = const Hydration();

  /// The end of the last write asked for. Each write waits for the one
  /// before it.
  Future<void> _writes = Future<void>.value();

  /// The end of the last send started. Each send waits for the one before
  /// it.
  Future<void> _sends = Future<void>.value();

  /// The viewer's last choice for the switch, while it may differ from the
  /// member row: from the toggle until the member row agrees once every
  /// sharing write has landed.
  bool? _chosenSharing;

  /// Sharing writes asked for and not yet landed.
  int _sharingWrites = 0;

  /// Set when the last sharing write landed before the member row showed
  /// it: the next member row is the store's after the write.
  bool _settleOnNextMembers = false;

  /// Entries put back on this screen, by how many of their put backs are
  /// still landing.
  final Map<String, int> _putBacks = {};

  /// Entries whose put back landed while the store still listed them: the
  /// next answer is the store's after the write.
  final Set<String> _putBacksLanded = {};

  /// Ends with the read the viewer asked for, while it runs.
  Future<void>? _inFlight;

  bool _closing = false;

  void _onMembersUpdated(
    CollectionSharingMembersUpdated event,
    Emitter<CollectionSharingState> emit,
  ) {
    _member = event.members
        .where((member) => member.userId == _currentUserId)
        .firstOrNull;
    if (_sharingWrites == 0 && (_settleOnNextMembers || _memberAgrees())) {
      _chosenSharing = null;
      _settleOnNextMembers = false;
    }
    _emitDerived(emit);
  }

  void _onExcludedUpdated(
    CollectionSharingExcludedUpdated event,
    Emitter<CollectionSharingState> emit,
  ) {
    _excludedRead = true;
    _excluded = event.games;
    // The store's answer after their writes: it lists them no more, or
    // lists them again, excluded anew.
    _putBacksLanded.clear();
    _emitDerived(emit);
  }

  void _onHydrationUpdated(
    CollectionSharingHydrationUpdated event,
    Emitter<CollectionSharingState> emit,
  ) {
    _hydration = event.hydration;
    _emitDerived(emit);
  }

  Future<void> _onToggled(
    CollectionSharingToggled event,
    Emitter<CollectionSharingState> emit,
  ) async {
    _chosenSharing = event.on;
    _settleOnNextMembers = false;
    _sharingWrites++;
    _emitDerived(emit);

    final landed = await _write(
      'Collection sharing write failed',
      () async => [
        await _repository.setCollectionSharing(_householdId, on: event.on),
      ],
    );

    _sharingWrites--;
    if (_sharingWrites == 0) {
      if (!landed || _memberAgrees()) {
        _chosenSharing = null;
      } else {
        _settleOnNextMembers = true;
      }
    }
    _emitDerived(emit);
  }

  Future<void> _onPutBack(
    CollectionSharingPutBack event,
    Emitter<CollectionSharingState> emit,
  ) async {
    final id = event.collectionEntryId;
    _putBacks.update(id, (count) => count + 1, ifAbsent: () => 1);
    _emitDerived(emit);

    final landed = await _write(
      'Put back failed',
      () async => [await _repository.restoreExcludedGame(_householdId, id)],
    );

    final left = _putBacks.update(id, (count) => count - 1);
    if (left == 0) {
      _putBacks.remove(id);
      // Left out until the store, after the write, no longer lists it.
      final listed =
          _excluded?.any((game) => game.collectionEntryId == id) ?? false;
      if (landed && listed) _putBacksLanded.add(id);
    }
    _emitDerived(emit);
  }

  Future<void> _onReasonEdited(
    CollectionSharingReasonEdited event,
    Emitter<CollectionSharingState> emit,
  ) async {
    // The store's own list shows the reason, on top and waiting, once the
    // write lands.
    await _write(
      'Exclusion reason write failed',
      () async => [
        await _repository.setExclusionReason(
          _householdId,
          event.collectionEntryId,
          event.reason,
        ),
      ],
      carriesReason: true,
    );
  }

  Future<void> _onRetryRequested(
    CollectionSharingRetryRequested event,
    Emitter<CollectionSharingState> emit,
  ) async {
    final retry = _onRetry;
    if (retry == null || _closing) return;
    // Already running one the viewer asked for: a second request waits for
    // it rather than queueing another. It runs while the first awaits
    // because the event takes bloc's default, concurrent transformer.
    final running = _inFlight;
    if (running != null) return running;

    final ended = Completer<void>();
    _inFlight = ended.future;
    _emitDerived(emit);
    try {
      await retry();
    } on Object catch (error, stackTrace) {
      // Unreachable by contract: the sync reports a failure through the
      // status. Caught anyway, so a stuck "refreshing" can't outlast it.
      _logger.warn(
        'Excluded games refresh escaped its own error handling',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      _inFlight = null;
      ended.complete();
    }
    _emitDerived(emit);
  }

  /// Runs [write] after every write asked for before it, and says whether
  /// it landed. The ops a write that landed queued are sent ([_send]). A
  /// write that throws is logged and goes no further. One that
  /// [carriesReason] is logged without its error, which could quote the
  /// reason.
  Future<bool> _write(
    String failure,
    Future<List<QueuedSharingOp>> Function() write, {
    bool carriesReason = false,
  }) {
    final landed = Completer<bool>();
    _writes = _writes.then((_) async {
      try {
        final queued = await write();
        landed.complete(true);
        _send(queued);
      } on Object catch (error, stackTrace) {
        _logger.warn(
          failure,
          error: carriesReason ? null : error,
          stackTrace: stackTrace,
        );
        landed.complete(false);
      }
    });
    return landed.future;
  }

  /// Sends [queued] ([sendEachNow]) after every send started before it,
  /// without waiting. See "Every write is queued".
  void _send(List<QueuedSharingOp> queued) {
    _sends = _sends.then(
      (_) => sendEachNow(_sender, queued, logger: _logger),
    );
  }

  /// Whether the member row shows the viewer's last choice.
  bool _memberAgrees() {
    final member = _member;
    return member != null && member.collectionSharing == _chosenSharing;
  }

  void _emitDerived(Emitter<CollectionSharingState> emit) {
    if (isClosed || emit.isDone) return;
    final next = _derive();
    // The first emit is not deduplicated by the bloc.
    if (next != state) emit(next);
  }

  CollectionSharingState _derive() {
    final member = _member;
    final chosen = _chosenSharing;
    final excluded = _excluded;
    return CollectionSharingState(
      sharing: member == null
          ? null
          : CollectionSharingSwitch(
              on: chosen ?? member.collectionSharing,
              waiting:
                  chosen != null ||
                  _sharingWrites > 0 ||
                  member.collectionSharingWaiting,
            ),
      excludedRead: _excludedRead,
      excluded: excluded == null
          ? null
          : [
              for (final game in excluded)
                if (!_putBacks.containsKey(game.collectionEntryId) &&
                    !_putBacksLanded.contains(game.collectionEntryId))
                  game,
            ],
      refreshFailed: _hydration.lastPassFailed,
      refreshing: _inFlight != null,
      reading: _hydration.state == HydrationState.running,
    );
  }

  @override
  Future<void> close() async {
    _closing = true;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    return super.close();
  }
}
