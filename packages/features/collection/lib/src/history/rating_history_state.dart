import 'package:equatable/equatable.dart';
import 'package:game_collection/src/history/rating_corrections.dart';
import 'package:models/domain.dart';

/// Where the read of an entry's rating history stands.
enum RatingHistoryRead {
  /// None asked for yet: the entry isn't known yet, or the page is offline.
  unread,

  /// The entry isn't on the server yet, so there is nothing to ask (#1134).
  notSynced,

  /// A read is under way. What an earlier one read is kept meanwhile.
  reading,

  /// [RatingHistoryState.changes] is what the server last said.
  read,

  /// The last read failed. What an earlier one read is kept.
  failed,
}

/// The fields of a rating change a correction can send.
enum RatingField { rating, occurredOn }

/// The writes a rating history page makes (#1134).
enum RatingWrite { add, edit, takeBack, undoTakeBack, restore }

/// A write, and what it is of: the change, and for a restore its version.
final class RatingHistoryRun extends Equatable {
  const RatingHistoryRun(this.write, {this.ratingId, this.revisionId});

  final RatingWrite write;

  /// The change written, or null for an add, until it has answered.
  final String? ratingId;

  /// The version a restore writes back, or null.
  final String? revisionId;

  @override
  List<Object?> get props => [write, ratingId, revisionId];
}

/// How a write ended: landed, or [failure].
final class RatingHistoryOutcome extends Equatable {
  const RatingHistoryOutcome(
    this.run, {
    required this.number,
    this.failure,
    this.changed = true,
    this.sent = const {},
  });

  /// The write it answers. An add that landed names the change it made.
  final RatingHistoryRun run;

  /// Null where it landed.
  final RatingHistoryFailure? failure;

  /// Counts the outcomes, so one like the last is still news to a listener.
  final int number;

  /// False on a correction that sent nothing, because nothing differed from
  /// the change it opened on. Nothing is said of it.
  final bool changed;

  /// The fields a correction sent, which a server that gave no answer may
  /// hold. Empty for any other write.
  final Set<RatingField> sent;

  @override
  List<Object?> get props => [run, failure, number, changed, sent];
}

/// Where the read of one change's earlier versions stands.
enum RatingVersionsRead { unread, reading, read, failed }

/// The earlier versions of the one change whose versions are shown.
final class RatingVersions extends Equatable {
  const RatingVersions(
    this.ratingId, {
    this.read = RatingVersionsRead.unread,
    this.versions,
    this.failed = false,
  });

  /// The change they are of.
  final String ratingId;

  final RatingVersionsRead read;

  /// Newest first, or null until a read has answered.
  final List<RatingRevision>? versions;

  /// Whether the last read that ended failed, until one lands: it stays while
  /// a read again is under way, so what says so, and its retry, stay put.
  final bool failed;

  /// These versions with their read at [read].
  RatingVersions at(
    RatingVersionsRead read, {
    List<RatingRevision>? versions,
    bool? failed,
  }) => RatingVersions(
    ratingId,
    read: read,
    versions: versions ?? this.versions,
    failed: failed ?? this.failed,
  );

  @override
  List<Object?> get props => [ratingId, read, versions, failed];
}

/// What a rating history page knows of the history (#1134).
final class RatingHistoryState extends Equatable {
  const RatingHistoryState({
    required this.entryId,
    this.title,
    this.entryKnown = false,
    this.localOnly = false,
    this.offline,
    this.read = RatingHistoryRead.unread,
    this.changes,
    this.readFailure,
    this.running,
    this.outcome,
    this.versions,
  });

  /// The entry, under the id it has now: an entry added on this device moves
  /// to the server's id once it has synced.
  final String entryId;

  /// The game's title, where this device's store holds the entry.
  final String? title;

  /// Whether the store has answered, so [localOnly] is known.
  final bool entryKnown;

  /// Whether the entry is this device's alone so far, so the server has no
  /// history of it to read or correct.
  final bool localOnly;

  /// Whether the page is offline, or null until it has said.
  final bool? offline;

  final RatingHistoryRead read;

  /// The changes, in the server's order: those with no known date first, then
  /// oldest first. Null until a read has answered.
  final List<RatingChange>? changes;

  /// Why the last read that ended failed, until one lands, or null: it stays
  /// while a read again is under way, so what says so, and its retry, stay
  /// put.
  final RatingHistoryFailure? readFailure;

  /// Whether the last read that ended failed ([readFailure]).
  bool get failed => readFailure != null;

  /// The write under way, or null. Another is dropped meanwhile.
  final RatingHistoryRun? running;

  /// How the last write ended, until it is dismissed.
  final RatingHistoryOutcome? outcome;

  /// The earlier versions shown, of one change, or null where none are.
  final RatingVersions? versions;

  /// This state with what is given changed, and the read's failure, the
  /// write, its outcome and the versions kept.
  RatingHistoryState copyWith({
    String? entryId,
    String? title,
    bool? entryKnown,
    bool? localOnly,
    bool? offline,
    RatingHistoryRead? read,
    List<RatingChange>? changes,
  }) => RatingHistoryState(
    entryId: entryId ?? this.entryId,
    title: title ?? this.title,
    entryKnown: entryKnown ?? this.entryKnown,
    localOnly: localOnly ?? this.localOnly,
    offline: offline ?? this.offline,
    read: read ?? this.read,
    changes: changes ?? this.changes,
    readFailure: readFailure,
    running: running,
    outcome: outcome,
    versions: versions,
  );

  /// This state with the last read's failure, or none once one has landed.
  RatingHistoryState withReadFailure(RatingHistoryFailure? readFailure) =>
      RatingHistoryState(
        entryId: entryId,
        title: title,
        entryKnown: entryKnown,
        localOnly: localOnly,
        offline: offline,
        read: read,
        changes: changes,
        readFailure: readFailure,
        running: running,
        outcome: outcome,
        versions: versions,
      );

  /// This state with [running] under way, or none.
  RatingHistoryState withRunning(RatingHistoryRun? running) =>
      _with(running: running, outcome: outcome, versions: versions);

  /// This state with [outcome] said, or none, and no write under way.
  RatingHistoryState withOutcome(RatingHistoryOutcome? outcome) =>
      _with(running: null, outcome: outcome, versions: versions);

  /// This state with [versions] shown, or none.
  RatingHistoryState withVersions(RatingVersions? versions) =>
      _with(running: running, outcome: outcome, versions: versions);

  RatingHistoryState _with({
    required RatingHistoryRun? running,
    required RatingHistoryOutcome? outcome,
    required RatingVersions? versions,
  }) => RatingHistoryState(
    entryId: entryId,
    title: title,
    entryKnown: entryKnown,
    localOnly: localOnly,
    offline: offline,
    read: read,
    changes: changes,
    readFailure: readFailure,
    running: running,
    outcome: outcome,
    versions: versions,
  );

  @override
  List<Object?> get props => [
    entryId,
    title,
    entryKnown,
    localOnly,
    offline,
    read,
    changes,
    readFailure,
    running,
    outcome,
    versions,
  ];
}
