import 'package:meta/meta.dart';
import 'package:models/domain.dart';

import 'package:network_interface/src/household_invite_remote_data_source.dart'
    show HouseholdInviteRemoteDataSource, InviteQuota;
import 'package:network_interface/src/paginated_result.dart';

/// What accepting an invite made of the caller: a member of a household, or
/// an attendee of an event (#1118).
///
/// The server's accept answer names its context only through what the
/// accept created, so the id is read from there: `member.householdId` or
/// `attendee.eventId`.
@immutable
sealed class InviteAcceptance {
  const InviteAcceptance(this.invite);

  /// The invite, now accepted.
  final PartyInvite invite;
}

/// The caller joined the household [householdId].
final class JoinedHousehold extends InviteAcceptance {
  const JoinedHousehold(super.invite, this.householdId);

  final String householdId;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is JoinedHousehold &&
          other.invite == invite &&
          other.householdId == householdId;

  @override
  int get hashCode => Object.hash(JoinedHousehold, invite, householdId);

  @override
  String toString() =>
      'JoinedHousehold(householdId: $householdId, invite: ${invite.id})';
}

/// The caller now attends the event [eventId].
final class JoinedEvent extends InviteAcceptance {
  const JoinedEvent(super.invite, this.eventId);

  final String eventId;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is JoinedEvent &&
          other.invite == invite &&
          other.eventId == eventId;

  @override
  int get hashCode => Object.hash(JoinedEvent, invite, eventId);

  @override
  String toString() => 'JoinedEvent(eventId: $eventId, invite: ${invite.id})';
}

/// Remote data source for a party's side of an invite of any kind: the
/// invites the caller received or sent, and accepting, declining or
/// withdrawing one (#1118, #511).
///
/// Online-only, like [HouseholdInviteRemoteDataSource]: nothing here is
/// stored on the device. Each row says what it is an invite to, as its
/// [PartyInvite.context]. A kind this client does not know yet is kept as an
/// `UnknownInviteContext` rather than failing the page.
///
/// Implementations run over a **per-server** authenticated transport: the
/// injected client carries the base URL and the session.
///
/// ## Wire contract
///
/// Backend `libs/api/party-invite`, under the `api` global prefix:
///
/// | Method | Path | Answer |
/// |---|---|---|
/// | [fetchInbox] | `GET /api/invites` | `{ invites, pagination }` |
/// | [fetchSent] | `GET /api/invites/sent` | `{ invites, pagination }` |
/// | [accept] | `POST /api/invites/:id/accept` | `{ message, type, invite, member }` or `{ message, type, invite, attendee }` |
/// | [decline] | `POST /api/invites/:id/decline` | `{ message, invite }` |
/// | [withdraw] | `POST /api/invites/:id/withdraw` | `{ message, invite }` |
///
/// Each row carries its `type`, `Household` or `Event`, and the matching
/// `household { id, name }` or `event { id, title }`. A single invite's
/// answer carries neither object: the server leaves a context's id out of
/// what it answers one party with. So an accept reads the id from what it
/// created, and [decline] and [withdraw] are told the context of the row
/// they act on.
///
/// The inbox holds pending, unexpired invites to the caller: into a live
/// household they are not in, or to a live event they do not attend. The
/// sent list holds the caller's open and expired invites, or one status
/// when asked, judged as it stands now.
///
/// ## Failure classification
///
/// As [HouseholdInviteRemoteDataSource]'s, with this family's types. Every
/// transport failure is wrapped as an [InviteRemoteException]:
///
/// - [InviteRefusedException]: a 400, 402, 403, 409 or 410 carrying the
///   API's error envelope, or such a 404 from a route naming one invite. It
///   keeps the body's `code` when there is one, and a 402's [InviteQuota].
/// - [InviteTransientException]: no response, 401, 407, 408, 429, every
///   5xx, a 409 saying `retryable: true`, a 403 or 404 without the envelope,
///   and an enveloped 404 from the inbox or the sent list.
/// - [InvitePermanentException]: any other 4xx, and a 2xx whose body cannot
///   be read as the contract above.
///
/// A caller words a refusal from its status, its `code` and its quota, and
/// never shows the body's `message`, which the server translates.
///
/// A call that cannot produce a valid request throws [ArgumentError]
/// unwrapped: an empty invite id, a page below 1 or starting past row 100000,
/// a limit out of range, or a status filter of
/// [HouseholdInviteStatus.unknown].
abstract class PartyInviteRemoteDataSource {
  /// The page size the screens ask for.
  static const int defaultPageSize = 25;

