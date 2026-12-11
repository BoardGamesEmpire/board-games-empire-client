import 'package:dio/dio.dart';
import 'package:dio_network/src/games/game_summary_json.dart';
import 'package:dio_network/src/household/game_pool_json.dart';
import 'package:dio_network/src/household/household_member_json.dart';
import 'package:dio_network/src/network/api_error_envelope.dart';
import 'package:dio_network/src/network/json_reads.dart';
import 'package:dio_network/src/network/read_all_pages.dart';
import 'package:dio_network/src/network/remote_failure.dart';
import 'package:dio_network/src/network/request_guards.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// [HouseholdRemoteDataSource] over a **per-server** Dio instance (#39).
///
/// The path is relative — the per-server Dio carries the base URL
/// (path-prefix deployments included). The BetterAuth session the endpoint
/// requires is attached below this class: by the per-server auth plumbing
/// (TokenInterceptor) on native, and by the browser, as its session cookie,
/// on web. This class adds no auth handling of its own; it is constructed
/// from the per-server container by the network installer (#39 wiring), so
/// unlike `WellKnownClientImpl` it does **not** build or own its Dio, and it
/// is intentionally **not** an injectable global singleton (the per-server
/// Dio is outside the global graph).
///
/// The body is asked for as a `String` with the response type pinned on
/// every request, and `sendForJson` decodes it after the status is read and
/// classifies a failure through [_HouseholdFailures].
///
/// Failure taxonomy per the [HouseholdRemoteDataSource] contract — see that
/// interface for the transient/permanent split.
class HouseholdRemoteDataSourceImpl implements HouseholdRemoteDataSource {
  const HouseholdRemoteDataSourceImpl(this._dio);

  final Dio _dio;

  static const String _basePath = '/api/households';

  /// Pinned on every request rather than inherited from the injected Dio.
  ///
  /// Asking for `Response<String>` is not sufficient on its own: `fetch`'s
  /// forcing block is skipped when the instance's `responseType` is already
  /// `bytes`/`stream` (`dio_mixin.dart:419-421`), and `assureResponse` then
  /// casts the body to `String` anyway (`:807`). That `TypeError` escapes as
  /// `DioException(type: unknown)` with no response attached — the same
  /// status-losing failure #265 fixed here, arriving by a different route.
  /// #360 finished generalising this: every `_dio` call site under
  /// `packages/network/*/lib` now pins `responseType` per request.
  ///
  /// A fresh instance per call: `Options` is mutable, and one shared between
  /// the request methods is a shared mutable default waiting to be edited.
  static Options get _plainBody => Options(responseType: ResponseType.plain);

  @override
  Future<PaginatedResult<RestorableHousehold>> fetchRestorableHouseholds({
    int page = 1,
    int limit = HouseholdRemoteDataSource.maxPageSize,
  }) async {
    checkPage(
      page: page,
      limit: limit,
      maxSize: HouseholdRemoteDataSource.maxPageSize,
      maxDepth: HouseholdRemoteDataSource.maxPageDepth,
    );

    // A fixed route, like the list: an enveloped 404 is no statement about a
    // row, so it stays transient (#297).
    const action = 'Restorable household list';
    const failures = _HouseholdFailures();
    return sendForParsed(
      () => _dio.get<String>(
        '$_basePath/restorable',
        options: _plainBody,
        queryParameters: {'page': page, 'limit': limit},
      ),
      action: action,
      family: failures,
      map: (body) => PaginatedResult.fromEnvelope(
        body,
        key: 'households',
        item: _mapRestorableHousehold,
      ),
    );
  }

