import 'package:dio/dio.dart';
import 'package:dio_network/src/network/remote_failure.dart';
import 'package:dio_network/src/network/request_guards.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// [LanguageRemoteDataSource] over a **per-server** Dio instance (#123).
///
/// The body is asked for as a `String` with the response type pinned, and
/// `sendForParsed` decodes it after the status is read and classifies a
/// failure through [_failures]. It does not build or own its Dio; the network
/// installer constructs it from the per-server container.
///
/// Failure taxonomy per the [LanguageRemoteDataSource] contract.
class LanguageRemoteDataSourceImpl implements LanguageRemoteDataSource {
  const LanguageRemoteDataSourceImpl(this._dio);

  final Dio _dio;

  /// The language catalogue.
  static const String _languagesPath = '/api/languages';

  /// See `GameCollectionRemoteDataSourceImpl._plainBody`: `Response<String>`
  /// alone is not enough when the injected Dio's own response type is
  /// `bytes` or `stream`. A fresh instance per call, because `Options` is
  /// mutable.
  static Options get _plainBody => Options(responseType: ResponseType.plain);

  @override
  Future<PaginatedResult<LanguageTagRef>> fetchLanguageTags({
    String? name,
    int page = 1,
    int limit = LanguageRemoteDataSource.languageTagPageSize,
  }) async {
    checkPage(
      page: page,
      limit: limit,
      maxSize: LanguageRemoteDataSource.languageTagPageSize,
      maxDepth: serverMaxPageDepth,
    );
    // The server matches the text as sent, so a stray space would match
    // nothing. A blank name filters nothing, so it is left out.
    final filter = name?.trim();

    const action = 'Language tag list';
    return sendForParsed(
      () => _dio.get<String>(
        _languagesPath,
        options: _plainBody,
        queryParameters: {
          'page': page,
          'limit': limit,
          if (filter != null && filter.isNotEmpty) 'name': filter,
        },
      ),
      action: action,
      family: _failures,
      map: (body) {
        // The server pages languages, so the page is read as one, and its
        // tags are flattened afterwards. `meta` stays the languages'.
        final languages = PaginatedResult.fromEnvelope(
          body,
          key: 'languages',
          item: _languageTags,
        );
        return PaginatedResult(
          items: [for (final tags in languages.items) ...tags],
          meta: languages.meta,
        );
      },
    );
  }

  /// The tags of one language row from the catalogue, in the order sent. A
  /// language may have none.
  static List<LanguageTagRef> _languageTags(Map<String, dynamic> json) => [
    for (final tag in json['tags'] as List)
      LanguageTagRef.fromJson(tag as Map<String, dynamic>),
  ];
}

/// How the language source builds its failures for the shared classifier.
const _failures = _LanguageFailures();

/// The catalogue is a list route, never absent for a caller who reached it, so
/// the source claims no refusal of its own. A 404 takes the shared default,
/// transient: the route is not deployed, and a later attempt may find it is.
///
/// A 400 without the API's error envelope is a proxy's, which says nothing
/// about what the request asked for, so it is transient, as it was while the
/// DataGateway source read the catalogue. An enveloped 400 is the server
/// refusing the page or the limit, and takes the shared default, permanent.
final class _LanguageFailures
    extends RemoteFailureFamily<LanguageRemoteException> {
  const _LanguageFailures()
    : super(
        transient: LanguageRemoteTransientException.new,
        permanent: LanguageRemotePermanentException.new,
      );

  @override
  LanguageRemoteException? refused(RemoteRefusal refusal) =>
      refusal.status == 400 && !refusal.fromApi
      ? transient(
          '${refusal.message}; the request did not reach the API',
          statusCode: refusal.status,
          cause: refusal.cause,
        )
      : null;
}
