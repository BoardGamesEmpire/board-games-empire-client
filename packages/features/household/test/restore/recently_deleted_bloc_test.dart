import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:mocktail/mocktail.dart';
import 'package:network_interface/network_interface.dart';

import '../support/fake_restorable_households.dart';

/// Lets every pending microtask and zero-delay timer run.
Future<void> _settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late MockHouseholdRemote remote;
  late int refreshes;
  late bool live;

  setUp(() {
    remote = MockHouseholdRemote();
    refreshes = 0;
    live = true;
  });

  /// Answers the restorable list with [rows] on page 1, and [more] on
  /// page 2.
  void listing(
    List<RestorableHousehold> rows, {
    List<RestorableHousehold>? more,
    int limit = 25,
  }) {
    when(
      () => remote.fetchRestorableHouseholds(limit: limit),
    ).thenAnswer(
      (_) async => restorablePage(rows, limit: limit, hasMore: more != null),
    );
    if (more != null) {
      when(
        () => remote.fetchRestorableHouseholds(page: 2, limit: limit),
      ).thenAnswer((_) async => restorablePage(more, page: 2, limit: limit));
    }
  }

  RecentlyDeletedBloc build({int pageSize = 25}) => RecentlyDeletedBloc(
    remote: remote,
    restorer: HouseholdRestorer(
      remote: remote,
      onChanged: () async => refreshes++,
      sessionIsLive: () => live,
    ),
    pageSize: pageSize,
  );

  RecentlyDeletedReady ready(RecentlyDeletedBloc bloc) =>
      bloc.state as RecentlyDeletedReady;

  List<String> ids(RecentlyDeletedBloc bloc) => [
    for (final row in ready(bloc).rows) row.household.household.id,
  ];

  group('reading', () {
    blocTest<RecentlyDeletedBloc, RecentlyDeletedState>(
      'reads page 1 when it opens, newest first as the server lists them',
      setUp: () => listing([restorable('h_2'), restorable('h_1')]),
      build: build,
      act: (bloc) => bloc.add(const RecentlyDeletedLoadRequested()),
      expect: () => [
        const RecentlyDeletedLoading(),
        isA<RecentlyDeletedReady>()
            .having(
              (s) => [for (final r in s.rows) r.household.household.id],
              'rows',
              ['h_2', 'h_1'],
            )
            .having((s) => s.hasMore, 'hasMore', isFalse),
      ],
      verify: (_) => verify(
        () => remote.fetchRestorableHouseholds(limit: 25),
      ).called(1),
    );

    test('Show more reads the next page and adds it below', () async {
      listing(
        [restorable('h_3'), restorable('h_2')],
        more: [restorable('h_1')],
        limit: 2,
      );
      final bloc = build(pageSize: 2)
        ..add(const RecentlyDeletedLoadRequested());
      addTearDown(bloc.close);
      await _settle();
      expect(ready(bloc).hasMore, isTrue);

      bloc.add(const RecentlyDeletedMoreRequested());
      await _settle();

      expect(ids(bloc), ['h_3', 'h_2', 'h_1']);
      expect(ready(bloc).hasMore, isFalse);
      verify(() => remote.fetchRestorableHouseholds(page: 2, limit: 2))
          .called(1);
    });

    blocTest<RecentlyDeletedBloc, RecentlyDeletedState>(
      'a read nothing answered is offline, never empty',
      setUp: () => when(
        () => remote.fetchRestorableHouseholds(limit: 25),
      ).thenThrow(noAnswer),
      build: build,
      act: (bloc) => bloc.add(const RecentlyDeletedLoadRequested()),
      expect: () => const [
        RecentlyDeletedLoading(),
        RecentlyDeletedOffline(),
      ],
    );

    blocTest<RecentlyDeletedBloc, RecentlyDeletedState>(
      'a read the server answered with an error has failed',
      setUp: () => when(
        () => remote.fetchRestorableHouseholds(limit: 25),
      ).thenThrow(serverError),
      build: build,
      act: (bloc) => bloc.add(const RecentlyDeletedLoadRequested()),
      expect: () => const [
        RecentlyDeletedLoading(),
        RecentlyDeletedFailed(),
      ],
    );

    blocTest<RecentlyDeletedBloc, RecentlyDeletedState>(
      'an empty list online is empty',
      setUp: () => listing(const []),
      build: build,
      act: (bloc) => bloc.add(const RecentlyDeletedLoadRequested()),
      expect: () => [
        const RecentlyDeletedLoading(),
        isA<RecentlyDeletedReady>().having((s) => s.rows, 'rows', isEmpty),
      ],
    );

    test('reading again after going offline shows the list', () async {
      when(
        () => remote.fetchRestorableHouseholds(limit: 25),
      ).thenThrow(noAnswer);
      final bloc = build()..add(const RecentlyDeletedLoadRequested());
      addTearDown(bloc.close);
      await _settle();
      expect(bloc.state, const RecentlyDeletedOffline());

      listing([restorable('h_1')]);
      bloc.add(const RecentlyDeletedLoadRequested());
      await _settle();

      expect(ids(bloc), ['h_1']);
    });

    test('a Show more that failed keeps the rows and says it failed, until '
        'More is asked for again', () async {
      listing(
        [restorable('h_3'), restorable('h_2')],
        more: [restorable('h_1')],
        limit: 2,
      );
      final page2 = Completer<PaginatedResult<RestorableHousehold>>();
      when(
        () => remote.fetchRestorableHouseholds(page: 2, limit: 2),
      ).thenThrow(serverError);
      final bloc = build(pageSize: 2)
        ..add(const RecentlyDeletedLoadRequested());
      addTearDown(bloc.close);
      await _settle();

      bloc.add(const RecentlyDeletedMoreRequested());
      await _settle();

      expect(ids(bloc), ['h_3', 'h_2']);
      expect(ready(bloc).hasMore, isTrue);
      expect(ready(bloc).loadingMore, isFalse);
      expect(ready(bloc).moreFailed, isTrue);

      when(
        () => remote.fetchRestorableHouseholds(page: 2, limit: 2),
      ).thenAnswer((_) => page2.future);
      bloc.add(const RecentlyDeletedMoreRequested());
      await _settle();
      expect(ready(bloc).loadingMore, isTrue);
      expect(ready(bloc).moreFailed, isFalse);

      page2.complete(restorablePage([restorable('h_1')], page: 2, limit: 2));
      await _settle();
      expect(ids(bloc), ['h_3', 'h_2', 'h_1']);
      expect(ready(bloc).moreFailed, isFalse);
    });

    test('reading the list again clears a Show more that failed', () async {
      listing(
        [restorable('h_3'), restorable('h_2')],
        more: [restorable('h_1')],
        limit: 2,
      );
      when(
        () => remote.fetchRestorableHouseholds(page: 2, limit: 2),
      ).thenThrow(serverError);
      final bloc = build(pageSize: 2)
        ..add(const RecentlyDeletedLoadRequested());
      addTearDown(bloc.close);
      await _settle();
      bloc.add(const RecentlyDeletedMoreRequested());
      await _settle();
      expect(ready(bloc).moreFailed, isTrue);

      bloc.add(const RecentlyDeletedLoadRequested());
      await _settle();

      expect(ready(bloc).moreFailed, isFalse);
    });
  });

  group('restoring', () {
    /// Two rows read, with the restore of h_1 answering [answer].
    Future<RecentlyDeletedBloc> opened(
      Future<void> Function() answer,
    ) async {
      listing([
        restorable('h_1', name: 'Sunday Crew'),
        restorable('h_2'),
      ]);
      when(() => remote.restoreHousehold('h_1')).thenAnswer((_) => answer());
      final bloc = build()..add(const RecentlyDeletedLoadRequested());
      addTearDown(bloc.close);
      await _settle();
      return bloc;
    }

    test('the row is busy while its restore is on its way', () async {
      final answer = Completer<void>();
      final bloc = await opened(() => answer.future);

      bloc.add(const RecentlyDeletedRestoreRequested('h_1'));
      await _settle();

      expect(ready(bloc).busy, {'h_1'});
      expect(ids(bloc), ['h_1', 'h_2']);
      answer.complete();
      await _settle();
      expect(ready(bloc).busy, isEmpty);
    });

    for (final (answer, result) in [
      (
        () async {},
        HouseholdRestoreResult.restored,
      ),
      (
        () async => throw const HouseholdAlreadyLiveException(
          'live',
          statusCode: 409,
        ),
        HouseholdRestoreResult.alreadyLive,
      ),
    ]) {
      test('${result.name} drops the row, says it is done and reads the '
          'household list again', () async {
        final bloc = await opened(answer);

        bloc.add(const RecentlyDeletedRestoreRequested('h_1'));
        await _settle();

        expect(ids(bloc), ['h_2']);
        expect(ready(bloc).outcome?.result, result);
        expect(ready(bloc).outcome?.name, 'Sunday Crew');
        expect(refreshes, 1);
      });
    }

    test('gone drops the row and says it can no longer be restored', () async {
      final bloc = await opened(
        () async =>
            throw const HouseholdNotFoundException('gone', statusCode: 404),
      );

      bloc.add(const RecentlyDeletedRestoreRequested('h_1'));
      await _settle();

      expect(ids(bloc), ['h_2']);
      expect(ready(bloc).outcome?.result, HouseholdRestoreResult.gone);
      expect(refreshes, 0);
    });

    for (final (error, result) in [
      (noAnswer, HouseholdRestoreResult.offline),
      (serverError, HouseholdRestoreResult.failed),
    ]) {
      test('${result.name} keeps the row and says so', () async {
        final bloc = await opened(() async => throw error);

        bloc.add(const RecentlyDeletedRestoreRequested('h_1'));
        await _settle();

        expect(ids(bloc), ['h_1', 'h_2']);
        expect(ready(bloc).busy, isEmpty);
        expect(ready(bloc).outcome?.result, result);
        expect(ready(bloc).outcome?.name, 'Sunday Crew');
      });
    }

    test('one request per row at a time', () async {
      final answer = Completer<void>();
      final bloc = await opened(() => answer.future);

      bloc
        ..add(const RecentlyDeletedRestoreRequested('h_1'))
        ..add(const RecentlyDeletedRestoreRequested('h_1'));
      await _settle();
      answer.complete();
      await _settle();

      verify(() => remote.restoreHousehold('h_1')).called(1);
      expect(ids(bloc), ['h_2']);
    });

    test('the bloc itself sends one request per row at a time: a second '
        'press while one is on its way is dropped, not joined', () async {
      // The restorer answers a second call for the same household with the
      // first one's future, so a remote count can't tell whether the bloc
      // asked twice. Each request the bloc makes says its own answer, so
      // the answers can.
      final answer = Completer<void>();
      final bloc = await opened(() => answer.future);
      final answers = <RecentlyDeletedOutcome?>[];
      final listening = bloc.restoreAnswers.listen(answers.add);
      addTearDown(listening.cancel);

      bloc.add(const RecentlyDeletedRestoreRequested('h_1'));
      await _settle();
      bloc.add(const RecentlyDeletedRestoreRequested('h_1'));
      await _settle();
      answer.complete();
      await _settle();

      expect(answers, hasLength(1));
      expect(refreshes, 1);
    });

    test('each answer is a new outcome, so the same answer twice is said '
        'twice', () async {
      final bloc = await opened(() async => throw noAnswer);

      bloc.add(const RecentlyDeletedRestoreRequested('h_1'));
      await _settle();
      final first = ready(bloc).outcome;
      bloc.add(const RecentlyDeletedRestoreRequested('h_1'));
      await _settle();

      expect(ready(bloc).outcome, isNot(same(first)));
      expect(ready(bloc).outcome?.result, HouseholdRestoreResult.offline);
    });

    test('a session that ended says nothing and keeps the row', () async {
      final bloc = await opened(() async {});
      live = false;

      bloc.add(const RecentlyDeletedRestoreRequested('h_1'));
      await _settle();

      expect(ids(bloc), ['h_1', 'h_2']);
      expect(ready(bloc).busy, isEmpty);
      expect(ready(bloc).outcome, isNull);
      verifyNever(() => remote.restoreHousehold(any()));
    });

    test('a row not listed restores nothing', () async {
      final bloc = await opened(() async {});

      bloc.add(const RecentlyDeletedRestoreRequested('h_9'));
      await _settle();

      verifyNever(() => remote.restoreHousehold(any()));
    });

    test('Dismiss clears the outcome', () async {
      final bloc = await opened(() async {});
      bloc.add(const RecentlyDeletedRestoreRequested('h_1'));
      await _settle();

      bloc.add(const RecentlyDeletedOutcomeDismissed());
      await _settle();

      expect(ready(bloc).outcome, isNull);
    });

    /// h_1 and h_2 read with more on the server, both restoring, and a More
    /// asked for meanwhile. h_1's restore lands first and the list is read
    /// again, a read that [fails]. Answers the bloc and h_2's restore.
    Future<(RecentlyDeletedBloc, Completer<void>)> readAgainFails(
      Object fails,
    ) async {
      listing(
        [restorable('h_1', name: 'Sunday Crew'), restorable('h_2')],
        more: [restorable('h_3')],
        limit: 2,
      );
      final first = Completer<void>();
      final second = Completer<void>();
      when(() => remote.restoreHousehold('h_1')).thenAnswer(
        (_) => first.future,
      );
      when(() => remote.restoreHousehold('h_2')).thenAnswer(
        (_) => second.future,
      );
      when(
        () => remote.fetchRestorableHouseholds(page: 2, limit: 2),
      ).thenAnswer(
        (_) => Completer<PaginatedResult<RestorableHousehold>>().future,
      );
      final bloc = build(pageSize: 2)
        ..add(const RecentlyDeletedLoadRequested());
      addTearDown(bloc.close);
      await _settle();
      bloc
        ..add(const RecentlyDeletedRestoreRequested('h_1'))
        ..add(const RecentlyDeletedRestoreRequested('h_2'))
        ..add(const RecentlyDeletedMoreRequested());
      await _settle();

      when(() => remote.fetchRestorableHouseholds(limit: 2)).thenThrow(fails);
      first.complete();
      await _settle();
      return (bloc, second);
    }

    test('an answer that lands after a read failed and took the rows away is '
        'still said, on the failed read', () async {
      final (bloc, second) = await readAgainFails(serverError);
      expect(bloc.state, isA<RecentlyDeletedFailed>());
      // What h_1's restore answered still shows on the failed read.
      expect(bloc.state.outcome?.result, HouseholdRestoreResult.restored);
      expect(bloc.state.outcome?.name, 'Sunday Crew');

      second.completeError(serverError);
      await _settle();

      expect(bloc.state, isA<RecentlyDeletedFailed>());
      expect(bloc.state.outcome?.result, HouseholdRestoreResult.failed);
      expect(bloc.state.outcome?.name, 'Household h_2');
    });

    test('an answer that lands after a read got no answer is said on the '
        'offline page, and Dismiss clears it there', () async {
      final (bloc, second) = await readAgainFails(noAnswer);

      second.completeError(noAnswer);
      await _settle();
      expect(bloc.state, isA<RecentlyDeletedOffline>());
      expect(bloc.state.outcome?.result, HouseholdRestoreResult.offline);

      bloc.add(const RecentlyDeletedOutcomeDismissed());
      await _settle();

      expect(bloc.state, const RecentlyDeletedOffline());
    });

    test('an outcome stays through the read Try again starts', () async {
      final (bloc, second) = await readAgainFails(serverError);
      final outcome = bloc.state.outcome;
      expect(outcome, isNotNull);

      final read = Completer<PaginatedResult<RestorableHousehold>>();
      when(
        () => remote.fetchRestorableHouseholds(limit: 2),
      ).thenAnswer((_) => read.future);
      bloc.add(const RecentlyDeletedLoadRequested());
      await _settle();

      expect(bloc.state, isA<RecentlyDeletedLoading>());
      expect(bloc.state.outcome, same(outcome));
      read.complete(restorablePage([restorable('h_2')], limit: 2));
      await _settle();
      expect(ready(bloc).outcome, same(outcome));
      second.complete();
      await _settle();
    });

    test('restoring the last row shown, with more on the server, reads on '
        'rather than saying there is nothing', () async {
      when(
        () => remote.fetchRestorableHouseholds(limit: 1),
      ).thenAnswer(
        (_) async => restorablePage(
          [restorable('h_2')],
          limit: 1,
          hasMore: true,
        ),
      );
      when(
        () => remote.restoreHousehold('h_2'),
      ).thenAnswer((_) async {});
      final bloc = build(pageSize: 1)
        ..add(const RecentlyDeletedLoadRequested());
      addTearDown(bloc.close);
      await _settle();

      // The server's list moves up: the next row is now on page 1.
      when(
        () => remote.fetchRestorableHouseholds(limit: 1),
      ).thenAnswer(
        (_) async => restorablePage([restorable('h_1')], limit: 1),
      );
      bloc.add(const RecentlyDeletedRestoreRequested('h_2'));
      await _settle();

      expect(ids(bloc), ['h_1']);
    });
  });

  test('rows are read and restored through the household client only: '
      'nothing is written to the household cache (#413)', () async {
    // The bloc takes no repository at all. The client is asked for the list
    // and the restore, and for nothing else; the restore's refresh is the
    // restorer's, which reads the households the server says are live.
    listing([restorable('h_1')]);
    when(
      () => remote.restoreHousehold('h_1'),
    ).thenAnswer((_) async {});
    final bloc = build()..add(const RecentlyDeletedLoadRequested());
    addTearDown(bloc.close);
    await _settle();
    bloc.add(const RecentlyDeletedRestoreRequested('h_1'));
    await _settle();

    verify(() => remote.fetchRestorableHouseholds(limit: 25)).called(1);
    verify(() => remote.restoreHousehold('h_1')).called(1);
    verifyNoMoreInteractions(remote);
  });
}
