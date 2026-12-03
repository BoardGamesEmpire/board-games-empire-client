import 'package:models/domain.dart';
import 'package:test/test.dart';

GamePoolOwner _owner(
  String memberId, {
  String platformId = 'pl_pc',
  String platformName = 'PC',
  String? username,
  String? displayName,
}) => GamePoolOwner(
  memberId: memberId,
  userId: 'user_$memberId',
  collectionEntryId: 'entry_${memberId}_$platformId',
  platformId: platformId,
  platformName: platformName,
  username: username,
  displayName: displayName,
);

GamePoolGame _game(String id, String title, List<GamePoolOwner> owners) =>
    GamePoolGame(gameId: id, title: title, owners: owners);

List<String> _ids(List<GamePoolGame> games) => [
  for (final game in games) game.gameId,
];

void main() {
  // Title order, as the server sends it.
  final brass = _game('g1', 'Brass: Birmingham', [
    _owner('m_ada'),
    _owner('m_bo', platformId: 'pl_tabletop', platformName: 'Tabletop'),
  ]);
  final catan = _game('g2', 'Catan', [_owner('m_bo')]);
  final azul = _game('g3', 'Azul', [
    _owner('m_cy', platformId: 'pl_tabletop', platformName: 'Tabletop'),
  ]);
  final orphan = _game('g4', 'Orphan Game', const []);
  final games = [brass, catan, azul, orphan];

  group('GamePoolOwner', () {
    test('name is the display name, else the username, as a member reads', () {
      expect(_owner('m', displayName: ' Ada ', username: 'ada').name, 'Ada');
      expect(_owner('m', displayName: '  ', username: 'ada').name, 'ada');
      expect(_owner('m').name, isNull);
    });
  });

  group('GamePoolFilter', () {
    test('an empty filter is empty, and any field makes it not', () {
      expect(const GamePoolFilter().isEmpty, isTrue);
      expect(const GamePoolFilter(query: 'a').isEmpty, isFalse);
      expect(const GamePoolFilter(owners: {'m_ada'}).isEmpty, isFalse);
      expect(const GamePoolFilter(platforms: {'pl_pc'}).isEmpty, isFalse);
    });

    test('compares by value', () {
      expect(
        const GamePoolFilter(query: 'a', owners: {'m'}),
        const GamePoolFilter(query: 'a', owners: {'m'}),
      );
      expect(
        const GamePoolFilter(query: 'a', owners: {'m'}).hashCode,
        const GamePoolFilter(query: 'a', owners: {'m'}).hashCode,
      );
      expect(
        const GamePoolFilter(owners: {'m'}),
        isNot(const GamePoolFilter(owners: {'m'}, excludeOwners: true)),
      );
      expect(
        const GamePoolFilter(platforms: {'p'}),
        isNot(const GamePoolFilter(platforms: {'p'}, excludePlatforms: true)),
      );
    });

    test('edited changes only the parts given', () {
      const filter = GamePoolFilter(
        query: 'brass',
        owners: {'m_ada'},
        excludeOwners: true,
        platforms: {'pl_pc'},
      );

      expect(
        filter.edited(query: 'catan'),
        const GamePoolFilter(
          query: 'catan',
          owners: {'m_ada'},
          excludeOwners: true,
          platforms: {'pl_pc'},
        ),
      );
      expect(
        filter.edited(
          platforms: {'pl_pc', 'pl_tabletop'},
          excludePlatforms: true,
        ),
        const GamePoolFilter(
          query: 'brass',
          owners: {'m_ada'},
          excludeOwners: true,
          platforms: {'pl_pc', 'pl_tabletop'},
          excludePlatforms: true,
        ),
      );
      expect(filter.edited(), filter);
    });

    test('edited drops a flip whose facet is left with nothing chosen, so a '
        'choice made later never starts out flipped (#715)', () {
      const filter = GamePoolFilter(
        owners: {'m_ada'},
        excludeOwners: true,
        platforms: {'pl_pc'},
        excludePlatforms: true,
      );

      final cleared = filter.edited(owners: const {}, platforms: const {});
      expect(cleared, const GamePoolFilter());
      expect(cleared.edited(owners: {'m_bo'}).excludeOwners, isFalse);
      expect(
        const GamePoolFilter().edited(excludeOwners: true).excludeOwners,
        isFalse,
      );
    });

    test('withOwner and withPlatform choose or drop one id, and the flip '
        'goes with the last', () {
      const filter = GamePoolFilter(owners: {'m_ada'}, excludeOwners: true);

      expect(
        filter.withOwner('m_bo', chosen: true),
        const GamePoolFilter(owners: {'m_ada', 'm_bo'}, excludeOwners: true),
      );
      expect(filter.withOwner('m_ada', chosen: false), const GamePoolFilter());
      expect(
        const GamePoolFilter(
          platforms: {'pl_pc'},
          excludePlatforms: true,
        ).withPlatform('pl_tabletop', chosen: true),
        const GamePoolFilter(
          platforms: {'pl_pc', 'pl_tabletop'},
          excludePlatforms: true,
        ),
      );
      expect(
        const GamePoolFilter(
          platforms: {'pl_pc'},
          excludePlatforms: true,
        ).withPlatform('pl_pc', chosen: false),
        const GamePoolFilter(),
      );
      // The filter it was made from is left as it was.
      expect(filter.owners, {'m_ada'});
    });

    test('withoutChoices keeps only the search', () {
      expect(
        const GamePoolFilter(
          query: 'brass',
          owners: {'m_ada'},
          excludeOwners: true,
          platforms: {'pl_pc'},
          excludePlatforms: true,
        ).withoutChoices,
        const GamePoolFilter(query: 'brass'),
      );
    });

    test('inUseCount counts each owner and platform chosen, not the search '
        'or the flips', () {
      expect(const GamePoolFilter(query: 'brass').inUseCount, 0);
      expect(
        const GamePoolFilter(
          owners: {'m_ada', 'm_bo'},
          excludeOwners: true,
          platforms: {'pl_pc'},
        ).inUseCount,
        3,
      );
    });
  });

  group('filterGamePool', () {
    test('an empty filter keeps everything in order', () {
      expect(
        _ids(filterGamePool(games, const GamePoolFilter())),
        ['g1', 'g2', 'g3', 'g4'],
      );
    });

    test('a query matches the title, ignoring case', () {
      expect(
        _ids(filterGamePool(games, const GamePoolFilter(query: 'BRASS'))),
        ['g1'],
      );
      expect(
        _ids(filterGamePool(games, const GamePoolFilter(query: 'a'))),
        ['g1', 'g2', 'g3', 'g4'],
      );
    });

    test('filter by owner keeps games any chosen member owns', () {
      final kept = filterGamePool(
        games,
        const GamePoolFilter(owners: {'m_ada', 'm_cy'}),
      );

      expect(_ids(kept), ['g1', 'g3']);
    });

    test('flipped, an owner filter keeps games none of them owns', () {
      final kept = filterGamePool(
        games,
        const GamePoolFilter(owners: {'m_bo'}, excludeOwners: true),
      );

      // A game with no owners has none of them, so it stays.
      expect(_ids(kept), ['g3', 'g4']);
    });

    test("platform filter reads every owner's platform", () {
      final kept = filterGamePool(
        games,
        const GamePoolFilter(platforms: {'pl_tabletop'}),
      );

      // Brass is on PC for Ada and on Tabletop for Bo.
      expect(_ids(kept), ['g1', 'g3']);
    });

    test('flipped, a platform filter keeps games on none of them', () {
      final kept = filterGamePool(
        games,
        const GamePoolFilter(
          platforms: {'pl_tabletop'},
          excludePlatforms: true,
        ),
      );

      expect(_ids(kept), ['g2', 'g4']);
    });

    test('a flip with nothing chosen changes nothing', () {
      final kept = filterGamePool(
        games,
        const GamePoolFilter(excludeOwners: true, excludePlatforms: true),
      );

      expect(_ids(kept), ['g1', 'g2', 'g3', 'g4']);
    });

    test('query and both filters combine', () {
      final kept = filterGamePool(
        games,
        const GamePoolFilter(
          query: 'a',
          owners: {'m_cy'},
          excludeOwners: true,
          platforms: {'pl_tabletop'},
        ),
      );

      // 'a' keeps all four; without Cy's games leaves Brass, Catan and the
      // orphan; on Tabletop leaves Brass, as Catan is Bo's on PC.
      expect(_ids(kept), ['g1']);
    });

    test('keeps the order it was given, not title order', () {
      final kept = filterGamePool([azul, brass], const GamePoolFilter());

      expect(_ids(kept), ['g3', 'g1']);
    });
  });
}
