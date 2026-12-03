import 'package:models/domain.dart';

import 'package:network_interface/src/paginated_result.dart';

/// One collection entry from a read, with the copies it holds and the platform
/// game summary it embeds (#259, #1134).
///
/// The entry and its copies are one [CollectionEntrySnapshot], because the
/// server sends them as one row. The summary stays a **separate value** for
/// the reason `HouseholdWithMembers` gives: it is cached through a separate
/// writer into a separate table
/// (`GameRepository.cachePlatformGameSummaries` for the summary,
/// `GameCollectionRepository` for the entry). The summary is written first,
/// because the local collection row has a foreign key onto the platform game
/// it names.
typedef GameCollectionWithSummary = ({
  CollectionEntrySnapshot snapshot,
  PlatformGameSummary summary,
});

/// Remote data source for the current user's [GameCollection] entries (#253).
///
/// The network seam the collection slice had none of: the collection hydrate
/// (#259) reads through [fetchCollectionPage], and the sync-queue drain worker
/// (#121) pushes queued collection operations through [addToCollection],
/// [updateEntry], [removeEntry], [addCopy] and [removeCopy]. A hydrate merges
/// what it reads with
/// `GameCollectionRepository.mergeFromServer`; a drain acknowledges each
/// mutation with `GameCollectionRepository.reconcileFromServer`. [updateCopy]
/// is never queued: the copy's page sends it directly (#1134).
///
/// Implementations run over a **per-server** authenticated transport — the
/// injected client carries the base URL (path-prefix deployments included) and
/// attaches the session the endpoints require; this interface adds no auth
/// handling of its own. Same shape as `HouseholdRemoteDataSource`.
///
/// ## Wire contract
///
/// Backend `libs/api/game-collection`, all under the `api` global prefix:
///
/// | Method | Path | Success | Envelope |
/// |---|---|---|---|
/// | [fetchCollectionPage] | `GET /api/game-collections` | 200 | `{ collections: [...], pagination }` |
/// | [fetchEntry] | `GET /api/game-collections/:id` | 200 | `{ collection }` |
/// | [addToCollection] | `POST /api/game-collections` | 201 | `{ collection, message }` |
/// | [updateEntry] | `PATCH /api/game-collections/:id` | 200 | `{ collection, message }` |
/// | [removeEntry] | `DELETE /api/game-collections/:id` | 200 | `{ collection, message }` |
/// | [addCopy] | `POST /api/game-collections/:id/copies` | 201 | `{ copy, message }` |
/// | [updateCopy] | `PATCH /api/game-collections/:id/copies/:copyId` | 200 | `{ copy, message }` |
/// | [removeCopy] | `DELETE /api/game-collections/:id/copies/:copyId` | 200 | `{ copy, message }` |
/// | [fetchCopies] | `GET /api/game-collections/:id/copies` | 200 | `{ copies }` |
/// | [takeBackCopy] | `POST /api/game-collections/:id/copies/:copyId/retraction` | 200 | `{ copy, message }` |
/// | [undoTakeBackCopy] | `DELETE /api/game-collections/:id/copies/:copyId/retraction` | 200 | `{ copy, message }` |
/// | [fetchCopyRevisions] | `GET /api/game-collections/:id/copies/:copyId/revisions` | 200 | `{ revisions }` |
/// | [restoreCopyRevision] | `POST /api/game-collections/:id/copies/:copyId/revisions/:revisionId/restore` | 200 | `{ copy, message }` |
/// | [fetchRatings] | `GET /api/game-collections/:id/ratings` | 200 | `{ ratings }` |
/// | [addRating] | `POST /api/game-collections/:id/ratings` | 201 | `{ ratingChange, message }` |
/// | [updateRating] | `PATCH /api/game-collections/:id/ratings/:ratingId` | 200 | `{ ratingChange, message }` |
/// | [takeBackRating] | `POST /api/game-collections/:id/ratings/:ratingId/retraction` | 200 | `{ ratingChange, message }` |
/// | [undoTakeBackRating] | `DELETE /api/game-collections/:id/ratings/:ratingId/retraction` | 200 | `{ ratingChange, message }` |
/// | [fetchRatingRevisions] | `GET /api/game-collections/:id/ratings/:ratingId/revisions` | 200 | `{ revisions }` |
/// | [restoreRatingRevision] | `POST /api/game-collections/:id/ratings/:ratingId/revisions/:revisionId/restore` | 200 | `{ ratingChange, message }` |
///
/// [fetchCopies] to [restoreCopyRevision] are a copy's history and its
/// corrections (#1134). None is queued: a page sends each directly, and reads
/// the entry again after a write, as its answer is the copy alone.
///
/// The last seven are the history of an entry's rating and its corrections
/// (#1134). None is queued either, and none changes the entry's current
/// rating, so nothing reads the entry again after one.
///
/// Every returned [GameCollection] and [CollectionCopy] is server-confirmed
/// state: `isDirty` and `isLocalOnly` are `false`.
///
/// ## Copies (#1134)
///
/// A collection row carries the copies its owner still has, as `copies`, on
/// every read and every entry write, and the entry's `quantity` is the count of
/// them. Both reads and writes return the entry and its copies together as a
/// [CollectionEntrySnapshot]. What a row's copies say depends on whose entry it
/// is (see [CollectionCopy]). A copy route answers the copy only, not the entry
/// it belongs to: the caller reads the entry again when it needs the new
/// `quantity`.
///
/// A copy row's value this build cannot read (a condition or removal reason a
/// newer server adds, a date, a price of another shape, a release without an
/// id) reads as none, and never fails the read. Only a copy with no id does.
///
/// An entry the owner removed is still readable by its owner through
/// [fetchEntry], with `deletedAt` set.
///
/// ## The embedded summary (#259)
///
/// Every collection response embeds a `platformGame` summary: the platform
/// game's id, image and thumbnail, its platform's id and name, and its game's
/// id, title, subtitle, image and thumbnail. The two **reads** return it
/// beside the entry, as a [GameCollectionWithSummary]. Storing it is the
/// caller's job; this class stays transport (#253).
///
/// A read whose row lacks `platformGame`, `platformGame.game` or
/// `platformGame.platform` is a **permanent** failure, like any other row this
/// source cannot map. The entry cannot be stored without the platform game and
/// game ids, so there is nothing useful to return in its place.
///
/// The three **entry writes** return a [CollectionEntrySnapshot] and ignore the
/// summary. A drain reconciles their result onto a local row that already
/// references a cached platform game, since the local add could not have been
/// made without one.
///
/// ## What the mapping drops (#253)
///
/// Still dropped: `visibility` and `deleteReason`, which the domain model has
/// no field for (#264), and the platform `slug`, which nothing reads.
///
/// ## What the request bodies deliberately cannot carry
///
/// `playCount` and `lastPlayed` are **server-managed** (backend:
/// "server-managed via play tracking"), and the API runs `whitelist: true,
/// forbidNonWhitelisted: true` — a body containing either is a **400**. They
/// are therefore absent from [updateEntry]'s parameters rather than accepted
/// and silently discarded: the transport cannot construct a request the
/// server is guaranteed to reject. The repository's update surface and
/// `UpdateCollectionOperation` do not carry them either (#258).
///
/// Likewise absent: `platformGameId` and `medium` on [updateEntry] — they are
/// the row's identity server-side, and changing a game's medium means adding a
/// second entry. And `quantity` and `releaseId`, which no entry request sends
/// (#1134): the entry's quantity is the number of copies it still has, and
/// each copy holds its own edition.
///
/// ## Null means "leave unchanged"; a clear is named (#253, #1134)
///
/// The backend PATCH follows standard REST semantics: an omitted field is
/// preserved, an explicit `null` **clears** it. The client's own contract is
/// that `null` means leave-unchanged.
///
/// Implementations therefore **omit** null parameters from the request body
/// rather than serialize them. A deliberate clear is named in the `clear` set
/// of [updateEntry] or [updateCopy], and only that sends an explicit `null`.
///
/// ## Failure classification
///
/// Every **transport** failure is wrapped as a [GameCollectionRemoteException]
/// — callers never see a raw `DioException`. Five variants, mirroring
/// `HouseholdRemoteException`'s transient/permanent split plus the 404 contexts
/// this API has (#253, #1134):
///
/// - [GameCollectionRemoteTransientException] (**retryable**): connection
///   errors, timeouts, 401 (a session can expire mid-flight), 407, 408, 429,
///   all 5xx, any failure without a response status, and the 4xx the rules
///   below carve out — a 403 without the API's error envelope, a 404 without
///   it, a 404 without a known code from [fetchEntry] or a copy route,
///   **every** 404 from [fetchCollectionPage], envelope or not, since that
///   list route is never legitimately absent, and a 409 whose body says
///   `retryable: true`.
///
///   That 409 is the backend's answer to a deadlock that outlived its own
///   retry (#431): two writers wanted the same rows and Postgres aborted one.
///   Nothing about the request was wrong, so the same request is expected to
///   succeed. Every other 409 stays permanent.
///
///   407 is here because it is defined to come from a proxy and no collection
///   route emits one, so it reports that the request never reached the
///   application rather than anything about the request. That half of #350's
///   rule carries no decision, so it is ported here; the 403 half did, and
///   #365 has since resolved it too — also ported (below).
///
///   One 2xx belongs in this bucket too, and it is the exception to the
///   permanent rule below: a 2xx whose body could not be **decoded at all**
///   because the decode could not be performed — in practice an isolate that
///   would not spawn under memory pressure. That says nothing about the
///   response, and filing it as permanent would say a retry cannot succeed,
///   over a local, momentary fault the server had no part in. A body
///   that decodes and is simply not what was expected stays permanent; the
///   split is between "the response is wrong" and "this device could not
///   read it".
/// - [GameCollectionRemotePermanentException]: 400 (validation), a 403 that
///   carries the API's error envelope, a 409 that does not say it is
///   retryable, every other 4xx that is neither a 404 nor retryable, and a
///   2xx whose body carries no parseable entry — empty, not JSON, or
///   decoding to the wrong shape. The one unparseable 2xx that is **not**
///   permanent is the decode-execution failure described above; every other
///   unreadable body is.
///
///   403 is permanent only when the response carries the API's own error
///   envelope, matching the household source (#350). An envelope-free 403 is
///   transient and listed above: no collection route emits a 403 without a
///   message, so one that arrives without the envelope came from a proxy or
///   WAF rather than the API. An entry the actor may not read is refused as a
///   404, not a 403, so no per-call-site reading is needed here (#365).
/// - [GameCollectionNotFoundException]: a 404 from [updateEntry] or
///   [addToCollection] — the row (or, for an add, the platform game or
///   release) does not exist for this actor. Permanent. From [fetchEntry],
///   [addCopy], [updateCopy] or [removeCopy] it is a 404 with the code
///   [CollectionErrorCode.entryNotFound], the same statement about the entry.
/// - [GameCollectionCopyNotFoundException]: a 404 from a copy route with the
///   code [CollectionErrorCode.copyNotFound]: the copy is not on the entry, or
///   is removed or taken back already, where the route takes no such copy.
///   Permanent. A rating route's 404 for its change or a version is read the
///   same way by its code, and is a permanent failure carrying it
///   ([CollectionErrorCode.ratingChangeNotFound],
///   [CollectionErrorCode.revisionNotFound]).
/// - [GameCollectionAlreadyRemovedException]: a 404 from [removeEntry] that
///   carries the API's error envelope (see below). **Not a failure to retry.**
///   The backend's delete filter includes `deletedAt: null`, so a re-sent
///   removal 404s from a server that has already done exactly what was asked;
///   a drain settles it as done, tombstone and operation together (#121).
///
/// A 404 from [fetchCollectionPage] is none of those — it is **transient**. An
/// authenticated user's collection is never absent (an empty one is a 200 with
/// an empty array), so a 404 on the list route means the request never reached
/// the endpoint: an unserved path prefix, an undeployed API, a proxy
/// misconfiguration. All are fixed server-side, so a hydrate should retry
/// rather than give up permanently.
///
/// ### A row-level 404 requires evidence the application answered
///
/// Both row-level readings above are conclusions about a **row**, and a 404
/// alone does not license either: a proxy, gateway or load balancer answers
/// 404 too, and then the status says only that the request did not arrive.
///
/// So implementations MUST require the API's own error envelope —
/// `{ statusCode, message, error }`, which the backend's global
/// `I18nExceptionFilter` renders for every application `HttpException` —
/// before returning [GameCollectionAlreadyRemovedException] or
/// [GameCollectionNotFoundException]. A 404 without it is **transient**.
///
/// That means the envelope **whole**, not a prefix of it, with its
/// `statusCode` agreeing with the response's own status, and **small enough to
/// be an envelope at all**. The filter builds the
/// body from the exception's status, so a real application 404 always carries
/// all three fields and always says `404`; a two-field lookalike, or a body
/// announcing some other status, came from a different producer — a gateway
/// rewriting an upstream failure — and licenses no row-level conclusion.
///
/// The size condition is the one that is easy to miss, because it is imposed
/// by *how* the envelope is read rather than by what it contains. An
/// implementation taking the body as a `String` has to parse it to inspect it,
/// and doing that synchronously on a multi-megabyte page — to answer a yes/no
/// question about three keys — is exactly the cost that makes a proxy's error
/// page expensive. So the read is bounded, and a body past the bound is not
/// parsed: it reports no envelope, and the 404 falls back to transient.
///
/// A real envelope is a few hundred bytes, so this narrows nothing in
/// practice; and where it does bite, it errs toward retrying a removal rather
/// than marking one completed for a request the service may never have seen.
/// It is stated here because it is a second condition on a rule this doc calls
/// normative, not an implementation detail.
///
/// This matters most for a removal, because already-removed tells a drain to
/// mark the operation **completed**: doing that for a request the service
/// never saw silently discards the user's deletion, and the entry reappears on
/// the next hydrate. A patch is the same hazard one step removed — missing-row
/// is permanent, so a proxy 404 would park the user's edit (#121).
///
/// Known residual: if the collection module itself is not deployed, Nest's own
/// route-not-found *is* that envelope. Telling it apart would mean matching
/// message text, which is translated per request locale. The mitigating
/// property is that the list route 404s in the same deployment and is transient
/// unconditionally, so a missing module shows up as a hydrate that never
/// succeeds.
///
/// ### Codes (#1134)
///
/// A 400 or 409 from the collection routes names its refusal with a `code`
/// (see [CollectionErrorCode]). The code is read off the body whether or not
/// the body is the whole error envelope, and a
/// [GameCollectionRemotePermanentException] carries it as `code`. A code this
/// build does not know is null. A coded 404 on a copy route or from
/// [fetchEntry] is read by its code: the two rows above, or a permanent
/// failure carrying the code for any other of the API's row codes, such as a
/// release that is gone. One without a code, or with a code this build does
/// not know, is transient: the envelope alone can be an unmatched route's.
///
/// Those routes are told apart from the entry writes by the request, not by
/// the body: the 404 rules of the entry writes stay as they are, and read an
/// enveloped 404 as the row whatever its code.
///
/// [fetchEntry] needs the code because a caller acts on "gone" by dropping
/// what it holds: a drain that reads an entry back after a copy op settles one
/// that is gone as a confirmed removal.
///
/// ### Argument violations are not part of that taxonomy
///
/// A call that cannot produce a valid request throws [ArgumentError],
/// unwrapped — an out-of-range page, an empty patch, a field both set and
/// cleared, an entry or copy id that isn't one path segment of URL-safe
/// characters, a key the server would refuse. These are
/// caller bugs, not server answers, and a drain that catches
/// [GameCollectionRemoteException] will not catch them.
///
/// The id check keeps the 404 rules above honest (#121). An id goes into the
/// path as it stands, and an empty one, or one carrying a slash, a space or a
/// query, reaches another route or none. Nest answers an unmatched route with
/// the envelope 404 a missing row gets, so an update would report the row
/// missing, and a removal would report it already removed.
abstract class GameCollectionRemoteDataSource {
  /// The backend's `limit` ceiling for this endpoint
  /// (`GAME_COLLECTION_MAX_PAGE_SIZE`). A larger `limit` is rejected with a
  /// 400, not clamped.
  static const int maxPageSize = 100;

