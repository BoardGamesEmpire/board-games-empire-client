import 'dart:convert';

import 'package:models/src/domain/common/reach.dart';
import 'package:models/src/domain/event/event_draft.dart';
import 'package:models/src/domain/event/event_scheduling_mode.dart';
import 'package:models/src/domain/event/event_type.dart';
import 'package:models/src/domain/event/game_addition_mode.dart';
import 'package:models/src/domain/event/vote_quorum_type.dart';
import 'package:models/src/domain/event/vote_threshold_type.dart';
import 'package:models/src/domain/game/copy_draft.dart';
import 'package:models/src/domain/game/game_removal_reason.dart';
import 'package:models/src/domain/game/partial_date.dart';

/// Sealed hierarchy of operations the sync queue can process.
///
/// Each variant carries exactly the data needed to reconstruct the server
/// request without reading from any other local table. Serialised to JSON
/// and stored in the `SyncQueueEntry.payload` column.
sealed class SyncOperation {
  const SyncOperation();

  factory SyncOperation.fromJson(Map<String, dynamic> json) {
    final type = json['type'] as String;
    return switch (type) {
      AddToCollectionOperation.type => AddToCollectionOperation.fromJson(json),
      UpdateCollectionOperation.type => UpdateCollectionOperation.fromJson(
        json,
      ),
      RemoveFromCollectionOperation.type =>
        RemoveFromCollectionOperation.fromJson(json),
      AddCopyOperation.type => AddCopyOperation.fromJson(json),
      RemoveCopyOperation.type => RemoveCopyOperation.fromJson(json),
      CreateHouseholdOperation.type => CreateHouseholdOperation.fromJson(json),
      CreateEventOperation.type => CreateEventOperation.fromJson(json),
      SetCollectionSharingOperation.type =>
        SetCollectionSharingOperation.fromJson(json),
      ExcludeGameOperation.type => ExcludeGameOperation.fromJson(json),
      RestoreExcludedGameOperation.type =>
        RestoreExcludedGameOperation.fromJson(json),
      _ => throw FormatException('Unknown SyncOperation type: "$type"'),
    };
  }

  factory SyncOperation.deserialize(String payload) =>
      SyncOperation.fromJson(jsonDecode(payload) as Map<String, dynamic>);

  Map<String, dynamic> toJson();

  /// The id of the row this op changes: the local id of one it creates, the
  /// collection id of one it updates or removes.
  ///
  /// #47 matches a stuck queue entry to the list row it concerns by this id,
  /// and a discard maps an op to its row the same way.
  String get recordId;