  /// The backend's `limit` ceiling for invite lists. A larger limit is a 400,
  /// not clamped.
  static const int maxPageSize = 100;

  /// One page of the pending invites sent to the caller, of every kind,
  /// newest first.
  Future<PaginatedResult<PartyInvite>> fetchInbox({
    int page = 1,
    int limit = defaultPageSize,
  });

  /// One page of the invites the caller sent, of every kind, newest first:
  /// open and expired ones, or those with [status] when it is given.
  Future<PaginatedResult<PartyInvite>> fetchSent({
    HouseholdInviteStatus? status,
    int page = 1,
    int limit = defaultPageSize,
  });

  /// Accepts a pending invite sent to the caller, joining its household or
  /// its event.
  Future<InviteAcceptance> accept(String inviteId);

  /// Declines an invite sent to the caller.
  ///
  /// [context] is the context of the row being declined, which the answer
  /// keeps: the server's answer leaves it out.
  Future<PartyInvite> decline(
    String inviteId, {
    required InviteContext context,
  });

  /// Withdraws an invite the caller sent.
  ///
  /// [context] is the context of the row being withdrawn, which the answer
  /// keeps: the server's answer leaves it out.
  Future<PartyInvite> withdraw(
    String inviteId, {
    required InviteContext context,
  });
}

/// Base class for every party invite remote failure.
sealed class InviteRemoteException implements Exception {
  const InviteRemoteException(this.message, {this.statusCode, this.cause});

  /// A description for logs. Never shown to the user.
  final String message;

  /// The HTTP status, when the failure carried a response.
  final int? statusCode;

  /// The underlying error, when there was one.
  final Object? cause;

  @override
  String toString() =>
      // toString names the concrete subclass, so it needs the runtime type.
      // ignore: no_runtimetype_tostring
      '$runtimeType(message: $message, statusCode: $statusCode)';
}

/// The API refused the request: a 4xx carrying its error envelope.
/// [statusCode] is always set.
final class InviteRefusedException extends InviteRemoteException {
  const InviteRefusedException(
    super.message, {
    required int super.statusCode,
    this.code,
    this.state,
    this.quota,
    super.cause,
  });

  /// The body's `code`, such as `MEMBER_INVITES_OFF`, when it carries one.
  final String? code;

  /// The body's `state`, when it carries one: the invite's status, such as
  /// `Expired`, beside a 409's `INVITE_NOT_OUTSTANDING`.
  final String? state;

  /// A 403 saying the event's policy does not let participants invite
  /// (#1119).
  static const String memberInvitesOff = 'MEMBER_INVITES_OFF';

  /// A 402 saying a daily invite quota is used up (#1119). Its [quota] names
  /// which.
  static const String quotaExceeded = 'QUOTA_EXCEEDED';

  /// A 409 saying the invite is no longer outstanding: it was answered,
  /// withdrawn, revoked or has expired (#1119).
  static const String inviteNotOutstanding = 'INVITE_NOT_OUTSTANDING';

  /// Which limit a 402 hit, when its body says.
  final InviteQuota? quota;
}

/// The server refused the request in a way the API's contract does not
/// describe, and sending it again will not change that.
final class InvitePermanentException extends InviteRemoteException {
  const InvitePermanentException(
    super.message, {
    super.statusCode,
    super.cause,
  });
}

/// The request did not get an answer from the API that says anything about
/// it. Trying again later may work.
final class InviteTransientException extends InviteRemoteException {
  const InviteTransientException(
    super.message, {
    super.statusCode,
    super.cause,
  });
}
