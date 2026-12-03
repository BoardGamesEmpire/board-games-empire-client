import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/src/history/rating_corrections.dart';
import 'package:game_collection/src/history/rating_history_bloc.dart';
import 'package:game_collection/src/history/rating_history_event.dart';
import 'package:game_collection/src/history/rating_history_state.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

import '../support/list_items.dart';

class _MockRepository extends Mock implements GameCollectionRepository {}

class _MockCorrections extends Mock implements RatingCorrections {}

final _at = DateTime.utc(2026, 5, 2, 10);

RatingChange _change(
  String id, {
  int? rating = 7,
  PartialDate? occurredOn,
  bool takenBack = false,
}) => RatingChange(
  id: id,
  createdAt: _at,
  rating: rating,
  occurredOn: occurredOn,
  retractedAt: takenBack ? _at : null,
);

RatingRevision _version(String id, {int? rating = 6}) =>
    RatingRevision(id: id, createdAt: _at, rating: rating);

const _changeGone = GameCollectionRemotePermanentException(
  'gone',
  statusCode: 404,
  code: CollectionErrorCode.ratingChangeNotFound,
);

/// Pins the rating history's bloc (#1134): when it reads, what each write
/// sends and what follows it, and that none of it touches the entry.
void main() {
  late _MockRepository repository;
  late _MockCorrections corrections;
  late StreamController<GameCollectionListItem?> watch;

  setUpAll(() => registerFallbackValue(PartialDate.year(2019)));

  setUp(() {
    repository = _MockRepository();
    corrections = _MockCorrections();
    watch = StreamController<GameCollectionListItem?>.broadcast();
    when(
      () => repository.watchCollectionListItem('gc_1'),
    ).thenAnswer((_) => watch.stream);
    when(() => repository.reconciledCollectionEntryId(any())).thenReturn(null);
    when(
      () => corrections.changesOf('gc_1'),
    ).thenAnswer((_) async => [_change('rc_1'), _change('rc_2', rating: 9)]);
  });

  tearDown(() => watch.close());

  /// A bloc on the entry gc_1, online, whose store holds the entry [item].
  Future<RatingHistoryBloc> open({
    GameCollectionListItem? item,
    bool offline = false,
  }) async {
    final bloc = RatingHistoryBloc(
      repository: repository,
      corrections: corrections,
      entryId: 'gc_1',
    )..add(RatingHistoryConnectivityChanged(offline: offline));
    addTearDown(bloc.close);
    await pumpEventQueue();
    watch.add(item ?? listItem('gc_1', title: 'Wingspan'));
    await pumpEventQueue();
    return bloc;
  }

  group('reading', () {
    test("reads once the entry is known, online, and keeps the server's "
        'order', () async {
      final bloc = await open();

      expect(bloc.state.read, RatingHistoryRead.read);
      expect(bloc.state.title, 'Wingspan');
      expect(bloc.state.changes!.map((change) => change.id), ['rc_1', 'rc_2']);
      verify(() => corrections.changesOf('gc_1')).called(1);

      // The entry changing again reads nothing more.
      watch.add(listItem('gc_1', title: 'Wingspan', rating: 3));
      await pumpEventQueue();
      verifyNoMoreInteractions(corrections);
    });

    test('a local-only entry makes no request', () async {
      final bloc = await open(item: listItem('gc_1', isLocalOnly: true));

      expect(bloc.state.read, RatingHistoryRead.notSynced);
      expect(bloc.state.localOnly, isTrue);
      verifyZeroInteractions(corrections);
    });

    test("one that syncs meanwhile is read under the server's id", () async {
      when(
        () => repository.watchCollectionListItem('gc_server'),
      ).thenAnswer((_) => Stream.value(listItem('gc_server')));
      when(
        () => corrections.changesOf('gc_server'),
      ).thenAnswer((_) async => [_change('rc_1')]);
      final bloc = await open(item: listItem('gc_1', isLocalOnly: true));

      when(
        () => repository.reconciledCollectionEntryId('gc_1'),
      ).thenReturn('gc_server');
      watch.add(null);
      await pumpEventQueue();

      expect(bloc.state.entryId, 'gc_server');
      expect(bloc.state.read, RatingHistoryRead.read);
      verify(() => corrections.changesOf('gc_server')).called(1);
      verifyNever(() => corrections.changesOf('gc_1'));
    });

    test('one that moves once read is read afresh under its new id, and a '
        'read under the old one still out says nothing', () async {
      when(
        () => repository.watchCollectionListItem('gc_moved'),
      ).thenAnswer((_) => Stream.value(listItem('gc_moved')));
      when(
        () => corrections.changesOf('gc_moved'),
      ).thenAnswer((_) async => [_change('rc_moved')]);
      when(
        () => corrections.versionsOf('gc_1', 'rc_1'),
      ).thenAnswer((_) async => [_version('rr_1')]);
      final bloc = await open();
      bloc.add(const RatingVersionsToggled('rc_1'));
      await pumpEventQueue();
      final out = Completer<List<RatingChange>>();
      when(() => corrections.changesOf('gc_1')).thenAnswer((_) => out.future);
      bloc.add(const RatingHistoryRequested());
      await pumpEventQueue();

      when(
        () => repository.reconciledCollectionEntryId('gc_1'),
      ).thenReturn('gc_moved');
      watch.add(null);
      await pumpEventQueue();
      out.complete([_change('rc_1')]);
      await pumpEventQueue();

      expect(bloc.state.entryId, 'gc_moved');
      expect(bloc.state.read, RatingHistoryRead.read);
      expect(bloc.state.changes!.map((change) => change.id), ['rc_moved']);
      expect(bloc.state.versions, isNull);
    });

    test('a read asked for offline, once read, runs once back online, and '
        'what was read stays shown meanwhile', () async {
      final bloc = await open();
      bloc.add(const RatingHistoryConnectivityChanged(offline: true));
      await pumpEventQueue();

      bloc.add(const RatingHistoryRequested());
      await pumpEventQueue();
      expect(bloc.state.changes, hasLength(2));
      verify(() => corrections.changesOf('gc_1')).called(1);

      bloc.add(const RatingHistoryConnectivityChanged(offline: false));
      await pumpEventQueue();
      verify(() => corrections.changesOf('gc_1')).called(1);
      expect(bloc.state.read, RatingHistoryRead.read);
    });

    test("an entry the store doesn't hold is the server's to say", () async {
      final bloc = RatingHistoryBloc(
        repository: repository,
        corrections: corrections,
        entryId: 'gc_1',
      )..add(const RatingHistoryConnectivityChanged(offline: false));
      addTearDown(bloc.close);
      await pumpEventQueue();
      watch.add(null);
      await pumpEventQueue();

      expect(bloc.state.read, RatingHistoryRead.read);
      verify(() => corrections.changesOf('gc_1')).called(1);
    });

    test('offline it asks nothing, and reads once back online', () async {
      final bloc = await open(offline: true);
      expect(bloc.state.read, RatingHistoryRead.unread);
      verifyZeroInteractions(corrections);

      bloc.add(const RatingHistoryConnectivityChanged(offline: false));
      await pumpEventQueue();

      expect(bloc.state.read, RatingHistoryRead.read);
    });

    test(
      'a read that fails keeps what was read, and a retry reads again',
      () async {
        final bloc = await open();
        when(() => corrections.changesOf('gc_1')).thenThrow(
          const GameCollectionRemoteTransientException('down'),
        );
        bloc.add(const RatingHistoryRequested());
        await pumpEventQueue();

        expect(bloc.state.read, RatingHistoryRead.failed);
        expect(bloc.state.failed, isTrue);
        expect(bloc.state.changes, hasLength(2));

        when(
          () => corrections.changesOf('gc_1'),
        ).thenAnswer((_) async => [_change('rc_3')]);
        bloc.add(const RatingHistoryRequested());
        await pumpEventQueue();

        expect(bloc.state.failed, isFalse);
        expect(bloc.state.changes!.single.id, 'rc_3');
      },
    );
  });

  group('writes', () {
    test("correcting never touches the entry's rating", () async {
      when(
        () => corrections.add(
          'gc_1',
          rating: 4,
          occurredOn: PartialDate.year(2019),
          clientRequestId: 'key_1',
        ),
      ).thenAnswer(
        (_) async =>
            _change('rc_new', rating: 4, occurredOn: PartialDate.year(2019)),
      );
      when(
        () => corrections.edit('gc_1', 'rc_1', rating: 8),
      ).thenAnswer((_) async => _change('rc_1', rating: 8));
      when(
        () => corrections.takeBack('gc_1', 'rc_1'),
      ).thenAnswer((_) async => _change('rc_1', rating: 8, takenBack: true));
      when(
        () => corrections.undoTakeBack('gc_1', 'rc_1'),
      ).thenAnswer((_) async => _change('rc_1', rating: 8));
      when(
        () => corrections.restore('gc_1', 'rc_1', 'rr_1'),
      ).thenAnswer((_) async => _change('rc_1'));
      final bloc = await open(item: listItem('gc_1', rating: 9));

      for (final event in <RatingHistoryEvent>[
        RatingChangeAdded(
          rating: 4,
          occurredOn: PartialDate.year(2019),
          clientRequestId: 'key_1',
        ),
        RatingChangeEdited(base: _change('rc_1'), rating: 8, occurredOn: null),
        const RatingChangeTakenBack('rc_1'),
        const RatingChangeTakeBackUndone('rc_1'),
        const RatingVersionRestored(ratingId: 'rc_1', revisionId: 'rr_1'),
      ]) {
        bloc.add(event);
        await pumpEventQueue();
        expect(bloc.state.outcome!.failure, isNull, reason: '$event');
      }

      // The store is only watched, never written, merged or read again.
      verify(() => repository.watchCollectionListItem('gc_1')).called(1);
      verifyNever(() => repository.reconciledCollectionEntryId(any()));
      verifyNoMoreInteractions(repository);
    });

    test('a cleared rating is sent as null on an add and an edit', () async {
      when(
        () => corrections.add(
          'gc_1',
          rating: null,
          occurredOn: PartialDate.month(2019, 3),
          clientRequestId: 'key_1',
        ),
      ).thenAnswer(
        (_) async => _change(
          'rc_new',
          rating: null,
          occurredOn: PartialDate.month(2019, 3),
        ),
      );
      when(
        () => corrections.edit('gc_1', 'rc_2', clearRating: true),
      ).thenAnswer((_) async => _change('rc_2', rating: null));
      final bloc = await open();

      bloc.add(
        RatingChangeAdded(
          rating: null,
          occurredOn: PartialDate.month(2019, 3),
          clientRequestId: 'key_1',
        ),
      );
      await pumpEventQueue();
      bloc.add(
        RatingChangeEdited(
          base: _change('rc_2', rating: 9),
          rating: null,
          occurredOn: null,
        ),
      );
      await pumpEventQueue();

      verify(
        () => corrections.add(
          'gc_1',
          rating: null,
          occurredOn: PartialDate.month(2019, 3),
          clientRequestId: 'key_1',
        ),
      ).called(1);
      verify(
        () => corrections.edit('gc_1', 'rc_2', clearRating: true),
      ).called(1);
    });

    test('an add is shown at once and the history read again for its '
        "place, and a repeat under its key isn't listed twice", () async {
      final bloc = await open();
      // The read after the add is held, so what the add itself shows is
      // what is seen.
      final reread = Completer<List<RatingChange>>();
      when(() => corrections.changesOf('gc_1'))
          .thenAnswer((_) => reread.future);
      when(
        () => corrections.add(
          'gc_1',
          rating: 5,
          occurredOn: PartialDate.year(2018),
          clientRequestId: 'key_1',
        ),
      ).thenAnswer(
        (_) async =>
            _change('rc_new', rating: 5, occurredOn: PartialDate.year(2018)),
      );

      bloc.add(
        RatingChangeAdded(
          rating: 5,
          occurredOn: PartialDate.year(2018),
          clientRequestId: 'key_1',
        ),
      );
      await pumpEventQueue();
      expect(bloc.state.changes!.map((change) => change.id), [
        'rc_1',
        'rc_2',
        'rc_new',
      ]);
      expect(bloc.state.outcome!.run.ratingId, 'rc_new');
      final added = _change(
        'rc_new',
        rating: 5,
        occurredOn: PartialDate.year(2018),
      );
      reread.complete([_change('rc_1'), _change('rc_2', rating: 9), added]);
      await pumpEventQueue();
      expect(bloc.state.changes!.map((change) => change.id), [
        'rc_1',
        'rc_2',
        'rc_new',
      ]);

      // The same add again, under its key, once the read has listed what it
      // made: the server answers with that change.
      final again = Completer<List<RatingChange>>();
      when(() => corrections.changesOf('gc_1')).thenAnswer((_) => again.future);
      bloc.add(
        RatingChangeAdded(
          rating: 5,
          occurredOn: PartialDate.year(2018),
          clientRequestId: 'key_1',
        ),
      );
      await pumpEventQueue();

      verify(
        () => corrections.add(
          'gc_1',
          rating: 5,
          occurredOn: PartialDate.year(2018),
          clientRequestId: 'key_1',
        ),
      ).called(2);
      expect(bloc.state.changes!.map((change) => change.id), [
        'rc_1',
        'rc_2',
        'rc_new',
      ]);
      expect(bloc.state.outcome!.run.ratingId, 'rc_new');
      again.complete([_change('rc_1'), _change('rc_2', rating: 9), added]);
      await pumpEventQueue();
    });

    test(
      'a repeat answered with what an earlier attempt sent corrects it to '
      'what this one says, and one that matches sends nothing more',
      () async {
        final first = _change('rc_new', occurredOn: PartialDate.year(2018));
        final corrected = _change(
          'rc_new',
          rating: 9,
          occurredOn: PartialDate.year(2017),
        );
        when(
          () => corrections.add(
            'gc_1',
            rating: any(named: 'rating'),
            occurredOn: any(named: 'occurredOn'),
            clientRequestId: 'key_1',
          ),
        ).thenAnswer((_) async => first);
        when(
          () => corrections.edit(
            'gc_1',
            'rc_new',
            rating: 9,
            occurredOn: PartialDate.year(2017),
          ),
        ).thenAnswer((_) async => corrected);
        final bloc = await open();

        bloc.add(
          RatingChangeAdded(
            rating: 9,
            occurredOn: PartialDate.year(2017),
            clientRequestId: 'key_1',
          ),
        );
        await pumpEventQueue();

        verify(
          () => corrections.edit(
            'gc_1',
            'rc_new',
            rating: 9,
            occurredOn: PartialDate.year(2017),
          ),
        ).called(1);
        expect(bloc.state.outcome!.failure, isNull);
        expect(bloc.state.outcome!.run.write, RatingWrite.add);

        bloc
          ..add(RatingHistoryOutcomeDismissed(bloc.state.outcome!.number))
          ..add(
            RatingChangeAdded(
              rating: 7,
              occurredOn: PartialDate.year(2018),
              clientRequestId: 'key_1',
            ),
          );
        await pumpEventQueue();
        verifyNever(
          () => corrections.edit(
            any(),
            any(),
            rating: any(named: 'rating'),
            clearRating: any(named: 'clearRating'),
            occurredOn: any(named: 'occurredOn'),
            clearDate: any(named: 'clearDate'),
          ),
        );
      },
    );

    test('a repeat whose correction is lost may be tried again', () async {
      when(
        () => corrections.add(
          'gc_1',
          rating: 9,
          occurredOn: PartialDate.year(2018),
          clientRequestId: 'key_1',
        ),
      ).thenAnswer(
        (_) async => _change('rc_new', occurredOn: PartialDate.year(2018)),
      );
      when(
        () => corrections.edit('gc_1', 'rc_new', rating: 9),
      ).thenThrow(const GameCollectionRemoteTransientException('lost'));
      final bloc = await open();

      bloc.add(
        RatingChangeAdded(
          rating: 9,
          occurredOn: PartialDate.year(2018),
          clientRequestId: 'key_1',
        ),
      );
      await pumpEventQueue();

      expect(bloc.state.outcome!.failure, RatingHistoryFailure.failed);
      expect(bloc.state.outcome!.run.write, RatingWrite.add);
    });

    test('an edit sends what differs from the change it opened on, and what '
        'an attempt without an answer sent', () async {
      final base = _change('rc_1', occurredOn: PartialDate.year(2019));
      when(
        () => corrections.edit(
          'gc_1',
          'rc_1',
          occurredOn: PartialDate.month(2019, 3),
        ),
      ).thenThrow(const GameCollectionRemoteTransientException('lost'));
      when(
        () => corrections.edit(
          'gc_1',
          'rc_1',
          rating: 7,
          occurredOn: PartialDate.month(2019, 4),
        ),
      ).thenAnswer((_) async => base);
      final bloc = await open();

      bloc.add(
        RatingChangeEdited(
          base: base,
          rating: 7,
          occurredOn: PartialDate.month(2019, 3),
        ),
      );
      await pumpEventQueue();
      expect(bloc.state.outcome!.failure, RatingHistoryFailure.failed);
      expect(bloc.state.outcome!.sent, {RatingField.occurredOn});

      bloc.add(
        RatingChangeEdited(
          base: base,
          rating: 7,
          occurredOn: PartialDate.month(2019, 4),
          resend: const {RatingField.rating},
        ),
      );
      await pumpEventQueue();

      verify(
        () => corrections.edit(
          'gc_1',
          'rc_1',
          rating: 7,
          occurredOn: PartialDate.month(2019, 4),
        ),
      ).called(1);
      expect(bloc.state.outcome!.failure, isNull);
    });

    test(
      'an edit that changes nothing sends nothing, and is no news',
      () async {
        final bloc = await open();

        bloc.add(
          RatingChangeEdited(
            base: _change('rc_1'),
            rating: 7,
            occurredOn: null,
          ),
        );
        await pumpEventQueue();

        expect(bloc.state.outcome!.changed, isFalse);
        expect(bloc.state.outcome!.failure, isNull);
        verifyNever(
          () => corrections.edit(
            any(),
            any(),
            rating: any(named: 'rating'),
            clearRating: any(named: 'clearRating'),
            occurredOn: any(named: 'occurredOn'),
            clearDate: any(named: 'clearDate'),
          ),
        );
      },
    );

    test('two presses send one request', () async {
      final answer = Completer<RatingChange>();
      when(
        () => corrections.takeBack('gc_1', 'rc_1'),
      ).thenAnswer((_) => answer.future);
      final bloc = await open();

      bloc
        ..add(const RatingChangeTakenBack('rc_1'))
        ..add(const RatingChangeTakenBack('rc_1'))
        ..add(const RatingChangeTakeBackUndone('rc_1'));
      await pumpEventQueue();
      expect(
        bloc.state.running,
        const RatingHistoryRun(RatingWrite.takeBack, ratingId: 'rc_1'),
      );
      answer.complete(_change('rc_1', takenBack: true));
      await pumpEventQueue();

      verify(() => corrections.takeBack('gc_1', 'rc_1')).called(1);
      verifyNever(() => corrections.undoTakeBack(any(), any()));
      expect(bloc.state.running, isNull);
      expect(bloc.state.changes!.first.isTakenBack, isTrue);
    });

    test(
      'COLLECTION_RATING_CHANGE_NOT_FOUND reads the history again',
      () async {
        when(() => corrections.takeBack('gc_1', 'rc_1')).thenThrow(_changeGone);
        final bloc = await open();
        when(
          () => corrections.changesOf('gc_1'),
        ).thenAnswer((_) async => [_change('rc_2', rating: 9)]);

        bloc.add(const RatingChangeTakenBack('rc_1'));
        await pumpEventQueue();

        expect(bloc.state.outcome!.failure, RatingHistoryFailure.changeGone);
        verify(() => corrections.changesOf('gc_1')).called(2);
        expect(bloc.state.changes!.map((change) => change.id), ['rc_2']);
      },
    );

    test('a refusal of another kind reads nothing again', () async {
      when(() => corrections.undoTakeBack('gc_1', 'rc_1')).thenThrow(
        const GameCollectionRemotePermanentException('no', statusCode: 403),
      );
      final bloc = await open();

      bloc.add(const RatingChangeTakeBackUndone('rc_1'));
      await pumpEventQueue();

      expect(bloc.state.outcome!.failure, RatingHistoryFailure.notAllowed);
      verify(() => corrections.changesOf('gc_1')).called(1);
    });

    test('an outcome stays until it is dismissed, and only its own '
        'dismissal takes it', () async {
      when(
        () => corrections.takeBack('gc_1', 'rc_1'),
      ).thenAnswer((_) async => _change('rc_1', takenBack: true));
      final bloc = await open();
      bloc.add(const RatingChangeTakenBack('rc_1'));
      await pumpEventQueue();
      final number = bloc.state.outcome!.number;

      bloc.add(RatingHistoryOutcomeDismissed(number - 1));
      await pumpEventQueue();
      expect(bloc.state.outcome, isNotNull);

      bloc.add(RatingHistoryOutcomeDismissed(number));
      await pumpEventQueue();
      expect(bloc.state.outcome, isNull);
    });

    test('a late answer once the page has gone asks nothing more', () async {
      final answer = Completer<RatingChange>();
      when(
        () => corrections.add(
          'gc_1',
          rating: 5,
          occurredOn: PartialDate.year(2018),
          clientRequestId: 'key_1',
        ),
      ).thenAnswer((_) => answer.future);
      final bloc = await open();
      bloc.add(
        RatingChangeAdded(
          rating: 5,
          occurredOn: PartialDate.year(2018),
          clientRequestId: 'key_1',
        ),
      );
      await pumpEventQueue();

      await bloc.close();
      answer.complete(_change('rc_new', rating: 5));
      await pumpEventQueue();

      // An add that lands reads the history again; once the page has gone,
      // there is no page to read it for.
      verify(() => corrections.changesOf('gc_1')).called(1);
    });

    test('a read answered from before a take-back is set aside and read '
        'again, so the take-back never shows undone', () async {
      final bloc = await open();
      final stale = Completer<List<RatingChange>>();
      when(() => corrections.changesOf('gc_1')).thenAnswer((_) => stale.future);
      bloc.add(const RatingHistoryRequested());
      await pumpEventQueue();
      when(
        () => corrections.takeBack('gc_1', 'rc_1'),
      ).thenAnswer((_) async => _change('rc_1', takenBack: true));
      bloc.add(const RatingChangeTakenBack('rc_1'));
      await pumpEventQueue();
      expect(bloc.state.changes!.first.isTakenBack, isTrue);
      final shown = <bool>[];
      final listening = bloc.stream.listen(
        (state) => shown.add(state.changes!.first.isTakenBack),
      );
      addTearDown(listening.cancel);
      when(() => corrections.changesOf('gc_1')).thenAnswer(
        (_) async => [_change('rc_1', takenBack: true), _change('rc_2')],
      );

      stale.complete([_change('rc_1'), _change('rc_2')]);
      await pumpEventQueue();

      expect(shown, everyElement(isTrue));
      expect(bloc.state.read, RatingHistoryRead.read);
      expect(bloc.state.changes!.first.isTakenBack, isTrue);
      verify(() => corrections.changesOf('gc_1')).called(3);
    });

    test('a read set aside once the page has gone offline asks nothing more '
        'until it is back online', () async {
      final bloc = await open();
      final stale = Completer<List<RatingChange>>();
      when(() => corrections.changesOf('gc_1')).thenAnswer((_) => stale.future);
      bloc.add(const RatingHistoryRequested());
      await pumpEventQueue();
      when(
        () => corrections.takeBack('gc_1', 'rc_1'),
      ).thenAnswer((_) async => _change('rc_1', takenBack: true));
      bloc.add(const RatingChangeTakenBack('rc_1'));
      await pumpEventQueue();
      bloc.add(const RatingHistoryConnectivityChanged(offline: true));
      await pumpEventQueue();
      when(() => corrections.changesOf('gc_1')).thenAnswer(
        (_) async => [_change('rc_1', takenBack: true), _change('rc_2')],
      );

      stale.complete([_change('rc_1'), _change('rc_2')]);
      await pumpEventQueue();

      // The page's first read, and the one set aside.
      verify(() => corrections.changesOf('gc_1')).called(2);
      expect(bloc.state.changes!.first.isTakenBack, isTrue);
      expect(bloc.state.read, isNot(RatingHistoryRead.reading));

      bloc.add(const RatingHistoryConnectivityChanged(offline: false));
      await pumpEventQueue();

      verify(() => corrections.changesOf('gc_1')).called(1);
      expect(bloc.state.read, RatingHistoryRead.read);
    });

    test('a read asked again after a landed pass, dropped as the page went '
        'offline, is made once back online', () async {
      final bloc = await open();
      final out = Completer<List<RatingChange>>();
      when(() => corrections.changesOf('gc_1')).thenAnswer((_) => out.future);
      bloc.add(const RatingHistoryRequested());
      await pumpEventQueue();
      // Refused as gone while that read is out: it asks for another.
      when(() => corrections.takeBack('gc_1', 'rc_1')).thenThrow(_changeGone);
      bloc.add(const RatingChangeTakenBack('rc_1'));
      await pumpEventQueue();
      bloc.add(const RatingHistoryConnectivityChanged(offline: true));
      await pumpEventQueue();

      out.complete([_change('rc_2')]);
      await pumpEventQueue();

      // The page's first read, and the one out; the one asked again waits.
      verify(() => corrections.changesOf('gc_1')).called(2);
      expect(bloc.state.changes!.map((change) => change.id), ['rc_2']);
      when(
        () => corrections.changesOf('gc_1'),
      ).thenAnswer((_) async => [_change('rc_3')]);

      bloc.add(const RatingHistoryConnectivityChanged(offline: false));
      await pumpEventQueue();

      verify(() => corrections.changesOf('gc_1')).called(1);
      expect(bloc.state.read, RatingHistoryRead.read);
      expect(bloc.state.changes!.map((change) => change.id), ['rc_3']);
    });

    test('a read asked for once offline, while one is out, is made once back '
        'online, whatever that one answers', () async {
      final bloc = await open();
      final out = Completer<List<RatingChange>>();
      when(() => corrections.changesOf('gc_1')).thenAnswer((_) => out.future);
      bloc.add(const RatingHistoryRequested());
      await pumpEventQueue();
      bloc.add(const RatingHistoryConnectivityChanged(offline: true));
      await pumpEventQueue();
      // As a take-back refused with its change gone asks, answered offline.
      bloc.add(const RatingHistoryRequested());
      await pumpEventQueue();

      out.complete([_change('rc_1'), _change('rc_2')]);
      await pumpEventQueue();

      // The page's first read, and the one out; the one asked waits.
      verify(() => corrections.changesOf('gc_1')).called(2);
      expect(bloc.state.read, RatingHistoryRead.unread);
      expect(bloc.state.changes, hasLength(2));
      when(
        () => corrections.changesOf('gc_1'),
      ).thenAnswer((_) async => [_change('rc_2')]);

      bloc.add(const RatingHistoryConnectivityChanged(offline: false));
      await pumpEventQueue();

      verify(() => corrections.changesOf('gc_1')).called(1);
      expect(bloc.state.read, RatingHistoryRead.read);
      expect(bloc.state.changes!.map((change) => change.id), ['rc_2']);
    });

    test("a take-back answered once the entry has moved isn't listed under "
        "the new one, whose history hasn't the change", () async {
      when(
        () => repository.watchCollectionListItem('gc_moved'),
      ).thenAnswer((_) => Stream.value(listItem('gc_moved')));
      when(
        () => corrections.changesOf('gc_moved'),
      ).thenAnswer((_) async => [_change('rc_moved')]);
      final answer = Completer<RatingChange>();
      when(
        () => corrections.takeBack('gc_1', 'rc_1'),
      ).thenAnswer((_) => answer.future);
      final bloc = await open();
      bloc.add(const RatingChangeTakenBack('rc_1'));
      await pumpEventQueue();
      when(
        () => repository.reconciledCollectionEntryId('gc_1'),
      ).thenReturn('gc_moved');
      watch.add(null);
      await pumpEventQueue();
      expect(bloc.state.changes!.map((change) => change.id), ['rc_moved']);

      answer.complete(_change('rc_1', takenBack: true));
      await pumpEventQueue();

      expect(bloc.state.changes!.map((change) => change.id), ['rc_moved']);
      expect(bloc.state.running, isNull);
      expect(bloc.state.outcome!.failure, isNull);
    });

    test('a read refused with the entry gone says so', () async {
      final bloc = await open();
      when(() => corrections.changesOf('gc_1')).thenThrow(
        const GameCollectionNotFoundException('gone', statusCode: 404),
      );

      bloc.add(const RatingHistoryRequested());
      await pumpEventQueue();

      expect(bloc.state.readFailure, RatingHistoryFailure.entryGone);
      expect(bloc.state.changes, hasLength(2));
    });
  });

  group('earlier versions', () {
    setUp(() {
      when(
        () => corrections.versionsOf('gc_1', 'rc_1'),
      ).thenAnswer((_) async => [_version('rr_2'), _version('rr_1')]);
    });

    test(
      'are read when shown, for one change at a time, and hide again',
      () async {
        when(
          () => corrections.versionsOf('gc_1', 'rc_2'),
        ).thenAnswer((_) async => [_version('rr_9')]);
        final bloc = await open();

        bloc.add(const RatingVersionsToggled('rc_1'));
        await pumpEventQueue();
        expect(bloc.state.versions!.ratingId, 'rc_1');
        expect(bloc.state.versions!.versions!.map((v) => v.id), [
          'rr_2',
          'rr_1',
        ]);

        bloc.add(const RatingVersionsToggled('rc_2'));
        await pumpEventQueue();
        expect(bloc.state.versions!.ratingId, 'rc_2');

        bloc.add(const RatingVersionsToggled('rc_2'));
        await pumpEventQueue();
        expect(bloc.state.versions, isNull);
      },
    );

    test('a restore reads them again, and the history for its place', () async {
      when(
        () => corrections.restore('gc_1', 'rc_1', 'rr_1'),
      ).thenAnswer((_) async => _change('rc_1', rating: 6));
      final bloc = await open();
      bloc.add(const RatingVersionsToggled('rc_1'));
      await pumpEventQueue();

      bloc.add(
        const RatingVersionRestored(ratingId: 'rc_1', revisionId: 'rr_1'),
      );
      await pumpEventQueue();

      expect(bloc.state.outcome!.run.write, RatingWrite.restore);
      verify(() => corrections.versionsOf('gc_1', 'rc_1')).called(2);
      verify(() => corrections.changesOf('gc_1')).called(2);
    });

    test('a version that is gone reads its list again', () async {
      when(() => corrections.restore('gc_1', 'rc_1', 'rr_1')).thenThrow(
        const GameCollectionRemotePermanentException(
          'gone',
          statusCode: 404,
          code: CollectionErrorCode.revisionNotFound,
        ),
      );
      final bloc = await open();
      bloc.add(const RatingVersionsToggled('rc_1'));
      await pumpEventQueue();

      bloc.add(
        const RatingVersionRestored(ratingId: 'rc_1', revisionId: 'rr_1'),
      );
      await pumpEventQueue();

      expect(bloc.state.outcome!.failure, RatingHistoryFailure.versionGone);
      verify(() => corrections.versionsOf('gc_1', 'rc_1')).called(2);
      verify(() => corrections.changesOf('gc_1')).called(1);
    });

    test('a read for an earlier showing of them, answered after the one '
        'now, says nothing', () async {
      final older = Completer<List<RatingRevision>>();
      final newer = Completer<List<RatingRevision>>();
      final answers = [older, newer];
      when(
        () => corrections.versionsOf('gc_1', 'rc_1'),
      ).thenAnswer((_) => answers.removeAt(0).future);
      final bloc = await open();

      bloc
        ..add(const RatingVersionsToggled('rc_1'))
        ..add(const RatingVersionsToggled('rc_1'))
        ..add(const RatingVersionsToggled('rc_1'));
      await pumpEventQueue();
      newer.complete([_version('rr_2'), _version('rr_1')]);
      await pumpEventQueue();
      older.complete([_version('rr_1')]);
      await pumpEventQueue();

      expect(bloc.state.versions!.read, RatingVersionsRead.read);
      expect(bloc.state.versions!.versions!.map((v) => v.id), [
        'rr_2',
        'rr_1',
      ]);
    });

    test('a restore that lands as the page goes offline reads them again once '
        'back online', () async {
      final restored = Completer<RatingChange>();
      when(
        () => corrections.restore('gc_1', 'rc_1', 'rr_1'),
      ).thenAnswer((_) => restored.future);
      final bloc = await open();
      bloc.add(const RatingVersionsToggled('rc_1'));
      await pumpEventQueue();

      bloc.add(
        const RatingVersionRestored(ratingId: 'rc_1', revisionId: 'rr_1'),
      );
      await pumpEventQueue();
      bloc.add(const RatingHistoryConnectivityChanged(offline: true));
      await pumpEventQueue();
      restored.complete(_change('rc_1', rating: 6));
      await pumpEventQueue();
      verify(() => corrections.versionsOf('gc_1', 'rc_1')).called(1);
      expect(bloc.state.versions!.versions, hasLength(2));

      bloc.add(const RatingHistoryConnectivityChanged(offline: false));
      await pumpEventQueue();
      verify(() => corrections.versionsOf('gc_1', 'rc_1')).called(1);
      expect(bloc.state.versions!.read, RatingVersionsRead.read);
    });

    test('asked for once offline, while a read of them is out, they are read '
        'once back online, whatever that one answers', () async {
      final out = Completer<List<RatingRevision>>();
      when(
        () => corrections.versionsOf('gc_1', 'rc_1'),
      ).thenAnswer((_) => out.future);
      final bloc = await open();
      bloc.add(const RatingVersionsToggled('rc_1'));
      await pumpEventQueue();
      bloc.add(const RatingHistoryConnectivityChanged(offline: true));
      await pumpEventQueue();
      // As a restore that lands offline asks.
      bloc.add(const RatingVersionsRequested());
      await pumpEventQueue();

      out.complete([_version('rr_1')]);
      await pumpEventQueue();

      verify(() => corrections.versionsOf('gc_1', 'rc_1')).called(1);
      expect(bloc.state.versions!.read, RatingVersionsRead.unread);
      expect(bloc.state.versions!.versions, hasLength(1));
      when(
        () => corrections.versionsOf('gc_1', 'rc_1'),
      ).thenAnswer((_) async => [_version('rr_2'), _version('rr_1')]);

      bloc.add(const RatingHistoryConnectivityChanged(offline: false));
      await pumpEventQueue();

      verify(() => corrections.versionsOf('gc_1', 'rc_1')).called(1);
      expect(bloc.state.versions!.read, RatingVersionsRead.read);
      expect(bloc.state.versions!.versions, hasLength(2));
    });

    test('a change taken back keeps its versions shown, here or found so '
        'by a read', () async {
      when(
        () => corrections.takeBack('gc_1', 'rc_1'),
      ).thenAnswer((_) async => _change('rc_1', takenBack: true));
      final bloc = await open();
      bloc.add(const RatingVersionsToggled('rc_1'));
      await pumpEventQueue();

      bloc.add(const RatingChangeTakenBack('rc_1'));
      await pumpEventQueue();
      expect(bloc.state.versions!.ratingId, 'rc_1');
      expect(bloc.state.versions!.versions, hasLength(2));

      when(
        () => corrections.changesOf('gc_1'),
      ).thenAnswer((_) async => [_change('rc_1', takenBack: true)]);
      bloc.add(const RatingHistoryRequested());
      await pumpEventQueue();
      expect(bloc.state.versions!.ratingId, 'rc_1');

      // They go with their change.
      when(
        () => corrections.changesOf('gc_1'),
      ).thenAnswer((_) async => [_change('rc_2')]);
      bloc.add(const RatingHistoryRequested());
      await pumpEventQueue();
      expect(bloc.state.versions, isNull);
    });
  });
}