  /// The [recordId] of the op [payload] holds, read from its `local_id`, else
  /// its `collection_id`, without decoding the rest. Null when [payload] is
  /// not JSON, not an object, or holds neither as a string.
  ///
  /// For an entry whose `SyncQueueEntry.operation` throws: one a newer build
  /// queued still names the row it concerns.
  static String? recordIdOf(String payload) {
    try {
      return switch (jsonDecode(payload)) {
        {'local_id': final String id} => id,
        {'collection_id': final String id} => id,
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }

  String get serialized => jsonEncode(toJson());
}

// ── GameCollection operations ────────────────────────────────────────

final class AddToCollectionOperation extends SyncOperation {
  const AddToCollectionOperation({
    required this.localId,
    required this.platformGameId,
    required this.medium,
    this.copyId,
    this.rating,
    this.comment,
    this.raised,
  });

  /// Ignores `quantity` if a payload still carries it. An entry holds copies
  /// now, not a count (#1134), so an add queued with one decodes as an add
  /// without it, and is not written back with it.
  factory AddToCollectionOperation.fromJson(Map<String, dynamic> json) =>
      AddToCollectionOperation(
        localId: json['local_id'] as String,
        platformGameId: json['platform_game_id'] as String,
        medium: json['medium'] as String,
        copyId: json['copy_id'] as String?,
        rating: json['rating'] as int?,
        comment: json['comment'] as String?,
        raised: json['raised'] as bool?,
      );

  static const String type = 'add_to_collection';

  /// The local id of the `GameCollection` row this op writes. Generated
  /// by `GameCollectionRepositoryImpl.addToCollection` as a cuid2 id
  /// (via `package:cuid2`) **before** the insert, so it's present on
  /// both the local row and the enqueued op.
  ///
  /// The format matches the backend's id format (cuid2), but the id is
  /// client-internal: it is never sent. The create DTO has no id field,
  /// so the server returns a freshly-generated cuid2 instead;
  /// `reconcileFromServer` then looks up the local row by
  /// `(userId, platformGameId, medium)` triplet, calls
  /// `SyncQueueRepository.remapCollectionId` to rewrite any other
  /// pending ops still referencing this local id, and drops/upserts the
  /// row against the server's id (see `GameCollectionRepositoryImpl`
  /// class doc for the full flow).
  ///
  /// Note: Drift does **not** generate this id — the column is a
  /// `TEXT PRIMARY KEY` whose value the repo supplies on insert.
  final String localId;
  final String platformGameId;
  final String medium;

  /// The local id of the copy this add makes along with the entry (#1134), and
  /// the add's idempotency key: it goes to the server as the copy's
  /// `clientRequestId`. The server keeps it on the copy the add makes, so the
  /// answer says which of the copies it lists that is, and that copy can take
  /// the local one's place. A repeat under it makes no second copy. That works
  /// only because it never changes for the life of the op, so every retry
  /// carries the same key. Never re-mint it.
  ///
  /// Null on an add queued before copies, which is sent with no key.
  final String? copyId;
  final int? rating;
  final String? comment;

  /// True when this add found the entry already there, rather than creating
  /// it or reviving a removed one (#190).
  ///
  /// A discard of a raise leaves the entry where it was; a discard of any
  /// other add takes the entry away again. Null on any other add, and on an
  /// add queued before this was recorded. A discard treats that one as a
  /// raise when it follows a queued add that created the entry, and
  /// otherwise as one that created it. Client-internal, like [localId]:
  /// never sent.
  ///
  /// Nothing sets it on a new add: an entry holds copies now, not a quantity
  /// to raise (#1134). It is still read, and written back when set, so an op
  /// queued with it keeps it through an id remap.
  final bool? raised;

  @override
  String get recordId => localId;

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    'local_id': localId,
    'platform_game_id': platformGameId,
    'medium': medium,
    if (copyId != null) 'copy_id': copyId,
    if (rating != null) 'rating': rating,
    if (comment != null) 'comment': comment,
    if (raised != null) 'raised': raised,
  };
}

/// An entry field an update can clear, to say "no value" rather than leave it
/// as it is: a null field on [UpdateCollectionOperation] means unchanged.
///
/// The JSON names are the enum names, and stay as they are.
enum ClearableEntryField {
  rating,
  comment;

  /// The field [name] names, or null when it is none this build knows.
  static ClearableEntryField? fromNameOrNull(String name) =>
      values.asNameMap()[name];
}

final class UpdateCollectionOperation extends SyncOperation {
  const UpdateCollectionOperation({
    required this.collectionId,
    this.rating,
    this.playAgain,
    this.favorite,
    this.comment,
    this.clear = const {},
  });

  /// Ignores `play_count` and `last_played` if a payload still carries
  /// them. The server owns play history and rejects both on an update
  /// (#258), so they are not carried forward. The same holds for `quantity`
  /// (#1134).
  ///
  /// A name in `clear` this build does not know fails the decode with a
  /// [FormatException], like an enum name of [CreateEventOperation]: leaving
  /// it out would send an update that does less than it was queued to do.
  factory UpdateCollectionOperation.fromJson(Map<String, dynamic> json) =>
      UpdateCollectionOperation(
        collectionId: json['collection_id'] as String,
        rating: json['rating'] as int?,
        playAgain: json['play_again'] as bool?,
        favorite: json['favorite'] as bool?,
        comment: json['comment'] as String?,
        clear: {
          for (final name in json['clear'] as List<dynamic>? ?? const [])
            ClearableEntryField.fromNameOrNull(name as String) ??
                (throw FormatException(
                  'UpdateCollectionOperation: no field "$name" can be cleared',
                )),
        },
      );

  static const String type = 'update_collection';

  final String collectionId;
  final int? rating;
  final bool? playAgain;
  final bool? favorite;
  final String? comment;

  /// The fields this update clears (#1134). A field named here has no value
  /// afterwards, whatever its own field says.
  final Set<ClearableEntryField> clear;

