import 'package:meta/meta.dart';
import 'package:models/domain.dart';

import 'package:network_interface/src/games_remote_data_source.dart';
import 'package:network_interface/src/paginated_result.dart';

/// One household from the list endpoint, with the members it embeds.
///
/// The two travel together because the server sends them together: the list
/// include carries each household's full member roster, and discarding it
/// would mean a second round trip for data already in hand. They stay
/// **separate values** rather than a members field on [Household] because the
/// repository caches them into separate tables through separate writers
/// (`cacheHousehold` / `cacheMembers`), and the return shape should match that
/// seam rather than the wire's nesting.
typedef HouseholdWithMembers = ({
  Household household,
  List<HouseholdMember> members,
});

/// A sample of the games in the caller's households, and how many there are
/// altogether (#615).
///
/// `gameCount` counts the whole pool, not the sample, so it is at least the
/// sample's length. A game several members own is one game in both.
typedef GamePoolSample = ({List<GameSummary> games, int gameCount});

/// Remote data source for household reads and writes against a BGE server.
///
/// The first domain REST client (P4, #39). Implementations run over a
/// **per-server** authenticated transport — the injected client carries
/// the base URL (path-prefix deployments included) and attaches the
/// session the endpoints require; this interface adds no auth handling
/// of its own.
///
/// ## Scope today: create + list + update + delete + restore + game pool
///
/// [createHousehold] (#39), [fetchHouseholds] (#266), [updateHousehold]
/// (#476), [deleteHousehold] (#477), [restoreHousehold] (#413),
/// [fetchRestorableHouseholds] (#461), [fetchGamePoolSample] (#615) and
/// [fetchGamePool] (#492).
/// Membership changes have their own online-only source,
/// `HouseholdMemberRemoteDataSource` (#122).
///
/// ## Failure classification
///
/// Every failure is wrapped as a [HouseholdRemoteException] — callers never
/// see a raw transport exception — split into:
///
/// - [HouseholdRemoteTransientException] (**retryable**): connection errors,
///   timeouts, 401 (a session can expire mid-flight), 408, 429, all 5xx, any
///   failure without a response status, and the four 4xx the rules below
///   carve out — every 404, every 407, a 403 without the API's error
///   envelope, and a 409 whose body says `retryable: true`. The caller should
///   keep the queued create operation for a later retry.
/// - [HouseholdRemotePermanentException]: 400 (validation), every 4xx the
///   four rules below do not carve out, and a 2xx whose body can't be parsed
///   — retrying cannot succeed.
/// - [HouseholdNotFoundException]: a 404 from [updateHousehold],
///   [deleteHousehold], [restoreHousehold] or [fetchGamePool] that carries the
///   API's error envelope. Permanent: the household is gone. These are the
///   per-route clauses, and the 404 rule below says why only these routes have
///   them.
/// - [HouseholdAlreadyLiveException]: a 409 from [restoreHousehold] that
///   carries the API's error envelope and does not say `retryable: true`.
///   Permanent: there is nothing to restore.
///
/// The governing question is not "did this fail" but **"will the same request
/// fail the same way again?"**, because that is what the drain acts on. So the
/// bar for permanent is evidence that the household API itself rejected the
/// request — not merely that something did. Four 4xx answers do not clear it:
///
/// **No 404 from a fixed household route is permanent** (#297). The list, the
/// restorable list and the create routes are fixed server-side, so a 404 from
/// any of them reports a routing or deployment fault — a misrouted path
/// prefix, an API not yet deployed, a proxy answering for it — rather than an
/// answer about households. None has a 404 that could mean "this row is
/// gone".
///
/// On [fetchHouseholds] the cost of getting this wrong is a hydrate that
/// ends for the life of the process, including after the server is fixed
/// (#266). On [createHousehold] it is worse, and is why the rule is not
/// per-route: a permanent classification **parks the queued create**
/// (#121), so it stops retrying and waits for someone to retry or discard it
/// by hand (#190), over a failure a later retry would have survived.
///
/// **407 is never permanent** (#350). It is defined to come from a proxy, and
/// no household route emits one, so it says the request did not reach the
/// application. (511 needs no rule of its own — it is a 5xx.)
///
/// **403 is permanent only when the body carries the API's own error
/// envelope** (#350). Unlike 404, the envelope discriminates here: Nest
/// answers an unmatched route with a 404 carrying that envelope, but does not
/// answer one with a 403 — so an envelope-free 403 was written by a proxy or
/// WAF in front of the API, not by the application refusing the caller.
///
/// **A 409 whose body says `retryable: true` is never permanent** (#431). The
/// backend sends it for a deadlock that outlived its own retry: two writers
/// wanted the same rows and Postgres aborted one. Nothing about the request
/// was wrong, so the same request is expected to succeed. Every other 409 is
/// the application rejecting the request and stays permanent, except the
/// restore's enveloped one, which says the household is live (below).
///
/// Implementations must not gate the **404** rule on the API's own error
/// envelope for those routes.
/// A 404 needs that envelope before it can be read as a statement about a
/// *row* (see `GameCollectionRemoteDataSource`), but the list and the create
/// have no such reading, and Nest answers an unmatched route with the same
/// envelope — so an envelope-gated rule would still call a partial deploy a
/// rejection.
///
/// **A 404 from [updateHousehold], [deleteHousehold], [restoreHousehold] or
/// [fetchGamePool] that carries the envelope is [HouseholdNotFoundException]**
/// (#476, #477, #413, #492). Those routes name a household by id, and the
/// server answers 404 when it is unknown or deleted (or, for the restore, when
/// the caller may not restore it), so they are the household routes whose 404
/// can be about a row. The envelope is the minimum bar for that reading, and a
/// 404 without it stays transient, as everywhere else. The envelope is not
/// proof: Nest's route-not-found carries it too, so a server without the route
/// reads as "gone". That is accepted because none of them is queued. A misread
/// of an edit, a delete or a restore costs the user one message and a refresh.
/// A misread of the game pool read costs only that household's cached game
/// pool, which the next successful read restores, not a parked operation. A
/// queued caller of any of them would have to weigh it again.
///
/// **A 409 from [restoreHousehold] that carries the envelope is
/// [HouseholdAlreadyLiveException]** (#413). The server answers it when the
/// household is not deleted and the caller can read it, so the restore has
/// nothing to do. A 409 saying `retryable: true` is the deadlock rule above,
/// not this. No other household route gives a 409 that reading.
abstract class HouseholdRemoteDataSource {
  /// The server's `limit` ceiling for the household list. A larger `limit`
  /// is **rejected with a 400**, not clamped.
  static const int maxPageSize = 100;

