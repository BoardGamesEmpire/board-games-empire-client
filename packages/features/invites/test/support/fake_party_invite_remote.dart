import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// A [PartyInviteRemoteDataSource] whose every answer the test scripts.
///
/// Each method records its call in [calls] and then runs the matching
/// handler. An unscripted call throws [StateError], so a test can't pass by
/// reaching a route it never meant to.
class FakePartyInviteRemote implements PartyInviteRemoteDataSource {
  final List<String> calls = [];

  /// The contexts [decline] and [withdraw] were told, in order.
  final List<InviteContext> contexts = [];

  Future<PaginatedResult<PartyInvite>> Function(int page, int limit)?
  onFetchInbox;
  Future<PaginatedResult<PartyInvite>> Function(
    HouseholdInviteStatus? status,
    int page,
    int limit,
  )?
  onFetchSent;
  Future<InviteAcceptance> Function(String inviteId)? onAccept;
  Future<PartyInvite> Function(String inviteId)? onDecline;
  Future<PartyInvite> Function(String inviteId)? onWithdraw;

  /// Answers every inbox read with [rows] on one page.
  void listing(List<PartyInvite> rows) =>
      onFetchInbox = (_, limit) async => pageOf(rows, limit: limit);

  @override
  Future<PaginatedResult<PartyInvite>> fetchInbox({
    int page = 1,
    int limit = PartyInviteRemoteDataSource.defaultPageSize,
  }) {
    calls.add('fetchInbox($page, $limit)');
    return _run(onFetchInbox, 'fetchInbox')(page, limit);
  }

  @override
  Future<PaginatedResult<PartyInvite>> fetchSent({
    HouseholdInviteStatus? status,
    int page = 1,
    int limit = PartyInviteRemoteDataSource.defaultPageSize,
  }) {
    calls.add('fetchSent(${status?.name}, $page, $limit)');
    return _run(onFetchSent, 'fetchSent')(status, page, limit);
  }

  @override
  Future<InviteAcceptance> accept(String inviteId) {
    calls.add('accept($inviteId)');
    return _run(onAccept, 'accept')(inviteId);
  }

  @override
  Future<PartyInvite> decline(
    String inviteId, {
    required InviteContext context,
  }) {
    calls.add('decline($inviteId)');
    contexts.add(context);
    return _run(onDecline, 'decline')(inviteId);
  }

  @override
  Future<PartyInvite> withdraw(
    String inviteId, {
    required InviteContext context,
  }) {
    calls.add('withdraw($inviteId)');
    contexts.add(context);
    return _run(onWithdraw, 'withdraw')(inviteId);
  }

  static T _run<T extends Function>(T? handler, String name) =>
      handler ?? (throw StateError('$name was not scripted'));
}

/// One page holding [items].
PaginatedResult<T> pageOf<T>(
  List<T> items, {
  int page = 1,
  int limit = PartyInviteRemoteDataSource.defaultPageSize,
  int? total,
  bool hasMore = false,
}) => PaginatedResult(
  items: items,
  meta: PaginationMeta(
    page: page,
    limit: limit,
    total: total ?? items.length,
    totalPages: 1,
    hasMore: hasMore,
  ),
);

/// The API's refusal with [status].
InviteRefusedException refused(
  int status, {
  String? code,
  String? state,
  InviteQuota? quota,
}) => InviteRefusedException(
  'refused',
  statusCode: status,
  code: code,
  state: state,
  quota: quota,
);

/// No usable answer from the API.
InviteTransientException offline() => const InviteTransientException('offline');

/// An invite into [context], sent by [inviterId]: by default `u_other`, to
/// the viewer, `u_me`.
PartyInvite partyInvite(
  String id, {
  required InviteContext context,
  HouseholdInviteStatus status = HouseholdInviteStatus.pending,
  String inviterId = 'u_other',
  String? inviteeName,
  String? inviteeEmail,
  String? message,
}) => PartyInvite(
  id: id,
  status: status,
  inviter: UserSummary(id: inviterId, username: inviterId),
  context: context,
  inviteeName: inviteeName,
  inviteeEmail: inviteeEmail,
  message: message,
  // The test machine's own midday, so the row's local date reads the same
  // in every zone. A UTC midday is the next day from UTC+12 eastward.
  expiresAt: DateTime(2026, 10, 26, 12),
  createdAt: DateTime.utc(2026, 10, 19),
);

/// An invite to join the household `hh_9`, Sunday Crew, as a member.
PartyInvite householdInvite(
  String id, {
  HouseholdInviteStatus status = HouseholdInviteStatus.pending,
}) => partyInvite(
  id,
  status: status,
  context: const HouseholdInviteContext(
    householdId: 'hh_9',
    householdName: 'Sunday Crew',
    role: HouseholdRole.householdMember,
  ),
);

/// An invite to attend the event `e1`, Game night, as a participant.
PartyInvite eventInvite(
  String id, {
  HouseholdInviteStatus status = HouseholdInviteStatus.pending,
}) => partyInvite(
  id,
  status: status,
  context: const EventInviteContext(
    eventId: 'e1',
    eventTitle: 'Game night',
    role: EventRole.participant,
  ),
);

/// An invite of a `type` this client does not know.
PartyInvite unknownInvite(String id) =>
    partyInvite(id, context: const UnknownInviteContext(type: 'Campaign'));

/// What accepting [invite] answers: the household or the event it joined.
InviteAcceptance acceptanceOf(PartyInvite invite) {
  final accepted = invite.copyWith(status: HouseholdInviteStatus.accepted);
  return switch (invite.context) {
    HouseholdInviteContext(:final householdId) => JoinedHousehold(
      accepted,
      householdId!,
    ),
    EventInviteContext(:final eventId) => JoinedEvent(accepted, eventId),
    UnknownInviteContext(:final type) => throw StateError(
      'No acceptance for a $type invite',
    ),
  };
}
