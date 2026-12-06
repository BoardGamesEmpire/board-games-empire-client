import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:invites/src/bloc/invite_inbox_event.dart';
import 'package:invites/src/bloc/invite_inbox_state.dart';
import 'package:invites/src/bloc/invite_pages.dart';
import 'package:invites/src/invite_answer.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

/// Drives the invite inbox (#455, #454, #511): the pending invites sent to
/// the user, to a household or to an event, and accepting or declining
/// them. The server leaves out a household invite awaiting approval until
/// it is approved.
///
/// Nothing is cached; the inbox is read when the screen opens. The rows and
/// their pages follow [InvitePages], and an answer settles against the rows
/// on screen when it ends, as the household invite list's actions do (see
/// `HouseholdInviteListBloc`).
///
/// An invite of a kind this app doesn't know can be declined but not
/// accepted ([inviteAnswersFor]): an accept on it is ignored.
///
/// After an accept, `onAccepted` brings what was joined onto the device. It
/// is not awaited: the inbox has its answer, and that pass reports through
/// its own status.
class InviteInboxBloc extends Bloc<InviteInboxEvent, InviteInboxState> {
  InviteInboxBloc({
    required this._remote,
    this._onAccepted,
    this._pageSize = PartyInviteRemoteDataSource.defaultPageSize,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.invites.inbox'),
       super(const InviteInboxLoading()) {
    _pages = InvitePages<PartyInvite>(
      fetch: (page, limit) => _remote.fetchInbox(page: page, limit: limit),
      idOf: (invite) => invite.id,
      pageSize: _pageSize,
      logger: _logger,
    );
    on<InviteInboxLoadRequested>((_, emit) => _load(emit));
    on<InviteInboxMoreRequested>(_onMoreRequested);
    on<InviteInboxAnswerRequested>(_onAnswerRequested);
    on<InviteInboxOutcomeDismissed>(_onOutcomeDismissed);
  }

  final PartyInviteRemoteDataSource _remote;
  final Future<void> Function(InviteAcceptance accepted)? _onAccepted;
  final int _pageSize;
  final BgeLogger _logger;

  late final InvitePages<PartyInvite> _pages;
  final Set<String> _busy = {};
  InviteInboxOutcome? _outcome;

  Future<void> _load(Emitter<InviteInboxState> emit) async {
    if (_pages.rows == null) emit(const InviteInboxLoading());
    try {
      if (!await _pages.load()) return;
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Invite inbox read failed',
        error: error,
        stackTrace: stackTrace,
      );
      emit(const InviteInboxFailed());
      return;
    }
    _emitReady(emit);
    if (_pages.moreWaiting && !isClosed) add(const InviteInboxMoreRequested());
  }

  Future<void> _onMoreRequested(
    InviteInboxMoreRequested event,
    Emitter<InviteInboxState> emit,
  ) => _pages.more(() => _emitReady(emit));

  Future<void> _onAnswerRequested(
    InviteInboxAnswerRequested event,
    Emitter<InviteInboxState> emit,
  ) async {
    final id = event.inviteId;
    final row = _pages.rows?.where((invite) => invite.id == id).firstOrNull;
    if (row == null || _busy.contains(id)) return;
    if (!inviteAnswersFor(row.context).contains(event.action)) return;

    _busy.add(id);
    _outcome = null;
    _emitReady(emit);
    final more = _pages.moreMark;

    InviteAcceptance? accepted;
    InviteAnswerResult result;
    Object? failure;
    try {
      switch (event.action) {
        case InviteAnswer.accept:
          accepted = await _remote.accept(id);
        case InviteAnswer.decline:
          await _remote.decline(id, context: row.context);
      }
      result = InviteAnswerResult.done;
    } on InviteRefusedException catch (error) {
      result = InviteAnswerResult.refused;
      failure = error;
    } on Object catch (error, stackTrace) {
      _logger.warn(
        'Invite ${event.action.name} failed',
        error: error,
        stackTrace: stackTrace,
      );
      result = InviteAnswerResult.failed;
      failure = error;
    }

    _busy.remove(id);
    // An answered invite leaves the inbox whatever its new status: the
    // inbox lists only open invites. A refused one stays until the inbox is
    // read again below, which drops it if the server no longer lists it, as
    // when an event was deleted after the inbox was read.
    final rows = _pages.rows;
    if (rows != null && result == InviteAnswerResult.done) {
      _pages.rows = [
        for (final invite in rows)
          if (invite.id != id) invite,
      ];
    }
    _outcome = InviteInboxOutcome(
      action: event.action,
      result: result,
      context: row.context,
      accepted: accepted,
      error: failure,
    );
    _emitReady(emit);

    final onAccepted = _onAccepted;
    if (accepted != null && onAccepted != null) {
      unawaited(onAccepted(accepted));
    }

    final outOfDate =
        failure is InviteRefusedException &&
        const {404, 409, 410}.contains(failure.statusCode);
    // An answered invite leaves the server's inbox too, so a More out
    // meanwhile may have skipped a row.
    final skipped = result == InviteAnswerResult.done && _pages.moreSince(more);
    if ((_pages.reading || outOfDate || skipped) && !isClosed) {
      add(const InviteInboxLoadRequested());
    }
  }

  void _onOutcomeDismissed(
    InviteInboxOutcomeDismissed event,
    Emitter<InviteInboxState> emit,
  ) {
    if (_outcome == null) return;
    _outcome = null;
    _emitReady(emit);
  }

  void _emitReady(Emitter<InviteInboxState> emit) {
    final rows = _pages.rows;
    if (rows == null) return;
    emit(
      InviteInboxReady(
        invites: rows,
        hasMore: _pages.hasMore,
        loadingMore: _pages.loadingMore,
        busy: {..._busy},
        outcome: _outcome,
      ),
    );
  }
}