  /// The backend's depth ceiling (`DEFAULT_MAX_OFFSET`, shared by every
  /// paginated route): `(page - 1) * limit` may not exceed this, enforced as a
  /// validation error on `page`. Exceeding it is a 400, not an empty page. It
  /// is a hardening bound on how deep a page can reach, not a deep-pagination
  /// story; a collection hydrate will never approach it.
  static const int maxPageDepth = 100000;

  /// The server's length ceiling for the `clientRequestId` of
  /// [addToCollection], [addCopy] and [addRating].
  static const int maxClientRequestIdLength = 128;

  /// The lowest and the highest rating the server takes (#1134).
  static const int minRating = 1;
  static const int maxRating = 10;

  /// The server's length ceiling for where a copy came from
  /// ([CopyDraft.acquiredFrom]), counted with `serverStringLength`.
  static const int maxAcquiredFromLength = 200;

  /// The server's length ceiling for a copy's note ([CopyDraft.note]), counted
  /// with `serverStringLength`.
  static const int maxNoteLength = 10000;

  /// Fetches **one page** of the acting user's collection, newest-updated
  /// first (`updatedAt desc, id desc`).
  ///
  /// Paging is the caller's: this returns the page the server gave, with the
  /// paging metadata that produced it, and nothing more.
  ///
  /// ### End of list
  ///
  /// Drain by following [PaginationMeta.hasMore]. Do not treat a page shorter
  /// than [limit] as the last one. The envelope says whether another page
  /// exists, so there is nothing left to infer, and a page exactly [limit]
  /// long says nothing either way (#295).
  ///
  /// ### A drain is not a snapshot
  ///
  /// A page is a position in a live list, newest-updated first, so an add or
  /// an edit moves its row to the front. A change made mid-drain lands on a
  /// page already read and is missed. When the row came from further down,
  /// every row it passed shifts back one, and one of them comes back twice. A
  /// removal is the same move when [includeDeleted] is set, because a
  /// tombstone's `updatedAt` changes too. Without it, the removed row leaves
  /// the list, the rows behind it shift forward, and one that never changed
  /// can fall onto a page already read, where no later [updatedSince] pass
  /// will return it.
  ///
  /// So a drain that must be complete passes [includeDeleted], upserts by id,
  /// and then runs an [updatedSince] pass reaching back to when page 1 was
  /// read. The server filters `updatedAt >= updatedSince` by its own clock,
  /// so the safest date is one of its own timestamps: the newest `updatedAt`
  /// page 1 returned, which the collection hydrate uses (#259).
  ///
  /// [page] is **1-based**, [limit] is in `1..maxPageSize`, and together they
  /// must keep `(page - 1) * limit` within [maxPageDepth]. The server
  /// validates all three and answers a violation with a 400, so
  /// implementations throw [ArgumentError] before the request instead.
  ///
  /// A 404 from this method is **transient**, not a missing row. See the
  /// classification section on this class.
  ///
  /// ### Tombstones
  ///
  /// A default page **excludes** tombstoned entries, so a hydrate that leaves
  /// [includeDeleted] false never learns about server-side removals. Pass
  /// [includeDeleted] for a full picture, or [deletedOnly] for tombstones
  /// alone. [updatedSince] combined with [includeDeleted] is the delta-sync
  /// shape.
  Future<PaginatedResult<GameCollectionWithSummary>> fetchCollectionPage({
    int page = 1,
    int limit = maxPageSize,
    bool includeDeleted = false,
    bool deletedOnly = false,
    GameMedium? medium,
    bool? favorite,
    DateTime? updatedSince,
  });

