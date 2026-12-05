import 'package:dio/dio.dart';
import 'package:dio_network/src/games/game_search_wire.dart';
import 'package:dio_network/src/games/game_summary_json.dart';
import 'package:dio_network/src/network/api_error_envelope.dart';
import 'package:dio_network/src/network/json_reads.dart';
import 'package:dio_network/src/network/non_empty_string.dart';
import 'package:dio_network/src/network/remote_failure.dart';
import 'package:dio_network/src/network/request_guards.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// What a request's path names, which is what lets an application 404 mean
/// that thing is gone. A list or write route names nothing: see
/// [_GamesFailures.row].
enum _Row { game, importBatch }

/// [GamesRemoteDataSource] over a **per-server** Dio instance (#42, #43).
///
/// The body is asked for as a `String` with the response type pinned on
/// every request, and `sendForJson` decodes it after the status is read and
/// classifies a failure through [_GamesFailures]. It does not build or own
/// its Dio; the network installer constructs it from the per-server
/// container.
///
/// Failure taxonomy and mapping per the [GamesRemoteDataSource] contract.
class GamesRemoteDataSourceImpl implements GamesRemoteDataSource {
  const GamesRemoteDataSourceImpl(this._dio);

  final Dio _dio;

  static const String _basePath = '/api/games';

  /// How long a search may wait for its answer.
  ///
  /// The server waits for every DataGateway, for up to 15 seconds
  /// (`game-search.service.ts`), and then still has to answer. The factories'
  /// ten-second receive timeout would fail every search a slow DataGateway
  /// holds up, so this one request gets the cutoff plus room for the
  /// server's own work and the transfer.
  static const Duration searchReceiveTimeout = Duration(seconds: 25);

  /// See `GameCollectionRemoteDataSourceImpl._plainBody`. A fresh instance per
  /// call, because `Options` is mutable.
  static Options get _plainBody => Options(responseType: ResponseType.plain);

  @override
  Future<PaginatedResult<Game>> fetchPage({
    int page = 1,
    int limit = GamesRemoteDataSource.maxPageSize,
    GameSort sort = GameSort.title,
  }) async {
    checkPage(
      page: page,
      limit: limit,
      maxSize: GamesRemoteDataSource.maxPageSize,
      maxDepth: GamesRemoteDataSource.maxDepth,
    );

    const action = 'Game catalog';
    const failures = _GamesFailures();
    return sendForParsed(
      () => _dio.get<String>(
        _basePath,
        options: _plainBody,
        queryParameters: {
          'page': page,
          'limit': limit,
          // Title is the server's default, so only the other order is named.
          if (sort != GameSort.title) 'sort': sort.wire,
        },
      ),
      action: action,
      family: failures,
      map: (body) => PaginatedResult.fromEnvelope(
        body,
        key: 'games',
        item: _mapGame,
      ),
    );
  }

  @override
  Future<List<GameSummary>> fetchRandom({
    int size = GamesRemoteDataSource.defaultSampleSize,
  }) async {
    checkSampleSize(size);

    const action = 'Random games';
    const failures = _GamesFailures();
    return sendForParsed(
      () => _dio.get<String>(
        '$_basePath/random',
        options: _plainBody,
        queryParameters: {'size': size},
      ),
      action: action,
      family: failures,
      map: (body) {
        final rows = body['games'];
        if (rows is! List) {
          throw const FormatException('response is missing a "games" array');
        }
        return [
          for (final row in rows.cast<Map<String, dynamic>>())
            mapGameSummary(row),
        ];
      },
    );
  }

  @override
  Future<GameWithPlatformGames> fetchGame(String id) async {
    _checkGameId(id);

    const action = 'Game fetch';
    const failures = _GamesFailures(row: _Row.game);
    return sendForParsed(
      () => _dio.get<String>('$_basePath/$id', options: _plainBody),
      action: action,
      family: failures,
      map: (body) {
        final row = requireObject(body['game'], 'game');
        return (game: _mapGame(row), platformGames: _mapPlatformGames(row));
      },
    );
  }

