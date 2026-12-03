import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/src/history/copy_corrections.dart';
import 'package:game_collection/src/history/copy_history_cubit.dart';
import 'package:game_collection/src/history/history_session.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

class _MockCorrections extends Mock implements CopyCorrections {}

const _owned = CollectionCopy(id: 'c1');
final _takenBack = CollectionCopy(id: 'c1', retractedAt: DateTime.utc(2026, 5));

CopyRevision _version(String id) => CopyRevision(
  id: id,
  createdAt: DateTime.utc(2026, 4),
  values: const CollectionCopy(id: 'c1'),
);

GameCollectionRemotePermanentException _refused(
  CollectionErrorCode? code, {
  int status = 409,
}) => GameCollectionRemotePermanentException(
  'refused',
  statusCode: status,
  code: code,
);

/// Pins a copy's history on its page (#1134): its earlier versions, read when
/// opened, and the three corrections, each sent once, said once, and changing
/// nothing once the page has gone.
void main() {
  late _MockCorrections corrections;

  setUp(() {
    corrections = _MockCorrections();
    when(
      () => corrections.versionsOf('gc_1', 'c1'),
    ).thenAnswer((_) async => [_version('rev_2'), _version('rev_1')]);
  });

  /// Answers a take-back with [copy], telling `answered` first.
  void answerTakeBack(CollectionCopy copy) =>
      when(
        () => corrections.takeBack(
          'gc_1',
          'c1',
          answered: any(named: 'answered'),
        ),
      ).thenAnswer((invocation) async {
        (invocation.namedArguments[#answered] as void Function(CollectionCopy)?)
            ?.call(copy);
        return copy;
      });

  void answerRestore(CollectionCopy copy) =>
      when(
        () => corrections.restore(
          'gc_1',
          'c1',
          any(),
          answered: any(named: 'answered'),
        ),
      ).thenAnswer((invocation) async {
        (invocation.namedArguments[#answered] as void Function(CollectionCopy)?)
            ?.call(copy);
        return copy;
      });

  group('earlier versions', () {
    test('are read when asked, newest first', () async {
      final cubit = CopyHistoryCubit(corrections: corrections);

      await cubit.loadVersions('gc_1', 'c1');

      expect(cubit.state.versionsRead, CopyVersionsRead.read);
      expect(cubit.state.versions?.map((version) => version.id), [
        'rev_2',
        'rev_1',
      ]);
      await cubit.close();
    });

    test('a read again that fails keeps what was read', () async {
      final cubit = CopyHistoryCubit(corrections: corrections);
      await cubit.loadVersions('gc_1', 'c1');
      when(() => corrections.versionsOf('gc_1', 'c1')).thenThrow(
        const GameCollectionRemoteTransientException('offline'),
      );

      await cubit.loadVersions('gc_1', 'c1');

      expect(cubit.state.versionsRead, CopyVersionsRead.failed);
      expect(cubit.state.versions, hasLength(2));
      await cubit.close();
    });
  });

  group('a take-back', () {
    test(
      'holds the copy as the server answered it, and says it landed',
      () async {
        answerTakeBack(_takenBack);
        final cubit = CopyHistoryCubit(corrections: corrections, seed: _owned);

        await cubit.takeBack('gc_1', 'c1');

        expect(cubit.state.server, _takenBack);
        expect(cubit.state.running, isNull);
        expect(
          cubit.state.outcome,
          isA<CopyHistoryOutcome>()
              .having(
                (o) => o.correction,
                'correction',
                CopyCorrection.takeBack,
              )
              .having((o) => o.failure, 'failure', isNull),
        );
        await cubit.close();
      },
    );

    test('that was already done reads as done', () async {
      // The server answers a repeat with the copy as it stands, taken back
      // long before.
      final before = CollectionCopy(
        id: 'c1',
        retractedAt: DateTime.utc(2025, 2, 3),
      );
      answerTakeBack(before);
      final cubit = CopyHistoryCubit(
        corrections: corrections,
        seed: before,
      );

      await cubit.takeBack('gc_1', 'c1');

      expect(cubit.state.server, before);
      expect(cubit.state.outcome?.failure, isNull);
      expect(cubit.state.outcome?.correction, CopyCorrection.takeBack);
      await cubit.close();
    });

    test('shows the answer before the entry is read again', () async {
      final read = Completer<CollectionCopy>();
      when(
        () => corrections.takeBack(
          'gc_1',
          'c1',
          answered: any(named: 'answered'),
        ),
      ).thenAnswer((invocation) {
        (invocation.namedArguments[#answered]
            as void Function(
              CollectionCopy,
            ))(_takenBack);
        return read.future;
      });
      final cubit = CopyHistoryCubit(corrections: corrections, seed: _owned);

      unawaited(cubit.takeBack('gc_1', 'c1'));
      await pumpEventQueue();

      expect(cubit.state.server, _takenBack);
      expect(cubit.state.running, CopyCorrection.takeBack);
      read.complete(_takenBack);
      await pumpEventQueue();
      expect(cubit.state.running, isNull);
      await cubit.close();
    });
  });

  test('each refusal is its failure', () async {
    for (final (error, failure) in [
      (_refused(CollectionErrorCode.lastCopy), CopyCorrectionFailure.lastCopy),
      (
        _refused(CollectionErrorCode.copyLimitReached),
        CopyCorrectionFailure.copyLimit,
      ),
      (
        _refused(CollectionErrorCode.revisionNotFound, status: 404),
        CopyCorrectionFailure.versionGone,
      ),
      (_refused(null, status: 403), CopyCorrectionFailure.notAllowed),
      (
        _refused(CollectionErrorCode.dateOrder, status: 400),
        CopyCorrectionFailure.rejected,
      ),
      (
        const GameCollectionCopyNotFoundException('gone'),
        CopyCorrectionFailure.gone,
      ),
      (
        const GameCollectionRemoteTransientException('offline'),
        CopyCorrectionFailure.failed,
      ),
      (const HistorySessionUnconfirmed(), CopyCorrectionFailure.failed),
      (StateError('closed'), CopyCorrectionFailure.failed),
    ]) {
      when(
        () => corrections.takeBack(
          'gc_1',
          'c1',
          answered: any(named: 'answered'),
        ),
      ).thenThrow(error);
      final cubit = CopyHistoryCubit(corrections: corrections, seed: _owned);

      await cubit.takeBack('gc_1', 'c1');

      expect(cubit.state.outcome?.failure, failure, reason: '$error');
      expect(cubit.state.server, _owned, reason: '$error');
      expect(cubit.state.running, isNull);
      await cubit.close();
    }
  });

  group('a restore', () {
    test('reads the versions again once it lands', () async {
      answerRestore(_takenBack);
      final cubit = CopyHistoryCubit(corrections: corrections, seed: _owned);
      await cubit.loadVersions('gc_1', 'c1');

      await cubit.restore('gc_1', 'c1', 'rev_1');

      verify(() => corrections.versionsOf('gc_1', 'c1')).called(2);
      expect(cubit.state.outcome?.correction, CopyCorrection.restore);
      expect(cubit.state.outcome?.failure, isNull);
      await cubit.close();
    });

    test('COLLECTION_REVISION_NOT_FOUND reloads the list', () async {
      when(
        () => corrections.restore(
          'gc_1',
          'c1',
          'rev_1',
          answered: any(named: 'answered'),
        ),
      ).thenThrow(_refused(CollectionErrorCode.revisionNotFound, status: 404));
      final cubit = CopyHistoryCubit(corrections: corrections, seed: _owned);
      await cubit.loadVersions('gc_1', 'c1');
      when(
        () => corrections.versionsOf('gc_1', 'c1'),
      ).thenAnswer((_) async => [_version('rev_2')]);

      await cubit.restore('gc_1', 'c1', 'rev_1');

      expect(cubit.state.versions?.map((version) => version.id), ['rev_2']);
      expect(
        cubit.state.outcome?.failure,
        CopyCorrectionFailure.versionGone,
      );
      await cubit.close();
    });

    test('a 403 is said as a refusal, and not retried', () async {
      when(
        () => corrections.restore(
          'gc_1',
          'c1',
          'rev_1',
          answered: any(named: 'answered'),
        ),
      ).thenThrow(_refused(null, status: 403));
      final cubit = CopyHistoryCubit(corrections: corrections, seed: _owned);

      await cubit.restore('gc_1', 'c1', 'rev_1');
      await pumpEventQueue();

      verify(
        () => corrections.restore(
          'gc_1',
          'c1',
          'rev_1',
          answered: any(named: 'answered'),
        ),
      ).called(1);
      expect(cubit.state.outcome?.failure, CopyCorrectionFailure.notAllowed);
      await cubit.close();
    });
  });

  test(
    'a restore landing while an older read is out reads again after it',
    () async {
      final older = Completer<List<CopyRevision>>();
      when(
        () => corrections.versionsOf('gc_1', 'c1'),
      ).thenAnswer((_) => older.future);
      answerRestore(_owned);
      final cubit = CopyHistoryCubit(corrections: corrections, seed: _owned);
      unawaited(cubit.loadVersions('gc_1', 'c1'));
      await pumpEventQueue();

      await cubit.restore('gc_1', 'c1', 'rev_1');
      when(
        () => corrections.versionsOf('gc_1', 'c1'),
      ).thenAnswer((_) async => [_version('rev_3'), _version('rev_2')]);
      older.complete([_version('rev_2')]);
      await pumpEventQueue();

      verify(() => corrections.versionsOf('gc_1', 'c1')).called(2);
      expect(cubit.state.versions?.map((version) => version.id), [
        'rev_3',
        'rev_2',
      ]);
      expect(cubit.state.versionsRead, CopyVersionsRead.read);
      await cubit.close();
    },
  );

  group('a look-up of a copy the page has no word of', () {
    test('holds the copy where the server has it, and asks once', () async {
      final sold = CollectionCopy(
        id: 'c1',
        removedAt: DateTime.utc(2026, 5),
        removedOn: PartialDate.year(2026),
      );
      when(() => corrections.copiesOf('gc_1')).thenAnswer((_) async => [sold]);
      final cubit = CopyHistoryCubit(corrections: corrections);

      await cubit.lookUp('gc_1', 'c1');
      await cubit.lookUp('gc_1', 'c1');

      expect(cubit.state.server, sold);
      expect(cubit.state.lookUp, CopyLookUp.done);
      verify(() => corrections.copiesOf('gc_1')).called(1);
      await cubit.close();
    });

    test('holds none where the server still owns it', () async {
      when(
        () => corrections.copiesOf('gc_1'),
      ).thenAnswer((_) async => [_owned]);
      final cubit = CopyHistoryCubit(corrections: corrections);

      await cubit.lookUp('gc_1', 'c1');

      expect(cubit.state.server, isNull);
      expect(cubit.state.lookUp, CopyLookUp.done);
      await cubit.close();
    });

    test('a read that fails holds none, says so, and can be asked again, '
        'until one is answered', () async {
      final sold = CollectionCopy(id: 'c1', removedAt: DateTime.utc(2026, 5));
      var reads = 0;
      when(() => corrections.copiesOf('gc_1')).thenAnswer(
        (_) async => ++reads == 1
            ? throw const GameCollectionRemoteTransientException('down')
            : [sold],
      );
      final cubit = CopyHistoryCubit(corrections: corrections);

      await cubit.lookUp('gc_1', 'c1');

      expect(cubit.state.server, isNull);
      expect(cubit.state.lookUp, CopyLookUp.unasked);
      expect(cubit.state.lookUpFailed, isTrue);

      final again = cubit.lookUp('gc_1', 'c1');
      // Asked again, the failure stays said until the answer.
      expect(cubit.state.lookUp, CopyLookUp.looking);
      expect(cubit.state.lookUpFailed, isTrue);
      await again;

      expect(cubit.state.server, sold);
      expect(cubit.state.lookUp, CopyLookUp.done);
      expect(cubit.state.lookUpFailed, isFalse);
      await cubit.close();
    });

    test('a late answer changes nothing', () async {
      final read = Completer<List<CollectionCopy>>();
      when(() => corrections.copiesOf('gc_1')).thenAnswer((_) => read.future);
      final cubit = CopyHistoryCubit(corrections: corrections);
      unawaited(cubit.lookUp('gc_1', 'c1'));
      await pumpEventQueue();
      final before = cubit.state;

      await cubit.close();
      read.complete([_owned]);
      await pumpEventQueue();

      expect(cubit.state, before);
    });
  });

  group('once the store holds the copy', () {
    test('an owned copy the server answered with is dropped, as is a '
        'look-up that found none, so it is asked again', () async {
      when(
        () => corrections.undoTakeBack(
          'gc_1',
          'c1',
          answered: any(named: 'answered'),
        ),
      ).thenAnswer((invocation) async {
        (invocation.namedArguments[#answered] as void Function(CollectionCopy)?)
            ?.call(_owned);
        return _owned;
      });
      when(
        () => corrections.copiesOf('gc_1'),
      ).thenAnswer((_) async => [_owned]);
      final cubit = CopyHistoryCubit(
        corrections: corrections,
        seed: _takenBack,
      );

      await cubit.undoTakeBack('gc_1', 'c1');
      expect(cubit.state.server, _owned);
      cubit.storeHoldsCopy();

      expect(cubit.state.server, isNull);
      expect(
        cubit.state.outcome?.correction,
        CopyCorrection.undoTakeBack,
        reason: 'what the undo said stays',
      );

      await cubit.lookUp('gc_1', 'c1');
      expect(cubit.state.lookUp, CopyLookUp.done);
      cubit.storeHoldsCopy();
      expect(cubit.state.lookUp, CopyLookUp.unasked);
      await cubit.close();
    });

    test('dropped while its correction runs, it is not put back by the '
        "correction's end", () async {
      final merged = Completer<void>();
      when(
        () => corrections.undoTakeBack(
          'gc_1',
          'c1',
          answered: any(named: 'answered'),
        ),
      ).thenAnswer((invocation) async {
        (invocation.namedArguments[#answered] as void Function(CollectionCopy)?)
            ?.call(_owned);
        await merged.future;
        return _owned;
      });
      final cubit = CopyHistoryCubit(
        corrections: corrections,
        seed: _takenBack,
      );

      final undo = cubit.undoTakeBack('gc_1', 'c1');
      await pumpEventQueue();
      // The entry read again reaches the store before the request ends.
      cubit.storeHoldsCopy();
      merged.complete();
      await undo;

      expect(cubit.state.server, isNull);
      await cubit.close();
    });

    test('held again after the store let go of it, a taken-back copy is '
        'dropped too, but not while a correction runs', () async {
      final merged = Completer<void>();
      when(
        () => corrections.takeBack(
          'gc_1',
          'c1',
          answered: any(named: 'answered'),
        ),
      ).thenAnswer((invocation) async {
        (invocation.namedArguments[#answered] as void Function(CollectionCopy)?)
            ?.call(_takenBack);
        await merged.future;
        return _takenBack;
      });
      final cubit = CopyHistoryCubit(corrections: corrections, seed: _owned);

      final takeBack = cubit.takeBack('gc_1', 'c1');
      await pumpEventQueue();
      cubit.storeHoldsCopy(again: true);
      expect(cubit.state.server, _takenBack, reason: 'its store may be behind');
      merged.complete();
      await takeBack;

      cubit.storeHoldsCopy(again: true);
      expect(cubit.state.server, isNull);
      await cubit.close();
    });

    test(
      'a copy the server has taken back is kept: the store is behind',
      () async {
        answerTakeBack(_takenBack);
        final cubit = CopyHistoryCubit(corrections: corrections, seed: _owned);

        await cubit.takeBack('gc_1', 'c1');
        cubit.storeHoldsCopy();

        expect(cubit.state.server, _takenBack);
        await cubit.close();
      },
    );
  });

  test('two presses send one request', () async {
    final landed = Completer<CollectionCopy>();
    when(
      () => corrections.takeBack(
        'gc_1',
        'c1',
        answered: any(named: 'answered'),
      ),
    ).thenAnswer((_) => landed.future);
    final cubit = CopyHistoryCubit(corrections: corrections, seed: _owned);

    unawaited(cubit.takeBack('gc_1', 'c1'));
    unawaited(cubit.takeBack('gc_1', 'c1'));
    unawaited(cubit.undoTakeBack('gc_1', 'c1'));
    unawaited(cubit.restore('gc_1', 'c1', 'rev_1'));
    landed.complete(_takenBack);
    await pumpEventQueue();

    verify(
      () => corrections.takeBack(
        'gc_1',
        'c1',
        answered: any(named: 'answered'),
      ),
    ).called(1);
    verifyNever(
      () => corrections.undoTakeBack(
        any(),
        any(),
        answered: any(named: 'answered'),
      ),
    );
    verifyNever(
      () => corrections.restore(
        any(),
        any(),
        any(),
        answered: any(named: 'answered'),
      ),
    );
    await cubit.close();
  });

  group('a late answer for a page left behind changes nothing', () {
    test('a correction', () async {
      final landed = Completer<CollectionCopy>();
      void Function(CollectionCopy)? answered;
      when(
        () => corrections.takeBack(
          'gc_1',
          'c1',
          answered: any(named: 'answered'),
        ),
      ).thenAnswer((invocation) {
        answered =
            invocation.namedArguments[#answered]
                as void Function(CollectionCopy)?;
        return landed.future;
      });
      final cubit = CopyHistoryCubit(corrections: corrections, seed: _owned);
      final states = <CopyHistoryState>[];
      final heard = cubit.stream.listen(states.add);
      unawaited(cubit.takeBack('gc_1', 'c1'));
      await pumpEventQueue();
      final before = cubit.state;
      states.clear();

      await cubit.close();
      answered?.call(_takenBack);
      landed.complete(_takenBack);
      await pumpEventQueue();

      expect(states, isEmpty);
      expect(cubit.state, before);
      await heard.cancel();
    });

    test('a read of the versions', () async {
      final read = Completer<List<CopyRevision>>();
      when(
        () => corrections.versionsOf('gc_1', 'c1'),
      ).thenAnswer((_) => read.future);
      final cubit = CopyHistoryCubit(corrections: corrections);
      unawaited(cubit.loadVersions('gc_1', 'c1'));
      await pumpEventQueue();
      final before = cubit.state;

      await cubit.close();
      read.complete([_version('rev_1')]);
      await pumpEventQueue();

      expect(cubit.state, before);
    });
  });

  test('a dismissed outcome is gone, and the next one is news', () async {
    answerTakeBack(_takenBack);
    final cubit = CopyHistoryCubit(corrections: corrections, seed: _owned);
    await cubit.takeBack('gc_1', 'c1');
    final first = cubit.state.outcome!;

    cubit.dismissOutcome();
    expect(cubit.state.outcome, isNull);
    await cubit.takeBack('gc_1', 'c1');

    final second = cubit.state.outcome!;
    expect(second.number, greaterThan(first.number));
    await cubit.close();
  });
}