  /// The server's depth ceiling: `(page - 1) * limit` may not exceed this,
  /// enforced as a validation error on `page`. Exceeding it is a 400, not an
  /// empty page. A household drain will never approach it.
  static const int maxPageDepth = 100000;

  /// The server's length ceiling for [createHousehold]'s `clientRequestId`,
  /// measured after it trims the key. A longer key is a 400.
  static const int maxClientRequestIdLength = 128;

  /// Fetches **one page** of the households the acting user can read, newest
  /// first (`createdAt desc, id desc`), with the members each row embeds.
  ///
  /// Paging is the caller's: this returns the page the server gave and
  /// nothing more. Drain by following [PaginationMeta.hasMore] — never by
  /// inferring the end of the list from a page shorter than [limit].
  ///
  /// [page] is **1-based** and [limit] is capped at [maxPageSize]; both are
  /// validated server-side and a violation is a 400, so implementations throw
  /// [ArgumentError] before the request rather than spending a round trip on
  /// a rejection the caller could have known about locally.
  ///
  /// ### Scope is the caller's membership
  ///
  /// `GET /households` returns the households the caller holds a member row
  /// for, and nothing else, whoever the caller is (backend#417). It used to
  /// widen by role — an admin received every household on the server — and
  /// no longer does. A friend's household is read by id; listing another
  /// user's households (backend#485) and every household (backend#419) are
  /// tracked as surfaces of their own, never a widening of this one. So for
  /// a user session, a cached household missing from the **complete** list
  /// is one the user was removed from or one that was deleted (#268).
  ///
  /// Only a first page with `hasMore: false` is complete. A walk across
  /// pages is not one snapshot: a household removed between two requests
  /// shifts the rest up and can carry a live one past the boundary unseen.
  /// Absence from a walk is something to re-check, never proof.
  ///
  /// Throws [HouseholdRemoteException] (see class doc for classification).
  Future<PaginatedResult<HouseholdWithMembers>> fetchHouseholds({
    int page = 1,
    int limit = maxPageSize,
  });

