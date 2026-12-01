// Prints the suites of one shard of a package's tests, one path per line,
// relative to the package. CI's `test` job passes them to `flutter test`.
//
// Not `flutter test --total-shards`: that takes a slice of the tests inside
// every file, so each shard still compiles every file. Two such shards of
// `events` each took almost as long as the whole package. Splitting by file
// halves the time.
//
// Usage, from the workspace root:
//   dart run tool/shard_tests.dart <package dir> <shard> <count>
//
// Exits 1 when the shard has no suites, and 64 on bad arguments.

import 'dart:io';

import 'src/test_shards.dart';

void main(List<String> args) {
  final shard = args.length == 3 ? int.tryParse(args[1]) : null;
  final count = args.length == 3 ? int.tryParse(args[2]) : null;
  if (shard == null || count == null) {
    stderr.writeln(
      'Usage: dart run tool/shard_tests.dart <package dir> <shard> <count>',
    );
    exit(64); // EX_USAGE
  }
  try {
    testShard(
      Directory(args[0]),
      shard: shard,
      count: count,
    ).forEach(stdout.writeln);
  } on TestShardException catch (e) {
    stderr.writeln(e.message);
    exit(1);
  }
}
