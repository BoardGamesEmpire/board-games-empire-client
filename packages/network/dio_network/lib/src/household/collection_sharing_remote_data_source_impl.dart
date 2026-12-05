import 'package:dio/dio.dart';
import 'package:dio_network/src/household/household_member_json.dart';
import 'package:dio_network/src/network/api_error_envelope.dart';
import 'package:dio_network/src/network/json_reads.dart';
import 'package:dio_network/src/network/non_empty_string.dart';
import 'package:dio_network/src/network/remote_failure.dart';
import 'package:dio_network/src/network/request_guards.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// [CollectionSharingRemoteDataSource] over a **per-server** Dio instance
/// (#493).
///
/// The body is asked for as a `String` with the response type pinned on
/// every request, and `sendForJson` decodes it after the status is read and
/// classifies a failure through [_SharingFailures]. It does not build or own
/// its Dio; the network installer constructs it from the per-server
/// container.
///
/// Failure taxonomy per the [CollectionSharingRemoteDataSource] contract. A
/// reason is the member's own note: it goes into the request body and
/// nowhere else, so no message, exception or argument error here holds it.
/// A failure's cause is the [DioException] it arrived in, which holds the
/// request, so a failure of an exclusion that sends a reason has none.
class CollectionSharingRemoteDataSourceImpl
    implements CollectionSharingRemoteDataSource {
  const CollectionSharingRemoteDataSourceImpl(this._dio);

  final Dio _dio;

  /// See `DataGatewayRemoteDataSourceImpl._plainBody`.
  static Options get _plainBody => Options(responseType: ResponseType.plain);

  @override
  Future<HouseholdMember> setCollectionSharing(
    String householdId, {
    required bool collectionSharing,
  }) async {
    checkPathId(householdId, name: 'householdId');
    return _write(
      householdId,
      () => sendForParsed(
        () => _dio.patch<String>(
          _own(householdId),
          options: _plainBody,
          data: {'collectionSharing': collectionSharing},
        ),
        action: 'Collection sharing change',
        family: const _SharingFailures(),
        map: (body) =>
            mapHouseholdMember(requireObject(body['member'], 'member')),
      ),
    );
  }

  @override
  Future<ExcludedGame> excludeGame(
    String householdId,
    String collectionEntryId, {
    bool sendsReason = false,
    String? reason,
  }) async {
    checkPathId(householdId, name: 'householdId');
    checkIdNotEmpty(collectionEntryId, name: 'collectionEntryId');
    final holdsNote = sendsReason && reason != null;
    if (holdsNote) _checkReasonLength(reason);
    final sent = _write(
      householdId,
      () => sendForParsed(
        () => _dio.post<String>(
          _excludedGames(householdId),
          options: _plainBody,
          data: {
            'collectionEntryId': collectionEntryId,
            // A null reason is sent as null, which clears the stored one;
            // leaving the key out keeps it.
            if (sendsReason) 'reason': reason,
          },
        ),
        action: 'Excluded game add',
        family: const _SharingFailures(),
        map: (body) => _mapExcludedGame(
          requireObject(body['excludedGame'], 'excludedGame'),
          householdId,
        ),
      ),
    );
    if (!holdsNote) return sent;
    try {
      return await sent;
    } on CollectionSharingRemoteException catch (failure, stackTrace) {
      Error.throwWithStackTrace(_withoutCause(failure), stackTrace);
    }
  }

  /// [failure] with no cause, and the rest as it is.
  static CollectionSharingRemoteException _withoutCause(
    CollectionSharingRemoteException failure,
  ) => switch (failure) {
    CollectionSharingTransientException(:final message, :final statusCode) =>
      CollectionSharingTransientException(message, statusCode: statusCode),
    CollectionSharingPermanentException(:final message, :final statusCode) =>
      CollectionSharingPermanentException(message, statusCode: statusCode),
    CollectionSharingNotMemberException(:final message, :final statusCode) =>
      CollectionSharingNotMemberException(message, statusCode: statusCode),
    CollectionSharingEntryNotFoundException(
      :final message,
      :final statusCode,
    ) =>
      CollectionSharingEntryNotFoundException(message, statusCode: statusCode),
    CollectionSharingNotExcludedException(:final message, :final statusCode) =>
      CollectionSharingNotExcludedException(message, statusCode: statusCode),
  };

  @override
  Future<List<ExcludedGame>> fetchExcludedGames(String householdId) async {
    checkPathId(householdId, name: 'householdId');
    return sendForParsed(
      () => _dio.get<String>(_excludedGames(householdId), options: _plainBody),
      action: 'Excluded games list',
      family: const _SharingFailures(),
      map: (body) {
        final rows = body['excludedGames'];
        if (rows is! List) {
          throw FormatException(
            '"excludedGames" is ${rows.runtimeType}, expected a list',
          );
        }
        return [
          for (final row in rows)
            _mapExcludedGame(requireObject(row, 'excludedGame'), householdId),
        ];
      },
    );
  }

  @override
  Future<void> restoreExcludedGame(
    String householdId,
    String collectionEntryId,
  ) async {
    checkPathId(householdId, name: 'householdId');
    checkPathId(collectionEntryId, name: 'collectionEntryId');
    await _write(
      householdId,
      () => sendForJson(
        () => _dio.delete<String>(
          '${_excludedGames(householdId)}/'
          '${Uri.encodeComponent(collectionEntryId)}',
          options: _plainBody,
        ),
        action: 'Excluded game restore',
        family: const _SharingFailures(),
        // The answer is only `{ message }`.
        readBody: false,
      ),
    );
  }

  /// Sends [write], one of the writes to the caller's own membership of
  /// [householdId], and reads what an enveloped 403 to it means.
  ///
  /// A user in no household at all holds no grant to update a member row, so
  /// the writes' gate refuses them 403 before the service can say they are
  /// no member, as it says with a 404 to a member of another household. The
  /// read of the excluded games passes that gate and answers that user 404.
  /// So a write's 403 is followed by that read (#493):
  ///
  /// - a 404 with no code there is a [CollectionSharingNotMemberException],
  ///   as a write's own 404 is, so the change settles rather than parking;
  /// - no verdict there, which the read classifies as transient, is a
  ///   [CollectionSharingTransientException], so the change is tried again;
  /// - any other answer there keeps the 403's
  ///   [CollectionSharingPermanentException]: a membership exists and the
  ///   policy refuses.
  ///
  /// Each keeps the 403's status and message; the read's failure is the
  /// cause.
  Future<T> _write<T>(String householdId, Future<T> Function() write) async {
    try {
      return await write();
    } on CollectionSharingPermanentException catch (refusal, stackTrace) {
      if (refusal.statusCode != 403) rethrow;
      final read = await _whyRefused(householdId, refusal);
      Error.throwWithStackTrace(read, stackTrace);
    }
  }

  /// What [refusal], a write's enveloped 403, means, from a read of the
  /// excluded games of [householdId]. See [_write].
  Future<CollectionSharingRemoteException> _whyRefused(
    String householdId,
    CollectionSharingPermanentException refusal,
  ) async {
    try {
      await fetchExcludedGames(householdId);
    } on CollectionSharingNotMemberException catch (read) {
      return CollectionSharingNotMemberException(
        refusal.message,
        statusCode: refusal.statusCode,
        cause: read,
      );
    } on CollectionSharingTransientException catch (read) {
      return CollectionSharingTransientException(
        refusal.message,
        statusCode: refusal.statusCode,
        cause: read,
      );
    } on CollectionSharingRemoteException {
      // Any other refusal of the read says nothing more about the write.
    }
    return refusal;
  }

  static String _own(String householdId) =>
      '/api/households/${Uri.encodeComponent(householdId)}/members/me';

  static String _excludedGames(String householdId) =>
      '${_own(householdId)}/excluded-games';

  /// The server trims a reason, then refuses one over the cap, so the trimmed
  /// reason is what is measured. The error names the cap and nothing of the
  /// reason.
  static void _checkReasonLength(String reason) {
    const max = CollectionSharingRemoteDataSource.maxReasonLength;
    if (serverStringLength(reason.trim()) > max) {
      throw ArgumentError(
        'is longer than $max characters (the server refuses it with a 400)',
        'reason',
      );
    }
  }

  /// Maps one `excludedGame` of the answers. The server does not send the
  /// household or the platform's name, so the household is the one asked
  /// about and the name is left for a local read to fill in.
  ///
  /// The summary's description is not read, because nothing shows it. An
  /// empty thumbnail is none, as the column can hold one.
  static ExcludedGame _mapExcludedGame(
    Map<String, dynamic> json,
    String householdId,
  ) {
    final platformGame = requireObject(json['platformGame'], 'platformGame');
    final game = requireObject(platformGame['game'], 'platformGame.game');
    return ExcludedGame(
      householdId: householdId,
      collectionEntryId: json['collectionEntryId'] as String,
      gameId: game['id'] as String,
      title: game['title'] as String,
      thumbnail: nonEmptyString(game['thumbnail']),
      platformGameId: platformGame['id'] as String,
      reason: nonBlankString(json['reason']),
      excludedAt: DateTime.parse(json['excludedAt'] as String),
    );
  }
}