  @override
  Future<GameSearchResults> search(
    String query, {
    int limit = GamesRemoteDataSource.searchPageSize,
    int offset = 0,
    GameSearchFilter filter = const GameSearchFilter(),
    GameSearchSources sources = const GameSearchSources(),
  }) async {
    checkSearchArguments(
      limit: limit,
      offset: offset,
      filter: filter,
      sources: sources,
    );

    const action = 'Game search';
    const failures = _GamesFailures();
    return sendForParsed(
      () => _dio.get<String>(
        '$_basePath/search',
        options: _plainBody.copyWith(receiveTimeout: searchReceiveTimeout),
        queryParameters: {
          'query': query,
          'limit': limit,
          'offset': offset,
          // Comma-separated: the server's list transform reads that and the
          // repeated form alike, and this one does not depend on how the
          // injected Dio formats a list. The source fields are sent only
          // when the choice narrows, so a server older than them sees the
          // request it always has (#795, #634).
          for (final MapEntry(:key, :value) in <MapEntry<String, Object>>[
            ...searchSourceFields(sources).entries,
            ...searchFilterFields(filter).entries,
          ])
            key: switch (value) {
              List() => value.join(','),
              bool() => '$value',
              _ => value,
            },
        },
      ),
      action: action,
      family: failures,
      map: _mapSearchResults,
    );
  }

  @override
  Future<GameSearchResults> fetchExpansions(GameExpansionsTarget target) async {
    switch (target) {
      case DataGatewayExpansionsTarget(:final gatewayId, :final externalId):
        if (gatewayId.isEmpty) {
          throw ArgumentError.value(gatewayId, 'gatewayId', 'is empty');
        }
        if (externalId.isEmpty) {
          throw ArgumentError.value(externalId, 'externalId', 'is empty');
        }
      case ServerGameExpansionsTarget(:final gameId):
        _checkGameId(gameId);
    }

    const action = 'Game expansions fetch';
    final failures = _GamesFailures(
      row: target is ServerGameExpansionsTarget ? _Row.game : null,
    );
    return sendForParsed(
      () => _dio.get<String>(
        '$_basePath/search/expansions',
        options: _plainBody.copyWith(receiveTimeout: searchReceiveTimeout),
        queryParameters: switch (target) {
          DataGatewayExpansionsTarget(:final gatewayId, :final externalId) => {
            'gatewayId': gatewayId,
            'externalId': externalId,
          },
          ServerGameExpansionsTarget(:final gameId) => {'gameId': gameId},
        },
      ),
      action: action,
      family: failures,
      map: _mapSearchResults,
    );
  }

  @override
  Future<GameImportReceipt> startImport({
    required String gatewayId,
    required String externalId,
    required String correlationId,
    List<String> expansionExternalIds = const [],
  }) async {
    if (gatewayId.isEmpty) {
      throw ArgumentError.value(gatewayId, 'gatewayId', 'is empty');
    }
    if (externalId.isEmpty) {
      throw ArgumentError.value(externalId, 'externalId', 'is empty');
    }
    _checkUuid(correlationId, 'correlationId');

    const action = 'Game import start';
    const failures = _GamesFailures();
    return sendForParsed(
      () => _dio.post<String>(
        '$_basePath/import',
        options: _plainBody,
        // No `locale`: it is optional on the server, and none is what #43
        // imports with. `expansionExternalIds` is left out when empty, so
        // the request is the base game's alone (#713).
        data: {
          'gatewayId': gatewayId,
          'externalId': externalId,
          'correlationId': correlationId,
          if (expansionExternalIds.isNotEmpty)
            'expansionExternalIds': expansionExternalIds,
        },
      ),
      action: action,
      family: failures,
      map: (body) => GameImportReceipt(
        batchId: body['batchId'] as String,
        baseJobId: body['baseJobId'] as String,
        correlationId: body['correlationId'] as String,
      ),
    );
  }

  @override
  Future<ImportBatch> fetchImport(String batchId) async {
    // The server's ParseUUIDPipe refuses anything else with a 400, and the id
    // goes into the path as it stands.
    _checkUuid(batchId, 'batchId');

    const action = 'Game import poll';
    const failures = _GamesFailures(row: _Row.importBatch);
    return sendForParsed(
      () => _dio.get<String>('$_basePath/import/$batchId', options: _plainBody),
      action: action,
      family: failures,
      map: _mapImportBatch,
    );
  }

