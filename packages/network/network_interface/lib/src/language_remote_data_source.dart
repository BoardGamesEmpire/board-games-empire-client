import 'package:models/domain.dart';

import 'package:network_interface/src/paginated_result.dart';

/// Remote data source for the server's language catalogue (#123).
///
/// A read with no local copy. The language pickers read through this every
/// time they open: the DataGateway worklist, to link a language, and the
/// household's edit form, to set the language it plays in. It was part of the
/// DataGateway source until the household needed it too, and the catalogue
/// belongs to neither.
///
/// Implementations run over a **per-server** authenticated transport, like
/// [HouseholdRemoteDataSource]: the injected client carries the base URL and
/// the session, and this interface adds no auth handling of its own.
///
/// ## Wire contract
///
/// Backend `libs/api/language`, under the `api` global prefix:
///
/// | Method | Path | Body |
/// |---|---|---|
/// | [fetchLanguageTags] | `GET /api/languages` | `{ languages: [{ ..., tags: [...] }], pagination }` |
///
/// The catalogue is not gated by role, and the route allows anonymous reads, so
/// there is no refusal of its own.
///
/// ## Failure classification
///
/// Every transport failure is wrapped as a [LanguageRemoteException]; callers
/// never see a raw transport error. The classification is the shared one all
/// the per-server remotes use.
///
/// - [LanguageRemoteTransientException]: no answer, a 5xx, a 401, 407, 408 or
///   429, a 409 carrying `retryable: true`, a 400, 403 or 404 without the
///   API's error envelope, and a 404 with it.
///   A list route is never absent for a caller who reached it, so even an
///   application 404 means the route is not deployed on this server, which a
///   later attempt may find otherwise.
/// - [LanguageRemotePermanentException]: any other 4xx, and a 2xx whose body
///   cannot be read as the contract above.
///
/// A page or limit the server is guaranteed to reject throws [ArgumentError]
/// before anything is sent.
abstract interface class LanguageRemoteDataSource {
  /// The catalogue's `limit` ceiling, and the page size [fetchLanguageTags]
  /// asks for when it is given none. A larger limit is a 400, not clamped.
  static const int languageTagPageSize = 50;

  /// One page of the server's language tags, for picking one.
  ///
  /// Flattened to one item per tag: languages alphabetical by name, and each
  /// language's tags by tag. [PaginatedResult.meta] is the languages' paging,
  /// because that is what the server pages. A language with no tags adds no
  /// item, so a page can hold none and still have more behind it: follow
  /// [PaginationMeta.hasMore], not the item count.
  ///
  /// [name] filters the languages by their own name, case-insensitively and by
  /// part, so a match brings all of that language's tags. It is trimmed, and a
  /// blank one filters nothing. [limit] is in `1..languageTagPageSize`.
  Future<PaginatedResult<LanguageTagRef>> fetchLanguageTags({
    String? name,
    int page = 1,
    int limit = languageTagPageSize,
  });
}

/// Base class for every language remote failure.
sealed class LanguageRemoteException implements Exception {
  const LanguageRemoteException(this.message, {this.statusCode, this.cause});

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

/// The server refused the request, and sending it again will not change that.
final class LanguageRemotePermanentException extends LanguageRemoteException {
  const LanguageRemotePermanentException(
    super.message, {
    super.statusCode,
    super.cause,
  });
}

/// The request did not get an answer from the API that says anything about
/// it. Trying again later may work.
final class LanguageRemoteTransientException extends LanguageRemoteException {
  const LanguageRemoteTransientException(
    super.message, {
    super.statusCode,
    super.cause,
  });
}
