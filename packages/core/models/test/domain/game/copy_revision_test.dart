import 'package:models/domain.dart';
import 'package:test/test.dart';

final _at = DateTime.utc(2026, 11, 30, 9, 15);

CopyRevision _revision({String id = 'rev_1', String note = 'Signed'}) =>
    CopyRevision(
      id: id,
      createdAt: _at,
      values: CollectionCopy(
        id: 'copy_1',
        acquiredOn: PartialDate.month(1987, 6),
        acquiredFrom: 'Dave',
        pricePaid: const Money(amount: 4999, currency: 'USD'),
        note: note,
      ),
    );

void main() {
  group('CopyRevision', () {
    test('names the copy it is a version of by its values', () {
      expect(_revision().values.id, 'copy_1');
    });

    test('is equal to one with the same id, stamp and values', () {
      expect(_revision(), _revision());
      expect(_revision().hashCode, _revision().hashCode);
      expect(_revision(), isNot(_revision(id: 'rev_2')));
      expect(_revision(), isNot(_revision(note: 'Unsigned')));
    });

    test("toString leaves out the copy's private values", () {
      final text = _revision().toString();

      expect(text, contains('rev_1'));
      for (final private in ['4999', 'Dave', 'Signed', '1987']) {
        expect(text, isNot(contains(private)), reason: private);
      }
    });
  });
}
