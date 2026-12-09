import 'package:models/domain.dart';
import 'package:test/test.dart';

void main() {
  group('LanguageTagRef', () {
    test('round-trips through JSON', () {
      const ref = LanguageTagRef(
        id: 'lt_1',
        tag: 'pt-BR',
        name: 'Portuguese (Brazil)',
      );

      expect(ref.toJson(), {
        'id': 'lt_1',
        'tag': 'pt-BR',
        'name': 'Portuguese (Brazil)',
      });
      expect(LanguageTagRef.fromJson(ref.toJson()), ref);
    });
  });
}
