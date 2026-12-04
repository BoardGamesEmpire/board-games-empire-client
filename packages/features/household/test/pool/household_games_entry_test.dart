import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/fake_game_pool.dart';

const _household = 'h1';

/// A sync whose status stream fails, as none does today, and whose read
/// does nothing.
class _FailingStatusSync implements HouseholdGamePoolSync {
  @override
  Stream<Hydration> watch(String householdId) =>
      Stream.error(StateError('status failed'));

  @override
  Future<void> refresh(String householdId) async {}

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');
}

const _staleCopy = "This may be out of date \u{2014} we couldn't refresh it.";

List<GamePoolGame> _gamesNamed(int count) => [
  for (var i = 0; i < count; i++)
    GamePoolGame(
      gameId: 'g$i',
      title: 'Game $i',
      owners: [gamePoolOwner('alex', 'Switch', name: 'Alex')],
    ),
];

/// The household screen's way to its game pool (#492): how many games it
/// holds, as cached and as the entry's own read on showing replaces it, and
/// whether that copy is out of date.
void main() {
  late FakeGamePoolRepository repository;
  late FakeGamePoolRemote remote;
  late HouseholdGamePoolSync sync;

  setUp(() {
    repository = FakeGamePoolRepository();
    remote = FakeGamePoolRemote();
    sync = HouseholdGamePoolSync(
      repository: repository,
      remote: remote,
      userId: 'u-me',
    );
  });

  tearDown(() => sync.close());

  /// Pumps the entry and, unless [settle] is false, lets its read land.
  Future<void> pumpEntry(
    WidgetTester tester, {
    VoidCallback? onOpen,
    bool withSync = true,
    HouseholdGamePoolSync? otherSync,
    bool settle = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: BgeTheme.light(),
        localizationsDelegates: HouseholdLocalizations.localizationsDelegates,
        supportedLocales: HouseholdLocalizations.supportedLocales,
        home: Scaffold(
          body: HouseholdGamesEntry(
            householdId: _household,
            repository: repository,
            sync: withSync ? otherSync ?? sync : null,
            onOpen: onOpen ?? () {},
          ),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  testWidgets('entry shows the count and opens the page', (tester) async {
    repository.store(_household, _gamesNamed(12));
    remote.games = _gamesNamed(12);
    var opened = 0;
    await pumpEntry(tester, onOpen: () => opened++);

    expect(find.text('Games'), findsOneWidget);
    expect(find.text('12 games'), findsOneWidget);

    await tester.tap(find.byKey(HouseholdGamesEntry.entryKey));
    await tester.pumpAndSettle();

    expect(opened, 1);
    // The one read is the entry's showing; opening is the page's to read.
    expect(remote.reads, [_household]);
  });

  testWidgets('showing the entry reads the game pool, and the count lands '
      'with no page visit', (tester) async {
    final read = remote.holdNext();
    await pumpEntry(tester, settle: false);

    expect(remote.reads, [_household]);
    expect(find.text('Not loaded yet'), findsOneWidget);

    read.complete(_gamesNamed(3));
    await tester.pumpAndSettle();

    expect(find.text('3 games'), findsOneWidget);
    expect(find.text('Not loaded yet'), findsNothing);
    expect(find.text(_staleCopy), findsNothing);
  });

  testWidgets('a held copy is shown at once, then replaced by the read', (
    tester,
  ) async {
    repository.store(_household, _gamesNamed(2));
    final read = remote.holdNext();
    await pumpEntry(tester, settle: false);
    expect(find.text('2 games'), findsOneWidget);

    read.complete(_gamesNamed(5));
    await tester.pumpAndSettle();

    expect(find.text('5 games'), findsOneWidget);
    expect(remote.reads, [_household]);
  });

  testWidgets('a pass running when the page opens is joined, not repeated', (
    tester,
  ) async {
    final read = remote.holdNext();
    await pumpEntry(tester, settle: false);
    expect(remote.reads, [_household]);

    // What the page's open does.
    final pageRead = sync.refresh(_household);
    read.complete(_gamesNamed(1));
    await pageRead;
    await tester.pumpAndSettle();

    expect(remote.reads, [_household]);
    expect(find.text('1 game'), findsOneWidget);
  });

  testWidgets('one game and none are counted in words', (tester) async {
    repository.store(_household, _gamesNamed(1));
    await pumpEntry(tester, withSync: false);
    expect(find.text('1 game'), findsOneWidget);

    repository.store(_household, const []);
    await tester.pumpAndSettle();
    expect(find.text('No games'), findsOneWidget);
  });

  testWidgets('the count follows the cache as a later refresh lands', (
    tester,
  ) async {
    remote.games = _gamesNamed(2);
    await pumpEntry(tester);
    expect(find.text('2 games'), findsOneWidget);

    remote.games = _gamesNamed(3);
    await sync.refresh(_household);
    await tester.pumpAndSettle();

    expect(find.text('3 games'), findsOneWidget);
  });

  testWidgets('a failed refresh keeps the cached count and says it may be '
      'out of date, until one lands', (tester) async {
    repository.store(_household, _gamesNamed(2));
    remote.error = Exception('offline');
    await pumpEntry(tester);

    expect(remote.reads, [_household]);
    expect(find.text('2 games'), findsOneWidget);
    expect(find.text(_staleCopy), findsOneWidget);

    remote
      ..error = null
      ..games = _gamesNamed(2);
    await sync.refresh(_household);
    await tester.pumpAndSettle();

    expect(find.text('2 games'), findsOneWidget);
    expect(find.text(_staleCopy), findsNothing);
  });

  testWidgets('a failed first read, with nothing cached, says not loaded', (
    tester,
  ) async {
    remote.error = Exception('offline');
    await pumpEntry(tester);

    expect(find.text('Not loaded yet'), findsOneWidget);
    expect(find.text(_staleCopy), findsNothing);
  });

  testWidgets('a game pool cleared as gone reads as not loaded', (
    tester,
  ) async {
    repository.store(_household, _gamesNamed(2));
    remote.error = const HouseholdNotFoundException(
      'gone',
      statusCode: 404,
    );
    await pumpEntry(tester);

    expect(find.text('Not loaded yet'), findsOneWidget);
    expect(find.text(_staleCopy), findsNothing);
  });

  testWidgets('a status stream that fails loses the stale line, not the '
      'count, and raises nothing', (tester) async {
    repository.store(_household, _gamesNamed(2));
    await pumpEntry(tester, otherSync: _FailingStatusSync());

    expect(tester.takeException(), isNull);
    expect(find.text('2 games'), findsOneWidget);
    expect(find.text(_staleCopy), findsNothing);
  });

  testWidgets('without a sync it shows the cache and reads nothing', (
    tester,
  ) async {
    repository.store(_household, _gamesNamed(4));
    await pumpEntry(tester, withSync: false);

    expect(find.text('4 games'), findsOneWidget);
    expect(remote.reads, isEmpty);
  });

  testWidgets('without a sync, before any read, it says not loaded', (
    tester,
  ) async {
    await pumpEntry(tester, withSync: false);

    expect(find.text('Games'), findsOneWidget);
    expect(find.text('Not loaded yet'), findsOneWidget);
  });
}
