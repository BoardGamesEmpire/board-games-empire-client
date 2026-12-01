// How shard_tests.dart splits a package's suites. A suite in no shard never
// runs, and nothing else would say so.
import 'dart:io';

import 'package:test/test.dart';

import '../src/test_shards.dart';

void main() {
  late Directory package;

  void write(String path, int size) => (File(
    '${package.path}/$path',
  )..createSync(recursive: true)).writeAsStringSync('x' * size);

  List<List<String>> shards(int count) => [
    for (var i = 1; i <= count; i++) testShard(package, shard: i, count: count),
  ];

  setUp(() => package = Directory.systemTemp.createTempSync('shards_'));
  tearDown(() => package.deleteSync(recursive: true));

  test('every suite is in exactly one shard, and nothing else is', () {
    for (var i = 0; i < 17; i++) {
      write('test/dir${i % 3}/s${i}_test.dart', i * 7);
    }
    write('test/support/helpers.dart', 500);
    write('lib/not_a_test.dart', 500);

    for (final count in [1, 2, 3]) {
      final all = shards(count).expand((s) => s).toList();
      expect(all, hasLength(17));
      expect(all.toSet(), {
        for (var i = 0; i < 17; i++) 'test/dir${i % 3}/s${i}_test.dart',
      });
    }
  });

  test('balances by size, not by number of files', () {
    write('test/a_test.dart', 100);
    for (var i = 0; i < 10; i++) {
      write('test/b${i}_test.dart', 10);
    }

    final [first, second] = shards(2);

    expect(first, ['test/a_test.dart']);
    expect(second, hasLength(10));
  });

  test('answers the same way every time', () {
    for (var i = 0; i < 9; i++) {
      write('test/s${i}_test.dart', 50);
    }

    expect(shards(2), shards(2));
  });

  test('refuses a shard with nothing to run', () {
    write('test/a_test.dart', 10);

    // `flutter test` with no files runs the whole package.
    expect(
      () => testShard(package, shard: 2, count: 2),
      throwsA(isA<TestShardException>()),
    );
  });

  test('refuses a shard that does not exist, and a package without tests', () {
    write('test/a_test.dart', 10);
    for (final (shard, count) in [(0, 2), (3, 2), (1, 0)]) {
      expect(
        () => testShard(package, shard: shard, count: count),
        throwsA(isA<TestShardException>()),
      );
    }
    expect(
      () => testShard(
        Directory('${package.path}/gone'),
        shard: 1,
        count: 1,
      ),
      throwsA(isA<TestShardException>()),
    );
  });
}