  @override
  Future<PaginatedResult<HouseholdWithMembers>> fetchHouseholds({
    int page = 1,
    int limit = HouseholdRemoteDataSource.maxPageSize,
  }) async {
    checkPage(
      page: page,
      limit: limit,
      maxSize: HouseholdRemoteDataSource.maxPageSize,
      maxDepth: HouseholdRemoteDataSource.maxPageDepth,
    );

    const action = 'Household list';
    const failures = _HouseholdFailures();
    return sendForParsed(
      () => _dio.get<String>(
        _basePath,
        options: _plainBody,
        queryParameters: {'page': page, 'limit': limit},
      ),
      action: action,
      family: failures,
      map: (body) => PaginatedResult.fromEnvelope(
        body,
        key: 'households',
        item: _mapHouseholdWithMembers,
      ),
    );
  }

  @override
  Future<GamePoolSample> fetchGamePoolSample({
    int size = GamesRemoteDataSource.defaultSampleSize,
  }) async {
    checkSampleSize(size);

    const action = 'Household game pool sample';
    const failures = _HouseholdFailures();
    return sendForParsed(
      () => _dio.get<String>(
        '$_basePath/game-pool/random',
        options: _plainBody,
        queryParameters: {'size': size},
      ),
      action: action,
      family: failures,
      map: (body) {
        final games = body['games'];
        final gameCount = body['gameCount'];
        if (games is! List) {
          throw const FormatException('response is missing a "games" array');
        }
        // Read strictly: a count defaulted to 0 would tell a user with games
        // that they have none.
        if (gameCount is! int) {
          throw FormatException(
            'response "gameCount" is ${gameCount.runtimeType}, expected an int',
          );
        }
        return (
          games: [
            for (final row in games.cast<Map<String, dynamic>>())
              mapGameSummary(row),
          ],
          gameCount: gameCount,
        );
      },
    );
  }

  @override
  Future<List<GamePoolGame>> fetchGamePool(
    String householdId, {
    Future<void>? cancelled,
  }) async {
    checkPathId(householdId, name: 'householdId');

    const action = 'Household game pool';
    // The path names one household, so an enveloped 404 is the service
    // saying it is gone.
    const failures = _HouseholdFailures(rowRoute: true);
    final path = '$_basePath/${Uri.encodeComponent(householdId)}/games';

    // One token for the whole read. However `cancelled` completes, the read
    // stops: Dio fails the request that is out, and no later page is sent.
    final token = CancelToken();
    cancelled?.whenComplete(token.cancel).ignore();

    // A game added mid-read shifts the offsets of the title order, so a later
    // page can repeat a game an earlier one held: the first is kept.
    return readAllPages(
      fetchPage: (page) => sendForJson(
        () => _dio.get<String>(
          path,
          options: _plainBody,
          queryParameters: {
            'page': page,
            'limit': HouseholdRemoteDataSource.maxPageSize,
          },
          cancelToken: token,
        ),
        action: action,
        family: failures,
      ),
      family: failures,
      action: action,
      key: 'games',
      noun: 'game',
      item: mapGamePoolGame,
      idOf: (game) => game.gameId,
      contradiction: (message, status) =>
          HouseholdRemotePermanentException(message, statusCode: status),
      cancelled: cancelled,
    );
  }

  @override
  Future<Household> createHousehold({
    required String name,
    required String clientRequestId,
    String? description,
    String? image,
    Reach? reach,
  }) async {
    checkClientRequestId(
      clientRequestId,
      maxLength: HouseholdRemoteDataSource.maxClientRequestIdLength,
    );
    // Checked here, not by toWire inside the request, which the shared
    // classifier would wrap as a transient failure and the drain retry.
    if (reach == Reach.unknown) {
      throw ArgumentError.value(reach, 'reach', 'has no wire name');
    }
    return _sendForHousehold(
      () => _dio.post<String>(
        '/api/households',
        options: _plainBody,
        data: {
          'name': name,
          'clientRequestId': clientRequestId,
          'description': ?description,
          'image': ?image,
          'reach': ?reach?.toWire(),
        },
      ),
      action: 'Household create',
    );
  }

