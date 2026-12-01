import 'dart:convert';

import 'package:bge_test_support/network.dart';
import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

const _kHtml = '<!doctype html><html><body>Sign in to continue</body></html>';

/// Nest's rendering of any `HttpException` that carries a message.
String _envelope(
  int status,
  String error, {
  String message = 'errors.game_collection.rejected',
}) => jsonEncode({'statusCode': status, 'message': message, 'error': error});

Map<String, dynamic> _entry(String id) => {
  'id': id,
  'userId': 'user-abc',
  'platformGameId': 'pg_1',
  'medium': 'Physical',
  'quantity': 1,
  'rating': null,
  'playCount': 0,
  'playAgain': null,
  'favorite': false,
  'comment': null,
  'lastPlayed': null,
  'lastUpdated': null,
  'deletedAt': null,
  'deleteReason': null,
  'createdAt': '2026-01-15T10:30:00.000Z',
  'updatedAt': '2026-02-02T09:00:00.000Z',
  'visibility': 'Private',
  'platformGame': {
    'id': 'pg_1',
    'image': null,
    'thumbnail': null,
    'platform': {'id': 'plat_1', 'name': 'Tabletop', 'slug': 'tabletop'},
    'game': {
      'id': 'g_1',
      'title': 'Brass: Birmingham',
      'subtitle': null,
      'image': null,
      'thumbnail': null,
    },
  },
};

/// A `GET /api/game-collections` body as the wire carries it: the rows plus
/// the `pagination` object every list envelope has (backend#230).
String _listBody(List<Map<String, dynamic>> rows) => jsonEncode({
  'collections': rows,
  'pagination': {
    'page': 1,
    'limit': 100,
    'total': rows.length,
    'totalPages': 1,
    'hasMore': false,
  },
});