  @override
  Future<List<ImportBatch>> fetchImports({
    int limit = GamesRemoteDataSource.importsPageSize,
  }) async {
    checkPage(
      page: 1,
      limit: limit,
      maxSize: GamesRemoteDataSource.maxPageSize,
      maxDepth: GamesRemoteDataSource.maxDepth,
    );

    const action = 'Game imports list';
    // A list route names no row: a 404 on it means the route is not
    // deployed, not that an import is gone.
    const failures = _GamesFailures();
    return sendForParsed(
      () => _dio.get<String>(
        '$_basePath/import',
        options: _plainBody,
        queryParameters: {'page': '1', 'limit': '$limit'},
      ),
      action: action,
      family: failures,
      map: (body) {
        final rows = body['batches'];
        if (rows is! List) {
          throw const FormatException('response is missing a "batches" array');
        }
        // A caller follows several imports by this one list, and the rest
        // of it is whatever else the user has imported: a row that can't be
        // read is left out, so it doesn't fail the others. With none that
        // can, the server's answer isn't the contract's.
        final batches = [for (final row in rows) ?_tryMapImportBatch(row)];
        if (rows.isNotEmpty && batches.isEmpty) {
          throw const FormatException('no row of "batches" can be read');
        }
        return batches;
      },
    );
  }

  // ── Games ───────────────────────────────────────────────────────────

  /// Maps a game row, a catalog row or the detail's, field by field.
  ///
  /// The relation lists stay empty: see "What the mapping keeps and drops" on
  /// [GamesRemoteDataSource].
  static Game _mapGame(Map<String, dynamic> json) => Game(
    id: json['id'] as String,
    title: json['title'] as String,
    subtitle: json['subtitle'] as String?,
    description: json['description'] as String?,
    // The column can hold an empty string: the server's own search reads
    // one as no thumbnail.
    image: nonEmptyString(json['image']),
    thumbnail: nonEmptyString(json['thumbnail']),
    publishYear: json['publishYear'] as int?,
    minPlayers: json['minPlayers'] as int?,
    maxPlayers: json['maxPlayers'] as int?,
    minPlayTime: json['minPlayTime'] as int?,
    maxPlayTime: json['maxPlayTime'] as int?,
    minAge: json['minAge'] as int?,
    // Prisma `Float` columns: JSON writes 3.0 as 3, which decodes as an int.
    complexity: (json['complexity'] as num?)?.toDouble(),
    totalPlayCount: json['totalPlayCount'] as int? ?? 0,
    averageRating: (json['averageRating'] as num?)?.toDouble(),
    bayesRating: (json['bayesRating'] as num?)?.toDouble(),
    ratingsCount: json['ratingsCount'] as int?,
    ownedByCount: json['ownedByCount'] as int? ?? 0,
    contentType: ContentType.fromWire(json['contentType'] as String),
    baseGames: mapExpansionLinks(json['baseGames']) ?? const [],
    reach: _reach(json['reach']),
    createdById: json['createdById'] as String?,
    deletedAt: _date(json['deletedAt']),
    createdAt: DateTime.parse(json['createdAt'] as String),
    updatedAt: DateTime.parse(json['updatedAt'] as String),
  );

  /// A missing reach, or one this client does not know, reads as unknown
  /// rather than failing the page the game is on. Nothing decides a read by
  /// it: the cache answers by what the server sent each user (#434). A strict
  /// read here is how a renamed field failed every catalog page (#602).
  static Reach _reach(Object? wire) =>
      wire is String ? Reach.fromWire(wire) : Reach.unknown;

  static DateTime? _date(Object? wire) =>
      wire is String ? DateTime.parse(wire) : null;

