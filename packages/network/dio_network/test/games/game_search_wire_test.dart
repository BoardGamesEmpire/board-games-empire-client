import 'package:dio_network/src/games/game_search_wire.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';

void main() {
  test('searchFilterFields keeps types and omits unset ranges', () {
    final fields = searchFilterFields(
      const GameSearchFilter(
        contentTypes: {ContentType.baseGame, ContentType.expansion},
        platformTypes: {PlatformType.pc},
        publishYear: GameSearchRange(min: 1990, max: 1999),
        playerCount: GameSearchRange(min: 2, includeUnknown: true),
      ),
    );

    expect(fields, {
      'contentTypes': ['BaseGame', 'Expansion'],
      'platformTypes': ['PC'],
      'publishYearMin': 1990,
      'publishYearMax': 1999,
      'playerCountMin': 2,
      'playerCountIncludeUnknown': true,
    });
    expect(searchFilterFields(const GameSearchFilter()), isEmpty);
  });

  group('searchSourceFields', () {
    test('sends nothing for no choice', () {
      expect(searchSourceFields(const GameSearchSources()), isEmpty);
    });

    test('sends includeLocal false for DataGateways only', () {
      expect(
        searchSourceFields(const GameSearchSources(dataGateways: true)),
        {'includeLocal': false},
      );
    });

    test('sends includeExternal false for this server only', () {
      expect(searchSourceFields(GameSearchSources.serverOnly), {
        'includeExternal': false,
      });
    });

    test('sends sorted gatewayIds for named DataGateways', () {
      expect(
        searchSourceFields(
          const GameSearchSources(gatewayIds: {'b', 'a'}),
        ),
        {
          'includeLocal': false,
          'gatewayIds': ['a', 'b'],
        },
      );
    });

    test('keeps this server and names the DataGateways beside it', () {
      expect(
        searchSourceFields(
          const GameSearchSources(thisServer: true, gatewayIds: {'a'}),
        ),
        {
          'gatewayIds': ['a'],
        },
      );
    });

    test('leaves the ids out when every DataGateway is asked', () {
      expect(
        searchSourceFields(
          const GameSearchSources(
            thisServer: true,
            dataGateways: true,
            gatewayIds: {'a'},
          ),
        ),
        isEmpty,
      );
    });
  });

  test('checkSearchArguments refuses a blank or whitespace DataGateway id', () {
    expect(
      () => checkSearchArguments(
        limit: 10,
        offset: 0,
        filter: const GameSearchFilter(),
        sources: const GameSearchSources(gatewayIds: {'a', ''}),
      ),
      throwsArgumentError,
    );
    expect(
      () => checkSearchArguments(
        limit: 10,
        offset: 0,
        filter: const GameSearchFilter(),
        sources: const GameSearchSources(gatewayIds: {'a', ' \t'}),
      ),
      throwsArgumentError,
    );
    expect(
      () => checkSearchArguments(
        limit: 10,
        offset: 0,
        filter: const GameSearchFilter(),
        sources: const GameSearchSources(gatewayIds: {'a'}),
      ),
      returnsNormally,
    );
  });
}
