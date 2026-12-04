import 'dart:async';

import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// One household create as the sender sent it.
typedef HouseholdCreate = ({
  String name,
  String clientRequestId,
  String? description,
});

/// A household remote that answers creates from [respond] and records each
/// one. A create is the only household call the sender makes.
class FakeHouseholdRemote implements HouseholdRemoteDataSource {
  FakeHouseholdRemote(this.respond);

  /// Swappable mid-test, so a server can change its answer.
  FutureOr<Household> Function(HouseholdCreate create) respond;

  final List<HouseholdCreate> creates = [];

  @override
  Future<Household> createHousehold({
    required String name,
    required String clientRequestId,
    String? description,
    String? image,
    String? language,
    String? visibility,
  }) async {
    final create = (
      name: name,
      clientRequestId: clientRequestId,
      description: description,
    );
    creates.add(create);
    return respond(create);
  }

  @override
  Future<List<GamePoolGame>> fetchGamePool(
    String householdId, {
    Future<void>? cancelled,
  }) => throw UnimplementedError('fetchGamePool was not expected');

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not a send');
}

/// One event create as the sender sent it (#499).
typedef EventCreate = ({EventDraft draft, String clientRequestId});

/// An event remote that answers creates from [respond] and records each one,
/// before it is answered. A create is the only event call the sender makes.
class FakeEventRemote implements EventRemoteDataSource {
  FakeEventRemote(this.respond);

  /// Swappable mid-test, so a server can change its answer.
  FutureOr<CreatedEvent> Function(EventCreate create) respond;

  final List<EventCreate> creates = [];

  @override
  Future<EventAttendee> updateAttendeeStatus(
    String eventId,
    String attendeeId,
    EventParticipationStatus status, {
    String? notes,
  }) async => throw UnimplementedError('updateAttendeeStatus is not faked');

  @override
  Future<EventAttendee> addAttendee(
    String eventId, {
    required String userId,
    required EventRole role,
  }) async => throw UnimplementedError('addAttendee is not faked');

  @override
  Future<EventAttendee> removeAttendee(
    String eventId,
    String attendeeId,
  ) async => throw UnimplementedError('removeAttendee is not faked');

  @override
  Future<List<OfferedGame>> fetchGamesPool(
    String eventId, {
    List<String>? attendeeIds,
    Future<void>? cancelled,
  }) async => throw UnimplementedError('fetchGamesPool is not faked');

  @override
  Future<List<GameOfferResult>> offerGames(
    String eventId,
    String attendeeId, {
    required List<String> collectionIds,
  }) async => throw UnimplementedError('offerGames is not faked');

  @override
  Future<void> takeBackGame(
    String eventId,
    String attendeeId,
    String offeredGameId,
  ) async => throw UnimplementedError('takeBackGame is not faked');

  @override
  Future<List<EventNomination>> fetchNominations(String eventId) async =>
      throw UnimplementedError('fetchNominations is not faked');

  @override
  Future<EventNomination> fetchNomination(
    String eventId,
    String nominationId,
  ) async => throw UnimplementedError('fetchNomination is not faked');

  @override
  Future<EventNomination> nominate(
    String eventId, {
    required String platformGameId,
    required String suppliedFromId,
    String? occurrenceId,
  }) async => throw UnimplementedError('nominate is not faked');

  @override
  Future<void> castVote(
    String eventId,
    String nominationId, {
    required VoteType voteType,
    String? comment,
  }) async => throw UnimplementedError('castVote is not faked');

  @override
  Future<EventNomination> withdrawNomination(
    String eventId,
    String nominationId,
  ) async => throw UnimplementedError('withdrawNomination is not faked');

  @override
  Future<EventNomination> approveNomination(
    String eventId,
    String nominationId,
  ) async => throw UnimplementedError('approveNomination is not faked');

  @override
  Future<EventNomination> rejectNomination(
    String eventId,
    String nominationId,
  ) async => throw UnimplementedError('rejectNomination is not faked');

  @override
  Future<({EventNomination nomination, NominationResolution resolution})>
  resolveNomination(String eventId, String nominationId) async =>
      throw UnimplementedError('resolveNomination is not faked');

  @override
  Future<CreatedEvent> createEvent(
    EventDraft draft, {
    required String clientRequestId,
  }) async {
    final create = (draft: draft, clientRequestId: clientRequestId);
    creates.add(create);
    return respond(create);
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not a send');
}

/// One collection write as the sender sent it: the method, the entry id it
/// named (null for an add), and the fields it carried.
typedef CollectionWrite = ({
  String method,
  String? id,
  Map<String, Object?> fields,
});

/// One copy write as the sender sent it (#1134): the method, the entry it
/// named, the copy it named (null for an add), the key an add carried (null
/// for a removal), and the fields.
///
/// An add's key is recorded so a retry can be seen to send the same one.
typedef CopyWrite = ({
  String method,
  String entryId,
  String? copyId,
  String? clientRequestId,
  Map<String, Object?> fields,
});

/// A collection remote that answers an entry's writes from [respond], and
/// records each request before it is answered.
///
/// As on the server, an entry's answer is the entry with the copies its owner
/// still has, and a copy route answers the copy alone. Each answer may throw,
/// as a server refusal does. The other reads are not a send, so they throw.
///
/// [entries] is what the server holds: what it last answered for each entry,
/// with the copies added to it and removed from it since. A copy route and
/// [fetchEntry] answer from it, unless a test sets [respondCopy] or
/// [respondRead]. A copy answered by either counts as written.
class FakeCollectionRemote implements GameCollectionRemoteDataSource {
  FakeCollectionRemote(this.respond);

