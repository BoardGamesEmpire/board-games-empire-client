import 'package:models/domain.dart';
import 'package:test/test.dart';

void main() {
  group('GameSearchSources', () {
    test('nothing chosen includes both and narrows nothing', () {
      const sources = GameSearchSources();

      expect(sources.narrows, isFalse);
      expect(sources.includesServer, isTrue);
      expect(sources.includesDataGateways, isTrue);
      expect(sources.namesDataGateways, isFalse);
    });

    test('thisServer alone leaves the DataGateways out', () {
      const sources = GameSearchSources.serverOnly;

      expect(sources.thisServer, isTrue);
      expect(sources.narrows, isTrue);
      expect(sources.includesServer, isTrue);
      expect(sources.includesDataGateways, isFalse);
      expect(sources.namesDataGateways, isFalse);
    });

    test('a named DataGateway leaves this server out and names it', () {
      const sources = GameSearchSources(gatewayIds: {'bgg'});

      expect(sources.narrows, isTrue);
      expect(sources.includesServer, isFalse);
      expect(sources.includesDataGateways, isTrue);
      expect(sources.namesDataGateways, isTrue);
    });

    test('dataGateways alone asks every DataGateway and not this server', () {
      const sources = GameSearchSources(dataGateways: true);

      expect(sources.narrows, isTrue);
      expect(sources.includesServer, isFalse);
      expect(sources.includesDataGateways, isTrue);
      expect(sources.namesDataGateways, isFalse);
    });

    test('dataGateways with ids names none', () {
      const sources = GameSearchSources(
        dataGateways: true,
        gatewayIds: {'bgg'},
      );

      expect(sources.includesDataGateways, isTrue);
      expect(sources.namesDataGateways, isFalse);
    });

    test('no value leaves out every source', () {
      for (final thisServer in [false, true]) {
        for (final dataGateways in [false, true]) {
          for (final ids in [
            <String>{},
            {'bgg'},
          ]) {
            final sources = GameSearchSources(
              thisServer: thisServer,
              dataGateways: dataGateways,
              gatewayIds: ids,
            );

            expect(
              sources.includesServer || sources.includesDataGateways,
              isTrue,
              reason: '$sources',
            );
          }
        }
      }
    });
  });
}
