import 'package:bloc_concurrency/bloc_concurrency.dart';
import 'package:events/src/bloc/event_invites_event.dart';
import 'package:events/src/bloc/event_invites_state.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:invites/invites.dart' show InviteAnswerResult, InvitePages;
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

/// Whether the viewer [viewerUserId] sent [invite]. Their own invite is
/// withdrawn and anyone else's revoked: the server refuses a revoke of an
/// invite you sent with 403 (#1119). Nobody's own when the viewer is
/// unknown.
bool ownInvite(PartyInvite invite, String? viewerUserId) =>
    invite.inviter.id == viewerUserId;

/// Drives an event's invites on its detail screen (#1119): sending one,
/// the list of open ones, and revoking another person's or withdrawing the
/// viewer's own.
///
/// Every request goes straight to the server; nothing is cached or queued.
///
/// ## Who sees the list
///
/// Only the host, a co-host, and an owner or admin of the event's household
/// may list the invites, and `listable` says whether the viewer is one
/// (`canListEventInvites`). For anyone else the bloc is
/// [EventInvitesHidden]: it never sends the read the server would refuse,
/// and ignores a load or a More. Their sends still go, and report through
/// the state's outcome as everyone's do. `listable` and the viewer are
/// fixed for the bloc's life: a screen that learns them anew builds a new
/// bloc, and can hand it the old one's `outcome` to show until a write of
/// its own replaces it.
///
/// ## The list
///
/// The server's default: the invites still open and those that expired
/// unanswered, newest first. The rows and their pages follow [InvitePages],
/// and a revoke or withdraw settles against the rows on screen when it
/// ends, as the sent invites' withdraw does (see `SentInvitesBloc`). The
/// row the server answers with is Revoked or Withdrawn, so it leaves the
/// list, as the server's next read would leave it out. Every failed read
/// is [EventInvitesFailed], a refusal included. One refused with 403 says
/// so, as `forbidden`: the viewer's role may have gone since the event was
/// read, and only a read of the event can take the list away. A More
/// refused with 403 does the same, dropping the rows shown: they are no
/// longer the viewer's to see. Any other failed More leaves them, for More
/// to be tried again.
///
/// A send that lands reads the list again, and so does one refused with
/// 409: the person is already coming or already invited, and an invite
/// someone else sent since the list was read would then show. A send that
/// fails reads nothing: a read while the server can't be reached would
/// trade the rows on screen for a failure.
///
/// A send the screen drops before it goes out ([EventInviteSendDropped])
/// reports as refused, with no error, and reaches no server. So does one
/// whose role, once the session is confirmed, is no longer among those the
/// send's `offered` names: a sync can cancel the event, or narrow the
/// roles, while the check is out, and the server would still seat whoever
/// accepted an invite to a cancelled event.
///
/// A revoke or a withdraw the screen drops ([EventInviteEndDropped]),
/// because the list, or only its row, went while its dialog was open,
/// reports as refused too, with no error, and reaches no server.
///
/// ## Whose session
///
/// On web every tab shares one session cookie, and a sign-in in another tab
/// moves it to another user under this screen (#432). So `confirmSession`
/// is asked before each send, revoke and withdraw goes out, as the event's
/// own writes ask it (`EventActionsBloc`). A no, or a throw, fails the
/// write with no error, and reads nothing again, not even where a read was
/// running as it ended: nothing reached the server. A null
/// `confirmSession`, as on native, is always yes.
///
/// ## Revoke and withdraw
///
/// A row offers one or the other, by [ownInvite]. One asked for on the
/// wrong row is ignored rather than sent to be refused, as is either on a
/// row that is no longer open, and both while the viewer is unknown, since
/// whose row it is can't then be told. A withdraw tells the server the
/// row's own context, which its answer leaves out.
///
/// A refusal that says the row is out of date reads the list again: the
/// invite is no longer outstanding (409, or 410) or is gone (404), or the
/// viewer may no longer revoke (403). That read is refused too where the
/// viewer may no longer list the invites, and says so as above.
///
/// ## One at a time
///
/// A send while one is on its way is dropped, so a double tap sends once.
/// Revokes queue and run one after another, as do withdraws. [writing] says
/// whether any of them is out.
class EventInvitesBloc extends Bloc<EventInvitesEvent, EventInvitesState> {
  EventInvitesBloc({
    required this._eventId,
    required this._remote,
    required this._invites,
    required this._listable,
    required this._viewerUserId,
    this._confirmSession,
    EventInviteOutcome? outcome,
    int pageSize = EventInviteRemoteDataSource.defaultPageSize,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.events.invites'),
       _outcome = outcome,
       super(
         _listable
             ? EventInvitesLoading(outcome: outcome)
             : EventInvitesHidden(outcome: outcome),
       ) {
    _pages = InvitePages<PartyInvite>(
      fetch: (page, limit) =>
          _remote.fetchEventInvites(_eventId, page: page, limit: limit),
      idOf: (invite) => invite.id,
      pageSize: pageSize,
      logger: _logger,
    );
    on<EventInvitesLoadRequested>((_, emit) => _load(emit));
    on<EventInvitesMoreRequested>(_onMoreRequested);
    on<EventInviteSendRequested>(_onSendRequested, transformer: droppable());
    on<EventInviteSendDropped>(_onSendDropped);
    on<EventInviteEndDropped>(_onEndDropped);
    on<EventInviteRevokeRequested>(
      _onRevokeRequested,
      transformer: sequential(),
    );
    on<EventInviteWithdrawRequested>(
      _onWithdrawRequested,
      transformer: sequential(),
    );
    on<EventInvitesOutcomeDismissed>(_onOutcomeDismissed);
  }

  final String _eventId;
  final EventInviteRemoteDataSource _remote;
  final PartyInviteRemoteDataSource _invites;
  final bool _listable;
  final String? _viewerUserId;
  final Future<bool> Function()? _confirmSession;
  final BgeLogger _logger;

  late final InvitePages<PartyInvite> _pages;

  /// Whether the last read of the list failed, so the list shows as
  /// [EventInvitesFailed] until the next read starts.
  bool _readFailed = false;

  /// Whether that failure was a 403, so the list shows as forbidden.
  bool _readForbidden = false;

  /// Whether a send is on its way.
  bool _sending = false;

  /// Ids of the rows with a revoke or withdraw in flight.
  final Set<String> _busy = {};

  /// What the last write answered, until dismissed or replaced.
  EventInviteOutcome? _outcome;

  /// Whether a send, a revoke or a withdraw is out. Each one's end emits,
  /// so a listener can wait for this to turn false.
  bool get writing => _sending || _busy.isNotEmpty;

  Future<void> _load(Emitter<EventInvitesState> emit) async {
    if (!_listable) return;
    if (_pages.rows == null) {
      _readFailed = false;
      _emit(emit);
    }
    try {
      if (!await _pages.load()) return;
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Event invites read failed',
        error: error,
        stackTrace: stackTrace,
      );
      _readFailed = true;
      _readForbidden =
          error is InviteRefusedException && error.statusCode == 403;
      _emit(emit);
      return;
    }
    _emit(emit);
    if (_pages.moreWaiting && !isClosed) add(const EventInvitesMoreRequested());
  }

  Future<void> _onMoreRequested(
    EventInvitesMoreRequested event,
    Emitter<EventInvitesState> emit,
  ) async {
    if (!_listable) return;
    final error = await _pages.more(() => _emit(emit));
    if (error is InviteRefusedException && error.statusCode == 403) {
      // As a read refused with 403: the list is no longer theirs to see.
      _pages.clear();
      _readFailed = true;
      _readForbidden = true;
      _emit(emit);
    }
  }

  Future<void> _onSendRequested(
    EventInviteSendRequested event,
    Emitter<EventInvitesState> emit,
  ) async {
    _sending = true;
    _outcome = null;
    _emit(emit);

    final outcome = await _send(event);

    _sending = false;
    _outcome = outcome;
    _emit(emit);

    final error = outcome.error;
    final alreadyThere =
        error is InviteRefusedException && error.statusCode == 409;
    if (_listable &&
        (outcome.result == InviteAnswerResult.done || alreadyThere) &&
        !isClosed) {
      add(const EventInvitesLoadRequested());
    }
  }

  /// Sends [event]'s invite once the session is confirmed as the viewer's,
  /// and its role is still one they may offer, and answers how it ended.
  Future<EventInviteOutcome> _send(EventInviteSendRequested event) async {
    const write = EventInviteWrite.send;
    if (!await _confirmed(write)) {
      return EventInviteOutcome(
        write: write,
        result: InviteAnswerResult.failed,
        name: event.name,
      );
    }
    final offered = event.offered?.call();
    if (offered != null && !offered.contains(event.draft.role)) {
      _logger.info('Event invite send dropped: the role is no longer offered');
      return EventInviteOutcome(
        write: write,
        result: InviteAnswerResult.refused,
        name: event.name,
        lostRole: offered.isEmpty ? null : event.draft.role,
      );
    }
    final (_, result, error) = await _attempt(
      write,
      () => _remote.send(_eventId, event.draft),
    );
    return EventInviteOutcome(
      write: write,
      result: result,
      name: event.name,
      error: error,
    );
  }

  void _onSendDropped(
    EventInviteSendDropped event,
    Emitter<EventInvitesState> emit,
  ) {
    if (_sending) return;
    _outcome = EventInviteOutcome(
      write: EventInviteWrite.send,
      result: InviteAnswerResult.refused,
      name: event.name,
      lostRole: event.role,
    );
    _emit(emit);
  }

  void _onEndDropped(
    EventInviteEndDropped event,
    Emitter<EventInvitesState> emit,
  ) {
    _outcome = EventInviteOutcome(
      write: event.write,
      result: InviteAnswerResult.refused,
      name: event.name,
      rowGone: event.rowGone,
    );
    _emit(emit);
  }

  Future<void> _onRevokeRequested(
    EventInviteRevokeRequested event,
    Emitter<EventInvitesState> emit,
  ) async {
    final row = _actionable(event.inviteId);
    if (row == null || ownInvite(row, _viewerUserId)) return;
    await _settleWrite(
      EventInviteWrite.revoke,
      row,
      () => _remote.revoke(_eventId, row.id),
      emit,
    );
  }

  Future<void> _onWithdrawRequested(
    EventInviteWithdrawRequested event,
    Emitter<EventInvitesState> emit,
  ) async {
    final row = _actionable(event.inviteId);
    if (row == null || !ownInvite(row, _viewerUserId)) return;
    await _settleWrite(
      EventInviteWrite.withdraw,
      row,
      () => _invites.withdraw(row.id, context: row.context),
      emit,
    );
  }

  /// The row [id] when a revoke or withdraw may act on it: it is on screen,
  /// still open, has nothing in flight, and the viewer is known.
  PartyInvite? _actionable(String id) {
    if (_viewerUserId == null || _busy.contains(id)) return null;
    final row = _pages.rows?.where((invite) => invite.id == id).firstOrNull;
    if (row == null || !row.status.isOutstanding) return null;
    return row;
  }

  /// Sends [request], the [write] on [row], and settles its answer against
  /// the rows on screen.
  Future<void> _settleWrite(
    EventInviteWrite write,
    PartyInvite row,
    Future<PartyInvite> Function() request,
    Emitter<EventInvitesState> emit,
  ) async {
    final id = row.id;
    _busy.add(id);
    _outcome = null;
    _emit(emit);
    final mark = _pages.actionMark;

    if (!await _confirmed(write)) {
      // Nothing reached the server, so the rows stand and nothing is read
      // again: a read running now answers for the list as it still is.
      _busy.remove(id);
      _outcome = EventInviteOutcome(
        write: write,
        result: InviteAnswerResult.failed,
        name: row.inviteeLabel,
      );
      _emit(emit);
      return;
    }

    final (after, result, error) = await _attempt(write, request);

    _busy.remove(id);
    final readAgain = _pages.settle(id, after, mark, admits: _listed);
    _outcome = EventInviteOutcome(
      write: write,
      result: result,
      name: row.inviteeLabel,
      error: error,
    );
    _emit(emit);

    final outOfDate =
        error is InviteRefusedException &&
        const {403, 404, 409, 410}.contains(error.statusCode);
    if ((readAgain || outOfDate) && !isClosed) {
      add(const EventInvitesLoadRequested());
    }
  }

  /// Sends [request], the [write], whose session is already confirmed.
  /// Answers with the invite as the server left it, how the write ended,
  /// and what it failed with. Never throws.
  Future<(PartyInvite?, InviteAnswerResult, Object?)> _attempt(
    EventInviteWrite write,
    Future<PartyInvite> Function() request,
  ) async {
    try {
      final answer = await request();
      return (answer, InviteAnswerResult.done, null);
    } on InviteRefusedException catch (error) {
      _logger.info('Event invite ${write.name} refused', error: error);
      return (null, InviteAnswerResult.refused, error);
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Event invite ${write.name} failed',
        error: error,
        stackTrace: stackTrace,
      );
      return (null, InviteAnswerResult.failed, error);
    }
  }

