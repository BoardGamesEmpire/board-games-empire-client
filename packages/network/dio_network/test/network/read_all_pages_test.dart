import 'dart:async';

import 'package:dio_network/src/network/read_all_pages.dart';
import 'package:dio_network/src/network/remote_failure.dart';
import 'package:flutter_test/flutter_test.dart';

/// A failure a test can tell apart by kind.
class _Failure implements Exception {
  const _Failure(this.kind, this.message, this.statusCode);

  final String kind;
  final String message;
  final int? statusCode;
}

const _family = RemoteFailureFamily<_Failure>(
  transient: _transient,
  permanent: _permanent,
);

_Failure _transient(String message, {int? statusCode, Object? cause}) =>
    _Failure('transient', message, statusCode);

_Failure _permanent(String message, {required int statusCode, Object? cause}) =>
    _Failure('permanent', message, statusCode);

_Failure _contradiction(String message, int? status) =>
    _Failure('contradiction', message, status);

/// One page of the shared list envelope, a row being `{ id }`.
RemoteJson _page(
  List<String> ids, {
  int page = 1,
  bool hasMore = false,
  int? totalPages,
  int status = 200,
}) => (
  status: status,
  body: {
    'rows': [
      for (final id in ids) {'id': id},
    ],
    'pagination': {
      'page': page,
      'limit': 100,
      'total': ids.length,
      'totalPages': totalPages ?? (hasMore ? page + 1 : page),
      'hasMore': hasMore,
    },
  },
);

Future<List<String>> _read(
  Future<RemoteJson> Function(int page) fetchPage, {
  Future<void>? cancelled,
}) => readAllPages<_Failure, String>(
  fetchPage: fetchPage,
  family: _family,
  action: 'Rows',
  key: 'rows',
  noun: 'row',
  item: (json) => json['id'] as String,
  idOf: (id) => id,
  contradiction: _contradiction,
  cancelled: cancelled,
);

void main() {
  test('reads page 1 to the last, asking each page by number', () async {
    final asked = <int>[];

    final rows = await _read((page) async {
      asked.add(page);
      return switch (page) {
        1 => _page(['a', 'b'], hasMore: true, totalPages: 3),
        2 => _page(['c'], page: 2, hasMore: true, totalPages: 3),
        _ => _page(['d'], page: 3),
      };
    });

    expect(asked, [1, 2, 3]);
    expect(rows, ['a', 'b', 'c', 'd']);
  });

  test('a row a later page repeats is kept once, at its first place', () async {
    final rows = await _read(
      (page) async => page == 1
          ? _page(['a', 'b'], hasMore: true)
          : _page(['b', 'c'], page: 2),
    );

    expect(rows, ['a', 'b', 'c']);
  });

  test("a page past the server's own last page is a contradiction", () async {
    final asked = <int>[];

    await expectLater(
      _read((page) async {
        asked.add(page);
        return _page(['r$page'], page: page, hasMore: true, totalPages: 1);
      }),
      throwsA(
        isA<_Failure>()
            .having((f) => f.kind, 'kind', 'contradiction')
            .having((f) => f.statusCode, 'status', 200)
            .having((f) => f.message, 'message', contains('Rows page 1')),
      ),
    );
    expect(asked, [1]);
  });

  test('a page that adds nothing new is a contradiction', () async {
    final asked = <int>[];

    await expectLater(
      _read((page) async {
        asked.add(page);
        return _page(['a'], page: page, hasMore: true, totalPages: 5);
      }),
      throwsA(
        isA<_Failure>()
            .having((f) => f.kind, 'kind', 'contradiction')
            .having((f) => f.message, 'message', contains('no row')),
      ),
    );
    expect(asked, [1, 2]);
  });

  test("an envelope that cannot be read is the family's permanent", () async {
    await expectLater(
      _read((page) async => (status: 200, body: {'rows': 'nope'})),
      throwsA(
        isA<_Failure>()
            .having((f) => f.kind, 'kind', 'permanent')
            .having((f) => f.statusCode, 'status', 200),
      ),
    );
  });

  test('a failure from a page ends the read as it came', () async {
    await expectLater(
      _read((page) async {
        if (page == 2) throw const _Failure('transient', 'down', null);
        return _page(['a'], hasMore: true, totalPages: 3);
      }),
      throwsA(isA<_Failure>().having((f) => f.message, 'message', 'down')),
    );
  });

  test('a cancel as a page lands sends no later page', () async {
    final cancel = Completer<void>();
    final asked = <int>[];

    await expectLater(
      _read((page) async {
        asked.add(page);
        if (!cancel.isCompleted) cancel.complete();
        return _page(['r$page'], page: page, hasMore: true, totalPages: 3);
      }, cancelled: cancel.future),
      throwsA(isA<_Failure>().having((f) => f.kind, 'kind', 'transient')),
    );
    expect(asked, [1]);
  });

  test('a cancel that has not happened leaves the read alone', () async {
    final cancel = Completer<void>();

    final rows = await _read(
      (page) async => _page(['a']),
      cancelled: cancel.future,
    );

    expect(rows, ['a']);
  });

  test('a cancel that completes with an error is still a cancel', () async {
    final cancel = Completer<void>();
    final asked = <int>[];

    await expectLater(
      _read((page) async {
        asked.add(page);
        if (!cancel.isCompleted) cancel.completeError(StateError('gone'));
        return _page(['r$page'], page: page, hasMore: true, totalPages: 3);
      }, cancelled: cancel.future),
      throwsA(isA<_Failure>().having((f) => f.kind, 'kind', 'transient')),
    );
    expect(asked, [1]);
  });
}