  /// The detail's `platformGames`: full records, in the order the server sent
  /// them, read from the shape backend#791 settled
  /// (`PLATFORM_GAME_DETAIL_SELECT`).
  ///
  /// A row missing what a [PlatformGame] requires (its id, its game's, its
  /// platform's id and name, and both timestamps) is skipped rather than
  /// failing the game it came with: the game is what the detail screen is
  /// for. The platform's type is kept (an absent one reads as none, one this
  /// client does not know as [PlatformType.unknown]); its abbreviation still
  /// is not, because the record has no field for it. A server older than
  /// backend#791 sends no list, which reads as none.
  static List<PlatformGame> _mapPlatformGames(Map<String, dynamic> row) {
    final rows = row['platformGames'];
    if (rows is! List) return const [];

    return [
      for (final entry in rows)
        if (entry case {
          'id': final String id,
          'gameId': final String gameId,
          'createdAt': final String createdAt,
          'updatedAt': final String updatedAt,
          'platform':
              {
                'id': final String platformId,
                'name': final String platformName,
              } &&
              final Map<String, dynamic> platform,
        })
          if ((DateTime.tryParse(createdAt), DateTime.tryParse(updatedAt))
              case (final DateTime created, final DateTime updated))
            PlatformGame(
              id: id,
              gameId: gameId,
              platformId: platformId,
              platformName: platformName,
              platformType: switch (platform['platformType']) {
                final String type => PlatformType.fromWire(type),
                _ => null,
              },
              minPlayers: entry['minPlayers'] as int?,
              maxPlayers: entry['maxPlayers'] as int?,
              minPlayTime: entry['minPlayTime'] as int?,
              maxPlayTime: entry['maxPlayTime'] as int?,
              // Empty strings read as none, as the game's do.
              image: nonEmptyString(entry['image']),
              thumbnail: nonEmptyString(entry['thumbnail']),
              supportsSolo: entry['supportsSolo'] as bool? ?? false,
              supportsLocal: entry['supportsLocal'] as bool? ?? false,
              supportsOnline: entry['supportsOnline'] as bool? ?? false,
              hasAsyncPlay: entry['hasAsyncPlay'] as bool? ?? false,
              hasRealtime: entry['hasRealtime'] as bool? ?? false,
              hasTutorial: entry['hasTutorial'] as bool? ?? false,
              createdAt: created,
              updatedAt: updated,
            ),
    ];
  }

  // ── Search ──────────────────────────────────────────────────────────

  /// The server's name for this half of its results.
  static const String _localSource = 'local';

  static GameSearchResults _mapSearchResults(Map<String, dynamic> body) {
    final bySource = body['resultsBySource'];
    if (bySource is! Map<String, dynamic>) {
      throw const FormatException(
        'response is missing the "resultsBySource" object',
      );
    }

    List<GameSearchHit> hits(Object? rows) => [
      for (final row in (rows! as List).cast<Map<String, dynamic>>())
        mapSearchHit(row),
    ];

    final errors = body['errors'] as Map<String, dynamic>? ?? const {};
    return GameSearchResults(
      local: bySource.containsKey(_localSource)
          ? hits(bySource[_localSource])
          : const [],
      byDataGateway: {
        for (final entry in bySource.entries)
          if (entry.key != _localSource) entry.key: hits(entry.value),
      },
      failedDataGateways: errors.keys.toSet(),
      rateLimitedDataGateways: _sources(body['rateLimitedSources']),
      unavailableDataGateways: _sources(body['unavailableSources']),
      unfilterableDataGateways: _sources(body['unfilterableSources']),
    );
  }

  static Set<String> _sources(Object? wire) =>
      wire == null ? const {} : (wire as List).cast<String>().toSet();

  // ── Import ──────────────────────────────────────────────────────────

  /// Maps a polled batch field by field, as `toBatchDto` builds it.
  static ImportBatch _mapImportBatch(Map<String, dynamic> json) => ImportBatch(
    batchId: json['batchId'] as String,
    correlationId: json['correlationId'] as String,
    status: ImportBatchStatus.fromWire(json['status'] as String),
    jobs: [
      for (final row in (json['jobs'] as List).cast<Map<String, dynamic>>())
        _mapImportJob(row),
    ],
  );

  /// The batch in [row], or null where it can't be read.
  static ImportBatch? _tryMapImportBatch(Object? row) {
    if (row is! Map<String, dynamic>) return null;
    try {
      return _mapImportBatch(row);
    } on FormatException {
      return null;
      // A field of another type fails its cast in _mapImportBatch.
      // ignore: avoid_catching_errors
    } on TypeError {
      return null;
    }
  }