  /// True when the update changes nothing: no field set and none cleared.
  bool get isEmpty =>
      rating == null &&
      playAgain == null &&
      favorite == null &&
      comment == null &&
      clear.isEmpty;

  @override
  String get recordId => collectionId;

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    'collection_id': collectionId,
    if (rating != null) 'rating': rating,
    if (playAgain != null) 'play_again': playAgain,
    if (favorite != null) 'favorite': favorite,
    if (comment != null) 'comment': comment,
    if (clear.isNotEmpty)
      'clear': [
        for (final field in ClearableEntryField.values)
          if (clear.contains(field)) field.name,
      ],
  };
}

final class RemoveFromCollectionOperation extends SyncOperation {
  const RemoveFromCollectionOperation({
    required this.collectionId,
    this.reason,
    this.removedOn,
    this.removedOnAssumed = false,
  });

  /// A removal queued before reasons carries neither, and reads as one with
  /// neither (#1134). A reason this build does not know reads as none.
  factory RemoveFromCollectionOperation.fromJson(Map<String, dynamic> json) =>
      RemoveFromCollectionOperation(
        collectionId: json['collection_id'] as String,
        reason: GameRemovalReason.fromWireOrNull(json['reason'] as String?),
        removedOn: PartialDate.fromJsonOrNull(json['removed_on'] as String?),
        removedOnAssumed: json['removed_on_assumed'] as bool? ?? false,
      );

  static const String type = 'remove_from_collection';

  final String collectionId;

  /// Why the entry's copies left, when the person said (#1134).
  final GameRemovalReason? reason;

  /// The date they left, as exactly as the person knows it. Null means the
  /// server records the day it receives the removal.
  final PartialDate? removedOn;

  /// True when the person gave no date, and [removedOn] is the day the removal
  /// was queued. The sender may then leave the date out where the server
  /// refuses it: nobody chose it, so nobody could correct it. Client-internal:
  /// never sent.
  final bool removedOnAssumed;

  @override
  String get recordId => collectionId;

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    'collection_id': collectionId,
    'reason': ?reason?.toWire(),
    'removed_on': ?removedOn?.toWire(),
    if (removedOnAssumed) 'removed_on_assumed': true,
  };
}

// ── Collection copy operations ───────────────────────────────────────

/// Adds a copy to an entry (`POST /game-collections/:id/copies`, #1134).
///
/// Enqueued with the local-only copy it makes. [clientRequestId] is the
/// copy's local id *and* the add's idempotency key: it goes to the server as
/// `clientRequestId`, and the server answers the copy the first attempt made
/// instead of adding another. That works only because it never changes for
/// the life of the op, so every retry carries the same key. Never re-mint it.
///
/// Both copy ops name their entry by `collection_id` and have no `local_id`,
/// so [SyncOperation.recordIdOf] finds the entry, and a remap of the entry's
/// id reaches them.
///
/// The [draft]'s dates and prices are the owner's alone: this class prints
/// none of them.
final class AddCopyOperation extends SyncOperation {
  const AddCopyOperation({
    required this.collectionId,
    required this.clientRequestId,
    required this.draft,
  });

  factory AddCopyOperation.fromJson(Map<String, dynamic> json) =>
      AddCopyOperation(
        collectionId: json['collection_id'] as String,
        clientRequestId: json['client_request_id'] as String,
        draft: CopyDraft.fromJson(json['draft'] as Map<String, dynamic>),
      );

  static const String type = 'add_collection_copy';

  /// The id of the entry the copy joins: a local id until the entry's own add
  /// is confirmed, then the server's.
  final String collectionId;

  /// The local id of the copy, and the add's idempotency key.
  final String clientRequestId;

  /// What the person said about the copy. A field left null is left out of
  /// the JSON and of the request.
  final CopyDraft draft;

  /// The local id of the copy this op makes.
  String get copyId => clientRequestId;

  @override
  String get recordId => collectionId;

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    'collection_id': collectionId,
    'client_request_id': clientRequestId,
    'draft': {
      for (final MapEntry(:key, :value) in draft.toJson().entries) key: ?value,
    },
  };

  /// Names the entry and the copy, not the draft.
  @override
  String toString() =>
      'AddCopyOperation(collectionId: $collectionId, '
      'clientRequestId: $clientRequestId)';
}

