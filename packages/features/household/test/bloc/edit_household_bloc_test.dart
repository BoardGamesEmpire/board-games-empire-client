import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

class MockHouseholdRemote extends Mock implements HouseholdRemoteDataSource {}

class MockHouseholdRepository extends Mock implements HouseholdRepository {}

class _MockBgeLogger extends Mock implements BgeLogger {}

Household _household({
  String name = 'Den',
  String? description,
  MemberInvitePolicy? policy = MemberInvitePolicy.needsApproval,
  Reach reach = Reach.unknown,
  String? languageTagId,
  LanguageTagRef? language,
  Reach gamePoolReach = Reach.unknown,
}) => Household(
  id: 'hh_1',
  name: name,
  description: description,
  reach: reach,
  languageTagId: languageTagId ?? language?.id,
  language: language,
  settings: policy == null
      ? null
      : HouseholdSettings(
          memberInvitePolicy: policy,
          gamePoolReach: gamePoolReach,
        ),
  createdAt: DateTime.utc(2026, 10),
  updatedAt: DateTime.utc(2026, 10),
);

const _portuguese = LanguageTagRef(
  id: 'lt_pt',
  tag: 'pt-BR',
  name: 'Portuguese (Brazil)',
);

const _french = LanguageTagRef(id: 'lt_fr', tag: 'fr', name: 'French');

/// A household whose reach, language and game pool reach this app has read
/// (#123).
Household _reaching({
  String name = 'Den',
  Reach reach = Reach.friends,
  Reach gamePoolReach = Reach.friends,
}) => _household(
  name: name,
  reach: reach,
  language: _portuguese,
  gamePoolReach: gamePoolReach,
);

/// What the server answers a game pool reach wider than the household's
/// reach (backend `settingsWithinHouseholdReach`): a 400 naming its code.
const _gamePoolRefusal = <String, Object?>{
  'statusCode': 400,
  'error': 'Bad Request',
  'message':
      "A household's game pool can't reach further than the household "
      'itself. Let friends see the household first.',
  'code': 'GAME_POOL_REACH_WIDER_THAN_HOUSEHOLD',
};

