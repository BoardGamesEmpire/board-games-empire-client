import 'package:network_interface/network_interface.dart';
import 'package:test/test.dart';

void main() {
  group('CollectionErrorCode', () {
    test('names the fourteen codes the collection routes send', () {
      expect(CollectionErrorCode.values.map((code) => code.wire), <String>{
        'COLLECTION_ENTRY_NOT_FOUND',
        'COLLECTION_COPY_NOT_FOUND',
        'COLLECTION_COPY_LIMIT_REACHED',
        'COLLECTION_COPY_NOT_REMOVED',
        'COLLECTION_CONDITION_DIGITAL',
        'COLLECTION_DATE_IN_FUTURE',
        'COLLECTION_DATE_ORDER',
        'COLLECTION_CURRENCY_UNKNOWN',
        'COLLECTION_RELEASE_PLATFORM_MISMATCH',
        'GAME_RELEASE_NOT_FOUND',
        'PLATFORM_GAME_NOT_FOUND',
        'COLLECTION_REVISION_NOT_FOUND',
        'COLLECTION_LAST_COPY',
        'COLLECTION_RATING_CHANGE_NOT_FOUND',
      });
    });

    test('every code reads back from its own wire name', () {
      for (final code in CollectionErrorCode.values) {
        expect(CollectionErrorCode.fromWire(code.wire), code);
      }
    });

    test('an unknown code, a near miss and null read as null', () {
      expect(CollectionErrorCode.fromWire('ROUTE_NOT_FOUND'), isNull);
      expect(CollectionErrorCode.fromWire('collection_last_copy'), isNull);
      expect(CollectionErrorCode.fromWire(''), isNull);
      expect(CollectionErrorCode.fromWire(null), isNull);
    });
  });

  group('GameCollectionRemotePermanentException', () {
    test('carries the code it was given, and none by default', () {
      const coded = GameCollectionRemotePermanentException(
        'refused',
        statusCode: 409,
        code: CollectionErrorCode.copyLimitReached,
      );
      const plain = GameCollectionRemotePermanentException(
        'refused',
        statusCode: 400,
      );

      expect(coded.code, CollectionErrorCode.copyLimitReached);
      expect(plain.code, isNull);
    });
  });
}
