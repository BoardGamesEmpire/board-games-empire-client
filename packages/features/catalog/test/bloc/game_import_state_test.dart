import 'package:flutter_test/flutter_test.dart';
import 'package:game_catalog/src/bloc/game_import_state.dart';
import 'package:models/domain.dart';

ImportJob _requested(ImportJobStatus status, {String? gameId}) => ImportJob(
  jobId: 'j_base',
  status: status,
  origin: ImportJobOrigin.requested,
  externalId: 'base',
  gameId: gameId,
);

const _expansion = ImportJob(
  jobId: 'j_exp',
  status: ImportJobStatus.running,
  origin: ImportJobOrigin.chosenExpansion,
  parentJobId: 'j_base',
  externalId: 'exp',
);

void main() {
  // The one rule the quick look's progress and the import pop-up both read
  // for whether the server holds the requested game (#595).
  group('heldGameId', () {
    test('is null until the server holds the requested game', () {
      expect(const GameImportStarting().heldGameId, isNull);
      expect(const GameImportInProgress(running: false).heldGameId, isNull);
      expect(
        GameImportInProgress(
          running: true,
          jobs: [_requested(ImportJobStatus.running), _expansion],
        ).heldGameId,
        isNull,
      );
      expect(const GameImportStillRunning().heldGameId, isNull);
    });

    test('is the game once its own job has completed, whatever the rest of '
        'its import is doing', () {
      expect(
        GameImportInProgress(
          running: true,
          jobs: [
            _expansion,
            _requested(ImportJobStatus.completed, gameId: 'g1'),
          ],
        ).heldGameId,
        'g1',
      );
      expect(
        GameImportStillRunning(
          gameId: 'g1',
          jobs: [_requested(ImportJobStatus.completed, gameId: 'g1')],
        ).heldGameId,
        'g1',
      );
      expect(
        const GameImportCompleted(gameId: 'g1', jobs: []).heldGameId,
        'g1',
      );
      expect(
        const GameImportPartlyCompleted(gameId: 'g1', jobs: []).heldGameId,
        'g1',
      );
    });

    test('is null for an import that ended without its game', () {
      expect(
        GameImportFailed(
          failure: GameImportFailure.server,
          jobs: [_requested(ImportJobStatus.failed)],
        ).heldGameId,
        isNull,
      );
    });
  });
}
