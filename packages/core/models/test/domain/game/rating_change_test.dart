import 'package:models/domain.dart';
import 'package:test/test.dart';

final _at = DateTime.utc(2026, 11, 30, 9, 15);

RatingChange _change({
  String id = 'rc_1',
  int? rating = 7,
  PartialDate? occurredOn,
  DateTime? retractedAt,
}) => RatingChange(
  id: id,
  rating: rating,
  occurredOn: occurredOn ?? PartialDate.month(2019, 3),
  retractedAt: retractedAt,
  createdAt: _at,
);

RatingRevision _revision({String id = 'rr_1', int? rating = 6}) =>
    RatingRevision(
      id: id,
      createdAt: _at,
      rating: rating,
      occurredOn: PartialDate.year(2018),
    );

void main() {
  group('RatingChange', () {
    test('a change with no rating is the rating being cleared', () {
      expect(_change(rating: null).cleared, isTrue);
      expect(_change().cleared, isFalse);
    });

    test('is taken back exactly when it carries when that was', () {
      expect(_change().isTakenBack, isFalse);
      expect(_change(retractedAt: _at).isTakenBack, isTrue);
    });

    test('is equal to one with the same id, values and stamps', () {
      expect(_change(), _change());
      expect(_change().hashCode, _change().hashCode);
      expect(_change(), isNot(_change(id: 'rc_2')));
      expect(_change(), isNot(_change(rating: 8)));
      expect(_change(), isNot(_change(occurredOn: PartialDate.year(2019))));
      expect(_change(), isNot(_change(retractedAt: _at)));
    });

    test('toString names the change, and not what the owner said', () {
      final text = _change().toString();

      expect(text, contains('rc_1'));
      for (final private in ['7', '2019', 'month']) {
        expect(text, isNot(contains(private)), reason: private);
      }
    });
  });

  group('RatingRevision', () {
    test('is equal to one with the same id, stamp and values', () {
      expect(_revision(), _revision());
      expect(_revision().hashCode, _revision().hashCode);
      expect(_revision(), isNot(_revision(id: 'rr_2')));
      expect(_revision(), isNot(_revision(rating: null)));
    });

    test('toString names the version, and not what it held', () {
      final text = _revision().toString();

      expect(text, contains('rr_1'));
      for (final private in ['6', '2018', 'year']) {
        expect(text, isNot(contains(private)), reason: private);
      }
    });
  });
}
