import 'dart:async';

import 'package:app_shell/app_shell.dart';
import 'package:bge_test_support/access.dart';
import 'package:bge_test_support/domain.dart';
import 'package:bge_test_support/session.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_catalog/game_catalog.dart';
import 'package:game_collection/game_collection.dart';
import 'package:game_filters/game_filters.dart';
import 'package:go_router/go_router.dart';
import 'package:hydrated_bloc/hydrated_bloc.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

import '../support/active_server_fakes.dart';
import '../support/fake_platform_bootstrap.dart';
import '../support/navigation.dart';
import '../support/no_later_recoveries.dart';

class _MockAppBootstrapCubit extends MockCubit<AppBootstrapState>
    with NoLaterRecoveries
    implements AppBootstrapCubit {}

class _MockStorage extends Mock implements Storage {}

class _MockSyncOperationSender extends Mock implements SyncOperationSender {}

/// A sender whose every send is delivered.
_MockSyncOperationSender _deliveringSender() {
  final sender = _MockSyncOperationSender();
  when(() => sender.deliver(any(), any()))
      .thenAnswer((_) async => const SyncDelivered());
  return sender;
}

/// A stream source whose channels answer every search with a finished,
/// empty answer, and remember the queries they were asked.
class _StreamSource implements GameSearchStreamSource {
  final List<String> queries = [];

  @override
  GameSearchChannel open() => _Channel(queries);
}

class _Channel implements GameSearchChannel {
  _Channel(this.queries);

  final List<String> queries;

  @override
  Stream<GameSearchProgress> search(
    String query, {
    int limit = GamesRemoteDataSource.searchPageSize,
    int offset = 0,
    GameSearchFilter filter = const GameSearchFilter(),
    GameSearchSources sources = const GameSearchSources(),
  }) {
    queries.add(query);
    return Stream.value(
      const GameSearchProgress(
        results: GameSearchResults(),
        localDone: true,
        done: true,
      ),
    );
  }

  @override
  Future<void> close() async {}
}

/// Remembers the layout in memory, as the user-session store does on disk.
class _MemoryLayouts implements ListLayoutRepository {
  final stored = <ListLayoutScreen, ListLayout>{};

  @override
  Future<ListLayout?> read(ListLayoutScreen screen) async => stored[screen];

  @override
  Future<void> write(ListLayoutScreen screen, ListLayout layout) async =>
      stored[screen] = layout;
}

class _MockGameCollectionRepository extends Mock
    implements GameCollectionRepository {}

