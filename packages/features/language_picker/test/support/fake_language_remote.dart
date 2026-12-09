import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// A [LanguageRemoteDataSource] whose every answer the test scripts.
///
/// Records each call in [calls] and then runs [onFetchLanguageTags]. An
/// unscripted call throws [StateError], so a test can't pass by reaching a
/// route it never meant to.
class FakeLanguageRemote implements LanguageRemoteDataSource {
  final List<String> calls = [];

  Future<PaginatedResult<LanguageTagRef>> Function(
    String? name,
    int page,
    int limit,
  )?
  onFetchLanguageTags;

  @override
  Future<PaginatedResult<LanguageTagRef>> fetchLanguageTags({
    String? name,
    int page = 1,
    int limit = LanguageRemoteDataSource.languageTagPageSize,
  }) {
    calls.add('fetchLanguageTags($name, $page)');
    return (onFetchLanguageTags ??
        (throw StateError('fetchLanguageTags was not scripted')))(
      name,
      page,
      limit,
    );
  }
}

/// A language tag whose name and tag say which one it is.
LanguageTagRef languageTag(String id, {String? name, String? tag}) =>
    LanguageTagRef(id: id, tag: tag ?? 'x-$id', name: name ?? 'Language $id');

/// One page of language tags, as the remote hands them over: flattened from
/// the languages the server paged.
///
/// [page] and [hasMore] are the languages' paging, so they say nothing about
/// how many tags came back: a page can hold none and have more behind it.
PaginatedResult<LanguageTagRef> tagPageOf(
  List<LanguageTagRef> tags, {
  int page = 1,
  bool hasMore = false,
}) => PaginatedResult(
  items: tags,
  meta: PaginationMeta(
    page: page,
    limit: LanguageRemoteDataSource.languageTagPageSize,
    total: tags.length,
    totalPages: hasMore ? page + 1 : page,
    hasMore: hasMore,
  ),
);

/// The failure of a language read that got no answer, as the remote raises it.
LanguageRemoteTransientException languageUnreachable() =>
    const LanguageRemoteTransientException('unreachable');