  /// Maps one job, as `toJobDto` builds it. A field the server leaves out
  /// until the job has a result reads as absent.
  ///
  /// Not read: `requestedExpansions`, and the `thumbnail`, `error` message
  /// and times, which nothing shows.
  static ImportJob _mapImportJob(Map<String, dynamic> json) => ImportJob(
    jobId: json['jobId'] as String,
    status: ImportJobStatus.fromWire(json['status'] as String),
    origin: _origin(json['origin']),
    parentJobId: json['parentJobId'] as String?,
    externalId: json['externalId'] as String,
    gameId: json['gameId'] as String?,
    gameTitle: json['gameTitle'] as String?,
    platformGames: [
      for (final pg
          in (json['platformGames'] as List? ?? const [])
              .cast<Map<String, dynamic>>())
        ImportPlatformGame(
          platformId: pg['platformId'] as String,
          platformGameId: pg['platformGameId'] as String,
        ),
    ],
    errorCode: switch (json['errorCode'] as String?) {
      final code? => ImportErrorCode.fromWire(code),
      null => null,
    },
  );

  /// A job written before backend#971 has no origin, and the server leaves
  /// the key out.
  static ImportJobOrigin _origin(Object? wire) =>
      wire is String ? ImportJobOrigin.fromWire(wire) : ImportJobOrigin.unknown;

  // ── Guards: requests the server is guaranteed to reject ─────────────

  /// One path segment of URL-safe characters: a game id that can only reach
  /// the route it names. Every id the server mints is a cuid2, which this
  /// accepts. The collection remote's rule (#121).
  static final RegExp _wellFormedId = RegExp(r'^[A-Za-z0-9_-]{1,128}$');

  /// The id goes into the path as it stands, so one that could leave the
  /// game route is refused before the request: its 404 would read as a
  /// missing game.
  void _checkGameId(String id) {
    if (!_wellFormedId.hasMatch(id)) {
      throw ArgumentError.value(
        id,
        'id',
        'is not a well-formed game id, so the request could reach another '
            'route',
      );
    }
  }

  /// A UUID of any version, which is what the import routes accept for a
  /// correlation id (`@IsUUID`) and a batch id (`ParseUUIDPipe`).
  static final RegExp _uuid = RegExp(
    '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-'
    r'[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  void _checkUuid(String value, String name) {
    if (!_uuid.hasMatch(value)) {
      throw ArgumentError.value(
        value,
        name,
        'is not a UUID, which the server refuses with a 400',
      );
    }
  }
}

/// How the games source builds its failures for the shared classifier.
final class _GamesFailures extends RemoteFailureFamily<GamesRemoteException> {
  const _GamesFailures({this.row})
    : super(
        transient: GamesRemoteTransientException.new,
        permanent: GamesRemotePermanentException.new,
      );

  /// What the path names, which is what lets an application 404 mean that it
  /// is gone. Null for a list or write route: those are never absent, so
  /// their 404 means the route is not deployed.
  final _Row? row;

  /// Every answer here is a conclusion about the caller or about a game,
  /// which only the application's own envelope licenses. The shared rules
  /// have already made a 403 or 404 without it transient, so every one this
  /// hook sees carries it. A 403 is [GamesForbiddenException]. A 404 is a
  /// missing game or import batch only when the path names one ([row]): Nest
  /// answers an unregistered route with this same envelope, so on a list or
  /// write route even an application 404 takes the shared default,
  /// transient.
  @override
  GamesRemoteException? refused(RemoteRefusal refusal) {
    final status = refusal.status;
    return switch ((status, row)) {
      (403, _) => GamesForbiddenException(
        refusal.message,
        statusCode: status,
        cause: refusal.cause,
        apiMessage: apiErrorField(refusal.body, 'message'),
      ),
      (404, _Row.game) => GameNotFoundException(
        refusal.message,
        statusCode: status,
        cause: refusal.cause,
      ),
      (404, _Row.importBatch) => GameImportNotFoundException(
        refusal.message,
        statusCode: status,
        cause: refusal.cause,
      ),
      _ => null,
    };
  }
}
