import 'package:models/domain.dart';
import 'package:test/test.dart';

void main() {
  group('Money', () {
    test('round-trips as an amount in minor units and a currency', () {
      const money = Money(amount: 4999, currency: 'USD');

      expect(money.toJson(), {'amount': 4999, 'currency': 'USD'});
      expect(Money.fromJson(money.toJson()), money);
    });

    test('toString leaves the amount out', () {
      const money = Money(amount: 4999, currency: 'USD');

      expect(money.toString(), isNot(contains('4999')));
      expect('$money', isNot(contains('4999')));
    });
  });
}
