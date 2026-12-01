import 'package:equatable/equatable.dart';
import 'package:hydration/hydration.dart';
import 'package:models/domain.dart';

/// What happens to a copy's page (#1134).
sealed class CopyEvent extends Equatable {
  const CopyEvent();

  @override
  List<Object?> get props => [];
}

/// The user asked to read a copy that couldn't be read again.
final class CopyRetried extends CopyEvent {
  const CopyRetried();
}

/// The copy's form was submitted. Carries all it holds, not a diff, and the
/// copy it opened on: the bloc works out what changed against that, and not
/// against the copy it shows now, which may have changed since.
///
/// A null field of [draft] is none, so one [base] has is cleared.
///
/// [resend] names fields to send as [draft] has them, changed or not: what an
/// earlier edit sent without an answer, which the server may hold.
final class CopyEditSubmitted extends CopyEvent {
  const CopyEditSubmitted({
    required this.base,
    required this.draft,
    this.resend = const {},
  });

  final CollectionCopy base;
  final CopyDraft draft;

  final Set<CopyField> resend;

  @override
  List<Object?> get props => [base, draft, resend];
}

/// The user confirmed removing the copy, which left on [removedOn], and for
/// [reason] where they gave one.
final class CopyRemoveConfirmed extends CopyEvent {
  const CopyRemoveConfirmed({this.removedOn, this.reason});

  /// Null where the user left the date at today: the repository records the
  /// day the removal is queued, and the server may date it instead.
  final PartialDate? removedOn;
  final GameRemovalReason? reason;

  @override
  List<Object?> get props => [removedOn, reason];
}

/// The page has said how an edit or a removal ended, and is done with it. Does
/// nothing while one is under way.
///
/// A page clears a removal that landed only when it couldn't close on it,
/// because another route covered it. It is then gone once the copy is.
final class CopyActionCleared extends CopyEvent {
  const CopyActionCleared();
}

/// The entry's watch answered, under [entryId]: its row, or null for none.
final class CopyEntryChanged extends CopyEvent {
  const CopyEntryChanged(this.item, {required this.entryId});

  final GameCollectionListItem? item;
  final String entryId;

  @override
  List<Object?> get props => [item, entryId];
}

/// The watch on the entry's copies answered.
final class CopyCopiesChanged extends CopyEvent {
  const CopyCopiesChanged(this.copies);

  final List<CollectionCopy> copies;

  @override
  List<Object?> get props => [copies];
}

/// The entry's watch failed, under [entryId].
final class CopyEntryWatchFailed extends CopyEvent {
  const CopyEntryWatchFailed({required this.entryId});

  final String entryId;

  @override
  List<Object?> get props => [entryId];
}

/// The watch on the entry's copies failed.
final class CopyCopiesWatchFailed extends CopyEvent {
  const CopyCopiesWatchFailed();
}

/// A watch closed: the one on the entry under [entryId], or with none the one
/// on its copies.
final class CopyWatchEnded extends CopyEvent {
  const CopyWatchEnded({this.entryId});

  final String? entryId;

  @override
  List<Object?> get props => [entryId];
}

/// The collection hydrate's status said something.
final class CopyHydrationUpdated extends CopyEvent {
  const CopyHydrationUpdated(this.hydration);

  final Hydration hydration;

  @override
  List<Object?> get props => [hydration];
}

/// The collection hydrate's status closed.
final class CopyHydrationEnded extends CopyEvent {
  const CopyHydrationEnded();
}