  /// Fetches a single entry by its server id, with its embedded summary.
  ///
  /// Throws [GameCollectionNotFoundException] if the row does not exist for
  /// this actor (missing, another user's, or outside the actor's read scope —
  /// the server collapses all three into a 404), which takes a 404 with the
  /// code [CollectionErrorCode.entryNotFound]. An [id] that isn't one path
  /// segment throws [ArgumentError] before the request.
  Future<GameCollectionWithSummary> fetchEntry(String id);

  /// Adds a game to the acting user's collection.
  ///
  /// The endpoint is an **idempotent upsert** on
  /// `(userId, platformGameId, medium)`: re-adding a live entry updates the
  /// supplied fields, and re-adding a tombstoned one resurrects it with
  /// `playCount` / `lastPlayed` intact. A re-sent add therefore cannot create
  /// a duplicate row, keyed or not (see the correction on #121).
  ///
  /// [copy] is the copy the add acquires: the one copy of a new entry, or the
  /// new copy of an entry that was removed. An entry still owned gets no copy
  /// from an add, so [copy] is not read there; [addCopy] adds another. It is
  /// sent as `copy` and null is left out. The request never carries a
  /// quantity or a release: the entry's quantity is its copies' count, and
  /// the copy's edition is not chosen yet (#678).
  ///
  /// [clientRequestId] is the key of the copy the add makes (#1134), and
  /// [CollectionCopy.clientRequestId] gives it back on that copy: it tells the
  /// add's own copy from any other the answer lists. It is sent inside `copy`,
  /// with what [copy] says or alone, and null is left out. A caller retrying a
  /// queued add sends the same key.
  ///
  /// - **A repeat under a key the entry holds makes no copy**, whatever became
  ///   of the copy under it. It doesn't acquire a removed entry again, and
  ///   writes none of the fields it carries. It answers the entry as it
  ///   stands, which may be removed: `deletedAt` set, a `quantity` of 0 and no
  ///   copies.
  /// - **An add that makes no copy keeps no key**, since the entry was owned
  ///   already. Its repeat is an ordinary add: it writes its fields again, and
  ///   acquires the entry again if it was removed in between.
  /// - **A key is the entry's**, shared with [addCopy], so each queued add has
  ///   one of its own.
  ///
  /// The server assigns the id — the create DTO has no id field — so the
  /// returned entry carries the canonical id the caller reconciles onto its
  /// optimistic row (via the triplet lookup and
  /// `SyncQueueRepository.remapCollectionId`).
  ///
  /// Throws [ArgumentError] before the request for a [clientRequestId] the
  /// server would refuse (empty after trimming, or over
  /// [maxClientRequestIdLength]).
  ///
  /// A missing platform game is a 404 mapped to
  /// [GameCollectionNotFoundException]; a condition on a digital copy, a date
  /// on a day that has begun nowhere on Earth yet (a day after today at
  /// UTC+14) and a price in an unknown currency are 400s carrying their
  /// [CollectionErrorCode].
  Future<CollectionEntrySnapshot> addToCollection({
    required String platformGameId,
    required GameMedium medium,
    int? rating,
    String? comment,
    bool? favorite,
    bool? playAgain,
    CopyDraft? copy,
    String? clientRequestId,
  });

