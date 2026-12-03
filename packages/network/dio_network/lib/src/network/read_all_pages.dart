import 'package:dio/dio.dart';
import 'package:dio_network/src/network/remote_failure.dart';
import 'package:network_interface/network_interface.dart';

/// Reads a list route from page 1 to the last, each row of the envelope's
/// [key] through [item], kept once by [idOf] in the order first read.
///
/// [fetchPage] sends one page's request, asked for by its 1-based number, and
/// returns the answer as [sendForJson] does, so the page size, the path and
/// anything else on the request are the caller's. Its failures pass through
/// as they were filed. An envelope that [item] or the paging fields cannot
/// read is [family]'s permanent failure, as [parseRemote] files it, naming
/// [action].
///
/// More past the last page the server itself counted, or a page that adds
/// nothing new, is an envelope that contradicts itself, and nothing else
/// would stop the read until the server refused a page past its offset
/// ceiling. Either is [contradiction], given a message that names [action]
/// and a [noun] for one row, and the page's status.
///
/// [cancelled] stops the read: a cancel that lands as a page is answered
/// sends no later page, and the read throws what [family] makes of a cancelled
/// request. It does not reach a request already out. The caller owns that, by
/// cancelling the request itself when [cancelled] completes, as Dio's
/// `CancelToken` does.
Future<List<T>> readAllPages<E extends Exception, T>({
  required Future<RemoteJson> Function(int page) fetchPage,
  required RemoteFailureFamily<E> family,
  required String action,
  required String key,
  required String noun,
  required T Function(Map<String, dynamic> json) item,
  required String Function(T row) idOf,
  required E Function(String message, int? status) contradiction,
  Future<void>? cancelled,
}) async {
  // Any way the future completes is a cancel; an error on it is not ours to
  // report, so it is read here and not left unhandled.
  var isCancelled = false;
  cancelled?.whenComplete(() => isCancelled = true).ignore();

  final all = <String, T>{};
  for (var page = 1; ; page++) {
    final response = await fetchPage(page);
    final result = parseRemote(
      family,
      () => PaginatedResult.fromEnvelope(response.body, key: key, item: item),
      action: action,
      status: response.status,
    );
    final before = all.length;
    for (final row in result.items) {
      all.putIfAbsent(idOf(row), () => row);
    }
    if (!result.meta.hasMore) return all.values.toList();

    if (page >= result.meta.totalPages) {
      throw contradiction(
        '$action page $page reports another page past its own last page, '
        '${result.meta.totalPages}',
        response.status,
      );
    }
    if (all.length == before) {
      throw contradiction(
        '$action page $page reports another page but adds no $noun not '
        'already read',
        response.status,
      );
    }

    // A cancel that landed after this page was answered: what Dio would
    // throw for the next page, without sending it.
    if (isCancelled) {
      throw failureForDioException(
        family,
        DioException.requestCancelled(
          requestOptions: RequestOptions(),
          reason: 'the read was cancelled',
        ),
        action: action,
      );
    }
  }
}