  @override
  Future<Household> updateHousehold(
    String householdId,
    HouseholdUpdate update,
  ) async {
    checkPathId(householdId, name: 'householdId');
    if (update.isEmpty) {
      throw ArgumentError.value(
        update,
        'update',
        'changes nothing (the server rejects an empty patch with a 400)',
      );
    }

    final answer = await _sendForHousehold(
      () => _dio.patch<String>(
        '$_basePath/${Uri.encodeComponent(householdId)}',
        options: _plainBody,
        data: {
          'name': ?update.name,
          // A null description is how the server is told to clear it, so
          // the key is sent rather than dropped (#476).
          if (update.clearDescription)
            'description': null
          else
            'description': ?update.description,
          if (update.reach case final reach?) 'reach': reach.toWire(),
          if (update.language case final language?) 'language': language.tag,
          if (update.memberInvitePolicy != null || update.gamePoolReach != null)
            'settings': {
              if (update.memberInvitePolicy case final policy?)
                'memberInvitePolicy': policy.toWire(),
              if (update.gamePoolReach case final reach?)
                'gamePoolReach': reach.toWire(),
            },
        },
      ),
      action: 'Household update',
      // The route names the household, so an enveloped 404 is about it.
      rowRoute: true,
    );
    return _withSentLanguage(answer, update.language);
  }

  @override
  Future<HouseholdDeletion> deleteHousehold(String householdId) async {
    checkPathId(householdId, name: 'householdId');

    // A JSON object under a 2xx is the API's answer, so the household is
    // deleted whatever else the body says: nothing of it is required. The
    // household it carries is not read, and a `restorableUntil` that can't be
    // read costs the Undo, not the delete (#477). A 2xx that is not a JSON
    // object stays permanent, as everywhere: something other than the API,
    // such as a captive portal, may have answered it.
    final (body: data, status: _) = await sendForJson(
      () => _dio.delete<String>(
        '$_basePath/${Uri.encodeComponent(householdId)}',
        options: _plainBody,
      ),
      action: 'Household delete',
      family: const _HouseholdFailures(rowRoute: true),
    );
    return HouseholdDeletion(
      restorableUntil: _instantOrNull(data['restorableUntil']),
    );
  }

  @override
  Future<void> restoreHousehold(String householdId) async {
    checkPathId(householdId, name: 'householdId');

    // A JSON object under a 2xx is the API's answer, so the household is
    // restored, as the delete reads its own (#413). The household it carries
    // is not read: the refresh after a restore brings it.
    await sendForJson(
      () => _dio.post<String>(
        '$_basePath/${Uri.encodeComponent(householdId)}/restore',
        options: _plainBody,
      ),
      action: 'Household restore',
      family: const _HouseholdFailures(rowRoute: true, conflictIsLive: true),
    );
  }

  /// [value] as a timestamp, or null when it is absent, null or not one.
  static DateTime? _instantOrNull(Object? value) =>
      value is String ? DateTime.tryParse(value) : null;

  /// Sends [request] and reads the `{ message, household }` answer the
  /// create and the update share. [rowRoute] is passed to
  /// [_HouseholdFailures].
  Future<Household> _sendForHousehold(
    Future<Response<String>> Function() request, {
    required String action,
    bool rowRoute = false,
  }) async {
    final family = _HouseholdFailures(rowRoute: rowRoute);
    final (body: data, :status) = await sendForJson(
      request,
      action: action,
      family: family,
    );

    final household = data['household'];
    if (household is! Map<String, dynamic>) {
      throw HouseholdRemotePermanentException(
        '$action response missing a "household" object',
        statusCode: status,
      );
    }

    return parseRemote(
      family,
      () => _mapHousehold(household),
      action: action,
      status: status,
    );
  }

  /// Fills the language an update just set into its [answer].
  ///
  /// The update answer carries `languageTagId` and no `languageTag` object,
  /// so a caller that set the language would otherwise cache an id with no
  /// name (#123). The ref is the one the caller sent, trusted only when the
  /// answer names its id: an answer naming another id, or the object itself,
  /// is left as it is.
  static Household _withSentLanguage(
    Household answer,
    LanguageTagRef? sent,
  ) {
    if (sent == null ||
        answer.language != null ||
        answer.languageTagId != sent.id) {
      return answer;
    }
    return answer.copyWith(language: sent);
  }