  /// Patches the mutable fields of an entry.
  ///
  /// Null parameters are omitted from the body, not sent as `null` — see the
  /// null-handling section on this class. A field in [clear] is sent as an
  /// explicit `null`, which the server reads as "no value". A field both set
  /// and in [clear] is a contradiction, and at least one field must be set or
  /// cleared: the server rejects an empty patch with a 400. Implementations
  /// throw [ArgumentError] before the request for both.
  ///
  /// Throws [GameCollectionNotFoundException] on a 404. An [id] that isn't
  /// one path segment throws [ArgumentError] before the request.
  Future<CollectionEntrySnapshot> updateEntry({
    required String id,
    int? rating,
    String? comment,
    bool? favorite,
    bool? playAgain,
    Set<ClearableEntryField> clear = const {},
  });

  /// Removes an entry — a **soft delete**. The server tombstones the row so
  /// play history survives a later re-add, and returns the tombstoned entry
  /// with `deletedAt` set, which is exactly the shape
  /// `reconcileFromServer` treats as a removal confirmation.
  ///
  /// [reason] and [removedOn] say why and when the game left; they are sent as
  /// the `reason` and `removedOn` query parameters, and each is left out when
  /// null. The server dates each copy's removal by [removedOn]. Left out, it
  /// dates each copy today in UTC, or the copy's acquisition day when that is
  /// later.
  ///
  /// Throws [GameCollectionAlreadyRemovedException] on a 404 **that came from
  /// the application** — the row is already tombstoned (or unreachable to this
  /// actor), which for a re-sent removal means the work is done. Callers should
  /// treat it as completion, not failure. A 404 without the API's error
  /// envelope is transient instead; see "A row-level 404 requires evidence"
  /// on this class. An [id] that isn't one path segment throws
  /// [ArgumentError] before the request, since an unmatched route's 404 would
  /// read as this one.
  Future<CollectionEntrySnapshot> removeEntry(
    String id, {
    GameRemovalReason? reason,
    PartialDate? removedOn,
  });