void main() {
  late MockHouseholdRemote remote;
  late MockHouseholdRepository repository;
  late int refreshes;

  setUpAll(() {
    registerFallbackValue(HouseholdUpdate(name: 'x'));
    registerFallbackValue(_household());
  });

  setUp(() {
    remote = MockHouseholdRemote();
    repository = MockHouseholdRepository();
    refreshes = 0;
    when(() => repository.cacheHousehold(any())).thenAnswer((_) async {});
  });

  EditHouseholdBloc build({Household? original}) => EditHouseholdBloc(
    original: original ?? _household(),
    remote: remote,
    repository: repository,
    onRefresh: () async => refreshes++,
  );

  void answer(Household household) =>
      when(() => remote.updateHousehold(any(), any()))
          .thenAnswer((_) async => household);

  void fail(Object error) =>
      when(() => remote.updateHousehold(any(), any())).thenThrow(error);

  HouseholdUpdate sent() =>
      verify(() => remote.updateHousehold('hh_1', captureAny())).captured.single
          as HouseholdUpdate;

  group('what is sent', () {
    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'a save with nothing changed sends nothing',
      // The server answers an empty patch with a 400.
      build: build,
      act: (bloc) => bloc.add(
        const EditHouseholdSubmitted(
          name: 'Den',
          memberInvitePolicy: MemberInvitePolicy.needsApproval,
        ),
      ),
      expect: () => [EditHouseholdSaved(_household(), changed: false)],
      verify: (_) {
        verifyNever(() => remote.updateHousehold(any(), any()));
        verifyNever(() => repository.cacheHousehold(any()));
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'only the fields that changed are sent',
      // Another admin may have renamed the household since this form
      // opened. Sending the unchanged name back would revert theirs.
      setUp: () => answer(_household(policy: MemberInvitePolicy.off)),
      build: build,
      act: (bloc) => bloc.add(
        const EditHouseholdSubmitted(
          name: 'Den',
          memberInvitePolicy: MemberInvitePolicy.off,
        ),
      ),
      verify: (_) {
        final update = sent();
        expect(update.name, isNull);
        expect(update.description, isNull);
        expect(update.clearDescription, isFalse);
        expect(update.memberInvitePolicy, MemberInvitePolicy.off);
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'a changed name is sent',
      setUp: () => answer(_household(name: 'Annex')),
      build: build,
      act: (bloc) => bloc.add(
        const EditHouseholdSubmitted(
          name: 'Annex',
          memberInvitePolicy: MemberInvitePolicy.needsApproval,
        ),
      ),
      verify: (_) {
        final update = sent();
        expect(update.name, 'Annex');
        expect(update.memberInvitePolicy, isNull);
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'emptying the description clears it',
      setUp: () => answer(_household()),
      build: () => build(original: _household(description: 'Board games')),
      act: (bloc) => bloc.add(const EditHouseholdSubmitted(name: 'Den')),
      verify: (_) {
        final update = sent();
        expect(update.clearDescription, isTrue);
        expect(update.description, isNull);
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'a changed description is sent',
      setUp: () => answer(_household(description: 'Card games')),
      build: () => build(original: _household(description: 'Board games')),
      act: (bloc) => bloc.add(
        const EditHouseholdSubmitted(name: 'Den', description: 'Card games'),
      ),
      verify: (_) {
        final update = sent();
        expect(update.description, 'Card games');
        expect(update.clearDescription, isFalse);
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'an untouched empty description stays unchanged',
      setUp: () => answer(_household(name: 'Annex')),
      build: build,
      act: (bloc) => bloc.add(const EditHouseholdSubmitted(name: 'Annex')),
      verify: (_) {
        final update = sent();
        expect(update.description, isNull);
        expect(update.clearDescription, isFalse);
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'an untouched name another client stored untrimmed is not sent',
      // The form trims what it hands over and the server does not, so
      // " Den " comes back as "Den". Sending it would overwrite a rename
      // made since the form opened.
      setUp: () => answer(_household(policy: MemberInvitePolicy.off)),
      build: () => build(original: _household(name: ' Den ')),
      act: (bloc) => bloc.add(
        const EditHouseholdSubmitted(
          name: 'Den',
          memberInvitePolicy: MemberInvitePolicy.off,
        ),
      ),
      verify: (_) {
        final update = sent();
        expect(update.name, isNull);
        expect(update.memberInvitePolicy, MemberInvitePolicy.off);
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'an untouched description stored untrimmed is not sent',
      setUp: () => answer(_household(name: 'Annex')),
      build: () => build(original: _household(description: 'Board games\n')),
      act: (bloc) => bloc.add(
        const EditHouseholdSubmitted(name: 'Annex', description: 'Board games'),
      ),
      verify: (_) {
        final update = sent();
        expect(update.description, isNull);
        expect(update.clearDescription, isFalse);
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'an untouched whitespace-only description is not cleared',
      setUp: () => answer(_household(name: 'Annex')),
      build: () => build(original: _household(description: '  ')),
      act: (bloc) => bloc.add(const EditHouseholdSubmitted(name: 'Annex')),
      verify: (_) {
        final update = sent();
        expect(update.description, isNull);
        expect(update.clearDescription, isFalse);
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'no policy chosen leaves the policy alone',
      // The cache had no policy, or one this client doesn't know, so the
      // form preselected nothing.
      setUp: () => answer(_household(name: 'Annex')),
      build: () => build(original: _household(policy: null)),
      act: (bloc) => bloc.add(const EditHouseholdSubmitted(name: 'Annex')),
      verify: (_) => expect(sent().memberInvitePolicy, isNull),
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'a policy chosen where the cache had none is sent',
      setUp: () => answer(_household()),
      build: () => build(original: _household(policy: null)),
      act: (bloc) => bloc.add(
        const EditHouseholdSubmitted(
          name: 'Den',
          memberInvitePolicy: MemberInvitePolicy.direct,
        ),
      ),
      verify: (_) =>
          expect(sent().memberInvitePolicy, MemberInvitePolicy.direct),
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'sends only the fields that changed',
      // The household narrowed to its members, and its game pool with it
      // (#123). The name, the policy and the language come back as the
      // form opened with them, and sending them would overwrite whatever
      // another device wrote since.
      setUp: () => answer(
        _reaching(reach: Reach.private, gamePoolReach: Reach.private),
      ),
      build: () => build(original: _reaching()),
      act: (bloc) => bloc.add(
        const EditHouseholdSubmitted(
          name: 'Den',
          memberInvitePolicy: MemberInvitePolicy.needsApproval,
          reach: Reach.private,
          language: _portuguese,
          gamePoolReach: Reach.private,
        ),
      ),
      verify: (_) {
        final update = sent();
        expect(update.reach, Reach.private);
        expect(update.gamePoolReach, Reach.private);
        expect(update.language, isNull);
        expect(update.name, isNull);
        expect(update.description, isNull);
        expect(update.clearDescription, isFalse);
        expect(update.memberInvitePolicy, isNull);
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'reach, language and game pool reach handed back as they were send '
      'nothing',
      // The form hands over what it holds, a stored rung it doesn't offer
      // included.
      build: () => build(
        original: _reaching(reach: Reach.public, gamePoolReach: Reach.public),
      ),
      act: (bloc) => bloc.add(
        const EditHouseholdSubmitted(
          name: 'Den',
          memberInvitePolicy: MemberInvitePolicy.needsApproval,
          reach: Reach.public,
          language: _portuguese,
          gamePoolReach: Reach.public,
        ),
      ),
      expect: () => [
        EditHouseholdSaved(
          _reaching(reach: Reach.public, gamePoolReach: Reach.public),
          changed: false,
        ),
      ],
      verify: (_) => verifyNever(() => remote.updateHousehold(any(), any())),
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'no reach, language or game pool reach chosen leaves them alone',
      // A household cached before they were read: the form chose to leave
      // each as it is, and only the name changed.
      setUp: () => answer(_household(name: 'Annex')),
      build: build,
      act: (bloc) => bloc.add(
        const EditHouseholdSubmitted(
          name: 'Annex',
          memberInvitePolicy: MemberInvitePolicy.needsApproval,
        ),
      ),
      verify: (_) {
        final update = sent();
        expect(update.name, 'Annex');
        expect(update.reach, isNull);
        expect(update.language, isNull);
        expect(update.gamePoolReach, isNull);
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'a reach and a game pool reach chosen where the cache had none are '
      'sent',
      setUp: () => answer(
        _household(reach: Reach.friends, gamePoolReach: Reach.private),
      ),
      build: () => build(original: _household(policy: null)),
      act: (bloc) => bloc.add(
        const EditHouseholdSubmitted(
          name: 'Den',
          reach: Reach.friends,
          gamePoolReach: Reach.private,
        ),
      ),
      verify: (_) {
        final update = sent();
        expect(update.reach, Reach.friends);
        expect(update.gamePoolReach, Reach.private);
        expect(update.name, isNull);
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'a changed language is sent, and nothing else',
      setUp: () => answer(_reaching()),
      build: () => build(original: _reaching()),
      act: (bloc) => bloc.add(
        const EditHouseholdSubmitted(
          name: 'Den',
          memberInvitePolicy: MemberInvitePolicy.needsApproval,
          reach: Reach.friends,
          language: _french,
          gamePoolReach: Reach.friends,
        ),
      ),
      verify: (_) {
        final update = sent();
        expect(update.language, _french);
        expect(update.reach, isNull);
        expect(update.gamePoolReach, isNull);
        expect(update.name, isNull);
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'a language the cache held only by id is sent when picked, so its name '
      'is cached',
      // The cache holds the tag's id and not its name, so the form showed
      // none and the user picked the one the household already has. Left
      // out, the save would send nothing and cache nothing, and the name the
      // user just saw would be lost.
      setUp: () => answer(_household(language: _portuguese)),
      build: () => build(original: _household(languageTagId: 'lt_pt')),
      act: (bloc) => bloc.add(
        const EditHouseholdSubmitted(
          name: 'Den',
          memberInvitePolicy: MemberInvitePolicy.needsApproval,
          language: _portuguese,
        ),
      ),
      expect: () => [
        const EditHouseholdSaving(),
        EditHouseholdSaved(_household(language: _portuguese)),
      ],
      verify: (_) {
        final update = sent();
        expect(update.name, isNull);
        expect(update.language, _portuguese);
        verify(
          () => repository.cacheHousehold(_household(language: _portuguese)),
        ).called(1);
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'a language equal to the one the cache holds by name is not sent',
      setUp: () => answer(_household(name: 'Annex', language: _portuguese)),
      build: () => build(original: _household(language: _portuguese)),
      act: (bloc) => bloc.add(
        const EditHouseholdSubmitted(
          name: 'Annex',
          memberInvitePolicy: MemberInvitePolicy.needsApproval,
          language: _portuguese,
        ),
      ),
      verify: (_) {
        final update = sent();
        expect(update.name, 'Annex');
        expect(update.language, isNull);
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'a language chosen where the household had none is sent',
      setUp: () => answer(_household(language: _portuguese)),
      build: build,
      act: (bloc) => bloc.add(
        const EditHouseholdSubmitted(
          name: 'Den',
          memberInvitePolicy: MemberInvitePolicy.needsApproval,
          language: _portuguese,
        ),
      ),
      verify: (_) => expect(sent().language, _portuguese),
    );
  });

  group('the answer', () {
    final answered = _household(name: 'Annex');

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'the answer is cached and reported',
      setUp: () => answer(answered),
      build: build,
      act: (bloc) => bloc.add(const EditHouseholdSubmitted(name: 'Annex')),
      expect: () => [const EditHouseholdSaving(), EditHouseholdSaved(answered)],
      verify: (_) {
        verify(() => repository.cacheHousehold(answered)).called(1);
        expect(refreshes, 0);
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'a failed cache write still reports saved',
      // The server accepted the edit, and the next hydrate brings it.
      setUp: () {
        answer(answered);
        when(() => repository.cacheHousehold(any()))
            .thenThrow(StateError('scope disposed'));
      },
      build: build,
      act: (bloc) => bloc.add(const EditHouseholdSubmitted(name: 'Annex')),
      expect: () => [const EditHouseholdSaving(), EditHouseholdSaved(answered)],
    );

    test('a second submit while saving sends nothing', () async {
      final reply = Completer<Household>();
      when(() => remote.updateHousehold(any(), any()))
          .thenAnswer((_) => reply.future);
      final bloc = build();
      addTearDown(bloc.close);

      bloc
        ..add(const EditHouseholdSubmitted(name: 'Annex'))
        ..add(const EditHouseholdSubmitted(name: 'Annex'));
      await Future<void>.delayed(Duration.zero);
      reply.complete(answered);
      await Future<void>.delayed(Duration.zero);

      verify(() => remote.updateHousehold(any(), any())).called(1);
      expect(bloc.state, EditHouseholdSaved(answered));
    });

    test('a submit once saved is ignored', () async {
      answer(answered);
      final bloc = build();
      addTearDown(bloc.close);

      bloc.add(const EditHouseholdSubmitted(name: 'Annex'));
      await Future<void>.delayed(Duration.zero);
      bloc.add(const EditHouseholdSubmitted(name: 'Elsewhere'));
      await Future<void>.delayed(Duration.zero);

      verify(() => remote.updateHousehold(any(), any())).called(1);
      expect(bloc.state, EditHouseholdSaved(answered));
    });
  });

  group('failures', () {
    void expectFailure(
      String description, {
      required Object error,
      required EditHouseholdFailure reason,
      required bool refreshed,
      EditHouseholdSubmitted event = const EditHouseholdSubmitted(
        name: 'Annex',
      ),
    }) {
      blocTest<EditHouseholdBloc, EditHouseholdState>(
        description,
        setUp: () => fail(error),
        build: build,
        act: (bloc) => bloc.add(event),
        expect: () => [
          const EditHouseholdSaving(),
          EditHouseholdFailed(reason),
        ],
        verify: (_) {
          verifyNever(() => repository.cacheHousehold(any()));
          expect(refreshes, refreshed ? 1 : 0);
        },
      );
    }

    expectFailure(
      'an unreachable server is offline',
      error: const HouseholdRemoteTransientException('down'),
      reason: EditHouseholdFailure.offline,
      refreshed: false,
    );

    expectFailure(
      'a household that is gone says so, and refreshes',
      // The refresh, not this answer, removes it from the cache.
      error: const HouseholdNotFoundException('gone', statusCode: 404),
      reason: EditHouseholdFailure.gone,
      refreshed: true,
    );

    expectFailure(
      'a 403 is refused, and refreshes',
      // The viewer's role may have changed on another device.
      error: const HouseholdRemotePermanentException('no', statusCode: 403),
      reason: EditHouseholdFailure.refused,
      refreshed: true,
    );

    expectFailure(
      'a 400 is invalid',
      error: const HouseholdRemotePermanentException('bad', statusCode: 400),
      reason: EditHouseholdFailure.invalid,
      refreshed: false,
    );

    expectFailure(
      'a game pool wider than the household says the household narrowed, '
      'and refreshes',
      // The form's own cap never sends one. Another device narrowed the
      // household under the open form, or this app could not read its
      // reach. The form's copy can't change while it is open, so a retry
      // meets the same refusal: the refresh is for the next time it opens.
      error: const HouseholdRemotePermanentException(
        'bad',
        statusCode: 400,
        cause: _gamePoolRefusal,
        code: HouseholdErrorCode.gamePoolReachWiderThanHousehold,
      ),
      event: const EditHouseholdSubmitted(
        name: 'Den',
        memberInvitePolicy: MemberInvitePolicy.needsApproval,
        gamePoolReach: Reach.friends,
      ),
      reason: EditHouseholdFailure.householdNarrowed,
      refreshed: true,
    );

    expectFailure(
      'a success this device could not read is unexpected, and refreshes',
      // The server most likely saved the edit, so the cache is behind.
      error: const HouseholdRemotePermanentException('?', statusCode: 200),
      reason: EditHouseholdFailure.unexpected,
      refreshed: true,
    );

    expectFailure(
      'an unreadable success that is transient still refreshes',
      // A decode that could not start says nothing about what was saved.
      error: const HouseholdRemoteTransientException('?', statusCode: 200),
      reason: EditHouseholdFailure.unexpected,
      refreshed: true,
    );

    expectFailure(
      'any other permanent failure is unexpected',
      error: const HouseholdRemotePermanentException('?', statusCode: 409),
      reason: EditHouseholdFailure.unexpected,
      refreshed: false,
    );

    expectFailure(
      'anything else is unexpected',
      error: StateError('boom'),
      reason: EditHouseholdFailure.unexpected,
      refreshed: false,
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'a refresh that fails never surfaces',
      setUp: () => fail(const HouseholdNotFoundException('gone')),
      build: () => EditHouseholdBloc(
        original: _household(),
        remote: remote,
        repository: repository,
        onRefresh: () async => throw StateError('offline'),
      ),
      act: (bloc) => bloc.add(const EditHouseholdSubmitted(name: 'Annex')),
      expect: () => [
        const EditHouseholdSaving(),
        const EditHouseholdFailed(EditHouseholdFailure.gone),
      ],
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'an edit after a failure returns to editing',
      setUp: () => fail(const HouseholdRemoteTransientException('down')),
      build: build,
      act: (bloc) async {
        bloc.add(const EditHouseholdSubmitted(name: 'Annex'));
        await Future<void>.delayed(Duration.zero);
        bloc.add(const EditHouseholdEdited());
      },
      expect: () => [
        const EditHouseholdSaving(),
        const EditHouseholdFailed(EditHouseholdFailure.offline),
        const EditHouseholdEditing(),
      ],
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'an edit with no failure on show changes nothing',
      build: build,
      act: (bloc) => bloc.add(const EditHouseholdEdited()),
      expect: () => const <EditHouseholdState>[],
    );
  });

  group('after a save that may have landed', () {
    // The first save is answered with a 2xx this device could not read, so
    // the server most likely holds it; the second is answered.
    void failThenAnswer(HouseholdRemoteException error) {
      var calls = 0;
      when(() => remote.updateHousehold(any(), any())).thenAnswer((_) async {
        if (calls++ == 0) throw error;
        return _household();
      });
    }

    const unreadable = HouseholdRemotePermanentException('?', statusCode: 200);

    List<HouseholdUpdate> sentAll() =>
        verify(() => remote.updateHousehold('hh_1', captureAny())).captured
            .cast<HouseholdUpdate>();

    Future<void> submitTwice(
      EditHouseholdBloc bloc,
      EditHouseholdSubmitted first,
      EditHouseholdSubmitted second,
    ) async {
      bloc.add(first);
      await Future<void>.delayed(Duration.zero);
      bloc
        ..add(const EditHouseholdEdited())
        ..add(second);
    }

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'a name changed back is sent, not read as no change',
      setUp: () => failThenAnswer(unreadable),
      build: build,
      act: (bloc) => submitTwice(
        bloc,
        const EditHouseholdSubmitted(
          name: 'Annex',
          memberInvitePolicy: MemberInvitePolicy.needsApproval,
        ),
        const EditHouseholdSubmitted(
          name: 'Den',
          memberInvitePolicy: MemberInvitePolicy.needsApproval,
        ),
      ),
      expect: () => [
        const EditHouseholdSaving(),
        const EditHouseholdFailed(EditHouseholdFailure.unexpected),
        const EditHouseholdEditing(),
        const EditHouseholdSaving(),
        EditHouseholdSaved(_household()),
      ],
      verify: (_) {
        final second = sentAll().last;
        expect(second.name, 'Den');
        // Only what the first save carried: the policy was never sent.
        expect(second.memberInvitePolicy, isNull);
        expect(second.description, isNull);
        expect(second.clearDescription, isFalse);
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'a description added and then taken away is cleared',
      setUp: () => failThenAnswer(unreadable),
      build: build,
      act: (bloc) => submitTwice(
        bloc,
        const EditHouseholdSubmitted(name: 'Den', description: 'Cosy'),
        const EditHouseholdSubmitted(name: 'Den'),
      ),
      verify: (_) {
        final second = sentAll().last;
        expect(second.clearDescription, isTrue);
        expect(second.name, isNull);
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'a policy changed back is sent',
      setUp: () => failThenAnswer(unreadable),
      build: build,
      act: (bloc) => submitTwice(
        bloc,
        const EditHouseholdSubmitted(
          name: 'Den',
          memberInvitePolicy: MemberInvitePolicy.direct,
        ),
        const EditHouseholdSubmitted(
          name: 'Den',
          memberInvitePolicy: MemberInvitePolicy.needsApproval,
        ),
      ),
      verify: (_) => expect(
        sentAll().last.memberInvitePolicy,
        MemberInvitePolicy.needsApproval,
      ),
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'a maybe-saved reach is sent again',
      // Put back to the rung the form opened with. The server may hold the
      // wider one, so the old one is sent, not read as no change.
      setUp: () => failThenAnswer(unreadable),
      build: () => build(original: _reaching(reach: Reach.private)),
      act: (bloc) => submitTwice(
        bloc,
        const EditHouseholdSubmitted(
          name: 'Den',
          memberInvitePolicy: MemberInvitePolicy.needsApproval,
          reach: Reach.friends,
          language: _portuguese,
          gamePoolReach: Reach.friends,
        ),
        const EditHouseholdSubmitted(
          name: 'Den',
          memberInvitePolicy: MemberInvitePolicy.needsApproval,
          reach: Reach.private,
          language: _portuguese,
          gamePoolReach: Reach.friends,
        ),
      ),
      verify: (_) {
        final [first, second] = sentAll();
        expect(first.reach, Reach.friends);
        expect(second.reach, Reach.private);
        // Only what the first save carried.
        expect(second.gamePoolReach, isNull);
        expect(second.language, isNull);
        expect(second.name, isNull);
        expect(second.memberInvitePolicy, isNull);
      },
    );

    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'a maybe-saved language and game pool reach are sent again',
      setUp: () => failThenAnswer(unreadable),
      build: () => build(original: _reaching()),
      act: (bloc) => submitTwice(
        bloc,
        const EditHouseholdSubmitted(
          name: 'Den',
          memberInvitePolicy: MemberInvitePolicy.needsApproval,
          reach: Reach.friends,
          language: _french,
          gamePoolReach: Reach.private,
        ),
        const EditHouseholdSubmitted(
          name: 'Den',
          memberInvitePolicy: MemberInvitePolicy.needsApproval,
          reach: Reach.friends,
          language: _portuguese,
          gamePoolReach: Reach.friends,
        ),
      ),
      verify: (_) {
        final second = sentAll().last;
        expect(second.language, _portuguese);
        expect(second.gamePoolReach, Reach.friends);
        expect(second.reach, isNull);
      },
    );

    void expectSentBack(
      String description, {
      required HouseholdRemoteException error,
    }) {
      blocTest<EditHouseholdBloc, EditHouseholdState>(
        description,
        setUp: () => failThenAnswer(error),
        build: build,
        act: (bloc) => submitTwice(
          bloc,
          const EditHouseholdSubmitted(name: 'Annex'),
          const EditHouseholdSubmitted(name: 'Den'),
        ),
        verify: (_) => expect(sentAll().last.name, 'Den'),
      );
    }

    void expectNothingSentBack(
      String description, {
      required HouseholdRemoteException error,
      required EditHouseholdFailure reason,
    }) {
      blocTest<EditHouseholdBloc, EditHouseholdState>(
        description,
        setUp: () => failThenAnswer(error),
        build: build,
        act: (bloc) => submitTwice(
          bloc,
          const EditHouseholdSubmitted(name: 'Annex'),
          const EditHouseholdSubmitted(name: 'Den'),
        ),
        expect: () => [
          const EditHouseholdSaving(),
          EditHouseholdFailed(reason),
          const EditHouseholdEditing(),
          EditHouseholdSaved(_household(), changed: false),
        ],
      );
    }

    expectSentBack(
      'a save with no answer may have landed',
      // A timeout after the request went out.
      error: const HouseholdRemoteTransientException('timed out'),
    );

    expectSentBack(
      'a save the server failed on may have landed',
      // A gateway timing out, or a failure after the write.
      error: const HouseholdRemoteTransientException('?', statusCode: 504),
    );

    expectNothingSentBack(
      'a save turned away for a retry leaves nothing to send back',
      error: const HouseholdRemoteTransientException('slow', statusCode: 429),
      reason: EditHouseholdFailure.offline,
    );

    expectNothingSentBack(
      'a 401 is reported as unexpected, not offline, and does not count as '
      'maybe-saved',
      error: const HouseholdRemoteTransientException('no', statusCode: 401),
      reason: EditHouseholdFailure.unexpected,
    );

    late _MockBgeLogger logger;
    blocTest<EditHouseholdBloc, EditHouseholdState>(
      'a 401 is logged, like every other unexpected failure',
      setUp: () {
        logger = _MockBgeLogger();
        when(
          () => remote.updateHousehold(any(), any()),
        ).thenThrow(
          const HouseholdRemoteTransientException('no', statusCode: 401),
        );
      },
      build: () => EditHouseholdBloc(
        original: _household(),
        remote: remote,
        repository: repository,
        logger: logger,
      ),
      act: (bloc) => bloc.add(const EditHouseholdSubmitted(name: 'Annex')),
      verify: (_) => verify(
        () => logger.warn(
          'Household edit refused: the session was rejected',
          error: any(named: 'error'),
          stackTrace: any(named: 'stackTrace'),
        ),
      ).called(1),
    );

    expectNothingSentBack(
      'a save the server refused leaves nothing to send back',
      error: const HouseholdRemotePermanentException('bad', statusCode: 400),
      reason: EditHouseholdFailure.invalid,
    );
  });
}