  /// Maps the server household payload to the domain [Household].
  ///
  /// Explicit field mapping (not [Household.fromJson]) keeps the server
  /// representation decoupled from the local-persistence representation:
  /// the server response carries fields the model doesn't (createdById,
  /// embedded members …) and omits the client-only
  /// sync flags, which default to `false` for this server-confirmed row.
  Household _mapHousehold(Map<String, dynamic> json) {
    final language = _mapLanguage(json['languageTag']);
    final languageTagId = _optionalString(
      json['languageTagId'],
      'household "languageTagId"',
    );
    if (language != null &&
        languageTagId != null &&
        language.id != languageTagId) {
      throw FormatException(
        'household "languageTagId" is $languageTagId, but its "languageTag" '
        'is ${language.id}',
      );
    }
    return Household(
      id: json['id'] as String,
      name: json['name'] as String,
      description: json['description'] as String?,
      image: json['image'] as String?,
      reach: _mapReach(json['reach'], 'household "reach"'),
      languageTagId: languageTagId ?? language?.id,
      language: language,
      settings: _mapSettings(json['settings']),
      deletedAt: dateOrNull(json['deletedAt']),
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
    );
  }

  /// Reads a reach: absent or null is [Reach.unknown], as is a name this
  /// client does not know. One that is not a string is a contract breach and
  /// throws, so a payload this client failed to read is not taken for a
  /// household that reaches nobody (#123).
  static Reach _mapReach(Object? raw, String field) {
    final name = _optionalString(raw, field);
    return name == null ? Reach.unknown : Reach.fromWire(name);
  }

  /// Reads an optional string: absent or null is null, a string is kept, and
  /// anything else is a contract breach and throws.
  static String? _optionalString(Object? raw, String field) {
    if (raw == null || raw is String) return raw as String?;
    throw FormatException('$field is ${raw.runtimeType}, expected a string');
  }

  /// Reads the embedded language: absent or null is none, one of the wrong
  /// shape throws.
  static LanguageTagRef? _mapLanguage(Object? raw) {
    if (raw == null) return null;
    final json = requireObject(raw, 'household.languageTag');
    String text(String key) {
      final field = 'household languageTag "$key"';
      return _optionalString(json[key], field) ??
          (throw FormatException('$field is Null, expected a string'));
    }

    return LanguageTagRef(id: text('id'), tag: text('tag'), name: text('name'));
  }

  /// Maps one row of the list endpoint — a household plus the members the
  /// include embeds.
  /// An absent `members` key is an empty roster — a response that did not
  /// carry the include. A `members` of the wrong type is a contract breach and
  /// throws, for the same reason the role projection does: silently reporting
  /// "no members" for a payload we failed to read would look exactly like a
  /// household the user is alone in.
  HouseholdWithMembers _mapHouseholdWithMembers(Map<String, dynamic> json) {
    final members = json['members'];
    if (members != null && members is! List) {
      throw FormatException(
        'household "members" is ${members.runtimeType}, expected a list',
      );
    }
    return (
      household: _mapHousehold(json),
      members: members == null
          ? const <HouseholdMember>[]
          : (members as List)
                .map(
                  (member) =>
                      mapHouseholdMember(member as Map<String, dynamic>),
                )
                .toList(growable: false),
    );
  }

  /// Maps one row of the restorable list: the list row, plus the end of the
  /// caller's window.
  ///
  /// The key is required, unlike on the delete answer: a row without it read as
  /// null would be a household restorable for ever, which is a claim the server
  /// did not make.
  RestorableHousehold _mapRestorableHousehold(Map<String, dynamic> json) {
    if (!json.containsKey('restorableUntil')) {
      throw const FormatException('row is missing "restorableUntil"');
    }
    return RestorableHousehold(
      household: _mapHouseholdWithMembers(json),
      restorableUntil: dateOrNull(json['restorableUntil']),
    );
  }

