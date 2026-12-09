import 'dart:convert';

import 'package:models/domain.dart';
import 'package:test/test.dart';

void main() {
  group('CreateHouseholdOperation', () {
    test('type discriminator is create_household', () {
      expect(CreateHouseholdOperation.type, equals('create_household'));
    });

    test('toJson omits null optional fields', () {
      const op = CreateHouseholdOperation(
        localId: 'hh_local_1',
        name: 'Game Night HQ',
      );

      final json = op.toJson();
      expect(json['type'], equals('create_household'));
      expect(json['local_id'], equals('hh_local_1'));
      expect(json['name'], equals('Game Night HQ'));
      expect(json.containsKey('description'), isFalse);
      expect(json.containsKey('image'), isFalse);
      expect(json.containsKey('reach'), isFalse);
      expect(json.containsKey('language'), isFalse);
      expect(json.containsKey('visibility'), isFalse);
    });

    test('toJson includes optional fields when set', () {
      const op = CreateHouseholdOperation(
        localId: 'hh_local_1',
        name: 'Game Night HQ',
        description: 'Where we play',
        image: 'https://example.test/hh.png',
        reach: Reach.friends,
      );

      final json = op.toJson();
      expect(json['description'], equals('Where we play'));
      expect(json['image'], equals('https://example.test/hh.png'));
      expect(json['reach'], equals('Friends'));
    });

    test('round-trips through fromJson preserving all fields', () {
      const op = CreateHouseholdOperation(
        localId: 'hh_local_1',
        name: 'Game Night HQ',
        description: 'Where we play',
        image: 'https://example.test/hh.png',
        reach: Reach.friends,
      );

      final round = CreateHouseholdOperation.fromJson(op.toJson());
      expect(round.localId, equals('hh_local_1'));
      expect(round.name, equals('Game Night HQ'));
      expect(round.description, equals('Where we play'));
      expect(round.image, equals('https://example.test/hh.png'));
      expect(round.reach, equals(Reach.friends));
    });

    test('a create round-trips its reach as a wire name', () {
      for (final reach in Reach.ladder) {
        final op = CreateHouseholdOperation(
          localId: 'hh_local_1',
          name: 'Game Night HQ',
          reach: reach,
        );

        expect(op.toJson()['reach'], reach.toWire());
        expect(CreateHouseholdOperation.fromJson(op.toJson()).reach, reach);
      }
    });

    test('a create cannot hold Reach.unknown, which has no wire name', () {
      expect(
        () => CreateHouseholdOperation(
          localId: 'hh_local_1',
          name: 'Game Night HQ',
          reach: Reach.unknown,
        ),
        throwsA(isA<AssertionError>()),
      );
    });

    test('an old create JSON holding visibility and language decodes with no '
        'reach', () {
      final round = CreateHouseholdOperation.fromJson({
        'type': 'create_household',
        'local_id': 'hh_local_1',
        'name': 'Game Night HQ',
        'language': 'pt-BR',
        'visibility': 'Friends',
      });

      expect(round.reach, isNull);
      expect(round.name, equals('Game Night HQ'));
      expect(round.toJson().containsKey('language'), isFalse);
      expect(round.toJson().containsKey('visibility'), isFalse);
    });

    test('an unknown reach name decodes as no reach', () {
      final round = CreateHouseholdOperation.fromJson({
        'type': 'create_household',
        'local_id': 'hh_local_1',
        'name': 'Game Night HQ',
        'reach': 'Galactic',
      });

      expect(round.reach, isNull);
      expect(round.toJson().containsKey('reach'), isFalse);
    });

    test('optional fields survive a round-trip as null', () {
      const op = CreateHouseholdOperation(
        localId: 'hh_local_1',
        name: 'Game Night HQ',
      );

      final round = CreateHouseholdOperation.fromJson(op.toJson());
      expect(round.description, isNull);
      expect(round.image, isNull);
      expect(round.reach, isNull);
    });

    test('serialized string round-trips via SyncOperation.deserialize', () {
      const op = CreateHouseholdOperation(
        localId: 'hh_local_1',
        name: 'Game Night HQ',
      );

      final decoded = SyncOperation.deserialize(op.serialized);
      expect(decoded, isA<CreateHouseholdOperation>());
      final typed = decoded as CreateHouseholdOperation;
      expect(typed.localId, equals('hh_local_1'));
      expect(typed.name, equals('Game Night HQ'));
    });

    test("localIdOf reads the id out of a create this build can't "
        'decode', () {
      const op = CreateHouseholdOperation(
        localId: 'hh_local_1',
        name: 'Game Night HQ',
      );
      // A later field a newer build wrote as something this one can't read.
      final newer = jsonEncode({...op.toJson(), 'name': 7});
      expect(() => SyncOperation.deserialize(newer), throwsA(isA<TypeError>()));

      expect(CreateHouseholdOperation.localIdOf(newer), 'hh_local_1');
      expect(CreateHouseholdOperation.localIdOf(op.serialized), 'hh_local_1');
    });

    test('localIdOf answers null for anything but a household create with an '
        'id', () {
      final notCreates = {
        'not JSON': '{not json',
        'not an object': '[]',
        'an event create': jsonEncode({
          'type': CreateEventOperation.type,
          'local_id': 'ev_local_1',
        }),
        'a collection op': const RemoveFromCollectionOperation(
          collectionId: 'col_1',
        ).serialized,
        'no local_id': jsonEncode({'type': CreateHouseholdOperation.type}),
        'a local_id that is not a string': jsonEncode({
          'type': CreateHouseholdOperation.type,
          'local_id': 7,
        }),
      };

      for (final MapEntry(key: reason, value: payload) in notCreates.entries) {
        expect(
          CreateHouseholdOperation.localIdOf(payload),
          isNull,
          reason: reason,
        );
      }
    });
  });

  group('CreateEventOperation', () {
    // Every field set, each to a value no other field holds, so a field read
    // back into the wrong place shows.
    final full = CreateEventOperation(
      localId: 'ev_local_1',
      draft: EventDraft(
        title: 'Game night',
        householdId: 'hh-1',
        description: 'Bring snacks.',
        location: 'Kitchen table',
        url: 'https://example.test/events/1',
        type: EventType.strategyNight,
        reach: Reach.friendsOfFriends,
        schedulingMode: EventSchedulingMode.poll,
        occurrences: [
          EventOccurrenceDraft(
            label: 'First Friday',
            startDate: DateTime.utc(2026, 11, 6, 18),
            endDate: DateTime.utc(2026, 11, 6, 22, 30),
            location: 'Back room',
          ),
          const EventOccurrenceDraft(),
        ],
        policy: const EventPolicyDraft(
          allowMemberInvites: false,
          gameAdditionMode: GameAdditionMode.requiresVote,
          voteThresholdType: VoteThresholdType.supermajority,
          voteThresholdValue: 66,
          voteQuorumType: VoteQuorumType.fixedCount,
          voteQuorumValue: 3,
          votingWindowHours: 48,
        ),
        inviteUserIds: const ['user-b', 'user-c'],
      ),
    );

    const titleOnly = CreateEventOperation(
      localId: 'ev_local_2',
      draft: EventDraft(title: 'Game night'),
    );

    test('type discriminator is create_event', () {
      expect(CreateEventOperation.type, 'create_event');
    });

    test('an event create round-trips through JSON, with every field '
        'set', () {
      final round = SyncOperation.deserialize(full.serialized);

      expect(round, isA<CreateEventOperation>());
      final create = round as CreateEventOperation;
      expect(create.localId, 'ev_local_1');
      expect(create.draft, full.draft);
    });

    test('an event create round-trips through JSON, with only the '
        'title', () {
      final round = SyncOperation.deserialize(titleOnly.serialized);

      expect(round, isA<CreateEventOperation>());
      final create = round as CreateEventOperation;
      expect(create.localId, 'ev_local_2');
      expect(create.draft, titleOnly.draft);
    });

    test('its JSON names enums by wire name and dates in UTC', () {
      expect(full.toJson(), {
        'type': 'create_event',
        'local_id': 'ev_local_1',
        'title': 'Game night',
        'household_id': 'hh-1',
        'description': 'Bring snacks.',
        'location': 'Kitchen table',
        'url': 'https://example.test/events/1',
        'event_type': 'StrategyNight',
        'reach': 'FriendsOfFriends',
        'scheduling_mode': 'Poll',
        'occurrences': [
          {
            'label': 'First Friday',
            'start_date': '2026-11-06T18:00:00.000Z',
            'end_date': '2026-11-06T22:30:00.000Z',
            'location': 'Back room',
          },
          <String, dynamic>{},
        ],
        'policy': {
          'allow_member_invites': false,
          'game_addition_mode': 'RequiresVote',
          'vote_threshold_type': 'Supermajority',
          'vote_threshold_value': 66,
          'vote_quorum_type': 'FixedCount',
          'vote_quorum_value': 3,
          'voting_window_hours': 48,
        },
        'invite_user_ids': ['user-b', 'user-c'],
      });
    });

    test('its JSON leaves out what the draft leaves unset', () {
      expect(titleOnly.toJson(), {
        'type': 'create_event',
        'local_id': 'ev_local_2',
        'title': 'Game night',
        'scheduling_mode': 'Fixed',
        'occurrences': <Object>[],
        'invite_user_ids': <Object>[],
      });
    });

    test('a date given in local time goes out in UTC', () {
      final local = DateTime(2026, 11, 6, 18);
      final op = CreateEventOperation(
        localId: 'ev_local_3',
        draft: EventDraft(
          title: 'Game night',
          occurrences: [EventOccurrenceDraft(startDate: local)],
        ),
      );

      final occurrences = op.toJson()['occurrences'] as List<Object?>;
      final startDate = (occurrences.single! as Map)['start_date'] as String;
      expect(startDate, endsWith('Z'));
      expect(DateTime.parse(startDate), local.toUtc());
    });

    test('an event create with an unknown enum name fails to decode with a '
        'FormatException', () {
      // An `unknown` read back would be a value with no wire name, which the
      // send could not put on the wire. Failing the decode lets the sender
      // count the entry as an op it can't read.
      final json = full.toJson();
      final policy = json['policy'] as Map<String, dynamic>;
      final unreadable = <String, Map<String, dynamic>>{
        'event_type': {...json, 'event_type': 'Picnic'},
        'reach': {...json, 'reach': 'Galaxy'},
        'scheduling_mode': {...json, 'scheduling_mode': 'Recurring'},
        'game_addition_mode': {
          ...json,
          'policy': {...policy, 'game_addition_mode': 'Lottery'},
        },
        'vote_threshold_type': {
          ...json,
          'policy': {...policy, 'vote_threshold_type': 'Plurality'},
        },
        'vote_quorum_type': {
          ...json,
          'policy': {...policy, 'vote_quorum_type': 'Everyone'},
        },
        // The name the cache stores for a value it couldn't read is no
        // wire name either.
        'Unknown': {...json, 'reach': 'Unknown'},
      };

      for (final MapEntry(key: field, value: payload) in unreadable.entries) {
        expect(
          () => SyncOperation.fromJson(payload),
          throwsFormatException,
          reason: field,
        );
      }
    });

    test("localIdOf reads the id out of a create this build can't "
        'decode', () {
      final newer = jsonEncode({...full.toJson(), 'event_type': 'Picnic'});
      expect(() => SyncOperation.deserialize(newer), throwsFormatException);

      expect(CreateEventOperation.localIdOf(newer), full.localId);
      expect(CreateEventOperation.localIdOf(full.serialized), full.localId);
    });

    test('localIdOf answers null for anything but an event create with an '
        'id', () {
      final notCreates = {
        'not JSON': '{not json',
        'not an object': '[]',
        'a household create': const CreateHouseholdOperation(
          localId: 'hh-local',
          name: 'HQ',
        ).serialized,
        'no local_id': jsonEncode({'type': CreateEventOperation.type}),
        'a local_id that is not a string': jsonEncode({
          'type': CreateEventOperation.type,
          'local_id': 7,
        }),
      };

      for (final MapEntry(key: reason, value: payload) in notCreates.entries) {
        expect(CreateEventOperation.localIdOf(payload), isNull, reason: reason);
      }
    });

    test('localId is carried, not re-minted, across a round trip', () {
      final once = SyncOperation.deserialize(full.serialized);
      final twice = SyncOperation.deserialize(once.serialized);

      expect((twice as CreateEventOperation).localId, full.localId);
    });
  });

  group('AddToCollectionOperation', () {
    const add = AddToCollectionOperation(
      localId: 'col_1',
      platformGameId: 'pg_1',
      medium: 'Physical',
    );

    test(
      'round-trips whether the add raised an entry already there (#190)',
      () {
        const raise = AddToCollectionOperation(
          localId: 'col_1',
          platformGameId: 'pg_1',
          medium: 'Physical',
          raised: true,
        );

        final round = AddToCollectionOperation.fromJson(raise.toJson());

        expect(round.raised, isTrue);
        expect(round.toJson()['raised'], isTrue);
      },
    );

    test('leaves the raise flag out of any other add, and reads its absence '
        'as null', () {
      expect(add.toJson().containsKey('raised'), isFalse);
      expect(AddToCollectionOperation.fromJson(add.toJson()).raised, isNull);
    });

    test('an add queued with a quantity decodes without it', () {
      final op = AddToCollectionOperation.fromJson(const {
        'type': 'add_to_collection',
        'local_id': 'col_1',
        'platform_game_id': 'pg_1',
        'medium': 'Physical',
        'quantity': 3,
      });

      expect(op.copyId, isNull);
      expect(op.toJson().containsKey('quantity'), isFalse);
      expect(op.toJson(), {
        'type': 'add_to_collection',
        'local_id': 'col_1',
        'platform_game_id': 'pg_1',
        'medium': 'Physical',
      });
    });

    test(
      'keeps the raise flag of an add queued with one, through a decode',
      () {
        final op = AddToCollectionOperation.fromJson(const {
          'type': 'add_to_collection',
          'local_id': 'col_1',
          'platform_game_id': 'pg_1',
          'medium': 'Physical',
          'quantity': 2,
          'raised': true,
        });

        expect(op.raised, isTrue);
        expect(op.toJson()['raised'], isTrue);
      },
    );

    test('round-trips the local id of the copy it makes', () {
      const withCopy = AddToCollectionOperation(
        localId: 'col_1',
        platformGameId: 'pg_1',
        medium: 'Digital',
        copyId: 'copy_1',
        rating: 8,
        comment: 'fun',
      );

      final round = AddToCollectionOperation.fromJson(withCopy.toJson());

      expect(round.copyId, 'copy_1');
      expect(round.rating, 8);
      expect(round.comment, 'fun');
      expect(withCopy.toJson()['copy_id'], 'copy_1');
    });
  });

  group('UpdateCollectionOperation', () {
    test('an update queued with only a quantity decodes empty', () {
      final op = UpdateCollectionOperation.fromJson(const {
        'type': 'update_collection',
        'collection_id': 'col_1',
        'quantity': 4,
      });

      expect(op.isEmpty, isTrue);
      expect(op.clear, isEmpty);
      expect(op.toJson(), {
        'type': 'update_collection',
        'collection_id': 'col_1',
      });
    });

    test(
      'an update queued before the clear set decodes as clearing nothing',
      () {
        final op = UpdateCollectionOperation.fromJson(const {
          'type': 'update_collection',
          'collection_id': 'col_1',
          'rating': 7,
        });

        expect(op.clear, isEmpty);
        expect(op.isEmpty, isFalse);
        expect(op.toJson().containsKey('clear'), isFalse);
      },
    );

    test('a clear round-trips', () {
      const op = UpdateCollectionOperation(
        collectionId: 'col_1',
        favorite: true,
        clear: {ClearableEntryField.comment, ClearableEntryField.rating},
      );

      final round = UpdateCollectionOperation.fromJson(
        jsonDecode(op.serialized) as Map<String, dynamic>,
      );

      expect(round.clear, {
        ClearableEntryField.rating,
        ClearableEntryField.comment,
      });
      expect(round.favorite, isTrue);
      expect(op.toJson()['clear'], ['rating', 'comment']);
    });

    test('a clear alone is not empty', () {
      const op = UpdateCollectionOperation(
        collectionId: 'col_1',
        clear: {ClearableEntryField.rating},
      );

      expect(op.isEmpty, isFalse);
    });

    test('a field with a value is not empty, and none is', () {
      expect(
        const UpdateCollectionOperation(
          collectionId: 'c',
          comment: 'x',
        ).isEmpty,
        isFalse,
      );
      expect(
        const UpdateCollectionOperation(
          collectionId: 'c',
          playAgain: false,
        ).isEmpty,
        isFalse,
      );
      expect(
        const UpdateCollectionOperation(collectionId: 'c').isEmpty,
        isTrue,
      );
    });

    test('a clear this build does not know fails the decode', () {
      expect(
        () => UpdateCollectionOperation.fromJson(const {
          'type': 'update_collection',
          'collection_id': 'col_1',
          'clear': ['playCount'],
        }),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('RemoveFromCollectionOperation', () {
    test('a removal queued before reasons decodes', () {
      final op = RemoveFromCollectionOperation.fromJson(const {
        'type': 'remove_from_collection',
        'collection_id': 'col_1',
      });

      expect(op.reason, isNull);
      expect(op.removedOn, isNull);
      expect(op.toJson(), {
        'type': 'remove_from_collection',
        'collection_id': 'col_1',
      });
    });

    test('round-trips a reason and the date it happened', () {
      final op = RemoveFromCollectionOperation(
        collectionId: 'col_1',
        reason: GameRemovalReason.sold,
        removedOn: PartialDate.month(2024, 6),
      );

      final round = RemoveFromCollectionOperation.fromJson(
        jsonDecode(op.serialized) as Map<String, dynamic>,
      );

      expect(op.toJson()['reason'], 'Sold');
      expect(op.toJson()['removed_on'], '2024-06');
      expect(round.reason, GameRemovalReason.sold);
      expect(round.removedOn, PartialDate.month(2024, 6));
      expect(round.removedOnAssumed, isFalse);
      expect(op.toJson().containsKey('removed_on_assumed'), isFalse);
    });

    test('round-trips that its date was assumed', () {
      final op = RemoveFromCollectionOperation(
        collectionId: 'col_1',
        removedOn: PartialDate.day(2024, 6, 1),
        removedOnAssumed: true,
      );

      final round = SyncOperation.deserialize(
        op.serialized,
      ) as RemoveFromCollectionOperation;

      expect(round.removedOn, PartialDate.day(2024, 6, 1));
      expect(round.removedOnAssumed, isTrue);
      expect(round.serialized, op.serialized);
    });

    test('a reason this build does not know reads as none', () {
      final op = RemoveFromCollectionOperation.fromJson(const {
        'type': 'remove_from_collection',
        'collection_id': 'col_1',
        'reason': 'Recycled',
      });

      expect(op.reason, isNull);
    });
  });

  group('AddCopyOperation', () {
    final op = AddCopyOperation(
      collectionId: 'col_1',
      clientRequestId: 'copy_local_1',
      draft: CopyDraft(
        condition: GameCondition.likeNew,
        acquiredOn: PartialDate.day(2019, 3, 2),
        acquiredFrom: 'a friend',
        pricePaid: const Money(amount: 4999, currency: 'USD'),
        currentValue: const Money(amount: 6000, currency: 'USD'),
        note: 'Signed',
      ),
    );

    test('round-trips with its draft, its money and its dates', () {
      final round = SyncOperation.deserialize(op.serialized);

      expect(round, isA<AddCopyOperation>());
      final typed = round as AddCopyOperation;
      expect(typed.collectionId, 'col_1');
      expect(typed.clientRequestId, 'copy_local_1');
      expect(typed.draft, op.draft);
      expect(typed.serialized, op.serialized);
    });

    test('writes the draft in its wire forms', () {
      expect(op.toJson(), {
        'type': 'add_collection_copy',
        'collection_id': 'col_1',
        'client_request_id': 'copy_local_1',
        'draft': {
          'condition': 'LikeNew',
          'acquiredOn': '2019-03-02',
          'acquiredFrom': 'a friend',
          'pricePaid': {'amount': 4999, 'currency': 'USD'},
          'currentValue': {'amount': 6000, 'currency': 'USD'},
          'note': 'Signed',
        },
      });
    });

    test('an empty draft writes nothing', () {
      const empty = AddCopyOperation(
        collectionId: 'col_1',
        clientRequestId: 'copy_local_2',
        draft: CopyDraft.empty,
      );

      expect(empty.toJson()['draft'], <String, dynamic>{});
      expect(
        (SyncOperation.deserialize(empty.serialized) as AddCopyOperation).draft,
        CopyDraft.empty,
      );
    });

    test(
      'the local copy is its client request id, and the op names its entry',
      () {
        expect(op.copyId, 'copy_local_1');
        expect(op.recordId, 'col_1');
        expect(SyncOperation.recordIdOf(op.serialized), 'col_1');
        expect(op.toJson().containsKey('local_id'), isFalse);
      },
    );

    test('toString leaves out the draft', () {
      for (final private in ['4999', 'a friend', 'Signed', '2019']) {
        expect(op.toString(), isNot(contains(private)), reason: private);
      }
    });
  });

  group('RemoveCopyOperation', () {
    final op = RemoveCopyOperation(
      collectionId: 'col_1',
      copyId: 'copy_1',
      reason: GameRemovalReason.traded,
      removedOn: PartialDate.day(2024, 6, 1),
    );

    test('round-trips', () {
      final round = SyncOperation.deserialize(op.serialized);

      expect(round, isA<RemoveCopyOperation>());
      final typed = round as RemoveCopyOperation;
      expect(typed.collectionId, 'col_1');
      expect(typed.copyId, 'copy_1');
      expect(typed.reason, GameRemovalReason.traded);
      expect(typed.removedOn, PartialDate.day(2024, 6, 1));
      expect(typed.serialized, op.serialized);
    });

    test('writes its reason and date in their wire forms', () {
      expect(op.toJson(), {
        'type': 'remove_collection_copy',
        'collection_id': 'col_1',
        'copy_id': 'copy_1',
        'reason': 'Traded',
        'removed_on': '2024-06-01',
      });
    });

    test('round-trips that its date was assumed, and writes that only when '
        'it was', () {
      final assumed = RemoveCopyOperation(
        collectionId: 'col_1',
        copyId: 'copy_1',
        removedOn: PartialDate.day(2024, 6, 1),
        removedOnAssumed: true,
      );

      final round =
          SyncOperation.deserialize(assumed.serialized) as RemoveCopyOperation;

      expect(round.removedOn, PartialDate.day(2024, 6, 1));
      expect(round.removedOnAssumed, isTrue);
      expect(round.serialized, assumed.serialized);
      final given =
          SyncOperation.deserialize(op.serialized) as RemoveCopyOperation;
      expect(given.removedOnAssumed, isFalse);
    });

    test('a removal with no reason writes none', () {
      final plain = RemoveCopyOperation(
        collectionId: 'col_1',
        copyId: 'copy_1',
        removedOn: PartialDate.year(2024),
      );

      expect(plain.toJson().containsKey('reason'), isFalse);

      final round =
          SyncOperation.deserialize(plain.serialized) as RemoveCopyOperation;
      expect(round.reason, isNull);
    });

    test('a payload an earlier build queued, saying it took the last copy, '
        'still decodes, and is written again without saying so', () {
      // Earlier builds recorded `emptied`. Nothing reads it any more
      // (#1134): what a removal took is read off the entry when it matters.
      final queuedEarlier = {
        'type': 'remove_collection_copy',
        'collection_id': 'col_1',
        'copy_id': 'copy_1',
        'removed_on': '2024-06-01',
        'emptied': true,
      };

      final round = SyncOperation.fromJson(queuedEarlier);

      expect(round, isA<RemoveCopyOperation>());
      expect((round as RemoveCopyOperation).copyId, 'copy_1');
      expect(round.removedOn, PartialDate.day(2024, 6, 1));
      expect(round.toJson(), {
        'type': 'remove_collection_copy',
        'collection_id': 'col_1',
        'copy_id': 'copy_1',
        'removed_on': '2024-06-01',
      });
    });

    test('a date it cannot read fails the decode without quoting it', () {
      final json = op.toJson()..['removed_on'] = '2024-02-30';

      expect(
        () => RemoveCopyOperation.fromJson(json),
        throwsA(
          isA<FormatException>().having(
            (e) => e.toString(),
            'message',
            allOf(isNot(contains('2024')), isNot(contains('02-30'))),
          ),
        ),
      );
    });

    test(
      'a missing or mistyped date fails the decode as a FormatException',
      () {
        final missing = op.toJson()..remove('removed_on');
        final mistyped = op.toJson()..['removed_on'] = 2024;

        expect(
          () => RemoveCopyOperation.fromJson(missing),
          throwsFormatException,
        );
        expect(
          () => RemoveCopyOperation.fromJson(mistyped),
          throwsFormatException,
        );
      },
    );

    test('names its entry by recordIdOf', () {
      expect(op.recordId, 'col_1');
      expect(SyncOperation.recordIdOf(op.serialized), 'col_1');
      expect(op.toJson().containsKey('local_id'), isFalse);
    });
  });

  group('SetCollectionSharingOperation', () {
    const op = SetCollectionSharingOperation(
      householdId: 'h1',
      collectionSharing: false,
    );

    test('type discriminator is set_collection_sharing', () {
      expect(SetCollectionSharingOperation.type, 'set_collection_sharing');
    });

    test('round-trips', () {
      final back = SyncOperation.deserialize(op.serialized);

      expect(back, isA<SetCollectionSharingOperation>());
      final sharing = back as SetCollectionSharingOperation;
      expect(sharing.householdId, 'h1');
      expect(sharing.collectionSharing, isFalse);
    });

    test('writes its keys in snake case', () {
      expect(op.toJson(), {
        'type': 'set_collection_sharing',
        'household_id': 'h1',
        'collection_sharing': false,
      });
    });

    test('names the household as its record, and no entry', () {
      expect(op.recordId, 'collection-sharing:h1');
      expect(
        SetCollectionSharingOperation.recordIdFor('h1'),
        'collection-sharing:h1',
      );
      expect(op.collectionEntryId, isNull);
    });

    test('recordIdOf is null: it writes no local_id or collection_id', () {
      expect(SyncOperation.recordIdOf(op.serialized), isNull);
    });
  });

  group('ExcludeGameOperation', () {
    test('type discriminator is exclude_game', () {
      expect(ExcludeGameOperation.type, 'exclude_game');
    });

    test('round-trips with a reason', () {
      const op = ExcludeGameOperation(
        householdId: 'h1',
        collectionEntryId: 'entry_1',
        sendsReason: true,
        reason: 'house rules',
      );

      final back = SyncOperation.deserialize(op.serialized);

      expect(back, isA<ExcludeGameOperation>());
      final exclude = back as ExcludeGameOperation;
      expect(exclude.householdId, 'h1');
      expect(exclude.collectionEntryId, 'entry_1');
      expect(exclude.sendsReason, isTrue);
      expect(exclude.reason, 'house rules');
      expect(op.toJson(), {
        'type': 'exclude_game',
        'household_id': 'h1',
        'collection_entry_id': 'entry_1',
        'sends_reason': true,
        'reason': 'house rules',
      });
    });

    test('an exclude that sends no reason has no reason key', () {
      const op = ExcludeGameOperation(
        householdId: 'h1',
        collectionEntryId: 'entry_1',
      );

      expect(op.toJson().containsKey('reason'), isFalse);
      expect(op.toJson()['sends_reason'], isFalse);
      final back = SyncOperation.deserialize(op.serialized);
      expect((back as ExcludeGameOperation).sendsReason, isFalse);
      expect(back.reason, isNull);
    });

    test('one that clears sends sends_reason true and no reason', () {
      const op = ExcludeGameOperation(
        householdId: 'h1',
        collectionEntryId: 'entry_1',
        sendsReason: true,
      );

      expect(op.toJson()['sends_reason'], isTrue);
      expect(op.toJson().containsKey('reason'), isFalse);
      final back = SyncOperation.deserialize(op.serialized);
      expect((back as ExcludeGameOperation).sendsReason, isTrue);
      expect(back.reason, isNull);
    });

    test('a payload without sends_reason sends no reason', () {
      final back = SyncOperation.fromJson({
        'type': 'exclude_game',
        'household_id': 'h1',
        'collection_entry_id': 'entry_1',
      });

      expect((back as ExcludeGameOperation).sendsReason, isFalse);
    });

    test('names the household and the entry as its record', () {
      const op = ExcludeGameOperation(
        householdId: 'h1',
        collectionEntryId: 'entry_1',
      );

      expect(op.recordId, 'excluded-game:h1:entry_1');
      expect(
        ExcludeGameOperation.recordIdFor('h1', 'entry_1'),
        'excluded-game:h1:entry_1',
      );
      expect(op.collectionEntryId, 'entry_1');
    });

    test('recordIdOf is null: it writes no local_id or collection_id', () {
      const op = ExcludeGameOperation(
        householdId: 'h1',
        collectionEntryId: 'entry_1',
        sendsReason: true,
        reason: 'x',
      );

      expect(SyncOperation.recordIdOf(op.serialized), isNull);
    });

    test("toString names no reason: it is the member's own note", () {
      const op = ExcludeGameOperation(
        householdId: 'h1',
        collectionEntryId: 'entry_1',
        sendsReason: true,
        reason: 'my secret note',
      );

      expect(op.toString(), isNot(contains('my secret note')));
      expect(op.toString(), contains('entry_1'));
    });
  });

  group('RestoreExcludedGameOperation', () {
    const op = RestoreExcludedGameOperation(
      householdId: 'h1',
      collectionEntryId: 'entry_1',
    );

    test('type discriminator is restore_excluded_game', () {
      expect(RestoreExcludedGameOperation.type, 'restore_excluded_game');
    });

    test('round-trips', () {
      final back = SyncOperation.deserialize(op.serialized);

      expect(back, isA<RestoreExcludedGameOperation>());
      final restore = back as RestoreExcludedGameOperation;
      expect(restore.householdId, 'h1');
      expect(restore.collectionEntryId, 'entry_1');
      expect(op.toJson(), {
        'type': 'restore_excluded_game',
        'household_id': 'h1',
        'collection_entry_id': 'entry_1',
      });
    });

    test('names the household and the entry as its record', () {
      expect(op.recordId, 'excluded-game:h1:entry_1');
      expect(op.collectionEntryId, 'entry_1');
    });

    test('recordIdOf is null: it writes no local_id or collection_id', () {
      expect(SyncOperation.recordIdOf(op.serialized), isNull);
    });
  });

  group('CollectionSharingOperation', () {
    test('is every op of a household game pool, each naming its household; '
        'no other op is one', () {
      const ops = <SyncOperation>[
        SetCollectionSharingOperation(
          householdId: 'h1',
          collectionSharing: true,
        ),
        ExcludeGameOperation(householdId: 'h2', collectionEntryId: 'e1'),
        RestoreExcludedGameOperation(
          householdId: 'h3',
          collectionEntryId: 'e1',
        ),
        UpdateCollectionOperation(collectionId: 'e1'),
      ];

      expect(
        [
          for (final op in ops)
            if (op is CollectionSharingOperation) op.householdId,
        ],
        ['h1', 'h2', 'h3'],
      );
    });
  });

  group('SyncOperation.fromJson dispatch', () {
    test('dispatches create_household to CreateHouseholdOperation', () {
      final op = SyncOperation.fromJson(const {
        'type': 'create_household',
        'local_id': 'hh_local_1',
        'name': 'Game Night HQ',
      });
      expect(op, isA<CreateHouseholdOperation>());
    });

    test('dispatches create_event to CreateEventOperation', () {
      final op = SyncOperation.fromJson(const {
        'type': 'create_event',
        'local_id': 'ev_local_1',
        'title': 'Game night',
        'scheduling_mode': 'Fixed',
        'occurrences': <Object>[],
        'invite_user_ids': <Object>[],
      });
      expect(op, isA<CreateEventOperation>());
    });

    test('still dispatches the existing collection ops', () {
      final add = SyncOperation.fromJson(const {
        'type': 'add_to_collection',
        'local_id': 'col_1',
        'platform_game_id': 'pg_1',
        'medium': 'Physical',
      });
      expect(add, isA<AddToCollectionOperation>());
    });

    test('decodes an update_collection that still carries play history '
        'and does not carry it forward', () {
      // The update surface once accepted playCount / lastPlayed, which the
      // server owns and rejects (#258). A payload queued in that shape must
      // still decode, and must not put those fields back on the wire.
      final op = SyncOperation.fromJson(const {
        'type': 'update_collection',
        'collection_id': 'col_1',
        'rating': 7,
        'play_count': 3,
        'last_played': '2025-06-01T00:00:00.000Z',
      });

      expect(op, isA<UpdateCollectionOperation>());
      final update = op as UpdateCollectionOperation;
      expect(update.collectionId, equals('col_1'));
      expect(update.rating, equals(7));
      expect(update.toJson(), {
        'type': 'update_collection',
        'collection_id': 'col_1',
        'rating': 7,
      });
    });

    test('dispatches the copy operations', () {
      expect(
        SyncOperation.fromJson(const {
          'type': 'add_collection_copy',
          'collection_id': 'col_1',
          'client_request_id': 'copy_1',
          'draft': <String, dynamic>{},
        }),
        isA<AddCopyOperation>(),
      );
      expect(
        SyncOperation.fromJson(const {
          'type': 'remove_collection_copy',
          'collection_id': 'col_1',
          'copy_id': 'copy_1',
          'removed_on': '2024-06',
        }),
        isA<RemoveCopyOperation>(),
      );
    });

    test('throws FormatException on an unknown type', () {
      expect(
        () => SyncOperation.fromJson(const {'type': 'not_a_real_op'}),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('recordId', () {
    const add = AddToCollectionOperation(
      localId: 'col_local_1',
      platformGameId: 'pg_1',
      medium: 'Physical',
    );
    const update = UpdateCollectionOperation(collectionId: 'col_2', rating: 7);

    test('each operation names its record', () {
      expect(add.recordId, equals('col_local_1'));
      expect(update.recordId, equals('col_2'));
      expect(
        const RemoveFromCollectionOperation(collectionId: 'col_3').recordId,
        equals('col_3'),
      );
      expect(
        const CreateHouseholdOperation(
          localId: 'hh_local_1',
          name: 'Game Night HQ',
        ).recordId,
        equals('hh_local_1'),
      );
      expect(
        const CreateEventOperation(
          localId: 'ev_local_1',
          draft: EventDraft(title: 'Game night'),
        ).recordId,
        equals('ev_local_1'),
      );
    });

    test("recordIdOf reads an add's local id", () {
      expect(SyncOperation.recordIdOf(add.serialized), equals(add.localId));
    });

    test("recordIdOf reads an update's collection id", () {
      expect(
        SyncOperation.recordIdOf(update.serialized),
        equals(update.collectionId),
      );
    });

    test('recordIdOf reads an id from a payload this build cannot decode', () {
      expect(
        SyncOperation.recordIdOf('{"type":"future_op","local_id":"x1"}'),
        equals('x1'),
      );
    });

    test('recordIdOf is null for unreadable payloads', () {
      expect(SyncOperation.recordIdOf('not json'), isNull);
      expect(SyncOperation.recordIdOf('[]'), isNull);
      expect(
        SyncOperation.recordIdOf('{"type":"add_to_collection"}'),
        isNull,
      );
    });
  });
}