  /// Adds a copy to an entry the acting user owns, or removed.
  ///
  /// [clientRequestId] makes the add safe to repeat (#252): the server keeps
  /// it per entry, and a repeat answers the copy the first request added, as it
  /// stands now, even one removed since. It never meets the most copies an
  /// entry holds, and its payload is ignored. A caller retrying a queued add
  /// sends the same key and the same [draft].
  ///
  /// [draft] says what the person said: each field they left null is sent as
  /// nothing. The body is `{ clientRequestId, condition?, acquiredOn?,
  /// acquiredFrom?, pricePaid?, currentValue?, note? }`, a date in its own
  /// precision (`2019-03`) and a price as `{ amount, currency }`. It names no
  /// release (#678).
  ///
  /// Answers the copy only, not the entry: a caller wanting the entry's new
  /// `quantity` reads it again. Adding to a removed entry adds the game back.
  ///
  /// Throws [ArgumentError] before the request for a [clientRequestId] the
  /// server would refuse (empty after trimming, or over
  /// [maxClientRequestIdLength]), and an [entryId] that isn't one path
  /// segment.
  ///
  /// Failures a 4xx carries by code, on
  /// [GameCollectionRemotePermanentException.code]:
  /// [CollectionErrorCode.copyLimitReached] (409),
  /// [CollectionErrorCode.conditionDigital],
  /// [CollectionErrorCode.dateInFuture],
  /// [CollectionErrorCode.currencyUnknown] and
  /// [CollectionErrorCode.releasePlatformMismatch] (400). A 404 is
  /// [GameCollectionNotFoundException] for the entry, or permanent with its
  /// code for a release.
  Future<CollectionCopy> addCopy(
    String entryId, {
    required String clientRequestId,
    CopyDraft draft = CopyDraft.empty,
  });

  /// Changes what the owner says about one copy of an entry of theirs.
  ///
  /// Each field [set] holds is sent as it is, and each [clear] names is sent as
  /// an explicit `null`, which makes it unknown again. The rest are left out,
  /// and keep what they have. The copy's edition is not one of them (#678).
  ///
  /// It is not queued, so a caller that gets no answer asks the user to try
  /// again. The patch may have been stored all the same. Sending the identical
  /// one again is harmless: it carries absolute values, so it leaves the copy
  /// as the first one did, unless the copy was changed in between, as on
  /// another device, when it is the later of two edits. A different one is
  /// not: a field only the first one sent keeps what that gave it. So after a
  /// patch that may have been stored, a caller sends that patch's fields too,
  /// as it wants them now.
  ///
  /// Answers the copy as it is now, and not the entry. A copy removed elsewhere
  /// takes an edit too, and is answered as removed.
  ///
  /// Failures a 400 carries by code, on
  /// [GameCollectionRemotePermanentException.code]:
  /// [CollectionErrorCode.dateInFuture], [CollectionErrorCode.dateOrder] (the
  /// copy was removed before the date), [CollectionErrorCode.currencyUnknown],
  /// which doesn't say of which amount, and
  /// [CollectionErrorCode.conditionDigital]. A 404 is
  /// [GameCollectionCopyNotFoundException] or
  /// [GameCollectionNotFoundException].
  ///
  /// Throws [ArgumentError] before the request when nothing is set or cleared,
  /// which the server refuses, when a field is both, and for an [entryId] or
  /// [copyId] that isn't one path segment. It never names a value: what a copy
  /// says is its owner's alone.
  Future<CollectionCopy> updateCopy(
    String entryId,
    String copyId, {
    CopyDraft set = CopyDraft.empty,
    Set<CopyField> clear = const {},
  });