  /// Reads the household's settings: the list, the detail and the update
  /// answer carry them, and the create answer does not (#476).
  ///
  /// An absent or null `settings` is none, which leaves a cached policy as
  /// it is. One of the wrong shape, or a policy that is not a string, is a
  /// contract breach and throws, for the same reason the role projection
  /// does: [MemberInvitePolicy.unknown] is for a policy name this client
  /// does not know, not for a payload it failed to read.
  static HouseholdSettings? _mapSettings(Object? settings) {
    if (settings == null) return null;
    if (settings is! Map<String, dynamic>) {
      throw FormatException(
        'household "settings" is ${settings.runtimeType}, expected an object',
      );
    }
    final policy = settings['memberInvitePolicy'];
    if (policy is! String) {
      throw FormatException(
        'household settings "memberInvitePolicy" is ${policy.runtimeType}, '
        'expected a string',
      );
    }
    return HouseholdSettings(
      memberInvitePolicy: MemberInvitePolicy.fromWire(policy),
      gamePoolReach: _mapReach(
        settings['gamePoolReach'],
        'household settings "gamePoolReach"',
      ),
    );
  }
}

/// How the household source builds its failures for the shared classifier.
final class _HouseholdFailures
    extends RemoteFailureFamily<HouseholdRemoteException> {
  const _HouseholdFailures({
    this.rowRoute = false,
    this.conflictIsLive = false,
  }) : super(
         transient: HouseholdRemoteTransientException.new,
         permanent: HouseholdRemotePermanentException.new,
       );

  /// Whether the route names a household by id, so that an enveloped 404 from
  /// it is about that household. The update, the delete, the restore and the
  /// game pool read set it.
  final bool rowRoute;

  /// Whether an enveloped 409 says the household is live already. Only the
  /// restore sets it (#413): on every other route a 409 is the application
  /// rejecting the request, and stays permanent. A 409 saying `retryable:
  /// true` never reaches the hook, so the deadlock rule still holds.
  final bool conflictIsLive;

  /// On a route that names the household, an enveloped 404 says it is gone
  /// (#476). The envelope is the minimum bar, and why it is accepted though
  /// Nest's route-not-found carries it too is in the contract.
  ///
  /// The list and the create are fixed routes, so a 404 from either falls
  /// to the shared default, transient: it can only mean the request did not
  /// reach the household module, and on the create path a permanent verdict
  /// would park the queued create (#121) over a failure a retry would have
  /// survived (#297). A 404 without the envelope never reaches this hook, not
  /// even from the update: the shared rules have already read it as something
  /// in front of the API answering, and made it transient.
  ///
  /// Any other refusal that names a code this build knows carries it, so a
  /// caller can answer it by what was refused. The code is read off the body
  /// whether or not it is the whole envelope: a coded body need not carry
  /// `statusCode` and `error`.
  @override
  HouseholdRemoteException? refused(RemoteRefusal refusal) {
    if (refusal.status == 404 && rowRoute) {
      return HouseholdNotFoundException(
        '${refusal.message}; the household is gone',
        statusCode: refusal.status,
        cause: refusal.cause,
      );
    }
    if (refusal.status == 409 && conflictIsLive && refusal.fromApi) {
      return HouseholdAlreadyLiveException(
        '${refusal.message}; the household is live already',
        statusCode: refusal.status,
        cause: refusal.cause,
      );
    }
    final code = HouseholdErrorCode.fromWire(
      apiErrorField(refusal.body, 'code'),
    );
    return code == null
        ? null
        : HouseholdRemotePermanentException(
            refusal.message,
            statusCode: refusal.status,
            cause: refusal.cause,
            code: code,
          );
  }
}
