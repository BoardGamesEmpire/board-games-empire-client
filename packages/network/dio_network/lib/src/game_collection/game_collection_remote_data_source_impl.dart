import 'package:dio/dio.dart';
import 'package:dio_network/src/games/game_summary_json.dart';
import 'package:dio_network/src/network/api_error_envelope.dart';
import 'package:dio_network/src/network/json_reads.dart';
import 'package:dio_network/src/network/non_empty_string.dart';
import 'package:dio_network/src/network/remote_failure.dart';
import 'package:dio_network/src/network/request_guards.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// What a 404 means for the request that produced it (#253).
///
/// The API collapses missing, foreign and out-of-scope rows into one 404, so
/// the status alone cannot say whether the operation failed, had already
/// succeeded, or never reached the endpoint at all. The **request** can:
///
/// - [alreadyRemoved] — a `DELETE`. The backend's delete filter includes
///   `deletedAt: null`, so a re-sent removal 404s from a server that has
///   already done the work. Completion, not failure.
/// - [missingRow] — a patch or an add. The row (or, for an add, the platform
///   game / release) genuinely does not exist for this actor. Permanent.
/// - [codedRow] — a single-entry read, or a request to a copy route or a
///   rating route (#1134). It names a row, but which one is the body's to say,
///   by its code: the copy, the entry, or another row the server could not
///   find, such as a rating change or a version. The code is
///   required, because Nest answers an unmatched route with an enveloped 404
///   too, and that one carries `ROUTE_NOT_FOUND`, or none. The read needs it
///   because the drain settles an entry the read calls gone as removed, and
///   drops its row. See [_CollectionFailures.refused].
/// - [unreachableEndpoint] — the **collection list**. An authenticated user's
///   collection is never absent: the route always exists, and an empty
///   collection is a 200 with an empty array. So a 404 here is a routing or
///   deployment fault — a path prefix the server does not serve, an API not
///   deployed yet, a proxy misconfiguration — none of which the client can fix
///   and all of which are fixed server-side. Transient, so a hydrate retries
///   once the server is right instead of failing forever.
enum _NotFoundMeaning {
  missingRow,
  alreadyRemoved,
  codedRow,
  unreachableEndpoint,
}

