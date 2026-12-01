import 'dart:io';

/// The suites of [package] that belong to [shard], from 1 to [count], as
/// paths relative to [package].
///
/// Every suite is in exactly one shard. The largest is placed first, each in
/// the shard that holds the fewest bytes so far. Size stands in for running
/// time: on `app_shell` and `events` it split both to within a few seconds.
///
/// Throws [TestShardException] rather than return nothing, because
/// `flutter test` given no files runs the whole package.
List<String> testShard(
  Directory package, {
  required int shard,
  required int count,
}) {
  if (count < 1 || shard < 1 || shard > count) {
    throw TestShardException('There is no shard $shard of $count.');
  }
  final tests = Directory('${package.path}/test');
  if (!tests.existsSync()) {
    throw TestShardException('${package.path} has no test directory.');
  }

  // The files `flutter test` runs when it is given none.
  final suites =
      [
        for (final file in tests.listSync(recursive: true).whereType<File>())
          if (file.path.endsWith('_test.dart'))
            (
              path: file.path
                  .substring(package.path.length + 1)
                  .replaceAll(r'\', '/'),
              size: file.lengthSync(),
            ),
      ]..sort((a, b) {
        final bySize = b.size.compareTo(a.size);
        return bySize != 0 ? bySize : a.path.compareTo(b.path);
      });

  final sizes = List.filled(count, 0);
  final shards = List.generate(count, (_) => <String>[]);
  for (final suite in suites) {
    var lightest = 0;
    for (var i = 1; i < count; i++) {
      if (sizes[i] < sizes[lightest]) lightest = i;
    }
    sizes[lightest] += suite.size;
    shards[lightest].add(suite.path);
  }

  final mine = shards[shard - 1]..sort();
  if (mine.isEmpty) {
    throw TestShardException(
      'Shard $shard of $count of ${package.path} has no suites. Use fewer '
      'shards.',
    );
  }
  return mine;
}

/// A shard that can't be run.
final class TestShardException implements Exception {
  /// Carries [message] for the person who reads the job's log.
  TestShardException(this.message);

  /// What is wrong with the shard.
  final String message;

  @override
  String toString() => message;
}