final _catan = Game(
  id: 'g_catan',
  title: 'Catan',
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

/// Catan's platform.
final _tabletop = PlatformGame(
  id: 'pg_1',
  gameId: 'g_catan',
  platformId: 'plat_tabletop',
  platformName: 'Tabletop',
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

/// A second platform, for a Catan on two.
final _steam = PlatformGame(
  id: 'pg_2',
  gameId: 'g_catan',
  platformId: 'plat_steam',
  platformName: 'Steam',
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

/// The user's copy [id] of Catan on Tabletop, in [medium], with the server
/// having had it unless [isDirty].
GameCollection _copy(
  String id,
  GameMedium medium, {
  bool isDirty = false,
}) => GameCollection(
  id: id,
  userId: 'u1',
  platformGameId: 'pg_1',
  medium: medium,
  isDirty: isDirty,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

/// A collection repository whose adds succeed. What the user owns of a game
/// is what [owned] reports, and nothing without it: an add lands on
/// [owned], as a write to the cache reaches its watches.
///
/// A watch of a game's entries is told apart by the platform games it
/// names, never by when it comes, so a detail page that watches again can't
/// be handed the picker's stream. The detail watches every platform game of
/// its game, and an open picker (#960) the one platform its copies are on.
/// With [pickerUpdates], a watch of [_tabletop] alone is the picker's, and
/// the test shows the game on more platforms, so the detail's watch names
/// more. Every other watch shares [owned], as the cache's watches share its
/// table: one that comes later hears what [owned] says from then on.
_MockGameCollectionRepository _collection({
  StreamController<List<GameCollection>>? owned,
  StreamController<List<GameCollection>>? pickerUpdates,
}) {
  final repository = _MockGameCollectionRepository();
  when(repository.watchCollectionListItems)
      .thenAnswer((_) => Stream.value(const []));
  final shared = owned?.stream.asBroadcastStream();
  when(() => repository.watchEntriesForPlatformGames(any())).thenAnswer((
    invocation,
  ) {
    final platformGameIds =
        invocation.positionalArguments.single as Set<String>;
    final byPicker =
        pickerUpdates != null &&
        platformGameIds.length == 1 &&
        platformGameIds.single == _tabletop.id;
    if (byPicker) return pickerUpdates.stream;
    return shared ?? Stream.value(const []);
  });
  when(() => repository.watchCopies(any()))
      .thenAnswer((_) => Stream.value(const []));
  when(() => repository.watchCollectionListItem(any())).thenAnswer(
    (invocation) => Stream.value(
      GameCollectionListItem(
        entry: _copy(
          invocation.positionalArguments.single as String,
          GameMedium.physical,
        ),
        gameId: 'g_catan',
        title: 'Catan',
        platformName: 'Tabletop',
      ),
    ),
  );
  when(
    () => repository.addToCollection(
      platformGameId: any(named: 'platformGameId'),
      medium: any(named: 'medium'),
      quantity: any(named: 'quantity'),
      rating: any(named: 'rating'),
      comment: any(named: 'comment'),
    ),
  ).thenAnswer((invocation) async {
    final medium = invocation.namedArguments[#medium] as GameMedium;
    final entry = _copy('gc_1', medium);
    owned?.add([entry]);
    return (
      entry: entry,
      queued: [
        (
          syncQueueId: 'sq_1',
          operation: AddToCollectionOperation(
            localId: 'gc_1',
            platformGameId: 'pg_1',
            medium: medium.toWire(),
          ),
        ),
      ],
    );
  });
  return repository;
}

/// One game in the catalog, found by every search with one DataGateway
/// result, which imports as `g_seafarers`, with any of [expansions] chosen
/// for it.
class _GamesRemote implements GamesRemoteDataSource {
  /// Games whose detail answers 404, as one deleted since the list loaded.
  final Set<String> gone = {};

  /// When set, every detail waits for it, as on a slow server.
  Completer<GameWithPlatformGames>? held;

  /// The ids every detail read asked for.
  final List<String> fetched = [];

  /// The order each list read asked for.
  final List<GameSort> sorts = [];

  /// Where every poll says the import's requested game stands.
  ImportJobStatus importStatus = ImportJobStatus.completed;

  /// Whether each search asked the DataGateways, in the order they were asked.
  final List<bool> searches = [];

  /// The platforms every detail read gives Catan.
  List<PlatformGame> platformGames = [_tabletop];

  @override
  Future<PaginatedResult<Game>> fetchPage({
    int page = 1,
    int limit = GamesRemoteDataSource.maxPageSize,
    GameSort sort = GameSort.title,
  }) async {
    sorts.add(sort);
    return PaginatedResult(
      items: [_catan],
      meta: const PaginationMeta(
        page: 1,
        limit: 50,
        total: 1,
        totalPages: 1,
        hasMore: false,
      ),
    );
  }

  @override
  Future<List<GameSummary>> fetchRandom({
    int size = GamesRemoteDataSource.defaultSampleSize,
  }) async => const [];

  @override
  Future<GameWithPlatformGames> fetchGame(String id) async {
    fetched.add(id);
    final held = this.held;
    if (held != null) return held.future;
    if (gone.contains(id)) throw const GameNotFoundException('404');
    return (game: _catan, platformGames: platformGames);
  }

  @override
  Future<GameSearchResults> search(
    String query, {
    int limit = GamesRemoteDataSource.searchPageSize,
    int offset = 0,
    GameSearchFilter filter = const GameSearchFilter(),
    GameSearchSources sources = const GameSearchSources(),
  }) async {
    searches.add(sources.includesDataGateways);
    return _found;
  }

  static const _found = GameSearchResults(
    local: [
      GameSearchHit(
        externalId: 'g_catan',
        gameId: 'g_catan',
        title: 'Catan',
        contentType: ContentType.baseGame,
      ),
    ],
    byDataGateway: {
      'dg_bgg': [
        GameSearchHit(
          externalId: '926',
          title: 'Catan: Seafarers',
          contentType: ContentType.expansion,
        ),
      ],
    },
  );

  /// The targets every expansions read asked for.
  final List<GameExpansionsTarget> expansionTargets = [];

  /// What every expansions read answers: none, unless a test sets some.
  GameSearchResults expansions = const GameSearchResults();

  @override
  Future<GameSearchResults> fetchExpansions(GameExpansionsTarget target) async {
    expansionTargets.add(target);
    return expansions;
  }

  /// The expansions every import was started with, in order.
  final List<List<String>> importedExpansions = [];

  /// How many times the import was polled.
  int polls = 0;

  @override
  Future<GameImportReceipt> startImport({
    required String gatewayId,
    required String externalId,
    required String correlationId,
    List<String> expansionExternalIds = const [],
  }) async {
    importedExpansions.add(expansionExternalIds);
    return GameImportReceipt(
      batchId: '0b7c2f9e-3a41-4c8e-9d2a-5f6b7c8d9e0f',
      baseJobId: 'job_base',
      correlationId: correlationId,
    );
  }

  /// How many times the list of the caller's imports was asked for.
  int listPolls = 0;

  @override
  Future<ImportBatch> fetchImport(String batchId) async {
    polls++;
    return _batch(batchId);
  }

  /// The one batch every import here starts, as [fetchImport] has it.
  @override
  Future<List<ImportBatch>> fetchImports({
    int limit = GamesRemoteDataSource.importsPageSize,
  }) async {
    listPolls++;
    return [_batch('0b7c2f9e-3a41-4c8e-9d2a-5f6b7c8d9e0f')];
  }

  /// The requested game's job at [importStatus], then one job for each
  /// expansion chosen with it, which ends as the requested game does.
  ImportBatch _batch(String batchId) {
    final completed = importStatus == ImportJobStatus.completed;
    return ImportBatch(
      batchId: batchId,
      correlationId: '5a1e4b3c-2d6f-4a8b-9c0d-1e2f3a4b5c6d',
      status: ImportBatchStatus.running,
      jobs: [
        ImportJob(
          jobId: 'job_base',
          status: importStatus,
          origin: ImportJobOrigin.requested,
          externalId: '926',
          gameId: completed ? 'g_seafarers' : null,
        ),
        for (final externalId
            in importedExpansions.lastOrNull ?? const <String>[])
          ImportJob(
            jobId: 'job_$externalId',
            status: importStatus,
            origin: ImportJobOrigin.chosenExpansion,
            parentJobId: 'job_base',
            externalId: externalId,
            gameId: completed ? 'g_$externalId' : null,
          ),
      ],
    );
  }
}

/// Seafarers' one expansion at its DataGateway, which the server doesn't
/// hold.
const _seafarersExpansions = GameSearchResults(
  byDataGateway: {
    'dg_bgg': [
      GameSearchHit(
        externalId: '927',
        title: 'Seafarers Scenario Pack',
        contentType: ContentType.expansion,
      ),
    ],
  },
);

/// Lists one DataGateway, named.
class _DataGatewayRemote implements DataGatewayRemoteDataSource {
  /// How many pages of the list were asked for.
  int reads = 0;

  /// Thrown by every list read, when set.
  Exception? error;

  @override
  Future<PaginatedResult<DataGateway>> fetchPage({
    int page = 1,
    int limit = DataGatewayRemoteDataSource.maxPageSize,
  }) async {
    reads++;
    if (error case final error?) throw error;
    return _oneDataGateway;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

const _oneDataGateway = PaginatedResult<DataGateway>(
  items: [
    DataGateway(
      id: 'dg_bgg',
      name: 'BoardGameGeek',
      connectionUrl: 'bgg.internal',
      connectionPort: 50051,
      enabled: true,
      authType: DataGatewayAuthType.none,
      capabilities: [DataGatewayCapabilities.search],
    ),
  ],
  meta: PaginationMeta(
    page: 1,
    limit: 100,
    total: 1,
    totalPages: 1,
    hasMore: false,
  ),
);

/// The answer of a caller who may read DataGateways.
final CallerAccess _mayRead = FakeCallerAccessRepository.dataGateway(
  read: AccessExtent.all,
);

/// The answer of a caller who may read DataGateways and import games:
/// `create` on `Game` (#713).
const CallerAccess _mayImport = CallerAccess.known({
  ResourceType.dataGateway: ResourceAccess(
    create: AccessExtent.none,
    read: AccessExtent.all,
    update: AccessExtent.none,
    delete: AccessExtent.none,
    manage: AccessExtent.none,
  ),
  ResourceType.game: ResourceAccess(
    create: AccessExtent.all,
    read: AccessExtent.all,
    update: AccessExtent.none,
    delete: AccessExtent.none,
    manage: AccessExtent.none,
  ),
});

/// The Games destination (#414) and the screens behind it (#42).
void main() {
  late _MockAppBootstrapCubit cubit;
  late _DataGatewayRemote dataGateways;
  late FakeCallerAccessRepository access;
  late _GamesRemote games;

  setUpAll(() {
    registerFallbackValue(GameMedium.physical);
    registerFallbackValue(<String>{});
    registerFallbackValue(
      const AddToCollectionOperation(
        localId: 'gc_fallback',
        platformGameId: 'pg_fallback',
        medium: 'Physical',
      ),
    );
  });

  setUp(() {
    cubit = _MockAppBootstrapCubit();
    final storage = _MockStorage();
    when(() => storage.read(any())).thenReturn(null);
    when(() => storage.write(any(), any<dynamic>())).thenAnswer((_) async {});
    when(() => storage.delete(any())).thenAnswer((_) async {});
    HydratedBloc.storage = storage;

    dataGateways = _DataGatewayRemote();
    games = _GamesRemote();
    access = FakeCallerAccessRepository();
  });

  /// The active server [pumpHome] builds, with [collection] as its user
  /// session's collection repository.
  FakeActiveServerScope activeServer({
    bool withGames = true,
    ListLayoutRepository? layouts,
    GameCollectionRepository? collection,
    GameCollectionHydrationStatus? collectionHydration,
    SyncOperationSender? sender,
    bool withGrant = true,
    GameSearchStreamSource? streamSource,
    SessionLease? lease,
  }) => FakeActiveServerScope(
    buildActiveServer(
      FakeAuthRepository(initialSession: testAuthResponse()),
      gamesRemoteDataSource: withGames ? games : null,
      listLayoutRepository: layouts,
      dataGatewayRemoteDataSource: dataGateways,
      callerAccess: access,
      gameCollectionRepository: collection,
      gameCollectionHydrationStatus: collectionHydration,
      syncOperationSender: sender,
      // A signed-in session registers its grant; a signed-out one has none.
      dataGatewaySearchGrant: withGrant ? DataGatewaySearchGrant() : null,
      gameSearchStreamSource: streamSource,
      sessionLease: lease,
    ),
  );

  Future<void> pumpHome(
    WidgetTester tester, {
    bool withGames = true,
    ListLayoutRepository? layouts,
    GameCollectionRepository? collection,
    GameCollectionHydrationStatus? collectionHydration,
    SyncOperationSender? sender,
    bool withGrant = true,
    GameSearchStreamSource? streamSource,
    SessionLease? lease,
  }) async {
    when(() => cubit.activeServerScope).thenReturn(
      activeServer(
        withGames: withGames,
        layouts: layouts,
        collection: collection,
        collectionHydration: collectionHydration,
        sender: sender,
        withGrant: withGrant,
        streamSource: streamSource,
        lease: lease,
      ),
    );
    whenListen(
      cubit,
      const Stream<AppBootstrapState>.empty(),
      initialState: const AppBootstrapReady(),
    );
    await tester.pumpWidget(BgeApp(bootstrapCubit: cubit));
    await tester.pumpAndSettle();
  }

  Future<void> openGames(WidgetTester tester) =>
      goToDestination(tester, 'games');

  Future<void> searchFor(WidgetTester tester, String text) async {
    await tester.tap(find.byKey(GameBrowseScreen.searchKey));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(GameSearchScreen.fieldKey), text);
    await tester.pump(GameSearchBloc.defaultDebounce);
    await tester.pumpAndSettle();
  }

  testWidgets('the entry opens the catalog, and a row opens its game', (
    tester,
  ) async {
    await pumpHome(tester);
    // Home's "Recently added" row has read already.
    games.sorts.clear();
    await openGames(tester);

    expect(find.byType(GameBrowseScreen), findsOneWidget);
    // The destination lists by title, whatever was chosen the last time.
    expect(games.sorts, [GameSort.title]);

    await tester.tap(find.byKey(GameBrowseScreen.rowKey('g_catan')));
    await tester.pumpAndSettle();

    expect(find.byType(GameDetailScreen), findsOneWidget);
  });

  testWidgets('Games thumbnails open the quick look, and the choice survives '
      'leaving and coming back', (tester) async {
    final layouts = _MemoryLayouts();
    await pumpHome(tester, layouts: layouts);
    await openGames(tester);
    expect(find.byKey(GameBrowseScreen.rowKey('g_catan')), findsOneWidget);

    await tester.tap(find.byTooltip('Thumbnails'));
    await tester.pumpAndSettle();
    expect(layouts.stored[ListLayoutScreen.games], ListLayout.thumbnails);

    // A pop-up over the list, not a page.
    await tester.tap(find.byKey(GameBrowseScreen.tileKey('g_catan')));
    await tester.pumpAndSettle();
    expect(find.byType(GameQuickLook), findsOneWidget);
    expect(find.byType(GameDetailScreen), findsNothing);
    expect(find.byType(GameBrowseScreen), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(GameQuickLook), findsNothing);

    (tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
            as GoRouter)
        .go(AppRoutes.home);
    await tester.pumpAndSettle();
    expect(find.byType(GameBrowseScreen), findsNothing);
    await openGames(tester);

    expect(find.byKey(GameBrowseScreen.tileKey('g_catan')), findsOneWidget);
    expect(find.byKey(GameBrowseScreen.rowKey('g_catan')), findsNothing);
  });

  testWidgets('a thumbnail whose game is found gone leaves the grid, and '
      'the quick look title still opens the game', (tester) async {
    games.gone.add('g_catan');
    await pumpHome(
      tester,
      layouts: _MemoryLayouts()
        ..stored[ListLayoutScreen.games] = ListLayout.thumbnails,
    );
    await openGames(tester);
    final tile = find.byKey(GameBrowseScreen.tileKey('g_catan'));
    expect(tile, findsOneWidget);

    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.byKey(GameQuickLook.unavailableKey), findsOneWidget);
    // The tile the pop-up opened from has unmounted.
    expect(tile, findsNothing);

    await tester.tap(find.byKey(GameQuickLook.titleLinkKey));
    await tester.pumpAndSettle();

    expect(find.byType(GameDetailScreen), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    expect(find.byType(GameBrowseScreen), findsOneWidget);
    expect(find.byType(GameQuickLook, skipOffstage: false), findsNothing);
  });

  testWidgets('the quick look title from a Games thumbnail opens the game '
      'over the quick look, and back lands on Games without it, on the tile', (
    tester,
  ) async {
    await pumpHome(
      tester,
      layouts: _MemoryLayouts()
        ..stored[ListLayoutScreen.games] = ListLayout.thumbnails,
    );
    await openGames(tester);
    final tile = find.byKey(GameBrowseScreen.tileKey('g_catan'));
    final tileFocus = tester
        .widget<InkWell>(
          find.descendant(of: tile, matching: find.byType(InkWell)),
        )
        .focusNode!;

    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.byType(GameQuickLook), findsOneWidget);

    await tester.tap(find.byKey(GameQuickLook.titleLinkKey));
    await tester.pumpAndSettle();
    expect(find.byType(GameDetailScreen), findsOneWidget);
    // Gone once the page has arrived, not just hidden under it.
    expect(find.byType(GameQuickLook, skipOffstage: false), findsNothing);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    expect(find.byType(GameDetailScreen), findsNothing);
    expect(find.byType(GameBrowseScreen), findsOneWidget);
    expect(find.byType(GameQuickLook, skipOffstage: false), findsNothing);
    expect(tile, findsOneWidget);
    // The tap gave the tile focus, so that it comes back there.
    expect(FocusManager.instance.primaryFocus, same(tileFocus));
  });

  testWidgets('a location that names a sort opens the catalog in it', (
    tester,
  ) async {
    await pumpHome(tester);
    // Home's "Recently added" row has read already.
    games.sorts.clear();

    final router =
        tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
            as GoRouter;
    unawaited(router.push(AppRoutes.gamesSorted(GameSort.newest)));
    await tester.pumpAndSettle();

    expect(find.byType(GameBrowseScreen), findsOneWidget);
    expect(games.sorts, [GameSort.newest]);
  });

  testWidgets('going to another sort of the catalog reads it in that sort', (
    tester,
  ) async {
    await pumpHome(tester);
    final router =
        tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
              as GoRouter
          ..go(AppRoutes.games);
    await tester.pumpAndSettle();
    games.sorts.clear();

    // As an edited address bar does: the path is the same, so go_router keeps
    // the page and builds the screen again in place.
    router.go(AppRoutes.gamesSorted(GameSort.newest));
    await tester.pumpAndSettle();
    expect(games.sorts, [GameSort.newest]);

    router.go(AppRoutes.games);
    await tester.pumpAndSettle();
    expect(games.sorts, [GameSort.newest, GameSort.title]);
  });

  testWidgets('a game found gone is gone from the list the user returns to', (
    tester,
  ) async {
    games.gone.add('g_catan');
    await pumpHome(tester);
    await openGames(tester);

    await tester.tap(find.byKey(GameBrowseScreen.rowKey('g_catan')));
    await tester.pumpAndSettle();
    expect(find.byKey(GameDetailScreen.unavailableKey), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    expect(find.byType(GameBrowseScreen), findsOneWidget);
    expect(find.byKey(GameBrowseScreen.rowKey('g_catan')), findsNothing);
  });

  testWidgets("a game a search's quick look finds gone is gone from the "
      'search and the list beneath it, too', (tester) async {
    games.gone.add('g_catan');
    await pumpHome(tester);
    await openGames(tester);
    await searchFor(tester, 'catan');

    await tester.tap(find.byKey(GameSearchScreen.serverRowKey('g_catan')));
    await tester.pumpAndSettle();
    expect(find.byKey(GameQuickLook.unavailableKey), findsOneWidget);
    // Taken down from the search beneath the quick look.
    expect(find.byKey(GameSearchScreen.serverRowKey('g_catan')), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(GameQuickLook), findsNothing);
    expect(find.byKey(GameSearchScreen.serverRowKey('g_catan')), findsNothing);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(GameBrowseScreen), findsOneWidget);
    expect(find.byKey(GameBrowseScreen.rowKey('g_catan')), findsNothing);
  });

  testWidgets('a game found gone after a sign-out is not taken off the next '
      "user's list", (tester) async {
    final repo = FakeAuthRepository(initialSession: testAuthResponse());
    final app = AppBootstrapCubit(
      platformBootstrap: FakePlatformBootstrap(
        activeServerScope: FakeActiveServerScope(
          buildActiveServer(
            repo,
            gamesRemoteDataSource: games,
            dataGatewayRemoteDataSource: dataGateways,
            callerAccess: access,
          ),
        ),
      ),
      hydratedStorageInitializer: (_) async {},
    );
    addTearDown(app.close);
    await tester.pumpWidget(BgeApp(bootstrapCubit: app));
    await app.initialize();
    await tester.pumpAndSettle();
    await openGames(tester);

    // Catan is opened on a slow server, and the session ends before it
    // answers.
    final held = games.held = Completer();
    await tester.tap(find.byKey(GameBrowseScreen.rowKey('g_catan')));
    // The spinner never settles, so pump past the push transition instead.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byKey(GameDetailScreen.loadingKey), findsOneWidget);
    repo.emitAuthState(const AuthStateUnauthenticated());
    await tester.pumpAndSettle();
    expect(find.byType(GameDetailScreen), findsNothing);

    // The next user opens the catalog, and then the old read answers.
    final first = testAuthResponse();
    repo.emitAuthState(
      AuthStateAuthenticated(
        session: first.copyWith(
          token: 'tok-u2',
          user: first.user.copyWith(id: 'u2', email: 'u2@example.com'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    games.held = null;
    await openGames(tester);
    held.completeError(const GamesForbiddenException('403'));
    await tester.pumpAndSettle();

    // Refused to the user who asked, not to this one.
    expect(find.byKey(GameBrowseScreen.rowKey('g_catan')), findsOneWidget);
  });

  testWidgets('a quick look that answers 403 after its session ended leaves '
      'the shelf alone (#734)', (tester) async {
    final lease = FakeSessionLease();
    await pumpHome(
      tester,
      lease: lease,
      layouts: _MemoryLayouts()
        ..stored[ListLayoutScreen.games] = ListLayout.thumbnails,
    );
    await openGames(tester);

    final held = games.held = Completer();
    await tester.tap(find.byKey(GameBrowseScreen.tileKey('g_catan')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byType(GameQuickLook), findsOneWidget);

    // The session ends while the quick look is still open, and the read
    // answers in the same turn.
    lease.isLive = false;
    held.completeError(const GamesForbiddenException('403'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.byType(GameQuickLook), findsNothing);
    // The shelf is in thumbnails, so its entry is the tile.
    expect(find.byKey(GameBrowseScreen.tileKey('g_catan')), findsOneWidget);
  });

  testWidgets("a search's quick look that answers 403 after its session ended "
      'leaves the list alone (#734)', (tester) async {
    final lease = FakeSessionLease();
    await pumpHome(tester, lease: lease);
    await openGames(tester);
    await searchFor(tester, 'catan');

    final held = games.held = Completer();
    await tester.tap(find.byKey(GameSearchScreen.serverRowKey('g_catan')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byType(GameQuickLook), findsOneWidget);

    lease.isLive = false;
    held.completeError(const GamesForbiddenException('403'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    expect(find.byType(GameBrowseScreen), findsOneWidget);
    expect(find.byKey(GameBrowseScreen.rowKey('g_catan')), findsOneWidget);
  });

  testWidgets('a detail page that answers 403 after its session ended leaves '
      'the list alone (#734)', (tester) async {
    final lease = FakeSessionLease();
    await pumpHome(tester, lease: lease);
    await openGames(tester);

    final held = games.held = Completer();
    await tester.tap(find.byKey(GameBrowseScreen.rowKey('g_catan')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byKey(GameDetailScreen.loadingKey), findsOneWidget);

    lease.isLive = false;
    held.completeError(const GamesForbiddenException('403'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    expect(find.byType(GameBrowseScreen), findsOneWidget);
    expect(find.byKey(GameBrowseScreen.rowKey('g_catan')), findsOneWidget);
  });

  testWidgets('a gone report from a live session still takes the game down '
      '(#734)', (tester) async {
    games.gone.add('g_catan');
    await pumpHome(tester, lease: FakeSessionLease());
    await openGames(tester);
    await searchFor(tester, 'catan');

    await tester.tap(find.byKey(GameSearchScreen.serverRowKey('g_catan')));
    await tester.pumpAndSettle();
    expect(find.byKey(GameQuickLook.unavailableKey), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    expect(find.byKey(GameBrowseScreen.rowKey('g_catan')), findsNothing);
  });

  testWidgets('a 404 after its session ended leaves the shelf alone too '
      '(#734)', (tester) async {
    final lease = FakeSessionLease();
    await pumpHome(tester, lease: lease);
    await openGames(tester);

    final held = games.held = Completer();
    await tester.tap(find.byKey(GameBrowseScreen.rowKey('g_catan')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byKey(GameDetailScreen.loadingKey), findsOneWidget);

    lease.isLive = false;
    held.completeError(const GameNotFoundException('404'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    expect(find.byKey(GameBrowseScreen.rowKey('g_catan')), findsOneWidget);
  });

  testWidgets('no games remote is no destination', (tester) async {
    await pumpHome(tester, withGames: false);
    expect(find.byKey(NavigationShell.destinationKey('games')), findsNothing);
    await openMenu(tester);

    expect(find.byKey(MenuDrawer.entryKey('games')), findsNothing);
  });

  testWidgets('search names a DataGateway for a user who may read them', (
    tester,
  ) async {
    access.current = _mayRead;
    await pumpHome(tester);
    await openGames(tester);
    await searchFor(tester, 'catan');

    expect(find.textContaining('BoardGameGeek'), findsOneWidget);
  });

  Future<void> openFilters(WidgetTester tester) async {
    await tester.tap(find.byKey(GameFilterKeys.button));
    await tester.pumpAndSettle();
  }

  testWidgets('a user who may read DataGateways gets named sources in the '
      'sheet (#634)', (tester) async {
    access.current = _mayRead;
    await pumpHome(tester);
    await openGames(tester);
    await tester.tap(find.byKey(GameBrowseScreen.searchKey));
    await tester.pumpAndSettle();
    await openFilters(tester);

    expect(find.byKey(GameFilterKeys.sourceThisServer), findsOneWidget);
    expect(
      find.byKey(GameFilterKeys.sourceDataGateway('dg_bgg')),
      findsOneWidget,
    );
    expect(find.byKey(GameFilterKeys.sourceDataGateways), findsNothing);
  });

  testWidgets('an ordinary user gets This server and DataGateways (#634)', (
    tester,
  ) async {
    await pumpHome(tester);
    await openGames(tester);
    await tester.tap(find.byKey(GameBrowseScreen.searchKey));
    await tester.pumpAndSettle();
    await openFilters(tester);

    expect(find.byKey(GameFilterKeys.sourceThisServer), findsOneWidget);
    expect(find.byKey(GameFilterKeys.sourceDataGateways), findsOneWidget);
    expect(
      find.byKey(GameFilterKeys.sourceDataGateway('dg_bgg')),
      findsNothing,
    );
    expect(dataGateways.reads, 0);
  });

  testWidgets("the search reads the session's grant (#795)", (tester) async {
    await pumpHome(tester);
    await openGames(tester);
    await searchFor(tester, 'catan');

    // A session with a grant asks the DataGateways, and shows their rows.
    expect(games.searches, [true]);
    expect(
      find.byKey(GameSearchScreen.sourceRowKey('dg_bgg', '926')),
      findsOneWidget,
    );
    expect(find.byKey(GameSearchScreen.dataGatewaysRefusedKey), findsNothing);
  });

  testWidgets("the search screen gets the session's stream source, and none "
      'when signed out (#473)', (tester) async {
    final source = _StreamSource();
    await pumpHome(tester, streamSource: source);
    await openGames(tester);
    await searchFor(tester, 'catan');

    // The session's source carried the search, not REST.
    expect(source.queries, ['catan']);
    expect(games.searches, isEmpty);
  });

  testWidgets('a signed-out search has no stream source, and goes over REST '
      '(#473)', (tester) async {
    await pumpHome(tester, withGrant: false);
    await openGames(tester);
    await searchFor(tester, 'catan');

    expect(games.searches, [false]);
  });

  testWidgets('a signed-out search never asks the DataGateways, and says '
      'so (#795)', (tester) async {
    await pumpHome(tester, withGrant: false);
    await openGames(tester);
    await searchFor(tester, 'catan');

    expect(games.searches, [false]);
    expect(find.byKey(GameSearchScreen.dataGatewaysRefusedKey), findsOneWidget);
    expect(
      find.byKey(GameSearchScreen.sourceRowKey('dg_bgg', '926')),
      findsNothing,
    );
  });

  testWidgets('search names are read only with read (#456)', (tester) async {
    // Every other DataGateway action, and not read.
    access.current = FakeCallerAccessRepository.dataGateway(
      create: AccessExtent.all,
      update: AccessExtent.all,
      delete: AccessExtent.all,
    );
    await pumpHome(tester);
    await openGames(tester);
    await searchFor(tester, 'catan');

    expect(
      find.byKey(GameSearchScreen.sourceRowKey('dg_bgg', '926')),
      findsOneWidget,
    );
    expect(find.textContaining('BoardGameGeek'), findsNothing);
    expect(dataGateways.reads, 0);
  });

  testWidgets('a refused name read asks access again (#456)', (tester) async {
    access.current = _mayRead;
    dataGateways.error = const DataGatewayForbiddenException(
      'refused',
      statusCode: 403,
    );
    await pumpHome(tester);
    await openGames(tester);
    await searchFor(tester, 'catan');

    expect(dataGateways.reads, 1);
    expect(access.refreshCount, 1);
    // The results stand, unnamed.
    expect(
      find.byKey(GameSearchScreen.sourceRowKey('dg_bgg', '926')),
      findsOneWidget,
    );
    expect(find.textContaining('BoardGameGeek'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  group("a search result's quick look imports it (#713)", () {
    final seafarers = find.byKey(
      GameSearchScreen.sourceRowKey('dg_bgg', '926'),
    );
    final importButton = find.byKey(GameImportPanel.importKey);

    /// Searches for Catan and opens Seafarers' quick look, a DataGateway
    /// result the server doesn't hold.
    Future<void> openSeafarers(WidgetTester tester) async {
      await pumpHome(tester);
      await openGames(tester);
      await searchFor(tester, 'catan');
      await tester.tap(seafarers);
      await tester.pumpAndSettle();
      expect(find.byType(SearchHitQuickLook), findsOneWidget);
    }

    /// Presses Import, and lets the start reach the server. The progress's
    /// spinner never settles, so this pumps.
    Future<void> pressImport(WidgetTester tester) async {
      await tester.ensureVisible(importButton);
      await tester.pumpAndSettle();
      await tester.tap(importButton);
      await tester.pump();
      await tester.pump();
    }

    /// Opens Seafarers' quick look, ticks its expansion, presses Import, and
    /// waits for the import to end and the game's page to arrive.
    Future<void> importWithExpansion(WidgetTester tester) async {
      access.current = _mayImport;
      games.expansions = _seafarersExpansions;
      await openSeafarers(tester);

      final expansion = find.text('Seafarers Scenario Pack');
      await tester.ensureVisible(expansion);
      await tester.pumpAndSettle();
      await tester.tap(expansion);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: importButton,
          matching: find.text('Import with 1 expansion'),
        ),
        findsOneWidget,
      );

      await pressImport(tester);
      // The first poll waits its interval, and finds every job completed.
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    }

    testWidgets("search → quick look → Import with an expansion → the game's "
        'page opens', (tester) async {
      await importWithExpansion(tester);

      expect(games.expansionTargets, [
        const GameExpansionsTarget.dataGateway(
          gatewayId: 'dg_bgg',
          externalId: '926',
        ),
      ]);
      expect(games.importedExpansions, [
        ['927'],
      ]);
      expect(find.byType(GameDetailScreen), findsOneWidget);
      expect(games.fetched, contains('g_seafarers'));
      // Gone once the page has arrived, not just hidden under it.
      expect(
        find.byType(SearchHitQuickLook, skipOffstage: false),
        findsNothing,
      );
    });

    testWidgets('back from the imported game lands on search', (tester) async {
      await importWithExpansion(tester);
      expect(find.byType(GameDetailScreen), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.byType(GameDetailScreen), findsNothing);
      expect(find.byType(GameQuickLook, skipOffstage: false), findsNothing);
      expect(
        find.byType(SearchHitQuickLook, skipOffstage: false),
        findsNothing,
      );
      expect(find.byKey(GameSearchScreen.fieldKey), findsOneWidget);
    });

    testWidgets('closing the quick look mid-import opens nothing', (
      tester,
    ) async {
      access.current = _mayImport;
      games.importStatus = ImportJobStatus.running;
      await openSeafarers(tester);

      await pressImport(tester);
      expect(games.importedExpansions, [<String>[]]);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();

      expect(find.byType(SearchHitQuickLook), findsNothing);
      expect(games.polls, 0);
      expect(find.byType(GameDetailScreen), findsNothing);
      expect(find.byType(GameSearchScreen), findsOneWidget);
    });

    testWidgets('without create on Game, the quick look offers no Import', (
      tester,
    ) async {
      access.current = _mayRead;
      await openSeafarers(tester);

      expect(importButton, findsNothing);
      expect(games.expansionTargets, isEmpty);
    });
  });

  group('search results picked to import together (#595)', () {
    final seafarers = find.byKey(GameSearchScreen.pickRowKey('dg_bgg', '926'));
    final select = find.byKey(GameSearchScreen.selectKey);

    /// Searches for Catan, turns Select on, picks Seafarers and opens the
    /// pop-up of picked games.
    Future<void> openPicks(WidgetTester tester) async {
      access.current = _mayImport;
      games.expansions = _seafarersExpansions;
      await pumpHome(tester);
      await openGames(tester);
      await searchFor(tester, 'catan');
      await tester.tap(select);
      await tester.pumpAndSettle();
      await tester.tap(seafarers);
      await tester.pumpAndSettle();
      expect(find.text('1 of 10 picked'), findsOneWidget);
      await tester.tap(find.text('Import 1 game'));
      await tester.pumpAndSettle();
      expect(find.text('1 picked game'), findsOneWidget);
    }

    /// Ticks Seafarers' expansion and presses the pop-up's Import. The
    /// progress's spinner never settles, so this pumps.
    Future<void> importWithExpansion(WidgetTester tester) async {
      await tester.tap(find.text('Seafarers Scenario Pack'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Import 1 game and 1 expansion'));
      await tester.pump();
      await tester.pump();
    }

    testWidgets("search → Select → pick → Import → Open → the game's page, "
        'and back lands on the search, out of Select mode', (tester) async {
      await openPicks(tester);
      expect(games.expansionTargets, [
        const GameExpansionsTarget.dataGateway(
          gatewayId: 'dg_bgg',
          externalId: '926',
        ),
      ]);

      await importWithExpansion(tester);
      // The first poll waits its interval, and finds every job completed.
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();

      expect(games.importedExpansions, [
        ['927'],
      ]);
      // Followed through the list route, never the batch's own.
      expect(games.listPolls, 1);
      expect(games.polls, 0);
      // Nothing opens by itself: the game offers Open.
      expect(find.byType(GameDetailScreen), findsNothing);
      expect(find.text('1 game imported.'), findsOneWidget);

      await tester.tap(find.byKey(GameImportProgress.openKey));
      await tester.pumpAndSettle();

      expect(find.byType(GameDetailScreen), findsOneWidget);
      expect(games.fetched, contains('g_seafarers'));
      // Gone once the page has arrived, not just hidden under it.
      expect(find.text('1 picked game', skipOffstage: false), findsNothing);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.byType(GameDetailScreen), findsNothing);
      expect(find.byKey(GameSearchScreen.fieldKey), findsOneWidget);
      expect(find.text('1 picked game', skipOffstage: false), findsNothing);
      // The picks went with the pop-up, and Select mode with them.
      expect(find.text('1 of 10 picked'), findsNothing);
      expect(tester.widget<FilterChip>(select).selected, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('closing the pop-up mid-import stops following, opens '
        'nothing, and ends Select mode', (tester) async {
      games.importStatus = ImportJobStatus.running;
      await openPicks(tester);

      await importWithExpansion(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();

      expect(find.text('1 picked game'), findsNothing);
      expect(games.listPolls, 0);
      expect(games.polls, 0);
      expect(find.byType(GameDetailScreen), findsNothing);
      expect(find.byType(GameSearchScreen), findsOneWidget);
      expect(find.text('1 of 10 picked'), findsNothing);
      expect(tester.widget<FilterChip>(select).selected, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('closing the pop-up before Import keeps the picks', (
      tester,
    ) async {
      await openPicks(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(find.text('1 picked game'), findsNothing);
      expect(find.text('1 of 10 picked'), findsOneWidget);
      expect(games.importedExpansions, isEmpty);
    });
  });

  group("the detail page's collection (#45, #708)", () {
    final addButton = find.byKey(GameDetailScreen.addKey);
    final ownedCheck = find.descendant(
      of: find.byKey(GameDetailScreen.platformKey('pg_1')),
      matching: find.byIcon(Icons.check),
    );
    const tabletopOwned = 'Tabletop, in your collection, opens it there';
    const tabletopNotOwned = 'Tabletop, not in your collection, add';

    /// The picker's tile for [entryId], built or not.
    Finder tile(String entryId) =>
        find.byKey(CollectionEntryPicker.tileKey(entryId), skipOffstage: false);

    Future<void> openCatan(WidgetTester tester) async {
      await openGames(tester);
      await tester.tap(find.byKey(GameBrowseScreen.rowKey('g_catan')));
      await tester.pumpAndSettle();
    }

    /// Presses the detail page's chip for [platformGameId].
    Future<void> tapChip(WidgetTester tester, String platformGameId) async {
      final chip = find.byKey(GameDetailScreen.platformKey(platformGameId));
      await tester.ensureVisible(chip);
      await tester.pumpAndSettle();
      await tester.tap(chip);
      await tester.pumpAndSettle();
    }

    /// Picks Physical in the open add sheet and submits it.
    Future<void> addPhysical(WidgetTester tester) async {
      await tester.tap(find.byKey(AddToCollectionSheet.mediumKey));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(MenuItemButton),
          matching: find.text('Physical'),
        ),
      );
      await tester.pumpAndSettle();
      final submit = find.byKey(AddToCollectionSheet.submitKey);
      await tester.ensureVisible(submit);
      await tester.pumpAndSettle();
      await tester.tap(submit);
      await tester.pumpAndSettle();
    }

    /// The entry page open now.
    CollectionEntryScreen entryPage(WidgetTester tester) => tester
        .widget<CollectionEntryScreen>(find.byType(CollectionEntryScreen));

    testWidgets('Add opens the add sheet, which adds through the session', (
      tester,
    ) async {
      final collection = _collection();
      final sender = _deliveringSender();
      await pumpHome(tester, collection: collection, sender: sender);
      await openCatan(tester);

      await tester.tap(addButton);
      await tester.pumpAndSettle();
      expect(find.text('Add Catan'), findsOneWidget);
      await addPhysical(tester);

      verify(
        () => collection.addToCollection(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
        ),
      ).called(1);
      // Sent at once, through the session's sender (#45).
      verify(() => sender.deliver('sq_1', any())).called(1);
      expect(find.byKey(AddToCollectionSheet.sheetKey), findsNothing);
      expect(find.byType(GameDetailScreen), findsOneWidget);
      expect(find.text('Added Catan to your collection.'), findsOneWidget);
    });

    testWidgets('detail → Add → the add lands and the chip turns owned', (
      tester,
    ) async {
      final owned = StreamController<List<GameCollection>>()..add(const []);
      addTearDown(owned.close);
      await pumpHome(
        tester,
        collection: _collection(owned: owned),
        sender: _deliveringSender(),
      );
      await openCatan(tester);
      expect(find.bySemanticsLabel(tabletopNotOwned), findsOneWidget);
      expect(ownedCheck, findsNothing);

      await tester.tap(addButton);
      await tester.pumpAndSettle();
      await addPhysical(tester);

      expect(find.byKey(AddToCollectionSheet.sheetKey), findsNothing);
      expect(find.bySemanticsLabel(tabletopOwned), findsOneWidget);
      expect(find.bySemanticsLabel(tabletopNotOwned), findsNothing);
      expect(ownedCheck, findsOneWidget);
      // Digital is still free on Tabletop.
      expect(addButton, findsOneWidget);
    });

    testWidgets("until the collection's first refresh lands, the detail says "
        'nothing of ownership; then the chip turns owned', (tester) async {
      final owned = StreamController<List<GameCollection>>()..add(const []);
      addTearDown(owned.close);
      final status = GameCollectionHydrationStatus()..started();
      addTearDown(status.close);
      await pumpHome(
        tester,
        collection: _collection(owned: owned),
        collectionHydration: status,
        sender: _deliveringSender(),
      );
      await openCatan(tester);

      // The empty cache is unknown, not "not owned".
      expect(find.byKey(GameDetailScreen.platformKey('pg_1')), findsOneWidget);
      expect(find.bySemanticsLabel(tabletopNotOwned), findsNothing);
      expect(addButton, findsNothing);

      owned.add([_copy('gc_1', GameMedium.physical)]);
      status.finished(CollectionHydrateOutcome.complete);
      await tester.pumpAndSettle();

      expect(find.bySemanticsLabel(tabletopOwned), findsOneWidget);
      expect(ownedCheck, findsOneWidget);
    });

    testWidgets('after an earlier session refreshed the collection, an '
        'offline cold start shows the owned chip from the cache (#771)', (
      tester,
    ) async {
      final owned = StreamController<List<GameCollection>>()
        ..add([_copy('gc_1', GameMedium.physical)]);
      addTearDown(owned.close);
      // The marker an earlier session left, and no refresh this session.
      final status = GameCollectionHydrationStatus(confirmedBefore: true)
        ..started();
      addTearDown(status.close);
      await pumpHome(
        tester,
        collection: _collection(owned: owned),
        collectionHydration: status,
        sender: _deliveringSender(),
      );
      await openCatan(tester);

      // While this session's pass runs.
      expect(find.bySemanticsLabel(tabletopOwned), findsOneWidget);
      expect(ownedCheck, findsOneWidget);

      // Offline: the pass fails, and nothing has refreshed this session.
      status.finished(CollectionHydrateOutcome.failed);
      await tester.pumpAndSettle();

      expect(status.state, HydrationState.failed);
      expect(find.bySemanticsLabel(tabletopOwned), findsOneWidget);
      expect(ownedCheck, findsOneWidget);
    });

    testWidgets('after a failed first refresh, ownership is unknown: plain '
        'chips, and the add still opens', (tester) async {
      final owned = StreamController<List<GameCollection>>()..add(const []);
      addTearDown(owned.close);
      final status = GameCollectionHydrationStatus()
        ..started()
        ..finished(CollectionHydrateOutcome.failed);
      addTearDown(status.close);
      await pumpHome(
        tester,
        collection: _collection(owned: owned),
        collectionHydration: status,
        sender: _deliveringSender(),
      );
      await openCatan(tester);

      expect(find.bySemanticsLabel(tabletopNotOwned), findsNothing);
      expect(find.bySemanticsLabel(tabletopOwned), findsNothing);
      expect(ownedCheck, findsNothing);
      await tester.ensureVisible(addButton);
      await tester.pumpAndSettle();
      await tester.tap(addButton);
      await tester.pumpAndSettle();
      expect(find.text('Add Catan'), findsOneWidget);
    });

    testWidgets('an unowned chip opens the add on its platform', (
      tester,
    ) async {
      games.platformGames = [_tabletop, _steam];
      await pumpHome(
        tester,
        collection: _collection(),
        sender: _deliveringSender(),
      );
      await openCatan(tester);

      await tapChip(tester, 'pg_2');

      expect(find.byKey(AddToCollectionSheet.sheetKey), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(AddToCollectionSheet.platformKey),
          matching: find.text('Steam'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('detail → owned chip with one entry opens the entry page', (
      tester,
    ) async {
      final owned = StreamController<List<GameCollection>>()
        ..add([_copy('gc_1', GameMedium.physical)]);
      addTearDown(owned.close);
      await pumpHome(
        tester,
        collection: _collection(owned: owned),
        sender: _deliveringSender(),
      );
      await openCatan(tester);
      expect(find.bySemanticsLabel(tabletopOwned), findsOneWidget);

      await tapChip(tester, 'pg_1');

      expect(entryPage(tester).entryId, 'gc_1');
      expect(tile('gc_1'), findsNothing);

      // A push, so back returns to the game.
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(CollectionEntryScreen), findsNothing);
      expect(find.byType(GameDetailScreen), findsOneWidget);
    });

    testWidgets('detail → owned chip with two entries opens the picker; a tile '
        'opens that entry, and back lands on the detail page with no picker', (
      tester,
    ) async {
      final owned = StreamController<List<GameCollection>>()
        ..add([
          _copy('gc_1', GameMedium.physical),
          _copy('gc_2', GameMedium.digital),
        ]);
      addTearDown(owned.close);
      await pumpHome(
        tester,
        collection: _collection(owned: owned),
        sender: _deliveringSender(),
      );
      await openCatan(tester);

      await tapChip(tester, 'pg_1');
      expect(find.byType(CollectionEntryScreen), findsNothing);
      expect(tile('gc_1'), findsOneWidget);
      expect(tile('gc_2'), findsOneWidget);

      await tester.tap(find.byKey(CollectionEntryPicker.tileKey('gc_2')));
      await tester.pumpAndSettle();
      expect(entryPage(tester).entryId, 'gc_2');
      // Gone once the page has arrived, not just hidden under it.
      expect(tile('gc_1'), findsNothing);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(CollectionEntryScreen), findsNothing);
      expect(find.byType(GameDetailScreen), findsOneWidget);
      expect(tile('gc_1'), findsNothing);
      expect(tile('gc_2'), findsNothing);
    });

    testWidgets("an owned chip's picker follows the cache: a copy's badge goes "
        'when it syncs (#960)', (tester) async {
      final owned = StreamController<List<GameCollection>>()
        ..add([
          _copy('gc_1', GameMedium.physical, isDirty: true),
          _copy('gc_2', GameMedium.digital),
        ]);
      final pickerUpdates = StreamController<List<GameCollection>>.broadcast();
      addTearDown(owned.close);
      addTearDown(pickerUpdates.close);
      // On two platforms, so the detail's watch names both and the picker's,
      // of the Tabletop copies, names one.
      games.platformGames = [_tabletop, _steam];
      await pumpHome(
        tester,
        collection: _collection(owned: owned, pickerUpdates: pickerUpdates),
        sender: _deliveringSender(),
      );
      await openCatan(tester);

      await tapChip(tester, 'pg_1');
      final badge = find.descendant(
        of: find.byKey(CollectionEntryPicker.tileKey('gc_1')),
        matching: find.text('Not yet synced'),
      );
      expect(badge, findsOneWidget);
      expect(pickerUpdates.hasListener, isTrue);

      pickerUpdates.add([
        _copy('gc_1', GameMedium.physical),
        _copy('gc_2', GameMedium.digital),
      ]);
      await tester.pumpAndSettle();

      expect(tile('gc_1'), findsOneWidget);
      expect(badge, findsNothing);
    });

    // Opened from an owned chip, the picker goes with the detail's page, as
    // Collection's does with its own.
    testWidgets('the picker over the detail page closes as the session ends', (
      tester,
    ) async {
      final repo = FakeAuthRepository(initialSession: testAuthResponse());
      final owned = StreamController<List<GameCollection>>()
        ..add([
          _copy('gc_1', GameMedium.physical),
          _copy('gc_2', GameMedium.digital),
        ]);
      addTearDown(owned.close);
      final app = AppBootstrapCubit(
        platformBootstrap: FakePlatformBootstrap(
          activeServerScope: FakeActiveServerScope(
            buildActiveServer(
              repo,
              gamesRemoteDataSource: games,
              dataGatewayRemoteDataSource: dataGateways,
              callerAccess: access,
              gameCollectionRepository: _collection(owned: owned),
              syncOperationSender: _deliveringSender(),
            ),
          ),
        ),
        hydratedStorageInitializer: (_) async {},
      );
      addTearDown(app.close);
      await tester.pumpWidget(BgeApp(bootstrapCubit: app));
      await app.initialize();
      await tester.pumpAndSettle();
      await openCatan(tester);
      await tapChip(tester, 'pg_1');
      expect(tile('gc_1'), findsOneWidget);

      repo.emitAuthState(const AuthStateUnauthenticated());
      await tester.pumpAndSettle();

      expect(find.byType(GameDetailScreen), findsNothing);
      expect(tile('gc_1'), findsNothing);
      expect(tile('gc_2'), findsNothing);
    });

    testWidgets('no collection repository offers no add', (tester) async {
      await pumpHome(tester, sender: _deliveringSender());
      await openCatan(tester);

      expect(find.byKey(GameDetailScreen.platformKey('pg_1')), findsOneWidget);
      expect(find.bySemanticsLabel(tabletopNotOwned), findsNothing);
      expect(addButton, findsNothing);
    });

    testWidgets('no sender to send the add through offers no add, and watches '
        'nothing', (tester) async {
      final collection = _collection();
      await pumpHome(tester, collection: collection);
      await openCatan(tester);

      expect(find.byKey(GameDetailScreen.platformKey('pg_1')), findsOneWidget);
      expect(find.bySemanticsLabel(tabletopNotOwned), findsNothing);
      expect(addButton, findsNothing);
      verifyNever(() => collection.watchEntriesForPlatformGames(any()));
    });

    testWidgets('the watch reads the repository active when the page asks, '
        'not the one the detail was built with', (tester) async {
      final built = _collection();
      final owned = StreamController<List<GameCollection>>()
        ..add([_copy('gc_1', GameMedium.physical)]);
      addTearDown(owned.close);
      final current = _collection(owned: owned);
      final currentSender = _deliveringSender();
      await pumpHome(tester, collection: built, sender: _deliveringSender());
      // The detail's route is built, and its game is still loading.
      final held = games.held = Completer();
      await openGames(tester);
      await tester.tap(find.byKey(GameBrowseScreen.rowKey('g_catan')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.byKey(GameDetailScreen.loadingKey), findsOneWidget);

      when(() => cubit.activeServerScope)
          .thenReturn(activeServer(collection: current, sender: currentSender));
      held.complete((game: _catan, platformGames: [_tabletop]));
      await tester.pumpAndSettle();

      expect(find.bySemanticsLabel(tabletopOwned), findsOneWidget);
      verify(() => current.watchEntriesForPlatformGames({'pg_1'})).called(1);
      verifyNever(() => built.watchEntriesForPlatformGames(any()));
    });

    testWidgets('with no repository active when the page asks, nothing reads '
        'as owned', (tester) async {
      // Not closed after the test: its close waits for a listener, and the
      // test is that there is none.
      final owned = StreamController<List<GameCollection>>()
        ..add([_copy('gc_1', GameMedium.physical)]);
      final built = _collection(owned: owned);
      await pumpHome(tester, collection: built, sender: _deliveringSender());
      final held = games.held = Completer();
      await openGames(tester);
      await tester.tap(find.byKey(GameBrowseScreen.rowKey('g_catan')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));

      when(() => cubit.activeServerScope).thenReturn(activeServer());
      held.complete((game: _catan, platformGames: [_tabletop]));
      await tester.pumpAndSettle();

      expect(find.bySemanticsLabel(tabletopOwned), findsNothing);
      expect(find.bySemanticsLabel(tabletopNotOwned), findsOneWidget);
      verifyNever(() => built.watchEntriesForPlatformGames(any()));
    });

    // The add re-checks the whole of what writing takes, and the watch
    // answers on the same terms: a repository with no sender to send through
    // is a session that can't write, so it owns nothing to show (#778).
    testWidgets("watchOwned's fallback answers nothing for a session that "
        "can't write the collection", (tester) async {
      final current = _collection();
      await pumpHome(
        tester,
        collection: _collection(),
        sender: _deliveringSender(),
      );
      final held = games.held = Completer();
      await openGames(tester);
      await tester.tap(find.byKey(GameBrowseScreen.rowKey('g_catan')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));

      // The repository is there when the page asks, and the sender is not.
      when(() => cubit.activeServerScope)
          .thenReturn(activeServer(collection: current));
      held.complete((game: _catan, platformGames: [_tabletop]));
      await tester.pumpAndSettle();

      expect(find.bySemanticsLabel(tabletopOwned), findsNothing);
      expect(find.bySemanticsLabel(tabletopNotOwned), findsOneWidget);
      verifyNever(() => current.watchEntriesForPlatformGames(any()));
    });

    testWidgets('the add goes through the repository active at the press, '
        'not the one the detail was built with', (tester) async {
      final built = _collection();
      final builtSender = _deliveringSender();
      final current = _collection();
      final currentSender = _deliveringSender();
      await pumpHome(tester, collection: built, sender: builtSender);
      await openCatan(tester);

      // A session change the detail's route has not been rebuilt for: the
      // repository and sender it was built with are disposed by then.
      when(() => cubit.activeServerScope)
          .thenReturn(activeServer(collection: current, sender: currentSender));
      await tester.tap(addButton);
      await tester.pumpAndSettle();
      await addPhysical(tester);

      verify(
        () => current.addToCollection(
          platformGameId: 'pg_1',
          medium: GameMedium.physical,
        ),
      ).called(1);
      verifyNever(
        () => built.addToCollection(
          platformGameId: any(named: 'platformGameId'),
          medium: any(named: 'medium'),
          quantity: any(named: 'quantity'),
          rating: any(named: 'rating'),
          comment: any(named: 'comment'),
        ),
      );
      verify(() => currentSender.deliver('sq_1', any())).called(1);
      verifyNever(() => builtSender.deliver(any(), any()));
    });

    testWidgets('a press once the session has no collection repository opens '
        'nothing', (tester) async {
      await pumpHome(
        tester,
        collection: _collection(),
        sender: _deliveringSender(),
      );
      await openCatan(tester);

      when(() => cubit.activeServerScope).thenReturn(activeServer());
      await tester.tap(addButton);
      await tester.pumpAndSettle();

      expect(find.byKey(AddToCollectionSheet.sheetKey), findsNothing);
      expect(find.byType(GameDetailScreen), findsOneWidget);
    });

    testWidgets('an owned chip pressed once the session has no collection '
        'repository opens nothing', (tester) async {
      final owned = StreamController<List<GameCollection>>()
        ..add([_copy('gc_1', GameMedium.physical)]);
      addTearDown(owned.close);
      await pumpHome(
        tester,
        collection: _collection(owned: owned),
        sender: _deliveringSender(),
      );
      await openCatan(tester);
      expect(find.bySemanticsLabel(tabletopOwned), findsOneWidget);

      when(() => cubit.activeServerScope).thenReturn(activeServer());
      await tapChip(tester, 'pg_1');

      expect(find.byType(CollectionEntryScreen), findsNothing);
      expect(find.byType(GameDetailScreen), findsOneWidget);
    });
  });
}