/// Records that a copy left an entry (`DELETE /game-collections/:id/copies/
/// :copyId`, #1134).
///
/// [removedOn] is the date the copy left, as exactly as the person knows it.
///
/// Whether the removal took the entry's last owned copy is not recorded: the
/// server works that out itself, and this device reads it off the entry as
/// it stands. A payload an earlier build queued may carry an `emptied` key
/// saying so. It is ignored, and not written again.
final class RemoveCopyOperation extends SyncOperation {
  const RemoveCopyOperation({
    required this.collectionId,
    required this.copyId,
    required this.removedOn,
    this.reason,
    this.removedOnAssumed = false,
  });

  factory RemoveCopyOperation.fromJson(Map<String, dynamic> json) =>
      RemoveCopyOperation(
        collectionId: json['collection_id'] as String,
        copyId: json['copy_id'] as String,
        reason: GameRemovalReason.fromWireOrNull(json['reason'] as String?),
        removedOn: _requiredDate(json['removed_on']),
        removedOnAssumed: json['removed_on_assumed'] as bool? ?? false,
      );

  static const String type = 'remove_collection_copy';

  /// The date [value] writes, or a [FormatException] when it is missing or is
  /// not one. The message never holds [value]: a date is the owner's own
  /// record, and a decode failure can reach a log.
  static PartialDate _requiredDate(Object? value) =>
      (value is String ? PartialDate.tryParse(value) : null) ??
      (throw const FormatException(
        'RemoveCopyOperation: removed_on is missing or is not a date',
      ));

  final String collectionId;
  final String copyId;
  final GameRemovalReason? reason;
  final PartialDate removedOn;

  /// True when the person gave no date, and [removedOn] is the day the removal
  /// was queued. The sender may then leave the date out where the server
  /// refuses it, as for [RemoveFromCollectionOperation.removedOnAssumed]:
  /// nobody chose it, so nobody could correct it. Client-internal: never sent.
  final bool removedOnAssumed;

  @override
  String get recordId => collectionId;

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    'collection_id': collectionId,
    'copy_id': copyId,
    'reason': ?reason?.toWire(),
    'removed_on': removedOn.toWire(),
    if (removedOnAssumed) 'removed_on_assumed': true,
  };
}

// ── Household operations ─────────────────────────────────────────────

/// Creates a household on the server (`POST /api/households`).
///
/// Enqueued by `HouseholdRepositoryImpl.create` after the optimistic
/// local household row is written. Carries the create contract the client
/// uses: name, description, image and [reach]. A household's language is set
/// afterwards, on the edit form (#123). [localId] is sent too, but as the
/// create's idempotency key (`clientRequestId`, #131), never as the
/// household's id: the server assigns that itself.
///
/// ## Why [localId] is essential here
///
/// Unlike the collection ops — which can correlate a server response
/// back to the local row via the `(userId, platformGameId, medium)`
/// business key — a household has no natural unique key (two households
/// may share a name). [localId] is therefore the only handle that ties
/// the server's response to the optimistic row it confirms. The repo
/// generates it as a cuid2 id before the insert, stores it as the local
/// row's primary key, and reconciles the server-assigned id against it
/// (the create DTO has no id field, so the server always assigns one).
final class CreateHouseholdOperation extends SyncOperation {
  const CreateHouseholdOperation({
    required this.localId,
    required this.name,
    this.description,
    this.image,
    this.reach,
  }) : assert(reach != Reach.unknown, 'Reach.unknown has no wire name');

  /// Reads the op back from its queued JSON.
  ///
  /// A `reach` this build does not know, or none at all, reads as null, which
  /// sends nothing and leaves the server's default. A create queued before
  /// #123 holds `language` and `visibility` keys instead; they are never read,
  /// so such a create goes out as a plain one.
  factory CreateHouseholdOperation.fromJson(Map<String, dynamic> json) =>
      CreateHouseholdOperation(
        localId: json['local_id'] as String,
        name: json['name'] as String,
        description: json['description'] as String?,
        image: json['image'] as String?,
        reach: switch (json['reach']) {
          final String name => switch (Reach.fromWire(name)) {
            Reach.unknown => null,
            final reach => reach,
          },
          _ => null,
        },
      );

  static const String type = 'create_household';