  /// Removes one copy from an entry the acting user owns.
  ///
  /// [reason] and [removedOn] go as the `reason` and `removedOn` query
  /// parameters. [removedOn] is the date the copy left, as exactly as the
  /// person knows it. Left out, the server dates the removal today (UTC), or
  /// on the copy's acquisition day where that is later. It refuses a date on a
  /// day that has begun nowhere on Earth yet, a day after today at UTC+14
  /// ([CollectionErrorCode.dateInFuture]), or before the copy was acquired
  /// ([CollectionErrorCode.dateOrder]), both 400.
  ///
  /// Removing the last copy the user owns removes the entry too. Answers the
  /// copy as removed, and not the entry.
  ///
  /// A 404 with [CollectionErrorCode.copyNotFound] is
  /// [GameCollectionCopyNotFoundException]: the copy is not on the entry, or
  /// is removed or taken back already. An [entryId] or [copyId] that isn't one
  /// path segment throws [ArgumentError] before the request.
  Future<CollectionCopy> removeCopy(
    String entryId,
    String copyId, {
    PartialDate? removedOn,
    GameRemovalReason? reason,
  });

  /// Every copy of an entry the acting user owns (#1134): those owned, those
  /// removed and those taken back, oldest first, as the server lists them.
  /// The entry's owner alone reads them, an entry that is removed included.
  ///
  /// Not paged (backend#1591): it is read when a page that shows it opens.
  ///
  /// A 404 with [CollectionErrorCode.entryNotFound] is
  /// [GameCollectionNotFoundException]. An [entryId] that isn't one path
  /// segment throws [ArgumentError] before the request.
  Future<List<CollectionCopy>> fetchCopies(String entryId);

  /// Takes back a copy: the owner says they never had it (#1134). It then
  /// counts as neither owned nor removed, and only [fetchCopies] lists it,
  /// with its `retractedAt`.
  ///
  /// One taken back already is answered as it stands, and nothing is written,
  /// so a repeat is harmless. A removed copy can be taken back.
  ///
  /// Answers the copy, and not the entry. Failures: the last copy the user
  /// owns, a 409 with [CollectionErrorCode.lastCopy] on a
  /// [GameCollectionRemotePermanentException]. A 404 is
  /// [GameCollectionCopyNotFoundException] or
  /// [GameCollectionNotFoundException]. An [entryId] or [copyId] that isn't
  /// one path segment throws [ArgumentError] before the request.
  Future<CollectionCopy> takeBackCopy(String entryId, String copyId);

  /// Undoes a take-back (#1134): the copy counts again, as owned or as
  /// removed, whichever it was. One owned again on a removed entry brings the
  /// entry back.
  ///
  /// One not taken back is answered as it stands, and nothing is written, so a
  /// repeat is harmless.
  ///
  /// Answers the copy, and not the entry. Failures: an entry that owns the
  /// most copies it can already, a 409 with
  /// [CollectionErrorCode.copyLimitReached]. A 404 is as for [takeBackCopy],
  /// and so is an id that isn't one path segment.
  Future<CollectionCopy> undoTakeBackCopy(String entryId, String copyId);

  /// What a copy said before each of its owner's corrections, newest first
  /// (#1134), each under the copy's own id. A taken-back copy's are readable
  /// too. Not paged (backend#1591).
  ///
  /// A version this build can't read a value of reads that value as none, as a
  /// copy does. One with no id fails the read as permanent. A 404 is as for
  /// [takeBackCopy], and so is an id that isn't one path segment.
  Future<List<CopyRevision>> fetchCopyRevisions(String entryId, String copyId);

  /// Writes the version [revisionId] back to the copy (#1134). What the copy
  /// says now is kept as a version of its own first, so a restore can be
  /// undone the same way.
  ///
  /// A restore can move the copy between owned and removed, and so remove the
  /// entry with its last owned copy, or bring it back.
  ///
  /// Answers the copy, and not the entry. Failures, on a
  /// [GameCollectionRemotePermanentException]:
  /// [CollectionErrorCode.revisionNotFound] (404), a version the copy doesn't
  /// hold, or one the server can't read back;
  /// [CollectionErrorCode.copyLimitReached] (409); values a copy can no
  /// longer hold, [CollectionErrorCode.conditionDigital],
  /// [CollectionErrorCode.dateOrder], [CollectionErrorCode.dateInFuture] and
  /// [CollectionErrorCode.currencyUnknown] (400). A restore that would remove
  /// the entry, by an actor that may not remove it, is a 403 with the API's
  /// envelope: permanent, with no code. A taken-back copy is
  /// [GameCollectionCopyNotFoundException]. Any id that isn't one path segment
  /// throws [ArgumentError] before the request.
  Future<CollectionCopy> restoreCopyRevision(
    String entryId,
    String copyId,
    String revisionId,
  );

  /// Every change of the rating of an entry the acting user owns (#1134), as
  /// the server lists them: those with no known date first, then oldest
  /// first. Changes taken back are listed, with their `retractedAt`. The
  /// entry's owner alone reads them, whatever its reach.
  ///
  /// Not paged (backend#1591): it is read when a page that shows it opens.
  ///
  /// A date this build can't read reads as unknown, as a copy's does. A change
  /// with no id, no stamp, or a rating that is neither a whole number nor null,
  /// fails the whole read as permanent. A 404 with
  /// [CollectionErrorCode.entryNotFound] is [GameCollectionNotFoundException].
  /// An [entryId] that isn't one path segment throws [ArgumentError] before the
  /// request.
  Future<List<RatingChange>> fetchRatings(String entryId);