  /// Fetches **one page** of the deleted households the acting user can still
  /// restore, newest first, each with the roster it had when it was deleted
  /// (#461).
  ///
  /// Wire contract (backend `libs/api/household`): `GET
  /// /api/households/restorable?page=&limit=` → 200 the shared list envelope
  /// with the rows under `households`, each the `GET /api/households` row plus
  /// `restorableUntil`. A household leaves the list when the caller's window
  /// ends, when anyone restores it, or when the caller is denied the restore.
  /// A household deleted by a staff member who is not among its household
  /// owners is never listed.
  ///
  /// [RestorableHousehold.restorableUntil] is null when the caller's window has
  /// no end date, which is **not** [HouseholdDeletion.restorableUntil]'s null
  /// (no undo at all). The server always sends the key, so a row without it is
  /// [HouseholdRemotePermanentException], not a window that never ends.
  ///
  /// Read on demand, never queued and never cached: these rows are not live
  /// households and must not reach the household cache (#413).
  ///
  /// [page] is **1-based** and [limit] is capped at [maxPageSize], with the
  /// depth ceiling [maxPageDepth], all as [fetchHouseholds] has them: a
  /// violation throws [ArgumentError] before any request.
  ///
  /// Like the household list, a 404 is transient whatever it carries: the
  /// route is fixed (see the class doc). Throws [HouseholdRemoteException] for
  /// every failure of the request itself.
  Future<PaginatedResult<RestorableHousehold>> fetchRestorableHouseholds({
    int page = 1,
    int limit = maxPageSize,
  });

  /// Creates a household on the server.
  ///
  /// Wire contract (backend `libs/api/household`): `POST /api/households`
  /// `{ name, clientRequestId, description?, image?, reach? }` → 201
  /// `{ message, household }`. The creator becomes `HouseholdOwner`
  /// server-side. [reach] travels as its enum name; left out, the server
  /// applies its default, `Private`. It is never sent as null, which the
  /// server refuses, and never as [Reach.unknown], which has no name. A
  /// create names no language: that is set afterwards, with [updateHousehold]
  /// (#123). The server assigns the id (the create DTO has no id field), so
  /// the returned [Household] carries the canonical id the caller reconciles
  /// onto its optimistic row.
  ///
  /// The returned [Household] has `isDirty` / `isLocalOnly` `false` — it is
  /// the server's confirmed state.
  ///
  /// ### [clientRequestId] makes the create idempotent
  ///
  /// The server keeps at most one household per user per key (backend#210).
  /// A create carrying a key it has already seen creates nothing: it returns
  /// the household the first one made, **ignoring the repeat's payload**
  /// beyond validating it, so a retry that changed the name gets the
  /// original back, not the change. That holds even if the household has
  /// since been deleted, and the returned [Household] then has `deletedAt`
  /// set. Keys never expire.
  ///
  /// So pass the queued create's `localId`, the same value on every attempt
  /// at one create: then a response lost in transit cannot turn the retry
  /// into a second household. A key minted per attempt defeats the guarantee
  /// without failing anything. The parameter is required so that no caller
  /// can omit it (#131).
  ///
  /// The server trims the key, then rejects it with a 400 if it is empty or
  /// longer than [maxClientRequestIdLength]. A 400 is permanent, and a
  /// permanent create is parked on its first attempt (#121), so
  /// implementations throw [ArgumentError] before the request instead. That
  /// keeps a caller's bug out of the server's verdicts: the sender counts it
  /// as a client fault, retried on a cooldown rather than parked (#131).
  /// Like the paging checks on [fetchHouseholds], that error is not a
  /// [HouseholdRemoteException] and sits outside the class doc's
  /// classification. A cuid2 `localId` never trips it.
  ///
  /// A server older than backend#210 rejects the unknown field, so every
  /// create against one is a 400 — permanent, so every create is parked
  /// (#121). That is unsupported rather than handled: the backend has no
  /// releases, so no supported build predates the key.
  ///
  /// Throws [ArgumentError] for a key the server would reject or a [reach]
  /// of [Reach.unknown], and [HouseholdRemoteException] for every failure of
  /// the request itself (see class doc for classification).
  Future<Household> createHousehold({
    required String name,
    required String clientRequestId,
    String? description,
    String? image,
    Reach? reach,
  });