  /// Whether the session is still the viewer's: `confirmSession` said yes,
  /// or there is none to ask. A no is logged, as is a throw.
  Future<bool> _confirmed(EventInviteWrite write) async {
    final confirm = _confirmSession;
    if (confirm == null) return true;

    final bool confirmed;
    try {
      confirmed = await confirm();
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Event invite ${write.name} not sent: the session could not be '
        'checked',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
    if (!confirmed) {
      _logger.info(
        'Event invite ${write.name} not sent: the session could not be '
        "confirmed as the viewer's",
      );
    }
    return confirmed;
  }

  /// Whether the server's list, open and expired invites, holds [invite].
  static bool _listed(PartyInvite invite) =>
      invite.status.isOutstanding ||
      invite.status == HouseholdInviteStatus.expired;

  void _onOutcomeDismissed(
    EventInvitesOutcomeDismissed event,
    Emitter<EventInvitesState> emit,
  ) {
    if (_outcome == null) return;
    _outcome = null;
    _emit(emit);
  }

  /// Shows the list as it stands, with the send and the last outcome.
  void _emit(Emitter<EventInvitesState> emit) {
    if (!_listable) {
      emit(EventInvitesHidden(sending: _sending, outcome: _outcome));
      return;
    }
    final rows = _pages.rows;
    if (rows == null) {
      emit(
        _readFailed
            ? EventInvitesFailed(
                forbidden: _readForbidden,
                sending: _sending,
                outcome: _outcome,
              )
            : EventInvitesLoading(sending: _sending, outcome: _outcome),
      );
      return;
    }
    emit(
      EventInvitesReady(
        invites: rows,
        hasMore: _pages.hasMore,
        loadingMore: _pages.loadingMore,
        busy: {..._busy},
        sending: _sending,
        outcome: _outcome,
      ),
    );
  }
}
