import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/src/bloc/household_detail_event.dart';
import 'package:household/src/bloc/household_detail_state.dart';
import 'package:hydration/hydration.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart';

/// Drives the household detail screen (#270): one household, its member
/// count, and the current user's role in it.
///
/// ## Where the household comes from (#270)
///
/// `HouseholdRepository` has no `watchHousehold(id)` — only `getHousehold`
/// (a Future) and `watchHouseholds()`. This filters the list stream rather
/// than adding the method, and so inherits three behaviours that are
/// already implemented and covered rather than re-deriving them: the
/// membership gate, the tombstone exclusion, and the unauthenticated read
/// the repository routes through the stream body. Every way this household
/// can stop being readable — removed, tombstoned, signed out — arrives as
/// the id simply not being in the next emission.
///
/// The cost is a rebuild when an unrelated household upserts. Households
/// per user are single digits (#267), so it is not a cost.
///
/// ## Why absence waits on the hydrate
///
/// An id that is not in the cache is not the same as an id that does not
/// exist, and on a deep link the difference is the whole answer: the
/// drain runs unawaited from session activation (#267), so this screen
/// can be reached before the cache has been filled.
/// Saying "we couldn't find this household" to someone who has it is the
/// same failure #269 built the list's loading state to avoid.
///
/// So an absent household is *loading* while a pass is running, and
/// not-found once one has settled — including when it settled by failing,
/// which is an answer of a kind: waiting on a pass that already gave up
/// would be a spinner nothing resolves. That case carries `refreshFailed`,
/// so the screen can say it could not check rather than presenting an
/// unverified absence as a settled one.
///
/// An **absent** hydration stream reads as settled, exactly as it does on
/// the list — a container with no household client (#125) must not hang.
///
/// ## Why the roster is a gate, not a decoration
///
/// The member count is one of the three things this screen exists to say,
/// and `Household` carries no count field — it is the roster's length.
///
/// So the screen waits for the roster, and waits through an **empty** one
/// as well as an absent one: the membership gate only shows a household we
/// hold a member row for, so "this household has no members" is false of
/// every household that can appear here. The hydrator makes the empty
/// window reachable rather than theoretical: it writes a household and its
/// roster in one transaction (#268), but the two reach this screen on
/// separate streams, and nothing orders one emission after the other.
///
/// Both waits are bounded by the hydrate: whatever the cache holds when
/// the pass settles is what gets rendered, including a count of zero. A
/// spinner nothing can resolve is worse than a number that looks odd.
///
/// ## The current user's role (#270)
///
/// `getCurrentUserMember` resolves *who we are* once; the role itself is
/// read off the roster on every emission. That is one query rather than
/// one per change, and it keeps the displayed role reactive — a role
/// changed on the server reaches this screen through the same rows the
/// count does: from a change made on this device, cached from the server's
/// answer (#480, #122), or from another device's with the next hydrate.
///
/// A failure to resolve identity is not a failure of the screen: the role
/// line is omitted and everything else renders. Losing the answer to "what
/// am I here" is much less than losing the household.
///
/// ## A household whose id changes (#306)
///
/// A household created offline is shown under its local id until the
/// server confirms it, and the reconcile moves it onto the server's id and
/// deletes the local row. To this screen that is indistinguishable from a
/// removal, which is the one thing it must not report it as.
///
/// So on every cache emission the bloc first asks the repository whether
/// its id was reconciled away, and if so moves to the new one: the
/// household is picked out by the new id, and the roster is re-read under
/// it. The roster already on screen stays until the new read answers,
/// since it names the same people, and anything the old roster still
/// reports after the move is dropped. A bloc built on the local id after
/// the reconcile starts from the new id.
///
/// Redirecting the route instead would give the right URL, which matters
/// once web routes are addressable (#321). Until then this keeps the
/// correction inside the one screen that holds the id.
class HouseholdDetailBloc
    extends Bloc<HouseholdDetailEvent, HouseholdDetailState> {
  HouseholdDetailBloc({
    required String householdId,
    required HouseholdRepository repository,
    Stream<Hydration>? hydration,
    this._onRetry,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.household.detail'),
       super(const HouseholdDetailLoading()) {
    on<HouseholdDetailHouseholdsUpdated>(_onHouseholdsUpdated);
    on<HouseholdDetailMembersUpdated>(_onMembersUpdated);
    on<HouseholdDetailIdentityResolved>(_onIdentityResolved);
    on<HouseholdDetailReadFailed>(_onReadFailed);
    on<HouseholdDetailReadEnded>(_onReadEnded);
    on<HouseholdDetailHydrationUpdated>(_onHydrationUpdated);
    on<HouseholdDetailHydrationEnded>(_onHydrationEnded);
    on<HouseholdDetailRetryRequested>(_onRetryRequested);

    _repository = repository;
    _householdId = repository.reconciledHouseholdId(householdId) ?? householdId;

    _households = repository.watchHouseholds().listen(
      (households) => add(HouseholdDetailHouseholdsUpdated(households)),
      onError: (Object error, StackTrace stackTrace) {
        _logger.warn(
          'Household read failed',
          error: error,
          stackTrace: stackTrace,
        );
        add(const HouseholdDetailReadFailed(HouseholdDetailSource.household));
      },
      onDone: () =>
          add(const HouseholdDetailReadEnded(HouseholdDetailSource.household)),
    );

    _members = _watchMembers(_householdId);

    _hasHydrationSource = hydration != null;
    _hydrationUpdates = hydration?.listen(
      (reading) => add(HouseholdDetailHydrationUpdated(reading)),
      onError: (Object error, StackTrace stackTrace) => _logger.warn(
        'Household hydration status stream failed',
        error: error,
        stackTrace: stackTrace,
      ),
      onDone: () => add(const HouseholdDetailHydrationEnded()),
    );

    unawaited(_resolveIdentity());
  }

  final BgeLogger _logger;

  /// Runs one hydrate pass, or null where this composition has none
  /// (#300). Invoked from the bloc rather than from the button for the list
  /// bloc's reason: only the handler that started a pass knows the user asked
  /// for it.
  final Future<void> Function()? _onRetry;

  late final HouseholdRepository _repository;

  /// The id this screen reads, which a reconcile can move (#306) — see
  /// [_followReconcile].
  late String _householdId;

  late final StreamSubscription<List<Household>> _households;
  late StreamSubscription<List<HouseholdMember>> _members;
  StreamSubscription<Hydration>? _hydrationUpdates;

  /// Null until the household stream has answered at all, which is not the
  /// same as it having answered with nothing — hence the separate flag.
  Household? _household;
  bool _householdAnswered = false;

  /// Whether this household has ever been in an emission.
  ///
  /// Separates the two ways it can be absent, which want different answers:
  /// never seen is a cache that may still be filling, while seen-and-gone is
  /// a real removal — tombstoned, or membership revoked — and waiting on the
  /// hydrate to speak would be waiting for it to come back.
  bool _householdEverSeen = false;

  /// Null until the roster has answered.
  List<HouseholdMember>? _members0;

  /// Per-stream, never shared. The two streams fail and recover
  /// independently, and one flag between them would let an emission on
  /// either clear the other's failure — leaving a household with no roster
  /// on a loading state nothing resolves.
  bool _householdFailed = false;
  bool _membersFailed = false;

  /// Per-stream, for the same reason. A closed stream is the only thing
  /// that makes waiting for it pointless.
  bool _householdDone = false;
  bool _membersDone = false;
  bool _hydrationDone = false;

  /// Whether a hydration stream was supplied at all, and whether it has
  /// said anything yet.
  ///
  /// The two are not the same, and conflating them is a race: this bloc
  /// subscribes to `watchHouseholds()` **before** the hydration stream, and
  /// both deliver asynchronously. `HouseholdHydrationStatus.watch()` replays
  /// its current value from `onListen`, so in practice it arrives first —
  /// but if the cache answers "absent" before that replay is processed,
  /// the hydration state is still its `idle` default, `idle` reads as settled,
  /// and the screen reports not-found on its way to the content. Waiting on
  /// the first word costs a bool and does not rest on delivery order.
  bool _hasHydrationSource = false;
  bool _hydrationSeen = false;

  /// The current user's id, once known. [_identityResolved] separates "not
  /// yet asked" from "asked at least once", and gates only the first paint
  /// — a later re-ask must not put a rendered screen back on a spinner.
  String? _currentUserId;
  bool _identityResolved = false;
  bool _identityInFlight = false;
  bool _identityRetryWanted = false;

  /// What the hydrate last reported. The default is also what an absent
  /// hydrate means: idle, nothing confirmed, nothing failed.
  ///
  /// The status keeps the history, not this bloc (#453), and the list
  /// reads the same reading for the same rule. The detail half of it: an
  /// absence is *unknown* only while nothing has confirmed it. Once a pass
  /// has landed `refreshed` without producing this household, the absence
  /// is an answer, and a later pass re-checking it must not put the
  /// not-found page back on a spinner. #300 makes those re-checks routine,
  /// so this screen is often opened while one runs, and a bloc that
  /// remembered only the readings it saw would treat that pass as the
  /// first.
  Hydration _hydration = const Hydration();

  /// Whether a pass **this screen asked for** is still running (#300).
  bool _retrying = false;

  /// Resolves who the current user is, so their row can be found in the
  /// roster.
  ///
  /// `getCurrentUserMember` reads the **local cache**, which is why this
  /// cannot be a single shot at construction. On the deep-link path this
  /// bloc is built for, the cache is cold when the screen opens: there is
  /// no member row yet, the answer is null, and
  /// latching that null would leave "Your role" missing for the life of
  /// the screen even after the hydrate lands our own row. So it is asked
  /// again when the roster arrives and we are still unidentified.
  ///
  /// Bounded three ways: only while [_currentUserId] is null, only on a
  /// roster emission that could contain us, and never twice at once. In
  /// practice that is one extra query on a cold start and none afterwards.
  ///
  /// Swallows everything: a disposed repository throws a `StateError` here
  /// during the teardown window, and the streams are what report that the
  /// screen is over.
  Future<void> _resolveIdentity() async {
    if (_identityInFlight) {
      // Dropping this outright loses the answer. The open query was issued
      // against an older cache than the roster that just arrived, so it can
      // legitimately come back null while our row is already written — and
      // the roster is stable once hydration lands, so nothing would ask
      // again. Remember the request instead of discarding it.
      _identityRetryWanted = true;
      return;
    }
    _identityInFlight = true;
    final householdId = _householdId;
    String? userId;
    try {
      userId = (await _repository.getCurrentUserMember(householdId))?.userId;
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Could not resolve the current user for this household',
        error: error,
        stackTrace: stackTrace,
      );
    }
    _identityInFlight = false;
    if (isClosed) return;
    add(HouseholdDetailIdentityResolved(userId, householdId: householdId));

    // Only when this attempt came up empty: an answer ends the question,
    // and each dropped request is honoured once, so this cannot spin.
    final retry = _identityRetryWanted;
    _identityRetryWanted = false;
    if (userId == null && retry) unawaited(_resolveIdentity());
  }

  StreamSubscription<List<HouseholdMember>> _watchMembers(String householdId) =>
      _repository
          .watchMembers(householdId)
          .listen(
            (members) => add(
              HouseholdDetailMembersUpdated(members, householdId: householdId),
            ),
            onError: (Object error, StackTrace stackTrace) {
              _logger.warn(
                'Household member read failed',
                error: error,
                stackTrace: stackTrace,
              );
              add(
                HouseholdDetailReadFailed(
                  HouseholdDetailSource.members,
                  householdId: householdId,
                ),
              );
            },
            onDone: () => add(
              HouseholdDetailReadEnded(
                HouseholdDetailSource.members,
                householdId: householdId,
              ),
            ),
          );

  /// Moves this screen onto the id a reconcile moved its household to, if
  /// one has (#306).
  ///
  /// Asked on every cache emission rather than once, because the reconcile
  /// can land at any point in the screen's life, and both of its streams
  /// emit when it does: the household list loses the local row and gains
  /// the server's, and the old roster empties. Whichever arrives first
  /// makes the move, since the repository reads the moves before delivering
  /// either, in whichever tab the reconcile ran (#442). A roster failure or
  /// end asks too, since it may be the first thing handled after the move,
  /// and it is judged against the id the screen should be on.
  ///
  /// Moving on a roster emission leaves the household as last picked, under
  /// the local id, until the household list answers; that emission is
  /// already on its way, since the reconcile wrote the rows it reads.
  void _followReconcile() {
    final movedTo = _repository.reconciledHouseholdId(_householdId);
    if (movedTo == null) return;
    _householdId = movedTo;
    unawaited(_members.cancel());
    _members = _watchMembers(movedTo);
    // A new stream, open until it says otherwise. The old one's end, if it
    // had ended, says nothing about it, and an end still on its way from
    // the old one is stale by its id.
    _membersDone = false;
    // Not knowing which member row is ours was an answer about the id the
    // reconcile moved the rows off, as when a screen is built on the old id
    // before its repository has read the move (#442). Ask about this one —
    // before the role is first painted, or, on a rendered screen, without
    // putting it back on a spinner.
    if (_currentUserId == null) {
      if (state is! HouseholdDetailReady) _identityResolved = false;
      unawaited(_resolveIdentity());
    }
  }

  /// Whether a roster or identity event was read for an id this screen has
  /// moved off (#306): queued before the move, and saying nothing about the
  /// household now on screen.
  bool _isStale(String? householdId) =>
      householdId != null && householdId != _householdId;

  /// This screen's household in [households]: the row under the id it
  /// reads, or else a row a reconcile moved onto that id.
  ///
  /// The second is the local row the move deleted, still in an emission
  /// read before the move committed, while the move itself is already
  /// known (#442). It is this household as it stood just before, so it is
  /// shown rather than reported missing, and the reconcile's write brings
  /// the server's row on the next emission.
  Household? _pick(List<Household> households) =>
      households.where((h) => h.id == _householdId).firstOrNull ??
      households
          .where((h) => _repository.reconciledHouseholdId(h.id) == _householdId)
          .firstOrNull;

  void _onHouseholdsUpdated(
    HouseholdDetailHouseholdsUpdated event,
    Emitter<HouseholdDetailState> emit,
  ) {
    _followReconcile();
    final household = _pick(event.households);
    // An emission is proof THIS stream recovered — the one thing that
    // clears its failure, and it says nothing about the other one.
    _householdFailed = false;
    _householdAnswered = true;
    _household = household;
    if (household != null) _householdEverSeen = true;
    _emitDerived(emit);
  }

  void _onMembersUpdated(
    HouseholdDetailMembersUpdated event,
    Emitter<HouseholdDetailState> emit,
  ) {
    _followReconcile();
    // A roster read for an id this screen has moved off: the old rows
    // emptying as the reconcile moved them, which says nothing about who
    // is in the household. The move itself may have changed what to show.
    if (_isStale(event.householdId)) return _emitDerived(emit);
    _membersFailed = false;
    _members0 = event.members;
    // The roster just changed, and if we still do not know which row is
    // ours it is now worth asking again — see [_resolveIdentity]. An empty
    // roster cannot contain us, so it is not worth a query.
    if (_currentUserId == null && event.members.isNotEmpty) {
      unawaited(_resolveIdentity());
    }
    _emitDerived(emit);
  }

  void _onIdentityResolved(
    HouseholdDetailIdentityResolved event,
    Emitter<HouseholdDetailState> emit,
  ) {
    // No row of ours under the id the screen left: the reconcile moved it,
    // and the move asked again about the new id. An answer naming us holds
    // for either id, since who we are does not depend on which was asked.
    if (event.userId == null && _isStale(event.householdId)) return;
    _identityResolved = true;
    // A later null is "still could not tell", not "we are nobody" — it
    // must not erase an id an earlier pass established.
    _currentUserId ??= event.userId;
    _emitDerived(emit);
  }

  void _onReadFailed(
    HouseholdDetailReadFailed event,
    Emitter<HouseholdDetailState> emit,
  ) {
    switch (event.source) {
      case HouseholdDetailSource.household:
        _householdFailed = true;
      case HouseholdDetailSource.members:
        _followReconcile();
        if (_isStale(event.householdId)) return;
        _membersFailed = true;
    }
    _emitDerived(emit);
  }

  void _onReadEnded(
    HouseholdDetailReadEnded event,
    Emitter<HouseholdDetailState> emit,
  ) {
    switch (event.source) {
      case HouseholdDetailSource.household:
        _householdDone = true;
      case HouseholdDetailSource.members:
        _followReconcile();
        if (_isStale(event.householdId)) return;
        _membersDone = true;
    }
    // Whatever is already on screen stays — the route is being popped
    // around us. What must not survive is a spinner: _emitDerived turns
    // "still waiting" into an error once the stream being waited on has
    // closed.
    _emitDerived(emit);
  }

  void _onHydrationEnded(
    HouseholdDetailHydrationEnded event,
    Emitter<HouseholdDetailState> emit,
  ) {
    _hydrationDone = true;
    _emitDerived(emit);
  }

  void _onHydrationUpdated(
    HouseholdDetailHydrationUpdated event,
    Emitter<HouseholdDetailState> emit,
  ) {
    _hydrationSeen = true;
    _hydration = event.hydration;
    _emitDerived(emit);
  }

  Future<void> _onRetryRequested(
    HouseholdDetailRetryRequested event,
    Emitter<HouseholdDetailState> emit,
  ) async {
    final retry = _onRetry;
    // `HydratePass` single-flights (#302), so a second call would join the
    // drain in flight rather than duplicate it — but the button should not
    // queue passes either.
    if (retry == null || _retrying) return;

    _retrying = true;
    _emitDerived(emit);

    try {
      await retry();
    } on Object catch (error, stackTrace) {
      // Unreachable by contract; caught because the cost of being wrong is
      // a "refreshing" the user cannot clear.
      _logger.warn(
        'Household refresh escaped its own error handling',
        error: error,
        stackTrace: stackTrace,
      );
    }

    _retrying = false;
    if (!isClosed) _emitDerived(emit);
  }

  /// True while a first answer could still arrive from the server. A
  /// closed status stream can never leave `running`, so it does not count
  /// as still filling.
  bool get _filling =>
      _hydration.state == HydrationState.running && !_hydrationDone;

  /// True while the cache could still gain rows — either a pass is running,
  /// or a hydration stream exists and has not yet said what it is doing.
  ///
  /// Bounded at both ends: an absent stream is settled immediately (a
  /// container with no household client, #125), and a stream that closes
  /// without ever speaking is settled by [_hydrationDone]. Neither can hold
  /// the screen on a spinner.
  bool get _mightStillFill =>
      _filling || (_hasHydrationSource && !_hydrationSeen && !_hydrationDone);

  /// The last pass to finish, not the current state: a pass starting leaves
  /// the rows exactly as stale as the failure left them, so only one that
  /// lands clears the banner (#453). The not-found page carries it too, so
  /// its banner and retry hold the same way.
  bool get _refreshFailed => _hydration.lastPassFailed;

  void _emitDerived(Emitter<HouseholdDetailState> emit) {
    // Holds against everything except fresh rows on the stream that
    // failed: a hydrate result is an annotation, not data, and an
    // emission on the *other* stream is not evidence about this one.
    if (_householdFailed || _membersFailed) {
      return emit(
        HouseholdDetailError(
          refreshing: _retrying,
          recoverable: !_closedOwingAnswer,
        ),
      );
    }

    // Every wait below is "loading until the stream answers, and an error
    // once that stream has closed without answering" — a spinner nothing
    // can resolve is the one outcome worse than saying the read failed.
    if (!_householdAnswered) return emit(_waitingOn(_householdDone));

    final household = _household;
    if (household == null) {
      // Absent and still filling is unknown, not missing.
      //
      // Which "still filling" applies depends on whether this household was
      // ever here. On a first read the status stream may not have spoken
      // yet, and its `idle` default reads as settled — so wait for its
      // first word. Once the household has been shown, the cache was warm
      // and its disappearance is a removal; only a pass actually running
      // justifies waiting on that.
      //
      // On that first read, an absence a completed pass has already
      // confirmed is an answer rather than a gap (#300): re-checking it must
      // not return a rendered not-found page to a spinner, and #300 makes those
      // re-checks routine. The seen-then-gone branch keeps waiting on any
      // running pass regardless — that pass may be rewriting the very rows this
      // screen is reading.
      final couldStillArrive = _householdEverSeen
          ? _filling
          : _mightStillFill && !_hydration.everRefreshed;
      if (couldStillArrive) return emit(const HouseholdDetailLoading());
      return emit(
        HouseholdDetailNotFound(
          refreshFailed: _refreshFailed,
          refreshing: _retrying,
        ),
      );
    }

    // The count is load-bearing content, so it waits for a real answer
    // rather than showing zero. Identity waits with it: the role is part
    // of the same first paint, and it is one local query — hence no
    // done-flag of its own.
    final members = _members0;
    if (members == null) return emit(_waitingOn(_membersDone));

    // An EMPTY roster under a visible household is a contradiction, not a
    // fact: the membership gate only shows a household we hold a member
    // row for, so a household on screen always has at least us in it. The
    // hydrator makes the contradiction reachable. The household and its
    // roster land in one transaction but arrive on two streams, so the
    // household can be here while the roster stream still holds the
    // `const []` it emitted before the write, and rendering "No members"
    // there states something false.
    //
    // Held only while a pass could still deliver it, the same bound the
    // absent-household branch uses. An empty roster nothing is going to
    // fill gets rendered rather than spun on.
    if (members.isEmpty && _mightStillFill) {
      return emit(const HouseholdDetailLoading());
    }

    if (!_identityResolved) return emit(const HouseholdDetailLoading());

    emit(
      HouseholdDetailReady(
        household: household,
        members: _ordered(members),
        currentUserId: _currentUserId,
        refreshFailed: _refreshFailed,
        refreshing: _retrying,
      ),
    );
  }

  /// Loading while the answer can still arrive; an error once the stream
  /// that owed it has closed, which no refresh can clear.
  HouseholdDetailState _waitingOn(bool sourceDone) => sourceDone
      ? HouseholdDetailError(refreshing: _retrying, recoverable: false)
      : const HouseholdDetailLoading();

  /// Whether a stream has closed while it still owed the page an answer:
  /// with its failure standing, or before it answered at all. Only a new
  /// emission clears a failure, and a closed stream emits nothing more.
  bool get _closedOwingAnswer =>
      (_householdDone && (_householdFailed || !_householdAnswered)) ||
      (_membersDone && (_membersFailed || _members0 == null));

  /// The roster in the order the screen lists it (#304): by role, in
  /// [HouseholdRole]'s order with no role last; then by name, ignoring
  /// case, with the nameless after the named; then by user id, so the
  /// order never depends on how the cache returned the rows. The user's
  /// own row takes its place like any other.
  static List<HouseholdMember> _ordered(List<HouseholdMember> members) {
    int rank(HouseholdRole? role) => role?.index ?? HouseholdRole.values.length;

    return [...members]..sort((a, b) {
      final byRole = rank(a.role).compareTo(rank(b.role));
      if (byRole != 0) return byRole;
      final byName = switch ((a.name?.toLowerCase(), b.name?.toLowerCase())) {
        (final x?, final y?) => x.compareTo(y),
        (null, null) => 0,
        (null, _) => 1,
        (_, null) => -1,
      };
      return byName != 0 ? byName : a.userId.compareTo(b.userId);
    });
  }

  @override
  Future<void> close() async {
    await _households.cancel();
    await _members.cancel();
    await _hydrationUpdates?.cancel();
    return super.close();
  }
}
