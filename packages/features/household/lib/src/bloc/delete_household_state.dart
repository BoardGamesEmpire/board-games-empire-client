import 'package:equatable/equatable.dart';

import 'package:household/src/members/send_member_request.dart';

/// Where a request to delete a household stands (#477).
enum DeletePhase {
  /// Nothing on its way.
  idle,

  /// The request is on its way.
  sending,

  /// The server said yes. The screen is held from leaving until the cache
  /// write is done.
  deleting,

  /// The cache is written and the household is gone from the person's list.
  deleted,
}

/// A request to delete one household (#477).
final class DeleteHouseholdState extends Equatable {
  const DeleteHouseholdState({
    this.phase = DeletePhase.idle,
    this.failure,
    this.restorableUntil,
  });

  final DeletePhase phase;

  /// How the last request failed, until dismissed or replaced. Its result is
  /// gone, refused or failed; the screen words it with `deleteFailureMessage`.
  final MemberRequestOutcome? failure;

  /// When the undo window ends, once the server has said yes: set with
  /// [DeletePhase.deleting] and [DeletePhase.deleted]. Null there means this
  /// person has no undo (#413).
  final DateTime? restorableUntil;

  /// A request is on its way or being cached.
  bool get busy =>
      phase == DeletePhase.sending || phase == DeletePhase.deleting;

  /// The server has said yes.
  bool get accepted =>
      phase == DeletePhase.deleting || phase == DeletePhase.deleted;

  /// A request has gone: it is on its way, being cached, or done. Unlike
  /// [busy], the deleted phase counts, so the Delete row stays on its
  /// deleting label, and Leave stays disabled, until the screen has gone.
  bool get requested => phase != DeletePhase.idle;

  @override
  List<Object?> get props => [phase, failure, restorableUntil];
}