/// [GameCollectionRemoteDataSource] over a **per-server** Dio instance (#253).
///
/// Paths are relative — the per-server Dio carries the base URL (path-prefix
/// deployments included). The BetterAuth session the endpoints require is
/// attached below this class: by the per-server auth plumbing
/// (TokenInterceptor) on native, and by the browser, as its session cookie,
/// on web. This class adds no auth handling of its own; it is constructed
/// from the per-server container by the network installer, so like
/// `HouseholdRemoteDataSourceImpl` it does **not** build or own its Dio and is
/// intentionally not an injectable global singleton.
///
/// Reading of the answer and its failures is shared; see the library doc in
/// `remote_failure.dart`. What is the collection's own lives on
/// [_CollectionFailures].
///
/// Failure taxonomy per the [GameCollectionRemoteDataSource] contract — see
/// that interface for the transient / permanent split and the 404 contexts.
/// Argument violations are the one exception to it: they surface as
/// [ArgumentError], unwrapped, because they are the caller's bug rather than
/// the server's answer.
class GameCollectionRemoteDataSourceImpl
    implements GameCollectionRemoteDataSource {
  const GameCollectionRemoteDataSourceImpl(this._dio);

  final Dio _dio;

  static const String _basePath = '/api/game-collections';

  /// Pinned on every request rather than inherited from the injected Dio.
  ///
  /// Asking for `Response<String>` is not sufficient on its own. `fetch`'s
  /// forcing block is skipped when the instance's `responseType` is already
  /// `bytes`/`stream` (`dio_mixin.dart:419-421`), and `assureResponse` then
  /// casts the body to `String` anyway (`:807`) — a `TypeError` escaping as
  /// `DioException(type: unknown)` with no response attached, which is this
  /// class's own status-losing failure arriving by a different route. `Object?`
  /// was immune to that cast because every value satisfies it; `String` is not,
  /// so the move to a typed body makes the pin a requirement rather than a
  /// hardening (#351, #360).
  ///
  /// A fresh instance per call: `Options` is mutable, and one shared across
  /// five endpoints is a shared mutable default waiting to be edited.
  static Options get _plainBody => Options(responseType: ResponseType.plain);

  @override
  Future<PaginatedResult<GameCollectionWithSummary>> fetchCollectionPage({
    int page = 1,
    int limit = GameCollectionRemoteDataSource.maxPageSize,
    bool includeDeleted = false,
    bool deletedOnly = false,
    GameMedium? medium,
    bool? favorite,
    DateTime? updatedSince,
  }) async {
    checkPage(
      page: page,
      limit: limit,
      maxSize: GameCollectionRemoteDataSource.maxPageSize,
      maxDepth: GameCollectionRemoteDataSource.maxPageDepth,
    );

    const action = 'Collection list';
    // A list route that 404s was never reached — see _NotFoundMeaning.
    const failures = _CollectionFailures(_NotFoundMeaning.unreachableEndpoint);
    // The envelope parse and the row mapping share one permanent
    // classification: a missing array, a missing or partial `pagination`, and
    // a row the mapper cannot read — its summary included (#259) — are all a
    // 2xx this source cannot map.
    return sendForParsed(
      () => _dio.get<String>(
        _basePath,
        options: _plainBody,
        queryParameters: {
          'page': page,
          'limit': limit,
          // The false cases are the server's own defaults, so omitting them
          // keeps the query string to what the caller actually asked for.
          if (includeDeleted) 'includeDeleted': true,
          if (deletedOnly) 'deletedOnly': true,
          'medium': ?medium?.toWire(),
          'favorite': ?favorite,
          'updatedSince': ?updatedSince?.toUtc().toIso8601String(),
        },
      ),
      action: action,
      family: failures,
      map: (body) => PaginatedResult.fromEnvelope(
        body,
        key: 'collections',
        item: _mapEntryWithSummary,
      ),
    );
  }

  @override
  Future<GameCollectionWithSummary> fetchEntry(String id) async {
    _checkEntryId(id);

    const action = 'Collection fetch';
    const failures = _CollectionFailures(_NotFoundMeaning.codedRow);
    final response = await sendForJson(
      () => _dio.get<String>(
        '$_basePath/$id',
        options: _plainBody,
        queryParameters: const {},
      ),
      action: action,
      family: failures,
    );
    return _singleEntry(
      response,
      action: action,
      family: failures,
      map: _mapEntryWithSummary,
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
  }) async {
    if (clientRequestId != null) {
      checkClientRequestId(
        clientRequestId,
        maxLength: GameCollectionRemoteDataSource.maxClientRequestIdLength,
      );
    }

    const action = 'Collection add';
    const failures = _CollectionFailures(_NotFoundMeaning.missingRow);
    final response = await sendForJson(
      () => _dio.post<String>(
        _basePath,
        options: _plainBody,
        data: {
          'platformGameId': platformGameId,
          'medium': medium.toWire(),
          // Null is omitted, never sent — see the class doc on the interface.
          'rating': ?rating,
          'comment': ?comment,
          'favorite': ?favorite,
          'playAgain': ?playAgain,
          if (copy != null || clientRequestId != null)
            'copy': {
              'clientRequestId': ?clientRequestId,
              if (copy != null) ..._draftBody(copy),
            },
        },
      ),
      action: action,
      family: failures,
    );
    return _singleEntry(
      response,
      action: action,
      family: failures,
      map: _mapSnapshot,
    );
  }

  @override
  Future<CollectionEntrySnapshot> updateEntry({
    required String id,
    int? rating,
    String? comment,
    bool? favorite,
    bool? playAgain,
    Set<ClearableEntryField> clear = const {},
  }) async {
    _checkEntryId(id);

    if (rating != null && clear.contains(ClearableEntryField.rating)) {
      throw ArgumentError.value(
        rating,
        'rating',
        'is both set and cleared',
      );
    }
    if (comment != null && clear.contains(ClearableEntryField.comment)) {
      throw ArgumentError.value(
        'comment',
        'comment',
        'is both set and cleared',
      );
    }

    // Omitted, not nulled: on this endpoint an explicit null CLEARS the field,
    // while the client's own contract is that null means leave-unchanged. A
    // field in [clear] is the one thing sent as null. `playCount` /
    // `lastPlayed` / `platformGameId` / `medium` are absent from this method's
    // parameters entirely, and so are `quantity` and `releaseId`: the server
    // rejects them under `forbidNonWhitelisted`, so there is nothing to omit
    // here (#253, #258, #1134).
    final body = <String, dynamic>{
      'rating': ?rating,
      'comment': ?comment,
      'favorite': ?favorite,
      'playAgain': ?playAgain,
      for (final field in clear) _wireKey(field): null,
    };
    if (body.isEmpty) {
      throw ArgumentError.value(
        body,
        'fields',
        'at least one field must be supplied or cleared — the server rejects '
            'an empty patch with a 400',
      );
    }

    const action = 'Collection update';
    const failures = _CollectionFailures(_NotFoundMeaning.missingRow);
    final response = await sendForJson(
      () =>
          _dio.patch<String>('$_basePath/$id', options: _plainBody, data: body),
      action: action,
      family: failures,
    );
    return _singleEntry(
      response,
      action: action,
      family: failures,
      map: _mapSnapshot,
    );
  }

  @override
  Future<CollectionEntrySnapshot> removeEntry(
    String id, {
    GameRemovalReason? reason,
    PartialDate? removedOn,
  }) async {
    _checkEntryId(id);

    const action = 'Collection remove';
    // The one place a 404 is not a failure.
    const failures = _CollectionFailures(_NotFoundMeaning.alreadyRemoved);
    final response = await sendForJson(
      () => _dio.delete<String>(
        '$_basePath/$id',
        options: _plainBody,
        queryParameters: {
          'reason': ?reason?.toWire(),
          'removedOn': ?removedOn?.toWire(),
        },
      ),
      action: action,
      family: failures,
    );
    return _singleEntry(
      response,
      action: action,
      family: failures,
      map: _mapSnapshot,
    );
  }

  @override
  Future<CollectionCopy> addCopy(
    String entryId, {
    required String clientRequestId,
    CopyDraft draft = CopyDraft.empty,
  }) async {
    _checkEntryId(entryId);
    checkClientRequestId(
      clientRequestId,
      maxLength: GameCollectionRemoteDataSource.maxClientRequestIdLength,
    );

    const action = 'Collection copy add';
    const failures = _CollectionFailures(_NotFoundMeaning.codedRow);
    final response = await sendForJson(
      () => _dio.post<String>(
        '$_basePath/$entryId/copies',
        options: _plainBody,
        data: {'clientRequestId': clientRequestId, ..._draftBody(draft)},
      ),
      action: action,
      family: failures,
    );
    return _singleCopy(response, action: action, family: failures);
  }

  @override
  Future<CollectionCopy> updateCopy(
    String entryId,
    String copyId, {
    CopyDraft set = CopyDraft.empty,
    Set<CopyField> clear = const {},
  }) async {
    _checkEntryId(entryId);
    _checkCopyId(copyId);

    // By name only: the values are the owner's, and an error can be logged.
    final both = set.fields.intersection(clear);
    if (both.isNotEmpty) {
      throw ArgumentError.value(
        both.map((field) => field.name).join(', '),
        'clear',
        'names fields that are also being set',
      );
    }
    final body = <String, dynamic>{
      ..._draftBody(set),
      for (final field in clear) _copyWireKey(field): null,
    };
    if (body.isEmpty) {
      throw ArgumentError.value(
        null,
        'fields',
        'at least one field must be set or cleared: the server rejects an '
            'empty patch with a 400',
      );
    }

    const action = 'Collection copy update';
    const failures = _CollectionFailures(_NotFoundMeaning.codedRow);
    final response = await sendForJson(
      () => _dio.patch<String>(
        '$_basePath/$entryId/copies/$copyId',
        options: _plainBody,
        data: body,
      ),
      action: action,
      family: failures,
    );
    return _singleCopy(response, action: action, family: failures);
  }

  @override
  Future<CollectionCopy> removeCopy(
    String entryId,
    String copyId, {
    PartialDate? removedOn,
    GameRemovalReason? reason,
  }) async {
    _checkEntryId(entryId);
    _checkCopyId(copyId);

    const action = 'Collection copy remove';
    const failures = _CollectionFailures(_NotFoundMeaning.codedRow);
    final response = await sendForJson(
      () => _dio.delete<String>(
        '$_basePath/$entryId/copies/$copyId',
        options: _plainBody,
        queryParameters: {
          'reason': ?reason?.toWire(),
          'removedOn': ?removedOn?.toWire(),
        },
      ),
      action: action,
      family: failures,
    );
    return _singleCopy(response, action: action, family: failures);
  }

  @override
  Future<List<CollectionCopy>> fetchCopies(String entryId) async {
    _checkEntryId(entryId);

    const action = 'Collection copies list';
    const failures = _CollectionFailures(_NotFoundMeaning.codedRow);
    final response = await sendForJson(
      () => _dio.get<String>(
        '$_basePath/$entryId/copies',
        options: _plainBody,
        queryParameters: const {},
      ),
      action: action,
      family: failures,
    );
    return _list(
      response,
      key: 'copies',
      action: action,
      family: failures,
      map: _mapCopy,
    );
  }

  @override
  Future<CollectionCopy> takeBackCopy(String entryId, String copyId) async {
    _checkEntryId(entryId);
    _checkCopyId(copyId);

    const action = 'Collection copy take-back';
    const failures = _CollectionFailures(_NotFoundMeaning.codedRow);
    final response = await sendForJson(
      () => _dio.post<String>(
        '$_basePath/$entryId/copies/$copyId/retraction',
        options: _plainBody,
      ),
      action: action,
      family: failures,
    );
    return _singleCopy(response, action: action, family: failures);
  }

  @override
  Future<CollectionCopy> undoTakeBackCopy(String entryId, String copyId) async {
    _checkEntryId(entryId);
    _checkCopyId(copyId);

    const action = 'Collection copy take-back undo';
    const failures = _CollectionFailures(_NotFoundMeaning.codedRow);
    final response = await sendForJson(
      () => _dio.delete<String>(
        '$_basePath/$entryId/copies/$copyId/retraction',
        options: _plainBody,
        queryParameters: const {},
      ),
      action: action,
      family: failures,
    );
    return _singleCopy(response, action: action, family: failures);
  }

  @override
  Future<List<CopyRevision>> fetchCopyRevisions(
    String entryId,
    String copyId,
  ) async {
    _checkEntryId(entryId);
    _checkCopyId(copyId);

    const action = 'Collection copy revisions';
    const failures = _CollectionFailures(_NotFoundMeaning.codedRow);
    final response = await sendForJson(
      () => _dio.get<String>(
        '$_basePath/$entryId/copies/$copyId/revisions',
        options: _plainBody,
        queryParameters: const {},
      ),
      action: action,
      family: failures,
    );
    return _list(
      response,
      key: 'revisions',
      action: action,
      family: failures,
      map: (json) => _mapRevision(json, copyId: copyId),
    );
  }

  @override
  Future<CollectionCopy> restoreCopyRevision(
    String entryId,
    String copyId,
    String revisionId,
  ) async {
    _checkEntryId(entryId);
    _checkCopyId(copyId);
    _checkRevisionId(revisionId);

    const action = 'Collection copy restore';
    const failures = _CollectionFailures(_NotFoundMeaning.codedRow);
    final response = await sendForJson(
      () => _dio.post<String>(
        '$_basePath/$entryId/copies/$copyId/revisions/$revisionId/restore',
        options: _plainBody,
      ),
      action: action,
      family: failures,
    );
    return _singleCopy(response, action: action, family: failures);
  }

  @override
  Future<List<RatingChange>> fetchRatings(String entryId) async {
    _checkEntryId(entryId);

    const action = 'Collection ratings list';
    const failures = _CollectionFailures(_NotFoundMeaning.codedRow);
    final response = await sendForJson(
      () => _dio.get<String>(
        '$_basePath/$entryId/ratings',
        options: _plainBody,
        queryParameters: const {},
      ),
      action: action,
      family: failures,
    );
    return _list(
      response,
      key: 'ratings',
      action: action,
      family: failures,
      map: _mapRatingChange,
    );
  }

  @override
  Future<RatingChange> addRating(
    String entryId, {
    required int? rating,
    required PartialDate occurredOn,
    required String clientRequestId,
  }) async {
    _checkEntryId(entryId);
    if (rating != null) _checkRating(rating);
    checkClientRequestId(
      clientRequestId,
      maxLength: GameCollectionRemoteDataSource.maxClientRequestIdLength,
    );

    const action = 'Collection rating add';
    const failures = _CollectionFailures(_NotFoundMeaning.codedRow);
    final response = await sendForJson(
      () => _dio.post<String>(
        '$_basePath/$entryId/ratings',
        options: _plainBody,
        // `rating` goes even when null: the server reads null as a change
        // that cleared the rating, and refuses a body without it.
        data: {
          'rating': rating,
          'occurredOn': occurredOn.toWire(),
          'clientRequestId': clientRequestId,
        },
      ),
      action: action,
      family: failures,
    );
    return _singleRatingChange(response, action: action, family: failures);
  }

  @override
  Future<RatingChange> updateRating(
    String entryId,
    String ratingId, {
    int? rating,
    bool clearRating = false,
    PartialDate? occurredOn,
    bool clearDate = false,
  }) async {
    _checkEntryId(entryId);
    _checkRatingId(ratingId);
    // By name only: what the history says is the owner's.
    if (rating != null && clearRating) {
      throw ArgumentError.value(null, 'rating', 'is both set and cleared');
    }
    if (occurredOn != null && clearDate) {
      throw ArgumentError.value(null, 'occurredOn', 'is both set and cleared');
    }
    if (rating != null) _checkRating(rating);
    final body = <String, dynamic>{
      if (rating != null || clearRating) 'rating': rating,
      if (occurredOn != null || clearDate) 'occurredOn': occurredOn?.toWire(),
    };
    if (body.isEmpty) {
      throw ArgumentError.value(
        null,
        'fields',
        'at least one field must be set or cleared: the server rejects an '
            'empty patch with a 400',
      );
    }

    const action = 'Collection rating update';
    const failures = _CollectionFailures(_NotFoundMeaning.codedRow);
    final response = await sendForJson(
      () => _dio.patch<String>(
        '$_basePath/$entryId/ratings/$ratingId',
        options: _plainBody,
        data: body,
      ),
      action: action,
      family: failures,
    );
    return _singleRatingChange(response, action: action, family: failures);
  }

  @override
  Future<RatingChange> takeBackRating(String entryId, String ratingId) async {
    _checkEntryId(entryId);
    _checkRatingId(ratingId);

    const action = 'Collection rating take-back';
    const failures = _CollectionFailures(_NotFoundMeaning.codedRow);
    final response = await sendForJson(
      () => _dio.post<String>(
        '$_basePath/$entryId/ratings/$ratingId/retraction',
        options: _plainBody,
      ),
      action: action,
      family: failures,
    );
    return _singleRatingChange(response, action: action, family: failures);
  }

  @override
  Future<RatingChange> undoTakeBackRating(
    String entryId,
    String ratingId,
  ) async {
    _checkEntryId(entryId);
    _checkRatingId(ratingId);

    const action = 'Collection rating take-back undo';
    const failures = _CollectionFailures(_NotFoundMeaning.codedRow);
    final response = await sendForJson(
      () => _dio.delete<String>(
        '$_basePath/$entryId/ratings/$ratingId/retraction',
        options: _plainBody,
        queryParameters: const {},
      ),
      action: action,
      family: failures,
    );
    return _singleRatingChange(response, action: action, family: failures);
  }

  @override
  Future<List<RatingRevision>> fetchRatingRevisions(
    String entryId,
    String ratingId,
  ) async {
    _checkEntryId(entryId);
    _checkRatingId(ratingId);

    const action = 'Collection rating revisions';
    const failures = _CollectionFailures(_NotFoundMeaning.codedRow);
    final response = await sendForJson(
      () => _dio.get<String>(
        '$_basePath/$entryId/ratings/$ratingId/revisions',
        options: _plainBody,
        queryParameters: const {},
      ),
      action: action,
      family: failures,
    );
    return _list(
      response,
      key: 'revisions',
      action: action,
      family: failures,
      map: _mapRatingRevision,
    );
  }

  @override
  Future<RatingChange> restoreRatingRevision(
    String entryId,
    String ratingId,
    String revisionId,
  ) async {
    _checkEntryId(entryId);
    _checkRatingId(ratingId);
    _checkRevisionId(revisionId);

    const action = 'Collection rating restore';
    const failures = _CollectionFailures(_NotFoundMeaning.codedRow);
    final response = await sendForJson(
      () => _dio.post<String>(
        '$_basePath/$entryId/ratings/$ratingId/revisions/$revisionId/restore',
        options: _plainBody,
      ),
      action: action,
      family: failures,
    );
    return _singleRatingChange(response, action: action, family: failures);
  }

  // ── Reading the answer ──────────────────────────────────────────────

  /// Unwraps the `{ collection }` envelope every single-entry endpoint returns
  /// (the mutating ones wrap it alongside a localized `message`, which the
  /// client does not consume), mapping it with [map].
  T _singleEntry<T>(
    RemoteJson response, {
    required String action,
    required _CollectionFailures family,
    required T Function(Map<String, dynamic> json) map,
  }) {
    final entry = response.body['collection'];
    if (entry is! Map<String, dynamic>) {
      throw GameCollectionRemotePermanentException(
        '$action response missing a "collection" object',
        statusCode: response.status,
      );
    }
    return parseRemote(
      family,
      () => map(entry),
      action: action,
      status: response.status,
    );
  }

  /// Unwraps the `{ copy }` envelope the copy routes return, mapping it with
  /// [_mapCopy].
  CollectionCopy _singleCopy(
    RemoteJson response, {
    required String action,
    required _CollectionFailures family,
  }) {
    final copy = response.body['copy'];
    if (copy is! Map<String, dynamic>) {
      throw GameCollectionRemotePermanentException(
        '$action response missing a "copy" object',
        statusCode: response.status,
      );
    }
    return parseRemote(
      family,
      () => _mapCopy(copy),
      action: action,
      status: response.status,
    );
  }

  /// Unwraps the `{ ratingChange }` envelope the rating routes' writes return
  /// (#1134), mapping it with [_mapRatingChange].
  RatingChange _singleRatingChange(
    RemoteJson response, {
    required String action,
    required _CollectionFailures family,
  }) {
    final change = response.body['ratingChange'];
    if (change is! Map<String, dynamic>) {
      throw GameCollectionRemotePermanentException(
        '$action response missing a "ratingChange" object',
        statusCode: response.status,
      );
    }
    return parseRemote(
      family,
      () => _mapRatingChange(change),
      action: action,
      status: response.status,
    );
  }

  /// Unwraps the list under [key] a history route answers with (#1134),
  /// mapping each row with [map]. A missing list, or a row [map] can't read,
  /// is a 2xx this source cannot map.
  List<T> _list<T>(
    RemoteJson response, {
    required String key,
    required String action,
    required _CollectionFailures family,
    required T Function(Map<String, dynamic> json) map,
  }) {
    final rows = response.body[key];
    if (rows is! List<dynamic>) {
      throw GameCollectionRemotePermanentException(
        '$action response missing a "$key" list',
        statusCode: response.status,
      );
    }
    return parseRemote(
      family,
      () => [for (final row in rows) map(row as Map<String, dynamic>)],
      action: action,
      status: response.status,
    );
  }

  /// Maps a version of the copy [copyId] (#1134). Its values are read as a
  /// copy is, under the copy's id, which they don't carry. Its id and stamp
  /// are required.
  static CopyRevision _mapRevision(
    Map<String, dynamic> json, {
    required String copyId,
  }) => CopyRevision(
    id: json['id'] as String,
    createdAt: DateTime.parse(json['createdAt'] as String),
    values: _mapCopy({...json['values'] as Map<String, dynamic>, 'id': copyId}),
  );

  /// Maps a change of an entry's rating (#1134). Its id and stamp are
  /// required, and its rating is a whole number or null, which is a change
  /// that cleared it: one of another shape throws rather than reading as
  /// cleared, and since [_list] maps the history whole, one such row fails
  /// the whole read. A date this build can't read is unknown, as a copy's is.
  static RatingChange _mapRatingChange(Map<String, dynamic> json) =>
      RatingChange(
        id: json['id'] as String,
        createdAt: DateTime.parse(json['createdAt'] as String),
        rating: json['rating'] as int?,
        occurredOn: _partialDateOrNull(json['occurredOn']),
        retractedAt: _timestampOrNull(json['retractedAt']),
      );

  /// Maps a version of a change of an entry's rating (#1134), read as the
  /// change is. Its id, stamp and values are required.
  static RatingRevision _mapRatingRevision(Map<String, dynamic> json) {
    final values = json['values'] as Map<String, dynamic>;
    return RatingRevision(
      id: json['id'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String),
      rating: values['rating'] as int?,
      occurredOn: _partialDateOrNull(values['occurredOn']),
    );
  }

  /// Maps a read's row to the entry, its copies and the summary it embeds
  /// (#259, #1134).
  ///
  /// The summary is required here: a read's caller stores the entry, which it
  /// cannot do without the platform game and game the summary names. A row
  /// without it throws, and `parseRemote` files that as permanent.
  GameCollectionWithSummary _mapEntryWithSummary(Map<String, dynamic> json) =>
      (snapshot: _mapSnapshot(json), summary: _mapSummary(json));

  /// Maps the embedded `platformGame` object to a [PlatformGameSummary].
  ///
  /// The platform `slug` is not read: no table has a column for it. An empty
  /// image URL is none, as the columns can hold one: kept, it would stand in
  /// front of the artwork a list falls back to.
  static PlatformGameSummary _mapSummary(Map<String, dynamic> json) {
    final platformGame = json['platformGame'] as Map<String, dynamic>;
    final platform = platformGame['platform'] as Map<String, dynamic>;
    final game = platformGame['game'] as Map<String, dynamic>;
    return PlatformGameSummary(
      id: platformGame['id'] as String,
      platformId: platform['id'] as String,
      platformName: platform['name'] as String,
      image: nonEmptyString(platformGame['image']),
      thumbnail: nonEmptyString(platformGame['thumbnail']),
      // Present exactly when the platform carries `platformType`: an older
      // server sends none of the facts, and null tells the cache to leave
      // its values alone (#715).
      facts: platform.containsKey('platformType')
          ? PlatformGameSummaryFacts(
              platformType: platform['platformType'] is String
                  ? PlatformType.fromWire(platform['platformType'] as String)
                  : null,
              minPlayers: platformGame['minPlayers'] as int?,
              maxPlayers: platformGame['maxPlayers'] as int?,
              minPlayTime: platformGame['minPlayTime'] as int?,
              maxPlayTime: platformGame['maxPlayTime'] as int?,
            )
          : null,
      game: GameSummary(
        id: game['id'] as String,
        title: game['title'] as String,
        subtitle: game['subtitle'] as String?,
        image: nonEmptyString(game['image']),
        thumbnail: nonEmptyString(game['thumbnail']),
        contentType: game['contentType'] is String
            ? ContentType.fromWire(game['contentType'] as String)
            : null,
        baseGames: mapExpansionLinks(game['baseGames']),
        // Present exactly when the game carries `publishYear` (#715).
        facts: game.containsKey('publishYear')
            ? GameSummaryFacts(
                publishYear: game['publishYear'] as int?,
                minPlayers: game['minPlayers'] as int?,
                maxPlayers: game['maxPlayers'] as int?,
                minPlayTime: game['minPlayTime'] as int?,
                maxPlayTime: game['maxPlayTime'] as int?,
              )
            : null,
      ),
    );
  }

  /// Maps a server collection payload to the entry and the copies it holds
  /// (#1134).
  ///
  /// A row without `copies` holds none. A copy this build cannot read at all,
  /// one with no id, fails the row as permanent, like any row it cannot map.
  CollectionEntrySnapshot _mapSnapshot(Map<String, dynamic> json) {
    final copies = json['copies'];
    return CollectionEntrySnapshot(
      entry: _mapEntry(json),
      copies: switch (copies) {
        null => const [],
        final List<dynamic> rows => [
          for (final row in rows) _mapCopy(row as Map<String, dynamic>),
        ],
        _ => throw FormatException(
          '"copies" is ${copies.runtimeType}, expected a list',
        ),
      },
    );
  }

  /// Maps a copy by hand, rather than with [CollectionCopy.fromJson], so that a
  /// value this build cannot read is none and never fails the read (#1134): a
  /// newer server may send a condition or removal reason this build has no name
  /// for, a date in a form it cannot read, or a price of another shape. Only
  /// the copy's id is required.
  ///
  /// It names no value in a failure: what a copy says is the owner's alone.
  static CollectionCopy _mapCopy(Map<String, dynamic> json) => CollectionCopy(
    id: json['id'] as String,
    release: _mapCopyRelease(json['release']),
    condition: GameCondition.fromWireOrNull(_textOrNull(json['condition'])),
    acquiredOn: _partialDateOrNull(json['acquiredOn']),
    acquiredFrom: _textOrNull(json['acquiredFrom']),
    pricePaid: _moneyOrNull(json['pricePaid']),
    currentValue: _moneyOrNull(json['currentValue']),
    note: _textOrNull(json['note']),
    // An unreadable removedAt or retractedAt reads as null, by the tolerant
    // read rule above: a copy this build cannot date reads as owned.
    removedAt: _timestampOrNull(json['removedAt']),
    removedOn: _partialDateOrNull(json['removedOn']),
    removeReason: GameRemovalReason.fromWireOrNull(
      _textOrNull(json['removeReason']),
    ),
    retractedAt: _timestampOrNull(json['retractedAt']),
    createdAt: _timestampOrNull(json['createdAt']),
    clientRequestId: _textOrNull(json['clientRequestId']),
  );

  /// The body key of an entry field an update clears, spelled by the wire's
  /// own name and not by the enum's, which only happens to match it.
  static String _wireKey(ClearableEntryField field) => switch (field) {
    ClearableEntryField.rating => 'rating',
    ClearableEntryField.comment => 'comment',
  };

  /// The body key of a copy field an update clears. [_draftBody] writes the
  /// ones it sets.
  static String _copyWireKey(CopyField field) => switch (field) {
    CopyField.condition => 'condition',
    CopyField.acquiredOn => 'acquiredOn',
    CopyField.acquiredFrom => 'acquiredFrom',
    CopyField.pricePaid => 'pricePaid',
    CopyField.currentValue => 'currentValue',
    CopyField.note => 'note',
  };

  /// The edition a copy names, or null when there is none or it has no id.
  static CopyRelease? _mapCopyRelease(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final id = json['id'];
    if (id is! String) return null;
    final year = json['releaseYear'];
    return CopyRelease(
      id: id,
      editionName: _textOrNull(json['editionName']),
      releaseYear: year is int ? year : null,
    );
  }

  /// A price of the shape the server sends: whole minor units, zero or more,
  /// and a currency code. Anything else is none.
  static Money? _moneyOrNull(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final amount = json['amount'];
    final currency = json['currency'];
    if (amount is! int || amount < 0 || currency is! String) return null;
    return Money(amount: amount, currency: currency);
  }

  static PartialDate? _partialDateOrNull(Object? json) =>
      json is String ? PartialDate.tryParse(json) : null;

  static DateTime? _timestampOrNull(Object? json) =>
      json is String ? DateTime.tryParse(json) : null;

  static String? _textOrNull(Object? json) => json is String ? json : null;

  /// A draft as the body of a copy: the fields the person said, and no
  /// others. It names no release (#678).
  static Map<String, dynamic> _draftBody(CopyDraft draft) => {
    'condition': ?draft.condition?.toWire(),
    'acquiredOn': ?draft.acquiredOn?.toWire(),
    'acquiredFrom': ?draft.acquiredFrom,
    'pricePaid': ?_moneyBody(draft.pricePaid),
    'currentValue': ?_moneyBody(draft.currentValue),
    'note': ?draft.note,
  };

  static Map<String, dynamic>? _moneyBody(Money? money) => money == null
      ? null
      : {'amount': money.amount, 'currency': money.currency};

  /// Maps a server collection payload to the domain [GameCollection].
  ///
  /// Explicit field mapping (not [GameCollection.fromJson]) keeps the server
  /// representation decoupled from the local-persistence representation: the
  /// response carries fields the model doesn't (`visibility`, `deleteReason`,
  /// `copies`, which [_mapSnapshot] reads — #253, #264, #1134 — and the
  /// `platformGame` summary, which [_mapSummary] reads for the two reads) and
  /// omits the client-only sync flags, which default to `false` for this
  /// server-confirmed row.
  GameCollection _mapEntry(Map<String, dynamic> json) => GameCollection(
    id: json['id'] as String,
    userId: json['userId'] as String,
    platformGameId: json['platformGameId'] as String,
    medium: GameMedium.fromWire(json['medium'] as String),
    quantity: json['quantity'] as int,
    rating: json['rating'] as int?,
    playCount: json['playCount'] as int?,
    playAgain: json['playAgain'] as bool?,
    favorite: json['favorite'] as bool?,
    comment: json['comment'] as String?,
    lastPlayed: dateOrNull(json['lastPlayed']),
    lastUpdated: dateOrNull(json['lastUpdated']),
    deletedAt: dateOrNull(json['deletedAt']),
    createdAt: DateTime.parse(json['createdAt'] as String),
    updatedAt: DateTime.parse(json['updatedAt'] as String),
  );

  // ── Guards: requests the server is guaranteed to reject ─────────────

  /// One path segment of URL-safe characters: an entry id that can only
  /// reach the route it names. Every id the server mints is a cuid2, which
  /// this accepts.
  static final RegExp _wellFormedId = RegExp(r'^[A-Za-z0-9_-]{1,128}$');

  /// The id goes into the path as it stands, so one that could leave the
  /// entry route is refused before the request; see the argument section on
  /// [GameCollectionRemoteDataSource] (#121).
  void _checkEntryId(String id) {
    if (!_wellFormedId.hasMatch(id)) {
      throw ArgumentError.value(
        id,
        'id',
        'is not a well-formed entry id, so the request could reach another '
            'route',
      );
    }
  }

  /// The same rule for a copy id, which goes into the path after the entry's,
  /// so one that left its segment would reach another copy route or none.
  void _checkCopyId(String id) {
    if (!_wellFormedId.hasMatch(id)) {
      throw ArgumentError.value(
        id,
        'copyId',
        'is not a well-formed copy id, so the request could reach another '
            'route',
      );
    }
  }

  /// The same rule for a copy's version, or a rating change's, whose id goes
  /// into the path last.
  void _checkRevisionId(String id) {
    if (!_wellFormedId.hasMatch(id)) {
      throw ArgumentError.value(
        id,
        'revisionId',
        'is not a well-formed revision id, so the request could reach another '
            'route',
      );
    }
  }

  /// The same rule for a change of an entry's rating (#1134), whose id goes
  /// into the path after the entry's.
  void _checkRatingId(String id) {
    if (!_wellFormedId.hasMatch(id)) {
      throw ArgumentError.value(
        id,
        'ratingId',
        'is not a well-formed rating change id, so the request could reach '
            'another route',
      );
    }
  }

  /// A rating the server takes, [GameCollectionRemoteDataSource.minRating] to
  /// [GameCollectionRemoteDataSource.maxRating]. Another is refused before the
  /// request, by name: the server answers it with a 400.
  static void _checkRating(int rating) {
    if (rating < GameCollectionRemoteDataSource.minRating ||
        rating > GameCollectionRemoteDataSource.maxRating) {
      throw ArgumentError.value(
        null,
        'rating',
        'must be ${GameCollectionRemoteDataSource.minRating} to '
            '${GameCollectionRemoteDataSource.maxRating}',
      );
    }
  }
}