  /// Adds an earlier change of the rating (#1134): [rating] from [occurredOn]
  /// on, for a rating given before the user used the app. Null is a change
  /// that cleared the rating, and is sent as `null`. The date is required.
  ///
  /// It never changes the entry's current rating.
  ///
  /// [clientRequestId] makes the add safe to repeat (#252): a repeat under a
  /// key the entry holds answers the change that key made, as it stands now,
  /// taken back or corrected since included, and adds nothing. A key is the
  /// entry's: the server finds one an add of a copy used, too. Rating changes
  /// don't give their key back, so a caller that keeps the key for its
  /// retries holds it itself.
  ///
  /// Failures: a date on a day that has begun nowhere on Earth yet, a 400 with
  /// [CollectionErrorCode.dateInFuture]. A 404 is
  /// [GameCollectionNotFoundException].
  ///
  /// Throws [ArgumentError] before the request for a [rating] outside
  /// [minRating] to [maxRating], a [clientRequestId] the server would refuse
  /// (empty after trimming, or over [maxClientRequestIdLength]), and an
  /// [entryId] that isn't one path segment.
  Future<RatingChange> addRating(
    String entryId, {
    required int? rating,
    required PartialDate occurredOn,
    required String clientRequestId,
  });

  /// Corrects one change of the rating (#1134): [rating], and [occurredOn] at
  /// its own precision, where they are set. [clearRating] makes it a change
  /// that cleared the rating, and [clearDate] makes its date unknown: each is
  /// sent as `null`. What is neither set nor cleared keeps what it has.
  ///
  /// What the change said before is kept as a version of it, which can be
  /// restored ([restoreRatingRevision]). It never changes the entry's current
  /// rating.
  ///
  /// It carries absolute values, so sending the same correction again leaves
  /// the change as the first did.
  ///
  /// Failures: a 400 with [CollectionErrorCode.dateInFuture]; a 404 with
  /// [CollectionErrorCode.ratingChangeNotFound], a change the entry doesn't
  /// hold or one taken back, on a [GameCollectionRemotePermanentException];
  /// [GameCollectionNotFoundException] for the entry.
  ///
  /// Throws [ArgumentError] before the request when nothing is set or
  /// cleared, which the server refuses, when a field is both, for a [rating]
  /// outside [minRating] to [maxRating], and for an id that isn't one path
  /// segment.
  Future<RatingChange> updateRating(
    String entryId,
    String ratingId, {
    int? rating,
    bool clearRating = false,
    PartialDate? occurredOn,
    bool clearDate = false,
  });

  /// Takes back a change of the rating (#1134): its owner says it never
  /// happened. It stays in the history with its `retractedAt`, and takes no
  /// correction or restore until the take-back is undone. The entry's current
  /// rating stays as it is.
  ///
  /// One taken back already is answered as it stands, and nothing is written,
  /// so a repeat is harmless.
  ///
  /// Failures: a 404 with [CollectionErrorCode.ratingChangeNotFound] on a
  /// [GameCollectionRemotePermanentException], or
  /// [GameCollectionNotFoundException] for the entry. An id that isn't one
  /// path segment throws [ArgumentError] before the request.
  Future<RatingChange> takeBackRating(String entryId, String ratingId);

  /// Undoes a take-back (#1134): the change counts again. One not taken back
  /// is answered as it stands, and nothing is written, so a repeat is
  /// harmless. Failures and ids are as for [takeBackRating].
  Future<RatingChange> undoTakeBackRating(String entryId, String ratingId);

  /// What a change of the rating said before each of its owner's corrections,
  /// newest first (#1134). A taken-back change's are readable too. Not paged
  /// (backend#1591).
  ///
  /// A date this build can't read reads as unknown. A version with no id or
  /// no stamp fails the read as permanent. Failures and ids are as for
  /// [takeBackRating].
  Future<List<RatingRevision>> fetchRatingRevisions(
    String entryId,
    String ratingId,
  );

  /// Writes the version [revisionId] back to its change (#1134). What the
  /// change says now is kept as a version of its own first, so a restore can
  /// be undone the same way. It never changes the entry's current rating.
  ///
  /// Failures, on a [GameCollectionRemotePermanentException]:
  /// [CollectionErrorCode.revisionNotFound] (404), a version the change doesn't
  /// hold or one the server can't read back;
  /// [CollectionErrorCode.ratingChangeNotFound] (404), a change taken back;
  /// [CollectionErrorCode.dateInFuture] (400); a 403 with the API's envelope,
  /// with no code. [GameCollectionNotFoundException] for the entry. Any id that
  /// isn't one path segment throws [ArgumentError] before the request.
  Future<RatingChange> restoreRatingRevision(
    String entryId,
    String ratingId,
    String revisionId,
  );
}

/// A refusal the collection routes name with a `code` beside their message
/// (#1134), by the code's own name on the wire.
///
/// Only [entryNotFound] and [copyNotFound] have a failure of their own, from
/// the routes whose 404 is read by its code. Any other is carried on a
/// [GameCollectionRemotePermanentException], which says what was refused and
/// is handled as one without a code is. A code a newer server adds reads as
/// null from [fromWire], and a refusal carrying it is read as one without a
/// code.
enum CollectionErrorCode {
  /// 404: the collection entry is missing, already removed, or not the
  /// actor's, which the 404 never tells apart.
  entryNotFound('COLLECTION_ENTRY_NOT_FOUND'),

  /// 404: the copy is not on the entry, or is removed or taken back already.
  copyNotFound('COLLECTION_COPY_NOT_FOUND'),

  /// 409: the entry already holds the most copies it can. The cap counts the
  /// copies the user owns, and not removed or taken back ones.
  copyLimitReached('COLLECTION_COPY_LIMIT_REACHED'),

  /// 409: a removal's date or reason was edited on a copy not removed.
  copyNotRemoved('COLLECTION_COPY_NOT_REMOVED'),