void main() {
  GameCollectionRemoteDataSource remoteOver(Dio dio) =>
      GameCollectionRemoteDataSourceImpl(dio);

  // The rows measured on #351, against a real Dio. The suite next door stubs
  // `Dio` itself, so Dio's own body handling never runs and every one of these
  // passes against the bug.
  group('an answered request classifies by its status (#351)', () {
    test('an HTML 200 under text/html is permanent, with its status', () async {
      final remote = remoteOver(
        cannedDio(body: _kHtml, statusCode: 200, contentType: 'text/html'),
      );

      await expectLater(
        remote.fetchCollectionPage(),
        throwsA(
          isA<GameCollectionRemotePermanentException>().having(
            (e) => e.statusCode,
            'statusCode',
            200,
          ),
        ),
      );
    });

    test('an HTML 200 under application/json keeps its status', () async {
      final remote = remoteOver(cannedDio(body: _kHtml, statusCode: 200));

      await expectLater(
        remote.fetchCollectionPage(),
        throwsA(
          isA<GameCollectionRemotePermanentException>().having(
            (e) => e.statusCode,
            'statusCode',
            200,
          ),
        ),
      );
    });

    test('a truncated JSON 200 is permanent, with its status', () async {
      final remote = remoteOver(
        cannedDio(body: '{"collections": [{"id": "gc_1"', statusCode: 200),
      );

      await expectLater(
        remote.fetchCollectionPage(),
        throwsA(
          isA<GameCollectionRemotePermanentException>().having(
            (e) => e.statusCode,
            'statusCode',
            200,
          ),
        ),
      );
    });

    test('an HTML 400 under application/json keeps its status', () async {
      final remote = remoteOver(cannedDio(body: _kHtml, statusCode: 400));

      await expectLater(
        remote.fetchCollectionPage(),
        throwsA(
          isA<GameCollectionRemotePermanentException>().having(
            (e) => e.statusCode,
            'statusCode',
            400,
          ),
        ),
      );
    });

    test('an HTML 404 under application/json is transient, with its '
        'status', () async {
      final remote = remoteOver(cannedDio(body: _kHtml, statusCode: 404));

      await expectLater(
        remote.fetchCollectionPage(),
        throwsA(
          isA<GameCollectionRemoteTransientException>().having(
            (e) => e.statusCode,
            'statusCode',
            404,
          ),
        ),
      );
    });

    test('a 5xx with an HTML body stays transient', () async {
      final remote = remoteOver(
        cannedDio(body: _kHtml, statusCode: 502, contentType: 'text/html'),
      );

      await expectLater(
        remote.fetchCollectionPage(),
        throwsA(isA<GameCollectionRemoteTransientException>()),
      );
    });

    test('a valid envelope still maps through the real pipeline', () async {
      final remote = remoteOver(
        cannedDio(body: _listBody([_entry('gc_1')]), statusCode: 200),
      );

      final page = await remote.fetchCollectionPage();
      expect(page.items, hasLength(1));
      expect(page.items.single.snapshot.entry.id, 'gc_1');
      expect(page.meta.hasMore, isFalse);
    });
  });

  group("the embedded game's expansion fields (#711)", () {
    test("reads the embedded game's base games and content type", () async {
      final row = _entry('gc_1');
      final platformGame = row['platformGame'] as Map<String, dynamic>;
      platformGame['game'] = <String, dynamic>{
        ...(platformGame['game'] as Map<String, dynamic>),
        'contentType': 'Expansion',
        'baseGames': [
          {'gameId': 'b1', 'isStandalone': false},
        ],
      };
      final remote = remoteOver(
        cannedDio(body: _listBody([row]), statusCode: 200),
      );

      final summary = (await remote.fetchCollectionPage()).items.single.summary;

      expect(summary.game.contentType, ContentType.expansion);
      expect(summary.game.baseGames, const [
        ExpansionLink(gameId: 'b1', isStandalone: false),
      ]);
    });

    test('a row without them leaves both null', () async {
      final remote = remoteOver(
        cannedDio(body: _listBody([_entry('gc_1')]), statusCode: 200),
      );

      final summary = (await remote.fetchCollectionPage()).items.single.summary;

      expect(summary.game.contentType, isNull);
      expect(summary.game.baseGames, isNull);
    });
  });

  // Every request asks for `Response<String>`, which takes the body out from
  // under Dio's transformer — including the 50 KB isolate offload it applies.
  group('a large body still decodes off-isolate', () {
    test('a page over the 50 KB threshold parses correctly', () async {
      // A full page and no more: the server never returns more than `limit`.
      final entries = List.generate(100, (i) => _entry('gc_$i'));
      final body = _listBody(entries);
      expect(
        body.codeUnits.length,
        greaterThan(50 * 1024),
        reason: 'the fixture must cross the isolate threshold to test it',
      );

      final remote = remoteOver(cannedDio(body: body, statusCode: 200));

      final page = await remote.fetchCollectionPage();
      expect(page.items, hasLength(100));
      expect(page.items.last.snapshot.entry.id, 'gc_99');
    });
  });

  // `fetch`'s forcing block is skipped when the injected instance is already
  // set to bytes/stream, and `assureResponse` then casts to `String` anyway —
  // the same status-losing throw by another route. So the type is pinned on
  // the request rather than inherited (#360).
  group('responseType is pinned per request', () {
    for (final type in [ResponseType.bytes, ResponseType.stream]) {
      test(
        'an injected Dio set to responseType.${type.name} cannot reintroduce '
        'the status-losing cast',
        () async {
          final dio = cannedDio(body: _kHtml, statusCode: 400)
            ..options.responseType = type;

          await expectLater(
            remoteOver(dio).fetchCollectionPage(),
            throwsA(
              isA<GameCollectionRemotePermanentException>().having(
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

  // The 404 branch reads the API's error envelope before it will call a 404 a
  // statement about a row. With the body arriving as a `String`, that check
  // has to probe it — otherwise every application 404 reads as unreachable.
  group('the 404 envelope check survives a String body', () {
    test('an application 404 on an update is a missing row', () async {
      final remote = remoteOver(
        cannedDio(
          body: _envelope(
            404,
            'Not Found',
            message: 'errors.game_collection.not_found',
          ),
          statusCode: 404,
        ),
      );

      await expectLater(
        remote.updateEntry(id: 'gc_1', rating: 3),
        throwsA(isA<GameCollectionNotFoundException>()),
      );
    });

    test('a proxy 404 on the same route is transient, not a missing '
        'row', () async {
      final remote = remoteOver(
        cannedDio(body: _kHtml, statusCode: 404, contentType: 'text/html'),
      );

      await expectLater(
        remote.updateEntry(id: 'gc_1', rating: 3),
        throwsA(isA<GameCollectionRemoteTransientException>()),
      );
    });

    test('an application 404 on a removal means already removed', () async {
      final remote = remoteOver(
        cannedDio(
          body: _envelope(
            404,
            'Not Found',
            message: 'errors.game_collection.not_found',
          ),
          statusCode: 404,
        ),
      );

      await expectLater(
        remote.removeEntry('gc_1'),
        throwsA(isA<GameCollectionAlreadyRemovedException>()),
      );
    });

    test('a proxy 404 on a removal does not report the row removed', () async {
      final remote = remoteOver(
        cannedDio(body: _kHtml, statusCode: 404, contentType: 'text/html'),
      );

      await expectLater(
        remote.removeEntry('gc_1'),
        throwsA(isA<GameCollectionRemoteTransientException>()),
      );
    });

    // The probe that reads the envelope out of raw text is bounded, because it
    // runs synchronously on the UI isolate. That bound is a second condition on
    // the row-level 404 rule, and it narrows it: an envelope past the bound is
    // not read, so the 404 falls back to "the route was not reachable".
    //
    // The direction is the safe one — a removal retries instead of being
    // marked completed for a request the service may never have seen — and no
    // real envelope comes close to the bound. Pinned so the narrowing is a
    // decision on the record rather than a surprise.
    test('an envelope past the probe bound is not read, so the 404 stays '
        'transient', () async {
      final oversized = jsonEncode({
        'statusCode': 404,
        'message': 'x' * (8 * 1024),
        'error': 'Not Found',
      });

      final remote = remoteOver(cannedDio(body: oversized, statusCode: 404));

      await expectLater(
        remote.removeEntry('gc_1'),
        throwsA(isA<GameCollectionRemoteTransientException>()),
      );
    });

    test('an envelope comfortably inside the bound is still read', () async {
      final sized = jsonEncode({
        'statusCode': 404,
        'message': 'x' * 512,
        'error': 'Not Found',
      });

      final remote = remoteOver(cannedDio(body: sized, statusCode: 404));

      await expectLater(
        remote.removeEntry('gc_1'),
        throwsA(isA<GameCollectionAlreadyRemovedException>()),
      );
    });

    test('a list 404 is transient even with the envelope', () async {
      final remote = remoteOver(
        cannedDio(
          body: _envelope(
            404,
            'Not Found',
            message: 'errors.game_collection.not_found',
          ),
          statusCode: 404,
        ),
      );

      await expectLater(
        remote.fetchCollectionPage(),
        throwsA(isA<GameCollectionRemoteTransientException>()),
      );
    });
  });

  // No collection route emits a 407 either — it is defined to come from a
  // proxy, so it says the request never reached the application. Same
  // reasoning as #350, no per-source decision attached. The 403 half landed
  // here too (#365).
  group('proxy-originated 4xx (#365)', () {
    test('407 is transient on a queued write', () async {
      final remote = remoteOver(
        cannedDio(
          body: '<html>Proxy Authentication Required</html>',
          statusCode: 407,
          contentType: 'text/html',
        ),
      );

      await expectLater(
        remote.removeEntry('gc_1'),
        throwsA(
          isA<GameCollectionRemoteTransientException>().having(
            (e) => e.statusCode,
            'statusCode',
            407,
          ),
        ),
      );
    });

    test('407 is transient on a read too', () async {
      final remote = remoteOver(
        cannedDio(
          body: '<html>Proxy Authentication Required</html>',
          statusCode: 407,
          contentType: 'text/html',
        ),
      );

      await expectLater(
        remote.fetchCollectionPage(),
        throwsA(isA<GameCollectionRemoteTransientException>()),
      );
    });

    test('an envelope-free 403 is transient on a queued write', () async {
      final remote = remoteOver(
        cannedDio(
          body: '<html>Blocked</html>',
          statusCode: 403,
          contentType: 'text/html',
        ),
      );

      await expectLater(
        remote.removeEntry('gc_1'),
        throwsA(
          isA<GameCollectionRemoteTransientException>().having(
            (e) => e.statusCode,
            'statusCode',
            403,
          ),
        ),
      );
    });

    test('a 403 carrying the API envelope stays permanent', () async {
      final remote = remoteOver(
        cannedDio(
          body: _envelope(
            403,
            'Forbidden',
            message: 'errors.game_collection.forbidden',
          ),
          statusCode: 403,
        ),
      );

      await expectLater(
        remote.fetchCollectionPage(),
        throwsA(
          isA<GameCollectionRemotePermanentException>().having(
            (e) => e.statusCode,
            'statusCode',
            403,
          ),
        ),
      );
    });
  });
  // A copy route is read by its code (#1134). The server's coded refusals are
  // the whole error envelope, but a coded body may lack it, so the code is
  // read off the body either way.
  group('a copy route reads the code of a refusal (#1134)', () {
    String coded(
      int status,
      String? code, {
      bool enveloped = true,
      String error = 'Error',
    }) => jsonEncode({
      if (enveloped) 'statusCode': status,
      'message': 'errors.game_collection.rejected',
      if (enveloped) 'error': error,
      'code': ?code,
    });

    // The read of one entry needs the code too: the drain settles an entry it
    // calls gone as removed, and drops the row it has.
    group('fetchEntry', () {
      Future<Object?> read(String body, {int statusCode = 404}) =>
          remoteOver(cannedDio(body: body, statusCode: statusCode)).fetchEntry(
            'gc_1',
          );

      test('a 404 that names the entry is the entry missing', () async {
        await expectLater(
          read(coded(404, 'COLLECTION_ENTRY_NOT_FOUND')),
          throwsA(
            isA<GameCollectionNotFoundException>().having(
              (e) => e.statusCode,
              'statusCode',
              404,
            ),
          ),
        );
      });

      for (final (name, code) in [
        ('no code', null),
        ("Nest's route-not-found code", 'ROUTE_NOT_FOUND'),
        ('a code this build does not know', 'COLLECTION_FROM_THE_FUTURE'),
      ]) {
        test('an enveloped 404 with $name is transient, never the entry '
            'missing', () async {
          await expectLater(
            read(coded(404, code)),
            throwsA(
              isA<GameCollectionRemoteTransientException>().having(
                (e) => e.statusCode,
                'statusCode',
                404,
              ),
            ),
          );
        });
      }

      test('a proxy 404 is transient', () async {
        await expectLater(
          read(_kHtml),
          throwsA(isA<GameCollectionRemoteTransientException>()),
        );
      });
    });

    // Every call that sends a copy request, each over a real Dio that answers
    // [status] with [body].
    final routes = <String, Future<Object?> Function(Dio dio)>{
      'addCopy': (dio) => remoteOver(
        dio,
      ).addCopy('gc_1', clientRequestId: 'key_1'),
      'removeCopy': (dio) => remoteOver(
        dio,
      ).removeCopy('gc_1', 'copy_1', removedOn: PartialDate.year(2020)),
      'updateCopy': (dio) => remoteOver(
        dio,
      ).updateCopy('gc_1', 'copy_1', clear: const {CopyField.note}),
    };

    for (final MapEntry(key: route, value: call) in routes.entries) {
      group(route, () {
        test('a coded 404 naming the copy is the copy gone', () async {
          await expectLater(
            call(
              cannedDio(
                body: coded(404, 'COLLECTION_COPY_NOT_FOUND'),
                statusCode: 404,
              ),
            ),
            throwsA(
              isA<GameCollectionCopyNotFoundException>()
                  .having((e) => e.statusCode, 'statusCode', 404)
                  .having((e) => e.isRetryable, 'isRetryable', isFalse),
            ),
          );
        });

        test('a coded 404 naming the entry is the entry missing, not the '
            'copy', () async {
          await expectLater(
            call(
              cannedDio(
                body: coded(404, 'COLLECTION_ENTRY_NOT_FOUND'),
                statusCode: 404,
              ),
            ),
            throwsA(
              isA<GameCollectionNotFoundException>().having(
                (e) => e,
                'is not a copy gone',
                isNot(isA<GameCollectionCopyNotFoundException>()),
              ),
            ),
          );
        });

        test('an enveloped 404 with no code is transient (Nest answers an '
            'unmatched route that way)', () async {
          await expectLater(
            call(cannedDio(body: coded(404, null), statusCode: 404)),
            throwsA(isA<GameCollectionRemoteTransientException>()),
          );
        });

        test("Nest's own route-not-found code is transient", () async {
          await expectLater(
            call(
              cannedDio(body: coded(404, 'ROUTE_NOT_FOUND'), statusCode: 404),
            ),
            throwsA(isA<GameCollectionRemoteTransientException>()),
          );
        });

        test('an envelope-free 404 is transient', () async {
          await expectLater(
            call(
              cannedDio(
                body: _kHtml,
                statusCode: 404,
                contentType: 'text/html',
              ),
            ),
            throwsA(isA<GameCollectionRemoteTransientException>()),
          );
          await expectLater(
            call(
              cannedDio(
                body: coded(
                  404,
                  'COLLECTION_COPY_NOT_FOUND',
                  enveloped: false,
                ),
                statusCode: 404,
              ),
            ),
            throwsA(isA<GameCollectionRemoteTransientException>()),
          );
        });

        test('a 404 for a release or platform game that is gone is permanent '
            'and carries its code', () async {
          for (final code in [
            CollectionErrorCode.releaseNotFound,
            CollectionErrorCode.platformGameNotFound,
            CollectionErrorCode.revisionNotFound,
            CollectionErrorCode.ratingChangeNotFound,
          ]) {
            await expectLater(
              call(cannedDio(body: coded(404, code.wire), statusCode: 404)),
              throwsA(
                isA<GameCollectionRemotePermanentException>()
                    .having((e) => e.code, 'code', code)
                    .having((e) => e.statusCode, 'statusCode', 404),
              ),
              reason: code.wire,
            );
          }
        });
      });
    }

    // Every code the server sends beside a 400 or a 409, once each, on the
    // copy routes and on the entry routes that can carry a copy.
    const refusals = <CollectionErrorCode, int>{
      CollectionErrorCode.copyLimitReached: 409,
      CollectionErrorCode.copyNotRemoved: 409,
      CollectionErrorCode.lastCopy: 409,
      CollectionErrorCode.conditionDigital: 400,
      CollectionErrorCode.dateInFuture: 400,
      CollectionErrorCode.dateOrder: 400,
      CollectionErrorCode.currencyUnknown: 400,
      CollectionErrorCode.releasePlatformMismatch: 400,
    };

    for (final MapEntry(key: code, value: status) in refusals.entries) {
      test('${code.wire}: a $status is permanent and carries its code, '
          'enveloped or not', () async {
        for (final enveloped in [true, false]) {
          final remote = remoteOver(
            cannedDio(
              body: coded(status, code.wire, enveloped: enveloped),
              statusCode: status,
            ),
          );

          await expectLater(
            remote.addCopy('gc_1', clientRequestId: 'key_1'),
            throwsA(
              isA<GameCollectionRemotePermanentException>()
                  .having((e) => e.code, 'code', code)
                  .having((e) => e.statusCode, 'statusCode', status),
            ),
            reason: 'addCopy, enveloped: $enveloped',
          );
          await expectLater(
            remote.removeCopy(
              'gc_1',
              'copy_1',
              removedOn: PartialDate.year(2020),
            ),
            throwsA(
              isA<GameCollectionRemotePermanentException>().having(
                (e) => e.code,
                'code',
                code,
              ),
            ),
            reason: 'removeCopy, enveloped: $enveloped',
          );
          await expectLater(
            remote.updateCopy(
              'gc_1',
              'copy_1',
              clear: const {CopyField.note},
            ),
            throwsA(
              isA<GameCollectionRemotePermanentException>().having(
                (e) => e.code,
                'code',
                code,
              ),
            ),
            reason: 'updateCopy, enveloped: $enveloped',
          );
          await expectLater(
            remote.addToCollection(
              platformGameId: 'pg_1',
              medium: GameMedium.physical,
              copy: CopyDraft.empty,
            ),
            throwsA(
              isA<GameCollectionRemotePermanentException>().having(
                (e) => e.code,
                'code',
                code,
              ),
            ),
            reason: 'addToCollection, enveloped: $enveloped',
          );
        }
      });
    }

    test('a code this build does not know is permanent with no code', () async {
      final remote = remoteOver(
        cannedDio(
          body: coded(409, 'COLLECTION_FROM_THE_FUTURE'),
          statusCode: 409,
        ),
      );

      await expectLater(
        remote.addCopy('gc_1', clientRequestId: 'key_1'),
        throwsA(
          isA<GameCollectionRemotePermanentException>().having(
            (e) => e.code,
            'code',
            isNull,
          ),
        ),
      );
    });

    test('a refusal with no code is permanent with no code', () async {
      final remote = remoteOver(
        cannedDio(
          body: coded(400, null, error: 'Bad Request'),
          statusCode: 400,
        ),
      );

      await expectLater(
        remote.addCopy('gc_1', clientRequestId: 'key_1'),
        throwsA(
          isA<GameCollectionRemotePermanentException>().having(
            (e) => e.code,
            'code',
            isNull,
          ),
        ),
      );
    });

    test('a coded 409 that says retryable is still transient', () async {
      final remote = remoteOver(
        cannedDio(
          body: jsonEncode({
            'statusCode': 409,
            'message': 'deadlock',
            'error': 'Conflict',
            'code': 'COLLECTION_COPY_LIMIT_REACHED',
            'retryable': true,
          }),
          statusCode: 409,
        ),
      );

      await expectLater(
        remote.addCopy('gc_1', clientRequestId: 'key_1'),
        throwsA(isA<GameCollectionRemoteTransientException>()),
      );
    });

    test('the entry writes keep their 404 rules, whatever the code', () async {
      final remote = remoteOver(
        cannedDio(
          body: coded(404, 'COLLECTION_COPY_NOT_FOUND'),
          statusCode: 404,
        ),
      );

      await expectLater(
        remote.removeEntry('gc_1'),
        throwsA(isA<GameCollectionAlreadyRemovedException>()),
      );
      await expectLater(
        remote.updateEntry(id: 'gc_1', rating: 3),
        throwsA(isA<GameCollectionNotFoundException>()),
      );
    });
  });
}
