import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_catalog/src/bloc/game_search_state.dart';
import 'package:game_catalog/src/expansions/expansion_checklist_cubit.dart';
import 'package:game_catalog/src/picks/import_picks_cubit.dart';
import 'package:game_catalog/src/picks/import_picks_state.dart';
import 'package:network_interface/network_interface.dart';

import '../support/fake_games_remote.dart';

GameSearchSourceHit pickable(String externalId, {String gatewayId = 'bgg'}) =>
    GameSearchSourceHit(
      source: GameSearchSource(id: gatewayId),
      hit: hit(externalId),
    );

GameSearchSourceHit held(String externalId) => GameSearchSourceHit(
  source: const GameSearchSource(id: 'bgg'),
  hit: hit(externalId, gameId: 'g-$externalId'),
);

/// A checklist that counts the times it is asked to close.
class _CountingChecklist extends ExpansionChecklistCubit {
  _CountingChecklist({required super.remote, required super.target})
    : super(tickOnServer: false);

  int closeCalls = 0;

  @override
  Future<void> close() {
    closeCalls++;
    return super.close();
  }
}

void main() {
  late FakeGamesRemote remote;
  late List<_CountingChecklist> made;
  late ImportPicksCubit cubit;

  setUp(() {
    remote = FakeGamesRemote();
    made = [];
    cubit = ImportPicksCubit(
      newChecklist: (pick) {
        final checklist = _CountingChecklist(
          remote: remote,
          target: GameExpansionsTarget.dataGateway(
            gatewayId: pick.source.id,
            externalId: pick.hit.externalId,
          ),
        );
        made.add(checklist);
        return checklist;
      },
    );
  });

  tearDown(() => cubit.close());

  test('starts outside Select mode with nothing picked', () {
    expect(cubit.state, const ImportPicksState());
    expect(cubit.state.selecting, isFalse);
    expect(cubit.state.picks, isEmpty);
    expect(cubit.state.folded, isEmpty);
    expect(cubit.state.atLimit, isFalse);
  });

  test('pickKey is the source id with the external id', () {
    expect(pickable('a', gatewayId: 'igdb').pickKey, (
      gatewayId: 'igdb',
      externalId: 'a',
    ));
  });

  blocTest<ImportPicksCubit, ImportPicksState>(
    'startSelecting enters Select mode',
    build: () => cubit,
    act: (cubit) => cubit.startSelecting(),
    expect: () => [const ImportPicksState(selecting: true)],
  );

  test('toggle picks then unpicks, and the state follows', () {
    final game = pickable('a');
    cubit.startSelecting();

    expect(cubit.toggle(game), ImportPickOutcome.picked);
    expect(cubit.state.picks, [game]);
    expect(cubit.state.isPicked(game), isTrue);

    expect(cubit.toggle(game), ImportPickOutcome.unpicked);
    expect(cubit.state.picks, isEmpty);
    expect(cubit.state.isPicked(game), isFalse);
    expect(cubit.state.selecting, isTrue);
  });

  test('picks keep the order they were picked in', () {
    final (a, b, c) = (pickable('a'), pickable('b'), pickable('c'));
    cubit
      ..startSelecting()
      ..toggle(b)
      ..toggle(c)
      ..toggle(a)
      ..toggle(c);

    expect(cubit.state.picks, [b, a]);
  });

  test('a hit the server holds is notPickable, and the state is unchanged', () {
    cubit.startSelecting();
    final before = cubit.state;

    expect(cubit.toggle(held('a')), ImportPickOutcome.notPickable);

    expect(cubit.state, before);
  });

  test('the 11th pick is atLimit, and unpicking one makes room', () {
    final games = [for (var i = 0; i < 11; i++) pickable('g$i')];
    cubit.startSelecting();
    for (final game in games.take(10)) {
      expect(cubit.toggle(game), ImportPickOutcome.picked);
    }
    expect(cubit.state.atLimit, isTrue);

    expect(cubit.toggle(games[10]), ImportPickOutcome.atLimit);
    expect(cubit.state.picks.length, ImportPicksCubit.maxPicks);
    expect(cubit.state.atLimit, isTrue);
    expect(cubit.state.isPicked(games[10]), isFalse);

    expect(cubit.toggle(games[0]), ImportPickOutcome.unpicked);
    expect(cubit.state.atLimit, isFalse);
    expect(cubit.toggle(games[10]), ImportPickOutcome.picked);
    expect(cubit.state.picks.length, ImportPicksCubit.maxPicks);
  });

  test('a pick at the limit can still be unpicked', () {
    final games = [for (var i = 0; i < 10; i++) pickable('g$i')];
    cubit.startSelecting();
    games.forEach(cubit.toggle);

    expect(cubit.toggle(games.last), ImportPickOutcome.unpicked);
    expect(cubit.state.picks.length, 9);
  });

  test('toggle outside Select mode does nothing', () {
    final before = cubit.state;

    expect(cubit.toggle(pickable('a')), ImportPickOutcome.notPickable);

    expect(cubit.state, before);
  });

  test('a pick survives a new search, and is found by key', () {
    final a = pickable('a');
    final (b, c) = (pickable('b'), pickable('c'));
    cubit
      ..startSelecting()
      ..toggle(a)
      // Rows of a later search, picked and unpicked while A stays.
      ..toggle(b)
      ..toggle(c)
      ..toggle(b)
      ..toggle(c);

    expect(cubit.state.picks, [a]);
    // The later search returns a new instance for the same game.
    final again = pickable('a');
    expect(identical(again, a), isFalse);
    expect(cubit.state.isPicked(again), isTrue);

    expect(cubit.toggle(again), ImportPickOutcome.unpicked);
    expect(cubit.state.picks, isEmpty);
  });

  test('the same external id in another DataGateway is another game', () {
    cubit
      ..startSelecting()
      ..toggle(pickable('a'));

    expect(cubit.state.isPicked(pickable('a', gatewayId: 'igdb')), isFalse);
  });

  group('checklists', () {
    test('checklistFor makes and loads one cubit per pick', () async {
      final a = pickable('a');
      cubit
        ..startSelecting()
        ..toggle(a);

      final first = cubit.checklistFor(a);
      final second = cubit.checklistFor(pickable('a'));

      expect(identical(first, second), isTrue);
      expect(made, [first]);
      await pumpEventQueue();
      expect(remote.expansionTargets, [
        const GameExpansionsTarget.dataGateway(
          gatewayId: 'bgg',
          externalId: 'a',
        ),
      ]);
    });

    test('each pick has its own checklist', () {
      final (a, b) = (pickable('a'), pickable('b'));
      cubit
        ..startSelecting()
        ..toggle(a)
        ..toggle(b);

      expect(
        identical(cubit.checklistFor(a), cubit.checklistFor(b)),
        isFalse,
      );
      expect(made.length, 2);
    });

    test('checklistFor a game that is not picked throws', () {
      cubit.startSelecting();

      expect(() => cubit.checklistFor(pickable('a')), throwsStateError);
      expect(made, isEmpty);
    });

    test("unpicking closes that pick's checklist and no other", () {
      final (a, b) = (pickable('a'), pickable('b'));
      cubit
        ..startSelecting()
        ..toggle(a)
        ..toggle(b);
      final forA = cubit.checklistFor(a);
      final forB = cubit.checklistFor(b);

      cubit.toggle(a);

      expect(forA.isClosed, isTrue);
      expect(forB.isClosed, isFalse);
    });

    test('picking again after unpicking makes a new checklist', () {
      final a = pickable('a');
      cubit
        ..startSelecting()
        ..toggle(a);
      final first = cubit.checklistFor(a);
      cubit
        ..toggle(a)
        ..toggle(a);

      final second = cubit.checklistFor(a);

      expect(identical(first, second), isFalse);
      expect(first.isClosed, isTrue);
      expect(second.isClosed, isFalse);
    });

    List<ExpansionChecklistCubit> twoOpen() {
      final (a, b) = (pickable('a'), pickable('b'));
      cubit
        ..startSelecting()
        ..toggle(a)
        ..toggle(b);
      return [cubit.checklistFor(a), cubit.checklistFor(b)];
    }

    test('stopSelecting closes every checklist', () {
      final open = twoOpen();
      cubit.stopSelecting();
      expect(open.map((c) => c.isClosed), [true, true]);
    });

    test('clear closes every checklist', () {
      final open = twoOpen();
      cubit.clear();
      expect(open.map((c) => c.isClosed), [true, true]);
    });

    test('importsStarted closes every checklist', () {
      final open = twoOpen();
      cubit.importsStarted();
      expect(open.map((c) => c.isClosed), [true, true]);
    });

    test('close closes every checklist, once each', () async {
      final open = twoOpen();
      await cubit.close();
      expect(open.map((c) => c.isClosed), [true, true]);
      expect(made.map((c) => c.closeCalls), [1, 1]);
    });

    test(
      'a checklist closed by its pick leaving is not closed again',
      () async {
        final a = pickable('a');
        cubit
          ..startSelecting()
          ..toggle(a)
          ..checklistFor(a)
          ..toggle(a)
          ..clear()
          ..importsStarted();
        await cubit.close();

        expect(made.single.closeCalls, 1);
      },
    );
  });

  test('clear drops the picks and stays selecting', () {
    cubit
      ..startSelecting()
      ..toggle(pickable('a'))
      ..toggle(pickable('b'))
      ..clear();

    expect(cubit.state, const ImportPicksState(selecting: true));
  });

  test('stopSelecting drops picks and folds and leaves Select mode', () {
    final a = pickable('a');
    cubit
      ..startSelecting()
      ..toggle(a)
      ..setFolded(a.pickKey, folded: true)
      ..stopSelecting();

    expect(cubit.state, const ImportPicksState());
  });

  group('folds', () {
    test('setFolded folds and unfolds a pick', () {
      final (a, b) = (pickable('a'), pickable('b'));
      cubit
        ..startSelecting()
        ..toggle(a)
        ..toggle(b)
        ..setFolded(a.pickKey, folded: true)
        ..setFolded(b.pickKey, folded: true);
      expect(cubit.state.folded, {a.pickKey, b.pickKey});

      cubit.setFolded(a.pickKey, folded: false);
      expect(cubit.state.folded, {b.pickKey});
    });

    test('a fold is kept across the picks changing', () {
      final (a, b) = (pickable('a'), pickable('b'));
      cubit
        ..startSelecting()
        ..toggle(a)
        ..setFolded(a.pickKey, folded: true)
        ..toggle(b);

      expect(cubit.state.folded, {a.pickKey});
    });

    test('unpicking a game drops its fold', () {
      final a = pickable('a');
      cubit
        ..startSelecting()
        ..toggle(a)
        ..setFolded(a.pickKey, folded: true)
        ..toggle(a)
        ..toggle(a);

      expect(cubit.state.folded, isEmpty);
    });

    test('a game that is not picked is not folded', () {
      cubit
        ..startSelecting()
        ..setFolded(pickable('a').pickKey, folded: true);

      expect(cubit.state.folded, isEmpty);
    });
  });

  test('importsStarted leaves Select mode with no picks or folds', () {
    final a = pickable('a');
    cubit
      ..startSelecting()
      ..toggle(a)
      ..setFolded(a.pickKey, folded: true)
      ..importsStarted();

    expect(cubit.state, const ImportPicksState());
  });

  test('a new Select mode after importsStarted starts empty', () {
    cubit
      ..startSelecting()
      ..toggle(pickable('a'))
      ..importsStarted()
      ..startSelecting();

    expect(cubit.state, const ImportPicksState(selecting: true));
  });
}
