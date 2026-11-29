import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_catalog/src/bloc/game_search_state.dart';
import 'package:game_catalog/src/expansions/expansion_checklist_cubit.dart';
import 'package:game_catalog/src/expansions/expansion_checklist_state.dart';
import 'package:game_catalog/src/picks/import_picks_cubit.dart';
import 'package:game_catalog/src/picks/import_picks_state.dart';
import 'package:game_catalog/src/search/data_gateway_search_grant.dart';
import 'package:models/domain.dart';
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
  _CountingChecklist({
    required super.remote,
    required super.target,
    super.grant,
  }) : super(tickOnServer: false);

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
  late DataGatewaySearchGrant grant;

  setUp(() {
    remote = FakeGamesRemote();
    grant = DataGatewaySearchGrant();
    made = [];
    cubit = ImportPicksCubit(
      newChecklist: (pick) {
        final checklist = _CountingChecklist(
          remote: remote,
          target: GameExpansionsTarget.dataGateway(
            gatewayId: pick.source.id,
            externalId: pick.hit.externalId,
          ),
          grant: grant,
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

  // A game picked before the server came to hold it, as an import started
  // elsewhere does, can still be unpicked: it is never imported again from
  // here (#595).
  test('a pick the server has come to hold unpicks, and is never picked '
      'again', () {
    cubit
      ..startSelecting()
      ..toggle(pickable('a'));
    expect(cubit.state.isPicked(held('a')), isTrue);
    cubit.checklistFor(pickable('a'));

    expect(cubit.toggle(held('a')), ImportPickOutcome.unpicked);

    expect(cubit.state, const ImportPicksState(selecting: true));
    expect(cubit.toggle(held('a')), ImportPickOutcome.notPickable);
    expect(cubit.state.picks, isEmpty);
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

    /// Picks 'a' and 'b', with their checklists read.
    Future<List<ExpansionChecklistCubit>> twoRead() async {
      remote.onFetchExpansions = (_) async => GameSearchResults(
        byDataGateway: {
          'bgg': [hit('e1')],
        },
      );
      cubit
        ..startSelecting()
        ..toggle(pickable('a'))
        ..toggle(pickable('b'));
      final both = [
        cubit.checklistFor(pickable('a')),
        cubit.checklistFor(pickable('b')),
      ];
      await pumpEventQueue();
      return both;
    }

    // The server allows 20 expansion reads a minute, so a game picked again
    // isn't read again (#595).
    final leaving = <String, void Function(ImportPicksCubit)>{
      'unpicking': (cubit) => cubit.toggle(pickable('a')),
      'Clear': (cubit) => cubit.clear(),
      'leaving Select mode': (cubit) => cubit.stopSelecting(),
    };
    for (final MapEntry(key: name, value: leave) in leaving.entries) {
      test('$name keeps what was read, and picking again unticks it', () async {
        final [forA, _] = await twoRead();
        forA.toggle('bgg', 'e1');
        expect(forA.tickedIn('bgg'), ['e1']);

        leave(cubit);
        cubit
          ..startSelecting()
          ..toggle(pickable('a'));
        final again = cubit.checklistFor(pickable('a'));
        await pumpEventQueue();

        expect(again, same(forA));
        expect(again.isClosed, isFalse);
        expect(again.state, isA<ExpansionChecklistReady>());
        expect(again.tickedIn('bgg'), isEmpty);
        expect(remote.expansionTargets, hasLength(2));
      });
    }

    test('asked for again while it stays picked, a checklist keeps its '
        'ticks', () async {
      final [forA, _] = await twoRead();
      forA.toggle('bgg', 'e1');

      expect(cubit.checklistFor(pickable('a')).tickedIn('bgg'), ['e1']);
    });

    test('a read still out as its pick leaves is not sent again', () async {
      final answer = Completer<GameSearchResults>();
      remote.onFetchExpansions = (_) => answer.future;
      final a = pickable('a');
      cubit
        ..startSelecting()
        ..toggle(a);
      final first = cubit.checklistFor(a);
      cubit
        ..toggle(a)
        ..toggle(a);

      expect(cubit.checklistFor(a), same(first));
      answer.complete(const GameSearchResults());
      await pumpEventQueue();
      expect(first.state, isA<ExpansionChecklistReady>());
      expect(remote.expansionTargets, hasLength(1));
    });

    test('a read that failed is made afresh when its game is picked '
        'again', () async {
      remote.onFetchExpansions = (_) async => throw unreachable();
      final a = pickable('a');
      cubit
        ..startSelecting()
        ..toggle(a);
      final first = cubit.checklistFor(a);
      await pumpEventQueue();
      expect(first.state, isA<ExpansionChecklistFailed>());
      cubit
        ..toggle(a)
        ..toggle(a);

      final second = cubit.checklistFor(a);

      expect(second, isNot(same(first)));
      expect(first.isClosed, isTrue);
      await pumpEventQueue();
      expect(remote.expansionTargets, hasLength(2));
    });

    test('a read its DataGateway did not answer is made afresh too', () async {
      remote.onFetchExpansions = (_) async =>
          const GameSearchResults(rateLimitedDataGateways: {'bgg'});
      final a = pickable('a');
      cubit
        ..startSelecting()
        ..toggle(a);
      final first = cubit.checklistFor(a);
      await pumpEventQueue();
      cubit
        ..toggle(a)
        ..toggle(a);

      expect(cubit.checklistFor(a), isNot(same(first)));
      await pumpEventQueue();
      expect(remote.expansionTargets, hasLength(2));
    });

    test('a read that fails after its pick left is made afresh too', () async {
      final answer = Completer<GameSearchResults>();
      remote.onFetchExpansions = (_) => answer.future;
      final a = pickable('a');
      cubit
        ..startSelecting()
        ..toggle(a);
      final first = cubit.checklistFor(a);
      cubit.toggle(a);
      answer.completeError(unreachable());
      await pumpEventQueue();
      cubit.toggle(a);

      expect(cubit.checklistFor(a), isNot(same(first)));
      expect(first.isClosed, isTrue);
      await pumpEventQueue();
      expect(remote.expansionTargets, hasLength(2));
    });

    group('reads', () {
      late List<Completer<GameSearchResults>> answers;

      setUp(() {
        answers = [];
        remote.onFetchExpansions = (_) {
          final answer = Completer<GameSearchResults>();
          answers.add(answer);
          return answer.future;
        };
        cubit.startSelecting();
      });

      void tenAsked() {
        for (var n = 0; n < 10; n++) {
          cubit
            ..toggle(pickable('g$n'))
            ..checklistFor(pickable('g$n'));
        }
      }

      test('run ${ImportPicksCubit.maxReads} at a time, in the order asked '
          'for', () async {
        tenAsked();
        await pumpEventQueue();
        expect(answers, hasLength(ImportPicksCubit.maxReads));

        for (var n = 0; n < 10; n++) {
          answers[n].complete(const GameSearchResults());
          await pumpEventQueue();
        }

        expect(
          [
            for (final target in remote.expansionTargets)
              (target as DataGatewayExpansionsTarget).externalId,
          ],
          [for (var n = 0; n < 10; n++) 'g$n'],
        );
        expect(
          made.map((c) => c.state),
          everyElement(isA<ExpansionChecklistReady>()),
        );
      });

      test('a failed read lets the next one go', () async {
        tenAsked();
        await pumpEventQueue();
        answers.first.completeError(unreachable());
        await pumpEventQueue();

        expect(answers, hasLength(ImportPicksCubit.maxReads + 1));
      });

      test('a game unpicked before its read was sent is never read', () async {
        tenAsked();
        cubit.toggle(pickable('g${ImportPicksCubit.maxReads}'));
        answers.first.complete(const GameSearchResults());
        await pumpEventQueue();

        expect(
          (remote.expansionTargets.last as DataGatewayExpansionsTarget)
              .externalId,
          'g${ImportPicksCubit.maxReads + 1}',
        );
        expect(made[ImportPicksCubit.maxReads].isClosed, isTrue);
      });

      test('none is sent once the DataGateways were refused, and the waiting '
          'ones are refused too', () async {
        tenAsked();
        await pumpEventQueue();
        answers.first.completeError(const GamesForbiddenException('403'));
        await pumpEventQueue();

        expect(answers, hasLength(ImportPicksCubit.maxReads));
        expect(
          made.skip(ImportPicksCubit.maxReads).map((c) => c.state),
          everyElement(isA<ExpansionChecklistRefused>()),
        );
      });

      test('none is sent once the waiting reads are dropped, and asking '
          'again reads', () async {
        tenAsked();
        await pumpEventQueue();
        cubit.dropWaitingReads();
        for (final answer in answers.toList()) {
          answer.complete(const GameSearchResults());
        }
        await pumpEventQueue();

        expect(answers, hasLength(ImportPicksCubit.maxReads));
        expect(
          [for (final checklist in made) checklist.isClosed],
          [
            for (var n = 0; n < 10; n++) n >= ImportPicksCubit.maxReads,
          ],
        );

        cubit.checklistFor(pickable('g9'));
        await pumpEventQueue();
        expect(answers, hasLength(ImportPicksCubit.maxReads + 1));
      });

      test('none is sent once the cubit has closed', () async {
        tenAsked();
        await cubit.close();
        for (final answer in answers.toList()) {
          answer.complete(const GameSearchResults());
        }
        await pumpEventQueue();

        expect(answers, hasLength(ImportPicksCubit.maxReads));
      });
    });

    // What the server holds has changed, so what was read of it has too.
    test('importsStarted closes every checklist, kept ones too', () async {
      final [forA, forB] = await twoRead();
      cubit
        ..toggle(pickable('a'))
        ..importsStarted();

      expect([forA.isClosed, forB.isClosed], [true, true]);
      cubit
        ..startSelecting()
        ..toggle(pickable('a'));
      expect(cubit.checklistFor(pickable('a')), isNot(same(forA)));
    });

    test('close closes every checklist, kept ones too, once each', () async {
      await twoRead();
      cubit.toggle(pickable('a'));
      await cubit.close();
      expect(made.map((c) => c.isClosed), [true, true]);
      expect(made.map((c) => c.closeCalls), [1, 1]);
    });

    test('a checklist closed as the imports started is not closed '
        'again', () async {
      await twoRead();
      cubit
        ..importsStarted()
        ..startSelecting()
        ..clear();
      await cubit.close();

      expect(made.map((c) => c.closeCalls), [1, 1]);
    });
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