  /// Changes a household's name, description, member invite policy, reach,
  /// language or game pool reach.
  ///
  /// Wire contract (backend `libs/api/household`): `PATCH
  /// /api/households/:id` with only the fields [update] names → 200
  /// `{ message, household }`, the household with its settings. The policy
  /// and the game pool reach travel nested, as `{ settings: {
  /// memberInvitePolicy, gamePoolReach } }`; the reach travels as `reach`, and
  /// the language as `language`, its BCP 47 tag (#123). A cleared description
  /// is sent as `description: null`, which the server stores as cleared;
  /// every other field it leaves out is left alone.
  ///
  /// The answer carries `languageTagId` and no `languageTag` object, so when
  /// [update] set the language and the answer names its id, the returned
  /// [Household] carries the language [update] sent.
  ///
  /// The returned [Household] is the server's state, with `isDirty` and
  /// `isLocalOnly` `false`. Callers cache it.
  ///
  /// Not queued (#476): the caller sends it and shows the answer, so a
  /// failure is the user's to retry.
  ///
  /// Throws [ArgumentError] before any request when [update] changes
  /// nothing, which the server answers with a 400, or when [householdId] is
  /// empty. Throws [HouseholdNotFoundException] for a 404 carrying the API's
  /// error envelope, and [HouseholdRemoteException] for every other failure
  /// (see class doc for classification). A 403 is the server refusing this
  /// user the edit.
  Future<Household> updateHousehold(String householdId, HouseholdUpdate update);

  /// Deletes a household: it disappears from every read but the restorable
  /// list, and its owners can restore it for a while (#477).
  ///
  /// Wire contract (backend `libs/api/household`): `DELETE
  /// /api/households/:id` → 200 `{ message, household, restorableUntil }`. The
  /// roster and the game shares are kept, and pending invites are revoked,
  /// which a restore does not bring back. `restorableUntil` is an ISO timestamp
  /// 30 days on when one of the household's owners deleted it, and null when
  /// this caller has no undo: a delete by server staff, or one by a caller an
  /// operator denied the restore.
  ///
  /// Not queued (#122): the caller sends it and shows the answer, so a failure
  /// is the user's to retry.
  ///
  /// A 2xx whose body is a JSON object is a delete done, whatever the object
  /// holds: the household in it is not read, and a `restorableUntil` that is
  /// absent or not a timestamp reads as null, which offers no undo. A failure
  /// there would tell the user a delete the server made did not happen.
  ///
  /// Throws [ArgumentError] before any request when [householdId] is empty,
  /// `.` or `..`. Throws [HouseholdNotFoundException] for a 404 carrying the
  /// API's error envelope: the household is unknown or already deleted. A 403
  /// carrying it is [HouseholdRemotePermanentException]: the caller may not
  /// delete it. Every other failure is classified as the class doc says.
  Future<HouseholdDeletion> deleteHousehold(String householdId);

  /// Restores a deleted household, with its roster as it was (#413).
  ///
  /// Wire contract (backend `libs/api/household`): `POST
  /// /api/households/:id/restore` → 200 `{ message, household }`. The owners
  /// may restore until the `restorableUntil` the delete gave, and server staff
  /// at any time. Invites the delete revoked stay revoked.
  ///
  /// A 2xx whose body is a JSON object is a restore done, as with
  /// [deleteHousehold]. The household in it is not read: the caller refreshes
  /// the cache after a restore, which brings it.
  ///
  /// Not queued (#413): the caller sends it and shows the answer.
  ///
  /// Throws [ArgumentError] before any request when [householdId] is empty,
  /// `.` or `..`. Throws [HouseholdNotFoundException] for a 404 carrying the
  /// API's error envelope: nothing this caller may restore, because the id is
  /// unknown, the window has lapsed or the caller is not an owner. Throws
  /// [HouseholdAlreadyLiveException] for a 409 carrying it: the household is
  /// live, which for a retry of a restore whose answer was lost means the
  /// restore already succeeded. Every other failure is classified as the class
  /// doc says.
  Future<void> restoreHousehold(String householdId);

