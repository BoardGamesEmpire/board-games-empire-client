import 'dart:convert';

import 'package:models/domain.dart';
import 'package:test/test.dart';

void main() {
  group('CopyDraft', () {
    test('empty carries nothing', () {
      expect(CopyDraft.empty.toJson().values, everyElement(isNull));
      expect(CopyDraft.empty.condition, isNull);
      expect(CopyDraft.empty.note, isNull);
    });

    test('round-trips every field, with dates and money in wire form', () {
      final draft = CopyDraft(
        condition: GameCondition.acceptable,
        acquiredOn: PartialDate.day(2019, 3, 2),
        acquiredFrom: 'a friend',
        pricePaid: const Money(amount: 1250, currency: 'GBP'),
        currentValue: const Money(amount: 3000, currency: 'GBP'),
        note: 'Box corner crushed',
      );

      final json =
          jsonDecode(jsonEncode(draft.toJson())) as Map<String, dynamic>;

      expect(json['acquiredOn'], '2019-03-02');
      expect(json['condition'], 'Acceptable');
      expect(json['pricePaid'], {'amount': 1250, 'currency': 'GBP'});
      expect(CopyDraft.fromJson(json), draft);
    });

    test('an unknown condition reads as null', () {
      expect(CopyDraft.fromJson(const {'condition': 'Mint'}).condition, isNull);
    });

    test('text with nothing but spaces in it is none', () {
      for (final blank in [null, '', '   ', ' \n\t ']) {
        expect(CopyDraft.trimmedOrNone(blank), isNull, reason: '"$blank"');
        expect(CopyDraft.writtenOrNone(blank), isNull, reason: '"$blank"');
      }
    });

    test('other text is trimmed, or as it is written', () {
      const text = '  **Missing**\n\na feeder.  ';

      expect(CopyDraft.trimmedOrNone(text), '**Missing**\n\na feeder.');
      expect(CopyDraft.writtenOrNone(text), text);
    });

    test('toLocalCopy is the copy as said, not yet on the server', () {
      final at = DateTime.utc(2026, 10);

      expect(
        CopyDraft(
          condition: GameCondition.acceptable,
          acquiredOn: PartialDate.year(2019),
          acquiredFrom: 'Dave',
          pricePaid: const Money(amount: 1250, currency: 'GBP'),
          currentValue: const Money(amount: 3175, currency: 'GBP'),
          note: 'Signed',
        ).toLocalCopy(id: 'copy_1', createdAt: at),
        CollectionCopy(
          id: 'copy_1',
          condition: GameCondition.acceptable,
          acquiredOn: PartialDate.year(2019),
          acquiredFrom: 'Dave',
          pricePaid: const Money(amount: 1250, currency: 'GBP'),
          currentValue: const Money(amount: 3175, currency: 'GBP'),
          note: 'Signed',
          createdAt: at,
          isLocalOnly: true,
        ),
      );
      expect(
        CopyDraft.empty.toLocalCopy(id: 'copy_1', createdAt: at),
        CollectionCopy(id: 'copy_1', createdAt: at, isLocalOnly: true),
      );
    });

    test("toString leaves out what is the owner's alone", () {
      final text = CopyDraft(
        condition: GameCondition.acceptable,
        acquiredOn: PartialDate.year(2019),
        acquiredFrom: 'Dave',
        pricePaid: const Money(amount: 1250, currency: 'GBP'),
        currentValue: const Money(amount: 3175, currency: 'GBP'),
        note: 'Signed',
      ).toString();

      for (final private in [
        '2019',
        'Dave',
        '1250',
        '3175',
        'Signed',
        'acceptable',
        'Acceptable',
      ]) {
        expect(text, isNot(contains(private)), reason: private);
      }
    });

    test('names exactly the fields that are set', () {
      expect(CopyDraft.empty.fields, isEmpty);
      for (final (draft, field) in [
        (const CopyDraft(condition: GameCondition.good), CopyField.condition),
        (
          CopyDraft(acquiredOn: PartialDate.year(2019)),
          CopyField.acquiredOn,
        ),
        (const CopyDraft(acquiredFrom: 'Dave'), CopyField.acquiredFrom),
        (
          const CopyDraft(pricePaid: Money(amount: 0, currency: 'GBP')),
          CopyField.pricePaid,
        ),
        (
          const CopyDraft(currentValue: Money(amount: 0, currency: 'GBP')),
          CopyField.currentValue,
        ),
        (const CopyDraft(note: 'Signed'), CopyField.note),
      ]) {
        expect(draft.fields, {field});
      }
    });

    test('toString names which fields are set, and only that', () {
      expect(
        const CopyDraft(
          condition: GameCondition.good,
          currentValue: Money(amount: 1, currency: 'GBP'),
        ).toString(),
        'CopyDraft(set: [condition, currentValue])',
      );
      expect(CopyDraft.empty.toString(), 'CopyDraft(set: [])');
    });
  });
}