/// How the sharing source builds its failures for the shared classifier.
final class _SharingFailures
    extends RemoteFailureFamily<CollectionSharingRemoteException> {
  const _SharingFailures()
    : super(
        transient: CollectionSharingTransientException.new,
        permanent: CollectionSharingPermanentException.new,
      );

  /// The code of the 404 for a game that is not excluded.
  static const String _excludedGameNotFound = 'EXCLUDED_GAME_NOT_FOUND';

  /// Reads an enveloped 404 as a statement about a row, which only the
  /// application can make: a 404 without the envelope never reaches this hook
  /// (the shared rules keep it transient, since a proxy answered), and the
  /// API's own coded refusals carry the envelope (`CodedHttpException`).
  ///
  /// The code is read off the body, `COLLECTION_ENTRY_NOT_FOUND` for an entry
  /// that is gone or not the caller's, and `EXCLUDED_GAME_NOT_FOUND` for a
  /// game that is not excluded. A 404 with no code is the household or the
  /// membership being gone. `ROUTE_NOT_FOUND`, which Nest's unmatched-route
  /// 404 carries, and any code this build does not know, claim nothing, so
  /// the shared 404 default makes them transient: a server without the route
  /// may gain it, and a code from a newer server is no verdict on this one.
  ///
  /// Every other status takes the shared default, which is permanent: a 400
  /// invalid body, a 403, and a 409. A write's 403 is read further by
  /// `_write`.
  @override
  CollectionSharingRemoteException? refused(RemoteRefusal refusal) {
    if (refusal.status != 404) return null;

    final code = apiErrorField(refusal.body, 'code');
    if (code == null) {
      return CollectionSharingNotMemberException(
        refusal.message,
        statusCode: refusal.status,
        cause: refusal.cause,
      );
    }
    if (code == CollectionErrorCode.entryNotFound.wire) {
      return CollectionSharingEntryNotFoundException(
        refusal.message,
        statusCode: refusal.status,
        cause: refusal.cause,
      );
    }
    if (code == _excludedGameNotFound) {
      return CollectionSharingNotExcludedException(
        refusal.message,
        statusCode: refusal.status,
        cause: refusal.cause,
      );
    }
    return null;
  }
}
