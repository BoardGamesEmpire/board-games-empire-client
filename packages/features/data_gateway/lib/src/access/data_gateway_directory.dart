import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// A bound on how many pages one read of the DataGateway list follows.
///
/// DataGateways are installation configuration, so a real list is one page;
/// this only stops a server that always says `hasMore` from looping forever.
/// Reaching it is a failed read, not a partial list.
const int dataGatewayListMaxPages = 50;

/// Reads the DataGateway list once, for the game search (#634): every
/// DataGateway's name, by id, and the ids a search may ask by name. The
/// record is the catalog's `DataGatewayDirectory`.
///
/// `names` has every DataGateway, disabled ones included, so a result one
/// found earlier keeps its name, and so the search can show which
/// DataGateway found a result (#42). `searchable` is those the server would
/// ask a search: enabled, declaring the Search capability, and with it not
/// switched off, in list order. A DataGateway a later page repeats is
/// listed as its first row read it.
///
/// Only a caller whose access allows `read` on DataGateway can call it
/// (#456): anyone else gets a [DataGatewayForbiddenException], like any
/// other read. Throws [StateError] when the list still has more after
/// [dataGatewayListMaxPages] pages, as `DataGatewayListBloc` treats that
/// list, and whatever the remote throws for a failed page.
Future<({Map<String, String> names, List<String> searchable})>
readDataGatewayDirectory(
  DataGatewayRemoteDataSource remote,
) async {
  final names = <String, String>{};
  final searchable = <String>[];
  for (var page = 1; page <= dataGatewayListMaxPages; page++) {
    final result = await remote.fetchPage(page: page);
    for (final gateway in result.items) {
      // A list that changed between pages can repeat a row on the next one,
      // and each id is offered, and keyed, once.
      if (names.containsKey(gateway.id)) continue;
      names[gateway.id] = gateway.name;
      if (_canSearch(gateway)) searchable.add(gateway.id);
    }
    if (!result.meta.hasMore) return (names: names, searchable: searchable);
  }
  throw StateError(
    'the DataGateway list still had more after $dataGatewayListMaxPages pages',
  );
}

bool _canSearch(DataGateway gateway) =>
    gateway.enabled &&
    gateway.capabilities.contains(DataGatewayCapabilities.search) &&
    !gateway.disabledCapabilities.contains(DataGatewayCapabilities.search);
