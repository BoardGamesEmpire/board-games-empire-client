import 'dart:convert';

import 'package:bge_test_support/network.dart';
import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

class MockDio extends Mock implements Dio {}

/// A household row as `GET /api/households` embeds it — the scalar columns
/// plus the `languageTag` select and the `members` include, transcribed from
/// the backend's own black-box wire types
/// (`apps/api-e2e/src/household/household-wire.ts`).
Map<String, dynamic> _householdRow({
  String id = 'hh_1',
  String name = 'Game Night HQ',
  List<Map<String, dynamic>> members = const [],
  String? deletedAt,
}) => {
  'id': id,
  'name': name,
  'description': null,
  'image': null,
  'languageTagId': null,
  'createdById': 'user-abc',
  'visibility': 'Private',
  'deletedAt': deletedAt,
  'createdAt': '2026-01-15T10:30:00.000Z',
  'updatedAt': '2026-01-15T10:30:00.000Z',
  'languageTag': null,
  'members': members,
};

/// Stands for [_memberRow]'s default `user` projection, so a test can still
/// pass an explicit null.
const _defaultUser = Object();

/// A member row as the list include embeds it.
///
/// `role` is a **nested projection**, not the enum string the domain model
/// serialises: the Prisma include is
/// `role: { include: { role: { select: { id, name } } } }`.
///
/// [user] is the embedded `{ id, username, profile }` projection, an account
/// named "ada" with display name "Ada" unless a test passes its own.
Map<String, dynamic> _memberRow({
  String id = 'hm_1',
  String userId = 'user-abc',
  String householdId = 'hh_1',
  String? roleName = 'HouseholdOwner',
  bool collectionSharing = true,
  Object? user = _defaultUser,
}) => {
  'id': id,
  'userId': userId,
  'householdId': householdId,
  'collectionSharing': collectionSharing,
  'origin': 'Founder',
  'addedById': null,
  'createdAt': '2026-01-15T10:30:00.000Z',
  'updatedAt': '2026-01-15T10:30:00.000Z',
  'role': roleName == null
      ? null
      : {
          'id': 'hr_1',
          'householdMemberId': id,
          'roleId': 'role_1',
          'role': {'id': 'role_1', 'name': roleName},
        },
  'user': identical(user, _defaultUser)
      ? {
          'id': userId,
          'username': 'ada',
          'profile': {'avatarUrl': null, 'displayName': 'Ada'},
        }
      : user,
};

Map<String, dynamic> _envelope(
  List<Map<String, dynamic>> households, {
  int page = 1,
  int limit = 100,
  int? total,
  int totalPages = 1,
  bool hasMore = false,
}) => {
  'households': households,
  'pagination': {
    'page': page,
    'limit': limit,
    'total': total ?? households.length,
    'totalPages': totalPages,
    'hasMore': hasMore,
  },
};

/// [data] is the raw body. A `String` is sent verbatim — that is what a
/// captive portal or a truncated response actually looks like on the wire —
/// and anything else is encoded, because the data source now asks Dio for
/// `Response<String>` and decodes the body itself (#265, #182).
Response<String> _resp(Object? data, {int? statusCode = 200}) => Response(
  data: data == null ? null : (data is String ? data : jsonEncode(data)),
  statusCode: statusCode,
  requestOptions: RequestOptions(path: '/api/households'),
);

