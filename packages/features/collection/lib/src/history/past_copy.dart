import 'package:equatable/equatable.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/removal_reason_label.dart';
import 'package:game_collection/src/values/partial_date_format.dart';
import 'package:models/domain.dart';

/// A copy the user no longer has, as "Past copies" read it from the server,
/// with what its page needs of the entry (#1134).
///
/// This device's store holds owned copies only, so a removed or taken-back
/// copy's page shows this one, the section's read, rather than the store's.
/// The entry may be gone from the store too, removed with the copy, so its
/// [title], [platformName] and [medium] come with it.
///
/// What a copy says is its owner's alone, so [toString] names none of it.
final class PastCopy extends Equatable {
  const PastCopy({
    required this.copy,
    required this.title,
    required this.platformName,
    required this.medium,
    this.entryDeletedAt,
  });

  /// The copy, as the server last said.
  final CollectionCopy copy;

  /// The game's title, and its platform's name.
  final String title;
  final String platformName;

  /// Whether the entry's copies are physical or digital.
  final GameMedium medium;

  /// When the server removed the entry, as the read that listed [copy] had it,
  /// or null for an entry that isn't removed.
  final DateTime? entryDeletedAt;

  @override
  List<Object?> get props => [
    copy,
    title,
    platformName,
    medium,
    entryDeletedAt,
  ];

  @override
  String toString() => 'PastCopy(copy: ${copy.id})';
}

/// Whether [copy] was removed with its game (#1134): its removal is the
/// entry's own, recorded at the very instant the entry's was, [entryDeletedAt].
///
/// Exact, to the millisecond the server stamps (backend#1626). Two removals
/// written in one millisecond before that could match, which is accepted.
/// A live entry has no [entryDeletedAt], so none of its copies went with it.
bool removedWithGame(CollectionCopy copy, DateTime? entryDeletedAt) {
  final removedAt = copy.removedAt;
  return copy.retractedAt == null &&
      removedAt != null &&
      entryDeletedAt != null &&
      removedAt.isAtSameMomentAs(entryDeletedAt);
}

/// What became of a copy the user no longer has, in words, as shown and as a
/// screen reader says it (#1134).
///
/// Taken back, or removed: when, by [CollectionCopy.removedOn], the date the
/// user gave or the server's day, never by the stamp; then why, in the remove
/// dialog's words, or that it went with the game, which it then says in place
/// of the reason. A removal with no reason says only when.
({List<String> shown, List<String> spoken}) pastCopyStatus(
  GameCollectionLocalizations l10n,
  CollectionCopy copy, {
  DateTime? entryDeletedAt,
}) {
  if (copy.retractedAt != null) {
    final takenBack = l10n.collectionPastCopyTakenBack;
    return (shown: [takenBack], spoken: [takenBack]);
  }
  final removedOn = copy.removedOn;
  final reason = copy.removeReason;
  final why = removedWithGame(copy, entryDeletedAt)
      ? l10n.collectionPastCopyWithGame
      : reason == null
      ? null
      : removalReasonLabel(l10n, reason);
  final locale = l10n.localeName;
  return (
    shown: [
      if (removedOn == null)
        l10n.collectionPastCopyRemoved
      else
        l10n.collectionPastCopyRemovedOn(formatPartialDate(removedOn, locale)),
      ?why,
    ],
    spoken: [
      if (removedOn == null)
        l10n.collectionPastCopyRemoved
      else
        l10n.collectionPastCopyRemovedOn(spokenPartialDate(removedOn, locale)),
      ?why,
    ],
  );
}
