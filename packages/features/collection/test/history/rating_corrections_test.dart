import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/src/history/history_session.dart';
import 'package:game_collection/src/history/rating_corrections.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

class _MockRemote extends Mock implements GameCollectionRemoteDataSource {}

final _at = DateTime.utc(2026, 5, 2, 10);

RatingChange _change({int? rating = 7}) =>
    RatingChange(id: 'rc_1', createdAt: _at, rating: rating);

/// Pins the rating history's way to the server (#1134): each request asks for
/// the session first, and goes to the rating routes alone. Nothing reads or
/// writes the entry, so its current rating is never touched.
void main() {
  late _MockRemote remote;

  setUpAll(() => registerFallbackValue(PartialDate.year(2019)));

  setUp(() => remote = _MockRemote());

  RatingCorrections build({Future<bool> Function()? confirmSession}) =>
      RatingCorrections(remote: remote, confirmSession: confirmSession);

  group('each request goes to its rating route, and to nothing else', () {
    test('reads', () async {
      when(
        () => remote.fetchRatings('gc_1'),
      ).thenAnswer((_) async => [_change()]);
      when(() => remote.fetchRatingRevisions('gc_1', 'rc_1')).thenAnswer(
        (_) async => [RatingRevision(id: 'rr_1', createdAt: _at)],
      );
      final corrections = build(confirmSession: () async => true);

      expect(await corrections.changesOf('gc_1'), [_change()]);
      expect(await corrections.versionsOf('gc_1', 'rc_1'), [
        RatingRevision(id: 'rr_1', createdAt: _at),
      ]);
      verify(() => remote.fetchRatings('gc_1')).called(1);
      verify(() => remote.fetchRatingRevisions('gc_1', 'rc_1')).called(1);
      verifyNoMoreInteractions(remote);
    });

    test('writes, none of which reads or writes the entry', () async {
      when(
        () => remote.addRating(
          'gc_1',
          rating: null,
          occurredOn: PartialDate.year(2019),
          clientRequestId: 'key_1',
        ),
      ).thenAnswer((_) async => _change(rating: null));
      when(
        () => remote.updateRating(
          'gc_1',
          'rc_1',
          clearRating: true,
          occurredOn: PartialDate.month(2019, 3),
        ),
      ).thenAnswer((_) async => _change(rating: null));
      when(
        () => remote.takeBackRating('gc_1', 'rc_1'),
      ).thenAnswer((_) async => _change());
      when(
        () => remote.undoTakeBackRating('gc_1', 'rc_1'),
      ).thenAnswer((_) async => _change());
      when(
        () => remote.restoreRatingRevision('gc_1', 'rc_1', 'rr_1'),
      ).thenAnswer((_) async => _change());
      final corrections = build();

      await corrections.add(
        'gc_1',
        rating: null,
        occurredOn: PartialDate.year(2019),
        clientRequestId: 'key_1',
      );
      await corrections.edit(
        'gc_1',
        'rc_1',
        clearRating: true,
        occurredOn: PartialDate.month(2019, 3),
      );
      await corrections.takeBack('gc_1', 'rc_1');
      await corrections.undoTakeBack('gc_1', 'rc_1');
      await corrections.restore('gc_1', 'rc_1', 'rr_1');

      verifyInOrder([
        () => remote.addRating(
          'gc_1',
          rating: null,
          occurredOn: PartialDate.year(2019),
          clientRequestId: 'key_1',
        ),
        () => remote.updateRating(
          'gc_1',
          'rc_1',
          clearRating: true,
          occurredOn: PartialDate.month(2019, 3),
        ),
        () => remote.takeBackRating('gc_1', 'rc_1'),
        () => remote.undoTakeBackRating('gc_1', 'rc_1'),
        () => remote.restoreRatingRevision('gc_1', 'rc_1', 'rr_1'),
      ]);
      verifyNoMoreInteractions(remote);
    });
  });

  group('whose session (#432)', () {
    test(
      'a session that is not confirmed sends nothing, read or write',
      () async {
        final corrections = build(confirmSession: () async => false);

        for (final request in <Future<Object?> Function()>[
          () => corrections.changesOf('gc_1'),
          () => corrections.versionsOf('gc_1', 'rc_1'),
          () => corrections.add(
            'gc_1',
            rating: 7,
            occurredOn: PartialDate.year(2019),
            clientRequestId: 'key_1',
          ),
          () => corrections.edit('gc_1', 'rc_1', rating: 7),
          () => corrections.takeBack('gc_1', 'rc_1'),
          () => corrections.undoTakeBack('gc_1', 'rc_1'),
          () => corrections.restore('gc_1', 'rc_1', 'rr_1'),
        ]) {
          await expectLater(
            request(),
            throwsA(isA<HistorySessionUnconfirmed>()),
          );
        }
        verifyZeroInteractions(remote);
      },
    );

    test('a check that throws is a no', () async {
      final corrections = build(confirmSession: () => throw StateError('x'));

      await expectLater(
        corrections.changesOf('gc_1'),
        throwsA(isA<HistorySessionUnconfirmed>()),
      );
      verifyZeroInteractions(remote);
    });
  });

  group('RatingHistoryFailure', () {
    for (final (error, failure) in [
      (
        const GameCollectionRemotePermanentException(
          'gone',
          statusCode: 404,
          code: CollectionErrorCode.ratingChangeNotFound,
        ),
        RatingHistoryFailure.changeGone,
      ),
      (
        const GameCollectionRemotePermanentException(
          'gone',
          statusCode: 404,
          code: CollectionErrorCode.revisionNotFound,
        ),
        RatingHistoryFailure.versionGone,
      ),
      (
        const GameCollectionRemotePermanentException(
          'future',
          statusCode: 400,
          code: CollectionErrorCode.dateInFuture,
        ),
        RatingHistoryFailure.dateInFuture,
      ),
      (
        const GameCollectionNotFoundException('gone', statusCode: 404),
        RatingHistoryFailure.entryGone,
      ),
      (
        const GameCollectionRemotePermanentException('no', statusCode: 403),
        RatingHistoryFailure.notAllowed,
      ),
      (
        const GameCollectionRemotePermanentException('bad', statusCode: 400),
        RatingHistoryFailure.rejected,
      ),
      (
        const GameCollectionRemotePermanentException('page', statusCode: 200),
        RatingHistoryFailure.failed,
      ),
      (
        const GameCollectionRemoteTransientException('offline'),
        RatingHistoryFailure.failed,
      ),
      (const HistorySessionUnconfirmed(), RatingHistoryFailure.failed),
      (StateError('closed'), RatingHistoryFailure.failed),
    ]) {
      test('${error.runtimeType} ${_codeOf(error)} is $failure', () {
        expect(RatingHistoryFailure.of(error), failure);
      });
    }
  });
}

String _codeOf(Object error) => switch (error) {
  GameCollectionRemotePermanentException(:final code, :final statusCode) =>
    '${code?.wire ?? statusCode}',
  _ => '',
};