  /// A random sample of the games the caller's household members share with
  /// their households, and the count of all of them (#615).
  ///
  /// Wire contract (backend `libs/api/household` at `c8f42b83`): `GET
  /// /api/households/game-pool/random?size=` → 200 `{ games, gameCount }`.
  /// The pool is every collection entry whose owner has sharing on in a
  /// household the caller is in and has not excluded there, so it includes
  /// the caller's own shared entries. A game several members own is in it
  /// once, and a game the caller cannot open is left out. With no household
  /// the server answers 200 with no games and a `GamePoolSample.gameCount`
  /// of 0, which is a sample like any other, not a failure.
  ///
  /// Each game is a [GameSummary]: the id, the title and the thumbnail. The
  /// server's description is dropped, because nothing here shows it. Ask
  /// again for a different sample; the server never caches one.
  ///
  /// [size] must be in `1..GamesRemoteDataSource.maxSampleSize`, which the
  /// server enforces with a 400, so a size outside it throws [ArgumentError]
  /// before any request. A response with no `gameCount`, or one that is not
  /// a whole number, is [HouseholdRemotePermanentException].
  ///
  /// Like the other reads, a 404 is transient whatever it carries: the route
  /// is fixed (see the class doc). Throws [HouseholdRemoteException] for
  /// every failure of the request itself.
  Future<GamePoolSample> fetchGamePoolSample({
    int size = GamesRemoteDataSource.defaultSampleSize,
  });

  /// One household's whole game pool: every game its members share with it,
  /// each with the owners the caller can see (#492).
  ///
  /// Wire contract (backend `libs/api/household` at `3bfa6f601`): `GET
  /// /api/households/:id/games?page=&limit=` → 200 the shared list envelope
  /// with the rows under `games`, ordered by title and then id. A row is a
  /// game and its `owners`, one per collection entry that puts it in the game
  /// pool, so a member who owns it on two platforms is named twice. Members
  /// and guests read it, and so do friends of a member when the household's
  /// `gamePoolReach` is `Friends`; a friend sees only the entries they could
  /// already read.
  ///
  /// This reads **every page** at [maxPageSize], and returns each game once,
  /// by `gameId`, in the order first read. Pages are offsets into a live
  /// list, so a game added mid-read can shift one already read onto the next
  /// page, which repeats it: the first is kept. A game removed mid-read can
  /// pull one onto a page already read, which the read then misses until the
  /// next one. A page that says there is more past its own last page, or adds
  /// no game not already read, contradicts itself and is
  /// [HouseholdRemotePermanentException], as a page the read cannot map is.
  ///
  /// [cancelled] stops the read: the request that is out fails, and no later
  /// page is sent. It fails as [HouseholdRemoteTransientException].
  ///
  /// The path names one household, so a 404 that carries the API's error
  /// envelope is [HouseholdNotFoundException]: the household is gone, or the
  /// server's reading of it as unknown. The read is never queued, and a
  /// refresh that reads "gone" only clears that household's cached game pool,
  /// which the next successful read restores (see the 404 rule in the class
  /// doc). Any other refusal is classified as
  /// [fetchHouseholds]'s are (see the class doc): a 404 without the envelope
  /// is transient, a 403 with it permanent. Throws [ArgumentError] before any
  /// request for an empty [householdId].
  Future<List<GamePoolGame>> fetchGamePool(
    String householdId, {
    Future<void>? cancelled,
  });
}

/// The server's answer to a delete (#477): how long its owners can undo it.
@immutable
final class HouseholdDeletion {
  const HouseholdDeletion({required this.restorableUntil});