  /// The [localId] of the household create [payload] holds, read without
  /// decoding the rest, or null when [payload] holds no household create or
  /// no readable id.
  ///
  /// For an entry whose `SyncQueueEntry.operation` throws: one a newer build
  /// queued with a field this one can't read still names the local
  /// household a discard has to delete with it.
  static String? localIdOf(String payload) {
    try {
      return switch (jsonDecode(payload)) {
        {
          'type': CreateHouseholdOperation.type,
          'local_id': final String localId,
        } =>
          localId,
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }

  /// Local cuid2 id of the optimistic `Household` row this op creates.
  ///
  /// Also the create's idempotency key: it goes to the server as
  /// `clientRequestId`, and the server returns the household the first
  /// attempt made instead of creating another (#131). That works only
  /// because this value never changes for the life of the op, so every
  /// retry carries the same key. Never re-mint it.
  final String localId;

  final String name;
  final String? description;
  final String? image;

  /// Who the household reaches, sent as the backend's enum name. `null`
  /// omits it, so the server applies its default, `Private`. Never
  /// [Reach.unknown]: it has no name to send.
  final Reach? reach;

  @override
  String get recordId => localId;

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    'local_id': localId,
    'name': name,
    if (description != null) 'description': description,
    if (image != null) 'image': image,
    if (reach != null) 'reach': reach!.toWire(),
  };
}

// ── Collection sharing operations ────────────────────────────────────

/// An op of the member's own say over a household's game pool (#493): their
/// collection sharing, or one of their excluded games. The collection
/// sharing repository settles and discards these, and no other op.
sealed class CollectionSharingOperation extends SyncOperation {
  const CollectionSharingOperation();

  /// The household whose game pool it changes.
  String get householdId;
}

/// Turns the member's collection sharing with a household on or off
/// (`PATCH /api/households/:id/members/me`, #493).
///
/// One per household and member. Names no collection entry, so no entry's
/// queued add holds it. It writes no `local_id` or `collection_id`, so
/// [SyncOperation.recordIdOf] reads nothing from it and a discard never maps
/// it to a collection row.
final class SetCollectionSharingOperation extends CollectionSharingOperation {
  const SetCollectionSharingOperation({
    required this.householdId,
    required this.collectionSharing,
  });

  factory SetCollectionSharingOperation.fromJson(Map<String, dynamic> json) =>
      SetCollectionSharingOperation(
        householdId: json['household_id'] as String,
        collectionSharing: json['collection_sharing'] as bool,
      );

  static const String type = 'set_collection_sharing';

  /// The [recordId] of every collection sharing change for [householdId]:
  /// one per household, whatever the value.
  static String recordIdFor(String householdId) =>
      'collection-sharing:$householdId';

  @override
  final String householdId;

  /// Whether the member's games join the household's game pool.
  final bool collectionSharing;

  @override
  String get recordId => recordIdFor(householdId);

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    'household_id': householdId,
    'collection_sharing': collectionSharing,
  };
}

/// Holds one of the member's collection entries back from a household's game
/// pool (`POST /api/households/:id/members/me/excluded-games`, #493).
///
/// [collectionEntryId] is a local id until the entry's own add is confirmed,
/// then the server's: the add's acknowledgement remaps it like any other op's
/// entry id, and the op waits behind the add until then (`CollectionOpOrder`).
///
/// The server keeps a reason it already holds when the request leaves
/// `reason` out. [sendsReason] says whether this one says anything about it:
/// false leaves it as it is, and true with a null [reason] clears it. Neither
/// writes `reason` into the JSON when it is null.
///
/// The [reason] is the member's own note: this class prints none of it.
final class ExcludeGameOperation extends CollectionSharingOperation {
  const ExcludeGameOperation({
    required this.householdId,
    required this.collectionEntryId,
    this.sendsReason = false,
    this.reason,
  });

  factory ExcludeGameOperation.fromJson(Map<String, dynamic> json) {
    final sendsReason = json['sends_reason'] as bool? ?? false;
    return ExcludeGameOperation(
      householdId: json['household_id'] as String,
      collectionEntryId: json['collection_entry_id'] as String,
      sendsReason: sendsReason,
      reason: sendsReason ? json['reason'] as String? : null,
    );
  }

  static const String type = 'exclude_game';

  /// The [recordId] of every exclusion and restore of [collectionEntryId] in
  /// [householdId]: one per game, so a restore names the row its exclusion
  /// does ([RestoreExcludedGameOperation.recordId]).
  static String recordIdFor(String householdId, String collectionEntryId) =>
      'excluded-game:$householdId:$collectionEntryId';

