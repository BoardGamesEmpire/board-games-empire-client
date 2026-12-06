import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:drift_storage/drift_storage.dart';
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:flutter_test/flutter_test.dart';
import 'package:game_catalog/game_catalog.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

import '../support/catalog_app.dart';
import '../support/fake_game_search_channel.dart';
import '../support/fake_games_remote.dart';

/// A cache that cannot forget, as a session ending mid-refusal would leave it.
class _FailingForgetCache extends FakeGamesCache {
  @override
  Future<void> forgetCatalog() async => throw StateError('disposed');
}

/// A cache that cannot be searched, as a corrupt database would leave it.
class _FailingSearchCache extends FakeGamesCache {
  @override
  Future<List<Game>> searchGames(
    String query, {
    int limit = 20,
    GameSearchFilter filter = const GameSearchFilter(),
  }) async => throw StateError('corrupt');
}

/// A cache that counts how often it is told to forget the catalog.
class _CountingForgetCache extends FakeGamesCache {
  int forgotten = 0;

  @override
  Future<void> forgetCatalog() async => forgotten++;
}

/// A cache holding Catan that counts how often it is searched.
class _CountingSearchCache extends FakeGamesCache {
  _CountingSearchCache() : super([game('g_catan', title: 'Catan')]);

  int searched = 0;

  @override
  Future<List<Game>> searchGames(
    String query, {
    int limit = 20,
    GameSearchFilter filter = const GameSearchFilter(),
  }) {
    searched++;
    return super.searchGames(query, limit: limit, filter: filter);
  }
}

/// A logger that keeps the errors it is warned of.
class _WarnedLogger extends BgeLogger {
  _WarnedLogger() : super('test.catalog.search');

  final List<Object?> warned = [];

  @override
  void warn(
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, dynamic>? context,
  }) => warned.add(error);
}

const _expansions = GameSearchFilter(contentTypes: {ContentType.expansion});