  /// The answer to an entry's add, update and removal, swappable mid-test, so
  /// a server can change it.
  FutureOr<CollectionEntrySnapshot> Function(CollectionWrite write) respond;

  /// The answer to [fetchEntry] of an entry id in place of the one [entries]
  /// holds, swappable mid-test.
  FutureOr<CollectionEntrySnapshot> Function(String id)? respondRead;

  /// The answer to [addCopy] and [removeCopy] in place of the server's own,
  /// swappable mid-test: a copy of its id and its key alone, the same one for
  /// a key sent again, and for a removal the copy removed.
  FutureOr<CollectionCopy> Function(CopyWrite write)? respondCopy;

  /// Each entry as the server holds it, by id.
  final Map<String, CollectionEntrySnapshot> entries = {};

  final Map<String, CollectionCopy> _byKey = {};

  /// The ids of the copies the server holds as owned for [entryId].
  List<String> owned(String entryId) => [
    for (final copy in entries[entryId]?.copies ?? const <CollectionCopy>[])
      copy.id,
  ];

  final List<CollectionWrite> writes = [];

  /// Every [addCopy] and [removeCopy] the sender made, in order.
  final List<CopyWrite> copyWrites = [];

  /// Every request, reads included, in order: its method and the path under
  /// the collection route, such as `POST gc-server/copies`. An entry add is
  /// `POST`.
  final List<String> requests = [];

  CollectionCopy _serverCopy(CopyWrite write) {
    final copy = CollectionCopy(
      id:
          write.copyId ??
          ['copy-server', if (_byKey.isNotEmpty) _byKey.length + 1].join('-'),
      createdAt: DateTime.utc(2026, 10),
      clientRequestId: write.clientRequestId,
    );
    final key = write.clientRequestId;
    if (key != null) return _byKey[key] ??= copy;
    return copy.copyWith(
      removedAt: DateTime.utc(2026, 10, 3),
      removedOn: write.fields['removedOn'] as PartialDate?,
      removeReason: write.fields['reason'] as GameRemovalReason?,
    );
  }

  Future<CollectionEntrySnapshot> _write(CollectionWrite write) async {
    writes.add(write);
    requests.add([write.method, ?write.id].join(' '));
    final answer = await respond(write);
    return entries[answer.entry.id] = answer;
  }

  Future<CollectionCopy> _writeCopy(CopyWrite write) async {
    copyWrites.add(write);
    requests.add(
      '${write.method} ${[write.entryId, 'copies', ?write.copyId].join('/')}',
    );
    final copy = await (respondCopy ?? _serverCopy)(write);
    final held = entries[write.entryId];
    if (held != null) {
      // An entry owns its copies: it goes with the last, and comes back with
      // one added.
      final copies = [
        for (final other in held.copies)
          if (other.id != copy.id) other,
        if (copy.isOwned && write.method == 'POST') copy,
      ];
      entries[write.entryId] = CollectionEntrySnapshot(
        entry: held.entry.copyWith(
          quantity: copies.length,
          deletedAt: copies.isEmpty ? DateTime.utc(2026, 10, 3) : null,
        ),
        copies: copies,
      );
    }
    return copy;
  }

  @override
  Future<GameCollectionWithSummary> fetchEntry(String id) async {
    requests.add('GET $id');
    final snapshot = await respondRead?.call(id) ?? entries[id];
    if (snapshot == null) {
      throw const GameCollectionNotFoundException(
        'Collection read returned 404',
        statusCode: 404,
      );
    }
    return (
      snapshot: snapshot,
      summary: PlatformGameSummary(
        id: snapshot.entry.platformGameId,
        platformId: 'plat-1',
        platformName: 'Tabletop',
        game: const GameSummary(id: 'g-1', title: 'Brass'),
      ),
    );
  }

  @override
  Future<CollectionEntrySnapshot> addToCollection({
    required String platformGameId,
    required GameMedium medium,
    int? rating,
    String? comment,
    bool? favorite,
    bool? playAgain,
    CopyDraft? copy,
    String? clientRequestId,
  }) => _write((
    method: 'POST',
    id: null,
    fields: {
      'platformGameId': platformGameId,
      'medium': medium,
      'rating': rating,
      'comment': comment,
      'favorite': favorite,
      'playAgain': playAgain,
      'copy': copy,
      'clientRequestId': clientRequestId,
    },
  ));