  @override
  final String householdId;

  /// The id the op holds for the entry it excludes.
  final String collectionEntryId;

  /// Whether the request says anything about the reason.
  final bool sendsReason;

  /// The reason to store, when [sendsReason]; null then clears it.
  final String? reason;

  @override
  String get recordId =>
      ExcludeGameOperation.recordIdFor(householdId, collectionEntryId);

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    'household_id': householdId,
    'collection_entry_id': collectionEntryId,
    'sends_reason': sendsReason,
    if (sendsReason) 'reason': ?reason,
  };

  /// Names the household and the entry, not the reason.
  @override
  String toString() =>
      'ExcludeGameOperation(householdId: $householdId, '
      'collectionEntryId: $collectionEntryId, sendsReason: $sendsReason)';
}

/// Puts an excluded game back into a household's game pool
/// (`DELETE /api/households/:id/members/me/excluded-games/:entryId`, #493).
///
/// Names its entry as [ExcludeGameOperation] does, and waits behind the
/// entry's queued add the same way.
final class RestoreExcludedGameOperation extends CollectionSharingOperation {
  const RestoreExcludedGameOperation({
    required this.householdId,
    required this.collectionEntryId,
  });

  factory RestoreExcludedGameOperation.fromJson(Map<String, dynamic> json) =>
      RestoreExcludedGameOperation(
        householdId: json['household_id'] as String,
        collectionEntryId: json['collection_entry_id'] as String,
      );

  static const String type = 'restore_excluded_game';

  @override
  final String householdId;

  /// The id the op holds for the entry it puts back.
  final String collectionEntryId;

  @override
  String get recordId =>
      ExcludeGameOperation.recordIdFor(householdId, collectionEntryId);

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    'household_id': householdId,
    'collection_entry_id': collectionEntryId,
  };
}

// ── Event operations ─────────────────────────────────────────────────

/// Creates an event on the server (`POST /api/events`, #499).
///
/// Enqueued by `EventRepositoryImpl.create` in the transaction that writes
/// the local-only event. Carries the whole [draft], so the send reads no
/// other table. [localId] is sent too, but as the create's idempotency key
/// (`clientRequestId`), never as the event's id: the server assigns that
/// itself.
///
/// As for [CreateHouseholdOperation], [localId] is the only handle that ties
/// the server's answer to the local event, since an event has no natural
/// unique key either.
///
/// ## Its JSON
///
/// Each enum goes in by its wire name, and each date as ISO-8601 in UTC. An
/// enum name this build can't read fails the decode with a
/// [FormatException], rather than reading back as `unknown`: that has no
/// wire name, so the send could never put it on the wire. The sender counts
/// the entry as an op it can't read instead.
final class CreateEventOperation extends SyncOperation {
  const CreateEventOperation({required this.localId, required this.draft});

  factory CreateEventOperation.fromJson(Map<String, dynamic> json) {
    final policy = json['policy'] as Map<String, dynamic>?;
    return CreateEventOperation(
      localId: json['local_id'] as String,
      draft: EventDraft(
        title: json['title'] as String,
        householdId: json['household_id'] as String?,
        description: json['description'] as String?,
        location: json['location'] as String?,
        url: json['url'] as String?,
        type: _enumFromWireOrNull(
          json['event_type'],
          EventType.fromWire,
          EventType.unknown,
        ),
        reach: _enumFromWireOrNull(
          json['reach'],
          Reach.fromWire,
          Reach.unknown,
        ),
        schedulingMode: _enumFromWire(
          json['scheduling_mode'] as String,
          EventSchedulingMode.fromWire,
          EventSchedulingMode.unknown,
        ),
        occurrences: [
          for (final occurrence in json['occurrences'] as List<dynamic>)
            _occurrenceFromJson(occurrence as Map<String, dynamic>),
        ],
        policy: policy == null ? null : _policyFromJson(policy),
        inviteUserIds: [
          for (final id in json['invite_user_ids'] as List<dynamic>)
            id as String,
        ],
      ),
    );
  }

  static const String type = 'create_event';