void main() {
  late FakeGamesRemote remote;

  setUp(() => remote = FakeGamesRemote());

  /// The DataGateways' names, for a test to answer by hand.
  late Completer<Map<String, String>> lateNames;

  /// A real games cache, for a test that seeds it once the bloc is built.
  late GameRepositoryImpl lateCache;

  late _CountingForgetCache counting;
  Completer<GameSearchResults>? retryOf;

  /// The first ask of a search that a newer one supersedes, answered by hand.
  late Completer<GameSearchResults> superseded;

  /// A bloc that searches as soon as typing stops, so a test need not wait
  /// out the real debounce.
  ///
  /// [sourceNames] is the DataGateways' names alone, as most tests give
  /// them: a directory in which none can be searched by name. [dataGateways]
  /// is the whole directory, and wins.
  GameSearchBloc build({
    GameRepository? cache,
    GameSearchChannel? stream,
    Future<Map<String, String>> Function()? sourceNames,
    Future<DataGatewayDirectory> Function()? dataGateways,
    Stream<String>? gone,
    DataGatewaySearchGrant? grant,
    BgeLogger? logger,
  }) => GameSearchBloc(
    remote: remote,
    cache: cache,
    stream: stream,
    dataGateways:
        dataGateways ??
        (sourceNames == null
            ? null
            : () async =>
                  (names: await sourceNames(), searchable: const <String>[])),
    gone: gone,
    grant: grant,
    logger: logger,
    debounce: Duration.zero,
  );

  /// Lets the debounce timer fire and the search answer. A real-time delay
  /// can fall due before the debounce timer is even created, a microtask
  /// later, when the test stalls between them (#737).
  Future<void> settle() => pumpEventQueue();

  group('the query', () {
    blocTest<GameSearchBloc, GameSearchState>(
      'a burst of typing searches once, for the last text',
      setUp: () =>
          remote.onSearch = (_, _, _) async => const GameSearchResults(),
      build: () => GameSearchBloc(
        remote: remote,
        debounce: const Duration(milliseconds: 20),
      ),
      act: (bloc) async {
        bloc
          ..add(const GameSearchQueryChanged('c'))
          ..add(const GameSearchQueryChanged('ca'))
          ..add(const GameSearchQueryChanged('cat'));
        await Future<void>.delayed(const Duration(milliseconds: 60));
      },
      expect: () => [
        const GameSearchLoading(query: 'cat'),
        const GameSearchReady(query: 'cat'),
      ],
      verify: (_) => expect(remote.calls, ['search(cat)']),
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'blank text is nothing to search for',
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('   '));
        await settle();
      },
      expect: () => [const GameSearchIdle()],
      verify: (_) => expect(remote.calls, isEmpty),
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'clearing the text drops the answer still on its way',
      setUp: () {
        final slow = Completer<GameSearchResults>();
        remote.onSearch = (_, _, _) => slow.future;
        addTearDown(() => slow.complete(const GameSearchResults()));
      },
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        bloc.add(const GameSearchQueryChanged(''));
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        const GameSearchIdle(),
      ],
    );
  });

  group('clearing the text', () {
    late Completer<GameSearchResults> slow;

    setUp(() {
      slow = Completer<GameSearchResults>();
      remote.onSearch = (_, _, _) => slow.future;
    });

    blocTest<GameSearchBloc, GameSearchState>(
      'goes back to idle at once, without waiting out the debounce, and the '
      'answer still on its way never shows',
      build: () => GameSearchBloc(
        remote: remote,
        debounce: const Duration(milliseconds: 100),
      ),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await Future<void>.delayed(const Duration(milliseconds: 150));
        bloc.add(const GameSearchQueryChanged(''));
        await pumpEventQueue();
        slow.complete(GameSearchResults(local: [hit('g_catan')]));
        await pumpEventQueue();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        const GameSearchIdle(),
      ],
    );
  });

  blocTest<GameSearchBloc, GameSearchState>(
    'retyping the same text while it is being searched still answers, from '
    'the same search',
    build: build,
    act: (bloc) async {
      final first = Completer<GameSearchResults>();
      remote.onSearch = (_, _, _) => first.future;
      bloc.add(const GameSearchQueryChanged('catan'));
      await settle();
      // A trailing space: the same search. It cancels the handler waiting on
      // the first, and its own handler waits in its place.
      bloc.add(const GameSearchQueryChanged('catan '));
      await settle();
      first.complete(GameSearchResults(local: [hit('g_catan')]));
      await settle();
    },
    expect: () => [
      const GameSearchLoading(query: 'catan'),
      GameSearchReady(query: 'catan', onServer: [hit('g_catan')]),
    ],
    verify: (_) => expect(remote.calls, ['search(catan)']),
  );

  blocTest<GameSearchBloc, GameSearchState>(
    'retyping the text already answered searches nothing',
    setUp: () => remote.onSearch = (_, _, _) async => const GameSearchResults(),
    build: build,
    act: (bloc) async {
      bloc.add(const GameSearchQueryChanged('catan'));
      await settle();
      bloc.add(const GameSearchQueryChanged(' catan'));
      await settle();
    },
    verify: (_) => expect(remote.calls, ['search(catan)']),
  );

  group('the two sections', () {
    late Completer<Map<String, String>> names;

    final results = GameSearchResults(
      local: [hit('g_catan', gameId: 'g_catan')],
      byDataGateway: {
        'dg_bgg': [
          // The same game, found again by the DataGateway it came from.
          hit('13', gameId: 'g_catan'),
          hit('926', title: 'Seafarers'),
        ],
        'dg_igdb': [hit('c-1', gameId: 'g_elsewhere')],
      },
      failedDataGateways: const {'dg_broken'},
      rateLimitedDataGateways: const {'dg_steam'},
      unavailableDataGateways: const {'dg_down'},
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'lists this server first, then what DataGateways found that it does '
      'not already list',
      setUp: () => remote.onSearch = (_, _, _) async => results,
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
      },
      skip: 1,
      expect: () => [
        isA<GameSearchReady>()
            .having((s) => s.onServer, 'onServer', [
              hit('g_catan', gameId: 'g_catan'),
            ])
            .having((s) => s.fromSources, 'fromSources', [
              GameSearchSourceHit(
                source: const GameSearchSource(id: 'dg_bgg'),
                hit: hit('926', title: 'Seafarers'),
              ),
              GameSearchSourceHit(
                source: const GameSearchSource(id: 'dg_igdb'),
                hit: hit('c-1', gameId: 'g_elsewhere'),
              ),
            ]),
      ],
    );

    // The screen keys each row by its id, and a keyed list needs each key
    // once, but nothing under the bloc drops a result a source repeats
    // (#473).
    blocTest<GameSearchBloc, GameSearchState>(
      'lists a result its source sends twice once, where it first came',
      setUp: () => remote.onSearch = (_, _, _) async => GameSearchResults(
        local: [
          hit('g_catan', gameId: 'g_catan', title: 'Catan'),
          hit('g_azul', gameId: 'g_azul', title: 'Azul'),
          hit('g_catan', gameId: 'g_catan', title: 'Catan again'),
        ],
        byDataGateway: {
          'dg_bgg': [
            hit('926', title: 'Seafarers'),
            // Its first copy is the game this server lists, so neither copy
            // is a row: the first copy decides for the repeat.
            hit('13', gameId: 'g_catan'),
            hit('927', title: 'Cities'),
            hit('926', title: 'Seafarers again'),
            hit('13', title: 'Catan, unlinked'),
          ],
          // Another DataGateway's result with the same id is a row of its
          // own.
          'dg_igdb': [hit('926', title: 'Something else')],
        },
      ),
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
      },
      skip: 1,
      expect: () => [
        isA<GameSearchReady>()
            .having((s) => s.onServer, 'onServer', [
              hit('g_catan', gameId: 'g_catan', title: 'Catan'),
              hit('g_azul', gameId: 'g_azul', title: 'Azul'),
            ])
            .having((s) => s.fromSources, 'fromSources', [
              GameSearchSourceHit(
                source: const GameSearchSource(id: 'dg_bgg'),
                hit: hit('926', title: 'Seafarers'),
              ),
              GameSearchSourceHit(
                source: const GameSearchSource(id: 'dg_bgg'),
                hit: hit('927', title: 'Cities'),
              ),
              GameSearchSourceHit(
                source: const GameSearchSource(id: 'dg_igdb'),
                hit: hit('926', title: 'Something else'),
              ),
            ])
            .having((s) => s.resultCount, 'resultCount', 5),
      ],
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'names every DataGateway that did not answer, however it failed',
      setUp: () => remote.onSearch = (_, _, _) async => results,
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
      },
      skip: 1,
      expect: () => [
        isA<GameSearchReady>().having(
          (s) => s.missingSources,
          'missingSources',
          const [
            GameSearchSource(id: 'dg_broken'),
            GameSearchSource(id: 'dg_steam'),
            GameSearchSource(id: 'dg_down'),
          ],
        ),
      ],
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'names each DataGateway once its names arrive',
      setUp: () => remote.onSearch = (_, _, _) async => GameSearchResults(
        byDataGateway: {
          'dg_bgg': [hit('926')],
        },
        unavailableDataGateways: const {'dg_down'},
      ),
      build: () => build(sourceNames: () async => {'dg_bgg': 'BoardGameGeek'}),
      act: (bloc) async {
        await settle();
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
      },
      skip: 1,
      expect: () => [
        GameSearchReady(
          query: 'catan',
          fromSources: [
            GameSearchSourceHit(
              source: const GameSearchSource(
                id: 'dg_bgg',
                name: 'BoardGameGeek',
              ),
              hit: hit('926'),
            ),
          ],
          // A DataGateway the list did not name stays unnamed.
          missingSources: const [GameSearchSource(id: 'dg_down')],
        ),
      ],
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'names the DataGateways the filter skipped, apart from those that did '
      'not answer',
      setUp: () => remote.onSearch = (_, _, _) async => const GameSearchResults(
        unfilterableDataGateways: {'dg_bgg'},
        unavailableDataGateways: {'dg_down'},
      ),
      build: () => build(sourceNames: () async => {'dg_bgg': 'BoardGameGeek'}),
      act: (bloc) async {
        await settle();
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
      },
      skip: 1,
      expect: () => [
        isA<GameSearchReady>()
            .having((s) => s.unfilterableSources, 'unfilterableSources', [
              const GameSearchSource(id: 'dg_bgg', name: 'BoardGameGeek'),
            ])
            .having((s) => s.missingSources, 'missingSources', [
              const GameSearchSource(id: 'dg_down'),
            ]),
      ],
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'names results already on screen when the names arrive late',
      setUp: () => remote.onSearch = (_, _, _) async => GameSearchResults(
        byDataGateway: {
          'dg_bgg': [hit('926')],
        },
      ),
      build: () {
        names = Completer<Map<String, String>>();
        addTearDown(() {
          if (!names.isCompleted) names.complete({});
        });
        return build(sourceNames: () => names.future);
      },
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        // The names arrive after the results have.
        names.complete({'dg_bgg': 'BoardGameGeek'});
        await settle();
      },
      skip: 1,
      expect: () => [
        isA<GameSearchReady>().having(
          (s) => s.fromSources.single.source.name,
          'name',
          isNull,
        ),
        isA<GameSearchReady>().having(
          (s) => s.fromSources.single.source.name,
          'name',
          'BoardGameGeek',
        ),
      ],
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'a failed read of the names leaves every DataGateway unnamed',
      setUp: () => remote.onSearch = (_, _, _) async => GameSearchResults(
        byDataGateway: {
          'dg_bgg': [hit('926')],
        },
      ),
      build: () => build(sourceNames: () async => throw StateError('403')),
      act: (bloc) async {
        await settle();
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
      },
      skip: 1,
      expect: () => [
        isA<GameSearchReady>().having(
          (s) => s.fromSources.single.source.name,
          'name',
          isNull,
        ),
      ],
    );
  });

  group('the filter', () {
    blocTest<GameSearchBloc, GameSearchState>(
      'searches the current text again, narrowed',
      setUp: () =>
          remote.onSearch = (_, _, _) async => const GameSearchResults(),
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        bloc.add(const GameSearchFilterChanged(_expansions));
        await settle();
      },
      skip: 2,
      expect: () => [
        const GameSearchLoading(query: 'catan', filter: _expansions),
        const GameSearchReady(query: 'catan', filter: _expansions),
      ],
      verify: (_) =>
          expect(remote.calls, ['search(catan)', 'search(catan [expansion])']),
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'sends platform types too',
      setUp: () =>
          remote.onSearch = (_, _, _) async => const GameSearchResults(),
      build: build,
      act: (bloc) async {
        bloc
          ..add(
            const GameSearchFilterChanged(
              GameSearchFilter(platformTypes: {PlatformType.tabletop}),
            ),
          )
          ..add(const GameSearchQueryChanged('catan'));
        await settle();
      },
      verify: (_) => expect(remote.calls, ['search(catan {tabletop})']),
    );

    const keepUndated = GameSearchFilter(
      publishYear: GameSearchRange(includeUnknown: true),
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'a change that narrows nothing new is kept without searching again',
      setUp: () =>
          remote.onSearch = (_, _, _) async => const GameSearchResults(),
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        // Keeping undated games, with no year bound, narrows nothing.
        bloc.add(const GameSearchFilterChanged(keepUndated));
        await settle();
        // Nor does the same filter again.
        bloc.add(const GameSearchFilterChanged(keepUndated));
        await settle();
      },
      skip: 2,
      expect: () => [
        const GameSearchReady(query: 'catan', filter: keepUndated),
      ],
      verify: (_) => expect(remote.calls, ['search(catan)']),
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'a change that narrows nothing new keeps everything the answer showed',
      setUp: () => remote.onSearch = (_, _, _) async => GameSearchResults(
        local: [hit('catan')],
        failedDataGateways: const {'dg_down'},
        unfilterableDataGateways: const {'dg_bgg'},
      ),
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        bloc.add(const GameSearchFilterChanged(keepUndated));
        await settle();
      },
      skip: 2,
      expect: () => [
        GameSearchReady(
          query: 'catan',
          onServer: [hit('catan')],
          missingSources: const [GameSearchSource(id: 'dg_down')],
          unfilterableSources: const [GameSearchSource(id: 'dg_bgg')],
          filter: keepUndated,
        ),
      ],
    );

    group('a change that narrows nothing new, made while a search is out, is '
        'kept when that search', () {
      /// Types, keeps undated games while the search is out, then has it
      /// end in [error].
      Future<void> changeWhilePending(GameSearchBloc bloc, Object error) async {
        // Made inside the test's zone: an error can't cross into another.
        final pending = Completer<GameSearchResults>();
        remote.onSearch = (_, _, _) => pending.future;
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        bloc.add(const GameSearchFilterChanged(keepUndated));
        await settle();
        pending.completeError(error);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      blocTest<GameSearchBloc, GameSearchState>(
        'fails',
        build: build,
        act: (bloc) => changeWhilePending(bloc, unreachable()),
        skip: 2,
        expect: () => [
          const GameSearchFailed(query: 'catan', filter: keepUndated),
        ],
      );

      blocTest<GameSearchBloc, GameSearchState>(
        'is refused',
        build: build,
        act: (bloc) =>
            changeWhilePending(bloc, const GamesForbiddenException('403')),
        skip: 2,
        expect: () => [
          const GameSearchDenied(query: 'catan', filter: keepUndated),
        ],
      );

      blocTest<GameSearchBloc, GameSearchState>(
        'falls back to a cache that fails too',
        build: () => build(cache: _FailingSearchCache()),
        act: (bloc) => changeWhilePending(bloc, unreachable()),
        skip: 2,
        expect: () => [
          const GameSearchFailed(query: 'catan', filter: keepUndated),
        ],
      );
    });

    blocTest<GameSearchBloc, GameSearchState>(
      'with nothing typed, is only remembered',
      build: build,
      act: (bloc) => bloc.add(const GameSearchFilterChanged(_expansions)),
      expect: () => [const GameSearchIdle(filter: _expansions)],
      verify: (_) => expect(remote.calls, isEmpty),
    );

    late Completer<GameSearchResults> unfiltered;

    blocTest<GameSearchBloc, GameSearchState>(
      'an older answer that lands last does not replace the newer one',
      setUp: () {
        unfiltered = Completer<GameSearchResults>();
        remote.onSearch = (_, filter, _) => filter.contentTypes.isEmpty
            ? unfiltered.future
            : Future.value(GameSearchResults(local: [hit('newer')]));
      },
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        bloc.add(const GameSearchFilterChanged(_expansions));
        await settle();
        // Answers after the filtered search has.
        unfiltered.complete(GameSearchResults(local: [hit('older')]));
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        const GameSearchLoading(query: 'catan', filter: _expansions),
        GameSearchReady(
          query: 'catan',
          onServer: [hit('newer')],
          filter: _expansions,
        ),
      ],
    );
  });

  blocTest<GameSearchBloc, GameSearchState>(
    'a refusal says the user may not search, rather than searching the '
    'cache',
    setUp: () =>
        remote.onSearch = (_, _, _) async =>
            throw const GamesForbiddenException('403'),
    build: () {
      final db = inMemoryServerDatabase();
      addTearDown(db.close);
      return build(cache: GameRepositoryImpl(db, userId: 'user-a'));
    },
    act: (bloc) async {
      bloc
        ..add(const GameSearchFilterChanged(_expansions))
        ..add(const GameSearchQueryChanged('catan'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
    },
    skip: 2,
    expect: () => [const GameSearchDenied(query: 'catan', filter: _expansions)],
    verify: (_) => expect(remote.calls, [
      'search(catan [expansion])',
      'search(catan [expansion] -external)',
    ]),
  );

  group('when the DataGateways are refused', () {
    const refused = GamesForbiddenException('403', apiMessage: 'm');

    blocTest<GameSearchBloc, GameSearchState>(
      'a 403 asking the DataGateways retries without them and shows this '
      "server's results",
      setUp: () => remote.onSearch = (_, _, includeExternal) async =>
          includeExternal
          ? throw refused
          : GameSearchResults(local: [hit('catan')]),
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        GameSearchReady(
          query: 'catan',
          onServer: [hit('catan')],
          dataGatewaysRefused: true,
          refusalMessage: 'm',
        ),
      ],
      verify: (_) =>
          expect(remote.calls, ['search(catan)', 'search(catan -external)']),
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'the next search in the session skips the DataGateways from the start',
      setUp: () =>
          remote.onSearch = (_, _, includeExternal) async =>
              includeExternal ? throw refused : const GameSearchResults(),
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        remote.calls.clear();
        bloc.add(const GameSearchQueryChanged('cata'));
        await settle();
      },
      skip: 2,
      expect: () => [
        const GameSearchLoading(query: 'cata'),
        const GameSearchReady(
          query: 'cata',
          dataGatewaysRefused: true,
          refusalMessage: 'm',
        ),
      ],
      verify: (_) => expect(remote.calls, ['search(cata -external)']),
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'a 403 on the retry too is the catalog refused',
      setUp: () => remote.onSearch = (_, _, _) async => throw refused,
      build: () {
        counting = _CountingForgetCache();
        return build(cache: counting);
      },
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        const GameSearchDenied(query: 'catan'),
      ],
      verify: (_) {
        expect(remote.calls, ['search(catan)', 'search(catan -external)']);
        expect(counting.forgotten, 1);
      },
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'a signed-out grant never asks the DataGateways',
      setUp: () =>
          remote.onSearch = (_, _, _) async =>
              GameSearchResults(local: [hit('catan')]),
      build: () => build(grant: DataGatewaySearchGrant.signedOut()),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        GameSearchReady(
          query: 'catan',
          onServer: [hit('catan')],
          dataGatewaysRefused: true,
        ),
      ],
      verify: (_) => expect(remote.calls, ['search(catan -external)']),
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'a 403 on a search that did not ask the DataGateways is not retried',
      setUp: () => remote.onSearch = (_, _, _) async => throw refused,
      build: () => build(grant: DataGatewaySearchGrant.signedOut()),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        const GameSearchDenied(query: 'catan'),
      ],
      verify: (_) => expect(remote.calls, ['search(catan -external)']),
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'a retry that fails otherwise searches this device',
      setUp: () =>
          remote.onSearch = (_, _, includeExternal) async =>
              throw includeExternal ? refused : unreachable(),
      build: () =>
          build(cache: FakeGamesCache([game('g_catan', title: 'Catan')])),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        isA<GameSearchReady>()
            .having((s) => s.fromCache, 'fromCache', isTrue)
            .having((s) => s.dataGatewaysRefused, 'refused', isFalse)
            .having((s) => s.refusalMessage, 'message', isNull),
      ],
      verify: (_) =>
          expect(remote.calls, ['search(catan)', 'search(catan -external)']),
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'names that arrive later keep the refusal on the answer',
      setUp: () =>
          remote.onSearch = (_, _, includeExternal) async => includeExternal
          ? throw refused
          : GameSearchResults(
              local: [hit('catan')],
              byDataGateway: {
                'dg_bgg': [hit('926')],
              },
            ),
      build: () {
        lateNames = Completer();
        return build(sourceNames: () => lateNames.future);
      },
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        lateNames.complete({'dg_bgg': 'BoardGameGeek'});
        await settle();
      },
      // A refused answer shows no DataGateway rows, so its count is the rows
      // shown (#999), and a name has nothing to name.
      verify: (bloc) => expect(
        bloc.state,
        isA<GameSearchReady>()
            .having((s) => s.dataGatewaysRefused, 'refused', isTrue)
            .having((s) => s.refusalMessage, 'message', 'm')
            .having((s) => s.fromSources, 'fromSources', isEmpty)
            .having((s) => s.resultCount, 'resultCount', 1),
      ),
    );

    // No one waits for a search superseded before its 403 lands, but the
    // 403 may be the catalog's, and only the retry tells (#557).
    blocTest<GameSearchBloc, GameSearchState>(
      'a search superseded before its 403 lands still retries, and a 403 '
      'there too forgets the catalog',
      setUp: () {
        superseded = Completer();
        addTearDown(() {
          if (!superseded.isCompleted) {
            superseded.complete(const GameSearchResults());
          }
        });
        remote.onSearch = (query, _, includeExternal) {
          if (query != 'old') {
            return Future.value(GameSearchResults(local: [hit('newer')]));
          }
          return includeExternal ? superseded.future : Future.error(refused);
        };
      },
      build: () {
        counting = _CountingForgetCache();
        return build(cache: counting);
      },
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('old'));
        await settle();
        bloc.add(const GameSearchQueryChanged('new'));
        await settle();
        superseded.completeError(refused);
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'old'),
        const GameSearchLoading(query: 'new'),
        GameSearchReady(query: 'new', onServer: [hit('newer')]),
      ],
      verify: (_) {
        expect(remote.calls, [
          'search(old)',
          'search(new)',
          'search(old -external)',
        ]);
        expect(counting.forgotten, 1);
      },
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'a search superseded before its 403 lands still learns the refusal, '
      'and shows nothing',
      setUp: () {
        superseded = Completer();
        addTearDown(() {
          if (!superseded.isCompleted) {
            superseded.complete(const GameSearchResults());
          }
        });
        remote.onSearch = (query, _, includeExternal) {
          if (query != 'old') {
            return Future.value(GameSearchResults(local: [hit('newer')]));
          }
          return includeExternal
              ? superseded.future
              : Future.value(GameSearchResults(local: [hit('older')]));
        };
      },
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('old'));
        await settle();
        bloc.add(const GameSearchQueryChanged('new'));
        await settle();
        superseded.completeError(refused);
        await settle();
        remote.calls.clear();
        bloc.add(const GameSearchQueryChanged('next'));
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'old'),
        const GameSearchLoading(query: 'new'),
        GameSearchReady(query: 'new', onServer: [hit('newer')]),
        const GameSearchLoading(query: 'next'),
        GameSearchReady(
          query: 'next',
          onServer: [hit('newer')],
          dataGatewaysRefused: true,
          refusalMessage: 'm',
        ),
      ],
      verify: (_) => expect(remote.calls, ['search(next -external)']),
    );

    // A stale retry still learned the refusal, so the session remembers it,
    // but nothing it found is shown.
    blocTest<GameSearchBloc, GameSearchState>(
      'a stale 403 retry is dropped',
      setUp: () {
        final retry = Completer<GameSearchResults>();
        addTearDown(() {
          if (!retry.isCompleted) retry.complete(const GameSearchResults());
        });
        remote.onSearch = (query, _, includeExternal) {
          if (query == 'old') {
            return includeExternal
                ? Future.error(refused)
                : (retryOf = retry).future;
          }
          return Future.value(GameSearchResults(local: [hit('newer')]));
        };
      },
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('old'));
        await settle();
        bloc.add(const GameSearchQueryChanged('new'));
        await settle();
        retryOf!.complete(GameSearchResults(local: [hit('older')]));
        await settle();
        remote.calls.clear();
        bloc.add(const GameSearchQueryChanged('next'));
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'old'),
        const GameSearchLoading(query: 'new'),
        GameSearchReady(query: 'new', onServer: [hit('newer')]),
        const GameSearchLoading(query: 'next'),
        GameSearchReady(
          query: 'next',
          onServer: [hit('newer')],
          dataGatewaysRefused: true,
          refusalMessage: 'm',
        ),
      ],
      verify: (_) => expect(remote.calls, ['search(next -external)']),
    );
  });

  // Shown again, an answer reads its own refusal, not the session's grant:
  // the grant can learn one after the answer landed (#999).
  group('#999 each answer keeps its own refusal', () {
    const refused = GamesForbiddenException('403', apiMessage: 'Not for you');
    final azulOnServer = hit('g_azul', gameId: 'g_azul');
    final azul = GameSearchResults(
      local: [azulOnServer],
      byDataGateway: {
        'bgg': [hit('926')],
      },
    );

    late FakeGameSearchChannel channel;
    late DataGatewaySearchGrant grant;

    /// Search A (`catan`) asks the DataGateways and its 403 is held while
    /// search B (`azul`) answers with [azul]. Then A's 403 lands: superseded,
    /// it retries over REST, and that answer refuses the grant. Over the
    /// stream, the socket can't serve A, so its 403 comes over REST, and B's
    /// answers stream in on either side of it.
    Future<void> learnRefusalLate(
      GameSearchBloc bloc, {
      required bool streamed,
    }) async {
      final held = Completer<GameSearchResults>();
      addTearDown(() {
        if (!held.isCompleted) held.complete(const GameSearchResults());
      });
      remote.onSearch = (query, _, includeExternal) {
        if (query != 'catan') return Future.value(azul);
        return includeExternal
            ? held.future
            : Future.value(GameSearchResults(local: [hit('older')]));
      };
      channel.onListen = (search) {
        if (search.described == 'catan') {
          search.fail(const RealtimeUnavailableException('down'));
        }
      };
      bloc.add(const GameSearchQueryChanged('catan'));
      await settle();
      bloc.add(const GameSearchQueryChanged('azul'));
      await settle();
      if (streamed) {
        channel.searches.last.answer(azul, localDone: true);
        await settle();
      }
      held.completeError(refused);
      await settle();
      if (streamed) {
        channel.searches.last.answer(azul, localDone: true, done: true);
        await settle();
      }
    }

    /// A search asks the DataGateways and is refused, with the server's
    /// words, and the retry without them answers one hit from this server.
    /// The DataGateway rows in that answer were not asked for, so they are
    /// not shown: neither the one that would stand alone nor the one that
    /// would merge with the hit on this server, sharing its game.
    Future<void> refuseAndRetry(
      GameSearchBloc bloc, {
      required bool streamed,
    }) async {
      final retried = GameSearchResults(
        local: [hit('catan', gameId: 'g_catan')],
        byDataGateway: {
          'bgg': [hit('926'), hit('13', gameId: 'g_catan')],
        },
      );
      remote.onSearch = (_, _, includeExternal) async =>
          includeExternal ? throw refused : retried;
      channel.onListen = (search) {
        if (search.described == 'catan') search.fail(refused);
      };
      bloc.add(const GameSearchQueryChanged('catan'));
      await settle();
      if (streamed) {
        channel.searches.last.answer(retried, localDone: true, done: true);
        await settle();
      }
    }

    for (final streamed in [false, true]) {
      group(streamed ? 'over the stream' : 'over REST', () {
        GameSearchBloc make() {
          channel = FakeGameSearchChannel();
          return build(
            stream: streamed ? channel : null,
            grant: grant = DataGatewaySearchGrant(),
          );
        }

        /// Each scenario this group runs, ending in the answer shown again.
        /// The first two's answers asked the DataGateways; the last's were
        /// refused.
        final scenarios = <String, Future<void> Function(GameSearchBloc)>{
          'a name arrives after a late refusal': (bloc) async {
            await learnRefusalLate(bloc, streamed: streamed);
            bloc.add(const GameSearchDataGatewaysLoaded({'bgg': 'BGG'}));
            await settle();
          },
          'a game is found gone after a late refusal': (bloc) async {
            await learnRefusalLate(bloc, streamed: streamed);
            bloc.add(GameSearchGameGone(azulOnServer.gameId!));
            await settle();
          },
          'a name arrives after a refusal': (bloc) async {
            await refuseAndRetry(bloc, streamed: streamed);
            bloc.add(const GameSearchDataGatewaysLoaded({'bgg': 'BGG'}));
            await settle();
          },
        };

        blocTest<GameSearchBloc, GameSearchState>(
          'an answer that asked keeps its DataGateway rows when a later '
          'refusal is learnt and a name arrives',
          build: make,
          act: scenarios['a name arrives after a late refusal'],
          verify: (bloc) {
            expect(grant.mayAsk, isFalse, reason: 'the refusal was learnt');
            expect(
              bloc.state,
              isA<GameSearchReady>()
                  .having((s) => s.query, 'query', 'azul')
                  .having((s) => s.dataGatewaysRefused, 'refused', isFalse)
                  .having(
                    (s) => s.fromSources.single.source.name,
                    'name',
                    'BGG',
                  )
                  .having((s) => s.resultCount, 'resultCount', 2),
            );
          },
        );

        blocTest<GameSearchBloc, GameSearchState>(
          'an answer that asked keeps its DataGateway rows when a later '
          'refusal is learnt and a game is found gone',
          build: make,
          act: scenarios['a game is found gone after a late refusal'],
          verify: (bloc) {
            expect(grant.mayAsk, isFalse, reason: 'the refusal was learnt');
            expect(
              bloc.state,
              isA<GameSearchReady>()
                  .having((s) => s.query, 'query', 'azul')
                  .having((s) => s.dataGatewaysRefused, 'refused', isFalse)
                  .having((s) => s.fromSources, 'fromSources', hasLength(1))
                  .having((s) => s.onServer, 'onServer', isEmpty),
            );
          },
        );

        blocTest<GameSearchBloc, GameSearchState>(
          'a refused answer stays refused, with its message, when shown again',
          build: make,
          act: scenarios['a name arrives after a refusal'],
          verify: (bloc) => expect(
            bloc.state,
            isA<GameSearchReady>()
                .having((s) => s.dataGatewaysRefused, 'refused', isTrue)
                .having((s) => s.refusalMessage, 'message', 'Not for you')
                .having(
                  (s) => s.onServer.length + s.fromSources.length,
                  'rows shown',
                  1,
                )
                .having((s) => s.resultCount, 'resultCount', 1),
          ),
        );

        // Every answer is checked, the first as well as the one shown
        // again, so a first answer wrongly taken as asked fails here even
        // where being shown again would refuse it.
        test(
          'a refused answer holds no DataGateway rows, shown or merged, from '
          'its first showing on',
          () async {
            for (final MapEntry(key: name, value: run) in scenarios.entries) {
              final refusedHere = name == 'a name arrives after a refusal';
              final bloc = make();
              final readies = <GameSearchReady>[];
              final heard = bloc.stream.listen((state) {
                if (state is GameSearchReady) readies.add(state);
              });
              await run(bloc);
              await bloc.close();
              await heard.cancel();

              expect(readies, isNotEmpty, reason: name);
              for (final ready in readies) {
                expect(ready.dataGatewaysRefused, refusedHere, reason: name);
                if (!refusedHere) continue;
                expect(ready.refusalMessage, 'Not for you', reason: name);
                expect(ready.fromSources, isEmpty, reason: name);
                expect(ready.mergedSources, isEmpty, reason: name);
              }
            }
          },
        );
      });
    }
  });

  group('a refusal', () {
    const refused = GamesForbiddenException('403');
    late ServerDatabase db;
    late GameRepositoryImpl cache;
    final catan = game('g_catan', title: 'Catan');

    setUp(() async {
      db = inMemoryServerDatabase();
      cache = GameRepositoryImpl(db, userId: 'user-a');
      await cache.cacheGame(catan);
    });
    tearDown(() => db.close());

    /// What a search over [cache] shows when the server can't be reached.
    Future<GameSearchState> searchOffline() async {
      remote.onSearch = (_, _, _) async => throw unreachable();
      final search = build(cache: cache);
      addTearDown(search.close);
      search.add(const GameSearchQueryChanged('catan'));
      await settle();
      return search.state;
    }

    blocTest<GameSearchBloc, GameSearchState>(
      'forgets the catalog, so a later failed search finds nothing cached',
      setUp: () => remote.onSearch = (_, _, _) async => throw refused,
      build: () => build(cache: cache),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        remote.onSearch = (_, _, _) async => throw unreachable();
        bloc.add(const GameSearchQueryChanged('cata'));
        await settle();
      },
      skip: 2,
      expect: () => [
        const GameSearchLoading(query: 'cata'),
        const GameSearchReady(query: 'cata', fromCache: true),
      ],
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'still says the user may not search when forgetting fails',
      setUp: () => remote.onSearch = (_, _, _) async => throw refused,
      build: () => build(cache: _FailingForgetCache()),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        const GameSearchDenied(query: 'catan'),
      ],
    );

    test('in search leaves a new search nothing cached', () async {
      remote.onSearch = (_, _, _) async => throw refused;
      final first = build(cache: cache)
        ..add(const GameSearchQueryChanged('catan'));
      await first.stream.firstWhere((s) => s is GameSearchDenied);
      await first.close();

      expect(
        await searchOffline(),
        const GameSearchReady(query: 'catan', fromCache: true),
      );
    });

    test('in search leaves browse nothing cached', () async {
      remote.onSearch = (_, _, _) async => throw refused;
      final search = build(cache: cache)
        ..add(const GameSearchQueryChanged('catan'));
      await search.stream.firstWhere((s) => s is GameSearchDenied);
      await search.close();

      remote.onFetchPage = (_, _) async => throw unreachable();
      final browse = GameBrowseBloc(remote: remote, cache: cache, pageSize: 2);
      addTearDown(browse.close);
      final states = <GameBrowseState>[];
      final sub = browse.stream.listen(states.add);
      addTearDown(sub.cancel);
      browse.add(const GameBrowseLoadRequested());
      await pumpEventQueue();

      expect(states, [const GameBrowseLoading(), const GameBrowseFailed()]);
    });

    test('in browse leaves search nothing cached', () async {
      remote.onFetchPage = (_, _) async => throw refused;
      final browse = GameBrowseBloc(remote: remote, cache: cache, pageSize: 2)
        ..add(const GameBrowseLoadRequested());
      await browse.stream.firstWhere((s) => s is GameBrowseDenied);
      await browse.close();

      expect(
        await searchOffline(),
        const GameSearchReady(query: 'catan', fromCache: true),
      );
    });
  });

  group('a game found gone', () {
    final results = GameSearchResults(
      local: [hit('g_catan', gameId: 'g_catan')],
      byDataGateway: {
        'dg_bgg': [hit('926')],
        'dg_igdb': [hit('c-1', gameId: 'g_elsewhere')],
      },
    );
    late StreamController<String> gone;

    setUp(() => gone = StreamController<String>.broadcast());
    tearDown(() => gone.close());

    blocTest<GameSearchBloc, GameSearchState>(
      'is heard of wherever it was found',
      setUp: () => remote.onSearch = (_, _, _) async => results,
      build: () => build(gone: gone.stream),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        gone.add('g_elsewhere');
      },
      skip: 2,
      expect: () => [
        GameSearchReady(
          query: 'catan',
          onServer: [hit('g_catan', gameId: 'g_catan')],
          fromSources: [
            GameSearchSourceHit(
              source: const GameSearchSource(id: 'dg_bgg'),
              hit: hit('926'),
            ),
          ],
        ),
      ],
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'stops being heard of once the search is closed',
      build: () => build(gone: gone.stream),
      verify: (_) => expect(gone.hasListener, isFalse),
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'is taken down from either section, and the rest stays',
      setUp: () => remote.onSearch = (_, _, _) async => results,
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        bloc
          ..add(const GameSearchGameGone('g_catan'))
          ..add(const GameSearchGameGone('g_elsewhere'));
      },
      skip: 2,
      expect: () => [
        GameSearchReady(
          query: 'catan',
          fromSources: [
            GameSearchSourceHit(
              source: const GameSearchSource(id: 'dg_bgg'),
              hit: hit('926'),
            ),
            GameSearchSourceHit(
              source: const GameSearchSource(id: 'dg_igdb'),
              hit: hit('c-1', gameId: 'g_elsewhere'),
            ),
          ],
        ),
        GameSearchReady(
          query: 'catan',
          fromSources: [
            GameSearchSourceHit(
              source: const GameSearchSource(id: 'dg_bgg'),
              hit: hit('926'),
            ),
          ],
        ),
      ],
    );

    blocTest<GameSearchBloc, GameSearchState>(
      "stays down when the DataGateways' names arrive after it",
      setUp: () => remote.onSearch = (_, _, _) async => results,
      build: () {
        final names = Completer<Map<String, String>>();
        addTearDown(() {
          if (!names.isCompleted) names.complete({});
        });
        lateNames = names;
        return build(sourceNames: () => names.future);
      },
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        bloc.add(const GameSearchGameGone('g_catan'));
        await settle();
        lateNames.complete({'dg_bgg': 'BoardGameGeek'});
        await settle();
      },
      skip: 3,
      expect: () => [
        isA<GameSearchReady>()
            .having((s) => s.onServer, 'onServer', isEmpty)
            .having(
              (s) => s.fromSources.map((r) => r.source.name),
              'names',
              contains('BoardGameGeek'),
            ),
      ],
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'is taken down from what this device found, too',
      setUp: () => remote.onSearch = (_, _, _) async => throw unreachable(),
      build: () {
        final db = inMemoryServerDatabase();
        addTearDown(db.close);
        final cache = GameRepositoryImpl(db, userId: 'user-a');
        lateCache = cache;
        return build(cache: cache);
      },
      act: (bloc) async {
        await lateCache.cacheGames([
          game('g_catan', title: 'Catan'),
          game('g_seafarers', title: 'Catan: Seafarers'),
        ]);
        bloc.add(const GameSearchQueryChanged('catan'));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        bloc.add(const GameSearchGameGone('g_catan'));
      },
      skip: 2,
      expect: () => [
        isA<GameSearchReady>()
            .having((s) => s.fromCache, 'fromCache', isTrue)
            .having((s) => s.onServer.map((h) => h.gameId), 'gameIds', [
              'g_seafarers',
            ]),
      ],
    );
  });

  group('games imported from the screen (#595)', () {
    final results = GameSearchResults(
      local: [hit('g_catan', gameId: 'g_catan')],
      byDataGateway: {
        'dg_bgg': [hit('926'), hit('927')],
        // The same External ID in another DataGateway is another game.
        'dg_igdb': [hit('926')],
      },
    );

    GameSearchSourceHit from(String sourceId, GameSearchHit hit) =>
        GameSearchSourceHit(
          source: GameSearchSource(id: sourceId),
          hit: hit,
        );

    blocTest<GameSearchBloc, GameSearchState>(
      'GamesImported marks matching source hits as on the server',
      setUp: () => remote.onSearch = (_, _, _) async => results,
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        bloc.add(
          const GameSearchGamesImported({
            (gatewayId: 'dg_bgg', externalId: '926'): 'g_seafarers',
          }),
        );
      },
      skip: 2,
      expect: () => [
        GameSearchReady(
          query: 'catan',
          onServer: [hit('g_catan', gameId: 'g_catan')],
          fromSources: [
            from('dg_bgg', hit('926', gameId: 'g_seafarers')),
            from('dg_bgg', hit('927')),
            from('dg_igdb', hit('926')),
          ],
        ),
      ],
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'non-matching hits and onServer are unchanged',
      setUp: () => remote.onSearch = (_, _, _) async => results,
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        bloc.add(
          const GameSearchGamesImported({
            (gatewayId: 'dg_bgg', externalId: '999'): 'g_elsewhere',
            (gatewayId: 'dg_steam', externalId: '927'): 'g_other',
          }),
        );
        await settle();
      },
      skip: 2,
      // Nothing it names is shown, so there is nothing new to show.
      expect: () => <GameSearchState>[],
      verify: (bloc) => expect(
        bloc.state,
        GameSearchReady(
          query: 'catan',
          onServer: [hit('g_catan', gameId: 'g_catan')],
          fromSources: [
            from('dg_bgg', hit('926')),
            from('dg_bgg', hit('927')),
            from('dg_igdb', hit('926')),
          ],
        ),
      ),
    );

    // The server no longer has the game the import made, but the DataGateway
    // still has the result: it is there to import again, as a result the
    // screen never imported is. Whichever is heard first: a page opened from
    // the pop-up can find the game gone before the pop-up has left.
    for (final goneFirst in [false, true]) {
      blocTest<GameSearchBloc, GameSearchState>(
        'an imported game found gone leaves its result not on the server'
        '${goneFirst ? ', found gone first' : ''}',
        setUp: () => remote.onSearch = (_, _, _) async => results,
        build: build,
        act: (bloc) async {
          bloc.add(const GameSearchQueryChanged('catan'));
          await settle();
          const events = <GameSearchEvent>[
            GameSearchGamesImported({
              (gatewayId: 'dg_bgg', externalId: '926'): 'g_seafarers',
            }),
            GameSearchGameGone('g_seafarers'),
          ];
          (goneFirst ? events.reversed : events).forEach(bloc.add);
          await settle();
        },
        verify: (bloc) => expect(
          bloc.state,
          GameSearchReady(
            query: 'catan',
            onServer: [hit('g_catan', gameId: 'g_catan')],
            fromSources: [
              from('dg_bgg', hit('926')),
              from('dg_bgg', hit('927')),
              from('dg_igdb', hit('926')),
            ],
          ),
        ),
      );
    }

    blocTest<GameSearchBloc, GameSearchState>(
      'an imported game found gone and imported again shows as the new game',
      setUp: () => remote.onSearch = (_, _, _) async => results,
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        bloc
          ..add(
            const GameSearchGamesImported({
              (gatewayId: 'dg_bgg', externalId: '926'): 'g_seafarers',
            }),
          )
          ..add(const GameSearchGameGone('g_seafarers'))
          ..add(
            const GameSearchGamesImported({
              (gatewayId: 'dg_bgg', externalId: '926'): 'g_again',
            }),
          );
        await settle();
      },
      verify: (bloc) => expect(
        (bloc.state as GameSearchReady).fromSources.first,
        from('dg_bgg', hit('926', gameId: 'g_again')),
      ),
    );

    blocTest<GameSearchBloc, GameSearchState>(
      "stays marked when the DataGateways' names arrive after it",
      setUp: () => remote.onSearch = (_, _, _) async => results,
      build: () {
        final names = Completer<Map<String, String>>();
        addTearDown(() {
          if (!names.isCompleted) names.complete({});
        });
        lateNames = names;
        return build(sourceNames: () => names.future);
      },
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        bloc.add(
          const GameSearchGamesImported({
            (gatewayId: 'dg_bgg', externalId: '926'): 'g_seafarers',
          }),
        );
        await settle();
        lateNames.complete({'dg_bgg': 'BoardGameGeek'});
        await settle();
      },
      skip: 3,
      expect: () => [
        isA<GameSearchReady>().having(
          (s) => [
            for (final GameSearchSourceHit(:source, :hit) in s.fromSources)
              (source.name, hit.externalId, hit.gameId),
          ],
          'fromSources',
          [
            ('BoardGameGeek', '926', 'g_seafarers'),
            ('BoardGameGeek', '927', null),
            (null, '926', null),
          ],
        ),
      ],
    );
  });

  group('when the server cannot be reached', () {
    late ServerDatabase db;
    late GameRepositoryImpl cache;

    setUp(() {
      db = inMemoryServerDatabase();
      cache = GameRepositoryImpl(db, userId: 'user-a');
      remote.onSearch = (_, _, _) async => throw unreachable();
    });
    tearDown(() => db.close());

    blocTest<GameSearchBloc, GameSearchState>(
      'searches the games cached on this device instead, narrowed by the '
      'filter',
      setUp: () => cache.cacheGames([
        game('g_catan', title: 'Catan'),
        game(
          'g_seafarers',
          title: 'Catan: Seafarers',
          contentType: ContentType.expansion,
        ),
        game('g_azul', title: 'Azul'),
      ]),
      build: () => build(cache: cache),
      act: (bloc) async {
        bloc
          ..add(const GameSearchFilterChanged(_expansions))
          ..add(const GameSearchQueryChanged('catan'));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      },
      skip: 2,
      expect: () => [
        const GameSearchReady(
          query: 'catan',
          fromCache: true,
          filter: _expansions,
          onServer: [
            GameSearchHit(
              externalId: 'g_seafarers',
              title: 'Catan: Seafarers',
              contentType: ContentType.expansion,
              gameId: 'g_seafarers',
            ),
          ],
        ),
      ],
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'finds a cached match of the filter past a page of other matches',
      setUp: () => cache.cacheGames([
        for (var i = 0; i < GamesRemoteDataSource.searchPageSize; i++)
          game('g_catan_$i', title: 'Catan ${i.toString().padLeft(2, '0')}'),
        game(
          'g_seafarers',
          title: 'Catan: Seafarers',
          contentType: ContentType.expansion,
        ),
      ]),
      build: () => build(cache: cache),
      act: (bloc) async {
        bloc
          ..add(const GameSearchFilterChanged(_expansions))
          ..add(const GameSearchQueryChanged('catan'));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      },
      skip: 2,
      expect: () => [
        const GameSearchReady(
          query: 'catan',
          fromCache: true,
          filter: _expansions,
          onServer: [
            GameSearchHit(
              externalId: 'g_seafarers',
              title: 'Catan: Seafarers',
              contentType: ContentType.expansion,
              gameId: 'g_seafarers',
            ),
          ],
        ),
      ],
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'finds nothing cached when narrowed by platform type, which the cache '
      'does not hold',
      setUp: () => cache.cacheGames([game('g_catan', title: 'Catan')]),
      build: () => build(cache: cache),
      act: (bloc) async {
        bloc
          ..add(
            const GameSearchFilterChanged(
              GameSearchFilter(platformTypes: {PlatformType.tabletop}),
            ),
          )
          ..add(const GameSearchQueryChanged('catan'));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      },
      skip: 2,
      expect: () => [
        const GameSearchReady(
          query: 'catan',
          fromCache: true,
          filter: GameSearchFilter(platformTypes: {PlatformType.tabletop}),
        ),
      ],
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'fails when there is no cache to read',
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        const GameSearchFailed(query: 'catan'),
      ],
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'a retry asks the server again',
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        remote.onSearch = (_, _, _) async => const GameSearchResults();
        bloc.add(const GameSearchRetryRequested());
        await settle();
      },
      skip: 2,
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        const GameSearchReady(query: 'catan'),
      ],
    );
  });

  group('as each source answers', () {
    late FakeGameSearchChannel channel;
    late DataGatewaySearchGrant grant;

    setUp(() => channel = FakeGameSearchChannel());

    final onServer = [hit('g_catan', gameId: 'g_catan')];

    /// A DataGateway's row: [externalId], as [sourceId] found it.
    GameSearchSourceHit row(String sourceId, String externalId) =>
        GameSearchSourceHit(
          source: GameSearchSource(id: sourceId),
          hit: hit(externalId),
        );

    blocTest<GameSearchBloc, GameSearchState>(
      'answers stream in as they arrive, searching until done',
      build: () => build(stream: channel),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        final search = channel.searches.single;
        final local = GameSearchResults(local: onServer);
        search.answer(local, localDone: true);
        await settle();
        final twoSources = local.copyWith(
          byDataGateway: {
            'dg_bgg': [hit('926')],
            'dg_igdb': [hit('c-1')],
          },
        );
        search.answer(twoSources, localDone: true);
        await settle();
        // More from the first source, after the second's: its rows stay
        // together, in the order the sources first answered.
        search.answer(
          twoSources.copyWith(
            byDataGateway: {
              'dg_bgg': [hit('926'), hit('927')],
              'dg_igdb': [hit('c-1')],
            },
          ),
          localDone: true,
          done: true,
        );
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        GameSearchReady(
          query: 'catan',
          onServer: onServer,
          searching: true,
          streamed: true,
        ),
        GameSearchReady(
          query: 'catan',
          onServer: onServer,
          fromSources: [row('dg_bgg', '926'), row('dg_igdb', 'c-1')],
          searching: true,
          streamed: true,
        ),
        GameSearchReady(
          query: 'catan',
          onServer: onServer,
          fromSources: [
            row('dg_bgg', '926'),
            row('dg_bgg', '927'),
            row('dg_igdb', 'c-1'),
          ],
          streamed: true,
        ),
      ],
      verify: (_) {
        expect(channel.calls, ['search(catan)']);
        expect(remote.calls, isEmpty);
      },
    );

    // The screen says a streamed search's first results and its end from
    // its footer, and an answer that came whole from the count above the
    // results (#473), so it reads which this is from the answer itself.
    blocTest<GameSearchBloc, GameSearchState>(
      'says which answers came over the stream, search by search',
      setUp: () {
        remote.onSearch = (_, _, _) async => GameSearchResults(local: onServer);
        // The socket can't serve the second search, so REST does.
        channel.onListen = (search) {
          if (search.described == 'azul') {
            search.fail(const RealtimeUnavailableException('down'));
          }
        };
      },
      build: () => build(stream: channel),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        // This server's half and the end in one answer: streamed all the
        // same.
        channel.searches.single.answer(
          GameSearchResults(local: onServer),
          localDone: true,
          done: true,
        );
        await settle();
        bloc.add(const GameSearchQueryChanged('azul'));
        await settle();
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        channel.searches.last.answer(
          GameSearchResults(local: onServer),
          localDone: true,
        );
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        GameSearchReady(query: 'catan', onServer: onServer, streamed: true),
        const GameSearchLoading(query: 'azul'),
        // Over REST, in a session that has a channel: not streamed.
        GameSearchReady(query: 'azul', onServer: onServer),
        const GameSearchLoading(query: 'catan'),
        GameSearchReady(
          query: 'catan',
          onServer: onServer,
          searching: true,
          streamed: true,
        ),
      ],
      verify: (_) {
        expect(channel.calls, [
          'search(catan)',
          'search(azul)',
          'search(catan)',
          // Still running as the bloc closes.
          'cancel(catan)',
        ]);
        expect(remote.calls, ['search(azul)']);
      },
    );

    blocTest<GameSearchBloc, GameSearchState>(
      "loading lasts until this server's half finishes",
      build: () => build(stream: channel),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        final search = channel.searches.single;
        final local = GameSearchResults(local: onServer);
        search.answer(local);
        await settle();
        final found = local.copyWith(
          byDataGateway: {
            'dg_bgg': [hit('926')],
          },
        );
        search.answer(found);
        await settle();
        search.answer(found, localDone: true);
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        GameSearchReady(
          query: 'catan',
          onServer: onServer,
          fromSources: [row('dg_bgg', '926')],
          searching: true,
          streamed: true,
        ),
      ],
    );

    // The server reports a game it imported again under the DataGateway it
    // came from (backend#662). Shown before the server's own half, its row
    // would go again when that half lists the game.
    blocTest<GameSearchBloc, GameSearchState>(
      "DataGateway rows wait for this server's half",
      build: () => build(stream: channel),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        final search = channel.searches.single;
        final early = GameSearchResults(
          byDataGateway: {
            'dg_bgg': [hit('13', gameId: 'g1')],
          },
        );
        search.answer(early);
        await settle();
        final both = early.copyWith(local: [hit('g1', gameId: 'g1')]);
        search.answer(both);
        await settle();
        search.answer(both, localDone: true);
        await settle();
        search.answer(both, localDone: true, done: true);
        await settle();
      },
      // No state ever lists the DataGateway's g1, and this server's row
      // stands for it.
      expect: () {
        final merged = {
          'g1': [
            GameSearchSourceHit(
              source: const GameSearchSource(id: 'dg_bgg'),
              hit: hit('13', gameId: 'g1'),
            ),
          ],
        };
        return [
          const GameSearchLoading(query: 'catan'),
          GameSearchReady(
            query: 'catan',
            onServer: [hit('g1', gameId: 'g1')],
            mergedSources: merged,
            searching: true,
            streamed: true,
          ),
          GameSearchReady(
            query: 'catan',
            onServer: [hit('g1', gameId: 'g1')],
            mergedSources: merged,
            streamed: true,
          ),
        ];
      },
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'a cut-short answer ends not searching, marked cutShort',
      build: () => build(stream: channel),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        final local = GameSearchResults(local: onServer);
        channel.searches.single
          ..answer(local, localDone: true)
          ..answer(local, localDone: true, done: true, cutShort: true);
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        GameSearchReady(
          query: 'catan',
          onServer: onServer,
          searching: true,
          streamed: true,
        ),
        GameSearchReady(
          query: 'catan',
          onServer: onServer,
          cutShort: true,
          streamed: true,
        ),
      ],
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'a new query cancels the running stream before the next search starts',
      build: () => build(stream: channel),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('cat'));
        await settle();
        final older = channel.searches.single
          ..answer(GameSearchResults(local: [hit('older')]), localDone: true);
        await settle();
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        // The cancelled search's last answer reaches no one.
        older.answer(
          GameSearchResults(local: [hit('older'), hit('late')]),
          localDone: true,
          done: true,
        );
        await settle();
        channel.searches.last.answer(
          GameSearchResults(local: [hit('newer')]),
          localDone: true,
          done: true,
        );
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'cat'),
        GameSearchReady(
          query: 'cat',
          onServer: [hit('older')],
          searching: true,
          streamed: true,
        ),
        const GameSearchLoading(query: 'catan'),
        GameSearchReady(
          query: 'catan',
          onServer: [hit('newer')],
          streamed: true,
        ),
      ],
      verify: (_) => expect(channel.calls, [
        'search(cat)',
        'cancel(cat)',
        'search(catan)',
      ]),
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'a filter change mid-stream cancels it',
      build: () => build(stream: channel),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        final unfiltered = channel.searches.single
          ..answer(GameSearchResults(local: [hit('older')]), localDone: true);
        await settle();
        bloc.add(const GameSearchFilterChanged(_expansions));
        await settle();
        unfiltered.answer(
          GameSearchResults(local: [hit('older'), hit('late')]),
          localDone: true,
          done: true,
        );
        await settle();
        channel.searches.last.answer(
          GameSearchResults(local: [hit('newer')]),
          localDone: true,
          done: true,
        );
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        GameSearchReady(
          query: 'catan',
          onServer: [hit('older')],
          searching: true,
          streamed: true,
        ),
        const GameSearchLoading(query: 'catan', filter: _expansions),
        GameSearchReady(
          query: 'catan',
          onServer: [hit('newer')],
          filter: _expansions,
          streamed: true,
        ),
      ],
      verify: (_) => expect(channel.calls, [
        'search(catan)',
        'cancel(catan)',
        'search(catan [expansion])',
      ]),
    );

    // Its handler was following the answers still arriving, and the change
    // cancelled it, as one waiting on a REST answer is.
    blocTest<GameSearchBloc, GameSearchState>(
      'retyping the same text while its answers arrive keeps them arriving',
      build: () => build(stream: channel),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        final search = channel.searches.single
          ..answer(GameSearchResults(local: onServer), localDone: true);
        await settle();
        // A trailing space, then another: each change cancels the handler
        // showing the search, and the next takes it over.
        bloc.add(const GameSearchQueryChanged('catan '));
        await settle();
        bloc.add(const GameSearchQueryChanged('catan  '));
        await settle();
        search.answer(
          GameSearchResults(
            local: onServer,
            byDataGateway: {
              'dg_bgg': [hit('926')],
            },
          ),
          localDone: true,
          done: true,
        );
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        GameSearchReady(
          query: 'catan',
          onServer: onServer,
          searching: true,
          streamed: true,
        ),
        GameSearchReady(
          query: 'catan',
          onServer: onServer,
          fromSources: [row('dg_bgg', '926')],
          streamed: true,
        ),
      ],
      verify: (_) => expect(channel.calls, ['search(catan)']),
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'other text typed after a hand-over still starts its own search',
      build: () => build(stream: channel),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        channel.searches.single.answer(
          GameSearchResults(local: onServer),
          localDone: true,
        );
        await settle();
        bloc.add(const GameSearchQueryChanged('catan '));
        await settle();
        bloc.add(const GameSearchQueryChanged('azul'));
        await settle();
        channel.searches.last.answer(
          GameSearchResults(local: [hit('g_azul', gameId: 'g_azul')]),
          localDone: true,
          done: true,
        );
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        GameSearchReady(
          query: 'catan',
          onServer: onServer,
          searching: true,
          streamed: true,
        ),
        const GameSearchLoading(query: 'azul'),
        GameSearchReady(
          query: 'azul',
          onServer: [hit('g_azul', gameId: 'g_azul')],
          streamed: true,
        ),
      ],
      verify: (_) => expect(channel.calls, [
        'search(catan)',
        'cancel(catan)',
        'search(azul)',
      ]),
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'names that arrive while answers do leave it searching',
      build: () {
        lateNames = Completer();
        return build(stream: channel, sourceNames: () => lateNames.future);
      },
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        channel.searches.single.answer(
          GameSearchResults(
            local: onServer,
            byDataGateway: {
              'dg_bgg': [hit('926')],
            },
          ),
          localDone: true,
        );
        await settle();
        lateNames.complete({'dg_bgg': 'BoardGameGeek'});
        await settle();
      },
      skip: 2,
      expect: () => [
        isA<GameSearchReady>()
            .having(
              (s) => s.fromSources.single.source.name,
              'name',
              'BoardGameGeek',
            )
            .having((s) => s.searching, 'searching', isTrue)
            .having((s) => s.streamed, 'streamed', isTrue),
      ],
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'a failed socket searches over REST without waiting',
      setUp: () {
        remote.onSearch = (_, _, _) async => GameSearchResults(local: onServer);
        // A lease that has already failed to connect answers at once.
        channel.onListen = (search) =>
            search.fail(const RealtimeUnavailableException('down'));
      },
      build: () => build(stream: channel),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        // Turns of the event queue, which no timer outlasts.
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        GameSearchReady(query: 'catan', onServer: onServer),
      ],
      verify: (_) {
        expect(channel.calls, ['search(catan)']);
        expect(remote.calls, ['search(catan)']);
      },
    );

    blocTest<GameSearchBloc, GameSearchState>(
      "a socket lost after only a DataGateway's answer searches over REST",
      setUp: () =>
          remote.onSearch = (_, _, _) async =>
              GameSearchResults(local: onServer),
      build: () => build(stream: channel),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        // Not shown: it waits for this server's half, which never comes.
        channel.searches.single
          ..answer(
            GameSearchResults(
              byDataGateway: {
                'dg_bgg': [hit('926')],
              },
            ),
          )
          ..fail(const RealtimeUnavailableException('dropped'));
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        GameSearchReady(query: 'catan', onServer: onServer),
      ],
      verify: (_) => expect(remote.calls, ['search(catan)']),
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'a 403 on the stream retries the stream without the DataGateways',
      setUp: () => channel.onListen = (search) {
        if (search.described == 'catan') {
          search.fail(const GamesForbiddenException('403', apiMessage: 'm'));
        }
      },
      build: () =>
          build(stream: channel, grant: grant = DataGatewaySearchGrant()),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        channel.searches.last.answer(
          GameSearchResults(local: onServer),
          localDone: true,
          done: true,
        );
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        GameSearchReady(
          query: 'catan',
          onServer: onServer,
          dataGatewaysRefused: true,
          refusalMessage: 'm',
          streamed: true,
        ),
      ],
      verify: (_) {
        expect(channel.calls, ['search(catan)', 'search(catan -external)']);
        expect(remote.calls, isEmpty);
        // The session remembers it, as it does a refusal over REST.
        expect(grant.mayAsk, isFalse);
      },
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'a 403 retry the socket cannot serve goes over REST',
      setUp: () {
        remote.onSearch = (_, _, _) async => GameSearchResults(local: onServer);
        channel.onListen = (search) => search.fail(
          search.described == 'catan'
              ? const GamesForbiddenException('403', apiMessage: 'm')
              : const RealtimeUnavailableException('down'),
        );
      },
      build: () => build(stream: channel),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        GameSearchReady(
          query: 'catan',
          onServer: onServer,
          dataGatewaysRefused: true,
          refusalMessage: 'm',
        ),
      ],
      verify: (_) {
        expect(channel.calls, ['search(catan)', 'search(catan -external)']);
        expect(remote.calls, ['search(catan -external)']);
      },
    );

    // A stream followed for the superseded search's retry would take the
    // newer search's place as the one the next search stops.
    blocTest<GameSearchBloc, GameSearchState>(
      "a superseded search's retry goes over REST, and the next search stops "
      "the newer search's stream",
      setUp: () {
        superseded = Completer();
        addTearDown(() {
          if (!superseded.isCompleted) {
            superseded.complete(const GameSearchResults());
          }
        });
        // The socket can't serve the first search, so REST does.
        channel.onListen = (search) {
          if (search.described == 'old') {
            search.fail(const RealtimeUnavailableException('down'));
          }
        };
        remote.onSearch = (_, _, includeExternal) => includeExternal
            ? superseded.future
            : Future.value(GameSearchResults(local: [hit('older')]));
      },
      build: () => build(stream: channel),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('old'));
        await settle();
        bloc.add(const GameSearchQueryChanged('new'));
        await settle();
        superseded.completeError(
          const GamesForbiddenException('403', apiMessage: 'm'),
        );
        await settle();
        bloc.add(const GameSearchQueryChanged('next'));
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'old'),
        const GameSearchLoading(query: 'new'),
        const GameSearchLoading(query: 'next'),
      ],
      verify: (_) {
        expect(remote.calls, ['search(old)', 'search(old -external)']);
        expect(channel.calls, [
          'search(old)',
          'search(new)',
          'cancel(new)',
          'search(next -external)',
          // Closing the bloc stops the last.
          'cancel(next -external)',
        ]);
      },
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'a stream failure after answers searches this device',
      build: () => build(
        stream: channel,
        cache: FakeGamesCache([game('g_catan', title: 'Catan')]),
      ),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        final search = channel.searches.single
          ..answer(
            GameSearchResults(local: [hit('streamed')]),
            localDone: true,
          );
        await settle();
        search.fail(unreachable());
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        GameSearchReady(
          query: 'catan',
          onServer: [hit('streamed')],
          searching: true,
          streamed: true,
        ),
        // The device's answer comes whole: not streamed.
        isA<GameSearchReady>()
            .having((s) => s.fromCache, 'fromCache', isTrue)
            .having((s) => s.searching, 'searching', isFalse)
            .having((s) => s.streamed, 'streamed', isFalse)
            .having((s) => s.onServer.map((h) => h.gameId), 'gameIds', [
              'g_catan',
            ]),
      ],
      verify: (_) => expect(remote.calls, isEmpty),
    );

    test('close cancels the running search and closes the channel', () async {
      final bloc = build(stream: channel);
      final states = <GameSearchState>[];
      final heard = bloc.stream.listen(states.add);
      addTearDown(heard.cancel);
      bloc.add(const GameSearchQueryChanged('catan'));
      await settle();
      final search = channel.searches.single
        ..answer(GameSearchResults(local: onServer), localDone: true);
      await settle();

      await bloc.close();
      // Nothing reaches a closed bloc.
      search.answer(
        GameSearchResults(local: [...onServer, hit('late')]),
        localDone: true,
        done: true,
      );
      await settle();

      expect(channel.calls, ['search(catan)', 'cancel(catan)']);
      expect(search.cancelled, isTrue);
      expect(channel.closes, 1);
      expect(states, [
        const GameSearchLoading(query: 'catan'),
        GameSearchReady(
          query: 'catan',
          onServer: onServer,
          searching: true,
          streamed: true,
        ),
      ]);
    });

    test('a channel that fails to close still leaves the bloc closed, and '
        'is logged rather than thrown', () async {
      // The screen's provider doesn't await close, so a throw here would
      // reach the uncaught-error hook and show the user a crash prompt.
      final gone = StreamController<String>.broadcast();
      addTearDown(gone.close);
      final failure = StateError('the lease would not release');
      channel.closeError = failure;
      final logger = _WarnedLogger();
      final bloc = build(stream: channel, gone: gone.stream, logger: logger);

      await bloc.close();

      expect(channel.closes, 1);
      expect(bloc.isClosed, isTrue);
      expect(gone.hasListener, isFalse);
      expect(logger.warned, [same(failure)]);
    });

    test('a REST answer that lands as the bloc closes is not shown', () async {
      final pending = Completer<GameSearchResults>();
      remote.onSearch = (_, _, _) => pending.future;
      final bloc = build();
      final states = <GameSearchState>[];
      final heard = bloc.stream.listen(states.add);
      addTearDown(heard.cancel);
      bloc.add(const GameSearchQueryChanged('catan'));
      await settle();

      final closed = bloc.close();
      pending.complete(GameSearchResults(local: onServer));
      await closed;

      expect(states, [const GameSearchLoading(query: 'catan')]);
    });

    test(
      'a search that reaches the bloc as it closes starts nothing',
      () async {
        final bloc = build(stream: channel);
        final states = <GameSearchState>[];
        final heard = bloc.stream.listen(states.add);
        addTearDown(heard.cancel);
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        channel.searches.single.answer(
          GameSearchResults(local: onServer),
          localDone: true,
          done: true,
        );
        await settle();

        // Added in the same turn as the close, so its handler still runs.
        bloc.add(const GameSearchFilterChanged(_expansions));
        await bloc.close();

        expect(channel.calls, ['search(catan)']);
        expect(states, [
          const GameSearchLoading(query: 'catan'),
          GameSearchReady(query: 'catan', onServer: onServer, streamed: true),
        ]);
      },
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'with no channel, REST answers as one finished answer',
      setUp: () => remote.onSearch = (_, _, _) async => GameSearchResults(
        local: onServer,
        byDataGateway: {
          'dg_bgg': [hit('926')],
        },
      ),
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        isA<GameSearchReady>()
            .having((s) => s.resultCount, 'resultCount', 2)
            .having((s) => s.searching, 'searching', isFalse)
            .having((s) => s.cutShort, 'cutShort', isFalse)
            .having((s) => s.streamed, 'streamed', isFalse),
      ],
      verify: (_) => expect(remote.calls, ['search(catan)']),
    );
  });

  // What a search asks is the user's choice of sources and the session's
  // grant together. The choice is the user's: no retry adds this server to a
  // search that left it out, and no search of this device stands in for one
  // (#634).
  group('#634 sources', () {
    const refused = GamesForbiddenException('403', apiMessage: 'Nope');
    const thisServer = GameSearchSources.serverOnly;
    const dataGateways = GameSearchSources(dataGateways: true);
    const bgg = GameSearchSources(gatewayIds: {'bgg'});
    const serverAndBgg = GameSearchSources(
      thisServer: true,
      gatewayIds: {'bgg'},
    );
    const keepUndated = GameSearchFilter(
      publishYear: GameSearchRange(includeUnknown: true),
    );
    final onServer = [hit('catan')];
    final found = GameSearchResults(local: onServer);
    final fromBgg = GameSearchResults(
      byDataGateway: {
        'bgg': [hit('13')],
      },
    );
    final bggRows = [
      GameSearchSourceHit(
        source: const GameSearchSource(id: 'bgg'),
        hit: hit('13'),
      ),
    ];

    late FakeGameSearchChannel channel;
    late DataGatewaySearchGrant grant;
    late _CountingSearchCache searching;

    setUp(() {
      channel = FakeGameSearchChannel();
      grant = DataGatewaySearchGrant();
    });

    /// Chooses [sources], then types `catan` and waits out its search.
    Future<void> choose(GameSearchBloc bloc, GameSearchSources sources) async {
      bloc
        ..add(GameSearchSourcesChanged(sources))
        ..add(const GameSearchQueryChanged('catan'));
      await settle();
    }

    for (final streamed in [false, true]) {
      group(streamed ? 'over the stream' : 'over REST', () {
        GameSearchBloc make({GameRepository? cache}) => build(
          stream: streamed ? channel : null,
          grant: grant,
          cache: cache,
        );

        /// Has every search end whole, with [results], on this group's
        /// transport. The other transport stays unscripted.
        void answers(GameSearchResults results) {
          if (streamed) {
            channel.onListen = (search) =>
                search.answer(results, localDone: true, done: true);
          } else {
            remote.onSearch = (_, _, _) async => results;
          }
        }

        /// Has every search fail with [error] on this group's transport.
        void fails(Exception error) {
          if (streamed) {
            channel.onListen = (search) => search.fail(error);
          } else {
            remote.onSearch = (_, _, _) async => throw error;
          }
        }

        /// Expects [searches], and no others, to have been asked for, all on
        /// this group's transport.
        void expectAsked(List<String> searches) {
          expect(streamed ? channel.calls : remote.calls, searches);
          if (streamed) expect(remote.calls, isEmpty);
        }

        blocTest<GameSearchBloc, GameSearchState>(
          'no choice searches as today',
          setUp: () => answers(found),
          build: make,
          act: (bloc) async {
            bloc.add(const GameSearchQueryChanged('catan'));
            await settle();
          },
          expect: () => [
            const GameSearchLoading(query: 'catan'),
            GameSearchReady(
              query: 'catan',
              onServer: onServer,
              streamed: streamed,
            ),
          ],
          verify: (_) => expectAsked(['search(catan)']),
        );

        // Leaving the DataGateways out was the user's choice, so no answer
        // says they were refused, whatever the session's grant says.
        for (final refusedBefore in [false, true]) {
          blocTest<GameSearchBloc, GameSearchState>(
            'this server only is not shown as refused'
            '${refusedBefore ? ', by a refused session either' : ''}',
            setUp: () {
              if (refusedBefore) grant.refuse('No');
              answers(found);
            },
            build: make,
            act: (bloc) => choose(bloc, thisServer),
            expect: () => [
              const GameSearchIdle(sources: thisServer),
              const GameSearchLoading(query: 'catan', sources: thisServer),
              GameSearchReady(
                query: 'catan',
                onServer: onServer,
                streamed: streamed,
                sources: thisServer,
              ),
            ],
            verify: (bloc) {
              expectAsked(['search(catan -external)']);
              expect(
                bloc.state,
                isA<GameSearchReady>()
                    .having((s) => s.dataGatewaysRefused, 'refused', isFalse)
                    .having((s) => s.refusalMessage, 'message', isNull),
              );
            },
          );
        }

        blocTest<GameSearchBloc, GameSearchState>(
          'a named DataGateway sends it and leaves this server out',
          setUp: () => answers(fromBgg),
          build: make,
          act: (bloc) => choose(bloc, bgg),
          expect: () => [
            const GameSearchIdle(sources: bgg),
            const GameSearchLoading(query: 'catan', sources: bgg),
            GameSearchReady(
              query: 'catan',
              fromSources: bggRows,
              streamed: streamed,
              sources: bgg,
            ),
          ],
          verify: (_) => expectAsked(['search(catan -local gateways=bgg)']),
        );

        blocTest<GameSearchBloc, GameSearchState>(
          'the DataGateways alone leave this server out',
          setUp: () => answers(fromBgg),
          build: make,
          act: (bloc) => choose(bloc, dataGateways),
          skip: 2,
          expect: () => [
            GameSearchReady(
              query: 'catan',
              fromSources: bggRows,
              streamed: streamed,
              sources: dataGateways,
            ),
          ],
          verify: (_) => expectAsked(['search(catan -local)']),
        );

        // Neither transport is scripted: a request would fail the search.
        blocTest<GameSearchBloc, GameSearchState>(
          'refused session with this server left out sends nothing',
          setUp: () => grant.refuse('No'),
          build: make,
          act: (bloc) => choose(bloc, dataGateways),
          expect: () => [
            const GameSearchIdle(sources: dataGateways),
            // Shown at once: nothing was asked, so nothing loads.
            const GameSearchReady(
              query: 'catan',
              dataGatewaysRefused: true,
              refusalMessage: 'No',
              sources: dataGateways,
            ),
          ],
          verify: (_) {
            expect(remote.calls, isEmpty);
            expect(channel.calls, isEmpty);
          },
        );

        blocTest<GameSearchBloc, GameSearchState>(
          'signed-out session with this server left out sends nothing, and '
          'has no message',
          setUp: () => grant = DataGatewaySearchGrant.signedOut(),
          build: make,
          act: (bloc) => choose(bloc, bgg),
          expect: () => [
            const GameSearchIdle(sources: bgg),
            const GameSearchReady(
              query: 'catan',
              dataGatewaysRefused: true,
              sources: bgg,
            ),
          ],
          verify: (_) {
            expect(remote.calls, isEmpty);
            expect(channel.calls, isEmpty);
          },
        );

        blocTest<GameSearchBloc, GameSearchState>(
          'refused session with this server chosen asks this server only and '
          'is refused',
          setUp: () {
            grant.refuse('No');
            answers(found);
          },
          build: make,
          act: (bloc) => choose(
            bloc,
            const GameSearchSources(thisServer: true, dataGateways: true),
          ),
          skip: 2,
          expect: () => [
            GameSearchReady(
              query: 'catan',
              onServer: onServer,
              dataGatewaysRefused: true,
              refusalMessage: 'No',
              streamed: streamed,
              sources: const GameSearchSources(
                thisServer: true,
                dataGateways: true,
              ),
            ),
          ],
          verify: (_) => expectAsked(['search(catan -external)']),
        );

        // That 403 may be the catalog's, and only a search of this server
        // would tell: the choice left this server out, so nothing is learnt.
        // The DataGateways' names arriving after shows the answer again,
        // still refused in the server's words, though the grant still lets
        // the session ask (#999): an answer read from the grant would show
        // a fourth state, not refused.
        blocTest<GameSearchBloc, GameSearchState>(
          '403 with this server left out keeps grant and catalog',
          setUp: () => fails(refused),
          build: () => make(cache: counting = _CountingForgetCache()),
          act: (bloc) async {
            await choose(bloc, dataGateways);
            bloc.add(
              const GameSearchDataGatewaysLoaded(
                {'bgg': 'BGG'},
                searchable: ['bgg'],
              ),
            );
            await settle();
          },
          expect: () => [
            const GameSearchIdle(sources: dataGateways),
            const GameSearchLoading(query: 'catan', sources: dataGateways),
            const GameSearchReady(
              query: 'catan',
              dataGatewaysRefused: true,
              refusalMessage: 'Nope',
              sources: dataGateways,
            ),
          ],
          verify: (bloc) {
            // One request: no retry.
            expectAsked(['search(catan -local)']);
            expect(grant.mayAsk, isTrue);
            expect(grant.serverMessage, isNull);
            expect(counting.forgotten, 0);
            // The names were taken in, so the answer was shown again.
            expect(bloc.sourceNames, {'bgg': 'BGG'});
            expect(
              bloc.state,
              isA<GameSearchReady>()
                  .having((s) => s.dataGatewaysRefused, 'refused', isTrue)
                  .having((s) => s.refusalMessage, 'message', 'Nope'),
            );
          },
        );

        blocTest<GameSearchBloc, GameSearchState>(
          '403 with this server included retries with this server only',
          setUp: () {
            if (streamed) {
              channel.onListen = (search) =>
                  search.described.contains(' -external')
                  ? search.answer(found, localDone: true, done: true)
                  : search.fail(refused);
            } else {
              remote.onSearch = (_, _, asksDataGateways) async =>
                  asksDataGateways ? throw refused : found;
            }
          },
          build: make,
          act: (bloc) => choose(bloc, serverAndBgg),
          expect: () => [
            const GameSearchIdle(sources: serverAndBgg),
            const GameSearchLoading(query: 'catan', sources: serverAndBgg),
            GameSearchReady(
              query: 'catan',
              onServer: onServer,
              dataGatewaysRefused: true,
              refusalMessage: 'Nope',
              streamed: streamed,
              sources: serverAndBgg,
            ),
          ],
          verify: (_) {
            expectAsked([
              'search(catan gateways=bgg)',
              'search(catan -external)',
            ]);
            expect(grant.mayAsk, isFalse);
          },
        );

        // A search that asked no DataGateway can only be refused the
        // catalog, as before the choice.
        blocTest<GameSearchBloc, GameSearchState>(
          '403 with this server only is the catalog refused',
          setUp: () => fails(refused),
          build: () => make(cache: counting = _CountingForgetCache()),
          act: (bloc) => choose(bloc, thisServer),
          expect: () => [
            const GameSearchIdle(sources: thisServer),
            const GameSearchLoading(query: 'catan', sources: thisServer),
            const GameSearchDenied(query: 'catan', sources: thisServer),
          ],
          verify: (_) {
            expectAsked(['search(catan -external)']);
            expect(counting.forgotten, 1);
            // The DataGateways weren't asked, so they weren't refused.
            expect(grant.mayAsk, isTrue);
          },
        );

        blocTest<GameSearchBloc, GameSearchState>(
          'failure with this server left out shows Failed, not the cache',
          setUp: () => fails(unreachable()),
          build: () => make(cache: searching = _CountingSearchCache()),
          act: (bloc) => choose(bloc, dataGateways),
          expect: () => [
            const GameSearchIdle(sources: dataGateways),
            const GameSearchLoading(query: 'catan', sources: dataGateways),
            const GameSearchFailed(query: 'catan', sources: dataGateways),
          ],
          verify: (_) {
            expectAsked(['search(catan -local)']);
            expect(searching.searched, 0);
          },
        );

        blocTest<GameSearchBloc, GameSearchState>(
          'failure with this server chosen searches this device, as before',
          setUp: () => fails(unreachable()),
          build: () => make(cache: searching = _CountingSearchCache()),
          act: (bloc) => choose(bloc, serverAndBgg),
          skip: 2,
          expect: () => [
            isA<GameSearchReady>()
                .having((s) => s.fromCache, 'fromCache', isTrue)
                .having((s) => s.onServer.single.gameId, 'gameId', 'g_catan')
                .having((s) => s.sources, 'sources', serverAndBgg),
          ],
          verify: (_) => expect(searching.searched, 1),
        );

        blocTest<GameSearchBloc, GameSearchState>(
          'a retry asks the same sources again',
          setUp: () => fails(unreachable()),
          build: make,
          act: (bloc) async {
            await choose(bloc, bgg);
            answers(fromBgg);
            bloc.add(const GameSearchRetryRequested());
            await settle();
          },
          skip: 3,
          expect: () => [
            const GameSearchLoading(query: 'catan', sources: bgg),
            GameSearchReady(
              query: 'catan',
              fromSources: bggRows,
              streamed: streamed,
              sources: bgg,
            ),
          ],
          verify: (_) => expectAsked([
            'search(catan -local gateways=bgg)',
            'search(catan -local gateways=bgg)',
          ]),
        );

        blocTest<GameSearchBloc, GameSearchState>(
          'the same sources again start nothing',
          setUp: () => answers(fromBgg),
          build: make,
          act: (bloc) async {
            await choose(bloc, bgg);
            // Equal, not identical.
            bloc.add(GameSearchSourcesChanged(bgg.copyWith()));
            await settle();
          },
          expect: () => [
            const GameSearchIdle(sources: bgg),
            const GameSearchLoading(query: 'catan', sources: bgg),
            GameSearchReady(
              query: 'catan',
              fromSources: bggRows,
              streamed: streamed,
              sources: bgg,
            ),
          ],
          verify: (_) => expectAsked(['search(catan -local gateways=bgg)']),
        );

        // This server and every DataGateway chosen asks what none chosen
        // does, so the answer shown stands: only the chips change.
        blocTest<GameSearchBloc, GameSearchState>(
          'sources that ask the same keep the answer shown',
          setUp: () => answers(found),
          build: make,
          act: (bloc) async {
            await choose(bloc, const GameSearchSources());
            bloc.add(
              const GameSearchSourcesChanged(
                GameSearchSources(thisServer: true, dataGateways: true),
              ),
            );
            await settle();
          },
          skip: 2,
          expect: () => [
            GameSearchReady(
              query: 'catan',
              onServer: onServer,
              streamed: streamed,
              sources: const GameSearchSources(
                thisServer: true,
                dataGateways: true,
              ),
            ),
          ],
          verify: (_) => expectAsked(['search(catan)']),
        );

        // Ids chosen beside every DataGateway are not sent.
        blocTest<GameSearchBloc, GameSearchState>(
          'naming a DataGateway beside them all keeps the answer shown',
          setUp: () => answers(fromBgg),
          build: make,
          act: (bloc) async {
            await choose(bloc, dataGateways);
            bloc.add(
              const GameSearchSourcesChanged(
                GameSearchSources(dataGateways: true, gatewayIds: {'bgg'}),
              ),
            );
            await settle();
          },
          skip: 3,
          expect: () => [
            GameSearchReady(
              query: 'catan',
              fromSources: bggRows,
              streamed: streamed,
              sources: const GameSearchSources(
                dataGateways: true,
                gatewayIds: {'bgg'},
              ),
            ),
          ],
          verify: (_) => expectAsked(['search(catan -local)']),
        );

        // The filter sheet's Clear all: sent apart, the filter and the
        // sources would each start a search.
        blocTest<GameSearchBloc, GameSearchState>(
          'the filter and the sources changed together search once, for '
          'both',
          setUp: () => answers(found),
          build: make,
          act: (bloc) async {
            await choose(bloc, thisServer);
            bloc.add(
              const GameSearchFilterAndSourcesChanged(
                GameSearchFilter(contentTypes: {ContentType.expansion}),
                GameSearchSources(),
              ),
            );
            await settle();
          },
          verify: (bloc) {
            expectAsked([
              'search(catan -external)',
              'search(catan [expansion])',
            ]);
            expect(
              bloc.state,
              isA<GameSearchReady>()
                  .having(
                    (s) => s.sources,
                    'sources',
                    const GameSearchSources(),
                  )
                  .having(
                    (s) => s.filter,
                    'filter',
                    const GameSearchFilter(
                      contentTypes: {ContentType.expansion},
                    ),
                  ),
            );
          },
        );

        blocTest<GameSearchBloc, GameSearchState>(
          'the filter and the sources changed together to ask the same keep '
          'the answer shown',
          setUp: () => answers(found),
          build: make,
          act: (bloc) async {
            await choose(bloc, const GameSearchSources());
            bloc.add(
              const GameSearchFilterAndSourcesChanged(
                keepUndated,
                GameSearchSources(thisServer: true, dataGateways: true),
              ),
            );
            await settle();
          },
          skip: 2,
          expect: () => [
            GameSearchReady(
              query: 'catan',
              filter: keepUndated,
              onServer: onServer,
              streamed: streamed,
              sources: const GameSearchSources(
                thisServer: true,
                dataGateways: true,
              ),
            ),
          ],
          verify: (_) => expectAsked(['search(catan)']),
        );
      });
    }

    blocTest<GameSearchBloc, GameSearchState>(
      'sources change restarts a running search',
      build: () => build(stream: channel),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        final every = channel.searches.single
          ..answer(GameSearchResults(local: [hit('older')]), localDone: true);
        await settle();
        bloc.add(const GameSearchSourcesChanged(thisServer));
        await settle();
        // The cancelled search's last answer reaches no one.
        every.answer(
          GameSearchResults(local: [hit('older'), hit('late')]),
          localDone: true,
          done: true,
        );
        await settle();
        channel.searches.last.answer(
          GameSearchResults(local: [hit('newer')]),
          localDone: true,
          done: true,
        );
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        GameSearchReady(
          query: 'catan',
          onServer: [hit('older')],
          searching: true,
          streamed: true,
        ),
        const GameSearchLoading(query: 'catan', sources: thisServer),
        GameSearchReady(
          query: 'catan',
          onServer: [hit('newer')],
          streamed: true,
          sources: thisServer,
        ),
      ],
      verify: (_) => expect(channel.calls, [
        'search(catan)',
        'cancel(catan)',
        'search(catan -external)',
      ]),
    );

    // A REST request can't be cancelled: its answer is dropped.
    blocTest<GameSearchBloc, GameSearchState>(
      'sources change drops the REST answer still on its way',
      setUp: () {
        superseded = Completer();
        remote.onSearch = (_, _, asksDataGateways) => asksDataGateways
            ? superseded.future
            : Future.value(GameSearchResults(local: [hit('newer')]));
      },
      build: build,
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
        bloc.add(const GameSearchSourcesChanged(thisServer));
        await settle();
        superseded.complete(GameSearchResults(local: [hit('older')]));
        await settle();
      },
      expect: () => [
        const GameSearchLoading(query: 'catan'),
        const GameSearchLoading(query: 'catan', sources: thisServer),
        GameSearchReady(
          query: 'catan',
          onServer: [hit('newer')],
          sources: thisServer,
        ),
      ],
      verify: (_) =>
          expect(remote.calls, ['search(catan)', 'search(catan -external)']),
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'sources change with no query stays idle with the sources',
      build: build,
      act: (bloc) => bloc.add(const GameSearchSourcesChanged(bgg)),
      expect: () => [const GameSearchIdle(sources: bgg)],
      verify: (_) => expect(remote.calls, isEmpty),
    );

    blocTest<GameSearchBloc, GameSearchState>(
      'clearing the text keeps the sources',
      setUp: () => remote.onSearch = (_, _, _) async => fromBgg,
      build: build,
      act: (bloc) async {
        await choose(bloc, bgg);
        bloc.add(const GameSearchQueryChanged(''));
        await settle();
      },
      skip: 3,
      expect: () => [const GameSearchIdle(sources: bgg)],
    );

    // No one waits for a superseded search. With this server left out there
    // is no retry to tell whose 403 it was, so nothing more is asked and
    // nothing learnt, and a failure has no cache to turn to. A filter change
    // supersedes it here: the handler that started it lives on, so anything
    // it showed would reach the screen.
    for (final (how, error) in <(String, Exception)>[
      ('403', refused),
      ('failure', unreachable()),
    ]) {
      blocTest<GameSearchBloc, GameSearchState>(
        'a superseded $how with this server left out shows and learns '
        'nothing',
        setUp: () {
          superseded = Completer();
          remote.onSearch = (_, filter, _) => filter.contentTypes.isEmpty
              ? superseded.future
              : Future.value(fromBgg);
        },
        build: () {
          counting = _CountingForgetCache();
          return build(grant: grant, cache: counting);
        },
        act: (bloc) async {
          await choose(bloc, dataGateways);
          bloc.add(const GameSearchFilterChanged(_expansions));
          await settle();
          superseded.completeError(error);
          await settle();
          // Shown again, the newer answer is still the one shown.
          bloc.add(const GameSearchDataGatewaysLoaded({'bgg': 'BGG'}));
          await settle();
        },
        skip: 2,
        expect: () => [
          const GameSearchLoading(
            query: 'catan',
            filter: _expansions,
            sources: dataGateways,
          ),
          GameSearchReady(
            query: 'catan',
            fromSources: bggRows,
            filter: _expansions,
            sources: dataGateways,
          ),
          GameSearchReady(
            query: 'catan',
            fromSources: [
              GameSearchSourceHit(
                source: const GameSearchSource(id: 'bgg', name: 'BGG'),
                hit: hit('13'),
              ),
            ],
            filter: _expansions,
            sources: dataGateways,
          ),
        ],
        verify: (_) {
          expect(remote.calls, [
            'search(catan -local)',
            'search(catan [expansion] -local)',
          ]);
          expect(grant.mayAsk, isTrue);
          expect(counting.forgotten, 0);
        },
      );
    }

    blocTest<GameSearchBloc, GameSearchState>(
      'a socket that cannot serve a search that left this server out hands '
      'it to REST with the same sources',
      setUp: () {
        remote.onSearch = (_, _, _) async => fromBgg;
        channel.onListen = (search) =>
            search.fail(const RealtimeUnavailableException('down'));
      },
      build: () => build(stream: channel),
      act: (bloc) => choose(bloc, bgg),
      skip: 2,
      expect: () => [
        GameSearchReady(query: 'catan', fromSources: bggRows, sources: bgg),
      ],
      verify: (_) {
        expect(channel.calls, ['search(catan -local gateways=bgg)']);
        expect(remote.calls, ['search(catan -local gateways=bgg)']);
      },
    );

    // Its search never asked them, so none failed to answer it and no
    // filter skipped one, whatever the answer holds.
    blocTest<GameSearchBloc, GameSearchState>(
      'a refused answer says nothing of DataGateways it never asked',
      setUp: () {
        grant.refuse('No');
        remote.onSearch = (_, _, _) async => GameSearchResults(
          local: onServer,
          failedDataGateways: const {'dg_broken'},
          rateLimitedDataGateways: const {'dg_steam'},
          unavailableDataGateways: const {'dg_down'},
          unfilterableDataGateways: const {'dg_bgg'},
        );
      },
      build: () => build(grant: grant),
      act: (bloc) async {
        bloc.add(const GameSearchQueryChanged('catan'));
        await settle();
      },
      skip: 1,
      expect: () => [
        GameSearchReady(
          query: 'catan',
          onServer: onServer,
          dataGatewaysRefused: true,
          refusalMessage: 'No',
        ),
      ],
    );

    group('a filter change that narrows nothing new keeps the sources', () {
      blocTest<GameSearchBloc, GameSearchState>(
        'with nothing typed',
        build: build,
        act: (bloc) => bloc
          ..add(const GameSearchSourcesChanged(bgg))
          ..add(const GameSearchFilterChanged(keepUndated)),
        expect: () => [
          const GameSearchIdle(sources: bgg),
          const GameSearchIdle(filter: keepUndated, sources: bgg),
        ],
      );

      blocTest<GameSearchBloc, GameSearchState>(
        'while the search is out',
        setUp: () {
          superseded = Completer();
          addTearDown(() => superseded.complete(const GameSearchResults()));
          remote.onSearch = (_, _, _) => superseded.future;
        },
        build: build,
        act: (bloc) async {
          await choose(bloc, bgg);
          bloc.add(const GameSearchFilterChanged(keepUndated));
          await settle();
        },
        skip: 2,
        expect: () => [
          const GameSearchLoading(
            query: 'catan',
            filter: keepUndated,
            sources: bgg,
          ),
        ],
      );

      blocTest<GameSearchBloc, GameSearchState>(
        'on an answer',
        setUp: () => remote.onSearch = (_, _, _) async => fromBgg,
        build: build,
        act: (bloc) async {
          await choose(bloc, bgg);
          bloc.add(const GameSearchFilterChanged(keepUndated));
          await settle();
        },
        skip: 3,
        expect: () => [
          GameSearchReady(
            query: 'catan',
            fromSources: bggRows,
            filter: keepUndated,
            sources: bgg,
          ),
        ],
      );

      blocTest<GameSearchBloc, GameSearchState>(
        'on a failure',
        setUp: () => remote.onSearch = (_, _, _) async => throw unreachable(),
        build: build,
        act: (bloc) async {
          await choose(bloc, bgg);
          bloc.add(const GameSearchFilterChanged(keepUndated));
          await settle();
        },
        skip: 3,
        expect: () => [
          const GameSearchFailed(
            query: 'catan',
            filter: keepUndated,
            sources: bgg,
          ),
        ],
      );

      blocTest<GameSearchBloc, GameSearchState>(
        'on a refused catalog',
        setUp: () => remote.onSearch = (_, _, _) async => throw refused,
        build: build,
        act: (bloc) async {
          await choose(bloc, thisServer);
          bloc.add(const GameSearchFilterChanged(keepUndated));
          await settle();
        },
        skip: 3,
        expect: () => [
          const GameSearchDenied(
            query: 'catan',
            filter: keepUndated,
            sources: thisServer,
          ),
        ],
      );
    });

    group('searchable sources', () {
      test('arrive in directory order with names', () async {
        final bloc = build(
          dataGateways: () async => (
            names: {'a': 'A', 'b': 'B', 'c': 'C'},
            searchable: ['b', 'a'],
          ),
        );
        addTearDown(bloc.close);

        expect(bloc.searchableSources, isEmpty, reason: 'not read yet');
        await settle();

        expect(bloc.searchableSources, const [
          GameSearchSource(id: 'b', name: 'B'),
          GameSearchSource(id: 'a', name: 'A'),
        ]);
        expect(bloc.sourceNames, {'a': 'A', 'b': 'B', 'c': 'C'});
      });

      test('are none where the DataGateways cannot be read', () async {
        final unread = build();
        addTearDown(unread.close);
        final refusedRead = build(
          dataGateways: () async => throw StateError('403'),
        );
        addTearDown(refusedRead.close);
        await settle();

        expect(unread.searchableSources, isEmpty);
        expect(refusedRead.searchableSources, isEmpty);
      });
    });
  });
}