  /// 400: a condition on a digital copy, which has none.
  conditionDigital('COLLECTION_CONDITION_DIGITAL'),

  /// 400: a date on a day that has not begun anywhere on Earth.
  dateInFuture('COLLECTION_DATE_IN_FUTURE'),

  /// 400: a removal dated before the copy was acquired.
  dateOrder('COLLECTION_DATE_ORDER'),

  /// 400: a price in a currency ISO 4217 does not list.
  currencyUnknown('COLLECTION_CURRENCY_UNKNOWN'),

  /// 400: an edition that is a release of another platform game.
  releasePlatformMismatch('COLLECTION_RELEASE_PLATFORM_MISMATCH'),

  /// 404: the release a copy names is missing.
  releaseNotFound('GAME_RELEASE_NOT_FOUND'),

  /// 404: the platform game an add names is missing.
  platformGameNotFound('PLATFORM_GAME_NOT_FOUND'),

  /// 404: the revision of a copy or a rating change is missing.
  revisionNotFound('COLLECTION_REVISION_NOT_FOUND'),

  /// 409: taking back the last copy the user owns.
  lastCopy('COLLECTION_LAST_COPY'),

  /// 404: the rating change is missing, or is taken back where the route takes
  /// none.
  ratingChangeNotFound('COLLECTION_RATING_CHANGE_NOT_FOUND');

  const CollectionErrorCode(this.wire);

  /// The code as the server writes it.
  final String wire;

  /// The code [value] names, or null when it is null or none this build
  /// knows.
  ///
  /// The data source reads [value] off an error body with `apiErrorField`
  /// (`dio_network`), which this package cannot import, so it passes the
  /// field rather than the body.
  static CollectionErrorCode? fromWire(String? value) {
    if (value == null) return null;
    for (final code in values) {
      if (code.wire == value) return code;
    }
    return null;
  }
}

/// Base class for all collection remote-call failures.
sealed class GameCollectionRemoteException implements Exception {
  const GameCollectionRemoteException(
    this.message, {
    this.statusCode,
    this.cause,
  });

  final String message;

  /// HTTP status when the failure carried a server response; null for
  /// connection-level faults.
  final int? statusCode;

  /// The underlying error (e.g. a `DioException`), when available.
  final Object? cause;

  /// Whether re-sending the same request could succeed later.
  ///
  /// False for [GameCollectionAlreadyRemovedException] too, but for the
  /// opposite reason: there is nothing left to do, not nothing that can be
  /// done. Do not use this getter alone to decide an operation's fate — a
  /// drain should `switch` on the variant.
  bool get isRetryable => false;

  @override
  String toString() =>
      // toString names the concrete subclass, so it needs the runtime type.
      // ignore: no_runtimetype_tostring
      '$runtimeType(message: $message, statusCode: $statusCode)';
}

/// A retryable failure — the caller should keep the queued operation and let
/// it retry later. Covers connection errors, timeouts, 401/407/408/429, 5xx,
/// status-less failures, a 404 that does not carry the API's error envelope, a
/// 403 that does not either, a 409 whose body says `retryable: true`, and the
/// one 2xx that belongs here: a body this device could not decode at all, as
/// opposed to one that decoded and was wrong.
///
/// See the classification section on [GameCollectionRemoteDataSource] for why
/// each of those is retryable.
final class GameCollectionRemoteTransientException
    extends GameCollectionRemoteException {
  const GameCollectionRemoteTransientException(
    super.message, {
    super.statusCode,
    super.cause,
  });

  @override
  bool get isRetryable => true;
}

/// A non-retryable failure — retrying cannot succeed. Covers 400, a 403 that
/// carries the API's error envelope, every other 4xx that is neither a 404
/// nor retryable, plus a 2xx whose body has no parseable entry — empty, not
/// JSON, or decoding to the wrong shape.
final class GameCollectionRemotePermanentException
    extends GameCollectionRemoteException {
  const GameCollectionRemotePermanentException(
    super.message, {
    super.statusCode,
    super.cause,
    this.code,
  });

  /// The refusal the body names, when it names one this build knows (#1134).
  /// Null for a refusal with no code, and for a code a newer server adds.
  final CollectionErrorCode? code;
}

/// A 404 on a read or a patch: the row does not exist for this actor.
///
/// Permanent. The server collapses missing, foreign and out-of-scope rows into
/// one 404, so this carries no information about which.
final class GameCollectionNotFoundException
    extends GameCollectionRemoteException {
  const GameCollectionNotFoundException(
    super.message, {
    super.statusCode,
    super.cause,
  });
}

/// A 404 on a copy route naming the copy: it is not on the entry, or it is
/// removed or taken back already (#1134).
///
/// Permanent. A re-sent removal of a copy the server already removed gets this,
/// so a drain reads it as the work done. The 404 never says which of the cases
/// it is.
final class GameCollectionCopyNotFoundException
    extends GameCollectionRemoteException {
  const GameCollectionCopyNotFoundException(
    super.message, {
    super.statusCode,
    super.cause,
  });
}

/// A 404 on a removal: the entry is already tombstoned (or unreachable).
///
/// **Not a failure to retry, and not a failure to report.** The backend's
/// delete filter includes `deletedAt: null`, so a re-sent
/// `RemoveFromCollectionOperation` 404s from a server that has already applied
/// the removal. A drain should settle it as done: purge the entry's
/// tombstone and complete the operation together (#121). Treating it as a
/// permanent failure would park a sync that succeeded, and treating it as
/// transient would retry it forever.
final class GameCollectionAlreadyRemovedException
    extends GameCollectionRemoteException {
  const GameCollectionAlreadyRemovedException(
    super.message, {
    super.statusCode,
    super.cause,
  });
}