void main() {
  late MockDio mockDio;
  late HouseholdRemoteDataSourceImpl remote;

  void stubGet(Response<String> response) {
    when(
      () => mockDio.get<String>(
        any(),
        options: any(named: 'options'),
        queryParameters: any(named: 'queryParameters'),
      ),
    ).thenAnswer((_) async => response);
  }

  setUp(() {
    mockDio = MockDio();
    remote = HouseholdRemoteDataSourceImpl(mockDio);
  });

  group('HouseholdRemoteDataSourceImpl.fetchHouseholds', () {
    test('maps each row and reads the pagination meta', () async {
      stubGet(
        _resp(
          _envelope(
            [_householdRow(), _householdRow(id: 'hh_2', name: 'The Annex')],
            total: 137,
            totalPages: 2,
            hasMore: true,
          ),
        ),
      );

      final page = await remote.fetchHouseholds();

      expect(page.items.map((e) => e.household.id), ['hh_1', 'hh_2']);
      expect(page.items.first.household.name, 'Game Night HQ');
      expect(page.meta.total, 137);
      expect(page.meta.hasMore, isTrue);
    });

    test('an empty page is a page, not a failure', () async {
      stubGet(_resp(_envelope(const [])));

      final page = await remote.fetchHouseholds();

      expect(page.items, isEmpty);
      expect(page.meta.hasMore, isFalse);
      expect(page.meta.total, 0);
    });

    test('server-confirmed rows carry both sync flags false', () async {
      stubGet(_resp(_envelope([_householdRow()])));

      final page = await remote.fetchHouseholds();

      expect(page.items.single.household.isDirty, isFalse);
      expect(page.items.single.household.isLocalOnly, isFalse);
    });
  });

  group('fetchHouseholds — the household settings (#476)', () {
    test('a list row carries its member invite policy', () async {
      stubGet(
        _resp(
          _envelope([
            {
              ..._householdRow(),
              'settings': {'memberInvitePolicy': 'Off'},
            },
          ]),
        ),
      );

      final page = await remote.fetchHouseholds();

      expect(
        page.items.single.household.settings,
        const HouseholdSettings(memberInvitePolicy: MemberInvitePolicy.off),
      );
    });

    test('a list row without settings has none', () async {
      stubGet(_resp(_envelope([_householdRow()])));

      final page = await remote.fetchHouseholds();

      expect(page.items.single.household.settings, isNull);
    });

    test('a null settings has none', () async {
      stubGet(
        _resp(
          _envelope([
            {..._householdRow(), 'settings': null},
          ]),
        ),
      );

      final page = await remote.fetchHouseholds();

      expect(page.items.single.household.settings, isNull);
    });

    test('a policy this client does not know reads as unknown', () async {
      stubGet(
        _resp(
          _envelope([
            {
              ..._householdRow(),
              'settings': {'memberInvitePolicy': 'FriendsOnly'},
            },
          ]),
        ),
      );

      final page = await remote.fetchHouseholds();

      expect(
        page.items.single.household.settings?.memberInvitePolicy,
        MemberInvitePolicy.unknown,
      );
    });

    test('a settings field of the wrong type is permanent', () {
      stubGet(
        _resp(
          _envelope([
            {..._householdRow(), 'settings': 'Off'},
          ]),
        ),
      );

      expect(
        () => remote.fetchHouseholds(),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
    });

    test('a policy that is not a string is permanent, not unknown', () {
      // Unknown is for a policy name this client does not know. A payload
      // it failed to read is a different failure and must not pass as one.
      stubGet(
        _resp(
          _envelope([
            {
              ..._householdRow(),
              'settings': {'memberInvitePolicy': null},
            },
          ]),
        ),
      );

      expect(
        () => remote.fetchHouseholds(),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
    });
  });

  group('fetchHouseholds — the embedded members', () {
    test('resolves the nested role projection to a real role', () async {
      // The regression this whole mapper exists for: handed to
      // HouseholdMember.fromJson, the nested object degrades silently to
      // HouseholdRole.unknown and isOwner goes false for everyone.
      stubGet(
        _resp(
          _envelope([
            _householdRow(members: [_memberRow()]),
          ]),
        ),
      );

      final member =
          (await remote.fetchHouseholds()).items.single.members.single;

      expect(member.role, HouseholdRole.householdOwner);
      expect(member.isOwner, isTrue);
    });

    test('maps the scalar member fields', () async {
      stubGet(
        _resp(
          _envelope([
            _householdRow(members: [_memberRow(collectionSharing: false)]),
          ]),
        ),
      );

      final member =
          (await remote.fetchHouseholds()).items.single.members.single;

      expect(member.id, 'hm_1');
      expect(member.userId, 'user-abc');
      expect(member.householdId, 'hh_1');
      expect(member.collectionSharing, isFalse);
    });

    test('a member with no role binding maps to a null role', () async {
      stubGet(
        _resp(
          _envelope([
            _householdRow(members: [_memberRow(roleName: null)]),
          ]),
        ),
      );

      final member =
          (await remote.fetchHouseholds()).items.single.members.single;

      expect(member.role, isNull);
    });

    test('an unrecognized server role name degrades to unknown', () async {
      stubGet(
        _resp(
          _envelope([
            _householdRow(
              members: [_memberRow(roleName: 'HouseholdChaperone')],
            ),
          ]),
        ),
      );

      final member =
          (await remote.fetchHouseholds()).items.single.members.single;

      expect(member.role, HouseholdRole.unknown);
    });

    test('a role projection of the wrong shape is permanent, not unknown', () {
      // The distinction that keeps `unknown` meaningful: a custom role name
      // degrades, a broken payload fails loudly.
      final row = _householdRow(members: [_memberRow()]);
      ((row['members']! as List).first as Map<String, dynamic>)['role'] =
          'HouseholdOwner';
      stubGet(_resp(_envelope([row])));

      expect(
        () => remote.fetchHouseholds(),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
    });

    test('a household with no members maps to an empty roster', () async {
      stubGet(_resp(_envelope([_householdRow()])));

      expect((await remote.fetchHouseholds()).items.single.members, isEmpty);
    });

    test('an absent members key is an empty roster', () async {
      final row = _householdRow()..remove('members');
      stubGet(_resp(_envelope([row])));

      expect((await remote.fetchHouseholds()).items.single.members, isEmpty);
    });

    test('a members field of the wrong type is permanent', () {
      // Not an empty roster: "we could not read the roster" must not look
      // like "this household has one member in it".
      final row = _householdRow();
      row['members'] = 'oops';
      stubGet(_resp(_envelope([row])));

      expect(
        () => remote.fetchHouseholds(),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
    });

    test('a member missing collectionSharing is permanent, not permissive', () {
      final row = _householdRow(members: [_memberRow()]);
      ((row['members']! as List).first as Map<String, dynamic>).remove(
        'collectionSharing',
      );
      stubGet(_resp(_envelope([row])));

      expect(
        () => remote.fetchHouseholds(),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
    });

    test('a member that still sends only showAllGames is permanent', () {
      final row = _householdRow(members: [_memberRow()]);
      final member = (row['members']! as List).first as Map<String, dynamic>
        ..remove('collectionSharing');
      member['showAllGames'] = true;
      stubGet(_resp(_envelope([row])));

      expect(
        () => remote.fetchHouseholds(),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
    });
  });

  group("fetchHouseholds — the member's identity (#304)", () {
    Future<HouseholdMember> fetchMember(Map<String, dynamic> member) async {
      stubGet(
        _resp(
          _envelope([
            _householdRow(members: [member]),
          ]),
        ),
      );
      return (await remote.fetchHouseholds()).items.single.members.single;
    }

    test("keeps the member's username, display name and avatar", () async {
      final member = await fetchMember(
        _memberRow(
          user: {
            'id': 'user-abc',
            'username': 'alexd',
            'profile': {'displayName': 'Alex', 'avatarUrl': 'https://x/a.png'},
          },
        ),
      );

      expect(member.username, 'alexd');
      expect(member.displayName, 'Alex');
      expect(member.avatarUrl, 'https://x/a.png');
    });

    test('a member whose user has no profile has a username alone', () async {
      final member = await fetchMember(
        _memberRow(
          user: {'id': 'user-abc', 'username': 'alexd', 'profile': null},
        ),
      );

      expect(member.username, 'alexd');
      expect(member.displayName, isNull);
      expect(member.avatarUrl, isNull);
    });

    test('a member with no user projection has no identity', () async {
      // An older server, or a fixture: the page still maps, and the member
      // is cached nameless.
      for (final member in [
        _memberRow()..remove('user'),
        _memberRow(user: null),
      ]) {
        final mapped = await fetchMember(member);

        expect(mapped.username, isNull);
        expect(mapped.displayName, isNull);
        expect(mapped.avatarUrl, isNull);
        expect(mapped.role, HouseholdRole.householdOwner);
      }
    });

    test('a user projection of the wrong shape is permanent', () async {
      for (final user in <Object>[
        'oops',
        {'id': 'user-abc', 'username': 'alexd', 'profile': 'Alex'},
      ]) {
        stubGet(
          _resp(
            _envelope([
              _householdRow(members: [_memberRow(user: user)]),
            ]),
          ),
        );

        await expectLater(
          remote.fetchHouseholds(),
          throwsA(isA<HouseholdRemotePermanentException>()),
        );
      }
    });
  });

  group('fetchHouseholds — the request', () {
    Map<String, dynamic> capturedQuery() =>
        verify(
              () => mockDio.get<String>(
                any(),
                options: any(named: 'options'),
                queryParameters: captureAny(named: 'queryParameters'),
              ),
            ).captured.single
            as Map<String, dynamic>;

    test('sends page and limit, and never an offset', () async {
      stubGet(_resp(_envelope(const [])));

      await remote.fetchHouseholds(page: 3, limit: 50);

      final query = capturedQuery();
      expect(query, equals({'page': 3, 'limit': 50}));
      expect(query.containsKey('offset'), isFalse);
    });

    test('defaults to the first page at the maximum size', () async {
      stubGet(_resp(_envelope(const [])));

      await remote.fetchHouseholds();

      expect(capturedQuery(), equals({'page': 1, 'limit': 100}));
    });

    test('hits the relative /api/households path', () async {
      stubGet(_resp(_envelope(const [])));

      await remote.fetchHouseholds();

      verify(
        () => mockDio.get<String>(
          '/api/households',
          options: any(named: 'options'),
          queryParameters: any(named: 'queryParameters'),
        ),
      ).called(1);
    });
  });

  group('fetchHouseholds — paging the server would reject', () {
    test('a limit above the cap throws before the request', () {
      expect(
        () => remote.fetchHouseholds(limit: 101),
        throwsA(isA<ArgumentError>()),
      );
      verifyNever(
        () => mockDio.get<String>(
          any(),
          options: any(named: 'options'),
          queryParameters: any(named: 'queryParameters'),
        ),
      );
    });

    test('a zero limit throws', () {
      expect(
        () => remote.fetchHouseholds(limit: 0),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('page is 1-based, so 0 throws', () {
      expect(
        () => remote.fetchHouseholds(page: 0),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('a page past the depth ceiling throws', () {
      // (page - 1) * limit must not exceed 100_000.
      expect(
        () => remote.fetchHouseholds(page: 1002),
        throwsA(isA<ArgumentError>()),
      );
    });

    // An int wraps on the VM, so a depth computed by multiplying can come back
    // under the ceiling: 2^62 * 100 is 25 * 2^64, which wraps to 0. On the web
    // an int is a JavaScript number, which does not wrap, and `1 << 62` there
    // is 0, so this page cannot be written: the test is the VM's.
    test('a page whose depth would overflow an int still throws', () {
      expect(
        () => remote.fetchHouseholds(page: (1 << 62) + 1),
        throwsA(isA<ArgumentError>()),
      );
      verifyNever(
        () => mockDio.get<String>(
          any(),
          options: any(named: 'options'),
          queryParameters: any(named: 'queryParameters'),
        ),
      );
    }, testOn: 'vm');

    test('the last page inside the ceiling is allowed', () async {
      stubGet(_resp(_envelope(const [])));

      await remote.fetchHouseholds(page: 1001);

      verify(
        () => mockDio.get<String>(
          any(),
          options: any(named: 'options'),
          queryParameters: any(named: 'queryParameters'),
        ),
      ).called(1);
    });
  });

  group('fetchHouseholds — failures', () {
    void stubGetThrows(Object error) {
      when(
        () => mockDio.get<String>(
          any(),
          options: any(named: 'options'),
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenThrow(error);
    }

    DioException dioError(
      DioExceptionType type, {
      Response<String>? response,
    }) => DioException(
      type: type,
      requestOptions: RequestOptions(path: '/api/households'),
      response: response,
    );

    test('a connection error is transient', () {
      stubGetThrows(dioError(DioExceptionType.connectionError));
      expect(
        () => remote.fetchHouseholds(),
        throwsA(isA<HouseholdRemoteTransientException>()),
      );
    });

    test('a 500 is transient', () {
      stubGetThrows(
        dioError(
          DioExceptionType.badResponse,
          response: _resp(null, statusCode: 500),
        ),
      );
      expect(
        () => remote.fetchHouseholds(),
        throwsA(
          isA<HouseholdRemoteTransientException>().having(
            (e) => e.statusCode,
            'statusCode',
            500,
          ),
        ),
      );
    });

    test('a 401 is transient — a session can expire mid-drain', () {
      stubGetThrows(
        dioError(
          DioExceptionType.badResponse,
          response: _resp(null, statusCode: 401),
        ),
      );
      expect(
        () => remote.fetchHouseholds(),
        throwsA(isA<HouseholdRemoteTransientException>()),
      );
    });

    test('a 404 is transient — a list route that 404s was never reached', () {
      // A misrouted path prefix or a not-yet-deployed API. The household list
      // route always exists in a deployed server, so a 404 says the request
      // did not arrive, not that there is nothing to list. Permanent here
      // would kill the hydrate until the app restarts, even after the server
      // is fixed. Same call as the collection list route (#253).
      stubGetThrows(
        dioError(
          DioExceptionType.badResponse,
          response: _resp(null, statusCode: 404),
        ),
      );
      expect(
        () => remote.fetchHouseholds(),
        throwsA(
          isA<HouseholdRemoteTransientException>().having(
            (e) => e.statusCode,
            'statusCode',
            404,
          ),
        ),
      );
    });

    test('a 404 from the list is still transient, envelope or not (#476)', () {
      // Only updateHousehold reads an enveloped 404 as "gone". On the list
      // route Nest's route-not-found carries the same envelope, and there
      // is no row for it to be about.
      stubGetThrows(
        dioError(
          DioExceptionType.badResponse,
          response: Response<String>(
            data: jsonEncode({
              'statusCode': 404,
              'message': 'Cannot GET /api/households',
              'error': 'Not Found',
            }),
            statusCode: 404,
            requestOptions: RequestOptions(path: '/api/households'),
          ),
        ),
      );
      expect(
        () => remote.fetchHouseholds(),
        throwsA(
          isA<HouseholdRemoteTransientException>().having(
            (e) => e.statusCode,
            'statusCode',
            404,
          ),
        ),
      );
    });

    // #350's 403 rule is in the shared classifier, so it governs the read
    // path too — deliberately. A WAF blocking a GET is no more the
    // application's refusal than one blocking a POST, and permanent here ends
    // the hydrate for the life of the process. The envelope is what makes this
    // one the application's own.
    test('a 403 carrying the API envelope is permanent', () {
      stubGetThrows(
        dioError(
          DioExceptionType.badResponse,
          response: Response<String>(
            data: jsonEncode({
              'statusCode': 403,
              'message': 'common.forbidden.view',
              'error': 'Forbidden',
            }),
            statusCode: 403,
            requestOptions: RequestOptions(path: '/api/households'),
          ),
        ),
      );
      expect(
        () => remote.fetchHouseholds(),
        throwsA(
          isA<HouseholdRemotePermanentException>().having(
            (e) => e.statusCode,
            'statusCode',
            403,
          ),
        ),
      );
    });

    test('a 403 without it is transient — the read never reached the '
        'application', () {
      stubGetThrows(
        dioError(
          DioExceptionType.badResponse,
          response: _resp(null, statusCode: 403),
        ),
      );
      expect(
        () => remote.fetchHouseholds(),
        throwsA(
          isA<HouseholdRemoteTransientException>().having(
            (e) => e.statusCode,
            'statusCode',
            403,
          ),
        ),
      );
    });

    test('a 2xx HTML body is permanent, not an endless retry', () {
      // A captive portal or a proxy answering 200 with a login page. Nothing
      // about retrying makes this parse.
      stubGet(_resp('<html><body>Sign in</body></html>'));
      expect(
        () => remote.fetchHouseholds(),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
    });

    test('a 2xx empty body is permanent', () {
      stubGet(_resp(null));
      expect(
        () => remote.fetchHouseholds(),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
    });

    test('a 2xx body missing the households array is permanent', () {
      stubGet(
        _resp(const {
          'pagination': {
            'page': 1,
            'limit': 25,
            'total': 0,
            'totalPages': 0,
            'hasMore': false,
          },
        }),
      );
      expect(
        () => remote.fetchHouseholds(),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
    });

    test('a 2xx body missing the pagination object is permanent', () {
      // Rather than defaulting a drain to "one page and stop".
      stubGet(_resp(const {'households': <Object?>[]}));
      expect(
        () => remote.fetchHouseholds(),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
    });

    test('a 2xx row that cannot be mapped is permanent', () {
      final row = _householdRow()..remove('createdAt');
      stubGet(_resp(_envelope([row])));
      expect(
        () => remote.fetchHouseholds(),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
    });

    test('a 2xx response with no status is transient', () {
      stubGet(_resp(_envelope(const []), statusCode: null));
      expect(
        () => remote.fetchHouseholds(),
        throwsA(isA<HouseholdRemoteTransientException>()),
      );
    });
  });

  // Driven through a **real** Dio, not `MockDio`, which stubs `Dio.get` itself
  // and so never runs Dio's own body handling. The read path needs its own
  // cases and not just the create path's: the two ask Dio for the body
  // separately, and a stub only proves the type argument matches, not that the
  // status survives (#265).
  group('the read path also keeps the status when the body will not parse', () {
    HouseholdRemoteDataSource remoteOver(Dio dio) =>
        HouseholdRemoteDataSourceImpl(dio);

    test('a 2xx HTML body under a JSON content type is permanent', () async {
      final r = remoteOver(
        cannedDio(body: '<html>Portal</html>', statusCode: 200),
      );

      await expectLater(
        r.fetchHouseholds,
        throwsA(
          isA<HouseholdRemotePermanentException>().having(
            (e) => e.statusCode,
            'statusCode',
            200,
          ),
        ),
      );
    });

    test('a truncated JSON 2xx is permanent', () async {
      final r = remoteOver(
        cannedDio(body: '{"households": [', statusCode: 200),
      );

      await expectLater(
        r.fetchHouseholds,
        throwsA(
          isA<HouseholdRemotePermanentException>().having(
            (e) => e.statusCode,
            'statusCode',
            200,
          ),
        ),
      );
    });

    test('a 404 with an HTML body is still transient (#297)', () async {
      final r = remoteOver(
        cannedDio(
          body: '<html>Not Found</html>',
          statusCode: 404,
          contentType: 'text/html',
        ),
      );

      await expectLater(
        r.fetchHouseholds,
        throwsA(
          isA<HouseholdRemoteTransientException>().having(
            (e) => e.statusCode,
            'statusCode',
            404,
          ),
        ),
      );
    });

    test('a 302 carries no rejection semantics and is transient', () async {
      final r = remoteOver(
        cannedDio(
          body: '<html>Moved</html>',
          statusCode: 302,
          contentType: 'text/html',
        ),
      );

      await expectLater(
        r.fetchHouseholds,
        throwsA(
          isA<HouseholdRemoteTransientException>().having(
            (e) => e.statusCode,
            'statusCode',
            302,
          ),
        ),
      );
    });
  });

  // Asking Dio for `Response<String>` bypasses its `FusedTransformer`,
  // which offloads jsonDecode above 50 KB. The data source reproduces that
  // threshold itself, so a page large enough to cross it must still decode.
  group('a large page still decodes (off-isolate path)', () {
    test('a body over the 50 KB isolate threshold parses correctly', () async {
      final rows = List.generate(
        100,
        (i) => _householdRow(
          id: 'hh_$i',
          name: 'Household $i ${'padding' * 40}',
          members: [_memberRow(id: 'hm_$i', householdId: 'hh_$i')],
        ),
      );
      final body = jsonEncode(_envelope(rows, total: rows.length));
      expect(body.codeUnits.length, greaterThan(50 * 1024));

      stubGet(_resp(body));

      final result = await remote.fetchHouseholds();
      expect(result.items, hasLength(100));
      expect(result.items.first.household.id, 'hh_0');
    });
  });

  group('HouseholdRemoteDataSourceImpl.fetchRestorableHouseholds (#461)', () {
    /// A row of `GET /api/households/restorable`: the list row, plus the key
    /// the server always sends. [restorableUntil] is left out of the row when
    /// [withUntil] is false.
    Map<String, dynamic> restorableRow({
      String id = 'hh_1',
      Object? restorableUntil = '2027-01-08T00:00:00.000Z',
      bool withUntil = true,
      List<Map<String, dynamic>> members = const [],
    }) => {
      ..._householdRow(
        id: id,
        members: members,
        deletedAt: '2026-12-09T00:00:00.000Z',
      ),
      if (withUntil) 'restorableUntil': restorableUntil,
    };

    void stubRestorableGet(Response<String> response) {
      when(
        () => mockDio.get<String>(
          '/api/households/restorable',
          options: any(named: 'options'),
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer((_) async => response);
    }

    void stubRestorableThrows(Object error) {
      when(
        () => mockDio.get<String>(
          '/api/households/restorable',
          options: any(named: 'options'),
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenThrow(error);
    }

    DioException dioError(
      DioExceptionType type, {
      Response<String>? response,
    }) => DioException(
      type: type,
      requestOptions: RequestOptions(path: '/api/households/restorable'),
      response: response,
    );

    Response<String> enveloped(int status, String error) => Response<String>(
      data: jsonEncode({
        'statusCode': status,
        'message': 'refused',
        'error': error,
      }),
      statusCode: status,
      requestOptions: RequestOptions(path: '/api/households/restorable'),
    );

    test('reads each row, its roster and the end of its window', () async {
      stubRestorableGet(
        _resp(
          _envelope(
            [
              restorableRow(members: [_memberRow()]),
              restorableRow(id: 'hh_2', restorableUntil: null),
            ],
            total: 41,
            totalPages: 2,
            hasMore: true,
          ),
        ),
      );

      final page = await remote.fetchRestorableHouseholds();

      expect(page.items.map((e) => e.household.household.id), [
        'hh_1',
        'hh_2',
      ]);
      expect(page.items.first.household.household.name, 'Game Night HQ');
      expect(
        page.items.first.household.household.deletedAt,
        DateTime.utc(2026, 12, 9),
      );
      expect(page.items.first.household.members.single.userId, 'user-abc');
      expect(page.items.first.household.members.single.isOwner, isTrue);
      expect(page.items.first.restorableUntil, DateTime.utc(2027, 1, 8));
      expect(page.items.first.restorableUntil!.isUtc, isTrue);
      // A null on this list is a window with no end date, which is not
      // DELETE's null (no undo at all).
      expect(page.items.last.restorableUntil, isNull);
      expect(page.meta.total, 41);
      expect(page.meta.hasMore, isTrue);
    });

    test('an empty page is a page, not a failure', () async {
      stubRestorableGet(_resp(_envelope(const [])));

      final page = await remote.fetchRestorableHouseholds();

      expect(page.items, isEmpty);
      expect(page.meta.total, 0);
    });

    test('rows are server-confirmed: both sync flags false', () async {
      stubRestorableGet(_resp(_envelope([restorableRow()])));

      final household =
          (await remote.fetchRestorableHouseholds()).items.single.household;

      expect(household.household.isDirty, isFalse);
      expect(household.household.isLocalOnly, isFalse);
    });

    test('a row with no restorableUntil key is permanent, not no end date', () {
      // Reading the absence as null would show a household as restorable for
      // ever.
      stubRestorableGet(_resp(_envelope([restorableRow(withUntil: false)])));

      expect(
        () => remote.fetchRestorableHouseholds(),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
    });

    test('a restorableUntil that is not a timestamp is permanent', () {
      for (final value in <Object>['soon', 12]) {
        stubRestorableGet(
          _resp(_envelope([restorableRow(restorableUntil: value)])),
        );

        expect(
          () => remote.fetchRestorableHouseholds(),
          throwsA(isA<HouseholdRemotePermanentException>()),
          reason: '$value',
        );
      }
    });

    test('a row that cannot be mapped is permanent', () {
      final row = restorableRow()..remove('createdAt');
      stubRestorableGet(_resp(_envelope([row])));

      expect(
        () => remote.fetchRestorableHouseholds(),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
    });

    test('a body missing the households array is permanent', () {
      stubRestorableGet(_resp(const {'rows': <Object?>[]}));

      expect(
        () => remote.fetchRestorableHouseholds(),
        throwsA(isA<HouseholdRemotePermanentException>()),
      );
    });

    group('the request', () {
      Map<String, dynamic> capturedQuery() =>
          verify(
                () => mockDio.get<String>(
                  '/api/households/restorable',
                  options: any(named: 'options'),
                  queryParameters: captureAny(named: 'queryParameters'),
                ),
              ).captured.single
              as Map<String, dynamic>;

      test('sends page and limit to the restorable route', () async {
        stubRestorableGet(_resp(_envelope(const [])));

        await remote.fetchRestorableHouseholds(page: 3, limit: 50);

        expect(capturedQuery(), equals({'page': 3, 'limit': 50}));
      });

      test('defaults to the first page at the maximum size', () async {
        stubRestorableGet(_resp(_envelope(const [])));

        await remote.fetchRestorableHouseholds();

        expect(capturedQuery(), equals({'page': 1, 'limit': 100}));
      });

      test('pins the response type', () async {
        stubRestorableGet(_resp(_envelope(const [])));

        await remote.fetchRestorableHouseholds();

        final options =
            verify(
                  () => mockDio.get<String>(
                    any(),
                    options: captureAny(named: 'options'),
                    queryParameters: any(named: 'queryParameters'),
                  ),
                ).captured.single
                as Options;
        expect(options.responseType, ResponseType.plain);
      });
    });

    group('paging the server would reject', () {
      test('page 0, a zero limit and a limit over the cap throw', () {
        for (final call in <Future<Object?> Function()>[
          () => remote.fetchRestorableHouseholds(page: 0),
          () => remote.fetchRestorableHouseholds(limit: 0),
          () => remote.fetchRestorableHouseholds(limit: 101),
          () => remote.fetchRestorableHouseholds(page: 1002),
        ]) {
          expect(call, throwsA(isA<ArgumentError>()));
        }
        verifyNever(
          () => mockDio.get<String>(
            any(),
            options: any(named: 'options'),
            queryParameters: any(named: 'queryParameters'),
          ),
        );
      });
    });

    group('failures are classified as the household list does', () {
      test('a connection error is transient', () {
        stubRestorableThrows(dioError(DioExceptionType.connectionError));

        expect(
          () => remote.fetchRestorableHouseholds(),
          throwsA(isA<HouseholdRemoteTransientException>()),
        );
      });

      test('a 500 and a 401 are transient', () {
        for (final status in [500, 401]) {
          stubRestorableThrows(
            dioError(
              DioExceptionType.badResponse,
              response: _resp(null, statusCode: status),
            ),
          );

          expect(
            () => remote.fetchRestorableHouseholds(),
            throwsA(
              isA<HouseholdRemoteTransientException>().having(
                (e) => e.statusCode,
                'statusCode',
                status,
              ),
            ),
          );
        }
      });

      test('a 404 is transient, envelope or not: the route is fixed', () {
        stubRestorableThrows(
          dioError(
            DioExceptionType.badResponse,
            response: enveloped(404, 'Not Found'),
          ),
        );

        expect(
          () => remote.fetchRestorableHouseholds(),
          throwsA(isA<HouseholdRemoteTransientException>()),
        );
      });

      test('a 403 carrying the envelope is permanent', () {
        stubRestorableThrows(
          dioError(
            DioExceptionType.badResponse,
            response: enveloped(403, 'Forbidden'),
          ),
        );

        expect(
          () => remote.fetchRestorableHouseholds(),
          throwsA(
            isA<HouseholdRemotePermanentException>().having(
              (e) => e.statusCode,
              'statusCode',
              403,
            ),
          ),
        );
      });

      test('a 403 without it is transient', () {
        stubRestorableThrows(
          dioError(
            DioExceptionType.badResponse,
            response: _resp(null, statusCode: 403),
          ),
        );

        expect(
          () => remote.fetchRestorableHouseholds(),
          throwsA(isA<HouseholdRemoteTransientException>()),
        );
      });

      test('a 2xx HTML body is permanent', () {
        stubRestorableGet(_resp('<html><body>Sign in</body></html>'));

        expect(
          () => remote.fetchRestorableHouseholds(),
          throwsA(isA<HouseholdRemotePermanentException>()),
        );
      });
    });
  });
}