  /// When the undo window ends, in UTC. Null when this caller has no undo: a
  /// delete by server staff, or one by a caller an operator denied the restore
  /// (#413). Null too when the answer gave no time that can be read.
  final DateTime? restorableUntil;
}

/// One row of the restorable list (#461): a deleted household as the server
/// lists it, and when the caller's window to restore it ends.
@immutable
final class RestorableHousehold {
  const RestorableHousehold({
    required this.household,
    required this.restorableUntil,
  });

  /// The household with `deletedAt` set, and the roster it had when it was
  /// deleted.
  final HouseholdWithMembers household;

  /// When the caller's window ends, in UTC. Null when it has no end date: not
  /// [HouseholdDeletion.restorableUntil]'s null, which is no undo at all.
  final DateTime? restorableUntil;
}

/// What [HouseholdRemoteDataSource.updateHousehold] changes.
///
/// Each field is null when the update leaves it alone, so a caller names
/// only what changed. Sending a field that did not change would overwrite
/// whatever another device wrote since the caller read it.
///
/// The constructor refuses a value the server would refuse, with an
/// [ArgumentError]:
///
/// - [name] is trimmed, and must not be blank. The server accepts a blank
///   name (backend#884), so this is the only guard.
/// - [description] and [clearDescription] are not both set.
/// - [memberInvitePolicy] is not [MemberInvitePolicy.unknown], which has no
///   wire name.
/// - [reach] and [gamePoolReach] are not [Reach.unknown], which has none
///   either (#123).
///
/// The server refuses two more, which this class cannot see and so does not
/// check (#123):
///
/// - A [gamePoolReach] wider than the household's reach after the update
///   (the new [reach] when this sets one, else the stored one). Its 400
///   carries [HouseholdErrorCode.gamePoolReachWiderThanHousehold].
/// - A [language] whose tag the server does not know.
final class HouseholdUpdate {
  HouseholdUpdate({
    String? name,
    this.description,
    this.clearDescription = false,
    this.memberInvitePolicy,
    this.reach,
    this.language,
    this.gamePoolReach,
  }) : name = name?.trim() {
    final trimmed = this.name;
    if (trimmed != null && trimmed.isEmpty) {
      throw ArgumentError.value(name, 'name', 'must not be blank');
    }
    if (description != null && clearDescription) {
      throw ArgumentError.value(
        description,
        'description',
        'cannot be set and cleared at once',
      );
    }
    if (memberInvitePolicy == MemberInvitePolicy.unknown) {
      throw ArgumentError.value(
        memberInvitePolicy,
        'memberInvitePolicy',
        'has no wire name',
      );
    }
    if (reach == Reach.unknown) {
      throw ArgumentError.value(reach, 'reach', 'has no wire name');
    }
    if (gamePoolReach == Reach.unknown) {
      throw ArgumentError.value(
        gamePoolReach,
        'gamePoolReach',
        'has no wire name',
      );
    }
  }

  /// The new name, trimmed.
  final String? name;

  /// The new description. To remove it, set [clearDescription] instead.
  final String? description;

  /// Whether the description is removed.
  final bool clearDescription;

  /// The new member invite policy.
  final MemberInvitePolicy? memberInvitePolicy;

  /// The new reach: how far past its members the household reaches.
  final Reach? reach;

  /// The household's new language. It goes on the wire as its BCP 47
  /// [LanguageTagRef.tag]; the rest of the ref says which one was meant, so
  /// the caller can show it once the answer arrives without the object.
  final LanguageTagRef? language;

  /// The new reach of the household's game pool.
  final Reach? gamePoolReach;

  /// True when this changes nothing.
  bool get isEmpty =>
      name == null &&
      description == null &&
      !clearDescription &&
      memberInvitePolicy == null &&
      reach == null &&
      language == null &&
      gamePoolReach == null;
}

/// Base class for all household remote-call failures.
sealed class HouseholdRemoteException implements Exception {
  const HouseholdRemoteException(this.message, {this.statusCode, this.cause});

  final String message;

  /// HTTP status when the failure carried a server response; null for
  /// connection-level faults.
  final int? statusCode;

  /// The underlying error (e.g. a `DioException`), when available.
  final Object? cause;

