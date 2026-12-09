import 'package:models/domain.dart';
import 'package:test/test.dart';

void main() {
  group('Reach', () {
    group('reachesFurtherThan', () {
      test('each rung reaches further than every rung below it', () {
        for (var higher = 0; higher < Reach.ladder.length; higher++) {
          for (var lower = 0; lower < higher; lower++) {
            expect(
              Reach.ladder[higher].reachesFurtherThan(Reach.ladder[lower]),
              isTrue,
              reason: '${Reach.ladder[higher]} over ${Reach.ladder[lower]}',
            );
            expect(
              Reach.ladder[lower].reachesFurtherThan(Reach.ladder[higher]),
              isFalse,
              reason: '${Reach.ladder[lower]} over ${Reach.ladder[higher]}',
            );
          }
        }
      });

      test('a rung does not reach further than itself', () {
        for (final rung in Reach.ladder) {
          expect(rung.reachesFurtherThan(rung), isFalse);
        }
      });

      test(
        'unknown reaches no further, and nothing reaches further than unknown',
        () {
          for (final rung in Reach.ladder) {
            expect(Reach.unknown.reachesFurtherThan(rung), isFalse);
            expect(rung.reachesFurtherThan(Reach.unknown), isFalse);
          }
          expect(Reach.unknown.reachesFurtherThan(Reach.unknown), isFalse);
        },
      );
    });
  });

  group('householdReachesOffered', () {
    test('offers private and friends', () {
      expect(householdReachesOffered, [Reach.private, Reach.friends]);
    });
  });
}
