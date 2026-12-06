import 'package:flutter_test/flutter_test.dart';
import 'package:invites/invites.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

/// A row of no invite model at all, so the tests show [InvitePages] works
/// over any type through `idOf` alone. Its id is `key`, not `id`.
typedef _Row = ({String key, String status});

_Row _row(String key, [String status = 'open']) => (key: key, status: status);

PaginatedResult<_Row> _page(List<_Row> rows, {bool hasMore = false}) =>
    PaginatedResult(
      items: rows,
      meta: PaginationMeta(
        page: 1,
        limit: 2,
        total: rows.length,
        totalPages: 1,
        hasMore: hasMore,
      ),
    );

void main() {
  late List<PaginatedResult<_Row>> answers;
  late List<int> pagesAsked;
  late InvitePages<_Row> pages;

  setUp(() {
    answers = [];
    pagesAsked = [];
    pages = InvitePages<_Row>(
      fetch: (page, limit) async {
        pagesAsked.add(page);
        return answers.removeAt(0);
      },
      idOf: (row) => row.key,
      pageSize: 2,
      logger: BgeLogger('test.invite_pages'),
    );
  });

  test('load reads the first page into the rows', () async {
    answers.add(_page([_row('a'), _row('b')], hasMore: true));

    expect(await pages.load(), isTrue);

    expect(pages.rows, [_row('a'), _row('b')]);
    expect(pages.hasMore, isTrue);
    expect(pagesAsked, [1]);
  });

  test('settle replaces the row idOf names, and drops it once admits '
      'refuses it', () async {
    answers.add(_page([_row('a'), _row('b')]));
    await pages.load();

    final replaced = pages.settle(
      'a',
      _row('a', 'done'),
      pages.actionMark,
      admits: (_) => true,
    );
    expect(replaced, isFalse);
    expect(pages.rows, [_row('a', 'done'), _row('b')]);

    final dropped = pages.settle(
      'b',
      _row('b', 'done'),
      pages.actionMark,
      admits: (row) => row.status == 'open',
    );
    expect(dropped, isFalse);
    expect(pages.rows, [_row('a', 'done')]);
  });

  test('More leaves out rows already shown, matched by idOf', () async {
    answers
      ..add(_page([_row('a'), _row('b')], hasMore: true))
      ..add(_page([_row('b'), _row('c')]));
    await pages.load();

    var changes = 0;
    await pages.more(() => changes++);

    expect(pages.rows, [_row('a'), _row('b'), _row('c')]);
    expect(pages.hasMore, isFalse);
    expect(pagesAsked, [1, 2]);
    expect(changes, 2, reason: 'once as it starts, once as it ends');
  });
}
