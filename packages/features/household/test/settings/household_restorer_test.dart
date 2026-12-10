import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

class MockHouseholdRemote extends Mock implements HouseholdRemoteDataSource {}

class MockBgeLogger extends Mock implements BgeLogger {}

final _household = Household(
  id: 'h-1',
  name: 'Sunday Crew',
  createdAt: DateTime.utc(2026, 10),
  updatedAt: DateTime.utc(2026, 10),
);

void main() {
  late MockHouseholdRemote remote;
  late MockBgeLogger logger;
  late int changes;
  late bool live;

  setUp(() {
    remote = MockHouseholdRemote();
    logger = MockBgeLogger();
    changes = 0;
    live = true;
  });

  HouseholdRestorer build() => HouseholdRestorer(
    remote: remote,
    onChanged: () async => changes++,
    sessionIsLive: () => live,
    logger: logger,
  );

  group('HouseholdRestorer', () {
    test('a 200 is restored, and the household list is read again', () async {
      when(
        () => remote.restoreHousehold('h-1'),
      ).thenAnswer((_) async => _household);

      expect(await build().restore('h-1'), HouseholdRestoreResult.restored);
      await pumpEventQueue();

      expect(changes, 1);
    });

    test(
      'a household already live is done, and the list is read again',
      () async {
        when(() => remote.restoreHousehold('h-1')).thenThrow(
          const HouseholdAlreadyLiveException('live', statusCode: 409),
        );

        expect(
          await build().restore('h-1'),
          HouseholdRestoreResult.alreadyLive,
        );
        await pumpEventQueue();

        expect(changes, 1);
      },
    );

    test('a household that can no longer be restored is gone, with no '
        'refresh', () async {
      when(() => remote.restoreHousehold('h-1')).thenThrow(
        const HouseholdNotFoundException('gone', statusCode: 404),
      );

      expect(await build().restore('h-1'), HouseholdRestoreResult.gone);
      await pumpEventQueue();

      expect(changes, 0);
    });

    test('no answer reads as offline, with no refresh', () async {
      when(
        () => remote.restoreHousehold('h-1'),
      ).thenThrow(const HouseholdRemoteTransientException('down'));

      expect(await build().restore('h-1'), HouseholdRestoreResult.offline);
      await pumpEventQueue();

      expect(changes, 0);
    });

    test('a server error, or any answer with a status, reads as failed, '
        'with no refresh', () async {
      for (final status in [503, 500, 429, 401]) {
        when(() => remote.restoreHousehold('h-1')).thenThrow(
          HouseholdRemoteTransientException('busy', statusCode: status),
        );

        expect(
          await build().restore('h-1'),
          HouseholdRestoreResult.failed,
          reason: '$status',
        );
      }
      await pumpEventQueue();

      expect(changes, 0);
    });

    test('any other error reads as failed', () async {
      when(() => remote.restoreHousehold('h-1')).thenThrow(
        const HouseholdRemotePermanentException('no', statusCode: 400),
      );

      expect(await build().restore('h-1'), HouseholdRestoreResult.failed);

      when(() => remote.restoreHousehold('h-2')).thenThrow(StateError('bug'));

      expect(await build().restore('h-2'), HouseholdRestoreResult.failed);
      await pumpEventQueue();

      expect(changes, 0);
    });

    test('once the session has ended, nothing is sent (#694)', () async {
      live = false;

      expect(
        await build().restore('h-1'),
        HouseholdRestoreResult.sessionEnded,
      );
      await pumpEventQueue();

      verifyNever(() => remote.restoreHousehold(any()));
      expect(changes, 0);
    });

    test(
      'offline, it answers offline at once and sends nothing (#413)',
      () async {
        expect(
          await build().restore('h-1', online: false),
          HouseholdRestoreResult.offline,
        );
        await pumpEventQueue();

        verifyNever(() => remote.restoreHousehold(any()));
        expect(changes, 0);
      },
    );

    test(
      'offline once the session has ended, it says nothing (#694)',
      () async {
        live = false;

        expect(
          await build().restore('h-1', online: false),
          HouseholdRestoreResult.sessionEnded,
        );
        verifyNever(() => remote.restoreHousehold(any()));
      },
    );

    test('offline while a restore of the household is on its way, it joins '
        'that one, whose answer is the real one', () async {
      final answer = Completer<Household>();
      when(
        () => remote.restoreHousehold('h-1'),
      ).thenAnswer((_) => answer.future);
      final restorer = build();

      final first = restorer.restore('h-1');
      final second = restorer.restore('h-1', online: false);
      expect(second, same(first));
      answer.complete(_household);

      expect(await second, HouseholdRestoreResult.restored);
      verify(() => remote.restoreHousehold('h-1')).called(1);
    });

    test('an answer landing after the session ended reads as ended, with no '
        'refresh (#694)', () async {
      final answer = Completer<Household>();
      when(
        () => remote.restoreHousehold('h-1'),
      ).thenAnswer((_) => answer.future);

      final result = build().restore('h-1');
      await pumpEventQueue();
      live = false;
      answer.complete(_household);

      expect(await result, HouseholdRestoreResult.sessionEnded);
      await pumpEventQueue();

      expect(changes, 0);
    });

    test('two calls while the first is on its way send one request', () async {
      final answer = Completer<Household>();
      when(
        () => remote.restoreHousehold('h-1'),
      ).thenAnswer((_) => answer.future);
      final restorer = build();

      final first = restorer.restore('h-1');
      final second = restorer.restore('h-1');
      expect(second, same(first));
      answer.complete(_household);

      expect(await first, HouseholdRestoreResult.restored);
      expect(await second, HouseholdRestoreResult.restored);
      verify(() => remote.restoreHousehold('h-1')).called(1);
      await pumpEventQueue();
      expect(changes, 1);
    });

    test('a call after the first has answered sends again', () async {
      when(() => remote.restoreHousehold('h-1')).thenThrow(
        const HouseholdRemoteTransientException('down'),
      );
      final restorer = build();

      expect(await restorer.restore('h-1'), HouseholdRestoreResult.offline);

      when(
        () => remote.restoreHousehold('h-1'),
      ).thenAnswer((_) async => _household);

      expect(await restorer.restore('h-1'), HouseholdRestoreResult.restored);
      verify(() => remote.restoreHousehold('h-1')).called(2);
    });

    test('different households are sent each in their own request', () async {
      final answers = <String, Completer<Household>>{
        'h-1': Completer(),
        'h-2': Completer(),
      };
      when(
        () => remote.restoreHousehold(any()),
      ).thenAnswer((i) => answers[i.positionalArguments.single]!.future);
      final restorer = build();

      final first = restorer.restore('h-1');
      final second = restorer.restore('h-2');
      answers['h-1']!.complete(_household);
      answers['h-2']!.complete(_household);

      expect(await first, HouseholdRestoreResult.restored);
      expect(await second, HouseholdRestoreResult.restored);
      verify(() => remote.restoreHousehold('h-1')).called(1);
      verify(() => remote.restoreHousehold('h-2')).called(1);
    });

    test('a refresh that throws is logged, never thrown', () async {
      when(
        () => remote.restoreHousehold('h-1'),
      ).thenAnswer((_) async => _household);
      final restorer = HouseholdRestorer(
        remote: remote,
        onChanged: () async => throw StateError('refresh'),
        sessionIsLive: () => live,
        logger: logger,
      );

      expect(await restorer.restore('h-1'), HouseholdRestoreResult.restored);
      await pumpEventQueue();

      verify(
        () => logger.warn(
          any(),
          error: any(named: 'error'),
          stackTrace: any(named: 'stackTrace'),
        ),
      ).called(1);
    });
  });

  group('restoreOutcomeMessage', () {
    final l10n = lookupHouseholdLocalizations(const Locale('en'));

    String? message(HouseholdRestoreResult result) =>
        restoreOutcomeMessage(l10n, result, 'Sunday Crew');

    test('restored says the household is back', () {
      expect(message(HouseholdRestoreResult.restored), 'Sunday Crew is back.');
    });

    test('already live reads as done', () {
      expect(
        message(HouseholdRestoreResult.alreadyLive),
        'Sunday Crew is back.',
      );
    });

    test('gone says it can no longer be restored', () {
      expect(
        message(HouseholdRestoreResult.gone),
        "Sunday Crew can't be restored any more.",
      );
    });

    test('offline says restoring needs a connection', () {
      expect(
        message(HouseholdRestoreResult.offline),
        "Restoring needs a connection. Try again once you're online.",
      );
    });

    test('failed says it could not be restored', () {
      expect(
        message(HouseholdRestoreResult.failed),
        "Couldn't restore Sunday Crew.",
      );
    });

    test('an ended session says nothing', () {
      expect(message(HouseholdRestoreResult.sessionEnded), isNull);
    });
  });
}
