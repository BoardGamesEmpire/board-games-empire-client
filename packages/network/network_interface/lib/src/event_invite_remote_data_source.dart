import 'package:models/domain.dart';

import 'package:network_interface/src/household_invite_remote_data_source.dart'
    show InviteQuota;
import 'package:network_interface/src/paginated_result.dart';
import 'package:network_interface/src/party_invite_remote_data_source.dart'
    show
        InvitePermanentException,
        InviteRefusedException,
        InviteTransientException;
import 'package:network_interface/src/server_string_length.dart';

/// What the invite form submits for an event: one person, the role offered
/// and an optional note (#1119).
///
/// Normalises and validates in its constructor, so a draft that exists is
/// one the server's validation accepts in shape:
///
/// - [userId] is not empty.
/// - [role] is one an invite may offer. The host belongs to whoever created
///   the event, and [EventRole.unknown] has no wire name.
/// - [message] is trimmed, and stored as null when nothing is left. A null
///   one is left out of the request, and the server stores no message. The
///   server neither trims nor drops an empty one itself: it would keep `''`
///   as sent. It is at most [maxMessageLength] long, counted after trimming
///   and the server's way: see [serverStringLength].
///
/// Throws [ArgumentError] otherwise. Whether the sender may offer [role] is
/// the server's to decide: a role above participant needs a grant that only
/// the event's host or co-host, or an owner or admin of its household, have,
/// and its refusal is an [InviteRefusedException].
final class EventInviteDraft {
  EventInviteDraft({
    required this.userId,
    this.role = EventRole.participant,
    String? message,
  }) : message = _trimmed(message) {
    if (userId.isEmpty) {
      throw ArgumentError.value(userId, 'userId', 'empty user id');
    }
    if (role == EventRole.host || role == EventRole.unknown) {
      throw ArgumentError.value(role, 'role', 'not a role an invite offers');
    }
    final text = this.message;
    if (text != null && serverStringLength(text) > maxMessageLength) {
      throw ArgumentError.value(
        serverStringLength(text),
        'message',
        'longer than $maxMessageLength characters',
      );
    }
  }

  /// The server's `@MaxLength` on `message`.
  static const int maxMessageLength = 1000;

  /// The user invited.
  final String userId;

  /// The role the invitee attends with once they accept.
  final EventRole role;

  /// The note to the invitee, or null for none.
  final String? message;

  static String? _trimmed(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }
}

/// Remote data source for the host's side of an event's invites: sending
/// one, reading the open ones and revoking one (#1119).
///
/// Online-only, like `PartyInviteRemoteDataSource`: nothing here is stored on
/// the device. The invitee's side, and an inviter taking back their own
/// invite, are that source's `accept`, `decline` and `withdraw`.
///
/// Every invite answered is a `PartyInvite` whose context is the event the
/// call named: the event routes leave `event` out of what they answer.
///
/// Implementations run over a **per-server** authenticated transport: the
/// injected client carries the base URL and the session.
///
/// ## Wire contract
///
/// Backend `libs/api/event/src/lib/invite`, under the `api` global prefix:
///
/// | Method | Path | Answer |
/// |---|---|---|
/// | [send] | `POST /api/events/:eventId/invites` | `{ message, invite }` |
/// | [fetchEventInvites] | `GET /api/events/:eventId/invites` | `{ invites, pagination }` |
/// | [revoke] | `POST /api/events/:eventId/invites/:inviteId/revoke` | `{ message, invite }` |
///
/// The list holds the invites still open and those that expired unanswered,
/// newest first, or one status when asked, judged as it stands now. It
/// carries the role offered, the inviter and the invitee's name, and never
/// the message. Only a host, a co-host, or an owner or admin of the event's
/// household may list or revoke. [revoke] cancels an open invite someone else
/// sent. One the caller sent themselves is refused, and withdrawn through
/// `PartyInviteRemoteDataSource.withdraw`.
///
/// ## Failure classification
///
/// As `PartyInviteRemoteDataSource`'s. Every transport failure is wrapped as
/// an `InviteRemoteException`:
///
/// - [InviteRefusedException]: a 400, 402, 403, 409 or 410 carrying the
///   API's error envelope, or such a 404 from [send] or [revoke], which name
///   the event, the user or the invite that is gone. It keeps the body's
///   `code`: for [send], [InviteRefusedException.memberInvitesOff] on a 403,
///   and on a 409 the user already attending or already invited; for
///   [revoke], [InviteRefusedException.inviteNotOutstanding] on a 409. A 402
///   keeps its [InviteQuota].
/// - [InviteTransientException]: no response, 401, 407, 408, 429, every
///   5xx, a 409 saying `retryable: true`, a 403 or 404 without the
///   envelope, and an enveloped 404 from [fetchEventInvites]: a deleted
///   event and a server without the route cannot be told apart.
/// - [InvitePermanentException]: any other 4xx, and a 2xx whose body cannot
///   be read as the contract above.
///
/// A caller words a refusal from its status, its `code` and its quota, and
/// never shows the body's `message`, which the server translates.
///
/// A call that cannot produce a valid request throws [ArgumentError]
/// unwrapped: an empty event or invite id, a page below 1 or starting past
/// row 100000, a limit out of range, or a status filter of
/// [HouseholdInviteStatus.unknown].
abstract class EventInviteRemoteDataSource {
  /// The page size the screens ask for.
  static const int defaultPageSize = 25;

  /// Invites one person to [eventId] as [draft] says. The invite answered is
  /// `Pending`.
  Future<PartyInvite> send(String eventId, EventInviteDraft draft);

  /// One page of the invites to [eventId] that are still open or expired
  /// unanswered, newest first, or those with [status] when it is given.
  Future<PaginatedResult<PartyInvite>> fetchEventInvites(
    String eventId, {
    HouseholdInviteStatus? status,
    int page = 1,
    int limit = defaultPageSize,
  });

  /// Revokes the open invite [inviteId] to [eventId] that someone else sent.
  Future<PartyInvite> revoke(String eventId, String inviteId);
}