  /// The [localId] of the event create [payload] holds, read without
  /// decoding the rest, or null when [payload] holds no event create or no
  /// readable id.
  ///
  /// For an entry whose `SyncQueueEntry.operation` throws: one a newer build
  /// queued with an enum name this build can't read still names the local
  /// event a discard has to delete with it.
  static String? localIdOf(String payload) {
    try {
      return switch (jsonDecode(payload)) {
        {'type': CreateEventOperation.type, 'local_id': final String localId} =>
          localId,
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }

  /// Local cuid2 id of the local-only event this op creates.
  ///
  /// Also the create's idempotency key: it goes to the server as
  /// `clientRequestId`, and the server returns the event the first attempt
  /// made instead of creating another (backend#252). That works only
  /// because this value never changes for the life of the op, so every
  /// retry carries the same key. Never re-mint it.
  final String localId;

  /// What the person asked for, with its title trimmed. A field it leaves
  /// null is left out of the JSON and of the request, so the server's
  /// default applies.
  final EventDraft draft;

  @override
  String get recordId => localId;

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    'local_id': localId,
    'title': draft.title,
    'household_id': ?draft.householdId,
    'description': ?draft.description,
    'location': ?draft.location,
    'url': ?draft.url,
    'event_type': ?draft.type?.toWire(),
    'reach': ?draft.reach?.toWire(),
    'scheduling_mode': draft.schedulingMode.toWire(),
    'occurrences': [
      for (final occurrence in draft.occurrences)
        {
          'label': ?occurrence.label,
          'start_date': ?_writeDate(occurrence.startDate),
          'end_date': ?_writeDate(occurrence.endDate),
          'location': ?occurrence.location,
        },
    ],
    if (draft.policy case final policy?)
      'policy': {
        'allow_member_invites': ?policy.allowMemberInvites,
        'game_addition_mode': ?policy.gameAdditionMode?.toWire(),
        'vote_threshold_type': ?policy.voteThresholdType?.toWire(),
        'vote_threshold_value': ?policy.voteThresholdValue,
        'vote_quorum_type': ?policy.voteQuorumType?.toWire(),
        'vote_quorum_value': ?policy.voteQuorumValue,
        'voting_window_hours': ?policy.votingWindowHours,
      },
    'invite_user_ids': draft.inviteUserIds,
  };

  static EventOccurrenceDraft _occurrenceFromJson(Map<String, dynamic> json) =>
      EventOccurrenceDraft(
        label: json['label'] as String?,
        startDate: _readDate(json['start_date']),
        endDate: _readDate(json['end_date']),
        location: json['location'] as String?,
      );

  static EventPolicyDraft _policyFromJson(Map<String, dynamic> json) =>
      EventPolicyDraft(
        allowMemberInvites: json['allow_member_invites'] as bool?,
        gameAdditionMode: _enumFromWireOrNull(
          json['game_addition_mode'],
          GameAdditionMode.fromWire,
          GameAdditionMode.unknown,
        ),
        voteThresholdType: _enumFromWireOrNull(
          json['vote_threshold_type'],
          VoteThresholdType.fromWire,
          VoteThresholdType.unknown,
        ),
        voteThresholdValue: json['vote_threshold_value'] as int?,
        voteQuorumType: _enumFromWireOrNull(
          json['vote_quorum_type'],
          VoteQuorumType.fromWire,
          VoteQuorumType.unknown,
        ),
        voteQuorumValue: json['vote_quorum_value'] as int?,
        votingWindowHours: json['voting_window_hours'] as int?,
      );

  /// The value [name] stands for, or a [FormatException] for a name this
  /// build reads as [unknown]. `'Unknown'` included, which no enum has as a
  /// wire name.
  static T _enumFromWire<T extends Enum>(
    String name,
    T Function(String) fromWire,
    T unknown,
  ) {
    final value = fromWire(name);
    if (value == unknown) {
      throw FormatException(
        'CreateEventOperation: no $T has the wire name "$name"',
      );
    }
    return value;
  }

  static T? _enumFromWireOrNull<T extends Enum>(
    Object? name,
    T Function(String) fromWire,
    T unknown,
  ) => name == null ? null : _enumFromWire(name as String, fromWire, unknown);

  static String? _writeDate(DateTime? date) => date?.toUtc().toIso8601String();

  static DateTime? _readDate(Object? value) =>
      value == null ? null : DateTime.parse(value as String).toUtc();
}
