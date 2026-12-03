import 'package:equatable/equatable.dart';
import 'package:game_collection/src/history/rating_history_state.dart';
import 'package:models/domain.dart';

/// What happens to a rating history page (#1134).
sealed class RatingHistoryEvent extends Equatable {
  const RatingHistoryEvent();

  @override
  List<Object?> get props => [];
}

/// The page went offline, or came back online. Nothing is read while offline.
final class RatingHistoryConnectivityChanged extends RatingHistoryEvent {
  const RatingHistoryConnectivityChanged({required this.offline});

  final bool offline;

  @override
  List<Object?> get props => [offline];
}

/// The user asked to read the history again, after a read that failed.
final class RatingHistoryRequested extends RatingHistoryEvent {
  const RatingHistoryRequested();
}

/// The entry, as this device's store has it now, or null where it holds none.
final class RatingHistoryEntryChanged extends RatingHistoryEvent {
  const RatingHistoryEntryChanged(this.item);

  final GameCollectionListItem? item;

  @override
  List<Object?> get props => [item];
}

/// The add sheet was submitted: an earlier change to [rating], or a clearing
/// of it where null, on [occurredOn], under the sheet's own key.
final class RatingChangeAdded extends RatingHistoryEvent {
  const RatingChangeAdded({
    required this.rating,
    required this.occurredOn,
    required this.clientRequestId,
  });

  final int? rating;
  final PartialDate occurredOn;

  /// The key the sheet minted as it opened, which each of its retries sends.
  final String clientRequestId;

  @override
  List<Object?> get props => [rating, occurredOn, clientRequestId];
}

/// The correction sheet was submitted. Carries what the form holds, not a
/// diff, and the change it opened on: the bloc works out what changed against
/// that.
///
/// A null [rating] is a change that cleared it, and a null [occurredOn] an
/// unknown date. [resend] names fields to send as they are, changed or not:
/// what an earlier attempt from the same sheet sent without an answer, which
/// the server may hold.
final class RatingChangeEdited extends RatingHistoryEvent {
  const RatingChangeEdited({
    required this.base,
    required this.rating,
    required this.occurredOn,
    this.resend = const {},
  });

  final RatingChange base;
  final int? rating;
  final PartialDate? occurredOn;
  final Set<RatingField> resend;

  @override
  List<Object?> get props => [base, rating, occurredOn, resend];
}

/// The user took the change [ratingId] back.
final class RatingChangeTakenBack extends RatingHistoryEvent {
  const RatingChangeTakenBack(this.ratingId);

  final String ratingId;

  @override
  List<Object?> get props => [ratingId];
}

/// The user undid taking the change [ratingId] back.
final class RatingChangeTakeBackUndone extends RatingHistoryEvent {
  const RatingChangeTakeBackUndone(this.ratingId);

  final String ratingId;

  @override
  List<Object?> get props => [ratingId];
}

/// The user showed the earlier versions of the change [ratingId], or hid them
/// where they were shown.
final class RatingVersionsToggled extends RatingHistoryEvent {
  const RatingVersionsToggled(this.ratingId);

  final String ratingId;

  @override
  List<Object?> get props => [ratingId];
}

/// The user asked to read the shown versions again, after a read that failed.
final class RatingVersionsRequested extends RatingHistoryEvent {
  const RatingVersionsRequested();
}

/// The user restored the version [revisionId] of the change [ratingId].
final class RatingVersionRestored extends RatingHistoryEvent {
  const RatingVersionRestored({
    required this.ratingId,
    required this.revisionId,
  });

  final String ratingId;
  final String revisionId;

  @override
  List<Object?> get props => [ratingId, revisionId];
}

/// The page, or the sheet that showed it, is done with the outcome [number].
/// A newer one stays.
final class RatingHistoryOutcomeDismissed extends RatingHistoryEvent {
  const RatingHistoryOutcomeDismissed(this.number);

  final int number;

  @override
  List<Object?> get props => [number];
}
