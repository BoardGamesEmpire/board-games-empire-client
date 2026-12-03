import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/src/pool/household_game_pool_event.dart';
import 'package:household/src/pool/household_game_pool_state.dart';
import 'package:hydration/hydration.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart';

/// Drives a household's game pool page (#492): the cached copy of the
/// household's game pool, narrowed on the device by the search and the
/// filters, and what the household's pass is doing to it.
///
/// | cache | pass | state |
/// |---|---|---|
/// | nothing yet | any | loading |
/// | no copy | running, not asked for | loading |
/// | no copy | anything else | not loaded, saying whether the last failed |
/// | games | any | ready, saying whether the last pass failed |
/// | error | any | error, until the cache answers again |
/// | ended, nothing read | any | error: nothing answered, and nothing will |
/// | ended, games read | any | those games, frozen |
///
/// "No copy" is the cache's null: this device has never read the game pool,
/// or a pass found the household gone and cleared it. A pass the user asked
/// for over no copy keeps the state it started from, saying it runs, so
/// the retry they pressed keeps its place. One nobody asked for, as opening
/// the page starts, shows the spinner.
///
/// ## Narrowed on the device
///
/// The page shows the whole game pool, as the server orders it, by title
/// then id: no sort here. [HouseholdGamePoolFilterChanged] narrows it with
/// [filterGamePool], and the filter outlasts every new copy the cache
/// sends, so a refresh landing under it changes the games, not what they
/// are narrowed to. The Owner and Platform choices are worked out from
/// every game, not the ones shown, so choosing one never takes another
/// away.
///
/// ## The retry
///
/// The bloc calls `onRetry` rather than the button, because starting a pass
/// and saying one is running are the same event, as on the household list.
/// A retry from a failed read reads the cache again too, on a new
/// subscription, unless the cache has ended.
///
/// A null `hydration` stream means there is no pass to wait for, which
/// reads as settled rather than as loading forever.
class HouseholdGamePoolBloc
    extends Bloc<HouseholdGamePoolEvent, HouseholdGamePoolState> {
  HouseholdGamePoolBloc({
    required Stream<List<GamePoolGame>?> Function() games,
    Stream<Hydration>? hydration,
    this._onRetry,
    BgeLogger? logger,
  }) : _readGames = games,
       _hasHydrationSource = hydration != null,
       _logger = logger ?? BgeLogger('bge.household.game_pool'),
       super(const HouseholdGamePoolLoading()) {
    on<HouseholdGamePoolCacheUpdated>(_onCacheUpdated);
    on<HouseholdGamePoolCacheFailed>(_onCacheFailed);
    on<HouseholdGamePoolCacheEnded>(_onCacheEnded);
    on<HouseholdGamePoolHydrationUpdated>(_onHydrationUpdated);
    on<HouseholdGamePoolFilterChanged>(_onFilterChanged);
    on<HouseholdGamePoolRetryRequested>(_onRetryRequested);

    _hydrationUpdates = hydration?.listen(
      (reading) => add(HouseholdGamePoolHydrationUpdated(reading)),
      // Nothing errors this stream today. If something does, the annotation
      // is what is lost, not the games it annotates.
      onError: (Object error, StackTrace stackTrace) => _logger.warn(
        'Game pool refresh status stream failed',
        error: error,
        stackTrace: stackTrace,
      ),
    );

    // After the pass's status, whose replay is then queued first: a cache
    // answering at once must not read "no copy" as settled while the pass
    // that opening the page started is reading one.
    _cache = _watchCache();
  }

  /// Makes a new subscription's cache stream.
  final Stream<List<GamePoolGame>?> Function() _readGames;

  /// Runs one pass, or null where this composition has none.
  final Future<void> Function()? _onRetry;

  final BgeLogger _logger;

  /// Whether a retry would run anything. The page reads it to decide
  /// whether to offer one at all.
  bool get canRetry => _onRetry != null;

  late StreamSubscription<List<GamePoolGame>?> _cache;
  StreamSubscription<Hydration>? _hydrationUpdates;

  /// Whether the cache has answered at all, which is not the same as having
  /// answered with a copy.
  bool _answered = false;

  /// The cache's last answer: null for no copy.
  List<GamePoolGame>? _games;

  /// What the games are narrowed to.
  GamePoolFilter _filter = const GamePoolFilter();

  /// Set by a failed read, cleared by the next answer.
  bool _readFailed = false;

  /// Set once the cache stream has ended, after which nothing reads it
  /// again.
  bool _cacheEnded = false;

  /// Whether a pass's status was given. Until it speaks, a cache with no
  /// copy waits: the pass opening the page started may be reading one.
  final bool _hasHydrationSource;
  bool _hydrationSeen = false;

  /// What the pass last reported. The default is also what an absent pass
  /// means: idle, nothing failed.
  Hydration _hydration = const Hydration();

  /// Whether a pass this page asked for is still running.
  bool get _retrying => _inFlight != null;

  /// Ends with the pass this page asked for, while it runs.
  Future<void>? _inFlight;

  /// Set once [close] starts, so a retry ending then reads nothing again.
  bool _closing = false;

  StreamSubscription<List<GamePoolGame>?> _watchCache() => _readGames().listen(
    (games) => add(HouseholdGamePoolCacheUpdated(games)),
    onError: (Object error, StackTrace stackTrace) {
      _logger.warn(
        'Game pool read failed',
        error: error,
        stackTrace: stackTrace,
      );
      add(const HouseholdGamePoolCacheFailed());
    },
    onDone: () => add(const HouseholdGamePoolCacheEnded()),
  );

  void _onCacheUpdated(
    HouseholdGamePoolCacheUpdated event,
    Emitter<HouseholdGamePoolState> emit,
  ) {
    _readFailed = false;
    _answered = true;
    _games = event.games;
    _emitDerived(emit);
  }

  void _onCacheFailed(
    HouseholdGamePoolCacheFailed event,
    Emitter<HouseholdGamePoolState> emit,
  ) {
    _readFailed = true;
    _emitDerived(emit);
  }

  void _onCacheEnded(
    HouseholdGamePoolCacheEnded event,
    Emitter<HouseholdGamePoolState> emit,
  ) {
    _cacheEnded = true;
    // What was read stays up while the auth redirect pops the route.
    if (_answered) return;
    // Held like a failed read: a closed stream will never answer.
    _readFailed = true;
    _emitDerived(emit);
  }

  void _onHydrationUpdated(
    HouseholdGamePoolHydrationUpdated event,
    Emitter<HouseholdGamePoolState> emit,
  ) {
    _hydrationSeen = true;
    _hydration = event.hydration;
    _emitDerived(emit);
  }

  void _onFilterChanged(
    HouseholdGamePoolFilterChanged event,
    Emitter<HouseholdGamePoolState> emit,
  ) {
    _filter = event.filter;
    _emitDerived(emit);
  }

  Future<void> _onRetryRequested(
    HouseholdGamePoolRetryRequested event,
    Emitter<HouseholdGamePoolState> emit,
  ) async {
    try {
      await _retry(emit);
    } finally {
      // Never with an error: the spinner a pull handed this to ends with
      // the pass, whatever it did.
      event.done?.complete();
    }
  }

  Future<void> _retry(Emitter<HouseholdGamePoolState> emit) async {
    final retry = _onRetry;
    if (retry == null || _closing) return;

    // Already running one this page asked for: the sync would join it, but
    // the buttons should not queue passes either. A request made now waits
    // for that pass instead of returning at once, so a pull's spinner ends
    // with it, as the household list's does (#314). This handler runs while
    // the first still awaits because the event takes bloc's default,
    // concurrent transformer: `droppable()` would drop the joining request
    // unrun, and its `done` would never complete.
    final running = _inFlight;
    if (running != null) return running;

    if (_readFailed && !_cacheEnded) {
      final failed = _cache;
      _cache = _watchCache();
      unawaited(failed.cancel());
    }

    final ended = Completer<void>();
    _inFlight = ended.future;
    _emitDerived(emit);

    try {
      await retry();
    } on Object catch (error, stackTrace) {
      // Unreachable by contract: the sync reports a failure through the
      // status. Caught anyway, because the cost of being wrong is a stuck
      // "refreshing" the user can't clear. Caught here, once, so a request
      // waiting on [_inFlight] never sees it.
      _logger.warn(
        'Game pool refresh escaped its own error handling',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      _inFlight = null;
      ended.complete();
    }

    if (!isClosed) _emitDerived(emit);
  }

  void _emitDerived(Emitter<HouseholdGamePoolState> emit) {
    final next = _derive();
    // The first emit is not deduplicated by the bloc, and the loading the
    // page starts in is often the first state derived too.
    if (next != state) emit(next);
  }

  HouseholdGamePoolState _derive() {
    if (_readFailed) return HouseholdGamePoolError(refreshing: _retrying);
    if (!_answered) return HouseholdGamePoolLoading(refreshing: _retrying);

    final games = _games;
    if (games == null) {
      final waiting =
          !_retrying &&
          ((_hasHydrationSource && !_hydrationSeen) ||
              _hydration.state == HydrationState.running);
      if (waiting) return const HouseholdGamePoolLoading();
      return HouseholdGamePoolNotLoaded(
        refreshFailed: _hydration.lastPassFailed,
        refreshing: _retrying,
      );
    }

    return HouseholdGamePoolReady(
      games: games,
      shown: filterGamePool(games, _filter),
      filter: _filter,
      owners: _ownersOf(games),
      platforms: _platformsOf(games),
      refreshFailed: _hydration.lastPassFailed,
      refreshing: _retrying,
    );
  }

  /// Each member who owns one of [games], once, as first met.
  static List<GamePoolMemberChoice> _ownersOf(List<GamePoolGame> games) {
    final seen = <String, GamePoolMemberChoice>{};
    for (final game in games) {
      for (final owner in game.owners) {
        seen.putIfAbsent(
          owner.memberId,
          () => (
            memberId: owner.memberId,
            userId: owner.userId,
            name: owner.name,
          ),
        );
      }
    }
    return List.unmodifiable(seen.values);
  }

  /// Each platform one of [games] is on, once, by name.
  static List<GamePoolPlatformChoice> _platformsOf(List<GamePoolGame> games) {
    final seen = <String, GamePoolPlatformChoice>{};
    for (final game in games) {
      for (final owner in game.owners) {
        seen.putIfAbsent(
          owner.platformId,
          () => (platformId: owner.platformId, name: owner.platformName),
        );
      }
    }
    final platforms = seen.values.toList()
      ..sort((a, b) {
        final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        return byName != 0 ? byName : a.platformId.compareTo(b.platformId);
      });
    return List.unmodifiable(platforms);
  }

  @override
  Future<void> close() async {
    _closing = true;
    await _cache.cancel();
    await _hydrationUpdates?.cancel();
    return super.close();
  }
}
