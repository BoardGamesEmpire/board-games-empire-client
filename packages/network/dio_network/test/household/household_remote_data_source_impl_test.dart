import 'dart:convert';

import 'package:bge_test_support/network.dart';
import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

class MockDio extends Mock implements Dio {}

// A cuid2, the shape every real key has: the queued create's localId.
const _clientRequestId = 'tz4a98xxat96iws9zmbrgj3a';

const _portuguese = LanguageTagRef(
  id: 'lang_pt_br',
  tag: 'pt-BR',
  name: 'Portuguese (Brazil)',
);

Map<String, dynamic> _householdJson({
  String id = 'hh_server_1',
  String name = 'Game Night HQ',
  String? description,
  String? image,
  String? deletedAt,
}) => {
  'id': id,
  'name': name,
  'description': description,
  'image': image,
  'languageTagId': null,
  'reach': 'Private',
  // Fields the server sends that the domain model doesn't carry:
  'createdById': 'user-abc',
  'deletedAt': deletedAt,
  'createdAt': '2026-01-15T10:30:00.000Z',
  'updatedAt': '2026-01-15T10:30:00.000Z',
};

Map<String, dynamic> _createEnvelope(Map<String, dynamic> household) => {
  'message': 'success.household.created',
  'household': household,
};

Response<String> _resp(Map<String, dynamic>? data, {int? statusCode = 201}) =>
    Response(
      data: data == null ? null : jsonEncode(data),
      statusCode: statusCode,
      requestOptions: RequestOptions(path: '/api/households'),
    );

DioException _dioError(DioExceptionType type, {Response<dynamic>? response}) =>
    DioException(
      type: type,
      requestOptions: RequestOptions(path: '/api/households'),
      response: response,
    );

