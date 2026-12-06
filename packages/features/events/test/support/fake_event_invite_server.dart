import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// The server an event's invites are written and read on (#1119), whose
/// every answer the test scripts: the event's own routes, and the withdraw,
/// which is the party invite route an inviter takes their own invite back
/// through.
///
/// One fake for both sources, so [calls] holds every request in the order
/// the bloc sent it. Each method records its call and then runs the
/// matching handler. An unscripted call throws [StateError], so a test can't
/// pass by reaching a route it never meant to, and so does every party
/// invite route the event screen never uses.
class FakeEventInviteServer
    implements EventInviteRemoteDataSource, PartyInviteRemoteDataSource {
  final List<String> calls = [];

  /// The drafts [send] was given, in order.
  final List<EventInviteDraft> drafts = [];

  /// The contexts [withdraw] was told, in order.
  final List<InviteContext> contexts = [];

  Future<PartyInvite> Function(String eventId, EventInviteDraft draft)? onSend;
  Future<PaginatedResult<PartyInvite>> Function(
    HouseholdInviteStatus? status,
    int page,
    int limit,
  )?
  onFetch;
  Future<PartyInvite> Function(String inviteId)? onRevoke;
  Future<PartyInvite> Function(String inviteId)? onWithdraw;

  /// Answers every list read with [rows] on one page.
  void listing(List<PartyInvite> rows) =>
      onFetch = (_, page, limit) async =>
          invitePageOf(rows, page: page, limit: limit);

  /// The list reads sent, as their `calls` entries.
  List<String> get reads =>
      calls.where((c) => c.startsWith('fetchEventInvites')).toList();

  /// Every call but the list reads.
  List<String> get writes =>
      calls.where((c) => !c.startsWith('fetchEventInvites')).toList();

  @override
  Future<PartyInvite> send(String eventId, EventInviteDraft draft) {
    calls.add('send($eventId, ${draft.userId})');
    drafts.add(draft);
    return _run(onSend, 'send')(eventId, draft);
  }

  @override
  Future<PaginatedResult<PartyInvite>> fetchEventInvites(
    String eventId, {
    HouseholdInviteStatus? status,
    int page = 1,
    int limit = EventInviteRemoteDataSource.defaultPageSize,
  }) {
    calls.add('fetchEventInvites($eventId, ${status?.name}, $page, $limit)');
    return _run(onFetch, 'fetchEventInvites')(status, page, limit);
  }

  @override
  Future<PartyInvite> revoke(String eventId, String inviteId) {
    calls.add('revoke($eventId, $inviteId)');
    return _run(onRevoke, 'revoke')(inviteId);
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

  @override
  Future<PaginatedResult<PartyInvite>> fetchInbox({
    int page = 1,
    int limit = PartyInviteRemoteDataSource.defaultPageSize,
  }) => _unused('fetchInbox');

  @override
  Future<PaginatedResult<PartyInvite>> fetchSent({
    HouseholdInviteStatus? status,
    int page = 1,
    int limit = PartyInviteRemoteDataSource.defaultPageSize,
  }) => _unused('fetchSent');

  @override
  Future<InviteAcceptance> accept(String inviteId) => _unused('accept');

  @override
  Future<PartyInvite> decline(
    String inviteId, {
    required InviteContext context,
  }) => _unused('decline');

  Never _unused(String name) {
    calls.add(name);
    throw StateError('$name is not a route the event screen uses');
  }

  static T _run<T extends Function>(T? handler, String name) =>
      handler ?? (throw StateError('$name was not scripted'));
}

/// One page of an event's invites holding [items].
PaginatedResult<PartyInvite> invitePageOf(
  List<PartyInvite> items, {
  int page = 1,
  int limit = EventInviteRemoteDataSource.defaultPageSize,
  bool hasMore = false,
}) => PaginatedResult(
  items: items,
  meta: PaginationMeta(
    page: page,
    limit: limit,
    total: items.length,
    totalPages: hasMore ? page + 1 : page,
    hasMore: hasMore,
  ),
);

/// The API's refusal with [status], and [code] and [state] when the body
/// carries them.
InviteRefusedException inviteRefused(
  int status, {
  String? code,
  String? state,
}) => InviteRefusedException(
  'refused',
  statusCode: status,
  code: code,
  state: state,
);

/// No usable answer from the API.
InviteTransientException inviteOffline() =>
    const InviteTransientException('offline');

/// The event the invites in these tests are to: `e1`, Game night.
const String inviteEventId = 'e1';

/// An invite to [inviteEventId] as a participant, sent by [inviterId] to
/// `Invitee <id>`.
PartyInvite eventInviteRow(
  String id, {
  required String inviterId,
  HouseholdInviteStatus status = HouseholdInviteStatus.pending,
}) => PartyInvite(
  id: id,
  status: status,
  inviter: UserSummary(id: inviterId, username: inviterId),
  context: const EventInviteContext(
    eventId: inviteEventId,
    eventTitle: 'Game night',
    role: EventRole.participant,
  ),
  inviteeName: 'Invitee $id',
  expiresAt: DateTime(2026, 12, 11, 12),
  createdAt: DateTime.utc(2026, 12, 4),
);