/// How the collection source builds its failures for the shared classifier.
///
/// [notFound] is what a 404 means for the request being made; see
/// [_NotFoundMeaning].
///
/// A 403 has no per-request reading, which is why only the 404 needs a
/// meaning: the API refuses an entry the actor may not see with a 404, not a
/// 403 (#365). The shared rule that a 403 without the envelope is a proxy or
/// WAF block rests on every 403 reaching these routes carrying a message, so
/// that Nest renders the envelope. There are two producers: the policy guard
/// on the controller, and the actor middleware applied to every route ahead
/// of it, which refuses an impersonated session with a raw literal rather
/// than a translation key. Both carry a message. A messageless 403 added to
/// either would be read as a proxy block and retried (#263), so those two are
/// where to look.
final class _CollectionFailures
    extends RemoteFailureFamily<GameCollectionRemoteException> {
  const _CollectionFailures(this.notFound)
    : super(
        transient: GameCollectionRemoteTransientException.new,
        permanent: GameCollectionRemotePermanentException.new,
      );

  final _NotFoundMeaning notFound;

  /// Reads an enveloped 404 as a statement about a row, which is only
  /// available when the application answered. A gateway or proxy answers 404
  /// too, and the shared rules already keep that transient, so every 404 this
  /// hook sees carries the envelope.
  ///
  /// This matters most for a removal: [_NotFoundMeaning.alreadyRemoved] tells
  /// the drain to mark the operation completed, and doing that for a request
  /// the service never saw would silently discard the user's deletion (the
  /// entry then reappears on the next hydrate). A patch has the same shape one
  /// step removed: [_NotFoundMeaning.missingRow] is permanent, so a proxy 404
  /// would park the user's edit (#121).
  ///
  /// [_NotFoundMeaning.unreachableEndpoint] claims nothing, so the shared 404
  /// default makes it transient: a collection list is never absent, so even
  /// an application 404 there means the route is not registered, a deployment
  /// fault rather than data. Every other refusal takes the shared default.
  @override
  GameCollectionRemoteException? refused(RemoteRefusal refusal) {
    // Read off the body whether or not it is the whole envelope: a refusal
    // that names its row or its rule is coded, and a coded body need not carry
    // `statusCode` and `error` (#1134).
    final code = CollectionErrorCode.fromWire(
      apiErrorField(refusal.body, 'code'),
    );

    if (refusal.status != 404) return _permanentWith(refusal, code);

    return switch (notFound) {
      _NotFoundMeaning.alreadyRemoved => GameCollectionAlreadyRemovedException(
        refusal.message,
        statusCode: refusal.status,
        cause: refusal.cause,
      ),
      _NotFoundMeaning.missingRow => GameCollectionNotFoundException(
        refusal.message,
        statusCode: refusal.status,
        cause: refusal.cause,
      ),
      _NotFoundMeaning.codedRow => switch (code) {
        CollectionErrorCode.copyNotFound => GameCollectionCopyNotFoundException(
          refusal.message,
          statusCode: refusal.status,
          cause: refusal.cause,
        ),
        CollectionErrorCode.entryNotFound => GameCollectionNotFoundException(
          refusal.message,
          statusCode: refusal.status,
          cause: refusal.cause,
        ),
        // No code, or one that is not a row of the API's (`ROUTE_NOT_FOUND`):
        // an enveloped 404 that names nothing is an unmatched route, and the
        // shared default makes it transient.
        null => null,
        // A row the API names that is neither: a release or a platform game
        // that is gone. The same request meets the same answer.
        _ => _permanentWith(refusal, code),
      },
      _NotFoundMeaning.unreachableEndpoint => null,
    };
  }

  /// A refusal that carries its code, or null to take the shared default,
  /// which is the same permanent failure with none.
  GameCollectionRemotePermanentException? _permanentWith(
    RemoteRefusal refusal,
    CollectionErrorCode? code,
  ) => code == null
      ? null
      : GameCollectionRemotePermanentException(
          refusal.message,
          statusCode: refusal.status,
          cause: refusal.cause,
          code: code,
        );
}
