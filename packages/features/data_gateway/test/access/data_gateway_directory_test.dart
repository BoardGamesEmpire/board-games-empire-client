import 'package:data_gateway/data_gateway.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

import '../support/fake_data_gateway_remote.dart';

/// The DataGateways a game search names, and those it may ask by name (#634).
void main() {
  late FakeDataGatewayRemote remote;

  setUp(() => remote = FakeDataGatewayRemote());

  const search = [DataGatewayCapabilities.search];

  test(
    'lists every name and only enabled DataGateways that can search',
    () async {
      remote.listing([
        gateway('dg_ready', name: 'Ready', capabilities: search),
        gateway('dg_off', name: 'Off', enabled: false, capabilities: search),
        gateway(
          'dg_fetch_only',
          name: 'Fetch only',
          capabilities: const [DataGatewayCapabilities.fetch],
        ),
        gateway(
          'dg_switched_off',
          name: 'Switched off',
          capabilities: search,
          disabledCapabilities: search,
        ),
      ]);

      final directory = await readDataGatewayDirectory(remote);

      expect(directory.names, {
        'dg_ready': 'Ready',
        'dg_off': 'Off',
        'dg_fetch_only': 'Fetch only',
        'dg_switched_off': 'Switched off',
      });
      expect(directory.searchable, ['dg_ready']);
    },
  );

  test('reads to the end of the list, keeping the order of the rows', () async {
    remote.onFetchPage = (page, _) async => page == 1
        ? pageOf([gateway('dg_2', capabilities: search)], hasMore: true)
        : pageOf([gateway('dg_1', capabilities: search)], page: 2);

    final directory = await readDataGatewayDirectory(remote);

    expect(directory.names.keys, ['dg_2', 'dg_1']);
    expect(directory.searchable, ['dg_2', 'dg_1']);
  });

  test('a DataGateway a later page repeats is listed once', () async {
    // The list changed between pages, so the offset moved and the last row
    // of page 1 came again on page 2.
    remote.onFetchPage = (page, _) async => page == 1
        ? pageOf([
            gateway('dg_1', name: 'One', capabilities: search),
            gateway('dg_2', name: 'Two', capabilities: search),
          ], hasMore: true)
        : pageOf([
            gateway('dg_2', name: 'Two', capabilities: search),
            gateway('dg_3', name: 'Three', capabilities: search),
          ], page: 2);

    final directory = await readDataGatewayDirectory(remote);

    expect(directory.names, {'dg_1': 'One', 'dg_2': 'Two', 'dg_3': 'Three'});
    expect(directory.searchable, ['dg_1', 'dg_2', 'dg_3']);
  });

  test('a list that never ends is a failed read, not a partial one', () {
    remote.onFetchPage = (page, _) async =>
        pageOf([gateway('dg_$page')], page: page, hasMore: true);

    expect(readDataGatewayDirectory(remote), throwsStateError);
  });

  test('a refusal reaches the caller', () {
    remote.refusingReads();

    expect(
      readDataGatewayDirectory(remote),
      throwsA(isA<DataGatewayForbiddenException>()),
    );
  });
}
