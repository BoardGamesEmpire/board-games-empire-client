import 'dart:async';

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

/// A collection remote that answers the writes from [respond] and
/// [respondCopy] and records each one. Reads are not a send, so they throw.
///
/// The entry writes answer a [GameCollection], which the fake wraps with no
/// copies: a test that needs an entry with copies answers [respondCopy] for
/// the copy, and reads the entry's copies from the local store.
class FakeCollectionRemote implements GameCollectionRemoteDataSource {
  FakeCollectionRemote(this.respond, {this.respondCopy = _serverCopy});

  /// Swappable mid-test, so a server can change its answer.
  FutureOr<GameCollection> Function(CollectionWrite write) respond;

  /// The answer to [addCopy] and [removeCopy], swappable mid-test. It may
  /// throw, as a server refusal does. By default the server answers a copy
  /// with no more than its id.
  FutureOr<CollectionCopy> Function(CopyWrite write) respondCopy;

  final List<CollectionWrite> writes = [];

  /// Every [addCopy] and [removeCopy] the sender made, in order.
  final List<CopyWrite> copyWrites = [];

  static CollectionCopy _serverCopy(CopyWrite write) =>
      CollectionCopy(id: write.copyId ?? 'copy-server');

  Future<CollectionEntrySnapshot> _write(CollectionWrite write) async {
    writes.add(write);
    return CollectionEntrySnapshot(
      entry: await respond(write),
      copies: const [],
    );
  }

  Future<CollectionCopy> _writeCopy(CopyWrite write) async {
    copyWrites.add(write);
    return respondCopy(write);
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
    required PartialDate removedOn,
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
