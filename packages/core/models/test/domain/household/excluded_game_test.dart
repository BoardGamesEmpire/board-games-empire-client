import 'package:models/domain.dart';
import 'package:test/test.dart';

ExcludedGame _game({
  String? reason,
  ExcludedGameState state = ExcludedGameState.excluded,
}) => ExcludedGame(
  householdId: 'h1',
  collectionEntryId: 'entry_1',
  gameId: 'g1',
  title: 'Brass: Birmingham',
  platformGameId: 'pg1',
  reason: reason,
  state: state,
);

void main() {
  group('ExcludedGame', () {
    test('is excluded unless said otherwise', () {
      const game = ExcludedGame(
        householdId: 'h1',
        collectionEntryId: 'entry_1',
        gameId: 'g1',
        title: 'Brass: Birmingham',
        platformGameId: 'pg1',
      );

      expect(game.state, ExcludedGameState.excluded);
      expect(game.thumbnail, isNull);
      expect(game.platformName, isNull);
      expect(game.reason, isNull);
      expect(game.excludedAt, isNull);
    });

    test('names its states', () {
      expect(ExcludedGameState.values.map((state) => state.name), [
        'excluded',
        'waitingToExclude',
        'waitingToRestore',
      ]);
    });

    test('compares by value', () {
      expect(_game(reason: 'too long'), _game(reason: 'too long'));
      expect(_game(reason: 'too long'), isNot(_game(reason: 'other')));
      expect(
        _game(),
        isNot(_game(state: ExcludedGameState.waitingToRestore)),
      );
    });

    test('copyWith changes the state and keeps the rest', () {
      final waiting = _game(
        reason: 'x',
      ).copyWith(state: ExcludedGameState.waitingToRestore);

      expect(waiting.state, ExcludedGameState.waitingToRestore);
      expect(waiting.reason, 'x');
      expect(waiting.collectionEntryId, 'entry_1');
    });

    test("toString names no reason: it is the member's own note", () {
      final text = _game(reason: 'my secret note').toString();

      expect(text, isNot(contains('my secret note')));
      expect(text, contains('entry_1'));
    });
  });
}
