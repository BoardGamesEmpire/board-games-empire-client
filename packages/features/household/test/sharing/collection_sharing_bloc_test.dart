import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart';

import '../support/fake_collection_sharing.dart';

class _MockBgeLogger extends Mock implements BgeLogger {}

const _household = 'h1';
const _me = 'u-me';

final ExcludedGame _brass = excludedGame(
  _household,
  'e-brass',
  'Brass: Birmingham',
  platform: 'Tabletop',
  reason: 'too long',
  excludedAt: DateTime.utc(2026, 3),
);
final ExcludedGame _catan = excludedGame(
  _household,
  'e-catan',
  'Catan',
  excludedAt: DateTime.utc(2026, 2),
);

/// #493's "Your sharing" bloc: the viewer's own collection sharing from
/// their member row, their excluded games as stored, and the writes that
/// change them, which land on the device first.
void main() {
  late FakeMemberStore members;
  late FakeCollectionSharingRepository repository;
  late FakeSyncOperationSender sender;
  late StreamController<Hydration> hydration;
  late List<CollectionSharingBloc> blocs;

  setUp(() {
    members = FakeMemberStore()
      ..setRoster(_household, [sharingMember(_household)]);
    repository = FakeCollectionSharingRepository(members: members);
    sender = FakeSyncOperationSender();
    hydration = StreamController<Hydration>.broadcast();
    blocs = [];
  });

  tearDown(() async {
    for (final bloc in blocs) {
      await bloc.close();
    }
    await hydration.close();
  });

  CollectionSharingBloc build({
    Future<void> Function()? onRetry,
    BgeLogger? logger,
  }) {
    final bloc = CollectionSharingBloc(
      householdId: _household,
      currentUserId: _me,
      repository: repository,
      households: members,
      sender: sender,
      hydration: hydration.stream,
      onRetry: onRetry,
      logger: logger,
    );
    blocs.add(bloc);
    return bloc;
  }

  /// Lets every stream and handler the last step started run.
  Future<void> settle() => pumpEventQueue();

  group('the switch', () {
    test('reflects the member row', () async {
      members.setRoster(_household, [sharingMember(_household, on: false)]);
      final bloc = build();
      await settle();

      expect(
        bloc.state.sharing,
        const CollectionSharingSwitch(on: false, waiting: false),
      );
    });

    test('is unknown while the viewer has no member row', () async {
      members.setRoster(_household, [
        sharingMember(_household, userId: 'u-someone-else'),
      ]);
      final bloc = build();
      await settle();

      expect(bloc.state.sharing, isNull);
    });

    test('a toggle shows at once, waiting, and is stored', () async {
      final bloc = build();
      await settle();

      bloc.add(const CollectionSharingToggled(on: false));
      await settle();

      expect(repository.writes, ['sharing h1 off']);
      expect(
        bloc.state.sharing,
        const CollectionSharingSwitch(on: false, waiting: true),
      );
    });

    test('shows the last toggle while the writes before it land', () async {
      final bloc = build();
      await settle();
      repository.holdWrites = true;

      bloc
        ..add(const CollectionSharingToggled(on: false))
        ..add(const CollectionSharingToggled(on: true))
        ..add(const CollectionSharingToggled(on: false));
      await settle();
      expect(bloc.state.sharing?.on, isFalse);
      expect(bloc.state.sharing?.waiting, isTrue);
      // One write at a time, in order.
      expect(repository.held, hasLength(1));

      // Each lands in turn, and the store says off, then on, then off,
      // under the choices still on their way: the switch keeps the last.
      while (repository.held.isNotEmpty) {
        repository.held.removeAt(0).complete();
        await settle();
        expect(bloc.state.sharing?.on, isFalse);
      }
      expect(repository.writes, [
        'sharing h1 off',
        'sharing h1 on',
        'sharing h1 off',
      ]);
      expect(
        bloc.state.sharing,
        const CollectionSharingSwitch(on: false, waiting: true),
      );
    });

    test('a write that fails shows the member row again, and escapes '
        'nowhere', () async {
      final bloc = build();
      await settle();
      repository.writeError = StateError('a local-only household');

      bloc.add(const CollectionSharingToggled(on: false));
      await settle();

      expect(repository.writes, isEmpty);
      expect(
        bloc.state.sharing,
        const CollectionSharingSwitch(on: true, waiting: false),
      );
    });
  });

  group('the excluded games', () {
    test("are the store's list, in its order, once it answers", () async {
      final bloc = build();
      expect(bloc.state.excludedRead, isFalse);

      repository.store(_household, [_brass, _catan]);
      await settle();

      expect(bloc.state.excludedRead, isTrue);
      expect(bloc.state.excluded, [_brass, _catan]);
    });

    test('are null, read, while nothing is stored', () async {
      final bloc = build();
      await settle();

      expect(bloc.state.excludedRead, isTrue);
      expect(bloc.state.excluded, isNull);
    });

    test('a store that fails keeps what it showed', () async {
      repository.store(_household, [_brass]);
      final bloc = build();
      await settle();

      repository.fail(_household, StateError('closed'));
      await settle();

      expect(bloc.state.excluded, [_brass]);
    });

    test('put back takes the row away at once, and stores it', () async {
      repository
        ..store(_household, [_brass, _catan])
        ..holdWrites = true;
      final bloc = build();
      await settle();

      bloc.add(const CollectionSharingPutBack('e-brass'));
      await settle();
      expect(bloc.state.excluded, [_catan]);
      expect(repository.writes, isEmpty);

      repository.holdWrites = false;
      repository.held.single.complete();
      await settle();
      expect(repository.writes, ['restore h1 e-brass']);
      expect(bloc.state.excluded, [_catan]);
    });

    test('a put back that fails brings the row back', () async {
      repository
        ..store(_household, [_brass, _catan])
        ..writeError = StateError('gone');
      final bloc = build();
      await settle();

      bloc.add(const CollectionSharingPutBack('e-brass'));
      await settle();

      expect(bloc.state.excluded, [_brass, _catan]);
    });

    test('a game excluded again after its put back shows again', () async {
      repository.store(_household, [_brass]);
      final bloc = build();
      await settle();

      bloc.add(const CollectionSharingPutBack('e-brass'));
      await settle();
      expect(bloc.state.excluded, isEmpty);

      repository.store(_household, [
        _brass.copyWith(state: ExcludedGameState.waitingToExclude),
      ]);
      await settle();
      expect(bloc.state.excluded?.single.collectionEntryId, 'e-brass');
    });

    test('a reason edit is stored, and the row shows it waiting', () async {
      repository.store(_household, [_brass, _catan]);
      final bloc = build();
      await settle();

      bloc.add(const CollectionSharingReasonEdited('e-catan', 'Mine only'));
      await settle();

      expect(repository.writes, ['reason h1 e-catan Mine only']);
      final catan = bloc.state.excluded!.first;
      expect(catan.collectionEntryId, 'e-catan');
      expect(catan.reason, 'Mine only');
      expect(catan.state, ExcludedGameState.waitingToExclude);
    });

    test('a cleared reason is sent as none', () async {
      repository.store(_household, [_brass]);
      final bloc = build();
      await settle();

      bloc.add(const CollectionSharingReasonEdited('e-brass', null));
      await settle();

      expect(repository.writes, ['reason h1 e-brass null']);
      expect(bloc.state.excluded!.single.reason, isNull);
    });

    test('writes land in the order they were asked for', () async {
      repository
        ..store(_household, [_brass])
        ..holdWrites = true;
      final bloc = build();
      await settle();

      bloc
        ..add(const CollectionSharingReasonEdited('e-brass', 'later'))
        ..add(const CollectionSharingPutBack('e-brass'));
      await settle();
      expect(repository.held, hasLength(1));
      while (repository.held.isNotEmpty) {
        repository.held.removeAt(0).complete();
        await settle();
      }

      expect(repository.writes, [
        'reason h1 e-brass later',
        'restore h1 e-brass',
      ]);
    });
  });

  // Nothing wakes the queue's drain when a write enqueues, so each write
  // sends the op it queued at once, as collection edits do (#493).
  group('sending', () {
    test('each write sends the op it queued, at once, in the order asked '
        'for', () async {
      repository.store(_household, [_brass]);
      final bloc = build();
      await settle();

      bloc
        ..add(const CollectionSharingToggled(on: false))
        ..add(const CollectionSharingReasonEdited('e-brass', 'Mine only'))
        ..add(const CollectionSharingPutBack('e-brass'));
      await settle();

      expect(sender.sent, ['q-1', 'q-2', 'q-3']);
      expect(sender.ops, [
        isA<SetCollectionSharingOperation>().having(
          (op) => op.collectionSharing,
          'collectionSharing',
          isFalse,
        ),
        isA<ExcludeGameOperation>().having(
          (op) => op.reason,
          'reason',
          'Mine only',
        ),
        isA<RestoreExcludedGameOperation>(),
      ]);
    });

    test('a write that fails sends nothing', () async {
      repository.writeError = StateError('a local-only household');
      final bloc = build();
      await settle();

      bloc.add(const CollectionSharingToggled(on: false));
      await settle();

      expect(sender.sent, isEmpty);
    });

    test('sends go one at a time, and a send under way holds no write '
        'back', () async {
      sender.holdSends = true;
      final bloc = build();
      await settle();

      bloc
        ..add(const CollectionSharingToggled(on: false))
        ..add(const CollectionSharingToggled(on: true));
      await settle();
      expect(repository.writes, ['sharing h1 off', 'sharing h1 on']);
      expect(sender.held, hasLength(1));

      sender.held.removeAt(0).complete();
      await settle();
      expect(sender.sent, ['q-1']);
      sender.held.removeAt(0).complete();
      await settle();
      expect(sender.sent, ['q-1', 'q-2']);
    });

    for (final (name, fail)
        in <(String, void Function(FakeSyncOperationSender))>[
          (
            'stays queued',
            (sender) => sender.answer = SyncFailed(
              SyncFailure.unreachable,
              StateError('offline'),
            ),
          ),
          (
            'is parked',
            (sender) => sender.answer = SyncParked(StateError('refused')),
          ),
          (
            "can't be claimed",
            (sender) => sender.claimError = StateError('disposed'),
          ),
        ]) {
      test('a send that $name changes nothing the user sees, and escapes '
          'nowhere', () async {
        Future<List<CollectionSharingState>> run() async {
          members.setRoster(_household, [sharingMember(_household)]);
          repository.store(_household, [_brass, _catan]);
          final bloc = build();
          final states = <CollectionSharingState>[];
          final listening = bloc.stream.listen(states.add);
          await settle();
          bloc
            ..add(const CollectionSharingToggled(on: false))
            ..add(const CollectionSharingReasonEdited('e-catan', 'Mine'))
            ..add(const CollectionSharingPutBack('e-brass'));
          await settle();
          await listening.cancel();
          return states;
        }

        final delivered = await run();
        expect(sender.attempted, ['q-1', 'q-2', 'q-3']);
        fail(sender);
        repository = FakeCollectionSharingRepository(members: members);
        final failed = await run();

        // Each run sends every change it queued, the failing one included.
        expect(sender.attempted, ['q-1', 'q-2', 'q-3', 'q-1', 'q-2', 'q-3']);
        expect(failed, delivered);
      });
    }

    test("a claim that fails is logged without the reason's text", () async {
      final logger = _MockBgeLogger();
      sender.claimError = StateError('claim of reason Mine only failed');
      repository.store(_household, [_brass]);
      final bloc = build(logger: logger);
      await settle();

      bloc.add(const CollectionSharingReasonEdited('e-brass', 'Mine only'));
      await settle();

      final logged = verify(
        () => logger.error(
          captureAny(),
          error: captureAny(named: 'error'),
          stackTrace: any(named: 'stackTrace'),
          context: captureAny(named: 'context'),
        ),
      ).captured;
      expect(logged[1], isNull);
      expect('$logged', isNot(contains('Mine only')));
    });
  });

  group('the refresh', () {
    test('a failed pass says the list may be out of date', () async {
      final bloc = build();
      await settle();

      hydration.add(
        const Hydration(state: HydrationState.failed, lastPassFailed: true),
      );
      await settle();

      expect(bloc.state.refreshFailed, isTrue);
      expect(bloc.state.refreshing, isFalse);
    });

    test('a retry runs one pass, and says so while it runs', () async {
      final pass = Completer<void>();
      var runs = 0;
      final bloc = build(
        onRetry: () {
          runs++;
          return pass.future;
        },
      );
      await settle();

      bloc
        ..add(const CollectionSharingRetryRequested())
        ..add(const CollectionSharingRetryRequested());
      await settle();
      expect(bloc.state.refreshing, isTrue);
      expect(runs, 1);

      pass.complete();
      await settle();
      expect(bloc.state.refreshing, isFalse);
    });

    test('says when a read is running, whoever started it', () async {
      final bloc = build();
      await settle();
      expect(bloc.state.reading, isFalse);

      // The section's own read, on its opening: no retry asked for it.
      hydration.add(const Hydration(state: HydrationState.running));
      await settle();
      expect(bloc.state.reading, isTrue);
      expect(bloc.state.refreshing, isFalse);

      hydration.add(
        const Hydration(state: HydrationState.refreshed, everRefreshed: true),
      );
      await settle();
      expect(bloc.state.reading, isFalse);
    });

    test('without a pass to run a retry does nothing', () async {
      final bloc = build();
      await settle();

      bloc.add(const CollectionSharingRetryRequested());
      await settle();

      expect(bloc.state.refreshing, isFalse);
    });
  });
}
