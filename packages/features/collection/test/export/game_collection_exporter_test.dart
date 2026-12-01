import 'dart:async';

import 'package:bge_test_support/domain.dart';
import 'package:di/di.dart';
import 'package:drift_storage/drift_storage.dart';
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/portability.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';

import '../support/list_items.dart';

class _MockGameCollectionRepository extends Mock
    implements GameCollectionRepository {}

const _lockedKeys = {
  'gameId',
  'platformGameId',
  'title',
  'platformName',
  'medium',
  'quantity',
  'copies',
  'rating',
  'comment',
  'playAgain',
  'favorite',
  'playCount',
  'lastPlayed',
  'createdAt',
  'updatedAt',
};

void main() {
  late DependencyContainerImpl container;
  late _MockGameCollectionRepository repository;
  late ActiveServer server;
  late List<String> calls;

  setUp(() {
    container = DependencyContainerImpl();
    addTearDown(container.dispose);
    repository = _MockGameCollectionRepository();
    calls = [];
    // An entry with no copies cached reads as an empty list.
    when(
      () => repository.watchCopies(any()),
    ).thenAnswer((_) => Stream.value(const []));
    server = ActiveServer(
      serverId: 'local-1',
      displayName: 'Server',
      identity: testServerIdentity(),
      container: container,
    );
  });

  void rows(List<GameCollectionListItem> items) {
    when(() => repository.watchCollectionListItems()).thenAnswer((_) {
      calls.add('read');
      return Stream.value(items);
    });
  }

  GameCollectionHydrationStatus registerStatus({DateTime Function()? now}) {
    final status = GameCollectionHydrationStatus(now: now);
    addTearDown(status.close);
    container.registerSingleton<GameCollectionHydrationStatus>(status);
    return status;
  }

  group('GameCollectionExporter', () {
    const exporter = GameCollectionExporter();

    test('names its category and the two label keys', () {
      expect(exporter.key, 'gameCollection');
      expect(exporter.categoryNameKey, 'collectionExportName');
      expect(exporter.descriptionKey, 'collectionExportDescription');
    });

    test('returns null when the server has no collection repository', () async {
      expect(await exporter.export(server), isNull);
    });

    test('an empty collection exports an empty entries list', () async {
      container.registerSingleton<GameCollectionRepository>(repository);
      rows(const []);

      final export = await exporter.export(server);

      expect(export!.data, {'entries': <Object?>[]});
    });

    test('an entry carries exactly the locked keys', () async {
      container.registerSingleton<GameCollectionRepository>(repository);
      rows([listItem('a')]);

      final export = await exporter.export(server);

      final entries = export!.data['entries']! as List<Object?>;
      final entry = entries.single! as Map<String, Object?>;
      expect(entry.keys.toSet(), _lockedKeys);
      expect(entry.keys.toList(), _lockedKeys.toList());
    });

    test('values are projected from the row', () async {
      container.registerSingleton<GameCollectionRepository>(repository);
      // The same instant as 2026-01-02T03:04:05Z, held as a local time.
      final created = DateTime.utc(2026, 1, 2, 3, 4, 5).toLocal();
      expect(created.isUtc, isFalse);
      final base = listItem(
        'a',
        title: 'Azul',
        quantity: 2,
        rating: 9,
        favorite: true,
      );
      rows([
        base.copyWith(
          entry: base.entry.copyWith(
            createdAt: created,
            comment: 'Great',
            playAgain: true,
            playCount: 4,
          ),
        ),
      ]);

      final export = await exporter.export(server);

      final entry =
          (export!.data['entries']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(entry, {
        'gameId': 'g-a',
        'platformGameId': 'pg-a',
        'title': 'Azul',
        'platformName': 'Board game',
        'medium': 'Physical',
        'quantity': 2,
        'copies': <Object?>[],
        'rating': 9,
        'comment': 'Great',
        'playAgain': true,
        'favorite': true,
        'playCount': 4,
        'lastPlayed': null,
        'createdAt': '2026-01-02T03:04:05.000Z',
        'updatedAt': '2026-01-01T00:00:00.000Z',
      });
    });

    test('lastPlayed is exported as a UTC instant when set', () async {
      container.registerSingleton<GameCollectionRepository>(repository);
      rows([listItem('a', lastPlayed: DateTime.utc(2026, 3, 4, 5, 6, 7))]);

      final export = await exporter.export(server);

      final entry =
          (export!.data['entries']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(entry['lastPlayed'], '2026-03-04T05:06:07.000Z');
    });

    test('an unsynced entry is included', () async {
      container.registerSingleton<GameCollectionRepository>(repository);
      final base = listItem('a');
      rows([
        base.copyWith(
          entry: base.entry.copyWith(isLocalOnly: true, isDirty: true),
        ),
      ]);

      final export = await exporter.export(server);

      final entry =
          (export!.data['entries']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(entry['gameId'], 'g-a');
      expect(entry.containsKey('isLocalOnly'), isFalse);
      expect(entry.containsKey('isDirty'), isFalse);
    });

    group('copies', () {
      Map<String, Object?> exportedEntry(UserDataExport? export) =>
          (export!.data['entries']! as List<Object?>).single!
              as Map<String, Object?>;

      List<Map<String, Object?>> exportedCopies(UserDataExport? export) => [
        for (final copy in exportedEntry(export)['copies']! as List<Object?>)
          copy! as Map<String, Object?>,
      ];

      const copyKeys = [
        'id',
        'release',
        'condition',
        'acquiredOn',
        'acquiredFrom',
        'pricePaid',
        'currentValue',
        'note',
        'createdAt',
      ];

      test('exports each owned copy, unknown fields as null, and no removed '
          'one', () async {
        container.registerSingleton<GameCollectionRepository>(repository);
        rows([listItem('a', quantity: 2)]);
        when(() => repository.watchCopies('a')).thenAnswer((_) {
          calls.add('copies a');
          return Stream.value([
            CollectionCopy(
              id: 'c-1',
              release: const CopyRelease(
                id: 'r-1',
                editionName: 'Second edition',
                releaseYear: 2019,
              ),
              condition: GameCondition.likeNew,
              acquiredOn: PartialDate.month(2019, 3),
              acquiredFrom: 'A friend',
              pricePaid: const Money(amount: 4999, currency: 'USD'),
              currentValue: const Money(amount: 6000, currency: 'EUR'),
              note: '**Signed**',
              createdAt: DateTime.utc(2026, 2, 3, 4, 5, 6).toLocal(),
              // The device's own, and not the user's data: not exported.
              clientRequestId: 'key-1',
            ),
            const CollectionCopy(id: 'c-2'),
            // The repository's watch does not list these; an exporter that
            // trusted every copy it was handed would export them.
            CollectionCopy(id: 'c-removed', removedAt: DateTime.utc(2026, 3)),
            CollectionCopy(
              id: 'c-taken-back',
              retractedAt: DateTime.utc(2026, 3),
            ),
          ]);
        });

        final export = await exporter.export(server);

        expect(calls, ['read', 'copies a']);
        final copies = exportedCopies(export);
        expect([for (final copy in copies) copy['id']], ['c-1', 'c-2']);
        expect(copies.first.keys.toList(), copyKeys);
        expect(copies.first, {
          'id': 'c-1',
          'release': {
            'id': 'r-1',
            'editionName': 'Second edition',
            'releaseYear': 2019,
          },
          'condition': 'LikeNew',
          'acquiredOn': '2019-03',
          'acquiredFrom': 'A friend',
          'pricePaid': {'amount': 4999, 'currency': 'USD'},
          'currentValue': {'amount': 6000, 'currency': 'EUR'},
          'note': '**Signed**',
          'createdAt': '2026-02-03T04:05:06.000Z',
        });
        expect(copies.last.keys.toList(), copyKeys);
        expect(copies.last, {
          'id': 'c-2',
          'release': null,
          'condition': null,
          'acquiredOn': null,
          'acquiredFrom': null,
          'pricePaid': null,
          'currentValue': null,
          'note': null,
          'createdAt': null,
        });
      });

      test('a release with no edition name or year keeps the keys as '
          'null', () async {
        container.registerSingleton<GameCollectionRepository>(repository);
        rows([listItem('a')]);
        when(() => repository.watchCopies('a')).thenAnswer(
          (_) => Stream.value(const [
            CollectionCopy(
              id: 'c-1',
              release: CopyRelease(id: 'r-1'),
            ),
          ]),
        );

        final export = await exporter.export(server);

        expect(exportedCopies(export).single['release'], {
          'id': 'r-1',
          'editionName': null,
          'releaseYear': null,
        });
      });

      test("a date is its own precision, and quantity stays the entry's "
          'own', () async {
        container.registerSingleton<GameCollectionRepository>(repository);
        rows([listItem('a', quantity: 3)]);
        when(() => repository.watchCopies('a')).thenAnswer(
          (_) => Stream.value([
            CollectionCopy(id: 'c-1', acquiredOn: PartialDate.year(2019)),
            CollectionCopy(id: 'c-2', acquiredOn: PartialDate.day(2019, 3, 2)),
          ]),
        );

        final export = await exporter.export(server);

        expect(exportedEntry(export)['quantity'], 3);
        expect(
          [for (final copy in exportedCopies(export)) copy['acquiredOn']],
          ['2019', '2019-03-02'],
        );
      });

      test('each entry gets its own copies', () async {
        container.registerSingleton<GameCollectionRepository>(repository);
        rows([listItem('a'), listItem('b')]);
        when(() => repository.watchCopies('b')).thenAnswer(
          (_) => Stream.value(const [CollectionCopy(id: 'c-b')]),
        );

        final export = await exporter.export(server);

        final entries = [
          for (final entry in export!.data['entries']! as List<Object?>)
            entry! as Map<String, Object?>,
        ];
        expect(entries.map((entry) => entry['copies']), [
          <Object?>[],
          [containsPair('id', 'c-b')],
        ]);
      });

      test('over the real repository, leaves out a removed copy and a removed '
          'entry', () async {
        final db = inMemoryServerDatabase();
        addTearDown(db.close);
        const userId = 'user-abc';
        const clock = LocalClockService();
        final real = GameCollectionRepositoryImpl(
          db: db,
          syncQueue: SyncQueueRepositoryImpl(db, clock, userId: userId),
          currentUserId: userId,
          clock: clock,
        );
        await GameRepositoryImpl(db, userId: userId).cachePlatformGameSummaries(
          const [
            PlatformGameSummary(
              id: 'pg-1',
              platformId: 'plat-1',
              platformName: 'Board game',
              game: GameSummary(id: 'g-1', title: 'Wingspan'),
            ),
          ],
        );
        CollectionEntrySnapshot snapshot(
          String id,
          GameMedium medium,
          List<String> copyIds,
        ) => CollectionEntrySnapshot(
          entry: GameCollection(
            id: id,
            userId: userId,
            platformGameId: 'pg-1',
            medium: medium,
            quantity: copyIds.length,
            createdAt: DateTime.utc(2026),
            updatedAt: DateTime.utc(2026),
          ),
          copies: [for (final copyId in copyIds) CollectionCopy(id: copyId)],
        );
        await real.mergeFromServer([
          snapshot('gc-1', GameMedium.physical, ['copy-1', 'copy-2', 'copy-3']),
          snapshot('gc-2', GameMedium.digital, ['copy-d']),
        ], removalsSince: await real.removalMark());
        await real.removeCopy(
          collectionId: 'gc-1',
          copyId: 'copy-2',
          removedOn: PartialDate.year(2026),
        );
        await real.removeFromCollection('gc-2');
        container.registerSingleton<GameCollectionRepository>(real);

        final export = await exporter.export(server);

        final entries = [
          for (final entry in export!.data['entries']! as List<Object?>)
            entry! as Map<String, Object?>,
        ];
        expect(entries, hasLength(1));
        expect(entries.single['quantity'], 2);
        expect(
          [
            for (final copy in entries.single['copies']! as List<Object?>)
              (copy! as Map<String, Object?>)['id'],
          ],
          ['copy-1', 'copy-3'],
        );
      });

      group('confirmed needs every entry to list the copies it counts', () {
        setUp(() {
          container.registerSingleton<GameCollectionRepository>(repository);
          registerStatus().finished(CollectionHydrateOutcome.complete);
        });

        void copiesOf(String id, int count) {
          when(() => repository.watchCopies(id)).thenAnswer(
            (_) => Stream.value([
              for (var n = 1; n <= count; n++) CollectionCopy(id: '$id-$n'),
            ]),
          );
        }

        test('two counted and none listed is unconfirmed', () async {
          rows([listItem('a', quantity: 2)]);
          copiesOf('a', 0);

          expect((await exporter.export(server))!.confirmed, isFalse);
        });

        test('two counted and one listed is unconfirmed', () async {
          rows([listItem('a', quantity: 2)]);
          copiesOf('a', 1);

          expect((await exporter.export(server))!.confirmed, isFalse);
        });

        test('two counted and two listed is confirmed', () async {
          rows([listItem('a', quantity: 2)]);
          copiesOf('a', 2);

          expect((await exporter.export(server))!.confirmed, isTrue);
        });

        test('one short entry among whole ones is enough', () async {
          rows([
            listItem('a', quantity: 2),
            listItem('b', quantity: 2),
            listItem('c'),
          ]);
          copiesOf('a', 2);
          copiesOf('b', 1);
          copiesOf('c', 1);

          expect((await exporter.export(server))!.confirmed, isFalse);
        });

        test('a removed copy is not one the entry lists', () async {
          rows([listItem('a', quantity: 2)]);
          when(() => repository.watchCopies('a')).thenAnswer(
            (_) => Stream.value([
              const CollectionCopy(id: 'a-1'),
              CollectionCopy(id: 'a-2', removedAt: DateTime.utc(2026, 3)),
            ]),
          );

          expect((await exporter.export(server))!.confirmed, isFalse);
        });

        test('an empty collection is confirmed', () async {
          rows(const []);

          expect((await exporter.export(server))!.confirmed, isTrue);
        });
      });

      test('a copy read that fails fails the export', () async {
        container.registerSingleton<GameCollectionRepository>(repository);
        rows([listItem('a')]);
        when(
          () => repository.watchCopies('a'),
        ).thenAnswer((_) => Stream.error(StateError('copies')));

        await expectLater(exporter.export(server), throwsStateError);
      });

      test('a copy read that closes without a value fails the '
          'export', () async {
        container.registerSingleton<GameCollectionRepository>(repository);
        rows([listItem('a')]);
        when(
          () => repository.watchCopies('a'),
        ).thenAnswer((_) => const Stream.empty());

        await expectLater(exporter.export(server), throwsStateError);
      });
    });

    group('confirmed only when the last pass refreshed', () {
      setUp(() {
        container.registerSingleton<GameCollectionRepository>(repository);
        rows(const []);
      });

      test('refreshed', () async {
        registerStatus().finished(CollectionHydrateOutcome.complete);

        expect((await exporter.export(server))!.confirmed, isTrue);
      });

      test('failed', () async {
        registerStatus().finished(CollectionHydrateOutcome.failed);

        expect((await exporter.export(server))!.confirmed, isFalse);
      });

      test('idle', () async {
        registerStatus();

        expect((await exporter.export(server))!.confirmed, isFalse);
      });

      test('no status registered', () async {
        expect((await exporter.export(server))!.confirmed, isFalse);
      });

      group('as it read before the rows', () {
        void passDuringRead(void Function() pass) {
          when(() => repository.watchCollectionListItems()).thenAnswer((_) {
            calls.add('read');
            pass();
            return Stream.value(const []);
          });
        }

        test('a pass that lands during the read does not confirm rows '
            'read before it', () async {
          final status = registerStatus()
            ..finished(CollectionHydrateOutcome.failed);
          passDuringRead(() {
            status
              ..started()
              ..finished(CollectionHydrateOutcome.complete);
          });

          final export = await exporter.export(server);

          expect(calls, ['read']);
          expect(status.state, HydrationState.refreshed);
          expect(export!.confirmed, isFalse);
        });

        test('a pass that starts during the read does not unconfirm rows a '
            'recent one landed', () async {
          final status = registerStatus()
            ..finished(CollectionHydrateOutcome.complete);
          passDuringRead(status.started);

          final export = await exporter.export(server);

          expect(calls, ['read']);
          expect(status.state, HydrationState.running);
          expect(export!.confirmed, isTrue);
        });
      });
    });

    test('waits for a running pass before reading', () async {
      container.registerSingleton<GameCollectionRepository>(repository);
      rows(const []);
      final status = registerStatus()..started();

      final pending = exporter.export(server);
      await pumpEventQueue();
      expect(calls, isEmpty);

      status.finished(CollectionHydrateOutcome.complete);
      final export = await pending;

      expect(calls, ['read']);
      expect(export!.confirmed, isTrue);
    });

    test('refresh runs the refresher first', () async {
      container.registerSingleton<GameCollectionRepository>(repository);
      rows(const []);
      container.registerSingleton<GameCollectionRefresher>(
        GameCollectionRefresher(() async => calls.add('refresh')),
      );

      await exporter.export(server, refresh: true);
      expect(calls, ['refresh', 'read']);

      calls.clear();
      await exporter.export(server);
      expect(calls, ['read']);
    });

    group('a last pass older than the window', () {
      late DateTime clock;
      late GameCollectionHydrationStatus status;

      setUp(() {
        container.registerSingleton<GameCollectionRepository>(repository);
        rows(const []);
        clock = DateTime.utc(2026, 11, 15, 12);
        status = registerStatus(now: () => clock)
          ..started()
          ..finished(CollectionHydrateOutcome.complete);
        clock = clock.add(GameCollectionHydrateInstaller.staleAfter);
      });

      void refresher(CollectionHydrateOutcome outcome) {
        container.registerSingleton<GameCollectionRefresher>(
          GameCollectionRefresher(() async {
            calls.add('refresh');
            status
              ..started()
              ..finished(outcome);
          }),
        );
      }

      test('is refreshed first, and a pass that lands confirms', () async {
        refresher(CollectionHydrateOutcome.complete);

        final export = await exporter.export(server);

        expect(calls, ['refresh', 'read']);
        expect(export!.confirmed, isTrue);
      });

      test('a refresh that fails leaves it unconfirmed', () async {
        refresher(CollectionHydrateOutcome.failed);

        final export = await exporter.export(server);

        expect(calls, ['refresh', 'read']);
        expect(export!.confirmed, isFalse);
      });

      test('with no refresher, is unconfirmed', () async {
        final export = await exporter.export(server);

        expect(calls, ['read']);
        expect(export!.confirmed, isFalse);
      });

      test('one just inside the window is neither refreshed nor '
          'unconfirmed', () async {
        refresher(CollectionHydrateOutcome.complete);
        clock = clock.subtract(const Duration(seconds: 1));

        final export = await exporter.export(server);

        expect(calls, ['read']);
        expect(export!.confirmed, isTrue);
      });
    });

    group('the wait for a pass ends after passWait', () {
      const short = GameCollectionExporter(
        passWait: Duration(milliseconds: 20),
      );

      setUp(() {
        container.registerSingleton<GameCollectionRepository>(repository);
        rows(const []);
      });

      test(
        'a running pass that does not finish leaves it unconfirmed',
        () async {
          registerStatus().started();

          final export = await short.export(server);

          expect(calls, ['read']);
          expect(export!.confirmed, isFalse);
        },
        timeout: const Timeout(Duration(seconds: 2)),
      );

      test(
        'a refresh that does not finish leaves it unconfirmed',
        () async {
          final status = registerStatus()
            ..finished(CollectionHydrateOutcome.complete);
          final never = Completer<void>();
          container.registerSingleton<GameCollectionRefresher>(
            GameCollectionRefresher(() {
              status.started();
              return never.future;
            }),
          );

          final export = await short.export(server, refresh: true);

          expect(calls, ['read']);
          expect(export!.confirmed, isFalse);
        },
        timeout: const Timeout(Duration(seconds: 2)),
      );

      test(
        'a pass given up on that lands during the read leaves it '
        'unconfirmed',
        () async {
          final status = registerStatus()..started();
          // The read the give-up starts outlasts the pass: the rows it
          // returns may predate what the pass lands.
          when(() => repository.watchCollectionListItems()).thenAnswer((_) {
            calls.add('read');
            status.finished(CollectionHydrateOutcome.complete);
            return Stream.value(const []);
          });

          final export = await short.export(server);

          expect(calls, ['read']);
          expect(status.state, HydrationState.refreshed);
          expect(export!.confirmed, isFalse);
        },
        timeout: const Timeout(Duration(seconds: 2)),
      );
    });

    test(
      'a status that closes while waiting does not hang',
      () async {
        container.registerSingleton<GameCollectionRepository>(repository);
        rows(const []);
        final status = GameCollectionHydrationStatus()..started();
        container.registerSingleton<GameCollectionHydrationStatus>(status);

        final pending = exporter.export(server);
        await pumpEventQueue();
        await status.close();

        final export = await pending;
        expect(export!.confirmed, isFalse);
      },
      timeout: const Timeout(Duration(seconds: 2)),
    );

    test(
      'a repository whose stream closes without a value fails the export',
      () async {
        container.registerSingleton<GameCollectionRepository>(repository);
        when(
          () => repository.watchCollectionListItems(),
        ).thenAnswer((_) => const Stream.empty());

        await expectLater(exporter.export(server), throwsStateError);
      },
    );
  });
}