  @override
  Future<CollectionEntrySnapshot> updateEntry({
    required String id,
    int? rating,
    String? comment,
    bool? favorite,
    bool? playAgain,
    Set<ClearableEntryField> clear = const {},
  }) => _write((
    method: 'PATCH',
    id: id,
    fields: {
      'rating': rating,
      'comment': comment,
      'favorite': favorite,
      'playAgain': playAgain,
      'clear': clear,
    },
  ));

  @override
  Future<CollectionEntrySnapshot> removeEntry(
    String id, {
    GameRemovalReason? reason,
    PartialDate? removedOn,
  }) => _write((
    method: 'DELETE',
    id: id,
    fields: {'reason': reason, 'removedOn': removedOn},
  ));

  @override
  Future<CollectionCopy> addCopy(
    String entryId, {
    required String clientRequestId,
    CopyDraft draft = CopyDraft.empty,
  }) => _writeCopy((
    method: 'POST',
    entryId: entryId,
    copyId: null,
    clientRequestId: clientRequestId,
    fields: {'draft': draft},
  ));

  @override
  Future<CollectionCopy> removeCopy(
    String entryId,
    String copyId, {
    PartialDate? removedOn,
    GameRemovalReason? reason,
  }) => _writeCopy((
    method: 'DELETE',
    entryId: entryId,
    copyId: copyId,
    clientRequestId: null,
    fields: {'reason': reason, 'removedOn': removedOn},
  ));

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not a send');
}

/// One collection sharing request as the sender sent it (#493): its method,
/// and the path under the household's own membership, such as
/// `POST hh-1/excluded-games/gc-server`.
typedef SharingRequest = ({
  String method,
  String path,
  bool? collectionSharing,
  bool sendsReason,
  String? reason,
});

/// A collection sharing remote that answers as a server that applies every
/// request, unless [refuse] throws for it, and records each one before it is
/// answered (#493). A read of the excluded games is no send.
class FakeSharingRemote implements CollectionSharingRemoteDataSource {
  /// Called with each request before it is answered: what it throws is the
  /// request's failure. Swappable mid-test.
  void Function(SharingRequest request)? refuse;

  /// When the server stamps what it answers, swappable mid-test.
  DateTime stamp = DateTime.utc(2026, 10, 12, 9);

  /// While set, a collection sharing change or an exclusion is answered
  /// only once it completes, so several can be in flight at once.
  Future<void>? until;

  final List<SharingRequest> requests = [];

  /// The reason the server holds for each excluded entry, by household and
  /// entry.
  final Map<(String, String), String?> _reasons = {};

  void _send(SharingRequest request) {
    requests.add(request);
    refuse?.call(request);
  }

  @override
  Future<HouseholdMember> setCollectionSharing(
    String householdId, {
    required bool collectionSharing,
  }) async {
    _send((
      method: 'PATCH',
      path: householdId,
      collectionSharing: collectionSharing,
      sendsReason: false,
      reason: null,
    ));
    await until;
    return HouseholdMember(
      id: 'm-$householdId',
      userId: 'user-abc',
      householdId: householdId,
      collectionSharing: collectionSharing,
      role: HouseholdRole.householdMember,
      createdAt: DateTime.utc(2026, 10),
      updatedAt: stamp,
    );
  }

  @override
  Future<ExcludedGame> excludeGame(
    String householdId,
    String collectionEntryId, {
    bool sendsReason = false,
    String? reason,
  }) async {
    _send((
      method: 'POST',
      path: '$householdId/excluded-games/$collectionEntryId',
      collectionSharing: null,
      sendsReason: sendsReason,
      reason: reason,
    ));
    await until;
    final key = (householdId, collectionEntryId);
    if (sendsReason) {
      final trimmed = reason?.trim();
      _reasons[key] = trimmed == null || trimmed.isEmpty ? null : trimmed;
    } else {
      _reasons.putIfAbsent(key, () => null);
    }
    return ExcludedGame(
      householdId: householdId,
      collectionEntryId: collectionEntryId,
      gameId: 'g-1',
      title: 'Brass',
      platformGameId: 'pg-1',
      reason: _reasons[key],
      excludedAt: stamp,
    );
  }

  @override
  Future<void> restoreExcludedGame(
    String householdId,
    String collectionEntryId,
  ) async {
    _send((
      method: 'DELETE',
      path: '$householdId/excluded-games/$collectionEntryId',
      collectionSharing: null,
      sendsReason: false,
      reason: null,
    ));
    _reasons.remove((householdId, collectionEntryId));
  }

  @override
  Future<List<ExcludedGame>> fetchExcludedGames(String householdId) =>
      throw UnimplementedError('fetchExcludedGames is not a send');
}

/// A [GamePoolRefresher] that records each household it is asked about, and
/// fails with [failure] when one is set (#493), which a real one never does.
/// With [until] set, each read ends only once it completes.
class FakeGamePool implements GamePoolRefresher {
  final List<String> asked = [];

  Error? failure;

  Future<void>? until;

  @override
  Future<void> refreshAfterChange(String householdId) async {
    asked.add(householdId);
    await until;
    final failure = this.failure;
    if (failure != null) throw failure;
  }
}