void main() {
  late MockDio mockDio;
  late HouseholdRemoteDataSourceImpl remote;

  void stubPost(Response<String> response) {
    when(
      () => mockDio.post<String>(
        any(),
        options: any(named: 'options'),
        data: any(named: 'data'),
      ),
    ).thenAnswer((_) async => response);
  }

  void stubPostThrows(Object error) {
    when(
      () => mockDio.post<String>(
        any(),
        options: any(named: 'options'),
        data: any(named: 'data'),
      ),
    ).thenThrow(error);
  }

  setUp(() {
    mockDio = MockDio();
    remote = HouseholdRemoteDataSourceImpl(mockDio);
  });

  group('HouseholdRemoteDataSourceImpl.createHousehold', () {
    group('happy path', () {
      test('maps the returned household on 201', () async {
        stubPost(
          _resp(
            _createEnvelope(
              _householdJson(description: 'Where we play', image: 'x.png'),
            ),
          ),
        );

        final household = await remote.createHousehold(
          name: 'Game Night HQ',
          clientRequestId: _clientRequestId,
        );

        expect(household.id, 'hh_server_1');
        expect(household.name, 'Game Night HQ');
        expect(household.description, 'Where we play');
        expect(household.image, 'x.png');
        expect(household.isDeleted, isFalse);
      });

      // The server's replay ignores soft deletion (#131), so a retried create
      // can get back a household deleted since the first attempt. The
      // deletion must survive the parse, or a reconcile would revive it.
      test(
        'a replay of a since-deleted household keeps its deletedAt',
        () async {
          stubPost(
            _resp(
              _createEnvelope(
                _householdJson(deletedAt: '2026-01-16T08:00:00.000Z'),
              ),
            ),
          );

          final household = await remote.createHousehold(
            name: 'Game Night HQ',
            clientRequestId: _clientRequestId,
          );

          expect(household.deletedAt, DateTime.utc(2026, 1, 16, 8));
          expect(household.isDeleted, isTrue);
        },
      );

      test('accepts a 200 as success too', () async {
        stubPost(_resp(_createEnvelope(_householdJson()), statusCode: 200));

        final household = await remote.createHousehold(
          name: 'Game Night HQ',
          clientRequestId: _clientRequestId,
        );
        expect(household.id, 'hh_server_1');
      });

      test('server-confirmed row has both sync flags false', () async {
        stubPost(_resp(_createEnvelope(_householdJson())));

        final household = await remote.createHousehold(
          name: 'Game Night HQ',
          clientRequestId: _clientRequestId,
        );
        expect(household.isDirty, isFalse);
        expect(household.isLocalOnly, isFalse);
      });

      test('null description / image map to null', () async {
        stubPost(_resp(_createEnvelope(_householdJson())));

        final household = await remote.createHousehold(
          name: 'Game Night HQ',
          clientRequestId: _clientRequestId,
        );
        expect(household.description, isNull);
        expect(household.image, isNull);
      });

      test('hits the relative /api/households path', () async {
        stubPost(_resp(_createEnvelope(_householdJson())));

        await remote.createHousehold(
          name: 'Game Night HQ',
          clientRequestId: _clientRequestId,
        );

        verify(
          () => mockDio.post<String>(
            '/api/households',
            options: any(named: 'options'),
            data: any(named: 'data'),
          ),
        ).called(1);
      });
    });

    group('request body', () {
      Map<String, dynamic> capturedBody() =>
          verify(
                () => mockDio.post<String>(
                  any(),
                  options: any(named: 'options'),
                  data: captureAny(named: 'data'),
                ),
              ).captured.single
              as Map<String, dynamic>;

      test('sends only name and the key when optionals are omitted', () async {
        stubPost(_resp(_createEnvelope(_householdJson())));

        await remote.createHousehold(
          name: 'Game Night HQ',
          clientRequestId: _clientRequestId,
        );

        final body = capturedBody();
        expect(
          body,
          equals({
            'name': 'Game Night HQ',
            'clientRequestId': _clientRequestId,
          }),
        );
      });

      // The server trims the key before it stores or matches it, so the
      // client sends it exactly as given (#131).
      test('sends the key exactly as given, padding included', () async {
        stubPost(_resp(_createEnvelope(_householdJson())));

        await remote.createHousehold(
          name: 'Game Night HQ',
          clientRequestId: '  hh_local_7f3k ',
        );

        expect(capturedBody()['clientRequestId'], '  hh_local_7f3k ');
      });

      test('includes optionals when provided', () async {
        stubPost(_resp(_createEnvelope(_householdJson())));

        await remote.createHousehold(
          name: 'Game Night HQ',
          clientRequestId: _clientRequestId,
          description: 'Where we play',
          image: 'x.png',
          reach: Reach.friends,
        );

        final body = capturedBody();
        expect(body['name'], 'Game Night HQ');
        expect(body['description'], 'Where we play');
        expect(body['image'], 'x.png');
        expect(body['reach'], 'Friends');
      });

      test('createHousehold sends reach and never language', () async {
        stubPost(_resp(_createEnvelope(_householdJson())));

        await remote.createHousehold(
          name: 'Game Night HQ',
          clientRequestId: _clientRequestId,
          reach: Reach.friendsOfFriends,
        );

        final body = capturedBody();
        expect(body['reach'], 'FriendsOfFriends');
        expect(body.containsKey('language'), isFalse);
        expect(body.containsKey('visibility'), isFalse);
      });

      test(
        'createHousehold with no reach sends no reach key, not null',
        () async {
          stubPost(_resp(_createEnvelope(_householdJson())));

          await remote.createHousehold(
            name: 'Game Night HQ',
            clientRequestId: _clientRequestId,
          );

          expect(capturedBody().containsKey('reach'), isFalse);
        },
      );

      test('a reach of Reach.unknown throws before the request: it has no '
          'wire name, and a failure inside the request would be retried', () {
        expect(
          () => remote.createHousehold(
            name: 'HQ',
            clientRequestId: _clientRequestId,
            reach: Reach.unknown,
          ),
          throwsA(isA<ArgumentError>()),
        );
        verifyNever(
          () => mockDio.post<String>(
            any(),
            options: any(named: 'options'),
            data: any(named: 'data'),
          ),
        );
      });
    });

    // Refused before I/O because the server's 400 would be permanent; the
    // createHousehold doc says why that matters (#131).
    group('a key the server would reject', () {
      void expectRejectedBeforeRequest(String clientRequestId) {
        expect(
          () => remote.createHousehold(
            name: 'HQ',
            clientRequestId: clientRequestId,
          ),
          throwsA(isA<ArgumentError>()),
        );
        verifyNever(
          () => mockDio.post<String>(
            any(),
            options: any(named: 'options'),
            data: any(named: 'data'),
          ),
        );
      }

      test('an empty key throws before the request', () {
        expectRejectedBeforeRequest('');
      });

      test('a whitespace-only key throws, since the server trims it to '
          'empty', () {
        expectRejectedBeforeRequest(' \t\n ');
      });

      test('a key over 128 characters throws', () {
        expectRejectedBeforeRequest('a' * 129);
      });

      test('a key of exactly 128 characters is sent', () async {
        stubPost(_resp(_createEnvelope(_householdJson())));

        await remote.createHousehold(name: 'HQ', clientRequestId: 'a' * 128);

        verify(
          () => mockDio.post<String>(
            any(),
            options: any(named: 'options'),
            data: any(named: 'data'),
          ),
        ).called(1);
      });

      test('the length is judged after trimming, like the server', () async {
        stubPost(_resp(_createEnvelope(_householdJson())));

        await remote.createHousehold(
          name: 'HQ',
          clientRequestId: '  ${'a' * 128}  ',
        );

        verify(
          () => mockDio.post<String>(
            any(),
            options: any(named: 'options'),
            data: any(named: 'data'),
          ),
        ).called(1);
      });
    });

    group('transient failures (retryable)', () {
      test('connection error', () {
        stubPostThrows(_dioError(DioExceptionType.connectionError));
        expect(
          () => remote.createHousehold(
            name: 'x',
            clientRequestId: _clientRequestId,
          ),
          throwsA(isA<HouseholdRemoteTransientException>()),
        );
      });

      test('connection timeout', () {
        stubPostThrows(_dioError(DioExceptionType.connectionTimeout));
        expect(
          () => remote.createHousehold(
            name: 'x',
            clientRequestId: _clientRequestId,
          ),
          throwsA(isA<HouseholdRemoteTransientException>()),
        );
      });

      test('500 via DioException response', () {
        stubPostThrows(
          _dioError(
            DioExceptionType.badResponse,
            response: _resp(null, statusCode: 500),
          ),
        );
        expect(
          () => remote.createHousehold(
            name: 'x',
            clientRequestId: _clientRequestId,
          ),
          throwsA(
            isA<HouseholdRemoteTransientException>().having(
              (e) => e.statusCode,
              'statusCode',
              500,
            ),
          ),
        );
      });

      test('401, 408, 429 are transient', () async {
        for (final status in [401, 408, 429]) {
          stubPostThrows(
            _dioError(
              DioExceptionType.badResponse,
              response: _resp(null, statusCode: status),
            ),
          );
          expect(
            () => remote.createHousehold(
              name: 'x',
              clientRequestId: _clientRequestId,
            ),
            throwsA(isA<HouseholdRemoteTransientException>()),
            reason: 'status $status should be transient',
          );
        }
      });

      test('no response status is transient', () {
        stubPostThrows(_dioError(DioExceptionType.unknown));
        expect(
          () => remote.createHousehold(
            name: 'x',
            clientRequestId: _clientRequestId,
          ),
          throwsA(isA<HouseholdRemoteTransientException>()),
        );
      });

      test('a 2xx response with a null status is transient', () {
        stubPost(_resp(_createEnvelope(_householdJson()), statusCode: null));
        expect(
          () => remote.createHousehold(
            name: 'x',
            clientRequestId: _clientRequestId,
          ),
          throwsA(isA<HouseholdRemoteTransientException>()),
        );
      });
    });

    // ── #297: a 404 on the create route is never a rejection ────────────
    //
    // `/api/households` is a fixed route: it exists in every deployed
    // server, so a 404 on it means the request did not reach the household
    // module — a misrouted prefix, a partial deploy, a proxy answering for
    // it. Classifying that permanent would park the queued create (#121),
    // leaving the user's household for someone to retry by hand, for a
    // failure a retry would have survived.

    group('404 on the create route is transient (#297)', () {
      test('with no body — a proxy or gateway answered', () {
        stubPostThrows(
          _dioError(
            DioExceptionType.badResponse,
            response: _resp(null, statusCode: 404),
          ),
        );
        expect(
          () => remote.createHousehold(
            name: 'x',
            clientRequestId: _clientRequestId,
          ),
          throwsA(
            isA<HouseholdRemoteTransientException>().having(
              (e) => e.statusCode,
              'statusCode',
              404,
            ),
          ),
        );
      });

      test("with the API's own error envelope — Nest's route-not-found carries "
          'it too, so the envelope does not license a rejection here', () {
        stubPostThrows(
          _dioError(
            DioExceptionType.badResponse,
            response: _resp({
              'statusCode': 404,
              'message': 'Cannot POST /api/households',
              'error': 'Not Found',
            }, statusCode: 404),
          ),
        );
        expect(
          () => remote.createHousehold(
            name: 'x',
            clientRequestId: _clientRequestId,
          ),
          throwsA(isA<HouseholdRemoteTransientException>()),
        );
      });

      test('on a non-exception 404 response body', () {
        stubPost(_resp(null, statusCode: 404));
        expect(
          () => remote.createHousehold(
            name: 'x',
            clientRequestId: _clientRequestId,
          ),
          throwsA(isA<HouseholdRemoteTransientException>()),
        );
      });

      test('409 conflict stays permanent — only 404 changed', () {
        stubPostThrows(
          _dioError(
            DioExceptionType.badResponse,
            response: _resp(null, statusCode: 409),
          ),
        );
        expect(
          () => remote.createHousehold(
            name: 'x',
            clientRequestId: _clientRequestId,
          ),
          throwsA(isA<HouseholdRemotePermanentException>()),
        );
      });
    });

    // A 4xx the household API has no code path to emit says the request never
    // reached the application, which is #297's shape at a different status.
    group('proxy-originated 4xx on create (#350)', () {
      HouseholdRemoteDataSource remoteOver(Dio dio) =>
          HouseholdRemoteDataSourceImpl(dio);

      String envelope(int status, String error) => jsonEncode({
        'statusCode': status,
        'message': 'common.forbidden.access',
        'error': error,
      });

      test('407 is transient — only a proxy can emit it', () async {
        final remote = remoteOver(
          cannedDio(
            body: '<html>Proxy Authentication Required</html>',
            statusCode: 407,
            contentType: 'text/html',
          ),
        );

        await expectLater(
          () => remote.createHousehold(
            name: 'HQ',
            clientRequestId: _clientRequestId,
          ),
          throwsA(
            isA<HouseholdRemoteTransientException>().having(
              (e) => e.statusCode,
              'statusCode',
              407,
            ),
          ),
        );
      });

      test('511 is transient — a captive portal answered', () async {
        final remote = remoteOver(
          cannedDio(
            body: '<html>Network Authentication Required</html>',
            statusCode: 511,
            contentType: 'text/html',
          ),
        );

        await expectLater(
          () => remote.createHousehold(
            name: 'HQ',
            clientRequestId: _clientRequestId,
          ),
          throwsA(
            isA<HouseholdRemoteTransientException>().having(
              (e) => e.statusCode,
              'statusCode',
              511,
            ),
          ),
        );
      });

      test(
        '403 without the API envelope is transient — a WAF answered',
        () async {
          final remote = remoteOver(
            cannedDio(
              body: '<html>Blocked by security policy</html>',
              statusCode: 403,
              contentType: 'text/html',
            ),
          );

          await expectLater(
            () => remote.createHousehold(
              name: 'HQ',
              clientRequestId: _clientRequestId,
            ),
            throwsA(
              isA<HouseholdRemoteTransientException>().having(
                (e) => e.statusCode,
                'statusCode',
                403,
              ),
            ),
          );
        },
      );

      test('403 carrying the API envelope is permanent — the application '
          'refused', () async {
        final remote = remoteOver(
          cannedDio(body: envelope(403, 'Forbidden'), statusCode: 403),
        );

        await expectLater(
          () => remote.createHousehold(
            name: 'HQ',
            clientRequestId: _clientRequestId,
          ),
          throwsA(
            isA<HouseholdRemotePermanentException>().having(
              (e) => e.statusCode,
              'statusCode',
              403,
            ),
          ),
        );
      });

      test('an empty-bodied 403 is transient — nothing asserts the '
          'application answered', () async {
        final remote = remoteOver(cannedDio(body: '', statusCode: 403));

        await expectLater(
          () => remote.createHousehold(
            name: 'HQ',
            clientRequestId: _clientRequestId,
          ),
          throwsA(isA<HouseholdRemoteTransientException>()),
        );
      });

      test(
        'a thrown 403 is classified the same way as a returned one',
        () async {
          final remote = remoteOver(
            cannedDio(
              body: envelope(403, 'Forbidden'),
              statusCode: 403,
              permissiveStatus: false,
            ),
          );

          await expectLater(
            () => remote.createHousehold(
              name: 'HQ',
              clientRequestId: _clientRequestId,
            ),
            throwsA(isA<HouseholdRemotePermanentException>()),
          );
        },
      );

      // The envelope probe runs synchronously on the UI isolate, so it is
      // bounded. A body far past any envelope's size is not the envelope, and
      // parsing it to find that out is the cost the bound exists to refuse.
      test('an oversized body claiming to be the envelope does not license '
          'permanence', () async {
        final padded = jsonEncode({
          'statusCode': 403,
          'message': 'x' * (8 * 1024),
          'error': 'Forbidden',
        });

        final remote = remoteOver(cannedDio(body: padded, statusCode: 403));

        await expectLater(
          () => remote.createHousehold(
            name: 'HQ',
            clientRequestId: _clientRequestId,
          ),
          throwsA(isA<HouseholdRemoteTransientException>()),
        );
      });

      test(
        '409 keeps its envelope-free permanence — the rule is 403-only',
        () async {
          final remote = remoteOver(
            cannedDio(
              body: '<html>Conflict</html>',
              statusCode: 409,
              contentType: 'text/html',
            ),
          );

          await expectLater(
            () => remote.createHousehold(
              name: 'HQ',
              clientRequestId: _clientRequestId,
            ),
            throwsA(isA<HouseholdRemotePermanentException>()),
          );
        },
      );
    });

    // The backend renders a deadlock that outlived its own retry as a 409
    // whose body says `retryable: true` (backend #398). Nothing about the
    // request was wrong, so it must not read as a rejection (#431).
    group('a deadlock 409 is transient (#431)', () {
      HouseholdRemoteDataSource remoteOver(Dio dio) =>
          HouseholdRemoteDataSourceImpl(dio);

      // The body the backend's `TransactionDeadlockError` renders: the
      // translated message beside the machine-readable fields.
      String conflict({Object? retryable = true}) => jsonEncode({
        'statusCode': 409,
        'error': 'Conflict',
        'message': 'Another change to the same data got in the way.',
        'code': 'TransactionDeadlockError',
        'retryable': ?retryable,
      });

      test('a returned 409 saying retryable: true is transient', () async {
        final remote = remoteOver(cannedDio(body: conflict(), statusCode: 409));

        await expectLater(
          () => remote.createHousehold(
            name: 'HQ',
            clientRequestId: _clientRequestId,
          ),
          throwsA(
            isA<HouseholdRemoteTransientException>().having(
              (e) => e.statusCode,
              'statusCode',
              409,
            ),
          ),
        );
      });

      test('a thrown one is classified the same way', () async {
        final remote = remoteOver(
          cannedDio(body: conflict(), statusCode: 409, permissiveStatus: false),
        );

        await expectLater(
          () => remote.createHousehold(
            name: 'HQ',
            clientRequestId: _clientRequestId,
          ),
          throwsA(isA<HouseholdRemoteTransientException>()),
        );
      });

      test('a 409 without the field keeps its permanence', () async {
        final remote = remoteOver(
          cannedDio(body: conflict(retryable: null), statusCode: 409),
        );

        await expectLater(
          () => remote.createHousehold(
            name: 'HQ',
            clientRequestId: _clientRequestId,
          ),
          throwsA(isA<HouseholdRemotePermanentException>()),
        );
      });

      test('retryable: false is not read as true', () async {
        final remote = remoteOver(
          cannedDio(body: conflict(retryable: false), statusCode: 409),
        );

        await expectLater(
          () => remote.createHousehold(
            name: 'HQ',
            clientRequestId: _clientRequestId,
          ),
          throwsA(isA<HouseholdRemotePermanentException>()),
        );
      });
    });

    group('responseType is pinned per request (#360)', () {
      HouseholdRemoteDataSource remoteOver(Dio dio) =>
          HouseholdRemoteDataSourceImpl(dio);

      for (final type in [ResponseType.bytes, ResponseType.stream]) {
        test(
          'an injected Dio set to responseType.${type.name} cannot reintroduce '
          'the status-losing cast',
          () async {
            final dio = cannedDio(
              body: '<html>Bad Request</html>',
              statusCode: 400,
            )..options.responseType = type;

            await expectLater(
              () => remoteOver(
                dio,
              ).createHousehold(name: 'HQ', clientRequestId: _clientRequestId),
              throwsA(
                isA<HouseholdRemotePermanentException>().having(
                  (e) => e.statusCode,
                  'statusCode',
                  400,
                ),
              ),
            );
          },
        );
      }
    });

    group('permanent failures (non-retryable)', () {
      test('400 validation', () {
        stubPostThrows(
          _dioError(
            DioExceptionType.badResponse,
            response: _resp(null, statusCode: 400),
          ),
        );
        expect(
          () => remote.createHousehold(
            name: 'x',
            clientRequestId: _clientRequestId,
          ),
          throwsA(
            isA<HouseholdRemotePermanentException>().having(
              (e) => e.statusCode,
              'statusCode',
              400,
            ),
          ),
        );
      });

      // Carries the API's error envelope, which is what separates the
      // application's own refusal from a WAF's (#350). The envelope-free 403
      // is pinned as transient in the proxy-originated group above.
      test('403 forbidden, written by the application', () {
        stubPostThrows(
          _dioError(
            DioExceptionType.badResponse,
            response: Response<String>(
              data: jsonEncode({
                'statusCode': 403,
                'message': 'common.forbidden.access',
                'error': 'Forbidden',
              }),
              statusCode: 403,
              requestOptions: RequestOptions(path: '/api/households'),
            ),
          ),
        );
        expect(
          () => remote.createHousehold(
            name: 'x',
            clientRequestId: _clientRequestId,
          ),
          throwsA(isA<HouseholdRemotePermanentException>()),
        );
      });

      test('2xx with a body missing "household" is permanent', () {
        stubPost(_resp({'message': 'ok'}));
        expect(
          () => remote.createHousehold(
            name: 'x',
            clientRequestId: _clientRequestId,
          ),
          throwsA(isA<HouseholdRemotePermanentException>()),
        );
      });

      test('2xx with an unparseable household is permanent', () {
        // Missing required createdAt -> mapping throws -> permanent.
        stubPost(
          _resp({
            'household': {'id': 'hh_1', 'name': 'x'},
          }),
        );
        expect(
          () => remote.createHousehold(
            name: 'x',
            clientRequestId: _clientRequestId,
          ),
          throwsA(isA<HouseholdRemotePermanentException>()),
        );
      });
    });

    // These run against a **real** Dio with a canned adapter, not `MockDio`.
    // The defect in #265 lives inside Dio's own body cast, which a stubbed
    // `Dio` never performs — see `package:bge_test_support/network.dart`.
    //
    // `permissiveStatus: true` mirrors production: `DioFactory` builds the
    // per-server Dio with `validateStatus: (_) => true`, so every status comes
    // back as a Response and the cast runs on all of them — which is why the
    // misclassification here is not limited to 2xx.
    group(
      'an unparseable body classifies by status, not as transport (#265)',
      () {
        HouseholdRemoteDataSource remoteOver(Dio dio) =>
            HouseholdRemoteDataSourceImpl(dio);

        test('2xx with a String body is permanent', () async {
          final remote = remoteOver(
            cannedDio(
              body: '<!doctype html><html>Captive portal</html>',
              statusCode: 200,
              contentType: 'text/html',
            ),
          );

          await expectLater(
            () => remote.createHousehold(
              name: 'HQ',
              clientRequestId: _clientRequestId,
            ),
            throwsA(
              isA<HouseholdRemotePermanentException>().having(
                (e) => e.statusCode,
                'statusCode',
                200,
              ),
            ),
          );
        });

        test('2xx with a bare JSON array is permanent', () async {
          final remote = remoteOver(
            cannedDio(body: '[{"id": "hh_1"}]', statusCode: 201),
          );

          await expectLater(
            () => remote.createHousehold(
              name: 'HQ',
              clientRequestId: _clientRequestId,
            ),
            throwsA(
              isA<HouseholdRemotePermanentException>().having(
                (e) => e.statusCode,
                'statusCode',
                201,
              ),
            ),
          );
        });

        // The status still decides. A 400 is a rejection whatever the body is,
        // and must not be softened to transient just because a proxy replaced
        // the envelope with an error page.
        test(
          'a non-2xx with a non-JSON body still classifies by status',
          () async {
            final remote = remoteOver(
              cannedDio(
                body: '<html>Bad Request</html>',
                statusCode: 400,
                contentType: 'text/html',
              ),
            );

            await expectLater(
              () => remote.createHousehold(
                name: 'HQ',
                clientRequestId: _clientRequestId,
              ),
              throwsA(
                isA<HouseholdRemotePermanentException>().having(
                  (e) => e.statusCode,
                  'statusCode',
                  400,
                ),
              ),
            );
          },
        );

        // #297's rule has to survive reaching the classifier by this new route:
        // a 404 is transient whether its body parses or not.
        test('a 404 with an HTML body is still transient (#297)', () async {
          final remote = remoteOver(
            cannedDio(
              body: '<html>Not Found</html>',
              statusCode: 404,
              contentType: 'text/html',
            ),
          );

          await expectLater(
            () => remote.createHousehold(
              name: 'HQ',
              clientRequestId: _clientRequestId,
            ),
            throwsA(
              isA<HouseholdRemoteTransientException>().having(
                (e) => e.statusCode,
                'statusCode',
                404,
              ),
            ),
          );
        });

        test('a 5xx with an HTML body is transient', () async {
          final remote = remoteOver(
            cannedDio(
              body: '<html>Bad Gateway</html>',
              statusCode: 502,
              contentType: 'text/html',
            ),
          );

          await expectLater(
            () => remote.createHousehold(
              name: 'HQ',
              clientRequestId: _clientRequestId,
            ),
            throwsA(
              isA<HouseholdRemoteTransientException>().having(
                (e) => e.statusCode,
                'statusCode',
                502,
              ),
            ),
          );
        });

        // An injected Dio need not carry the factory's permissive
        // `validateStatus`, in which case a non-2xx arrives as a thrown
        // `badResponse`. The status must still decide.
        test('a thrown badResponse still classifies by status', () async {
          final remote = remoteOver(
            cannedDio(
              body: '<html>Bad Request</html>',
              statusCode: 400,
              contentType: 'text/html',
              permissiveStatus: false,
            ),
          );

          await expectLater(
            () => remote.createHousehold(
              name: 'HQ',
              clientRequestId: _clientRequestId,
            ),
            throwsA(
              isA<HouseholdRemotePermanentException>().having(
                (e) => e.statusCode,
                'statusCode',
                400,
              ),
            ),
          );
        });

        // Dio decodes on content type, not on what the body turns out to be, so
        // an HTML page served as `application/json` and a truncated JSON body
        // both throw a `FormatException` out of the transformer — losing the
        // status exactly like the cast did.
        test(
          'a 2xx HTML body under a JSON content type is permanent',
          () async {
            final remote = remoteOver(
              cannedDio(body: '<html>Portal</html>', statusCode: 200),
            );

            await expectLater(
              () => remote.createHousehold(
                name: 'HQ',
                clientRequestId: _clientRequestId,
              ),
              throwsA(
                isA<HouseholdRemotePermanentException>().having(
                  (e) => e.statusCode,
                  'statusCode',
                  200,
                ),
              ),
            );
          },
        );

        test(
          'a 400 under a JSON content type still classifies by status',
          () async {
            final remote = remoteOver(
              cannedDio(body: '<html>Bad Request</html>', statusCode: 400),
            );

            await expectLater(
              () => remote.createHousehold(
                name: 'HQ',
                clientRequestId: _clientRequestId,
              ),
              throwsA(
                isA<HouseholdRemotePermanentException>().having(
                  (e) => e.statusCode,
                  'statusCode',
                  400,
                ),
              ),
            );
          },
        );

        test('a truncated JSON 2xx is permanent', () async {
          final remote = remoteOver(
            cannedDio(body: '{"household": {"id"', statusCode: 201),
          );

          await expectLater(
            () => remote.createHousehold(
              name: 'HQ',
              clientRequestId: _clientRequestId,
            ),
            throwsA(
              isA<HouseholdRemotePermanentException>().having(
                (e) => e.statusCode,
                'statusCode',
                201,
              ),
            ),
          );
        });

        test(
          'a truncated JSON 404 is still transient with its status',
          () async {
            final remote = remoteOver(
              cannedDio(body: '{"message"', statusCode: 404),
            );

            await expectLater(
              () => remote.createHousehold(
                name: 'HQ',
                clientRequestId: _clientRequestId,
              ),
              throwsA(
                isA<HouseholdRemoteTransientException>().having(
                  (e) => e.statusCode,
                  'statusCode',
                  404,
                ),
              ),
            );
          },
        );

        // A 3xx only reaches the classifier because the per-server Dio sets
        // `validateStatus: (_) => true`; it carries no rejection semantics, so
        // it is transient. Asked for by #182 and the one status shape the
        // household suite had no case for.
        test('a 302 carries no rejection semantics and is transient', () async {
          final remote = remoteOver(
            cannedDio(
              body: '<html>Moved</html>',
              statusCode: 302,
              contentType: 'text/html',
            ),
          );

          await expectLater(
            () => remote.createHousehold(
              name: 'HQ',
              clientRequestId: _clientRequestId,
            ),
            throwsA(
              isA<HouseholdRemoteTransientException>().having(
                (e) => e.statusCode,
                'statusCode',
                302,
              ),
            ),
          );
        });

        test('a valid envelope still maps through the real pipeline', () async {
          final remote = remoteOver(
            cannedDio(
              body: jsonEncode(_createEnvelope(_householdJson())),
              statusCode: 201,
            ),
          );

          final household = await remote.createHousehold(
            name: 'HQ',
            clientRequestId: _clientRequestId,
          );
          expect(household.id, 'hh_server_1');
        });
      },
    );

    group('exception taxonomy', () {
      test('both concrete types are HouseholdRemoteException', () {
        const transient = HouseholdRemoteTransientException('t');
        const permanent = HouseholdRemotePermanentException('p');
        expect(transient, isA<HouseholdRemoteException>());
        expect(permanent, isA<HouseholdRemoteException>());
      });
    });
  });

  group('HouseholdRemoteDataSourceImpl reach and language (#123)', () {
    Future<Household> create(Map<String, dynamic> household) async {
      when(
        () => mockDio.post<String>(
          any(),
          options: any(named: 'options'),
          data: any(named: 'data'),
        ),
      ).thenAnswer((_) async => _resp(_createEnvelope(household)));
      return remote.createHousehold(
        name: 'Game Night HQ',
        clientRequestId: _clientRequestId,
      );
    }

    group('reach and language', () {
      test('reads reach, languageTagId and languageTag', () async {
        final household = await create({
          ..._householdJson(),
          'reach': 'Friends',
          'languageTagId': _portuguese.id,
          'languageTag': {
            'id': _portuguese.id,
            'tag': _portuguese.tag,
            'name': _portuguese.name,
          },
        });

        expect(household.reach, Reach.friends);
        expect(household.languageTagId, _portuguese.id);
        expect(household.language, _portuguese);
      });

      test('a missing reach reads unknown', () async {
        final household = await create(_householdJson()..remove('reach'));

        expect(household.reach, Reach.unknown);
        expect(household.languageTagId, isNull);
        expect(household.language, isNull);
      });

      test('a null reach reads unknown', () async {
        final household = await create({..._householdJson(), 'reach': null});

        expect(household.reach, Reach.unknown);
      });

      test('a reach name this client does not know reads unknown', () async {
        final household = await create({
          ..._householdJson(),
          'reach': 'Galactic',
        });

        expect(household.reach, Reach.unknown);
      });

      test('a reach that is not a string throws', () async {
        await expectLater(
          () => create({..._householdJson(), 'reach': 3}),
          throwsA(isA<HouseholdRemotePermanentException>()),
        );
      });

      test('a languageTagId that is not a string throws', () async {
        await expectLater(
          () => create({..._householdJson(), 'languageTagId': 7}),
          throwsA(isA<HouseholdRemotePermanentException>()),
        );
      });

      test('a languageTag of the wrong shape throws', () async {
        for (final bad in <Object>[
          'pt-BR',
          {'id': 'x', 'tag': 'pt-BR'},
          {'id': 'x', 'tag': 3, 'name': 'n'},
          {'id': null, 'tag': 'pt-BR', 'name': 'n'},
        ]) {
          await expectLater(
            () => create({..._householdJson(), 'languageTag': bad}),
            throwsA(isA<HouseholdRemotePermanentException>()),
            reason: '$bad',
          );
        }
      });

      test(
        'a languageTag whose id differs from languageTagId throws',
        () async {
          await expectLater(
            () => create({
              ..._householdJson(),
              'languageTagId': 'lang_other',
              'languageTag': {
                'id': _portuguese.id,
                'tag': _portuguese.tag,
                'name': _portuguese.name,
              },
            }),
            throwsA(isA<HouseholdRemotePermanentException>()),
          );
        },
      );

      test('a languageTag with no languageTagId supplies the id', () async {
        final household = await create({
          ..._householdJson()..remove('languageTagId'),
          'languageTag': {
            'id': _portuguese.id,
            'tag': _portuguese.tag,
            'name': _portuguese.name,
          },
        });

        expect(household.languageTagId, _portuguese.id);
        expect(household.language, _portuguese);
      });

      test('reads settings.gamePoolReach', () async {
        final household = await create({
          ..._householdJson(),
          'settings': {
            'memberInvitePolicy': 'Direct',
            'gamePoolReach': 'Friends',
          },
        });

        expect(
          household.settings,
          const HouseholdSettings(
            memberInvitePolicy: MemberInvitePolicy.direct,
            gamePoolReach: Reach.friends,
          ),
        );
      });

      test('a missing settings.gamePoolReach reads unknown', () async {
        final household = await create({
          ..._householdJson(),
          'settings': {'memberInvitePolicy': 'Direct'},
        });

        expect(household.settings?.gamePoolReach, Reach.unknown);
      });

      test('a settings.gamePoolReach that is not a string throws', () async {
        await expectLater(
          () => create({
            ..._householdJson(),
            'settings': {'memberInvitePolicy': 'Direct', 'gamePoolReach': 1},
          }),
          throwsA(isA<HouseholdRemotePermanentException>()),
        );
      });
    });
  });

  group('HouseholdRemoteDataSourceImpl.updateHousehold (#476)', () {
    Map<String, dynamic> updateEnvelope(Map<String, dynamic> household) => {
      'message': 'success.household.updated',
      'household': household,
    };

    void stubPatch(Response<String> response) {
      when(
        () => mockDio.patch<String>(
          any(),
          options: any(named: 'options'),
          data: any(named: 'data'),
        ),
      ).thenAnswer((_) async => response);
    }

    Map<String, dynamic> capturedBody() =>
        verify(
              () => mockDio.patch<String>(
                any(),
                options: any(named: 'options'),
                data: captureAny(named: 'data'),
              ),
            ).captured.single
            as Map<String, dynamic>;

    String envelope(int status, String message, String error) =>
        jsonEncode({'statusCode': status, 'message': message, 'error': error});

    group('the request', () {
      test('sends only the fields the update names', () async {
        stubPatch(_resp(updateEnvelope(_householdJson()), statusCode: 200));

        await remote.updateHousehold(
          'hh_server_1',
          HouseholdUpdate(name: 'Den'),
        );

        expect(capturedBody(), equals({'name': 'Den'}));
      });

      test('a cleared description is sent as null', () async {
        // The server stores a null description as cleared. Dropping the key
        // instead would leave the old description in place.
        stubPatch(_resp(updateEnvelope(_householdJson()), statusCode: 200));

        await remote.updateHousehold(
          'hh_server_1',
          HouseholdUpdate(clearDescription: true),
        );

        final body = capturedBody();
        expect(body, equals({'description': null}));
        expect(body.containsKey('description'), isTrue);
      });

      test('a new description is sent as given', () async {
        stubPatch(_resp(updateEnvelope(_householdJson()), statusCode: 200));

        await remote.updateHousehold(
          'hh_server_1',
          HouseholdUpdate(description: 'Board games'),
        );

        expect(capturedBody(), equals({'description': 'Board games'}));
      });

      test('the policy is nested under settings', () async {
        stubPatch(_resp(updateEnvelope(_householdJson()), statusCode: 200));

        await remote.updateHousehold(
          'hh_server_1',
          HouseholdUpdate(memberInvitePolicy: MemberInvitePolicy.off),
        );

        expect(
          capturedBody(),
          equals({
            'settings': {'memberInvitePolicy': 'Off'},
          }),
        );
      });

      test(
        'sends reach, language by its tag, and gamePoolReach inside settings',
        () async {
          stubPatch(_resp(updateEnvelope(_householdJson()), statusCode: 200));

          await remote.updateHousehold(
            'hh_server_1',
            HouseholdUpdate(
              reach: Reach.friends,
              language: _portuguese,
              memberInvitePolicy: MemberInvitePolicy.direct,
              gamePoolReach: Reach.friends,
            ),
          );

          expect(
            capturedBody(),
            equals({
              'reach': 'Friends',
              'language': 'pt-BR',
              'settings': {
                'memberInvitePolicy': 'Direct',
                'gamePoolReach': 'Friends',
              },
            }),
          );
        },
      );

      test('gamePoolReach alone is sent as the only settings key', () async {
        stubPatch(_resp(updateEnvelope(_householdJson()), statusCode: 200));

        await remote.updateHousehold(
          'hh_server_1',
          HouseholdUpdate(gamePoolReach: Reach.private),
        );

        expect(
          capturedBody(),
          equals({
            'settings': {'gamePoolReach': 'Private'},
          }),
        );
      });

      test('patches the household by its encoded id', () async {
        stubPatch(_resp(updateEnvelope(_householdJson()), statusCode: 200));

        await remote.updateHousehold('hh 1/x', HouseholdUpdate(name: 'Den'));

        verify(
          () => mockDio.patch<String>(
            '/api/households/hh%201%2Fx',
            options: any(named: 'options'),
            data: any(named: 'data'),
          ),
        ).called(1);
      });

      test('an empty update is refused before any request', () async {
        // The server answers a patch that names nothing with a 400.
        await expectLater(
          () => remote.updateHousehold('hh_server_1', HouseholdUpdate()),
          throwsArgumentError,
        );
        verifyNever(
          () => mockDio.patch<String>(
            any(),
            options: any(named: 'options'),
            data: any(named: 'data'),
          ),
        );
      });

      test(
        'an id that would leave its route is refused before any request',
        () async {
          // An empty or "." id would patch the collection route, and ".." the
          // one above it (#881).
          for (final id in ['', '.', '..']) {
            await expectLater(
              () => remote.updateHousehold(id, HouseholdUpdate(name: 'Den')),
              throwsA(
                isA<ArgumentError>().having(
                  (e) => e.name,
                  'name',
                  'householdId',
                ),
              ),
              reason: '"$id"',
            );
          }
          verifyNever(
            () => mockDio.patch<String>(
              any(),
              options: any(named: 'options'),
              data: any(named: 'data'),
            ),
          );
        },
      );
    });

    group('the answer', () {
      test('maps the answer, settings included', () async {
        stubPatch(
          _resp(
            updateEnvelope({
              ..._householdJson(name: 'Den', description: 'Board games'),
              'settings': {'memberInvitePolicy': 'NeedsApproval'},
            }),
            statusCode: 200,
          ),
        );

        final household = await remote.updateHousehold(
          'hh_server_1',
          HouseholdUpdate(name: 'Den'),
        );

        expect(household.id, 'hh_server_1');
        expect(household.name, 'Den');
        expect(household.description, 'Board games');
        expect(
          household.settings,
          const HouseholdSettings(
            memberInvitePolicy: MemberInvitePolicy.needsApproval,
          ),
        );
        expect(household.isDirty, isFalse);
        expect(household.isLocalOnly, isFalse);
      });

      test(
        'an update that set the language fills it from the update',
        () async {
          // PATCH answers languageTagId and no languageTag object (#123).
          stubPatch(
            _resp(
              updateEnvelope({
                ..._householdJson(),
                'languageTagId': _portuguese.id,
              }),
              statusCode: 200,
            ),
          );

          final household = await remote.updateHousehold(
            'hh_server_1',
            HouseholdUpdate(language: _portuguese),
          );

          expect(household.languageTagId, _portuguese.id);
          expect(household.language, _portuguese);
        },
      );

      test(
        'an update answer naming another language id leaves language null',
        () async {
          stubPatch(
            _resp(
              updateEnvelope({
                ..._householdJson(),
                'languageTagId': 'lang_other',
              }),
              statusCode: 200,
            ),
          );

          final household = await remote.updateHousehold(
            'hh_server_1',
            HouseholdUpdate(language: _portuguese),
          );

          expect(household.languageTagId, 'lang_other');
          expect(household.language, isNull);
        },
      );

      test('an answer that carries the language object keeps it', () async {
        const other = LanguageTagRef(
          id: 'lang_pt',
          tag: 'pt-PT',
          name: 'Portuguese (Portugal)',
        );
        stubPatch(
          _resp(
            updateEnvelope({
              ..._householdJson(),
              'languageTagId': other.id,
              'languageTag': {
                'id': other.id,
                'tag': other.tag,
                'name': other.name,
              },
            }),
            statusCode: 200,
          ),
        );

        final household = await remote.updateHousehold(
          'hh_server_1',
          HouseholdUpdate(language: _portuguese),
        );

        expect(household.language, other);
      });

      test('an update that left the language alone adds none', () async {
        stubPatch(_resp(updateEnvelope(_householdJson()), statusCode: 200));

        final household = await remote.updateHousehold(
          'hh_server_1',
          HouseholdUpdate(name: 'Den'),
        );

        expect(household.language, isNull);
      });

      test('an answer with no settings maps to none', () async {
        stubPatch(_resp(updateEnvelope(_householdJson()), statusCode: 200));

        final household = await remote.updateHousehold(
          'hh_server_1',
          HouseholdUpdate(name: 'Den'),
        );

        expect(household.settings, isNull);
      });

      test('an answer missing the household object is permanent', () {
        stubPatch(
          _resp({'message': 'success.household.updated'}, statusCode: 200),
        );

        expect(
          () => remote.updateHousehold(
            'hh_server_1',
            HouseholdUpdate(name: 'Den'),
          ),
          throwsA(isA<HouseholdRemotePermanentException>()),
        );
      });
    });

    group('failures', () {
      HouseholdRemoteDataSource remoteOver(Dio dio) =>
          HouseholdRemoteDataSourceImpl(dio);

      test('a 404 with the error envelope is not found', () async {
        final remote = remoteOver(
          cannedDio(
            body: envelope(404, 'common.not_found', 'Not Found'),
            statusCode: 404,
          ),
        );

        await expectLater(
          () => remote.updateHousehold(
            'hh_server_1',
            HouseholdUpdate(name: 'Den'),
          ),
          throwsA(
            isA<HouseholdNotFoundException>().having(
              (e) => e.statusCode,
              'statusCode',
              404,
            ),
          ),
        );
      });

      test('a 404 without the envelope stays transient', () async {
        final remote = remoteOver(
          cannedDio(
            body: '<html>Not Found</html>',
            statusCode: 404,
            contentType: 'text/html',
          ),
        );

        await expectLater(
          () => remote.updateHousehold(
            'hh_server_1',
            HouseholdUpdate(name: 'Den'),
          ),
          throwsA(
            isA<HouseholdRemoteTransientException>().having(
              (e) => e.statusCode,
              'statusCode',
              404,
            ),
          ),
        );
      });

      test('a 403 with the envelope is permanent', () async {
        final remote = remoteOver(
          cannedDio(
            body: envelope(403, 'common.forbidden.update', 'Forbidden'),
            statusCode: 403,
          ),
        );

        await expectLater(
          () => remote.updateHousehold(
            'hh_server_1',
            HouseholdUpdate(name: 'Den'),
          ),
          throwsA(
            isA<HouseholdRemotePermanentException>().having(
              (e) => e.statusCode,
              'statusCode',
              403,
            ),
          ),
        );
      });

      test('a 400 is permanent', () async {
        final remote = remoteOver(
          cannedDio(
            body: envelope(400, 'validation.isEnum', 'Bad Request'),
            statusCode: 400,
          ),
        );

        await expectLater(
          () => remote.updateHousehold(
            'hh_server_1',
            HouseholdUpdate(name: 'Den'),
          ),
          throwsA(
            isA<HouseholdRemotePermanentException>()
                .having((e) => e.statusCode, 'statusCode', 400)
                .having((e) => e.code, 'code', isNull),
          ),
        );
      });

      test('a 400 refusing a game pool wider than the household carries its '
          'code', () async {
        final remote = remoteOver(
          cannedDio(
            body: jsonEncode({
              'statusCode': 400,
              'error': 'Bad Request',
              'code': 'GAME_POOL_REACH_WIDER_THAN_HOUSEHOLD',
              'message':
                  "A household's game pool can't reach further than "
                  'the household itself.',
            }),
            statusCode: 400,
          ),
        );

        await expectLater(
          () => remote.updateHousehold(
            'hh_server_1',
            HouseholdUpdate(gamePoolReach: Reach.friends),
          ),
          throwsA(
            isA<HouseholdRemotePermanentException>()
                .having((e) => e.statusCode, 'statusCode', 400)
                .having(
                  (e) => e.code,
                  'code',
                  HouseholdErrorCode.gamePoolReachWiderThanHousehold,
                ),
          ),
        );
      });

      test('a code a newer server adds reads as none', () async {
        final remote = remoteOver(
          cannedDio(
            body: jsonEncode({'code': 'SOMETHING_NEW', 'message': 'No.'}),
            statusCode: 400,
          ),
        );

        await expectLater(
          () => remote.updateHousehold(
            'hh_server_1',
            HouseholdUpdate(name: 'Den'),
          ),
          throwsA(
            isA<HouseholdRemotePermanentException>().having(
              (e) => e.code,
              'code',
              isNull,
            ),
          ),
        );
      });

      test('a thrown 404 with the envelope is not found too', () async {
        // An injected Dio without the permissive validateStatus throws the
        // 404 instead of returning it. The body must still decide.
        final remote = remoteOver(
          cannedDio(
            body: envelope(404, 'common.not_found', 'Not Found'),
            statusCode: 404,
            permissiveStatus: false,
          ),
        );

        await expectLater(
          () => remote.updateHousehold(
            'hh_server_1',
            HouseholdUpdate(name: 'Den'),
          ),
          throwsA(isA<HouseholdNotFoundException>()),
        );
      });

      test('a connection error is transient', () {
        when(
          () => mockDio.patch<String>(
            any(),
            options: any(named: 'options'),
            data: any(named: 'data'),
          ),
        ).thenThrow(_dioError(DioExceptionType.connectionError));

        expect(
          () => remote.updateHousehold(
            'hh_server_1',
            HouseholdUpdate(name: 'Den'),
          ),
          throwsA(isA<HouseholdRemoteTransientException>()),
        );
      });
    });
  });

  group('HouseholdRemoteDataSourceImpl.deleteHousehold (#477)', () {
    Map<String, dynamic> deleteEnvelope({
      Object? restorableUntil = '2027-01-08T00:00:00.000Z',
    }) => {
      'message': 'success.household.deleted',
      'household': _householdJson(deletedAt: '2026-12-09T00:00:00.000Z'),
      'restorableUntil': restorableUntil,
    };

    void stubDelete(Response<String> response) {
      when(
        () => mockDio.delete<String>(any(), options: any(named: 'options')),
      ).thenAnswer((_) async => response);
    }

    String envelope(int status, String message, String error) =>
        jsonEncode({'statusCode': status, 'message': message, 'error': error});

    HouseholdRemoteDataSource remoteOver(Dio dio) =>
        HouseholdRemoteDataSourceImpl(dio);

    test('deletes the household by its encoded id', () async {
      stubDelete(_resp(deleteEnvelope(), statusCode: 200));

      await remote.deleteHousehold('hh 1/x');

      verify(
        () => mockDio.delete<String>(
          '/api/households/hh%201%2Fx',
          options: any(named: 'options'),
        ),
      ).called(1);
    });

    test('pins the response type', () async {
      stubDelete(_resp(deleteEnvelope(), statusCode: 200));

      await remote.deleteHousehold('hh_server_1');

      final options =
          verify(
                () => mockDio.delete<String>(
                  any(),
                  options: captureAny(named: 'options'),
                ),
              ).captured.single
              as Options;
      expect(options.responseType, ResponseType.plain);
    });

    test('reads the end of the undo window', () async {
      stubDelete(_resp(deleteEnvelope(), statusCode: 200));

      final deletion = await remote.deleteHousehold('hh_server_1');

      expect(deletion.restorableUntil, DateTime.utc(2027, 1, 8));
      expect(deletion.restorableUntil!.isUtc, isTrue);
    });

    test('a null restorableUntil is no undo', () async {
      stubDelete(
        _resp(deleteEnvelope(restorableUntil: null), statusCode: 200),
      );

      final deletion = await remote.deleteHousehold('hh_server_1');

      expect(deletion.restorableUntil, isNull);
    });

    test('an absent restorableUntil is no undo, like a null one', () async {
      stubDelete(
        _resp(
          deleteEnvelope()..remove('restorableUntil'),
          statusCode: 200,
        ),
      );

      final deletion = await remote.deleteHousehold('hh_server_1');

      expect(deletion.restorableUntil, isNull);
    });

    // The household is deleted: an Undo not offered is the most a time the
    // client can't read may cost, never a delete reported as refused.
    for (final (label, value) in [
      ('a string that is not a timestamp', 'soon'),
      ('a number', 1767830400000),
      ('an object', {'at': '2027-01-08T00:00:00.000Z'}),
    ]) {
      test('a restorableUntil that is $label is no undo, and the delete is '
          'done', () async {
        stubDelete(
          _resp(deleteEnvelope(restorableUntil: value), statusCode: 200),
        );

        final deletion = await remote.deleteHousehold('hh_server_1');

        expect(deletion.restorableUntil, isNull);
      });
    }

    test('an answer with no household, or one that is not read, is still a '
        'delete done', () async {
      stubDelete(
        _resp({
          'message': 'success.household.deleted',
          'restorableUntil': '2027-01-08T00:00:00.000Z',
        }, statusCode: 200),
      );
      expect(
        (await remote.deleteHousehold('hh_server_1')).restorableUntil,
        DateTime.utc(2027, 1, 8),
      );

      stubDelete(
        _resp(
          deleteEnvelope()..['household'] = {'id': 'hh_server_1'},
          statusCode: 200,
        ),
      );
      expect(
        (await remote.deleteHousehold('hh_server_1')).restorableUntil,
        DateTime.utc(2027, 1, 8),
      );
    });

    test('a 2xx that is not a JSON object stays permanent: something other '
        'than the API may have answered it', () async {
      final remote = remoteOver(
        cannedDio(
          body: '<html>Signed in</html>',
          statusCode: 200,
          contentType: 'text/html',
        ),
      );

      await expectLater(
        () => remote.deleteHousehold('hh_server_1'),
        throwsA(
          isA<HouseholdRemotePermanentException>().having(
            (e) => e.statusCode,
            'statusCode',
            200,
          ),
        ),
      );
    });

    test(
      'an id that would leave its route is refused before any request',
      () async {
        for (final id in ['', '.', '..']) {
          await expectLater(
            () => remote.deleteHousehold(id),
            throwsA(
              isA<ArgumentError>().having((e) => e.name, 'name', 'householdId'),
            ),
            reason: '"$id"',
          );
        }
        verifyNever(
          () => mockDio.delete<String>(any(), options: any(named: 'options')),
        );
      },
    );

    group('failures', () {
      test('a 404 with the error envelope is not found', () async {
        final remote = remoteOver(
          cannedDio(
            body: envelope(404, 'common.not_found', 'Not Found'),
            statusCode: 404,
          ),
        );

        await expectLater(
          () => remote.deleteHousehold('hh_server_1'),
          throwsA(
            isA<HouseholdNotFoundException>().having(
              (e) => e.statusCode,
              'statusCode',
              404,
            ),
          ),
        );
      });

      test('a 404 without the envelope stays transient', () async {
        final remote = remoteOver(
          cannedDio(
            body: '<html>Not Found</html>',
            statusCode: 404,
            contentType: 'text/html',
          ),
        );

        await expectLater(
          () => remote.deleteHousehold('hh_server_1'),
          throwsA(isA<HouseholdRemoteTransientException>()),
        );
      });

      test('a 403 with the envelope is permanent', () async {
        final remote = remoteOver(
          cannedDio(
            body: envelope(403, 'common.forbidden.delete', 'Forbidden'),
            statusCode: 403,
          ),
        );

        await expectLater(
          () => remote.deleteHousehold('hh_server_1'),
          throwsA(
            isA<HouseholdRemotePermanentException>().having(
              (e) => e.statusCode,
              'statusCode',
              403,
            ),
          ),
        );
      });

      test('a 400 is permanent', () async {
        final remote = remoteOver(
          cannedDio(
            body: envelope(400, 'validation.isString', 'Bad Request'),
            statusCode: 400,
          ),
        );

        await expectLater(
          () => remote.deleteHousehold('hh_server_1'),
          throwsA(isA<HouseholdRemotePermanentException>()),
        );
      });

      test('a 409 is permanent here: it means nothing on a delete', () async {
        final remote = remoteOver(
          cannedDio(
            body: envelope(409, 'common.conflict', 'Conflict'),
            statusCode: 409,
          ),
        );

        await expectLater(
          () => remote.deleteHousehold('hh_server_1'),
          throwsA(isA<HouseholdRemotePermanentException>()),
        );
      });

      test('a 503 is transient', () async {
        final remote = remoteOver(
          cannedDio(
            body: envelope(503, 'unavailable', 'Service Unavailable'),
            statusCode: 503,
          ),
        );

        await expectLater(
          () => remote.deleteHousehold('hh_server_1'),
          throwsA(
            isA<HouseholdRemoteTransientException>().having(
              (e) => e.statusCode,
              'statusCode',
              503,
            ),
          ),
        );
      });

      test('a thrown 404 with the envelope is not found too', () async {
        final remote = remoteOver(
          cannedDio(
            body: envelope(404, 'common.not_found', 'Not Found'),
            statusCode: 404,
            permissiveStatus: false,
          ),
        );

        await expectLater(
          () => remote.deleteHousehold('hh_server_1'),
          throwsA(isA<HouseholdNotFoundException>()),
        );
      });

      test('a connection error is transient', () async {
        when(
          () => mockDio.delete<String>(any(), options: any(named: 'options')),
        ).thenThrow(_dioError(DioExceptionType.connectionError));

        await expectLater(
          () => remote.deleteHousehold('hh_server_1'),
          throwsA(
            isA<HouseholdRemoteTransientException>().having(
              (e) => e.statusCode,
              'statusCode',
              isNull,
            ),
          ),
        );
      });
    });
  });

  group('HouseholdRemoteDataSourceImpl.restoreHousehold (#413)', () {
    Map<String, dynamic> restoreEnvelope() => {
      'message': 'success.household.restored',
      'household': _householdJson(),
    };

    String envelope(int status, String message, String error) =>
        jsonEncode({'statusCode': status, 'message': message, 'error': error});

    HouseholdRemoteDataSource remoteOver(Dio dio) =>
        HouseholdRemoteDataSourceImpl(dio);

    test('posts to the restore route by the encoded id', () async {
      stubPost(_resp(restoreEnvelope(), statusCode: 200));

      await remote.restoreHousehold('hh 1/x');

      verify(
        () => mockDio.post<String>(
          '/api/households/hh%201%2Fx/restore',
          options: any(named: 'options'),
          data: any(named: 'data'),
        ),
      ).called(1);
    });

    test('pins the response type', () async {
      stubPost(_resp(restoreEnvelope(), statusCode: 200));

      await remote.restoreHousehold('hh_server_1');

      final options =
          verify(
                () => mockDio.post<String>(
                  any(),
                  options: captureAny(named: 'options'),
                  data: any(named: 'data'),
                ),
              ).captured.single
              as Options;
      expect(options.responseType, ResponseType.plain);
    });

    // The household is live again, and the refresh after a restore reads
    // it: a household the client can't map must not report the restore as
    // failed.
    test('an answer with no household, or one that is not read, is still a '
        'restore done', () async {
      stubPost(
        _resp({'message': 'success.household.restored'}, statusCode: 200),
      );
      await remote.restoreHousehold('hh_server_1');

      stubPost(
        _resp({
          'message': 'success.household.restored',
          'household': {'id': 'hh_server_1'},
        }, statusCode: 200),
      );
      await remote.restoreHousehold('hh_server_1');
    });

    test('a 2xx that is not a JSON object stays permanent: something other '
        'than the API may have answered it', () async {
      final remote = remoteOver(
        cannedDio(
          body: '<html>Signed in</html>',
          statusCode: 200,
          contentType: 'text/html',
        ),
      );

      await expectLater(
        () => remote.restoreHousehold('hh_server_1'),
        throwsA(
          isA<HouseholdRemotePermanentException>().having(
            (e) => e.statusCode,
            'statusCode',
            200,
          ),
        ),
      );
    });

    test(
      'an id that would leave its route is refused before any request',
      () async {
        for (final id in ['', '.', '..']) {
          await expectLater(
            () => remote.restoreHousehold(id),
            throwsA(
              isA<ArgumentError>().having((e) => e.name, 'name', 'householdId'),
            ),
            reason: '"$id"',
          );
        }
        verifyNever(
          () => mockDio.post<String>(
            any(),
            options: any(named: 'options'),
            data: any(named: 'data'),
          ),
        );
      },
    );

    group('failures', () {
      test('a 409 with the error envelope is already live', () async {
        final remote = remoteOver(
          cannedDio(
            body: envelope(409, 'common.conflict', 'Conflict'),
            statusCode: 409,
          ),
        );

        await expectLater(
          () => remote.restoreHousehold('hh_server_1'),
          throwsA(
            isA<HouseholdAlreadyLiveException>().having(
              (e) => e.statusCode,
              'statusCode',
              409,
            ),
          ),
        );
      });

      test('a thrown 409 is already live too', () async {
        final remote = remoteOver(
          cannedDio(
            body: envelope(409, 'common.conflict', 'Conflict'),
            statusCode: 409,
            permissiveStatus: false,
          ),
        );

        await expectLater(
          () => remote.restoreHousehold('hh_server_1'),
          throwsA(isA<HouseholdAlreadyLiveException>()),
        );
      });

      test(
        'a 409 without the envelope is permanent, not already live',
        () async {
          // Something in front of the API answered. It is no statement that the
          // household is live, so a restore is not read as done.
          final remote = remoteOver(
            cannedDio(
              body: '<html>Conflict</html>',
              statusCode: 409,
              contentType: 'text/html',
            ),
          );

          await expectLater(
            () => remote.restoreHousehold('hh_server_1'),
            throwsA(
              isA<HouseholdRemotePermanentException>().having(
                (e) => e.statusCode,
                'statusCode',
                409,
              ),
            ),
          );
        },
      );

      test('a deadlock 409 is transient, not already live', () async {
        final remote = remoteOver(
          cannedDio(
            body: jsonEncode({
              'statusCode': 409,
              'message': 'retry',
              'error': 'Conflict',
              'retryable': true,
            }),
            statusCode: 409,
          ),
        );

        await expectLater(
          () => remote.restoreHousehold('hh_server_1'),
          throwsA(isA<HouseholdRemoteTransientException>()),
        );
      });

      test('a 404 with the error envelope is not found', () async {
        final remote = remoteOver(
          cannedDio(
            body: envelope(404, 'common.not_found', 'Not Found'),
            statusCode: 404,
          ),
        );

        await expectLater(
          () => remote.restoreHousehold('hh_server_1'),
          throwsA(
            isA<HouseholdNotFoundException>().having(
              (e) => e.statusCode,
              'statusCode',
              404,
            ),
          ),
        );
      });

      test('a 404 without the envelope stays transient', () async {
        final remote = remoteOver(
          cannedDio(
            body: '<html>Not Found</html>',
            statusCode: 404,
            contentType: 'text/html',
          ),
        );

        await expectLater(
          () => remote.restoreHousehold('hh_server_1'),
          throwsA(isA<HouseholdRemoteTransientException>()),
        );
      });

      test('a 403 with the envelope is permanent', () async {
        final remote = remoteOver(
          cannedDio(
            body: envelope(403, 'common.forbidden', 'Forbidden'),
            statusCode: 403,
          ),
        );

        await expectLater(
          () => remote.restoreHousehold('hh_server_1'),
          throwsA(isA<HouseholdRemotePermanentException>()),
        );
      });

      test('a 400 is permanent', () async {
        final remote = remoteOver(
          cannedDio(
            body: envelope(400, 'validation.isString', 'Bad Request'),
            statusCode: 400,
          ),
        );

        await expectLater(
          () => remote.restoreHousehold('hh_server_1'),
          throwsA(isA<HouseholdRemotePermanentException>()),
        );
      });

      test('a 503 is transient', () async {
        final remote = remoteOver(
          cannedDio(
            body: envelope(503, 'unavailable', 'Service Unavailable'),
            statusCode: 503,
          ),
        );

        await expectLater(
          () => remote.restoreHousehold('hh_server_1'),
          throwsA(isA<HouseholdRemoteTransientException>()),
        );
      });

      test('a connection error is transient', () async {
        stubPostThrows(_dioError(DioExceptionType.connectionError));

        await expectLater(
          () => remote.restoreHousehold('hh_server_1'),
          throwsA(isA<HouseholdRemoteTransientException>()),
        );
      });
    });
  });
}