  @override
  String toString() =>
      // toString names the concrete subclass, so it needs the runtime type.
      // ignore: no_runtimetype_tostring
      '$runtimeType(message: $message, statusCode: $statusCode)';
}

/// A retryable failure — the caller should keep the queued operation and
/// let it retry later. Covers connection errors, timeouts, 401/407/408/429,
/// 5xx, status-less failures, every 404, a 403 that does not carry the API's
/// error envelope, and a 409 whose body says `retryable: true`.
///
/// The 404, 407, 403 and 409 rules each have a reason worth reading before
/// depending on them — see the classification section on
/// [HouseholdRemoteDataSource].
final class HouseholdRemoteTransientException extends HouseholdRemoteException {
  const HouseholdRemoteTransientException(
    super.message, {
    super.statusCode,
    super.cause,
  });
}

/// A non-retryable failure — retrying cannot succeed. Covers 400, a 403 that
/// carries the API's error envelope, every other 4xx the rules on
/// [HouseholdRemoteDataSource] do not carve out, plus a 2xx whose body can't be
/// parsed.
final class HouseholdRemotePermanentException extends HouseholdRemoteException {
  const HouseholdRemotePermanentException(
    super.message, {
    super.statusCode,
    super.cause,
    this.code,
  });

  /// The refusal the body names, when it names one this build knows (#123).
  /// Null for a refusal with no code, and for a code a newer server adds.
  final HouseholdErrorCode? code;
}

/// A refusal the household routes name with a `code` beside their message,
/// by the code's own name on the wire (#123).
///
/// Only the ones a caller answers differently are listed. A code a newer
/// server adds, or one not listed, reads as null from [fromWire], and a
/// refusal carrying it is read as one without a code.
enum HouseholdErrorCode {
  /// 400: an update would let the game pool reach further than the household
  /// itself (backend#367). The household's reach is narrower than the
  /// caller's copy of it says: another device narrowed it.
  gamePoolReachWiderThanHousehold('GAME_POOL_REACH_WIDER_THAN_HOUSEHOLD');

  const HouseholdErrorCode(this.wire);

  /// The code as the server writes it.
  final String wire;

  /// The code [value] names, or null when it is null or none this build
  /// knows.
  static HouseholdErrorCode? fromWire(String? value) {
    for (final code in values) {
      if (code.wire == value) return code;
    }
    return null;
  }
}

/// The household is gone: a 404 from
/// [HouseholdRemoteDataSource.updateHousehold],
/// [HouseholdRemoteDataSource.deleteHousehold],
/// [HouseholdRemoteDataSource.restoreHousehold] or
/// [HouseholdRemoteDataSource.fetchGamePool] that carries the API's error
/// envelope. Permanent.
///
/// Callers refresh rather than delete the cached row: the next hydrate
/// removes it, so one answer never deletes a row by itself (#476).
///
/// From a restore it says there is nothing this caller may restore: the id is
/// unknown, the window has lapsed, or the caller is not an owner (#413).
///
/// The residual: Nest answers an unmatched route with the same envelope, so
/// a server that does not have the route yet, as in a partial deploy, reads
/// as "gone" too. That is accepted because no such route is queued: a misread
/// of an edit, a delete or a restore costs one message and one refresh, and
/// one of the game pool read costs only that household's cached game pool
/// until the next successful read. See the 404 rule on
/// [HouseholdRemoteDataSource].
final class HouseholdNotFoundException extends HouseholdRemoteException {
  const HouseholdNotFoundException(
    super.message, {
    super.statusCode,
    super.cause,
  });
}

/// The household is live already: a 409 from
/// [HouseholdRemoteDataSource.restoreHousehold] that carries the API's error
/// envelope and does not say `retryable: true` (#413). Permanent.
///
/// The server answers it when the household is not deleted and the caller can
/// read it. For a restore sent again after its answer was lost, that means the
/// first one succeeded, so a caller treats it as done.
final class HouseholdAlreadyLiveException extends HouseholdRemoteException {
  const HouseholdAlreadyLiveException(
    super.message, {
    super.statusCode,
    super.cause,
  });
}
